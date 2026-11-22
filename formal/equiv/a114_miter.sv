`default_nettype none

// Unbounded Sequential Equivalence Miter for RTL Mutant A114
// (rtl/sbb02_line/sbb02_rx_decode.sv:287 `rval <= 1'b1;` -> `rval <= 1'b0;`).
//
// Holds rst_n = 0 for cycle 0 so both instances start from their synchronous
// reset state, then drives identical unconstrained inputs (including arbitrary
// mid-run rst_n) and checks all 10 module outputs on every cycle forever.
module a114_miter (
    input  wire        clk,
    input  wire        in_rst_n,
    input  wire [7:0]  csr_line_mod_config,
    input  wire [7:0]  csr_stuffer_config,
    input  wire [15:0] csr_timer1_reload,
    input  wire        rx_pin,
    input  wire        rx_strobe_raw,
    input  wire        rx_idle,
    input  wire        tx_busy,
    input  wire        err_clr,
    input  wire        resync,
    input  wire [5:0]  csr_sync_ctrl,
    input  wire [15:0] csr_sync_pat,
    output wire        trigger
);
  reg por_done = 1'b0;
  always @(posedge clk) por_done <= 1'b1;

  wire rst_n = por_done ? in_rst_n : 1'b0;

  wire g_rx_data, g_rx_strobe, g_rx_manch_mode, g_rx_abort;
  wire g_stuff_err, g_sof_sync, g_rx_gate;
  wire g_sync_crc_reset, g_sync_hit, g_sync_locked;

  wire m_rx_data, m_rx_strobe, m_rx_manch_mode, m_rx_abort;
  wire m_stuff_err, m_sof_sync, m_rx_gate;
  wire m_sync_crc_reset, m_sync_hit, m_sync_locked;

  gold u_gold (
      .clk                 (clk),
      .rst_n               (rst_n),
      .csr_line_mod_config (csr_line_mod_config),
      .csr_stuffer_config  (csr_stuffer_config),
      .csr_timer1_reload   (csr_timer1_reload),
      .rx_pin              (rx_pin),
      .rx_strobe_raw       (rx_strobe_raw),
      .rx_idle             (rx_idle),
      .tx_busy             (tx_busy),
      .err_clr             (err_clr),
      .resync              (resync),
      .csr_sync_ctrl       (csr_sync_ctrl),
      .csr_sync_pat        (csr_sync_pat),
      .rx_data             (g_rx_data),
      .rx_strobe           (g_rx_strobe),
      .rx_manch_mode       (g_rx_manch_mode),
      .rx_abort            (g_rx_abort),
      .stuff_err           (g_stuff_err),
      .sof_sync            (g_sof_sync),
      .rx_gate             (g_rx_gate),
      .sync_crc_reset      (g_sync_crc_reset),
      .sync_hit            (g_sync_hit),
      .sync_locked         (g_sync_locked)
  );

  mut u_mut (
      .clk                 (clk),
      .rst_n               (rst_n),
      .csr_line_mod_config (csr_line_mod_config),
      .csr_stuffer_config  (csr_stuffer_config),
      .csr_timer1_reload   (csr_timer1_reload),
      .rx_pin              (rx_pin),
      .rx_strobe_raw       (rx_strobe_raw),
      .rx_idle             (rx_idle),
      .tx_busy             (tx_busy),
      .err_clr             (err_clr),
      .resync              (resync),
      .csr_sync_ctrl       (csr_sync_ctrl),
      .csr_sync_pat        (csr_sync_pat),
      .rx_data             (m_rx_data),
      .rx_strobe           (m_rx_strobe),
      .rx_manch_mode       (m_rx_manch_mode),
      .rx_abort            (m_rx_abort),
      .stuff_err           (m_stuff_err),
      .sof_sync            (m_sof_sync),
      .rx_gate             (m_rx_gate),
      .sync_crc_reset      (m_sync_crc_reset),
      .sync_hit            (m_sync_hit),
      .sync_locked         (m_sync_locked)
  );

  wire [9:0] gold_out = {
      g_rx_data, g_rx_strobe, g_rx_manch_mode, g_rx_abort,
      g_stuff_err, g_sof_sync, g_rx_gate,
      g_sync_crc_reset, g_sync_hit, g_sync_locked
  };
  wire [9:0] mut_out = {
      m_rx_data, m_rx_strobe, m_rx_manch_mode, m_rx_abort,
      m_stuff_err, m_sof_sync, m_rx_gate,
      m_sync_crc_reset, m_sync_hit, m_sync_locked
  };

  assign trigger = por_done && (gold_out != mut_out);
endmodule
`default_nettype wire
