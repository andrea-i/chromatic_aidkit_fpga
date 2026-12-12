// ss_spi_link.v
//
// Chromatic save state: SPI slave link to the ESP32 on the spare "I2S" pins.
// SPI mode 0 (SCK idle low, MOSI sampled on rising edge, MISO changes on the
// falling edge), MSB first, CS active low.
//
// Every transaction starts with an 8-bit command and a 24-bit address:
//   0x01 FETCH  addr          : copy 1 KB PSRAM[addr] -> read buffer (after CS high)
//   0x02 READ   (addr ignored): 8 dummy clocks, then 1 status byte + 1024 data bytes
//   0x03 WRITE  addr + 1024 B : data -> write buffer; PSRAM[addr] <- buffer after CS high
//                               (addr must be >= 0x400000 and 1 KB aligned)
//   0x04 INFO   (addr ignored): 8 dummy clocks, then INFO_BYTES bytes from `info`
//   0x05 SSCMD  {op,seq,arg}  : save state command to ss_ctrl (after CS high)
//
// Status byte: {busy, err, done_count[5:0]}. done_count increments when a
// FETCH, WRITE or SSCMD has been executed; err is set when the last one was
// rejected. The MCU waits for busy == 0 and the expected done_count.
//
// The SCK-side logic runs directly on SCK (it only toggles during a
// transaction); the PSRAM side runs on xClk. Two 512x16 buffers (one per
// direction) cross between the domains. Command, address and buffer contents
// are stable whenever the other side reads them (sequenced by CS).

module ss_spi_link #(
    parameter INFO_BYTES = 40
)
(
    // SPI pins (synchronous to the MCU's SCK)
    input               sck,
    input               cs_n,
    input               mosi,
    output              miso,

    // quasi-static information shown by INFO (sampled per byte)
    input  [8*INFO_BYTES-1:0] info,

    // xClk side
    input               xClk,
    input               xRamReady,
    output reg          xReq = 1'b0,
    output reg          xRnW = 1'b1,
    output reg [22:0]   xAddr = 23'd0,
    output     [15:0]   xDin,
    output     [10:0]   xBurstLength,
    input               xWriteNext,
    input               xDoutValid,
    input      [15:0]   xDout,
    input               xDone,

    // save state command (xClk domain): cmd_t toggles once per SSCMD
    output reg          cmd_t = 1'b0,
    output reg [7:0]    cmd_op = 8'd0,
    output reg [7:0]    cmd_seq = 8'd0,
    output reg [7:0]    cmd_arg = 8'd0
);

    localparam [7:0] CMD_FETCH = 8'h01;
    localparam [7:0] CMD_READ  = 8'h02;
    localparam [7:0] CMD_WRITE = 8'h03;
    localparam [7:0] CMD_INFO  = 8'h04;
    localparam [7:0] CMD_SSCMD = 8'h05;

    assign xBurstLength = 11'd1024;

    // =================================================================
    // buffers
    // =================================================================
    reg [15:0] rbuf [0:511];   // PSRAM -> MCU  (written in xClk, read in SCK)
    reg [15:0] wbuf [0:511];   // MCU -> PSRAM  (written in SCK, read in xClk)

    // =================================================================
    // SCK domain
    // =================================================================
    reg [15:0] bitcnt = 16'd0;         // rising edges seen in this transaction
    always @(posedge sck or posedge cs_n) begin
        if (cs_n)
            bitcnt <= 16'd0;
        else if (bitcnt != 16'hFFFF)
            bitcnt <= bitcnt + 16'd1;
    end

    reg  [31:0] s_sh = 32'd0;
    reg  [7:0]  s_cmd = 8'd0;
    reg  [23:0] s_addr = 24'd0;
    reg         s_hdr_t = 1'b0;        // toggles for every complete command header
    reg  [7:0]  s_wlow = 8'd0;
    reg         s_wfull = 1'b0;        // all 1024 bytes of a WRITE were received
    reg  [1:0]  s_status_sync = 2'd0;
    reg  [7:0]  s_next = 8'hFF;
    reg  [15:0] s_rq = 16'd0;

    wire [7:0]  s_byte_in  = {s_sh[6:0], mosi};
    wire [15:0] s_wpos     = bitcnt - 16'd32;          // WRITE data bit position
    wire [15:0] s_rpos     = bitcnt - 16'd40;          // READ data bit position
    wire [8:0]  s_rbuf_ra  = s_rpos[12:4];
    wire [15:0] s_dpos     = bitcnt - 16'd33;
    wire [12:0] s_d        = s_dpos[15:3];              // response byte index
    wire [12:0] s_dm1      = s_d - 13'd1;
    wire        s_wbyte_end = (s_cmd == CMD_WRITE) && (bitcnt >= 16'd39) && (bitcnt[2:0] == 3'd7) && (s_wpos[15:3] < 13'd1024);

    // status from the xClk domain
    reg         x_busy = 1'b0;
    reg         x_err  = 1'b0;
    reg  [5:0]  x_done_cnt = 6'd0;
    wire [7:0]  x_status = {x_busy, x_err, x_done_cnt};
    reg  [7:0]  s_status0 = 8'd0, s_status1 = 8'd0;

    always @(posedge sck) begin
        s_sh <= {s_sh[30:0], mosi};
        s_status0 <= x_status;
        s_status1 <= s_status0;

        // command header
        if (bitcnt == 16'd31) begin
            {s_cmd, s_addr} <= {s_sh[30:0], mosi};
            s_hdr_t <= ~s_hdr_t;
            s_wfull <= 1'b0;
        end

        // WRITE payload: assemble little-endian 16-bit words
        if (s_wbyte_end) begin
            if (~s_wpos[3])
                s_wlow <= s_byte_in;
            if (s_wpos[15:3] == 13'd1023)
                s_wfull <= 1'b1;
        end

        // response byte d is prepared at bitcnt == 33 + 8*d
        if (bitcnt >= 16'd33 && bitcnt[2:0] == 3'd1) begin
            if (s_cmd == CMD_READ)
                s_next <= (s_d == 13'd0) ? s_status1 : (s_dm1[0] ? s_rq[15:8] : s_rq[7:0]);
            else if (s_cmd == CMD_INFO)
                s_next <= (s_d == 13'd1)        ? s_status1 :
                          (s_d < INFO_BYTES)    ? info[8*s_d +: 8] : 8'hFF;
            else
                s_next <= 8'hFF;
        end
    end

    // buffer ports on SCK (simple dual-port RAMs, one clock per port)
    always @(posedge sck)
        if (s_wbyte_end & s_wpos[3])
            wbuf[s_wpos[12:4]] <= {s_byte_in, s_wlow};

    always @(posedge sck)
        s_rq <= rbuf[s_rbuf_ra];

    // MISO: response byte d is shifted out starting at the falling edge after
    // rising edge 39 + 8*d (bitcnt == 40 + 8*d), i.e. after 8 dummy clocks.
    reg [7:0] s_tx = 8'hFF;
    always @(negedge sck or posedge cs_n) begin
        if (cs_n)
            s_tx <= 8'hFF;
        else if (bitcnt >= 16'd40 && bitcnt[2:0] == 3'd0)
            s_tx <= s_next;
        else
            s_tx <= {s_tx[6:0], 1'b1};
    end
    assign miso = s_tx[7];

    // =================================================================
    // xClk domain
    // =================================================================
    reg  [3:0]  x_cs_sr  = 4'hF;
    reg  [2:0]  x_hdr_sync = 3'd0;
    reg         x_hdr_seen = 1'b0;
    reg  [7:0]  x_cmd  = 8'd0;
    reg  [23:0] x_addr = 24'd0;
    reg         x_wfull = 1'b0;

    localparam X_IDLE = 2'd0, X_START = 2'd1, X_REQ = 2'd2, X_WAIT = 2'd3;
    reg  [1:0]  x_state = X_IDLE;
    reg  [8:0]  x_ridx = 9'd0;
    reg  [8:0]  x_widx = 9'd0;
    reg  [15:0] x_wq = 16'd0;

    wire        x_fetch_ok = (x_addr[9:0] == 10'd0);
    wire        x_write_ok = x_addr[22] && (x_addr[9:0] == 10'd0) && x_wfull;

    // write buffer read-ahead: the controller takes the next word one cycle
    // after asserting writeNext, so address the following word immediately.
    wire [8:0]  x_wbuf_ra = (x_state == X_WAIT && ~xRnW && xWriteNext) ? x_widx + 9'd1 : x_widx;
    assign xDin = x_wq;

    always @(posedge xClk)
        x_wq <= wbuf[x_wbuf_ra];

    wire x_rbuf_we = (x_state == X_WAIT) && xRnW && xDoutValid;
    always @(posedge xClk)
        if (x_rbuf_we)
            rbuf[x_ridx] <= xDout;

    always @(posedge xClk) begin
        xReq       <= 1'b0;
        x_cs_sr    <= {x_cs_sr[2:0], cs_n};
        x_hdr_sync <= {x_hdr_sync[1:0], s_hdr_t};

        case (x_state)
            X_IDLE: begin
                x_ridx <= 9'd0;
                x_widx <= 9'd0;
                // CS went high after a transaction with a complete header
                if (x_cs_sr[3:2] == 2'b01 && (x_hdr_sync[2] != x_hdr_seen)) begin
                    x_hdr_seen <= x_hdr_sync[2];
                    x_cmd      <= s_cmd;
                    x_addr     <= s_addr;
                    x_wfull    <= s_wfull;
                    x_state    <= X_START;
                    x_busy     <= 1'b1;
                end
            end

            X_START: begin
                case (x_cmd)
                    CMD_FETCH, CMD_WRITE: begin
                        if ((x_cmd == CMD_FETCH) ? x_fetch_ok : x_write_ok) begin
                            x_err   <= 1'b0;
                            xRnW    <= (x_cmd == CMD_FETCH);
                            xAddr   <= x_addr[22:0];
                            x_state <= X_REQ;
                        end else begin
                            x_err      <= 1'b1;
                            x_busy     <= 1'b0;
                            x_done_cnt <= x_done_cnt + 6'd1;
                            x_state    <= X_IDLE;
                        end
                    end
                    CMD_SSCMD: begin
                        cmd_op     <= x_addr[23:16];
                        cmd_seq    <= x_addr[15:8];
                        cmd_arg    <= x_addr[7:0];
                        cmd_t      <= ~cmd_t;
                        x_err      <= 1'b0;
                        x_busy     <= 1'b0;
                        x_done_cnt <= x_done_cnt + 6'd1;
                        x_state    <= X_IDLE;
                    end
                    default: begin
                        // READ / INFO / unknown: nothing to execute
                        x_busy  <= 1'b0;
                        x_state <= X_IDLE;
                    end
                endcase
            end

            X_REQ: begin
                if (xRamReady) begin
                    xReq    <= 1'b1;   // exactly one cycle
                    x_state <= X_WAIT;
                end
            end

            X_WAIT: begin
                if (x_rbuf_we)
                    x_ridx <= x_ridx + 9'd1;
                if (~xRnW && xWriteNext)
                    x_widx <= x_widx + 9'd1;
                if (xDone) begin
                    x_state    <= X_IDLE;
                    x_busy     <= 1'b0;
                    x_done_cnt <= x_done_cnt + 6'd1;
                end
            end
        endcase
    end

endmodule
