# Tiny Tapeout submission tree: `tt_um_proto_emu`

This directory is laid out as the root of a repository generated from
[TinyTapeout/ttihp-verilog-template](https://github.com/TinyTapeout/ttihp-verilog-template/tree/cmos5l)
(branch `cmos5l`, IHP SG13CMOS5L). Copy it over a fresh template checkout
with `make export DEST=<checkout>` and push; the template's GitHub Actions
(`gds`, `precheck`, `gl_test`, `test`, `docs`) then run unchanged.

| Path | What it is |
|------|------------|
| `info.yaml` | 6x4 tiles, 50 MHz, top `tt_um_proto_emu`, source list, pinout |
| `src/tt_um_proto_emu.sv` | TT top: reset synchronizer, `proto_core`, IHP 256x64 SRAM instance `u_sram` |
| `src/sram_256x64_bb.v` | SRAM black box for synthesis, lint and the TT port check (empty under `SIM`) |
| `src/*.sv`, `src/proto_defs.svh` | Copies of `../rtl` made by `make sync`; do not edit here |
| `src/config.json` | LibreLane config: macro placement, halo, PDN, signoff switches |
| `src/pdn_cfg.tcl` | LibreLane 3.1.0.dev3 PDN script minus the per-macro grid |
| `src/base.sdc` | 50 MHz constraints with the TT-mux IO model |
| `librelane_plugin_proto_emu.py` | Project steps: SRAM power stripes, SRAM pin diodes, netgen JSON fix |
| `odb_stripes.py`, `odb_sram_diodes.py` | OpenDB scripts for those steps (vendored, see Credits) |
| `test/` | cocotb smoke test, RTL and gate level; PDK SRAM model vendored in `test/ihp_sram/` |
| `docs/info.md` | Datasheet text |

The three plugin files must stay at the repository root: LibreLane imports
`librelane_plugin_*` modules from the working directory, and both the GDS
action and `tt_tool.py --harden` run from the root.

## Floorplan

- Die 1289.28 x 710.64 um (6x4), core from (2.88, 3.78). All 43 TT signal
  pins are Metal4 stubs on the top edge, x 29.76 to 191.04.
- `u_sram` (784.48 x 118.78 um) sits flush left on the bottom rows at
  (3.36, 3.78), orientation `FS`, so its Metal2 pin row faces up into the
  logic at y = 122.56. The logic places above it; about 590 um of rows
  separate the SRAM pins from the TT pins, and the right 500 um of the
  bottom band stays free for SBB-02/04/06.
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

`CLOCK_PERIOD` 20 ns. `src/base.sdc` reads LibreLane's base SDC, then applies
the TT-mux IO model: inputs arrive at 65 % of the period (13 ns), outputs are
due 7 ns after the edge, `rst_n` 1.5 ns, plus the duty-cycle uncertainty for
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
make tools pdk       # once: tt-support-tools (ihp-sg13cmos5l) into ./tt, PDK at the CI revision
make harden          # needs Docker; about 55 min on 2 cores, detailed routing dominates
```

`make harden` runs exactly what the GDS action runs (`tt_tool.py
--create-user-config --ihp`, then `--harden --ihp` with LibreLane
3.1.0.dev3 in Docker). Results land in `runs/wokwi/`.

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

## Before submission

- Rename the top module to include your GitHub handle
  (`tt_um_<handle>_proto_emu`) in `info.yaml`, `src/tt_um_proto_emu.sv`
  and `test/tb.v`.
- If the TT GDS action moves to another LibreLane version, re-derive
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
