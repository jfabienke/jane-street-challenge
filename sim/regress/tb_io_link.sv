// ============================================================================
// File: sim/regress/tb_io_link.sv
// Description: Full-core regression bench for Industrial IO-Link COM2 11-bit
//              even-parity M-sequence (io_link.hex) on frozen Gate G1 RTL:
//              - Transmits 3-byte M-sequence [MC=0xA2, CKT=0x03, OD=0x55] in
//                11-bit 8E1 format (Start=0, 8b LSB, EvenPar, Stop=1).
//              - Independently checks data + even parity on uio_out[0] and
//                dumps +SIGROK_VCD=<path> for sigrok-cli -P uart:parity=even.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_io_link;
  localparam int T_BIT = 40;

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

  wire iol = uio_out[0];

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

  string vcd_path;
  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, iol);
    end
  end

  initial begin
    int i, b, cyc;
    logic [7:0] exp_b [0:2];
    logic [7:0] got_b;
    logic got_par;
    logic [31:0] rx_w;
    logic rx_is_stat;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/io_link.hex", sram);

    exp_b[0] = 8'hA2; // MC: Read, Page, Addr=2
    exp_b[1] = 8'h03; // CKT: Type 0 + checksum
    exp_b[2] = 8'h55; // OD payload

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02);
    host_write_csr(7'h08, 8'd40);
    host_write_csr(7'h09, 8'd0);
    host_write_csr(7'h0A, 8'd0);
    for (i = 0; i < 3; i = i + 1)
      host_push_tx({21'd0, 1'b1, ^exp_b[i], exp_b[i], 1'b0}); // 8E1
    host_write_csr(7'h00, 8'h01);

    for (i = 0; i < 3; i = i + 1) begin
      cyc = 0;
      while (iol === 1'b1 && cyc < 400) begin @(posedge clk); cyc = cyc + 1; end
      repeat (T_BIT + T_BIT / 2) @(posedge clk);
      got_b = 8'h00;
      for (b = 0; b < 8; b = b + 1) begin
        got_b[b] = iol;
        repeat (T_BIT) @(posedge clk);
      end
      got_par = iol;
      repeat (T_BIT) @(posedge clk);
      check(iol === 1'b1, $sformatf("IO-Link byte %0d stop bit HIGH", i));
      check(got_b === exp_b[i] && got_par === (^exp_b[i]),
            $sformatf("IO-Link byte %0d (got 0x%02x par=%0d exp 0x%02x par=%0d)",
                      i, got_b, got_par, exp_b[i], ^exp_b[i]));
    end

    cyc = 0;
    while (!uo_out[7] && cyc < 400) begin @(posedge clk); cyc = cyc + 1; end
    check(uo_out[7] === 1'b1, "IRQ asserted on IO-Link frame done");
    check(!trapped, "no hardware trap during IO-Link TX");
    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10, "Layer-1 status 0x10 received");

    repeat (200) @(posedge clk);
    if (errors == 0)
      $display("REGRESS PASS: tb_io_link (COM2 8E1 M-sequence [A2 03 55])");
    else begin
      $display("FAIL: tb_io_link (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
