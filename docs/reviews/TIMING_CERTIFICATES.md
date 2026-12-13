# Whole-Program Static Timing & Delay-Slot Certificates

> **Tool:** `compiler/proto-dsl/lib/timing_cert.ml` (`proto-dsl --certify-all`)  
> **Scope:** Binary-level static CFG verification directly on the 64-bit VLIW `.hex` images loaded into the `256x64` IHP SRAM macro.  
> **Verdict:** **62 / 62 programs CERTIFIED** (`0` late paced edges, `0` illegal delay slots, `0` OOB branches)

## Guarantee

Each non-stalling instruction takes one clock. The certifier checks the longest static control-flow path between consecutive paced edges within a timer epoch. Timer restarts, conditional waits and external event polls delimit the analysis. The certificate leaves the duration of these waits, asynchronous sampling, FIFO service and electrical timing to separate checks.

| Program | SRAM Words | Bit Budget (`T`) | `pace_wait` / `shift_load` | Paced Paths | Worst Segment (WCET) | Min Slack | Delay Slots OK | Status |
| :--- | ---: | ---: | :---: | ---: | :---: | ---: | ---: | :---: |
| `can_2_0b` | `254/256` | `50 clks` | `45` / `1` | `67` | `PC 168 -> 34` (**13** clks) | **`+37 clks`** | `70` | **CERTIFIED** |
| `eth_10baset` | `111/256` | `4 clks` | `4` / `2` | `4` | `PC 76 -> 76` (**3** clks) | **`+1 clks`** | `18` | **CERTIFIED** |
| `i2c_eeprom` | `198/256` | `125 clks` | `195` / `0` | `194` | `PC 1 -> 2` (**1** clks) | **`+124 clks`** | `1` | **CERTIFIED** |
| `i2c_eeprom_looped` | `81/256` | `125 clks` | `41` / `7` | `40` | `PC 11 -> 9` (**2** clks) | **`+123 clks`** | `15` | **CERTIFIED** |
| `jtag` | `38/256` | `16 clks` | `0` / `3` | `0` | HW-autonomous (`0` sw) | **`+16 clks`** | `7` | **CERTIFIED** |
| `onewire_master` | `74/256` | `100 clks` | `57` / `0` | `59` | `PC 3 -> 7` (**4** clks) | **`+96 clks`** | `5` | **CERTIFIED** |
| `ps2` | `46/256` | `2500 clks` | `1` / `1` | `1` | `PC 26 -> 26` (**3** clks) | **`+2497 clks`** | `6` | **CERTIFIED** |
| `sent_frame` | `191/256` | `150 clks` | `188` / `0` | `187` | `PC 1 -> 2` (**1** clks) | **`+149 clks`** | `1` | **CERTIFIED** |
| `smbus_pec` | `131/256` | `125 clks` | `114` / `0` | `113` | `PC 29 -> 32` (**3** clks) | **`+122 clks`** | `6` | **CERTIFIED** |
| `spi_flash` | `13/256` | `4 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+4 clks`** | `5` | **CERTIFIED** |
| `swd` | `106/256` | `6 clks` | `0` / `14` | `0` | HW-autonomous (`0` sw) | **`+6 clks`** | `26` | **CERTIFIED** |
| `usb_fs` | `52/256` | `4 clks` | `1` / `1` | `0` | HW-autonomous (`0` sw) | **`+4 clks`** | `5` | **CERTIFIED** |
| `usb_ls` | `48/256` | `16 clks` | `3` / `1` | `2` | `PC 33 -> 34` (**1** clks) | **`+15 clks`** | `5` | **CERTIFIED** |
| `mdio` | `53/256` | `16 clks` | `0` / `6` | `0` | HW-autonomous (`0` sw) | **`+16 clks`** | `11` | **CERTIFIED** |
| `hdlc` | `74/256` | `16 clks` | `1` / `4` | `1` | `PC 67 -> 67` (**3** clks) | **`+13 clks`** | `14` | **CERTIFIED** |
| `ws2812b` | `30/256` | `21 clks` | `1` / `2` | `1` | `PC 24 -> 24` (**3** clks) | **`+18 clks`** | `7` | **CERTIFIED** |
| `dshot600` | `23/256` | `10 clks` | `1` / `1` | `1` | `PC 17 -> 17` (**3** clks) | **`+7 clks`** | `4` | **CERTIFIED** |
| `mdio_c45` | `68/256` | `16 clks` | `0` / `7` | `0` | HW-autonomous (`0` sw) | **`+16 clks`** | `14` | **CERTIFIED** |
| `mil1553` | `39/256` | `16 clks` | `4` / `1` | `0` | HW-autonomous (`0` sw) | **`+16 clks`** | `5` | **CERTIFIED** |
| `i2s_audio` | `46/256` | `16 clks` | `0` / `4` | `0` | HW-autonomous (`0` sw) | **`+16 clks`** | `7` | **CERTIFIED** |
| `nec_ir` | `47/256` | `16 clks` | `1` / `1` | `0` | HW-autonomous (`0` sw) | **`+16 clks`** | `11` | **CERTIFIED** |
| `rc5_ir` | `27/256` | `16 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+16 clks`** | `5` | **CERTIFIED** |
| `iso7816` | `43/256` | `16 clks` | `4` / `1` | `1` | `PC 23 -> 24` (**1** clks) | **`+15 clks`** | `8` | **CERTIFIED** |
| `modbus_rtu` | `56/256` | `16 clks` | `2` / `1` | `1` | `PC 29 -> 29` (**3** clks) | **`+13 clks`** | `12` | **CERTIFIED** |
| `midi` | `33/256` | `1600 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+1600 clks`** | `9` | **CERTIFIED** |
| `spi_target` | `36/256` | `16 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+16 clks`** | `9` | **CERTIFIED** |
| `i2c_target` | `106/256` | `16 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+16 clks`** | `24` | **CERTIFIED** |
| `swd_rw` | `140/256` | `16 clks` | `0` / `18` | `0` | HW-autonomous (`0` sw) | **`+16 clks`** | `33` | **CERTIFIED** |
| `hdmi_cec` | `98/256` | `16 clks` | `38` / `1` | `42` | `PC 20 -> 28` (**8** clks) | **`+8 clks`** | `11` | **CERTIFIED** |
| `wiegand26` | `42/256` | `16 clks` | `9` / `1` | `8` | `PC 22 -> 29` (**5** clks) | **`+11 clks`** | `5` | **CERTIFIED** |
| `apa102` | `17/256` | `8 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+8 clks`** | `3` | **CERTIFIED** |
| `dht22` | `55/256` | `16 clks` | `3` / `0` | `1` | `PC 13 -> 13` (**3** clks) | **`+13 clks`** | `14` | **CERTIFIED** |
| `spdif_bmc` | `20/256` | `8 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+8 clks`** | `3` | **CERTIFIED** |
| `tdm_audio` | `34/256` | `16 clks` | `0` / `2` | `0` | HW-autonomous (`0` sw) | **`+16 clks`** | `4` | **CERTIFIED** |
| `sda2506` | `34/256` | `16 clks` | `3` / `1` | `3` | `PC 25 -> 29` (**4** clks) | **`+12 clks`** | `4` | **CERTIFIED** |
| `swim` | `30/256` | `25 clks` | `2` / `1` | `3` | `PC 13 -> 18` (**5** clks) | **`+20 clks`** | `5` | **CERTIFIED** |
| `morse` | `20/256` | `50 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+50 clks`** | `3` | **CERTIFIED** |
| `dsi` | `27/256` | `40 clks` | `1` / `1` | `1` | `PC 19 -> 19` (**3** clks) | **`+37 clks`** | `4` | **CERTIFIED** |
| `qi_wpc` | `20/256` | `20 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+20 clks`** | `3` | **CERTIFIED** |
| `sdcard_spi` | `55/256` | `16 clks` | `1` / `4` | `1` | `PC 34 -> 34` (**3** clks) | **`+13 clks`** | `8` | **CERTIFIED** |
| `microwire` | `40/256` | `16 clks` | `0` / `2` | `0` | HW-autonomous (`0` sw) | **`+16 clks`** | `4` | **CERTIFIED** |
| `hft_tick_trigger` | `35/256` | `16 clks` | `1` / `1` | `0` | HW-autonomous (`0` sw) | **`+16 clks`** | `6` | **CERTIFIED** |
| `usb_ls_host` | `255/256` | `16 clks` | `27` / `4` | `22` | `PC 103 -> 126` (**6** clks) | **`+10 clks`** | `48` | **CERTIFIED** |
| `usb_fs_host` | `222/256` | `4 clks` | `23` / `4` | `17` | `PC 37 -> 41` (**4** clks) | **`+0 clks`** | `41` | **CERTIFIED** |
| `usb_pd` | `58/256` | `83 clks` | `0` / `2` | `0` | HW-autonomous (`0` sw) | **`+83 clks`** | `9` | **CERTIFIED** |
| `dali` | `21/256` | `166 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+166 clks`** | `3` | **CERTIFIED** |
| `lin` | `22/256` | `2604 clks` | `0` / `2` | `0` | HW-autonomous (`0` sw) | **`+2604 clks`** | `6` | **CERTIFIED** |
| `sdcard_sd` | `63/256` | `20 clks` | `0` / `5` | `0` | HW-autonomous (`0` sw) | **`+20 clks`** | `11` | **CERTIFIED** |
| `i3c` | `100/256` | `20 clks` | `14` / `3` | `10` | `PC 22 -> 24` (**2** clks) | **`+18 clks`** | `13` | **CERTIFIED** |
| `can_fd` | `78/256` | `12 clks` | `0` / `5` | `0` | HW-autonomous (`0` sw) | **`+12 clks`** | `12` | **CERTIFIED** |
| `usb_ls_device` | `144/256` | `16 clks` | `7` / `5` | `4` | `PC 37 -> 38` (**1** clks) | **`+15 clks`** | `23` | **CERTIFIED** |
| `flexray` | `43/256` | `20 clks` | `0` / `4` | `0` | HW-autonomous (`0` sw) | **`+20 clks`** | `6` | **CERTIFIED** |
| `irda_sir` | `15/256` | `217 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+217 clks`** | `3` | **CERTIFIED** |
| `bus_probe` | `24/256` | `50 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+50 clks`** | `5` | **CERTIFIED** |
| `io_link` | `18/256` | `1302 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+1302 clks`** | `5` | **CERTIFIED** |
| `mbus` | `18/256` | `208 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+208 clks`** | `5` | **CERTIFIED** |
| `rc6_ir` | `20/256` | `22222 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+22222 clks`** | `3` | **CERTIFIED** |
| `em4100` | `21/256` | `128 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+128 clks`** | `3` | **CERTIFIED** |
| `avr_pdi` | `26/256` | `50 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+50 clks`** | `5` | **CERTIFIED** |
| `nes_snes` | `34/256` | `600 clks` | `1` / `1` | `0` | HW-autonomous (`0` sw) | **`+600 clks`** | `3` | **CERTIFIED** |
| `biss_c` | `32/256` | `50 clks` | `0` / `1` | `0` | HW-autonomous (`0` sw) | **`+50 clks`** | `3` | **CERTIFIED** |
| `spacewire` | `26/256` | `25 clks` | `11` / `0` | `10` | `PC 10 -> 11` (**1** clks) | **`+24 clks`** | `2` | **CERTIFIED** |

