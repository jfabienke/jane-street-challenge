# Jane Street Protocol Emulator ASIC Competition

> **Official Competition Brief & Reference Document**  
> **Source:** [Jane Street Tech Blog](https://blog.janestreet.com/protocol-emulator-asic-competition/) ([FAQ](https://blog.janestreet.com/protocol-emulator-asic-competition/#faq))  
> **Authors:** Benjamin Devlin & Anish Singhani (Jane Street Hardware Engineering)  
> **Latest Official Update:** November 9, 2026 (`8x4` tiles confirmed & final; `main` branch of `ttihp-verilog-template` targets `CMOS5L`; FAQ published)  
> **Submission Deadline:** January 18th, 2027 (winners announced early February 2027; ~4 designs taped out)  
> **Target Shuttle:** March 2027 Tiny Tapeout CMOS5L Shuttle (`8x4` tiles)  

**Submission snapshot, 2026-12-13.** The 8×4 figure in the brief is the area allowance. ProtoSeq uses 4×4 tiles and closes at 60 MHz in LibreLane post-route timing on IHP SG13CMOS5L. See the [submission record](../../tinytapeout/README.md), [Wing Rev B](../../hardware/tt-proto-wing/README.md) and [current counts](EVIDENCE_MANIFEST.json). Earlier planning figures below describe their respective milestones.

---

## 1. Executive Summary

Jane Street is sponsoring an open-source hardware competition challenging engineers to design an **open-source, general-purpose protocol emulator ASIC**.

Hardware protocols like UART, SPI, and I2C are frequently "bit-banged" in software by toggling pins with precise microsecond timing rather than relying on fixed-function silicon peripherals. A protocol emulator ASIC is a dedicated tiny core built specifically for this purpose: a compact execution engine with an instruction set designed for reading pins, driving outputs, counting clock cycles, and achieving strict timing determinism to implement arbitrary wire protocols in firmware rather than hardwired gates.

Jane Street will pay to fabricate winning designs on real silicon via the Tiny Tapeout shuttle program. Winners will receive physical ASIC chips mounted on carrier development boards to validate their designs in real hardware.

---

## 2. The Core Challenge

Design an **open-source, general-purpose protocol emulator ASIC**.

### 2.1 The Hard Part: Programmability & Flexibility
The goal is **not** to simply place separate fixed-function UART, SPI, and I2C blocks on a die. The ASIC must be reprogrammable enough to support entirely new, unforeseen serial protocols *after fabrication*, constrained only by its internal timing resolution and physical I/O pads.

### 2.2 Inspirations
- **Raspberry Pi RP2040 / RP2350 PIO:** State machines designed for programmable cycle-accurate I/O.
- **TI Sitara PRU (Programmable Real-Time Unit):** Dedicated 32-bit RISC cores running deterministic I/O tasks.
- Designers are encouraged to rethink these paradigms to achieve higher logic density and flexibility under extreme area constraints.

### 2.3 Protocol Targets
- **Baseline Protocols:** UART, SPI, and I2C.
- **Major Stretch Goals:** Low-speed USB and 10Mbit Ethernet (10BASE-T).
- **Other Candidate Protocols:** JTAG, SWD, PS/2, CAN bus, 1-Wire, Manchester-encoded links.
- **Novel Capabilities:** Any novel physical or link-layer emulation enabled by the architecture.

---

## 3. Competition Rules & Silicon Constraints

| Parameter | Specification | Details & Guidance |
|---|---|---|
| **Process Node** | **IHP 130nm CMOS5L** | Open-source PDK via [Tiny Tapeout](https://www.tinytapeout.com/). Main branch of [`ttihp-verilog-template`](https://github.com/TinyTapeout/ttihp-verilog-template) now targets `CMOS5L` directly. |
| **Silicon Area** | **`8x4` Tiles (32 Tiles Total — Confirmed Final)** | Confirmed Nov 9, 2026 for the March 2027 shuttle (`1724.16 µm × 710.64 µm` die area in `tile_sizes.yaml`; ~202 µm × 155 µm per tile, ~1.0 mm² nominal tile area; upgraded from initial `6x4` / `1289.28 µm × 710.64 µm`). |
| **Logic Capacity** | **~1,000 Cells / Tile** | Budget of ~32,000 equivalent logic standard cells across `8x4` (~24,000 across `6x4`). |
| **I/O & Clocking** | **24 Digital Pins + `clk` + `rst_n`** | `ui_in[7:0]`, `uo_out[7:0]`, `uio[7:0]` (3.3 V digital I/O on demo board; ~10 ns pad+mux round-trip, ~66 MHz max output). RP2350 on demo board generates `clk` (up to 60 MHz confirmed OK by Tiny Tapeout). |
| **Instruction Memory** | **IHP SRAM Macros** | One or more IHP SRAM macros allowed as long as they fit in the tiles and pass precheck ([Ken Pettit's walkthrough](https://tinytapeout.com/sram/)). |
| **License** | **Open Source** | All RTL, tooling, scripts, and firmware must be publicly accessible at submission. |
| **Team Size** | **No Limit (Teams Recommended)** | Students and professionals welcome; solo or team entries allowed (one entry per team). |
| **Important Dates** | **Submission: January 18, 2027** | Selection announcement: Early February 2027 (~4 designs taped out). Shuttle Fabrication: March 2027 CMOS5L shuttle. |
| **Contact** | `asic-competition@janestreet.com` | Official inquiry channel. |

---

## 4. Key Design & Evaluation Focus Areas

Jane Street places strong emphasis on engineering rigor, especially in the following domains:

### 4.1 Verification Methodology (Critical Criterion)
As AI-assisted hardware design expands, **rigorous verification** becomes paramount. Jane Street is looking for:
- **Formal Verification:** Mathematical state-space proofs (e.g., SymbiYosys, SVA, TLA+ models).
- **Constrained Random Testing & Coverage:** Modern testbenches (e.g., cocotb, Hardcaml simulation).
- **Cycle-Accurate Emulation:** Golden software models and FPGA prototyping prior to tapeout.

**ProtoSeq case study.** The [full-speed USB verification and validation case](../../README.md#full-speed-usb-verification-and-validation-case-study) follows a descriptor failure from post-route simulation through a two-instruction microcode fix on frozen RTL. The [replay](../reviews/SDF_TIMING_FEASIBILITY.md#replay-the-failure-on-frozen-rtl) runs both programs against the same simulated hub.

### 4.2 Modern Hardware Description & Tooling
Jane Street builds production trading hardware using [Hardcaml](https://hardcaml.org/) (their open-source OCaml hardware library). They are excited to see:
- Novel hardware description languages (Hardcaml, Chisel, Amaranth, or disciplined Verilog/SystemVerilog).
- Domain-Specific Languages (DSLs) and compilers that map high-level protocol definitions down to microcode or state-machine schedules.
- Clean software-hardware co-design and developer tooling.

### 4.3 Place & Route (P&R) and Timing Feasibility
- Designs must survive the full open-source ASIC flow (Yosys $\rightarrow$ OpenLane $\rightarrow$ Magic/KLayout) to produce clean GDSII.
- Designers must account for clock-tree synthesis (CTS), wire congestion, pad frame limits, and timing closure across PVT corners.

---

## 5. Official FAQ (Published November 9, 2026) & Project Alignment

### 5.1 Entering
- **Who can enter, and how big can teams be?** Students and professionals are both welcome. Solo or team entries are allowed with no limit on team size (one entry per team).
- **Did my sign-up go through?** The sign-up form does not send a confirmation email; submitting puts you on the update list.
- **Can you review my architecture before I submit?** Individual designs are not reviewed before the deadline to keep things fair, though specific questions can be emailed to `asic-competition@janestreet.com`.
- **Can the board ship to my country?** Tiny Tapeout ships worldwide.

### 5.2 Design
- **Will I need to re-harden if the template changes?** Tiny Tapeout is not planning any changes to `8x4` (pin positions, power grid, or floorplan) that would require re-hardening.
- **Can I use SRAM macros?** Yes, one or more IHP SRAM macros may be used as long as everything fits and passes Tiny Tapeout precheck.
  - *Our Alignment:* Uses `RM_IHPSG13_1P_256x64_c2_bm_bist` (`256×64` single-port SRAM) with custom LibreLane steps (`Project.ExtendPowerStripes` and `Project.DiodesOnSramPins` in [`tinytapeout/librelane_plugin_proto_emu.py`](../../tinytapeout/librelane_plugin_proto_emu.py)), passing all 9/9 TT prechecks, LVS, and KLayout DRC with 0 violations.
- **What pins are available?** 24 digital pins (`8` inputs, `8` outputs, `8` bidirectional) plus `clk` and `rst_n`. No analog pads, though internal mixed-signal circuits that pass precheck are permitted.
- **How fast can the I/O go?** Tiny Tapeout estimates ~10 ns round-trip through the pads and mux, and a max output frequency around 66 MHz.
  - *Our Alignment:* SBB-07 nibble host bus uses registered read data and $T_h + T_l \ge 7 + D$ (`8`–`9` core clocks = `160–180 ns` per beat), comfortably exceeding the ~10 ns pad+mux round-trip with >4-cycle setup/hold margin.
- **What clock frequency should I target?** Pick one that closes timing after P&R and meets the target protocols. The RP2350 on the demo board generates the clock, and Tiny Tapeout has confirmed **60 MHz is OK**.
  - *Our alignment.* On the [`4x4` submission](../../tinytapeout/README.md), LibreLane post-route analysis for IHP SG13CMOS5L reports **+0.268 ns** slow-corner setup slack at 16.66 ns (60 MHz target, 1.08 V, 125 °C). The earlier `8x4` run closed at 50 MHz with +3.613 ns slow-corner slack.
- **Can I use external parts on the board?** Yes — pull-ups, transceivers, or level shifting go on a Pmod (3.3 V digital I/O on the demo board). Document anything the design needs.
  - *Our Alignment:* Fully documented in [`hardware/tt-proto-wing/`](../../hardware/tt-proto-wing/README.md) (`TT-Proto-Wing` 2×6 PMOD PHY & target wing with CAN `SN65HVD230`, USB low-speed host with switched 5 V VBUS and 15 kΩ data pulldowns, 10BASE-T differential driver/comparator, I2C/SMBus/1-Wire pull-ups, SPI flash, and I2C EEPROM).
- **Does it have to be a CPU?** No — CPU-style, eFPGA, or multiple engines sharing a pipeline are all fine as long as the chip is reprogrammable after fabrication to support new protocols and includes the software toolchain and example programs.
- **Which protocols, and how fast?** Start with UART, SPI (modes 0–3), and I2C (100/400 kHz). Stretch goals are low-speed USB and 10 Mbit Ethernet. *"For USB and Ethernet, the more of the protocol work (line coding, CRC, clock recovery) your chip does itself, the better."*
  - *Our alignment.* The [protocol matrix](../../README.md#2-verified-protocols-and-line-coding-modes) identifies the check for each profile. The same engine-lets handle line coding, bit stuffing, sync detection, CRCs and clock recovery across the examples.
- **How does the program get loaded?** The demo-board MCU (RP2040/RP2350) is the natural host.
  - *Our Alignment:* `SBB-07` bootloader loads the `256×64` SRAM macro and `128` CSRs over `ui_in[7:0]` while `rst_n = 0` or `CSR_CORE_CTRL.run = 0`, driven by our verified RP2040/RP2350 PIO `ParallelHostBus` (`firmware/host-bus/`).
- **What about reset?** All flip-flops must initialize from `rst_n`, and the program must reload after deselection/power-down.
  - *Our alignment.* The [61 black-box tests](../../tinytapeout/test/test.py) use the Tiny Tapeout pins to reset, load and exercise both the RTL and the routed `4x4` netlist.

### 5.3 Submission & Judging
- **What do I submit?** A link to a public repository with RTL, tests, a passing GDS/precheck from the Tiny Tapeout flow, architecture & ISA documentation, assembler/toolchain with example programs, and a verification write-up.
- **What sign-off do I need?** Clean run through the Tiny Tapeout flow and precheck, plus strongly recommended gate-level simulation.
- **Can I use AI tools?** Yes — describe how they were used in the write-up (documented in [`README.md`](../../README.md), [`TIMELOG.md`](TIMELOG.md), and [`docs/claude/DESIGN_ASSESSMENT.md`](../claude/DESIGN_ASSESSMENT.md)).
- **How will entries be judged?**
  1. **Flexibility (primary).** The [62 profiles](../../README.md#2-verified-protocols-and-line-coding-modes) include the [20-profile census](POST_FREEZE_CENSUS.md), [eight drawn profiles](HELD_OUT_ROUND.md), 12 later profiles and [six blind ISA trials](BLIND_ISA_TRIAL.md). Check the freeze with `git diff 18493a2 HEAD -- rtl/`.
  2. **Demonstrated protocols and capabilities.** The compiler has 65 specifications and reproduces all 62 committed images. [FPGA results](../hardware/SCOPE-VERIFICATION.md) include 44 scope captures and [live RP2350 SWD](../hardware/SWD-RP2350-BRINGUP.md). The USB host and Ethernet ARP tests exercise simulated peers.
  3. **Design and verification.** The [verification guide](../../README.md#4-verification-methodology--honest-audit) covers 85 SV benches, 61 black-box tests on both RTL and gate-level models, 534 OCaml checks, 39 independent decoder checks and [formal verification](../../formal/README.md). Lean checks all 62 images. The [mutation report](../reviews/MUTATION_REPORT.md) records 172 kills in 173 trials and an equivalence proof for the survivor.
  4. **Write-up and reproducibility.** The [README](../../README.md) links to the [trace viewer](../viewer/index.html), [evidence manifest](EVIDENCE_MANIFEST.json), [Wing Rev B](../../hardware/tt-proto-wing/README.md) and [release checks](../../scripts/preflight.sh).

---

## 6. Official Resources & Links

- **Competition Announcement & FAQ:** [Jane Street Tech Blog](https://blog.janestreet.com/protocol-emulator-asic-competition/#faq)
- **Tiny Tapeout Template (`main` branch targets `CMOS5L`):** [Tiny Tapeout IHP Verilog Template](https://github.com/TinyTapeout/ttihp-verilog-template)
- **Hardcaml Open Source:** [hardcaml.org](https://hardcaml.org/)
- **Registration Form:** [Jane Street Competition Sign-up](https://docs.google.com/forms/d/e/1FAIpQLSeF7fq756MegxZRQxotBwUJYZx-cL9MrGjxV0z4uD_J0sADxQ/viewform)
