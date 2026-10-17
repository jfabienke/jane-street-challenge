# Foundations Plan: Design Changes Before the Compiler

Status: **plan, not started.** Decisions D1-D6 (§4) are pending. Nothing here changes RTL until D1 is approved.
Date: 2026-10-08. Deadline: **January 18, 2027** (14 weeks from Monday October 12). Shuttle: March 2027 ([JANE_STREET_CHALLENGE.md](../../JANE_STREET_CHALLENGE.md)).
Sources: [claude/DESIGN_PRINCIPLES.md](../../claude/DESIGN_PRINCIPLES.md) (placement by deadline, one frame-stream contract), [claude/DESIGN_ASSESSMENT.md](../../claude/DESIGN_ASSESSMENT.md) (brief alignment, CAN rebuild, elegance).
Followed by: [OCAML-DSL.md](OCAML-DSL.md) revision 5 (the compiler, phase C).

Decision taken (2026-10-08): the design changes from the two documents above are made **before** the compiler is started.

> **RTL freeze.** Phase F changes RTL. That lifts the "no `rtl/` changes after the tenth harden" rule for **one batched RTL window** ending in an eleventh harden (F7). Pending decision D1.

## 1. Shape

```mermaid
flowchart LR
  F0["F0 Decisions"] --> F1["F1 Host latency"]
  F0 --> F2["F2 Principle 1 + HW audit"]
  F0 --> F3["F3 One ISA/CSR source"]
  F1 --> F4["F4 Layer 1 frame stream"]
  F3 --> F4
  F2 --> F5["F5 ISA + generic primitives"]
  F3 --> F5
  F5 --> F6["F6 CAN rebuild"]
  F4 --> G1{"G1 Foundations frozen"}
  F6 --> G1
  G1 --> F7["F7 RTL freeze + 11th harden"]
  G1 --> C1["C1-C6 Compiler"]
  C1 --> C7{"C7 Go/no-go"}
  F7 --> S["Submission"]
  C7 --> S
```

The compiler starts at **G1**: when the ISA, the CSR map and the layer-1 contract are frozen and the regression is green. The harden (F7) then runs in parallel with the first compiler steps, because the compiler targets the frozen interfaces, not the GDS.

## 2. Steps

| Step | Content | Exit criterion | Touches RTL |
|---|---|---|---|
| **F0** | Decisions (§4). Apply the two pending microcode fixes: 10BASE-T prescaler switching (`Claude outputs/eth_10baset_prescaler.patch`, with the link-pulse-after-frame and 16 ms bench patches) and SMBus `crc_reset` on entry with a slave-model reset | decisions recorded; `tb_eth_10baset` shows a 16 ms link-pulse interval (`tb_eth_10baset_16ms`); `tb_smbus` Step 6 fails a flipped PEC | **done** (no RTL) |
| **F1** | Measure worst-case host latency: IRQ to completed CSR write, and sustained FIFO word rate under DMA. Tang Nano 20K uses an on-board BL616 MCU over SPI shim; measure the BL616 first as a baseline only (it goes through the SPI shim, a different path from the RP2040's PIO, so its figure is not a bound on the RP2040's latency in either direction), while bringing up wiring to a Raspberry Pi Pico (or TT carrier) for true RP2040 host-latency & PIO DMA rates | numbers in SBB-07 with method and spread; the host row of principle 1 filled in | **done** (no RTL) |
| **F2** | Draft an ADD section adopting principle 1 (rules A-C, review test). Audit every hardware block with the review test: CAN engine, IrDA 3/16, USB SE0, `sbb01_hft_filter.sv`, glitch generator, timestamp, sync detector. Generalise the compiler's `activity` into a generic **event latch** (sticky flag set by selected edge/strobe, cleared by microcode/CSR) serving 10BASE-T RD, single-cycle timer strobes, UART/CAN start edges, and re-armable glitch triggering (fixing `clear_glitch_trig` tied to `1'b0` at `rtl/proto_core.sv:421`) | one table: each block **keep / generalise / remove**, with its two users or the reason it goes | **done** (no RTL) |
| **F3** | One machine-readable ISA/CSR description that generates `rtl/include/proto_pkg.sv`, `tinytapeout/src/proto_pkg.sv`, `compiler/proto-asm/src/isa.rs`, `firmware/host-bus/src/csr.rs` (replacing `scripts/gen_csr.py`), Python demo scripts constant tables, and doc tables (OCaml types added in C1) | generated `proto_pkg.sv` and `csr.rs` equivalent to today's; every example `.hex` byte-identical; all benches pass | **done** (generated file only) |
| **F4** | **Layer 1, the frame-stream contract.** (a) SBB-07 section: tagged RX status word (last-word bit count, CRC and error flags, timestamp low bits), event-code CSR, configuration, stated guarantees from F1. (b) TLA first: extend `SBB07RxStream` so `InOrderRx` covers status words. (c) RTL: 33rd status bit per RX FIFO entry (4 flops), read-path tags `10`/`11` for status nibbles (today only `00`/`01` are used; no pin change). To avoid ISA encoding conflicts with 1-bit `RX_SRC_SEL`, add a write-only **push status word CSR** (`CSR_PUSH_RX_STATUS`, proposed address 0x1F, free again now that `CSR_RX_LAST_BITS` is dropped; assigned in the F3 description): writing it via `csr_write` packs user status flags with hardware metadata into the tagged status word and pushes it into the RX FIFO. Event-code CSR; two-direction DREQ only if F1 shows the CSR switch is too slow. (d) The fixed, verified PIO transport program (`ParallelHostBus`), parameterised by beat timing and clock divider only. (e) Generic layer-1 driver and `MockHostBus` support in `firmware/host-bus` | TLA model passes with status words and the RTL replay still matches; new bench: several frames queued in the 4-word FIFO are separated correctly; FPGA + Pico bench moves CSR, SRAM and FIFO words through the PIO program | **done** |
| **F5** | **ISA 2.5 and generic primitives**, per D2 and F2: (1) `wait until condition` (using spare `NEXT_ADDR_SEL` code, evaluating condition every cycle without branch delay overhead); (2) load loop counter from received field (e.g. `LOOP_CTRL = 11`); (3) internal signals on `CSR_COND_PIN_SEL` values 8-15; (4) generic edge-resync bit timer (SBB-05); (5) bit-monitor modes (SBB-04); (6) generic event latch from F2. All ISA edits go through F3 | each new primitive has two named users and a bench each; loop rewrite test: rewrite unrolled `i2c_eeprom` into a loop using manual shift step + serializer pin source to measure size reduction before F6. The result feeds D2 and the start of F6: if the loop rewrite does not shrink `i2c_eeprom` substantially, revisit D2 before investing in the CAN rebuild | **done** |
| **F6** | CAN rebuilt from primitives (DESIGN_ASSESSMENT §3.8): receive in microcode first and measure its size, then transmit, fault confinement in firmware on layer 1, then delete the frame engine | `tb_proto_core` Tests 15-19 pass with microcode + firmware; the SBB-02 §1.7 "removing X fails the test" cases rerun as the mutation suite; engine removed | **done** |
| **G1** | Foundations frozen | ISA, CSR map and layer 1 frozen; all regression benches pass; formal checks rerun and passing: SBB-02 bounded model checks (depth 40, about 25 minutes per harness; the run logs are kept with the results) and TLA+ trace replay across SBB-02, SBB-06, SBB-07; SBB-02/05/06/07/08 updated | — |
| **F7** | RTL freeze, eleventh harden, FPGA floor check, gate-level cocotb suite | 0 DRC / LVS / antenna, positive slow-corner slack, FPGA ≥ 90 MHz over three seeds, post-harden gate-level cocotb passes | freeze |

Notes:
- The layer-1 status word replaces the proposed `CSR_RX_LAST_BITS` in [10BASE-T.md](10BASE-T.md) §3.2: 10BASE-T RX item 2 is built on layer 1 via `CSR_PUSH_RX_STATUS`, not as its own CSR or microcode push source.
- 10BASE-T items 1 (inverted output) and 2 (frame end) fit the same RTL window if they are wanted in silicon (D5).
- The PIO transport is **not generated by the compiler**: it is one hand-written program, verified once in F4. The compiler derives only its timing parameters and runs the F2 beat check (Th + Tl ≥ 7 + D).

## 3. Principle-to-step map

| Source item | Step |
|---|---|
| Principle 1, rules A-C and review test | F2 (ADD section), C1 (deadline check) |
| Principle 1, host latency as a contract | F1, then C1/C5 |
| Principle 1, hardware audit | F2, then F5/F6 |
| Principle 2, layer 1 | F4, then C5 |
| Principle 2, fixed PIO transport | F4 (d) |
| Assessment §3, CAN from engine-lets | F5, F6 |
| Assessment §5.3.2, one ISA/CSR source | F3 |
| Assessment §6, pending 10BASE-T and SMBus fixes | F0 |

## 4. Decisions needed (F0)

| # | Decision | Options | Recommendation | State |
|---|---|---|---|---|
| D1 | Lift the RTL freeze for one batched window ending in an eleventh harden | yes / no | yes; without it F4-F6 cannot happen | **decided: yes** (batched RTL window for F4–F6, freeze at F7) |
| D2 | ISA scope | (a) full redesign merged with CAN, about 5 weeks; (b) "ISA 2.5": `wait until condition` (spare `NEXT_ADDR_SEL`), load loop counter from received field (`LOOP_CTRL = 11`), and `CSR_COND_PIN_SEL` internal signals (8-15); (c) none | **(b)**: (a) leaves about 3 weeks for the compiler | **decided: (b) ISA 2.5** |
| D3 | CAN rebuild in this window | yes / defer | yes, if F2 confirms; it is the strongest answer to the brief's "programmable, not fixed-function" | **decided: yes**, subject to F2 audit and F5 `i2c_eeprom` loop rewrite compaction check |
| D4 | Two-direction DREQ | add / keep the CSR switch | decide after F1 | **decide after F1** (needs host latency and DMA word rate data) |
| D5 | 10BASE-T scope for submission | transmit-only, clearly stated / add RX (items 1-2 in the RTL window) | add item 2 only if layer 1 lands on time | **conditional on F4**: TX base done; add RX item 2 only if layer 1 lands on schedule |
| D6 | ISA/CSR description format | TOML / JSON / OCaml data | a language-neutral file (TOML), so SV, Rust and OCaml all generate from it | **decided: TOML** |

## 5. Schedule (rough; not based on measured velocity)

| Weeks | Dates | Work |
|---|---|---|
| 1 | Oct 12-18 | F0, F1 (BL616 baseline + Pico wiring), F3 description |
| 1-2 | Oct 12-25 | F2 audit (event latch) and ADD draft |
| 2-4 | Oct 19-Nov 8 | F4 layer 1 (TLA, `CSR_PUSH_RX_STATUS`, PIO program, driver) |
| 2-6 | Oct 19-Nov 22 | **Parallel verification track (Antigravity):** constrained-random cocotb with functional coverage; formal SVA for sequencer / FIFOs / W1C CSRs; doc wording cleanup ("Formal Depth 40"); vendor PDF replacement |
| 3-6 | Oct 26-Nov 22 | F5 primitives (ISA 2.5 + `i2c_eeprom` loop test), F6 CAN |
| 7 | Nov 23-29 | **G1** (hard date: formal BMC + TLA replay pass), start F7 eleventh harden |
| 7-12 | Nov 23-Jan 3 | Compiler C1-C6 (F7 harden runs in parallel; includes Christmas / holiday slowdown) |
| 13 | Jan 4-10 | C7 go/no-go, documents, amendments applied or discarded |
| 14 | Jan 11-18 | Submission checklist ([ROADMAP.md](../../ROADMAP.md) workstream 6), final buffer |

## 6. Risks

| Risk | Mitigation |
|---|---|
| Phase F overruns and squeezes the compiler | G1 is a hard date (end of week 7); anything not ready becomes documented future work; the CAN rebuild is cut first |
| RTL changes break the signed-off design | one batched window; every change lands with its bench; full regression and formal checks rerun before F7 |
| CAN microcode does not fit 256 words | derisked early in F5 by rewriting `i2c_eeprom` with loops and measuring code compaction; measured again in F6 (receive first); fallback keeps the engine and documents why |
| Host latency too slow for host-side fault confinement | F1 decides early on Pico/BL616; fallback is a small generic counter primitive (DESIGN_PRINCIPLES §1.4) |
| Layer 1 changes the TLA-verified host bus | model first (F4 b), then RTL, then the RTL trace replay rerun |
