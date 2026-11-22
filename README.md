# Protocol Emulator ASIC with Engine-Lets Driven by a 64-bit VLIW Sequencer

This is an open-source chip for the [Jane Street Protocol Emulator ASIC Competition](https://blog.janestreet.com/protocol-emulator-asic-competition/). It's a protocol emulator: eight general-purpose pins that become a UART, an SPI or I²C master/target, CAN, 10BASE-T Ethernet, USB, JTAG, Arm SWD, MDIO, MIL-STD-1553B, I²S, or S/PDIF depending on which program the host loads. The design is hardened on eight by four Tiny Tapeout tiles (`8x4`, `1724.16 × 710.64 µm`) on IHP's 130 nm SG13CMOS5L process and closes timing at 50 MHz with `+3.613 ns` slow-corner setup slack (`61.02 MHz` slow-corner Fmax).

Instead of one fixed controller per protocol, the chip has small shared hardware blocks, which we call engine-lets, for shifting bits, line coding, CRCs and pin timing. A 64-bit VLIW sequencer drives several of them on the same clock edge from a 256-word SRAM. Protocols are written in an OCaml description language and compiled to that microcode. An RP2040 or RP2350 running Rust firmware handles everything that can wait until the end of a frame. We've verified **36 protocols** on the frozen Gate `G1` RTL (including **20/20** pre-registered post-freeze protocols), **32/32** black-box gate-level tests on the `8x4` post-P&R netlist, and **35 live oscilloscope captures** on a Tang Nano 20K FPGA at 50.143 MHz.

![Simulated pin traces for UART, SPI, I²C, low-speed USB, 10BASE-T and IrDA SIR. Both USB lines go low at packet end.](docs/architecture/oscilloscope-sweep.gif)

*These six traces come from the ASIC’s SystemVerilog benches. Each row has its own time scale. Watch USB D+ (green) and D− (amber) meet at the low rail for two bit times at the end of the packet. [Reproduce the animation](sim/scope/) · [Original oscilloscope inspiration](https://blog.janestreet.com/protocol-emulator-asic-competition/oscilloscope-clean.png).*

The chip’s **engine-lets** shift bits, encode signals, calculate CRCs, and time pin transitions. A 64-bit **very long instruction word (VLIW)** tells several of them what to do on the same clock edge. In the SPI flash program, the instruction `shift_load, tx_pop, timer0 start periodic` loads the shifter, pops the FIFO, and starts the timer that clocks out the byte. The SWD program uses that same instruction to start a debug-port read. [SPI microcode](compiler/proto-asm/examples/spi_flash.pasm) · [SWD read walkthrough](#four-protocols-added-after-rtl-freeze)

After we froze the ASIC RTL at Gate `G1` (`18493a2`), we first added USB 1.1 low-speed, USB full-speed (`12 Mbit/s` at `48 MHz`), Arm SWD, JTAG, and PS/2, and then completed a **20/20 pre-registered post-freeze protocol census** (MDIO C22/C45, HDLC, WS2812B, DShot600, MIL-STD-1553B, I²S, NEC/RC-5 IR, ISO 7816-3, Modbus RTU, MIDI, SPI/I²C targets, full SWD R/W+AP, HDMI-CEC, Wiegand-26, APA102, DHT22, S/PDIF BMC — **36 protocols total**) on the exact same silicon. To verify the core against the freeze commit, run `git diff 18493a2 HEAD -- rtl/` from the repository root: the diff is empty. [Post-freeze 20/20 census](docs/project/POST_FREEZE_CENSUS.md) · [Changes since the freeze](https://github.com/jfabienke/jane-street-challenge/compare/18493a2...main) · [USB implementation](https://github.com/jfabienke/jane-street-challenge/commit/639e51c) · [SWD, JTAG, and PS/2 implementation](https://github.com/jfabienke/jane-street-challenge/commit/914fd09) · [USB Full-Speed implementation](https://github.com/jfabienke/jane-street-challenge/commit/4d3cee6)

[Reproduce the RTL and offline HTTPS tests](#6-reproduce-everything-locally) · [Protocol evidence](#2-verified-protocols-and-line-coding-modes) · [Tiny Tapeout 8x4 signoff record](tinytapeout/README.md#twelfth-harden-2026-11-21-8x4-competition-tile-allocation--frozen-gate-g1-rtl-3232-gl-cocotb--99-tt-precheck)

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
        <li><strong>Switch protocols on the same eight pins.</strong> Load a new program to talk to an SPI flash, send a CAN frame, drive WS2812B/S/PDIF, or read a JTAG device ID. <a href="#2-verified-protocols-and-line-coding-modes">16 baseline protocols</a> · <a href="docs/project/POST_FREEZE_CENSUS.md">20/20 post-freeze census (36 total)</a></li>
        <li><strong>Generate and decode signals in hardware.</strong> The line coder handles Manchester for Ethernet/1553B/RC-5, NRZI for USB, 5/6-ones stuffing for CAN/HDLC/USB, and short infrared pulses for IrDA SIR.</li>
        <li><strong>Run several operations in parallel.</strong> A 64-bit instruction can load the shifter, pop the transmit FIFO and start a timer in the same 20 ns clock cycle.</li>
        <li><strong>Stream frames to a microcontroller.</strong> The RP2040 or RP2350 uses PIO and DMA to move words across the host bus while Rust firmware handles retries and recovery.</li>
      </ul>
      <p><a href="#4-verification-methodology--honest-audit">Verification results: 56/56 SV benches, 32/32 8x4 GL cocotb tests, unbounded RTL↔GL equivalence, 33/33 timing certificates, and 35/35 live MHO954 scope captures</a></p>
    </td>
  </tr>
</table>

## TT-Proto-Wing Rev A

[![3D view of the TT-Proto-Wing showing its RJ45 jack, USB-A socket, four-position CAN/DMX terminal and eight-position DIP switch](hardware/tt-proto-wing/TT-Proto-Wing.png)](hardware/tt-proto-wing/TT-Proto-Wing.png)

The 65 × 55 mm, four-layer Wing plugs into the Tiny Tapeout demo board’s bidirectional Pmod. Load a protocol into the ASIC, then use the DIP switch and jumpers to connect its eight pins to the matching interface. The board also carries a temperature sensor, EEPROM, SPI flash and a 1-Wire serial ID for experiments without an external device. These are CAD renders of Rev A. Physical bring-up is pending.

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

Watch **PC 03**. On one rising core-clock edge, the shifter takes `0x9F000000` from the FIFO, the FIFO drops from one word to zero, and timer 0 starts counting. The sequencer then loops through **PC 04 and 05** while the flash samples the eight command bits on MOSI. When the shifter finishes, **PC 08** branches back to PC 03 through its delay slot to launch the next byte. The replay pauses on selected clocks from the SPI RTL bench. [Microcode](compiler/proto-asm/examples/spi_flash.pasm) · [Rebuild the replay](sim/scope/#replaying-the-vliw-sequencer)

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

There are **15 compiler specifications**, including two I²C EEPROM programs. IrDA SIR is a selectable line-coding mode for UART frames. Rates below describe the protocol or design target. The last column identifies what was exercised and where. USB and Ethernet pin tests use digital models of the Wing. Physical interoperability on Rev A awaits board bring-up. [OCaml specifications](compiler/proto-dsl/lib/specs.ml) · [Wing test setup](hardware/tt-proto-wing/README.md)

| # | Protocol or mode | Rate or setting | Evidence |
|---:|---|---|---|
| 1 | UART TX / RX | Up to 3.125 Mbaud | RTL covers UART framing and receive loopback. On live Tang Nano 20K hardware (frozen `G1` bitstream, `50.143 MHz`), DREQ-paced TX delivered `328/328` bytes and the SBB-06 RX FIFO is confirmed (`52/52` bytes + 6-frame overflow keeping `b'ABCD'`) using Pin 25 pad read-back; Rigol MHO954 scope capture verified `115200` 8N1 (`[0x55, 0x41, 0x00, 0xFF]`, `+0.076%`, `1.0 ns` pp jitter). [RTL bench](sim/regress/tb_fpga_uart_loopback.sv) · [FPGA record](fpga/README.md#27-staging-fifos--dma-verification) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#36-uart-115200-8n1-uart_goldenjson) |
| Mode | IrDA SIR over UART | 115.2 kbit/s tested | Full-core RTL checks 3/16-bit TX pulses and UART decode; live Tang Nano 20K confirmed `4/4` bytes via Pin 25 pad read-back and Rigol MHO954 scope decode (`1.694 µs` 3/16 pulse, `0` integrity failures). [Tests 14 and 14B](sim/regress/tb_proto_core.sv#L1527) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#37-irda-sir-115200-316-bit-active-low-pulse) |
| 2 | SPI flash | Modes 0–3, up to 12.5 MHz | RTL checks all four clock modes and a mode-0 flash model (`0x9F` / `0x03` at `0x001000`); live Tang Nano 20K confirmed `8/8` bytes at `500 kHz` SCK via Pin 25 pad read-back, and Rigol MHO954 2-wire scope capture verified Mode 0 `SCLK`+`MOSI` (`1.003 MHz`, `[0x03, 0x00, 0x1A]`, `+0.002%`). [Mode tests](sim/regress/tb_proto_core.sv#L1338) · [Flash bench](sim/regress/tb_spi_flash.sv) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#39-spi-mode-0-spi_goldenjson-vector-0) |
| 3 | I²C EEPROM write | 100 / 400 kHz | Compiler test compares straight-line `i2c_eeprom.hex` word for word with the golden image; live Tang Nano 20K + Rigol MHO954 scope capture verified Fast-Mode `397.96 kHz` (`-0.001%`) `0x50` write `[0x00, 0x10, 0xDE, 0xAD, 0xBE, 0xEF]` + STOP (push-pull on GP25/GP26). [Compiler test](compiler/proto-dsl/test/test_c1.ml) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#311-i²c-fast-mode-400-khz-eeprom-i2c_eepromhex) |
| 4 | I²C looped page write | 100 / 400 kHz | Full-core RTL writes `DE AD BE EF` at address `0x0010` in a 24LC64 model and checks that both lines return high after STOP. [EEPROM bench](sim/regress/tb_i2c_eeprom.sv) |
| 5 | SMBus with packet error checking | 100 kHz | RTL checks a write and its CRC-8, then tests a NACK and a flipped checksum bit. Live Tang Nano 20K + Rigol MHO954 scope capture verified `100.085 kHz` (`+0.085%`) `0x5A` write `[0x21, 0x5A, 0x7B]` + STOP with PEC CRC-8 residue `0x00` (push-pull on GP25/GP26). [SMBus bench](sim/regress/tb_smbus.sv) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#35-smbus-20--pec-0x5a-write-byte) |
| 6 | 1-Wire | Standard / Overdrive | A simulated device receives Read ROM (`0x33`) and checks the 64-bit result and Dallas CRC. Live Tang Nano 20K + Rigol MHO954 scope capture of `onewire_master.hex` verified `480.07 µs` standard Reset + `0x33` (`READ_ROM`, push-pull on GP25). [1-Wire bench](sim/regress/tb_onewire.sv) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#32-dallas--maxim-1-wire-onewire_masterhex) |
| 7 | SAE J2716 SENT | 3 µs tick | An RTL receiver checks the calibration pulse, decodes two 12-bit signals, and verifies CRC-4. Live Tang Nano 20K + Rigol MHO954 scope capture of `sent_frame.hex` verified `3.0000 µs` tick (`-0.001%`, `max_err = 8.8 ns`), `Ch1 = 0x123`, `Ch2 = 0x456`, and `CRC-4 = 0x8`. [SENT bench](sim/regress/tb_sent.sv) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#31-sae-j2716-sent-sent_framehex) |
| 8 | DMX512-A | 250 kbaud | RTL checks BREAK, mark-after-break, start code, and all 16 transmitted channel values. Live Tang Nano 20K + Rigol MHO954 scope capture verified `92.00 µs` BREAK, `12.01 µs` MAB, `250.000 kbaud` (`+0.000%`), Start Code `0x00`, and 8-channel RGBW universe (`0` framing errors). [DMX bench](sim/regress/tb_dmx512.sv) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#33-ansi-e111-dmx512-a-8-channel-rgbw-universe) |
| 9 | LIN 2.2A | 19.2 kbaud | RTL decodes a master frame and checks break length, sync, protected ID, four data bytes, and enhanced checksum. Live Tang Nano 20K + Rigol MHO954 scope capture verified `19,208.6 Hz` (`+0.045%`), `13.01`-bit Break, `0x55` Sync, `PID = 0xA3` (`ID = 0x23`), `[0x11..0x44]`, and Enhanced Checksum `0xB1`. [LIN bench](sim/regress/tb_lin.sv) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#34-lin-22a-id--0x23) |
| 10 | CAN 2.0A / 2.0B | Up to 1 Mbit/s | Full-core RTL, gate-level cocotb, and RP2350 (Metro) PIO (`501.4 kbit/s` & `1.003 Mbit/s` `FRAME_OK`). Live Tang Nano 20K + Rigol MHO954 scope captures verified `can_golden.json` Vector 0 (`0x123`, `[0x55, 0xAA]`, `CRC = 0x1095`, `1` stuff bit) and Vector 1 (`0x7FF`, `[0xFF, 0xFF]`, `CRC = 0x3F90`, `7` stuff bits) at `501.4 kbit/s`; over BL616 USB-SPI `can.hex` emits `128/128` `0x04` bus-off reports and 5-word CRC-15 returns `FRAME_OK` at `3.92 kbit/s`. [Core bench](sim/regress/tb_proto_core.sv) · [RP2350 PIO bench](sim/regress/tb_rp2350_pio_can.sv) · [Gate-level tests](tinytapeout/test/test.py) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#38-can-20b-can_goldenjson-vectors-0--1) |
| 11 | 10BASE-T Ethernet | 10 Mbit/s | RTL exercises Manchester signaling, carrier sense, and link pulses; a Rust test exchanges HTTPS over a modeled link. Live Tang Nano 20K + Rigol MHO954 scope capture of committed `eth_10baset.hex` (`4.0 GSa/s`, `250M BWL`) verified `78/78` Clause 14 Manchester intervals bit-exact at `10.029 Mbit/s` (`max_err = 0.22 ns`) + `TP_IDL` + `100 ns` NLP. [Ethernet bench](sim/regress/tb_eth_10baset.sv) · [HTTPS walkthrough](#an-https-request-over-emulated-10base-t) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#314-10base-t-ethernet-eth_10basethex-10029-mbits-manchester-tx) |
| 12 | USB 1.1 low-speed | 1.5 Mbit/s target | Full-core RTL sends SETUP and stuffed DATA0 packets, checks EOP timing, and receives ACK. Live Tang Nano 20K + Rigol MHO954 scope capture of `usb_ls.hex` verified `35/35` falling-edge NRZI intervals (`98`-bit 6-ones-stuffed 3-word `DATA0` + `2`-bit SE0 + `1`-bit J) bit-exact at `1.500 Mbit/s` (`max_err = 16.72 ns`; single-leg `D-` without Wing inverter). [USB LS bench](sim/regress/tb_usb_ls.sv) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#312-usb-11-low-speed-usb_lshex-1500-mbits) |
| Extra | USB 1.1 / 2.0 full-speed | 12 Mbit/s @ 48 MHz | Full-core RTL (`52` words, `T = 4` clocks/bit) sends SETUP and stuffed 3-word DATA0 packets with exact 8-clock SE0 + 4-clock J EOP, and decodes ACK via edge-resync CDR. Live Tang Nano 20K + Rigol MHO954 scope capture of `usb_fs.hex` verified `34/34` post-start NRZI+6-ones+SE0 intervals at `12.536 Mbit/s` (`max_err = 0.64 ns`). [USB FS microcode](compiler/proto-asm/examples/usb_fs.pasm) · [USB FS bench](sim/regress/tb_usb_fs.sv) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#313-usb-11--20-full-speed-usb_fshex-12536-mbits) |
| 13 | Arm SWD | Up to 8.36 MHz (FPGA) | Full-core RTL checks IDCODE, turnaround, OK/WAIT/FAULT responses, and a deliberately incorrect parity bit. Live Tang Nano 20K (`G1`) → Metro RP2350 read-only bring-up confirmed `DPIDR` `0x4C013477` (`1,000/1,000` clean per step from `1.00` to `8.357 MHz`) and `CTRL/STAT` `0x00000000`; MHO954 captures verified host `0xA5` TX + turnaround (`swd_tx` & `swd_rw`). [SWD bench](sim/regress/tb_swd.sv) · [Hardware report](docs/hardware/SWD-RP2350-BRINGUP.md) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#310-arm-swd-host-tx-target-detached) · [RP2350 demo](scripts/demo_swd_hardware.py) |
| 14 | IEEE 1149.1 JTAG | Up to 10 MHz | RTL & `8x4` GL cocotb clock a test access port through reset, Shift-DR, Update-DR, and idle while reading two known IDCODE values; live Tang Nano 20K + Rigol MHO954 scope capture verified `43` TCK clocks (`993.85 kHz`), 5× TLR reset, 32-bit `Shift-DR`, and `run_test_idle`. [JTAG bench](sim/regress/tb_jtag.sv) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#62-new-captures-summary-1735-19-additional-protocols) |
| 15 | PS/2 | External 10–16.7 kHz clock | RTL sends a host command, receives the device ACK and a key make code, and detects a corrupted parity bit. Live Tang Nano 20K + Rigol MHO954 scope capture (device-clocked TX at `12,535.1 Hz`) decoded `3/3` frames `[0x1C, 0xF0, 0x1C]` with `0` parity/framing errors. [PS/2 bench](sim/regress/tb_ps2.sv) · [Scope report](docs/hardware/SCOPE-VERIFICATION.md#315-ps2-keyboard-12535-khz-makebreak-a) |

> **Post-Freeze 20/20 Expansion Census (`#17`–`#36`):** Beyond the 16 baseline protocols above, **20 additional protocols** (MDIO C22/C45, HDLC, WS2812B, DShot600, MIL-STD-1553B, I²S, NEC/RC-5 IR, ISO 7816-3, Modbus RTU, MIDI, SPI/I²C targets, SWD R/W+AP, HDMI-CEC, Wiegand-26, APA102, DHT22, S/PDIF BMC) were implemented and verified on unmodified Gate `G1` silicon across RTL benches, `Timing_cert`, `8x4` `GATES=yes` GL cocotb, and live MHO954 scope captures (18/20 wire-driving protocols + JTAG). See [`docs/project/POST_FREEZE_CENSUS.md`](docs/project/POST_FREEZE_CENSUS.md).

### Unique Silicon & Full-Stack Capabilities
* **Line-Rate HFT Binary Symbol Hash Filter (`sbb01_hft_filter.sv`):** Hardware FNV-1a / streaming 32-bit symbol hash matcher inside `SBB-01` enabling deterministic sub-microsecond accept/drop filtering on wire streams.
* **20 ns Hardware Fault-Injection Glitcher (`sbb05_glitch_gen.sv`):** Cycle-accurate single-shot pulse/crowbar glitch injector triggered off protocol events for hardware security & fault-tolerance testing — verified live on Tang Nano 20K + Rigol MHO954 at `4.0 GSa/s` (`+Width = 20.20 ns`, `+0.26 ns` vs. `19.943 ns` single cycle at `50.143 MHz`, [Scope report](docs/hardware/SCOPE-VERIFICATION.md#316-20-ns-single-cycle-fault-injection-glitcher-sbb05_glitch_gensv)).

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
| **RTL & Microcode Regression** | **Icarus / Verilator** ([`sim/run_regress.sh`](sim/run_regress.sh)) | **56 / 56 benches PASS** | 55 directed + golden-vector + dual-clock RP2040/RP2350 PIO + 20 post-freeze census benches (`tests/golden_vectors/`, [`tb_rp2350_pio_can.sv`](sim/regress/tb_rp2350_pio_can.sv)) plus constrained-random `proto_core` bench ([`tb_proto_core_crv.sv`](sim/regress/tb_proto_core_crv.sv), `+SEED=<n>`, **36/36 functional coverage bins = 100%**) |
| **OCaml EDSL, Timing Certifier & Assembler** | **Dune + `Timing_cert` + `proto-asm`** ([`compiler/proto-dsl/`](compiler/proto-dsl/), [`TIMING_CERTIFICATES.md`](docs/reviews/TIMING_CERTIFICATES.md)) | **201 / 201 checks PASS (`33/33` `.hex` CERTIFIED)** | Bit-exact microcode vs golden `.hex`, binary-level static CFG WCET & delay-slot certification across all `33/33` `.hex` programs (`0` late paced edges, `0` illegal delay slots, `0` OOB branches), and `19/19` Rust `proto-asm` tests |
| **Host Firmware & 10BASE-T TLS** | **Cargo test + `thumbv6m` check** ([`firmware/host-bus/`](firmware/host-bus/)) | **38 unit + 2 CI e2e PASS** (+ live TLS 1.3 PASS) | Zero warnings on `thumbv6m-none-eabi --no-default-features`; Ethernet TX supports MAC frames up to 1512B (excluding preamble/SFD & FCS), rejecting 1513–1514B to preserve 32-bit word alignment |
| **Unbounded RTL ↔ Post-P&R GL Equiv** | **Yosys + ABC `dprove`** ([`formal/equiv/check_equiv.sh`](formal/equiv/check_equiv.sh)) | **PROVED (unbounded, `32 s`)** | Proves unbounded sequential equivalence of frozen Gate `G1` RTL against the extracted `8x4` post-P&R netlist (`3,166` latches, `39,343` nodes → `Networks are equivalent`) |
| **Mutation Testing (RTL & Microcode)** | **Isolated Mutation Harness** ([`scripts/run_mutations.py`](scripts/run_mutations.py)) | **Preflight: `12/12` RTL (`100%`) + `31/31` FW (`100%`); full suite: `132` RTL + `31` FW** | Runs isolated temporary copies with zero edits to `rtl/`; preflight kills **`43/43` (`100.0%`)** in `21 s` |
| **Gate-Level & Physical Signoff** | **LibreLane 3.1 + KLayout + Cocotb** ([`tinytapeout/`](tinytapeout/README.md), [`signoff/`](tinytapeout/signoff/precheck_results.md)) | **32/32 GL cocotb + 9/9 TT prechecks PASS** | Tested against extracted `8x4` post-PnR Verilog netlist ([`tt_um_jfabienke_proto_emu.v`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v), `142.13 s`) with vendored IHP SRAM behavioral model; passing GDS ([`.gds`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.gds) / [`.oas`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.oas)) and 9/9 precheck report committed |
| **FPGA Prototyping & Live Scope** | **Yosys + `nextpnr-himbaechel` + Rigol MHO954** ([`fpga/`](fpga/), [`sim/scope/compare.py`](sim/scope/compare.py)) | **50.143 MHz** Tang Nano 20K (**35/35 live scope captures PASS**) | Live frozen `G1` bitstream confirmed Metro RP2350 Arm SWD `DPIDR` `0x4C013477` (`1,000/1,000` clean up to `8.357 MHz`, [SWD report](docs/hardware/SWD-RP2350-BRINGUP.md)), DREQ-paced UART TX (`328/328`B) & RX FIFO (`52/52`B, Pin 25 pad read-back), and **35 live Rigol MHO954 capture triplets** (`.png` + `.csv` + `.compare.json`, `35/35` `PASS`) covering all 16 baseline protocols/glitcher, JTAG, and 18/20 wire-driving post-freeze census protocols ([Scope report](docs/hardware/SCOPE-VERIFICATION.md); push-pull on GP25/GP26, single-leg USB without Wing U12; target-only `spi_target`/`i2c_target` verified on RTL + `8x4` GL). |

> **AI-Assisted Engineering Disclosure (per Competition FAQ §5.3):** AI coding agents (Claude and Antigravity/Gemini) were heavily used across RTL iteration, OCaml EDSL authoring, documentation, and testbench expansion. Every AI-generated change was gated behind deterministic mechanical verification: TLA+ trace replay, `yosys sat`, Kani CBMC harnesses, unbounded Yosys+ABC `dprove` RTL↔GL equivalence, `33/33` binary-level static timing certificates, direct OCaml-to-RTL & SV equivalence, self-checking SV benches (`56/56`), RTL/firmware mutation testing, and Tiny Tapeout post-PnR gate-level cocotb (`32/32`), with human architectural oversight logged in [`TIMELOG.md`](docs/project/TIMELOG.md) and critically audited in [`DESIGN_ASSESSMENT.md`](docs/claude/DESIGN_ASSESSMENT.md).

---

## 5. Physical Implementation & Competition Tile Allocation (`IHP SG13CMOS5L`, `8x4`)

* **Footprint (`8x4` Final Submission — upgraded from `6x4` baseline):** Hardened on the confirmed **`8x4`** (`32`-tile, `1724.16 × 710.64 µm`) IHP SG13CMOS5L allocation (`tt_block_8x4_pgvdd.def`) from the exact same frozen Gate `G1` RTL (LibreLane `3.1.0.dev3`, `IHP-Open-PDK @ 2bbec75`):
  * **Cells & Utilization:** **`18,045` stdcells (`1,580` flops)** + `RM_IHPSG13_1P_256x64_c2_bm_bist` occupy **`27.94%`** of `8x4` (`21.92%` stdcell), reducing routed wirelength by **14.4%** vs. the earlier `6x4` run (`908.38 mm` → **`777.98 mm`**) and slow-corner max-slew warnings from `57` to `6`.
  * **Timing Closure (`50 MHz`, `20 ns` period with TT-mux IO SDC):** **`+3.613 ns` slow-corner setup slack** (`Fmax = 61.02 MHz` at `1.08 V, 125 °C`, up 3× from `+1.204 ns` / `53.20 MHz` on `6x4`), `+5.19 ns` typ (`+9.81 ns` reg-to-reg), `+5.70 ns` fast, `0` hold violations (`+0.106 ns` fast min).
  * **SRAM Integration & Signoff:** Custom LibreLane plugin ([`tinytapeout/librelane_plugin_proto_emu.py`](tinytapeout/librelane_plugin_proto_emu.py)) aligns `Metal4` PDN stripes across the SRAM macro (`Project.ExtendPowerStripes`) and inserts antenna diodes on SRAM inputs (`Project.DiodesOnSramPins`), achieving **`0` routing DRC, `0` KLayout DRC, `0` LVS errors, `0` antenna violations, `0.134 mV` worst IR drop**, **9/9 Tiny Tapeout prechecks** ([`precheck_results.md`](tinytapeout/signoff/precheck_results.md)), **unbounded RTL↔GL equivalence**, and **32/32 black-box gate-level cocotb tests**.
  * **Committed Submission Package:** [`tt_um_jfabienke_proto_emu.gds`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.gds) · [`tt_um_jfabienke_proto_emu.oas`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.oas) · [`tt_um_jfabienke_proto_emu.lef`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.lef) · [`tt_um_jfabienke_proto_emu.v`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v) · [`metrics.json`](tinytapeout/signoff/metrics.json)

![8x4 IHP SG13CMOS5L KLayout GDS render](tinytapeout/signoff/tt_um_jfabienke_proto_emu_8x4.png)

* **Companion PMOD PHY Board ([`hardware/tt-proto-wing/`](hardware/tt-proto-wing/README.md)):** Editable KiCad schematic, routed four-layer PCB, fabrication files, netlist, and BOM for a 2×6 PMOD transceiver wing (`SN65HVD230` CAN PHY, 10BASE-T differential driver/comparator, USB low-speed host with switched 5 V VBUS and 15 kΩ data pulldowns, I2C/1-Wire pull-ups, SPI flash, and I2C EEPROM).

### Wing renders and design files

| Component side | Pmod and switch bank | Underside and pin labels |
| :---: | :---: | :---: |
| [![Top view of the components](hardware/tt-proto-wing/renders/component-side.png)](hardware/tt-proto-wing/renders/component-side.png) | [![Oblique view from the Pmod header](hardware/tt-proto-wing/renders/pmod-side.png)](hardware/tt-proto-wing/renders/pmod-side.png) | [![Underside showing connector and switch legends](hardware/tt-proto-wing/renders/underside.png)](hardware/tt-proto-wing/renders/underside.png) |

[Board guide and switch settings](hardware/tt-proto-wing/README.md) · [KiCad project](hardware/tt-proto-wing/TT-Proto-Wing.kicad_pro) · [Schematic PDF](hardware/tt-proto-wing/TT-Proto-Wing.pdf) · [BOM](hardware/tt-proto-wing/bom.csv) · [Fabrication and assembly ZIP](hardware/tt-proto-wing/TT-Proto-Wing-Rev-A.zip)

---

## 6. Reproduce Everything Locally

Start with the first two commands to exercise the frozen core and run the offline HTTPS and frame-padding tests. Run them from the repository root with Icarus Verilog and Cargo installed. For the physical build, the Tiny Tapeout guide gives the GDS and precheck procedure and records all nine prechecks and thirty-two gate-level tests. [Build and signoff record](tinytapeout/README.md)

```sh
# 56 self-checking RTL, protocol, post-freeze census, and constrained-random/coverage benches
./sim/run_regress.sh

# Offline HTTPS over emulated 10BASE-T and Ethernet frame padding
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset

# OCaml EDSL compiler + Hardcaml Cyclesim equiv + 33/33 binary-level static timing certificates (201 checks)
(cd compiler/proto-dsl && dune test)

# Host-bus Rust unit tests + deterministic offline TLS 1.3 + smoltcp + 10BASE-T e2e test
cargo test --manifest-path firmware/host-bus/Cargo.toml

# Bare-metal RP2040/RP2350 #![no_std] build verification
cargo check --manifest-path firmware/host-bus/Cargo.toml --no-default-features --target thumbv6m-none-eabi

# Kani Bounded Model Checking formal proofs (requires kani-verifier 0.68+)
cargo kani --manifest-path firmware/host-bus/Cargo.toml

# Optional live internet TLS 1.3 test over emulated 10BASE-T PHY to blog.janestreet.com:443
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset -- --ignored --nocapture

# Tiny Tapeout RTL sync check & black-box cocotb tests (32/32 RTL and 32/32 post-PnR gate-level)
make -C tinytapeout check-sync
uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test
uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test GATES=yes PDK_ROOT="${PDK_ROOT:-$HOME/.pdk}"

# Formal unbounded RTL <-> post-P&R gate-level sequential equivalence (Yosys + ABC dprove)
./formal/equiv/check_equiv.sh

# Isolated RTL & firmware mutation testing (12/12 RTL + 31/31 FW = 100% in preflight; --all for 132 RTL + 31 FW)
python3 scripts/run_mutations.py --fw-mutants

# Single-command release preflight gate (sync, netlist check, Rust, OCaml, 56 RTL benches, 32 RTL + 32 GL cocotb, RTL<->GL equiv, mutations)
./scripts/preflight.sh --full
```

---

## 7. Judge's 5-Minute Code Reading Tour

1. **Architecture & Microcode ISA:** [`docs/architecture/ADD.md`](docs/architecture/ADD.md) and [`spec/isa_csr.toml`](spec/isa_csr.toml) (single source of truth generating `.svh`, `.ml`, and `.rs` definitions)
2. **Core Silicon:** [`rtl/proto_core.sv`](rtl/proto_core.sv) → [`rtl/sbb03_seq/sbb03_seq.sv`](rtl/sbb03_seq/sbb03_seq.sv) (VLIW engine) → [`rtl/sbb01_shift/`](rtl/sbb01_shift/) & [`rtl/sbb02_line/`](rtl/sbb02_line/)
3. **OCaml 3-Layer Compiler & Hardcaml Model:** [`compiler/proto-dsl/lib/specs.ml`](compiler/proto-dsl/lib/specs.ml), [`lower.ml`](compiler/proto-dsl/lib/lower.ml), and [`sbb03_hardcaml.ml`](compiler/proto-dsl/lib/sbb03_hardcaml.ml)
4. **Generated Typestates & Kani Proofs:** [`firmware/host-bus/src/generated_host.rs`](firmware/host-bus/src/generated_host.rs) & [`firmware/host-bus/tests/e2e_tls13_10baset.rs`](firmware/host-bus/tests/e2e_tls13_10baset.rs)
5. **Formal TLA+ & Physical Hardening Reports:** [`docs/claude/TLA_VALIDATION.md`](docs/claude/TLA_VALIDATION.md) & [`tinytapeout/README.md`](tinytapeout/README.md)
6. **Scaling Up the Architecture:** [`docs/architecture/SCALING_UP.md`](docs/architecture/SCALING_UP.md) (from the Tiny Tapeout prototype to production board-management and line-rate framing ASICs)

<details>
<summary>Full Repository Layout</summary>

| Path | Contents |
|---|---|
| [`rtl/`](rtl/) | Frozen Gate `G1` SystemVerilog: `proto_core.sv` and `sbb01`–`sbb07` |
| [`tinytapeout/`](tinytapeout/) | Top module `tt_um_jfabienke_proto_emu`, LibreLane SRAM plugin, GDS build instructions, signoff results, cocotb tests |
| [`compiler/proto-dsl/`](compiler/proto-dsl/) | OCaml 5 EDSL compiling 15 specs to VLIW `.pasm`/`.hex`, PIO, Rust typestates, Kani proofs + Hardcaml `SBB-03` |
| [`compiler/proto-asm/`](compiler/proto-asm/) | Rust 64-bit VLIW assembler/disassembler with branch-delay checking & 14 protocol `.pasm` sources |
| [`firmware/host-bus/`](firmware/host-bus/) | `#![no_std]` RP2040/RP2350 PIO bus driver, `Layer1Driver`, CAN fault confinement, generated typestates, TLS 1.3 e2e test |
| [`formal/`](formal/) | TLA+ host-bus/FIFO/IRQ models + RTL trace replay (`formal/tla/`), `yosys sat` formal scripts (`sbb02/`, `sbb06/`) |
| [`sim/`](sim/) | 35 self-checking SystemVerilog regression & constrained-random coverage benches + `run_regress.sh` |
| [`fpga/`](fpga/) | Tang Nano 20K (`50.143 MHz`) wrapper, Gowin constraints, SPI oracle BIST |
| [`hardware/tt-proto-wing/`](hardware/tt-proto-wing/) | 2×6 PMOD transceiver & target wing schematics, netlist, and BOM |
| [`spec/`](spec/) & [`tests/`](tests/) | Single-source `isa_csr.toml` spec & golden protocol vector suites |
| [`docs/`](docs/) | `ARS.md`, `ADD.md`, [`SCALING_UP.md`](docs/architecture/SCALING_UP.md), `SBB-01..09`, hardware bring-up reports (`hardware/`), TLA+ validation, hardening notes, `ROADMAP.md`, `TIMELOG.md` |

</details>

[MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
