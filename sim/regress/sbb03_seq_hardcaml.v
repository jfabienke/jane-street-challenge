// ============================================================================
// File: sim/regress/sbb03_seq_hardcaml.v
// AUTO-GENERATED directly from the single-source OCaml Signal+Reg AST
// in compiler/proto-dsl/lib/sbb03_hardcaml.ml (`Rtl.to_verilog ()`).
// Do NOT edit by hand — both Cyclesim and Verilog compile from one AST.
// ============================================================================
`default_nettype none

module sbb03_seq_hardcaml (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        core_run,
    input  wire        single_step,
    input  wire [63:0] instr_word,
    input  wire        trap_ack,
    input  wire [ 7:0] sync_uio_in,
    input  wire [ 3:0] csr_cond_pin_sel,
    input  wire        timer0_zero,
    input  wire        timer1_zero,
    input  wire        crc_valid,
    input  wire        tx_fifo_empty,
    input  wire        tx_fifo_full,
    input  wire        rx_fifo_empty,
    input  wire        rx_fifo_full,
    input  wire        stuff_err,
    input  wire        arb_lost,
    input  wire        glitch_trig,
    input  wire        tx_frame_done,
    input  wire        tx_frame_busy,
    input  wire        rx_frame_done,
    input  wire        rx_sampled_bit,
    input  wire        bit_monitor_err,
    input  wire        event_latch,
    input  wire        host_flag0,
    input  wire        host_flag1,
    input  wire        timer0_running,
    input  wire        timer1_running,
    input  wire        sync_locked,
    input  wire [ 7:0] rx_field_val,
    input  wire [ 7:0] csr_trap_vector,
    output wire [ 7:0] pc,
    output wire [ 7:0] exec_pc,
    output wire [63:0] active_ucode,
    output wire [63:0] current_ucode,
    output wire [ 7:0] imm_val,
    output wire [ 1:0] imm_dest,
    output wire [ 2:0] next_addr_sel,
    output wire [ 3:0] cond_code,
    output wire [ 1:0] loop_ctrl,
    output wire [ 5:0] branch_target,
    output wire        halted,
    output wire        trapped,
    output wire        step_done,
    output wire        cond_met,
    output wire [ 7:0] loop_cnt,
    output wire        illegal_insn_trap,
    output wire        in_delay_slot
);

  // Stateful flip-flops compiled from AST Reg nodes
  reg  [63:0]  r_hold_reg;
  reg          r_hold_valid;
  reg          r_trapped;
  reg          r_step_done;
  reg  [ 7:0]  r_loop_cnt;
  reg          r_core_run_d;
  reg  [ 7:0]  r_pc_reg;
  reg  [ 7:0]  r_exec_pc;
  reg          r_in_delay_slot;
  reg          r_illegal_insn_trap;
  reg          r_trap_triggered;
  reg          r_trap_bubble;
  reg          r_ext_trap_d;

  // Forward wire declarations
  wire         w_any_run;
  wire         w_run_rising;
  wire         w_bubble;
  wire [63:0]  w_current_instr;
  wire         w_pace_wait;
  wire         w_timer_sel;
  wire         w_active_timer_zero;
  wire         w_run_no_pace;
  wire [ 2:0]  w_raw_next_addr_sel;
  wire         w_is_wait_cond;
  wire [15:0]  w_sel_vec;
  wire         w_sel_pin_val;
  wire [15:0]  w_cond_vec;
  wire [ 3:0]  w_raw_cond_code;
  wire         w_cond_met;
  wire         w_issue_valid;
  wire         w_stall_req;
  wire         w_latch_hold;
  wire [ 1:0]  w_raw_loop_ctrl;
  wire [ 1:0]  w_raw_imm_dest;
  wire         w_is_loop_imm;
  wire [ 7:0]  w_raw_imm_val;
  wire [ 7:0]  w_loop_imm;
  wire [ 7:0]  w_rx_loaded;
  wire         w_loop_nz;
  wire         w_hw_trap;
  wire [ 7:0]  w_trap_plus_1;
  wire         w_loop_branch_req;
  wire         w_ucode_br_op;
  wire         w_is_trap_sel;
  wire [ 5:0]  w_raw_branch_target;
  wire [ 7:0]  w_rel_offset;
  wire [ 7:0]  w_rel_target;
  wire         w_is_br_imm;
  wire [ 7:0]  w_br_imm_val;
  wire [ 7:0]  w_pc_plus_1;
  wire [ 7:0]  w_branch_dest_no_trap;
  wire [ 7:0]  w_next_pc_cond1;
  wire [ 7:0]  w_next_pc_cond0;
  wire [ 7:0]  w_next_fetch_pc;
  wire         w_is_ucode_branch;
  wire         w_branch_evaluated;
  wire         w_illegal_ds_br;
  wire         w_sw_trap;
  wire [ 7:0]  w_pc;
  wire [63:0]  w_active_ucode;

  // Combinational equations compiled from AST
  assign w_any_run = (core_run | single_step);
  assign w_run_rising = (core_run & (~r_core_run_d));
  assign w_bubble = (w_run_rising | r_trap_bubble);
  assign w_current_instr = (r_hold_valid ? r_hold_reg : instr_word);
  assign w_pace_wait = w_current_instr[13];
  assign w_timer_sel = w_current_instr[16];
  assign w_active_timer_zero = (w_timer_sel ? timer1_zero : timer0_zero);
  assign w_run_no_pace = ((w_any_run & (~w_bubble)) & ((~w_pace_wait) | w_active_timer_zero));
  assign w_raw_next_addr_sel = w_current_instr[40:38];
  assign w_is_wait_cond = (w_raw_next_addr_sel == 3'h5);
  assign w_sel_vec = {sync_locked, {timer1_running, {timer0_running, {host_flag1, {host_flag0, {event_latch, {bit_monitor_err, {rx_sampled_bit, sync_uio_in}}}}}}}};
  assign w_sel_pin_val = w_sel_vec[csr_cond_pin_sel];
  assign w_cond_vec = {rx_frame_done, {tx_frame_busy, {tx_frame_done, {glitch_trig, {arb_lost, {stuff_err, {rx_fifo_full, {rx_fifo_empty, {tx_fifo_full, {tx_fifo_empty, {crc_valid, {timer1_zero, {timer0_zero, {(~w_sel_pin_val), {w_sel_pin_val, 1'h1}}}}}}}}}}}}}}};
  assign w_raw_cond_code = w_current_instr[37:34];
  assign w_cond_met = w_cond_vec[w_raw_cond_code];
  assign w_issue_valid = (w_run_no_pace & ((~w_is_wait_cond) | w_cond_met));
  assign w_stall_req = ((w_any_run & (~w_bubble)) & (~w_issue_valid));
  assign w_latch_hold = (((w_any_run & (~r_trap_triggered)) & w_stall_req) & (~r_hold_valid));
  assign w_raw_loop_ctrl = w_current_instr[33:32];
  assign w_raw_imm_dest = w_current_instr[55:54];
  assign w_is_loop_imm = (w_raw_imm_dest == 2'h0);
  assign w_raw_imm_val = w_current_instr[63:56];
  assign w_loop_imm = (w_is_loop_imm ? w_raw_imm_val : 8'h0);
  assign w_rx_loaded = ((w_loop_imm != 8'h0) ? (rx_field_val & w_loop_imm) : rx_field_val);
  assign w_loop_nz = (r_loop_cnt != 8'h0);
  assign w_hw_trap = ((stuff_err & (~r_ext_trap_d)) & (~r_trapped));
  assign w_trap_plus_1 = (csr_trap_vector + 8'h1);
  assign w_loop_branch_req = ((w_raw_loop_ctrl == 2'h2) & w_loop_nz);
  assign w_ucode_br_op = ((w_raw_next_addr_sel != 3'h0) & (w_raw_next_addr_sel != 3'h5));
  assign w_is_trap_sel = (w_raw_next_addr_sel == 3'h4);
  assign w_raw_branch_target = w_current_instr[31:26];
  assign w_rel_offset = {w_raw_branch_target[5], {w_raw_branch_target[5], w_raw_branch_target}};
  assign w_rel_target = (r_exec_pc + w_rel_offset);
  assign w_is_br_imm = (w_raw_imm_dest == 2'h2);
  assign w_br_imm_val = (w_is_br_imm ? w_raw_imm_val : 8'h0);
  assign w_pc_plus_1 = (r_pc_reg + 8'h1);
  assign w_branch_dest_no_trap = (w_loop_branch_req ? w_rel_target : ((w_raw_next_addr_sel == 3'h1) ? w_rel_target : ((w_raw_next_addr_sel == 3'h2) ? w_br_imm_val : ((w_raw_next_addr_sel == 3'h3) ? w_rel_target : (w_is_trap_sel ? csr_trap_vector : w_pc_plus_1)))));
  assign w_next_pc_cond1 = (((~w_bubble) & (w_loop_branch_req | w_ucode_br_op)) ? ((r_in_delay_slot | w_is_trap_sel) ? csr_trap_vector : w_branch_dest_no_trap) : w_pc_plus_1);
  assign w_next_pc_cond0 = (((~w_bubble) & w_loop_branch_req) ? (r_in_delay_slot ? csr_trap_vector : w_rel_target) : w_pc_plus_1);
  assign w_next_fetch_pc = (w_cond_met ? w_next_pc_cond1 : w_next_pc_cond0);
  assign w_is_ucode_branch = (w_ucode_br_op & w_cond_met);
  assign w_branch_evaluated = ((~w_bubble) & (w_loop_branch_req | w_is_ucode_branch));
  assign w_illegal_ds_br = (r_in_delay_slot & w_branch_evaluated);
  assign w_sw_trap = ((~w_bubble) & (w_illegal_ds_br | (w_is_trap_sel & w_cond_met)));
  assign w_pc = (((~w_any_run) | w_bubble) ? r_exec_pc : r_pc_reg);
  assign w_active_ucode = (w_issue_valid ? w_current_instr : 64'h0);

  // Synchronous next-state update compiled from AST Reg nodes
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      r_hold_reg <= 64'h0;
      r_hold_valid <= 1'h0;
      r_trapped <= 1'h0;
      r_step_done <= 1'h0;
      r_loop_cnt <= 8'h0;
      r_core_run_d <= 1'h0;
      r_pc_reg <= 8'h1;
      r_exec_pc <= 8'h0;
      r_in_delay_slot <= 1'h0;
      r_illegal_insn_trap <= 1'h0;
      r_trap_triggered <= 1'h0;
      r_trap_bubble <= 1'h0;
      r_ext_trap_d <= 1'h0;
    end else begin
      r_hold_reg <= (w_latch_hold ? instr_word : r_hold_reg);
      r_hold_valid <= ((~w_any_run) ? r_hold_valid : (r_trap_triggered ? 1'h0 : (w_stall_req ? 1'h1 : ((~w_bubble) ? 1'h0 : r_hold_valid))));
      r_trapped <= (w_any_run ? (r_trap_triggered ? 1'h1 : (trap_ack ? 1'h0 : r_trapped)) : (trap_ack ? 1'h0 : r_trapped));
      r_step_done <= (w_any_run ? single_step : 1'h0);
      r_loop_cnt <= (w_issue_valid ? ((w_raw_loop_ctrl == 2'h1) ? w_loop_imm : ((w_raw_loop_ctrl == 2'h3) ? w_rx_loaded : (((w_raw_loop_ctrl == 2'h2) & w_loop_nz) ? (r_loop_cnt - 8'h1) : r_loop_cnt))) : r_loop_cnt);
      r_core_run_d <= core_run;
      r_pc_reg <= (((~w_any_run) | w_bubble) ? r_pc_reg : (w_hw_trap ? w_trap_plus_1 : (w_stall_req ? r_pc_reg : w_next_fetch_pc)));
      r_exec_pc <= (((~w_any_run) | w_bubble) ? r_exec_pc : (w_hw_trap ? csr_trap_vector : (w_stall_req ? r_exec_pc : r_pc_reg)));
      r_in_delay_slot <= (((~w_any_run) | w_bubble) ? r_in_delay_slot : (w_hw_trap ? 1'h0 : (w_stall_req ? r_in_delay_slot : (w_sw_trap ? 1'h0 : w_branch_evaluated))));
      r_illegal_insn_trap <= (((~w_any_run) | w_bubble) ? r_illegal_insn_trap : (w_hw_trap ? 1'h0 : (w_stall_req ? r_illegal_insn_trap : (w_sw_trap ? w_illegal_ds_br : 1'h0))));
      r_trap_triggered <= (((~w_any_run) | w_bubble) ? 1'h0 : (w_hw_trap ? 1'h1 : (w_stall_req ? 1'h0 : w_sw_trap)));
      r_trap_bubble <= (((~w_any_run) | w_bubble) ? 1'h0 : (w_hw_trap ? 1'h1 : 1'h0));
      r_ext_trap_d <= ((~w_any_run) ? r_ext_trap_d : (w_bubble ? ((~w_run_rising) ? stuff_err : r_ext_trap_d) : stuff_err));
    end
  end

  // Output port assignments compiled from AST
  assign pc = w_pc;
  assign exec_pc = r_exec_pc;
  assign active_ucode = w_active_ucode;
  assign current_ucode = w_current_instr;
  assign imm_val = w_active_ucode[63:56];
  assign imm_dest = w_active_ucode[55:54];
  assign next_addr_sel = w_active_ucode[40:38];
  assign cond_code = w_active_ucode[37:34];
  assign loop_ctrl = w_active_ucode[33:32];
  assign branch_target = w_active_ucode[31:26];
  assign halted = (~core_run);
  assign trapped = r_trapped;
  assign step_done = r_step_done;
  assign cond_met = w_cond_met;
  assign loop_cnt = r_loop_cnt;
  assign illegal_insn_trap = r_illegal_insn_trap;
  assign in_delay_slot = r_in_delay_slot;

endmodule
`default_nettype wire
