// ============================================================================
// File: rtl/sbb07_host/sbb07_csr_bank.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// SBB Block: SBB-07 (DPU Bridge, Host Interface & CSR Subsystem)
// Description: Flat 128-byte CSR memory bank (0x00 - 0x7F).
//              Provides synchronous host/microcode write ports, 7-bit read mux,
//              W1C interrupt/status clear logic, and dedicated register storage.
// ============================================================================

`default_nettype none

import proto_pkg::*;
module sbb07_csr_bank (
    input  wire        clk,
    input  wire        rst_n,

    // Host CSR Access Port
    input  wire        host_csr_we,
    input  wire [6:0]  host_csr_addr,
    input  wire [7:0]  host_csr_wdata,
    input  wire [6:0]  host_csr_raddr,
    output reg  [7:0]  host_csr_rdata,
    input  wire        host_csr_rd_take,  // framer latches host_csr_rdata at this edge

    // Microcode CSR Write Interface (from SBB-03 sequencer)
    input  wire        ucode_csr_strobe,
    input  wire [6:0]  ucode_csr_addr,
    input  wire [7:0]  ucode_imm,
    input  wire [1:0]  ucode_imm_dest,
    input  wire        ucode_irq_assert,

    // Core Sequencer Controls & Status (SBB-03)
    output reg         core_run,
    output reg         core_step,
    output reg         core_reset,
    input  wire        core_trapped,
    input  wire [4:0]  core_active_ucode,
    output reg  [7:0]  csr_trap_vector,
    output reg  [3:0]  csr_cond_pin_sel,
    output reg         trap_ack,

    // DMA Control & Status (SBB-06 / Host)
    output reg  [3:0]  csr_dma_ctrl, // [0]=en, [1]=dir, [3:2]=watermark
    input  wire [2:0]  tx_fifo_occ,
    input  wire [2:0]  rx_fifo_occ,
    input  wire        tx_fifo_empty,
    input  wire        rx_fifo_empty,
    input  wire        tx_underrun,
    input  wire        rx_overrun,
    input  wire        rx_framing_err,
    input  wire        stuff_err,
    input  wire        sync_locked,      // SBB-02 RX sync-word detector locked (CSR_SYNC_CTRL[7], read-only)
    input  wire        crc_valid,        // SBB-01 CRC expected residue match flag
    input  wire        tx_frame_done,
    input  wire        rx_frame_done,
    output reg         csr_error_clear,

    // Layer 1 Status Word Push (SBB-06 / Host)
    output wire        status_rx_push,
    output wire [31:0] status_rx_wdata,

    // IRQ Mask & Status
    output reg  [4:0]  csr_irq_mask,
    output reg  [4:0]  csr_irq_status,

    // SBB-05 Timers CSRs
    output reg  [7:0]  csr_timer0_reload_lo,
    output reg  [7:0]  csr_timer0_reload_hi,
    output reg  [7:0]  csr_timer0_frac,
    output reg  [7:0]  csr_timer1_reload_lo,
    output reg  [7:0]  csr_timer1_reload_hi,
    output reg  [7:0]  csr_timer1_frac,
    output reg  [7:0]  csr_timer_sample_pt,
    output reg  [7:0]  csr_prescaler_div,
    output reg  [7:0]  csr_glitch_width,
    output reg  [7:0]  csr_glitch_trigger,
    output reg  [7:0]  csr_timestamp_cfg,
    output reg  [7:0]  csr_timer_resync,      // 0x47
    output reg         clear_glitch_trig,     // Strobe on CSR_GLITCH_TRIGGER write with bit 7=1
    input  wire [7:0]  csr_timestamp_b0,
    input  wire [7:0]  csr_timestamp_b1,
    input  wire [7:0]  csr_timestamp_b2,
    input  wire [7:0]  csr_timestamp_b3,

    // SBB-01 Shift & CRC CSRs
    output reg  [7:0]  csr_tx_shifter_ctrl,
    output reg  [4:0]  csr_tx_frame_len,
    output reg  [7:0]  csr_rx_shifter_ctrl,
    output reg  [4:0]  csr_rx_frame_len,
    output reg  [2:0]  csr_shift_clk_pin,
    output reg         csr_shift_clk_edge,
    output reg  [2:0]  csr_deser_in_pin,
    output reg  [7:0]  csr_crc_config,
    output reg  [7:0]  csr_crc_poly_b0,
    output reg  [7:0]  csr_crc_poly_b1,
    output reg  [7:0]  csr_crc_poly_b2,
    output reg  [7:0]  csr_crc_poly_b3,
    output reg  [7:0]  csr_crc_seed_b0,
    output reg  [7:0]  csr_crc_seed_b1,
    output reg  [7:0]  csr_crc_seed_b2,
    output reg  [7:0]  csr_crc_seed_b3,
    output reg  [7:0]  csr_crc_expect_b0,
    output reg  [7:0]  csr_crc_expect_b1,
    output reg  [7:0]  csr_crc_expect_b2,
    output reg  [7:0]  csr_crc_expect_b3,
    output reg  [7:0]  csr_hft_hash_lo,
    output reg  [7:0]  csr_hft_hash_hi,
    output reg         csr_hft_cfg_upper,

    // SBB-02 Line Coding CSRs
    output reg  [7:0]  csr_line_mod_config,
    output reg  [7:0]  csr_stuffer_config,
    output reg  [7:0]  csr_can_ctrl,
    output wire        host_error_passive,   // CSR_CAN_CTRL[6]
    output wire        host_bus_off,         // CSR_CAN_CTRL[7]
    output wire [15:0] csr_sync_pat,         // 0x17:0x16
    output reg  [5:0]  csr_sync_ctrl,        // 0x1E [5:0]

    // SBB-04 I/O Crossbar CSRs
    output reg  [2:0]  csr_ch0_out_src,
    output reg  [2:0]  csr_ch0_oe_src,
    output reg  [2:0]  csr_ch1_out_src,
    output reg  [2:0]  csr_ch1_oe_src,
    output reg  [2:0]  csr_ch2_out_src,
    output reg  [2:0]  csr_ch2_oe_src,
    output reg  [2:0]  csr_ch3_out_src,
    output reg  [2:0]  csr_ch3_oe_src,
    output reg  [2:0]  csr_io_crossbar_ch0,
    output reg  [2:0]  csr_io_crossbar_ch1,
    output reg  [2:0]  csr_io_crossbar_ch2,
    output reg  [2:0]  csr_io_crossbar_ch3,
    output reg         csr_io_sync_stages,
    output reg  [1:0]  csr_io_glitch_cfg,
    output reg  [3:0]  csr_io_arb_ctrl,       // 0x3E: [0] enable, [2:1] channel, [3] mode
    output reg  [1:0]  csr_io_spi_mode        // 0x3F: [0] CPHA, [1] CPOL
);

  assign host_error_passive = csr_can_ctrl[6];
  assign host_bus_off       = csr_can_ctrl[7];

  // RX sync-word pattern (SBB-02), written a byte at a time
  reg [7:0] csr_sync_pat_lo, csr_sync_pat_hi;
  assign csr_sync_pat = {csr_sync_pat_hi, csr_sync_pat_lo};

  // CAN status and error counter registers (Layer 1 shadow registers)
  reg [7:0] csr_can_status;
  reg [7:0] csr_can_tec;
  reg [7:0] csr_can_rec;

  // Status computation
  wire core_error = stuff_err | rx_overrun | rx_framing_err | core_trapped | tx_underrun;
  wire [7:0] core_status_wire = {4'b0000, rx_framing_err, core_error, core_trapped, ~core_run};
  wire [7:0] dma_status_wire  = {tx_underrun, rx_overrun, rx_fifo_occ, tx_fifo_occ};

  // Edge detection for IRQ status latching
  reg prev_tx_empty;
  reg prev_rx_empty;
  reg prev_tx_done;
  reg prev_rx_done;
  reg prev_error_trap;
  reg prev_ucode_irq;

  wire tx_empty_edge   = tx_fifo_empty & ~prev_tx_empty;
  wire rx_ready_edge   = ~rx_fifo_empty & prev_rx_empty;
  wire frame_done_edge = (tx_frame_done & ~prev_tx_done) | (rx_frame_done & ~prev_rx_done);
  wire error_trap_edge = core_error & ~prev_error_trap;
  wire ucode_irq_edge  = ucode_irq_assert & ~prev_ucode_irq;
  wire [4:0] irq_edges = {ucode_irq_edge, error_trap_edge, frame_done_edge, rx_ready_edge, tx_empty_edge};

  // F1: events latched since the host last read CSR_IRQ_STATUS.  A W1C can
  // only clear an event the host has seen; anything newer survives the write.
  reg  [4:0] irq_since_read;
  wire       irq_status_read = host_csr_rd_take && (host_csr_raddr == CSR_IRQ_STATUS);
  always_ff @(posedge clk) begin
    if (!rst_n)               irq_since_read <= 5'h00;
    else if (irq_status_read) irq_since_read <= irq_edges;
    else                      irq_since_read <= irq_since_read | irq_edges;
  end

  // Layer 1 Frame-Stream Contract (Phase F4): Push Tagged RX Status Word
  wire ucode_push_status = core_run && ucode_csr_strobe && (ucode_csr_addr == CSR_PUSH_RX_STATUS);
  wire host_push_status  = host_csr_we && (host_csr_addr == CSR_PUSH_RX_STATUS);
  assign status_rx_push  = ucode_push_status || host_push_status;

  wire [7:0] status_flags     = host_push_status ? host_csr_wdata : ucode_imm;
  wire [7:0] status_last_bits = (csr_rx_frame_len == 5'd0) ? 8'd32 : {3'b000, csr_rx_frame_len};
  wire [7:0] status_hw_flags  = {rx_frame_done, crc_valid, rx_framing_err, rx_overrun, stuff_err, sync_locked, tx_underrun, 1'b0};
  assign status_rx_wdata      = {status_flags, csr_timestamp_b0, status_hw_flags, status_last_bits};

  // Synchronous reset
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      prev_tx_empty   <= 1'b0; // Empty at reset fires on reset release
      prev_rx_empty   <= 1'b1;
      prev_tx_done    <= 1'b0;
      prev_rx_done    <= 1'b0;
      prev_error_trap <= 1'b0;
      prev_ucode_irq  <= 1'b0;
    end else begin
      prev_tx_empty   <= tx_fifo_empty;
      prev_rx_empty   <= rx_fifo_empty;
      prev_tx_done    <= tx_frame_done;
      prev_rx_done    <= rx_frame_done;
      prev_error_trap <= core_error;
      prev_ucode_irq  <= ucode_irq_assert;

      // Re-arm edge detectors on W1C clear if condition persists (Defect 2)
      if (host_csr_we && host_csr_addr == CSR_IRQ_STATUS) begin
        if (host_csr_wdata[1] && !rx_fifo_empty) begin
          prev_rx_empty <= 1'b1; // Force next cycle to see 0 -> 1 edge
        end
        if (host_csr_wdata[0] && tx_fifo_empty) begin
          prev_tx_empty <= 1'b0; // Force next cycle to see 0 -> 1 edge
        end
      end
    end
  end

  // Synchronous CSR update logic
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      core_run             <= 1'b0; // Halt mode on reset
      core_step            <= 1'b0;
      core_reset           <= 1'b0;
      trap_ack             <= 1'b0;
      csr_error_clear      <= 1'b0;
      csr_trap_vector      <= 8'h00;
      csr_cond_pin_sel     <= 4'd0;
      csr_dma_ctrl         <= 4'h0;
      csr_irq_mask         <= 5'h00;
      csr_irq_status       <= 5'h00;
      csr_timer0_reload_lo <= 8'h00;
      csr_timer0_reload_hi <= 8'h00;
      csr_timer0_frac      <= 8'h00;
      csr_timer1_reload_lo <= 8'h00;
      csr_timer1_reload_hi <= 8'h00;
      csr_timer1_frac      <= 8'h00;
      csr_timer_sample_pt  <= 8'h00;
      csr_prescaler_div    <= 8'h00;
      csr_glitch_width     <= 8'h01;
      csr_glitch_trigger   <= 8'h00;
      csr_timestamp_cfg    <= 8'h00;
      csr_timer_resync     <= 8'h00;
      csr_tx_shifter_ctrl  <= 8'h00;
      csr_tx_frame_len     <= 5'd0;
      csr_rx_shifter_ctrl  <= 8'h00;
      csr_rx_frame_len     <= 5'd0;
      csr_shift_clk_pin    <= 3'd0;
      csr_shift_clk_edge   <= 1'b0;
      csr_deser_in_pin     <= 3'd0;
      csr_crc_config       <= 8'h00;
      csr_crc_poly_b0      <= 8'h00;
      csr_crc_poly_b1      <= 8'h00;
      csr_crc_poly_b2      <= 8'h00;
      csr_crc_poly_b3      <= 8'h00;
      csr_crc_seed_b0      <= 8'h00;
      csr_crc_seed_b1      <= 8'h00;
      csr_crc_seed_b2      <= 8'h00;
      csr_crc_seed_b3      <= 8'h00;
      csr_crc_expect_b0    <= 8'h00;
      csr_crc_expect_b1    <= 8'h00;
      csr_crc_expect_b2    <= 8'h00;
      csr_crc_expect_b3    <= 8'h00;
      csr_hft_hash_lo      <= 8'h00;
      csr_hft_hash_hi      <= 8'h00;
      csr_hft_cfg_upper    <= 1'b0;
      csr_line_mod_config  <= 8'h00;
      csr_stuffer_config   <= 8'h00;
      csr_can_ctrl         <= 8'h00;
      csr_can_status       <= 8'h00;
      csr_can_tec          <= 8'h00;
      csr_can_rec          <= 8'h00;
      csr_sync_pat_lo      <= 8'h00;
      csr_sync_pat_hi      <= 8'h00;
      csr_sync_ctrl        <= 6'h00;
      // SBB-04 reset: CH0 = TX serializer, always driven (uio[0], as before
      // SBB-04); CH1-3 = pin latch, fixed input.
      csr_ch0_out_src      <= 3'd1;
      csr_ch0_oe_src       <= 3'd4;
      csr_ch1_out_src      <= 3'd0;
      csr_ch1_oe_src       <= 3'd1;
      csr_ch2_out_src      <= 3'd0;
      csr_ch2_oe_src       <= 3'd1;
      csr_ch3_out_src      <= 3'd0;
      csr_ch3_oe_src       <= 3'd1;
      csr_io_crossbar_ch0  <= 3'd0;
      csr_io_crossbar_ch1  <= 3'd1;
      csr_io_crossbar_ch2  <= 3'd2;
      csr_io_crossbar_ch3  <= 3'd3;
      csr_io_sync_stages   <= 1'b0;
      csr_io_glitch_cfg    <= 2'd0;
      csr_io_arb_ctrl      <= 4'd0;
      csr_io_spi_mode      <= 2'd0;
      clear_glitch_trig    <= 1'b0;
    end else begin
      // Default single-cycle strobes deassert
      core_step            <= 1'b0;
      core_reset           <= 1'b0;
      trap_ack             <= 1'b0;
      csr_error_clear      <= 1'b0;
      clear_glitch_trig    <= 1'b0;
      csr_timestamp_cfg[4] <= 1'b0; // True W1P: manual strobe bit self-clears (Defect 3)

      // Latch hardware interrupt events
      if (tx_empty_edge)   csr_irq_status[0] <= 1'b1;
      if (rx_ready_edge)   csr_irq_status[1] <= 1'b1;
      if (frame_done_edge) csr_irq_status[2] <= 1'b1;
      if (error_trap_edge) csr_irq_status[3] <= 1'b1;
      if (ucode_irq_edge)  csr_irq_status[4] <= 1'b1;

      // Microcode write to Timer 0 reload low via IMM_DEST_TIMER0_RELOAD
      if (core_run && ucode_imm_dest == IMM_DEST_TIMER0_RELOAD) begin
        csr_timer0_reload_lo <= ucode_imm;
      end

      // Microcode direct CSR write via CSR_STROBE
      if (core_run && ucode_csr_strobe) begin
        case (ucode_csr_addr)
          CSR_CORE_CTRL: begin
            core_run   <= ucode_imm[0];
            core_step  <= ucode_imm[1];
            core_reset <= ucode_imm[2];
          end
          CSR_DMA_CTRL:         csr_dma_ctrl         <= ucode_imm[3:0];
          CSR_IRQ_MASK:         csr_irq_mask         <= ucode_imm[4:0];
          CSR_TRAP_VECTOR:      csr_trap_vector      <= ucode_imm;
          CSR_COND_PIN_SEL:     csr_cond_pin_sel     <= ucode_imm[3:0];
          CSR_TIMER0_RELOAD_LO: csr_timer0_reload_lo <= ucode_imm;
          CSR_TIMER0_RELOAD_HI: csr_timer0_reload_hi <= ucode_imm;
          CSR_TIMER0_FRAC:      csr_timer0_frac      <= ucode_imm;
          CSR_TIMER1_RELOAD_LO: csr_timer1_reload_lo <= ucode_imm;
          CSR_TIMER1_RELOAD_HI: csr_timer1_reload_hi <= ucode_imm;
          CSR_TIMER1_FRAC:      csr_timer1_frac      <= ucode_imm;
          CSR_TIMER_SAMPLE_PT:  csr_timer_sample_pt  <= ucode_imm;
          CSR_TIMER_RESYNC:     csr_timer_resync     <= ucode_imm;
          CSR_PRESCALER_DIV:    csr_prescaler_div    <= ucode_imm;
          CSR_TX_SHIFTER_CTRL:  csr_tx_shifter_ctrl  <= ucode_imm;
          CSR_TX_FRAME_LEN:     csr_tx_frame_len     <= ucode_imm[4:0];
          CSR_RX_SHIFTER_CTRL:  csr_rx_shifter_ctrl  <= ucode_imm;
          CSR_RX_FRAME_LEN:     csr_rx_frame_len     <= ucode_imm[4:0];
          CSR_SHIFT_CLK_PIN:    {csr_shift_clk_edge, csr_shift_clk_pin} <= {ucode_imm[3], ucode_imm[2:0]};
          CSR_DESER_IN_PIN:     csr_deser_in_pin     <= ucode_imm[2:0];
          CSR_LINE_MOD_CONFIG:  csr_line_mod_config  <= ucode_imm;
          CSR_STUFFER_CONFIG:   csr_stuffer_config   <= ucode_imm;
          CSR_CAN_CTRL:         csr_can_ctrl         <= ucode_imm;
          CSR_CAN_STATUS:       csr_can_status       <= ucode_imm;
          CSR_CAN_TEC:          csr_can_tec          <= ucode_imm;
          CSR_CAN_REC:          csr_can_rec          <= ucode_imm;
          CSR_SYNC_PAT_LO:      csr_sync_pat_lo      <= ucode_imm;
          CSR_SYNC_PAT_HI:      csr_sync_pat_hi      <= ucode_imm;
          CSR_SYNC_CTRL:        csr_sync_ctrl        <= ucode_imm[5:0];
          CSR_CRC_CONFIG:       csr_crc_config       <= ucode_imm;
          CSR_CRC_POLY_B0:      csr_crc_poly_b0      <= ucode_imm;
          CSR_CRC_POLY_B1:      csr_crc_poly_b1      <= ucode_imm;
          CSR_CRC_POLY_B2:      csr_crc_poly_b2      <= ucode_imm;
          CSR_CRC_POLY_B3:      csr_crc_poly_b3      <= ucode_imm;
          CSR_CRC_SEED_B0:      csr_crc_seed_b0      <= ucode_imm;
          CSR_CRC_SEED_B1:      csr_crc_seed_b1      <= ucode_imm;
          CSR_CRC_SEED_B2:      csr_crc_seed_b2      <= ucode_imm;
          CSR_CRC_SEED_B3:      csr_crc_seed_b3      <= ucode_imm;
          CSR_CRC_EXPECT_B0:    csr_crc_expect_b0    <= ucode_imm;
          CSR_CRC_EXPECT_B1:    csr_crc_expect_b1    <= ucode_imm;
          CSR_CRC_EXPECT_B2:    csr_crc_expect_b2    <= ucode_imm;
          CSR_CRC_EXPECT_B3:    csr_crc_expect_b3    <= ucode_imm;
          CSR_CH0_OUT_SRC:      csr_ch0_out_src      <= ucode_imm[2:0];
          CSR_CH0_OE_SRC:       csr_ch0_oe_src       <= ucode_imm[2:0];
          CSR_CH1_OUT_SRC:      csr_ch1_out_src      <= ucode_imm[2:0];
          CSR_CH1_OE_SRC:       csr_ch1_oe_src       <= ucode_imm[2:0];
          CSR_CH2_OUT_SRC:      csr_ch2_out_src      <= ucode_imm[2:0];
          CSR_CH2_OE_SRC:       csr_ch2_oe_src       <= ucode_imm[2:0];
          CSR_CH3_OUT_SRC:      csr_ch3_out_src      <= ucode_imm[2:0];
          CSR_CH3_OE_SRC:       csr_ch3_oe_src       <= ucode_imm[2:0];
          CSR_IO_CROSSBAR_CH0:  csr_io_crossbar_ch0  <= ucode_imm[2:0];
          CSR_IO_CROSSBAR_CH1:  csr_io_crossbar_ch1  <= ucode_imm[2:0];
          CSR_IO_CROSSBAR_CH2:  csr_io_crossbar_ch2  <= ucode_imm[2:0];
          CSR_IO_CROSSBAR_CH3:  csr_io_crossbar_ch3  <= ucode_imm[2:0];
          CSR_IO_SYNC_STAGES:   csr_io_sync_stages   <= ucode_imm[0];
          CSR_IO_GLITCH_CFG:    csr_io_glitch_cfg    <= ucode_imm[1:0];
          CSR_IO_ARB_CTRL:      csr_io_arb_ctrl      <= ucode_imm[3:0];
          CSR_IO_SPI_MODE:      csr_io_spi_mode      <= ucode_imm[1:0];
          CSR_GLITCH_WIDTH:     csr_glitch_width     <= ucode_imm;
          CSR_GLITCH_TRIGGER:   begin
            csr_glitch_trigger <= ucode_imm;
            if (ucode_imm[7]) clear_glitch_trig <= 1'b1;
          end
          CSR_TIMESTAMP_CFG:    csr_timestamp_cfg    <= ucode_imm;
          CSR_HFT_HASH_LO:      csr_hft_hash_lo      <= ucode_imm;
          CSR_HFT_HASH_HI:      csr_hft_hash_hi      <= ucode_imm;
          CSR_HFT_CFG:          csr_hft_cfg_upper    <= ucode_imm[0];
          default: ;
        endcase
      end

      // Host CSR Write Port (Takes precedence over microcode if colliding)
      if (host_csr_we) begin
        case (host_csr_addr)
          CSR_CORE_CTRL: begin
            core_run   <= host_csr_wdata[0];
            core_step  <= host_csr_wdata[1];
            core_reset <= host_csr_wdata[2];
          end
          CSR_DMA_CTRL:         csr_dma_ctrl         <= host_csr_wdata[3:0];
          CSR_IRQ_MASK:         csr_irq_mask         <= host_csr_wdata[4:0];
          CSR_IRQ_STATUS: begin
            // W1C: writing 1 clears corresponding status bit, but new edge events arriving concurrently are preserved
            // F1: events since the last status read are not cleared either
            csr_irq_status <= (csr_irq_status & ~host_csr_wdata[4:0]) | irq_since_read | irq_edges;
            // Bit 3 is single error/trap acknowledge
            if (host_csr_wdata[3]) begin
              trap_ack        <= 1'b1;
              csr_error_clear <= 1'b1;
            end
          end
          CSR_TRAP_VECTOR:      csr_trap_vector      <= host_csr_wdata;
          CSR_COND_PIN_SEL:     csr_cond_pin_sel     <= host_csr_wdata[3:0];
          CSR_TIMER0_RELOAD_LO: csr_timer0_reload_lo <= host_csr_wdata;
          CSR_TIMER0_RELOAD_HI: csr_timer0_reload_hi <= host_csr_wdata;
          CSR_TIMER0_FRAC:      csr_timer0_frac      <= host_csr_wdata;
          CSR_TIMER1_RELOAD_LO: csr_timer1_reload_lo <= host_csr_wdata;
          CSR_TIMER1_RELOAD_HI: csr_timer1_reload_hi <= host_csr_wdata;
          CSR_TIMER1_FRAC:      csr_timer1_frac      <= host_csr_wdata;
          CSR_TIMER_SAMPLE_PT:  csr_timer_sample_pt  <= host_csr_wdata;
          CSR_TIMER_RESYNC:     csr_timer_resync     <= host_csr_wdata;
          CSR_PRESCALER_DIV:    csr_prescaler_div    <= host_csr_wdata;
          CSR_TX_SHIFTER_CTRL:  csr_tx_shifter_ctrl  <= host_csr_wdata;
          CSR_TX_FRAME_LEN:     csr_tx_frame_len     <= host_csr_wdata[4:0];
          CSR_RX_SHIFTER_CTRL:  csr_rx_shifter_ctrl  <= host_csr_wdata;
          CSR_RX_FRAME_LEN:     csr_rx_frame_len     <= host_csr_wdata[4:0];
          CSR_SHIFT_CLK_PIN:    {csr_shift_clk_edge, csr_shift_clk_pin} <= {host_csr_wdata[3], host_csr_wdata[2:0]};
          CSR_DESER_IN_PIN:     csr_deser_in_pin     <= host_csr_wdata[2:0];
          CSR_LINE_MOD_CONFIG:  csr_line_mod_config  <= host_csr_wdata;
          CSR_STUFFER_CONFIG:   csr_stuffer_config   <= host_csr_wdata;
          CSR_CAN_CTRL:         csr_can_ctrl         <= host_csr_wdata;
          CSR_CAN_STATUS:       csr_can_status       <= host_csr_wdata;
          CSR_CAN_TEC:          csr_can_tec          <= host_csr_wdata;
          CSR_CAN_REC:          csr_can_rec          <= host_csr_wdata;
          CSR_SYNC_PAT_LO:      csr_sync_pat_lo      <= host_csr_wdata;
          CSR_SYNC_PAT_HI:      csr_sync_pat_hi      <= host_csr_wdata;
          CSR_SYNC_CTRL:        csr_sync_ctrl        <= host_csr_wdata[5:0];
          CSR_CRC_CONFIG:       csr_crc_config       <= host_csr_wdata;
          CSR_CRC_POLY_B0:      csr_crc_poly_b0      <= host_csr_wdata;
          CSR_CRC_POLY_B1:      csr_crc_poly_b1      <= host_csr_wdata;
          CSR_CRC_POLY_B2:      csr_crc_poly_b2      <= host_csr_wdata;
          CSR_CRC_POLY_B3:      csr_crc_poly_b3      <= host_csr_wdata;
          CSR_CRC_SEED_B0:      csr_crc_seed_b0      <= host_csr_wdata;
          CSR_CRC_SEED_B1:      csr_crc_seed_b1      <= host_csr_wdata;
          CSR_CRC_SEED_B2:      csr_crc_seed_b2      <= host_csr_wdata;
          CSR_CRC_SEED_B3:      csr_crc_seed_b3      <= host_csr_wdata;
          CSR_CRC_EXPECT_B0:    csr_crc_expect_b0    <= host_csr_wdata;
          CSR_CRC_EXPECT_B1:    csr_crc_expect_b1    <= host_csr_wdata;
          CSR_CRC_EXPECT_B2:    csr_crc_expect_b2    <= host_csr_wdata;
          CSR_CRC_EXPECT_B3:    csr_crc_expect_b3    <= host_csr_wdata;
          CSR_CH0_OUT_SRC:      csr_ch0_out_src      <= host_csr_wdata[2:0];
          CSR_CH0_OE_SRC:       csr_ch0_oe_src       <= host_csr_wdata[2:0];
          CSR_CH1_OUT_SRC:      csr_ch1_out_src      <= host_csr_wdata[2:0];
          CSR_CH1_OE_SRC:       csr_ch1_oe_src       <= host_csr_wdata[2:0];
          CSR_CH2_OUT_SRC:      csr_ch2_out_src      <= host_csr_wdata[2:0];
          CSR_CH2_OE_SRC:       csr_ch2_oe_src       <= host_csr_wdata[2:0];
          CSR_CH3_OUT_SRC:      csr_ch3_out_src      <= host_csr_wdata[2:0];
          CSR_CH3_OE_SRC:       csr_ch3_oe_src       <= host_csr_wdata[2:0];
          CSR_IO_CROSSBAR_CH0:  csr_io_crossbar_ch0  <= host_csr_wdata[2:0];
          CSR_IO_CROSSBAR_CH1:  csr_io_crossbar_ch1  <= host_csr_wdata[2:0];
          CSR_IO_CROSSBAR_CH2:  csr_io_crossbar_ch2  <= host_csr_wdata[2:0];
          CSR_IO_CROSSBAR_CH3:  csr_io_crossbar_ch3  <= host_csr_wdata[2:0];
          CSR_IO_SYNC_STAGES:   csr_io_sync_stages   <= host_csr_wdata[0];
          CSR_IO_GLITCH_CFG:    csr_io_glitch_cfg    <= host_csr_wdata[1:0];
          CSR_IO_ARB_CTRL:      csr_io_arb_ctrl      <= host_csr_wdata[3:0];
          CSR_IO_SPI_MODE:      csr_io_spi_mode      <= host_csr_wdata[1:0];
          CSR_GLITCH_WIDTH:     csr_glitch_width     <= host_csr_wdata;
          CSR_GLITCH_TRIGGER:   begin
            csr_glitch_trigger   <= host_csr_wdata;
            if (host_csr_wdata[7]) clear_glitch_trig <= 1'b1;
          end
          CSR_TIMESTAMP_CFG:    csr_timestamp_cfg    <= host_csr_wdata;
          CSR_HFT_HASH_LO:      csr_hft_hash_lo      <= host_csr_wdata;
          CSR_HFT_HASH_HI:      csr_hft_hash_hi      <= host_csr_wdata;
          CSR_HFT_CFG:          csr_hft_cfg_upper    <= host_csr_wdata[0];
          default: ;
        endcase
      end
    end
  end

  // Combinational 128-byte CSR read multiplexer
  always_comb begin
    case (host_csr_raddr)
      CSR_CORE_CTRL:         host_csr_rdata = {7'b0000000, core_run};
      CSR_CORE_STATUS:       host_csr_rdata = core_status_wire;
      CSR_DMA_CTRL:          host_csr_rdata = {4'h0, csr_dma_ctrl};
      CSR_DMA_STATUS:        host_csr_rdata = dma_status_wire;
      CSR_IRQ_MASK:          host_csr_rdata = {3'b000, csr_irq_mask};
      CSR_IRQ_STATUS:        host_csr_rdata = {3'b000, csr_irq_status};
      CSR_TRAP_VECTOR:       host_csr_rdata = csr_trap_vector;
      CSR_COND_PIN_SEL:      host_csr_rdata = {4'b0000, csr_cond_pin_sel};
      CSR_TIMER0_RELOAD_LO:  host_csr_rdata = csr_timer0_reload_lo;
      CSR_TIMER0_RELOAD_HI:  host_csr_rdata = csr_timer0_reload_hi;
      CSR_TIMER0_FRAC:       host_csr_rdata = csr_timer0_frac;
      CSR_TIMER1_RELOAD_LO:  host_csr_rdata = csr_timer1_reload_lo;
      CSR_TIMER1_RELOAD_HI:  host_csr_rdata = csr_timer1_reload_hi;
      CSR_TIMER1_FRAC:       host_csr_rdata = csr_timer1_frac;
      CSR_TIMER_SAMPLE_PT:   host_csr_rdata = csr_timer_sample_pt;
      CSR_TIMER_RESYNC:      host_csr_rdata = csr_timer_resync;
      CSR_PRESCALER_DIV:     host_csr_rdata = csr_prescaler_div;
      CSR_TX_SHIFTER_CTRL:   host_csr_rdata = csr_tx_shifter_ctrl;
      CSR_TX_FRAME_LEN:      host_csr_rdata = {3'b000, csr_tx_frame_len};
      CSR_RX_SHIFTER_CTRL:   host_csr_rdata = csr_rx_shifter_ctrl;
      CSR_RX_FRAME_LEN:      host_csr_rdata = {3'b000, csr_rx_frame_len};
      CSR_SHIFT_CLK_PIN:     host_csr_rdata = {4'h0, csr_shift_clk_edge, csr_shift_clk_pin};
      CSR_DESER_IN_PIN:      host_csr_rdata = {5'b00000, csr_deser_in_pin};
      CSR_LINE_MOD_CONFIG:   host_csr_rdata = csr_line_mod_config;
      CSR_STUFFER_CONFIG:    host_csr_rdata = csr_stuffer_config;
      CSR_CAN_CTRL:          host_csr_rdata = csr_can_ctrl;
      CSR_CAN_STATUS:        host_csr_rdata = {csr_can_ctrl[7] | csr_can_status[7], csr_can_ctrl[6] | csr_can_status[6], csr_can_status[5:0]};
      CSR_CAN_TEC:           host_csr_rdata = csr_can_tec;
      CSR_CAN_REC:           host_csr_rdata = csr_can_rec;
      CSR_SYNC_PAT_LO:       host_csr_rdata = csr_sync_pat_lo;
      CSR_SYNC_PAT_HI:       host_csr_rdata = csr_sync_pat_hi;
      CSR_SYNC_CTRL:         host_csr_rdata = {sync_locked, 1'b0, csr_sync_ctrl};
      CSR_PUSH_RX_STATUS:    host_csr_rdata = 8'h00;
      CSR_CRC_CONFIG:        host_csr_rdata = csr_crc_config;
      CSR_CRC_POLY_B0:       host_csr_rdata = csr_crc_poly_b0;
      CSR_CRC_POLY_B1:       host_csr_rdata = csr_crc_poly_b1;
      CSR_CRC_POLY_B2:       host_csr_rdata = csr_crc_poly_b2;
      CSR_CRC_POLY_B3:       host_csr_rdata = csr_crc_poly_b3;
      CSR_CRC_SEED_B0:       host_csr_rdata = csr_crc_seed_b0;
      CSR_CRC_SEED_B1:       host_csr_rdata = csr_crc_seed_b1;
      CSR_CRC_SEED_B2:       host_csr_rdata = csr_crc_seed_b2;
      CSR_CRC_SEED_B3:       host_csr_rdata = csr_crc_seed_b3;
      CSR_CRC_EXPECT_B0:     host_csr_rdata = csr_crc_expect_b0;
      CSR_CRC_EXPECT_B1:     host_csr_rdata = csr_crc_expect_b1;
      CSR_CRC_EXPECT_B2:     host_csr_rdata = csr_crc_expect_b2;
      CSR_CRC_EXPECT_B3:     host_csr_rdata = csr_crc_expect_b3;
      CSR_CH0_OUT_SRC:       host_csr_rdata = {5'b00000, csr_ch0_out_src};
      CSR_CH0_OE_SRC:        host_csr_rdata = {5'b00000, csr_ch0_oe_src};
      CSR_CH1_OUT_SRC:       host_csr_rdata = {5'b00000, csr_ch1_out_src};
      CSR_CH1_OE_SRC:        host_csr_rdata = {5'b00000, csr_ch1_oe_src};
      CSR_CH2_OUT_SRC:       host_csr_rdata = {5'b00000, csr_ch2_out_src};
      CSR_CH2_OE_SRC:        host_csr_rdata = {5'b00000, csr_ch2_oe_src};
      CSR_CH3_OUT_SRC:       host_csr_rdata = {5'b00000, csr_ch3_out_src};
      CSR_CH3_OE_SRC:        host_csr_rdata = {5'b00000, csr_ch3_oe_src};
      CSR_IO_CROSSBAR_CH0:   host_csr_rdata = {5'b00000, csr_io_crossbar_ch0};
      CSR_IO_CROSSBAR_CH1:   host_csr_rdata = {5'b00000, csr_io_crossbar_ch1};
      CSR_IO_CROSSBAR_CH2:   host_csr_rdata = {5'b00000, csr_io_crossbar_ch2};
      CSR_IO_CROSSBAR_CH3:   host_csr_rdata = {5'b00000, csr_io_crossbar_ch3};
      CSR_IO_SYNC_STAGES:    host_csr_rdata = {7'b0000000, csr_io_sync_stages};
      CSR_IO_GLITCH_CFG:     host_csr_rdata = {6'b000000, csr_io_glitch_cfg};
      CSR_IO_ARB_CTRL:       host_csr_rdata = {4'b0000, csr_io_arb_ctrl};
      CSR_IO_SPI_MODE:       host_csr_rdata = {6'b000000, csr_io_spi_mode};
      CSR_GLITCH_WIDTH:      host_csr_rdata = csr_glitch_width;
      CSR_GLITCH_TRIGGER:    host_csr_rdata = csr_glitch_trigger;
      CSR_TIMESTAMP_B0:      host_csr_rdata = csr_timestamp_b0;
      CSR_TIMESTAMP_B1:      host_csr_rdata = csr_timestamp_b1;
      CSR_TIMESTAMP_B2:      host_csr_rdata = csr_timestamp_b2;
      CSR_TIMESTAMP_B3:      host_csr_rdata = csr_timestamp_b3;
      CSR_TIMESTAMP_CFG:     host_csr_rdata = csr_timestamp_cfg;
      CSR_HFT_HASH_LO:       host_csr_rdata = csr_hft_hash_lo;
      CSR_HFT_HASH_HI:       host_csr_rdata = csr_hft_hash_hi;
      CSR_HFT_CFG:           host_csr_rdata = {7'b0000000, csr_hft_cfg_upper};
      CSR_CHIP_ID_REV:       host_csr_rdata = 8'h53; // Silicon ID signature
      default:               host_csr_rdata = 8'h00;
    endcase
  end

endmodule
