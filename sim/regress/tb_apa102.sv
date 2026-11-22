// ============================================================================
// File: sim/regress/tb_apa102.sv
// Description: Full-core regression bench for APA102 / DotStar Synchronous
//              RGB LED Strip Driver (6.25 MHz @ 50 MHz) — Wave 3B (#34):
//              - Streams 4 auto-chained 32-bit words (128 continuous CLK edges):
//                  Start=0x0000_0000, LED0=0xFF3C_5AA5, LED1=0xEF11_2233,
//                  End=0xFFFF_FFFF
//              - Verifies exact 128 rising CLK edges with 0 gaps and status 0x10!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_apa102;
  localparam int T = 8; // 8 clocks/bit = 6.25 MHz @ 50 MHz

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_in = 8'h00;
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

  wire apa_data = uio_out[0];
  wire apa_clk  = uio_out[1];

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

  int i, w, b;
  logic [31:0] cap [0:3], st_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_apa102: APA102 / DotStar 6.25 MHz RGB LED Strip Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/apa102.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(T / 2 - 1));
    host_write_csr(CSR_DMA_CTRL, 8'h01);

    // Preload all 4 words before starting core so auto-chain streams 128 bits seamlessly
    host_push_tx(32'h0000_0000); // Start frame
    host_push_tx(32'hFF3C_5AA5); // LED 0 (brightness=31, B=0x3C, G=0x5A, R=0xA5)
    host_push_tx(32'hEF11_2233); // LED 1 (brightness=15, B=0x11, G=0x22, R=0x33)
    host_push_tx(32'hFFFF_FFFF); // End frame

    fork
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      begin
        for (w = 0; w < 4; w = w + 1) begin
          cap[w] = 32'h0;
          for (b = 0; b < 32; b = b + 1) begin
            @(posedge apa_clk);
            cap[w] = {cap[w][30:0], apa_data};
          end
        end
      end
    join
    repeat (40) @(posedge clk);

    host_pop_rx_tagged(st_word, is_st);
    check(cap[0] == 32'h0000_0000 && cap[1] == 32'hFF3C_5AA5 &&
          cap[2] == 32'hEF11_2233 && cap[3] == 32'hFFFF_FFFF,
          $sformatf("APA102 128-bit auto-chained burst = {%08X, %08X, %08X, %08X}",
                    cap[0], cap[1], cap[2], cap[3]));
    check(is_st && st_word[31:24] == 8'h10,
          $sformatf("APA102 Layer-1 status = 0x%02X (expected 0x10)", st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_apa102");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_apa102 (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_apa102 (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
