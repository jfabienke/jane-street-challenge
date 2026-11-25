# ProtoSeq documentation

| Folder | Contents |
|---|---|
| [project/](project/) | The challenge brief ([JANE_STREET_CHALLENGE.md](project/JANE_STREET_CHALLENGE.md)), machine-readable evidence index ([EVIDENCE_MANIFEST.json](project/EVIDENCE_MANIFEST.json)), pre-registered 20/20 post-freeze census ([POST_FREEZE_CENSUS.md](project/POST_FREEZE_CENSUS.md)), [ROADMAP.md](project/ROADMAP.md), [STRETCH_GOALS.md](project/STRETCH_GOALS.md), and the session log [TIMELOG.md](project/TIMELOG.md) |
| [architecture/](architecture/) | Requirements ([ARS.md](architecture/ARS.md)), architecture ([ADD.md](architecture/ADD.md)), production scaling writeup ([SCALING_UP.md](architecture/SCALING_UP.md)), and the building-block specs SBB-01 to SBB-09 |
| [hardware/](hardware/) | Live hardware bring-up and characterization reports: Arm SWD (`ADIv6`) Tang Nano 20K → Adafruit Metro RP2350 ([SWD-RP2350-BRINGUP.md](hardware/SWD-RP2350-BRINGUP.md)), cut-off cable bring-up for USB & 10BASE-T ([CUT-CABLE-TESTING.md](hardware/CUT-CABLE-TESTING.md)), and **35/35 live Rigol MHO954 oscilloscope verification captures** across all baseline protocols, JTAG, 20 ns glitcher, and 18/20 wire-driving post-freeze census protocols ([SCOPE-VERIFICATION.md](hardware/SCOPE-VERIFICATION.md), `.png`/`.csv`/`.compare.json` triplets in [hardware/scope_captures/](hardware/scope_captures/)) |
| [plans/](plans/) | Implementation plans: foundations, 10BASE-T, the OCaml DSL and its amendments, Hardcaml `SBB-03` (`P4-HARDCAML-SBB03.md`), and upper-layer Rust typestates (`UPPER-LAYER-TYPESTATE.md`) |
| [reviews/](reviews/) | Architecture review rounds `REVIEW-1` to `REVIEW-7`, binary-level static CFG timing certificates ([TIMING_CERTIFICATES.md](reviews/TIMING_CERTIFICATES.md), `33/33` CERTIFIED), and RTL/firmware mutation report ([MUTATION_REPORT.md](reviews/MUTATION_REPORT.md), `162/162 = 100%` non-equivalent killed) |
| [claude/](claude/) | Design assessment, design principles, TLA+ validation and TT hardening notes, plus patches in [outputs/](claude/outputs/) |
| [references/](references/) | Vendor and background reference material |
