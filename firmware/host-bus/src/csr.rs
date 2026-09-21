//! CSR register addresses and bitfield definitions for SBB-07.
//! Reference: SBB-07 Specification and Architecture Requirements Specification (ARS).

// Execution Control & Status
pub const CSR_CORE_CTRL: u8          = 0x00;
pub const CSR_CORE_STATUS: u8        = 0x01;
pub const CSR_DMA_CTRL: u8           = 0x02;
pub const CSR_DMA_STATUS: u8         = 0x03;
pub const CSR_IRQ_MASK: u8           = 0x04;
pub const CSR_IRQ_STATUS: u8         = 0x05;
pub const CSR_TRAP_VECTOR: u8        = 0x06;
pub const CSR_COND_PIN_SEL: u8       = 0x07;

// SBB-05 Timers
pub const CSR_TIMER0_RELOAD_LO: u8   = 0x08;
pub const CSR_TIMER0_RELOAD_HI: u8   = 0x09;
pub const CSR_TIMER0_FRAC: u8        = 0x0A;
pub const CSR_TIMER1_RELOAD_LO: u8   = 0x0B;
pub const CSR_TIMER1_RELOAD_HI: u8   = 0x0C;
pub const CSR_TIMER1_FRAC: u8        = 0x0D;
pub const CSR_TIMER_SAMPLE_PT: u8    = 0x0E;
pub const CSR_PRESCALER_DIV: u8      = 0x0F;

// SBB-01 Shift & Deserializer
pub const CSR_TX_SHIFTER_CTRL: u8    = 0x10;
pub const CSR_TX_FRAME_LEN: u8       = 0x11;
pub const CSR_RX_SHIFTER_CTRL: u8    = 0x12;
pub const CSR_RX_FRAME_LEN: u8       = 0x13;
pub const CSR_SHIFT_CLK_PIN: u8      = 0x14;
pub const CSR_DESER_IN_PIN: u8       = 0x15;

// SBB-02 Line Coding & Framing
pub const CSR_LINE_MOD_CONFIG: u8    = 0x18;
pub const CSR_STUFFER_CONFIG: u8     = 0x19;

// SBB-01 CRC Subsystem
pub const CSR_CRC_CONFIG: u8         = 0x20;
pub const CSR_CRC_POLY_B0: u8        = 0x21;
pub const CSR_CRC_POLY_B1: u8        = 0x22;
pub const CSR_CRC_POLY_B2: u8        = 0x23;
pub const CSR_CRC_POLY_B3: u8        = 0x24;
pub const CSR_CRC_SEED_B0: u8        = 0x25;
pub const CSR_CRC_SEED_B1: u8        = 0x26;
pub const CSR_CRC_SEED_B2: u8        = 0x27;
pub const CSR_CRC_SEED_B3: u8        = 0x28;
pub const CSR_CRC_EXPECT_B0: u8      = 0x29;
pub const CSR_CRC_EXPECT_B1: u8      = 0x2A;
pub const CSR_CRC_EXPECT_B2: u8      = 0x2B;
pub const CSR_CRC_EXPECT_B3: u8      = 0x2C;
pub const CSR_CRC_OUT_B0: u8         = 0x2D;
pub const CSR_CRC_OUT_B1: u8         = 0x2E;
pub const CSR_CRC_OUT_B2: u8         = 0x2F;
pub const CSR_CRC_OUT_B3: u8         = 0x30;

// SBB-04 I/O Crossbar & Filtering
pub const CSR_CH0_OUT_SRC: u8        = 0x30;
pub const CSR_CH0_OE_SRC: u8         = 0x31;
pub const CSR_CH1_OUT_SRC: u8        = 0x32;
pub const CSR_CH1_OE_SRC: u8         = 0x33;
pub const CSR_CH2_OUT_SRC: u8        = 0x34;
pub const CSR_CH2_OE_SRC: u8         = 0x35;
pub const CSR_CH3_OUT_SRC: u8        = 0x36;
pub const CSR_CH3_OE_SRC: u8         = 0x37;
pub const CSR_IO_CROSSBAR_CH0: u8    = 0x38;
pub const CSR_IO_CROSSBAR_CH1: u8    = 0x39;
pub const CSR_IO_CROSSBAR_CH2: u8    = 0x3A;
pub const CSR_IO_CROSSBAR_CH3: u8    = 0x3B;
pub const CSR_IO_SYNC_STAGES: u8     = 0x3C;
pub const CSR_IO_GLITCH_CFG: u8      = 0x3D;

// SBB-05 Glitch & Timestamping
pub const CSR_GLITCH_WIDTH: u8       = 0x40;
pub const CSR_GLITCH_TRIGGER: u8     = 0x41;
pub const CSR_TIMESTAMP_B0: u8       = 0x42;
pub const CSR_TIMESTAMP_B1: u8       = 0x43;
pub const CSR_TIMESTAMP_B2: u8       = 0x44;
pub const CSR_TIMESTAMP_B3: u8       = 0x45;
pub const CSR_TIMESTAMP_CFG: u8      = 0x46;

// SBB-01 HFT Symbol Match
pub const CSR_HFT_HASH_LO: u8        = 0x48;
pub const CSR_HFT_HASH_HI: u8        = 0x49;
pub const CSR_HFT_CFG: u8            = 0x4A;

pub const CSR_CHIP_ID_REV: u8       = 0x7F;

/// CSR_CORE_CTRL (0x00) Bit definitions
pub struct CoreCtrl;
impl CoreCtrl {
    pub const RUN: u8   = 1 << 0;
    pub const STEP: u8  = 1 << 1;
    pub const RESET: u8 = 1 << 2;
}

/// CSR_CORE_STATUS (0x01) Bit definitions
pub struct CoreStatus;
impl CoreStatus {
    pub const HALTED: u8       = 1 << 0;
    pub const TRAPPED: u8      = 1 << 1;
    pub const STEP_DONE: u8    = 1 << 2;
    pub const COND_MET: u8     = 1 << 3;
    pub const CRC_VALID: u8    = 1 << 4;
    pub const TX_BUSY: u8      = 1 << 5;
    pub const RX_VALID: u8     = 1 << 6;
    pub const ERROR_STICKY: u8 = 1 << 7;
}

/// CSR_IRQ_STATUS (0x05) & CSR_IRQ_MASK (0x04) Bit definitions
pub struct IrqFlags;
impl IrqFlags {
    pub const TX_EMPTY: u8   = 1 << 0;
    pub const RX_READY: u8   = 1 << 1;
    pub const FRAME_DONE: u8 = 1 << 2;
    pub const TRAP_ACK: u8   = 1 << 3;
    pub const UCODE_IRQ: u8  = 1 << 4;
}
