// ============================================================================
// File: rtl/sbb02_line/sbb02_rx_decode.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Block: SBB-02 (Line Coding & Parameterized Bit-Stuffing Engine-Let)
// Description: RX line decoder. Sits between the synchronized RX pin / raw
//              sample strobe and the SBB-01 deserializer:
//
//     pin ──> [NRZI | Manchester decode] ──> [destuffer] ──> bit + strobe
//
//   NRZI        : bit = 1 when the sampled level equals the previous sampled
//                 level, 0 when it toggled. The reference level is the idle
//                 level (1) at the start of every frame.
//   Manchester  : self-clocked. The decoder locks to the first falling edge
//                 after idle (the frame must start with a low-to-high bit, as
//                 the 10BASE-T preamble does), then expects exactly one edge in
//                 the middle half of every bit slot; the direction of that edge
//                 is the data bit (rising = 1 for IEEE polarity, inverted by
//                 CSR_LINE_MOD_CONFIG[2]). Bit boundary edges are ignored and
//                 every mid-bit edge re-centres the slot phase, so the decoder
//                 tracks small clock offsets. The bit period comes from
//                 CSR_TIMER1_RELOAD_LO (4..255 clocks). A missing or duplicate
//                 mid-bit edge ends the frame: the decoder returns to idle and
//                 tells the deserializer to drop the partial word.
//   Destuffer   : same threshold/rule as the TX stuffer (CSR_STUFFER_CONFIG).
//                 The stuff bit after N identical bits (CAN rule) or N ones
//                 (USB rule) is removed from the stream; a bit that should have
//                 been a stuff bit but is not (N+1 identical bits) raises the
//                 sticky STUFF_ERR trap flag and is delivered as data. A frame
//                 that ends on a run of N is followed by one more stuff bit on
//                 the wire; it is removed as well, so it never opens a new frame.
//   With NRZ and no destuffing the block is a combinational pass-through.
// ============================================================================
`default_nettype none

module sbb02_rx_decode (
    input  wire       clk,
    input  wire       rst_n,

    input  wire [7:0] csr_line_mod_config,
    input  wire [7:0] csr_stuffer_config,
    input  wire [7:0] csr_timer1_reload_lo,   // Manchester bit period (clocks)

    input  wire       rx_pin,                 // Synchronized RX pin
    input  wire       rx_strobe_raw,          // Selected raw sample strobe (SBB-01)
    input  wire       rx_idle,                // Deserializer idle (frame boundary)
    input  wire       err_clr,                // Clear the sticky stuff-violation flag

    output wire       rx_data,                // Decoded bit
    output wire       rx_strobe,              // Sample strobe (stuff bits removed)
    output wire       rx_manch_mode,          // Manchester decoder self-clocks the RX
    output reg        rx_abort,               // Manchester sync lost: drop partial frame
    output reg        stuff_err               // Sticky run-length violation flag
);

  wire [1:0] mod   = csr_line_mod_config[1:0];
  wire       pol   = csr_line_mod_config[2];
  wire       nrzi  = (mod == 2'b01);
  wire       manch = (mod == 2'b10);
  assign rx_manch_mode = manch;

  // --------------------------------------------------------------------------
  // Manchester decoder
  // --------------------------------------------------------------------------
  wire [7:0] eff_t = (csr_timer1_reload_lo < 8'd4) ? 8'd4 : csr_timer1_reload_lo;
  wire [7:0] q1    = {2'b00, eff_t[7:2]};       // T/4
  wire [7:0] half  = {1'b0,  eff_t[7:1]};       // T/2
  wire [7:0] hi    = half + q1;                 // end of the accept window (~3T/4)

  reg        pin_d;
  reg  [7:0] ph;                                // clocks since the (estimated) bit boundary
  reg        m_sync;
  reg        mid_seen;
  reg        m_strobe_q;
  reg        m_bit_q;

  wire m_edge   = rx_pin ^ pin_d;
  wire m_fall   = pin_d & ~rx_pin;
  wire in_win   = (ph >= q1) && (ph <= hi);
  wire m_accept = m_sync && m_edge && in_win && !mid_seen;
  wire m_viol   = m_sync && ((m_edge && in_win && mid_seen) ||
                             (ph == hi && !mid_seen && !(m_edge && in_win)));

  always @(posedge clk) begin
    if (!rst_n) begin
      pin_d      <= 1'b1;
      ph         <= 8'd0;
      m_sync     <= 1'b0;
      mid_seen   <= 1'b0;
      m_strobe_q <= 1'b0;
      m_bit_q    <= 1'b0;
      rx_abort   <= 1'b0;
    end else begin
      pin_d      <= rx_pin;
      m_strobe_q <= 1'b0;
      rx_abort   <= 1'b0;

      if (!manch) begin
        m_sync <= 1'b0;
      end else if (!m_sync) begin
        if (m_fall) begin
          m_sync   <= 1'b1;
          ph       <= 8'd1;
          mid_seen <= 1'b0;
        end
      end else begin
        ph <= (ph == eff_t - 8'd1) ? 8'd0 : ph + 8'd1;
        if (ph == hi) mid_seen <= 1'b0;
        if (m_accept) begin
          m_strobe_q <= 1'b1;
          m_bit_q    <= rx_pin ^ pol;
          mid_seen   <= 1'b1;
          ph         <= half + 8'd1;
        end
        if (m_viol) begin
          m_sync   <= 1'b0;
          rx_abort <= 1'b1;
        end
      end
    end
  end

  // --------------------------------------------------------------------------
  // NRZI decode
  // --------------------------------------------------------------------------
  reg prev_lvl;
  always @(posedge clk) begin
    if (!rst_n)               prev_lvl <= 1'b1;
    else if (rx_strobe_raw)   prev_lvl <= rx_pin;
    else if (rx_idle)         prev_lvl <= 1'b1;
  end

  wire b_pre = manch ? m_bit_q : (nrzi ? ~(rx_pin ^ prev_lvl) : rx_pin);
  wire s_pre = manch ? m_strobe_q : rx_strobe_raw;

  // --------------------------------------------------------------------------
  // Destuffer
  // --------------------------------------------------------------------------
  wire [3:0] n   = csr_stuffer_config[3:0];
  wire       usb = csr_stuffer_config[5];
  wire       ds_on = csr_stuffer_config[4] && (n != 4'd0);

  reg  [3:0] rcnt;
  reg        rval;

  wire at_stuff = ds_on && (rcnt == n);
  wire ok_stuff = usb ? !b_pre : (b_pre != rval);
  wire drop     = at_stuff && ok_stuff;
  wire viol     = at_stuff && !ok_stuff;

  wire [3:0] rcnt_inc = (rcnt == 4'd15) ? 4'd15 : rcnt + 4'd1;

  assign rx_data   = b_pre;
  assign rx_strobe = s_pre && !drop;

  always @(posedge clk) begin
    if (!rst_n) begin
      rcnt      <= 4'd0;
      rval      <= 1'b1;
      stuff_err <= 1'b0;
    end else begin
      if (err_clr) stuff_err <= 1'b0;
      if (s_pre) begin
        if (drop) begin
          rval <= b_pre;
          rcnt <= (usb || n == 4'd1) ? 4'd0 : 4'd1;
        end else begin
          rval <= b_pre;
          if (usb) rcnt <= b_pre ? (viol ? 4'd1 : rcnt_inc) : 4'd0;
          else     rcnt <= (viol || rcnt == 4'd0 || b_pre != rval) ? 4'd1 : rcnt_inc;
          if (viol) stuff_err <= 1'b1;
        end
      end else if (rx_idle && !at_stuff) begin
        // Between frames the run state is cleared - unless the frame ended exactly
        // on a run of N: the peer then appends one more stuff bit (CAN, USB), which
        // the next strobe consumes.
        rcnt <= 4'd0;
      end
    end
  end

`ifdef FORMAL_SBB02
  always @(posedge clk) if (rst_n && ds_on) begin
    assert (rcnt <= n || !ds_on);
  end
`endif

endmodule
`default_nettype wire
