(* ============================================================================ *)
(* File: compiler/proto-dsl/lib/isa_csr.ml                                      *)
(* Project: Jane Street Protocol Emulator ASIC                                  *)
(* Release: 2.4 — Single-Source Generated Baseline                               *)
(* NOTE: DO NOT HAND EDIT - generated from spec/isa_csr.toml by scripts/gen_isa_csr.py *)
(* ============================================================================ *)

let microcode_width = 64

type imm_dest =
  | LoopCount (* Loop count register (LOOP_LOAD) *)
  | Timer0Reload (* Timer 0 reload integer low byte *)
  | BranchAbs (* Absolute branch PC target *)
  | CsrData (* CSR data write byte *)

let imm_dest_to_int = function
  | LoopCount -> 0
  | Timer0Reload -> 1
  | BranchAbs -> 2
  | CsrData -> 3

type next_addr_sel =
  | PcPlus1 (* PC + 1 (sequential) *)
  | BranchRel (* Relative branch (PC + signed 6-bit offset) *)
  | BranchAbs (* Absolute branch to immediate target *)
  | LoopRet (* Return from loop *)
  | TrapVec (* Branch to trap vector *)
  | WaitCond (* Wait until condition met (stall without bubble/delay slot) *)

let next_addr_sel_to_int = function
  | PcPlus1 -> 0
  | BranchRel -> 1
  | BranchAbs -> 2
  | LoopRet -> 3
  | TrapVec -> 4
  | WaitCond -> 5

type shift_clk_sel =
  | Ucode (* Microcode-driven shift *)
  | Timer0 (* Timer 0 baud pacer *)
  | Timer1 (* Timer 1 sample pacer *)
  | ExtPin (* External shift clock pin *)

let shift_clk_sel_to_int = function
  | Ucode -> 0
  | Timer0 -> 1
  | Timer1 -> 2
  | ExtPin -> 3

type cond_code =
  | Always (* 0x0: Unconditional (always true) *)
  | PinHigh (* 0x1: Selected pin is logic high *)
  | PinLow (* 0x2: Selected pin is logic low *)
  | Timer0Zero (* 0x3: Timer 0 expired (underflow strobe) *)
  | Timer1Zero (* 0x4: Timer 1 expired (underflow strobe) *)
  | CrcValid (* 0x5: CRC residue matches CSR_CRC_EXPECT *)
  | TxFifoEmpty (* 0x6: TX FIFO has 0 entries *)
  | TxFifoFull (* 0x7: TX FIFO has 4 entries (full) *)
  | RxFifoEmpty (* 0x8: RX FIFO has 0 entries *)
  | RxFifoFull (* 0x9: RX FIFO has 4 entries (full) *)
  | StuffErr (* 0xA: Bit stuffing violation detected *)
  | ArbLost (* 0xB: CAN bus arbitration lost *)
  | GlitchTrig (* 0xC: Glitch generator active / triggered *)
  | TxFrameDone (* 0xD: Autonomous TX shifter finished word *)
  | TxFrameBusy (* 0xE: Autonomous TX shifter actively serializing *)
  | RxFrameDone (* 0xF: Autonomous RX deserializer finished word *)

let cond_code_to_int = function
  | Always -> 0x0
  | PinHigh -> 0x1
  | PinLow -> 0x2
  | Timer0Zero -> 0x3
  | Timer1Zero -> 0x4
  | CrcValid -> 0x5
  | TxFifoEmpty -> 0x6
  | TxFifoFull -> 0x7
  | RxFifoEmpty -> 0x8
  | RxFifoFull -> 0x9
  | StuffErr -> 0xA
  | ArbLost -> 0xB
  | GlitchTrig -> 0xC
  | TxFrameDone -> 0xD
  | TxFrameBusy -> 0xE
  | RxFrameDone -> 0xF

let cond_code_to_pasm = function
  | Always -> "always"
  | PinHigh -> "pin_high"
  | PinLow -> "pin_low"
  | Timer0Zero -> "timer0_zero"
  | Timer1Zero -> "timer1_zero"
  | CrcValid -> "crc_valid"
  | TxFifoEmpty -> "tx_fifo_empty"
  | TxFifoFull -> "tx_fifo_full"
  | RxFifoEmpty -> "rx_fifo_empty"
  | RxFifoFull -> "rx_fifo_full"
  | StuffErr -> "stuff_err"
  | ArbLost -> "arb_lost"
  | GlitchTrig -> "glitch_trig"
  | TxFrameDone -> "tx_frame_done"
  | TxFrameBusy -> "tx_frame_busy"
  | RxFrameDone -> "rx_frame_done"

let is_single_cycle_strobe = function
  | Timer0Zero | Timer1Zero -> true
  | _ -> false

type loop_ctrl =
  | Nop (* No loop operation *)
  | Load (* Load loop counter from immediate *)
  | DecrBranch (* Decrement loop counter and branch if != 0 *)
  | LoadRx (* Load loop counter from RX holding data [7:0] (masked by imm if non-zero) *)

let loop_ctrl_to_int = function
  | Nop -> 0
  | Load -> 1
  | DecrBranch -> 2
  | LoadRx -> 3

type timer_mode =
  | OneShot (* One-shot countdown *)
  | Periodic (* Periodic auto-reload countdown *)
  | Reserved (* Reserved mode *)
  | Halt (* Stop / halt countdown *)

let timer_mode_to_int = function
  | OneShot -> 0
  | Periodic -> 1
  | Reserved -> 2
  | Halt -> 3

let timer_mode_to_pasm = function
  | OneShot -> "oneshot"
  | Periodic -> "periodic"
  | Reserved -> "reserved"
  | Halt -> "halt"

type timestamp_trig =
  | PinEdge (* Selected pin edge *)
  | HftMatch (* HFT symbol match *)
  | Ucode (* Explicit microcode trigger *)
  | SfdMatch (* SFD / RX start edge trigger *)

let timestamp_trig_to_int = function
  | PinEdge -> 0
  | HftMatch -> 1
  | Ucode -> 2
  | SfdMatch -> 3

type csr_access = RW | RO | W1C | WO

type csr =
  | CSR_CORE_CTRL (* 0x00: RW: [0]=run, [1]=single_step, [2]=reset *)
  | CSR_CORE_STATUS (* 0x01: RO: [0]=halted, [1]=trapped, [2]=error, [3]=rx_framing_err, [7:4]=0 *)
  | CSR_DMA_CTRL (* 0x02: RW: [0]=dma_en, [1]=dir, [3:2]=watermark *)
  | CSR_DMA_STATUS (* 0x03: RO: [2:0]=tx_occ (0-4), [5:3]=rx_occ (0-4), [6]=rx_overrun, [7]=tx_underrun *)
  | CSR_IRQ_MASK (* 0x04: RW: [0]=tx_empty, [1]=rx_ready, [2]=frame_done, [3]=error_trap *)
  | CSR_IRQ_STATUS (* 0x05: W1C: latched IRQ flags *)
  | CSR_TRAP_VECTOR (* 0x06: RW: 8-bit PC address for hardware exceptions *)
  | CSR_COND_PIN_SEL (* 0x07: RW: [3:0]=pin (0-7) or internal signal (8-15) for COND_PIN_HIGH/LOW; [5]=host write updates [7:6] only; [6]=host_flag0/error_passive (sig 11); [7]=host_flag1/bus_off (sig 12) *)
  | CSR_TIMER0_RELOAD_LO (* 0x08: RW: Timer 0 reload [7:0] *)
  | CSR_TIMER0_RELOAD_HI (* 0x09: RW: Timer 0 reload [15:8] *)
  | CSR_TIMER0_FRAC (* 0x0A: RW: Timer 0 fractional-N step *)
  | CSR_TIMER1_RELOAD_LO (* 0x0B: RW: Timer 1 reload [7:0] *)
  | CSR_TIMER1_RELOAD_HI (* 0x0C: RW: Timer 1 reload [15:8] *)
  | CSR_TIMER1_FRAC (* 0x0D: RW: Timer 1 fractional-N step *)
  | CSR_TIMER_SAMPLE_PT (* 0x0E: RW: Timer 0 sample point threshold *)
  | CSR_PRESCALER_DIV (* 0x0F: RW: prescaler divider *)
  | CSR_TX_SHIFTER_CTRL (* 0x10: RW: [1:0]=clk_sel, [2]=dir, [3]=bit_rev, [4]=load_src, [5]=tx_crc_step, [6]=tx_chain (chain words into one frame), [7]=tx_auto_fifo_chain (auto-chain 32-bit TX FIFO words) *)
  | CSR_TX_FRAME_LEN (* 0x11: RW: [4:0]=TX frame bit count (1-32); microcode write [7:6]=10 terminates current TX word at bit end and chains a [3:0]-bit CRC ([4]=1 gates on !rx_sampled_bit); [7:6]=11 chains a [3:0]-bit recessive tail (0xFFFF_FFFF) *)
  | CSR_RX_SHIFTER_CTRL (* 0x12: RW: [1:0]=clk_sel, [2]=dir, [3]=auto_arm, [4]=auto_push, [5]=framing_check, [6]=rx_crc_step *)
  | CSR_RX_FRAME_LEN (* 0x13: RW: [4:0]=RX frame bit count (1-32) *)
  | CSR_SHIFT_CLK_PIN (* 0x14: RW: [2:0]=pin, [3]=edge (0=rising, 1=falling) *)
  | CSR_DESER_IN_PIN (* 0x15: RW: [2:0]=pin select for RX deserializer *)
  | CSR_SYNC_PAT_LO (* 0x16: RW: RX sync-word pattern [7:0] (bit 0 = last wire bit of the pattern) *)
  | CSR_SYNC_PAT_HI (* 0x17: RW: RX sync-word pattern [15:8] *)
  | CSR_LINE_MOD_CONFIG (* 0x18: RW: [1:0]=mod (11=IrDA SIR), [2]=Manchester pol / IrDA TX pulse pol, [3]=Manchester RX lock edge / IrDA RX echo gate *)
  | CSR_STUFFER_CONFIG (* 0x19: RW: [3:0]=threshold, [4]=en, [5]=rule (0=CAN any-identical, 1=USB ones-only), [6]=run polarity for rule 1 (1=count zeros), [7]=stream mode (multi-word RX, CAN SOF/EOF framing) *)
  | CSR_SYNC_CTRL (* 0x1E: RW: [0]=RX sync-word hunt, [4:1]=pattern length-1 (1..16 bits), [5]=reset the CRC on a match; RO [7]=locked *)
  | CSR_PUSH_RX_STATUS (* 0x1F: WO: Push tagged RX status word to RX FIFO (Layer 1 contract, Phase F4) *)
  | CSR_CRC_CONFIG (* 0x20: RW: [4:0]=width-1, [5]=refin, [6]=refout, [7]=xorout *)
  | CSR_CRC_POLY_B0 (* 0x21: RW: polynomial [7:0] *)
  | CSR_CRC_POLY_B1 (* 0x22: RW: polynomial [15:8] *)
  | CSR_CRC_POLY_B2 (* 0x23: RW: polynomial [23:16] *)
  | CSR_CRC_POLY_B3 (* 0x24: RW: polynomial [31:24] *)
  | CSR_CRC_SEED_B0 (* 0x25: RW: seed [7:0] *)
  | CSR_CRC_SEED_B1 (* 0x26: RW: seed [15:8] *)
  | CSR_CRC_SEED_B2 (* 0x27: RW: seed [23:16] *)
  | CSR_CRC_SEED_B3 (* 0x28: RW: seed [31:24] *)
  | CSR_CRC_EXPECT_B0 (* 0x29: RW: expected residue [7:0] *)
  | CSR_CRC_EXPECT_B1 (* 0x2A: RW: expected residue [15:8] *)
  | CSR_CRC_EXPECT_B2 (* 0x2B: RW: expected residue [23:16] *)
  | CSR_CRC_EXPECT_B3 (* 0x2C: RW: expected residue [31:24] *)
  | CSR_CH0_OUT_SRC (* 0x30: RW: [2:0] channel 0 out mux *)
  | CSR_CH0_OE_SRC (* 0x31: RW: [2:0] channel 0 oe mux *)
  | CSR_CH1_OUT_SRC (* 0x32: RW: [2:0] channel 1 out mux *)
  | CSR_CH1_OE_SRC (* 0x33: RW: [2:0] channel 1 oe mux *)
  | CSR_CH2_OUT_SRC (* 0x34: RW: [2:0] channel 2 out mux *)
  | CSR_CH2_OE_SRC (* 0x35: RW: [2:0] channel 2 oe mux *)
  | CSR_CH3_OUT_SRC (* 0x36: RW: [2:0] channel 3 out mux *)
  | CSR_CH3_OE_SRC (* 0x37: RW: [2:0] channel 3 oe mux *)
  | CSR_IO_CROSSBAR_CH0 (* 0x38: RW: [2:0] pin for logical ch0 *)
  | CSR_IO_CROSSBAR_CH1 (* 0x39: RW: [2:0] pin for logical ch1 *)
  | CSR_IO_CROSSBAR_CH2 (* 0x3A: RW: [2:0] pin for logical ch2 *)
  | CSR_IO_CROSSBAR_CH3 (* 0x3B: RW: [2:0] pin for logical ch3 *)
  | CSR_IO_SYNC_STAGES (* 0x3C: RW: [0]=stages (0=2-stage, 1=3-stage) *)
  | CSR_IO_GLITCH_CFG (* 0x3D: RW: [1:0]=glitch filter depth *)
  | CSR_IO_ARB_CTRL (* 0x3E: RW: [0]=enable, [2:1]=channel, [3]=mode (0=arb/release OE, 1=bit monitor/keep driving) *)
  | CSR_IO_SPI_MODE (* 0x3F: RW: [0]=CPHA, [1]=CPOL of the SPI clock output source *)
  | CSR_GLITCH_WIDTH (* 0x40: RW: glitch pulse width in cycles *)
  | CSR_GLITCH_TRIGGER (* 0x41: RW: [2:0]=glitch trigger condition, [7]=W1C clear glitch trigger flag *)
  | CSR_TIMESTAMP_B0 (* 0x42: RO: timestamp [7:0] *)
  | CSR_TIMESTAMP_B1 (* 0x43: RO: timestamp [15:8] *)
  | CSR_TIMESTAMP_B2 (* 0x44: RO: timestamp [23:16] *)
  | CSR_TIMESTAMP_B3 (* 0x45: RO: timestamp [31:24] *)
  | CSR_TIMESTAMP_CFG (* 0x46: RW: timestamp capture config *)
  | CSR_TIMER_RESYNC (* 0x47: RW: [0]=enable, [2:1]=edge (00=fall, 01=rise, 10=both), [3]=sample point arm, [4]=ignore own TX *)
  | CSR_HFT_HASH_LO (* 0x48: RW: HFT hash match [7:0] *)
  | CSR_HFT_HASH_HI (* 0x49: RW: HFT hash match [15:8] *)
  | CSR_HFT_CFG (* 0x4A: RW: [0]=slice (0=bits[15:0], 1=bits[31:16]) *)
  | CSR_EVENT_LATCH_CTRL (* 0x4B: RW: [2:0]=pin_sel, [4:3]=mode (00=off, 01=rise/high, 10=fall/low, 11=both), [6:5]=src_sel (00=pin_edge, 01=pin_level, 10=timer_zero, 11=match), [7]=W1C clear event_latch *)
  | CSR_CHIP_ID_REV (* 0x7F: RO: Silicon signature 0x53 ('S') *)

let csr_addr = function
  | CSR_CORE_CTRL -> 0x00
  | CSR_CORE_STATUS -> 0x01
  | CSR_DMA_CTRL -> 0x02
  | CSR_DMA_STATUS -> 0x03
  | CSR_IRQ_MASK -> 0x04
  | CSR_IRQ_STATUS -> 0x05
  | CSR_TRAP_VECTOR -> 0x06
  | CSR_COND_PIN_SEL -> 0x07
  | CSR_TIMER0_RELOAD_LO -> 0x08
  | CSR_TIMER0_RELOAD_HI -> 0x09
  | CSR_TIMER0_FRAC -> 0x0A
  | CSR_TIMER1_RELOAD_LO -> 0x0B
  | CSR_TIMER1_RELOAD_HI -> 0x0C
  | CSR_TIMER1_FRAC -> 0x0D
  | CSR_TIMER_SAMPLE_PT -> 0x0E
  | CSR_PRESCALER_DIV -> 0x0F
  | CSR_TX_SHIFTER_CTRL -> 0x10
  | CSR_TX_FRAME_LEN -> 0x11
  | CSR_RX_SHIFTER_CTRL -> 0x12
  | CSR_RX_FRAME_LEN -> 0x13
  | CSR_SHIFT_CLK_PIN -> 0x14
  | CSR_DESER_IN_PIN -> 0x15
  | CSR_SYNC_PAT_LO -> 0x16
  | CSR_SYNC_PAT_HI -> 0x17
  | CSR_LINE_MOD_CONFIG -> 0x18
  | CSR_STUFFER_CONFIG -> 0x19
  | CSR_SYNC_CTRL -> 0x1E
  | CSR_PUSH_RX_STATUS -> 0x1F
  | CSR_CRC_CONFIG -> 0x20
  | CSR_CRC_POLY_B0 -> 0x21
  | CSR_CRC_POLY_B1 -> 0x22
  | CSR_CRC_POLY_B2 -> 0x23
  | CSR_CRC_POLY_B3 -> 0x24
  | CSR_CRC_SEED_B0 -> 0x25
  | CSR_CRC_SEED_B1 -> 0x26
  | CSR_CRC_SEED_B2 -> 0x27
  | CSR_CRC_SEED_B3 -> 0x28
  | CSR_CRC_EXPECT_B0 -> 0x29
  | CSR_CRC_EXPECT_B1 -> 0x2A
  | CSR_CRC_EXPECT_B2 -> 0x2B
  | CSR_CRC_EXPECT_B3 -> 0x2C
  | CSR_CH0_OUT_SRC -> 0x30
  | CSR_CH0_OE_SRC -> 0x31
  | CSR_CH1_OUT_SRC -> 0x32
  | CSR_CH1_OE_SRC -> 0x33
  | CSR_CH2_OUT_SRC -> 0x34
  | CSR_CH2_OE_SRC -> 0x35
  | CSR_CH3_OUT_SRC -> 0x36
  | CSR_CH3_OE_SRC -> 0x37
  | CSR_IO_CROSSBAR_CH0 -> 0x38
  | CSR_IO_CROSSBAR_CH1 -> 0x39
  | CSR_IO_CROSSBAR_CH2 -> 0x3A
  | CSR_IO_CROSSBAR_CH3 -> 0x3B
  | CSR_IO_SYNC_STAGES -> 0x3C
  | CSR_IO_GLITCH_CFG -> 0x3D
  | CSR_IO_ARB_CTRL -> 0x3E
  | CSR_IO_SPI_MODE -> 0x3F
  | CSR_GLITCH_WIDTH -> 0x40
  | CSR_GLITCH_TRIGGER -> 0x41
  | CSR_TIMESTAMP_B0 -> 0x42
  | CSR_TIMESTAMP_B1 -> 0x43
  | CSR_TIMESTAMP_B2 -> 0x44
  | CSR_TIMESTAMP_B3 -> 0x45
  | CSR_TIMESTAMP_CFG -> 0x46
  | CSR_TIMER_RESYNC -> 0x47
  | CSR_HFT_HASH_LO -> 0x48
  | CSR_HFT_HASH_HI -> 0x49
  | CSR_HFT_CFG -> 0x4A
  | CSR_EVENT_LATCH_CTRL -> 0x4B
  | CSR_CHIP_ID_REV -> 0x7F

let csr_name = function
  | CSR_CORE_CTRL -> "CSR_CORE_CTRL"
  | CSR_CORE_STATUS -> "CSR_CORE_STATUS"
  | CSR_DMA_CTRL -> "CSR_DMA_CTRL"
  | CSR_DMA_STATUS -> "CSR_DMA_STATUS"
  | CSR_IRQ_MASK -> "CSR_IRQ_MASK"
  | CSR_IRQ_STATUS -> "CSR_IRQ_STATUS"
  | CSR_TRAP_VECTOR -> "CSR_TRAP_VECTOR"
  | CSR_COND_PIN_SEL -> "CSR_COND_PIN_SEL"
  | CSR_TIMER0_RELOAD_LO -> "CSR_TIMER0_RELOAD_LO"
  | CSR_TIMER0_RELOAD_HI -> "CSR_TIMER0_RELOAD_HI"
  | CSR_TIMER0_FRAC -> "CSR_TIMER0_FRAC"
  | CSR_TIMER1_RELOAD_LO -> "CSR_TIMER1_RELOAD_LO"
  | CSR_TIMER1_RELOAD_HI -> "CSR_TIMER1_RELOAD_HI"
  | CSR_TIMER1_FRAC -> "CSR_TIMER1_FRAC"
  | CSR_TIMER_SAMPLE_PT -> "CSR_TIMER_SAMPLE_PT"
  | CSR_PRESCALER_DIV -> "CSR_PRESCALER_DIV"
  | CSR_TX_SHIFTER_CTRL -> "CSR_TX_SHIFTER_CTRL"
  | CSR_TX_FRAME_LEN -> "CSR_TX_FRAME_LEN"
  | CSR_RX_SHIFTER_CTRL -> "CSR_RX_SHIFTER_CTRL"
  | CSR_RX_FRAME_LEN -> "CSR_RX_FRAME_LEN"
  | CSR_SHIFT_CLK_PIN -> "CSR_SHIFT_CLK_PIN"
  | CSR_DESER_IN_PIN -> "CSR_DESER_IN_PIN"
  | CSR_SYNC_PAT_LO -> "CSR_SYNC_PAT_LO"
  | CSR_SYNC_PAT_HI -> "CSR_SYNC_PAT_HI"
  | CSR_LINE_MOD_CONFIG -> "CSR_LINE_MOD_CONFIG"
  | CSR_STUFFER_CONFIG -> "CSR_STUFFER_CONFIG"
  | CSR_SYNC_CTRL -> "CSR_SYNC_CTRL"
  | CSR_PUSH_RX_STATUS -> "CSR_PUSH_RX_STATUS"
  | CSR_CRC_CONFIG -> "CSR_CRC_CONFIG"
  | CSR_CRC_POLY_B0 -> "CSR_CRC_POLY_B0"
  | CSR_CRC_POLY_B1 -> "CSR_CRC_POLY_B1"
  | CSR_CRC_POLY_B2 -> "CSR_CRC_POLY_B2"
  | CSR_CRC_POLY_B3 -> "CSR_CRC_POLY_B3"
  | CSR_CRC_SEED_B0 -> "CSR_CRC_SEED_B0"
  | CSR_CRC_SEED_B1 -> "CSR_CRC_SEED_B1"
  | CSR_CRC_SEED_B2 -> "CSR_CRC_SEED_B2"
  | CSR_CRC_SEED_B3 -> "CSR_CRC_SEED_B3"
  | CSR_CRC_EXPECT_B0 -> "CSR_CRC_EXPECT_B0"
  | CSR_CRC_EXPECT_B1 -> "CSR_CRC_EXPECT_B1"
  | CSR_CRC_EXPECT_B2 -> "CSR_CRC_EXPECT_B2"
  | CSR_CRC_EXPECT_B3 -> "CSR_CRC_EXPECT_B3"
  | CSR_CH0_OUT_SRC -> "CSR_CH0_OUT_SRC"
  | CSR_CH0_OE_SRC -> "CSR_CH0_OE_SRC"
  | CSR_CH1_OUT_SRC -> "CSR_CH1_OUT_SRC"
  | CSR_CH1_OE_SRC -> "CSR_CH1_OE_SRC"
  | CSR_CH2_OUT_SRC -> "CSR_CH2_OUT_SRC"
  | CSR_CH2_OE_SRC -> "CSR_CH2_OE_SRC"
  | CSR_CH3_OUT_SRC -> "CSR_CH3_OUT_SRC"
  | CSR_CH3_OE_SRC -> "CSR_CH3_OE_SRC"
  | CSR_IO_CROSSBAR_CH0 -> "CSR_IO_CROSSBAR_CH0"
  | CSR_IO_CROSSBAR_CH1 -> "CSR_IO_CROSSBAR_CH1"
  | CSR_IO_CROSSBAR_CH2 -> "CSR_IO_CROSSBAR_CH2"
  | CSR_IO_CROSSBAR_CH3 -> "CSR_IO_CROSSBAR_CH3"
  | CSR_IO_SYNC_STAGES -> "CSR_IO_SYNC_STAGES"
  | CSR_IO_GLITCH_CFG -> "CSR_IO_GLITCH_CFG"
  | CSR_IO_ARB_CTRL -> "CSR_IO_ARB_CTRL"
  | CSR_IO_SPI_MODE -> "CSR_IO_SPI_MODE"
  | CSR_GLITCH_WIDTH -> "CSR_GLITCH_WIDTH"
  | CSR_GLITCH_TRIGGER -> "CSR_GLITCH_TRIGGER"
  | CSR_TIMESTAMP_B0 -> "CSR_TIMESTAMP_B0"
  | CSR_TIMESTAMP_B1 -> "CSR_TIMESTAMP_B1"
  | CSR_TIMESTAMP_B2 -> "CSR_TIMESTAMP_B2"
  | CSR_TIMESTAMP_B3 -> "CSR_TIMESTAMP_B3"
  | CSR_TIMESTAMP_CFG -> "CSR_TIMESTAMP_CFG"
  | CSR_TIMER_RESYNC -> "CSR_TIMER_RESYNC"
  | CSR_HFT_HASH_LO -> "CSR_HFT_HASH_LO"
  | CSR_HFT_HASH_HI -> "CSR_HFT_HASH_HI"
  | CSR_HFT_CFG -> "CSR_HFT_CFG"
  | CSR_EVENT_LATCH_CTRL -> "CSR_EVENT_LATCH_CTRL"
  | CSR_CHIP_ID_REV -> "CSR_CHIP_ID_REV"

let csr_access = function
  | CSR_CORE_CTRL -> RW
  | CSR_CORE_STATUS -> RO
  | CSR_DMA_CTRL -> RW
  | CSR_DMA_STATUS -> RO
  | CSR_IRQ_MASK -> RW
  | CSR_IRQ_STATUS -> W1C
  | CSR_TRAP_VECTOR -> RW
  | CSR_COND_PIN_SEL -> RW
  | CSR_TIMER0_RELOAD_LO -> RW
  | CSR_TIMER0_RELOAD_HI -> RW
  | CSR_TIMER0_FRAC -> RW
  | CSR_TIMER1_RELOAD_LO -> RW
  | CSR_TIMER1_RELOAD_HI -> RW
  | CSR_TIMER1_FRAC -> RW
  | CSR_TIMER_SAMPLE_PT -> RW
  | CSR_PRESCALER_DIV -> RW
  | CSR_TX_SHIFTER_CTRL -> RW
  | CSR_TX_FRAME_LEN -> RW
  | CSR_RX_SHIFTER_CTRL -> RW
  | CSR_RX_FRAME_LEN -> RW
  | CSR_SHIFT_CLK_PIN -> RW
  | CSR_DESER_IN_PIN -> RW
  | CSR_SYNC_PAT_LO -> RW
  | CSR_SYNC_PAT_HI -> RW
  | CSR_LINE_MOD_CONFIG -> RW
  | CSR_STUFFER_CONFIG -> RW
  | CSR_SYNC_CTRL -> RW
  | CSR_PUSH_RX_STATUS -> WO
  | CSR_CRC_CONFIG -> RW
  | CSR_CRC_POLY_B0 -> RW
  | CSR_CRC_POLY_B1 -> RW
  | CSR_CRC_POLY_B2 -> RW
  | CSR_CRC_POLY_B3 -> RW
  | CSR_CRC_SEED_B0 -> RW
  | CSR_CRC_SEED_B1 -> RW
  | CSR_CRC_SEED_B2 -> RW
  | CSR_CRC_SEED_B3 -> RW
  | CSR_CRC_EXPECT_B0 -> RW
  | CSR_CRC_EXPECT_B1 -> RW
  | CSR_CRC_EXPECT_B2 -> RW
  | CSR_CRC_EXPECT_B3 -> RW
  | CSR_CH0_OUT_SRC -> RW
  | CSR_CH0_OE_SRC -> RW
  | CSR_CH1_OUT_SRC -> RW
  | CSR_CH1_OE_SRC -> RW
  | CSR_CH2_OUT_SRC -> RW
  | CSR_CH2_OE_SRC -> RW
  | CSR_CH3_OUT_SRC -> RW
  | CSR_CH3_OE_SRC -> RW
  | CSR_IO_CROSSBAR_CH0 -> RW
  | CSR_IO_CROSSBAR_CH1 -> RW
  | CSR_IO_CROSSBAR_CH2 -> RW
  | CSR_IO_CROSSBAR_CH3 -> RW
  | CSR_IO_SYNC_STAGES -> RW
  | CSR_IO_GLITCH_CFG -> RW
  | CSR_IO_ARB_CTRL -> RW
  | CSR_IO_SPI_MODE -> RW
  | CSR_GLITCH_WIDTH -> RW
  | CSR_GLITCH_TRIGGER -> RW
  | CSR_TIMESTAMP_B0 -> RO
  | CSR_TIMESTAMP_B1 -> RO
  | CSR_TIMESTAMP_B2 -> RO
  | CSR_TIMESTAMP_B3 -> RO
  | CSR_TIMESTAMP_CFG -> RW
  | CSR_TIMER_RESYNC -> RW
  | CSR_HFT_HASH_LO -> RW
  | CSR_HFT_HASH_HI -> RW
  | CSR_HFT_CFG -> RW
  | CSR_EVENT_LATCH_CTRL -> RW
  | CSR_CHIP_ID_REV -> RO

let csr_of_addr = function
  | 0x00 -> Some CSR_CORE_CTRL
  | 0x01 -> Some CSR_CORE_STATUS
  | 0x02 -> Some CSR_DMA_CTRL
  | 0x03 -> Some CSR_DMA_STATUS
  | 0x04 -> Some CSR_IRQ_MASK
  | 0x05 -> Some CSR_IRQ_STATUS
  | 0x06 -> Some CSR_TRAP_VECTOR
  | 0x07 -> Some CSR_COND_PIN_SEL
  | 0x08 -> Some CSR_TIMER0_RELOAD_LO
  | 0x09 -> Some CSR_TIMER0_RELOAD_HI
  | 0x0A -> Some CSR_TIMER0_FRAC
  | 0x0B -> Some CSR_TIMER1_RELOAD_LO
  | 0x0C -> Some CSR_TIMER1_RELOAD_HI
  | 0x0D -> Some CSR_TIMER1_FRAC
  | 0x0E -> Some CSR_TIMER_SAMPLE_PT
  | 0x0F -> Some CSR_PRESCALER_DIV
  | 0x10 -> Some CSR_TX_SHIFTER_CTRL
  | 0x11 -> Some CSR_TX_FRAME_LEN
  | 0x12 -> Some CSR_RX_SHIFTER_CTRL
  | 0x13 -> Some CSR_RX_FRAME_LEN
  | 0x14 -> Some CSR_SHIFT_CLK_PIN
  | 0x15 -> Some CSR_DESER_IN_PIN
  | 0x16 -> Some CSR_SYNC_PAT_LO
  | 0x17 -> Some CSR_SYNC_PAT_HI
  | 0x18 -> Some CSR_LINE_MOD_CONFIG
  | 0x19 -> Some CSR_STUFFER_CONFIG
  | 0x1E -> Some CSR_SYNC_CTRL
  | 0x1F -> Some CSR_PUSH_RX_STATUS
  | 0x20 -> Some CSR_CRC_CONFIG
  | 0x21 -> Some CSR_CRC_POLY_B0
  | 0x22 -> Some CSR_CRC_POLY_B1
  | 0x23 -> Some CSR_CRC_POLY_B2
  | 0x24 -> Some CSR_CRC_POLY_B3
  | 0x25 -> Some CSR_CRC_SEED_B0
  | 0x26 -> Some CSR_CRC_SEED_B1
  | 0x27 -> Some CSR_CRC_SEED_B2
  | 0x28 -> Some CSR_CRC_SEED_B3
  | 0x29 -> Some CSR_CRC_EXPECT_B0
  | 0x2A -> Some CSR_CRC_EXPECT_B1
  | 0x2B -> Some CSR_CRC_EXPECT_B2
  | 0x2C -> Some CSR_CRC_EXPECT_B3
  | 0x30 -> Some CSR_CH0_OUT_SRC
  | 0x31 -> Some CSR_CH0_OE_SRC
  | 0x32 -> Some CSR_CH1_OUT_SRC
  | 0x33 -> Some CSR_CH1_OE_SRC
  | 0x34 -> Some CSR_CH2_OUT_SRC
  | 0x35 -> Some CSR_CH2_OE_SRC
  | 0x36 -> Some CSR_CH3_OUT_SRC
  | 0x37 -> Some CSR_CH3_OE_SRC
  | 0x38 -> Some CSR_IO_CROSSBAR_CH0
  | 0x39 -> Some CSR_IO_CROSSBAR_CH1
  | 0x3A -> Some CSR_IO_CROSSBAR_CH2
  | 0x3B -> Some CSR_IO_CROSSBAR_CH3
  | 0x3C -> Some CSR_IO_SYNC_STAGES
  | 0x3D -> Some CSR_IO_GLITCH_CFG
  | 0x3E -> Some CSR_IO_ARB_CTRL
  | 0x3F -> Some CSR_IO_SPI_MODE
  | 0x40 -> Some CSR_GLITCH_WIDTH
  | 0x41 -> Some CSR_GLITCH_TRIGGER
  | 0x42 -> Some CSR_TIMESTAMP_B0
  | 0x43 -> Some CSR_TIMESTAMP_B1
  | 0x44 -> Some CSR_TIMESTAMP_B2
  | 0x45 -> Some CSR_TIMESTAMP_B3
  | 0x46 -> Some CSR_TIMESTAMP_CFG
  | 0x47 -> Some CSR_TIMER_RESYNC
  | 0x48 -> Some CSR_HFT_HASH_LO
  | 0x49 -> Some CSR_HFT_HASH_HI
  | 0x4A -> Some CSR_HFT_CFG
  | 0x4B -> Some CSR_EVENT_LATCH_CTRL
  | 0x7F -> Some CSR_CHIP_ID_REV
  | _ -> None

let all_csrs = [
  CSR_CORE_CTRL;
  CSR_CORE_STATUS;
  CSR_DMA_CTRL;
  CSR_DMA_STATUS;
  CSR_IRQ_MASK;
  CSR_IRQ_STATUS;
  CSR_TRAP_VECTOR;
  CSR_COND_PIN_SEL;
  CSR_TIMER0_RELOAD_LO;
  CSR_TIMER0_RELOAD_HI;
  CSR_TIMER0_FRAC;
  CSR_TIMER1_RELOAD_LO;
  CSR_TIMER1_RELOAD_HI;
  CSR_TIMER1_FRAC;
  CSR_TIMER_SAMPLE_PT;
  CSR_PRESCALER_DIV;
  CSR_TX_SHIFTER_CTRL;
  CSR_TX_FRAME_LEN;
  CSR_RX_SHIFTER_CTRL;
  CSR_RX_FRAME_LEN;
  CSR_SHIFT_CLK_PIN;
  CSR_DESER_IN_PIN;
  CSR_SYNC_PAT_LO;
  CSR_SYNC_PAT_HI;
  CSR_LINE_MOD_CONFIG;
  CSR_STUFFER_CONFIG;
  CSR_SYNC_CTRL;
  CSR_PUSH_RX_STATUS;
  CSR_CRC_CONFIG;
  CSR_CRC_POLY_B0;
  CSR_CRC_POLY_B1;
  CSR_CRC_POLY_B2;
  CSR_CRC_POLY_B3;
  CSR_CRC_SEED_B0;
  CSR_CRC_SEED_B1;
  CSR_CRC_SEED_B2;
  CSR_CRC_SEED_B3;
  CSR_CRC_EXPECT_B0;
  CSR_CRC_EXPECT_B1;
  CSR_CRC_EXPECT_B2;
  CSR_CRC_EXPECT_B3;
  CSR_CH0_OUT_SRC;
  CSR_CH0_OE_SRC;
  CSR_CH1_OUT_SRC;
  CSR_CH1_OE_SRC;
  CSR_CH2_OUT_SRC;
  CSR_CH2_OE_SRC;
  CSR_CH3_OUT_SRC;
  CSR_CH3_OE_SRC;
  CSR_IO_CROSSBAR_CH0;
  CSR_IO_CROSSBAR_CH1;
  CSR_IO_CROSSBAR_CH2;
  CSR_IO_CROSSBAR_CH3;
  CSR_IO_SYNC_STAGES;
  CSR_IO_GLITCH_CFG;
  CSR_IO_ARB_CTRL;
  CSR_IO_SPI_MODE;
  CSR_GLITCH_WIDTH;
  CSR_GLITCH_TRIGGER;
  CSR_TIMESTAMP_B0;
  CSR_TIMESTAMP_B1;
  CSR_TIMESTAMP_B2;
  CSR_TIMESTAMP_B3;
  CSR_TIMESTAMP_CFG;
  CSR_TIMER_RESYNC;
  CSR_HFT_HASH_LO;
  CSR_HFT_HASH_HI;
  CSR_HFT_CFG;
  CSR_EVENT_LATCH_CTRL;
  CSR_CHIP_ID_REV;
]

module CoreCtrl = struct
  let csr = CSR_CORE_CTRL
  let run = 1 lsl 0
  let step = 1 lsl 1
  let reset = 1 lsl 2
end

module CoreStatus = struct
  let csr = CSR_CORE_STATUS
  let halted = 1 lsl 0
  let trapped = 1 lsl 1
  let error = 1 lsl 2
  let rx_framing_err = 1 lsl 3
end

module DmaCtrl = struct
  let csr = CSR_DMA_CTRL
  let dma_en = 1 lsl 0
  let dir_rx = 1 lsl 1
  let watermark_mask = 0x0C
  let wm_not_full_empty = 0x00
  let wm_half = 0x04
  let wm_near = 0x08
  let wm_empty_full = 0x0C
end

module DmaStatus = struct
  let csr = CSR_DMA_STATUS
  let tx_occ_mask = 0x07
  let rx_occ_mask = 0x38
  let rx_overrun = 1 lsl 6
  let tx_underrun = 1 lsl 7
end

module IrqFlags = struct
  let csr = CSR_IRQ_STATUS
  let tx_empty = 1 lsl 0
  let rx_ready = 1 lsl 1
  let frame_done = 1 lsl 2
  let trap_ack = 1 lsl 3
  let ucode_irq = 1 lsl 4
end

module ChOutSrc = struct
  let csr = CSR_CH0_OUT_SRC
  let pin_latch = 0x00
  let tx_shift = 0x01
  let line_coder = 0x02
  let timer_clk = 0x03
  let glitch = 0x04
  let spi_clk = 0x05
end

module ChOeSrc = struct
  let csr = CSR_CH0_OE_SRC
  let pin_latch = 0x00
  let fixed_in = 0x01
  let tx_active = 0x02
  let od_active_low = 0x03
  let fixed_out = 0x04
end

module CondPinInternal = struct
  let csr = CSR_COND_PIN_SEL
  let rx_sampled_bit = 0x08
  let bit_monitor_err = 0x09
  let event_latch = 0x0A
  let host_flag0 = 0x0B
  let host_flag1 = 0x0C
  let error_passive = 0x0B
  let bus_off = 0x0C
  let timer0_running = 0x0D
  let timer1_running = 0x0E
  let sync_locked = 0x0F
  let host_flags_only = 1 lsl 5
  let host_flag0_bit = 1 lsl 6
  let host_flag1_bit = 1 lsl 7
  let host_error_passive = 1 lsl 6
  let host_bus_off = 1 lsl 7
end

module EventLatchCtrl = struct
  let csr = CSR_EVENT_LATCH_CTRL
  let pin_sel_mask = 0x07
  let mode_off = 0x00
  let mode_rise_high = 0x08
  let mode_fall_low = 0x10
  let mode_both = 0x18
  let src_pin_edge = 0x00
  let src_pin_level = 0x20
  let src_timer_zero = 0x40
  let src_match = 0x60
  let clear = 1 lsl 7
end

module IoArbCtrl = struct
  let csr = CSR_IO_ARB_CTRL
  let enable = 1 lsl 0
  let ch_mask = 0x06
  let mode_bit_err = 1 lsl 3
end

module TimerResync = struct
  let csr = CSR_TIMER_RESYNC
  let enable = 1 lsl 0
  let edge_mask = 0x06
  let edge_falling = 0x00
  let edge_rising = 0x02
  let edge_both = 0x04
  let arm_sample_pt = 1 lsl 3
  let ignore_own_tx = 1 lsl 4
end
