// ============================================================================
// File: sim/regress/tb_hdmi_cec.sv
// Description: Full-core regression bench for HDMI-CEC Single-Wire Open-Drain
//              Arbitrated Control Bus — Post-Freeze Wave 3A Protocol (#32):
//              - Step 1 (ACK): Sends CEC Header 0x40 (EOM=1), verifies 37T/8T
//                Start Bit + exact 15T/6T Logic 0/1 pulses + Follower ACK (0x10)
//              - Step 2 (ARB_LOST): Competing initiator pulls CEC LOW during
//                Logic 1 bit -> SBB-04 hardware arb_lost aborts TX -> status 0x04!
//              - Step 3 (NACK): No follower ACK -> reports CEC_NO_ACK (0x02)!
//              - Verifies strict open-drain compliance (0 violations).
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_hdmi_cec;
  localparam int T = 16; // 0.1 ms tick scaled to 16 clocks (2.4 ms bit = 24T = 384 clks)

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  reg peer_pull_low = 1'b0;
  wire host_pull_low = uio_oe[0] && !uio_out[0];
  wire cec_bus = (host_pull_low || peer_pull_low) ? 1'b0 : 1'b1;
  wire [7:0] uio_in = {7'h7F, cec_bus};

  wire mem_en, mem_we;
  wire [7:0] mem_addr;
  wire [63:0] mem_wdata;
  reg  [63:0] mem_rdata;
  reg  [63:0] sram [0:255];

  wire core_run, trapped, halted;
  wire [7:0] exec_pc;
  wire tx_serial_out, tx_frame_busy, tx_frame_done;

  int od_violations = 0;
  always @(posedge clk) begin
    if (rst_n && core_run && uio_oe[0] && uio_out[0]) od_violations <= od_violations + 1;
  end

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

  task automatic host_write_csr(input logic [6:0] addr, input logic [7:0] data);
    logic [5:0] dummy;
    begin
      host_beat(1'b1, 6'b000000, dummy);
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy);
      host_beat(1'b0, {2'b00, data[3:0]}, dummy);
      host_beat(1'b0, {2'b01, data[7:4]}, dummy);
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
        errors = errors + 1;
        $display("  [FAIL] %s", msg);
      end else begin
        $display("  [PASS] %s", msg);
      end
    end
  endtask

  // HDMI-CEC Follower / Competing-Initiator BFM
  task automatic run_cec_peer(
      input  bit          send_ack,
      input  int          force_arb_bit, // -1 = none, 0..8 = pull LOW during that bit
      output int          start_lo_t,
      output int          start_hi_t,
      output logic [8:0]  cap_block,
      output int          bit_errs
  );
    int c, b, lo_c;
    bit arb_lost;
    begin
      peer_pull_low = 1'b0;
      cap_block = 9'h0;
      bit_errs  = 0;
      arb_lost  = 1'b0;

      // Capture Start Bit (37T LOW, 8T HIGH)
      while (cec_bus !== 1'b0) @(posedge clk);
      c = 0; while (cec_bus === 1'b0) begin c = c + 1; @(posedge clk); end
      start_lo_t = (c + T/2) / T;
      c = 0; while (cec_bus === 1'b1) begin c = c + 1; @(posedge clk); end
      start_hi_t = (c + T/2) / T;

      // Capture 9 bits (8 data + 1 EOM)
      // Icarus rejects `return` from a task, so abort the remaining bit
      // capture and the follower-ACK window with a flag instead.
      for (b = 0; b < 9 && !arb_lost; b = b + 1) begin
        if (b > 0) while (cec_bus !== 1'b0) @(posedge clk);
        if (b == force_arb_bit) begin
          // Competing initiator drives Logic 0 (15T LOW) to win arbitration!
          peer_pull_low = 1'b1;
          repeat (15 * T) @(posedge clk);
          peer_pull_low = 1'b0;
          arb_lost = 1'b1;
        end else begin
          lo_c = 0;
          while (cec_bus === 1'b0) begin lo_c = lo_c + 1; @(posedge clk); end
          if (lo_c >= 13 * T && lo_c <= 17 * T)      cap_block = {cap_block[7:0], 1'b0};
          else if (lo_c >= 4 * T && lo_c <= 8 * T)   cap_block = {cap_block[7:0], 1'b1};
          else                                       bit_errs = bit_errs + 1;
        end
      end

      // 10th Bit (Follower ACK): wait for falling edge, then pull LOW for 15T if send_ack
      if (!arb_lost) begin
        while (cec_bus !== 1'b0) @(posedge clk);
        if (send_ack) begin
          peer_pull_low = 1'b1;
          repeat (15 * T) @(posedge clk);
          peer_pull_low = 1'b0;
        end
        repeat (10 * T) @(posedge clk);
      end
    end
  endtask

  int i, slo, shi, berrs;
  logic [8:0] cap9;
  logic [31:0] st_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_hdmi_cec: HDMI-CEC Open-Drain Arbitrated Control Bus Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/hdmi_cec.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_CH0_OE_SRC, 8'h01); // Open-drain safe before boot
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(T / 2 - 1));
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    // Step 1: CEC Header 0x40 (0100_0000, EOM=1) -> Follower ACKs -> status 0x10
    fork
      host_push_tx({8'h40, 1'b1, 23'h0});
      run_cec_peer(1'b1, -1, slo, shi, cap9, berrs);
    join
    repeat (10 * T) @(posedge clk);
    host_pop_rx_tagged(st_word, is_st);
    check(slo >= 36 && slo <= 38 && shi >= 7 && shi <= 9,
          $sformatf("HDMI-CEC Start Bit = %0dT LOW / %0dT HIGH (spec 37T/8T)", slo, shi));
    check(berrs == 0 && cap9 == {8'h40, 1'b1} && is_st && st_word[31:24] == 8'h10,
          $sformatf("HDMI-CEC Block ACK: data=0x%02X, EOM=%0b, errs=%0d, st=0x%02X",
                    cap9[8:1], cap9[0], berrs, st_word[31:24]));

    // Step 2: Multi-master Arbitration Loss during bit 1 (0x40 has bit 1 = 1!)
    fork
      host_push_tx({8'h40, 1'b1, 23'h0});
      run_cec_peer(1'b0, 1, slo, shi, cap9, berrs);
    join
    repeat (10 * T) @(posedge clk);
    host_pop_rx_tagged(st_word, is_st);
    check(is_st && st_word[31:24] == 8'h04,
          $sformatf("HDMI-CEC Hardware Arbitration Loss aborted cleanly (st=0x%02X, expected 0x04)", st_word[31:24]));

    // Step 3: CEC Follower NACK (0x4F, EOM=1, no ACK) -> status 0x02
    fork
      host_push_tx({8'h4F, 1'b1, 23'h0});
      run_cec_peer(1'b0, -1, slo, shi, cap9, berrs);
    join
    repeat (20 * T) @(posedge clk);
    host_pop_rx_tagged(st_word, is_st);
    check(berrs == 0 && cap9 == {8'h4F, 1'b1} && is_st && st_word[31:24] == 8'h02,
          $sformatf("HDMI-CEC Block NACK: data=0x%02X, st=0x%02X (expected 0x02)", cap9[8:1], st_word[31:24]));
    check(od_violations == 0, $sformatf("Strict open-drain compliance on CEC (violations=%0d)", od_violations));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_hdmi_cec");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_hdmi_cec (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #6000000;
    $display("REGRESS FAIL: tb_hdmi_cec (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
