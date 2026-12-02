// ============================================================================
// File: sim/regress/tb_swim.sv
// Description: Full-core regression bench for STM8 SWIM Open-Drain Debug Bus
//              Held-Out Sealed Draw Protocol #3 (drand 6692565):
//              - Real-time 4 MHz SWIM timing (1 unit = 2 SWIM clks = 0.5 us
//                = 25 core clocks @ 50 MHz):
//                  * Sync frame: 64 units (32 us = 128 SWIM clks) LOW + 11u HIGH
//                  * Host sends SRST (start=0, cmd=000, par=0 -> 5 bits = 55u)
//                    with open-drain Hi-Z ACK slot where an STM8 target responder
//                    actively pulls SWIM LOW for 1 unit (ACK=1)!
//              - Optional +SIGROK_VCD=<path> dumps (swim) for independent
//                sigrok-cli -P swim verification (exact 4 MHz real-time!).
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_swim;
  localparam int T_UNIT = 25; // 25 clocks = 0.5 us = 2 SWIM clocks @ 4 MHz

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  reg target_drive_low = 1'b0;
  // Open-drain wired-AND bus with pull-up HIGH
  wire swim = (uio_oe[0] && !uio_out[0]) ? 1'b0 : (target_drive_low ? 1'b0 : 1'b1);
  wire [7:0] uio_in = {7'h00, swim};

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

  // Pack 5 host SWIM bits (each 11 units: '0' = 10'b0000000000_1 = 0x001, '1' = 11'b0_1111111111 = 0x3FF)
  // SRST: start=0, cmd=000, parity=0 -> 5 zeros (55 units) followed by all-1s Hi-Z ACK slot!
  //   bit0: [63:53] = 11'b00000000001
  //   bit1: [52:42] = 11'b00000000001
  //   bit2: [41:31] = 11'b00000000001
  //   bit3: [30:20] = 11'b00000000001
  //   bit4: [19:9]  = 11'b00000000001
  //   ack:  [8:0]   = 9'b111111111 (host Hi-Z; target drives ACK=1!)
  localparam logic [63:0] SRST_UNITS = {11'h001, 11'h001, 11'h001, 11'h001, 11'h001, 9'h1FF};

  int i, b, low_clks, sync_clks;
  logic [4:0] rx_cmd_bits;
  logic [31:0] st_word;
  logic is_st;
  string vcd_path;

  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, swim);
    end

    $display("==================================================================");
    $display("  tb_swim: STM8 SWIM 4 MHz Open-Drain Sync + SRST + ACK Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/swim.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T_UNIT));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);
    check(swim === 1'b1 && uio_oe[0] === 1'b0, "SWIM idle HIGH (Open-Drain Hi-Z)");

    // Preload 2 x 32-bit words (55 host units + 9 Hi-Z ACK units) + 1 trailing Hi-Z word
    rx_cmd_bits = 5'h1F;
    sync_clks = 0;
    fork
      begin
        host_push_tx(SRST_UNITS[63:32]);
        host_push_tx(SRST_UNITS[31:0]);
        host_push_tx(32'hFFFF_FFFF);
      end
      begin
        // Measure SWIM Sync Frame LOW width (expected ~64 * 25 = 1600 core clocks = 32 us)
        @(negedge swim);
        while (swim === 1'b0) begin
          @(posedge clk);
          sync_clks = sync_clks + 1;
        end

        // Decode 5 host SWIM bits (falling edge -> measure LOW duration vs 5.5 units)
        for (b = 0; b < 5; b = b + 1) begin
          @(negedge swim);
          low_clks = 0;
          while (swim === 1'b0) begin
            @(posedge clk);
            low_clks = low_clks + 1;
          end
          rx_cmd_bits[4 - b] = (low_clks < (5 * T_UNIT)) ? 1'b1 : 1'b0;
        end

        // Wait remainder of bit 4 HIGH (1 unit), then STM8 target drives ACK=1 (1u LOW + 10u HIGH)!
        repeat (T_UNIT) @(posedge clk);
        target_drive_low = 1'b1;
        repeat (T_UNIT) @(posedge clk);
        target_drive_low = 1'b0;
        repeat (55 * T_UNIT) @(posedge clk);
      end
    join
    repeat (60) @(posedge clk);

    host_pop_rx_tagged(st_word, is_st);
    check(sync_clks >= 1550 && sync_clks <= 1650,
          $sformatf("SWIM Sync Frame LOW = %0d clocks (~32 us = 128 SWIM clks @ 4 MHz)", sync_clks));
    check(rx_cmd_bits == 5'b0_000_0,
          $sformatf("SWIM Host SRST bits = %b (start=0, cmd=000, par=0)", rx_cmd_bits));
    check(is_st && st_word[31:24] == 8'h10 && swim === 1'b1,
          $sformatf("SWIM Layer-1 status = 0x%02X, bus released HIGH", st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_swim");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_swim (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #10000000;
    $display("REGRESS FAIL: tb_swim (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
