# Protocol Emulator ASIC (`tt_um_jfabienke_proto_emu`)

![Simulated pin traces for UART, SPI, I²C, low-speed USB, 10BASE-T and IrDA SIR. Both USB lines go low at packet end.](docs/architecture/oscilloscope-sweep.gif)

*These six traces come from the ASIC’s SystemVerilog benches. Each row has its own time scale. Watch USB D+ (green) and D− (amber) meet at the low rail for two bit times at the end of the packet. [Reproduce the animation](sim/scope/) · [Original oscilloscope inspiration](https://blog.janestreet.com/protocol-emulator-asic-competition/oscilloscope-clean.png).*

This open-source ASIC lets the same eight pins speak different serial protocols. A host microcontroller loads a short program into the chip’s SRAM to tell it when to drive a pin, when to sample it, and how to interpret the reply. During an I²C transfer, for example, the chip sends eight bits and releases the data line so the peripheral can acknowledge the byte. Load the Ethernet program and the same hardware can send a 10BASE-T frame using Manchester encoding.

Inside the chip, small hardware blocks called **engine-lets** shift bits, encode signals, calculate CRCs, and time pin transitions. A **very long instruction word (VLIW) sequencer** coordinates them. Each 64-bit instruction has separate control fields, so several engine-lets can act on the same clock edge. In the SPI flash program, one instruction loads the transmit shifter from the head of the FIFO, pops that entry, and starts the timer that paces the transfer. The shifter then sends the byte while the sequencer waits for it to finish. [SPI flash microcode](compiler/proto-asm/examples/spi_flash.pasm) · [VLIW instruction format](docs/architecture/SBB-08.md)

Designed for the Jane Street Protocol Emulator ASIC Competition, the chip fits in a 6 × 4 Tiny Tapeout tile allocation on IHP’s 130 nm SG13CMOS5L process and targets 50 MHz. An OCaml compiler turns protocol descriptions into microcode for the chip and Rust code for the host. After the hardware design was frozen, we added SWD, JTAG, and PS/2 and tested all three against the same RTL. [Competition brief](https://blog.janestreet.com/protocol-emulator-asic-competition/)

The Ethernet integration test follows one HTTPS request down to the Manchester signal on an emulated 10BASE-T link and back up to a decrypted web page. [How the end-to-end test works](#an-https-request-over-emulated-10base-t)

<table>
  <tr>
    <td width="44%" valign="middle">
      <a href="docs/architecture/protocol-emulator-asic-overview.png">
        <img src="docs/architecture/protocol-emulator-asic-overview.png" width="400" alt="Conceptual layout of the protocol emulator ASIC, showing the engine-lets, microcode SRAM and RP2040 host.">
      </a>
    </td>
    <td valign="middle">
      <h3>What the chip can do</h3>
      <ul>
        <li><strong>Switch protocols on the same eight pins.</strong> Load a new program to talk to an SPI flash, send a CAN frame or read a JTAG device ID. <a href="#2-verified-protocols-and-line-coding-modes">All 15 protocol specs</a></li>
        <li><strong>Generate and decode signals in hardware.</strong> The line coder handles Manchester for Ethernet, NRZI for USB and short infrared pulses for IrDA SIR.</li>
        <li><strong>Run several operations in parallel.</strong> A 64-bit instruction can load the shifter, pop the transmit FIFO and start a timer in the same 20 ns clock cycle.</li>
        <li><strong>Stream frames to a microcontroller.</strong> The RP2040 or RP2350 uses PIO and DMA to move words across the host bus while Rust firmware handles retries and recovery.</li>
      </ul>
      <p><a href="#4-verification-methodology--honest-audit">Verification results for 33 RTL benches and 6 gate-level tests</a></p>
    </td>
  </tr>
</table>

## TT-Proto-Wing Rev A

[![3D view of the TT-Proto-Wing showing its RJ45 jack, USB-A socket, four-position CAN/DMX terminal and eight-position DIP switch](hardware/tt-proto-wing/TT-Proto-Wing.png)](hardware/tt-proto-wing/TT-Proto-Wing.png)

The 65 × 55 mm, four-layer Wing plugs into the Tiny Tapeout demo board’s bidirectional Pmod. Load a protocol into the ASIC, then use the DIP switch and jumpers to connect its eight pins to the matching interface. The board also carries a temperature sensor, EEPROM, SPI flash and a 1-Wire serial ID for experiments without an external device. These are CAD renders of Rev A. Physical bring-up is pending.

| Component side | Pmod and switch bank | Underside and pin labels |
| :---: | :---: | :---: |
| [![Top view of the components](hardware/tt-proto-wing/renders/component-side.png)](hardware/tt-proto-wing/renders/component-side.png) | [![Oblique view from the Pmod header](hardware/tt-proto-wing/renders/pmod-side.png)](hardware/tt-proto-wing/renders/pmod-side.png) | [![Underside showing connector and switch legends](hardware/tt-proto-wing/renders/underside.png)](hardware/tt-proto-wing/renders/underside.png) |

[Board guide and switch settings](hardware/tt-proto-wing/README.md) · [KiCad project](hardware/tt-proto-wing/TT-Proto-Wing.kicad_pro) · [Schematic PDF](hardware/tt-proto-wing/TT-Proto-Wing.pdf) · [BOM](hardware/tt-proto-wing/bom.csv) · [Fabrication and assembly ZIP](hardware/tt-proto-wing/TT-Proto-Wing-Rev-A.zip)

---

## 1. Architectural Thesis: Partition by Deadline

Rather than placing fixed-function UART, SPI, I2C, CAN, or USB controllers on die—or trying to bit-bang Mbit/s links purely in a tiny scalar ALU—this design **splits protocol work cleanly by real-time deadline**:

| Time Horizon | Execution Tier | What Runs There | Examples |
| :--- | :--- | :--- | :--- |
| **Within 1 bit / edge** (`20 ns` resolution) | **Composable ASIC Datapath (`SBB-01`..`06`)** | Line coding (NRZ, NRZI, Manchester, IrDA 3/16), 5/6-bit stuffing, SYNC/SFD hunt, Galois CRC-1/4/5/8/15/16/32, edge-resync fractional-N timers, clock-domain synchronizers | 10BASE-T Manchester CDR, USB NRZI + CRC5/16, CAN bit stuffing, PS/2 odd parity |
| **Within a frame / field** | **`SBB-03` 64-bit VLIW Sequencer** | Deterministic 1-cycle-per-instruction control from a **`256×64` SRAM macro**, branch delay slots, hardware loop counter, `wait until <cond>`, autonomous TX/RX FIFO chaining | I2C ACK/START/STOP, SWD turnaround + `ACK` wait, JTAG TAP walk, CAN field walk |
| **Per frame / session** | **RP2040/RP2350 Host MCU (`#![no_std]` Rust)** | Protocol session state machines, CSMA/CD exponential backoff, CAN fault confinement (`TEC`/`REC`/bus-off), ARP/TCP/IPv4/TLS 1.3 (`smoltcp` + `rustls`) | Frame assembly/parsing, error recovery, network stacks |

```text
  RP2040 / RP2350 (Embassy / #![no_std] Rust: Typestate Sessions + Zero-Copy Codecs + PIO DMA)
             │  ui_in[7:0] (6-bit tagged cmd/data + strobe), uo_out[7:0] (6-bit data + DREQ + IRQ)
             ▼
  ┌────────────────────────────────────────────────────────────────────────────────────────┐
  │ tt_um_jfabienke_proto_emu (IHP 130nm SG13CMOS5L, 6x4 tiles, 50 MHz)                    │
  │                                                                                        │
  │  ┌──────────────────────┐   33-bit TaggedWord    ┌──────────────────────────────────┐  │
  │  │ SBB-07 Host Bus      │◄──────────────────────►│ SBB-06 TX & RX Async-Safe FIFOs  │  │
  │  │ • 128-reg CSR bank   │                        │ (4×33b TX, 4×33b RX + RxStatus)  │  │
  │  │ • SRAM bootloader    │                        └────────────────┬─────────────────┘  │
  │  └──────────┬───────────┘                                         │                    │
  │             ▼                                                     ▼                    │
  │  ┌──────────────────────┐   64-bit VLIW / clk    ┌──────────────────────────────────┐  │
  │  │ 256×64 SRAM Macro    ├───────────────────────►│ SBB-03 VLIW Sequencer            │  │
  │  │ (RM_IHPSG13_1P_256x64│                        │ • 1-cycle fetch, delay slots     │  │
  │  └──────────────────────┘                        │ • loop_load_rx, wait_until, trap │  │
  │                                                  └──────┬──────────┬──────────┬─────┘  │
  │                                                         ▼          ▼          ▼        │
  │  ┌───────────────────────┐   ┌──────────────────┐   ┌──────────────────┐   ┌────────┐  │
  │  │ SBB-01 Shift & CRC    │◄─►│ SBB-02 Line Coder│◄─►│ SBB-04 I/O Xbar  │◄─►│ SBB-05 │  │
  │  │ • 32b TX/RX + chain   │   │ • NRZ/NRZI/Manch │   │ • 8 sync inputs  │   │ Timers │  │
  │  │ • Galois CRC 1..32b   │   │ • 5/6-bit stuffer│   │ • Open-drain/tri │   │ Frac-N │  │
  │  │ • HFT 32b hash filter │   │ • SYNC/SFD hunt  │   │ • Arb/bit monitor│   │ Glitch │  │
  │  └───────────────────────┘   └──────────────────┘   └────────┬─────────┘   └────────┘  │
  └──────────────────────────────────────────────────────────────┼─────────────────────────┘
                                                                 │  uio[7:0] (3.3 V pads)
                                                                 ▼
         UART · SPI · I2C · SMBus · CAN 2.0B · 10BASE-T · USB 1.1 LS · SWD · JTAG · PS/2 · 1-Wire · LIN · SENT · DMX512
```

### Proof of Post-Fabrication Flexibility

To test whether the architecture truly generalizes beyond its initial targets rather than hiding protocol-specific logic:
1. **Removed fixed-function CAN hardware:** During hardening (`F7`), the ~680-cell fixed-function CAN frame/fault-confinement controller previously inside `SBB-02` was **deleted** and replaced by generic microcode (`can.pasm`, 254 words) over the parameterized stuffer, edge-resync timer, bit monitor (`CSR_IO_ARB_CTRL`), and host-side `TecRecState` ([`firmware/host-bus/src/can.rs`](firmware/host-bus/src/can.rs)).
2. **Zero-RTL protocol additions after Gate `G1` silicon freeze:** With `rtl/` completely frozen and verified unmodified via `make -C tinytapeout check-sync`, four substantial protocols were implemented in `.pasm` / OCaml EDSL / Rust alone: **USB 1.1 Low-Speed** (packet-level NRZI + 6-ones stuffing + CRC-5/16 + SE0 EOP), **ARM SWD** (turnaround + header/data odd parity + `ACK` retry), **IEEE 1149.1 JTAG** (4-wire TAP FSM + 32-bit `IDCODE` DR scan), and **PS/2** (open-drain bidir + external falling-edge `PS2_CLK` + 1-bit odd parity via `SBB-01` Galois CRC).

---

## 2. Verified protocols and line-coding modes

Rows 1–15 are named OCaml protocol specs with generated microcode and host code. IrDA SIR uses the UART framing hardware with a selectable infrared pulse encoder and decoder. [Compiler specs](compiler/proto-dsl/lib/specs.ml) · [RTL regression benches](sim/regress/)

| # | Protocol | Rate (@ 50 MHz) | Core Hardware Primitives Exercised | SV Bench |
|---:|---|---|---|---:|
| 1 | **UART TX / RX** | Frac-N up to 3.125 Mbaud | `SBB-05` frac-N baud, `SBB-01` LSB-first shift, RX start/stop check | `tb_sbb01_uart` |
| Mode | **IrDA SIR (3/16-bit pulses)** | 115.2 kbit/s tested | `SBB-02` emits a short pulse for each zero bit. RX decodes the pulses into 8N1 UART bytes. | [`tb_proto_core`, tests 14 and 14B](sim/regress/tb_proto_core.sv#L1527) |
| 2 | **SPI Flash (Modes 0–3)** | Up to 12.5 MHz | Full-duplex `SBB-01` shift + manual/auto CS via `SBB-04` | `tb_spi_flash` |
| 3 | **I2C Master (Standard)** | 100 / 400 kHz | Open-drain `SBB-04` + SCL clock stretching (`COND_PIN`) | `tb_i2c_eeprom` |
| 4 | **I2C Master (Looped Burst)** | 100 / 400 kHz | `SBB-03` hardware loop counters (`loop_begin`/`loop_end`) | `tb_i2c_eeprom` |
| 5 | **SMBus 2.0 + PEC** | 100 kHz | Hardware Galois CRC-8 (`0x07`) + ACK/NACK bit branching | `tb_smbus` |
| 6 | **Dallas / Maxim 1-Wire** | Standard & Overdrive | Asymmetric µs slot timing (`SBB-05`) + open-drain presence pulse | `tb_onewire` |
| 7 | **SAE J2716 SENT** | 3 µs tick (`12 MHz` div) | Pulse-width nibble encoding + `CRC-4` (`0x1D`) | `tb_sent` |
| 8 | **DMX512-A** | 250 kbaud | 88 µs BREAK / 8 µs MAB + back-to-back zero-bubble TX stream | `tb_dmx512` |
| 9 | **LIN 2.2A** | 19.2 kbaud | 13-bit synch break + PID parity + enhanced checksum | `tb_lin` |
| 10 | **CAN 2.0A / 2.0B** | Up to 1 Mbit/s | 5-bit stuffing (`SBB-02`), CRC-15, edge resync, arb/bit monitor | `tb_proto_core` |
| 11 | **10BASE-T Ethernet** | **10 Mbit/s** | IEEE 802.3 Manchester (`SBB-02`), SFD lock, CRC-32 (`SBB-01`), CSMA/CD | `tb_eth_10baset` |
| 12 | **USB 1.1 Low-Speed** | **1.5 Mbit/s** | NRZI, 6-ones stuffing, SE0 EOP, SYNC hunt, CRC-5 & CRC-16 | `tb_usb_ls` |
| 13 | **ARM SWD (ADIv5)** | Up to 5 MHz | Bidirectional Z-turnaround, `WAIT`/`FAULT` ACK retry, 1-bit parity | `tb_swd` |
| 14 | **IEEE 1149.1 JTAG** | Up to 10 MHz | 4-wire TMS/TCK/TDI/TDO TAP walk + 32-bit `IDCODE` DR scan | `tb_jtag` |
| 15 | **PS/2 Keyboard / Mouse** | 10–16.7 kHz ext clk | Open-drain `SBB-04`, ext falling-edge capture, 1-bit odd parity | `tb_ps2` |

### Unique Silicon & Full-Stack Capabilities
* **Line-Rate HFT Binary Symbol Hash Filter (`sbb01_hft_filter.sv`):** Hardware FNV-1a / streaming 32-bit symbol hash matcher inside `SBB-01` enabling deterministic sub-microsecond accept/drop filtering on wire streams.
* **20 ns Hardware Fault-Injection Glitcher (`sbb05_glitch_gen.sv`):** Cycle-accurate single-shot pulse/crowbar glitch injector triggered off protocol events for hardware security & fault-tolerance testing.

### An HTTPS request over emulated 10BASE-T

The default test starts a TLS server on localhost and requests `/protocol-emulator-asic-competition/`. On the client, `smoltcp` resolves the gateway’s Ethernet address with ARP and opens a TCP connection. The test injects a collision on the first outbound IPv4 frame and checks that the generated Ethernet driver calculates a one-slot backoff (51.2 µs at 10 Mbit/s) and advances to its second attempt.

The host driver writes each frame to a modeled transmit FIFO. A Rust model encodes every FIFO word as Manchester half-bits, then decodes the waveform and verifies the Ethernet CRC-32. A virtual gateway forwards the TCP payload over a host socket and turns the reply into incoming Ethernet frames. To pass, the client must negotiate TLS 1.3, decrypt an HTTP 200 response, and find the expected page text. The RTL bench separately exercises the Ethernet microcode against the core. [Rust integration test](firmware/host-bus/tests/e2e_tls13_10baset.rs) · [RTL testbench](sim/regress/tb_eth_10baset.sv)

Run the test target from the repository root. By default it runs the loopback exchange and a separate frame-padding check entirely offline.

```sh
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset -- --nocapture
```

For the live variant, append `--ignored` to that command. The gateway connects to `blog.janestreet.com:443` and the client verifies the server certificate against Mozilla’s root certificates. If DNS or the initial TCP connection is unavailable, the test prints `[SKIP]` and returns.

---

## 3. OCaml EDSL (`proto-dsl`), Hardcaml `SBB-03`, and `#![no_std]` Rust Typestates

Rather than treating RTL, microcode, and host firmware as three separate codebases that drift out of sync, [`compiler/proto-dsl/`](compiler/proto-dsl/) compiles one typed OCaml protocol definition across all three layers:

```text
   OCaml Protocol Spec (compiler/proto-dsl/lib/specs.ml)
        │
        ├──► Layer 1 (ASIC): 64-bit VLIW .pasm / .hex + .csr.json (checked bit-for-bit vs proto-asm)
        ├──► Layer 2 (PIO):  RP2040/RP2350 ParallelHostBus timing & DMA config
        └──► Layer 3 (MCU):  #![no_std] Rust ZST Typestate Sessions + Zero-Copy u32 Codecs
                              + Embedded Kani Bounded Model Checking Harnesses (#[cfg(kani)])
```

* **Zero-Cost Compile-Time Protocol Invariants (`firmware/host-bus/src/generated_host.rs`):** Typestate markers (`EthIdle` → `EthInFlight` → `EthBackoffRequired` tracking attempt count up to 16, `SwdIdle` → `SwdRequestSent`, `CanErrorActive` → `CanBusOff` requiring `permit_recovery()` + 128 observed idle runs, `UsbIdle` → `UsbTokenSent` → `UsbData0Sent`, etc.) enforce host/ASIC bus contracts at compile time on Cortex-M0+ (`thumbv6m-none-eabi`).
* **Self-Contained OCaml Typed RTL Model & Dual Equivalence ([`compiler/proto-dsl/lib/sbb03_hardcaml.ml`](compiler/proto-dsl/lib/sbb03_hardcaml.ml)):** Implements the VLIW sequencer in a self-contained typed OCaml `Signal`/`Reg` AST (Hardcaml-inspired API with `Bits`, `Signal`, `Cyclesim`, `Waveterm` ASCII waveforms, and programmatic Verilog emission — zero external Hardcaml OPAM dependency). Both OCaml `Cyclesim` and [`sim/regress/sbb03_seq_hardcaml.v`](sim/regress/sbb03_seq_hardcaml.v) compile from **one circuit representation**, verified directly **250/250 cycles** OCaml-to-SV against frozen [`rtl/sbb03_seq/sbb03_seq.sv`](rtl/sbb03_seq/sbb03_seq.sv) plus **1,657/1,657 cycles** SV-to-SV in [`tb_sbb03_hardcaml_equiv.sv`](sim/regress/tb_sbb03_hardcaml_equiv.sv).

---

## 4. Verification Methodology & Honest Audit

Every layer from asynchronous multi-clock host-bus handshakes down to Rust bit-packing and post-P&R gates is verified mechanically:

| Verification Layer | Tooling & Artifacts | Result | Scope & Honest Caveat |
|---|---|---|---|
| **Async Bus & FIFO Formal Model** | **TLA+ / TLC** ([`formal/tla/`](formal/tla/README.md): `SBB07Irq`, `SBB07TxStream`, `SBB07RxStream`) | **68/68** RTL trace replay pass | Uncovered hazards `F1–F6` (IRQ W1C races, `HOST_DREQ` pacing, 33rd-bit frame demarcation) prior to freeze; abstracts packet payloads via Wolper data-independence |
| **Rust Codec & Invariant Proofs** | **Kani `0.68.0`** / CBMC (`#[cfg(kani)]` in `generated_host.rs`) | **5/5** harnesses (**307/307** CBMC checks) | Exhaustively verifies all `2^32`/`2^64` bit-vectors; **caught a real clamping bug** in `RxStatus::from_raw` for `last_word_bits > 32` |
| **Datapath Bounded Proofs** | **Yosys `sat`** ([`formal/sbb02/`](formal/sbb02/), [`formal/sbb06/`](formal/sbb06/)) | **Pass** | Covers `sbb02` stuffer/destuffer & sync-word hunter + `sbb06` Gray/FIFO pointers; per-block formal does not yet span `sbb01`/`sbb04`/`sbb05` |
| **OCaml AST ↔ SV Lockstep Equiv** | **OCaml `Cyclesim` + Compiled Verilog ↔ Icarus** (`sbb03_hardcaml.ml`, `tb_sbb03_hardcaml_equiv.sv`) | **250/250 OCaml cycles + 1,657/1,657 SV cycles** (`0` mismatches) | Single-source `Signal+Reg` AST drives both OCaml `Cyclesim` and generated Verilog; directly verified against frozen `sbb03_seq.sv` |
| **RTL & Microcode Regression** | **Icarus / Verilator** ([`sim/run_regress.sh`](sim/run_regress.sh)) | **33 / 33 benches PASS** | Directed + golden-vector protocol benches (`tests/golden_vectors/`); no constrained-random fuzzer/functional coverage metric implemented yet |
| **OCaml EDSL & Assembler** | **Dune + `proto-asm` + RTL** ([`compiler/proto-dsl/`](compiler/proto-dsl/)) | **163 / 163 checks PASS** | Bit-exact microcode vs golden `.hex`, compiler-generated Timer0 reload (`cycles`), CAN Bus-Off 11-bit idle reports, and VLIW-optimized SWD tested directly on `proto_core` RTL |
| **Host Firmware & 10BASE-T TLS** | **Cargo test + `thumbv6m` check** ([`firmware/host-bus/`](firmware/host-bus/)) | **37 unit + 2 CI e2e PASS** (+ live TLS 1.3 PASS) | Zero warnings on `thumbv6m-none-eabi --no-default-features`; Ethernet TX supports MAC frames up to 1512B (excluding preamble/SFD & FCS), rejecting 1513–1514B to preserve 32-bit word alignment |
| **Gate-Level & Physical Signoff** | **LibreLane 3.1 + KLayout + Cocotb** ([`tinytapeout/`](tinytapeout/README.md)) | **6/6 GL cocotb + 9/9 TT prechecks PASS** | Tested against extracted post-PnR Verilog netlist with vendored IHP SRAM behavioral model |
| **FPGA Prototyping** | **Yosys + `nextpnr-himbaechel`** ([`fpga/`](fpga/)) | **50.143 MHz** Tang Nano 20K | Runs UART/SPI/I2C/CAN wire demos with external hardware via the BL616 SPI shim |

> **AI-Assisted Engineering Disclosure (per Competition FAQ §5.3):** AI coding agents (Claude and Antigravity/Gemini) were heavily used across RTL iteration, OCaml EDSL authoring, documentation, and testbench expansion. Every AI-generated change was gated behind deterministic mechanical verification: TLA+ trace replay, `yosys sat`, Kani CBMC harnesses, direct OCaml-to-RTL & SV equivalence, self-checking SV benches (`33/33`), and Tiny Tapeout post-PnR gate-level cocotb (`6/6`), with human architectural oversight logged in [`TIMELOG.md`](docs/project/TIMELOG.md) and critically audited in [`DESIGN_ASSESSMENT.md`](docs/claude/DESIGN_ASSESSMENT.md).

---

## 5. Physical Implementation & Competition Tile Evaluation (`IHP SG13CMOS5L`)

* **Footprint Choice (`6x4` vs `8x4`):** When Jane Street confirmed the `8x4` (`32`-tile) cap on November 9, 2026, we evaluated expanding from our `6x4` (`24`-tile, `1289.28 × 710.64 µm`) harden vs keeping `6x4`:
  * **`18,029` stdcells (`1,580` flops)** + `RM_IHPSG13_1P_256x64_c2_bm_bist` occupy **`37.29%`** of `6x4`, leaving ample routing headroom while keeping critical SRAM-to-sequencer paths short (`908.38 mm` total wirelength).
  * **Timing Closure (`50 MHz`, `20 ns` period with TT-mux IO SDC):** **`+1.204 ns` slow-corner setup slack** (`Fmax = 53.20 MHz` at `1.08 V, 125 °C`), `+5.45 ns` typ, `+5.88 ns` fast, `0` hold violations (`+0.106 ns` fast min).
  * **SRAM Integration:** Custom LibreLane plugin ([`tinytapeout/librelane_plugin_proto_emu.py`](tinytapeout/librelane_plugin_proto_emu.py)) aligns `Metal4` PDN stripes across the `6x4` macro (`Project.ExtendPowerStripes`) and inserts 43 antenna diodes directly on SRAM inputs (`Project.DiodesOnSramPins`), achieving **`0` DRC, `0` LVS, `0` Antenna** and **9/9 TT prechecks**.
* **Companion PMOD PHY Board ([`hardware/tt-proto-wing/`](hardware/tt-proto-wing/README.md)):** Editable KiCad schematic, routed four-layer PCB, fabrication files, netlist, and BOM for a 2×6 PMOD transceiver wing (`SN65HVD230` CAN PHY, 10BASE-T differential driver/comparator, USB low-speed host with switched 5 V VBUS and 15 kΩ data pulldowns, I2C/1-Wire pull-ups, SPI flash, and I2C EEPROM).

---

## 6. Reproduce Everything Locally

```sh
# 1. All 33 self-checking SystemVerilog RTL & protocol regression benches (~10s)
./sim/run_regress.sh

# 2. OCaml EDSL compiler + single-source AST Cyclesim<->RTL equivalence + CAN/SWD RTL checks (163 checks)
(cd compiler/proto-dsl && dune test)

# 3. Host-bus Rust unit tests + deterministic offline TLS 1.3 + smoltcp + 10BASE-T e2e test
cargo test --manifest-path firmware/host-bus/Cargo.toml

# 4. Bare-metal RP2040/RP2350 #![no_std] build verification
cargo check --manifest-path firmware/host-bus/Cargo.toml --no-default-features --target thumbv6m-none-eabi

# 5. Kani Bounded Model Checking formal proofs (requires kani-verifier 0.68+)
cargo kani --manifest-path firmware/host-bus/Cargo.toml

# 6. Optional live internet TLS 1.3 test over emulated 10BASE-T PHY to blog.janestreet.com:443
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset -- --ignored --nocapture

# 7. Tiny Tapeout RTL sync check & cocotb tests (6/6 RTL and 6/6 post-PnR gate-level)
make -C tinytapeout check-sync
uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test
uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test GATES=yes PDK_ROOT="${PDK_ROOT:-$HOME/.pdk}"
```

---

## 7. Judge's 5-Minute Code Reading Tour

1. **Architecture & Microcode ISA:** [`docs/architecture/ADD.md`](docs/architecture/ADD.md) and [`spec/isa_csr.toml`](spec/isa_csr.toml) (single source of truth generating `.svh`, `.ml`, and `.rs` definitions)
2. **Core Silicon:** [`rtl/proto_core.sv`](rtl/proto_core.sv) → [`rtl/sbb03_seq/sbb03_seq.sv`](rtl/sbb03_seq/sbb03_seq.sv) (VLIW engine) → [`rtl/sbb01_shift/`](rtl/sbb01_shift/) & [`rtl/sbb02_line/`](rtl/sbb02_line/)
3. **OCaml 3-Layer Compiler & Hardcaml Model:** [`compiler/proto-dsl/lib/specs.ml`](compiler/proto-dsl/lib/specs.ml), [`lower.ml`](compiler/proto-dsl/lib/lower.ml), and [`sbb03_hardcaml.ml`](compiler/proto-dsl/lib/sbb03_hardcaml.ml)
4. **Generated Typestates & Kani Proofs:** [`firmware/host-bus/src/generated_host.rs`](firmware/host-bus/src/generated_host.rs) & [`firmware/host-bus/tests/e2e_tls13_10baset.rs`](firmware/host-bus/tests/e2e_tls13_10baset.rs)
5. **Formal TLA+ & Physical Hardening Reports:** [`docs/claude/TLA_VALIDATION.md`](docs/claude/TLA_VALIDATION.md) & [`tinytapeout/README.md`](tinytapeout/README.md)

<details>
<summary>Full Repository Layout</summary>

| Path | Contents |
|---|---|
| [`rtl/`](rtl/) | Frozen Gate `G1` SystemVerilog: `proto_core.sv` and `sbb01`–`sbb07` |
| [`tinytapeout/`](tinytapeout/) | Top module `tt_um_jfabienke_proto_emu`, LibreLane SRAM plugin, GDS/LEF/GL netlist, cocotb tests |
| [`compiler/proto-dsl/`](compiler/proto-dsl/) | OCaml 5 EDSL compiling 15 specs to VLIW `.pasm`/`.hex`, PIO, Rust typestates, Kani proofs + Hardcaml `SBB-03` |
| [`compiler/proto-asm/`](compiler/proto-asm/) | Rust 64-bit VLIW assembler/disassembler with branch-delay checking & 15 protocol `.pasm` sources |
| [`firmware/host-bus/`](firmware/host-bus/) | `#![no_std]` RP2040/RP2350 PIO bus driver, `Layer1Driver`, CAN fault confinement, generated typestates, TLS 1.3 e2e test |
| [`formal/`](formal/) | TLA+ host-bus/FIFO/IRQ models + RTL trace replay (`formal/tla/`), `yosys sat` formal scripts (`sbb02/`, `sbb06/`) |
| [`sim/`](sim/) | 33 self-checking SystemVerilog regression benches + `run_regress.sh` |
| [`fpga/`](fpga/) | Tang Nano 20K (`50.143 MHz`) wrapper, Gowin constraints, SPI oracle BIST |
| [`hardware/tt-proto-wing/`](hardware/tt-proto-wing/) | 2×6 PMOD transceiver & target wing schematics, netlist, and BOM |
| [`spec/`](spec/) & [`tests/`](tests/) | Single-source `isa_csr.toml` spec & golden protocol vector suites |
| [`docs/`](docs/) | `ARS.md`, `ADD.md`, `SBB-01..09`, TLA+ validation, hardening notes, `ROADMAP.md`, `TIMELOG.md` |

</details>

[MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
