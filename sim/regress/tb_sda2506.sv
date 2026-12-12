// ============================================================================
// File: sim/regress/tb_sda2506.sv
// Description: Full-core regression bench for Siemens SDA 2506-5 Serial EEPROM
//              Held-Out Sealed Draw Protocol #2 (drand 6692565):
//              - Shifts 16-bit LSB-first Write command (Addr=0x2A, Data=0xA5,
//                CB=1 -> 0xAAA5) while CE#=1, then drives DATA=0 and pulses
//                CE# LOW->HIGH to commit the EEPROM write.
//              - Optional +SIGROK_VCD=<path> dumps (clk_s, data, ce) for
//                independent sigrok-cli -P sda2506 verification.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_sda2506;
  localparam int T = 16;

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

  // Named wire probes for sigrok-cli -P sda2506
  wire data  = uio_out[0];
  wire sclk  = uio_out[1];
  wire ce    = uio_out[2];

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

  int i, b;
  logic [15:0] cap_cmd;
  logic data_at_ce_fall;
  logic [31:0] st_word;
  logic is_st;
  string vcd_path;

  // Reject an extra command bit even when the first 16 data bits match.
  int command_edges = 0;
  bit count_command = 0;
  always @(posedge sclk) if (count_command && ce) command_edges++;

  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, sclk, data, ce);
    end

    $display("==================================================================");
    $display("  tb_sda2506: Siemens SDA 2506-5 Serial EEPROM Write Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/sda2506.hex", sram);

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
    check(ce === 1'b1 && data === 1'b0, "SDA2506 idle: CE#=1, DATA=0");

    // Write Data=0xA5 to Addr=0x2A (CB=1 -> {1'b1, 7'h2A, 8'hA5} = 16'hAAA5)
    cap_cmd = 16'h0;
    data_at_ce_fall = 1'b1;
    count_command = 1;
    fork
      host_push_tx(32'h0000_AAA5);
      begin
        for (b = 0; b < 16; b = b + 1) begin
          @(posedge sclk);
          if (ce !== 1'b1) errors = errors + 1;
          cap_cmd[b] = data; // LSB-first
        end
        @(negedge ce);
        count_command = 0;
        data_at_ce_fall = data;
        @(posedge ce);
      end
    join
    repeat (60) @(posedge clk);

    host_pop_rx_tagged(st_word, is_st);
    check(command_edges == 16,
          $sformatf("Expected 16 command clocks before CE# fell, observed %0d", command_edges));
    check(cap_cmd == 16'hAAA5 && cap_cmd[15] == 1'b1 &&
          cap_cmd[14:8] == 7'h2A && cap_cmd[7:0] == 8'hA5,
          $sformatf("SDA2506 16-bit LSB-first cmd = 0x%04X (CB=%0d, Addr=0x%02X, Data=0x%02X)",
                    cap_cmd, cap_cmd[15], cap_cmd[14:8], cap_cmd[7:0]));
    check(data_at_ce_fall === 1'b0 && ce === 1'b1,
          "SDA2506 CE# write strobe with DATA=0 committed and released HIGH");
    check(is_st && st_word[31:24] == 8'h10,
          $sformatf("SDA2506 Layer-1 status = 0x%02X (expected 0x10)", st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_sda2506");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_sda2506 (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_sda2506 (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
