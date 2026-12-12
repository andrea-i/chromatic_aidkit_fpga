// Stub of the Gowin DSP primitive used by the audio filters. Audio output is
// not checked by the save state tests, so it just outputs zero.
module MULTALU27X18 #(
    parameter P_SEL = 1'b0, parameter P_ADDSUB = 1'b0, parameter C_SEL = 1'b0,
    parameter ACC_SEL = 1'b0, parameter OREG_CLK = "BYPASS", parameter MULT_RESET_MODE = "SYNC",
    parameter AREG_CLK = "BYPASS", parameter BREG_CLK = "BYPASS", parameter CREG_CLK = "BYPASS",
    parameter DREG_CLK = "BYPASS", parameter DYN_C_SEL = "FALSE", parameter DYN_ACC_SEL = "FALSE",
    parameter [47:0] PRE_LOAD = 48'd0
)
(
    input  [26:0] A, input [25:0] D, input [17:0] B, input [47:0] C,
    output [47:0] DOUT, output [47:0] CASO, output [26:0] SOA,
    input  [26:0] SIA, input [47:0] CASI,
    input PSEL, input ASEL, input CSEL, input CASISEL, input PADDSUB, input ACCSEL,
    input [1:0] ADDSUB, input [1:0] CLK, input [1:0] CE, input [1:0] RESET
);
    assign DOUT = 48'd0;
    assign CASO = 48'd0;
    assign SOA  = 27'd0;
endmodule
