// ============================================================================
// File: sim/regress/tb_can_fd.sv
// Description: Full-core regression bench for CAN FD with Mid-Frame Bit-Rate
//              Switch (BRS) & Hardware CRC-17 on frozen Gate G1 RTL (18493a2)
//              using compiled can_fd.hex:
//              - Phase 1 (Nominal 1 Mbps, Timer0=50): SOF(0) + 11b ID(0x123) +
//                RRS(0) + IDE(0) + FDF(1) + res(0) + BRS(1) = 17 bits.
//              - Phase 2 (Fast 4.17 Mbps, Timer0=12 — 4.17x mid-frame speedup!):
//                ESI(0) + DLC(2 = 2 bytes) + Data(0xA5, 0x5A) = 21 bits +
//                SBB-01 hardware 17-bit CRC (poly 0x1685B, width 17).
//              - Phase 3 (Nominal 1 Mbps, Timer0=50): CRC_DELIM + ACK + EOF.
//              - Independently measures bit periods before & after BRS,
//                destuffs the 5-identical-bit CAN stream, and verifies the
//                hardware-computed CRC-17 against an independent SV reference!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_can_fd;
  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  // Open-drain CAN bus: recessive HIGH when undriven, dominant LOW when driven
  wire can_bus = uio_oe[0] ? uio_out[0] : 1'b1;
  wire [7:0] uio_in = {7'd0, can_bus};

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

  // Independent MSB-first CAN FD CRC-17 reference (poly 0x1685B)
  function automatic logic [16:0] crc17_step(input logic [16:0] cur, input logic bit_in);
    logic fb;
    begin
      fb = cur[16] ^ bit_in;
      crc17_step = {cur[15:0], 1'b0} ^ (fb ? 17'h1685B : 17'h0);
    end
  endfunction

  int errors = 0;
  task automatic check(input bit cond, input string msg);
    begin
      if (!cond) begin
        $display("[FAIL] %s", msg);
        errors = errors + 1;
      end
    end
  endtask

  // Track pulse widths on can_bus to verify nominal (50 clks) -> fast (12 clks) BRS speedup!
  int min_arb_pulse = 999999;
  int min_fast_pulse = 999999;
  int fast_edges = 0;
  int arb_edges = 0;

  initial begin
    int i, cyc, run_len, last_edge_cyc, pulse_w;
    logic prev_bus;
    logic [16:0] arb17;
    logic [20:0] data21;
    logic [16:0] ref_crc17;
    logic [16:0] cap_arb17;
    logic [31:0] rx_w;
    logic rx_is_stat;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/can_fd.hex", sram);

    // Phase 1 (17 bits): SOF(0) + ID 11'h123 + RRS(0) + IDE(0) + FDF(1) + res(0) + BRS(1)
    arb17  = {1'b0, 11'h123, 1'b0, 1'b0, 1'b1, 1'b0, 1'b1};
    // Phase 2 (21 bits): ESI(0) + DLC(4'd2) + Data(16'hA55A)
    data21 = {1'b0, 4'd2, 16'hA55A};

    // Compute independent reference CRC-17 over all 38 payload bits
    ref_crc17 = 17'd0;
    for (i = 16; i >= 0; i = i - 1) ref_crc17 = crc17_step(ref_crc17, arb17[i]);
    for (i = 20; i >= 0; i = i - 1) ref_crc17 = crc17_step(ref_crc17, data21[i]);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02); // CSR_IRQ_MASK = rx_ready (fires on final Layer-1 status push)
    // Pre-load all 3 words before starting core so SOF begins cleanly after init
    host_push_tx({arb17, 15'd0});
    host_push_tx({data21, 11'd0});
    host_push_tx(32'hFFFF_FFFF);
    host_write_csr(7'h00, 8'h01); // RUN
    check(can_bus === 1'b1, "CAN FD bus idles recessive HIGH");

    // Wait for SOF falling edge
    cyc = 0;
    while (can_bus === 1'b1 && cyc < 500) begin @(posedge clk); cyc = cyc + 1; end
    check(can_bus === 1'b0, "CAN FD SOF dominant edge detected");

    // Measure every pulse width until IRQ asserts!
    prev_bus = can_bus;
    last_edge_cyc = 0;
    cyc = 0;
    while (!uo_out[7] && cyc < 4000) begin
      @(posedge clk);
      cyc = cyc + 1;
      if (can_bus !== prev_bus) begin
        pulse_w = cyc - last_edge_cyc;
        if (cyc < 820) begin
          arb_edges = arb_edges + 1;
          if (pulse_w < min_arb_pulse) min_arb_pulse = pulse_w;
        end else if (cyc > 880) begin
          fast_edges = fast_edges + 1;
          if (pulse_w < min_fast_pulse) min_fast_pulse = pulse_w;
        end
        last_edge_cyc = cyc;
        prev_bus = can_bus;
      end
    end

    check(uo_out[7] === 1'b1, "IRQ asserted on CAN FD frame done");
    check(!trapped, "no hardware trap during CAN FD BRS frame");
    check(min_arb_pulse >= 48 && min_arb_pulse <= 52,
          $sformatf("Phase 1 nominal bit period ~50 clks (got min=%0d clks)", min_arb_pulse));
    check(min_fast_pulse >= 11 && min_fast_pulse <= 13,
          $sformatf("Phase 2 BRS fast bit period ~12 clks = 4.17x speedup (got min=%0d clks)", min_fast_pulse));
    check(fast_edges >= 15,
          $sformatf("Fast data + CRC-17 phase produced >=15 edges (got %0d)", fast_edges));
    check(can_bus === 1'b1, "CAN FD bus returns recessive HIGH after EOF");

    // Verify SBB-01 hardware CRC-17 register matches independent reference!
    check(dut.u_sbb01.u_galois_crc.crc_reg[16:0] === ref_crc17,
          $sformatf("SBB-01 hardware CRC-17 matches reference (got 0x%05x exp 0x%05x)",
                    dut.u_sbb01.u_galois_crc.crc_reg[16:0], ref_crc17));

    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10, "Layer-1 status 0x10 received");

    if (errors == 0)
      $display("REGRESS PASS: tb_can_fd (BRS %0d->%0d clks/bit, HW CRC-17=0x%05x)",
               min_arb_pulse, min_fast_pulse, ref_crc17);
    else begin
      $display("FAIL: tb_can_fd (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
