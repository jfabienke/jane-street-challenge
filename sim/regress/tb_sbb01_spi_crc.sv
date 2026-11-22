// ============================================================================
// File: sim/regress/tb_sbb01_spi_crc.sv
// Regression: SBB-01 externally clocked (SPI-slave style) reception at 2 core
//             clocks per bit with CRC auto-step. The hardware CRC must equal a
//             software CRC of the *sampled* bits (catches off-by-one-cycle CRC
//             data selection). Also checks TX auto-step CRC on a Timer0 frame.
// ============================================================================
`timescale 1ns/1ps
module tb_sbb01_spi_crc;
  reg clk = 0; always #10 clk = ~clk;
  reg rst_n = 0;
  reg shift_dir=0, shift_en=0, shift_load=0, crc_en=0, crc_reset=0, rx_fifo_push=0, errclr=0;
  reg [4:0] shift_amt=0;
  reg timer0_strobe=0, timer1_strobe=0;
  reg [7:0] uio_in = 8'hFF;
  reg [31:0] tx_fifo_head = 0;
  reg [7:0] poly0=0,poly1=0,poly2=0,poly3=0,cfg=0,seed0=0,seed1=0,seed2=0,seed3=0,exp0=0,exp1=0,exp2=0,exp3=0;
  reg [4:0] tx_len=8, rx_len=8;
  reg [7:0] txc=8'h00, rxc=8'h00, hlo=0, hhi=0, hcfg=0;
  reg [2:0] clkpin=0, dpin=1; reg clkedge=0;
  reg tx_fifo_empty=1'b1, tx_crc_chain_req=1'b0;
  reg [4:0] tx_chain_len=5'd0;
  wire tx_out, tx_busy, tx_done, rx_done, crc_valid, hft, ovr, ferr, arm_h, arm_f, abort, push_req, auto_tx_pop;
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
    .arb_lost(1'b0),.tx_fifo_empty(tx_fifo_empty),.tx_crc_chain_req(tx_crc_chain_req),.tx_tail_chain_req(1'b0),.tx_chain_len(tx_chain_len),.auto_tx_pop(auto_tx_pop),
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

  // CRC-8 (poly 0x07, init 0, no reflection): bit-serial software model
  function automatic [7:0] crc8_step(input [7:0] c, input b);
    crc8_step = {c[6:0], 1'b0} ^ ((c[7] ^ b) ? 8'h07 : 8'h00);
  endfunction

  integer i, k; reg [7:0] swcrc; reg [7:0] data; reg [7:0] rxbyte;
  initial begin
    repeat (3) cyc; rst_n = 1; cyc;

    // ---------------- RX, external clock on uio[0], data on uio[1], 2 clk/bit ----------------
    $display("[RX] SPI-slave style, MSB first, rising-edge sample, 2 core clocks per bit, CRC-8 auto-step");
    rxc = 8'b0100_0111; rx_len = 8; clkpin = 0; dpin = 1; clkedge = 0;   // ext clk, dir=MSB-first, rx_crc_step
    poly0 = 8'h07; cfg = 8'd7; seed0 = 8'h00;                             // width-1 = 7
    for (k = 0; k < 3; k = k + 1) begin
      data = (k == 0) ? 8'hA5 : (k == 1) ? 8'h3C : 8'hF0;
      crc_reset = 1; cyc; crc_reset = 0;
      swcrc = 8'h00;
      for (i = 7; i >= 0; i = i - 1) begin
        uio_in[0] = 0; uio_in[1] = data[i]; cyc;   // data changes while SCK low
        uio_in[0] = 1;                    cyc;     // rising edge: sampled here
        swcrc = crc8_step(swcrc, data[i]);
      end
      uio_in[0] = 0; cyc; cyc;
      exp0 = swcrc; #1;
      check(rx_hold == {24'h0, data}, "received byte right-aligned");
      check(crc_valid == 1, "hardware CRC-8 equals software CRC of sampled bits");
      rx_fifo_push = 1; cyc; rx_fifo_push = 0;
    end

    // ---------------- TX, Timer0-clocked, tx_crc_step ----------------
    $display("[TX] Timer0-clocked 8-bit MSB-first frame with tx_crc_step");
    rxc = 8'h00;
    txc = 8'b0010_0101; tx_len = 8;   // Timer0, dir=MSB-first (bit2), tx_crc_step (bit5)
    tx_fifo_head = {8'h5A, 24'h0};    // MSB-first: bit31 goes first
    crc_reset = 1; cyc; crc_reset = 0;
    swcrc = 8'h00;
    shift_load = 1; cyc; shift_load = 0;
    for (i = 0; i < 8; i = i + 1) begin
      swcrc = crc8_step(swcrc, tx_out);           // bit on the wire during this bit period
      timer0_strobe = 1; cyc; timer0_strobe = 0;  // bit period ends: hardware steps CRC
    end
    exp0 = swcrc; #1;
    check(tx_busy == 0, "TX frame complete");
    check(crc_valid == 1, "hardware CRC-8 over transmitted bits equals software CRC");

    // ---------------- HFT Symbol Hash Match (lower & upper slice) ----------------
    $display("[HFT] Symbol hash match lower/upper slice & non-match");
    // rx_hold currently holds 32'h0000_00F0 from the last RX byte
    hlo = 8'hF0; hhi = 8'h00; hcfg = 8'h00; #1;
    check(hft == 1'b1, "HFT lower-slice exact match asserts hft_symbol_match");
    hlo = 8'hF1; #1;
    check(hft == 1'b0, "HFT lower-slice mismatch deasserts hft_symbol_match");
    hlo = 8'h00; hhi = 8'h00; hcfg = 8'h01; #1;
    check(hft == 1'b1, "HFT upper-slice match (0x0000) asserts hft_symbol_match");
    hhi = 8'h12; #1;
    check(hft == 1'b0, "HFT upper-slice mismatch deasserts hft_symbol_match");

    // ---------------- Post-CRC tx_data_phase clear (no spurious auto_tx_pop) ----------------
    $display("[TX-Chain] in_flight_crc_load clears tx_data_phase so post-CRC word does not auto-chain");
    // Enable Timer0 (01), MSB-first (bit2), tx_crc_step (bit5), tx_chain (bit6), auto_fifo_chain (bit7)
    txc = 8'b1110_0101; tx_len = 4; tx_chain_len = 5'd4;
    tx_fifo_head = 32'hA000_0000; tx_fifo_empty = 1'b1;
    crc_reset = 1; cyc; crc_reset = 0;
    // Start 4-bit data word (tx_data_phase <= 1)
    shift_load = 1; cyc; shift_load = 0;
    // Queue in-flight CRC word -> sets tx_bit_cnt <= 1 and clears tx_data_phase <= 0
    tx_crc_chain_req = 1; cyc; tx_crc_chain_req = 0;
    // 1 strobe transfers queued 4-bit CRC word (tx_crc_word <= 1, tx_bit_cnt <= 4)
    timer0_strobe = 1; cyc; timer0_strobe = 0; cyc;
    // While shifting CRC word, manually chain a non-CRC 4-bit trailer word (hold_crc=0)
    tx_fifo_head = 32'hF000_0000;
    shift_load = 1; cyc; shift_load = 0;
    // Shift 4 CRC bits -> on 4th strobe, chain_xfer loads manual non-CRC trailer (tx_crc_word <= 0, tx_bit_cnt <= 4)
    repeat (4) begin timer0_strobe = 1; cyc; timer0_strobe = 0; cyc; end
    // Now make TX FIFO non-empty and step down to bit 1 of the post-CRC trailer word
    tx_fifo_empty = 1'b0;
    repeat (3) begin timer0_strobe = 1; cyc; timer0_strobe = 0; end
    #1;
    // At tx_bit_cnt == 1, !tx_crc_word, !tx_hold_full, !tx_fifo_empty, !is_auto_shift:
    // tx_data_phase MUST be 0, so auto_tx_pop MUST remain 0!
    check(auto_tx_pop == 1'b0, "auto_tx_pop suppressed after in_flight_crc_load cleared tx_data_phase");
    cyc;
    timer0_strobe = 1; cyc; timer0_strobe = 0; cyc;
    check(tx_busy == 1'b0, "TX frame terminates cleanly after post-CRC trailer without extra FIFO chain");
    tx_fifo_empty = 1'b1;

    if (errors == 0) $display("REGRESS PASS: tb_sbb01_spi_crc");
    else             $display("REGRESS FAIL: tb_sbb01_spi_crc (%0d errors)", errors);
    $finish;
  end
endmodule
