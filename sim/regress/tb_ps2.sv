// ============================================================================
// File: sim/regress/tb_ps2.sv
// Description: Full-core regression testbench for Bidirectional Open-Drain
//              PS/2 Host-to-Device & Device-to-Host Protocol on proto_core:
//              - Step 1: Host-to-Device Command 0xF4 (Enable Data Reporting,
//                        11-bit frame 0x05E8) with PS2_CLK inhibit + RTS +
//                        Device 11th-clock ACK
//              - Step 2: Device-to-Host 0xFA (ACK, 0x05F4) & 0x1C (Make 'A',
//                        0x0438) 11-bit frames with SBB-01 1-bit Galois LFSR
//                        hardware odd-parity verification (crc_valid = 1)
//              - Step 3: Negative parity fault injection (flipped parity bit ->
//                        crc_valid = 0 in Layer-1 status word)
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_ps2;

  localparam int T = 16; // Simulation clock divider for PS/2 timer

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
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

  // Open-Drain PS/2 Bus Model with Pull-Up Resistors:
  // uio[0] = PS2_CLK
  // uio[1] = PS2_DATA
  reg dev_clk_low  = 1'b0;
  reg dev_data_low = 1'b0;

  wire host_clk_low  = uio_oe[0] && !uio_out[0];
  wire host_data_low = uio_oe[1] && !uio_out[1];

  wire ps2_clk  = (host_clk_low  || dev_clk_low)  ? 1'b0 : 1'b1;
  wire ps2_data = (host_data_low || dev_data_low) ? 1'b0 : 1'b1;

  assign uio_in = {6'h3F, ps2_data, ps2_clk};

  // Host Bus Tasks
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

  // Device BFM: Receive 11-bit Host-to-Device Command after Inhibit + RTS
  task automatic device_receive_host_command(
      output int          inhibit_clocks,
      output bit          rts_seen,
      output logic [10:0] captured_frame
  );
    int b;
    begin
      inhibit_clocks = 0;
      rts_seen = 1'b0;
      captured_frame = 11'h0;

      // 1. Wait for host to pull PS2_CLK low (inhibit)
      while (ps2_clk !== 1'b0) @(posedge clk);
      while (ps2_clk === 1'b0) begin
        inhibit_clocks = inhibit_clocks + 1;
        @(posedge clk);
      end

      // 2. When PS2_CLK is released high, host must hold PS2_DATA low (Request-to-Send / Start=0)
      repeat (4) @(posedge clk);
      rts_seen = (ps2_data === 1'b0);

      // 3. Device generates 11 falling edges on PS2_CLK; samples bits 0..10 and drives ACK=0 on 11th bit
      for (b = 0; b < 11; b = b + 1) begin
        repeat (T) @(posedge clk);
        captured_frame[b] = ps2_data;
        dev_clk_low = 1'b1; // Falling edge of PS2_CLK shifts next host bit
        repeat (T) @(posedge clk);
        dev_clk_low = 1'b0;
      end

      // 4. Device pulls PS2_DATA low for ACK slot, then releases high
      repeat (4) @(posedge clk);
      dev_data_low = 1'b1;
      repeat (2 * T) @(posedge clk);
      dev_data_low = 1'b0;
      repeat (2 * T) @(posedge clk);
    end
  endtask

  // Device BFM: Transmit 11-bit Device-to-Host Frame (Start=0, Data[7:0], OddParity, Stop=1)
  task automatic device_send_frame(input logic [7:0] data_byte, input logic parity_bit);
    logic [10:0] frame11;
    int b;
    begin
      frame11 = {1'b1, parity_bit, data_byte, 1'b0};
      for (b = 0; b < 11; b = b + 1) begin
        dev_data_low = ~frame11[b];
        repeat (T) @(posedge clk);
        dev_clk_low = 1'b1; // Falling edge of PS2_CLK sampled by proto_core
        repeat (T) @(posedge clk);
        dev_clk_low = 1'b0;
      end
      dev_data_low = 1'b0;
      repeat (2 * T) @(posedge clk);
    end
  endtask

  int i, inh_clks;
  bit rts_ok;
  logic [10:0] host_frame;
  logic [31:0] rx_word, status_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_ps2: Bidirectional Open-Drain PS/2 Protocol Verification");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/ps2.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_DMA_CTRL, 8'h01);

    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    // ------------------------------------------------------------------------
    // Step 1: Host-to-Device Command 0xF4 (Enable Data Reporting -> 11b 0x05E8)
    // ------------------------------------------------------------------------
    $display("[Step 1] Transmitting Host-to-Device Command 0xF4 (Enable Data Reporting)...");
    fork
      host_push_tx(32'h0000_05E8);
      device_receive_host_command(inh_clks, rts_ok, host_frame);
    join

    check(inh_clks >= 3 * T && rts_ok,
          $sformatf("Host drove PS2_CLK low for %0d inhibit clocks and asserted RTS (PS2_DATA=0)", inh_clks));
    check(host_frame == 11'h5E8 && host_frame[8:1] == 8'hF4 && host_frame[9] == 1'b0 && host_frame[10] == 1'b1,
          $sformatf("Device captured 11-bit host frame 0x%03X (cmd=0x%02X, odd_parity=%0b, stop=%0b)",
                    host_frame, host_frame[8:1], host_frame[9], host_frame[10]));

    // ------------------------------------------------------------------------
    // Step 2: Device-to-Host 0xFA (ACK, odd parity=1 -> 0x7F4) & 0x1C (Make 'A', odd parity=0 -> 0x438)
    // ------------------------------------------------------------------------
    $display("[Step 2] Driving Device-to-Host 0xFA (ACK) and 0x1C (Make 'A') 11-bit frames...");
    device_send_frame(8'hFA, 1'b1); // 0xFA has 6 ones -> odd parity bit = 1 (11-bit word = 0x7F4)
    repeat (30) @(posedge clk);

    host_pop_rx_tagged(rx_word, is_st);
    check(!is_st && rx_word == 32'h0000_07F4 && rx_word[8:1] == 8'hFA,
          $sformatf("RX FIFO decoded 11-bit PS/2 ACK frame = 0x%03X (byte=0x%02X)", rx_word[10:0], rx_word[8:1]));

    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[31:24] == 8'h10 && status_word[14] == 1'b1,
          $sformatf("Layer-1 status confirms hardware odd-parity crc_valid=1 on 0xFA (0x%08X)", status_word));

    device_send_frame(8'h1C, 1'b0); // 0x1C has 3 ones -> odd parity bit = 0 (11-bit word = 0x438)
    repeat (30) @(posedge clk);

    host_pop_rx_tagged(rx_word, is_st);
    check(!is_st && rx_word == 32'h0000_0438 && rx_word[8:1] == 8'h1C,
          $sformatf("RX FIFO decoded 11-bit PS/2 Make 'A' frame = 0x%03X (byte=0x%02X)", rx_word[10:0], rx_word[8:1]));

    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[14] == 1'b1,
          $sformatf("Layer-1 status confirms hardware odd-parity crc_valid=1 on 0x1C (0x%08X)", status_word));

    // ------------------------------------------------------------------------
    // Step 3: Negative Parity Fault Injection (0x1C with bad parity=1 -> crc_valid=0)
    // ------------------------------------------------------------------------
    $display("[Step 3] Injecting corrupted PS/2 parity bit (0x1C with parity=1 -> crc_valid=0)...");
    device_send_frame(8'h1C, 1'b1);
    repeat (30) @(posedge clk);

    host_pop_rx_tagged(rx_word, is_st);
    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[14] == 1'b0,
          $sformatf("Hardware 1-bit Galois LFSR caught corrupted PS/2 parity (crc_valid=%0b)", status_word[14]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_ps2");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_ps2 (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #2000000;
    $display("REGRESS FAIL: tb_ps2 (timeout)");
    $finish(1);
  end

endmodule
`default_nettype wire
