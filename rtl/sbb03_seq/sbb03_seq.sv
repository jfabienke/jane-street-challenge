// ============================================================================
// File: rtl/sbb03_seq/sbb03_seq.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-03 Top-Level Sequencer & Branch Control Engine-Let.
//              Integrates 8-bit PC generator with synchronous SRAM delay-slot
//              support, instruction hold/stall path for PACE_WAIT (the waiting
//              word executes exactly once on release), NOP masking when halted,
//              and edge-triggered, maskable REQ-FR-SEQ-05 hardware exception traps.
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
    input  wire [63:0] instr_word,       // 64-bit word read from SRAM macro (all-zero word is a NOP)

    // Exception acknowledge (CSR_IRQ_STATUS[3] write-1-to-clear, from SBB-07)
    input  wire        trap_ack,         // Clears `trapped`, re-enabling hardware exception traps

    // Condition Signal Inputs (from SBB-01, SBB-02, SBB-04, SBB-05, SBB-06)
    input  wire [7:0]  sync_uio_in,      // Physical pins post-synchronization (from SBB-04)
    input  wire [3:0]  csr_cond_pin_sel, // CSR_COND_PIN_SEL[3:0]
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

    // Internal condition signals (CSR_COND_PIN_SEL 8-15)
    input  wire        rx_sampled_bit,   // 8: SBB-01/SBB-02 last destuffed/decoded RX bit
    input  wire        bit_monitor_err,  // 9: SBB-04 bit comparator error / arbitration lost
    input  wire        event_latch,      // 10: SBB-05 generic event latch
    input  wire        host_flag0,       // 11: Host status flag 0 (e.g. CAN error passive)
    input  wire        host_flag1,       // 12: Host status flag 1 (e.g. CAN bus-off)
    input  wire        timer0_running,   // 13: Timer 0 active status
    input  wire        timer1_running,   // 14: Timer 1 active status
    input  wire        sync_locked,      // 15: RX sync detector locked flag

    // Received field byte for LOOP_LOAD_RX (from SBB-01 rx_holding_data[7:0])
    input  wire [7:0]  rx_field_val,

    // CSR Trap Vector (from SBB-07)
    input  wire [7:0]  csr_trap_vector,

    // Instruction Memory Fetch & Execution Address
    output wire [7:0]  pc,               // Connects to 256x64 SRAM macro address bus
    output wire [7:0]  exec_pc,          // Address of the instruction executing in this cycle

    // Active Masked Microcode Word (to datapath engine-lets)
    output wire [63:0] active_ucode,     // Masked to 64'h0 (NOP) when halted or stalled
    output wire [63:0] current_ucode,    // Unmasked instruction word (for strobe-qualified datapath operands)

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
  // Synchronous SRAM: while `pc` is held during a stall the macro keeps
  // presenting the *next* word, so the word that requested the stall is
  // captured into `hold_reg` on the first stalled cycle and executed from
  // there in the cycle the stall is released. A hardware trap discards the
  // held word.
  reg [63:0] hold_reg;
  reg        hold_valid;

  wire [63:0] raw_instr     = instr_word;
  (* keep *) wire [63:0] current_instr = hold_valid ? hold_reg : raw_instr;
  assign current_ucode = current_instr;

  // Unified bubble signal from pc_gen: active on resume edge or after hardware trap
  wire bubble;

  // PACE_WAIT sequence gating: the word is held (and masked to NOP) until the
  // selected timer reaches zero; in that cycle it executes exactly once.
  wire pace_wait         = current_instr[PACE_WAIT_BIT];
  wire timer_sel         = current_instr[TIMER_SEL_BIT];
  wire active_timer_zero = timer_sel ? timer1_zero : timer0_zero;

  // NEXT_WAIT_COND sequence gating: hold word (and mask to NOP) until predicate is satisfied;
  // on release cycle it executes once and continues sequentially with zero delay slot overhead.
  wire is_wait_cond      = (current_instr[NEXT_ADDR_MSB:NEXT_ADDR_LSB] == NEXT_WAIT_COND);
  (* keep *) wire run_no_pace = (core_run || single_step) && !bubble && (!pace_wait || active_timer_zero);
  (* keep *) wire issue_valid = run_no_pace && (!is_wait_cond || cond_met);
  wire stall_req         = (core_run || single_step) && !bubble && !issue_valid;

  // Active microcode output: masked to 64'h0 (NOP) when not issuing
  assign active_ucode = issue_valid ? current_instr : 64'h0;

  // Extract decoded fields from active issuing instruction (all zero / NOP when not issuing)
  assign imm_val       = active_ucode[IMM_MSB:IMM_LSB];
  assign imm_dest      = active_ucode[IMM_DEST_MSB:IMM_DEST_LSB];
  assign next_addr_sel = active_ucode[NEXT_ADDR_MSB:NEXT_ADDR_LSB];
  assign cond_code     = active_ucode[COND_CODE_MSB:COND_CODE_LSB];
  assign loop_ctrl     = active_ucode[LOOP_CTRL_MSB:LOOP_CTRL_LSB];
  assign branch_target = active_ucode[BRANCH_TARGET_MSB:BRANCH_TARGET_LSB];

  assign halted = !core_run;

  // --------------------------------------------------------------------------
  // SBB-03.4: 16-Predicate Condition Evaluator Matrix
  // --------------------------------------------------------------------------
  // Evaluates current_instr condition every cycle (even during stall)
  sbb03_cond_eval u_cond_eval (
      .cond_code        (current_instr[COND_CODE_MSB:COND_CODE_LSB]),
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
      .rx_sampled_bit   (rx_sampled_bit),
      .bit_monitor_err  (bit_monitor_err),
      .event_latch      (event_latch),
      .host_flag0       (host_flag0),
      .host_flag1       (host_flag1),
      .timer0_running   (timer0_running),
      .timer1_running   (timer1_running),
      .sync_locked      (sync_locked),
      .cond_met         (cond_met)
  );

  // Unmasked instruction fields for u_loop_engine and u_pc_gen (both already
  // gate state updates with issue_valid / stall_req, keeping issue_valid off
  // the branch target adder and next-PC mux data cone)
  wire [7:0] raw_imm_val       = current_instr[IMM_MSB:IMM_LSB];
  wire [1:0] raw_imm_dest      = current_instr[IMM_DEST_MSB:IMM_DEST_LSB];
  wire [2:0] raw_next_addr_sel = current_instr[NEXT_ADDR_MSB:NEXT_ADDR_LSB];
  wire [1:0] raw_loop_ctrl     = current_instr[LOOP_CTRL_MSB:LOOP_CTRL_LSB];
  wire [5:0] raw_branch_target = current_instr[BRANCH_TARGET_MSB:BRANCH_TARGET_LSB];

  // --------------------------------------------------------------------------
  // SBB-03.5: Zero-Overhead Hardware Loop Subsystem
  // --------------------------------------------------------------------------
  wire loop_branch_req;
  wire is_loop_imm = (raw_imm_dest == IMM_DEST_LOOP_COUNT);

  sbb03_loop_engine u_loop_engine (
      .clk              (clk),
      .rst_n            (rst_n),
      .core_run         (issue_valid),
      .single_step      (1'b0),
      .loop_ctrl        (raw_loop_ctrl),
      .imm_val          (is_loop_imm ? raw_imm_val : 8'd0),
      .rx_field_val     (rx_field_val),
      .loop_cnt         (loop_cnt),
      .loop_branch_req  (loop_branch_req)
  );

  // --------------------------------------------------------------------------
  // SBB-03.1: 8-Bit PC & Next-Address Generator with Delay-Slot Logic
  // --------------------------------------------------------------------------
  wire is_branch_imm = (raw_imm_dest == IMM_DEST_BRANCH_ABS);
  wire trap_triggered;

  sbb03_pc_gen u_pc_gen (
      .clk              (clk),
      .rst_n            (rst_n),
      .core_run         (core_run),
      .single_step      (single_step),
      .stall            (stall_req),
      .next_addr_sel    (raw_next_addr_sel),
      .cond_met         (cond_met),
      .branch_target    (raw_branch_target),
      .imm_val          (is_branch_imm ? raw_imm_val : 8'd0),
      .csr_trap_vector  (csr_trap_vector),
      .loop_branch_req  (loop_branch_req),
      .external_trap_req(stuff_err),
      .trap_mask        (trapped),
      .pc               (pc),
      .exec_pc          (exec_pc),
      .illegal_insn_trap(illegal_insn_trap),
      .branch_taken_prev(in_delay_slot),
      .trap_triggered   (trap_triggered),
      .bubble           (bubble)
  );

  // --------------------------------------------------------------------------
  // Stall Hold Register, Trapped Flag & Step Status
  // --------------------------------------------------------------------------
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      hold_reg   <= 64'd0;
      hold_valid <= 1'b0;
      trapped    <= 1'b0;
      step_done  <= 1'b0;
    end else if (!core_run && !single_step) begin
      // HALTED / PAUSED: hold stall register and trapped status
      step_done  <= 1'b0;
      if (trap_ack) trapped <= 1'b0;
    end else begin
      step_done <= single_step;

      // `trapped` masks further hardware traps until acknowledged (W1C)
      if (trap_triggered)      trapped <= 1'b1;
      else if (trap_ack)       trapped <= 1'b0;

      if (trap_triggered) begin
        // Hardware trap: abandon any held word
        hold_valid <= 1'b0;
      end else if (stall_req) begin
        // First stalled cycle: capture the stalling word before the SRAM output moves on
        if (!hold_valid) begin
          hold_reg   <= raw_instr;
          hold_valid <= 1'b1;
        end
      end else if (!bubble) begin
        // Release cycle (or no stall): the held word executes now; drop it
        hold_valid <= 1'b0;
      end
    end
  end

endmodule
