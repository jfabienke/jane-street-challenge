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
      .push2     (1'b0),
      .wdata2    (32'h0),
      .pop       (ucode_tx_pop),
      .rdata     (tx_head),
      .empty     (tx_empty),
      .full      (tx_full),
      .occ       (tx_occ),
      .overflow  (tx_ovf_unused),   // host obeys HOST_DREQ (tx_space); not an error source
      .underflow (tx_udf)
  );

  wire        rx_data_push  = rx_auto_push | ucode_rx_push;
  wire        pin_cap       = ucode_rx_src_sel & ~rx_auto_push;
  (* keep *) wire [31:0] rx_wdata_data = pin_cap ? {24'h000000, sync_pins} : rx_holding_data;

  // --------------------------------------------------------------------------
  // RX staging (SBB-06 section 1.2). Per cycle there are up to three
  // candidates, in arrival order:
  //   P  the status word held from an earlier cycle (status_pending)
  //   D  a data word (deserializer auto push or microcode RX_FIFO_PUSH)
  //   S  a new status word (CSR_PUSH_RX_STATUS)
  // The first two present candidates are committed in that order, as far as
  // there is room (free slots after a same-cycle pop; the FIFO stores two
  // entries per cycle). What does not fit:
  //   P  stays pending (then D and S of this cycle cannot be kept);
  //   D  is dropped (a pending status counts as an occupied entry);
  //   S  becomes the pending status if the holding register is free,
  //      otherwise it is dropped.
  // Every drop sets rx_overflow. Nothing is overwritten or reordered.
  // --------------------------------------------------------------------------
  reg         status_pending;
  reg  [31:0] status_pending_data;
  wire [2:0]  rx_occ_w;

  wire        rx_do_pop = host_rx_pop && !rx_empty;
  wire        rx_room1  = !rx_full || rx_do_pop;
  wire        rx_room2  = (rx_occ_w < 3'(DEPTH - 1)) || (rx_do_pop && (rx_occ_w == 3'(DEPTH - 1)));

  wire        cand_p = status_pending;
  wire        cand_d = rx_data_push;
  wire        cand_s = status_rx_push;

  wire [32:0] ent_p = {1'b1, status_pending_data};
  wire [32:0] ent_d = {1'b0, rx_wdata_data};
  wire [32:0] ent_s = {1'b1, status_rx_wdata};

  wire        first_v  = cand_p | cand_d | cand_s;
  (* keep *) wire [32:0] ent_d_or_s = cand_d ? ent_d : ent_s;
  (* keep *) wire [32:0] first_e    = cand_p ? ent_p : ent_d_or_s;
  wire        second_v = cand_p ? (cand_d | cand_s) : (cand_d & cand_s);
  (* keep *) wire [32:0] second_e   = (cand_p && cand_d) ? ent_d : ent_s;

  wire        rx_w1 = first_v  && rx_room1;
  wire        rx_w2 = second_v && rx_room2;

  wire        p_stays   = cand_p && !rx_w1;
  wire        d_written = cand_d && (cand_p ? rx_w2 : rx_w1);
  wire        s_written = cand_s && !(cand_p && cand_d) && (cand_p ? rx_w2 : (cand_d ? rx_w2 : rx_w1));
  wire        s_pend    = cand_s && !s_written && !p_stays;
  wire        d_drop    = cand_d && !d_written;
  wire        s_drop    = cand_s && !s_written && p_stays;

  wire [32:0] rx_head_33;

  sbb06_fifo #(.DEPTH(DEPTH), .WIDTH(33)) u_rx_fifo (
      .clk       (clk),
      .rst_n     (rst_n),
      .push      (rx_w1),
      .wdata     (first_e),
      .push2     (rx_w2),
      .wdata2    (second_e),
      .pop       (host_rx_pop),
      .rdata     (rx_head_33),
      .empty     (rx_empty),
      .full      (rx_full),
      .occ       (rx_occ_w),
      .overflow  (rx_ovf),          // never fires: pushes are gated by rx_free above
      .underflow (rx_udf_unused)    // host obeys HOST_DREQ (rx_avail); pop on empty is ignored
  );

  assign rx_occ            = rx_occ_w;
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
      if (rx_ovf || d_drop || s_drop) rx_overflow <= 1'b1;

      status_pending <= p_stays || s_pend;
      if (s_pend) status_pending_data <= status_rx_wdata;
    end
  end

`ifdef FORMAL_SBB06
  // --------------------------------------------------------------------------
  // Formal Reference Scoreboard (Wolper data-independence watched-entry proof):
  //   - Proves exact queue occupancy (ref_total), no silent loss (d_drop/s_drop
  //     iff not kept), and data-level FIFO ordering ({rx_head_is_status, rx_head})
  //     for every kept D or S arrival across all three distinct datapath slices
  //     ({is_status, data[8], data[0]}).
  //   - Any kept arrival may be nondeterministically latched into (watch_pos, watch_ent);
  //     watch_pos decrements by 1 on each pop, and whenever watch_pos == 0 the
  //     FIFO head must equal watch_ent.
  // --------------------------------------------------------------------------
  reg [2:0] ref_total;
  reg       watch_v;
  reg [2:0] watch_pos;
  reg [2:0] watch_ent;

  wire [2:0] ref_after_pop = ref_total - {2'b00, rx_do_pop};
  wire       ref_d_keep    = cand_d && (ref_after_pop < 3'(DEPTH));
  wire [2:0] ref_after_d   = ref_after_pop + {2'b00, ref_d_keep};
  wire       ref_s_keep    = cand_s && (ref_after_d < 3'(DEPTH + 1));

  wire [2:0] ref_ent_d = {1'b0, rx_wdata_data[8], rx_wdata_data[0]};
  wire [2:0] ref_ent_s = {1'b1, status_rx_wdata[8], status_rx_wdata[0]};

  wire [2:0] watch_pos_after_pop = watch_pos - {2'b00, rx_do_pop};
  wire       watch_popped        = watch_v && rx_do_pop && (watch_pos == 3'd0);
  wire       watch_stays         = watch_v && !watch_popped;

  wire       pick_d = !watch_stays && ref_d_keep && sync_pins[7];
  wire       pick_s = !watch_stays && !pick_d && ref_s_keep && sync_pins[6];

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ref_total <= 3'd0;
      watch_v   <= 1'b0;
      watch_pos <= 3'd0;
      watch_ent <= 3'd0;
    end else begin
      ref_total <= ref_after_d + {2'b00, ref_s_keep};
      if (pick_d) begin
        watch_v   <= 1'b1;
        watch_pos <= ref_after_pop;
        watch_ent <= ref_ent_d;
      end else if (pick_s) begin
        watch_v   <= 1'b1;
        watch_pos <= ref_after_d;
        watch_ent <= ref_ent_s;
      end else if (watch_popped) begin
        watch_v   <= 1'b0;
      end else if (watch_stays) begin
        watch_pos <= watch_pos_after_pop;
      end
    end
  end

  // Entries are only ever committed in arrival order (P before D before S),
  // every popped word matches its arrival value/tag in exact FIFO order, and
  // any unkept arrival raises d_drop/s_drop and latches rx_overflow.
  always @(posedge clk) if (rst_n) begin
    assert (!(rx_w2 && !rx_w1));
    assert (!(p_stays && (d_written || s_written)));
    assert (!(s_pend && p_stays));
    // FIFO writes == candidates reported committed (none lost without d_drop/s_drop)
    assert (2'(rx_w1) + 2'(rx_w2) == 2'(cand_p && !p_stays) + 2'(d_written) + 2'(s_written));
    // A status is only held while the FIFO is full; with one pop per cycle at
    // most one slot is then free, so P and D are never both written in a cycle.
    assert (!status_pending || rx_occ_w == 3'(DEPTH));
    // Scoreboard invariants: exact count, no silent loss, and data-level head ordering
    assert (ref_total == rx_occ_w + {2'b00, status_pending});
    assert (rx_empty == (ref_total == 3'd0));
    assert (d_written == ref_d_keep);
    assert (d_drop == (cand_d && !ref_d_keep));
    assert ((s_written || s_pend) == ref_s_keep);
    assert (s_drop == (cand_s && !ref_s_keep));
    if (watch_v) begin
      assert (watch_pos < ref_total);
      if (watch_pos == 3'd0) begin
        assert (!rx_empty);
        assert ({rx_head_is_status, rx_head[8], rx_head[0]} == watch_ent);
      end
      if (watch_pos == 3'(DEPTH)) begin
        assert (status_pending);
        assert ({1'b1, status_pending_data[8], status_pending_data[0]} == watch_ent);
      end
    end
  end
`endif

endmodule

`default_nettype wire
