// Realistic PSRAM subsystem model for the save state simulation:
//  * mpr_arbiter: line-by-line Verilog port of src/rtl/BSP/MultiPortRamCtrl.vhd
//    (request latching, round robin, lastIndex based routing, din mux)
//  * psram_ctrl_model: the port-side behaviour of src/rtl/BSP/PSRAMController.vhd
//    (ready only in IDLE, step counter, write latency, writeburst, combinational
//    writeNext, row crossing pause on writes, registered done/dout_valid). The
//    PSRAM device itself is a plain array.
//  * traffic generators for the other ports (OSD over QSPI, panel/OSD readers,
//    framebuffer writer), so the save state port competes like on hardware.
`timescale 1ns/1ps

module psram_ctrl_model #(
    parameter integer WRITELATENCY = 5,
    parameter integer READLATENCY  = 12,
    parameter integer READGAPS     = 1
)
(
    input             clk,
    input             req_read,
    input             req_write,
    input      [22:0] addr,
    input      [15:0] din,
    input      [10:0] burst_length,
    output            ready,
    output            writeNext,
    output reg [15:0] dout = 0,
    output reg        dout_valid = 0,
    output reg        done = 0
);
    reg [15:0] mem [0:4194303];   // 8 MB, 16-bit words, [7:0] = lower byte address

    localparam S_IDLE = 0, S_READING = 1, S_READVAL = 2, S_WRITING = 3, S_WRITE_NEWROW = 4;
    reg [2:0]  state = S_IDLE;
    reg [3:0]  step = 0;
    reg        writeburst = 0;
    reg [10:0] burst_count = 0;
    reg [8:0]  row_count = 0;
    reg [21:0] waddr = 0;          // word address of the next data word
    integer    rlat = 0;
    integer    seed = 1;

    assign ready     = (state == S_IDLE);
    assign writeNext = (state == S_WRITING) && writeburst && (burst_count > 2);

    always @(posedge clk) begin
        done       <= 1'b0;
        dout_valid <= 1'b0;
        if (step < 15) step <= step + 1;

        case (state)
        S_IDLE: begin
            writeburst  <= 1'b0;
            burst_count <= burst_length;
            row_count   <= 9'h1FF - addr[9:1];
            waddr       <= addr[22:1];
            if (req_read | req_write) begin
                state <= req_read ? S_READING : S_WRITING;
                step  <= 1;
                rlat  <= 0;
            end
        end

        S_READING: begin
            rlat <= rlat + 1;
            if (rlat >= READLATENCY) state <= S_READVAL;
        end

        S_READVAL: begin
            if (!READGAPS || ($random(seed) & 3) != 0) begin
                dout_valid <= 1'b1;
                dout       <= mem[waddr];
                waddr      <= waddr + 1;
                if (burst_count <= 2) begin
                    state <= S_IDLE;
                    done  <= 1'b1;
                end else
                    burst_count <= burst_count - 2;
            end
        end

        S_WRITING: begin
            if (step == 1 + WRITELATENCY) writeburst <= 1'b1;
            if (writeburst) begin
                mem[waddr] <= din;
                waddr      <= waddr + 1;
                row_count  <= row_count - 1;
                if (row_count == 0) begin
                    state      <= S_WRITE_NEWROW;
                    writeburst <= 1'b0;
                    step       <= 0;
                end
                if (burst_count <= 2) begin
                    state <= S_IDLE;
                    done  <= 1'b1;
                end else
                    burst_count <= burst_count - 2;
            end
        end

        S_WRITE_NEWROW: begin
            if (step == 4) begin
                state <= S_WRITING;
                step  <= 1;
            end
        end
        endcase
    end
endmodule

// MultiPortRamCtrl.vhd, translated statement by statement.
module mpr_arbiter #(
    parameter integer N = 7
)
(
    input              clk,
    input              rst,
    input  [N-1:0]     req,
    input  [N-1:0]     rnw,
    input  [N*23-1:0]  addr_i,
    input  [N*16-1:0]  din_i,
    input  [N*11-1:0]  blen_i,
    output reg [N-1:0] out_done,
    output reg [N-1:0] out_dout_valid,
    output reg [N-1:0] out_writeNext,
    output [15:0]      dout,
    // controller side
    output reg         req_read = 0,
    output reg         req_write = 0,
    output reg [22:0]  addr = 0,
    output     [15:0]  din,
    output reg [10:0]  burst_length = 0,
    input              ram_ready,
    input              writeNext,
    input              done,
    input              dout_valid
);
    localparam IDLE = 0, WAITRAM = 1;
    reg        state = IDLE;
    integer    rrb = 0;
    reg [N:0]  req_latched = 0;
    integer    lastIndex = 0;

    assign din = din_i[lastIndex*16 +: 16];

    integer i;
    always @* begin
        out_done = 0; out_dout_valid = 0; out_writeNext = 0;
        if (state == WAITRAM) begin
            if (done)       out_done[lastIndex]       = 1'b1;
            if (dout_valid) out_dout_valid[lastIndex] = 1'b1;
            if (writeNext)  out_writeNext[lastIndex]  = 1'b1;
        end
    end

    reg     activeRequest;
    integer activeIndex;
    always @(posedge clk) begin
        req_read  <= 1'b0;
        req_write <= 1'b0;

        activeRequest = 1'b0;
        activeIndex   = 0;
        for (i = 0; i < N; i = i + 1) begin
            if (req[i]) req_latched[i] <= 1'b1;
            if (req[i] || req_latched[i]) begin
                activeRequest = 1'b1;
                activeIndex   = i;
            end
        end
        if (req_latched[rrb]) activeIndex = rrb;

        if (rst) begin
            state       <= IDLE;
            req_latched <= 0;
        end else begin
            case (state)
            IDLE: begin
                lastIndex <= activeIndex;
                rrb <= (rrb < N - 1) ? rrb + 1 : 0;
                if (activeRequest && ram_ready) begin
                    state <= WAITRAM;
                    req_latched[activeIndex] <= 1'b0;
                    if (rnw[activeIndex]) req_read <= 1'b1; else req_write <= 1'b1;
                    burst_length <= blen_i[activeIndex*11 +: 11];
                    addr         <= addr_i[activeIndex*23 +: 23];
                end
            end
            WAITRAM: if (done) state <= IDLE;
            endcase
        end
    end
endmodule

// A port that issues bursts periodically: models the panel / OSD readers
// (reads) and the framebuffer / QSPI OSD writers (writes, data from a counter
// that advances on the request and on every writeNext, like a standard FIFO).
module traffic_port #(
    parameter        RNW     = 1,
    parameter [10:0] BLEN    = 11'd320,
    parameter [22:0] BASE    = 23'h0,
    parameter [22:0] STRIDE  = 23'd320,
    parameter integer COUNT  = 144,       // bursts before the address wraps to BASE
    parameter integer PERIOD = 2000,      // clk cycles between requests
    parameter integer PHASE  = 0
)
(
    input             clk,
    input             enable,
    output reg        req = 0,
    output            rnw,
    output reg [22:0] addr = BASE,
    output reg [15:0] wdata = 0,
    output     [10:0] blen,
    input             writeNext,
    input             done
);
    assign rnw  = RNW;
    assign blen = BLEN;
    integer t = PHASE, n = 0;
    reg busy = 0;
    always @(posedge clk) begin
        req <= 1'b0;
        if (writeNext) wdata <= wdata + 1;
        if (done) begin
            busy <= 1'b0;
            n    = n + 1;
            if (n == COUNT) begin n = 0; addr <= BASE; end else addr <= addr + STRIDE;
        end
        t = t + 1;
        if (enable && !busy && t >= PERIOD) begin
            t     = 0;
            req   <= 1'b1;
            busy  <= 1'b1;
            wdata <= wdata + 1;
        end
    end
endmodule
