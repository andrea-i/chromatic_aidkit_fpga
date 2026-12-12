// Behavioural MBC5 cartridge (ROM from rom.hex, battery RAM up to 128 KB).
// Writes are taken on the rising edge of WR (as a real MBC does), with the
// address and data the FPGA drives. Reads are asynchronous while RD is low.
module cart_mbc5_model #(
    parameter ROM_BYTES = 65536,
    parameter RAM_BYTES = 32768,
    parameter ROMFILE   = "rom.hex"
)
(
    input  [15:0] A,
    input         RD_n,
    input         WR_n,
    input         CS_n,
    input  [7:0]  D_from_fpga,
    input         fpga_drives,      // FPGA data buffer enabled towards the cart
    output [7:0]  D_to_fpga
);
    reg [7:0] rom [0:ROM_BYTES-1];
    reg [7:0] ram [0:(RAM_BYTES > 0 ? RAM_BYTES : 1)-1];
    initial $readmemh(ROMFILE, rom);

    reg       ramg = 0;
    reg [8:0] rombank = 9'd1;
    reg [3:0] rambank = 4'd0;

    integer writes = 0;             // all write strobes seen (for the testbench)

    wire ram_sel = ~CS_n && (A[15:13] == 3'b101);
    wire [31:0] rom_addr = A[14] ? ({rombank, A[13:0]} % ROM_BYTES) : A[13:0];
    wire [31:0] ram_addr = RAM_BYTES ? ({rambank, A[12:0]} % RAM_BYTES) : 0;

    reg [7:0] rdata;
    always @* begin
        rdata = 8'hFF;
        if (~A[15]) rdata = rom[rom_addr];
        else if (ram_sel && ramg && RAM_BYTES) rdata = ram[ram_addr];
    end
    assign D_to_fpga = (~RD_n) ? rdata : 8'hFF;

    always @(posedge WR_n) begin
        writes = writes + 1;
        if (~A[15]) begin
            case (A[14:12])
                3'd0, 3'd1: ramg <= (D_from_fpga[3:0] == 4'hA);
                3'd2:       rombank[7:0] <= D_from_fpga;
                3'd3:       rombank[8]   <= D_from_fpga[0];
                3'd4, 3'd5: rambank      <= D_from_fpga[3:0];
                default: ;
            endcase
        end else if (ram_sel && ramg && RAM_BYTES)
            ram[ram_addr] <= D_from_fpga;
    end
endmodule
