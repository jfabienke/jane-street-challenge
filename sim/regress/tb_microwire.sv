// ============================================================================
// File: sim/regress/tb_microwire.sv
// Description: Full-core regression bench for National Microwire (93C46 EEPROM)
//              Held-Out Sealed Draw Protocol #8 (drand 6692565):
//              - Active-HIGH CS, 9-bit MSB-first READ command (SB=1, OP=10,
//                Addr=0x05 -> 9'b1_10_000101) on SI, followed by 16-bit EEPROM
//                word (0xBEEF) driven by simulated 93C46 on SO (changed on
//                rising SK, sampled by master on falling SK!).
//              - Optional +SIGROK_VCD=<path> dumps (cs, sk, si, so) for
//                independent sigrok-cli -P microwire verification.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_microwire;
  localparam int T = 16;

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  reg  so_drv = 1'b0;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;
  wire [7:0] uio_in = {4'h0, so_drv, uio_out[2], uio_out[1], uio_out[0]};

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

  // Named wire probes for sigrok-cli -P microwire
  wire si = uio_out[0];
  wire sk = uio_out[1];
  wire cs = uio_out[2];
  wire so = uio_in[3];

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
        errors = errors + 1;
        $display("  [FAIL] %s", msg);
      end else begin
        $display("  [PASS] %s", msg);
      end
    end
  endtask

  // 93C46 READ Addr=0x05: {SB=1, OP=2'b10, ADDR=6'h05} = 9'b1_10_000101 -> left-aligned 0xC280_0000
  localparam logic [8:0]  CMD9     = 9'b1_10_000101;
  localparam logic [15:0] EE_DATA  = 16'hBEEF;

  int i, b;
  logic [8:0]  cap_cmd;
  logic [31:0] rx_word, st_word;
  logic is_st0, is_st1;
  string vcd_path;

  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, cs, sk, si, so);
    end

    $display("==================================================================");
    $display("  tb_microwire: National Microwire (93C46 EEPROM) READ Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/microwire.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(T / 2 - 1));
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);
    check(cs === 1'b0 && sk === 1'b0 && si === 1'b0, "Microwire idle: CS=0, SK=0, SI=0");

    cap_cmd = 9'h0;
    fork
      host_push_tx({CMD9, 23'h0});
      begin
        @(posedge cs); // Active-HIGH CS!
        // Capture 9-bit command on rising SK
        for (b = 8; b >= 0; b = b - 1) begin
          @(posedge sk);
          cap_cmd[b] = si;
          @(negedge sk);
        end
        // 93C46 changes SO on rising SK; master samples SO on falling SK!
        for (b = 15; b >= 0; b = b - 1) begin
          @(posedge sk);
          #1;
          so_drv = EE_DATA[b];
          @(negedge sk);
        end
        @(negedge cs);
        so_drv = 1'b0;
      end
    join
    repeat (60) @(posedge clk);

    host_pop_rx_tagged(rx_word, is_st0);
    host_pop_rx_tagged(st_word, is_st1);

    check(cap_cmd == CMD9,
          $sformatf("Microwire 9-bit READ cmd = %b (SB=%0d, OP=%b, Addr=0x%02X)",
                    cap_cmd, cap_cmd[8], cap_cmd[7:6], cap_cmd[5:0]));
    check(!is_st0 && rx_word[15:0] == EE_DATA,
          $sformatf("Microwire 16-bit SO read = 0x%04X (expected 0x%04X)", rx_word[15:0], EE_DATA));
    check(is_st1 && st_word[31:24] == 8'h10 && cs === 1'b0,
          $sformatf("Microwire Layer-1 status = 0x%02X, CS deasserted LOW", st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_microwire");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_microwire (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_microwire (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
