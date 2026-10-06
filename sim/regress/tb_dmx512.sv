// ============================================================================
// File: sim/regress/tb_dmx512.sv
// Description: Self-checking regression testbench for DMX512 / ANSI E1.11
//              Stage Lighting Protocol:
//              - SBB-04 Crossbar: CH0 -> uio[0] TX Serializer, push-pull output
//              - SBB-05 Timer 0: Bit time generation (250 kbaud timing)
//              - Break Generation: Dynamic frame length (22 bits low >= 88 us)
//              - Mark After Break (MAB): Idle mark high >= 2 bits (>= 8 us)
//              - 8N2 Slot Framing: 11 bits per slot (1 start bit, 8 data, 2 stop)
//              - Start Code (Slot 0): 0x00 (Dimmer / Intensity)
//              - 16 DMX Lighting Channels (Slots 1..16) verified with full 8N2 framing
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_dmx512;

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

  // DMX512 physical output pin on uio[0]
  wire dmx_line = uio_out[0];
  assign uio_in = 8'hFF;

  // Master Microcode
  task automatic load_dmx_microcode();
    begin
      // PC 0: branch_abs 0 if tx_fifo_empty
      host_write_sram(8'd0, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34));
      host_write_sram(8'd1, 64'd0);
      // PC 2: shift_load, tx_pop, timer0 start periodic
      host_write_sram(8'd2, (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14));
      // PC 3: branch_abs 3 if tx_frame_busy
      host_write_sram(8'd3, (64'd3 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34));
      host_write_sram(8'd4, 64'd0);
      // PC 5: branch_abs 0 always
      host_write_sram(8'd5, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34));
      host_write_sram(8'd6, 64'd0);
    end
  endtask

  // --------------------------------------------------------------------------
  // DMX512 Receiver Monitor Fixture
  // --------------------------------------------------------------------------
  int break_clocks = 0;
  int mab_clocks = 0;
  reg break_seen = 1'b0;
  reg mab_seen = 1'b0;
  reg [7:0] rx_slots [0:16]; // Slot 0 = Start code, Slots 1..16 = Channels
  int rx_slot_count = 0;

  task automatic run_dmx_receiver();
    int b;
    reg start_bit;
    reg stop_bit1, stop_bit2;
    reg [7:0] data_byte;
    begin
      // 1. Detect Break: low for >= 80 clocks (20 bit times @ 4 clocks/bit)
      while (dmx_line === 1'b1) @(posedge clk);
      break_clocks = 0;
      while (dmx_line === 1'b0) begin
        break_clocks = break_clocks + 1;
        @(posedge clk);
      end
      if (break_clocks >= 80) begin
        break_seen = 1'b1;
        $display("  [DMX RX] Break detected: %0d clocks (%0.1f bit times).",
                 break_clocks, break_clocks / 4.0);
      end

      // 2. Detect MAB: line returns high
      while (dmx_line === 1'b0) @(posedge clk);
      mab_seen = 1'b1;
      $display("  [DMX RX] Mark After Break (MAB) line high detected.");

      // 3. Receive 17 Slots (Start Code + 16 Channels) in 8N2 format
      for (rx_slot_count = 0; rx_slot_count <= 16; rx_slot_count = rx_slot_count + 1) begin
        // Wait for start bit falling edge
        while (dmx_line === 1'b1) @(posedge clk);

        // Middle of start bit (sample at +2 clocks)
        repeat (2) @(posedge clk);
        start_bit = dmx_line;
        if (start_bit !== 1'b0) begin
          $display("  [DMX RX FAIL] Slot %0d framing error: start bit is not 0 (got %b)!",
                   rx_slot_count, start_bit);
          $finish(1);
        end

        // Sample 8 data bits (each bit is 4 clocks wide)
        data_byte = 8'h00;
        for (b = 0; b < 8; b = b + 1) begin
          repeat (4) @(posedge clk);
          data_byte[b] = dmx_line;
        end

        // Sample 2 stop bits
        repeat (4) @(posedge clk);
        stop_bit1 = dmx_line;
        repeat (4) @(posedge clk);
        stop_bit2 = dmx_line;

        if (stop_bit1 !== 1'b1 || stop_bit2 !== 1'b1) begin
          $display("  [DMX RX FAIL] Slot %0d 8N2 stop bit violation: stop1=%b, stop2=%b!",
                   rx_slot_count, stop_bit1, stop_bit2);
          $finish(1);
        end

        rx_slots[rx_slot_count] = data_byte;
        if (rx_slot_count == 0) begin
          $display("  [DMX RX] Slot 0 (Start Code) received: 0x%02X (8N2 valid)", data_byte);
        end else begin
          $display("  [DMX RX] Slot %02d (Channel %02d): 0x%02X (8N2 valid)",
                   rx_slot_count, rx_slot_count, data_byte);
        end
      end
    end
  endtask

  // --------------------------------------------------------------------------
  // Main Verification Flow
  // --------------------------------------------------------------------------
  reg [7:0] test_channels [1:16];

  initial begin
    int i;
    logic [31:0] slot_word;

    // Define 16 lighting channel values
    test_channels[1]  = 8'hFF; // Full intensity
    test_channels[2]  = 8'h80; // 50% intensity
    test_channels[3]  = 8'h00; // 0% off
    test_channels[4]  = 8'h55; // Pattern
    test_channels[5]  = 8'hAA; // Pattern
    test_channels[6]  = 8'h12; // Channel 6
    test_channels[7]  = 8'h34; // Channel 7
    test_channels[8]  = 8'h56; // Channel 8
    test_channels[9]  = 8'h78; // Channel 9
    test_channels[10] = 8'h9A; // Channel 10
    test_channels[11] = 8'hBC; // Channel 11
    test_channels[12] = 8'hDE; // Channel 12
    test_channels[13] = 8'hF0; // Channel 13
    test_channels[14] = 8'h0F; // Channel 14
    test_channels[15] = 8'h33; // Channel 15
    test_channels[16] = 8'hCC; // Channel 16

    $display("==================================================================");
    $display("  tb_dmx512: ANSI E1.11 DMX512 Lighting Protocol Verification");
    $display("==================================================================");

    // Initial reset
    rst_n = 1'b0;
    ui_in = 8'h00;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk); #1;

    // 1. Configure Crossbar: CH0 -> uio[0] TX Serializer, Push-Pull Output (OE_SRC = 4)
    $display("[Step 1] Configuring SBB-04 Crossbar & SBB-05 Baud Rate...");
    host_write_csr(CSR_CH0_OUT_SRC, 8'd1);     // TX Serializer
    host_write_csr(CSR_CH0_OE_SRC, 8'd4);      // Fixed Output (Push-Pull)
    host_write_csr(CSR_IO_CROSSBAR_CH0, 8'd0); // Pin 25 / uio[0]

    // Timer 0: 4 clocks per bit (scaled for fast simulation)
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd4);
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER0_FRAC, 8'd0);

    // Shifter: Timer 0, LSB first
    host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h01);
    host_write_csr(CSR_DMA_CTRL, 8'h01); // TX flow control

    // Disable CAN and stuffer
    host_write_csr(CSR_LINE_MOD_CONFIG, 8'h00);
    host_write_csr(CSR_STUFFER_CONFIG, 8'h00);
    host_write_csr(CSR_CAN_CTRL, 8'h00);

    // Load microcode
    $display("[Step 2] Loading Master Microcode into SRAM...");
    load_dmx_microcode();

    // Start core
    host_write_csr(CSR_CORE_CTRL, 8'h01);

    // Fork the DMX512 receiver fixture
    fork
      run_dmx_receiver();
    join_none

    // 2. Transmit DMX Break: 22 bits low (22 * 4 clocks = 88 clocks)
    $display("[Step 3] Transmitting DMX512 Break (22 bit times low >= 88 us)...");
    host_write_csr(CSR_TX_FRAME_LEN, 8'd22);
    host_push_tx(32'h0000_0000);

    // Wait for Break to finish + MAB
    repeat (24 * 4) @(posedge clk);
    if (!break_seen) begin
      $display("FAIL: DMX Receiver did not detect Break pulse!");
      $finish(1);
    end
    $display("  [PASS] DMX Break detected.");

    // Transmit MAB: 2 bits high (2 * 4 clocks = 8 clocks)
    $display("[Step 4] Transmitting Mark After Break (MAB)...");
    host_write_csr(CSR_TX_FRAME_LEN, 8'd2);
    host_push_tx(32'h0000_0003); // 2 bits high
    repeat (4 * 4) @(posedge clk);

    if (!mab_seen) begin
      $display("FAIL: DMX Receiver did not detect MAB!");
      $finish(1);
    end
    $display("  [PASS] DMX MAB detected.");

    // 3. Transmit Start Code (Slot 0 = 0x00) and 16 Channels in 8N2 framing
    // 8N2 format: 11 bits: {2'b11 (stop), data[7:0], 1'b0 (start)}
    $display("[Step 5] Transmitting Start Code 0x00 & 16 DMX Channels (8N2)...");
    host_write_csr(CSR_TX_FRAME_LEN, 8'd11);

    // Slot 0: Start Code 0x00 -> word = (3 << 9) | (0 << 1) | 0 = 11'h600
    host_push_tx(32'h0000_0600);
    repeat (12 * 4) @(posedge clk);

    // Slots 1..16: Channels
    for (i = 1; i <= 16; i = i + 1) begin
      slot_word = (32'd3 << 9) | ((test_channels[i] & 32'hFF) << 1);
      host_push_tx(slot_word);
      repeat (12 * 4) @(posedge clk);
    end

    // 4. Verify received slots
    $display("[Step 6] Verifying Received DMX Slots...");
    if (rx_slots[0] !== 8'h00) begin
      $display("FAIL: Start Code mismatch! Expected 0x00, got 0x%02X", rx_slots[0]);
      $finish(1);
    end
    $display("  [PASS] Start Code 0x00 verified.");

    for (i = 1; i <= 16; i = i + 1) begin
      if (rx_slots[i] !== test_channels[i]) begin
        $display("FAIL: Channel %0d mismatch! Expected 0x%02X, got 0x%02X",
                 i, test_channels[i], rx_slots[i]);
        $finish(1);
      end
    end
    $display("  [PASS] All 16 DMX Lighting Channels verified identically.");

    $display("\n==================================================================");
    $display("  REGRESS PASS: tb_dmx512");
    $display("==================================================================");
    $finish(0);
  end

endmodule
