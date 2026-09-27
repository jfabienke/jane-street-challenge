// ============================================================================
// tb_tla_replay.sv - replays the TLC verdicts of formal/tla on the RTL
//
// Drives tt_um_proto_emu (proto_core + functional SRAM model) through the TT
// pins with a cycle-exact host-bus BFM, the same host the TLA+ models use.
//   A   SBB07Irq NoSilentLoss: read IRQ_STATUS -> new event -> W1C
//   A2  a W1C of an event the host has seen still clears it
//   B   SBB07TxStream NoOverflow: DREQ-paced stream into a halted core,
//       host latency D = 1..3, eight beat shapes
//   C   SBB07TxStream InOrder/AllDelivered: 6 words, core draining every
//       7 / 45 / 120 clk (the TX pop forced, standing in for the serializer)
//   D   SBB07RxStream InOrderRx (Refresh): RX frames arrive while one
//       CMD_RX_FIFO read is open and the FIFO keeps running empty
//   E   SBB07RxStream NoUnderflow (Reserve): DREQ-paced RX read of more
//       words than were received must stop exactly at the last one
// Default expectations are the current RTL (F1/F2, SBB-06 depth-4 FIFOs,
// model G3 / Reserve / Refresh); compile with -DPRE_F1_F2 for RTL up to
// c403138 (model G2, Reserve = FALSE, 1-word TX holding register, no RX
// FIFO: tests D and E are skipped).
// Run: formal/tla/rtl_replay/run_replay.sh [pre <src dir>]
// ============================================================================
`timescale 1ns/1ps
module tb_tla_replay;
  reg clk = 0; always #10 clk = ~clk;          // 50 MHz
  reg rst_n = 0, ena = 1;
  reg  [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;

  tt_um_proto_emu dut(.ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in), .uio_out(uio_out),
                      .uio_oe(uio_oe), .ena(ena), .clk(clk), .rst_n(rst_n));

  integer Th = 4, Tl = 4;

  // Host-side synchronizer on HOST_DREQ (uo_out[6]).  D = clk edges from
  // the host's first sample of the pad to the edge after which it raises
  // the strobe; this is the model's HostSync.
  //   D = 1: 2-FF synchronizer read combinationally into the strobe decision
  //   D = 2: 2-FF synchronizer feeding a registered decision (typical PIO)
  //   D = 3: one more pipeline stage (e.g. a PIO wait + jmp)
  reg [3:0] dsync = 0;
  always @(posedge clk) dsync <= {dsync[2:0], uo_out[6]};
  integer D = 2;
  wire host_sees_dreq = dsync[D];

  // All host actions happen 1 ns after a clk edge; a beat is exactly Th
  // cycles high and Tl cycles low, as in the TLA+ host.
  task tick; begin @(posedge clk); #1; end endtask

  task beat(input c, input [5:0] p); integer i; begin
    ui_in = {1'b1, c, p};
    for (i = 0; i < Th; i = i + 1) tick;
    ui_in[7] = 1'b0;
    for (i = 0; i < Tl; i = i + 1) tick;
  end endtask

  task read_beat(input [5:0] p, output [5:0] got); integer i; begin
    ui_in = {1'b1, 1'b0, p};
    for (i = 0; i < Th; i = i + 1) tick;
    got = uo_out[5:0];                          // sample just before de-asserting strobe
    ui_in[7] = 1'b0;
    for (i = 0; i < Tl; i = i + 1) tick;
  end endtask

  task csr_write(input [7:0] a, input [7:0] v); begin
    beat(1, 6'b0_00000); beat(1, {2'b00, a[3:0]}); beat(1, {2'b01, a[7:4]});
    beat(0, {2'b00, v[3:0]}); beat(0, {2'b01, v[7:4]});
    repeat (8) tick;
  end endtask

  task csr_read(input [7:0] a, output [7:0] v); reg [5:0] lo, hi; begin
    beat(1, 6'b1_00000); beat(1, {2'b00, a[3:0]}); beat(1, {2'b01, a[7:4]});
    read_beat(6'b00_0000, lo); read_beat(6'b01_0000, hi);
    v = {hi[3:0], lo[3:0]};
    repeat (8) tick;
  end endtask

  task ucode_irq_pulse; begin
    force dut.u_core.u_sbb07.ucode_irq_assert = 1'b1; tick;
    force dut.u_core.u_sbb07.ucode_irq_assert = 1'b0; tick;
  end endtask

  task do_reset; begin
    rst_n = 0; ui_in = 0; force dut.u_core.u_sbb07.ucode_irq_assert = 1'b0;
    repeat (10) tick; rst_n = 1; repeat (10) tick;
  end endtask

  // ---- TX FIFO hierarchy: 1-word holding register up to c403138, SBB-06 after
`ifdef PRE_F1_F2
  localparam integer TXDEPTH = 1;
  `define TX_POP   dut.u_core.tx_taken
  `define TX_VALID dut.u_core.tx_holding_valid
  `define TX_HEAD  dut.u_core.tx_holding_reg
  wire tx_dropped = dut.u_core.tx_fifo_push && dut.u_core.tx_holding_valid && !dut.u_core.tx_taken;
`else
  localparam integer TXDEPTH = 4;
  `define TX_POP   dut.u_core.u_sbb06.ucode_tx_pop
  `define TX_VALID !dut.u_core.u_sbb06.tx_empty
  `define TX_HEAD  dut.u_core.u_sbb06.tx_head
  wire tx_dropped = dut.u_core.u_sbb06.u_tx_fifo.overflow;   // registered: a word was dropped
`endif

  // ---- B/C: overflow monitor
  integer overflows = 0;
  always @(posedge clk)
    if (rst_n && tx_dropped) overflows = overflows + 1;

  // ---- C: pop the TX FIFO every P cycles (stands in for the serializer's
  // SHIFT_LOAD | TX_FIFO_POP), record every word taken, in order
  integer P = 0, dcnt = 0, ndeliv = 0;
  reg [31:0] deliv [0:15];
  // Icarus evaluates a force RHS once, so the force is re-issued every cycle.
  initial force `TX_POP = 1'b0;
  always @(posedge clk) begin
    if (rst_n && P != 0 && `TX_POP && `TX_VALID) begin
      deliv[ndeliv] = `TX_HEAD; ndeliv = ndeliv + 1;
    end
    #1;
    dcnt = (P == 0) ? 0 : (dcnt + 1) % P;
    force `TX_POP = (P != 0) && (dcnt == 0);
  end

  task tx_stream(input integer words, output integer sent); integer w, n, waitc; begin
    sent = 0;
    beat(1, 6'b0_00010);                       // CMD_TX_FIFO header
    for (w = 1; w <= words; w = w + 1) begin
      waitc = 0;                               // host decides at this edge, TLA+ HostSeen
      while (!host_sees_dreq && waitc < 400) begin tick; waitc = waitc + 1; end
      if (!host_sees_dreq) begin
        w = words + 1;
      end else begin
        for (n = 0; n < 8; n = n + 1) beat(0, {1'b0, n[0], w[3:0]});
        sent = sent + 1;
      end
    end
    repeat (100) tick;
  end endtask

  function automatic integer in_order(input integer nwords); integer i; begin
    in_order = (ndeliv == nwords);
    for (i = 0; i < ndeliv; i = i + 1)
      if (deliv[i] != {8{i[3:0] + 4'd1}}) in_order = 0;
  end endfunction

  // ---- D/E: RX frames injected at the deserializer's FIFO port, host reads
`ifndef PRE_F1_F2
  initial begin
    force dut.u_core.u_sbb06.rx_auto_push = 1'b0;
    force dut.u_core.u_sbb06.rx_holding_data = 32'h0;
  end
  task rx_frame(input [31:0] w); begin
    force dut.u_core.u_sbb06.rx_holding_data = w;
    force dut.u_core.u_sbb06.rx_auto_push = 1'b1; tick;
    force dut.u_core.u_sbb06.rx_auto_push = 1'b0;
  end endtask
`endif

  reg [31:0] rxw [0:7];
  integer rx_tagerr = 0;
  task rx_read(input integer max_words, output integer got); integer w, n, waitc; reg [5:0] nib; begin
    got = 0;
    beat(1, 6'b0_00011);                       // CMD_RX_FIFO header
    for (w = 0; w < max_words; w = w + 1) begin
      waitc = 0;
      while (!host_sees_dreq && waitc < 400) begin tick; waitc = waitc + 1; end
      if (!host_sees_dreq) begin
        w = max_words;
      end else begin
        for (n = 0; n < 8; n = n + 1) begin
          read_beat(6'b00_0000, nib);
          if (nib[5:4] != {1'b0, n[0]}) rx_tagerr = rx_tagerr + 1;
          rxw[w][n*4 +: 4] = nib[3:0];
        end
        got = got + 1;
      end
    end
    repeat (20) tick;
  end endtask

  // Word patterns differ in every nibble between words and between test
  // iterations, so a stale FIFO entry can never pass for the expected word.
  integer iter = 0;
  function automatic [31:0] rx_pat(input integer i);
    rx_pat = 32'h9E3C_5A17 ^ (32'h1111_1111 * (i + 1)) ^ (32'h2468_ACE1 * (iter + 1));
  endfunction

  // Expected verdicts: current RTL = model G3 / Reserve / Refresh; with
  // -DPRE_F1_F2, RTL up to c403138 = model G2 / Reserve = FALSE.
`ifndef PRE_F1_F2
  function automatic integer tlc_overflow(input integer th, tl, d); tlc_overflow = 0; endfunction
  localparam integer TLC_IRQ_LOSS = 0;
`else
  function automatic integer tlc_overflow(input integer th, tl, d); tlc_overflow = (th + tl < 7 + d); endfunction
  localparam integer TLC_IRQ_LOSS = 1;
`endif

  integer TH [0:7]; integer TL [0:7];
  initial begin
    TH[0]=2; TL[0]=2;  TH[1]=3; TL[1]=3;  TH[2]=4; TL[2]=4;  TH[3]=4; TL[3]=5;
    TH[4]=5; TL[4]=4;  TH[5]=3; TL[5]=6;  TH[6]=5; TL[6]=5;  TH[7]=6; TL[7]=6;
  end

  reg [7:0] v, v2, v3; integer sent, got, k, p, i, ok, lost, fails = 0, checks = 0;
  initial begin
    // ------------------------------------------------------------------ A
    $display("A: IRQ event between the host's read and its W1C");
    do_reset;
    csr_write(8'h04, 8'h10);                    // IRQ_MASK: ucode IRQ (bit 4) only
    csr_write(8'h05, 8'hFF);                    // clear power-up flags
    ucode_irq_pulse;                            // event 1
    repeat (4) tick;
    csr_read(8'h05, v);                         // ISR reads status
    $display("    ISR read IRQ_STATUS = %02h, IRQ_LINE = %0d", v, uo_out[7]);
    ucode_irq_pulse;                            // event 2, before the write-back
    csr_write(8'h05, v & 8'h10);                // W1C what was read
    csr_read(8'h05, v2);
    $display("    after W1C: IRQ_STATUS = %02h, IRQ_LINE = %0d", v2, uo_out[7]);
    lost = (!v2[4] && !uo_out[7]);
    $display("    event 2 %s; TLC predicts %s -> %s", lost ? "LOST (cleared unseen)" : "kept (line still high)",
             TLC_IRQ_LOSS ? "loss" : "no loss ", (lost == TLC_IRQ_LOSS) ? "match" : "MISMATCH");
    checks = checks + 1; if (lost != TLC_IRQ_LOSS) fails = fails + 1;
    // A2: an event the host has seen is still cleared by W1C (both RTLs)
    csr_write(8'h05, v2 & 8'h10);
    csr_read(8'h05, v3);
    $display("A2: W1C of a seen event: IRQ_STATUS %02h -> %02h, IRQ_LINE = %0d -> %s", v2, v3, uo_out[7],
             (!v3[4] && !uo_out[7]) ? "cleared, ok" : "NOT CLEARED");
    checks = checks + 1; if (v3[4] || uo_out[7]) fails = fails + 1;

    // ------------------------------------------------------------------ B
    $display("B: DREQ-paced TX stream of %0d words, TX FIFO never drains (depth %0d, wm 00)", TXDEPTH + 1, TXDEPTH);
`ifndef PRE_F1_F2
    $display("   TLC (SBB07TxStream, Reserve = TRUE) predicts no overflow for any Th, Tl, HostSync");
`else
    $display("   TLC (SBB07TxStream, HostSync = D) predicts overflow iff Th+Tl < 7+D");
`endif
    P = 0;
    for (D = 1; D <= 3; D = D + 1)
      for (k = 0; k < 8; k = k + 1) begin
        Th = TH[k]; Tl = TL[k];
        do_reset;
        csr_write(8'h02, 8'h01);                // DMA_CTRL: enable, dir TX, wm 00
        overflows = 0; tx_stream(TXDEPTH + 1, sent);
        ok = ((overflows != 0) == tlc_overflow(Th, Tl, D)) && (tlc_overflow(Th, Tl, D) || sent == TXDEPTH);
        $display("    D=%0d beat %0d+%0d: words pushed %0d, overflows %0d; TLC: %s -> %s",
                 D, Th, Tl, sent, overflows, tlc_overflow(Th, Tl, D) ? "overflow" : "safe    ",
                 ok ? "match" : "MISMATCH");
        checks = checks + 1;
        if (!ok) fails = fails + 1;
      end

    // ------------------------------------------------------------------ C
    $display("C: 6-word DREQ-paced stream with the core draining every P cycles");
    $display("   TLC InOrder/AllDelivered: every word delivered once, in order, iff no overflow");
    for (D = 1; D <= 3; D = D + 2)
      for (k = 1; k < 8; k = k + 3)
        for (p = 0; p < 3; p = p + 1) begin
          Th = TH[k]; Tl = TL[k];
          do_reset;
          csr_write(8'h02, 8'h01);
          overflows = 0; ndeliv = 0; dcnt = 0;
          P = (p == 0) ? 7 : (p == 1) ? 45 : 120;
          tx_stream(6, sent);
          repeat (4 * P) tick;
          P = 0;
          $display("    D=%0d beat %0d+%0d drain/%0d: sent %0d, delivered %0d, overflows %0d, %s; TLC: %s -> %s",
                   D, Th, Tl, (p == 0) ? 7 : (p == 1) ? 45 : 120, sent, ndeliv, overflows,
                   in_order(6) ? "in order" : "LOST/REORDERED",
                   tlc_overflow(Th, Tl, D) ? "may lose" : "in order",
                   (in_order(6) || tlc_overflow(Th, Tl, D)) && (overflows == 0 || tlc_overflow(Th, Tl, D))
                     ? "match" : "MISMATCH");
          checks = checks + 1;
          if (!((in_order(6) || tlc_overflow(Th, Tl, D)) && (overflows == 0 || tlc_overflow(Th, Tl, D))))
            fails = fails + 1;
        end

`ifndef PRE_F1_F2
    // ------------------------------------------------------------------ D
    $display("D: RX frames arrive while one CMD_RX_FIFO read is open (FIFO runs empty between words)");
    $display("   TLC (SBB07RxStream, Reserve, Refresh) predicts every word intact and in order");
    for (D = 1; D <= 3; D = D + 1)
      for (k = 1; k < 8; k = k + 2) begin
        Th = TH[k]; Tl = TL[k];
        do_reset; iter = iter + 1;
        csr_write(8'h02, 8'h03);                // DMA_CTRL: enable, dir RX, wm 00
        rx_tagerr = 0;
        fork
          rx_read(3, got);
          begin
            repeat (30) tick;  rx_frame(rx_pat(0));
            repeat (95) tick;  rx_frame(rx_pat(1));
            repeat (160) tick; rx_frame(rx_pat(2));
          end
        join
        ok = (got == 3) && (rx_tagerr == 0);
        for (i = 0; i < 3; i = i + 1) if (rxw[i] !== rx_pat(i)) ok = 0;
        $display("    D=%0d beat %0d+%0d: read %0d words %08h %08h %08h, tag errors %0d; TLC: intact -> %s",
                 D, Th, Tl, got, rxw[0], rxw[1], rxw[2], rx_tagerr, ok ? "match" : "MISMATCH");
        checks = checks + 1; if (!ok) fails = fails + 1;
      end

    // ------------------------------------------------------------------ E
    $display("E: 2 RX frames queued, DREQ-paced host asks for 4 words");
    $display("   TLC (SBB07RxStream NoUnderflow, Reserve) predicts it reads exactly 2");
    for (D = 1; D <= 3; D = D + 1)
      for (k = 1; k < 8; k = k + 2) begin
        Th = TH[k]; Tl = TL[k];
        do_reset; iter = iter + 1;
        csr_write(8'h02, 8'h03);
        rx_frame(rx_pat(4)); repeat (3) tick; rx_frame(rx_pat(5)); repeat (10) tick;
        rx_tagerr = 0;
        rx_read(4, got);
        ok = (got == 2) && (rx_tagerr == 0) && (rxw[0] === rx_pat(4)) && (rxw[1] === rx_pat(5));
        $display("    D=%0d beat %0d+%0d: read %0d words (%08h %08h); TLC: exactly 2 -> %s",
                 D, Th, Tl, got, rxw[0], rxw[1], ok ? "match" : "MISMATCH");
        checks = checks + 1; if (!ok) fails = fails + 1;
      end
`endif

    if (fails == 0) $display("RESULT: %0d/%0d checks match the TLC predictions", checks, checks);
    else            $display("RESULT: %0d of %0d checks MISMATCH", fails, checks);
    $finish;
  end
endmodule
