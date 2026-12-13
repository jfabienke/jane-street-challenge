// ============================================================================
// File: sim/regress/tb_nes_snes.sv
// Description: Full-core regression bench for Blind-ISA Trial #4: Nintendo
//              NES/SNES Controller Reader (nes_snes.hex) on frozen Gate G1 RTL:
//              - Behavioral NES 4021 shift-register gamepad model on uio[0..2]:
//                latches active-LOW button byte 0xA5 (A=0, B=1, Sel=0, Start=1,
//                Up=1, Down=0, Left=1, Right=0) on LATCH (uio_out[0]), shifts
//                out on rising edges of CLK (uio_out[1]) onto DATA (uio_in[2]).
//              - Verifies captured RX FIFO word == 0xA5 + dumps +SIGROK_VCD
//                for sigrok-cli -P nes_gamepad!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_nes_snes;
  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  // Named wire probes for sigrok-cli -P nes_gamepad:clk=nes_clk:latch=nes_latch:data=nes_data
  wire nes_latch = uio_out[0];
  wire nes_clk   = uio_out[1];

  // Behavioral NES 4021 shift register (active-low buttons: 0x5A)
  // Latches on posedge LATCH; advances to next bit on negedge CLK so bit is stable across posedge CLK
  localparam logic [7:0] BUTTONS = 8'h5A;
  reg [7:0] pad_sr = 8'hFF;
  wire nes_data = pad_sr[7];
  always @(posedge nes_latch or negedge nes_clk) begin
    if (nes_latch) pad_sr <= BUTTONS;
    else           pad_sr <= {pad_sr[6:0], 1'b1};
  end

  wire [7:0] uio_in = {5'd0, nes_data, nes_clk, nes_latch};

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

  string vcd_path;
  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, nes_latch, nes_clk, nes_data);
    end
  end

  initial begin
    int i, cyc;
    logic [31:0] rx_data, rx_stat;
    logic is_d, is_s;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/nes_snes.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02);
    host_write_csr(7'h08, 8'd40); // Scaled 40 clks/tick
    host_write_csr(7'h09, 8'd0);
    host_write_csr(7'h0E, 8'd20);
    host_push_tx(32'h1); // Trigger 1 gamepad poll
    host_write_csr(7'h00, 8'h01);

    cyc = 0;
    while (!uo_out[7] && cyc < 2000) begin @(posedge clk); cyc = cyc + 1; end
    check(uo_out[7] === 1'b1, "IRQ asserted on NES gamepad poll done");
    check(!trapped, "no hardware trap during NES poll");

    host_pop_rx_tagged(rx_data, is_d);
    host_pop_rx_tagged(rx_stat, is_s);
    check(!is_d && rx_data[7:0] === BUTTONS,
          $sformatf("NES buttons captured via RX FIFO (got 0x%02x exp 0x%02x)", rx_data[7:0], BUTTONS));
    check(is_s && rx_stat[31:24] == 8'h10, "Layer-1 status 0x10 received");

    repeat (100) @(posedge clk);
    if (errors == 0)
      $display("REGRESS PASS: tb_nes_snes (LATCH + 8 CLK pulses, buttons=0x%02x)", rx_data[7:0]);
    else begin
      $display("FAIL: tb_nes_snes (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
