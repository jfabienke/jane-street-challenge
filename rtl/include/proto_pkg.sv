// ============================================================================
// File: rtl/include/proto_pkg.sv
// Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
// Release: 2.4 — Frozen Baseline
// Description: SystemVerilog package containing ISA bitfields, condition codes,
//              CSR address declarations, and architectural constants.
// ============================================================================

`ifndef PROTO_PKG_SV
`define PROTO_PKG_SV

package proto_pkg;

  // --------------------------------------------------------------------------
  // Microcode Instruction Width & Field Positions (64-Bit VLIW Word)
  // --------------------------------------------------------------------------
  localparam int MICROCODE_WIDTH = 64;

  // [63:56] Immediate Operand (8 bits)
  localparam int IMM_MSB = 63;
  localparam int IMM_LSB = 56;
  localparam int IMM_WIDTH = 8;

  // [55:54] Immediate Destination Selector (2 bits)
  localparam int IMM_DEST_MSB = 55;
  localparam int IMM_DEST_LSB = 54;
  typedef enum logic [1:0] {
    IMM_DEST_LOOP_COUNT   = 2'b00,
    IMM_DEST_TIMER0_RELOAD= 2'b01,
    IMM_DEST_BRANCH_ABS   = 2'b10,
    IMM_DEST_CSR_DATA     = 2'b11
  } imm_dest_t;

  // SBB-01 Control Bits [53:44] (10 bits)
  localparam int SHIFT_DIR_BIT  = 53; // 0 = Right (LSB first), 1 = Left (MSB first)
  localparam int SHIFT_EN_BIT   = 52; // Manual shift strobe
  localparam int SHIFT_AMT_MSB  = 51; // 5-bit barrel shift amount
  localparam int SHIFT_AMT_LSB  = 47;
  localparam int SHIFT_LOAD_BIT = 46; // Parallel load TX serializer from TX FIFO
  localparam int CRC_EN_BIT     = 45; // Advance Galois CRC by 1 bit
  localparam int CRC_RESET_BIT  = 44; // Reset CRC register to seed

  // SBB-02 Line Coding Bits [43:41] (3 bits)
  localparam int LINE_ENC_MSB   = 43; // 2-bit line encoding
  localparam int LINE_ENC_LSB   = 42;
  localparam int STUFF_EN_BIT   = 41; // Bit-stuff enable

  // SBB-03 Sequencer Control Bits [40:26] (15 bits)
  localparam int NEXT_ADDR_MSB  = 40;
  localparam int NEXT_ADDR_LSB  = 38;
  typedef enum logic [2:0] {
    NEXT_PC_PLUS_1  = 3'b000,
    NEXT_BRANCH_REL = 3'b001,
    NEXT_BRANCH_ABS = 3'b010,
    NEXT_LOOP_RET   = 3'b011,
    NEXT_TRAP_VEC   = 3'b100
  } next_addr_sel_t;

  localparam int COND_CODE_MSB  = 37;
  localparam int COND_CODE_LSB  = 34;
  typedef enum logic [3:0] {
    COND_ALWAYS         = 4'b0000,
    COND_PIN_HIGH       = 4'b0001,
    COND_PIN_LOW        = 4'b0010,
    COND_TIMER0_ZERO    = 4'b0011,
    COND_TIMER1_ZERO    = 4'b0100,
    COND_CRC_VALID      = 4'b0101,
    COND_TX_FIFO_EMPTY  = 4'b0110,
    COND_TX_FIFO_FULL   = 4'b0111,
    COND_RX_FIFO_EMPTY  = 4'b1000,
    COND_RX_FIFO_FULL   = 4'b1001,
    COND_STUFF_ERR      = 4'b1010,
    COND_ARB_LOST       = 4'b1011,
    COND_GLITCH_TRIG    = 4'b1100,
    COND_TX_FRAME_DONE  = 4'b1101,
    COND_TX_FRAME_BUSY  = 4'b1110,
    COND_RX_FRAME_DONE  = 4'b1111
  } cond_code_t;

  localparam int LOOP_CTRL_MSB  = 33;
  localparam int LOOP_CTRL_LSB  = 32;
  typedef enum logic [1:0] {
    LOOP_NOP            = 2'b00,
    LOOP_LOAD           = 2'b01,
    LOOP_DECR_BRANCH    = 2'b10,
    LOOP_POP            = 2'b11
  } loop_ctrl_t;

  localparam int BRANCH_TARGET_MSB = 31;
  localparam int BRANCH_TARGET_LSB = 26; // Signed 6-bit offset (-32..+31)

  // SBB-04 I/O Matrix Bits [25:18] (8 bits)
  localparam int PIN_OE_MSB     = 25;
  localparam int PIN_OE_LSB     = 22;
  localparam int PIN_OUT_MSB    = 21;
  localparam int PIN_OUT_LSB    = 18;

  // SBB-05 Timing Bits [17:13] (5 bits)
  localparam int TIMER_START_BIT = 17;
  localparam int TIMER_SEL_BIT   = 16;
  localparam int TIMER_MODE_MSB  = 15;
  localparam int TIMER_MODE_LSB  = 14;
  localparam int PACE_WAIT_BIT   = 13;

  // SBB-06 FIFO Bits [12:10] (3 bits)
  localparam int TX_FIFO_POP_BIT  = 12;
  localparam int RX_FIFO_PUSH_BIT = 11;
  localparam int RX_SRC_SEL_BIT   = 10;

  // SBB-07 Host Bridge / CSR Bits [9:0] (10 bits)
  localparam int DMA_REQ_TRIG_BIT = 9;
  localparam int IRQ_ASSERT_BIT   = 8;
  localparam int CSR_STROBE_BIT   = 7;
  localparam int CSR_ADDR_MSB     = 6;
  localparam int CSR_ADDR_LSB     = 0; // 7-bit CSR address [6:0] -> 128 byte CSRs

  // --------------------------------------------------------------------------
  // Flat 128-Byte CSR Address Map (0x00 - 0x7F)
  // --------------------------------------------------------------------------
  localparam logic [6:0] CSR_CORE_ID           = 7'h00; // RO: 0x53 ('S')
  localparam logic [6:0] CSR_CORE_REV          = 7'h01; // RO: 0x24 (Release 2.4)
  localparam logic [6:0] CSR_CORE_CTRL         = 7'h02; // RW: [0]=run, [1]=single_step, [2]=reset_req
  localparam logic [6:0] CSR_CORE_STATUS       = 7'h03; // RO: [0]=halted, [1]=trap_active, [2]=step_done

  // SBB-01 CSRs (0x10 - 0x2F)
  localparam logic [6:0] CSR_CRC_POLY_B0       = 7'h10;
  localparam logic [6:0] CSR_CRC_POLY_B1       = 7'h11;
  localparam logic [6:0] CSR_CRC_POLY_B2       = 7'h12;
  localparam logic [6:0] CSR_CRC_POLY_B3       = 7'h13;
  localparam logic [6:0] CSR_CRC_CONFIG        = 7'h14; // [4:0]=width(1-32), [5]=refin, [6]=refout, [7]=xorout
  localparam logic [6:0] CSR_CRC_SEED_B0       = 7'h15;
  localparam logic [6:0] CSR_CRC_SEED_B1       = 7'h16;
  localparam logic [6:0] CSR_CRC_SEED_B2       = 7'h17;
  localparam logic [6:0] CSR_CRC_SEED_B3       = 7'h18;
  localparam logic [6:0] CSR_CRC_EXPECT_B0     = 7'h19;
  localparam logic [6:0] CSR_CRC_EXPECT_B1     = 7'h1A;
  localparam logic [6:0] CSR_CRC_EXPECT_B2     = 7'h1B;
  localparam logic [6:0] CSR_CRC_EXPECT_B3     = 7'h1C;
  localparam logic [6:0] CSR_TX_FRAME_LEN      = 7'h1D; // [5:0] Frame bit count (1-32)
  localparam logic [6:0] CSR_RX_FRAME_LEN      = 7'h1E; // [5:0] Frame bit count (1-32)
  localparam logic [6:0] CSR_TX_SHIFTER_CTRL   = 7'h1F; // [1:0]=clk_sel, [2]=dir (0=R, 1=L)
  localparam logic [6:0] CSR_RX_SHIFTER_CTRL   = 7'h20; // [1:0]=clk_sel, [2]=auto_arm, [4]=auto_push, [5]=framing_check
  localparam logic [6:0] CSR_SHIFT_CLK_PIN     = 7'h21; // [2:0] pin select for external shift clock
  localparam logic [6:0] CSR_SHIFT_CLK_EDGE    = 7'h22; // [0] 0=rising, 1=falling
  localparam logic [6:0] CSR_DESER_IN_PIN      = 7'h23; // [2:0] pin select for RX deserializer input
  localparam logic [6:0] CSR_HFT_HASH_LO       = 7'h24;
  localparam logic [6:0] CSR_HFT_HASH_HI       = 7'h25;
  localparam logic [6:0] CSR_HFT_CFG           = 7'h26; // [0]=match_upper (0=bits[15:0], 1=bits[31:16])

  // SBB-03 CSRs (0x30 - 0x3F)
  localparam logic [6:0] CSR_TRAP_VECTOR       = 7'h30; // 8-bit trap jump address
  localparam logic [6:0] CSR_COND_PIN_SEL      = 7'h31; // [2:0] pin selector for PIN_HIGH/LOW conditions
  localparam logic [6:0] CSR_EXC_CAUSE         = 7'h32; // RO: Exception cause register

  // SBB-07 Status & DMA CSRs
  localparam logic [6:0] CSR_DMA_CTRL          = 7'h70; // [0]=DMA_DIR (0=TX space, 1=RX data)
  localparam logic [6:0] CSR_DMA_STATUS        = 7'h71; // [4]=RX_OVERRUN, [6]=RX_FRAMING_ERR

endpackage : proto_pkg

`endif // PROTO_PKG_SV
