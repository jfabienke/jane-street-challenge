// ============================================================================
// File: sim/regress/tb_pico_host_bus_latency.sv
// Project: Jane Street Protocol Emulator ASIC / Gowin FPGA Target
// Description: Dual-clock cycle-accurate benchmark & verification of the
//              RP2040 (Raspberry Pi Pico) PIO parallel host bus connected to
//              fpga_top on the collision-free J3/J4 header wiring (SBB-07 §7.3):
//                - pico_ui_in[7:0]  (Pins 41,42,54,53,52,51,49,48 <- GPIO 2..9)
//                - pico_uo_out[5:0] (Pins 56,55,77,74,73,72       -> GPIO 10..15)
//                - led[4]           (Pin 19: HOST_DREQ            -> GPIO 16)
//                - led[5]           (Pin 20: IRQ_LINE             -> GPIO 17)
//              Clock domains:
//                - FPGA sys_clk: 50.142857 MHz (T = 19.943 ns, rPLL 27*13/7 MHz)
//                - RP2040 sys_clk: 125.000 MHz (T = 8.000 ns) with 16.8 fixed-point
//                  PIO fractional divider (638/256 = 2.4922) for 8-cycle beats
//                  (Th = 4, Tl = 4).
//              Measures wire & total latency across phase offsets for:
//                1. Single CSR Read (6 beats, Chip ID 0x53)
//                2. Single CSR Write (6 beats)
//                3. 32-bit TX FIFO DMA Word Transfer paced by HOST_DREQ (8 beats)
//                4. 32-bit Tagged RX FIFO DMA Word Transfer paced by HOST_DREQ (8 beats)
//                5. IRQ_LINE -> take_irq_status (F1 Read+W1C) -> CAN sync_csr
// ============================================================================

`timescale 1ns/1ps

import proto_pkg::*;

module tb_pico_host_bus_latency;

  // --------------------------------------------------------------------------
  // 1. Asynchronous Dual Clock Domains:
  //    - FPGA sys_clk = 50.142857 MHz (half-period = 9.9715 ns, T = 19.943 ns)
  //    - RP2040 pio_clk = 125.000 MHz (half-period = 4.000 ns, T = 8.000 ns)
  // --------------------------------------------------------------------------
  reg fpga_clk = 1'b0;
  always #9.9715 fpga_clk = ~fpga_clk;

  reg rp2040_clk = 1'b0;
  always #4.000 rp2040_clk = ~rp2040_clk;

  // RP2040 PIO 16.8 fractional clock enable (CLKDIV = 638/256 = 2.4921875 -> 50.156 MHz PIO tick)
  reg [15:0] pio_div_acc = 16'd0;
  reg        pio_tick    = 1'b0;
  always @(posedge rp2040_clk) begin
    if (pio_div_acc + 16'd256 >= 16'd638) begin
      pio_div_acc <= pio_div_acc + 16'd256 - 16'd638;
      pio_tick    <= 1'b1;
    end else begin
      pio_div_acc <= pio_div_acc + 16'd256;
      pio_tick    <= 1'b0;
    end
  end

  // --------------------------------------------------------------------------
  // 2. Tang Nano 20K Top-Level Wrapper on J3/J4 Pico Wiring (SBB-07 §7.3)
  // --------------------------------------------------------------------------
  wire [5:0] led;
  wire       spi_miso, uart_txd;
  wire [7:0] ext_uio;
  reg  [7:0] pico_ui_in = 8'h00;
  wire [5:0] pico_uo_out;

  // Map J3/J4 Pins 19 & 20 (led[4] & led[5]) to Pico GPIO 16 (HOST_DREQ) & GPIO 17 (IRQ_LINE)
  wire pico_gpio16_dreq = led[4];
  wire pico_gpio17_irq  = led[5];

  assign ext_uio = 8'hFF;

  fpga_top dut (
      .clk         (fpga_clk),
      .rst_n_btn   (1'b0),
      .retest_btn  (1'b0),
      .led         (led),
      .spi_sclk    (1'b0),
      .spi_cs_n    (1'b1), // BL616 SPI shim idle
      .spi_mosi    (1'b0),
      .spi_miso    (spi_miso),
      .uart_txd    (uart_txd),
      .pico_ui_in  (pico_ui_in),
      .pico_uo_out (pico_uo_out),
      .ext_uio     (ext_uio)
  );

  // --------------------------------------------------------------------------
  // 3. RP2040 PIO 8-Cycle Beat Primitives (Th = 4 PIO ticks, Tl = 4 PIO ticks)
  //    Matching firmware/host-bus/src/parallel.rs (PioTimingConfig::default)
  // --------------------------------------------------------------------------
  task automatic wait_pio_ticks(input int n);
    int i;
    begin
      for (i = 0; i < n; i = i + 1) begin
        @(posedge rp2040_clk);
        while (!pio_tick) @(posedge rp2040_clk);
      end
    end
  endtask

  task automatic pio_beat(
      input  logic       cmd_data_n,
      input  logic [1:0] tag,
      input  logic [3:0] payload,
      output logic [5:0] sampled_in
  );
    begin
      // Wait for next PIO divided tick to start beat
      wait_pio_ticks(1);
      // out pins, 7 side 1 [3] -> 4 PIO ticks with HOST_STROBE = 1
      pico_ui_in <= {1'b1, cmd_data_n, tag, payload};
      wait_pio_ticks(4);
      // in pins, 6 side 0 [3] -> sample ASIC_TAG[1:0] & ASIC_DATA[3:0] on falling edge, 4 PIO ticks low
      sampled_in = pico_uo_out;
      pico_ui_in <= {1'b0, cmd_data_n, tag, payload};
      wait_pio_ticks(3);
    end
  endtask

  // 5-beat CSR Write (1 header beat + 2 addr beats + 2 data beats)
  task automatic pico_write_csr(input logic [6:0] addr, input logic [7:0] data, output realtime dur_ns);
    logic [5:0] dummy;
    realtime t0;
    begin
      t0 = $realtime;
      pio_beat(1'b1, 2'b00, 4'b0000, dummy);          // Header Beat: RNW=0, TYPE=00000 (CMD_CSR)
      pio_beat(1'b1, 2'b00, addr[3:0], dummy);        // Addr Beat 0 (low nibble, tag 00)
      pio_beat(1'b1, 2'b01, {1'b0, addr[6:4]}, dummy);// Addr Beat 1 (high nibble, tag 01)
      pio_beat(1'b0, 2'b00, data[3:0], dummy);        // Data Beat 0 (low nibble, tag 00)
      pio_beat(1'b0, 2'b01, data[7:4], dummy);        // Data Beat 1 (high nibble, tag 01)
      dur_ns = $realtime - t0;
    end
  endtask

  // 5-beat CSR Read (1 header beat + 2 addr beats + 2 turnaround/read beats)
  task automatic pico_read_csr(input logic [6:0] addr, output logic [7:0] data, output realtime dur_ns);
    logic [5:0] s0, s1, dummy;
    realtime t0;
    begin
      t0 = $realtime;
      pio_beat(1'b1, 2'b10, 4'b0000, dummy);          // Header Beat: RNW=1, TYPE=00000 (CMD_CSR)
      pio_beat(1'b1, 2'b00, addr[3:0], dummy);        // Addr Beat 0 (low nibble, tag 00)
      pio_beat(1'b1, 2'b01, {1'b0, addr[6:4]}, dummy);// Addr Beat 1 (high nibble, tag 01)
      pio_beat(1'b0, 2'b00, 4'h0, s0);                // Read Beat 0 (low nibble)
      pio_beat(1'b0, 2'b00, 4'h0, s1);                // Read Beat 1 (high nibble)
      data = {s1[3:0], s0[3:0]};
      dur_ns = $realtime - t0;
    end
  endtask

  // 8-beat DREQ-paced TX FIFO Word Streaming (PARALLEL_TX_PROG_DEFAULT)
  task automatic pico_stream_tx_word(input logic [31:0] word, output realtime dur_ns);
    logic [5:0] dummy;
    realtime t0;
    int b;
    begin
      // wait 1 gpio 16 (HOST_DREQ on Pin 19 / led[4])
      while (!pico_gpio16_dreq) @(posedge rp2040_clk);
      t0 = $realtime;
      for (b = 0; b < 8; b = b + 1) begin
        pio_beat(1'b0, {1'b0, b[0]}, word[b*4 +: 4], dummy);
      end
      dur_ns = $realtime - t0;
    end
  endtask

  // 8-beat DREQ-paced Tagged RX FIFO Word Streaming (PARALLEL_RX_PROG_DEFAULT)
  task automatic pico_stream_rx_word(
      output logic [31:0] word,
      output logic        is_status,
      output realtime     dur_ns
  );
    logic [5:0] samp;
    realtime t0;
    int b;
    begin
      // wait 1 gpio 16 (HOST_DREQ on Pin 19 / led[4])
      while (!pico_gpio16_dreq) @(posedge rp2040_clk);
      t0 = $realtime;
      is_status = 1'b0;
      for (b = 0; b < 8; b = b + 1) begin
        pio_beat(1'b0, {1'b0, b[0]}, 4'h0, samp);
        word[b*4 +: 4] = samp[3:0];
        if (b == 0) is_status = samp[5]; // GPIO 15 / Pin 56 = ASIC_TAG[1] (is_status)
      end
      dur_ns = $realtime - t0;
    end
  endtask

  // --------------------------------------------------------------------------
  // 4. Measurement & Verification Sequence
  // --------------------------------------------------------------------------
  logic [7:0]  val8;
  logic [31:0] rx_word;
  logic        rx_is_status;
  logic [5:0]  dummy_in;
  realtime     t_csr_rd, t_csr_wr, t_tx_word, t_rx_word, t_irq_turnaround;
  realtime     sum_rd = 0.0, sum_wr = 0.0, sum_tx = 0.0, sum_rx = 0.0;
  realtime     min_tx = 1e9, max_tx = 0.0;
  int          i;

  initial begin
    $display("==================================================================");
    $display("  tb_pico_host_bus_latency: RP2040 PIO <-> 50.143 MHz FPGA Bench");
    $display("==================================================================");

    // Wait for FPGA POR release (8 clocks after rPLL lock)
    repeat (20) @(posedge fpga_clk);

    // 1. Verify Chip ID (0x7F == 0x53) over J3/J4 Pico Parallel Bus
    for (i = 0; i < 8; i = i + 1) begin
      pico_read_csr(7'h7F, val8, t_csr_rd);
      if (val8 !== 8'h53) begin
        $display("FAIL: Chip ID mismatch over Pico parallel bus! Expected 0x53, got 0x%02X", val8);
        $finish(1);
      end
      sum_rd = sum_rd + t_csr_rd;
    end

    // 2. Measure Single CSR Write Latency over 8 trials
    for (i = 0; i < 8; i = i + 1) begin
      pico_write_csr(CSR_TIMER0_RELOAD_LO, 8'd20 + 8'(i), t_csr_wr);
      sum_wr = sum_wr + t_csr_wr;
    end
    pico_read_csr(CSR_TIMER0_RELOAD_LO, val8, t_csr_rd);
    if (val8 !== 8'd27) begin
      $display("FAIL: CSR write/readback mismatch! Expected 27, got %0d", val8);
      $finish(1);
    end

    // 3. Measure DREQ-paced 32-bit TX FIFO Streaming Rate (4 words into SBB-06 TX FIFO)
    // Enable TX DMA flow control (CSR_DMA_CTRL = 0x01) so Pin 19 (led[4]) outputs HOST_DREQ
    pico_write_csr(CSR_DMA_CTRL, 8'h01, t_csr_wr);
    // Enter CMD_TX_FIFO streaming mode (1 header beat: RNW=0, TYPE=00010)
    pio_beat(1'b1, 2'b00, 4'b0010, dummy_in);

    for (i = 0; i < 4; i = i + 1) begin
      pico_stream_tx_word(32'hCAFE_0000 + i, t_tx_word);
      sum_tx = sum_tx + t_tx_word;
      if (t_tx_word < min_tx) min_tx = t_tx_word;
      if (t_tx_word > max_tx) max_tx = t_tx_word;
    end
    // Verify TX FIFO is now full (4 words -> HOST_DREQ deasserts on Pin 19!)
    repeat (4) @(posedge fpga_clk);
    if (pico_gpio16_dreq !== 1'b0) begin
      $display("FAIL: HOST_DREQ (Pin 19) did not deassert when 4-word TX FIFO filled!");
      $finish(1);
    end

    // 4. Measure DREQ-paced 32-bit Tagged RX FIFO Streaming Rate
    // Push a tagged status word via CSR_PUSH_RX_STATUS (0x1F) and switch DMA_CTRL to RX (0x03)
    pico_write_csr(CSR_PUSH_RX_STATUS, 8'hA5, t_csr_wr);
    pico_write_csr(CSR_DMA_CTRL, 8'h03, t_csr_wr); // DMA_EN | DIR_RX
    repeat (4) @(posedge fpga_clk);
    if (pico_gpio16_dreq !== 1'b1) begin
      $display("FAIL: HOST_DREQ (Pin 19) did not assert when tagged status word entered RX FIFO!");
      $finish(1);
    end
    // Enter CMD_RX_FIFO streaming mode (1 header beat: RNW=1, TYPE=00011)
    pio_beat(1'b1, 2'b10, 4'b0011, dummy_in);
    pico_stream_rx_word(rx_word, rx_is_status, t_rx_word);
    if (!rx_is_status || rx_word[31:24] !== 8'hA5) begin
      $display("FAIL: Tagged RX status word mismatch! is_status=%b, word=0x%08X", rx_is_status, rx_word);
      $finish(1);
    end

    // 5. Measure IRQ_LINE (Pin 20 / led[5]) -> take_irq_status (F1 Read+W1C) -> CAN sync_csr
    begin
      realtime t_irq_start;
      logic [63:0] ucode_irq_word;
      int nib;
      ucode_irq_word = 64'h0000_0000_0000_0020; // irq_assert (bit 5 = 1)
      pico_write_csr(CSR_IRQ_MASK, 8'hFF, t_csr_wr);
      // Bootload 1 instruction at PC 0x00 over the Pico parallel bus (RNW=0, TYPE=00001)
      pio_beat(1'b1, 2'b00, 4'b0001, dummy_in); // Header: CMD_SRAM_BOOT
      pio_beat(1'b1, 2'b00, 4'h0, dummy_in);    // Target PC low nibble = 0
      pio_beat(1'b1, 2'b01, 4'h0, dummy_in);    // Target PC high nibble = 0
      for (nib = 0; nib < 16; nib = nib + 1) begin
        pio_beat(1'b0, {1'b0, nib[0]}, ucode_irq_word[nib*4 +: 4], dummy_in);
      end
      pico_write_csr(CSR_CORE_CTRL, 8'h01, t_csr_wr); // RUN
      wait (pico_gpio17_irq === 1'b1);
      t_irq_start = $realtime;
      // F1 contract: read CSR_IRQ_STATUS (0x05), then W1C write CSR_IRQ_STATUS, then write CSR_COND_PIN_SEL (0x07)
      pico_read_csr(CSR_IRQ_STATUS, val8, t_csr_rd);
      pico_write_csr(CSR_IRQ_STATUS, val8, t_csr_wr);
      pico_write_csr(CSR_COND_PIN_SEL, 8'h60, t_csr_wr); // HOST_FLAGS_ONLY | HOST_ERROR_PASSIVE
      t_irq_turnaround = $realtime - t_irq_start;
    end

    $display("  [METRIC] CSR Read Wire Time (5 beats):       %0.3f us", (sum_rd / 8.0) / 1000.0);
    $display("  [METRIC] CSR Write Wire Time (5 beats):      %0.3f us", (sum_wr / 8.0) / 1000.0);
    $display("  [METRIC] 32-bit TX FIFO Word Time (8 beats): %0.3f us (min=%0.3f us, max=%0.3f us -> %0.1f kwords/s)",
             (sum_tx / 4.0) / 1000.0, min_tx / 1000.0, max_tx / 1000.0, 1000000.0 / (sum_tx / 4.0));
    $display("  [METRIC] 32-bit RX Tagged Word Time:         %0.3f us", t_rx_word / 1000.0);
    $display("  [METRIC] IRQ -> F1 W1C -> CAN sync_csr:      %0.3f us (deadline <= 11.000 us)", t_irq_turnaround / 1000.0);

    if ((sum_tx / 4.0) > 1350.0 || t_irq_turnaround > 11000.0) begin
      $display("FAIL: Host bus latency exceeded specification bounds!");
      $finish(1);
    end

    $display("REGRESS PASS: tb_pico_host_bus_latency");
    $finish(0);
  end

endmodule
