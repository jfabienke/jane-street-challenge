// ============================================================================
// SBB-02 line receiver decoder and destuffer
//
// Layer 1 RX path: decodes line codes (NRZI, Manchester, IrDA SIR), removes
// stuff bits (CAN, USB rules), locks onto sync words (Ethernet SFD, HDLC flags),
// and delivers a clean bitstream + strobe to the SBB-01 deserializer.
//
// CAN frame engine has been decommissioned in Step F6; CAN framing and fault
// confinement are handled by microcode and host firmware. Stream mode framing
// (SOF edge resync, EOF flush, and destuffing) is preserved here.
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
    input  wire [5:0] csr_sync_ctrl,          // CSR_SYNC_CTRL: [0] hunt, [4:1] length-1, [5] CRC reset on match
    input  wire [15:0] csr_sync_pat,          // CSR_SYNC_PAT_HI:LO

    output wire       rx_data,                // Decoded bit
    output wire       rx_strobe,              // Sample strobe (stuff bits removed)
    output wire       rx_manch_mode,          // Manchester decoder self-clocks the RX
    output wire       rx_abort,               // Manchester sync lost: drop partial word
    output reg        stuff_err,              // Sticky run-length violation flag
    output reg        sof_sync,               // Stream mode: SOF / edge re-sync, arm Timer 1 for a half bit
    output wire       rx_gate,                // Stream mode: 1 between frames, 0 inside active frame
    output reg        sync_crc_reset,         // Reset the CRC: sync-word match (CSR_SYNC_CTRL[5])
    output reg        sync_hit,               // Sync word matched (1-cycle pulse)
    output reg        sync_locked             // Sync word found; bits flow to the deserializer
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
  reg        m_abort;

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
      m_abort    <= 1'b0;
    end else begin
      pin_d      <= rx_pin;
      m_strobe_q <= 1'b0;
      m_abort    <= 1'b0;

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
          m_abort  <= 1'b1;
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
  wire ir_bit_0 = ~(ir_catch || (irda && pin_d && !(ir_gate && tx_busy)));
  wire ir_bit_1 = ~ir_catch;
  (* keep *) wire b_pre_0 = manch ? m_bit_q : (nrzi ? ~prev_lvl : (irda ? ir_bit_0 : 1'b0));
  (* keep *) wire b_pre_1 = manch ? m_bit_q : (nrzi ?  prev_lvl : (irda ? ir_bit_1 : 1'b1));
  (* keep *) wire b_pre   = rx_pin ? b_pre_1 : b_pre_0;
  wire s_raw = manch ? m_strobe_q : rx_strobe_raw;

  // --------------------------------------------------------------------------
  // Destuffer
  // --------------------------------------------------------------------------
  wire [3:0] n     = csr_stuffer_config[3:0];
  wire       usb   = csr_stuffer_config[5];
  wire       rpol  = csr_stuffer_config[6];    // USB-style rule: count zeros (stuff a 1) when set
  wire       ds_on = csr_stuffer_config[4] && (n != 4'd0);

  reg  [3:0] rcnt;
  reg        rval;

  // Stream framing (stream mode + CAN rule): between frames the decoder is
  // gated. The first falling edge after the gate (SOF) hard-syncs Timer 1 to the
  // middle of the bit (sof_sync) and opens the frame; every later recessive-to-
  // dominant edge re-syncs it the same way. A run of N+1 recessive bits
  // (CRC/ACK delimiters + EOF) closes the frame without a stuff error. When a
  // frame closes, the word in the deserializer is completed at once with recessive
  // (1) bits, one per clock, so the next SOF starts a new word. Inside the frame,
  // N+1 dominant bits (an error flag) set the error.
  wire stream_gate = stream && ds_on && !usb;
  // A sample strobe in the cycle that re-arms Timer 1 (sof_sync) still comes
  // from the old bit grid: drop it, the re-armed timer delivers the sample.
  wire s_pre = s_raw && !(stream_gate && sof_sync);
  reg  gate;
  assign rx_gate = gate;
  reg  [3:0] idle_need;                       // recessive bits still required before a SOF is accepted
  wire flush    = stream_gate && gate && !rx_idle;
  wire suppress = stream_gate && gate && rx_idle;
  wire fall     = pin_d && !rx_pin;
  // A dominant edge in the third intermission bit (two recessive bits left of
  // the 11 after an error / overload frame, or of the 3 after a frame) is a SOF.
  wire sof      = suppress && fall && (idle_need <= 4'd1);

  wire        sync_en   = csr_sync_ctrl[0];
  wire [3:0]  sync_lm1  = csr_sync_ctrl[4:1];
  wire        sync_hold = sync_en && !sync_locked;

  (* keep *) wire at_stuff  = ds_on && !(stream_gate && gate) && (rcnt == n);
  (* keep *) wire strobe_en = !suppress && !sync_hold && s_pre;
  wire b_run    = b_pre ^ rpol;                // 1 = bit that extends a USB-rule run
  wire stuff_exp = usb ? rpol : ~rval;
  wire ok_stuff_0 = (b_pre_0 == stuff_exp);
  wire ok_stuff_1 = (b_pre_1 == stuff_exp);
  (* keep *) wire ok_stuff  = rx_pin ? ok_stuff_1 : ok_stuff_0;
  wire drop     = at_stuff && ok_stuff;
  wire eof      = stream_gate && at_stuff && !ok_stuff && b_pre && rval;   // N+1 recessive
  wire viol     = at_stuff && !ok_stuff && !eof;

  assign rx_abort = m_abort;
  wire [3:0] rcnt_inc = (rcnt == 4'd15) ? 4'd15 : rcnt + 4'd1;

  // --------------------------------------------------------------------------
  // Sync-word detector (CSR_SYNC_CTRL[0]). The bits a hunting detector holds
  // back go into a 16-bit window; the compare runs one cycle later on the
  // registered window (keeps it off the RX pin path), which is in time for the
  // next bit at >= 2 clocks per bit.
  // --------------------------------------------------------------------------
  wire        sync_dv   = s_pre && !drop && !(stream_gate && gate);
  wire [15:0] sync_mask = 16'hFFFF >> (4'd15 - sync_lm1);
  reg  [15:0] sync_win;
  reg  [4:0]  sync_seen;                       // bits in the window since (re)arming, saturates at 16
  reg         sync_chk;
  wire        sync_rearm = !sync_en || rx_abort || resync;
  wire        sync_match = sync_chk && (sync_seen > {1'b0, sync_lm1}) &&
                           (((sync_win ^ csr_sync_pat) & sync_mask) == 16'h0000);

  (* keep *) wire rx_strobe_0 = flush || (strobe_en && !(at_stuff && ok_stuff_0));
  (* keep *) wire rx_strobe_1 = flush || (strobe_en && !(at_stuff && ok_stuff_1));
  (* keep *) wire rx_strobe_w = rx_pin ? rx_strobe_1 : rx_strobe_0;

  assign rx_data   = flush ? 1'b1 : b_pre;
  assign rx_strobe = rx_strobe_w;

  always @(posedge clk) begin
    if (!rst_n) begin
      sync_win    <= 16'h0000;
      sync_seen   <= 5'd0;
      sync_chk    <= 1'b0;
      sync_locked <= 1'b0;
      sync_hit    <= 1'b0;
    end else begin
      sync_chk <= sync_dv && sync_hold && !sync_rearm;
      sync_hit <= 1'b0;
      if (sync_dv && sync_hold) begin
        sync_win <= {sync_win[14:0], b_pre};
        if (!sync_seen[4]) sync_seen <= sync_seen + 5'd1;
      end
      if (sync_rearm) begin
        sync_locked <= 1'b0;
        sync_seen   <= 5'd0;
      end else if (sync_match) begin
        sync_locked <= 1'b1;
        sync_hit    <= 1'b1;
      end
    end
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      rcnt           <= 4'd0;
      rval           <= 1'b1;
      stuff_err      <= 1'b0;
      gate           <= 1'b1;
      sof_sync       <= 1'b0;
      idle_need      <= 4'd0;
      sync_crc_reset <= 1'b0;
    end else begin
      sof_sync       <= 1'b0;
      sync_crc_reset <= sync_match && !sync_rearm && csr_sync_ctrl[5];
      if (err_clr) stuff_err <= 1'b0;

      // ---- gate, SOF and resynchronisation --------------------------------
      if (!stream_gate || resync) begin
        gate      <= 1'b1;
        idle_need <= 4'd0;
      end else if (sof) begin
        gate      <= 1'b0;
        idle_need <= 4'd0;
        sof_sync  <= 1'b1;
        sync_crc_reset <= stream_gate;
      end else begin
        // re-sync on every recessive-to-dominant edge
        if (fall) sof_sync <= 1'b1;
        if (eof && s_pre) begin
          gate      <= 1'b1;
          idle_need <= 4'd4;
        end else if (gate && idle_need != 4'd0 && s_pre) begin
          idle_need <= b_pre ? idle_need - 4'd1 : 4'd11;
        end
      end

      // ---- destuff run ----------------------------------------------------
      if (resync || sof || sync_hold) begin
        rcnt <= 4'd0;
        rval <= 1'b1;
      end else if (s_pre && !(stream_gate && gate)) begin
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
