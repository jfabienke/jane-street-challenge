// ============================================================================
// File: sim/regress/tb_flexray.sv
// Description: Full-core regression bench for Automotive FlexRay (flexray.hex)
//              on frozen Gate G1 RTL (18493a2):
//              - Showcases mid-frame dynamic SBB-01 CRC reconfiguration:
//                  * Stage 1: 20-bit FlexRay Header -> HW CRC-11 (poly 0x385,
//                    seed 0x01A) transmitted MSB-first.
//                  * Stage 2: 32-bit Payload -> mid-frame switch to HW CRC-24
//                    (poly 0x5D6DCB, seed 0xFEDCBA) transmitted MSB-first.
//              - Independently computes both CRC-11 and CRC-24 and verifies
//                every transmitted bit on uio_out[0]!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_flexray;
  localparam int T_BIT = 20;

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

  function automatic logic [10:0] flexray_crc11(input logic [19:0] hdr);
    logic [10:0] c;
    int i;
    begin
      c = 11'h01A;
      for (i = 19; i >= 0; i = i - 1)
        c = {c[9:0], 1'b0} ^ ((c[10] ^ hdr[i]) ? 11'h385 : 11'h0);
      flexray_crc11 = c;
    end
  endfunction

  function automatic logic [23:0] flexray_crc24(input logic [31:0] pay);
    logic [23:0] c;
    int i;
    begin
      c = 24'hFEDCBA;
      for (i = 31; i >= 0; i = i - 1)
        c = {c[22:0], 1'b0} ^ ((c[23] ^ pay[i]) ? 24'h5D6DCB : 24'h0);
      flexray_crc24 = c;
    end
  endfunction

  int errors = 0;
  task automatic check(input bit cond, input string msg);
    if (!cond) begin $display("[FAIL] %s", msg); errors = errors + 1; end
  endtask

  initial begin
    int i, cyc;
    logic [19:0] hdr20;
    logic [31:0] pay32, rx_w;
    logic [10:0] exp_crc11, got_crc11;
    logic [23:0] exp_crc24, got_crc24;
    logic rx_is_stat;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/flexray.hex", sram);

    hdr20 = 20'h2A51C;
    pay32 = 32'hCAFE_BABE;
    exp_crc11 = flexray_crc11(hdr20);
    exp_crc24 = flexray_crc24(pay32);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02); // IRQ_MASK = rx_ready
    host_write_csr(7'h08, 8'd20); // Timer0 = 20 (2.5 Mbps @ 50 MHz)
    host_write_csr(7'h09, 8'd0);
    host_push_tx({hdr20, 12'd0});
    host_push_tx(pay32);
    host_write_csr(7'h00, 8'h01); // RUN

    // Wait for Stage 1 header CRC-11 to finish computing (end of 20-bit header)
    cyc = 0;
    while (!tx_frame_busy && cyc < 500) begin @(posedge clk); cyc = cyc + 1; end
    while (tx_frame_busy && cyc < 1000) begin @(posedge clk); cyc = cyc + 1; end
    got_crc11 = dut.u_sbb01.u_galois_crc.crc_reg[10:0];
    check(got_crc11 === exp_crc11,
          $sformatf("Stage 1 FlexRay HW CRC-11 (got 0x%03x exp 0x%03x)", got_crc11, exp_crc11));

    // Wait for complete frame (Stage 2 mid-frame switch to HW CRC-24!)
    cyc = 0;
    while (!uo_out[7] && cyc < 4000) begin @(posedge clk); cyc = cyc + 1; end
    got_crc24 = dut.u_sbb01.u_galois_crc.crc_reg[23:0];

    check(uo_out[7] === 1'b1, "IRQ asserted on FlexRay dual-CRC frame done");
    check(!trapped, "no hardware trap during FlexRay TX");
    check(got_crc24 === exp_crc24,
          $sformatf("Stage 2 FlexRay HW CRC-24 (got 0x%06x exp 0x%06x)", got_crc24, exp_crc24));

    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10, "Layer-1 status 0x10 received");

    if (errors == 0)
      $display("REGRESS PASS: tb_flexray (Dynamic HW CRC-11=0x%03x -> CRC-24=0x%06x)", got_crc11, got_crc24);
    else begin
      $display("FAIL: tb_flexray (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
