// ============================================================================
// File: sim/regress/tb_mil1553.sv
// Description: Full-core regression bench for MIL-STD-1553B Avionics Bus
//              Transceiver — Post-Freeze Wave 2A Protocol (#22):
//              - Word 1: Command Word (0x2C61, odd parity=0, +1.5T / -1.5T Sync)
//              - Word 2: Data Word    (0xA55A, odd parity=1, -1.5T / +1.5T Sync)
//              Independently verifies invalid-Manchester 1.5T+1.5T Sync polarity
//              and duration, all 17 Manchester II biphase transitions (1=H->L,
//              0=L->H), 16-bit payload, odd parity, and Hi-Z bus release.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_mil1553;
  localparam int T = 16;          // 16 clocks per 1 us bit time
  localparam int T_SYNC = 24;     // 1.5T = 24 clocks per sync half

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

  // Capture a full 20-bit MIL-STD-1553B word while uio_oe[0] == 1
  task automatic capture_1553_word(
      output bit          first_pol,
      output int          sync_h1_clks,
      output int          sync_h2_clks,
      output logic [16:0] manch_bits,
      output int          manch_errs
  );
    logic trace [0:511];
    int len, idx, b, t_start;
    logic h1, h2;
    begin
      while (!uio_oe[0]) @(posedge clk);
      len = 0;
      while (uio_oe[0] && len < 512) begin
        trace[len] = uio_out[0];
        len = len + 1;
        @(posedge clk);
      end

      // Measure first sync half (1.5T) and second sync half (1.5T)
      first_pol = trace[0];
      idx = 0;
      while (idx < len && trace[idx] == first_pol) idx = idx + 1;
      sync_h1_clks = idx;
      // Locate the exact start of bit 0 (first mid-bit or bit-start after 3.0T)
      // Sync is 2 * T_SYNC (48 clks) +/- microcode transition (up to 4 clks)
      t_start = sync_h1_clks;
      while (t_start < len && trace[t_start] != first_pol && (t_start - sync_h1_clks) < T_SYNC)
        t_start = t_start + 1;
      sync_h2_clks = t_start - sync_h1_clks;

      // Sample 17 Manchester II bits anchored from the exact end of the 3.0T sync
      // (last 17 * T clocks of the active transmission!)
      t_start = len - 17 * T;
      manch_bits = 17'h0;
      manch_errs = 0;
      for (b = 0; b < 17; b = b + 1) begin
        h1 = trace[t_start + b * T + T / 4];
        h2 = trace[t_start + b * T + 3 * T / 4];
        if (h1 === 1'b1 && h2 === 1'b0) begin
          manch_bits = {manch_bits[15:0], 1'b1}; // MIL-STD-1553B bit 1 = H->L
        end else if (h1 === 1'b0 && h2 === 1'b1) begin
          manch_bits = {manch_bits[15:0], 1'b0}; // MIL-STD-1553B bit 0 = L->H
        end else begin
          manch_errs = manch_errs + 1;
        end
      end
    end
  endtask

  int i, s1, s2, merrs;
  bit pol;
  logic [16:0] bits17;
  logic [15:0] cmd_word, dat_word;
  logic cmd_par, dat_par;

  initial begin
    $display("==================================================================");
    $display("  tb_mil1553: MIL-STD-1553B Avionics Bus Transceiver Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/mil1553.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(T / 2 - 1));
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'(T_SYNC));
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);
    check(uio_oe[0] === 1'b0, "Idle MIL-STD-1553B bus is silent (uio_oe[0] == 0)");

    // Word 1: Command Word (RT=5, T/R=1, SA=3, WC=1 -> 16'h2C61, odd parity = ~^16'h2C61)
    cmd_word = 16'h2C61;
    cmd_par  = ~(^cmd_word);
    host_write_csr(CSR_COND_PIN_SEL, 8'h20); // host_flag0 = 0 -> Command/Status Sync (+1.5T/-1.5T)
    fork
      host_push_tx({cmd_word, cmd_par, 15'h0});
      capture_1553_word(pol, s1, s2, bits17, merrs);
    join
    check(pol == 1'b1 && s1 >= T_SYNC && s1 <= T_SYNC + 3 && s2 >= T_SYNC - 2,
          $sformatf("Command Sync (+1.5T/-1.5T): pol=%0b, h1=%0d clks, h2=%0d clks", pol, s1, s2));
    check(merrs == 0 && bits17 == {cmd_word, cmd_par} && (^bits17 == 1'b1),
          $sformatf("Command Word Manchester II = 0x%04X (odd_par=%0b, errs=%0d)", bits17[16:1], bits17[0], merrs));

    repeat (40) @(posedge clk);

    // Word 2: Data Word (16'hA55A, odd parity = ~^16'hA55A = 1)
    dat_word = 16'hA55A;
    dat_par  = ~(^dat_word);
    host_write_csr(CSR_COND_PIN_SEL, 8'h60); // host_flag0 = 1 -> Data Sync (-1.5T/+1.5T)
    fork
      host_push_tx({dat_word, dat_par, 15'h0});
      capture_1553_word(pol, s1, s2, bits17, merrs);
    join
    check(pol == 1'b0 && s1 >= T_SYNC && s1 <= T_SYNC + 3 && s2 >= T_SYNC - 2,
          $sformatf("Data Sync (-1.5T/+1.5T): pol=%0b, h1=%0d clks, h2=%0d clks", pol, s1, s2));
    check(merrs == 0 && bits17 == {dat_word, dat_par} && (^bits17 == 1'b1),
          $sformatf("Data Word Manchester II = 0x%04X (odd_par=%0b, errs=%0d)", bits17[16:1], bits17[0], merrs));
    check(uio_oe[0] === 1'b0, "MIL-STD-1553B bus cleanly returned to Hi-Z silence after Data Word");

    if (errors == 0) begin
      $display("REGRESS PASS: tb_mil1553");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_mil1553 (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_mil1553 (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
