// ============================================================================
// File: rtl/sbb05_time/sbb05_frac_baud.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-05 (Timing, Pacing & Fractional-N Baud Engine-Let)
// Description: Additive Fractional-N phase accumulator synthesizing exact
//              non-integer baud rates: T = N + F/256 clock cycles.
//              Bounds cycle-to-cycle jitter to 1 cycle with zero cumulative drift.
// ============================================================================

`default_nettype none

import proto_pkg::*;
module sbb05_frac_baud (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       core_paused,
    input  wire       clear_acc,       // 1 = clear phase accumulator on timer start
    input  wire       timer_zero,      // Terminal count pulse from timer
    input  wire [7:0] frac_step,       // CSR_TIMERx_FRAC (F)
    output wire       carry_stretch,   // Asserted to reload N+1 cycles
    output reg  [7:0] phase_acc        // Current 8-bit accumulator value
);

  // 9-bit addition to capture carry-out:
  wire [8:0] next_acc = {1'b0, phase_acc} + {1'b0, frac_step};

  // Combinational carry detection: asserted during the terminal count cycle
  // so the down-counter captures (eff_reload + 1) at the clock edge.
  assign carry_stretch = (frac_step != 8'd0) && next_acc[8];

  always @(posedge clk) begin
    if (!rst_n) begin
      phase_acc <= 8'd0;
    end else if (!core_paused) begin
      if (clear_acc) begin
        phase_acc <= 8'd0;
      end else if (timer_zero && (frac_step != 8'd0)) begin
        phase_acc <= next_acc[7:0];
      end
    end
  end

endmodule
`default_nettype wire
