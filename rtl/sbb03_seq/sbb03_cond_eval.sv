// ============================================================================
// File: rtl/sbb03_seq/sbb03_cond_eval.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-03 16-Predicate Condition Evaluator Matrix.
// ============================================================================

`include "proto_defs.svh"

module sbb03_cond_eval (
    input  wire [3:0]  cond_code,        // Microcode COND_CODE[3:0]

    // Condition Signal Inputs from various SBBs
    input  wire [7:0]  uio_in,           // Physical pins post-synchronization
    input  wire [2:0]  csr_cond_pin_sel, // Pin select for COND_PIN_HIGH/LOW
    input  wire        timer0_zero,      // From SBB-05: Timer 0 terminal zero
    input  wire        timer1_zero,      // From SBB-05: Timer 1 terminal zero
    input  wire        crc_valid,        // From SBB-01: LFSR matches EXPECT
    input  wire        tx_fifo_empty,    // From SBB-06
    input  wire        tx_fifo_full,     // From SBB-06
    input  wire        rx_fifo_empty,    // From SBB-06
    input  wire        rx_fifo_full,     // From SBB-06
    input  wire        stuff_err,        // From SBB-02: Run-length violation
    input  wire        arb_lost,         // From SBB-04: CAN arbitration lost
    input  wire        glitch_trig,      // From SBB-05: Glitch strobe
    input  wire        tx_frame_done,    // From SBB-01: TX frame complete strobe
    input  wire        tx_frame_busy,    // From SBB-01: TX serializer active
    input  wire        rx_frame_done,    // From SBB-01: RX frame complete sticky flag

    output reg         cond_met          // 1 = Condition predicate is satisfied
);

  wire sel_pin_val = uio_in[csr_cond_pin_sel];

  always_comb begin
    case (cond_code)
      4'b0000: cond_met = 1'b1;              // COND_ALWAYS
      4'b0001: cond_met = sel_pin_val;       // COND_PIN_HIGH
      4'b0010: cond_met = ~sel_pin_val;      // COND_PIN_LOW
      4'b0011: cond_met = timer0_zero;       // COND_TIMER0_ZERO
      4'b0100: cond_met = timer1_zero;       // COND_TIMER1_ZERO
      4'b0101: cond_met = crc_valid;         // COND_CRC_VALID
      4'b0110: cond_met = tx_fifo_empty;     // COND_TX_FIFO_EMPTY
      4'b0111: cond_met = tx_fifo_full;      // COND_TX_FIFO_FULL
      4'b1000: cond_met = rx_fifo_empty;     // COND_RX_FIFO_EMPTY
      4'b1001: cond_met = rx_fifo_full;      // COND_RX_FIFO_FULL
      4'b1010: cond_met = stuff_err;         // COND_STUFF_ERR
      4'b1011: cond_met = arb_lost;          // COND_ARB_LOST
      4'b1100: cond_met = glitch_trig;       // COND_GLITCH_TRIG
      4'b1101: cond_met = tx_frame_done;     // COND_TX_FRAME_DONE
      4'b1110: cond_met = tx_frame_busy;     // COND_TX_FRAME_BUSY
      4'b1111: cond_met = rx_frame_done;     // COND_RX_FRAME_DONE
      default: cond_met = 1'b0;
    endcase
  end

endmodule
