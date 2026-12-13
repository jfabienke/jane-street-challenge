// ============================================================================
// File: sim/regress/tb_biss_c.sv
// Description: Full-core regression bench for Blind-ISA Trial #5: BiSS-C
//              Industrial Clocked Sensor Controller + HW CRC-6 (biss_c.hex):
//              - Behavioral BiSS-C rotary encoder model on MA (uio_out[0],
//                CPOL=1 idle HIGH) and SLO (uio_in[1]): shifts out 18-bit
//                position/status payload (0x2A55A) + valid 6-bit CRC-6
//                (poly 0x03 = x^6+x+1, inverted on wire).
//              - Verifies 24-bit RX FIFO capture AND SBB-01 hardware CRC-6
//                residue == 2, including detection of corrupted frames.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_biss_c;
  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  wire ma = uio_out[0];

  function automatic logic [5:0] biss_crc6(input logic [17:0] d);
    logic [5:0] c;
    int i;
    begin
      c = 6'd0;
      for (i = 17; i >= 0; i = i - 1)
        c = {c[4:0], 1'b0} ^ ((c[5] ^ d[i]) ? 6'h03 : 6'h00);
      biss_crc6 = ~c;
    end
  endfunction

  // The encoder presents bit 23 on the first falling edge, before the
  // controller samples it on the next rising edge.
  logic [23:0] enc_frame;
  int remaining;
  logic slo;
  always @(negedge ma) begin
    if (remaining > 0) begin
      remaining = remaining - 1;
      slo <= enc_frame[remaining];
    end
  end

  wire [7:0] uio_in = {6'd0, slo, ma};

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

  task automatic exercise(input logic [17:0] payload, input logic [23:0] fault);
    logic [31:0] data, status;
    logic data_tag, status_tag;
    int cyc;
    logic [5:0] beat;
    begin
      enc_frame = {payload, biss_crc6(payload)} ^ fault;
      // Read before W1C to acknowledge the previous RX edge (F1).
      host_beat(1, 6'h20, beat);
      host_beat(1, 6'h05, beat);
      host_beat(1, 6'h10, beat);
      host_beat(0, 0, beat);
      host_beat(0, 6'h10, beat);
      host_write_csr(7'h05, 8'h02);
      remaining = 24;
      host_push_tx(32'h1);
      for (cyc = 0; !uo_out[7] && cyc < 2000; cyc++) @(posedge clk);
      check(uo_out[7] === 1'b1 && !trapped, "completion IRQ without trap");
      host_pop_rx_tagged(data, data_tag);
      host_pop_rx_tagged(status, status_tag);
      check(!data_tag && remaining == 0 && data[23:0] === enc_frame,
            $sformatf("unaltered sensor frame expected=%06x got=%06x", enc_frame, data[23:0]));
      check(status_tag && status[31:24] === 8'h10, "Layer-1 status");
      check(status[14] === (fault == 0),
            $sformatf("hardware CRC flag for fault=%06x status=%08x", fault, status));
      check(ma === 1'b1, "MA returns to idle HIGH");
    end
  endtask

  initial begin
    int i;
    remaining = 0;
    slo = 1;
    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/biss_c.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02);
    host_write_csr(7'h08, 8'd20);
    host_write_csr(7'h09, 8'd0);
    host_write_csr(7'h0E, 8'd10);
    host_write_csr(7'h00, 8'h01);
    repeat (80) @(posedge clk);
    check(ma === 1'b1, "BiSS-C MA clock idles HIGH (CPOL=1)");

    exercise(18'h2a55a, 0);
    for (i = 0; i < 24; i++) exercise(18'h15a35, 24'b1 << i);
    exercise(18'h00000, 0);
    exercise(18'h3ffff, 0);
    if (errors) $fatal(1, "FAIL: tb_biss_c (%0d errors)", errors);
    $display("REGRESS PASS: tb_biss_c");
    $finish;
  end
endmodule
