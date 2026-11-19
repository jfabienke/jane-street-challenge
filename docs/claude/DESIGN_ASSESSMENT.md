# Design Assessment: Brief Alignment, CAN Redesign and Overall Elegance

> **Date:** 2026-10-08  
> **Repo state:** `f952c11`, plus uncommitted `LICENSE` (MIT), `THIRD_PARTY_NOTICES.md` and crate `license` fields, and Antigravity's in-progress 10BASE-T edits.  
> **Scope:** the whole design against [JANE_STREET_CHALLENGE.md](../project/JANE_STREET_CHALLENGE.md); a plan to rebuild the SBB-02 CAN frame engine from generic engine-lets; a review of `docs/plans/OCAML-DSL.md` (revision 3) and `docs/plans/OCAML-DSL-AMENDMENTS.md`; the overall elegance if all of it is done.  
> **Status:** Historical Oct 8, 2026 point-in-time audit — **all major gaps identified below were subsequently closed before submission** (see resolution note).

> [!NOTE]
> **Resolution Status (2026-11-19):** Every major gap flagged in this Oct 8 assessment has since been resolved: (1) the fixed-function `SBB-02` CAN controller was removed and replaced by unified `can.pasm` microcode + host `can.rs` before the Gate `G1` RTL freeze (`18493a2`), (2) the 3-layer OCaml EDSL compiler (`compiler/proto-dsl`, 15 specs, `163/163` checks) and single-source OCaml RTL AST `SBB-03` `Cyclesim` equivalence (`250/250` + `1,657/1,657` cycles) were built, (3) constrained-random verification with 100% functional coverage (`tb_proto_core_crv.sv`, `36/36` bins) and Kani `0.68.0` CBMC proofs (`5/5` harnesses, `307/307` checks) were added alongside `35/35` SV benches, (4) packet-level USB Low-Speed, USB Full-Speed (`12 Mbit/s` @ `48 MHz`), 10BASE-T + offline TLS 1.3, ARM SWD, JTAG, and PS/2 were verified with zero post-freeze RTL edits, and (5) vendor PDFs were replaced with upstream links (`cbf3a8b`). See [`README.md`](../../README.md) for current metrics.

---

## 1. Summary

The silicon side fits the brief well: a programmable microcoded core, clean hardens and timing at the slow corner. The project falls short where the brief puts its weight: verification depth (no constrained-random tests, no coverage, narrow formal) and the protocol compiler (only an assembler exists). One finding cuts against the brief's central intent: SBB-02 contains a complete fixed-function CAN controller. This was never the intent, and Section 3 plans its replacement with generic engine-lets.

If the compiler is built, the findings are fixed and CAN is rebuilt, the architecture is elegant: generic hardware for anything within a bit, microcode for anything within a field, host firmware for anything per frame, one OCaml spec per protocol, and compiler checks taken from bugs this project actually had. The implementation will still read as a careful evolution rather than a clean-sheet design, because the ISA is at capacity, some one-protocol modes remain and the toolchain spans many languages. Section 5 lists what would close that gap in the 14 weeks to the January 18, 2027 deadline.

---

## 2. Alignment with the brief

| Brief item | Status | Evidence | Gap |
|---|---|---|---|
| §2.1 Programmability, not fixed-function blocks | Core fits; one major exception | SRAM-loaded 64-bit VLIW microcode driving configurable serializer, programmable CRC, line coder, crossbar and timers. LIN, 1-Wire, DMX512, SMBus and SENT were added with no RTL change (the brief's "unforeseen protocol after fabrication" test). | SBB-02 holds a full CAN controller (ISO 11898-1 fault confinement, bus-off, overload frames): fixed-function, against the intent. Other one-protocol modes not yet audited (IrDA 3/16 pulses, USB SE0, `sbb01_hft_filter.sv`). The host bus uses all of `ui_in`/`uo_out`, so protocols get the 8 `uio` pads through four channels, while the brief says flexibility should be limited "only by its physical I/O pads". |
| §2.3 Baseline protocols (UART, SPI, I2C) | Done | Directed benches and FPGA wire demos (`scripts/demo_uart*`, `demo_spi_flash_hardware.py`, `demo_i2c_eeprom_hardware.py`) | — |
| §2.3 Low-speed USB | Line level only | NRZI, 6-ones stuffing, CRC-5/16, SE0 detection; `tests/golden_vectors/usb_golden.json` | No packet-level or enumeration test |
| §2.3 10BASE-T | Transmit in simulation | `eth_10baset.pasm` + `tb_eth_10baset.sv` (link pulses, deferral, TP_IDL, IFG, collision, jam, recovery); RX sync-word detector | RX frame end (plan item 2), TD− output (item 1), RD activity detector, 16 ms link-pulse prescaler fix, no test against a real NIC |
| §2.3 Other candidates | Partly | CAN (hardware, gate-level test, FPGA demo), 1-Wire, LIN, DMX512, SMBus, SENT, IrDA, HDLC flag hunt | JTAG/SWD have golden vectors but no bench or demo; PS/2 absent. All are cheap in microcode. |
| §3 Area, SRAM, process | Strong | 6x4 tiles; 256x64 SRAM macro as recommended; tenth harden 16,931 cells, 1,522 flops, 36.1% utilization | — |
| §3 Open source | Being fixed | MIT `LICENSE` and `THIRD_PARTY_NOTICES.md` added today (not committed) | Vendor PDFs and text extracts in `docs/references/` (AMD, NVIDIA, NXP, Raspberry Pi, TI, Tiny Tapeout) may not be redistributable; replace with links before the repo is public. Repo visibility not confirmed. |
| §4.1 Verification (the critical criterion) | Uneven | TLA+ host-bus models that found F1-F6 with a 68/68 RTL replay; `yosys sat` BMC of the stuffer, round-trip and sync detector; 24 directed regression benches; 6 gate-level cocotb tests; protocol golden vectors; Tang Nano 20K wire demos; mutation testing in reviews | No constrained-random tests and no functional coverage anywhere in the sources (both named in the brief). Formal covers only SBB-02; per-block SVA (ROADMAP item 6) not done; docs say SymbiYosys but the runner is plain `yosys sat`. The Rust cycle-accurate reference model required by ARS `REQ-VER-SIM-01` does not exist; golden vectors come from Python at protocol level. Overclaims ("proven on silicon", "Formal Depth 40") are the main reputational risk for an AI-assisted entry. |
| §4.2 Modern tooling, DSLs and compilers | Weakest area | Disciplined SystemVerilog (an accepted option); Rust `proto-asm` with delay-slot checks; `firmware/host-bus` crate with TLA-derived contracts | No protocol compiler (SBB-09 and the OCaml plan are documents); no Hardcaml anywhere |
| §4.3 P&R and timing | Strong | Ten hardens; 0 DRC, 0 LVS, 0 antenna; 9/9 prechecks; +3.03 ns slack at the slow corner at 50 MHz; FPGA 90.5-103 MHz against the 90 MHz floor | Re-harden due after the sync-detector RTL change |

The brief opens §4.1 with "as AI-assisted hardware design expands, rigorous verification becomes paramount". This project is heavily AI-built (Antigravity and Claude), so verification is where it will be judged hardest. The honest record (reviews, TLA findings, mutation kills) is the strongest answer; any claim in a document that no check supports works against it.

---

## 3. Rebuilding CAN from generic engine-lets

### 3.1 What CAN costs today

From SBB-02 §3 (generic yosys cells): frame engine ~330 cells / 30 flops, fault confinement ~240 / 37, sample point + overload + registered drive requests ~110 / 15. Together about **680 cells and 82 flops, roughly half of SBB-02's ~1,510 cells**. It also owns CSRs 0x1A-0x1D and has CAN-only hooks into the SBB-01 CRC reset, the line-coder drive override and the SBB-05 Timer 1 arming.

### 3.2 Principle: split by deadline

| Deadline | Tier | CAN examples |
|---|---|---|
| Within one bit | Generic hardware | resynchronising the bit clock, comparing sent bit with bus, stuffing, CRC |
| Within a field | Microcode | walking the frame layout, ACK slot, error and overload flags, delimiter checks |
| Per frame | Host firmware | TEC/REC, error-passive and bus-off decisions |

At 1 Mbit/s and 50 MHz a bit is 50 clocks; microcode needs about 10 instructions per bit.

### 3.3 Mapping

| CAN function today | Generic replacement | Where | Other users | New RTL |
|---|---|---|---|---|
| Resync on every recessive-to-dominant edge, programmable sample point, stale-sample drop | Edge-resync bit timer on Timer 1 (selectable edge, sample-point arming, option to ignore the node's own edges) | SBB-05 | UART and LIN start bit, SENT, USB NRZI | Generalise existing logic |
| Bit error, arbitration loss | Bit monitor with modes: arbitration (release driver when recessive meets dominant), bit error (flag any mismatch, keep driving), off | SBB-04, extending the existing latency-matched comparator | I2C multi-master, SMBus, 1-Wire, LIN | Small |
| Stuffing, stuff error | Existing stuffer | SBB-02 | USB, HDLC | None |
| CRC-15, reset at SOF | Existing CRC; microcode pulses `CRC_RESET` | SBB-01 + microcode | All | None |
| Field walking (IDE, RTR, DLC), stop destuffing after the CRC | Microcode, using the last destuffed RX bit as a condition | Microcode | Any framed protocol | Small (3.4) |
| ACK drive and check, form checks, EOF, intermission | Pin latch, `pace_wait`, pin conditions | Microcode | — | None |
| Error and overload flags, 11-recessive waits | Microcode loops | Microcode | — | None |
| TEC/REC, error passive, bus-off, recovery | Firmware updates the counters on each error or success IRQ and sets two flags that microcode reads | Embassy | — | None |

### 3.4 Generic additions needed

1. **Edge-resync bit timer** (SBB-05): the CAN resync moved out of SBB-02 and made selectable. A resync jump width can follow; today every resync is a hard one.
2. **Bit monitor modes** (SBB-04): arbitration / bit error / off, switched by microcode per field (arbitration in the ID field, off in the ACK slot, bit error elsewhere).
3. **Internal signals on the pin condition** (SBB-03): all 16 condition codes are used, but `CSR_COND_PIN_SEL` uses only 3 bits. Values 8-15 select internal signals instead of pads: the last destuffed RX bit, the monitor error flag and two host-written flags (error passive, bus-off). No ISA change.
4. **Loop count from a received field** (the DLC problem): the single 8-bit loop counter loads only an immediate.
   - Option A: the reserved `LOOP_CTRL = 11` loads the counter from a captured RX field, scaled and clamped. Also serves other length-prefixed framings, CAN-FD and the market-data filter stretch goal. Changes the frozen SBB-08.
   - Option B: a branch tree on the four DLC bits, about 30 microcode words, no ISA change.

### 3.5 Removed

The frame engine, both counters, the overload logic, CSRs 0x1A-0x1D, the CAN drive override in the line coder, and the CAN-specific CRC-reset and timer-arming paths.

### 3.6 Verification carries over

`tb_proto_core` Tests 15-19 stay as the acceptance suite with the same wire behaviour, now produced by microcode plus firmware. The roughly 25 "removing X fails the test" cases in SBB-02 §1.7 become the mutation suite for the microcode and firmware. `tests/golden_vectors/can_golden.json` stays the reference.

### 3.7 Risks

| Risk | Note |
|---|---|
| Microcode size | The whole CAN program must fit the 256-word SRAM. Not yet measured; the biggest unknown. |
| Host-side fault confinement | Firmware must update the passive and bus-off flags before the next error or frame, at least 11 bit times later (about 11 µs at 1 Mbit/s). Host interrupt latency becomes part of conformance. If that is too tight, a small generic counter engine-let is the fallback. |
| ISA change (option A) | Needs an SBB-08 amendment. |
| Hardware cycle | Re-harden; re-check the 90 MHz FPGA floor. |
| Regression in CAN | Remove the engine only after the microcode passes Tests 15-19. |

### 3.8 Order of work

1. Internal condition signals (3.4 item 3) and the generic resync (item 1); both also help LIN and SENT.
2. CAN receive in microcode with option B; measure its size.
3. Bit monitor modes (item 2) and CAN transmit in microcode.
4. Fault confinement in `firmware/host-bus`.
5. Delete the engine, re-harden, update SBB-02.

Side benefit: CAN becomes the showcase of a protocol assembled from primitives, and the CAN-FD stretch goal comes within reach (bit-rate switching is a timer reload). FD's fixed stuff bits in the CRC field may need one more stuffer mode; not checked.

---

## 4. Compiler plan review (OCAML-DSL revision 3 and its amendments)

**Matches the original recommendation:** real OCaml as an embedded DSL (not OCaml-like syntax parsed in Rust), `ppx_expect` tests, one spec producing microcode, CSR table, host code and a golden model, and the Rust `proto-asm` kept.

**Additions worth keeping:** host contracts from TLA findings F1-F3 as compiler checks; acceptance of a check only if its mutation fails it (proposed `REQ-VER-SIM-04`); a generated PIO program for the host bus, which also fills the missing `ParallelHostBus`. PIO protocol lanes and the ASIC-vs-PIO cross-check can wait: there is no PIO simulator yet.

**Main difference: what gets built first.** The original recommendation lowered directly to `.pasm` in OCaml, so the first generated `.hex` exists as soon as the OCaml side works. Revision 3 stops at a serialized `ProtocolDialect` and needs a Rust `proto-c` (timing solver, timed control flow, VLIW bundling, delay slots, PIO scheduling, Embassy generation), none of which exists. Recommendation: lower to `.pasm` for milestones M1-M3 (10BASE-T is about 60 instructions) and keep `ProtocolDialect`/`proto-c` as the M7 target. The plan records the boundary as decided, so this is John's call.

**Corrections for the documents:**

1. Do not apply the amendments yet. A3 would make the serialized dialect "the only interface" before anything shows it works. Hold until at least M2 (consistent with the document's own open point F.1).
2. Add today's evidence: Timer 0 and Timer 1 share one prescaler field (`CSR_PRESCALER_DIV`), so the spec sketch's 16 ms `hw_pulse` on Timer 1 next to a 4-clock Timer 0 is impossible as written (measured: 1.0 ms with reload 40000). The resource check must model shared CSR fields, and the timing solver must schedule prescaler switches or reject. Also the SMBus stale-CRC bug (an aborted transaction leaves the CRC register stale), which calls for an initialise-on-entry check.
3. Strobe polling: `timer_zero` is a one-cycle pulse (`sbb05_down_counter.sv`), so the rule is sound, but the phase-aliasing explanation is untested and should not be stated as established. A latched alternative exists: the glitch generator's sticky `glitch_trig` flag.
4. The TP_IDL upper bound of 550 ns has no source in the repo; cite IEEE 802.3 Clause 14 before it becomes a checker bound.
5. A4's reason ("the checks that would have caught the 10BASE-T bugs") overclaims slightly; the plan itself says bounded waits would not have caught the wedge.

**Checked and accurate:** the quoted text and line numbers in ARS, SBB-08, SBB-09 and ADD; the three non-frozen reference files exist; F1-F3 match `formal/tla/README.md`; `HostBus`, `take_irq_status`, `write_tx_fifo`, `enable_tx_flow_control` and `MockHostBus` exist in `firmware/host-bus`.

---

## 5. Overall elegance if everything is done

### 5.1 What would be elegant

- **One clear split:** generic hardware within a bit, microcode within a field, host firmware per frame. With CAN rebuilt, every hardware block is defended the same way: at least two protocols use it, and none owns it. That is the brief's "programmable, not fixed-function" intent stated as a rule.
- **One source per protocol:** a single OCaml spec yields microcode, host code and the golden trace.
- **Checks taken from real bugs:** CSRs cleared without a restore, single-cycle strobes polled from a loop, the shared prescaler, CRC state left from an aborted frame, the host-bus contracts F1-F3. Few entries will be able to say their compiler rejects the bugs their own development produced.
- **Layered verification with a closed loop:** TLA+ for the host protocol, bounded model checks for the stuffer and sync detector, benches, gate level, FPGA on the wire; golden traces from the spec; no check counts unless its mutation fails it.

### 5.2 What would remain inelegant

- **The ISA is at capacity:** all 16 condition codes used, one 8-bit loop counter with no nesting, ±32 branch offsets. The fixes in 3.4 (internal signals on `CSR_COND_PIN_SEL`, `LOOP_CTRL = 11`) are sound but are patches; a clean-sheet ISA would have had a selectable condition source from the start. The ISA is frozen and hardened, so this stays.
- **Accreted modes:** IrDA 3/16 pulses, USB SE0 handling and `sbb01_hft_filter.sv` (which looks like the same fixed-function question as CAN). Each is justifiable alone; together they make parts of the chip configurable rather than programmable. Not yet audited.
- **Workarounds the compiler hides but does not remove:** the shared-prescaler swap for 10BASE-T; the 16 host-bus pads leaving 8 for protocols (inherent to Tiny Tapeout).
- **Language sprawl:** SystemVerilog, Rust, OCaml, Python oracles, TLA+, cocotb. ISA and CSR facts live in three places (`proto_pkg.sv`, the assembler's `isa.rs`, the docs), and the Python golden generators would overlap with the OCaml model.
- **Scope against time:** revision 3 of the compiler is elegant on paper; half-built by January 18 it is less elegant than a smaller design that is complete.

### 5.3 What would make the whole elegant in the time left

1. Apply the CAN test to every hardware block: each feature serves two or more protocols, becomes a primitive, or goes.
2. Generate the SystemVerilog package, the Rust ISA table, the OCaml types and the doc tables from one ISA/CSR description.
3. Keep the compiler small and complete: OCaml straight to `.pasm` for UART, I2C (open-drain), CAN (after the redesign) and 10BASE-T, with golden traces and mutation acceptance. Leave PIO lanes and the Rust middle end as documented future work.
4. Fold the overlapping Python oracles into the OCaml model.
5. Tell the story with one picture: about ten primitives, one ISA, one spec per protocol, and checks that came from real bugs.

With these, the submission should read as unusually coherent for its size. Without the audit and the single source of truth, it reads as a capable chip that grew features.

### 5.4 Brief-driven priorities (independent of the compiler)

1. Commit the `LICENSE`; replace the vendor PDFs with links; confirm the repo is public.
2. Constrained-random cocotb tests with functional coverage against the golden vectors; mutation suites in CI.
3. Formal properties for the sequencer (delay slots, pace and trap), the FIFOs and the W1C CSRs; correct the SymbiYosys wording.
4. Make post-fabrication programmability the centrepiece, with CAN rebuilt as its proof; either finish 10BASE-T receive or scope it clearly as transmit-only.

---

## 6. Open items as of 2026-10-08

| Item | State |
|---|---|
| 10BASE-T link-pulse prescaler fix, link-pulse-after-clean-frame check, 16 ms bench | Patches in `docs/claude/outputs/` (verified in a cloud copy: 16.000 ms period); not applied |
| SMBus `tb_smbus` Step 6 (flipped PEC) | Passes with the PEC intact (stale slave state and stale CRC from Step 5); fix is a `crc_reset` step at the start of `smbus_pec.pasm` plus a slave-model reset; recorded in commit `d45c47d` |
| `tb_smbus.sv` under Verilator 5.020 | Does not compile (named-fork `disable`); also an address mismatch under Verilator only |
| BMC depth 40 for stuffer and round-trip on the current RTL | Unconfirmed (cloud runs did not finish); TIMELOG's "Formal Depth 40" is unsupported until then |
| Re-harden | Due after the sync-detector RTL change |
| `LICENSE`, `THIRD_PARTY_NOTICES.md`, crate `license` fields | Committed 2026-10-08 |
| OCaml plan and amendments | Untracked in the repo; corrections in Section 4 |
