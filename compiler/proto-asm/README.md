# Rust 64-Bit VLIW Microcode Assembler & Disassembler (`compiler/proto-asm/`)

Two-pass assembler, validator, and round-trip disassembler for the `SBB-03` / `SBB-08` 64-bit horizontal VLIW ISA, emitting Intel/raw `.hex`, binary, Rust, Python, and JSON targets.

## Key Safety Checks & Capabilities

- **Branch delay-slot enforcement:** Compile-time rejection of control transfers (branch/jump/trap/loop) scheduled inside a 1-cycle branch delay slot, with automatic NOP delay-slot checking at program end.
- **VLIW bundle conflict detection:** Rejects simultaneous `IMM`/`IMM_DEST`, shifter, timer, pin, loop, or CSR resource conflicts within a single 64-bit word.
- **100% round-trip disassembly:** Self-checking `disassemble_word` verified across 10,000 random 64-bit words and all 39 instruction variants.
- The [example library](examples/) contains **63 `.pasm` sources and 62 committed `.hex` images**. The [OCaml compiler](../proto-dsl/README.md) reproduces all 62 images byte for byte. Each passes the [timing and control-flow checks](../../docs/reviews/TIMING_CERTIFICATES.md).

## Assemble and disassemble

Run these from the repository root. Without `-o`, output goes to the terminal.

```sh
cargo run -q --locked --manifest-path compiler/proto-asm/Cargo.toml -- compiler/proto-asm/examples/apa102.pasm -o /tmp/apa102.hex
cargo run -q --locked --manifest-path compiler/proto-asm/Cargo.toml -- --disasm /tmp/apa102.hex
```

Use `--format` for `hex`, `bin`, `rust`, `python` or `json`. To load an edited program into the simulated chip, follow [Change a program](../../docs/BUILD.md#change-a-program). [SBB-08](../../docs/architecture/SBB-08.md) describes the instruction word and delay-slot rules.

## Build & Test (`19/19` Tests)

```sh
cargo test --manifest-path compiler/proto-asm/Cargo.toml
```

ISA specification: [`spec/isa_csr.toml`](../../spec/isa_csr.toml) · [`docs/architecture/SBB-08.md`](../../docs/architecture/SBB-08.md).
