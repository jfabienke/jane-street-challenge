// ============================================================================
// File: rtl/sbb05_time/sbb05_time.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-05 (Timing, Pacing & Fractional-N Baud Engine-Let)
// Description: Top-level timing subsystem integrating dual 16-bit down-counters,
//              additive Fractional-N phase accumulator, 32-bit hardware
//              timestamp counter, cycle-exact glitch generator, and prescaler.
// ============================================================================

`default_nettype none

import proto_pkg::*;
module sbb05_time (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        core_paused,           // Freeze timers & glitcher

    // Microcode control inputs (from current 64-bit microcode word)
    input  wire        ucode_timer_start,     // [17] TIMER_START strobe
    input  wire        ucode_timer_sel,       // [16] 0=Timer0, 1=Timer1
    input  wire [1:0]  ucode_timer_mode,      // [15:14] 00=One-Shot, 01=Periodic, 11=Halt
    input  wire [1:0]  imm_dest,              // [55:54] IMM_DEST
    input  wire [7:0]  imm_val,               // [63:56] Immediate payload

    // Static CSR configuration registers (0x00..0x7F)
    input  wire [7:0]  csr_timer0_reload_lo,  // 0x08
    input  wire [7:0]  csr_timer0_reload_hi,  // 0x09
    input  wire [7:0]  csr_timer0_frac,       // 0x0A (F)
    input  wire [7:0]  csr_timer1_reload_lo,  // 0x0B
    input  wire [7:0]  csr_timer1_reload_hi,  // 0x0C
    input  wire [7:0]  csr_timer1_frac,       // 0x0D
    input  wire [7:0]  csr_timer_sample_pt,   // 0x0E (CAN sample point)
    input  wire [7:0]  csr_prescaler_div,     // 0x0F (/1, /2, /4, /8, /16, /32, /64, /128)
    input  wire [7:0]  csr_glitch_width,      // 0x40 (in clock cycles)
    input  wire [7:0]  csr_glitch_trigger,    // 0x41
    input  wire [7:0]  csr_timestamp_cfg,     // 0x46 [1:0]
    input  wire [2:0]  csr_cond_pin_sel,      // 0x07

    // External and inter-engine signals
    input  wire [7:0]  sync_uio_in,           // Synchronized physical I/O pins
    input  wire        timer1_arm_half_bit,   // SBB-01: RX falling start edge
    input  wire        timer1_arm_full_bit,   // SBB-01: RX start bit confirmed
    input  wire        timer1_abort_halt,     // SBB-01: RX abort / frame done
    input  wire        hft_match,             // SBB-01: Symbol match trigger
    input  wire        glitch_arm_strobe,     // External / CSR arm strobe
    input  wire        clear_glitch_trig,     // Status flag acknowledge

    // Timing outputs
    output wire        timer0_zero,           // Timer 0 terminal count strobe
    output wire        timer1_zero,           // Timer 1 terminal count strobe
    output wire        timer0_sample_strobe,  // CAN arbitration sample point
    output wire        glitch_pulse_out,      // Active glitch pulse (to Crossbar CH3)
    output wire        glitch_trig,           // Condition code flag (COND_GLITCH_TRIG)
    output wire [7:0]  csr_timestamp_b0,      // 0x42
    output wire [7:0]  csr_timestamp_b1,      // 0x43
    output wire [7:0]  csr_timestamp_b2,      // 0x44
    output wire [7:0]  csr_timestamp_b3,      // 0x45
    output wire [15:0] timer0_cnt,            // Current Timer 0 count
    output wire [15:0] timer1_cnt             // Current Timer 1 count
);

  // --------------------------------------------------------------------------
  // Reference Clock Prescaler Divider
  // --------------------------------------------------------------------------
  reg [6:0] prescaler_cnt;
  reg       prescaler_tick;

  always @(posedge clk) begin
    if (!rst_n) begin
      prescaler_cnt  <= 7'd0;
      prescaler_tick <= 1'b1;
    end else if (!core_paused) begin
      prescaler_cnt <= prescaler_cnt + 7'd1;
      case (csr_prescaler_div[2:0])
        3'b000:  prescaler_tick <= 1'b1;                          // /1
        3'b001:  prescaler_tick <= (prescaler_cnt[0] == 1'b0);    // /2
        3'b010:  prescaler_tick <= (prescaler_cnt[1:0] == 2'b00); // /4
        3'b011:  prescaler_tick <= (prescaler_cnt[2:0] == 3'b000);// /8
        3'b100:  prescaler_tick <= (prescaler_cnt[3:0] == 4'b0000);// /16
        3'b101:  prescaler_tick <= (prescaler_cnt[4:0] == 5'b00000);// /32
        3'b110:  prescaler_tick <= (prescaler_cnt[5:0] == 6'b000000);// /64
        default: prescaler_tick <= (prescaler_cnt[6:0] == 7'b0000000);// /128
      endcase
    end
  end

  // --------------------------------------------------------------------------
  // Timer 0: TX Bit-Rate Pacing Down-Counter & Additive Fractional-N Accumulator
  // --------------------------------------------------------------------------
  wire is_imm_timer0 = (imm_dest == IMM_DEST_TIMER0_RELOAD);
  wire [15:0] timer0_reload = {csr_timer0_reload_hi, is_imm_timer0 ? imm_val : csr_timer0_reload_lo};

  reg [1:0] timer0_mode_reg;
  wire timer0_start = (ucode_timer_start && (ucode_timer_sel == 1'b0)) || is_imm_timer0;

  always @(posedge clk) begin
    if (!rst_n) begin
      timer0_mode_reg <= TIMER_MODE_PERIODIC;
    end else if (ucode_timer_start && (ucode_timer_sel == 1'b0)) begin
      timer0_mode_reg <= ucode_timer_mode;
    end
  end

  wire timer0_carry_stretch;
  wire [7:0] timer0_phase_acc;

  sbb05_frac_baud u_frac_baud (
      .clk           (clk),
      .rst_n         (rst_n),
      .core_paused   (core_paused),
      .timer_zero    (timer0_zero),
      .frac_step     (csr_timer0_frac),
      .carry_stretch (timer0_carry_stretch),
      .phase_acc     (timer0_phase_acc)
  );

  wire timer0_active;
  sbb05_down_counter u_timer0 (
      .clk            (clk),
      .rst_n          (rst_n),
      .core_paused    (core_paused),
      .start_strobe   (timer0_start),
      .timer_mode     (timer0_mode_reg),
      .prescaler_tick (prescaler_tick),
      .carry_stretch  (timer0_carry_stretch),
      .reload_val     (timer0_reload),
      .half_bit_arm   (1'b0),
      .half_bit_val   (16'd0),
      .abort_halt     (1'b0),
      .counter_val    (timer0_cnt),
      .timer_zero     (timer0_zero),
      .active         (timer0_active)
  );

  // CAN Arbitration Sample-Point Strobe
  assign timer0_sample_strobe = (timer0_cnt == {8'h00, csr_timer_sample_pt}) && timer0_active && prescaler_tick;

  // --------------------------------------------------------------------------
  // Timer 1: Dual-Mode RX Bit Clock / Watchdog Counter
  // --------------------------------------------------------------------------
  wire [15:0] timer1_reload = {csr_timer1_reload_hi, csr_timer1_reload_lo};
  wire [15:0] timer1_half_bit = {1'b0, timer1_reload[15:1]}; // Floor(N/2)

  wire timer1_active;
  reg [1:0] timer1_mode_reg;
  wire timer1_start = (ucode_timer_start && (ucode_timer_sel == 1'b1)) ||
                      (timer1_arm_full_bit && !timer1_active);

  always @(posedge clk) begin
    if (!rst_n) begin
      timer1_mode_reg <= TIMER_MODE_PERIODIC;
    end else if (timer1_arm_half_bit || timer1_arm_full_bit) begin
      timer1_mode_reg <= TIMER_MODE_PERIODIC;
    end else if (ucode_timer_start && (ucode_timer_sel == 1'b1)) begin
      timer1_mode_reg <= ucode_timer_mode;
    end
  end

  sbb05_down_counter u_timer1 (
      .clk            (clk),
      .rst_n          (rst_n),
      .core_paused    (core_paused),
      .start_strobe   (timer1_start),
      .timer_mode     (timer1_mode_reg),
      .prescaler_tick (prescaler_tick),
      .carry_stretch  (1'b0),
      .reload_val     (timer1_reload),
      .half_bit_arm   (timer1_arm_half_bit),
      .half_bit_val   (timer1_half_bit),
      .abort_halt     (timer1_abort_halt),
      .counter_val    (timer1_cnt),
      .timer_zero     (timer1_zero),
      .active         (timer1_active)
  );

  // --------------------------------------------------------------------------
  // 20 ns Cycle-Exact Hardware Glitch Pulse Generator
  // --------------------------------------------------------------------------
  sbb05_glitch_gen u_glitch_gen (
      .clk              (clk),
      .rst_n            (rst_n),
      .core_paused      (core_paused),
      .trigger_strobe   (glitch_arm_strobe),
      .glitch_width     (csr_glitch_width),
      .clear_trig_flag  (clear_glitch_trig),
      .glitch_pulse_out (glitch_pulse_out),
      .glitch_trig      (glitch_trig)
  );

  // --------------------------------------------------------------------------
  // 32-Bit Freerunning Hardware Timestamp Counter
  // --------------------------------------------------------------------------
  // Edge detector on selected physical pin for timestamping
  wire selected_pin = sync_uio_in[csr_cond_pin_sel];
  reg  selected_pin_d;
  always @(posedge clk) begin
    if (!rst_n) selected_pin_d <= 1'b0;
    else        selected_pin_d <= selected_pin;
  end
  wire pin_edge_trig = selected_pin ^ selected_pin_d;

  wire [31:0] freerun_timestamp;

  sbb05_timestamp u_timestamp (
      .clk              (clk),
      .rst_n            (rst_n),
      .pin_edge_trig    (pin_edge_trig),
      .hft_match_trig   (hft_match),
      .ucode_trig       (ucode_timer_start && (ucode_timer_sel == 1'b0)),
      .sfd_match_trig   (timer1_arm_half_bit),
      .timestamp_cfg    (csr_timestamp_cfg[1:0]),
      .csr_timestamp_b0 (csr_timestamp_b0),
      .csr_timestamp_b1 (csr_timestamp_b1),
      .csr_timestamp_b2 (csr_timestamp_b2),
      .csr_timestamp_b3 (csr_timestamp_b3),
      .freerun_cnt      (freerun_timestamp)
  );

endmodule
`default_nettype wire
