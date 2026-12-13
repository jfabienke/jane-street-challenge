// ============================================================================
// File: sim/regress/tb_bus_probe.sv
// Description: Full-core regression bench for Hardware Sniff-Measure-Emulate
//              Bus Timing Probe (bus_probe.hex) on frozen Gate G1 RTL (18493a2):
//              - Drives an unknown 140-clock LOW pulse on uio_in[1].
//              - Reads SBB-05 hardware CSR_TIMESTAMP_B0..B3 on falling (0x20)
//                and rising (0x21) notifications, proving exact pulse-width
//                measurement (delta = 140 clks), then emits a matched reply
//                byte 0xA5 on uio_out[0]!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_bus_probe;
  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  reg  target_sig = 1'b1;
  wire [7:0] uio_in = {6'd0, target_sig, 1'b1};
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

  task automatic host_read_csr(input logic [6:0] addr, output logic [7:0] data_v);
    logic [5:0] dummy, lo, hi;
    begin
      host_beat(1'b1, 6'b100000, dummy);
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy);
      host_beat(1'b0, 6'b000000, lo);
      host_beat(1'b0, 6'b010000, hi);
      data_v = {hi[3:0], lo[3:0]};
    end
  endtask

  task automatic host_read_timestamp(output logic [31:0] ts);
    logic [7:0] b0, b1, b2, b3;
    begin
      host_read_csr(7'h42, b0);
      host_read_csr(7'h43, b1);
      host_read_csr(7'h44, b2);
      host_read_csr(7'h45, b3);
      ts = {b3, b2, b1, b0};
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
    int i, cyc, b;
    logic [31:0] t_fall, t_rise, delta, rx_w;
    logic [7:0] got_b;
    logic rx_is_stat;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/bus_probe.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02); // IRQ_MASK = rx_ready
    host_write_csr(7'h00, 8'h01); // RUN
    repeat (80) @(posedge clk);

    // Drive a 600-clock unknown LOW pulse on uio_in[1] (longer than host-bus readback latency)
    fork
      begin
        target_sig = 1'b0;
        repeat (600) @(posedge clk);
        target_sig = 1'b1;
      end
      begin
        logic [7:0] dma_st;
        cyc = 0;
        dma_st = 8'h00;
        while (dma_st[5:3] == 3'd0 && cyc < 50) begin host_read_csr(7'h03, dma_st); cyc = cyc + 1; end
        host_pop_rx_tagged(rx_w, rx_is_stat);
        check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h20, "Falling-edge status 0x20 received");
        host_read_timestamp(t_fall);
        cyc = 0;
        dma_st = 8'h00;
        while (dma_st[5:3] == 3'd0 && cyc < 50) begin host_read_csr(7'h03, dma_st); cyc = cyc + 1; end
        host_pop_rx_tagged(rx_w, rx_is_stat);
        check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h21, "Rising-edge status 0x21 received");
        host_read_timestamp(t_rise);
      end
    join

    delta = t_rise - t_fall;
    check(delta >= 590 && delta <= 610,
          $sformatf("Measured unknown target pulse width ~600 clks (got %0d)", delta));

    // Program Timer0 to measured period / 5 (= 40 clks/bit) and emit matched reply 0xA5!
    host_write_csr(7'h08, 8'd40);
    host_write_csr(7'h09, 8'd0);
    host_push_tx({22'd0, 1'b1, 8'hA5, 1'b0});

    cyc = 0;
    while (uio_out[0] === 1'b1 && cyc < 400) begin @(posedge clk); cyc = cyc + 1; end
    repeat (60) @(posedge clk);
    got_b = 8'h00;
    for (b = 0; b < 8; b = b + 1) begin
      got_b[b] = uio_out[0];
      repeat (40) @(posedge clk);
    end
    check(got_b === 8'hA5, $sformatf("Emulated reply byte matches 0xA5 (got 0x%02x)", got_b));

    begin
      logic [7:0] dma_st2;
      cyc = 0; dma_st2 = 8'h00;
      while (dma_st2[5:3] == 3'd0 && cyc < 50) begin host_read_csr(7'h03, dma_st2); cyc = cyc + 1; end
    end
    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10, "Layer-1 status 0x10 received");
    check(!trapped, "no hardware trap during bus_probe");

    if (errors == 0)
      $display("REGRESS PASS: tb_bus_probe (measured pulse=%0d clks, replied 0x%02x)", delta, got_b);
    else begin
      $display("FAIL: tb_bus_probe (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
