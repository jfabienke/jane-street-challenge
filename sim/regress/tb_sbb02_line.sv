// ============================================================================
// File: sim/regress/tb_sbb02_line.sv
// Regression: SBB-02 line coding and bit stuffing around the SBB-01 datapath.
//   - TX stuffing (CAN rule and USB rule, N = 1..15), CRC steps only on data bits
//   - NRZ / NRZI / Manchester (IEEE and inverted) wire waveforms
//   - Loopback through the RX decoder: NRZI decode, Manchester clock recovery,
//     destuffing, stuff-violation flag + clear, Manchester sync loss abort
//   - Per-frame latching of the LINE_MOD_EN / STUFF_EN microcode bits
// The TX wire is looped back to uio[1] (the deserializer input); the bit period
// is T clocks and the RX strobe is the Timer 0 sample strobe (mid-bit).
// Self-checking: prints "REGRESS PASS: tb_sbb02_line" or "REGRESS FAIL".
// ============================================================================
`timescale 1ns/1ps
module tb_sbb02_line;
  reg clk = 0; always #10 clk = ~clk;
  reg rst_n = 0;

  // ---- SBB-01 stimulus ------------------------------------------------------
  reg shift_load = 0, rx_fifo_push = 0, errclr = 0;
  reg [31:0] tx_fifo_head = 0;
  reg [4:0]  tx_len = 16, rx_len = 16;
  reg [7:0]  txc = 8'h21;          // Timer 0 clocked, LSB first, CRC auto-step on TX
  reg [7:0]  rxc = 8'h02;          // Timer 1 (= sample strobe) clocked, LSB first
  reg [7:0]  crc_cfg = 8'h07, poly0 = 8'h07;

  // ---- SBB-02 stimulus ------------------------------------------------------
  reg [7:0] mod_cfg = 0, stuff_cfg = 0; reg [15:0] t1_lo = 16'd8;
  reg ucode_line_mod_en = 0, ucode_stuff_en = 0, ucode_stuff_err_clr = 0;

  // ---- Timer 0 model (same behaviour as sbb05_down_counter) ----------------
  integer tper = 8;
  integer spt  = 3;                 // sample point = T/2 - 1
  reg [15:0] tcnt = 0; reg tactive = 0; reg tzero = 0; reg tstart = 0; reg tstop = 0;
  always @(posedge clk) begin
    tzero <= 1'b0;
    if (tstop) tactive <= 1'b0;
    else if (tstart) begin tcnt <= tper - 1; tactive <= 1'b1; end
    else if (tactive) begin
      if (tcnt == 0) begin tzero <= 1'b1; tcnt <= tper - 1; end
      else tcnt <= tcnt - 1;
    end
  end
  wire timer0_sample = tactive && (tcnt == spt);

  // ---- DUT ------------------------------------------------------------------
  wire tx_out, tx_busy, tx_done, rx_done, crc_valid, hft, ovr, ferr, arm_h, arm_f, abort, push_req;
  wire [31:0] rx_hold, crc_out;
  wire line_out, stuff_err;
  wire stuff_insert, stuff_bit, tx_prev_stuff, tx_ev_any, tx_ev_auto, tx_ev_term, tx_next_out, tx_next_auto;
  wire tx_frame_start, tx_chain_load, tx_chain_xfer, tx_hold_full, sof_sync;
  wire rx_pin_raw, rx_strobe_raw, rx_idle, rx_data, rx_strobe, rx_manch_mode, rx_abort;
  reg ext_en = 0, ext_lvl = 0;      // testbench-driven RX pin (overrides the TX loopback)
  reg loop_inv = 0;                 // invert the TX->RX loopback (IrDA: TX active high, RX active low)
  reg tx_busy_force = 0;
  wire [7:0] uio_in = {6'h3F, ext_en ? ext_lvl : (line_out ^ loop_inv), 1'b1};

  sbb01_shift dut(.clk(clk),.rst_n(rst_n),.shift_dir(1'b0),.shift_en(1'b0),.shift_amt(5'd0),
    .shift_load(shift_load),.crc_en(1'b0),.crc_reset(1'b0),.can_crc_reset(1'b0),.rx_fifo_push_ucode(rx_fifo_push),
    .timer0_strobe(tzero),.timer1_strobe(timer0_sample),.sync_uio_in(uio_in),
    .timer1_arm_half_bit(arm_h),.timer1_arm_full_bit(arm_f),.timer1_abort_halt(abort),
    .tx_fifo_head(tx_fifo_head),.rx_holding_data(rx_hold),.rx_fifo_push_req(push_req),
    .csr_crc_poly_b0(poly0),.csr_crc_poly_b1(8'h00),.csr_crc_poly_b2(8'h00),.csr_crc_poly_b3(8'h00),
    .csr_crc_config(crc_cfg),.csr_crc_seed_b0(8'h00),.csr_crc_seed_b1(8'h00),.csr_crc_seed_b2(8'h00),.csr_crc_seed_b3(8'h00),
    .csr_crc_expect_b0(8'h00),.csr_crc_expect_b1(8'h00),.csr_crc_expect_b2(8'h00),.csr_crc_expect_b3(8'h00),
    .csr_tx_frame_len(tx_len),.csr_rx_frame_len(rx_len),.csr_tx_shifter_ctrl(txc),.csr_rx_shifter_ctrl(rxc),
    .csr_shift_clk_pin(3'd0),.csr_shift_clk_edge(1'b0),.csr_deser_in_pin(3'd1),.csr_error_clear(errclr),
    .csr_hft_hash_lo(8'h00),.csr_hft_hash_hi(8'h00),.csr_hft_cfg(8'h00),
    .tx_serial_out(tx_out),.tx_frame_busy(tx_busy),.tx_frame_done(tx_done),.rx_frame_done(rx_done),
    .crc_valid(crc_valid),.hft_symbol_match(hft),.rx_overrun(ovr),.rx_framing_err(ferr),.crc_out(crc_out),
    .stuff_insert(stuff_insert),.stuff_bit(stuff_bit),.tx_prev_stuff(tx_prev_stuff),
    .tx_ev_any(tx_ev_any),.tx_ev_auto(tx_ev_auto),.tx_ev_term(tx_ev_term),.tx_next_out(tx_next_out),.tx_next_auto(tx_next_auto),
    .tx_frame_start(tx_frame_start),.tx_chain_load(tx_chain_load),.tx_chain_xfer(tx_chain_xfer),.tx_hold_full(tx_hold_full),
    .rx_data_in(rx_data),.rx_strobe_in(rx_strobe),.rx_manch_mode(rx_manch_mode),.rx_stream(stuff_cfg[7]),.rx_abort(rx_abort),
    .rx_pin_raw(rx_pin_raw),.rx_strobe_raw(rx_strobe_raw),.rx_idle(rx_idle));

  sbb02_line u_sbb02(.clk(clk),.rst_n(rst_n),
    .csr_line_mod_config(mod_cfg),.csr_stuffer_config(stuff_cfg),.csr_timer1_reload(t1_lo),
    .csr_error_clear(errclr),
    .ucode_line_mod_en(ucode_line_mod_en),.ucode_stuff_en(ucode_stuff_en),
    .ucode_stuff_err_clr(ucode_stuff_err_clr),.ucode_shift_load(tx_frame_start),
    .tx_chain_load(tx_chain_load),.tx_chain_xfer(tx_chain_xfer),
    .tx_ev_any(tx_ev_any),.tx_ev_auto(tx_ev_auto),.tx_ev_term(tx_ev_term),.tx_next_out(tx_next_out),.tx_next_auto(tx_next_auto),
    .tx_serial_out(tx_out),.tx_frame_busy(tx_busy),.timer0_sample_strobe(timer0_sample),
    .stuff_insert(stuff_insert),.stuff_bit(stuff_bit),.tx_prev_stuff(tx_prev_stuff),.line_coder_out(line_out),
    .rx_pin(rx_pin_raw),.rx_strobe_raw(rx_strobe_raw),.rx_idle(rx_idle),
    .rx_data(rx_data),.rx_strobe(rx_strobe),.rx_manch_mode(rx_manch_mode),.rx_abort(rx_abort),
    .stuff_err(stuff_err),.sof_sync(sof_sync),
    .csr_can_ctrl(8'h00),.timer1_cnt(16'h0),.crc_ok(1'b0),.can_status(),.arb_lost(1'b0),.tx_mon(1'b1),.csr_timer_sample_pt(8'd0),.can_arm_sel(),.can_arm_val(),.can_tec(),.can_rec(),.can_crc_reset(),.can_drive(),
    .csr_sync_ctrl(6'h00),.csr_sync_pat(16'h0000),.sync_hit(),.sync_locked());

  // ---- helpers ---------------------------------------------------------------
  integer errors = 0;
  task check(input cond, input string msg);
    begin if (!cond) begin errors = errors + 1; $display("  FAIL: %0s", msg); end
          else $display("  ok:   %0s", msg); end
  endtask
  task cyc; begin @(posedge clk); #1; end endtask

  integer crc_steps;
  always @(posedge clk) if (dut.eff_crc_en) crc_steps <= crc_steps + 1;

  // Wire recorder: wr[k] = line level k cycles after the load cycle
  reg wr [0:1023];
  integer wr_n;
  reg recording = 0;
  always @(posedge clk) if (recording && wr_n < 1024) begin wr[wr_n] <= line_out; wr_n <= wr_n + 1; end

  // Expected logical (post-stuff) bit stream
  reg exp_bit [0:127]; integer exp_n; reg mrpol = 0;   // mrpol: USB-style rule counts zeros
  task model_stuff(input [31:0] data, input integer len, input integer n, input usb, input en);
    integer i, run; reg val, b; reg started;
    begin
      exp_n = 0; run = 0; val = 1; started = 0;
      for (i = 0; i < len; i = i + 1) begin
        b = data[i];
        if (en && n > 0 && started && run == n) begin
          exp_bit[exp_n] = ~val; exp_n = exp_n + 1;
          val = ~val; run = (usb || n == 1) ? 0 : 1;
        end
        exp_bit[exp_n] = b; exp_n = exp_n + 1;
        if (usb) run = (b ^ mrpol) ? run + 1 : 0;
        else     run = (started && b == val) ? run + 1 : 1;
        val = b; started = 1;
      end
      // a final run that reaches N is stuffed as well (the stuffer runs before the frame ends)
      if (en && n > 0 && run == n) begin exp_bit[exp_n] = ~val; exp_n = exp_n + 1; end
    end
  endtask

  // Send one frame: returns after the RX had time to finish. mode: 0 NRZ, 1 NRZI, 2 Manchester
  reg [31:0] rx_got; reg rx_got_valid;
  task send_frame(input [31:0] data, input integer len, input integer rlen, input integer settle_bits);
    integer i;
    begin
      tx_fifo_head = data; tx_len = len[4:0]; rx_len = rlen[4:0];
      crc_steps = 0; wr_n = 0; recording = 1;
      // start Timer 0 and load the serializer in the same cycle (microcode: TIMER_START + SHIFT_LOAD)
      tstart = 1; shift_load = 1; cyc; tstart = 0; shift_load = 0;
      i = 0;
      while (tx_busy && i < 100000) begin cyc; i = i + 1; end
      tstop = 1; cyc; tstop = 0;                 // microcode halts Timer 0 after the frame
      repeat (settle_bits * tper + 6) cyc;
      recording = 0;
      rx_got = rx_hold; rx_got_valid = rx_done;
      $display("    [frame] data=%h len=%0d rx=%h done=%b err=%b", data, len, rx_hold, rx_done, stuff_err);
    end
  endtask
  // Drive a Manchester frame on the RX pin directly (IEEE polarity: 1 = low-to-high).
  // idle is the level the line returns to after the frame.
  task send_ext(input [31:0] data, input integer len, input integer t, input idle);
    integer i; reg b;
    begin
      for (i = 0; i < len; i = i + 1) begin
        b = data[i];
        ext_lvl = ~b;  repeat (t/2) cyc;
        ext_lvl = b;   repeat (t - t/2) cyc;
      end
      ext_lvl = idle;
      repeat (4 * t) cyc;
    end
  endtask
  task drain; begin rx_fifo_push = 1; cyc; rx_fifo_push = 0; cyc; end endtask
  task clr_err; begin ucode_stuff_err_clr = 1; cyc; ucode_stuff_err_clr = 0; cyc; end endtask

  // Wire waveform check against the model. Bit i (logical, post-stuff) starts at
  // load+2+i*T (bit 0 at load+1); levels are sampled mid-bit (NRZ/NRZI) or in
  // each half (Manchester).
  task check_wire(input integer mode, input pol, input string tag);
    integer i, base, lvl_e; reg lvl, e1, e2; reg okw; integer bad;
    begin
      lvl = 1; bad = 0;
      for (i = 0; i < exp_n; i = i + 1) begin
        base = (i == 0) ? 1 : 2 + i * tper;   // index into wr[] (wr[0] = cycle of the load edge)
        if (mode == 0) begin
          if (wr[base + tper/2] !== exp_bit[i]) bad = bad + 1;
        end else if (mode == 1) begin
          if (!exp_bit[i]) lvl = ~lvl;
          if (wr[base + tper/2] !== lvl) bad = bad + 1;
        end else begin
          e1 = ~(exp_bit[i] ^ pol); e2 = exp_bit[i] ^ pol;
          if (wr[base + tper/4] !== ~e2 || wr[base + (3*tper)/4] !== e2) bad = bad + 1;
          // exact half boundary: first half low/high for exactly T/2 cycles
        end
      end
      check(bad == 0, {tag, ": wire waveform matches model"});
    end
  endtask

  // IrDA: count pulse clocks in each bit window (bit 0 is one clock long, skipped).
  task check_irda(input pol, input integer plen, input string tag);
    integer i, j, base, cnt, bad, idle_bad;
    begin
      bad = 0; idle_bad = 0;
      for (i = 1; i < exp_n; i = i + 1) begin
        base = 2 + i * tper; cnt = 0;
        for (j = 0; j < tper; j = j + 1) if (wr[base + j] === ~pol) cnt = cnt + 1;
        if (cnt != (exp_bit[i] ? 0 : plen)) begin
          bad = bad + 1;
          if (bad < 4) $display("    bit %0d (=%b): %0d pulse clocks, want %0d", i, exp_bit[i], cnt, exp_bit[i] ? 0 : plen);
        end
        for (j = 0; j < plen; j = j + 1) if (!exp_bit[i] && wr[base + j] !== ~pol) bad = bad + 1;
      end
      for (j = 2 + exp_n * tper + 2; j < wr_n; j = j + 1) if (wr[j] !== pol) idle_bad = idle_bad + 1;
      check(bad == 0, {tag, ": one pulse of the programmed length per 0 bit, at the start of the bit"});
      check(idle_bad == 0, {tag, ": line rests at the LED-off level after the frame"});
    end
  endtask

  integer k; reg [31:0] d; integer nstuff;
  initial begin
    crc_steps = 0; wr_n = 0;
    repeat (3) cyc; rst_n = 1; cyc;

    // ========================================================================
    $display("[NRZ] LINE_MOD off, stuffing off: wire == tx_serial_out");
    tper = 8; spt = 3;
    ucode_line_mod_en = 0; ucode_stuff_en = 0; mod_cfg = 8'h00; stuff_cfg = 8'h00;
    send_frame(32'h0000_A5C3, 16, 16, 3);
    model_stuff(32'h0000_A5C3, 16, 5, 0, 0);
    check_wire(0, 0, "NRZ");
    check(rx_got_valid && rx_got[15:0] == 16'hA5C3, "NRZ loopback data intact");
    check(crc_steps == 16, "NRZ CRC stepped once per data bit");
    drain;

    // ========================================================================
    $display("[STUFF-CAN] N=5, any-identical rule, NRZ");
    stuff_cfg = 8'h15; ucode_stuff_en = 1;      // [4]=en, N=5, rule 0
    for (k = 0; k < 4; k = k + 1) begin
      case (k)
        0: d = 32'h0000_FFF0;   // long runs of 1 then 0
        1: d = 32'h0000_0000;   // all zeros
        2: d = 32'h0000_FFFF;   // all ones
        default: d = 32'h0000_C7E3;
      endcase
      send_frame(d, 16, 16, 6);
      model_stuff(d, 16, 5, 0, 1);
      nstuff = exp_n - 16;
      check_wire(0, 0, "CAN NRZ");
      check(nstuff > 0 || k == 3, "CAN stream contains stuff bits");
      check(rx_got_valid && rx_got[15:0] == d[15:0], "CAN loopback (TX stuff, RX destuff) data intact");
      check(crc_steps == 16, "CAN CRC steps only on data bits, not on stuff bits");
      check(!stuff_err, "no stuff error on a well-formed stream");
      drain;
    end

    // ========================================================================
    $display("[STUFF-CAN] thresholds N = 1, 2, 15");
    clr_err;
    for (k = 0; k < 3; k = k + 1) begin
      stuff_cfg = 8'h10 | ((k == 0) ? 4'd1 : (k == 1) ? 4'd2 : 4'd15);
      d = 32'h0000_F0F0 ^ (k * 32'h0003);
      send_frame(d, 16, 16, 20);
      model_stuff(d, 16, (k == 0) ? 1 : (k == 1) ? 2 : 15, 0, 1);
      check_wire(0, 0, "CAN N sweep");
      check(rx_got_valid && rx_got[15:0] == d[15:0], "CAN N sweep loopback intact");
      check(crc_steps == 16, "CAN N sweep CRC steps");
      drain;
    end

    // ========================================================================
    $display("[STUFF-USB] N=6 ones-only rule + NRZI");
    stuff_cfg = 8'h36; mod_cfg = 8'h01; ucode_line_mod_en = 1; ucode_stuff_en = 1;
    for (k = 0; k < 3; k = k + 1) begin
      case (k)
        0: d = 32'h0000_FFFF;
        1: d = 32'h0000_3F7E;   // 0011_1111_0111_1110
        default: d = 32'h0000_00FF;
      endcase
      send_frame(d, 16, 16, 6);
      model_stuff(d, 16, 6, 1, 1);
      check_wire(1, 0, "USB NRZI");
      check(rx_got_valid && rx_got[15:0] == d[15:0], "USB loopback (stuff+NRZI, decode+destuff) intact");
      check(crc_steps == 16, "USB CRC steps only on data bits");
      drain;
    end

    // ========================================================================
    $display("[NRZI] no stuffing");
    stuff_cfg = 8'h00;
    send_frame(32'h0000_5A3C, 16, 16, 3);
    model_stuff(32'h0000_5A3C, 16, 5, 0, 0);
    check_wire(1, 0, "NRZI");
    check(rx_got_valid && rx_got[15:0] == 16'h5A3C, "NRZI loopback intact");
    drain;

    // ========================================================================
    $display("[LATCH] LINE_MOD_EN / STUFF_EN sampled at SHIFT_LOAD");
    mod_cfg = 8'h01; stuff_cfg = 8'h15; ucode_line_mod_en = 0; ucode_stuff_en = 0;
    send_frame(32'h0000_FFF0, 16, 16, 3);
    model_stuff(32'h0000_FFF0, 16, 5, 0, 0);
    check_wire(0, 0, "ucode bits clear: plain NRZ, no stuffing on TX despite CSR");
    check(exp_n == 16, "unstuffed frame has 16 bits");
    ucode_line_mod_en = 1; ucode_stuff_en = 1; // flipping the bits after the load must not matter
    drain; clr_err;

    // ========================================================================
    $display("[VIOLATION] RX sees N+1 identical bits");
    mod_cfg = 8'h00; stuff_cfg = 8'h15; ucode_line_mod_en = 0; ucode_stuff_en = 0;   // TX raw, RX destuffs
    clr_err;
    send_frame(32'h0000_00FF, 16, 16, 3);
    check(stuff_err, "stuff_err raised on six identical bits (N=5)");
    check(rx_got_valid, "violating bit delivered as data (frame still completes)");
    clr_err;
    check(!stuff_err, "stuff_err cleared by STUFF_ERR_CLR");
    send_frame(32'h0000_00FF, 16, 16, 3);
    check(stuff_err, "stuff_err raised again");
    errclr = 1; cyc; errclr = 0; cyc;
    check(!stuff_err, "stuff_err cleared by CSR_ERROR_CLEAR");
    drain;

    // ========================================================================
    $display("[MANCHESTER] IEEE polarity, T = 8, TX waveform + RX clock recovery");
    tper = 8; spt = 3; t1_lo = 8'd8;
    mod_cfg = 8'h02; stuff_cfg = 8'h00; ucode_line_mod_en = 1; ucode_stuff_en = 0;
    send_frame(32'h0000_A5A5 | 32'h1, 16, 16, 4);
    model_stuff(32'h0000_A5A5 | 32'h1, 16, 5, 0, 0);
    check_wire(2, 0, "Manchester IEEE");
    check(rx_got_valid && rx_got[15:0] == 16'hA5A5, "Manchester loopback intact (T=8)");
    drain;

    $display("[MANCHESTER] inverted polarity");
    mod_cfg = 8'h06;
    send_frame(32'h0000_3C68, 16, 16, 4);   // inverted polarity: first logical bit must be 0 (wire starts low-to-high)
    model_stuff(32'h0000_3C68, 16, 5, 0, 0);
    check_wire(2, 1, "Manchester inverted");
    check(rx_got_valid && rx_got[15:0] == 16'h3C68, "inverted-polarity loopback intact");
    drain;

    $display("[MANCHESTER] IEEE polarity, T = 4 (10BASE-T rate at 40 MHz)");
    tper = 4; spt = 1; t1_lo = 8'd4; mod_cfg = 8'h02;
    send_frame(32'h0000_5B3D, 16, 16, 4);
    model_stuff(32'h0000_5B3D, 16, 5, 0, 0);
    check_wire(2, 0, "Manchester T=4");
    check(rx_got_valid && rx_got[15:0] == 16'h5B3D, "Manchester loopback intact (T=4)");
    drain;

    $display("[MANCHESTER] T = 5 and 6 (odd/even windows)");
    for (k = 5; k <= 6; k = k + 1) begin
      tper = k; spt = k / 2 - 1 + (k % 2); t1_lo = k;
      send_frame(32'h0000_C3A5 | 32'h1, 16, 16, 4);
      check(rx_got_valid && rx_got[15:0] == 16'hC3A5, "Manchester loopback intact at odd/even T");
      drain;
    end

    $display("[MANCHESTER] frame ends early: partial word dropped, next frame OK");
    tper = 8; spt = 3; t1_lo = 8'd8; mod_cfg = 8'h02;
    send_frame(32'h0000_0015, 5, 16, 6);     // 5 bits only, RX expects 16
    check(!rx_got_valid, "partial frame did not complete");
    check(rx_idle, "deserializer returned to idle after sync loss");
    send_frame(32'h0000_9C3B, 16, 16, 4);
    check(rx_got_valid && rx_got[15:0] == 16'h9C3B, "next Manchester frame decodes after the abort");
    drain;

    $display("[MANCHESTER + STUFF] CAN rule on a Manchester stream");
    stuff_cfg = 8'h14; ucode_stuff_en = 1;   // N=4
    send_frame(32'h0000_FF01, 16, 16, 6);
    check(rx_got_valid && rx_got[15:0] == 16'hFF01, "Manchester + destuff loopback intact");
    drain;


    // ========================================================================
    $display("[GENERALIZED] stuffer USB-style rule, inverted run (count zeros, stuff a 1)");
    mod_cfg = 8'h00; ucode_line_mod_en = 0; ucode_stuff_en = 1; mrpol = 1;
    stuff_cfg = 8'h76;                       // [6]=1 zeros, [5]=1 USB-style, [4]=en, N=6
    tper = 8; spt = 3;
    for (k = 0; k < 3; k = k + 1) begin
      case (k)
        0: d = 32'h0000_0000;
        1: d = 32'h0000_C081;
        default: d = 32'h0000_FF00;
      endcase
      send_frame(d, 16, 16, 6);
      model_stuff(d, 16, 6, 1, 1);
      check_wire(0, 0, "inverted-run rule NRZ");
      check(rx_got_valid && rx_got[15:0] == d[15:0], "inverted-run rule loopback intact");
      check(crc_steps == 16, "inverted-run rule CRC steps only on data bits");
      check(!stuff_err, "no stuff error on a well-formed inverted-run stream");
      drain;
    end
    mrpol = 0;

    // ========================================================================
    $display("[GENERALIZED] Manchester bit period above 255 clocks (wM-Bus S: 32.768 kcps at 50 MHz)");
    stuff_cfg = 8'h00; mod_cfg = 8'h02; ucode_line_mod_en = 1; ucode_stuff_en = 0;
    for (k = 0; k < 3; k = k + 1) begin
      tper = (k == 0) ? 256 : (k == 1) ? 300 : 3052;
      spt = tper / 2 - 1; t1_lo = tper;
      send_frame(32'h0000_6CA5 | 32'h1, 16, 16, 4);
      check(rx_got_valid && rx_got[15:0] == 16'h6CA5, "Manchester loopback intact at T > 255");
      drain;
    end
    tper = 8; spt = 3; t1_lo = 16'd8;

    // ========================================================================
    $display("[GENERALIZED] Manchester RX lock on rising edge (idle-low line, frame starts with a 0)");
    mod_cfg = 8'h0A;                         // Manchester, lock on the rising edge
    ext_en = 1; ext_lvl = 0; repeat (20) cyc;
    send_ext(32'h0000_5A36, 16, 8, 1'b0);          // first logical bit = 0 -> first half high
    check(rx_done && rx_hold[15:0] == 16'h5A36, "rising-lock Manchester frame decoded");
    drain;
    $display("[GENERALIZED] default falling lock still ignores an idle-low line start");
    mod_cfg = 8'h02;
    ext_lvl = 1; repeat (20) cyc;            // idle high
    send_ext(32'h0000_A5A5 | 32'h1, 16, 8, 1'b1);  // first bit 1 -> low first half (falling start edge)
    check(rx_done && rx_hold[15:0] == 16'hA5A5, "falling-lock Manchester frame decoded");
    drain;
    ext_en = 0;


    // ========================================================================
    $display("[IrDA] SIR pulses: TX waveform (active high), loopback decode");
    stuff_cfg = 8'h00; ucode_line_mod_en = 1; ucode_stuff_en = 0;
    tper = 32; spt = 32 - 1 - 6;             // 3/16 of 32 = 6-clock pulses
    mod_cfg = 8'h03; #1;                     // IrDA, TX active high
    check(line_out === 1'b0, "IrDA mode idles at the LED-off level before any frame");
    loop_inv = 1;                            // transceiver: RX pulses active low
    for (k = 0; k < 3; k = k + 1) begin
      d = (k == 0) ? 32'h0000_A5C3 : (k == 1) ? 32'h0000_0000 : 32'h0000_FFFE;
      send_frame(d, 16, 16, 3);
      model_stuff(d, 16, 5, 0, 0);
      check_irda(1'b0, 6, "IrDA active high");
      check(rx_got_valid && rx_got[15:0] == d[15:0], "IrDA loopback: pulses decoded to the sent word");
      drain;
    end
    $display("[IrDA] TX active low (polarity bit), direct loopback");
    mod_cfg = 8'h07; loop_inv = 0;
    d = 32'h0000_3C5A;
    send_frame(d, 16, 16, 3);
    model_stuff(d, 16, 5, 0, 0);
    check_irda(1'b1, 6, "IrDA active low");
    check(rx_got_valid && rx_got[15:0] == d[15:0], "IrDA active-low loopback intact");
    drain;
    $display("[IrDA] echo gate: RX ignores pulses while TX is busy");
    mod_cfg = 8'h0F;                         // IrDA, TX active low, echo gate on
    send_frame(32'h0000_0000, 16, 16, 3);
    check(rx_got_valid && rx_got[15:0] == 16'hFFFF, "echo gate: own all-zero frame not seen by RX (reads as ones)");
    drain;
    loop_inv = 0; tper = 8; spt = 3; mod_cfg = 8'h00;

    // ========================================================================
    if (errors == 0) $display("REGRESS PASS: tb_sbb02_line");
    else             $display("REGRESS FAIL: tb_sbb02_line (%0d errors)", errors);
    $finish;
  end

  initial begin #50000000; $display("REGRESS FAIL: tb_sbb02_line (timeout)"); $finish; end
endmodule
