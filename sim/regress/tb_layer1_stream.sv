// ============================================================================
// File: sim/regress/tb_layer1_stream.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: Layer 1 Frame-Stream Contract (Phase F4)
// Description: Comprehensive testbench for the Layer 1 frame-stream contract:
//   1. 33-bit RX FIFO storage (32 data bits + 1 is_status bit).
//   2. Tagged egress nibble protocol over uo_out[5:0]:
//      - Data words: tags 2'b00 (low nibble), 2'b01 (high nibble)
//      - Status words: tags 2'b10 (low nibble), 2'b11 (high nibble)
//      - Tag bit 5 directly indicates status word; tag bit 4 is nibble parity.
//   3. Status word packing format from CSR_PUSH_RX_STATUS (0x1F):
//      - [31:24]: User event code / microcode flags
//      - [23:16]: Free-running timestamp low byte
//      - [15:8]: Hardware status flags (rx_frame_done, crc_valid, errors)
//      - [7:0]: Last-word residual bit count (1..32)
//   4. Multi-frame queuing and separation in 4-word FIFO (no frame tearing).
//   5. Microcode-driven status push via csr_write instruction.
// ============================================================================

`timescale 1ns/1ps

import proto_pkg::*;

module tb_layer1_stream;

  reg        clk;
  reg        rst_n;

  // Host bus
  reg  [7:0] ui_in;
  wire [7:0] uo_out;

  // External IO pins
  reg  [7:0] uio_in;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  // SRAM interface & model
  wire        mem_en;
  wire        mem_we;
  wire [7:0]  mem_addr;
  wire [63:0] mem_wdata;
  reg  [63:0] mem_rdata;
  reg  [63:0] sram_array [0:255];

  // Core diagnostics
  wire        core_run;
  wire        trapped;
  wire        halted;
  wire [7:0]  exec_pc;
  wire        tx_serial_out;
  wire        tx_frame_busy;
  wire        tx_frame_done;

  // Synchronous SRAM Macro Read Port
  always @(posedge clk) begin
    if (mem_en) begin
      if (mem_we) sram_array[mem_addr] <= mem_wdata;
      mem_rdata <= sram_array[mem_addr];
    end
  end

  // DUT Instance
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

  // Clock generation: 50 MHz (20 ns period)
  always #10 clk = ~clk;

  // 2-FF host DREQ synchronizer
  reg [2:0] dreq_sync;
  always @(posedge clk) begin
    if (!rst_n) dreq_sync <= 3'b000;
    else        dreq_sync <= {dreq_sync[1:0], uo_out[6]};
  end

  wire host_dreq = uo_out[6];
  wire host_irq  = uo_out[7];

  // --------------------------------------------------------------------------
  // Host Bus Driver Tasks (Standard 4+4 Paced Protocol)
  // --------------------------------------------------------------------------
  task automatic host_write_csr(
      input logic [6:0] addr,
      input logic [7:0] data
  );
    begin
      // Header: RNW=0, TYPE=0 (CMD_CSR)
      ui_in = {1'b1, 1'b1, 6'b000000}; repeat (4) @(posedge clk); #1; ui_in[7] = 1'b0; repeat (4) @(posedge clk); #1;
      // Addr Low (tag 00)
      ui_in = {1'b1, 1'b1, 2'b00, addr[3:0]}; repeat (4) @(posedge clk); #1; ui_in[7] = 1'b0; repeat (4) @(posedge clk); #1;
      // Addr High (tag 01)
      ui_in = {1'b1, 1'b1, 2'b01, 1'b0, addr[6:4]}; repeat (4) @(posedge clk); #1; ui_in[7] = 1'b0; repeat (4) @(posedge clk); #1;
      // Data Low (tag 00)
      ui_in = {1'b1, 1'b0, 2'b00, data[3:0]}; repeat (4) @(posedge clk); #1; ui_in[7] = 1'b0; repeat (4) @(posedge clk); #1;
      // Data High (tag 01)
      ui_in = {1'b1, 1'b0, 2'b01, data[7:4]}; repeat (4) @(posedge clk); #1; ui_in[7] = 1'b0; repeat (4) @(posedge clk); #1;
    end
  endtask

  task automatic host_read_csr(
      input  logic [6:0] addr,
      output logic [7:0] data
  );
    logic [5:0] s0, s1;
    begin
      // Header: RNW=1, TYPE=0 (CMD_CSR)
      ui_in = {1'b1, 1'b1, 6'b100000}; repeat (4) @(posedge clk); #1; ui_in[7] = 1'b0; repeat (4) @(posedge clk); #1;
      // Addr Low
      ui_in = {1'b1, 1'b1, 2'b00, addr[3:0]}; repeat (4) @(posedge clk); #1; ui_in[7] = 1'b0; repeat (4) @(posedge clk); #1;
      // Addr High
      ui_in = {1'b1, 1'b1, 2'b01, 1'b0, addr[6:4]}; repeat (4) @(posedge clk); #1; ui_in[7] = 1'b0; repeat (4) @(posedge clk); #1;
      // Read Beat 0 (low nibble)
      ui_in = {1'b1, 1'b0, 6'b000000}; repeat (4) @(posedge clk); #1; s0 = uo_out[5:0]; ui_in[7] = 1'b0; repeat (4) @(posedge clk); #1;
      // Read Beat 1 (high nibble)
      ui_in = {1'b1, 1'b0, 6'b000000}; repeat (4) @(posedge clk); #1; s1 = uo_out[5:0]; ui_in[7] = 1'b0; repeat (4) @(posedge clk); #1;
      data = {s1[3:0], s0[3:0]};
    end
  endtask

  task automatic host_start_rx;
    begin
      ui_in = {1'b1, 1'b1, 6'b000011}; // CMD_RX_FIFO header
      repeat (4) @(posedge clk); #1;
      ui_in[7] = 1'b0;
      repeat (4) @(posedge clk); #1;
    end
  endtask

  // Read one 32-bit FIFO word (8 beats) and verify/extract Layer 1 status tags
  task automatic host_read_fifo_word(
      output logic [31:0] word,
      output logic        is_status,
      output integer      tag_errors
  );
    int b, waitc;
    logic [5:0] nib;
    begin
      tag_errors = 0;
      waitc = 0;
      while (!dreq_sync[2] && waitc < 400) begin @(posedge clk); #1; waitc = waitc + 1; end
      if (!dreq_sync[2]) begin
        $display("ERROR: Timeout waiting for HOST_DREQ in host_read_fifo_word!");
        tag_errors = tag_errors + 1;
      end else begin
        for (b = 0; b < 8; b = b + 1) begin
          ui_in = {1'b1, 1'b0, 6'b000000};
          repeat (4) @(posedge clk); #1;
          nib = uo_out[5:0];
          if (b == 0) is_status = nib[5];
          if (nib[5:4] !== {is_status, b[0]}) begin
            $display("ERROR: Beat %0d tag mismatch! Expected %b got %b", b, {is_status, b[0]}, nib[5:4]);
            tag_errors = tag_errors + 1;
          end
          word[b*4 +: 4] = nib[3:0];
          ui_in[7] = 1'b0;
          repeat (4) @(posedge clk); #1;
        end
      end
    end
  endtask

  // Helper to directly push a normal data word to RX FIFO (simulating deserializer auto-push)
  reg [31:0] push_data_wire;
  task sim_rx_data_push(input [31:0] data);
    begin
      push_data_wire = data;
      force dut.u_sbb06.rx_holding_data = push_data_wire;
      force dut.u_sbb06.rx_auto_push = 1'b1;
      @(posedge clk); #1;
      force dut.u_sbb06.rx_auto_push = 1'b0;
      @(posedge clk); #1;
      release dut.u_sbb06.rx_auto_push;
      release dut.u_sbb06.rx_holding_data;
    end
  endtask

  // --------------------------------------------------------------------------
  // Main Verification Sequence
  // --------------------------------------------------------------------------
  integer fails = 0;

  logic [31:0] rd_word;
  logic        rd_status;
  integer      rd_tag_errs;
  logic [7:0]  val8;

  initial begin
    $display("=== TB_LAYER1_STREAM: Layer 1 Frame-Stream Contract Verification ===");
    clk = 0;
    rst_n = 0;
    ui_in = 8'h00;
    uio_in = 8'hFF;
    for (int j = 0; j < 256; j = j + 1) sram_array[j] = 64'd0;

    repeat (5) @(posedge clk); #1;
    rst_n = 1;
    repeat (5) @(posedge clk); #1;

    // Verify Chip ID
    host_read_csr(CSR_CHIP_ID_REV, val8);
    if (val8 !== 8'h53) begin
      $display("FAIL: Chip ID signature mismatch: %02h (expected 53)", val8);
      $finish;
    end
    $display("PASS: Chip ID verified 0x53");

    // Enable DMA in RX direction (watermark 00)
    host_write_csr(CSR_DMA_CTRL, 8'h03); // dma_en=1, dir=1 (RX)

    // ========================================================================
    // TEST 1: Single Frame with Tagged Status Word
    // ========================================================================
    $display("\n--- Test 1: Single Frame (2 payload words + 1 tagged status word) ---");

    // Push 2 data words
    sim_rx_data_push(32'hDEADBEEF);
    sim_rx_data_push(32'hCAFE1234);

    // Push Status Word via CSR_PUSH_RX_STATUS (0x1F) with user event code 0xA5
    host_write_csr(CSR_PUSH_RX_STATUS, 8'hA5);

    // Verify occupancy is 3
    host_read_csr(CSR_DMA_STATUS, val8);
    if (val8[5:3] !== 3'd3) begin
      $display("FAIL Test 1: Expected RX occupancy 3, got %0d", val8[5:3]);
      fails = fails + 1;
    end else begin
      $display("PASS Test 1: RX occupancy is 3 (2 data + 1 status)");
    end

    // Host initiates CMD_RX_FIFO stream read
    host_start_rx();

    // Read Word 0: should be Data word 32'hDEADBEEF, is_status=0, tags 00/01
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_word !== 32'hDEADBEEF || rd_status !== 1'b0 || rd_tag_errs !== 0) begin
      $display("FAIL Test 1: Word 0 mismatch: data=%08h (exp DEADBEEF), status=%b (exp 0), tag_errs=%0d",
               rd_word, rd_status, rd_tag_errs);
      fails = fails + 1;
    end else begin
      $display("PASS Test 1: Word 0 payload data 0xDEADBEEF correctly tagged (data tags 00/01)");
    end

    // Read Word 1: should be Data word 32'hCAFE1234, is_status=0, tags 00/01
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_word !== 32'hCAFE1234 || rd_status !== 1'b0 || rd_tag_errs !== 0) begin
      $display("FAIL Test 1: Word 1 mismatch: data=%08h (exp CAFE1234), status=%b (exp 0), tag_errs=%0d",
               rd_word, rd_status, rd_tag_errs);
      fails = fails + 1;
    end else begin
      $display("PASS Test 1: Word 1 payload data 0xCAFE1234 correctly tagged (data tags 00/01)");
    end

    // Read Word 2: should be STATUS WORD, is_status=1, tags 10/11!
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_status !== 1'b1 || rd_tag_errs !== 0) begin
      $display("FAIL Test 1: Word 2 status tag mismatch: status=%b (exp 1), tag_errs=%0d",
               rd_status, rd_tag_errs);
      fails = fails + 1;
    end else if (rd_word[31:24] !== 8'hA5) begin
      $display("FAIL Test 1: Status word user flags mismatch: %02h (exp A5)", rd_word[31:24]);
      fails = fails + 1;
    end else if (rd_word[7:0] !== 8'd32) begin
      $display("FAIL Test 1: Status word last_word_bits mismatch: %02d (exp 32)", rd_word[7:0]);
      fails = fails + 1;
    end else begin
      $display("PASS Test 1: Status Word correctly tagged (status tags 10/11), flags=0xA5, last_bits=32, word=%08h", rd_word);
    end

    // FIFO should now be empty and DREQ low
    repeat (4) @(posedge clk); #1;
    if (host_dreq !== 1'b0) begin
      $display("FAIL Test 1: Expected HOST_DREQ low after draining FIFO");
      fails = fails + 1;
    end else begin
      $display("PASS Test 1: FIFO completely empty, HOST_DREQ deasserted");
    end

    // ========================================================================
    // TEST 2: Multi-Frame Queuing in 4-Word FIFO (No Frame Tearing)
    // ========================================================================
    $display("\n--- Test 2: Multi-Frame Queuing (Frame A + Frame B in 4-word FIFO) ---");

    // Frame A: 1 data word + 1 status word (flags 0xAA)
    sim_rx_data_push(32'hA0A1A2A3);
    host_write_csr(CSR_PUSH_RX_STATUS, 8'hAA);

    // Frame B: 1 data word + 1 status word (flags 0xBB)
    sim_rx_data_push(32'hB0B1B2B3);
    host_write_csr(CSR_PUSH_RX_STATUS, 8'hBB);

    // Check full FIFO
    host_read_csr(CSR_DMA_STATUS, val8);
    if (val8[5:3] !== 3'd4) begin
      $display("FAIL Test 2: Expected RX occupancy 4 (FIFO full), got %0d", val8[5:3]);
      fails = fails + 1;
    end else begin
      $display("PASS Test 2: 4 words queued in FIFO (Frame A + Frame B)");
    end

    // Stream out all 4 words
    host_start_rx();

    // Word 0: Frame A Data
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_word !== 32'hA0A1A2A3 || rd_status !== 1'b0 || rd_tag_errs !== 0) begin
      $display("FAIL Test 2: Frame A data mismatch (%08h, status=%b)", rd_word, rd_status);
      fails = fails + 1;
    end else begin
      $display("PASS Test 2: Frame A Data 0xA0A1A2A3 received with data tags");
    end

    // Word 1: Frame A Status
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_status !== 1'b1 || rd_word[31:24] !== 8'hAA || rd_tag_errs !== 0) begin
      $display("FAIL Test 2: Frame A status mismatch (%08h, status=%b)", rd_word, rd_status);
      fails = fails + 1;
    end else begin
      $display("PASS Test 2: Frame A Status Word received (tags 10/11, flags 0xAA) -> Frame A end identified!");
    end

    // Word 2: Frame B Data
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_word !== 32'hB0B1B2B3 || rd_status !== 1'b0 || rd_tag_errs !== 0) begin
      $display("FAIL Test 2: Frame B data mismatch (%08h, status=%b)", rd_word, rd_status);
      fails = fails + 1;
    end else begin
      $display("PASS Test 2: Frame B Data 0xB0B1B2B3 received with data tags");
    end

    // Word 3: Frame B Status
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_status !== 1'b1 || rd_word[31:24] !== 8'hBB || rd_tag_errs !== 0) begin
      $display("FAIL Test 2: Frame B status mismatch (%08h, status=%b)", rd_word, rd_status);
      fails = fails + 1;
    end else begin
      $display("PASS Test 2: Frame B Status Word received (tags 10/11, flags 0xBB) -> Frame B end identified!");
    end

    // ========================================================================
    // TEST 3: Zero-Payload Frame (Immediate Status Word)
    // ========================================================================
    $display("\n--- Test 3: Zero-Payload Frame (Immediate Status Word) ---");

    host_write_csr(CSR_PUSH_RX_STATUS, 8'h77); // Empty frame with flag 0x77
    host_start_rx();
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);

    if (rd_status !== 1'b1 || rd_word[31:24] !== 8'h77 || rd_tag_errs !== 0) begin
      $display("FAIL Test 3: Zero-payload status word mismatch (%08h, status=%b)", rd_word, rd_status);
      fails = fails + 1;
    end else begin
      $display("PASS Test 3: Zero-payload status word correctly received (tags 10/11, flags 0x77)");
    end

    // ========================================================================
    // TEST 4: Microcode Writing CSR_PUSH_RX_STATUS
    // ========================================================================
    $display("\n--- Test 4: Microcode Writing CSR_PUSH_RX_STATUS ---");

    // Word 0: csr_write(CSR_PUSH_RX_STATUS, 0x42)
    // Layout: {imm[7:0], imm_dest[1:0], 46'd0, csr_strobe(1'b1), csr_addr[6:0]}
    sram_array[0] = {8'h42, 2'b11, 46'd0, 1'b1, 7'h1F};
    // Word 1: Halt (csr_write(CSR_CORE_CTRL, 0x00))
    sram_array[1] = {8'h00, 2'b11, 46'd0, 1'b1, 7'h00};

    // Reset core PC to 0 and run
    host_write_csr(CSR_CORE_CTRL, 8'h04); // reset (run=0)
    repeat (4) @(posedge clk); #1;
    host_write_csr(CSR_CORE_CTRL, 8'h01); // run

    // Wait for core to halt
    repeat (20) @(posedge clk); #1;
    if (core_run !== 1'b0) begin
      $display("FAIL Test 4: Core did not halt as expected (core_run=%b)", core_run);
      fails = fails + 1;
    end else begin
      $display("PASS Test 4: Core executed microcode and halted");
    end

    // Host reads the status word pushed by microcode
    host_start_rx();
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);

    if (rd_status !== 1'b1 || rd_word[31:24] !== 8'h42 || rd_tag_errs !== 0) begin
      $display("FAIL Test 4: Microcode pushed status mismatch (%08h, status=%b)", rd_word, rd_status);
      fails = fails + 1;
    end else begin
      $display("PASS Test 4: Microcode pushed status word correctly verified (tags 10/11, flags 0x42)");
    end

    // ========================================================================
    // TEST 5: Partial-Bit Residual Count (rx_last_bit_cnt != 32)
    // ========================================================================
    $display("\n--- Test 5: Partial-Bit Residual Count (rx_last_bit_cnt) ---");

    // 5A: Receive a 13-bit word via ExtPin clock (CSR_RX_FRAME_LEN = 13), then
    // reset CSR_RX_FRAME_LEN = 0 before pushing CSR_PUSH_RX_STATUS.
    host_write_csr(CSR_DESER_IN_PIN, 8'd2);          // uio[2] = data
    host_write_csr(CSR_SHIFT_CLK_PIN, 8'd1);         // uio[1] = ext clock (rising edge)
    host_write_csr(CSR_RX_FRAME_LEN, 8'd13);         // 13-bit partial tail word
    host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h13);      // ExtPin clock (11), auto_push=1, LSB-first
    for (int b = 0; b < 13; b = b + 1) begin
      uio_in[2] = (13'h1ABC >> b) & 1'b1;
      uio_in[1] = 1'b0; repeat (3) @(posedge clk); #1;
      uio_in[1] = 1'b1; repeat (3) @(posedge clk); #1;
    end
    uio_in[1] = 1'b0; repeat (4) @(posedge clk); #1;
    // Reconfigure CSR_RX_FRAME_LEN back to 0 (32 bits) before status push
    host_write_csr(CSR_RX_FRAME_LEN, 8'd0);
    host_write_csr(CSR_PUSH_RX_STATUS, 8'h5A);

    host_start_rx();
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_word !== 32'h0000_1ABC || rd_status !== 1'b0 || rd_tag_errs !== 0) begin
      $display("FAIL Test 5A: 13-bit data word mismatch: got %08h (exp 00001ABC), status=%b", rd_word, rd_status);
      fails = fails + 1;
    end
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_status !== 1'b1 || rd_word[31:24] !== 8'h5A || rd_word[7:0] !== 8'd13 || rd_tag_errs !== 0) begin
      $display("FAIL Test 5A: Status word last_bits=%0d (exp 13), word=%08h", rd_word[7:0], rd_word);
      fails = fails + 1;
    end else begin
      $display("PASS Test 5A: rx_last_bit_cnt preserved 13 bits across CSR_RX_FRAME_LEN reset (word=%08h)", rd_word);
    end

    // 5B: Variable-length stream (CSR_RX_FRAME_LEN = 0) terminated early after 19 bits by rx_abort
    host_write_csr(CSR_STUFFER_CONFIG, 8'h80);       // rx_stream = 1
    for (int b = 0; b < 19; b = b + 1) begin
      uio_in[2] = (19'h5A3C9 >> b) & 1'b1;
      uio_in[1] = 1'b0; repeat (3) @(posedge clk); #1;
      uio_in[1] = 1'b1; repeat (3) @(posedge clk); #1;
    end
    uio_in[1] = 1'b0; repeat (4) @(posedge clk); #1;
    // Pulse rx_abort (simulating Manchester carrier-loss end-of-frame)
    force dut.u_sbb01.u_rx_deserializer.rx_abort = 1'b1;
    @(posedge clk); #1;
    force dut.u_sbb01.u_rx_deserializer.rx_abort = 1'b0;
    release dut.u_sbb01.u_rx_deserializer.rx_abort;
    repeat (2) @(posedge clk); #1;
    host_write_csr(CSR_PUSH_RX_STATUS, 8'h5B);
    host_write_csr(CSR_STUFFER_CONFIG, 8'h00);
    host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h00);

    host_start_rx();
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_word !== 32'h0005_A3C9 || rd_status !== 1'b0 || rd_tag_errs !== 0) begin
      $display("FAIL Test 5B: 19-bit aborted stream word mismatch: got %08h (exp 0005A3C9)", rd_word);
      fails = fails + 1;
    end
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_status !== 1'b1 || rd_word[31:24] !== 8'h5B || rd_word[7:0] !== 8'd19 || rd_tag_errs !== 0) begin
      $display("FAIL Test 5B: Status word last_bits=%0d (exp 19), word=%08h", rd_word[7:0], rd_word);
      fails = fails + 1;
    end else begin
      $display("PASS Test 5B: Variable-length stream abort reported exact 19 residual bits (word=%08h)", rd_word);
    end

    // ========================================================================
    // TEST 6: Simultaneous rx_auto_push + CSR_PUSH_RX_STATUS & Full-FIFO Backpressure
    // ========================================================================
    $display("\n--- Test 6: Simultaneous rx_auto_push + status_rx_push & Full-FIFO Backpressure ---");

    // 6A: Same-cycle collision between rx_auto_push and microcode CSR_PUSH_RX_STATUS
    push_data_wire = 32'hCAFEF00D;
    force dut.u_sbb06.rx_holding_data = push_data_wire;
    force dut.u_sbb06.rx_auto_push    = 1'b1;
    force dut.u_sbb06.status_rx_push  = 1'b1;
    force dut.u_sbb06.status_rx_wdata = 32'hCC00_0020;
    @(posedge clk); #1;
    force dut.u_sbb06.rx_auto_push    = 1'b0;
    force dut.u_sbb06.status_rx_push  = 1'b0;
    release dut.u_sbb06.rx_auto_push;
    release dut.u_sbb06.rx_holding_data;
    release dut.u_sbb06.status_rx_push;
    release dut.u_sbb06.status_rx_wdata;
    // Allow 1 cycle for status_pending to commit into the RX FIFO
    @(posedge clk); #1;

    host_read_csr(CSR_DMA_STATUS, val8);
    if (val8[5:3] !== 3'd2 || val8[6] !== 1'b0) begin
      $display("FAIL Test 6A: Expected occ=2 and rx_overrun=0 after same-cycle collision, got DMA_STATUS=0x%02h", val8);
      fails = fails + 1;
    end
    host_start_rx();
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_word !== 32'hCAFEF00D || rd_status !== 1'b0 || rd_tag_errs !== 0) begin
      $display("FAIL Test 6A: Data word mismatch after collision: %08h (status=%b)", rd_word, rd_status);
      fails = fails + 1;
    end
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_word !== 32'hCC00_0020 || rd_status !== 1'b1 || rd_tag_errs !== 0) begin
      $display("FAIL Test 6A: Deferred status word mismatch after collision: %08h (status=%b)", rd_word, rd_status);
      fails = fails + 1;
    end else begin
      $display("PASS Test 6A: Same-cycle rx_auto_push + status_rx_push buffered and ordered without loss");
    end

    // 6B: Full 4-word RX FIFO backpressure on CSR_PUSH_RX_STATUS
    sim_rx_data_push(32'h1111_0001);
    sim_rx_data_push(32'h2222_0002);
    sim_rx_data_push(32'h3333_0003);
    sim_rx_data_push(32'h4444_0004);
    // RX FIFO is now full (4 words). Write CSR_PUSH_RX_STATUS = 0xDD.
    host_write_csr(CSR_PUSH_RX_STATUS, 8'hDD);

    host_read_csr(CSR_DMA_STATUS, val8);
    if (val8[5:3] !== 3'd4 || val8[6] !== 1'b0) begin
      $display("FAIL Test 6B: Expected occ=4 and rx_overrun=0 while status_pending held, got DMA_STATUS=0x%02h", val8);
      fails = fails + 1;
    end
    host_start_rx();
    for (int k = 1; k <= 4; k = k + 1) begin
      host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
      if (rd_status !== 1'b0 || rd_word[15:0] !== 16'(k) || rd_tag_errs !== 0) begin
        $display("FAIL Test 6B: Data word %0d mismatch: %08h (status=%b)", k, rd_word, rd_status);
        fails = fails + 1;
      end
    end
    // Now pop the 5th word, which was held in status_pending and committed when slot freed
    host_read_fifo_word(rd_word, rd_status, rd_tag_errs);
    if (rd_status !== 1'b1 || rd_word[31:24] !== 8'hDD || rd_tag_errs !== 0) begin
      $display("FAIL Test 6B: Buffered status_pending word mismatch: %08h (status=%b)", rd_word, rd_status);
      fails = fails + 1;
    end else begin
      $display("PASS Test 6B: Full-FIFO CSR_PUSH_RX_STATUS held in status_pending (rx_overrun=0) and delivered as 5th word");
    end

    // ========================================================================
    // Final Summary
    // ========================================================================
    if (fails == 0) begin
      $display("\n==================================================================");
      $display("REGRESS PASS: tb_layer1_stream");
      $display("==================================================================");
      $finish;
    end else begin
      $display("\n==================================================================");
      $display("FAIL tb_layer1_stream: TEST FAILED with %0d errors", fails);
      $display("==================================================================");
      $finish;
    end
  end

endmodule
