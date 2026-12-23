# ProtoSeq documentation

[SPI flythrough (28 s)](https://jfabienke.github.io/jane-street-challenge/silicon.mp4) · [USB flythrough with VLIW overlay (35 s)](https://jfabienke.github.io/jane-street-challenge/usb.mp4) · [Rust, Pico PIO and 10BASE-T (59 s)](https://protoseq.arqitekta.com/watch/ethernet) · [Reproduce the simulations and renders](../sim/flythrough/README.md)

**Start here:** [Protocols and evidence](PROTOCOLS.md) · [Verification](VERIFICATION.md) · [Toolchain, chip and Wing](IMPLEMENTATION.md) · [Build and reproduce](BUILD.md)

| Folder | Contents |
|---|---|
| [project/](project/) | The challenge brief ([JANE_STREET_CHALLENGE.md](project/JANE_STREET_CHALLENGE.md)), machine-readable evidence index ([EVIDENCE_MANIFEST.json](project/EVIDENCE_MANIFEST.json)), pre-registered 20/20 post-freeze census ([POST_FREEZE_CENSUS.md](project/POST_FREEZE_CENSUS.md)), [sealed draw](project/HELD_OUT_ROUND.md), [blind ISA trial](project/BLIND_ISA_TRIAL.md), [ROADMAP.md](project/ROADMAP.md), [STRETCH_GOALS.md](project/STRETCH_GOALS.md), and the session log [TIMELOG.md](project/TIMELOG.md) |
| [architecture/](architecture/) | Requirements ([ARS.md](architecture/ARS.md)), architecture ([ADD.md](architecture/ADD.md)), production scaling writeup ([SCALING_UP.md](architecture/SCALING_UP.md)), and the building-block specs SBB-01 to SBB-09 |
| [hardware/](hardware/) | Live hardware bring-up and characterization reports: Arm SWD (`ADIv6`) Tang Nano 20K → Adafruit Metro RP2350 ([SWD-RP2350-BRINGUP.md](hardware/SWD-RP2350-BRINGUP.md)), cut-off cable bring-up for USB & 10BASE-T ([CUT-CABLE-TESTING.md](hardware/CUT-CABLE-TESTING.md)), and **44/44 live Rigol MHO954 oscilloscope verification captures** across all baseline protocols, JTAG, 20 ns glitcher, 18 wire-driving census profiles, eight drawn profiles and the symbol trigger ([SCOPE-VERIFICATION.md](hardware/SCOPE-VERIFICATION.md), `.png`/`.csv`/`.compare.json` triplets in [hardware/scope_captures/](hardware/scope_captures/)) |
| [plans/](plans/) | Implementation plans: foundations, 10BASE-T, the OCaml DSL and its amendments, Hardcaml `SBB-03` (`P4-HARDCAML-SBB03.md`), and upper-layer Rust typestates (`UPPER-LAYER-TYPESTATE.md`) |
| [reviews/](reviews/) | [USB verification and validation case study](VERIFICATION.md#full-speed-usb-verification-and-validation-case-study) and [before-and-after replay](reviews/SDF_TIMING_FEASIBILITY.md#replay-the-failure-on-frozen-rtl), architecture reviews `REVIEW-1` to `REVIEW-7`, [static timing certificates](reviews/TIMING_CERTIFICATES.md), [post-route timing results](reviews/SDF_TIMING_FEASIBILITY.md) and [mutation report](reviews/MUTATION_REPORT.md) |
| [claude/](claude/) | Design assessment, design principles, TLA+ validation and TT hardening notes, plus patches in [outputs/](claude/outputs/) |
| [references/](references/) | Background notes, with links to vendor documentation |
