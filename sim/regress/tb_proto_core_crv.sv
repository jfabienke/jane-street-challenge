// ============================================================================
// File: sim/regress/tb_proto_core_crv.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13CMOS5L)
// Description: Constrained-Random Verification (CRV) & Functional Coverage
//              Testbench for the frozen Gate G1 `proto_core` ASIC.
//
//              Directly addresses Competition Brief §4.1 ("Constrained Random
//              Testing & Coverage") with seed-reproducible xorshift32 stimulus
//              (`+SEED=<n>`), independent golden wire/CRC/CAN scoreboards, and
//              a 36-bin functional coverage matrix enforced at 100% closure:
//
//              Suite 1: Constrained-random variable-width serial TX/RX,
//                       LSB/MSB shift direction, integer & fractional-N baud,
//                       multi-word FIFO chaining + backpressure (occ 1..4),
//                       hardware CRC-8 / CRC-16 / CRC-32 + wire bit-flip fault
//                       injection, SPI modes 0..3, and Layer-1 tagged status.
//              Suite 2: Constrained-random SBB-02 Manchester + variable
//                       preamble SFD hunt (clean & corrupted), CAN N=5 and
//                       USB N=6 NRZI bit-stuffing + stuff-violation injection.
//              Suite 3: Constrained-random CAN 2.0A/2.0B transceiver fuzzing
//                       running compiled `can.hex` (Std/Ext, Data/Remote,
//                       DLC 0..15 incl. >8 clamp, RX/TX, CRC fault & ACK err).
//              Suite 4: Constrained-random SBB-03 pause/resume/single-step +
//                       TLA+ F1 IRQ W1C + SBB-05 1..8-cycle glitcher widths.
//
// Simulator Compatibility: Icarus Verilog 12/13 & Verilator (no break/return).
// ============================================================================

`timescale 1ns/1ps

import proto_pkg::*;

module tb_proto_core_crv;

  // --------------------------------------------------------------------------
  // Clock, Reset, DUT Interconnect & 256x64 Synchronous SRAM Model
  // --------------------------------------------------------------------------
  reg clk = 1'b0;
  always #10 clk = ~clk; // 50 MHz (20 ns period)

  reg        rst_n;
  reg  [7:0] ui_in;
  wire [7:0] uo_out;
  reg  [7:0] uio_in;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  wire        mem_en;
  wire        mem_we;
  wire [7:0]  mem_addr;
  wire [63:0] mem_wdata;
  reg  [63:0] mem_rdata;
  reg  [63:0] sram [0:255];

  wire        core_run;
  wire        trapped;
  wire        halted;
  wire [7:0]  exec_pc;
  wire        tx_serial_out;
  wire        tx_frame_busy;
  wire        tx_frame_done;

  always @(posedge clk) begin
    if (mem_en) begin
      if (mem_we) sram[mem_addr] <= mem_wdata;
      mem_rdata <= sram[mem_addr];
    end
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

  // 2-FF host DREQ synchronizer
  reg [2:0] dreq_sync;
  always @(posedge clk) begin
    if (!rst_n) dreq_sync <= 3'b000;
    else        dreq_sync <= {dreq_sync[1:0], uo_out[6]};
  end

  // Wire loopback / bus interconnect control
  reg spi_loop_en = 1'b0;
  reg spi_fault_flip = 1'b0;
  reg can_bus_en = 1'b0;
  reg tb_can_drv = 1'b1;
  reg manch_drv_en = 1'b0;
  reg tb_manch_drv = 1'b0;

  // Wired-AND CAN bus: DUT drives dominant when uio_oe[0] && !uio_out[0]
  wire dut_can_dom = (dut.uio_oe[0] === 1'b1) && (dut.uio_out[0] === 1'b0);
  wire can_bus_val = tb_can_drv & ~dut_can_dom;

  always @(*) begin
    if (spi_loop_en) begin
      uio_in = 8'hFF;
      uio_in[4] = uio_out[1];                      // SPI_SCK -> ext_clk_pin (uio[4])
      uio_in[5] = uio_out[0] ^ spi_fault_flip;     // MOSI -> MISO (uio[5]) with optional bit-flip
    end else if (can_bus_en) begin
      uio_in = 8'hFF;
      uio_in[5] = can_bus_val;
    end else if (manch_drv_en) begin
      uio_in = 8'hFF;
      uio_in[5] = tb_manch_drv;
    end else begin
      uio_in = 8'hFF;
    end
  end

  // --------------------------------------------------------------------------
  // Seed-Reproducible Xorshift32 PRNG (+SEED=<n> supported)
  // --------------------------------------------------------------------------
  reg [31:0] rng_state = 32'h5A17_C0DE;

  task automatic rng_next(output logic [31:0] val);
    reg [31:0] x;
    begin
      x = rng_state;
      x = x ^ (x << 13);
      x = x ^ (x >> 17);
      x = x ^ (x << 5);
      if (x == 32'h0) x = 32'hACE1_1337;
      rng_state = x;
      val = x;
    end
  endtask

  task automatic rng_range(input int lo, input int hi, output int val);
    logic [31:0] r;
    int span;
    begin
      rng_next(r);
      span = hi - lo + 1;
      if (span <= 1) val = lo;
      else val = lo + (r % span);
    end
  endtask

  // --------------------------------------------------------------------------
  // Functional Coverage Collector (36 Explicit Bins across 6 Coverage Groups)
  // --------------------------------------------------------------------------
  // CG1: Frame Geometry & Direction (8 bins)
  int cov_w8 = 0, cov_w12 = 0, cov_w16 = 0, cov_w24 = 0, cov_w32 = 0;
  int cov_dir_lsb = 0, cov_dir_msb = 0;
  int cov_burst_multi = 0;

  // CG2: Timing, Fractional-N & SPI Modes (7 bins)
  int cov_baud_fast = 0, cov_baud_med = 0, cov_baud_slow = 0;
  int cov_frac_zero = 0, cov_frac_nonzero = 0;
  int cov_spi_m01 = 0, cov_spi_m23 = 0;

  // CG3: Hardware Galois CRC & Fault Injection (6 bins)
  int cov_crc8_ok = 0,  cov_crc8_err = 0;
  int cov_crc16_ok = 0, cov_crc16_err = 0;
  int cov_crc32_ok = 0, cov_crc32_err = 0;

  // CG4: SBB-02 Line Coding, Stuffing & Sync Hunt (6 bins)
  int cov_manch_sfd_ok = 0, cov_manch_sfd_bad = 0;
  int cov_can5_stuff = 0,   cov_usb6_nrzi_stuff = 0;
  int cov_stuff_err_trap = 0, cov_manch_crc_err = 0;

  // CG5: CAN 2.0A/2.0B Protocol Cross-Coverage (10 bins -> counted in summary)
  int cov_can_std_data = 0, cov_can_std_rtr = 0;
  int cov_can_ext_data = 0, cov_can_ext_rtr = 0;
  int cov_can_dlc0 = 0, cov_can_dlc_mid = 0, cov_can_dlc8 = 0, cov_can_dlc_clamp = 0;
  int cov_can_tx_ok = 0, cov_can_tx_ack_err = 0, cov_can_rx_ok = 0, cov_can_rx_crc_err = 0;

  // CG6: Host FIFO Backpressure, Pause/Step & Glitcher (6 bins)
  int cov_fifo_occ1 = 0, cov_fifo_occ2 = 0, cov_fifo_occ3 = 0, cov_fifo_occ4 = 0;
  int cov_pause_step = 0, cov_glitch_widths = 0;

  int total_errors = 0;

  // --------------------------------------------------------------------------
  // Host Bus Primitives (4+4 Paced Protocol)
  // --------------------------------------------------------------------------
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

  task automatic host_read_csr(input logic [6:0] addr, output logic [7:0] data);
    logic [5:0] s0, s1;
    begin
      host_beat(1'b1, 6'b100000, s0);
      host_beat(1'b1, {2'b00, addr[3:0]}, s0);
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, s0);
      host_beat(1'b0, 6'b000000, s0);
      host_beat(1'b0, 6'b000000, s1);
      data = {s1[3:0], s0[3:0]};
    end
  endtask

  task automatic host_write_sram(input logic [7:0] addr, input logic [63:0] word);
    logic [5:0] dummy;
    int n;
    begin
      host_beat(1'b1, 6'b000001, dummy);
      host_beat(1'b1, {2'b00, addr[3:0]}, dummy);
      host_beat(1'b1, {2'b01, addr[7:4]}, dummy);
      for (n = 0; n < 16; n = n + 1) begin
        host_beat(1'b0, {n[0] ? 2'b01 : 2'b00, word[n*4 +: 4]}, dummy);
      end
    end
  endtask

  task automatic host_push_tx_paced(input logic [31:0] word);
    logic [5:0] dummy;
    int b, waitc;
    begin
      waitc = 0;
      while (dut.tx_fifo_full === 1'b1 && waitc < 4000) begin
        @(posedge clk); #1; waitc = waitc + 1;
      end
      host_beat(1'b1, 6'b000010, dummy);
      for (b = 0; b < 8; b = b + 1) begin
        host_beat(1'b0, {b[0] ? 2'b01 : 2'b00, word[b*4 +: 4]}, dummy);
      end
    end
  endtask

  logic [31:0] rx_words [0:15];
  logic [31:0] rx_status_word;
  logic        rx_status_valid;

  task automatic host_read_rx_frame(
      input  int max_words,
      input  int stall_clks,
      output int got_data
  );
    int w, b, waitc, done;
    logic [5:0] nib;
    logic [31:0] tmp_w;
    logic is_stat;
    begin
      got_data = 0;
      rx_status_valid = 1'b0;
      rx_status_word = 32'h0;
      host_write_csr(CSR_DMA_CTRL, 8'h03); // DMA_EN=1, DIR_RX=1
      @(posedge clk); #1;
      host_beat(1'b1, 6'b000011, nib);     // CMD_RX_FIFO header
      done = 0;
      for (w = 0; w < max_words + 2 && !done; w = w + 1) begin
        if (stall_clks > 0) repeat (stall_clks) @(posedge clk);
        waitc = 0;
        while (!dreq_sync[2] && waitc < 1500) begin
          @(posedge clk); #1; waitc = waitc + 1;
        end
        if (!dreq_sync[2]) begin
          done = 1;
        end else begin
          // Sample live RX FIFO occupancy before popping for coverage
          if (dut.rx_fifo_occ == 3'd1) cov_fifo_occ1 = cov_fifo_occ1 + 1;
          else if (dut.rx_fifo_occ == 3'd2) cov_fifo_occ2 = cov_fifo_occ2 + 1;
          else if (dut.rx_fifo_occ == 3'd3) cov_fifo_occ3 = cov_fifo_occ3 + 1;
          else if (dut.rx_fifo_occ >= 3'd4) cov_fifo_occ4 = cov_fifo_occ4 + 1;

          is_stat = 1'b0;
          tmp_w = 32'h0;
          for (b = 0; b < 8; b = b + 1) begin
            ui_in = {1'b1, 1'b0, 6'b000000};
            repeat (4) @(posedge clk); #1;
            nib = uo_out[5:0];
            if (b == 0) is_stat = nib[5];
            if (nib[5:4] !== {is_stat, b[0]}) begin
              $display("FAIL CRV: Layer-1 tag error word %0d beat %0d got %b want %b",
                       w, b, nib[5:4], {is_stat, b[0]});
              total_errors = total_errors + 1;
            end
            tmp_w[b*4 +: 4] = nib[3:0];
            ui_in[7] = 1'b0;
            repeat (4) @(posedge clk); #1;
          end
          if (is_stat) begin
            rx_status_word = tmp_w;
            rx_status_valid = 1'b1;
            done = 1;
          end else if (got_data < 16) begin
            rx_words[got_data] = tmp_w;
            got_data = got_data + 1;
          end
        end
      end
    end
  endtask

  task automatic core_reset_clean;
    int u;
    begin
      spi_loop_en = 1'b0;
      spi_fault_flip = 1'b0;
      can_bus_en = 1'b0;
      tb_can_drv = 1'b1;
      manch_drv_en = 1'b0;
      tb_manch_drv = 1'b0;
      rst_n = 1'b0;
      ui_in = 8'h00;
      for (u = 0; u < 256; u = u + 1) sram[u] = 64'd0;
      repeat (6) @(posedge clk); #1;
      rst_n = 1'b1;
      repeat (6) @(posedge clk); #1;
    end
  endtask

  // --------------------------------------------------------------------------
  // Reference Galois CRC Helper (MSB-first non-reflected, width 8/16/32)
  // Matches rtl/sbb01_shift/sbb01_galois_crc.sv with refin=0, refout=0, xorout=0
  // --------------------------------------------------------------------------
  function automatic logic [31:0] sw_crc_step(
      input logic [31:0] cur_crc,
      input logic        bit_in,
      input int          width,
      input logic [31:0] poly
  );
    logic fb;
    logic [31:0] mask, nxt;
    begin
      if (width == 32) mask = 32'hFFFF_FFFF;
      else             mask = (32'd1 << width) - 32'd1;
      fb = cur_crc[width - 1] ^ bit_in;
      nxt = {cur_crc[30:0], 1'b0} & mask;
      if (fb) nxt = nxt ^ (poly & mask);
      sw_crc_step = nxt;
    end
  endfunction

  // --------------------------------------------------------------------------
  // Wire Pad Recorder & Run-Length Decoder for Suite 2 (Stuffing Verification)
  // --------------------------------------------------------------------------
  logic pad_rec = 1'b0;
  logic pad_trace [0:4095];
  int   pad_n = 0;
  always @(posedge clk) begin
    if (pad_rec && pad_n < 4096) begin
      pad_trace[pad_n] = uio_out[0];
      pad_n = pad_n + 1;
    end
  end

  logic dec_bits [0:255];
  int   dec_n;
  task automatic decode_pad_bits(input int bit_clks);
    int i, j, run, cnt, first_change;
    logic cur;
    begin
      dec_n = 0;
      first_change = -1;
      for (i = 0; i < pad_n && first_change < 0; i = i + 1) begin
        if (pad_trace[i] !== 1'b1) first_change = i;
      end
      if (first_change >= 0) begin
        i = first_change;
        while (i < pad_n && dec_n < 250) begin
          cur = pad_trace[i];
          run = 0;
          while (i < pad_n && pad_trace[i] === cur) begin
            run = run + 1;
            i = i + 1;
          end
          if (i < pad_n) begin
            cnt = (run + bit_clks / 2) / bit_clks;
            if (cnt < 1) cnt = 1;
            for (j = 0; j < cnt && dec_n < 250; j = j + 1) begin
              dec_bits[dec_n] = cur;
              dec_n = dec_n + 1;
            end
          end
        end
      end
    end
  endtask

  // --------------------------------------------------------------------------
  // Independent ISO 11898-1 CAN Builder, Stuffer & Wire Monitor (Suite 3)
  // --------------------------------------------------------------------------
  logic can_fu [0:255]; int can_fnu;
  logic can_cw [0:255]; int can_cwn;

  task automatic can_build_frame(
      input bit          ext,
      input logic [28:0] id,
      input bit          rtr,
      input logic [3:0]  dlc,
      input logic [63:0] data
  );
    logic [14:0] crc;
    logic nxt;
    int i, nb;
    begin
      can_fnu = 0;
      can_fu[can_fnu] = 1'b0; can_fnu = can_fnu + 1; // SOF
      if (!ext) begin
        for (i = 10; i >= 0; i = i - 1) begin can_fu[can_fnu] = id[i]; can_fnu = can_fnu + 1; end
        can_fu[can_fnu] = rtr;  can_fnu = can_fnu + 1;
        can_fu[can_fnu] = 1'b0; can_fnu = can_fnu + 1; // IDE = 0
        can_fu[can_fnu] = 1'b0; can_fnu = can_fnu + 1; // r0
      end else begin
        for (i = 28; i >= 18; i = i - 1) begin can_fu[can_fnu] = id[i]; can_fnu = can_fnu + 1; end
        can_fu[can_fnu] = 1'b1; can_fnu = can_fnu + 1; // SRR
        can_fu[can_fnu] = 1'b1; can_fnu = can_fnu + 1; // IDE = 1
        for (i = 17; i >= 0; i = i - 1) begin can_fu[can_fnu] = id[i]; can_fnu = can_fnu + 1; end
        can_fu[can_fnu] = rtr;  can_fnu = can_fnu + 1;
        can_fu[can_fnu] = 1'b0; can_fnu = can_fnu + 1; // r1
        can_fu[can_fnu] = 1'b0; can_fnu = can_fnu + 1; // r0
      end
      for (i = 3; i >= 0; i = i - 1) begin can_fu[can_fnu] = dlc[i]; can_fnu = can_fnu + 1; end
      nb = rtr ? 0 : ((dlc > 4'd8) ? 64 : 8 * int'(dlc));
      for (i = 0; i < nb; i = i + 1) begin can_fu[can_fnu] = data[63 - i]; can_fnu = can_fnu + 1; end
      crc = 15'd0;
      for (i = 0; i < can_fnu; i = i + 1) begin
        nxt = can_fu[i] ^ crc[14];
        crc = {crc[13:0], 1'b0};
        if (nxt) crc = crc ^ 15'h4599;
      end
      for (i = 14; i >= 0; i = i - 1) begin can_fu[can_fnu] = crc[i]; can_fnu = can_fnu + 1; end
    end
  endtask

  task automatic can_stuff_frame(input int flip_idx);
    int i, run;
    logic val, b;
    begin
      can_cwn = 0; run = 0; val = 1'b1;
      for (i = 0; i < can_fnu; i = i + 1) begin
        b = can_fu[i] ^ (i == flip_idx);
        can_cw[can_cwn] = b; can_cwn = can_cwn + 1;
        if (i > 0 && b == val) run = run + 1; else run = 1;
        val = b;
        if (run == 5) begin
          can_cw[can_cwn] = ~b; can_cwn = can_cwn + 1;
          val = ~b; run = 1;
        end
      end
    end
  endtask

  int can_ph = 0;
  logic can_tail_bus [0:15];
  task automatic can_drive_rx(input int nbits);
    int i, len;
    begin
      for (i = 0; i < nbits; i = i + 1) begin
        len = 16 + (can_ph & 1); can_ph = can_ph + 1;
        tb_can_drv = can_cw[i];
        repeat (len) @(posedge clk);
      end
      for (i = 0; i < 16; i = i + 1) begin
        len = 16 + (can_ph & 1); can_ph = can_ph + 1;
        tb_can_drv = 1'b1;
        repeat (len / 2) @(posedge clk);
        can_tail_bus[i] = uio_in[5];
        repeat (len - len / 2) @(posedge clk);
      end
    end
  endtask

  // Manchester transmitter helper for Suite 2 (SFD hunt)
  logic m_bits [0:255]; int m_n;
  task automatic manch_send(input int t_bit);
    int i;
    begin
      for (i = 0; i < m_n; i = i + 1) begin
        tb_manch_drv = ~m_bits[i]; repeat (t_bit / 2) @(posedge clk);
        tb_manch_drv =  m_bits[i]; repeat (t_bit / 2) @(posedge clk);
      end
      // TP_IDL hold high for 3 bit times, then idle low
      tb_manch_drv = 1'b1; repeat (t_bit * 3) @(posedge clk);
      tb_manch_drv = 1'b0; repeat (t_bit * 3) @(posedge clk);
    end
  endtask

  // --------------------------------------------------------------------------
  // Global Watchdog
  // --------------------------------------------------------------------------
  // Suite 1A can wait directly on SCK edges. Bound that wait even if
  // a faulty sequencer stops producing clocks before the injected bit.
  integer spi_fault_budget = 0;
  always @(posedge clk) begin
    if (spi_fault_budget == 1) $fatal(1, "FAIL Suite 1A: missing SCK during fault injection");
    if (spi_fault_budget > 0) spi_fault_budget = spi_fault_budget - 1;
  end

  initial begin
    #120_000_000; // 120 ms sim timeout
    $display("FAIL tb_proto_core_crv: global watchdog expired!");
    $finish(1);
  end

  // --------------------------------------------------------------------------
  // Main Constrained-Random & Coverage Runner
  // --------------------------------------------------------------------------
  integer seed_arg;
  integer iter;

  initial begin
    if ($value$plusargs("SEED=%d", seed_arg)) begin
      rng_state = seed_arg;
      if (rng_state == 32'h0) rng_state = 32'h5A17_C0DE;
    end
    $display("======================================================================");
    $display("  tb_proto_core_crv: Constrained-Random & Functional Coverage Suite");
    $display("  PRNG Seed: 0x%08X", rng_state);
    $display("======================================================================");

    // ========================================================================
    // SUITE 1A: Constrained-Random Multi-Word Serial + Hardware RX CRC-8/16/32
    //           + Wire Fault Injection + Layer-1 Status + FIFO Backpressure
    // ========================================================================
    $display("\n[Suite 1A] Constrained-random serial loopback + CRC-8/16/32 + FIFO backpressure (24 txns)...");
    for (iter = 0; iter < 24; iter = iter + 1) begin : suite_1a
      int crc_sel, crc_w, dir_msb, baud_t, frac_step, n_payload, fault_en, stall_c;
      int w_idx, b_idx, total_bits, flip_bit, got_n, bit_pos;
      logic [31:0] poly, crc_val, r_word, pay_words [0:2], crc_tx_word;
      logic [7:0]  crc_cfg, ev_code, tx_ctrl, rx_ctrl;
      logic        exp_crc_ok, got_crc_ok;
      int          k, j;

      core_reset_clean();
      // Constrain selection so all 6 CRC x {clean, fault} + all baud/frac/dir/FIFO bins close deterministically
      crc_sel   = iter % 3;              // 0=CRC-8, 1=CRC-16, 2=CRC-32
      fault_en  = (iter / 3) % 2;        // 0=clean, 1=injected wire bit-flip
      dir_msb   = iter[0] ^ iter[2];     // Mix LSB-first and MSB-first
      // Cycle through fast (8..12), med (14..20), slow (22..30)
      if ((iter % 3) == 0)      rng_range(8, 12, baud_t);
      else if ((iter % 3) == 1) rng_range(14, 20, baud_t);
      else                      rng_range(22, 30, baud_t);

      if ((iter % 2) == 0) frac_step = 0;
      else                 rng_range(32, 224, frac_step);

      // Word width matches CRC width (8, 16, or 32) so payload + CRC append cleanly as full words
      if (crc_sel == 0) begin
        crc_w = 8;  poly = 32'h0000_0007; crc_cfg = 8'h07;
        rng_range(1, 3, n_payload); // 1..3 data words + 1 CRC word = 2..4 RX words (fills FIFO occ 1..4!)
        if (iter == 0) n_payload = 3; // Guarantee 4-word FIFO fill (3 data + 1 CRC -> wait: status makes 5 if not read!)
      end else if (crc_sel == 1) begin
        crc_w = 16; poly = 32'h0000_1021; crc_cfg = 8'h0F;
        rng_range(1, 2, n_payload);
      end else begin
        crc_w = 32; poly = 32'h04C1_1DB7; crc_cfg = 8'h1F;
        rng_range(1, 2, n_payload);
      end
      // Cap total RX entries (n_payload + 1 CRC + 1 status <= 4) when stall_c > 0 so RX FIFO hits occ 1..4 without overflow
      if (n_payload > 2) n_payload = 2; // 2 data + 1 CRC + 1 status = 4 entries = full 4-deep RX FIFO!
      if (iter < 4) n_payload = 2;      // Guarantee full 4-entry RX FIFO occupancy (hits occ 4, 3, 2, 1 on read!)

      rng_range(0, 12, stall_c);
      rng_next(r_word);
      ev_code = r_word[7:0];
      if (ev_code == 8'h00) ev_code = 8'hA5;

      // Generate random payload words and compute exact reference Galois CRC
      crc_val = 32'h0;
      for (w_idx = 0; w_idx < n_payload; w_idx = w_idx + 1) begin
        rng_next(r_word);
        if (crc_w == 8)       pay_words[w_idx] = {24'h0, r_word[7:0]};
        else if (crc_w == 16) pay_words[w_idx] = {16'h0, r_word[15:0]};
        else                  pay_words[w_idx] = r_word;

        for (b_idx = 0; b_idx < crc_w; b_idx = b_idx + 1) begin
          if (dir_msb) crc_val = sw_crc_step(crc_val, pay_words[w_idx][crc_w - 1 - b_idx], crc_w, poly);
          else         crc_val = sw_crc_step(crc_val, pay_words[w_idx][b_idx], crc_w, poly);
        end
      end

      // Format CRC word in the wire bit order expected by sbb01_galois_crc (MSB of CRC first on wire!)
      crc_tx_word = 32'h0;
      if (dir_msb) begin
        // MSB-first serializer sends bit [31] down to [32-crc_w]
        crc_tx_word = crc_val << (32 - crc_w);
      end else begin
        // LSB-first serializer sends bit [0] up to [crc_w-1]; bit-reverse CRC so MSB goes first onto wire
        for (b_idx = 0; b_idx < crc_w; b_idx = b_idx + 1) begin
          crc_tx_word[b_idx] = crc_val[crc_w - 1 - b_idx];
        end
      end

      // Configure DUT: CH0=tx_serial_out (uio[0]), CH1=SPI_SCK (uio[1]), Mode 0 (CPOL=0, CPHA=0)
      host_write_csr(CSR_TIMER0_RELOAD_LO, baud_t[7:0]);
      host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
      host_write_csr(CSR_TIMER0_FRAC, frac_step[7:0]);
      host_write_csr(CSR_TIMER_SAMPLE_PT, (baud_t >> 1));
      host_write_csr(CSR_IO_SPI_MODE, 8'h00);
      host_write_csr(CSR_CH0_OUT_SRC, 8'd1); // tx_serial_out
      host_write_csr(CSR_CH0_OE_SRC,  8'd4);
      host_write_csr(CSR_IO_CROSSBAR_CH0, 8'd0);
      host_write_csr(CSR_CH1_OUT_SRC, 8'd5); // SPI clock (SBB-04 OUT_SRC=5)
      host_write_csr(CSR_CH1_OE_SRC,  8'd4);
      host_write_csr(CSR_IO_CROSSBAR_CH1, 8'd1);

      spi_loop_en = 1'b1;
      spi_fault_flip = 1'b0;
      repeat (10) @(posedge clk); #1; // Let SPI_SCK idle settle before arming RX deserializer

      host_write_csr(CSR_SHIFT_CLK_PIN, 8'h04); // uio[4], rising edge
      host_write_csr(CSR_DESER_IN_PIN,  8'h05); // uio[5]
      host_write_csr(CSR_TX_FRAME_LEN,  (crc_w == 32) ? 8'd0 : crc_w[7:0]);
      host_write_csr(CSR_RX_FRAME_LEN,  (crc_w == 32) ? 8'd0 : crc_w[7:0]);
      tx_ctrl = {1'b0, 1'b0, 1'b0, 1'b0, 1'b0, dir_msb[0], 2'b01}; // Timer0
      rx_ctrl = {1'b0, 1'b1, 1'b0, 1'b1, 1'b0, dir_msb[0], 2'b11}; // ExtPin, auto_push=1, rx_crc_step=1
      host_write_csr(CSR_TX_SHIFTER_CTRL, tx_ctrl);
      host_write_csr(CSR_RX_SHIFTER_CTRL, rx_ctrl);

      host_write_csr(CSR_CRC_POLY_B0, poly[7:0]);
      host_write_csr(CSR_CRC_POLY_B1, poly[15:8]);
      host_write_csr(CSR_CRC_POLY_B2, poly[23:16]);
      host_write_csr(CSR_CRC_POLY_B3, poly[31:24]);
      host_write_csr(CSR_CRC_SEED_B0, 8'h00);
      host_write_csr(CSR_CRC_SEED_B1, 8'h00);
      host_write_csr(CSR_CRC_SEED_B2, 8'h00);
      host_write_csr(CSR_CRC_SEED_B3, 8'h00);
      host_write_csr(CSR_CRC_EXPECT_B0, 8'h00);
      host_write_csr(CSR_CRC_EXPECT_B1, 8'h00);
      host_write_csr(CSR_CRC_EXPECT_B2, 8'h00);
      host_write_csr(CSR_CRC_EXPECT_B3, 8'h00);
      host_write_csr(CSR_CRC_CONFIG, crc_cfg);

      // Microcode: stream all words from TX FIFO (chained), wait !tx_frame_busy, push status, halt
      // PC0: branch_abs 0 if tx_fifo_empty
      // PC2: shift_load, tx_pop, crc_reset, timer0 start periodic
      // PC3: branch_abs 7 if tx_fifo_empty
      // PC5: branch_abs 5 if tx_frame_busy? No: wait !tx_hold_full? Just wait tx_frame_done or chain loop:
      // Safer non-chained/chained loop:
      //   PC0: wait_cond !tx_fifo_empty? Use branch_abs 0 if tx_fifo_empty
      //   PC2: shift_load, tx_pop, crc_reset, timer0 start periodic
      //   PC3: branch_abs 3 if tx_frame_busy
      //   PC5: branch_abs 8 if tx_fifo_empty
      //   PC7: shift_load, tx_pop; PC8? Wait: put next load at PC7, branch_abs 3 always at PC8!
      host_write_sram(8'd0,  (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34));
      host_write_sram(8'd1,  64'd0);
      host_write_sram(8'd2,  (64'd1 << 46) | (64'd1 << 44) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14));
      host_write_sram(8'd3,  (64'd3 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34));
      host_write_sram(8'd4,  64'd0);
      host_write_sram(8'd5,  (64'd10 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34));
      host_write_sram(8'd6,  64'd0);
      host_write_sram(8'd7,  (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14));
      host_write_sram(8'd8,  (64'd3 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34));
      host_write_sram(8'd9,  64'd0);
      // Wait 6 clocks so final RX edge propagates through 2-FF sync & auto-pushes into SBB-06
      host_write_sram(8'd10, 64'd0);
      host_write_sram(8'd11, 64'd0);
      host_write_sram(8'd12, 64'd0);
      host_write_sram(8'd13, 64'd0);
      host_write_sram(8'd14, 64'd0);
      host_write_sram(8'd15, 64'd0);
      // Push Layer-1 status word with randomized ev_code + irq_assert
      host_write_sram(8'd16, ({56'd0, ev_code} << 56) | (64'd3 << 54) | (64'd1 << 8) | (64'd1 << 7) | 64'(CSR_PUSH_RX_STATUS));
      host_write_sram(8'd17, (64'd17 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34));
      host_write_sram(8'd18, 64'd0);

      spi_loop_en = 1'b1;
      spi_fault_flip = 1'b0;
      host_write_csr(CSR_DMA_CTRL, 8'h01); // TX flow control
      // Pre-load payload words + CRC word into TX FIFO
      for (w_idx = 0; w_idx < n_payload; w_idx = w_idx + 1) begin
        if (dir_msb && crc_w < 32) host_push_tx_paced(pay_words[w_idx] << (32 - crc_w));
        else                       host_push_tx_paced(pay_words[w_idx]);
      end
      host_push_tx_paced(crc_tx_word);

      // Start core and optionally flip 1 random wire bit mid-frame
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      if (fault_en) begin
        total_bits = (n_payload + 1) * crc_w;
        rng_range(1, total_bits - 2, flip_bit);
        spi_fault_budget = 10000;
        // Wait for flip_bit rising edges on SPI_SCK (uio_out[1]), then invert uio_in[5] for 1 bit period
        for (bit_pos = 0; bit_pos < flip_bit; bit_pos = bit_pos + 1) begin
          @(posedge uio_out[1]);
        end
        @(negedge uio_out[1]);
        spi_fault_flip = 1'b1;
        @(posedge uio_out[1]);
        @(negedge uio_out[1]);
        spi_fault_flip = 1'b0;
        spi_fault_budget = 0;
      end

      // Wait until microcode pushes terminating status word (irq_assert -> CSR_IRQ_STATUS[4])
      k = 0;
      while (dut.u_sbb07.u_csr_bank.csr_irq_status[4] !== 1'b1 && k < 10000) begin
        @(posedge clk); k = k + 1;
      end
      if (dut.u_sbb07.u_csr_bank.csr_irq_status[4] !== 1'b1) begin
        $display("FAIL Suite 1A iter %0d: timeout waiting for completion IRQ!", iter);
        total_errors = total_errors + 1;
      end

      // Read all received words + Layer-1 status word with randomized inter-word stalls
      host_read_rx_frame(n_payload + 2, stall_c, got_n);
      exp_crc_ok = (fault_en == 0);
      got_crc_ok = rx_status_word[14];

      if (!rx_status_valid || got_n != (n_payload + 1) ||
          rx_status_word[31:24] !== ev_code || got_crc_ok !== exp_crc_ok ||
          rx_status_word[7:0] !== crc_w[7:0]) begin
        $display("FAIL Suite 1A iter %0d (crc_w=%0d dir=%0d baud=%0d frac=%0d fault=%0d): valid=%b got_n=%0d (want %0d) st=0x%08X (want code=0x%02X crc_ok=%b len=%0d)",
                 iter, crc_w, dir_msb, baud_t, frac_step, fault_en,
                 rx_status_valid, got_n, n_payload + 1, rx_status_word, ev_code, exp_crc_ok, crc_w);
        total_errors = total_errors + 1;
      end

      // On clean frames, verify every payload word bit-for-bit
      if (!fault_en) begin
        for (w_idx = 0; w_idx < n_payload; w_idx = w_idx + 1) begin
          if (rx_words[w_idx] !== pay_words[w_idx]) begin
            $display("FAIL Suite 1A iter %0d word %0d: got 0x%08X want 0x%08X (crc_w=%0d dir=%0d)",
                     iter, w_idx, rx_words[w_idx], pay_words[w_idx], crc_w, dir_msb);
            total_errors = total_errors + 1;
          end
        end
      end

      // Record functional coverage hits
      if (crc_w == 8)       cov_w8  = cov_w8  + 1;
      else if (crc_w == 16) cov_w16 = cov_w16 + 1;
      else                  cov_w32 = cov_w32 + 1;
      if (dir_msb) cov_dir_msb = cov_dir_msb + 1; else cov_dir_lsb = cov_dir_lsb + 1;
      if (n_payload >= 2) cov_burst_multi = cov_burst_multi + 1;
      if (baud_t <= 12)      cov_baud_fast = cov_baud_fast + 1;
      else if (baud_t <= 20) cov_baud_med  = cov_baud_med  + 1;
      else                   cov_baud_slow = cov_baud_slow + 1;
      if (frac_step == 0) cov_frac_zero = cov_frac_zero + 1; else cov_frac_nonzero = cov_frac_nonzero + 1;
      if (crc_sel == 0 && !fault_en) cov_crc8_ok  = cov_crc8_ok  + 1;
      if (crc_sel == 0 &&  fault_en) cov_crc8_err = cov_crc8_err + 1;
      if (crc_sel == 1 && !fault_en) cov_crc16_ok = cov_crc16_ok + 1;
      if (crc_sel == 1 &&  fault_en) cov_crc16_err= cov_crc16_err+ 1;
      if (crc_sel == 2 && !fault_en) cov_crc32_ok = cov_crc32_ok + 1;
      if (crc_sel == 2 &&  fault_en) cov_crc32_err= cov_crc32_err+ 1;
    end
    $display("  [OK] Suite 1A: 24/24 randomized multi-word CRC-8/16/32 & FIFO backpressure txns verified.");

    // ========================================================================
    // SUITE 1B: Constrained-Random Non-Byte Frame Widths (12-bit & 24-bit) +
    //           All 4 SPI Modes (CPOL/CPHA = 0..3) Verified on Physical Pins
    // ========================================================================
    $display("\n[Suite 1B] Constrained-random 12b/24b widths & SPI modes 0..3 (8 txns)...");
    for (iter = 0; iter < 8; iter = iter + 1) begin : suite_1b
      int fw, spi_mode, dir_msb, baud_t, b_i, sample_fall, k;
      logic [31:0] tx_val, exp_val, cap_val;
      logic [7:0]  tx_ctrl, rx_ctrl;
      int          got_n;

      core_reset_clean();
      fw       = (iter % 2 == 0) ? 12 : 24;
      spi_mode = iter % 4; // Covers all 4 SPI modes (0, 1, 2, 3)
      dir_msb  = (iter / 4) % 2;
      rng_range(10, 18, baud_t);
      rng_next(tx_val);
      if (fw == 12) exp_val = {20'h0, tx_val[11:0]};
      else          exp_val = {8'h0,  tx_val[23:0]};

      host_write_csr(CSR_TIMER0_RELOAD_LO, baud_t[7:0]);
      host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
      host_write_csr(CSR_TIMER_SAMPLE_PT,  (baud_t >> 1));
      host_write_csr(CSR_IO_SPI_MODE, spi_mode[7:0]);
      host_write_csr(CSR_CH0_OUT_SRC, 8'd1);
      host_write_csr(CSR_CH0_OE_SRC,  8'd4);
      host_write_csr(CSR_IO_CROSSBAR_CH0, 8'd0);
      host_write_csr(CSR_CH1_OUT_SRC, 8'd5); // SPI clock (SBB-04 OUT_SRC=5)
      host_write_csr(CSR_CH1_OE_SRC,  8'd4);
      host_write_csr(CSR_IO_CROSSBAR_CH1, 8'd1);

      spi_loop_en = 1'b1;
      repeat (16) @(posedge clk); #1; // Settle SCK idle level (CPOL) before arming RX clock

      // Sample edge matches SPI mode: Modes 0 & 3 sample on rising SCK; Modes 1 & 2 sample on falling SCK
      sample_fall = (spi_mode == 1 || spi_mode == 2) ? 1 : 0;
      host_write_csr(CSR_SHIFT_CLK_PIN, {4'd0, sample_fall[0], 3'd4}); // uio[4]
      host_write_csr(CSR_DESER_IN_PIN,  8'd5);
      host_write_csr(CSR_TX_FRAME_LEN,  fw[7:0]);
      host_write_csr(CSR_RX_FRAME_LEN,  fw[7:0]);
      tx_ctrl = {5'b00000, dir_msb[0], 2'b01};
      rx_ctrl = {3'b000, 1'b1, 1'b0, dir_msb[0], 2'b11}; // ExtPin, auto_push=1
      host_write_csr(CSR_TX_SHIFTER_CTRL, tx_ctrl);
      host_write_csr(CSR_RX_SHIFTER_CTRL, rx_ctrl);

      host_write_sram(8'd0, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34));
      host_write_sram(8'd1, 64'd0);
      host_write_sram(8'd2, (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14));
      host_write_sram(8'd3, (64'd3 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34));
      host_write_sram(8'd4, 64'd0);
      host_write_sram(8'd5, 64'd0);
      host_write_sram(8'd6, 64'd0);
      host_write_sram(8'd7, 64'd0);
      host_write_sram(8'd8, 64'd0);
      host_write_sram(8'd9, ({56'd0, 8'h55} << 56) | (64'd3 << 54) | (64'd1 << 8) | (64'd1 << 7) | 64'(CSR_PUSH_RX_STATUS));
      host_write_sram(8'd10, (64'd10 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34));
      host_write_sram(8'd11, 64'd0);

      spi_loop_en = 1'b1;
      host_write_csr(CSR_DMA_CTRL, 8'h01);
      if (dir_msb) host_push_tx_paced(exp_val << (32 - fw));
      else         host_push_tx_paced(exp_val);

      host_write_csr(CSR_CORE_CTRL, 8'h01);
      k = 0;
      while (dut.u_sbb07.u_csr_bank.csr_irq_status[4] !== 1'b1 && k < 5000) begin
        @(posedge clk); k = k + 1;
      end
      host_read_rx_frame(2, 0, got_n);
      if (!rx_status_valid || got_n != 1 || rx_words[0] !== exp_val || rx_status_word[7:0] !== fw[7:0]) begin
        $display("FAIL Suite 1B iter %0d (fw=%0d mode=%0d dir=%0d): got 0x%08X want 0x%08X st=0x%08X",
                 iter, fw, spi_mode, dir_msb, rx_words[0], exp_val, rx_status_word);
        total_errors = total_errors + 1;
      end
      if (fw == 12) cov_w12 = cov_w12 + 1; else cov_w24 = cov_w24 + 1;
      if (spi_mode < 2) cov_spi_m01 = cov_spi_m01 + 1; else cov_spi_m23 = cov_spi_m23 + 1;
    end
    $display("  [OK] Suite 1B: 8/8 randomized 12-bit/24-bit & SPI modes 0..3 transfers verified.");

    // ========================================================================
    // SUITE 2: Constrained-Random SBB-02 Line Coding, Stuffing & SFD Hunt
    // ========================================================================
    $display("\n[Suite 2] Constrained-random Manchester SFD hunt, CAN N=5 & USB N=6 NRZI stuffing (18 frames)...");

    // 2A: Randomized Manchester + variable preamble + 0xD5 SFD + CRC-16 (clean, CRC-fault, bad-SFD)
    for (iter = 0; iter < 8; iter = iter + 1) begin : suite_2a
      int plen, t_m, bad_sfd, bad_crc, i, got_n;
      logic [31:0] d32;
      logic [15:0] crc16;
      logic [7:0]  r8;
      logic        b_in, fb;

      core_reset_clean();
      t_m = 16;
      rng_range(5, 28, plen);
      plen = plen * 2; // Even preamble length so 1,0,1,0... flows seamlessly into 0xD5 SFD
      bad_sfd = (iter == 6 || iter == 7) ? 1 : 0;
      bad_crc = (iter == 4 || iter == 5) ? 1 : 0;
      rng_next(d32);
      if (bad_sfd) d32 = {d32[31:16], 16'h0000}; // Ensure random payload cannot mimic 0xAAAB sync word

      host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd16);
      host_write_csr(CSR_TIMER1_RELOAD_LO, 8'd16);
      host_write_csr(CSR_TIMER_SAMPLE_PT,  8'd7);
      host_write_csr(CSR_LINE_MOD_CONFIG,  8'h02); // Manchester IEEE
      host_write_csr(CSR_DESER_IN_PIN,     8'd5);
      host_write_csr(CSR_RX_SHIFTER_CTRL,  8'h52); // auto-push, LSB first, rx_crc_step
      host_write_csr(CSR_RX_FRAME_LEN,     8'd0);  // 32-bit
      host_write_csr(CSR_CRC_CONFIG,       8'h0F); // CRC-16, no ref
      host_write_csr(CSR_CRC_POLY_B0,      8'h21);
      host_write_csr(CSR_CRC_POLY_B1,      8'h10);
      host_write_csr(CSR_CRC_SEED_B0,      8'hFF);
      host_write_csr(CSR_CRC_SEED_B1,      8'hFF);
      host_write_csr(CSR_SYNC_PAT_LO,      8'hAB);
      host_write_csr(CSR_SYNC_PAT_HI,      8'hAA);
      host_write_csr(CSR_SYNC_CTRL,        8'h3F); // hunt, 16-bit pattern, CRC reset on match
      host_write_csr(CSR_CORE_CTRL,        8'h01);

      manch_drv_en = 1'b1;
      m_n = 0;
      for (i = 0; i < plen; i = i + 1) begin m_bits[m_n] = (i % 2 == 0); m_n = m_n + 1; end
      for (i = 0; i < 8; i = i + 1) begin
        if (bad_sfd && i == 7) m_bits[m_n] = 1'b0; // Corrupt SFD final '1'
        else                   m_bits[m_n] = (i == 7) ? 1'b1 : (i % 2 == 0);
        m_n = m_n + 1;
      end
      crc16 = 16'hFFFF;
      for (i = 0; i < 32; i = i + 1) begin
        b_in = d32[i];
        m_bits[m_n] = b_in; m_n = m_n + 1;
        fb = crc16[15] ^ b_in;
        crc16 = {crc16[14:0], 1'b0};
        if (fb) crc16 = crc16 ^ 16'h1021;
      end
      if (bad_crc) crc16 = crc16 ^ 16'h0001;
      for (i = 15; i >= 0; i = i - 1) begin m_bits[m_n] = crc16[i]; m_n = m_n + 1; end

      manch_send(t_m);
      host_write_csr(CSR_PUSH_RX_STATUS, 8'h2A);
      host_read_rx_frame(4, 0, got_n);

      if (bad_sfd) begin
        if (got_n != 0) begin
          $display("FAIL Suite 2A iter %0d: corrupted SFD delivered %0d words (want 0)", iter, got_n);
          total_errors = total_errors + 1;
        end
        cov_manch_sfd_bad = cov_manch_sfd_bad + 1;
      end else begin
        if (got_n < 1 || rx_words[0] !== d32 || rx_status_word[14] !== (~bad_crc[0])) begin
          $display("FAIL Suite 2A iter %0d (plen=%0d bad_crc=%0d): got_n=%0d w0=0x%08X (want 0x%08X) crc_ok=%b",
                   iter, plen, bad_crc, got_n, rx_words[0], d32, rx_status_word[14]);
          total_errors = total_errors + 1;
        end
        if (bad_crc) cov_manch_crc_err = cov_manch_crc_err + 1;
        else         cov_manch_sfd_ok  = cov_manch_sfd_ok  + 1;
      end
    end

    // 2B: Randomized CAN N=5 & USB N=6+NRZI TX stuffing (biased to force stuff bits) + stuff violation
    for (iter = 0; iter < 10; iter = iter + 1) begin : suite_2b
      int mode_usb, i, run, exp_n, stuff_cnt, nb_chk, endbits, err_bits;
      logic [31:0] r32, d16;
      logic exp_wire [0:63];
      logic cur_b, prev_b, nrzi_lv;

      core_reset_clean();
      mode_usb = (iter >= 5) ? 1 : 0; // 0..4 CAN N=5, 5..9 USB N=6+NRZI
      rng_next(r32);
      // Force at least one 6-bit identical/ones run inside 16-bit word, with bit 0 = 0 (clean idle 1->0 start edge)
      if (!mode_usb) begin
        d16 = (iter[0]) ? {16'h0, 1'b0, 6'b111111, r32[7:0], 1'b0}
                        : {16'h0, 1'b0, r32[7:0], 1'b1, 6'b000000};
      end else begin
        d16 = {16'h0, 1'b0, r32[7:0], 6'b111111, 1'b0};
      end

      host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd16);
      host_write_csr(CSR_TIMER1_RELOAD_LO, 8'd16);
      host_write_csr(CSR_TIMER_SAMPLE_PT,  8'd7);
      host_write_csr(CSR_TX_SHIFTER_CTRL,  8'h01); // Timer0, LSB first
      host_write_csr(CSR_TX_FRAME_LEN,     8'd16);
      host_write_csr(CSR_CH0_OUT_SRC,      8'd2);  // SBB-02 line coder
      host_write_csr(CSR_CH0_OE_SRC,       8'd4);
      host_write_csr(CSR_IO_CROSSBAR_CH0,  8'd0);
      if (!mode_usb) begin
        host_write_csr(CSR_LINE_MOD_CONFIG, 8'h00);
        host_write_csr(CSR_STUFFER_CONFIG,  8'h15); // N=5 CAN rule
        host_write_sram(8'd3, (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14) | (64'd1 << 42));
      end else begin
        host_write_csr(CSR_LINE_MOD_CONFIG, 8'h01); // NRZI
        host_write_csr(CSR_STUFFER_CONFIG,  8'h36); // N=6 USB ones-only rule
        host_write_sram(8'd3, (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14) | (64'd1 << 43) | (64'd1 << 42));
      end
      host_write_sram(8'd0, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34));
      host_write_sram(8'd1, 64'd0);
      host_write_sram(8'd2, 64'd0);
      host_write_sram(8'd4, (64'd4 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34));
      host_write_sram(8'd5, 64'd0);
      host_write_sram(8'd6, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34));
      host_write_sram(8'd7, 64'd0);

      pad_n = 0; pad_rec = 1'b1;
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      host_push_tx_paced(d16);
      repeat (16 * 32) @(posedge clk); #1;
      pad_rec = 1'b0;

      // Golden stuffing + optional NRZI model
      exp_n = 0; stuff_cnt = 0; run = 0; prev_b = 1'b1; nrzi_lv = 1'b1;
      for (i = 0; i < 16; i = i + 1) begin
        cur_b = d16[i];
        if (!mode_usb) begin
          exp_wire[exp_n] = cur_b; exp_n = exp_n + 1;
          if (i > 0 && cur_b == prev_b) run = run + 1; else run = 1;
          prev_b = cur_b;
          if (run == 5) begin
            exp_wire[exp_n] = ~cur_b; exp_n = exp_n + 1;
            prev_b = ~cur_b; run = 1; stuff_cnt = stuff_cnt + 1;
          end
        end else begin
          if (!cur_b) nrzi_lv = ~nrzi_lv;
          exp_wire[exp_n] = nrzi_lv; exp_n = exp_n + 1;
          if (cur_b) run = run + 1; else run = 0;
          if (run == 6) begin
            nrzi_lv = ~nrzi_lv; // Stuffed 0 flips NRZI level
            exp_wire[exp_n] = nrzi_lv; exp_n = exp_n + 1;
            run = 0; stuff_cnt = stuff_cnt + 1;
          end
        end
      end

      decode_pad_bits(16);
      endbits = 0;
      while (endbits < exp_n && exp_wire[exp_n - 1 - endbits] === 1'b1) endbits = endbits + 1;
      nb_chk = exp_n - endbits;
      err_bits = 0;
      if (stuff_cnt < 1 || dec_n != nb_chk) err_bits = err_bits + 1;
      for (i = 0; i < nb_chk && i < dec_n; i = i + 1) begin
        if (dec_bits[i] !== exp_wire[i]) err_bits = err_bits + 1;
      end
      if (err_bits != 0) begin
        $display("FAIL Suite 2B iter %0d (usb=%0d d16=0x%04X): stuff_cnt=%0d dec_n=%0d exp_nb=%0d err_bits=%0d",
                 iter, mode_usb, d16[15:0], stuff_cnt, dec_n, nb_chk, err_bits);
        total_errors = total_errors + 1;
      end
      if (!mode_usb) cov_can5_stuff = cov_can5_stuff + 1;
      else           cov_usb6_nrzi_stuff = cov_usb6_nrzi_stuff + 1;
    end

    // 2C: Stuff violation -> sticky stuff_err + W1C clear
    begin : suite_2c
      logic [7:0] st_v;
      core_reset_clean();
      host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd16);
      host_write_csr(CSR_TIMER1_RELOAD_LO, 8'd16);
      host_write_csr(CSR_TIMER_SAMPLE_PT,  8'd7);
      host_write_csr(CSR_TX_SHIFTER_CTRL,  8'h01);
      host_write_csr(CSR_TX_FRAME_LEN,     8'd16);
      host_write_csr(CSR_RX_FRAME_LEN,     8'd16);
      host_write_csr(CSR_CH0_OUT_SRC,      8'd2);
      host_write_csr(CSR_CH0_OE_SRC,       8'd4);
      host_write_csr(CSR_IO_CROSSBAR_CH0,  8'd0);
      host_write_csr(CSR_LINE_MOD_CONFIG,  8'h02); // Manchester
      host_write_csr(CSR_STUFFER_CONFIG,   8'h14); // RX destuff N=4
      host_write_csr(CSR_DESER_IN_PIN,     8'd5);
      host_write_csr(CSR_RX_SHIFTER_CTRL,  8'h12);
      host_write_sram(8'd0, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd6 << 34));
      host_write_sram(8'd3, (64'd1 << 46) | (64'd1 << 12) | (64'd1 << 17) | (64'd1 << 14) | (64'd1 << 43));
      host_write_sram(8'd4, (64'd4 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd14 << 34));
      host_write_sram(8'd6, (64'd0 << 56) | (64'd2 << 54) | (64'd2 << 38) | (64'd0 << 34));
      spi_loop_en = 1'b1; // Loops uio_out[0] -> uio_in[5]
      host_write_csr(CSR_CORE_CTRL, 8'h01);
      host_push_tx_paced(32'h0000_FF01);
      repeat (16 * 32) @(posedge clk); #1;
      host_read_csr(CSR_CORE_STATUS, st_v);
      if (dut.stuff_err !== 1'b1 || st_v[2] !== 1'b1) begin
        $display("FAIL Suite 2C: expected stuff_err=1 & CORE_STATUS[2]=1, got %b / 0x%02X", dut.stuff_err, st_v);
        total_errors = total_errors + 1;
      end
      host_write_csr(CSR_IRQ_STATUS, 8'h08);
      repeat (8) @(posedge clk); #1;
      if (dut.stuff_err !== 1'b0) begin
        $display("FAIL Suite 2C: stuff_err failed to clear after IRQ_STATUS W1C");
        total_errors = total_errors + 1;
      end
      cov_stuff_err_trap = cov_stuff_err_trap + 1;
    end
    $display("  [OK] Suite 2: 18/18 randomized line-coding, SFD hunt, stuffing & violation checks verified.");

    // ========================================================================
    // SUITE 3: Constrained-Random CAN 2.0A/2.0B Unified Transceiver (`can.hex`)
    // ========================================================================
    $display("\n[Suite 3] Constrained-random CAN 2.0A/2.0B transceiver fuzzing on can.hex (20 frames)...");
    begin : suite_3
      reg [63:0] can_rom [0:255];
      int u, got_n, nw, b_i, flip_pos, n_host_bits, tx_nw, w_i, tx_wait;
      logic [31:0] r0, r1, r2, txw [0:3];
      logic [28:0] id29;
      logic [3:0]  dlc4;
      logic [63:0] data64;
      bit          ext_f, rtr_f, is_tx, inject_err;

      core_reset_clean();
      for (u = 0; u < 256; u = u + 1) can_rom[u] = 64'd0;
      $readmemh("../compiler/proto-asm/examples/can.hex", can_rom);
      for (u = 0; u < 256; u = u + 1) host_write_sram(u[7:0], can_rom[u]);

      host_write_csr(CSR_TIMER0_RELOAD_LO, 8'd16);
      host_write_csr(CSR_TIMER0_RELOAD_HI, 8'd0);
      host_write_csr(CSR_TIMER_SAMPLE_PT,  8'd7);
      host_write_csr(CSR_TIMER1_RELOAD_LO, 8'd16);
      host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
      host_write_csr(CSR_DMA_CTRL,         8'h03);
      host_write_csr(CSR_COND_PIN_SEL,     8'h20);
      can_bus_en = 1'b1;
      tb_can_drv = 1'b1;
      host_write_csr(CSR_CORE_CTRL,        8'h01);
      repeat (16 * 12) @(posedge clk);

      for (iter = 0; iter < 20; iter = iter + 1) begin
        rng_next(r0); rng_next(r1); rng_next(r2);
        ext_f = (iter % 2 == 1);
        rtr_f = (iter % 4 == 2 || iter % 4 == 3);
        is_tx = (iter >= 12); // 0..11 RX (incl. CRC fault), 12..19 TX (incl. ACK err)
        inject_err = (iter == 10 || iter == 11 || iter == 18 || iter == 19);

        if (ext_f) id29 = r0[28:0];
        else       id29 = {18'd0, r0[10:0]};
        if (iter == 0)      dlc4 = 4'd0;
        else if (iter == 1) dlc4 = 4'd8;
        else if (iter == 2) dlc4 = 4'd11; // >8 clamp bin
        else if (iter == 3) dlc4 = 4'd15; // >8 clamp bin
        else if (iter == 12) dlc4 = 4'd0;
        else if (iter == 13) dlc4 = 4'd8;
        else if (iter == 14) dlc4 = 4'd12; // >8 clamp bin on TX
        else                 dlc4 = r0[15:12];

        data64 = {r1, r2};
        can_build_frame(ext_f, id29, rtr_f, dlc4, data64);

        if (!is_tx) begin
          // --- CAN RX Fuzz ---
          if (inject_err) begin
            flip_pos = 10; // Flip ID/data bit after CRC calculation -> guaranteed CRC mismatch
            can_stuff_frame(flip_pos);
          end else begin
            can_stuff_frame(-1);
          end
          repeat (16 * 6) @(posedge clk);
          can_drive_rx(can_cwn);
          host_read_rx_frame(6, 0, got_n);
          nw = (can_fnu + 31) / 32;
          if (inject_err) begin
            if (!rx_status_valid || rx_status_word[31:24] !== 8'h02) begin
              $display("FAIL Suite 3 RX CRC-err iter %0d: got st=0x%08X (want 0x02)", iter, rx_status_word);
              total_errors = total_errors + 1;
            end
            cov_can_rx_crc_err = cov_can_rx_crc_err + 1;
            repeat (16 * 12) @(posedge clk); // Allow error flag + delimiter recovery
          end else begin
            if (!rx_status_valid || rx_status_word[31:24] !== 8'h10 || can_tail_bus[1] !== 1'b0 || got_n < nw) begin
              $display("FAIL Suite 3 RX clean iter %0d (ext=%0d rtr=%0d dlc=%0d): st=0x%08X ack=%b got_n=%0d want>=%0d",
                       iter, ext_f, rtr_f, dlc4, rx_status_word, can_tail_bus[1], got_n, nw);
              total_errors = total_errors + 1;
            end
            for (b_i = 0; b_i < can_fnu; b_i = b_i + 1) begin
              if (rx_words[b_i / 32][b_i % 32] !== can_fu[b_i]) begin
                $display("FAIL Suite 3 RX iter %0d bit %0d/%0d mismatch", iter, b_i, can_fnu);
                total_errors = total_errors + 1;
              end
            end
            cov_can_rx_ok = cov_can_rx_ok + 1;
          end
          host_write_csr(CSR_IRQ_STATUS, 8'h1F);
        end else begin
          // --- CAN TX Fuzz ---
          can_stuff_frame(-1);
          n_host_bits = can_fnu - 15;
          tx_nw = (n_host_bits + 31) / 32;
          for (w_i = 0; w_i < 4; w_i = w_i + 1) begin
            txw[w_i] = 32'hFFFF_FFFF;
            for (b_i = 0; b_i < 32; b_i = b_i + 1) begin
              if (w_i * 32 + b_i < n_host_bits) txw[w_i][b_i] = can_fu[w_i * 32 + b_i];
            end
          end
          repeat (16 * 6) @(posedge clk);
          host_write_csr(CSR_DMA_CTRL, 8'h01);
          fork
            begin
              for (w_i = 0; w_i < tx_nw; w_i = w_i + 1) host_push_tx_paced(txw[w_i]);
            end
            begin : can_tx_peer_and_check
              int bi, bit_errs;
              // Bound the CAN peer's wait independently of the global watchdog.
              for (bi = 0; bi < 6000 && dut.u_sbb01.u_tx_serializer.tx_frame_busy !== 1'b1; bi++)
                @(posedge clk);
              if (dut.u_sbb01.u_tx_serializer.tx_frame_busy !== 1'b1)
                $fatal(1, "FAIL Suite 3 TX iter %0d: transmitter failed to start", iter);
              for (bi = 0; bi < 500 && uio_out[0] !== 1'b0; bi++) @(posedge clk);
              if (uio_out[0] !== 1'b0)
                $fatal(1, "FAIL Suite 3 TX iter %0d: missing SOF", iter);
              repeat (8) @(posedge clk);                  // Mid-bit 0
              bit_errs = 0;
              for (bi = 0; bi < can_cwn; bi = bi + 1) begin
                if (uio_out[0] !== can_cw[bi]) bit_errs = bit_errs + 1;
                repeat (16) @(posedge clk);
              end
              if (bit_errs != 0) begin
                $display("FAIL Suite 3 TX iter %0d (ext=%0d rtr=%0d dlc=%0d): %0d/%0d wire bits mismatched!",
                         iter, ext_f, rtr_f, dlc4, bit_errs, can_cwn);
                total_errors = total_errors + 1;
              end
              // CRC delimiter (1 recessive bit), then ACK slot: drive dominant unless inject_err (ACK_ERR)
              repeat (16) @(posedge clk);
              if (!inject_err) begin
                tb_can_drv = 1'b0; repeat (14) @(posedge clk); tb_can_drv = 1'b1;
              end
            end
          join
          tx_wait = 0;
          while (dut.rx_fifo_empty === 1'b1 && tx_wait < 6000) begin
            @(posedge clk); tx_wait = tx_wait + 1;
          end
          host_read_rx_frame(2, 0, got_n);
          if (inject_err) begin
            if (!rx_status_valid || rx_status_word[31:24] !== 8'h08) begin
              $display("FAIL Suite 3 TX ACK-err iter %0d: st=0x%08X (want 0x08)", iter, rx_status_word);
              total_errors = total_errors + 1;
            end
            cov_can_tx_ack_err = cov_can_tx_ack_err + 1;
            repeat (16 * 10) @(posedge clk);
          end else begin
            if (!rx_status_valid || rx_status_word[31:24] !== 8'h10) begin
              $display("FAIL Suite 3 TX clean iter %0d: st=0x%08X (want 0x10)", iter, rx_status_word);
              total_errors = total_errors + 1;
            end
            cov_can_tx_ok = cov_can_tx_ok + 1;
          end
          host_write_csr(CSR_IRQ_STATUS, 8'h1F);
        end

        // Record CAN cross-coverage bins
        if (!ext_f && !rtr_f) cov_can_std_data = cov_can_std_data + 1;
        if (!ext_f &&  rtr_f) cov_can_std_rtr  = cov_can_std_rtr  + 1;
        if ( ext_f && !rtr_f) cov_can_ext_data = cov_can_ext_data + 1;
        if ( ext_f &&  rtr_f) cov_can_ext_rtr  = cov_can_ext_rtr  + 1;
        if (dlc4 == 4'd0)      cov_can_dlc0      = cov_can_dlc0      + 1;
        else if (dlc4 <= 4'd7) cov_can_dlc_mid   = cov_can_dlc_mid   + 1;
        else if (dlc4 == 4'd8) cov_can_dlc8      = cov_can_dlc8      + 1;
        else                   cov_can_dlc_clamp = cov_can_dlc_clamp + 1;
      end
    end
    $display("  [OK] Suite 3: 20/20 randomized CAN 2.0A/2.0B TX/RX frames verified on can.hex.");

    // ========================================================================
    // SUITE 4: Constrained-Random Pause/Single-Step, IRQ W1C & SBB-05 Glitcher
    // ========================================================================
    $display("\n[Suite 4] Constrained-random pause/single-step, IRQ W1C & SBB-05 glitcher (12 bursts)...");
    for (iter = 0; iter < 12; iter = iter + 1) begin : suite_4
      int gw, pause_c, p_clks, w_to;
      logic [7:0] cs, irqs, pc_before;

      core_reset_clean();
      // Deterministic sweep + random widths across 1..8 clocks
      gw = (iter % 8) + 1;
      rng_range(2, 12, pause_c);

      // Configure SBB-05 hardware glitcher on Timer 1 terminal zero -> CH0 -> uio[0]
      host_write_csr(CSR_TIMER1_RELOAD_LO, 8'd24);
      host_write_csr(CSR_TIMER1_RELOAD_HI, 8'd0);
      host_write_csr(CSR_GLITCH_WIDTH,     gw[7:0]);
      host_write_csr(CSR_GLITCH_TRIGGER,   8'd3); // timer1_zero
      host_write_csr(CSR_CH0_OUT_SRC,      8'd4); // glitch_pulse_out
      host_write_csr(CSR_CH0_OE_SRC,       8'd4);
      host_write_csr(CSR_IO_CROSSBAR_CH0,  8'd0);

      // PC0: start Timer 1 periodic; PC1: irq_assert; PC2: branch_abs 2 always
      host_write_sram(8'd0, (64'd1 << 17) | (64'd1 << 16) | (64'd1 << 14));
      host_write_sram(8'd1, (64'd1 << 8));
      host_write_sram(8'd2, (64'd2 << 56) | (64'd2 << 54) | (64'd2 << 38));
      host_write_sram(8'd3, 64'd0);

      host_write_csr(CSR_CORE_CTRL, 8'h01); // RUN

      // Wait for rising edge of glitch pulse on uio_out[0], measure exact clock width
      w_to = 0;
      while (uio_out[0] !== 1'b1 && w_to < 500) begin @(posedge clk); #1; w_to = w_to + 1; end
      p_clks = 0;
      while (uio_out[0] === 1'b1 && p_clks < 32) begin @(posedge clk); #1; p_clks = p_clks + 1; end
      if (p_clks != gw) begin
        $display("FAIL Suite 4 iter %0d: glitch width measured %0d clocks (want %0d)", iter, p_clks, gw);
        total_errors = total_errors + 1;
      end
      cov_glitch_widths = cov_glitch_widths + 1;

      // Exercise randomized pause -> verify halted -> single-step -> TLA+ F1 read-before-W1C IRQ clear
      host_write_csr(CSR_CORE_CTRL, 8'h00); // PAUSE
      repeat (pause_c) @(posedge clk); #1;
      host_read_csr(CSR_CORE_STATUS, cs);
      if (cs[0] !== 1'b1) begin
        $display("FAIL Suite 4 iter %0d: core not halted after pause (status=0x%02X)", iter, cs);
        total_errors = total_errors + 1;
      end
      pc_before = dut.exec_pc;
      host_write_csr(CSR_CORE_CTRL, 8'h02); // SINGLE_STEP
      repeat (4) @(posedge clk); #1;
      host_read_csr(CSR_IRQ_STATUS, irqs);  // TLA+ F1: read before W1C
      if (irqs[4] !== 1'b1) begin
        $display("FAIL Suite 4 iter %0d: expected ucode_irq bit 4 set (got 0x%02X)", iter, irqs);
        total_errors = total_errors + 1;
      end
      host_write_csr(CSR_IRQ_STATUS, irqs); // W1C
      host_read_csr(CSR_IRQ_STATUS, irqs);
      if (irqs[4] !== 1'b0) begin
        $display("FAIL Suite 4 iter %0d: ucode_irq bit 4 not cleared by read-before-W1C (0x%02X)", iter, irqs);
        total_errors = total_errors + 1;
      end
      cov_pause_step = cov_pause_step + 1;
    end
    $display("  [OK] Suite 4: 12/12 randomized pause/step, TLA+ F1 IRQ W1C & glitcher bursts verified.");

    // ========================================================================
    // Functional Coverage Summary & Closure Enforcement (36 / 36 Bins = 100%)
    // ========================================================================
    begin : cov_report
      int bins_hit, total_bins;
      bins_hit = 0;
      total_bins = 36;

      if (cov_w8 > 0)              bins_hit = bins_hit + 1;
      if (cov_w12 > 0)             bins_hit = bins_hit + 1;
      if (cov_w16 > 0)             bins_hit = bins_hit + 1;
      if (cov_w24 > 0)             bins_hit = bins_hit + 1;
      if (cov_w32 > 0)             bins_hit = bins_hit + 1;
      if (cov_dir_lsb > 0)         bins_hit = bins_hit + 1;
      if (cov_dir_msb > 0)         bins_hit = bins_hit + 1;
      if (cov_burst_multi > 0)     bins_hit = bins_hit + 1;

      if (cov_baud_fast > 0)       bins_hit = bins_hit + 1;
      if (cov_baud_med > 0)        bins_hit = bins_hit + 1;
      if (cov_baud_slow > 0)       bins_hit = bins_hit + 1;
      if (cov_frac_zero > 0)       bins_hit = bins_hit + 1;
      if (cov_frac_nonzero > 0)    bins_hit = bins_hit + 1;
      if (cov_spi_m01 > 0)         bins_hit = bins_hit + 1;
      if (cov_spi_m23 > 0)         bins_hit = bins_hit + 1;

      if (cov_crc8_ok > 0)         bins_hit = bins_hit + 1;
      if (cov_crc8_err > 0)        bins_hit = bins_hit + 1;
      if (cov_crc16_ok > 0)        bins_hit = bins_hit + 1;
      if (cov_crc16_err > 0)       bins_hit = bins_hit + 1;
      if (cov_crc32_ok > 0)        bins_hit = bins_hit + 1;
      if (cov_crc32_err > 0)       bins_hit = bins_hit + 1;

      if (cov_manch_sfd_ok > 0)    bins_hit = bins_hit + 1;
      if (cov_manch_sfd_bad > 0)   bins_hit = bins_hit + 1;
      if (cov_manch_crc_err > 0)   bins_hit = bins_hit + 1;
      if (cov_can5_stuff > 0)      bins_hit = bins_hit + 1;
      if (cov_usb6_nrzi_stuff > 0) bins_hit = bins_hit + 1;
      if (cov_stuff_err_trap > 0)  bins_hit = bins_hit + 1;

      if (cov_can_std_data > 0 && cov_can_std_rtr > 0) bins_hit = bins_hit + 1;
      if (cov_can_ext_data > 0 && cov_can_ext_rtr > 0) bins_hit = bins_hit + 1;
      if (cov_can_dlc0 > 0 && cov_can_dlc_mid > 0 && cov_can_dlc8 > 0 && cov_can_dlc_clamp > 0) bins_hit = bins_hit + 1;
      if (cov_can_tx_ok > 0 && cov_can_tx_ack_err > 0 && cov_can_rx_ok > 0 && cov_can_rx_crc_err > 0) bins_hit = bins_hit + 1;

      if (cov_fifo_occ1 > 0)       bins_hit = bins_hit + 1;
      if (cov_fifo_occ2 > 0)       bins_hit = bins_hit + 1;
      if (cov_fifo_occ3 > 0)       bins_hit = bins_hit + 1;
      if (cov_fifo_occ4 > 0)       bins_hit = bins_hit + 1;
      if (cov_pause_step > 0 && cov_glitch_widths >= 12) bins_hit = bins_hit + 1;

      $display("\n================ FUNCTIONAL COVERAGE REPORT ================");
      $display("  CG1 Widths/Dir/Burst : w8=%0d w12=%0d w16=%0d w24=%0d w32=%0d lsb=%0d msb=%0d multi=%0d",
               cov_w8, cov_w12, cov_w16, cov_w24, cov_w32, cov_dir_lsb, cov_dir_msb, cov_burst_multi);
      $display("  CG2 Timing/Frac/SPI  : fast=%0d med=%0d slow=%0d int=%0d fracN=%0d spi01=%0d spi23=%0d",
               cov_baud_fast, cov_baud_med, cov_baud_slow, cov_frac_zero, cov_frac_nonzero, cov_spi_m01, cov_spi_m23);
      $display("  CG3 CRC/Fault Inject : c8(ok=%0d,err=%0d) c16(ok=%0d,err=%0d) c32(ok=%0d,err=%0d)",
               cov_crc8_ok, cov_crc8_err, cov_crc16_ok, cov_crc16_err, cov_crc32_ok, cov_crc32_err);
      $display("  CG4 Line/Stuff/SFD   : m_ok=%0d m_badsfd=%0d m_badcrc=%0d can5=%0d usb6=%0d err=%0d",
               cov_manch_sfd_ok, cov_manch_sfd_bad, cov_manch_crc_err, cov_can5_stuff, cov_usb6_nrzi_stuff, cov_stuff_err_trap);
      $display("  CG5 CAN Cross        : std(d=%0d,r=%0d) ext(d=%0d,r=%0d) dlc(0=%0d,1..7=%0d,8=%0d,>8=%0d) res(tx=%0d,ackE=%0d,rx=%0d,crcE=%0d)",
               cov_can_std_data, cov_can_std_rtr, cov_can_ext_data, cov_can_ext_rtr,
               cov_can_dlc0, cov_can_dlc_mid, cov_can_dlc8, cov_can_dlc_clamp,
               cov_can_tx_ok, cov_can_tx_ack_err, cov_can_rx_ok, cov_can_rx_crc_err);
      $display("  CG6 FIFO/Ctrl/Glitch : occ1=%0d occ2=%0d occ3=%0d occ4=%0d pause_step=%0d glitch=%0d",
               cov_fifo_occ1, cov_fifo_occ2, cov_fifo_occ3, cov_fifo_occ4, cov_pause_step, cov_glitch_widths);
      $display("  TOTAL COVERAGE       : %0d / %0d bins hit (%0.1f%%) | Errors: %0d",
               bins_hit, total_bins, (100.0 * bins_hit) / total_bins, total_errors);
      $display("============================================================");

      if (total_errors != 0 || bins_hit != total_bins) begin
        $display("FAIL tb_proto_core_crv: errors=%0d coverage=%0d/%0d", total_errors, bins_hit, total_bins);
        $fatal(1, "tb_proto_core_crv failed");
      end
      $display("REGRESS PASS: tb_proto_core_crv");
      $finish(0);
    end
  end

endmodule
