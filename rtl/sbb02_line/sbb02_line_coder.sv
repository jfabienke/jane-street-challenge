// ============================================================================
// File: rtl/sbb02_line/sbb02_line_coder.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Block: SBB-02 (Line Coding & Parameterized Bit-Stuffing Engine-Let)
// Description: TX line modulator. Turns the logical serial bit (tx_serial_out,
//              after stuffing) into the wire waveform.
//
//   CSR_LINE_MOD_CONFIG: [1:0] 00 NRZ, 01 NRZI, 10 Manchester, 11 IrDA SIR pulse;
//                        [2] Manchester polarity (0 = IEEE 802.3, 1 = inverted),
//                            IrDA TX pulse polarity (0 = active high, 1 = active low).
//   The modulation is applied only when the LINE_MOD_EN microcode bit [43] was
//   set at SHIFT_LOAD (latched for the frame); otherwise the wire is plain NRZ.
//
//   NRZ         : wire = bit (combinational pass-through, zero added latency).
//   NRZI        : a 0 toggles the wire level, a 1 holds it. The level before the
//                 first bit is the idle level (1); it returns to idle at frame end.
//   Manchester  : IEEE 802.3 Clause 14 - 1 = low-to-high, 0 = high-to-low, with
//                 the mid-bit edge produced at the Timer 0 sample strobe. Needs
//                 the TX clock select = Timer 0 and CSR_TIMER_SAMPLE_PT = half
//                 the bit period in clocks.
//   IrDA (SIR): each 0 bit is a pulse from the start of the bit to the Timer 0
//                 sample strobe; a 1 bit sends no pulse. For 3/16-bit pulses set
//                 CSR_TIMER_SAMPLE_PT = N - 1 - round(3N/16) (N = Timer 0 reload in
//                 prescaled ticks; the sample point is 8 bits, so use the prescaler
//                 for slow rates). In mode 11 the wire rests at the LED-off level
//                 (= [2]) whenever no frame is active.
//   Encoded states update on the same clock edge as tx_serial_out, so the coded
//   wire has the same latency as the uncoded one (SBB-04 arbitration tap).
// ============================================================================
`default_nettype none

module sbb02_line_coder (
    input  wire       clk,
    input  wire       rst_n,

    input  wire [7:0] csr_line_mod_config,
    input  wire       ucode_line_mod_en,   // Microcode LINE_MOD_EN [43], sampled at SHIFT_LOAD
    input  wire       ucode_shift_load,    // SHIFT_LOAD that starts a frame (SBB-01 tx_frame_start)

    input  wire       tx_ev_any,           // tx_serial_out is written this cycle
    input  wire       tx_ev_term,          // ...and this event ends the frame
    input  wire       tx_next_out,         // Value tx_serial_out takes
    input  wire       tx_serial_out,       // Logical bit (registered)
    input  wire       tx_frame_busy,
    input  wire       mid_strobe,          // Timer 0 sample strobe (mid-bit)

    output wire       line_coder_out
);

  wire [1:0] mod = csr_line_mod_config[1:0];
  wire       pol = csr_line_mod_config[2];

  reg lat_en;
  reg nrzi_q;
  reg man_q;
  reg man_bit_q;
  reg ir_q;                                           // IrDA pulse active

  wire nrzi_on = lat_en && (mod == 2'b01);
  wire man_on  = lat_en && (mod == 2'b10);
  wire ir_mode = (mod == 2'b11);
  wire ir_on   = lat_en && ir_mode;

  wire nrzi_prev = ucode_shift_load ? 1'b1 : nrzi_q;   // idle level before the first bit

  (* keep *) wire tx_xor_pol = tx_next_out ^ pol;
  (* keep *) wire nrzi_d     = tx_ev_term ? 1'b1 : (nrzi_prev ^ ~tx_next_out);
  (* keep *) wire man_d      = tx_ev_any ? (tx_ev_term ? 1'b1 : ~tx_xor_pol) : man_bit_q;
  (* keep *) wire ir_d       = tx_ev_any && !tx_ev_term && ~tx_next_out;

  always @(posedge clk) begin
    if (!rst_n) begin
      lat_en <= 1'b0;
    end else if (ucode_shift_load) begin
      lat_en <= ucode_line_mod_en;
    end
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      nrzi_q <= 1'b1;
    end else if (tx_ev_any) begin
      nrzi_q <= nrzi_d;
    end
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      man_bit_q <= 1'b1;
    end else if (tx_ev_any && !tx_ev_term) begin
      man_bit_q <= tx_xor_pol;
    end
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      man_q <= 1'b1;
    end else if (tx_ev_any || (tx_frame_busy && mid_strobe && man_on)) begin
      man_q <= man_d;
    end
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      ir_q <= 1'b0;
    end else if (tx_ev_any || (tx_frame_busy && mid_strobe && ir_on)) begin
      ir_q <= ir_d;
    end
  end

  assign line_coder_out = ir_mode ? (!tx_frame_busy ? pol : (ir_on ? (ir_q ^ pol) : tx_serial_out)) :
                          nrzi_on ? (tx_frame_busy ? nrzi_q : 1'b1) :
                          man_on  ? (tx_frame_busy ? man_q  : 1'b1) :
                                    tx_serial_out;

endmodule
`default_nettype wire
