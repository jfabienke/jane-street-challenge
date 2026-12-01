// ============================================================================
// File: tinytapeout/test/sdf/tb_sdf_feasibility.sv
// Project: ProtoSeq (tt_um_jfabienke_proto_emu, 8x4 IHP SG13CMOS5L)
// Description: Single-corner post-P&R SDF timing-annotation feasibility bench.
//   - Compiled WITHOUT -DFUNCTIONAL and WITHOUT -DUNIT_DELAY using:
//       iverilog -g2012 -gspecify -ginterconnect -Tmax
//   - Annotates OpenSTA 2.7.0 nom_slow_1p08V_125C SDF onto `dut`
//   - Executes two short transactions at 50 MHz (20 ns clock period):
//       1. Host-bus CSR read of CSR_CHIP_ID_REV (0x7F == 0x53)
//       2. 64-bit write & readback of u_sram[0x00] == 0xDEADBEEF_CAFEBABE
//   - Measures sub-nanosecond ($realtime, 10 ps resolution) clock-to-output
//     delays on uo_out[0] (stdcell _23601_ + CTS) and u_sram.A_DOUT[1] (SRAM + CTS)
//     so run_sdf_feasibility.py can prove causal edge motion under SDF perturbation.
// ============================================================================
`timescale 1ns/1ps

`ifndef HALF_PERIOD
  `define HALF_PERIOD 10.0
`endif

module tb_sdf_feasibility;
  reg clk = 1'b0;
  always #(`HALF_PERIOD) clk = ~clk;

  reg        rst_n  = 1'b0;
  reg        ena    = 1'b1;
  reg  [7:0] ui_in  = 8'h00;
  wire [7:0] uo_out;
  reg  [7:0] uio_in = 8'h00;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  tt_um_jfabienke_proto_emu dut (
      .ui_in  (ui_in),
      .uo_out (uo_out),
      .uio_in (uio_in),
      .uio_out(uio_out),
      .uio_oe (uio_oe),
      .ena    (ena),
      .clk    (clk),
      .rst_n  (rst_n)
  );

  initial begin
`ifdef SDF_FILE
    $display("Annotating SDF: %s", `SDF_FILE);
    $sdf_annotate(`SDF_FILE, dut);
`endif
  end

  realtime last_clk_rise = 0.0;
  always @(posedge clk) last_clk_rise = $realtime;

  integer uo0_edges = 0;
  always @(posedge uo_out[0]) begin
    if (rst_n && uo0_edges < 3) begin
      uo0_edges = uo0_edges + 1;
      $display("EDGE uo_out[0] rise #%0d at t=%.3f ns (clk_to_uo0=%.3f ns)",
               uo0_edges, $realtime, $realtime - last_clk_rise);
    end
  end

  integer sram_edges = 0;
  always @(posedge dut.u_sram.A_DOUT[1]) begin
    if (rst_n && sram_edges < 3) begin
      sram_edges = sram_edges + 1;
      $display("EDGE u_sram.A_DOUT[1] rise #%0d at t=%.3f ns (clk_to_sram_dout=%.3f ns)",
               sram_edges, $realtime, $realtime - last_clk_rise);
    end
  end

  task automatic beat(input logic cmd, input logic [5:0] pay, output logic [5:0] resp);
    begin
      @(negedge clk);
      ui_in = {1'b1, cmd, pay};
      repeat (4) @(posedge clk);
      #8; // Sample well past slow-corner clk->uo_out (even under +5.000 ns perturbation)
      resp = uo_out[5:0];
      @(negedge clk);
      ui_in[7] = 1'b0;
      repeat (4) @(posedge clk);
    end
  endtask

  task automatic header(input logic rnw, input logic [4:0] ctype, input logic [7:0] addr);
    reg [5:0] d;
    begin
      beat(1'b1, {rnw, ctype}, d);
      beat(1'b1, {2'b00, addr[3:0]}, d);
      beat(1'b1, {2'b01, addr[7:4]}, d);
    end
  endtask

  reg [5:0]  r0, r1, d;
  reg [7:0]  chip_id;
  reg [63:0] sram_wr = 64'hDEADBEEF_CAFEBABE;
  reg [63:0] sram_rd = 64'h0;
  integer    n;

  initial begin
    #100;
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    // 1. Short CSR read: CSR_CHIP_ID_REV (0x7F) == 0x53
    header(1'b1, 5'd0, 8'h7F);
    beat(1'b0, 6'b000000, r0);
    beat(1'b0, 6'b010000, r1);
    chip_id = {r1[3:0], r0[3:0]};
    $display("CSR_CHIP_ID_REV = 0x%02X (expected 0x53)", chip_id);
    if (chip_id !== 8'h53) begin
      $display("FAIL: CSR_CHIP_ID_REV mismatch");
      $finish(1);
    end

    // 2. Short SRAM write + readback at PC 0x00 (exercises u_sram macro)
    header(1'b0, 5'd1, 8'h00);
    for (n = 0; n < 16; n = n + 1)
      beat(1'b0, {1'b0, n[0], sram_wr[4*n +: 4]}, d);

    header(1'b1, 5'd1, 8'h00);
    for (n = 0; n < 16; n = n + 1) begin
      beat(1'b0, {1'b0, n[0], 4'h0}, r0);
      sram_rd[4*n +: 4] = r0[3:0];
    end
    $display("SRAM[0x00] readback = 0x%016X (expected 0x%016X)", sram_rd, sram_wr);
    if (sram_rd !== sram_wr) begin
      $display("FAIL: SRAM readback mismatch");
      $finish(1);
    end

    $display("PASS: Timed slow-corner SDF CSR + SRAM feasibility test");
    $finish(0);
  end
endmodule
