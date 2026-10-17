// ============================================================================
// File: rtl/sbb03_seq/sbb03_loop_engine.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-03 8-Bit Zero-Overhead Hardware Loop Subsystem.
//              LOOP_LOAD imm = N executes the loop body N + 1 times.
//              Software / compiler loads N - 1 to execute N iterations.
// ============================================================================

`include "proto_defs.svh"

import proto_pkg::*;

module sbb03_loop_engine (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        core_run,         // Active continuous execution
    input  wire        single_step,      // Single instruction step

    // Microcode Loop Control Fields
    input  wire [1:0]  loop_ctrl,        // 00=NOP, 01=LOAD(IMM), 10=DECR&BRANCH, 11=LOAD_RX
    input  wire [7:0]  imm_val,          // Immediate value for counter load / RX mask
    input  wire [7:0]  rx_field_val,     // Received field byte from RX holding register

    // Status & Branch Request Outputs
    output reg  [7:0]  loop_cnt,         // Current loop down-counter value
    output wire        loop_branch_req   // 1 = Loop active and taking branch
);

  wire is_load    = (loop_ctrl == LOOP_LOAD);
  wire is_load_rx = (loop_ctrl == LOOP_LOAD_RX);
  wire is_decr    = (loop_ctrl == LOOP_DECR_BRANCH);

  // If immediate is non-zero, mask received field byte; otherwise use raw received byte
  wire [7:0] rx_loaded_val = (imm_val != 8'd0) ? (rx_field_val & imm_val) : rx_field_val;

  // Branch is taken when decrementing and count has not reached zero
  assign loop_branch_req = is_decr && (loop_cnt != 8'd0);

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      loop_cnt <= 8'd0;
    end else if (core_run || single_step) begin
      if (is_load) begin
        loop_cnt <= imm_val;
      end else if (is_load_rx) begin
        loop_cnt <= rx_loaded_val;
      end else if (is_decr && (loop_cnt != 8'd0)) begin
        loop_cnt <= loop_cnt - 8'd1;
      end
    end
  end

endmodule
