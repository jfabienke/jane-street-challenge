# OCaml 5 Protocol Compiler, Static Timing Certifier & Hardcaml `SBB-03` (`compiler/proto-dsl/`)

Three-layer typed OCaml EDSL that compiles one declarative protocol specification into:
1. **ASIC microcode & CSR tables** (64-bit `SBB-03` VLIW `.pasm` / `.hex` + `.csr.json`),
2. **RP2040/RP2350 PIO transport** (`--out-pio` / `--asic-vs-pio`), and
3. **`#![no_std]` Rust host firmware** (Zero-Sized Typestate session machines, zero-copy `u32` FIFO codecs, and Kani CBMC proof harnesses emitted to [`firmware/host-bus/src/generated_host.rs`](../../firmware/host-bus/src/generated_host.rs)).

## Key Modules (`lib/`)

| File | Purpose |
|---|---|
| [`specs.ml`](lib/specs.ml), [`specs_wave1.ml`](lib/specs_wave1.ml), [`specs_wave2.ml`](lib/specs_wave2.ml), [`specs_wave3.ml`](lib/specs_wave3.ml), [`specs_held_out.ml`](lib/specs_held_out.ml), [`specs_usb_host.ml`](lib/specs_usb_host.ml) | **47 specifications** (16 baseline + 20 census + 8 drawn profiles + symbol trigger + two USB hosts), reproducing all **44/44 committed `.hex` binaries bit-for-bit** |
| [`ast.ml`](lib/ast.ml), [`units.ml`](lib/units.ml), [`lower.ml`](lib/lower.ml) | Phantom-typed physical units, delay-slot-safe VLIW/control-flow IR, horizontal VLIW bundler (`--optimize`), and multi-target emitters |
| [`check.ml`](lib/check.ml) | 12 compile-time wire, tier-legality, TLA+ F1/F2/F3 host-contract, and timing-deadline checks |
| [`timing_cert.ml`](lib/timing_cert.ml) | Whole-program binary-level static CFG WCET & delay-slot certifier (**44/44 committed `.hex` binaries CERTIFIED**: `0` late paced edges, `0` illegal delay slots, `0` OOB branches — report in [`docs/reviews/TIMING_CERTIFICATES.md`](../../docs/reviews/TIMING_CERTIFICATES.md)) |
| [`sbb03_hardcaml.ml`](lib/sbb03_hardcaml.ml) | Self-contained typed OCaml `Signal`/`Reg`/`Cyclesim`/`Waveterm` model of `SBB-03` (zero external Hardcaml OPAM deps), driving both OCaml `Cyclesim` (`250/250` cycles vs. `rtl/sbb03_seq/sbb03_seq.sv`) and emitted Verilog [`sim/regress/sbb03_seq_hardcaml.v`](../../sim/regress/sbb03_seq_hardcaml.v) (`1,657/1,657` cycles in `tb_sbb03_hardcaml_equiv.sv`) |
| [`golden.ml`](lib/golden.ml), [`isa_csr.ml`](lib/isa_csr.ml) | Spec-level golden model / mutation checker and generated ISA/CSR bindings from [`spec/isa_csr.toml`](../../spec/isa_csr.toml) |

## Run Tests (`408/408` Checks)

```sh
(cd compiler/proto-dsl && dune test)
```

Design docs: [`docs/plans/OCAML-DSL.md`](../../docs/plans/OCAML-DSL.md), [`docs/plans/P4-HARDCAML-SBB03.md`](../../docs/plans/P4-HARDCAML-SBB03.md), [`docs/reviews/TIMING_CERTIFICATES.md`](../../docs/reviews/TIMING_CERTIFICATES.md).
