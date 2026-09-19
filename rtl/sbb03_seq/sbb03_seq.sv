// ============================================================================
// File: rtl/sbb03_seq/sbb03_seq.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-03 Top-Level Sequencer & Branch Control Engine-Let.
//              Integrates 8-bit PC generator with synchronous SRAM delay-slot
//              support, instruction hold/stall path for PACE_WAIT, NOP masking
//              when halted, and REQ-FR-SEQ-05 hardware exception trap redirect.
// ============================================================================

`include "proto_defs.svh"

import proto_pkg::*;

module sbb03_seq (
    input  wire        clk,
    input  wire        rst_n,

    // Core Execution Control (from SBB-07)
    input  wire        core_run,         // 1 = Active execution, 0 = Halted
    input  wire        single_step,      // 1 = Single instruction step request

    // Synchronous SRAM Microcode Interface (from 256x64 SRAM macro)
    input  wire [63:0] instr_word,       // 64-bit word read from SRAM macro

    // Optional decomposed field inputs (used if instr_word is 64'd0)
    input  wire [2:0]  next_addr_sel_in, // Microcode bits [40:38]
    input  wire [3:0]  cond_code_in,     // Microcode bits [37:34]
    input  wire [1:0]  loop_ctrl_in,     // Microcode bits [33:32]
    input  wire [5:0]  branch_target_in, // Microcode bits [31:26]
    input  wire [7:0]  imm_val_in,       // Microcode bits [63:56]
    input  wire [1:0]  imm_dest_in,      // Microcode bits [55:54]
    input  wire        pace_wait_in,     // Microcode bit [13]
    input  wire        timer_sel_in,     // Microcode bit [16]

    // Condition Signal Inputs (from SBB-01, SBB-02, SBB-04, SBB-05, SBB-06)
    input  wire [7:0]  sync_uio_in,      // Physical pins post-synchronization (from SBB-04)
    input  wire [2:0]  csr_cond_pin_sel, // CSR_COND_PIN_SEL[2:0]
    input  wire        timer0_zero,      // SBB-05
    input  wire        timer1_zero,      // SBB-05
    input  wire        crc_valid,        // SBB-01
    input  wire        tx_fifo_empty,    // SBB-06
    input  wire        tx_fifo_full,     // SBB-06
    input  wire        rx_fifo_empty,    // SBB-06
    input  wire        rx_fifo_full,     // SBB-06
    input  wire        stuff_err,        // SBB-02 (Hardware exception trigger)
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

    // Active Masked Microcode Word (to datapath engine-lets)
    output wire [63:0] active_ucode,     // Masked to 64'h0 (NOP) when halted or stalled

    // Decoded Control Fields (for observability & datapath routing)
    output wire [7:0]  imm_val,
    output wire [1:0]  imm_dest,
    output wire [2:0]  next_addr_sel,
    output wire [3:0]  cond_code,
    output wire [1:0]  loop_ctrl,
    output wire [5:0]  branch_target,

    // Status to CSR_CORE_STATUS
    output wire        halted,
    output reg         trapped,
    output reg         step_done,

    // Status & Trap Outputs
    output wire        cond_met,         // Current predicate evaluation
    output wire [7:0]  loop_cnt,         // Hardware loop down-counter status
    output wire        illegal_insn_trap,// Asserted when branch is attempted in delay slot
    output wire        in_delay_slot     // High when the currently executing cycle is a delay slot
);

  // --------------------------------------------------------------------------
  // Instruction Word Selection & Hold Register (Stall Path)
  // --------------------------------------------------------------------------
  reg [63:0] hold_reg;
  reg        hold_valid;
  reg        pace_waiting;

  wire [63:0] decomposed_word = {
    imm_val_in,        // [63:56] (8 bits)
    imm_dest_in,       // [55:54] (2 bits)
    10'd0,             // [53:44] (10 bits)
    3'd0,              // [43:41] (3 bits)
    next_addr_sel_in,  // [40:38] (3 bits)
    cond_code_in,      // [37:34] (4 bits)
    loop_ctrl_in,      // [33:32] (2 bits)
    branch_target_in,  // [31:26] (6 bits)
    8'd0,              // [25:18] (8 bits)
    1'b0,              // [17]    (1 bit)
    timer_sel_in,      // [16]    (1 bit)
    2'b00,             // [15:14] (2 bits)
    pace_wait_in,      // [13]    (1 bit)
    13'd0              // [12:0]  (13 bits)
  };

  wire [63:0] raw_instr = (instr_word != 64'd0) ? instr_word : decomposed_word;

  // Current executing instruction comes from hold_reg if valid, else from raw_instr
  wire [63:0] current_instr = hold_valid ? hold_reg : raw_instr;

  // Extract fields from current executing instruction
  assign imm_val       = current_instr[IMM_MSB:IMM_LSB];
  assign imm_dest      = current_instr[IMM_DEST_MSB:IMM_DEST_LSB];
  assign next_addr_sel = current_instr[NEXT_ADDR_MSB:NEXT_ADDR_LSB];
  assign cond_code     = current_instr[COND_CODE_MSB:COND_CODE_LSB];
  assign loop_ctrl     = current_instr[LOOP_CTRL_MSB:LOOP_CTRL_LSB];
  assign branch_target = current_instr[BRANCH_TARGET_MSB:BRANCH_TARGET_LSB];
  wire   pace_wait     = current_instr[PACE_WAIT_BIT];
  wire   timer_sel     = current_instr[TIMER_SEL_BIT];

  // PACE_WAIT sequence gating: halt until selected timer reaches zero
  wire active_timer_zero = timer_sel ? timer1_zero : timer0_zero;
  wire stall_req         = pace_wait && !active_timer_zero;

  // Active microcode output: masked to 64'h0 (NOP) when halted or stalled
  assign active_ucode = (core_run && !stall_req && !pace_waiting) ? current_instr : 64'h0;

  assign halted = !core_run;

  // --------------------------------------------------------------------------
  // SBB-03.4: 16-Predicate Condition Evaluator Matrix
  // --------------------------------------------------------------------------
  sbb03_cond_eval u_cond_eval (
      .cond_code        (cond_code),
      .sync_uio_in      (sync_uio_in),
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
  wire is_loop_imm = (imm_dest == IMM_DEST_LOOP_COUNT);

  sbb03_loop_engine u_loop_engine (
      .clk              (clk),
      .rst_n            (rst_n),
      .core_run         (core_run),
      .loop_ctrl        (loop_ctrl),
      .imm_val          (is_loop_imm ? imm_val : 8'd0),
      .loop_cnt         (loop_cnt),
      .loop_branch_req  (loop_branch_req)
  );

  // --------------------------------------------------------------------------
  // SBB-03.1: 8-Bit PC & Next-Address Generator with Delay-Slot Logic
  // --------------------------------------------------------------------------
  wire is_branch_imm = (imm_dest == IMM_DEST_BRANCH_ABS);
  wire trap_triggered;

  sbb03_pc_gen u_pc_gen (
      .clk              (clk),
      .rst_n            (rst_n),
      .core_run         (core_run),
      .stall            (stall_req || pace_waiting),
      .next_addr_sel    (next_addr_sel),
      .cond_met         (cond_met),
      .branch_target    (branch_target),
      .imm_val          (is_branch_imm ? imm_val : 8'd0),
      .csr_trap_vector  (csr_trap_vector),
      .loop_branch_req  (loop_branch_req),
      .external_trap_req(stuff_err),
      .pc               (pc),
      .exec_pc          (exec_pc),
      .illegal_insn_trap(illegal_insn_trap),
      .branch_taken_prev(in_delay_slot),
      .trap_triggered   (trap_triggered)
  );

  // --------------------------------------------------------------------------
  // Stall & Skid Buffer Management
  // --------------------------------------------------------------------------
  always @(posedge clk) begin
    if (!rst_n) begin
      hold_reg     <= 64'd0;
      hold_valid   <= 1'b0;
      pace_waiting <= 1'b0;
      trapped      <= 1'b0;
      step_done    <= 1'b0;
    end else if (!core_run) begin
      hold_reg     <= 64'd0;
      hold_valid   <= 1'b0;
      pace_waiting <= 1'b0;
      trapped      <= 1'b0;
      step_done    <= 1'b0;
    end else begin
      step_done <= single_step;

      if (trap_triggered) begin
        trapped    <= 1'b1;
        hold_valid <= 1'b0;
      end

      if (stall_req) begin
        // PACE_WAIT stall active: capture incoming prefetched word into hold_reg
        if (!pace_waiting) begin
          hold_reg     <= raw_instr;
          hold_valid   <= 1'b1;
          pace_waiting <= 1'b1;
        end
      end else begin
        // Stall cleared (timer zero reached)
        pace_waiting <= 1'b0;
        hold_valid   <= 1'b0;
      end
    end
  end

endmodule
