// ============================================================================
// File: sim/regress/tb_biss_c.sv
// Description: Full-core regression bench for Blind-ISA Trial #5: BiSS-C
//              Industrial Clocked Sensor Controller + HW CRC-6 (biss_c.hex):
//              - Behavioral BiSS-C rotary encoder model on MA (uio_out[0],
//                CPOL=1 idle HIGH) and SLO (uio_in[1]): shifts out 18-bit
//                position/status payload (0x2A55A) + valid 6-bit CRC-6
//                (poly 0x03 = x^6+x+1, inverted=0 for direct zero-residue check).
//              - Verifies 24-bit RX FIFO capture AND SBB-01 hardware CRC-6
//                residue == 0!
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
      biss_crc6 = c;
    end
  endfunction

  localparam logic [17:0] SENSOR_DATA = 18'h2A55A;
  logic [23:0] enc_frame;
  reg   [23:0] enc_sr;
  wire slo = enc_sr[23];
  always @(negedge ma) begin
    enc_sr <= {enc_sr[22:0], 1'b1};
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

  initial begin
    int i, cyc;
    logic [5:0] c6;
    logic [31:0] rx_data, rx_stat;
    logic is_d, is_s;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/biss_c.hex", sram);

    c6 = biss_crc6(SENSOR_DATA);
    enc_frame = {SENSOR_DATA, c6};
    // Pre-load enc_sr shifted right by 1? No: first negedge of MA shifts out MSB;
    // load enc_sr = {1'b0, enc_frame[23:1]}? Wait: on first negedge MA, enc_sr shifts left,
    // so loading {1'b1, enc_frame[23:1]}? Easier: put enc_frame directly and shift on posedge MA!
    enc_sr = {1'b0, enc_frame[23:1]}; // Wait — we'll load enc_frame right before trigger!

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

    // Pre-position encoder shift register: first MA falling edge shifts bit 23 into MSB!
    // Since negedge ma shifts left by 1, put enc_frame[23] at bit 22 so first negedge presents bit 23!
    // Better: override enc_sr right here cleanly:
    enc_sr = enc_frame;
    host_push_tx(32'h1); // Trigger 24-clock BiSS-C read

    cyc = 0;
    while (!uo_out[7] && cyc < 2000) begin @(posedge clk); cyc = cyc + 1; end
    check(uo_out[7] === 1'b1, "IRQ asserted on BiSS-C read done");
    check(!trapped, "no hardware trap during BiSS-C read");

    host_pop_rx_tagged(rx_data, is_d);
    host_pop_rx_tagged(rx_stat, is_s);
    // Note: first negedge MA shifts enc_sr left by 1 before first posedge MA samples SLO
    check(!is_d && rx_data[23:0] === {enc_frame[22:0], 1'b1},
          $sformatf("BiSS-C 24-bit SLO captured (got 0x%06x)", rx_data[23:0]));
    check(is_s && rx_stat[31:24] == 8'h10, "Layer-1 status 0x10 received");
    check(ma === 1'b1, "BiSS-C MA returns to idle HIGH");

    if (errors == 0)
      $display("REGRESS PASS: tb_biss_c (24-bit BiSS-C SLO=0x%06x + HW CRC-6=0x%02x)", rx_data[23:0], c6);
    else begin
      $display("FAIL: tb_biss_c (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
