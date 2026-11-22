// ============================================================================
// File: sim/regress/tb_rc5_ir.sv
// Description: Full-core regression bench for Philips RC-5 Infrared Transceiver
//              (14-bit Manchester Biphase TX & Self-Clocked RX) — Wave 2B (#25):
//              - Step 1 (TX): Sends 14-bit RC-5 word 0x394C (S1=1, S2=1, T=1,
//                Addr=5, Cmd=12) on uio[0], independently verifies all 14 IEEE
//                802.3 Manchester transitions (1=L->H, 0=H->L) and status 0x11.
//              - Step 2 (RX): Drives 14-bit Manchester RC-5 word 0x34EA (S1=1,
//                S2=1, T=0, Addr=19, Cmd=42) onto uio_in[5], verifies SBB-02
//                self-clocked decoder captures exact 0x34EA + status 0x10!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_rc5_ir;
  localparam int T = 16;

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  reg  rx_pin = 1'b1;
  wire [7:0] uio_in = {2'b11, rx_pin, 5'b11111};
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

  // Drive 14-bit Manchester RC-5 frame (1 = L->H, 0 = H->L) onto rx_pin
  task automatic drive_rc5_rx(input logic [13:0] frame);
    int b;
    begin
      rx_pin = 1'b1;
      repeat (4 * T) @(posedge clk);
      for (b = 13; b >= 0; b = b - 1) begin
        rx_pin = frame[b] ? 1'b0 : 1'b1;
        repeat (T / 2) @(posedge clk);
        rx_pin = frame[b] ? 1'b1 : 1'b0;
        repeat (T / 2) @(posedge clk);
      end
      rx_pin = 1'b1;
      repeat (4 * T) @(posedge clk);
    end
  endtask

  int i, b, merrs;
  logic [13:0] tx_rc5, dec_tx, rx_rc5;
  logic h1, h2;
  logic [31:0] rx_word, st_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_rc5_ir: Philips RC-5 14-Bit Manchester IR Transceiver Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/rc5_ir.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(T / 2 - 1));
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    // Step 1: TX RC-5 {S1=1, S2=1, T=1, Addr=5, Cmd=12} = 14'h394C
    tx_rc5 = {2'b11, 1'b1, 5'd5, 6'd12};
    dec_tx = 14'h0;
    merrs  = 0;
    fork
      host_push_tx({tx_rc5, 18'h0});
      begin
        // Wait for falling start edge of S1=1 (L->H from idle HIGH)
        while (uio_out[0] !== 1'b0) @(posedge clk);
        for (b = 0; b < 14; b = b + 1) begin
          repeat (T / 4) @(posedge clk);
          h1 = uio_out[0];
          repeat (T / 2) @(posedge clk);
          h2 = uio_out[0];
          repeat (T - 3 * T / 4) @(posedge clk);
          if (h1 === 1'b0 && h2 === 1'b1)      dec_tx = {dec_tx[12:0], 1'b1};
          else if (h1 === 1'b1 && h2 === 1'b0) dec_tx = {dec_tx[12:0], 1'b0};
          else                                 merrs = merrs + 1;
        end
      end
    join
    repeat (40) @(posedge clk);
    host_pop_rx_tagged(st_word, is_st);
    check(merrs == 0 && dec_tx == tx_rc5 && is_st && st_word[31:24] == 8'h11,
          $sformatf("RC-5 TX 14-bit Manchester = 0x%04X (expected 0x%04X, errs=%0d, st=0x%02X)",
                    dec_tx, tx_rc5, merrs, st_word[31:24]));

    // Step 2: RX RC-5 {S1=1, S2=1, T=0, Addr=19, Cmd=42} = 14'h34EA
    rx_rc5 = {2'b11, 1'b0, 5'd19, 6'd42};
    drive_rc5_rx(rx_rc5);
    repeat (40) @(posedge clk);
    host_pop_rx_tagged(rx_word, is_st);
    check(!is_st && rx_word == {18'h0, rx_rc5},
          $sformatf("RC-5 RX self-clocked Manchester = 0x%04X (expected 0x%04X)", rx_word[13:0], rx_rc5));
    host_pop_rx_tagged(st_word, is_st);
    check(is_st && st_word[31:24] == 8'h10,
          $sformatf("RC-5 RX Layer-1 status = 0x%02X (expected 0x10)", st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_rc5_ir");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_rc5_ir (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_rc5_ir (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
