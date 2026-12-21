# ProtoSeq

**A protocol emulator ASIC whose 64-bit VLIW sequencer coordinates seven engine-lets across eight programmable pins.**

A Raspberry Pi keyboard has a four-port USB hub inside. On a Tang Nano 20K FPGA, **ProtoSeq enumerated that hub at 12 Mbit/s**, powered its ports and found the keyboard on port 1. The host then loaded a second program into the same 256-word SRAM. It sent a full-speed PRE packet, switched to **1.5 Mbit/s**, enumerated the keyboard, chased its three lock LEDs and read five eight-byte reports. The FPGA bitstream stayed the same.

[![Illustrated replay of ProtoSeq driving a hub and keyboard. Play the 30-second video.](docs/architecture/usb-host.png)](docs/architecture/usb-host.mp4)

[Watch the illustrated replay (30 s)](docs/architecture/usb-host.mp4) · [Read the bench record](docs/hardware/CUT-CABLE-TESTING.md#610-live-zero-ic-full-speed-usb-20-hub-05e30610--pid_pre-low-speed-keyboard-04d90006-host) · [Inspect the host runner](scripts/demo_usb_fs_hub_kbd_hardware.py)

ProtoSeq is our open-source entry in the [Jane Street Protocol Emulator ASIC Competition](https://blog.janestreet.com/protocol-emulator-asic-competition/). A single instruction can start a timer, load the shifter and pop a FIFO on the same clock edge. Those engine-lets handle individual bits while the host handles transactions.

### What ran on the bench

- **USB device.** macOS enumerated seven configurations. A HID mouse drew a circle, a keyboard typed “ProtoSeq” and a libusb reader matched all 512 bytes in a vendor bulk transfer. [Device results and limits](docs/hardware/CUT-CABLE-TESTING.md)
- **Arm SWD.** ProtoSeq read a live RP2350 through its debug port, changed an SRAM word through the memory access port and restored the original value. [SWD bring-up](docs/hardware/SWD-RP2350-BRINGUP.md)
- **Measured waveforms.** The [trace viewer](https://jfabienke.github.io/jane-street-challenge/) shows 58 Rigol captures from the FPGA. The [scope report](docs/hardware/SCOPE-VERIFICATION.md) separates 44 comparator passes, seven decoded vectors, five partial captures and two activity checks.

### From the Pico driver to the simulated pins

The [Pico 2 bridge](firmware/pico-bridge/) runs Rust transactions against the frozen RTL through a model of the PIO bus. The tests read flash and 1-Wire IDs, check EEPROM ACKs, exchange CAN and SWD frames, configure a USB hub, and read a sector of a USB disk. The [Ethernet sweep](firmware/pico-bridge/#ethernet-receive-timing) checks ARP replies at **54 combinations** of launch phase and peer clock. A separate run echoes eight different UDP payloads. Physical Pico transfers and a peer capture remain bench tests.

### Explore the design

[Watch the switch](docs/architecture/protocol-switch.mp4) · [Follow HTTPS over 10BASE-T (59 s)](https://protoseq.arqitekta.com/watch/ethernet) · [Explore the traces](https://jfabienke.github.io/jane-street-challenge/) · [Orbit the 3D GDS die](https://jfabienke.github.io/jane-street-challenge/3d/) · [Open the viewer offline](docs/viewer/index.html) · [Reproduce the results](scripts/preflight.sh)

In one continuous [RTL simulation](sim/regress/tb_spi_flash.sv), pad 0 sends the letter **A** over UART. The host pauses the sequencer, writes 13 SPI instructions and resumes without reset. The same pad now sends `0x9F` to a flash model. While the model replies `85 60 17`, a separate engine-let timestamps an unrelated edge on pad 7. The test checks the ID and the two-clock input synchronization delay.

The [4×4 Tiny Tapeout design](tinytapeout/README.md) closes timing at **60 MHz** in LibreLane post-route analysis on IHP SG13CMOS5L, with **+0.268 ns** slow-corner setup slack at 16.66 ns. [Evidence manifest](docs/project/EVIDENCE_MANIFEST.json)

![Simulated pin traces for UART, SPI, I²C, low-speed USB, 10BASE-T and IrDA SIR. Both USB lines go low at packet end.](docs/architecture/oscilloscope-sweep.gif)

*These six traces come from the ASIC’s SystemVerilog benches. Each row has its own time scale. Watch USB D+ (green) and D− (amber) meet at the low rail for two bit times at the end of the packet. [Reproduce the animation](sim/scope/) · [Original oscilloscope inspiration](https://blog.janestreet.com/protocol-emulator-asic-competition/oscilloscope-clean.png).*

The SPI flash and SWD programs share the instruction `shift_load, tx_pop, timer0 start periodic`. [SPI microcode](compiler/proto-asm/examples/spi_flash.pasm) · [SWD read walkthrough](#four-protocols-added-after-rtl-freeze)

We froze the core at Gate `G1` (`18493a2`). The [62 protocol profiles](#2-verified-protocols-and-line-coding-modes) include 16 baseline profiles, a [pre-registered set of 20](docs/project/POST_FREEZE_CENSUS.md), [eight drawn from a pool of 24](docs/project/HELD_OUT_ROUND.md), 12 further profiles and six from the [blind ISA trial](docs/project/BLIND_ISA_TRIAL.md). Check the freeze locally with `git diff 18493a2 -- rtl/`.

[Reproduce the RTL and offline HTTPS tests](#6-reproduce-everything-locally) · [Protocol evidence](#2-verified-protocols-and-line-coding-modes) · [Tiny Tapeout 4x4 @ 60 MHz signoff record](tinytapeout/README.md#thirteenth-harden-2026-12-01-exp4x4-tile--compact-4x4--60-mhz-frozen-gate-g1-rtl) · [Machine-readable evidence manifest](docs/project/EVIDENCE_MANIFEST.json)

### Submission Deliverables & Verification Index

| Competition Criterion | Verified Result | Primary Artifact | Verify Locally |
| :--- | :--- | :--- | :--- |
| **Post-Freeze & Sealed-Draw Flexibility** | **62 profiles** on frozen Gate `G1` RTL (`18493a2`), including the **20/20** census, **8/8** sealed draw and **6/6** [blind ISA trial](docs/project/BLIND_ISA_TRIAL.md) | [`HELD_OUT_ROUND.md`](docs/project/HELD_OUT_ROUND.md) · [`POST_FREEZE_CENSUS.md`](docs/project/POST_FREEZE_CENSUS.md) · [`rtl/`](rtl/) | `git diff 18493a2 HEAD -- rtl/` & `uv run --with py-ecc==8.0.0 scripts/held_out_draw.py --verify` |
| **Passing GDS & Precheck (`4x4` @ `60 MHz`)** | **`+0.268 ns`** slow setup @ `16.66 ns` (`61.01 MHz`), `17,984` cells (`56.44%` util), `0` DRC/LVS/antenna, **9/9 TT prechecks** | [`tt_submission/`](tinytapeout/tt_submission/) · [`precheck_results.md`](tinytapeout/signoff/precheck_results.md) | `make -C tinytapeout check-sync` |
| **Gate-Level & Formal Proofs** | **61/61** black-box cocotb tests on RTL and the routed `4×4` netlist. Lean checks **62/62 microcode images** and compares **1,580 state bits** and **306 output bits** across the two hardware models. ABC `dprove` provides an independent equivalence check. | [Proof scope](#41-what-lean-checks) · [Formal suite](formal/README.md) · [Pin tests](tinytapeout/test/test.py) | `./formal/lean/run_formal.sh` · `./formal/lean-gl/run_formal_gl.sh` |
| **Independent `sigrok-cli` Cross-Check** | **39/39 PASS** with upstream `libsigrokdecode` on **18 RTL waveforms** and **21 FPGA scope traces** | [`SIGROK_VERIFICATION.json`](docs/project/SIGROK_VERIFICATION.json) · [`verify_sigrok.py`](scripts/verify_sigrok.py) | `python3 scripts/verify_sigrok.py` |
| **Compiler, ISA & Static Certifier** | **537/537** OCaml checks across **65 specs**, `SBB-03` co-simulation and `Timing_cert`. **62/62** bit-exact `.hex` images and **19/19** Rust assembler tests | [`compiler/proto-dsl/`](compiler/proto-dsl/README.md) · [`TIMING_CERTIFICATES.md`](docs/reviews/TIMING_CERTIFICATES.md) · [`spec/isa_csr.toml`](spec/isa_csr.toml) | `(cd compiler/proto-dsl && dune test)` |
| **Regression & Mutation Rigor** | **85/85** SV benches (`tb_proto_core_crv` `36/36` bins), **`172/172` (`100%`)** non-equiv mutants killed (`A114` proved equiv by `dprove`) | [`sim/`](sim/README.md) · [`MUTATION_REPORT.md`](docs/reviews/MUTATION_REPORT.md) · [`prove_a114_equiv.sh`](formal/equiv/prove_a114_equiv.sh) | `./scripts/preflight.sh --full` |
| **Full-Stack, Live HW & Browser Viewer** | Offline/live **TLS 1.3 over 10BASE-T**, `pemctl` CLI/JSON/TUI (`12/12`), live RP2350 Arm SWD (`8.36 MHz` DP + ADIv6 MEM-AP R/W), **58** Tang Nano 20K MHO954 traces with **44/44** comparator passes (incl. `20 ns` wire-to-wire HFT trigger), **static trace viewer** | [`docs/viewer/index.html`](docs/viewer/index.html) · [`SCOPE-VERIFICATION.md`](docs/hardware/SCOPE-VERIFICATION.md) · [`SWD-RP2350-BRINGUP.md`](docs/hardware/SWD-RP2350-BRINGUP.md) | `cargo test --manifest-path firmware/host-bus/Cargo.toml` |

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
        <li><strong>Switch protocols on the same eight pins.</strong> Load a new program to talk to an SPI flash, send a CAN frame, drive WS2812B/S/PDIF, decode Qi/DSI/SWIM, or read a JTAG device ID. <a href="#2-verified-protocols-and-line-coding-modes">62 protocol profiles</a> · <a href="docs/project/HELD_OUT_ROUND.md">8/8 sealed-draw held-out round</a> · <a href="docs/project/POST_FREEZE_CENSUS.md">20/20 census</a></li>
        <li><strong>Generate and decode signals in hardware.</strong> The line coder handles Manchester for Ethernet/1553B/RC-5/DSI, NRZI for USB, 5/6-ones stuffing for CAN/HDLC/USB, and short infrared pulses for IrDA SIR.</li>
        <li><strong>Run several operations in parallel.</strong> A 64-bit instruction can load the shifter, pop the transmit FIFO and start a timer in the same 20 ns clock cycle.</li>
        <li><strong>Stream frames to a microcontroller.</strong> The RP2040 or RP2350 uses PIO and DMA to move words across the host bus while Rust firmware handles retries and recovery.</li>
      </ul>
      <p><a href="#4-verification-methodology--honest-audit">Verification results</a> include 85 SV benches, 61 black-box tests run on both RTL and gate-level models, 39 independent decoder checks, 62 timing certificates and 58 FPGA scope traces.</p>
    </td>
  </tr>
</table>

## ProtoSeq Wing V3

[![3D view of the ProtoSeq Wing showing its RJ45 jack, USB-A socket, four-position CAN/DMX terminal and eight-position DIP switch](hardware/tt-proto-wing/TT-Proto-Wing.png)](hardware/tt-proto-wing/TT-Proto-Wing.png)

The 65 × 55 mm, four-layer Wing plugs into the Tiny Tapeout demo board’s bidirectional Pmod. Load a protocol into the ASIC, then use the DIP switch and jumpers to connect its eight pins to the matching interface. The board also carries a temperature sensor, EEPROM, SPI flash and a 1-Wire serial ID for experiments without an external device.

V3 keeps the Ethernet drivers off during reset and lets the microcode enable them once both transmit legs are idle. It also adds DC blocking on the transmit pair, USB data-line protection and a probe for USB overcurrent. Ethernet and SPI flash share UIO6, so select only one at a time. [Switch settings and board profiles](hardware/tt-proto-wing/README.md#mode-selection) cover both modes. Physical bring-up is pending.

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

Pad 0 first sends the UART character `A`, least-significant bit first. Between transactions, the host pauses the sequencer, configures the SPI pins and loads a 13-word program. Pad 0 then sends the flash command `0x9F`, most-significant bit first. The flash replies `85 60 17` on pad 5. Both transfers and the SRAM writes come from one RTL simulation. [Rebuild the handoff](sim/scope/#animating-a-protocol-change)

### Four protocols added after RTL freeze

USB packet framing, SWD, JTAG, and PS/2 each needed a different pin sequence. SWD shows how a program changes **who drives a wire** in the middle of a read. To read the debug port’s ID register, the ASIC drives the eight request bits of `0xA5` on SWDIO, least significant bit first. It then releases the pin for one SWCLK cycle. The target takes over and sends three acknowledgement bits. The sequencer samples them and branches. [SWD microcode](compiler/proto-asm/examples/swd.pasm)

[![SWD WAIT trace from the RTL bench. The ASIC drives eight request bits, both drivers release for one clock, the target drives 0 1 0, and both release again.](docs/architecture/swd-turnaround.svg)](docs/architecture/swd-turnaround.svg)

On **OK**, the ASIC clocks in 32 data bits and checks even parity. The test target returns ID `0x0BC12477` in a 46-clock transfer. Flipping the parity bit clears the validity flag. On **WAIT** or **FAULT**, the transfer ends after 13 clocks. The tagged status tells the Rust caller whether it can retry the request or should report a fault. The trace above shows the WAIT case sampled at each rising edge in the full-core test. [RTL bench](sim/regress/tb_swd.sv) · [Rust response handling](firmware/host-bus/src/generated_host.rs)

### What programmable CAN costs

Before the freeze, we removed the fixed-function CAN frame controller. Its replacement uses the shared bit stuffer, CRC, timer, and arbitration monitor. Microcode handles frames on the wire while Rust tracks transmit and receive errors and bus-off recovery. That flexibility costs instruction memory. The current CAN program occupies **254 of 256 words**. The optimized and default builds produce identical images. CAN writes absolute trap-handler addresses 136 and 152, so the optimizer skips transformations that would move those instructions. [CAN microcode](compiler/proto-asm/examples/can.pasm) · [Optimizer](compiler/proto-dsl/lib/lower.ml) · [Host error handling](firmware/host-bus/src/can.rs)

---

## 2. Verified protocols and line-coding modes

[Compare implementation depth and evidence for each profile](docs/project/PROTOCOL_DEPTH.md)

The **62 numbered rows** count profiles, including different ways to use the same protocol. The [OCaml compiler](compiler/proto-dsl/) also defines the symbol trigger and two USB host profiles, for **65 specifications**. Three specs (`uart_tx`, `lin_2_2` and `dmx512`) have no committed `.hex` image. The build reproduces all **62 committed images** byte for byte and checks each one for [control-flow and timing errors](docs/reviews/TIMING_CERTIFICATES.md).

The [58 FPGA scope traces](docs/hardware/SCOPE-VERIFICATION.md) include the symbol trigger. The [39 independent decoder checks](scripts/verify_sigrok.py) cover 21 measured traces and 18 simulated waveforms. Live physical USB 1.1/2.0 interoperability on the Tang Nano 20K (`60 MHz`, frozen `G1` RTL, zero external ICs) is recorded in [Cut-Off Cable Hardware Testing](docs/hardware/CUT-CABLE-TESTING.md) — covering 7 live macOS device enumerations (LS/FS HID Mouse, CDC-ACM, HID Keyboard, MSC, MIDI 1.0, Vendor Bulk) and live Zero-IC Host mode enumerating a real `05E3:0610` USB 2.0 Hub + `PID_PRE` `04D9:0006` Keyboard with live LED control and `EP 1 IN` polling. Physical Ethernet interoperability on the [Wing](hardware/tt-proto-wing/README.md) remains open.

### Baseline protocols (1–16)

| # | Protocol or mode | Rate or setting | Words | Evidence |
|---:|---|---|---:|---|
| 1 | UART TX / RX | Up to 3.125 Mbaud | 7 | RTL framing & loopback; live Tang Nano 20K DREQ-paced TX (`328/328`B) & RX FIFO (`52/52`B + overflow) via Pin 25; MHO954 scope verified `115200` 8N1 (`[0x55, 0x41, 0x00, 0xFF]`, `+0.000%`, `1.0 ns` pp jitter). [RTL](sim/regress/tb_fpga_uart_loopback.sv) · [FPGA](fpga/README.md#27-staging-fifos--dma-verification) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#36-uart-115200-8n1-uart_goldenjson) |
| Mode | IrDA SIR over UART | 115.2 kbit/s tested | — (CSR) | Full-core RTL & `4x4` GL (`CSR_LINE_MOD_CONFIG` over UART); live Tang Nano 20K (`4/4`B) and MHO954 scope decode (`1.694 µs` 3/16 pulse, `0` errs). [RTL](sim/regress/tb_proto_core.sv#L1527) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#37-irda-sir-115200-316-bit-active-low-pulse) |
| 2 | SPI flash | Modes 0–3, up to 12.5 MHz | 13 | RTL checks all 4 modes + flash model (`0x9F`/`0x03`); OCaml `spi_flash` matches `.hex` bit-for-bit; live Tang Nano 20K + MHO954 Mode 0 capture (`1.003 MHz`, `[0x03, 0x00, 0x1A]`, `0.000%`). [RTL](sim/regress/tb_spi_flash.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#39-spi-mode-0-spi_goldenjson-vector-0) · [Watch the 28-second chip flythrough](docs/architecture/protoseq-silicon.mp4) |
| 3 | I²C EEPROM write | 100 / 400 kHz | 198 | Straight-line `i2c_eeprom` OCaml spec matches `.hex` bit-for-bit; RTL 24LC64 model (`DE AD BE EF` @ `0x0010`); MHO954 Fast-Mode `397.96 kHz` (`-0.001%`, push-pull). [RTL](sim/regress/tb_i2c_eeprom.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#311-i²c-fast-mode-400-khz-eeprom-i2c_eepromhex) |
| 4 | SMBus 2.0 + PEC | 100 kHz | 131 | OCaml `smbus_pec_write` bit-exact `.hex`; RTL write + CRC-8 + NACK + bad-PEC tests; MHO954 `100.085 kHz` `0x5A` write `[0x21, 0x5A, 0x7B]`, PEC residue `0x00` (push-pull). [RTL](sim/regress/tb_smbus.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#35-smbus-20--pec-0x5a-write-byte) |
| 5 | Dallas / Maxim 1-Wire | Standard / Overdrive | 74 | OCaml `onewire_master` bit-exact `.hex`; RTL `READ_ROM` (`0x33`) + 64-bit Dallas CRC-8; MHO954 `480.07 µs` standard Reset + `0x33` (push-pull). [RTL](sim/regress/tb_onewire.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#32-dallas--maxim-1-wire-onewire_masterhex) |
| 6 | DMX512-A | 250 kbaud | 7 | OCaml `dmx512` kernel; RTL checks BREAK, MAB, start code, and 16 channels; MHO954 `92.00 µs` BREAK, `12.01 µs` MAB, `250.000 kbaud` (`+0.000%`), 8-ch RGBW (`0` errs). [RTL](sim/regress/tb_dmx512.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#33-ansi-e111-dmx512-a-8-channel-rgbw-universe) |
| 7 | LIN 2.2A | 19.2 kbaud | 7 | OCaml `lin_2_2` kernel; RTL checks break, sync, PID, 4 data bytes, and enhanced checksum; MHO954 `19,207.1 Hz` (`+0.037%`), `13.00`-bit Break, `0x55`, `PID=0xA3`, `[0x11..0x44]`, `0xB1`. [RTL](sim/regress/tb_lin.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#34-lin-22a-id--0x23) |
| 8 | SAE J2716 SENT | 3 µs tick | 191 | OCaml `sent_frame` bit-exact `.hex`; RTL + MHO954 verified `3.0000 µs` tick (`-0.001%`, `max_err = 8.8 ns`), `Ch1=0x123`, `Ch2=0x456`, `CRC-4=0x8`. [RTL](sim/regress/tb_sent.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#31-sae-j2716-sent-sent_framehex) |
| 9 | CAN 2.0A / 2.0B | Up to 1 Mbit/s | 254 | OCaml `can_2_0b` bit-exact `.hex`; RTL, `4x4` GL cocotb, RP2350 PIO (`501.4 kbit/s` & `1.003 Mbit/s` `FRAME_OK`), and MHO954 Vec 0 (`0x123`, `1` stuff bit) & Vec 1 (`0x7FF`, `7` stuff bits). [RTL](sim/regress/tb_proto_core.sv) · [PIO](sim/regress/tb_rp2350_pio_can.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#38-can-20b-can_goldenjson-vectors-0--1) |
| 10 | 10BASE-T Ethernet | 10 Mbit/s | 111 | OCaml `eth_10baset` bit-exact `.hex`; RTL + `4x4` GL + offline TLS 1.3 HTTPS loopback; MHO954 (`4 GSa/s`) verified `78/78` Clause 14 Manchester intervals at `10.029 Mbit/s` (`max_err = 0.22 ns`) + `TP_IDL` + `100 ns` NLP. [RTL](sim/regress/tb_eth_10baset.sv) · [HTTPS](#an-https-request-over-emulated-10base-t) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#314-10base-t-ethernet-eth_10basethex-10029-mbits-manchester-tx) · [Watch Rust, Pico PIO and the ASIC (59 s)](https://protoseq.arqitekta.com/watch/ethernet) |
| 11 | USB 1.1 low-speed | 1.5 Mbit/s | 48 | Post-G1; OCaml `usb_ls` bit-exact `.hex`; RTL + `4x4` GL SETUP/DATA0/EOP/ACK; MHO954 verified `35/35` NRZI+6-ones+SE0 intervals (`1.500 Mbit/s`, `max_err = 16.72 ns`, single-leg `D-`). [RTL](sim/regress/tb_usb_ls.sv) · [Scope](docs/hardware/SCOPE-VERIFICATION.md#312-usb-11-low-speed-usb_lshex-1500-mbits) · [Watch the 35-second USB flythrough with VLIW overlay](docs/architecture/protoseq-usb.mp4) ([Wing Rev A profile](sim/flythrough/README.md#usb-low-speed)) |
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

We committed a 24-protocol pool and a future drand round before selection. The [verification script](scripts/held_out_draw.py) compares the pool with commit `626a316`, verifies the signed beacon and recomputes all eight ranks. Independent decoders check the resulting waveforms. [Draw and predictions](docs/project/HELD_OUT_ROUND.md)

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

### Waves 4 and 5 (45–56)

[Wave 4](compiler/proto-dsl/lib/specs_wave4.ml) and [Wave 5](compiler/proto-dsl/lib/specs_wave5.ml) each add six profiles. For rows 45–62, the [black-box suite](tinytapeout/test/test.py) exercises each default image through the Tiny Tapeout pins in RTL and gate-level simulation. The longer [Verilator sessions](sim/sessions/README.md) run separately against the core RTL with modeled peers.

| # | Profile | Rate or setting | Words | Evidence |
|---:|---|---|---:|---|
| 45 | [USB Power Delivery](compiler/proto-asm/examples/usb_pd.pasm) | 300 kbit/s BMC | 58 | The bench decodes GoodCRC. A [PD 2.0 session](sim/sessions/usb_pd.py) negotiates a simulated fixed supply and retries a lost GoodCRC. [RTL](sim/regress/tb_usb_pd.sv) |
| 46 | [DALI](compiler/proto-asm/examples/dali.pasm) | 1,200 bit/s Manchester | 21 | Decodes a forward frame for short address 1, command 5. [RTL](sim/regress/tb_dali.sv) |
| 47 | [LIN master image](compiler/proto-asm/examples/lin.pasm) | 19.2 kbaud | 22 | Checks a 13-bit break, sync, PID `0xA3`, four data bytes and enhanced checksum `0xB1`. [RTL](sim/regress/tb_lin_hex.sv) |
| 48 | [Native SD](compiler/proto-asm/examples/sdcard_sd.pasm) | 1-bit SDHC | 63 | The bench checks CMD0 and CMD8. A [card model](sim/sessions/storage.py) exercises initialization, two 512-byte reads and CRC error recovery. [RTL](sim/regress/tb_sdcard_sd.sv) |
| 49 | [I3C controller](compiler/proto-asm/examples/i3c.pasm) | Open-drain to push-pull | 100 | Checks address ACK and NACK, then retries. A [single target](sim/sessions/storage.py) participates in ENTDAA and private reads and writes. [RTL](sim/regress/tb_i3c.sv) |
| 50 | [CAN FD](compiler/proto-asm/examples/can_fd.pasm) | 50 → 12 → 50 clocks/bit | 78 | The bench checks the rate switch and hardware CRC-17. [Fixed-rate sessions](sim/sessions/can_fd.py) exercise all 16 DLCs, host CRC-17/21 and ACK retries. [RTL](sim/regress/tb_can_fd.sv) |
| 51 | [USB low-speed device](compiler/proto-asm/examples/usb_ls_device.pasm) | 1.5 Mbit/s | 144 | The bench checks DATA1 framing. A [second core](sim/sessions/usb.py) enumerates a pre-armed HID mouse and retries a damaged packet. [RTL](sim/regress/tb_usb_ls_device.sv) |
| 52 | [FlexRay CRC switch](compiler/proto-asm/examples/flexray.pasm) | CRC-11 → CRC-24 | 43 | Checks the change of polynomial between a 20-bit header and 32-bit payload. [RTL](sim/regress/tb_flexray.sv) |
| 53 | [Standalone IrDA SIR](compiler/proto-asm/examples/irda_sir.pasm) | 3/16-bit pulses | 15 | Counts and measures the five optical drive pulses for `0x55` using a dedicated image. [RTL](sim/regress/tb_irda_sir.sv) |
| 54 | [Bus timing probe](compiler/proto-asm/examples/bus_probe.pasm) | Edge timestamps | 24 | Measures a 140-clock input pulse and sends a reply byte `0xA5`. [RTL](sim/regress/tb_bus_probe.sv) |
| 55 | [IO-Link COM2](compiler/proto-asm/examples/io_link.pasm) | 8E1 | 18 | Checks the three-byte M-sequence `A2 03 55` and even parity. [RTL](sim/regress/tb_io_link.sv) |
| 56 | [M-Bus short frame](compiler/proto-asm/examples/mbus.pasm) | 8E1 | 18 | Checks all five bytes, including checksum `0x41` and stop byte `0x16`. [RTL](sim/regress/tb_mbus.sv) |

### Blind ISA trial (57–62)

An isolated author drafted six programs from the public ISA, assembler guide and architecture document. The [trial report](docs/project/BLIND_ISA_TRIAL.md) records the changes needed to assemble and run them. The [OCaml specs](compiler/proto-dsl/lib/specs_blind_trial.ml) reproduce the final images.

| # | Profile | Rate or setting | Words | Evidence |
|---:|---|---|---:|---|
| 57 | [RC-6 infrared](compiler/proto-asm/examples/rc6_ir.pasm) | Mode 0 | 20 | Verifies Manchester coding and the double-width toggle bit. [RTL](sim/regress/tb_rc6_ir.sv) |
| 58 | [EM4100 RFID](compiler/proto-asm/examples/em4100.pasm) | 64-bit Manchester | 21 | Checks the tag frame, including row and column parity. [RTL](sim/regress/tb_em4100.sv) |
| 59 | [AVR PDI](compiler/proto-asm/examples/avr_pdi.pasm) | Two-wire synchronous | 26 | Checks 12-bit frames with even parity and two stop bits. [RTL](sim/regress/tb_avr_pdi.sv) |
| 60 | [NES controller reader](compiler/proto-asm/examples/nes_snes.pasm) | Latch and clock | 34 | Reads eight button bits from a simulated gamepad shift register. [RTL](sim/regress/tb_nes_snes.sv) |
| 61 | [BiSS-C encoder](compiler/proto-asm/examples/biss_c.pasm) | 24-bit read | 32 | Checks all 18 payload bits and the six inverted CRC bits. Hardware flags every single-bit corruption. [RTL](sim/regress/tb_biss_c.sv) |
| 62 | [SpaceWire data character](compiler/proto-asm/examples/spacewire.pasm) | Data/strobe | 26 | Recovers the clock and decodes `0xA5`, checking one wire transition per bit. [RTL](sim/regress/tb_spacewire.sv) |

### A complete ARP exchange in RTL

The [Ethernet bench](sim/regress/tb_eth_10baset.sv) drives a 10 Mbit/s Manchester stream into the core at 40 MHz. Three broadcast requests test CRC-32 acceptance, a one-bit FCS error and recovery. The host model reads the FIFO through the parallel pins, builds a reply to the last request and streams 18 words back. A separate monitor checks all 1,152 half-bits, including the preamble, padding and FCS. Disabling FIFO prefetch in a control run broke the reply at bit 32, the first bit of the second word.

This test models an idle-high receiver before the preamble and switches to idle-low carrier sense before transmit. The peer and host are SystemVerilog models. Automatic turnaround and physical NIC interoperability remain untested. The optional [Verilator test](sim/sessions/README.md#ethernet) also exercises UDP echo and HTTPS through the core. The recorded FPGA trace predates this transmit change.

### USB host enumeration in simulation

The [low-speed mouse](sim/regress/tb_usb_ls_host.sv) and [full-speed hub](sim/regress/tb_usb_fs_host.sv) profiles use **255** and **222** of 256 words respectively. Each model checks token address, endpoint, CRC-5, SETUP data and CRC-16. The host reads descriptor fields, assigns an address, selects a configuration and polls endpoint 1. Corrupt DATA packets get no ACK. A valid retry succeeds, and the [host software](scripts/demo_usb_host_rpi.py) filters duplicates by endpoint and DATA toggle.

The [two-core low-speed test](sim/sessions/usb.py) runs the host and device images on the same simulated cable. The host reads device, configuration and HID report descriptors, assigns address 5 and polls a mouse. The device ignores a different address. Firmware stages each reply in advance. The test repeats enumeration after disconnect, reset and image reload.

The [USB verification and validation case study](#full-speed-usb-verification-and-validation-case-study) shows how a valid descriptor exposed a receive timing bug. The models use specific packet sizes and a shortened reset. The physical host demonstration uses a fixed SOF frame number. Continuous general-purpose hub operation and electrical compliance remain unverified.

### Triggering on a symbol
[The trigger program](compiler/proto-asm/examples/hft_tick_trigger.pasm) arms a 16-bit comparator and a one-clock pulse generator. In a [2 GSa/s FPGA capture](docs/hardware/SCOPE-VERIFICATION.md), the sequence `1111 CAFE 2222 CAFE` produced two pulses, both on `CAFE`. They measured 19.908 ns and 19.820 ns. Their leading edges occurred about 21.3 ns before the last bit ended. Those two offsets differed by 21 ps, too few observations to estimate a jitter distribution.

[![FPGA measurement showing two trigger pulses on the two CAFE symbols](docs/hardware/scope_captures/hft_tick_trigger.png)](docs/hardware/scope_captures/hft_tick_trigger.png)

### An HTTPS request over emulated 10BASE-T

[**Watch the 59-second Ethernet flythrough**](https://protoseq.arqitekta.com/watch/ethernet) · [Offline MP4](docs/architecture/protoseq-ethernet.mp4) · [Trace and replay guide](sim/flythrough/README.md#ethernet)

Follow a TCP SYN from Rust through the simulated Pico PIO and into the ASIC. At **00:22**, one VLIW instruction loads the shifter, enables Manchester encoding and pops the FIFO. At **00:34**, watch the transmitter cross the first 32-bit boundary without missing a bit. The return trip ends with a decrypted HTTP 200 response.

[![Animated sequence of the offline HTTPS test, from ARP and a one-slot collision retry through Manchester encoding to a decrypted HTTP 200 response.](docs/architecture/https-over-10base-t.svg)](docs/architecture/https-over-10base-t.svg)

The default test starts a TLS server on localhost and requests `/protocol-emulator-asic-competition/`. On the client, `smoltcp` resolves the gateway’s Ethernet address with ARP and opens a TCP connection. The test injects a collision on the first outbound IPv4 frame and checks that the generated Ethernet driver calculates a one-slot backoff (51.2 µs at 10 Mbit/s) and advances to its second attempt.

The host driver writes each frame to a modeled transmit FIFO. A Rust model encodes every FIFO word as Manchester half-bits, then decodes the waveform and verifies the Ethernet CRC-32. A virtual gateway forwards the TCP payload over a host socket and turns the reply into incoming Ethernet frames. To pass, the client must negotiate TLS 1.3, decrypt an HTTP 200 response, and find the expected page text. The RTL bench separately exercises the Ethernet microcode against the core. [Rust integration test](firmware/host-bus/tests/e2e_tls13_10baset.rs) · [RTL testbench](sim/regress/tb_eth_10baset.sv)

For a pin-level check, [run the protocol sessions](sim/sessions/README.md). With `PROTOSEQ_ETH_RTL=1` the same Rust client sends its FIFO words through the Verilated core. On the return path the core samples Manchester input and reports its CRC result. To include the Pico transport used in the film, build the adapter with `bash sim/sessions/build.sh` and prefix the Cargo command below with `PROTOSEQ_ETH_RTL=pio`. Rust runs on the computer. The PIO model executes the firmware’s TX and RX programs with ideal DMA. The host supplies the frame boundary and models the collision.

Run the test target from the repository root. By default it runs the loopback exchange and a separate frame-padding check entirely offline.

```sh
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset -- --nocapture
```

For the live variant, append `--ignored` to that command. The gateway connects to `blog.janestreet.com:443` and the client verifies the server certificate against Mozilla’s root certificates. If DNS or the initial TCP connection is unavailable, the test prints `[SKIP]` and returns.

---

## 3. OCaml EDSL (`proto-dsl`), Hardcaml `SBB-03`, and `#![no_std]` Rust Typestates

One typed OCaml specification describes the wire protocol, host-bus timing and firmware contract. The compiler emits microcode and register settings for the ASIC, transport settings for the microcontroller’s PIO, and Rust code for the host. [Protocol definitions](compiler/proto-dsl/lib/specs.ml) · [Compiler](compiler/proto-dsl/)

**Which protocols run on the Pico?** All **65 profiles** have a Rust codec and a binding for the shared PIO host bus. The ASIC handles their wire timing. For **14 profiles** the compiler can also generate a standalone PIO program that drives pins directly. The [protocol matrix](firmware/pico-bridge/PROTOCOLS.md) lists the clock, program size, Rust types and exact standalone operation for each profile.

[![Three execution layers from one OCaml protocol specification, with Rust proofs, host-bus trace replay, ASIC regression tests and the HTTPS loopback example.](docs/architecture/protocol-toolchain.svg)](docs/architecture/protocol-toolchain.svg)

* **Zero-Cost Compile-Time Protocol Invariants (`firmware/host-bus/src/generated_host.rs`):** Typestate markers (`EthIdle` → `EthInFlight` → `EthBackoffRequired` tracking attempt count up to 16, `SwdIdle` → `SwdRequestSent`, `CanErrorActive` → `CanBusOff` requiring `permit_recovery()` + 128 observed idle runs, `UsbIdle` → `UsbTokenSent` → `UsbData0Sent`, etc.) enforce host/ASIC bus contracts at compile time on Cortex-M0+ (`thumbv6m-none-eabi`).
* **Self-Contained OCaml Typed RTL Model & Dual Equivalence ([`compiler/proto-dsl/lib/sbb03_hardcaml.ml`](compiler/proto-dsl/lib/sbb03_hardcaml.ml)):** Implements the VLIW sequencer in a self-contained typed OCaml `Signal`/`Reg` AST (Hardcaml-inspired API with `Bits`, `Signal`, `Cyclesim`, `Waveterm` ASCII waveforms, and programmatic Verilog emission — zero external Hardcaml OPAM dependency). Both OCaml `Cyclesim` and [`sim/regress/sbb03_seq_hardcaml.v`](sim/regress/sbb03_seq_hardcaml.v) compile from **one circuit representation**, verified directly **250/250 cycles** OCaml-to-SV against frozen [`rtl/sbb03_seq/sbb03_seq.sv`](rtl/sbb03_seq/sbb03_seq.sv) plus **1,657/1,657 cycles** SV-to-SV in [`tb_sbb03_hardcaml_equiv.sv`](sim/regress/tb_sbb03_hardcaml_equiv.sv).

---

## 4. Verification Methodology & Honest Audit

### Full-speed USB verification and validation case study

The [simulated hub](sim/regress/tb_usb_fs_host.sv) sent a valid `DATA1` packet. ProtoSeq read its packet identifier as **`0x40` instead of `0x4B`** and rejected the descriptor. The first test to expose it was the [slow-corner gate-level simulation](tinytapeout/test/sdf/run_sdf_feasibility.py) with the device launching on the host clock edge.

**Verification.** At 12 Mbit/s the host has four 48 MHz clocks per bit. In the routed design, D+ reached the input synchronizer before its local clock, so the receiver saw the reply one clock earlier than in the nominal RTL test. The microcode selected Timer 1 too late to sample the first SYNC bit. The detector found the same pattern 34 bits into the response and read the next eight bits as `0x40`.

A [direct branch into receive mode](compiler/proto-asm/examples/usb_fs_host.pasm#L165-L171) removed a jump and its delay slot. The program shrank from **224 to 222 words** and armed the receiver **two clocks earlier** (41.7 ns). The frozen RTL and routed netlist stayed unchanged.

**Validation in simulation & live hardware.** In routed gate-level simulation, the host withheld ACK on corrupt packets, accepted the valid retry, assigned an address, configured the hub and polled endpoint 1 across all eight tested launch offsets. On the physical Tang Nano 20K (`60 MHz`, zero external ICs, frozen `G1` RTL), the [final USB milestone](docs/hardware/CUT-CABLE-TESTING.md#610-live-zero-ic-full-speed-usb-20-hub-05e30610--pid_pre-low-speed-keyboard-04d90006-host) subsequently enumerated a live `05E3:0610` Genesys Logic `GL850G` 4-port USB 2.0 hub, powered and reset downstream Port 1, enumerated the `04D9:0006` Low-Speed keyboard behind the hub via hardware `PID_PRE` (`0x3C`), blinked its NumLock/CapsLock/ScrollLock LEDs live, and polled `EP 1 IN` HID reports.

Run the [before-and-after replay](docs/reviews/SDF_TIMING_FEASIBILITY.md#replay-the-failure-on-frozen-rtl) with Python, Cargo and Icarus Verilog. Only the original program with early capture should reject the valid reply.

```sh
python3 scripts/check_usb_clocks.py --replay-turnaround
```

### What the verification layers cover

A received frame ends with a status word. Its low byte says how many bits are valid in the final 32-bit payload word. Zero encodes a full word. Kani found that packing and decoding a status word could change the count. For example, a raw count of 33 decoded as 33 the first time and as 32 after a round trip. The fix maps zero and counts of 32 or more to 32 on the first decode. Counts from 1 through 31 retain their value. The K5 proof checks that the decoded count survives a round trip for **any 32-bit status word**. [Decoder](firmware/host-bus/src/layer1.rs) · [K5 proof](firmware/host-bus/src/generated_host.rs)

| Verification Layer | Tooling & Artifacts | Result | Scope & Honest Caveat |
|---|---|---|---|
| **Async Bus & FIFO Formal Model** | **TLA+ / TLC** ([`formal/tla/`](formal/tla/README.md): `SBB07Irq`, `SBB07TxStream`, `SBB07RxStream`) | **68/68** RTL trace replay pass | Uncovered hazards `F1–F6` (IRQ W1C races, `HOST_DREQ` pacing, 33rd-bit frame demarcation) prior to freeze; abstracts packet payloads via Wolper data-independence |
| **Rust Codec & Invariant Proofs** | **Kani `0.68.0`** / CBMC (`#[cfg(kani)]` in `generated_host.rs`) | **5/5** harnesses (**307/307** CBMC checks) | Symbolic inputs exercise the invariants encoded in each harness, including the status-word round trip above. |
| **Engine-let properties** | [Yosys SAT induction](formal/enginelets/) and [bounded checks](formal/README.md) | **Pass** | USB CRC-16 recurrence, sequencer traps and delay slots, fractional accumulator, [line coding](formal/sbb02/), [open-drain outputs](formal/sbb04/) and [FIFO pointers](formal/sbb06/). Each proof covers specified properties of a block. |
| **OCaml AST ↔ SV Lockstep Equiv** | **OCaml `Cyclesim` + Compiled Verilog ↔ Icarus** (`sbb03_hardcaml.ml`, `tb_sbb03_hardcaml_equiv.sv`) | **250/250 OCaml cycles + 1,657/1,657 SV cycles** (`0` mismatches) | Single-source `Signal+Reg` AST drives both OCaml `Cyclesim` and generated Verilog; directly verified against frozen `sbb03_seq.sv` |
| **RTL & Microcode Regression** | **Icarus / Verilator** ([`sim/run_regress.sh`](sim/run_regress.sh)) | **85/85 benches PASS** | 84 directed, golden-vector, protocol and [dual-clock PIO](sim/regress/tb_rp2350_pio_can.sv) benches plus [constrained-random core testing](sim/regress/tb_proto_core_crv.sv) (`+SEED=<n>`, **36/36 coverage bins**) |
| **OCaml EDSL, Timing Certifier & Assembler** | **Dune + `Timing_cert` + `proto-asm`** ([`compiler/proto-dsl/`](compiler/proto-dsl/), [`TIMING_CERTIFICATES.md`](docs/reviews/TIMING_CERTIFICATES.md)) | **537/537 checks PASS** across 65 OCaml specifications | All **62/62** committed images match the assembler output byte for byte and pass control-flow, delay-slot and timing checks. The Rust assembler passes **19/19** tests. |
| **Lean 4 binary certification and RTL** | [Lean 4.36.0 kernel](formal/lean/README.md) · [Yosys translation](scripts/yosys_to_lean.py) | **63 audited theorems** covering **62/62** binaries, engine-lets and synchronization | Checks control flow and paced segments directly from the shipped words. Rebuilds the PC, loop and fractional baud models from RTL. |
| **Lean 4 routed equivalence** | [Lean `bv_decide` and induction](formal/lean-gl/README.md) · [CI workflow](.github/workflows/lean-gl.yaml) | **64 proof modules** and **4 audited theorems** | Compares the frozen RTL and the LibreLane IHP SG13CMOS5L post-route netlist for any number of cycles from related initial states with a one-hot RX state. |
| **Independent `sigrok-cli` Cross-Check & Sealed Draw** | **Official `libsigrokdecode` + `drand` round `6692565`** ([`verify_sigrok.py`](scripts/verify_sigrok.py), [`HELD_OUT_ROUND.md`](docs/project/HELD_OUT_ROUND.md)) | **39/39 decoder checks PASS** | Upstream decoders check all eight held-out RTL waveforms, ten additional simulations and 21 measured FPGA traces, including five from the held-out draw. The pool was committed in `626a316` before drand round `6692565`. |
| **Host Firmware & 10BASE-T TLS** | **Cargo test + `thumbv6m` check** ([`firmware/host-bus/`](firmware/host-bus/)) | **38 unit + 4 codec groups + 2 offline integration tests PASS** (+ live TLS 1.3 PASS) | Zero warnings on `thumbv6m-none-eabi --no-default-features`; Ethernet TX supports MAC frames up to 1512B (excluding preamble/SFD & FCS), rejecting 1513–1514B to preserve 32-bit word alignment |
| **Unbounded RTL ↔ Post-P&R GL Equiv** | **Yosys + ABC `dprove`** ([`formal/equiv/check_equiv.sh`](formal/equiv/check_equiv.sh)) | **PROVED (unbounded, `37 s`)** | Proves unbounded sequential equivalence of frozen Gate `G1` RTL against the extracted `4x4` post-P&R netlist (`3,166` latches, `39,343` nodes → `Networks are equivalent`) |
| **Mutation testing** | [Isolated harness](scripts/run_mutations.py) · [Report](docs/reviews/MUTATION_REPORT.md) | **131/132 RTL + 41/41 firmware = 172/173** | [ABC proved A114 equivalent](formal/equiv/prove_a114_equiv.sh). All 172 remaining mutations were detected. Compile errors and wall-clock timeouts invalidate the run. |
| **Gate-Level & Physical Signoff** | **LibreLane 3.1 + KLayout + Cocotb + SDF** ([`tinytapeout/`](tinytapeout/README.md), [`signoff/`](tinytapeout/signoff/precheck_results.md), [`SDF_TIMING_FEASIBILITY.md`](docs/reviews/SDF_TIMING_FEASIBILITY.md)) | **61/61 untimed GL cocotb tests and 9/9 recorded TT prechecks** | Separate delay tests cover CSR/SRAM at 60 MHz and USB FS at 48 MHz (4/4 standard launch offsets plus 4/4 boundary cases passed). Extracted `4x4` post-PnR Verilog netlist ([`tt_um_jfabienke_proto_emu.v`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v)) with vendored IHP SRAM behavioral model and slow-corner SDF (`SDF_ERRORS=0`, causal `+5.000/+3.000 ns` shifts); passing GDS ([`.gds`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.gds) / [`.oas`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.oas)) and 9/9 precheck report committed |
| **FPGA Prototyping & Live Scope** | **Yosys + `nextpnr-himbaechel` + Rigol MHO954** ([`fpga/`](fpga/), [`sim/scope/compare.py`](sim/scope/compare.py)) | **50.143 MHz** Tang Nano 20K (**44/44 live scope captures PASS**) | The Tang Nano 20K running the frozen `G1` design confirmed Metro RP2350 Arm SWD `DPIDR` `0x4C013477` (`1,000/1,000` clean up to `8.357 MHz`, [SWD report](docs/hardware/SWD-RP2350-BRINGUP.md)), DREQ-paced UART TX (`328/328`B) & RX FIFO (`52/52`B, Pin 25 pad read-back), and **44 live Rigol MHO954 capture triplets** (`.png` + `.csv` + `.compare.json`, `44/44` `PASS`) covering all 16 baseline protocols/glitcher, JTAG, 18/20 wire-driving census protocols, all **8/8** sealed-draw held-out protocols, and the **`20 ns` wire-to-wire HFT tick-to-trigger** on the FPGA ([Scope report](docs/hardware/SCOPE-VERIFICATION.md), [Interactive viewer](docs/viewer/index.html); 2-ch push-pull on GP25/GP26, single-leg USB without Wing U12; target-only `spi_target`/`i2c_target` verified on RTL + `4x4` GL). |

### 4.1 What Lean checks

**Can the shipped microcode run safely?** The [binary certifier](formal/lean/README.md) starts with the 64-bit words in each of the 62 committed `.hex` files. A [Python generator](scripts/gen_lean_artifacts.py) proposes reachable instructions and timing bounds. Lean independently checks those witnesses against the sequencer model. All 62 images satisfy the control-flow and paced-segment checks. Two programs, `onewire_master` and `smbus_pec`, deliberately use the software trap instruction. The other 60 are trap-free in that model.

This caught a real discrepancy. The [RTL](rtl/sbb03_seq/sbb03_seq.sv#L209) uses the immediate as an absolute branch target only when `imm_dest = 2`. The OCaml analyzer had accepted other destinations. [Timing_cert](compiler/proto-dsl/lib/timing_cert.ml) now rejects them, and both [Lean](formal/lean/ProtoSeq/VerifyCorpus.lean) and [OCaml](compiler/proto-dsl/test/test_c1.ml) check the failure case.

**How closely do those models follow the hardware?** On every run, Yosys translates the frozen PC generator, loop engine and fractional baud accumulator. [RTL refinement](formal/lean/ProtoSeq/RtlRefinement.lean) checks their behavior under the stated control conditions. The [synchronizer proof](formal/lean/ProtoSeq/CdcSync.lean) allows the first flip-flop to sample either value on a transition. If the input then stays stable, the second stage settles by the third sampling edge. This is a digital bound under that sampling assumption.

**Did routing change the logic?** A [separate Lean project](formal/lean-gl/README.md) translates the frozen RTL and the submitted `4×4` netlist. It checks every next-state and output bit, then uses induction to extend agreement to every cycle. Both designs start in corresponding states with a one-hot RX state and see the same input pins and SRAM read data. The proof covers the SRAM interface. Memory internals, path delays and electrical behavior remain separate verification tasks.

The [kernel audit](formal/lean/check_axioms.lean) checks 63 theorem dependencies using only standard Lean axioms. The [routed audit](formal/lean-gl/check_axioms_gl.lean) also permits the native certificate checker used by `bv_decide`. Neither proof establishes protocol interoperability. For example, checking the transmitted waveform exposed an Ethernet word-boundary gap that the instruction timing checks could miss.

> **AI-Assisted Engineering Disclosure (per the [competition FAQ](https://blog.janestreet.com/protocol-emulator-asic-competition/#faq)):** AI coding agents (Antigravity/Gemini, Claude and Codex, with independent review passes via Grok) were used heavily for RTL iteration, protocol microcode and OCaml EDSL authoring, testbench expansion, tooling, and documentation. Human architectural oversight — setting the composable VLIW + engine-let architecture, deciding to remove the early fixed-function CAN controller before the Gate `G1` freeze, designing the ProtoSeq Wing PCB, and operating the physical Tang Nano 20K / RP2350 / MHO954 bench — is logged in [`TIMELOG.md`](docs/project/TIMELOG.md). Agents were also used adversarially to audit one another for fixed-function leaks, overclaims, and measurement defects (e.g., [`DESIGN_ASSESSMENT.md`](docs/claude/DESIGN_ASSESSMENT.md) and [`docs/reviews/`](docs/reviews/)), and every claim in the final submission is gated by the deterministic verification suite above (`./scripts/preflight.sh --full`) plus live hardware captures.

---

## 5. Physical Implementation & Compact `4x4` Tile Allocation (`IHP SG13CMOS5L`, `60 MHz`)

ProtoSeq achieves **approximately twice the functional density** while preserving its 61 MHz slow-corner timing capability. Compacting the design from 8×4 to 4×4 tiles reduced maximum routed net length by **9.3%**, with no changes to the RTL, instruction set or protocol capabilities. The [LibreLane post-route reports](tinytapeout/README.md) show a slow-corner Fmax of 61.02 MHz for 8×4 and 61.01 MHz for 4×4.

* **Footprint (`4x4` Final Submission — half the `8x4` die area):** Hardened on a compact **`4x4`** (`16`-tile, `854.40 × 710.64 µm`, `0.607 mm²`) IHP SG13CMOS5L allocation (`tt_block_4x4_pgvdd.def`) from the exact same frozen Gate `G1` RTL (LibreLane `3.1.0.dev3`, `IHP-Open-PDK @ 2bbec75`):
  * **Cells & Utilization:** **`17,984` stdcells (`1,580` flops)** + `RM_IHPSG13_1P_256x64_c2_bm_bist` (`784.48 × 118.78 µm`) occupy **`56.44%`** of `4x4` (**`48.38%`** stdcell), cutting die area by **50.4%** vs. the earlier `8x4` run (`1.225 mm²` → **`0.607 mm²`**) while shortening routed wirelength (`777.98 mm` → **`773.60 mm`**) and max net length (`1,308 µm` → **`1,186 µm`**).
  * **Timing Closure (`60 MHz`, `16.66 ns` period with scaled TT-mux IO SDC):** **`+0.268 ns` slow-corner setup slack** (`Fmax = 61.01 MHz` at `1.08 V, 125 °C`, `0` violations), **`+4.290 ns` typ** (`+6.459 ns` reg-to-reg ⇒ `98.03 MHz`), **`+4.721 ns` fast**, `0` hold violations (`+0.108 ns` fast min).
  * **SRAM Integration & Signoff:** Custom LibreLane plugin ([`tinytapeout/librelane_plugin_proto_emu.py`](tinytapeout/librelane_plugin_proto_emu.py)) aligns `Metal4` PDN stripes across the SRAM macro (`Project.ExtendPowerStripes`) and inserts antenna diodes on SRAM inputs (`Project.DiodesOnSramPins`), achieving **`0` routing DRC, `0` KLayout DRC, `0` LVS errors, `0` antenna violations, `0.195 mV` worst IR drop**, **9/9 Tiny Tapeout prechecks** ([`precheck_results.md`](tinytapeout/signoff/precheck_results.md)), **unbounded RTL↔GL equivalence**, **61/61 black-box gate-level cocotb tests**, and **`60.02 MHz` slow-corner SDF causal perturbation proof** ([`SDF_TIMING_FEASIBILITY.md`](docs/reviews/SDF_TIMING_FEASIBILITY.md)).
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

[![3D render of the 4x4 IHP SG13CMOS5L routed GDS showing Metal 1–4, Vias 1–3, and the 256x64 SRAM macro. Play the 10-second orbit video.](docs/architecture/die-3d.png)](docs/architecture/die-orbit.mp4)

*[Orbit the 3D GDS die in your browser](https://jfabienke.github.io/jane-street-challenge/3d/) · [Watch the 10-second 3D orbit (MP4)](docs/architecture/die-orbit.mp4) · Rendered from [`tt_um_jfabienke_proto_emu.gds`](tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.gds) (`411,644` instanced boxes across 8 IHP SG13CMOS5L layers) using [`No1089/gds-3d-render`](https://github.com/No1089/gds-3d-render) (MIT).*

* **Companion PMOD PHY Board ([`hardware/tt-proto-wing/`](hardware/tt-proto-wing/README.md)):** Editable KiCad schematic, routed four-layer PCB, fabrication files, netlist, and BOM for a 2×6 PMOD transceiver wing (`SN65HVD230` CAN PHY, 10BASE-T differential driver/comparator, USB low-speed host with switched 5 V VBUS and 15 kΩ data pulldowns, I2C/1-Wire pull-ups, SPI flash, and I2C EEPROM).

### Wing renders and design files

| Component side | Pmod and switch bank | Underside and pin labels |
| :---: | :---: | :---: |
| [![Top view of the components](hardware/tt-proto-wing/renders/component-side.png)](hardware/tt-proto-wing/renders/component-side.png) | [![Oblique view from the Pmod header](hardware/tt-proto-wing/renders/pmod-side.png)](hardware/tt-proto-wing/renders/pmod-side.png) | [![Underside showing connector and switch legends](hardware/tt-proto-wing/renders/underside.png)](hardware/tt-proto-wing/renders/underside.png) |

[Board guide and switch settings](hardware/tt-proto-wing/README.md) · [KiCad project](hardware/tt-proto-wing/TT-Proto-Wing.kicad_pro) · [Schematic PDF](hardware/tt-proto-wing/TT-Proto-Wing.pdf) · [BOM](hardware/tt-proto-wing/bom.csv) · [V3 fabrication and assembly ZIP](hardware/tt-proto-wing/TT-Proto-Wing-V3.zip)

---

## 6. Reproduce Everything Locally

Inspect a recorded flash-ID transaction with the desktop telemetry CLI. Install it with `cargo install --locked --path tools/pemctl`, then run `pemctl verify` for a console report, `pemctl --agent-json verify` for machine-readable checks, or `pemctl --tui verify` to explore the pin transitions in Ratatui. Use `pemctl compare reference.json observed.json` to locate the first differing SPI bit or RX FIFO byte. All three modes work with the bundled RTL capture. [Run a fresh capture or connect a Pico service](tools/pemctl/)

Run the commands below from the repository root. Start with Icarus Verilog for the RTL suite and Cargo for offline HTTPS and frame padding. The signed draw check requires the full Git history and `uv`. See the [build and signoff record](tinytapeout/README.md) for PDK requirements.

```sh
# Run all 85 self-checking RTL benches, including the sealed draw and blind ISA trial
./sim/run_regress.sh

# Verify the sealed drand draw and run 39 independent decoder checks
uv run --with py-ecc==8.0.0 scripts/held_out_draw.py --verify
python3 scripts/verify_sigrok.py

# Offline HTTPS over emulated 10BASE-T and Ethernet frame padding
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset

# Stateful pin-level sessions including the RTL-backed localhost HTTPS test
bash sim/sessions/run.sh

# Cross-compile the Rust profiles and replay assembled standalone PIO programs
rustup target add thumbv6m-none-eabi
python3 scripts/check_protocol_backends.py

# Pico 2 driver against RTL, including USB host, mass storage, CAN and UDP
bash firmware/pico-bridge/sim/check.sh

# Run 537 OCaml checks covering 65 specs, SBB-03 co-simulation and 62 timing certificates
(cd compiler/proto-dsl && dune test)

# Host-bus Rust unit tests + deterministic offline TLS 1.3 + smoltcp + 10BASE-T e2e test
cargo test --manifest-path firmware/host-bus/Cargo.toml

# Bare-metal RP2040/RP2350 #![no_std] build verification
cargo check --manifest-path firmware/host-bus/Cargo.toml --no-default-features --target thumbv6m-none-eabi

# Kani Bounded Model Checking formal proofs (requires kani-verifier 0.68+)
cargo kani --manifest-path firmware/host-bus/Cargo.toml

# Optional live internet TLS 1.3 test over emulated 10BASE-T PHY to blog.janestreet.com:443
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset -- --ignored --nocapture

# Tiny Tapeout RTL sync check & black-box cocotb tests (61/61 RTL and 61/61 post-PnR gate-level)
make -C tinytapeout check-sync
uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test
uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test GATES=yes PDK_ROOT="${PDK_ROOT:-$HOME/.pdk}"

# Formal unbounded RTL <-> post-P&R gate-level sequential equivalence (Yosys + ABC dprove)
./formal/equiv/check_equiv.sh

# Lean 4.36.0, Python 3 and Yosys. Check RTL translation and all 62 .hex images.
./formal/lean/run_formal.sh

# Regenerate and prove the routed model. See formal/lean-gl/README.md for the Liberty file.
PDK_ROOT="${PDK_ROOT:-$HOME/.pdk}" ./formal/lean-gl/run_formal_gl.sh

# USB host driver, response clock sweep, engine-let induction and slow-corner SDF
python3 scripts/demo_usb_host_rpi.py --self-test
python3 scripts/check_usb_clocks.py
./formal/enginelets/run_formal.sh
python3 tinytapeout/test/sdf/run_sdf_feasibility.py --usb-host

# Curated campaign (12 RTL and 41 firmware), then the release campaign (132 and 41)
python3 scripts/run_mutations.py --fw-mutants
python3 scripts/run_mutations.py --release

# Release preflight covers RTL sync, software, RTL and gate-level tests, equivalence and mutations
./scripts/preflight.sh --full
```

### Keeping a release reproducible

Run `make check-generated` from a full clone with Python 3.11 or newer. It checks the submitted chip files, ISA bindings, Lean inputs, evidence manifest, protocol table and viewer data offline. To check each outgoing branch tip automatically, run `make install-hooks` once per clone. Existing hooks are preserved.

After changing a protocol, run `make regenerate` with Node.js, Cargo and Icarus installed. Review the diff before committing it. This also replays the pin handoff. Frozen RTL, scope measurements and physical signoff files stay untouched.

For a release candidate, push the commit to `main` and use an authenticated GitHub CLI from the same checkout.

1. Run `make start-release` to start missing or failed checks. It reuses active and successful runs.
2. Run `make check-release` to inspect the run links. It writes `build/release-<commit>.json` only when tests, formal proofs, the full mutation campaign, the GDS rebuild with prechecks and the routed Lean proof all pass on that commit. The commands leave tags and deployments unchanged.

---

## 7. Judge's 5-Minute Code Reading Tour

1. **Architecture & Microcode ISA:** [`docs/architecture/ADD.md`](docs/architecture/ADD.md) and [`spec/isa_csr.toml`](spec/isa_csr.toml) (single source of truth generating `.svh`, `.ml`, and `.rs` definitions)
2. **Core Silicon, Sealed-Draw & Post-Freeze Proof:** [`rtl/proto_core.sv`](rtl/proto_core.sv) → [`rtl/sbb03_seq/sbb03_seq.sv`](rtl/sbb03_seq/sbb03_seq.sv) (VLIW engine) → [`rtl/sbb01_shift/`](rtl/sbb01_shift/) & [`rtl/sbb02_line/`](rtl/sbb02_line/) · [`docs/project/HELD_OUT_ROUND.md`](docs/project/HELD_OUT_ROUND.md) (`8/8` `drand 6692565` sealed draw) · [Blind ISA trial](docs/project/BLIND_ISA_TRIAL.md) (`6/6`) · [`docs/project/POST_FREEZE_CENSUS.md`](docs/project/POST_FREEZE_CENSUS.md) (`20/20` census on frozen `18493a2`)
3. **OCaml 3-Layer Compiler, Static Timing Certifier & Hardcaml Model:** [`compiler/proto-dsl/lib/specs.ml`](compiler/proto-dsl/lib/specs.ml), [`specs_wave1..5.ml`](compiler/proto-dsl/lib/), [`specs_held_out.ml`](compiler/proto-dsl/lib/specs_held_out.ml), [`specs_blind_trial.ml`](compiler/proto-dsl/lib/specs_blind_trial.ml), [`lower.ml`](compiler/proto-dsl/lib/lower.ml), [`timing_cert.ml`](compiler/proto-dsl/lib/timing_cert.ml) ([`TIMING_CERTIFICATES.md`](docs/reviews/TIMING_CERTIFICATES.md)), and [`sbb03_hardcaml.ml`](compiler/proto-dsl/lib/sbb03_hardcaml.ml)
4. **Generated Typestates, Kani Proofs, TLS 1.3 & CLI Inspector:** [`firmware/host-bus/src/generated_host.rs`](firmware/host-bus/src/generated_host.rs), [`e2e_tls13_10baset.rs`](firmware/host-bus/tests/e2e_tls13_10baset.rs), and [`tools/pemctl/`](tools/pemctl/README.md)
5. **Verification and physical signoff.** Start with the [USB turnaround case study](#full-speed-usb-verification-and-validation-case-study), then explore [`formal/README.md`](formal/README.md), [`docs/reviews/MUTATION_REPORT.md`](docs/reviews/MUTATION_REPORT.md) (`172/172 = 100%` non-equiv), [`tinytapeout/README.md`](tinytapeout/README.md), [`docs/hardware/SCOPE-VERIFICATION.md`](docs/hardware/SCOPE-VERIFICATION.md) (`44/44` live MHO954 captures), and [`docs/viewer/index.html`](docs/viewer/index.html)
6. **Scaling Up the Architecture:** [`docs/architecture/SCALING_UP.md`](docs/architecture/SCALING_UP.md) (from the Tiny Tapeout prototype to production board-management and line-rate framing ASICs)

<details>
<summary>Full Repository Layout</summary>

| Path | Contents |
|---|---|
| [`rtl/`](rtl/) | Frozen Gate `G1` SystemVerilog (`18493a2`, `git diff 18493a2 HEAD -- rtl/` empty): `proto_core.sv` and `sbb01`–`sbb07` |
| [`tinytapeout/`](tinytapeout/README.md) | `4x4` @ `60 MHz` IHP SG13CMOS5L submission `tt_um_jfabienke_proto_emu`, LibreLane SRAM plugin, committed GDS/OAS/LEF/netlist, `9/9` prechecks, `61/61` black-box cocotb tests |
| [`compiler/proto-dsl/`](compiler/proto-dsl/README.md) | OCaml 5 EDSL with 65 specifications, 62 bit-exact `.hex` images, `Timing_cert`, PIO and Rust generation, and `SBB-03` co-simulation (537 checks) |
| [`compiler/proto-asm/`](compiler/proto-asm/README.md) | Rust 64-bit VLIW assembler/disassembler with branch-delay checking & `63` `.pasm` / `62` `.hex` protocol images (`19/19` tests) |
| [`firmware/host-bus/`](firmware/host-bus/README.md) | `#![no_std]` RP2040/RP2350 PIO bus driver, `Layer1Driver`, CAN fault confinement, generated ZST typestates, Kani (`307/307`), offline/live TLS 1.3 e2e test |
| [`tools/pemctl/`](tools/pemctl/README.md) | Rust CLI, `--agent-json`, and Ratatui TUI capture decoder & verifier for SPI flash telemetry (`12/12` tests, Puya & Winbond W25Q32JV references, clock-drift timing budget) |
| [`formal/`](formal/README.md) | TLA+ host-bus/FIFO/IRQ models + `68/68` RTL trace replay (`formal/tla/`), `yosys sat` (`sbb02/`, `sbb04/`, `sbb06/`), unbounded Yosys+ABC `dprove` RTL↔`4x4` GL & `A114` proofs (`formal/equiv/`) |
| [`sim/`](sim/README.md) | `85` self-checking SystemVerilog regression, constrained-random coverage (`36/36` bins), RP2040/RP2350 PIO, and Hardcaml equivalence benches + `run_regress.sh` & `sim/scope/` |
| [`fpga/`](fpga/README.md) | Tang Nano 20K (`50.143 MHz`) wrapper, Gowin constraints, SPI oracle BIST, live SWD & 58 MHO954 traces |
| [`hardware/tt-proto-wing/`](hardware/tt-proto-wing/README.md) | 2×6 PMOD transceiver & target wing KiCad schematics, 4-layer PCB, fabrication ZIP, netlist, and BOM |
| [`spec/`](spec/README.md) & [`tests/`](tests/) | Single-source `isa_csr.toml` spec & golden protocol vector suites |
| [`docs/`](docs/README.md) | `ARS.md`, `ADD.md`, `SCALING_UP.md`, `SBB-01..09`, `HELD_OUT_ROUND.md`, `POST_FREEZE_CENSUS.md`, `SIGROK_VERIFICATION.json`, `TIMING_CERTIFICATES.md`, `MUTATION_REPORT.md`, interactive viewer (`viewer/`), hardware bring-up & scope reports (`hardware/`), TLA+ & hardening notes, `ROADMAP.md`, `TIMELOG.md` |

</details>

[MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
