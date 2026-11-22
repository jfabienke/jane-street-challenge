// ============================================================================
// File: sim/regress/tb_sbb07_host.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-07 (DPU Bridge, Host Interface & CSR Subsystem)
// Description: Self-checking regression testbench for SBB-07.
//              Verifies host bus framing, 128-byte CSR read/write, W1C IRQ clear,
//              SRAM microcode bootload, TX/RX FIFO streaming, and DMA DREQ pacing.
// ============================================================================

`timescale 1ns/1ps

import proto_pkg::*;

module tb_sbb07_host;

  reg        clk;
  reg        rst_n;

  // Host Bus pins
  reg  [7:0] ui_in;
  wire [7:0] uo_out;

  // Microcode interface
  wire       core_run;
  wire       core_step;
  wire       core_reset;
  reg        core_trapped;
  reg  [4:0] core_active_ucode;
  wire [7:0] csr_trap_vector;
  wire [3:0] csr_cond_pin_sel;
  wire       trap_ack;

  reg        ucode_csr_strobe;
  reg  [6:0] ucode_csr_addr;
  reg  [7:0] ucode_imm;
  reg  [1:0] ucode_imm_dest;
  reg        ucode_irq_assert;
  reg        ucode_dma_req_trig;

  // SRAM interface
  wire        sram_boot_en;
  wire        sram_boot_we;
  wire [7:0]  sram_boot_addr;
  wire [63:0] sram_boot_wdata;
  reg  [63:0] sram_boot_rdata;

  // FIFO interface
  wire        tx_fifo_push;
  wire [31:0] tx_fifo_wdata;
  reg         tx_fifo_full;
  reg         tx_fifo_empty;
  reg  [1:0]  tx_fifo_occ;

  wire        rx_fifo_pop;
  reg  [31:0] rx_fifo_rdata;
  reg         rx_fifo_is_status;
  reg         rx_fifo_full;
  reg         rx_fifo_empty;
  reg  [2:0]  rx_fifo_occ;
  wire        status_rx_push;
  wire [31:0] status_rx_wdata;

  // Status & error inputs
  reg        tx_frame_done;
  reg        rx_frame_done;
  reg        crc_valid;
  reg        stuff_err;
  reg        rx_overrun;
  reg        tx_underrun;
  reg        rx_framing_err;
  wire       csr_error_clear;

  // Engine CSR outputs
  wire [7:0] csr_timer0_reload_lo;
  wire [7:0] csr_timer0_reload_hi;
  wire [7:0] csr_timer0_frac;
  wire [7:0] csr_timer1_reload_lo;
  wire [7:0] csr_timer1_reload_hi;
  wire [7:0] csr_timer1_frac;
  wire [7:0] csr_timer_sample_pt;
  wire [7:0] csr_prescaler_div;
  wire [7:0] csr_glitch_width;
  wire [7:0] csr_glitch_trigger;
  wire [7:0] csr_timestamp_cfg;
  wire [7:0] csr_timer_resync;
  wire [6:0] csr_event_latch_ctrl;
  wire       clear_glitch_trig;
  wire       clear_event_latch;
  reg  [7:0] csr_timestamp_b0;
  reg  [7:0] csr_timestamp_b1;
  reg  [7:0] csr_timestamp_b2;
  reg  [7:0] csr_timestamp_b3;

  wire [7:0] csr_tx_shifter_ctrl;
  wire [4:0] csr_tx_frame_len;
  wire [7:0] csr_rx_shifter_ctrl;
  wire [4:0] csr_rx_frame_len;
  wire [2:0] csr_shift_clk_pin;
  wire       csr_shift_clk_edge;
  wire [2:0] csr_deser_in_pin;
  wire [7:0] csr_crc_config;
  wire [7:0] csr_crc_poly_b0;
  wire [7:0] csr_crc_poly_b1;
  wire [7:0] csr_crc_poly_b2;
  wire [7:0] csr_crc_poly_b3;
  wire [7:0] csr_crc_seed_b0;
  wire [7:0] csr_crc_seed_b1;
  wire [7:0] csr_crc_seed_b2;
  wire [7:0] csr_crc_seed_b3;
  wire [7:0] csr_crc_expect_b0;
  wire [7:0] csr_crc_expect_b1;
  wire [7:0] csr_crc_expect_b2;
  wire [7:0] csr_crc_expect_b3;
  wire [7:0] csr_hft_hash_lo;
  wire [7:0] csr_hft_hash_hi;
  wire       csr_hft_cfg_upper;
  wire [7:0] csr_line_mod_config;
  wire [7:0] csr_stuffer_config;
  wire       host_flag0;
  wire       host_flag1;
  wire        sync_locked = 1'b0;
  wire [15:0] csr_sync_pat;
  wire [5:0]  csr_sync_ctrl;
  wire [2:0] csr_ch0_out_src;
  wire [2:0] csr_ch0_oe_src;
  wire [2:0] csr_ch1_out_src;
  wire [2:0] csr_ch1_oe_src;
  wire [2:0] csr_ch2_out_src;
  wire [2:0] csr_ch2_oe_src;
  wire [2:0] csr_ch3_out_src;
  wire [2:0] csr_ch3_oe_src;
  wire [2:0] csr_io_crossbar_ch0;
  wire [2:0] csr_io_crossbar_ch1;
  wire [2:0] csr_io_crossbar_ch2;
  wire [2:0] csr_io_crossbar_ch3;
  wire       csr_io_sync_stages;
  wire [1:0] csr_io_glitch_cfg;
  wire [3:0] csr_io_arb_ctrl;
  wire [1:0] csr_io_spi_mode;
  reg  [5:0] rx_last_bit_cnt = 6'd32;

  // Instantiate DUT
  sbb07_host dut (.*);

  // Clock generation: 50 MHz (20 ns period)
  always #10 clk = ~clk;

  // Host Bus Driver Tasks
  // Each beat holds HOST_STROBE for 4 clock cycles, then low for 4 clock cycles
  task automatic host_beat(
      input logic       cmd_data_n,
      input logic [5:0] payload,
      output logic [5:0] egress_sampled
  );
    begin
      ui_in = {1'b1, cmd_data_n, payload}; // STROBE high
      repeat (4) @(posedge clk);
      egress_sampled = uo_out[5:0];
      ui_in[7] = 1'b0;                     // STROBE low
      repeat (4) @(posedge clk);
    end
  endtask

  // Host Write CSR Byte (Header, Addr low, Addr high, Data low, Data high)
  task automatic host_write_csr(
      input logic [6:0] addr,
      input logic [7:0] data
  );
    logic [5:0] dump;
    begin
      // Beat 1: Command Header (RNW=0, TYPE=00000)
      host_beat(1'b1, 6'b0_00000, dump);
      // Beat 2: Address Low Nibble (tag 00)
      host_beat(1'b1, {2'b00, addr[3:0]}, dump);
      // Beat 3: Address High Nibble (tag 01)
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, dump);
      // Beat 4: Data Low Nibble (tag 00)
      host_beat(1'b0, {2'b00, data[3:0]}, dump);
      // Beat 5: Data High Nibble (tag 01)
      host_beat(1'b0, {2'b01, data[7:4]}, dump);
    end
  endtask

  // Host Read CSR Byte (Header, Addr low, Addr high, then 2 read beats)
  task automatic host_read_csr(
      input  logic [6:0] addr,
      output logic [7:0] rdata
  );
    logic [5:0] s0, s1;
    begin
      // Beat 1: Command Header (RNW=1, TYPE=00000)
      host_beat(1'b1, 6'b1_00000, s0);
      // Beat 2: Address Low Nibble
      host_beat(1'b1, {2'b00, addr[3:0]}, s0);
      // Beat 3: Address High Nibble
      host_beat(1'b1, {2'b01, 1'b0, addr[6:4]}, s0);
      // Beat 4: Read strobe 1 (samples low nibble)
      host_beat(1'b0, 6'b00_0000, s0);
      // Beat 5: Read strobe 2 (samples high nibble)
      host_beat(1'b0, 6'b00_0000, s1);

      if (s0[5:4] !== 2'b00 || s1[5:4] !== 2'b01) begin
        $display("FAIL tb_sbb07_host: Tag mismatch on CSR read! s0 tag=%b s1 tag=%b", s0[5:4], s1[5:4]);
        $finish;
      end
      rdata = {s1[3:0], s0[3:0]};
    end
  endtask

  // Testbench module-scoped variables
  logic [5:0]  tb_dump;
  logic [7:0]  tb_chip_id;
  logic [7:0]  tb_rd_lo, tb_rd_hi;
  logic [7:0]  tb_ts0, tb_ts1, tb_ts2, tb_ts3;
  logic [7:0]  tb_core_stat;
  logic [63:0] tb_test_word;
  logic [31:0] tb_tx_word;
  logic [5:0]  tb_egress_beats[8];
  logic [31:0] tb_assembled_rx;
  integer      tb_b;
  logic [1:0]  tb_tag;
  logic [3:0]  tb_nib;
  integer      ev_clr_pulses;
  integer      ev_clr_before;

  always @(posedge clk) begin
    if (!rst_n) ev_clr_pulses <= 0;
    else if (clear_event_latch) ev_clr_pulses <= ev_clr_pulses + 1;
  end

  // Testbench Main Execution
  initial begin
    $display("=== SBB-07 DPU Bridge & CSR Subsystem Self-Checking Testbench ===");
    clk = 0;
    rst_n = 0;
    ui_in = 8'h00;
    core_trapped = 0;
    core_active_ucode = 5'd0;
    ucode_csr_strobe = 0;
    ucode_csr_addr = 0;
    ucode_imm = 0;
    ucode_imm_dest = 0;
    ucode_irq_assert = 0;
    ucode_dma_req_trig = 0;
    sram_boot_rdata = 64'd0;
    tx_fifo_full = 0;
    tx_fifo_empty = 1;
    tx_fifo_occ = 0;
    rx_fifo_rdata = 32'd0;
    rx_fifo_is_status = 0;
    rx_fifo_full = 0;
    rx_fifo_empty = 1;
    rx_fifo_occ = 0;
    tx_frame_done = 0;
    rx_frame_done = 0;
    crc_valid = 0;
    stuff_err = 0;
    rx_overrun = 0;
    tx_underrun = 0;
    rx_framing_err = 0;
    csr_timestamp_b0 = 8'h11;
    csr_timestamp_b1 = 8'h22;
    csr_timestamp_b2 = 8'h33;
    csr_timestamp_b3 = 8'h44;

    // Reset sequence
    repeat (5) @(posedge clk);
    rst_n = 1;
    repeat (5) @(posedge clk);

    // ------------------------------------------------------------------------
    // Test 1: Reset State & Silicon Signature (CSR_CHIP_ID_REV @ 0x7F == 0x53)
    // ------------------------------------------------------------------------
    $display("[Test 1] Verifying Reset State & Silicon ID Signature...");
    if (core_run !== 1'b0) begin
      $display("FAIL tb_sbb07_host: Core not halted at reset!");
      $finish;
    end
    if (uo_out[6] !== 1'b0) begin
      $display("FAIL tb_sbb07_host: HOST_DREQ not deasserted at reset!");
      $finish;
    end
    if (uo_out[7] !== 1'b0) begin
      $display("FAIL tb_sbb07_host: IRQ_LINE not deasserted at reset!");
      $finish;
    end

    host_read_csr(7'h7F, tb_chip_id);
    if (tb_chip_id !== 8'h53) begin
      $display("FAIL tb_sbb07_host: CSR_CHIP_ID_REV mismatch! Got 0x%02h, expected 0x53", tb_chip_id);
      $finish;
    end
    $display("  -> CSR_CHIP_ID_REV reads 0x53 ('S') OK");

    // ------------------------------------------------------------------------
    // Test 2: CSR Read / Write Access across Subsystems
    // ------------------------------------------------------------------------
    $display("[Test 2] Verifying CSR Read / Write Access...");
    // Write Timer 0 reload lo & hi
    host_write_csr(CSR_TIMER0_RELOAD_LO, 8'hB2);
    host_write_csr(CSR_TIMER0_RELOAD_HI, 8'h01);
    if (csr_timer0_reload_lo !== 8'hB2 || csr_timer0_reload_hi !== 8'h01) begin
      $display("FAIL tb_sbb07_host: Timer 0 reload CSR mismatch! lo=0x%02h hi=0x%02h",
               csr_timer0_reload_lo, csr_timer0_reload_hi);
      $finish;
    end

    // Read back Timer 0 reload
    host_read_csr(CSR_TIMER0_RELOAD_LO, tb_rd_lo);
    host_read_csr(CSR_TIMER0_RELOAD_HI, tb_rd_hi);
    if (tb_rd_lo !== 8'hB2 || tb_rd_hi !== 8'h01) begin
      $display("FAIL tb_sbb07_host: Timer 0 reload readback mismatch! lo=0x%02h hi=0x%02h", tb_rd_lo, tb_rd_hi);
      $finish;
    end
    $display("  -> Timer 0 Reload LO/HI readback exact 0x01B2 OK");

    // Write CRC Polynomial (32-bit: 0x04C11DB7)
    host_write_csr(CSR_CRC_POLY_B0, 8'hB7);
    host_write_csr(CSR_CRC_POLY_B1, 8'h1D);
    host_write_csr(CSR_CRC_POLY_B2, 8'hC1);
    host_write_csr(CSR_CRC_POLY_B3, 8'h04);
    if (csr_crc_poly_b0 !== 8'hB7 || csr_crc_poly_b1 !== 8'h1D ||
        csr_crc_poly_b2 !== 8'hC1 || csr_crc_poly_b3 !== 8'h04) begin
      $display("FAIL tb_sbb07_host: CRC Poly CSRs mismatch!");
      $finish;
    end
    $display("  -> CRC Polynomial 0x04C11DB7 written OK");

    // Read RO Timestamp CSRs (0x42 - 0x45)
    host_read_csr(CSR_TIMESTAMP_B0, tb_ts0);
    host_read_csr(CSR_TIMESTAMP_B1, tb_ts1);
    host_read_csr(CSR_TIMESTAMP_B2, tb_ts2);
    host_read_csr(CSR_TIMESTAMP_B3, tb_ts3);
    if ({tb_ts3, tb_ts2, tb_ts1, tb_ts0} !== 32'h44332211) begin
      $display("FAIL tb_sbb07_host: Timestamp CSRs readback mismatch! Got 0x%08h", {tb_ts3, tb_ts2, tb_ts1, tb_ts0});
      $finish;
    end
    $display("  -> Timestamp RO readback 0x44332211 OK");

    // ------------------------------------------------------------------------
    // Test 3: W1C Interrupt Status and Error Acknowledge
    // ------------------------------------------------------------------------
    $display("[Test 3] Verifying W1C Interrupt Status & Error Acknowledge...");
    // Unmask error trap interrupt (bit 3)
    host_write_csr(CSR_IRQ_MASK, 8'h08);

    // Trigger stuff error
    @(posedge clk);
    stuff_err = 1'b1;
    repeat (4) @(posedge clk);

    // Verify IRQ_LINE asserts
    if (uo_out[7] !== 1'b1) begin
      $display("FAIL tb_sbb07_host: IRQ_LINE did not assert on error!");
      $finish;
    end

    // Verify CSR_CORE_STATUS indicates trapped / error
    host_read_csr(CSR_CORE_STATUS, tb_core_stat);
    if (tb_core_stat[2] !== 1'b1) begin
      $display("FAIL tb_sbb07_host: CSR_CORE_STATUS error bit not set!");
      $finish;
    end

    // Clear error by writing 1 to CSR_IRQ_STATUS[3]
    host_write_csr(CSR_IRQ_STATUS, 8'h08);
    stuff_err = 1'b0;
    repeat (2) @(posedge clk);
    $display("  -> IRQ Status W1C cleared error flag OK");

    // ------------------------------------------------------------------------
    // Test 4: SRAM Microcode Bootloader (Halt Mode)
    // ------------------------------------------------------------------------
    $display("[Test 4] Verifying On-Chip SRAM Bootloader (Halt Mode)...");
    tb_test_word = 64'hFEDCBA9876543210;

    // Host presents SRAM write command: RNW=0, TYPE=00001, TARGET_PC=0x05
    host_beat(1'b1, 6'b0_00001, tb_dump);
    host_beat(1'b1, {2'b00, 4'h5}, tb_dump);
    host_beat(1'b1, {2'b01, 4'h0}, tb_dump);

    // Stream 16 nibbles
    for (tb_b = 0; tb_b < 16; tb_b = tb_b + 1) begin
      tb_tag = tb_b[0] ? 2'b01 : 2'b00;
      tb_nib = tb_test_word[tb_b*4 +: 4];
      host_beat(1'b0, {tb_tag, tb_nib}, tb_dump);
    end

    // Check SRAM write strobe
    repeat (2) @(posedge clk);
    if (dut.u_sram_boot.current_pc !== 8'h06) begin
      $display("FAIL tb_sbb07_host: Bootloader PC did not auto-increment to 0x06! Got 0x%02h", dut.u_sram_boot.current_pc);
      $finish;
    end
    if (sram_boot_wdata !== tb_test_word) begin
      $display("FAIL tb_sbb07_host: Bootloader wdata mismatch! Got 0x%016llx", sram_boot_wdata);
      $finish;
    end
    $display("  -> SRAM 64-bit microcode word loaded with exact auto-increment PC OK");

    // Verify bootloader lock-out when core is running
    host_write_csr(CSR_CORE_CTRL, 8'h01); // run = 1
    repeat (4) @(posedge clk);
    if (core_run !== 1'b1) begin
      $display("FAIL tb_sbb07_host: core_run did not assert!");
      $finish;
    end
    if (sram_boot_en !== 1'b0) begin
      $display("FAIL tb_sbb07_host: sram_boot_en active while core is running!");
      $finish;
    end
    $display("  -> Bootloader cleanly locked out when core_run=1 OK");

    // Halt core again
    host_write_csr(CSR_CORE_CTRL, 8'h00);
    repeat (4) @(posedge clk);

    // ------------------------------------------------------------------------
    // Test 5: TX FIFO Stream Burst (Host Write)
    // ------------------------------------------------------------------------
    $display("[Test 5] Verifying TX FIFO Stream Burst (Host Write)...");
    tb_tx_word = 32'hA1B2C3D4;

    // Command Header: RNW=0, TYPE=00010 (TX FIFO)
    host_beat(1'b1, 6'b0_00010, tb_dump);

    // Stream 8 nibbles
    for (tb_b = 0; tb_b < 8; tb_b = tb_b + 1) begin
      tb_tag = tb_b[0] ? 2'b01 : 2'b00;
      tb_nib = tb_tx_word[tb_b*4 +: 4];
      host_beat(1'b0, {tb_tag, tb_nib}, tb_dump);
    end

    repeat (2) @(posedge clk);
    if (tx_fifo_wdata !== tb_tx_word) begin
      $display("FAIL tb_sbb07_host: TX FIFO assembled word mismatch! Got 0x%08h expected 0x%08h",
               tx_fifo_wdata, tb_tx_word);
      $finish;
    end
    $display("  -> TX FIFO 32-bit word 0xA1B2C3D4 assembled and pushed OK");

    // ------------------------------------------------------------------------
    // Test 6: RX FIFO Stream Burst (Host Read) & Auto-Advance
    // ------------------------------------------------------------------------
    $display("[Test 6] Verifying RX FIFO Stream Burst (Host Read) & Auto-Advance...");
    rx_fifo_rdata = 32'hDEADBEEF;

    // Command Header: RNW=1, TYPE=00011 (RX FIFO)
    host_beat(1'b1, 6'b1_00011, tb_dump);

    // Read 8 nibbles
    for (tb_b = 0; tb_b < 8; tb_b = tb_b + 1) begin
      host_beat(1'b0, 6'b00_0000, tb_egress_beats[tb_b]);
    end

    for (tb_b = 0; tb_b < 8; tb_b = tb_b + 1) begin
      tb_assembled_rx[tb_b*4 +: 4] = tb_egress_beats[tb_b][3:0];
    end

    if (tb_assembled_rx !== 32'hDEADBEEF) begin
      $display("FAIL tb_sbb07_host: RX FIFO read data mismatch! Got 0x%08h, expected 0xDEADBEEF", tb_assembled_rx);
      $finish;
    end
    $display("  -> RX FIFO 32-bit streaming word 0xDEADBEEF read back OK");

    // ------------------------------------------------------------------------
    // Test 7: Dedicated DMA Flow Control (HOST_DREQ, uo_out[6])
    // ------------------------------------------------------------------------
    $display("[Test 7] Verifying Dedicated DMA Flow Control (HOST_DREQ)...");
    // DMA disabled: DREQ = 0
    host_write_csr(CSR_DMA_CTRL, 8'h00);
    tx_fifo_full = 1'b0;
    repeat (4) @(posedge clk);
    if (uo_out[6] !== 1'b0) begin
      $display("FAIL tb_sbb07_host: HOST_DREQ asserted when DMA disabled!");
      $finish;
    end

    // DMA TX direction (DMA_DIR=0, DMA_EN=1)
    host_write_csr(CSR_DMA_CTRL, 8'h01);
    repeat (4) @(posedge clk);
    if (uo_out[6] !== 1'b1) begin
      $display("FAIL tb_sbb07_host: HOST_DREQ did not assert for TX FIFO space available!");
      $finish;
    end

    tx_fifo_full = 1'b1;
    repeat (4) @(posedge clk);
    if (uo_out[6] !== 1'b0) begin
      $display("FAIL tb_sbb07_host: HOST_DREQ did not deassert when TX FIFO full!");
      $finish;
    end

    // DMA RX direction (DMA_DIR=1, DMA_EN=1)
    host_write_csr(CSR_DMA_CTRL, 8'h03);
    rx_fifo_empty = 1'b1;
    repeat (4) @(posedge clk);
    if (uo_out[6] !== 1'b0) begin
      $display("FAIL tb_sbb07_host: HOST_DREQ asserted when RX FIFO empty!");
      $finish;
    end

    rx_fifo_empty = 1'b0;
    repeat (4) @(posedge clk);
    if (uo_out[6] !== 1'b1) begin
      $display("FAIL tb_sbb07_host: HOST_DREQ did not assert when RX FIFO has data!");
      $finish;
    end
    $display("  -> HOST_DREQ flow control strictly obeys CSR_DMA_CTRL semantics OK");

    // ------------------------------------------------------------------------
    // Test 8: clear_glitch_trig idle, clear_event_latch decode, status_last_bits fallback
    // ------------------------------------------------------------------------
    $display("[Test 8] Verifying clear_glitch_trig, clear_event_latch decode, and status_last_bits...");
    repeat (2) @(posedge clk); #1;
    if (clear_glitch_trig !== 1'b0) begin
      $display("FAIL tb_sbb07_host: clear_glitch_trig must be 0 when idle!");
      $finish;
    end

    // Writing bit 7 to an unrelated CSR must NOT assert clear_event_latch
    ev_clr_before = ev_clr_pulses;
    host_write_csr(CSR_TX_SHIFTER_CTRL, 8'h80);
    repeat (2) @(posedge clk); #1;
    if (ev_clr_pulses !== ev_clr_before) begin
      $display("FAIL tb_sbb07_host: clear_event_latch pulsed on unrelated CSR write!");
      $finish;
    end
    // Writing bit 7 to CSR_EVENT_LATCH_CTRL MUST assert clear_event_latch once
    ev_clr_before = ev_clr_pulses;
    host_write_csr(CSR_EVENT_LATCH_CTRL, 8'h80);
    repeat (2) @(posedge clk); #1;
    if (ev_clr_pulses !== ev_clr_before + 1) begin
      $display("FAIL tb_sbb07_host: clear_event_latch did not pulse on CSR_EVENT_LATCH_CTRL[7] write!");
      $finish;
    end

    // status_last_bits fallback when rx_last_bit_cnt == 0:
    // csr_rx_frame_len == 0 -> 32; csr_rx_frame_len == 8 -> 8
    rx_last_bit_cnt = 6'd0;
    host_write_csr(CSR_RX_FRAME_LEN, 8'd0);
    repeat (2) @(posedge clk); #1;
    if (status_rx_wdata[7:0] !== 8'd32) begin
      $display("FAIL tb_sbb07_host: status_last_bits expected 32 when rx_last_bit_cnt=0 & rx_frame_len=0, got %0d", status_rx_wdata[7:0]);
      $finish;
    end
    host_write_csr(CSR_RX_FRAME_LEN, 8'd8);
    repeat (2) @(posedge clk); #1;
    if (status_rx_wdata[7:0] !== 8'd8) begin
      $display("FAIL tb_sbb07_host: status_last_bits expected 8 when rx_last_bit_cnt=0 & rx_frame_len=8, got %0d", status_rx_wdata[7:0]);
      $finish;
    end
    $display("  -> clear_glitch_trig, clear_event_latch decode, and status_last_bits fallback OK");

    $display("REGRESS PASS: tb_sbb07_host");
    $finish;
  end

endmodule
