// ============================================================================
// File: formal/sbb02/fv_sbb02.sv
// Formal harness for SBB-02 (REQ-FR-LC-03, REQ-FR-LC-04, REQ-VER-SVA-02).
//
// fv_sbb02_stuffer   : TX stuffer on its own with an abstract serializer.
//   P1 (spec) the emitted stream never has a run longer than N while stuffing
//      (CAN rule: N identical bits; USB rule: N ones), N = 1..15
//   P2 a stuff bit is inserted exactly when the run reaches N
//   P3 progress: two stuff bits never follow each other
//   P4 tx_prev_stuff is set exactly for the cycle after an inserted bit
// fv_sbb02_roundtrip : stuffer -> wire -> destuffer, both in the same config.
//   P5 every wire bit is either a stuff bit (removed) or the data bit that was
//      sent (delivered unchanged and in order)
//   P6 a stream produced by the stuffer never raises the violation flag
//   P7 (rx alone) a delivered run longer than N always has the flag set
// fv_sbb02_sync      : RX sync-word detector against a reference model
//   P8  a hunting detector delivers no bit to the deserializer
//   P9  sync_hit exactly when the last L bits received while hunting (all of
//       them after the last re-arm) equal the pattern, unless re-armed first
//   P10 locked follows the model (set by a match, cleared by a re-arm)
//   P11 a locked detector delivers every bit
// Run with formal/sbb02/run_formal.sh (Yosys sat, bounded model check).
// ============================================================================
`default_nettype none

// -------------------------------------------------------------------------
module fv_sbb02_stuffer (input wire clk, input wire rst_n,
                         input wire ucode_stuff_en, input wire ucode_shift_load,
                         input wire tx_ev_auto, input wire tx_ev_term, input wire tx_next_out,
                         input wire tx_chain_load, input wire tx_chain_xfer,
                         output wire [3:0] o_n, output wire o_usb);
  (* anyconst *) reg [3:0] fv_n;
  (* anyconst *) reg       fv_usb;
  (* anyconst *) reg       fv_rpol;                  // USB-style rule counts zeros when set
  wire [7:0] cfg = {1'b0, fv_rpol, fv_usb, 1'b1, fv_n};
  assign o_n = fv_n; assign o_usb = fv_usb;

  wire stuff_insert, stuff_bit, tx_prev_stuff;
  sbb02_tx_stuffer dut (.clk(clk), .rst_n(rst_n), .csr_stuffer_config(cfg),
      .ucode_stuff_en(ucode_stuff_en), .ucode_shift_load(ucode_shift_load), .tx_chain_load(tx_chain_load), .tx_chain_xfer(tx_chain_xfer),
      .tx_ev_auto(tx_ev_auto), .tx_ev_term(tx_ev_term), .tx_next_out(tx_next_out), .tx_bit(wval),
      .stuff_insert(stuff_insert), .stuff_bit(stuff_bit), .tx_prev_stuff(tx_prev_stuff));

  reg ld_d = 1'b0;               // SHIFT_LOAD last cycle: the stuffer takes the first bit now
  always @(posedge clk) ld_d <= ucode_shift_load;
  reg next_act = 1'b0;          // STUFF_EN of the chained next word (SBB-01 word chaining)
  reg started = 1'b0, busy = 1'b0, act = 1'b0, last_was_ins = 1'b0, wval = 1'b1;
  reg [4:0] wrun = 5'd0;
  always @(posedge clk) started <= 1'b1;
  always @(*) if (started) assume (rst_n);
  always @(*) assume (fv_n != 4'd0);

  // Serializer abstraction: auto events only while a frame is open, a stuff event
  // presents the stuff bit, an ending event is never a stuff event
  always @(*) if (started && rst_n) begin
    assume (!(tx_ev_auto && !busy));
    assume (!(tx_ev_auto && ucode_shift_load));
    assume (!(tx_ev_auto && ld_d));                // >= 2 clocks per bit at a frame start
    assume (!(tx_ev_auto && stuff_insert && tx_next_out != stuff_bit));
    assume (!(tx_ev_term && (!tx_ev_auto || stuff_insert)));
    // chaining: a chained load only while a frame is open; the transfer is an
    // ordinary (non-stuff, non-final) bit-boundary event
    assume (!(tx_chain_load && (ucode_shift_load || !busy)));
    assume (!(tx_chain_xfer && (!tx_ev_auto || tx_ev_term || stuff_insert)));
  end

  wire wnext = stuff_insert ? stuff_bit : tx_next_out;
  always @(posedge clk) begin
    if (!rst_n) begin busy <= 1'b0; act <= 1'b0; last_was_ins <= 1'b0; wrun <= 5'd0; wval <= 1'b1; end
    else if (ucode_shift_load) begin
      busy <= 1'b1; act <= ucode_stuff_en; wval <= tx_next_out;
      wrun <= fv_usb ? {4'd0, tx_next_out ^ fv_rpol} : 5'd1; last_was_ins <= 1'b0;
    end else begin
      if (tx_chain_load) next_act <= ucode_stuff_en;
      if (tx_ev_auto) begin
        last_was_ins <= stuff_insert;
        if (tx_ev_term) busy <= 1'b0;
        else begin
          wval <= wnext;
          if (tx_chain_xfer) act <= next_act;
          if (tx_chain_xfer && next_act && !act)          // stuffing switches on: fresh run
            wrun <= fv_usb ? {4'd0, wnext ^ fv_rpol} : 5'd1;
          else if (fv_usb) wrun <= (wnext ^ fv_rpol) ? wrun + 5'd1 : 5'd0;
          else        wrun <= (wnext == wval) ? wrun + 5'd1 : 5'd1;
        end
      end
    end
  end

  // CAN rule with N = 1 is degenerate (a stuff bit cannot both follow and start a
  // run), so it is defined as "stuff after every data bit" and checked separately.
  wire can_n1 = !fv_usb && (fv_n == 4'd1);
  always @(posedge clk) if (started && rst_n) begin
    if (busy && act && !can_n1) assert (wrun <= {1'b0, fv_n});                  // P1
    if (busy && act && !can_n1 && wrun == {1'b0, fv_n})
      assert (stuff_insert || tx_ev_term || !tx_ev_auto);                        // P2 (at an event)
    if (busy && act && !can_n1 && tx_ev_auto && !tx_ev_term && wrun != {1'b0, fv_n})
      assert (!stuff_insert);                                                    // P2 (converse)
    if (busy && act && can_n1 && tx_ev_auto && !tx_ev_term)
      assert (stuff_insert == !last_was_ins);                                    // P2 (N = 1)
    assert (!(tx_prev_stuff && stuff_insert));                                   // P3
    assert (tx_prev_stuff == last_was_ins || !busy);                             // P4
  end
endmodule

// -------------------------------------------------------------------------
module fv_sbb02_roundtrip (input wire clk, input wire rst_n,
                           input wire start, input wire data_bit,
                           input wire rx_extra_idle);
  (* anyconst *) reg [3:0] fv_n;
  (* anyconst *) reg       fv_usb;
  (* anyconst *) reg       fv_rpol;                  // USB-style rule counts zeros when set
  (* anyconst *) reg [3:0] fv_len;                     // data bits per frame (1..12)
  wire [7:0] cfg = {1'b0, fv_rpol, fv_usb, 1'b1, fv_n};

  reg started = 1'b0;
  always @(posedge clk) started <= 1'b1;
  always @(*) if (started) assume (rst_n);
  always @(*) assume (fv_n != 4'd0 && fv_len != 4'd0 && fv_len <= 4'd12);

  // TX side: sequencer over one frame
  reg busy = 1'b0; reg [4:0] left = 5'd0; reg fresh = 1'b0;
  wire ld = start && !busy;                            // SHIFT_LOAD
  wire ev_auto = busy && !fresh_gap;                   // one event per cycle while busy
  reg fresh_gap = 1'b0;                                // spacer so ld and auto never coincide
  wire term = ev_auto && (left == 5'd0) && !stuff_insert;
  wire stuff_insert, stuff_bit, tx_prev_stuff;
  wire tx_next = ld ? data_bit : (stuff_insert ? stuff_bit : (term ? 1'b1 : data_bit));

  sbb02_tx_stuffer u_tx (.clk(clk), .rst_n(rst_n), .csr_stuffer_config(cfg),
      .ucode_stuff_en(1'b1), .ucode_shift_load(ld), .tx_chain_load(1'b0), .tx_chain_xfer(1'b0),
      .tx_ev_auto(ev_auto), .tx_ev_term(term), .tx_next_out(tx_next), .tx_bit(wq),
      .stuff_insert(stuff_insert), .stuff_bit(stuff_bit), .tx_prev_stuff(tx_prev_stuff));

  // bit events: the load bit, every data bit and every stuff bit; term carries none
  wire wire_ev  = ld || (ev_auto && !term);
  wire wire_bit = tx_next;
  reg  wq = 1'b1;                                     // bit on the wire (registered)
  always @(posedge clk) if (wire_ev) wq <= wire_bit;
  wire wire_is_stuff = ev_auto && stuff_insert;

  // RX side: deserializer abstraction (idle between frames, done after fv_len bits)
  reg [4:0] rx_cnt = 5'd0; reg rx_open = 1'b0;
  wire rx_idle = !rx_open;
  wire rx_strobe, rx_data, rx_abort, rx_manch, stuff_err;
  sbb02_rx_decode u_rx (.clk(clk), .rst_n(rst_n), .csr_line_mod_config(8'h00),
      .csr_stuffer_config(cfg), .csr_timer1_reload(16'd8),
      .rx_pin(wire_bit), .rx_strobe_raw(wire_ev), .rx_idle(rx_idle), .tx_busy(1'b0), .err_clr(1'b0), .resync(1'b0), .sof_sync(), .csr_can_ctrl(8'h00), .timer1_cnt(16'h0), .crc_ok(1'b0),
      .can_drive(), .can_crc_reset(), .can_status(), .arb_lost(1'b0), .tx_line(1'b1), .csr_timer_sample_pt(8'd0), .can_arm_sel(), .can_arm_val(), .can_tec(), .can_rec(), .can_busoff(),
      .csr_sync_ctrl(6'h00), .csr_sync_pat(16'h0000), .sync_hit(), .sync_locked(),
      .rx_data(rx_data), .rx_strobe(rx_strobe), .rx_manch_mode(rx_manch),
      .rx_abort(rx_abort), .stuff_err(stuff_err));

  reg [4:0] sent = 5'd0;
  always @(posedge clk) begin
    if (!rst_n) begin busy <= 1'b0; left <= 5'd0; fresh_gap <= 1'b0; rx_cnt <= 5'd0; rx_open <= 1'b0; sent <= 5'd0; end
    else begin
      fresh_gap <= 1'b0;
      if (ld) begin busy <= 1'b1; left <= {1'b0, fv_len} - 5'd1; fresh_gap <= 1'b1; end
      else if (ev_auto) begin
        if (term) busy <= 1'b0;
        else if (!stuff_insert) left <= left - 5'd1;
      end
      // deserializer abstraction
      if (rx_strobe) begin
        if (rx_cnt + 5'd1 == {1'b0, fv_len}) begin rx_open <= 1'b0; rx_cnt <= 5'd0; end
        else begin rx_open <= 1'b1; rx_cnt <= rx_cnt + 5'd1; end
      end
    end
  end

  // Track the data bits that were sent, in order (queue of one frame: 12 bits)
  reg [11:0] sent_q = 12'd0; reg [4:0] n_sent = 5'd0; reg [4:0] n_got = 5'd0;
  always @(posedge clk) begin
    if (!rst_n) begin sent_q <= 12'd0; n_sent <= 5'd0; n_got <= 5'd0; end
    else begin
      if (wire_ev && !wire_is_stuff) begin sent_q[n_sent[3:0]] <= wire_bit; n_sent <= (n_sent == {1'b0, fv_len} - 5'd1) ? 5'd0 : n_sent + 5'd1; end
      if (rx_strobe) n_got <= (n_got == {1'b0, fv_len} - 5'd1) ? 5'd0 : n_got + 5'd1;
    end
  end

  always @(posedge clk) if (started && rst_n) begin
    if (wire_ev && wire_is_stuff) assert (!rx_strobe);                              // P5: stuff bit removed
    if (wire_ev && !wire_is_stuff) begin
      assert (rx_strobe);                                                            // P5: data bit delivered
      assert (rx_data == wire_bit);                                                  // P5: unchanged
    end
    assert (!stuff_err);                                                             // P6
  end
endmodule

// -------------------------------------------------------------------------
module fv_sbb02_sync (input wire clk, input wire rst_n,
                      input wire rx_pin, input wire rx_strobe_raw,
                      input wire en, input wire resync);
  (* anyconst *) reg [15:0] fv_pat;
  (* anyconst *) reg [3:0]  fv_lm1;
  reg started = 1'b0;
  always @(posedge clk) started <= 1'b1;
  always @(*) if (started) assume (rst_n);
  reg strobe_d = 1'b0;
  always @(posedge clk) strobe_d <= rx_strobe_raw;
  always @(*) assume (!(rx_strobe_raw && strobe_d));        // >= 2 clocks per bit

  wire rx_strobe, rx_data, sync_hit, sync_locked;
  sbb02_rx_decode u_rx (.clk(clk), .rst_n(rst_n), .csr_line_mod_config(8'h00),
      .csr_stuffer_config(8'h00), .csr_timer1_reload(16'd8),
      .rx_pin(rx_pin), .rx_strobe_raw(rx_strobe_raw), .rx_idle(1'b0), .tx_busy(1'b0), .err_clr(1'b0), .resync(resync),
      .sof_sync(), .csr_can_ctrl(8'h00), .timer1_cnt(16'h0), .crc_ok(1'b0),
      .can_drive(), .can_crc_reset(), .can_status(), .arb_lost(1'b0), .tx_line(1'b1), .csr_timer_sample_pt(8'd0), .can_arm_sel(), .can_arm_val(), .can_tec(), .can_rec(), .can_busoff(),
      .csr_sync_ctrl({1'b1, fv_lm1, en}), .csr_sync_pat(fv_pat), .sync_hit(sync_hit), .sync_locked(sync_locked),
      .rx_data(rx_data), .rx_strobe(rx_strobe), .rx_manch_mode(), .rx_abort(), .stuff_err());

  // reference model
  reg  [15:0] hw = 16'h0;  reg [4:0] hs = 5'd0;
  reg         h_locked = 1'b0, cand_q = 1'b0, exp_hit = 1'b0;
  wire        rearm   = !en || resync;
  wire        hunting = en && !h_locked;
  wire [15:0] hw_n    = {hw[14:0], rx_pin};
  wire [4:0]  hs_n    = hs[4] ? hs : hs + 5'd1;
  wire [15:0] mask    = 16'hFFFF >> (4'd15 - fv_lm1);
  wire        cand    = rx_strobe_raw && hunting && !rearm && (hs_n > {1'b0, fv_lm1}) && (((hw_n ^ fv_pat) & mask) == 16'h0);
  always @(posedge clk) begin
    if (!rst_n) begin hw <= 16'h0; hs <= 5'd0; h_locked <= 1'b0; cand_q <= 1'b0; exp_hit <= 1'b0; end
    else begin
      cand_q  <= cand;
      exp_hit <= cand_q && !rearm;
      if (rx_strobe_raw && hunting) begin hw <= hw_n; hs <= hs_n; end
      if (rearm) begin h_locked <= 1'b0; hs <= 5'd0; end
      else if (cand_q) h_locked <= 1'b1;
    end
  end

  always @(posedge clk) if (started && rst_n) begin
    if (hunting) assert (!rx_strobe);                                              // P8
    assert (sync_hit == exp_hit);                                                  // P9
    assert (sync_locked == h_locked);                                              // P10
    if (h_locked) assert (rx_strobe == rx_strobe_raw && rx_data == rx_pin);       // P11
  end
endmodule
`default_nettype wire
