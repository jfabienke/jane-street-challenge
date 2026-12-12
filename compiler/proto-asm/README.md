# Rust 64-Bit VLIW Microcode Assembler & Disassembler (`compiler/proto-asm/`)

Two-pass assembler, validator, and round-trip disassembler for the `SBB-03` / `SBB-08` 64-bit horizontal VLIW ISA, emitting Intel/raw `.hex`, binary, Rust, Python, and JSON targets.

## Key Safety Checks & Capabilities

- **Branch delay-slot enforcement:** Compile-time rejection of control transfers (branch/jump/trap/loop) scheduled inside a 1-cycle branch delay slot, with automatic NOP delay-slot checking at program end.
- **VLIW bundle conflict detection:** Rejects simultaneous `IMM`/`IMM_DEST`, shifter, timer, pin, loop, or CSR resource conflicts within a single 64-bit word.
- **100% round-trip disassembly:** Self-checking `disassemble_word` verified across 10,000 random 64-bit words and all 39 instruction variants.
- **Committed protocol library ([`examples/`](examples/)):** **45 `.pasm` sources and 44 committed `.hex` binaries** covering 44 protocol profiles (UART/IrDA, SPI, I²C unrolled/looped, SMBus PEC, 1-Wire, SENT, DMX512, LIN 2.2A, unified 254-word CAN 2.0A/2.0B, 10BASE-T Ethernet, USB 1.1 LS, USB FS 12 Mbit/s, Arm SWD, JTAG, PS/2, 20 post-freeze profiles and eight drawn profiles). The library also includes the symbol trigger and two USB host programs. Every `.hex` is bit-for-bit reproduced by [`compiler/proto-dsl/`](../proto-dsl/README.md) and certified by `Timing_cert`.

## Build & Test (`19/19` Tests)

```sh
cargo test --manifest-path compiler/proto-asm/Cargo.toml
```

ISA specification: [`spec/isa_csr.toml`](../../spec/isa_csr.toml) · [`docs/architecture/SBB-08.md`](../../docs/architecture/SBB-08.md).
