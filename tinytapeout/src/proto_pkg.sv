// ============================================================================
// File: proto_pkg.sv
// Project: Jane Street Protocol Emulator ASIC
// Release: 2.4 — Single-Source Generated Baseline
// Description: VLIW Microcode ISA, condition codes, CSR address declarations, and architectural constants.
// NOTE: DO NOT HAND EDIT - generated from spec/isa_csr.toml by scripts/gen_isa_csr.py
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
  localparam int SHIFT_AMT_MSB  = 51; // 5-bit barrel shift amount MSB (0 = shift 1 bit)
  localparam int SHIFT_AMT_LSB  = 47;
  localparam int SHIFT_LOAD_BIT = 46; // Parallel load TX serializer from TX FIFO / CRC
  localparam int CRC_EN_BIT     = 45; // Advance Galois CRC by 1 bit
  localparam int CRC_RESET_BIT  = 44; // Reset CRC register to seed

  // SBB-02 Line Coding Bits [43:41] (3 bits)
  localparam int LINE_MOD_EN_BIT   = 43; // Enable line modulation
  localparam int STUFF_EN_BIT      = 42; // Enable bit-stuffing/destuffing
  localparam int STUFF_ERR_CLR_BIT = 41; // Clear bit-stuff violation exception

  // SBB-03 Sequencer Control Bits [40:26] (15 bits)
  localparam int NEXT_ADDR_MSB  = 40;
  localparam int NEXT_ADDR_LSB  = 38;
  typedef enum logic [2:0] {
    NEXT_PC_PLUS_1  = 3'b000,
    NEXT_BRANCH_REL = 3'b001,
    NEXT_BRANCH_ABS = 3'b010,
    NEXT_LOOP_RET   = 3'b011,
    NEXT_TRAP_VEC   = 3'b100,
    NEXT_WAIT_COND  = 3'b101
  } next_addr_sel_t;

  // 4-way clock selector for TX & RX shifters
  typedef enum logic [1:0] {
    SHIFT_CLK_UCODE   = 2'b00,
    SHIFT_CLK_TIMER0  = 2'b01,
    SHIFT_CLK_TIMER1  = 2'b10,
    SHIFT_CLK_EXT_PIN = 2'b11
  } shift_clk_sel_t;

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
    LOOP_LOAD_RX        = 2'b11
  } loop_ctrl_t;

  localparam int BRANCH_TARGET_MSB = 31;
  localparam int BRANCH_TARGET_LSB = 26; // Signed 6-bit relative offset (-32..+31)

  // SBB-04 I/O Matrix Bits [25:18] (8 bits)
  localparam int PIN_OUT_MSB    = 25; // PIN_OUT_VAL[3:0]
  localparam int PIN_OUT_LSB    = 22;
  localparam int PIN_OE_MSB     = 21; // PIN_OE_EN[3:0]
  localparam int PIN_OE_LSB     = 18;

  // SBB-05 Timing Bits [17:13] (5 bits)
  localparam int TIMER_START_BIT = 17;
  localparam int TIMER_SEL_BIT   = 16;
  localparam int TIMER_MODE_MSB  = 15;
  localparam int TIMER_MODE_LSB  = 14;
  localparam int PACE_WAIT_BIT   = 13;

  typedef enum logic [1:0] {
    TIMER_MODE_ONESHOT  = 2'b00,
    TIMER_MODE_PERIODIC = 2'b01,
    TIMER_MODE_RESERVED = 2'b10,
    TIMER_MODE_HALT     = 2'b11
  } timer_mode_t;

  typedef enum logic [1:0] {
    TS_TRIG_PIN_EDGE    = 2'b00,
    TS_TRIG_HFT_MATCH   = 2'b01,
    TS_TRIG_UCODE       = 2'b10,
    TS_TRIG_SFD_MATCH   = 2'b11
  } timestamp_trig_t;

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
  // Flat 128-Byte CSR Address Map (0x00 - 0x7F) - Authoritative SBB-07 §4
  // --------------------------------------------------------------------------
  localparam logic [6:0] CSR_CORE_CTRL          = 7'h00; // RW: [0]=run, [1]=single_step, [2]=reset
  localparam logic [6:0] CSR_CORE_STATUS        = 7'h01; // RO: [0]=halted, [1]=trapped, [2]=error, [3]=rx_framing_err, [7:4]=0
  localparam logic [6:0] CSR_DMA_CTRL           = 7'h02; // RW: [0]=dma_en, [1]=dir, [3:2]=watermark
  localparam logic [6:0] CSR_DMA_STATUS         = 7'h03; // RO: [2:0]=tx_occ (0-4), [5:3]=rx_occ (0-4), [6]=rx_overrun, [7]=tx_underrun
  localparam logic [6:0] CSR_IRQ_MASK           = 7'h04; // RW: [0]=tx_empty, [1]=rx_ready, [2]=frame_done, [3]=error_trap
  localparam logic [6:0] CSR_IRQ_STATUS         = 7'h05; // W1C: latched IRQ flags
  localparam logic [6:0] CSR_TRAP_VECTOR        = 7'h06; // RW: 8-bit PC address for hardware exceptions
  localparam logic [6:0] CSR_COND_PIN_SEL       = 7'h07; // RW: [3:0] physical pin (0-7) or internal signal (8-15) for COND_PIN_HIGH/LOW
  localparam logic [6:0] CSR_TIMER0_RELOAD_LO   = 7'h08; // RW: Timer 0 reload [7:0]
  localparam logic [6:0] CSR_TIMER0_RELOAD_HI   = 7'h09; // RW: Timer 0 reload [15:8]
  localparam logic [6:0] CSR_TIMER0_FRAC        = 7'h0A; // RW: Timer 0 fractional-N step
  localparam logic [6:0] CSR_TIMER1_RELOAD_LO   = 7'h0B; // RW: Timer 1 reload [7:0]
  localparam logic [6:0] CSR_TIMER1_RELOAD_HI   = 7'h0C; // RW: Timer 1 reload [15:8]
  localparam logic [6:0] CSR_TIMER1_FRAC        = 7'h0D; // RW: Timer 1 fractional-N step
  localparam logic [6:0] CSR_TIMER_SAMPLE_PT    = 7'h0E; // RW: Timer 0 sample point threshold
  localparam logic [6:0] CSR_PRESCALER_DIV      = 7'h0F; // RW: prescaler divider
  localparam logic [6:0] CSR_TX_SHIFTER_CTRL    = 7'h10; // RW: [1:0]=clk_sel, [2]=dir, [3]=bit_rev, [4]=load_src, [5]=tx_crc_step, [6]=tx_chain (chain words into one frame)
  localparam logic [6:0] CSR_TX_FRAME_LEN       = 7'h11; // RW: [4:0]=TX frame bit count (1-32)
  localparam logic [6:0] CSR_RX_SHIFTER_CTRL    = 7'h12; // RW: [1:0]=clk_sel, [2]=dir, [3]=auto_arm, [4]=auto_push, [5]=framing_check, [6]=rx_crc_step
  localparam logic [6:0] CSR_RX_FRAME_LEN       = 7'h13; // RW: [4:0]=RX frame bit count (1-32)
  localparam logic [6:0] CSR_SHIFT_CLK_PIN      = 7'h14; // RW: [2:0]=pin, [3]=edge (0=rising, 1=falling)
  localparam logic [6:0] CSR_DESER_IN_PIN       = 7'h15; // RW: [2:0]=pin select for RX deserializer
  localparam logic [6:0] CSR_SYNC_PAT_LO        = 7'h16; // RW: RX sync-word pattern [7:0] (bit 0 = last wire bit of the pattern)
  localparam logic [6:0] CSR_SYNC_PAT_HI        = 7'h17; // RW: RX sync-word pattern [15:8]
  localparam logic [6:0] CSR_LINE_MOD_CONFIG    = 7'h18; // RW: [1:0]=mod (11=IrDA SIR), [2]=Manchester pol / IrDA TX pulse pol, [3]=Manchester RX lock edge / IrDA RX echo gate
  localparam logic [6:0] CSR_STUFFER_CONFIG     = 7'h19; // RW: [3:0]=threshold, [4]=en, [5]=rule (0=CAN any-identical, 1=USB ones-only), [6]=run polarity for rule 1 (1=count zeros), [7]=stream mode (multi-word RX, CAN SOF/EOF framing)
  localparam logic [6:0] CSR_CAN_CTRL           = 7'h1A; // RW: [0]=CAN frame engine (0 clears error counters), [1]=ACK drive, [2]=active error flags, [3]=ACK check on own frames, [4]=bus-off recovery allowed, [5]=sample point, [6]=error passive, [7]=bus off
  localparam logic [6:0] CSR_CAN_STATUS         = 7'h1B; // RO: [0]=stuff err, [1]=CRC err, [2]=form err, [3]=ACK err, [4]=frame OK, [5]=bit err (sticky; cleared like STUFF_ERR), [6]=error passive, [7]=bus-off (live)
  localparam logic [6:0] CSR_CAN_TEC            = 7'h1C; // RO: CAN transmit error counter (255 = 255 or more)
  localparam logic [6:0] CSR_CAN_REC            = 7'h1D; // RO: CAN receive error counter
  localparam logic [6:0] CSR_SYNC_CTRL          = 7'h1E; // RW: [0]=RX sync-word hunt, [4:1]=pattern length-1 (1..16 bits), [5]=reset the CRC on a match; RO [7]=locked
  localparam logic [6:0] CSR_PUSH_RX_STATUS     = 7'h1F; // WO: Push tagged RX status word to RX FIFO (Layer 1 contract, Phase F4)
  localparam logic [6:0] CSR_CRC_CONFIG         = 7'h20; // RW: [4:0]=width-1, [5]=refin, [6]=refout, [7]=xorout
  localparam logic [6:0] CSR_CRC_POLY_B0        = 7'h21; // RW: polynomial [7:0]
  localparam logic [6:0] CSR_CRC_POLY_B1        = 7'h22; // RW: polynomial [15:8]
  localparam logic [6:0] CSR_CRC_POLY_B2        = 7'h23; // RW: polynomial [23:16]
  localparam logic [6:0] CSR_CRC_POLY_B3        = 7'h24; // RW: polynomial [31:24]
  localparam logic [6:0] CSR_CRC_SEED_B0        = 7'h25; // RW: seed [7:0]
  localparam logic [6:0] CSR_CRC_SEED_B1        = 7'h26; // RW: seed [15:8]
  localparam logic [6:0] CSR_CRC_SEED_B2        = 7'h27; // RW: seed [23:16]
  localparam logic [6:0] CSR_CRC_SEED_B3        = 7'h28; // RW: seed [31:24]
  localparam logic [6:0] CSR_CRC_EXPECT_B0      = 7'h29; // RW: expected residue [7:0]
  localparam logic [6:0] CSR_CRC_EXPECT_B1      = 7'h2A; // RW: expected residue [15:8]
  localparam logic [6:0] CSR_CRC_EXPECT_B2      = 7'h2B; // RW: expected residue [23:16]
  localparam logic [6:0] CSR_CRC_EXPECT_B3      = 7'h2C; // RW: expected residue [31:24]
  localparam logic [6:0] CSR_CH0_OUT_SRC        = 7'h30; // RW: [2:0] channel 0 out mux
  localparam logic [6:0] CSR_CH0_OE_SRC         = 7'h31; // RW: [2:0] channel 0 oe mux
  localparam logic [6:0] CSR_CH1_OUT_SRC        = 7'h32; // RW: [2:0] channel 1 out mux
  localparam logic [6:0] CSR_CH1_OE_SRC         = 7'h33; // RW: [2:0] channel 1 oe mux
  localparam logic [6:0] CSR_CH2_OUT_SRC        = 7'h34; // RW: [2:0] channel 2 out mux
  localparam logic [6:0] CSR_CH2_OE_SRC         = 7'h35; // RW: [2:0] channel 2 oe mux
  localparam logic [6:0] CSR_CH3_OUT_SRC        = 7'h36; // RW: [2:0] channel 3 out mux
  localparam logic [6:0] CSR_CH3_OE_SRC         = 7'h37; // RW: [2:0] channel 3 oe mux
  localparam logic [6:0] CSR_IO_CROSSBAR_CH0    = 7'h38; // RW: [2:0] pin for logical ch0
  localparam logic [6:0] CSR_IO_CROSSBAR_CH1    = 7'h39; // RW: [2:0] pin for logical ch1
  localparam logic [6:0] CSR_IO_CROSSBAR_CH2    = 7'h3A; // RW: [2:0] pin for logical ch2
  localparam logic [6:0] CSR_IO_CROSSBAR_CH3    = 7'h3B; // RW: [2:0] pin for logical ch3
  localparam logic [6:0] CSR_IO_SYNC_STAGES     = 7'h3C; // RW: [0]=stages (0=2-stage, 1=3-stage)
  localparam logic [6:0] CSR_IO_GLITCH_CFG      = 7'h3D; // RW: [1:0]=glitch filter depth
  localparam logic [6:0] CSR_IO_ARB_CTRL        = 7'h3E; // RW: [0]=enable, [2:1]=channel, [3]=mode (0=arb/release OE, 1=bit monitor/keep driving)
  localparam logic [6:0] CSR_IO_SPI_MODE        = 7'h3F; // RW: [0]=CPHA, [1]=CPOL of the SPI clock output source
  localparam logic [6:0] CSR_GLITCH_WIDTH       = 7'h40; // RW: glitch pulse width in cycles
  localparam logic [6:0] CSR_GLITCH_TRIGGER     = 7'h41; // RW: [2:0]=glitch trigger condition, [7]=W1C clear trigger flag / re-arm event latch
  localparam logic [6:0] CSR_TIMESTAMP_B0       = 7'h42; // RO: timestamp [7:0]
  localparam logic [6:0] CSR_TIMESTAMP_B1       = 7'h43; // RO: timestamp [15:8]
  localparam logic [6:0] CSR_TIMESTAMP_B2       = 7'h44; // RO: timestamp [23:16]
  localparam logic [6:0] CSR_TIMESTAMP_B3       = 7'h45; // RO: timestamp [31:24]
  localparam logic [6:0] CSR_TIMESTAMP_CFG      = 7'h46; // RW: timestamp capture config
  localparam logic [6:0] CSR_TIMER_RESYNC       = 7'h47; // RW: [0]=enable, [2:1]=edge (00=fall, 01=rise, 10=both), [3]=sample point arm, [4]=ignore own TX
  localparam logic [6:0] CSR_HFT_HASH_LO        = 7'h48; // RW: HFT hash match [7:0]
  localparam logic [6:0] CSR_HFT_HASH_HI        = 7'h49; // RW: HFT hash match [15:8]
  localparam logic [6:0] CSR_HFT_CFG            = 7'h4A; // RW: [0]=slice (0=bits[15:0], 1=bits[31:16])
  localparam logic [6:0] CSR_CHIP_ID_REV        = 7'h7F; // RO: Silicon signature 0x53 ('S')

endpackage : proto_pkg

`endif // PROTO_PKG_SV
