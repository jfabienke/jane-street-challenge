# Single-Source ISA & CSR Specification (`spec/`)

[`isa_csr.toml`](isa_csr.toml) is the authoritative definition of the 64-bit `SBB-03` VLIW instruction encoding, condition codes, and 128-byte `SBB-07` CSR register map.

## Generated Bindings

[`scripts/gen_isa_csr.py`](../scripts/gen_isa_csr.py) generates synchronized bindings across all three implementation languages from `spec/isa_csr.toml`:

- **SystemVerilog:** `rtl/include/` (and synced into `tinytapeout/src/`)
- **OCaml:** [`compiler/proto-dsl/lib/isa_csr.ml`](../compiler/proto-dsl/lib/isa_csr.ml)
- **Rust:** [`firmware/host-bus/src/csr.rs`](../firmware/host-bus/src/csr.rs) and `compiler/proto-asm/`

## Verify Synchronization

```sh
python3 scripts/gen_isa_csr.py --check
```

See [`docs/architecture/SBB-07.md`](../docs/architecture/SBB-07.md) and [`docs/architecture/SBB-08.md`](../docs/architecture/SBB-08.md) for register semantics and microcode ISA documentation.
