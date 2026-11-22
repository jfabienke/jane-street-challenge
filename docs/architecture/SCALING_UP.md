# Scaling Up the Architecture

> **Scope:** Architectural roadmap from the frozen Gate G1 Tiny Tapeout ASIC (`tt_um_jfabienke_proto_emu`, IHP 130nm SG13CMOS5L) to production trading, networking, and board-management ASICs.  
> **Companion Documents:** [`ADD.md`](ADD.md), [`ARS.md`](ARS.md).

---

## 1. Baseline: What the Tiny Tapeout Prototype Proves

The Tiny Tapeout submission validates a specific hardware/software co-design thesis under tight physical constraints: **a 64-bit horizontal VLIW microcode sequencer (`SBB-03`) orchestrating decoupled, domain-specific hardware engine-lets (`SBB-01` shifter/CRC, `SBB-02` line coder/stuffer/SYNC, `SBB-04` I/O crossbar, `SBB-05` edge-resynchronized timers), programmed through a typed OCaml EDSL (`proto-dsl`).**

Measured in the **LibreLane IHP SG13CMOS5L post-P&R flow** (Twelfth Harden `8x4` final submission, superseding the earlier `6x4` Eleventh Harden at `18,029` cells / `37.29%` util / `+1.204 ns` slow):
- **Footprint:** `8×4` tiles (`1724.16 × 710.64 µm`), `1×` foundry `256×64` SRAM macro (`RM_IHPSG13_1P_256x64_c2_bm_bist`), `18,045` standard cells (`1,580` DFFs), `27.94%` core utilization (`21.92%` stdcell, `777.98 mm` wirelength).
- **Timing:** Closed at `50 MHz` (**`+3.613 ns`** slow-corner setup slack / `61.02 MHz` slow Fmax, `+5.19 ns` typical, `+5.70 ns` fast, `0` hold violations).
- **Post-Freeze Flexibility Proof:** **`36` verified protocols** (`36/36` OCaml compiler specifications, `33/33` bit-exact `.hex` binaries & `Timing_cert` CERTIFIED) across serial, packet, differential, debug, industrial, audio, and target-responder domains — including USB 1.1/2.0 Full-Speed (`12 Mbit/s` @ `48 MHz`) and a **20/20** pre-registered post-freeze census ([`POST_FREEZE_CENSUS.md`](../project/POST_FREEZE_CENSUS.md)), all verified against the frozen Gate `G1` RTL (`18493a2`) with zero RTL edits.

### Envelope Constraints vs. Architectural Limits

Four limitations in the prototype come directly from the **Tiny Tapeout shuttle envelope**, not from the VLIW + engine-let paradigm itself:

1. **8-in / 8-out pin budget** forced the `SBB-07` 6-bit nibble-strobe host bus instead of a wide on-chip interconnect.
2. **Single `256×64` SRAM macro** caps resident microcode at `256` words — `99.2%` full (`254/256`) for unified CAN 2.0A/2.0B (`can.pasm`).
3. **Single sequencer with no general-purpose register file/ALU** limits concurrency to one active protocol at a time and delegates Layer 3+ session state (USB enumeration, TCP/IP, CANopen) to the host MCU.
4. **Hand-written SystemVerilog RTL (`rtl/`) with a Hardcaml `Cyclesim` reference model** maintains two hardware descriptions rather than generating tapeout silicon directly from OCaml/Hardcaml.

Removing those four shuttle-specific constraints unlocks three distinct production roles in modern ASICs and FPGA-to-ASIC trading systems.

---

## 2. Three Production Deployment Patterns

```mermaid
flowchart LR
    Host["Host CPU / PCIe / Trading Core"] --> AXI["AXI4-Lite + AXI4-Stream Interconnect"]
    AXI --> Hub["Sideband Hub (4x proto_core)"]
    AXI --> Frame["Wide VLIW Framing Engine (64-512b SBBs)"]
    AXI --> HIL["Lab Bring-Up / HIL Fault Injector"]
    Hub --> Sideband["QSFP I2C/MDIO, Clock-Synth SPI, PMBus, JTAG/SWD, PTP"]
    Frame --> Eth["10G/25G/100G Exchange Framing (OUCH/ITCH/SBE/FIX)"]
    HIL --> Bench["Cycle-Exact Wire-Level Fuzzing & Compliance"]
```

### 2.1 Unified Sideband & Board-Management Hub *(Direct Drop-In)*

High-end trading NICs, FPGA carrier cards, and custom ASICs must manage a heterogeneous collection of low- and medium-speed board interfaces:
- **MDIO (Clause 22 / Clause 45):** Optical transceiver and SerDes PHY register access.
- **I2C / SMBus / PMBus:** QSFP-DD / OSFP module telemetry, voltage regulators, temperature sensors.
- **SPI / QSPI:** Clock synthesizers (e.g., Si5345, LMK04828), configuration flash, ADCs/DACs.
- **JTAG / SWD:** On-board debug, boundary scan, and recovery.
- **UART / 1-Wire / 1PPS:** Board EEPROMs, console telemetry, PTP/GPS time-sync framing.

Today, SoC teams typically instantiate 6–8 separate fixed-function IP blocks (each with its own CSR map, driver, and verification burden) or bit-bang pins from a soft CPU with timing jitter.

In a modern node (`22nm` down to `5nm`), an `18k`-cell `proto_core` slice (logic only, excluding the microcode SRAM) is estimated to occupy a small fraction of a square millimetre — effectively negligible area. Dropping in **2–4 tiled `proto_core` instances** replaces the entire sideband peripheral zoo with **one verified silicon block** whose host bus and FIFO behaviour are formally modelled. When a new optical module or PMIC introduces a bus quirk (clock-stretch edge cases, non-standard turnaround delays, vendor-specific framing), engineers patch the **OCaml `proto-dsl` microcode** at runtime rather than spinning silicon.

### 2.2 Wide-Word Exchange & Network Framing Engine *(Datapath Scaling)*

A 1-bit serial shifter at `50 MHz` is not a 25G Ethernet engine — **but the VLIW + SBB engine-let separation scales directly from 1-bit serial to 64/128/512-bit AXI-Stream words at `312.5–644 MHz`:**

| Tiny Tapeout Block (1-bit Serial @ 50 MHz) | Scaled Production Block (64–512b Streaming @ 312+ MHz) |
| :--- | :--- |
| **`SBB-01`:** 1-bit shifter + serial CRC-5/8/15/16/32 | **Wide Field Extractor / Inserter** + parallel CRC-32 / IPv4-UDP checksum engine-let |
| **`SBB-02`:** NRZI / Manchester / stuffer / SYNC hunter | **Line-Rate Framing Engine-lets:** endian swap, FIX ASCII↔binary decimal converter, SBE/OUCH/ITCH length & header parser |
| **`SBB-03`:** 64-bit VLIW sequencer + `pace_wait` | **Deterministic Packet-Pipeline Sequencer:** cycle-exact state transitions with zero branch-prediction jitter and statically bounded worst-case latency |
| **`SBB-07`:** Tagged Layer-1 status demarcation | **AXI-Stream `tuser` Sideband Metadata:** inline per-frame `frame_ok`, `crc_valid`, `msg_type`, and `drop_reason` tags |

The operational advantage is identical to the Tiny Tapeout post-freeze USB Full-Speed proof, just at exchange scale: **protocol updates (new message types, field offsets, session heartbeats, checksum variants) compile from OCaml `proto-dsl` into SRAM microcode in seconds** instead of requiring multi-hour FPGA place-and-route rebuilds or ASIC mask revisions.

### 2.3 Deterministic Hardware-in-the-Loop (HIL) Fault Injector

Because `proto_core` controls wire edges cycle-by-cycle and can intentionally violate protocol rules on demand — injecting bad CRCs, bit-stuffing violations, runt frames, clock-stretch stalls, SE0/EOP glitches, and mid-bit arbitration collisions — it doubles as a **programmable wire-level fuzzer** on silicon bring-up boards, driven directly from OCaml compliance and regression suites.

---

## 3. Architectural Upgrades for Production Silicon

Moving from the `6×4`-tile Tiny Tapeout prototype to a production ASIC requires six targeted upgrades while preserving the deterministic VLIW + engine-let core:

| Upgrade | Tiny Tapeout Prototype | Production Target | Engineering Payoff |
| :--- | :--- | :--- | :--- |
| **1. Single-Source Hardcaml RTL** | Hand-written SV `rtl/` + Hardcaml `Cyclesim` reference | **Native Hardcaml RTL generation** | One OCaml codebase emits synthesizable RTL, `Cyclesim`, formal properties, and `proto-dsl` encodings — eliminating drift between the SV RTL and the OCaml models |
| **2. On-Chip Host Interconnect** | `SBB-07` 6-bit nibble strobe bus | **AXI4-Lite (CSR/SRAM)** + **AXI4-Stream / PCIe DMA** | Replaces multi-beat nibble framing with single-cycle burst transfers and native `tuser` status demarcation |
| **3. Deeper Microcode Store** | `256 × 64` SRAM (`254/256` for CAN) | **`1K–2K × 64` SRAM** (or compressed VLIW) | Keeps multiple protocols resident simultaneously with a target of zero-cycle context switching via base-PC pointers |
| **4. Compact Scratchpad RF + ALU** | Loop counters `L0`/`L1` only | **`8 × 16-bit` scratchpad RF + simple ALU** | Enables in-core header/length/address arithmetic and Layer 2+ stateful framing without waking the host CPU |
| **5. Multi-Core Tile Array** | Single `proto_core` instance | **`4–8` tiled cores** on a shared crossbar | True concurrent multi-protocol execution (e.g., simultaneous MDIO + QSFP I2C + clock-synth SPI + PTP UART) |
| **6. Decoupled High-Speed PHY** | Direct digital GPIO (`uio[7:0]`), tight CDR at `T = 4` | **Hardened SerDes + PCS** feeding parallel symbols | Eliminates `±25%` UI clock-recovery quantization at high baud rates; VLIW core operates purely on clean parallel words |

### Preserving Determinism When Adding an ALU

The main design risk in Upgrade #4 (adding a scratchpad RF/ALU) is accidentally turning a deterministic VLIW sequencer into a variable-latency general-purpose CPU. To preserve hard real-time guarantees:
- Keep **all ALU and RF operations single-cycle** with no data-dependent stalls, caches, or branch predictors.
- Keep **bit-exact timing (`SBB-05`) and line coding (`SBB-02`) decoupled** from the ALU so wire timing remains invariant to control-flow paths.
- Enforce **static worst-case cycle bounds** inside the OCaml `proto-dsl` compiler: if a branch between two `pace_wait` or streaming-word boundaries exceeds the available cycle budget, compilation fails with a timing error before simulation ever runs.

---

## 4. Verification & Tooling Pipeline at Scale

The verification pyramid already built for the prototype — TLA+ protocol models, Kani Rust proofs, SymbiYosys BMC, constrained-random verification, and black-box RTL + post-P&R `GATES=yes` cocotb suites — scales cleanly into a production Hardcaml flow with three additions:

1. **Formal Equivalence Between `proto-dsl` and Generated RTL:** With both the compiler and hardware authored in OCaml/Hardcaml, instruction-decode tables and CSR bitfields are shared by construction rather than cross-checked across languages.
2. **Automated Mutation Testing:** Injecting targeted RTL and microcode mutations into CI proves that self-checking regressions and black-box gate-level assertions actually catch real regressions rather than passing vacuously.
3. **Single-Command Release Preflight:** Gate every tapeout or microcode release behind one automated check covering formal proofs, RTL regressions, post-P&R gate-level cocotb (`GATES=yes`), netlist freshness, and DRC/LVS signoff.

---

## 5. Summary

The Tiny Tapeout `proto_core` silicon proves that **separating deterministic VLIW orchestration from specialized hardware engine-lets** lets an `18k`-cell block cover `15` diverse protocol specifications — including protocols written after RTL freeze — at `50 MHz` with zero host bit-banging. Scaling that same pattern into production ASICs means keeping the core separation and OCaml `proto-dsl` workflow intact while upgrading the surrounding envelope: **Hardcaml-generated RTL, AXI interconnects, deeper SRAM, a tiny deterministic scratchpad ALU, and multi-core tiling** — turning a Tiny Tapeout protocol emulator into a reusable, hot-patchable silicon building block for both sideband board management and line-rate exchange framing.
