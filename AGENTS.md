# Repository Guidelines

## Project Structure & Module Organization

- `rtl/` contains the frozen Gate `G1` SystemVerilog core (`18493a2`, `git diff 18493a2 HEAD -- rtl/` empty) and composable engine-lets (`sbb01`–`sbb07`); `sim/` contains `64` self-checking SystemVerilog benches (including constrained-random `tb_proto_core_crv.sv` with `36/36` coverage bins and `8` sealed-draw held-out benches), dual-clock RP2040/RP2350 PIO benches, waveform generators (`sim/scope/`), and `sim/run_regress.sh`.
- `compiler/proto-dsl/` is the 3-layer OCaml 5 protocol compiler (`44/44` specs, `41/41` bit-exact `.hex` parity), binary-level static CFG WCET & delay-slot certifier (`Timing_cert`, `41/41` CERTIFIED), and single-source Hardcaml-style `SBB-03` `Cyclesim`/Verilog model (`386/386` `dune test` checks).
- `compiler/proto-asm/` is the Rust 64-bit VLIW assembler/disassembler with delay-slot checks (`42` `.pasm` sources, `41` committed `.hex` images, `19/19` tests).
- `firmware/host-bus/` holds the `#![no_std]` (`thumbv6m-none-eabi`) RP2040/RP2350 PIO host driver, generated ZST typestate session machines, Kani `0.68.0` CBMC proofs (`5/5` harnesses, `307/307` checks), and offline/live TLS 1.3 over emulated 10BASE-T (`40` tests).
- `tools/pemctl/` is the Rust terminal/JSON/Ratatui inspection and verification CLI (`12/12` tests) for live/simulated SPI flash captures (Puya RTL & Winbond W25Q32JV references, clock-drift tolerance) and telemetry.
- `spec/isa_csr.toml` is the single source of truth for ISA and CSR definitions (generating `.svh`, `.ml`, and `.rs` bindings checked by `scripts/gen_isa_csr.py --check`).
- `formal/` holds TLA+ host-bus/FIFO/IRQ models + `68/68` RTL trace replay (`formal/tla/`), Yosys `sat` bounded/unbounded proofs (`formal/sbb02/`, `formal/sbb04/`, `formal/sbb06/`), and unbounded Yosys+ABC `dprove` sequential equivalence proofs (`formal/equiv/check_equiv.sh` for RTL↔`4x4` post-P&R netlist; `formal/equiv/prove_a114_equiv.sh` for sole surviving RTL mutant `A114`).
- `tinytapeout/` holds the `4x4` @ `60 MHz` IHP SG13CMOS5L submission (`tt_um_jfabienke_proto_emu`: committed GDS/OAS/LEF/netlist, `9/9` Tiny Tapeout prechecks in `tinytapeout/signoff/`, `+0.268 ns` slow-corner setup slack @ `16.66 ns` / `61.01 MHz`, `56.44%` total / `48.38%` stdcell util, `32/32` black-box RTL & `GATES=yes` cocotb tests, `60.02 MHz` slow-corner SDF proof).
- `fpga/`, `hardware/tt-proto-wing/`, `tests/golden_vectors/`, and `docs/` hold the `50.143 MHz` Tang Nano 20K FPGA flow (`35/35` live Rigol MHO954 scope captures in `docs/hardware/scope_captures/`, live RP2350 Arm SWD bring-up), Rev A companion PCB, golden vectors, and architecture/verification reports (`docs/project/POST_FREEZE_CENSUS.md`, `docs/reviews/TIMING_CERTIFICATES.md`, `docs/reviews/MUTATION_REPORT.md`).

## Build, Test, and Development Commands

- `git diff 18493a2 HEAD -- rtl/` verifies the Gate `G1` RTL freeze (empty diff across all 25 post-freeze protocols).
- `./sim/run_regress.sh` runs all `56/56` RTL and protocol regression benches using Icarus or Verilator.
- `(cd compiler/proto-dsl && dune test)` runs all `330/330` OCaml compiler, `Timing_cert`, and Hardcaml `SBB-03` `Cyclesim` checks.
- `cargo test --manifest-path compiler/proto-asm/Cargo.toml` tests the Rust VLIW assembler (`19/19`).
- `cargo test --manifest-path firmware/host-bus/Cargo.toml` tests the host driver (`38` unit + `2` offline TLS 1.3 / padding e2e tests); `cargo check --manifest-path firmware/host-bus/Cargo.toml --no-default-features --target thumbv6m-none-eabi` checks bare-metal Cortex-M0+ compilation.
- `cargo test --manifest-path tools/pemctl/Cargo.toml` tests the `pemctl` CLI/JSON/TUI inspector (`12/12`).
- `make -C tinytapeout check-sync` checks RTL synchronization; `uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test` (and with `GATES=yes`) runs all `32/32` black-box cocotb tests.
- `./formal/equiv/check_equiv.sh` proves unbounded RTL↔`4x4` GL sequential equivalence; `./formal/equiv/prove_a114_equiv.sh` proves `A114` unbounded equivalence.
- `python3 scripts/run_mutations.py --fw-mutants` runs the isolated preflight mutation suite (`12/12` RTL + `31/31` FW = `43/43 = 100.0%`); `--all --fw-mutants` runs the full suite (`131/132` RTL + `31/31` FW = `162/163`, `162/162 = 100.0%` non-equivalent).
- `python3 scripts/gen_evidence_manifest.py --check` verifies [`docs/project/EVIDENCE_MANIFEST.json`](docs/project/EVIDENCE_MANIFEST.json) against live repo artifacts (RTL freeze diff, `4x4` @ `60 MHz` signoff metrics/SHA-256s, `36` OCaml specs, `33` `.hex`/cert entries, `56` SV benches, `32` cocotb tests, `35` scope capture triplets, and formal proofs).
- `./scripts/preflight.sh` (`--fast` or `--full`) runs the unified release preflight gate across every flow above.

## Coding Style & Naming Conventions

Follow the surrounding code's indentation and conventions in each language. Use Rust's standard formatting (`cargo fmt --manifest-path <path>/Cargo.toml`) and descriptive snake_case names. Keep SystemVerilog modules and testbenches consistent with existing `sbbNN_*` and `tb_*.sv` names. Keep protocol assembly examples in `compiler/proto-asm/examples/` with matching `.pasm` and `.hex` names where applicable.

## Testing Guidelines

Run the relevant language tests and RTL regressions for each change. Add focused self-checking benches or tests alongside existing ones, and update golden vectors when protocol behavior changes. Rust integration tests live under each crate's `tests/`; OCaml tests live in `compiler/proto-dsl/test/`. Document any hardware, simulator, or toolchain requirements for tests that cannot run locally.

## Commit & Pull Request Guidelines

Recent commits use scoped, imperative subjects such as `test(host-bus): add ...` and `docs(readme): rewrite ...`. Follow that pattern when practical. Describe the behavior changed, affected components, and validation performed in pull requests; link relevant issues and include hardware or waveform evidence when useful.

## Generated Sources & Hardware

Treat `spec/isa_csr.toml` as the authoritative ISA/CSR definition and keep generated language bindings synchronized. The README describes `rtl/` as frozen at Gate G1; coordinate changes to it carefully and check Tiny Tapeout synchronization.

## Verification & Agent Discipline

- **Black-box gate-level tests:** Shared RTL and post-P&R cocotb tests in `tinytapeout/test/test.py` must interact exclusively through the top-level Tiny Tapeout pins (`ui_in`, `uo_out`, `uio_*`, `clk`, `rst_n`, `ena`) and host-bus commands. Avoid internal hierarchy probes below `dut.user_project` so the same suite validates both RTL and `GATES=yes` netlists without modification.
- **Preserve ratified specifications:** Never loosen `spec/isa_csr.toml`, protocol timing requirements, or test assertions merely to make a failing check pass. Intentional specification changes require an explicit decision record and synchronized updates across bindings and verification.
- **Keep verification history append-only:** Record new hardening, timing, or regression runs as new entries that supersede earlier results rather than erasing previous records.
- **Attribute every hardware metric to its flow:** State the exact toolchain and stage (such as Yosys generic synthesis, LibreLane IHP SG13CMOS5L post-P&R, or FPGA nextpnr/Gowin) alongside every cell count, utilization, or Fmax number, and surface cross-flow discrepancies explicitly.
- **Back protocol claims with executable artifacts:** List a protocol as supported only when a committed `.pasm`/`.hex` program passes automated self-checking simulation against an independent reference model or golden vector (or live hardware capture).
