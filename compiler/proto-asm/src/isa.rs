// ============================================================================
// File: compiler/proto-asm/src/isa.rs
// Project: Jane Street Protocol Emulator ASIC
// Release: 2.4 — Single-Source Generated Baseline
// Description: SBB-08 64-Bit Horizontal VLIW Microcode ISA Data Types & Enums
// NOTE: DO NOT HAND EDIT - generated from spec/isa_csr.toml by scripts/gen_isa_csr.py
// ============================================================================

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[repr(u8)]
pub enum ImmDest {
    #[default]
    LoopCount = 0b00,
    Timer0Reload = 0b01,
    BranchAbs = 0b10,
    CsrData = 0b11,
}

impl ImmDest {
    pub fn from_u8(val: u8) -> Self {
        match val & 0x03 {
            0b00 => ImmDest::LoopCount,
            0b01 => ImmDest::Timer0Reload,
            0b10 => ImmDest::BranchAbs,
            0b11 => ImmDest::CsrData,
            _ => unreachable!(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[repr(u8)]
pub enum NextAddrSel {
    #[default]
    PcPlus1 = 0b000,
    BranchRel = 0b001,
    BranchAbs = 0b010,
    LoopRet = 0b011,
    TrapVec = 0b100,
    WaitCond = 0b101,
    Reserved6 = 0b110,
    Reserved7 = 0b111,
}

impl NextAddrSel {
    pub fn from_u8(val: u8) -> Self {
        match val & 0x07 {
            0b000 => NextAddrSel::PcPlus1,
            0b001 => NextAddrSel::BranchRel,
            0b010 => NextAddrSel::BranchAbs,
            0b011 => NextAddrSel::LoopRet,
            0b100 => NextAddrSel::TrapVec,
            0b101 => NextAddrSel::WaitCond,
            0b110 => NextAddrSel::Reserved6,
            0b111 => NextAddrSel::Reserved7,
            _ => unreachable!(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[repr(u8)]
pub enum CondCode {
    #[default]
    Always = 0x0,
    PinHigh = 0x1,
    PinLow = 0x2,
    Timer0Zero = 0x3,
    Timer1Zero = 0x4,
    CrcValid = 0x5,
    TxFifoEmpty = 0x6,
    TxFifoFull = 0x7,
    RxFifoEmpty = 0x8,
    RxFifoFull = 0x9,
    StuffErr = 0xA,
    ArbLost = 0xB,
    GlitchTrig = 0xC,
    TxFrameDone = 0xD,
    TxFrameBusy = 0xE,
    RxFrameDone = 0xF,
}

impl CondCode {
    pub fn from_u8(val: u8) -> Self {
        match val & 0x0F {
            0x0 => CondCode::Always,
            0x1 => CondCode::PinHigh,
            0x2 => CondCode::PinLow,
            0x3 => CondCode::Timer0Zero,
            0x4 => CondCode::Timer1Zero,
            0x5 => CondCode::CrcValid,
            0x6 => CondCode::TxFifoEmpty,
            0x7 => CondCode::TxFifoFull,
            0x8 => CondCode::RxFifoEmpty,
            0x9 => CondCode::RxFifoFull,
            0xA => CondCode::StuffErr,
            0xB => CondCode::ArbLost,
            0xC => CondCode::GlitchTrig,
            0xD => CondCode::TxFrameDone,
            0xE => CondCode::TxFrameBusy,
            0xF => CondCode::RxFrameDone,
            _ => unreachable!(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[repr(u8)]
pub enum LoopCtrl {
    #[default]
    Nop = 0b00,
    Load = 0b01,
    DecrBranch = 0b10,
    LoadRx = 0b11,
}

impl LoopCtrl {
    pub fn from_u8(val: u8) -> Self {
        match val & 0x03 {
            0b00 => LoopCtrl::Nop,
            0b01 => LoopCtrl::Load,
            0b10 => LoopCtrl::DecrBranch,
            0b11 => LoopCtrl::LoadRx,
            _ => unreachable!(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[repr(u8)]
pub enum TimerMode {
    #[default]
    OneShot = 0b00,
    Periodic = 0b01,
    Reserved = 0b10,
    Halt = 0b11,
}

impl TimerMode {
    pub fn from_u8(val: u8) -> Self {
        match val & 0x03 {
            0b00 => TimerMode::OneShot,
            0b01 => TimerMode::Periodic,
            0b10 => TimerMode::Reserved,
            0b11 => TimerMode::Halt,
            _ => unreachable!(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct Word64 {
    // [63:56] Immediate Operand (8 bits)
    pub imm: u8,
    // [55:54] Immediate Destination Selector (2 bits)
    pub imm_dest: ImmDest,

    // SBB-01 Control Bits [53:44]
    pub shift_dir: bool, // bit 53: 0 = Right, 1 = Left
    pub shift_en: bool,  // bit 52
    pub shift_amt: u8,   // bits 51:47 (5 bits)
    pub shift_load: bool,// bit 46
    pub crc_en: bool,    // bit 45
    pub crc_reset: bool, // bit 44

    // SBB-02 Line Coding Bits [43:41]
    pub line_mod_en: bool,   // bit 43
    pub stuff_en: bool,      // bit 42
    pub stuff_err_clr: bool, // bit 41

    // SBB-03 Sequencer Control Bits [40:26]
    pub next_addr_sel: NextAddrSel, // bits 40:38 (3 bits)
    pub cond_code: CondCode,        // bits 37:34 (4 bits)
    pub loop_ctrl: LoopCtrl,        // bits 33:32 (2 bits)
    pub branch_target: i8,          // bits 31:26 (6-bit signed: -32..+31)

    // SBB-04 I/O Matrix Bits [25:18]
    pub pin_out: u8, // bits 25:22 (4 bits)
    pub pin_oe: u8,  // bits 21:18 (4 bits)

    // SBB-05 Timing Bits [17:13]
    pub timer_start: bool,     // bit 17
    pub timer_sel: u8,         // bit 16: 0 = Timer0, 1 = Timer1
    pub timer_mode: TimerMode, // bits 15:14 (2 bits)
    pub pace_wait: bool,       // bit 13

    // SBB-06 FIFO Bits [12:10]
    pub tx_fifo_pop: bool,  // bit 12
    pub rx_fifo_push: bool, // bit 11
    pub rx_src_sel: bool,   // bit 10: 0 = Deserializer, 1 = Direct Pin

    // SBB-07 Host Bridge / CSR Bits [9:0]
    pub dma_req_trig: bool, // bit 9
    pub irq_assert: bool,   // bit 8
    pub csr_strobe: bool,   // bit 7
    pub csr_addr: u8,       // bits 6:0 (7 bits, 0x00..0x7F)
}

impl Word64 {
    pub const NOP: Word64 = Word64 {
        imm: 0,
        imm_dest: ImmDest::LoopCount,
        shift_dir: false,
        shift_en: false,
        shift_amt: 0,
        shift_load: false,
        crc_en: false,
        crc_reset: false,
        line_mod_en: false,
        stuff_en: false,
        stuff_err_clr: false,
        next_addr_sel: NextAddrSel::PcPlus1,
        cond_code: CondCode::Always,
        loop_ctrl: LoopCtrl::Nop,
        branch_target: 0,
        pin_out: 0,
        pin_oe: 0,
        timer_start: false,
        timer_sel: 0,
        timer_mode: TimerMode::OneShot,
        pace_wait: false,
        tx_fifo_pop: false,
        rx_fifo_push: false,
        rx_src_sel: false,
        dma_req_trig: false,
        irq_assert: false,
        csr_strobe: false,
        csr_addr: 0,
    };

    /// Converts this high-level struct into the exact 64-bit microcode word.
    pub fn to_u64(&self) -> u64 {
        let mut w: u64 = 0;

        // [63:56] IMM
        w |= ((self.imm as u64) & 0xFF) << 56;
        // [55:54] IMM_DEST
        w |= ((self.imm_dest as u64) & 0x03) << 54;

        // SBB-01 [53:44]
        if self.shift_dir { w |= 1 << 53; }
        if self.shift_en { w |= 1 << 52; }
        w |= ((self.shift_amt as u64) & 0x1F) << 47;
        if self.shift_load { w |= 1 << 46; }
        if self.crc_en { w |= 1 << 45; }
        if self.crc_reset { w |= 1 << 44; }

        // SBB-02 [43:41]
        if self.line_mod_en { w |= 1 << 43; }
        if self.stuff_en { w |= 1 << 42; }
        if self.stuff_err_clr { w |= 1 << 41; }

        // SBB-03 [40:26]
        w |= ((self.next_addr_sel as u64) & 0x07) << 38;
        w |= ((self.cond_code as u64) & 0x0F) << 34;
        w |= ((self.loop_ctrl as u64) & 0x03) << 32;
        let branch_offset_6bit = (self.branch_target as u64) & 0x3F;
        w |= branch_offset_6bit << 26;

        // SBB-04 [25:18]
        w |= ((self.pin_out as u64) & 0x0F) << 22;
        w |= ((self.pin_oe as u64) & 0x0F) << 18;

        // SBB-05 [17:13]
        if self.timer_start { w |= 1 << 17; }
        w |= ((self.timer_sel as u64) & 0x01) << 16;
        w |= ((self.timer_mode as u64) & 0x03) << 14;
        if self.pace_wait { w |= 1 << 13; }

        // SBB-06 [12:10]
        if self.tx_fifo_pop { w |= 1 << 12; }
        if self.rx_fifo_push { w |= 1 << 11; }
        if self.rx_src_sel { w |= 1 << 10; }

        // SBB-07 [9:0]
        if self.dma_req_trig { w |= 1 << 9; }
        if self.irq_assert { w |= 1 << 8; }
        if self.csr_strobe { w |= 1 << 7; }
        w |= (self.csr_addr as u64) & 0x7F;

        w
    }

    /// Disassembles an encoded 64-bit integer into this structured format.
    pub fn from_u64(w: u64) -> Self {
        // Sign-extend 6-bit branch target
        let raw_branch = ((w >> 26) & 0x3F) as u8;
        let branch_target = if raw_branch & 0x20 != 0 {
            (raw_branch | 0xC0) as i8
        } else {
            raw_branch as i8
        };

        Word64 {
            imm: ((w >> 56) & 0xFF) as u8,
            imm_dest: ImmDest::from_u8(((w >> 54) & 0x03) as u8),
            shift_dir: (w & (1 << 53)) != 0,
            shift_en: (w & (1 << 52)) != 0,
            shift_amt: ((w >> 47) & 0x1F) as u8,
            shift_load: (w & (1 << 46)) != 0,
            crc_en: (w & (1 << 45)) != 0,
            crc_reset: (w & (1 << 44)) != 0,
            line_mod_en: (w & (1 << 43)) != 0,
            stuff_en: (w & (1 << 42)) != 0,
            stuff_err_clr: (w & (1 << 41)) != 0,
            next_addr_sel: NextAddrSel::from_u8(((w >> 38) & 0x07) as u8),
            cond_code: CondCode::from_u8(((w >> 34) & 0x0F) as u8),
            loop_ctrl: LoopCtrl::from_u8(((w >> 32) & 0x03) as u8),
            branch_target,
            pin_out: ((w >> 22) & 0x0F) as u8,
            pin_oe: ((w >> 18) & 0x0F) as u8,
            timer_start: (w & (1 << 17)) != 0,
            timer_sel: ((w >> 16) & 0x01) as u8,
            timer_mode: TimerMode::from_u8(((w >> 14) & 0x03) as u8),
            pace_wait: (w & (1 << 13)) != 0,
            tx_fifo_pop: (w & (1 << 12)) != 0,
            rx_fifo_push: (w & (1 << 11)) != 0,
            rx_src_sel: (w & (1 << 10)) != 0,
            dma_req_trig: (w & (1 << 9)) != 0,
            irq_assert: (w & (1 << 8)) != 0,
            csr_strobe: (w & (1 << 7)) != 0,
            csr_addr: (w & 0x7F) as u8,
        }
    }

    /// Returns true if this instruction alters sequential control flow (a branch, jump, trap, or loop branch).
    /// Used for strict compile-time branch delay-slot enforcement.
    pub fn is_control_transfer(&self) -> bool {
        match self.next_addr_sel {
            NextAddrSel::BranchRel | NextAddrSel::BranchAbs | NextAddrSel::LoopRet | NextAddrSel::TrapVec => true,
            NextAddrSel::PcPlus1 | NextAddrSel::WaitCond | NextAddrSel::Reserved6 | NextAddrSel::Reserved7 => self.loop_ctrl == LoopCtrl::DecrBranch,
        }
    }
}

/// Architectural CSR address constants generated from `spec/isa_csr.toml`.
#[allow(dead_code)]
pub mod csr_addrs {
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
}
