// ============================================================================
// File: rtl/sbb07_host/sbb07_host.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-07 (DPU Bridge, Host Interface & CSR Subsystem)
// Description: Top-level integration of SBB-07.
//              - Connects collision-free host bus framer (ui_in[7:0] / uo_out[5:0])
//              - Connects 128-byte flat CSR memory bank
//              - Connects SRAM microcode bootloader controller (256x64 SRAM)
//              - Implements dedicated DMA flow control (HOST_DREQ, uo_out[6])
//              - Implements edge-triggered hardware interrupt line (IRQ_LINE, uo_out[7])
// ============================================================================

`default_nettype none

import proto_pkg::*;
module sbb07_host #(
    parameter int TX_FIFO_DEPTH = 4,  // SBB-06 TX FIFO depth (1 = legacy holding register)
    parameter int RX_FIFO_DEPTH = 4   // SBB-06 RX FIFO depth
) (
    input  wire        clk,
    input  wire        rst_n,

    // External Pad Pins (Host Bus)
    input  wire [7:0]  ui_in,
    // ui_in[7]: HOST_STROBE
    // ui_in[6]: HOST_CMD_DATA_N (1=Addr/Cmd, 0=Data)
    // ui_in[5:0]: HOST_PAYLOAD[5:0]
    output wire [7:0]  uo_out,
    // uo_out[7]: IRQ_LINE
    // uo_out[6]: HOST_DREQ
    // uo_out[5:0]: ASIC_DATA_OUT[5:0]

    // Microcode Execution Control & Status (to/from SBB-03)
    output wire        core_run,             // CSR_CORE_CTRL[0] (1=Execute, 0=Halt)
    output wire        core_step,            // CSR_CORE_CTRL[1] (1-cycle step strobe)
    output wire        core_reset,           // CSR_CORE_CTRL[2] (1-cycle synchronous reset)
    input  wire        core_trapped,         // From SBB-03 (trapped flag)
    input  wire [4:0]  core_active_ucode,    // From SBB-03 (active ucode index / status)
    output wire [7:0]  csr_trap_vector,      // To SBB-03 (0x06)
    output wire [3:0]  csr_cond_pin_sel,     // To SBB-03 and SBB-05 (0x07)
    output wire        trap_ack,             // 1-cycle strobe on W1C of CSR_IRQ_STATUS[3] to SBB-03

    // Microcode CSR Write Interface (from SBB-03 microcode execution)
    input  wire        ucode_csr_strobe,     // Microcode bit [7]
    input  wire [6:0]  ucode_csr_addr,       // Microcode bits [6:0]
    input  wire [7:0]  ucode_imm,            // Microcode bits [63:56]
    input  wire [1:0]  ucode_imm_dest,       // Microcode bits [55:54]
    input  wire        ucode_irq_assert,     // Microcode bit [8] (IRQ_ASSERT)
    input  wire        ucode_dma_req_trig,   // Microcode bit [9] (DMA_REQ_TRIG)

    // SRAM Macro Bootloader Interface (to 256x64 SRAM macro)
    output wire        sram_boot_en,         // 1 when bootloader takes SRAM port
    output wire        sram_boot_we,         // 1-cycle write pulse
    output wire [7:0]  sram_boot_addr,       // Target microcode PC
    output wire [63:0] sram_boot_wdata,      // Assembled 64-bit microcode word
    input  wire [63:0] sram_boot_rdata,      // Read data from SRAM macro

    // FIFO Streaming Interface (to/from SBB-06 split FIFOs)
    output wire        tx_fifo_push,         // Push strobe for 32-bit TX FIFO word
    output wire [31:0] tx_fifo_wdata,        // 32-bit word assembled from host stream
    input  wire        tx_fifo_full,         // From SBB-06
    input  wire        tx_fifo_empty,        // From SBB-06
    input  wire [2:0]  tx_fifo_occ,          // From SBB-06 (occupancy 0..4)
    output wire        rx_fifo_pop,          // Pop strobe when host finishes reading 32-bit word
    input  wire [31:0] rx_fifo_rdata,        // Head 32-bit word from RX FIFO
    input  wire        rx_fifo_is_status,    // Head word is_status bit from SBB-06
    input  wire        rx_fifo_full,         // From SBB-06
    input  wire        rx_fifo_empty,        // From SBB-06
    input  wire [2:0]  rx_fifo_occ,          // From SBB-06 (occupancy 0..4)
    output wire        status_rx_push,       // Strobe to push tagged status word to RX FIFO
    output wire [31:0] status_rx_wdata,      // 32-bit status word payload to RX FIFO

    // Status & Error flags from engine-lets
    input  wire        tx_frame_done,        // SBB-01
    input  wire        rx_frame_done,        // SBB-01
    input  wire        crc_valid,            // SBB-01 CRC expected residue match flag
    input  wire        stuff_err,            // SBB-02
    input  wire [7:0]  can_status,           // SBB-02 CAN frame engine status (0x1B)
    input  wire [7:0]  can_tec,              // SBB-02 CAN transmit error counter (0x1C)
    input  wire [7:0]  can_rec,              // SBB-02 CAN receive error counter (0x1D)
    input  wire        sync_locked,          // SBB-02 RX sync-word detector locked (0x1E[7])
    input  wire        rx_overrun,           // SBB-01
    input  wire        tx_underrun,          // SBB-06
    input  wire        rx_framing_err,       // SBB-01
    output wire        csr_error_clear,      // Clear strobe on W1C of CSR_IRQ_STATUS[3] to SBB-01/02

    // SBB-05 Timers CSRs
    output wire [7:0]  csr_timer0_reload_lo, // 0x08
    output wire [7:0]  csr_timer0_reload_hi, // 0x09
    output wire [7:0]  csr_timer0_frac,      // 0x0A
    output wire [7:0]  csr_timer1_reload_lo, // 0x0B
    output wire [7:0]  csr_timer1_reload_hi, // 0x0C
    output wire [7:0]  csr_timer1_frac,      // 0x0D
    output wire [7:0]  csr_timer_sample_pt,  // 0x0E
    output wire [7:0]  csr_prescaler_div,    // 0x0F
    output wire [7:0]  csr_glitch_width,     // 0x40
    output wire [7:0]  csr_glitch_trigger,   // 0x41
    output wire [7:0]  csr_timestamp_cfg,    // 0x46
    output wire [7:0]  csr_timer_resync,     // 0x47
    output wire        clear_glitch_trig,    // Clear strobe on CSR_GLITCH_TRIGGER write bit 7
    input  wire [7:0]  csr_timestamp_b0,     // 0x42 (from SBB-05)
    input  wire [7:0]  csr_timestamp_b1,     // 0x43 (from SBB-05)
    input  wire [7:0]  csr_timestamp_b2,     // 0x44 (from SBB-05)
    input  wire [7:0]  csr_timestamp_b3,     // 0x45 (from SBB-05)

    // SBB-01 Shift & CRC CSRs
    output wire [7:0]  csr_tx_shifter_ctrl,  // 0x10
    output wire [4:0]  csr_tx_frame_len,     // 0x11
    output wire [7:0]  csr_rx_shifter_ctrl,  // 0x12
    output wire [4:0]  csr_rx_frame_len,     // 0x13
    output wire [2:0]  csr_shift_clk_pin,    // 0x14 [2:0]
    output wire        csr_shift_clk_edge,   // 0x14 [3]
    output wire [2:0]  csr_deser_in_pin,     // 0x15 [2:0]
    output wire [7:0]  csr_crc_config,       // 0x20
    output wire [7:0]  csr_crc_poly_b0,      // 0x21
    output wire [7:0]  csr_crc_poly_b1,      // 0x22
    output wire [7:0]  csr_crc_poly_b2,      // 0x23
    output wire [7:0]  csr_crc_poly_b3,      // 0x24
    output wire [7:0]  csr_crc_seed_b0,      // 0x25
    output wire [7:0]  csr_crc_seed_b1,      // 0x26
    output wire [7:0]  csr_crc_seed_b2,      // 0x27
    output wire [7:0]  csr_crc_seed_b3,      // 0x28
    output wire [7:0]  csr_crc_expect_b0,    // 0x29
    output wire [7:0]  csr_crc_expect_b1,    // 0x2A
    output wire [7:0]  csr_crc_expect_b2,    // 0x2B
    output wire [7:0]  csr_crc_expect_b3,    // 0x2C
    output wire [7:0]  csr_hft_hash_lo,      // 0x48
    output wire [7:0]  csr_hft_hash_hi,      // 0x49
    output wire        csr_hft_cfg_upper,    // 0x4A [0]

    // SBB-02 Line Coding CSRs
    output wire [7:0]  csr_line_mod_config,  // 0x18
    output wire [7:0]  csr_stuffer_config,   // 0x19
    output wire [7:0]  csr_can_ctrl,         // 0x1A
    output wire        host_error_passive,   // CSR_CAN_CTRL[6]
    output wire        host_bus_off,         // CSR_CAN_CTRL[7]
    output wire [15:0] csr_sync_pat,         // 0x17:0x16
    output wire [5:0]  csr_sync_ctrl,        // 0x1E

    // SBB-04 I/O Crossbar CSRs
    output wire [2:0]  csr_ch0_out_src,      // 0x30
    output wire [2:0]  csr_ch0_oe_src,       // 0x31
    output wire [2:0]  csr_ch1_out_src,      // 0x32
    output wire [2:0]  csr_ch1_oe_src,       // 0x33
    output wire [2:0]  csr_ch2_out_src,      // 0x34
    output wire [2:0]  csr_ch2_oe_src,       // 0x35
    output wire [2:0]  csr_ch3_out_src,      // 0x36
    output wire [2:0]  csr_ch3_oe_src,       // 0x37
    output wire [2:0]  csr_io_crossbar_ch0,  // 0x38
    output wire [2:0]  csr_io_crossbar_ch1,  // 0x39
    output wire [2:0]  csr_io_crossbar_ch2,  // 0x3A
    output wire [2:0]  csr_io_crossbar_ch3,  // 0x3B
    output wire        csr_io_sync_stages,   // 0x3C
    output wire [1:0]  csr_io_glitch_cfg,    // 0x3D
    output wire [3:0]  csr_io_arb_ctrl,      // 0x3E
    output wire [1:0]  csr_io_spi_mode       // 0x3F
);

  // Internal interconnects between Framer, CSR Bank, and Bootloader
  wire        host_csr_we;
  wire [6:0]  host_csr_addr;
  wire [7:0]  host_csr_wdata;
  wire [6:0]  host_csr_raddr;
  wire [7:0]  host_csr_rdata;

  wire        boot_set_addr;
  wire [7:0]  boot_target_pc;
  wire        boot_word_valid;
  wire        boot_read_next;
  wire        sram_boot_active;
  wire [63:0] boot_wdata;
  wire [63:0] sram_read_word;

  wire [5:0]  uo_data_out;
  wire        host_csr_rd_take;
  wire        tx_word_open;
  wire        rx_word_open;
  wire [3:0]  csr_dma_ctrl;
  wire [4:0]  csr_irq_mask;
  wire [4:0]  csr_irq_status;

  // --------------------------------------------------------------------------
  // Sub-Module: Host Bus Framer & Nibble Unpacker/Packer
  // --------------------------------------------------------------------------
  sbb07_framer u_framer (
      .clk              (clk),
      .rst_n            (rst_n),
      .ui_in            (ui_in),
      .uo_data_out      (uo_data_out),
      .host_csr_we      (host_csr_we),
      .host_csr_addr    (host_csr_addr),
      .host_csr_wdata   (host_csr_wdata),
      .host_csr_raddr   (host_csr_raddr),
      .host_csr_rdata   (host_csr_rdata),
      .boot_set_addr    (boot_set_addr),
      .boot_target_pc   (boot_target_pc),
      .boot_word_valid  (boot_word_valid),
      .boot_read_next   (boot_read_next),
      .sram_boot_active (sram_boot_active),
      .boot_wdata       (boot_wdata),
      .sram_read_word   (sram_read_word),
      .tx_fifo_push     (tx_fifo_push),
      .tx_fifo_wdata    (tx_fifo_wdata),
      .rx_fifo_pop      (rx_fifo_pop),
      .rx_fifo_rdata    (rx_fifo_rdata),
      .rx_fifo_is_status(rx_fifo_is_status),
      .host_csr_rd_take (host_csr_rd_take),
      .tx_word_open     (tx_word_open),
      .rx_word_open     (rx_word_open)
  );

  // --------------------------------------------------------------------------
  // Sub-Module: On-Chip SRAM Bootloader Controller (Halt Mode)
  // --------------------------------------------------------------------------
  sbb07_sram_boot u_sram_boot (
      .clk              (clk),
      .rst_n            (rst_n),
      .core_run         (core_run),
      .boot_set_addr    (boot_set_addr),
      .boot_target_pc   (boot_target_pc),
      .boot_word_valid  (boot_word_valid),
      .boot_read_next   (boot_read_next),
      .sram_boot_active (sram_boot_active),
      .boot_wdata_in    (boot_wdata),
      .sram_boot_en     (sram_boot_en),
      .sram_boot_we     (sram_boot_we),
      .sram_boot_addr   (sram_boot_addr),
      .sram_boot_wdata  (sram_boot_wdata),
      .sram_boot_rdata  (sram_boot_rdata),
      .sram_read_word   (sram_read_word)
  );

  // --------------------------------------------------------------------------
  // Sub-Module: Flat 128-Byte CSR Register Bank (0x00 - 0x7F)
  // --------------------------------------------------------------------------
  sbb07_csr_bank u_csr_bank (
      .clk                  (clk),
      .rst_n                (rst_n),
      .host_csr_we          (host_csr_we),
      .host_csr_addr        (host_csr_addr),
      .host_csr_wdata       (host_csr_wdata),
      .host_csr_raddr       (host_csr_raddr),
      .host_csr_rdata       (host_csr_rdata),
      .host_csr_rd_take     (host_csr_rd_take),
      .ucode_csr_strobe     (ucode_csr_strobe),
      .ucode_csr_addr       (ucode_csr_addr),
      .ucode_imm            (ucode_imm),
      .ucode_imm_dest       (ucode_imm_dest),
      .ucode_irq_assert     (ucode_irq_assert),
      .core_run             (core_run),
      .core_step            (core_step),
      .core_reset           (core_reset),
      .core_trapped         (core_trapped),
      .core_active_ucode    (core_active_ucode),
      .csr_trap_vector      (csr_trap_vector),
      .csr_cond_pin_sel     (csr_cond_pin_sel),
      .trap_ack             (trap_ack),
      .csr_dma_ctrl         (csr_dma_ctrl),
      .tx_fifo_occ          (tx_fifo_occ),
      .rx_fifo_occ          (rx_fifo_occ),
      .tx_fifo_empty        (tx_fifo_empty),
      .rx_fifo_empty        (rx_fifo_empty),
      .tx_underrun          (tx_underrun),
      .rx_overrun           (rx_overrun),
      .rx_framing_err       (rx_framing_err),
      .stuff_err            (stuff_err),
      .can_status           (can_status),
      .can_tec              (can_tec),
      .can_rec              (can_rec),
      .sync_locked          (sync_locked),
      .crc_valid            (crc_valid),
      .tx_frame_done        (tx_frame_done),
      .rx_frame_done        (rx_frame_done),
      .csr_error_clear      (csr_error_clear),
      .status_rx_push       (status_rx_push),
      .status_rx_wdata      (status_rx_wdata),
      .csr_irq_mask         (csr_irq_mask),
      .csr_irq_status       (csr_irq_status),
      .csr_timer0_reload_lo (csr_timer0_reload_lo),
      .csr_timer0_reload_hi (csr_timer0_reload_hi),
      .csr_timer0_frac      (csr_timer0_frac),
      .csr_timer1_reload_lo (csr_timer1_reload_lo),
      .csr_timer1_reload_hi (csr_timer1_reload_hi),
      .csr_timer1_frac      (csr_timer1_frac),
      .csr_timer_sample_pt  (csr_timer_sample_pt),
      .csr_prescaler_div    (csr_prescaler_div),
      .csr_glitch_width     (csr_glitch_width),
      .csr_glitch_trigger   (csr_glitch_trigger),
      .csr_timestamp_cfg    (csr_timestamp_cfg),
      .csr_timer_resync     (csr_timer_resync),
      .clear_glitch_trig    (clear_glitch_trig),
      .csr_timestamp_b0     (csr_timestamp_b0),
      .csr_timestamp_b1     (csr_timestamp_b1),
      .csr_timestamp_b2     (csr_timestamp_b2),
      .csr_timestamp_b3     (csr_timestamp_b3),
      .csr_tx_shifter_ctrl  (csr_tx_shifter_ctrl),
      .csr_tx_frame_len     (csr_tx_frame_len),
      .csr_rx_shifter_ctrl  (csr_rx_shifter_ctrl),
      .csr_rx_frame_len     (csr_rx_frame_len),
      .csr_shift_clk_pin    (csr_shift_clk_pin),
      .csr_shift_clk_edge   (csr_shift_clk_edge),
      .csr_deser_in_pin     (csr_deser_in_pin),
      .csr_crc_config       (csr_crc_config),
      .csr_crc_poly_b0      (csr_crc_poly_b0),
      .csr_crc_poly_b1      (csr_crc_poly_b1),
      .csr_crc_poly_b2      (csr_crc_poly_b2),
      .csr_crc_poly_b3      (csr_crc_poly_b3),
      .csr_crc_seed_b0      (csr_crc_seed_b0),
      .csr_crc_seed_b1      (csr_crc_seed_b1),
      .csr_crc_seed_b2      (csr_crc_seed_b2),
      .csr_crc_seed_b3      (csr_crc_seed_b3),
      .csr_crc_expect_b0    (csr_crc_expect_b0),
      .csr_crc_expect_b1    (csr_crc_expect_b1),
      .csr_crc_expect_b2    (csr_crc_expect_b2),
      .csr_crc_expect_b3    (csr_crc_expect_b3),
      .csr_hft_hash_lo      (csr_hft_hash_lo),
      .csr_hft_hash_hi      (csr_hft_hash_hi),
      .csr_hft_cfg_upper    (csr_hft_cfg_upper),
      .csr_line_mod_config  (csr_line_mod_config),
      .csr_stuffer_config   (csr_stuffer_config),
      .csr_can_ctrl         (csr_can_ctrl),
      .host_error_passive   (host_error_passive),
      .host_bus_off         (host_bus_off),
      .csr_sync_pat         (csr_sync_pat),
      .csr_sync_ctrl        (csr_sync_ctrl),
      .csr_ch0_out_src      (csr_ch0_out_src),
      .csr_ch0_oe_src       (csr_ch0_oe_src),
      .csr_ch1_out_src      (csr_ch1_out_src),
      .csr_ch1_oe_src       (csr_ch1_oe_src),
      .csr_ch2_out_src      (csr_ch2_out_src),
      .csr_ch2_oe_src       (csr_ch2_oe_src),
      .csr_ch3_out_src      (csr_ch3_out_src),
      .csr_ch3_oe_src       (csr_ch3_oe_src),
      .csr_io_crossbar_ch0  (csr_io_crossbar_ch0),
      .csr_io_crossbar_ch1  (csr_io_crossbar_ch1),
      .csr_io_crossbar_ch2  (csr_io_crossbar_ch2),
      .csr_io_crossbar_ch3  (csr_io_crossbar_ch3),
      .csr_io_sync_stages   (csr_io_sync_stages),
      .csr_io_glitch_cfg    (csr_io_glitch_cfg),
      .csr_io_arb_ctrl      (csr_io_arb_ctrl),
      .csr_io_spi_mode      (csr_io_spi_mode)
  );

  // --------------------------------------------------------------------------
  // Dedicated DMA Flow Control (HOST_DREQ, uo_out[6]) - SBB-07 §2.5 & §6
  // --------------------------------------------------------------------------
  wire dma_en        = csr_dma_ctrl[0];
  wire dma_dir       = csr_dma_ctrl[1]; // 0: TX (Host-to-ASIC), 1: RX (ASIC-to-Host)
  wire [1:0] dma_wm  = csr_dma_ctrl[3:2];

  // F2: count the word the framer is assembling against free space from its
  // first nibble, and never advertise more space than the FIFO has.  DREQ is
  // then safe for any host beat timing and synchronizer latency.
  wire [2:0] tx_occ_eff = tx_fifo_occ + {2'b00, tx_word_open};
  wire       tx_space   = ~tx_fifo_full && (tx_occ_eff < 3'(TX_FIFO_DEPTH));
  wire tx_ready = tx_space &&
                  ((dma_wm == 2'b11) ? (tx_occ_eff == 3'd0) :
                   (dma_wm == 2'b10) ? (tx_occ_eff <= 3'd1) :
                   (dma_wm == 2'b01) ? (tx_occ_eff <= 3'd2) : 1'b1);

  // RX mirror of F2: the word the host is reading stops counting as available
  // from its first nibble, so a host that checks DREQ before each word never
  // starts a word the FIFO does not hold, whatever its beat timing.
  wire [2:0] rx_occ_eff = (rx_word_open && rx_fifo_occ != 3'd0) ? rx_fifo_occ - 3'd1 : rx_fifo_occ;
  wire       rx_avail   = ~rx_fifo_empty && !(rx_word_open && rx_fifo_occ <= 3'd1);
  wire rx_ready = rx_avail &&
                  ((dma_wm == 2'b11) ? (rx_occ_eff >= 3'(RX_FIFO_DEPTH)) :
                   (dma_wm == 2'b10) ? (rx_occ_eff >= 3'd3) :
                   (dma_wm == 2'b01) ? (rx_occ_eff >= 3'd2) : 1'b1);

  // Latch microcode DMA trigger until host stream transfer occurs (Defect 5)
  reg  ucode_dma_sticky;
  wire stream_xfer = tx_fifo_push | rx_fifo_pop;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ucode_dma_sticky <= 1'b0;
    end else begin
      if (ucode_dma_req_trig) begin
        ucode_dma_sticky <= 1'b1;
      end else if (stream_xfer || (host_csr_we && host_csr_addr == CSR_DMA_CTRL && !host_csr_wdata[0])) begin
        ucode_dma_sticky <= 1'b0;
      end
    end
  end

  // The microcode request forces DREQ only when the transfer it asks for is
  // possible: TX space, or RX data (retires the SBB-07 section 2.5 microcode rule).
  wire host_dreq = (dma_en & (dma_dir ? rx_ready : tx_ready)) |
                   (ucode_dma_sticky & (dma_dir ? rx_avail : tx_space));

  // --------------------------------------------------------------------------
  // Edge-Triggered Interrupt Line (IRQ_LINE, uo_out[7]) - SBB-07 §1 & §4
  // --------------------------------------------------------------------------
  wire irq_active = |(csr_irq_status & csr_irq_mask);

  // --------------------------------------------------------------------------
  // Pad Frame Output Mapping (Registered for pad skew & glitch protection, Defect 6)
  // --------------------------------------------------------------------------
  reg host_dreq_reg;
  reg irq_line_reg;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      host_dreq_reg <= 1'b0;
      irq_line_reg  <= 1'b0;
    end else begin
      host_dreq_reg <= host_dreq;
      irq_line_reg  <= irq_active;
    end
  end

  assign uo_out[5:0] = uo_data_out;
  assign uo_out[6]   = host_dreq_reg;
  assign uo_out[7]   = irq_line_reg;

  // --------------------------------------------------------------------------
  // Formal Verification Invariants (SBB-07 §6)
  // --------------------------------------------------------------------------
`ifdef VERILATOR
  /* verilator lint_off SYNCASYNCNET */
  // HOST_DREQ assertion strictly obeys CSR_DMA_CTRL direction (default watermark=0):
  assert property (@(posedge clk) disable iff (!rst_n)
      (dma_en && (dma_dir == 1'b0) && (dma_wm == 2'b00) && !ucode_dma_sticky) |-> (host_dreq == tx_space));

  assert property (@(posedge clk) disable iff (!rst_n)
      (dma_en && (dma_dir == 1'b1) && (dma_wm == 2'b00) && !ucode_dma_sticky) |-> (host_dreq == rx_avail));

  // HOST_DREQ never advertises a transfer the FIFOs cannot take or supply:
  assert property (@(posedge clk) disable iff (!rst_n)
      (host_dreq && !dma_dir) |-> tx_space);
  assert property (@(posedge clk) disable iff (!rst_n)
      (host_dreq && dma_dir) |-> rx_avail);
  /* verilator lint_on SYNCASYNCNET */
`endif

endmodule
