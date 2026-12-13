// ============================================================================
// File: sim/regress/tb_lin_hex.sv
// Description: Full-core regression bench for compiled OCaml lin.hex on frozen
//              Gate G1 RTL (18493a2):
//              - Transmits LIN 2.2A / ISO 17987 Master Frame:
//                13-bit dominant Synch Break + 1-bit delimiter + 0x55 Sync +
//                PID 0xA3 (ID=0x23, P0=0, P1=1) + Data [0x11, 0x22, 0x33, 0x44]
//                + Enhanced Checksum 0xB1.
//              - Independently decodes the break + all 7 UART 8N1 bytes on
//                uio_out[0] and dumps +SIGROK_VCD=<path> for sigrok-cli -P lin.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_lin_hex;
  // Scaled simulation timing: 40 clocks/bit -> resampled to 19,200 bps for sigrok -P lin
  localparam int T_BIT = 40;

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

  // Named wire probe for sigrok-cli -P lin:lin=lin
  wire lin = uio_out[0];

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
      $dumpvars(0, lin);
    end
  end

  initial begin
    int i, b, cyc, brk_clks, next_w;
    logic [7:0] exp_bytes [0:6];
    logic [31:0] tx_words [0:7];
    logic [7:0] got_b, dma_st;
    logic [31:0] rx_w;
    logic rx_is_stat;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/lin.hex", sram);

    // Word 0: 13 dominant '0' bits + 1 recessive '1' delimiter (LSB-first)
    tx_words[0] = 32'h0000_2000;
    // Bytes: Sync=0x55, PID=0xA3 (ID=0x23), Data=0x11,0x22,0x33,0x44, Checksum=0xB1
    exp_bytes[0] = 8'h55;
    exp_bytes[1] = 8'hA3;
    exp_bytes[2] = 8'h11;
    exp_bytes[3] = 8'h22;
    exp_bytes[4] = 8'h33;
    exp_bytes[5] = 8'h44;
    exp_bytes[6] = 8'hB1;
    for (i = 0; i < 7; i = i + 1)
      tx_words[i + 1] = {22'd0, 1'b1, exp_bytes[i], 1'b0}; // 8N1 LSB-first

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02); // CSR_IRQ_MASK = rx_ready (fires on final Layer-1 status push)
    host_write_csr(7'h08, 8'd40); // Timer0 = 40 clks/bit
    host_write_csr(7'h09, 8'd0);
    host_write_csr(7'h0A, 8'd0);

    // Pre-load first 4 words, start core
    for (i = 0; i < 4; i = i + 1) host_push_tx(tx_words[i]);
    next_w = 4;
    host_write_csr(7'h00, 8'h01);

    fork
      // Thread 1: Refill TX FIFO with remaining 4 words
      begin
        while (next_w < 8) begin
          host_read_csr(7'h03, dma_st);
          if (dma_st[2:0] < 3'd4) begin
            host_push_tx(tx_words[next_w]);
            next_w = next_w + 1;
          end else begin
            repeat (10) @(posedge clk);
          end
        end
      end
      // Thread 2: Measure 13-bit Break + decode all 7 UART 8N1 bytes
      begin
        cyc = 0;
        while (lin === 1'b1 && cyc < 500) begin @(posedge clk); cyc = cyc + 1; end
        brk_clks = 0;
        while (lin === 1'b0 && brk_clks < 1000) begin @(posedge clk); brk_clks = brk_clks + 1; end
        check(brk_clks >= 13 * T_BIT - 4 && brk_clks <= 13 * T_BIT + 4,
              $sformatf("LIN 13-bit Synch Break width (%0d clks, exp ~%0d)", brk_clks, 13 * T_BIT));

        for (i = 0; i < 7; i = i + 1) begin
          cyc = 0;
          while (lin === 1'b1 && cyc < 400) begin @(posedge clk); cyc = cyc + 1; end
          check(lin === 1'b0, $sformatf("LIN byte %0d start bit detected", i));
          repeat (T_BIT + T_BIT / 2) @(posedge clk);
          got_b = 8'h00;
          for (b = 0; b < 8; b = b + 1) begin
            got_b[b] = lin;
            repeat (T_BIT) @(posedge clk);
          end
          check(lin === 1'b1, $sformatf("LIN byte %0d stop bit HIGH", i));
          check(got_b === exp_bytes[i],
                $sformatf("LIN byte %0d (got 0x%02x exp 0x%02x)", i, got_b, exp_bytes[i]));
        end
      end
    join

    cyc = 0;
    while (!uo_out[7] && cyc < 500) begin @(posedge clk); cyc = cyc + 1; end
    check(uo_out[7] === 1'b1, "IRQ asserted on LIN frame completion");
    check(!trapped, "no hardware trap during LIN TX");

    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10, "Layer-1 status 0x10 received");

    repeat (200) @(posedge clk);

    if (errors == 0)
      $display("REGRESS PASS: tb_lin_hex (13b Break + Sync 0x55 + PID 0xA3 + 4B + EnhCsum 0xB1)");
    else begin
      $display("FAIL: tb_lin_hex (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
