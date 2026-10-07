// ============================================================================
// File: sim/regress/tb_sbb02_golden.sv
// Regression: SBB-02 and the SBB-01 CRC engine against the CAN and USB golden
// vectors (tests/golden_vectors/{can,usb}_golden.json, converted by
// tests/oracles/gen_sbb02_golden.py into sim/regress/sbb02_golden.txt).
//   TX : the unstuffed stream (CAN SOF..CRC, USB SYNC+PID..CRC) runs through
//        sbb02_tx_stuffer + sbb02_line_coder (CAN: NRZ, CAN rule N=5; USB: NRZI,
//        USB rule N=6); the wire must equal the golden wire bits bit for bit.
//   RX : the golden wire bits run through sbb02_rx_decode (NRZI decode +
//        destuff); the decoded stream must equal the unstuffed stream, with no
//        stuff error.
//   CRC: sbb01_galois_crc over the golden CRC slice must give the golden CRC
//        (CAN CRC-15, USB CRC-5 and CRC-16).
//   NEG: one flipped wire bit inside a CAN run must raise the stuff error.
// The streams are driven by a serializer model, so frames of any length are
// covered (the SBB-01 shifter itself holds 32 bits per word).
// Self-checking: prints "REGRESS PASS: tb_sbb02_golden" or "REGRESS FAIL".
// ============================================================================
`timescale 1ns/1ps
module tb_sbb02_golden;
  reg clk = 0; always #5 clk = ~clk;
  reg rst_n = 0;
  localparam P = 4;                       // clocks per bit

  // ---- TX side ---------------------------------------------------------------
  reg  [7:0] mod_cfg = 0, stuff_cfg = 0;
  reg  load = 0, ev_auto = 0, ev_term = 0, next_bit = 1;
  reg  serial = 1, busy = 0;
  wire ev_any = load | ev_auto;
  wire stuff_insert, stuff_bit, prev_stuff, line_out;

  sbb02_tx_stuffer u_st (.clk(clk), .rst_n(rst_n), .csr_stuffer_config(stuff_cfg),
      .ucode_stuff_en(1'b1), .ucode_shift_load(load), .tx_chain_load(1'b0), .tx_chain_xfer(1'b0),
      .tx_ev_auto(ev_auto), .tx_ev_term(ev_term), .tx_next_out(next_bit), .tx_bit(serial),
      .stuff_insert(stuff_insert), .stuff_bit(stuff_bit), .tx_prev_stuff(prev_stuff));
  sbb02_line_coder u_lc (.clk(clk), .rst_n(rst_n), .csr_line_mod_config(mod_cfg),
      .ucode_line_mod_en(1'b1), .ucode_shift_load(load),
      .tx_ev_any(ev_any), .tx_ev_term(ev_term), .tx_next_out(next_bit),
      .tx_serial_out(serial), .tx_frame_busy(busy), .mid_strobe(1'b0),
      .line_coder_out(line_out));
  always @(posedge clk) if (ev_any) begin
    serial <= next_bit;
    busy   <= load ? 1'b1 : (ev_term ? 1'b0 : busy);
  end

  // ---- RX side ---------------------------------------------------------------
  reg  rx_pin = 1, rx_strobe_raw = 0, rx_idle = 1, err_clr = 0;
  wire rx_data, rx_strobe, rx_manch, rx_abort, stuff_err;
  sbb02_rx_decode u_rx (.clk(clk), .rst_n(rst_n), .csr_line_mod_config(mod_cfg),
      .csr_stuffer_config(stuff_cfg), .csr_timer1_reload(16'd8),
      .rx_pin(rx_pin), .rx_strobe_raw(rx_strobe_raw), .rx_idle(rx_idle), .tx_busy(1'b0),
      .err_clr(err_clr), .resync(1'b0), .sof_sync(), .csr_can_ctrl(8'h00), .timer1_cnt(16'h0), .crc_ok(1'b0),
      .can_drive(), .can_crc_reset(), .can_status(), .arb_lost(1'b0), .tx_line(1'b1), .csr_timer_sample_pt(8'd0), .can_arm_sel(), .can_arm_val(), .can_tec(), .can_rec(), .can_busoff(), .csr_sync_ctrl(6'h00), .csr_sync_pat(16'h0000), .sync_hit(), .sync_locked(), .rx_data(rx_data), .rx_strobe(rx_strobe), .rx_manch_mode(rx_manch),
      .rx_abort(rx_abort), .stuff_err(stuff_err));

  // ---- CRC engine ------------------------------------------------------------
  reg  crc_en = 0, crc_reset = 0, crc_din = 0;
  reg  [31:0] crc_poly = 0, crc_seed = 0; reg [7:0] crc_cfg = 0;
  wire [31:0] crc_reg, crc_out; wire crc_valid;
  sbb01_galois_crc u_crc (.clk(clk), .rst_n(rst_n), .crc_en(crc_en), .crc_reset(crc_reset), .app_en(1'b0),
      .data_in(crc_din), .csr_crc_poly(crc_poly), .csr_crc_seed(crc_seed), .csr_crc_expect(32'h0),
      .csr_crc_config(crc_cfg), .crc_reg(crc_reg), .crc_out(crc_out), .crc_valid(crc_valid));

  // ---- vectors ---------------------------------------------------------------
  integer fd, nv, v, i, k, r, errors = 0;
  integer kind, nu, nw, cs, cl, cwid, cpoly, cseed, ccfg, cexp;
  reg ub [0:255]; reg wb [0:255]; reg got [0:511]; integer ng;
  string name;

  task cyc; begin @(posedge clk); #1; end endtask
  task check(input cond, input string msg);
    begin if (!cond) begin errors = errors + 1; $display("  FAIL: %0s", msg); end
          else $display("  ok:   %0s", msg); end
  endtask

  // TX: drive the unstuffed stream, collect one wire sample per bit period
  task run_tx;
    integer idx, guard; reg term;
    begin
      ng = 0;
      @(negedge clk); load = 1; next_bit = ub[0]; idx = 1;
      @(negedge clk); load = 0;
      repeat (P / 2 - 1) @(negedge clk);
      got[ng] = line_out; ng = ng + 1;
      repeat (P - P / 2 - 1) @(negedge clk);
      guard = 0;
      while (busy && guard < 600) begin
        // bit boundary: the stuffer decides from its current state
        #1;
        term = !stuff_insert && (idx >= nu);
        ev_auto = 1; ev_term = term;
        next_bit = stuff_insert ? stuff_bit : (term ? 1'b1 : ub[idx]);
        if (!stuff_insert && !term) idx = idx + 1;
        @(negedge clk); ev_auto = 0; ev_term = 0;
        repeat (P / 2 - 1) @(negedge clk);
        if (!term) begin got[ng] = line_out; ng = ng + 1; end
        repeat (P - P / 2 - 1) @(negedge clk);
        guard = guard + 1;
      end
    end
  endtask

  // RX: drive the wire bits, collect decoded data bits
  task run_rx(input integer flip);
    integer b;
    begin
      ng = 0; rx_idle = 1; rx_pin = 1;
      err_clr = 1; cyc; err_clr = 0; repeat (4) cyc;
      rx_idle = 0;
      for (b = 0; b < nw; b = b + 1) begin
        rx_pin = (b == flip) ? ~wb[b] : wb[b];
        repeat (P / 2) cyc;
        rx_strobe_raw = 1; #1;
        if (rx_strobe) begin got[ng] = rx_data; ng = ng + 1; end
        cyc; rx_strobe_raw = 0;
        repeat (P - P / 2 - 1) cyc;
      end
      rx_idle = 1; rx_pin = 1; repeat (4) cyc;
    end
  endtask

  initial begin
    repeat (3) cyc; rst_n = 1; cyc;
    fd = $fopen("regress/sbb02_golden.txt", "r");
    if (fd == 0) begin $display("REGRESS FAIL: tb_sbb02_golden (cannot open regress/sbb02_golden.txt)"); $finish; end
    r = $fscanf(fd, "%d", nv);
    for (v = 0; v < nv; v = v + 1) begin
      r = $fscanf(fd, "%d %d %d %d %d %d %d %d %d %d", kind, nu, nw, cs, cl, cwid, cpoly, cseed, ccfg, cexp);
      for (i = 0; i < nu; i = i + 1) begin r = $fscanf(fd, "%d", k); ub[i] = k[0]; end
      for (i = 0; i < nw; i = i + 1) begin r = $fscanf(fd, "%d", k); wb[i] = k[0]; end
      name = kind ? "USB" : "CAN";
      $display("[%0s vector %0d] %0d data bits, %0d wire bits", name, v, nu, nw);
      if (kind == 0) begin mod_cfg = 8'h00; stuff_cfg = 8'h15; end   // NRZ, CAN rule, N=5
      else           begin mod_cfg = 8'h01; stuff_cfg = 8'h36; end   // NRZI, USB rule, N=6
      cyc;

      // TX
      run_tx;
      k = 0;
      for (i = 0; i < nw && i < ng; i = i + 1) if (got[i] !== wb[i]) begin
        if (k < 3) $display("    wire bit %0d: got %b, golden %b", i, got[i], wb[i]); k = k + 1; end
      check(ng == nw && k == 0, $sformatf("%0s TX: %0d wire bits, %0d mismatches against the golden wire", name, ng, k));

      // RX
      run_rx(-1);
      k = 0;
      for (i = 0; i < nu && i < ng; i = i + 1) if (got[i] !== ub[i]) k = k + 1;
      check(ng == nu && k == 0 && !stuff_err,
            $sformatf("%0s RX: decoded %0d bits (want %0d), %0d mismatches, stuff_err=%b", name, ng, nu, k, stuff_err));

      // CRC over the golden slice
      crc_poly = cpoly; crc_seed = cseed; crc_cfg = ccfg[7:0];
      @(negedge clk); crc_reset = 1; @(negedge clk); crc_reset = 0;
      for (i = cs; i < cs + cl; i = i + 1) begin crc_din = ub[i]; crc_en = 1; @(negedge clk); end
      crc_en = 0; @(negedge clk);
      check(crc_out == cexp, $sformatf("%0s CRC-%0d: engine 0x%0h, golden 0x%0h", name, cwid, crc_out, cexp));

      // Negative: break the first CAN stuff bit -> six identical bits
      if (kind == 0) begin
        k = -1;
        for (i = 5; i < nw && k < 0; i = i + 1)
          if (wb[i] != wb[i-1] && wb[i-1] == wb[i-2] && wb[i-2] == wb[i-3] &&
              wb[i-3] == wb[i-4] && wb[i-4] == wb[i-5]) k = i;
        if (k >= 0) begin
          run_rx(k);
          check(stuff_err, $sformatf("CAN RX: flipping stuff bit %0d raises the stuff error", k));
        end
      end
    end
    $fclose(fd);
    if (errors == 0) $display("REGRESS PASS: tb_sbb02_golden");
    else             $display("REGRESS FAIL: tb_sbb02_golden (%0d errors)", errors);
    $finish;
  end
  initial begin #20000000; $display("REGRESS FAIL: tb_sbb02_golden (timeout)"); $finish; end
endmodule
