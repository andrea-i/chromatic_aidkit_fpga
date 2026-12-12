// ss_psram_bridge.v
//
// Chromatic save state: single 64-bit (8 byte) PSRAM accesses from the hClk
// (emulator) domain, executed on a dedicated MultiPortRamCtrl port in xClk.
//
// hClk side: hold h_req high for one cycle while idle (h_busy = 0) with
// h_rnw/h_addr/h_wdata valid. h_done pulses for one hClk cycle when the access
// is complete; h_rdata then holds the read data until the next request.
// Byte order: byte k of the 64-bit word lives at PSRAM address h_addr + k.
//
// Clock crossing uses a request/acknowledge toggle pair with two-flop
// synchronizers. The request fields are held stable in hClk until h_done, so
// the xClk side samples them only after the toggle has been synchronized.

module ss_psram_bridge
(
    input               hClk,
    input               h_req,
    input               h_rnw,
    input       [22:0]  h_addr,      // byte address, 8-byte aligned
    input       [63:0]  h_wdata,
    output reg          h_done = 1'b0,
    output reg  [63:0]  h_rdata = 64'd0,
    output              h_busy,

    input               xClk,
    input               xRamReady,   // BIST finished
    output reg          xReq = 1'b0, // one-cycle request to MultiPortRamCtrl
    output              xRnW,
    output      [22:0]  xAddr,
    output      [15:0]  xDin,
    output      [10:0]  xBurstLength,
    input               xWriteNext,
    input               xDoutValid,
    input       [15:0]  xDout,
    input               xDone
);

    // ---------------------------------------------------------------- hClk
    reg         h_req_t   = 1'b0;
    reg         h_pending = 1'b0;
    reg         h_rnw_r   = 1'b0;
    reg [22:0]  h_addr_r  = 23'd0;
    reg [63:0]  h_wdata_r = 64'd0;
    reg [2:0]   h_ack_sync = 3'd0;
    reg [63:0]  x_rdata;
    reg         x_ack_t = 1'b0;

    assign h_busy = h_pending;

    always @(posedge hClk) begin
        h_done     <= 1'b0;
        h_ack_sync <= {h_ack_sync[1:0], x_ack_t};

        if (~h_pending) begin
            if (h_req) begin
                h_rnw_r   <= h_rnw;
                h_addr_r  <= {h_addr[22:3], 3'b000};
                h_wdata_r <= h_wdata;
                h_req_t   <= ~h_req_t;
                h_pending <= 1'b1;
            end
        end else if (h_ack_sync[2] ^ h_ack_sync[1]) begin
            h_pending <= 1'b0;
            h_done    <= 1'b1;
            h_rdata   <= x_rdata;
        end
    end

    // ---------------------------------------------------------------- xClk
    reg [2:0]   x_req_sync = 3'd0;
    reg         x_active   = 1'b0;
    reg         x_wait     = 1'b0;   // request issued, waiting for xDone
    reg         x_rnw;
    reg [22:0]  x_addr;
    reg [63:0]  x_wdata;
    reg [1:0]   x_idx;

    assign xRnW         = x_rnw;
    assign xAddr        = x_addr;
    assign xBurstLength = 11'd8;
    assign xDin         = (x_idx == 2'd0) ? x_wdata[15: 0] :
                          (x_idx == 2'd1) ? x_wdata[31:16] :
                          (x_idx == 2'd2) ? x_wdata[47:32] :
                                            x_wdata[63:48];

    always @(posedge xClk) begin
        xReq       <= 1'b0;
        x_req_sync <= {x_req_sync[1:0], h_req_t};

        if (~x_active) begin
            if (x_req_sync[2] ^ x_req_sync[1]) begin
                x_active <= 1'b1;
                x_wait   <= 1'b0;
                x_rnw    <= h_rnw_r;
                x_addr   <= h_addr_r;
                x_wdata  <= h_wdata_r;
                x_idx    <= 2'd0;
            end
        end else if (~x_wait) begin
            if (xRamReady) begin
                xReq   <= 1'b1;
                x_wait <= 1'b1;
            end
        end else begin
            if (xWriteNext)
                x_idx <= x_idx + 2'd1;
            if (xDoutValid) begin
                case (x_idx)
                    2'd0: x_rdata[15: 0] <= xDout;
                    2'd1: x_rdata[31:16] <= xDout;
                    2'd2: x_rdata[47:32] <= xDout;
                    2'd3: x_rdata[63:48] <= xDout;
                endcase
                x_idx <= x_idx + 2'd1;
            end
            if (xDone) begin
                x_active <= 1'b0;
                x_ack_t  <= ~x_ack_t;
            end
        end
    end

endmodule
