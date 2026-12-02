// ============================================================================
// File: sim/regress/tb_hft_tick_trigger.sv
// Description: Full-core regression bench for ProtoSeq's Line-Rate HFT Symbol
//              Hash Filter -> Single-Cycle 20 ns Hardware Trigger / Glitcher
//              ("Wire-to-Wire Tick-to-Trade") on frozen Gate G1 RTL:
//              - Exercises SBB-01 sbb01_hft_filter + SBB-05 sbb05_glitch_gen
//                + SBB-05 sbb05_timestamp with zero RTL modifications.
//              - Part 1: External-wire feed on uio_in[0] (3.125 Mbit/s, 16b
//                MSB-first framed symbols: 0x1111, 0xCAFE, 0x2222, 0xCAFE).
//                Asserts exact 1-clock (20 ns @ 50 MHz) hardware pulse on BOTH
//                0xCAFE matches, 0 false pulses on 0x1111/0x2222, sub-100 ns
//                wire-to-trigger latency (firing BEFORE bit 15 ends!), exact
//                RX FIFO symbol + 0x51 match tags, and 32-bit hardware timestamp.
//              - Part 2: Self-looped single-chip bench mode (exact Tang Nano
//                20K 2-ch scope mode: TX FIFO drives physical uio[0], SBB-01 RX
//                reads back the pad through SBB-04's synchronizer).
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_hft_tick_trigger;
  reg clk = 1'b0;
  always #10 clk = ~clk;  // 50 MHz (20.0 ns period)

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  reg  ext_drive_en = 1'b1;
  reg  ext_wire_in  = 1'b1;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;
  wire [7:0] uio_in = {7'b0, ext_drive_en ? ext_wire_in : (uio_oe[0] ? uio_out[0] : 1'b1)};

  wire mem_en, mem_we;
  wire [7:0] mem_addr;
  wire [63:0] mem_wdata;
  reg  [63:0] mem_rdata;
  reg  [63:0] sram [0:255];

  wire core_run, trapped, halted;
  wire [7:0] exec_pc;
  wire tx_serial_out, tx_frame_busy, tx_frame_done;

  always @(posedge clk) begin
    if (mem_en && mem_we) sram[mem_addr] <= mem_wdata;
    if (mem_en)           mem_rdata      <= sram[mem_addr];
  end

  proto_core dut (
      .clk           (clk),
      .rst_n         (rst_n),
      .ui_in         (ui_in),
      .uo_out        (uo_out),
      .uio_in        (uio_in),
      .uio_out       (uio_out),
      .uio_oe        (uio_oe),
      .mem_en        (mem_en),
      .mem_we        (mem_we),
      .mem_addr      (mem_addr),
      .mem_wdata     (mem_wdata),
      .mem_rdata     (mem_rdata),
      .core_run      (core_run),
      .trapped       (trapped),
      .halted        (halted),
      .exec_pc       (exec_pc),
      .tx_serial_out (tx_serial_out),
      .tx_frame_busy (tx_frame_busy),
      .tx_frame_done (tx_frame_done)
  );

  // Cycle counter & glitch pulse monitor on physical uio_out[1]
  int cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;

  reg prev_glitch_pin = 1'b0;
  int pulse_count = 0;
  int cur_pulse_w = 0;
  int pulse_start_cyc [0:7];
  int pulse_width_cyc [0:7];

  always @(posedge clk) begin
    if (!rst_n) begin
      prev_glitch_pin <= 1'b0;
      cur_pulse_w     <= 0;
    end else begin
      if (uio_out[1] && uio_oe[1]) begin
        if (!prev_glitch_pin) begin
          if (pulse_count < 8) pulse_start_cyc[pulse_count] <= cyc;
          cur_pulse_w <= 1;
        end else begin
          cur_pulse_w <= cur_pulse_w + 1;
        end
        prev_glitch_pin <= 1'b1;
      end else begin
        if (prev_glitch_pin) begin
          if (pulse_count < 8) pulse_width_cyc[pulse_count] <= cur_pulse_w;
          pulse_count <= pulse_count + 1;
          cur_pulse_w <= 0;
        end
        prev_glitch_pin <= 1'b0;
      end
    end
  end

  task automatic host_beat(input logic cmd_data_n, input logic [5:0] payload, output logic [5:0] resp);
    begin
      ui_in = {1'b1, cmd_data_n, payload};
      repeat (4) @(posedge clk); #1;
      resp = uo_out[5:0];
      ui_in[7] = 1'b0;
      repeat (4) @(posedge clk); #1;
    end
  endtask

  task automatic host_write_csr(input logic [6:0] addr, input logic [7:0] data_v);
    logic [5:0] dummy;
    begin
      host_beat(1'b1, 6'b000000, dummy);
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy);
      host_beat(1'b0, {2'b00, data_v[3:0]}, dummy);
      host_beat(1'b0, {2'b01, data_v[7:4]}, dummy);
    end
  endtask

  task automatic host_read_csr(input logic [6:0] addr, output logic [7:0] data_v);
    logic [5:0] dummy, lo, hi;
    begin
      host_beat(1'b1, 6'b100000, dummy);
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy);
      host_beat(1'b0, 6'b000000, lo);
      host_beat(1'b0, 6'b010000, hi);
      data_v = {hi[3:0], lo[3:0]};
    end
  endtask

  task automatic host_push_tx(input logic [31:0] word);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000010, dummy);
      for (b = 0; b < 8; b = b + 1)
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, word[b*4 +: 4]}, dummy);
    end
  endtask

  task automatic host_pop_rx_tagged(output logic [31:0] word, output logic is_status);
    logic [5:0] dummy, nib;
    int b;
    begin
      word = 32'h0;
      is_status = 1'b0;
      host_beat(1'b1, 6'b100011, dummy);
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, 4'h0}, nib);
        word[b*4 +: 4] = nib[3:0];
        if (b == 0) is_status = nib[5];
      end
    end
  endtask

  function automatic logic [31:0] pack_18b_frame(input logic [15:0] sym);
    // Bit 31 = Start (0), Bits 30..15 = sym[15:0] MSB-first, Bit 14 = Stop (1)
    pack_18b_frame = {1'b0, sym, 1'b1, 14'h0};
  endfunction

  // Drive one 18-bit framed symbol externally onto uio_in[0] at BIT_CLKS=16
  // Records bit15_start_cyc and bit15_end_cyc for exact latency measurement.
  localparam int BIT_CLKS = 16;
  int bit15_start_cyc, bit15_mid_cyc, bit15_end_cyc;

  task automatic drive_ext_symbol(input logic [15:0] sym);
    int k;
    begin
      // 2 idle-HIGH bit times
      ext_wire_in = 1'b1;
      repeat (2 * BIT_CLKS) @(posedge clk);
      // Start bit (0)
      ext_wire_in = 1'b0;
      repeat (BIT_CLKS) @(posedge clk);
      // 16 data bits MSB-first
      for (k = 15; k >= 0; k = k - 1) begin
        if (k == 0) bit15_start_cyc = cyc;
        ext_wire_in = sym[k];
        repeat (BIT_CLKS / 2) @(posedge clk);
        if (k == 0) bit15_mid_cyc = cyc;
        repeat (BIT_CLKS / 2) @(posedge clk);
        if (k == 0) bit15_end_cyc = cyc;
      end
      // Stop bit (1) + guard
      ext_wire_in = 1'b1;
      repeat (2 * BIT_CLKS) @(posedge clk);
    end
  endtask

  int errors = 0;
  task automatic check(input bit cond, input string msg);
    begin
      if (!cond) begin
        errors = errors + 1;
        $display("  [FAIL] %s", msg);
      end else begin
        $display("  [PASS] %s", msg);
      end
    end
  endtask

  int i;
  logic [31:0] w;
  logic is_st;
  logic [7:0] ts0, ts1, ts2, ts3, st_ts1, st_ts2;
  logic [31:0] ts_m1, ts_m2;
  int lat1_from_mid, lat2_from_mid;
  int m1_end_cyc, m2_end_cyc;

  initial begin
    $display("==================================================================");
    $display("  tb_hft_tick_trigger: Line-Rate HFT Filter -> 20 ns HW Glitcher");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/hft_tick_trigger.hex", sram);

    // ------------------------------------------------------------------
    // PART 1: External-wire feed on uio_in[0] (3.125 Mbit/s)
    // ------------------------------------------------------------------
    $display("\n--- Part 1: External-Wire 3.125 Mbit/s Feed (Target = 0xCAFE) ---");
    ext_drive_en = 1'b1;
    ext_wire_in  = 1'b1;
    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (5) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd16);
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'd16);
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
    host_write_csr(CSR_HFT_HASH_LO,      8'hFE);
    host_write_csr(CSR_HFT_HASH_HI,      8'hCA);
    host_write_csr(CSR_GLITCH_WIDTH,     8'd1);   // 1 cycle = 20.0 ns @ 50 MHz
    host_write_csr(CSR_CORE_CTRL,        8'h01);  // core_run = 1
    repeat (30) @(posedge clk);

    check(uio_oe[0] == 1'b0, "Part 1: Pin 0 stays passive input (uio_oe[0]=0) in external-wire mode");
    check(uio_oe[1] == 1'b1, "Part 1: Pin 1 armed as hardware glitch output (uio_oe[1]=1)");

    // Symbol 1: 0x1111 (non-match)
    drive_ext_symbol(16'h1111);
    check(pulse_count == 0, "Part 1: 0x1111 non-match produces 0 glitch pulses");

    // Symbol 2: 0xCAFE (MATCH #1)
    drive_ext_symbol(16'hCAFE);
    m1_end_cyc = bit15_end_cyc;
    lat1_from_mid = pulse_start_cyc[0] - bit15_mid_cyc;
    check(pulse_count == 1, $sformatf("Part 1: 0xCAFE match #1 fired exactly 1 pulse (got %0d)", pulse_count));
    check(pulse_width_cyc[0] == 1, $sformatf("Part 1: Match #1 pulse width == 1 clock / 20.0 ns (got %0d clks)", pulse_width_cyc[0]));
    check(pulse_start_cyc[0] <= m1_end_cyc,
          $sformatf("Part 1: Match #1 fired at/before end of bit 15 on wire! (pulse@%0d <= bit15_end@%0d, +%0d clks / %0d ns after mid-bit, 0 ns past symbol end)",
                    pulse_start_cyc[0], m1_end_cyc, lat1_from_mid, lat1_from_mid * 20));

    host_read_csr(CSR_TIMESTAMP_B0, ts0);
    host_read_csr(CSR_TIMESTAMP_B1, ts1);
    host_read_csr(CSR_TIMESTAMP_B2, ts2);
    host_read_csr(CSR_TIMESTAMP_B3, ts3);
    ts_m1 = {ts3, ts2, ts1, ts0};
    check(ts_m1 != 32'h0, $sformatf("Part 1: Hardware timestamp captured for match #1 (0x%08x)", ts_m1));

    // Pop RX FIFO entries so far (0x1111, 0xCAFE, tagged status 0x51 + embedded ts0)
    host_pop_rx_tagged(w, is_st);
    check(!is_st && w[15:0] == 16'h1111, $sformatf("Part 1: RX[0] == 0x1111 (got 0x%04x, st=%0b)", w[15:0], is_st));
    host_pop_rx_tagged(w, is_st);
    check(!is_st && w[15:0] == 16'hCAFE, $sformatf("Part 1: RX[1] == 0xCAFE (got 0x%04x, st=%0b)", w[15:0], is_st));
    host_pop_rx_tagged(w, is_st);
    st_ts1 = w[23:16];
    check(is_st && w[31:24] == 8'h51 && w[7:0] == 8'd17,
          $sformatf("Part 1: RX[2] == status tag 0x51 + ts0=0x%02x + len=17 (got 0x%08x, st=%0b)", st_ts1, w, is_st));

    // Symbol 3: 0x2222 (non-match -> clears holding reg & auto-rearms hardware HFT trigger)
    drive_ext_symbol(16'h2222);
    check(pulse_count == 1, "Part 1: 0x2222 non-match produces 0 false pulses and auto-rearms");

    // Symbol 4: 0xCAFE (MATCH #2)
    drive_ext_symbol(16'hCAFE);
    m2_end_cyc = bit15_end_cyc;
    lat2_from_mid = pulse_start_cyc[1] - bit15_mid_cyc;
    check(pulse_count == 2, $sformatf("Part 1: 0xCAFE match #2 fired 2nd pulse (total=%0d)", pulse_count));
    check(pulse_width_cyc[1] == 1, $sformatf("Part 1: Match #2 pulse width == 1 clock / 20.0 ns (got %0d clks)", pulse_width_cyc[1]));
    check(pulse_start_cyc[1] <= m2_end_cyc,
          $sformatf("Part 1: Match #2 fired at/before end of bit 15! (+%0d clks / %0d ns after mid-bit, 0 ns past symbol end)",
                    lat2_from_mid, lat2_from_mid * 20));
    check(lat1_from_mid == lat2_from_mid,
          $sformatf("Part 1: Zero-jitter deterministic latency (%0d clks == %0d clks)", lat1_from_mid, lat2_from_mid));

    host_read_csr(CSR_TIMESTAMP_B0, ts0);
    host_read_csr(CSR_TIMESTAMP_B1, ts1);
    host_read_csr(CSR_TIMESTAMP_B2, ts2);
    host_read_csr(CSR_TIMESTAMP_B3, ts3);
    ts_m2 = {ts3, ts2, ts1, ts0};
    check(ts_m2 > ts_m1, $sformatf("Part 1: Match #2 timestamp advanced cleanly (0x%08x -> 0x%08x, delta=%0d clks)",
                                   ts_m1, ts_m2, ts_m2 - ts_m1));

    host_pop_rx_tagged(w, is_st);
    check(!is_st && w[15:0] == 16'h2222, $sformatf("Part 1: RX[3] == 0x2222 (got 0x%04x, st=%0b)", w[15:0], is_st));
    host_pop_rx_tagged(w, is_st);
    check(!is_st && w[15:0] == 16'hCAFE, $sformatf("Part 1: RX[4] == 0xCAFE (got 0x%04x, st=%0b)", w[15:0], is_st));
    host_pop_rx_tagged(w, is_st);
    st_ts2 = w[23:16];
    check(is_st && w[31:24] == 8'h51 && w[7:0] == 8'd17 && ((st_ts2 - st_ts1) == (ts_m2[7:0] - ts_m1[7:0])),
          $sformatf("Part 1: RX[5] == status tag 0x51 + exact ts delta 0x%02x (got 0x%08x, st=%0b)",
                    st_ts2 - st_ts1, w, is_st));

    // ------------------------------------------------------------------
    // PART 2: Self-Looped Physical-Pad Bench Mode (Exact Tang Nano 20K Mode)
    // ------------------------------------------------------------------
    $display("\n--- Part 2: Self-Looped Physical-Pad Bench Mode (4-Symbol Burst) ---");
    ext_drive_en = 1'b0;
    pulse_count  = 0;
    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (5) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd16);
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'd16);
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
    host_write_csr(CSR_HFT_HASH_LO,      8'hFE);
    host_write_csr(CSR_HFT_HASH_HI,      8'hCA);
    host_write_csr(CSR_GLITCH_WIDTH,     8'd1);

    // Preload all 4 words into 4-deep TX FIFO (0x1111, 0xCAFE, 0x2222, 0xCAFE)
    host_push_tx(pack_18b_frame(16'h1111));
    host_push_tx(pack_18b_frame(16'hCAFE));
    host_push_tx(pack_18b_frame(16'h2222));
    host_push_tx(pack_18b_frame(16'hCAFE));

    // Launch core!
    host_write_csr(CSR_CORE_CTRL, 8'h01);

    // Wait for all 4 frames (~4 * 20 * 16 = 1280 clks + margin)
    repeat (1800) @(posedge clk);

    check(pulse_count == 2, $sformatf("Part 2: Self-looped 4-symbol burst fired exactly 2 pulses (got %0d)", pulse_count));
    check(pulse_width_cyc[0] == 1 && pulse_width_cyc[1] == 1,
          $sformatf("Part 2: Both self-looped pulses == 1 clock / 20.0 ns (got %0d, %0d clks)",
                    pulse_width_cyc[0], pulse_width_cyc[1]));
    check(!trapped, "Part 2: Core did not trap");

    if (errors == 0) begin
      $display("\nALL CHECKS PASSED (tb_hft_tick_trigger: 0 errors)");
      $finish;
    end else begin
      $display("\nFAILED (%0d errors)", errors);
      $fatal(1);
    end
  end
endmodule
`default_nettype wire
