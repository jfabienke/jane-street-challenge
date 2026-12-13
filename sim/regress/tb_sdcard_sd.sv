// ============================================================================
// File: sim/regress/tb_sdcard_sd.sv
// Description: Full-core regression bench for Native 1-Bit SD Bus Command
//              Engine on frozen Gate G1 RTL (18493a2) using compiled
//              sdcard_sd.hex:
//              - Transmits SD CMD0 (GO_IDLE_STATE, arg=0x00000000) and CMD8
//                (SEND_IF_COND, arg=0x000001AA) with SBB-01 hardware CRC-7
//                (poly 0x09 = x^7+x^3+1) computing the exact 7-bit CRCs
//                (0x4A -> byte 0x95 for CMD0; 0x43 -> byte 0x87 for CMD8).
//              - Independently samples CMD on every rising edge of SD_CLK,
//                checks all 48 bits of both commands, and dumps
//                +SIGROK_VCD=<path> for sigrok-cli -P sdcard_sd.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_sdcard_sd;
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

  // Named wire probes for sigrok-cli -P sdcard_sd:cmd=cmd:clk=clk
  wire cmd    = uio_out[0];
  wire sd_clk = uio_out[1];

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

  // Independent SD CMD rising-edge sampler
  logic [47:0] cap_cmd;
  int cap_bits;
  bit capture_en = 1'b0;
  always @(posedge sd_clk) begin
    if (capture_en && cap_bits < 48) begin
      cap_cmd = {cap_cmd[46:0], cmd};
      cap_bits = cap_bits + 1;
    end
  end

  string vcd_path;
  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, cmd, sd_clk);
    end
  end

  task automatic send_and_verify_sd_cmd(
    input logic [39:0] cmd40,
    input logic [7:0]  exp_crc_stop,
    input string       label
  );
    logic [31:0] rx_w;
    logic rx_is_stat;
    int cyc;
    begin
      cap_cmd = 48'd0;
      cap_bits = 0;
      capture_en = 1'b1;
      host_push_tx(cmd40[39:8]);            // Upper 32 bits
      host_push_tx({cmd40[7:0], 24'd0});    // Lower 8 bits (MSB-aligned)
      host_push_tx(32'hFFFF_FFFF);          // Stop bit '1' + 8 idle clocks
      // Wait for all 48 SD CMD bits + trailing 8 clocks to complete
      cyc = 0;
      while ((cap_bits < 48 || tx_frame_busy) && cyc < 4000) begin @(posedge clk); cyc = cyc + 1; end
      repeat (60) @(posedge clk);
      capture_en = 1'b0;
      check(cap_bits == 48, $sformatf("%s: captured 48 SD CMD bits (got %0d)", label, cap_bits));
      check(cap_cmd === {cmd40, exp_crc_stop},
            $sformatf("%s: 48-bit frame with HW CRC-7 (got 0x%012x exp 0x%012x)",
                      label, cap_cmd, {cmd40, exp_crc_stop}));
      host_pop_rx_tagged(rx_w, rx_is_stat);
      check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10,
            $sformatf("%s: Layer-1 status 0x10", label));
      host_write_csr(7'h05, 8'hFF); // Clear IRQ
      repeat (60) @(posedge clk);
    end
  endtask

  initial begin
    int i;
    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/sdcard_sd.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h02); // CSR_IRQ_MASK = rx_ready (fires on final Layer-1 status push)
    host_write_csr(7'h08, 8'd20); // Timer0 = 20 clks/bit (2.5 MHz SD_CLK)
    host_write_csr(7'h09, 8'd0);
    host_write_csr(7'h0E, 8'd10); // Sample pt = 10
    host_write_csr(7'h00, 8'h01); // RUN
    repeat (80) @(posedge clk);

    // CMD0 (GO_IDLE_STATE): 01_000000 00000000_00000000_00000000_00000000 + CRC7=0x4A + stop=1 => 0x95
    send_and_verify_sd_cmd(40'h40_0000_0000, 8'h95, "CMD0");
    // CMD8 (SEND_IF_COND):  01_001000 00000000_00000000_00000001_10101010 + CRC7=0x43 + stop=1 => 0x87
    send_and_verify_sd_cmd(40'h48_0000_01AA, 8'h87, "CMD8");

    check(!trapped, "no hardware trap during SD native CMD0/CMD8");
    repeat (100) @(posedge clk);

    if (errors == 0)
      $display("REGRESS PASS: tb_sdcard_sd (CMD0 CRC7=0x95, CMD8 CRC7=0x87)");
    else begin
      $display("FAIL: tb_sdcard_sd (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
