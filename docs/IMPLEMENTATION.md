# Toolchain, chip layout and Wing board

## Compiler, Hardcaml-style model and Rust typestates

One typed OCaml specification describes the wire protocol, host-bus timing and firmware contract. The compiler emits microcode and register settings for the ASIC, transport settings for the microcontroller’s PIO, and Rust code for the host. [Protocol definitions](../compiler/proto-dsl/lib/specs.ml) · [Compiler](../compiler/proto-dsl/)

**Which protocols run on the Pico?** All **65 profiles** have a Rust codec and a binding for the shared PIO host bus. The ASIC handles their wire timing. For **14 profiles** the compiler can also generate a standalone PIO program that drives pins directly. The [protocol matrix](../firmware/pico-bridge/PROTOCOLS.md) lists the clock, program size, Rust types and exact standalone operation for each profile.

[![One OCaml specification for SPI flash compiles to Rust host code, PIO bus settings and chip microcode, each shown with the checks that cover it.](architecture/protocol-toolchain.svg)](architecture/protocol-toolchain.svg)

* **Zero-Cost Compile-Time Protocol Invariants (`firmware/host-bus/src/generated_host.rs`):** Typestate markers (`EthIdle` → `EthInFlight` → `EthBackoffRequired` tracking attempt count up to 16, `SwdIdle` → `SwdRequestSent`, `CanErrorActive` → `CanBusOff` requiring `permit_recovery()` + 128 observed idle runs, `UsbIdle` → `UsbTokenSent` → `UsbData0Sent`, etc.) enforce host/ASIC bus contracts at compile time on Cortex-M0+ (`thumbv6m-none-eabi`).
* **Self-Contained OCaml Typed RTL Model & Dual Equivalence ([`compiler/proto-dsl/lib/sbb03_hardcaml.ml`](../compiler/proto-dsl/lib/sbb03_hardcaml.ml)):** Implements the VLIW sequencer in a self-contained typed OCaml `Signal`/`Reg` AST (Hardcaml-inspired API with `Bits`, `Signal`, `Cyclesim`, `Waveterm` ASCII waveforms, and programmatic Verilog emission — zero external Hardcaml OPAM dependency). Both OCaml `Cyclesim` and [`sim/regress/sbb03_seq_hardcaml.v`](../sim/regress/sbb03_seq_hardcaml.v) compile from **one circuit representation**, verified directly **250/250 cycles** OCaml-to-SV against frozen [`rtl/sbb03_seq/sbb03_seq.sv`](../rtl/sbb03_seq/sbb03_seq.sv) plus **1,657/1,657 cycles** SV-to-SV in [`tb_sbb03_hardcaml_equiv.sv`](../sim/regress/tb_sbb03_hardcaml_equiv.sv).

## Physical implementation (`4x4`, IHP SG13CMOS5L, 60 MHz)

ProtoSeq achieves **approximately twice the functional density** while preserving its 61 MHz slow-corner timing capability. Compacting the design from 8×4 to 4×4 tiles reduced maximum routed net length by **9.3%**, with no changes to the RTL, instruction set or protocol capabilities. The [LibreLane post-route reports](../tinytapeout/README.md) show a slow-corner Fmax of 61.02 MHz for 8×4 and 61.01 MHz for 4×4.

* **Footprint (`4x4` Final Submission — half the `8x4` die area):** Hardened on a compact **`4x4`** (`16`-tile, `854.40 × 710.64 µm`, `0.607 mm²`) IHP SG13CMOS5L allocation (`tt_block_4x4_pgvdd.def`) from the exact same frozen Gate `G1` RTL (LibreLane `3.1.0.dev3`, `IHP-Open-PDK @ 2bbec75`):
  * **Cells & Utilization:** **`17,984` stdcells (`1,580` flops)** + `RM_IHPSG13_1P_256x64_c2_bm_bist` (`784.48 × 118.78 µm`) occupy **`56.44%`** of `4x4` (**`48.38%`** stdcell), cutting die area by **50.4%** vs. the earlier `8x4` run (`1.225 mm²` → **`0.607 mm²`**) while shortening routed wirelength (`777.98 mm` → **`773.60 mm`**) and max net length (`1,308 µm` → **`1,186 µm`**).
  * **Timing Closure (`60 MHz`, `16.66 ns` period with scaled TT-mux IO SDC):** **`+0.268 ns` slow-corner setup slack** (`Fmax = 61.01 MHz` at `1.08 V, 125 °C`, `0` violations), **`+4.290 ns` typ** (`+6.459 ns` reg-to-reg ⇒ `98.03 MHz`), **`+4.721 ns` fast**, `0` hold violations (`+0.108 ns` fast min).
  * **SRAM Integration & Signoff:** Custom LibreLane plugin ([`tinytapeout/librelane_plugin_proto_emu.py`](../tinytapeout/librelane_plugin_proto_emu.py)) aligns `Metal4` PDN stripes across the SRAM macro (`Project.ExtendPowerStripes`) and inserts antenna diodes on SRAM inputs (`Project.DiodesOnSramPins`), achieving **`0` routing DRC, `0` KLayout DRC, `0` LVS errors, `0` antenna violations, `0.195 mV` worst IR drop**, **9/9 Tiny Tapeout prechecks** ([`precheck_results.md`](../tinytapeout/signoff/precheck_results.md)), **unbounded RTL↔GL equivalence**, **61/61 black-box gate-level cocotb tests**, and **`60.02 MHz` slow-corner SDF causal perturbation proof** ([`SDF_TIMING_FEASIBILITY.md`](reviews/SDF_TIMING_FEASIBILITY.md)).
  * **Committed Submission Package:** [`tt_um_jfabienke_proto_emu.gds`](../tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.gds) · [`tt_um_jfabienke_proto_emu.oas`](../tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.oas) · [`tt_um_jfabienke_proto_emu.lef`](../tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.lef) · [`tt_um_jfabienke_proto_emu.v`](../tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v) · [`metrics.json`](../tinytapeout/signoff/metrics.json)

```text
  y=710.64 ┌──────────────┬───────────────────────────────────────────┐
           │ TT pins (43) │                                           │
           │ (top left,   │                                           │
           │ x≈30..191 µm)│                                           │
           ├──────────────┘                                           │
           │                                                          │
           │                     standard cells                       │
           │          17,984 cells · 1,580 flops · 48.38% util        │
           │     (SBB-01..07: VLIW seq, shifters/CRC/HFT, line        │
           │      coder/stuffer, crossbar, frac-N timers, FIFOs,      │
           │      host-bus · ~584 µm rows · M4 PDN over SRAM)         │
           │                                                          │
           │                ▲ 346 SRAM pins facing UP (y=122.56)      │
  y=122.56 ├───────────────────────────────────────────────────┬──────┤
           │          u_sram: RM_IHPSG13_1P_256x64_c2_bm_bist  │ ch.  │
           │          784.48 × 118.78 µm · orientation FS      │ 63.7 │
           │          (256 × 64 microcode SRAM, 1 macro)       │  µm  │
    y=0.00 └───────────────────────────────────────────────────┴──────┘
           x=0                                             x=787.84  x=854.40
```

![4x4 IHP SG13CMOS5L post-P&R die shot with SBB module floorplan overlay](../tinytapeout/signoff/tt_um_jfabienke_proto_emu_4x4_annotated.png)

*Post-P&R module territories computed directly from the final LibreLane DEF placement via [`scripts/annotate_die_shot.py`](../scripts/annotate_die_shot.py) ([unannotated KLayout GDS render](../tinytapeout/signoff/tt_um_jfabienke_proto_emu_4x4.png)).*

[![3D render of the 4x4 IHP SG13CMOS5L routed GDS showing Metal 1–4, Vias 1–3, and the 256x64 SRAM macro. Play the 10-second orbit video.](architecture/die-3d.png)](https://jfabienke.github.io/jane-street-challenge/die-orbit.mp4)

*[Orbit the 3D GDS die in your browser](https://jfabienke.github.io/jane-street-challenge/3d/) · [Watch the 10-second 3D orbit (MP4)](https://jfabienke.github.io/jane-street-challenge/die-orbit.mp4) · Rendered from [`tt_um_jfabienke_proto_emu.gds`](../tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.gds) (`411,644` instanced boxes across 8 IHP SG13CMOS5L layers) using [`No1089/gds-3d-render`](https://github.com/No1089/gds-3d-render) (MIT).*

* **Companion PMOD PHY Board ([`hardware/tt-proto-wing/`](../hardware/tt-proto-wing/README.md)):** Editable KiCad schematic, routed four-layer PCB, fabrication files, netlist, and BOM for a 2×6 PMOD transceiver wing (`SN65HVD230` CAN PHY, 10BASE-T differential driver/comparator, USB low-speed host with switched 5 V VBUS and 15 kΩ data pulldowns, I2C/1-Wire pull-ups, SPI flash, and I2C EEPROM).

## ProtoSeq Wing V3

[![3D view of the ProtoSeq Wing showing its RJ45 jack, USB-A socket, four-position CAN/DMX terminal and eight-position DIP switch](../hardware/tt-proto-wing/TT-Proto-Wing.png)](../hardware/tt-proto-wing/TT-Proto-Wing.png)

The 65 × 55 mm, four-layer Wing plugs into the Tiny Tapeout demo board’s bidirectional Pmod. Load a protocol into the ASIC, then use the DIP switch and jumpers to connect its eight pins to the matching interface. The board also carries a temperature sensor, EEPROM, SPI flash and a 1-Wire serial ID for experiments without an external device.

V3 keeps the Ethernet drivers off during reset and lets the microcode enable them once both transmit legs are idle. It also adds DC blocking on the transmit pair, USB data-line protection and a probe for USB overcurrent. Ethernet and SPI flash share UIO6, so select only one at a time. [Switch settings and board profiles](../hardware/tt-proto-wing/README.md#mode-selection) cover both modes. Physical bring-up is pending.

[Board guide and switch settings](../hardware/tt-proto-wing/README.md) · [More board views and design files](#wing-renders-and-design-files)

### Wing renders and design files

| Component side | Pmod and switch bank | Underside and pin labels |
| :---: | :---: | :---: |
| [![Top view of the components](../hardware/tt-proto-wing/renders/component-side.png)](../hardware/tt-proto-wing/renders/component-side.png) | [![Oblique view from the Pmod header](../hardware/tt-proto-wing/renders/pmod-side.png)](../hardware/tt-proto-wing/renders/pmod-side.png) | [![Underside showing connector and switch legends](../hardware/tt-proto-wing/renders/underside.png)](../hardware/tt-proto-wing/renders/underside.png) |

[Board guide and switch settings](../hardware/tt-proto-wing/README.md) · [KiCad project](../hardware/tt-proto-wing/TT-Proto-Wing.kicad_pro) · [Schematic PDF](../hardware/tt-proto-wing/TT-Proto-Wing.pdf) · [BOM](../hardware/tt-proto-wing/bom.csv) · [V3 fabrication and assembly ZIP](../hardware/tt-proto-wing/TT-Proto-Wing-V3.zip)

## Code reading tour

1. **Architecture & Microcode ISA:** [`docs/architecture/ADD.md`](architecture/ADD.md) and [`spec/isa_csr.toml`](../spec/isa_csr.toml) (single source of truth generating `.svh`, `.ml`, and `.rs` definitions)
2. **Core Silicon, Sealed-Draw & Post-Freeze Proof:** [`rtl/proto_core.sv`](../rtl/proto_core.sv) → [`rtl/sbb03_seq/sbb03_seq.sv`](../rtl/sbb03_seq/sbb03_seq.sv) (VLIW engine) → [`rtl/sbb01_shift/`](../rtl/sbb01_shift/) & [`rtl/sbb02_line/`](../rtl/sbb02_line/) · [`docs/project/HELD_OUT_ROUND.md`](project/HELD_OUT_ROUND.md) (`8/8` `drand 6692565` sealed draw) · [Blind ISA trial](project/BLIND_ISA_TRIAL.md) (`6/6`) · [`docs/project/POST_FREEZE_CENSUS.md`](project/POST_FREEZE_CENSUS.md) (`20/20` census on frozen `18493a2`)
3. **OCaml 3-Layer Compiler, Static Timing Certifier & Hardcaml Model:** [`compiler/proto-dsl/lib/specs.ml`](../compiler/proto-dsl/lib/specs.ml), [`specs_wave1..5.ml`](../compiler/proto-dsl/lib/), [`specs_held_out.ml`](../compiler/proto-dsl/lib/specs_held_out.ml), [`specs_blind_trial.ml`](../compiler/proto-dsl/lib/specs_blind_trial.ml), [`lower.ml`](../compiler/proto-dsl/lib/lower.ml), [`timing_cert.ml`](../compiler/proto-dsl/lib/timing_cert.ml) ([`TIMING_CERTIFICATES.md`](reviews/TIMING_CERTIFICATES.md)), and [`sbb03_hardcaml.ml`](../compiler/proto-dsl/lib/sbb03_hardcaml.ml)
4. **Generated Typestates, Kani Proofs, TLS 1.3 & CLI Inspector:** [`firmware/host-bus/src/generated_host.rs`](../firmware/host-bus/src/generated_host.rs), [`e2e_tls13_10baset.rs`](../firmware/host-bus/tests/e2e_tls13_10baset.rs), and [`tools/pemctl/`](../tools/pemctl/README.md)
5. **Verification and physical signoff.** Start with the [USB turnaround case study](VERIFICATION.md#full-speed-usb-verification-and-validation-case-study), then explore [`formal/README.md`](../formal/README.md), [`docs/reviews/MUTATION_REPORT.md`](reviews/MUTATION_REPORT.md) (`172/172 = 100%` non-equiv), [`tinytapeout/README.md`](../tinytapeout/README.md), [`docs/hardware/SCOPE-VERIFICATION.md`](hardware/SCOPE-VERIFICATION.md) (`44/44` live MHO954 captures), and [`docs/viewer/index.html`](viewer/index.html)
6. **Scaling Up the Architecture:** [`docs/architecture/SCALING_UP.md`](architecture/SCALING_UP.md) (from the Tiny Tapeout prototype to production board-management and line-rate framing ASICs)

## Repository layout

| Path | Contents |
|---|---|
| [`rtl/`](../rtl/) | Frozen Gate `G1` SystemVerilog (`18493a2`, `git diff 18493a2 HEAD -- rtl/` empty): `proto_core.sv` and `sbb01`–`sbb07` |
| [`tinytapeout/`](../tinytapeout/README.md) | `4x4` @ `60 MHz` IHP SG13CMOS5L submission `tt_um_jfabienke_proto_emu`, LibreLane SRAM plugin, committed GDS/OAS/LEF/netlist, `9/9` prechecks, `61/61` black-box cocotb tests |
| [`compiler/proto-dsl/`](../compiler/proto-dsl/README.md) | OCaml 5 EDSL with 65 specifications, 62 bit-exact `.hex` images, `Timing_cert`, PIO and Rust generation, and `SBB-03` co-simulation (537 checks) |
| [`compiler/proto-asm/`](../compiler/proto-asm/README.md) | Rust 64-bit VLIW assembler/disassembler with branch-delay checking & `63` `.pasm` / `62` `.hex` protocol images (`19/19` tests) |
| [`firmware/host-bus/`](../firmware/host-bus/README.md) | `#![no_std]` RP2040/RP2350 PIO bus driver, `Layer1Driver`, CAN fault confinement, generated ZST typestates, Kani (`307/307`), offline/live TLS 1.3 e2e test |
| [`tools/pemctl/`](../tools/pemctl/README.md) | Rust CLI, `--agent-json`, and Ratatui TUI capture decoder & verifier for SPI flash telemetry (`12/12` tests, Puya & Winbond W25Q32JV references, clock-drift timing budget) |
| [`formal/`](../formal/README.md) | TLA+ host-bus/FIFO/IRQ models + `68/68` RTL trace replay (`formal/tla/`), `yosys sat` (`sbb02/`, `sbb04/`, `sbb06/`), unbounded Yosys+ABC `dprove` RTL↔`4x4` GL & `A114` proofs (`formal/equiv/`) |
| [`sim/`](../sim/README.md) | `85` self-checking SystemVerilog regression, constrained-random coverage (`36/36` bins), RP2040/RP2350 PIO, and Hardcaml equivalence benches + `run_regress.sh` & `sim/scope/` |
| [`fpga/`](../fpga/README.md) | Tang Nano 20K (`50.143 MHz`) wrapper, Gowin constraints, SPI oracle BIST, live SWD & 58 MHO954 traces |
| [`hardware/tt-proto-wing/`](../hardware/tt-proto-wing/README.md) | 2×6 PMOD transceiver & target wing KiCad schematics, 4-layer PCB, fabrication ZIP, netlist, and BOM |
| [`spec/`](../spec/README.md) & [`tests/`](../tests/) | Single-source `isa_csr.toml` spec & golden protocol vector suites |
| [`docs/`](README.md) | `ARS.md`, `ADD.md`, `SCALING_UP.md`, `SBB-01..09`, `HELD_OUT_ROUND.md`, `POST_FREEZE_CENSUS.md`, `SIGROK_VERIFICATION.json`, `TIMING_CERTIFICATES.md`, `MUTATION_REPORT.md`, interactive viewer (`viewer/`), hardware bring-up & scope reports (`hardware/`), TLA+ & hardening notes, `ROADMAP.md`, `TIMELOG.md` |
