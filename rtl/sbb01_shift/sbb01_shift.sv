// ============================================================================
// File: rtl/sbb01_shift/sbb01_shift.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-01 Top-Level Serialization & Shift Datapath Engine-Let.
//              Integrates dual shift registers (TX serializer + RX deserializer),
//              programmable 32-bit Galois CRC LFSR, and 16-bit HFT symbol match.
// ============================================================================

`include "proto_defs.svh"

module sbb01_shift (
    input  wire        clk,
    input  wire        rst_n,

    // ------------------------------------------------------------------------
    // Microcode Control Interface (Bits [53:44] & FIFO controls)
    // ------------------------------------------------------------------------
    input  wire        shift_dir,        // Microcode bit [53]: 0=Right, 1=Left
    input  wire        shift_en,         // Microcode bit [52]: Shift strobe
    input  wire [4:0]  shift_amt,        // Microcode bits [51:47]: Shift amount
    input  wire        shift_load,       // Microcode bit [46]: Load TX serializer
    input  wire        crc_en,           // Microcode bit [45]: Step CRC
    input  wire        crc_reset,        // Microcode bit [44]: Reset CRC
    input  wire        rx_fifo_push_ucode,// Microcode bit [11]: Manual push to RX FIFO

    // ------------------------------------------------------------------------
    // Inter-SBB Timing & Physical Interface
    // ------------------------------------------------------------------------
    input  wire        timer0_strobe,    // From SBB-05: TX baud pacing pulse
    input  wire        timer1_strobe,    // From SBB-05: RX mid-bit sampling pulse
    input  wire [7:0]  uio_in,           // Physical bidirectional pin inputs

    // Timer 1 Control Outputs (to SBB-05)
    output wire        timer1_arm_half_bit,
    output wire        timer1_arm_full_bit,
    output wire        timer1_abort_halt,

    // ------------------------------------------------------------------------
    // FIFO Interfaces (SBB-06)
    // ------------------------------------------------------------------------
    input  wire [31:0] tx_fifo_head,     // From SBB-06: Head of TX FIFO
    output wire [31:0] rx_holding_data,  // To SBB-06: Data word for RX FIFO ingress
    output wire        rx_fifo_push_req, // To SBB-06: Push strobe (auto or manual)

    // ------------------------------------------------------------------------
    // CSR Configuration Subsystem (SBB-07)
    // ------------------------------------------------------------------------
    input  wire [7:0]  csr_crc_poly_b0,
    input  wire [7:0]  csr_crc_poly_b1,
    input  wire [7:0]  csr_crc_poly_b2,
    input  wire [7:0]  csr_crc_poly_b3,
    input  wire [7:0]  csr_crc_config,
    input  wire [7:0]  csr_crc_seed_b0,
    input  wire [7:0]  csr_crc_seed_b1,
    input  wire [7:0]  csr_crc_seed_b2,
    input  wire [7:0]  csr_crc_seed_b3,
    input  wire [7:0]  csr_crc_expect_b0,
    input  wire [7:0]  csr_crc_expect_b1,
    input  wire [7:0]  csr_crc_expect_b2,
    input  wire [7:0]  csr_crc_expect_b3,
    input  wire [5:0]  csr_tx_frame_len,
    input  wire [5:0]  csr_rx_frame_len,
    input  wire [7:0]  csr_tx_shifter_ctrl,
    input  wire [7:0]  csr_rx_shifter_ctrl,
    input  wire [2:0]  csr_shift_clk_pin,
    input  wire        csr_shift_clk_edge,
    input  wire [2:0]  csr_deser_in_pin,
    input  wire [7:0]  csr_hft_hash_lo,
    input  wire [7:0]  csr_hft_hash_hi,
    input  wire [7:0]  csr_hft_cfg,

    // ------------------------------------------------------------------------
    // Serial Outputs & Status Flags (to SBB-02, SBB-03, SBB-07)
    // ------------------------------------------------------------------------
    output wire        tx_serial_out,    // Serial bit to line coder / crossbar
    output wire        tx_frame_busy,    // To SBB-03 COND_TX_FRAME_BUSY
    output wire        tx_frame_done,    // To SBB-03 COND_TX_FRAME_DONE
    output wire        rx_frame_done,    // To SBB-03 COND_RX_FRAME_DONE
    output wire        crc_valid,        // To SBB-03 COND_CRC_VALID
    output wire        hft_symbol_match, // To SBB-03 / drop filter
    output wire        rx_overrun,       // To CSR_DMA_STATUS[4]
    output wire        rx_framing_err    // To CSR_DMA_STATUS[6]
);

  // --------------------------------------------------------------------------
  // Pin Multiplexing & External Clock Edge Detection
  // --------------------------------------------------------------------------
  wire raw_deser_pin = uio_in[csr_deser_in_pin];
  wire raw_ext_clk   = uio_in[csr_shift_clk_pin];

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

  sbb01_tx_serializer u_tx_serializer (
      .clk                (clk),
      .rst_n              (rst_n),
      .shift_en           (shift_en),
      .shift_dir          (shift_dir),
      .shift_amt          (shift_amt),
      .shift_load         (shift_load),
      .tx_fifo_head       (tx_fifo_head),
      .timer0_strobe      (timer0_strobe),
      .ext_clk_pulse      (ext_clk_pulse),
      .csr_tx_frame_len   (csr_tx_frame_len),
      .csr_tx_clk_sel     (csr_tx_shifter_ctrl[1:0]),
      .csr_tx_shifter_dir (csr_tx_shifter_ctrl[2]),
      .tx_serial_out      (tx_serial_out),
      .tx_frame_busy      (tx_frame_busy),
      .tx_frame_done      (tx_frame_done),
      .tx_shift_reg       (tx_shift_val)
  );

  // --------------------------------------------------------------------------
  // SBB-01.2: 32-Bit RX Deserializer
  // --------------------------------------------------------------------------
  wire [31:0] rx_active_shift_val;
  wire        auto_push_req;

  sbb01_rx_deserializer u_rx_deserializer (
      .clk                (clk),
      .rst_n              (rst_n),
      .rx_serial_in       (raw_deser_pin),
      .timer1_strobe      (timer1_strobe),
      .ext_clk_pulse      (ext_clk_pulse),
      .rx_fifo_push       (rx_fifo_push_ucode),
      .csr_rx_frame_len   (csr_rx_frame_len),
      .csr_rx_clk_sel     (csr_rx_shifter_ctrl[1:0]),
      .csr_rx_auto_arm    (csr_rx_shifter_ctrl[2]),
      .csr_rx_auto_push   (csr_rx_shifter_ctrl[4]),
      .csr_rx_framing_check(csr_rx_shifter_ctrl[5]),
      .csr_rx_shifter_dir (csr_rx_shifter_ctrl[3]), // Bit 3 or direction bit
      .timer1_arm_half_bit(timer1_arm_half_bit),
      .timer1_arm_full_bit(timer1_arm_full_bit),
      .timer1_abort_halt  (timer1_abort_halt),
      .rx_holding_reg     (rx_holding_data),
      .rx_shift_reg       (rx_active_shift_val),
      .rx_frame_done      (rx_frame_done),
      .rx_auto_push_req   (auto_push_req),
      .rx_overrun         (rx_overrun),
      .rx_framing_err     (rx_framing_err)
  );

  assign rx_fifo_push_req = auto_push_req || rx_fifo_push_ucode;

  // --------------------------------------------------------------------------
  // SBB-01.5: 32-Bit Programmable Galois CRC Engine
  // --------------------------------------------------------------------------
  wire [31:0] full_poly   = {csr_crc_poly_b3, csr_crc_poly_b2, csr_crc_poly_b1, csr_crc_poly_b0};
  wire [31:0] full_seed   = {csr_crc_seed_b3, csr_crc_seed_b2, csr_crc_seed_b1, csr_crc_seed_b0};
  wire [31:0] full_expect = {csr_crc_expect_b3, csr_crc_expect_b2, csr_crc_expect_b1, csr_crc_expect_b0};

  // CRC serial input is TX serial output during TX, or RX input during RX
  wire crc_serial_bit = tx_frame_busy ? tx_serial_out : raw_deser_pin;
  wire [31:0] crc_reg_val;
  wire [31:0] crc_out_val;

  sbb01_galois_crc u_galois_crc (
      .clk            (clk),
      .rst_n          (rst_n),
      .crc_en         (crc_en),
      .crc_reset      (crc_reset),
      .data_in        (crc_serial_bit),
      .csr_crc_poly   (full_poly),
      .csr_crc_seed   (full_seed),
      .csr_crc_expect (full_expect),
      .csr_crc_config (csr_crc_config),
      .crc_reg        (crc_reg_val),
      .crc_out        (crc_out_val),
      .crc_valid      (crc_valid)
  );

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
