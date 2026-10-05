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
//                 the 10BASE-T preamble does; CSR_LINE_MOD_CONFIG[3] = 1 locks on
//                 the rising edge instead, for frames that start with a 0), then expects exactly one edge in
//                 the middle half of every bit slot; the direction of that edge
//                 is the data bit (rising = 1 for IEEE polarity, inverted by
//                 CSR_LINE_MOD_CONFIG[2]). Bit boundary edges are ignored and
//                 every mid-bit edge re-centres the slot phase, so the decoder
//                 tracks small clock offsets. The bit period comes from
//                 CSR_TIMER1_RELOAD_HI:LO (4..65535 clocks). A missing or duplicate
//                 mid-bit edge ends the frame: the decoder returns to idle and
//                 tells the deserializer to drop the partial word.
//   Destuffer   : same threshold/rule as the TX stuffer (CSR_STUFFER_CONFIG).
//                 The stuff bit after N identical bits (CAN rule) or N ones
//                 (USB rule) is removed from the stream; a bit that should have
//                 been a stuff bit but is not (N+1 identical bits) raises the
//                 sticky STUFF_ERR trap flag and is delivered as data. A frame
//                 that ends on a run of N is followed by one more stuff bit on
//                 the wire; it is removed as well, so it never opens a new frame.
//   IrDA SIR    : (CSR_LINE_MOD_CONFIG[1:0] = 11) RX pulses are active low, as
//                 transceiver RXD outputs are. A pulse that starts since the last
//                 sample strobe makes the bit a 0; no pulse is a 1. The UART
//                 start-edge detector sees the start-bit pulse's falling edge.
//                 [3] = 1 ignores RX pulses while a TX frame is busy (the
//                 transceiver echoes its own transmission).
//   With NRZ and no destuffing the block is a combinational pass-through.
// ============================================================================
`default_nettype none

module sbb02_rx_decode (
    input  wire       clk,
    input  wire       rst_n,

    input  wire [7:0] csr_line_mod_config,
    input  wire [7:0] csr_stuffer_config,
    input  wire [15:0] csr_timer1_reload,     // Manchester bit period (clocks, 4..65535)

    input  wire       rx_pin,                 // Synchronized RX pin
    input  wire       rx_strobe_raw,          // Selected raw sample strobe (SBB-01)
    input  wire       rx_idle,                // Deserializer idle (frame boundary)
    input  wire       tx_busy,                // TX frame in progress (IrDA echo gate)
    input  wire       err_clr,                // Clear the sticky stuff-violation flag
    input  wire       resync,                 // Microcode STUFF_ERR_CLR: restart run state / NRZI level (stream mode)

    output wire       rx_data,                // Decoded bit
    output wire       rx_strobe,              // Sample strobe (stuff bits removed)
    output wire       rx_manch_mode,          // Manchester decoder self-clocks the RX
    output reg        rx_abort,               // Manchester sync lost: drop partial frame
    output reg        stuff_err,              // Sticky run-length violation flag
    output reg        sof_sync                // CAN stream: SOF edge, arm Timer 1 for a half bit (hard sync)
);

  wire [1:0] mod   = csr_line_mod_config[1:0];
  wire       pol   = csr_line_mod_config[2];
  wire       lock_rise = csr_line_mod_config[3];
  wire       nrzi  = (mod == 2'b01);
  wire       manch = (mod == 2'b10);
  wire       irda  = (mod == 2'b11);
  wire       ir_gate = csr_line_mod_config[3];   // IrDA: ignore RX pulses while TX is busy
  assign rx_manch_mode = manch;

  // --------------------------------------------------------------------------
  // Manchester decoder
  // --------------------------------------------------------------------------
  // Periods below 4 are not meaningful; they are forced up into 4..7 (cheap clamp).
  wire [15:0] eff_t = {csr_timer1_reload[15:3], csr_timer1_reload[2] | ~(|csr_timer1_reload[15:3]), csr_timer1_reload[1:0]};
  wire [15:0] q1    = {2'b00, eff_t[15:2]};     // T/4
  wire [15:0] half  = {1'b0,  eff_t[15:1]};     // T/2
  wire [15:0] hi    = half + q1;                // end of the accept window (~3T/4)

  reg        pin_d;
  reg [15:0] ph;                                // clocks since the (estimated) bit boundary
  reg        m_sync;
  reg        mid_seen;
  reg        m_strobe_q;
  reg        m_bit_q;

  wire [15:0] ph_inc = ph + 16'd1;
  wire m_edge   = rx_pin ^ pin_d;
  // Lock edge (bit-start edge of the first bit): falling by default, rising when
  // CSR_LINE_MOD_CONFIG[3] is set (frame may then start with a bit whose first
  // half is high).
  wire m_fall   = lock_rise ? (~pin_d & rx_pin) : (pin_d & ~rx_pin);
  wire in_win   = (ph >= q1) && (ph <= hi);
  wire m_accept = m_sync && m_edge && in_win && !mid_seen;
  wire m_viol   = m_sync && ((m_edge && in_win && mid_seen) ||
                             (ph == hi && !mid_seen && !(m_edge && in_win)));

  always @(posedge clk) begin
    if (!rst_n) begin
      pin_d      <= 1'b1;
      ph         <= 16'd0;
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
          ph       <= 16'd1;
          mid_seen <= 1'b0;
        end
      end else begin
        ph <= (ph_inc == eff_t) ? 16'd0 : ph_inc;
        if (ph == hi) mid_seen <= 1'b0;
        if (m_accept) begin
          m_strobe_q <= 1'b1;
          m_bit_q    <= rx_pin ^ pol;
          mid_seen   <= 1'b1;
          ph         <= half + 16'd1;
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
  // Stream mode (CSR_STUFFER_CONFIG[7]): RX words of one frame follow each other
  // (SBB-01 streaming), so the NRZI level and the destuff run must survive the
  // deserializer's idle cycle between words; microcode STUFF_ERR_CLR restarts them.
  wire stream = csr_stuffer_config[7];
  reg prev_lvl;
  always @(posedge clk) begin
    if (!rst_n)                   prev_lvl <= 1'b1;
    else if (rx_strobe_raw)       prev_lvl <= rx_pin;
    else if (resync)              prev_lvl <= 1'b1;
    else if (rx_idle && !stream)  prev_lvl <= 1'b1;
  end

  // --------------------------------------------------------------------------
  // IrDA SIR decode: RX pulses are active low (transceiver RXD). A pulse that
  // starts anywhere between two sample strobes makes that bit a 0. Only the
  // onset counts, so a pulse that straddles a strobe belongs to one bit.
  // --------------------------------------------------------------------------
  reg  ir_catch;
  wire ir_onset = irda && pin_d && !rx_pin && !(ir_gate && tx_busy);
  always @(posedge clk) begin
    if (!rst_n || !irda)    ir_catch <= 1'b0;
    else if (rx_strobe_raw) ir_catch <= 1'b0;
    else if (ir_onset)      ir_catch <= 1'b1;
  end
  wire ir_bit = ~(ir_catch | ir_onset);

  wire b_pre = manch ? m_bit_q : (nrzi ? ~(rx_pin ^ prev_lvl) : (irda ? ir_bit : rx_pin));
  wire s_pre = manch ? m_strobe_q : rx_strobe_raw;

  // --------------------------------------------------------------------------
  // Destuffer
  // --------------------------------------------------------------------------
  wire [3:0] n   = csr_stuffer_config[3:0];
  wire       usb = csr_stuffer_config[5];
  wire       rpol = csr_stuffer_config[6];    // USB-style rule: count zeros (stuff a 1) when set
  wire       ds_on = csr_stuffer_config[4] && (n != 4'd0);

  reg  [3:0] rcnt;
  reg        rval;

  // CAN stream framing (stream mode + CAN rule): between frames the decoder is
  // gated. The first falling edge after the gate (SOF) hard-syncs Timer 1 to the
  // middle of the bit (sof_sync) and opens the frame; a run of N+1 recessive
  // bits (end of frame: CRC/ACK delimiters + EOF) closes it without a stuff
  // error. When it closes, the word in the deserializer is completed at once
  // with recessive (1) bits, one per clock, so the next SOF starts a new word.
  // Inside the frame, N+1 dominant bits (an error flag) still set the error.
  wire can_gate = stream && ds_on && !usb;
  reg  gate;
  wire flush    = can_gate && gate && !rx_idle;
  wire suppress = can_gate && gate && rx_idle;
  wire sof      = suppress && pin_d && !rx_pin;

  wire at_stuff = ds_on && !(can_gate && gate) && (rcnt == n);
  wire b_run    = b_pre ^ rpol;                // 1 = bit that extends a USB-rule run
  wire ok_stuff = usb ? !b_run : (b_pre != rval);
  wire drop     = at_stuff && ok_stuff;
  wire eof      = can_gate && at_stuff && !ok_stuff && b_pre && rval;   // N+1 recessive
  wire viol     = at_stuff && !ok_stuff && !eof;

  wire [3:0] rcnt_inc = (rcnt == 4'd15) ? 4'd15 : rcnt + 4'd1;

  assign rx_data   = flush ? 1'b1 : b_pre;
  assign rx_strobe = flush ? 1'b1 : (suppress ? 1'b0 : (s_pre && !drop));

  always @(posedge clk) begin
    if (!rst_n) begin
      rcnt      <= 4'd0;
      rval      <= 1'b1;
      stuff_err <= 1'b0;
      gate      <= 1'b1;
      sof_sync  <= 1'b0;
    end else begin
      sof_sync <= 1'b0;
      if (err_clr) stuff_err <= 1'b0;
      if (!can_gate || resync) gate <= 1'b1;
      else if (sof)            begin gate <= 1'b0; sof_sync <= 1'b1; end
      else if (eof && s_pre)   gate <= 1'b1;
      if (resync || sof) begin
        rcnt <= 4'd0;
        rval <= 1'b1;
      end else if (s_pre && !(can_gate && gate)) begin
        if (drop) begin
          rval <= b_pre;
          rcnt <= (usb || n == 4'd1) ? 4'd0 : 4'd1;
        end else begin
          rval <= b_pre;
          if (usb) rcnt <= b_run ? (viol ? 4'd1 : rcnt_inc) : 4'd0;
          else     rcnt <= (viol || rcnt == 4'd0 || b_pre != rval) ? 4'd1 : rcnt_inc;
          if (viol) stuff_err <= 1'b1;
        end
      end else if (rx_idle && !at_stuff && !stream) begin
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
