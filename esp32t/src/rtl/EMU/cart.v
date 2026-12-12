// cart.v
//`include "header.vh"

module cart
(
    input               hclk,
    input               pclk,
    input               ce,
    input               ce_2x,
    input               gbreset,
    input               cpu_speed,
    input               cpu_halt,
    input               cpu_stop,
    input               DMA_on,
    input               hdma_active,
    input               wr,
    input               rd,
    input   [15:0]      a,
    input   [7:0]       CART_DOUT,
    input               nCS,
    input   [2:0]       TSTATEo,

    // Chromatic save state: ss_cart_engine owns the bus while ovr_en is high
    // (core paused or in reset). The core's bus registers keep their stock logic;
    // the override is selected after them, so it adds no logic to the
    // timing-critical CPU -> bus register paths.
    input               ovr_en,
    input   [15:0]      ovr_a,
    input               ovr_rd,
    input               ovr_wr,
    input               ovr_cs,
    input               ovr_dir,
    input   [7:0]       ovr_dout,
    input               ovr_phi,

    output      [15:0]  CART_A,
    output              CART_CLK,
    output              CART_CS,
    input   [7:0]       CART_D_IN,
    output  [7:0]       CART_D_OUT,
    output              CART_RD,
    output              CART_WR,
    output              CART_DATA_DIR_E,
    output  reg [7:0]   CART_DIN_r1
);

    // stock bus registers (driven by the core)
    reg         c_dir = 1'd0;
    reg         c_rd  = 1'd1;
    reg         c_wr  = 1'd1;
    reg         c_cs  = 1'd1;
    reg         c_phi = 1'd0;
    reg [7:0]   c_dout;
    reg [15:0]  c_a;

    assign CART_DATA_DIR_E = ~(ovr_en ? ovr_dir  : c_dir);
    assign CART_A          =   ovr_en ? ovr_a    : c_a;
    assign CART_RD         =   ovr_en ? ovr_rd   : c_rd;
    assign CART_WR         =   ovr_en ? ovr_wr   : c_wr;
    assign CART_CS         =   ovr_en ? ovr_cs   : c_cs;
    assign CART_CLK        =   ovr_en ? ovr_phi  : c_phi;
    assign CART_D_OUT      =   ovr_en ? ovr_dout : c_dout;

    wire [7:0]  CART_DIN; 
    assign CART_DIN = CART_D_IN;
    always@(negedge pclk)
    begin
        if (rd | DMA_on) CART_DIN_r1 <= CART_DIN;
    end

    reg [3:0] counter;
    wire auplow = (counter == 3)&~cpu_speed;
    wire auphigh = (counter == 1)&cpu_speed;
    wire aup = auplow | auphigh;
    always@(posedge pclk)
        if(aup|cpu_stop|~cpu_halt|DMA_on)
            c_a <= a;
    
    reg DMA_on_r1;
    always@(posedge hclk)
        DMA_on_r1 <= DMA_on;
    
    reg p1;
    reg p2;
    reg [1:0] phiCnt;
    always@(posedge hclk)
    begin
        if(gbreset)
        begin
            c_dir <= 1'b0;
            c_rd <= 1'd1;
            c_wr <= 1'd1;
            c_cs <= 1'd1;
            counter <= 'd9;
            c_phi     <= 'd0;
        end
        else
        begin
            p1 <= ce_2x&~ce;
            p2 <= ce_2x&ce;
            c_dout <= CART_DOUT;
            // a is valid on first cycle of TSTATE=0, until end of TSTATE=4
            // nCS is valid on first cycle of TSTATE=0, until end of TSTATE=4
            // wr is valid on first cycle of TSTATE=0, until end of TSTATE=4
            // dout is valid on first cycle of TSTATE=2, until ?
                
            // With ~16Mhz we have 16 cycles per low speed cycle
            if(~cpu_speed)
            begin
                if(~cpu_halt | (TSTATEo == 3'd4)&p2)
                    counter <= 'd0;
                else
                    counter <= counter + 1'd1;

                case(counter)
                16'd0:
                begin
                    if(cpu_halt)
                        c_phi     <=   1'd1;
                    c_rd <=   1'd0;
                    c_cs <=   1'd1;
                end
                16'd3:
                begin
//                    CART_A <= a;
                    if(wr)
                        c_rd        <= 1'd1;
                end
                16'd4:
                begin
                    c_cs <= nCS;
                end
                16'd7:
                    if(wr)
                        c_dir   <= 1'd1;
                16'd8:
                begin
                    c_phi             <= 1'd0;
                    if(wr)
                    begin
                        c_wr         <= 1'd0;
                    end
                end
                16'd14:
                begin
                    c_wr         <= 1'd1;
                    c_dir   <=  1'd0;
                end
                endcase
            end
            else
            begin // 8MHz mode
                if(~cpu_halt | cpu_stop | (TSTATEo == 3'd4)&~ce_2x)
                    counter <= 'd0;
                else
                    counter <= counter + 1'd1;
                                       
                    phiCnt <= phiCnt + 1'd1;
                
                case(counter)
                16'd0:
                begin
                    if(cpu_halt & ~cpu_stop) begin
                        if (~hdma_active) begin
                           c_phi     <= 1'd1;
                           phiCnt  <= 2'd0;  
                        end else begin
                           if (phiCnt == 2'd3) begin
                              c_phi <= ~c_phi;
                           end
                        end
                    end
                    c_rd <=   1'd0;
                    c_cs <=   1'd1;
                end
                16'd1:
                begin
                    c_cs <= nCS;
                    if(wr)
                        c_rd        <= 1'd1;
                end
                16'd3:
                    if(wr)
                        c_dir   <= 1'd1;
                16'd4:
                begin
                    c_phi             <= 1'd0;
                    if(wr)
                    begin
                        c_wr         <= 1'd0;
                    end
                end
                16'd7:
                begin
                    c_wr         <= 1'd1;
                    c_dir   <=  1'd0;
                end
                endcase
            end
        end
    end
    
endmodule
