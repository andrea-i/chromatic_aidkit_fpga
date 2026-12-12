// dpramV_shared.v
//
// Chromatic: drop-in replacement for dpramV for the large core RAMs (WRAM, VRAM)
// whose port B is used only by the save state engine.
//
// A true dual-port RAM of this size needs twice the block RAMs on the GW5A-25
// (a 32K x 8 TDP RAM takes 32 BSRAM instead of 16), which does not fit once
// the save state engine is enabled. Port B is only active while the core is
// paused (ce_a stays low in that state), so both ports share one single-port
// RAM: port A owns it on ce_a cycles, port B on all other cycles.
//
// Output timing matches dpramV: q_a / q_b show the data one clock after a read
// on that port and hold it until the next read on the same port.
// Difference to dpramV: a port B access on a ce_a cycle is ignored (port B
// write dropped, port B read not performed). This cannot happen while the core
// is paused.
//
// clock_b must be the same clock as clock_a.

module dpramV_shared #(
    parameter   addr_width  =   8,
    parameter   data_width  =   8
    )(
    input   clock_a,
    input   ce_a,
    input   [addr_width-1:0]    address_a,
    input   [data_width-1:0]    data_a,
    input                       wren_a,
    output  [data_width-1:0]    q_a,

    input   clock_b,                        // unused, must equal clock_a
    input   [addr_width-1:0]    address_b,
    input   [data_width-1:0]    data_b,
    input                       wren_b,
    output  [data_width-1:0]    q_b
);

    reg [data_width-1:0]    dpram [2**addr_width-1:0];

    wire                    sel_a = ce_a;
    wire [addr_width-1:0]   addr  = sel_a ? address_a : address_b;
    wire                    we    = sel_a ? wren_a    : wren_b;
    wire [data_width-1:0]   din   = sel_a ? data_a    : data_b;

    reg  [data_width-1:0]   q_raw;

    always @(posedge clock_a)
        if (we)
            dpram[addr] <= din;
        else
            q_raw <= dpram[addr];

    // which port the last read belonged to
    reg rd_a_d = 1'b0;
    reg rd_b_d = 1'b0;
    always @(posedge clock_a) begin
        rd_a_d <=  sel_a & ~wren_a;
        rd_b_d <= ~sel_a & ~wren_b;
    end

    reg [data_width-1:0] q_a_hold;
    reg [data_width-1:0] q_b_hold;
    always @(posedge clock_a) begin
        if (rd_a_d) q_a_hold <= q_raw;
        if (rd_b_d) q_b_hold <= q_raw;
    end

    assign q_a = rd_a_d ? q_raw : q_a_hold;
    assign q_b = rd_b_d ? q_raw : q_b_hold;

endmodule
