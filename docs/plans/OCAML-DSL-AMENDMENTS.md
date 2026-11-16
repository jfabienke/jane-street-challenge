# Amendments for the OCaml Front End (`C7` Applied)

Status: **Applied at Milestone C7 (2026-11-16).** All amendments (`ARS` `A1–A10`, `SBB-09` `B1–B5`, `SBB-08` `C1`, `ADD` `D1–D4`, and non-frozen references `E`) have been applied to [`docs/architecture/ARS.md`](../architecture/ARS.md), [`docs/architecture/SBB-09.md`](../architecture/SBB-09.md), [`docs/architecture/SBB-08.md`](../architecture/SBB-08.md), [`docs/architecture/ADD.md`](../architecture/ADD.md), and [`docs/references/`](../references/), reflecting our completed two-stage compiler toolchain (`compiler/proto-dsl` in OCaml + `compiler/proto-asm` in Rust).
Source design: [OCAML-DSL.md](OCAML-DSL.md) revision 5. Preceded by [FOUNDATIONS.md](FOUNDATIONS.md).

Decisions these amendments encode:
1. An OCaml protocol specification replaces the SBB-09 front end (end state). For C1-C6 the OCaml side also lowers to `.pasm`; whether Rust `proto-c` takes over the lowering (timing solver, `TimedCFGDialect`, `VLIWMicrocodeDialect`, code generation) is decided at C7.
2. Protocols are placed on three tiers: ASIC, RP2040/RP2350 PIO, Embassy. The PIO host-bus transport is one fixed, verified program (FOUNDATIONS F4); the compiler derives only its timing. PIO protocol lanes are deferred until after C7.
3. Host contracts from the TLA+ findings and the measured host latency become compiler checks; generated host code uses the layer-1 frame-stream contract only.
4. A spec-level golden model checks wire and host behaviour.

Not in this file, on purpose:
- **ISA changes** (FOUNDATIONS F5, decision D2) and the **layer-1 frame-stream contract** (FOUNDATIONS F4, a new SBB-07 section) are foundation changes. They are made directly in SBB-07 and SBB-08 during the foundations RTL window, with their own review, before the compiler starts.
- The microcode ISA requirements (`REQ-FR-ISA-*`), the VLIW packetizer, delay-slot scheduling and the fractional-N solver (`REQ-FR-COMP-03..05`), and P4-style parsing (`REQ-FR-COMP-02`, now written in the OCaml front end) are not amended here.
- `REQ-VER-SIM-01..03` (Rust cycle-accurate reference model) are not amended, but note that the model **does not exist** today (DESIGN_ASSESSMENT §2); see A8.

### When each amendment may be applied

| Gate | Amendments | Why this gate |
|---|---|---|
| **Not before C2** (generated microcode passes the UART and I2C benches) | ARS A4, A6a, A7, A8, A9, the matching A10 rows; SBB-08 C1; ADD D3 | They hold whichever lowering is chosen at C7: OCaml front end, its checks, host contracts, golden model, PIO transport timing |
| **Only at C7, and only if `proto-c` is adopted** | ARS A1, A2, A3, A5, A6b, the matching A10 rows; SBB-09 B1-B5; ADD D1, D2, D4; references E | They describe the `ProtocolDialect` boundary, a Rust back end, PIO protocol lanes or measured ASIC-vs-PIO counts, none of which exist before C7 |
| **If the plan is dropped at C7** | none | discard this file |

A3 in particular makes the serialized dialect "the only interface" between toolchains; nothing before C7 shows that this boundary works.

Naming: amendment IDs (A = ARS, B = SBB-09, C = SBB-08, D = ADD, E = references) are separate from the compiler milestones C1-C7 in OCAML-DSL.md and the decisions D1-D6 in FOUNDATIONS.md.

---

## A. ARS.md

### A1. `DRV-04` (line 88)

Current:
> | **DRV-04** | **Modern Tooling & Ergonomics** | High-level declarative protocol modeling via an OCaml-inspired DSL compiled by a high-performance Rust toolchain with rich `miette` source diagnostics. |

Proposed:
> | **DRV-04** | **Modern Tooling & Ergonomics** | High-level declarative protocol modeling as a typed OCaml specification (embedded DSL), compiled by a Rust back end (`proto-c`) to ASIC microcode, RP2040 PIO programs and Embassy firmware from one source, with source-located diagnostics in both stages. |

Reason: the DSL is now real OCaml, not an OCaml-like syntax parsed in Rust, and it has three targets.

### A2. §5.9 heading (line 220)

Current:
> ### 5.9 SBB-09: Rust DSL Compiler & Code Generator Architecture

Proposed:
> ### 5.9 SBB-09: Protocol Compiler (OCaml Front End, Rust Back End) & Code Generator Architecture

### A3. `REQ-FR-COMP-01` (line 221)

Current:
> * **REQ-FR-COMP-01 (Progressive Dialect Lowering):** The compiler SHALL lower protocol specifications through three intermediate representations (`ProtocolDialect` $\rightarrow$ `TimedCFGDialect` $\rightarrow$ `VLIWMicrocodeDialect`), preserving domain semantics during optimization.

Proposed:
> * **REQ-FR-COMP-01 (Progressive Dialect Lowering):** The compiler SHALL lower protocol specifications through three intermediate representations (`ProtocolDialect` $\rightarrow$ `TimedCFGDialect` $\rightarrow$ `VLIWMicrocodeDialect`), preserving domain semantics during optimization. The OCaml front end SHALL produce and check the `ProtocolDialect` and serialize it in a versioned format; this serialized dialect SHALL be the only interface between the OCaml front end and the Rust back end.

Reason: makes the toolchain boundary explicit and versioned.

Gate: **C7, only if `proto-c` is adopted.** Until then the OCaml side lowers to `.pasm` directly (OCAML-DSL.md §4.1), so there is no serialized dialect to make "the only interface".

### A4. `REQ-FR-COMP-06` (line 226)

Current:
> * **REQ-FR-COMP-06 (Typestate Safety & Miette Diagnostics):** The compiler frontend SHALL use Rust affine typestates to detect bus driver contention, buffer overflows, and state non-exhaustiveness at compile time, presenting rich source-span diagnostics via `miette`.

Proposed:
> * **REQ-FR-COMP-06 (Front-End Safety Checks & Diagnostics):** The OCaml front end SHALL reject, before lowering: bus driver contention, buffer overflows, state non-exhaustiveness, timing values with mismatched units, CSR-clearing aborts without a declared restore, loop polling of single-cycle strobe conditions, conflicting requirements on a CSR field shared between resources (for example the timer prescaler shared by Timer 0 and Timer 1) unless the lowering schedules the switches between them, hardware state carried between transactions (CRC accumulator, shifter control, channel source, timer reloads) that is not initialised at transaction entry, waits without an exit or timeout, and work placed on a tier that cannot perform it. Errors SHALL point to the spec source location. The lowering stage SHALL report lowering errors (packing, delay slots, budgets) with source locations.

Reason: the front end is no longer Rust, so Rust affine types cannot be the mechanism. Standard OCaml has no affine types: single-use rules are enforced with phantom types where possible and otherwise by a checker pass. Jane Street's OCaml extensions (OxCaml) add a uniqueness mode that might express this in types; that is not verified and is not required here. The last sentence names "the lowering stage" rather than the Rust back end, because which language does the lowering is decided at C7.

Each added check is tied to the one bug it addresses (OCAML-DSL.md §3). Not every check would have caught a 10BASE-T or SMBus bug:

| Check | Bug it addresses | Would it have caught it? |
|---|---|---|
| CSR-clearing abort without restore | core wedged after a collision (`CSR_TX_SHIFTER_CTRL` not restored to `0x41`) | yes, at compile time |
| strobe polling | link pulses missed (1-clock `timer1_zero` polled from a 4-clock loop; aliasing likely, untested) | yes, at compile time |
| shared CSR field | 16 ms link-pulse interval not reachable with Timer 0 at /1 (shared prescaler) | yes, at compile time |
| initialise on entry | SMBus CRC stale after a NACK-aborted transaction | yes, at compile time |
| units | none observed; prevents ns/clock/bit-time mix-ups | n/a |
| bounded waits | hangs only | no: the wedge was a bad CSR value in a reachable state, not an unbounded wait |

### A5. `REQ-FR-COMP-07` (line 227)

Current:
> * **REQ-FR-COMP-07 (Tri-Target Code Generation):** The compiler backend SHALL emit ASIC microcode binaries (`.bin`, `.hex`, Verilog `$readmemh`), Embassy companion MCU driver crates (`#[repr(C)]` zero-copy codecs and async tasks), and cycle-accurate JSON simulation oracles.

Proposed:
> * **REQ-FR-COMP-07 (Multi-Target Code Generation):** The compiler back end SHALL emit, from one specification: ASIC microcode binaries (`.bin`, `.hex`, Verilog `$readmemh`) with the 128-entry CSR initialization table; timing parameters for the fixed RP2040/RP2350 PIO host-bus program and PIO programs for protocol lanes (REQ-FR-COMP-08); Embassy companion MCU crates (`#[repr(C)]` zero-copy codecs and async tasks) written against the SBB-07 layer-1 frame-stream contract; and cycle-accurate JSON simulation oracles.

Reason: adds the PIO target and ties generated firmware to the layer-1 contract and its TLA-checked driver instead of new transport code.

### A6. New `REQ-FR-COMP-08` (insert after line 227)

Split in two parts with different gates.

**A6a (gate: C2).** Proposed:
> * **REQ-FR-COMP-08 (Tier Placement, Deadlines & PIO Transport Timing):** A specification SHALL place each action of a protocol explicitly on the ASIC, PIO or Embassy tier and SHALL give it a deadline, explicit or derived from a timing declaration. The compiler SHALL reject a placement whose tier cannot meet the deadline: generic hardware within a clock, microcode by the lowered path length including the delay slot, host by the measured worst-case host latency (SBB-07). The SBB-07 host-bus PIO program is fixed and verified separately; the compiler SHALL derive only its beat timing and clock divider and SHALL check the divider error at the beat rate.

**A6b (gate: C7, if `proto-c` is adopted).** Sentence appended to A6a:
> The compiler SHALL also generate PIO programs for protocol lanes placed on PIO, presenting the same layer-1 frame stream as an ASIC implementation; it SHALL reject PIO placements that need CRC, line coding or bit stuffing, and SHALL budget lanes together with the fixed host-bus program (32 instruction slots per block, shared by its state machines).

Reason for the split: the transport program and its timing can be verified now on the FPGA + Pico bench (FOUNDATIONS F4). Protocol lanes and the ASIC-vs-PIO cross-check have no PIO simulator to verify them yet. A6b also needs ARS principle P3 amended, since P3 requires real-time bit timing in the ASIC; that amendment is not drafted yet.

### A7. New `REQ-FR-COMP-09` (insert after A6)

Proposed:
> * **REQ-FR-COMP-09 (Host Contract Enforcement):** Generated host code SHALL use only the SBB-07 layer-1 frame-stream operations and SHALL NOT access protocol CSRs directly. The layer-1 driver SHALL read `CSR_IRQ_STATUS` before any W1C write (TLA finding F1) and SHALL pace TX FIFO writes on `HOST_DREQ` with TX flow control enabled at initialization (F3). Beat settings for the host-bus PIO program SHALL satisfy Th + Tl ≥ 7 + D for the declared DREQ latency D (F2). The compiler SHALL compute the FIFO service margin at the declared line rate (word period against host-bus word transfer time and FIFO depth) and SHALL fail below a configurable minimum.

### A8. New `REQ-VER-SIM-04` (insert after `REQ-VER-SIM-03`, §10.1)

Proposed:
> * **REQ-VER-SIM-04 (Spec-Level Golden Model):** The OCaml front end SHALL interpret each specification into an ordered trace of wire and host events with timing bounds. Expect tests SHALL compare this trace with the RTL bench event log and with the generated Embassy code run against `MockHostBus`. A check SHALL count as verified only if it fails under its corresponding mutation (OCAML-DSL.md §9). This model works at specification level; it SHALL NOT be counted as meeting REQ-VER-SIM-01 (cycle-accurate reference model).

Reason: the spec-level model interprets the spec, not the lowered code, so it catches lowering bugs. The earlier draft said it "complements" the Rust cycle-accurate model; that model does not exist (DESIGN_ASSESSMENT §2), so REQ-VER-SIM-01 remains unmet and this requirement must not be read as covering it.

### A9. `REQ-INT-DMA-01` (line 313)

Current:
> * **REQ-INT-DMA-01 (RP2040 PIO Flow Control):** The companion RP2040 SHALL execute a dedicated PIO program that samples the dedicated `HOST_DREQ` line on `uo_out[6]` and asserts hardware DMA `DREQ` pacing signals with zero CPU overhead.

Proposed (one sentence appended):
> * **REQ-INT-DMA-01 (RP2040 PIO Flow Control):** The companion RP2040 SHALL execute a dedicated PIO program that samples the dedicated `HOST_DREQ` line on `uo_out[6]` and asserts hardware DMA `DREQ` pacing signals with zero CPU overhead. This program SHALL be the fixed, verified SBB-07 host-bus program; the protocol compiler SHALL derive only its beat timing and clock divider (REQ-FR-COMP-08, REQ-FR-COMP-09).

### A10. Traceability matrix (lines 425-426 and new rows)

Current:
> | **REQ-FR-COMP-06**| Typestate safety engine & Miette | `SBB-09` | §5.2, SBB-09 | Rust `compile_fail` test suite |
> | **REQ-FR-COMP-07**| Tri-target code generator | `SBB-09` | §5.2, SBB-09 | End-to-end multi-target generation suite |

Proposed:
> | **REQ-FR-COMP-06**| Front-end safety checks & diagnostics | `SBB-09` | §5.2, SBB-09 | OCaml negative-spec expect tests (each rejected spec with its expected error) |
> | **REQ-FR-COMP-07**| Multi-target code generator | `SBB-09` | §5.2, SBB-09 | End-to-end generation suite: `.hex` passes its bench, derived PIO timing passes the beat check, crate builds for `thumbv6m` |
> | **REQ-FR-COMP-08**| Tier placement, deadlines & PIO transport timing | `SBB-09`, MCU PIO | §5.2, SBB-09 | Deadline negative tests (action placed on a too-slow tier); FPGA + Pico host-bus bench with derived timing |
> | **REQ-FR-COMP-09**| Host contract enforcement | `SBB-09`, MCU | §5.2, §9 | Host mutation tests (raw CSR access, W1C without read, unpaced TX, beat rule) against `MockHostBus` |
> | **REQ-VER-SIM-04**| Spec-level golden model | `SBB-09` | §10.1 | `ppx_expect` suites against RTL bench logs and `MockHostBus`; mutation suite |

---

## B. SBB-09.md

### B1. Title and inspirations (lines 1 and 6)

Current:
> # SBB-09: Rust DSL Compiler & Code Generator Architecture

> > **Architectural Inspirations:** **P4-16** (Parser FSM, match-action filtering), **LLVM** (DFA resource packetizer, TableGen declarative ISA), **MLIR** (Progressive dialect lowering), **Rustc** (Affine typestate checking, rich `miette` diagnostics).

Proposed:
> # SBB-09: Protocol Compiler (OCaml Front End, Rust Back End) & Code Generator Architecture

> > **Architectural Inspirations:** **P4-16** (Parser FSM, match-action filtering), **LLVM** (DFA resource packetizer, TableGen declarative ISA), **MLIR** (Progressive dialect lowering), **OCaml embedded DSLs** (typed specifications, `ppx_expect` testing), **Rustc** (`miette` diagnostics in the back end).

### B2. §1 outputs (lines 12-16)

Current:
> `SBB-09` defines the internal architecture of the `proto-c` compiler toolchain. It compiles high-level, declarative protocol specifications into:
> 1. **64-Bit Horizontal Microcode Binaries:** ...
> 2. **Static CSR Initialization Tables:** ...
> 3. **Embassy Companion MCU Crates:** Emitting `#[repr(C)]` zero-copy packet codecs and asynchronous DMA flow-control handlers for the RP2040/RP2350 DPU.
> 4. **Automated Verification Fixtures:** ...

Proposed (items 1, 2 and 4 unchanged; item 3 changed; items 5 and 6 added; intro sentence extended):
> `SBB-09` defines the internal architecture of the `proto-c` compiler toolchain. Protocol specifications are written in OCaml; the OCaml front end checks them and produces the `ProtocolDialect`, which the Rust back end compiles into:
> 3. **Embassy Companion MCU Crates:** Emitting `#[repr(C)]` zero-copy packet codecs and asynchronous handlers for the RP2040/RP2350 DPU, written against the SBB-07 layer-1 frame-stream contract (never protocol CSRs) and obeying the host contracts in §6.
> 5. **RP2040/RP2350 PIO Output:** Beat timing and clock divider for the fixed SBB-07 host-bus program, and programs for protocol lanes placed on PIO (§5).
>
> In addition, the OCaml front end produces:
> 6. **Spec-Level Golden Model:** An ordered trace of wire and host events with timing bounds, used by expect tests against the RTL benches and `MockHostBus` (ARS REQ-VER-SIM-04).

### B3. §2 pipeline (lines 22-37 and 58-62)

Current top of the diagram:
```
[Declarative Protocol DSL Source (.proto / .ml)]
               │
               ▼ (Logos Lexer + Chumsky Parser)
[AST with Spans] ────> [Miette Diagnostics: Precise Source Spans & Hints]
               │
               ▼
┌──── 1. ProtocolDialect (High-Level Semantic Representation) ────┐
```

Proposed top of the diagram:
```
[OCaml protocol specification (embedded DSL, .ml)]
               │
               ▼ (OCaml front end: types, units, abort pairing, strobe polling,
               │   shared CSR fields, init on entry, tier legality,
               │   contention and FIFO checks; source-located errors)
┌──── 1. ProtocolDialect (High-Level Semantic Representation) ────┐
│    produced and checked in OCaml; serialized, versioned;         │
│    read by the Rust back end                                     │
│    (P4-style parser FSM, match-action, shifting strategy,        │
│     tier placement: ASIC / PIO / Embassy)                        │
└──────────────────────────────────────────────────────────────────┘
```

Current target row:
```
[Target A: ASIC Silicon]              [Target B: Embassy Crate]     [Target C: Test Oracles]
```

Proposed target row (Target D added; the PIO scheduler branches from `TimedCFGDialect`):
```
[Target A: ASIC Silicon]   [Target B: Embassy Crate]   [Target C: Test Oracles]   [Target D: PIO]
- .bin / .hex / $readmemh  - #[repr(C)] codecs         - cycle-exact JSON vectors - timing for the fixed
- CSR init table           - async handlers on the     - cocotb suites              host-bus program
                             layer-1 frame stream                                 - PIO protocol lanes
```

Stages 2 and 3 (`TimedCFGDialect`, `VLIWMicrocodeDialect`) are unchanged.

### B4. §4 typestate section (lines 150-187)

Current: "`proto-c` incorporates an affine typestate system in Rust that statically enforces hardware physical safety at compile time", followed by a Rust `PinChannel<Mode>` example and three static checks.

Proposed:
> ## 4. Static Safety Checks (Tier 2)
>
> Physical-safety checks run in two places. The OCaml front end checks the specification before lowering: drive contention, FIFO hazards, units, abort pairing, strobe polling, shared CSR fields, initialise on entry, bounded waits, tier legality and deadlines (ARS REQ-FR-COMP-06, REQ-FR-COMP-08). Pin modes are tracked with phantom types:
>
> ```ocaml
> type input and output
> type 'mode pin
> val drive   : input pin -> level -> output pin
> val release : output pin -> input pin
> ```
>
> Standard OCaml does not prevent a value from being used twice, so single use of a pin handle is enforced by the front-end checker pass, not by the type system.
>
> The Rust back end checks what only exists after lowering:
> 1. **Delay Slot Branch Ban:** a branch inside the delay slot of another branch is a fatal error.
> 2. **Packing and budgets:** engine-let exclusivity per word, the 256-word SRAM, PIO instruction and state-machine budgets.

Checks 1 (drive contention) and 2 (FIFO hazards) from the current list move to the front end; check 3 (delay-slot branch ban) stays in Rust.

### B5. New §5 and §6 (appended)

Proposed:
> ## 5. Tier Placement, Deadlines & PIO
> Each protocol action is placed explicitly on the ASIC, PIO or Embassy tier and carries a deadline; a placement whose tier cannot meet its deadline is rejected (generic hardware within a clock, microcode by its lowered path length, host by the measured worst-case latency in SBB-07). The SBB-07 host-bus program on RP2040/RP2350 hosts is fixed and verified separately; the compiler derives only its beat timing and clock divider (the BL616 host uses the SPI shim and has no PIO tier). PIO protocol lanes, for protocols that need no CRC, line coding or stuffing, present the same layer-1 frame stream as an ASIC implementation; the same wire block may be compiled for both, and the two results must meet the same golden-model bounds. Budgets and legality: ARS REQ-FR-COMP-08.
>
> ## 6. Host Contracts
> Generated host code uses only the SBB-07 layer-1 frame-stream operations, never protocol CSRs. The layer-1 driver reads `CSR_IRQ_STATUS` before W1C writes (TLA F1) and paces TX FIFO writes on `HOST_DREQ` (F3); beat settings for the host-bus program satisfy Th + Tl ≥ 7 + D (F2); the FIFO service margin is computed per protocol at the line rate. Details: ARS REQ-FR-COMP-09, [formal/tla](formal/tla/README.md).

---

## C. SBB-08.md

### C1. §1 item 1 (line 12)

Current:
> 1. **OCaml-Inspired Domain-Specific Language (DSL):** Declarative syntax for specifying protocol state machines, packet framing, and timing constraints.

Proposed:
> 1. **OCaml Protocol Specification (embedded DSL):** Typed OCaml for specifying protocol state machines, packet framing, timing constraints and tier placement (ASIC, PIO, Embassy); see [SBB-09](SBB-09.md) and [docs/plans/OCAML-DSL.md](docs/plans/OCAML-DSL.md). Items 2-4 (the ISA contract) are unchanged.

---

## D. ADD.md

### D1. §2.1 In-Scope (line 57)

Current fragment:
> ... 128-entry byte CSR map, OCaml-inspired DSL compiler in Rust, cycle-accurate reference simulator, ...

Proposed fragment:
> ... 128-entry byte CSR map, OCaml protocol-specification front end with a Rust compiler back end targeting ASIC microcode, RP2040 PIO and Embassy firmware, cycle-accurate reference simulator, ...

### D2. §2.2 goal 4 (line 64)

Current:
> 4. **Developer Experience:** Expressive OCaml-inspired DSL compiled via a modern Rust toolchain with rich `miette` source diagnostics and automated test vector generation.

Proposed:
> 4. **Developer Experience:** One typed OCaml specification per protocol, compiled by a Rust toolchain to microcode, PIO programs and Embassy firmware, with source-located diagnostics, a spec-level golden model, and automated test vector generation.

### D3. §5.1 (line 107)

Current:
> - **OCaml-Inspired DSL:** Declarative syntax for defining protocol state machines, header fields, timing annotations, and CSR register mappings.

Proposed:
> - **OCaml Protocol Specification:** Typed OCaml (embedded DSL) for defining protocol state machines, header fields, timing annotations, CSR register mappings and tier placement (ASIC, PIO, Embassy).

### D4. §7 comparison table (note added below the table; no numbers changed)

Proposed note:
> *Note: the PIO and ASIC instruction counts above are estimates. They will be replaced by counts from one specification compiled for both targets ([OCAML-DSL.md](docs/plans/OCAML-DSL.md) post-C7 step P2).*

Reason: the table should not change until measured numbers exist.

---

## E. Non-frozen references (consistency only)

These describe the old wording and can be updated alongside, without approval steps:

| File | Line | Current wording | Proposed |
|---|---|---|---|
| [ARCHITECTURE_COMPARISON_MATRIX.md](../references/ARCHITECTURE_COMPARISON_MATRIX.md) | 45 | "OCaml-subset DSL compiled via Rust to ASIC microcode + Embassy firmware" | "OCaml specification compiled via Rust to ASIC microcode, PIO programs + Embassy firmware" |
| [dpu/README.md](../references/dpu/README.md) | 37 | "SBB-08 OCaml-subset DSL: Single source of truth compiled by Rust backend into both ASIC horizontal microcode and strongly typed Embassy firmware structures." | "...compiled by the Rust back end into ASIC microcode, PIO programs and typed Embassy firmware structures." |
| [MLIR-and-Rustc-Typestate-Compilation-Spec.md](../references/compiler/MLIR-and-Rustc-Typestate-Compilation-Spec.md) | 20 | "[OCaml-Subset Protocol DSL]" | "[OCaml Protocol Specification (front end)]" |

---

## F. Open points before applying

1. **Timing (decided).** Hold until at least C2, as the reviewer advised and the gate table at the top of this file records. Applying earlier would freeze a boundary (A3) and a back end (B3) that nothing has exercised. If the plan is dropped at C7, this file is discarded and nothing needs reverting.
2. **Review history.** The frozen documents carry release numbers (SBB-08/09 "Release 2.4"). The release bump and changelog entry are not drafted here.
3. **TIMELOG.** If applied, add a TIMELOG entry naming the decision date (2026-10-08) and these amendment IDs.
