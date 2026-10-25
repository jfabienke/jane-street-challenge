//! CSR register addresses and bitfield definitions for SBB-07.
//! Automatically generated from spec/isa_csr.toml by scripts/gen_isa_csr.py.
//! DO NOT HAND EDIT - REQ-FR-COMP-07 single-source architecture.

#![allow(dead_code)]

pub const CSR_CORE_CTRL             : u8 = 0x00; // RW: [0]=run, [1]=single_step, [2]=reset
pub const CSR_CORE_STATUS           : u8 = 0x01; // RO: [0]=halted, [1]=trapped, [2]=error, [3]=rx_framing_err, [7:4]=0
pub const CSR_DMA_CTRL              : u8 = 0x02; // RW: [0]=dma_en, [1]=dir, [3:2]=watermark
pub const CSR_DMA_STATUS            : u8 = 0x03; // RO: [2:0]=tx_occ (0-4), [5:3]=rx_occ (0-4), [6]=rx_overrun, [7]=tx_underrun
pub const CSR_IRQ_MASK              : u8 = 0x04; // RW: [0]=tx_empty, [1]=rx_ready, [2]=frame_done, [3]=error_trap
pub const CSR_IRQ_STATUS            : u8 = 0x05; // W1C: latched IRQ flags
pub const CSR_TRAP_VECTOR           : u8 = 0x06; // RW: 8-bit PC address for hardware exceptions
pub const CSR_COND_PIN_SEL          : u8 = 0x07; // RW: [3:0]=pin (0-7) or internal signal (8-15) for COND_PIN_HIGH/LOW; [5]=host write updates [7:6] only; [6]=host_flag0/error_passive (sig 11); [7]=host_flag1/bus_off (sig 12)
pub const CSR_TIMER0_RELOAD_LO      : u8 = 0x08; // RW: Timer 0 reload [7:0]
pub const CSR_TIMER0_RELOAD_HI      : u8 = 0x09; // RW: Timer 0 reload [15:8]
pub const CSR_TIMER0_FRAC           : u8 = 0x0A; // RW: Timer 0 fractional-N step
pub const CSR_TIMER1_RELOAD_LO      : u8 = 0x0B; // RW: Timer 1 reload [7:0]
pub const CSR_TIMER1_RELOAD_HI      : u8 = 0x0C; // RW: Timer 1 reload [15:8]
pub const CSR_TIMER1_FRAC           : u8 = 0x0D; // RW: Timer 1 fractional-N step
pub const CSR_TIMER_SAMPLE_PT       : u8 = 0x0E; // RW: Timer 0 sample point threshold
pub const CSR_PRESCALER_DIV         : u8 = 0x0F; // RW: prescaler divider
pub const CSR_TX_SHIFTER_CTRL       : u8 = 0x10; // RW: [1:0]=clk_sel, [2]=dir, [3]=bit_rev, [4]=load_src, [5]=tx_crc_step, [6]=tx_chain (chain words into one frame), [7]=tx_auto_fifo_chain (auto-chain 32-bit TX FIFO words)
pub const CSR_TX_FRAME_LEN          : u8 = 0x11; // RW: [4:0]=TX frame bit count (1-32); microcode write [7:6]=10 terminates current TX word at bit end and chains a [3:0]-bit CRC ([4]=1 gates on !rx_sampled_bit); [7:6]=11 chains a [3:0]-bit recessive tail (0xFFFF_FFFF)
pub const CSR_RX_SHIFTER_CTRL       : u8 = 0x12; // RW: [1:0]=clk_sel, [2]=dir, [3]=auto_arm, [4]=auto_push, [5]=framing_check, [6]=rx_crc_step
pub const CSR_RX_FRAME_LEN          : u8 = 0x13; // RW: [4:0]=RX frame bit count (1-32)
pub const CSR_SHIFT_CLK_PIN         : u8 = 0x14; // RW: [2:0]=pin, [3]=edge (0=rising, 1=falling)
pub const CSR_DESER_IN_PIN          : u8 = 0x15; // RW: [2:0]=pin select for RX deserializer
pub const CSR_SYNC_PAT_LO           : u8 = 0x16; // RW: RX sync-word pattern [7:0] (bit 0 = last wire bit of the pattern)
pub const CSR_SYNC_PAT_HI           : u8 = 0x17; // RW: RX sync-word pattern [15:8]
pub const CSR_LINE_MOD_CONFIG       : u8 = 0x18; // RW: [1:0]=mod (11=IrDA SIR), [2]=Manchester pol / IrDA TX pulse pol, [3]=Manchester RX lock edge / IrDA RX echo gate
pub const CSR_STUFFER_CONFIG        : u8 = 0x19; // RW: [3:0]=threshold, [4]=en, [5]=rule (0=CAN any-identical, 1=USB ones-only), [6]=run polarity for rule 1 (1=count zeros), [7]=stream mode (multi-word RX, CAN SOF/EOF framing)
pub const CSR_SYNC_CTRL             : u8 = 0x1E; // RW: [0]=RX sync-word hunt, [4:1]=pattern length-1 (1..16 bits), [5]=reset the CRC on a match; RO [7]=locked
pub const CSR_PUSH_RX_STATUS        : u8 = 0x1F; // WO: Push tagged RX status word to RX FIFO (Layer 1 contract, Phase F4)
pub const CSR_CRC_CONFIG            : u8 = 0x20; // RW: [4:0]=width-1, [5]=refin, [6]=refout, [7]=xorout
pub const CSR_CRC_POLY_B0           : u8 = 0x21; // RW: polynomial [7:0]
pub const CSR_CRC_POLY_B1           : u8 = 0x22; // RW: polynomial [15:8]
pub const CSR_CRC_POLY_B2           : u8 = 0x23; // RW: polynomial [23:16]
pub const CSR_CRC_POLY_B3           : u8 = 0x24; // RW: polynomial [31:24]
pub const CSR_CRC_SEED_B0           : u8 = 0x25; // RW: seed [7:0]
pub const CSR_CRC_SEED_B1           : u8 = 0x26; // RW: seed [15:8]
pub const CSR_CRC_SEED_B2           : u8 = 0x27; // RW: seed [23:16]
pub const CSR_CRC_SEED_B3           : u8 = 0x28; // RW: seed [31:24]
pub const CSR_CRC_EXPECT_B0         : u8 = 0x29; // RW: expected residue [7:0]
pub const CSR_CRC_EXPECT_B1         : u8 = 0x2A; // RW: expected residue [15:8]
pub const CSR_CRC_EXPECT_B2         : u8 = 0x2B; // RW: expected residue [23:16]
pub const CSR_CRC_EXPECT_B3         : u8 = 0x2C; // RW: expected residue [31:24]
pub const CSR_CH0_OUT_SRC           : u8 = 0x30; // RW: [2:0] channel 0 out mux
pub const CSR_CH0_OE_SRC            : u8 = 0x31; // RW: [2:0] channel 0 oe mux
pub const CSR_CH1_OUT_SRC           : u8 = 0x32; // RW: [2:0] channel 1 out mux
pub const CSR_CH1_OE_SRC            : u8 = 0x33; // RW: [2:0] channel 1 oe mux
pub const CSR_CH2_OUT_SRC           : u8 = 0x34; // RW: [2:0] channel 2 out mux
pub const CSR_CH2_OE_SRC            : u8 = 0x35; // RW: [2:0] channel 2 oe mux
pub const CSR_CH3_OUT_SRC           : u8 = 0x36; // RW: [2:0] channel 3 out mux
pub const CSR_CH3_OE_SRC            : u8 = 0x37; // RW: [2:0] channel 3 oe mux
pub const CSR_IO_CROSSBAR_CH0       : u8 = 0x38; // RW: [2:0] pin for logical ch0
pub const CSR_IO_CROSSBAR_CH1       : u8 = 0x39; // RW: [2:0] pin for logical ch1
pub const CSR_IO_CROSSBAR_CH2       : u8 = 0x3A; // RW: [2:0] pin for logical ch2
pub const CSR_IO_CROSSBAR_CH3       : u8 = 0x3B; // RW: [2:0] pin for logical ch3
pub const CSR_IO_SYNC_STAGES        : u8 = 0x3C; // RW: [0]=stages (0=2-stage, 1=3-stage)
pub const CSR_IO_GLITCH_CFG         : u8 = 0x3D; // RW: [1:0]=glitch filter depth
pub const CSR_IO_ARB_CTRL           : u8 = 0x3E; // RW: [0]=enable, [2:1]=channel, [3]=mode (0=arb/release OE, 1=bit monitor/keep driving)
pub const CSR_IO_SPI_MODE           : u8 = 0x3F; // RW: [0]=CPHA, [1]=CPOL of the SPI clock output source
pub const CSR_GLITCH_WIDTH          : u8 = 0x40; // RW: glitch pulse width in cycles
pub const CSR_GLITCH_TRIGGER        : u8 = 0x41; // RW: [2:0]=glitch trigger condition, [7]=W1C clear glitch trigger flag
pub const CSR_TIMESTAMP_B0          : u8 = 0x42; // RO: timestamp [7:0]
pub const CSR_TIMESTAMP_B1          : u8 = 0x43; // RO: timestamp [15:8]
pub const CSR_TIMESTAMP_B2          : u8 = 0x44; // RO: timestamp [23:16]
pub const CSR_TIMESTAMP_B3          : u8 = 0x45; // RO: timestamp [31:24]
pub const CSR_TIMESTAMP_CFG         : u8 = 0x46; // RW: timestamp capture config
pub const CSR_TIMER_RESYNC          : u8 = 0x47; // RW: [0]=enable, [2:1]=edge (00=fall, 01=rise, 10=both), [3]=sample point arm, [4]=ignore own TX
pub const CSR_HFT_HASH_LO           : u8 = 0x48; // RW: HFT hash match [7:0]
pub const CSR_HFT_HASH_HI           : u8 = 0x49; // RW: HFT hash match [15:8]
pub const CSR_HFT_CFG               : u8 = 0x4A; // RW: [0]=slice (0=bits[15:0], 1=bits[31:16])
pub const CSR_EVENT_LATCH_CTRL      : u8 = 0x4B; // RW: [2:0]=pin_sel, [4:3]=mode (00=off, 01=rise/high, 10=fall/low, 11=both), [6:5]=src_sel (00=pin_edge, 01=pin_level, 10=timer_zero, 11=match), [7]=W1C clear event_latch
pub const CSR_CHIP_ID_REV           : u8 = 0x7F; // RO: Silicon signature 0x53 ('S')

/// CoreCtrl (CSR_CORE_CTRL) Bit definitions
pub struct CoreCtrl;
impl CoreCtrl {
    pub const RUN                 : u8 = 1 << 0; // Core Run (1=Execute, 0=Pause without state loss)
    pub const STEP                : u8 = 1 << 1; // Single-Step (advances 1 instruction through pipeline)
    pub const RESET               : u8 = 1 << 2; // Core Reset (1-cycle synchronous reset to PC=0)
}

/// CoreStatus (CSR_CORE_STATUS) Bit definitions
pub struct CoreStatus;
impl CoreStatus {
    pub const HALTED              : u8 = 1 << 0; // Sequencer is halted
    pub const TRAPPED             : u8 = 1 << 1; // Exception trap condition asserted
    pub const ERROR               : u8 = 1 << 2; // Core error latched
    pub const RX_FRAMING_ERR      : u8 = 1 << 3; // RX framing error latched
}

/// DmaCtrl (CSR_DMA_CTRL) Bit definitions
pub struct DmaCtrl;
impl DmaCtrl {
    pub const DMA_EN              : u8 = 1 << 0; // DMA Enable
    pub const DIR_RX              : u8 = 1 << 1; // 0 = TX (Host-to-ASIC), 1 = RX (ASIC-to-Host)
    pub const WATERMARK_MASK      : u8 = 0x0C; // Watermark selection mask
    pub const WM_NOT_FULL_EMPTY   : u8 = 0x00; // Watermark: not full (TX) / not empty (RX)
    pub const WM_HALF             : u8 = 0x04; // Watermark: half (2 words)
    pub const WM_NEAR             : u8 = 0x08; // Watermark: near empty (TX) / near full (RX)
    pub const WM_EMPTY_FULL       : u8 = 0x0C; // Watermark: empty (TX) / full (RX)
}

/// DmaStatus (CSR_DMA_STATUS) Bit definitions
pub struct DmaStatus;
impl DmaStatus {
    pub const TX_OCC_MASK         : u8 = 0x07; // TX FIFO occupancy (0..4 words)
    pub const RX_OCC_MASK         : u8 = 0x38; // RX FIFO occupancy (0..4 words)
    pub const RX_OVERRUN          : u8 = 1 << 6; // RX FIFO overrun (sticky; cleared by TRAP_ACK)
    pub const TX_UNDERRUN         : u8 = 1 << 7; // TX FIFO underrun (sticky; cleared by TRAP_ACK)
}

/// IrqFlags (CSR_IRQ_STATUS) Bit definitions
pub struct IrqFlags;
impl IrqFlags {
    pub const TX_EMPTY            : u8 = 1 << 0; // TX FIFO empty interrupt
    pub const RX_READY            : u8 = 1 << 1; // RX FIFO ready (data available) interrupt
    pub const FRAME_DONE          : u8 = 1 << 2; // Frame transmission/reception complete
    pub const TRAP_ACK            : u8 = 1 << 3; // Error / stuff trap interrupt (write 1 to acknowledge)
    pub const UCODE_IRQ           : u8 = 1 << 4; // Microcode-asserted interrupt (irq_assert instruction)
}

/// ChOutSrc (CSR_CH0_OUT_SRC) Bit definitions
pub struct ChOutSrc;
impl ChOutSrc {
    pub const PIN_LATCH           : u8 = 0x00; // Microcode pin latch
    pub const TX_SHIFT            : u8 = 0x01; // Autonomous TX shifter
    pub const LINE_CODER          : u8 = 0x02; // SBB-02 line coder (NRZ/NRZI/Manchester/IrDA)
    pub const TIMER_CLK           : u8 = 0x03; // Timer clock (toggles on Timer 0 strobe)
    pub const GLITCH              : u8 = 0x04; // Glitch pulse generator
    pub const SPI_CLK             : u8 = 0x05; // SPI clock (CPOL/CPHA from CSR_IO_SPI_MODE)
}

/// ChOeSrc (CSR_CH0_OE_SRC) Bit definitions
pub struct ChOeSrc;
impl ChOeSrc {
    pub const PIN_LATCH           : u8 = 0x00; // Microcode pin OE latch
    pub const FIXED_IN            : u8 = 0x01; // Fixed input (OE = 0)
    pub const TX_ACTIVE           : u8 = 0x02; // Active during TX frame transmission
    pub const OD_ACTIVE_LOW       : u8 = 0x03; // Open-drain active-low
    pub const FIXED_OUT           : u8 = 0x04; // Fixed output (OE = 1)
}

/// CondPinInternal (CSR_COND_PIN_SEL) Bit definitions
pub struct CondPinInternal;
impl CondPinInternal {
    pub const RX_SAMPLED_BIT      : u8 = 0x08; // Internal: Last destuffed/decoded RX bit
    pub const BIT_MONITOR_ERR     : u8 = 0x09; // Internal: Latency-matched bit comparator error / arbitration lost
    pub const EVENT_LATCH         : u8 = 0x0A; // Internal: Dedicated event latch sticky flag (CSR_EVENT_LATCH_CTRL)
    pub const HOST_FLAG0          : u8 = 0x0B; // Internal: Generic host flag 0 (e.g. CAN error-passive state)
    pub const HOST_FLAG1          : u8 = 0x0C; // Internal: Generic host flag 1 (e.g. CAN bus-off state)
    pub const ERROR_PASSIVE       : u8 = 0x0B; // Alias of HOST_FLAG0 for CAN fault confinement
    pub const BUS_OFF             : u8 = 0x0C; // Alias of HOST_FLAG1 for CAN fault confinement
    pub const TIMER0_RUNNING      : u8 = 0x0D; // Internal: Timer 0 active countdown status
    pub const TIMER1_RUNNING      : u8 = 0x0E; // Internal: Timer 1 active countdown status
    pub const SYNC_LOCKED         : u8 = 0x0F; // Internal: RX sync detector locked flag
    pub const HOST_FLAGS_ONLY     : u8 = 1 << 5; // Host write updates [7:6] without modifying [3:0] selector
    pub const HOST_FLAG0_BIT      : u8 = 1 << 6; // Host flag 0 exposed on internal signal 11
    pub const HOST_FLAG1_BIT      : u8 = 1 << 7; // Host flag 1 exposed on internal signal 12
    pub const HOST_ERROR_PASSIVE  : u8 = 1 << 6; // Alias of HOST_FLAG0_BIT for CAN error-passive
    pub const HOST_BUS_OFF        : u8 = 1 << 7; // Alias of HOST_FLAG1_BIT for CAN bus-off
}

/// EventLatchCtrl (CSR_EVENT_LATCH_CTRL) Bit definitions
pub struct EventLatchCtrl;
impl EventLatchCtrl {
    pub const PIN_SEL_MASK        : u8 = 0x07; // Independent pin selector [2:0] (sync_uio_in[0..7])
    pub const MODE_OFF            : u8 = 0x00; // Event latch disabled
    pub const MODE_RISE_HIGH      : u8 = 0x08; // Rising edge (src=00) or active-high level catch (src=01)
    pub const MODE_FALL_LOW       : u8 = 0x10; // Falling edge (src=00) or active-low level catch (src=01)
    pub const MODE_BOTH           : u8 = 0x18; // Both edges
    pub const SRC_PIN_EDGE        : u8 = 0x00; // Source 00: Pin edge on sync_uio_in[pin_sel]
    pub const SRC_PIN_LEVEL       : u8 = 0x20; // Source 01: Pin level/pulse catch on sync_uio_in[pin_sel]
    pub const SRC_TIMER_ZERO      : u8 = 0x40; // Source 10: Timer terminal count ([3]=timer0_zero, [4]=timer1_zero)
    pub const SRC_MATCH           : u8 = 0x60; // Source 11: Protocol match ([3]=sfd_event, [4]=hft_match)
    pub const CLEAR               : u8 = 1 << 7; // Write-1-to-clear sticky event_latch flag
}

/// IoArbCtrl (CSR_IO_ARB_CTRL) Bit definitions
pub struct IoArbCtrl;
impl IoArbCtrl {
    pub const ENABLE              : u8 = 1 << 0; // Comparator enable
    pub const CH_MASK             : u8 = 0x06; // Channel selection mask [2:1]
    pub const MODE_BIT_ERR        : u8 = 1 << 3; // Mode: 0 = CAN arbitration (release OE), 1 = Bit error monitor (keep driving)
}

/// TimerResync (CSR_TIMER_RESYNC) Bit definitions
pub struct TimerResync;
impl TimerResync {
    pub const ENABLE              : u8 = 1 << 0; // Enable edge-resync bit timer on Timer 1
    pub const EDGE_MASK           : u8 = 0x06; // Edge selection mask [2:1]
    pub const EDGE_FALLING        : u8 = 0x00; // Resync on falling edge (dominant / start bit)
    pub const EDGE_RISING         : u8 = 0x02; // Resync on rising edge
    pub const EDGE_BOTH           : u8 = 0x04; // Resync on both edges (toggle)
    pub const ARM_SAMPLE_PT       : u8 = 1 << 3; // Arm with CSR_TIMER_SAMPLE_PT (1) or half-bit reload (0)
    pub const IGNORE_OWN_TX       : u8 = 1 << 4; // Ignore edges when tx_frame_busy is active
}
