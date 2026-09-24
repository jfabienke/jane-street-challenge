// ============================================================================
// File: rtl/sbb03_seq/sbb03_pc_gen.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-03 8-Bit Program Counter & Next-Address Generator with
//              synchronous SRAM delay-slot architecture, Rule 0 relative offsets,
//              stall path, and REQ-FR-SEQ-05 hardware exception trap redirection.
// ============================================================================

`include "proto_defs.svh"

import proto_pkg::*;

module sbb03_pc_gen (
    input  wire        clk,
    input  wire        rst_n,

    // Core Control
    input  wire        core_run,         // 1 = Active execution, 0 = Halted
    input  wire        single_step,      // 1 = Single instruction step request
    input  wire        stall,            // 1 = Sequencer stalled (PACE_WAIT or single-step hold)

    // Branch Control & Decoded Fields from currently executing instruction
    input  wire [2:0]  next_addr_sel,    // 000=PC+1, 001=REL, 010=ABS, 011=LOOP, 100=TRAP
    input  wire        cond_met,         // Condition predicate result
    input  wire [5:0]  branch_target,    // Signed 6-bit relative offset (-32..+31)
    input  wire [7:0]  imm_val,          // Immediate operand for absolute branch
    input  wire [7:0]  csr_trap_vector,  // Programmed trap vector address
    input  wire        loop_branch_req,  // Priority request from hardware loop engine
    input  wire        external_trap_req,// Hardware exception request (REQ-FR-SEQ-05: stuff_err), level
    input  wire        trap_mask,        // 1 = hardware traps masked (trapped & not yet acknowledged)

    // PC Output to 256x64 SRAM Macro Fetch Port
    output reg  [7:0]  pc,               // Current fetch PC to SRAM address bus
    output reg  [7:0]  exec_pc,          // Address of the instruction currently executing

    // Status / Trap Outputs
    output reg         illegal_insn_trap,// Branch inside delay slot detected
    output reg         branch_taken_prev,// Delay-slot tracking flag
    output reg         trap_triggered,   // 1-cycle strobe when a trap redirects PC
    output reg         trap_flush        // 1-cycle strobe: discard the already-fetched word after a HW trap
);

  // Run-edge bubble generator: detects 0 -> 1 transition of core_run
  reg core_run_d;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) core_run_d <= 1'b0;
    else        core_run_d <= core_run;
  end
  wire run_rising = core_run && !core_run_d;

  // Sign-extend 6-bit relative offset to 8 bits
  wire signed [7:0] rel_offset = {{2{branch_target[5]}}, branch_target};

  // Branch evaluation:
  // Loop branch has strict execution priority over NEXT_ADDR_SEL.
  // Suppressed during run-edge bubble cycle.
  wire is_loop_branch   = loop_branch_req;
  wire is_ucode_branch  = (next_addr_sel != NEXT_PC_PLUS_1) && cond_met;
  wire branch_evaluated = !run_rising && (is_loop_branch || is_ucode_branch);

  // Illegal branch in delay slot detection
  wire illegal_delay_slot_branch = branch_taken_prev && branch_evaluated;

  // Software-visible traps keep branch (delay-slot) semantics
  wire sw_trap = !run_rising && (illegal_delay_slot_branch || (next_addr_sel == NEXT_TRAP_VEC && cond_met));

  // Hardware exception: edge-triggered on the (latched) request, masked while
  // a previous trap is unacknowledged. Taken even while the sequencer is stalled.
  reg  ext_trap_d;
  wire hw_trap = external_trap_req && !ext_trap_d && !trap_mask;

  wire trigger_trap = sw_trap;
  reg [7:0] computed_target;
  always_comb begin
    if (trigger_trap) begin
      // REQ-FR-SEQ-05: Force redirection to CSR_TRAP_VECTOR
      computed_target = csr_trap_vector;
    end else if (is_loop_branch) begin
      // Loop branch uses relative offset from current executing word (Rule 0)
      computed_target = exec_pc + rel_offset;
    end else begin
      case (next_addr_sel)
        NEXT_BRANCH_REL: computed_target = exec_pc + rel_offset; // Rule 0
        NEXT_BRANCH_ABS: computed_target = imm_val;              // Absolute branch
        NEXT_LOOP_RET:   computed_target = exec_pc + rel_offset; // Loop return
        NEXT_TRAP_VEC:   computed_target = csr_trap_vector;      // Explicit trap
        default:         computed_target = pc + 8'd1;            // Sequential
      endcase
    end
  end

  // Next fetch address
  wire [7:0] next_fetch_pc = (branch_evaluated || trigger_trap) ? computed_target : (pc + 8'd1);

  // --------------------------------------------------------------------------
  // Sequential PC Update & Delay-Slot Safety Tracking
  // --------------------------------------------------------------------------
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pc                 <= 8'd0;
      exec_pc            <= 8'd0;
      branch_taken_prev  <= 1'b0;
      illegal_insn_trap  <= 1'b0;
      trap_triggered     <= 1'b0;
      trap_flush         <= 1'b0;
      ext_trap_d         <= 1'b0;
    end else if (!core_run && !single_step) begin
      // HALTED / PAUSED: hold execution address and delay slot tracking.
      // Set pc <= exec_pc so the synchronous SRAM output holds the next instruction ready.
      pc                 <= exec_pc;
      ext_trap_d         <= external_trap_req;
      trap_triggered     <= 1'b0;
      trap_flush         <= 1'b0;
    end else begin
      ext_trap_d     <= external_trap_req;
      trap_triggered <= 1'b0;
      trap_flush     <= 1'b0;

      if (hw_trap) begin
        // Hardware exception: redirect immediately (also breaks a PACE_WAIT stall).
        // The word fetched from the old stream in the next cycle is flushed.
        pc                <= csr_trap_vector;
        exec_pc           <= pc;
        branch_taken_prev <= 1'b0;
        illegal_insn_trap <= 1'b0;
        trap_triggered    <= 1'b1;
        trap_flush        <= 1'b1;
      end else if (stall) begin
        // PACE_WAIT: hold fetch and execution addresses
      end else if (run_rising) begin
        // Run-edge bubble: prime pipeline by advancing fetch address (pc) by 1
        // while holding exec_pc at the starting instruction address.
        exec_pc           <= pc;
        pc                <= pc + 8'd1;
        branch_taken_prev <= 1'b0;
        illegal_insn_trap <= 1'b0;
      end else if (single_step) begin
        // Single instruction step while halted: execute current word and advance
        exec_pc           <= (branch_evaluated || trigger_trap) ? computed_target : (exec_pc + 8'd1);
        pc                <= (branch_evaluated || trigger_trap) ? computed_target : (exec_pc + 8'd1);
        if (trigger_trap) begin
          illegal_insn_trap <= illegal_delay_slot_branch;
          trap_triggered    <= 1'b1;
          branch_taken_prev <= 1'b0;
        end else begin
          illegal_insn_trap <= 1'b0;
          branch_taken_prev <= branch_evaluated;
        end
      end else begin
        exec_pc <= pc;
        pc      <= next_fetch_pc;
        if (trigger_trap) begin
          illegal_insn_trap <= illegal_delay_slot_branch;
          trap_triggered    <= 1'b1;
          branch_taken_prev <= 1'b0;
        end else begin
          illegal_insn_trap <= 1'b0;
          branch_taken_prev <= branch_evaluated;
        end
      end
    end
  end

endmodule
