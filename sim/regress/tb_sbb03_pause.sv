// ============================================================================
// File: sim/regress/tb_sbb03_pause.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Description: Comprehensive regression testbench for SBB-03 pause, resume,
//              single-step, exception tracking, and hardware loops:
//              1. Reference uninterrupted run with branches and delay slots:
//                 Trace: 0, 1, 2, 3, 6, 7, 8, 0, 1, 2, 3, 6, 7, 8...
//              2. Pause-at-every-offset property test: pause for 5 cycles at
//                 every execution offset; assert trace matches reference exactly.
//              3. Step-versus-run equivalence: single-step execution must match
//                 running trace exactly (never skip delay slots 3 and 8).
//              4. Error while paused must trap upon resume (frozen trap-edge detector).
//              5. Illegal branch in delay slot across a pause must still trap.
//              6. Hardware trap at all 14 cycle offsets without pause (no hijacking).
//              7. Hardware trap at all 14 cycle offsets with pause right after trap.
//              8. Hardware loop counter & branch across 30 pause points & 30 steps.
// ============================================================================

`timescale 1ns/1ps

import proto_pkg::*;

module tb_sbb03_pause;

  reg        clk = 0;
  always #10 clk = ~clk;

  reg        rst_n = 0;
  reg        core_run = 0;
  reg        single_step = 0;
  reg        trap_ack = 0;
  reg        stuff_err = 0;
  reg [7:0]  csr_trap_vector = 8'h80;

  // 256x64 Synchronous SRAM Model
  reg  [63:0] mem [0:255];
  reg  [63:0] sram_q;
  wire [7:0]  pc;
  wire [7:0]  exec_pc;
  wire [63:0] active_ucode;

  wire [7:0]  imm_val;
  wire [1:0]  imm_dest;
  wire [2:0]  next_addr_sel;
  wire [3:0]  cond_code;
  wire [1:0]  loop_ctrl;
  wire [5:0]  branch_target;
  wire        halted;
  wire        trapped;
  wire        step_done;
  wire        cond_met;
  wire [7:0]  loop_cnt;
  wire        illegal_insn_trap;
  wire        in_delay_slot;

  reg [7:0]  sync_uio_in = 8'h00;
  reg [3:0]  csr_cond_pin_sel = 4'd0;
  reg        rx_sampled_bit = 0;
  reg        bit_monitor_err = 0;
  reg        event_latch = 0;
  reg        host_flag0 = 0;
  reg        host_flag1 = 0;
  reg        timer0_running = 0;
  reg        timer1_running = 0;
  reg        sync_locked = 0;
  reg [7:0]  rx_field_val = 8'h00;

  // DUT Instance
  sbb03_seq dut (
      .clk               (clk),
      .rst_n             (rst_n),
      .core_run          (core_run),
      .single_step       (single_step),
      .instr_word        (sram_q),
      .trap_ack          (trap_ack),
      .sync_uio_in       (sync_uio_in),
      .csr_cond_pin_sel  (csr_cond_pin_sel),
      .timer0_zero       (1'b0),
      .timer1_zero       (1'b0),
      .crc_valid         (1'b0),
      .tx_fifo_empty     (1'b0),
      .tx_fifo_full      (1'b0),
      .rx_fifo_empty     (1'b1),
      .rx_fifo_full      (1'b0),
      .stuff_err         (stuff_err),
      .arb_lost          (1'b0),
      .glitch_trig       (1'b0),
      .tx_frame_done     (1'b0),
      .tx_frame_busy     (1'b0),
      .rx_frame_done     (1'b0),
      .rx_sampled_bit    (rx_sampled_bit),
      .bit_monitor_err   (bit_monitor_err),
      .event_latch       (event_latch),
      .host_flag0        (host_flag0),
      .host_flag1        (host_flag1),
      .timer0_running    (timer0_running),
      .timer1_running    (timer1_running),
      .sync_locked       (sync_locked),
      .rx_field_val      (rx_field_val),
      .csr_trap_vector   (csr_trap_vector),
      .pc                (pc),
      .exec_pc           (exec_pc),
      .active_ucode      (active_ucode),
      .imm_val           (imm_val),
      .imm_dest          (imm_dest),
      .next_addr_sel     (next_addr_sel),
      .cond_code         (cond_code),
      .loop_ctrl         (loop_ctrl),
      .branch_target     (branch_target),
      .halted            (halted),
      .trapped           (trapped),
      .step_done         (step_done),
      .cond_met          (cond_met),
      .loop_cnt          (loop_cnt),
      .illegal_insn_trap (illegal_insn_trap),
      .in_delay_slot     (in_delay_slot)
  );

  // Synchronous SRAM Macro Read Port
  always @(posedge clk) begin
    sram_q <= mem[pc];
  end

  // Cycle driver task: advances clock and samples execution mid-cycle at negedge clk
  task step_cycle(output reg did_exec, output reg [7:0] sampled_pc);
    begin
      @(negedge clk);
      did_exec = dut.issue_valid;
      sampled_pc = exec_pc;
      @(posedge clk);
      #1;
    end
  endtask

  integer errors = 0;
  task check(input cond, input string msg);
    begin
      if (!cond) begin
        errors = errors + 1;
        $display("  FAIL: %0s", msg);
      end else begin
        $display("  ok:   %0s", msg);
      end
    end
  endtask

  // Reference and test traces (each entry records exec_pc when an instruction executes)
  localparam TRACE_LEN = 35;
  reg [7:0] ref_trace [0:TRACE_LEN-1];
  reg [7:0] test_trace [0:TRACE_LEN-1];

  localparam LOOP_TRACE_LEN = 30;
  reg [7:0] loop_ref_trace [0:LOOP_TRACE_LEN-1];
  reg [7:0] loop_test_trace [0:LOOP_TRACE_LEN-1];

  integer i, pause_offset, trace_idx;
  integer trap_offset, handler_idx;
  reg did_exec;
  reg [7:0] sampled_pc;

  initial begin
    $display("=== SBB-03 Pause / Resume / Step Comprehensive Property Verification ===");

    // Initialize memory:
    for (i = 0; i < 256; i = i + 1) mem[i] = 64'd0;

    // Microcode Program:
    // PC 0: NOP (sequential)
    // PC 1: NOP (sequential)
    // PC 2: Branch ABS 6 (COND_ALWAYS = 0)
    // PC 3: NOP (delay slot for PC 2)
    // PC 4: NOP (unreachable in taken branch)
    // PC 5: NOP (unreachable in taken branch)
    // PC 6: NOP (target, sequential)
    // PC 7: Branch ABS 0 (COND_ALWAYS = 0)
    // PC 8: NOP (delay slot for PC 7)
    mem[0] = 64'd0;
    mem[1] = 64'd0;
    mem[2] = (64'd6 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34); // Branch ABS 6
    mem[3] = 64'd0; // Delay slot
    mem[4] = 64'd0;
    mem[5] = 64'd0;
    mem[6] = 64'd0;
    mem[7] = (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34); // Branch ABS 0
    mem[8] = 64'd0; // Delay slot

    // ------------------------------------------------------------------------
    // 1. Capture Uninterrupted Reference Execution Trace
    // ------------------------------------------------------------------------
    rst_n = 0; core_run = 0; single_step = 0; trap_ack = 0; stuff_err = 0;
    repeat (2) step_cycle(did_exec, sampled_pc);
    rst_n = 1;
    repeat (2) step_cycle(did_exec, sampled_pc);

    core_run = 1;
    trace_idx = 0;
    while (trace_idx < TRACE_LEN) begin
      step_cycle(did_exec, sampled_pc);
      if (did_exec) begin
        ref_trace[trace_idx] = sampled_pc;
        trace_idx = trace_idx + 1;
      end
    end
    core_run = 0;
    repeat (2) step_cycle(did_exec, sampled_pc);

    $write("Reference Trace: ");
    for (i = 0; i < 14; i = i + 1) $write("%0d ", ref_trace[i]);
    $write("...\n");

    // Verify expected reference cycle: 0 1 2 3 6 7 8 0 1 2 3 6 7 8
    check(ref_trace[0] == 0 && ref_trace[1] == 1 && ref_trace[2] == 2 && ref_trace[3] == 3 &&
          ref_trace[4] == 6 && ref_trace[5] == 7 && ref_trace[6] == 8 && ref_trace[7] == 0 &&
          ref_trace[8] == 1 && ref_trace[9] == 2 && ref_trace[10] == 3 && ref_trace[11] == 6,
          "Reference uninterrupted execution matches 0 1 2 3 6 7 8 0 1 2 3 6 7 8");

    // ------------------------------------------------------------------------
    // 2. Pause-at-Every-Offset Property Test (offsets 1 to 20)
    // ------------------------------------------------------------------------
    $display("\n[Property Test 2] Testing 5-cycle pause at every execution offset 1..20...");
    for (pause_offset = 1; pause_offset <= 20; pause_offset = pause_offset + 1) begin
      // Reset
      rst_n = 0; core_run = 0; single_step = 0;
      repeat (2) step_cycle(did_exec, sampled_pc);
      rst_n = 1;
      repeat (2) step_cycle(did_exec, sampled_pc);

      core_run = 1;
      trace_idx = 0;
      // Run until pause_offset instructions executed
      while (trace_idx < pause_offset) begin
        step_cycle(did_exec, sampled_pc);
        if (did_exec) begin
          test_trace[trace_idx] = sampled_pc;
          trace_idx = trace_idx + 1;
        end
      end

      // PAUSE for 5 cycles
      core_run = 0;
      for (i = 0; i < 5; i = i + 1) begin
        step_cycle(did_exec, sampled_pc);
        if (did_exec || active_ucode != 64'd0 || halted != 1'b1) begin
          check(0, $sformatf("Offset %0d: Active microcode not masked during pause (cyc %0d)", pause_offset, i));
        end
      end

      // RESUME
      core_run = 1;
      while (trace_idx < TRACE_LEN) begin
        step_cycle(did_exec, sampled_pc);
        if (did_exec) begin
          test_trace[trace_idx] = sampled_pc;
          trace_idx = trace_idx + 1;
        end
      end
      core_run = 0;
      step_cycle(did_exec, sampled_pc);

      // Compare test_trace against ref_trace
      for (i = 0; i < TRACE_LEN; i = i + 1) begin
        if (test_trace[i] != ref_trace[i]) begin
          $display("FAIL: Mismatch at pause_offset=%0d, index=%0d: expected exec_pc=%0d, got %0d",
                   pause_offset, i, ref_trace[i], test_trace[i]);
          check(0, $sformatf("Pause at offset %0d preserved execution trace", pause_offset));
          i = TRACE_LEN;
        end
      end
    end
    check(errors == 0, "Pause at all offsets 1..20 passed with 100% trace equivalence (no lost branches or skipped words)");

    // ------------------------------------------------------------------------
    // 3. Step-Versus-Run Equivalence Test
    // ------------------------------------------------------------------------
    $display("\n[Property Test 3] Testing single-step execution equivalence...");
    rst_n = 0; core_run = 0; single_step = 0;
    repeat (2) step_cycle(did_exec, sampled_pc);
    rst_n = 1;
    repeat (2) step_cycle(did_exec, sampled_pc);

    trace_idx = 0;
    while (trace_idx < TRACE_LEN) begin
      single_step = 1;
      step_cycle(did_exec, sampled_pc);
      if (did_exec) begin
        test_trace[trace_idx] = sampled_pc;
        trace_idx = trace_idx + 1;
      end
      single_step = 0;
      // Hold in paused state for a cycle between steps
      step_cycle(did_exec, sampled_pc);
    end

    for (i = 0; i < TRACE_LEN; i = i + 1) begin
      if (test_trace[i] != ref_trace[i]) begin
        $display("FAIL: Single-step mismatch at index=%0d: expected exec_pc=%0d, got %0d",
                 i, ref_trace[i], test_trace[i]);
        check(0, "Single-step matches running trace");
        i = TRACE_LEN;
      end
    end
    check(errors == 0, "Single-step execution matches running trace exactly (delay slots 3 and 8 executed, never skipped)");

    // ------------------------------------------------------------------------
    // 4. Trap Arriving While Paused
    // ------------------------------------------------------------------------
    $display("\n[Property Test 4] Testing hardware trap arriving while paused...");
    rst_n = 0; core_run = 0; single_step = 0; stuff_err = 0;
    repeat (2) step_cycle(did_exec, sampled_pc);
    rst_n = 1;
    repeat (2) step_cycle(did_exec, sampled_pc);

    core_run = 1;
    repeat (5) step_cycle(did_exec, sampled_pc);

    // Pause
    core_run = 0;
    repeat (3) step_cycle(did_exec, sampled_pc);
    check(trapped == 0, "trapped=0 while paused before error");

    // Raise stuff_err while paused
    stuff_err = 1;
    repeat (3) step_cycle(did_exec, sampled_pc);
    check(trapped == 0, "trapped still 0 while paused (trap deferred to resume)");

    // Resume
    core_run = 1;
    step_cycle(did_exec, sampled_pc); // resume bubble
    step_cycle(did_exec, sampled_pc); // first active cycle: hw_trap fires!
    stuff_err = 0;
    step_cycle(did_exec, sampled_pc); // trap latched: first cycle of trap handler

    check(trapped == 1, "trapped=1 asserted upon resume after error during pause");
    check(exec_pc == csr_trap_vector, "exec_pc redirected to csr_trap_vector (0x80)");

    // ------------------------------------------------------------------------
    // 5. Illegal Branch in Delay Slot Across a Pause
    // ------------------------------------------------------------------------
    $display("\n[Property Test 5] Testing illegal delay-slot branch across pause...");
    // Load illegal branch into delay slot Word 3:
    mem[3] = (64'd10 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34); // Branch ABS 10 in delay slot!

    rst_n = 0; core_run = 0; single_step = 0; trap_ack = 0; stuff_err = 0;
    repeat (2) step_cycle(did_exec, sampled_pc);
    rst_n = 1;
    repeat (2) step_cycle(did_exec, sampled_pc);

    core_run = 1;
    // Word 0, 1, 2 (branch at 2):
    while (exec_pc != 8'd02) step_cycle(did_exec, sampled_pc);
    step_cycle(did_exec, sampled_pc); // End of Word 2 execution; Word 3 (delay slot) about to execute

    // Pause right before delay slot Word 3 executes!
    core_run = 0;
    repeat (5) step_cycle(did_exec, sampled_pc);
    check(in_delay_slot == 1'b1, "in_delay_slot flag preserved across pause");

    // Resume: delay slot Word 3 executes with illegal branch
    core_run = 1;
    step_cycle(did_exec, sampled_pc); // resume bubble
    step_cycle(did_exec, sampled_pc); // Word 3 executes with illegal delay slot branch!

    check(illegal_insn_trap == 1'b1, "illegal_insn_trap caught illegal branch in delay slot after pause");
    step_cycle(did_exec, sampled_pc); // trap status latched
    check(trapped == 1'b1, "core trapped on illegal delay slot branch");

    // ------------------------------------------------------------------------
    // 6. Hardware Trap at Every Cycle Offset (Without Pause)
    // ------------------------------------------------------------------------
    $display("\n[Property Test 6] Testing hardware trap at every cycle offset 1..14 (no pause)...");
    mem[3] = 64'd0; // Restore golden delay slot
    for (i = 0; i < 16; i = i + 1) mem[csr_trap_vector + i] = 64'd0;

    for (trap_offset = 1; trap_offset <= 14; trap_offset = trap_offset + 1) begin
      // Reset core and clear trap
      rst_n = 0; core_run = 0; single_step = 0; trap_ack = 0; stuff_err = 0;
      repeat (2) step_cycle(did_exec, sampled_pc);
      rst_n = 1;
      repeat (2) step_cycle(did_exec, sampled_pc);

      core_run = 1;
      trace_idx = 0;
      // Run until trap_offset instructions executed
      while (trace_idx < trap_offset) begin
        @(negedge clk);
        did_exec = dut.issue_valid;
        sampled_pc = exec_pc;
        if (did_exec) begin
          test_trace[trace_idx] = sampled_pc;
          trace_idx = trace_idx + 1;
          // If this is the trap_offset instruction, assert stuff_err now
          if (trace_idx == trap_offset) begin
            stuff_err = 1;
          end
        end
        @(posedge clk);
        #1;
      end

      // Deassert stuff_err on next cycle
      @(negedge clk);
      stuff_err = 0;
      @(posedge clk);
      #1;

      // Collect 4 instructions from the trap handler
      handler_idx = 0;
      while (handler_idx < 4) begin
        step_cycle(did_exec, sampled_pc);
        if (did_exec) begin
          test_trace[trace_idx] = sampled_pc;
          trace_idx = trace_idx + 1;
          handler_idx = handler_idx + 1;
        end
      end

      core_run = 0;
      step_cycle(did_exec, sampled_pc);

      // Verify prefix matches reference trace
      for (i = 0; i < trap_offset; i = i + 1) begin
        if (test_trace[i] != ref_trace[i]) begin
          $display("FAIL: Pre-trap prefix mismatch at trap_offset=%0d, index=%0d: expected exec_pc=%0d, got %0d",
                   trap_offset, i, ref_trace[i], test_trace[i]);
          check(0, $sformatf("Trap at offset %0d pre-trap prefix", trap_offset));
          i = trap_offset;
        end
      end

      // Verify handler sequence is csr_trap_vector, csr_trap_vector+1, ...
      for (i = 0; i < 4; i = i + 1) begin
        if (test_trace[trap_offset + i] != (csr_trap_vector + i)) begin
          $display("FAIL: Trap handler hijacked at trap_offset=%0d, handler word %0d: expected exec_pc=%0d, got %0d",
                   trap_offset, i, csr_trap_vector + i, test_trace[trap_offset + i]);
          check(0, $sformatf("Trap at offset %0d handler sequence", trap_offset));
          i = 4;
        end
      end
    end
    check(errors == 0, "Hardware trap at all offsets 1..14 (no pause) executed handler vector without branch hijacking");

    // ------------------------------------------------------------------------
    // 7. Hardware Trap at Every Cycle Offset (With Pause Right After Trap)
    // ------------------------------------------------------------------------
    $display("\n[Property Test 7] Testing hardware trap at every cycle offset 1..14 with pause right after trap...");
    for (trap_offset = 1; trap_offset <= 14; trap_offset = trap_offset + 1) begin
      // Reset core and clear trap
      rst_n = 0; core_run = 0; single_step = 0; trap_ack = 0; stuff_err = 0;
      repeat (2) step_cycle(did_exec, sampled_pc);
      rst_n = 1;
      repeat (2) step_cycle(did_exec, sampled_pc);

      core_run = 1;
      trace_idx = 0;
      // Run until trap_offset instructions executed
      while (trace_idx < trap_offset) begin
        @(negedge clk);
        did_exec = dut.issue_valid;
        sampled_pc = exec_pc;
        if (did_exec) begin
          test_trace[trace_idx] = sampled_pc;
          trace_idx = trace_idx + 1;
          if (trace_idx == trap_offset) begin
            stuff_err = 1;
          end
        end
        @(posedge clk);
        #1;
      end

      // Trap edge has registered at posedge clk.
      // Now pause immediately on the bubble cycle!
      @(negedge clk);
      stuff_err = 0;
      core_run = 0; // PAUSE right after trap
      @(posedge clk);
      #1;

      // Hold paused for 5 cycles
      repeat (5) step_cycle(did_exec, sampled_pc);

      // RESUME
      core_run = 1;

      // Collect 4 instructions from the trap handler
      handler_idx = 0;
      while (handler_idx < 4) begin
        step_cycle(did_exec, sampled_pc);
        if (did_exec) begin
          test_trace[trace_idx] = sampled_pc;
          trace_idx = trace_idx + 1;
          handler_idx = handler_idx + 1;
        end
      end

      core_run = 0;
      step_cycle(did_exec, sampled_pc);

      // Verify prefix matches reference trace
      for (i = 0; i < trap_offset; i = i + 1) begin
        if (test_trace[i] != ref_trace[i]) begin
          $display("FAIL: Pre-trap prefix mismatch at trap_offset=%0d, index=%0d: expected exec_pc=%0d, got %0d",
                   trap_offset, i, ref_trace[i], test_trace[i]);
          check(0, $sformatf("Trap-with-pause at offset %0d pre-trap prefix", trap_offset));
          i = trap_offset;
        end
      end

      // Verify handler sequence is csr_trap_vector, csr_trap_vector+1, ...
      for (i = 0; i < 4; i = i + 1) begin
        if (test_trace[trap_offset + i] != (csr_trap_vector + i)) begin
          $display("FAIL: Trap handler hijacked after pause at trap_offset=%0d, handler word %0d: expected exec_pc=%0d, got %0d",
                   trap_offset, i, csr_trap_vector + i, test_trace[trap_offset + i]);
          check(0, $sformatf("Trap-with-pause at offset %0d handler sequence", trap_offset));
          i = 4;
        end
      end
    end
    check(errors == 0, "Hardware trap at all offsets 1..14 (with pause) resumed cleanly into handler without re-executing flushed words");

    // ------------------------------------------------------------------------
    // 8. Hardware Loop Counter & Branch Across Pauses and Single Steps
    // ------------------------------------------------------------------------
    $display("\n[Property Test 8] Testing hardware loop body (11 12 13) x 3, then 14 across pauses and single steps...");
    for (i = 0; i < 256; i = i + 1) mem[i] = 64'd0;

    // Microcode Program:
    // PC 0..9: NOP (sequential)
    // PC 10: LOOP_LOAD imm=2 (loop_ctrl=01, imm_dest=00, imm=2)
    // PC 11: NOP (loop body word 1)
    // PC 12: LOOP_DECR_BRANCH (loop_ctrl=10, branch_target=-1 to PC 11)
    // PC 13: NOP (delay slot for PC 12)
    // PC 14: NOP (loop exit)
    // PC 15..35: NOP
    mem[10] = (64'd2 << 56) | (64'd0 << 54) | (64'd1 << 32); // LOOP_LOAD imm=2
    mem[11] = 64'd0;                                          // Loop body
    mem[12] = (64'd2 << 32) | (64'd63 << 26);                 // LOOP_DECR_BRANCH rel=-1
    mem[13] = 64'd0;                                          // Delay slot
    mem[14] = 64'd0;                                          // Loop exit

    // 8a. Capture uninterrupted reference loop trace
    rst_n = 0; core_run = 0; single_step = 0; trap_ack = 0; stuff_err = 0;
    repeat (2) step_cycle(did_exec, sampled_pc);
    rst_n = 1;
    repeat (2) step_cycle(did_exec, sampled_pc);

    core_run = 1;
    trace_idx = 0;
    while (trace_idx < LOOP_TRACE_LEN) begin
      step_cycle(did_exec, sampled_pc);
      if (did_exec) begin
        loop_ref_trace[trace_idx] = sampled_pc;
        trace_idx = trace_idx + 1;
      end
    end
    core_run = 0;
    repeat (2) step_cycle(did_exec, sampled_pc);

    $write("Loop Reference Trace: ");
    for (i = 0; i < LOOP_TRACE_LEN; i = i + 1) $write("%0d ", loop_ref_trace[i]);
    $write("\n");

    check(loop_ref_trace[10] == 10 &&
          loop_ref_trace[11] == 11 && loop_ref_trace[12] == 12 && loop_ref_trace[13] == 13 &&
          loop_ref_trace[14] == 11 && loop_ref_trace[15] == 12 && loop_ref_trace[16] == 13 &&
          loop_ref_trace[17] == 11 && loop_ref_trace[18] == 12 && loop_ref_trace[19] == 13 &&
          loop_ref_trace[20] == 14,
          "Hardware loop reference execution matches (11 12 13) x 3, then 14");

    // 8b. Pause at every execution offset 1..30 (5 cycles pause)
    $display("\n[Property Test 8b] Testing 5-cycle pause at every loop execution offset 1..30...");
    for (pause_offset = 1; pause_offset <= LOOP_TRACE_LEN; pause_offset = pause_offset + 1) begin
      rst_n = 0; core_run = 0; single_step = 0;
      repeat (2) step_cycle(did_exec, sampled_pc);
      rst_n = 1;
      repeat (2) step_cycle(did_exec, sampled_pc);

      core_run = 1;
      trace_idx = 0;
      while (trace_idx < pause_offset) begin
        step_cycle(did_exec, sampled_pc);
        if (did_exec) begin
          loop_test_trace[trace_idx] = sampled_pc;
          trace_idx = trace_idx + 1;
        end
      end

      // PAUSE for 5 cycles
      core_run = 0;
      for (i = 0; i < 5; i = i + 1) begin
        step_cycle(did_exec, sampled_pc);
        if (did_exec || active_ucode != 64'd0 || halted != 1'b1) begin
          check(0, $sformatf("Loop pause offset %0d: Active microcode not masked during pause", pause_offset));
        end
      end

      // RESUME
      core_run = 1;
      while (trace_idx < LOOP_TRACE_LEN) begin
        step_cycle(did_exec, sampled_pc);
        if (did_exec) begin
          loop_test_trace[trace_idx] = sampled_pc;
          trace_idx = trace_idx + 1;
        end
      end
      core_run = 0;
      step_cycle(did_exec, sampled_pc);

      for (i = 0; i < LOOP_TRACE_LEN; i = i + 1) begin
        if (loop_test_trace[i] != loop_ref_trace[i]) begin
          $display("FAIL: Loop mismatch at pause_offset=%0d, index=%0d: expected exec_pc=%0d, got %0d",
                   pause_offset, i, loop_ref_trace[i], loop_test_trace[i]);
          check(0, $sformatf("Loop pause at offset %0d preserved execution trace", pause_offset));
          i = LOOP_TRACE_LEN;
        end
      end
    end
    check(errors == 0, "Hardware loop pause at all offsets 1..30 passed with 100% trace equivalence");

    // 8c. Single-step equivalence across 30 steps
    $display("\n[Property Test 8c] Testing hardware loop single-step equivalence (30 steps)...");
    rst_n = 0; core_run = 0; single_step = 0;
    repeat (2) step_cycle(did_exec, sampled_pc);
    rst_n = 1;
    repeat (2) step_cycle(did_exec, sampled_pc);

    trace_idx = 0;
    while (trace_idx < LOOP_TRACE_LEN) begin
      single_step = 1;
      step_cycle(did_exec, sampled_pc);
      if (did_exec) begin
        loop_test_trace[trace_idx] = sampled_pc;
        trace_idx = trace_idx + 1;
      end
      single_step = 0;
      step_cycle(did_exec, sampled_pc);
    end

    for (i = 0; i < LOOP_TRACE_LEN; i = i + 1) begin
      if (loop_test_trace[i] != loop_ref_trace[i]) begin
        $display("FAIL: Loop single-step mismatch at index=%0d: expected exec_pc=%0d, got %0d",
                 i, loop_ref_trace[i], loop_test_trace[i]);
        check(0, "Loop single-step matches running trace");
        i = LOOP_TRACE_LEN;
      end
    end
    check(errors == 0, "Hardware loop 30 single-steps match running trace exactly (loop counter survived all steps)");

    // ========================================================================
    // Property Test 9: ISA 2.5 "wait until condition" (NEXT_WAIT_COND)
    // ========================================================================
    $display("\n[Property Test 9] Testing ISA 2.5 'wait until condition' zero-overhead stall...");
    for (i = 0; i < 256; i = i + 1) mem[i] = 64'd0;
    // PC 0: wait until PIN_HIGH (NEXT_WAIT_COND=5, COND_PIN_HIGH=1)
    mem[0] = (64'd5 << 38) | (64'd1 << 34);
    // PC 1: Next instruction
    mem[1] = (64'd42 << 56) | (64'd1 << 54);

    rst_n = 0; core_run = 0; single_step = 0;
    csr_cond_pin_sel = 4'd0; sync_uio_in = 8'h00;
    repeat (2) step_cycle(did_exec, sampled_pc);
    rst_n = 1; core_run = 1;
    repeat (2) step_cycle(did_exec, sampled_pc);

    // Pin is low: core must stall at exec_pc = 0
    for (i = 0; i < 5; i = i + 1) begin
      step_cycle(did_exec, sampled_pc);
      if (sampled_pc != 8'd0 || did_exec) begin
        $display("FAIL: wait until condition did not stall: exec_pc=%0d did_exec=%b (expected pc=0, did_exec=0)", sampled_pc, did_exec);
        check(0, "wait until condition stalls while condition false");
        i = 5;
      end
    end
    check(sampled_pc == 8'd0 && !did_exec, "wait until condition stalled at PC 0 with issue_valid=0 while condition false");

    // Condition becomes true: the waiting instruction at PC 0 executes
    sync_uio_in[0] = 1'b1;
    step_cycle(did_exec, sampled_pc);
    check(did_exec == 1'b1 && sampled_pc == 8'd0, "wait until instruction issues on match");

    // On the very next cycle, sequencer advances to PC 1 with zero delay slot overhead
    step_cycle(did_exec, sampled_pc);
    check(did_exec == 1'b1 && sampled_pc == 8'd1, "sequencer advances to PC 1 on next cycle with 0 delay/bubble cycles");

    // ========================================================================
    // Property Test 10: ISA 2.5 loop_load_rx (LOOP_LOAD_RX)
    // ========================================================================
    $display("\n[Property Test 10] Testing ISA 2.5 loop_load_rx (masked and unmasked)...");
    for (i = 0; i < 256; i = i + 1) mem[i] = 64'd0;
    // PC 0: loop_load_rx mask=7 (LOOP_LOAD_RX=3, imm_val=7, imm_dest=0)
    mem[0] = (64'd7 << 56) | (64'd0 << 54) | (64'd3 << 32);
    // PC 1: loop_load_rx mask=0 (unmasked full byte)
    mem[1] = (64'd0 << 56) | (64'd0 << 54) | (64'd3 << 32);
    mem[2] = 64'd0;

    rst_n = 0; core_run = 0;
    rx_field_val = 8'h25; // 0x25 & 0x07 = 5
    repeat (2) step_cycle(did_exec, sampled_pc);
    rst_n = 1; core_run = 1;

    // Execute PC 0
    step_cycle(did_exec, sampled_pc);
    step_cycle(did_exec, sampled_pc);
    check(loop_cnt == 8'd5, "loop_load_rx with mask 7 correctly masked 0x25 to 5");

    // Execute PC 1 unmasked
    rx_field_val = 8'h3A;
    step_cycle(did_exec, sampled_pc);
    check(loop_cnt == 8'h3A, "loop_load_rx unmasked correctly loaded 0x3A");

    // ========================================================================
    // Property Test 11: Internal signals on CSR_COND_PIN_SEL (8 to 15)
    // ========================================================================
    $display("\n[Property Test 11] Testing internal signals on CSR_COND_PIN_SEL 8..15...");
    for (int sel = 8; sel <= 15; sel = sel + 1) begin
      csr_cond_pin_sel = sel[3:0];
      // Test when signal = 0
      case (sel)
        8:  rx_sampled_bit  = 1'b0;
        9:  bit_monitor_err = 1'b0;
        10: event_latch     = 1'b0;
        11: host_flag0      = 1'b0;
        12: host_flag1      = 1'b0;
        13: timer0_running  = 1'b0;
        14: timer1_running  = 1'b0;
        15: sync_locked     = 1'b0;
      endcase
      #1;
      check(dut.u_cond_eval.sel_pin_val == 1'b0, "Internal condition signal reads 0 when deasserted");

      // Test when signal = 1
      case (sel)
        8:  rx_sampled_bit  = 1'b1;
        9:  bit_monitor_err = 1'b1;
        10: event_latch     = 1'b1;
        11: host_flag0      = 1'b1;
        12: host_flag1      = 1'b1;
        13: timer0_running  = 1'b1;
        14: timer1_running  = 1'b1;
        15: sync_locked     = 1'b1;
      endcase
      #1;
      check(dut.u_cond_eval.sel_pin_val == 1'b1, "Internal condition signal reads 1 when asserted");
    end

    // Clean finish
    if (errors == 0) begin
      $display("\n========================================================");
      $display("  ALL SBB-03 PAUSE, STEP, TRAP, LOOP & ISA 2.5 TESTS PASSED (11/11)");
      $display("========================================================");
      $display("REGRESS PASS: tb_sbb03_pause");
    end else begin
      $display("\nREGRESS FAIL: tb_sbb03_pause (%0d errors)", errors);
    end

    $finish(errors != 0);
  end

endmodule
