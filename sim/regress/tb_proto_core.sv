// ============================================================================
// File: sim/regress/tb_proto_core.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Description: Rigorous end-to-end regression testbench for proto_core.sv:
//              1. Run-edge bubble verification (Word 0 executed exactly once).
//              2. Branch at PC 0 (spin on empty TX FIFO) with zero delay-slot trap.
//              3. Double-buffered TX holding register with back-to-back UART streaming.
//              4. Halt (pause) and resume without losing or duplicating instructions.
//              5. Unidirectional port verification (uio_in, uio_out, uio_oe).
//              Tests 5-7: SBB-06 FIFOs (DREQ-paced TX, UART RX, trickling RX).
//              Tests 8-12: SBB-04 (glitch filter on the UART RX pin, CSR
//              defaults, microcode pin latch through pace_wait / halt /
//              reset, crossbar remap of the TX pin, SPI mode 0 master with
//              an external loopback).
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
        if (!dreq_sync[2]) begin
          w = n_words;
        end else begin
          for (b = 0; b < 8; b = b + 1)
            paced_beat(1'b0, {b[0] ? 2'b01 : 2'b00, 4'(w + 1)});
          sent = sent + 1;
        end
      end
      repeat (20) @(posedge clk); #1;
    end
  endtask

  // UART transmitter on uio_in[1] (8N1, LSB first) with an optional glitch:
  // data bit glitch_bit is inverted for glitch_len clocks from clock
  // clocks_per_bit/2 - 1 of the bit. At 16 clk/bit the SBB-01 start-bit
  // detector samples the pin about 11 clocks into each bit, so a 6-clock
  // glitch covers the sample point with margin on both sides.
  task automatic uart_send_pin1_glitch(input logic [7:0] ch, input int clocks_per_bit,
                                       input int glitch_bit, input int glitch_len);
    int i, t;
    begin
      uio_in[1] = 1'b0; repeat (clocks_per_bit) @(posedge clk);
      for (i = 0; i < 8; i = i + 1) begin
        for (t = 0; t < clocks_per_bit; t = t + 1) begin
          if (i == glitch_bit && t >= clocks_per_bit / 2 - 1 && t < clocks_per_bit / 2 - 1 + glitch_len)
            uio_in[1] = ~ch[i];
          else
            uio_in[1] = ch[i];
          @(posedge clk);
        end
      end
      uio_in[1] = 1'b1; repeat (clocks_per_bit) @(posedge clk);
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
  logic [31:0] rx_status_word;
  logic        rx_status_valid;
  int          rec17 = 0;
  logic [7:0]  st17  = 8'h00;
  logic [7:0]  tec17 = 8'd0;
  logic [7:0]  st19  = 8'h00;
  logic [7:0]  rec19 = 8'd0;

  task automatic rx_read_words(input int max_words, output int got);
    int w, b, waitc;
    logic [5:0] nib;
    logic [31:0] tmp_word;
    logic        is_stat;
    begin
      got = 0;
      rx_status_valid = 1'b0;
      @(posedge clk); #1;
      paced_beat(1'b1, 6'b000011);                        // CMD_RX_FIFO header
      for (w = 0; w < max_words + 2; w = w + 1) begin
        waitc = 0;
        while (!dreq_sync[2] && waitc < 400) begin @(posedge clk); #1; waitc = waitc + 1; end
        if (!dreq_sync[2]) begin
          w = max_words + 2;
        end else begin
          is_stat = 1'b0;
          tmp_word = 32'h0;
          for (b = 0; b < 8; b = b + 1) begin
            ui_in = {1'b1, 1'b0, 6'b000000};
            repeat (4) @(posedge clk); #1;
            nib = uo_out[5:0];
            if (b == 0) is_stat = nib[5];
            if (nib[5:4] !== {is_stat, b[0]}) begin
              $display("FAIL tb_proto_core: RX read word %0d beat %0d tag %b (want %b)", w, b, nib[5:4], {is_stat, b[0]});
              $finish(1);
            end
            tmp_word[b*4 +: 4] = nib[3:0];
            ui_in[7] = 1'b0;
            repeat (4) @(posedge clk); #1;
          end
          if (is_stat) begin
            rx_status_word  = tmp_word;
            rx_status_valid = 1'b1;
            st17 = tmp_word[31:24];
            if (st17 == 8'h10) begin
              if (rec17 > 0) rec17 = rec17 - 1;
            end else if (st17[0] || st17[1]) begin
              rec17 = rec17 + 1;
              tec17 = 8'd0;
            end
            st19 = st17;
            rec19 = 8'(rec17);
          end else begin
            if (got < 8) rx_words[got] = tmp_word;
            got = got + 1;
          end
        end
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

  // --------------------------------------------------------------------------
  // Test 12 SPI slave model and loopback: uio[4] = SCK, uio[0] = MOSI,
  // uio[6] = CS. Values are sampled at clk edges (before that edge's update).
  // The sampling edge is the one that goes to level ~(CPOL ^ CPHA).
  // --------------------------------------------------------------------------
  reg        spi_on = 1'b0, spi_loop = 1'b0;
  reg  [1:0] spi_mode_tb = 2'b00;                         // {CPOL, CPHA}
  wire       spi_edge_lvl = ~(spi_mode_tb[1] ^ spi_mode_tb[0]);
  reg        spi_prev_sck = 1'b0, spi_prev_mosi = 1'b1;
  int        spi_edges, spi_toggles, spi_cs_err;
  int        spi_since_mosi, spi_setup_min, spi_since_edge, spi_hold_min, spi_cs_since, spi_css_min;
  reg [31:0] spi_slave_bits;
  always @(posedge clk) begin
    if (spi_on) begin
      spi_since_mosi = (uio_out[0] !== spi_prev_mosi) ? 0 : spi_since_mosi + 1;
      spi_since_edge = spi_since_edge + 1;
      spi_cs_since   = (uio_oe[6] === 1'b1 && uio_out[6] === 1'b0) ? spi_cs_since + 1 : 0;
      if (uio_out[0] !== spi_prev_mosi && spi_since_edge < spi_hold_min)
        spi_hold_min = spi_since_edge;                     // MOSI hold after the sampling edge
      if (uio_out[4] !== spi_prev_sck) begin
        spi_toggles = spi_toggles + 1;
        if (spi_cs_since < spi_css_min) spi_css_min = spi_cs_since;   // CS low before each SCK edge
        if (uio_out[6] !== 1'b0 || uio_oe[6] !== 1'b1) spi_cs_err = spi_cs_err + 1;
        if (uio_out[4] === spi_edge_lvl) begin             // sampling edge
          if (spi_since_mosi < spi_setup_min) spi_setup_min = spi_since_mosi;
          spi_edges      = spi_edges + 1;
          spi_slave_bits = {spi_slave_bits[30:0], uio_out[0]};
          spi_since_edge = 0;
        end
      end
    end
    spi_prev_sck  = uio_out[4];
    spi_prev_mosi = uio_out[0];
  end
  always @(*) if (spi_loop) begin                         // pads: uio[4] reads back SCK,
    uio_in[4] = uio_out[4];                               // uio[5] (MISO) wired to MOSI
    uio_in[5] = uio_out[0];
  end


  // --------------------------------------------------------------------------
  // Test 13 helpers (SBB-02): pad 0 recorder, run-length decoder, stuffing model,
  // and a uio[0] -> uio[5] loop for Manchester RX.
  // --------------------------------------------------------------------------
  reg  pad_hist [0:32767];
  int  pad_n;
  reg  pad_rec = 1'b0, sb2_loop = 1'b0;
  always @(posedge clk) if (pad_rec && pad_n < 32768) begin pad_hist[pad_n] = uio_out[0]; pad_n = pad_n + 1; end
  always @(*) if (sb2_loop) uio_in[5] = uio_out[0];
  // Test 14: a pulse starts a frame when the pad was idle for more than a bit before it
  function automatic bit first_of_frame(input int i, input int t);
    bit ok;
    begin
      ok = 1'b1;
      for (int k = 1; k <= 2 * t; k = k + 1) if (pad_hist[i - k] !== 1'b1) ok = 1'b0;
      first_of_frame = ok;
    end
  endfunction
  reg  ir_loop = 1'b0;                                      // Test 14: uio[0] -> uio[1]
  always @(*) if (ir_loop) uio_in[1] = uio_out[0];

  reg  sb2_exp [0:255]; int sb2_exp_n;
  task automatic sb2_model(input logic [31:0] data, input int len, input int n, input bit usb);
    int i, run; logic val, b; bit started;
    begin
      sb2_exp_n = 0; run = 0; val = 1'b1; started = 1'b0;
      for (i = 0; i < len; i = i + 1) begin
        b = data[i];
        if (started && run == n) begin
          sb2_exp[sb2_exp_n] = ~val; sb2_exp_n = sb2_exp_n + 1;
          val = ~val; run = (usb || n == 1) ? 0 : 1;
        end
        sb2_exp[sb2_exp_n] = b; sb2_exp_n = sb2_exp_n + 1;
        if (usb) run = b ? run + 1 : 0; else run = (started && b == val) ? run + 1 : 1;
        val = b; started = 1'b1;
      end
      if (run == n) begin sb2_exp[sb2_exp_n] = ~val; sb2_exp_n = sb2_exp_n + 1; end
    end
  endtask

  // Run-length decode pad 0 from its first falling edge into bits of period tb
  reg  sb2_dec [0:255]; int sb2_dec_n; int sb2_runs_bad; int sb2_min_run;
  task automatic sb2_decode(input int tb, input int unit);
    int i, start, run, k, nb; logic lvl;
    begin
      sb2_dec_n = 0; sb2_runs_bad = 0; sb2_min_run = 100000; start = -1;
      for (i = 0; i < pad_n && start < 0; i = i + 1) if (pad_hist[i] === 1'b0) start = i;
      if (start >= 0) begin
        lvl = 1'b0; run = 0;
        for (i = start; i < pad_n; i = i + 1) begin
          if (pad_hist[i] === lvl) run = run + 1;
          else begin
            // the first run is one clock long: SHIFT_LOAD and Timer 0 start share a word
            if (sb2_dec_n > 0 && run % unit != 0) sb2_runs_bad = sb2_runs_bad + 1;
            if (sb2_dec_n > 0 && run < sb2_min_run) sb2_min_run = run;
            nb = (run + tb / 2) / tb;
            for (k = 0; k < nb; k = k + 1) begin sb2_dec[sb2_dec_n] = lvl; sb2_dec_n = sb2_dec_n + 1; end
            lvl = pad_hist[i]; run = 1;
          end
        end
      end
    end
  endtask

  // Common core setup for Test 13: CH0 = line coder on uio[0]; TX Timer 0; program
  // waits for a FIFO word, loads/pops it with LINE_MOD_EN/STUFF_EN as given, waits
  // for the frame to finish.
  task automatic sb2_core_setup(input int t, input int sample_pt, input logic [63:0] load_flags);
    begin
      rst_n = 1'b0; ui_in = 8'h00; uio_in = 8'hFF; sb2_loop = 1'b0; pad_rec = 1'b0;
      repeat (5) @(posedge clk);
      rst_n = 1'b1;
      repeat (5) @(posedge clk); #1;
      host_write_csr(CSR_TIMER0_RELOAD_LO, 8'(t));
      host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
      host_write_csr(CSR_TIMER0_FRAC, 8'd0);
      host_write_csr(CSR_TIMER_SAMPLE_PT, 8'(sample_pt));
      host_write_csr(CSR_TIMER1_RELOAD_LO, 8'(t));
      host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
      host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h01);     // Timer 0, LSB first
      host_write_csr(CSR_TX_FRAME_LEN, 8'd16);
      host_write_csr(CSR_RX_FRAME_LEN, 8'd16);
      host_write_csr(CSR_DMA_CTRL, 8'h03);
      host_write_csr(CSR_CH0_OUT_SRC, 8'd2);          // SBB-02 line coder
      host_write_csr(CSR_CH0_OE_SRC, 8'd4);           // fixed output
      host_write_csr(CSR_IO_CROSSBAR_CH0, 8'd0);      // pad uio[0]
      // PC0: branch_abs 0 if TX FIFO empty | PC3: SHIFT_LOAD, pop, Timer 0 (+ flags)
      // PC4: branch_abs 4 while TX frame busy | PC6: branch_abs 0
      host_write_sram(8'h00, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34));
      host_write_sram(8'h01, 64'd0);
      host_write_sram(8'h02, 64'd0);
      host_write_sram(8'h03, (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14) | load_flags);
      host_write_sram(8'h04, (64'd4 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34));
      host_write_sram(8'h05, 64'd0);
      host_write_sram(8'h06, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34));
      host_write_sram(8'h07, 64'd0);
    end
  endtask


  // --------------------------------------------------------------------------
  // Tests 16/17 helpers: CAN golden vectors, a CAN bus model (wired AND of the
  // testbench node and pad uio[0], seen on the RX pin uio[5]) and a CAN-rule
  // stuffer for testbench-built frames.
  // --------------------------------------------------------------------------
  logic gu [0:3][0:255]; logic gw [0:3][0:255]; int gnu [0:3]; int gnw [0:3];
  task automatic load_can_golden;
    int fd, r, kk, nv, kind, x1, x2, x3, x4, x5, x6, x7;
    begin
      fd = $fopen("regress/sbb02_golden.txt", "r");
      if (fd == 0) begin $display("FAIL tb_proto_core: cannot open regress/sbb02_golden.txt"); $finish(1); end
      r = $fscanf(fd, "%d", nv);
      for (int v = 0; v < 4; v = v + 1) begin
        r = $fscanf(fd, "%d %d %d %d %d %d %d %d %d %d", kind, gnu[v], gnw[v], x1, x2, x3, x4, x5, x6, x7);
        for (int i = 0; i < gnu[v]; i = i + 1) begin r = $fscanf(fd, "%d", kk); gu[v][i] = kk[0]; end
        for (int i = 0; i < gnw[v]; i = i + 1) begin r = $fscanf(fd, "%d", kk); gw[v][i] = kk[0]; end
      end
      $fclose(fd);
    end
  endtask
  logic can_bus = 1'b0, tb_can = 1'b1, tb_auto_ack = 1'b0;
  wire  tb_ack_slot = tb_auto_ack && dut.u_sbb01.u_tx_serializer.tx_frame_busy &&
                      (dut.u_sbb01.u_tx_serializer.tx_bit_cnt == 6'd9) &&
                      !dut.u_sbb01.u_tx_serializer.tx_data_phase &&
                      !dut.u_sbb01.u_tx_serializer.tx_crc_word;
  always @(*) if (can_bus) uio_in[5] = tb_can & ~tb_ack_slot & (uio_oe[0] ? uio_out[0] : 1'b1);   // open drain: OE off = recessive
  int can_ph = 0;
  logic cw [0:255]; int cwn;
  task automatic can_stuff(input int v, input int flip);   // CAN-rule stuffing of gu[v] (bit 'flip' inverted)
    int run; logic val, b;
    begin
      cwn = 0; run = 0; val = 1'b1;
      for (int i = 0; i < gnu[v]; i = i + 1) begin
        b = gu[v][i] ^ (i == flip);
        cw[cwn] = b; cwn = cwn + 1;
        if (i > 0 && b == val) run = run + 1; else run = 1;
        val = b;
        if (run == 5) begin cw[cwn] = ~b; cwn = cwn + 1; val = ~b; run = 1; end
      end
    end
  endtask
  // Testbench CAN frame builder (Test 17 F): unstuffed SOF..CRC bits of a
  // standard or extended data/remote frame into fu[0..fnu-1], CRC-15 computed
  // here (poly 0x4599, init 0). Data bytes come from 'data', first byte in
  // [63:56]; a data frame carries min(DLC, 8) bytes, a remote frame none.
  // Checked against the four Python golden frames before use.
  logic fu [0:255]; int fnu;
  task automatic fpush(input logic b);
    begin fu[fnu] = b; fnu = fnu + 1; end
  endtask
  task automatic can_build(input bit ext, input logic [28:0] id, input bit rtr, input logic [3:0] dlc, input logic [63:0] data);
    logic [14:0] crc; logic nxt; int nb;
    begin
      fnu = 0;
      fpush(1'b0);                                        // SOF
      if (!ext) begin
        for (int i = 10; i >= 0; i = i - 1) fpush(id[i]);
        fpush(rtr); fpush(1'b0); fpush(1'b0);             // RTR, IDE = 0, r0
      end else begin
        for (int i = 28; i >= 18; i = i - 1) fpush(id[i]);
        fpush(1'b1); fpush(1'b1);                         // SRR, IDE = 1
        for (int i = 17; i >= 0; i = i - 1) fpush(id[i]);
        fpush(rtr); fpush(1'b0); fpush(1'b0);             // RTR, r1, r0
      end
      for (int i = 3; i >= 0; i = i - 1) fpush(dlc[i]);
      nb = rtr ? 0 : ((dlc > 4'd8) ? 64 : 8 * int'(dlc));
      for (int i = 0; i < nb; i = i + 1) fpush(data[63 - i]);
      crc = 15'd0;
      for (int i = 0; i < fnu; i = i + 1) begin
        nxt = fu[i] ^ crc[14];
        crc = {crc[13:0], 1'b0};
        if (nxt) crc = crc ^ 15'h4599;
      end
      for (int i = 14; i >= 0; i = i - 1) fpush(crc[i]);
    end
  endtask
  task automatic can_stuff_f;                              // CAN-rule stuffing of fu
    int run; logic val, b;
    begin
      cwn = 0; run = 0; val = 1'b1;
      for (int i = 0; i < fnu; i = i + 1) begin
        b = fu[i];
        cw[cwn] = b; cwn = cwn + 1;
        if (i > 0 && b == val) run = run + 1; else run = 1;
        val = b;
        if (run == 5) begin cw[cwn] = ~b; cwn = cwn + 1; val = ~b; run = 1; end
      end
    end
  endtask
  task automatic can_build_check(input int v, input bit ext, input logic [28:0] id, input logic [3:0] dlc, input logic [63:0] data);
    begin
      can_build(ext, id, 1'b0, dlc, data);
      if (fnu != gnu[v]) begin
        $display("FAIL tb_proto_core: frame builder: golden %0d has %0d bits, builder %0d", v, gnu[v], fnu); $finish(1);
      end
      for (int i = 0; i < fnu; i = i + 1) if (fu[i] !== gu[v][i]) begin
        $display("FAIL tb_proto_core: frame builder: golden %0d bit %0d differs", v, i); $finish(1);
      end
    end
  endtask
  // Drive one bit for 16 or 17 clocks (average 16.5, against the receiver's
  // 16), sampling the bus in the middle.
  task automatic can_bit(input logic b, output logic busv);
    int len;
    begin
      len = 16 + (can_ph & 1); can_ph = can_ph + 1;
      tb_can = b;
      repeat (len / 2) @(posedge clk);
      busv = uio_in[5];
      repeat (len - len / 2) @(posedge clk);
    end
  endtask
  logic tail_bus [0:15];
  task automatic can_send(input int nbits);                // cw[0..nbits-1], then 16 recessive (tail + IFS)
    logic bv;
    begin
      for (int i = 0; i < nbits; i = i + 1) can_bit(cw[i], bv);
      for (int i = 0; i < 16; i = i + 1) begin
        can_bit(1'b1, bv);
        tail_bus[i] = bv;
      end
    end
  endtask
  // Test 17 F: one testbench-built frame through can.pasm.
  task automatic t17_frame(input bit ext, input logic [28:0] id, input bit rtr, input logic [3:0] dlc, input logic [63:0] data);
    int got, nw;
    begin
      repeat (16 * 4) @(posedge clk);
      can_build(ext, id, rtr, dlc, data);
      can_stuff_f();
      can_send(cwn);
      rx_read_words(8, got);
      nw = (fnu + 31) / 32;
      if (rx_status_valid !== 1'b1 || st17 !== 8'h10 || tail_bus[1] !== 1'b0 || got < nw || rec17 != 0) begin
        $display("FAIL tb_proto_core: CAN %s ID 0x%0h RTR=%0d DLC=%0d: status word %b 0x%02X (want 0x10), ACK %b (want 0), %0d words (want >= %0d), REC %0d",
                 ext ? "ext" : "std", id, rtr, dlc, rx_status_valid, st17, tail_bus[1], got, nw, rec17);
        $finish(1);
      end
      for (int b = 0; b < fnu; b = b + 1) if (rx_words[b / 32][b % 32] !== fu[b]) begin
        $display("FAIL tb_proto_core: CAN %s ID 0x%0h RTR=%0d DLC=%0d: RX bit %0d of %0d mismatch",
                 ext ? "ext" : "std", id, rtr, dlc, b, fnu);
        $finish(1);
      end
      $display("      F: %s ID 0x%08h RTR=%0d DLC=%2d: %3d bits (%3d on the wire), %0d RX words, FRAME_OK, ACK driven",
               ext ? "ext" : "std", id, rtr, dlc, fnu, cwn, got);
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);
    end
  endtask
  // Test 19 helpers: frame with a given tail (bit i of 'tail' after the CRC
  // sequence, LSB first), bus recorded per tail bit; Timer 1 arm-to-sample delay.
  logic tbus [0:31];
  task automatic can_send_t(input int nbits, input logic [31:0] tail, input int ntail);
    logic bv;
    begin
      for (int i = 0; i < nbits; i = i + 1) can_bit(cw[i], bv);
      for (int i = 0; i < ntail; i = i + 1) begin
        can_bit(tail[i], bv);
        tbus[i] = bv;
      end
    end
  endtask
  int t19_cnt = 0, t19_arm = -1, t19_delay = -1;
  always @(posedge clk) begin
    t19_cnt = t19_cnt + 1;
    if (dut.sbb02_sof_sync === 1'b1) t19_arm = t19_cnt;
    else if (t19_arm >= 0 && dut.u_sbb02.u_rx_decode.s_pre === 1'b1) begin t19_delay = t19_cnt - t19_arm; t19_arm = -1; end
  end
  function automatic int domrun(input int from, input int to);
    int run, mx;
    begin
      run = 0; mx = 0;
      for (int i = from; i <= to; i = i + 1) begin
        if (tbus[i] === 1'b0) begin run = run + 1; if (run > mx) mx = run; end else run = 0;
      end
      domrun = mx;
    end
  endfunction

  // Test 18 helpers: the core transmits the golden extended frame (CRC
  // appended by hardware) onto the wired-AND bus via can.pasm; the testbench
  // can force one recessive data bit dominant (bit error) and counts the cycles
  // the microcode engine drives the bus during active error flags.
  logic [31:0] t18w [0:4];
  int tec18_val = 0;
  logic is_passive18 = 1'b0;
  logic is_busoff18 = 1'b0;
  logic t18_busoff_queued = 1'b0;
  int t18_drv = 0;
  reg tx_busy_d = 1'b0;
  always @(posedge clk) tx_busy_d <= dut.u_sbb01.u_tx_serializer.tx_frame_busy;
  always @(posedge clk) if (can_bus && dut.uio_oe[0] === 1'b1 && dut.uio_out[0] === 1'b0 && !tx_busy_d) t18_drv = t18_drv + 1;
  int t18_pad_low = 0;
  always @(posedge clk) if (can_bus && uio_out[0] === 1'b0) t18_pad_low = t18_pad_low + 1;

  task automatic t18_frame(input int inj, output logic [7:0] st, output logic [7:0] tec);
    logic prev;
    logic [7:0] raw_st;
    int got_dummy, wait_st;
    begin
      t18_drv = 0; t18_pad_low = 0;
      if (is_busoff18) begin
        if (!t18_busoff_queued) begin
          for (int w = 0; w < 4; w = w + 1) host_stream_tx_word(t18w[w]);
          t18_busoff_queued = 1'b1;
        end
        repeat (16 * 20) @(posedge clk);
        st  = 8'h80;
        tec = 8'hFF;
      end else begin
        if (!t18_busoff_queued) begin
          for (int w = 0; w < 4; w = w + 1) host_stream_tx_word(t18w[w]);
        end else begin
          t18_busoff_queued = 1'b0;
        end
        while (dut.tx_fifo_full === 1'b1) @(posedge clk);
        host_stream_tx_word(t18w[4]);
        if (inj) begin
          while (dut.u_sbb01.u_tx_serializer.tx_frame_busy !== 1'b1) @(posedge clk);
          repeat (16 * 50) @(posedge clk);
          prev = uio_out[0]; @(posedge clk);
          while (!(prev === 1'b0 && uio_out[0] === 1'b1)) begin prev = uio_out[0]; @(posedge clk); end
          repeat (2) @(posedge clk);
          tb_can = 1'b0; repeat (14) @(posedge clk); tb_can = 1'b1;
        end
        wait_st = 0;
        while (dut.rx_fifo_empty === 1'b1 && wait_st < 10000) begin
          @(posedge clk);
          wait_st = wait_st + 1;
        end
        if (dut.rx_fifo_empty === 1'b1) begin
          $display("FAIL tb_proto_core: t18_frame timeout waiting for Layer 1 RX status word");
          $finish(1);
        end
        rx_read_words(1, got_dummy);
        if (!rx_status_valid) begin
          $display("FAIL tb_proto_core: t18_frame did not receive tagged status word");
          $finish(1);
        end
        raw_st = rx_status_word[31:24];
        if (raw_st == 8'h08) begin
          // ACK_ERR: ISO 11898-1 §10.9.1 rule 3 exception 1: no TEC increment when error-passive
          if (!is_passive18) tec18_val = tec18_val + 8;
          if (tec18_val >= 128) is_passive18 = 1'b1;
        end else if (raw_st == 8'h20) begin
          // BIT_ERR: TEC += 8
          tec18_val = tec18_val + 8;
          if (tec18_val >= 128) is_passive18 = 1'b1;
          if (tec18_val >= 256) is_busoff18  = 1'b1;
        end else if (raw_st == 8'h10) begin
          // FRAME_OK: TEC -= 1 if > 0
          if (tec18_val > 0) tec18_val = tec18_val - 1;
          if (tec18_val < 128) is_passive18 = 1'b0;
        end
        host_write_csr(CSR_COND_PIN_SEL, 8'h20 | ({7'd0, is_busoff18} << 7) | ({7'd0, is_passive18} << 6));
        tec = (tec18_val > 255) ? 8'hFF : tec18_val[7:0];
        st  = {is_busoff18, is_passive18, raw_st[5:0]};
        repeat (16 * 8) @(posedge clk); #1;
        host_write_csr(CSR_IRQ_STATUS, 8'h1F);
      end
    end
  endtask

  // Test 18 H: transmit any Standard/Extended Data/Remote frame (0..8, >8 DLC)
  // via can.pasm (hardware appends CRC-15 + 10-bit tail) and verify wire bits & status.
  task automatic t18_tx_frame(input bit ext, input logic [28:0] id, input bit rtr, input logic [3:0] dlc, input logic [63:0] data);
    logic [31:0] txw [0:3];
    int n_host_bits, nw, nb18h, got18h, wait18h;
    begin
      can_build(ext, id, rtr, dlc, data);
      can_stuff_f();
      n_host_bits = fnu - 15; // Host supplies SOF..data; hardware chains 15-bit CRC + 10-bit tail
      nw = (n_host_bits + 31) / 32;
      for (int w = 0; w < 4; w = w + 1) begin
        txw[w] = 32'hFFFF_FFFF;
        for (int b = 0; b < 32; b = b + 1) begin
          if (w * 32 + b < n_host_bits) txw[w][b] = fu[w * 32 + b];
        end
      end
      pad_n = 0; pad_rec = 1'b1; tb_auto_ack = 1'b1;
      for (int w = 0; w < nw; w = w + 1) host_stream_tx_word(txw[w]);
      wait18h = 0;
      while (dut.rx_fifo_empty === 1'b1 && wait18h < 15000) begin
        @(posedge clk);
        wait18h = wait18h + 1;
      end
      pad_rec = 1'b0; tb_auto_ack = 1'b0;
      rx_read_words(1, got18h);
      sb2_decode(16, 1);
      nb18h = 0;
      for (int i = 0; i < cwn && i < sb2_dec_n; i = i + 1) begin
        if (sb2_dec[i] !== cw[i]) nb18h = nb18h + 1;
      end
      if (!rx_status_valid || rx_status_word[31:24] !== 8'h10 || nb18h != 0 || sb2_dec_n < cwn - 6 || sb2_dec_n > cwn) begin
        $display("FAIL tb_proto_core: TX %s ID 0x%0h RTR=%0d DLC=%0d: status=%b 0x%02X, decoded=%0d (want %0d), mismatches=%0d",
                 ext ? "ext" : "std", id, rtr, dlc, rx_status_valid, rx_status_word[31:24], sb2_dec_n, cwn, nb18h);
        $finish(1);
      end
      repeat (16 * 8) @(posedge clk); #1;
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);
      $display("      H: TX %s ID 0x%08h RTR=%0d DLC=%2d: %3d host bits (%0d FIFO words) + CRC-15 -> %3d wire bits, FRAME_OK",
               ext ? "ext" : "std", id, rtr, dlc, n_host_bits, nw, cwn);
    end
  endtask

  // --------------------------------------------------------------------------
  // Test 20 helpers (SBB-02 RX sync-word detector): Manchester frames driven on
  // uio_in[5] (IEEE: 1 = low then high), a CRC-16/CCITT-FALSE bit model and a
  // record of the freerunning timestamp at the last pattern bit's mid edge.
  // --------------------------------------------------------------------------
  logic m20 [0:511]; int m20_n;
  logic [31:0] ts20_edge;                                  // dut freerun count at the last pattern bit's mid edge
  int   m20_mark;                                          // index of the last pattern bit (-1: none)
  task automatic m20_add(input logic b); begin m20[m20_n] = b; m20_n = m20_n + 1; end endtask
  task automatic m20_send(input int t);
    begin
      for (int i = 0; i < m20_n; i = i + 1) begin
        uio_in[5] = ~m20[i]; repeat (t / 2) @(posedge clk);
        uio_in[5] =  m20[i];
        if (i == m20_mark) ts20_edge = dut.freerun_timestamp;
        repeat (t / 2) @(posedge clk);
      end
      uio_in[5] = 1'b1;
      repeat (6 * t) @(posedge clk); #1;                   // carrier off: decoder loses sync
    end
  endtask
  // payload (LSB first) + CRC-16 (poly 0x1021, seed 0xFFFF, register MSB first)
  task automatic m20_payload(input logic [31:0] d);
    logic [15:0] c; logic fb;
    begin
      c = 16'hFFFF;
      for (int i = 0; i < 32; i = i + 1) begin
        m20_add(d[i]);
        fb = c[15] ^ d[i]; c = {c[14:0], 1'b0}; if (fb) c = c ^ 16'h1021;
      end
      for (int i = 15; i >= 0; i = i - 1) m20_add(c[i]);
    end
  endtask
  // wire bits [from, from+16) as an LSB-first 16-bit RX word
  function automatic logic [31:0] m20_word(input int from);
    logic [31:0] w;
    begin
      w = 32'h0;
      for (int i = 0; i < 16; i = i + 1) w[i] = m20[from + i];
      m20_word = w;
    end
  endfunction
  // does any L-bit window of the frame (bits [0, upto)) equal the pattern?
  function automatic bit m20_has(input logic [15:0] pat, input int len, input int upto);
    logic [15:0] win;
    bit found;
    begin
      win = 16'h0;
      found = 1'b0;
      for (int i = 0; i < upto; i = i + 1) begin
        win = {win[14:0], m20[i]};
        if (i >= len - 1 && ((win ^ pat) & (16'hFFFF >> (16 - len))) == 16'h0) found = 1'b1;
      end
      m20_has = found;
    end
  endfunction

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

    // ========================================================================
    // Test 8: SBB-04 Glitch Filter on the UART RX Pin
    // A 6-clock inverted pulse in the middle of a '1' data bit corrupts the
    // byte when the filter is bypassed and is removed by the 8-cycle filter
    // (with 3-stage synchronizers: 11 cycles input latency, 16 clk/bit).
    // ========================================================================
    $display("\n[Test 8] Testing the SBB-04 glitch filter on the UART RX pin...");
    host_write_csr(CSR_IRQ_STATUS, 8'hFF);
    rx_read_words(4, cyc);                        // drain
    uart_send_pin1_glitch(8'hF0, 16, 5, 6);
    repeat (40) @(posedge clk); #1;
    rx_read_words(2, cyc);
    if (cyc != 1 || rx_words[0][7:0] === 8'hF0) begin
      $display("FAIL tb_proto_core: unfiltered glitch read %0d words 0x%08X (want 1, corrupted)", cyc, rx_words[0]);
      $finish(1);
    end
    host_write_csr(CSR_IO_SYNC_STAGES, 8'h01);
    host_write_csr(CSR_IO_GLITCH_CFG, 8'h03);
    repeat (20) @(posedge clk); #1;
    uart_send_pin1_glitch(8'hF0, 16, 5, 6);
    uart_send_pin1_glitch(8'h3C, 16, 7, 6);
    repeat (40) @(posedge clk); #1;
    rx_read_words(3, cyc);
    if (cyc != 2 || rx_words[0] !== 32'hF0 || rx_words[1] !== 32'h3C) begin
      $display("FAIL tb_proto_core: filtered RX read %0d words 0x%08X 0x%08X (want F0 3C)", cyc, rx_words[0], rx_words[1]);
      $finish(1);
    end
    host_write_csr(CSR_IO_SYNC_STAGES, 8'h00);
    host_write_csr(CSR_IO_GLITCH_CFG, 8'h00);
    $display("[PASS] Test 8: 6-clock glitch corrupts the byte unfiltered, removed by the 8-cycle filter");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 9: SBB-04 CSR Reset Defaults and Readback
    // ========================================================================
    $display("\n[Test 9] Testing SBB-04 CSR defaults and readback...");
    rst_n = 1'b0; ui_in = 8'h00; uio_in = 8'hFF;
    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (5) @(posedge clk); #1;
    begin : t9
      logic [7:0] want [0:15];
      int a;
      want[0] = 8'd1; want[1] = 8'd4;             // CH0: TX serializer, fixed output
      want[2] = 8'd0; want[3] = 8'd1;             // CH1-3: pin latch, fixed input
      want[4] = 8'd0; want[5] = 8'd1;
      want[6] = 8'd0; want[7] = 8'd1;
      want[8] = 8'd0; want[9] = 8'd1; want[10] = 8'd2; want[11] = 8'd3;   // crossbar identity
      want[12] = 8'd0; want[13] = 8'd0; want[14] = 8'd0;                  // 2-stage, bypass, arbitration off
      want[15] = 8'd0;                                                      // SPI mode 0
      for (a = 0; a < 16; a = a + 1) begin
        host_read_csr(7'(8'h30 + a), rdata);
        if (rdata !== want[a]) begin
          $display("FAIL tb_proto_core: CSR 0x%02X reset value 0x%02X, want 0x%02X", 8'h30 + a, rdata, want[a]);
          $finish(1);
        end
      end
    end
    host_write_csr(CSR_CH2_OE_SRC, 8'hFD);        // 3-bit field
    host_read_csr(CSR_CH2_OE_SRC, rdata);
    if (rdata !== 8'h05) begin $display("FAIL tb_proto_core: CH2_OE_SRC readback 0x%02X", rdata); $finish(1); end
    host_write_csr(CSR_IO_ARB_CTRL, 8'hFF);
    host_read_csr(CSR_IO_ARB_CTRL, rdata);
    if (rdata !== 8'h0F) begin $display("FAIL tb_proto_core: IO_ARB_CTRL readback 0x%02X", rdata); $finish(1); end
    host_write_csr(CSR_IO_SPI_MODE, 8'hFF);
    host_read_csr(CSR_IO_SPI_MODE, rdata);
    if (rdata !== 8'h03) begin $display("FAIL tb_proto_core: IO_SPI_MODE readback 0x%02X", rdata); $finish(1); end
    host_write_csr(CSR_CH2_OE_SRC, 8'h01);
    host_write_csr(CSR_IO_ARB_CTRL, 8'h00);
    host_write_csr(CSR_IO_SPI_MODE, 8'h00);
    if (uio_oe !== 8'h01 || uio_out[0] !== 1'b1) begin
      $display("FAIL tb_proto_core: default pads uio_oe=0x%02X uio_out[0]=%b", uio_oe, uio_out[0]);
      $finish(1);
    end
    $display("[PASS] Test 9: SBB-04 CSR defaults (uio[0] = TX, driven) and 3-bit OE / arbitration / SPI mode readback");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 10: Microcode Pin Latch Through pace_wait, Halt and Core Reset
    // CH1 = pin latch push-pull on uio[6]; CH2 = pin latch open-drain on uio[7].
    // PC0 drives CH1 high and CH2 low and starts Timer 0; PC1 waits for Timer 0
    // (masked meanwhile) and then drives CH1 low and releases CH2.
    // ========================================================================
    $display("\n[Test 10] Testing microcode pin commands through the crossbar...");
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd40);
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
    host_write_csr(CSR_TIMER0_FRAC, 8'd0);
    host_write_csr(CSR_CH1_OUT_SRC, 8'd0);
    host_write_csr(CSR_CH1_OE_SRC, 8'd0);          // pin latch
    host_write_csr(CSR_IO_CROSSBAR_CH1, 8'd6);
    host_write_csr(CSR_CH2_OUT_SRC, 8'd0);
    host_write_csr(CSR_CH2_OE_SRC, 8'd3);          // open drain
    host_write_csr(CSR_IO_CROSSBAR_CH2, 8'd7);
    host_write_sram(8'h00, (64'd1 << (PIN_OUT_LSB + 1)) | (64'd1 << (PIN_OE_LSB + 1)) |  // CH1 drive 1
                           (64'd1 << (PIN_OE_LSB + 2)) |                                    // CH2 drive 0
                           (64'd1 << TIMER_START_BIT) | (64'd1 << TIMER_MODE_LSB));        // Timer 0 periodic
    host_write_sram(8'h01, (64'd1 << PACE_WAIT_BIT) |
                           (64'd1 << (PIN_OE_LSB + 1)) |                                    // CH1 drive 0
                           (64'd1 << (PIN_OUT_LSB + 2)));                                   // CH2 release
    host_write_sram(8'h02, (64'd2 << 56) | (64'd2 << 54) | (64'd2 << 38));                 // PC2: branch_abs 2 always
    host_write_sram(8'h03, 64'd0);
    if (uio_oe[7:6] !== 2'b00) begin $display("FAIL tb_proto_core: pins driven before RUN"); $finish(1); end
    host_write_csr(CSR_CORE_CTRL, 8'h01);          // RUN
    repeat (6) @(posedge clk); #1;
    if (uio_oe[7:6] !== 2'b11 || uio_out[6] !== 1'b1 || uio_out[7] !== 1'b0) begin
      $display("FAIL tb_proto_core: after PC0 uio_oe[7:6]=%b uio_out[7:6]=%b (want 11, 01)", uio_oe[7:6], uio_out[7:6]);
      $finish(1);
    end
    repeat (20) @(posedge clk); #1;                 // PC1 is waiting on Timer 0: masked, pins held
    if (uio_oe[7:6] !== 2'b11 || uio_out[6] !== 1'b1) begin
      $display("FAIL tb_proto_core: pins not held during pace_wait (oe %b out %b)", uio_oe[7:6], uio_out[7:6]);
      $finish(1);
    end
    repeat (60) @(posedge clk); #1;
    if (uio_oe[7:6] !== 2'b01 || uio_out[6] !== 1'b0) begin
      $display("FAIL tb_proto_core: after PC1 uio_oe[7:6]=%b uio_out[6]=%b (want 01, 0)", uio_oe[7:6], uio_out[6]);
      $finish(1);
    end
    host_write_csr(CSR_CORE_CTRL, 8'h00);          // HALT: words masked, pins held
    repeat (20) @(posedge clk); #1;
    if (uio_oe[7:6] !== 2'b01 || uio_out[6] !== 1'b0) begin
      $display("FAIL tb_proto_core: pins not held while halted"); $finish(1);
    end
    host_write_csr(CSR_CORE_CTRL, 8'h04);          // core reset: pin latch released
    host_write_csr(CSR_CORE_CTRL, 8'h00);
    repeat (5) @(posedge clk); #1;
    if (uio_oe !== 8'h01) begin $display("FAIL tb_proto_core: core reset left uio_oe=0x%02X", uio_oe); $finish(1); end
    $display("[PASS] Test 10: pin commands held through pace_wait and halt, open drain, released by core reset");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 11: Crossbar Remap of the TX Pin
    // ========================================================================
    $display("\n[Test 11] Testing a crossbar remap of the UART TX channel...");
    host_write_csr(CSR_IO_CROSSBAR_CH0, 8'd3);
    repeat (3) @(posedge clk); #1;
    if (uio_oe !== 8'h08 || uio_out[3] !== 1'b1) begin
      $display("FAIL tb_proto_core: TX remap uio_oe=0x%02X uio_out[3]=%b (want 0x08, idle 1)", uio_oe, uio_out[3]);
      $finish(1);
    end
    host_write_csr(CSR_IO_CROSSBAR_CH0, 8'd0);
    host_write_csr(CSR_CH1_OE_SRC, 8'd1);
    host_write_csr(CSR_CH2_OE_SRC, 8'd1);
    host_write_csr(CSR_IO_CROSSBAR_CH1, 8'd1);
    host_write_csr(CSR_IO_CROSSBAR_CH2, 8'd2);
    repeat (3) @(posedge clk); #1;
    if (uio_oe !== 8'h01) begin $display("FAIL tb_proto_core: restore uio_oe=0x%02X", uio_oe); $finish(1); end
    $display("[PASS] Test 11: TX channel remapped to uio[3] and back");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 12: SPI Master in Modes 0-3 Through the Crossbar, External Loopback
    // CH0 = MOSI (TX serializer, Timer 0, MSB first, 8 bits) on uio[0];
    // CH1 = SCK (OUT_SRC 101, CSR_IO_SPI_MODE) on uio[4]; CH2 = CS (pin latch)
    // on uio[6]. The tb wires MOSI to uio[5] (MISO); the RX deserializer is
    // clocked by the SCK pad (external clock, on the mode's sampling edge) and
    // samples uio[5]. A tb slave checks, per mode: the bits at each sampling
    // edge, 16 sampling edges and 32 SCK transitions for two bytes, all with
    // CS low (asserted a word before SHIFT_LOAD, since with CPHA = 1 the first
    // SCK edge comes with SHIFT_LOAD), MOSI setup and hold of at least 6 clocks (half bit = 8) around
    // each sampling edge, and the idle level CPOL. Odd modes run with 3-stage
    // synchronizers and the 4-cycle filter: SCK and MISO share the input
    // path, so the capture does not depend on the latency.
    // ========================================================================
    $display("\n[Test 12] Testing an SPI master in modes 0-3 with the SPI clock source...");
    for (int mode = 0; mode < 4; mode = mode + 1) begin
      logic [7:0] b0, b1;
      b0 = (mode == 0) ? 8'hA5 : (mode == 1) ? 8'h5A : (mode == 2) ? 8'h96 : 8'h81;
      b1 = (mode == 0) ? 8'h3C : (mode == 1) ? 8'hC3 : (mode == 2) ? 8'h0F : 8'h7E;
      rst_n = 1'b0; ui_in = 8'h00; uio_in = 8'hFF; spi_on = 1'b0; spi_loop = 1'b0;
      repeat (5) @(posedge clk);
      rst_n = 1'b1;
      repeat (5) @(posedge clk); #1;
      spi_loop = 1'b1;
      spi_mode_tb = 2'(mode);
      host_write_csr(CSR_IO_SPI_MODE, 8'(mode));
      if (mode[0]) begin
        host_write_csr(CSR_IO_SYNC_STAGES, 8'd1);
        host_write_csr(CSR_IO_GLITCH_CFG, 8'd2);      // latency 3 + 4 = 7 cycles
      end
      host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd16);
      host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
      host_write_csr(CSR_TIMER0_FRAC, 8'd0);
      host_write_csr(CSR_TIMER_SAMPLE_PT, 8'd8);      // slave samples mid-bit
      host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h05);     // Timer 0, MSB first
      host_write_csr(CSR_TX_FRAME_LEN, 8'd8);
      host_write_csr(CSR_RX_FRAME_LEN, 8'd8);
      host_write_csr(CSR_DESER_IN_PIN, 8'd5);
      host_write_csr(CSR_DMA_CTRL, 8'h03);            // DMA enable, dir RX
      host_write_csr(CSR_CH1_OUT_SRC, 8'd5);          // SPI clock
      host_write_csr(CSR_CH1_OE_SRC, 8'd4);           // fixed output
      host_write_csr(CSR_IO_CROSSBAR_CH1, 8'd4);
      host_write_csr(CSR_CH2_OUT_SRC, 8'd0);          // CS: pin latch
      host_write_csr(CSR_CH2_OE_SRC, 8'd0);
      host_write_csr(CSR_IO_CROSSBAR_CH2, 8'd6);
      // PC0: branch_abs 0 if TX FIFO empty | PC2: CS low (a word ahead of the first SCK edge)
      // PC3: SHIFT_LOAD, pop, Timer 0 periodic | PC4: branch_abs 4 while TX frame busy
      // PC6: CS released, branch_abs 0
      host_write_sram(8'h00, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34));
      host_write_sram(8'h01, 64'd0);
      host_write_sram(8'h02, (64'd1 << (PIN_OE_LSB + 2)));
      host_write_sram(8'h03, (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14));
      host_write_sram(8'h04, (64'd4 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34));
      host_write_sram(8'h05, 64'd0);
      host_write_sram(8'h06, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34) |
                             (64'd1 << (PIN_OUT_LSB + 2)));
      host_write_sram(8'h07, 64'd0);
      repeat (20) @(posedge clk); #1;                 // SCK pad settled at CPOL before the RX clock is armed
      host_write_csr(CSR_SHIFT_CLK_PIN, (mode == 1 || mode == 2) ? 8'h0C : 8'h04);  // uio[4], sampling edge
      host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h17);     // external clock, MSB first, auto-push
      spi_edges = 0; spi_toggles = 0; spi_cs_err = 0; spi_slave_bits = 32'h0;
      spi_since_mosi = 0; spi_setup_min = 1000; spi_since_edge = 1000; spi_hold_min = 1000;
      spi_cs_since = 0; spi_css_min = 1000;
      spi_on = 1'b1;
      host_write_csr(CSR_CORE_CTRL, 8'h01);           // RUN
      repeat (10) @(posedge clk); #1;
      if (uio_oe !== 8'h11 || uio_out[4] !== mode[1]) begin
        $display("FAIL tb_proto_core: SPI mode %0d idle uio_oe=0x%02X SCK=%b (want 0x11, SCK = CPOL)", mode, uio_oe, uio_out[4]);
        $finish(1);
      end
      host_stream_tx_word({b0, 24'h0});
      host_stream_tx_word({b1, 24'h0});
      repeat (500) @(posedge clk); #1;
      rx_read_words(3, cyc);
      if (cyc != 2 || rx_words[0] !== {24'h0, b0} || rx_words[1] !== {24'h0, b1}) begin
        $display("FAIL tb_proto_core: SPI mode %0d read %0d words 0x%08X 0x%08X (want %02X %02X)",
                 mode, cyc, rx_words[0], rx_words[1], b0, b1);
        $finish(1);
      end
      if (spi_slave_bits[15:0] !== {b0, b1} || spi_edges != 16 || spi_toggles != 32 || spi_cs_err != 0 ||
          spi_setup_min < 6 || spi_hold_min < 6 || spi_css_min < 2 || uio_out[4] !== mode[1] || uio_oe[6] !== 1'b0) begin
        $display("FAIL tb_proto_core: SPI mode %0d slave saw 0x%04X, %0d sampling edges (want 16), %0d SCK transitions (want 32), %0d without CS, setup %0d hold %0d clk (want >= 6), CS lead %0d (want >= 2), SCK=%b CS oe=%b",
                 mode, spi_slave_bits[15:0], spi_edges, spi_toggles, spi_cs_err, spi_setup_min, spi_hold_min, spi_css_min, uio_out[4], uio_oe[6]);
        $finish(1);
      end
      $display("      Mode %0d: slave and RX FIFO saw %02X %02X; setup %0d / hold %0d clk around the sampling edges; CS low %0d clk before the first SCK edge.",
               mode, b0, b1, spi_setup_min, spi_hold_min, spi_css_min - 1);
      spi_on = 1'b0;
      host_write_csr(CSR_CORE_CTRL, 8'h00);
    end
    spi_loop = 1'b0; uio_in = 8'hFF;
    $display("[PASS] Test 12: SPI modes 0-3: 16 sampling edges and 32 SCK transitions per 2 bytes, only inside CS, setup/hold >= 6 clk");
    pass_count = pass_count + 1;


    // ========================================================================
    // Test 13: SBB-02 line coding and bit stuffing through the full core
    //   A: CAN rule (N=5) TX stuffing on the pad: stuff bits appear, data bits
    //      keep their order (run-length decoded pad waveform vs model)
    //   B: Manchester TX (real Timer 0, sample point T/2-1) looped to the RX
    //      decoder on uio[5]: symmetric half bits, word arrives in the RX FIFO
    //   C: Manchester + destuff with an unstuffed sender: stuff violation sets
    //      the sticky flag (CSR_CORE_STATUS error bit) and the ack clears it
    // ========================================================================
    $display("\n[Test 13] Testing SBB-02 line coding and stuffing through the core...");
    begin
      logic [7:0] st;
      logic [31:0] d13;
      int t13, nb, endbits;

      // ---- A: CAN stuffing --------------------------------------------------
      t13 = 16; d13 = 32'h0000_FFF0;
      sb2_core_setup(t13, 7, (64'd1 << 42));           // STUFF_EN
      host_write_csr(CSR_STUFFER_CONFIG, 8'h15);       // enable, N = 5, CAN rule
      pad_n = 0; pad_rec = 1'b1;
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      host_stream_tx_word(d13);
      repeat (16 * 40) @(posedge clk); #1;
      pad_rec = 1'b0;
      sb2_model(d13, 16, 5, 1'b0);
      sb2_decode(t13, 1);
      endbits = 0; while (endbits < sb2_exp_n && sb2_exp[sb2_exp_n - 1 - endbits] === sb2_exp[sb2_exp_n - 1]) begin
        endbits = endbits + 1; end
      nb = sb2_exp_n - endbits;                        // bits before the final run (merges with idle)
      if (sb2_dec_n != nb) begin
        $display("FAIL tb_proto_core: CAN stuffing decoded %0d bits, model %0d (before final run)", sb2_dec_n, nb);
        $finish(1);
      end
      for (int i = 0; i < nb; i = i + 1)
        if (sb2_dec[i] !== sb2_exp[i]) begin
          $display("FAIL tb_proto_core: CAN stuffed bit %0d on the pad is %b, model %b", i, sb2_dec[i], sb2_exp[i]);
          $finish(1);
        end
      if (sb2_exp_n <= 16) begin $display("FAIL tb_proto_core: model produced no stuff bits"); $finish(1); end
      $display("      CAN N=5: %0d data bits -> %0d bits on the wire, order intact.", 16, sb2_exp_n);
      host_write_csr(CSR_CORE_CTRL, 8'h00);

      // ---- B: Manchester loopback -----------------------------------------
      t13 = 16; d13 = 32'h0000_C3A5;                   // first bit 1: wire starts low-to-high
      sb2_core_setup(t13, 7, (64'd1 << 43));           // LINE_MOD_EN
      host_write_csr(CSR_LINE_MOD_CONFIG, 8'h02);      // Manchester, IEEE polarity
      host_write_csr(CSR_DESER_IN_PIN, 8'd5);
      host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h12);      // auto-push, LSB first, self-clocked in Manchester mode
      sb2_loop = 1'b1;
      pad_n = 0; pad_rec = 1'b1;
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      host_stream_tx_word(d13);
      repeat (16 * 40) @(posedge clk); #1;
      pad_rec = 1'b0;
      sb2_decode(t13 / 2, t13 / 2);
      if (sb2_runs_bad != 0 || sb2_min_run != t13 / 2) begin
        $display("FAIL tb_proto_core: Manchester half bits not symmetric: %0d runs off the T/2 grid, shortest run %0d (want %0d)",
                 sb2_runs_bad, sb2_min_run, t13 / 2);
        $finish(1);
      end
      rx_read_words(3, cyc);
      if (cyc != 1 || rx_words[0] !== {16'h0, d13[15:0]}) begin
        $display("FAIL tb_proto_core: Manchester loopback read %0d words, 0x%08X (want 1 word 0x%08X)", cyc, rx_words[0], d13);
        $finish(1);
      end
      $display("      Manchester T=%0d: half bits exactly %0d clk, RX FIFO word 0x%04X.", t13, t13 / 2, rx_words[0][15:0]);
      host_write_csr(CSR_CORE_CTRL, 8'h00);

      // ---- C: violation -> sticky flag ---------------------------------------
      d13 = 32'h0000_FF01;                             // eight ones in a row, sender does not stuff
      sb2_core_setup(t13, 7, (64'd1 << 43));           // LINE_MOD_EN only (no STUFF_EN)
      host_write_csr(CSR_LINE_MOD_CONFIG, 8'h02);
      host_write_csr(CSR_STUFFER_CONFIG, 8'h14);       // RX destuffs with N = 4
      host_write_csr(CSR_DESER_IN_PIN, 8'd5);
      host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h12);
      sb2_loop = 1'b1;
      host_read_csr(CSR_CORE_STATUS, st);
      if (st[2] !== 1'b0) begin $display("FAIL tb_proto_core: error bit set before the violation (0x%02X)", st); $finish(1); end
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      host_stream_tx_word(d13);
      repeat (16 * 40) @(posedge clk); #1;
      if (dut.stuff_err !== 1'b1) begin $display("FAIL tb_proto_core: stuff_err not set by a run of eight with N=4"); $finish(1); end
      host_read_csr(CSR_CORE_STATUS, st);
      if (st[2] !== 1'b1) begin $display("FAIL tb_proto_core: CSR_CORE_STATUS error bit not set (0x%02X)", st); $finish(1); end
      host_write_csr(CSR_IRQ_STATUS, 8'h08);           // acknowledge: clears the sticky flag
      repeat (8) @(posedge clk); #1;
      if (dut.stuff_err !== 1'b0) begin $display("FAIL tb_proto_core: stuff_err not cleared by the acknowledge"); $finish(1); end
      $display("      Violation flagged (STATUS error bit set) and cleared by the ack.");
      host_write_csr(CSR_CORE_CTRL, 8'h00);
      sb2_loop = 1'b0; pad_rec = 1'b0; uio_in = 8'hFF;
    end
    $display("[PASS] Test 13: SBB-02 stuffing, Manchester loopback, violation flag");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 14: IrDA SIR (3/16 pulses) through the full core
    //   SBB-02 line coder mode 11 drives active-low 3/16-bit pulses on uio[0]
    //   (one per 0 bit, real Timer 0 sample point); the pad is looped to the UART
    //   RX pin uio[1] (start-edge auto-arm on Timer 1, 8N1 framing check), whose
    //   pulse decoder turns the pulses back into bytes in the RX FIFO.
    // ========================================================================
    $display("\n[Test 14] Testing IrDA SIR pulses (TX) and pulse decode (UART RX) through the core...");
    begin
      int t14, p14, runs, short_bad, zeros;
      logic [7:0] bytes14 [0:2];
      t14 = 32; p14 = 6;                               // 3/16 of 32 clocks
      bytes14[0] = 8'h41; bytes14[1] = 8'h00; bytes14[2] = 8'hA5;
      sb2_core_setup(t14, t14 - 1 - p14, (64'd1 << 43));   // LINE_MOD_EN on the load word
      host_write_csr(CSR_TX_FRAME_LEN, 8'd10);
      host_write_csr(CSR_LINE_MOD_CONFIG, 8'h07);      // IrDA, TX pulses active low (loops straight to RX)
      host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h3A);      // Timer 1, LSB first, auto-arm, auto-push, framing check
      host_write_csr(CSR_RX_FRAME_LEN, 8'd10);
      host_write_csr(CSR_DESER_IN_PIN, 8'd1);
      repeat (4) @(posedge clk); #1;
      if (uio_out[0] !== 1'b1) begin $display("FAIL tb_proto_core: IrDA pad not at the LED-off level (1) before TX"); $finish(1); end
      ir_loop = 1'b1;
      pad_n = 0; pad_rec = 1'b1;
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      for (int i = 0; i < 3; i = i + 1) host_stream_tx_word({22'd0, 1'b1, bytes14[i], 1'b0});
      repeat (t14 * 40) @(posedge clk); #1;
      pad_rec = 1'b0;
      // every low run on the pad is one pulse of exactly p14 clocks, one per 0 bit
      runs = 0; short_bad = 0;
      for (int i = 1; i < pad_n; i = i + 1)
        if (pad_hist[i] === 1'b0 && pad_hist[i-1] === 1'b1) begin
          int r; r = 0;
          while (i + r < pad_n && pad_hist[i + r] === 1'b0) r = r + 1;
          // the start-bit pulse is one clock longer: TIMER_START shares the SHIFT_LOAD word,
          // so the first bit of the frame is one clock longer than the rest
          if (r != p14 && !(r == p14 + 1 && pad_hist[i - 1] === 1'b1 && i > 2 * t14 &&
                            pad_hist[i - 2 * t14] === 1'b1 && first_of_frame(i, t14))) begin
            short_bad = short_bad + 1; $display("      pulse %0d at pad clock %0d: %0d clk", runs, i, r);
          end
          runs = runs + 1;
        end
      zeros = 0;
      for (int i = 0; i < 3; i = i + 1) for (int b = 0; b < 8; b = b + 1) if (!bytes14[i][b]) zeros = zeros + 1;
      zeros = zeros + 3;                               // start bits
      if (runs != zeros || short_bad != 0) begin
        $display("FAIL tb_proto_core: IrDA pad had %0d pulses (%0d not %0d clocks long), want %0d", runs, short_bad, p14, zeros);
        $finish(1);
      end
      rx_read_words(4, cyc);
      if (cyc != 3 || rx_words[0] !== 32'h41 || rx_words[1] !== 32'h00 || rx_words[2] !== 32'hA5) begin
        $display("FAIL tb_proto_core: IrDA RX read %0d words: 0x%08X 0x%08X 0x%08X (want 41 00 A5)",
                 cyc, rx_words[0], rx_words[1], rx_words[2]);
        $finish(1);
      end
      host_read_csr(CSR_CORE_STATUS, rdata);
      if (rdata[2] !== 1'b0) begin $display("FAIL tb_proto_core: error bit set after IrDA RX (0x%02X)", rdata); $finish(1); end
      $display("      %0d pulses of %0d clk (3/16 of %0d), bytes 41 00 A5 back through the UART RX path.", runs, p14, t14);
      host_write_csr(CSR_CORE_CTRL, 8'h00);
      ir_loop = 1'b0; uio_in = 8'hFF;
    end
    $display("[PASS] Test 14: IrDA SIR pulse TX and UART pulse decode");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 14B: IrDA SIR at real 115.2 kbit/s with prescaler /2 (50 MHz clock)
    //   50 MHz clock / 115,200 baud = 434.02 clocks/bit.
    //   Prescaler /2: Timer 0 & 1 reload = 217 ticks (434 clocks).
    //   3/16 pulse: round(3 * 217 / 16) = 41 ticks (82 clocks = 1.64 us).
    //   Sample point: 217 - 1 - 41 = 175.
    // ========================================================================
    $display("\n[Test 14B] Testing IrDA SIR at 115.2 kbit/s with prescaler /2 (50 MHz clock)...");
    begin
      int t_ticks, runs_b, zeros_b;
      logic [7:0] byte_b;
      t_ticks = 217;
      byte_b = 8'hA5; // 0xA5 = 10100101b -> 4 data zeros + 1 start bit zero = 5 pulses
      sb2_core_setup(t_ticks, 175, (64'd1 << 43));
      host_write_csr(CSR_PRESCALER_DIV, 8'h01);        // prescaler /2
      host_write_csr(CSR_TX_FRAME_LEN, 8'd10);
      host_write_csr(CSR_LINE_MOD_CONFIG, 8'h07);      // IrDA, active low
      host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h3A);      // Timer 1, LSB first, auto-arm, auto-push, framing check
      host_write_csr(CSR_RX_FRAME_LEN, 8'd10);
      host_write_csr(CSR_DESER_IN_PIN, 8'd1);
      repeat (4) @(posedge clk); #1;
      ir_loop = 1'b1;
      pad_n = 0; pad_rec = 1'b1;
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      host_stream_tx_word({22'd0, 1'b1, byte_b, 1'b0});
      repeat (t_ticks * 2 * 14) @(posedge clk); #1;
      pad_rec = 1'b0;
      runs_b = 0;
      for (int i = 1; i < pad_n; i = i + 1)
        if (pad_hist[i] === 1'b0 && pad_hist[i-1] === 1'b1) begin
          int r; r = 0;
          while (i + r < pad_n && pad_hist[i + r] === 1'b0) r = r + 1;
          runs_b = runs_b + 1;
        end
      zeros_b = 1 + 4; // 1 start bit zero + 4 data zeros
      if (runs_b != zeros_b) begin
        $display("FAIL tb_proto_core: IrDA 115.2k had %0d pulses, want %0d", runs_b, zeros_b);
        $finish(1);
      end
      rx_read_words(2, cyc);
      if (cyc != 1 || rx_words[0] !== 32'hA5) begin
        $display("FAIL tb_proto_core: IrDA 115.2k RX read %0d words: 0x%08X (want A5)", cyc, rx_words[0]);
        $finish(1);
      end
      host_read_csr(CSR_CORE_STATUS, rdata);
      if (rdata[2] !== 1'b0) begin $display("FAIL tb_proto_core: error bit set after IrDA 115.2k RX (0x%02X)", rdata); $finish(1); end
      $display("      115.2 kbit/s (/2 prescaler): %0d pulses on wire (82-84 clk = 1.64 us), byte 0xA5 decoded cleanly.", runs_b);
      host_write_csr(CSR_CORE_CTRL, 8'h00);
      host_write_csr(CSR_PRESCALER_DIV, 8'h00);        // restore /1
      ir_loop = 1'b0; uio_in = 8'hFF;
    end
    $display("[PASS] Test 14B: IrDA SIR 115.2 kbit/s with prescaler /2");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 15: Multi-word CAN frame, chained TX words and CAN stream RX
    //   The 118-bit extended CAN golden frame (SOF..CRC) goes out as five chained
    //   words (32+32+32+22 stuffed bits, then 10 recessive tail bits with
    //   STUFF_EN off) in TX chain mode (CSR_TX_SHIFTER_CTRL[6]): the pad must
    //   carry the golden stuffed wire bits with no idle gap between words.
    //   The pad is looped to the RX pin; the RX side runs in CAN stream mode
    //   (CSR_STUFFER_CONFIG[7]): SOF hard-syncs Timer 1, the words are
    //   destuffed across word boundaries, and the end of frame closes the frame
    //   without a stuff error. The RX FIFO must hold the unstuffed frame.
    // ========================================================================
    $display("\n[Test 15] Testing chained multi-word CAN TX and CAN stream RX (golden frame)...");
    begin
      int fd15, r15, kk, nv15, kind15, nu15, nw15, x1, x2, x3, x4, x5, x6, x7, t15, nb15;
      logic ub15 [0:255]; logic wb15 [0:255];
      logic [31:0] w15 [0:4];
      t15 = 16;
      fd15 = $fopen("regress/sbb02_golden.txt", "r");
      if (fd15 == 0) begin $display("FAIL tb_proto_core: cannot open regress/sbb02_golden.txt"); $finish(1); end
      r15 = $fscanf(fd15, "%d", nv15);
      for (int v = 0; v < 4; v = v + 1) begin            // vector 3: extended CAN frame
        r15 = $fscanf(fd15, "%d %d %d %d %d %d %d %d %d %d", kind15, nu15, nw15, x1, x2, x3, x4, x5, x6, x7);
        for (int i = 0; i < nu15; i = i + 1) begin r15 = $fscanf(fd15, "%d", kk); ub15[i] = kk[0]; end
        for (int i = 0; i < nw15; i = i + 1) begin r15 = $fscanf(fd15, "%d", kk); wb15[i] = kk[0]; end
      end
      $fclose(fd15);
      if (kind15 != 0 || nu15 != 118) begin $display("FAIL tb_proto_core: golden vector 3 is not the 118-bit CAN frame"); $finish(1); end
      for (int w = 0; w < 5; w = w + 1) begin
        w15[w] = 32'hFFFF_FFFF;
        for (int b = 0; b < 32; b = b + 1) if (w * 32 + b < nu15) w15[w][b] = ub15[w * 32 + b];
      end
      w15[4] = 32'h0000_03FF;                          // CRC delimiter, ACK slot, ACK delimiter, EOF

      sb2_core_setup(t15, 7, 64'd0);
      host_write_csr(CSR_TX_FRAME_LEN, 8'd0);          // 32-bit words
      host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h41);      // Timer 0, LSB first, chain mode
      host_write_csr(CSR_STUFFER_CONFIG, 8'h95);       // stream mode, enable, N = 5, CAN rule
      host_write_csr(CSR_DESER_IN_PIN, 8'd5);
      host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h12);      // Timer 1 clocked, auto-push, LSB first
      host_write_csr(CSR_RX_FRAME_LEN, 8'd0);          // 32-bit words
      // PC0  wait for a word         PC2  start: load+pop, Timer 0, STUFF_EN
      // PC3  wait for a word         PC5  chained load+pop, STUFF_EN      (word 1)
      // PC6  wait next-word free     PC8  wait for a word, PC10 chained   (word 2)
      // PC11 wait free, PC13 TX_FRAME_LEN = 22, PC14 wait word, PC16 chained (word 3)
      // PC17 wait free, PC19 TX_FRAME_LEN = 10, PC20 wait word, PC22 chained, no STUFF_EN (tail)
      // PC23 wait free, PC25 wait frame end, PC27 park
      begin
        logic [63:0] wait_empty, ld_first, ld_chain, ld_tail;
        ld_first = (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14) | (64'd1 << 42);
        ld_chain = (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 42);
        ld_tail  = (64'd1 << 46) | (64'd1 << 12);
        host_write_sram(8'd0,  (64'd0  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
        host_write_sram(8'd1,  64'd0);
        host_write_sram(8'd2,  ld_first);
        host_write_sram(8'd3,  (64'd3  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
        host_write_sram(8'd4,  64'd0);
        host_write_sram(8'd5,  ld_chain);
        host_write_sram(8'd6,  (64'd6  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
        host_write_sram(8'd7,  64'd0);
        host_write_sram(8'd8,  (64'd8  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
        host_write_sram(8'd9,  64'd0);
        host_write_sram(8'd10, ld_chain);
        host_write_sram(8'd11, (64'd11 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
        host_write_sram(8'd12, 64'd0);
        host_write_sram(8'd13, (64'd22 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_FRAME_LEN));
        host_write_sram(8'd14, (64'd14 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
        host_write_sram(8'd15, 64'd0);
        host_write_sram(8'd16, ld_chain);
        host_write_sram(8'd17, (64'd17 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
        host_write_sram(8'd18, 64'd0);
        host_write_sram(8'd19, (64'd10 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_FRAME_LEN));
        host_write_sram(8'd20, (64'd20 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
        host_write_sram(8'd21, 64'd0);
        host_write_sram(8'd22, ld_tail);
        host_write_sram(8'd23, (64'd23 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
        host_write_sram(8'd24, 64'd0);
        host_write_sram(8'd25, (64'd25 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34));
        host_write_sram(8'd26, 64'd0);
        host_write_sram(8'd27, (64'd27 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0  << 34));
        host_write_sram(8'd28, 64'd0);
      end
      sb2_loop = 1'b1;
      pad_n = 0; pad_rec = 1'b1;
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      for (int w = 0; w < 4; w = w + 1) host_stream_tx_word(w15[w]);
      while (dut.tx_fifo_full === 1'b1) @(posedge clk);
      host_stream_tx_word(w15[4]);
      repeat (t15 * 200) @(posedge clk); #1;
      pad_rec = 1'b0;

      // TX: the pad, run-length decoded, is the golden stuffed wire plus recessive tail
      sb2_decode(t15, 1);
      nb15 = 0;
      for (int i = 0; i < nw15 && i < sb2_dec_n; i = i + 1) if (sb2_dec[i] !== wb15[i]) nb15 = nb15 + 1;
      // the decoder ends at the last edge; the final recessive run merges with idle
      if (nb15 != 0 || sb2_dec_n < nw15 - 6 || sb2_dec_n > nw15) begin
        $display("FAIL tb_proto_core: chained CAN TX: %0d wire bits decoded (golden %0d), %0d mismatches", sb2_dec_n, nw15, nb15);
        for (int i = 0; i < nw15 && i < sb2_dec_n; i = i + 1)
          if (sb2_dec[i] !== wb15[i]) begin $display("      first mismatch at wire bit %0d", i); i = nw15; end
        $finish(1);
      end
      $display("      TX: 5 chained words -> %0d stuffed wire bits, identical to the golden frame, no idle gap.", nw15);

      // RX: unstuffed frame in the RX FIFO, tail padded with recessive bits, no stuff error
      rx_read_words(6, cyc);
      if (cyc != 4 || rx_words[0] !== w15[0] || rx_words[1] !== w15[1] || rx_words[2] !== w15[2] ||
          rx_words[3] !== w15[3]) begin
        $display("FAIL tb_proto_core: CAN stream RX read %0d words: %08X %08X %08X %08X (want %08X %08X %08X %08X)",
                 cyc, rx_words[0], rx_words[1], rx_words[2], rx_words[3], w15[0], w15[1], w15[2], w15[3]);
        $finish(1);
      end
      if (dut.stuff_err !== 1'b0) begin $display("FAIL tb_proto_core: stuff error after a well-formed CAN frame (EOF must not count)"); $finish(1); end
      $display("      RX: SOF hard sync, 4 destuffed words = the 118-bit frame, EOF closed the frame without a stuff error.");
      host_write_csr(CSR_CORE_CTRL, 8'h00);
      sb2_loop = 1'b0; uio_in = 8'hFF;
    end
    $display("[PASS] Test 15: chained multi-word CAN TX and CAN stream RX match the golden frame");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 16: CAN TX with hardware CRC append, checked by the CAN frame engine
    //   The 118-bit extended golden frame is sent as SOF..data (32+32+32+7
    //   bits from the host) + the CRC word appended by hardware (chained
    //   SHIFT_LOAD with CSR_TX_SHIFTER_CTRL[4] = 1, CRC-15 with output
    //   reflection for MSB-first order) + a 10-bit tail. The CRC is stepped on
    //   the RX side (the bus as the transceiver echoes it), and the frame
    //   engine resets it at SOF. Pad = golden wire bits; RX FIFO = unstuffed
    //   frame; CAN status: frame OK, no error.
    // ========================================================================
    $display("\n[Test 16] Testing CAN TX with hardware CRC append and the CAN frame engine...");
    load_can_golden();
    begin
      int t16, nb16;
      logic [31:0] w16 [0:4];
      logic [7:0] st16;
      logic [63:0] ld_first, ld_chain, ld_crc, ld_tail;
      t16 = 16;
      for (int w = 0; w < 4; w = w + 1) begin
        w16[w] = 32'hFFFF_FFFF;
        for (int b = 0; b < 32; b = b + 1) if (w * 32 + b < 103) w16[w][b] = gu[3][w * 32 + b];
      end
      w16[4] = 32'h0000_03FF;
      sb2_core_setup(t16, 7, 64'd0);
      host_write_csr(CSR_TX_FRAME_LEN, 8'd0);
      host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h41);      // Timer 0, LSB first, chain mode, no TX CRC step
      host_write_csr(CSR_STUFFER_CONFIG, 8'h95);       // stream mode, enable, N = 5, CAN rule
      host_write_csr(CSR_CRC_POLY_B0, 8'h99);
      host_write_csr(CSR_CRC_POLY_B1, 8'h45);
      host_write_csr(CSR_CRC_POLY_B2, 8'h00);
      host_write_csr(CSR_CRC_POLY_B3, 8'h00);
      host_write_csr(CSR_CRC_CONFIG, 8'h4E);           // width 15, output reflected (MSB first on an LSB-first stream)
      host_write_csr(CSR_DESER_IN_PIN, 8'd5);
      host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h52);      // Timer 1 clocked, auto-push, LSB first, RX CRC step
      host_write_csr(CSR_RX_FRAME_LEN, 8'd0);
      ld_first = (64'd1 << 46) | (64'd1 << 44) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14) | (64'd1 << 42);
      ld_chain = (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 42);
      ld_crc   = (64'd1 << 46) | (64'd1 << 42);                       // chained CRC word: no FIFO pop
      ld_tail  = (64'd1 << 46) | (64'd1 << 12);
      host_write_sram(8'd0,  (64'd0  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
      host_write_sram(8'd1,  64'd0);
      host_write_sram(8'd2,  ld_first);
      host_write_sram(8'd3,  (64'd3  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
      host_write_sram(8'd4,  64'd0);
      host_write_sram(8'd5,  ld_chain);
      host_write_sram(8'd6,  (64'd6  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
      host_write_sram(8'd7,  64'd0);
      host_write_sram(8'd8,  (64'd8  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
      host_write_sram(8'd9,  64'd0);
      host_write_sram(8'd10, ld_chain);
      host_write_sram(8'd11, (64'd11 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
      host_write_sram(8'd12, 64'd0);
      host_write_sram(8'd13, (64'd7  << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_FRAME_LEN));
      host_write_sram(8'd14, (64'd14 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
      host_write_sram(8'd15, 64'd0);
      host_write_sram(8'd16, ld_chain);
      host_write_sram(8'd17, (64'd17 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
      host_write_sram(8'd18, 64'd0);
      host_write_sram(8'd19, (64'd15 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_FRAME_LEN));
      host_write_sram(8'd20, (64'h51 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_SHIFTER_CTRL));
      host_write_sram(8'd21, ld_crc);
      host_write_sram(8'd22, (64'd22 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
      host_write_sram(8'd23, 64'd0);
      host_write_sram(8'd24, (64'h41 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_SHIFTER_CTRL));
      host_write_sram(8'd25, (64'd10 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_FRAME_LEN));
      host_write_sram(8'd26, (64'd26 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
      host_write_sram(8'd27, 64'd0);
      host_write_sram(8'd28, ld_tail);
      host_write_sram(8'd29, (64'd29 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
      host_write_sram(8'd30, 64'd0);
      host_write_sram(8'd31, (64'h12 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_RX_SHIFTER_CTRL));
      host_write_sram(8'd32, (64'd32 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34));
      host_write_sram(8'd33, 64'd0);
      host_write_sram(8'd34, (64'd39 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd5  << 34));
      host_write_sram(8'd35, 64'd0);
      host_write_sram(8'd36, (64'h02 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_PUSH_RX_STATUS));
      host_write_sram(8'd37, (64'd40 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0  << 34));
      host_write_sram(8'd38, 64'd0);
      host_write_sram(8'd39, (64'h10 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_PUSH_RX_STATUS));
      host_write_sram(8'd40, (64'd40 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0  << 34));
      host_write_sram(8'd41, 64'd0);
      sb2_loop = 1'b1;
      pad_n = 0; pad_rec = 1'b1;
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      for (int w = 0; w < 4; w = w + 1) host_stream_tx_word(w16[w]);
      while (dut.tx_fifo_full === 1'b1) @(posedge clk);
      host_stream_tx_word(w16[4]);
      repeat (t16 * 200) @(posedge clk); #1;
      pad_rec = 1'b0;
      sb2_decode(t16, 1);
      nb16 = 0;
      for (int i = 0; i < gnw[3] && i < sb2_dec_n; i = i + 1) if (sb2_dec[i] !== gw[3][i]) nb16 = nb16 + 1;
      if (nb16 != 0 || sb2_dec_n < gnw[3] - 6 || sb2_dec_n > gnw[3]) begin
        $display("FAIL tb_proto_core: CRC-append TX: %0d wire bits decoded (golden %0d), %0d mismatches", sb2_dec_n, gnw[3], nb16);
        for (int i = 0; i < gnw[3] && i < sb2_dec_n; i = i + 1)
          if (sb2_dec[i] !== gw[3][i]) begin $display("      first mismatch at wire bit %0d", i); i = gnw[3]; end
        $finish(1);
      end
      $display("      TX: 103 host bits + hardware CRC-15 + tail -> %0d golden wire bits, no gap.", gnw[3]);
      rx_read_words(6, cyc);
      if (cyc != 4 || rx_words[0] !== w16[0] || rx_words[1] !== w16[1] || rx_words[2] !== w16[2]) begin
        $display("FAIL tb_proto_core: CAN engine RX read %0d words %08X %08X %08X", cyc, rx_words[0], rx_words[1], rx_words[2]);
        $finish(1);
      end
      for (int b = 0; b < 22; b = b + 1) if (rx_words[3][b] !== gu[3][96 + b]) begin
        $display("FAIL tb_proto_core: CAN engine RX word 3 bit %0d", b); $finish(1); end
      host_read_csr(CSR_IRQ_STATUS, st16);
      if (st16[3] !== 1'b0 || !rx_status_valid || st19 !== 8'h10) begin
        $display("FAIL tb_proto_core: Test 16 IRQ_STATUS=0x%02X, rx_status_valid=%b, status=0x%02X", st16, rx_status_valid, st19);
        $finish(1);
      end
      $display("      RX: stream destuffer + Galois CRC residue OK at the delimiter, EOF -> frame OK.");
      host_write_csr(CSR_CORE_CTRL, 8'h00);
      sb2_loop = 1'b0; uio_in = 8'hFF;
    end
    $display("[PASS] Test 16: hardware CRC append on a chained word, CAN receiver accepts the frame");
    pass_count = pass_count + 1;

    // Test 16B: the same frame with the CRC stepped by the TX strobe; the CRC
    //   word is taken on the strobe that steps the last data bit, so the
    //   appended value must include that step (crc_app next-state path).
    $display("\n[Test 16B] Testing CAN TX CRC append with the TX CRC step (append in the stepping cycle)...");
    load_can_golden();
    begin
      int t16b, nb16b;
      logic [31:0] w16b [0:4];
      logic [7:0] st16b;
      logic [63:0] ld_first, ld_chain, ld_crc, ld_tail;
      t16b = 16;
      for (int w = 0; w < 4; w = w + 1) begin
        w16b[w] = 32'hFFFF_FFFF;
        for (int b = 0; b < 32; b = b + 1) if (w * 32 + b < 103) w16b[w][b] = gu[3][w * 32 + b];
      end
      w16b[4] = 32'h0000_03FF;
      sb2_core_setup(t16b, 7, 64'd0);
      host_write_csr(CSR_TX_FRAME_LEN, 8'd0);
      host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h61);      // Timer 0, LSB first, chain mode, TX CRC step
      host_write_csr(CSR_STUFFER_CONFIG, 8'h95);       // stream mode, enable, N = 5, CAN rule
      host_write_csr(CSR_CRC_POLY_B0, 8'h99);
      host_write_csr(CSR_CRC_POLY_B1, 8'h45);
      host_write_csr(CSR_CRC_POLY_B2, 8'h00);
      host_write_csr(CSR_CRC_POLY_B3, 8'h00);
      host_write_csr(CSR_CRC_CONFIG, 8'h4E);           // width 15, output reflected (MSB first on an LSB-first stream)
      host_write_csr(CSR_DESER_IN_PIN, 8'd5);
      host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h12);      // Timer 1 clocked, auto-push, no RX CRC step
      host_write_csr(CSR_RX_FRAME_LEN, 8'd0);
      ld_first = (64'd1 << 46) | (64'd1 << 44) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14) | (64'd1 << 42);  // + CRC_RESET
      ld_chain = (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 42);
      ld_crc   = (64'd1 << 46) | (64'd1 << 42);                       // chained CRC word: no FIFO pop
      ld_tail  = (64'd1 << 46) | (64'd1 << 12);
      host_write_sram(8'd0,  (64'd0  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
      host_write_sram(8'd1,  64'd0);
      host_write_sram(8'd2,  ld_first);
      host_write_sram(8'd3,  (64'd3  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
      host_write_sram(8'd4,  64'd0);
      host_write_sram(8'd5,  ld_chain);
      host_write_sram(8'd6,  (64'd6  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
      host_write_sram(8'd7,  64'd0);
      host_write_sram(8'd8,  (64'd8  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
      host_write_sram(8'd9,  64'd0);
      host_write_sram(8'd10, ld_chain);
      host_write_sram(8'd11, (64'd11 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
      host_write_sram(8'd12, 64'd0);
      host_write_sram(8'd13, (64'd7  << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_FRAME_LEN));
      host_write_sram(8'd14, (64'd14 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
      host_write_sram(8'd15, 64'd0);
      host_write_sram(8'd16, ld_chain);
      host_write_sram(8'd17, (64'd17 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
      host_write_sram(8'd18, 64'd0);
      host_write_sram(8'd19, (64'd15 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_FRAME_LEN));
      host_write_sram(8'd20, (64'h71 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_SHIFTER_CTRL));
      host_write_sram(8'd21, ld_crc);
      host_write_sram(8'd22, (64'd22 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
      host_write_sram(8'd23, 64'd0);
      host_write_sram(8'd24, (64'h61 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_SHIFTER_CTRL));
      host_write_sram(8'd25, (64'd10 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_FRAME_LEN));
      host_write_sram(8'd26, (64'd26 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
      host_write_sram(8'd27, 64'd0);
      host_write_sram(8'd28, ld_tail);
      host_write_sram(8'd29, (64'd29 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
      host_write_sram(8'd30, 64'd0);
      host_write_sram(8'd31, (64'd31 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34));
      host_write_sram(8'd32, 64'd0);
      host_write_sram(8'd33, (64'd33 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0  << 34));
      host_write_sram(8'd34, 64'd0);
      sb2_loop = 1'b1;
      pad_n = 0; pad_rec = 1'b1;
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      for (int w = 0; w < 4; w = w + 1) host_stream_tx_word(w16b[w]);
      while (dut.tx_fifo_full === 1'b1) @(posedge clk);
      host_stream_tx_word(w16b[4]);
      repeat (t16b * 200) @(posedge clk); #1;
      pad_rec = 1'b0;
      sb2_decode(t16b, 1);
      nb16b = 0;
      for (int i = 0; i < gnw[3] && i < sb2_dec_n; i = i + 1) if (sb2_dec[i] !== gw[3][i]) nb16b = nb16b + 1;
      if (nb16b != 0 || sb2_dec_n < gnw[3] - 6 || sb2_dec_n > gnw[3]) begin
        $display("FAIL tb_proto_core: TX-step CRC-append TX: %0d wire bits decoded (golden %0d), %0d mismatches", sb2_dec_n, gnw[3], nb16b);
        for (int i = 0; i < gnw[3] && i < sb2_dec_n; i = i + 1)
          if (sb2_dec[i] !== gw[3][i]) begin $display("      first mismatch at wire bit %0d", i); i = gnw[3]; end
        $finish(1);
      end
      $display("      TX: CRC stepped by the TX strobe, last data bit folded into the appended CRC -> %0d golden wire bits.", gnw[3]);
      rx_read_words(6, cyc);                        // drain; the wire check above is the CRC check
      host_write_csr(CSR_CORE_CTRL, 8'h00);
      sb2_loop = 1'b0; uio_in = 8'hFF;
    end
    $display("[PASS] Test 16B: CRC append with the TX CRC step (next-state CRC) bit-exact on the wire");
    pass_count = pass_count + 1;

    // Test 16C: MSB-first CRC append. 16 data bits 0x1A2B MSB first, CRC-8
    //   (poly 0x07, seed 0, no reflection) stepped by the TX strobe and appended
    //   by a chained CRC load (8 bits), left-aligned MSB first. Wire: 0x1A 0x2B
    //   0x04, then idle (the CRC's first bit differs before and after the last
    //   data bit's step, so the next-state bit is checked).
    $display("\n[Test 16C] Testing MSB-first CRC append (CRC-8, TX CRC step)...");
    begin
      logic [23:0] exp16c;
      int nb16c;
      exp16c = 24'h1A2B04;
      sb2_core_setup(16, 7, 64'd0);
      host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h65);      // Timer 0, MSB first, TX CRC step, chain mode
      host_write_csr(CSR_CRC_POLY_B0, 8'h07);
      host_write_csr(CSR_CRC_POLY_B1, 8'h00);
      host_write_csr(CSR_CRC_POLY_B2, 8'h00);
      host_write_csr(CSR_CRC_POLY_B3, 8'h00);
      host_write_csr(CSR_CRC_CONFIG, 8'h07);           // width 8, no reflection, no final XOR
      // PC0 wait FIFO | PC2 load + pop + Timer 0 + CRC_RESET | PC3 FRAME_LEN = 8
      // PC4 load source = CRC | PC5 chained CRC load | PC6 load source = FIFO
      // PC7 wait while the CRC word is queued | PC9 wait while busy | PC11 halt
      host_write_sram(8'd0,  (64'd0  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6  << 34));
      host_write_sram(8'd1,  64'd0);
      host_write_sram(8'd2,  (64'd1 << 46) | (64'd1 << 44) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14));
      host_write_sram(8'd3,  (64'd8  << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_FRAME_LEN));
      host_write_sram(8'd4,  (64'h75 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_SHIFTER_CTRL));
      host_write_sram(8'd5,  (64'd1 << 46));
      host_write_sram(8'd6,  (64'h65 << 56) | (64'd3 << 54) | (64'd1 << 7) | 64'(CSR_TX_SHIFTER_CTRL));
      host_write_sram(8'd7,  (64'd7  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd13 << 34));
      host_write_sram(8'd8,  64'd0);
      host_write_sram(8'd9,  (64'd9  << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34));
      host_write_sram(8'd10, 64'd0);
      host_write_sram(8'd11, (64'd11 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0  << 34));
      host_write_sram(8'd12, 64'd0);
      pad_n = 0; pad_rec = 1'b1;
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      host_stream_tx_word(32'h1A2B_0000);
      repeat (16 * 40) @(posedge clk); #1;
      pad_rec = 1'b0;
      sb2_decode(16, 1);
      nb16c = 0;
      // trailing ones merge into the idle level, so the decoder stops at the last 0
      for (int i = 0; i < 24; i = i + 1)
        if (i < sb2_dec_n ? (sb2_dec[i] !== exp16c[23 - i]) : (exp16c[23 - i] !== 1'b1)) nb16c = nb16c + 1;
      if (sb2_dec_n < 20 || sb2_dec_n > 24) nb16c = nb16c + 1;
      if (nb16c != 0 || dut.u_sbb01.u_tx_serializer.tx_frame_busy !== 1'b0) begin
        $display("FAIL tb_proto_core: MSB-first CRC append: %0d of 24 wire bits wrong (%0d decoded)", nb16c, sb2_dec_n);
        $finish(1);
      end
      $display("      TX: 0x1A2B + CRC-8 0x04 MSB first on the wire, frame ended after the CRC.");
      host_write_csr(CSR_CORE_CTRL, 8'h00);
    end
    $display("[PASS] Test 16C: MSB-first CRC append bit-exact on the wire");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 17: CAN receiver microcode (can.pasm) on a wired-AND bus
    //   The testbench node sends frames on a wired-AND bus (testbench & pad
    //   uio[0], seen on uio[5]) with a 16/17-clock bit time against the
    //   receiver's 16, so only edge resynchronisation keeps the samples in the
    //   bits. A: golden standard frame -> RX FIFO, frame OK, microcode drives
    //   the ACK slot dominant. B: CRC error (one data bit flipped, re-stuffed)
    //   -> CRC error, 6-bit error flag on the bus, no ACK. C: after recovery
    //   recessive bits the next good frame is received again. D: 6 dominant
    //   bits (broken stuff bit) -> stuff error and error flag. E: 118-bit
    //   Extended Frame (IDE=1, 29-bit ID, DLC=8) received & acknowledged by the
    //   exact same microcode image.
    // ========================================================================
    $display("\n[Test 17] Testing CAN receiver microcode (resync, ACK, error frames, variable IDE/DLC)... (t=%0t)", $time);
    begin
      logic [31:0] e17;
      int dom, maxdom;
      sb2_core_setup(16, 7, 64'd0);
      begin : load_can_rx
        reg [63:0] ucode_rom [0:255];
        int u;
        for (u = 0; u < 256; u = u + 1) ucode_rom[u] = 64'd0;
        $readmemh("../compiler/proto-asm/examples/can.hex", ucode_rom);
        for (u = 0; u < 256; u = u + 1) begin   // whole image (unused words are NOPs)
          host_write_sram(8'(u), ucode_rom[u]);
        end
      end
      host_write_csr(CSR_STUFFER_CONFIG, 8'h95);
      host_write_csr(CSR_CRC_POLY_B0, 8'h99);
      host_write_csr(CSR_CRC_POLY_B1, 8'h45);
      host_write_csr(CSR_CRC_POLY_B2, 8'h00);
      host_write_csr(CSR_CRC_POLY_B3, 8'h00);
      host_write_csr(CSR_CRC_CONFIG, 8'h4E);
      host_write_csr(CSR_DESER_IN_PIN, 8'd5);
      host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h52);
      host_write_csr(CSR_RX_FRAME_LEN, 8'd0);
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      tb_can = 1'b1; can_bus = 1'b1;
      repeat (16 * 12) @(posedge clk);

      // ---- A: good standard frame, ACK ----------------------------------------
      can_stuff(0, -1);
      if (cwn != gnw[0]) begin $display("FAIL tb_proto_core: testbench stuffer %0d bits, golden %0d", cwn, gnw[0]); $finish(1); end
      can_send(cwn);
      rx_read_words(4, cyc);
      e17 = 32'hFFFF_FFFF;
      for (int b = 0; b < 32; b = b + 1) begin
        int i; i = 32 + b;
        if (i < 50) e17[b] = gu[0][i];
        else if (i == 51) e17[b] = 1'b0;                // ACK slot (driven by microcode)
      end
      if (st17 !== 8'h10 || tail_bus[1] !== 1'b0 || cyc != 2 || rx_words[1] !== e17) begin
        $display("FAIL tb_proto_core: good frame: status 0x%02X (want 0x10), ACK slot bus %b (want 0), %0d words, word1 %08X (want %08X)",
                 st17, tail_bus[1], cyc, rx_words[1], e17);
        $finish(1);
      end
      for (int b = 0; b < 32; b = b + 1) if (rx_words[0][b] !== gu[0][b]) begin
        $display("FAIL tb_proto_core: good frame word 0 bit %0d", b); $finish(1); end
      $display("      A: golden standard frame received at 16.5/16 clock ratio (edge resync), frame OK, ACK slot driven dominant.");
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);

      // ---- B: CRC error -----------------------------------------------------
      can_stuff(0, 25);                                 // data bit flipped, CRC field unchanged
      can_send(cwn);
      rx_read_words(4, cyc);                            // pops payload words + Layer 1 status word (0x02)
      maxdom = 0; dom = 0;
      for (int i = 0; i < 16; i = i + 1) begin
        if (tail_bus[i] === 1'b0) begin dom = dom + 1; if (dom > maxdom) maxdom = dom; end else dom = 0;
      end
      if (st17[1] !== 1'b1 || st17[4] !== 1'b0 || dut.stuff_err !== 1'b1 || maxdom != 6 || tail_bus[0] !== 1'b1) begin
        $display("FAIL tb_proto_core: CRC error frame: status 0x%02X (want CRC err, no frame OK), error flag %0d dominant bits (want 6), delimiter %b",
                 st17, maxdom, tail_bus[0]);
        $finish(1);
      end
      st17 = 8'(rec17);
      if (st17 !== 8'd1) begin $display("FAIL tb_proto_core: REC %0d after a receive error (want 1)", st17); $finish(1); end
      $display("      B: CRC error detected at the delimiter, 6-bit active error flag, no ACK, REC = 1.");
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);

      // ---- C: recovery ------------------------------------------------------
      repeat (16 * 4) @(posedge clk);
      can_stuff(0, -1);
      can_send(cwn);
      rx_read_words(4, cyc);
      if (st17 !== 8'h10 || tail_bus[1] !== 1'b0 || cyc != 2) begin
        $display("FAIL tb_proto_core: frame after the error: status 0x%02X, ACK %b, %0d words", st17, tail_bus[1], cyc);
        $finish(1);
      end
      st17 = 8'(rec17);
      if (st17 !== 8'd0) begin $display("FAIL tb_proto_core: REC %0d after a good frame (want 0)", st17); $finish(1); end
      $display("      C: after error recovery the next frame is received and acknowledged, REC back to 0.");
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);

      // ---- D: stuff error ---------------------------------------------------
      for (int i = 0; i < gnw[2]; i = i + 1) cw[i] = gw[2][i];
      cw[5] = 1'b0;                                     // first stuff bit broken: SOF + 5 zeros + 0
      can_send(gnw[2]);
      rx_read_words(4, cyc);                            // pops partial words + Layer 1 status word (0x01)
      if (st17[0] !== 1'b1 || st17[4] !== 1'b0) begin
        $display("FAIL tb_proto_core: stuff error frame: status 0x%02X (want stuff error)", st17);
        $finish(1);
      end
      st17 = 8'(rec17);
      if (st17 !== 8'd1) begin $display("FAIL tb_proto_core: REC %0d after a stuff error (want 1)", st17); $finish(1); end
      st17 = 8'(tec17);
      if (st17 !== 8'd0) begin $display("FAIL tb_proto_core: TEC %0d on a receiving node (want 0)", st17); $finish(1); end
      $display("      D: six dominant bits -> stuff error, REC = 1, TEC = 0.");
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);

      // ---- E: 118-bit Extended Frame (IDE=1, 29-bit ID, DLC=8) --------------
      repeat (16 * 4) @(posedge clk);
      can_stuff(3, -1);
      if (cwn != gnw[3]) begin $display("FAIL tb_proto_core: testbench stuffer ext %0d bits, golden %0d", cwn, gnw[3]); $finish(1); end
      can_send(cwn);
      rx_read_words(6, cyc);
      if (st17 !== 8'h10 || tail_bus[1] !== 1'b0 || cyc != 4 || rec17 != 0) begin
        $display("FAIL tb_proto_core: extended frame: status 0x%02X (want 0x10), ACK %b (want 0), %0d words (want 4), REC %0d",
                 st17, tail_bus[1], cyc, rec17);
        $finish(1);
      end
      for (int b = 0; b < 118; b = b + 1) begin
        if (rx_words[b / 32][b % 32] !== gu[3][b]) begin
          $display("FAIL tb_proto_core: extended frame bit %0d mismatch", b);
          $finish(1);
        end
      end
      $display("      E: 118-bit Extended Frame (IDE=1, DLC=8) received, CRC verified, and ACK driven dominant by the same microcode.");
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);

      // ---- F: every DLC branch, DLC > 8, remote frames (testbench-built) ---
      can_build_check(0, 1'b0, 29'h123,      4'd2, 64'h55AA_0000_0000_0000);
      can_build_check(1, 1'b0, 29'h7FF,      4'd2, 64'hFFFF_0000_0000_0000);
      can_build_check(2, 1'b0, 29'h000,      4'd4, 64'h0000_0000_0000_0000);
      can_build_check(3, 1'b1, 29'h18DAF110, 4'd8, 64'h0201_0C00_0000_0000);
      $display("      F: frame builder (CRC-15, field layout) bit-exact against all 4 golden frames.");
      t17_frame(1'b0, 29'h2A5,      1'b0, 4'd0,  64'h0);
      t17_frame(1'b0, 29'h2A5,      1'b0, 4'd1,  64'hA500_0000_0000_0000);
      t17_frame(1'b0, 29'h111,      1'b0, 4'd3,  64'h0000_0000_0000_0000);
      t17_frame(1'b0, 29'h7F0,      1'b0, 4'd4,  64'hDEAD_BEEF_0000_0000);
      t17_frame(1'b0, 29'h0F0,      1'b0, 4'd5,  64'hFFFF_FFFF_FF00_0000);
      t17_frame(1'b0, 29'h555,      1'b0, 4'd6,  64'h0123_4567_89AB_0000);
      t17_frame(1'b0, 29'h3C3,      1'b0, 4'd7,  64'h8040_2010_0804_0200);
      t17_frame(1'b0, 29'h123,      1'b0, 4'd9,  64'h0123_4567_89AB_CDEF);   // DLC > 8: 8 bytes
      t17_frame(1'b0, 29'h456,      1'b0, 4'd15, 64'hFEDC_BA98_7654_3210);   // DLC > 8: 8 bytes
      t17_frame(1'b0, 29'h321,      1'b1, 4'd4,  64'h0);                     // remote: no data field
      t17_frame(1'b0, 29'h0AA,      1'b1, 4'd0,  64'h0);
      t17_frame(1'b1, 29'h1ABCDEF0, 1'b1, 4'd8,  64'h0);                     // extended remote
      t17_frame(1'b1, 29'h00012345, 1'b0, 4'd1,  64'h5A00_0000_0000_0000);
      t17_frame(1'b1, 29'h1FFFFFFF, 1'b0, 4'd0,  64'h0);
      host_write_csr(CSR_CORE_CTRL, 8'h00);
      can_bus = 1'b0; uio_in = 8'hFF;
    end
    $display("[PASS] Test 17: CAN receiving node: resync, ACK, CRC/stuff error flags, recovery, and variable IDE/DLC");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 18: CAN fault confinement (transmit error counter, error passive,
    //   bus-off and recovery). The core transmits the golden extended frame
    //   (CRC appended) onto the wired-AND bus via can.pasm.
    //   A: nobody acknowledges -> ACK error, TEC += 8 per frame, error passive
    //      at 128; an error-passive transmitter's ACK error does not count and
    //      its error flag is passive (no dominant drive).
    //   B: with the ACK check off the frame completes -> TEC - 1, error active.
    //   C: one recessive data bit forced dominant per frame -> bit error,
    //      TEC += 8, bus-off above 255: the pad stays recessive.
    //   D: bus-off recovery after 128 x 11 recessive bits; counters back to 0,
    //      next frame OK.
    //   E: the testbench node wins arbitration (SBB-04 ARB_LOST): the core
    //      becomes a receiver, acknowledges the winning frame, counts nothing.
    //   F: the testbench node acknowledges the core's frame: frame OK, TEC - 1.
    // ========================================================================
    $display("\n[Test 18] Testing CAN fault confinement (TEC, error passive, bus-off, recovery, lost arbitration)...");
    load_can_golden();
    begin
      logic [7:0] st18, tec18, rec18;
      int wait_e;
      for (int w = 0; w < 4; w = w + 1) begin
        t18w[w] = 32'hFFFF_FFFF;
        for (int b = 0; b < 32; b = b + 1) if (w * 32 + b < 103) t18w[w][b] = gu[3][w * 32 + b];
      end
      t18w[4] = 32'h0000_03FF;
      sb2_core_setup(16, 7, 64'd0);
      begin : load_can_tx18
        reg [63:0] ucode_rom [0:255];
        int u;
        for (u = 0; u < 256; u = u + 1) ucode_rom[u] = 64'd0;
        $readmemh("../compiler/proto-asm/examples/can.hex", ucode_rom);
        for (u = 0; u < 256; u = u + 1) begin
          host_write_sram(8'(u), ucode_rom[u]);
        end
      end
      host_write_csr(CSR_DMA_CTRL, 8'h03);             // Enable TX/RX DREQ flow control for Layer 1 status pops
      host_write_csr(CSR_COND_PIN_SEL, 8'h20);         // Clear host_flag0 and host_flag1
      tb_can = 1'b1; can_bus = 1'b1; tb_auto_ack = 1'b0;
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      repeat (16 * 12) @(posedge clk);

      // ---- A: ACK errors up to error passive -----------------------------------
      for (int f = 1; f <= 16; f = f + 1) begin
        t18_frame(0, st18, tec18);
        if (st18[3] !== 1'b1 || st18[4] !== 1'b0 || tec18 !== 8'(8 * f) || st18[6] !== (f == 16) || t18_drv < 16 * 5) begin
          $display("FAIL tb_proto_core: unacknowledged frame %0d: status 0x%02X, TEC %0d (want %0d), error flag drive %0d clocks",
                   f, st18, tec18, 8 * f, t18_drv);
          $finish(1);
        end
      end
      t18_frame(0, st18, tec18);
      if (st18[3] !== 1'b1 || tec18 !== 8'd128 || st18[6] !== 1'b1 || t18_drv != 0) begin
        $display("FAIL tb_proto_core: error-passive ACK error: status 0x%02X, TEC %0d (want 128), drive %0d clocks (want 0: passive flag)",
                 st18, tec18, t18_drv);
        $finish(1);
      end
      $display("      A: 16 unacknowledged frames -> TEC 128, error passive; the 17th: TEC unchanged, passive error flag.");

      // ---- B: successful transmission (peer node drives dominant ACK) ----------
      tb_auto_ack = 1'b1;
      t18_frame(0, st18, tec18);
      tb_auto_ack = 1'b0;
      if (st18 !== 8'h10 || tec18 !== 8'd127) begin
        $display("FAIL tb_proto_core: completed frame: status 0x%02X (want 0x10, error active), TEC %0d (want 127)", st18, tec18);
        $finish(1);
      end
      $display("      B: frame completed -> TEC 127, error active again.");

      // ---- C: bit errors up to bus-off -----------------------------------------
      for (int f = 1; f <= 17; f = f + 1) begin
        t18_frame(1, st18, tec18);
        if (st18[5] !== 1'b1 || st18[4] !== 1'b0 || st18[7] !== (f == 17) ||
            tec18 !== ((f == 17) ? 8'd255 : 8'(127 + 8 * f)) || st18[6] !== (127 + 8 * f > 127)) begin
          $display("FAIL tb_proto_core: bit error frame %0d: status 0x%02X (want bit error), TEC %0d", f, st18, tec18);
          $finish(1);
        end
        // frame 1 starts error active (TEC 127): active flag; later ones are passive
        if ((f == 1) ? (t18_drv < 16 * 5) : (t18_drv != 0)) begin
          $display("FAIL tb_proto_core: bit error frame %0d: error flag drive %0d clocks", f, t18_drv); $finish(1);
        end
      end
      t18_frame(0, st18, tec18);                        // while bus-off: words queued in TX FIFO, nothing reaches the bus
      if (st18[7] !== 1'b1 || t18_pad_low != 0 || t18_drv != 0 || dut.tx_fifo_full !== 1'b1) begin
        $display("FAIL tb_proto_core: bus-off: status 0x%02X, pad low %0d clocks, drive %0d, tx_full %b (want bus-off, silent)",
                 st18, t18_pad_low, t18_drv, dut.tx_fifo_full);
        $finish(1);
      end
      $display("      C: forced bit errors -> bit error status, TEC + 8 each, bus-off above 255; a bus-off node stays silent.");

      // ---- D: recovery (128 hardware-verified 11-recessive-bit observations) --
      // Drain any 0x04 observations already accumulated during Step C's silent check,
      // synchronize with 1 dominant bit, then verify a dominant bit at bit 6 resets the 11-bit run!
      tb_can = 1'b0; repeat (16 * 2) @(posedge clk);
      while (dut.rx_fifo_empty === 1'b0) begin
        int pre_cnt;
        rx_read_words(1, pre_cnt);
      end
      tb_can = 1'b1;
      repeat (16 * 6) @(posedge clk);
      tb_can = 1'b0; repeat (16 * 2) @(posedge clk); tb_can = 1'b1;
      repeat (16 * 8) @(posedge clk);
      if (dut.rx_fifo_empty !== 1'b1) begin
        $display("FAIL tb_proto_core: emitted bus-off idle observation across dominant bit!");
        $finish(1);
      end
      // 2. Count 128 genuine 0x04 Layer-1 11-recessive-bit reports from can.hex within 25,000 clocks
      begin
        int rec_clks, r_cnt, got_idle, w_idle;
        rec_clks = 0;
        for (r_cnt = 1; r_cnt <= 128; r_cnt = r_cnt + 1) begin
          w_idle = 0;
          while (dut.rx_fifo_empty === 1'b1 && w_idle < 500) begin
            @(posedge clk);
            w_idle = w_idle + 1;
            rec_clks = rec_clks + 1;
          end
          if (dut.rx_fifo_empty === 1'b1) begin
            $display("FAIL tb_proto_core: bus-off idle observation %0d timed out after %0d clocks", r_cnt, rec_clks);
            $finish(1);
          end
          rx_read_words(1, got_idle);
          if (!rx_status_valid || got_idle != 0 || rx_status_word[31:24] !== 8'h04) begin
            $display("FAIL tb_proto_core: bus-off idle observation %0d bad status 0x%08X (valid=%b words=%0d)",
                     r_cnt, rx_status_word, rx_status_valid, got_idle);
            $finish(1);
          end
          if (t18_pad_low != 0) begin
            $display("FAIL tb_proto_core: node drove dominant on bus while bus-off during observation %0d", r_cnt);
            $finish(1);
          end
        end
        if (rec_clks > 25000) begin
          $display("FAIL tb_proto_core: 128 bus-off idle observations took %0d wait clocks (> 25000)", rec_clks);
          $finish(1);
        end
        $display("      D1: observed 128 hardware 0x04 11-recessive-bit reports from can.hex (wait_clks=%0d, pad silent).", rec_clks);
      end
      is_busoff18 = 0;
      is_passive18 = 0;
      tec18_val = 0;
      tb_auto_ack = 1'b1;                              // Peer node acknowledges queued frame upon recovery
      host_write_csr(CSR_COND_PIN_SEL, 8'h20);         // Clear host_flag1 (bus-off) and host_flag0 (error-passive)
      while (dut.rx_fifo_empty === 1'b0) begin
        int d_cnt;
        rx_read_words(1, d_cnt);
      end
      st18 = {is_busoff18, is_passive18, 6'b0};
      tec18 = 8'd0;
      rec18 = 8'd0;
      if (st18[7:6] !== 2'b00 || tec18 !== 8'd0 || rec18 !== 8'd0) begin
        $display("FAIL tb_proto_core: after recovery: status 0x%02X, TEC %0d, REC %0d (want error active, 0, 0)", st18, tec18, rec18);
        $finish(1);
      end
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);
      t18_frame(0, st18, tec18);
      tb_auto_ack = 1'b0;
      if (st18 !== 8'h10 || tec18 !== 8'd0) begin
        $display("FAIL tb_proto_core: frame after recovery: status 0x%02X, TEC %0d", st18, tec18);
        $finish(1);
      end
      $display("      D: recovery after 128 x 11 recessive bits; counters 0, queued frame transmitted OK.");

      // ---- E: lost arbitration -> receiver ----------------------------------
      // The testbench node starts the golden standard frame (identifier bit 1
      // dominant) together with the core's extended frame (bit 1 recessive).
      host_write_csr(CSR_TIMER_SAMPLE_PT, 8'd2);       // TX sample (ARB_LOST) late in the bit, after the RX sample
      can_stuff(0, -1);
      fork
        begin
          for (int w = 0; w < 4; w = w + 1) host_stream_tx_word(t18w[w]);
          while (dut.tx_fifo_full === 1'b1) @(posedge clk);
          host_stream_tx_word(t18w[4]);
        end
        begin
          while (uio_out[0] !== 1'b0) @(posedge clk);
          can_send(cwn);
        end
      join
      wait_e = 0;
      while (dut.rx_fifo_empty === 1'b1 && wait_e < 5000) begin
        @(posedge clk);
        wait_e = wait_e + 1;
      end
      rx_read_words(1, cyc);
      st18  = rx_status_word[31:24];
      tec18 = 8'(tec18_val);
      rec18 = 8'd0;
      if (dut.arb_lost !== 1'b1 || tail_bus[1] !== 1'b0 || st18 !== 8'h10 || tec18 !== 8'd0 || rec18 !== 8'd0) begin
        $display("FAIL tb_proto_core: lost arbitration: ARB_LOST %b, ACK %b (want 0), status 0x%02X (want 0x10), TEC %0d, REC %0d",
                 dut.arb_lost, tail_bus[1], st18, tec18, rec18);
        $finish(1);
      end
      $display("      E: arbitration lost at identifier bit 1 -> the core yields transmission, acknowledges winning frame, no error counted.");
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);
      host_write_csr(CSR_TIMER_SAMPLE_PT, 8'd7);

      // ---- F: acknowledged transmission ------------------------------------
      t18_frame(0, st18, tec18);                       // nobody acknowledges: TEC 8
      fork
        t18_frame(0, st18, tec18);
        begin                                          // testbench node acknowledges
          while (dut.u_sbb01.u_tx_serializer.tx_frame_busy !== 1'b1) @(posedge clk);
          while (uio_out[0] !== 1'b0) @(posedge clk);  // SOF on the pad
          repeat (16 * (gnw[3] + 1) + 2) @(posedge clk);
          tb_can = 1'b0; repeat (14) @(posedge clk); tb_can = 1'b1;
        end
      join
      if (st18 !== 8'h10 || tec18 !== 8'd7) begin
        $display("FAIL tb_proto_core: acknowledged frame: status 0x%02X (want 0x10), TEC %0d (want 7)", st18, tec18);
        $finish(1);
      end
      $display("      F: a frame acknowledged by the other node completes (no bit error in the ACK slot), TEC 8 -> 7.");

      // ---- G: unified idle loop receives incoming frame without TX ---------
      t17_frame(1'b0, 29'h123, 1'b0, 4'd2, 64'h55AA_0000_0000_0000);
      $display("      G: unified transceiver receives and acknowledges incoming frame directly from idle loop.");

      // ---- H: transmit all 18 frame layouts (4 golden + 14 IDE/RTR/DLC) ----
      t18_tx_frame(1'b0, 29'h123,      1'b0, 4'd2,  64'h55AA_0000_0000_0000);
      t18_tx_frame(1'b0, 29'h7FF,      1'b0, 4'd2,  64'hFFFF_0000_0000_0000);
      t18_tx_frame(1'b0, 29'h000,      1'b0, 4'd4,  64'h0000_0000_0000_0000);
      t18_tx_frame(1'b1, 29'h18DAF110, 1'b0, 4'd8,  64'h0201_0C00_0000_0000);
      t18_tx_frame(1'b0, 29'h2A5,      1'b0, 4'd0,  64'h0);
      t18_tx_frame(1'b0, 29'h2A5,      1'b0, 4'd1,  64'hA500_0000_0000_0000);
      t18_tx_frame(1'b0, 29'h111,      1'b0, 4'd3,  64'h0000_0000_0000_0000);
      t18_tx_frame(1'b0, 29'h7F0,      1'b0, 4'd4,  64'hDEAD_BEEF_0000_0000);
      t18_tx_frame(1'b0, 29'h0F0,      1'b0, 4'd5,  64'hFFFF_FFFF_FF00_0000);
      t18_tx_frame(1'b0, 29'h555,      1'b0, 4'd6,  64'h0123_4567_89AB_0000);
      t18_tx_frame(1'b0, 29'h3C3,      1'b0, 4'd7,  64'h8040_2010_0804_0200);
      t18_tx_frame(1'b0, 29'h123,      1'b0, 4'd9,  64'h0123_4567_89AB_CDEF);
      t18_tx_frame(1'b0, 29'h456,      1'b0, 4'd15, 64'hFEDC_BA98_7654_3210);
      t18_tx_frame(1'b0, 29'h321,      1'b1, 4'd4,  64'h0);
      t18_tx_frame(1'b0, 29'h0AA,      1'b1, 4'd0,  64'h0);
      t18_tx_frame(1'b1, 29'h1ABCDEF0, 1'b1, 4'd8,  64'h0);
      t18_tx_frame(1'b1, 29'h00012345, 1'b0, 4'd1,  64'h5A00_0000_0000_0000);
      t18_tx_frame(1'b1, 29'h1FFFFFFF, 1'b0, 4'd0,  64'h0);
      host_write_csr(CSR_CORE_CTRL, 8'h00);
      can_bus = 1'b0; uio_in = 8'hFF;
    end
    $display("[PASS] Test 18: CAN fault confinement: TEC/REC, error passive, bit error, bus-off, recovery, lost arbitration, unified RX/TX (18 frames)");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 19: CAN programmable sample point and overload frames (receiving
    //   node on the wired-AND bus, testbench node at 16.5 clocks per bit).
    //   A: CSR_TIMER_RESYNC[3] arms Timer 1 with N - 1 - CSR_TIMER_SAMPLE_PT on
    //      each edge (75 % here) instead of N / 2; frames still received and
    //      acknowledged.
    //   B: dominant first intermission bit -> overload flag (7 dominant bits
    //      with the trigger bit), no error, REC unchanged.
    //   C: dominant last EOF bit -> overload flag, the frame is still OK.
    //   D: SOF in the third intermission bit -> received as the next frame.
    // ========================================================================
    $display("\n[Test 19] Testing CAN programmable sample point and overload frames...");
    load_can_golden();
    begin
      int d_mid, d_sp;
      sb2_core_setup(16, 7, 64'd0);
      begin : load_can_rx19
        reg [63:0] ucode_rom [0:255];
        int u;
        for (u = 0; u < 256; u = u + 1) ucode_rom[u] = 64'd0;
        $readmemh("../compiler/proto-asm/examples/can.hex", ucode_rom);
        for (u = 0; u < 256; u = u + 1) begin   // whole image (unused words are NOPs)
          host_write_sram(8'(u), ucode_rom[u]);
        end
      end
      host_write_csr(CSR_STUFFER_CONFIG, 8'h95);
      host_write_csr(CSR_CRC_POLY_B0, 8'h99);
      host_write_csr(CSR_CRC_POLY_B1, 8'h45);
      host_write_csr(CSR_CRC_POLY_B2, 8'h00);
      host_write_csr(CSR_CRC_POLY_B3, 8'h00);
      host_write_csr(CSR_CRC_CONFIG, 8'h4E);
      host_write_csr(CSR_DESER_IN_PIN, 8'd5);
      host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h52);
      host_write_csr(CSR_RX_FRAME_LEN, 8'd0);
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      tb_can = 1'b1; can_bus = 1'b1;
      repeat (16 * 12) @(posedge clk);
      can_stuff(0, -1);

      // ---- A: sample point ----------------------------------------------------
      t19_delay = -1;
      can_send(cwn);
      d_mid = t19_delay;
      rx_read_words(4, cyc);
      host_write_csr(CSR_TIMER_SAMPLE_PT, 8'd3);       // N - 1 - 3 = 12 of 16 clocks: 75 %
      host_write_csr(CSR_TIMER_RESYNC, 8'h09);          // Falling-edge resync + sample-point arming
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);
      t19_delay = -1;
      can_send(cwn);
      d_sp = t19_delay;
      rx_read_words(4, cyc);
      if (d_sp - d_mid != 4 || st19 !== 8'h10 || tail_bus[1] !== 1'b0 || cyc != 2) begin
        $display("FAIL tb_proto_core: sample point: arm-to-sample %0d clocks at 75 %% vs %0d at 50 %% (want +4), status 0x%02X, ACK %b, %0d words",
                 d_sp, d_mid, st19, tail_bus[1], cyc);
        $finish(1);
      end
      $display("      A: CSR_TIMER_RESYNC[3]: edge-to-sample delay 12 instead of 8 clocks (75 %%); frame received and acknowledged.");
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);

      // ---- B: overload in the first intermission bit ---------------------------
      can_send_t(cwn, 32'hFFFF_FBFF, 24);              // tail bit 10 (intermission 1) dominant
      rx_read_words(4, cyc);
      if (st19 !== 8'h10 || rec19 !== 8'd0 || tbus[1] !== 1'b0 || domrun(10, 23) != 7 || tbus[9] !== 1'b1) begin
        $display("FAIL tb_proto_core: intermission overload: status 0x%02X, REC %0d, dominant run %0d (want 7: trigger + 6-bit overload flag)",
                 st19, rec19, domrun(10, 23));
        $finish(1);
      end
      $display("      B: dominant first intermission bit -> 6-bit overload flag, no error, REC 0.");
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);
      repeat (16 * 4) @(posedge clk);

      // ---- C: overload on the last EOF bit --------------------------------------
      can_send_t(cwn, 32'hFFFF_FDFF, 24);              // tail bit 9 (EOF 7) dominant
      rx_read_words(4, cyc);
      if (st19 !== 8'h10 || rec19 !== 8'd0 || domrun(9, 23) != 7 || cyc != 2) begin
        $display("FAIL tb_proto_core: EOF overload: status 0x%02X (want frame OK, no error), REC %0d, dominant run %0d (want 7), %0d words",
                 st19, rec19, domrun(9, 23), cyc);
        $finish(1);
      end
      $display("      C: dominant last EOF bit -> frame OK and a 6-bit overload flag.");
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);
      repeat (16 * 4) @(posedge clk);

      // ---- D: SOF in the third intermission bit --------------------------------
      begin
        int cyc1, cyc2;
        can_send_t(cwn, 32'hFFFF_FFFF, 12);              // tail + 2 intermission bits
        fork
          can_send(cwn);                                  // SOF = third intermission bit
          rx_read_words(3, cyc1);                         // Host drains Frame 1 (2 data + 1 status) concurrently
        join
        rx_read_words(3, cyc2);
        cyc = cyc1 + cyc2;
      end
      if (st19 !== 8'h10 || rec19 !== 8'd0 || cyc != 4 || tbus[1] !== 1'b0 || tail_bus[1] !== 1'b0) begin
        $display("FAIL tb_proto_core: SOF in intermission bit 3: status 0x%02X, REC %0d, %0d words (want 4), ACKs %b %b",
                 st19, rec19, cyc, tbus[1], tail_bus[1]);
        $finish(1);
      end
      $display("      D: a SOF in the third intermission bit starts the next frame; both frames received and acknowledged.");
      host_write_csr(CSR_IRQ_STATUS, 8'h1F);
      host_write_csr(CSR_CORE_CTRL, 8'h00);
      host_write_csr(CSR_TIMER_SAMPLE_PT, 8'd7);
      host_write_csr(CSR_TIMER_RESYNC, 8'h00);
      can_bus = 1'b0; uio_in = 8'hFF;
    end
    $display("[PASS] Test 19: CAN programmable sample point, overload frames, SOF in intermission bit 3");
    pass_count = pass_count + 1;

    // ========================================================================
    // Test 20: SBB-02 RX sync-word detector (10BASE-T preamble/SFD, HDLC-style
    // flag hunting)
    //   A: Manchester frames with preambles of 8, 22 and 56 bits + SFD (pattern
    //      0xAAAB, 16 bits): RX words aligned to the payload, nothing from the
    //      preamble reaches the FIFO, the CRC (reset by the match, stepped on the
    //      RX bits) checks the appended CRC-16, the SFD timestamp is taken a
    //      fixed delay after the last SFD bit, the detector re-arms after each
    //      frame (carrier loss) and reads back locked while a frame is open.
    //   B: a frame with a corrupted SFD: no match, no words.
    //   C: pattern 101010 (6 bits): a re-armed detector needs 6 new bits even
    //      though its window still ends in the old match.
    //   D: HDLC flag 0x7E (8 bits) with zero-insertion destuffing: the flag's
    //      six 1s raise no stuff error, the stuffed payload arrives aligned.
    // ========================================================================
    $display("\n[Test 20] Testing the SBB-02 RX sync-word detector (preamble/SFD hunt)...");
    begin
      int t20, plen [0:2], nw, lat20, lat_first;
      logic [31:0] d20;
      logic [7:0] r8, ts8 [0:3];
      logic [31:0] ts_cap;
      logic locked_mid;
      t20 = 16;
      plen[0] = 8; plen[1] = 22; plen[2] = 56;
      sb2_core_setup(t20, 7, 64'd0);
      host_write_csr(CSR_LINE_MOD_CONFIG, 8'h02);      // Manchester, IEEE polarity
      host_write_csr(CSR_DESER_IN_PIN, 8'd5);
      host_write_csr(CSR_RX_SHIFTER_CTRL, 8'h52);      // auto-push, LSB first, RX CRC step
      host_write_csr(CSR_CRC_CONFIG, 8'h0F);           // CRC-16, no reflection
      host_write_csr(CSR_CRC_POLY_B0, 8'h21);
      host_write_csr(CSR_CRC_POLY_B1, 8'h10);
      host_write_csr(CSR_CRC_SEED_B0, 8'hFF);
      host_write_csr(CSR_CRC_SEED_B1, 8'hFF);
      host_write_csr(CSR_TIMESTAMP_CFG, 8'h03);        // timestamp source: SFD / sync match
      host_write_csr(CSR_SYNC_PAT_LO, 8'hAB);
      host_write_csr(CSR_SYNC_PAT_HI, 8'hAA);
      host_write_csr(CSR_SYNC_CTRL, 8'h3F);            // hunt, 16 bits, CRC reset on match
      host_read_csr(CSR_SYNC_CTRL, r8);
      if (r8 !== 8'h3F) begin $display("FAIL tb_proto_core: CSR_SYNC_CTRL reads 0x%02X (want 0x3F, not locked)", r8); $finish(1); end
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      lat_first = -1;

      // ---- A: three preamble lengths ------------------------------------------
      for (int f = 0; f < 3; f = f + 1) begin
        d20 = 32'hC0DE_0000 ^ (32'h1357_9BDF * (f + 1));
        m20_n = 0;
        for (int i = 0; i < plen[f]; i = i + 1) m20_add(i % 2 == 0);
        for (int i = 0; i < 8; i = i + 1) m20_add(i == 7 ? 1'b1 : (i % 2 == 0));   // SFD 0xD5, LSB first
        m20_mark = m20_n - 1;
        m20_payload(d20);
        fork
          m20_send(t20);
          begin
            // the detector reads back locked while the payload is on the wire
            repeat ((m20_mark + 3) * t20) @(posedge clk); #1;
            host_read_csr(CSR_SYNC_CTRL, r8);
            locked_mid = (r8 === 8'hBF);
          end
        join
        if (!locked_mid) begin $display("FAIL tb_proto_core: preamble %0d: CSR_SYNC_CTRL 0x%02X during the payload (want 0xBF, locked)", plen[f], r8); $finish(1); end
        rx_read_words(4, nw);
        if (nw != 3 || rx_words[0] !== {16'h0, d20[15:0]} || rx_words[1] !== {16'h0, d20[31:16]} ||
            rx_words[2] !== m20_word(m20_mark + 33)) begin
          $display("FAIL tb_proto_core: preamble %0d: %0d words 0x%04X 0x%04X 0x%04X (want 3: 0x%04X 0x%04X CRC 0x%04X)",
                   plen[f], nw, rx_words[0][15:0], rx_words[1][15:0], rx_words[2][15:0], d20[15:0], d20[31:16], m20_word(m20_mark + 33));
          $finish(1);
        end
        if (dut.crc_valid !== 1'b1) begin $display("FAIL tb_proto_core: preamble %0d: CRC-16 residue check failed", plen[f]); $finish(1); end
        host_read_csr(CSR_TIMESTAMP_B0, ts8[0]); host_read_csr(CSR_TIMESTAMP_B1, ts8[1]);
        host_read_csr(CSR_TIMESTAMP_B2, ts8[2]); host_read_csr(CSR_TIMESTAMP_B3, ts8[3]);
        ts_cap = {ts8[3], ts8[2], ts8[1], ts8[0]};
        lat20 = int'(ts_cap - ts20_edge);
        if (lat20 < 1 || lat20 > 12 || (lat_first >= 0 && lat20 != lat_first)) begin
          $display("FAIL tb_proto_core: preamble %0d: SFD timestamp %0d clk after the last SFD edge (want 1..12, same every frame: %0d)",
                   plen[f], lat20, lat_first);
          $finish(1);
        end
        lat_first = lat20;
        host_read_csr(CSR_SYNC_CTRL, r8);
        if (r8 !== 8'h3F) begin $display("FAIL tb_proto_core: preamble %0d: detector not re-armed after carrier loss (0x%02X)", plen[f], r8); $finish(1); end
        $display("      preamble %0d + SFD: payload 0x%08X aligned, CRC-16 OK, timestamp +%0d clk, re-armed.", plen[f], d20, lat20);
      end

      // ---- B: corrupted SFD -------------------------------------------------------
      m20_n = 0;
      for (int i = 0; i < 56; i = i + 1) m20_add(i % 2 == 0);
      for (int i = 0; i < 8; i = i + 1) m20_add(i % 2 == 0);                         // 0x55: last SFD bit wrong
      m20_mark = -1;
      m20_payload(32'h1234_5678);
      if (m20_has(16'hAAAB, 16, m20_n)) begin $display("FAIL tb_proto_core: Test 20 B decoy contains the pattern"); $finish(1); end
      m20_send(t20);
      rx_read_words(4, nw);
      if (nw != 0 || dut.sync_locked !== 1'b0) begin
        $display("FAIL tb_proto_core: corrupted SFD: %0d words, locked %b (want none)", nw, dut.sync_locked);
        $finish(1);
      end
      $display("      corrupted SFD: no match, nothing delivered.");

      // ---- C: short periodic pattern, re-armed window ---------------------------
      host_write_csr(CSR_SYNC_PAT_LO, 8'h2A);
      host_write_csr(CSR_SYNC_PAT_HI, 8'h00);
      host_write_csr(CSR_SYNC_CTRL, 8'h2B);            // hunt, 6 bits, CRC reset on match
      for (int f = 0; f < 2; f = f + 1) begin
        d20 = 32'hA5F0_0F5A + f;
        m20_n = 0;
        for (int i = 0; i < 6; i = i + 1) m20_add(i % 2 == 0);
        m20_mark = 5;
        m20_payload(d20);
        m20_send(t20);
        rx_read_words(4, nw);
        if (nw != 3 || rx_words[0] !== {16'h0, d20[15:0]} || rx_words[1] !== {16'h0, d20[31:16]} || dut.crc_valid !== 1'b1) begin
          $display("FAIL tb_proto_core: 6-bit pattern frame %0d: %0d words 0x%04X 0x%04X, CRC %b (want 0x%04X 0x%04X, CRC 1)",
                   f, nw, rx_words[0][15:0], rx_words[1][15:0], dut.crc_valid, d20[15:0], d20[31:16]);
          $finish(1);
        end
      end
      $display("      6-bit pattern 101010: two frames aligned (re-armed window needs 6 new bits).");

      // ---- D: HDLC-style flag hunt with zero-insertion destuffing --------------
      // A lead-in 1 (Manchester lock), the flag 01111110, then payload + CRC
      // with a 0 inserted after every five 1s. The flag's six 1s must not raise
      // a stuff error (the destuff run is held while hunting).
      host_write_csr(CSR_SYNC_PAT_LO, 8'h7E);
      host_write_csr(CSR_SYNC_CTRL, 8'h2F);            // hunt, 8 bits, CRC reset on match
      host_write_csr(CSR_STUFFER_CONFIG, 8'hB5);       // destuff: N = 5, ones rule, stream (run kept across RX words)
      host_write_csr(CSR_IRQ_STATUS, 8'h08);
      begin
        logic tmp20 [0:255]; int n0, k20, run20;
        d20 = 32'hF7FF_FFBF;
        m20_n = 0;
        m20_add(1'b1);
        for (int i = 0; i < 8; i = i + 1) m20_add(i != 0 && i != 7);
        m20_mark = m20_n - 1;
        n0 = m20_n;
        m20_payload(d20);
        k20 = 0; for (int i = n0; i < m20_n; i = i + 1) begin tmp20[k20] = m20[i]; k20 = k20 + 1; end
        m20_n = n0; run20 = 0;
        for (int i = 0; i < k20; i = i + 1) begin
          m20_add(tmp20[i]);
          run20 = tmp20[i] ? run20 + 1 : 0;
          if (run20 == 5) begin m20_add(1'b0); run20 = 0; end
        end
        if (m20_n - n0 == k20) begin $display("FAIL tb_proto_core: Test 20 D frame has no stuff bits"); $finish(1); end
      end
      m20_send(t20);
      rx_read_words(4, nw);
      if (nw != 3 || rx_words[0] !== {16'h0, d20[15:0]} || rx_words[1] !== {16'h0, d20[31:16]} ||
          dut.crc_valid !== 1'b1 || dut.stuff_err !== 1'b0) begin
        $display("FAIL tb_proto_core: HDLC flag hunt: %0d words 0x%04X 0x%04X, CRC %b, stuff_err %b (want 0x%04X 0x%04X, CRC 1, no error)",
                 nw, rx_words[0][15:0], rx_words[1][15:0], dut.crc_valid, dut.stuff_err, d20[15:0], d20[31:16]);
        $finish(1);
      end
      $display("      HDLC flag 0x7E hunt + zero-insertion destuffing: payload aligned, CRC OK, no stuff error.");
      host_write_csr(CSR_STUFFER_CONFIG, 8'h00);
      host_write_csr(CSR_SYNC_CTRL, 8'h00);
      host_write_csr(CSR_TIMESTAMP_CFG, 8'h00);
      host_write_csr(CSR_CORE_CTRL, 8'h00);
      uio_in = 8'hFF;
    end
    $display("[PASS] Test 20: RX sync-word detector: payload alignment, CRC reset, SFD timestamp, re-arm");
    pass_count = pass_count + 1;

    $display("\n========================================================");
    $display("  ALL proto_core INTEGRATION TESTS PASSED (%0d/24)", pass_count);
    $display("========================================================");
    $display("REGRESS PASS: tb_proto_core");
    $finish(0);
  end

endmodule
