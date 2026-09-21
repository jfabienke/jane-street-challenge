// ============================================================================
// File: fpga/rtl/fpga_sram_macro.sv
// Project: Jane Street Protocol Emulator (Tang Nano 20K Bring-Up Target)
// Description: Inferred 256x64 synchronous BSRAM block matching the IHP SG13G2
//              single-port SRAM macro read/write timing.
// ============================================================================

`default_nettype none

module fpga_sram_macro (
    input  wire        clk,
    input  wire        en,
    input  wire        we,
    input  wire [7:0]  addr,
    input  wire [63:0] wdata,
    output reg  [63:0] rdata
);

  // 256 words x 64-bit wide microcode memory (infers 2 Gowin BSRAMs)
  (* ram_style = "block" *) reg [63:0] mem [0:255];

  always_ff @(posedge clk) begin
    if (en) begin
      if (we) begin
        mem[addr] <= wdata;
      end
      rdata <= mem[addr];
    end
  end

endmodule
