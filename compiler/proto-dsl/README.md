# OCaml 5 Protocol Compiler, Static Timing Certifier & Hardcaml `SBB-03` (`compiler/proto-dsl/`)

Three-layer typed OCaml EDSL that compiles one declarative protocol specification into:
1. **ASIC microcode & CSR tables** (64-bit `SBB-03` VLIW `.pasm` / `.hex` + `.csr.json`),
2. **RP2040/RP2350 PIO host-bus configuration** (the `transport` field of `--out-csr`), and
3. **`#![no_std]` Rust host firmware** (Zero-Sized Typestate session machines, zero-copy `u32` FIFO codecs, and Kani CBMC proof harnesses emitted to [`firmware/host-bus/src/generated_host.rs`](../../firmware/host-bus/src/generated_host.rs)).

## Choosing a backend

All 65 specifications use the [shared bus](../../firmware/pico-bridge/) to load the sequencer. The Rust output selects concrete codec types from [host-bus](../../firmware/host-bus/src/codecs/) and includes the profile clock and CSR writes. Only profiles with a dedicated [standalone program](lib/lanes.ml) can use `--out-pio`. The compiler rejects unknown lane contracts before touching the requested output files.

From this directory, inspect the [matrix](../../firmware/pico-bridge/PROTOCOLS.md) or generate the SPI lane and the corresponding ASIC settings.

```sh
dune exec proto-dsl -- --asic-vs-pio
dune exec proto-dsl -- --spec spi_flash --out-pio /tmp/spi.pio --out-csr /tmp/spi.json
```

From the repository root, install the `thumbv6m-none-eabi` Rust target and run `python3 scripts/check_protocol_backends.py`. Add `--write` after changing specifications to refresh the matrix, the Pico catalog and the generated host module. The check assembles every VLIW program, compares the 62 stored images, type-checks all 65 Rust modules, assembles and replays the 14 standalone lanes and checks the other 51 reject standalone emission.

## Key Modules (`lib/`)

| File | Purpose |
|---|---|
| [`specs.ml`](lib/specs.ml), [`specs_wave1.ml`](lib/specs_wave1.ml), [`specs_wave2.ml`](lib/specs_wave2.ml), [`specs_wave3.ml`](lib/specs_wave3.ml), [`specs_held_out.ml`](lib/specs_held_out.ml), [`specs_usb_host.ml`](lib/specs_usb_host.ml), [`specs_wave4.ml`](lib/specs_wave4.ml), [`specs_wave5.ml`](lib/specs_wave5.ml), [`specs_blind_trial.ml`](lib/specs_blind_trial.ml) | **65 specifications** covering [62 profiles](../../README.md#2-verified-protocols-and-line-coding-modes), a symbol trigger and two USB hosts. The compiler reproduces all **62 committed `.hex` images** byte for byte. |
| [`ast.ml`](lib/ast.ml), [`units.ml`](lib/units.ml), [`lower.ml`](lib/lower.ml) | Phantom-typed physical units, delay-slot-safe VLIW/control-flow IR, horizontal VLIW bundler (`--optimize`), and multi-target emitters |
| [`check.ml`](lib/check.ml) | 12 compile-time wire, tier-legality, TLA+ F1/F2/F3 host-contract, and timing-deadline checks |
| [`timing_cert.ml`](lib/timing_cert.ml) | Whole-program binary-level static CFG WCET & delay-slot certifier (**62/62 committed `.hex` binaries CERTIFIED**: `0` late paced edges, `0` illegal delay slots, `0` OOB branches — report in [`docs/reviews/TIMING_CERTIFICATES.md`](../../docs/reviews/TIMING_CERTIFICATES.md)) |
| [`sbb03_hardcaml.ml`](lib/sbb03_hardcaml.ml) | Self-contained typed OCaml `Signal`/`Reg`/`Cyclesim`/`Waveterm` model of `SBB-03` (zero external Hardcaml OPAM deps), driving both OCaml `Cyclesim` (`250/250` cycles vs. `rtl/sbb03_seq/sbb03_seq.sv`) and emitted Verilog [`sim/regress/sbb03_seq_hardcaml.v`](../../sim/regress/sbb03_seq_hardcaml.v) (`1,657/1,657` cycles in `tb_sbb03_hardcaml_equiv.sv`) |
| [`golden.ml`](lib/golden.ml), [`isa_csr.ml`](lib/isa_csr.ml) | Spec-level golden model / mutation checker and generated ISA/CSR bindings from [`spec/isa_csr.toml`](../../spec/isa_csr.toml) |

## Run Tests (`537/537` Checks)

```sh
(cd compiler/proto-dsl && dune test)
```

Design docs: [`docs/plans/OCAML-DSL.md`](../../docs/plans/OCAML-DSL.md), [`docs/plans/P4-HARDCAML-SBB03.md`](../../docs/plans/P4-HARDCAML-SBB03.md), [`docs/reviews/TIMING_CERTIFICATES.md`](../../docs/reviews/TIMING_CERTIFICATES.md).
