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
      .rx_fifo_full         (1'b0),
      .rx_fifo_empty        (1'b1),
      .rx_fifo_occ          (2'd0),
      .rx_fifo_rdata        (32'h00000000),

      .tx_frame_done        (1'b0),
      .rx_frame_done        (1'b0),
      .stuff_err            (1'b0),
      .rx_overrun           (1'b0),
      .tx_underrun          (1'b0),
      .rx_framing_err       (1'b0),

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
      .csr_timestamp_b0     (),
      .csr_timestamp_b1     (),
      .csr_timestamp_b2     (),
      .csr_timestamp_b3     (),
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
    integer sample_delay;
    begin
      sample_delay = half_ns / 2;
      miso_val = 8'h00;
      for (b = 7; b >= 0; b = b - 1) begin
        spi_mosi = mosi_val[b];
        #(half_ns); // SCLK low time
        spi_sclk = 1'b1;
        #(sample_delay); // Sample window (mid-pulse)
        miso_val[b] = spi_miso;
        #(half_ns - sample_delay); // Remainder of SCLK high time
        spi_sclk = 1'b0;
      end
    end
  endtask

  task spi_transfer_byte(input [7:0] mosi_val, output [7:0] miso_val);
    spi_transfer_byte_freq(mosi_val, miso_val, 100); // 5 MHz default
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
    spi_query_status_freq(status_val, 100);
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

  // --------------------------------------------------------------------------
  // Main Verification Flow
  // --------------------------------------------------------------------------
  integer pass_count = 0;
  reg [7:0] rdata;
  reg [7:0] st;
  reg [7:0] s0, s1;

  initial begin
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
    // Test 1: Mode-0 MISO Alignment & Chip ID Read across frequencies
    // ------------------------------------------------------------------------
    spi_read_csr_freq(8'h7F, rdata, 100); // 5 MHz
    if (rdata !== 8'h53) begin
      $display("[FAIL] Test 1: Chip ID at 5 MHz read 0x%02X (expected 0x53)", rdata);
      $finish(1);
    end
    spi_read_csr_freq(8'h7F, rdata, 250); // 2 MHz
    if (rdata !== 8'h53) begin
      $display("[FAIL] Test 1: Chip ID at 2 MHz read 0x%02X (expected 0x53)", rdata);
      $finish(1);
    end
    spi_read_csr_freq(8'h7F, rdata, 500); // 1 MHz
    if (rdata !== 8'h53) begin
      $display("[FAIL] Test 1: Chip ID at 1 MHz read 0x%02X (expected 0x53)", rdata);
      $finish(1);
    end
    $display("[PASS] Test 1: Chip ID read 0x53 verified at 1 MHz, 2 MHz, and 5 MHz");
    pass_count = pass_count + 1;

    // ------------------------------------------------------------------------
    // Test 2: Multi-byte Left-Shift Bug Check at 1 MHz, 2 MHz, 5 MHz
    // ------------------------------------------------------------------------
    // At reset, interrupts are masked (CSR_IRQ_MASK = 0), so status is 0x00
    spi_query_status(st);
    if (st !== 8'h00) begin
      $display("[FAIL] Test 2A: Initial masked status was 0x%02X (expected 0x00)", st);
      $finish(1);
    end

    // Unmask TX empty IRQ (CSR_IRQ_MASK[0] = 1). Since TX FIFO is empty at reset,
    // CSR_IRQ_STATUS[0] is pending, so IRQ_LINE (status_byte[0]) asserts high -> status = 0x01!
    spi_write_csr(CSR_IRQ_MASK, 8'h01);

    // Verify both bytes return 0x01 across 1 MHz, 2 MHz, and 5 MHz
    // (confirming NO left-shift bug resulting in 0x01 0x02)
    spi_query_status_2byte_freq(s0, s1, 500); // 1 MHz
    if (s0 !== 8'h01 || s1 !== 8'h01) begin
      $display("[FAIL] Test 2: 1 MHz 2-byte query returned [0x%02X, 0x%02X] (expected [0x01, 0x01])", s0, s1);
      $finish(1);
    end
    spi_query_status_2byte_freq(s0, s1, 250); // 2 MHz
    if (s0 !== 8'h01 || s1 !== 8'h01) begin
      $display("[FAIL] Test 2: 2 MHz 2-byte query returned [0x%02X, 0x%02X] (expected [0x01, 0x01])", s0, s1);
      $finish(1);
    end
    spi_query_status_2byte_freq(s0, s1, 100); // 5 MHz
    if (s0 !== 8'h01 || s1 !== 8'h01) begin
      $display("[FAIL] Test 2: 5 MHz 2-byte query returned [0x%02X, 0x%02X] (expected [0x01, 0x01])", s0, s1);
      $finish(1);
    end
    $display("[PASS] Test 2: Multi-byte query_status returned [0x01, 0x01] cleanly (no left-shift bug) across 1, 2, 5 MHz");
    pass_count = pass_count + 1;

    // Acknowledge TX empty IRQ via W1C on CSR_IRQ_STATUS
    // Note: since TX FIFO remains empty, SBB-07 re-arms bit 0 if still empty.
    // Mask IRQ again so IRQ_LINE drops to 0
    spi_write_csr(CSR_IRQ_MASK, 8'h00);
    spi_query_status(st);
    if (st !== 8'h00) begin
      $display("[FAIL] Test 2B: Status after masking TX empty IRQ was 0x%02X (expected 0x00)", st);
      $finish(1);
    end
    $display("[PASS] Test 2B: TX empty IRQ handled and masked cleanly, status is 0x00");
    pass_count = pass_count + 1;

    // ------------------------------------------------------------------------
    // Test 3: Tagged CSR Read & Write across 1 MHz, 2 MHz, and 5 MHz
    // ------------------------------------------------------------------------
    // 1 MHz: TIMER0_RELOAD_LO = 0x7E
    spi_write_csr_freq(8'h08, 8'h7E, 500);
    spi_read_csr_freq(8'h08, rdata, 500);
    if (rdata !== 8'h7E) begin
      $display("[FAIL] Test 3A: 1 MHz TIMER0_RELOAD_LO mismatch! Got 0x%02X, expected 0x7E", rdata);
      $finish(1);
    end
    // 2 MHz: TIMER0_RELOAD_HI = 0x02
    spi_write_csr_freq(8'h09, 8'h02, 250);
    spi_read_csr_freq(8'h09, rdata, 250);
    if (rdata !== 8'h02) begin
      $display("[FAIL] Test 3B: 2 MHz TIMER0_RELOAD_HI mismatch! Got 0x%02X, expected 0x02", rdata);
      $finish(1);
    end
    // 5 MHz: PRESCALER_DIV = 0x07
    spi_write_csr_freq(8'h0F, 8'h07, 100);
    spi_read_csr_freq(8'h0F, rdata, 100);
    if (rdata !== 8'h07) begin
      $display("[FAIL] Test 3C: 5 MHz PRESCALER_DIV mismatch! Got 0x%02X, expected 0x07", rdata);
      $finish(1);
    end
    $display("[PASS] Test 3: Tagged CSR read/write verified across 1 MHz, 2 MHz, 5 MHz");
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

    $display("=== All tb_fpga_shim tests passed successfully (%0d/6) ===", pass_count);
    $display("REGRESS PASS: tb_fpga_shim");
    $finish(0);
  end

endmodule
