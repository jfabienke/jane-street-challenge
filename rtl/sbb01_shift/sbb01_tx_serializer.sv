// ============================================================================
// File: rtl/sbb01_shift/sbb01_tx_serializer.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SBB-01 32-bit TX Serializer with 5-stage logarithmic barrel
//              shifter, dynamic frame length counter, and autonomous clocking.
// ============================================================================

`include "proto_defs.svh"

module sbb01_tx_serializer (
    input  wire        clk,
    input  wire        rst_n,

    // Microcode Control Interface
    input  wire        shift_en,         // Microcode single-cycle shift strobe
    input  wire        shift_dir,        // Microcode direction: 0 = Right (LSB first), 1 = Left (MSB first)
    input  wire [4:0]  shift_amt,        // 5-bit barrel shift amount (0 to 31)
    input  wire        shift_load,       // Parallel load from TX FIFO
    input  wire [31:0] tx_fifo_head,     // 32-bit data from TX FIFO head

    // Autonomous Clock & Strobe Inputs
    input  wire        timer0_strobe,    // Baud rate generator pulse from SBB-05
    input  wire        ext_clk_pulse,    // Synchronized pulse from external clock pin

    // CSR Configuration Inputs
    input  wire [5:0]  csr_tx_frame_len, // 1 to 32 bits frame length
    input  wire [1:0]  csr_tx_clk_sel,   // 00=Microcode, 01=Timer0, 10=ExtPin, 11=Reserved
    input  wire        csr_tx_shifter_dir,// Autonomous shift dir: 0 = Right, 1 = Left

    // Serial Data Output & Status Flags
    output wire        tx_serial_out,    // Current serial wire bit
    output reg         tx_frame_busy,    // Active-high while transmission active
    output reg         tx_frame_done,    // 1-cycle terminal strobe
    output reg  [31:0] tx_shift_reg      // Current internal shift register value
);

  // --------------------------------------------------------------------------
  // Bit Counter & Shift Enable Arbitration
  // --------------------------------------------------------------------------
  reg [5:0] tx_bit_cnt;

  // Determine active shift strobe based on clock source selector
  wire auto_shift_strobe;
  assign auto_shift_strobe = (csr_tx_clk_sel == 2'b01) ? timer0_strobe :
                             (csr_tx_clk_sel == 2'b10) ? ext_clk_pulse : 1'b0;

  // Manual shift vs autonomous shift
  wire is_manual_shift = (csr_tx_clk_sel == 2'b00) && shift_en;
  wire is_auto_shift   = (csr_tx_clk_sel != 2'b00) && auto_shift_strobe && tx_frame_busy;

  // Effective direction: manual shifts follow microcode, auto shifts follow CSR
  wire eff_dir = is_manual_shift ? shift_dir : csr_tx_shifter_dir;

  // --------------------------------------------------------------------------
  // Serial Bit Output
  // --------------------------------------------------------------------------
  // LSB-first (eff_dir == 0): wire bit is bit[0]
  // MSB-first (eff_dir == 1): wire bit is bit[31]
  assign tx_serial_out = eff_dir ? tx_shift_reg[31] : tx_shift_reg[0];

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

  // Single-bit shift value
  wire [31:0] single_shifted = eff_dir ? {tx_shift_reg[30:0], 1'b0} :
                                         {1'b0, tx_shift_reg[31:1]};

  // Multi-bit barrel shifted value
  wire [31:0] barrel_shifted = barrel_shift(tx_shift_reg, shift_amt, eff_dir);

  // --------------------------------------------------------------------------
  // Sequential Datapath & State Machine
  // --------------------------------------------------------------------------
  always @(posedge clk) begin
    if (!rst_n) begin
      tx_shift_reg  <= 32'h0;
      tx_bit_cnt    <= 6'd0;
      tx_frame_busy <= 1'b0;
      tx_frame_done <= 1'b0;
    end else begin
      tx_frame_done <= 1'b0; // Default: 1-cycle strobe

      if (shift_load) begin
        // Parallel load from TX FIFO head
        tx_shift_reg  <= tx_fifo_head;
        tx_bit_cnt    <= csr_tx_frame_len;
        tx_frame_busy <= 1'b1;
      end else if (is_manual_shift) begin
        // Manual shift via microcode: multi-bit if shift_amt > 0, else 1-bit
        if (shift_amt != 5'd0) begin
          tx_shift_reg <= barrel_shifted;
        end else begin
          tx_shift_reg <= single_shifted;
        end
      end else if (is_auto_shift) begin
        // Autonomous shift step
        tx_shift_reg <= single_shifted;

        if (tx_bit_cnt <= 6'd1) begin
          // Terminal bit reached
          tx_bit_cnt    <= 6'd0;
          tx_frame_busy <= 1'b0;
          tx_frame_done <= 1'b1;
        end else begin
          tx_bit_cnt <= tx_bit_cnt - 6'd1;
        end
      end
    end
  end

endmodule
