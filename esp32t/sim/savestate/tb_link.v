// Testbench: ss_spi_link + ss_psram_bridge on a behavioural PSRAM port model.
//  1. WRITE 1 KB at 0x400000 over SPI, FETCH + READ it back
//  2. bridge writes 64-bit words, read through the link (byte order)
//  3. bridge reads back what the link wrote
//  4. rejected WRITE (below 0x400000, misaligned) sets err
//  5. SSCMD delivers op/seq/arg with a cmd_t toggle
//  6. INFO returns the info vector with the status in byte 1
`timescale 1ns/1ps
module tb_link;
    reg xClk = 0, hClk = 0;
    always #7.45  xClk = ~xClk;    // ~67 MHz
    always #29.8  hClk = ~hClk;    // ~16.8 MHz

    reg sck = 0, cs_n = 1, mosi = 0;
    wire miso;

    // ports: 0 = bridge, 1 = link
    wire [1:0] req, rnw, wnext, done, dval;
    wire [45:0] addr;
    wire [31:0] din;
    wire [21:0] blen;
    wire [15:0] dout;

    psram_port_model #(.NPORTS(2)) ram (
        .clk(xClk), .req(req), .rnw(rnw), .addr(addr), .din(din), .burst_length(blen),
        .writeNext(wnext), .done(done), .dout_valid(dval), .dout(dout));

    reg         h_req = 0, h_rnw = 0;
    reg  [22:0] h_addr = 0;
    reg  [63:0] h_wdata = 0;
    wire        h_done, h_busy;
    wire [63:0] h_rdata;

    ss_psram_bridge br (
        .hClk(hClk), .h_req(h_req), .h_rnw(h_rnw), .h_addr(h_addr), .h_wdata(h_wdata),
        .h_done(h_done), .h_rdata(h_rdata), .h_busy(h_busy),
        .xClk(xClk), .xRamReady(1'b1), .xReq(req[0]), .xRnW(rnw[0]), .xAddr(addr[22:0]),
        .xDin(din[15:0]), .xBurstLength(blen[10:0]), .xWriteNext(wnext[0]),
        .xDoutValid(dval[0]), .xDout(dout), .xDone(done[0]));

    reg [319:0] info;
    wire cmd_t;
    wire [7:0] cmd_op, cmd_seq, cmd_arg;

    ss_spi_link #(.INFO_BYTES(40)) link (
        .sck(sck), .cs_n(cs_n), .mosi(mosi), .miso(miso), .info(info),
        .xClk(xClk), .xRamReady(1'b1), .xReq(req[1]), .xRnW(rnw[1]), .xAddr(addr[45:23]),
        .xDin(din[31:16]), .xBurstLength(blen[21:11]), .xWriteNext(wnext[1]),
        .xDoutValid(dval[1]), .xDout(dout), .xDone(done[1]),
        .cmd_t(cmd_t), .cmd_op(cmd_op), .cmd_seq(cmd_seq), .cmd_arg(cmd_arg));

    integer errors = 0;
    integer i;
    reg [7:0] txbuf [0:1023];
    reg [7:0] rxbuf [0:1024];

    // ---------------- SPI master (mode 0, 16 MHz) ----------------
    localparam real HALF = 31.25;
    task spi_byte(input [7:0] o, output [7:0] r);
        integer b;
        begin
            for (b = 7; b >= 0; b = b - 1) begin
                mosi = o[b];
                #HALF sck = 1; r[b] = miso;
                #HALF sck = 0;
            end
        end
    endtask

    task spi_hdr(input [7:0] cmd, input [23:0] a);
        reg [7:0] d;
        begin
            cs_n = 0; #50;
            spi_byte(cmd, d); spi_byte(a[23:16], d); spi_byte(a[15:8], d); spi_byte(a[7:0], d);
        end
    endtask

    task spi_end; begin #50 cs_n = 1; #200; end endtask

    // read transaction: 8 dummy clocks + n bytes into rxbuf
    task spi_rd(input [7:0] cmd, input integer n);
        reg [7:0] d;
        integer k;
        begin
            spi_hdr(cmd, 24'd0);
            spi_byte(8'hFF, d);
            for (k = 0; k < n; k = k + 1) begin spi_byte(8'hFF, d); rxbuf[k] = d; end
            spi_end;
        end
    endtask

    task spi_wr(input [23:0] a);
        reg [7:0] d;
        integer k;
        begin
            spi_hdr(8'h03, a);
            for (k = 0; k < 1024; k = k + 1) spi_byte(txbuf[k], d);
            spi_end;
        end
    endtask

    task get_status(output [7:0] st);
        begin spi_rd(8'h02, 1); st = rxbuf[0]; end
    endtask

    // wait until not busy and done count == want
    task wait_done(input [5:0] want, output err);
        reg [7:0] st;
        integer tries;
        begin
            tries = 0;
            get_status(st);
            while ((st[7] || st[5:0] != want) && tries < 100) begin
                #1000; get_status(st); tries = tries + 1;
            end
            if (tries >= 100) begin $display("FAIL: timeout waiting for done %0d (status %h)", want, st); errors = errors + 1; end
            err = st[6];
        end
    endtask

    task check(input cond, input [8*64-1:0] msg);
        if (!cond) begin $display("FAIL: %0s", msg); errors = errors + 1; end
    endtask

    // ---------------- bridge helpers (hClk) ----------------
    task br_write(input [22:0] a, input [63:0] d);
        begin
            @(posedge hClk); h_req <= 1; h_rnw <= 0; h_addr <= a; h_wdata <= d;
            @(posedge hClk); h_req <= 0;
            @(posedge hClk); while (!h_done) @(posedge hClk);
        end
    endtask
    task br_read(input [22:0] a, output [63:0] d);
        begin
            @(posedge hClk); h_req <= 1; h_rnw <= 1; h_addr <= a;
            @(posedge hClk); h_req <= 0;
            @(posedge hClk); while (!h_done) @(posedge hClk);
            d = h_rdata;
        end
    endtask

    reg [5:0] dc = 0;
    reg e;
    reg [63:0] q;
    reg prev_cmd_t;

    initial begin
        for (i = 0; i < 40; i = i + 1) info[8*i +: 8] = 8'h30 + i;
        #500;

        // 1. WRITE + FETCH + READ
        for (i = 0; i < 1024; i = i + 1) txbuf[i] = (i * 7 + 3) ^ (i >> 8);
        spi_wr(24'h400400);
        dc = dc + 1; wait_done(dc, e); check(!e, "write rejected");
        spi_hdr(8'h01, 24'h400400); spi_end;
        dc = dc + 1; wait_done(dc, e); check(!e, "fetch rejected");
        spi_rd(8'h02, 1025);
        check(rxbuf[0][5:0] == dc && !rxbuf[0][7], "read status byte");
        for (i = 0; i < 1024; i = i + 1)
            if (rxbuf[i+1] !== txbuf[i]) begin
                if (errors < 10) $display("FAIL: readback byte %0d: got %h want %h", i, rxbuf[i+1], txbuf[i]);
                errors = errors + 1;
            end
        check(ram.mem[23'h400400 >> 1] === {txbuf[1], txbuf[0]}, "psram byte order (link write)");
        $display("step 1 done, errors=%0d", errors);

        // 2. bridge write -> link read
        for (i = 0; i < 128; i = i + 1)
            br_write(23'h400800 + i*8, {8'(i*8+7), 8'(i*8+6), 8'(i*8+5), 8'(i*8+4), 8'(i*8+3), 8'(i*8+2), 8'(i*8+1), 8'(i*8)});
        spi_hdr(8'h01, 24'h400800); spi_end;
        dc = dc + 1; wait_done(dc, e); check(!e, "fetch 2 rejected");
        spi_rd(8'h02, 1025);
        for (i = 0; i < 1024; i = i + 1)
            if (rxbuf[i+1] !== 8'(i)) begin
                if (errors < 10) $display("FAIL: bridge->link byte %0d: got %h", i, rxbuf[i+1]);
                errors = errors + 1;
            end
        $display("step 2 done, errors=%0d", errors);

        // 3. bridge reads what the link wrote
        for (i = 0; i < 128; i = i + 1) begin
            br_read(23'h400400 + i*8, q);
            if (q !== {txbuf[i*8+7], txbuf[i*8+6], txbuf[i*8+5], txbuf[i*8+4], txbuf[i*8+3], txbuf[i*8+2], txbuf[i*8+1], txbuf[i*8]}) begin
                if (errors < 10) $display("FAIL: bridge read %0d: %h", i, q);
                errors = errors + 1;
            end
        end
        $display("step 3 done, errors=%0d", errors);

        // 4. rejected writes / fetch
        spi_wr(24'h3FFC00);
        dc = dc + 1; wait_done(dc, e); check(e, "write below 0x400000 accepted");
        check(ram.mem[23'h3FFC00 >> 1] === 16'hxxxx, "protected area written");
        spi_wr(24'h400010);
        dc = dc + 1; wait_done(dc, e); check(e, "misaligned write accepted");
        // short write (CS raised early) must be rejected
        spi_hdr(8'h03, 24'h401000);
        begin : short
            reg [7:0] d; spi_byte(8'hAA, d); spi_byte(8'h55, d);
        end
        spi_end;
        dc = dc + 1; wait_done(dc, e); check(e, "short write accepted");
        spi_hdr(8'h01, 24'h400401); spi_end;
        dc = dc + 1; wait_done(dc, e); check(e, "misaligned fetch accepted");
        // a good command clears err
        spi_hdr(8'h01, 24'h400000); spi_end;
        dc = dc + 1; wait_done(dc, e); check(!e, "err not cleared");
        $display("step 4 done, errors=%0d", errors);

        // 5. SSCMD
        prev_cmd_t = cmd_t;
        spi_hdr(8'h05, 24'h02A57E); spi_end;
        dc = dc + 1; wait_done(dc, e);
        check(cmd_t !== prev_cmd_t, "cmd_t not toggled");
        check(cmd_op == 8'h02 && cmd_seq == 8'hA5 && cmd_arg == 8'h7E, "sscmd fields");
        $display("step 5 done, errors=%0d", errors);

        // 6. INFO
        spi_rd(8'h04, 40);
        for (i = 0; i < 40; i = i + 1)
            if (i != 1 && rxbuf[i] !== 8'h30 + i) begin
                $display("FAIL: info byte %0d = %h", i, rxbuf[i]); errors = errors + 1;
            end
        check(rxbuf[1][5:0] == dc, "info status byte");
        $display("step 6 done, errors=%0d", errors);

        // 7. idle MISO is high while CS is high
        check(miso === 1'b1, "miso idle");

        if (errors == 0) $display("PASS tb_link");
        else $display("FAILED tb_link: %0d errors", errors);
        $finish;
    end

    initial begin #20000000; $display("FAIL: global timeout"); $finish; end
endmodule
