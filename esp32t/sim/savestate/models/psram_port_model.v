// Behavioural model of MultiPortRamCtrl + PSRAMController as seen by the ports
// (src/rtl/BSP/MultiPortRamCtrl.vhd, PSRAMController.vhd):
//  * request is a pulse, latched; ports are served round robin
//  * address / RnW / burst length are sampled when the port is granted
//  * write: din is sampled in every data cycle; writeNext is combinational and
//    high in every data cycle except the last; done is registered (one cycle
//    after the last data cycle)
//  * read: dout/dout_valid registered, one word per valid (random gaps),
//    done together with the last dout_valid
//  * byte order: din/dout[7:0] is the lower address byte
module psram_port_model #(
    parameter NPORTS  = 2,
    parameter LATENCY = 12,      // cycles from grant to the first data cycle
    parameter GAPS    = 1        // insert idle cycles in read bursts
)
(
    input                       clk,
    input      [NPORTS-1:0]     req,
    input      [NPORTS-1:0]     rnw,
    input      [NPORTS*23-1:0]  addr,
    input      [NPORTS*16-1:0]  din,
    input      [NPORTS*11-1:0]  burst_length,
    output reg [NPORTS-1:0]     writeNext,
    output reg [NPORTS-1:0]     done = 0,
    output reg [NPORTS-1:0]     dout_valid = 0,
    output reg [15:0]           dout = 0
);
    reg [15:0] mem [0:4194303];   // 8 MB

    localparam S_IDLE = 0, S_LAT = 1, S_WR = 2, S_RD = 3, S_END = 4;
    reg [2:0]  state = S_IDLE;
    reg [NPORTS-1:0] latched = 0;
    integer    rr = 0;
    integer    port = 0;
    integer    cnt = 0;
    integer    words = 0;
    integer    widx = 0;
    reg [22:0] base = 0;

    always @* begin
        writeNext = 0;
        if (state == S_WR && widx < words - 1) writeNext[port] = 1'b1;
    end

    integer i, k, p, sel;
    always @(posedge clk) begin
        done       <= 0;
        dout_valid <= 0;
        for (i = 0; i < NPORTS; i = i + 1)
            if (req[i]) latched[i] = 1'b1;   // blocking: visible to the grant below

        case (state)
        S_IDLE: begin
            sel = -1;
            for (k = 0; k < NPORTS; k = k + 1) begin
                p = (rr + k) % NPORTS;
                if (sel < 0 && latched[p]) sel = p;
            end
            rr <= (rr + 1) % NPORTS;
            if (sel >= 0) begin
                latched[sel] = 1'b0;
                port  <= sel;
                base  <= addr[sel*23 +: 23];
                words <= (burst_length[sel*11 +: 11] + 1) / 2;
                widx  <= 0;
                cnt   <= LATENCY;
                state <= rnw[sel] ? (S_LAT | 3'b100) : S_LAT;   // bit2 marks read
            end
        end
        S_LAT, (S_LAT | 3'b100): begin
            if (cnt == 0) state <= state[2] ? S_RD : S_WR;
            else cnt <= cnt - 1;
        end
        S_WR: begin
            mem[(base >> 1) + widx] <= din[port*16 +: 16];
            widx <= widx + 1;
            if (widx == words - 1) begin
                done[port] <= 1'b1;
                state <= S_IDLE;
            end
        end
        S_RD: begin
            if (!(GAPS && ($random & 3) == 0)) begin
                dout <= mem[(base >> 1) + widx];
                dout_valid[port] <= 1'b1;
                widx <= widx + 1;
                if (widx == words - 1) begin
                    done[port] <= 1'b1;
                    state <= S_IDLE;
                end
            end
        end
        default: state <= S_IDLE;
        endcase
    end
endmodule
