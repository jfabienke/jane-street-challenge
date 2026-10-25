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
    output wire [7:0]  pc,               // Current fetch PC to SRAM address bus
    output reg  [7:0]  exec_pc,          // Address of the instruction currently executing

    // Status / Trap Outputs
    output reg         illegal_insn_trap,// Branch inside delay slot detected
    output reg         branch_taken_prev,// Delay-slot tracking flag
    output reg         trap_triggered,   // 1-cycle strobe when a trap redirects PC
    output wire        bubble            // 1-cycle bubble: resume priming or post-trap redirect
);

  reg [7:0] pc_reg;

  // Run-edge bubble generator: detects 0 -> 1 transition of core_run
  reg core_run_d;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) core_run_d <= 1'b0;
    else        core_run_d <= core_run;
  end
  wire run_rising = core_run && !core_run_d;

  // Trap bubble register: 1-cycle bubble following hardware exception trap redirect
  reg trap_bubble;

  // Unified bubble signal: active on resume edge or after hardware trap
  assign bubble = run_rising || trap_bubble;

  // Drive SRAM address from exec_pc while paused and during any bubble cycle;
  // otherwise drive from pc_reg (what to fetch next).
  assign pc = (!core_run && !single_step || bubble) ? exec_pc : pc_reg;

  // Sign-extend 6-bit relative offset to 8 bits
  wire signed [7:0] rel_offset = {{2{branch_target[5]}}, branch_target};

  // Precompute 8-bit branch/sequential targets ahead of cond_met mux
  (* keep *) wire [7:0] rel_target  = exec_pc + rel_offset;
  (* keep *) wire [7:0] pc_plus_1   = pc_reg + 8'd1;
  (* keep *) wire [7:0] trap_plus_1 = csr_trap_vector + 8'd1;

  // Branch evaluation:
  // Loop branch has strict execution priority over NEXT_ADDR_SEL.
  // Suppressed during bubble cycles.
  // NEXT_WAIT_COND is a synchronous wait without branch delay slot overhead.
  wire is_loop_branch   = loop_branch_req;
  wire is_ucode_branch  = (next_addr_sel != NEXT_PC_PLUS_1 && next_addr_sel != NEXT_WAIT_COND) && cond_met;
  wire branch_evaluated = !bubble && (is_loop_branch || is_ucode_branch);

  // Illegal branch in delay slot detection
  wire illegal_delay_slot_branch = branch_taken_prev && branch_evaluated;

  // Software-visible traps keep branch (delay-slot) semantics
  wire sw_trap = !bubble && (illegal_delay_slot_branch || (next_addr_sel == NEXT_TRAP_VEC && cond_met));

  // Hardware exception: edge-triggered on the (latched) request, masked while
  // a previous trap is unacknowledged. Taken even while the sequencer is stalled.
  reg  ext_trap_d;
  wire hw_trap = external_trap_req && !ext_trap_d && !trap_mask;

  wire trigger_trap = sw_trap;
  reg [7:0] branch_dest_no_trap;
  always_comb begin
    if (is_loop_branch) begin
      // Loop branch uses relative offset from current executing word (Rule 0)
      branch_dest_no_trap = rel_target;
    end else begin
      case (next_addr_sel)
        NEXT_BRANCH_REL: branch_dest_no_trap = rel_target;           // Rule 0
        NEXT_BRANCH_ABS: branch_dest_no_trap = imm_val;              // Absolute branch
        NEXT_LOOP_RET:   branch_dest_no_trap = rel_target;           // Loop return
        NEXT_TRAP_VEC:   branch_dest_no_trap = csr_trap_vector;      // Explicit trap
        NEXT_WAIT_COND:  branch_dest_no_trap = pc_plus_1;            // Sequential (zero delay slot)
        default:         branch_dest_no_trap = pc_plus_1;            // Sequential
      endcase
    end
  end

  // Shannon-expand next_fetch_pc around cond_met so all target muxing evaluates
  // in parallel with condition evaluation
  wire ucode_br_op = (next_addr_sel != NEXT_PC_PLUS_1 && next_addr_sel != NEXT_WAIT_COND);
  (* keep *) wire [7:0] next_pc_cond0 = (!bubble && is_loop_branch) ?
                                        (branch_taken_prev ? csr_trap_vector : rel_target) : pc_plus_1;
  (* keep *) wire [7:0] next_pc_cond1 = (!bubble && (is_loop_branch || ucode_br_op)) ?
                                        ((branch_taken_prev || next_addr_sel == NEXT_TRAP_VEC) ? csr_trap_vector : branch_dest_no_trap) :
                                        pc_plus_1;

  // Next fetch address
  wire [7:0] next_fetch_pc = cond_met ? next_pc_cond1 : next_pc_cond0;

  // --------------------------------------------------------------------------
  // Sequential PC Update & Delay-Slot Safety Tracking
  // --------------------------------------------------------------------------
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pc_reg             <= 8'd1;
      exec_pc            <= 8'd0;
      branch_taken_prev  <= 1'b0;
      illegal_insn_trap  <= 1'b0;
      trap_triggered     <= 1'b0;
      trap_bubble        <= 1'b0;
      ext_trap_d         <= 1'b0;
    end else if (!core_run && !single_step) begin
      // HALTED / PAUSED: freeze all execution and fetch state (pc_reg, exec_pc, branch_taken_prev).
      // Freeze ext_trap_d so that an error edge occurring while paused is caught on resume.
      trap_triggered     <= 1'b0;
      trap_bubble        <= 1'b0;
    end else if (bubble) begin
      // Bubble cycle (run_rising or trap_bubble):
      // SRAM address is driven from exec_pc to prime output.
      // Freeze all execution and fetch state across the bubble.
      trap_triggered     <= 1'b0;
      trap_bubble        <= 1'b0;
      // ext_trap_d is kept frozen during run_rising so deferred trap triggers on first active cycle;
      // during trap_bubble it tracks external_trap_req.
      if (!run_rising) ext_trap_d <= external_trap_req;
    end else begin
      ext_trap_d     <= external_trap_req;
      trap_triggered <= 1'b0;
      trap_bubble    <= 1'b0;

      if (hw_trap) begin
        // Hardware exception: redirect immediately (also breaks a PACE_WAIT stall).
        // Enter a 1-cycle bubble with SRAM addressed from exec_pc to fetch trap vector.
        exec_pc           <= csr_trap_vector;
        pc_reg            <= trap_plus_1;
        branch_taken_prev <= 1'b0;
        illegal_insn_trap <= 1'b0;
        trap_triggered    <= 1'b1;
        trap_bubble       <= 1'b1;
      end else if (stall) begin
        // PACE_WAIT: hold fetch and execution addresses
      end else begin
        // Normal execution update: single_step and core_run share identical logic.
        exec_pc <= pc_reg;
        pc_reg  <= next_fetch_pc;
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
