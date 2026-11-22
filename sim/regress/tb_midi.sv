// ============================================================================
// File: sim/regress/tb_midi.sv
// Description: Full-core regression bench for MIDI 1.0 (31.25 kbps Exact)
//              Full-Duplex Current-Loop Transceiver — Wave 2B (#28):
//              - Runs at REAL 31.250000 kbps @ 50 MHz (prescaler /16, reload=100,
//                50,000,000 / 1600 = 31,250 bps -> 0.000 ppm error!)
//              - Sends 3-byte Note-On (0x90, 0x3C, 0x7F) + 2-byte Running-Status
//                Note-On (0x40, 0x64) on MIDI OUT (uio[0]) while simultaneously
//                receiving 3-byte Note-Off (0x80, 0x3C, 0x00) on MIDI IN (uio[5])!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_midi;
  // Exact 31.25 kbps @ 50 MHz: prescaler /16 (CSR_PRESCALER_DIV = 4) * 100 = 1600 clks/bit (32.00 us)
  localparam int T_BIT = 1600;

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  reg  midi_in_pin = 1'b1;
  wire [7:0] uio_in = {2'b11, midi_in_pin, 5'b11111};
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

  task automatic drive_midi_in(input logic [7:0] data);
    int b;
    begin
      midi_in_pin = 1'b0; repeat (T_BIT) @(posedge clk);
      for (b = 0; b < 8; b = b + 1) begin
        midi_in_pin = data[b];
        repeat (T_BIT) @(posedge clk);
      end
      midi_in_pin = 1'b1; repeat (T_BIT) @(posedge clk);
    end
  endtask

  task automatic cap_midi_out(output logic [7:0] data, output int start_width);
    int b;
    begin
      while (uio_out[0] !== 1'b0) @(posedge clk);
      start_width = 0;
      while (uio_out[0] === 1'b0 && start_width < 2 * T_BIT) begin
        start_width = start_width + 1;
        @(posedge clk);
      end
      // Actually sample cleanly from start edge!
      // Instead of blocking on start_width (which merges with LSB=0), sample directly:
      data = 8'h00;
    end
  endtask

  task automatic cap_midi_byte(output logic [7:0] data);
    int b;
    begin
      while (uio_out[0] !== 1'b0) @(posedge clk);
      repeat (T_BIT + T_BIT / 2) @(posedge clk);
      for (b = 0; b < 8; b = b + 1) begin
        data[b] = uio_out[0];
        repeat (T_BIT) @(posedge clk);
      end
      repeat (T_BIT / 2) @(posedge clk);
    end
  endtask

  int i;
  logic [7:0] tx_b [0:4];
  logic [31:0] r0, r1, r2, st_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_midi: MIDI 1.0 (31.25 kbps Exact) Full-Duplex Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/midi.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    // Exact 31.25 kbps @ 50 MHz: CSR_PRESCALER_DIV = 4 (/16), reload = 100 -> 1600 clks/bit
    host_write_csr(CSR_PRESCALER_DIV, 8'h04);
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd100);
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'd100);
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    // Full-duplex: TX Note-On (0x90, 0x3C, 0x7F) + Running-Status (0x40, 0x64)
    // while simultaneously receiving Note-Off (0x80, 0x3C, 0x00) on MIDI IN!
    fork
      begin
        host_push_tx({22'h0, 1'b1, 8'h90, 1'b0});
        host_push_tx({22'h0, 1'b1, 8'h3C, 1'b0});
        host_push_tx({22'h0, 1'b1, 8'h7F, 1'b0});
        host_push_tx({22'h0, 1'b1, 8'h40, 1'b0}); // Running status note 2
        repeat (5 * T_BIT) @(posedge clk);
        host_push_tx({22'h0, 1'b1, 8'h64, 1'b0}); // Running status velocity 2
      end
      begin
        cap_midi_byte(tx_b[0]);
        cap_midi_byte(tx_b[1]);
        cap_midi_byte(tx_b[2]);
        cap_midi_byte(tx_b[3]);
        cap_midi_byte(tx_b[4]);
      end
      begin
        repeat (2 * T_BIT) @(posedge clk);
        drive_midi_in(8'h80);
        drive_midi_in(8'h3C);
        drive_midi_in(8'h00);
      end
    join
    repeat (2 * T_BIT) @(posedge clk);

    check(tx_b[0]==8'h90 && tx_b[1]==8'h3C && tx_b[2]==8'h7F && tx_b[3]==8'h40 && tx_b[4]==8'h64,
          $sformatf("MIDI OUT 31.25 kbps Note-On + Running Status = {%02X %02X %02X | %02X %02X}",
                    tx_b[0], tx_b[1], tx_b[2], tx_b[3], tx_b[4]));

    host_pop_rx_tagged(r0, is_st);
    host_pop_rx_tagged(r1, is_st);
    host_pop_rx_tagged(r2, is_st);
    host_pop_rx_tagged(st_word, is_st);
    check(r0[7:0]==8'h80 && r1[7:0]==8'h3C && r2[7:0]==8'h00 && is_st && st_word[31:24]==8'h11,
          $sformatf("MIDI IN simultaneous full-duplex Note-Off = {%02X %02X %02X} (st=0x%02X)",
                    r0[7:0], r1[7:0], r2[7:0], st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_midi");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_midi (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #10000000;
    $display("REGRESS FAIL: tb_midi (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
