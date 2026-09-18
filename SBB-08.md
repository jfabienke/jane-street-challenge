# SBB-08: DSL & Microcode ISA Specification

> **Document Status:** Technical Architecture Baseline & Interface Contract (Release 2.2)  
> **Assigned Scope:** Software-Hardware Interface, Language Specification & Microcode ISA  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-04.md](SBB-04.md), [SBB-07.md](SBB-07.md), [SBB-09.md](SBB-09.md), [docs/reviews/REVIEW-2.md](docs/reviews/REVIEW-2.md)  

---

## 1. Executive Summary & Architectural Contract

`SBB-08` defines the **formal interface contract** between the software compiler toolchain and the ASIC execution hardware:
1. **OCaml-Inspired Domain-Specific Language (DSL):** Declarative syntax for specifying protocol state machines, packet framing, and timing constraints.
2. **64-Bit Horizontal VLIW Microcode ISA:** Directly drives the seven ASIC engine-lets in parallel, featuring an embedded 8-bit immediate operand, autonomous hardware-clocked shifting, dual-timer pacing, and split-FIFO streaming.
3. **1-Cycle Branch Delay Slot Execution Model:** Synchronous on-chip SRAM read latency requires a 1-instruction branch delay slot, which is scheduled and filled by the [SBB-09.md](SBB-09.md) compiler.
4. **Autonomous Datapath-to-Pin Plumbing:** Channel output sources (`CSR_CHx_OUT_SRC`) and input selectors (`CSR_PIN_INPUT_SEL`) in [SBB-04.md](SBB-04.md) eliminate manual bit-copying loops, allowing the serializer, line coder, and baud clocks to drive pins directly in hardware.

---

## 2. 64-Bit Horizontal VLIW Microcode Word

```
+---------------+---------------+---------------+---------------+---------------+---------------+---------------+---------------+
| IMM & DEST    | SBB-01 (Shift)| SBB-02 (Line) | SBB-03 (Seq)  | SBB-04 (I/O)  | SBB-05 (Time) | SBB-06 (FIFO) | SBB-07 (CSR)  |
| [63:54] 10b   | [53:44] 10b   | [43:41] 3b    | [40:26] 15b   | [25:18] 8b    | [17:13] 5b    | [12:10] 3b    | [9:2] 8b [1:0]|
+---------------+---------------+---------------+---------------+---------------+---------------+---------------+---------------+
*(Total: 10 + 10 + 3 + 15 + 8 + 5 + 3 + 8 + 2 RSV = 64 bits)*
```

### Microcode Field Assignments:

| Bit Range | Field Name | Width | Function & Architectural Description |
|---|---|---|---|
| **[63:56]** | `IMM` | 8 bits | Embedded immediate literal operand (0–255, signed -128..+127). |
| **[55:54]** | `IMM_DEST` | 2 bits | Directs immediate operand: `00` = Loop Count, `01` = Timer0 Reload Low, `10` = Absolute PC ($0..255$), `11` = CSR Write Data. |
| **[53]** | `SHIFT_DIR` | 1 bit | Shift direction: `0` = Shift Right (LSB first), `1` = Shift Left (MSB first). |
| **[52]** | `SHIFT_EN` | 1 bit | Manual shifter execution enable (active when `CSR_SHIFTER_CONFIG.SHIFT_CLK_SEL = 00`). |
| **[51:47]** | `SHIFT_AMT` | 5 bits | Shift amount per cycle (0 to 31 bits). |
| **[46]** | `SHIFT_LOAD` | 1 bit | Parallel load from TX FIFO into shift register. |
| **[45]** | `CRC_EN` | 1 bit | Advances programmable Galois CRC LFSR by one serial bit position. |
| **[44]** | `CRC_RESET` | 1 bit | Re-seeds CRC register to initial seed value in `CSR_CRC_SEED`. |
| **[43]** | `LINE_MOD_EN` | 1 bit | Enables line modulation (NRZ, NRZI, or Manchester per CSR config). |
| **[42]** | `STUFF_EN` | 1 bit | Enables run-length tracking and bit-stuffing/destuffing per CSR threshold. |
| **[41]** | `STUFF_ERR_CLR`| 1 bit | Clears latched bit-stuff violation exception flag. |
| **[40:38]** | `NEXT_ADDR_SEL`| 3 bits | `000` = PC + 1, `001` = Branch Relative, `010` = Branch Absolute (`IMM`), `011` = Loop Return, `100` = Trap Vector (`CSR_TRAP_VECTOR`). |
| **[37:34]** | `COND_CODE` | 4 bits | Branch condition: `0000` = Always, `0001` = Pin High, `0010` = Pin Low (evaluates pin in `CSR_COND_PIN_SEL`), `0011` = Timer0 Zero, `0100` = Timer1 Zero, `0101` = CRC Valid (`== CSR_CRC_EXPECT`), `0110` = TX FIFO Empty, `0111` = TX FIFO Full, `1000` = RX FIFO Empty, `1001` = RX FIFO Full, `1010` = Stuff Error, `1011` = Arb Lost, `1100` = Glitch Trigger, `1101` = Frame Shift Done. |
| **[33:32]** | `LOOP_CTRL` | 2 bits | `00` = NOP, `01` = Load Counter (`IMM`), `10` = Decrement & Branch if $\ne 0$, `11` = Pop Stack. |
| **[31:26]** | `BRANCH_TARGET`| 6 bits | Signed relative branch offset ($\pm 32$ instructions). |
| **[25:22]** | `PIN_OUT_VAL` | 4 bits | Literal output values for logical channels [3:0] (active when `CSR_CHx_OUT_SRC = 00`). |
| **[21:18]** | `PIN_OE_EN` | 4 bits | Output enable masks for channels [3:0]: `0` = High-Z / Input, `1` = Active Drive. |
| **[17]** | `TIMER_START` | 1 bit | Strobes countdown reload on selected timer. |
| **[16]** | `TIMER_SEL` | 1 bit | Selects target timer: `0` = Timer 0 (baud down-counter), `1` = Timer 1 (timeout). |
| **[15:14]** | `TIMER_MODE` | 2 bits | `00` = One-Shot, `01` = Periodic Auto-Reload, `10` = Fractional-N Baud Accumulator, `11` = Halt. |
| **[13]** | `PACE_WAIT` | 1 bit | Sequence Gating: Halts sequencer until active timer expires (zero-overhead wait). |
| **[12]** | `TX_FIFO_POP` | 1 bit | Pops next 32-bit payload word from TX FIFO into staging registers. |
| **[11]** | `RX_FIFO_PUSH`| 1 bit | Pushes active received word into RX FIFO. |
| **[10]** | `RX_SRC_SEL` | 1 bit | RX input source: `0` = Shift Register, `1` = Direct Synchronized Pin Capture. |
| **[9]** | `DMA_REQ_TRIG`| 1 bit | Asserts manual DMA transfer request pulse to host MCU. |
| **[8]** | `IRQ_ASSERT` | 1 bit | Asserts active-high interrupt pulse on `uo_out[7]` (`IRQ_LINE`). |
| **[7]** | `CSR_STROBE` | 1 bit | Strobes memory-mapped CSR write using `IMM` and `CSR_ADDR`. |
| **[6:2]** | `CSR_ADDR` | 5 bits | Direct 5-bit address targeting any of the 32 internal CSR registers (`0x00`–`0x1F`). |
| **[1:0]** | `RESERVED` | 2 bits | Reserved for future engine-let expansions (tied to 0). |

---

## 3. Branch Execution, Priority & 1-Cycle Delay Slot Architecture

Because the ASIC utilizes an on-chip synchronous SRAM macro (`256x64`), memory access exhibits a 1-cycle read latency:
- **Cycle $n$:** PC presented to SRAM macro address bus.
- **Cycle $n+1$:** Microcode word $W_n$ available at SRAM output registers; instruction executes. Branch condition is evaluated at the end of cycle $n+1$.
- **Cycle $n+2$ (Delay Slot):** Instruction $W_{n+1}$ (the sequential instruction following the branch) **always executes**.
- **Cycle $n+3$:** Microcode word at branch target address $W_{\text{target}}$ executes.

### Execution Priority Rule:
If `LOOP_CTRL = 10` (Decrement & Branch) is asserted in the same word as `NEXT_ADDR_SEL`:
1. If the hardware loop counter is non-zero, the **loop branch takes strict precedence**.
2. When the loop counter decrements to zero (or `LOOP_CTRL = 00`), `NEXT_ADDR_SEL` determines the next fetch target.

---

## 4. Worked Microcode Example: Autonomous Full-Duplex UART

In this architecture, bit shifting is clocked **autonomously by hardware** (`CSR_SHIFTER_CONFIG.SHIFT_CLK_SEL = 01`, Timer 0 baud strobe), and channel 0 output is driven **directly by the serializer/line coder** (`CSR_CH0_OUT_SRC = 02`). Microcode handles framing boundaries, enabling simultaneous full-duplex transmission and reception:

```asm
; ==============================================================================
; CSR Initialization (Loaded at boot via host bus):
; CSR_TIMER0_RELOAD = 434 (50 MHz / 115,200 baud)
; CSR_SHIFTER_CONFIG = SHIFT_CLK_SEL: Timer 0 Strobe (01)
; CSR_CH0_OUT_SRC = 02 (Line Coder drives TX pin directly)
; CSR_IO_CROSSBAR = Ch0_Out -> uio[1] (TX), Ch0_In -> uio[0] (RX)
; ==============================================================================

; --- START OF FRAME: Check TX FIFO & Load 8 Data Bits ---
0x00: COND_CODE=TX_FIFO_EMPTY, NEXT_ADDR_SEL=BRANCH_REL, BRANCH_TARGET=0x00 ; Poll TX
0x01: NOP ; (Delay slot)

0x02: SHIFT_LOAD=1, LINE_MOD_EN=1, TIMER_SEL=0, TIMER_MODE=PERIODIC, TIMER_START=1
0x03: IMM=0x08, IMM_DEST=LOOP, LOOP_CTRL=LOAD ; Load 8-bit loop counter in delay slot

; --- DATA SHIFTING PHASE: Hardware shifts autonomously on Timer 0 strobes ---
; Sequencer monitors FRAME_SHIFT_DONE flag while concurrently checking RX framing:
0x04: COND_CODE=FRAME_SHIFT_DONE, NEXT_ADDR_SEL=BRANCH_REL, BRANCH_TARGET=+2
0x05: COND_CODE=RX_FIFO_FULL, NEXT_ADDR_SEL=TRAP ; Check RX overflow in delay slot!

; --- STOP BIT & PACKET COMPLETION ---
0x06: PACE_WAIT=1, PIN_OUT_VAL=0x1, NEXT_ADDR_SEL=PC+1 ; Assert Stop Bit (High)
0x07: RX_FIFO_PUSH=1, RX_SRC_SEL=0 ; Push completed RX word into RX FIFO in delay slot!

0x08: IRQ_ASSERT=1, NEXT_ADDR_SEL=BRANCH_ABS, IMM=0x00, IMM_DEST=PC ; Frame done, loop
0x09: NOP ; (Delay slot)
```
*(Demonstrates concurrent full-duplex execution: Timer 0 autonomously clocks the serializer and deserializer; the sequencer concurrently monitors TX progress and RX framing without single-bit spin-wait deadlocks).*
