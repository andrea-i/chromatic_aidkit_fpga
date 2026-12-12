// ss_cart_engine.v
//
// Chromatic save state: drives the physical cartridge bus while the emulator
// core is held (reset or paused), through the override inputs of cart.v.
//
// Operations (op, started with a one-cycle `start`):
//   OP_HDR     read the cartridge header (0x0134-0x014F) and decode mapper/RAM size
//   OP_INIT    put the mapper into its power-on state (matches the shadow defaults)
//   OP_SAVE    copy cartridge SRAM -> PSRAM (CRAM_BASE)
//   OP_LOAD    copy PSRAM (CRAM_BASE) -> cartridge SRAM
//   OP_RESTORE write the shadowed mapper registers back to the cartridge
//
// Each bus access follows cart.v's single-speed timing (16 hClk cycles, PHI
// high for the first half), so the cartridge sees normal ~1 MHz GB accesses.

module ss_cart_engine #(
    parameter [22:0] CRAM_BASE = 23'h40C800
)
(
    input               clk,            // hClk
    input               rst,
    input               start,
    input       [2:0]   op,
    input               abort,
    output reg          busy = 1'b0,
    output reg          done = 1'b0,    // one-cycle pulse when an op finishes

    // shadowed mapper registers (ss_mbc_shadow)
    input       [7:0]   sh_ramg,
    input       [7:0]   sh_rom_lo,
    input               sh_rom_hi,
    input       [3:0]   sh_ram_bank,
    input               sh_mode,

    // cartridge bus override (cart.v)
    output reg          ovr_en   = 1'b0,
    output reg  [15:0]  ovr_a    = 16'd0,
    output reg          ovr_rd   = 1'b1,
    output reg          ovr_wr   = 1'b1,
    output reg          ovr_cs   = 1'b1,
    output reg          ovr_dir  = 1'b0,   // 1 = FPGA drives the data bus
    output reg  [7:0]   ovr_dout = 8'd0,
    output reg          ovr_phi  = 1'b0,
    input       [7:0]   cart_din,

    // PSRAM bridge
    output reg          br_req   = 1'b0,
    output reg          br_rnw   = 1'b0,
    output reg  [22:0]  br_addr  = 23'd0,
    output reg  [63:0]  br_wdata = 64'd0,
    input               br_done,
    input       [63:0]  br_rdata,

    // decoded header
    output reg          hdr_valid = 1'b0,
    output reg  [127:0] hdr_title = 128'd0,  // byte i = header byte 0x134+i
    output reg  [7:0]   hdr_cart_type = 8'd0,
    output reg  [7:0]   hdr_rom_size  = 8'd0,
    output reg  [7:0]   hdr_ram_size  = 8'd0,
    output reg  [7:0]   hdr_chk       = 8'd0,
    output reg  [7:0]   hdr_gchk_hi   = 8'd0,
    output reg  [7:0]   hdr_gchk_lo   = 8'd0,
    output reg  [2:0]   mapper_class  = 3'd0,
    output              mapper_ok,
    output reg  [17:0]  cram_len      = 18'd0
);

    localparam [2:0] OP_HDR = 3'd1, OP_INIT = 3'd2, OP_SAVE = 3'd3, OP_LOAD = 3'd4, OP_RESTORE = 3'd5;
    localparam [2:0] MC_NONE = 3'd0, MC_MBC1 = 3'd1, MC_MBC2 = 3'd2, MC_MBC3 = 3'd3, MC_MBC5 = 3'd5, MC_UNSUP = 3'd7;

    assign mapper_ok = (mapper_class != MC_UNSUP);

    // ------------------------------------------------------------------
    // header decode
    // ------------------------------------------------------------------
    // The header bytes 0x134 .. 0x14F are read in order (index hdr_i = addr - 0x134)
    // and stored straight into the output registers (no separate buffer: logic area).

    function [2:0] f_class(input [7:0] t);
        case (t)
            8'h00, 8'h08, 8'h09:                      f_class = MC_NONE;
            8'h01, 8'h02, 8'h03:                      f_class = MC_MBC1;
            8'h05, 8'h06:                             f_class = MC_MBC2;
            8'h0F, 8'h10, 8'h11, 8'h12, 8'h13:        f_class = MC_MBC3;
            8'h19, 8'h1A, 8'h1B, 8'h1C, 8'h1D, 8'h1E: f_class = MC_MBC5;
            default:                                  f_class = MC_UNSUP;
        endcase
    endfunction

    function f_has_ram(input [7:0] t);
        case (t)
            8'h02, 8'h03, 8'h05, 8'h06, 8'h08, 8'h09,
            8'h10, 8'h12, 8'h13, 8'h1A, 8'h1B, 8'h1D, 8'h1E: f_has_ram = 1'b1;
            default:                                          f_has_ram = 1'b0;
        endcase
    endfunction

    function [17:0] f_ram_len(input [7:0] t, input [7:0] code);
        if (!f_has_ram(t))              f_ram_len = 18'd0;
        else if (t == 8'h05 || t == 8'h06) f_ram_len = 18'd512;       // MBC2 internal
        else case (code)
            8'h01:   f_ram_len = 18'd2048;
            8'h02:   f_ram_len = 18'd8192;
            8'h03:   f_ram_len = 18'd32768;
            8'h04:   f_ram_len = 18'd131072;
            8'h05:   f_ram_len = 18'd65536;
            default: f_ram_len = 18'd0;
        endcase
    endfunction

    // ------------------------------------------------------------------
    // write lists (mapper register writes)
    // ------------------------------------------------------------------
    reg [15:0] wl_a [0:3];
    reg [7:0]  wl_d [0:3];
    reg [2:0]  wl_n;
    reg [2:0]  wl_i;
    reg [3:0]  wl_ret;          // where to continue after the list

    // ------------------------------------------------------------------
    // engine
    // ------------------------------------------------------------------
    localparam S_IDLE    = 4'd0,
               S_WLIST   = 4'd1,
               S_HDR     = 4'd2,
               S_BANK    = 4'd3,
               S_XFER    = 4'd4,
               S_BRWAIT  = 4'd5,
               S_BUS     = 4'd6,
               S_FINISH  = 4'd7,
               S_HDRDEC  = 4'd8;

    reg [3:0]  state = S_IDLE;
    reg [3:0]  ret_state;
    reg [2:0]  cur_op;

    // bus cycle
    reg [3:0]  cyc;
    reg        cyc_wr;
    reg [7:0]  rd_data;

    // transfer
    reg [4:0]  bank;
    reg [4:0]  nbanks;
    reg [13:0] bank_len;
    reg [13:0] off;
    reg [17:0] lin;
    reg [4:0]  hdr_i;
    reg        br_wait_done = 1'b0;

    wire [2:0] lin_b = lin[2:0];

    task start_bus(input wr, input [15:0] a, input [7:0] d, input [3:0] ret);
        begin
            cyc_wr    <= wr;
            ovr_a     <= a;
            ovr_dout  <= d;
            cyc       <= 4'd0;
            ret_state <= ret;
            state     <= S_BUS;
        end
    endtask

    always @(posedge clk) begin
        done   <= 1'b0;
        br_req <= 1'b0;

        if (rst | abort) begin
            state   <= S_IDLE;
            busy    <= 1'b0;
            ovr_en  <= 1'b0;
            ovr_rd  <= 1'b1;
            ovr_wr  <= 1'b1;
            ovr_cs  <= 1'b1;
            ovr_dir <= 1'b0;
            ovr_phi <= 1'b0;
            if (rst) hdr_valid <= 1'b0;
        end else begin
            case (state)
            // ----------------------------------------------------------
            S_IDLE: begin
                ovr_en <= 1'b0;
                busy   <= 1'b0;
                if (start) begin
                    busy   <= 1'b1;
                    ovr_en <= 1'b1;
                    ovr_rd <= 1'b1; ovr_wr <= 1'b1; ovr_cs <= 1'b1; ovr_dir <= 1'b0; ovr_phi <= 1'b0;
                    cur_op <= op;
                    wl_i   <= 3'd0;
                    br_wait_done <= 1'b0;
                    case (op)
                        OP_HDR: begin
                            hdr_valid <= 1'b0;
                            // MBC1: mode 0 so that bank 0 is mapped at 0x0000
                            wl_a[0] <= 16'h6000; wl_d[0] <= 8'h00; wl_n <= 3'd1;
                            hdr_i   <= 5'd0;
                            wl_ret  <= S_HDR;
                            state   <= S_WLIST;
                        end
                        OP_INIT, OP_RESTORE: begin
                            // values: shadow (RESTORE) or power-on defaults (INIT)
                            case (mapper_class)
                                MC_MBC1: begin
                                    wl_a[0] <= 16'h6000; wl_d[0] <= (op == OP_INIT) ? 8'h00 : {7'd0, sh_mode};
                                    wl_a[1] <= 16'h4000; wl_d[1] <= (op == OP_INIT) ? 8'h00 : {4'd0, sh_ram_bank};
                                    wl_a[2] <= 16'h2000; wl_d[2] <= (op == OP_INIT) ? 8'h01 : sh_rom_lo;
                                    wl_a[3] <= 16'h0000; wl_d[3] <= (op == OP_INIT) ? 8'h00 : sh_ramg;
                                    wl_n <= 3'd4;
                                end
                                MC_MBC2: begin
                                    wl_a[0] <= 16'h0100; wl_d[0] <= (op == OP_INIT) ? 8'h01 : sh_rom_lo;
                                    wl_a[1] <= 16'h0000; wl_d[1] <= (op == OP_INIT) ? 8'h00 : sh_ramg;
                                    wl_n <= 3'd2;
                                end
                                MC_MBC3: begin
                                    wl_a[0] <= 16'h4000; wl_d[0] <= (op == OP_INIT) ? 8'h00 : {4'd0, sh_ram_bank};
                                    wl_a[1] <= 16'h2000; wl_d[1] <= (op == OP_INIT) ? 8'h01 : sh_rom_lo;
                                    wl_a[2] <= 16'h0000; wl_d[2] <= (op == OP_INIT) ? 8'h00 : sh_ramg;
                                    wl_n <= 3'd3;
                                end
                                MC_MBC5: begin
                                    wl_a[0] <= 16'h4000; wl_d[0] <= (op == OP_INIT) ? 8'h00 : {4'd0, sh_ram_bank};
                                    wl_a[1] <= 16'h3000; wl_d[1] <= (op == OP_INIT) ? 8'h00 : {7'd0, sh_rom_hi};
                                    wl_a[2] <= 16'h2000; wl_d[2] <= (op == OP_INIT) ? 8'h01 : sh_rom_lo;
                                    wl_a[3] <= 16'h0000; wl_d[3] <= (op == OP_INIT) ? 8'h00 : sh_ramg;
                                    wl_n <= 3'd4;
                                end
                                default: wl_n <= 3'd0;
                            endcase
                            wl_ret    <= S_FINISH;
                            state     <= S_WLIST;
                        end
                        OP_SAVE, OP_LOAD: begin
                            if (cram_len == 18'd0 || !mapper_ok) begin
                                state <= S_FINISH;
                            end else begin
                                // enable RAM; MBC1 with banked RAM needs mode 1
                                wl_a[0] <= 16'h0000; wl_d[0] <= 8'h0A;
                                wl_a[1] <= 16'h6000; wl_d[1] <= 8'h01;
                                wl_n    <= (mapper_class == MC_MBC1 && cram_len > 18'd8192) ? 3'd2 : 3'd1;
                                bank     <= 5'd0;
                                nbanks   <= (cram_len >= 18'd8192) ? cram_len[17:13] : 5'd1;
                                bank_len <= (cram_len >= 18'd8192) ? 14'd8192 : cram_len[13:0];
                                lin      <= 18'd0;
                                wl_ret   <= S_BANK;
                                state    <= S_WLIST;
                            end
                        end
                        default: state <= S_FINISH;
                    endcase
                end
            end

            // ----------------------------------------------------------
            S_WLIST: begin
                if (wl_i == wl_n) begin
                    state <= wl_ret;
                end else begin
                    wl_i <= wl_i + 3'd1;
                    start_bus(1'b1, wl_a[wl_i], wl_d[wl_i], S_WLIST);
                end
            end

            // ----------------------------------------------------------
            S_HDR: begin
                // previous read result (if any) is stored by S_BUS via hdr_i
                if (hdr_i == 5'd28) begin
                    state <= S_HDRDEC;
                end else begin
                    start_bus(1'b0, 16'h0134 + hdr_i, 8'd0, S_HDR);
                end
            end

            S_HDRDEC: begin
                mapper_class  <= f_class(hdr_cart_type);
                cram_len      <= f_ram_len(hdr_cart_type, hdr_ram_size);
                hdr_valid     <= 1'b1;
                state         <= S_FINISH;
            end

            // ----------------------------------------------------------
            S_BANK: begin
                if (bank == nbanks) begin
                    state <= S_FINISH;
                end else begin
                    off <= 14'd0;
                    if (mapper_class == MC_MBC1 || mapper_class == MC_MBC3 || mapper_class == MC_MBC5)
                        start_bus(1'b1, 16'h4000, {3'd0, bank}, S_XFER);
                    else
                        state <= S_XFER;
                end
            end

            S_XFER: begin
                if (off == bank_len) begin
                    bank  <= bank + 5'd1;
                    state <= S_BANK;
                end else if (cur_op == OP_LOAD && lin_b == 3'd0 && ~br_wait_done) begin
                    // fetch the next 8 bytes from PSRAM
                    br_req   <= 1'b1;
                    br_rnw   <= 1'b1;
                    br_addr  <= CRAM_BASE + {5'd0, lin};
                    state    <= S_BRWAIT;
                end else begin
                    br_wait_done <= 1'b0;
                    if (cur_op == OP_LOAD)
                        start_bus(1'b1, 16'hA000 + off, br_rdata[8*lin_b +: 8], S_XFER);
                    else
                        start_bus(1'b0, 16'hA000 + off, 8'd0, S_XFER);
                end
            end

            S_BRWAIT: begin
                if (br_done) begin
                    br_wait_done <= 1'b1;
                    state        <= S_XFER;
                end
            end

            // ----------------------------------------------------------
            S_BUS: begin
                cyc <= cyc + 4'd1;
                case (cyc)
                    4'd0: begin
                        ovr_phi <= 1'b1;
                        ovr_rd  <= cyc_wr;      // RD low for reads
                        ovr_cs  <= 1'b1;
                    end
                    4'd4:  ovr_cs  <= ~(ovr_a[15:13] == 3'b101);   // CS low for A000-BFFF
                    4'd7:  if (cyc_wr) ovr_dir <= 1'b1;
                    4'd8: begin
                        ovr_phi <= 1'b0;
                        if (cyc_wr) ovr_wr <= 1'b0;
                    end
                    4'd13: rd_data <= cart_din;
                    4'd14: begin
                        ovr_wr  <= 1'b1;
                        ovr_dir <= 1'b0;
                    end
                    4'd15: begin
                        ovr_rd <= 1'b1;
                        ovr_cs <= 1'b1;
                        state  <= ret_state;
                        // post-processing of the completed access
                        if (ret_state == S_HDR) begin
                            if (hdr_i < 5'd16) hdr_title[8*hdr_i[3:0] +: 8] <= rd_data;
                            case (hdr_i)
                                5'h13: hdr_cart_type <= rd_data;   // 0x147
                                5'h14: hdr_rom_size  <= rd_data;   // 0x148
                                5'h15: hdr_ram_size  <= rd_data;   // 0x149
                                5'h19: hdr_chk       <= rd_data;   // 0x14D
                                5'h1A: hdr_gchk_hi   <= rd_data;   // 0x14E
                                5'h1B: hdr_gchk_lo   <= rd_data;   // 0x14F
                                default: ;
                            endcase
                            hdr_i <= hdr_i + 5'd1;
                        end
                        if (ret_state == S_XFER && cyc_wr == (cur_op == OP_LOAD) && ovr_a[15:13] == 3'b101) begin
                            // a data byte has been transferred
                            off <= off + 14'd1;
                            lin <= lin + 18'd1;
                            if (cur_op == OP_SAVE) begin
                                br_wdata[8*lin_b +: 8] <= rd_data;
                                if (lin_b == 3'd7) begin
                                    br_req  <= 1'b1;
                                    br_rnw  <= 1'b0;
                                    br_addr <= CRAM_BASE + {5'd0, lin[17:3], 3'b000};
                                    state   <= S_BRWAIT;
                                end
                            end
                        end
                    end
                    default: ;
                endcase
            end

            // ----------------------------------------------------------
            S_FINISH: begin
                ovr_en <= 1'b0;
                busy   <= 1'b0;
                done   <= 1'b1;
                state  <= S_IDLE;
            end

            default: state <= S_IDLE;
            endcase
        end
    end

endmodule
