// ============================================================================
// File: rtl/sbb05_time/sbb05_down_counter.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-05 (Timing, Pacing & Fractional-N Baud Engine-Let)
// Description: 16-bit synchronous down-counter with programmable auto-reload,
//              one-shot mode, prescaler gating, carry stretch, and freeze on pause.
// ============================================================================

`default_nettype none

import proto_pkg::*;
module sbb05_down_counter (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        core_paused,       // 1 = freeze counter (debugging / pause)

    // Control inputs
    input  wire        start_strobe,      // 1 = (re)start countdown from load_val
    input  wire [1:0]  timer_mode,        // 00=One-Shot, 01/10=Periodic, 11=Halt
    input  wire        prescaler_tick,    // Prescaler enable pulse (1 for /1)
    input  wire        carry_stretch,     // 1 = add 1 cycle to reload (Fractional-N)
    input  wire [15:0] reload_val,        // Programmed reload value (N)

    // SBB-01 RX pacing override inputs (Timer 1)
    input  wire        half_bit_arm,      // 1 = load half-bit delay (RX start bit)
    input  wire [15:0] half_bit_val,      // Half-bit value (N/2)
    input  wire        abort_halt,        // 1 = abort and halt immediately

    // Status outputs
    output reg  [15:0] counter_val,       // Current instantaneous count
    output reg         timer_zero,        // 1-cycle terminal count pulse
    output reg         active             // 1 = counter is running
);

  // Reload period calculation:
  // An integer reload of N produces an exact period of N cycles (counting down from N-1 to 0).
  wire [15:0] eff_reload = (reload_val > 16'd0) ? (reload_val - 16'd1) : 16'd0;
  wire [15:0] reload_with_stretch = eff_reload + (carry_stretch ? 16'd1 : 16'd0);

  wire [15:0] eff_half_bit = (half_bit_val > 16'd0) ? (half_bit_val - 16'd1) : 16'd0;

  always @(posedge clk) begin
    if (!rst_n) begin
      counter_val <= 16'd0;
      timer_zero  <= 1'b0;
      active      <= 1'b0;
    end else if (abort_halt) begin
      timer_zero  <= 1'b0;
      active      <= 1'b0;
    end else if (!core_paused) begin
      timer_zero <= 1'b0; // Default single-cycle pulse

      if (half_bit_arm) begin
        // Asynchronous RX start-bit edge detected: arm half-bit delay
        counter_val <= eff_half_bit;
        active      <= 1'b1;
      end else if (start_strobe) begin
        if (timer_mode == TIMER_MODE_HALT) begin
          // Immediate halt on start cycle
          active      <= 1'b0;
          timer_zero  <= 1'b0;
        end else begin
          // Explicit microcode start: start with clean un-stretched period N
          counter_val <= eff_reload;
          active      <= 1'b1;
        end
      end else if (active && prescaler_tick) begin
        if (counter_val > 16'd0) begin
          counter_val <= counter_val - 16'd1;
        end else begin
          // Terminal count reached (count == 0)
          timer_zero <= 1'b1;
          if (timer_mode == TIMER_MODE_PERIODIC || timer_mode == TIMER_MODE_RESERVED) begin
            // Periodic Auto-Reload
            counter_val <= reload_with_stretch;
            active      <= 1'b1;
          end else begin
            // One-Shot mode completes
            active      <= 1'b0;
            counter_val <= 16'd0;
          end
        end
      end
    end
  end

endmodule
`default_nettype wire
