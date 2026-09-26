// ============================================================================
// File: src/sram_256x64_bb.v
// Description: Black-box declaration of the IHP 256x64 single-port SRAM macro
//              for synthesis, the LibreLane linter and the Tiny Tapeout port
//              check. Port list copied from the PDK model
//              libs.ref/sg13cmos5l_sram/verilog/RM_IHPSG13_1P_256x64_c2_bm_bist.v
//              (IHP-Open-PDK, Apache-2.0).
//
//              Simulation defines SIM and uses the PDK behavioural model
//              instead (test/ihp_sram/, compiled with FUNCTIONAL), so this
//              file is empty in simulation.
// ============================================================================

`ifndef SIM
/* verilator lint_off UNDRIVEN */
/* verilator lint_off UNUSEDSIGNAL */
(* blackbox *)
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
endmodule
/* verilator lint_on UNUSEDSIGNAL */
/* verilator lint_on UNDRIVEN */
`endif
