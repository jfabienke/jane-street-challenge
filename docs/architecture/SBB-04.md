# SBB-04: I/O Conditioning & Crossbar Matrix Engine-Let

> **Document Status:** Implemented (Release 2.6): `rtl/sbb04_io/sbb04_io.sv`, instantiated in `rtl/proto_core.sv`  
> **Assigned Tile Footprint:** 1 Tile (see §5 for measured size)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md) (REQ-FR-IO-01..05, REQ-PROT-SPI-01), [SBB-01.md](SBB-01.md), [SBB-03.md](SBB-03.md), [SBB-05.md](SBB-05.md), [SBB-07.md](SBB-07.md) §4 (CSR map), [SBB-08.md](SBB-08.md)  

---

## 1. Architectural Overview

`SBB-04` is everything between the core and the `uio[7:0]` pads: input synchronization and glitch filtering, a latched microcode pin state, four logical output channels with selectable data and output-enable sources (including an SPI clock in all four CPOL/CPHA modes), a crossbar that places each channel on any pad, and a latency-matched CAN arbitration comparator.

```
 uio_in[7:0] ─> 2/3-stage sync ─> glitch filter (bypass/2/4/8) ─> pins_in[7:0] ─┬─> SBB-01 RX data (CSR_DESER_IN_PIN)
                                                                                 ├─> SBB-01 shift clock (CSR_SHIFT_CLK_PIN)
                                                                                 ├─> SBB-03 PIN_HIGH/LOW (CSR_COND_PIN_SEL)
                                                                                 ├─> SBB-06 pin capture (RX_SRC_SEL)
                                                                                 └─> CAN arbitration comparator ─> ARB_LOST
 channel x (x = 0..3)
   data  = CSR_CHx_OUT_SRC: pin latch | TX serializer | line coder | timer clock | glitch pulse | SPI clock
   OE    = CSR_CHx_OE_SRC:  pin latch | fixed input | TX frame active | open drain | fixed output
   pad   = CSR_IO_CROSSBAR_CHx ─> pad registers    ─> uio_out[7:0], uio_oe[7:0]
```

### 1.1 Input Synchronizers
All eight inputs pass through a flip-flop synchronizer of 2 stages (`CSR_IO_SYNC_STAGES[0] = 0`, reset) or 3 stages (`= 1`). The synchronizers use the global reset.

### 1.2 Integrating Glitch Filters
Each input has an up/down counter that counts towards `N` while the synchronized input is 1 and towards 0 while it is 0; the filtered output becomes 1 when the counter reaches `N` and 0 when it reaches 0 (hysteresis). `CSR_IO_GLITCH_CFG[1:0]`: `00` bypass, `01` N = 2, `10` N = 4, `11` N = 8.

- A clean edge is delayed by exactly `N` cycles.
- A pulse shorter than `N` cycles never reaches the output; a pulse of `N` cycles or more does.
- In bypass the counters track the input, so changing the setting does not produce a spurious edge.

The input pipeline latency seen by every consumer is therefore
$$T_{\text{input\_latency}} = T_{\text{sync}}\ (2 \text{ or } 3) + T_{\text{filter}}\ (0, 2, 4 \text{ or } 8) = 2 \dots 11 \text{ cycles.}$$
The reset setting (2 stages, bypass) keeps the 2-cycle latency the core had before SBB-04.

### 1.3 Microcode Pin Latch
`PIN_OE_EN[3:0]` and `PIN_OUT_VAL[3:0]` (microcode bits `[21:18]` and `[25:22]`) are **commands**, not levels. For each channel `x` the pair `{PIN_OE_EN[x], PIN_OUT_VAL[x]}` means:

| `{OE, OUT}` | Command | Latch after the word |
|---|---|---|
| `00` | hold | unchanged |
| `01` | release | OE = 0, OUT = 1 |
| `10` | drive 0 | OE = 1, OUT = 0 |
| `11` | drive 1 | OE = 1, OUT = 1 |

The latch changes at the clock edge that ends the word's cycle. The sequencer masks the word to all zeros while halted, while a `PACE_WAIT` word waits and during bubbles, so the pin state is held through all of them, and through NOPs and delay slots. The latch resets (released, OUT = 1) with the core reset (`CSR_CORE_CTRL[2]`) and the global reset. Release sets OUT = 1 so that a released open-drain channel (OE source `011` with the latch as data source) also floats.

### 1.4 Channel Sources (`CSR_CHx_OUT_SRC`, `CSR_CHx_OE_SRC`)
| `CSR_CHx_OUT_SRC[2:0]` | Channel data |
|---|---|
| `000` | Pin latch OUT (§1.3) |
| `001` | TX serializer output (SBB-01) |
| `010` | Line coder output (SBB-02 `line_coder_out`: NRZ pass-through, NRZI or Manchester per `CSR_LINE_MOD_CONFIG`; updates on the same clock edge as the TX serializer output, so no added latency) |
| `011` | Timer clock: toggles on every Timer 0 strobe (a 50 % square wave at half the strobe rate, e.g. a clock for an external device); a microcode `TIMER_START` of Timer 0 returns it to 0. For SPI use `101`, whose edges line up with the TX serializer. |
| `100` | Glitch pulse (SBB-05) |
| `101` | SPI clock, mode per `CSR_IO_SPI_MODE` (§1.7) |
| `110`–`111` | Reserved, 0 |

| `CSR_CHx_OE_SRC[2:0]` | Channel output enable |
|---|---|
| `000` | Pin latch OE (§1.3) |
| `001` | Fixed input (OE = 0) |
| `010` | TX frame active (OE = SBB-01 `tx_frame_busy`) |
| `011` | Open drain: OE = NOT data, OUT = 0 (drives low or floats; I2C, wired-AND CAN) |
| `100` | Fixed output (OE = 1) |
| `101`–`111` | Reserved, OE = 0 |

### 1.5 Crossbar (`CSR_IO_CROSSBAR_CHx`)
Each channel is placed on pad `CSR_IO_CROSSBAR_CHx[2:0]`. A pad is driven by the **lowest-numbered channel that maps to it and has OE = 1**; a pad no driving channel maps to is an input (`uio_oe = 0`, `uio_out = 0`). Several channels may therefore share a pad and take turns driving it, and a misprogrammed crossbar can never drive one pad from two channels. Inputs are independent of the crossbar: any pad can be read through `pins_in` whether or not a channel drives it.

**Pad registers.** `uio_out` and `uio_oe` are the crossbar output registered once, so every pad changes one clock after the channel logic and is driven straight from a flip-flop. The project's SDC (`tinytapeout/src/base.sdc`) gives 65 % of the clock period to the outside world on every output, on the premise that all outputs are flop-driven, which leaves about 6.75 ns at 50 MHz for clock-to-pad; the unregistered source/OE/priority logic used almost all of it at the slow corner (+0.03 ns slack in the harden that found it). The registers also keep combinational glitches off the pins, which the first harden had fixed for the TX pin (`docs/claude/TT_HARDENING.md` §2.1). All outputs move by the same cycle, so the relative timing of MOSI, SCK and CS, and the glitch pulse width, are unchanged.

**Reset state** (keeps the pre-SBB-04 pinout): channel 0 = TX serializer, fixed output, pad 0; channels 1–3 = pin latch, fixed input, pads 1–3. During and after reset `uio_oe = 0x01` and `uio_out[0]` is high (the TX line idles high), as before.

### 1.6 Latency-Matched CAN Arbitration Comparator (`CSR_IO_ARB_CTRL`)
`CSR_IO_ARB_CTRL` (`0x3E`): `[0]` enable, `[2:1]` arbitration channel. Disabled at reset, because full-duplex protocols (UART, SPI) legitimately receive something different from what they send.

- The arbitration channel's data bit (before the OE logic; for an open-drain channel, 1 = recessive) goes through a 12-stage delay line; the comparator uses the tap equal to $1 + T_{\text{input\_latency}}$ (the pad register, §1.5, plus the input path, §1.2), so the delayed bit and the RX pad (`pins_in[CSR_DESER_IN_PIN]`) line up cycle for cycle whatever the synchronizer and filter settings.
- At `TIMER0_SAMPLE_STROBE` (SBB-05, `CSR_TIMER_SAMPLE_PT`), while a TX frame is active (`tx_frame_busy`), a recessive delayed bit (1) against a dominant bus (0) sets `ARB_LOST`.
- `ARB_LOST` is sticky: it drives `COND_CODE 1011` in SBB-03 and forces the arbitration channel's OE to 0 from the next cycle (the pad one cycle later; the channel floats; a transceiver's TXD pull-up then sends recessive). It clears on the next microcode `SHIFT_LOAD` (new frame) or when arbitration is disabled (`CSR_IO_ARB_CTRL = 0x00`, which `can.pasm` writes upon losing arbitration so the node can subsequently drive the ACK slot and error/overload flags as a receiver).
- In active post-arbitration mode (`CSR_IO_ARB_CTRL[3] = 1`), arbitration loss is suppressed while the latency-matched comparator exposes `bit_monitor_err` to the SBB-03 condition evaluator at `CSR_COND_PIN_SEL = 9`, allowing transmitter microcode (`can.pasm`) to detect bit errors across the delayed transmitted bit and the sampled bus.

### 1.7 SPI Clock (`CSR_CHx_OUT_SRC = 101`, `CSR_IO_SPI_MODE`)
For an SPI master whose MOSI is the TX serializer paced by Timer 0 (`CSR_TX_SHIFTER_CTRL[1:0] = 01`): the serializer changes the data bit at each Timer 0 strobe, and the slave's sampling edge is placed at the Timer 0 sample point (`CSR_TIMER_SAMPLE_PT`, SBB-05; `reload / 2` for a 50 % duty cycle, and it must lie between 1 and the reload value). `CSR_IO_SPI_MODE` (`0x3F`): `[0]` CPHA, `[1]` CPOL, reset `00` (mode 0).

| CPOL CPHA | Mode | Idle | Edge at the bit change | Edge at the sample point | RX sampling edge (`CSR_SHIFT_CLK_PIN[3]`) |
|---|---|---|---|---|---|
| `0 0` | 0 | low | falling | rising | rising (`0`) |
| `0 1` | 1 | low | rising (also at `SHIFT_LOAD`) | falling | falling (`1`) |
| `1 0` | 2 | high | rising | falling | falling (`1`) |
| `1 1` | 3 | high | falling (also at `SHIFT_LOAD`) | rising | rising (`0`) |

- A frame of `n` bits produces exactly `n` sampling edges and `2n` transitions; outside TX frames the clock is at its idle level. With CPHA = 1 the leading edge of the first bit comes with `SHIFT_LOAD`, and there is no edge at the Timer 0 strobe that ends the frame (SBB-01 `tx_last_bit`).
- The microcode starts Timer 0 in the `SHIFT_LOAD` word (`TIMER_START`), so the first bit lasts a full period; `TIMER_START` also returns the CPHA = 0 phase to 0.
- Each phase (CPHA = 0 and CPHA = 1) is its own flip-flop and CPOL/CPHA only select and invert it, so the pad never sees a combinational glitch when the frame ends (where TX-busy and the phase change on the same edge).
- MISO: the RX deserializer runs on the external clock (`CSR_RX_SHIFTER_CTRL[1:0] = 11`) with `CSR_SHIFT_CLK_PIN` pointing at the SCK pad and the sampling edge from the table. Pads can be read while driven (§1.5), and SCK and MISO pass through the same synchronizer and filter, so the capture is independent of the input latency (§1.2).
- CS: a pin latch channel, driven 0 at least one word before the `SHIFT_LOAD` word (with CPHA = 1 the first SCK edge comes with `SHIFT_LOAD`) and released after the frame.
- Not for I2C SCL: SDA from the TX serializer would change on the same edge as SCL falls, with no hold time. I2C is driven with the pin latch commands and open-drain channels (see `tests/oracles/README.md`).

---

## 2. Microcode Control Bitfields

| Bit Range | Field Name | Width | Function |
|---|---|---|---|
| `[25:22]` | `PIN_OUT_VAL` | 4 bits | Pin latch command, OUT half (§1.3). |
| `[21:18]` | `PIN_OE_EN` | 4 bits | Pin latch command, OE half (§1.3): `{OE, OUT}` = `00` hold, `01` release, `10` drive 0, `11` drive 1. |

`SHIFT_LOAD` [46] also clears `ARB_LOST` and starts the CPHA = 1 SPI clock phase; `TIMER_START` [17] with `TIMER_SEL` [16] = 0 returns the timer clock and the CPHA = 0 SPI clock phase to 0.

---

## 3. CSR Summary (authoritative map: [SBB-07.md](SBB-07.md) §4)

| Address | Register | Bits | Reset |
|---|---|---|---|
| `0x30`, `0x32`, `0x34`, `0x36` | `CSR_CH0..3_OUT_SRC` | `[2:0]` | CH0 `001`, CH1–3 `000` |
| `0x31`, `0x33`, `0x35`, `0x37` | `CSR_CH0..3_OE_SRC` | `[2:0]` | CH0 `100`, CH1–3 `001` |
| `0x38`–`0x3B` | `CSR_IO_CROSSBAR_CH0..3` | `[2:0]` | 0, 1, 2, 3 |
| `0x3C` | `CSR_IO_SYNC_STAGES` | `[0]` | 0 (2 stages) |
| `0x3D` | `CSR_IO_GLITCH_CFG` | `[1:0]` | `00` (bypass) |
| `0x3E` | `CSR_IO_ARB_CTRL` | `[0]` enable, `[2:1]` channel | 0 |
| `0x3F` | `CSR_IO_SPI_MODE` | `[0]` CPHA, `[1]` CPOL | 0 (mode 0) |

All are read/write from the host and from microcode `CSR_STROBE`.

---

## 4. Verification

- **Unit bench** `sim/regress/tb_sbb04_io.sv` (102 checks; tests 2–6 check the crossbar output before the pad registers, the CAN bus model runs through the registered pads): synchronizer latency 2/3; filter latency `2 + N` on both edges and rejection of every pulse shorter than `N` for N = 2, 4, 8; pin latch commands, hold across zero words, core reset; every data and OE source including open drain and fixed output; the SPI clock in all four modes (idle level, edge at `SHIFT_LOAD`, sample point and bit change, no edge at the frame end, `TIMER_START`); crossbar mapping, channel priority on a shared pad, undriven pads are inputs; arbitration with the sample strobe on every cycle of random 20-cycle bits for all eight sync/filter settings (no false trip, while the undelayed comparison would differ), trip on a dominant bus during a recessive bit, the 1-cycle OE override, stickiness until `SHIFT_LOAD`, and gating by enable, TX frame and channel; the pads equal the crossbar output one cycle earlier over 400 random cycles, and their reset state. Mutations of the delay tap (±1, the pre-register tap), unregistered pads, the filter threshold, the hold command, the channel priority, the TX-frame gate, the 3-stage select, and of the SPI clock (toggle instead of phase, no TX-frame gate, CPHA = 1 edge at the frame end or missing at `SHIFT_LOAD`, CPOL or CPHA ignored) are each caught by this bench and by Test 12.
- **Integration** `sim/regress/tb_proto_core.sv` Tests 8–12: a 6-cycle glitch over the UART RX sample point corrupts the byte with the filter bypassed and is removed by the 8-cycle filter (3-stage sync, 11 cycles latency, 16 clk/bit); CSR reset values and 3-bit readback; microcode pin commands through the crossbar held across `PACE_WAIT` and halt, open drain, released by core reset; the TX channel remapped to `uio[3]` and back; an SPI master in modes 0–3 (MOSI = TX serializer on `uio[0]`, SCK = source `101` on `uio[4]`, CS = pin latch on `uio[6]`, MOSI looped to `uio[5]` as MISO, RX deserializer clocked by the SCK pad) where a tb slave and the RX FIFO both receive two bytes per mode, with 16 sampling edges and 32 SCK transitions inside CS (CS asserted one word before `SHIFT_LOAD`), MOSI setup 7 and hold 9 clocks around each sampling edge (16 clk/bit), and the odd modes run with 7 cycles of input latency. The UART TX/RX tests, the FPGA loopback bench and the TLA+ replay run unchanged on the new input path.
- **Assertions** (`FORMAL_SBB04`): open drain never drives high; after `ARB_LOST` the arbitration channel does not drive (except while the CAN engine drives ACK or an error flag); an undriven pad outputs 0. The one-driver-per-pad property holds by construction (§1.5), which replaces the Release 2.4 requirement that software never map two driving channels to one pad.

---

## 5. Physical Area

| Sub-Component | Flip-Flops | Notes |
|---|---|---|
| Synchronizers | 24 | 3 per pad; the 2-stage setting taps the second |
| Glitch filters | 40 | 4-bit counter + output per pad |
| Pin latch, timer clock, SPI clock phases | 11 | |
| Arbitration delay line + `ARB_LOST` | 13 | 12-stage delay, sticky flag |
| Pad registers | 16 | `uio_out`, `uio_oe` |
| **Total** | **104** | Yosys generic synthesis: 766 cells before technology mapping; the hardened total is recorded in `tinytapeout/README.md`. |
