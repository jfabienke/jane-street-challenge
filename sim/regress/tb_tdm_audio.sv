// ============================================================================
// File: sim/regress/tb_tdm_audio.sv
// Description: Full-core regression bench for TDM Multi-Channel Audio
//              Held-Out Sealed Draw Protocol #1 (drand 6692565):
//              - Streams 1-BCLK FSYNC lead pulse + 4 x 16-bit PCM channels
//                (Ch1=0x1234, Ch2=0x5678, Ch3=0x9ABC, Ch4=0xDEF0) in full-duplex
//                with simultaneous 4-channel RX capture on uio[3] (SDIN).
//              - Optional +SIGROK_VCD=<path> dumps (bclk, fsync, sdata) for
//                independent sigrok-cli -P tdm_audio verification.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_tdm_audio;
  localparam int T = 16; // 16 clocks/BCLK = 3.125 MHz @ 50 MHz

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  reg  sdin_drv = 1'b0;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;
  wire [7:0] uio_in = {4'h0, sdin_drv, uio_out[2], uio_out[1], uio_out[0]};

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

  // Named wire probes for sigrok-cli -P tdm_audio
  wire sdata = uio_out[0];
  wire bclk  = uio_out[1];
  wire fsync = uio_out[2];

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

  // External TDM ADC responder driving SDIN (uio_in[3]) on falling BCLK
  localparam logic [63:0] RX_PAT = 64'hCAFE_BABE_DEAD_BEEF;
  int i, ch, bit_i;
  logic [15:0] tx_ch [0:3];
  logic [31:0] rx_w0, rx_w1, st_word;
  logic is_st0, is_st1, is_st2;
  logic fsync_seen;
  string vcd_path;

  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, bclk, fsync, sdata);
    end

    $display("==================================================================");
    $display("  tb_tdm_audio: TDM 4-Channel 16-Bit Full-Duplex Audio Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/tdm_audio.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(T / 2 - 1));
    host_write_csr(CSR_DMA_CTRL, 8'h01);

    // Preload 2 x 32-bit words (4 x 16-bit PCM channels)
    host_push_tx(32'h1234_5678); // Ch1=0x1234, Ch2=0x5678
    host_push_tx(32'h9ABC_DEF0); // Ch3=0x9ABC, Ch4=0xDEF0

    fsync_seen = 1'b0;
    fork
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      begin
        // Wait for 1-BCLK FSYNC lead rising edge
        @(posedge bclk);
        fsync_seen = fsync;
        // Drive first RX bit on falling BCLK of FSYNC lead cycle
        @(negedge bclk);
        sdin_drv = RX_PAT[63];

        // Capture 4 x 16-bit TX channels on rising BCLK, shift RX on falling BCLK
        for (ch = 0; ch < 4; ch = ch + 1) begin
          tx_ch[ch] = 16'h0;
          for (bit_i = 0; bit_i < 16; bit_i = bit_i + 1) begin
            @(posedge bclk);
            tx_ch[ch] = {tx_ch[ch][14:0], sdata};
            if (fsync !== 1'b0) errors = errors + 1;
            @(negedge bclk);
            if ((ch * 16 + bit_i + 1) < 64)
              sdin_drv = RX_PAT[63 - (ch * 16 + bit_i + 1)];
            else
              sdin_drv = 1'b0;
          end
        end
      end
    join
    repeat (60) @(posedge clk);

    host_pop_rx_tagged(rx_w0, is_st0);
    host_pop_rx_tagged(rx_w1, is_st1);
    host_pop_rx_tagged(st_word, is_st2);

    check(fsync_seen === 1'b1, "TDM 1-BCLK FSYNC lead pulse asserted on BCLK edge 0");
    check(tx_ch[0] == 16'h1234 && tx_ch[1] == 16'h5678 &&
          tx_ch[2] == 16'h9ABC && tx_ch[3] == 16'hDEF0,
          $sformatf("TDM 4-ch TX = {%04X, %04X, %04X, %04X}",
                    tx_ch[0], tx_ch[1], tx_ch[2], tx_ch[3]));
    check(!is_st0 && rx_w0 == 32'hCAFE_BABE && !is_st1 && rx_w1 == 32'hDEAD_BEEF,
          $sformatf("TDM 4-ch RX = {%08X, %08X}", rx_w0, rx_w1));
    check(is_st2 && st_word[31:24] == 8'h10,
          $sformatf("TDM Layer-1 status = 0x%02X (expected 0x10)", st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_tdm_audio");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_tdm_audio (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_tdm_audio (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
