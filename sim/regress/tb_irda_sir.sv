// ============================================================================
// File: sim/regress/tb_irda_sir.sv
// Description: Full-core regression bench for standalone compiled irda_sir.hex
//              on frozen Gate G1 RTL (18493a2):
//              - Exercises SBB-02 hardware IrDA 3/16 SIR optical pulse mode
//                (CSR_LINE_MOD_CONFIG = 0x03).
//              - Transmits 8N1 byte 0x55 (Start=0, b0..b7=1,0,1,0,1,0,1,0, Stop=1
//                -> exactly 5 '0' bits = 5 active-HIGH 3/16-bit LED pulses!).
//              - Independently counts pulses and measures exact pulse width!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_irda_sir;
  // Scaled timing: 32 clocks/bit, sample_pt = 25 -> 6/32 = 3/16 exact pulse width!
  localparam int T_BIT = 32;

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

  wire ir_led = uio_out[0];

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
    int i, cyc, pulses, cur_hi, min_pw, max_pw;
    logic prev_ir;
    logic [31:0] rx_w;
    logic rx_is_stat;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/irda_sir.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02);
    host_write_csr(7'h08, 8'd32); // T = 32 clks
    host_write_csr(7'h09, 8'd0);
    host_write_csr(7'h0E, 8'd25); // 32 - 1 - 6 = 25 -> exact 6/32 = 3/16 pulse!
    host_write_csr(7'h0F, 8'd0);
    host_write_csr(7'h00, 8'h01); // RUN
    repeat (60) @(posedge clk);
    check(ir_led === 1'b0, "IrDA SIR LED idles OFF (LOW)");

    // 8N1 0x55 = {Stop=1, 8'h55, Start=0} = 10'b1_0101_0101_0 -> 5 zeros = 5 LED pulses!
    host_push_tx(32'h0000_02AA);

    pulses = 0; cur_hi = 0; min_pw = 999; max_pw = 0;
    prev_ir = 1'b0;
    cyc = 0;
    while (!uo_out[7] && cyc < 1000) begin
      @(posedge clk);
      cyc = cyc + 1;
      if (ir_led) cur_hi = cur_hi + 1;
      else if (prev_ir) begin
        pulses = pulses + 1;
        if (cur_hi < min_pw) min_pw = cur_hi;
        if (cur_hi > max_pw) max_pw = cur_hi;
        cur_hi = 0;
      end
      prev_ir = ir_led;
    end

    check(uo_out[7] === 1'b1, "IRQ asserted on IrDA SIR byte done");
    check(!trapped, "no hardware trap during IrDA SIR TX");
    check(pulses == 5, $sformatf("0x55 8N1 emitted exactly 5 LED pulses (got %0d)", pulses));
    check(min_pw >= 5 && max_pw <= 7,
          $sformatf("IrDA 3/16 pulse width ~6/32 clks (got [%0d..%0d])", min_pw, max_pw));
    check(ir_led === 1'b0, "IrDA SIR LED returns OFF after stop bit");

    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10, "Layer-1 status 0x10 received");

    if (errors == 0)
      $display("REGRESS PASS: tb_irda_sir (5/5 3/16-bit LED pulses, width=%0d..%0d/32 clks)", min_pw, max_pw);
    else begin
      $display("FAIL: tb_irda_sir (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
