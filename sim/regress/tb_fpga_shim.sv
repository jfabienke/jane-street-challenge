// ============================================================================
// File: sim/regress/tb_fpga_shim.sv
// Project: Jane Street Protocol Emulator ASIC / Gowin FPGA Target
// Description: Comprehensive regression testbench for fpga_spi_shim.sv.
//              Verifies:
//              1. SPI Mode-0 MISO bit alignment (no 1-bit delay on first byte).
//              2. 1-byte vs 2-byte query_status responses.
//              3. Tagged CSR writes and reads with BUSY readiness polling.
//              4. 64-bit microcode word SRAM writes via 19-beat host bursts.
//              5. Chip ID signature (0x53) verification.
//              6. RX FIFO word reads via command 0x05, paced by HOST_DREQ
//                 (CSR_DMA_CTRL = RX), against an SBB-06 RX FIFO.
// ============================================================================

`timescale 1ns/1ps

import proto_pkg::*;

module tb_fpga_shim;

  // 27 MHz core clock (period ~37.037 ns)
  reg clk;
  always #18.518 clk = ~clk;

  reg rst_n;

  // SPI interface
  reg  spi_sclk;
  reg  spi_cs_n;
  reg  spi_mosi;
  wire spi_miso;
  wire irq_to_mcu;

  // Host bus interconnect
  wire [7:0] ui_in;
  wire [7:0] uo_out;

  // SBB-07 wires
  wire        core_run;
  wire        core_step;
  wire        core_reset;
  reg         core_trapped;
  reg  [4:0]  core_active_ucode;
  wire [7:0]  csr_trap_vector;
  wire [2:0]  csr_cond_pin_sel;
  wire        trap_ack;
  wire        csr_error_clear;

  // SRAM interface
  wire        sram_boot_en;
  wire        sram_boot_we;
  wire [7:0]  sram_boot_addr;
  wire [63:0] sram_boot_wdata;
  reg  [63:0] sram_mem [0:255];
  reg  [63:0] sram_rdata_reg;

  // TX FIFO interface
  wire        tx_fifo_push;
  wire [31:0] tx_fifo_wdata;
  reg  [31:0] latched_tx_data;
  reg         tx_pushed;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      latched_tx_data <= 32'd0;
      tx_pushed       <= 1'b0;
    end else begin
      if (tx_fifo_push) begin
        latched_tx_data <= tx_fifo_wdata;
        tx_pushed       <= 1'b1;
      end
    end
  end

  // RX FIFO (SBB-06) behind the host bridge; the tb pushes received words
  reg         rx_push;
  reg  [31:0] rx_wdata;
  wire        rx_fifo_pop;
  wire [31:0] rx_fifo_rdata;
  wire        rx_fifo_empty, rx_fifo_full;
  wire [2:0]  rx_fifo_occ;

  sbb06_fifo #(.DEPTH(4), .WIDTH(32)) u_rx_fifo (
      .clk       (clk),
      .rst_n     (rst_n),
      .push      (rx_push),
      .wdata     (rx_wdata),
      .push2     (1'b0),
      .wdata2    (32'h0),
      .pop       (rx_fifo_pop),
      .rdata     (rx_fifo_rdata),
      .empty     (rx_fifo_empty),
      .full      (rx_fifo_full),
      .occ       (rx_fifo_occ),
      .overflow  (),
      .underflow ()
  );

  // Synchronous SRAM macro read model
  always_ff @(posedge clk) begin
    if (sram_boot_en && sram_boot_we) begin
      sram_mem[sram_boot_addr] <= sram_boot_wdata;
    end
    sram_rdata_reg <= sram_mem[sram_boot_addr];
  end

  // Instantiate SPI Shim DUT
  fpga_spi_shim u_shim (
      .clk         (clk),
      .rst_n       (rst_n),
      .spi_sclk    (spi_sclk),
      .spi_cs_n    (spi_cs_n),
      .spi_mosi    (spi_mosi),
      .spi_miso    (spi_miso),
      .shim_ui_in  (ui_in),
      .shim_uo_out (uo_out),
      .irq_to_mcu  (irq_to_mcu)
  );

  // Instantiate SBB-07 Host Bridge & CSR Subsystem
  sbb07_host u_sbb07 (
      .clk                  (clk),
      .rst_n                (rst_n),
      .ui_in                (ui_in),
      .uo_out               (uo_out),

      .tx_fifo_full         (1'b0),
      .tx_fifo_empty        (1'b1),
      .tx_fifo_occ          (2'd0),
      .tx_fifo_push         (tx_fifo_push),
      .tx_fifo_wdata        (tx_fifo_wdata),
      .rx_fifo_full         (rx_fifo_full),
      .rx_fifo_empty        (rx_fifo_empty),
      .rx_fifo_occ          (rx_fifo_occ),
      .rx_fifo_pop          (rx_fifo_pop),
      .rx_fifo_rdata        (rx_fifo_rdata),

      .tx_frame_done        (1'b0),
      .rx_frame_done        (1'b0),
      .stuff_err            (1'b0),
      .rx_overrun           (1'b0),
      .tx_underrun          (1'b0),
      .rx_framing_err       (1'b0),
      .rx_last_bit_cnt      (6'd32),

      .core_trapped         (core_trapped),
      .core_active_ucode    (core_active_ucode),

      .core_run             (core_run),
      .core_step            (core_step),
      .core_reset           (core_reset),
      .trap_ack             (trap_ack),
      .csr_error_clear      (csr_error_clear),

      .sram_boot_en         (sram_boot_en),
      .sram_boot_we         (sram_boot_we),
      .sram_boot_addr       (sram_boot_addr),
      .sram_boot_wdata      (sram_boot_wdata),
      .sram_boot_rdata      (sram_rdata_reg),

      .csr_trap_vector      (csr_trap_vector),
      .csr_cond_pin_sel     (csr_cond_pin_sel),
      .csr_timer0_reload_lo (),
      .csr_timer0_reload_hi (),
      .csr_timer0_frac      (),
      .csr_timer1_reload_lo (),
      .csr_timer1_reload_hi (),
      .csr_timer1_frac      (),
      .csr_timer_sample_pt  (),
      .csr_prescaler_div    (),
      .csr_glitch_width     (),
      .csr_glitch_trigger   (),
      .csr_timestamp_cfg    (),
      .csr_timer_resync     (),
      .csr_event_latch_ctrl (),
      .clear_glitch_trig    (),
      .clear_event_latch    (),
      .csr_timestamp_b0     (8'h00),
      .csr_timestamp_b1     (8'h00),
      .csr_timestamp_b2     (8'h00),
      .csr_timestamp_b3     (8'h00),
      .csr_tx_shifter_ctrl  (),
      .csr_tx_frame_len     (),
      .csr_rx_shifter_ctrl  (),
      .csr_rx_frame_len     (),
      .csr_shift_clk_pin    (),
      .csr_shift_clk_edge   (),
      .csr_deser_in_pin     (),
      .csr_crc_config       (),
      .csr_crc_poly_b0      (),
      .csr_crc_poly_b1      (),
      .csr_crc_poly_b2      (),
      .csr_crc_poly_b3      (),
      .csr_crc_seed_b0      (),
      .csr_crc_seed_b1      (),
      .csr_crc_seed_b2      (),
      .csr_crc_seed_b3      (),
      .csr_crc_expect_b0    (),
      .csr_crc_expect_b1    (),
      .csr_crc_expect_b2    (),
      .csr_crc_expect_b3    (),
      .csr_hft_hash_lo      (),
      .csr_hft_hash_hi      (),
      .csr_hft_cfg_upper    (),
      .csr_line_mod_config  (),
      .csr_stuffer_config   (),
      .host_flag0           (),
      .host_flag1           (),
      .csr_sync_pat         (),
      .csr_sync_ctrl        (),
      .csr_ch0_out_src      (),
      .csr_ch0_oe_src       (),
      .csr_ch1_out_src      (),
      .csr_ch1_oe_src       (),
      .csr_ch2_out_src      (),
      .csr_ch2_oe_src       (),
      .csr_ch3_out_src      (),
      .csr_ch3_oe_src       (),
      .csr_io_crossbar_ch0  (),
      .csr_io_crossbar_ch1  (),
      .csr_io_crossbar_ch2  (),
      .csr_io_crossbar_ch3  (),
      .csr_io_sync_stages   (),
      .csr_io_glitch_cfg    (),
      .csr_io_arb_ctrl      (),
      .csr_io_spi_mode      (),

      .ucode_imm_dest       (2'b00),
      .ucode_imm            (8'h00),
      .ucode_csr_strobe     (1'b0),
      .ucode_csr_addr       (7'h00),
      .ucode_dma_req_trig   (1'b0),
      .ucode_irq_assert     (1'b0)
  );

  // --------------------------------------------------------------------------
  // SPI Master Tasks (Mode 0: CPOL=0, CPHA=0; Multi-Frequency Support)
  // --------------------------------------------------------------------------
  task spi_transfer_byte_freq(input [7:0] mosi_val, output [7:0] miso_val, input integer half_ns);
    integer b;
    begin
      miso_val = 8'h00;
      for (b = 7; b >= 0; b = b - 1) begin
        spi_mosi = mosi_val[b];
        #(half_ns); // SCLK low phase
        spi_sclk = 1'b1;
        miso_val[b] = spi_miso; // Sample on rising edge (Mode-0 master standard)
        #(half_ns); // SCLK high phase
        spi_sclk = 1'b0;
      end
    end
  endtask

  task spi_transfer_byte(input [7:0] mosi_val, output [7:0] miso_val);
    spi_transfer_byte_freq(mosi_val, miso_val, 250); // 2 MHz default
  endtask

  task spi_query_status_freq(output [7:0] status_val, input integer half_ns);
    begin
      spi_cs_n = 1'b0;
      #150; // Guard time after CS assertion
      spi_transfer_byte_freq(8'h00, status_val, half_ns);
      #100;
      spi_cs_n = 1'b1;
      #200; // Inter-frame guard
    end
  endtask

  task spi_query_status(output [7:0] status_val);
    spi_query_status_freq(status_val, 250); // 2 MHz default
  endtask

  task spi_query_status_2byte_freq(output [7:0] s0, output [7:0] s1, input integer half_ns);
    begin
      spi_cs_n = 1'b0;
      #150;
      spi_transfer_byte_freq(8'h00, s0, half_ns);
      spi_transfer_byte_freq(8'h00, s1, half_ns);
      #100;
      spi_cs_n = 1'b1;
      #200;
    end
  endtask

  task spi_write_csr_freq(input [7:0] addr, input [7:0] val, input integer half_ns);
    reg [7:0] rx_dummy;
    reg [7:0] status_val;
    begin
      spi_cs_n = 1'b0;
      #150;
      spi_transfer_byte_freq(8'h01, rx_dummy, half_ns); // CMD_CSR_WRITE
      spi_transfer_byte_freq(addr, rx_dummy, half_ns);
      spi_transfer_byte_freq(val, rx_dummy, half_ns);
      #100;
      spi_cs_n = 1'b1;
      #200;

      // Poll until BUSY deasserts
      do begin
        spi_query_status_freq(status_val, half_ns);
      end while (status_val[7] == 1'b1);
    end
  endtask

  task spi_write_csr(input [7:0] addr, input [7:0] val);
    spi_write_csr_freq(addr, val, 100);
  endtask

  task spi_read_csr_freq(input [7:0] addr, output [7:0] rdata, input integer half_ns);
    reg [7:0] rx_dummy;
    reg [7:0] status_val;
    begin
      // Frame 1: Issue CSR Read command [0x02, addr]
      spi_cs_n = 1'b0;
      #150;
      spi_transfer_byte_freq(8'h02, rx_dummy, half_ns); // CMD_CSR_READ
      spi_transfer_byte_freq(addr, rx_dummy, half_ns);
      #100;
      spi_cs_n = 1'b1;
      #200;

      // Frame 2: Transfer 2 bytes [status][data] - poll until BUSY deasserts
      do begin
        spi_cs_n = 1'b0;
        #150;
        spi_transfer_byte_freq(8'h00, status_val, half_ns); // Byte 0: status
        spi_transfer_byte_freq(8'h00, rdata, half_ns);      // Byte 1: data
        #100;
        spi_cs_n = 1'b1;
        #200;
      end while (status_val[7] == 1'b1);
    end
  endtask

  task spi_read_csr(input [7:0] addr, output [7:0] rdata);
    spi_read_csr_freq(addr, rdata, 100);
  endtask

  task spi_write_sram_word(input [7:0] pc_addr, input [63:0] ucode_word);
    reg [7:0] rx_dummy;
    reg [7:0] status_val;
    integer i;
    begin
      spi_cs_n = 1'b0;
      #150;
      spi_transfer_byte(8'h03, rx_dummy); // CMD_SRAM_WRITE
      spi_transfer_byte(pc_addr, rx_dummy);
      for (i = 0; i < 8; i = i + 1) begin
        spi_transfer_byte(ucode_word[i*8 +: 8], rx_dummy);
      end
      #100;
      spi_cs_n = 1'b1;
      #200;

      // Poll until SRAM write finishes on host bus (19 beats)
      do begin
        spi_query_status(status_val);
      end while (status_val[7] == 1'b1);
    end
  endtask

  task spi_write_sram_word_unpaced(input [7:0] pc_addr, input [63:0] ucode_word, input integer half_ns);
    reg [7:0] rx_dummy;
    integer i;
    begin
      spi_cs_n = 1'b0;
      #150;
      spi_transfer_byte_freq(8'h03, rx_dummy, half_ns); // CMD_SRAM_WRITE
      spi_transfer_byte_freq(pc_addr, rx_dummy, half_ns);
      for (i = 0; i < 8; i = i + 1) begin
        spi_transfer_byte_freq(ucode_word[i*8 +: 8], rx_dummy, half_ns);
      end
      #100;
      spi_cs_n = 1'b1;
    end
  endtask

  task spi_write_tx_word(input [31:0] tx_val);
    reg [7:0] rx_dummy;
    reg [7:0] status_val;
    integer i;
    begin
      do begin
        spi_query_status(status_val);
      end while (status_val[7] == 1'b1);

      spi_cs_n = 1'b0;
      #150;
      spi_transfer_byte(8'h04, rx_dummy); // CMD_TX_FIFO_WRITE
      for (i = 0; i < 4; i = i + 1) begin
        spi_transfer_byte(tx_val[i*8 +: 8], rx_dummy);
      end
      #100;
      spi_cs_n = 1'b1;

      // Poll until TX FIFO write finishes on host bus
      do begin
        spi_query_status(status_val);
      end while (status_val[7] == 1'b1);
    end
  endtask

  // RX FIFO read (command 0x05): one-byte command frame, then poll 5-byte
  // frames [status][w7:0][w15:8][w23:16][w31:24] until BUSY clears.
  task spi_read_rx_word(output [31:0] word);
    reg [7:0] rx_dummy;
    reg [7:0] status_val;
    reg [7:0] b0, b1, b2, b3;
    begin
      spi_cs_n = 1'b0;
      #150;
      spi_transfer_byte(8'h05, rx_dummy); // CMD_RX_FIFO_READ
      #100;
      spi_cs_n = 1'b1;
      #200;
      do begin
        spi_cs_n = 1'b0;
        #150;
        spi_transfer_byte(8'h00, status_val);
        spi_transfer_byte(8'h00, b0);
        spi_transfer_byte(8'h00, b1);
        spi_transfer_byte(8'h00, b2);
        spi_transfer_byte(8'h00, b3);
        #100;
        spi_cs_n = 1'b1;
        #200;
      end while (status_val[7] == 1'b1);
      word = {b3, b2, b1, b0};
    end
  endtask

  task rx_push_word(input [31:0] w);
    begin
      @(posedge clk); #1;
      rx_wdata = w; rx_push = 1'b1;
      @(posedge clk); #1;
      rx_push = 1'b0;
    end
  endtask

  // --------------------------------------------------------------------------
  // Main Verification Flow
  // --------------------------------------------------------------------------
  integer pass_count = 0;
  reg [7:0] rdata;
  reg [7:0] st;
  reg [7:0] s0, s1;
  reg [31:0] rx_got [0:7];
  reg [31:0] rword;
  integer    nread;

  initial begin
    rx_push = 1'b0;
    rx_wdata = 32'h0;
    clk = 1'b0;
    rst_n = 1'b0;
    spi_sclk = 1'b0;
    spi_cs_n = 1'b1;
    spi_mosi = 1'b0;
    core_trapped = 1'b0;
    core_active_ucode = 5'd0;

    #200;
    rst_n = 1'b1;
    #200;

    $display("=== Starting tb_fpga_shim Test Suite ===");

    // ------------------------------------------------------------------------
    // Test 1: Mode-0 MISO Alignment & Chip ID Read across frequencies (2, 4, 6 MHz)
    // ------------------------------------------------------------------------
    spi_read_csr_freq(8'h7F, rdata, 83);  // 6 MHz
    if (rdata !== 8'h53) begin
      $display("[FAIL] Test 1: Chip ID at 6 MHz read 0x%02X (expected 0x53)", rdata);
      $finish(1);
    end
    spi_read_csr_freq(8'h7F, rdata, 125); // 4 MHz
    if (rdata !== 8'h53) begin
      $display("[FAIL] Test 1: Chip ID at 4 MHz read 0x%02X (expected 0x53)", rdata);
      $finish(1);
    end
    spi_read_csr_freq(8'h7F, rdata, 250); // 2 MHz
    if (rdata !== 8'h53) begin
      $display("[FAIL] Test 1: Chip ID at 2 MHz read 0x%02X (expected 0x53)", rdata);
      $finish(1);
    end
    $display("[PASS] Test 1: Chip ID read 0x53 verified at 2 MHz, 4 MHz, and 6 MHz (rising-edge sampling)");
    pass_count = pass_count + 1;

    // ------------------------------------------------------------------------
    // Test 2: Multi-byte Left-Shift Bug Check at 2 MHz, 4 MHz, 6 MHz
    // ------------------------------------------------------------------------
    // At reset, interrupts are masked (CSR_IRQ_MASK = 0), so status is 0x00
    spi_query_status(st);
    if (st !== 8'h00) begin
      $display("[FAIL] Test 2A: Initial masked status was 0x%02X (expected 0x00)", st);
      $finish(1);
    end

    // Unmask TX empty IRQ (CSR_IRQ_MASK[0] = 1). Since TX FIFO is empty at reset,
    // CSR_IRQ_STATUS[0] is asserted level-sensitively, so IRQ_LINE asserts high -> status = 0x01!
    spi_write_csr(CSR_IRQ_MASK, 8'h01);

    // Verify both bytes return 0x01 across 2 MHz, 4 MHz, and 6 MHz
    // (confirming clean byte-boundary handoff with NO left-shift bug)
    spi_query_status_2byte_freq(s0, s1, 250); // 2 MHz
    if (s0 !== 8'h01 || s1 !== 8'h01) begin
      $display("[FAIL] Test 2: 2 MHz 2-byte query returned [0x%02X, 0x%02X] (expected [0x01, 0x01])", s0, s1);
      $finish(1);
    end
    spi_query_status_2byte_freq(s0, s1, 125); // 4 MHz
    if (s0 !== 8'h01 || s1 !== 8'h01) begin
      $display("[FAIL] Test 2: 4 MHz 2-byte query returned [0x%02X, 0x%02X] (expected [0x01, 0x01])", s0, s1);
      $finish(1);
    end
    spi_query_status_2byte_freq(s0, s1, 83);  // 6 MHz
    if (s0 !== 8'h01 || s1 !== 8'h01) begin
      $display("[FAIL] Test 2: 6 MHz 2-byte query returned [0x%02X, 0x%02X] (expected [0x01, 0x01])", s0, s1);
      $finish(1);
    end
    $display("[PASS] Test 2: Multi-byte query_status returned [0x01, 0x01] cleanly (no left-shift bug) across 2, 4, 6 MHz");
    pass_count = pass_count + 1;

    // Test 2B: TX-empty IRQ level-sensitive behavior
    // Writing 1 to CSR_IRQ_STATUS[0] acknowledges any edge, but because tx_fifo_empty remains
    // asserted high, the condition immediately re-arms (standard UART TXE behavior).
    // Masking IRQ_MASK drops IRQ_LINE to 0.
    spi_write_csr(CSR_IRQ_MASK, 8'h00);
    spi_query_status(st);
    if (st !== 8'h00) begin
      $display("[FAIL] Test 2B: Status after masking TX empty IRQ was 0x%02X (expected 0x00)", st);
      $finish(1);
    end
    $display("[PASS] Test 2B: TX empty level behavior and masking verified, status is 0x00");
    pass_count = pass_count + 1;

    // ------------------------------------------------------------------------
    // Test 3: Tagged CSR Read & Write across 2 MHz, 4 MHz, and 6 MHz
    // ------------------------------------------------------------------------
    // 2 MHz: TIMER0_RELOAD_LO = 0x7E
    spi_write_csr_freq(8'h08, 8'h7E, 250);
    spi_read_csr_freq(8'h08, rdata, 250);
    if (rdata !== 8'h7E) begin
      $display("[FAIL] Test 3A: 2 MHz TIMER0_RELOAD_LO mismatch! Got 0x%02X, expected 0x7E", rdata);
      $finish(1);
    end
    // 4 MHz: TIMER0_RELOAD_HI = 0x02
    spi_write_csr_freq(8'h09, 8'h02, 125);
    spi_read_csr_freq(8'h09, rdata, 125);
    if (rdata !== 8'h02) begin
      $display("[FAIL] Test 3B: 4 MHz TIMER0_RELOAD_HI mismatch! Got 0x%02X, expected 0x02", rdata);
      $finish(1);
    end
    // 6 MHz: PRESCALER_DIV = 0x07
    spi_write_csr_freq(8'h0F, 8'h07, 83);
    spi_read_csr_freq(8'h0F, rdata, 83);
    if (rdata !== 8'h07) begin
      $display("[FAIL] Test 3C: 6 MHz PRESCALER_DIV mismatch! Got 0x%02X, expected 0x07", rdata);
      $finish(1);
    end
    $display("[PASS] Test 3: Tagged CSR read/write verified across 2 MHz, 4 MHz, 6 MHz");
    pass_count = pass_count + 1;

    // ------------------------------------------------------------------------
    // Test 4: BUSY Collision Immunity with MSB=1 Legal Data (2-byte response frame [status][data])
    // ------------------------------------------------------------------------
    // Write legal values with MSB=1: 0x80, 0x81, 0x82, 0x83
    spi_write_csr(CSR_TIMER0_FRAC, 8'h80);
    spi_write_csr(CSR_TIMER1_FRAC, 8'h81);
    spi_write_csr(CSR_GLITCH_WIDTH, 8'h82);
    spi_write_csr(CSR_GLITCH_TRIGGER, 8'h83);

    spi_read_csr(CSR_TIMER0_FRAC, rdata);
    if (rdata !== 8'h80) begin
      $display("[FAIL] Test 4: CSR_TIMER0_FRAC readback mismatch! Got 0x%02X, expected 0x80", rdata);
      $finish(1);
    end
    spi_read_csr(CSR_TIMER1_FRAC, rdata);
    if (rdata !== 8'h81) begin
      $display("[FAIL] Test 4: CSR_TIMER1_FRAC readback mismatch! Got 0x%02X, expected 0x81", rdata);
      $finish(1);
    end
    spi_read_csr(CSR_GLITCH_WIDTH, rdata);
    if (rdata !== 8'h82) begin
      $display("[FAIL] Test 4: CSR_GLITCH_WIDTH readback mismatch! Got 0x%02X, expected 0x82", rdata);
      $finish(1);
    end
    spi_read_csr(CSR_GLITCH_TRIGGER, rdata);
    if (rdata !== 8'h83) begin
      $display("[FAIL] Test 4: CSR_GLITCH_TRIGGER readback mismatch! Got 0x%02X, expected 0x83", rdata);
      $finish(1);
    end
    $display("[PASS] Test 4: Legal MSB=1 values (0x80..0x83) read back cleanly without BUSY collision");
    pass_count = pass_count + 1;

    // ------------------------------------------------------------------------
    // Test 5: 64-Bit Microcode SRAM Write Burst
    // ------------------------------------------------------------------------
    spi_write_sram_word(8'h20, 64'h0123_4567_89AB_CDEF);
    #100;
    if (sram_mem[8'h20] === 64'h0123_4567_89AB_CDEF) begin
      $display("[PASS] Test 5: 64-bit microcode word at PC=0x20 verified in SRAM: 0x%016X", sram_mem[8'h20]);
      pass_count = pass_count + 1;
    end else begin
      $display("[FAIL] Test 5: SRAM[0x20] = 0x%016X (expected 0x0123456789ABCDEF)", sram_mem[8'h20]);
      $finish(1);
    end

    // ------------------------------------------------------------------------
    // Test 6: Unpaced Back-to-Back Commands with 0.5 us CS Gap (OVERRUN Protection)
    // ------------------------------------------------------------------------
    // Initialize CSR_RX_FRAME_LEN to 0x00
    spi_write_csr(CSR_RX_FRAME_LEN, 8'h00);

    // Issue Word 0x40 at 2 MHz
    spi_write_sram_word_unpaced(8'h40, 64'h1111_2222_3333_4444, 250);
    // Minimal CS gap: 500 ns (0.5 us) - host bus SRAM write takes ~5.6 us (19 beats * 8 cycles @ 27 MHz)
    #500;
    // Issue Word 0x41 immediately without polling BUSY:
    // This MUST be discarded by the shim's atomic frame protection and set OVERRUN!
    spi_write_sram_word_unpaced(8'h41, 64'h5555_6666_7777_8888, 250);
    #500;

    // Query status: must report OVERRUN (bit 6 = 1)
    spi_query_status(st);
    if (st[6] !== 1'b1) begin
      $display("[FAIL] Test 6: Expected OVERRUN status bit 6 to be set, got 0x%02X", st);
      $finish(1);
    end

    // Wait for Word 0x40 to finish executing on host bus
    do begin
      spi_query_status(st);
    end while (st[7] == 1'b1);

    // Verify Word 0x40 landed, Word 0x41 was NOT written, and NO spurious CSR write occurred
    if (sram_mem[8'h40] !== 64'h1111_2222_3333_4444) begin
      $display("[FAIL] Test 6: Word 0x40 missing from SRAM!");
      $finish(1);
    end
    if (sram_mem[8'h41] === 64'h5555_6666_7777_8888) begin
      $display("[FAIL] Test 6: Word 0x41 was written despite overrun!");
      $finish(1);
    end
    // Check CSR_RX_FRAME_LEN (0x13): must not have been overwritten by word 0x41's payload
    spi_read_csr(CSR_RX_FRAME_LEN, rdata);
    if (rdata !== 8'h00) begin
      $display("[FAIL] Test 6: Spurious write to CSR_RX_FRAME_LEN! Got 0x%02X, expected 0x00", rdata);
      $finish(1);
    end
    $display("[PASS] Test 6: Unpaced back-to-back command cleanly rejected, OVERRUN bit asserted, zero state corruption");
    pass_count = pass_count + 1;

    // ------------------------------------------------------------------------
    // Test 7: Paced Back-to-Back Commands with Busy Polling (Driver behavior)
    // ------------------------------------------------------------------------
    // Clear overrun via W1C write to CSR_IRQ_STATUS
    spi_write_csr(CSR_IRQ_STATUS, 8'hFF);
    spi_query_status(st);
    if (st[6] !== 1'b0) begin
      $display("[FAIL] Test 7: Expected OVERRUN bit to clear after CSR_IRQ_STATUS write, got 0x%02X", st);
      $finish(1);
    end

    // Write Word 0x50 and Word 0x51 with proper busy polling
    spi_write_sram_word(8'h50, 64'hAAAA_BBBB_CCCC_DDDD);
    spi_write_sram_word(8'h51, 64'h1234_5678_9ABC_DEF0);

    if (sram_mem[8'h50] !== 64'hAAAA_BBBB_CCCC_DDDD || sram_mem[8'h51] !== 64'h1234_5678_9ABC_DEF0) begin
      $display("[FAIL] Test 7: Paced words missing from SRAM!");
      $finish(1);
    end
    spi_query_status(st);
    if (st[6] !== 1'b0) begin
      $display("[FAIL] Test 7: OVERRUN unexpectedly set after paced writes, status=0x%02X", st);
      $finish(1);
    end
    $display("[PASS] Test 7: Paced back-to-back writes verified in SRAM with zero OVERRUN");
    pass_count = pass_count + 1;

    // ------------------------------------------------------------------------
    // Test 8: 32-Bit TX FIFO Stream Write via SPI Command 0x04
    // ------------------------------------------------------------------------
    tx_pushed = 1'b0;
    spi_write_tx_word(32'hDEAD_BEEF);
    #500;
    if (tx_pushed && latched_tx_data === 32'hDEAD_BEEF) begin
      $display("[PASS] Test 8: 32-bit TX FIFO write (0xDEADBEEF) verified through SBB-07 framer");
      pass_count = pass_count + 1;
    end else begin
      $display("[FAIL] Test 8: TX FIFO write failed! pushed=%0d, data=0x%08X", tx_pushed, latched_tx_data);
      $finish(1);
    end

    // ------------------------------------------------------------------------
    // Test 9: RX FIFO Word Reads via SPI Command 0x05, Paced by HOST_DREQ
    // The MCU checks DREQ (status bit 1, CSR_DMA_CTRL = RX) before every
    // word and reads until DREQ drops (SBB-07 section 2.5 host rule).
    // ------------------------------------------------------------------------
    spi_write_csr(CSR_DMA_CTRL, 8'h03);           // DMA enable, dir RX, wm 00
    spi_query_status(st);
    if (st[1] !== 1'b0) begin
      $display("[FAIL] Test 9: DREQ high with an empty RX FIFO, status=0x%02X", st);
      $finish(1);
    end
    rx_push_word(32'h1122_3344);
    rx_push_word(32'hA5A5_5A5A);
    rx_push_word(32'hCAFE_F00D);
    nread = 0;
    spi_query_status(st);
    while (st[1] === 1'b1 && nread < 8) begin
      spi_read_rx_word(rword);
      rx_got[nread] = rword;
      nread = nread + 1;
      spi_query_status(st);
    end
    if (nread != 3 || rx_got[0] !== 32'h1122_3344 || rx_got[1] !== 32'hA5A5_5A5A || rx_got[2] !== 32'hCAFE_F00D) begin
      $display("[FAIL] Test 9: read %0d words 0x%08X 0x%08X 0x%08X (want 3: 11223344 A5A55A5A CAFEF00D)",
               nread, rx_got[0], rx_got[1], rx_got[2]);
      $finish(1);
    end
    if (!rx_fifo_empty || st[6] !== 1'b0) begin
      $display("[FAIL] Test 9: after reading, RX FIFO empty=%0d status=0x%02X", rx_fifo_empty, st);
      $finish(1);
    end
    // A word that arrives after DREQ dropped is read on the next DREQ
    rx_push_word(32'h0BAD_C0DE);
    spi_query_status(st);
    if (st[1] !== 1'b1) begin
      $display("[FAIL] Test 9: DREQ low after a new RX word, status=0x%02X", st);
      $finish(1);
    end
    spi_read_rx_word(rword);
    spi_query_status(st);
    if (rword !== 32'h0BAD_C0DE || st[1] !== 1'b0) begin
      $display("[FAIL] Test 9: late word read 0x%08X, status=0x%02X (want 0BADC0DE, DREQ low)", rword, st);
      $finish(1);
    end
    // A CSR read after an RX read returns the CSR byte, not RX data
    spi_read_csr(8'h7F, rdata);
    if (rdata !== 8'h53) begin
      $display("[FAIL] Test 9: Chip ID after RX reads = 0x%02X", rdata);
      $finish(1);
    end
    $display("[PASS] Test 9: RX FIFO words read in order via command 0x05, paced by HOST_DREQ");
    pass_count = pass_count + 1;

    $display("=== All tb_fpga_shim tests passed successfully (%0d/9) ===", pass_count);
    $display("REGRESS PASS: tb_fpga_shim");
    $finish(0);
  end

endmodule
