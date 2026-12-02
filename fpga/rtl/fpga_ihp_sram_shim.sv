// ============================================================================
// File: fpga/rtl/fpga_ihp_sram_shim.sv
// Project: ProtoSeq (Tang Nano 20K Post-P&R Gate-Level Bring-Up Target)
// Description: Port-compatible Gowin BSRAM wrapper for the IHP SG13CMOS5L
//              256x64 single-port SRAM macro (RM_IHPSG13_1P_256x64_c2_bm_bist),
//              allowing the hardened post-P&R ASIC netlist
//              (tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v) to be
//              synthesized and executed live on the Tang Nano 20K FPGA.
// ============================================================================

`default_nettype none

module RM_IHPSG13_1P_256x64_c2_bm_bist (
    input  wire        A_CLK,
    input  wire        A_MEN,
    input  wire        A_WEN,
    input  wire        A_REN,
    input  wire [7:0]  A_ADDR,
    input  wire [63:0] A_DIN,
    input  wire        A_DLY,
    output wire [63:0] A_DOUT,
    input  wire [63:0] A_BM,
    input  wire        A_BIST_CLK,
    input  wire        A_BIST_EN,
    input  wire        A_BIST_MEN,
    input  wire        A_BIST_WEN,
    input  wire        A_BIST_REN,
    input  wire [7:0]  A_BIST_ADDR,
    input  wire [63:0] A_BIST_DIN,
    input  wire [63:0] A_BIST_BM
);

  fpga_sram_macro u_bsram (
      .clk   (A_CLK),
      .en    (A_MEN),
      .we    (A_WEN),
      .addr  (A_ADDR),
      .wdata (A_DIN),
      .rdata (A_DOUT)
  );

  wire _unused = &{A_REN, A_DLY, A_BM, A_BIST_CLK, A_BIST_EN, A_BIST_MEN,
                   A_BIST_WEN, A_BIST_REN, A_BIST_ADDR, A_BIST_DIN, A_BIST_BM, 1'b0};

endmodule

`default_nettype wire
