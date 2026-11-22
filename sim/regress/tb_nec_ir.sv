// ============================================================================
// File: sim/regress/tb_nec_ir.sv
// Description: Full-core regression bench for NEC Infrared Remote Control
//              Transceiver (Pulse-Distance TX + Hardware-Deserialized RX) —
//              Post-Freeze Wave 2A Protocol (#24):
//              - Step 1 (TX): Sends NEC frame 0xBA45_FF00 (Addr=0x00, Cmd=0x45)
//                as 4 auto-chained 32-subslot words, decodes leader (16T mark,
//                8T space), all 32 pulse-distance bits (1T+1T vs 1T+3T), and
//                1T stop burst strictly from uio_out[0] with 0 timing errors!
//              - Step 2 (RX): Drives active-low VS1838B-style NEC waveform for
//                0x6E91_D52A (Addr=0x2A, Cmd=0x91) onto uio_in[1] -> verifies
//                SBB-01 hardware-deserializes exact 0x6E91_D52A + status 0x10!
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_nec_ir;
  localparam int T = 16; // Base 562.5 us unit scaled to 16 clocks (1.5T = 24 clks)

  reg clk = 1'b0;
  always #10 clk = ~clk;

  reg rst_n = 1'b0;
  reg [7:0] ui_in = 8'h00;
  wire [7:0] uo_out;
  reg  ir_rx_pin = 1'b1; // Active-low VS1838B IR demodulator idle HIGH
  wire [7:0] uio_in = {6'b111111, ir_rx_pin, 1'b0};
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

  // Pack 32-bit LSB-first NEC frame into 128 sub-slots (4x32-bit LSB-first words):
  // 16T mark + 8T space + 32 bits (0 -> 10, 1 -> 1000) + 1T stop + 7T idle 0
  task automatic encode_nec_words(input logic [31:0] frame, output logic [31:0] w0, output logic [31:0] w1,
                                  output logic [31:0] w2, output logic [31:0] w3);
    logic [127:0] slots;
    int p, b;
    begin
      slots = 128'h0;
      p = 0;
      for (b = 0; b < 16; b = b + 1) begin slots[p] = 1'b1; p = p + 1; end // 16T mark
      for (b = 0; b < 8;  b = b + 1) begin slots[p] = 1'b0; p = p + 1; end // 8T space
      for (b = 0; b < 32; b = b + 1) begin
        slots[p] = 1'b1; p = p + 1; // 1T mark
        if (frame[b]) begin
          slots[p] = 1'b0; slots[p+1] = 1'b0; slots[p+2] = 1'b0; p = p + 3; // 3T space
        end else begin
          slots[p] = 1'b0; p = p + 1; // 1T space
        end
      end
      slots[p] = 1'b1; // 1T trailing stop mark
      w0 = slots[31:0];
      w1 = slots[63:32];
      w2 = slots[95:64];
      w3 = slots[127:96];
    end
  endtask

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

  task automatic drive_nec_rx_active_low(input logic [31:0] frame);
    int b;
    begin
      ir_rx_pin = 1'b1; repeat (4 * T) @(posedge clk);
      ir_rx_pin = 1'b0; repeat (16 * T) @(posedge clk); // 9 ms leader mark
      ir_rx_pin = 1'b1; repeat (8 * T)  @(posedge clk); // 4.5 ms leader space
      for (b = 0; b < 32; b = b + 1) begin
        ir_rx_pin = 1'b0; repeat (T) @(posedge clk);
        ir_rx_pin = 1'b1; repeat (frame[b] ? 3 * T : T) @(posedge clk);
      end
      ir_rx_pin = 1'b0; repeat (T) @(posedge clk); // 1T trailing stop mark
      ir_rx_pin = 1'b1; repeat (4 * T) @(posedge clk);
    end
  endtask

  int i, m_clks, s_clks, ldr_m, ldr_s, stop_m, tx_errs, bit_idx;
  logic [31:0] tx_frame, w0, w1, w2, w3, dec_tx, rx_frame, rx_got, st_word;
  logic is_st;

  initial begin
    $display("==================================================================");
    $display("  tb_nec_ir: NEC IR Pulse-Distance TX & RX Transceiver Bench");
    $display("==================================================================");

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'h0;
    $readmemh("../compiler/proto-asm/examples/nec_ir.hex", sram);

    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (10) @(posedge clk);

    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(T));          // 1T = 8 clks
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'(T + T / 2));  // 1.5T = 12 clks (RX sample point)
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    host_write_csr(CSR_CORE_CTRL, 8'h01);
    repeat (40) @(posedge clk);
    check(uio_oe[0] === 1'b1 && uio_out[0] === 1'b0, "Idle IR emitter held push-pull LOW");

    // Step 1: TX NEC frame Addr=0x00, ~Addr=0xFF, Cmd=0x45, ~Cmd=0xBA -> 32'hBA45_FF00
    tx_frame = 32'hBA45_FF00;
    encode_nec_words(tx_frame, w0, w1, w2, w3);
    dec_tx  = 32'h0;
    tx_errs = 0;

    fork
      begin
        host_push_tx(w0);
        host_push_tx(w1);
        host_push_tx(w2);
        host_push_tx(w3);
      end
      begin
        // Capture leader mark + leader space
        while (!(uio_oe[0] && uio_out[0])) @(posedge clk);
        ldr_m = 0; while (uio_oe[0] && uio_out[0]) begin ldr_m = ldr_m + 1; @(posedge clk); end
        ldr_s = 0; while (!(uio_oe[0] && uio_out[0])) begin ldr_s = ldr_s + 1; @(posedge clk); end

        // Capture 32 pulse-distance bits (1T mark + 1T or 3T space)
        for (bit_idx = 0; bit_idx < 32; bit_idx = bit_idx + 1) begin
          m_clks = 0; while (uio_oe[0] && uio_out[0]) begin m_clks = m_clks + 1; @(posedge clk); end
          s_clks = 0; while (!(uio_oe[0] && uio_out[0])) begin s_clks = s_clks + 1; @(posedge clk); end
          if (m_clks != T) tx_errs = tx_errs + 1;
          if (s_clks == T)         dec_tx[bit_idx] = 1'b0;
          else if (s_clks == 3*T)  dec_tx[bit_idx] = 1'b1;
          else                     tx_errs = tx_errs + 1;
        end
        // Trailing 1T stop burst
        stop_m = 0; while (uio_oe[0] && uio_out[0]) begin stop_m = stop_m + 1; @(posedge clk); end
      end
    join
    // Allow trailing 7 idle sub-slots (7*T clks) + status push to finish
    repeat (10 * T) @(posedge clk);
    host_pop_rx_tagged(st_word, is_st);

    check(ldr_m == 16 * T && ldr_s == 8 * T && stop_m == T,
          $sformatf("NEC TX leader (%0dT mark / %0dT space) and stop (%0dT) exact", ldr_m/T, ldr_s/T, stop_m/T));
    check(tx_errs == 0 && dec_tx == tx_frame && is_st && st_word[31:24] == 8'h11,
          $sformatf("NEC TX decoded 32-bit frame = 0x%08X (expected 0x%08X, errs=%0d, st=0x%02X)",
                    dec_tx, tx_frame, tx_errs, st_word[31:24]));

    // Step 2: RX active-low NEC frame Addr=0x2A, ~Addr=0xD5, Cmd=0x91, ~Cmd=0x6E -> 32'h6E91_D52A
    rx_frame = 32'h6E91_D52A;
    drive_nec_rx_active_low(rx_frame);
    repeat (40) @(posedge clk);

    host_pop_rx_tagged(rx_got, is_st);
    check(!is_st && rx_got == rx_frame,
          $sformatf("NEC RX hardware-deserialized 32-bit frame = 0x%08X (expected 0x%08X)", rx_got, rx_frame));
    host_pop_rx_tagged(st_word, is_st);
    check(is_st && st_word[31:24] == 8'h10,
          $sformatf("NEC RX Layer-1 status = 0x%02X (expected 0x10)", st_word[31:24]));

    if (errors == 0) begin
      $display("REGRESS PASS: tb_nec_ir");
      $finish(0);
    end else begin
      $display("REGRESS FAIL: tb_nec_ir (%0d errors)", errors);
      $finish(1);
    end
  end

  initial begin
    #4000000;
    $display("REGRESS FAIL: tb_nec_ir (timeout)");
    $finish(1);
  end
endmodule
`default_nettype wire
