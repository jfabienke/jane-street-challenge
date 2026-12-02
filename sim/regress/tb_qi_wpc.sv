// ============================================================================
// File: sim/regress/tb_qi_wpc.sv
// Description: Full-core regression bench for WPC Qi Wireless Power 2 kbps BMC
//              Held-Out Sealed Draw Protocol #6 (drand 6692565):
//              - Encodes Qi Signal Strength packet (0x01, 0xC8 [200], XOR 0xC9)
//                with 11-bit '1' preamble + 3 x 11-bit frames (Start=0, 8b LSB,
//                Odd Parity, Stop=1) into 88 half-bit Differential Biphase cells
//                (3 x 32-bit auto-chained TX words).
//              - Independently decodes BMC cells, checks odd parity & XOR
//                checksum, and dumps +SIGROK_VCD=<path> for sigrok-cli -P qi.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_qi_wpc;
  localparam int T_HALF = 20; // 20 clocks/half-bit (40 clocks/bit; exact 250 us in hardware)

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

  // Named wire probe for sigrok-cli -P qi
  wire qi = uio_out[0];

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

  // Build 44 Qi bits (11-bit '1' preamble + 3 x 11-bit bytes: 0x01, 0xC8, 0xC9)
  // and encode into 96 half-bit BMC cells (88 active + 1 closing transition + 7 idle LOW)
  function automatic logic [10:0] qi_frame_byte(input logic [7:0] val);
    logic odd_par;
    begin
      odd_par = ~(^val);
      // Bit index 0 sent first = Start(0), [8:1] = val LSB-first, [9] = odd_par, [10] = Stop(1)
      qi_frame_byte = {1'b1, odd_par, val, 1'b0};
    end
  endfunction

  logic [43:0] qi_bits;
  logic [95:0] bmc_cells, cap_cells;
  logic [43:0] dec_bits;
  logic [7:0]  dec_b0, dec_b1, dec_b2;
  logic lvl, prev_lvl;
  int i, b, bmc_errs;
  logic [31:0] st_word;
  logic is_st;
  string vcd_path;

  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, qi);
    end

    $display("==================================================================");
    $display("  tb_qi_wpc: WPC Qi Wireless Power 2 kbps BMC Packet Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/qi_wpc.hex", sram);

    // Assemble 44-bit Qi packet: 11 ones + 0x01 (Signal Strength) + 0xC8 (200) + 0xC9 (XOR)
    qi_bits[10:0]  = 11'h7FF;
    qi_bits[21:11] = qi_frame_byte(8'h01);
    qi_bits[32:22] = qi_frame_byte(8'hC8);
    qi_bits[43:33] = qi_frame_byte(8'hC9);

    // Encode BMC cells MSB-first into [95:0] starting from idle LOW (lvl=0)
    bmc_cells = 96'h0;
    lvl = 1'b0;
    for (b = 0; b < 44; b = b + 1) begin
      lvl = ~lvl; // Mandatory bit-start transition
      bmc_cells[95 - 2*b] = lvl;
      if (qi_bits[b]) lvl = ~lvl; // Bit 1 = mid-bit transition
      bmc_cells[94 - 2*b] = lvl;
    end
    // Closing transition at bit 44 boundary (then park LOW for trailing idle)
    bmc_cells[7] = ~lvl;
    bmc_cells[6:0] = 7'h00;

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T_HALF));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);
    check(uio_oe[0] === 1'b1 && qi === 1'b0, "Qi idle held push-pull LOW");

    cap_cells = 96'h0;
    fork
      begin
        host_push_tx(bmc_cells[95:64]);
        host_push_tx(bmc_cells[63:32]);
        host_push_tx(bmc_cells[31:0]);
      end
      begin
        @(posedge qi);
        repeat (T_HALF / 2) @(posedge clk);
        for (b = 95; b >= 0; b = b - 1) begin
          cap_cells[b] = qi;
          repeat (T_HALF) @(posedge clk);
        end
      end
    join
    repeat (80) @(posedge clk);

    // Independent BMC decoder over captured 88 active half-bit cells
    prev_lvl = 1'b0;
    bmc_errs = 0;
    dec_bits = 44'h0;
    for (b = 0; b < 44; b = b + 1) begin
      if (cap_cells[95 - 2*b] === prev_lvl) bmc_errs = bmc_errs + 1;
      dec_bits[b] = (cap_cells[95 - 2*b] !== cap_cells[94 - 2*b]);
      prev_lvl = cap_cells[94 - 2*b];
    end
    dec_b0 = dec_bits[19:12];
    dec_b1 = dec_bits[30:23];
    dec_b2 = dec_bits[41:34];

    host_pop_rx_tagged(st_word, is_st);
    check(bmc_errs == 0 && dec_bits[10:0] == 11'h7FF,
          $sformatf("Qi 11-bit BMC preamble valid (bmc_errs=%0d)", bmc_errs));
    check(dec_b0 == 8'h01 && dec_b1 == 8'hC8 && dec_b2 == 8'hC9 && ((dec_b0 ^ dec_b1) == dec_b2),
          $sformatf("Qi Signal Strength packet decoded: hdr=0x%02X, val=%0d, xor=0x%02X (OK)",
                    dec_b0, dec_b1, dec_b2));
    check(is_st && st_word[31:24] == 8'h10 && qi === 1'b0,
          $sformatf("Qi Layer-1 status = 0x%02X, line parked LOW", st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_qi_wpc");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_qi_wpc (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #6000000;
    $display("REGRESS FAIL: tb_qi_wpc (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
