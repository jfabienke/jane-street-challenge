# MLIR Progressive Lowering & Rustc Typestate Architecture Reference

> **Document Status:** Reference Specification & Architectural Guide  
> **Primary Standards:** MLIR (Multi-Level Intermediate Representation), CIRCT Hardware Compilers, Rust Typestate Pattern  
> **Relevance to Protocol ASIC:** Informs the multi-dialect lowering pipeline (`Protocol` $\rightarrow$ `TimedCFG` $\rightarrow$ `VLIW`), static hardware hazard prevention, and rich error reporting in `SBB-09`.

---

## 1. Executive Summary

Modern domain-specific compilers avoid lowering high-level source languages directly to flat machine code in a single leap. Instead, modern compiler infrastructures—exemplified by **MLIR (Multi-Level Intermediate Representation)** and **CIRCT (Circuit IR and Compilers for Toolchains)**—lower programs through a sequence of strongly typed intermediate dialects.

Simultaneously, **Rust’s type system and the typestate pattern** provide a mechanism for encoding temporal invariants directly into types, converting runtime hardware hazards (like bus driver contention or buffer overflows) into static compile-time errors.

---

## 2. MLIR-Inspired Dialect Lowering Pipeline

```
[OCaml Protocol Specification (front end)]
            │
            ▼
 ┌─────────────────────────────────────────────────────────────┐
 │ 1. Protocol Dialect (High-Level Semantic IR)                │
 │    - States, Header Bitfields, Baud Rates, Packet Framing   │
 └─────────────────────────────────────────────────────────────┘
            │  Progressive Lowering Pass (Pacing & Timing Solver)
            ▼
 ┌─────────────────────────────────────────────────────────────┐
 │ 2. TimedCFG Dialect (Mid-Level Temporal Control Flow)       │
 │    - Basic blocks with cycle-accurate delay weights (20ns)  │
 │    - Hardware loop nodes, edge triggers, FIFO push/pop ops  │
 └─────────────────────────────────────────────────────────────┘
            │  Progressive Lowering Pass (VLIW Packetizer & DFA)
            ▼
 ┌─────────────────────────────────────────────────────────────┐
 │ 3. VLIWMicrocode Dialect (Low-Level Machine IR)             │
 │    - Concrete 64-bit microcode bundle slots                 │
 │    - SBB-01..SBB-07 bitfield assignments & physical targets │
 └─────────────────────────────────────────────────────────────┘
            │
      ┌─────┴────────────────────────┐
      ▼                              ▼
 [ASIC Microcode Binary]   [Embassy Async Rust Codec]
```

### Why Dialect Lowering Matters:
- In a monolithic compilation step, high-level protocol intent (such as "this is an I2C repeated START condition") is erased too early into pin toggles, making optimization and formal verification difficult.
- In dialect lowering, timing optimization, loop unrolling, and dead-state elimination operate on clean graphs where semantic meaning is fully intact.

---

## 3. Rustc Typestate Pattern for Static Hardware Safety (Tier 2)

In our protocol emulator, hardware resources have strict physical safety invariants:
1. **Bus Contention:** A bidirectional pin cannot be actively driven High (`PIN_OUT_VAL = 1`) if the line is currently configured for open-drain listening (`OE = 0`).
2. **Shift Without Load:** A serialization shift register cannot execute `SHIFT_EN` without prior `SHIFT_LOAD` or validated FIFO data.
3. **Queue Overflow:** An instruction cannot issue `FIFO_PUSH` without establishing that `FIFO_FULL` is false.

Using Rust's type system, the compiler tracks these invariants as static typestates:

```rust
// Typestate markers
pub struct BusIdle;
pub struct BusDrivingDominant;
pub struct BusListening;

pub struct PinDriver<State> {
    pin_id: u8,
    _marker: PhantomData<State>,
}

impl PinDriver<BusIdle> {
    pub fn drive_dominant(self) -> PinDriver<BusDrivingDominant> {
        // Generates OE=1, OUT=0 in microcode
        PinDriver { pin_id: self.pin_id, _marker: PhantomData }
    }
}

impl PinDriver<BusDrivingDominant> {
    pub fn release_recessive(self) -> PinDriver<BusListening> {
        // Generates OE=0 in microcode
        PinDriver { pin_id: self.pin_id, _marker: PhantomData }
    }
    // Prohibited at compile time: cannot configure pull-up while actively driving
}
```

If a protocol developer writes microcode that creates an illegal state transition, the Rust compiler rejects compilation during the typestate pass, producing an exact source code diagnostic before any microcode is flashed to silicon.
