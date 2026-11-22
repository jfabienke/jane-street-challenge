// ============================================================================
// File: sim/regress/tb_spdif_bmc.sv
// Description: Full-core regression bench for IEC 60958 / S/PDIF Bi-Phase Mark
//              Code (BMC) Digital Audio Subframe TX — Wave 3B Protocol (#36):
//              - Encodes Stereo S/PDIF Frame:
//                  * Subframe B (Left+Block): Preamble B (11101000) + 28b BMC
//                    (audio=20'h5A3C1, V=0, U=0, C=1, EvenParity)
//                  * Subframe W (Right):      Preamble W (11100100) + 28b BMC
//                    (audio=20'hC3A52, V=0, U=0, C=0, EvenParity)
//              - Streams 128 UI cells (4x32b auto-chained) at 6.25 MHz cell rate
//              - Independently decodes 3-cell invalid-BMC preambles B & W,
//                verifies mandatory bit-boundary transitions, decodes both
//                20-bit audio words + even parity, and checks status 0x10!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_spdif_bmc;
  localparam int T_CELL = 8; // 8 clocks/UI = 6.25 MHz BMC cell rate (~48.8 kHz stereo)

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

  // Encode 1 IEC 60958 subframe (8-cell preamble + 28 BMC bits -> 64 UI cells, MSB-first)
  // prev_lvl is the level before the subframe (0 -> preamble starts with 111...)
  function automatic logic [63:0] encode_spdif_subframe(
      input logic [7:0]  preamble_from0,
      input logic [27:0] payload28, // {P, C, U, V, Audio[19:0], Aux[3:0]} transmitted LSB-first!
      input logic        prev_lvl
  );
    logic [63:0] cells;
    logic lvl;
    int b;
    begin
      cells[63:56] = prev_lvl ? ~preamble_from0 : preamble_from0;
      lvl = cells[56];
      for (b = 0; b < 28; b = b + 1) begin
        lvl = ~lvl; // Mandatory transition at start of every bit cell
        cells[55 - 2*b] = lvl;
        if (payload28[b]) lvl = ~lvl; // Logic 1: mid-bit transition!
        cells[54 - 2*b] = lvl;
      end
      encode_spdif_subframe = cells;
    end
  endfunction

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

  // Independent IEC 60958 BMC Decoder over 64 captured UI cells
  task automatic decode_bmc_subframe(
      input  logic [63:0] cells,
      output logic [7:0]  pre_norm,
      output logic [27:0] pay28,
      output int          bmc_errs
  );
    logic prev;
    int b;
    begin
      pre_norm = cells[63] ? cells[63:56] : ~cells[63:56];
      prev = cells[56];
      bmc_errs = 0;
      pay28 = 28'h0;
      for (b = 0; b < 28; b = b + 1) begin
        if (cells[55 - 2*b] === prev) bmc_errs = bmc_errs + 1; // Missing bit-start edge!
        pay28[b] = (cells[55 - 2*b] !== cells[54 - 2*b]);
        prev = cells[54 - 2*b];
      end
    end
  endtask

  int i, c, bmc_err_l, bmc_err_r;
  logic [27:0] pay_l, pay_r, dec_l, dec_r;
  logic [63:0] sf_l, sf_r, cap_l, cap_r;
  logic [7:0]  pre_l, pre_r;
  logic [31:0] st_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_spdif_bmc: IEC 60958 / S/PDIF Bi-Phase Mark Audio TX Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/spdif_bmc.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T_CELL));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);
    check(uio_oe[0] === 1'b1 && uio_out[0] === 1'b0, "Idle S/PDIF OUT held push-pull LOW");

    // Build Left (B preamble) and Right (W preamble) subframes with exact IEC 60958 even parity
    pay_l[26:0] = {1'b1, 1'b0, 1'b0, 20'h5A3C1, 4'h0}; // C=1, U=0, V=0, Audio=0x5A3C1, Aux=0
    pay_l[27]   = ^pay_l[26:0];
    pay_r[26:0] = {1'b0, 1'b0, 1'b0, 20'hC3A52, 4'h0}; // C=0, U=0, V=0, Audio=0xC3A52, Aux=0
    pay_r[27]   = ^pay_r[26:0];

    sf_l = encode_spdif_subframe(8'b1110_1000, pay_l, 1'b0);       // Preamble B
    sf_r = encode_spdif_subframe(8'b1110_0100, pay_r, sf_l[0]);    // Preamble W (continuous polarity!)

    cap_l = 64'h0;
    cap_r = 64'h0;
    fork
      begin
        host_push_tx(sf_l[63:32]);
        host_push_tx(sf_l[31:0]);
        host_push_tx(sf_r[63:32]);
        host_push_tx(sf_r[31:0]);
      end
      begin
        // Wait for exact rising edge of UI cell 0 (Preamble B starts with 111...)
        while (!(uio_oe[0] && uio_out[0])) @(posedge clk);
        repeat (T_CELL / 2) @(posedge clk);
        for (c = 63; c >= 0; c = c - 1) begin
          cap_l[c] = uio_out[0];
          repeat (T_CELL) @(posedge clk);
        end
        for (c = 63; c >= 0; c = c - 1) begin
          cap_r[c] = uio_out[0];
          repeat (T_CELL) @(posedge clk);
        end
      end
    join
    repeat (40) @(posedge clk);

    decode_bmc_subframe(cap_l, pre_l, dec_l, bmc_err_l);
    decode_bmc_subframe(cap_r, pre_r, dec_r, bmc_err_r);
    host_pop_rx_tagged(st_word, is_st);

    check(pre_l == 8'b1110_1000 && bmc_err_l == 0 && dec_l == pay_l && (^dec_l == 1'b0),
          $sformatf("S/PDIF Left Subframe B: pre=%b, audio=0x%05X, even_par OK (errs=%0d)",
                    pre_l, dec_l[23:4], bmc_err_l));
    check(pre_r == 8'b1110_0100 && bmc_err_r == 0 && dec_r == pay_r && (^dec_r == 1'b0),
          $sformatf("S/PDIF Right Subframe W: pre=%b, audio=0x%05X, even_par OK (errs=%0d)",
                    pre_r, dec_r[23:4], bmc_err_r));
    check(is_st && st_word[31:24] == 8'h10 && uio_out[0] === 1'b0,
          $sformatf("S/PDIF Layer-1 status = 0x%02X, line returned cleanly to LOW", st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_spdif_bmc");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_spdif_bmc (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_spdif_bmc (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
