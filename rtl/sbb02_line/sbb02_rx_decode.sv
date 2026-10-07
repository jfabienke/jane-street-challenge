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
//   Sync word   : (CSR_SYNC_CTRL[0]) the decoded bits are held back from the
//                 deserializer until the last L bits (L = CSR_SYNC_CTRL[4:1]+1)
//                 equal the pattern in CSR_SYNC_PAT (bit L-1 first on the wire,
//                 bit 0 last). The match locks the detector: the next bit is the
//                 first bit the deserializer sees, so RX words are aligned to the
//                 payload (Ethernet: preamble tail + SFD, pattern 0xAAAB, L = 16;
//                 HDLC: the opening flag 0x7E, L = 8). While hunting the destuff
//                 run is held at zero, so a pattern with a long run (HDLC flag)
//                 raises no stuff error. A match pulses sync_hit (SBB-05 SFD
//                 timestamp) and, with CSR_SYNC_CTRL[5], resets the CRC. The
//                 detector re-arms on a line abort (Manchester sync loss, CAN
//                 error), on microcode STUFF_ERR_CLR and when it is disabled.
//                 Needs >= 2 clocks per bit (the compare is registered).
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
    input  wire [7:0] csr_can_ctrl,           // CSR_CAN_CTRL: [0] frame engine, [1] ACK, [2] error flags, [3] ACK check (own frames), [4] bus-off recovery
    input  wire       arb_lost,               // SBB-04 ARB_LOST: this node lost arbitration (now a receiver)
    input  wire       tx_line,                // Bit this node sends, delayed like the RX pin (SBB-04 tx_mon), for the bit-error check
    input  wire [15:0] timer1_cnt,            // SBB-05 Timer 1 count (bit boundary for ACK / error flag drive)
    input  wire [7:0] csr_timer_sample_pt,    // CSR_TIMER_SAMPLE_PT: CAN sample point (CSR_CAN_CTRL[5])
    input  wire       crc_ok,                 // SBB-01 crc_valid (RX CRC residue == expect)
    input  wire [5:0] csr_sync_ctrl,          // CSR_SYNC_CTRL: [0] hunt, [4:1] length-1, [5] CRC reset on match
    input  wire [15:0] csr_sync_pat,          // CSR_SYNC_PAT_HI:LO

    output wire       rx_data,                // Decoded bit
    output wire       rx_strobe,              // Sample strobe (stuff bits removed)
    output wire       rx_manch_mode,          // Manchester decoder self-clocks the RX
    output wire       rx_abort,               // Manchester sync lost / CAN error: drop partial word
    output reg        stuff_err,              // Sticky run-length violation flag (any CAN error in engine mode)
    output reg        sof_sync,               // CAN stream: SOF / resync edge, arm Timer 1 for a half bit
    output reg        can_drive,              // CAN frame engine: drive the bus dominant (ACK, error flag)
    output reg        can_crc_reset,          // reset the CRC: CAN frame engine at SOF, sync-word match (CSR_SYNC_CTRL[5])
    output reg        sync_hit,               // sync word matched (1-cycle pulse)
    output reg        sync_locked,            // sync word found; bits flow to the deserializer
    output wire [7:0] can_status,             // CSR_CAN_STATUS
    output wire [7:0] can_tec,                // CSR_CAN_TEC (saturates at 255; bus-off in can_status[7])
    output wire [7:0] can_rec,                // CSR_CAN_REC
    output wire       can_busoff,             // bus-off: keep the line recessive
    output wire       can_arm_sel,            // SBB-05: arm Timer 1 with can_arm_val on SOF / resync
    output reg [15:0] can_arm_val             // SBB-05: edge-to-sample delay for the programmable sample point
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
  wire ir_bit = ~(ir_catch | ir_onset);

  wire b_pre = manch ? m_bit_q : (nrzi ? ~(rx_pin ^ prev_lvl) : (irda ? ir_bit : rx_pin));
  wire s_raw = manch ? m_strobe_q : rx_strobe_raw;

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
  // middle of the bit (sof_sync) and opens the frame; every later recessive-to-
  // dominant edge re-syncs it the same way. Without the frame engine, a run of
  // N+1 recessive bits (CRC/ACK delimiters + EOF) closes the frame without a
  // stuff error. When a frame closes, the word in the deserializer is completed
  // at once with recessive (1) bits, one per clock, so the next SOF starts a new
  // word. Inside the frame, N+1 dominant bits (an error flag) set the error.
  wire can_gate = stream && ds_on && !usb;
  // A sample strobe in the cycle that re-arms Timer 1 (sof_sync) still comes
  // from the old bit grid: drop it, the re-armed timer delivers the sample.
  wire s_pre = s_raw && !(can_gate && sof_sync);
  wire can_eng  = can_gate && csr_can_ctrl[0];
  reg  gate;
  reg  [3:0] idle_need;                       // recessive bits still required before a SOF is accepted
  wire flush    = can_gate && gate && !rx_idle;
  wire suppress = can_gate && gate && rx_idle;
  wire fall     = pin_d && !rx_pin;
  // A dominant edge in the third intermission bit (two recessive bits left of
  // the 11 after an error / overload frame, or of the 3 after a frame) is a SOF.
  wire sof      = suppress && fall && (idle_need <= 4'd1);

  // --------------------------------------------------------------------------
  // CAN frame engine (CSR_CAN_CTRL[0]): follows the frame layout from the
  // destuffed bits (IDE, RTR, DLC), ends destuffing after the CRC sequence,
  // checks the CRC, the delimiters and EOF, drives the ACK slot, and on any
  // error sends an active error flag and waits for 11 recessive bits.
  // --------------------------------------------------------------------------
  reg  [6:0] idx;                             // destuffed bit index from SOF (0)
  reg        ide, rtr;
  reg  [3:0] dlc;
  wire [3:0] dlen    = rtr ? 4'd0 : (dlc[3] ? 4'd8 : {1'b0, dlc[2:0]});
  wire [6:0] crc_end = (ide ? 7'd39 : 7'd19) + {dlen, 3'b000} + 7'd15;  // index of the CRC delimiter
  wire [6:0] post_k  = idx - crc_end;
  wire       post    = can_eng && (idx >= crc_end);
  // Destuffing stops after the CRC sequence; a stuff bit owed by the last CRC
  // bits (run of N at idx == crc_end) is still removed.
  wire       ds_stop = can_eng && ((idx > crc_end) || (idx == crc_end && rcnt != n));

  wire at_stuff = ds_on && !(can_gate && gate) && !ds_stop && (rcnt == n);
  wire b_run    = b_pre ^ rpol;                // 1 = bit that extends a USB-rule run
  wire ok_stuff = usb ? !b_run : (b_pre != rval);
  wire drop     = at_stuff && ok_stuff;
  wire eof      = can_gate && !can_eng && at_stuff && !ok_stuff && b_pre && rval;   // N+1 recessive
  wire viol     = at_stuff && !ok_stuff && !eof;

  // crc_valid is a 32-bit compare behind the CRC engine's width logic. It is
  // settled from the last CRC bit's step until the delimiter sample one bit
  // later, so the engine reads a registered copy (keeps it off the FPGA
  // critical path into the error/idle logic).
  reg crc_ok_q;
  always @(posedge clk) crc_ok_q <= rst_n ? crc_ok : 1'b0;

  // Delivered bit of an open CAN frame and the engine's checks on it
  wire dbit     = can_eng && !gate && s_pre && !drop;
  wire chk_delim = dbit && post && (post_k == 7'd0);
  wire chk_ack   = dbit && post && (post_k == 7'd1);
  wire chk_form  = dbit && post && ((post_k == 7'd0) || (post_k == 7'd2) ||
                                    (post_k >= 7'd3 && post_k <= 7'd8));
  wire e_stuff  = can_eng && !gate && s_pre && viol;
  wire e_crc    = chk_delim && !crc_ok_q;
  wire e_form   = chk_form && !b_pre;
  // Fault confinement (ISO 11898-1 error counters). The node is the
  // transmitter of a frame when its TX was busy at SOF and it has not lost
  // arbitration since (SBB-04 ARB_LOST).
  reg        tx_role;
  wire       xmit     = tx_role && !arb_lost;
  reg  [8:0] tec;                              // 0..256+ (bus-off at 256)
  reg  [7:0] rec;
  reg        busoff;
  wire       passive  = (tec > 9'd127) || (rec > 8'd127);
  // Bit error (transmitter): the bus differs from the bit this node sends,
  // except a recessive bit in the arbitration field (lost arbitration) and the
  // ACK slot.
  wire       arb_fld  = (idx <= 7'd13) || (ide && idx <= 7'd32);
  wire       e_bit    = can_eng && !gate && s_pre && xmit && (b_pre != tx_line) &&
                        !(arb_fld && tx_line) && !(post && post_k == 7'd1);
  wire e_ack    = chk_ack && b_pre && xmit && csr_can_ctrl[3];
  wire can_err  = e_stuff || e_crc || e_form || e_ack || e_bit;
  wire f_done   = dbit && post && (post_k == 7'd9) && !can_err;      // last EOF bit
  // Overload frame (reactive): a receiver that sees a dominant last EOF bit,
  // or any node that sees a dominant first or second intermission bit, sends
  // an overload flag (6 dominant bits, also when error passive); no error.
  wire ovl_eof  = f_done && !b_pre && !xmit;
  wire ovl_int  = can_eng && gate && s_pre && !b_pre && !busoff &&
                  (idle_need == 4'd3 || idle_need == 4'd2);
  wire ovl_go   = ovl_eof || ovl_int;
  wire ack_go   = chk_delim && b_pre && crc_ok_q && !xmit && csr_can_ctrl[1];

  // Bit boundary from Timer 1 (counts N-1..0, zero = sample point mid-bit):
  // half a period after a sample point. Armed by the sample strobe, so the
  // count passing the same value right after a re-sync (half-bit re-arm) is
  // not taken for a boundary.
  // Programmable sample point (CSR_CAN_CTRL[5]): Timer 1 is armed on SOF and
  // every resync edge with N - 1 - CSR_TIMER_SAMPLE_PT (the bit position of
  // Timer 0's sample strobe) instead of half a period. Registered: CSR-only.
  assign can_arm_sel = can_eng && csr_can_ctrl[5];
  always @(posedge clk)
    can_arm_val <= csr_can_ctrl[5] ? (csr_timer1_reload - 16'd1 - {8'h00, csr_timer_sample_pt})
                                   : {1'b0, csr_timer1_reload[15:1]};
  // The armed delay D runs from the edge to the sample (count 0); the next
  // bit boundary is N clocks after the edge, i.e. when the count is D - 1.
  wire [15:0] bnd_val = can_arm_val - 16'd1;
  reg         bnd_d, bnd_arm;
  wire        bnd     = (timer1_cnt == bnd_val);
  wire        bnd_edge = bnd && !bnd_d && bnd_arm;
  reg  [2:0]  drive_left;
  reg  [5:0]  cstat;
  reg         can_abort;
  reg  [3:0]  rcv_run;                         // bus-off recovery: recessive bits in a row
  reg  [6:0]  rcv_seq;                         // bus-off recovery: runs of 11 seen
  reg         ev_err, ev_tx, ev_ackexc, ev_done, ev_rcv1, ev_rcv0;
  reg         dv_flag, dv_ack;
  assign can_status = {busoff, passive, cstat};
  assign can_tec    = tec[8] ? 8'hFF : tec[7:0];
  assign can_rec    = rec;
  assign can_busoff = busoff;
  assign rx_abort   = m_abort | can_abort;

  wire [3:0] rcnt_inc = (rcnt == 4'd15) ? 4'd15 : rcnt + 4'd1;

  // --------------------------------------------------------------------------
  // Sync-word detector (CSR_SYNC_CTRL[0]). The bits a hunting detector holds
  // back go into a 16-bit window; the compare runs one cycle later on the
  // registered window (keeps it off the RX pin path), which is in time for the
  // next bit at >= 2 clocks per bit.
  // --------------------------------------------------------------------------
  wire        sync_en   = csr_sync_ctrl[0];
  wire [3:0]  sync_lm1  = csr_sync_ctrl[4:1];
  wire        sync_hold = sync_en && !sync_locked;
  wire        sync_dv   = s_pre && !drop && !(can_gate && gate);
  wire [15:0] sync_mask = 16'hFFFF >> (4'd15 - sync_lm1);
  reg  [15:0] sync_win;
  reg  [4:0]  sync_seen;                       // bits in the window since (re)arming, saturates at 16
  reg         sync_chk;
  wire        sync_rearm = !sync_en || rx_abort || resync;
  wire        sync_match = sync_chk && (sync_seen > {1'b0, sync_lm1}) &&
                           (((sync_win ^ csr_sync_pat) & sync_mask) == 16'h0000);

  assign rx_data   = flush ? 1'b1 : b_pre;
  assign rx_strobe = flush ? 1'b1 : ((suppress || sync_hold) ? 1'b0 : (s_pre && !drop));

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
      rcnt      <= 4'd0;
      rval      <= 1'b1;
      stuff_err <= 1'b0;
      gate      <= 1'b1;
      sof_sync  <= 1'b0;
      idle_need <= 4'd0;
      idx       <= 7'd0;
      ide       <= 1'b0;
      rtr       <= 1'b0;
      dlc       <= 4'd0;
      bnd_d     <= 1'b0;
      bnd_arm   <= 1'b0;
      drive_left <= 3'd0;
      can_drive <= 1'b0;
      can_abort <= 1'b0;
      can_crc_reset <= 1'b0;
      cstat     <= 6'd0;
      tx_role   <= 1'b0;
      tec       <= 9'd0;
      rec       <= 8'd0;
      busoff    <= 1'b0;
      rcv_run   <= 4'd0;
      rcv_seq   <= 7'd0;
      ev_err    <= 1'b0;
      ev_tx     <= 1'b0;
      ev_ackexc <= 1'b0;
      ev_done   <= 1'b0;
      ev_rcv1   <= 1'b0;
      ev_rcv0   <= 1'b0;
      dv_flag   <= 1'b0;
      dv_ack    <= 1'b0;
    end else begin
      sof_sync      <= 1'b0;
      can_abort     <= 1'b0;
      can_crc_reset <= sync_match && !sync_rearm && csr_sync_ctrl[5];
      bnd_d         <= bnd;
      if (rx_strobe_raw)  bnd_arm <= 1'b1;
      else if (bnd_edge) bnd_arm <= 1'b0;
      if (err_clr) begin stuff_err <= 1'b0; cstat <= 6'd0; end

      // ---- gate, SOF and resynchronisation --------------------------------
      if (!can_gate || resync) begin
        gate      <= 1'b1;
        idle_need <= 4'd0;
      end else if (sof && !busoff) begin
        gate     <= 1'b0;
        sof_sync <= 1'b1;
        can_crc_reset <= can_eng;
      end else begin
        // re-sync on every recessive-to-dominant edge, except the one the engine
        // makes itself (ACK, error flag): that edge is already on the bit grid
        if (fall && !can_drive) sof_sync <= 1'b1;
        if (eof && s_pre) gate <= 1'b1;
        if (f_done) begin gate <= 1'b1; cstat[4] <= 1'b1; idle_need <= ovl_eof ? 4'd11 : 4'd3; end   // intermission
        if (can_err) begin
          gate      <= 1'b1;
          idle_need <= 4'd11;                    // error delimiter + intermission
          can_abort <= 1'b1;
          stuff_err <= 1'b1;
          cstat[3:0] <= cstat[3:0] | {e_ack, e_form, e_crc, e_stuff};
          cstat[5]   <= cstat[5] | e_bit;
        end else if (gate && idle_need != 4'd0 && s_pre) begin
          idle_need <= b_pre ? idle_need - 4'd1 : 4'd11;
        end
      end

      // ---- frame layout -----------------------------------------------------
      if (sof && !busoff) begin
        idx <= 7'd0; ide <= 1'b0; rtr <= 1'b0; dlc <= 4'd0;
      end else if (dbit) begin
        if (idx != 7'd127) idx <= idx + 7'd1;
        if (idx == 7'd12) rtr <= b_pre;
        if (idx == 7'd13) ide <= b_pre;
        if (idx == 7'd32 && ide) rtr <= b_pre;
        if ((!ide && idx >= 7'd15 && idx <= 7'd18) || (ide && idx >= 7'd35 && idx <= 7'd38))
          dlc <= {dlc[2:0], b_pre};
      end

      // ---- ACK and error flag drive (from bit boundary to bit boundary) -----
      if (!can_eng) begin
        drive_left <= 3'd0;
        can_drive  <= 1'b0;
        dv_flag    <= 1'b0;
        dv_ack     <= 1'b0;
      end else begin
        // Drive requests come from the sample (RX pin decode) and are acted on
        // one cycle later (dv_*), well before the next bit boundary; this keeps
        // the pin path off the drive counter (FPGA timing). Error-passive nodes
        // send a passive (recessive) error flag; bus-off nodes drive nothing.
        dv_flag <= ((can_err && !passive) || ovl_go) && csr_can_ctrl[2] && !busoff;
        dv_ack  <= ack_go && !busoff;
        if (dv_flag)       drive_left <= 3'd6;               // error or overload flag
        else if (dv_ack)   drive_left <= 3'd1;
        else if (bnd_edge && drive_left != 3'd0) drive_left <= drive_left - 3'd1;
        if (bnd_edge) can_drive <= (drive_left != 3'd0);
      end

      // ---- fault confinement --------------------------------------------------
      // Implemented: receiver error REC+1; transmitter error TEC+8 (not for an
      // ACK error of an error-passive transmitter); successful transmission
      // TEC-1; successful reception REC-1 (REC > 127: back to 127); bus-off at
      // TEC > 255, left after 128 runs of 11 recessive bits once
      // CSR_CAN_CTRL[4] allows it. Counters clear when the engine is off.
      // The counters act on events registered one cycle earlier (ev_*): the
      // events come from the RX pin decode, and the extra cycle keeps the
      // counter adders off that path (FPGA timing).
      ev_err    <= can_eng && !busoff && can_err;
      ev_tx     <= xmit;
      ev_ackexc <= e_ack && passive && !e_stuff && !e_crc && !e_form && !e_bit;
      ev_done   <= can_eng && !busoff && f_done;
      ev_rcv1   <= s_pre && b_pre;
      ev_rcv0   <= s_pre && !b_pre;
      if (sof && !busoff && can_gate && !resync) tx_role <= tx_busy;
      if (!can_eng) begin
        tx_role <= 1'b0;
        tec     <= 9'd0;
        rec     <= 8'd0;
        busoff  <= 1'b0;
        rcv_run <= 4'd0;
        rcv_seq <= 7'd0;
      end else if (busoff) begin
        tx_role <= 1'b0;
        if (csr_can_ctrl[4]) begin
          if (ev_rcv0) rcv_run <= 4'd0;
          else if (ev_rcv1) begin
            if (rcv_run != 4'd10) rcv_run <= rcv_run + 4'd1;
            else begin
              rcv_run <= 4'd0;
              rcv_seq <= rcv_seq + 7'd1;
              if (rcv_seq == 7'd127) begin
                busoff <= 1'b0;
                tec    <= 9'd0;
                rec    <= 8'd0;
              end
            end
          end
        end
      end else if (ev_err) begin
        if (ev_tx) begin
          if (!ev_ackexc) begin
            if (tec > 9'd247) begin
              tec     <= 9'd256;
              busoff  <= 1'b1;
              rcv_run <= 4'd0;
              rcv_seq <= 7'd0;
            end else tec <= tec + 9'd8;
          end
        end else if (rec != 8'hFF) rec <= rec + 8'd1;
      end else if (ev_done) begin
        if (ev_tx) begin
          if (tec != 9'd0) tec <= tec - 9'd1;
        end else if (rec > 8'd127) rec <= 8'd127;
        else if (rec != 8'd0) rec <= rec - 8'd1;
      end

      // ---- destuff run --------------------------------------------------------
      if (resync || sof || sync_hold) begin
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
          if (viol && !can_eng) stuff_err <= 1'b1;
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
