# Post-Freeze Protocol Census & Hold-Out Registry

> **RTL Freeze Anchor:** Gate `G1` frozen at commit `18493a2` (`git diff 18493a2 HEAD -- rtl/` must remain empty for every protocol below).  
> **Hardened Silicon Target:** `tt_um_jfabienke_proto_emu` (`8x4` IHP SG13CMOS5L, `50 MHz` signoff / `61.02 MHz` slow-corner Fmax, `1× 256×64` foundry SRAM).  
> **Purpose:** Pre-register post-freeze protocols *before* authoring their `.pasm`/`.hex` microcode and benches, demonstrating genuine post-tapeout architectural flexibility on unmodified silicon.

---

## Acceptance Bar (Per Protocol)

A census entry moves from **Pre-Registered** to **Verified** only when **all five** artifacts pass with zero edits to `rtl/`:

1. Committed `.pasm` source and `.hex` image (`<= 256` words) in `compiler/proto-asm/examples/`.
2. Binary-level static timing & delay-slot certification (**CERTIFIED**, `0` violations, `slack >= 0`) via `compiler/proto-dsl/lib/timing_cert.ml`.
3. Self-checking SystemVerilog regression bench (`sim/regress/tb_<proto>.sv`) verifying wire-level waveforms against an independent reference model / BFM and wired into `sim/run_regress.sh`.
4. Black-box Tiny Tapeout pin test in `tinytapeout/test/test.py` passing on **both RTL and post-P&R `GATES=yes`** (`tt_um_jfabienke_proto_emu.v`).
5. `git diff 18493a2 HEAD -- rtl/` remains empty.

---

## 1. Pre-Freeze & Early Post-Freeze Baseline (16 Protocols — Verified)

| # | Protocol | Category | Verified Evidence |
|---:|---|---|---|
| 1 | **UART (8N1)** | Async Serial | RTL + FPGA MHO954 scope + RX loopback |
| 2 | **SPI Mode 0–3** | Sync Serial | RTL + FPGA MHO954 scope |
| 3 | **I²C Master (100/400 kHz)** | Open-Drain Bus | RTL + FPGA MHO954 scope |
| 4 | **SMBus 2.0 + PEC (CRC-8)** | Board Mgmt | RTL + FPGA MHO954 scope |
| 5 | **1-Wire Master** | Single-Wire | RTL + FPGA MHO954 scope |
| 6 | **DMX512-A** | Lighting / RS-485 | RTL + FPGA MHO954 scope |
| 7 | **LIN 2.2A** | Automotive | RTL + FPGA MHO954 scope |
| 8 | **SAE J2716 SENT** | Automotive Sensor | RTL + FPGA MHO954 scope |
| 9 | **IrDA SIR (3/16-bit)** | Optical / Line-Coded | RTL + `GATES=yes` GL + FPGA MHO954 scope |
| 10 | **CAN 2.0A / 2.0B (Unified + Bus-Off)** | Differential Packet | RTL + `GATES=yes` GL + FPGA MHO954 scope |
| 11 | **10BASE-T Ethernet MAC** | 10 Mbps Manchester | RTL + `GATES=yes` GL + FPGA MHO954 scope + TLS 1.3 e2e |
| 12 | **USB 1.1 Low-Speed (1.5 Mbps)** | Differential NRZI | Post-G1 · RTL + `GATES=yes` GL + FPGA MHO954 scope |
| 13 | **Arm SWD (`ADIv5.2`/`ADIv6`)** | Bidirectional Debug | Post-G1 · RTL + `GATES=yes` GL + Live Metro RP2350 (8.36 MHz) |
| 14 | **IEEE 1149.1 JTAG TAP** | 4-Wire Debug | Post-G1 · RTL + `GATES=yes` GL |
| 15 | **PS/2 Bidirectional** | Open-Drain Sync | Post-G1 · RTL + FPGA MHO954 scope |
| 16 | **USB 1.1/2.0 Full-Speed (12 Mbps)** | Differential NRZI | Post-G1 · RTL + `GATES=yes` GL + FPGA MHO954 scope |

---

## 2. Pre-Registered Post-Freeze Expansion Census (20 Target Protocols)

### Wave 1 — Board Management, High-Speed Line-Coded & Precision PWM (4 Protocols — **4/4 Verified**)

| # | Protocol | Domain | Key `proto_core` Hardware Features Exercised | Status & Verified Evidence |
|---:|---|---|---|---|
| 17 | **IEEE 802.3 MDIO (Clause 22)** | Ethernet PHY / Trading NIC Mgmt | `SBB-01` MSB-first 32b preamble + 14b header + `SHIFT_CLK_PIN=1` rising-MDC 16b RX, `SBB-04` `spi_sck` MDC + Hi-Z turnaround (`uio_oe=0`) | **Verified** (`mdio.hex` `53/256` words, `Timing_cert` `+16 clks`, `tb_mdio`, `8x4` `GATES=yes` `test_mdio_gl`) |
| 18 | **HDLC / SDLC Frame Transceiver** | Telecom / Industrial Link | `SBB-02` **5-ones** bit stuffing/destuffing (`0xB5`) + unstuffed `0x7E` flags & SYNC hunter + `SBB-05` edge-resync + `SBB-01` hardware CRC-16-CCITT (`0x1021`) | **Verified** (`hdlc.hex` `74/256` words, `Timing_cert` `+13 clks`, `tb_hdlc`, `8x4` `GATES=yes` `test_hdlc_gl`) |
| 19 | **WS2812B / SK6812 (`800 kHz`)** | Asymmetric Sub-µs PWM | `SBB-01` live-streaming 24-subslot manual chaining (`420/840 ns` exact), `SBB-04` CH0+CH1 priority mux (zero-glitch push-pull idle LOW), `SBB-05` `>50 µs` reset latch | **Verified** (`ws2812b.hex` `30/256` words, `Timing_cert` `+18 clks`, `tb_ws2812b`, `8x4` `GATES=yes` `test_ws2812b_gl`) |
| 20 | **DShot600 ESC Frame (`600 kbps`)** | Robotics / Drone Control | `SBB-01` auto-chained 32-subslot (`600/1200 ns` = `37.5%/75%` duty), `SBB-04` CH0+CH1 zero-glitch idle LOW, 16-bit frame (11b throttle + 1b tel + 4b XOR CRC) + `>=20 µs` dead time | **Verified** (`dshot600.hex` `23/256` words, `Timing_cert` `+7 clks`, `tb_dshot600`, `8x4` `GATES=yes` `test_dshot600_gl`) |

### Wave 2 — Additional Industrial, Telecom & Debug Protocols (8 Protocols — **8/8 Verified**)

| # | Protocol | Domain | Key `proto_core` Hardware Features Exercised | Status & Verified Evidence |
|---:|---|---|---|---|
| 21 | **MDIO Clause 45 (Extended PHY)** | 10G/25G/100G Optical Mgmt | `ST=00` Address/Write (`OP=00/01`, `TA=10`) + Read (`OP=11`, `TA=Z0`), 17-bit rising-MDC RX (`TA[0]` + 16b RDATA) | **Verified** (`mdio_c45.hex` `68/256` words, `Timing_cert` `+16 clks`, `tb_mdio_c45`, `8x4` `GATES=yes` `test_mdio_c45_gl`) |
| 22 | **MIL-STD-1553B Command/Data** | Avionics Differential Bus | `SBB-02` Manchester II (`0x06`, `1=H→L`, `0=L→H`) + `3`-bit invalid-Manchester sync (`+1.5T/-1.5T` Cmd, `-1.5T/+1.5T` Data) + odd parity + Hi-Z silence | **Verified** (`mil1553.hex` `39/256` words, `Timing_cert` `+16 clks`, `tb_mil1553`, `8x4` `GATES=yes` `test_mil1553_gl`) |
| 23 | **I2S / Left-Justified Audio** | Sync Audio Streaming | `SBB-04` BCLK (`spi_sck`) + LRCK (`pin_latch`, exact 1-BCLK Philips lead) + `SBB-01` full-duplex 16b MSB-first TX/RX | **Verified** (`i2s_audio.hex` `46/256` words, `Timing_cert` `+16 clks`, `tb_i2s_audio`, `8x4` `GATES=yes` `test_i2s_audio_gl`) |
| 24 | **NEC IR Remote (`38 kHz` / Pulse-Dist)** | Consumer IR | `SBB-01` 4×32b auto-chained `16T/8T` leader + pulse-distance TX (`0` errs) + `Timer1` `1.5T` one-shot hardware-deserialized 32b active-low RX | **Verified** (`nec_ir.hex` `47/256` words, `Timing_cert` `+16 clks`, `tb_nec_ir`, `8x4` `GATES=yes` `test_nec_ir_gl`) |
| 25 | **Philips RC-5 IR (Manchester)** | Consumer IR | `SBB-02` IEEE 802.3 Manchester (`0x02`) 14-bit TX (`S1,S2,T,Addr,Cmd`) + self-clocked Manchester RX decoder | **Verified** (`rc5_ir.hex` `27/256` words, `Timing_cert` `+16 clks`, `tb_rc5_ir`, `8x4` `GATES=yes` `test_rc5_ir_gl`) |
| 26 | **ISO 7816-3 Smartcard (`T=0`)** | Contact Smartcard | `SBB-04` strict open-drain single-wire `uio[0]` + 10b even-parity TX + `11.0 ETU` guard-time `NACK` detection (`0x02`) + 11b `ATR` RX | **Verified** (`iso7816.hex` `43/256` words, `Timing_cert` `+15 clks`, `tb_iso7816`, `8x4` `GATES=yes` `test_iso7816_gl`) |
| 27 | **Modbus RTU (CRC-16-IBM)** | Industrial RS-485 | `SBB-04` RS-485 `DE` gating + `3.5`-char silent delimiter (`T3.5`) + `SBB-01` hardware CRC-16-IBM (`0x8005`/`0xA001`) data-only auto-step RX (`0x10`/`0x02`) | **Verified** (`modbus_rtu.hex` `56/256` words, `Timing_cert` `+13 clks`, `tb_modbus_rtu`, `8x4` `GATES=yes` `test_modbus_rtu_gl`) |
| 28 | **MIDI (`31.25 kbps` Current Loop)** | Musical Instrument Bus | `SBB-05` exact `50 MHz / 1600 = 31.250 kbps` (`0.000 ppm`, `/16 * 100`) + full-duplex simultaneous MIDI OUT (Running Status) & MIDI IN | **Verified** (`midi.hex` `33/256` words, `Timing_cert` `+1600 clks`, `tb_midi`, `8x4` `GATES=yes` `test_midi_gl`) |

### Wave 3 — Target Modes, Sensors & Multi-Bit Serial (8 Protocols)

| # | Protocol | Domain | Key `proto_core` Hardware Features Exercised | Status |
|---:|---|---|---|---|
| 29 | **SPI Target (Mode 0 Responder)** | Sync Target | `SBB-01` `SHIFT_CLK_EXT_PIN` clocked by external `SCLK`, chip-select gating via `COND_PIN_LOW` | Pre-Registered |
| 30 | **I²C Target (7-bit Address Responder)** | Open-Drain Target | `SBB-04` open-drain ACK drive + START/STOP detection on `SCL`/`SDA` | Pre-Registered |
| 31 | **SWD Write + AP Register Access** | Full Bidirectional Debug | Extends `swd.pasm` with host WDATA + hardware parity TX (`ACK_OK`/`WAIT`/`FAULT`) | Pre-Registered |
| 32 | **HDMI-CEC (Single-Wire Arbitrated)** | Consumer Control | `SBB-04` open-drain + `arb_lost` + `SBB-05` start/data bit pulse timing (`2.4 ms` bit) | Pre-Registered |
| 33 | **Wiegand 26-bit Access Control** | Security / RFID | Dual-line `D0`/`D1` active-low `50 µs` pulses (`2 ms` interval) via `SBB-04` `pin_out`/`pin_oe` | Pre-Registered |
| 34 | **APA102 / DotStar (`2–10 MHz`)** | Sync LED Strip | `SBB-01` auto-chained 32-bit SPI frames (`0x00000000` start + RGB + end frame) | Pre-Registered |
| 35 | **DHT22 / AM2302 Sensor Read** | Single-Wire Sensor | `SBB-05` host `1 ms` start pulse + edge-timed 40-bit RX + checksum | Pre-Registered |
| 36 | **S/PDIF Bi-Phase Mark (BMC)** | Digital Audio Link | `SBB-02` Manchester/BMC encoding + preamble `B`/`M`/`W` violations + even parity | Pre-Registered |
