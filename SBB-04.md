# SBB-04: I/O Conditioning & Crossbar Matrix Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.4 — Frozen Baseline)  
> **Assigned Tile Footprint:** 1 Tile (~450 equivalent standard cells)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-02.md](SBB-02.md), [SBB-03.md](SBB-03.md), [SBB-05.md](SBB-05.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md)  

---

## 1. Architectural Overview & Datapath Components

`SBB-04` interfaces internal ASIC datapath engines to the physical outside world via `uio[7:0]`, providing metastability synchronization, programmable glitch filtering, full pin multiplexing, and physical CAN arbitration monitoring.

```
+---------------------------------------------------------------------------------------+
|                                    SBB-04 MATRIX                                      |
|                                                                                       |
|  [TRANSMIT CROSSBAR] (Channels 0..3)                                                  |
|  Source Mux (CSR_CHx_OUT_SRC) ───┐                                                    |
|  - 000: Microcode PIN_OUT_VAL[x] ├──> Output Driver ───> Pin Crossbar ───> uio[7:0]   |
|  - 001: TX Serializer Out        │          ^             (CSR_IO_CROSSBAR_CHx)      |
|  - 010: Line Coder Out           │          │                                        |
|  - 011: Timer Baud Clock Strobe  │          │                                        |
|  - 100: Glitch Pulse Out         │          │                                        |
|                                             │                                        |
|  OE Mux (CSR_CHx_OE_SRC) ───────────────────┘                                        |
|  - 00: Microcode PIN_OE_EN[x]                                                         |
|  - 01: Fixed Input (OE = 0)                                                           |
|  - 10: TX Frame Active (OE = TX_BUSY)                                                 |
|  - 11: Open-Drain Active-Low (OE = !Bit, OUT = 0)                                     |
|                                                                                       |
|  [RECEIVE SYNCHRONIZATION & ROUTING]                                                  |
|  uio[7:0] ───> [2/3-Stage Sync] ───> [Glitch Filter] ───┬───> CSR_DESER_IN_PIN (Data) |
|                                                         ├───> CSR_SHIFT_CLK_PIN (Clock)|
|                                                         ├───> CSR_COND_PIN_SEL (Cond) |
|                                                         └───> [Latency-Matched CAN Arb|
|                                                                Comparator + Sample Strobe]
+---------------------------------------------------------------------------------------+
```

---

### 1.1 Input Metastability Synchronizers (~150 cells)
- **Metastability Hardening:** All 8 bidirectional inputs pass through dedicated flip-flop synchronizers configurable via `CSR_IO_SYNC_STAGES` ([SBB-07.md](SBB-07.md)) for 2-stage or 3-stage synchronization.
- **Calibrated Input Pipeline Latency:** External pin transitions sit behind a calibrated pipeline delay:
  $$T_{\text{input\_latency}} = T_{\text{sync}}\ (2\text{ or }3\text{ cycles}) + T_{\text{filter}}\ (0, 2, 4, \text{ or } 8\text{ cycles}) = 2\text{ to }11\text{ clock cycles}$$
  *(All protocol state machine sample points, CAN arbitration timing, and timestamping equations account for this calibrated pipeline latency).*

### 1.2 Digital Glitch Filtering Logic (~150 cells)
- Up/down digital integration counters configurable via `CSR_IO_GLITCH_CFG`:
  - `00` = Bypass (0 cycles)
  - `01` = 2-Cycle Filter
  - `10` = 4-Cycle Filter
  - `11` = 8-Cycle Filter
- Rejects sub-clock bounce spikes on noisy automotive CAN buses and open-drain I2C edges.

### 1.3 Logical Channel Crossbar Matrix & Source Multiplexing (~100 cells)
The 64-bit microcode word controls 4 logical channels (`PIN_OUT_VAL[3:0]`, `PIN_OE_EN[3:0]`). `SBB-04` provides full source and destination multiplexing in CSR space ([SBB-07.md](SBB-07.md)):

1. **Output Source Selection (`CSR_CHx_OUT_SRC`):**
   - `000` = Microcode literal (`PIN_OUT_VAL[x]`)
   - `001` = TX Serializer bit output (from `SBB-01.md`)
   - `010` = Line-coder modulated output (from `SBB-02.md`, NRZ/NRZI/Manchester)
   - `011` = Timing / Baud clock strobe out (from `SBB-05.md`, for SCK/SCL generation)
   - `100` = Hardware glitch pulse out (from `SBB-05.md`)
2. **Output Enable Source Selection (`CSR_CHx_OE_SRC`):**
   - `00` = Microcode literal (`PIN_OE_EN[x]`)
   - `01` = Fixed Input (`OE = 0`, High-Z)
   - `10` = TX Frame Active (asserts `OE = 1` while TX serializer is actively transmitting)
   - `11` = Open-Drain Active-Low (`OE = 1` when data bit is 0, `OE = 0` when data bit is 1; drives Low or High-Z for I2C and CAN)
3. **Physical Pin Mapping (`CSR_IO_CROSSBAR_CH0..CH3`):**
   - Maps each of the 4 logical output channels to any physical pin in `uio[7:0]` via dedicated byte registers `0x38`–`0x3B`.
4. **Input Routing Selectors:**
   - `CSR_DESER_IN_PIN` (`0x15`): 3-bit selector routing any physical `uio[7:0]` pin to the SBB-01 RX deserializer.
   - `CSR_SHIFT_CLK_PIN` (`0x14`): 3-bit selector routing any physical `uio[7:0]` pin to the SBB-01 external shift clock input.
   - `CSR_COND_PIN_SEL` (`0x07`): 3-bit selector specifying which physical `uio[7:0]` pin is evaluated by `COND_CODE = Pin High / Pin Low` in the sequencer ([SBB-03.md](SBB-03.md)).

### 1.4 Latency-Matched CAN Bus Arbitration Lost Comparator (~50 cells)
In CAN networks, transceiver propagation delays, cable delays, and the input synchronizer + glitch filter delay ($T_{\text{input\_latency}} = 2\dots 11\text{ cycles}$) mean that the sampled RX line is delayed relative to internal TX transmission.
- **Delay-Matched Reference:** The transmitted TX bit is passed through an internal programmable shift delay line ($T_{\text{delay}} = T_{\text{input\_latency}}$ cycles) matching the exact synchronizer and filter depth.
- **Sample-Point Strobe Qualification:** The arbitration comparator evaluates only upon assertion of the bit sample-point strobe (`TIMER0_SAMPLE_STROBE` from [SBB-05.md](SBB-05.md)), typically positioned at 75%–80% of the nominal bit period.
- **Arbitration Backoff Rule:** If the delayed TX bit was Recessive (1 / High-Z) and the sampled RX bus level is Dominant (0 / Low) at the sample point:
  1. `SBB-04` immediately asserts the `ARB_LOST` condition flag to the sequencer ([SBB-03.md](SBB-03.md)).
  2. The hardware automatically overrides the output enable, forcing the channel into High-Z within 1 clock cycle to prevent bus corruption.

---

## 2. Microcode Control Bitfields

I/O pin controls are driven by bits [25:18] of the 64-bit microcode word ([SBB-08.md](SBB-08.md)):

| Bit Range | Field Name | Width | Function & Architectural Description |
|---|---|---|---|
| `[25:22]` | `PIN_OUT_VAL` | 4 bits | Microcode literal levels for crossbar logical channels [3:0] (active when `CSR_CHx_OUT_SRC = 000`). |
| `[21:18]` | `PIN_OE_EN` | 4 bits | Output enable masks for crossbar channels [3:0]: `0` = High-Z / Input, `1` = Active Output. |

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **8-Channel Multi-Stage Synchronizers** | ~150 cells | 24 D-flip-flops across 8 channels. |
| **8-Channel Glitch Filter Counters** | ~150 cells | Up/down integration counters and comparators. |
| **Crossbar Matrix & Output/OE Source Muxes**| ~100 cells | 8:4 routing multiplexers, source selectors, OE logic. |
| **Latency-Matched CAN Arb Comparator** | ~50 cells | Delay line, sample-strobe qualifier, and backoff latch. |
| **TOTAL FOR SBB-04** | **~450 cells** | **Occupies <1 Tiny Tapeout tile (<45% density).** |

---

## 4. Formal Verification Invariants

```systemverilog
// Crossbar uniqueness: no two logical channels with OE asserted may map to the same physical pin.
// (Several pins may legitimately be outputs at once, e.g. SPI master SCK/MOSI/CS, so OE is NOT one-hot.)
assert property (@(posedge clk) !(ch_oe[0] && ch_oe[1] && csr_xbar_ch0 == csr_xbar_ch1));
assert property (@(posedge clk) !(ch_oe[0] && ch_oe[2] && csr_xbar_ch0 == csr_xbar_ch2));
assert property (@(posedge clk) !(ch_oe[0] && ch_oe[3] && csr_xbar_ch0 == csr_xbar_ch3));
assert property (@(posedge clk) !(ch_oe[1] && ch_oe[2] && csr_xbar_ch1 == csr_xbar_ch2));
assert property (@(posedge clk) !(ch_oe[1] && ch_oe[3] && csr_xbar_ch1 == csr_xbar_ch3));
assert property (@(posedge clk) !(ch_oe[2] && ch_oe[3] && csr_xbar_ch2 == csr_xbar_ch3));

// CAN Arbitration Backoff: Losing arbitration forces OE to 0 within 1 cycle:
assert property (@(posedge clk) (arb_lost_strobe) |-> ##1 (!uio_oe[can_tx_pin]));

// Open-drain safety: Under open-drain mode, pin output data is strictly tied low:
assert property (@(posedge clk) (csr_oe_src == 2'b11) |-> (uio_out[pin] == 1'b0));
```
