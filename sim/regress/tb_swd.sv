// ============================================================================
// File: sim/regress/tb_swd.sv
// Description: Full-core regression testbench for ARM Serial Wire Debug
//              (ADIv5.2) DP_IDCODE Read Transaction on proto_core:
//              - Matches tests/golden_vectors/swd_jtag_golden.json:
//                * 8-bit Request Byte 0xA5 (LSB-first: 1,0,1,0,0,1,0,1)
//                * 1-cycle Turnaround (Trn, SWDIO released OE=0)
//                * 3-bit Target ACK = ACK_OK (0b001 -> 1,0,0 LSB-first)
//                * 32-bit RDATA = 0x0BC12477 (LSB-first)
//                * 1-bit Even Parity = 0 (verified by SBB-01 1-bit Galois LFSR)
//                * 1-cycle Trailing Turnaround (46 total SWCLK cycles)
//              - Also verifies negative parity fault injection (parity=1 -> crc_valid=0)
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_swd;

  localparam int T = 16; // 16 clocks per SWCLK period

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_in;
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

  // SWD Physical Bus Model:
  // uio[0] = SWDIO (bidirectional with pull-up)
  // uio[1] = SWCLK (driven by host CH1)
  reg target_drive = 1'b0;
  reg target_swdio = 1'b1;

  wire swdio_bus = uio_oe[0] ? uio_out[0] : (target_drive ? target_swdio : 1'b1);
  wire swclk_bus = uio_oe[1] ? uio_out[1] : 1'b0;

  assign uio_in = {6'h3F, swclk_bus, swdio_bus};

  // Host Bus Tasks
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

  longint swclk_t0, swclk_period_ns;

  // Behavioral ADIv5.2 SWD Target BFM (46 SWCLK cycles on ACK_OK, 13 on WAIT/FAULT)
  task automatic run_swd_target_bfm(
      input  logic [2:0]  ack_bits,
      input  logic [31:0] idcode_val,
      input  logic        parity_bit,
      output logic [7:0]  captured_req,
      output bit          trn1_host_released,
      output int          total_swclk_edges
  );
    int c;
    begin
      captured_req = 8'h00;
      trn1_host_released = 1'b0;
      total_swclk_edges = 0;
      target_drive = 1'b0;
      target_swdio = 1'b1;

      // 1. Sample 8-bit Request Header on rising edges 0..7 of SWCLK
      for (c = 0; c < 8; c = c + 1) begin
        @(posedge swclk_bus);
        if (c == 0) swclk_t0 = $time;
        else if (c == 1) swclk_period_ns = ($time - swclk_t0);
        captured_req[c] = swdio_bus;
        total_swclk_edges = total_swclk_edges + 1;
      end

      // 2. Turnaround cycle (edge 8): verify host released SWDIO (uio_oe[0] == 0)
      @(posedge swclk_bus);
      trn1_host_released = (uio_oe[0] == 1'b0);
      total_swclk_edges = total_swclk_edges + 1;

      // 3. Drive 3-bit ACK on falling edges before rising edges 9..11
      for (c = 0; c < 3; c = c + 1) begin
        @(negedge swclk_bus);
        target_drive = 1'b1;
        target_swdio = ack_bits[c];
        @(posedge swclk_bus);
        total_swclk_edges = total_swclk_edges + 1;
      end

      // 4. Only drive 32-bit RDATA + 1-bit Parity when target responded ACK_OK (3'b001)
      if (ack_bits == 3'b001) begin
        for (c = 0; c < 32; c = c + 1) begin
          @(negedge swclk_bus);
          target_drive = 1'b1;
          target_swdio = idcode_val[c];
          @(posedge swclk_bus);
          total_swclk_edges = total_swclk_edges + 1;
        end

        // 5. Drive 33rd Parity bit immediately on falling edge after bit 31 (rising edge 44)
        @(negedge swclk_bus);
        target_drive = 1'b1;
        target_swdio = parity_bit;
        @(posedge swclk_bus);
        total_swclk_edges = total_swclk_edges + 1;
      end

      // 6. Trailing Turnaround (edge 45 or edge 12 on WAIT/FAULT): release SWDIO
      @(negedge swclk_bus);
      target_drive = 1'b0;
      target_swdio = 1'b1;
      @(posedge swclk_bus);
      total_swclk_edges = total_swclk_edges + 1;
      @(negedge swclk_bus);
    end
  endtask

  int i, swclk_cnt;
  logic [7:0] cap_req;
  bit trn_ok;
  logic [31:0] rx_word, status_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_swd: ARM Serial Wire Debug (ADIv5.2) DP_IDCODE Verification");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/swd.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(T / 2));
    host_write_csr(CSR_DMA_CTRL, 8'h01);

    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);

    // ------------------------------------------------------------------------
    // Step 1: Golden SWD_DP_IDCODE_READ (0xA5 -> ACK=001, IDCODE=0x0BC12477, Parity=0)
    // ------------------------------------------------------------------------
    $display("[Step 1] Executing 46-clock SWD_DP_IDCODE_READ (0xA5 -> 0x0BC12477, parity=0)...");
    fork
      host_push_tx(32'h0000_00A5);
      run_swd_target_bfm(3'b001, 32'h0BC1_2477, 1'b0, cap_req, trn_ok, swclk_cnt);
    join

    repeat (30) @(posedge clk);

    check(cap_req == 8'hA5,
          $sformatf("SWD Target captured exact 8-bit request 0x%02X (expected 0xA5)", cap_req));
    check(trn_ok,
          "Host released SWDIO (uio_oe[0]==0) during turnaround cycle");
    check(swclk_cnt == 46,
          $sformatf("SWD transaction clocked exact %0d SWCLK cycles (golden = 46)", swclk_cnt));
    check(swclk_period_ns == T * 20,
          $sformatf("SWCLK wire period is exact %0d clocks / %0d ns (not off-by-1)", swclk_period_ns / 20, swclk_period_ns));

    host_pop_rx_tagged(rx_word, is_st);
    check(!is_st && rx_word == 32'h0BC1_2477,
          $sformatf("RX FIFO Word 0 decoded 32-bit DP_IDCODE = 0x%08X", rx_word));

    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[31:24] == 8'h01 && status_word[14] == 1'b1,
          $sformatf("Layer-1 status word confirms ACK_OK (0x01) & hardware parity crc_valid=1 (0x%08X)", status_word));

    repeat (20) @(posedge clk);

    // ------------------------------------------------------------------------
    // Step 2: Negative Parity Fault Injection (parity=1 on 0x0BC12477 -> crc_valid=0)
    // ------------------------------------------------------------------------
    $display("[Step 2] Injecting corrupted 33rd parity bit (parity=1 -> crc_valid=0)...");
    fork
      host_push_tx(32'h0000_00A5);
      run_swd_target_bfm(3'b001, 32'h0BC1_2477, 1'b1, cap_req, trn_ok, swclk_cnt);
    join

    repeat (30) @(posedge clk);

    host_pop_rx_tagged(rx_word, is_st);
    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[14] == 1'b0,
          $sformatf("Hardware 1-bit Galois LFSR caught corrupted SWD parity bit (crc_valid=%0b)", status_word[14]));

    repeat (20) @(posedge clk);

    // ------------------------------------------------------------------------
    // Step 3: Target Responds ACK_WAIT (0b010) -> skips RDATA, pushes 0x02
    // ------------------------------------------------------------------------
    $display("[Step 3] Testing SWD Target ACK_WAIT (3'b010) handling...");
    fork
      host_push_tx(32'h0000_00A5);
      run_swd_target_bfm(3'b010, 32'h0000_0000, 1'b0, cap_req, trn_ok, swclk_cnt);
    join

    repeat (30) @(posedge clk);

    check(swclk_cnt == 13,
          $sformatf("ACK_WAIT clocked exact %0d SWCLK cycles (8 Req + 1 Trn + 3 ACK + 1 Trn = 13)", swclk_cnt));
    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[31:24] == 8'h02,
          $sformatf("Layer-1 status word accurately reports ACK_WAIT (0x%02X, raw=0x%08X)", status_word[31:24], status_word));

    repeat (20) @(posedge clk);

    // ------------------------------------------------------------------------
    // Step 4: Target Responds ACK_FAULT (0b100) -> skips RDATA, pushes 0x04
    // ------------------------------------------------------------------------
    $display("[Step 4] Testing SWD Target ACK_FAULT (3'b100) handling...");
    fork
      host_push_tx(32'h0000_00A5);
      run_swd_target_bfm(3'b100, 32'h0000_0000, 1'b0, cap_req, trn_ok, swclk_cnt);
    join

    repeat (30) @(posedge clk);

    check(swclk_cnt == 13,
          $sformatf("ACK_FAULT clocked exact %0d SWCLK cycles (13)", swclk_cnt));
    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[31:24] == 8'h04,
          $sformatf("Layer-1 status word accurately reports ACK_FAULT (0x%02X, raw=0x%08X)", status_word[31:24], status_word));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_swd");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_swd (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #2000000;
    $display("REGRESS FAIL: tb_swd (timeout)");
    $finish(1);
  end

endmodule
`default_nettype wire
