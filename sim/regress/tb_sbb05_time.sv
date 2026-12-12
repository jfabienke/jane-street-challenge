// ============================================================================
// File: sim/regress/tb_sbb05_time.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-05 (Timing, Pacing & Fractional-N Baud Engine-Let)
// Description: Self-checking regression testbench for SBB-05 timing engine.
// ============================================================================

`timescale 1ns/1ps

import proto_pkg::*;
module tb_sbb05_time;

  reg        clk;
  reg        rst_n;
  reg        core_paused;

  // Microcode inputs
  reg        ucode_timer_start;
  reg        ucode_timer_sel;
  reg [1:0]  ucode_timer_mode;
  reg [1:0]  imm_dest;
  reg [7:0]  imm_val;

  // CSRs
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

  // I/O & inter-engine signals
  reg [7:0]  sync_uio_in;
  reg        timer1_arm_half_bit;
  reg        timer1_arm_full_bit;
  reg        timer1_abort_halt;
  reg        hft_match;
  reg        glitch_arm_strobe;
  reg        clear_glitch_trig;
  reg        clear_event_latch;

  // Outputs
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

  always #10 clk = ~clk; // 50 MHz clock (20 ns period)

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

  integer t_first, t_second, t_third;
  integer last_t, delta, sum_delta;
  integer arm_t, half_t, full_t;
  integer frozen_val, captured_ts;
  bit saw_sample_strobe;

  // A stopped counter must fail in simulation time, even on a slow CI host.
  initial begin
    repeat (1000) @(posedge clk);
    $fatal(1, "FAIL tb_sbb05_time: missing timer event after 1000 clocks");
  end

  initial begin
    clk                  = 0;
    rst_n                = 0;
    core_paused          = 0;
    ucode_timer_start    = 0;
    ucode_timer_sel      = 0;
    ucode_timer_mode     = TIMER_MODE_PERIODIC;
    imm_dest             = 2'b00;
    imm_val              = 8'd0;
    csr_timer0_reload_lo = 8'd8; // Default N=8
    csr_timer0_reload_hi = 8'd0;
    csr_timer0_frac      = 8'd0; // F=0
    csr_timer1_reload_lo = 8'd10; // Default N=10
    csr_timer1_reload_hi = 8'd0;
    csr_timer1_frac      = 8'd0;
    csr_timer_sample_pt  = 8'd2;
    csr_prescaler_div    = 8'd0; // /1
    csr_glitch_width     = 8'd1; // 1 cycle
    csr_glitch_trigger   = 8'd0;
    csr_timestamp_cfg    = 8'd0; // Pin edge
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
    // Test 1: Timer 0 Periodic Integer Baud Countdown (N=8 cycles)
    // ========================================================================
    $display("[Test 1] Timer 0 Periodic Integer Baud Countdown (N=8 cycles)");
    csr_timer0_reload_lo = 8'd8;
    csr_timer0_frac      = 8'd0;
    ucode_timer_sel      = 1'b0;
    ucode_timer_mode     = TIMER_MODE_PERIODIC;
    ucode_timer_start    = 1'b1;
    cyc;
    ucode_timer_start    = 1'b0;

    // Measure period between successive timer0_zero pulses
    while (!timer0_zero) cyc;
    t_first = cycle_count;
    cyc;
    while (!timer0_zero) cyc;
    t_second = cycle_count;
    check(t_second - t_first == 8, "Timer 0 first period exact 8 cycles");
    cyc;
    while (!timer0_zero) cyc;
    t_third = cycle_count;
    check(t_third - t_second == 8, "Timer 0 second period exact 8 cycles");

    // ========================================================================
    // Test 2: Timer 0 Additive Fractional-N Cycle Stretching (N=4, F=128 -> T=4.5)
    // ========================================================================
    $display("[Test 2] Additive Fractional-N Cycle Stretching (N=4, F=128)");
    csr_timer0_reload_lo = 8'd4;
    csr_timer0_frac      = 8'd128; // 128/256 = 0.5 -> alternates periods of 4 and 5
    ucode_timer_start    = 1'b1;
    cyc;
    ucode_timer_start    = 1'b0;

    while (!timer0_zero) cyc;
    last_t = cycle_count;
    sum_delta = 0;
    for (int i = 0; i < 4; i = i + 1) begin
      cyc;
      while (!timer0_zero) cyc;
      delta = cycle_count - last_t;
      last_t = cycle_count;
      sum_delta = sum_delta + delta;
      check(delta == 4 || delta == 5, "Fractional-N interval is either 4 or 5 cycles");
    end
    check(sum_delta == 18, "Sum of 4 intervals is exactly 18 cycles (average 4.5)");

    // ========================================================================
    // Test 3: CAN Sample Point Strobe Comparator
    // ========================================================================
    $display("[Test 3] CAN Arbitration Sample-Point Strobe");
    csr_timer0_reload_lo = 8'd10;
    csr_timer0_frac      = 8'd0;
    csr_timer_sample_pt  = 8'd3; // Sample at count = 3
    ucode_timer_start    = 1'b1;
    cyc;
    ucode_timer_start    = 1'b0;

    saw_sample_strobe = 0;
    while (!timer0_zero) begin
      cyc;
      if (timer0_sample_strobe) begin
        check(timer0_cnt == 16'd3, "Sample strobe asserted exactly when timer0_cnt == sample_pt");
        saw_sample_strobe = 1;
      end
    end
    check(saw_sample_strobe, "CAN sample strobe fired before terminal count");

    // ========================================================================
    // Test 4: Timer 1 Asynchronous RX Pacing (Half-bit delay + Full-bit reload)
    // ========================================================================
    $display("[Test 4] Timer 1 RX Half-Bit Arming & Full-Bit Pacing");
    csr_timer1_reload_lo = 8'd10; // Full period N=10, half-bit = 5
    csr_timer1_reload_hi = 8'd0;

    // Simulate SBB-01 falling edge arming
    timer1_arm_half_bit = 1'b1;
    cyc;
    timer1_arm_half_bit = 1'b0;

    arm_t = cycle_count;
    while (!timer1_zero) cyc;
    half_t = cycle_count;
    check(half_t - arm_t == 5, "Timer 1 half-bit delay is exactly floor(N/2) = 5 cycles");

    // Mid-bit check passes: arm full bit
    arm_t = cycle_count;
    timer1_arm_full_bit = 1'b1;
    cyc;
    timer1_arm_full_bit = 1'b0;

    while (!timer1_zero) cyc;
    full_t = cycle_count;
    check(full_t - arm_t == 10, "Timer 1 full-bit period is exactly 10 cycles");

    // Abort halt: timer stops
    timer1_abort_halt = 1'b1;
    cyc;
    timer1_abort_halt = 1'b0;
    repeat (15) cyc;
    check(!timer1_zero, "Timer 1 remains halted after abort");

    // ========================================================================
    // Test 5: 20 ns Cycle-Exact Glitch Pulse Generator (1 cycle & 3 cycles)
    // ========================================================================
    $display("[Test 5] Cycle-Exact Glitch Pulse Generation");
    csr_glitch_width   = 8'd1; // 1 clock cycle (20 ns)
    csr_glitch_trigger = 8'd1; // 1 = Manual arm strobe
    glitch_arm_strobe  = 1'b1;
    cyc;
    glitch_arm_strobe = 1'b0;

    check(glitch_pulse_out == 1'b1, "Glitch pulse active immediately on arm");
    check(glitch_trig == 1'b1, "Glitch trigger status flag latched");
    cyc;
    check(glitch_pulse_out == 1'b0, "Glitch pulse deactivated after exactly 1 cycle (20 ns)");

    // Test 3-cycle pulse
    csr_glitch_width  = 8'd3;
    glitch_arm_strobe = 1'b1;
    cyc;
    glitch_arm_strobe = 1'b0;
    check(glitch_pulse_out == 1'b1, "3-cycle glitch pulse start");
    cyc;
    check(glitch_pulse_out == 1'b1, "3-cycle glitch pulse cycle 2");
    cyc;
    check(glitch_pulse_out == 1'b1, "3-cycle glitch pulse cycle 3");
    cyc;
    check(glitch_pulse_out == 1'b0, "3-cycle glitch pulse ended after 3 cycles");

    // Clear glitch flag
    clear_glitch_trig = 1'b1;
    cyc;
    clear_glitch_trig = 1'b0;
    check(glitch_trig == 1'b0, "Glitch trigger flag cleared");

    // ========================================================================
    // Test 6: 32-Bit Hardware Timestamp Capture
    // ========================================================================
    $display("[Test 6] 32-Bit Hardware Timestamp Capture");
    csr_timestamp_cfg = 8'b0000_0100; // [1:0]=00 (pin edge), [3:2]=01 (rising edge)
    csr_cond_pin_sel  = 3'd1;
    sync_uio_in       = 8'h00;
    repeat (5) cyc;

    // Toggle pin 1
    sync_uio_in = 8'h02;
    repeat (2) cyc;
    captured_ts = {csr_timestamp_b3, csr_timestamp_b2, csr_timestamp_b1, csr_timestamp_b0};
    check(captured_ts > 0, "Hardware timestamp captured non-zero freerunning count");

    // ========================================================================
    // Test 7: Core Pause Freezes Counters
    // ========================================================================
    $display("[Test 7] Core Pause Freezes Counters");
    csr_timer0_reload_lo = 8'd10;
    ucode_timer_start    = 1'b1;
    cyc;
    ucode_timer_start    = 1'b0;
    repeat (2) cyc;

    core_paused = 1'b1;
    cyc;
    frozen_val = timer0_cnt;
    repeat (5) cyc;
    check(timer0_cnt == frozen_val, "Timer 0 count held frozen while core_paused is high");
    core_paused = 1'b0;
    cyc;
    check(timer0_cnt == frozen_val - 1, "Timer 0 resumes countdown smoothly on pause release");

    // ========================================================================
    // Test 8: Generic Edge Resync on Timer 1 & Dedicated Event Latch (0x4B)
    // ========================================================================
    $display("[Test 8] Generic Edge Resync on Timer 1 & Dedicated Event Latch (CSR_EVENT_LATCH_CTRL)");
    // Configure event latch on pin 1 any-edge (pin_sel=1, mode=11, src_sel=01 -> 7'h39)
    // while csr_cond_pin_sel is set to 10 (event_latch) and glitch trigger is configured for Timer 1!
    csr_cond_pin_sel     = 4'd10;
    csr_glitch_trigger   = 8'h11; // glitch trigger watching timer1_zero
    csr_event_latch_ctrl = 7'b01_11_001; // src_sel=01 (pin), mode=11 (any edge), pin_sel=1 (uio[1])
    sync_uio_in          = 8'h02; // pin 1 high
    repeat (2) cyc;
    check(event_latch === 1'b0, "Dedicated event latch starts cleared before pin edge");
    // Falling edge on pin 1
    sync_uio_in          = 8'h00;
    cyc;
    check(event_latch === 1'b1, "Dedicated event latch sets on uio[1] edge while csr_cond_pin_sel=10");
    check(glitch_trig === 1'b0, "Glitch trigger remains independent of dedicated event latch");
    clear_event_latch    = 1'b1;
    cyc;
    clear_event_latch    = 1'b0;
    cyc;
    check(event_latch === 1'b0, "Dedicated event latch clears and re-arms on clear_event_latch pulse");

    // Test generic edge resync on Timer 1
    csr_timer1_reload_lo = 8'd20; // period = 20, half-bit = 10
    csr_timer1_reload_hi = 8'd0;
    csr_timer_resync     = 8'h01; // [0]=1 enable, [2:1]=00 fall, [3]=0 half-bit
    csr_deser_in_pin     = 3'd2;
    sync_uio_in          = 8'h04; // pin 2 high
    repeat (2) cyc;
    // Apply falling edge on pin 2
    sync_uio_in          = 8'h00;
    cyc;
    check(dut.timer1_active === 1'b1, "Timer 1 armed periodic on generic edge resync");
    csr_timer_resync     = 8'h00;

    if (errors == 0) begin
      $display("REGRESS PASS: tb_sbb05_time");
      $finish;
    end else begin
      $display("REGRESS FAIL: tb_sbb05_time with %0d errors", errors);
      $fatal(1);
    end
  end

endmodule
