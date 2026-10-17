#!/usr/bin/env python3
"""
proto_constants.py
Auto-generated from spec/isa_csr.toml by scripts/gen_isa_csr.py.
DO NOT HAND EDIT.
"""

# CSR Register Addresses
CSR_CORE_CTRL              = 0x00 # RW: [0]=run, [1]=single_step, [2]=reset
CSR_CORE_STATUS            = 0x01 # RO: [0]=halted, [1]=trapped, [2]=error, [3]=rx_framing_err, [7:4]=0
CSR_DMA_CTRL               = 0x02 # RW: [0]=dma_en, [1]=dir, [3:2]=watermark
CSR_DMA_STATUS             = 0x03 # RO: [2:0]=tx_occ (0-4), [5:3]=rx_occ (0-4), [6]=rx_overrun, [7]=tx_underrun
CSR_IRQ_MASK               = 0x04 # RW: [0]=tx_empty, [1]=rx_ready, [2]=frame_done, [3]=error_trap
CSR_IRQ_STATUS             = 0x05 # W1C: latched IRQ flags
CSR_TRAP_VECTOR            = 0x06 # RW: 8-bit PC address for hardware exceptions
CSR_COND_PIN_SEL           = 0x07 # RW: [3:0] physical pin (0-7) or internal signal (8-15) for COND_PIN_HIGH/LOW
CSR_TIMER0_RELOAD_LO       = 0x08 # RW: Timer 0 reload [7:0]
CSR_TIMER0_RELOAD_HI       = 0x09 # RW: Timer 0 reload [15:8]
CSR_TIMER0_FRAC            = 0x0A # RW: Timer 0 fractional-N step
CSR_TIMER1_RELOAD_LO       = 0x0B # RW: Timer 1 reload [7:0]
CSR_TIMER1_RELOAD_HI       = 0x0C # RW: Timer 1 reload [15:8]
CSR_TIMER1_FRAC            = 0x0D # RW: Timer 1 fractional-N step
CSR_TIMER_SAMPLE_PT        = 0x0E # RW: Timer 0 sample point threshold
CSR_PRESCALER_DIV          = 0x0F # RW: prescaler divider
CSR_TX_SHIFTER_CTRL        = 0x10 # RW: [1:0]=clk_sel, [2]=dir, [3]=bit_rev, [4]=load_src, [5]=tx_crc_step, [6]=tx_chain (chain words into one frame)
CSR_TX_FRAME_LEN           = 0x11 # RW: [4:0]=TX frame bit count (1-32)
CSR_RX_SHIFTER_CTRL        = 0x12 # RW: [1:0]=clk_sel, [2]=dir, [3]=auto_arm, [4]=auto_push, [5]=framing_check, [6]=rx_crc_step
CSR_RX_FRAME_LEN           = 0x13 # RW: [4:0]=RX frame bit count (1-32)
CSR_SHIFT_CLK_PIN          = 0x14 # RW: [2:0]=pin, [3]=edge (0=rising, 1=falling)
CSR_DESER_IN_PIN           = 0x15 # RW: [2:0]=pin select for RX deserializer
CSR_SYNC_PAT_LO            = 0x16 # RW: RX sync-word pattern [7:0] (bit 0 = last wire bit of the pattern)
CSR_SYNC_PAT_HI            = 0x17 # RW: RX sync-word pattern [15:8]
CSR_LINE_MOD_CONFIG        = 0x18 # RW: [1:0]=mod (11=IrDA SIR), [2]=Manchester pol / IrDA TX pulse pol, [3]=Manchester RX lock edge / IrDA RX echo gate
CSR_STUFFER_CONFIG         = 0x19 # RW: [3:0]=threshold, [4]=en, [5]=rule (0=CAN any-identical, 1=USB ones-only), [6]=run polarity for rule 1 (1=count zeros), [7]=stream mode (multi-word RX, CAN SOF/EOF framing)
CSR_CAN_CTRL               = 0x1A # RW: [0]=CAN frame engine (0 clears error counters), [1]=ACK drive, [2]=active error flags, [3]=ACK check on own frames, [4]=bus-off recovery allowed, [5]=sample point, [6]=error passive, [7]=bus off
CSR_CAN_STATUS             = 0x1B # RO: [0]=stuff err, [1]=CRC err, [2]=form err, [3]=ACK err, [4]=frame OK, [5]=bit err (sticky; cleared like STUFF_ERR), [6]=error passive, [7]=bus-off (live)
CSR_CAN_TEC                = 0x1C # RO: CAN transmit error counter (255 = 255 or more)
CSR_CAN_REC                = 0x1D # RO: CAN receive error counter
CSR_SYNC_CTRL              = 0x1E # RW: [0]=RX sync-word hunt, [4:1]=pattern length-1 (1..16 bits), [5]=reset the CRC on a match; RO [7]=locked
CSR_PUSH_RX_STATUS         = 0x1F # WO: Push tagged RX status word to RX FIFO (Layer 1 contract, Phase F4)
CSR_CRC_CONFIG             = 0x20 # RW: [4:0]=width-1, [5]=refin, [6]=refout, [7]=xorout
CSR_CRC_POLY_B0            = 0x21 # RW: polynomial [7:0]
CSR_CRC_POLY_B1            = 0x22 # RW: polynomial [15:8]
CSR_CRC_POLY_B2            = 0x23 # RW: polynomial [23:16]
CSR_CRC_POLY_B3            = 0x24 # RW: polynomial [31:24]
CSR_CRC_SEED_B0            = 0x25 # RW: seed [7:0]
CSR_CRC_SEED_B1            = 0x26 # RW: seed [15:8]
CSR_CRC_SEED_B2            = 0x27 # RW: seed [23:16]
CSR_CRC_SEED_B3            = 0x28 # RW: seed [31:24]
CSR_CRC_EXPECT_B0          = 0x29 # RW: expected residue [7:0]
CSR_CRC_EXPECT_B1          = 0x2A # RW: expected residue [15:8]
CSR_CRC_EXPECT_B2          = 0x2B # RW: expected residue [23:16]
CSR_CRC_EXPECT_B3          = 0x2C # RW: expected residue [31:24]
CSR_CH0_OUT_SRC            = 0x30 # RW: [2:0] channel 0 out mux
CSR_CH0_OE_SRC             = 0x31 # RW: [2:0] channel 0 oe mux
CSR_CH1_OUT_SRC            = 0x32 # RW: [2:0] channel 1 out mux
CSR_CH1_OE_SRC             = 0x33 # RW: [2:0] channel 1 oe mux
CSR_CH2_OUT_SRC            = 0x34 # RW: [2:0] channel 2 out mux
CSR_CH2_OE_SRC             = 0x35 # RW: [2:0] channel 2 oe mux
CSR_CH3_OUT_SRC            = 0x36 # RW: [2:0] channel 3 out mux
CSR_CH3_OE_SRC             = 0x37 # RW: [2:0] channel 3 oe mux
CSR_IO_CROSSBAR_CH0        = 0x38 # RW: [2:0] pin for logical ch0
CSR_IO_CROSSBAR_CH1        = 0x39 # RW: [2:0] pin for logical ch1
CSR_IO_CROSSBAR_CH2        = 0x3A # RW: [2:0] pin for logical ch2
CSR_IO_CROSSBAR_CH3        = 0x3B # RW: [2:0] pin for logical ch3
CSR_IO_SYNC_STAGES         = 0x3C # RW: [0]=stages (0=2-stage, 1=3-stage)
CSR_IO_GLITCH_CFG          = 0x3D # RW: [1:0]=glitch filter depth
CSR_IO_ARB_CTRL            = 0x3E # RW: [0]=enable, [2:1]=channel, [3]=mode (0=arb/release OE, 1=bit monitor/keep driving)
CSR_IO_SPI_MODE            = 0x3F # RW: [0]=CPHA, [1]=CPOL of the SPI clock output source
CSR_GLITCH_WIDTH           = 0x40 # RW: glitch pulse width in cycles
CSR_GLITCH_TRIGGER         = 0x41 # RW: [2:0]=glitch trigger condition, [7]=W1C clear trigger flag / re-arm event latch
CSR_TIMESTAMP_B0           = 0x42 # RO: timestamp [7:0]
CSR_TIMESTAMP_B1           = 0x43 # RO: timestamp [15:8]
CSR_TIMESTAMP_B2           = 0x44 # RO: timestamp [23:16]
CSR_TIMESTAMP_B3           = 0x45 # RO: timestamp [31:24]
CSR_TIMESTAMP_CFG          = 0x46 # RW: timestamp capture config
CSR_TIMER_RESYNC           = 0x47 # RW: [0]=enable, [2:1]=edge (00=fall, 01=rise, 10=both), [3]=sample point arm, [4]=ignore own TX
CSR_HFT_HASH_LO            = 0x48 # RW: HFT hash match [7:0]
CSR_HFT_HASH_HI            = 0x49 # RW: HFT hash match [15:8]
CSR_HFT_CFG                = 0x4A # RW: [0]=slice (0=bits[15:0], 1=bits[31:16])
CSR_CHIP_ID_REV            = 0x7F # RO: Silicon signature 0x53 ('S')

# Microcode Condition Codes
COND_ALWAYS                = 0x0 # Unconditional (always true)
COND_PIN_HIGH              = 0x1 # Selected pin is logic high
COND_PIN_LOW               = 0x2 # Selected pin is logic low
COND_TIMER0_ZERO           = 0x3 # Timer 0 expired (underflow strobe)
COND_TIMER1_ZERO           = 0x4 # Timer 1 expired (underflow strobe)
COND_CRC_VALID             = 0x5 # CRC residue matches CSR_CRC_EXPECT
COND_TX_FIFO_EMPTY         = 0x6 # TX FIFO has 0 entries
COND_TX_FIFO_FULL          = 0x7 # TX FIFO has 4 entries (full)
COND_RX_FIFO_EMPTY         = 0x8 # RX FIFO has 0 entries
COND_RX_FIFO_FULL          = 0x9 # RX FIFO has 4 entries (full)
COND_STUFF_ERR             = 0xA # Bit stuffing violation detected
COND_ARB_LOST              = 0xB # CAN bus arbitration lost
COND_GLITCH_TRIG           = 0xC # Glitch generator active / triggered
COND_TX_FRAME_DONE         = 0xD # Autonomous TX shifter finished word
COND_TX_FRAME_BUSY         = 0xE # Autonomous TX shifter actively serializing
COND_RX_FRAME_DONE         = 0xF # Autonomous RX deserializer finished word

# Microcode Next Address Selectors
NEXT_PC_PLUS_1             = 0x0 # PC + 1 (sequential)
NEXT_BRANCH_REL            = 0x1 # Relative branch (PC + signed 6-bit offset)
NEXT_BRANCH_ABS            = 0x2 # Absolute branch to immediate target
NEXT_LOOP_RET              = 0x3 # Return from loop
NEXT_TRAP_VEC              = 0x4 # Branch to trap vector
NEXT_WAIT_COND             = 0x5 # Wait until condition met (stall without bubble/delay slot)

# Microcode Shift Clock Selectors
SHIFT_CLK_UCODE            = 0x0 # Microcode-driven shift
SHIFT_CLK_TIMER0           = 0x1 # Timer 0 baud pacer
SHIFT_CLK_TIMER1           = 0x2 # Timer 1 sample pacer
SHIFT_CLK_EXT_PIN          = 0x3 # External shift clock pin

# Microcode Loop Controls
LOOP_NOP                   = 0x0 # No loop operation
LOOP_LOAD                  = 0x1 # Load loop counter from immediate
LOOP_DECR_BRANCH           = 0x2 # Decrement loop counter and branch if != 0
LOOP_LOAD_RX               = 0x3 # Load loop counter from RX holding data [7:0] (masked by imm if non-zero)
