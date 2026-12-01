# CLAUDE.md

See [`AGENTS.md`](AGENTS.md) for full repository rules, module organization, build/test commands, and verification discipline.

## Quick Orientation

- **Submission Overview:** [`README.md`](README.md) — frozen Gate `G1` (`18493a2`) 64-bit VLIW protocol emulator ASIC (`tt_um_jfabienke_proto_emu`) hardened on `4x4` IHP 130nm SG13CMOS5L at `60 MHz` (`+0.268 ns` slow setup slack @ `16.66 ns` / `61.01 MHz`, `56.44%` total / `48.38%` stdcell util, `0` DRC/LVS/antenna, `9/9` Tiny Tapeout prechecks).
- **Post-Freeze Flexibility Proof:** `git diff 18493a2 HEAD -- rtl/` is empty across **36 verified protocols** (16 baseline + **20/20** pre-registered post-freeze census in [`docs/project/POST_FREEZE_CENSUS.md`](docs/project/POST_FREEZE_CENSUS.md)), all backed by OCaml specs ([`compiler/proto-dsl/`](compiler/proto-dsl/README.md)), `Timing_cert` (`33/33` `.hex` certified in [`docs/reviews/TIMING_CERTIFICATES.md`](docs/reviews/TIMING_CERTIFICATES.md)), `56/56` SV benches ([`sim/`](sim/README.md)), `32/32` `4x4` `GATES=yes` cocotb tests ([`tinytapeout/`](tinytapeout/README.md)), and `35/35` live Tang Nano 20K + Rigol MHO954 scope captures ([`docs/hardware/SCOPE-VERIFICATION.md`](docs/hardware/SCOPE-VERIFICATION.md)).
- **Formal & Mutation Proofs:** [`formal/README.md`](formal/README.md) (TLA+ `68/68` replay, Yosys `sat` on `SBB-02/04/06`, unbounded Yosys+ABC `dprove` RTL↔`4x4` GL & `A114` mutant equivalence, Kani `0.68.0` `307/307` CBMC checks) and [`docs/reviews/MUTATION_REPORT.md`](docs/reviews/MUTATION_REPORT.md) (`162/162 = 100.0%` non-equivalent mutants killed).
- **Machine-Readable Evidence Index:** [`docs/project/EVIDENCE_MANIFEST.json`](docs/project/EVIDENCE_MANIFEST.json) (checked deterministically against live repo artifacts via `python3 scripts/gen_evidence_manifest.py --check`).
- **Single-Command Verification:** `./scripts/preflight.sh --full` (or `--fast` for CI-speed checks).
- **Subfolder Guides:** Core directories carry focused `README.md` guides (`spec/`, `compiler/proto-dsl/`, `compiler/proto-asm/`, `firmware/host-bus/`, `tools/pemctl/`, `formal/`, `sim/`, `tinytapeout/`, `fpga/`, `hardware/tt-proto-wing/`, `docs/`); `rtl/` is intentionally untouched (`git diff 18493a2 HEAD -- rtl/` empty) to preserve the Gate `G1` silicon freeze.
