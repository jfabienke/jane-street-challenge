// ============================================================================
// File: rtl/sbb05_time/sbb05_time.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-05 (Timing, Pacing & Fractional-N Baud Engine-Let)
// Description: Top-level timing subsystem integrating dual 16-bit down-counters,
//              dual additive Fractional-N phase accumulators, 32-bit hardware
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

    // Static CSR configuration registers (0x00..0x7F)
    input  wire [7:0]  csr_timer0_reload_lo,  // 0x08
    input  wire [7:0]  csr_timer0_reload_hi,  // 0x09
    input  wire [7:0]  csr_timer0_frac,       // 0x0A (F)
    input  wire [7:0]  csr_timer1_reload_lo,  // 0x0B
    input  wire [7:0]  csr_timer1_reload_hi,  // 0x0C
    input  wire [7:0]  csr_timer1_frac,       // 0x0D (F)
    input  wire [7:0]  csr_timer_sample_pt,   // 0x0E (CAN sample point)
    input  wire [7:0]  csr_prescaler_div,     // 0x0F (/1, /2, /4, /8, /16, /32, /64, /128)
    input  wire [7:0]  csr_glitch_width,      // 0x40 (in clock cycles)
    input  wire [7:0]  csr_glitch_trigger,    // 0x41
    input  wire [7:0]  csr_timestamp_cfg,     // 0x46 [1:0]=src, [3:2]=edge, [4]=strobe
    input  wire [7:0]  csr_timer_resync,      // 0x47 [0]=en, [2:1]=edge, [3]=sample_pt, [4]=ignore_tx
    input  wire [6:0]  csr_event_latch_ctrl,  // 0x4B [2:0]=pin_sel, [4:3]=mode, [6:5]=src_sel
    input  wire [3:0]  csr_cond_pin_sel,      // 0x07
    input  wire [2:0]  csr_deser_in_pin,      // 0x15

    // External and inter-engine signals
    input  wire [7:0]  sync_uio_in,           // Synchronized physical I/O pins
    input  wire        tx_frame_busy,         // SBB-01: Serializer active (for ignore_own_tx)
    input  wire        timer1_arm_half_bit,   // SBB-01: RX falling start edge
    input  wire        timer1_arm_full_bit,   // SBB-01: RX start bit confirmed
    input  wire        timer1_abort_halt,     // SBB-01: RX abort / frame done
    input  wire        sfd_event,             // Timestamp source 11: RX start edge / CAN SOF, or SBB-02 sync-word match
    input  wire        hft_match,             // SBB-01: Symbol match trigger
    input  wire        glitch_arm_strobe,     // External / CSR arm strobe
    input  wire        clear_glitch_trig,     // Status flag acknowledge
    input  wire        clear_event_latch,     // Event latch W1C clear strobe (0x4B[7])

    // Timing outputs
    output wire        timer0_zero,           // Timer 0 terminal count strobe
    output wire        timer1_zero,           // Timer 1 terminal count strobe
    output wire        timer0_sample_strobe,  // CAN arbitration sample point
    output wire        glitch_pulse_out,      // Active glitch pulse (to Crossbar CH3)
    output wire        glitch_trig,           // Condition code flag (COND_GLITCH_TRIG)
    output wire        event_latch,           // Generic event latch output (CSR_COND_PIN_SEL = 10)
    output wire        timer0_running,        // Timer 0 active status (CSR_COND_PIN_SEL = 13)
    output wire        timer1_running,        // Timer 1 active status (CSR_COND_PIN_SEL = 14)
    output wire [7:0]  csr_timestamp_b0,      // 0x42
    output wire [7:0]  csr_timestamp_b1,      // 0x43
    output wire [7:0]  csr_timestamp_b2,      // 0x44
    output wire [7:0]  csr_timestamp_b3,      // 0x45
    output wire [31:0] freerun_timestamp,     // 32-bit continuous wall clock
    output wire [15:0] timer0_cnt,            // Current Timer 0 count
    output wire [15:0] timer1_cnt             // Current Timer 1 count
);

  // --------------------------------------------------------------------------
  // Timer Start Signals (defined before prescaler to allow phase sync)
  // --------------------------------------------------------------------------
  wire timer0_start = (ucode_timer_start && (ucode_timer_sel == 1'b0));

  wire timer1_active;
  wire timer1_ucode_start = (ucode_timer_start && (ucode_timer_sel == 1'b1));
  wire timer1_start = timer1_ucode_start || (timer1_arm_full_bit && !timer1_active);

  // --------------------------------------------------------------------------
  // Timer 1: Reload, Half-Bit & Generic Edge-Resync (ISA 2.5, REQ-FR-TIME-04)
  // --------------------------------------------------------------------------
  wire [15:0] timer1_reload = {csr_timer1_reload_hi, csr_timer1_reload_lo};
  wire [15:0] timer1_half_bit = {1'b0, timer1_reload[15:1]}; // Floor(N/2)

  wire rx_resync_pin = sync_uio_in[csr_deser_in_pin];
  reg  rx_resync_pin_d;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) rx_resync_pin_d <= 1'b1;
    else        rx_resync_pin_d <= rx_resync_pin;
  end

  wire rx_fall_edge = (rx_resync_pin_d == 1'b1) && (rx_resync_pin == 1'b0);
  wire rx_rise_edge = (rx_resync_pin_d == 1'b0) && (rx_resync_pin == 1'b1);
  wire rx_both_edge = rx_resync_pin ^ rx_resync_pin_d;

  wire resync_en     = csr_timer_resync[0];
  wire [1:0] edge_sel= csr_timer_resync[2:1];
  wire arm_sample_pt = csr_timer_resync[3];
  wire ignore_own_tx = csr_timer_resync[4];

  wire sel_edge = (edge_sel == 2'b00) ? rx_fall_edge :
                  (edge_sel == 2'b01) ? rx_rise_edge : rx_both_edge;

  wire resync_arm_strobe = resync_en && sel_edge && (!ignore_own_tx || !tx_frame_busy);
  wire [15:0] sample_pt_arm = (timer1_reload - 16'd1 - {8'h00, csr_timer_sample_pt});
  wire [15:0] resync_arm_val = arm_sample_pt ? sample_pt_arm : timer1_half_bit;

  wire eff_t1_arm = timer1_arm_half_bit || resync_arm_strobe;
  wire [15:0] eff_t1_arm_val = (resync_en && arm_sample_pt) ? sample_pt_arm : timer1_half_bit;

  // --------------------------------------------------------------------------
  // Reference Clock Prescaler Dividers (Decoupled per Timer)
  // --------------------------------------------------------------------------
  reg [6:0] prescaler0_cnt;
  reg [6:0] prescaler1_cnt;

  always @(posedge clk) begin
    if (!rst_n) begin
      prescaler0_cnt <= 7'd0;
    end else if (!core_paused) begin
      if (timer0_start) begin
        prescaler0_cnt <= 7'd0;
      end else begin
        prescaler0_cnt <= prescaler0_cnt + 7'd1;
      end
    end
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      prescaler1_cnt <= 7'd0;
    end else if (!core_paused) begin
      if (timer1_start || eff_t1_arm) begin
        prescaler1_cnt <= 7'd0;
      end else begin
        prescaler1_cnt <= prescaler1_cnt + 7'd1;
      end
    end
  end

  // Combinational prescaler ticks: pulse on cycle P, 2P, 3P... after respective start
  wire prescaler0_tick = (csr_prescaler_div[2:0] == 3'b000) ? 1'b1 :
                         (csr_prescaler_div[2:0] == 3'b001) ? (prescaler0_cnt[0]   == 1'b1) :
                         (csr_prescaler_div[2:0] == 3'b010) ? (prescaler0_cnt[1:0] == 2'b11) :
                         (csr_prescaler_div[2:0] == 3'b011) ? (prescaler0_cnt[2:0] == 3'b111) :
                         (csr_prescaler_div[2:0] == 3'b100) ? (prescaler0_cnt[3:0] == 4'b1111) :
                         (csr_prescaler_div[2:0] == 3'b101) ? (prescaler0_cnt[4:0] == 5'b11111) :
                         (csr_prescaler_div[2:0] == 3'b110) ? (prescaler0_cnt[5:0] == 6'b111111) :
                                                              (prescaler0_cnt[6:0] == 7'b1111111);

  wire prescaler1_tick = (csr_prescaler_div[2:0] == 3'b000) ? 1'b1 :
                         (csr_prescaler_div[2:0] == 3'b001) ? (prescaler1_cnt[0]   == 1'b1) :
                         (csr_prescaler_div[2:0] == 3'b010) ? (prescaler1_cnt[1:0] == 2'b11) :
                         (csr_prescaler_div[2:0] == 3'b011) ? (prescaler1_cnt[2:0] == 3'b111) :
                         (csr_prescaler_div[2:0] == 3'b100) ? (prescaler1_cnt[3:0] == 4'b1111) :
                         (csr_prescaler_div[2:0] == 3'b101) ? (prescaler1_cnt[4:0] == 5'b11111) :
                         (csr_prescaler_div[2:0] == 3'b110) ? (prescaler1_cnt[5:0] == 6'b111111) :
                                                              (prescaler1_cnt[6:0] == 7'b1111111);

  // --------------------------------------------------------------------------
  // Timer 0: TX Bit-Rate Pacing Down-Counter & Additive Fractional-N Accumulator
  // --------------------------------------------------------------------------
  wire [15:0] timer0_reload = {csr_timer0_reload_hi, csr_timer0_reload_lo};

  reg [1:0] timer0_mode_reg;
  wire [1:0] timer0_eff_mode = timer0_start ? ucode_timer_mode : timer0_mode_reg;

  always @(posedge clk) begin
    if (!rst_n) begin
      timer0_mode_reg <= TIMER_MODE_PERIODIC;
    end else if (timer0_start) begin
      timer0_mode_reg <= ucode_timer_mode;
    end
  end

  wire timer0_carry_stretch;
  wire [7:0] timer0_phase_acc;

  sbb05_frac_baud u_frac_baud0 (
      .clk           (clk),
      .rst_n         (rst_n),
      .core_paused   (core_paused),
      .clear_acc     (timer0_start),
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
      .timer_mode     (timer0_eff_mode),
      .prescaler_tick (prescaler0_tick),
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
  assign timer0_sample_strobe = (timer0_cnt == {8'h00, csr_timer_sample_pt}) && timer0_active && prescaler0_tick;

  // --------------------------------------------------------------------------
  // Timer 1: Dual-Mode RX Bit Clock / Watchdog Counter with Fractional-N
  // --------------------------------------------------------------------------
  reg [1:0] timer1_mode_reg;
  wire [1:0] timer1_eff_mode = (eff_t1_arm || timer1_arm_full_bit) ? TIMER_MODE_PERIODIC :
                               timer1_ucode_start ? ucode_timer_mode : timer1_mode_reg;

  always @(posedge clk) begin
    if (!rst_n) begin
      timer1_mode_reg <= TIMER_MODE_PERIODIC;
    end else if (eff_t1_arm || timer1_arm_full_bit) begin
      timer1_mode_reg <= TIMER_MODE_PERIODIC;
    end else if (timer1_ucode_start) begin
      timer1_mode_reg <= ucode_timer_mode;
    end
  end

  wire timer1_carry_stretch;
  wire [7:0] timer1_phase_acc;

  sbb05_frac_baud u_frac_baud1 (
      .clk           (clk),
      .rst_n         (rst_n),
      .core_paused   (core_paused),
      .clear_acc     (timer1_start || eff_t1_arm),
      .timer_zero    (timer1_zero),
      .frac_step     (csr_timer1_frac),
      .carry_stretch (timer1_carry_stretch),
      .phase_acc     (timer1_phase_acc)
  );

  sbb05_down_counter u_timer1 (
      .clk            (clk),
      .rst_n          (rst_n),
      .core_paused    (core_paused),
      .start_strobe   (timer1_start),
      .timer_mode     (timer1_eff_mode),
      .prescaler_tick (prescaler1_tick),
      .carry_stretch  (timer1_carry_stretch),
      .reload_val     (timer1_reload),
      .half_bit_arm   (eff_t1_arm),
      .half_bit_val   (eff_t1_arm_val),
      .abort_halt     (timer1_abort_halt),
      .counter_val    (timer1_cnt),
      .timer_zero     (timer1_zero),
      .active         (timer1_active)
  );

  // --------------------------------------------------------------------------
  // Pin Edge Detector (for Timestamping & Glitch Trigger)
  // --------------------------------------------------------------------------
  wire selected_pin = sync_uio_in[csr_cond_pin_sel[2:0]];
  reg  selected_pin_d;
  always @(posedge clk) begin
    if (!rst_n) selected_pin_d <= 1'b0;
    else        selected_pin_d <= selected_pin;
  end

  wire pin_rising  = (selected_pin_d == 1'b0) && (selected_pin == 1'b1);
  wire pin_falling = (selected_pin_d == 1'b1) && (selected_pin == 1'b0);
  wire pin_toggle  = selected_pin ^ selected_pin_d;

  wire pin_edge_trig = (csr_timestamp_cfg[3:2] == 2'b01) ? pin_rising  :
                       (csr_timestamp_cfg[3:2] == 2'b10) ? pin_falling :
                       (csr_timestamp_cfg[3:2] == 2'b11) ? pin_toggle  : 1'b0;

  // --------------------------------------------------------------------------
  // 20 ns Cycle-Exact Hardware Glitch Pulse Generator & Condition Decoder
  // --------------------------------------------------------------------------
  wire [2:0] glitch_cond_sel = csr_glitch_trigger[2:0];
  reg eff_glitch_trigger;
  always_comb begin
    case (glitch_cond_sel)
      3'd1:    eff_glitch_trigger = glitch_arm_strobe;
      3'd2:    eff_glitch_trigger = timer0_zero;
      3'd3:    eff_glitch_trigger = timer1_zero;
      3'd4:    eff_glitch_trigger = pin_edge_trig;
      3'd5:    eff_glitch_trigger = timer0_sample_strobe;
      3'd6:    eff_glitch_trigger = hft_match;
      default: eff_glitch_trigger = 1'b0;
    endcase
  end

  sbb05_glitch_gen u_glitch_gen (
      .clk              (clk),
      .rst_n            (rst_n),
      .core_paused      (core_paused),
      .trigger_strobe   (eff_glitch_trigger),
      .glitch_width     (csr_glitch_width),
      .clear_trig_flag  (clear_glitch_trig),
      .glitch_pulse_out (glitch_pulse_out),
      .glitch_trig      (glitch_trig)
  );

  // --------------------------------------------------------------------------
  // 32-Bit Freerunning Hardware Timestamp Counter
  // --------------------------------------------------------------------------
  sbb05_timestamp u_timestamp (
      .clk              (clk),
      .rst_n            (rst_n),
      .pin_edge_trig    (pin_edge_trig),
      .hft_match_trig   (hft_match),
      .ucode_trig       (1'b0), // Manual capture via csr_timestamp_cfg[4]
      .sfd_match_trig   (sfd_event),
      .timestamp_cfg    (csr_timestamp_cfg),
      .csr_timestamp_b0 (csr_timestamp_b0),
      .csr_timestamp_b1 (csr_timestamp_b1),
      .csr_timestamp_b2 (csr_timestamp_b2),
      .csr_timestamp_b3 (csr_timestamp_b3),
      .freerun_cnt      (freerun_timestamp)
  );

  // --------------------------------------------------------------------------
  // Dedicated Event Latch (CSR_EVENT_LATCH_CTRL = 0x4B, internal signal 10)
  // Independent pin_sel[2:0], mode[4:3], src_sel[6:5], and W1C clear[7]
  // --------------------------------------------------------------------------
  wire [2:0] ev_pin_sel = csr_event_latch_ctrl[2:0];
  wire [1:0] ev_mode    = csr_event_latch_ctrl[4:3];
  wire       ev_mode0   = csr_event_latch_ctrl[3];
  wire       ev_mode1   = csr_event_latch_ctrl[4];
  wire [1:0] ev_src_sel = csr_event_latch_ctrl[6:5];

  wire ev_pin = sync_uio_in[ev_pin_sel];
  reg [7:0] ev_pins_d;
  always @(posedge clk) begin
    if (!rst_n) ev_pins_d <= 8'h00;
    else        ev_pins_d <= sync_uio_in;
  end
  wire ev_pin_d = ev_pins_d[ev_pin_sel];

  wire ev_pin_rise = (ev_pin_d == 1'b0) && (ev_pin == 1'b1);
  wire ev_pin_fall = (ev_pin_d == 1'b1) && (ev_pin == 1'b0);
  wire ev_pin_both = ev_pin ^ ev_pin_d;

  reg eff_event_trig;
  always_comb begin
    case (ev_src_sel)
      2'b00: begin // Pin edge
        case (ev_mode)
          2'b01:   eff_event_trig = ev_pin_rise;
          2'b10:   eff_event_trig = ev_pin_fall;
          2'b11:   eff_event_trig = ev_pin_both;
          default: eff_event_trig = 1'b0;
        endcase
      end
      2'b01: begin // Pin level / pulse catch
        case (ev_mode)
          2'b01:   eff_event_trig = ev_pin;
          2'b10:   eff_event_trig = ~ev_pin;
          2'b11:   eff_event_trig = ev_pin_both;
          default: eff_event_trig = 1'b0;
        endcase
      end
      2'b10: begin // Timer terminal zero
        eff_event_trig = (ev_mode0 && timer0_zero) || (ev_mode1 && timer1_zero);
      end
      2'b11: begin // Match (SFD / sync-word or HFT symbol match)
        eff_event_trig = (ev_mode0 && sfd_event) || (ev_mode1 && hft_match);
      end
    endcase
  end

  reg event_latch_q;
  always @(posedge clk) begin
    if (!rst_n) begin
      event_latch_q <= 1'b0;
    end else if (clear_event_latch) begin
      event_latch_q <= 1'b0;
    end else if (!core_paused && eff_event_trig) begin
      event_latch_q <= 1'b1;
    end
  end

  assign event_latch    = event_latch_q;
  assign timer0_running = timer0_active;
  assign timer1_running = timer1_active;

endmodule
`default_nettype wire
