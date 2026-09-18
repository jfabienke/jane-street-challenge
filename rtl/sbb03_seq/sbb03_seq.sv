// ============================================================================
// File: rtl/sbb03_seq/sbb03_seq.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-03 Top-Level Sequencer & Branch Control Engine-Let.
//              Integrates 8-bit PC generator with synchronous SRAM delay-slot
//              support, 16-predicate condition matrix, and zero-overhead loops.
// ============================================================================

`include "proto_defs.svh"

module sbb03_seq (
    input  wire        clk,
    input  wire        rst_n,

    // Core Execution Control (from SBB-07)
    input  wire        core_run,

    // Microcode Control Fields (from SBB-08)
    input  wire [2:0]  next_addr_sel,    // Microcode bits [40:38]
    input  wire [3:0]  cond_code,        // Microcode bits [37:34]
    input  wire [1:0]  loop_ctrl,        // Microcode bits [33:32]
    input  wire [5:0]  branch_target,    // Microcode bits [31:26]
    input  wire [7:0]  imm_val,          // Microcode bits [63:56]
    input  wire [1:0]  imm_dest,         // Microcode bits [55:54]

    // Condition Signal Inputs (from SBB-01, SBB-02, SBB-04, SBB-05, SBB-06)
    input  wire [7:0]  uio_in,           // Physical pins post-synchronization
    input  wire [2:0]  csr_cond_pin_sel, // CSR_COND_PIN_SEL[2:0]
    input  wire        timer0_zero,      // SBB-05
    input  wire        timer1_zero,      // SBB-05
    input  wire        crc_valid,        // SBB-01
    input  wire        tx_fifo_empty,    // SBB-06
    input  wire        tx_fifo_full,     // SBB-06
    input  wire        rx_fifo_empty,    // SBB-06
    input  wire        rx_fifo_full,     // SBB-06
    input  wire        stuff_err,        // SBB-02
    input  wire        arb_lost,         // SBB-04
    input  wire        glitch_trig,      // SBB-05
    input  wire        tx_frame_done,    // SBB-01
    input  wire        tx_frame_busy,    // SBB-01
    input  wire        rx_frame_done,    // SBB-01

    // CSR Trap Vector (from SBB-07)
    input  wire [7:0]  csr_trap_vector,

    // Instruction Memory Fetch & Execution Address
    output wire [7:0]  pc,               // Connects to 256x64 SRAM macro address bus
    output wire [7:0]  exec_pc,          // Address of the instruction executing in this cycle

    // Status & Trap Outputs
    output wire        cond_met,         // Current predicate evaluation
    output wire [7:0]  loop_cnt,         // Hardware loop down-counter status
    output wire        illegal_insn_trap,// Asserted when branch is attempted in delay slot
    output wire        in_delay_slot     // High when the currently executing cycle is a delay slot
);

  // --------------------------------------------------------------------------
  // SBB-03.4: 16-Predicate Condition Evaluator Matrix
  // --------------------------------------------------------------------------
  sbb03_cond_eval u_cond_eval (
      .cond_code        (cond_code),
      .uio_in           (uio_in),
      .csr_cond_pin_sel (csr_cond_pin_sel),
      .timer0_zero      (timer0_zero),
      .timer1_zero      (timer1_zero),
      .crc_valid        (crc_valid),
      .tx_fifo_empty    (tx_fifo_empty),
      .tx_fifo_full     (tx_fifo_full),
      .rx_fifo_empty    (rx_fifo_empty),
      .rx_fifo_full     (rx_fifo_full),
      .stuff_err        (stuff_err),
      .arb_lost         (arb_lost),
      .glitch_trig      (glitch_trig),
      .tx_frame_done    (tx_frame_done),
      .tx_frame_busy    (tx_frame_busy),
      .rx_frame_done    (rx_frame_done),
      .cond_met         (cond_met)
  );

  // --------------------------------------------------------------------------
  // SBB-03.5: Zero-Overhead Hardware Loop Subsystem
  // --------------------------------------------------------------------------
  wire loop_branch_req;

  // Immediate value is targeted to loop counter when imm_dest == 2'b00
  wire is_loop_imm = (imm_dest == 2'b00);

  sbb03_loop_engine u_loop_engine (
      .clk              (clk),
      .rst_n            (rst_n),
      .loop_ctrl        (loop_ctrl),
      .imm_val          (is_loop_imm ? imm_val : 8'd0),
      .loop_cnt         (loop_cnt),
      .loop_branch_req  (loop_branch_req)
  );

  // --------------------------------------------------------------------------
  // SBB-03.1: 8-Bit PC & Next-Address Generator with Delay-Slot Logic
  // --------------------------------------------------------------------------
  // Immediate is targeted to absolute branch when imm_dest == 2'b10
  wire is_branch_imm = (imm_dest == 2'b10);

  sbb03_pc_gen u_pc_gen (
      .clk              (clk),
      .rst_n            (rst_n),
      .core_run         (core_run),
      .next_addr_sel    (next_addr_sel),
      .cond_met         (cond_met),
      .branch_target    (branch_target),
      .imm_val          (is_branch_imm ? imm_val : 8'd0),
      .csr_trap_vector  (csr_trap_vector),
      .loop_branch_req  (loop_branch_req),
      .pc               (pc),
      .exec_pc          (exec_pc),
      .illegal_insn_trap(illegal_insn_trap),
      .branch_taken_prev(in_delay_slot)
  );

endmodule
