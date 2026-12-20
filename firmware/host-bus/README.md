# `#![no_std]` Host-Bus Driver, Generated Typestates, Kani Proofs & 10BASE-T TLS 1.3 (`firmware/host-bus/`)

Bare-metal Cortex-M0+ (`thumbv6m-none-eabi`) Rust driver implementing the per-frame / session tier of the protocol emulator on RP2040/RP2350 hosts (plus mock/SPI backends for desktop and Tang Nano 20K bring-up).

## Key Modules (`src/` & `tests/`)

| File | Purpose |
|---|---|
| [`src/parallel.rs`](src/parallel.rs) | RP2040/RP2350 PIO 8-bit strobed `ParallelHostBus` enforcing the TLA+-verified F1/F2/F3 IRQ W1C, `HOST_DREQ`, and 33rd-bit RX framing contracts |
| [`src/spi_shim.rs`](src/spi_shim.rs) | BL616 SPI shim host transport for the Tang Nano 20K FPGA target |
| [`src/layer1.rs`](src/layer1.rs) | 33rd-bit tagged `RxStatus` decoder and `Layer1Driver` frame stream interface |
| [`src/can.rs`](src/can.rs) | ISO 11898-1 CAN 2.0A/2.0B host-side fault confinement (`TEC`/`REC`, Error-Passive, Bus-Off + 128×11-recessive recovery) |
| [`src/codecs/`](src/codecs/) | Protocol-specific FIFO conversions for the [65 compiled profiles](../pico-bridge/PROTOCOLS.md). [Vector tests](tests/profiles.rs) cover layouts, checksums, parity and invalid inputs. |
| [`src/generated_host.rs`](src/generated_host.rs) | Emitted by [`compiler/proto-dsl/`](../../compiler/proto-dsl/README.md): **Zero-Sized Typestate (ZST) session machines** (`EthIdle → EthInFlight → EthBackoffRequired`, `CanErrorActive → CanBusOff`, `SwdIdle → SwdRequestSent`, `UsbIdle → UsbTokenSent → UsbData0Sent`, etc.), zero-copy `u32` FIFO codecs, and **5 Kani `0.68.0` CBMC formal proof harnesses (`307/307` checks)** |
| [`src/csr.rs`](src/csr.rs) | Register constants generated from [`spec/isa_csr.toml`](../../spec/isa_csr.toml) |
| [`tests/e2e_tls13_10baset.rs`](tests/e2e_tls13_10baset.rs) | Full 7-layer **TLS 1.3 + `smoltcp` TCP/IP/ARP over emulated 10BASE-T Manchester PHY** integration test (offline loopback + collision backoff retry by default; optional live `blog.janestreet.com:443` via `--ignored`) |

## Build, Test & Formal Proofs

```sh
# 38 unit tests + 4 codec groups + 2 offline e2e tests (10BASE-T TLS 1.3 loopback + 1512B frame-padding check)
cargo test --manifest-path firmware/host-bus/Cargo.toml

# Bare-metal Cortex-M0+ check (zero warnings)
cargo check --manifest-path firmware/host-bus/Cargo.toml --no-default-features --target thumbv6m-none-eabi

# Optional live HTTPS/TLS 1.3 test to blog.janestreet.com:443
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset -- --ignored --nocapture

# Kani CBMC bounded model checking (5/5 harnesses, 307/307 checks; requires kani-verifier)
cargo kani --manifest-path firmware/host-bus/Cargo.toml --tests
```

Design notes: [`docs/plans/UPPER-LAYER-TYPESTATE.md`](../../docs/plans/UPPER-LAYER-TYPESTATE.md).
