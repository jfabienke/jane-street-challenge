# SBB-08: DSL & Microcode ISA Specification

> **Document Status:** Technical Architecture Baseline & Interface Contract (Release 2.4 — Frozen Baseline)  
> **Assigned Scope:** Software-Hardware Interface, Language Specification & Microcode ISA  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-03.md](SBB-03.md), [SBB-04.md](SBB-04.md), [SBB-05.md](SBB-05.md), [SBB-07.md](SBB-07.md), [SBB-09.md](SBB-09.md)  

---

## 1. Executive Summary & Architectural Contract

`SBB-08` defines the **formal interface contract** between the software compiler toolchain and the ASIC execution hardware:
1. **OCaml Protocol Specification (embedded DSL):** Typed OCaml for specifying protocol state machines, packet framing, timing constraints and tier placement (ASIC, PIO, Embassy); see [SBB-09](SBB-09.md) and [docs/plans/OCAML-DSL.md](../plans/OCAML-DSL.md). Items 2–4 (the ISA contract) are unchanged.
2. **64-Bit Horizontal VLIW Microcode ISA:** Directly drives the seven ASIC engine-lets in parallel, featuring an embedded 8-bit immediate operand, a flat 7-bit CSR address space (128 byte-wide registers), dual-shifter full-duplex control, and split-FIFO streaming.
3. **1-Cycle Branch Delay Slot Execution Model:** Synchronous on-chip SRAM read latency requires a 1-instruction branch delay slot, which is scheduled and filled by the [SBB-09.md](SBB-09.md) compiler.
4. **Autonomous Datapath-to-Pin Plumbing:** Channel output sources (`CSR_CHx_OUT_SRC`) and output-enable sources (`CSR_CHx_OE_SRC`) in [SBB-04.md](SBB-04.md) eliminate manual bit-copying loops, allowing the serializer, line coder, and baud clocks to drive pins directly in hardware.

---

## 2. 64-Bit Horizontal VLIW Microcode Word

```
+---------------+----------------+---------------+---------------+---------------+---------------+---------------+---------------+
| IMM & DEST    | SBB-01 (Shift) | SBB-02 (Line) | SBB-03 (Seq)  | SBB-04 (I/O)  | SBB-05 (Time) | SBB-06 (FIFO) | SBB-07 (CSR)  |
| [63:54] 10b   | [53:44] 10b    | [43:41] 3b    | [40:26] 15b   | [25:18] 8b    | [17:13] 5b    | [12:10] 3b    | [9:0] 10b     |
+---------------+----------------+---------------+---------------+---------------+---------------+---------------+---------------+
*(Total: 10 + 10 + 3 + 15 + 8 + 5 + 3 + 10 = 64 bits)*
```

### Microcode Field Assignments:

| Bit Range | Field Name | Width | Function & Architectural Description |
|---|---|---|---|
| **[63:56]** | `IMM` | 8 bits | Embedded immediate literal operand (0–255, signed -128..+127). |
| **[55:54]** | `IMM_DEST` | 2 bits | Directs immediate operand: `00` = Loop Count, `01` = Timer0 Reload Low (writes `CSR_TIMER0_RELOAD_LO` only; the high byte is unchanged, so runtime reload switching such as CAN-FD 100→10 requires both values < 256), `10` = Absolute PC ($0..255$), `11` = CSR Write Data. |
| **[53]** | `SHIFT_DIR` | 1 bit | Shift direction for *manual* barrel shifts (`SHIFT_EN`/`SHIFT_AMT`): `0` = Shift Right (LSB first), `1` = Shift Left (MSB first). Autonomous (timer/pin-clocked) shifting uses `CSR_TX_SHIFTER_CTRL[2]` instead. |
| **[52]** | `SHIFT_EN` | 1 bit | Manual single-bit shift step (active when clock select = Microcode). |
| **[51:47]** | `SHIFT_AMT` | 5 bits | Logarithmic barrel shift amount per cycle (0 to 31 bits; a programmed value of `0` denotes a single-bit shift step). |
| **[46]** | `SHIFT_LOAD` | 1 bit | Parallel loads 32-bit word from TX FIFO into TX serializer. Does not pop the FIFO: assert `TX_FIFO_POP` in the same word to consume the word (a load from the CRC source must not pop). |
| **[45]** | `CRC_EN` | 1 bit | Advances programmable Galois CRC LFSR by one serial bit position. |
| **[44]** | `CRC_RESET` | 1 bit | Resets CRC accumulator register to initial seed value in `CSR_CRC_SEED_B0..B3`. |
| **[43]** | `LINE_MOD_EN` | 1 bit | Enables line modulation (NRZ, NRZI, or Manchester per CSR config). |
| **[42]** | `STUFF_EN` | 1 bit | Enables run-length tracking and bit-stuffing/destuffing per CSR threshold. Effective enable is `STUFF_EN AND CSR_STUFFER_CONFIG[4]`. |
| **[41]** | `STUFF_ERR_CLR`| 1 bit | Clears latched bit-stuff violation exception flag. |
| **[40:38]** | `NEXT_ADDR_SEL`| 3 bits | `000` = PC + 1, `001` = Branch Relative, `010` = Branch Absolute (`IMM`), `011` = Reserved (hardware relative branch; rejected by assembler), `100` = Trap Vector (`CSR_TRAP_VECTOR`). |
| **[37:34]** | `COND_CODE` | 4 bits | `0000` = Always, `0001` = Pin High, `0010` = Pin Low (evaluates `CSR_COND_PIN_SEL`), `0011` = Timer0 Zero, `0100` = Timer1 Zero, `0101` = CRC Valid (`== CSR_CRC_EXPECT`), `0110` = TX FIFO Empty, `0111` = TX FIFO Full, `1000` = RX FIFO Empty, `1001` = RX FIFO Full, `1010` = Stuff Error, `1011` = Arb Lost, `1100` = Glitch Trigger, `1101` = TX Frame Done (next-word register full in TX chain mode), `1110` = TX Frame Busy, `1111` = RX Frame Done. |
| **[33:32]** | `LOOP_CTRL` | 2 bits | `00` = NOP, `01` = Load Counter (`IMM`), `10` = Decrement & Branch if $\ne 0$, `11` = Load Counter from RX Holding Register (`loop_load_rx`: `rx_holding_data[7:0] & IMM` when `IMM != 0`, else `rx_holding_data[7:0]`; no hardware clamp or scaling). **Count Semantics:** `LOOP_LOAD imm = N` executes the loop body $N + 1$ times (decrementing until zero). The compiler/software loads $N - 1$ to execute $N$ iterations. |
| **[31:26]** | `BRANCH_TARGET`| 6 bits | Signed relative branch offset ($-32\dots+31$), measured from the address of the branch word itself: offset `0` branches to self, the delay slot is always at `+1`. |
| **[25:22]** | `PIN_OUT_VAL` | 4 bits | Pin latch command for channels [3:0], OUT half (see `PIN_OE_EN`). |
| **[21:18]** | `PIN_OE_EN` | 4 bits | Pin latch command for channels [3:0]: per channel `{PIN_OE_EN[x], PIN_OUT_VAL[x]}` = `00` hold, `01` release (OE 0, OUT 1), `10` drive 0, `11` drive 1. The latch is held across NOPs, delay slots, `PACE_WAIT`, halt and bubbles (masked words are all zeros) and is used where `CSR_CHx_OUT_SRC = 000` / `CSR_CHx_OE_SRC = 000` ([SBB-04](SBB-04.md) §1.3). |
| **[17]** | `TIMER_START` | 1 bit | Strobes countdown reload on selected timer. |
| **[16]** | `TIMER_SEL` | 1 bit | Selects target timer: `0` = Timer 0 (baud down-counter), `1` = Timer 1 (RX bit clock / watchdog). |
| **[15:14]** | `TIMER_MODE` | 2 bits | `00` = One-Shot, `01` = Periodic Auto-Reload, `10` = Reserved (tied to `01`), `11` = Halt. Fractional-N cycle stretching is applied automatically in modes `00`/`01` whenever `CSR_TIMERx_FRAC ≠ 0`; it is not a separate mode. |
| **[13]** | `PACE_WAIT` | 1 bit | Sequence Gating: the word is held and masked to NOP until the selected timer reaches zero, then executes exactly once (all its other fields fire in the release cycle) and the sequencer advances. |
| **[12]** | `TX_FIFO_POP` | 1 bit | Pops head 32-bit payload word from TX FIFO. When asserted together with `SHIFT_LOAD`, `SHIFT_LOAD` captures the head word as of the start of the cycle and the pop advances the read pointer afterwards. |
| **[11]** | `RX_FIFO_PUSH`| 1 bit | Manual push of the RX deserializer holding word into the RX FIFO; also clears the sticky `RX_FRAME_DONE` flag. Data payload in `rx_holding_reg` is right-aligned (e.g. bits `[7:0]` for 8-bit UART bytes), matching the right-aligned TX FIFO payload convention. Not needed when `CSR_RX_SHIFTER_CTRL[4]` (hardware auto-push) is set. |
| **[10]** | `RX_SRC_SEL` | 1 bit | Data pushed by `RX_FIFO_PUSH`: `0` = RX deserializer holding word, `1` = direct synchronized pin capture (`uio_in[7:0]` into bits `[7:0]`, upper bits zero). A deserializer auto-push in the same cycle takes precedence. |
| **[9]** | `DMA_REQ_TRIG`| 1 bit | Requests a host DMA transfer (latches sticky DREQ until the next host stream transfer). Hardware forces `HOST_DREQ` only while the transfer is possible (TX space / RX data), so it is safe in either direction; see SBB-07 §2.5. |
| **[8]** | `IRQ_ASSERT` | 1 bit | Asserts active-high interrupt pulse on `uo_out[7]` (`IRQ_LINE`). |
| **[7]** | `CSR_STROBE` | 1 bit | Strobes memory-mapped CSR write using `IMM` and `CSR_ADDR`. |
| **[6:0]** | `CSR_ADDR` | 7 bits | Direct 7-bit address targeting any of the 128 internal CSR byte registers (`0x00`–`0x7F`). |

---

## 3. Branch Execution, Priority & 1-Cycle Delay Slot Architecture

Because the ASIC utilizes an on-chip synchronous SRAM macro (`256x64`), memory access exhibits a 1-cycle read latency:
- **Cycle $n$:** PC presented to SRAM macro address bus.
- **Cycle $n+1$:** Microcode word $W_n$ available at SRAM output registers; instruction executes. Branch condition is evaluated at the end of cycle $n+1$.
- **Cycle $n+2$ (Delay Slot):** Instruction $W_{n+1}$ (the sequential instruction following the branch) **always executes**.
- **Cycle $n+3$:** Microcode word at branch target address $W_{\text{target}}$ executes.

### Delay Slot Execution Rules:
0. **Relative Offset Reference:** `BRANCH_TARGET` is measured from the address of the branch word itself (not from the delay-slot address). The compiler and RTL share this definition.
1. **Branch in Delay Slot Strictly Forbidden:** Placing any branch, jump, trap, or loop-branch instruction within a delay slot generates undefined hardware behavior and is flagged as a fatal compile-time error by `proto-c` ([SBB-09.md](SBB-09.md)).
2. **Execution Priority Rule:** If `LOOP_CTRL = 10` (Decrement & Branch) is asserted in the same word as `NEXT_ADDR_SEL`, the **loop branch takes strict precedence** as long as the counter is non-zero.
3. **Hardware Exception Traps:** A rising edge on a hardware exception (e.g. stuff error) redirects to `CSR_TRAP_VECTOR` and discards the already-fetched next word (one-cycle bubble, no delay slot); traps are masked while `trapped` is set and re-enabled by writing `1` to `CSR_IRQ_STATUS[3]`. A trap is taken even while stalled in `PACE_WAIT`. The explicit `NEXT_ADDR_SEL = 100` trap keeps delay-slot semantics.
4. **Loop Counter Loading Semantics:** `LOOP_LOAD imm = N` executes the loop body $N + 1$ times (decrementing until counter reaches 0). The compiler and microcode programs must load $N - 1$ to execute exactly $N$ iterations.

---

## 4. Worked Microcode Example: Autonomous Full-Duplex UART

In this architecture, the TX serializer is clocked **autonomously by Timer 0** (`CSR_TX_SHIFTER_CTRL = 01`), and the RX deserializer is clocked **autonomously by Timer 1** (`CSR_RX_SHIFTER_CTRL = 10`) at mid-bit following start-edge detection. The compiler packs Start (0) + 8 Data Bits + Stop (1) into a 10-bit word in the TX FIFO. Microcode only manages FIFO handshakes and status monitoring:

```asm
; ==============================================================================
; CSR Initialization (Loaded at startup via host bus):
; CSR_TIMER0_RELOAD_LO/HI = 434 (50 MHz / 115,200 baud bit period)
; CSR_TIMER0_FRAC = 7 (Fractional step for exact 115,200 baud)
; CSR_TX_SHIFTER_CTRL = Clock: Timer 0 (01), Dir: LSB-first (0)
; CSR_TX_FRAME_LEN = 10 (1 Start + 8 Data + 1 Stop)
; CSR_RX_SHIFTER_CTRL = Clock: Timer 1 (10), Auto-Arm on Falling Edge (1), Auto-Push OFF (0) -- manual push shown below; with Auto-Push ON steps 4 and 6 disappear
; CSR_RX_SHIFTER_CTRL[5] = 1 (framing check: bit 10 must be 1, else RX_FRAMING_ERR)
; CSR_RX_FRAME_LEN = 10 (10-bit RX frame)
; CSR_CH0_OUT_SRC = 001 (TX Serializer drives TX pin directly)
; CSR_CH0_OE_SRC  = 10  (Active while transmitting)
; CSR_IO_CROSSBAR_CH0 = uio[1] (TX Pin), CSR_DESER_IN_PIN = uio[0] (RX Pin)
; ==============================================================================

; --- STEP 1: Poll TX FIFO until host streams a frame ---
0x00: COND_CODE=TX_FIFO_EMPTY, NEXT_ADDR_SEL=BRANCH_REL, BRANCH_TARGET=0x00 ; Poll TX
0x01: NOP ; Delay slot (no branches allowed)

; --- STEP 2: Pop 10-bit frame from TX FIFO and load into TX Serializer ---
0x02: TX_FIFO_POP=1, SHIFT_LOAD=1, TIMER_SEL=0, TIMER_MODE=AUTO_RELOAD, TIMER_START=1 ; LOAD captures head, then POP advances
0x03: NOP ; Delay slot

; --- STEP 3: Autonomous shifting active; wait while TX serializer is busy ---
; TX Serializer shifts autonomously on Timer 0 strobes (10 bits = 4,340 clock cycles).
; Microcode spins in a 2-cycle loop evaluating TX_FRAME_BUSY:
0x04: COND_CODE=TX_FRAME_BUSY, NEXT_ADDR_SEL=BRANCH_REL, BRANCH_TARGET=0x04 ; Wait while busy
0x05: NOP ; Delay slot: hardware shifts autonomously in background

; --- STEP 4: Check if an incoming RX frame completed concurrently ---
; RX_FRAME_DONE is a STICKY flag (set by hardware, cleared by RX_FIFO_PUSH), so a frame that
; completed anywhere during the ~4,340-cycle TX wait is still visible here. A second frame
; arriving before the push sets RX_OVERRUN (CSR_DMA_STATUS[6]) rather than overwriting.
0x06: COND_CODE=RX_FRAME_DONE, NEXT_ADDR_SEL=BRANCH_REL, BRANCH_TARGET=+4 ; 0x06+4 = 0x0A if RX word pending
0x07: NOP ; Delay slot

; --- STEP 5: No RX frame ready yet; assert TX IRQ and loop to fetch next frame ---
0x08: IRQ_ASSERT=1, NEXT_ADDR_SEL=BRANCH_ABS, IMM=0x00, IMM_DEST=BRANCH_ABS ; Loop back to 0x00
0x09: NOP ; Delay slot

; --- STEP 6 (Target of 0x06 taken): Push received word into RX FIFO, then loop ---
0x0A: RX_FIFO_PUSH=1, RX_SRC_SEL=0 ; Push holding word to RX FIFO, clears RX_FRAME_DONE
0x0B: NEXT_ADDR_SEL=BRANCH_ABS, IMM=0x08, IMM_DEST=BRANCH_ABS ; Jump to 0x08 to finish TX handling
0x0C: NOP ; Delay slot
```
