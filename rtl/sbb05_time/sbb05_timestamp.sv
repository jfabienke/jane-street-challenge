// ============================================================================
// File: rtl/sbb05_time/sbb05_timestamp.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-05 (Timing, Pacing & Fractional-N Baud Engine-Let)
// Description: 32-bit freerunning hardware timestamp counter with single-cycle
//              trigger capture into shadow registers.
// ============================================================================

`default_nettype none

import proto_pkg::*;
module sbb05_timestamp (
    input  wire        clk,
    input  wire        rst_n,

    // Trigger sources
    input  wire        pin_edge_trig,     // 00: Selected pin edge
    input  wire        hft_match_trig,    // 01: HFT symbol match from SBB-01
    input  wire        ucode_trig,        // 10: Explicit microcode trigger
    input  wire        sfd_match_trig,    // 11: SFD / RX start edge trigger

    // Configuration
    input  wire [7:0]  timestamp_cfg,     // CSR_TIMESTAMP_CFG[7:0]

    // Captured shadow register bytes
    output reg  [7:0]  csr_timestamp_b0,  // [7:0]
    output reg  [7:0]  csr_timestamp_b1,  // [15:8]
    output reg  [7:0]  csr_timestamp_b2,  // [23:16]
    output reg  [7:0]  csr_timestamp_b3,  // [31:24]
    output reg  [31:0] freerun_cnt        // 32-bit freerunning counter
);

  wire [1:0] trig_src_sel = timestamp_cfg[1:0];

  reg manual_strobe_d;
  always @(posedge clk) begin
    if (!rst_n) manual_strobe_d <= 1'b0;
    else        manual_strobe_d <= timestamp_cfg[4];
  end
  wire manual_pulse = timestamp_cfg[4] && !manual_strobe_d;

  reg active_trigger;
  always_comb begin
    case (trig_src_sel)
      TS_TRIG_PIN_EDGE:  active_trigger = pin_edge_trig;
      TS_TRIG_HFT_MATCH: active_trigger = hft_match_trig;
      TS_TRIG_UCODE:     active_trigger = ucode_trig || manual_pulse;
      TS_TRIG_SFD_MATCH: active_trigger = sfd_match_trig;
    endcase
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      freerun_cnt      <= 32'd0;
      csr_timestamp_b0 <= 8'd0;
      csr_timestamp_b1 <= 8'd0;
      csr_timestamp_b2 <= 8'd0;
      csr_timestamp_b3 <= 8'd0;
    end else begin
      freerun_cnt <= freerun_cnt + 32'd1;

      if (active_trigger) begin
        csr_timestamp_b0 <= freerun_cnt[7:0];
        csr_timestamp_b1 <= freerun_cnt[15:8];
        csr_timestamp_b2 <= freerun_cnt[23:16];
        csr_timestamp_b3 <= freerun_cnt[31:24];
      end
    end
  end

endmodule
`default_nettype wire
