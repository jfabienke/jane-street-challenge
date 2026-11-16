# SBB-09: Rust DSL Compiler & Code Generator Architecture

> **Document Status:** Technical Architecture Baseline (Release 2.4 — Frozen Baseline)  
> **Assigned Scope:** Software Toolchain, Optimizing Compiler & Code Generator  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-03.md](SBB-03.md), [SBB-04.md](SBB-04.md), [SBB-05.md](SBB-05.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md)  
> **Architectural Inspirations:** **P4-16** (Parser FSM, match-action filtering), **LLVM** (DFA resource packetizer, TableGen declarative ISA), **MLIR** (Progressive dialect lowering), **Rustc** (Affine typestate checking, rich `miette` diagnostics).  

---

## 1. Executive Summary & Architectural Role

`SBB-09` defines the internal architecture of the `proto-c` compiler toolchain. It compiles high-level, declarative protocol specifications into:
1. **64-Bit Horizontal Microcode Binaries:** Packaged for on-chip single-port $256 \times 64$ SRAM execution in silicon ([SBB-08](SBB-08.md)).
2. **Static CSR Initialization Tables:** 128-entry byte-addressed register maps (`0x00`–`0x7F`) configured by the companion MCU bootloader before core release ([SBB-07](SBB-07.md)).
3. **Embassy Companion MCU Crates:** Emitting `#[repr(C)]` zero-copy packet codecs and asynchronous DMA flow-control handlers for the RP2040/RP2350 DPU.
4. **Automated Verification Fixtures:** Emitting cycle-accurate JSON golden test vectors, SystemVerilog testbenches, and Cocotb test suites.

---

## 2. Progressive Lowering Pipeline

To preserve domain-specific semantic intent, `proto-c` lowers protocol specifications through three distinct intermediate representations:

```
[Declarative Protocol DSL Source (.proto / .ml)]
               │
               ▼ (Logos Lexer + Chumsky Parser)
[AST with Spans] ────> [Miette Diagnostics: Precise Source Spans & Hints]
               │
               ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│ 1. ProtocolDialect (High-Level Semantic Representation)                     │
│    - P4-style packet parser FSM (`extract`, `select`, `transition`).        │
│    - Match-action line-rate filtering (e.g. 16-bit HFT symbol hash match).  │
│    - Shifting strategy selection: Dual Autonomous Shifters vs. Paced.       │
│    - Typestate safety pass: statically prevents bus contention & empty load.│
└─────────────────────────────────────────────────────────────────────────────┘
               │
               ▼ (Timing Solver & Additive Fractional-N Accumulator Calculation)
┌─────────────────────────────────────────────────────────────────────────────┐
│ 2. TimedCFGDialect (Mid-Level Temporal Control Flow)                        │
│    - Basic blocks weighted with cycle-accurate delay bounds.                │
│    - Additive Fractional-N parameter synthesis ($N + F/256$).               │
│    - Dead-State Elimination (DSE) & unreachable transition pruning.         │
└─────────────────────────────────────────────────────────────────────────────┘
               │
               ▼ (VLIW Instruction Bundler & Delay Slot Scheduler)
┌─────────────────────────────────────────────────────────────────────────────┐
│ 3. VLIWMicrocodeDialect (Machine-Level Horizontal ISA Representation)       │
│    - Horizontal VLIW instruction bundling across 7 parallel engine-lets.    │
│    - DFA resource tracker: enforces engine-let exclusivity per cycle.       │
│    - Branch Delay Slot Scheduler: fills 1-cycle delay slots productively.   │
│    - Delay Slot Safety Check: strictly forbids branches inside delay slots. │
│    - Immediate Allocator: maps literals into IMM[7:0] and IMM_DEST[1:0].    │
│    - CSR Static Allocator: generates 128-byte bootloader initialization map.│
└─────────────────────────────────────────────────────────────────────────────┘
               │
       ┌───────┴─────────────────────────────┬─────────────────────────────┐
       ▼                                     ▼                             ▼
[Target A: ASIC Silicon]              [Target B: Embassy Crate]     [Target C: Test Oracles]
- 64-bit `.bin` & `.hex` images       - `#[repr(C)]` Packet Codecs  - Cycle-accurate JSON vectors
- Verilog `$readmemh` fixtures        - Async DPU DMA Handlers      - Cocotb simulation suites
```

---

## 3. Core Compiler Subsystems

### 3.1 Timing Solver & Additive Fractional-N Synthesis
Given the target reference clock $f_{\text{clk}}$ (e.g. 48.0 MHz for USB, 40.0/60.0 MHz for 10BASE-T, 50.0 MHz for CAN-FD) and desired baud rate $B$:
1. The compiler calculates the integer reload $N$ and 8-bit fractional step $F$:
   $$N = \left\lfloor \frac{f_{\text{clk}}}{B} \right\rfloor$$
   $$F = \text{round}\left( 256 \times \left( \frac{f_{\text{clk}}}{B} - N \right) \right)$$
2. **Integer Division ($F = 0$):** Exactly divisible rates require no phase stretching:
   `CSR_TIMER0_RELOAD_LO/HI = N`, `CSR_TIMER0_FRAC = 0`.
3. **Fractional Division ($F > 0$):** For non-integer baud rates, `SBB-05` supplements the 16-bit integer down-counter with the 8-bit accumulator:
   $$\text{Average Bit Period } T = N + \frac{F}{256} \text{ clock cycles}$$
   $$\text{Synthesized Baud Rate } f_{\text{baud}} = \frac{f_{\text{clk}}}{N + F/256}$$
   - On every Timer 0 expiration, accumulator adds $F$. On overflow ($\ge 256$), the down-counter reload value is incremented by $+1$ cycle ($N + 1$).
   - Phase jitter is strictly bounded to $\pm 1$ clock cycle ($1/N$ relative error), with zero cumulative drift over arbitrary transmission lengths.

| Target Protocol | $f_{\text{clk}}$ | Baud Rate $B$ | Integer $N$ | Fractional $F$ | Residual Error | Jitter Bound |
|---|---|---|---|---|---|---|
| **UART 115,200** | 50.0 MHz | 115,200 baud | 434 | 7 | $+0.003\%$ | $\pm 1$ cycle ($0.23\%$) |
| **UART 9,600** | 50.0 MHz | 9,600 baud | 5208 | 85 | $+0.0007\%$ | $\pm 1$ cycle ($0.019\%$) |
| **USB Low-Speed** | 48.0 MHz | 1.500 Mbit/s | 32 | 0 | $0.0000\%$ | 0 (Integer exact) |
| **USB Full-Speed**| 48.0 MHz | 12.00 Mbit/s | 4 | 0 | $0.0000\%$ | 0 (Integer exact) |
| **10BASE-T Half-Bit** | 60.0 MHz | 20.0 MHz edges | 3 | 0 | $0.0000\%$ | 0 (Integer exact) |
| **CAN-FD Data** | 50.0 MHz | 5.00 Mbit/s | 10 | 0 | $0.0000\%$ | 0 (Integer exact) |
| **CAN-FD Nom.** | 50.0 MHz | 500 kbit/s | 100 | 0 | $0.0000\%$ | 0 (Integer exact) |

---

### 3.2 Shifting Strategy Selection: Dual Autonomous vs. Microcode-Paced
To enable true full-duplex operation, `proto-c` partitions serialization into two decoupled paths:

1. **Autonomous Dual Hardware Shifting:**
   - **TX Serializer:** Clocked autonomously by Timer 0 (`CSR_TX_SHIFTER_CTRL = 01`) or external pin clock (`11`). Shifter executes $N$ bits (`CSR_TX_FRAME_LEN`) while microcode monitors `TX_FRAME_BUSY`.
   - **RX Deserializer:** Clocked autonomously by Timer 1 (`CSR_RX_SHIFTER_CTRL = 10`) or external pin clock (`11`). When armed, the hardware start-edge detector automatically triggers Timer 1 with an initial half-bit delay $T_{1/2} = \lfloor N/2 \rfloor$, sampling all incoming data bits at mid-bit with zero phase dependence on the TX clock.
   - Microcode is completely unblocked during frame shifting, only handling FIFO transfers and frame status monitoring.
2. **Microcode-Paced Bit-Banging (`PACE_WAIT`):**
   - Emitted for protocols requiring cycle-exact bit-level mutation (e.g. 20 ns glitch pulse injection, 1-Wire open-drain handshakes, or JTAG state-walking).
   - The sequencer gates instruction dispatch using `PACE_WAIT = 1`, halting the PC until Timer 0 or Timer 1 expires.

---

### 3.3 Branch Delay Slot Scheduler & Safety Enforcement
Because synchronous SRAM requires a 1-cycle access latency, `SBB-03` executes a 1-cycle branch delay slot on all control transfer instructions (`BRANCH_ABS`, `BRANCH_REL`, `TRAP`, and loop branches). The instruction immediately following a branch is **always executed**.

The `VLIWMicrocodeDialect` scheduler performs an automated delay-slot filling pass:
1. **Candidate Selection:** Scans candidate instructions within the preceding basic block that do not have data hazards with the branch condition.
2. **Productive Relocation:** Safe operations (such as `TIMER_START`, `SHIFT_LOAD`, FIFO push/pop, pin drive updates, or CSR strobes) are relocated into the delay slot.
3. **Execution Priority Adherence:** In `SBB-03`, `LOOP_CTRL` takes absolute precedence over `NEXT_ADDR_SEL`. The compiler ensures no conflicting branch instructions are placed in the delay slot of an active hardware loop.
4. **Strict Ban on Delay Slot Branches:** Placing any branch, jump, trap, or loop-branch instruction within a delay slot generates a fatal compile-time error.
5. **Zero-Overhead NOP Insertion:** If no productive, independent operation is available, an explicit 64-bit `NOP` (all zeros) is emitted.

---

### 3.4 DFA-Based VLIW Packetizer
A Deterministic Finite Automaton (DFA) models hardware resource availability across all seven engine-lets to pack parallel operations into a single 64-bit microcode word ([SBB-08](SBB-08.md)):
- **Exclusivity Enforcement:** Enforces single-use rules per cycle:
  - $\le 1$ Shift register command (`SHIFT_LOAD`, `SHIFT_EN`).
  - $\le 1$ Sequencer control transfer (`NEXT_ADDR_SEL`, `LOOP_CTRL`).
  - $\le 1$ Pin direction and drive update (`PIN_OE_EN`, `PIN_OUT_VAL`).
  - $\le 1$ Timer action (`TIMER_START`, `PACE_WAIT`).
  - $\le 1$ FIFO push or pop (`TX_FIFO_POP`, `RX_FIFO_PUSH`).
  - $\le 1$ CSR strobe (`CSR_STROBE`).
  - $\le 1$ Immediate literal operand (`IMM[7:0]`, `IMM_DEST[1:0]`).
- **Greedy Bundling:** Greedily merges non-conflicting statements from the `TimedCFGDialect` into a single 64-bit microcode word, saturating hardware parallelism and minimizing microcode footprint within the 256-word SRAM budget.

---

### 3.5 Immediate Operand & CSR Static Allocator
The compiler handles runtime literals and static hardware configurations through two distinct pathways:

1. **Microcode Immediate Channel (`IMM[7:0]` & `IMM_DEST[1:0]`):**
   - Bits `[63:56]` carry an 8-bit literal operand.
   - Bits `[55:54]` dynamically steer the literal to the appropriate internal destination (strictly adhering to [SBB-08](SBB-08.md)):
     - `00`: `LOOP_COUNT` (Hardware loop counter reload value, $1\dots 256$).
     - `01`: `TIMER0_RELOAD` (Timer 0 reload value low byte).
     - `10`: `BRANCH_ABS` (Absolute jump target PC, `0x00`–`0xFF`).
     - `11`: `CSR_DATA` (Paired with `CSR_STROBE` [bit 7] and `CSR_ADDR[6:0]` [bits 6:0] across the 128-byte CSR space).
2. **Static CSR Initialization Generator:**
   - Static parameters (pin crossbar mappings `CSR_CHx_OUT_SRC` and `CSR_CHx_OE_SRC`, bit-stuff thresholds, CRC polynomials and seeds, glitch widths, and synchronizer depths) are extracted during lowering.
   - Generates a flat 128-entry configuration table (`csr_init_table[128]`).
   - The companion MCU bootloader streams this table over the host bus while holding `CSR_CORE_CTRL.run = 0`, completing hardware initialization before the ASIC microcode core begins execution.

---

## 4. Formal Verification & Typestate Safety (Tier 2)

`proto-c` incorporates an affine typestate system in Rust that statically enforces hardware physical safety at compile time:

```rust
// Typestate pattern preventing bus contention and invalid transitions at compile time
pub struct BusInput;
pub struct BusOutputActive;

pub struct PinChannel<Mode> {
    channel_id: u8,
    _marker: PhantomData<Mode>,
}

impl PinChannel<BusInput> {
    pub fn drive_output(self, level: LogicLevel) -> PinChannel<BusOutputActive> {
        // Emits a drive command ({PIN_OE_EN, PIN_OUT_VAL} = 1x) for the channel; the pin latch holds it
        PinChannel { channel_id: self.channel_id, _marker: PhantomData }
    }
}

impl PinChannel<BusOutputActive> {
    pub fn release_to_input(self) -> PinChannel<BusInput> {
        // Emits a release command ({PIN_OE_EN, PIN_OUT_VAL} = 01, high-Z)
        PinChannel { channel_id: self.channel_id, _marker: PhantomData }
    }
}

// Compile-time check preventing simultaneous drive conflicts across channels
pub fn verify_pin_allocation(pins: &[PinChannel<BusOutputActive>]) {
    // Statically verified by rustc borrow checker & typestate rules
}
```

### Static Compiler Checks:
1. **Drive Contention Prevention:** Emitting an active output drive (`PIN_OE_EN = 1`) on a pin mapped to an external clock or active input causes a static compile-time error.
2. **FIFO Hazard Prevention:** Pushing to an unvalidated RX FIFO or popping an empty TX FIFO without a guard condition generates a compile-time warning or automated guard insertion.
3. **Delay Slot Branch Ban:** Placing any branch instruction inside the delay slot of another branch is detected as a fatal compile-time error.
