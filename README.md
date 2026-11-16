# Protocol Emulator ASIC

An open-source, microcoded serial-protocol emulator for the
[Jane Street Protocol Emulator ASIC Competition](https://blog.janestreet.com/protocol-emulator-asic-competition/),
targeting the IHP 130 nm CMOS5L Tiny Tapeout shuttle (6x4 tiles, 50 MHz).
Submission deadline: January 18, 2027.

Instead of fixed UART, SPI and I2C blocks, the chip runs protocols as
microcode: a 64-bit VLIW sequencer with branch delay slots drives a
shift/CRC datapath, line coders, fractional-N timers and an I/O crossbar,
with programs stored in a 256x64 SRAM macro. A companion RP2040/RP2350
running Embassy async Rust handles framing and sessions over a parallel
nibble host bus.

```
 RP2040 / RP2350 (Embassy Rust, PIO + DMA)
            │  ui_in / uo_out host bus, IRQ, DREQ
            ▼
 ┌───────────────────────────────────────────────┐
 │ SBB-07 host bus + CSRs   SBB-06 TX/RX FIFOs   │
 │ SBB-03 VLIW sequencer    SBB-05 timers, frac-N│
 │ SBB-01 shift + CRC       SBB-02 line coding   │
 │ SBB-04 I/O crossbar      256x64 SRAM microcode│
 └───────────────────────────────────────────────┘
            │  uio[7:0]
            ▼
 UART · SPI · I2C · SMBus · CAN 2.0B · 10BASE-T · LIN · 1-Wire · DMX512 · SENT
```

## Status

- **RTL** is frozen at Gate G1 (2026-10-25). The eleventh harden passes the
  TT precheck with 18,029 standard cells, +1.20 ns setup slack at the slow
  corner, clean DRC/LVS, and 6/6 gate-level tests
  ([tinytapeout/README.md](tinytapeout/README.md)).
- **Simulation**: 28 self-checking regression benches in `sim/regress/`.
- **FPGA**: runs on a Tang Nano 20K at 50.143 MHz, with hardware demos in
  `scripts/`.
- **Formal**: TLA+ models of the host bus with RTL replay (`formal/tla/`), plus
  SymbiYosys proofs for SBB-02 and SBB-06.
- **Toolchain**: the Rust microcode assembler `proto-asm`, and the OCaml
  protocol-spec compiler `proto-dsl`. Its milestone status is in
  [docs/plans/OCAML-DSL.md](docs/plans/OCAML-DSL.md) §11.

## Repository layout

| Path | Contents |
|---|---|
| [`rtl/`](rtl/) | SystemVerilog source: `proto_core.sv` and the building blocks `sbb01`–`sbb07` |
| [`tinytapeout/`](tinytapeout/) | Tiny Tapeout submission tree: top module, LibreLane config, cocotb tests, harden reports |
| [`fpga/`](fpga/) | Tang Nano 20K wrapper, constraints and open-source Gowin flow |
| [`sim/`](sim/) | Regression benches and runner |
| [`formal/`](formal/) | TLA+ models and SymbiYosys harnesses |
| [`compiler/proto-asm/`](compiler/proto-asm/) | Rust microcode assembler and disassembler, with `.pasm` protocol programs in `examples/` |
| [`compiler/proto-dsl/`](compiler/proto-dsl/) | OCaml protocol-spec front end that generates `.pasm`, CSR tables and Layer-1 host code |
| [`firmware/host-bus/`](firmware/host-bus/) | `no_std` Rust host-bus driver, PIO program, Layer-1 frame stream, CAN fault confinement |
| [`spec/isa_csr.toml`](spec/isa_csr.toml) | Single source for the ISA and CSR map; `scripts/gen_isa_csr.py` generates the per-language copies |
| [`tests/`](tests/) | Golden vectors and Python reference oracles |
| [`scripts/`](scripts/) | Code generators and FPGA hardware demos |
| [`synth/`](synth/), [`tech/`](tech/) | Per-block Yosys scripts and IHP SG13G2 technology files |
| [`docs/`](docs/) | Requirements (ARS), architecture (ADD), block specs SBB-01–09, plans, reviews, roadmap and time log ([index](docs/README.md)) |

## Getting started

Simulation (Icarus Verilog 12+ or Verilator):

```sh
sim/run_regress.sh
```

Microcode assembler and host-bus driver (Rust stable):

```sh
cd compiler/proto-asm && cargo test
cargo run --release -- examples/uart_tx.pasm
cd ../../firmware/host-bus && cargo test
```

Protocol-spec compiler (OCaml 5 and dune 3.16):

```sh
cd compiler/proto-dsl && dune test   # also assembles the generated .pasm with proto-asm
dune exec -- proto-dsl --spec uart_tx --out-pasm uart_tx.pasm
```

FPGA bitstream (Yosys, nextpnr-himbaechel, apicula): `make -C fpga`.
ASIC flow: `make -C tinytapeout test` for cocotb, and `make -C tinytapeout harden`,
which needs Docker. The hardware demos in `scripts/` currently depend on a
separate `tang-nano` BL616 bridge repository.

## Documentation

Start with the [competition brief](docs/project/JANE_STREET_CHALLENGE.md), then
the [requirements (ARS)](docs/architecture/ARS.md) and
[architecture (ADD)](docs/architecture/ADD.md). Each hardware block has its own
spec, from [SBB-01](docs/architecture/SBB-01.md) to
[SBB-09](docs/architecture/SBB-09.md). Progress is tracked in the
[roadmap](docs/project/ROADMAP.md) and [time log](docs/project/TIMELOG.md).

## License

MIT, see [LICENSE](LICENSE). Third-party components are listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
