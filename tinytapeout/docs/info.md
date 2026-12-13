<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

ProtoSeq is a microcoded serial protocol emulator implemented in `4x4` tiles (854.40 µm × 710.64 µm) on IHP 130nm SG13CMOS5L. Instead of hardwiring individual peripheral controllers, a **64-bit horizontal VLIW sequencer (`SBB-03`)** fetches one instruction per clock cycle at up to 60 MHz from an on-chip **`256 x 64` single-port SRAM macro** (`RM_IHPSG13_1P_256x64_c2_bm_bist`) and orchestrates six composable datapath engines in lockstep:

- **`SBB-01` (Shift, Galois CRC & Symbol Filter):** 32-bit TX serializer (with auto-chaining and in-flight CRC/tail append), 32-bit RX deserializer, programmable 1-to-32-bit Galois LFSR CRC/parity engine, and 16-bit symbol match filter.
- **`SBB-02` (Line Coding, Bit-Stuffing & Sync Hunter):** Hardware NRZ, NRZI, Manchester (IEEE 802.3), and IrDA SIR (3/16 pulse) encoder/decoder, programmable run-length bit stuffer/destuffer (CAN 5-identical and USB 6-ones rules), and 16-bit sync-word hunter.
- **`SBB-03` (64-Bit VLIW Sequencer):** Single-cycle branch/jump unit with 1-cycle productive delay slot, zero-overhead hardware loop engine, programmable condition evaluator (16 external/internal conditions), and hardware exception trap vectoring.
- **`SBB-04` (I/O Conditioning & 4-Channel Crossbar):** 2/3-stage input synchronizers, integrating glitch filters, 4 logical output/OE channels routed to `uio[7:0]` (supporting push-pull, open-drain `OE = ~data`, SPI clock generation, and cycle-accurate CAN bitwise arbitration / bit-error monitoring).
- **`SBB-05` (Fractional-N Timing, Glitch & Timestamp Engine):** Dual 16-bit down-counters with `16.8` fractional-N baud accumulation, edge-resynchronized CDR bit timer, link-pulse generator, event latch, and 32-bit free-running timestamp capture.
- **`SBB-06` (Split Staging FIFOs):** Depth-4 32-bit TX FIFO and depth-4 33-bit RX FIFO (32-bit payload + 33rd-bit Layer-1 status tag demarcating frame boundaries, CRC validity, bit counts, and microcode flags).
- **`SBB-07` (Asynchronous Host Bridge & 128-Byte CSR Bank):** 8-bit strobed host bus on `ui_in[7:0]` / `uo_out[7:0]` with `HOST_DREQ` (`uo_out[6]`) hardware flow control and `IRQ_LINE` (`uo_out[7]`) interrupt signaling.

### 62 protocol profiles on frozen Gate `G1` RTL

The core is frozen at Gate `G1` (`git diff 18493a2 HEAD -- rtl/` empty) and hardened with LibreLane on `4x4` IHP SG13CMOS5L (`17,984` stdcells, `1,580` flops, `56.44%` util / `48.38%` stdcell, `+0.268 ns` slow-corner setup slack @ `60 MHz` / `61.01 MHz` Fmax, `0` DRC / `0` LVS / `0` antenna, `9/9` Tiny Tapeout prechecks). A 3-layer **OCaml EDSL compiler (`compiler/proto-dsl`)** compiles protocol specs into (1) 64-bit `SBB-03` VLIW microcode (`.pasm` / `.hex`) + CSR tables, (2) RP2040/RP2350 PIO host-bus transport (`ParallelHostBus`), and (3) `#![no_std]` Rust **Zero-Sized Typestate Session Machines** + **Zero-Copy `u32` Frame Codecs** (`firmware/host-bus`), paired with a binary-level static CFG timing & delay-slot certifier (**`62/62` `.hex` images CERTIFIED**).

Verification spans TLA+ (`SBB07Irq`, `SBB07TxStream`, `SBB07RxStream`, `68/68` RTL trace replay), Hardcaml-style `Cyclesim` co-simulation (`250/250` + `1,657/1,657` cycles), Kani `0.68.0` bounded model checking (`5/5` harnesses, `307/307` CBMC checks), unbounded Yosys + ABC `dprove` RTL ↔ post-P&R gate-level sequential equivalence (`3,166` latches proved), constrained-random verification (`tb_proto_core_crv.sv`, `36/36` coverage bins), `85/85` SystemVerilog regression benches, `61/61` black-box RTL & `GATES=yes` post-P&R cocotb tests, isolated RTL + firmware mutation testing (`53/53 = 100.0%` preflight kill rate), live RP2350 Arm SWD bring-up (`8.36 MHz`), and **`44/44` live Tang Nano 20K + Rigol MHO954 oscilloscope captures**.

#### Baseline & Early Post-Freeze Protocols (16 Protocols across 15 Rows)

| # | Protocol | Rate (@ 50 MHz) | Key Hardware Datapath Blocks Exercised |
| :---: | :--- | :---: | :--- |
| 1 | **UART 8N1 & IrDA SIR** (`uart_tx`, `irda_sir`) | `115.2 kbaud` | `SBB-05` fractional-N baud (`N=434, F=7`), `SBB-01` 10-bit TX/RX, `SBB-02` 3/16 SIR pulse mode |
| 2 | **4-Wire SPI NOR Flash** (`spi_flash`) | `3.125 MHz` | `SBB-04` hardware `spi_sck` (`CPOL=0..3`) + full-duplex 8-bit shift |
| 3 | **I2C EEPROM Write (Unrolled & Looped)** (`i2c_eeprom*`) | `400 kHz` | `SBB-04` open-drain `SCL`/`SDA` (`OE_SRC=3`), `SBB-03` hardware loop (83% reduction), 9th-clock `ACK` check |
| 4 | **SMBus Write Byte + PEC** (`smbus_pec`) | `100 kHz` | `SBB-01` Galois `CRC-8` (`poly=0x07`) + `trap` on `NACK` or bad PEC |
| 5 | **Dallas 1-Wire Master** (`onewire_master`) | `16.6 kbit/s` | Open-drain reset/presence + time-slot read + reflected Dallas `CRC-8` (`0x31`) |
| 6 | **SAE J2716 SENT** (`sent_frame`) | `333 kHz` tick | Pulse-period nibble encoding (`12..27` ticks) + `CRC-4` (`poly=0x1D`) |
| 7 | **ANSI E1.11 DMX512-A** (`dmx512`) | `250 kbaud` | `92 us` break + `12 us` mark-after-break + 11-bit `8N2` slot streaming |
| 8 | **ISO 17987 LIN 2.2A** (`lin_2_2`) | `19.2 kbaud` | 13-bit dominant synch break + Protected ID (`P0, P1`) + enhanced checksum |
| 9 | **CAN 2.0A / 2.0B** (`can`) | `1 Mbit/s` | 5-bit symmetric stuffer/destuffer, `CRC-15` (`0x4599`), bitwise arbitration, host fault confinement |
| 10 | **10BASE-T Ethernet MAC** (`eth_10baset`) | `10 Mbit/s` | IEEE 802.3 Manchester coder/CDR, 16 ms NLP link pulses, CSMA/CD collision jam, offline/live TLS 1.3 |
| 11 | **USB 1.1 Low-Speed** (`usb_ls`) | `1.5 Mbit/s` | NRZI + 6-ones bit stuffing, 8-bit `SYNC` hunter, edge-resync CDR, `2T` `SE0` + `1T` `J` EOP, `CRC-5`/`CRC-16` |
| 12 | **USB 1.1 / 2.0 Full-Speed** (`usb_fs`) | `12 Mbit/s` (@ 48 MHz) | `T = 4` clks/bit NRZI + 6-ones stuffing + exact 8-clk `SE0` / 4-clk `J` EOP + edge-resync CDR |
| 13 | **ARM SWD (ADIv5.2 / ADIv6)** (`swd`) | `3.125–8.36 MHz` | Bidirectional `SWDIO` 1-cycle turnaround (`Trn`), 3-bit `ACK`, 32-bit `IDCODE` + 1-bit Galois even parity |
| 14 | **IEEE 1149.1 JTAG TAP** (`jtag`) | `3.125 MHz` | 4-wire `TCK`/`TMS`/`TDI`/`TDO` 43-clock TAP state trajectory + 32-bit `IDCODE` DR scan |
| 15 | **PS/2 Keyboard/Mouse** (`ps2`) | `12.5 kHz` | Open-drain host clock-inhibit + `RTS`, falling-edge `ExtPin` sampling (`CSR_SHIFT_CLK_PIN=0x08`), odd parity |

#### Post-Freeze 20/20 Expansion Census (Zero RTL Edits — All Verified on RTL, `Timing_cert`, `4x4` `GATES=yes`, and 18/20 Live Scope)

- **Wave 1 (Board Mgmt, Line-Coded & Sub-µs PWM):** IEEE 802.3 **MDIO Clause 22** (`mdio`), **HDLC/SDLC** 5-ones bit-stuffed + CRC-16-CCITT (`hdlc`), **WS2812B/SK6812** 800 kHz (`ws2812b`), **DShot600** ESC (`dshot600`).
- **Wave 2 (Industrial, Avionics, Audio & IR):** **MDIO Clause 45** (`mdio_c45`), **MIL-STD-1553B** Manchester II + invalid-Manchester Command/Data sync (`mil1553`), **Philips I²S** audio (`i2s_audio`), **NEC IR** (`nec_ir`), **Philips RC-5 IR** (`rc5_ir`), **ISO 7816-3** Smartcard `T=0` (`iso7816`), **Modbus RTU** RS-485 `DE` + CRC-16-IBM (`modbus_rtu`), **MIDI** 31.25 kbps (`midi`).
- **Wave 3 (Target Modes, Sensors & Multi-Bit Serial):** **SPI Target** Mode 0 responder (`spi_target`), **I²C Target** 7-bit address matcher via `sbb01_hft_filter` (`i2c_target`), **SWD Read/Write + AP** (`swd_rw`), **HDMI-CEC** arbitrated single-wire (`hdmi_cec`), **Wiegand-26** dual-line access control (`wiegand26`), **APA102/DotStar** 6.25 MHz (`apa102`), **DHT22/AM2302** sensor read (`dht22`), **S/PDIF Bi-Phase Mark (BMC)** 6.25 MHz cell clock (`spdif_bmc`).

#### Eight profiles drawn from the registered pool

The eight drawn profiles cover TDM audio, SDA2506, STM8 SWIM, Morse, DSI lighting, Qi wireless power, SD Card SPI and Microwire.

#### Waves 4 and 5 and the blind ISA trial

The next 12 profiles cover USB PD, DALI, LIN master, native SD, I3C, CAN FD rate switching, USB low-speed DATA1 transmission, FlexRay CRC switching, standalone IrDA SIR, a bus timing probe, IO-Link and M-Bus. The six blind ISA profiles add RC-6, EM4100, AVR PDI, NES, BiSS-C and SpaceWire.

The 65 OCaml specifications also include a symbol trigger and two USB hosts. The mouse, hub and Ethernet ARP exchanges use simulated peers. FPGA measurements are recorded separately.

## How to test

Hold `rst_n` low for at least 2 clocks with a 50 MHz clock running. Over the 8-bit strobed host bus (`ui_in[7]` = `HOST_STROBE`, `ui_in[6]` = `HOST_CMD_DATA_N`, `ui_in[5:0]` = tagged nibble), read `CSR_CHIP_ID_REV` (`0x7F`); it returns `0x53` (`'S'`). Load any `.hex` microcode image with the `CMD_SRAM` command (header, PC low/high nibbles, 16 data nibbles per 64-bit word), apply the protocol's initialization table via `CMD_CSR`, and write `CSR_CORE_CTRL` (`0x00`) = `0x01` to start execution. Stream outbound frames via `CMD_TX_FIFO` paced by `HOST_DREQ` (`uo_out[6]`), and read received frames and 33rd-bit-tagged `RxStatus` words via `CMD_RX_FIFO`. `test/test.py` (`61/61` RTL and `GATES=yes` tests), `sim/run_regress.sh` (`85/85` SV benches), and `./scripts/preflight.sh --full` exercise the full verification suite.

## External hardware

The RP2350 on the Tiny Tapeout demo board (driving the 8-bit strobed host bus via the verified 15-instruction `ParallelHostBus` PIO program), plus the optional **ProtoSeq Wing** PMOD/carrier board (providing a prototype 10BASE-T MagJack front end, SN65HVD230 CAN transceiver, transmit-only RS-485, externally powered USB low-speed Type-A host port, on-board targets, and logic-level headers).
