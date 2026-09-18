# SBB-09: Rust DSL Compiler & Code Generator Architecture

> **Document Status:** Technical Architecture Baseline (Release 2.1)  
> **Assigned Scope:** Software Toolchain, Optimizing Compiler & Code Generator  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [REVIEW.md](REVIEW.md)  
> **Architectural Inspirations:** **P4-16** (Parser FSM, match-action filtering), **LLVM** (DFA resource packetizer, TableGen declarative ISA), **MLIR** (Progressive dialect lowering), **Rustc** (Affine typestate checking, rich `miette` diagnostics).  

---

## 1. Executive Summary & Architectural Role

`SBB-09` defines the internal architecture of the `proto-c` compiler. It compiles high-level, declarative protocol specifications into:
1. **64-Bit Horizontal Microcode Binaries:** Packaged for on-chip SRAM macro execution in silicon ([SBB-08](SBB-08.md)).
2. **Embassy Companion MCU Crates:** Emitting `#[repr(C)]` zero-copy packet structs and asynchronous task handlers for the RP2040 control plane.
3. **Automated Verification Fixtures:** Emitting cycle-accurate JSON golden vectors and Cocotb testbenches.

---

## 2. Progressive Lowering Pipeline

To preserve domain-specific semantic intent, the compiler lowers protocols through three distinct intermediate representations:

```
[OCaml-Inspired DSL Source (.ml)]
               │
               ▼ (Logos Lexer + Chumsky Parser)
[AST with Spans] ────> [Miette Diagnostics: Precise Source Spans & Error Hints]
               │
               ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│ 1. ProtocolDialect (High-Level Semantic Representation)                     │
│    - P4-style parser FSM (`extract`, `select`, `transition`).               │
│    - P4-style match-action tables for line-rate HFT symbol filtering.       │
│    - Typestate safety pass: statically prevents bus contention & empty load.│
└─────────────────────────────────────────────────────────────────────────────┘
               │
               ▼ (Timing Solver & Fractional-N Accumulator Calculation)
┌─────────────────────────────────────────────────────────────────────────────┐
│ 2. TimedCFGDialect (Mid-Level Temporal Control Flow)                        │
│    - Basic blocks weighted with clock-cycle delay bounds.                   │
│    - Fractional-N phase accumulator step calculation for non-integer bauds. │
│    - Dead-State Elimination (DSE) & unreachable transition pruning.         │
└─────────────────────────────────────────────────────────────────────────────┘
               │
               ▼ (VLIW Instruction Bundler & Delay Slot Scheduler)
┌─────────────────────────────────────────────────────────────────────────────┐
│ 3. VLIWMicrocodeDialect (Machine-Level Horizontal ISA Representation)       │
│    - Compacts independent operations into the refactored 64-bit word format.│
│    - DFA resource tracker: ensures no engine-let is over-subscribed.        │
│    - Branch Delay Slot Scheduler: fills 1-cycle delay slots productively.   │
│    - Immediate Allocator: maps literals into IMM[7:0] and IMM_DEST.         │
└─────────────────────────────────────────────────────────────────────────────┘
               │
       ┌───────┴─────────────────────────────┬─────────────────────────────┐
       ▼                                     ▼                             ▼
[Target A: ASIC Silicon]              [Target B: Embassy Crate]     [Target C: Test Oracles]
- 64-bit `.bin` & `.hex` images       - `#[repr(C)]` Packet Codecs  - Cycle-accurate JSON vectors
- Verilog `$readmemh` fixtures        - Async DPU Task Handlers     - Cocotb simulation suites
```

---

## 3. Core Compiler Subsystems

### 3.1 Timing Solver & Fractional-N Resolution
Given target reference clock $f_{\text{clk}}$ (e.g. 48 MHz for USB, 40 MHz for 10BASE-T, 50 MHz for CAN-FD) and desired baud rate $B$:
1. If $f_{\text{clk}} / B$ is an exact integer $N$, the compiler generates an integer reload count for Timer 0 (`CSR_TIMER0_RELOAD = N`).
2. If $f_{\text{clk}} / B$ has a fractional component, the compiler calculates the 8-bit phase accumulator step:
   $$\text{CSR\_FRACTIONAL\_ACC} = \left\lfloor \frac{B \cdot 256}{f_{\text{clk}}} + 0.5 \right\rfloor$$
   Configuring `SBB-05` to emit baud strobes with bounded $\pm 1$ cycle jitter and zero cumulative drift.

### 3.2 Branch Delay Slot Scheduling
Synchronous SRAM requires a 1-cycle branch delay slot ([SBB-03](SBB-03.md)). The `VLIWMicrocodeDialect` scheduler executes a dedicated delay-slot filling pass:
- Inspects candidate instructions in the current basic block preceding the branch.
- If an instruction has no data dependencies with the branch condition (e.g. `TIMER_START`, `SHIFT_EN`, or pin drive), it is relocated into the delay slot.
- If no safe independent instruction exists, an explicit `NOP` is emitted.

### 3.3 DFA-Based VLIW Packetizer
A Deterministic Finite Automaton (DFA) models hardware resource availability across the seven engine-lets:
- Verifies slot exclusivity: SBB-01 (1 shift operation), SBB-03 (1 branch / loop action), SBB-05 (1 timer command), SBB-06 (1 FIFO push/pop), SBB-07 (1 CSR write).
- Merges non-conflicting operations into a single 64-bit microcode bundle, saturating hardware parallelism.

### 3.4 Immediate Operand & CSR Allocator
- Operands (loop counts, timer reloads, absolute addresses) are mapped into `IMM[7:0]`.
- Static configuration values (glitch lengths, synchronizer depths, stuffer thresholds, CRC polynomials, crossbar mappings) are lifted into a generated CSR initialization sequence loaded by the bootloader at startup.

---

## 4. Formal Verification & Typestate Safety (Tier 2)

```rust
// Rust typestate pattern preventing bus contention at compile time
pub struct BusInput;
pub struct BusOutputActive;

pub struct PinChannel<Mode> {
    channel_id: u8,
    _marker: PhantomData<Mode>,
}

impl PinChannel<BusInput> {
    pub fn drive_output(self, level: LogicLevel) -> PinChannel<BusOutputActive> {
        // Generates PIN_OE_EN = 1 in microcode bundle
        PinChannel { channel_id: self.channel_id, _marker: PhantomData }
    }
}
```
*(Any attempt to emit conflicting drive modes on the same pin fails compilation statically via rustc typestates).*
