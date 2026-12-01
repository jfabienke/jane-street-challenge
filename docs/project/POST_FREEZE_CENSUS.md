# Post-Freeze Protocol Census & Hold-Out Registry

> **RTL Freeze Anchor:** Gate `G1` frozen at commit `18493a2` (`git diff 18493a2 HEAD -- rtl/` must remain empty for every protocol below).  
> **Hardened Silicon Target:** `tt_um_jfabienke_proto_emu` (`4x4` IHP SG13CMOS5L, `60 MHz` signoff / `61.01 MHz` slow-corner Fmax, `1× 256×64` foundry SRAM).  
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
| 17 | **IEEE 802.3 MDIO (Clause 22)** | Ethernet PHY / Trading NIC Mgmt | `SBB-01` MSB-first 32b preamble + 14b header + `SHIFT_CLK_PIN=1` rising-MDC 16b RX, `SBB-04` `spi_sck` MDC + Hi-Z turnaround (`uio_oe=0`) | **Verified** (`mdio.hex` `53/256` words, `Timing_cert` `+16 clks`, `tb_mdio`, `4x4` `GATES=yes` `test_mdio_gl`) |
| 18 | **HDLC / SDLC Frame Transceiver** | Telecom / Industrial Link | `SBB-02` **5-ones** bit stuffing/destuffing (`0xB5`) + unstuffed `0x7E` flags & SYNC hunter + `SBB-05` edge-resync + `SBB-01` hardware CRC-16-CCITT (`0x1021`) | **Verified** (`hdlc.hex` `74/256` words, `Timing_cert` `+13 clks`, `tb_hdlc`, `4x4` `GATES=yes` `test_hdlc_gl`) |
| 19 | **WS2812B / SK6812 (`800 kHz`)** | Asymmetric Sub-µs PWM | `SBB-01` live-streaming 24-subslot manual chaining (`420/840 ns` exact), `SBB-04` CH0+CH1 priority mux (zero-glitch push-pull idle LOW), `SBB-05` `>50 µs` reset latch | **Verified** (`ws2812b.hex` `30/256` words, `Timing_cert` `+18 clks`, `tb_ws2812b`, `4x4` `GATES=yes` `test_ws2812b_gl`) |
| 20 | **DShot600 ESC Frame (`600 kbps`)** | Robotics / Drone Control | `SBB-01` auto-chained 32-subslot (`600/1200 ns` = `37.5%/75%` duty), `SBB-04` CH0+CH1 zero-glitch idle LOW, 16-bit frame (11b throttle + 1b tel + 4b XOR CRC) + `>=20 µs` dead time | **Verified** (`dshot600.hex` `23/256` words, `Timing_cert` `+7 clks`, `tb_dshot600`, `4x4` `GATES=yes` `test_dshot600_gl`) |

### Wave 2 — Additional Industrial, Telecom & Debug Protocols (8 Protocols — **8/8 Verified**)

| # | Protocol | Domain | Key `proto_core` Hardware Features Exercised | Status & Verified Evidence |
|---:|---|---|---|---|
| 21 | **MDIO Clause 45 (Extended PHY)** | 10G/25G/100G Optical Mgmt | `ST=00` Address/Write (`OP=00/01`, `TA=10`) + Read (`OP=11`, `TA=Z0`), 17-bit rising-MDC RX (`TA[0]` + 16b RDATA) | **Verified** (`mdio_c45.hex` `68/256` words, `Timing_cert` `+16 clks`, `tb_mdio_c45`, `4x4` `GATES=yes` `test_mdio_c45_gl`) |
| 22 | **MIL-STD-1553B Command/Data** | Avionics Differential Bus | `SBB-02` Manchester II (`0x06`, `1=H→L`, `0=L→H`) + `3`-bit invalid-Manchester sync (`+1.5T/-1.5T` Cmd, `-1.5T/+1.5T` Data) + odd parity + Hi-Z silence | **Verified** (`mil1553.hex` `39/256` words, `Timing_cert` `+16 clks`, `tb_mil1553`, `4x4` `GATES=yes` `test_mil1553_gl`) |
| 23 | **I2S / Left-Justified Audio** | Sync Audio Streaming | `SBB-04` BCLK (`spi_sck`) + LRCK (`pin_latch`, exact 1-BCLK Philips lead) + `SBB-01` full-duplex 16b MSB-first TX/RX | **Verified** (`i2s_audio.hex` `46/256` words, `Timing_cert` `+16 clks`, `tb_i2s_audio`, `4x4` `GATES=yes` `test_i2s_audio_gl`) |
| 24 | **NEC IR Remote (`38 kHz` / Pulse-Dist)** | Consumer IR | `SBB-01` 4×32b auto-chained `16T/8T` leader + pulse-distance TX (`0` errs) + `Timer1` `1.5T` one-shot hardware-deserialized 32b active-low RX | **Verified** (`nec_ir.hex` `47/256` words, `Timing_cert` `+16 clks`, `tb_nec_ir`, `4x4` `GATES=yes` `test_nec_ir_gl`) |
| 25 | **Philips RC-5 IR (Manchester)** | Consumer IR | `SBB-02` IEEE 802.3 Manchester (`0x02`) 14-bit TX (`S1,S2,T,Addr,Cmd`) + self-clocked Manchester RX decoder | **Verified** (`rc5_ir.hex` `27/256` words, `Timing_cert` `+16 clks`, `tb_rc5_ir`, `4x4` `GATES=yes` `test_rc5_ir_gl`) |
| 26 | **ISO 7816-3 Smartcard (`T=0`)** | Contact Smartcard | `SBB-04` strict open-drain single-wire `uio[0]` + 10b even-parity TX + `11.0 ETU` guard-time `NACK` detection (`0x02`) + 11b `ATR` RX | **Verified** (`iso7816.hex` `43/256` words, `Timing_cert` `+15 clks`, `tb_iso7816`, `4x4` `GATES=yes` `test_iso7816_gl`) |
| 27 | **Modbus RTU (CRC-16-IBM)** | Industrial RS-485 | `SBB-04` RS-485 `DE` gating + `3.5`-char silent delimiter (`T3.5`) + `SBB-01` hardware CRC-16-IBM (`0x8005`/`0xA001`) data-only auto-step RX (`0x10`/`0x02`) | **Verified** (`modbus_rtu.hex` `56/256` words, `Timing_cert` `+13 clks`, `tb_modbus_rtu`, `4x4` `GATES=yes` `test_modbus_rtu_gl`) |
| 28 | **MIDI (`31.25 kbps` Current Loop)** | Musical Instrument Bus | `SBB-05` exact `50 MHz / 1600 = 31.250 kbps` (`0.000 ppm`, `/16 * 100`) + full-duplex simultaneous MIDI OUT (Running Status) & MIDI IN | **Verified** (`midi.hex` `33/256` words, `Timing_cert` `+1600 clks`, `tb_midi`, `4x4` `GATES=yes` `test_midi_gl`) |

### Wave 3 — Target Modes, Sensors & Multi-Bit Serial (8 Protocols — **8/8 Verified**)

| # | Protocol | Domain | Key `proto_core` Hardware Features Exercised | Status & Verified Evidence |
|---:|---|---|---|---|
| 29 | **SPI Target (Mode 0 Responder)** | Sync Target | `SBB-01` `SHIFT_CLK_PIN=1` external `SCLK`, `CS#` gating via `COND_PIN_LOW`, tri-state Hi-Z `MISO` on `CS#=1` | **Verified** (`spi_target.hex` `36/256` words, `Timing_cert` `+16 clks`, `tb_spi_target`, `4x4` `GATES=yes` `test_spi_target_gl`) |
| 30 | **I²C Target (7-bit Address Responder)** | Open-Drain Target | `SBB-01` `sbb01_hft_filter` hardware 7-bit address match (`0x50` ACK / `0x33` NACK), falling-SCL SDA drive, strict open-drain Write & Read | **Verified** (`i2c_target.hex` `106/256` words, `Timing_cert` `+16 clks`, `tb_i2c_target`, `4x4` `GATES=yes` `test_i2c_target_gl`) |
| 31 | **SWD Write + AP Register Access** | Full Bidirectional Debug | `SBB-01` 1-bit Galois LFSR autonomous hardware even-parity TX & RX across DP Read `IDCODE`, DP Write `SELECT`, AP Write `TAR`, AP `ACK_WAIT` | **Verified** (`swd_rw.hex` `140/256` words, `Timing_cert` `+16 clks`, `tb_swd_rw`, `4x4` `GATES=yes` `test_swd_rw_gl`) |
| 32 | **HDMI-CEC (Single-Wire Arbitrated)** | Consumer Control | `SBB-04` strict open-drain + hardware `arb_lost` (`0x04`) + `37T/8T` Start + `15T/6T` data + Follower ACK (`0x10`) / NACK (`0x02`) | **Verified** (`hdmi_cec.hex` `98/256` words, `Timing_cert` `+8 clks`, `tb_hdmi_cec`, `4x4` `GATES=yes` `test_hdmi_cec_gl`) |
| 33 | **Wiegand 26-bit Access Control** | Security / RFID | Dual-line `D0`/`D1` mutually exclusive active-low pulses (`0` collisions), internal 1-bit LFSR `tx_serial_out` tap + SIA Even/Odd parity | **Verified** (`wiegand26.hex` `42/256` words, `Timing_cert` `+11 clks`, `tb_wiegand26`, `4x4` `GATES=yes` `test_wiegand26_gl`) |
| 34 | **APA102 / DotStar (`6.25 MHz`)** | Sync LED Strip | `SBB-01` zero-gap auto-chained 32-bit SPI frames (`Start` + LED0 + LED1 + `End` = 128 continuous clocks) | **Verified** (`apa102.hex` `17/256` words, `Timing_cert` `+8 clks`, `tb_apa102`, `4x4` `GATES=yes` `test_apa102_gl`) |
| 35 | **DHT22 / AM2302 Sensor Read** | Single-Wire Sensor | `SBB-04` strict open-drain `20T` host start + presence handshake + `Timer1` `4.5T` one-shot 40-bit `{RH, Temp, Checksum}` hardware RX | **Verified** (`dht22.hex` `55/256` words, `Timing_cert` `+13 clks`, `tb_dht22`, `4x4` `GATES=yes` `test_dht22_gl`) |
| 36 | **S/PDIF Bi-Phase Mark (BMC)** | Digital Audio Link | `SBB-01` 4×32b auto-chained 64-UI subframes (`6.25 MHz` cell clock), `B`/`W` 3-cell invalid-BMC preambles + even parity + CH0+CH1 idle LOW | **Verified** (`spdif_bmc.hex` `20/256` words, `Timing_cert` `+8 clks`, `tb_spdif_bmc`, `4x4` `GATES=yes` `test_spdif_bmc_gl`) |
