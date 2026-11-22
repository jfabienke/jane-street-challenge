// ============================================================================
// File: sim/regress/tb_sbb06_fifos.sv
// Unit bench for the SBB-06 RX staging path (sbb06_fifos): data pushes,
// Layer 1 status pushes, the one-entry status holding register and host pops.
//
// Checked properties (stated on observable behaviour, not on RTL internals):
//   1. Order and integrity: the popped entries are an in-order subsequence of
//      the arrivals (per cycle: data word first, then status word), with the
//      correct value and status tag.
//   2. No silent loss: every arrival that is never popped has rx_overflow set
//      in the cycle after its arrival (the bench acknowledges the flag every
//      cycle so each flag belongs to one cycle).
//   3. No spurious flag: every flagged cycle lost at least one arrival.
//   4. Drop rule (SBB-06 section 1.2): a data word is lost if and only if
//      there is no free slot once an older pending status is placed; a status
//      word is lost if and only if an older status is still pending and the
//      FIFO has no free slot.
//   5. Everything kept is delivered: after the inputs stop, the FIFO and the
//      holding register drain completely.
// Directed cases (a)-(c) from the revalidation, then 15,000 random cycles in
// three load profiles. Coverage counters for the corner cases must be hit.
// ============================================================================
`timescale 1ns/1ps
`default_nettype none

module tb_sbb06_fifos;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  logic        rx_auto_push = 1'b0, ucode_rx_push = 1'b0, ucode_rx_src_sel = 1'b0;
  logic [31:0] rx_holding_data = 32'h0;
  logic [7:0]  sync_pins = 8'h0;
  logic        status_rx_push = 1'b0;
  logic [31:0] status_rx_wdata = 32'h0;
  logic        host_rx_pop = 1'b0;
  logic        ucode_tx_pop = 1'b0;
  logic        csr_error_clear = 1'b0;

  wire [31:0] rx_head;
  wire        rx_head_is_status, rx_empty, rx_full;
  wire [2:0]  rx_occ;
  wire [31:0] tx_head;
  wire        tx_empty, tx_full;
  wire [2:0]  tx_occ;
  wire        tx_underrun, rx_overflow;

  sbb06_fifos #(.DEPTH(4)) dut (
      .clk              (clk),
      .rst_n            (rst_n),
      .tx_push          (1'b0),
      .tx_wdata         (32'h0),
      .ucode_tx_pop     (ucode_tx_pop),
      .tx_head          (tx_head),
      .tx_empty         (tx_empty),
      .tx_full          (tx_full),
      .tx_occ           (tx_occ),
      .rx_auto_push     (rx_auto_push),
      .ucode_rx_push    (ucode_rx_push),
      .ucode_rx_src_sel (ucode_rx_src_sel),
      .rx_holding_data  (rx_holding_data),
      .sync_pins        (sync_pins),
      .status_rx_push   (status_rx_push),
      .status_rx_wdata  (status_rx_wdata),
      .host_rx_pop      (host_rx_pop),
      .rx_head          (rx_head),
      .rx_head_is_status(rx_head_is_status),
      .rx_empty         (rx_empty),
      .rx_full          (rx_full),
      .rx_occ           (rx_occ),
      .csr_error_clear  (csr_error_clear),
      .tx_underrun      (tx_underrun),
      .rx_overflow      (rx_overflow)
  );

  localparam int MAXA = 40000;
  localparam int MAXC = 40000;

  logic [31:0] arr_val    [MAXA];
  bit          arr_stat   [MAXA];
  int          arr_cyc    [MAXA];
  int          arr_room   [MAXA];
  bit          arr_pend   [MAXA];
  bit          arr_popped [MAXA];
  bit          flagged    [MAXC];
  int          lost_in    [MAXC];

  int n_arr = 0, last_pop = -1, cyc = 0, errors = 0;
  int cov_pd = 0, cov_pds = 0, cov_sdrop = 0, cov_sdrain = 0, cov_ddrop_p = 0, cov_ds2 = 0;

  function automatic logic [31:0] data_val(int id, int kind);
    data_val = (kind == 2) ? {24'h0, 8'(id)} : (32'hA000_0000 | 32'(id));
  endfunction

  function automatic logic [31:0] stat_val(int id);
    stat_val = 32'h5000_0000 | 32'(id);
  endfunction

  // One clock cycle. d: data push (kind 0 = deserializer auto push,
  // 1 = microcode push of the holding register, 2 = microcode pin capture),
  // s: status push, pop: host pop.
  task automatic step(input bit d, input int kind, input bit s, input bit pop);
    int  room, j, match_idx, d_id, s_id;
    bit  pend, dopop, found;
    d_id = n_arr;
    s_id = n_arr + (d ? 1 : 0);
    rx_auto_push     = d && (kind == 0);
    ucode_rx_push    = d && (kind != 0);
    ucode_rx_src_sel = d && (kind == 2);
    rx_holding_data  = data_val(d_id, 0);
    sync_pins        = 8'(d_id);
    status_rx_push   = s;
    status_rx_wdata  = stat_val(s_id);
    host_rx_pop      = pop;
    #1;
    pend  = dut.status_pending;
    dopop = pop && !rx_empty;
    room  = 4 - int'(rx_occ) + int'(dopop);
    if (rx_occ > 3'd4) begin
      $display("FAIL tb_sbb06_fifos: cycle %0d occupancy %0d > 4", cyc, rx_occ);
      errors++;
    end

    // Property 1: the head popped this cycle is the next kept arrival.
    if (dopop) begin
      found = 1'b0;
      match_idx = -1;
      for (j = last_pop + 1; j < n_arr; j++)
        if (!found && arr_val[j] === rx_head && arr_stat[j] === rx_head_is_status) begin
          found = 1'b1;
          match_idx = j;
        end
      if (!found) begin
        $display("FAIL tb_sbb06_fifos: cycle %0d popped %08h (status=%b), not an in-order arrival after id %0d",
                 cyc, rx_head, rx_head_is_status, last_pop);
        errors++;
      end else begin
        arr_popped[match_idx] = 1'b1;
        last_pop = match_idx;
      end
    end

    if (pend && d)              cov_pd++;
    if (pend && d && s)         cov_pds++;
    if (pend && s && room == 0) cov_sdrop++;     // case (a): second status while one is blocked
    if (pend && s && room >= 1) cov_sdrain++;    // case (b): new status in the drain cycle
    if (pend && d && room == 1) cov_ddrop_p++;   // case (c): data arrives behind a pending status
    if (!pend && d && s && room >= 2) cov_ds2++; // same-cycle data + status, both stored

    if (d) begin
      arr_val[n_arr] = data_val(d_id, kind); arr_stat[n_arr] = 1'b0; arr_cyc[n_arr] = cyc;
      arr_room[n_arr] = room; arr_pend[n_arr] = pend; n_arr++;
    end
    if (s) begin
      arr_val[n_arr] = stat_val(s_id); arr_stat[n_arr] = 1'b1; arr_cyc[n_arr] = cyc;
      arr_room[n_arr] = room; arr_pend[n_arr] = pend; n_arr++;
    end

    @(posedge clk); #1;
    flagged[cyc]    = rx_overflow;
    csr_error_clear = rx_overflow;    // acknowledge: a later flag belongs to a later cycle
    cyc++;
  endtask

  task automatic idle(input int n);
    repeat (n) step(1'b0, 0, 1'b0, 1'b0);
  endtask

  task automatic drain();
    int k;
    for (k = 0; k < 64 && !(rx_empty && !dut.status_pending); k++) step(1'b0, 0, 1'b0, 1'b1);
    step(1'b0, 0, 1'b0, 1'b0);
    if (!rx_empty || dut.status_pending) begin
      $display("FAIL tb_sbb06_fifos: cycle %0d drain incomplete (empty=%b pending=%b)", cyc, rx_empty, dut.status_pending);
      errors++;
    end
  endtask

  // Count arrivals [from, n_arr) that were kept / lost.
  task automatic tally(input int from, output int kept, output int lost);
    kept = 0; lost = 0;
    for (int i = from; i < n_arr; i++) if (arr_popped[i]) kept++; else lost++;
  endtask

  task automatic expect_tally(input string name, input int from, input int want_kept, input int want_lost);
    int k, l;
    tally(from, k, l);
    if (k != want_kept || l != want_lost) begin
      $display("FAIL tb_sbb06_fifos: %s: kept %0d lost %0d (want %0d / %0d)", name, k, l, want_kept, want_lost);
      errors++;
    end else
      $display("      %s: kept %0d, lost %0d (flagged), order checked", name, k, l);
  endtask

  initial begin
    int base, i, c;
    int p_d, p_s, p_pop;
    int seed;
    seed = 32'h5BB0_6F1F;
    void'($urandom(seed));

    repeat (3) @(posedge clk);
    #1 rst_n = 1'b1;
    @(posedge clk); #1;

    $display("\n[tb_sbb06_fifos] Directed corner cases");

    // (a) Second status push while one is pending and the FIFO stays full.
    base = n_arr;
    for (i = 0; i < 4; i++) step(1'b1, 0, 1'b0, 1'b0);
    step(1'b0, 0, 1'b1, 1'b0);              // S1 -> holding register
    step(1'b0, 0, 1'b1, 1'b0);              // S2: no room, S1 still pending -> lost, flagged
    drain();
    expect_tally("(a) status while pending, FIFO full", base, 5, 1);

    // (b) New status push in the cycle the pending status drains.
    base = n_arr;
    for (i = 0; i < 4; i++) step(1'b1, 0, 1'b0, 1'b0);
    step(1'b0, 0, 1'b1, 1'b0);              // S1 -> holding register
    step(1'b0, 0, 1'b1, 1'b1);              // pop frees one slot: S1 stored, S2 -> holding
    drain();
    expect_tally("(b) status in the drain cycle", base, 6, 0);

    // (c) Data word arrives behind a pending status with one free slot.
    base = n_arr;
    for (i = 0; i < 4; i++) step(1'b1, 0, 1'b0, 1'b0);
    step(1'b0, 0, 1'b1, 1'b0);              // S1 -> holding register
    step(1'b1, 1, 1'b0, 1'b1);              // pop: S1 takes the slot, D is lost (flagged), never ahead of S1
    drain();
    expect_tally("(c) data behind a pending status", base, 5, 1);

    // (c') The same with two free slots: S1 then D, both kept, in order.
    base = n_arr;
    for (i = 0; i < 4; i++) step(1'b1, 0, 1'b0, 1'b0);
    step(1'b0, 0, 1'b1, 1'b0);              // S1 -> holding register
    step(1'b0, 0, 1'b0, 1'b1);              // pop: S1 stored (FIFO full again)
    step(1'b0, 0, 1'b0, 1'b1);              // pop: one slot free
    step(1'b0, 0, 1'b1, 1'b0);              // S2 -> FIFO (room 1)
    step(1'b0, 0, 1'b0, 1'b1);              // pop
    step(1'b0, 0, 1'b0, 1'b1);              // pop: two free
    step(1'b1, 2, 1'b1, 1'b0);              // D (pin capture) + S3 in one cycle: both stored
    drain();
    expect_tally("(c') data + status, two free slots", base, 8, 0);

    // Same-cycle data + status with room: stored together, no holding.
    base = n_arr;
    step(1'b1, 0, 1'b1, 1'b0);
    if (dut.status_pending || rx_occ != 3'd2) begin
      $display("FAIL tb_sbb06_fifos: same-cycle D+S: pending=%b occ=%0d (want 0 / 2)", dut.status_pending, rx_occ);
      errors++;
    end
    drain();
    expect_tally("same-cycle data + status, empty FIFO", base, 2, 0);

    $display("\n[tb_sbb06_fifos] Random traffic (3 x 5000 cycles)");
    for (int ph = 0; ph < 3; ph++) begin
      case (ph)
        0: begin p_d = 50; p_s = 30; p_pop = 20; end   // overloaded: frequent drops
        1: begin p_d = 30; p_s = 20; p_pop = 55; end   // host keeps up
        default: begin p_d = 60; p_s = 60; p_pop = 60; end
      endcase
      for (c = 0; c < 5000; c++)
        step(($urandom % 100) < p_d, $urandom % 3, ($urandom % 100) < p_s, ($urandom % 100) < p_pop);
      drain();
    end
    idle(2);

    // Properties 2-4 over every arrival.
    for (c = 0; c < cyc; c++) lost_in[c] = 0;
    for (i = 0; i < n_arr; i++) begin
      bit d_room_ok, s_room_ok;
      d_room_ok = (arr_room[i] - int'(arr_pend[i])) >= 1;
      s_room_ok = !(arr_pend[i] && arr_room[i] == 0);
      if (!arr_popped[i]) begin
        lost_in[arr_cyc[i]]++;
        if (!flagged[arr_cyc[i]]) begin
          $display("FAIL tb_sbb06_fifos: silent loss of id %0d (%s, cycle %0d)", i, arr_stat[i] ? "status" : "data", arr_cyc[i]);
          errors++;
        end
        if ((!arr_stat[i] && d_room_ok) || (arr_stat[i] && s_room_ok)) begin
          $display("FAIL tb_sbb06_fifos: id %0d (%s, cycle %0d) lost although room=%0d pending=%b",
                   i, arr_stat[i] ? "status" : "data", arr_cyc[i], arr_room[i], arr_pend[i]);
          errors++;
        end
      end else if ((!arr_stat[i] && !d_room_ok) || (arr_stat[i] && !s_room_ok)) begin
        $display("FAIL tb_sbb06_fifos: id %0d (%s, cycle %0d) kept although room=%0d pending=%b",
                 i, arr_stat[i] ? "status" : "data", arr_cyc[i], arr_room[i], arr_pend[i]);
        errors++;
      end
    end
    for (c = 0; c < cyc; c++)
      if (flagged[c] && lost_in[c] == 0) begin
        $display("FAIL tb_sbb06_fifos: rx_overflow after cycle %0d without a lost entry", c);
        errors++;
      end

    begin
      int k, l;
      tally(0, k, l);
      $display("      %0d arrivals over %0d cycles: %0d delivered in order, %0d lost and flagged", n_arr, cyc, k, l);
    end
    $display("      coverage: P+D %0d, P+D+S %0d, S lost behind P %0d, S in drain cycle %0d, D behind P (1 slot) %0d, D+S stored together %0d",
             cov_pd, cov_pds, cov_sdrop, cov_sdrain, cov_ddrop_p, cov_ds2);
    if (cov_pd == 0 || cov_pds == 0 || cov_sdrop == 0 || cov_sdrain == 0 || cov_ddrop_p == 0 || cov_ds2 == 0) begin
      $display("FAIL tb_sbb06_fifos: a corner case was not exercised");
      errors++;
    end

    // Directed check: TX underrun latches on empty pop and clears on csr_error_clear
    @(negedge clk);
    ucode_tx_pop = 1'b1;
    @(posedge clk); #1;
    ucode_tx_pop = 1'b0;
    @(posedge clk); #1;
    if (tx_underrun !== 1'b1) begin
      $display("FAIL tb_sbb06_fifos: tx_underrun did not latch on empty TX pop");
      errors++;
    end
    @(negedge clk);
    csr_error_clear = 1'b1;
    @(posedge clk); #1;
    csr_error_clear = 1'b0;
    if (tx_underrun !== 1'b0) begin
      $display("FAIL tb_sbb06_fifos: tx_underrun did not clear on csr_error_clear");
      errors++;
    end

    if (errors == 0) $display("REGRESS PASS: tb_sbb06_fifos");
    else             $display("FAIL tb_sbb06_fifos: %0d errors", errors);
    $finish;
  end

endmodule

`default_nettype wire
