// ============================================================================
// File: sim/regress/tb_spi_target.sv
// Description: Full-core regression bench for SPI Mode 0 Target (Responder) —
//              Post-Freeze Wave 3A Protocol (#29):
//              - Verifies MISO (uio[0]) is Hi-Z (uio_oe[0]==0) when CS#==1
//              - External SPI Master clocks 2-byte Mode 0 burst (MOSI=0x9F,0x55)
//              - Verifies Master receives preloaded MISO (0xA5, 0x3C), Target
//                RX FIFO captures (0x9F, 0x55), MISO returns to Hi-Z on CS#↑,
//                and Layer-1 status = 0x10!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_spi_target;
  localparam int T_HALF = 8; // SCLK half-period = 8 clocks (16 clocks/bit = 3.125 MHz)

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  reg  mst_sclk = 1'b0;
  reg  mst_cs_n = 1'b1;
  reg  mst_mosi = 1'b0;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;
  wire [7:0] uio_in = {4'b0000, mst_mosi, mst_cs_n, mst_sclk, (uio_oe[0] ? uio_out[0] : 1'b1)};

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

  // External SPI Mode 0 Master: launches MOSI before SCLK↑, samples MISO on SCLK↑
  task automatic spi_master_xfer_byte(input logic [7:0] tx_b, output logic [7:0] rx_b);
    int b;
    begin
      rx_b = 8'h00;
      for (b = 7; b >= 0; b = b - 1) begin
        mst_mosi = tx_b[b];
        mst_sclk = 1'b0;
        repeat (T_HALF) @(posedge clk);
        mst_sclk = 1'b1;
        rx_b = {rx_b[6:0], (uio_oe[0] ? uio_out[0] : 1'b1)};
        repeat (T_HALF) @(posedge clk);
      end
      mst_sclk = 1'b0;
    end
  endtask

  int i;
  logic [7:0] miso0, miso1;
  logic [31:0] r0, r1, st_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_spi_target: Autonomous SPI Mode 0 Target (Responder) Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/spi_target.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_push_tx({8'hA5, 24'h0});
    host_push_tx({8'h3C, 24'h0});
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    check(uio_oe[0] === 1'b0, "Idle MISO is Hi-Z (uio_oe[0] == 0) while CS# == 1");

    // External SPI Master selects Target (CS#=0) and clocks 2-byte burst
    mst_cs_n = 1'b0;
    repeat (20) @(posedge clk); // CS#-to-first-SCLK setup time
    spi_master_xfer_byte(8'h9F, miso0);
    repeat (20) @(posedge clk); // Inter-byte gap for target to load byte 1
    spi_master_xfer_byte(8'h55, miso1);
    repeat (12) @(posedge clk);
    mst_cs_n = 1'b1;
    repeat (30) @(posedge clk);

    check(uio_oe[0] === 1'b0, "MISO cleanly returned to Hi-Z after CS# deassertion");
    check(miso0 == 8'hA5 && miso1 == 8'h3C,
          $sformatf("SPI Master received MISO burst = {0x%02X, 0x%02X} (expected {0xA5, 0x3C})", miso0, miso1));

    host_pop_rx_tagged(r0, is_st);
    host_pop_rx_tagged(r1, is_st);
    host_pop_rx_tagged(st_word, is_st);
    check(r0[7:0] == 8'h9F && r1[7:0] == 8'h55 && is_st && st_word[31:24] == 8'h10,
          $sformatf("Target RX FIFO captured MOSI = {0x%02X, 0x%02X}, status = 0x%02X",
                    r0[7:0], r1[7:0], st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_spi_target");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_spi_target (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_spi_target (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
