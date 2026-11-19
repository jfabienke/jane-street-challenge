<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

A microcoded, software-defined serial protocol emulator implemented in `6x4` tiles ($1289.28\,\mu\text{m} \times 710.64\,\mu\text{m}$) on IHP 130nm SG13CMOS5L. Instead of hardwiring individual peripheral controllers, a **64-bit horizontal VLIW sequencer (`SBB-03`)** fetches one instruction per clock cycle at 50 MHz from an on-chip **`256 x 64` single-port SRAM macro** (`RM_IHPSG13_1P_256x64_c2_bm_bist`) and orchestrates six composable datapath engines in lockstep:

- **`SBB-01` (Shift, Galois CRC & Symbol Filter):** 32-bit TX serializer (with auto-chaining and in-flight CRC/tail append), 32-bit RX deserializer, programmable 1-to-32-bit Galois LFSR CRC/parity engine, and 16-bit symbol match filter.
- **`SBB-02` (Line Coding, Bit-Stuffing & Sync Hunter):** Hardware NRZ, NRZI, Manchester (IEEE 802.3), and IrDA SIR (3/16 pulse) encoder/decoder, programmable run-length bit stuffer/destuffer (CAN 5-identical and USB 6-ones rules), and 16-bit sync-word hunter.
- **`SBB-03` (64-Bit VLIW Sequencer):** Single-cycle branch/jump unit with 1-cycle productive delay slot, zero-overhead hardware loop engine, programmable condition evaluator (16 external/internal conditions), and hardware exception trap vectoring.
- **`SBB-04` (I/O Conditioning & 4-Channel Crossbar):** 2/3-stage input synchronizers, integrating glitch filters, 4 logical output/OE channels routed to `uio[7:0]` (supporting push-pull, open-drain `OE = ~data`, SPI clock generation, and cycle-accurate CAN bitwise arbitration / bit-error monitoring).
- **`SBB-05` (Fractional-N Timing, Glitch & Timestamp Engine):** Dual 16-bit down-counters with `16.8` fractional-N baud accumulation, edge-resynchronized CDR bit timer, link-pulse generator, event latch, and 32-bit free-running timestamp capture.
- **`SBB-06` (Split Staging FIFOs):** Depth-4 32-bit TX FIFO and depth-4 33-bit RX FIFO (32-bit payload + 33rd-bit Layer-1 status tag demarcating frame boundaries, CRC validity, bit counts, and microcode flags).
- **`SBB-07` (Asynchronous Host Bridge & 128-Byte CSR Bank):** 8-bit strobed host bus on `ui_in[7:0]` / `uo_out[7:0]` with `HOST_DREQ` (`uo_out[6]`) hardware flow control and `IRQ_LINE` (`uo_out[7]`) interrupt signaling.

### 15 Compiled Protocol Specs + USB Full-Speed on Unmodified Silicon

All 15 compiler specs below are provisioned from a single **OCaml EDSL compiler (`compiler/proto-dsl`)** that lowers each specification across three layers: (1) 64-bit `SBB-03` VLIW microcode (`.pasm` / `.hex`) + CSR tables, (2) RP2040/RP2350 PIO host-bus transport (`ParallelHostBus`), and (3) `#![no_std]` Rust **Zero-Sized Typestate Session Machines** + **Zero-Copy `u32` Frame Codecs** (`firmware/host-bus`), verified by TLA+ (`SBB07Irq`, `SBB07TxStream`, `SBB07RxStream`), Hardcaml-style `Cyclesim` co-simulation, Kani `0.68.0` bounded model checking (`5/5` formal harnesses, `307/307` CBMC checks), constrained-random verification (`tb_proto_core_crv.sv`, `36/36` coverage bins), and `35/35` SystemVerilog regression benches (including post-freeze **USB 1.1/2.0 Full-Speed `12 Mbit/s` @ `48 MHz`**, `usb_fs.pasm` / `tb_usb_fs.sv`):

| # | Protocol | Rate (@ 50 MHz) | Key Hardware Datapath Blocks Exercised |
| :---: | :--- | :---: | :--- |
| 1 | **UART 8N1** (`uart_tx`) | `115.2 kbaud` | `SBB-05` fractional-N baud ($N=434, F=7$) + `SBB-01` 10-bit TX/RX shifters |
| 2 | **4-Wire SPI NOR Flash** (`spi_flash`) | `3.125 MHz` | `SBB-04` hardware `spi_sck` (`CPOL=0, CPHA=0`) + full-duplex 8-bit shift |
| 3 | **I2C EEPROM Write (Unrolled)** (`i2c_eeprom`) | `400 kHz` | `SBB-04` open-drain `SCL`/`SDA` (`OE_SRC=3`) + 9th-clock slave `ACK` check |
| 4 | **I2C EEPROM Write (Looped)** (`i2c_eeprom_looped`) | `400 kHz` | `SBB-01` TX serializer + `SBB-03` hardware loop (83% microcode reduction) |
| 5 | **SMBus Write Byte + PEC** (`smbus_pec_write`) | `100 kHz` | `SBB-01` Galois `CRC-8` (`poly=0x07`) + `trap` on `NACK` or bad PEC |
| 6 | **Dallas 1-Wire Master** (`onewire_master`) | `16.6 kbit/s` | Open-drain reset/presence + time-slot read + reflected Dallas `CRC-8` (`0x31`) |
| 7 | **SAE J2716 SENT** (`sent_frame`) | `333 kHz` tick | Pulse-period nibble encoding (`12..27` ticks) + `CRC-4` (`poly=0x1D`) |
| 8 | **ANSI E1.11 DMX512** (`dmx512`) | `250 kbaud` | `88 us` break + `8 us` mark-after-break + 11-bit `8N2` slot streaming |
| 9 | **ISO 17987 LIN 2.2A** (`lin_2_2`) | `19.2 kbaud` | 13-bit dominant synch break + Protected ID ($P_0, P_1$) + enhanced checksum |
| 10 | **CAN 2.0A / 2.0B** (`can_2_0b`) | `1 Mbit/s` | 5-bit symmetric stuffer/destuffer, `CRC-15` (`0x4599`), bitwise arbitration, ISO 11898-1 fault confinement |
| 11 | **10BASE-T Ethernet** (`eth_10baset`) | `10 Mbit/s` | IEEE 802.3 Manchester coder/CDR, 16 ms NLP link pulses, CSMA/CD collision jam + exponential backoff |
| 12 | **USB 1.1 Low-Speed** (`usb_ls`) | `1.5 Mbit/s` | NRZI + 6-ones bit stuffing, 8-bit `SYNC` hunter, edge-resync CDR, `2T` `SE0` + `1T` `J` EOP, `CRC-5`/`CRC-16` |
| 13 | **ARM SWD (ADIv5.2)** (`swd`) | `3.125 MHz` | Bidirectional `SWDIO` 1-cycle turnaround (`Trn`), 3-bit `ACK`, 32-bit `IDCODE` + 1-bit Galois even parity |
| 14 | **IEEE 1149.1 JTAG** (`jtag`) | `3.125 MHz` | 4-wire `TCK`/`TMS`/`TDI`/`TDO` 43-clock TAP state trajectory + 32-bit `IDCODE` DR scan |
| 15 | **PS/2 Keyboard/Mouse** (`ps2`) | `12.5 kHz` | Open-drain host clock-inhibit + `RTS`, falling-edge `ExtPin` sampling (`CSR_SHIFT_CLK_PIN=0x08`), 1-bit odd parity |

## How to test

Hold `rst_n` low for at least 2 clocks with a 50 MHz clock running. Over the 8-bit strobed host bus (`ui_in[7]` = `HOST_STROBE`, `ui_in[6]` = `HOST_CMD_DATA_N`, `ui_in[5:0]` = tagged nibble), read `CSR_CHIP_ID_REV` (`0x7F`); it returns `0x53` (`'S'`). Load any `.hex` microcode image with the `CMD_SRAM` command (header, PC low/high nibbles, 16 data nibbles per 64-bit word), apply the protocol's `.csr.json` initialization table via `CMD_CSR`, and write `CSR_CORE_CTRL` (`0x00`) = `0x01` to start execution. Stream outbound frames via `CMD_TX_FIFO` paced by `HOST_DREQ` (`uo_out[6]`), and read received frames and 33rd-bit-tagged `RxStatus` words via `CMD_RX_FIFO`. `test/test.py` and `sim/run_regress.sh` exercise the full pin-level protocol suite.

## External hardware

The RP2350 on the Tiny Tapeout demo board (driving the 8-bit strobed host bus via the verified 15-instruction `ParallelHostBus` PIO program), plus the optional **TT-Proto-Wing** PMOD/carrier board (providing a prototype 10BASE-T MagJack front end, SN65HVD230 CAN transceiver, transmit-only RS-485, externally powered USB low-speed Type-A host port, on-board targets, and logic-level headers).
