// Simulation model of eReg_SavestateV (src/rtl/EMU/CORE/bus_savestates.vhd)
// for the Verilog instances. Same behaviour as the VHDL entity.
module eReg_SavestateV #(
    parameter integer index = 0,
    parameter integer Adr   = 0,
    parameter integer upper = 63,
    parameter integer lower = 0,
    parameter [63:0]  def   = 64'd0
)
(
    input              clk,
    input      [63:0]  BUS_Din,
    input      [9:0]   BUS_Adr,
    input              BUS_wren,
    input              BUS_rst,
    output     [63:0]  BUS_Dout,
    input  [upper:lower] Din,
    output [upper:lower] Dout
);
    reg [upper:lower] Dout_buffer = def[upper:lower];
    wire hit = (BUS_Adr == Adr + index);

    always @(posedge clk) begin
        if (BUS_rst)
            Dout_buffer <= def[upper:lower];
        else if (hit && BUS_wren)
            Dout_buffer <= BUS_Din[upper:lower];
    end

    assign Dout = Dout_buffer;

    reg [63:0] din_ext;
    integer i;
    always @* begin
        din_ext = 64'd0;
        for (i = lower; i <= upper; i = i + 1)
            din_ext[i] = Din[i];
    end
    assign BUS_Dout = hit ? din_ext : 64'd0;
endmodule
