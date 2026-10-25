// ============================================================================
// File: rtl/sbb01_shift/sbb01_shift.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-01 Top-Level Serialization & Shift Datapath Engine-Let.
//              Integrates dual shift registers (TX serializer + RX deserializer),
//              autonomous CRC auto-stepping, CRC-to-TX load path, right-aligned
//              RX holding register, and 16-bit HFT symbol match.
// ============================================================================

`include "proto_defs.svh"

import proto_pkg::*;

module sbb01_shift (
    input  wire        clk,
    input  wire        rst_n,

    // ------------------------------------------------------------------------
    // Microcode Control Interface (Bits [53:44] & FIFO controls)
    // ------------------------------------------------------------------------
    input  wire        shift_dir,        // Microcode bit [53]: 0=Right, 1=Left
    input  wire        shift_en,         // Microcode bit [52]: Shift strobe
    input  wire [4:0]  shift_amt,        // Microcode bits [51:47]: Shift amount (0=1-bit shift)
    input  wire        shift_load,       // Microcode bit [46]: Load TX serializer
    input  wire        crc_en,           // Microcode bit [45]: Step CRC
    input  wire        crc_reset,        // Microcode bit [44]: Reset CRC
    input  wire        sync_crc_reset,   // SBB-02 sync-word / SOF detector: reset the CRC
    input  wire        rx_fifo_push_ucode,// Microcode bit [11]: Manual push to RX FIFO

    // ------------------------------------------------------------------------
    // Inter-SBB Timing & Physical Interface (from SBB-04, SBB-05)
    // ------------------------------------------------------------------------
    input  wire        timer0_strobe,    // From SBB-05: TX baud pacing pulse
    input  wire        timer1_strobe,    // From SBB-05: RX mid-bit sampling pulse
    input  wire [7:0]  sync_uio_in,      // Synchronized bidirectional pin inputs from SBB-04

    // Timer 1 Control Outputs (to SBB-05)
    output wire        timer1_arm_half_bit,
    output wire        timer1_arm_full_bit,
    output wire        timer1_abort_halt,

    // ------------------------------------------------------------------------
    // FIFO Interfaces (SBB-06)
    // ------------------------------------------------------------------------
    input  wire [31:0] tx_fifo_head,     // From SBB-06: Head of TX FIFO
    output wire [31:0] rx_holding_data,  // To SBB-06: Right-aligned data word for RX FIFO ingress
    output wire        rx_fifo_push_req, // To SBB-06: Push strobe (auto or manual)
    output wire        rx_auto_push,     // To SBB-06: the auto-push part of rx_fifo_push_req

    // ------------------------------------------------------------------------
    // CSR Configuration Subsystem (SBB-07)
    // ------------------------------------------------------------------------
    input  wire [7:0]  csr_crc_poly_b0,
    input  wire [7:0]  csr_crc_poly_b1,
    input  wire [7:0]  csr_crc_poly_b2,
    input  wire [7:0]  csr_crc_poly_b3,
    input  wire [7:0]  csr_crc_config,     // [4:0]=width-1, [5]=refin, [6]=refout, [7]=xorout
    input  wire [7:0]  csr_crc_seed_b0,
    input  wire [7:0]  csr_crc_seed_b1,
    input  wire [7:0]  csr_crc_seed_b2,
    input  wire [7:0]  csr_crc_seed_b3,
    input  wire [7:0]  csr_crc_expect_b0,
    input  wire [7:0]  csr_crc_expect_b1,
    input  wire [7:0]  csr_crc_expect_b2,
    input  wire [7:0]  csr_crc_expect_b3,
    input  wire [4:0]  csr_tx_frame_len,   // [4:0] (SBB-07 §4)
    input  wire [4:0]  csr_rx_frame_len,   // [4:0] (SBB-07 §4)
    input  wire [7:0]  csr_tx_shifter_ctrl,// [1:0]=clk, [2]=dir, [3]=bit_rev, [4]=load_src, [5]=tx_crc_step, [6]=tx_chain, [7]=tx_auto_fifo_chain
    input  wire [7:0]  csr_rx_shifter_ctrl,// [1:0]=clk, [2]=dir, [3]=auto_arm, [4]=auto_push, [5]=framing_check, [6]=rx_crc_step
    input  wire [2:0]  csr_shift_clk_pin,
    input  wire        csr_shift_clk_edge,
    input  wire [2:0]  csr_deser_in_pin,
    input  wire        csr_error_clear,    // Clear latched rx_overrun and rx_framing_err
    input  wire [7:0]  csr_hft_hash_lo,
    input  wire [7:0]  csr_hft_hash_hi,
    input  wire [7:0]  csr_hft_cfg,

    // ------------------------------------------------------------------------
    // Serial Outputs & Status Flags (to SBB-02, SBB-03, SBB-07)
    // ------------------------------------------------------------------------
    output wire        tx_serial_out,    // Serial bit to line coder / crossbar (idles 1'b1)
    output wire        tx_frame_busy,    // To SBB-03 COND_TX_FRAME_BUSY
    output wire        tx_frame_done,    // To SBB-03 COND_TX_FRAME_DONE
    output wire        tx_last_bit,      // To SBB-04 SPI clock (final bit of the frame)
    output wire        rx_frame_done,    // To SBB-03 COND_RX_FRAME_DONE
    output wire        crc_valid,        // To SBB-03 COND_CRC_VALID
    output wire [31:0] crc_out,          // Effective CRC output (also used for TX load)
    output wire        hft_symbol_match, // To SBB-03 / drop filter
    output wire        rx_overrun,       // To CSR_DMA_STATUS[6]
    output wire        rx_framing_err,   // To CSR_CORE_STATUS[3]
    output wire [5:0]  rx_last_bit_cnt,  // Count of bits in the last received/flushed word (1..32)

    // ------------------------------------------------------------------------
    // SBB-02 Line Coding & Bit-Stuffing Interface
    // ------------------------------------------------------------------------
    input  wire        stuff_insert,     // From SBB-02: insert a stuff bit at this TX strobe
    input  wire        stuff_bit,        // From SBB-02: stuff bit value
    input  wire        tx_prev_stuff,    // From SBB-02: bit on the wire is a stuff bit
    output wire        tx_ev_any,        // To SBB-02: tx_serial_out written this cycle
    output wire        tx_ev_auto,       // To SBB-02: autonomous bit-boundary strobe
    output wire        tx_ev_term,       // To SBB-02: strobe that ends the frame
    output wire        tx_next_out,      // To SBB-02: next value of tx_serial_out
    output wire        tx_next_auto,     // To SBB-02 stuffer: next bit of an autonomous shift
    output wire        tx_frame_start,   // To SBB-02: SHIFT_LOAD that starts a frame
    output wire        tx_chain_load,    // To SBB-02: SHIFT_LOAD into the next-word register
    output wire        tx_chain_xfer,    // To SBB-02: strobe that continues with the next word
    output wire        tx_hold_full,     // To SBB-03: next-word register occupied (chain mode)
    input  wire        rx_data_in,       // From SBB-02: decoded RX bit
    input  wire        rx_strobe_in,     // From SBB-02: RX sample strobe (stuff bits removed)
    input  wire        rx_manch_mode,    // From SBB-02: Manchester decoder self-clocks the RX
    input  wire        rx_stream,        // CSR_STUFFER_CONFIG[7]: multi-word RX stream (Timer 1 not halted per word)
    input  wire        rx_abort,         // From SBB-02: line-code sync lost, drop partial frame
    output wire        rx_pin_raw,       // To SBB-02: synchronized RX pin
    output wire        rx_strobe_raw,    // To SBB-02: selected raw RX strobe
    output wire        rx_idle,          // To SBB-02: deserializer idle

    // In-flight variable-frame chaining & arbitration abort interface
    input  wire        arb_lost,
    input  wire        tx_fifo_empty,
    input  wire        tx_crc_chain_req,
    input  wire        tx_tail_chain_req,
    input  wire [4:0]  tx_chain_len,
    output wire        auto_tx_pop
);

  // --------------------------------------------------------------------------
  // Pin Multiplexing & External Clock Edge Detection
  // --------------------------------------------------------------------------
  (* keep *) wire raw_deser_pin = sync_uio_in[csr_deser_in_pin];
  wire raw_ext_clk   = sync_uio_in[csr_shift_clk_pin];

  reg ext_clk_d;
  always @(posedge clk) begin
    if (!rst_n) begin
      ext_clk_d <= 1'b0;
    end else begin
      ext_clk_d <= raw_ext_clk;
    end
  end

  // Detect edge according to CSR_SHIFT_CLK_EDGE (0 = rising, 1 = falling)
  wire ext_clk_pulse = csr_shift_clk_edge ?
                       (ext_clk_d == 1'b1 && raw_ext_clk == 1'b0) :
                       (ext_clk_d == 1'b0 && raw_ext_clk == 1'b1);

  // --------------------------------------------------------------------------
  // SBB-01.1: 32-Bit TX Serializer
  // --------------------------------------------------------------------------
  wire [31:0] tx_shift_val;
  wire        tx_shift_strobe;
  wire [31:0] crc_out_val;
  wire [31:0] crc_out_rev_val;
  wire        crc_app0_val, crc_app_rev0_val;
  wire        tx_crc_word;

  sbb01_tx_serializer u_tx_serializer (
      .clk                (clk),
      .rst_n              (rst_n),
      .shift_en           (shift_en),
      .shift_dir          (shift_dir),
      .shift_amt          (shift_amt),
      .shift_load         (shift_load),
      .shift_load_src     (csr_tx_shifter_ctrl[4]), // 0 = FIFO, 1 = CRC
      .tx_fifo_head       (tx_fifo_head),
      .crc_out            (crc_out_val),
      .crc_out_rev        (crc_out_rev_val),
      .crc_app0           (crc_app0_val),
      .crc_app_rev0       (crc_app_rev0_val),
      .timer0_strobe      (timer0_strobe),
      .timer1_strobe      (timer1_strobe),
      .ext_clk_pulse      (ext_clk_pulse),
      .csr_tx_frame_len   (csr_tx_frame_len),
      .csr_tx_clk_sel     (csr_tx_shifter_ctrl[1:0]),
      .csr_tx_shifter_dir (csr_tx_shifter_ctrl[2]),
      .csr_tx_chain       (csr_tx_shifter_ctrl[6]),
      .tx_serial_out      (tx_serial_out),
      .tx_frame_busy      (tx_frame_busy),
      .tx_frame_done      (tx_frame_done),
      .tx_shift_strobe    (tx_shift_strobe),
      .tx_last_bit        (tx_last_bit),
      .tx_shift_reg       (tx_shift_val),
      .stuff_insert       (stuff_insert),
      .stuff_bit          (stuff_bit),
      .tx_prev_stuff      (tx_prev_stuff),
      .tx_ev_any          (tx_ev_any),
      .tx_ev_auto         (tx_ev_auto),
      .tx_ev_term         (tx_ev_term),
      .tx_next_out        (tx_next_out),
      .tx_next_auto       (tx_next_auto),
      .tx_frame_start     (tx_frame_start),
      .tx_chain_load      (tx_chain_load),
      .tx_chain_xfer      (tx_chain_xfer),
      .tx_hold_full       (tx_hold_full),
      .tx_crc_word        (tx_crc_word),
      .arb_lost                (arb_lost),
      .csr_tx_auto_fifo_chain  (csr_tx_shifter_ctrl[7]),
      .tx_fifo_empty           (tx_fifo_empty),
      .tx_crc_chain_req        (tx_crc_chain_req),
      .tx_tail_chain_req       (tx_tail_chain_req),
      .tx_chain_len            (tx_chain_len),
      .auto_tx_pop             (auto_tx_pop)
  );

  // --------------------------------------------------------------------------
  // SBB-01.2: 32-Bit RX Deserializer
  // --------------------------------------------------------------------------
  wire [31:0] rx_active_shift_val;
  wire        auto_push_req;
  wire        rx_sample_pulse;
  wire        rx_sampled_bit;

  sbb01_rx_deserializer u_rx_deserializer (
      .clk                (clk),
      .rst_n              (rst_n),
      .rx_serial_in       (raw_deser_pin),
      .timer0_strobe      (timer0_strobe),
      .timer1_strobe      (timer1_strobe),
      .ext_clk_pulse      (ext_clk_pulse),
      .rx_fifo_push       (rx_fifo_push_ucode),
      .csr_rx_frame_len   (csr_rx_frame_len),
      .csr_rx_clk_sel     (csr_rx_shifter_ctrl[1:0]),
      .csr_rx_auto_arm    (csr_rx_shifter_ctrl[3]), // Bit 3 per SBB-07 §4
      .csr_rx_auto_push   (csr_rx_shifter_ctrl[4]), // Bit 4
      .csr_rx_framing_check(csr_rx_shifter_ctrl[5]),// Bit 5
      .csr_rx_shifter_dir (csr_rx_shifter_ctrl[2]), // Bit 2 per SBB-07 §4
      .csr_error_clear    (csr_error_clear),
      .timer1_arm_half_bit(timer1_arm_half_bit),
      .timer1_arm_full_bit(timer1_arm_full_bit),
      .timer1_abort_halt  (timer1_abort_halt),
      .rx_holding_reg     (rx_holding_data),
      .rx_shift_reg       (rx_active_shift_val),
      .rx_frame_done      (rx_frame_done),
      .rx_auto_push_req   (auto_push_req),
      .rx_overrun         (rx_overrun),
      .rx_framing_err     (rx_framing_err),
      .rx_last_bit_cnt    (rx_last_bit_cnt),
      .rx_sample_pulse    (rx_sample_pulse),
      .rx_sampled_bit     (rx_sampled_bit),
      .rx_data_in         (rx_data_in),
      .rx_strobe_in       (rx_strobe_in),
      .rx_manch_mode      (rx_manch_mode),
      .rx_stream          (rx_stream),
      .rx_abort           (rx_abort),
      .rx_strobe_raw      (rx_strobe_raw),
      .rx_idle            (rx_idle)
  );

  assign rx_pin_raw = raw_deser_pin;

  assign rx_fifo_push_req = auto_push_req || rx_fifo_push_ucode;
  assign rx_auto_push     = auto_push_req;

  // --------------------------------------------------------------------------
  // SBB-01.5: 32-Bit Programmable Galois CRC Engine
  // --------------------------------------------------------------------------
  wire [31:0] full_poly   = {csr_crc_poly_b3, csr_crc_poly_b2, csr_crc_poly_b1, csr_crc_poly_b0};
  wire [31:0] full_seed   = {csr_crc_seed_b3, csr_crc_seed_b2, csr_crc_seed_b1, csr_crc_seed_b0};
  wire [31:0] full_expect = {csr_crc_expect_b3, csr_crc_expect_b2, csr_crc_expect_b1, csr_crc_expect_b0};

  // Autonomous CRC auto-stepping:
  //   TX auto-step enabled via CSR_TX_SHIFTER_CTRL[5]
  //   RX auto-step enabled via CSR_RX_SHIFTER_CTRL[6]
  // An appended CRC word is not stepped into the CRC itself.
  wire tx_crc_step = csr_tx_shifter_ctrl[5] && tx_shift_strobe && !tx_crc_word;
  wire rx_crc_step = csr_rx_shifter_ctrl[6] && rx_sample_pulse;
  wire eff_crc_en  = crc_en || tx_crc_step || rx_crc_step;

  // Dedicated data input per active step mode
  // TX auto-step consumes the bit that was on the wire during the bit period just
  // ended; RX auto-step consumes the bit captured at the sample point (registered
  // with rx_sample_pulse, so it is correct even at 1-2 clock cycles per bit).
  // If both strobes coincide (full duplex with both steps enabled) TX wins; a
  // single LFSR cannot track two streams, so firmware enables one side at a time.
  wire eff_crc_data = tx_crc_step ? tx_serial_out :
                      rx_crc_step ? rx_sampled_bit :
                      (tx_frame_busy ? tx_serial_out : raw_deser_pin);

  wire [31:0] crc_reg_val;

  sbb01_galois_crc u_galois_crc (
      .clk            (clk),
      .rst_n          (rst_n),
      .crc_en         (eff_crc_en),
      .crc_reset      (crc_reset | sync_crc_reset),
      .app_en         (tx_crc_step || rx_crc_step),
      .data_in        (eff_crc_data),
      .csr_crc_poly   (full_poly),
      .csr_crc_seed   (full_seed),
      .csr_crc_expect (full_expect),
      .csr_crc_config (csr_crc_config),
      .crc_reg        (crc_reg_val),
      .crc_out        (crc_out_val),
      .crc_out_rev    (crc_out_rev_val),
      .crc_app0       (crc_app0_val),
      .crc_app_rev0   (crc_app_rev0_val),
      .crc_valid      (crc_valid)
  );

  assign crc_out = crc_out_val;

  // --------------------------------------------------------------------------
  // SBB-01.6: 16-Bit HFT Symbol Hash Match
  // --------------------------------------------------------------------------
  sbb01_hft_filter u_hft_filter (
      .rx_word          (rx_holding_data),
      .csr_hft_hash_lo  (csr_hft_hash_lo),
      .csr_hft_hash_hi  (csr_hft_hash_hi),
      .csr_hft_cfg_upper(csr_hft_cfg[0]),
      .hft_symbol_match (hft_symbol_match)
  );

endmodule
