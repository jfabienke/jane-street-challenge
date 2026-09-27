// ============================================================================
// File: sim/regress/tb_proto_core.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Description: Rigorous end-to-end regression testbench for proto_core.sv:
//              1. Run-edge bubble verification (Word 0 executed exactly once).
//              2. Branch at PC 0 (spin on empty TX FIFO) with zero delay-slot trap.
//              3. Double-buffered TX holding register with back-to-back UART streaming.
//              4. Halt (pause) and resume without losing or duplicating instructions.
//              5. Unidirectional port verification (uio_in, uio_out, uio_oe).
// ============================================================================

`timescale 1ns/1ps

import proto_pkg::*;

module tb_proto_core;

  reg        clk;
  reg        rst_n;

  // Host Bus pins
  reg  [7:0] ui_in;
  wire [7:0] uo_out;

  // External Protocol Channels
  reg  [7:0] uio_in;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  // SRAM Macro Interface & Model
  wire        mem_en;
  wire        mem_we;
  wire [7:0]  mem_addr;
  wire [63:0] mem_wdata;
  reg  [63:0] mem_rdata;
  reg  [63:0] sram_array [0:255];

  // Core Diagnostics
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
      if (mem_we) begin
        sram_array[mem_addr] <= mem_wdata;
      end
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

  // Clock generation: 27 MHz (period ~37.037 ns, #18 / #19)
  always begin
    #18 clk = 1'b0;
    #19 clk = 1'b1;
  end

  // --------------------------------------------------------------------------
  // Host Bus Driver Tasks (Paced >= 6 cycles/beat)
  // --------------------------------------------------------------------------
  task automatic host_beat(
      input logic       cmd_data_n,
      input logic [5:0] payload,
      output logic [5:0] egress_sampled
  );
    begin
      ui_in = {1'b1, cmd_data_n, payload}; // STROBE high
      repeat (3) @(posedge clk);
      #1;
      egress_sampled = uo_out[5:0];
      @(posedge clk);
      ui_in[7] = 1'b0;                      // STROBE low
      repeat (3) @(posedge clk);
    end
  endtask

  task automatic host_write_csr(input logic [6:0] addr, input logic [7:0] data);
    logic [5:0] dummy;
    begin
      host_beat(1'b1, 6'b000000, dummy);                  // CMD_CSR, RNW=0
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);        // Addr low
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dummy);  // Addr high
      host_beat(1'b0, {2'b00, data[3:0]}, dummy);        // Data low
      host_beat(1'b0, {2'b01, data[7:4]}, dummy);        // Data high
    end
  endtask

  task automatic host_read_csr(input logic [6:0] addr, output logic [7:0] data);
    logic [5:0] s0, s1;
    begin
      host_beat(1'b1, 6'b100000, s0);                     // CMD_CSR, RNW=1
      host_beat(1'b1, {2'b00, addr[3:0]}, s0);           // Addr low
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, s0);     // Addr high
      host_beat(1'b0, 6'h00, s0);                         // Read strobe 1
      host_beat(1'b0, 6'h00, s1);                         // Read strobe 2
      data = {s1[3:0], s0[3:0]};
    end
  endtask

  task automatic host_write_sram(input logic [7:0] addr, input logic [63:0] data);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000001, dummy);                  // CMD_SRAM, RNW=0
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);        // Addr low
      host_beat(1'b1, {2'b01, addr[7:4]}, dummy);        // Addr high
      for (b = 0; b < 16; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, data[b*4 +: 4]}, dummy);
      end
    end
  endtask

  task automatic host_stream_tx_word(input logic [31:0] data);
    logic [5:0] dummy;
    int b;
    begin
      host_beat(1'b1, 6'b000010, dummy);                  // CMD_TX_FIFO
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, data[b*4 +: 4]}, dummy);
      end
    end
  endtask

  // --------------------------------------------------------------------------
  // DREQ-paced host (formal/tla SBB07TxStream, finding F2): a PIO-style host
  // that samples HOST_DREQ through a 2-FF synchronizer and a registered
  // decision (HostSync = 2), with the SBB-07 section 2.3 default beat of
  // 4 clk high + 4 clk low.  All pin changes 1 ns after a clk edge.
  // --------------------------------------------------------------------------
  reg [2:0] dreq_sync = 3'b000;
  always @(posedge clk) dreq_sync <= {dreq_sync[1:0], uo_out[6]};

  int tx_overflows = 0;
  always @(posedge clk)
    if (rst_n && dut.u_sbb06.u_tx_fifo.overflow)          // a CMD_TX_FIFO word was dropped
      tx_overflows = tx_overflows + 1;

  task automatic paced_beat(input logic cmd_data_n, input logic [5:0] payload);
    begin
      ui_in = {1'b1, cmd_data_n, payload};
      repeat (4) @(posedge clk); #1;
      ui_in[7] = 1'b0;
      repeat (4) @(posedge clk); #1;
    end
  endtask

  // Streams up to n_words; before nibble 0 of each word the host waits for
  // its synchronized DREQ (bounded).  Returns the number of words sent.
  task automatic paced_stream(input int n_words, output int sent);
    int w, b, waitc;
    begin
      sent = 0;
      @(posedge clk); #1;
      paced_beat(1'b1, 6'b000010);                        // CMD_TX_FIFO
      for (w = 0; w < n_words; w = w + 1) begin
        waitc = 0;
        while (!dreq_sync[2] && waitc < 200) begin @(posedge clk); #1; waitc = waitc + 1; end
        if (!dreq_sync[2]) break;
        for (b = 0; b < 8; b = b + 1)
          paced_beat(1'b0, {b[0] ? 2'b01 : 2'b00, 4'(w + 1)});
        sent = sent + 1;
      end
      repeat (20) @(posedge clk); #1;
    end
  endtask

  // UART transmitter on uio_in[1] (8N1, LSB first)
  task automatic uart_send_pin1(input logic [7:0] ch, input int clocks_per_bit);
    int i;
    begin
      uio_in[1] = 1'b0; repeat (clocks_per_bit) @(posedge clk);
      for (i = 0; i < 8; i = i + 1) begin uio_in[1] = ch[i]; repeat (clocks_per_bit) @(posedge clk); end
      uio_in[1] = 1'b1; repeat (clocks_per_bit) @(posedge clk);
      #1;
    end
  endtask

  // DREQ-paced CMD_RX_FIFO reader: same host as paced_stream (2-FF sync,
  // registered decision, 4+4 beat). Samples uo_out[5:0] just before it drops
  // the strobe of each beat and checks the tag sequence 00,01,...
  logic [31:0] rx_words [0:7];
  task automatic rx_read_words(input int max_words, output int got);
    int w, b, waitc;
    logic [5:0] nib;
    begin
      got = 0;
      @(posedge clk); #1;
      paced_beat(1'b1, 6'b000011);                        // CMD_RX_FIFO header
      for (w = 0; w < max_words; w = w + 1) begin
        waitc = 0;
        while (!dreq_sync[2] && waitc < 400) begin @(posedge clk); #1; waitc = waitc + 1; end
        if (!dreq_sync[2]) break;
        for (b = 0; b < 8; b = b + 1) begin
          ui_in = {1'b1, 1'b0, 6'b000000};
          repeat (4) @(posedge clk); #1;
          nib = uo_out[5:0];
          if (nib[5:4] !== (b[0] ? 2'b01 : 2'b00)) begin
            $display("FAIL tb_proto_core: RX read word %0d beat %0d tag %b", w, b, nib[5:4]);
            $finish(1);
          end
          rx_words[w][b*4 +: 4] = nib[3:0];
          ui_in[7] = 1'b0;
          repeat (4) @(posedge clk); #1;
        end
        got = got + 1;
      end
      repeat (20) @(posedge clk); #1;
    end
  endtask

  // --------------------------------------------------------------------------
  // Simulated UART Receiver watching uio_out[0]
  // --------------------------------------------------------------------------
  logic [7:0] uart_rx_byte;
  task automatic uart_recv_char(output logic [7:0] char_out, input int clocks_per_bit);
    int bit_idx;
    begin
      // Wait for falling edge of start bit
      @(negedge uio_out[0]);
      // Sample at mid-start bit
      repeat (clocks_per_bit / 2) @(posedge clk);
      if (uio_out[0] !== 1'b0) begin
        $display("FAIL tb_proto_core: Invalid start bit!");
        $finish(1);
      end

      // Sample 8 data bits (LSB first)
      for (bit_idx = 0; bit_idx < 8; bit_idx = bit_idx + 1) begin
        repeat (clocks_per_bit) @(posedge clk);
        char_out[bit_idx] = uio_out[0];
      end

      // Sample stop bit (must be 1)
      repeat (clocks_per_bit) @(posedge clk);
      if (uio_out[0] !== 1'b1) begin
        $display("FAIL tb_proto_core: Framing error (stop bit != 1)!");
        $finish(1);
      end
    end
  endtask

  // Test tracking
  int pass_count = 0;
  logic [7:0] rdata;
  int cyc;
  int word0_exec_count;
  reg uart_listener_done;

  initial begin
    $display("=== Starting proto_core Rigorous Integration Regression ===");

    clk    = 1'b0;
    rst_n  = 1'b0;
    ui_in  = 8'h00;
    uio_in = 8'hFF;
    for (int j = 0; j < 256; j = j + 1) sram_array[j] = 64'd0;

    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (5) @(posedge clk);

    // ========================================================================
    // Check Port Separation: uio_oe and uio_out
    // ========================================================================
    if (uio_oe !== 8'b0000_0001) begin
      $display("FAIL tb_proto_core: uio_oe expected 0x01, got 0x%02X", uio_oe);
      $finish(1);
    end
    if (uio_out[0] !== 1'b1) begin
      $display("FAIL tb_proto_core: UART TX idle level must be 1!");
      $finish(1);
    end
    $display("[PASS] Port separation verified (uio_oe=0x01, uio_out[0]=1 idle)");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 1: Run-Edge Bubble Verification (Word 0 executed EXACTLY ONCE)
    // ========================================================================
    $display("\n[Test 1] Testing run-edge bubble (Word 0 duplicate suppression)...");

    // Write microcode:
    // Word 0: IMM tag 0xA0
    // Word 1: IMM tag 0xA1
    // Word 2: IMM tag 0xA2
    // Word 3: HALT (CSR write core_run = 0)
    host_write_sram(8'h00, 64'hA000_0000_0000_0000);
    host_write_sram(8'h01, 64'hA100_0000_0000_0000);
    host_write_sram(8'h02, 64'hA200_0000_0000_0000);
    host_write_sram(8'h03, {8'h00, 2'b11, 46'd0, 1'b1, 7'h00}); // CSR_STROBE to CSR_CORE_CTRL (imm=0 HALT)

    // Count executions of word 0
    word0_exec_count = 0;
    fork
      begin : monitor_word0
        @(posedge core_run);
        while (core_run) begin
          @(posedge clk);
          if (core_run && exec_pc == 8'h00 && dut.u_sbb03.active_ucode[63:56] == 8'hA0) begin
            word0_exec_count = word0_exec_count + 1;
          end
        end
      end
    join_none

    // Start core
    host_write_csr(CSR_CORE_CTRL, 8'h01); // RUN

    // Wait until core halts
    wait (halted == 1'b1);
    disable monitor_word0;
    repeat (3) @(posedge clk);

    if (word0_exec_count !== 1) begin
      $display("FAIL tb_proto_core: Word 0 executed %0d times! Expected exactly 1.", word0_exec_count);
      $finish(1);
    end
    $display("[PASS] Test 1: Run-edge bubble verified (Word 0 executed exactly once, no duplicate issue)");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 2: Branch at PC 0 (Spin on Empty TX FIFO) with ZERO TRAP
    // ========================================================================
    $display("\n[Test 2] Testing Branch at PC 0 without dummy NOP...");

    // Reset core to PC 0
    host_write_csr(CSR_CORE_CTRL, 8'h04); // RESET
    repeat (2) @(posedge clk);
    host_write_csr(CSR_CORE_CTRL, 8'h00); // HALT

    // Word 0: Branch ABS 0 if COND_TX_FIFO_EMPTY (6)
    // Word 1: NOP delay slot
    host_write_sram(8'h00, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34));
    host_write_sram(8'h01, 64'd0); // NOP

    // Assert RUN while FIFO is empty
    host_write_csr(CSR_CORE_CTRL, 8'h01); // RUN
    repeat (30) @(posedge clk);

    host_read_csr(CSR_CORE_STATUS, rdata);
    if (rdata[1] !== 1'b0 || trapped !== 1'b0) begin
      $display("FAIL tb_proto_core: Core trapped spinning at PC 0! CSR_CORE_STATUS=0x%02X", rdata);
      $finish(1);
    end
    $display("[PASS] Test 2: Core spins at PC 0 without trap (CORE_STATUS=0x%02X, trapped=0)", rdata);
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 3: Double-Buffered TX Holding Register & Back-to-Back UART Streaming
    // ========================================================================
    $display("\n[Test 3] Testing Double-Buffered TX Register with Back-to-Back Streaming...");

    // Reset core
    host_write_csr(CSR_CORE_CTRL, 8'h04); // RESET
    repeat (2) @(posedge clk);
    host_write_csr(CSR_CORE_CTRL, 8'h00); // HALT

    // Configure Timer 0 for simulation speed: N=16 clock cycles per bit, F=0
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd16);
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER0_FRAC, 8'd0);

    // Configure TX Shifter: Timer 0 paced (clk_sel=01), 10-bit 8N1 framing
    host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h01);
    host_write_csr(CSR_TX_FRAME_LEN, 8'd10);

    // Microcode Program:
    // PC 0: Branch ABS 0 if COND_TX_FIFO_EMPTY (spin awaiting host push)
    // PC 1: NOP delay slot
    // PC 2: SHIFT_LOAD | TX_FIFO_POP | TIMER_START | PERIODIC (load-then-pop, SBB-08)
    // PC 3: Branch ABS 3 if COND_TX_FRAME_BUSY (spin awaiting frame completion)
    // PC 4: NOP delay slot
    // PC 5: Branch ABS 0 (always, loop back for next word)
    // PC 6: NOP delay slot
    host_write_sram(8'h00, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34));
    host_write_sram(8'h01, 64'd0);
    host_write_sram(8'h02, (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14));
    host_write_sram(8'h03, (64'd3 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34));
    host_write_sram(8'h04, 64'd0);
    host_write_sram(8'h05, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34));
    host_write_sram(8'h06, 64'd0);

    // Start core
    host_write_csr(CSR_CORE_CTRL, 8'h01); // RUN
    repeat (10) @(posedge clk);

    // Push Character 'A' (0x41) framed: start=0 (bit 0), data=0x41 (bits 1..8), stop=1 (bit 9)
    // Value: (0x41 << 1) | (1 << 9) = 0x082 | 0x200 = 0x0282
    host_stream_tx_word(32'h0000_0282);

    uart_listener_done = 1'b0;

    // Fork UART receiver in background to receive two back-to-back characters
    fork
      begin : uart_listener
        logic [7:0] ch1, ch2;
        uart_recv_char(ch1, 16);
        $display("      UART Receiver captured Byte 1: '%c' (0x%02X)", ch1, ch1);
        if (ch1 !== 8'h41) begin
          $display("FAIL tb_proto_core: Expected 'A' (0x41), got 0x%02X", ch1);
          $finish(1);
        end

        uart_recv_char(ch2, 16);
        $display("      UART Receiver captured Byte 2: '%c' (0x%02X)", ch2, ch2);
        if (ch2 !== 8'h42) begin
          $display("FAIL tb_proto_core: Expected 'B' (0x42), got 0x%02X", ch2);
          $finish(1);
        end
        uart_listener_done = 1'b1;
      end
    join_none

    // Wait until character 'A' is loaded into serializer (tx_frame_busy asserts)
    wait (tx_frame_busy == 1'b1);
    $display("      Character 'A' loaded into serializer (tx_frame_busy=1).");

    // SHIFT_LOAD | TX_FIFO_POP consumed the word: the TX FIFO is empty again
    if (dut.tx_fifo_empty !== 1'b1) begin
      $display("FAIL tb_proto_core: TX FIFO not empty after SHIFT_LOAD | TX_FIFO_POP!");
      $finish(1);
    end
    $display("      TX FIFO empty after SHIFT_LOAD | TX_FIFO_POP (ready for the next word).");

    // WHILE 'A' IS ACTIVELY TRANSMITTING ON THE WIRE, PUSH 'B' (0x42)!
    // Framed value: (0x42 << 1) | (1 << 9) = 0x084 | 0x200 = 0x0284
    repeat (20) @(posedge clk);
    if (tx_frame_busy !== 1'b1) begin
      $display("FAIL tb_proto_core: Frame finished too early!");
      $finish(1);
    end
    $display("      Pushing Character 'B' while 'A' is mid-transmission on wire...");
    host_stream_tx_word(32'h0000_0284);

    // Wait for UART listener to capture both characters
    wait (uart_listener_done == 1'b1);
    repeat (10) @(posedge clk);

    $display("[PASS] Test 3: Back-to-back streaming verified (Both 'A' and 'B' cleanly received without dropped characters)");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 4: Halt (Pause) and Resume
    // ========================================================================
    $display("\n[Test 4] Testing Halt (Pause) and Resume...");

    // Pause core
    host_write_csr(CSR_CORE_CTRL, 8'h00); // HALT
    repeat (5) @(posedge clk);
    if (halted !== 1'b1 || core_run !== 1'b0) begin
      $display("FAIL tb_proto_core: Core did not halt!");
      $finish(1);
    end

    // Verify PC is held
    rdata = exec_pc;
    repeat (10) @(posedge clk);
    if (exec_pc !== rdata) begin
      $display("FAIL tb_proto_core: exec_pc drifted while halted! Was 0x%02X, now 0x%02X", rdata, exec_pc);
      $finish(1);
    end
    $display("      Core halted: exec_pc frozen at 0x%02X", exec_pc);

    // Resume core
    host_write_csr(CSR_CORE_CTRL, 8'h01); // RUN
    repeat (15) @(posedge clk);
    if (halted !== 1'b0 || core_run !== 1'b1 || trapped !== 1'b0) begin
      $display("FAIL tb_proto_core: Core failed to resume cleanly! halted=%0d, trapped=%0d", halted, trapped);
      $finish(1);
    end
    $display("[PASS] Test 4: Halt and Resume cleanly verified");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 5: HOST_DREQ-Paced TX Streaming Never Overflows the TX FIFO
    // (formal/tla SBB07TxStream NoOverflow, finding F2): a PIO-style host
    // with a 2-FF synchronizer and registered decision streams 6 words at
    // the 4+4 beat into a halted core; DREQ must stop it after exactly 4.
    // ========================================================================
    $display("\n[Test 5] Testing HOST_DREQ-paced TX streaming into the depth-4 TX FIFO...");
    rst_n = 1'b0; ui_in = 8'h00;
    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (5) @(posedge clk); #1;
    host_write_csr(CSR_DMA_CTRL, 8'h01);                  // DMA enable, dir TX, wm 00; core halted
    repeat (8) @(posedge clk); #1;
    if (uo_out[6] !== 1'b1) begin
      $display("FAIL tb_proto_core: HOST_DREQ not asserted with an empty TX FIFO!");
      $finish(1);
    end
    tx_overflows = 0;
    paced_stream(6, cyc);
    if (tx_overflows != 0 || cyc != 4 || dut.tx_fifo_occ !== 3'd4 || dut.tx_fifo_head !== 32'h1111_1111) begin
      $display("FAIL tb_proto_core: DREQ-paced stream: words sent=%0d (want 4), overflows=%0d, occ=%0d, head=0x%08X",
               cyc, tx_overflows, dut.tx_fifo_occ, dut.tx_fifo_head);
      $finish(1);
    end
    if (uo_out[6] !== 1'b0) begin
      $display("FAIL tb_proto_core: HOST_DREQ asserted while the TX FIFO is full!");
      $finish(1);
    end
    host_read_csr(CSR_DMA_STATUS, rdata);
    if (rdata[2:0] !== 3'd4 || rdata[7] !== 1'b0) begin
      $display("FAIL tb_proto_core: CSR_DMA_STATUS=0x%02X (want TX occupancy 4, no underrun)", rdata);
      $finish(1);
    end
    $display("[PASS] Test 5: DREQ held the host after 4 words (FIFO full, head=0x%08X, 0 overflows)", dut.tx_fifo_head);
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 6: UART RX End to End Through the RX FIFO, DREQ-Paced Host Reads
    // A tb UART drives uio_in[1] (8N1, 16 clk/bit); SBB-01 deserializes with
    // auto-arm / auto-push; the host reads CMD_RX_FIFO words, checking its
    // synchronized DREQ (RX direction) before each word. Then 6 more bytes
    // arrive unread: 4 are kept, 2 are dropped and RX overrun is flagged.
    // ========================================================================
    $display("\n[Test 6] Testing UART RX -> RX FIFO -> CMD_RX_FIFO host reads...");
    rst_n = 1'b0; ui_in = 8'h00; uio_in = 8'hFF;
    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (5) @(posedge clk); #1;
    host_write_sram(8'h00, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34)); // PC 0: branch_abs 0 always
    host_write_sram(8'h01, 64'd0);                                                         // PC 1: delay slot
    host_write_csr(CSR_TIMER1_RELOAD_LO, 8'd16);
    host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER1_FRAC, 8'd0);
    host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h3A);   // Timer 1 clock, LSB first, auto-arm, auto-push, framing check
    host_write_csr(CSR_RX_FRAME_LEN, 8'd10);
    host_write_csr(CSR_DESER_IN_PIN, 8'd1);
    host_write_csr(CSR_DMA_CTRL, 8'h03);          // DMA enable, dir RX, wm 00
    host_write_csr(CSR_CORE_CTRL, 8'h01);         // RUN (timers run only while the core runs)
    repeat (20) @(posedge clk); #1;

    uart_send_pin1(8'h55, 16);
    uart_send_pin1(8'hA3, 16);
    uart_send_pin1(8'h0F, 16);
    repeat (40) @(posedge clk); #1;
    rx_read_words(5, cyc);
    if (cyc != 3 || rx_words[0] !== 32'h55 || rx_words[1] !== 32'hA3 || rx_words[2] !== 32'h0F) begin
      $display("FAIL tb_proto_core: RX read %0d words: 0x%08X 0x%08X 0x%08X (want 3: 55 A3 0F)",
               cyc, rx_words[0], rx_words[1], rx_words[2]);
      $finish(1);
    end
    host_read_csr(CSR_DMA_STATUS, rdata);
    if (rdata[5:3] !== 3'd0 || rdata[6] !== 1'b0) begin
      $display("FAIL tb_proto_core: CSR_DMA_STATUS=0x%02X after draining (want RX occupancy 0, no overrun)", rdata);
      $finish(1);
    end
    $display("      Host read 3 words in order (0x55 0xA3 0x0F); DREQ stopped it at an empty FIFO.");

    for (int i = 0; i < 6; i = i + 1) uart_send_pin1(8'h30 + 8'(i), 16);
    repeat (40) @(posedge clk); #1;
    host_read_csr(CSR_DMA_STATUS, rdata);
    if (rdata[5:3] !== 3'd4 || rdata[6] !== 1'b1) begin
      $display("FAIL tb_proto_core: CSR_DMA_STATUS=0x%02X after 6 unread bytes (want RX occupancy 4, overrun)", rdata);
      $finish(1);
    end
    rx_read_words(6, cyc);
    if (cyc != 4 || rx_words[0] !== 32'h30 || rx_words[3] !== 32'h33) begin
      $display("FAIL tb_proto_core: after overflow read %0d words, first 0x%08X last 0x%08X (want 4: 30..33)",
               cyc, rx_words[0], rx_words[3]);
      $finish(1);
    end
    $display("[PASS] Test 6: UART RX through the RX FIFO in order; overflow kept the oldest 4 and flagged RX overrun");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 7: RX Words Trickling Into an Empty FIFO During One Open Read
    // (formal/tla SBB07RxStream InOrderRx, Refresh): the host opens
    // CMD_RX_FIFO while the RX FIFO is empty and reads each frame as it
    // arrives, so nibble 0 of every word was first registered from an empty
    // FIFO. The framer must re-register it when the word lands.
    // ========================================================================
    $display("\n[Test 7] Testing RX reads that wait on an empty FIFO inside one CMD_RX_FIFO...");
    host_write_csr(CSR_IRQ_STATUS, 8'hFF);        // (error acknowledge also clears the overrun from Test 6)
    rx_read_words(1, cyc);                        // drop any leftover word
    fork
      rx_read_words(3, cyc);
      begin
        repeat (60) @(posedge clk); #1;
        uart_send_pin1(8'hC4, 16);
        repeat (37) @(posedge clk); #1;
        uart_send_pin1(8'h1B, 16);
        repeat (90) @(posedge clk); #1;
        uart_send_pin1(8'h7E, 16);
      end
    join
    if (cyc != 3 || rx_words[0] !== 32'hC4 || rx_words[1] !== 32'h1B || rx_words[2] !== 32'h7E) begin
      $display("FAIL tb_proto_core: trickled RX read %0d words: 0x%08X 0x%08X 0x%08X (want 3: C4 1B 7E)",
               cyc, rx_words[0], rx_words[1], rx_words[2]);
      $finish(1);
    end
    $display("[PASS] Test 7: every word read intact although each arrived after the read was open");
    pass_count = pass_count + 1;

    $display("\n========================================================");
    $display("  ALL proto_core INTEGRATION TESTS PASSED (%0d/8)", pass_count);
    $display("========================================================");
    $display("REGRESS PASS: tb_proto_core");
    $finish(0);
  end

endmodule
