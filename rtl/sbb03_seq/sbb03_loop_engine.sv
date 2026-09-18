// ============================================================================
// File: rtl/sbb03_seq/sbb03_loop_engine.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-03 8-Bit Zero-Overhead Hardware Loop Subsystem.
// ============================================================================

`include "proto_defs.svh"

module sbb03_loop_engine (
    input  wire        clk,
    input  wire        rst_n,

    // Microcode Loop Control Fields
    input  wire [1:0]  loop_ctrl,        // 00=NOP, 01=LOAD(IMM), 10=DECR&BRANCH, 11=POP
    input  wire [7:0]  imm_val,          // Immediate value for counter load

    // Status & Branch Request Outputs
    output reg  [7:0]  loop_cnt,         // Current loop down-counter value
    output wire        loop_branch_req   // 1 = Loop active and taking branch
);

  wire is_load = (loop_ctrl == 2'b01);
  wire is_decr = (loop_ctrl == 2'b10);

  // Branch is taken when decrementing and count has not reached zero
  assign loop_branch_req = is_decr && (loop_cnt != 8'd0);

  always @(posedge clk) begin
    if (!rst_n) begin
      loop_cnt <= 8'd0;
    end else begin
      if (is_load) begin
        loop_cnt <= imm_val;
      end else if (is_decr && (loop_cnt != 8'd0)) begin
        loop_cnt <= loop_cnt - 8'd1;
      end
    end
  end

endmodule
