// Save state end-to-end test: emu_system_top + ss_psram_bridge + PSRAM port
// model + MBC5 cartridge model running the generated test ROM.
//
//  1. boot (header capture), run the test program
//  2. SAVE: snapshot all core RAMs, palettes, cart RAM and mapper registers while
//     the core is held; after resume, record the next NTRACE cartridge writes (A)
//  3. keep running (the program keeps changing everything), then LOAD
//  4. at the end of LOAD (core still held) compare everything with the snapshot;
//     after resume record NTRACE writes again (B) and require B == A
//  5. load again (repeatability), and check a LOAD with a modified game ID is
//     refused (the FPGA-side header check is the MCU's job; here: BAD_STATE when
//     the PSRAM header is corrupted)
`timescale 1ns/1ps
module tb_emu_ss;
    parameter NTRACE    = 600;
    parameter RUN_US    = 20000;   // time before the first SAVE
    parameter RAM_BYTES = 32768;

    // ---------------- clocks (one PLL: fclk = 4x, xclk = 2x pclk, hclk = pclk/2)
    reg fclk = 0, xclk = 0, pclk = 0, hclk = 0;
    always #3.725 fclk = ~fclk;
    always @(posedge fclk) xclk <= ~xclk;
    always @(posedge xclk) pclk <= ~pclk;
    always @(posedge pclk) hclk <= ~hclk;

    reg reset_n = 0;

    // ---------------- DUT
    wire [15:0] CART_A;
    wire CART_CLK, CART_CS, CART_RD, CART_WR, CART_DATA_DIR_E;
    wire [7:0] CART_D_OUT, CART_D_IN;

    reg        ss_cmd_t = 0;
    reg  [7:0] ss_cmd_op = 0, ss_cmd_seq = 0, ss_cmd_arg = 0;
    wire       br_req, br_rnw, br_done;
    wire [22:0] br_addr;
    wire [63:0] br_wdata, br_rdata;
    wire [319:0] ss_info;
    wire [1:0] ss_overlay;

    emu_system_top u_emu_system_top (
        .hclk(hclk), .pclk(pclk), .fclk(fclk), .xclk(xclk), .reset_n(reset_n), .POWER_GOOD(1'b1),
        .customPaletteEna(1'b0), .paletteBGIn(64'd0), .paletteOBJ0In(64'd0), .paletteOBJ1In(64'd0),
        .gbc_color_temp(3'd0), .paletteOff(1'b0), .force_dmg(1'b0), .sysctl_ready(1'b1), .gbc_mode(), .gpd(),
        .BTN_NODIAGONAL(1'b0), .BTN_A(1'b0), .BTN_B(1'b0), .BTN_DPAD_DOWN(1'b0), .BTN_DPAD_LEFT(1'b0),
        .BTN_DPAD_RIGHT(1'b0), .BTN_DPAD_UP(1'b0), .BTN_MENU(1'b0), .BTN_SEL(1'b0), .BTN_START(1'b0),
        .MENU_CLOSED(1'b1), .boot_rom_enabled(),
        .CART_A(CART_A), .CART_CLK(CART_CLK), .CART_CS(CART_CS), .CART_D_IN(CART_D_IN), .CART_D_OUT(CART_D_OUT),
        .CART_RD(CART_RD), .CART_WR(CART_WR), .CART_DATA_DIR_E(CART_DATA_DIR_E),
        .IR_RX(1'b1), .IR_LED(), .LINK_CLK_DIR_LV(), .LINK_IN(1'b1), .LINK_OUT(),
        .left(), .right(), .lcd_on_int(), .lcd_off_overwrite(), .LCD_INIT_DONE(1'b1),
        .gb_lcd_clkena(), .gb_lcd_data(), .gb_lcd_mode(), .gb_lcd_on(), .gb_lcd_vsync(),
        .latched_cart_rst_n(1'b1), .o_emulator_reset(),
        .ss_cmd_t(ss_cmd_t), .ss_cmd_op(ss_cmd_op), .ss_cmd_seq(ss_cmd_seq), .ss_cmd_arg(ss_cmd_arg),
        .ss_br_req(br_req), .ss_br_rnw(br_rnw), .ss_br_addr(br_addr), .ss_br_wdata(br_wdata),
        .ss_br_done(br_done), .ss_br_rdata(br_rdata), .ss_info(ss_info), .ss_overlay(ss_overlay));

    cart_mbc5_model #(.ROM_BYTES(65536), .RAM_BYTES(RAM_BYTES)) cart (
        .A(CART_A), .RD_n(CART_RD), .WR_n(CART_WR), .CS_n(CART_CS),
        .D_from_fpga(CART_D_OUT), .fpga_drives(~CART_DATA_DIR_E), .D_to_fpga(CART_D_IN));

    wire xReq, xRnW, xWriteNext, xDone, xDoutValid;
    wire [22:0] xAddr;
    wire [15:0] xDin, xDout;
    wire [10:0] xBurstLength;

    ss_psram_bridge u_bridge (
        .hClk(hclk), .h_req(br_req), .h_rnw(br_rnw), .h_addr(br_addr), .h_wdata(br_wdata),
        .h_done(br_done), .h_rdata(br_rdata), .h_busy(),
        .xClk(xclk), .xRamReady(1'b1), .xReq(xReq), .xRnW(xRnW), .xAddr(xAddr), .xDin(xDin),
        .xBurstLength(xBurstLength), .xWriteNext(xWriteNext), .xDoutValid(xDoutValid),
        .xDout(xDout), .xDone(xDone));

`ifdef REAL_ARB
    // real arbiter + controller-behaviour model, with competing traffic on the other ports
    localparam NP = 7;
    wire [NP-1:0] p_req, p_rnw, p_wn, p_done, p_dv;
    wire [NP*23-1:0] p_addr;
    wire [NP*16-1:0] p_din;
    wire [NP*11-1:0] p_blen;
    reg traffic_on = 1;
    // 0 BIST, 6 LINK: idle
    assign p_req[0] = 1'b0; assign p_rnw[0] = 1'b1; assign p_addr[0*23 +: 23] = 0; assign p_din[0*16 +: 16] = 0; assign p_blen[0*11 +: 11] = 11'd2;
    assign p_req[6] = 1'b0; assign p_rnw[6] = 1'b1; assign p_addr[6*23 +: 23] = 0; assign p_din[6*16 +: 16] = 0; assign p_blen[6*11 +: 11] = 11'd2;
    // 5 SS: the bridge
    assign p_req[5] = xReq; assign p_rnw[5] = xRnW; assign p_addr[5*23 +: 23] = xAddr; assign p_din[5*16 +: 16] = xDin; assign p_blen[5*11 +: 11] = xBurstLength;
    assign xWriteNext = p_wn[5]; assign xDone = p_done[5]; assign xDoutValid = p_dv[5];
    // 1 QSPI OSD writer: 45 x 1 KB at 0x0, 2 FBRD panel reader at 0x10000,
    // 3 FBWR framebuffer writer at 0x10000, 4 FBRDOSD reader at 0x0
    traffic_port #(.RNW(0), .BLEN(11'd1024), .BASE(23'h0),     .STRIDE(23'd1024), .COUNT(45),  .PERIOD(`QSPI_PERIOD), .PHASE(100)) t_qspi (
        .clk(xclk), .enable(traffic_on), .req(p_req[1]), .rnw(p_rnw[1]), .addr(p_addr[1*23 +: 23]), .wdata(p_din[1*16 +: 16]), .blen(p_blen[1*11 +: 11]), .writeNext(p_wn[1]), .done(p_done[1]));
    traffic_port #(.RNW(1), .BLEN(11'd320),  .BASE(23'h10000), .STRIDE(23'd320),  .COUNT(144), .PERIOD(1000), .PHASE(300)) t_fbrd (
        .clk(xclk), .enable(traffic_on), .req(p_req[2]), .rnw(p_rnw[2]), .addr(p_addr[2*23 +: 23]), .wdata(p_din[2*16 +: 16]), .blen(p_blen[2*11 +: 11]), .writeNext(p_wn[2]), .done(p_done[2]));
    traffic_port #(.RNW(0), .BLEN(11'd320),  .BASE(23'h10000), .STRIDE(23'd320),  .COUNT(144), .PERIOD(7200), .PHASE(500)) t_fbwr (
        .clk(xclk), .enable(traffic_on), .req(p_req[3]), .rnw(p_rnw[3]), .addr(p_addr[3*23 +: 23]), .wdata(p_din[3*16 +: 16]), .blen(p_blen[3*11 +: 11]), .writeNext(p_wn[3]), .done(p_done[3]));
    traffic_port #(.RNW(1), .BLEN(11'd320),  .BASE(23'h0),     .STRIDE(23'd320),  .COUNT(144), .PERIOD(1000), .PHASE(800)) t_osd (
        .clk(xclk), .enable(traffic_on), .req(p_req[4]), .rnw(p_rnw[4]), .addr(p_addr[4*23 +: 23]), .wdata(p_din[4*16 +: 16]), .blen(p_blen[4*11 +: 11]), .writeNext(p_wn[4]), .done(p_done[4]));

    wire c_rr, c_rw, c_ready, c_wn, c_done, c_dv;
    wire [22:0] c_addr; wire [15:0] c_din; wire [10:0] c_blen;
    mpr_arbiter #(.N(NP)) arb (
        .clk(xclk), .rst(1'b0), .req(p_req), .rnw(p_rnw), .addr_i(p_addr), .din_i(p_din), .blen_i(p_blen),
        .out_done(p_done), .out_dout_valid(p_dv), .out_writeNext(p_wn), .dout(),
        .req_read(c_rr), .req_write(c_rw), .addr(c_addr), .din(c_din), .burst_length(c_blen),
        .ram_ready(c_ready), .writeNext(c_wn), .done(c_done), .dout_valid(c_dv));
    psram_ctrl_model ram (
        .clk(xclk), .req_read(c_rr), .req_write(c_rw), .addr(c_addr), .din(c_din), .burst_length(c_blen),
        .ready(c_ready), .writeNext(c_wn), .dout(xDout), .dout_valid(c_dv), .done(c_done));
`else
    psram_port_model #(.NPORTS(1)) ram (
        .clk(xclk), .req(xReq), .rnw(xRnW), .addr(xAddr), .din(xDin), .burst_length(xBurstLength),
        .writeNext(xWriteNext), .done(xDone), .dout_valid(xDoutValid), .dout(xDout));
`endif

    // ---------------- status
    wire [7:0] st_state = ss_info[2*8 +: 8];
    wire [7:0] st_err   = ss_info[3*8 +: 8];
    wire [7:0] st_seq   = ss_info[4*8 +: 8];
    wire [7:0] st_flags = ss_info[5*8 +: 8];
    wire ss_hold = u_emu_system_top.ss_hold;
    wire ovr_en  = u_emu_system_top.ovr_en;

    integer errors = 0;
    task fail(input [8*80-1:0] msg); begin $display("FAIL @%0t: %0s", $time, msg); errors = errors + 1; end endtask

    task cmd(input [7:0] op, input [7:0] seq, input [7:0] arg);
        begin
            @(posedge xclk);
            ss_cmd_op <= op; ss_cmd_seq <= seq; ss_cmd_arg <= arg;
            @(posedge xclk); ss_cmd_t <= ~ss_cmd_t;
        end
    endtask

    task wait_state(input [7:0] seq, input [7:0] want, input integer timeout_us);
        integer t;
        begin
            t = 0;
            while (!(st_seq == seq && st_state != 1 && st_state != 3) && t < timeout_us) begin #1000; t = t + 1; end
            if (t >= timeout_us) fail("timeout waiting for command completion");
            else if (st_state != want)
                $display("FAIL @%0t: state %0d err %0d (want state %0d)", $time, st_state, st_err, want);
            if (st_state != want) errors = errors + 1;
            $display("  seq %0d -> state %0d err %0d after %0d us", seq, st_state, st_err, t);
        end
    endtask

    // ---------------- snapshots
    reg [7:0] s_wram [0:32767];
    reg [7:0] s_vram0 [0:8191];
    reg [7:0] s_vram1 [0:8191];
    reg [7:0] s_zp [0:127];
    reg [7:0] s_oam [0:159];
    reg [7:0] s_bgpd [0:63];
    reg [7:0] s_obpd [0:63];
    reg [7:0] s_cram [0:RAM_BYTES-1];
    reg       s_ramg;
    reg [8:0] s_rombank;
    reg [3:0] s_rambank;

    task snapshot;
        integer i;
        begin
            for (i = 0; i < 32768; i = i + 1) s_wram[i] = u_emu_system_top.u_gb.wram.dpram[i];
            for (i = 0; i < 8192; i = i + 1) begin
                s_vram0[i] = u_emu_system_top.u_gb.vram0.dpram[i];
                s_vram1[i] = u_emu_system_top.u_gb.vram1.dpram[i];
            end
            for (i = 0; i < 128; i = i + 1) s_zp[i] = u_emu_system_top.u_gb.zpram.dpram[i];
            for (i = 0; i < 160; i = i + 1) s_oam[i] = u_emu_system_top.u_gb.video.sprites.oam_data.dpram[i];
            for (i = 0; i < 64; i = i + 1) begin
                s_bgpd[i] = u_emu_system_top.u_gb.video.bgpd[i];
                s_obpd[i] = u_emu_system_top.u_gb.video.obpd[i];
            end
            for (i = 0; i < RAM_BYTES; i = i + 1) s_cram[i] = cart.ram[i];
            s_ramg = cart.ramg; s_rombank = cart.rombank; s_rambank = cart.rambank;
        end
    endtask

    task cmp8(input [8*12-1:0] what, input integer idx, input [7:0] got, input [7:0] want);
        if (got !== want) begin
            if (errors < 40) $display("FAIL: %0s[%0d] = %h, saved %h", what, idx, got, want);
            errors = errors + 1;
        end
    endtask

    task compare_snapshot;
        integer i;
        begin
            for (i = 0; i < 32768; i = i + 1) cmp8("wram", i, u_emu_system_top.u_gb.wram.dpram[i], s_wram[i]);
            for (i = 0; i < 8192; i = i + 1) begin
                cmp8("vram0", i, u_emu_system_top.u_gb.vram0.dpram[i], s_vram0[i]);
                cmp8("vram1", i, u_emu_system_top.u_gb.vram1.dpram[i], s_vram1[i]);
            end
            for (i = 0; i < 127; i = i + 1) cmp8("hram", i, u_emu_system_top.u_gb.zpram.dpram[i], s_zp[i]);
            for (i = 0; i < 160; i = i + 1) cmp8("oam", i, u_emu_system_top.u_gb.video.sprites.oam_data.dpram[i], s_oam[i]);
            for (i = 0; i < 64; i = i + 1) begin
                cmp8("bgpd", i, u_emu_system_top.u_gb.video.bgpd[i], s_bgpd[i]);
                cmp8("obpd", i, u_emu_system_top.u_gb.video.obpd[i], s_obpd[i]);
            end
            for (i = 0; i < RAM_BYTES; i = i + 1) cmp8("cram", i, cart.ram[i], s_cram[i]);
            cmp8("ramg", 0, cart.ramg, s_ramg);
            cmp8("rombank", 0, cart.rombank[7:0], s_rombank[7:0]);
            cmp8("rombank8", 0, cart.rombank[8], s_rombank[8]);
            cmp8("rambank", 0, cart.rambank, s_rambank);
        end
    endtask

    // ---------------- trace of core cartridge writes
    reg [23:0] tr_a [0:NTRACE-1];
    reg [23:0] tr_b [0:NTRACE-1];
    integer tr_n = 0;
    reg     tr_on = 0, tr_sel = 0;
    always @(posedge CART_WR) if (tr_on && !ovr_en) begin
        if (tr_sel) tr_b[tr_n] = {CART_A, CART_D_OUT}; else tr_a[tr_n] = {CART_A, CART_D_OUT};
        tr_n = tr_n + 1;
        if (tr_n == NTRACE) tr_on = 0;
    end

    // debug: CPU reads of timing registers after resume, with the CPU clock count
    localparam NIO = 400;
    reg [47:0] io_a [0:NIO-1];
    reg [47:0] io_b [0:NIO-1];
    integer io_n = 0, ce_cnt = 0;
    wire        g_ce   = u_emu_system_top.u_gb.ce_cpu;
    wire [15:0] g_addr = u_emu_system_top.u_gb.cpu_addr;
    wire        g_rd_n = u_emu_system_top.u_gb.cpu_rd_n;
    wire [7:0]  g_di   = u_emu_system_top.u_gb.cpu_di;
    wire g_io = (g_addr == 16'hFF04) || (g_addr == 16'hFF41) || (g_addr == 16'hFF44) ||
                (g_addr == 16'hFF0F) || (g_addr == 16'hFF82) || (g_addr == 16'hFF05);
    always @(posedge hclk) if (tr_on && g_ce) begin
        ce_cnt = ce_cnt + 1;
        if (!g_rd_n && g_io && io_n < NIO) begin
            if (tr_sel) io_b[io_n] = {ce_cnt[23:0], g_addr[7:0], g_di, 8'd0}; else io_a[io_n] = {ce_cnt[23:0], g_addr[7:0], g_di, 8'd0};
            io_n = io_n + 1;
        end
    end

    integer stat_only_io = 0;
    task compare_io;
        integer i, first, n, other;
        begin
            first = -1; n = 0; other = 0;
            for (i = 0; i < NIO; i = i + 1)
                if (io_a[i] !== io_b[i]) begin
                    if (first < 0) first = i;
                    n = n + 1;
                    if (io_a[i][47:16] != io_b[i][47:16] || io_a[i][23:16] != 8'h41 ||
                        io_a[i][15:10] != io_b[i][15:10])
                        other = other + 1;
                end
            stat_only_io = (other == 0);
            if (first >= 0) begin
                $display("  io reads: %0d of %0d differ, %0d other than STAT mode ({cpu clocks, reg, value}):", n, NIO, other);
                for (i = (first > 2 ? first - 2 : 0); i < first + 4 && i < NIO; i = i + 1)
                    $display("   %0d: saved %0d FF%h=%h   loaded %0d FF%h=%h", i,
                        io_a[i][47:24], io_a[i][23:16], io_a[i][15:8], io_b[i][47:24], io_b[i][23:16], io_b[i][15:8]);
            end else
                $display("  io reads identical (%0d)", NIO);
        end
    endtask

    task record(input sel);
        begin
            @(negedge ss_hold);
            tr_sel = sel; tr_n = 0; io_n = 0; ce_cnt = 0; tr_on = 1;
            wait (!tr_on);
        end
    endtask

    // Known upstream limitation: the sprite evaluation state (sprites.v) is not part
    // of the MiSTer save state, so on the first line after a load STAT may report
    // mode 0 while the saved run is still in mode 3. Tolerated only if every
    // differing CPU register read is the STAT mode field at the same CPU clock and
    // every differing cartridge write is the STAT-dependent checksum (0xBFFF).
    task compare_trace;
        integer i, first, ndiff, bad;
        begin
            first = -1; ndiff = 0; bad = 0;
            for (i = 0; i < NTRACE; i = i + 1)
                if (tr_a[i] !== tr_b[i]) begin
                    if (first < 0) first = i;
                    ndiff = ndiff + 1;
                    if (tr_a[i][23:8] != 16'hBFFF || tr_b[i][23:8] != 16'hBFFF) bad = bad + 1;
                end
            if (first >= 0) begin
                $display("  trace: %0d of %0d writes differ (first %0d), %0d not STAT-dependent", ndiff, NTRACE, first, bad);
                for (i = (first > 2 ? first - 2 : 0); i < first + 4 && i < NTRACE; i = i + 1)
                    $display("   %0d: saved %h  loaded %h", i, tr_a[i], tr_b[i]);
            end else
                $display("  trace of %0d cartridge writes identical", NTRACE);
            compare_io;
            if (bad != 0 || (ndiff != 0 && !stat_only_io)) begin
                $display("FAIL: execution after load diverges");
                errors = errors + 1;
            end else if (ndiff != 0)
                $display("  WARN: only STAT mode differs on the first line after load (sprite evaluation state is not saved upstream)");
        end
    endtask

    // the core must not write to the cartridge while it is held
    always @(posedge CART_WR) if (ss_hold && !ovr_en) fail("core cartridge write while held");

    // ---------------- sequence
    reg saved_mid;
    initial begin
        $display("tb_emu_ss: RAM %0d bytes, trace %0d", RAM_BYTES, NTRACE);
        #2000 reset_n = 1;

        // boot: header capture, then the program runs
        wait (st_flags[0]);   // hdr_valid
        $display("  header captured at %0t: mapper %0d, cram_len %0d, title %s", $time,
                 ss_info[8*8 +: 8], ss_info[32*8 +: 24], ss_info[16*8 +: 6*8]);
        if (ss_info[8*8 +: 8] != 5) fail("mapper class");
        if (ss_info[32*8 +: 24] != RAM_BYTES) fail("cram_len");
        #(RUN_US * 1000);
        $display("  running: %0d cartridge writes so far", cart.writes);

        // SAVE
        fork
            cmd(8'd1, 8'd1, 8'd0);
            begin @(posedge ss_hold); #1; snapshot; $display("  snapshot taken at %0t", $time); end
            record(0);
            begin @(negedge ss_hold); compare_mapper_only; end   // mapper restored after SAVE
        join
        wait_state(8'd1, 8'd2, 2000000);
        if (ss_info[5*8+3]) fail("ss_hold still set after SAVE");
        check_image;

        // continue, then LOAD
        #(2000 * 1000);
        fork
            cmd(8'd2, 8'd2, 8'd0);
            begin @(negedge ss_hold); compare_snapshot; $display("  snapshot compared at %0t (errors %0d)", $time, errors); end
            record(1);
        join
        wait_state(8'd2, 8'd4, 2000000);
        compare_trace;

        // LOAD a second time
        #(1000 * 1000);
        fork
            cmd(8'd2, 8'd3, 8'd0);
            begin @(negedge ss_hold); compare_snapshot; end
            record(1);
        join
        wait_state(8'd3, 8'd4, 2000000);
        compare_trace;

        // corrupt the core header in PSRAM: LOAD must be refused (BAD_STATE)
        ram.mem[23'h400000 >> 1] = 16'h0000; ram.mem[(23'h400000 >> 1) + 1] = 16'h0000;
        ram.mem[(23'h400000 >> 1) + 2] = 16'h0000; ram.mem[(23'h400000 >> 1) + 3] = 16'h0000;
        cmd(8'd2, 8'd4, 8'd0);
        wait_state(8'd4, 8'd7, 2000000);
        if (st_err != 5) fail("expected BAD_STATE");
        // and the game must still be running afterwards
        begin : alive
            integer w; w = cart.writes; #(200 * 1000);
            if (cart.writes == w) fail("game not running after refused load");
        end

        if (errors == 0) $display("PASS tb_emu_ss");
        else $display("FAILED tb_emu_ss: %0d errors", errors);
        $finish;
    end

    // the PSRAM image written by SAVE must hold the snapshot (core image layout:
    // 8 byte header, 64 x 8 byte registers, WRAM 32768, VRAM 16384, ...)
    task check_image;
        integer i, first, n; reg [15:0] w; reg [7:0] b;
        begin
            first = -1; n = 0;
            for (i = 0; i < 32768 + 8192; i = i + 1) begin
                w = ram.mem[(23'h400000 + 520 + i) >> 1];
                b = ((520 + i) & 1) ? w[15:8] : w[7:0];
                if (b !== ((i < 32768) ? s_wram[i] : s_vram0[i - 32768])) begin
                    if (first < 0) first = i;
                    n = n + 1;
                end
            end
            if (first >= 0) begin
                $display("FAIL: PSRAM image after SAVE: %0d of %0d WRAM/VRAM0 bytes wrong, first at image offset 0x%h", n, 32768 + 8192, 520 + first);
                errors = errors + 1;
            end else
                $display("  PSRAM image after SAVE matches the snapshot (WRAM + VRAM0)");
        end
    endtask
    task compare_mapper_only;
        begin
            cmp8("ramg", 0, cart.ramg, s_ramg);
            cmp8("rombank", 0, cart.rombank[7:0], s_rombank[7:0]);
            cmp8("rambank", 0, cart.rambank, s_rambank);
        end
    endtask

    // progress
    initial forever begin
        #(5000 * 1000);
        $display("  t=%0d ms state %0d err %0d seq %0d flags %h hold %b writes %0d", $time / 1000000,
                 st_state, st_err, st_seq, st_flags, ss_hold, cart.writes);
    end
endmodule
