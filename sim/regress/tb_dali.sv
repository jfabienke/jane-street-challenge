// ============================================================================
// File: sim/regress/tb_dali.sv
// Description: Full-core regression bench for IEC 62386 DALI Forward Frame
//              on frozen Gate G1 RTL (18493a2) using compiled dali.hex:
//              - Uses SBB-02 hardware IEEE 802.3 Manchester coder (1=L->H,
//                0=H->L — exact match to IEC 62386-101!) with idle-HIGH stop.
//              - Transmits 17-bit Forward Frame: Start(1) + Addr 0x03 (Short
//                address 1, command) + Cmd 0x05 (RECALL MAX LEVEL).
//              - Independently decodes all 17 Manchester bits from uio_out[0]
//                and dumps +SIGROK_VCD=<path> for sigrok-cli -P dali.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_dali;
  // Scaled simulation timing: 40 clocks/bit (20 clocks/half-bit, sample_pt=20)
  // -> 1.25 Mbps in sim; VCD resampled to nominal 1200 bps for sigrok-cli -P dali.
  localparam int T_BIT  = 40;
  localparam int T_HALF = 20;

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
      .clk           (clk),
      .rst_n         (rst_n),
      .ui_in         (ui_in),
      .uo_out        (uo_out),
      .uio_in        (uio_in),
      .uio_out       (uio_out),
      .uio_oe        (uio_oe),
      .mem_en        (mem_en),
      .mem_we        (mem_we),
      .mem_addr      (mem_addr),
      .mem_wdata     (mem_wdata),
      .mem_rdata     (mem_rdata),
      .core_run      (core_run),
      .trapped       (trapped),
      .halted        (halted),
      .exec_pc       (exec_pc),
      .tx_serial_out (tx_serial_out),
      .tx_frame_busy (tx_frame_busy),
      .tx_frame_done (tx_frame_done)
  );

  // Named wire probe for sigrok-cli -P dali:dali=dali
  wire dali = uio_out[0];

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
    begin
      if (!cond) begin
        $display("[FAIL] %s", msg);
        errors = errors + 1;
      end
    end
  endtask

  string vcd_path;
  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, dali);
    end
  end

  initial begin
    int i, cyc;
    logic h1, h2;
    logic [16:0] expected_bits, decoded_bits;
    logic [31:0] rx_w;
    logic rx_is_stat;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/dali.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    // Configure IRQ mask + Timer0 = 40, Sample Pt = 20 (mid-bit Manchester transition)
    host_write_csr(7'h04, 8'hFF);
    host_write_csr(7'h08, 8'd40);
    host_write_csr(7'h09, 8'd0);
    host_write_csr(7'h0E, 8'd20);
    host_write_csr(7'h0F, 8'd0);

    // Start core, let init park dali HIGH
    host_write_csr(7'h00, 8'h01);
    repeat (80) @(posedge clk);
    check(dali === 1'b1, "DALI bus idles HIGH before frame");

    // Push 17-bit Forward Frame MSB-aligned in 32-bit word:
    // Start=1, Addr=0x03 (Short Addr 1, Command), Cmd=0x05 (RECALL MAX LEVEL)
    expected_bits = {1'b1, 8'h03, 8'h05};
    host_push_tx({expected_bits, 15'd0});

    // Wait for first falling edge (Start bit '1' begins LOW->HIGH!)
    cyc = 0;
    while (dali === 1'b1 && cyc < 500) begin @(posedge clk); cyc = cyc + 1; end
    check(dali === 1'b0, "DALI Start bit falling edge detected");

    // Sample first half (quarter-bit) and second half (three-quarter-bit) of all 17 bits
    decoded_bits = 17'd0;
    repeat (T_HALF / 2) @(posedge clk);
    for (i = 0; i < 17; i = i + 1) begin
      h1 = dali;
      repeat (T_HALF) @(posedge clk);
      h2 = dali;
      check(h1 !== h2, $sformatf("DALI bit %0d has valid Manchester mid-bit edge (h1=%0d h2=%0d)", i, h1, h2));
      // IEC 62386 / IEEE 802.3: 0->1 is logic '1', 1->0 is logic '0'
      decoded_bits[16 - i] = (~h1 & h2);
      if (i < 16) repeat (T_HALF) @(posedge clk);
    end

    // Verify 2+ bit idle-HIGH stop condition
    repeat (T_BIT) @(posedge clk);
    check(dali === 1'b1, "DALI stop bit 1 holds HIGH");
    repeat (T_BIT) @(posedge clk);
    check(dali === 1'b1, "DALI stop bit 2 holds HIGH");

    // Wait for IRQ
    cyc = 0;
    while (!uo_out[7] && cyc < 500) begin @(posedge clk); cyc = cyc + 1; end
    check(uo_out[7] === 1'b1, "IRQ asserted on DALI frame done");
    check(!trapped, "no hardware trap during DALI TX");
    check(decoded_bits === expected_bits,
          $sformatf("DALI 17-bit Manchester decode (got 0x%05x exp 0x%05x)", decoded_bits, expected_bits));

    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10,
          $sformatf("Layer-1 status 0x10 received (got is_stat=%0d val=0x%02x)", rx_is_stat, rx_w[31:24]));

    repeat (200) @(posedge clk);

    if (errors == 0)
      $display("REGRESS PASS: tb_dali (Addr=0x%02x Cmd=0x%02x 17/17 Manchester bits)", expected_bits[15:8], expected_bits[7:0]);
    else begin
      $display("FAIL: tb_dali (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
