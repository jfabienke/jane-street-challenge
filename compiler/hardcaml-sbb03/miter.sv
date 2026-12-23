`default_nettype none
// Compare the frozen SBB-03 RTL with the Hardcaml port on every output.
// Reset is held for the first cycle, then every input is free, reset included.
module miter (
    input  wire clk,
    input  wire in_rst_n,
    input  wire core_run,
    input  wire single_step,
    input  wire [63:0] instr_word,
    input  wire trap_ack,
    input  wire [7:0] sync_uio_in,
    input  wire [3:0] csr_cond_pin_sel,
    input  wire timer0_zero,
    input  wire timer1_zero,
    input  wire crc_valid,
    input  wire tx_fifo_empty,
    input  wire tx_fifo_full,
    input  wire rx_fifo_empty,
    input  wire rx_fifo_full,
    input  wire stuff_err,
    input  wire arb_lost,
    input  wire glitch_trig,
    input  wire tx_frame_done,
    input  wire tx_frame_busy,
    input  wire rx_frame_done,
    input  wire rx_sampled_bit,
    input  wire bit_monitor_err,
    input  wire event_latch,
    input  wire host_flag0,
    input  wire host_flag1,
    input  wire timer0_running,
    input  wire timer1_running,
    input  wire sync_locked,
    input  wire [7:0] rx_field_val,
    input  wire [7:0] csr_trap_vector,
    output wire trigger
);
  reg started = 1'b0;
  always @(posedge clk) started <= 1'b1;
  wire rst_n = started && in_rst_n;
  wire [7:0] g_pc, h_pc;
  wire [7:0] g_exec_pc, h_exec_pc;
  wire [63:0] g_active_ucode, h_active_ucode;
  wire [63:0] g_current_ucode, h_current_ucode;
  wire [7:0] g_imm_val, h_imm_val;
  wire [1:0] g_imm_dest, h_imm_dest;
  wire [2:0] g_next_addr_sel, h_next_addr_sel;
  wire [3:0] g_cond_code, h_cond_code;
  wire [1:0] g_loop_ctrl, h_loop_ctrl;
  wire [5:0] g_branch_target, h_branch_target;
  wire g_halted, h_halted;
  wire g_trapped, h_trapped;
  wire g_step_done, h_step_done;
  wire g_cond_met, h_cond_met;
  wire [7:0] g_loop_cnt, h_loop_cnt;
  wire g_illegal_insn_trap, h_illegal_insn_trap;
  wire g_in_delay_slot, h_in_delay_slot;
  gold u_gold (.clk(clk), .rst_n(rst_n), .core_run(core_run), .single_step(single_step), .instr_word(instr_word), .trap_ack(trap_ack), .sync_uio_in(sync_uio_in), .csr_cond_pin_sel(csr_cond_pin_sel), .timer0_zero(timer0_zero), .timer1_zero(timer1_zero), .crc_valid(crc_valid), .tx_fifo_empty(tx_fifo_empty), .tx_fifo_full(tx_fifo_full), .rx_fifo_empty(rx_fifo_empty), .rx_fifo_full(rx_fifo_full), .stuff_err(stuff_err), .arb_lost(arb_lost), .glitch_trig(glitch_trig), .tx_frame_done(tx_frame_done), .tx_frame_busy(tx_frame_busy), .rx_frame_done(rx_frame_done), .rx_sampled_bit(rx_sampled_bit), .bit_monitor_err(bit_monitor_err), .event_latch(event_latch), .host_flag0(host_flag0), .host_flag1(host_flag1), .timer0_running(timer0_running), .timer1_running(timer1_running), .sync_locked(sync_locked), .rx_field_val(rx_field_val), .csr_trap_vector(csr_trap_vector),
    .pc(g_pc), .exec_pc(g_exec_pc), .active_ucode(g_active_ucode), .current_ucode(g_current_ucode), .imm_val(g_imm_val), .imm_dest(g_imm_dest), .next_addr_sel(g_next_addr_sel), .cond_code(g_cond_code), .loop_ctrl(g_loop_ctrl), .branch_target(g_branch_target), .halted(g_halted), .trapped(g_trapped), .step_done(g_step_done), .cond_met(g_cond_met), .loop_cnt(g_loop_cnt), .illegal_insn_trap(g_illegal_insn_trap), .in_delay_slot(g_in_delay_slot));
  port u_port (.clk(clk), .rst_n(rst_n), .core_run(core_run), .single_step(single_step), .instr_word(instr_word), .trap_ack(trap_ack), .sync_uio_in(sync_uio_in), .csr_cond_pin_sel(csr_cond_pin_sel), .timer0_zero(timer0_zero), .timer1_zero(timer1_zero), .crc_valid(crc_valid), .tx_fifo_empty(tx_fifo_empty), .tx_fifo_full(tx_fifo_full), .rx_fifo_empty(rx_fifo_empty), .rx_fifo_full(rx_fifo_full), .stuff_err(stuff_err), .arb_lost(arb_lost), .glitch_trig(glitch_trig), .tx_frame_done(tx_frame_done), .tx_frame_busy(tx_frame_busy), .rx_frame_done(rx_frame_done), .rx_sampled_bit(rx_sampled_bit), .bit_monitor_err(bit_monitor_err), .event_latch(event_latch), .host_flag0(host_flag0), .host_flag1(host_flag1), .timer0_running(timer0_running), .timer1_running(timer1_running), .sync_locked(sync_locked), .rx_field_val(rx_field_val), .csr_trap_vector(csr_trap_vector),
    .pc(h_pc), .exec_pc(h_exec_pc), .active_ucode(h_active_ucode), .current_ucode(h_current_ucode), .imm_val(h_imm_val), .imm_dest(h_imm_dest), .next_addr_sel(h_next_addr_sel), .cond_code(h_cond_code), .loop_ctrl(h_loop_ctrl), .branch_target(h_branch_target), .halted(h_halted), .trapped(h_trapped), .step_done(h_step_done), .cond_met(h_cond_met), .loop_cnt(h_loop_cnt), .illegal_insn_trap(h_illegal_insn_trap), .in_delay_slot(h_in_delay_slot));
  assign trigger = started && ({g_pc, g_exec_pc, g_active_ucode, g_current_ucode, g_imm_val, g_imm_dest, g_next_addr_sel, g_cond_code, g_loop_ctrl, g_branch_target, g_halted, g_trapped, g_step_done, g_cond_met, g_loop_cnt, g_illegal_insn_trap, g_in_delay_slot} != {h_pc, h_exec_pc, h_active_ucode, h_current_ucode, h_imm_val, h_imm_dest, h_next_addr_sel, h_cond_code, h_loop_ctrl, h_branch_target, h_halted, h_trapped, h_step_done, h_cond_met, h_loop_cnt, h_illegal_insn_trap, h_in_delay_slot});
endmodule
`default_nettype wire
