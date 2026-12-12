// ============================================================================
// File: sim/regress/tb_sbb03_pace_trap.sv
// Regression: SBB-03 with a modelled synchronous 256x64 SRAM.
//   1. PACE_WAIT: the waiting word executes exactly once, in the release
//      cycle; the following words execute once each with correct exec_pc.
//   2. Hardware trap (stuff_err level): single redirect on the rising edge,
//      one-cycle flush of the already-fetched word, handler words execute
//      once each, further traps masked until trap_ack.
//   3. A hardware trap arriving during a PACE_WAIT stall breaks the stall.
// ============================================================================
`timescale 1ns/1ps
import proto_pkg::*;
module tb_sbb03_pace_trap;
  reg clk = 0; always #10 clk = ~clk;
  reg rst_n = 0;
  reg [63:0] mem [0:255];
  reg [63:0] sram_q;                       // synchronous SRAM read port model
  wire [7:0] pc, exec_pc, loop_cnt, imm_val; wire [1:0] imm_dest, loop_ctrl; wire [2:0] nas; wire [3:0] cc; wire [5:0] bt;
  wire [63:0] active; wire halted, trapped, step_done, cond_met, trap, ds;
  reg t0z = 0, stuff_err = 0, core_run = 1, trap_ack = 0;

  sbb03_seq dut(.clk(clk),.rst_n(rst_n),.core_run(core_run),.single_step(1'b0),.instr_word(sram_q),.trap_ack(trap_ack),
    .sync_uio_in(8'h0),.csr_cond_pin_sel(4'd0),.timer0_zero(t0z),.timer1_zero(1'b0),.crc_valid(1'b0),
    .tx_fifo_empty(1'b0),.tx_fifo_full(1'b0),.rx_fifo_empty(1'b0),.rx_fifo_full(1'b0),.stuff_err(stuff_err),
    .arb_lost(1'b0),.glitch_trig(1'b0),.tx_frame_done(1'b0),.tx_frame_busy(1'b0),.rx_frame_done(1'b0),
    .rx_sampled_bit(1'b0),.bit_monitor_err(1'b0),.event_latch(1'b0),.host_flag0(1'b0),.host_flag1(1'b0),
    .timer0_running(1'b0),.timer1_running(1'b0),.sync_locked(1'b0),.rx_field_val(8'h00),
    .csr_trap_vector(8'h80),.pc(pc),.exec_pc(exec_pc),.active_ucode(active),.imm_val(imm_val),.imm_dest(imm_dest),
    .next_addr_sel(nas),.cond_code(cc),.loop_ctrl(loop_ctrl),.branch_target(bt),.halted(halted),.trapped(trapped),
    .step_done(step_done),.cond_met(cond_met),.loop_cnt(loop_cnt),.illegal_insn_trap(trap),.in_delay_slot(ds));

  always @(posedge clk) sram_q <= mem[pc];

  integer errors = 0;
  task check(input cond, input string msg);
    begin if (!cond) begin errors = errors + 1; $display("  FAIL: %0s", msg); end
          else $display("  ok:   %0s", msg); end
  endtask
  task cyc; begin @(posedge clk); #1; end endtask

  // Per-word execution counters, keyed by the PIN_OUT_VAL marker each word carries
  integer fired [0:15];
  integer i, cyc_n, bad_pc, fired_11_before;
  always @(posedge clk) if (rst_n && active[25:22] != 0) fired[active[25:22]] <= fired[active[25:22]] + 1;
  // exec_pc must equal the marker for every executing marked word
  always @(posedge clk) if (rst_n && active[25:22] >= 1 && active[25:22] <= 7 && exec_pc[3:0] != active[25:22]) bad_pc <= bad_pc + 1;

  initial begin
    for (i = 0; i < 256; i = i + 1) mem[i] = 64'd0;
    for (i = 0; i < 16; i = i + 1) fired[i] = 0;
    bad_pc = 0;
    // Words 1..7 carry marker = address in PIN_OUT_VAL[3:0]; word 2 is a PACE_WAIT on Timer 0
    for (i = 1; i < 8; i = i + 1) mem[i][25:22] = i[3:0];
    mem[2][PACE_WAIT_BIT] = 1'b1;
    // Timer 1 is tied low. This relative branch must fall through to
    // words 4..7, without suppressing or re-executing any marker.
    mem[3][NEXT_ADDR_MSB:NEXT_ADDR_LSB] = NEXT_BRANCH_REL;
    mem[3][COND_CODE_MSB:COND_CODE_LSB] = COND_TIMER1_ZERO;
    mem[3][BRANCH_TARGET_MSB:BRANCH_TARGET_LSB] = 6'd9;
    // Trap handler at 0x80..0x82 carries markers 8,9,10 (0x80 -> exec_pc[3:0]=0 so markers use 8..10 with pc check disabled below)
    mem[8'h80][25:22] = 4'd8; mem[8'h81][25:22] = 4'd9; mem[8'h82][25:22] = 4'd10;
    // Word 0x0A: another PACE_WAIT used for the trap-during-stall case (marker 11)
    mem[8'h0A][PACE_WAIT_BIT] = 1'b1; mem[8'h0A][25:22] = 4'd11;

    repeat (2) cyc; rst_n = 1;

    // ---------------- 1. PACE_WAIT release ----------------
    $display("[PACE_WAIT] word 2 waits on Timer0; release with a 1-cycle terminal-count pulse");
    for (cyc_n = 0; cyc_n < 16; cyc_n = cyc_n + 1) begin
      if (cyc_n == 8) t0z = 1;
      if (cyc_n == 9) t0z = 0;
      cyc;
    end
    check(fired[1] == 1, "word 1 executed once");
    check(fired[2] == 1, "PACE_WAIT word 2 executed exactly once (on release)");
    check(fired[3] == 1, "word 3 executed once (no double dispatch)");
    check(fired[4] == 1 && fired[5] == 1 && fired[6] == 1 && fired[7] == 1, "words 4..7 executed once each");
    check(bad_pc == 0, "exec_pc matched the executing word in every cycle");

    // ---------------- 2. Hardware trap on stuff_err level ----------------
    // The sequencer is now running through NOPs at 0x0B..; hold stuff_err high for 3 cycles.
    $display("[HW TRAP] stuff_err held high 3 cycles while running");
    t0z = 1;                            // keep any later PACE_WAIT from stalling here
    wait (exec_pc == 8'h0C); #1;
    stuff_err = 1; cyc; cyc; cyc; stuff_err = 0;
    repeat (4) cyc;
    check(trapped == 1, "trapped flag set");
    check(fired[8] == 1, "handler word 0x80 executed exactly once (no re-vectoring while level high)");
    check(fired[9] == 1 && fired[10] == 1, "handler words 0x81/0x82 executed once each");
    // A second rising edge while trapped must be masked
    stuff_err = 1; cyc; stuff_err = 0; repeat (3) cyc;
    check(fired[8] == 1, "second stuff_err edge masked while trapped");
    // Acknowledge, then a new edge traps again
    trap_ack = 1; cyc; trap_ack = 0;
    check(trapped == 0, "trap_ack clears trapped");
    stuff_err = 1; cyc; stuff_err = 0; repeat (3) cyc;
    check(fired[8] == 2, "new stuff_err edge after ack traps again");
    trap_ack = 1; cyc; trap_ack = 0;

    // ---------------- 3. Trap during a PACE_WAIT stall ----------------
    $display("[HW TRAP during stall] jump to 0x0A (PACE_WAIT, timer never expires), then raise stuff_err");
    // Force the sequencer to 0x0A by resetting and pre-loading a jump at 0: word 0 = BRANCH_ABS 0x0A
    core_run = 0; cyc; 
    mem[0][NEXT_ADDR_MSB:NEXT_ADDR_LSB] = NEXT_BRANCH_ABS; mem[0][IMM_MSB:IMM_LSB] = 8'h0A; mem[0][IMM_DEST_MSB:IMM_DEST_LSB] = IMM_DEST_BRANCH_ABS;
    t0z = 0; core_run = 1;
    fired_11_before = fired[11];
    wait (exec_pc == 8'h0A); repeat (4) cyc;
    check(active == 64'd0 && exec_pc == 8'h0A, "stalled in PACE_WAIT at 0x0A");
    stuff_err = 1; cyc; stuff_err = 0; repeat (3) cyc;
    check(trapped == 1 && fired[8] == 3, "trap taken while stalled; handler executed");
    check(fired[11] == fired_11_before, "abandoned PACE_WAIT word did not execute");

    if (errors == 0) $display("REGRESS PASS: tb_sbb03_pace_trap");
    else             $display("REGRESS FAIL: tb_sbb03_pace_trap (%0d errors)", errors);
    $finish;
  end
endmodule
