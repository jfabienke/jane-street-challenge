// ============================================================================
// File: rtl/sbb03_seq/sbb03_cond_eval.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-03 16-Predicate Condition Evaluator Matrix.
// ============================================================================

`include "proto_defs.svh"

import proto_pkg::*;

module sbb03_cond_eval (
    input  wire [3:0]  cond_code,        // Microcode COND_CODE[3:0]

    // Condition Signal Inputs from various SBBs
    input  wire [7:0]  sync_uio_in,      // Physical pins post-synchronization (from SBB-04)
    input  wire [3:0]  csr_cond_pin_sel, // Pin (0-7) or internal signal (8-15) select for COND_PIN_HIGH/LOW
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

    // Internal condition signals for CSR_COND_PIN_SEL[3:0] values 8-15 (ISA 2.5)
    input  wire        rx_sampled_bit,   // 8: Last destuffed/decoded RX bit
    input  wire        bit_monitor_err,  // 9: SBB-04 bit comparator error / arbitration lost
    input  wire        event_latch,      // 10: SBB-05 generic event latch
    input  wire        host_flag0,       // 11: Host status flag 0 (e.g. CAN error passive)
    input  wire        host_flag1,       // 12: Host status flag 1 (e.g. CAN bus-off)
    input  wire        timer0_running,   // 13: Timer 0 active status
    input  wire        timer1_running,   // 14: Timer 1 active status
    input  wire        sync_locked,      // 15: RX sync detector locked flag

    output reg         cond_met          // 1 = Condition predicate is satisfied
);

  (* keep *) reg sel_pin_val;
  always_comb begin
    case (csr_cond_pin_sel)
      4'd0, 4'd1, 4'd2, 4'd3, 4'd4, 4'd5, 4'd6, 4'd7:
        sel_pin_val = sync_uio_in[csr_cond_pin_sel[2:0]];
      4'd8:  sel_pin_val = rx_sampled_bit;
      4'd9:  sel_pin_val = bit_monitor_err;
      4'd10: sel_pin_val = event_latch;
      4'd11: sel_pin_val = host_flag0;
      4'd12: sel_pin_val = host_flag1;
      4'd13: sel_pin_val = timer0_running;
      4'd14: sel_pin_val = timer1_running;
      4'd15: sel_pin_val = sync_locked;
    endcase
  end

`ifdef FPGA_SYNTH
  (* keep *) wire [15:0] cond_vec = {
`else
  wire [15:0] cond_vec = {
`endif
    rx_frame_done,   // 15: COND_RX_FRAME_DONE
    tx_frame_busy,   // 14: COND_TX_FRAME_BUSY
    tx_frame_done,   // 13: COND_TX_FRAME_DONE
    glitch_trig,     // 12: COND_GLITCH_TRIG
    arb_lost,        // 11: COND_ARB_LOST
    stuff_err,       // 10: COND_STUFF_ERR
    rx_fifo_full,    // 9:  COND_RX_FIFO_FULL
    rx_fifo_empty,   // 8:  COND_RX_FIFO_EMPTY
    tx_fifo_full,    // 7:  COND_TX_FIFO_FULL
    tx_fifo_empty,   // 6:  COND_TX_FIFO_EMPTY
    crc_valid,       // 5:  COND_CRC_VALID
    timer1_zero,     // 4:  COND_TIMER1_ZERO
    timer0_zero,     // 3:  COND_TIMER0_ZERO
    ~sel_pin_val,    // 2:  COND_PIN_LOW
    sel_pin_val,     // 1:  COND_PIN_HIGH
    1'b1             // 0:  COND_ALWAYS
  };

  (* keep *) wire [3:0] cond_quarter = {
    cond_vec[{2'b11, cond_code[1:0]}],
    cond_vec[{2'b10, cond_code[1:0]}],
    cond_vec[{2'b01, cond_code[1:0]}],
    cond_vec[{2'b00, cond_code[1:0]}]
  };

  always_comb begin
    case (cond_code[3:2])
      2'b00: cond_met = cond_quarter[0];
      2'b01: cond_met = cond_quarter[1];
      2'b10: cond_met = cond_quarter[2];
      2'b11: cond_met = cond_quarter[3];
    endcase
  end

endmodule
