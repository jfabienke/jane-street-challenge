// ============================================================================
// File: rtl/sbb02_line/sbb02_tx_stuffer.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Block: SBB-02 (Line Coding & Parameterized Bit-Stuffing Engine-Let)
// Description: TX run-length bit stuffer. Tracks the run of identical bits on
//              the logical (pre-modulation) stream and, when the run reaches the
//              programmed threshold N, tells the SBB-01 serializer to hold its
//              shift register and present an inverted stuff bit for one bit
//              period. The stuffed bit is not part of the CRC'd stream (see
//              tx_prev_stuff) and does not consume a frame bit.
//
//   CSR_STUFFER_CONFIG: [3:0] N (1..15; 0 disables), [4] enable, [5] rule:
//     0 = CAN rule: after N identical bits insert the inverted bit; the stuff
//         bit counts as the first bit of the next run (for N = 1 it does not,
//         otherwise the stuffer would never advance: N = 1 stuffs after every
//         data bit).
//     1 = USB rule: after N consecutive 1s insert a 0; the stuff bit resets the
//         run (ones only are counted). [6] = 1 inverts the rule (HDLC-style links
//         with inverted polarity): after N consecutive 0s insert a 1.
//   The effective enable is CSR[4] AND the STUFF_EN microcode bit sampled at
//   SHIFT_LOAD (latched for the whole frame). Autonomous (timer/pin clocked)
//   frames only; microcode-clocked manual shifting is never stuffed.
// ============================================================================
`default_nettype none

module sbb02_tx_stuffer (
    input  wire       clk,
    input  wire       rst_n,

    input  wire [7:0] csr_stuffer_config,
    input  wire       ucode_stuff_en,     // Microcode STUFF_EN [42], sampled at SHIFT_LOAD
    input  wire       ucode_shift_load,   // Microcode SHIFT_LOAD [46]

    input  wire       tx_ev_auto,         // Autonomous bit-boundary strobe (SBB-01)
    input  wire       tx_ev_term,         // ...that ends the frame
    input  wire       tx_next_out,        // Bit the serializer is about to present

    output wire       stuff_insert,       // This strobe inserts a stuff bit (no shift)
    output wire       stuff_bit,          // Value of the stuff bit
    output wire       tx_prev_stuff       // Bit now on the wire is a stuff bit
);

  wire [3:0] n   = csr_stuffer_config[3:0];
  wire       usb = csr_stuffer_config[5];
  wire       rpol = csr_stuffer_config[6];       // USB-style rule: count zeros (stuff a 1) when set
  wire       nx_run = tx_next_out ^ rpol;        // 1 = bit that extends a USB-rule run

  reg        lat_en;
  reg  [3:0] run_cnt;
  reg        run_val;
  reg        prev_stuff;

  wire active = lat_en && csr_stuffer_config[4] && (n != 4'd0);

  assign stuff_insert  = active && (run_cnt == n);
  assign stuff_bit     = ~run_val;
  assign tx_prev_stuff = prev_stuff;

  wire [3:0] cnt_inc = (run_cnt == 4'd15) ? 4'd15 : run_cnt + 4'd1;

  always @(posedge clk) begin
    if (!rst_n) begin
      lat_en     <= 1'b0;
      run_cnt    <= 4'd0;
      run_val    <= 1'b1;
      prev_stuff <= 1'b0;
    end else if (ucode_shift_load) begin
      // First bit of the frame is on the wire from the next cycle on.
      lat_en     <= ucode_stuff_en;
      run_val    <= tx_next_out;
      run_cnt    <= usb ? {3'b000, nx_run} : 4'd1;
      prev_stuff <= 1'b0;
    end else if (tx_ev_auto) begin
      if (stuff_insert) begin
        run_val    <= stuff_bit;
        run_cnt    <= (usb || n == 4'd1) ? 4'd0 : 4'd1;
        prev_stuff <= 1'b1;
      end else if (tx_ev_term) begin
        run_cnt    <= 4'd0;
        prev_stuff <= 1'b0;
      end else begin
        prev_stuff <= 1'b0;
        run_val    <= tx_next_out;
        if (usb) run_cnt <= nx_run ? cnt_inc : 4'd0;
        else     run_cnt <= (tx_next_out == run_val) ? cnt_inc : 4'd1;
      end
    end
  end

`ifdef FORMAL_SBB02
  // Insertion happens exactly at the programmed threshold, and the run counter
  // never exceeds N while stuffing is active (REQ-FR-LC-03).
  always @(posedge clk) if (rst_n && active) begin
    assert (run_cnt <= n);
    if (stuff_insert) assert (run_cnt == n);
  end
`endif

endmodule
`default_nettype wire
