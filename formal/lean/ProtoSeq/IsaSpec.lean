/-!
  AUTO-GENERATED FILE — DO NOT HAND EDIT.
  Source: `spec/isa_csr.toml` (release 2.4)
  Generator: `scripts/gen_lean_artifacts.py`
  Check: `python3 scripts/gen_lean_artifacts.py --check`
-/

namespace ProtoSeq.IsaSpec

def microcodeWidth : Nat := 64

-- Bit positions of the 64-bit horizontal VLIW word [63:0]
def immMsb : Nat := 63
def immLsb : Nat := 56
def immDestMsb : Nat := 55
def immDestLsb : Nat := 54

def shiftDirBit : Nat := 53
def shiftEnBit : Nat := 52
def shiftAmtMsb : Nat := 51
def shiftAmtLsb : Nat := 47
def shiftLoadBit : Nat := 46
def crcEnBit : Nat := 45
def crcResetBit : Nat := 44

def lineModEnBit : Nat := 43
def stuffEnBit : Nat := 42
def stuffErrClrBit : Nat := 41

def nextAddrMsb : Nat := 40
def nextAddrLsb : Nat := 38
def condCodeMsb : Nat := 37
def condCodeLsb : Nat := 34
def loopCtrlMsb : Nat := 33
def loopCtrlLsb : Nat := 32
def branchTargetMsb : Nat := 31
def branchTargetLsb : Nat := 26

def pinOutMsb : Nat := 25
def pinOutLsb : Nat := 22
def pinOeMsb : Nat := 21
def pinOeLsb : Nat := 18

def timerStartBit : Nat := 17
def timerSelBit : Nat := 16
def timerModeMsb : Nat := 15
def timerModeLsb : Nat := 14
def paceWaitBit : Nat := 13

def txFifoPopBit : Nat := 12
def rxFifoPushBit : Nat := 11
def rxSrcSelBit : Nat := 10

def dmaReqTrigBit : Nat := 9
def irqAssertBit : Nat := 8
def csrStrobeBit : Nat := 7
def csrAddrMsb : Nat := 6
def csrAddrLsb : Nat := 0

-- Enum encodings from spec/isa_csr.toml
def immDestLoopCount : Nat := 0
def immDestTimer0Reload : Nat := 1
def immDestBranchAbs : Nat := 2
def immDestCsrData : Nat := 3

def nextPcPlus1 : Nat := 0
def nextBranchRel : Nat := 1
def nextBranchAbs : Nat := 2
def nextLoopRet : Nat := 3
def nextTrapVec : Nat := 4
def nextWaitCond : Nat := 5

def loopNop : Nat := 0
def loopLoad : Nat := 1
def loopDecrBranch : Nat := 2
def loopLoadRx : Nat := 3

def condAlways : Nat := 0
def condPinHigh : Nat := 1
def condPinLow : Nat := 2
def condTimer0Zero : Nat := 3
def condTimer1Zero : Nat := 4
def condCrcValid : Nat := 5
def condTxFifoEmpty : Nat := 6
def condTxFifoFull : Nat := 7
def condRxFifoEmpty : Nat := 8
def condRxFifoFull : Nat := 9
def condStuffErr : Nat := 10
def condArbLost : Nat := 11
def condGlitchTrig : Nat := 12
def condTxFrameDone : Nat := 13
def condTxFrameBusy : Nat := 14
def condRxFrameDone : Nat := 15

def timerModeOneShot : Nat := 0
def timerModePeriodic : Nat := 1
def timerModeReserved : Nat := 2
def timerModeHalt : Nat := 3

-- Canonical list of all microcode bitfield slices (name, msb, lsb)
def vliwFieldSlices : List (String × Nat × Nat) := [
  ("imm", immMsb, immLsb),
  ("imm_dest", immDestMsb, immDestLsb),
  ("shift_dir", shiftDirBit, shiftDirBit),
  ("shift_en", shiftEnBit, shiftEnBit),
  ("shift_amt", shiftAmtMsb, shiftAmtLsb),
  ("shift_load", shiftLoadBit, shiftLoadBit),
  ("crc_en", crcEnBit, crcEnBit),
  ("crc_reset", crcResetBit, crcResetBit),
  ("line_mod_en", lineModEnBit, lineModEnBit),
  ("stuff_en", stuffEnBit, stuffEnBit),
  ("stuff_err_clr", stuffErrClrBit, stuffErrClrBit),
  ("next_addr_sel", nextAddrMsb, nextAddrLsb),
  ("cond_code", condCodeMsb, condCodeLsb),
  ("loop_ctrl", loopCtrlMsb, loopCtrlLsb),
  ("branch_target", branchTargetMsb, branchTargetLsb),
  ("pin_out", pinOutMsb, pinOutLsb),
  ("pin_oe", pinOeMsb, pinOeLsb),
  ("timer_start", timerStartBit, timerStartBit),
  ("timer_sel", timerSelBit, timerSelBit),
  ("timer_mode", timerModeMsb, timerModeLsb),
  ("pace_wait", paceWaitBit, paceWaitBit),
  ("tx_fifo_pop", txFifoPopBit, txFifoPopBit),
  ("rx_fifo_push", rxFifoPushBit, rxFifoPushBit),
  ("rx_src_sel", rxSrcSelBit, rxSrcSelBit),
  ("dma_req_trig", dmaReqTrigBit, dmaReqTrigBit),
  ("irq_assert", irqAssertBit, irqAssertBit),
  ("csr_strobe", csrStrobeBit, csrStrobeBit),
  ("csr_addr", csrAddrMsb, csrAddrLsb)
]

-- Flat 128-byte CSR map (name, address) from spec/isa_csr.toml
def csrMap : List (String × Nat) := [
  ("CSR_CORE_CTRL", 0x00),
  ("CSR_CORE_STATUS", 0x01),
  ("CSR_DMA_CTRL", 0x02),
  ("CSR_DMA_STATUS", 0x03),
  ("CSR_IRQ_MASK", 0x04),
  ("CSR_IRQ_STATUS", 0x05),
  ("CSR_TRAP_VECTOR", 0x06),
  ("CSR_COND_PIN_SEL", 0x07),
  ("CSR_TIMER0_RELOAD_LO", 0x08),
  ("CSR_TIMER0_RELOAD_HI", 0x09),
  ("CSR_TIMER0_FRAC", 0x0A),
  ("CSR_TIMER1_RELOAD_LO", 0x0B),
  ("CSR_TIMER1_RELOAD_HI", 0x0C),
  ("CSR_TIMER1_FRAC", 0x0D),
  ("CSR_TIMER_SAMPLE_PT", 0x0E),
  ("CSR_PRESCALER_DIV", 0x0F),
  ("CSR_TX_SHIFTER_CTRL", 0x10),
  ("CSR_TX_FRAME_LEN", 0x11),
  ("CSR_RX_SHIFTER_CTRL", 0x12),
  ("CSR_RX_FRAME_LEN", 0x13),
  ("CSR_SHIFT_CLK_PIN", 0x14),
  ("CSR_DESER_IN_PIN", 0x15),
  ("CSR_SYNC_PAT_LO", 0x16),
  ("CSR_SYNC_PAT_HI", 0x17),
  ("CSR_LINE_MOD_CONFIG", 0x18),
  ("CSR_STUFFER_CONFIG", 0x19),
  ("CSR_SYNC_CTRL", 0x1E),
  ("CSR_PUSH_RX_STATUS", 0x1F),
  ("CSR_CRC_CONFIG", 0x20),
  ("CSR_CRC_POLY_B0", 0x21),
  ("CSR_CRC_POLY_B1", 0x22),
  ("CSR_CRC_POLY_B2", 0x23),
  ("CSR_CRC_POLY_B3", 0x24),
  ("CSR_CRC_SEED_B0", 0x25),
  ("CSR_CRC_SEED_B1", 0x26),
  ("CSR_CRC_SEED_B2", 0x27),
  ("CSR_CRC_SEED_B3", 0x28),
  ("CSR_CRC_EXPECT_B0", 0x29),
  ("CSR_CRC_EXPECT_B1", 0x2A),
  ("CSR_CRC_EXPECT_B2", 0x2B),
  ("CSR_CRC_EXPECT_B3", 0x2C),
  ("CSR_CH0_OUT_SRC", 0x30),
  ("CSR_CH0_OE_SRC", 0x31),
  ("CSR_CH1_OUT_SRC", 0x32),
  ("CSR_CH1_OE_SRC", 0x33),
  ("CSR_CH2_OUT_SRC", 0x34),
  ("CSR_CH2_OE_SRC", 0x35),
  ("CSR_CH3_OUT_SRC", 0x36),
  ("CSR_CH3_OE_SRC", 0x37),
  ("CSR_IO_CROSSBAR_CH0", 0x38),
  ("CSR_IO_CROSSBAR_CH1", 0x39),
  ("CSR_IO_CROSSBAR_CH2", 0x3A),
  ("CSR_IO_CROSSBAR_CH3", 0x3B),
  ("CSR_IO_SYNC_STAGES", 0x3C),
  ("CSR_IO_GLITCH_CFG", 0x3D),
  ("CSR_IO_ARB_CTRL", 0x3E),
  ("CSR_IO_SPI_MODE", 0x3F),
  ("CSR_GLITCH_WIDTH", 0x40),
  ("CSR_GLITCH_TRIGGER", 0x41),
  ("CSR_TIMESTAMP_B0", 0x42),
  ("CSR_TIMESTAMP_B1", 0x43),
  ("CSR_TIMESTAMP_B2", 0x44),
  ("CSR_TIMESTAMP_B3", 0x45),
  ("CSR_TIMESTAMP_CFG", 0x46),
  ("CSR_TIMER_RESYNC", 0x47),
  ("CSR_HFT_HASH_LO", 0x48),
  ("CSR_HFT_HASH_HI", 0x49),
  ("CSR_HFT_CFG", 0x4A),
  ("CSR_EVENT_LATCH_CTRL", 0x4B),
  ("CSR_CHIP_ID_REV", 0x7F)
]

def csrCount : Nat := 70

end ProtoSeq.IsaSpec
