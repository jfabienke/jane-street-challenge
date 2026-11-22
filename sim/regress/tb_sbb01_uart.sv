// ============================================================================
// File: sim/regress/tb_sbb01_uart.sv
// Regression: SBB-01 UART TX/RX framing, idle level, alignment for arbitrary
//             frame formats, framing error + clear, and USB CRC-5 token check.
// Self-checking: prints "REGRESS PASS" or "REGRESS FAIL" and exits.
// Runs under Icarus (iverilog -g2012) or Verilator (--binary --timing).
// ============================================================================
`timescale 1ns/1ps
module tb_sbb01_uart;
  reg clk = 0; always #10 clk = ~clk;
  reg rst_n = 0;
  reg shift_dir=0, shift_en=0, shift_load=0, crc_en=0, crc_reset=0, rx_fifo_push=0, errclr=0;
  reg [4:0] shift_amt=0;
  reg timer0_strobe=0, timer1_strobe=0;
  reg [7:0] uio_in = 8'hFF;
  reg [31:0] tx_fifo_head = 0;
  reg [7:0] poly0=0,poly1=0,poly2=0,poly3=0,cfg=0,seed0=0,seed1=0,seed2=0,seed3=0,exp0=0,exp1=0,exp2=0,exp3=0;
  reg [4:0] tx_len=10, rx_len=10;
  reg [7:0] txc=8'h01, rxc=8'h00, hlo=0, hhi=0, hcfg=0;
  reg [2:0] clkpin=0, dpin=1; reg clkedge=0;
  wire tx_out, tx_busy, tx_done, rx_done, crc_valid, hft, ovr, ferr, arm_h, arm_f, abort, push_req;
  wire [31:0] rx_hold, crc_out;

  // SBB-02 is not part of this bench: pass-through RX path, no TX stuffing
  wire rxp, rxs;
  sbb01_shift dut(.clk(clk),.rst_n(rst_n),.shift_dir(shift_dir),.shift_en(shift_en),.shift_amt(shift_amt),
    .shift_load(shift_load),.crc_en(crc_en),.crc_reset(crc_reset),.sync_crc_reset(1'b0),.rx_fifo_push_ucode(rx_fifo_push),
    .timer0_strobe(timer0_strobe),.timer1_strobe(timer1_strobe),.sync_uio_in(uio_in),
    .timer1_arm_half_bit(arm_h),.timer1_arm_full_bit(arm_f),.timer1_abort_halt(abort),
    .tx_fifo_head(tx_fifo_head),.rx_holding_data(rx_hold),.rx_fifo_push_req(push_req),.rx_auto_push(),
    .csr_crc_poly_b0(poly0),.csr_crc_poly_b1(poly1),.csr_crc_poly_b2(poly2),.csr_crc_poly_b3(poly3),
    .csr_crc_config(cfg),.csr_crc_seed_b0(seed0),.csr_crc_seed_b1(seed1),.csr_crc_seed_b2(seed2),.csr_crc_seed_b3(seed3),
    .csr_crc_expect_b0(exp0),.csr_crc_expect_b1(exp1),.csr_crc_expect_b2(exp2),.csr_crc_expect_b3(exp3),
    .csr_tx_frame_len(tx_len),.csr_rx_frame_len(rx_len),.csr_tx_shifter_ctrl(txc),.csr_rx_shifter_ctrl(rxc),
    .csr_shift_clk_pin(clkpin),.csr_shift_clk_edge(clkedge),.csr_deser_in_pin(dpin),.csr_error_clear(errclr),
    .csr_hft_hash_lo(hlo),.csr_hft_hash_hi(hhi),.csr_hft_cfg(hcfg),
    .arb_lost(1'b0),.tx_fifo_empty(1'b1),.tx_crc_chain_req(1'b0),.tx_tail_chain_req(1'b0),.tx_chain_len(5'd0),.auto_tx_pop(),
    .tx_serial_out(tx_out),.tx_frame_busy(tx_busy),.tx_frame_done(tx_done),.tx_last_bit(),.rx_frame_done(rx_done),
    .crc_valid(crc_valid),.hft_symbol_match(hft),.rx_overrun(ovr),.rx_framing_err(ferr),.rx_last_bit_cnt(),.crc_out(crc_out),
    .stuff_insert(1'b0),.stuff_bit(1'b0),.tx_prev_stuff(1'b0),.tx_ev_any(),.tx_ev_auto(),.tx_ev_term(),.tx_next_out(),.tx_next_auto(),
    .tx_frame_start(),.tx_chain_load(),.tx_chain_xfer(),.tx_hold_full(),
    .rx_data_in(rxp),.rx_strobe_in(rxs),.rx_manch_mode(1'b0),.rx_stream(1'b0),.rx_abort(1'b0),.rx_pin_raw(rxp),.rx_strobe_raw(rxs),.rx_idle());

  integer errors = 0;
  task check(input cond, input string msg);
    begin if (!cond) begin errors = errors + 1; $display("  FAIL: %0s", msg); end
          else $display("  ok:   %0s", msg); end
  endtask
  task cyc; begin @(posedge clk); #1; end endtask
  task strobe0; begin timer0_strobe = 1; cyc; timer0_strobe = 0; end endtask
  task strobe1; begin timer1_strobe = 1; cyc; timer1_strobe = 0; end endtask
  task push; begin rx_fifo_push = 1; cyc; rx_fifo_push = 0; end endtask

  // Drive one UART frame into uio[1]: frame[0] is the start bit (0), frame[nbits-1] the last stop bit.
  task uart_rx(input integer nbits, input [15:0] frame);
    integer i; begin
      uio_in[1] = 1; cyc;
      uio_in[1] = 0; cyc;           // falling edge -> half-bit arm
      strobe1;                      // mid start-bit check
      for (i = 1; i < nbits; i = i + 1) begin uio_in[1] = frame[i]; strobe1; end
      uio_in[1] = 1; cyc;
    end
  endtask

  integer i; reg [9:0] wire_bits;
  initial begin
    repeat (3) cyc; rst_n = 1; cyc;

    // ---------------- TX 8N1 0xA5 ----------------
    $display("[TX] 8N1 frame 0xA5, Timer0-clocked, LSB first");
    tx_fifo_head = {22'd0, 1'b1, 8'hA5, 1'b0}; txc = 8'h01; tx_len = 10;
    shift_load = 1; cyc; shift_load = 0;
    for (i = 0; i < 10; i = i + 1) begin wire_bits[i] = tx_out; strobe0; end
    check(wire_bits == {1'b1, 8'hA5, 1'b0}, "TX wire sequence start,d0..d7,stop");
    check(tx_busy == 0, "TX busy drops after terminal strobe");
    check(tx_out == 1, "TX line idles HIGH after frame");
    repeat (3) strobe0;
    check(tx_out == 1, "TX line stays HIGH on further strobes");

    // ---------------- RX 8N1 ----------------
    $display("[RX] 8N1 (frame_len=10, framing check on)");
    rxc = 8'b0010_1010; rx_len = 10;               // Timer1, auto-arm, framing check, LSB-first
    uart_rx(10, {1'b1, 8'h6B, 1'b0});
    check(rx_done == 1 && rx_hold == 32'h0000_006B && ferr == 0, "8N1 0x6B right-aligned, no framing error");
    push; check(rx_done == 0, "RX_FRAME_DONE cleared by push");

    // ---------------- RX 8N2 (9 payload bits: 8 data + first stop) ----------------
    $display("[RX] 8N2 (frame_len=11)");
    rx_len = 11; uart_rx(11, {2'b11, 8'h6B, 1'b0});
    check(rx_done == 1 && rx_hold == 32'h0000_016B && ferr == 0, "8N2 0x6B -> 0x16B right-aligned (9 payload bits)");
    push;

    // ---------------- RX 7N1 ----------------
    $display("[RX] 7N1 (frame_len=9)");
    rx_len = 9; uart_rx(9, {1'b1, 7'h2A, 1'b0});
    check(rx_done == 1 && rx_hold == 32'h0000_002A && ferr == 0, "7N1 0x2A right-aligned, no stale bits");
    push;

    // ---------------- RX framing error ----------------
    $display("[RX] 8N1 with low stop bit");
    rx_len = 10; uart_rx(10, {1'b0, 8'h6B, 1'b0});
    check(ferr == 1, "framing error latched on low stop bit");
    check(rx_hold == 32'h0000_006B, "word still delivered on framing error");
    errclr = 1; cyc; errclr = 0;
    check(ferr == 0, "framing error cleared by csr_error_clear");
    push;

    // ---------------- RX overrun ----------------
    $display("[RX] back-to-back frames without push -> overrun, held word preserved");
    uart_rx(10, {1'b1, 8'h11, 1'b0});
    uart_rx(10, {1'b1, 8'h22, 1'b0});
    check(ovr == 1 && rx_hold == 32'h0000_0011, "overrun latched, first word preserved");
    errclr = 1; cyc; errclr = 0; push;

    // ---------------- RX timer1_abort_halt on stop-bit completion & false-start glitch ----------------
    $display("[RX] timer1_abort_halt pulses on stop-bit completion and false-start glitch abort");
    rx_len = 10;
    uio_in[1] = 1; cyc;
    uio_in[1] = 0; cyc;          // falling edge -> half-bit arm
    check(arm_h == 1'b1, "half-bit arm asserted on start-bit falling edge");
    uio_in[1] = 1; strobe1;      // glitch: line returned HIGH before mid-start-bit sample!
    check(abort == 1'b1, "timer1_abort_halt pulsed on false-start glitch");
    check(rx_done == 1'b0, "false-start glitch did not complete a frame");
    cyc;
    // Valid 8N1 frame checking abort pulse on terminal stop-bit strobe
    uio_in[1] = 0; cyc;
    strobe1;                     // valid start bit (0)
    for (i = 0; i < 8; i = i + 1) begin uio_in[1] = (i[0]); strobe1; end
    uio_in[1] = 1;               // stop bit = 1
    timer1_strobe = 1; cyc; timer1_strobe = 0;
    check(abort == 1'b1, "timer1_abort_halt pulsed on terminal stop-bit strobe");
    check(rx_done == 1'b1 && rx_hold == 32'h0000_00AA, "frame completed cleanly with timer1_abort_halt");
    push;

    // ---------------- USB CRC-5 over SETUP token (addr 0, endp 0, crc 0x08) ----------------
    $display("[CRC] USB token CRC-5: wire order 7 addr + 4 endp (LSB first) + 5 crc (MSB first)");
    poly0 = 8'h05; cfg = 8'd4; seed0 = 8'h1F; exp0 = 8'h0C;   // width-1 = 4
    crc_reset = 1; cyc; crc_reset = 0;
    for (i = 0; i < 16; i = i + 1) begin
      uio_in[1] = (i < 11) ? 1'b0 : (i == 12) ? 1'b1 : 1'b0;  // 11 zeros, then 0 1 0 0 0
      crc_en = 1; cyc; crc_en = 0;
    end
    check(crc_valid == 1, "CRC-5 residue 0x0C after token + CRC (crc_valid)");

    if (errors == 0) $display("REGRESS PASS: tb_sbb01_uart");
    else             $display("REGRESS FAIL: tb_sbb01_uart (%0d errors)", errors);
    $finish;
  end
endmodule
