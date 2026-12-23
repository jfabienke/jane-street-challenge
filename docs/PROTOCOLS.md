# Verified protocols and line-coding modes

The full evidence table behind the [README](../README.md), followed by walkthroughs of selected programs.

[Compare implementation depth and evidence for each profile](project/PROTOCOL_DEPTH.md)

The **62 numbered rows** count profiles, including different ways to use the same protocol. The [OCaml compiler](../compiler/proto-dsl/) also defines the symbol trigger and two USB host profiles, for **65 specifications**. Three specs (`uart_tx`, `lin_2_2` and `dmx512`) have no committed `.hex` image. The build reproduces all **62 committed images** byte for byte and checks each one for [control-flow and timing errors](reviews/TIMING_CERTIFICATES.md).

The [58 FPGA scope traces](hardware/SCOPE-VERIFICATION.md) include the symbol trigger. The [39 independent decoder checks](../scripts/verify_sigrok.py) cover 21 measured traces and 18 simulated waveforms. Live physical USB 1.1/2.0 interoperability on the Tang Nano 20K (`60 MHz`, frozen `G1` RTL, zero external ICs) is recorded in [Cut-Off Cable Hardware Testing](hardware/CUT-CABLE-TESTING.md) — covering 7 live macOS device enumerations (LS/FS HID Mouse, CDC-ACM, HID Keyboard, MSC, MIDI 1.0, Vendor Bulk) and live Zero-IC Host mode enumerating a real `05E3:0610` USB 2.0 Hub + `PID_PRE` `04D9:0006` Keyboard with live LED control and `EP 1 IN` polling. Physical Ethernet interoperability on the [Wing](../hardware/tt-proto-wing/README.md) remains open.

## Baseline protocols (1–16)

| # | Protocol or mode | Rate or setting | Words | Evidence |
|---:|---|---|---:|---|
| 1 | UART TX / RX | Up to 3.125 Mbaud | 7 | RTL framing & loopback; live Tang Nano 20K DREQ-paced TX (`328/328`B) & RX FIFO (`52/52`B + overflow) via Pin 25; MHO954 scope verified `115200` 8N1 (`[0x55, 0x41, 0x00, 0xFF]`, `+0.000%`, `1.0 ns` pp jitter). [RTL](../sim/regress/tb_fpga_uart_loopback.sv) · [FPGA](../fpga/README.md#27-staging-fifos--dma-verification) · [Scope](hardware/SCOPE-VERIFICATION.md#36-uart-115200-8n1-uart_goldenjson) |
| Mode | IrDA SIR over UART | 115.2 kbit/s tested | — (CSR) | Full-core RTL & `4x4` GL (`CSR_LINE_MOD_CONFIG` over UART); live Tang Nano 20K (`4/4`B) and MHO954 scope decode (`1.694 µs` 3/16 pulse, `0` errs). [RTL](../sim/regress/tb_proto_core.sv#L1527) · [Scope](hardware/SCOPE-VERIFICATION.md#37-irda-sir-115200-316-bit-active-low-pulse) |
| 2 | SPI flash | Modes 0–3, up to 12.5 MHz | 13 | RTL checks all 4 modes + flash model (`0x9F`/`0x03`); OCaml `spi_flash` matches `.hex` bit-for-bit; live Tang Nano 20K + MHO954 Mode 0 capture (`1.003 MHz`, `[0x03, 0x00, 0x1A]`, `0.000%`). [RTL](../sim/regress/tb_spi_flash.sv) · [Scope](hardware/SCOPE-VERIFICATION.md#39-spi-mode-0-spi_goldenjson-vector-0) · [Watch the 28-second chip flythrough](architecture/protoseq-silicon.mp4) |
| 3 | I²C EEPROM write | 100 / 400 kHz | 198 | Straight-line `i2c_eeprom` OCaml spec matches `.hex` bit-for-bit; RTL 24LC64 model (`DE AD BE EF` @ `0x0010`); MHO954 Fast-Mode `397.96 kHz` (`-0.001%`, push-pull). [RTL](../sim/regress/tb_i2c_eeprom.sv) · [Scope](hardware/SCOPE-VERIFICATION.md#311-i²c-fast-mode-400-khz-eeprom-i2c_eepromhex) |
| 4 | SMBus 2.0 + PEC | 100 kHz | 131 | OCaml `smbus_pec_write` bit-exact `.hex`; RTL write + CRC-8 + NACK + bad-PEC tests; MHO954 `100.085 kHz` `0x5A` write `[0x21, 0x5A, 0x7B]`, PEC residue `0x00` (push-pull). [RTL](../sim/regress/tb_smbus.sv) · [Scope](hardware/SCOPE-VERIFICATION.md#35-smbus-20--pec-0x5a-write-byte) |
| 5 | Dallas / Maxim 1-Wire | Standard / Overdrive | 74 | OCaml `onewire_master` bit-exact `.hex`; RTL `READ_ROM` (`0x33`) + 64-bit Dallas CRC-8; MHO954 `480.07 µs` standard Reset + `0x33` (push-pull). [RTL](../sim/regress/tb_onewire.sv) · [Scope](hardware/SCOPE-VERIFICATION.md#32-dallas--maxim-1-wire-onewire_masterhex) |
| 6 | DMX512-A | 250 kbaud | 7 | OCaml `dmx512` kernel; RTL checks BREAK, MAB, start code, and 16 channels; MHO954 `92.00 µs` BREAK, `12.01 µs` MAB, `250.000 kbaud` (`+0.000%`), 8-ch RGBW (`0` errs). [RTL](../sim/regress/tb_dmx512.sv) · [Scope](hardware/SCOPE-VERIFICATION.md#33-ansi-e111-dmx512-a-8-channel-rgbw-universe) |
| 7 | LIN 2.2A | 19.2 kbaud | 7 | OCaml `lin_2_2` kernel; RTL checks break, sync, PID, 4 data bytes, and enhanced checksum; MHO954 `19,207.1 Hz` (`+0.037%`), `13.00`-bit Break, `0x55`, `PID=0xA3`, `[0x11..0x44]`, `0xB1`. [RTL](../sim/regress/tb_lin.sv) · [Scope](hardware/SCOPE-VERIFICATION.md#34-lin-22a-id--0x23) |
| 8 | SAE J2716 SENT | 3 µs tick | 191 | OCaml `sent_frame` bit-exact `.hex`; RTL + MHO954 verified `3.0000 µs` tick (`-0.001%`, `max_err = 8.8 ns`), `Ch1=0x123`, `Ch2=0x456`, `CRC-4=0x8`. [RTL](../sim/regress/tb_sent.sv) · [Scope](hardware/SCOPE-VERIFICATION.md#31-sae-j2716-sent-sent_framehex) |
| 9 | CAN 2.0A / 2.0B | Up to 1 Mbit/s | 254 | OCaml `can_2_0b` bit-exact `.hex`; RTL, `4x4` GL cocotb, RP2350 PIO (`501.4 kbit/s` & `1.003 Mbit/s` `FRAME_OK`), and MHO954 Vec 0 (`0x123`, `1` stuff bit) & Vec 1 (`0x7FF`, `7` stuff bits). [RTL](../sim/regress/tb_proto_core.sv) · [PIO](../sim/regress/tb_rp2350_pio_can.sv) · [Scope](hardware/SCOPE-VERIFICATION.md#38-can-20b-can_goldenjson-vectors-0--1) |
| 10 | 10BASE-T Ethernet | 10 Mbit/s | 111 | OCaml `eth_10baset` bit-exact `.hex`; RTL + `4x4` GL + offline TLS 1.3 HTTPS loopback; MHO954 (`4 GSa/s`) verified `78/78` Clause 14 Manchester intervals at `10.029 Mbit/s` (`max_err = 0.22 ns`) + `TP_IDL` + `100 ns` NLP. [RTL](../sim/regress/tb_eth_10baset.sv) · [HTTPS](#an-https-request-over-emulated-10base-t) · [Scope](hardware/SCOPE-VERIFICATION.md#314-10base-t-ethernet-eth_10basethex-10029-mbits-manchester-tx) · [Watch Rust, Pico PIO and the ASIC (59 s)](https://protoseq.arqitekta.com/watch/ethernet) |
| 11 | USB 1.1 low-speed | 1.5 Mbit/s | 48 | Post-G1; OCaml `usb_ls` bit-exact `.hex`; RTL + `4x4` GL SETUP/DATA0/EOP/ACK; MHO954 verified `35/35` NRZI+6-ones+SE0 intervals (`1.500 Mbit/s`, `max_err = 16.72 ns`, single-leg `D-`). [RTL](../sim/regress/tb_usb_ls.sv) · [Scope](hardware/SCOPE-VERIFICATION.md#312-usb-11-low-speed-usb_lshex-1500-mbits) · [Watch the 35-second USB flythrough with VLIW overlay](architecture/protoseq-usb.mp4) ([Wing Rev A profile](../sim/flythrough/README.md#usb-low-speed)) |
| 12 | Arm SWD (`ADIv5.2`) | Up to 8.36 MHz (FPGA) | 106 | Post-G1; OCaml `swd` bit-exact `.hex`; RTL + `4x4` GL OK/WAIT/FAULT/parity; live Tang Nano → Metro RP2350 read `DPIDR = 0x4C013477` (`1,000/1,000` clean up to `8.357 MHz`); MHO954 host `0xA5` TX + turnaround. [RTL](../sim/regress/tb_swd.sv) · [RP2350](hardware/SWD-RP2350-BRINGUP.md) · [Scope](hardware/SCOPE-VERIFICATION.md#310-arm-swd-host-tx-target-detached) |
| 13 | IEEE 1149.1 JTAG | Up to 10 MHz | 38 | Post-G1; OCaml `jtag` bit-exact `.hex`; RTL + `4x4` GL TAP walk & IDCODE; MHO954 verified `43` TCK (`993.85 kHz`), 5× TLR, 32b `Shift-DR`, `run_test_idle`. [RTL](../sim/regress/tb_jtag.sv) · [Scope](hardware/SCOPE-VERIFICATION.md#62-new-captures-summary-1735-19-additional-protocols) |
| 14 | PS/2 keyboard / aux | 10–16.7 kHz | 46 | Post-G1; OCaml `ps2` bit-exact `.hex`; RTL + `4x4` GL host/device & parity fault; MHO954 (`12,535.1 Hz` device-clock TX) decoded `3/3` frames `[0x1C, 0xF0, 0x1C]`, `0` errs. [RTL](../sim/regress/tb_ps2.sv) · [Scope](hardware/SCOPE-VERIFICATION.md#315-ps2-keyboard-12535-khz-makebreak-a) |
| 15 | USB 1.1 / 2.0 full-speed | 12 Mbit/s @ 48 MHz | 52 | Post-G1; OCaml `usb_fs` bit-exact `.hex`; RTL + `4x4` GL SETUP/DATA0/8-clk SE0/ACK; MHO954 verified `34/34` NRZI+6-ones+SE0 intervals (`12.536 Mbit/s`, `max_err = 0.64 ns`). [RTL](../sim/regress/tb_usb_fs.sv) · [Scope](hardware/SCOPE-VERIFICATION.md#313-usb-11--20-full-speed-usb_fshex-12536-mbits) |
| 16 | I²C looped page write | 100 / 400 kHz | 81 | Compact looped variant (`i2c_eeprom_looped`, `59%` smaller than straight-line #3); OCaml spec matches `.hex` bit-for-bit; verified on 24LC64 RTL bench. [RTL](../sim/regress/tb_i2c_eeprom.sv) · [OCaml](../compiler/proto-dsl/lib/specs.ml) |

## Post-freeze 20/20 expansion census (17–36)

All 20 pre-registered post-freeze protocols below were added with **zero edits to `rtl/`** (`git diff 18493a2 HEAD -- rtl/` empty), specified in typed OCaml ([`specs_wave1.ml`](../compiler/proto-dsl/lib/specs_wave1.ml), [`specs_wave2.ml`](../compiler/proto-dsl/lib/specs_wave2.ml), [`specs_wave3.ml`](../compiler/proto-dsl/lib/specs_wave3.ml)) with bit-for-bit `.hex` match, certified (`0` violations) by `Timing_cert`, and verified on both RTL (`sim/regress/`) and the hardened `4x4` `GATES=yes` netlist (`tinytapeout/test/test.py`), plus live Rigol MHO954 scope captures for all 18 wire-driving protocols ([§6 gallery](hardware/SCOPE-VERIFICATION.md#6-post-freeze-expansion--jtag-hardware-verification-2026-11-22-append-only)):

| # | Protocol | Rate or setting | Words | Evidence (OCaml bit-exact · RTL · `4x4` GL · Live MHO954 Scope) |
|---:|---|---|---:|---|
| 17 | **IEEE 802.3 MDIO (Clause 22)** | 1–3.125 MHz MDC | 53 | RTL + `4x4` GL (PHY Read `0x2000` + `NO_ACK`); MHO954 `mdio`: `32b` preamble + Read `PHY=5, REG=2` (`64` MDC @ `993.4 kHz`, PHY detached). [RTL](../sim/regress/tb_mdio.sv) · [Scope](hardware/scope_captures/mdio.png) |
| 18 | **HDLC / SDLC (5-ones stuffed)** | 1–3.125 Mbit/s | 74 | RTL + `4x4` GL (`0x7E` SYNC + 5-ones stuffing + CRC-16-CCITT); MHO954 `flux`: `15/15` intervals (`0xA5FF_3C7E`, FCS `0xD94C`, `RMS = 5.17 ns`). [RTL](../sim/regress/tb_hdlc.sv) · [Scope](hardware/scope_captures/hdlc.png) |
| 19 | **WS2812B / SK6812** | 800 kHz PWM | 30 | RTL + `4x4` GL (`420/840 ns` + `>50 µs` LOW latch); MHO954 `flux`: `23/23` intervals (`0xAA5533`, **`max_err = 0.79 ns`**). [RTL](../sim/regress/tb_ws2812b.sv) · [Scope](hardware/scope_captures/ws2812b.png) |
| 20 | **DShot600 ESC** | 600 kbps PWM | 23 | RTL + `4x4` GL (`37.5%/75%` duty + XOR CRC + `>=20 µs` dead time); MHO954 `flux`: `15/15` intervals (`0x831A`, **`max_err = 0.77 ns`**). [RTL](../sim/regress/tb_dshot600.sv) · [Scope](hardware/scope_captures/dshot600.png) |
| 21 | **MDIO Clause 45 (Extended PHY)** | 1–3.125 MHz MDC | 68 | RTL + `4x4` GL (Address → Write → Read); MHO954 `mdio`: `2/2` back-to-back frames (`128` MDC: Addr `0x1234` + Write `0xCAFE`). [RTL](../sim/regress/tb_mdio_c45.sv) · [Scope](hardware/scope_captures/mdio_c45.png) |
| 22 | **MIL-STD-1553B** | 1.0 Mbit/s Manchester II | 39 | RTL + `4x4` GL (Cmd `+1.5T/-1.5T` & Data `-1.5T/+1.5T` sync + odd parity); MHO954 `flux`: `12/12` intervals (`0x2C61`, **`max_err = 0.35 ns`**). [RTL](../sim/regress/tb_mil1553.sv) · [Scope](hardware/scope_captures/mil1553.png) |
| 23 | **Philips I²S Audio** | 1.0 MHz BCLK (16b stereo) | 46 | RTL + `4x4` GL (1-BCLK Philips LRCK lead, full-duplex); MHO954 `spi` (`17b`): `L = 0x5A3C`, `R = 0xC3A5` (`34` BCLK @ `987.3 kHz`). [RTL](../sim/regress/tb_i2s_audio.sv) · [Scope](hardware/scope_captures/i2s_audio.png) |
| 24 | **NEC IR Remote** | `T = 562.5 µs` pulse-dist | 47 | RTL + `4x4` GL (TX + `Timer1` `1.5T` RX); MHO954 `flux`: `33/33` intervals (`9.0/4.5 ms` leader + `0xBA45_FF00` + stop, `-12 ppm`). [RTL](../sim/regress/tb_nec_ir.sv) · [Scope](hardware/scope_captures/nec_ir.png) |
| 25 | **Philips RC-5 IR** | 14b Manchester | 27 | RTL + `4x4` GL (TX + self-clocked Manchester RX); MHO954 `flux`: `10/10` intervals (`0x394C`, **`max_err = 9.12 ns`**). [RTL](../sim/regress/tb_rc5_ir.sv) · [Scope](hardware/scope_captures/rc5_ir.png) |
| 26 | **ISO/IEC 7816-3 Smartcard (`T=0`)** | 9600 bps 8E2 | 43 | RTL + `4x4` GL (open-drain TX + guard-time NACK + ATR RX); MHO954 `uart` (`8E`): `[0x00, 0xA4, 0x04, 0x00]` @ `9,600.0 Hz`, `0` errs (PP `OE=4`). [RTL](../sim/regress/tb_iso7816.sv) · [Scope](hardware/scope_captures/iso7816.png) |
| 27 | **Modbus RTU (RS-485)** | 19.2 kbaud + `DE` + `T3.5` | 56 | RTL + `4x4` GL (`DE` gating + hardware CRC-16-IBM RX); MHO954 `uart`: `[0x01, 0x03, 0x40, 0x21]` @ `19,200.0 Hz` + live `DE` gate on CH2. [RTL](../sim/regress/tb_modbus_rtu.sv) · [Scope](hardware/scope_captures/modbus_rtu.png) |
| 28 | **MIDI (`31.25 kbps`)** | 31,250.0 bps (`0 ppm`) | 33 | RTL + `4x4` GL (full-duplex MIDI OUT/IN + Running Status); MHO954 `uart`: `[0x90, 0x3C, 0x7F, 0x40]` @ exact `31,250.0 Hz` (`+0.000%`). [RTL](../sim/regress/tb_midi.sv) · [Scope](hardware/scope_captures/midi.png) |
| 29 | **SPI Target (Mode 0 Responder)** | External `SCLK` + `CS#` | 36 | RTL + `4x4` GL (`SHIFT_CLK_PIN` external clock, Hi-Z `MISO` when `CS#=1`; target-only responder requires external master). [RTL](../sim/regress/tb_spi_target.sv) |
| 30 | **I²C Target (7-bit Responder)** | External `SCL` + HFT match | 106 | RTL + `4x4` GL (`sbb01_hft_filter` address match `0x50` ACK / `0x33` NACK, open-drain Write & Read; target-only responder). [RTL](../sim/regress/tb_i2c_target.sv) |
| 31 | **Arm SWD Read/Write + AP** | Full DP/AP R/W + parity | 140 | RTL + `4x4` GL (54-clock write w/ 1-bit Galois LFSR HW parity); **live Tang Nano → Metro RP2350 ADIv6 Core 0 AHB5 MEM-AP write (`0xCAFEBABE → 0x1337C0DF → 0xCAFEBABE`)** independently confirmed over target USB CDC + MHO954 CH1/CH2 54-clock wire decode (`REQ=0xBB`, `ACK=001`, `PAR=1`). [RTL](../sim/regress/tb_swd_rw.sv) · [RP2350 AP R/W](hardware/SWD-RP2350-BRINGUP.md#7-addendum-2026-11-22-live-adiv6-ahb5-mem-ap-write-independent-target-verification-readback--restoration) · [Scope PNG](hardware/scope_captures/swd_rp2350_ap_write.png) · [Target FW](../firmware/swd-target-rp2350/README.md) |
| 32 | **HDMI-CEC (Arbitrated)** | `100 µs` tick (`37T/8T` Start) | 98 | RTL + `4x4` GL (open-drain + SBB-04 `arb_lost` + ACK/NACK); MHO954: `10/10` bit periods, `Start=3.70 ms`, `Data=0x40`, `EOM=1` (PP `OE=4`). [RTL](../sim/regress/tb_hdmi_cec.sv) · [Scope](hardware/scope_captures/hdmi_cec.png) |
| 33 | **SIA Wiegand-26** | `50 µs` dual-line `D0`/`D1` | 42 | RTL + `4x4` GL (LFSR bit tap + SIA Even/Odd parity); MHO954 dual-channel `flux`: `26/26` pulses (`Fac=0x42, Card=0x1337`), **`0` collisions**. [RTL](../sim/regress/tb_wiegand26.sv) · [Scope](hardware/scope_captures/wiegand26.png) |
| 34 | **APA102 / DotStar** | 3.13–6.25 MHz SPI burst | 17 | RTL + `4x4` GL (128 zero-gap auto-chained clocks); MHO954 `spi`: `16/16` bytes (`0x00000000`, `0xFF3C5AA5`, `0xEF112233`, `0xFFFFFFFF`) @ `3.134 MHz` (`-0.002%`). [RTL](../sim/regress/tb_apa102.sv) · [Scope](hardware/scope_captures/apa102.png) |
| 35 | **DHT22 / AM2302 Sensor** | `20T` start + 40b `Timer1` RX | 55 | RTL + `4x4` GL (host start + presence + 40b `{RH, Temp, Csum}` RX); MHO954: exact `20T` host start **`-Width = 1000.00 µs`** (`+0.06 µs`, sensor detached, PP `OE=4`). [RTL](../sim/regress/tb_dht22.sv) · [Scope](hardware/scope_captures/dht22.png) |
| 36 | **IEC 60958 / S/PDIF BMC** | 6.268 MHz cell (`48.97 kHz`) | 20 | RTL + `4x4` GL (`B` & `W` 3-cell invalid-BMC preambles + even parity); MHO954 `flux`: `41/41` intervals (`128` UI cells, **`max_err = 0.41 ns`**). [RTL](../sim/regress/tb_spdif_bmc.sv) · [Scope](hardware/scope_captures/spdif_bmc.png) |

## Sealed-draw held-out round (`drand` round `6692565`, 37–44)

We committed a 24-protocol pool and a future drand round before selection. The [verification script](../scripts/held_out_draw.py) compares the pool with commit `626a316`, verifies the signed beacon and recomputes all eight ranks. Independent decoders check the resulting waveforms. [Draw and predictions](project/HELD_OUT_ROUND.md)

| # | Protocol | Rate or setting | Words | Evidence (OCaml bit-exact · `Timing_cert` · RTL · `4x4` GL · `sigrok-cli` · Live MHO954 Scope) |
|---:|---|---|---:|---|
| 37 | **TDM Multi-Channel Audio** | 4×16b full-duplex PCM | 34 | RTL + `4x4` GL + `sigrok-cli` (`tdm_audio`: `Ch1: 1234`, `Ch2: 5678`, `Ch3: 9abc`, `Ch4: def0`); MHO954 2-ch capture (`FSYNC` 1-BCLK lead + `BCLK`). [RTL](../sim/regress/tb_tdm_audio.sv) · [Scope](hardware/scope_captures/tdm_audio.png) |
| 38 | **Siemens SDA 2506-5 EEPROM** | LSB-first + `CE#` strobe | 34 | RTL + `4x4` GL + `sigrok-cli` (`sda2506`: `Write to 2A: A5`); MHO954 2-ch capture (`CLK`/`DATA` LSB-first + idle-LOW fallback). [RTL](../sim/regress/tb_sda2506.sv) · [Scope](hardware/scope_captures/sda2506.png) |
| 39 | **STM8 SWIM Debug Bus** | `4 MHz` asymmetric PWM | 30 | RTL + `4x4` GL + `sigrok-cli` (`swim`: `synchronization frame`, `ack`, `system reset`); live MHO954 `.csv` directly decoded by `sigrok-cli`. [RTL](../sim/regress/tb_swim.sv) · [Scope](hardware/scope_captures/swim.png) |
| 40 | **ITU Morse Code (CW/OOK)** | 1T-quantized OOK stream | 20 | RTL + `4x4` GL + `sigrok-cli` (`morse`: `"sos"`); live MHO954 `.csv` directly decoded by `sigrok-cli`. [RTL](../sim/regress/tb_morse.sv) · [Scope](hardware/scope_captures/morse.png) |
| 41 | **DSI Lighting (Tridonic)** | HW Manchester (`pol=1`) | 27 | RTL + `4x4` GL (`SBB-02` Manchester + priority mux stop bits) + live MHO954 `.csv` directly decoded by `sigrok-cli` (`dsi`: `Startbit: 1, Data: A5, Level: 64%`). [RTL](../sim/regress/tb_dsi.sv) · [Scope](hardware/scope_captures/dsi.png) |
| 42 | **Qi Wireless Power (WPC)** | `2 kbps` (`1,998.7 bps`) BMC | 20 | RTL + `4x4` GL (`SBB-05` `/32` prescaler + auto-chained BMC) + live MHO954 `.csv` directly decoded by `sigrok-cli` (`qi`: `Signal Strength: 200, Checksum OK`). [RTL](../sim/regress/tb_qi_wpc.sv) · [Scope](hardware/scope_captures/qi_wpc.png) |
| 43 | **SD Card SPI (+ HW CRC-7)** | Mode 0 + Galois $x^7+x^3+1$ | 55 | RTL + `4x4` GL (live `SBB-01` HW CRC-7 `0x95` + `R1` poll) + live MHO954 `.csv` directly decoded by `sigrok-cli` (`spi,sdcard_spi`: `CMD0`/`CMD16`). [RTL](../sim/regress/tb_sdcard_spi.sv) · [Scope](hardware/scope_captures/sdcard_spi.png) |
| 44 | **National Microwire (`93C46`)** | Active-HIGH `CS`, 9b cmd / 16b RX | 40 | RTL + `4x4` GL (caught 2-cycle pad-sync settle margin, fixed in microcode) + `sigrok-cli` (`microwire`: `cmd9=0b110000101`, `SO16=0xBEEF`); MHO954 2-ch capture. [RTL](../sim/regress/tb_microwire.sv) · [Scope](hardware/scope_captures/microwire.png) |

## Waves 4 and 5 (45–56)

[Wave 4](../compiler/proto-dsl/lib/specs_wave4.ml) and [Wave 5](../compiler/proto-dsl/lib/specs_wave5.ml) each add six profiles. For rows 45–62, the [black-box suite](../tinytapeout/test/test.py) exercises each default image through the Tiny Tapeout pins in RTL and gate-level simulation. The longer [Verilator sessions](../sim/sessions/README.md) run separately against the core RTL with modeled peers.

| # | Profile | Rate or setting | Words | Evidence |
|---:|---|---|---:|---|
| 45 | [USB Power Delivery](../compiler/proto-asm/examples/usb_pd.pasm) | 300 kbit/s BMC | 58 | The bench decodes GoodCRC. A [PD 2.0 session](../sim/sessions/usb_pd.py) negotiates a simulated fixed supply and retries a lost GoodCRC. [RTL](../sim/regress/tb_usb_pd.sv) |
| 46 | [DALI](../compiler/proto-asm/examples/dali.pasm) | 1,200 bit/s Manchester | 21 | Decodes a forward frame for short address 1, command 5. [RTL](../sim/regress/tb_dali.sv) |
| 47 | [LIN master image](../compiler/proto-asm/examples/lin.pasm) | 19.2 kbaud | 22 | Checks a 13-bit break, sync, PID `0xA3`, four data bytes and enhanced checksum `0xB1`. [RTL](../sim/regress/tb_lin_hex.sv) |
| 48 | [Native SD](../compiler/proto-asm/examples/sdcard_sd.pasm) | 1-bit SDHC | 63 | The bench checks CMD0 and CMD8. A [card model](../sim/sessions/storage.py) exercises initialization, two 512-byte reads and CRC error recovery. [RTL](../sim/regress/tb_sdcard_sd.sv) |
| 49 | [I3C controller](../compiler/proto-asm/examples/i3c.pasm) | Open-drain to push-pull | 100 | Checks address ACK and NACK, then retries. A [single target](../sim/sessions/storage.py) participates in ENTDAA and private reads and writes. [RTL](../sim/regress/tb_i3c.sv) |
| 50 | [CAN FD](../compiler/proto-asm/examples/can_fd.pasm) | 50 → 12 → 50 clocks/bit | 78 | The bench checks the rate switch and hardware CRC-17. [Fixed-rate sessions](../sim/sessions/can_fd.py) exercise all 16 DLCs, host CRC-17/21 and ACK retries. [RTL](../sim/regress/tb_can_fd.sv) |
| 51 | [USB low-speed device](../compiler/proto-asm/examples/usb_ls_device.pasm) | 1.5 Mbit/s | 144 | The bench checks DATA1 framing. A [second core](../sim/sessions/usb.py) enumerates a pre-armed HID mouse and retries a damaged packet. [RTL](../sim/regress/tb_usb_ls_device.sv) |
| 52 | [FlexRay CRC switch](../compiler/proto-asm/examples/flexray.pasm) | CRC-11 → CRC-24 | 43 | Checks the change of polynomial between a 20-bit header and 32-bit payload. [RTL](../sim/regress/tb_flexray.sv) |
| 53 | [Standalone IrDA SIR](../compiler/proto-asm/examples/irda_sir.pasm) | 3/16-bit pulses | 15 | Counts and measures the five optical drive pulses for `0x55` using a dedicated image. [RTL](../sim/regress/tb_irda_sir.sv) |
| 54 | [Bus timing probe](../compiler/proto-asm/examples/bus_probe.pasm) | Edge timestamps | 24 | Measures a 140-clock input pulse and sends a reply byte `0xA5`. [RTL](../sim/regress/tb_bus_probe.sv) |
| 55 | [IO-Link COM2](../compiler/proto-asm/examples/io_link.pasm) | 8E1 | 18 | Checks the three-byte M-sequence `A2 03 55` and even parity. [RTL](../sim/regress/tb_io_link.sv) |
| 56 | [M-Bus short frame](../compiler/proto-asm/examples/mbus.pasm) | 8E1 | 18 | Checks all five bytes, including checksum `0x41` and stop byte `0x16`. [RTL](../sim/regress/tb_mbus.sv) |

## Blind ISA trial (57–62)

An isolated author drafted six programs from the public ISA, assembler guide and architecture document. The [trial report](project/BLIND_ISA_TRIAL.md) records the changes needed to assemble and run them. The [OCaml specs](../compiler/proto-dsl/lib/specs_blind_trial.ml) reproduce the final images.

| # | Profile | Rate or setting | Words | Evidence |
|---:|---|---|---:|---|
| 57 | [RC-6 infrared](../compiler/proto-asm/examples/rc6_ir.pasm) | Mode 0 | 20 | Verifies Manchester coding and the double-width toggle bit. [RTL](../sim/regress/tb_rc6_ir.sv) |
| 58 | [EM4100 RFID](../compiler/proto-asm/examples/em4100.pasm) | 64-bit Manchester | 21 | Checks the tag frame, including row and column parity. [RTL](../sim/regress/tb_em4100.sv) |
| 59 | [AVR PDI](../compiler/proto-asm/examples/avr_pdi.pasm) | Two-wire synchronous | 26 | Checks 12-bit frames with even parity and two stop bits. [RTL](../sim/regress/tb_avr_pdi.sv) |
| 60 | [NES controller reader](../compiler/proto-asm/examples/nes_snes.pasm) | Latch and clock | 34 | Reads eight button bits from a simulated gamepad shift register. [RTL](../sim/regress/tb_nes_snes.sv) |
| 61 | [BiSS-C encoder](../compiler/proto-asm/examples/biss_c.pasm) | 24-bit read | 32 | Checks all 18 payload bits and the six inverted CRC bits. Hardware flags every single-bit corruption. [RTL](../sim/regress/tb_biss_c.sv) |
| 62 | [SpaceWire data character](../compiler/proto-asm/examples/spacewire.pasm) | Data/strobe | 26 | Recovers the clock and decodes `0xA5`, checking one wire transition per bit. [RTL](../sim/regress/tb_spacewire.sv) |

## A complete ARP exchange in RTL

The [Ethernet bench](../sim/regress/tb_eth_10baset.sv) drives a 10 Mbit/s Manchester stream into the core at 40 MHz. Three broadcast requests test CRC-32 acceptance, a one-bit FCS error and recovery. The host model reads the FIFO through the parallel pins, builds a reply to the last request and streams 18 words back. A separate monitor checks all 1,152 half-bits, including the preamble, padding and FCS. Disabling FIFO prefetch in a control run broke the reply at bit 32, the first bit of the second word.

This test models an idle-high receiver before the preamble and switches to idle-low carrier sense before transmit. The peer and host are SystemVerilog models. Automatic turnaround and physical NIC interoperability remain untested. The optional [Verilator test](../sim/sessions/README.md#ethernet) also exercises UDP echo and HTTPS through the core. The recorded FPGA trace predates this transmit change.

## USB host enumeration in simulation

The [low-speed mouse](../sim/regress/tb_usb_ls_host.sv) and [full-speed hub](../sim/regress/tb_usb_fs_host.sv) profiles use **255** and **222** of 256 words respectively. Each model checks token address, endpoint, CRC-5, SETUP data and CRC-16. The host reads descriptor fields, assigns an address, selects a configuration and polls endpoint 1. Corrupt DATA packets get no ACK. A valid retry succeeds, and the [host software](../scripts/demo_usb_host_rpi.py) filters duplicates by endpoint and DATA toggle.

The [two-core low-speed test](../sim/sessions/usb.py) runs the host and device images on the same simulated cable. The host reads device, configuration and HID report descriptors, assigns address 5 and polls a mouse. The device ignores a different address. Firmware stages each reply in advance. The test repeats enumeration after disconnect, reset and image reload.

The [USB verification and validation case study](VERIFICATION.md#full-speed-usb-verification-and-validation-case-study) shows how a valid descriptor exposed a receive timing bug. The models use specific packet sizes and a shortened reset. The physical host demonstration uses a fixed SOF frame number. Continuous general-purpose hub operation and electrical compliance remain unverified.

## Triggering on a symbol
[The trigger program](../compiler/proto-asm/examples/hft_tick_trigger.pasm) arms a 16-bit comparator and a one-clock pulse generator. In a [2 GSa/s FPGA capture](hardware/SCOPE-VERIFICATION.md), the sequence `1111 CAFE 2222 CAFE` produced two pulses, both on `CAFE`. They measured 19.908 ns and 19.820 ns. Their leading edges occurred about 40 ns before the last bit ended on the wire. The original report gave 21.3 ns, measured to a nominal bit grid. The [start bit is one clock longer](hardware/SCOPE-VERIFICATION.md#2026-12-23-correction-to-capture-44) than that grid assumes, so the bit really ends about 20 ns later.

[![FPGA measurement showing two trigger pulses on the two CAFE symbols](hardware/scope_captures/hft_tick_trigger.png)](hardware/scope_captures/hft_tick_trigger.png)

## An HTTPS request over emulated 10BASE-T

[**Watch the 59-second Ethernet flythrough**](https://protoseq.arqitekta.com/watch/ethernet) · [Offline MP4](architecture/protoseq-ethernet.mp4) · [Trace and replay guide](../sim/flythrough/README.md#ethernet)

Follow a TCP SYN from Rust through the simulated Pico PIO and into the ASIC. At **00:22**, one VLIW instruction loads the shifter, enables Manchester encoding and pops the FIFO. At **00:34**, watch the transmitter cross the first 32-bit boundary without missing a bit. The return trip ends with a decrypted HTTP 200 response.

[![Animated sequence of the offline HTTPS test, from ARP and a one-slot collision retry through Manchester encoding to a decrypted HTTP 200 response.](architecture/https-over-10base-t.svg)](architecture/https-over-10base-t.svg)

The default test starts a TLS server on localhost and requests `/protocol-emulator-asic-competition/`. On the client, `smoltcp` resolves the gateway’s Ethernet address with ARP and opens a TCP connection. The test injects a collision on the first outbound IPv4 frame and checks that the generated Ethernet driver calculates a one-slot backoff (51.2 µs at 10 Mbit/s) and advances to its second attempt.

The host driver writes each frame to a modeled transmit FIFO. A Rust model encodes every FIFO word as Manchester half-bits, then decodes the waveform and verifies the Ethernet CRC-32. A virtual gateway forwards the TCP payload over a host socket and turns the reply into incoming Ethernet frames. To pass, the client must negotiate TLS 1.3, decrypt an HTTP 200 response, and find the expected page text. The RTL bench separately exercises the Ethernet microcode against the core. [Rust integration test](../firmware/host-bus/tests/e2e_tls13_10baset.rs) · [RTL testbench](../sim/regress/tb_eth_10baset.sv)

For a pin-level check, [run the protocol sessions](../sim/sessions/README.md). With `PROTOSEQ_ETH_RTL=1` the same Rust client sends its FIFO words through the Verilated core. On the return path the core samples Manchester input and reports its CRC result. To include the Pico transport used in the film, build the adapter with `bash sim/sessions/build.sh` and prefix the Cargo command below with `PROTOSEQ_ETH_RTL=pio`. Rust runs on the computer. The PIO model executes the firmware’s TX and RX programs with ideal DMA. The host supplies the frame boundary and models the collision.

Run the test target from the repository root. By default it runs the loopback exchange and a separate frame-padding check entirely offline.

```sh
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset -- --nocapture
```

For the live variant, append `--ignored` to that command. The gateway connects to `blog.janestreet.com:443` and the client verifies the server certificate against Mozilla’s root certificates. If DNS or the initial TCP connection is unavailable, the test prints `[SKIP]` and returns.

## From the Pico driver to the simulated pins

The [Pico 2 bridge](../firmware/pico-bridge/) runs Rust transactions against the frozen RTL through a model of the PIO bus. The tests read flash and 1-Wire IDs, check EEPROM ACKs, exchange CAN and SWD frames, configure a USB hub, and read a sector of a USB disk. The [Ethernet sweep](../firmware/pico-bridge/#ethernet-receive-timing) checks ARP replies at **54 combinations** of launch phase and peer clock. A separate run echoes eight different UDP payloads. Physical Pico transfers and a peer capture remain bench tests.

## Watch the VLIW sequencer execute a flash read

[![RTL replay of spi_flash.pasm. The program counter highlights each issued instruction. At PC 03, three control lines light up together to load the shifter, pop the FIFO and start timer 0.](architecture/vliw-execution.svg)](architecture/vliw-execution.svg)

Watch **PC 03**. On one rising core-clock edge, the shifter takes `0x9F000000` from the FIFO, the FIFO drops from one word to zero, and timer 0 starts counting. The sequencer then loops through **PC 04 and 05** while the flash samples the eight command bits on MOSI. PC 05 is the branch delay slot imposed by the one-cycle SRAM fetch. While it executes, timer 0 and the shifter keep clocking out the byte. When the shifter finishes, **PC 08** branches back to PC 03 through its delay slot to launch the next byte. The replay pauses on selected clocks from the SPI RTL bench. [Microcode](../compiler/proto-asm/examples/spi_flash.pasm) · [Rebuild the replay](../sim/scope/#replaying-the-vliw-sequencer)

## Watch pad 0 switch from UART to SPI

[![One simulated ASIC sends a UART character on pad 0, reloads its control SRAM, then uses pad 0 as SPI MOSI to read a flash ID.](architecture/protocol-switch.svg)](architecture/protocol-switch.svg)

Pad 0 first sends the UART character `A`, least-significant bit first. Between transactions, the host pauses the sequencer, configures the SPI pins and loads a 13-word program. Pad 0 then sends the flash command `0x9F`, most-significant bit first. The flash replies `85 60 17` on pad 5. Both transfers and the SRAM writes come from one RTL simulation. [Rebuild the handoff](../sim/scope/#animating-a-protocol-change)

## Four protocols added after RTL freeze

USB packet framing, SWD, JTAG, and PS/2 each needed a different pin sequence. SWD shows how a program changes **who drives a wire** in the middle of a read. To read the debug port’s ID register, the ASIC drives the eight request bits of `0xA5` on SWDIO, least significant bit first. It then releases the pin for one SWCLK cycle. The target takes over and sends three acknowledgement bits. The sequencer samples them and branches. [SWD microcode](../compiler/proto-asm/examples/swd.pasm)

[![SWD WAIT trace from the RTL bench. The ASIC drives eight request bits, both drivers release for one clock, the target drives 0 1 0, and both release again.](architecture/swd-turnaround.svg)](architecture/swd-turnaround.svg)

On **OK**, the ASIC clocks in 32 data bits and checks even parity. The test target returns ID `0x0BC12477` in a 46-clock transfer. Flipping the parity bit clears the validity flag. On **WAIT** or **FAULT**, the transfer ends after 13 clocks. The tagged status tells the Rust caller whether it can retry the request or should report a fault. The trace above shows the WAIT case sampled at each rising edge in the full-core test. [RTL bench](../sim/regress/tb_swd.sv) · [Rust response handling](../firmware/host-bus/src/generated_host.rs)

## What programmable CAN costs

Before the freeze, we removed the fixed-function CAN frame controller. Its replacement uses the shared bit stuffer, CRC, timer, and arbitration monitor. Microcode handles frames on the wire while Rust tracks transmit and receive errors and bus-off recovery. That flexibility costs instruction memory. The current CAN program occupies **254 of 256 words**. The optimized and default builds produce identical images. CAN writes absolute trap-handler addresses 136 and 152, so the optimizer skips transformations that would move those instructions. [CAN microcode](../compiler/proto-asm/examples/can.pasm) · [Optimizer](../compiler/proto-dsl/lib/lower.ml) · [Host error handling](../firmware/host-bus/src/can.rs)

## Six protocols on simulated pins

![Simulated pin traces for UART, SPI, I²C, low-speed USB, 10BASE-T and IrDA SIR. Both USB lines go low at packet end.](architecture/oscilloscope-sweep.gif)

*These six traces come from the ASIC’s SystemVerilog benches. Each row has its own time scale. Watch USB D+ (green) and D− (amber) meet at the low rail for two bit times at the end of the packet. [Reproduce the animation](../sim/scope/) · [Original oscilloscope inspiration](https://blog.janestreet.com/protocol-emulator-asic-competition/oscilloscope-clean.png).*
