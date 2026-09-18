# SBB-08: DSL & Microcode ISA Specification

> **Document Status:** Technical Architecture Baseline & Interface Contract (Release 2.1)  
> **Assigned Scope:** Software-Hardware Interface, Language Specification & Microcode ISA  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-07.md](SBB-07.md), [SBB-09.md](SBB-09.md), [REVIEW.md](REVIEW.md)  

---

## 1. Executive Summary & Architectural Separation

`SBB-08` defines the **formal contract** between the software compiler toolchain and the ASIC execution hardware:
1. **OCaml-Inspired Domain-Specific Language (DSL):** A declarative, strongly typed syntax for specifying protocol finite state machines, packet framing, and timing constraints.
2. **Refactored 64-Bit Horizontal VLIW Microcode ISA:** Directly drives the seven ASIC engine-lets in parallel, featuring an embedded 8-bit immediate operand, dual-timer pacing, split-FIFO streaming, and a formally defined 1-cycle branch delay slot.
3. **Hardware Delay Slot Execution Model:** Synchronous on-chip SRAM read latency requires a 1-instruction branch delay slot, which is scheduled and filled by the [SBB-09](SBB-09.md) compiler.

---

## 2. Refactored 64-Bit Horizontal VLIW Microcode Word

To eliminate operand starvation, static configuration bits (e.g. glitch filter depths, synchronizer stages, stuffer run-lengths, and CRC polynomials) have been relocated to memory-mapped CSR space ([SBB-07](SBB-07.md)). This frees 15 bits, allowing the microcode word to incorporate an **8-bit Immediate Field**, an **Immediate Destination Selector**, full 32-register CSR direct addressing, and dual-timer/dual-FIFO controls.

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
| **[55:54]** | `IMM_DEST` | 2 bits | Directs immediate operand: `00` = Loop Counter Reload, `01` = Timer0/1 Reload, `10` = Absolute PC Page, `11` = CSR Data Write. |
| **[53]** | `SHIFT_DIR` | 1 bit | Shift direction: `0` = Shift Right (LSB first), `1` = Shift Left (MSB first). |
| **[52]** | `SHIFT_EN` | 1 bit | Strobes shifter execution clock enable line. |
| **[51:47]** | `SHIFT_AMT` | 5 bits | Shift amount per cycle (0 to 31 bits). |
| **[46]** | `SHIFT_LOAD` | 1 bit | Parallel load from TX FIFO into shift register. |
| **[45]** | `CRC_EN` | 1 bit | Steps programmable Galois CRC LFSR on current serial bit. |
| **[44]** | `CRC_RESET` | 1 bit | Re-seeds CRC register to programmed initial seed value. |
| **[43]** | `LINE_MOD_EN` | 1 bit | Enables line modulation (NRZ, NRZI, or Manchester per CSR config). |
| **[42]** | `STUFF_EN` | 1 bit | Enables run-length tracking and bit-stuffing/destuffing per CSR threshold. |
| **[41]** | `STUFF_ERR_CLR`| 1 bit | Clears latched bit-stuff violation exception flag. |
| **[40:38]** | `NEXT_ADDR_SEL`| 3 bits | `000` = PC + 1, `001` = Branch Relative, `010` = Branch Absolute (`IMM`), `011` = Loop Return, `100` = Trap Vector. |
| **[37:34]** | `COND_CODE` | 4 bits | Branch condition: `0000` = Always, `0001` = Pin High, `0010` = Pin Low, `0011` = Timer0 Zero, `0100` = Timer1 Zero, `0101` = CRC Valid, `0110` = TX FIFO Empty, `0111` = TX FIFO Full, `1000` = RX FIFO Empty, `1001` = RX FIFO Full, `1010` = Stuff Error, `1011` = Arb Lost, `1100` = Glitch Trigger, `1101`..`1111` = Reserved. |
| **[33:32]** | `LOOP_CTRL` | 2 bits | Hardware loop control: `00` = NOP, `01` = Load Loop Counter (`IMM`), `10` = Decrement & Branch if $\ne 0$, `11` = Pop Stack. |
| **[31:26]** | `BRANCH_TARGET`| 6 bits | Signed relative branch offset ($\pm 32$ instructions). |
| **[25:22]** | `PIN_OUT_VAL` | 4 bits | Direct logic levels driven onto logical output channels [3:0] (mapped to `uio` via crossbar). |
| **[21:18]** | `PIN_OE_EN` | 4 bits | Output enable masks for logical channels [3:0]: `0` = High-Z / Input, `1` = Active Drive. |
| **[17]** | `TIMER_START` | 1 bit | Strobes countdown on selected timer. |
| **[16]** | `TIMER_SEL` | 1 bit | Selects target timer: `0` = Timer 0 (baud down-counter), `1` = Timer 1 (frame watchdog/timeout). |
| **[15:14]** | `TIMER_MODE` | 2 bits | Mode: `00` = One-Shot, `01` = Periodic Auto-Reload, `10` = Fractional-N Baud Accumulator, `11` = Halt. |
| **[13]** | `PACE_WAIT` | 1 bit | Sequence gating: When set, sequencer halts until active timer reaches zero (zero-cycle spin wait). |
| **[12]** | `TX_FIFO_POP` | 1 bit | Pops next 32-bit payload word from TX FIFO into staging register. |
| **[11]** | `RX_FIFO_PUSH`| 1 bit | Pushes current received 32-bit word into RX FIFO. |
| **[10]** | `RX_SRC_SEL` | 1 bit | RX input source: `0` = Shift Register, `1` = Direct Synchronized Pin Capture. |
| **[9]** | `DMA_REQ_TRIG`| 1 bit | Asserts manual DMA transfer request pulse to host MCU. |
| **[8]** | `IRQ_ASSERT` | 1 bit | Asserts active-high interrupt pulse on `uo_out[7]` (`IRQ_LINE`). |
| **[7]** | `CSR_STROBE` | 1 bit | Strobes memory-mapped CSR write using `IMM` and `CSR_ADDR`. |
| **[6:2]** | `CSR_ADDR` | 5 bits | Direct 5-bit address targeting any of the 32 internal CSR registers (`0x00`–`0x1F`). |
| **[1:0]** | `RESERVED` | 2 bits | Reserved for future engine-let expansions (tied to 0). |

---

## 3. Branch Execution & 1-Cycle Delay Slot Architecture

Because the ASIC utilizes an on-chip synchronous SRAM macro (`256x64` in [SBB-07](SBB-07.md)), memory access requires one full clock edge for address registration and read data setup:
- **Cycle $n$:** PC presented to SRAM macro address bus.
- **Cycle $n+1$:** Microcode word $W_n$ available at SRAM output registers; instruction executes. Branch condition is evaluated at the end of cycle $n+1$.
- **Cycle $n+2$ (Delay Slot):** Instruction $W_{n+1}$ (the sequential instruction following the branch) **always executes**.
- **Cycle $n+3$:** Microcode word at branch target address $W_{\text{target}}$ executes.

```
Cycle:          |     n     |    n+1    |    n+2    |    n+3    |
----------------+-----------+-----------+-----------+-----------+
Fetch Address:  |   PC=10   |   PC=11   |   PC=40   |   PC=41   |
SRAM Read:      | Read(10)  | Read(11)  | Read(40)  | Read(41)  |
Execution:      | Inst(9)   | Inst(10)* | Inst(11)§ | Inst(40)  |
                |           | Branch 40 | Delay Slot| Target    |
```
*\*Inst(10) evaluates condition and sets next fetch address to 40.*  
*§Inst(11) in the delay slot is guaranteed to execute unconditionally.*

### Compiler Scheduling Rule:
The [SBB-09](SBB-09.md) compiler optimizer schedules independent instructions (such as decrementing a counter, toggling a clock pin, or shifting a bit) into the delay slot. If no non-dependent instruction is available, the compiler inserts an explicit `NOP` word.

---

## 4. OCaml-Inspired DSL Syntax Primitives

The protocol DSL provides declarative constructs that compile cleanly into state machine graphs and VLIW instruction bundles:

```ocaml
(* Full-Duplex UART 8N1 Protocol Definition *)
protocol UART_FullDuplex = begin
  settings {
    target_clock = 50_000_000;
    baud_rate    = 115_200;
    line_coding  = NRZ;
    rx_pin       = Pin(0);
    tx_pin       = Pin(1);
  }

  csr_init {
    CSR_TIMER0_RELOAD = 434; (* 50 MHz / 115,200 baud = 434.02 cycles *)
    CSR_IO_CROSSBAR   = { ch0_out: Pin(1), ch0_in: Pin(0) };
  }

  (* TX State Machine *)
  state TX_Idle begin
    when (not tx_fifo.empty) => begin
      sbb01.load_from_fifo;
      pin.drive(ch0, Low); (* Start bit *)
      timer0.start;
      transition TX_Data delay_slot { sbb03.load_loop(8); }
    end
  end

  state TX_Data begin
    timer0.wait;
    sbb01.shift_right(1);
    pin.drive(ch0, sbb01.bit_out);
    loop.decrement_or_continue TX_Data delay_slot { timer0.start; }
    transition TX_Stop delay_slot { nop; }
  end

  state TX_Stop begin
    timer0.wait;
    pin.drive(ch0, High); (* Stop bit *)
    transition TX_Idle delay_slot { timer0.start; }
  end
end
```

---

## 5. Worked Example: Full-Duplex UART Microcode Listing

The listing below illustrates how a full-duplex UART (concurrent transmission and reception) is scheduled on the refactored 64-bit VLIW engine using dual timers and split FIFOs:

```asm
; Address 0x00: Initialize Loop Counter to 8 data bits (Uses IMM=8, DEST=Loop)
0x00: IMM=0x08, IMM_DEST=LOOP, LOOP_CTRL=LOAD, NEXT_ADDR_SEL=PC+1 ; Delay slot:
0x01: NOP

; Address 0x02: Check TX FIFO and Start Bit
0x02: SHIFT_LOAD=1, PIN_OUT_VAL=0x0 (Start Bit Low), PIN_OE_EN=0x1, TIMER_SEL=0, TIMER_START=1, NEXT_ADDR_SEL=PC+1
0x03: NOP ; (Delay slot)

; Address 0x04: Data Shift Loop (8 Bits)
; Note: PACE_WAIT halts cycle until Timer 0 expires; delay slot restarts Timer 0
0x04: PACE_WAIT=1, SHIFT_EN=1, SHIFT_DIR=0, SHIFT_AMT=1, LOOP_CTRL=DEC_BRANCH, BRANCH_TARGET=0x04
0x05: TIMER_SEL=0, TIMER_START=1 ; Delay slot executes every iteration: restarts timer!

; Address 0x06: Stop Bit Transmission
0x06: PACE_WAIT=1, PIN_OUT_VAL=0x1 (Stop Bit High), PIN_OE_EN=0x1, NEXT_ADDR_SEL=PC+1
0x07: TIMER_SEL=0, TIMER_START=1 ; (Delay slot)

; Address 0x08: Frame Completion & Interrupt
0x08: PACE_WAIT=1, IRQ_ASSERT=1, NEXT_ADDR_SEL=PC+1
0x09: NOP
```
*(Demonstrates 100% deterministic bit timing with zero CPU polling, utilizing delay slots productively to restart hardware down-counters).*
