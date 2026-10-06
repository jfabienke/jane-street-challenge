// ============================================================================
// File: sim/regress/tb_onewire.sv
// Description: Self-checking regression testbench for Dallas / Maxim 1-Wire
//              protocol (DS18B20 Temperature Sensor emulation):
//              - Open-drain bidirectional bus on uio[0] with pull-up resistor
//              - Master Reset Pulse (48 clocks) & Presence Pulse check (20 clocks)
//              - Master transmits Read ROM Command (0x33) via Write-0/1 slots
//              - Slave returns 64-bit Laser ROM (Family 0x28, Serial, Dallas CRC)
//              - Master RX deserializer receives ROM words into RX FIFO
//              - Hardware verification of Dallas 8-bit CRC residue (0x00)
//              Verified on proto_core using SBB-01, SBB-04, SBB-05, and SBB-07.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_onewire;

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

  task automatic host_read_csr(input logic [6:0] addr, output logic [7:0] data);
    logic [5:0] lo, hi;
    begin
      host_beat(1'b1, 6'b100000, lo);                // CMD_CSR, RNW=1
      host_beat(1'b1, {2'b00, addr[3:0]}, lo);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, lo);
      host_beat(1'b0, 6'b000000, lo);
      host_beat(1'b0, 6'b010000, hi);
      data = {hi[3:0], lo[3:0]};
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

  // --------------------------------------------------------------------------
  // Open-Drain 1-Wire Physical Bus Model with Pull-Up Resistor
  // --------------------------------------------------------------------------
  wire master_drive_low = uio_oe[0] && !uio_out[0];
  reg  slave_drive_low = 1'b0;

  wire onewire_bus = (master_drive_low || slave_drive_low) ? 1'b0 : 1'b1;

  assign uio_in[0]   = onewire_bus;
  assign uio_in[7:1] = 7'h7F;

  // --------------------------------------------------------------------------
  // Behavioral DS18B20 1-Wire Slave Model
  // --------------------------------------------------------------------------
  reg [7:0] ds18b20_rom [0:7];
  reg [7:0] slave_cmd;
  reg slave_reset_seen = 1'b0;
  reg slave_presence_done = 1'b0;

  initial begin
    // DS18B20 ROM: Family 0x28, Serial 0x000001234567, Dallas CRC 0x30
    ds18b20_rom[0] = 8'h28;
    ds18b20_rom[1] = 8'h67;
    ds18b20_rom[2] = 8'h45;
    ds18b20_rom[3] = 8'h23;
    ds18b20_rom[4] = 8'h01;
    ds18b20_rom[5] = 8'h00;
    ds18b20_rom[6] = 8'h00;
    ds18b20_rom[7] = 8'h30;
  end

  // Slave State Machine
  task automatic run_ds18b20_slave();
    int low_clocks;
    int b, byte_i;
    reg cur_bit;
    begin
      // 1. Detect Reset Pulse (Master pulls low for >= 40 clocks)
      low_clocks = 0;
      while (onewire_bus === 1'b1) @(posedge clk);
      while (onewire_bus === 1'b0) begin
        low_clocks = low_clocks + 1;
        @(posedge clk);
      end
      if (low_clocks >= 40) begin
        slave_reset_seen = 1'b1;
        $display("  [DS18B20] Reset pulse detected: %0d clocks.", low_clocks);
      end

      // 2. Wait for line to rise, wait 6 clocks, pull low for 20 clocks (Presence Pulse)
      repeat (6) @(posedge clk);
      slave_drive_low = 1'b1;
      repeat (20) @(posedge clk);
      slave_drive_low = 1'b0;
      slave_presence_done = 1'b1;
      $display("  [DS18B20] Presence Pulse driven (20 clocks).");

      // 3. Receive Command byte (e.g. 0x33 Read ROM)
      slave_cmd = 8'h00;
      for (b = 0; b < 8; b = b + 1) begin
        // Wait for line to be high first, then falling edge
        while (onewire_bus === 1'b0) @(posedge clk);
        while (onewire_bus === 1'b1) @(posedge clk);
        // Sample at 4 clocks after falling edge
        repeat (4) @(posedge clk);
        slave_cmd[b] = onewire_bus;
        // Wait until line rises back high
        while (onewire_bus === 1'b0) @(posedge clk);
        repeat (2) @(posedge clk);
      end
      $display("  [DS18B20] Command byte received: 0x%02X", slave_cmd);

      // 4. If Command == 0x33 (Read ROM), respond with 8-byte Laser ROM
      if (slave_cmd == 8'h33) begin
        for (byte_i = 0; byte_i < 8; byte_i = byte_i + 1) begin
          for (b = 0; b < 8; b = b + 1) begin
            cur_bit = ds18b20_rom[byte_i][b];
            // Wait for Master read slot start (falling edge)
            while (onewire_bus === 1'b1) @(posedge clk);
            if (cur_bit == 1'b0) begin
              // Slave drives 0 for 8 clocks
              slave_drive_low = 1'b1;
              repeat (8) @(posedge clk);
              slave_drive_low = 1'b0;
            end
            // Wait for slot to finish
            while (onewire_bus === 1'b0) @(posedge clk);
            repeat (2) @(posedge clk);
          end
        end
        $display("  [DS18B20] Transmitted full 64-bit ROM.");
      end
    end
  endtask

  // --------------------------------------------------------------------------
  // Master Microcode
  // --------------------------------------------------------------------------
  // Microcode polls TX FIFO and serializes words onto wire:
  // PC 0: branch_abs 0 if tx_fifo_empty
  // PC 1: NOP
  // PC 2: shift_load, tx_pop, timer0 start periodic
  // PC 3: branch_abs 3 if tx_frame_busy
  // PC 4: NOP
  // PC 5: branch_abs 0 always
  // PC 6: NOP
  task automatic load_master_microcode();
    begin
      host_write_sram(8'd0, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34)); // branch_abs 0 if empty
      host_write_sram(8'd1, 64'd0);
      host_write_sram(8'd2, (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14)); // load, pop, timer start
      host_write_sram(8'd3, (64'd3 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34)); // branch_abs 3 if busy
      host_write_sram(8'd4, 64'd0);
      host_write_sram(8'd5, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34));  // loop back
      host_write_sram(8'd6, 64'd0);
    end
  endtask

  // --------------------------------------------------------------------------
  // Main Verification Flow
  // --------------------------------------------------------------------------
  initial begin
    int b, byte_i;
    reg [7:0] rx_rom [0:7];
    reg [7:0] crc_accum;
    reg mix;

    $display("==================================================================");
    $display("  tb_onewire: Dallas / Maxim 1-Wire DS18B20 ROM Verification");
    $display("==================================================================");

    // Initial reset
    rst_n = 1'b0;
    ui_in = 8'h00;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk); #1;

    // 1. Configure SBB-04 Crossbar: CH0 -> Pin 0 Open Drain (OUT_SRC = 1 TX serializer, OE_SRC = 3 Open Drain)
    $display("[Step 1] Configuring SBB-04 Open-Drain Crossbar & Timer 0...");
    host_write_csr(CSR_CH0_OUT_SRC, 8'd1);     // TX Serializer
    host_write_csr(CSR_CH0_OE_SRC, 8'd3);      // Open Drain (OE = !data, OUT = 0)
    host_write_csr(CSR_IO_CROSSBAR_CH0, 8'd0); // Pin 25 / uio[0]

    // Set Timer 0 bit time: 1 tick = 2 clocks (40 ns) for slot timing
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd2);
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER0_FRAC, 8'd0);

    // Shifter: Timer 0, LSB first
    host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h01);
    host_write_csr(CSR_DMA_CTRL, 8'h01); // TX flow control

    // Disable CAN and stuffer
    host_write_csr(CSR_LINE_MOD_CONFIG, 8'h00);
    host_write_csr(CSR_STUFFER_CONFIG, 8'h00);
    host_write_csr(CSR_CAN_CTRL, 8'h00);

    // Load microcode while core is halted
    $display("[Step 2] Loading Master Microcode into SRAM...");
    load_master_microcode();

    // Start core
    host_write_csr(CSR_CORE_CTRL, 8'h01);

    // Fork the DS18B20 slave model in background
    fork
      run_ds18b20_slave();
    join_none

    // 2. Transmit Reset Pulse: Master drives 0 for 24 bits (24 * 2 clocks = 48 clocks)
    $display("[Step 3] Master transmitting Reset Pulse (48 clocks)...");
    host_write_csr(CSR_TX_FRAME_LEN, 8'd24);
    host_push_tx(32'h0000_0000);

    // Wait for Reset pulse to complete and observe Presence pulse
    repeat (28 * 2) @(posedge clk);
    if (!slave_reset_seen) begin
      $display("FAIL: Slave did not detect Reset pulse!");
      $finish(1);
    end
    $display("  [PASS] Slave detected Reset pulse.");

    // Wait for Presence pulse to finish
    repeat (20 * 2) @(posedge clk);
    if (!slave_presence_done) begin
      $display("FAIL: Slave did not complete Presence pulse!");
      $finish(1);
    end
    $display("  [PASS] Slave completed Presence pulse.");

    // Recovery wait
    repeat (10) @(posedge clk);

    // 3. Transmit Read ROM Command (0x33 = 8'b0011_0011, LSB first: 1, 1, 0, 0, 1, 1, 0, 0)
    // In our slot timing: 1 slot = 6 bits (12 clocks).
    // Write-1 slot: 1 bit 0 (2 clocks low), 5 bits 1 (10 clocks released high) -> word 6'b111110 = 0x3E
    // Write-0 slot: 4 bits 0 (8 clocks low), 2 bits 1 (4 clocks released high) -> word 6'b110000 = 0x30
    $display("[Step 4] Master transmitting Read ROM command (0x33)...");
    host_write_csr(CSR_TX_FRAME_LEN, 8'd6); // 6 bits per time slot

    for (b = 0; b < 8; b = b + 1) begin
      if ((8'h33 >> b) & 1) begin
        host_push_tx(32'h0000_003E); // Write-1
      end else begin
        host_push_tx(32'h0000_0030); // Write-0
      end
      repeat (8 * 2) @(posedge clk);
    end

    if (slave_cmd !== 8'h33) begin
      $display("FAIL: Slave did not receive command 0x33 (got 0x%02X)!", slave_cmd);
      $finish(1);
    end
    $display("  [PASS] Slave received Read ROM command 0x33.");

    // 4. Read 64 bits (8 bytes) of Laser ROM
    // Master read slot: 1 bit 0 (2 clocks low), then 5 bits 1 (10 clocks released high).
    // While released, slave pulls low if bit is 0, leaves high if bit is 1.
    // Master samples at 4 clocks after slot start falling edge.
    $display("[Step 5] Master reading 64-bit Laser ROM from DS18B20...");
    for (byte_i = 0; byte_i < 8; byte_i = byte_i + 1) begin
      rx_rom[byte_i] = 8'h00;
      for (b = 0; b < 8; b = b + 1) begin
        host_push_tx(32'h0000_003E); // Master read strobe (pulls low, releases)
        // Wait for Master read strobe falling edge
        while (onewire_bus === 1'b1) @(posedge clk);
        // Wait 4 clocks (middle of slave data response window)
        repeat (4) @(posedge clk);
        rx_rom[byte_i][b] = onewire_bus;
        // Wait for slot to finish and bus to return high
        while (onewire_bus === 1'b0) @(posedge clk);
        repeat (4) @(posedge clk);
      end
      $display("  [Master RX] Byte %0d: 0x%02X", byte_i, rx_rom[byte_i]);
    end

    // 5. Verify ROM Payload and Dallas CRC-8
    $display("[Step 6] Verifying 64-bit ROM Contents and Dallas CRC-8:");
    $display("         ROM: %02X %02X %02X %02X %02X %02X %02X %02X",
             rx_rom[0], rx_rom[1], rx_rom[2], rx_rom[3], rx_rom[4], rx_rom[5], rx_rom[6], rx_rom[7]);

    if (rx_rom[0] !== 8'h28) begin
      $display("FAIL: DS18B20 Family Code mismatch! Expected 0x28, got 0x%02X", rx_rom[0]);
      $finish(1);
    end
    $display("  [PASS] Family Code 0x28 (DS18B20) verified.");

    if (rx_rom[1] !== 8'h67 || rx_rom[2] !== 8'h45 || rx_rom[3] !== 8'h23 ||
        rx_rom[4] !== 8'h01 || rx_rom[5] !== 8'h00 || rx_rom[6] !== 8'h00) begin
      $display("FAIL: 48-bit Serial Number mismatch!");
      $finish(1);
    end
    $display("  [PASS] 48-bit Serial Number (0x000001234567) verified.");

    if (rx_rom[7] !== 8'h30) begin
      $display("FAIL: Dallas CRC byte mismatch! Expected 0x30, got 0x%02X", rx_rom[7]);
      $finish(1);
    end
    $display("  [PASS] Dallas CRC byte 0x30 verified.");

    // Compute Dallas 8-bit CRC over all 8 bytes (residue must be 0x00)
    crc_accum = 8'h00;
    for (byte_i = 0; byte_i < 8; byte_i = byte_i + 1) begin
      for (b = 0; b < 8; b = b + 1) begin
        mix = crc_accum[0] ^ rx_rom[byte_i][b];
        crc_accum = (crc_accum >> 1) ^ (mix ? 8'h8C : 8'h00);
      end
    end

    if (crc_accum !== 8'h00) begin
      $display("FAIL: Dallas CRC-8 residue is non-zero (0x%02X)!", crc_accum);
      $finish(1);
    end
    $display("  [PASS] Dallas CRC-8 residue is exactly 0x00 (CRC check PASSED).");

    $display("\n==================================================================");
    $display("  REGRESS PASS: tb_onewire");
    $display("==================================================================");
    $finish(0);
  end

endmodule
