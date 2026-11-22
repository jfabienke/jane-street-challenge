// ============================================================================
// File: sim/regress/tb_i2s_audio.sv
// Description: Full-core regression bench for Philips I2S Full-Duplex Stereo
//              Audio Transceiver — Post-Freeze Wave 2A Protocol (#23):
//              - Verifies exact 1-BCLK Philips I2S LRCK/WS lead before MSB
//              - Streams 2 stereo frames (L=0x5A3C/R=0xC3A5, L=0x1234/R=0xBEEF)
//              - Simultaneous full-duplex CODEC BFM drives SDIN on uio[3]
//                (L=0xDEAD/R=0xFACE, L=0x1357/R=0x2468) -> verifies RX FIFO
//                capture and Layer-1 status 0x10!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_i2s_audio;
  localparam int T = 16;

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

  wire sdout_bus = uio_oe[0] ? uio_out[0] : 1'b0;
  wire bclk_bus  = uio_oe[1] ? uio_out[1] : 1'b0;
  wire lrck_bus  = uio_oe[2] ? uio_out[2] : 1'b0;
  reg  sdin_drv  = 1'b0;
  assign uio_in  = {4'b0000, sdin_drv, lrck_bus, bclk_bus, sdout_bus};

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

  // Philips I2S CODEC BFM: 1-BCLK LRCK lead + 16-bit full-duplex channel
  task automatic run_i2s_channel(
      input  bit          exp_lrck,
      input  logic [15:0] rx_sample,
      output logic [15:0] cap_tx,
      output bit          lrck_ok
  );
    int c;
    begin
      cap_tx  = 16'h0;
      lrck_ok = 1'b1;
      // 1-BCLK Philips I2S lead clock: LRCK must already equal exp_lrck
      @(posedge bclk_bus);
      if (lrck_bus !== exp_lrck) lrck_ok = 1'b0;
      @(posedge clk);
      sdin_drv = rx_sample[15]; // Launch MSB for next rising BCLK

      for (c = 0; c < 16; c = c + 1) begin
        @(posedge bclk_bus);
        if (lrck_bus !== exp_lrck) lrck_ok = 1'b0;
        cap_tx = {cap_tx[14:0], sdout_bus};
        @(posedge clk);
        sdin_drv = (c < 15) ? rx_sample[14 - c] : 1'b0;
      end
      @(negedge bclk_bus);
    end
  endtask

  int i;
  logic [15:0] cap_l, cap_r;
  bit lrck_l_ok, lrck_r_ok;
  logic [31:0] rx_l, rx_r, st_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_i2s_audio: Philips I2S Full-Duplex Stereo Audio Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/i2s_audio.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(T / 2 - 1));
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    // Stereo Frame 0: TX (0x5A3C, 0xC3A5), RX (0xDEAD, 0xFACE)
    fork
      begin
        host_push_tx({16'h5A3C, 16'h0000});
        host_push_tx({16'hC3A5, 16'h0000});
      end
      begin
        run_i2s_channel(1'b0, 16'hDEAD, cap_l, lrck_l_ok);
        run_i2s_channel(1'b1, 16'hFACE, cap_r, lrck_r_ok);
      end
    join
    repeat (40) @(posedge clk);

    check(lrck_l_ok && cap_l == 16'h5A3C,
          $sformatf("Stereo Frame 0 Left TX = 0x%04X (1-BCLK LRCK=0 lead=%0b)", cap_l, lrck_l_ok));
    check(lrck_r_ok && cap_r == 16'hC3A5,
          $sformatf("Stereo Frame 0 Right TX = 0x%04X (1-BCLK LRCK=1 lead=%0b)", cap_r, lrck_r_ok));

    host_pop_rx_tagged(rx_l, is_st);
    check(!is_st && rx_l == 32'h0000_DEAD, $sformatf("Stereo Frame 0 Left RX = 0x%04X", rx_l[15:0]));
    host_pop_rx_tagged(rx_r, is_st);
    check(!is_st && rx_r == 32'h0000_FACE, $sformatf("Stereo Frame 0 Right RX = 0x%04X", rx_r[15:0]));
    host_pop_rx_tagged(st_word, is_st);
    check(is_st && st_word[31:24] == 8'h10, $sformatf("Stereo Frame 0 Layer-1 status = 0x%02X", st_word[31:24]));

    // Stereo Frame 1: TX (0x1234, 0xBEEF), RX (0x1357, 0x2468)
    fork
      begin
        host_push_tx({16'h1234, 16'h0000});
        host_push_tx({16'hBEEF, 16'h0000});
      end
      begin
        run_i2s_channel(1'b0, 16'h1357, cap_l, lrck_l_ok);
        run_i2s_channel(1'b1, 16'h2468, cap_r, lrck_r_ok);
      end
    join
    repeat (40) @(posedge clk);

    host_pop_rx_tagged(rx_l, is_st);
    host_pop_rx_tagged(rx_r, is_st);
    host_pop_rx_tagged(st_word, is_st);
    check(lrck_l_ok && lrck_r_ok && cap_l == 16'h1234 && cap_r == 16'hBEEF &&
          rx_l == 32'h0000_1357 && rx_r == 32'h0000_2468 && is_st && st_word[31:24] == 8'h10,
          $sformatf("Stereo Frame 1 TX=(0x%04X,0x%04X) RX=(0x%04X,0x%04X) st=0x%02X",
                    cap_l, cap_r, rx_l[15:0], rx_r[15:0], st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_i2s_audio");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_i2s_audio (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_i2s_audio (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
