// ============================================================================
// File: rtl/sbb03_seq/sbb03_pc_gen.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-03 8-Bit Program Counter & Next-Address Generator with
//              synchronous SRAM delay-slot architecture, Rule 0 relative offsets,
//              and illegal delay-slot branch trap detection.
// ============================================================================

`include "proto_defs.svh"

module sbb03_pc_gen (
    input  wire        clk,
    input  wire        rst_n,

    // Core Control
    input  wire        core_run,         // 1 = Active execution, 0 = Halted

    // Branch Control & Decoded Fields from currently executing instruction
    input  wire [2:0]  next_addr_sel,    // 000=PC+1, 001=REL, 010=ABS, 011=LOOP, 100=TRAP
    input  wire        cond_met,         // Condition predicate result
    input  wire [5:0]  branch_target,    // Signed 6-bit relative offset (-32..+31)
    input  wire [7:0]  imm_val,          // Immediate operand for absolute branch
    input  wire [7:0]  csr_trap_vector,  // Programmed trap vector address
    input  wire        loop_branch_req,  // Priority request from hardware loop engine

    // PC Output to 256x64 SRAM Macro Fetch Port
    output reg  [7:0]  pc,               // Current fetch PC to SRAM address bus
    output reg  [7:0]  exec_pc,          // Address of the instruction currently executing

    // Status / Trap Outputs
    output reg         illegal_insn_trap,// Branch inside delay slot detected
    output reg         branch_taken_prev // Delay-slot tracking flag
);

  // Sign-extend 6-bit relative offset to 8 bits
  wire signed [7:0] rel_offset = {{2{branch_target[5]}}, branch_target};

  // Branch evaluation:
  // Loop branch has strict execution priority over NEXT_ADDR_SEL
  wire is_loop_branch   = loop_branch_req;
  wire is_ucode_branch  = (next_addr_sel != 3'b000) && cond_met;
  wire branch_evaluated = is_loop_branch || is_ucode_branch;

  // Target address calculation
  reg [7:0] computed_target;
  always_comb begin
    if (is_loop_branch) begin
      // Loop branch uses relative offset from current executing word
      computed_target = exec_pc + rel_offset;
    end else begin
      case (next_addr_sel)
        3'b001:  computed_target = exec_pc + rel_offset;   // BRANCH_REL (Delay Slot Rule 0)
        3'b010:  computed_target = imm_val;                // BRANCH_ABS
        3'b011:  computed_target = exec_pc + rel_offset;   // LOOP_RETURN
        3'b100:  computed_target = csr_trap_vector;        // TRAP_VECTOR
        default: computed_target = pc + 8'd1;              // Fallback
      endcase
    end
  end

  // Next fetch address
  wire [7:0] next_fetch_pc = branch_evaluated ? computed_target : (pc + 8'd1);

  // --------------------------------------------------------------------------
  // Sequential PC Update & Delay-Slot Safety Tracking
  // --------------------------------------------------------------------------
  always @(posedge clk) begin
    if (!rst_n) begin
      pc                 <= 8'd0;
      exec_pc            <= 8'd0;
      branch_taken_prev  <= 1'b0;
      illegal_insn_trap  <= 1'b0;
    end else if (core_run) begin
      // Track execution address (delayed by 1 cycle relative to fetch PC)
      exec_pc <= pc;

      // Update fetch PC
      pc <= next_fetch_pc;

      // Delay Slot Trap Detection:
      // If previous cycle took a branch, the instruction executing now is in the delay slot.
      // If it also attempts to branch (next_addr_sel != 0 or loop_branch_req), that's illegal!
      if (branch_taken_prev && branch_evaluated) begin
        illegal_insn_trap <= 1'b1;
      end else begin
        illegal_insn_trap <= 1'b0;
      end

      // Update delay-slot state tracker
      branch_taken_prev <= branch_evaluated;
    end
  end

endmodule
