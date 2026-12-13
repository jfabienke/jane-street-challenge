// ============================================================================
// File: sim/regress/tb_avr_pdi.sv
// Description: Full-core regression bench for Blind-ISA Trial #3: Atmel AVR PDI
//              2-Wire Synchronous Programmer (avr_pdi.hex) on frozen Gate G1 RTL:
//              - Transmits 12-bit PDI frames (Start=0, 8b LSB, EvenPar, 2 Stop=1)
//                on uio_out[0] (PDI_DATA) clocked by uio_out[1] (PDI_CLK):
//                LDCS Status (0x80), STCS Ctrl (0xC2, 0x07).
//              - Independently samples PDI_DATA on rising edges of PDI_CLK,
//                checks all 12 bits + even parity, and dumps +SIGROK_VCD=<path>
//                for sigrok-cli -P avr_pdi!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_avr_pdi;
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

  // Named wire probes for sigrok-cli -P avr_pdi:reset=pdi_clk:data=pdi_data
  wire pdi_data = uio_out[0];
  wire pdi_clk  = uio_out[1];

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

  // Independent PDI rising-edge sampler (3 x 12-bit frames = 36 bits)
  logic [11:0] cap_f [0:2];
  int bit_cnt = 0;
  bit cap_en = 1'b0;
  always @(posedge pdi_clk) begin
    if (cap_en && bit_cnt < 36) begin
      cap_f[bit_cnt / 12][bit_cnt % 12] = pdi_data;
      bit_cnt = bit_cnt + 1;
    end
  end

  string vcd_path;
  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, pdi_clk, pdi_data);
    end
  end

  initial begin
    int i, cyc;
    logic [7:0] exp_b [0:2];
    logic [11:0] exp_f [0:2];
    logic [31:0] rx_w;
    logic rx_is_stat;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/avr_pdi.hex", sram);

    // AVR PDI commands: STCS CTRL (0xC2), data (0x07), NOP (0xDB)
    exp_b[0] = 8'hC2;
    exp_b[1] = 8'h07;
    exp_b[2] = 8'hDB;
    for (i = 0; i < 3; i = i + 1)
      exp_f[i] = {2'b11, ^exp_b[i], exp_b[i], 1'b0}; // 12-bit PDI frame LSB-first

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02);
    host_write_csr(7'h08, 8'd20);
    host_write_csr(7'h09, 8'd0);
    host_write_csr(7'h0E, 8'd10);
    for (i = 0; i < 3; i = i + 1) host_push_tx({20'd0, exp_f[i]});
    cap_en = 1'b1;
    host_write_csr(7'h00, 8'h01);

    cyc = 0;
    while (!uo_out[7] && cyc < 3000) begin @(posedge clk); cyc = cyc + 1; end
    cap_en = 1'b0;

    check(uo_out[7] === 1'b1, "IRQ asserted on AVR PDI burst done");
    check(!trapped, "no hardware trap during AVR PDI TX");
    check(bit_cnt == 36, $sformatf("captured 36 PDI clock bits (got %0d)", bit_cnt));
    for (i = 0; i < 3; i = i + 1)
      check(cap_f[i] === exp_f[i],
            $sformatf("PDI frame %0d (got 0x%03x exp 0x%03x)", i, cap_f[i], exp_f[i]));

    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10, "Layer-1 status 0x10 received");

    repeat (100) @(posedge clk);
    if (errors == 0)
      $display("REGRESS PASS: tb_avr_pdi (3x 12-bit PDI frames [C2 07 DB] verified)");
    else begin
      $display("FAIL: tb_avr_pdi (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
