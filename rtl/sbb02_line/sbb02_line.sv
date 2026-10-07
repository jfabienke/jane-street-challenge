// ============================================================================
// File: rtl/sbb02_line/sbb02_line.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Block: SBB-02 (Line Coding & Parameterized Bit-Stuffing Engine-Let)
// Description: Top level. TX: run-length stuffer + NRZ/NRZI/Manchester
//              modulator around the SBB-01 serializer. RX: NRZI/Manchester
//              decoder + destuffer in front of the SBB-01 deserializer. Also
//              owns the sticky stuff-violation flag (COND_STUFF_ERR, hardware
//              trap request, core_error) cleared by microcode STUFF_ERR_CLR [41]
//              or CSR_ERROR_CLEAR.
// ============================================================================
`default_nettype none

module sbb02_line (
    input  wire       clk,
    input  wire       rst_n,

    // CSR configuration (SBB-07)
    input  wire [7:0] csr_line_mod_config,   // 0x18
    input  wire [7:0] csr_stuffer_config,    // 0x19
    input  wire [15:0] csr_timer1_reload,    // 0x0C:0x0B (Manchester RX bit period)
    input  wire       csr_error_clear,

    // Microcode control (SBB-08)
    input  wire       ucode_line_mod_en,     // [43]
    input  wire       ucode_stuff_en,        // [42]
    input  wire       ucode_stuff_err_clr,   // [41]
    input  wire       ucode_shift_load,      // SBB-01 tx_frame_start (SHIFT_LOAD [46] that starts a frame)
    input  wire       tx_chain_load,         // SBB-01: SHIFT_LOAD into the next-word register
    input  wire       tx_chain_xfer,         // SBB-01: strobe that continues with the next word

    // TX side (SBB-01 serializer)
    input  wire       tx_ev_any,
    input  wire       tx_ev_auto,
    input  wire       tx_ev_term,
    input  wire       tx_next_out,
    input  wire       tx_next_auto,          // SBB-01 next bit of an autonomous shift (stuffer run)
    input  wire       tx_serial_out,
    input  wire       tx_frame_busy,
    input  wire       timer0_sample_strobe,  // Manchester mid-bit strobe (SBB-05)
    output wire       stuff_insert,
    output wire       stuff_bit,
    output wire       tx_prev_stuff,
    output wire       line_coder_out,        // To SBB-04 (OUT_SRC = 2)

    // RX side (SBB-01 deserializer)
    input  wire       rx_pin,
    input  wire       rx_strobe_raw,
    input  wire       rx_idle,
    output wire       rx_data,
    output wire       rx_strobe,
    output wire       rx_manch_mode,
    output wire       rx_abort,

    // Status
    output wire       stuff_err,             // Sticky run-length violation flag
    output wire       sof_sync,              // CAN stream: SOF / edge re-sync, arm Timer 1 for a half bit
    // CAN frame engine
    input  wire [7:0] csr_can_ctrl,          // 0x1A
    input  wire [15:0] timer1_cnt,           // SBB-05 Timer 1 count (bit boundary)
    input  wire [7:0] csr_timer_sample_pt,   // CAN sample point (CSR_CAN_CTRL[5])
    output wire       can_arm_sel,           // SBB-05 Timer 1 arm value select (CAN sample point)
    output wire [15:0] can_arm_val,          // SBB-05 Timer 1 arm value
    input  wire       crc_ok,                // SBB-01 crc_valid
    input  wire       arb_lost,              // SBB-04 ARB_LOST (transmitter became a receiver)
    input  wire       tx_mon,                // SBB-04 sent bit delayed by the pad loop latency (bit monitor)
    output wire [7:0] can_status,            // 0x1B
    output wire [7:0] can_tec,               // 0x1C
    output wire [7:0] can_rec,               // 0x1D
    output wire       can_crc_reset,         // reset the CRC (CAN SOF, sync-word match)
    // RX sync-word detector
    input  wire [5:0] csr_sync_ctrl,         // 0x1E [5:0]
    input  wire [15:0] csr_sync_pat,         // 0x17:0x16
    output wire       sync_hit,              // sync word matched (pulse; SBB-05 SFD timestamp)
    output wire       sync_locked,           // 0x1E[7]
    output wire       can_drive              // engine drives the bus (ACK, error flag): SBB-04 keeps the pad on after ARB_LOST
);

  // The CAN frame engine drives the bus dominant (ACK slot, error flag) over
  // whatever the TX path presents, and holds it recessive while bus-off.
  wire lc_out, can_busoff;
  assign line_coder_out = (lc_out | can_busoff) & ~can_drive;

  sbb02_tx_stuffer u_tx_stuffer (
      .clk                (clk),
      .rst_n              (rst_n),
      .csr_stuffer_config (csr_stuffer_config),
      .ucode_stuff_en     (ucode_stuff_en),
      .ucode_shift_load   (ucode_shift_load),
      .tx_chain_load      (tx_chain_load),
      .tx_chain_xfer      (tx_chain_xfer),
      .tx_ev_auto         (tx_ev_auto),
      .tx_ev_term         (tx_ev_term),
      .tx_next_out        (tx_next_auto),
      .tx_bit             (tx_serial_out),
      .stuff_insert       (stuff_insert),
      .stuff_bit          (stuff_bit),
      .tx_prev_stuff      (tx_prev_stuff)
  );

  sbb02_line_coder u_line_coder (
      .clk                (clk),
      .rst_n              (rst_n),
      .csr_line_mod_config(csr_line_mod_config),
      .ucode_line_mod_en  (ucode_line_mod_en),
      .ucode_shift_load   (ucode_shift_load),
      .tx_ev_any          (tx_ev_any),
      .tx_ev_term         (tx_ev_term),
      .tx_next_out        (tx_next_out),
      .tx_serial_out      (tx_serial_out),
      .tx_frame_busy      (tx_frame_busy),
      .mid_strobe         (timer0_sample_strobe),
      .line_coder_out     (lc_out)
  );

  sbb02_rx_decode u_rx_decode (
      .clk                 (clk),
      .rst_n               (rst_n),
      .csr_line_mod_config (csr_line_mod_config),
      .csr_stuffer_config  (csr_stuffer_config),
      .csr_timer1_reload  (csr_timer1_reload),
      .rx_pin              (rx_pin),
      .rx_strobe_raw       (rx_strobe_raw),
      .rx_idle             (rx_idle),
      .tx_busy             (tx_frame_busy),
      .err_clr             (ucode_stuff_err_clr | csr_error_clear),
      .resync              (ucode_stuff_err_clr),
      .rx_data             (rx_data),
      .rx_strobe           (rx_strobe),
      .rx_manch_mode       (rx_manch_mode),
      .rx_abort            (rx_abort),
      .stuff_err           (stuff_err),
      .sof_sync            (sof_sync),
      .csr_can_ctrl        (csr_can_ctrl),
      .timer1_cnt          (timer1_cnt),
      .crc_ok              (crc_ok),
      .can_drive           (can_drive),
      .can_crc_reset       (can_crc_reset),
      .can_status          (can_status),
      .arb_lost            (arb_lost),
      .tx_line             (tx_mon),
      .csr_timer_sample_pt (csr_timer_sample_pt),
      .can_arm_sel         (can_arm_sel),
      .can_arm_val         (can_arm_val),
      .can_tec             (can_tec),
      .can_rec             (can_rec),
      .can_busoff          (can_busoff),
      .csr_sync_ctrl       (csr_sync_ctrl),
      .csr_sync_pat        (csr_sync_pat),
      .sync_hit            (sync_hit),
      .sync_locked         (sync_locked)
  );

endmodule
`default_nettype wire
