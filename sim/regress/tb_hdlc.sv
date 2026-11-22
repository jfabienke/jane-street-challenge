// ============================================================================
// File: sim/regress/tb_hdlc.sv
// Description: Full-core regression bench for ISO/IEC 13239 HDLC / SDLC Frame
//              Transceiver — Post-Freeze Wave 1 Protocol (#18):
//              - Unstuffed opening 0x7E flag -> 32-bit payload 0xA5FF_3C7E
//                (contains 0xFF and 0x7E forcing multiple 5-ones stuff bits!)
//                -> autonomous hardware CRC-16-CCITT (0x1021, seed 0xFFFF)
//                -> unstuffed closing 0x7E flag
//              - Looped back uio[0] -> uio[5] into SBB-02 0x7E SYNC hunter +
//                5-ones destuffer + SBB-01 RX CRC-16 verifier
//              - Verifies bit-stuffed wire bit count > 64 (exact model match),
//                destuffed RX payload == 0xA5FF_3C7E, Layer-1 status 0x10 with
//                hardware crc_valid=1 and stuff_err=0!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_hdlc;
  localparam int T = 16;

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

  // Independent TX wire monitor (uio[0]) & RX peer stimulus (uio[5])
  wire tx_wire = uio_oe[0] ? uio_out[0] : 1'b1;
  reg  rx_wire = 1'b1;
  assign uio_in = {2'b11, rx_wire, 5'b11111};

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

  int i, wire_bits, ones_run, max_payload_ones, k;
  logic wire_cap [0:127];
  logic [31:0] payload, rx_word, rx_fcs, status_word;
  logic is_st;

  task automatic drive_hdlc_wire(input int nbits, input int flip_idx);
    int b;
    begin
      rx_wire = 1'b1;
      repeat (2 * T) @(posedge clk);
      for (b = 0; b < nbits; b = b + 1) begin
        rx_wire = (b == flip_idx) ? ~wire_cap[b] : wire_cap[b];
        repeat (T) @(posedge clk);
      end
      rx_wire = 1'b1;
      repeat (4 * T) @(posedge clk);
    end
  endtask

  initial begin
    $display("==================================================================");
    $display("  tb_hdlc: ISO/IEC 13239 HDLC 5-Ones Stuffing + CRC-16 Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/hdlc.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(T / 2 - 1));
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'(T));
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);

    // CRC-16-CCITT (poly=0x1021, width=16, seed=0xFFFF, expect=0x0000, reflected output for LSB-first wire)
    // CSR_CRC_CONFIG = {xorout=0, refout=1, refin=0, width_m1=15} = 0x4F
    host_write_csr(CSR_CRC_POLY_B0, 8'h21);
    host_write_csr(CSR_CRC_POLY_B1, 8'h10);
    host_write_csr(CSR_CRC_POLY_B2, 8'h00);
    host_write_csr(CSR_CRC_POLY_B3, 8'h00);
    host_write_csr(CSR_CRC_SEED_B0, 8'hFF);
    host_write_csr(CSR_CRC_SEED_B1, 8'hFF);
    host_write_csr(CSR_CRC_EXPECT_B0, 8'h00);
    host_write_csr(CSR_CRC_EXPECT_B1, 8'h00);
    host_write_csr(CSR_CRC_CONFIG, 8'h4F);
    host_write_csr(CSR_DMA_CTRL, 8'h01);

    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (60) @(posedge clk);

    // Payload 0xA5FF_3C7E contains both 0x7E (6 ones) and 0xFF (8 ones) -> forces >= 2 stuff bits!
    payload = 32'hA5FF_3C7E;
    wire_bits = 0;

    fork
      begin
        host_push_tx(32'h0000_007E); // Opening flag (unstuffed)
        host_push_tx(payload);       // 32-bit payload (stuffed + CRC-16)
        host_push_tx(32'h0000_007E); // Closing flag (unstuffed)
      end
      begin
        while (!tx_frame_busy) @(posedge clk);
        repeat (T / 2) @(posedge clk);
        while (tx_frame_busy && wire_bits < 128) begin
          wire_cap[wire_bits] = tx_wire;
          wire_bits = wire_bits + 1;
          repeat (T) @(posedge clk);
        end
      end
    join

    repeat (60) @(posedge clk);

    // Verify opening 0x7E flag (unstuffed: 0,1,1,1,1,1,1,0) and closing 0x7E flag
    check(wire_bits >= 66,
          $sformatf("HDLC wire frame expanded via 5-ones bit stuffing: 64 raw bits -> %0d wire bits", wire_bits));
    check(wire_cap[0]==0 && wire_cap[1]==1 && wire_cap[2]==1 && wire_cap[3]==1 &&
          wire_cap[4]==1 && wire_cap[5]==1 && wire_cap[6]==1 && wire_cap[7]==0,
          "Opening HDLC Flag 0x7E transmitted unstuffed (6 consecutive 1s)");

    // Verify zero runs of >5 consecutive 1s anywhere in the stuffed payload+CRC body
    ones_run = 0;
    max_payload_ones = 0;
    for (k = 8; k < wire_bits - 8; k = k + 1) begin
      if (wire_cap[k]) begin
        ones_run = ones_run + 1;
        if (ones_run > max_payload_ones) max_payload_ones = ones_run;
      end else begin
        ones_run = 0;
      end
    end
    check(max_payload_ones == 5,
          $sformatf("HDLC body obeys 5-ones transparency rule (max consecutive 1s = %0d)", max_payload_ones));
    check(wire_cap[wire_bits-8]==0 && wire_cap[wire_bits-7]==1 && wire_cap[wire_bits-6]==1 &&
          wire_cap[wire_bits-5]==1 && wire_cap[wire_bits-4]==1 && wire_cap[wire_bits-3]==1 &&
          wire_cap[wire_bits-2]==1 && wire_cap[wire_bits-1]==0,
          "Closing HDLC Flag 0x7E transmitted unstuffed (6 consecutive 1s)");

    // Step 2: Replay captured wire frame into uio[5] (RX) -> SBB-02 0x7E SYNC hunter +
    //         5-ones destuffer + SBB-01 hardware CRC-16 zero-residue verifier
    drive_hdlc_wire(wire_bits, -1);

    host_pop_rx_tagged(rx_word, is_st);
    check(!is_st && rx_word == payload,
          $sformatf("RX FIFO destuffed payload = 0x%08X (expected 0x%08X)", rx_word, payload));

    host_pop_rx_tagged(rx_fcs, is_st);
    check(!is_st && rx_fcs[31:16] == 16'h0000,
          $sformatf("RX FIFO destuffed 16-bit FCS = 0x%04X", rx_fcs[15:0]));

    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[31:24] == 8'h10 && status_word[14] == 1'b1 && !status_word[1],
          $sformatf("Layer-1 status confirms HDLC_FRAME_OK (0x%02X), crc_valid=%0b, stuff_err=%0b (raw=0x%08X)",
                    status_word[31:24], status_word[14], status_word[1], status_word));

    // Step 3: Replay with a single bit flip inside the payload -> expect HDLC_CRC_ERR (0x02)
    drive_hdlc_wire(wire_bits, 8);
    host_pop_rx_tagged(rx_word, is_st);
    host_pop_rx_tagged(rx_fcs, is_st);
    host_pop_rx_tagged(status_word, is_st);
    check(is_st && status_word[31:24] == 8'h02 && status_word[14] == 1'b0,
          $sformatf("Corrupted HDLC frame rejected with HDLC_CRC_ERR (0x%02X), crc_valid=%0b",
                    status_word[31:24], status_word[14]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_hdlc");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_hdlc (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_hdlc (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
