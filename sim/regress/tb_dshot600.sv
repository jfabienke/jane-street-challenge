// ============================================================================
// File: sim/regress/tb_dshot600.sv
// Description: Full-core regression bench for DShot600 (600 kbps) ESC Frame
//              Transmitter — Post-Freeze Wave 1 Protocol (#20):
//              - Target clock: 50 MHz (20 ns/clk), T_slot = 10 clks (200 ns)
//              - Encodes 16-bit DShot packet (throttle=1047, tel=1, crc=4'hA -> 16'h82FA)
//                into 4 auto-chained 32-bit words (8 sub-slots/bit):
//                  Bit 0 = 600 ns H (37.5%) / 1000 ns L
//                  Bit 1 = 1200 ns H (75.0%) / 400 ns L
//              - Decodes all 16 pulses from uio_out[0], verifies exact duty
//                cycles, validates 4-bit DShot XOR checksum, and checks >=20us
//                inter-frame LOW dead time before HOST_IRQ.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_dshot600;
  localparam int T_SLOT = 10; // 10 * 20 ns = 200 ns per 1/8-bit sub-slot

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_in = 8'h00;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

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

  // Build 16-bit DShot frame: {throttle[10:0], telemetry, crc4}
  function automatic logic [15:0] build_dshot_frame(input logic [10:0] thr, input logic tel);
    logic [11:0] v;
    logic [3:0] crc;
    begin
      v = {thr, tel};
      crc = (v[11:8] ^ v[7:4] ^ v[3:0]);
      build_dshot_frame = {v, crc};
    end
  endfunction

  // Expand 4 DShot bits (MSB-first) into 32-bit 8-subslot word:
  // bit 0 -> 8'b1110_0000 (37.5% high), bit 1 -> 8'b1111_1100 (75.0% high)
  function automatic logic [31:0] encode_dshot_nibble(input logic [3:0] nib);
    logic [31:0] w;
    int k;
    begin
      w = 32'h0;
      for (k = 0; k < 4; k = k + 1) begin
        w[31 - 8*k -: 8] = nib[3 - k] ? 8'hFC : 8'hE0;
      end
      encode_dshot_nibble = w;
    end
  endfunction

  task automatic host_beat(input logic cmd_data_n, input logic [5:0] payload, output logic [5:0] resp);
    begin
      ui_in = {1'b1, cmd_data_n, payload};
      repeat (4) @(posedge clk); #1;
      resp = uo_out[5:0];
      ui_in[7] = 1'b0;
      repeat (4) @(posedge clk); #1;
    end
  endtask

  task automatic host_write_csr(input logic [6:0] addr, input logic [7:0] data);
    logic [5:0] dummy;
    begin
      host_beat(1'b1, 6'b000000, dummy);
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy);
      host_beat(1'b0, {2'b00, data[3:0]}, dummy);
      host_beat(1'b0, {2'b01, data[7:4]}, dummy);
    end
  endtask

  task automatic host_push_tx(input logic [31:0] word);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000010, dummy);
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, word[b*4 +: 4]}, dummy);
      end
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

  int i, pulse_cnt, h_clks, low_clks, timing_errs;
  logic [15:0] exp_frame, dec_frame;
  logic [3:0] dec_crc_calc;

  initial begin
    $display("==================================================================");
    $display("  tb_dshot600: DShot600 (600 kbps) ESC Frame Transmitter Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/dshot600.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T_SLOT));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_IRQ_MASK, 8'h10);
    host_write_csr(CSR_DMA_CTRL, 8'h01);

    // Boot core so init configures push-pull idle-LOW on uio[0], then queue DShot frame
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);
    check(uio_oe[0] === 1'b1 && uio_out[0] === 1'b0, "Idle ESC line held push-pull LOW before frame launch");

    exp_frame = build_dshot_frame(11'd1047, 1'b1);
    pulse_cnt = 0;
    timing_errs = 0;
    dec_frame = 16'h0;

    fork
      begin
        host_push_tx(encode_dshot_nibble(exp_frame[15:12]));
        host_push_tx(encode_dshot_nibble(exp_frame[11:8]));
        host_push_tx(encode_dshot_nibble(exp_frame[7:4]));
        host_push_tx(encode_dshot_nibble(exp_frame[3:0]));
      end
      begin
        while (pulse_cnt < 16) begin
          while (!(uio_oe[0] && uio_out[0])) @(posedge clk);
          h_clks = 0;
          while (uio_oe[0] && uio_out[0]) begin
            h_clks = h_clks + 1;
            @(posedge clk);
          end
          if (h_clks == 3 * T_SLOT) begin
            dec_frame = {dec_frame[14:0], 1'b0}; // 600 ns (37.5% duty)
          end else if (h_clks == 6 * T_SLOT) begin
            dec_frame = {dec_frame[14:0], 1'b1}; // 1200 ns (75.0% duty)
          end else begin
            $display("  [FAIL] DShot pulse %0d illegal high width = %0d clks (%0d ns)", pulse_cnt, h_clks, h_clks * 20);
            timing_errs = timing_errs + 1;
          end
          pulse_cnt = pulse_cnt + 1;
        end
      end
    join

    low_clks = 0;
    while (!uo_out[7]) begin
      if (uio_oe[0] !== 1'b1 || uio_out[0] !== 1'b0) timing_errs = timing_errs + 1;
      low_clks = low_clks + 1;
      @(posedge clk);
    end

    dec_crc_calc = dec_frame[15:12] ^ dec_frame[11:8] ^ dec_frame[7:4];
    check(timing_errs == 0, $sformatf("All 16 DShot600 pulses met exact 600ns/1200ns duty cycles (errors=%0d)", timing_errs));
    check(dec_frame == exp_frame, $sformatf("Decoded DShot600 frame = 0x%04X (expected 0x%04X, throttle=%0d, tel=%0b)", dec_frame, exp_frame, dec_frame[15:5], dec_frame[4]));
    check(dec_crc_calc == dec_frame[3:0], $sformatf("DShot 4-bit XOR checksum verified (0x%X == 0x%X)", dec_crc_calc, dec_frame[3:0]));
    check(low_clks >= 1000, $sformatf("Inter-frame LOW dead time = %0d clks (%0.2f us >= 20 us)", low_clks, low_clks * 0.02));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_dshot600");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_dshot600 (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_dshot600 (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
