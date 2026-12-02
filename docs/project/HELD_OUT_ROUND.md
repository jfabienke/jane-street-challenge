# ProtoSeq Sealed-Draw Held-Out Protocol Round

To provide tamper-proof evidence of true architectural flexibility on **frozen Gate `G1` RTL (`18493a2`, `git diff 18493a2 HEAD -- rtl/` empty)** and the hardened **`4x4 @ 60 MHz` IHP SG13CMOS5L** post-P&R ASIC gate-level netlist, we pre-register a 24-protocol pool **before** drawing 8 protocols via a **future League of Entropy `drand` public randomness beacon round**.

## 1. Pre-Registration & Cryptographic Commitment

- **Frozen RTL anchor:** `18493a2` (`git diff 18493a2 HEAD -- rtl/` must remain empty throughout)
- **Canonical pool file:** [`docs/project/HELD_OUT_POOL.json`](HELD_OUT_POOL.json) (24 distinct real-world protocols with **zero overlap** with ProtoSeq's existing 36 protocols; all 24 backed by official `libsigrokdecode` / `sigrok-cli` decoders)
- **Randomness beacon:** League of Entropy `drand` mainnet (`chain_hash = 8990e7a9aaed2ffed73dbd7092123d6f289930540d7651336225dc172e51b2ce`)
- **Pre-committed future round:** **`6692565`** (scheduled emission: **`2026-12-02T10:39:30Z`**, strictly *after* this pre-registration commit is pushed to GitHub)
- **Selection algorithm:** Unbiased Fisher-Yates draw of **8 protocols** seeded by `SHA-256(pool_sha256 || drand_randomness || step)` implemented in [`scripts/held_out_draw.py`](../../scripts/held_out_draw.py)
- **Independent judge verification:**
  ```bash
  curl -sS https://api.drand.sh/public/6692565   # confirm BLS-signed randomness
  python3 scripts/held_out_draw.py --verify      # confirm exact 8 drawn protocols
  git diff 18493a2 HEAD -- rtl/                  # confirm zero RTL edits
  ```

## 2. Pre-Registered 24-Protocol Pool & Predictions (Committed Prior to Round `6692565`)

| # | ID | Protocol | Official `sigrok` Decoder | Pre-Draw Prediction | Rationale |
|---:|---|---|---|---|---|
| 1 | `dali` | DALI (IEC 62386 Lighting) | `dali` | **FIT** | `SBB-02` Manchester + `SBB-01` 16b/8b shifter |
| 2 | `dsi` | DSI Lighting (Tridonic) | `dsi` | **FIT** | `SBB-02` Manchester + `SBB-01` 9b shifter |
| 3 | `ir_rc6` | Philips RC-6 IR | `ir_rc6` | **FIT** | `SBB-03` leader/trailer + `SBB-02` Manchester |
| 4 | `microwire` | National Microwire (93C46 EEPROM) | `microwire` | **FIT** | `SBB-04` active-high CS/SK + `SBB-01` variable MSB shifter |
| 5 | `avr_pdi` | Atmel/Microchip AVR PDI | `avr_pdi` | **FIT** | `SBB-04` `spi_sck` + `SBB-01` 12-bit LSB shifter |
| 6 | `swim` | STM8 SWIM Debug Bus | `swim` | **FIT** | `SBB-03` pulse-width loop + `SBB-04` BiDi pin |
| 7 | `nes_gamepad` | Nintendo NES/SNES Gamepad | `nes_gamepad` | **FIT** | `SBB-04` LATCH/CLK + `SBB-01` shifter |
| 8 | `max7219` | Maxim MAX7219/7221 LED Driver | `max7219` | **FIT** | `SBB-01` 16-bit MSB shifter + `SBB-04` CS/SCK |
| 9 | `tlc5620` | TI TLC5620 4-Ch 8-Bit DAC | `tlc5620` | **FIT** | `SBB-01` 11-bit MSB shifter + `SBB-04` LOAD/LDAC |
| 10 | `dcf77` | DCF77 Atomic Timecode | `dcf77` | **FIT** | `SBB-05` prescaler + `SBB-03` PWM loop |
| 11 | `ssi32` | SSI 32-Bit Rotary Encoder | `ssi32` | **FIT** | `SBB-04` CPOL=1 `spi_sck` + `SBB-01` 32b shifter |
| 12 | `tdm_audio` | TDM Multi-Channel Audio | `tdm_audio` | **FIT** | `SBB-04` FSYNC/BCLK + `SBB-01` chained slots |
| 13 | `sdcard_spi` | SD Card SPI Mode (CMD + HW CRC-7) | `sdcard_spi` | **FIT** | `SBB-01` hardware 7-bit Galois CRC + SPI Mode 0 |
| 14 | `usb_pd_bmc` | USB Power Delivery BMC (300 kbps) | `usb_power_delivery` | **FIT** | `SBB-02` BMC + `SBB-01` CRC-32 + chained TX |
| 15 | `flexray` | FlexRay Automotive Bus | `flexray` | **FIT** | `SBB-01` chained TX + HW CRC-11/24 + `SBB-05` timer |
| 16 | `em4100` | RFID EM4100 (64-Bit Manchester) | `em4100` | **FIT** | `SBB-02` Manchester + `SBB-01` 2×32b auto-chain |
| 17 | `morse` | ITU Morse Code (CW/OOK) | `morse` | **FIT** | `SBB-01` 1T-quantized shift stream + `SBB-05` Timer0 |
| 18 | `sda2506` | Siemens SDA 2506-5 EEPROM | `sda2506` | **FIT** | `SBB-01` LSB-first shifter + `SBB-04` CE/CLK |
| 19 | `x2444m` | Xicor X2444M/P NOVRAM | `x2444m` | **FIT** | `SBB-04` active-high CE/SK + `SBB-01` 8b/16b shifter |
| 20 | `miller_rfid` | Modified Miller Coding (NFC/RFID) | `miller` | **FIT** | `SBB-01` half-bit stream / `SBB-03` 2-state FSM |
| 21 | `qi_wpc` | Qi Wireless Power (2 kbps Biphase) | `qi` | **FIT** | `SBB-02` BMC + `SBB-01` 11-bit frames |
| 22 | `stepper_motor` | Stepper Motor Step/Dir Controller | `stepper_motor` | **FIT** | `SBB-05` dynamic Timer0 reload + `SBB-04` STEP/DIR |
| 23 | `gpib_ieee488` | IEEE-488 GPIB Parallel Bus | `ieee488` | **REFUSAL** | Requires 16 bidirectional I/O pins (`uio[7:0]` = 8 pins) |
| 24 | `z80_bus` | Zilog Z80 Parallel CPU Bus | `z80` | **REFUSAL** | Parallel address+data bus exceeds 8-pin `uio[7:0]` pad count |

## 3. Sealed Draw Result (Populated After Round `6692565` Emission)

- **Pre-registration commit:** `626a316` (pushed to `origin/main` at `2026-12-02T10:38:43Z`, when `drand` mainnet was at round `6692563`)
- **Target `drand` round:** `6692565` (emitted `2026-12-02T10:39:30Z`)
- **`pool_sha256`:** `b04f09fc4852fca3efd93076a2d27d66d938487a2875bb1fbe6a6ae35e75f0cf`
- **`drand` randomness:** `26ad4d33d66feaa7704bdeb3c260d718ebe9f9e7fc19c4245a0505cab2493dc3`
- **Sealed draw artifact:** [`docs/project/HELD_OUT_DRAW.json`](HELD_OUT_DRAW.json) (`python3 scripts/held_out_draw.py --verify`)

| Rank | ID | Protocol | SRAM | `Timing_cert` | SV Bench | `4x4` GL cocotb | Independent `sigrok-cli` Decode |
|---:|---|---|---:|:---:|:---:|:---:|---|
| 1 | `tdm_audio` | TDM Multi-Channel Audio | `34/256` | **CERTIFIED** (`+16 clks`) | `tb_tdm_audio` **PASS** | `test_tdm_audio_gl` **PASS** | `tdm_audio`: `Channel 1: 1234`, `Ch2: 5678`, `Ch3: 9abc`, `Ch4: def0` |
| 2 | `sda2506` | Siemens SDA 2506-5 EEPROM | `34/256` | **CERTIFIED** (`+12 clks`) | `tb_sda2506` **PASS** | `test_sda2506_gl` **PASS** | `sda2506`: `addr: 2A`, `CB: 01`, `data: A5`, `Write to 2A: A5` |
| 3 | `swim` | STM8 SWIM Debug Bus | `30/256` | **CERTIFIED** (`+20 clks`) | `tb_swim` **PASS** | `test_swim_gl` **PASS** | `swim`: `synchronization frame`, `start`, `0x00`, `ack`, `system reset` |
| 4 | `morse` | ITU Morse Code (CW/OOK) | `20/256` | **CERTIFIED** (`+50 clks`) | `tb_morse` **PASS** | `test_morse_gl` **PASS** | `morse`: `s`, `o`, `s`, `sos` |
| 5 | `dsi` | DSI Lighting (Tridonic) | `27/256` | **CERTIFIED** (`+37 clks`) | `tb_dsi` **PASS** | `test_dsi_gl` **PASS** | `dsi`: `Startbit: 1`, `Data: A5`, `Level: 64%` (SBB-02 HW Manchester) |
| 6 | `qi_wpc` | Qi Wireless Power (2 kbps BMC) | `20/256` | **CERTIFIED** (`+20 clks`) | `tb_qi_wpc` **PASS** | `test_qi_wpc_gl` **PASS** | `qi`: `01`, `c8`, `c9`, `Signal Strength: 200`, `Checksum OK` |
| 7 | `sdcard_spi` | SD Card SPI Mode (+ HW CRC-7) | `55/256` | **CERTIFIED** (`+13 clks`) | `tb_sdcard_spi` **PASS** | `test_sdcard_spi_gl` **PASS** | `spi,sdcard_spi`: `CMD0 (GO_IDLE_STATE)` + `R1: 0x01`, `CMD16 (512B)` + `R1: 0x00` (live SBB-01 HW CRC-7) |
| 8 | `microwire` | National Microwire (93C46) | `40/256` | **CERTIFIED** (`+16 clks`) | `tb_microwire` **PASS** | `test_microwire_gl` **PASS** | `microwire`: `Start bit`, `SI cmd9=0b110000101`, `SO16=0xBEEF` |

## 4. Independent Third-Party `sigrok-cli` Cross-Check Suite (29 / 29 PASS) & Live `4x4` GL Scope Captures (8 / 8 PASS)

To eliminate self-authored-decoder circularity across both the held-out round and live hardware captures, [`scripts/verify_sigrok.py`](../../scripts/verify_sigrok.py) runs **29 independent official `libsigrokdecode` (`sigrok-cli`) proofs** in CI (`.github/workflows/test.yaml`, job `sigrok-and-held-out`):

- **Track A (8/8 Held-Out Sealed-Draw RTL Waveforms):** Compiles and simulates all 8 drawn benches on frozen Gate `G1` RTL (`18493a2`) and asserts bit-exact `sigrok-cli` decodes across all 8 protocols above.
- **Track B (21/21 Live `4x4` Post-P&R GL Rigol MHO954 Scope Captures):** Thresholds real analog oscilloscope `.csv` captures in `docs/hardware/scope_captures/` at `1.65 V` and verifies exact `sigrok-cli` decodes for `uart`, `spi_mode0`, `i2c_400khz`, `smbus`, `dmx512`, `lin`, `onewire`, `ps2`, `can`, `mdio`, `ws2812b`, `iso7816`, `modbus_rtu`, `midi`, `wiegand26`, `apa102`, plus **5/8 held-out protocols directly off real oscilloscope hardware captures (`swim`, `morse`, `dsi`, `qi_wpc`, `sdcard_spi`)**.
- **Live `4x4` Post-P&R GL Hardware Captures (8/8 PASS):** All 8 drawn protocols (`tdm_audio`, `sda2506`, `swim`, `morse`, `dsi`, `qi_wpc`, `sdcard_spi`, `microwire`) were captured live on the Tang Nano 20K running `fpga/build/proto_emu_tangnano20k_gl.fs` (`4x4` post-P&R ASIC netlist) + Rigol MHO954 (see [`SCOPE-VERIFICATION.md` §8](../hardware/SCOPE-VERIFICATION.md#8-sealed-draw-held-out-round-drand-round-6692565-live-4x4-gl-hardware-verification-2026-12-02-append-only), expanding the live corpus to `43/43` PASS).
- **Machine-readable report:** [`docs/project/SIGROK_VERIFICATION.json`](SIGROK_VERIFICATION.json)
- **Interactive zero-install viewer (43/43 live scope traces):** [`docs/viewer/index.html`](../viewer/index.html)
