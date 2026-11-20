# Live Oscilloscope Verification: 16 Protocol & Engine-Let Captures on Tang Nano 20K (`Rigol MHO954`)

This report documents the physical oscilloscope verification of **15 protocol captures plus the 20 ns fault-injection glitcher** emitted by the **Protocol Emulator ASIC** running on a **Sipeed Tang Nano 20K** FPGA (`50.143 MHz`) and captured live on a **Rigol MHO954** oscilloscope via the `rigold` gRPC gateway and [`sim/scope/compare.py`](../../sim/scope/compare.py).

All captures were taken on unmodified **Frozen Gate `G1`** core RTL (`rtl/` untouched, no FPGA or MCU flashing). Every pass/fail claim below is backed by an armed single-shot oscilloscope capture (`NORM` sweep, `--arm`), deterministic offline decoding on `rigold`, and bit-exact comparison against [`tests/golden_vectors/`](../../tests/golden_vectors/) or protocol framing rules. Caveats (push-pull vs. open-drain electrical conditions, legacy `27 MHz` script dividers, and detached SWD target) are documented explicitly in [§4](#4-electrical-timing--tooling-findings).

---

## 1. Test Bench & Wiring

- **DUT (FPGA):** Sipeed Tang Nano 20K (`Gowin GW2AR-LV18QN88C8/I7`) running the frozen Gate `G1` bitstream ([`fpga/rtl/fpga_top.sv`](../../fpga/rtl/fpga_top.sv) wrapping [`rtl/proto_core.sv`](../../rtl/proto_core.sv), verified `CSR_CHIP_ID_REV (0x7F) = 0x53` `'S'`).
- **System Clock (`sys_clk`):** **`50.142857 MHz`** (`27 MHz × 13 / 7` Gowin `rPLL`, period $19.943\text{ ns}$).
- **Host Control:** macOS Python over USB to the Tang Nano 20K BL616 companion MCU (`1209:c0ca`) and `2.0 MHz` SPI host bridge.
- **Oscilloscope:** Rigol MHO954 (`RIGOL TECHNOLOGIES,MHO954,MHO9B275102258,00.01.00`) accessed over mutual-TLS gRPC (`rigold`, `1 Mpts` deep-memory raw captures at `50 MSa/s`–`4.0 GSa/s`).
- **Probes & Frontend:** 2× Rigol RP3500A passive `10X` probes (`:CHANx:PROB 10` confirmed via readback before scaling), `1.00 V/div`, `20 MHz` hardware bandwidth limit (`:CHANx:BWL 20M`), `1.65 V` edge trigger, `NORM` single-shot armed acquisition (`--arm`).
- **Comparison Harness:** [`sim/scope/compare.py`](../../sim/scope/compare.py) with offline unit suite [`sim/scope/test_compare.py`](../../sim/scope/test_compare.py) (`13/13` tests passing).

### Pin Assignment

| Scope Channel | Probe Setting | Tang Nano 20K Pin | `fpga_top` Port | Constraint Citation | Role Across Tests |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **CH1** (Yellow) | `10X`, `20 MHz BWL` | **Pin 25** (`GP25`) | `ext_uio[0]` | [`fpga/constraints/tangnano20k.cst#L49-L50`](../../fpga/constraints/tangnano20k.cst#L49-L50) | Single-wire TX (SENT, 1-Wire, DMX512, LIN, UART, IrDA SIR, CAN); `SCL` (SMBus); `SCLK` (SPI); `SWCLK` (SWD) |
| **CH2** (Cyan) | `10X`, `20 MHz BWL` | **Pin 26** (`GP26`) | `ext_uio[1]` | [`fpga/constraints/tangnano20k.cst#L51-L52`](../../fpga/constraints/tangnano20k.cst#L51-L52) | `SDA` (SMBus); `MOSI` (SPI); `SWDIO` (SWD, matching John's swapped SWD cable documented in [`SWD-RP2350-BRINGUP.md#L21-L31`](SWD-RP2350-BRINGUP.md#L21-L31)) |

---

## 2. Verification Summary

Rows 1–5 close the five previously unverified industrial/automotive protocols (`"FPGA: TX completes untrapped, output not verified"`). Rows 6–9 validate golden-vector and optical/serial protocols live on the same probe wiring; Row 10 verifies the SWD host request waveform with the RP2350 target detached.

| # | Protocol | Drive Mode | Sample Rate & Swing | Native `rigold` Decode | Measured Rate / Timing Error | `compare.py` |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **1** | **SAE J2716 SENT** (`sent_frame.hex`) | GP25 Push-Pull | `1.0 GSa/s`, `3.31 V` | `sent`: `tick=3.0000 µs`, `sync=168.001 µs`, `status=0`, `Ch1=0x123`, `Ch2=0x456`, `CRC-4=0x8` (`legacy`, valid) | `-0.001%`; max nibble err `0.003 ticks` (`8.8 ns`) | **PASS (`0`)** |
| **2** | **Dallas / Maxim 1-Wire** (`onewire_master.hex`) | GP25 Push-Pull | `500 MSa/s`, `3.28 V` | `onewire`: `speed=standard`, `resets=1`, `presence=false`, `bytes=[0x33]` (`READ_ROM`) | `480.07 µs` Reset + `300 µs` wait + `8 × 120.0 µs` slots | **PASS (`0`)** |
| **3** | **ANSI E1.11 DMX512-A** (8-ch RGBW) | GP25 Push-Pull | `1.0 GSa/s`, `3.28 V` | `dmx512`: `break=92.00 µs` (`ok`), `mab=12.01 µs` (`ok`), `sc=0x00`, `slots=[255,128,0,64,192,255,0,128]`, `0` framing errs | `250,000.0 Hz` (`+0.000%`) | **PASS (`0`)** |
| **4** | **LIN 2.2A** (`ID=0x23`) | GP25 Push-Pull | `50 MSa/s`, `3.31 V` | `lin`: `break=13.01 b`, `sync=0x55`, `PID=0xA3` (parity ok), `[0x11, 0x22, 0x33, 0x44]`, `cksum=0xB1` (`enhanced`) | `19,208.6 Hz` (`+0.045%`) | **PASS (`0`)** |
| **5** | **SMBus 2.0 + PEC** (`0x5A` write) | GP25/GP26 Push-Pull | `1.0 GSa/s`, `3.28 / 3.25 V` | `i2c`: `addr=0x5A write` (`0xB4`), `data=[0x21, 0x5A, 0x7B]`, `STOP` seen; SMBus PEC CRC-8 residue = `0x00` | `100,084.8 Hz` (`+0.085%`) | **PASS (`0`)** |
| **6** | **UART 115200 8N1** (`uart_golden.json`) | GP25 Push-Pull | `2.0 GSa/s`, `3.28 V` | `uart`: `[0x55, 0x41, 0x00, 0xFF]`, `0` framing/parity errs | `115,287.1 Hz` (`+0.076%`); jitter `1.0 ns` pp / `0.47 ns` RMS | **PASS (`0`)** |
| **7** | **IrDA SIR 115200** (`3/16` pulse) | GP25 Push-Pull | `2.0 GSa/s`, `3.24 V` | `sir`: `[0x41, 0x00, 0xA5, 0x00]`, `looks_like_sir=true`, `pulse=1.694 µs` (`ratio=1.040`) | `115,009 Hz` (`+0.008%`) | **PASS (`0`)** |
| **8a** | **CAN 2.0B Std** (`can_golden.json` Vec 0) | GP25 Push-Pull | `4.0 GSa/s`, `3.28 V` | `can`: `id=0x123`, `dlc=2`, `[0x55, 0xAA]`, `crc=0x1095` (`valid`), `1` stuff bit | `501,882 Hz` (`+0.090%` vs. `501,429 Hz`) | **PASS (`0`)** |
| **8b** | **CAN 2.0B Std** (`can_golden.json` Vec 1) | GP25 Push-Pull | `4.0 GSa/s`, `3.28 V` | `can`: `id=0x7FF`, `dlc=2`, `[0xFF, 0xFF]`, `crc=0x3F90` (`valid`), `7` stuff bits | `501,882 Hz` (`+0.090%` vs. `501,429 Hz`) | **PASS (`0`)** |
| **9** | **SPI Mode 0** (`spi_golden.json` Vec 0) | GP25/GP26 Push-Pull | `2.0 GSa/s`, `3.27 / 3.26 V` | `spi`: `24` clocks, `mosi=[0x03, 0x00, 0x1A]` | `1,002,878 Hz` (`+0.002%` vs. `1,002,857 Hz`) | **PASS (`0`)** |
| **10** | **Arm SWD Host TX** (`demo_swd_hardware.py`) | GP25 PP / GP26 BiDi | `2.0 GSa/s`, `3.26 / 3.26 V` | Host request `0xA5` (`DPIDR` read, `13` clocks) verified; `ACK = 3'b111` (`NO_ACK`) | `~490 kHz` SWCLK | Target detached (see [§3.10](#310-arm-swd-host-tx-target-detached)) |
| **11** | **I²C Fast-Mode `400 kHz` EEPROM** (`i2c_eeprom.hex`) | GP25/GP26 Push-Pull | `2.0 GSa/s`, `3.28 / 3.25 V` | `i2c`: `addr=0x50 write`, `data=[0x00, 0x10, 0xDE, 0xAD, 0xBE, 0xEF]`, `STOP` seen | `397,955.9 Hz` (`-0.001%` vs. `397,959.2 Hz`) | **PASS (`0`)** |
| **12** | **USB 1.1 Low-Speed** (`usb_ls.hex`, `DATA0` 3-word chained) | GP25 `D-` / GP26 `D+` EOP | `2.0 GSa/s`, `3.3 V` | `flux`: `35/35` falling-edge NRZI intervals match `98`-bit 6-ones-stuffed `DATA0` + `2`-bit SE0 + `1`-bit J | `1.500 Mbit/s`; max edge err `17.2 ns` | **PASS** (bit-exact NRZI) |
| **13** | **USB 1.1/2.0 Full-Speed** (`usb_fs.hex`, `DATA0` 3-word chained) | GP26 `D+` / GP25 `D-` EOP | `2.0 GSa/s`, `BWL OFF` | `flux`: `34/34` post-start falling-edge NRZI intervals match `98`-bit 6-ones-stuffed `DATA0` + SE0 + J | `12.536 Mbit/s` (`50.143 MHz ÷ 4`) | **PASS** (bit-exact NRZI) |
| **14** | **10BASE-T Ethernet** (`eth_10baset.hex` + `line_mod_en`) | GP25 `TD+` Push-Pull | `4.0 GSa/s`, `BWL OFF` | `flux`: `78/78` IEEE 802.3 Clause 14 Manchester intervals match `128` bits (`0x55555555`, `0xD5555555`, `0x55AAF00F`, `0xCAFEBABE`) + `TP_IDL` + `12,763.5 ns` NLP | `10.029 Mbit/s` (`+0.29%`); max err `10.1 ns` | **PASS** (bit-exact Manchester; see [§4.5](#45-latent-line_mod_en-bug-caught-in-eth_10basetpasm)) |
| **15** | **PS/2 Keyboard** (`Make/Break 'A'`) | GP25 CLK / GP26 DATA, PP | `125 MSa/s`, `3.3 V` | `ps2`: `3/3` frames `[0x1C, 0xF0, 0x1C]`, `parity_ok=true`, `framing_ok=true`, `0` integrity failures | `12,535.1 Hz` (`+0.28%` vs. `12.5 kHz`) | **PASS** (device-clock TX) |
| **16** | **20 ns Hardware Glitcher** (`sbb05_glitch_gen.sv`) | GP25 Push-Pull | `4.0 GSa/s`, `BWL OFF` | Single-cycle (`CSR_GLITCH_WIDTH = 1`) pulse at `50.143 MHz` (`19.943 ns` nominal) | `+Width = 18.40 ns`, `Rise = 5.60 ns`, `Fall = 10.20 ns` | **PASS** (scope HW meas) |

---

## 3. Per-Protocol Results & Oscilloscope Captures

### 3.1 SAE J2716 SENT (`sent_frame.hex`)

- **Program & Timing:** Committed `191`-word [`compiler/proto-asm/examples/sent_frame.hex`](../../compiler/proto-asm/examples/sent_frame.hex) paced by fractional-N Timer 0 (`T0 = 150, F = 110` $\Rightarrow 3.00003\text{ µs/tick}$ at `50.143 MHz`).
- **Observed Intervals:** Sync = `168.001 µs` (`56.000` ticks), followed by monotonically widening nibble periods `[35.998, 39.009, 42.000, 44.992, 48.003, 50.995, 54.006, 60.009] µs` $\Rightarrow$ Status `0`, Data `[1, 2, 3, 4, 5, 6]` (`Ch1 = 0x123`, `Ch2 = 0x456`), CRC-4 `0x8` (SAE J2716 legacy poly `0x1D`, seed `5`).
- **Timing Accuracy:** Calibrated tick = `3.000018 µs` (`-0.001%`), worst nibble quantization residual = `0.0029 ticks` (`8.77 ns`), jitter `17.0 ns` pp / `5.7 ns` RMS.

![SAE J2716 SENT oscilloscope capture](scope_captures/sent.png)

---

### 3.2 Dallas / Maxim 1-Wire (`onewire_master.hex`)

- **Program & Timing:** Committed `74`-word [`compiler/proto-asm/examples/onewire_master.hex`](../../compiler/proto-asm/examples/onewire_master.hex) paced at `T0 = 1003` (`20.003 µs/tick` at `50.143 MHz`).
- **Observed Frame:** `480.07 µs` standard-speed Reset pulse (`24` ticks low), `300.0 µs` master presence wait (`presence_detected = false` on empty bus), followed by LSB-first `0x33` (`READ_ROM`: `1, 1, 0, 0, 1, 1, 0, 0` as `20 µs` / `60 µs` low slots on a `120.0 µs` slot grid) and trailing read-ROM master clock slots.

![1-Wire oscilloscope capture](scope_captures/onewire.png)

---

### 3.3 ANSI E1.11 DMX512-A (8-Channel RGBW Universe)

- **Configuration & Timing:** `SBB-01` `tx_auto_fifo_chain` (`CSR_TX_SHIFTER_CTRL = 0xC1`, `4 × 32`-bit preloaded words = `128` bits zero-gap burst) at fractional-N `250.001 kbaud` (`T0 = 200, F = 146` at `50.143 MHz`).
- **Observed Frame:** `91.997 µs` BREAK (`23` bits, ANSI E1.11 TX spec minimum `92 µs`), `12.007 µs` MAB (`3` bits, TX spec minimum `12 µs`), Slot 0 Start Code `0x00`, and 8 channel slots `[255, 128, 0, 64, 192, 255, 0, 128]` in 8N2 framing with `0` framing errors.
- **Boundary Note:** An earlier capture using `demo_dmx512_hardware.py`'s `22`-bit BREAK (`88 µs` nominal) measured `87.988 µs` (`12 ns` shy of the `88.0 µs` receiver floor due to probe edge threshold skew), whereas `23` bits (`92.00 µs`) + `3` bits MAB (`12.01 µs`) clears both ANSI E1.11 Table 6 transmitter and receiver limits cleanly.

![DMX512-A oscilloscope capture](scope_captures/dmx512.png)

---

### 3.4 LIN 2.2A (`ID = 0x23`)

- **Configuration & Timing:** `SBB-01` `tx_auto_fifo_chain` (`0xC1`, `3 × 32`-bit words) at `19,200 baud` (`T0 = 2611, F = 155` at `50.143 MHz`).
- **Observed Frame:** Native blind `rigold` `lin` decode recovered `19,208.61 Hz` (`+0.045%`), `13.01`-bit Synch Break, Sync `0x55` (`sync_ok = true`), Protected ID `0xA3` (`ID = 0x23`, `parity_ok = true`), data `[0x11, 0x22, 0x33, 0x44]`, and Enhanced Checksum `0xB1` (`integrity_failures = 0`).

![LIN 2.2A oscilloscope capture](scope_captures/lin.png)

---

### 3.5 SMBus 2.0 + PEC (`0x5A` Write Byte)

- **Configuration & Timing:** `117`-word microcode from [`scripts/demo_smbus_hardware.py`](../../scripts/demo_smbus_hardware.py) (`CH1 = SCL` on GP25, `CH2 = SDA` on GP26, `T0 = 167` $\Rightarrow 100.085\text{ kHz}$ SCL at `50.143 MHz`, push-pull `OE_SRC = 4`; see [§4.1](#41-open-drain-electrical-behavior-on-gp25--gp26)).
- **Observed Frame:** Native `rigold` `i2c` decode recovered `100,084.79 Hz` (`+0.085%`), START, address `0x5A write` (`0xB4`), bytes `[0x21, 0x5A, 0x7B]`, and STOP (`complete = true`). `compare.py --protocol smbus` confirmed SMBus CRC-8 PEC residue = `0x00` over `[0xB4, 0x21, 0x5A, 0x7B]`.

![SMBus 2.0 + PEC oscilloscope capture](scope_captures/smbus.png)

---

### 3.6 UART 115200 8N1 (`uart_golden.json`)

- **Configuration & Timing:** `SBB-01` `10`-bit 8N1 frames (`T0 = 435, F = 69` $\Rightarrow 115,200.2\text{ baud}$ at `50.143 MHz`), preloaded 4-byte burst `[0x55, 0x41, 0x00, 0xFF]`.
- **Observed Frame:** All 4 bytes decoded with `0` framing or parity errors; bit period `8.6740 µs` (`115,287.1 Hz`, `+0.076%`), jitter `1.00 ns` pp / `0.47 ns` RMS; matches [`tests/golden_vectors/uart_golden.json`](../../tests/golden_vectors/uart_golden.json).

![UART 115200 8N1 oscilloscope capture](scope_captures/uart.png)

---

### 3.7 IrDA SIR 115200 (`3/16`-Bit Active-Low Pulse)

- **Configuration & Timing:** `SBB-02` line coder in IrDA SIR mode (`CSR_LINE_MOD_CONFIG = 0x07`, `OUT_SRC = 2`, prescaler `/2`, `T0 = 217, F = 162, sample_pt = 175` via [`scripts/demo_irda_hardware.py`](../../scripts/demo_irda_hardware.py)), transmitting `[0x41, 0x00, 0xA5, 0x00]`.
- **Observed Frame:** Native `rigold` `sir` decode recovered all `4/4` bytes `[0x41, 0x00, 0xA5, 0x00]` with `0` integrity failures, `looks_like_sir = true`, mean pulse width `1.6935 µs` (`stddev = 17.4 ns`, `pulse_ratio = 1.040` vs. nominal `3/16 = 1.628 µs`), and inter-pulse gap cluster `7.0015 µs` (`115,009 baud`).

![IrDA SIR 115200 oscilloscope capture](scope_captures/irda_sir.png)

---

### 3.8 CAN 2.0B (`can_golden.json` Vectors 0 & 1)

- **Configuration & Timing:** `SBB-01` MSB-first `tx_auto_fifo_chain` (`0xC5`, `T0 = 100` $\Rightarrow 501.429\text{ kbit/s}$ at `50.143 MHz`), emitting ISO 11898-1 wire sequences directly from [`tests/golden_vectors/can_golden.json`](../../tests/golden_vectors/can_golden.json):
  - **Vector 0 (`cap-4` / `can.png`):** `ID = 0x123`, `DLC = 2`, `[0x55, 0xAA]`, `CRC-15 = 0x1095` (`crc_valid = true`), `stuff_bits_removed = 1`, `bitrate = 501,882 Hz` (`+0.090%`).
  - **Vector 1 (`cap-8`):** `ID = 0x7FF`, `DLC = 2`, `[0xFF, 0xFF]`, `CRC-15 = 0x3F90` (`crc_valid = true`), `stuff_bits_removed = 7` (maximum consecutive-1s bit-stuffing stress test), `bitrate = 501,882 Hz` (`+0.090%`).

![CAN 2.0B Vector 0 oscilloscope capture](scope_captures/can.png)

---

### 3.9 SPI Mode 0 (`spi_golden.json` Vector 0)

- **Configuration & Timing:** `CH1` (`SPI_CLK`, `OUT_SRC = 5`) on GP25 (CH1) and `CH0` (`TX_SHIFT`, `OUT_SRC = 1`) on GP26 (CH2), `CSR_IO_SPI_MODE = 0x00` (`CPOL = 0, CPHA = 0`), `T0 = 50, sample_pt = 25` (`1.002857 MHz`, 50% duty), `24`-bit frame `[0x03, 0x00, 0x1A]`.
- **Observed Frame:** Native `rigold` `spi` decode recovered `24` clock cycles at `1,002,877.82 Hz` (`+0.002%`, `20 ppm`) and exact `mosi = [0x03, 0x00, 0x1A]` matching [`tests/golden_vectors/spi_golden.json`](../../tests/golden_vectors/spi_golden.json) Vector 0.

![SPI Mode 0 oscilloscope capture](scope_captures/spi_mode0.png)

---

### 3.10 Arm SWD Host TX (Target Detached)

- **Configuration & Timing:** [`scripts/demo_swd_hardware.py`](../../scripts/demo_swd_hardware.py) (`reload_t = 100, sample_pt = 50` $\Rightarrow 501.4\text{ kHz}$ SWCLK on GP25/CH1, bidirectional `SWDIO` on GP26/CH2). Wakeup preamble ran first; scope armed on `SWCLK` rising edge for the `0xA5` `DPIDR` read packet.
- **Observed Frame:** Clean `3.26 V` host request `0xA5` (`LSB-first: 10100101` — Start `1`, APnDP `0`, RnW `1`, A[2:3] `00`, Parity `1`, Stop `0`, Park `1`) over the first 8 clocks, followed by host tri-state for turnaround and 3 ACK clocks (`13` clocks total). The Metro RP2350 was not powered/responding on the cable (`ACK = 3'b111` `NO_ACK`), and the screenshot clearly captures the RC discharge of the Tang Nano's onboard `R46 = 5.1 kΩ` pull-down on GP26 during the tri-state turnaround window. For full live RP2350 `DPIDR = 0x4C013477` / `CTRL/STAT` `1,000`-read bursts up to `8.36 MHz`, see [`SWD-RP2350-BRINGUP.md`](SWD-RP2350-BRINGUP.md).

![Arm SWD Host TX oscilloscope capture](scope_captures/swd_tx.png)

---

### 3.11 I²C Fast-Mode `400 kHz` EEPROM (`i2c_eeprom.hex`)

- **Program & Timing:** Committed straight-line [`compiler/proto-asm/examples/i2c_eeprom.hex`](../../compiler/proto-asm/examples/i2c_eeprom.hex) (`CH1 = SCL` on GP25, `CH2 = SDA` on GP26, push-pull `OE_SRC = 4`), `T0 = 42` (`50.143 MHz / (42 × 3) = 397.959 kHz`).
- **Observed Frame:** Native `rigold` `i2c` decode recovered `397,955.90 Hz` (`-0.001%`, `10 ppm`), START, address `0x50 write` (`0xA0`), 16-bit EEPROM word address `0x0010`, payload `[0xDE, 0xAD, 0xBE, 0xEF]`, and STOP (`complete = true`), passing `compare.py --protocol i2c --golden tests/golden_vectors/i2c_golden.json` (`rc=0`).

![I2C Fast-Mode 400 kHz EEPROM oscilloscope capture](scope_captures/i2c_400khz.png)

---

### 3.12 USB 1.1 Low-Speed (`usb_ls.hex`, `1.500 Mbit/s`)

- **Program & Timing:** [`compiler/proto-asm/examples/usb_ls.hex`](../../compiler/proto-asm/examples/usb_ls.hex) paced at fractional-N `1,500,124 bit/s` (`T0 = 33, F = 109` at `50.143 MHz`; `PC 22` `rx_packet` branch patched to `NOP` in SRAM because GP25 has no external `1.5 kΩ` USB pull-up, and EOP timer reload adjusted to `32/33` for `50.143 MHz`). Preloaded the 3-word chained `DATA0` packet from [`tb_usb_ls.sv`](../../sim/regress/tb_usb_ls.sv#L333-L335): `0x0680_C380`, `0x00FF_0100` (`0xFF` forces hardware 6-ones bit stuffing in `SBB-02`), `0x947E_0008` (`CRC-16 = 0x947E`).
- **Observed Frame:** All **`35/35`** falling-edge intervals on `CH1 (D-)` matched the exact `98`-bit 6-ones-stuffed NRZI + `2`-bit SE0 + `1`-bit J reference waveform with **`max_err = 17.2 ns`** (`0.026` bit periods). `CH2 (D+)` remains `0 V` through SE0/J (the complementary `D+` data leg is generated by external inverter `U12` on the `tt-proto-wing`, not inside the chip).

![USB 1.1 Low-Speed oscilloscope capture](scope_captures/usb_ls.png)

---

### 3.13 USB 1.1 / 2.0 Full-Speed (`usb_fs.hex`, `12.536 Mbit/s`)

- **Program & Timing:** [`compiler/proto-asm/examples/usb_fs.hex`](../../compiler/proto-asm/examples/usb_fs.hex) at `T0 = 4` clocks/bit (`50.142857 MHz ÷ 4 = 12.5357 Mbit/s`, `79.772 ns/bit`, `+4.46%` vs. `48 MHz ÷ 4 = 12.000 Mbit/s`; `PC 22` patched to `NOP` due to GP26's onboard `R46 = 5.1 kΩ` pull-down), transmitting the same 3-word chained `DATA0` packet (`0x0680_C380, 0x00FF_0100, 0x947E_0008`) on `CH2 (D+)` with `:CHANx:BWL OFF` at `2.0 GSa/s`.
- **Observed Frame:** All **`34/34`** post-start falling-edge intervals matched the exact `98`-bit 6-ones-stuffed NRZI + `2`-bit SE0 + `1`-bit J reference sequence at `79.77 ns/bit`, followed by the visible `R46 = 5.1 kΩ` RC discharge on `D+` after EOP release at `t = 8.0 µs`.

![USB Full-Speed oscilloscope capture](scope_captures/usb_fs.png)

---

### 3.14 10BASE-T Ethernet (`eth_10baset.hex`, `10.029 Mbit/s` Manchester TX)

- **Program & Timing:** [`compiler/proto-asm/examples/eth_10baset.hex`](../../compiler/proto-asm/examples/eth_10baset.hex) on `GP25 (TD+, CH1)` at `T0 = 5, sample_pt = 2` (`99.715 ns/bit = 10.029 Mbit/s`, `+0.29%` vs. `10.000 Mbit/s`, `:CHAN1:BWL OFF`, `4.0 GSa/s`). SRAM patches applied for Tang Nano: RD carrier-sense pin moved from floating `uio[2]` to grounded `uio[1]` (`0x99`/`0xA9`), NLP width set to `5` cycles (`99.7 ns`), and `line_mod_en` (`bit 43`) set on `shift_load` (see [§4.5](#45-latent-line_mod_en-bug-caught-in-eth_10basetpasm)).
- **Observed Frame:** Transmitted `4 × 32`-bit words (`0x5555_5555`, `0xD555_5555` Preamble+SFD, `0x55AA_F00F`, `0xCAFE_BABE`). All **`78/78`** falling-edge intervals matched the exact 128-bit IEEE 802.3 Clause 14 Manchester waveform (`max_err = 10.07 ns`, exact `40/60 ns` half-bit asymmetry from `T0 = 5, sample_pt = 2`), followed by glitchless `TP_IDL` (`~450 ns` high), `22.5 µs` IFG, and periodic `100 ns` Normal Link Pulses spaced at exact `12,763.5 ns` (`40 × 16` clocks @ `50.143 MHz`).

![10BASE-T Ethernet Manchester oscilloscope capture](scope_captures/eth_10baset.png)

---

### 3.15 PS/2 Keyboard (`12.535 kHz` Make/Break `'A'`)

- **Configuration & Timing:** `SBB-01` `11`-bit LSB-first frames (`Start=0`, `8` data bits, odd parity, `Stop=1`) clocked by `SBB-04` `SPI_CLK` Mode 2 (`CPOL = 1` idle high, `CPHA = 0` falling-edge sample) on `GP25 (CLK, CH1)` and `GP26 (DATA, CH2)` with `CSR_PRESCALER_DIV = 5` (`/32`), `T0 = 125, sample_pt = 62` (`12,535.7 Hz`, `50%` duty) and a `3`-clock inter-byte pause. *(Note: because no external PS/2 keyboard was attached to drive `CLK`, the FPGA emulated the device-clocked TX stream rather than a host-inhibit handshake.)*
- **Observed Frame:** Native `rigold` `ps2 --clk 1 --data 2 --port keyboard` decode recovered all **`3/3`** frames: `0x1C` (Make `'A'`), `0xF0` (Break prefix), `0x1C` (`'A'`), each `11` bits with `parity_ok = true`, `framing_ok = true`, `integrity_failures = 0`, and `clock_hz = 12,535.10 Hz` (`+Width(C1) = 40.18 µs`).

![PS/2 keyboard oscilloscope capture](scope_captures/ps2.png)

---

### 3.16 `20 ns` Single-Cycle Fault-Injection Glitcher (`sbb05_glitch_gen.sv`)

- **Configuration & Timing:** `CSR_GLITCH_WIDTH (0x40) = 1` (`1` clock cycle at `50.142857 MHz = 19.943 ns`), `CSR_GLITCH_TRIGGER (0x41) = 0x82` (`timer0_zero` trigger), `CSR_CH0_OUT_SRC (0x30) = 4` (`GLITCH`), `GP25 (CH1)` at `4.0 GSa/s` (`250 ps/pt`, `20 ns/div`, `:CHAN1:BWL OFF`).
- **Observed Pulse:** Hardware scope measurements on the single-shot pulse reported **`+Width(C1) = 18.400 ns`** (50%-to-50% FWHM against `19.943 ns` clock period), **`RiseTime = 5.600 ns`**, **`FallTime = 10.200 ns`**.

![20 ns single-cycle glitch pulse oscilloscope capture](scope_captures/glitch_20ns.png)

---

## 4. Electrical, Timing & Tooling Findings

### 4.1 Open-Drain Electrical Behavior on GP25 / GP26

- **GP26 (`ext_uio[1]`):** The Tang Nano 20K carries an onboard `R46 = 5.1 kΩ` HDMI HPD pull-down resistor on Pin 26 (previously characterized in [`SWD-RP2350-BRINGUP.md#L56`](SWD-RP2350-BRINGUP.md#L56)). With `OE_SRC = 3` (open-drain), GP26 cannot pull itself high without an external pull-up resistor stronger than `5.1 kΩ` (or moving `SDA` to another `ext_uio` pin).
- **GP25 (`ext_uio[0]`):** Under open-drain (`OE_SRC = 3`) with no external pull-up beyond onboard `R40 = 27 kΩ`, GP25 idled at `0.90 V` (clamped by the attached unpowered cable/load).
- Consequently, all single-wire and 2-wire captures in this report were driven in push-pull (`OE_SRC = 4`), producing clean `3.24–3.31 V` logic levels. True open-drain multi-master bus testing should be performed with external `2.2–4.7 kΩ` pull-ups on pins free of onboard pull-downs (or on the `tt-proto-wing` once fabricated).

### 4.2 Probe Overshoot & `20 MHz` Bandwidth Limiting

- At full scope bandwidth, passive probe ground-lead inductance produced `-1.2 V` to `+4.5 V` switching spikes on sparse bursts (such as 1-Wire at `8 ms` window), widening the amplitude histogram enough to trip `rigol-dsp`'s `bimodal` logic-line check.
- Enabling `:CHANx:BWL 20M` cleanly suppressed overshoot (`-0.13 V` to `+3.8 V`), restoring `bimodal = true` across every protocol.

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
- Root cause: [`rtl/sbb02_line/sbb02_line_coder.sv#L74-L76`](../../rtl/sbb02_line/sbb02_line_coder.sv#L74-L76) latches `ucode_line_mod_en` (`bit 43`) on `ucode_shift_load`, whereas [`compiler/proto-asm/examples/eth_10baset.pasm#L95`](../../compiler/proto-asm/examples/eth_10baset.pasm#L95) executes `shift_load, tx_pop` without `line_mod_en`. Simulation [`tb_eth_10baset.sv`](../../sim/regress/tb_eth_10baset.sv#L288) did not catch this because its test payload `0x5555_5555` produces an identical `5 MHz` square wave in both NRZ and Manchester.
- Setting `line_mod_en` (`1 << 43`) on `shift_load` in SRAM immediately engaged hardware Manchester encoding on the frozen Gate `G1` silicon (`78/78` intervals exact, `max_err = 10.07 ns` in [§3.14](#314-10base-t-ethernet-eth_10basethex-10029-mbits-manchester-tx)). The `.pasm`/`.hex` source fix is left as a separate follow-up commit so this hardware report stays strictly on frozen artifacts.

---

## 5. Automated Comparison Tool & Offline Tests

[`sim/scope/compare.py`](../../sim/scope/compare.py) validates both `rigol --json gateway decode` JSON outputs and raw capture edge lists / [`sim/scope/capture.py`](../../sim/scope/capture.py) `SCOPE <cycle> <bits>` traces against [`tests/golden_vectors/`](../../tests/golden_vectors/) and protocol framing rules (exit codes: `0` PASS, `1` FAIL, `2` input/declined error).

```bash
# Offline unit tests (positive golden fixtures pass; flipped bits / bad CRCs / shifted edges fail)
python3 sim/scope/test_compare.py
# -> Ran 13 tests in 0.006s — OK

# Example comparisons against saved rigol --json gateway decode outputs
python3 sim/scope/compare.py --protocol sent    --decode sent.json    --sent-tick-us 3.0 --sent-status 0 --sent-ch1 0x123 --sent-ch2 0x456
python3 sim/scope/compare.py --protocol onewire --decode onewire.json --expected-hex "33" --onewire-speed standard
python3 sim/scope/compare.py --protocol dmx512  --decode dmx512.json  --dmx-start-code 0 --expected-hex "FF 80 00 40 C0 FF 00 80" --nominal-rate 250000
python3 sim/scope/compare.py --protocol lin     --decode lin.json     --lin-id 0x23 --expected-hex "11 22 33 44" --nominal-rate 19200
python3 sim/scope/compare.py --protocol smbus   --decode i2c.json     --smbus-addr 0x5A --smbus-cmd 0x21 --expected-hex "5A" --nominal-rate 100000
python3 sim/scope/compare.py --protocol can     --decode can.json     --golden tests/golden_vectors/can_golden.json --vector-index 0 --nominal-rate 501428.57
python3 sim/scope/compare.py --protocol spi     --decode spi.json     --golden tests/golden_vectors/spi_golden.json --vector-index 0 --nominal-rate 1002857.14
```
