# Live Oscilloscope Verification: 16 Protocol & Engine-Let Captures on Tang Nano 20K (`Rigol MHO954`)

This report documents the physical oscilloscope verification of **15 protocol captures plus the 20 ns fault-injection glitcher** emitted by the **Protocol Emulator ASIC** running on a **Sipeed Tang Nano 20K** FPGA (`50.143 MHz`) and captured live on a **Rigol MHO954** oscilloscope via the `rigold` gRPC gateway and [`sim/scope/compare.py`](../../sim/scope/compare.py).

All captures were taken on unmodified **Frozen Gate `G1`** core RTL (`rtl/` untouched, no FPGA or MCU flashing). Every pass/fail claim below is backed by an armed single-shot oscilloscope capture (`NORM` sweep, `--arm`), deterministic offline decoding on `rigold`, and bit-exact comparison against [`tests/golden_vectors/`](../../tests/golden_vectors/) or protocol framing rules. Caveats (push-pull vs. open-drain electrical conditions, legacy `27 MHz` script dividers, and detached SWD target) are documented explicitly in [§4](#4-electrical-timing--tooling-findings).

---

## 1. Test Bench & Wiring

- **DUT (FPGA):** Sipeed Tang Nano 20K (`Gowin GW2AR-LV18QN88C8/I7`) running the frozen Gate `G1` bitstream ([`fpga/rtl/fpga_top.sv`](../../fpga/rtl/fpga_top.sv) wrapping [`rtl/proto_core.sv`](../../rtl/proto_core.sv), verified `CSR_CHIP_ID_REV (0x7F) = 0x53` `'S'`).
- **System Clock (`sys_clk`):** **`50.142857 MHz`** (`27 MHz × 13 / 7` Gowin `rPLL`, period $19.943\text{ ns}$).
- **Host Control:** macOS Python over USB to the Tang Nano 20K BL616 companion MCU (`1209:c0ca`) and `2.0 MHz` SPI host bridge.
- **Oscilloscope:** Rigol MHO954 (`RIGOL TECHNOLOGIES,MHO954,MHO9B275102258,00.01.00`, clock synced to Copenhagen local time CET / `UTC+1`) accessed over mutual-TLS gRPC (`rigold`, `1 Mpts` deep-memory raw captures at `125 MSa/s`–`4.0 GSa/s`).
- **Probes & Frontend:** 2× Rigol RP3500A passive `10X` probes (`:CHANx:PROB 10` confirmed via readback before scaling) with shortened ground leads and separated CH1/CH2 routing. Hardware bandwidth limiting was matched to edge speed: `:CHANx:BWL 20M` on slow/medium-rate protocols (`<= 1.5 Mbit/s`, with `:ACQ:TYPE HRES` on `irda_sir`, `spi_mode0`, `swd_tx`, `i2c_400khz`, and `ps2`), and `:CHANx:BWL 250M` on fast-edge captures (`usb_fs`, `eth_10baset`, `glitch_20ns`). Measurements were cleared (`:MEAS:CLE`) before every capture except `glitch_20ns`, which displays CH1-only pulse measurements (`+Width`, `RiseTime`, `FallTime`, `Vmax`, `Vmin`).
- **Built-in Scope Protocol Decode (`:BUS1`):** Enabled on all 6 captures supported by the MHO954 firmware (`UART`/`RS232`, `LIN`, `I²C`/`SMBus`, `CAN`, `SPI`). The MHO954 does not provide built-in `:BUS1` decoders for 1-Wire or SAE J2716 SENT.
- **Reproducible Capture Sidecars:** Every screenshot `scope_captures/<name>.png` is accompanied by its raw 1,000-point/channel screen waveform export (`<name>.csv`) and its machine-readable [`sim/scope/compare.py`](../../sim/scope/compare.py) JSON report (`<name>.compare.json`).
- **Comparison Harness:** [`sim/scope/compare.py`](../../sim/scope/compare.py) with offline unit suite [`sim/scope/test_compare.py`](../../sim/scope/test_compare.py) (`14/14` tests passing).

### Pin Assignment

| Scope Channel | Probe Setting | Tang Nano 20K Pin | `fpga_top` Port | Constraint Citation | Role Across Tests |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **CH1** (Yellow) | `10X`, `20M`/`250M BWL` | **Pin 25** (`GP25`) | `ext_uio[0]` | [`fpga/constraints/tangnano20k.cst#L49-L50`](../../fpga/constraints/tangnano20k.cst#L49-L50) | Single-wire TX (SENT, 1-Wire, DMX512, LIN, UART, IrDA SIR, CAN, 10BASE-T `TD+`, Glitch); `SCL` (SMBus/I²C); `SCLK` (SPI); `SWCLK` (SWD); `D-` (USB); `CLK` (PS/2) |
| **CH2** (Cyan) | `10X`, `20M`/`250M BWL` | **Pin 26** (`GP26`) | `ext_uio[1]` | [`fpga/constraints/tangnano20k.cst#L51-L52`](../../fpga/constraints/tangnano20k.cst#L51-L52) | `SDA` (SMBus/I²C); `MOSI` (SPI); `SWDIO` (SWD, matching John's swapped SWD cable documented in [`SWD-RP2350-BRINGUP.md`](SWD-RP2350-BRINGUP.md#physical-3-pin-jst-sh-wiring--swapped-cable-finding)); `D+` (USB); `DATA` (PS/2) |

---

## 2. Verification Summary

All 16 captures below were recaptured on 2026-11-20 after physically shortening the probe ground leads, syncing the scope clock to CET (`UTC+1`), clearing stale measurement panels, enabling built-in MHO954 `:BUS1` protocol overlays where supported, and saving matching `.csv` + `.compare.json` sidecars alongside every PNG. Rows 1–5 cover the five industrial/automotive protocols; Rows 6–10 cover golden-vector serial/optical/debug protocols; Rows 11–16 cover Fast-Mode I²C, USB LS/FS, 10BASE-T Manchester Ethernet, PS/2, and the 20 ns fault-injection glitcher.

| # | Protocol | Drive Mode | Scope Setup & `:BUS1` Overlay | Native `rigold` Decode / Verification | Measured Rate / Timing Error | `compare.py` & Sidecars |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **1** | **SAE J2716 SENT** (`sent_frame.hex`) | GP25 Push-Pull | `1.0 GSa/s`, `20M BWL` | `sent`: `tick=3.0000 µs`, `sync=168.001 µs`, `status=0`, `Ch1=0x123`, `Ch2=0x456`, `CRC-4=0x8` (`legacy`, valid) | `-0.001%`; max nibble err `0.0029 ticks` (`8.7 ns`) | **PASS (`0`)** · [csv](scope_captures/sent.csv) · [json](scope_captures/sent.compare.json) |
| **2** | **Dallas / Maxim 1-Wire** (`onewire_master.hex`) | GP25 Push-Pull | `500 MSa/s`, `20M BWL` | `onewire`: `speed=standard`, `resets=1`, `presence=false`, `bytes=[0x33]` (`READ_ROM`) | `480.07 µs` Reset + `300 µs` wait + `8 × 120.0 µs` slots | **PASS (`0`)** · [csv](scope_captures/onewire.csv) · [json](scope_captures/onewire.compare.json) |
| **3** | **ANSI E1.11 DMX512-A** (8-ch RGBW) | GP25 Push-Pull | `1.0 GSa/s`, `20M BWL` | `dmx512`: `break=92.00 µs` (`ok`), `mab=12.01 µs` (`ok`), `sc=0x00`, `slots=[255,128,0,64,192,255,0,128]`, `0` framing errs | `250,000.0 Hz` (`+0.000%`) | **PASS (`0`)** · [csv](scope_captures/dmx512.csv) · [json](scope_captures/dmx512.compare.json) |
| **4** | **LIN 2.2A** (`ID=0x23`) | GP25 Push-Pull | `125 MSa/s`, `20M BWL`, **`B1: LIN`** | `lin`: `break=13.00 b`, `sync=0x55`, `PID=0xA3` (parity ok), `[0x11, 0x22, 0x33, 0x44]`, `cksum=0xB1` (`enhanced`) | `19,207.1 Hz` (`+0.037%`) | **PASS (`0`)** · [csv](scope_captures/lin.csv) · [json](scope_captures/lin.compare.json) |
| **5** | **SMBus 2.0 + PEC** (`0x5A` write) | GP25/GP26 Push-Pull | `2.0 GSa/s`, `20M BWL`, **`B1: I2C`** | `i2c`: `addr=0x5A write` (`0xB4`), `data=[0x21, 0x5A, 0x7B]`, `STOP` seen; SMBus PEC CRC-8 residue = `0x00` | `100,084.8 Hz` (`-0.001%` vs. `100,085.5 Hz`) | **PASS (`0`)** · [csv](scope_captures/smbus.csv) · [json](scope_captures/smbus.compare.json) |
| **6** | **UART 115200 8N1** (`uart_golden.json`) | GP25 Push-Pull | `2.0 GSa/s`, `20M BWL`, **`B1: RS232`** | `uart`: `[0x55, 0x41, 0x00, 0xFF]`, `0` framing/parity errs | `115,200.0 Hz` (`+0.000%`) | **PASS (`0`)** · [csv](scope_captures/uart.csv) · [json](scope_captures/uart.compare.json) |
| **7** | **IrDA SIR 115200** (`3/16` pulse) | GP25 Push-Pull | `2.0 GSa/s`, `20M BWL`, `HiRes` | `sir`: `[0x41, 0x00, 0xA5, 0x00]`, `looks_like_sir=true`, `pulse=1.694 µs` (`ratio=1.040`) | `115,200.0 Hz` (`+0.000%`); `stddev = 17.4 ns` | **PASS (`0`)** · [csv](scope_captures/irda_sir.csv) · [json](scope_captures/irda_sir.compare.json) |
| **8a** | **CAN 2.0B Std** (`can_golden.json` Vec 0) | GP25 Push-Pull | `4.0 GSa/s`, `20M BWL`, **`B1: CAN`** | `can`: `id=0x123`, `dlc=2`, `[0x55, 0xAA]`, `crc=0x1095` (`valid`), `1` stuff bit | `502,008 Hz` (`+0.116%` vs. `501,429 Hz`) | **PASS (`0`)** · [csv](scope_captures/can.csv) · [json](scope_captures/can.compare.json) |
| **8b** | **CAN 2.0B Std** (`can_golden.json` Vec 1, initial run) | GP25 Push-Pull | `4.0 GSa/s`, `20M BWL` | `can`: `id=0x7FF`, `dlc=2`, `[0xFF, 0xFF]`, `crc=0x3F90` (`valid`), `7` stuff bits | `501,882 Hz` (`+0.090%` vs. `501,429 Hz`) | **PASS (`0`)** |
| **9** | **SPI Mode 0** (`spi_golden.json` Vec 0) | GP25/GP26 Push-Pull | `2.0 GSa/s`, `20M BWL`, `HiRes`, **`B1: SPI`** | `spi`: `24` clocks, `mosi=[0x03, 0x00, 0x1A]` | `1,002,856 Hz` (`-0.000%` vs. `1,002,857 Hz`) | **PASS (`0`)** · [csv](scope_captures/spi_mode0.csv) · [json](scope_captures/spi_mode0.compare.json) |
| **10** | **Arm SWD Host TX** (`demo_swd_hardware.py`) | GP25 PP / GP26 BiDi | `2.0 GSa/s`, `20M BWL`, `HiRes` | Host request `0xA5` (`DPIDR` read, `13` clocks) verified via LSB-first SPI decode; target detached (`NO_ACK`) | `489,586 Hz` SWCLK (`-2.36%`, within `±5%` host-TX check) | **PASS (`0`, host TX)** · [csv](scope_captures/swd_tx.csv) · [json](scope_captures/swd_tx.compare.json) |
| **11** | **I²C Fast-Mode `400 kHz` EEPROM** (`i2c_eeprom.hex`) | GP25/GP26 Push-Pull | `2.0 GSa/s`, `20M BWL`, `HiRes`, **`B1: I2C`** | `i2c`: `addr=0x50 write`, `data=[0x00, 0x10, 0xDE, 0xAD, 0xBE, 0xEF]`, `STOP` seen | `397,957 Hz` (`-0.001%` vs. `397,959 Hz`) | **PASS (`0`)** · [csv](scope_captures/i2c_400khz.csv) · [json](scope_captures/i2c_400khz.compare.json) |
| **12** | **USB 1.1 Low-Speed** (`usb_ls.hex`, `DATA0` 3-word chained) | GP25 `D-` / GP26 `D+` EOP | `2.0 GSa/s`, `20M BWL` | `flux`: `35/35` falling-edge NRZI intervals match `98`-bit 6-ones-stuffed `DATA0` + `2`-bit SE0 + `1`-bit J | `1.500 Mbit/s`; max err `16.72 ns`, RMS `7.93 ns` | **PASS (`0`)** · [csv](scope_captures/usb_ls.csv) · [json](scope_captures/usb_ls.compare.json) |
| **13** | **USB 1.1/2.0 Full-Speed** (`usb_fs.hex`, `DATA0` 3-word chained) | GP26 `D+` / GP25 `D-` EOP | `2.0 GSa/s`, `250M BWL`, `2 V/div` | `flux`: `34/34` post-start falling-edge NRZI intervals match `98`-bit 6-ones-stuffed `DATA0` + SE0 + J | `12.536 Mbit/s`; max err `0.64 ns`, RMS `0.24 ns` | **PASS (`0`)** · [csv](scope_captures/usb_fs.csv) · [json](scope_captures/usb_fs.compare.json) |
| **14** | **10BASE-T Ethernet** (`eth_10baset.hex` + `line_mod_en`) | GP25 `TD+` Push-Pull | `4.0 GSa/s`, `250M BWL` | `flux`: `78/78` IEEE 802.3 Clause 14 Manchester clock-cycle intervals match `128` bits (`0x55555555`, `0xD5555555`, `0x55AAF00F`, `0xCAFEBABE`) + `TP_IDL` + NLP | `10.029 Mbit/s` (`+0.29%`); max err `0.32 ns`, RMS `0.12 ns` | **PASS (`0`)** · [csv](scope_captures/eth_10baset.csv) · [json](scope_captures/eth_10baset.compare.json) |
| **15** | **PS/2 Keyboard** (`Make/Break 'A'`) | GP25 CLK / GP26 DATA, PP | `125 MSa/s`, `20M BWL`, `HiRes` | `ps2`: `3/3` frames `[0x1C, 0xF0, 0x1C]`, `parity_ok=true`, `framing_ok=true`, `0` integrity failures | `12,535.1 Hz` (`-0.005%` vs. `12,535.7 Hz`) | **PASS (`0`, device-clock TX)** · [csv](scope_captures/ps2.csv) · [json](scope_captures/ps2.compare.json) |
| **16** | **20 ns Hardware Glitcher** (`sbb05_glitch_gen.sv`) | GP25 Push-Pull | `4.0 GSa/s`, `250M BWL`, CH1 HW meas | Single-cycle (`CSR_GLITCH_WIDTH = 1`) pulse at `50.143 MHz` (`19.943 ns` nominal) | `+Width = 20.20 ns` (`+0.26 ns`), `Rise = 2.20 ns`, `Fall = 2.00 ns`, `Vmax = 3.97 V`, `Vmin = -0.69 V` | **PASS (`0`)** · [csv](scope_captures/glitch_20ns.csv) · [json](scope_captures/glitch_20ns.compare.json) |

---

## 3. Per-Protocol Results & Oscilloscope Captures

### 3.1 SAE J2716 SENT (`sent_frame.hex`)

- **Program & Timing:** Committed `191`-word [`compiler/proto-asm/examples/sent_frame.hex`](../../compiler/proto-asm/examples/sent_frame.hex) paced by fractional-N Timer 0 (`T0 = 150, F = 110` $\Rightarrow 3.00003\text{ µs/tick}$ at `50.143 MHz`).
- **Observed Intervals:** Sync = `168.001 µs` (`56.000` ticks), followed by monotonically widening nibble periods `[35.998, 39.009, 42.000, 44.992, 48.003, 50.995, 54.006, 60.009] µs` $\Rightarrow$ Status `0`, Data `[1, 2, 3, 4, 5, 6]` (`Ch1 = 0x123`, `Ch2 = 0x456`), CRC-4 `0x8` (SAE J2716 legacy poly `0x1D`, seed `5`).
- **Timing Accuracy:** Calibrated tick = `3.000018 µs` (`-0.001%`), worst nibble quantization residual = `0.0029 ticks` (`8.77 ns`), jitter `17.0 ns` pp / `5.7 ns` RMS.

![SAE J2716 SENT oscilloscope capture](scope_captures/sent.png)

*Artifacts:* [`sent.png`](scope_captures/sent.png) · [`sent.csv`](scope_captures/sent.csv) · [`sent.compare.json`](scope_captures/sent.compare.json) (`PASS`, `rc=0`)

---

### 3.2 Dallas / Maxim 1-Wire (`onewire_master.hex`)

- **Program & Timing:** Committed `74`-word [`compiler/proto-asm/examples/onewire_master.hex`](../../compiler/proto-asm/examples/onewire_master.hex) paced at `T0 = 1003` (`20.003 µs/tick` at `50.143 MHz`).
- **Observed Frame:** `480.07 µs` standard-speed Reset pulse (`24` ticks low), `300.0 µs` master presence wait (`presence_detected = false` on empty bus), followed by LSB-first `0x33` (`READ_ROM`: `1, 1, 0, 0, 1, 1, 0, 0` as `20 µs` / `60 µs` low slots on a `120.0 µs` slot grid) and trailing read-ROM master clock slots.

![1-Wire oscilloscope capture](scope_captures/onewire.png)

*Artifacts:* [`onewire.png`](scope_captures/onewire.png) · [`onewire.csv`](scope_captures/onewire.csv) · [`onewire.compare.json`](scope_captures/onewire.compare.json) (`PASS`, `rc=0`)

---

### 3.3 ANSI E1.11 DMX512-A (8-Channel RGBW Universe)

- **Configuration & Timing:** `SBB-01` `tx_auto_fifo_chain` (`CSR_TX_SHIFTER_CTRL = 0xC1`, `4 × 32`-bit preloaded words = `128` bits zero-gap burst) at fractional-N `250.001 kbaud` (`T0 = 200, F = 146` at `50.143 MHz`).
- **Observed Frame:** `92.00 µs` BREAK (`23` bits, ANSI E1.11 TX spec minimum `92 µs`), `12.01 µs` MAB (`3` bits, TX spec minimum `12 µs`), Slot 0 Start Code `0x00`, and 8 channel slots `[255, 128, 0, 64, 192, 255, 0, 128]` in 8N2 framing with `0` framing errors.
- **Boundary Note:** An earlier capture using `demo_dmx512_hardware.py`'s `22`-bit BREAK (`88 µs` nominal) measured `87.988 µs` (`12 ns` shy of the `88.0 µs` receiver floor due to probe edge threshold skew), whereas `23` bits (`92.00 µs`) + `3` bits MAB (`12.01 µs`) clears both ANSI E1.11 Table 6 transmitter and receiver limits cleanly.

![DMX512-A oscilloscope capture](scope_captures/dmx512.png)

*Artifacts:* [`dmx512.png`](scope_captures/dmx512.png) · [`dmx512.csv`](scope_captures/dmx512.csv) · [`dmx512.compare.json`](scope_captures/dmx512.compare.json) (`PASS`, `rc=0`)

---

### 3.4 LIN 2.2A (`ID = 0x23`)

- **Configuration & Timing:** `SBB-01` `tx_auto_fifo_chain` (`0xC1`, `3 × 32`-bit words) at `19,200 baud` (`T0 = 2611, F = 155` at `50.143 MHz`).
- **Observed Frame:** Native blind `rigold` `lin` decode recovered `19,207.13 Hz` (`+0.037%`), `13.00`-bit Synch Break, Sync `0x55` (`sync_ok = true`), Protected ID `0xA3` (`ID = 0x23`, `parity_ok = true`), data `[0x11, 0x22, 0x33, 0x44]`, and Enhanced Checksum `0xB1` (`integrity_failures = 0`). The MHO954 built-in `:BUS1 LIN` decoder independently overlays `Break:0000 | SYNC:55 | ID:23 | Data:11 | Data:22 | Data:33 | Data:44 | Data:B1` on screen.

![LIN 2.2A oscilloscope capture](scope_captures/lin.png)

*Artifacts:* [`lin.png`](scope_captures/lin.png) · [`lin.csv`](scope_captures/lin.csv) · [`lin.compare.json`](scope_captures/lin.compare.json) (`PASS`, `rc=0`)

---

### 3.5 SMBus 2.0 + PEC (`0x5A` Write Byte)

- **Configuration & Timing:** `117`-word microcode from [`scripts/demo_smbus_hardware.py`](../../scripts/demo_smbus_hardware.py) (`CH1 = SCL` on GP25, `CH2 = SDA` on GP26, `T0 = 167` $\Rightarrow 100.085\text{ kHz}$ SCL at `50.143 MHz`, push-pull `OE_SRC = 4`; see [§4.1](#41-open-drain-electrical-behavior-on-gp25--gp26)).
- **Observed Frame:** Native `rigold` `i2c` decode recovered `100,084.79 Hz` (`-0.001%` vs. `100,085.54 Hz`), START, address `0x5A write` (`0xB4`), bytes `[0x21, 0x5A, 0x7B]`, and STOP (`complete = true`). `compare.py --protocol smbus` confirmed SMBus CRC-8 PEC residue = `0x00` over `[0xB4, 0x21, 0x5A, 0x7B]`, and MHO954 `:BUS1 I2C` independently overlays `Addr:5A [W] Data:21 Data:5A Data:7B`.

![SMBus 2.0 + PEC oscilloscope capture](scope_captures/smbus.png)

*Artifacts:* [`smbus.png`](scope_captures/smbus.png) · [`smbus.csv`](scope_captures/smbus.csv) · [`smbus.compare.json`](scope_captures/smbus.compare.json) (`PASS`, `rc=0`)

---

### 3.6 UART 115200 8N1 (`uart_golden.json`)

- **Configuration & Timing:** `SBB-01` `10`-bit 8N1 frames (`T0 = 435, F = 69` $\Rightarrow 115,200.2\text{ baud}$ at `50.143 MHz`), preloaded 4-byte burst `[0x55, 0x41, 0x00, 0xFF]`.
- **Observed Frame:** All 4 bytes decoded with `0` framing or parity errors (`115,200.0 Hz`, `+0.000%`), matching [`tests/golden_vectors/uart_golden.json`](../../tests/golden_vectors/uart_golden.json); MHO954 `:BUS1 RS232-TX` independently overlays `Data:55 Data:41 Data:00 Data:FF`.

![UART 115200 8N1 oscilloscope capture](scope_captures/uart.png)

*Artifacts:* [`uart.png`](scope_captures/uart.png) · [`uart.csv`](scope_captures/uart.csv) · [`uart.compare.json`](scope_captures/uart.compare.json) (`PASS`, `rc=0`)

---

### 3.7 IrDA SIR 115200 (`3/16`-Bit Active-Low Pulse)

- **Configuration & Timing:** `SBB-02` line coder in IrDA SIR mode (`CSR_LINE_MOD_CONFIG = 0x07`, `OUT_SRC = 2`, prescaler `/2`, `T0 = 217, F = 162, sample_pt = 175` via [`scripts/demo_irda_hardware.py`](../../scripts/demo_irda_hardware.py)), transmitting `[0x41, 0x00, 0xA5, 0x00]`.
- **Observed Frame:** Native `rigold` `sir` decode recovered all `4/4` bytes `[0x41, 0x00, 0xA5, 0x00]` with `0` integrity failures, `looks_like_sir = true`, mean pulse width `1.6935 µs` (`stddev = 17.4 ns`, `pulse_ratio = 1.040` vs. nominal `3/16 = 1.628 µs`), at `115,200.0 baud`.

![IrDA SIR 115200 oscilloscope capture](scope_captures/irda_sir.png)

*Artifacts:* [`irda_sir.png`](scope_captures/irda_sir.png) · [`irda_sir.csv`](scope_captures/irda_sir.csv) · [`irda_sir.compare.json`](scope_captures/irda_sir.compare.json) (`PASS`, `rc=0`)

---

### 3.8 CAN 2.0B (`can_golden.json` Vectors 0 & 1)

- **Configuration & Timing:** `SBB-01` MSB-first `tx_auto_fifo_chain` (`0xC5`, `T0 = 100` $\Rightarrow 501.429\text{ kbit/s}$ at `50.143 MHz`), emitting ISO 11898-1 wire sequences directly from [`tests/golden_vectors/can_golden.json`](../../tests/golden_vectors/can_golden.json):
  - **Vector 0 (`can.png`):** `ID = 0x123`, `DLC = 2`, `[0x55, 0xAA]`, `CRC-15 = 0x1095` (`crc_valid = true`), `stuff_bits_removed = 1`, `bitrate = 502,008 Hz` (`+0.116%`). MHO954 `:BUS1 CAN` independently overlays `ID:123 | Data:55 | Data:AA | CRC:1095 | END`.
  - **Vector 1 (initial verification pass):** `ID = 0x7FF`, `DLC = 2`, `[0xFF, 0xFF]`, `CRC-15 = 0x3F90` (`crc_valid = true`), `stuff_bits_removed = 7` (maximum consecutive-1s bit-stuffing stress test), `bitrate = 501,882 Hz` (`+0.090%`).

![CAN 2.0B Vector 0 oscilloscope capture](scope_captures/can.png)

*Artifacts:* [`can.png`](scope_captures/can.png) · [`can.csv`](scope_captures/can.csv) · [`can.compare.json`](scope_captures/can.compare.json) (`PASS`, `rc=0`)

---

### 3.9 SPI Mode 0 (`spi_golden.json` Vector 0)

- **Configuration & Timing:** `CH1` (`SPI_CLK`, `OUT_SRC = 5`) on GP25 (CH1) and `CH0` (`TX_SHIFT`, `OUT_SRC = 1`) on GP26 (CH2), `CSR_IO_SPI_MODE = 0x00` (`CPOL = 0, CPHA = 0`), `T0 = 50, sample_pt = 25` (`1.002857 MHz`, 50% duty), `24`-bit frame `[0x03, 0x00, 0x1A]`.
- **Observed Frame:** Native `rigold` `spi` decode recovered `24` clock cycles at `1,002,855.96 Hz` (`-0.000%`) and exact `mosi = [0x03, 0x00, 0x1A]` matching [`tests/golden_vectors/spi_golden.json`](../../tests/golden_vectors/spi_golden.json) Vector 0; MHO954 `:BUS1 SPI-MOSI` independently overlays `Data:03 | Data:00 | Data:1A`.

![SPI Mode 0 oscilloscope capture](scope_captures/spi_mode0.png)

*Artifacts:* [`spi_mode0.png`](scope_captures/spi_mode0.png) · [`spi_mode0.csv`](scope_captures/spi_mode0.csv) · [`spi_mode0.compare.json`](scope_captures/spi_mode0.compare.json) (`PASS`, `rc=0`)

---

### 3.10 Arm SWD Host TX (Target Detached)

- **Configuration & Timing:** [`scripts/demo_swd_hardware.py`](../../scripts/demo_swd_hardware.py) (`reload_t = 100, sample_pt = 50` $\Rightarrow 501.4\text{ kHz}$ SWCLK on GP25/CH1, bidirectional `SWDIO` on GP26/CH2). Wakeup preamble ran first; scope armed on `SWCLK` rising edge for the `0xA5` `DPIDR` read packet.
- **Observed Frame:** Clean `3.3 V` host request `0xA5` (`LSB-first: 10100101` — Start `1`, APnDP `0`, RnW `1`, A[2:3] `00`, Parity `1`, Stop `0`, Park `1`) over the first 8 clocks (`compare.py --protocol spi --expected-hex A5`, `rc=0`), followed by host tri-state for turnaround and 3 ACK clocks (`13` clocks total). The Metro RP2350 was not powered/responding on the cable (`ACK = 3'b111` `NO_ACK`), and the screenshot clearly captures the RC discharge of the Tang Nano's onboard `R46 = 5.1 kΩ` pull-down on GP26 during the tri-state turnaround window. For full live RP2350 `DPIDR = 0x4C013477` / `CTRL/STAT` `1,000`-read bursts up to `8.36 MHz`, see [`SWD-RP2350-BRINGUP.md`](SWD-RP2350-BRINGUP.md).

![Arm SWD Host TX oscilloscope capture](scope_captures/swd_tx.png)

*Artifacts:* [`swd_tx.png`](scope_captures/swd_tx.png) · [`swd_tx.csv`](scope_captures/swd_tx.csv) · [`swd_tx.compare.json`](scope_captures/swd_tx.compare.json) (`PASS`, `rc=0`, host-TX-only)

---

### 3.11 I²C Fast-Mode `400 kHz` EEPROM (`i2c_eeprom.hex`)

- **Program & Timing:** Committed straight-line [`compiler/proto-asm/examples/i2c_eeprom.hex`](../../compiler/proto-asm/examples/i2c_eeprom.hex) (`CH1 = SCL` on GP25, `CH2 = SDA` on GP26, push-pull `OE_SRC = 4`), `T0 = 42` (`50.143 MHz / (42 × 3) = 397.959 kHz`).
- **Observed Frame:** Native `rigold` `i2c` decode recovered `397,957.15 Hz` (`-0.001%`), START, address `0x50 write` (`0xA0`), 16-bit EEPROM word address `0x0010`, payload `[0xDE, 0xAD, 0xBE, 0xEF]`, and STOP (`complete = true`), passing `compare.py --protocol i2c --golden tests/golden_vectors/i2c_golden.json` (`rc=0`). MHO954 `:BUS1 I2C` independently overlays `Addr:50 | Data:00 | Data:10 | Data:DE | Data:AD | Data:BE | Data:EF`.

![I2C Fast-Mode 400 kHz EEPROM oscilloscope capture](scope_captures/i2c_400khz.png)

*Artifacts:* [`i2c_400khz.png`](scope_captures/i2c_400khz.png) · [`i2c_400khz.csv`](scope_captures/i2c_400khz.csv) · [`i2c_400khz.compare.json`](scope_captures/i2c_400khz.compare.json) (`PASS`, `rc=0`)

---

### 3.12 USB 1.1 Low-Speed (`usb_ls.hex`, `1.500 Mbit/s`)

- **Program & Timing:** [`compiler/proto-asm/examples/usb_ls.hex`](../../compiler/proto-asm/examples/usb_ls.hex) paced at fractional-N `1,500,124 bit/s` (`T0 = 33, F = 109` at `50.143 MHz`; `PC 22` `rx_packet` branch patched to `NOP` in SRAM because GP25 has no external `1.5 kΩ` USB pull-up, and EOP timer reload adjusted to `32/33` for `50.143 MHz`). Preloaded the 3-word chained `DATA0` packet from [`tb_usb_ls.sv`](../../sim/regress/tb_usb_ls.sv#L333-L335): `0x0680_C380`, `0x00FF_0100` (`0xFF` forces hardware 6-ones bit stuffing in `SBB-02`), `0x947E_0008` (`CRC-16 = 0x947E`).
- **Observed Frame:** All **`35/35`** falling-edge intervals on `CH1 (D-)` matched the exact `98`-bit 6-ones-stuffed NRZI + `2`-bit SE0 + `1`-bit J reference waveform with **`max_err = 16.72 ns`** (`RMS = 7.93 ns`, `0.025` bit periods). `CH2 (D+)` remains `0 V` through SE0/J (the complementary `D+` data leg is generated by external inverter `U12` on the `tt-proto-wing`, not inside the chip).

![USB 1.1 Low-Speed oscilloscope capture](scope_captures/usb_ls.png)

*Artifacts:* [`usb_ls.png`](scope_captures/usb_ls.png) · [`usb_ls.csv`](scope_captures/usb_ls.csv) · [`usb_ls.compare.json`](scope_captures/usb_ls.compare.json) (`PASS`, `rc=0`)

---

### 3.13 USB 1.1 / 2.0 Full-Speed (`usb_fs.hex`, `12.536 Mbit/s`)

- **Program & Timing:** [`compiler/proto-asm/examples/usb_fs.hex`](../../compiler/proto-asm/examples/usb_fs.hex) at `T0 = 4` clocks/bit (`50.142857 MHz ÷ 4 = 12.5357 Mbit/s`, `79.772 ns/bit`, `+4.46%` vs. `48 MHz ÷ 4 = 12.000 Mbit/s`; `PC 22` patched to `NOP` due to GP26's onboard `R46 = 5.1 kΩ` pull-down), transmitting the same 3-word chained `DATA0` packet (`0x0680_C380, 0x00FF_0100, 0x947E_0008`) on `CH2 (D+)` with `:CHANx:BWL 250M` and `2.00 V/div` headroom at `2.0 GSa/s`.
- **Observed Frame:** All **`34/34`** post-start falling-edge intervals matched the exact `98`-bit 6-ones-stuffed NRZI + `2`-bit SE0 + `1`-bit J reference sequence with **`max_err = 0.64 ns`** (`RMS = 0.24 ns`), followed by the visible `R46 = 5.1 kΩ` RC discharge on `D+` after EOP release at `t = 8.0 µs`. Shortening the probe ground lead and applying `250 MHz` BWL reduced the `D+` overshoot peak from `~4.3 V` to `~3.8 V`; the remaining `~0.5 V` edge overshoot is a passive probe inductance artifact on fast `~2 ns` FPGA edges, not DUT overdrive (see [§4.2](#42-probe-overshoot-shortened-ground-leads--bandwidth-limiting)).

![USB Full-Speed oscilloscope capture](scope_captures/usb_fs.png)

*Artifacts:* [`usb_fs.png`](scope_captures/usb_fs.png) · [`usb_fs.csv`](scope_captures/usb_fs.csv) · [`usb_fs.compare.json`](scope_captures/usb_fs.compare.json) (`PASS`, `rc=0`)

---

### 3.14 10BASE-T Ethernet (`eth_10baset.hex`, `10.029 Mbit/s` Manchester TX)

- **Program & Timing:** [`compiler/proto-asm/examples/eth_10baset.hex`](../../compiler/proto-asm/examples/eth_10baset.hex) on `GP25 (TD+, CH1)` at `T0 = 5, sample_pt = 2` (`99.715 ns/bit = 10.029 Mbit/s`, `+0.29%` vs. `10.000 Mbit/s`, `:CHAN1:BWL 250M`, `4.0 GSa/s`, measurement sidebar cleared via `:MEAS:CLE`). SRAM patches applied for Tang Nano: RD carrier-sense pin moved from floating `uio[2]` to grounded `uio[1]` (`0x99`/`0xA9`), NLP width set to `5` cycles (`99.7 ns`), and `line_mod_en` (`bit 43`) set on `shift_load` (`bit 46`, PCs `31` and `38`; see [§4.5](#45-latent-line_mod_en-bug-caught-in-eth_10basetpasm)).
- **Observed Frame:** Transmitted `4 × 32`-bit words (`0x5555_5555`, `0xD555_5555` Preamble+SFD, `0x55AA_F00F`, `0xCAFE_BABE`). All **`78/78`** falling-edge intervals matched the exact 128-bit IEEE 802.3 Clause 14 Manchester clock-cycle waveform (`unit = 19.943 ns`, **`max_err = 0.32 ns`**, `RMS = 0.12 ns`, exact `2/3`-clock `40/60 ns` half-bit asymmetry from `T0 = 5, sample_pt = 2`), followed by glitchless `TP_IDL` (`~440 ns` high), `22.5 µs` IFG, and periodic `100 ns` Normal Link Pulses spaced at exact `12,763.5 ns`.

![10BASE-T Ethernet Manchester oscilloscope capture](scope_captures/eth_10baset.png)

*Artifacts:* [`eth_10baset.png`](scope_captures/eth_10baset.png) · [`eth_10baset.csv`](scope_captures/eth_10baset.csv) · [`eth_10baset.compare.json`](scope_captures/eth_10baset.compare.json) (`PASS`, `rc=0`)

---

### 3.15 PS/2 Keyboard (`12.535 kHz` Make/Break `'A'`)

- **Configuration & Timing:** `SBB-01` `11`-bit LSB-first frames (`Start=0`, `8` data bits, odd parity, `Stop=1`) clocked by `SBB-04` `SPI_CLK` Mode 2 (`CPOL = 1` idle high, `CPHA = 0` falling-edge sample) on `GP25 (CLK, CH1)` and `GP26 (DATA, CH2)` with `CSR_PRESCALER_DIV = 5` (`/32`), `T0 = 125, sample_pt = 62` (`12,535.7 Hz`, `50%` duty) and a `3`-clock (`240 µs`) inter-byte idle pause (`3 × NEXT_WAIT_COND` on `COND_TIMER0_ZERO`). *(Note: because no external PS/2 keyboard was attached to drive `CLK`, the FPGA emulated the device-clocked TX stream rather than a host-inhibit handshake.)*
- **Observed Frame:** Native `rigold` `ps2 --clk 1 --data 2 --port keyboard` decode recovered all **`3/3`** frames: `0x1C` (Make `'A'`), `0xF0` (Break prefix), `0x1C` (`'A'`), each `11` bits with `parity_ok = true`, `framing_ok = true`, `integrity_failures = 0`, and `clock_hz = 12,535.10 Hz` (`-0.005%`). Shortening and separating the probe leads eliminated the `-0.48 V` capacitive crosstalk spikes previously seen on `CH2 (DATA)` at `CH1 (CLK)` edges.

![PS/2 keyboard oscilloscope capture](scope_captures/ps2.png)

*Artifacts:* [`ps2.png`](scope_captures/ps2.png) · [`ps2.csv`](scope_captures/ps2.csv) · [`ps2.compare.json`](scope_captures/ps2.compare.json) (`PASS`, `rc=0`, device-clock TX)

---

### 3.16 `20 ns` Single-Cycle Fault-Injection Glitcher (`sbb05_glitch_gen.sv`)

- **Configuration & Timing:** `CSR_GLITCH_WIDTH (0x40) = 1` (`1` clock cycle at `50.142857 MHz = 19.943 ns`), `CSR_GLITCH_TRIGGER (0x41) = 0x82` (`timer0_zero` trigger), `CSR_CH0_OUT_SRC (0x30) = 4` (`GLITCH`), `GP25 (CH1)` at `4.0 GSa/s` (`250 ps/pt`, `20 ns/div`, `:CHAN1:BWL 250M`, shortened ground lead).
- **Observed Pulse (Recapture vs. Initial Pass):**
  - **Initial pass (long ground lead, `BWL OFF`):** `+Width(C1) = 18.400 ns`, `RiseTime = 5.600 ns`, `FallTime = 10.200 ns`, overshoot `+4.51 V` / undershoot `-1.23 V`.
  - **Recapture pass (shortened ground lead, `250 MHz` BWL, shown below):** **`+Width(C1) = 20.200 ns`** (`+0.257 ns` vs. `19.943 ns` theoretical single clock cycle, `compare.py --protocol pulse` `rc=0`), **`RiseTime(C1) = 2.2000 ns`**, **`FallTime(C1) = 2.0000 ns`**, **`Vmax(C1) = 3.9669 V`**, **`Vmin(C1) = -690.66 mV`**. The remaining `+0.67 V / -0.69 V` ringing on the `2.0 ns` edges is residual passive probe ground inductance at `250 MHz` bandwidth, not DUT rail excursion.

![20 ns single-cycle glitch pulse oscilloscope capture](scope_captures/glitch_20ns.png)

*Artifacts:* [`glitch_20ns.png`](scope_captures/glitch_20ns.png) · [`glitch_20ns.csv`](scope_captures/glitch_20ns.csv) · [`glitch_20ns.compare.json`](scope_captures/glitch_20ns.compare.json) (`PASS`, `rc=0`)

---

## 4. Electrical, Timing & Tooling Findings

### 4.1 Open-Drain Electrical Behavior on GP25 / GP26

- **GP26 (`ext_uio[1]`):** The Tang Nano 20K carries an onboard `R46 = 5.1 kΩ` HDMI HPD pull-down resistor on Pin 26 (previously characterized in [`SWD-RP2350-BRINGUP.md`](SWD-RP2350-BRINGUP.md#23-asymmetric-pull-readings-and-finding-the-swapped-cable)). With `OE_SRC = 3` (open-drain), GP26 cannot pull itself high without an external pull-up resistor stronger than `5.1 kΩ` (or moving `SDA` to another `ext_uio` pin).
- **GP25 (`ext_uio[0]`):** Under open-drain (`OE_SRC = 3`) with no external pull-up beyond onboard `R40 = 27 kΩ`, GP25 idled at `0.90 V` (clamped by the attached unpowered cable/load).
- Consequently, all single-wire and 2-wire captures in this report were driven in push-pull (`OE_SRC = 4`), producing clean `3.24–3.31 V` logic levels. True open-drain multi-master bus testing should be performed with external `2.2–4.7 kΩ` pull-ups on pins free of onboard pull-downs (or on the `tt-proto-wing` once fabricated).

### 4.2 Probe Overshoot, Shortened Ground Leads & Bandwidth Limiting

- **Initial Pass (Long Ground Clips, `BWL OFF`):** Passive probe ground-lead inductance produced `-1.23 V` to `+4.51 V` ringing on `glitch_20ns`, `~4.3 V` peaks on `usb_fs`, and `-0.48 V` capacitive crosstalk spikes on `ps2` `CH2 (DATA)` at every `CH1 (CLK)` edge; on sparse bursts it also widened amplitude histograms enough to trip `rigol-dsp`'s `bimodal` logic-line check.
- **Recapture Pass (Shortened & Separated Leads, `20M`/`250M` BWL + `HiRes`):**
  - Shortening and routing the probe ground leads apart completely eliminated the `-0.48 V` crosstalk on `ps2.png`, dropped `usb_fs.png` peak overshoot from `~4.3 V` to `~3.8 V`, and tightened `glitch_20ns.png` from `+Width = 18.40 ns` (`Rise 5.6 ns`, `Fall 10.2 ns`, `+4.51 V / -1.23 V`) to **`+Width = 20.20 ns` (`Rise 2.20 ns`, `Fall 2.00 ns`, `+3.97 V / -0.69 V`)**.
  - On fast-edge `250 MHz` captures (`usb_fs`, `eth_10baset`, `glitch_20ns`), the remaining `+0.5–0.7 V` / `-0.6–0.7 V` edge ringing is a passive probe inductance artifact on `~2 ns` FPGA edges, not the DUT exceeding `0–3.3 V`.
  - On slower protocols (`<= 1.5 Mbit/s`), `:CHANx:BWL 20M` (paired with `:ACQ:TYPE HRES` on `irda_sir`, `spi_mode0`, `swd_tx`, `i2c_400khz`, and `ps2`) delivered dead-flat `0.00–3.30 V` logic rails with `bimodal = true` across every capture.
  - **MHO954 SCPI Note (`:BUS1` & `"Remote Cmd Error"`):** On the MHO954 firmware (`00.01.00`), turning `:BUS1:DISP ON` resets bus thresholds to `5 × SCAL - OFFS`, so `:BUS1:THR 1.65,<type>` must be issued *after* `:BUS1:DISP ON` (and `:BUS1:POS` requires an integer pixel offset, not a float). Sending invalid SCPI syntax triggers a ~3 s Android `"Remote Cmd Error"` toast; the recapture harness drains and verifies `:SYST:ERR:NEXT? == 0,"No error"` before capturing so all 16 screenshots are free of error toasts.

### 4.3 Legacy Demo Script Dividers (`27 MHz` vs. `50.143 MHz`)

- The five existing industrial demo scripts (`scripts/demo_{lin,dmx512,onewire,sent,smbus}_hardware.py`) hardcode `27 MHz` timer dividers and emit frames `1.857×` fast on the `50.143 MHz` PLL bitstream, and `demo_lin_hardware.py` / `demo_dmx512_hardware.py` insert USB-SPI `time.sleep()` pauses between words.
- Driving the exact same frozen Gate `G1` RTL with `50.143 MHz` fractional-N dividers and preloaded TX FIFO words (or committed `.hex` programs) achieves sub-`0.1%` rate accuracy and `< 10 ns` timing error across all protocols.

### 4.4 Bugs Discovered & Fixed in the Companion `rigol` DSP Stack

Testing `~/Development/rigol` against real Tang Nano 20K waveforms caught three real bugs that synthetic self-consistent unit tests had missed, and motivated adding two new native decoders (all tested and deployed to the MHO954):

1. **`crates/rigol-dsp/src/can.rs` (Fixed):** `decode_can` inverted ISO 11898-1 dominant/recessive polarity (`!level` when `invert=false`, mirrored in its test generators), sampled on a fixed unsynchronized grid from sample `0`, and destuffed across the unstuffed CRC delimiter/ACK/EOF fields. Fixed to ISO 11898-1 polarity with SOF edge synchronization + CAN-style resync and streaming destuffing stopping at the CRC delimiter.
2. **`crates/rigol-dsp/src/onewire.rs` (Fixed):** After a Reset pulse, `decode_onewire` treated *any* subsequent low pulse as a slave presence pulse (swallowing Bit 0 of `0x33` on a master-only bus), and `480.0 * 1e-6 * 1e6` fell 1 ULP below `480.0` in IEEE-754 `f64`, misclassifying exact `480 µs` resets as Overdrive. Fixed with post-reset gap (`<= 120 µs * scale`) and duration (`>= 40 µs * scale`) presence checks and `RESET_LOW_MIN_US = 450 µs`.
3. **New Native Decoders (`sent.rs`, `dmx512.rs`):** Added SAE J2716 SENT and ANSI E1.11 DMX512-A decoders across `rigol-dsp`, `rigol-grpc`, `rigold`, and `rigol-cli`, and verified both live against the Tang Nano 20K.
4. **SMBus WASM Codec Note (`codecs/smbus`, documented only):** `rigold`'s `run-module` passes only I2C `transfer.data` without the `addr<<1|rw` byte, so `codecs/smbus` omits the address byte when computing PEC. Full SMBus 2.0 PEC verification (`CRC-8` over `[addr<<1|rw, cmd, data, pec]`) is performed cleanly via `rigol gateway decode i2c` + `sim/scope/compare.py --protocol smbus`.

### 4.5 Latent `line_mod_en` Bug Caught in `eth_10baset.pasm`

- While verifying `eth_10baset.hex` on the MHO954, the initial capture showed NRZ bit runs (`400 ns` flat plateaus on `0xF00F`) rather than IEEE 802.3 Clause 14 Manchester transitions.
- Root cause: [`rtl/sbb02_line/sbb02_line_coder.sv#L74-L76`](../../rtl/sbb02_line/sbb02_line_coder.sv#L74-L76) latches `ucode_line_mod_en` (`bit 43`) on `ucode_shift_load` (`bit 46`), whereas [`compiler/proto-asm/examples/eth_10baset.pasm#L95`](../../compiler/proto-asm/examples/eth_10baset.pasm#L95) executes `shift_load, tx_pop` without `line_mod_en`. Simulation [`tb_eth_10baset.sv`](../../sim/regress/tb_eth_10baset.sv#L288) did not catch this because its test payload `0x5555_5555` produces an identical `5 MHz` square wave in both NRZ and Manchester.
- Setting `line_mod_en` (`1 << 43`) on `shift_load` (`bit 46`) in SRAM immediately engaged hardware Manchester encoding on the frozen Gate `G1` silicon (`78/78` intervals exact, `max_err = 0.32 ns` in [§3.14](#314-10base-t-ethernet-eth_10basethex-10029-mbits-manchester-tx)). The `.pasm`/`.hex` source fix is left unchanged until explicitly requested so this hardware report stays strictly on frozen artifacts.

---

## 5. Automated Comparison Tool & Offline Tests

[`sim/scope/compare.py`](../../sim/scope/compare.py) validates both `rigol --json gateway decode` JSON outputs and raw capture edge lists / waveform CSVs / [`sim/scope/capture.py`](../../sim/scope/capture.py) `SCOPE <cycle> <bits>` traces against [`tests/golden_vectors/`](../../tests/golden_vectors/) and protocol framing rules (exit codes: `0` PASS, `1` FAIL, `2` input/declined error).

```bash
# Offline unit tests (positive golden fixtures pass; flipped bits / bad CRCs / shifted edges fail)
python3 sim/scope/test_compare.py
# -> Ran 14 tests in 0.007s — OK

# Re-check any saved capture sidecar (all 16 .compare.json files in scope_captures/ were produced with --json)
python3 sim/scope/compare.py --protocol sent      --decode sent.json    --sent-tick-us 3.0 --sent-status 0 --sent-ch1 0x123 --sent-ch2 0x456
python3 sim/scope/compare.py --protocol onewire   --decode onewire.json --expected-hex "33" --onewire-speed standard
python3 sim/scope/compare.py --protocol dmx512    --decode dmx512.json  --dmx-start-code 0 --expected-hex "FF 80 00 40 C0 FF 00 80" --nominal-rate 250000
python3 sim/scope/compare.py --protocol lin       --decode lin.json     --lin-id 0x23 --expected-hex "11 22 33 44" --nominal-rate 19200
python3 sim/scope/compare.py --protocol smbus     --decode i2c.json     --smbus-addr 0x5A --smbus-cmd 0x21 --expected-hex "5A" --nominal-rate 100085.54
python3 sim/scope/compare.py --protocol can       --decode can.json     --golden tests/golden_vectors/can_golden.json --vector-index 0 --nominal-rate 501428.57
python3 sim/scope/compare.py --protocol spi       --decode spi.json     --golden tests/golden_vectors/spi_golden.json --vector-index 0 --nominal-rate 1002857.14
python3 sim/scope/compare.py --protocol i2c       --decode i2c400.json  --golden tests/golden_vectors/i2c_golden.json --vector-index 0 --nominal-rate 397959.18 --rate-tol-pct 5
python3 sim/scope/compare.py --protocol ps2       --decode ps2.json     --expected-hex "1C F0 1C" --nominal-rate 12535.71 --rate-tol-pct 5
python3 sim/scope/compare.py --protocol pulse     --edges docs/hardware/scope_captures/glitch_20ns.csv --threshold-v 1.65 --nominal-width-ns 19.943 --width-tol-ns 3.0
```

---

## 6. Post-Freeze Expansion & JTAG Hardware Verification (`2026-11-22`, Append-Only)

On **2026-11-22**, the live hardware verification suite was extended on the exact same unmodified **Frozen Gate `G1`** FPGA bitstream (`fpga/build/proto_emu_tangnano20k.fs`, `50.142857 MHz` Gowin `rPLL`, `CSR_CHIP_ID_REV = 0x53`) and **Rigol MHO954** (`192.168.25.32`, `rigold` mutual-TLS gRPC gateway, `10X` RP3500A probes, CET clock synced) to cover **all 19 additional wire-driving protocols** — **#14 IEEE 1149.1 JTAG** plus **18/20 pre-registered post-freeze protocols** from [`docs/project/POST_FREEZE_CENSUS.md`](../project/POST_FREEZE_CENSUS.md) (Waves 1–3) — bringing the total live oscilloscope corpus to **`35` verified capture sets** (`35` `.png` + `35` `.csv` + `35` `.compare.json` in `scope_captures/`).

> **Target-Only Scope Boundary (`#29 spi_target`, `#30 i2c_target`):** The remaining two census protocols (`spi_target.hex` and `i2c_target.hex`) are pure bus-responder targets that stay Hi-Z until driven by an external SPI/I²C master on GP26–GP28. Rather than synthesizing artificial captures without an external master wired, both remain verified bit-exact on RTL (`sim/regress/tb_{spi,i2c}_target.sv`) and hardened `8x4` post-P&R `GATES=yes` (`tinytapeout/test/test.py`).

### 6.1 2026-11-22 Baseline Repeatability & Committed `eth_10baset.hex` Re-Verification

Before and after the 19 new captures, representative baseline tests were repeated live on the same bench, including **re-verifying committed [`eth_10baset.hex`](../../compiler/proto-asm/examples/eth_10baset.hex)** now that `line_mod_en` (`bit 43`) is committed directly in `.pasm`/`.hex` (superseding the temporary SRAM patch noted in [§4.5](#45-latent-line_mod_en-bug-caught-in-eth_10basetpasm)):

| Baseline Protocol | 2026-11-22 Live Repeat Result | Timing / Accuracy | Notes |
| :--- | :--- | :--- | :--- |
| **10BASE-T Ethernet** (`eth_10baset.hex`, committed `line_mod_en`) | `flux`: **`78/78`** exact Manchester intervals + `TP_IDL` (`4.0 GSa/s`, `1 Mpts`, `250M BWL`) | `10.029 Mbit/s`; **`max_err = 0.22 ns`**, `RMS = 0.10 ns` | **PASS** · **Zero `line_mod_en` SRAM patch** (only board-wiring `0x4B` RD `uio[2]→uio[1]` & `NLP=5`); updated [`eth_10baset.png`](scope_captures/eth_10baset.png), [csv](scope_captures/eth_10baset.csv), [json](scope_captures/eth_10baset.compare.json) |
| **UART 115200 8N1** | `uart`: `[0x55, 0x41, 0x00, 0xFF]`, `0` framing/parity errs | `115,200.0 Hz` (`+0.000%`) | **PASS** (exact repeat of Row 6) |
| **SAE J2716 SENT** (`sent_frame.hex`) | `sent`: `[1, 2, 3, 4, 5, 6]`, `crc_valid = true` | `tick = 3.0000 µs` (`+0.000%`) | **PASS** (exact repeat of Row 1) |
| **20 ns Single-Cycle Glitcher** (`sbb05_glitch_gen.sv`) | Single-cycle `CSR_GLITCH_WIDTH = 1` pulse (`250M BWL`) | **`+Width = 20.20 ns`** (`+0.26 ns` vs. `19.943 ns`) | **PASS** (exact repeat of Row 16) |

### 6.2 New Captures Summary (`#17`–`#35`, 19 Additional Protocols)

All 19 captures below ran on **Tang Nano 20K (`50.142857 MHz`) + Rigol MHO954 (`100 kpts`, `NORM` armed single-shot)** with `0` SCPI errors (`:SYST:ERR:NEXT? == 0,"No error"`). Open-drain single-wire protocols (`iso7816`, `hdmi_cec`, `dht22`) patched `OE_SRC` (`0x31`) to push-pull (`0x04`) in SRAM because Tang Nano GP25 (`ext_uio[0]`) lacks an external pull-up resistor (measured true Hi-Z resting voltage = `-0.012 V`; see [§4.1](#41-open-drain-electrical-behavior-on-gp25--gp26)).

| # | Protocol (`.hex`) | Drive Mode & Pins (`CH1=GP25`, `CH2=GP26`) | Scope Setup | Verification & Decoded Payload | Measured Rate / Timing Error | Sidecars |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **17** | **IEEE 1149.1 JTAG TAP** (`jtag.hex`) | `CH1=TCK`, `CH2=TMS`, Push-Pull | `1.0 GSa/s`, `20M`, `HiRes` | `jtag`: `5×` TLR reset, **`32`-bit `Shift-DR`**, `final_state = run_test_idle`, `43` TCK clocks | `993.85 kHz` (`-0.898%` vs. `1.003 MHz`) | **PASS** · [png](scope_captures/jtag.png) · [csv](scope_captures/jtag.csv) · [json](scope_captures/jtag.compare.json) |
| **18** | **MDIO Clause 22** (`mdio.hex`) | `CH1=MDIO` (BiDi), `CH2=MDC`, PP | `1.0 GSa/s`, `20M`, `HiRes` | `mdio`: `32b` preamble + `ST=01, OP=10` (Read), `PHY=5, REG=2`, `64` MDC clocks (PHY detached) | `993.39 kHz` (`-0.944%` vs. `1.003 MHz`) | **PASS** · [png](scope_captures/mdio.png) · [csv](scope_captures/mdio.csv) · [json](scope_captures/mdio.compare.json) |
| **19** | **HDLC / SDLC 5-Ones Stuffed** (`hdlc.hex`) | `CH1=TX`, Push-Pull | `1.0 GSa/s`, `20M`, `HiRes` | `flux`: **`15/15`** intervals match unstuffed `0x7E` flags + 5-ones-stuffed `0xA5FF_3C7E` + CRC-16-CCITT `0xD94C` | `1.003 Mbit/s`; `max_err = 19.94 ns`, `RMS = 5.17 ns` | **PASS** · [png](scope_captures/hdlc.png) · [csv](scope_captures/hdlc.csv) · [json](scope_captures/hdlc.compare.json) |
| **20** | **WS2812B / SK6812 `800 kHz`** (`ws2812b.hex`) | `CH1=DIN`, Push-Pull (0 V idle) | `1.0 GSa/s`, `20M`, `HiRes` | `flux`: **`23/23`** intervals match 24b GRB `0xAA5533` (`T0H=418.8 ns`, `T1H=837.6 ns`) + `>50 µs` LOW latch | `795.92 kHz`; **`max_err = 0.79 ns`**, `RMS = 0.53 ns` | **PASS** · [png](scope_captures/ws2812b.png) · [csv](scope_captures/ws2812b.csv) · [json](scope_captures/ws2812b.compare.json) |
| **21** | **DShot600 ESC** (`dshot600.hex`) | `CH1=ESC`, Push-Pull (0 V idle) | `2.0 GSa/s`, `20M`, `HiRes` | `flux`: **`15/15`** intervals match 16b `0x831A` (`throttle=1048, tel=1, CRC=0xA`) + `>=20 µs` dead time | `626.79 kbps` (`T0H=598.3 / T1H=1196.6 ns`); **`max_err = 0.77 ns`**, `RMS = 0.41 ns` | **PASS** · [png](scope_captures/dshot600.png) · [csv](scope_captures/dshot600.csv) · [json](scope_captures/dshot600.compare.json) |
| **22** | **MDIO Clause 45** (`mdio_c45.hex`) | `CH1=MDIO`, `CH2=MDC`, Push-Pull | `500 MSa/s`, `20M`, `HiRes` | `mdio`: **`2/2`** back-to-back frames (`128` MDC): Addr `ST=00, OP=00, PRT=3, DEV=1, 0x1234` + Write `OP=01, 0xCAFE` | `996.88 kHz` (`-0.596%` vs. `1.003 MHz`) | **PASS** · [png](scope_captures/mdio_c45.png) · [csv](scope_captures/mdio_c45.csv) · [json](scope_captures/mdio_c45.compare.json) |
| **23** | **MIL-STD-1553B** (`mil1553.hex`) | `CH1=BUS`, Push-Pull during TX | `2.0 GSa/s`, `20M`, `HiRes` | `flux`: `+1.5T/-1.5T` Command Sync (`2.61 µs`) + **`12/12`** Manchester II intervals for `0x2C61` + odd parity `1` | `1.003 Mbit/s`; **`max_err = 0.35 ns`**, `RMS = 0.24 ns` | **PASS** · [png](scope_captures/mil1553.png) · [csv](scope_captures/mil1553.csv) · [json](scope_captures/mil1553.compare.json) |
| **24** | **Philips I²S Audio** (`i2s_audio.hex`) | `CH1=SDOUT`, `CH2=BCLK`, Push-Pull | `2.0 GSa/s`, `20M`, `HiRes` | `spi` (`17`-bit words incl. 1-BCLK Philips lead): `L = 0x5A3C`, `R = 0xC3A5`, `34` BCLK cycles | `987.30 kHz` (`-1.551%` vs. `1.003 MHz`) | **PASS** · [png](scope_captures/i2s_audio.png) · [csv](scope_captures/i2s_audio.csv) · [json](scope_captures/i2s_audio.compare.json) |
| **25** | **NEC IR Remote** (`nec_ir.hex`) | `CH1=IR_TX`, Push-Pull (0 V idle) | `1.0 MSa/s`, `20M`, `HiRes` | `flux`: **`33/33`** intervals match `9.00 ms` mark + `4.50 ms` space + 32b `0xBA45_FF00` + `562.5 µs` stop | `T = 562.49 µs` (`-12 ppm`); `max_err = 1.03 µs`, `RMS = 0.40 µs` | **PASS** · [png](scope_captures/nec_ir.png) · [csv](scope_captures/nec_ir.csv) · [json](scope_captures/nec_ir.compare.json) |
| **26** | **Philips RC-5 IR** (`rc5_ir.hex`) | `CH1=RC5_TX`, Push-Pull | `10 MSa/s`, `20M`, `HiRes` | `flux`: **`10/10`** intervals match 14b IEEE 802.3 Manchester `0x394C` (`S1=1, S2=1, T=1, Addr=0x05, Cmd=0x0C`) | `1.781 kbps` (`/128` prescaler, `280.8 µs` half-bit); **`max_err = 9.12 ns`**, `RMS = 6.41 ns` | **PASS** · [png](scope_captures/rc5_ir.png) · [csv](scope_captures/rc5_ir.csv) · [json](scope_captures/rc5_ir.compare.json) |
| **27** | **ISO 7816-3 Smartcard T=0** (`iso7816.hex`) | `CH1=I/O`, Push-Pull (`OE=4` patch) | `10 MSa/s`, `20M`, `HiRes` | `uart` (`8E` even parity): `[0x00, 0xA4, 0x04, 0x00]` (`SELECT` APDU), `0` framing / `0` parity errs | **`9,600.0 Hz`** (`+0.000%`) | **PASS** · [png](scope_captures/iso7816.png) · [csv](scope_captures/iso7816.csv) · [json](scope_captures/iso7816.compare.json) |
| **28** | **Modbus RTU RS-485** (`modbus_rtu.hex`) | `CH1=TXD`, `CH2=DE`, Push-Pull | `10 MSa/s`, `20M`, `HiRes` | `uart`: `[0x01, 0x03, 0x40, 0x21]` (valid CRC-16-IBM `0x2140`), `0` errs; `CH2 DE` gates exact 4-byte burst | **`19,200.0 Hz`** (`+0.000%`) | **PASS** · [png](scope_captures/modbus_rtu.png) · [csv](scope_captures/modbus_rtu.csv) · [json](scope_captures/modbus_rtu.compare.json) |
| **29** | **MIDI `31.25 kbps`** (`midi.hex`) | `CH1=MIDI_OUT`, Push-Pull | `50 MSa/s`, `20M`, `HiRes` | `uart`: `[0x90, 0x3C, 0x7F, 0x40]` (Note-On Ch0 C4 vel 127 + Running Status E4), `0` errs | **`31,250.0 Hz`** (`+0.000%`, `N=1604, F=146`) | **PASS** · [png](scope_captures/midi.png) · [csv](scope_captures/midi.csv) · [json](scope_captures/midi.compare.json) |
| **30** | **Arm SWD Read/Write + AP** (`swd_rw.hex`) | `CH1=SWDIO` (BiDi), `CH2=SWCLK`, PP | `2.0 GSa/s`, `20M`, `HiRes` | `spi` LSB-first: exact `0xA5` (`DPIDR` read request) + `13` SWCLK clocks (turnaround + 3 ACK clocks; target detached) | `956.63 kHz` (`-4.61%` incl. turnaround handoff) | **PASS (host TX)** · [png](scope_captures/swd_rw.png) · [csv](scope_captures/swd_rw.csv) · [json](scope_captures/swd_rw.compare.json) |
| **31** | **HDMI-CEC** (`hdmi_cec.hex`) | `CH1=CEC`, Push-Pull (`OE=4` patch) | `2.0 MSa/s`, `20M`, `HiRes` | `flux` + CSV pulse decode: **`10/10`** bit periods (`45T + 9×24T`), `Start = 3.70 ms`, `Data = 0x40`, `EOM = 1`, `ACK = 0.60 ms` | `T = 99.99 µs`; `max_err = 0.86 µs`, `RMS = 0.40 µs` | **PASS** · [png](scope_captures/hdmi_cec.png) · [csv](scope_captures/hdmi_cec.csv) · [json](scope_captures/hdmi_cec.compare.json) |
| **32** | **SIA Wiegand 26-Bit** (`wiegand26.hex`) | `CH1=DATA0`, `CH2=DATA1`, Push-Pull | `5.0 MSa/s`, `20M`, `HiRes` | Dual-channel `flux`: **`26/26`** pulses (`15` D0 + `11` D1) = `0x284266E` (`Fac=0x42, Card=0x1337`), **`0` collisions** | `50.0 µs` pulses / `400.0 µs` bit grid; `max_err = 0.91 µs` | **PASS** · [png](scope_captures/wiegand26.png) · [csv](scope_captures/wiegand26.csv) · [json](scope_captures/wiegand26.compare.json) |
| **33** | **APA102 / DotStar** (`apa102.hex`) | `CH1=DATA`, `CH2=CLK`, Push-Pull | `2.0 GSa/s`, `20M`, `HiRes` | `spi`: **`16/16`** bytes (`128` continuous zero-gap clocks): `0x00000000`, `0xFF3C5AA5`, `0xEF112233`, `0xFFFFFFFF` | **`3,133,868 Hz`** (`-0.002%` vs. `3,133,929 Hz`) | **PASS** · [png](scope_captures/apa102.png) · [csv](scope_captures/apa102.csv) · [json](scope_captures/apa102.compare.json) |
| **34** | **DHT22 / AM2302 Host Start** (`dht22.hex`) | `CH1=DATA`, Push-Pull (`OE=4` patch) | `10 MSa/s`, `20M`, `HiRes` | CSV pulse width: exact `20T` host start pulse + release HIGH awaiting sensor (sensor detached) | **`-Width = 1000.00 µs`** (`+0.06 µs` vs. `999.94 µs`) | **PASS (host start)** · [png](scope_captures/dht22.png) · [csv](scope_captures/dht22.csv) · [json](scope_captures/dht22.compare.json) |
| **35** | **S/PDIF Bi-Phase Mark (BMC)** (`spdif_bmc.hex`) | `CH1=S/PDIF`, Push-Pull (0 V idle) | `2.0 GSa/s`, `250M`, `2 V/div` | `flux`: **`41/41`** intervals match 128-UI stereo subframes (`B` preamble + `0x5A3C1`, `W` preamble + `0xC3A52`, even parity) | **`6.268 MHz`** cell clock (`48.97 kHz` audio); **`max_err = 0.41 ns`**, `RMS = 0.22 ns` | **PASS** · [png](scope_captures/spdif_bmc.png) · [csv](scope_captures/spdif_bmc.csv) · [json](scope_captures/spdif_bmc.compare.json) |

### 6.3 Post-Freeze & JTAG Oscilloscope Gallery

#### Wave 1 & JTAG (`jtag`, `mdio`, `hdlc`, `ws2812b`, `dshot600`)

![IEEE 1149.1 JTAG TAP oscilloscope capture](scope_captures/jtag.png)
*JTAG (`jtag.hex`): 43 TCK clocks @ `993.85 kHz`, 5× TLR reset, 32-bit Shift-DR, final state `run_test_idle`.*

![MDIO Clause 22 oscilloscope capture](scope_captures/mdio.png)
*MDIO Clause 22 (`mdio.hex`): 32b preamble + Read `PHY=5, REG=2` across 64 MDC clocks @ `993.39 kHz`.*

![HDLC 5-ones bit-stuffed oscilloscope capture](scope_captures/hdlc.png)
*HDLC (`hdlc.hex`): unstuffed `0x7E` flags + 5-ones bit-stuffed `0xA5FF_3C7E` + hardware CRC-16-CCITT `0xD94C` (`15/15` intervals exact, `RMS = 5.17 ns`).*

![WS2812B 800 kHz NeoPixel oscilloscope capture](scope_captures/ws2812b.png)
*WS2812B (`ws2812b.hex`): 24-bit GRB `0xAA5533` (`418.8 / 837.6 ns` pulses, `max_err = 0.79 ns`) + `>50 µs` dead-flat `0.00 V` reset latch.*

![DShot600 ESC oscilloscope capture](scope_captures/dshot600.png)
*DShot600 (`dshot600.hex`): 16-bit ESC frame `0x831A` (`598.3 / 1196.6 ns` pulses, `max_err = 0.77 ns`) + `>= 20 µs` dead-flat `0.00 V` dead time.*

#### Wave 2 (`mdio_c45`, `mil1553`, `i2s_audio`, `nec_ir`, `rc5_ir`, `iso7816`, `modbus_rtu`, `midi`)

![MDIO Clause 45 Address + Write oscilloscope capture](scope_captures/mdio_c45.png)
*MDIO Clause 45 (`mdio_c45.hex`): back-to-back 128-clock Address (`0x1234`) + Write (`0xCAFE`) to `PRT=3, DEV=1`.*

![MIL-STD-1553B Command Word oscilloscope capture](scope_captures/mil1553.png)
*MIL-STD-1553B (`mil1553.hex`): `+1.5T/-1.5T` invalid-Manchester Command Sync + 17-bit Manchester II (`0x2C61` + odd parity, `max_err = 0.35 ns`).*

![Philips I2S Audio oscilloscope capture](scope_captures/i2s_audio.png)
*Philips I²S Audio (`i2s_audio.hex`): `SDOUT` (CH1) + `BCLK` (CH2), 34 clocks with 1-BCLK Philips lead (`L = 0x5A3C`, `R = 0xC3A5`).*

![NEC IR Remote oscilloscope capture](scope_captures/nec_ir.png)
*NEC IR (`nec_ir.hex`): `9.00 ms` leader mark + `4.50 ms` space + 32-bit pulse-distance `0xBA45_FF00` + `562.5 µs` stop (`33/33` intervals exact).*

![Philips RC-5 IR Manchester oscilloscope capture](scope_captures/rc5_ir.png)
*Philips RC-5 (`rc5_ir.hex`): 14-bit IEEE 802.3 Manchester `0x394C` (`10/10` intervals exact, `max_err = 9.12 ns`).*

![ISO 7816-3 Smartcard T=0 oscilloscope capture](scope_captures/iso7816.png)
*ISO 7816-3 T=0 (`iso7816.hex`): `9,600.0 Hz` 8E2 even-parity `SELECT` APDU `[0x00, 0xA4, 0x04, 0x00]` (`0` parity/framing errors, push-pull `OE=4`).*

![Modbus RTU RS-485 + DE oscilloscope capture](scope_captures/modbus_rtu.png)
*Modbus RTU (`modbus_rtu.hex`): `19,200.0 Hz` `[0x01, 0x03, 0x40, 0x21]` (valid CRC-16-IBM `0x2140`) on CH1 framed cleanly by RS-485 `DE` on CH2.*

![MIDI 31.25 kbps oscilloscope capture](scope_captures/midi.png)
*MIDI (`midi.hex`): exact `31,250.0 Hz` (`+0.000%`, `N=1604, F=146`) Note-On `[0x90, 0x3C, 0x7F]` + Running Status `[0x40]`.*

#### Wave 3 (`swd_rw`, `hdmi_cec`, `wiegand26`, `apa102`, `dht22`, `spdif_bmc`)

![Arm SWD Read/Write Host TX oscilloscope capture](scope_captures/swd_rw.png)
*Arm SWD (`swd_rw.hex`): `0xA5` LSB-first `DPIDR` request on CH1 (`SWDIO`) + 13 `SWCLK` clocks on CH2 (target detached).*

![HDMI-CEC oscilloscope capture](scope_captures/hdmi_cec.png)
*HDMI-CEC (`hdmi_cec.hex`): `3.70 ms / 0.80 ms` Start bit + `0x40` (`EOM = 1`) + `0.60 ms` ACK slot (`10/10` bit periods exact, push-pull `OE=4`).*

![SIA Wiegand 26-bit dual-line oscilloscope capture](scope_captures/wiegand26.png)
*Wiegand-26 (`wiegand26.hex`): 26 mutually exclusive `50.0 µs` pulses across `DATA0` (CH1, `15` pulses) and `DATA1` (CH2, `11` pulses) for `Facility=0x42, CardID=0x1337` (`0` collisions).*

![APA102 / DotStar 128-clock burst oscilloscope capture](scope_captures/apa102.png)
*APA102 (`apa102.hex`): `128` continuous zero-gap SPI clocks @ `3.134 MHz` (`-0.002%`) transferring `0x00000000`, `0xFF3C5AA5`, `0xEF112233`, `0xFFFFFFFF`.*

![DHT22 host start pulse oscilloscope capture](scope_captures/dht22.png)
*DHT22 (`dht22.hex`): exact `20T` (`1000.00 µs` vs. `999.94 µs`, `+0.06 µs`) host start pulse + release HIGH awaiting sensor (push-pull `OE=4`).*

![S/PDIF Bi-Phase Mark 6.268 MHz oscilloscope capture](scope_captures/spdif_bmc.png)
*S/PDIF BMC (`spdif_bmc.hex`): `6.268 MHz` cell clock (`48.97 kHz` stereo), `128` UI cells with `B` & `W` 3-cell invalid-BMC preambles (`41/41` intervals exact, `max_err = 0.41 ns`).*

---

## 7. Hardened `4x4` @ `60 MHz` Post-P&R ASIC Gate-Level Netlist Live Hardware Verification (`2026-12-02`, Append-Only)

Following promotion of the **`4x4` @ `60 MHz` IHP SG13CMOS5L** ASIC hardening (`+0.268 ns` slow-corner setup slack / `61.01 MHz` $F_{\max}$, `56.44%` total / `48.38%` stdcell utilization, `9/9` Tiny Tapeout prechecks, unbounded RTL↔GL `dprove` equivalence, and `60.02 MHz` slow-corner SDF proof; `git diff 18493a2 HEAD -- rtl/` empty), the **actual post-P&R gate-level ASIC netlist** ([`tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v`](../../tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v)) was synthesized onto the **Tang Nano 20K (`GW2AR-LV18QN88C8/I7`)** via `make -C fpga GL_NETLIST=1` and re-verified live on the **Rigol MHO954** across all **`35/35`** wire-driving protocols.

- **FPGA Gate-Level Synthesis Flow (`make -C fpga GL_NETLIST=1`):** Yosys loads `sg13cmos5l_stdcell_typ_1p20V_25C.lib` alongside the hardened `4x4` post-P&R Verilog netlist, strips physical-only filler/decap/antenna cells, maps `RM_IHPSG13_1P_256x64_c2_bm_bist` to Gowin BSRAM via [`fpga/rtl/fpga_ihp_sram_shim.sv`](../../fpga/rtl/fpga_ihp_sram_shim.sv), and places/routes with `nextpnr-himbaechel` + `gowin_pack`:
  - **Resources (`GW2AR-LV18`):** `7,688 / 20,736` LUT4 (`37%`), `2,107 / 15,552` DFF (`13%`), `2 / 46` BSRAM (`4%`), `248` ALU, `1` `rPLL` (`50.142857 MHz`)
  - **Static Timing (`nextpnr-himbaechel`):** `sys_clk` $F_{\max} = 118.98\text{ MHz}$ (`PASS` at `90 MHz` constraint)
  - **Live DUT Signature:** `CSR_CHIP_ID_REV = 0x53` (`'S'`) over BL616 SPI host link (`bl616_mux_bl616.bin`)
- **Artifact Replacement Note:** All `35/35` `.png`, `.csv`, and `.compare.json` triplets in [`docs/hardware/scope_captures/`](scope_captures/) were replaced with the fresh `4x4` post-P&R gate-level captures from this run (`swd_rp2350_ap_write.json` preserved). Earlier RTL verification records in Sections 1–6 remain preserved above in append-only order.

| # | Protocol | `4x4` GL Measured Rate / Width | Error / Max Edge Err | Verdict & Triplet |
|---:|---|---|---|---|
| 1 | **UART** (`115.2k 8N1`) | `115,313.65 Hz` | Frame exact | **PASS** · [png](scope_captures/uart.png) · [csv](scope_captures/uart.csv) · [json](scope_captures/uart.compare.json) |
| 2 | **IrDA SIR** (`115.2k`, `3/16`) | `115,120.78 Hz` | `-0.069%` | **PASS** · [png](scope_captures/irda_sir.png) · [csv](scope_captures/irda_sir.csv) · [json](scope_captures/irda_sir.compare.json) |
| 3 | **DMX512-A** | `250,000.00 Hz` | `+0.000%` | **PASS** · [png](scope_captures/dmx512.png) · [csv](scope_captures/dmx512.csv) · [json](scope_captures/dmx512.compare.json) |
| 4 | **LIN 2.1** | `19,230.77 Hz` | `+0.160%` | **PASS** · [png](scope_captures/lin.png) · [csv](scope_captures/lin.csv) · [json](scope_captures/lin.compare.json) |
| 5 | **SMBus 2.0 + PEC** | `100,084.52 Hz` | `-0.001%`, PEC residue `0x00` | **PASS** · [png](scope_captures/smbus.png) · [csv](scope_captures/smbus.csv) · [json](scope_captures/smbus.compare.json) |
| 6 | **SAE J2716 SENT** | `333,333.33 Hz` (`3.000 µs`) | `+0.000%`, `max_err = 20.00 ns` | **PASS** · [png](scope_captures/sent.png) · [csv](scope_captures/sent.csv) · [json](scope_captures/sent.compare.json) |
| 7 | **1-Wire Master** | Standard (`0x33 READ_ROM`) | Reset + presence + byte exact | **PASS** · [png](scope_captures/onewire.png) · [csv](scope_captures/onewire.csv) · [json](scope_captures/onewire.compare.json) |
| 8 | **CAN 2.0A** (HW CRC-15) | `502,008.03 Hz` | `+0.116%`, `CRC-15 = 0x1095` valid | **PASS** · [png](scope_captures/can.png) · [csv](scope_captures/can.csv) · [json](scope_captures/can.compare.json) |
| 9 | **SPI Mode 0** | `2,005,668.19 Hz` | `[0x03, 0x00, 0x1A]` exact | **PASS** · [png](scope_captures/spi_mode0.png) · [csv](scope_captures/spi_mode0.csv) · [json](scope_captures/spi_mode0.compare.json) |
| 10 | **Arm SWD Host TX** | `489,586.10 Hz` | `-2.362%`, `0xA5` exact (target detached) | **PASS** · [png](scope_captures/swd_tx.png) · [csv](scope_captures/swd_tx.csv) · [json](scope_captures/swd_tx.compare.json) |
| 11 | **10BASE-T Ethernet** | `10.029 Mbit/s` (`78/78` exact) | `+0.000%`, **`max_err = 0.40 ns`** | **PASS** · [png](scope_captures/eth_10baset.png) · [csv](scope_captures/eth_10baset.csv) · [json](scope_captures/eth_10baset.compare.json) |
| 12 | **USB 1.1 Low-Speed** | `1,500,124.00 Hz` (`35/35` exact) | `+0.000%`, `max_err = 17.22 ns` | **PASS** · [png](scope_captures/usb_ls.png) · [csv](scope_captures/usb_ls.csv) · [json](scope_captures/usb_ls.compare.json) |
| 13 | **USB 1.1 Full-Speed** | `12,535,714.25 Hz` (`34/34` exact) | `+0.000%`, **`max_err = 0.54 ns`** | **PASS** · [png](scope_captures/usb_fs.png) · [csv](scope_captures/usb_fs.csv) · [json](scope_captures/usb_fs.compare.json) |
| 14 | **I²C Fast-Mode** | `530,651.44 Hz` | `0x50 [W]`, 6 bytes + `STOP` exact | **PASS** · [png](scope_captures/i2c_400khz.png) · [csv](scope_captures/i2c_400khz.csv) · [json](scope_captures/i2c_400khz.compare.json) |
| 15 | **PS/2 Keyboard** | `12,535.10 Hz` | `-0.005%`, `[0x1C, 0xF0, 0x1C]` exact | **PASS** · [png](scope_captures/ps2.png) · [csv](scope_captures/ps2.csv) · [json](scope_captures/ps2.compare.json) |
| 16 | **Single-Cycle Glitch** | `1 × sys_clk` (`19.943 ns` nom.) | **`err = +0.39 ns`** | **PASS** · [png](scope_captures/glitch_20ns.png) · [csv](scope_captures/glitch_20ns.csv) · [json](scope_captures/glitch_20ns.compare.json) |
| 17 | **IEEE 1149.1 JTAG** | `993,859.37 Hz` | `-0.897%`, 5 TLR + 32b Shift-DR | **PASS** · [png](scope_captures/jtag.png) · [csv](scope_captures/jtag.csv) · [json](scope_captures/jtag.compare.json) |
| 18 | **MDIO Clause 22** | `993,393.15 Hz` | `-0.944%`, `ST=1, OP=2, PHY=5, REG=2` | **PASS** · [png](scope_captures/mdio.png) · [csv](scope_captures/mdio.csv) · [json](scope_captures/mdio.compare.json) |
| 19 | **HDLC / SDLC** | `1,002,857.14 Hz` (`15/15` exact) | `+0.000%`, `max_err = 19.94 ns` | **PASS** · [png](scope_captures/hdlc.png) · [csv](scope_captures/hdlc.csv) · [json](scope_captures/hdlc.compare.json) |
| 20 | **WS2812B** | `2,387,755.10 Hz` (`23/23` exact) | `+0.000%`, `max_err = 1.21 ns` | **PASS** · [png](scope_captures/ws2812b.png) · [csv](scope_captures/ws2812b.csv) · [json](scope_captures/ws2812b.compare.json) |
| 21 | **DShot600** | `5,014,285.73 Hz` (`15/15` exact) | `+0.000%`, **`max_err = 0.85 ns`** | **PASS** · [png](scope_captures/dshot600.png) · [csv](scope_captures/dshot600.csv) · [json](scope_captures/dshot600.compare.json) |
| 22 | **MDIO Clause 45** | `996,891.58 Hz` | `-0.595%`, `2/2` frames (`0x1234`, `0xCAFE`) | **PASS** · [png](scope_captures/mdio_c45.png) · [csv](scope_captures/mdio_c45.csv) · [json](scope_captures/mdio_c45.compare.json) |
| 23 | **MIL-STD-1553B** | `2,005,714.28 Hz` (`12/12` + sync) | `+0.000%`, **`max_err = 0.35 ns`** | **PASS** · [png](scope_captures/mil1553.png) · [csv](scope_captures/mil1553.csv) · [json](scope_captures/mil1553.compare.json) |
| 24 | **Philips I²S Audio** | `987,299.74 Hz` | `-1.551%`, `L=0x5A3C, R=0xC3A5` exact | **PASS** · [png](scope_captures/i2s_audio.png) · [csv](scope_captures/i2s_audio.csv) · [json](scope_captures/i2s_audio.compare.json) |
| 25 | **NEC IR** | `1,777.80 Hz` (`38 kHz` carrier) | `+0.000%`, `max_err = 1.03 µs` | **PASS** · [png](scope_captures/nec_ir.png) · [csv](scope_captures/nec_ir.csv) · [json](scope_captures/nec_ir.compare.json) |
| 26 | **Philips RC-5 IR** | `3,561.28 Hz` | `+0.000%`, `max_err = 106.84 ns` | **PASS** · [png](scope_captures/rc5_ir.png) · [csv](scope_captures/rc5_ir.csv) · [json](scope_captures/rc5_ir.compare.json) |
| 27 | **ISO/IEC 7816-3** | `9,600.00 Hz` | `+0.000%`, `0` parity/framing errors | **PASS** · [png](scope_captures/iso7816.png) · [csv](scope_captures/iso7816.csv) · [json](scope_captures/iso7816.compare.json) |
| 28 | **Modbus RTU** | `19,200.00 Hz` | `+0.000%`, CRC-16 + DE framing exact | **PASS** · [png](scope_captures/modbus_rtu.png) · [csv](scope_captures/modbus_rtu.csv) · [json](scope_captures/modbus_rtu.compare.json) |
| 29 | **MIDI 1.0** | `31,250.00 Hz` | `+0.000%`, Note-On + Running Status | **PASS** · [png](scope_captures/midi.png) · [csv](scope_captures/midi.csv) · [json](scope_captures/midi.compare.json) |
| 30 | **Arm SWD R/W (`swd_rw.hex`)** | `956,670.79 Hz` | `-4.605%`, `0xA5` + `13` clocks (detached) | **PASS** · [png](scope_captures/swd_rw.png) · [csv](scope_captures/swd_rw.csv) · [json](scope_captures/swd_rw.compare.json) |
| 31 | **HDMI-CEC** | `10,000.57 Hz` (`10/10` periods) | `+0.000%`, `max_err = 863.25 ns` | **PASS** · [png](scope_captures/hdmi_cec.png) · [csv](scope_captures/hdmi_cec.csv) · [json](scope_captures/hdmi_cec.compare.json) |
| 32 | **Wiegand-26** | `2,500.14 Hz` (`26/26` pulses) | `+0.000%`, `max_err = 913.96 ns` | **PASS** · [png](scope_captures/wiegand26.png) · [csv](scope_captures/wiegand26.csv) · [json](scope_captures/wiegand26.compare.json) |
| 33 | **APA102 DotStar** | `3,133,945.32 Hz` (`16/16` bytes) | **`+0.001%`** | **PASS** · [png](scope_captures/apa102.png) · [csv](scope_captures/apa102.csv) · [json](scope_captures/apa102.compare.json) |
| 34 | **DHT22** | `1,000.00 µs` host start pulse | `+0.006%` (`+0.06 µs`) | **PASS** · [png](scope_captures/dht22.png) · [csv](scope_captures/dht22.csv) · [json](scope_captures/dht22.compare.json) |
| 35 | **S/PDIF BMC** | `6,267,857.12 Hz` (`41/41` exact) | `+0.000%`, **`max_err = 0.41 ns`** | **PASS** · [png](scope_captures/spdif_bmc.png) · [csv](scope_captures/spdif_bmc.csv) · [json](scope_captures/spdif_bmc.compare.json) |

---

## 8. Sealed-Draw Held-Out Round (`drand` Round `6692565`) Live `4x4` GL Hardware Verification (`2026-12-02`, Append-Only)

Immediately following the sealed draw in [`docs/project/HELD_OUT_ROUND.md`](../project/HELD_OUT_ROUND.md) (`drand` round `6692565`, zero `rtl/` edits vs `18493a2`), all **8/8 drawn protocols** were executed live on the exact same hardened **`4x4 @ 60 MHz` post-P&R ASIC gate-level bitstream** (`fpga/build/proto_emu_tangnano20k_gl.fs`, `50.142857 MHz`, `CSR_CHIP_ID_REV = 0x53`) on the Tang Nano 20K and captured on the Rigol MHO954 (`CH1 = Pin 25 / uio[0]`, `CH2 = Pin 26 / uio[1]`), expanding the live `4x4` GL hardware oscilloscope corpus from `35/35` to **`43/43` PASS**.

- **5 of the 8 new captures** (`swim`, `morse`, `dsi`, `qi_wpc`, `sdcard_spi`) decode **directly in independent third-party `sigrok-cli` (`libsigrokdecode`)** straight off the real analog MHO954 `.csv` waveforms, expanding CI's independent `sigrok-cli` suite ([`scripts/verify_sigrok.py`](../../scripts/verify_sigrok.py)) from `24/24` to **`29/29`** (`8` held-out RTL + `21` live `4x4` GL hardware captures).
- **Standalone Pin 25 note (`swim`):** As with `iso7816`, `hdmi_cec`, and `dht22` in §6.2, `swim.hex`'s `OE_SRC=3` (open-drain) writes were patched to push-pull in SRAM for standalone single-wire Tang Nano Pin 25 capture because GP25 lacks an external pull-up resistor (true open-drain wired-AND target ACK is verified in `tb_swim.sv` and `test_swim_gl`).

| # | Held-Out Protocol | `4x4` GL Live Scope Result | Independent `sigrok-cli` on MHO954 CSV | Verdict & Triplet |
|---:|---|---|---|---|
| 36 | **TDM Multi-Channel Audio** | `65` BCLK edges (`~1.003 MHz`): 1 FSYNC + 4×16b `{0x1234, 0x5678, 0x9ABC, 0xDEF0}` | 3-wire verified via RTL VCD (`tdm_audio`) | **PASS** · [png](scope_captures/tdm_audio.png) · [csv](scope_captures/tdm_audio.csv) · [json](scope_captures/tdm_audio.compare.json) |
| 37 | **Siemens SDA 2506-5 EEPROM** | `16` CLK edges LSB-first: `0xAAA5` (`CB=1, Addr=0x2A, Data=0xA5`) | 3-wire verified via RTL VCD (`sda2506`) | **PASS** · [png](scope_captures/sda2506.png) · [csv](scope_captures/sda2506.csv) · [json](scope_captures/sda2506.compare.json) |
| 38 | **STM8 SWIM Debug Bus** | `4.011 MHz` real-time SWIM (`32 µs` Sync + `SRST` + `ACK`) | **`swim`**: `synchronization frame`, `start`, `0x00`, `ack`, `system reset` | **PASS** · [png](scope_captures/swim.png) · [csv](scope_captures/swim.csv) · [json](scope_captures/swim.compare.json) |
| 39 | **ITU Morse Code (CW/OOK)** | `50 µs` unit OOK stream (`"SOS"` + `7T` flush) | **`morse`**: `s`, `o`, `s`, `sos` | **PASS** · [png](scope_captures/morse.png) · [csv](scope_captures/morse.csv) · [json](scope_captures/morse.compare.json) |
| 40 | **Tridonic DSI Lighting** | Unmodified `dsi.hex` (`SBB-02` HW Manchester, `pol=1`, `/128`, `T=510`) | **`dsi`**: `Startbit: 1`, `Data: A5`, `Level: 64%` | **PASS** · [png](scope_captures/dsi.png) · [csv](scope_captures/dsi.csv) · [json](scope_captures/dsi.compare.json) |
| 41 | **WPC Qi Wireless Power BMC** | `1,998.7 bps` (`250.16 µs` half-bit, `/32`, `T=392`) | **`qi`**: `Signal Strength: 200`, `Checksum OK` | **PASS** · [png](scope_captures/qi_wpc.png) · [csv](scope_captures/qi_wpc.csv) · [json](scope_captures/qi_wpc.compare.json) |
| 42 | **SD Card SPI + Live HW CRC-7** | `0x400000000095` (`SBB-01` HW CRC-7 = `0x4A` → `0x95` live!) | **`spi,sdcard_spi`**: `CMD0 (GO_IDLE_STATE): Reset the SD card` | **PASS** · [png](scope_captures/sdcard_spi.png) · [csv](scope_captures/sdcard_spi.csv) · [json](scope_captures/sdcard_spi.compare.json) |
| 43 | **National Microwire (93C46)** | `25` SK edges: `9`-bit READ `0b110000101` (`Addr=0x05`) + `16` read clocks | 4-wire verified via RTL VCD (`microwire`) | **PASS** · [png](scope_captures/microwire.png) · [csv](scope_captures/microwire.csv) · [json](scope_captures/microwire.compare.json) |

---

## 9. Wire-to-Wire Tick-to-Trade & Protocol-Triggered `20 ns` Hardware Glitcher (`2026-12-02`, Append-Only)

Running the unmodified **`4x4 @ 60 MHz` post-P&R ASIC gate-level bitstream** (`fpga/build/proto_emu_tangnano20k_gl.fs`, `50.142857 MHz`, `CSR_CHIP_ID_REV = 0x53`) on the Tang Nano 20K with zero `rtl/` edits (`git diff 18493a2 HEAD -- rtl/` empty), we executed [`hft_tick_trigger.hex`](../../compiler/proto-asm/examples/hft_tick_trigger.hex) (`35/256` SRAM words, OCaml bit-exact & `Timing_cert` CERTIFIED) and captured the full 4-symbol stream at **`2.00 GSa/s` (`500 ps/pt`, `100k` raw memory, full `350 MHz` bandwidth)** on the Rigol MHO954 — expanding the live `4x4` GL hardware oscilloscope corpus to **`44/44` PASS**.

- **Physical setup:** `CH1` = `Pin 25` (`ext_uio[0]`, `3.134 Mbit/s` 16-bit MSB-first framed binary stream carrying `[0x1111, 0xCAFE, 0x2222, 0xCAFE]`, read back off the physical copper pad into `SBB-01` `sbb01_rx_deserializer` + `sbb01_hft_filter` through `SBB-04`'s 2-stage synchronizer); `CH2` = `Pin 26` (`ext_uio[1]`, `SBB-05` `sbb05_glitch_gen` armed directly on `hft_symbol_match` for target `0xCAFE`, `CSR_GLITCH_WIDTH = 1`).
- **Simultaneous single-cycle disarm trick:** On the exact rising edge `T1` when `sbb05_glitch_gen` latches `glitch_pulse_out = 1` and `sbb05_timestamp` latches the 32-bit arrival timestamp, the single 64-bit VLIW instruction `wait_until rx_frame_done, csr_write 0x41, 0x00` disarms `CSR_GLITCH_TRIGGER` in the same cycle — yielding a **zero-branch-latency, single-clock hardware trigger pulse**.

![Live 2 GSa/s Rigol MHO954 capture of hft_tick_trigger on the 4x4 post-P&R GL netlist: CH1 shows [0x1111, 0xCAFE, 0x2222, 0xCAFE] at 3.134 Mbit/s; CH2 fires two exact 19.9 ns pulses ONLY on 0xCAFE with 21 ps pulse-to-pulse jitter](scope_captures/hft_tick_trigger.png)

| # | Capability / Protocol | `2.00 GSa/s` RAW MHO954 Measurements | Hardware Verification | Verdict & Triplet |
|---:|---|---|---|---|
| 44 | **Line-Rate HFT Symbol Filter → `20 ns` HW Glitcher (`hft_tick_trigger`)** | **4/4** CH1 symbols decoded (`0x1111`, **`0xCAFE`**, `0x2222`, **`0xCAFE`**) @ `3.134 Mbit/s`; **2/2** CH2 triggers (**`0` false pulses** on `0x1111`/`0x2222`); widths = **`19.908 ns`** (`3.58 V`) & **`19.820 ns`** (`3.53 V`) vs `19.943 ns` 1-clk period (Rigol badge: **`20.000 ns`**); rising edge fires **`21.3 ns` *before* bit 15 ends** (`-21.29 ns` & `-21.27 ns` vs `bit15_end`, **`0.021 ns` = `21 ps` pulse-to-pulse jitter**!) | `SBB-05` 32-bit HFT timestamp captured (`0xFF8DEAFC`); `tb_hft_tick_trigger` (`22/22`) + `test_hft_tick_trigger_gl` (RTL & `4x4` GL PASS) | **PASS** · [png](scope_captures/hft_tick_trigger.png) · [csv](scope_captures/hft_tick_trigger.csv) · [json](scope_captures/hft_tick_trigger.compare.json) |

### 2026-12-12 interpretation of capture 44

The two leading-edge offsets relative to the final bit differ by roughly 21 ps. The two measured widths differ by 88 ps. These are pairwise differences in a single capture. Two observations cannot establish a jitter distribution or picosecond timing accuracy. This clarification supersedes the jitter wording above.

### 2026-12-23 correction to capture 44

The 21.3 ns offsets above are measured to a nominal bit grid that starts at the frame's first edge. All four start bits in [`hft_tick_trigger.csv`](scope_captures/hft_tick_trigger.csv) are 18–21 ns longer than nominal, which matches the one extra clock described in [SBB-02 §4, limit 3](../architecture/SBB-02.md#4-known-limits). The last bit therefore ends about one clock later than the grid predicts.

Adding that clock gives about **41 ns** from each pulse's leading edge to the end of the last bit on the wire. The CSV has one sample every 8 ns. In both matches, the samples on either side of each edge put the gap between 40 and 56 ns. The pulse widths and the stored comparator results are unchanged.

## December 18 addendum · 14 further FPGA measurements

The [viewer](../viewer/index.html) now contains **58 traces**. The first 44
retain their original comparator verdicts. The [vector checks](../../scripts/scope_vectors.py)
sample the next 14 CSV files at 1.65 V, use their actual time steps and start
from measured edges. The [manifest](../project/EVIDENCE_MANIFEST.json) records
the sampling interval, CSV and PNG digests and the exact boundary of each
check. Run `python3 scripts/scope_vectors.py` to print the results or
`make check-generated` to verify the evidence and viewer together.

| Evidence | Captures | Limit |
| --- | --- | --- |
| 7 vectors | AVR PDI, CAN FD, DALI, FlexRay, RC6 IR, SD native, SpaceWire | The checks recover the selected stimulus, including CRCs where applicable. Some vectors use accelerated timing or simplified framing. FlexRay CRC-24 covers the payload in this exercise. |
| 5 partial | BiSS-C, I³C, IO-Link, M-Bus, NES/SNES | BiSS-C and NES show clock activity without a sampled reply. I³C has narrow pulses. IO-Link decodes to `80 13 55` versus `A2 03 55` in simulation. M-Bus ends at the checksum. |
| 2 activity | EM4100, USB PD | The checks bound transition counts and pulse widths. Repeat with a longer, higher-resolution acquisition to decode complete frames. |

The dedicated [SWD AP write experiment](SWD-RP2350-BRINGUP.md) has its own
capture and verdict outside this viewer inventory. All of these measurements
use FPGA hardware. Electrical compliance and peer interoperability require
separate experiments.
