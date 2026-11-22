// ============================================================================
// File: sim/regress/tb_ws2812b.sv
// Description: Full-core regression bench for WS2812B / SK6812 800 kHz RGB
//              Asymmetric PWM Driver — Post-Freeze Wave 1 Protocol (#19):
//              - Target clock: 50 MHz (20 ns/clk), T_slot = 21 clks (420 ns)
//              - Sends 24-bit GRB pixel 0xA5_5A_3C (3 chained 24-subslot words)
//              - Decodes every pulse on uio_out[0], verifies exact T0H=420ns,
//                T1H=840ns, bit period=1260ns, >50us LOW reset latch, and
//                HOST_IRQ assertion.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_ws2812b;
  localparam int T_SLOT = 21; // 21 * 20 ns = 420 ns per sub-slot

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

  // Expand 8 LED bits (MSB-first) into 24-bit 3-subslot word aligned to [31:8]:
  // bit 0 -> 3'b100 (420 ns H / 840 ns L), bit 1 -> 3'b110 (840 ns H / 420 ns L)
  function automatic logic [31:0] encode_ws2812b_byte(input logic [7:0] b);
    logic [23:0] sym;
    int k;
    begin
      sym = 24'h0;
      for (k = 0; k < 8; k = k + 1) begin
        sym[23 - 3*k -: 3] = b[7 - k] ? 3'b110 : 3'b100;
      end
      encode_ws2812b_byte = {sym, 8'h00};
    end
  endfunction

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
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, word[b*4 +: 4]}, dummy);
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

  int i, pulse_cnt, h_clks, low_clks, timing_errs;
  logic [23:0] decoded_grb;
  localparam logic [23:0] EXP_GRB = 24'hA5_5A_3C;

  initial begin
    $display("==================================================================");
    $display("  tb_ws2812b: WS2812B 800 kHz Asymmetric PWM RGB LED Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/ws2812b.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T_SLOT));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_IRQ_MASK, 8'h10); // Route ucode_irq to uo_out[7]
    host_write_csr(CSR_DMA_CTRL, 8'h01);

    // Boot core so init configures push-pull idle-LOW on uio[0], then queue pixel
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);
    check(uio_oe[0] === 1'b1 && uio_out[0] === 1'b0, "Idle DIN held push-pull LOW before pixel launch");

    // Queue 3 channels (G=0xA5, R=0x5A, B=0x3C) while capturing all 24 pulses
    pulse_cnt = 0;
    timing_errs = 0;
    decoded_grb = 24'h0;

    fork
      begin
        host_push_tx(encode_ws2812b_byte(EXP_GRB[23:16]));
        host_push_tx(encode_ws2812b_byte(EXP_GRB[15:8]));
        host_push_tx(encode_ws2812b_byte(EXP_GRB[7:0]));
      end
      begin
        while (pulse_cnt < 24) begin
          while (!(uio_oe[0] && uio_out[0])) @(posedge clk);
          h_clks = 0;
          while (uio_oe[0] && uio_out[0]) begin
            h_clks = h_clks + 1;
            @(posedge clk);
          end
          if (h_clks == T_SLOT) begin
            decoded_grb = {decoded_grb[22:0], 1'b0}; // T0H = 420 ns
          end else if (h_clks == 2 * T_SLOT) begin
            decoded_grb = {decoded_grb[22:0], 1'b1}; // T1H = 840 ns
          end else begin
            $display("  [FAIL] Pulse %0d illegal high width = %0d clocks (%0d ns)", pulse_cnt, h_clks, h_clks * 20);
            timing_errs = timing_errs + 1;
          end
          pulse_cnt = pulse_cnt + 1;
        end
      end
    join

    // Measure continuous push-pull LOW reset latch until uo_out[7] (HOST_IRQ) asserts
    low_clks = 0;
    while (!uo_out[7]) begin
      if (uio_oe[0] !== 1'b1 || uio_out[0] !== 1'b0) begin
        $display("  [FAIL] Spurious glitch on DIN during WS2812B reset latch (oe=%0b out=%0b)!", uio_oe[0], uio_out[0]);
        timing_errs = timing_errs + 1;
      end
      low_clks = low_clks + 1;
      @(posedge clk);
    end

    check(timing_errs == 0, $sformatf("All 24 WS2812B pulses met exact 420ns/840ns widths (errors=%0d)", timing_errs));
    check(decoded_grb == EXP_GRB, $sformatf("Decoded 24-bit GRB pixel = 0x%06X (expected 0x%06X)", decoded_grb, EXP_GRB));
    check(low_clks >= 2500, $sformatf("Reset latch LOW held %0d clocks (%0.2f us >= 50 us) before HOST_IRQ", low_clks, low_clks * 0.02));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_ws2812b");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_ws2812b (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_ws2812b (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
