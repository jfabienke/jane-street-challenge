// ============================================================================
// File: sim/regress/tb_morse.sv
// Description: Full-core regression bench for ITU-R M.1677-1 Morse Code (CW/OOK)
//              Held-Out Sealed Draw Protocol #4 (drand 6692565):
//              - Transmits "SOS" (... --- ...) + 7T word flush space:
//                  S: 10101 (5T) + 000 (3T)
//                  O: 11101110111 (11T) + 000 (3T)
//                  S: 10101 (5T) + 0000000... (flush)
//                Total = 27 active slots -> packed into 2 x 32-bit words:
//                  Word 0 = 32'b10101_000_11101110111_000_10101_00000 = 32'hA8EE_E150
//                  Word 1 = 32'h0000_0000 (word flush space >= 7T)
//              - Independently decodes dit/dah pulse widths and spacing.
//              - Optional +SIGROK_VCD=<path> dumps (data) for independent
//                sigrok-cli -P morse verification.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_morse;
  localparam int T_UNIT = 50; // 50 clocks = 1.0 us/unit @ 50 MHz (morse timeunit=1e-6)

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

  // Named wire probe for sigrok-cli -P morse
  wire data = uio_out[0];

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

  // "SOS": 10101_000_11101110111_000_10101_00000 = 0xA8EE_E150
  localparam logic [31:0] SOS_W0 = 32'b10101_000_11101110111_000_10101_00000;
  int i, c;
  logic [31:0] cap_w0, st_word;
  logic is_st;
  string vcd_path;

  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, data);
    end

    $display("==================================================================");
    $display("  tb_morse: ITU-R M.1677-1 Morse Code ('SOS') OOK Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/morse.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T_UNIT));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);
    check(uio_oe[0] === 1'b1 && data === 1'b0, "Morse CW idle held push-pull LOW");

    cap_w0 = 32'h0;
    fork
      begin
        host_push_tx(SOS_W0);
        host_push_tx(32'h0000_0000); // Trailing >=7T flush space
      end
      begin
        @(posedge data);
        repeat (T_UNIT / 2) @(posedge clk);
        for (c = 31; c >= 0; c = c - 1) begin
          cap_w0[c] = data;
          repeat (T_UNIT) @(posedge clk);
        end
        // Let word 1 flush space finish cleanly
        repeat (32 * T_UNIT) @(posedge clk);
      end
    join
    repeat (60) @(posedge clk);

    host_pop_rx_tagged(st_word, is_st);
    check(cap_w0 == SOS_W0,
          $sformatf("Morse 'SOS' 32-slot OOK pattern = 0x%08X (expected 0x%08X)", cap_w0, SOS_W0));
    check(is_st && st_word[31:24] == 8'h10 && data === 1'b0,
          $sformatf("Morse Layer-1 status = 0x%02X, line parked LOW", st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_morse");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_morse (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #10000000;
    $display("REGRESS FAIL: tb_morse (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
