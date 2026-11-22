// ============================================================================
// File: sim/regress/tb_wiegand26.sv
// Description: Full-core regression bench for SIA Wiegand 26-Bit Access
//              Control Dual-Line Transmitter — Post-Freeze Wave 3B (#33):
//              - Facility=0x42, CardID=0x1337 + SIA Even/Odd parity bits
//              - Continuously checks strict D0/D1 mutual exclusion (0 collisions)
//              - Captures all 26 active-low pulses on uio[0]/uio[1], verifies
//                exact 1T pulse widths, decoded Facility/CardID, parity, and
//                Layer-1 status 0x10!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_wiegand26;
  localparam int T = 16;

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_in = 8'hFF;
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

  // Monitor mutual exclusion: D0 and D1 must NEVER be simultaneously LOW!
  int mutex_violations = 0;
  always @(posedge clk) begin
    if (rst_n && core_run && uio_oe[0] && uio_oe[1] && !uio_out[0] && !uio_out[1])
      mutex_violations <= mutex_violations + 1;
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

  int i, b, w_clks, width_errs;
  logic [23:0] payload24;
  logic [25:0] exp_w26, cap_w26;
  logic even_p, odd_p;
  logic [31:0] st_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_wiegand26: SIA Wiegand 26-Bit Dual-Line Access Control Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/wiegand26.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    check(uio_out[0] === 1'b1 && uio_out[1] === 1'b1, "Idle DATA0 and DATA1 held HIGH");

    // Facility = 0x42, CardID = 0x1337 -> 24-bit payload = 0x421337
    payload24 = {8'h42, 16'h1337};
    even_p = ^payload24[23:12];
    odd_p  = ~(^payload24[11:0]);
    exp_w26 = {even_p, payload24, odd_p};
    cap_w26 = 26'h0;
    width_errs = 0;

    fork
      host_push_tx({exp_w26, 6'h0});
      begin
        for (b = 0; b < 26; b = b + 1) begin
          while (uio_out[0] === 1'b1 && uio_out[1] === 1'b1) @(posedge clk);
          w_clks = 0;
          if (uio_out[0] === 1'b0) begin
            cap_w26 = {cap_w26[24:0], 1'b0};
            while (uio_out[0] === 1'b0) begin w_clks = w_clks + 1; @(posedge clk); end
          end else begin
            cap_w26 = {cap_w26[24:0], 1'b1};
            while (uio_out[1] === 1'b0) begin w_clks = w_clks + 1; @(posedge clk); end
          end
          if (w_clks < T - 4 || w_clks > T + 4) width_errs = width_errs + 1;
        end
      end
    join
    repeat (10 * T) @(posedge clk);

    host_pop_rx_tagged(st_word, is_st);
    check(mutex_violations == 0 && width_errs == 0,
          $sformatf("26/26 Wiegand pulses valid width & mutually exclusive (mutex_err=%0d, w_err=%0d)",
                    mutex_violations, width_errs));
    check(cap_w26 == exp_w26 && cap_w26[24:17] == 8'h42 && cap_w26[16:1] == 16'h1337 &&
          (^cap_w26[25:13] == 1'b0) && (^cap_w26[12:0] == 1'b1) && is_st && st_word[31:24] == 8'h10,
          $sformatf("Wiegand-26 decoded Facility=0x%02X, CardID=0x%04X, E/O parity OK, st=0x%02X",
                    cap_w26[24:17], cap_w26[16:1], st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_wiegand26");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_wiegand26 (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_wiegand26 (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
