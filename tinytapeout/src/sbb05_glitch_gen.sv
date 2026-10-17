// ============================================================================
// File: rtl/sbb05_time/sbb05_glitch_gen.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-05 (Timing, Pacing & Fractional-N Baud Engine-Let)
// Description: Cycle-exact programmable glitch pulse generator delivering
//              calibrated pulses down to 20.0 ns (single clock cycle at 50 MHz).
// ============================================================================

`default_nettype none

import proto_pkg::*;
module sbb05_glitch_gen (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       core_paused,
    input  wire       trigger_strobe,   // 1 = arm and fire glitch pulse
    input  wire [7:0] glitch_width,     // CSR_GLITCH_WIDTH (in clock cycles, >=1)
    input  wire       clear_trig_flag,  // 1 = clear sticky glitch_trig flag
    output reg        glitch_pulse_out, // Active pulse signal
    output reg        glitch_trig       // Condition code flag / status
);

  reg [7:0] width_cnt;

  always @(posedge clk) begin
    if (!rst_n) begin
      glitch_pulse_out <= 1'b0;
      glitch_trig      <= 1'b0;
      width_cnt        <= 8'd0;
    end else begin
      if (clear_trig_flag) begin
        glitch_trig <= 1'b0;
      end

      if (!core_paused) begin
        if (trigger_strobe) begin
          glitch_trig <= 1'b1;
          if (glitch_width > 8'd0) begin
            glitch_pulse_out <= 1'b1;
            width_cnt        <= glitch_width - 8'd1;
          end
        end else if (glitch_pulse_out) begin
          if (width_cnt > 8'd0) begin
            width_cnt <= width_cnt - 8'd1;
          end else begin
            glitch_pulse_out <= 1'b0;
          end
        end
      end
    end
  end

endmodule
`default_nettype wire
