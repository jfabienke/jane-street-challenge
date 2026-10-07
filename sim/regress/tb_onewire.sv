// ============================================================================
// File: sim/regress/tb_onewire.sv
// Description: Self-checking regression testbench for Dallas / Maxim 1-Wire
//              protocol (DS18B20 Temperature Sensor emulation):
//              - Open-drain bidirectional bus on uio[0] with pull-up resistor
//              - Master Reset Pulse (48 clocks) & Presence Pulse check (20 clocks)
//              - Master transmits Read ROM Command (0x33) via Write-0/1 slots
//              - Slave returns 64-bit Laser ROM (Family 0x28, Serial, Dallas CRC)
//              - Emulator reads slots via RX deserializer with Timer 1 sampling
//                at ~15 us (4 clocks), auto-pushing 32-bit words into RX FIFO
//              - Hardware verification of Dallas 8-bit CRC residue (0x00) via
//                SBB-01 Galois engine (polynomial 0x31, reflected output)
//              - Microcode asserts COND_CRC_VALID branch (trapping on mismatch)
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

  task automatic host_pop_rx(output logic [31:0] word);
    logic [5:0] nib;
    int b;
    begin
      host_beat(1'b1, 6'b000011, nib);               // CMD_RX_FIFO
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, 6'b000000, nib);
        word[b*4 +: 4] = nib[3:0];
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

      // 2. Wait 6 clocks, pull low for 20 clocks (Presence Pulse)
      repeat (6) @(posedge clk);
      slave_drive_low = 1'b1;
      repeat (20) @(posedge clk);
      slave_drive_low = 1'b0;
      slave_presence_done = 1'b1;
      $display("  [DS18B20] Presence Pulse driven (20 clocks).");

      // 3. Receive Command byte (e.g. 0x33 Read ROM)
      slave_cmd = 8'h00;
      for (b = 0; b < 8; b = b + 1) begin
        while (onewire_bus === 1'b0) @(posedge clk);
        while (onewire_bus === 1'b1) @(posedge clk);
        // Sample at 4 clocks after falling edge
        repeat (4) @(posedge clk);
        slave_cmd[b] = onewire_bus;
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
  // Main Verification Flow
  // --------------------------------------------------------------------------
  initial begin
    int u;
    reg [63:0] ucode_rom [0:255];
    logic [31:0] rx_word0, rx_word1;
    logic [7:0] core_status, dma_status;

    $display("==================================================================");
    $display("  tb_onewire: Dallas / Maxim 1-Wire DS18B20 ROM Verification");
    $display("==================================================================");

    // Initial reset
    rst_n = 1'b0;
    ui_in = 8'h00;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk); #1;

    // 1. Configure SBB-04 Crossbar: CH0 -> Pin 0 Open Drain (OUT_SRC = 0 Pin Latch, OE_SRC = 3 Open Drain)
    $display("[Step 1] Configuring SBB-04 Crossbar, Timers & SBB-01 Deserializer/CRC...");
    host_write_csr(CSR_CH0_OUT_SRC, 8'd0);     // Pin Latch
    host_write_csr(CSR_CH0_OE_SRC, 8'd3);      // Open Drain (OE = 1 drives low, OE = 0 releases)
    host_write_csr(CSR_IO_CROSSBAR_CH0, 8'd0); // Pin 25 / uio[0]

    // Set Timer 0 bit time: 1 tick = 2 clocks (slot pacing)
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd2);
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER0_FRAC, 8'd0);

    // Set Timer 1 reload: 4 clocks (~15 us mid-slot sample strobe)
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'd4);
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER1_FRAC, 8'd0);

    // Configure SBB-01 Galois CRC Engine:
    // Dallas 1-Wire CRC-8 polynomial: x^8 + x^5 + x^4 + 1 -> 0x31
    // Reflected output: ref_out = 1 -> CSR_CRC_CONFIG = 0x47 (width = 8)
    host_write_csr(CSR_CRC_POLY_B0, 8'h31);
    host_write_csr(CSR_CRC_POLY_B1, 8'h00);
    host_write_csr(CSR_CRC_POLY_B2, 8'h00);
    host_write_csr(CSR_CRC_POLY_B3, 8'h00);
    host_write_csr(CSR_CRC_CONFIG, 8'h47);
    host_write_csr(CSR_CRC_SEED_B0, 8'h00);
    host_write_csr(CSR_CRC_SEED_B1, 8'h00);
    host_write_csr(CSR_CRC_SEED_B2, 8'h00);
    host_write_csr(CSR_CRC_SEED_B3, 8'h00);
    host_write_csr(CSR_CRC_EXPECT_B0, 8'h00);
    host_write_csr(CSR_CRC_EXPECT_B1, 8'h00);
    host_write_csr(CSR_CRC_EXPECT_B2, 8'h00);
    host_write_csr(CSR_CRC_EXPECT_B3, 8'h00);

    // Configure SBB-01 RX Deserializer:
    // Input pin = 0 (uio[0]), Frame len = 32 bits (0x00 encodes 32 bits)
    // Clock = Timer 1 (2'b10), Auto-push = 1 (bit 4), Auto-step CRC = 1 (bit 6) -> 0x52
    host_write_csr(CSR_DESER_IN_PIN, 8'd0);
    host_write_csr(CSR_RX_FRAME_LEN, 8'd0);
    host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h52);

    // Disable CAN and stuffer
    host_write_csr(CSR_LINE_MOD_CONFIG, 8'h00);
    host_write_csr(CSR_STUFFER_CONFIG, 8'h00);
    host_write_csr(CSR_CAN_CTRL, 8'h00);

    // 2. Load compiled onewire_master.hex into SRAM (74 instructions)
    $display("[Step 2] Loading onewire_master.hex microcode into SRAM...");
    for (u = 0; u < 256; u = u + 1) ucode_rom[u] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/onewire_master.hex", ucode_rom);
    for (u = 0; u < 74; u = u + 1) begin
      host_write_sram(8'(u), ucode_rom[u]);
    end

    // Fork the DS18B20 slave model in background
    fork
      run_ds18b20_slave();
    join_none

    // 3. Start Core Execution
    $display("[Step 3] Executing 1-Wire Master Protocol...");
    host_write_csr(CSR_CORE_CTRL, 8'h01);

    // Wait until full transaction completes
    // Reset (48 clocks) + Presence (40 clocks) + Command (96 clocks) + 64 Slots (64 * 12 = 768 clocks)
    repeat (2000) @(posedge clk); #1;

    // Verify Slave received Command 0x33
    if (slave_cmd !== 8'h33) begin
      $display("FAIL: Slave did not receive command 0x33 (got 0x%02X)!", slave_cmd);
      $finish(1);
    end
    $display("  [PASS] Slave received Read ROM command 0x33.");

    // 4. Pop 64-bit ROM from Emulator RX FIFO via Host Interface
    $display("[Step 4] Popping 64-bit ROM words from RX FIFO via Host Interface...");
    host_pop_rx(rx_word0);
    host_pop_rx(rx_word1);

    $display("      RX FIFO Word 0: 0x%08X", rx_word0);
    $display("      RX FIFO Word 1: 0x%08X", rx_word1);

    // Expected:
    // Word 0: {0x23, 0x45, 0x67, 0x28} = 0x23456728
    // Word 1: {0x30, 0x00, 0x00, 0x01} = 0x30000001
    if (rx_word0 !== 32'h2345_6728) begin
      $display("FAIL: RX FIFO Word 0 mismatch! Expected 0x23456728, got 0x%08X", rx_word0);
      $finish(1);
    end
    $display("  [PASS] Word 0: Family 0x28 + Serial low (0x23456728) verified.");

    if (rx_word1 !== 32'h3000_0001) begin
      $display("FAIL: RX FIFO Word 1 mismatch! Expected 0x30000001, got 0x%08X", rx_word1);
      $finish(1);
    end
    $display("  [PASS] Word 1: Serial high + Dallas CRC 0x30 (0x30000001) verified.");

    // 5. Verify Core Status & SBB-01 Galois CRC Residue
    $display("[Step 5] Checking Core Status and SBB-01 Hardware CRC Residue...");
    host_read_csr(CSR_CORE_STATUS, core_status);
    $display("      CSR_CORE_STATUS: 0x%02X (trapped=%b)", core_status, core_status[1]);

    if (core_status[1] !== 1'b0) begin
      $display("FAIL: Core trapped! Microcode CRC validation branch failed!");
      $finish(1);
    end
    $display("  [PASS] Core executed cleanly without trap (CRC validation PASSED).");

    $display("\n==================================================================");
    $display("  REGRESS PASS: tb_onewire");
    $display("==================================================================");
    $finish(0);
  end

endmodule
