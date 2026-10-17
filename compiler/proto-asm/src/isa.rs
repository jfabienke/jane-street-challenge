// ============================================================================
// File: compiler/proto-asm/src/isa.rs
// Description: SBB-08 64-Bit Horizontal VLIW Microcode ISA Data Types & Enums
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
