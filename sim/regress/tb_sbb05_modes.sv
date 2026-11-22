// ============================================================================
// File: sim/regress/tb_sbb05_modes.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-05 (Timing, Pacing & Fractional-N Baud Engine-Let)
// Description: Targeted regression testbench verifying Review 6 findings:
//              1. HALT immediate deactivation & single-strobe restart
//              2. Dynamic CSR reload change mid-stream
//              3. Timer 1 Fractional-N accumulation (zero drift)
//              4. Deterministic start with pending carry (no double stretch)
//              5. Timestamp trigger sources & edge polarities
//              6. Glitch trigger condition index multiplexer
//              7. Prescaler start phase synchronization
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_sbb05_modes;

  reg        clk;
  reg        rst_n;
  reg        core_paused;
  reg        ucode_timer_start;
  reg        ucode_timer_sel;
  reg [1:0]  ucode_timer_mode;
  reg [7:0]  csr_timer0_reload_lo;
  reg [7:0]  csr_timer0_reload_hi;
  reg [7:0]  csr_timer0_frac;
  reg [7:0]  csr_timer1_reload_lo;
  reg [7:0]  csr_timer1_reload_hi;
  reg [7:0]  csr_timer1_frac;
  reg [7:0]  csr_timer_sample_pt;
  reg [7:0]  csr_prescaler_div;
  reg [7:0]  csr_glitch_width;
  reg [7:0]  csr_glitch_trigger;
  reg [7:0]  csr_timestamp_cfg;
  reg [7:0]  csr_timer_resync;
  reg [6:0]  csr_event_latch_ctrl;
  reg [3:0]  csr_cond_pin_sel;
  reg [2:0]  csr_deser_in_pin;
  reg [7:0]  sync_uio_in;
  reg        timer1_arm_half_bit;
  reg        timer1_arm_full_bit;
  reg        timer1_abort_halt;
  reg        hft_match;
  reg        glitch_arm_strobe;
  reg        clear_glitch_trig;
  reg        clear_event_latch;

  wire        timer0_zero;
  wire        timer1_zero;
  wire        timer0_sample_strobe;
  wire        glitch_pulse_out;
  wire        glitch_trig;
  wire        event_latch;
  wire        timer0_running;
  wire        timer1_running;
  wire [7:0]  csr_timestamp_b0;
  wire [7:0]  csr_timestamp_b1;
  wire [7:0]  csr_timestamp_b2;
  wire [7:0]  csr_timestamp_b3;
  wire [31:0] freerun_timestamp;
  wire [15:0] timer0_cnt;
  wire [15:0] timer1_cnt;

  sbb05_time dut (
      .clk                  (clk),
      .rst_n                (rst_n),
      .core_paused          (core_paused),
      .ucode_timer_start    (ucode_timer_start),
      .ucode_timer_sel      (ucode_timer_sel),
      .ucode_timer_mode     (ucode_timer_mode),
      .csr_timer0_reload_lo (csr_timer0_reload_lo),
      .csr_timer0_reload_hi (csr_timer0_reload_hi),
      .csr_timer0_frac      (csr_timer0_frac),
      .csr_timer1_reload_lo (csr_timer1_reload_lo),
      .csr_timer1_reload_hi (csr_timer1_reload_hi),
      .csr_timer1_frac      (csr_timer1_frac),
      .csr_timer_sample_pt  (csr_timer_sample_pt),
      .csr_prescaler_div    (csr_prescaler_div),
      .csr_glitch_width     (csr_glitch_width),
      .csr_glitch_trigger   (csr_glitch_trigger),
      .csr_timestamp_cfg    (csr_timestamp_cfg),
      .csr_timer_resync     (csr_timer_resync),
      .csr_event_latch_ctrl (csr_event_latch_ctrl),
      .csr_cond_pin_sel     (csr_cond_pin_sel),
      .csr_deser_in_pin     (csr_deser_in_pin),
      .sync_uio_in          (sync_uio_in),
      .tx_frame_busy        (1'b0),
      .timer1_arm_half_bit  (timer1_arm_half_bit),
      .timer1_arm_full_bit  (timer1_arm_full_bit),
      .timer1_abort_halt    (timer1_abort_halt),
      .sfd_event            (timer1_arm_half_bit),
      .hft_match            (hft_match),
      .glitch_arm_strobe    (glitch_arm_strobe),
      .clear_glitch_trig    (clear_glitch_trig),
      .clear_event_latch    (clear_event_latch),
      .timer0_zero          (timer0_zero),
      .timer1_zero          (timer1_zero),
      .timer0_sample_strobe (timer0_sample_strobe),
      .glitch_pulse_out     (glitch_pulse_out),
      .glitch_trig          (glitch_trig),
      .event_latch          (event_latch),
      .timer0_running       (timer0_running),
      .timer1_running       (timer1_running),
      .csr_timestamp_b0     (csr_timestamp_b0),
      .csr_timestamp_b1     (csr_timestamp_b1),
      .csr_timestamp_b2     (csr_timestamp_b2),
      .csr_timestamp_b3     (csr_timestamp_b3),
      .freerun_timestamp    (freerun_timestamp),
      .timer0_cnt           (timer0_cnt),
      .timer1_cnt           (timer1_cnt)
  );

  always #10 clk = ~clk;

  integer cycle_count;
  always @(posedge clk) cycle_count = cycle_count + 1;

  integer errors = 0;
  task check(input bit cond, input string msg);
    begin
      if (!cond) begin
        errors = errors + 1;
        $display("  FAIL [cycle %0d]: %s", cycle_count, msg);
      end else begin
        $display("  ok:   %s", msg);
      end
    end
  endtask

  task cyc;
    begin
      @(posedge clk);
      #1;
    end
  endtask

  integer i, t_start, t_done, dt, total_cycles;
  integer t_first, t_second, t_third;
  integer spurious_zeros;
  reg [31:0] ts_val;
  reg [31:0] ts_val1, ts_val2, ts_val3, ts_val4, ts_man1, ts_man6, ts_man_new;

  initial begin
    clk                  = 0;
    rst_n                = 0;
    core_paused          = 0;
    ucode_timer_start    = 0;
    ucode_timer_sel      = 0;
    ucode_timer_mode     = TIMER_MODE_PERIODIC;
    csr_timer0_reload_lo = 8'd8;
    csr_timer0_reload_hi = 8'd0;
    csr_timer0_frac      = 8'd0;
    csr_timer1_reload_lo = 8'd10;
    csr_timer1_reload_hi = 8'd0;
    csr_timer1_frac      = 8'd0;
    csr_timer_sample_pt  = 8'd2;
    csr_prescaler_div    = 8'd0;
    csr_glitch_width     = 8'd1;
    csr_glitch_trigger   = 8'd0;
    csr_timestamp_cfg    = 8'd0;
    csr_timer_resync     = 8'd0;
    csr_event_latch_ctrl = 7'd0;
    csr_cond_pin_sel     = 4'd0;
    csr_deser_in_pin     = 3'd0;
    sync_uio_in          = 8'd0;
    timer1_arm_half_bit  = 0;
    timer1_arm_full_bit  = 0;
    timer1_abort_halt    = 0;
    hft_match            = 0;
    glitch_arm_strobe    = 0;
    clear_glitch_trig    = 0;
    clear_event_latch    = 0;
    cycle_count          = 0;

    repeat (3) cyc;
    rst_n = 1;
    cyc;

    // ========================================================================
    // Review 6 Item 1: TIMER_MODE_HALT on start cycle & restart after HALT
    // ========================================================================
    $display("[Review 6 - Item 1] TIMER_MODE_HALT on start cycle & restart after HALT");
    // Start running periodic
    csr_timer0_reload_lo = 8'd6;
    ucode_timer_sel      = 1'b0;
    ucode_timer_mode     = TIMER_MODE_PERIODIC;
    ucode_timer_start    = 1'b1;
    cyc;
    ucode_timer_start    = 1'b0;

    // Wait for one terminal count
    while (!timer0_zero) cyc;
    check(timer0_zero == 1'b1, "Timer 0 running periodic before HALT test");
    cyc;

    // Now issue TIMER_START with TIMER_MODE_HALT
    ucode_timer_mode  = TIMER_MODE_HALT;
    ucode_timer_start = 1'b1;
    cyc;
    ucode_timer_start = 1'b0;

    // Verify Timer 0 halts immediately: 0 terminal pulses over the next 30 cycles
    spurious_zeros = 0;
    repeat (30) begin
      if (timer0_zero) spurious_zeros = spurious_zeros + 1;
      cyc;
    end
    check(spurious_zeros == 0, "Timer 0 emitted 0 spurious zero pulses after HALT");

    // Now issue a SINGLE TIMER_START with TIMER_MODE_PERIODIC (must not be swallowed!)
    ucode_timer_mode  = TIMER_MODE_PERIODIC;
    ucode_timer_start = 1'b1;
    cyc;
    ucode_timer_start = 1'b0;
    t_start = cycle_count;

    while (!timer0_zero && (cycle_count - t_start < 20)) cyc;
    t_done = cycle_count;
    check(t_done - t_start == 6, "Timer 0 restarted cleanly on single start after HALT (exact 6 cycles)");
    cyc;

    // Review 6 Follow-up 4: Timer 1 arm_full_bit after microcode HALT
    $display("[Review 6 - Follow-up 4] Timer 1 arm_full_bit after microcode HALT");
    csr_timer1_reload_lo = 8'd8;
    ucode_timer_sel      = 1'b1;
    ucode_timer_mode     = TIMER_MODE_HALT;
    ucode_timer_start    = 1'b1;
    cyc;
    ucode_timer_start    = 1'b0;
    cyc;

    // Assert timer1_arm_full_bit from hardware (RX start bit confirmed)
    timer1_arm_full_bit = 1'b1;
    cyc;
    timer1_arm_full_bit = 1'b0;
    t_start = cycle_count;

    while (!timer1_zero && (cycle_count - t_start < 25)) cyc;
    t_done = cycle_count;
    check(t_done - t_start == 8, "Timer 1 armed periodic immediately after microcode HALT (8 cycles)");
    cyc;

    // ========================================================================
    // Review 6 Item 2: Dynamic CSR reload change mid-stream
    // ========================================================================
    $display("[Review 6 - Item 2] Dynamic CSR reload change mid-stream");
    // Timer 0 is running at N=6. Update CSR to N=10 mid-stream without TIMER_START.
    csr_timer0_reload_lo = 8'd10;
    // Current period completes at 6:
    while (!timer0_zero) cyc;
    t_start = cycle_count;
    cyc;
    // Next period must adopt 10 cycles seamlessly:
    while (!timer0_zero) cyc;
    t_done = cycle_count;
    check(t_done - t_start == 10, "Timer 0 seamlessly adopted new CSR reload at boundary (10 cycles)");
    cyc;

    // ========================================================================
    // Review 6 Item 3: Timer 1 Fractional-N accumulation (zero drift)
    // ========================================================================
    $display("[Review 6 - Item 3] Timer 1 Fractional-N accumulation (N=16, F=171)");
    // 16 + 171/256 = 16.668 cycles/bit (ideal: 11 intervals = 183.35 cycles)
    csr_timer1_reload_lo = 8'd16;
    csr_timer1_reload_hi = 8'd0;
    csr_timer1_frac      = 8'd171;
    ucode_timer_sel      = 1'b1;
    ucode_timer_mode     = TIMER_MODE_PERIODIC;
    ucode_timer_start    = 1'b1;
    cyc;
    ucode_timer_start    = 1'b0;

    while (!timer1_zero) cyc;
    t_start = cycle_count;
    cyc;

    total_cycles = 0;
    for (i = 0; i < 11; i = i + 1) begin
      while (!timer1_zero) cyc;
      dt = cycle_count - t_start;
      total_cycles = total_cycles + dt;
      check(dt == 16 || dt == 17, "Timer 1 Fractional-N interval is 16 or 17 cycles");
      t_start = cycle_count;
      cyc;
    end
    // Ideal 11 * 16.668 = 183.35 -> integer stretch count = 7 stretches -> 11*16 + 7 = 183 cycles!
    check(total_cycles == 183, "Timer 1 11-interval sum is exactly 183 cycles (zero drift!)");

    // ========================================================================
    // Review 6 Item 4: Restart with pending carry (no double stretch)
    // ========================================================================
    $display("[Review 6 - Item 4] Deterministic restart with pending carry");
    // N=4, F=128 (alternates 4 and 5).
    csr_timer0_reload_lo = 8'd4;
    csr_timer0_frac      = 8'd128;
    ucode_timer_sel      = 1'b0;
    ucode_timer_mode     = TIMER_MODE_PERIODIC;
    ucode_timer_start    = 1'b1;
    cyc;
    ucode_timer_start    = 1'b0;

    // Run until one interval completes (phase_acc will be 128, next_acc >= 256)
    while (!timer0_zero) cyc;
    cyc;

    // At this point, phase_acc had carry pending. Re-issue TIMER_START:
    ucode_timer_start = 1'b1;
    cyc;
    ucode_timer_start = 1'b0;
    t_start = cycle_count;
    // Period 1 (from start to first zero): MUST be exact N=4 cycles (not stretched to 5!)
    while (!timer0_zero) cyc;
    t_first = cycle_count;
    check(t_first - t_start == 4, "Restarted frame initial period is exact N=4 cycles (no double stretch)");
    cyc;

    // Period 2 (from first zero to second zero): acc steps 0 -> 128, no carry yet, exact 4 cycles
    while (!timer0_zero) cyc;
    t_second = cycle_count;
    check(t_second - t_first == 4, "Second period is 4 cycles (acc steps 0 -> 128)");
    cyc;

    // Period 3 (from second zero to third zero): acc steps 128 -> 0 with carry, exact 5 cycles
    while (!timer0_zero) cyc;
    t_third = cycle_count;
    check(t_third - t_second == 5, "Third period stretches to 5 cycles on carry overflow");
    cyc;

    // ========================================================================
    // Review 6 Item 5: Timestamp trigger sources & edge polarity
    // ========================================================================
    // Review 6 Item 5 & Follow-up 1 & 2: Timestamp trigger sources & edge polarity
    // ========================================================================
    $display("[Review 6 - Item 5 & Follow-ups 1, 2] Timestamp trigger sources, edge polarities & non-tearing manual strobe");
    check(freerun_timestamp > 0, "freerun_timestamp is running as 32-bit wall clock");

    // Test Cfg: [3:2]=00 (Disabled): pin transitions must NOT capture
    csr_cond_pin_sel  = 3'd3;
    csr_timestamp_cfg = 8'b0000_0000; // [1:0]=00 (pin edge), [3:2]=00 (DISABLED)
    sync_uio_in       = 8'h00;
    repeat (3) cyc;
    sync_uio_in = 8'h08; // Rising edge on pin 3
    repeat (3) cyc;
    sync_uio_in = 8'h00; // Falling edge on pin 3
    repeat (3) cyc;
    ts_val = {csr_timestamp_b3, csr_timestamp_b2, csr_timestamp_b1, csr_timestamp_b0};
    check(ts_val == 32'd0, "Timestamp trigger disabled when [3:2]=00 (0 captures on pin transitions)");

    // Test Cfg: [3:2]=01 (Rising edge only)
    csr_timestamp_cfg = 8'b0000_0100; // [1:0]=00 (pin edge), [3:2]=01 (RISING)
    repeat (2) cyc;
    sync_uio_in = 8'h08; // Rising edge
    cyc;
    ts_val1 = {csr_timestamp_b3, csr_timestamp_b2, csr_timestamp_b1, csr_timestamp_b0};
    check(ts_val1 > 0, "Timestamp captured on rising edge with [3:2]=01");

    // Falling edge on pin 3 with [3:2]=01: must NOT capture
    sync_uio_in = 8'h00;
    repeat (3) cyc;
    ts_val2 = {csr_timestamp_b3, csr_timestamp_b2, csr_timestamp_b1, csr_timestamp_b0};
    check(ts_val2 == ts_val1, "Falling edge ignored when [3:2]=01 (no overwrite)");

    // Test Cfg: [3:2]=10 (Falling edge only)
    csr_timestamp_cfg = 8'b0000_1000; // [1:0]=00 (pin edge), [3:2]=10 (FALLING)
    repeat (2) cyc;
    sync_uio_in = 8'h08; // Rising edge
    repeat (3) cyc;
    ts_val3 = {csr_timestamp_b3, csr_timestamp_b2, csr_timestamp_b1, csr_timestamp_b0};
    check(ts_val3 == ts_val1, "Rising edge ignored when [3:2]=10");

    sync_uio_in = 8'h00; // Falling edge
    repeat (2) cyc;
    ts_val4 = {csr_timestamp_b3, csr_timestamp_b2, csr_timestamp_b1, csr_timestamp_b0};
    check(ts_val4 > ts_val1, "Timestamp captured on falling edge with [3:2]=10");

    // Test Cfg: Manual strobe held high for multiple cycles (Follow-up 2: edge-detection / non-tearing)
    csr_timestamp_cfg = 8'b0001_0010; // [1:0]=10 (ucode/software), bit 4 = 1
    cyc;
    ts_man1 = {csr_timestamp_b3, csr_timestamp_b2, csr_timestamp_b1, csr_timestamp_b0};
    check(ts_man1 > 0, "Timestamp captured on manual strobe rising edge");

    // Hold bit 4 = 1 for 6 consecutive cycles: shadow register must NOT re-latch
    repeat (6) cyc;
    ts_man6 = {csr_timestamp_b3, csr_timestamp_b2, csr_timestamp_b1, csr_timestamp_b0};
    check(ts_man6 == ts_man1, "Manual strobe does NOT re-latch while bit 4 remains high (no byte tearing)");

    // Clear bit 4, wait 5 cycles, then re-strobe bit 4 = 1: must capture new timestamp
    csr_timestamp_cfg = 8'b0000_0010;
    repeat (5) cyc;
    csr_timestamp_cfg = 8'b0001_0010;
    cyc;
    ts_man_new = {csr_timestamp_b3, csr_timestamp_b2, csr_timestamp_b1, csr_timestamp_b0};
    check(ts_man_new > ts_man1, "Manual strobe re-latches cleanly on subsequent rising edge");
    csr_timestamp_cfg = 8'b0000_0000;
    cyc;

    // ========================================================================
    // Review 6 Item 6: Glitch trigger condition index decoder
    // ========================================================================
    $display("[Review 6 - Item 6] Glitch trigger condition index decoder");
    csr_glitch_width = 8'd2;
    // Index 0: Off
    csr_glitch_trigger = 8'd0;
    glitch_arm_strobe  = 1'b1;
    cyc;
    glitch_arm_strobe  = 1'b0;
    check(glitch_pulse_out == 1'b0, "Glitch disabled when trigger index is 0");

    // Index 1: Manual arm strobe
    csr_glitch_trigger = 8'd1;
    glitch_arm_strobe  = 1'b1;
    cyc;
    glitch_arm_strobe  = 1'b0;
    check(glitch_pulse_out == 1'b1, "Glitch triggered on index 1 manual arm strobe");
    repeat (3) cyc;
    clear_glitch_trig = 1'b1; cyc; clear_glitch_trig = 1'b0;

    // Index 2: Trigger on timer0_zero
    csr_glitch_trigger   = 8'd2;
    csr_timer0_reload_lo = 8'd4;
    csr_timer0_frac      = 8'd0;
    ucode_timer_sel      = 1'b0;
    ucode_timer_mode     = TIMER_MODE_PERIODIC;
    ucode_timer_start    = 1'b1;
    cyc;
    ucode_timer_start    = 1'b0;

    while (!timer0_zero) cyc;
    // Glitch pulse is registered on clock edge when timer0_zero is high
    cyc;
    check(glitch_pulse_out == 1'b1, "Glitch triggered autonomously on timer0_zero (index 2)");
    repeat (3) cyc;
    clear_glitch_trig = 1'b1; cyc; clear_glitch_trig = 1'b0;

    // ========================================================================
    // Prescaler Phase Synchronization & Timer Decoupling (Follow-up 3)
    // ========================================================================
    $display("[Review 6 - Item 7 & Follow-up 3] Prescaler sync & timer decoupling (P=4)");
    csr_prescaler_div    = 8'd2; // /4
    csr_timer0_reload_lo = 8'd3; // 3 prescaled ticks = 12 clock cycles
    // Let prescaler free-run for 7 cycles to randomize phase
    repeat (7) cyc;

    // Issue TIMER_START: must reset prescaler phase and count exactly 12 cycles
    ucode_timer_sel   = 1'b0;
    ucode_timer_start = 1'b1;
    cyc;
    ucode_timer_start = 1'b0;
    t_start = cycle_count;

    while (!timer0_zero) cyc;
    t_done = cycle_count;
    check(t_done - t_start == 12, "Prescaler phase synchronized: 3 ticks @ /4 = exactly 12 cycles");

    // Test Timer Decoupling: Timer 0 running at 4 ticks (16 cycles); Timer 1 starts at cycle 5
    csr_timer0_reload_lo = 8'd4; // 4 ticks = 16 clock cycles
    csr_timer1_reload_lo = 8'd2; // 2 ticks = 8 clock cycles
    ucode_timer_sel      = 1'b0;
    ucode_timer_mode     = TIMER_MODE_PERIODIC;
    ucode_timer_start    = 1'b1;
    cyc;
    ucode_timer_start    = 1'b0;
    t_start = cycle_count;

    // Wait 5 clock cycles into Timer 0's countdown, then start Timer 1
    repeat (4) cyc;
    ucode_timer_sel   = 1'b1; // Timer 1
    ucode_timer_mode  = TIMER_MODE_PERIODIC;
    ucode_timer_start = 1'b1;
    cyc;
    ucode_timer_start = 1'b0;

    // Timer 0 must NOT be stretched by Timer 1's prescaler reset!
    while (!timer0_zero) cyc;
    t_done = cycle_count;
    check(t_done - t_start == 16, "Prescaler decoupling verified: Timer 0 period exact 16 cycles despite mid-flight Timer 1 start");

    // Test RX Half-bit Arm Prescaler Synchronization (Residual Fix):
    // At P=4, Timer 1 half-bit reload = floor(10/2) = 5 ticks = 20 clock cycles.
    csr_timer1_reload_lo = 8'd10;
    // Let prescaler free-run for 3 cycles to randomize phase:
    repeat (3) cyc;
    timer1_arm_half_bit = 1'b1;
    cyc;
    timer1_arm_half_bit = 1'b0;
    t_start = cycle_count;

    while (!timer1_zero) cyc;
    t_done = cycle_count;
    check(t_done - t_start == 20, "RX half-bit arm prescaler synchronized: 5 ticks @ /4 = exactly 20 cycles");

    // ========================================================================
    // Test 8: Timer 1 abort_halt must NOT pulse timer1_zero
    // ========================================================================
    $display("[Test 8] Timer 1 abort_halt clears active with timer1_zero == 0");
    csr_prescaler_div    = 8'd0;
    csr_timer1_reload_lo = 8'd10;
    timer1_arm_full_bit  = 1'b1; cyc; timer1_arm_full_bit = 1'b0;
    repeat (2) cyc;
    timer1_abort_halt    = 1'b1; cyc; timer1_abort_halt = 1'b0;
    check(timer1_zero == 1'b0, "abort_halt deasserts timer1_zero (no spurious zero strobe)");
    check(timer1_running == 1'b0, "abort_halt halts Timer 1");

    // ========================================================================
    // Test 9: Rising-edge Timer 1 resync (edge_sel = 2'b01)
    // ========================================================================
    $display("[Test 9] Rising-edge Timer 1 resync ignores steady-high and falling edges");
    csr_deser_in_pin     = 3'd0;
    csr_timer1_reload_lo = 8'd12;
    csr_timer_resync     = 8'b0000_0000;
    sync_uio_in[0]       = 1'b1; repeat (2) cyc;
    // Enable rising-edge resync (resync_en=1, edge_sel=2'b01 -> 8'b0000_0011)
    csr_timer_resync     = 8'b0000_0011;
    // Steady-high must NOT arm Timer 1
    repeat (4) cyc;
    check(timer1_running == 1'b0, "steady-high pin does not trigger rising-edge resync");
    // Falling edge (1 -> 0) must NOT arm Timer 1
    sync_uio_in[0] = 1'b0; repeat (3) cyc;
    check(timer1_running == 1'b0, "falling edge does not trigger rising-edge resync");
    // Rising edge (0 -> 1) MUST arm Timer 1 (half-bit = 6 cycles)
    sync_uio_in[0] = 1'b1; cyc;
    t_start = cycle_count;
    check(timer1_running == 1'b1, "rising edge arms Timer 1");
    while (!timer1_zero && (cycle_count - t_start < 12)) cyc;
    check(timer1_zero == 1'b1, "rising-edge armed Timer 1 fires terminal zero");
    csr_timer_resync = 8'd0;
    timer1_abort_halt = 1'b1; cyc; timer1_abort_halt = 1'b0;

    // ========================================================================
    // Test 10: Dedicated event latch in Timer-zero mode (ev_src=2'b10, ev_mode=2'b01)
    // ========================================================================
    $display("[Test 10] Event latch Timer-0 terminal zero trigger");
    csr_timer0_reload_lo = 8'd8;
    ucode_timer_sel      = 1'b0;
    ucode_timer_mode     = TIMER_MODE_ONESHOT;
    ucode_timer_start    = 1'b1; cyc; ucode_timer_start = 1'b0;
    // Configure event latch: ev_src=2'b10 (timer zero), ev_mode=2'b01 (timer0_zero)
    csr_event_latch_ctrl = 7'b10_01_000;
    clear_event_latch    = 1'b1; cyc; clear_event_latch = 1'b0;
    // While Timer 0 is still counting down (timer0_zero == 0), event_latch MUST stay 0!
    cyc;
    check(timer0_zero == 1'b0 && event_latch == 1'b0, "event_latch stays 0 while Timer 0 counts down");
    t_start = cycle_count;
    while (!timer0_zero && (cycle_count - t_start < 15)) cyc;
    check(timer0_zero == 1'b1, "Timer 0 reached zero");
    cyc;
    check(event_latch == 1'b1, "event_latch latches 1 after timer0_zero pulse");
    clear_event_latch = 1'b1; cyc; clear_event_latch = 1'b0;
    check(event_latch == 1'b0, "clear_event_latch clears event_latch");
    csr_event_latch_ctrl = 7'd0;

    // ========================================================================
    // Summary
    // ========================================================================
    if (errors == 0) begin
      $display("REGRESS PASS: tb_sbb05_modes");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_sbb05_modes with %0d errors", errors);
      $fatal(1, "tb_sbb05_modes failed");
    end
  end

endmodule
`default_nettype wire
