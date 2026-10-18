// ============================================================================
// File: rtl/sbb06_fifo/sbb06_fifos.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13CMOS5L)
// SBB Block: SBB-06 (Split TX/RX Staging FIFO Subsystem)
// Description: Independent TX and RX staging FIFOs (4 x 32 bit each,
//              ARS REQ-INT-DMA-03 Option A) between the host bridge (SBB-07)
//              and the shift datapath (SBB-01).
//   TX: host CMD_TX_FIFO words in (tx_push), SBB-01 serializer reads the head
//       (tx_head) and microcode TX_FIFO_POP [12] advances it. SHIFT_LOAD
//       alone never pops (SBB-01 section 2, SBB-08 TX_FIFO_POP), so a
//       SHIFT_LOAD from the CRC source leaves the FIFO untouched.
//   RX: SBB-01 frame completions (auto push) and microcode RX_FIFO_PUSH [11]
//       in; RX_SRC_SEL [10] selects the pushed data for a microcode push:
//       0 = SBB-01 RX holding register, 1 = synchronized uio_in pins (low
//       byte, zero-extended). A deserializer auto push always takes the
//       holding register. Host CMD_RX_FIFO reads the head and pops it.
//   Sticky error flags, cleared by csr_error_clear (IRQ_STATUS[3] W1C):
//       tx_underrun   TX_FIFO_POP on an empty TX FIFO
//       rx_overflow   RX push dropped because the RX FIFO was full
// ============================================================================

`default_nettype none

module sbb06_fifos #(
    parameter int DEPTH = 4
) (
    input  wire        clk,
    input  wire        rst_n,

    // TX: host bridge -> FIFO -> SBB-01 serializer
    input  wire        tx_push,          // SBB-07 framer CMD_TX_FIFO word complete
    input  wire [31:0] tx_wdata,
    input  wire        ucode_tx_pop,     // microcode TX_FIFO_POP [12]
    output wire [31:0] tx_head,
    output wire        tx_empty,
    output wire        tx_full,
    output wire [2:0]  tx_occ,

    // RX: SBB-01 deserializer / pins / status -> FIFO -> host bridge
    input  wire        rx_auto_push,     // SBB-01 frame complete with auto push
    input  wire        ucode_rx_push,    // microcode RX_FIFO_PUSH [11]
    input  wire        ucode_rx_src_sel, // microcode RX_SRC_SEL [10]
    input  wire [31:0] rx_holding_data,  // SBB-01 RX holding register
    input  wire [7:0]  sync_pins,        // synchronized uio_in
    input  wire        status_rx_push,   // CSR_PUSH_RX_STATUS write strobe (Layer 1 status word)
    input  wire [31:0] status_rx_wdata,  // Packed 32-bit status word
    input  wire        host_rx_pop,      // SBB-07 framer CMD_RX_FIFO word read
    output wire [31:0] rx_head,
    output wire        rx_head_is_status,// Bit 32: 1=tagged status word, 0=payload data
    output wire        rx_empty,
    output wire        rx_full,
    output wire [2:0]  rx_occ,

    // Sticky error flags
    input  wire        csr_error_clear,
    output reg         tx_underrun,
    output reg         rx_overflow
);

  wire tx_ovf_unused, tx_udf;
  wire rx_ovf, rx_udf_unused;

  sbb06_fifo #(.DEPTH(DEPTH), .WIDTH(32)) u_tx_fifo (
      .clk       (clk),
      .rst_n     (rst_n),
      .push      (tx_push),
      .wdata     (tx_wdata),
      .pop       (ucode_tx_pop),
      .rdata     (tx_head),
      .empty     (tx_empty),
      .full      (tx_full),
      .occ       (tx_occ),
      .overflow  (tx_ovf_unused),   // host obeys HOST_DREQ (tx_space); not an error source
      .underflow (tx_udf)
  );

  wire        rx_data_push  = rx_auto_push | ucode_rx_push;
  wire        pin_cap       = ucode_rx_push & ucode_rx_src_sel & ~rx_auto_push;
  wire [31:0] rx_wdata_data = pin_cap ? {24'h000000, sync_pins} : rx_holding_data;

  reg         status_pending;
  reg  [31:0] status_pending_data;

  wire        collision        = rx_data_push & status_rx_push;
  wire        eff_status_push  = (status_rx_push & ~rx_data_push) | status_pending;
  wire [31:0] eff_status_wdata = status_pending ? status_pending_data : status_rx_wdata;

  wire        rx_push  = rx_data_push | eff_status_push;
  wire [32:0] rx_wdata = rx_data_push ? {1'b0, rx_wdata_data} : {1'b1, eff_status_wdata};
  wire [32:0] rx_head_33;

  sbb06_fifo #(.DEPTH(DEPTH), .WIDTH(33)) u_rx_fifo (
      .clk       (clk),
      .rst_n     (rst_n),
      .push      (rx_push),
      .wdata     (rx_wdata),
      .pop       (host_rx_pop),
      .rdata     (rx_head_33),
      .empty     (rx_empty),
      .full      (rx_full),
      .occ       (rx_occ),
      .overflow  (rx_ovf),
      .underflow (rx_udf_unused)    // host obeys HOST_DREQ (rx_avail); pop on empty is ignored
  );

  assign rx_head           = rx_head_33[31:0];
  assign rx_head_is_status = rx_head_33[32];

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      tx_underrun         <= 1'b0;
      rx_overflow         <= 1'b0;
      status_pending      <= 1'b0;
      status_pending_data <= 32'h0;
    end else begin
      if (csr_error_clear) begin
        tx_underrun <= 1'b0;
        rx_overflow <= 1'b0;
      end
      if (tx_udf) tx_underrun <= 1'b1;
      if (rx_ovf) rx_overflow <= 1'b1;

      if (collision) begin
        status_pending      <= 1'b1;
        status_pending_data <= status_rx_wdata;
      end else if (status_pending && !rx_data_push) begin
        status_pending      <= 1'b0;
      end
    end
  end

endmodule

`default_nettype wire
