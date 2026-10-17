// ============================================================================
// File: sim/regress/tb_sbb04_io.sv
// Description: Self-checking unit bench for SBB-04 (rtl/sbb04_io/sbb04_io.sv)
//   1. Synchronizer latency, 2 and 3 stages
//   2. Glitch filter: clean-edge latency 2+N and rejection of pulses < N,
//      for N = 2, 4, 8, both edges
//   3. Microcode pin latch commands: hold / release / drive 0 / drive 1,
//      held across masked (all-zero) words, per channel
//   4. Output and OE sources, open drain, fixed output, SPI clock in all
//      four CPOL/CPHA modes
//   5. Crossbar mapping and channel priority on a shared pin
//   6. CAN arbitration: no false trip for every sync/filter setting with
//      the sample strobe on every cycle (and the naive comparison would trip),
//      trip on a dominant bus during a recessive bit, 1-cycle OE override,
//      sticky until SHIFT_LOAD, gated by enable and TX frame active
//   7. Pad registers: uio_out / uio_oe follow the crossbar output one cycle
//      later; reset state uio[0] driven high, other pads inputs
//   Tests 2-6 check the crossbar output (dut.pin_out / pin_oe) directly; the
//   CAN bus model of test 6 runs through the real (registered) pads.
// ============================================================================
`timescale 1ns/1ps
`default_nettype none

module tb_sbb04_io;
  reg clk = 1'b0;
  always #5 clk = ~clk;

  reg        rst_n = 1'b0;
  reg        core_rst_n = 1'b0;
  reg  [7:0] pad_drive;                     // tb drive of the pads (pins not driven by the DUT)
  wire [7:0] uio_in;
  wire [7:0] uio_out, uio_oe, pins_in;
  // Channel/crossbar logic is checked before the pad registers; test 7 checks
  // that the pads follow it one cycle later.
  wire [7:0] pout = dut.pin_out, poe = dut.pin_oe;
  reg        sync3 = 1'b0;
  reg  [1:0] gcfg = 2'b00;
  reg  [11:0] out_src, oe_src, xbar;
  reg  [3:0] arb_ctrl = 4'b0000;
  wire       bit_monitor_err;
  reg  [1:0] spi_mode = 2'b00;
  reg        last = 1'b0;
  reg  [2:0] deser_pin = 3'd1;
  reg  [3:0] u_out = 4'h0, u_oe = 4'h0;
  reg        u_shift_load = 1'b0, u_t0_start = 1'b0;
  reg        tx_bit = 1'b1, lc_bit = 1'b0, busy = 1'b0, t0_strobe = 1'b0, glitch = 1'b0, sample = 1'b0;
  wire       arb_lost;

  // CAN bus model (transceiver on the arbitration test): the bus is dominant
  // (0) if we drive 0 on pin 0 or another node pulls it; pin 1 reads the bus.
  reg        can_mode = 1'b0;
  reg        other_dominant = 1'b0;
  wire       bus = (uio_oe[0] ? uio_out[0] : 1'b1) & ~other_dominant;
  assign uio_in = can_mode ? {pad_drive[7:2], bus, pad_drive[0]} : pad_drive;

  sbb04_io dut (
      .clk(clk), .rst_n(rst_n), .core_rst_n(core_rst_n),
      .uio_in(uio_in), .uio_out(uio_out), .uio_oe(uio_oe), .pins_in(pins_in),
      .csr_io_sync_stages(sync3), .csr_io_glitch_cfg(gcfg),
      .csr_out_src(out_src), .csr_oe_src(oe_src), .csr_xbar(xbar),
      .csr_io_arb_ctrl(arb_ctrl), .csr_io_spi_mode(spi_mode), .csr_deser_in_pin(deser_pin),
      .ucode_pin_out(u_out), .ucode_pin_oe(u_oe),
      .ucode_shift_load(u_shift_load), .ucode_timer0_start(u_t0_start),
      .tx_serial_out(tx_bit), .line_coder_out(lc_bit), .tx_frame_busy(busy), .tx_last_bit(last),
      .timer0_strobe(t0_strobe), .glitch_pulse(glitch), .timer0_sample_strobe(sample), .can_drive(1'b0),
      .arb_lost(arb_lost), .bit_monitor_err(bit_monitor_err), .tx_mon());

  integer fails = 0, checks = 0;
  task check(input cond, input [8*96-1:0] msg);
    begin
      checks = checks + 1;
      if (!cond) begin fails = fails + 1; $display("FAIL tb_sbb04_io: %0s (t=%0t)", msg, $time); end
    end
  endtask
  task tick; begin @(posedge clk); #1; end endtask
  task ticks(input integer n); integer i; begin for (i = 0; i < n; i = i + 1) tick; end endtask

  function [11:0] per_ch(input [2:0] c3, input [2:0] c2, input [2:0] c1, input [2:0] c0);
    per_ch = {c3, c2, c1, c0};
  endfunction

  // cycles from a pad edge (applied just after a clk edge) until pins_in follows
  task edge_latency(input integer pin, input val, output integer lat);
    integer n;
    begin
      pad_drive[pin] = val; n = 0;
      while (pins_in[pin] !== val && n < 40) begin tick; n = n + 1; end
      lat = n;
    end
  endtask

  integer lat, i, n, w, s, g, nfilt, stg, naive, k;
  reg [7:0] po_prev, pe_prev;
  reg saw;

  initial begin
    pad_drive = 8'hFF;
    out_src = per_ch(3'd0, 3'd0, 3'd0, 3'd1);
    oe_src  = per_ch(3'd1, 3'd1, 3'd1, 3'd4);
    xbar    = per_ch(3'd3, 3'd2, 3'd1, 3'd0);
    ticks(3);
    check(uio_oe == 8'h01 && uio_out == 8'h01, "pads in reset: uio[0] driven high, others inputs");
    rst_n = 1'b1; core_rst_n = 1'b1; ticks(20);

    // ---------------------------------------------------------------- 1
    for (s = 0; s < 2; s = s + 1) begin
      sync3 = s[0]; gcfg = 2'b00; ticks(5);
      edge_latency(3, 1'b0, lat);
      check(lat == 2 + s, "sync falling-edge latency");
      edge_latency(3, 1'b1, lat);
      check(lat == 2 + s, "sync rising-edge latency");
    end
    $display("  1 sync: 2-stage and 3-stage latency ok");

    // ---------------------------------------------------------------- 2
    sync3 = 1'b0;
    for (g = 1; g < 4; g = g + 1) begin
      gcfg = g[1:0]; nfilt = (g == 1) ? 2 : (g == 2) ? 4 : 8;
      pad_drive[4] = 1'b1; ticks(20);
      edge_latency(4, 1'b0, lat);  check(lat == 2 + nfilt, "filter clean falling edge latency 2+N");
      ticks(12);
      edge_latency(4, 1'b1, lat);  check(lat == 2 + nfilt, "filter clean rising edge latency 2+N");
      ticks(12);
      // pulses shorter than N never pass, in both polarities
      for (w = 1; w < nfilt; w = w + 1) begin
        pad_drive[4] = 1'b0; ticks(w); pad_drive[4] = 1'b1;
        saw = 1'b0; for (i = 0; i < 20; i = i + 1) begin tick; if (pins_in[4] !== 1'b1) saw = 1'b1; end
        check(!saw, "filter passed a low pulse shorter than N");
      end
      pad_drive[4] = 1'b0; ticks(20);
      for (w = 1; w < nfilt; w = w + 1) begin
        pad_drive[4] = 1'b1; ticks(w); pad_drive[4] = 1'b0;
        saw = 1'b0; for (i = 0; i < 20; i = i + 1) begin tick; if (pins_in[4] !== 1'b0) saw = 1'b1; end
        check(!saw, "filter passed a high pulse shorter than N");
      end
      // a pulse of exactly N passes
      pad_drive[4] = 1'b1; ticks(nfilt); pad_drive[4] = 1'b0;
      saw = 1'b0; for (i = 0; i < 20; i = i + 1) begin tick; if (pins_in[4] === 1'b1) saw = 1'b1; end
      check(saw, "filter blocked a pulse of length N");
      pad_drive[4] = 1'b1; ticks(20);
    end
    gcfg = 2'b00; ticks(5);
    $display("  2 glitch filter: latency 2+N, pulses < N rejected, N = 2/4/8");

    // ---------------------------------------------------------------- 3
    out_src = per_ch(3'd0, 3'd0, 3'd0, 3'd0);
    oe_src  = per_ch(3'd0, 3'd0, 3'd0, 3'd0);
    xbar    = per_ch(3'd7, 3'd6, 3'd5, 3'd4);
    tick;
    check(poe == 8'h00, "pin latch resets released");
    u_oe = 4'b0011; u_out = 4'b0001; tick;       // ch0 drive 1, ch1 drive 0
    u_oe = 4'b0000; u_out = 4'b0000;             // following words: hold (all zero, as when masked)
    check(poe == 8'b0011_0000 && pout[4] == 1'b1 && pout[5] == 1'b0, "drive commands take effect next cycle");
    ticks(10);
    check(poe == 8'b0011_0000 && pout[4] == 1'b1 && pout[5] == 1'b0, "pin state held across zero words");
    u_oe = 4'b0100; u_out = 4'b1101; tick;       // ch0 release, ch1 hold, ch2 drive 1, ch3 release
    u_oe = 4'b0000; u_out = 4'b0000;
    check(poe[4] == 1'b0 && poe[5] == 1'b1 && pout[5] == 1'b0 && poe[6] == 1'b1 && pout[6] == 1'b1 && poe[7] == 1'b0,
          "release / hold / drive per channel");
    core_rst_n = 1'b0; tick; core_rst_n = 1'b1;
    check(poe == 8'h00, "core reset releases the pin latch");
    $display("  3 pin latch: hold / release / drive 0 / drive 1, held across NOP words");

    // ---------------------------------------------------------------- 4
    xbar = per_ch(3'd3, 3'd2, 3'd1, 3'd0);
    oe_src = per_ch(3'd4, 3'd4, 3'd4, 3'd4);
    out_src = per_ch(3'd4, 3'd3, 3'd2, 3'd1);    // glitch, timer clock, line coder, TX
    tx_bit = 1'b0; lc_bit = 1'b1; glitch = 1'b1; #1;
    check(pout[3:0] == 4'b1_0_1_0 && poe[3:0] == 4'hF, "output sources 1/2/4 and fixed output");
    tx_bit = 1'b1; lc_bit = 1'b0; glitch = 1'b0; #1;
    check(pout[0] == 1'b1 && pout[1] == 1'b0 && pout[3] == 1'b0, "output sources follow");
    t0_strobe = 1'b1; tick; t0_strobe = 1'b0;
    check(pout[2] == 1'b1, "timer clock toggles on a Timer 0 strobe");
    t0_strobe = 1'b1; tick; t0_strobe = 1'b0;
    check(pout[2] == 1'b0, "timer clock toggles back");
    t0_strobe = 1'b1; tick; t0_strobe = 1'b0; u_t0_start = 1'b1; tick; u_t0_start = 1'b0;
    check(pout[2] == 1'b0, "Timer 0 start returns the timer clock to 0");
    out_src = per_ch(3'd4, 3'd5, 3'd2, 3'd1);    // ch2 = SPI clock
    busy = 1'b0; sample = 1'b1; tick; sample = 1'b0;
    check(pout[2] == 1'b0, "SPI clock stays low outside a TX frame");
    busy = 1'b1; #1;
    check(pout[2] == 1'b0, "SPI clock low at frame start");
    sample = 1'b1; tick; sample = 1'b0;
    check(pout[2] == 1'b1, "SPI clock rises at the sample point");
    ticks(3);
    check(pout[2] == 1'b1, "SPI clock held high until the Timer 0 strobe");
    t0_strobe = 1'b1; tick; t0_strobe = 1'b0;
    check(pout[2] == 1'b0, "SPI clock falls at the Timer 0 strobe");
    sample = 1'b1; tick; sample = 1'b0; busy = 1'b0; tick;
    check(pout[2] == 1'b0, "SPI clock returns low when the frame ends");
    busy = 1'b1; sample = 1'b1; tick; sample = 1'b0; u_t0_start = 1'b1; tick; u_t0_start = 1'b0;
    check(pout[2] == 1'b0, "Timer 0 start returns the SPI clock to 0");
    sample = 1'b1; t0_strobe = 1'b1; tick; sample = 1'b0; t0_strobe = 1'b0;
    check(pout[2] == 1'b0, "Timer 0 strobe wins over a coincident sample point");
    busy = 1'b0; tick;
    spi_mode = 2'b01; #1;                         // CPHA 1
    check(pout[2] == 1'b0, "SPI CPHA 1 idles low");
    u_shift_load = 1'b1; tick; u_shift_load = 1'b0; busy = 1'b1; #1;
    check(pout[2] == 1'b1, "SPI CPHA 1 rises with the first bit (SHIFT_LOAD)");
    sample = 1'b1; tick; sample = 1'b0;
    check(pout[2] == 1'b0, "SPI CPHA 1 falls at the sample point");
    t0_strobe = 1'b1; tick; t0_strobe = 1'b0;
    check(pout[2] == 1'b1, "SPI CPHA 1 rises at the next bit");
    sample = 1'b1; tick; sample = 1'b0; last = 1'b1;
    t0_strobe = 1'b1; tick; t0_strobe = 1'b0; busy = 1'b0; last = 1'b0; #1;
    check(pout[2] == 1'b0, "SPI CPHA 1 has no edge at the end of the frame");
    tick;
    check(pout[2] == 1'b0, "SPI CPHA 1 low after the frame");
    spi_mode = 2'b10; #1;                         // CPOL 1, CPHA 0 (mode 2)
    check(pout[2] == 1'b1, "SPI CPOL 1 idles high");
    busy = 1'b1; sample = 1'b1; tick; sample = 1'b0;
    check(pout[2] == 1'b0, "SPI mode 2 falls at the sample point");
    t0_strobe = 1'b1; tick; t0_strobe = 1'b0;
    check(pout[2] == 1'b1, "SPI mode 2 rises at the bit change");
    busy = 1'b0; tick; spi_mode = 2'b11; #1;       // mode 3
    check(pout[2] == 1'b1, "SPI mode 3 idles high");
    u_shift_load = 1'b1; tick; u_shift_load = 1'b0; busy = 1'b1; #1;
    check(pout[2] == 1'b0, "SPI mode 3 falls with the first bit");
    sample = 1'b1; tick; sample = 1'b0;
    check(pout[2] == 1'b1, "SPI mode 3 rises at the sample point");
    busy = 1'b0; tick; spi_mode = 2'b00;
    out_src = per_ch(3'd7, 3'd6, 3'd6, 3'd1); #1;
    check(pout[3:1] == 3'b000, "reserved output sources read 0");
    out_src = per_ch(3'd1, 3'd1, 3'd1, 3'd1);
    oe_src  = per_ch(3'd3, 3'd2, 3'd1, 3'd0);    // ch0 latch(released), ch1 fixed input, ch2 TX active, ch3 open drain
    tx_bit = 1'b1; busy = 1'b0; #1;
    check(poe[3:0] == 4'b0000, "open drain releases a 1; TX-active off; fixed input; latch released");
    tx_bit = 1'b0; busy = 1'b1; #1;
    check(poe[3:0] == 4'b1100 && pout[3] == 1'b0 && pout[2] == 1'b0, "open drain drives a 0 low; TX-active on");
    tx_bit = 1'b1; #1;
    check(poe[3] == 1'b0 && pout[3] == 1'b0 && poe[2] == 1'b1 && pout[2] == 1'b1, "open drain never drives high");
    oe_src = per_ch(3'd7, 3'd6, 3'd5, 3'd1); #1;
    check(poe[3:0] == 4'b0000, "reserved OE sources are inputs");
    busy = 1'b0;
    $display("  4 sources: pin latch, TX, line coder, timer clock, glitch, SPI clock; OE latch/input/TX-active/open-drain/fixed");

    // ---------------------------------------------------------------- 5
    out_src = per_ch(3'd0, 3'd0, 3'd0, 3'd0);
    oe_src  = per_ch(3'd4, 3'd4, 3'd4, 3'd4);
    u_oe = 4'hF; u_out = 4'b0101; tick; u_oe = 4'h0; u_out = 4'h0;
    xbar = per_ch(3'd4, 3'd5, 3'd6, 3'd7); #1;
    check(poe == 8'hF0 && pout[7:4] == 4'b1010, "crossbar maps ch0..3 to pins 7..4");
    xbar = per_ch(3'd0, 3'd2, 3'd2, 3'd3); #1;    // ch1 and ch2 both on pin 2
    check(poe == 8'b0000_1101 && pout[2] == 1'b0, "shared pin: lower channel (ch1) wins");
    oe_src = per_ch(3'd4, 3'd4, 3'd1, 3'd4); #1;   // ch1 not driving
    check(poe[2] == 1'b1 && pout[2] == 1'b1, "shared pin: ch2 drives when ch1 does not");
    oe_src = per_ch(3'd1, 3'd1, 3'd1, 3'd1); #1;
    check(poe == 8'h00 && pout == 8'h00, "no channel driving: all pins are inputs");
    $display("  5 crossbar: mapping, channel priority on a shared pin, undriven pins are inputs");

    // ---------------------------------------------------------------- 6
    // CAN: ch0 = TX serializer, fixed output, pin 0 (transceiver TXD); RX = pin 1.
    out_src = per_ch(3'd0, 3'd0, 3'd0, 3'd1);
    oe_src  = per_ch(3'd1, 3'd1, 3'd1, 3'd4);
    xbar    = per_ch(3'd3, 3'd2, 3'd1, 3'd0);
    deser_pin = 3'd1; can_mode = 1'b1; pad_drive = 8'hFF;
    arb_ctrl = 3'b001;                           // enable, channel 0
    for (s = 0; s < 2; s = s + 1)
      for (g = 0; g < 4; g = g + 1) begin
        sync3 = s[0]; gcfg = g[1:0]; tx_bit = 1'b1; busy = 1'b1; ticks(30);
        u_shift_load = 1'b1; tick; u_shift_load = 1'b0;
        naive = 0; sample = 1'b1;                 // sample strobe on every cycle
        for (k = 0; k < 12; k = k + 1) begin
          tx_bit = ($random & 1);                  // 20-cycle bits of random data
          for (i = 0; i < 20; i = i + 1) begin
            tick;
            if (tx_bit !== pins_in[1]) naive = naive + 1;
          end
        end
        sample = 1'b0; tx_bit = 1'b1; ticks(20);
        check(!arb_lost, "false ARB_LOST with the bus following our own TX");
        check(naive > 0, "stimulus too weak: the undelayed comparison never differs");
      end
    $display("  6a arbitration: no false trip for sync 2/3 x filter 0/2/4/8, strobe every cycle");

    sync3 = 1'b0; gcfg = 2'b01;                   // latency 4
    u_shift_load = 1'b1; tick; u_shift_load = 1'b0;
    tx_bit = 1'b1; ticks(20);                     // recessive bit
    other_dominant = 1'b1; ticks(10);             // another node wins
    sample = 1'b1; tick; sample = 1'b0;           // sample point
    check(arb_lost === 1'b1, "ARB_LOST set: recessive sent, dominant seen");
    check(poe[0] === 1'b0, "TX pin forced high-Z the cycle after ARB_LOST");
    other_dominant = 1'b0; ticks(30);
    check(arb_lost === 1'b1 && poe[0] === 1'b0, "ARB_LOST and override are sticky");
    u_shift_load = 1'b1; tick; u_shift_load = 1'b0;
    check(arb_lost === 1'b0 && poe[0] === 1'b1, "SHIFT_LOAD clears ARB_LOST and the override");

    tx_bit = 1'b0; ticks(20); other_dominant = 1'b1; ticks(5);   // dominant sent, dominant seen
    sample = 1'b1; tick; sample = 1'b0; other_dominant = 1'b0;
    check(!arb_lost, "no trip when we send dominant");
    tx_bit = 1'b1; ticks(20);
    busy = 1'b0; other_dominant = 1'b1; ticks(10); sample = 1'b1; tick; sample = 1'b0; other_dominant = 1'b0;
    check(!arb_lost, "no trip outside a TX frame");
    busy = 1'b1; arb_ctrl = 3'b000; other_dominant = 1'b1; ticks(10); sample = 1'b1; tick; sample = 1'b0; other_dominant = 1'b0;
    check(!arb_lost && poe[0] === 1'b1, "no trip with arbitration disabled");
    arb_ctrl = 3'b001; other_dominant = 1'b1; ticks(10); sample = 1'b1; tick; sample = 1'b0; other_dominant = 1'b0;
    check(arb_lost === 1'b1, "trip again once enabled");
    arb_ctrl = 3'b000; tick;
    check(!arb_lost && poe[0] === 1'b1, "disabling arbitration clears ARB_LOST");
    // override hits only the arbitration channel
    out_src = per_ch(3'd0, 3'd1, 3'd0, 3'd1);
    oe_src  = per_ch(3'd1, 3'd4, 3'd1, 3'd4);
    xbar    = per_ch(3'd3, 3'd5, 3'd1, 3'd0);
    arb_ctrl = 3'b101;                            // enable, channel 2 (pin 5)
    u_shift_load = 1'b1; tick; u_shift_load = 1'b0;
    tx_bit = 1'b1; ticks(20); other_dominant = 1'b1; ticks(10); sample = 1'b1; tick; sample = 1'b0; other_dominant = 1'b0;
    check(arb_lost === 1'b1 && poe[5] === 1'b0 && poe[0] === 1'b1, "override applies to the selected channel only");
    busy = 1'b0; can_mode = 1'b0;
    $display("  6b arbitration: trip, 1-cycle override, sticky until SHIFT_LOAD, enable / frame / channel gating");

    // ---------------------------------------------------------------- 7
    n = 0;
    for (i = 0; i < 400; i = i + 1) begin
      out_src = $random; oe_src = $random; xbar = $random; spi_mode = $random;
      tx_bit = $random; lc_bit = $random; busy = $random; glitch = $random; last = $random;
      t0_strobe = $random; sample = $random; u_oe = $random; u_out = $random; #1;
      po_prev = pout; pe_prev = poe;
      tick;
      if (uio_out !== po_prev || uio_oe !== pe_prev) n = n + 1;
    end
    check(n == 0, "pads follow the crossbar output one cycle later");
    u_oe = 4'h0; u_out = 4'h0; busy = 1'b0; t0_strobe = 1'b0; sample = 1'b0; last = 1'b0;
    $display("  7 pads: registered, one cycle after the crossbar, reset to uio[0] high / others inputs");

    // ---------------------------------------------------------------- 8
    // ISA 2.5 Bit-Monitor Modes: Mode 0 (Arbitration) vs Mode 1 (Bit Error)
    out_src = per_ch(3'd0, 3'd0, 3'd0, 3'd1); // ch0 = tx_bit
    oe_src  = per_ch(3'd1, 3'd1, 3'd1, 3'd4); // ch0 = fixed output
    xbar    = per_ch(3'd3, 3'd2, 3'd1, 3'd0); // ch0 -> pin 0
    deser_pin = 3'd1; can_mode = 1'b1; busy = 1'b1;

    // Mode 1: Bit Error (CSR_IO_ARB_CTRL[3] = 1, bit 0 enable, channel 0)
    arb_ctrl = 4'b1001;
    u_shift_load = 1'b1; tick; u_shift_load = 1'b0;
    tx_bit = 1'b1; ticks(15);
    // Mismatch: we drive 1, line is pulled dominant 0 by another node
    other_dominant = 1'b1; ticks(10);
    sample = 1'b1; tick; sample = 1'b0; other_dominant = 1'b0;
    // In mode 1: bit_monitor_err must be asserted, but arb_lost must NOT be asserted, and driver must NOT be released!
    check(bit_monitor_err === 1'b1, "mode 1 asserts bit_monitor_err on mismatch");
    check(arb_lost === 1'b0, "mode 1 does NOT assert arb_lost");
    check(poe[0] === 1'b1, "mode 1 keeps driving (poe[0] remains high)");

    // Clear via shift_load
    u_shift_load = 1'b1; tick; u_shift_load = 1'b0;
    check(bit_monitor_err === 1'b0, "shift_load clears bit_monitor_err");
    busy = 1'b0; can_mode = 1'b0; arb_ctrl = 4'b0000;
    $display("  8 bit-monitor modes: mode 1 bit-error flags mismatch, keeps driving, clears on SHIFT_LOAD");

    if (fails == 0) begin
      $display("tb_sbb04_io: %0d checks passed", checks);
      $display("REGRESS PASS: tb_sbb04_io");
    end else
      $display("tb_sbb04_io: %0d of %0d checks FAILED", fails, checks);
    $finish;
  end
endmodule

`default_nettype wire
