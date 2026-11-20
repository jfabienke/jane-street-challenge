# Repository Guidelines

## Project Structure & Module Organization

- `rtl/` contains the frozen Gate G1 SystemVerilog core and building blocks; `sim/` contains self-checking benches and regression scripts.
- `compiler/proto-dsl/` is the OCaml protocol compiler and Hardcaml model; `compiler/proto-asm/` is the Rust assembler, with examples and integration tests.
- `firmware/host-bus/` holds the Rust host driver and its tests. `spec/isa_csr.toml` is the source of truth for ISA and CSR definitions.
- `tests/golden_vectors/` contains protocol vectors; `formal/` contains formal models and proofs. `tinytapeout/`, `fpga/`, `hardware/`, and `synth/` hold implementation and hardware-flow artifacts. See `docs/` for design documentation.

## Build, Test, and Development Commands

- `./sim/run_regress.sh` runs the RTL and protocol regression benches using Icarus or Verilator.
- `(cd compiler/proto-dsl && dune test)` tests the OCaml compiler and Hardcaml model.
- `cargo test --manifest-path compiler/proto-asm/Cargo.toml` tests the assembler.
- `cargo test --manifest-path firmware/host-bus/Cargo.toml` tests the host driver, including the offline end-to-end test.
- `cargo check --manifest-path firmware/host-bus/Cargo.toml --no-default-features --target thumbv6m-none-eabi` checks the bare-metal build.
- `make -C tinytapeout check-sync` checks RTL synchronization; the root README documents cocotb, gate-level, and formal commands and their dependencies.
- `./scripts/preflight.sh` (`--fast` or `--full`) runs the unified release preflight gate (sync, submission netlist check, Rust, OCaml, RTL regressions, RTL + `GATES=yes` cocotb, and `scripts/run_mutations.py`).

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
