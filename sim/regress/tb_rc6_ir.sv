// ============================================================================
// File: sim/regress/tb_rc6_ir.sv
// Description: Full-core regression bench for Blind-ISA Trial #1: Philips RC-6
//              Mode 0 IR Transmitter (rc6_ir.hex) on frozen Gate G1 RTL:
//              - Encodes a spec-compliant RC-6 Mode 0 frame (Leader 6T/2T +
//                Start=1 + Mode=000 + double-width Trailer=1 + Addr=0x04 +
//                Cmd=0x0C [Power]) into half-bit cells (T = 444.4 us).
//              - Independently verifies all half-bit cells on uio_out[0] and
//                dumps +SIGROK_VCD=<path> for sigrok-cli -P ir_rc6!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_rc6_ir;
  // Scaled timing: 20 clocks/half-bit (T) -> resampled to 444.44 us/T for sigrok ir_rc6
  localparam int T_CELL = 20;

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

  // Named wire probe for sigrok-cli -P ir_rc6:ir=ir (active-HIGH baseband)
  wire ir = uio_out[0];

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
      $dumpvars(0, ir);
    end
  end

  // Build 64-cell RC-6 Mode 0 frame (2 x 32-bit words = 64T):
  //   Leader: 6T mark (111111) + 2T space (00)                =  8T
  //   Start=1 (10), Mode=000 (01, 01, 01)                     =  8T
  //   Trailer=1 (double-width: 1100)                          =  4T
  //   Address=0x04 (0000_0100, MSB-first, 1=10, 0=01)         = 16T
  //   Command=0x0C (0000_1100, MSB-first, 1=10, 0=01)         = 16T
  //   Signal-free idle LOW (12T zeros)                        = 12T  -> Total 64T!
  logic [0:63] exp_cells;
  logic [0:63] cap_cells;

  initial begin
    int i, idx, cyc, mismatches;
    logic [15:0] payload;
    logic [31:0] w0, w1, rx_w;
    logic rx_is_stat;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/rc6_ir.hex", sram);

    idx = 0;
    for (i = 0; i < 6; i = i + 1) begin exp_cells[idx] = 1'b1; idx = idx + 1; end
    for (i = 0; i < 2; i = i + 1) begin exp_cells[idx] = 1'b0; idx = idx + 1; end
    // Start=1 (10)
    exp_cells[idx] = 1'b1; idx = idx + 1; exp_cells[idx] = 1'b0; idx = idx + 1;
    // Mode=000 (01, 01, 01)
    for (i = 0; i < 3; i = i + 1) begin
      exp_cells[idx] = 1'b0; idx = idx + 1; exp_cells[idx] = 1'b1; idx = idx + 1;
    end
    // Double-width Trailer=1 (1100)
    exp_cells[idx] = 1'b1; idx = idx + 1; exp_cells[idx] = 1'b1; idx = idx + 1;
    exp_cells[idx] = 1'b0; idx = idx + 1; exp_cells[idx] = 1'b0; idx = idx + 1;
    // Addr=0x04, Cmd=0x0C (MSB-first)
    payload = {8'h04, 8'h0C};
    for (i = 15; i >= 0; i = i - 1) begin
      exp_cells[idx] = payload[i]; idx = idx + 1;
      exp_cells[idx] = ~payload[i]; idx = idx + 1;
    end
    while (idx < 64) begin exp_cells[idx] = 1'b0; idx = idx + 1; end

    w0 = 32'd0; w1 = 32'd0;
    for (i = 0; i < 32; i = i + 1) begin
      w0[31 - i] = exp_cells[i];
      w1[31 - i] = exp_cells[32 + i];
    end

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02);
    host_write_csr(7'h08, 8'd20); // T_CELL = 20 clks
    host_write_csr(7'h09, 8'd0);
    host_write_csr(7'h0A, 8'd0);
    host_write_csr(7'h00, 8'h01); // RUN
    repeat (60) @(posedge clk);   // Let state_init park ir LOW before pushing TX words
    check(ir === 1'b0, "RC-6 IR line parked LOW before frame");

    fork
      begin
        host_push_tx(w0);
        host_push_tx(w1);
      end
      begin
        cyc = 0;
        while (!ir && cyc < 500) begin @(posedge clk); cyc = cyc + 1; end
        check(ir === 1'b1, "RC-6 6T leader mark started");
        repeat (T_CELL / 2) @(posedge clk);
        for (i = 0; i < 64; i = i + 1) begin
          cap_cells[i] = ir;
          repeat (T_CELL) @(posedge clk);
        end
      end
    join

    mismatches = 0;
    for (i = 0; i < 64; i = i + 1)
      if (cap_cells[i] !== exp_cells[i]) mismatches = mismatches + 1;
    check(mismatches == 0, $sformatf("RC-6 64 half-bit cells match (mismatches=%0d)", mismatches));

    cyc = 0;
    while (!uo_out[7] && cyc < 500) begin @(posedge clk); cyc = cyc + 1; end
    check(uo_out[7] === 1'b1, "IRQ asserted on RC-6 frame done");
    check(!trapped, "no hardware trap during RC-6 TX");
    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10, "Layer-1 status 0x10 received");

    repeat (200) @(posedge clk);
    if (errors == 0)
      $display("REGRESS PASS: tb_rc6_ir (Mode 0 Addr=0x04 Cmd=0x0C 64/64 cells)");
    else begin
      $display("FAIL: tb_rc6_ir (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
