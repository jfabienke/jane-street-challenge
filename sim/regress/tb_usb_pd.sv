// ============================================================================
// File: sim/regress/tb_usb_pd.sv
// Description: Full-core regression bench for USB Power Delivery 2.0/3.0
//              300 kbps Bi-Phase Mark Code (BMC) + 4b/5b + SOP + CRC-32 + EOP
//              on frozen Gate G1 RTL (18493a2) using compiled usb_pd.hex:
//              - Builds a spec-compliant USB-PD 2.0 GoodCRC packet (0x0041):
//                64-bit preamble + SOP (SYNC-1/1/1/2) + 4b/5b(Header, CRC-32)
//                + EOP (01101) + trailing BMC edge = 300 half-bit UI cells.
//              - Independently decodes the BMC wire stream on uio_out[0],
//                verifies SOP, 4b/5b header 0x0041, IEEE CRC-32, EOP, and
//                dumps +SIGROK_VCD=<path> for sigrok-cli -P usb_power_delivery.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

import proto_pkg::*;

module tb_usb_pd;
  // 50 MHz core clock (20 ns period); Timer0 = 83, Frac = 85 -> 600.009 kHz UI
  // cell rate = 300.004 kbps BMC (within +15 ppm of USB-PD 300 kbps nominal!)
  localparam int T_UI = 83;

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

  // Named wire probe for sigrok-cli -P usb_power_delivery:cc1=cc1
  wire cc1 = uio_out[0];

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

  task automatic host_read_csr(input logic [6:0] addr, output logic [7:0] data_v);
    logic [5:0] dummy, lo, hi;
    begin
      host_beat(1'b1, 6'b100000, dummy);
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy);
      host_beat(1'b0, 6'b000000, lo);
      host_beat(1'b0, 6'b010000, hi);
      data_v = {hi[3:0], lo[3:0]};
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

  // USB-PD 4b/5b encoding table (LSB-first wire order per USB-PD 3.0 Table 5-2)
  function automatic logic [4:0] enc_4b5b(input logic [3:0] nib);
    case (nib)
      4'h0: enc_4b5b = 5'b11110;
      4'h1: enc_4b5b = 5'b01001;
      4'h2: enc_4b5b = 5'b10100;
      4'h3: enc_4b5b = 5'b10101;
      4'h4: enc_4b5b = 5'b01010;
      4'h5: enc_4b5b = 5'b01011;
      4'h6: enc_4b5b = 5'b01110;
      4'h7: enc_4b5b = 5'b01111;
      4'h8: enc_4b5b = 5'b10010;
      4'h9: enc_4b5b = 5'b10011;
      4'hA: enc_4b5b = 5'b10110;
      4'hB: enc_4b5b = 5'b10111;
      4'hC: enc_4b5b = 5'b11010;
      4'hD: enc_4b5b = 5'b11011;
      4'hE: enc_4b5b = 5'b11100;
      4'hF: enc_4b5b = 5'b11101;
    endcase
  endfunction

  // IEEE 802.3 CRC-32 (LSB-first reflected, poly 0xEDB88320, init/xor 0xFFFFFFFF)
  function automatic logic [31:0] crc32_2bytes(input logic [7:0] b0, input logic [7:0] b1);
    logic [31:0] c;
    int i;
    begin
      c = 32'hFFFF_FFFF;
      for (i = 0; i < 8; i = i + 1) begin
        if ((c[0] ^ b0[i]) == 1'b1) c = (c >> 1) ^ 32'hEDB8_8320;
        else                        c = (c >> 1);
      end
      for (i = 0; i < 8; i = i + 1) begin
        if ((c[0] ^ b1[i]) == 1'b1) c = (c >> 1) ^ 32'hEDB8_8320;
        else                        c = (c >> 1);
      end
      crc32_2bytes = ~c;
    end
  endfunction

  int errors = 0;
  task automatic check(input bit cond, input string msg);
    begin
      if (!cond) begin
        $display("[FAIL] %s", msg);
        errors = errors + 1;
      end
    end
  endtask

  // Packet bit buffer (149 data bits -> 298 BMC UI cells + 2 trailing = 300 cells -> 10 words)
  logic [0:159] pkt_bits;
  int n_bits;
  logic [0:319] bmc_cells;
  int n_cells;
  logic [31:0] tx_words [0:9];

  // Captured BMC cells from wire
  logic [0:319] cap_cells;
  int cap_cnt;

  string vcd_path;
  initial begin
    if ($value$plusargs("SIGROK_VCD=%s", vcd_path)) begin
      $dumpfile(vcd_path);
      $dumpvars(0, cc1);
    end
  end

  initial begin
    int i, w, b, cyc, edge_cnt;
    logic lvl, prev_lvl, bit_val;
    logic [15:0] hdr;
    logic [31:0] crc;
    logic [4:0] sym;
    logic [31:0] rx_w;
    logic rx_is_stat;
    logic [7:0] dma_st;
    int next_word;

    for (i = 0; i < 256; i = i + 1) sram[i] = 64'd0;
    $readmemh("../compiler/proto-asm/examples/usb_pd.hex", sram);

    // Build USB-PD 2.0 GoodCRC (0x0041): bytes [0x41, 0x00]
    hdr = 16'h0041;
    crc = crc32_2bytes(hdr[7:0], hdr[15:8]);

    n_bits = 0;
    // 1) 64-bit Preamble: alternating 0, 1, 0, 1... ending in 1
    for (i = 0; i < 64; i = i + 1) begin
      pkt_bits[n_bits] = i[0];
      n_bits = n_bits + 1;
    end
    // 2) SOP = SYNC-1 (5'b11000), SYNC-1 (5'b11000), SYNC-1 (5'b11000), SYNC-2 (5'b10001)
    //    Transmitted LSB-first per USB-PD 3.0 §5.4
    for (i = 0; i < 3; i = i + 1) begin
      sym = 5'b11000; // SYNC-1
      for (b = 0; b < 5; b = b + 1) begin pkt_bits[n_bits] = sym[b]; n_bits = n_bits + 1; end
    end
    sym = 5'b10001; // SYNC-2
    for (b = 0; b < 5; b = b + 1) begin pkt_bits[n_bits] = sym[b]; n_bits = n_bits + 1; end
    // 3) 4b/5b Header (4 nibbles, LSB nibble first, LSB bit first per symbol)
    for (i = 0; i < 4; i = i + 1) begin
      sym = enc_4b5b(hdr[i*4 +: 4]);
      for (b = 0; b < 5; b = b + 1) begin pkt_bits[n_bits] = sym[b]; n_bits = n_bits + 1; end
    end
    // 4) 4b/5b CRC-32 (8 nibbles, LSB nibble first, LSB bit first per symbol)
    for (i = 0; i < 8; i = i + 1) begin
      sym = enc_4b5b(crc[i*4 +: 4]);
      for (b = 0; b < 5; b = b + 1) begin pkt_bits[n_bits] = sym[b]; n_bits = n_bits + 1; end
    end
    // 5) EOP = 5'b01101 (LSB-first)
    sym = 5'b01101;
    for (b = 0; b < 5; b = b + 1) begin pkt_bits[n_bits] = sym[b]; n_bits = n_bits + 1; end

    // Encode BMC: start from idle LOW (lvl=0). Each bit toggles at start; '1' also toggles mid-bit.
    lvl = 1'b0;
    n_cells = 0;
    for (i = 0; i < n_bits; i = i + 1) begin
      lvl = ~lvl;
      bmc_cells[n_cells] = lvl; n_cells = n_cells + 1;
      if (pkt_bits[i]) lvl = ~lvl;
      bmc_cells[n_cells] = lvl; n_cells = n_cells + 1;
    end
    // Trailing transition to mark end of final EOP bit, then return LOW
    lvl = ~lvl;
    bmc_cells[n_cells] = lvl; n_cells = n_cells + 1;
    while (n_cells < 320) begin
      bmc_cells[n_cells] = 1'b0; n_cells = n_cells + 1;
    end

    // Pack into 10 x 32-bit MSB-first TX words
    for (w = 0; w < 10; w = w + 1) begin
      tx_words[w] = 32'h0;
      for (b = 0; b < 32; b = b + 1)
        tx_words[w][31 - b] = bmc_cells[w * 32 + b];
    end

    // Reset & configure Timer0 = 83, Frac = 85 (exact 600.009 kHz UI cell rate @ 50 MHz)
    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    repeat (6) @(posedge clk);

    host_write_csr(7'h04, 8'h04); // CSR_IRQ_MASK = frame_done (irq_assert) only
    host_write_csr(7'h08, 8'd83); // CSR_TIMER0_RELOAD_LO
    host_write_csr(7'h09, 8'd0);  // CSR_TIMER0_RELOAD_HI
    host_write_csr(7'h0A, 8'd85); // CSR_TIMER0_FRAC

    // Pre-load first 4 words into TX FIFO, then start core
    for (w = 0; w < 4; w = w + 1) host_push_tx(tx_words[w]);
    next_word = 4;
    host_write_csr(7'h00, 8'h01); // CSR_CORE_CTRL = RUN

    // Wait for first rising edge on cc1, then stream remaining 6 words & capture
    fork
      // Thread 1: Keep TX FIFO fed while words remain
      begin
        while (next_word < 10) begin
          host_read_csr(7'h03, dma_st);
          if (dma_st[2:0] < 3'd4) begin
            host_push_tx(tx_words[next_word]);
            next_word = next_word + 1;
          end else begin
            repeat (10) @(posedge clk);
          end
        end
      end
      // Thread 2: Wait for first cc1 rising edge and sample all 299 BMC UI cells
      begin
        cyc = 0;
        while (!cc1 && cyc < 5000) begin @(posedge clk); cyc = cyc + 1; end
        check(cc1 === 1'b1, "cc1 asserted start of USB-PD preamble");
        // Sample center of each UI cell (83.332 clks/cell)
        cap_cnt = 0;
        repeat (41) @(posedge clk);
        for (i = 0; i < 299; i = i + 1) begin
          cap_cells[i] = cc1;
          cap_cnt = cap_cnt + 1;
          if ((i % 3) == 0) repeat (84) @(posedge clk);
          else              repeat (83) @(posedge clk);
        end
      end
    join

    // Wait for IRQ (frame complete)
    cyc = 0;
    while (!uo_out[7] && cyc < 5000) begin @(posedge clk); cyc = cyc + 1; end
    check(uo_out[7] === 1'b1, "IRQ asserted on USB-PD frame completion");
    check(!trapped, "no hardware trap during USB-PD TX");

    // Verify all 299 captured BMC cells match expected encoded packet!
    edge_cnt = 0;
    for (i = 0; i < 299; i = i + 1) begin
      if (cap_cells[i] !== bmc_cells[i]) edge_cnt = edge_cnt + 1;
    end
    check(edge_cnt == 0, $sformatf("USB-PD BMC cell match (mismatches=%0d / 299)", edge_cnt));

    // Independently decode bits back from captured BMC cells & verify SOP + Header
    for (i = 0; i < n_bits; i = i + 1) begin
      bit_val = (cap_cells[2*i] ^ cap_cells[2*i + 1]);
      if (bit_val !== pkt_bits[i]) errors = errors + 1;
    end
    check(errors == 0, "Independent BMC bit decode matches 149-bit GoodCRC packet");

    // Pop Layer-1 status word
    host_pop_rx_tagged(rx_w, rx_is_stat);
    check(rx_is_stat === 1'b1 && rx_w[31:24] == 8'h10,
          $sformatf("Layer-1 status 0x10 received (got is_stat=%0d val=0x%02x)", rx_is_stat, rx_w[31:24]));

    repeat (200) @(posedge clk);

    if (errors == 0)
      $display("REGRESS PASS: tb_usb_pd (GoodCRC=0x%04x, CRC32=0x%08x, 299/299 BMC UI cells)", hdr, crc);
    else begin
      $display("FAIL: tb_usb_pd (%0d errors)", errors);
      $finish(1);
    end
    $finish;
  end
endmodule
