# ProtoSeq Tiny Tapeout submission

This directory is laid out as the root of a repository generated from
[TinyTapeout/ttihp-verilog-template](https://github.com/TinyTapeout/ttihp-verilog-template/tree/cmos5l)
(branch `cmos5l`, IHP SG13CMOS5L). Copy it over a fresh template checkout
with `make export DEST=<checkout>` and push; the template's GitHub Actions
(`gds`, `precheck`, `gl_test`, `test`, `docs`) then run unchanged.

| Path | What it is |
|------|------------|
| `info.yaml` | 4x4 tiles, 60 MHz, top `tt_um_jfabienke_proto_emu`, source list, pinout |
| `src/tt_um_proto_emu.sv` | TT top (`module tt_um_jfabienke_proto_emu`): reset synchronizer, `proto_core`, IHP 256x64 SRAM instance `u_sram` |
| `src/sram_256x64_bb.v` | SRAM black box for synthesis, lint and the TT port check (empty under `SIM`) |
| `src/*.sv`, `src/proto_defs.svh` | Copies of `../rtl` made by `make sync`; do not edit here |
| `src/config.json` | LibreLane config: macro placement, halo, PDN, signoff switches |
| `src/pdn_cfg.tcl` | LibreLane 3.1.0.dev3 PDN script minus the per-macro grid |
| `src/base.sdc` | Clock-scaled constraints (16.66 ns for the 60 MHz run) with the TT-mux IO model |
| `librelane_plugin_proto_emu.py` | Project steps: SRAM power stripes, SRAM pin diodes, netgen JSON fix |
| `odb_stripes.py`, `odb_sram_diodes.py` | OpenDB scripts for those steps (vendored, see Credits) |
| `test/` | [61 black-box cocotb tests](test/test.py) run against both RTL and the routed `4x4` netlist. The PDK SRAM model lives in `test/ihp_sram/`. |
| `tt_submission/` | Tracked Tiny Tapeout submission outputs (`tt_um_jfabienke_proto_emu.{gds,oas,lef,v}`, `commit_id.json`, `pdk.json`, `resolved.json`, `stats/`) |
| `signoff/` | Tracked Tiny Tapeout 9/9 precheck report from the pinned tools (`precheck_results.{md,xml}`), LibreLane `metrics.json`, and KLayout die renders (`tt_um_jfabienke_proto_emu_4x4.png`, `tt_um_jfabienke_proto_emu_4x4_annotated.png`; historical `8x4` render retained) |
| `docs/info.md` | Datasheet text |

The three plugin files must stay at the repository root: LibreLane imports
`librelane_plugin_*` modules from the working directory, and both the GDS
action and `tt_tool.py --harden` run from the root.

## Floorplan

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

![4x4 IHP SG13CMOS5L post-P&R die shot with SBB module floorplan overlay](signoff/tt_um_jfabienke_proto_emu_4x4_annotated.png)

*Post-P&R module territories computed directly from the final LibreLane DEF placement via [`../scripts/annotate_die_shot.py`](../scripts/annotate_die_shot.py) ([unannotated KLayout GDS render](signoff/tt_um_jfabienke_proto_emu_4x4.png)).*

- Die 854.40 x 710.64 um (4x4; compacted from 1724.16 x 710.64 um 8x4 in the 13th harden), core from (2.88, 3.78). All 43 TT signal
  pins are Metal4 stubs on the top edge, x 29.76 to 191.04.
- `u_sram` (784.48 x 118.78 um) sits flush left on the bottom rows at
  (3.36, 3.78), orientation `FS`, so its Metal2 pin row faces up into the
  logic at y = 122.56. The logic places above it; about 584 um of rows
  separate the SRAM pins from the TT pins, and 63.68 um of core width stays
  free on the right edge (2.0 um horizontal NW.b halo).
- Halo 2.0 um horizontal (KLayout NW.b n-well spacing where cells abut the
  macro), 0.48 um vertical. Metal2 to Metal4 routing obstructions cover the
  macro interior, leaving 2.6 um free below the pin face.

## Power

The CMOS5L tile PDN is a single layer of vertical Metal4 stripes. The pitch
is 44.96 um (4 x the SRAM's 11.24 um power-column pitch) with
`FP_PDN_VOFFSET` 6.15 um, which puts the tile's VPWR/VGND stripes on the
macro's left-array VDD!/VSS! columns. pdngen trims stripes around macros, so
`Project.ExtendPowerStripes` (after `OpenROAD.GeneratePDN`) replaces every
stripe crossing the macro by full-height stripes on the macro's own columns
(both bit-cell arrays and the periphery band get VPWR/VGND pairs) and leaves
exactly one full-height pin box per stripe, as the TT precheck requires.
`PDN_MACRO_CONNECTIONS` ties VDD!/VDDARRAY! to VPWR and VSS! to VGND.
pdngen's own connectivity check runs before that step, hence
`ERROR_ON_PDN_VIOLATIONS` 0; the IR-drop step and LVS are the real checks.

## Timing

`CLOCK_PERIOD` 16.66 ns (60.024 MHz; scaled automatically by `src/base.sdc` from the 20 ns / 50 MHz baseline). `src/base.sdc` reads LibreLane's base SDC, then applies
the TT-mux IO model: inputs arrive at 65 % of the period (10.83 ns at 60 MHz), outputs are
due 35 % after the edge (5.83 ns), `rst_n` 1.5 ns, plus the duty-cycle uncertainty for
edge-to-edge paths. Only the typical corner is a hard failure in the PDK's
LibreLane config (`TIMING_VIOLATION_CORNERS "*typ*"`); watch the slow corner
anyway.

## Signoff settings

- Magic DRC off (`RUN_MAGIC_DRC` 0): it flags millions of false violations
  inside the SRAM. KLayout DRC on with the PDK deck, which is what the TT
  precheck runs for this PDK.
- `ERROR_ON_ILLEGAL_OVERLAPS` 0: Magic extracts the SRAM from its LEF
  abstract, whose Metal4 OBS has a keep-out bar at each VDD!/VDDARRAY!
  column break that the GDS does not have.
- The plugin patches `librelane.steps.netgen`'s JSON loader: netgen writes
  the SRAM pin names as `\VDD!`, which is invalid JSON.
- `Project.DiodesOnSramPins` adds one antenna diode per SRAM input pin
  (the SRAM LEF has no antenna data, so the rule-based repair cannot see
  those nets).

## Running it

```
make sync            # after any change in ../rtl
make lint test       # Verilator lint as LibreLane runs it; cocotb RTL smoke test
make tools pdk       # fetch pinned tools into ./tt and print the required PDK revision
make harden          # needs Docker; about 55 min on 2 cores, detailed routing dominates
```

The [GDS workflow](../.github/workflows/gds.yaml) reads LibreLane `3.1.0.dev3`
and IHP Open PDK `2bbec75` from [the submitted recipe](tt_submission/pdk.json).
It uses Tiny Tapeout tools `d66cf179`, runs `--create-user-config --ihp`
and `--harden --ihp`, and checks the rebuilt metadata, raw SPEF and all nine
prechecks. Raw SPEF stays local to the build. Clean checkouts use the committed
slow-corner SDF for timing simulation. The workflow does not compare the new
layout with the submitted one. We did that separately, as described below.

### Rebuild comparison

On 2026-12-23 we compared the output of the
[2026-12-16 workflow run](https://github.com/jfabienke/jane-street-challenge/actions/runs/49751713157)
with the files in `tt_submission/`:

| File | Result |
|---|---|
| Netlist (`.v`) and LEF | Byte-identical |
| GDS | 1,775,400 records in the same order. Only the 181 library and cell date records differ |
| Raw SPEF | Identical except for its `*DATE` line |

The OAS files have different hashes, and we did not compare their contents.
This shows that one rebuild matched. The recipe alone does not guarantee that
every machine will produce the same result.

For local hardening, install the pinned PDK under `$PDK_ROOT` (defaults to
`$HOME/.pdk`) and install `tt/requirements.txt` and `librelane==3.1.0.dev3`
in `.venv`. On a fresh install, `make tools` enables GitPython parent-directory
lookup so the nested project records the top-level commit. CI stages the same
sources at the Git root. Local results land in `runs/wokwi/`.

### Submission, precheck, and gate-level test (macOS)

1. **Create the submission package:**
   ```bash
   python3 ./tt/tt_tool.py --create-tt-submission --ihp
   ```
   This outputs `tt_submission/tt_um_jfabienke_proto_emu.{gds,v,lef}`.

2. **KLayout Docker wrapper (macOS):**
   The TT precheck requires KLayout on `PATH` with Python bindings. On macOS, use the provided Docker wrapper script `scripts/klayout_docker.sh` (which invokes KLayout inside `ghcr.io/librelane/librelane:3.1.0.dev3` with `$HOME` and `$PDK_ROOT` mounted). Symlink it into your active Python environment or PATH:
   ```bash
   ln -sf "$(pwd)/scripts/klayout_docker.sh" .venv/bin/klayout
   chmod +x scripts/klayout_docker.sh
   ```

3. **Run the Tiny Tapeout precheck:**
   `precheck.py` looks for `info.yaml` by traversing up the parent directories of `--gds` (requiring an **absolute path**), and resolves its PDK template DEF relative to its working directory. Execute it from `tt/precheck`:
   ```bash
   make precheck PDK_ROOT="$HOME/.pdk"
   ```
   All 9 prechecks (including the KLayout SG13CMOS5L full DRC deck) run cleanly and generate reports in `tt/precheck/reports/`.

4. **Gate-level simulation on the submission netlist:**
   The test Makefile reads `tt_submission/tt_um_jfabienke_proto_emu.v` directly.
   ```bash
   uv run --with-requirements test/requirements.txt make -C test GATES=yes PDK_ROOT="$HOME/.pdk"
   ```
   The same 61 black-box cocotb tests exercise the RTL and the hardened netlist through the Tiny Tapeout pins.

## First harden (2026-09-26)

Run with exactly this tree: tt-support-tools `ihp-sg13cmos5l` @ d66cf17,
LibreLane 3.1.0.dev3 (Docker image), IHP-Open-PDK @ 2bbec75 (the GDS
action's pin), then the TT precheck and the gate-level cocotb test (Icarus
13, as in CI).

| Check | Result |
|-------|--------|
| Lint | 0 errors (78 warnings: unused signals/params, missing SBB-02/04 pins on `u_sbb07`) |
| Synthesis | 8,024 cells; 10,737 standard cells after PnR (917 flops, 1,309 hold buffers) |
| Utilisation | 17.7 % standard cells, 26 % with the macro |
| Global / detailed routing | 0 overflow; 0 DRC after 5 iterations; 540 mm wire |
| Setup, typ (signoff corner) | +0.84 ns (reg-to-reg +10.7 ns) |
| Hold | +0.29 typ, +0.11 fast, +0.53 slow |
| Setup, slow | -2.90 ns, 19 endpoints, all I/O paths (see below); reg-to-reg +5.0 ns |
| KLayout DRC (PDK deck) | 0 |
| LVS | match, 0 differences |
| Antenna | 0 violating nets |
| IR drop | 0.15 mV worst |
| TT precheck | all 9 checks pass (full PDK DRC deck, 290 s) |
| GL test | 2/2 pass |

Known issues it surfaced (RTL, not config):

1. `uio_out[0]` is combinational from the SRAM output. In
   `sbb01_tx_serializer.sv`, `eff_dir` depends on the current word's
   SHIFT_EN/SHIFT_DIR, so the TX pin changes a few ns after every clock
   edge as the new word arrives, and in microcode-clocked mode it shows the
   opposite end of the shift register for one cycle whenever the
   instruction's SHIFT_DIR differs from the CSR direction. Worst setup path
   at every corner (typ +0.84 ns, slow -2.90 ns). Fix: register the pin
   (SBB-04 output stage) and latch the manual shift direction.
2. `uio_in` has no synchronizer. `uio_in[6]` reaches the SBB-01 CRC register
   (`crc_reg_val`) through about 20 cells and accounts for the other 18 slow-corner
   violations; functionally it is an asynchronous input fanning out into
   many flops in one cycle. Fix: 2-FF sync in `proto_core` (the SBB-04
   input stage), shared with the FPGA build.
3. `u_sram/A_DOUT[0]` drives 0.077 pF against a 0.064 pF library limit
   (the leftmost data pin, about 1 mm from the decode logic). Warning only,
   not a precheck item. `DESIGN_REPAIR_MAX_WIRE_LENGTH` 400 was tried and
   made it worse (three pins over, slow TNS -19 ns); don't use it.
4. Mixed reset styles (`SYNCASYNCNET` lint warning on `core_rst_n`): the
   synchronized reset makes both safe, but one style would be cleaner.
5. Yosys warns that `sram_read_word` in `sbb07_sram_boot.sv` is an
   `output reg` driven by `assign`; make it `output wire`.

## Second harden (2026-09-26, RTL at e9fc44f)

Same flow and versions as the first run, with the registered TX pin, the
`uio_in` synchronizers and the CSR Option A changes.

| Check | Result |
|-------|--------|
| Setup, typ | +5.21 ns (was +0.84) |
| Setup, slow | +4.34 ns, 0 violations (was -2.90 ns, 19 endpoints) |
| Hold | +0.28 typ, +0.11 fast, +0.55 slow |
| KLayout DRC / LVS / antenna | 0 / clean / 0 |
| TT precheck | all 9 checks pass |
| GL test | 2/2 pass |

Status of the first-run issues: 1, 2 and 5 are fixed. For 3, `A_DOUT[0]` is
now within its limit, but `A_DOUT[1]` and `A_DOUT[2]` are 1-2 fF over
(warning only). 4 is unchanged.

New in this run: 9 max-slew warnings at the slow corner, all on one net (a
`sg13cmos5l_nor3_1` driving 8 loads, 3.4 ns against a 2.5 ns limit). Timing
still has +4.3 ns there. If it persists, `DESIGN_REPAIR_MAX_SLEW_PCT` (the
kdp1965 entry uses 25) is the knob to try.

## Third harden (2026-09-27, RTL at c403138 + formal/tla fixes F1/F2)

Same flow and versions, with the `c403138` serializer change and the SBB-07
fixes from `formal/tla` (F1 `irq_since_read`, F2 TX DREQ reservation; 5 more
flops in `sbb07_csr_bank`).

| Check | Result |
|-------|--------|
| Setup, typ | +5.11 ns (was +5.21) |
| Setup, slow | +4.00 ns, 0 violations (was +4.34) |
| Setup, fast | +5.66 ns |
| Hold | +0.27 typ, +0.09 fast, +0.53 slow, 0 violations |
| Standard cells | 11,007 (was 10,891), 939 flops, 18.1 % utilisation |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap | 0 (was 2) |
| Max slew, slow corner | 31 pins on 5 nets (was 9 on 1), worst 2.97 ns against 2.51 ns |
| TT precheck | all 9 checks pass |
| GL test | 2/2 pass |

The five max-slew nets are driven by x1 NOR gates: three (`nor2_1`,
`nor3_1`, `nor4_1`) drive eight AOI slices each, the shape of the CSR read
multiplexer decode, and two `nor4_1` drive a single distant load. They are
warnings, not precheck items, and timing at that corner still has +4.0 ns. `DESIGN_REPAIR_MAX_SLEW_PCT` remains the
knob if they should be cleared before submission.

`test/Makefile` at `c403138` previously pointed the gate-level models at
`$(PDK_ROOT)/ihp-sg13g2/libs.ref/sg13cmos5l_*`, which does not exist in the
PDK (the CMOS5L libraries live under `ihp-sg13cmos5l/libs.ref/`), causing
`make GATES=yes` to stop with "No rule to make target". In commit `d9526a3`
these paths were corrected to `$(PDK_ROOT)/ihp-sg13cmos5l/libs.ref/...`, allowing
the gate-level simulation to pass cleanly (2/2) out of the box.

## Fourth harden (2026-09-27, SBB-06 FIFOs + formal/tla fixes F4-F6)

Same flow and versions, with the SBB-06 split FIFOs (4 x 32 bit TX and RX,
replacing the 1-word TX holding register), the RX read-path fixes from
`formal/tla` (F4 nibble-0 refresh, F5 RX DREQ reservation) and the gated
`DMA_REQ_TRIG` request (F6).

| Check | Result |
|-------|--------|
| Setup, typ | +5.15 ns (was +5.11) |
| Setup, slow | +4.25 ns, 0 violations (was +4.00) |
| Setup, fast | +5.69 ns |
| Hold | +0.27 typ, +0.10 fast, +0.59 slow, 0 violations |
| Standard cells | 12,806 (was 11,007), 1,189 flops (was 939), 21.9 % utilisation (30.0 % with the macro) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap | 2 pins over at typ and slow, 3 at fast (was 0): SRAM `A_DOUT[33]` 89 fF and `A_DOUT[3]` 75 fF against 64 fF, `A_DOUT[1]` 64.4 fF at fast |
| Max slew, slow corner | 16 pins on 4 nets (was 31 on 5), worst 3.04 ns against 2.51 ns |
| TT precheck | passes (same checks as the third run) |
| GL test | 2/2 pass |

The 250 extra flops are the FIFO storage (2 x 128 bits, no reset) with its
pointers and counters, less the 33-flop holding register. The max-cap
warnings are the first run's issue 3 again: SRAM data outputs that drive a
long route to the decode logic, now on bits 33 and 3. They are warnings, not
precheck items, and the paths they sit on have more than 4 ns of setup slack
at every corner.

## Fifth harden (2026-09-28, SBB-04 I/O crossbar)

Same flow and versions, with SBB-04 (`rtl/sbb04_io`): 2/3-stage
synchronizers and 2/4/8-cycle glitch filters on all eight `uio` inputs, the
microcode pin latch, four output channels with data and output-enable
sources (including an SPI clock with CPOL/CPHA), the crossbar, the CAN
arbitration comparator and registered pads, plus `CSR_IO_ARB_CTRL` (`0x3E`)
and `CSR_IO_SPI_MODE` (`0x3F`).

A first run without the pad registers routed clean but closed the slow
corner with only +0.03 ns on `uio_out[0]` (+2.49 ns typ): the data-source,
open-drain and channel-priority logic sat between the flops and the pads,
inside the 35 % of the period that `src/base.sdc` leaves for outputs.
SBB-04 now registers `uio_out` and `uio_oe` (one cycle of output latency on
every pad, the arbitration comparator's tap moved by one), so every output
is a flop again:

| Check | Result |
|-------|--------|
| Setup, typ | +5.62 ns (was +5.15) |
| Setup, slow | +3.76 ns, 0 violations (was +4.25) |
| Setup, fast | +6.00 ns (was +5.69) |
| Hold | +0.29 typ, +0.11 fast, +0.47 slow, 0 violations |
| Standard cells | 13,786 (was 12,806), 1,303 flops (was 1,189), 23.8 % utilisation (31.7 % with the macro) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap | 7 pins at every corner (was 2-3), all SRAM data outputs: `A_DOUT[44]` 89 fF, `A_DOUT[47]` 85 fF, `A_DOUT[45]` 76 fF, and `A_DOUT[0]`, `[48]`, `[50]`, `[1]` at 66-70 fF, against 64 fF |
| Max slew, slow corner | 22 pins (was 16): 16 inputs of one internal net at 3.18 ns and SRAM `A_DIN` pins, against 2.51 ns |
| TT precheck | passes |
| GL test | 3/3 pass |

The worst slow-corner path is now internal (SRAM read to a Timer 1
counter bit, +3.76 ns). The 0.5 ns lost against the fourth run is on
SRAM-to-sequencer paths outside SBB-04's logic, most likely from the larger
placement; the pads themselves keep more than 5.6 ns at typ. The flop count
grows by SBB-04's 104, the two new CSRs, and the SBB-05 glitch generator,
which synthesis used to remove because no pad could carry its pulse. The
new GL test `test_io_crossbar` checks SBB-04 on the pins: the pad reset
state, the TX channel remapped to `uio[3]`, microcode pin commands
(push-pull and open drain) held after the core halts and released by a core
reset, and the SPI clock's idle level for all four modes. As before, the
max-cap and max-slew items are warnings, not precheck items, and the paths
through them keep more than 3.7 ns of setup slack.

## Sixth harden (2026-09-30, SBB-02 line coding and bit-stuffing)

> **Note (2026-09-30):** this run used the RTL before the SBB-02 generalizations (16-bit Manchester RX period, rising-edge lock, run-polarity bit) and the width-aware CRC reflection register, which add about 550 standard cells and about 40 flops before place and route. The FPGA build with them closes at 103.9 and 102.7 MHz (seeds 1 and 2). A new harden and gate-level run are still pending.

Same flow and versions, with SBB-02 (`rtl/sbb02_line`: TX bit-stuffer, line
coder, RX NRZI/Manchester decode and destuffer) wired into `proto_core`,
plus the SBB-01 hooks (stuff-bit hold and CRC gating in the serializer,
decoded-bit input and abort in the deserializer). `CSR_LINE_MOD_CONFIG`
(`0x18`) and `CSR_STUFFER_CONFIG` (`0x19`) were already decoded and are now
connected. The four new sources are in `info.yaml`.

| Check | Result |
|-------|--------|
| Setup, typ | +5.59 ns (was +5.62) |
| Setup, slow | +3.75 ns, 0 violations (was +3.76) |
| Setup, fast | +5.97 ns (was +6.00) |
| Hold | +0.29 typ, +0.11 fast, +0.46 slow, 0 violations |
| Standard cells | 14,406 (was 13,786), 1,339 flops (was 1,303), 24.7 % utilisation (32.5 % with the macro) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap / max slew | 1-2 pins per corner (warning only) / 12 pins in the slow corner (was 22) |
| TT precheck | passes |
| GL test | 4/4 pass (new `test_line_coding`) |

SBB-02 costs about 620 standard cells and 36 flops after PnR, and no timing:
the slow-corner path is still SRAM read to a Timer 1 counter bit. Generic
synthesis of the block alone gives about 400 logic cells, above the ~300
originally budgeted. `test_line_coding` drives CAN stuffing (N=5) on
`uio[0]`, Manchester half-bits with a `uio[5]` loopback into the RX FIFO,
and the stuff-violation flag in `CORE_STATUS` with its ack, at RTL and at
gate level.

## Seventh harden (2026-10-02, SBB-02 generalizations and CRC-1..32)

> **Note:** Synthesis ran on commit `6a72eb1` before the IrDA SIR additions. Precheck was not run on this run.

Same flow and PDK versions, with the generalized SBB-02 line coder (16-bit
Manchester RX period range 4 to 65,535 clocks covering wM-Bus Mode S, T2,
and R; `CSR_LINE_MOD_CONFIG[3]` rising-edge/idle-low lock edge; run-polarity
bit for HDLC bit-stuffing) and the width-aware CRC reflection engine
verified for all widths 1 to 32 against Rocksoft catalogue values.

| Check | Result |
|-------|--------|
| Setup, typ | +5.54 ns (was +5.59; reg-to-reg +8.77 ns) |
| Setup, slow | +1.97 ns, 0 violations (was +3.75; reg-to-reg +1.97 ns) |
| Setup, fast | +5.94 ns (was +5.97; reg-to-reg +12.80 ns) |
| Hold | +0.29 typ, +0.11 fast, +0.42 slow, 0 violations |
| Standard cells | 15,225 (was 14,406), 1,379 flops (was 1,339), 26.0 % utilisation (33.6 % with the macro) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap / max slew | 3 pins per corner (warning only) / 0 violations |
| TT precheck | not run (IrDA not included) |
| GL test | 4/4 pass on `tt_um_proto_emu.nl.v` |

The generalizations add 819 standard cells and 40 flops post-PnR, with 22.4 %
routing utilization and 749.6 mm wirelength. Timing closes with +1.97 ns of
slack at 50 MHz under the slow corner (1.08 V, 125 °C), with 0 DRC, clean LVS,
and 0 antenna violations. Gate-level simulation passes all 4 cocotb tests
against the hardened netlist.

## Eighth harden (2026-10-02, full SBB-02 with IrDA SIR mode)

Same flow and PDK versions (`IHP-Open-PDK` @ `2bbec75`, LibreLane 3.1.0.dev3 in Docker). Includes the complete SBB-02 line coding block: 16-bit Manchester RX period, rising-edge lock edge, HDLC run-polarity bit, CRC-1..32 reflection engine, and the IrDA SIR 3/16 pulse generator (`ir_q`) and pulse decoder (`ir_catch`).

| Check | Result |
|-------|--------|
| Setup, typ | +5.51 ns (was +5.54; reg-to-reg +9.49 ns) |
| Setup, slow | +3.03 ns, 0 violations (was +1.97; reg-to-reg +3.03 ns) |
| Setup, fast | +5.94 ns (was +5.94; reg-to-reg +13.17 ns) |
| Hold | +0.28 typ, +0.10 fast, +0.45 slow, 0 violations |
| Standard cells | 15,190 (was 15,225), 1,381 flops (+2 flops for `ir_q` & `ir_catch`), 25.87 % utilisation (33.52 % with the macro) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap / max slew | 6 pins per corner (warning only) / 11 pins slow corner (warning only) |
| TT precheck | all 9 checks pass (full PDK DRC deck, 172.3 s) |
| GL test | 5/5 pass on `tt_submission/tt_um_proto_emu.v` |

Slow-corner setup slack recovered from +1.97 ns to **+3.03 ns** (+1.06 ns margin gain), confirming the 7th run's variation was placement-induced. The critical path remains the architectural SRAM instruction fetch: `u_sram/A_DOUT[16]` (access delay 5.57 ns) → instruction decode & branch logic → `u_sbb03.u_pc_gen.pc_reg[0]` (`_19106_/D`), closing with +3.03 ns of setup slack. All 9 TT prechecks passed cleanly on `tt_submission/tt_um_proto_emu.gds`, and all 5 cocotb gate-level tests passed on the submission netlist (including `test_irda`).

## Ninth harden (2026-10-05, CAN 2.0B fault confinement, TEC/REC, bus-off, overload & CRC append)

Same flow and PDK versions (`IHP-Open-PDK` @ `2bbec75`, LibreLane 3.1.0.dev3 in Docker). Includes hardware CRC append in SBB-01, CAN frame engine with autonomous edge re-sync, ACK generation and verification, CAN 2.0B / ISO 11898-1 fault confinement with Transmit and Receive Error Counters (`CSR_CAN_TEC`, `CSR_CAN_REC`), Error-Passive state, Bus-Off state with 128-event recovery counter, Overload frame generator, and programmable sample point (`CSR_TIMER_SAMPLE_PT`).

| Check | Result |
|-------|--------|
| Setup, typ | +5.56 ns (was +5.51 ns) |
| Setup, slow | +1.93 ns, 0 violations (was +3.03 ns) |
| Setup, fast | +5.95 ns (was +5.94 ns) |
| Hold | +0.27 typ, +0.10 fast, +0.43 slow, 0 violations |
| Standard cells | 16,739 (was 15,190), 1,510 sequential cells (+129 flops), 35.89 % utilisation (with the macro) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap / max slew | 3 corners (warning only) / slow corner (warning only) |
| TT precheck | all 9 checks pass (full PDK DRC deck, 180.2 s) |
| GL test | 5/5 pass on `tt_submission/tt_um_proto_emu.v` |

All 9 TT prechecks passed cleanly on `tt_submission/tt_um_proto_emu.gds`, and all 5 cocotb gate-level tests passed on the submission netlist.

## Tenth harden (2026-10-05, corrected CAN fault confinement, stuffer timing fix & CAN gate-level signoff)

Built from the corrected CAN fault-confinement replacement (read-only `CSR_CAN_TEC`/`REC`, new status register layout `[5]` bit error, `[6]` error passive, `[7]` bus-off), the stuffer timing fix, and the new gate-level CAN testbench (`test_can_frame_engine`). Flow and PDK versions: `IHP-Open-PDK` @ `2bbec75`, LibreLane 3.1.0.dev3 in Docker.

| Check | Result |
|-------|--------|
| Setup, typ | +5.59 ns (was +5.56 ns; reg-to-reg +9.53 ns) |
| Setup, slow | +3.03 ns, 0 violations (was +1.93 ns; reg-to-reg +3.03 ns) |
| Setup, fast | +5.97 ns (was +5.95 ns; reg-to-reg +13.08 ns) |
| Hold | +0.29 typ, +0.11 fast, +0.43 slow, 0 violations |
| Standard cells | 16,931 (was 16,739), 1,522 sequential cells (+12 flops), 36.10 % utilisation with the macro (28.74 % stdcell) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Wirelength | 858.65 mm (was 848.5 mm) |
| Max cap / max slew | 5 pins per corner (warning only) / 49 pins slow corner (warning only) |
| TT precheck | all 9 checks pass (full PDK DRC deck in 167.3 s) |
| GL test | **6/6 pass** on `tt_submission/tt_um_proto_emu.v` (including `test_can_frame_engine`) |

All 9 TT prechecks passed cleanly on `tt_submission/tt_um_proto_emu.gds`, and all 6 cocotb gate-level tests passed on the submission netlist (including autonomous hardware CRC-15 append and CAN RX frame engine validation).

## Eleventh harden (2026-10-25, Gate G1 frozen RTL signoff — Layer 1 status stream, ISA 2.5 primitives & microcoded CAN 2.0B)

Built from the frozen Gate G1 RTL (Milestone F7): Layer 1 33-bit tagged RX status stream (`CSR_PUSH_RX_STATUS = 0x1F`, dual-write FIFO port with Wolper scoreboard formal signoff), ISA 2.5 generic primitives (`wait until <cond>`, `loop_load_rx`, `CSR_COND_PIN_SEL` internal signals 8–15, `CSR_TIMER_RESYNC = 0x47`, `CSR_IO_ARB_CTRL[3:0]` bit-monitor modes, dedicated event latch `CSR_EVENT_LATCH_CTRL = 0x4B`), decoupled TX auto-FIFO chaining (`CSR_TX_SHIFTER_CTRL[7]`) and tail/CRC chaining (`CSR_TX_FRAME_LEN[7:6]`), removal of fixed-function CAN frame hardware in favor of the unified `can.pasm` transceiver microcode (245 words at F7; 254 words after adding Bus-Off 11-recessive-bit reporting), and timing-path optimizations in `sbb01_galois_crc.sv` (registered `width_mask_q` and split 16-bit equality comparators) and `sbb03_seq.sv` / `sbb03_pc_gen.sv` (unmasked instruction fields into PC/loop units with Shannon-factored `next_fetch_pc`). Flow and PDK versions: `IHP-Open-PDK` @ `2bbec75`, LibreLane 3.1.0.dev3 in Docker.

| Check | Result |
|-------|--------|
| Setup, typ | +5.45 ns (reg-to-reg +8.28 ns, 0 violations) |
| Setup, slow | **+1.20 ns**, 0 violations ($F_{\max} = 53.20\text{ MHz}$ at 1.08 V, 125 °C; reg-to-reg +1.20 ns) |
| Setup, fast | +5.88 ns (reg-to-reg +12.25 ns, 0 violations) |
| Hold | +0.29 ns typ, +0.11 ns fast (+0.106 ns), +0.41 ns slow, 0 violations |
| Standard cells | 18,029 (was 16,931), 1,580 sequential cells (+58 flops), 37.29 % utilisation with the macro (30.07 % stdcell) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean (0 net/device diffs) / 0 (406 antenna cells, 43 inserted diodes) |
| Wirelength | 908.38 mm (was 858.65 mm) |
| Max cap / max slew | 1–2 pins per corner (warning only) / 57 pins slow corner (warning only) |
| TT precheck | all 9 checks pass (0 KLayout DRC errors on `tt_submission/tt_um_jfabienke_proto_emu.gds`, renamed from `tt_um_proto_emu.gds`) |
| GL test | **6/6 pass** on `tt_submission/tt_um_jfabienke_proto_emu.v` (including microcoded CAN 2.0B frame reception with hardware CRC-15 append and tagged Layer 1 RX status word `0x04078010`) |

## Twelfth harden (2026-11-21, `8x4` competition tile allocation — frozen Gate G1 RTL, `32/32` GL cocotb & `9/9` TT precheck)

Re-hardened the exact same frozen Gate G1 RTL (`git diff 18493a2 HEAD -- rtl/` empty) on the confirmed **`8x4`** competition tile allocation (`1724.16 × 710.64 µm`, `tt_block_8x4_pgvdd.def`), keeping identical `u_sram` placement `[3.36, 3.78]`, PDN stripe alignment, and `50 MHz` (`20 ns`) TT-mux IO constraints. Flow and PDK versions: `IHP-Open-PDK` @ `2bbec75`, LibreLane `3.1.0.dev3` in Docker.

| Check | Result |
|-------|--------|
| Die footprint | **`8x4`** (`1724.16 × 710.64 µm`, `tt_block_8x4_pgvdd.def`) |
| Setup, typ | +5.19 ns (reg-to-reg **+9.81 ns**, 0 violations) |
| Setup, slow | **+3.61 ns**, 0 violations ($F_{\max} = 61.02\text{ MHz}$ at 1.08 V, 125 °C; reg-to-reg +3.61 ns — up from +1.20 ns on 6x4) |
| Setup, fast | +5.70 ns (reg-to-reg +13.24 ns, 0 violations) |
| Hold | +0.284 ns typ, +0.106 ns fast, +0.459 ns slow, 0 violations |
| Standard cells | 18,045 (was 18,029), 1,580 sequential cells, **27.94 %** utilisation with the macro (21.92 % stdcell) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean (0 net/device/pin diffs) / 0 (315 antenna cells, 12 inserted diodes) |
| Wirelength | **777.98 mm** (was 908.38 mm on 6x4, −14.4 %) |
| Worst IR drop | 0.134 mV (avg 0.0144 mV at 1.2 V) |
| Max cap / max slew | 1 pin per corner (warning only) / 6 pins slow corner (was 57 on 6x4, warning only) |
| TT precheck | **all 9/9 checks pass** (full KLayout SG13CMOS5L DRC deck 0 errors in 249.74 s; reports saved in `signoff/precheck_results.{md,xml}`) |
| RTL ↔ GL equivalence | **PROVED (unbounded)** via Yosys + ABC `dprove` (`../formal/equiv/check_equiv.sh`, `3,166` latches / `39,343` nodes → equivalent in `17.25 s`) |
| GL test | **32/32 pass** on `tt_submission/tt_um_jfabienke_proto_emu.v` in `142.13 s` (12 baseline + 20/20 post-freeze census protocols) |

Expanding from `6x4` to `8x4` relieved placement congestion around the SRAM-to-sequencer paths, cutting total routed wirelength by 14.4 % (908.38 mm → 777.98 mm), reducing slow-corner max-slew warnings from 57 to 6, and tripling slow-corner setup margin from `+1.20 ns` (`53.20 MHz`) to **`+3.61 ns` (`61.02 MHz`)**. The passing `8x4` submission artifacts (`tt_submission/tt_um_jfabienke_proto_emu.{gds,oas,lef,v}`, `commit_id.json`, `pdk.json`, `resolved.json`, `stats/`) and precheck reports (`signoff/precheck_results.{md,xml}`, `signoff/metrics.json`, `signoff/tt_um_jfabienke_proto_emu_8x4.png`) are committed directly to the repository.

## Thirteenth harden (2026-12-01, `exp/4x4-tile` — compact `4x4` @ `60 MHz`, frozen Gate G1 RTL)

Hardened the exact same frozen Gate G1 RTL (`git diff 18493a2 HEAD -- rtl/` empty) on a compact **`4x4`** tile footprint (`854.40 × 710.64 µm`, `tt_block_4x4_pgvdd.def` — half the `8x4` die area) with target clock **`60 MHz`** (`CLOCK_PERIOD = 16.66 ns` ⇒ `60.024 MHz`, TT-mux 65 % IO delays scaled automatically by `src/base.sdc`), keeping identical `u_sram` placement `[3.36, 3.78]` (`63.68 µm` right-edge core clearance) and PDN stripe alignment. Flow and PDK versions: `IHP-Open-PDK` @ `2bbec75`, LibreLane `3.1.0.dev3` in Docker.

| Check | Result |
|-------|--------|
| Die footprint | **`4x4`** (`854.40 × 710.64 µm`, `tt_block_4x4_pgvdd.def`, `596,662 µm²` core) |
| Clock target | **`60 MHz`** (`CLOCK_PERIOD = 16.66 ns` ⇒ `60.024 MHz`) |
| Setup, typ | **+4.29 ns** (reg-to-reg **+6.46 ns** ⇒ `98.03 MHz`, 0 violations) |
| Setup, slow | **+0.268 ns**, 0 violations ($F_{\max} = 61.01\text{ MHz}$ at 1.08 V, 125 °C; reg-to-reg +0.268 ns) |
| Setup, fast | **+4.72 ns** (reg-to-reg +9.94 ns ⇒ `148.9 MHz`, 0 violations) |
| Hold | +0.287 ns typ, +0.108 ns fast, +0.498 ns slow, 0 violations |
| Standard cells | 17,984 (−61 vs `8x4`), 1,580 sequential cells, **56.44 %** utilisation with the macro (**48.38 %** stdcell) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean (0 net/device/property/pin diffs) / 0 (307 antenna cells, 19 inserted diodes) |
| Wirelength | **773.60 mm** (−4.38 mm vs `8x4`; max net 1,186 µm vs 1,308 µm) |
| Worst IR drop | 0.195 mV (avg 0.0422 mV at 1.2 V) |
| Max cap / max slew | 5 pins per corner (warning only) / 15 pins slow corner (warning only) |
| TT precheck | **all 9/9 checks pass** (`tt_block_4x4_pgvdd.def`, full KLayout SG13CMOS5L DRC deck 0 errors in 143.69 s; reports in `signoff/precheck_results.{md,xml}`) |
| RTL ↔ GL equivalence | **PROVED (unbounded)** via Yosys + ABC `dprove` (`../formal/equiv/check_equiv.sh`, `3,166` latches / `39,343` nodes → equivalent in `21.61 s` ABC / `37 s` wall) |
| GL test | **32/32 pass** on `tt_submission/tt_um_jfabienke_proto_emu.v` in `149.35 s` (12 baseline + 20/20 post-freeze census protocols) |

Die renders saved to `signoff/tt_um_jfabienke_proto_emu_4x4.png` (raw KLayout) and `signoff/tt_um_jfabienke_proto_emu_4x4_annotated.png` (post-P&R SBB module overlay), slow-corner SDF compressed to `tt_submission/tt_um_jfabienke_proto_emu__nom_slow_1p08V_125C.sdf.gz`.

## Hosted precheck (2026-12-23)

The [precheck workflow](../.github/workflows/precheck.yaml) packages the committed GDS, LEF and netlist with Tiny Tapeout's `custom_gds` action, then runs its hosted `ttihp27a` precheck. It does not rebuild the layout.

| Check | Result |
|-------|--------|
| Hosted precheck | **10/10 pass** ([run](https://github.com/jfabienke/jane-street-challenge/actions/runs/51346993175), commit `85fcfaa`), including a Verilog syntax check that our pinned version lacks |
| PDK used by the precheck | `IHP-Open-PDK` @ `e73adb4`, newer than the `2bbec75` used to build the layout |
| File checked | A checksum confirmed it is the GDS in `tt_submission/` |

## Before submission

- **COMPLETED:** Top module renamed to `tt_um_jfabienke_proto_emu` in `info.yaml`, `src/tt_um_proto_emu.sv`, and `test/tb.v`.
- **COMPLETED:** Upgraded `info.yaml` to `tiles: "8x4"`, re-hardened cleanly, passed 9/9 Tiny Tapeout prechecks, proved unbounded RTL↔GL equivalence, passed 32/32 black-box gate-level cocotb tests, and committed the submission GDS/OAS/netlist + precheck reports.
- **COMPLETED (2026-12-01):** Compacted to `tiles: "4x4"` (`854.40 × 710.64 µm`) at `60 MHz` (`16.66 ns`) with zero RTL edits, passed 9/9 TT prechecks, unbounded RTL↔GL `dprove`, `32/32` true `4x4` GL cocotb, `15/15` full preflight, and `60.02 MHz` slow-corner SDF causal perturbation proof, and promoted to `main`.
- The `ttihp27a` GDS action now uses LibreLane `3.1.0rc1`. We keep the pinned `3.1.0.dev3` build, which passes the hosted precheck. To rebuild with another version, re-derive
  `src/pdn_cfg.tcl` from that version's `scripts/openroad/common/pdn_cfg.tcl`
  (delete the `define_pdn_grid -macro` block and its `add_pdn_connect`).

## Credits

`odb_stripes.py`, `odb_sram_diodes.py` and most of
`librelane_plugin_proto_emu.py` come from
[kdp1965/ihp-um-janestreet-prism](https://github.com/kdp1965/ihp-um-janestreet-prism)
(commit 98bb6d8, Apache-2.0), which worked out how to get IHP 1P SRAM
macros through DRC, LVS and the TT precheck on this tile template.
`src/pdn_cfg.tcl` derives from LibreLane (Apache-2.0). `test/ihp_sram/*.v`
are the IHP-Open-PDK behavioural models (Apache-2.0, unmodified).
