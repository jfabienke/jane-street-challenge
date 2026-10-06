// ============================================================================
// File: sim/regress/tb_lin.sv
// Description: Self-checking regression testbench for LIN 2.2A / ISO 17987
//              Local Interconnect Network master frame transmission:
//              - 13-bit dominant Synch Break
//              - 1-bit recessive Break Delimiter
//              - Synch Field byte 0x55 (8N1)
//              - Protected Identifier (PID 0xA3: ID 0x23 + parity P0=0, P1=1)
//              - 4 Data Bytes (0x11, 0x22, 0x33, 0x44)
//              - Enhanced Checksum (0xB1, inverted sum with carry over PID + Data)
//              Verified on proto_core with SBB-01, SBB-04, SBB-05, and SBB-07.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_lin;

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

  // Wire loopback: uio[0] TX looped to uio[1] RX
  wire lin_bus = uio_out[0];
  assign uio_in[0] = lin_bus;
  assign uio_in[1] = lin_bus;
  assign uio_in[7:2] = 6'h3F;

  // LIN Frame parameters
  localparam T = 16; // clocks per bit

  // --------------------------------------------------------------------------
  // Wire Monitoring and LIN Protocol Checking Task
  // --------------------------------------------------------------------------
  reg [7:0] rx_bytes [0:15];
  int rx_byte_cnt = 0;
  int break_clocks = 0;
  int delim_clocks = 0;

  task automatic monitor_lin_frame();
    int low_cnt, high_cnt;
    int b;
    reg [7:0] cur_byte;
    begin
      // 1. Wait for Break (line falling dominant)
      while (lin_bus !== 1'b0) @(posedge clk);
      low_cnt = 0;
      while (lin_bus === 1'b0) begin
        low_cnt = low_cnt + 1;
        @(posedge clk);
      end
      break_clocks = low_cnt;
      $display("  [Monitor] Synch Break detected: %0d clocks (%.2f bit times)",
               break_clocks, real'(break_clocks) / real'(T));

      // 2. Measure Break Delimiter (line high before start bit of 0x55)
      high_cnt = 0;
      while (lin_bus === 1'b1) begin
        high_cnt = high_cnt + 1;
        @(posedge clk);
      end
      delim_clocks = high_cnt;
      $display("  [Monitor] Break Delimiter detected: %0d clocks (%.2f bit times)",
               delim_clocks, real'(delim_clocks) / real'(T));

      // 3. Receive 7 UART bytes: Synch (0x55), PID, Data0..3, Checksum
      for (int i = 0; i < 7; i = i + 1) begin
        // Already at Start bit falling edge
        // Sample in the middle of each of the 8 data bits
        repeat (T + (T/2)) @(posedge clk); // skip start bit and reach middle of bit 0
        cur_byte = 8'h00;
        for (b = 0; b < 8; b = b + 1) begin
          cur_byte[b] = lin_bus;
          if (b < 7) repeat (T) @(posedge clk);
        end
        // Move past stop bit
        repeat (T) @(posedge clk);
        rx_bytes[i] = cur_byte;
        rx_byte_cnt = rx_byte_cnt + 1;
        $display("  [Monitor] Byte %0d received: 0x%02X", i, cur_byte);

        // Wait for next start bit (unless last byte)
        if (i < 6) begin
          while (lin_bus !== 1'b0) @(posedge clk);
        end
      end
    end
  endtask

  // --------------------------------------------------------------------------
  // Main Verification Flow
  // --------------------------------------------------------------------------
  initial begin
    int i;
    reg [7:0] pid, d0, d1, d2, d3, cs;
    int sum;

    $display("==================================================================");
    $display("  tb_lin: LIN 2.2A / ISO 17987 Protocol Master Frame Verification");
    $display("==================================================================");

    // Initial reset
    rst_n = 1'b0;
    ui_in = 8'h00;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk); #1;

    // 1. Configure SBB-05 Timers for LIN bit rate (T=16 clocks/bit)
    $display("[Step 1] Configuring SBB-05 Timers and SBB-04 Crossbar...");
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER0_FRAC, 8'd0);

    // CH0 -> uio[0] TX: driven output (OUT_SRC = 1 for TX serializer, OE_SRC = 4 fixed output)
    host_write_csr(CSR_CH0_OUT_SRC, 8'd1);
    host_write_csr(CSR_CH0_OE_SRC, 8'd4);
    host_write_csr(CSR_IO_CROSSBAR_CH0, 8'd0);

    // 2. Program Microcode for Autonomous LIN Transmission
    // Microcode Program:
    // PC 0: branch_abs 0 if tx_fifo_empty
    // PC 1: NOP
    // PC 2: shift_load, tx_pop, timer0 start periodic
    // PC 3: branch_abs 3 if tx_frame_busy
    // PC 4: NOP
    // PC 5: branch_abs 0 always
    // PC 6: NOP
    $display("[Step 2] Loading LIN Transmit microcode engine into SRAM...");
    host_write_sram(8'd0, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34)); // branch_abs 0 if empty
    host_write_sram(8'd1, 64'd0);
    host_write_sram(8'd2, (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14)); // load, pop, timer start
    host_write_sram(8'd3, (64'd3 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34)); // branch_abs 3 if busy
    host_write_sram(8'd4, 64'd0);
    host_write_sram(8'd5, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34));  // loop back
    host_write_sram(8'd6, 64'd0);

    // Set TX Shifter: Timer 0 clocked, LSB first
    host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h01);
    host_write_csr(CSR_DMA_CTRL, 8'h01); // TX flow control

    // Start Core
    host_write_csr(CSR_CORE_CTRL, 8'h01);

    // 3. Prepare LIN Frame Data
    // ID = 0x23 (35). Parity P0 = 0, P1 = 1 -> PID = 0xA3
    pid = 8'hA3;
    d0  = 8'h11;
    d1  = 8'h22;
    d2  = 8'h33;
    d3  = 8'h44;

    // LIN Enhanced Checksum: sum over PID + Data0..3 with carry wrap-around
    sum = int'(pid) + int'(d0) + int'(d1) + int'(d2) + int'(d3);
    while (sum > 255) sum = (sum & 8'hFF) + (sum >> 8);
    cs = ~8'(sum);

    $display("[Step 3] Transmitting LIN Master Frame:");
    $display("         PID: 0x%02X (ID=0x23, P0=0, P1=1)", pid);
    $display("         Data: 0x%02X 0x%02X 0x%02X 0x%02X", d0, d1, d2, d3);
    $display("         Enhanced Checksum: 0x%02X", cs);

    // Start background wire monitor
    fork
      monitor_lin_frame();
    join_none

    // 4. Send 13-bit Synch Break + Delimiter
    // Send 13 dominant zero bits
    host_write_csr(CSR_TX_FRAME_LEN, 8'd13);
    host_push_tx(32'h0000_0000);

    // Wait until Break finishes + 2 bit delimiter
    repeat (16 * T) @(posedge clk);

    // 5. Send UART Fields (10-bit 8N1 frames: 1 start + 8 data + 1 stop)
    host_write_csr(CSR_TX_FRAME_LEN, 8'd10);

    // Helper function for 8N1 word: (1 << 9) | (byte << 1) | 0
    host_push_tx(32'((1 << 9) | (8'h55 << 1))); // Synch Field (0x55)
    host_push_tx(32'((1 << 9) | (pid << 1)));   // PID (0xA3)
    host_push_tx(32'((1 << 9) | (d0 << 1)));    // Data 0
    host_push_tx(32'((1 << 9) | (d1 << 1)));    // Data 1
    host_push_tx(32'((1 << 9) | (d2 << 1)));    // Data 2
    host_push_tx(32'((1 << 9) | (d3 << 1)));    // Data 3
    host_push_tx(32'((1 << 9) | (cs << 1)));    // Enhanced Checksum

    // Wait for frame to finish
    repeat (100 * T) @(posedge clk);

    // 6. Verify Results
    $display("\n[Step 4] Verifying LIN Frame Invariants:");

    // Verify Break: at least 13 bit times
    if (break_clocks < 13 * T) begin
      $display("FAIL: LIN Synch Break too short (%0d clocks, expected >= %0d)", break_clocks, 13 * T);
      $finish(1);
    end
    $display("  [PASS] Synch Break length valid (>= 13 bit times).");

    // Verify Delimiter: at least 1 bit time
    if (delim_clocks < T) begin
      $display("FAIL: LIN Break Delimiter too short (%0d clocks, expected >= %0d)", delim_clocks, T);
      $finish(1);
    end
    $display("  [PASS] Break Delimiter length valid (>= 1 bit time).");

    // Verify Byte Count
    if (rx_byte_cnt != 7) begin
      $display("FAIL: Received %0d bytes, expected 7 (Synch, PID, 4 Data, Checksum)", rx_byte_cnt);
      $finish(1);
    end
    $display("  [PASS] All 7 frame bytes received.");

    // Verify Synch Byte
    if (rx_bytes[0] !== 8'h55) begin
      $display("FAIL: Synch byte mismatch! Got 0x%02X, expected 0x55", rx_bytes[0]);
      $finish(1);
    end
    $display("  [PASS] Synch Field 0x55 exact match.");

    // Verify PID
    if (rx_bytes[1] !== pid) begin
      $display("FAIL: PID mismatch! Got 0x%02X, expected 0x%02X", rx_bytes[1], pid);
      $finish(1);
    end
    $display("  [PASS] Protected Identifier 0x%02X exact match.", pid);

    // Verify Data
    if (rx_bytes[2] !== d0 || rx_bytes[3] !== d1 || rx_bytes[4] !== d2 || rx_bytes[5] !== d3) begin
      $display("FAIL: Data bytes mismatch! Got 0x%02X 0x%02X 0x%02X 0x%02X, expected 0x%02X 0x%02X 0x%02X 0x%02X",
               rx_bytes[2], rx_bytes[3], rx_bytes[4], rx_bytes[5], d0, d1, d2, d3);
      $finish(1);
    end
    $display("  [PASS] 4 Data Bytes exact match (0x11 0x22 0x33 0x44).");

    // Verify Checksum
    if (rx_bytes[6] !== cs) begin
      $display("FAIL: Enhanced Checksum mismatch! Got 0x%02X, expected 0x%02X", rx_bytes[6], cs);
      $finish(1);
    end
    $display("  [PASS] Enhanced Checksum 0x%02X exact match.", cs);

    $display("\n==================================================================");
    $display("  REGRESS PASS: tb_lin");
    $display("==================================================================");
    $finish(0);
  end

endmodule
