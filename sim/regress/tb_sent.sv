// ============================================================================
// File: sim/regress/tb_sent.sv
// Description: Self-checking regression testbench for SAE J2716 SENT Automotive
//              Sensor Protocol:
//              - Single-wire point-to-point transmission on uio[0]
//              - Data-driven transmission: SBB-01 autonomous 32-bit word chaining
//                with compact 6-word microcode
//              - Timer 0 = 1 tick (4 clocks in simulation)
//              - Host streams frame as chained 32-bit words into TX FIFO
//              - 56-tick Calibration / Synchronization pulse (224 clocks)
//              - 4-bit Status & Communication nibble (val = 0 -> 12 ticks)
//              - 6 Fast Channel Data nibbles (val 1..6 -> 13..18 ticks)
//                Encoding two 12-bit sensor signals: Ch1=0x123, Ch2=0x456
//              - 4-bit CRC nibble (val = 8 -> 20 ticks)
//              - Behavioral SENT ECU receiver measures falling-edge-to-falling-edge
//                tick periods, validates calibration, decodes nibbles, and verifies
//                SAE J2716 polynomial (x4+x3+x2+1, seed 5) CRC integrity.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_sent;

  reg clk;
  reg rst_n;
  reg [7:0] ui_in;
  wire [7:0] uo_out;
  wire [7:0] uio_in;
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

  // 50 MHz simulation clock (20 ns period)
  initial clk = 1'b0;
  always #10 clk = ~clk;

  // Microcode SRAM Model
  always @(posedge clk) begin
    if (mem_en && mem_we) sram[mem_addr] <= mem_wdata;
    if (mem_en)           mem_rdata      <= sram[mem_addr];
  end

  // DUT: proto_core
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

  // Host Interface Driver Tasks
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
      host_beat(1'b1, 6'b000000, dummy);             // CMD_CSR, RNW=0
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);   // Addr low
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy); // Addr high
      host_beat(1'b0, {2'b00, data[3:0]}, dummy);   // Data low
      host_beat(1'b0, {2'b01, data[7:4]}, dummy);   // Data high
    end
  endtask

  task automatic host_write_sram(input logic [7:0] addr, input logic [63:0] data);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000001, dummy);             // CMD_SRAM, RNW=0
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, addr[7:4]}, dummy);
      for (b = 0; b < 16; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, data[b*4 +: 4]}, dummy);
      end
    end
  endtask

  task automatic host_push_tx(input logic [31:0] word);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000010, dummy);             // CMD_TX_FIFO
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, word[b*4 +: 4]}, dummy);
      end
    end
  endtask

  // Physical SENT wire on uio[0]
  wire sent_line = uio_out[0];
  assign uio_in = 8'hFF;

  // --------------------------------------------------------------------------
  // Behavioral SENT Receiver Monitor Fixture (ECU Model)
  // --------------------------------------------------------------------------
  int sync_period_clocks = 0;
  int tick_clocks = 0;
  reg [3:0] rx_status;
  reg [3:0] rx_data [0:5];
  reg [3:0] rx_crc;
  reg [3:0] calc_crc;
  reg sent_frame_valid = 1'b0;

  // SAE J2716 CRC-4 lookup table (seed = 5, poly = x4 + x3 + x2 + 1)
  function automatic [3:0] sent_crc4_step(input [3:0] cur_crc, input [3:0] nibble);
    reg [3:0] lut [0:15];
    begin
      lut[0] = 4'd0;  lut[1] = 4'd13; lut[2] = 4'd7;  lut[3] = 4'd10;
      lut[4] = 4'd14; lut[5] = 4'd3;  lut[6] = 4'd9;  lut[7] = 4'd4;
      lut[8] = 4'd1;  lut[9] = 4'd12; lut[10]= 4'd6;  lut[11]= 4'd11;
      lut[12]= 4'd15; lut[13]= 4'd2;  lut[14]= 4'd8;  lut[15]= 4'd5;
      sent_crc4_step = lut[cur_crc ^ nibble];
    end
  endfunction

  task automatic measure_pulse_period(output int period_clocks);
    begin
      period_clocks = 0;
      // Wait for line to rise high first
      while (sent_line === 1'b0) begin
        period_clocks = period_clocks + 1;
        @(posedge clk);
      end
      // Wait for next falling edge
      while (sent_line === 1'b1) begin
        period_clocks = period_clocks + 1;
        @(posedge clk);
      end
    end
  endtask

  task automatic run_sent_ecu_receiver();
    int period;
    int measured_ticks;
    int i;
    begin
      // 1. Wait for initial falling edge (start of Sync pulse)
      while (sent_line === 1'b1) @(posedge clk);
      $display("  [SENT ECU] Initial falling edge detected.");

      // 2. Measure Sync pulse period (nominal 56 ticks)
      measure_pulse_period(sync_period_clocks);
      tick_clocks = (sync_period_clocks + 28) / 56;
      $display("  [SENT ECU] Sync pulse period: %0d clocks (Calibrated tick = %0d clocks).",
               sync_period_clocks, tick_clocks);

      if (tick_clocks != 4) begin
        $display("  [SENT ECU FAIL] Calibrated tick clocks mismatch! Expected 4, got %0d", tick_clocks);
        $finish(1);
      end

      // 3. Measure Status Nibble
      measure_pulse_period(period);
      measured_ticks = (period + (tick_clocks/2)) / tick_clocks;
      rx_status = measured_ticks - 12;
      $display("  [SENT ECU] Status nibble: period=%0d clocks (%0d ticks) -> Value: 0x%01X",
               period, measured_ticks, rx_status);

      // 4. Measure 6 Data Nibbles
      calc_crc = 4'd5; // Seed = 5
      for (i = 0; i < 6; i = i + 1) begin
        measure_pulse_period(period);
        measured_ticks = (period + (tick_clocks/2)) / tick_clocks;
        rx_data[i] = measured_ticks - 12;
        calc_crc = sent_crc4_step(calc_crc, rx_data[i]);
        $display("  [SENT ECU] Data Nibble %0d: period=%0d clocks (%0d ticks) -> Value: 0x%01X",
                 i, period, measured_ticks, rx_data[i]);
      end

      // 5. Measure CRC-4 Nibble
      measure_pulse_period(period);
      measured_ticks = (period + (tick_clocks/2)) / tick_clocks;
      rx_crc = measured_ticks - 12;
      $display("  [SENT ECU] CRC-4 Nibble: period=%0d clocks (%0d ticks) -> Value: 0x%01X (Expected: 0x%01X)",
               period, measured_ticks, rx_crc, calc_crc);

      if (rx_crc === calc_crc) begin
        sent_frame_valid = 1'b1;
        $display("  [SENT ECU] CRC-4 Check PASSED!");
      end else begin
        $display("  [SENT ECU FAIL] CRC-4 Check Failed! Expected 0x%01X, got 0x%01X", calc_crc, rx_crc);
      end
    end
  endtask

  // --------------------------------------------------------------------------
  // Compact 6-Word Data-Driven Microcode
  // --------------------------------------------------------------------------
  task automatic load_sent_microcode();
    begin
      // PC 0: branch_abs 0 if tx_fifo_empty (cond 6)
      host_write_sram(8'd0, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34));
      // PC 1: NOP
      host_write_sram(8'd1, 64'd0);
      // PC 2: shift_load, tx_pop, timer0 start periodic (loads first word & starts timer)
      host_write_sram(8'd2, (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14));
      // PC 3: branch_abs 3 if tx_fifo_empty (cond 6: wait for next word in FIFO)
      host_write_sram(8'd3, (64'd3 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34));
      // PC 4: NOP
      host_write_sram(8'd4, 64'd0);
      // PC 5: branch_abs 5 if tx_frame_done (cond 13: in chain mode, tx_frame_done is tx_hold_full!)
      host_write_sram(8'd5, (64'd5 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
      // PC 6: NOP
      host_write_sram(8'd6, 64'd0);
      // PC 7: shift_load, tx_pop (chained into hold register)
      host_write_sram(8'd7, (64'd1 << 46) | (64'd1 << 12));
      // PC 8: branch_abs 3 always (cond 0: loop back to PC 3)
      host_write_sram(8'd8, (64'd3 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34));
      // PC 9: NOP
      host_write_sram(8'd9, 64'd0);
    end
  endtask

  // --------------------------------------------------------------------------
  // Main Verification Flow
  // --------------------------------------------------------------------------
  initial begin
    int w;
    logic [31:0] sent_words [0:5];

    // Data-driven bitstream for SENT frame:
    // Sync(56) + Status(12) + D0..D5(13,14,15,16,17,18) + CRC(20) + Trailing(5)
    // = 186 ticks packed into 6 chained 32-bit words:
    sent_words[0] = 32'hFFFFFFE0;
    sent_words[1] = 32'hE0FFFFFF;
    sent_words[2] = 32'h7FC1FE0F;
    sent_words[3] = 32'h3FF83FF0;
    sent_words[4] = 32'hFFF07FF8;
    sent_words[5] = 32'hFC1FFFC1;

    $display("==================================================================");
    $display("  tb_sent: Data-Driven SAE J2716 SENT Protocol Verification");
    $display("==================================================================");

    // Initial reset
    rst_n = 1'b0;
    ui_in = 8'h00;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk); #1;

    // 1. Configure SBB-04 Crossbar: CH0 -> uio[0], Push-Pull Output (OE_SRC = 4, OUT_SRC = 1 TX Serializer)
    $display("[Step 1] Configuring SBB-04 Crossbar, SBB-01 Chained TX & Timer 0...");
    host_write_csr(CSR_CH0_OUT_SRC, 8'd1);     // TX Serializer
    host_write_csr(CSR_CH0_OE_SRC, 8'd4);      // Fixed Output (Push-Pull)
    host_write_csr(CSR_IO_CROSSBAR_CH0, 8'd0); // Pin 25 / uio[0]

    // Timer 0: 4 clocks per SENT tick
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd4);
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER0_FRAC, 8'd0);

    // SBB-01 TX Serializer: 32 bits, LSB-first, CSR_TX_CHAIN = 1 (Bit 6)
    host_write_csr(CSR_TX_FRAME_LEN, 8'd0);    // 32-bit words
    host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h41);// Timer 0, LSB first, chained mode
    host_write_csr(CSR_DMA_CTRL, 8'h01);       // TX flow control

    // Disable CAN and stuffer
    host_write_csr(CSR_LINE_MOD_CONFIG, 8'h00);
    host_write_csr(CSR_STUFFER_CONFIG, 8'h00);
    host_write_csr(CSR_CAN_CTRL, 8'h00);

    // 2. Load compact 6-word microcode
    $display("[Step 2] Loading 6-word chained microcode into SRAM...");
    load_sent_microcode();

    // Fork ECU receiver in background
    fork
      run_sent_ecu_receiver();
    join_none

    // 3. Start Core and Stream 6 Chained 32-bit Words into TX FIFO
    $display("[Step 3] Streaming 6 Chained 32-Bit Words into TX FIFO...");
    host_write_csr(CSR_CORE_CTRL, 8'h01); // RUN

    for (w = 0; w < 6; w = w + 1) begin
      host_push_tx(sent_words[w]);
      $display("      Pushed Word %0d: 0x%08X", w, sent_words[w]);
    end

    // Wait until full frame completes (186 ticks * 4 clocks = 744 clocks + margin)
    repeat (1200) @(posedge clk); #1;

    // 4. Verify Frame Contents
    $display("[Step 4] Verifying Decoded SENT Fields...");

    if (sync_period_clocks < 56 * 4 || sync_period_clocks > 56 * 4 + 1) begin
      $display("FAIL: Sync pulse width mismatch! Expected %0d clocks (+/-1), got %0d",
               56 * 4, sync_period_clocks);
      $finish(1);
    end
    $display("  [PASS] 56-tick Calibration / Synchronization pulse verified (%0d clocks).", sync_period_clocks);

    if (rx_status !== 4'h0) begin
      $display("FAIL: Status nibble mismatch! Expected 0, got 0x%01X", rx_status);
      $finish(1);
    end
    $display("  [PASS] Status & Communication nibble (0x0) verified.");

    if (rx_data[0] !== 4'h1 || rx_data[1] !== 4'h2 || rx_data[2] !== 4'h3 ||
        rx_data[3] !== 4'h4 || rx_data[4] !== 4'h5 || rx_data[5] !== 4'h6) begin
      $display("FAIL: Fast channel data nibbles mismatch!");
      $finish(1);
    end
    $display("  [PASS] Fast Channel 1 (12-bit Signal: 0x123) verified.");
    $display("  [PASS] Fast Channel 2 (12-bit Signal: 0x456) verified.");

    if (rx_crc !== 4'h8 || !sent_frame_valid) begin
      $display("FAIL: CRC-4 verification failed!");
      $finish(1);
    end
    $display("  [PASS] SAE J2716 CRC-4 checksum (0x8) mathematically verified.");

    $display("\n==================================================================");
    $display("  REGRESS PASS: tb_sent");
    $display("==================================================================");
    $finish(0);
  end

endmodule
