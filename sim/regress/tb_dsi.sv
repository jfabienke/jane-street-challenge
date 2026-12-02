// ============================================================================
// File: sim/regress/tb_dsi.sv
// Description: Full-core regression bench for Tridonic DSI Lighting Controller
//              Held-Out Sealed Draw Protocol #5 (drand 6692565):
//              - Uses SBB-02 hardware Manchester (pol=1: 1=H->L, 0=L->H) to
//                transmit 9-bit DSI frame {Start=1, Level=0xA5} (64%) +
//                4-half-bit LOW Stop condition, returning to idle HIGH.
//              - Supports +SIGROK_VCD=<path> (and optional +REALTIME for exact
//                600 bps / 833.33 us TE) for independent sigrok-cli -P dsi.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_dsi;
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

  // Named wire probe for sigrok-cli -P dsi
  wire dsi = uio_out[0];

  task automatic host_beat(input logic cmd_data_n, input logic [5:0] payload, output logic [5:0] resp);
    begin
      ui_in = {1'b1, cmd_data_n, payload};
      repeat (4) @(posedge clk); #1;
      resp = uo_out[5:0];
      ui_in[7] = 1'b0;
      repeat (4) @(posedge clk); #1;
    end
  endtask

  task automatic host_write_csr(input logic [6:0] addr, input logic [7:0] data_v);
    logic [5:0] dummy;
    begin
      host_beat(1'b1, 6'b000000, dummy);
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy);
      host_beat(1'b0, {2'b00, data_v[3:0]}, dummy);
      host_beat(1'b0, {2'b01, data_v[7:4]}, dummy);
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

  // Frame: Start=1, Level=0xA5 (1010_0101) -> 9 bits MSB-first in [31:23] = 9'b1_1010_0101
  localparam logic [31:0] DSI_FRAME = {9'b1_1010_0101, 23'h0};

  int i, b, t_bit, t_half, manch_errs;
  logic [8:0] dec_bits;
  logic h0, h1, stop_h0, stop_h1;
  logic [31:0] st_word;
  logic is_st;
  string vcd_path;

  initial begin
    $display("==================================================================");
    $display("  tb_dsi: Tridonic DSI Manchester Lighting Controller Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/dsi.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    // 40 clocks/bit fast regression (20 clocks/half-bit); exact 1666.7 us in hardware/scope
    t_bit  = 40;
    t_half = t_bit / 2;
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(t_bit));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(t_half - 1));
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);
    check(dsi === 1'b1, "DSI idle held HIGH");
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, dsi);
    end
    repeat (20) @(posedge clk);

    dec_bits = 9'h0;
    manch_errs = 0;
    stop_h0 = 1'b1;
    stop_h1 = 1'b1;

    fork
      host_push_tx(DSI_FRAME);
      begin
        // Start bit is 1 (H->L): first visible edge from idle HIGH is mid-bit falling edge!
        @(negedge dsi);
        dec_bits[8] = 1'b1;
        // Advance 3/4 of a bit from Start mid-bit to center of bit 7's 1st half
        repeat (t_half + (t_half / 2)) @(posedge clk);
        for (b = 7; b >= 0; b = b - 1) begin
          h0 = dsi;
          repeat (t_half) @(posedge clk);
          h1 = dsi;
          if (h0 === h1) manch_errs = manch_errs + 1;
          // pol=1: 1 = H->L (h0=1, h1=0), 0 = L->H (h0=0, h1=1)
          dec_bits[b] = (h0 && !h1) ? 1'b1 : 1'b0;
          repeat (t_half) @(posedge clk);
        end
        // Sample Stop bits (must remain LOW across both halves)
        stop_h0 = dsi;
        repeat (t_half) @(posedge clk);
        stop_h1 = dsi;
      end
    join
    repeat (160) @(posedge clk);

    host_pop_rx_tagged(st_word, is_st);
    check(manch_errs == 0 && dec_bits == 9'b1_1010_0101,
          $sformatf("DSI Manchester decode: Start=%0d, Level=0x%02X (manch_errs=%0d)",
                    dec_bits[8], dec_bits[7:0], manch_errs));
    check(stop_h0 === 1'b0 && stop_h1 === 1'b0 && dsi === 1'b1,
          "DSI LOW Stop bits verified and line returned cleanly to idle HIGH");
    check(is_st && st_word[31:24] == 8'h10,
          $sformatf("DSI Layer-1 status = 0x%02X (expected 0x10)", st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_dsi");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_dsi (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_dsi (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
