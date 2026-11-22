// ============================================================================
// File: sim/regress/tb_swd_rw.sv
// Description: Full-core regression bench for ARM SWD (ADIv5.2/ADIv6) Full
//              Bidirectional Read + Write + AP Access — Wave 3A Protocol (#31):
//              - Step 1: DP Read  IDCODE (0xA5) -> ACK_OK + 0x0BC12477 + HW par
//              - Step 2: DP Write SELECT (0xB1) -> ACK_OK + 0x010000F0 + HW par
//              - Step 3: AP Write TAR    (0x8B) -> ACK_OK + 0x20000000 + HW par
//              - Step 4: AP Read  DRW    (0x9F) -> ACK_WAIT (010) -> status 0x02
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_swd_rw;
  localparam int T = 16;

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  reg  tgt_drive = 1'b0;
  reg  tgt_swdio = 1'b1;
  wire swdio_bus = uio_oe[0] ? uio_out[0] : (tgt_drive ? tgt_swdio : 1'b1);
  wire swclk_bus = uio_oe[1] ? uio_out[1] : 1'b0;
  wire [7:0] uio_in = {6'h3F, swclk_bus, swdio_bus};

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

  // Full ADIv5.2 SWD Target BFM (handles Read & Write, ACK_OK / WAIT / FAULT)
  task automatic run_swd_target(
      input  logic [2:0]  ack_code,
      input  logic [31:0] rdata_val,
      output logic [7:0]  cap_req,
      output logic [31:0] cap_wdata,
      output logic        cap_wpar,
      output int          swclk_cnt
  );
    int c;
    logic is_read;
    begin
      cap_req   = 8'h00;
      cap_wdata = 32'h0;
      cap_wpar  = 1'b0;
      swclk_cnt = 0;
      tgt_drive = 1'b0;
      tgt_swdio = 1'b1;

      // 8-bit Request LSB-first
      for (c = 0; c < 8; c = c + 1) begin
        @(posedge swclk_bus);
        cap_req[c] = swdio_bus;
        swclk_cnt = swclk_cnt + 1;
      end
      is_read = cap_req[2]; // RnW bit

      // Cycle 8: TRN -> Target drives ACK[0] after posedge 8
      @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1;
      tgt_drive = 1'b1; tgt_swdio = ack_code[0];

      // Cycle 9: ACK[0] sampled -> launch ACK[1]
      @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1;
      tgt_swdio = ack_code[1];

      // Cycle 10: ACK[1] sampled -> launch ACK[2]
      @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1;
      tgt_swdio = ack_code[2];

      if (ack_code != 3'b001) begin
        // Non-OK ACK: release after ACK[2] + 2 TRN/Idle clocks (13 total)
        @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1;
        tgt_drive = 1'b0; tgt_swdio = 1'b1;
        @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1;
      end else if (is_read) begin
        // SWD Read: launch 32b RDATA + 1b even parity + release for 2 TRN/Idle (46 total)
        for (c = 0; c < 32; c = c + 1) begin
          @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1;
          tgt_swdio = rdata_val[c];
        end
        @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1;
        tgt_swdio = ^rdata_val; // Even parity bit
        @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1;
        tgt_drive = 1'b0; tgt_swdio = 1'b1;
        @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1;
      end else begin
        // SWD Write: release after ACK[2] (Cycle 11), 1-clock T->H TRN (Cycle 12),
        // sample 32b WDATA (Cycles 13..44) + 1b parity (Cycle 45) + 8b Idle (Cycles 46..53) = 54 total
        @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1; // Cycle 11: ACK[2] sampled by host -> target releases
        tgt_drive = 1'b0; tgt_swdio = 1'b1;
        @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1; // Cycle 12: 1-clock T->H Turnaround (hi-Z)
        for (c = 0; c < 32; c = c + 1) begin
          @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1;
          cap_wdata[c] = swdio_bus;
        end
        @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1;
        cap_wpar = swdio_bus;
        for (c = 0; c < 8; c = c + 1) begin
          @(posedge swclk_bus); swclk_cnt = swclk_cnt + 1; // 8 trailing idle clocks (ADIv5.2/v6 §B4.2.4)
        end
      end
      @(negedge swclk_bus);
    end
  endtask

  int i, clks;
  logic [7:0]  cap_req;
  logic [31:0] cap_wd, rx_word, st_word;
  logic cap_wp, is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_swd_rw: ARM SWD ADIv5.2 Full Read + Write + AP Access Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/swd_rw.hex", sram);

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

    // Step 1: DP Read IDCODE (req=0xA5, host_flag0=0) -> 0x0BC12477
    host_write_csr(CSR_COND_PIN_SEL, 8'h20);
    fork
      host_push_tx(32'h0000_00A5);
      run_swd_target(3'b001, 32'h0BC1_2477, cap_req, cap_wd, cap_wp, clks);
    join
    repeat (40) @(posedge clk);
    host_pop_rx_tagged(rx_word, is_st);
    host_pop_rx_tagged(st_word, is_st);
    check(cap_req == 8'hA5 && rx_word == 32'h0BC1_2477 && clks == 46 &&
          is_st && st_word[31:24] == 8'h01 && st_word[14] == 1'b1,
          $sformatf("SWD DP Read IDCODE = 0x%08X (clks=%0d, par_ok=%0b, st=0x%02X)",
                    rx_word, clks, st_word[14], st_word[31:24]));

    // Step 2: DP Write SELECT (req=0xB1, host_flag0=1, WDATA=0x0100_00F0, HW parity=1)
    host_write_csr(CSR_COND_PIN_SEL, 8'h60);
    fork
      begin
        host_push_tx(32'h0000_00B1);
        host_push_tx(32'h0100_00F0);
      end
      run_swd_target(3'b001, 32'h0, cap_req, cap_wd, cap_wp, clks);
    join
    repeat (40) @(posedge clk);
    host_pop_rx_tagged(st_word, is_st);
    check(cap_req == 8'hB1 && cap_wd == 32'h0100_00F0 && cap_wp == (^32'h0100_00F0) &&
          clks == 54 && is_st && st_word[31:24] == 8'h11,
          $sformatf("SWD DP Write SELECT = 0x%08X (HW par=%0b, clks=%0d, st=0x%02X)",
                    cap_wd, cap_wp, clks, st_word[31:24]));

    // Step 3: AP Write TAR (req=0x8B, host_flag0=1, WDATA=0x2000_0003, HW parity=1)
    fork
      begin
        host_push_tx(32'h0000_008B);
        host_push_tx(32'h2000_0003);
      end
      run_swd_target(3'b001, 32'h0, cap_req, cap_wd, cap_wp, clks);
    join
    repeat (40) @(posedge clk);
    host_pop_rx_tagged(st_word, is_st);
    check(cap_req == 8'h8B && cap_wd == 32'h2000_0003 && cap_wp == (^32'h2000_0003) &&
          clks == 54 && is_st && st_word[31:24] == 8'h11,
          $sformatf("SWD AP Write TAR = 0x%08X (HW par=%0b, clks=%0d, st=0x%02X)",
                    cap_wd, cap_wp, clks, st_word[31:24]));

    // Step 4: AP Read DRW (req=0x9F, host_flag0=0) -> ACK_WAIT (010) -> status 0x02
    host_write_csr(CSR_COND_PIN_SEL, 8'h20);
    fork
      host_push_tx(32'h0000_009F);
      run_swd_target(3'b010, 32'h0, cap_req, cap_wd, cap_wp, clks);
    join
    repeat (40) @(posedge clk);
    host_pop_rx_tagged(st_word, is_st);
    check(cap_req == 8'h9F && clks == 13 && is_st && st_word[31:24] == 8'h02,
          $sformatf("SWD AP Read ACK_WAIT handled cleanly (clks=%0d, st=0x%02X)", clks, st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_swd_rw");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_swd_rw (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_swd_rw (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
