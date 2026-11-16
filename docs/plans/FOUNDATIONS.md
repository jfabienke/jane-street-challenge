# Foundations Plan: Design Changes Before the Compiler

Status: **Phase F (F0–F7) and Gate G1 complete and frozen.** Decisions D1-D6 (§4) approved and executed; RTL frozen and hardened (F7 signoff complete).
Date: 2026-10-08. Deadline: **January 18, 2027** (14 weeks from Monday October 12). Shuttle: March 2027 ([JANE_STREET_CHALLENGE.md](../project/JANE_STREET_CHALLENGE.md)).
Sources: [claude/DESIGN_PRINCIPLES.md](../claude/DESIGN_PRINCIPLES.md) (placement by deadline, one frame-stream contract), [claude/DESIGN_ASSESSMENT.md](../claude/DESIGN_ASSESSMENT.md) (brief alignment, CAN rebuild, elegance).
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
| **F0** | Decisions (§4). Apply the two pending microcode fixes: 10BASE-T prescaler switching (`docs/claude/outputs/eth_10baset_prescaler.patch`, with the link-pulse-after-frame and 16 ms bench patches) and SMBus `crc_reset` on entry with a slave-model reset | decisions recorded; `tb_eth_10baset` shows a 16 ms link-pulse interval (`tb_eth_10baset_16ms`); `tb_smbus` Step 6 fails a flipped PEC | **done** (no RTL) |
| **F1** | Measure worst-case host latency: IRQ to completed CSR write, and sustained FIFO word rate under DMA. Tang Nano 20K uses an on-board BL616 MCU over SPI shim; measure the BL616 first as an empirical debug baseline (**13.06 ms** mean IRQ-to-CSR write, **64.7 words/s** sustained TX FIFO push), while documenting the analytical RP2040 PIO wire-timing bounds (**1.5–3.0 µs**, **781.25k words/s** at 8-cycle beats, vs. the ~11 µs inter-frame host deadline for CAN fault-confinement updates) and a collision-free J1/J2 Raspberry Pi Pico bring-up pin map in `SBB-07.md` §7.2–7.3 (physical Pico hardware measurement pending) | empirical BL616 numbers and analytical RP2040 bounds in SBB-07 with method, spread, and ~11 µs CAN deadline caveat; non-colliding J1/J2 pin table in SBB-07 §7.3; host row of principle 1 filled in | **done** (no RTL) |
| **F2** | Draft an ADD section adopting principle 1 (rules A-C, review test). Audit every hardware block with the review test: CAN engine, RX stream-framing gate (`sbb02_rx_decode`), IrDA 3/16, USB SE0, `sbb01_hft_filter.sv`, glitch generator, timestamp, sync detector. Generalise the compiler's `activity` into a dedicated **event latch** (`CSR_EVENT_LATCH_CTRL` at `0x4B`: independent `pin_sel[2:0]`, `edge_mode[4:3]`, `src_sel[6:5]`, and W1C `clear[7]`, decoupled from `CSR_GLITCH_TRIGGER`, `CSR_COND_PIN_SEL`, and `CSR_TIMESTAMP_CFG`) serving 10BASE-T RD carrier deferral & collision detection simultaneously with Timer 1 NLP link pulses | one table in `ADD.md` §9.2: each block **keep / generalise / remove** (including `sbb02_rx_decode` stream framing), with its two users or the reason it goes | **done** |
| **F3** | One machine-readable ISA/CSR description (`spec/isa_csr.toml` + `scripts/gen_isa_csr.py --check`) that generates `rtl/include/proto_pkg.sv`, `tinytapeout/src/proto_pkg.sv`, `compiler/proto-asm/src/isa.rs`, `firmware/host-bus/src/csr.rs`, and `scripts/proto_constants.py` (OCaml types added in C1) | `python3 scripts/gen_isa_csr.py --check` passes across all 5 generated files; every example `.hex` reassembles byte-identically from its `.pasm`; all benches pass | **done** |
| **F4** | **Layer 1, the frame-stream contract.** (a) SBB-07 section: tagged RX status word (last-word bit count, CRC and error flags, timestamp low bits), event-code CSR, configuration, stated guarantees from F1. (b) TLA first: extend `SBB07RxStream` so `InOrderRx` covers status words. (c) RTL: 33rd status bit per RX FIFO entry (4 flops), read-path tags `10`/`11` for status nibbles (today only `00`/`01` are used; no pin change). To avoid ISA encoding conflicts with 1-bit `RX_SRC_SEL`, add a write-only **push status word CSR** (`CSR_PUSH_RX_STATUS`, address `0x1F`): writing it via `csr_write` packs user status flags with hardware metadata into the tagged status word and pushes it into the RX FIFO. (d) The fixed, verified PIO transport program (`ParallelHostBus`), parameterised by beat timing and clock divider only. (e) Generic layer-1 driver and `MockHostBus` support in `firmware/host-bus` | TLA model passes with status words and the RTL replay matches; `tb_layer1_stream` separates multi-frame data + status words in the 4-word FIFO; `firmware/host-bus` unit tests pass | **done** |
| **F5** | **ISA 2.5 and generic primitives**, per D2 and F2: (1) `wait until condition` (`NEXT_ADDR_SEL = 101`, evaluating condition every cycle without branch delay overhead); (2) load loop counter from received holding register (`LOOP_CTRL = 11`, `loop_load_rx`: `rx_holding_data[7:0] & IMM`); (3) internal signals on `CSR_COND_PIN_SEL` values 8-15 (`8`=`rx_sampled_bit`, `9`=`bit_monitor_err`, `10`=`event_latch`, `11`=`host_flag0`, `12`=`host_flag1`, `13`=`timer0_running`, `14`=`timer1_running`, `15`=`sync_locked`); (4) generic edge-resync bit timer (`CSR_TIMER_RESYNC = 0x47`, SBB-05); (5) bit-monitor modes (`CSR_IO_ARB_CTRL[3:0]`, SBB-04); (6) dedicated event latch (`CSR_EVENT_LATCH_CTRL = 0x4B`, SBB-05). All ISA edits go through F3 | each new primitive has two named users and a bench each; `i2c_eeprom.pasm` loop rewrite shrinks from 198 to 81 words (59% reduction) | **done** |
| **F6** | CAN rebuilt from primitives (DESIGN_ASSESSMENT §3.8): unify RX and TX into a single complete 245-word CAN 2.0B transceiver microcode program (`compiler/proto-asm/examples/can.pasm` $\to$ `can.hex`, 245 words $\le 256$ words) whose idle loop watches for both SOF (`pin_low` on `uio[5]`) and `!tx_fifo_empty`, supports variable-length TX (`IDE`, `RTR`, `DLC 0..8, 9, 15`) via `CSR_TX_SHIFTER_CTRL[7]` (`tx_auto_fifo_chain`) and `CSR_TX_FRAME_LEN[7:6]`, checks real wired-AND peer ACK without any `uio[4]` test hook, and pairs with fault confinement in firmware (`firmware/host-bus/src/can.rs`) on layer 1; hardware CAN frame engine removed | `tb_proto_core` Tests 15-19 (including Test 18 G idle-loop RX while armed for TX and Test 18 H bit-exact TX across all 18 frame layouts) pass with the single 245-word `can.hex` microcode image; `sbb02_can_frame` removed | **done** |
| **G1** | Foundations frozen | ISA, CSR map and layer 1 frozen; all 27 regression benches compile and pass without `break`/`return` (Icarus 12 & 13 compatible); formal checks rerun and passing on the current RTL: SBB-06 FIFO/status_pending + Wolper data-level ordering & no-silent-loss scoreboard BMC at **depth 24** (and depth 40 on fast solver builds), SBB-02 bounded model checks rerun on the current RTL at **depth 24** (~67s, `SYNC_DEPTH=20`; amended from 40 because Yosys built-in MiniSAT scales exponentially on symbolic 4-bit run threshold $N \in [1..15]$ with per-cycle word chaining, while depth 24 already spans a full max-length $N=15$ run, stuff insertion, and chained-word transition in $\le 17$ cycles; depth 32 was run prior to the serializer changes), plus TLA+ trace replay across the SBB-06/SBB-07 host bus & DMA/IRQ models (68/68); SBB-01/02/03/04/05/06/07/ADD updated | **done** |
| **F7** | RTL freeze, eleventh harden, FPGA floor check (with 50.143 MHz `rPLL` system clock upgrade), gate-level cocotb suite | **ASIC:** 18,029 stdcells (1,580 DFFs, 37.29% utilization with macro), 0 routing DRC, 0 KLayout DRC, 0 LVS, 0 antenna violations, 9/9 TT prechecks passed, positive setup slack across all 3 corners at 50 MHz (**+1.204 ns** slow corner `1.08V/125°C`, **+5.446 ns** typ, **+5.880 ns** fast; 0 violations), positive hold slack (**+0.106 ns** fast, **+0.285 ns** typ, **+0.409 ns** slow; 0 violations), 6/6 post-harden gate-level cocotb tests pass. **FPGA (`GW2AR-LV18QN88C8/I7`):** system clock upgraded to **50.143 MHz** via `rPLL` ($27\text{ MHz} \times 13 / 7$), closing timing $\ge 90\text{ MHz}$ across all 3 seeds (**114.44 MHz**, **93.96 MHz**, **103.31 MHz**; avg **103.90 MHz**) | **done** (frozen) |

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
| 14 | Jan 11-18 | Submission checklist ([ROADMAP.md](../project/ROADMAP.md) workstream 6), final buffer |

## 6. Risks

| Risk | Mitigation |
|---|---|
| Phase F overruns and squeezes the compiler | G1 is a hard date (end of week 7); anything not ready becomes documented future work; the CAN rebuild is cut first |
| RTL changes break the signed-off design | one batched window; every change lands with its bench; full regression and formal checks rerun before F7 |
| CAN microcode does not fit 256 words | derisked early in F5 by rewriting `i2c_eeprom` with loops and measuring code compaction; measured again in F6 (receive first); fallback keeps the engine and documents why |
| Host latency too slow for host-side fault confinement | F1 decides early on Pico/BL616; fallback is a small generic counter primitive (DESIGN_PRINCIPLES §1.4) |
| Layer 1 changes the TLA-verified host bus | model first (F4 b), then RTL, then the RTL trace replay rerun |
