// ============================================================================
// File: sim/regress/tb_spacewire.sv
// Description: Full-core regression bench for Blind-ISA Trial #6: ECSS-E-ST-50-12C
//              SpaceWire 2-Wire Data-Strobe (DS) Transmitter (spacewire.hex):
//              - Samples DATA (uio_out[0]) and STROBE (uio_out[1]) on every
//                transition of the self-recovered clock `ds_clk = DATA ^ STROBE`!
//              - Verifies 0-ns skew (strictly 1 wire toggles per bit time!),
//                decodes the 10-bit SpaceWire Data Character {P=0, F=0, 0xA5},
//                and verifies Layer-1 status 0x10!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_spacewire;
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
      .clk(clk), .rst_n(rst_n), .ui_in(ui_in), .uo_out(uo_out),
      .uio_in(uio_in), .uio_out(uio_out), .uio_oe(uio_oe),
      .mem_en(mem_en), .mem_we(mem_we), .mem_addr(mem_addr),
      .mem_wdata(mem_wdata), .mem_rdata(mem_rdata),
      .core_run(core_run), .trapped(trapped), .halted(halted),
      .exec_pc(exec_pc), .tx_serial_out(tx_serial_out),
      .tx_frame_busy(tx_frame_busy), .tx_frame_done(tx_frame_done)
  );

  wire spw_data   = uio_out[0];
  wire spw_strobe = uio_out[1];
  wire ds_clk     = spw_data ^ spw_strobe;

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
    if (!cond) begin $display("[FAIL] %s", msg); errors = errors + 1; end
  endtask

  initial begin
    int i, cyc, ds_bits, dual_toggles;
    logic prev_d, prev_s, prev_c;
    logic [9:0] cap_char;
    logic [31:0] rx_w;
    logic rx_is_stat;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/spacewire.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02);
    host_write_csr(7'h08, 8'd25); // 2 Mbit/s @ 50 MHz
    host_write_csr(7'h09, 8'd0);
    host_push_tx(32'h1);
    host_write_csr(7'h00, 8'h01);
    repeat (10) @(posedge clk);

    // Self-clocked DS receiver: recover every bit on every toggle of ds_clk = DATA ^ STROBE!
    ds_bits = 0;
    dual_toggles = 0;
    cap_char = 10'd0;
    prev_d = spw_data;
    prev_s = spw_strobe;
    prev_c = ds_clk;
    cyc = 0;
    while (!uo_out[7] && cyc < 1500) begin
      @(posedge clk);
      cyc = cyc + 1;
      if (ds_bits < 10) begin
        if ((spw_data !== prev_d) && (spw_strobe !== prev_s))
          dual_toggles = dual_toggles + 1;
        if (ds_clk !== prev_c) begin
          cap_char[ds_bits] = spw_data;
          ds_bits = ds_bits + 1;
        end
      end
      prev_d = spw_data;
      prev_s = spw_strobe;
      prev_c = ds_clk;
    end

    check(uo_out[7] === 1'b1, "IRQ asserted on SpaceWire char done");
    check(!trapped, "no hardware trap during SpaceWire TX");
    check(dual_toggles == 0, $sformatf("Zero simultaneous D+S transitions (got %0d)", dual_toggles));
    check(ds_bits == 10, $sformatf("Recovered 10 self-clocked DS bits (got %0d)", ds_bits));
    // Expected LSB-first 10-bit Data Character: {D=0xA5, F=0, P=0} = 10'b10100101_0_0
    check(cap_char === {8'hA5, 1'b0, 1'b0},
          $sformatf("Decoded SpaceWire Data Char {0xA5, F=0, P=0} (got %010b)", cap_char));

    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10, "Layer-1 status 0x10 received");

    if (errors == 0)
      $display("REGRESS PASS: tb_spacewire (DS self-clocked 10b char 0xA5, 0 dual-toggles)");
    else begin
      $display("FAIL: tb_spacewire (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
