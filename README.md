# ProtoSeq

**A protocol emulator ASIC whose 64-bit VLIW sequencer coordinates seven engine-lets across eight programmable pins.**

ProtoSeq is an open-source entry in the [Jane Street Protocol Emulator ASIC Competition](https://blog.janestreet.com/protocol-emulator-asic-competition/). The same pins can become a UART, an SPI or I²C master/target, CAN, 10BASE-T Ethernet, USB, JTAG, Arm SWD, MDIO, MIL-STD-1553B, I²S, or S/PDIF depending on which program the host loads. The design is hardened on four by four Tiny Tapeout tiles (`4x4`, `854.40 × 710.64 µm`) on IHP's 130 nm SG13CMOS5L process and closes timing at **60 MHz** (`16.66 ns`) across all three corners with `+0.268 ns` slow-corner setup slack (`61.01 MHz` slow-corner Fmax; `98.03 MHz` typical reg-to-reg).

Instead of one fixed controller per protocol, the chip has small shared hardware blocks, which we call engine-lets, for shifting bits, line coding, CRCs and pin timing. A 64-bit VLIW sequencer drives several of them on the same clock edge from a 256-word SRAM. Protocols are written in an OCaml description language and compiled to that microcode. An RP2040 or RP2350 running Rust firmware handles everything that can wait until the end of a frame. We've verified **44 protocols + wire-to-wire HFT trigger + autonomous USB 1.1 LS/FS host controllers** (**47 OCaml specs**, `44/44` bit-exact `.hex` & `Timing_cert`) on the frozen Gate `G1` RTL (16 baseline + **20/20** pre-registered post-freeze census + **8/8** cryptographically sealed held-out protocols drawn via League of Entropy `drand` round `6692565` + line-rate HFT symbol-filter/glitcher + Raspberry Pi Mouse/Keyboard Hub USB hosts), **43/43** black-box gate-level tests on the `4x4` post-P&R netlist, **29/29** independent third-party `sigrok-cli` (`libsigrokdecode`) decoder proofs, and **44/44** live Rigol MHO954 oscilloscope captures on the `4x4` post-P&R gate-level netlist running on a Tang Nano 20K FPGA at 50.143 MHz.

> **Interactive Zero-Install Trace Viewer:** Explore all **44/44 live `4x4` GL MHO954 oscilloscope captures** (35 baseline/census + 8 sealed-draw held-out + live `20 ns` wire-to-wire HFT trigger), `Timing_cert` proofs, `sigrok-cli` annotations, and live UART→SPI dynamic protocol handoff directly in your browser at **[jfabienke.github.io/jane-street-challenge](https://jfabienke.github.io/jane-street-challenge/)** (or locally via [`docs/viewer/index.html`](docs/viewer/index.html)).

![Simulated pin traces for UART, SPI, I²C, low-speed USB, 10BASE-T and IrDA SIR. Both USB lines go low at packet end.](docs/architecture/oscilloscope-sweep.gif)

*These six traces come from the ASIC’s SystemVerilog benches. Each row has its own time scale. Watch USB D+ (green) and D− (amber) meet at the low rail for two bit times at the end of the packet. [Reproduce the animation](sim/scope/) · [Original oscilloscope inspiration](https://blog.janestreet.com/protocol-emulator-asic-competition/oscilloscope-clean.png).*

The chip’s **engine-lets** shift bits, encode signals, calculate CRCs, and time pin transitions. A 64-bit **very long instruction word (VLIW)** tells several of them what to do on the same clock edge. In the SPI flash program, the instruction `shift_load, tx_pop, timer0 start periodic` loads the shifter, pops the FIFO, and starts the timer that clocks out the byte. The SWD program uses that same instruction to start a debug-port read. [SPI microcode](compiler/proto-asm/examples/spi_flash.pasm) · [SWD read walkthrough](#four-protocols-added-after-rtl-freeze)

After we froze the ASIC RTL at Gate `G1` (`18493a2`), we first added USB 1.1 low-speed, USB full-speed (`12 Mbit/s` at `48 MHz`), Arm SWD, JTAG, and PS/2, then completed a **20/20 pre-registered post-freeze protocol census**, and finally completed an **8/8 cryptographically sealed held-out round** drawn from a pre-registered 24-protocol pool via League of Entropy `drand` round `6692565` (**44 protocols total**) on the exact same silicon. To verify the core against the freeze commit, run `git diff 18493a2 HEAD -- rtl/` from the repository root: the diff is empty. [Sealed-draw held-out round](docs/project/HELD_OUT_ROUND.md) · [Post-freeze 20/20 census](docs/project/POST_FREEZE_CENSUS.md) · [Changes since the freeze](https://github.com/jfabienke/jane-street-challenge/compare/18493a2...main) · [USB implementation](https://github.com/jfabienke/jane-street-challenge/commit/639e51c) · [SWD, JTAG, and PS/2 implementation](https://github.com/jfabienke/jane-street-challenge/commit/914fd09) · [USB Full-Speed implementation](https://github.com/jfabienke/jane-street-challenge/commit/4d3cee6)

[Reproduce the RTL and offline HTTPS tests](#6-reproduce-everything-locally) · [Protocol evidence](#2-verified-protocols-and-line-coding-modes) · [Tiny Tapeout 4x4 @ 60 MHz signoff record](tinytapeout/README.md#thirteenth-harden-2026-12-01-exp4x4-tile--compact-4x4--60-mhz-frozen-gate-g1-rtl) · [Machine-readable evidence manifest](docs/project/EVIDENCE_MANIFEST.json)

### Submission Deliverables & Verification Index

| Competition Criterion | Verified Result | Primary Artifact | Verify Locally |
| :--- | :--- | :--- | :--- |
| **Post-Freeze & Sealed-Draw Flexibility** | **44 protocols** on frozen Gate `G1` RTL (`18493a2`, `0` post-freeze RTL edits): 16 baseline + **20/20** census + **8/8** sealed `drand` round `6692565` held-out draw | [`HELD_OUT_ROUND.md`](docs/project/HELD_OUT_ROUND.md) · [`POST_FREEZE_CENSUS.md`](docs/project/POST_FREEZE_CENSUS.md) · [`rtl/`](rtl/) | `git diff 18493a2 HEAD -- rtl/` & `python3 scripts/held_out_draw.py --verify` |
| **Passing GDS & Precheck (`4x4` @ `60 MHz`)** | **`+0.268 ns`** slow setup @ `16.66 ns` (`61.01 MHz`), `17,984` cells (`56.44%` util), `0` DRC/LVS/antenna, **9/9 TT prechecks** | [`tt_submission/`](tinytapeout/tt_submission/) · [`precheck_results.md`](tinytapeout/signoff/precheck_results.md) | `make -C tinytapeout check-sync` |
| **Gate-Level & Formal Proofs** | **43/43** `4x4` `GATES=yes` cocotb, **unbounded** Yosys+ABC `dprove` RTL↔GL (`3,166` latches), **`53` Lean 4** pure-kernel theorems (`44/44` `.hex`, `0` `sorry`), `60 MHz` slow-corner SDF, TLA+ (`68/68`), Kani (`307/307`), Yosys `sat` (`SBB-02/04/06`) | [`formal/`](formal/README.md) · [`formal/lean/`](formal/lean/README.md) · [`tinytapeout/test/test.py`](tinytapeout/test/test.py) | `./formal/lean/run_formal.sh` |
| **Independent `sigrok-cli` Cross-Check** | **29/29 PASS** via official `libsigrokdecode` (zero self-authored decoders): **8/8** held-out RTL + **21/21** live `4x4` GL MHO954 scope CSVs | [`SIGROK_VERIFICATION.json`](docs/project/SIGROK_VERIFICATION.json) · [`verify_sigrok.py`](scripts/verify_sigrok.py) | `python3 scripts/verify_sigrok.py` |
| **Compiler, ISA & Static Certifier** | **47/47** OCaml specs (`44/44` bit-exact `.hex`), **`44/44` `Timing_cert`** CFG/delay-slot proofs, Hardcaml `SBB-03` (`408/408`), Rust `proto-asm` (`19/19`) | [`compiler/proto-dsl/`](compiler/proto-dsl/README.md) · [`TIMING_CERTIFICATES.md`](docs/reviews/TIMING_CERTIFICATES.md) · [`spec/isa_csr.toml`](spec/isa_csr.toml) | `(cd compiler/proto-dsl && dune test)` |
| **Regression & Mutation Rigor** | **67/67** SV benches (`tb_proto_core_crv` `36/36` bins), **`162/162` (`100%`)** non-equiv mutants killed (`A114` proved equiv by `dprove`) | [`sim/`](sim/README.md) · [`MUTATION_REPORT.md`](docs/reviews/MUTATION_REPORT.md) · [`prove_a114_equiv.sh`](formal/equiv/prove_a114_equiv.sh) | `./scripts/preflight.sh --full` |
| **Full-Stack, Live HW & Browser Viewer** | Offline/live **TLS 1.3 over 10BASE-T**, `pemctl` CLI/JSON/TUI (`12/12`), live RP2350 Arm SWD (`8.36 MHz` DP + ADIv6 MEM-AP R/W), **44/44** live `4x4` GL MHO954 captures (incl. `20 ns` wire-to-wire HFT trigger, `21 ps` jitter), **static trace viewer** | [`docs/viewer/index.html`](docs/viewer/index.html) · [`SCOPE-VERIFICATION.md`](docs/hardware/SCOPE-VERIFICATION.md) · [`SWD-RP2350-BRINGUP.md`](docs/hardware/SWD-RP2350-BRINGUP.md) | `cargo test --manifest-path firmware/host-bus/Cargo.toml` |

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
        <li><strong>Switch protocols on the same eight pins.</strong> Load a new program to talk to an SPI flash, send a CAN frame, drive WS2812B/S/PDIF, decode Qi/DSI/SWIM, or read a JTAG device ID. <a href="#2-verified-protocols-and-line-coding-modes">44 verified protocols</a> · <a href="docs/project/HELD_OUT_ROUND.md">8/8 sealed-draw held-out round</a> · <a href="docs/project/POST_FREEZE_CENSUS.md">20/20 census</a></li>
        <li><strong>Generate and decode signals in hardware.</strong> The line coder handles Manchester for Ethernet/1553B/RC-5/DSI, NRZI for USB, 5/6-ones stuffing for CAN/HDLC/USB, and short infrared pulses for IrDA SIR.</li>
        <li><strong>Run several operations in parallel.</strong> A 64-bit instruction can load the shifter, pop the transmit FIFO and start a timer in the same 20 ns clock cycle.</li>
        <li><strong>Stream frames to a microcontroller.</strong> The RP2040 or RP2350 uses PIO and DMA to move words across the host bus while Rust firmware handles retries and recovery.</li>
      </ul>
      <p><a href="#4-verification-methodology--honest-audit">Verification results: 67/67 SV benches, 43/43 4x4 GL cocotb tests, 29/29 independent sigrok-cli proofs, unbounded RTL↔GL equivalence, 44/44 timing certificates, and 44/44 live MHO954 scope captures</a></p>
    </td>
  </tr>
</table>

## ProtoSeq Wing Rev B

[![3D view of the ProtoSeq Wing showing its RJ45 jack, USB-A socket, four-position CAN/DMX terminal and eight-position DIP switch](hardware/tt-proto-wing/TT-Proto-Wing.png)](hardware/tt-proto-wing/TT-Proto-Wing.png)

The 65 × 55 mm, four-layer Wing plugs into the Tiny Tapeout demo board’s bidirectional Pmod. Load a protocol into the ASIC, then use the DIP switch and jumpers to connect its eight pins to the matching interface. The board also carries a temperature sensor, EEPROM, SPI flash and a 1-Wire serial ID for experiments without an external device. Rev B moves low-speed USB to UIO4/5, isolates both I²C lines with one switch, and adds a probe pad for the Ethernet receive comparator. Physical bring-up is pending.

[Board guide and switch settings](hardware/tt-proto-wing/README.md) · [More board views and design files](#wing-renders-and-design-files)

---

## 1. Architectural Thesis: Partition by Deadline

A pin can change every 20 ns at 50 MHz. The engine-lets handle those edges, the sequencer decides which field comes next, and the host handles decisions that can wait until the end of a frame.

| Time Horizon | Execution Tier | What Runs There | Examples |
| :--- | :--- | :--- | :--- |
| **Within 1 bit / edge** (`20 ns` resolution) | **Composable ASIC Datapath (`SBB-01`..`06`)** | Line coding (NRZ, NRZI, Manchester, IrDA 3/16), 5/6-bit stuffing, SYNC/SFD hunt, Galois CRC-1/4/5/8/15/16/32, edge-resync fractional-N timers, clock-domain synchronizers | 10BASE-T Manchester CDR, USB NRZI + CRC5/16, CAN bit stuffing, PS/2 odd parity |
| **Within a frame / field** | **`SBB-03` 64-bit VLIW Sequencer** | Deterministic 1-cycle-per-instruction control from a **`256×64` SRAM macro**, branch delay slots, hardware loop counter, `wait until <cond>`, autonomous TX/RX FIFO chaining | I2C ACK/START/STOP, SWD turnaround + `ACK` wait, JTAG TAP walk, CAN field walk |
| **Per frame / session** | **RP2040/RP2350 Host MCU (`#![no_std]` Rust)** | Protocol session state machines, CSMA/CD exponential backoff, CAN fault confinement (`TEC`/`REC`/bus-off), ARP/TCP/IPv4/TLS 1.3 (`smoltcp` + `rustls`) | Frame assembly/parsing, error recovery, network stacks |

[![ASIC architecture showing the host loading microcode into SRAM, the VLIW sequencer controlling the engine-lets, and frames passing through the FIFOs, shifter, line coder and crossbar to eight protocol pins.](docs/architecture/asic-datapath.svg)](docs/architecture/asic-datapath.svg)

### Watch the VLIW sequencer execute a flash read

[![RTL replay of spi_flash.pasm. The program counter highlights each issued instruction. At PC 03, three control lines light up together to load the shifter, pop the FIFO and start timer 0.](docs/architecture/vliw-execution.svg)](docs/architecture/vliw-execution.svg)

Watch **PC 03**. On one rising core-clock edge, the shifter takes `0x9F000000` from the FIFO, the FIFO drops from one word to zero, and timer 0 starts counting. The sequencer then loops through **PC 04 and 05** while the flash samples the eight command bits on MOSI. PC 05 is the branch delay slot imposed by the one-cycle SRAM fetch. While it executes, timer 0 and the shifter keep clocking out the byte. When the shifter finishes, **PC 08** branches back to PC 03 through its delay slot to launch the next byte. The replay pauses on selected clocks from the SPI RTL bench. [Microcode](compiler/proto-asm/examples/spi_flash.pasm) · [Rebuild the replay](sim/scope/#replaying-the-vliw-sequencer)

### Watch pad 0 switch from UART to SPI

[![One simulated ASIC sends a UART character on pad 0, reloads its control SRAM, then uses pad 0 as SPI MOSI to read a flash ID.](docs/architecture/protocol-switch.svg)](docs/architecture/protocol-switch.svg)

Pad 0 first sends the UART character `A`, least-significant bit first. Between transactions, the host halts the sequencer, configures the SPI pins and loads a 13-word program. Pad 0 then sends the flash command `0x9F`, most-significant bit first. The flash replies `85 60 17` on pad 5. Both transfers and the SRAM writes come from one RTL simulation. [Rebuild the handoff](sim/scope/#animating-a-protocol-change)

### Four protocols added after RTL freeze

USB packet framing, SWD, JTAG, and PS/2 each needed a different pin sequence. SWD shows how a program changes **who drives a wire** in the middle of a read. To read the debug port’s ID register, the ASIC drives the eight request bits of `0xA5` on SWDIO, least significant bit first. It then releases the pin for one SWCLK cycle. The target takes over and sends three acknowledgement bits. The sequencer samples them and branches. [SWD microcode](compiler/proto-asm/examples/swd.pasm)

[![SWD WAIT trace from the RTL bench. The ASIC drives eight request bits, both drivers release for one clock, the target drives 0 1 0, and both release again.](docs/architecture/swd-turnaround.svg)](docs/architecture/swd-turnaround.svg)

On **OK**, the ASIC clocks in 32 data bits and checks even parity. The test target returns ID `0x0BC12477` in a 46-clock transfer. Flipping the parity bit clears the validity flag. On **WAIT** or **FAULT**, the transfer ends after 13 clocks. The tagged status tells the Rust caller whether it can retry the request or should report a fault. The trace above shows the WAIT case sampled at each rising edge in the full-core test. [RTL bench](sim/regress/tb_swd.sv) · [Rust response handling](firmware/host-bus/src/generated_host.rs)

### What programmable CAN costs

Before the freeze, we removed the fixed-function CAN frame controller. Its replacement uses the shared bit stuffer, CRC, timer, and arbitration monitor. Microcode handles frames on the wire while Rust tracks transmit and receive errors and bus-off recovery. That flexibility costs instruction memory. The current CAN program occupies **254 of 256 words**. The optimized and default builds produce identical images. CAN writes absolute trap-handler addresses 136 and 152, so the optimizer skips transformations that would move those instructions. [CAN microcode](compiler/proto-asm/examples/can.pasm) · [Optimizer](compiler/proto-dsl/lib/lower.ml) · [Host error handling](firmware/host-bus/src/can.rs)

---

## 2. Verified protocols and line-coding modes

All **44 protocols** (**44 OCaml compiler specifications** in [`specs.ml`](compiler/proto-dsl/lib/specs.ml), [`specs_wave1.ml`](compiler/proto-dsl/lib/specs_wave1.ml), [`specs_wave2.ml`](compiler/proto-dsl/lib/specs_wave2.ml), [`specs_wave3.ml`](compiler/proto-dsl/lib/specs_wave3.ml), and [`specs_held_out.ml`](compiler/proto-dsl/lib/specs_held_out.ml), reproducing **41/41 committed `.hex` binaries bit-for-bit** and passing **41/41 static `Timing_cert` proofs**) are verified on the unmodified **Frozen Gate `G1`** RTL (`18493a2`). IrDA SIR is a selectable line-coding mode for UART frames. Rates below describe the protocol or design target; the last column summarizes RTL, `4x4` post-P&R `GATES=yes` gate-level, independent `sigrok-cli` (`29/29` PASS), and live Tang Nano 20K (`50.143 MHz`) + Rigol MHO954 hardware evidence (`43/43` PASS). USB and Ethernet pin tests use digital models of the Wing; physical interoperability on Rev B awaits board bring-up. [OCaml specifications](compiler/proto-dsl/lib/specs.ml) · [Sealed-draw held-out round (8/8)](docs/project/HELD_OUT_ROUND.md) · [Post-freeze 20/20 census](docs/project/POST_FREEZE_CENSUS.md) · [Scope verification (43/43 PASS)](docs/hardware/SCOPE-VERIFICATION.md) · [Interactive viewer](docs/viewer/index.html) · [Wing test setup](hardware/tt-proto-wing/README.md)

### Baseline protocols (1–16)

| # | Protocol or mode | Rate or setting | Words | Evidence |
|---:|---|---|---:|---|
| 1 | UART TX / RX | Up to 3.125 Mbaud | 7 | RTL framing & loopback; live Tang Nano 20K DREQ-paced TX (`328/328`B) & RX FIFO (`52/52`B + overflow) via Pin 25; MHO954 scope verified `115200` 8N1 (`[0x55, 0x41, 0x00, 0xFF]`, `+0.000%`, `1.0 ns` pp jitter). [RTL](sim/regress/tb_fpga_uart_loopback.sv) · [FPGA](fpga/README.md#27-staging-fifos--dma-verification) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#36-uart-115200-8n1-uart_goldenjson) |
| Mode | IrDA SIR over UART | 115.2 kbit/s tested | — (CSR) | Full-core RTL & `4x4` GL (`CSR_LINE_MOD_CONFIG` over UART); live Tang Nano 20K (`4/4`B) and MHO954 scope decode (`1.694 µs` 3/16 pulse, `0` errs). [RTL](sim/regress/tb_proto_core.sv#L1527) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#37-irda-sir-115200-316-bit-active-low-pulse) |
| 2 | SPI flash | Modes 0–3, up to 12.5 MHz | 13 | RTL checks all 4 modes + flash model (`0x9F`/`0x03`); OCaml `spi_flash` matches `.hex` bit-for-bit; live Tang Nano 20K + MHO954 Mode 0 capture (`1.003 MHz`, `[0x03, 0x00, 0x1A]`, `0.000%`). [RTL](sim/regress/tb_spi_flash.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#39-spi-mode-0-spi_goldenjson-vector-0) |
| 3 | I²C EEPROM write | 100 / 400 kHz | 198 | Straight-line `i2c_eeprom` OCaml spec matches `.hex` bit-for-bit; RTL 24LC64 model (`DE AD BE EF` @ `0x0010`); MHO954 Fast-Mode `397.96 kHz` (`-0.001%`, push-pull). [RTL](sim/regress/tb_i2c_eeprom.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#311-i²c-fast-mode-400-khz-eeprom-i2c_eepromhex) |
| 4 | SMBus 2.0 + PEC | 100 kHz | 131 | OCaml `smbus_pec_write` bit-exact `.hex`; RTL write + CRC-8 + NACK + bad-PEC tests; MHO954 `100.085 kHz` `0x5A` write `[0x21, 0x5A, 0x7B]`, PEC residue `0x00` (push-pull). [RTL](sim/regress/tb_smbus.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#35-smbus-20--pec-0x5a-write-byte) |
| 5 | Dallas / Maxim 1-Wire | Standard / Overdrive | 74 | OCaml `onewire_master` bit-exact `.hex`; RTL `READ_ROM` (`0x33`) + 64-bit Dallas CRC-8; MHO954 `480.07 µs` standard Reset + `0x33` (push-pull). [RTL](sim/regress/tb_onewire.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#32-dallas--maxim-1-wire-onewire_masterhex) |
| 6 | DMX512-A | 250 kbaud | 7 | OCaml `dmx512` kernel; RTL checks BREAK, MAB, start code, and 16 channels; MHO954 `92.00 µs` BREAK, `12.01 µs` MAB, `250.000 kbaud` (`+0.000%`), 8-ch RGBW (`0` errs). [RTL](sim/regress/tb_dmx512.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#33-ansi-e111-dmx512-a-8-channel-rgbw-universe) |
| 7 | LIN 2.2A | 19.2 kbaud | 7 | OCaml `lin_2_2` kernel; RTL checks break, sync, PID, 4 data bytes, and enhanced checksum; MHO954 `19,207.1 Hz` (`+0.037%`), `13.00`-bit Break, `0x55`, `PID=0xA3`, `[0x11..0x44]`, `0xB1`. [RTL](sim/regress/tb_lin.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#34-lin-22a-id--0x23) |
| 8 | SAE J2716 SENT | 3 µs tick | 191 | OCaml `sent_frame` bit-exact `.hex`; RTL + MHO954 verified `3.0000 µs` tick (`-0.001%`, `max_err = 8.8 ns`), `Ch1=0x123`, `Ch2=0x456`, `CRC-4=0x8`. [RTL](sim/regress/tb_sent.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#31-sae-j2716-sent-sent_framehex) |
| 9 | CAN 2.0A / 2.0B | Up to 1 Mbit/s | 254 | OCaml `can_2_0b` bit-exact `.hex`; RTL, `4x4` GL cocotb, RP2350 PIO (`501.4 kbit/s` & `1.003 Mbit/s` `FRAME_OK`), and MHO954 Vec 0 (`0x123`, `1` stuff bit) & Vec 1 (`0x7FF`, `7` stuff bits). [RTL](sim/regress/tb_proto_core.sv) · [PIO](sim/regress/tb_rp2350_pio_can.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#38-can-20b-can_goldenjson-vectors-0--1) |
| 10 | 10BASE-T Ethernet | 10 Mbit/s | 111 | OCaml `eth_10baset` bit-exact `.hex`; RTL + `4x4` GL + offline TLS 1.3 HTTPS loopback; MHO954 (`4 GSa/s`) verified `78/78` Clause 14 Manchester intervals at `10.029 Mbit/s` (`max_err = 0.22 ns`) + `TP_IDL` + `100 ns` NLP. [RTL](sim/regress/tb_eth_10baset.sv) · [HTTPS](#an-https-request-over-emulated-10base-t) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#314-10base-t-ethernet-eth_10basethex-10029-mbits-manchester-tx) |
| 11 | USB 1.1 low-speed | 1.5 Mbit/s | 48 | Post-G1; OCaml `usb_ls` bit-exact `.hex`; RTL + `4x4` GL SETUP/DATA0/EOP/ACK; MHO954 verified `35/35` NRZI+6-ones+SE0 intervals (`1.500 Mbit/s`, `max_err = 16.72 ns`, single-leg `D-`). [RTL](sim/regress/tb_usb_ls.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#312-usb-11-low-speed-usb_lshex-1500-mbits) |
| 12 | Arm SWD (`ADIv5.2`) | Up to 8.36 MHz (FPGA) | 106 | Post-G1; OCaml `swd` bit-exact `.hex`; RTL + `4x4` GL OK/WAIT/FAULT/parity; live Tang Nano → Metro RP2350 read `DPIDR = 0x4C013477` (`1,000/1,000` clean up to `8.357 MHz`); MHO954 host `0xA5` TX + turnaround. [RTL](sim/regress/tb_swd.sv) · [RP2350](docs/hardware/SWD-RP2350-BRINGUP.md) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#310-arm-swd-host-tx-target-detached) |
| 13 | IEEE 1149.1 JTAG | Up to 10 MHz | 38 | Post-G1; OCaml `jtag` bit-exact `.hex`; RTL + `4x4` GL TAP walk & IDCODE; MHO954 verified `43` TCK (`993.85 kHz`), 5× TLR, 32b `Shift-DR`, `run_test_idle`. [RTL](sim/regress/tb_jtag.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#62-new-captures-summary-1735-19-additional-protocols) |
| 14 | PS/2 keyboard / aux | 10–16.7 kHz | 46 | Post-G1; OCaml `ps2` bit-exact `.hex`; RTL + `4x4` GL host/device & parity fault; MHO954 (`12,535.1 Hz` device-clock TX) decoded `3/3` frames `[0x1C, 0xF0, 0x1C]`, `0` errs. [RTL](sim/regress/tb_ps2.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#315-ps2-keyboard-12535-khz-makebreak-a) |
| 15 | USB 1.1 / 2.0 full-speed | 12 Mbit/s @ 48 MHz | 52 | Post-G1; OCaml `usb_fs` bit-exact `.hex`; RTL + `4x4` GL SETUP/DATA0/8-clk SE0/ACK; MHO954 verified `34/34` NRZI+6-ones+SE0 intervals (`12.536 Mbit/s`, `max_err = 0.64 ns`). [RTL](sim/regress/tb_usb_fs.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#313-usb-11--20-full-speed-usb_fshex-12536-mbits) |
| 16 | I²C looped page write | 100 / 400 kHz | 81 | Compact looped variant (`i2c_eeprom_looped`, `59%` smaller than straight-line #3); OCaml spec matches `.hex` bit-for-bit; verified on 24LC64 RTL bench. [RTL](sim/regress/tb_i2c_eeprom.sv) · [OCaml](compiler/proto-dsl/lib/specs.ml) |

### Post-freeze 20/20 expansion census (17–36)

All 20 pre-registered post-freeze protocols below were added with **zero edits to `rtl/`** (`git diff 18493a2 HEAD -- rtl/` empty), specified in typed OCaml ([`specs_wave1.ml`](compiler/proto-dsl/lib/specs_wave1.ml), [`specs_wave2.ml`](compiler/proto-dsl/lib/specs_wave2.ml), [`specs_wave3.ml`](compiler/proto-dsl/lib/specs_wave3.ml)) with bit-for-bit `.hex` match, certified (`0` violations) by `Timing_cert`, and verified on both RTL (`sim/regress/`) and the hardened `4x4` `GATES=yes` netlist (`tinytapeout/test/test.py`), plus live Rigol MHO954 scope captures for all 18 wire-driving protocols ([§6 gallery](docs/hardware/SCOPE-VERIFICATION.md#6-post-freeze-expansion--jtag-hardware-verification-2026-11-22-append-only)):

| # | Protocol | Rate or setting | Words | Evidence (OCaml bit-exact · RTL · `4x4` GL · Live MHO954 Scope) |
|---:|---|---|---:|---|
| 17 | **IEEE 802.3 MDIO (Clause 22)** | 1–3.125 MHz MDC | 53 | RTL + `4x4` GL (PHY Read `0x2000` + `NO_ACK`); MHO954 `mdio`: `32b` preamble + Read `PHY=5, REG=2` (`64` MDC @ `993.4 kHz`, PHY detached). [RTL](sim/regress/tb_mdio.sv) · [Scope](docs/hardware/scope_captures/mdio.png) |
| 18 | **HDLC / SDLC (5-ones stuffed)** | 1–3.125 Mbit/s | 74 | RTL + `4x4` GL (`0x7E` SYNC + 5-ones stuffing + CRC-16-CCITT); MHO954 `flux`: `15/15` intervals (`0xA5FF_3C7E`, FCS `0xD94C`, `RMS = 5.17 ns`). [RTL](sim/regress/tb_hdlc.sv) · [Scope](docs/hardware/scope_captures/hdlc.png) |
| 19 | **WS2812B / SK6812** | 800 kHz PWM | 30 | RTL + `4x4` GL (`420/840 ns` + `>50 µs` LOW latch); MHO954 `flux`: `23/23` intervals (`0xAA5533`, **`max_err = 0.79 ns`**). [RTL](sim/regress/tb_ws2812b.sv) · [Scope](docs/hardware/scope_captures/ws2812b.png) |
| 20 | **DShot600 ESC** | 600 kbps PWM | 23 | RTL + `4x4` GL (`37.5%/75%` duty + XOR CRC + `>=20 µs` dead time); MHO954 `flux`: `15/15` intervals (`0x831A`, **`max_err = 0.77 ns`**). [RTL](sim/regress/tb_dshot600.sv) · [Scope](docs/hardware/scope_captures/dshot600.png) |
| 21 | **MDIO Clause 45 (Extended PHY)** | 1–3.125 MHz MDC | 68 | RTL + `4x4` GL (Address → Write → Read); MHO954 `mdio`: `2/2` back-to-back frames (`128` MDC: Addr `0x1234` + Write `0xCAFE`). [RTL](sim/regress/tb_mdio_c45.sv) · [Scope](docs/hardware/scope_captures/mdio_c45.png) |
| 22 | **MIL-STD-1553B** | 1.0 Mbit/s Manchester II | 39 | RTL + `4x4` GL (Cmd `+1.5T/-1.5T` & Data `-1.5T/+1.5T` sync + odd parity); MHO954 `flux`: `12/12` intervals (`0x2C61`, **`max_err = 0.35 ns`**). [RTL](sim/regress/tb_mil1553.sv) · [Scope](docs/hardware/scope_captures/mil1553.png) |
| 23 | **Philips I²S Audio** | 1.0 MHz BCLK (16b stereo) | 46 | RTL + `4x4` GL (1-BCLK Philips LRCK lead, full-duplex); MHO954 `spi` (`17b`): `L = 0x5A3C`, `R = 0xC3A5` (`34` BCLK @ `987.3 kHz`). [RTL](sim/regress/tb_i2s_audio.sv) · [Scope](docs/hardware/scope_captures/i2s_audio.png) |
| 24 | **NEC IR Remote** | `T = 562.5 µs` pulse-dist | 47 | RTL + `4x4` GL (TX + `Timer1` `1.5T` RX); MHO954 `flux`: `33/33` intervals (`9.0/4.5 ms` leader + `0xBA45_FF00` + stop, `-12 ppm`). [RTL](sim/regress/tb_nec_ir.sv) · [Scope](docs/hardware/scope_captures/nec_ir.png) |
| 25 | **Philips RC-5 IR** | 14b Manchester | 27 | RTL + `4x4` GL (TX + self-clocked Manchester RX); MHO954 `flux`: `10/10` intervals (`0x394C`, **`max_err = 9.12 ns`**). [RTL](sim/regress/tb_rc5_ir.sv) · [Scope](docs/hardware/scope_captures/rc5_ir.png) |
| 26 | **ISO/IEC 7816-3 Smartcard (`T=0`)** | 9600 bps 8E2 | 43 | RTL + `4x4` GL (open-drain TX + guard-time NACK + ATR RX); MHO954 `uart` (`8E`): `[0x00, 0xA4, 0x04, 0x00]` @ `9,600.0 Hz`, `0` errs (PP `OE=4`). [RTL](sim/regress/tb_iso7816.sv) · [Scope](docs/hardware/scope_captures/iso7816.png) |
| 27 | **Modbus RTU (RS-485)** | 19.2 kbaud + `DE` + `T3.5` | 56 | RTL + `4x4` GL (`DE` gating + hardware CRC-16-IBM RX); MHO954 `uart`: `[0x01, 0x03, 0x40, 0x21]` @ `19,200.0 Hz` + live `DE` gate on CH2. [RTL](sim/regress/tb_modbus_rtu.sv) · [Scope](docs/hardware/scope_captures/modbus_rtu.png) |
| 28 | **MIDI (`31.25 kbps`)** | 31,250.0 bps (`0 ppm`) | 33 | RTL + `4x4` GL (full-duplex MIDI OUT/IN + Running Status); MHO954 `uart`: `[0x90, 0x3C, 0x7F, 0x40]` @ exact `31,250.0 Hz` (`+0.000%`). [RTL](sim/regress/tb_midi.sv) · [Scope](docs/hardware/scope_captures/midi.png) |
| 29 | **SPI Target (Mode 0 Responder)** | External `SCLK` + `CS#` | 36 | RTL + `4x4` GL (`SHIFT_CLK_PIN` external clock, Hi-Z `MISO` when `CS#=1`; target-only responder requires external master). [RTL](sim/regress/tb_spi_target.sv) |
| 30 | **I²C Target (7-bit Responder)** | External `SCL` + HFT match | 106 | RTL + `4x4` GL (`sbb01_hft_filter` address match `0x50` ACK / `0x33` NACK, open-drain Write & Read; target-only responder). [RTL](sim/regress/tb_i2c_target.sv) |
| 31 | **Arm SWD Read/Write + AP** | Full DP/AP R/W + parity | 140 | RTL + `4x4` GL (54-clock write w/ 1-bit Galois LFSR HW parity); **live Tang Nano → Metro RP2350 ADIv6 Core 0 AHB5 MEM-AP write (`0xCAFEBABE → 0x1337C0DF → 0xCAFEBABE`)** independently confirmed over target USB CDC + MHO954 CH1/CH2 54-clock wire decode (`REQ=0xBB`, `ACK=001`, `PAR=1`). [RTL](sim/regress/tb_swd_rw.sv) · [RP2350 AP R/W](docs/hardware/SWD-RP2350-BRINGUP.md#7-addendum-2026-11-22-live-adiv6-ahb5-mem-ap-write-independent-target-verification-readback--restoration) · [Scope PNG](docs/hardware/scope_captures/swd_rp2350_ap_write.png) · [Target FW](firmware/swd-target-rp2350/README.md) |
| 32 | **HDMI-CEC (Arbitrated)** | `100 µs` tick (`37T/8T` Start) | 98 | RTL + `4x4` GL (open-drain + SBB-04 `arb_lost` + ACK/NACK); MHO954: `10/10` bit periods, `Start=3.70 ms`, `Data=0x40`, `EOM=1` (PP `OE=4`). [RTL](sim/regress/tb_hdmi_cec.sv) · [Scope](docs/hardware/scope_captures/hdmi_cec.png) |
| 33 | **SIA Wiegand-26** | `50 µs` dual-line `D0`/`D1` | 42 | RTL + `4x4` GL (LFSR bit tap + SIA Even/Odd parity); MHO954 dual-channel `flux`: `26/26` pulses (`Fac=0x42, Card=0x1337`), **`0` collisions**. [RTL](sim/regress/tb_wiegand26.sv) · [Scope](docs/hardware/scope_captures/wiegand26.png) |
| 34 | **APA102 / DotStar** | 3.13–6.25 MHz SPI burst | 17 | RTL + `4x4` GL (128 zero-gap auto-chained clocks); MHO954 `spi`: `16/16` bytes (`0x00000000`, `0xFF3C5AA5`, `0xEF112233`, `0xFFFFFFFF`) @ `3.134 MHz` (`-0.002%`). [RTL](sim/regress/tb_apa102.sv) · [Scope](docs/hardware/scope_captures/apa102.png) |
| 35 | **DHT22 / AM2302 Sensor** | `20T` start + 40b `Timer1` RX | 55 | RTL + `4x4` GL (host start + presence + 40b `{RH, Temp, Csum}` RX); MHO954: exact `20T` host start **`-Width = 1000.00 µs`** (`+0.06 µs`, sensor detached, PP `OE=4`). [RTL](sim/regress/tb_dht22.sv) · [Scope](docs/hardware/scope_captures/dht22.png) |
| 36 | **IEC 60958 / S/PDIF BMC** | 6.268 MHz cell (`48.97 kHz`) | 20 | RTL + `4x4` GL (`B` & `W` 3-cell invalid-BMC preambles + even parity); MHO954 `flux`: `41/41` intervals (`128` UI cells, **`max_err = 0.41 ns`**). [RTL](sim/regress/tb_spdif_bmc.sv) · [Scope](docs/hardware/scope_captures/spdif_bmc.png) |

### Sealed-draw held-out round (`drand` round `6692565`, 37–44)

To eliminate both **selection bias** and **self-authored decoder circularity**, we pre-registered a 24-protocol zero-overlap pool backed exclusively by official upstream `libsigrokdecode` decoders ([`HELD_OUT_POOL.json`](docs/project/HELD_OUT_POOL.json), commit `626a316`, pushed at `2026-12-02T10:38:43Z` while `drand` mainnet was at round `6692563`) strictly *before* League of Entropy round `6692565` emitted (`2026-12-02T10:39:30Z`). All **8/8** drawn protocols fit on the unmodified **Frozen Gate `G1` RTL (`18493a2`, zero `rtl/` edits)** in `20–55` SRAM words (`7.8%–21.5%` of `256×64` SRAM), spanning storage (`sdcard_spi` live hardware CRC-7), architectural lighting (`dsi` hardware Manchester), wireless power (`qi_wpc` exact `2 kbps` BMC), single-wire MCU debug (`swim` `4 MHz` asymmetric PWM + bidirectional ACK), multi-slot audio (`tdm_audio`), legacy active-HIGH/LSB EEPROMs (`microwire`, `sda2506`), and RF/CW streaming (`morse`). Every protocol passes OCaml bit-exact compilation, `Timing_cert`, RTL, `4x4` `GATES=yes` GL cocotb (where `test_microwire_gl` caught a real 2-cycle pad-synchronizer settle margin fixed purely in microcode), independent `sigrok-cli` decode (**8/8** RTL + **5/8** directly off live analog MHO954 `.csv` traces), and live `4x4` GL Tang Nano 20K + MHO954 capture ([Full analysis & verification audit](docs/project/HELD_OUT_ROUND.md#5-why-this-round-matters-methodological--architectural-significance) · [Live `4x4` GL Scope §8](docs/hardware/SCOPE-VERIFICATION.md#8-sealed-draw-held-out-round-drand-round-6692565-live-4x4-gl-hardware-verification-2026-12-02-append-only)):

| # | Protocol | Rate or setting | Words | Evidence (OCaml bit-exact · `Timing_cert` · RTL · `4x4` GL · `sigrok-cli` · Live MHO954 Scope) |
|---:|---|---|---:|---|
| 37 | **TDM Multi-Channel Audio** | 4×16b full-duplex PCM | 34 | RTL + `4x4` GL + `sigrok-cli` (`tdm_audio`: `Ch1: 1234`, `Ch2: 5678`, `Ch3: 9abc`, `Ch4: def0`); MHO954 2-ch capture (`FSYNC` 1-BCLK lead + `BCLK`). [RTL](sim/regress/tb_tdm_audio.sv) · [Scope](docs/hardware/scope_captures/tdm_audio.png) |
| 38 | **Siemens SDA 2506-5 EEPROM** | LSB-first + `CE#` strobe | 34 | RTL + `4x4` GL + `sigrok-cli` (`sda2506`: `Write to 2A: A5`); MHO954 2-ch capture (`CLK`/`DATA` LSB-first + idle-LOW fallback). [RTL](sim/regress/tb_sda2506.sv) · [Scope](docs/hardware/scope_captures/sda2506.png) |
| 39 | **STM8 SWIM Debug Bus** | `4 MHz` asymmetric PWM | 30 | RTL + `4x4` GL + `sigrok-cli` (`swim`: `synchronization frame`, `ack`, `system reset`); live MHO954 `.csv` directly decoded by `sigrok-cli`. [RTL](sim/regress/tb_swim.sv) · [Scope](docs/hardware/scope_captures/swim.png) |
| 40 | **ITU Morse Code (CW/OOK)** | 1T-quantized OOK stream | 20 | RTL + `4x4` GL + `sigrok-cli` (`morse`: `"sos"`); live MHO954 `.csv` directly decoded by `sigrok-cli`. [RTL](sim/regress/tb_morse.sv) · [Scope](docs/hardware/scope_captures/morse.png) |
| 41 | **DSI Lighting (Tridonic)** | HW Manchester (`pol=1`) | 27 | RTL + `4x4` GL (`SBB-02` Manchester + priority mux stop bits) + live MHO954 `.csv` directly decoded by `sigrok-cli` (`dsi`: `Startbit: 1, Data: A5, Level: 64%`). [RTL](sim/regress/tb_dsi.sv) · [Scope](docs/hardware/scope_captures/dsi.png) |
| 42 | **Qi Wireless Power (WPC)** | `2 kbps` (`1,998.7 bps`) BMC | 20 | RTL + `4x4` GL (`SBB-05` `/32` prescaler + auto-chained BMC) + live MHO954 `.csv` directly decoded by `sigrok-cli` (`qi`: `Signal Strength: 200, Checksum OK`). [RTL](sim/regress/tb_qi_wpc.sv) · [Scope](docs/hardware/scope_captures/qi_wpc.png) |
| 43 | **SD Card SPI (+ HW CRC-7)** | Mode 0 + Galois $x^7+x^3+1$ | 55 | RTL + `4x4` GL (live `SBB-01` HW CRC-7 `0x95` + `R1` poll) + live MHO954 `.csv` directly decoded by `sigrok-cli` (`spi,sdcard_spi`: `CMD0`/`CMD16`). [RTL](sim/regress/tb_sdcard_spi.sv) · [Scope](docs/hardware/scope_captures/sdcard_spi.png) |
| 44 | **National Microwire (`93C46`)** | Active-HIGH `CS`, 9b cmd / 16b RX | 40 | RTL + `4x4` GL (caught 2-cycle pad-sync settle margin, fixed in microcode) + `sigrok-cli` (`microwire`: `cmd9=0b110000101`, `SO16=0xBEEF`); MHO954 2-ch capture. [RTL](sim/regress/tb_microwire.sv) · [Scope](docs/hardware/scope_captures/microwire.png) |

### Unique Silicon & Full-Stack Capabilities
* **Wire-to-Wire Tick-to-Trade & Protocol-Triggered `20 ns` Hardware Glitcher (`sbb01_hft_filter.sv` + `sbb05_glitch_gen.sv` + `sbb05_timestamp.sv`):** Hardware combinational 16-bit symbol comparator in `SBB-01` wired directly into `SBB-05`'s single-cycle glitch generator and 32-bit timestamp latch (`CSR_GLITCH_TRIGGER = 6`). In [`hft_tick_trigger.pasm`](compiler/proto-asm/examples/hft_tick_trigger.pasm) (`35` SRAM words, OCaml bit-exact & `Timing_cert` CERTIFIED), a single 64-bit VLIW bundle (`wait_until rx_frame_done, csr_write 0x41, 0x00`) disarms the trigger on the exact edge `glitch_pulse_out` latches HIGH — verified on RTL (`tb_hft_tick_trigger`, `22/22`), `4x4` `GATES=yes` GL cocotb (`test_hft_tick_trigger_gl`), and **live on Tang Nano 20K (`4x4` GL bitstream) + Rigol MHO954 at `2.00 GSa/s`**: streaming `[0x1111, 0xCAFE, 0x2222, 0xCAFE]` at `3.134 Mbit/s` fires **two exact single-cycle pulses (`19.908 ns` & `19.820 ns` vs. `19.943 ns` clock; Rigol badge `20.000 ns`)** *ONLY* on `0xCAFE` (`0` false triggers on `0x1111`/`0x2222`), arriving **`21.3 ns` before bit 15 even ends on the wire** with **`21 ps` (`0.021 ns`) pulse-to-pulse jitter** ([Live MHO954 scope capture §9](docs/hardware/SCOPE-VERIFICATION.md#9-wire-to-wire-tick-to-trade--protocol-triggered-20-ns-hardware-glitcher-2026-12-02-append-only) · [PNG](docs/hardware/scope_captures/hft_tick_trigger.png) · [Standalone `20.20 ns` glitcher §3.16](docs/hardware/SCOPE-VERIFICATION.md#316-20-ns-single-cycle-fault-injection-glitcher-sbb05_glitch_gensv)).

[![Live 2 GSa/s Rigol MHO954 capture of hft_tick_trigger on the 4x4 post-P&R GL netlist: CH1 shows 4 framed symbols [0x1111, 0xCAFE, 0x2222, 0xCAFE]; CH2 fires two exact 19.9 ns pulses ONLY on 0xCAFE with 21 ps jitter.](docs/hardware/scope_captures/hft_tick_trigger.png)](docs/hardware/scope_captures/hft_tick_trigger.png)

### An HTTPS request over emulated 10BASE-T

[![Animated sequence of the offline HTTPS test, from ARP and a one-slot collision retry through Manchester encoding to a decrypted HTTP 200 response.](docs/architecture/https-over-10base-t.svg)](docs/architecture/https-over-10base-t.svg)

The default test starts a TLS server on localhost and requests `/protocol-emulator-asic-competition/`. On the client, `smoltcp` resolves the gateway’s Ethernet address with ARP and opens a TCP connection. The test injects a collision on the first outbound IPv4 frame and checks that the generated Ethernet driver calculates a one-slot backoff (51.2 µs at 10 Mbit/s) and advances to its second attempt.

The host driver writes each frame to a modeled transmit FIFO. A Rust model encodes every FIFO word as Manchester half-bits, then decodes the waveform and verifies the Ethernet CRC-32. A virtual gateway forwards the TCP payload over a host socket and turns the reply into incoming Ethernet frames. To pass, the client must negotiate TLS 1.3, decrypt an HTTP 200 response, and find the expected page text. The RTL bench separately exercises the Ethernet microcode against the core. [Rust integration test](firmware/host-bus/tests/e2e_tls13_10baset.rs) · [RTL testbench](sim/regress/tb_eth_10baset.sv)

Run the test target from the repository root. By default it runs the loopback exchange and a separate frame-padding check entirely offline.

```sh
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset -- --nocapture
```

For the live variant, append `--ignored` to that command. The gateway connects to `blog.janestreet.com:443` and the client verifies the server certificate against Mozilla’s root certificates. If DNS or the initial TCP connection is unavailable, the test prints `[SKIP]` and returns.

---

## 3. OCaml EDSL (`proto-dsl`), Hardcaml `SBB-03`, and `#![no_std]` Rust Typestates

One typed OCaml specification describes the wire protocol, host-bus timing and firmware contract. The compiler emits microcode and register settings for the ASIC, transport settings for the microcontroller’s PIO, and Rust code for the host. [Protocol definitions](compiler/proto-dsl/lib/specs.ml) · [Compiler](compiler/proto-dsl/)

[![Three execution layers from one OCaml protocol specification, with Rust proofs, host-bus trace replay, ASIC regression tests and the HTTPS loopback example.](docs/architecture/protocol-toolchain.svg)](docs/architecture/protocol-toolchain.svg)

* **Zero-Cost Compile-Time Protocol Invariants (`firmware/host-bus/src/generated_host.rs`):** Typestate markers (`EthIdle` → `EthInFlight` → `EthBackoffRequired` tracking attempt count up to 16, `SwdIdle` → `SwdRequestSent`, `CanErrorActive` → `CanBusOff` requiring `permit_recovery()` + 128 observed idle runs, `UsbIdle` → `UsbTokenSent` → `UsbData0Sent`, etc.) enforce host/ASIC bus contracts at compile time on Cortex-M0+ (`thumbv6m-none-eabi`).
* **Self-Contained OCaml Typed RTL Model & Dual Equivalence ([`compiler/proto-dsl/lib/sbb03_hardcaml.ml`](compiler/proto-dsl/lib/sbb03_hardcaml.ml)):** Implements the VLIW sequencer in a self-contained typed OCaml `Signal`/`Reg` AST (Hardcaml-inspired API with `Bits`, `Signal`, `Cyclesim`, `Waveterm` ASCII waveforms, and programmatic Verilog emission — zero external Hardcaml OPAM dependency). Both OCaml `Cyclesim` and [`sim/regress/sbb03_seq_hardcaml.v`](sim/regress/sbb03_seq_hardcaml.v) compile from **one circuit representation**, verified directly **250/250 cycles** OCaml-to-SV against frozen [`rtl/sbb03_seq/sbb03_seq.sv`](rtl/sbb03_seq/sbb03_seq.sv) plus **1,657/1,657 cycles** SV-to-SV in [`tb_sbb03_hardcaml_equiv.sv`](sim/regress/tb_sbb03_hardcaml_equiv.sv).

---

## 4. Verification Methodology & Honest Audit

A received frame ends with a status word. Its low byte says how many bits are valid in the final 32-bit payload word. Zero encodes a full word. Kani found that packing and decoding a status word could change the count. For example, a raw count of 33 decoded as 33 the first time and as 32 after a round trip. The fix maps zero and counts of 32 or more to 32 on the first decode. Counts from 1 through 31 retain their value. The K5 proof checks that the decoded count survives a round trip for **any 32-bit status word**. [Decoder](firmware/host-bus/src/layer1.rs) · [K5 proof](firmware/host-bus/src/generated_host.rs)

| Verification Layer | Tooling & Artifacts | Result | Scope & Honest Caveat |
|---|---|---|---|
| **Async Bus & FIFO Formal Model** | **TLA+ / TLC** ([`formal/tla/`](formal/tla/README.md): `SBB07Irq`, `SBB07TxStream`, `SBB07RxStream`) | **68/68** RTL trace replay pass | Uncovered hazards `F1–F6` (IRQ W1C races, `HOST_DREQ` pacing, 33rd-bit frame demarcation) prior to freeze; abstracts packet payloads via Wolper data-independence |
| **Rust Codec & Invariant Proofs** | **Kani `0.68.0`** / CBMC (`#[cfg(kani)]` in `generated_host.rs`) | **5/5** harnesses (**307/307** CBMC checks) | Symbolic inputs exercise the invariants encoded in each harness, including the status-word round trip above. |
| **Datapath Bounded Proofs** | **Yosys `sat`** ([`formal/sbb02/`](formal/sbb02/), [`formal/sbb06/`](formal/sbb06/)) | **Pass** | Covers `sbb02` stuffer/destuffer & sync-word hunter + `sbb06` Gray/FIFO pointers; per-block formal does not yet span `sbb01`/`sbb04`/`sbb05` |
| **OCaml AST ↔ SV Lockstep Equiv** | **OCaml `Cyclesim` + Compiled Verilog ↔ Icarus** (`sbb03_hardcaml.ml`, `tb_sbb03_hardcaml_equiv.sv`) | **250/250 OCaml cycles + 1,657/1,657 SV cycles** (`0` mismatches) | Single-source `Signal+Reg` AST drives both OCaml `Cyclesim` and generated Verilog; directly verified against frozen `sbb03_seq.sv` |
| **RTL & Microcode Regression** | **Icarus / Verilator** ([`sim/run_regress.sh`](sim/run_regress.sh)) | **67 / 67 benches PASS** | 66 directed + golden-vector + dual-clock RP2040/RP2350 PIO + 20 post-freeze census + 8 sealed-draw held-out + HFT tick-to-trigger + autonomous USB LS/FS host benches (`tests/golden_vectors/`, [`tb_rp2350_pio_can.sv`](sim/regress/tb_rp2350_pio_can.sv)) plus constrained-random `proto_core` bench ([`tb_proto_core_crv.sv`](sim/regress/tb_proto_core_crv.sv), `+SEED=<n>`, **36/36 functional coverage bins = 100%**) |
| **OCaml EDSL, Timing Certifier & Assembler** | **Dune + `Timing_cert` + `proto-asm`** ([`compiler/proto-dsl/`](compiler/proto-dsl/), [`TIMING_CERTIFICATES.md`](docs/reviews/TIMING_CERTIFICATES.md)) | **408 / 408 checks PASS (`47/47` OCaml specs, `44/44` `.hex` bit-exact & CERTIFIED)** | Typed delay-slot-safe VLIW IR compiles all `47/47` OCaml specs (`44/44` committed `.hex` binaries bit-for-bit reproduced), binary-level static CFG WCET & delay-slot certification (`0` late paced edges, `0` illegal delay slots, `0` OOB branches, `imm_dest = 2` gating), and `19/19` Rust `proto-asm` tests |
| **Lean 4 Proof-Carrying Certifier** | **Lean `4.36.0` (zero Mathlib)** ([`formal/lean/`](formal/lean/README.md), [`gen_lean_artifacts.py`](scripts/gen_lean_artifacts.py)) | **`53` theorems PASS (`44/44` `.hex` kernel-checked, `0` `sorry`, `0` `ofReduceBool`)** | Supplements OCaml via translation validation: removes `Timing_cert` from the TCB across all `44/44` committed `.hex` binaries (`verifySafety_sound`, `verifyWcet_sound`, `4/4` non-vacuity checks), proves 64-bit VLIW ISA bijection (`spec/isa_csr.toml`), universal `SBB-05` fractional-N zero-drift bound (`∀ N F k`), and arbitrary-length `SBB-02` NRZI/Manchester/USB/HDLC/CAN codec invertibility & expansion bounds |
| **Independent `sigrok-cli` Cross-Check & Sealed Draw** | **Official `libsigrokdecode` + `drand` round `6692565`** ([`verify_sigrok.py`](scripts/verify_sigrok.py), [`HELD_OUT_ROUND.md`](docs/project/HELD_OUT_ROUND.md)) | **29 / 29 `sigrok-cli` PASS + `8/8` sealed draw** | Zero self-authored decoders: `8/8` held-out RTL waveforms + `21/21` live `4x4` GL MHO954 analog `.csv` scope captures (including `5/8` held-out protocols decoded straight off oscilloscope voltage traces) verified in CI; pool committed (`626a316`) strictly before `drand` round `6692565` emitted |
| **Host Firmware & 10BASE-T TLS** | **Cargo test + `thumbv6m` check** ([`firmware/host-bus/`](firmware/host-bus/)) | **38 unit + 2 CI e2e PASS** (+ live TLS 1.3 PASS) | Zero warnings on `thumbv6m-none-eabi --no-default-features`; Ethernet TX supports MAC frames up to 1512B (excluding preamble/SFD & FCS), rejecting 1513–1514B to preserve 32-bit word alignment |
| **Unbounded RTL ↔ Post-P&R GL Equiv** | **Yosys + ABC `dprove`** ([`formal/equiv/check_equiv.sh`](formal/equiv/check_equiv.sh)) | **PROVED (unbounded, `37 s`)** | Proves unbounded sequential equivalence of frozen Gate `G1` RTL against the extracted `4x4` post-P&R netlist (`3,166` latches, `39,343` nodes → `Networks are equivalent`) |
| **Mutation Testing (RTL & Microcode)** | **Isolated Mutation Harness** ([`scripts/run_mutations.py`](scripts/run_mutations.py), [`MUTATION_REPORT.md`](docs/reviews/MUTATION_REPORT.md)) | **Full suite: `131/132` RTL (`99.2%`) + `31/31` FW (`100%`) = `162/163` (`99.4%`)** | Runs isolated temporary copies with zero edits to `rtl/`; preflight kills **`43/43` (`100.0%`)** in `21 s`; full suite kills **`162/162` (`100.0%`)** of non-equivalent mutants in `60 s` (sole survivor `A114` formally proved equivalent via Yosys+ABC `dprove` in `0.04 s`: [`prove_a114_equiv.sh`](formal/equiv/prove_a114_equiv.sh)) |
| **Gate-Level & Physical Signoff** | **LibreLane 3.1 + KLayout + Cocotb + SDF** ([`tinytapeout/`](tinytapeout/README.md), [`signoff/`](tinytapeout/signoff/precheck_results.md), [`SDF_TIMING_FEASIBILITY.md`](docs/reviews/SDF_TIMING_FEASIBILITY.md)) | **43/43 GL cocotb + 9/9 TT prechecks + 60 MHz SDF PASS** | Tested against extracted `4x4` post-PnR Verilog netlist ([`tt_um_jfabienke_proto_emu.v`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v)) with vendored IHP SRAM behavioral model and slow-corner SDF (`SDF_ERRORS=0`, causal `+5.000/+3.000 ns` shifts); passing GDS ([`.gds`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.gds) / [`.oas`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.oas)) and 9/9 precheck report committed |
| **FPGA Prototyping & Live Scope** | **Yosys + `nextpnr-himbaechel` + Rigol MHO954** ([`fpga/`](fpga/), [`sim/scope/compare.py`](sim/scope/compare.py)) | **50.143 MHz** Tang Nano 20K (**44/44 live scope captures PASS**) | Live frozen `G1` & `4x4` GL bitstreams confirmed Metro RP2350 Arm SWD `DPIDR` `0x4C013477` (`1,000/1,000` clean up to `8.357 MHz`, [SWD report](docs/hardware/SWD-RP2350-BRINGUP.md)), DREQ-paced UART TX (`328/328`B) & RX FIFO (`52/52`B, Pin 25 pad read-back), and **44 live Rigol MHO954 capture triplets** (`.png` + `.csv` + `.compare.json`, `44/44` `PASS`) covering all 16 baseline protocols/glitcher, JTAG, 18/20 wire-driving census protocols, all **8/8** sealed-draw held-out protocols, and the **`20 ns` wire-to-wire HFT tick-to-trigger** (`21 ps` jitter) on the `4x4` GL bitstream ([Scope report](docs/hardware/SCOPE-VERIFICATION.md), [Interactive viewer](docs/viewer/index.html); 2-ch push-pull on GP25/GP26, single-leg USB without Wing U12; target-only `spi_target`/`i2c_target` verified on RTL + `4x4` GL). |

### 4.1 Lean 4 Formal Supplement & Translation Validation (`formal/lean/`)

To remove the unverified OCaml `Timing_cert` analyzer from the Trusted Computing Base (TCB) and prove universal (`∀ n : ℕ`) properties beyond bounded model checking — **without replacing OCaml or touching the frozen Gate `G1` RTL** — [`formal/lean/`](formal/lean/README.md) adds a self-contained **Lean `4.36.0`** library (`0` Mathlib dependencies, `~15 s` full pure-kernel `lake build`, enforced in CI via [`formal/lean/run_formal.sh`](formal/lean/run_formal.sh)).

A single-source generator ([`scripts/gen_lean_artifacts.py`](scripts/gen_lean_artifacts.py), verified with `--check`) pulls [`spec/isa_csr.toml`](spec/isa_csr.toml) into [`IsaSpec.lean`](formal/lean/ProtoSeq/IsaSpec.lean) and all `44` committed `compiler/proto-asm/examples/*.hex` images (with SHA-256 hashes, bit-period budgets, and **untrusted** reachability / backward-potential witnesses) into [`HexCorpus.lean`](formal/lean/ProtoSeq/HexCorpus.lean). Lean's `#print axioms` audit ([`check_axioms.lean`](formal/lean/check_axioms.lean)) confirms **`53 / 53` top-level theorems** depend solely on standard Lean axioms (`propext`, `Quot.sound`, `Classical.choice`) — **`0` `sorry`, `0` `native_decide`/`bv_decide` (`Lean.ofReduceBool`), and `0` custom axioms**:

| Module | Theorems Proven (Pure Lean Kernel) |
| :--- | :--- |
| [`Isa.lean`](formal/lean/ProtoSeq/Isa.lean) (`10` theorems) | All 28 VLIW slices partition `[63:0]` exactly (`totalSliceWidth = 64`); total 64-bit bijection `encode_decode` & `decode_encode`; `encode_nop` / `decode_zero`; all CSR addresses `< 0x80` and pairwise distinct; `relTargetNat_eq_bv` matches `BitVec.signExtend 8` |
| [`Sbb05FracBaud.lean`](formal/lean/ProtoSeq/Sbb05FracBaud.lean) (`10` theorems) | Universal (`∀ N F a0 k`) closed forms for `accAfter`, `totalStretches`, and `totalCycles`; **`zero_cumulative_drift`** (`< 1` clock phase error across all periodic reloads); `period_jitter_le_one` (`|T_i - T_j| ≤ 1`); exact 256-tick super-period; `fromStart_phase_error_lt_two_cycles`; UART `115200` `< 10 ppm` @ 60 & 48 MHz; exact `0 ppm` USB/10BASE-T/MIDI profiles |
| [`Sbb02Codecs.lean`](formal/lean/ProtoSeq/Sbb02Codecs.lean) (`15` theorems) | Universal arbitrary-length (`∀ xs : List Bool`) NRZI round-trip; Manchester round-trip + guaranteed mid-bit edge + exact DC balance; parameterized USB/HDLC (`n ≥ 1`, both `rpol`) invertibility, run-length safety, & expansion bound (`7/6` USB, `6/5` HDLC); full `usb_phy_chain_roundtrip`; parameterized CAN invertibility (`n ≥ 1`), run-length safety (`n ≥ 2`), & `5/4` CAN 2.0B expansion; `rx_decode_shannon_equiv` |
| [`Sbb03Cert.lean`](formal/lean/ProtoSeq/Sbb03Cert.lean) (`7` theorems) | Bit-exact `pcGen_shannon_equiv`; `loop_engine_exact_iterations` (`N + 1` body runs); `decodeCtrl_matches_isa`; exact 2-register SRAM pipeline `stepSeq`; `O(n)` **`verifySafety_sound`**, **`verifySafety_noTrap_sound`**, and backward-potential **`verifyWcet_sound`** ("No Late Paced Edge") |
| [`VerifyCorpus.lean`](formal/lean/ProtoSeq/VerifyCorpus.lean) (`11` top-level + `44` per-`.hex`) | Pure-kernel `decide` certification of **`44 / 44` committed `.hex` binaries** (`all_44_programs_safe_forever`, `all_44_programs_no_late_paced_edge` on Timer 0 & Timer 1, `42 / 44` unconditionally software-trap-free with exact `2` intentional `NEXT_TRAP_VEC` binaries: `onewire_master`, `smbus_pec`), plus **`4 / 4` negative non-vacuity checks** (rejecting delay-slot branches, OOB targets, wrong `imm_dest`, and *every* possible witness `∀ fwd rem` for a 3-cycle paced loop under `budget = 2`) |

* **Findings & Tiny Host-Side Hardening (`0` RTL bugs, `0` `.hex` bugs):** Lean found **zero defects** in frozen `rtl/`, `spec/isa_csr.toml`, or any of the `44/44` committed `.hex` binaries. While faithfully modeling [`rtl/sbb03_seq/sbb03_seq.sv:209`](rtl/sbb03_seq/sbb03_seq.sv#L209) (which gates `NEXT_BRANCH_ABS` targets to `0` unless `imm_dest = 2 = IMM_DEST_BRANCH_ABS`), formalization caught that the unverified OCaml [`Timing_cert`](compiler/proto-dsl/lib/timing_cert.ml) read `ins.imm` without checking `imm_dest = 2`. We added that gating plus an explicit `Invalid_branch_abs_imm_dest` violation and negative unit test (`test_c1.ml`, raising the OCaml suite to **`408 / 408`** checks) — purely host-side, leaving `git diff 18493a2 HEAD -- rtl/` empty. Formalization also surfaced two exact specification qualifications (both intentional hardware behaviors): CAN bit-stuffing at `n = 1` resets `postRun = 0` to prevent livelock ([`sbb02_tx_stuffer.sv:14`](rtl/sbb02_line/sbb02_tx_stuffer.sv#L14)), so invertibility holds for `n ≥ 1` while strict max-run `≤ n` holds for `n ≥ 2`; and periodic fractional-N timers launch with an unstretched initial `N`-cycle tick on `start_strobe` ([`sbb05_down_counter.sv:64`](rtl/sbb05_time/sbb05_down_counter.sv#L64)), giving `< 1` clock drift across reloads and `< 2` clocks from `start_strobe`.

> **AI-Assisted Engineering Disclosure (per the [competition FAQ](https://blog.janestreet.com/protocol-emulator-asic-competition/#faq)):** AI coding agents (Antigravity/Gemini and Claude, with independent review passes via Grok) were used heavily for RTL iteration, protocol microcode and OCaml EDSL authoring, testbench expansion, tooling, and documentation. Human architectural oversight — setting the composable VLIW + engine-let architecture, deciding to remove the early fixed-function CAN controller before the Gate `G1` freeze, designing the ProtoSeq Wing PCB, and operating the physical Tang Nano 20K / RP2350 / MHO954 bench — is logged in [`TIMELOG.md`](docs/project/TIMELOG.md). Agents were also used adversarially to audit one another for fixed-function leaks, overclaims, and measurement defects (e.g., [`DESIGN_ASSESSMENT.md`](docs/claude/DESIGN_ASSESSMENT.md) and [`docs/reviews/`](docs/reviews/)), and every claim in the final submission is gated by the deterministic verification suite above (`./scripts/preflight.sh --full`) plus live hardware captures.

---

## 5. Physical Implementation & Compact `4x4` Tile Allocation (`IHP SG13CMOS5L`, `60 MHz`)

* **Footprint (`4x4` Final Submission — half the `8x4` die area):** Hardened on a compact **`4x4`** (`16`-tile, `854.40 × 710.64 µm`, `0.607 mm²`) IHP SG13CMOS5L allocation (`tt_block_4x4_pgvdd.def`) from the exact same frozen Gate `G1` RTL (LibreLane `3.1.0.dev3`, `IHP-Open-PDK @ 2bbec75`):
  * **Cells & Utilization:** **`17,984` stdcells (`1,580` flops)** + `RM_IHPSG13_1P_256x64_c2_bm_bist` (`784.48 × 118.78 µm`) occupy **`56.44%`** of `4x4` (**`48.38%`** stdcell), cutting die area by **50.4%** vs. the earlier `8x4` run (`1.225 mm²` → **`0.607 mm²`**) while shortening routed wirelength (`777.98 mm` → **`773.60 mm`**) and max net length (`1,308 µm` → **`1,186 µm`**).
  * **Timing Closure (`60 MHz`, `16.66 ns` period with scaled TT-mux IO SDC):** **`+0.268 ns` slow-corner setup slack** (`Fmax = 61.01 MHz` at `1.08 V, 125 °C`, `0` violations), **`+4.290 ns` typ** (`+6.459 ns` reg-to-reg ⇒ `98.03 MHz`), **`+4.721 ns` fast**, `0` hold violations (`+0.108 ns` fast min).
  * **SRAM Integration & Signoff:** Custom LibreLane plugin ([`tinytapeout/librelane_plugin_proto_emu.py`](tinytapeout/librelane_plugin_proto_emu.py)) aligns `Metal4` PDN stripes across the SRAM macro (`Project.ExtendPowerStripes`) and inserts antenna diodes on SRAM inputs (`Project.DiodesOnSramPins`), achieving **`0` routing DRC, `0` KLayout DRC, `0` LVS errors, `0` antenna violations, `0.195 mV` worst IR drop**, **9/9 Tiny Tapeout prechecks** ([`precheck_results.md`](tinytapeout/signoff/precheck_results.md)), **unbounded RTL↔GL equivalence**, **43/43 black-box gate-level cocotb tests**, and **`60.02 MHz` slow-corner SDF causal perturbation proof** ([`SDF_TIMING_FEASIBILITY.md`](docs/reviews/SDF_TIMING_FEASIBILITY.md)).
  * **Committed Submission Package:** [`tt_um_jfabienke_proto_emu.gds`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.gds) · [`tt_um_jfabienke_proto_emu.oas`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.oas) · [`tt_um_jfabienke_proto_emu.lef`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.lef) · [`tt_um_jfabienke_proto_emu.v`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v) · [`metrics.json`](tinytapeout/signoff/metrics.json)

```text
  y=710.64 ┌──────────────┬───────────────────────────────────────────┐
           │ TT pins (43) │                                           │
           │ (top left,   │                                           │
           │ x≈30..191 µm)│                                           │
           ├──────────────┘                                           │
           │                                                          │
           │                     standard cells                       │
           │          17,984 cells · 1,580 flops · 48.38% util        │
           │     (SBB-01..07: VLIW seq, shifters/CRC/HFT, line        │
           │      coder/stuffer, crossbar, frac-N timers, FIFOs,      │
           │      host-bus · ~584 µm rows · M4 PDN over SRAM)         │
           │                                                          │
           │                ▲ 346 SRAM pins facing UP (y=122.56)      │
  y=122.56 ├───────────────────────────────────────────────────┬──────┤
           │          u_sram: RM_IHPSG13_1P_256x64_c2_bm_bist  │ ch.  │
           │          784.48 × 118.78 µm · orientation FS      │ 63.7 │
           │          (256 × 64 microcode SRAM, 1 macro)       │  µm  │
    y=0.00 └───────────────────────────────────────────────────┴──────┘
           x=0                                             x=787.84  x=854.40
```

![4x4 IHP SG13CMOS5L post-P&R die shot with SBB module floorplan overlay](tinytapeout/signoff/tt_um_jfabienke_proto_emu_4x4_annotated.png)

*Post-P&R module territories computed directly from the final LibreLane DEF placement via [`scripts/annotate_die_shot.py`](scripts/annotate_die_shot.py) ([unannotated KLayout GDS render](tinytapeout/signoff/tt_um_jfabienke_proto_emu_4x4.png)).*

* **Companion PMOD PHY Board ([`hardware/tt-proto-wing/`](hardware/tt-proto-wing/README.md)):** Editable KiCad schematic, routed four-layer PCB, fabrication files, netlist, and BOM for a 2×6 PMOD transceiver wing (`SN65HVD230` CAN PHY, 10BASE-T differential driver/comparator, USB low-speed host with switched 5 V VBUS and 15 kΩ data pulldowns, I2C/1-Wire pull-ups, SPI flash, and I2C EEPROM).

### Wing renders and design files

| Component side | Pmod and switch bank | Underside and pin labels |
| :---: | :---: | :---: |
| [![Top view of the components](hardware/tt-proto-wing/renders/component-side.png)](hardware/tt-proto-wing/renders/component-side.png) | [![Oblique view from the Pmod header](hardware/tt-proto-wing/renders/pmod-side.png)](hardware/tt-proto-wing/renders/pmod-side.png) | [![Underside showing connector and switch legends](hardware/tt-proto-wing/renders/underside.png)](hardware/tt-proto-wing/renders/underside.png) |

[Board guide and switch settings](hardware/tt-proto-wing/README.md) · [KiCad project](hardware/tt-proto-wing/TT-Proto-Wing.kicad_pro) · [Schematic PDF](hardware/tt-proto-wing/TT-Proto-Wing.pdf) · [BOM](hardware/tt-proto-wing/bom.csv) · [Fabrication and assembly ZIP](hardware/tt-proto-wing/TT-Proto-Wing-Rev-B.zip)

---

## 6. Reproduce Everything Locally

Inspect a recorded flash-ID transaction with the desktop telemetry CLI. Install it with `cargo install --locked --path tools/pemctl`, then run `pemctl verify` for a console report, `pemctl --agent-json verify` for machine-readable checks, or `pemctl --tui verify` to explore the pin transitions in Ratatui. Use `pemctl compare reference.json observed.json` to locate the first differing SPI bit or RX FIFO byte. All three modes work with the bundled RTL capture. [Run a fresh capture or connect a Pico service](tools/pemctl/)

Start with the first two commands to exercise the frozen core and run the offline HTTPS and frame-padding tests. Run them from the repository root with Icarus Verilog and Cargo installed. For the physical build, the Tiny Tapeout guide gives the GDS and precheck procedure and records all nine prechecks and forty-three gate-level tests. [Build and signoff record](tinytapeout/README.md)

```sh
# 67 self-checking RTL, protocol, post-freeze census, sealed-draw held-out, HFT glitcher, USB LS/FS host, and CRV benches
./sim/run_regress.sh

# Verify cryptographically sealed drand round 6692565 draw & 29/29 independent third-party sigrok-cli proofs
python3 scripts/held_out_draw.py --verify
python3 scripts/verify_sigrok.py

# Offline HTTPS over emulated 10BASE-T and Ethernet frame padding
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset

# OCaml EDSL compiler (47/47 specs) + Hardcaml Cyclesim equiv + 44/44 binary-level static timing certificates (408 checks)
(cd compiler/proto-dsl && dune test)

# Host-bus Rust unit tests + deterministic offline TLS 1.3 + smoltcp + 10BASE-T e2e test
cargo test --manifest-path firmware/host-bus/Cargo.toml

# Bare-metal RP2040/RP2350 #![no_std] build verification
cargo check --manifest-path firmware/host-bus/Cargo.toml --no-default-features --target thumbv6m-none-eabi

# Kani Bounded Model Checking formal proofs (requires kani-verifier 0.68+)
cargo kani --manifest-path firmware/host-bus/Cargo.toml

# Optional live internet TLS 1.3 test over emulated 10BASE-T PHY to blog.janestreet.com:443
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset -- --ignored --nocapture

# Tiny Tapeout RTL sync check & black-box cocotb tests (43/43 RTL and 43/43 post-PnR gate-level)
make -C tinytapeout check-sync
uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test
uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test GATES=yes PDK_ROOT="${PDK_ROOT:-$HOME/.pdk}"

# Formal unbounded RTL <-> post-P&R gate-level sequential equivalence (Yosys + ABC dprove)
./formal/equiv/check_equiv.sh

# Lean 4 pure-kernel proofs & 44/44 .hex binary certification (zero sorry / zero Mathlib)
./formal/lean/run_formal.sh

# Isolated RTL & firmware mutation testing (12/12 RTL + 31/31 FW = 100% in preflight; --all for 132 RTL + 31 FW)
python3 scripts/run_mutations.py --fw-mutants

# Single-command release preflight gate (sync, netlist check, Rust, OCaml, 67 RTL benches, 43 RTL + 43 GL cocotb, RTL<->GL equiv, mutations)
./scripts/preflight.sh --full
```

---

## 7. Judge's 5-Minute Code Reading Tour

1. **Architecture & Microcode ISA:** [`docs/architecture/ADD.md`](docs/architecture/ADD.md) and [`spec/isa_csr.toml`](spec/isa_csr.toml) (single source of truth generating `.svh`, `.ml`, and `.rs` definitions)
2. **Core Silicon, Sealed-Draw & Post-Freeze Proof:** [`rtl/proto_core.sv`](rtl/proto_core.sv) → [`rtl/sbb03_seq/sbb03_seq.sv`](rtl/sbb03_seq/sbb03_seq.sv) (VLIW engine) → [`rtl/sbb01_shift/`](rtl/sbb01_shift/) & [`rtl/sbb02_line/`](rtl/sbb02_line/) · [`docs/project/HELD_OUT_ROUND.md`](docs/project/HELD_OUT_ROUND.md) (`8/8` `drand 6692565` sealed-draw + `29/29` `sigrok-cli`) · [`docs/project/POST_FREEZE_CENSUS.md`](docs/project/POST_FREEZE_CENSUS.md) (`20/20` census on frozen `18493a2`)
3. **OCaml 3-Layer Compiler, Static Timing Certifier & Hardcaml Model:** [`compiler/proto-dsl/lib/specs.ml`](compiler/proto-dsl/lib/specs.ml), [`specs_wave1..3.ml`](compiler/proto-dsl/lib/), [`specs_held_out.ml`](compiler/proto-dsl/lib/specs_held_out.ml), [`lower.ml`](compiler/proto-dsl/lib/lower.ml), [`timing_cert.ml`](compiler/proto-dsl/lib/timing_cert.ml) ([`TIMING_CERTIFICATES.md`](docs/reviews/TIMING_CERTIFICATES.md)), and [`sbb03_hardcaml.ml`](compiler/proto-dsl/lib/sbb03_hardcaml.ml)
4. **Generated Typestates, Kani Proofs, TLS 1.3 & CLI Inspector:** [`firmware/host-bus/src/generated_host.rs`](firmware/host-bus/src/generated_host.rs), [`e2e_tls13_10baset.rs`](firmware/host-bus/tests/e2e_tls13_10baset.rs), and [`tools/pemctl/`](tools/pemctl/README.md)
5. **Formal Proofs, Mutation Audit, Physical Signoff & Interactive Viewer:** [`formal/README.md`](formal/README.md), [`docs/reviews/MUTATION_REPORT.md`](docs/reviews/MUTATION_REPORT.md) (`162/162 = 100%` non-equiv), [`tinytapeout/README.md`](tinytapeout/README.md), [`docs/hardware/SCOPE-VERIFICATION.md`](docs/hardware/SCOPE-VERIFICATION.md) (`44/44` live MHO954 captures), and [`docs/viewer/index.html`](docs/viewer/index.html)
6. **Scaling Up the Architecture:** [`docs/architecture/SCALING_UP.md`](docs/architecture/SCALING_UP.md) (from the Tiny Tapeout prototype to production board-management and line-rate framing ASICs)

<details>
<summary>Full Repository Layout</summary>

| Path | Contents |
|---|---|
| [`rtl/`](rtl/) | Frozen Gate `G1` SystemVerilog (`18493a2`, `git diff 18493a2 HEAD -- rtl/` empty): `proto_core.sv` and `sbb01`–`sbb07` |
| [`tinytapeout/`](tinytapeout/README.md) | `4x4` @ `60 MHz` IHP SG13CMOS5L submission `tt_um_jfabienke_proto_emu`, LibreLane SRAM plugin, committed GDS/OAS/LEF/netlist, `9/9` prechecks, `43/43` black-box cocotb tests |
| [`compiler/proto-dsl/`](compiler/proto-dsl/README.md) | OCaml 5 EDSL compiling `47/47` specs (`44/44` bit-exact `.hex`), `Timing_cert` static CFG certifier, PIO/Rust typestates, Kani proofs + Hardcaml `SBB-03` (`408/408` checks) |
| [`compiler/proto-asm/`](compiler/proto-asm/README.md) | Rust 64-bit VLIW assembler/disassembler with branch-delay checking & `45` `.pasm` / `44` `.hex` protocol images (`19/19` tests) |
| [`firmware/host-bus/`](firmware/host-bus/README.md) | `#![no_std]` RP2040/RP2350 PIO bus driver, `Layer1Driver`, CAN fault confinement, generated ZST typestates, Kani (`307/307`), offline/live TLS 1.3 e2e test |
| [`tools/pemctl/`](tools/pemctl/README.md) | Rust CLI, `--agent-json`, and Ratatui TUI capture decoder & verifier for SPI flash telemetry (`12/12` tests, Puya & Winbond W25Q32JV references, clock-drift timing budget) |
| [`formal/`](formal/README.md) | TLA+ host-bus/FIFO/IRQ models + `68/68` RTL trace replay (`formal/tla/`), `yosys sat` (`sbb02/`, `sbb04/`, `sbb06/`), unbounded Yosys+ABC `dprove` RTL↔`4x4` GL & `A114` proofs (`formal/equiv/`) |
| [`sim/`](sim/README.md) | `67` self-checking SystemVerilog regression, constrained-random coverage (`36/36` bins), RP2040/RP2350 PIO, and Hardcaml equivalence benches + `run_regress.sh` & `sim/scope/` |
| [`fpga/`](fpga/README.md) | Tang Nano 20K (`50.143 MHz`) wrapper, Gowin constraints, SPI oracle BIST, live SWD & `44/44` MHO954 scope verification |
| [`hardware/tt-proto-wing/`](hardware/tt-proto-wing/README.md) | 2×6 PMOD transceiver & target wing KiCad schematics, 4-layer PCB, fabrication ZIP, netlist, and BOM |
| [`spec/`](spec/README.md) & [`tests/`](tests/) | Single-source `isa_csr.toml` spec & golden protocol vector suites |
| [`docs/`](docs/README.md) | `ARS.md`, `ADD.md`, `SCALING_UP.md`, `SBB-01..09`, `HELD_OUT_ROUND.md`, `POST_FREEZE_CENSUS.md`, `SIGROK_VERIFICATION.json`, `TIMING_CERTIFICATES.md`, `MUTATION_REPORT.md`, interactive viewer (`viewer/`), hardware bring-up & scope reports (`hardware/`), TLA+ & hardening notes, `ROADMAP.md`, `TIMELOG.md` |

</details>

[MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
