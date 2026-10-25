// ============================================================================
// File: rtl/sbb01_shift/sbb01_tx_serializer.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-01 32-bit TX Serializer with 5-stage logarithmic barrel
//              shifter, dynamic frame length counter, autonomous clocking,
//              idle-high wire hold, and selectable FIFO/CRC parallel load.
// ============================================================================

`include "proto_defs.svh"

import proto_pkg::*;

module sbb01_tx_serializer (
    input  wire        clk,
    input  wire        rst_n,

    // Microcode Control Interface
    input  wire        shift_en,          // Microcode single-cycle shift strobe
    input  wire        shift_dir,         // Microcode direction: 0 = Right (LSB first), 1 = Left (MSB first)
    input  wire [4:0]  shift_amt,         // 5-bit barrel shift amount (0 = 1-bit shift)
    input  wire        shift_load,        // Parallel load strobe
    input  wire        shift_load_src,    // 0 = TX FIFO head, 1 = CRC engine output
    input  wire [31:0] tx_fifo_head,      // 32-bit data from TX FIFO head
    input  wire [31:0] crc_out,           // 32-bit effective CRC output
    input  wire [31:0] crc_out_rev,       // crc_out with the output reflection inverted (MSB-first append)
    input  wire        crc_app0,          // first appended CRC bit, including this cycle's step (LSB first)
    input  wire        crc_app_rev0,      // same for MSB first

    // Autonomous Clock & Strobe Inputs (4-way selection)
    input  wire        timer0_strobe,     // Baud rate pulse from SBB-05 (Timer 0)
    input  wire        timer1_strobe,     // Strobe from SBB-05 (Timer 1)
    input  wire        ext_clk_pulse,     // Synchronized pulse from external clock pin

    // CSR Configuration Inputs
    input  wire [4:0]  csr_tx_frame_len,  // 5-bit width: 0 encodes 32 bits, 1..31 encode 1..31 bits
    input  wire [1:0]  csr_tx_clk_sel,    // 00=Microcode, 01=Timer0, 10=Timer1, 11=ExtPin
    input  wire        csr_tx_shifter_dir,// Autonomous shift dir: 0 = Right, 1 = Left
    input  wire        csr_tx_chain,      // CSR_TX_SHIFTER_CTRL[6]: chain words into one continuous frame

    // Serial Data Output & Status Flags
    output reg         tx_serial_out,     // Registered serial wire bit (idles HIGH)
    output reg         tx_frame_busy,     // Active-high while transmission active
    output reg         tx_frame_done,     // 1-cycle terminal strobe
    output wire        tx_shift_strobe,   // 1-cycle pulse on each TX shift step (for CRC auto-step)
    output wire        tx_last_bit,       // Final bit of the frame on the line (next auto shift ends it)
    output reg  [31:0] tx_shift_reg,      // Current internal shift register value

    // SBB-02 Line Coding / Bit-Stuffing Interface
    input  wire        stuff_insert,      // SBB-02: this autonomous strobe inserts a stuff bit (no shift)
    input  wire        stuff_bit,         // SBB-02: value of the inserted stuff bit
    input  wire        tx_prev_stuff,     // SBB-02: bit now on the wire is a stuff bit (no CRC step)
    output wire        tx_ev_any,         // tx_serial_out is (re)written this cycle (load, manual, auto)
    output wire        tx_ev_auto,        // autonomous bit-boundary strobe this cycle
    output wire        tx_ev_term,        // autonomous strobe that ends the frame this cycle
    output wire        tx_next_out,       // value tx_serial_out takes at the end of this cycle
    output wire        tx_next_auto,      // same for an autonomous shift (no microcode term: SBB-02 stuffer run)
    output wire        tx_frame_start,    // SHIFT_LOAD that starts a frame (not a chained word)
    output wire        tx_chain_load,     // SHIFT_LOAD captured into the next-word register
    output wire        tx_chain_xfer,     // autonomous strobe that continues with the next word
    output reg         tx_hold_full,      // next-word register occupied
    output reg         tx_crc_word,       // the word on the wire is an appended CRC (no CRC auto-step)

    // In-flight variable-frame chaining & arbitration abort interface
    input  wire        arb_lost,               // SBB-04 arbitration lost: abort active TX frame immediately
    input  wire        csr_tx_auto_fifo_chain, // CSR_TX_SHIFTER_CTRL[7]: auto-chain 32-bit data words from TX FIFO
    input  wire        tx_fifo_empty,          // SBB-06 TX FIFO empty status (for auto-chaining)
    input  wire        tx_crc_chain_req,       // In-flight CRC chain request (CSR_TX_FRAME_LEN[7:6]==2'b10)
    input  wire        tx_tail_chain_req,      // In-flight tail chain request (CSR_TX_FRAME_LEN[7:6]==2'b11)
    input  wire [4:0]  tx_chain_len,           // Bit length (1..31) for in-flight CRC/tail chain
    output wire        auto_tx_pop             // 1-cycle TX FIFO pop strobe when auto-chaining a 32-bit word
);

  // Effective frame length: 0 encodes 32 bits, 1..31 encode 1..31 bits
  wire [5:0] eff_frame_len = (csr_tx_frame_len == 5'd0) ? 6'd32 : {1'b0, csr_tx_frame_len};
  wire [5:0] eff_chain_len = (tx_chain_len == 5'd0)     ? 6'd32 : {1'b0, tx_chain_len};

  // --------------------------------------------------------------------------
  // Bit Counter & Shift Enable Arbitration
  // --------------------------------------------------------------------------
  reg [5:0] tx_bit_cnt;
  reg       tx_data_phase;

  // Determine active shift strobe based on 4-way clock selector
  wire auto_shift_strobe;
  assign auto_shift_strobe = (csr_tx_clk_sel == SHIFT_CLK_TIMER0)  ? timer0_strobe :
                             (csr_tx_clk_sel == SHIFT_CLK_TIMER1)  ? timer1_strobe :
                             (csr_tx_clk_sel == SHIFT_CLK_EXT_PIN) ? ext_clk_pulse : 1'b0;

  // Manual shift vs autonomous shift
  wire is_manual_shift = (csr_tx_clk_sel == SHIFT_CLK_UCODE) && shift_en;
  wire is_auto_shift   = (csr_tx_clk_sel != SHIFT_CLK_UCODE) && auto_shift_strobe && tx_frame_busy;

  // --------------------------------------------------------------------------
  // Word chaining (CSR_TX_SHIFTER_CTRL[6]). A SHIFT_LOAD while an autonomous
  // frame is busy goes to the next-word register (word + its frame length).
  // When the current word ends and the register is full, the next word
  // follows on the same strobe: no return to idle, no gap, frame still busy.
  // SBB-02 sees one continuous frame (stuff run, NRZI level and Manchester
  // phase carry on). A load on the very strobe that ends an unchained word
  // starts a new frame instead (same as without chaining).
  // --------------------------------------------------------------------------
  reg  [31:0] hold_word;
  reg         hold_crc;      // next word is the CRC, taken at the transfer
  reg  [5:0]  hold_len;
  wire word_end    = is_auto_shift && !stuff_insert && (tx_bit_cnt <= 6'd1);
  wire chain_load  = shift_load && csr_tx_chain && tx_frame_busy &&
                     (csr_tx_clk_sel != SHIFT_CLK_UCODE) && !(word_end && !tx_hold_full);
  wire frame_load  = shift_load && !chain_load;
  wire chain_xfer  = word_end && tx_hold_full;

  wire auto_chain_load     = csr_tx_auto_fifo_chain && csr_tx_chain && tx_frame_busy && !arb_lost &&
                             tx_data_phase && !tx_hold_full && !tx_crc_word &&
                             (tx_bit_cnt == 6'd1) && !tx_fifo_empty && !is_auto_shift && !tx_crc_chain_req;
  wire in_flight_crc_load  = tx_crc_chain_req && tx_frame_busy && !arb_lost;
  wire in_flight_crc_xfer  = 1'b0;
  wire in_flight_tail_load = tx_tail_chain_req && tx_frame_busy && !arb_lost;

  assign tx_frame_start = frame_load;
  assign tx_chain_load  = chain_load || auto_chain_load || in_flight_crc_load || in_flight_tail_load;
  assign tx_chain_xfer  = chain_xfer || in_flight_crc_xfer;
  assign auto_tx_pop    = auto_chain_load;

  // CRC auto-step: one step per data bit that has just finished; a bit that was
  // inserted by the SBB-02 stuffer is not part of the CRC'd stream.
  assign tx_shift_strobe = is_auto_shift && !tx_prev_stuff;
  assign tx_last_bit     = (tx_bit_cnt <= 6'd1) && !tx_hold_full;   // SBB-04 SPI clock (CPHA = 1)

  // Effective direction: latched during active transmission to prevent glitching
  reg latched_dir;
  // CRC append: a chained SHIFT_LOAD with CSR_TX_SHIFTER_CTRL[4] = 1 queues the
  // CRC itself. The CRC step of the last data bit can happen on the transfer
  // strobe itself, so the first CRC bit comes from the CRC engine's next-state
  // bit (crc_app0, a short path into the stuffer look-ahead) and the whole word
  // is reloaded into the shift register one cycle later (crc_fix), when the
  // LFSR holds the final value. This needs a bit time of at least 2 clocks.
  // LSB first sends crc_out from bit 0 (use the output reflection for MSB-first
  // CRCs such as CAN); MSB first sends it left-aligned (reflected, bit-reversed).
  function automatic [31:0] bitrev32(input [31:0] v);
    integer k;
    for (k = 0; k < 32; k = k + 1) bitrev32[k] = v[31 - k];
  endfunction
  reg         crc_fix;       // reload the appended CRC word (cycle after the transfer)
  wire [31:0] crc_word   = latched_dir ? bitrev32(crc_out_rev) : crc_out;
  wire [31:0] next_word  = hold_crc ? crc_word : hold_word;
  wire hold_first = latched_dir ? (hold_crc ? crc_app_rev0 : hold_word[31])
                                : (hold_crc ? crc_app0     : hold_word[0]);
  wire crc_first  = latched_dir ? crc_app_rev0 : crc_app0;
  wire eff_dir    = latched_dir;

  // --------------------------------------------------------------------------
  // 5-Stage Logarithmic Barrel Shifter (Single-Cycle Combinational Tree)
  // --------------------------------------------------------------------------
  function automatic [31:0] barrel_shift(
      input [31:0] val,
      input [4:0]  amt,
      input        left_nright
  );
    reg [31:0] s0, s1, s2, s3, s4;
    begin
      if (left_nright) begin
        // Shift Left (MSB-first)
        s0 = amt[0] ? {val[30:0], 1'b0}   : val;
        s1 = amt[1] ? {s0[29:0],  2'b00}  : s0;
        s2 = amt[2] ? {s1[27:0],  4'b0}   : s1;
        s3 = amt[3] ? {s2[23:0],  8'b0}   : s2;
        s4 = amt[4] ? {s3[15:0], 16'b0}   : s3;
      end else begin
        // Shift Right (LSB-first)
        s0 = amt[0] ? {1'b0,   val[31:1]}  : val;
        s1 = amt[1] ? {2'b00,  s0[31:2]}   : s0;
        s2 = amt[2] ? {4'b0,   s1[31:4]}   : s1;
        s3 = amt[3] ? {8'b0,   s2[31:8]}   : s2;
        s4 = amt[4] ? {16'b0,  s3[31:16]}  : s3;
      end
      barrel_shift = s4;
    end
  endfunction

  // Single-bit shift value for autonomous shifting
  wire [31:0] single_shifted = eff_dir ? {tx_shift_reg[30:0], 1'b0} :
                                         {1'b0, tx_shift_reg[31:1]};

  // Manual shift value using instruction's own shift_dir and shift_amt
  wire [31:0] manual_shifted = (shift_amt != 5'd0) ? barrel_shift(tx_shift_reg, shift_amt, shift_dir)
                             : (shift_dir ? {tx_shift_reg[30:0], 1'b0} : {1'b0, tx_shift_reg[31:1]});

  // Parallel load signals
  wire active_load_dir = (csr_tx_clk_sel == SHIFT_CLK_UCODE) ? shift_dir : csr_tx_shifter_dir;
  wire [31:0] load_val = shift_load_src ? crc_out : tx_fifo_head;

  (* keep *) wire load_first   = active_load_dir ? load_val[31] : load_val[0];
  (* keep *) wire manual_first = tx_frame_busy ? (shift_dir ? manual_shifted[31] : manual_shifted[0]) : 1'b1;

  // --------------------------------------------------------------------------
  // SBB-02 event / next-bit taps (same terms that drive the tx_serial_out flop)
  // --------------------------------------------------------------------------
  wire auto_terminal = word_end && !tx_hold_full && !in_flight_crc_xfer;
  assign tx_ev_any  = frame_load || is_manual_shift || is_auto_shift;
  assign tx_ev_auto = is_auto_shift;
  assign tx_ev_term = auto_terminal;
  // Next bit of an autonomous (non-stuff) shift, built only from registers and
  // the timer strobe: the SBB-02 stuffer's run counter uses it, so the
  // microcode / SRAM read stays off that path (FPGA timing).
  assign tx_next_auto = in_flight_crc_xfer ? crc_first :
                        chain_xfer         ? hold_first :
                        (latched_dir ? single_shifted[31] : single_shifted[0]);

  (* keep *) wire auto_bit_base        = stuff_insert                ? stuff_bit :
                                         chain_xfer                  ? hold_first :
                                         (word_end && !tx_hold_full) ? 1'b1 :
                                         (latched_dir ? single_shifted[31] : single_shifted[0]);
  (* keep *) wire idle_or_auto_bit     = is_auto_shift ? auto_bit_base : tx_serial_out;
  (* keep *) wire auto_or_crc_bit      = in_flight_crc_xfer ? crc_first : idle_or_auto_bit;
  (* keep *) wire ucode_load_or_man_bit= shift_load ? load_first : manual_first;
  (* keep *) wire ucode_tx_ev          = frame_load || is_manual_shift;
  (* keep *) wire tx_next_out_w        = ucode_tx_ev ? ucode_load_or_man_bit : auto_or_crc_bit;
  assign tx_next_out = tx_next_out_w;

  // --------------------------------------------------------------------------
  // Sequential Datapath & State Machine
  // --------------------------------------------------------------------------
  always @(posedge clk) begin
    if (!rst_n) begin
      tx_shift_reg  <= 32'h0;
      tx_bit_cnt    <= 6'd0;
      tx_data_phase <= 1'b0;
      tx_frame_busy <= 1'b0;
      tx_frame_done <= 1'b0;
      latched_dir   <= 1'b0;
      tx_serial_out <= 1'b1;
      tx_hold_full  <= 1'b0;
      hold_word     <= 32'h0;
      hold_len      <= 6'd0;
      hold_crc      <= 1'b0;
      tx_crc_word   <= 1'b0;
      crc_fix       <= 1'b0;
    end else if (arb_lost && tx_frame_busy && !frame_load) begin
      tx_frame_busy <= 1'b0;
      tx_bit_cnt    <= 6'd0;
      tx_data_phase <= 1'b0;
      tx_hold_full  <= 1'b0;
      tx_crc_word   <= 1'b0;
      tx_serial_out <= 1'b1;
      tx_frame_done <= 1'b0;
      crc_fix       <= 1'b0;
    end else begin
      crc_fix       <= is_auto_shift && !stuff_insert && ((chain_xfer && hold_crc) || in_flight_crc_xfer);
      tx_frame_done <= 1'b0; // Default: 1-cycle strobe

      // Next-word register: filled by a chained load, emptied by the transfer
      if (chain_load) begin
        hold_word    <= load_val;
        hold_crc     <= shift_load_src;
        hold_len     <= eff_frame_len;
        tx_hold_full <= 1'b1;
      end else if (in_flight_crc_load) begin
        hold_crc      <= 1'b1;
        hold_len      <= eff_chain_len;
        tx_hold_full  <= 1'b1;
        tx_data_phase <= 1'b0;
      end else if (in_flight_tail_load) begin
        hold_word     <= 32'hFFFF_FFFF;
        hold_crc      <= 1'b0;
        hold_len      <= eff_chain_len;
        tx_hold_full  <= 1'b1;
        tx_data_phase <= 1'b0;
      end else if (auto_chain_load) begin
        hold_word     <= tx_fifo_head;
        hold_crc      <= 1'b0;
        hold_len      <= 6'd32;
        tx_hold_full  <= 1'b1;
      end else if (chain_xfer || in_flight_crc_xfer || frame_load) begin
        tx_hold_full <= 1'b0;
      end

      if (frame_load) begin
        tx_crc_word   <= 1'b0;
        tx_data_phase <= 1'b1;
      end else if (in_flight_crc_xfer) begin
        tx_crc_word   <= 1'b1;
        tx_data_phase <= 1'b0;
      end else if (chain_xfer) begin
        tx_crc_word   <= hold_crc;
      end else if (auto_terminal) begin
        tx_crc_word   <= 1'b0;
        tx_data_phase <= 1'b0;
      end

      if (frame_load) begin
        // Parallel load from either TX FIFO head or CRC engine output
        tx_shift_reg  <= load_val;
        tx_bit_cnt    <= eff_frame_len;
        tx_frame_busy <= 1'b1;
        latched_dir   <= active_load_dir;
        tx_serial_out <= load_first;
      end else if (is_manual_shift) begin
        // Manual shift via microcode: uses instruction's shift_dir directly; idle wire holds HIGH
        latched_dir   <= shift_dir;
        tx_shift_reg  <= manual_shifted;
        tx_serial_out <= manual_first;
      end else if (is_auto_shift) begin
        if (stuff_insert) begin
          // SBB-02 inserts a stuff bit: hold the shift register and the frame
          // bit counter (or terminate current word after stuff bit if in_flight_crc_load),
          // present the stuff bit for one bit period.
          tx_serial_out <= stuff_bit;
          if (in_flight_crc_load) tx_bit_cnt <= 6'd1;
        end else if (in_flight_crc_xfer) begin
          // Immediate in-flight CRC transfer on the bit boundary
          tx_shift_reg  <= crc_word;
          tx_bit_cnt    <= eff_chain_len;
          tx_serial_out <= crc_first;
        end else if (chain_xfer) begin
          // Chained word: continue the frame with the next word, no idle bit
          tx_shift_reg  <= next_word;
          tx_bit_cnt    <= hold_len;
          tx_serial_out <= hold_first;
        end else if (tx_bit_cnt <= 6'd1) begin
          // Terminal bit reached: stop bit has been presented on wire.
          // Complete the frame, return to idle, and DO NOT zero-fill onto wire!
          tx_bit_cnt    <= 6'd0;
          tx_frame_busy <= 1'b0;
          tx_frame_done <= 1'b1;
          tx_serial_out <= 1'b1;
        end else begin
          // Non-terminal bit: advance to next bit
          tx_shift_reg  <= single_shifted;
          tx_bit_cnt    <= tx_bit_cnt - 6'd1;
          tx_serial_out <= eff_dir ? single_shifted[31] : single_shifted[0];
        end
      end else begin
        if (in_flight_crc_load) begin
          tx_bit_cnt <= 6'd1;
        end
        if (crc_fix) begin
          // Appended CRC: the LFSR now holds the value after the last data bit's
          // step; bit 0 (or 31) is already on the wire and equals this word's.
          tx_shift_reg <= crc_word;
        end
      end
    end
  end

endmodule
