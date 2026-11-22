// ============================================================================
// File: sim/regress/tb_iso7816.sv
// Description: Full-core regression bench for ISO/IEC 7816-3 Contact Smartcard
//              T=0 Single-Wire Open-Drain Transceiver — Wave 2B (#26):
//              - Step 1 (TX ACK): Sends INS=0xA4 (even parity P=1) open-drain
//                on uio[0], verifies open-drain compliance, 10b frame + ACK 0x10
//              - Step 2 (TX NACK): Sends 0x55 while Smartcard BFM pulls I/O LOW
//                during guard time (10.5..12 ETU) -> verifies NACK status 0x02!
//              - Step 3 (RX ATR): Smartcard drives ATR TS=0x3B (even parity P=0)
//                -> verifies RX FIFO captures 9-bit {P=0, 0x3B} + status 0x11!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_iso7816;
  localparam int T = 16; // 1 ETU = 16 clocks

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

  // Open-drain single-wire ISO 7816-3 I/O bus with external pull-up
  reg card_pull_low = 1'b0;
  wire io_bus = (uio_oe[0] && !uio_out[0]) ? 1'b0 : (card_pull_low ? 1'b0 : 1'b1);
  assign uio_in = {7'h7F, io_bus};

  // Monitor strict open-drain compliance (host must never drive push-pull HIGH)
  int od_violations = 0;
  always @(posedge clk) begin
    if (rst_n && core_run && uio_oe[0] && uio_out[0]) od_violations <= od_violations + 1;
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

  // Smartcard BFM receiver: captures 10-bit T=0 char & optionally drives T=0 NACK at 10.5 ETU
  task automatic card_rx_t0(input bit send_nack, output logic [7:0] cap_byte, output logic cap_par);
    int b;
    begin
      while (io_bus !== 1'b0) @(posedge clk); // Wait for start bit
      repeat (T + T / 2) @(posedge clk);      // Center of bit 0
      for (b = 0; b < 8; b = b + 1) begin
        cap_byte[b] = io_bus;
        repeat (T) @(posedge clk);
      end
      cap_par = io_bus;                       // Center of parity bit (9.5 ETU)
      if (send_nack) begin
        repeat (T) @(posedge clk);            // 10.5 ETU: pull I/O LOW for 1.5 ETU NACK
        card_pull_low = 1'b1;
        repeat (T + T / 2) @(posedge clk);
        card_pull_low = 1'b0;
      end
    end
  endtask

  // Smartcard BFM transmitter: drives 10-bit T=0 char {P, Data[7:0], Start=0} + 2-ETU guard
  task automatic card_tx_t0(input logic [7:0] data);
    logic par;
    int b;
    begin
      par = ^data; // Even parity
      card_pull_low = 1'b1; repeat (T) @(posedge clk); // Start bit = 0
      for (b = 0; b < 8; b = b + 1) begin
        card_pull_low = ~data[b];
        repeat (T) @(posedge clk);
      end
      card_pull_low = ~par; repeat (T) @(posedge clk); // Even parity bit
      card_pull_low = 1'b0; repeat (3 * T) @(posedge clk); // Guard time HIGH
    end
  endtask

  int i;
  logic [7:0] cap_b;
  logic cap_p;
  logic [31:0] rx_word, st_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_iso7816: ISO/IEC 7816-3 Contact Smartcard T=0 Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/iso7816.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
    host_write_csr(CSR_CH0_OE_SRC, 8'h01); // Release uio[0] open-drain before starting core
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    // Step 1: TX INS=0xA4 (even parity = ^0xA4 = 1) -> Card ACKs
    fork
      host_push_tx({22'h0, 1'b1, 8'hA4, 1'b0});
      card_rx_t0(1'b0, cap_b, cap_p);
    join
    repeat (5 * T) @(posedge clk);
    host_pop_rx_tagged(st_word, is_st);
    check(cap_b == 8'hA4 && cap_p == 1'b1 && is_st && st_word[31:24] == 8'h10,
          $sformatf("ISO 7816-3 TX ACK: byte=0x%02X, even_par=%0b, st=0x%02X", cap_b, cap_p, st_word[31:24]));

    // Step 2: TX 0x55 (even parity = ^0x55 = 0) -> Card pulls LOW NACK at 10.5 ETU!
    fork
      host_push_tx({22'h0, 1'b0, 8'h55, 1'b0});
      card_rx_t0(1'b1, cap_b, cap_p);
    join
    repeat (5 * T) @(posedge clk);
    host_pop_rx_tagged(st_word, is_st);
    check(cap_b == 8'h55 && cap_p == 1'b0 && is_st && st_word[31:24] == 8'h02,
          $sformatf("ISO 7816-3 TX NACK detected: byte=0x%02X, st=0x%02X (expected 0x02)", cap_b, st_word[31:24]));

    // Step 3: Card sends ATR TS=0x3B (5 ones -> even parity P=1) -> Host RX captures {P=1, 0x3B} = 0x13B
    card_tx_t0(8'h3B);
    repeat (3 * T) @(posedge clk);
    host_pop_rx_tagged(rx_word, is_st);
    check(!is_st && rx_word == 32'h0000_013B,
          $sformatf("ISO 7816-3 RX ATR TS = 0x%03X (expected 0x13B, P=1)", rx_word[8:0]));
    host_pop_rx_tagged(st_word, is_st);
    check(is_st && st_word[31:24] == 8'h11,
          $sformatf("ISO 7816-3 RX Layer-1 status = 0x%02X (expected 0x11)", st_word[31:24]));
    check(od_violations == 0, $sformatf("Strict open-drain compliance (violations=%0d)", od_violations));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_iso7816");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_iso7816 (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_iso7816 (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
