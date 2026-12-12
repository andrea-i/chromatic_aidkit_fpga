// ss_mbc_shadow.v
//
// Chromatic save state: shadow copy of the physical cartridge's mapper (MBC)
// registers. The registers on the cartridge are write-only, so the values the
// game writes are captured here, saved with the state (savestate register
// index 32, "Ext" in the upstream register map) and replayed to the cartridge
// by ss_cart_engine after a state has been loaded.
//
// Writes are taken from the cartridge bus as driven by cart.v: the value is
// latched at the rising edge of CART_WR, which is when the MBC latches it.
// Accesses made by ss_cart_engine itself (ovr_en) are ignored.

module ss_mbc_shadow
(
    input               clk,            // hClk
    input       [2:0]   mapper_class,   // see ss_cart_engine

    input               ovr_en,
    input               cart_wr_n,      // cart.v CART_WR (registered, active low)
    input       [15:0]  cart_a,         // cart.v CART_A
    input       [7:0]   cart_d,         // cart.v CART_D_OUT

    // savestate bus (gb.v SaveStateExt_*)
    input       [63:0]  SaveStateBus_Din,
    input       [9:0]   SaveStateBus_Adr,
    input               SaveStateBus_wren,
    input               SaveStateBus_rst,
    output      [63:0]  SaveStateBus_Dout,
    input               ss_reset,       // gb.v ss_reset: reload from savestate values

    output reg  [7:0]   ramg     = 8'h00,
    output reg  [7:0]   rom_lo   = 8'h01,
    output reg          rom_hi   = 1'b0,
    output reg  [3:0]   ram_bank = 4'h0,
    output reg          mode     = 1'b0
);

    localparam [2:0] MC_NONE = 3'd0, MC_MBC1 = 3'd1, MC_MBC2 = 3'd2, MC_MBC3 = 3'd3, MC_MBC5 = 3'd5;

    // layout: [7:0] ramg, [15:8] rom_lo, [16] rom_hi, [20:17] ram_bank, [21] mode
    wire [21:0] SS_MBC;
    wire [21:0] SS_MBC_BACK = {mode, ram_bank, rom_hi, rom_lo, ramg};

    eReg_SavestateV #(0, 32, 21, 0, 64'h0000000000000100) iREG_SAVESTATE_MBC
        (clk, SaveStateBus_Din, SaveStateBus_Adr, SaveStateBus_wren, SaveStateBus_rst, SaveStateBus_Dout, SS_MBC_BACK, SS_MBC);

    reg        wr_n_q = 1'b1;
    reg [15:0] a_q    = 16'd0;
    reg [7:0]  d_q    = 8'd0;

    wire wr_rise = ~wr_n_q & cart_wr_n & ~ovr_en;

    always @(posedge clk) begin
        wr_n_q <= cart_wr_n;
        a_q    <= cart_a;
        d_q    <= cart_d;

        if (ss_reset) begin
            ramg     <= SS_MBC[7:0];
            rom_lo   <= SS_MBC[15:8];
            rom_hi   <= SS_MBC[16];
            ram_bank <= SS_MBC[20:17];
            mode     <= SS_MBC[21];
        end else if (wr_rise && ~a_q[15]) begin
            case (mapper_class)
                MC_MBC1: case (a_q[14:13])
                    2'd0: ramg     <= d_q;
                    2'd1: rom_lo   <= d_q;
                    2'd2: ram_bank <= d_q[3:0];
                    2'd3: mode     <= d_q[0];
                endcase
                MC_MBC2: if (~a_q[14]) begin
                    if (a_q[8]) rom_lo <= d_q;
                    else        ramg   <= d_q;
                end
                MC_MBC3: case (a_q[14:13])
                    2'd0: ramg     <= d_q;
                    2'd1: rom_lo   <= d_q;
                    2'd2: ram_bank <= d_q[3:0];
                    default: ;   // 0x6000: RTC latch, not replayed
                endcase
                MC_MBC5: case (a_q[14:12])
                    3'd0, 3'd1: ramg     <= d_q;
                    3'd2:       rom_lo   <= d_q;
                    3'd3:       rom_hi   <= d_q[0];
                    3'd4, 3'd5: ram_bank <= d_q[3:0];
                    default: ;
                endcase
                default: ;
            endcase
        end
    end

endmodule
