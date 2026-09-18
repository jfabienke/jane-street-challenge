# SBB-04: I/O Conditioning & Crossbar Matrix Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.2)  
> **Assigned Tile Footprint:** 1 Tile (~430 equivalent standard cells)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [docs/reviews/REVIEW-2.md](docs/reviews/REVIEW-2.md)  

---

## 1. Architectural Overview & Datapath Components

`SBB-04` conditions external asynchronous signals entering the chip across `uio[7:0]`, routes signals through a flexible crossbar matrix, and provides cycle-accurate output driving with bus arbitration.

### 1.1 Multi-Stage DFF Synchronizers & Calibrated Latency Budget (~150 cells)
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
   - `00` = Microcode literal (`PIN_OUT_VAL[x]`)
   - `01` = Serializer bit output (from `SBB-01.md`)
   - `02` = Line-coder modulated output (from `SBB-02.md`, NRZ/NRZI/Manchester)
   - `03` = Timing / Baud clock strobe out (from `SBB-05.md`, for SCK/SCL generation)
   - `04` = Hardware glitch pulse out (from `SBB-05.md`)
2. **Output Enable Source Selection (`CSR_CHx_OE_SRC`):**
   - `0` = Microcode literal (`PIN_OE_EN[x]`)
   - `1` = Autonomous protocol OE (e.g. I2C ACK release, CAN dominant/recessive)
3. **Physical Pin Mapping (`CSR_IO_CROSSBAR_CH0..CH3`):**
   - Maps each of the 4 logical output channels to any physical pin in `uio[7:0]`.
4. **Input Pin Selection (`CSR_DESER_IN_PIN` & `CSR_COND_PIN_SEL`):**
   - `CSR_DESER_IN_PIN`: 3-bit selector routing any physical `uio[7:0]` pin to the SBB-01/SBB-02 deserializer.
   - `CSR_COND_PIN_SEL`: 3-bit selector specifying which physical `uio[7:0]` pin is evaluated by `COND_CODE = Pin High / Pin Low` in the sequencer ([SBB-03.md](SBB-03.md)).

### 1.4 Real-Time CAN Bus Arbitration Lost Comparator (~30 cells)
- Concurrently samples the transmitted bit against the sampled RX bus level during arbitration.
- **Arbitration Backoff Rule:** If the transmitter drives Recessive (High-Z / OE=0) but samples Dominant (Low) on the bus, the hardware immediately asserts the `ARB_LOST` flag to the sequencer ([SBB-03.md](SBB-03.md)) and forces output drivers into high-impedance within 1 clock cycle.

---

## 2. Microcode Control Bitfields

I/O pin controls are driven by bits [25:18] of the 64-bit microcode word ([SBB-08.md](SBB-08.md)):

| Bit Range | Field Name | Width | Function & Architectural Description |
|---|---|---|---|
| `[25:22]` | `PIN_OUT_VAL` | 4 bits | Microcode literal levels for crossbar logical channels [3:0] (active when `CSR_CHx_OUT_SRC = 00`). |
| `[21:18]` | `PIN_OE_EN` | 4 bits | Output enable masks for crossbar channels [3:0]: `0` = High-Z / Input, `1` = Active Output. |

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **8-Channel Multi-Stage Synchronizers** | ~150 cells | 24 D-flip-flops across 8 channels. |
| **8-Channel Glitch Filter Counters** | ~150 cells | Up/down integration counters and comparators. |
| **Crossbar Matrix & Output Source Muxes** | ~100 cells | 8:4 routing multiplexers, source selectors, OE drivers. |
| **CAN Arbitration Lost Comparator** | ~30 cells | Level comparator and single-cycle backoff latch. |
| **TOTAL FOR SBB-04** | **~430 cells** | **Occupies <1 Tiny Tapeout tile (<45% density).** |

---

## 4. Formal Verification Invariants

```systemverilog
// Mutual exclusion: Output enable must never be active on pins designated as external inputs:
assert property (@(posedge clk) (csr_ch0_input_only) |-> !pin_oe_ch0);

// Glitch filter rejection: Sub-threshold pulses do not propagate to the filtered output:
assert property (@(posedge clk) (glitch_filter_en && (glitch_filter_count < glitch_threshold)) 
                 |-> (filtered_pin == $past(filtered_pin)));

// CAN Arbitration Backoff: Losing arbitration disables output driver on the immediate next cycle:
assert property (@(posedge clk) (can_mode && tx_recessive && rx_dominant) 
                 |-> ##1 (pin_oe_ch0 == 1'b0 && arb_lost == 1'b1));
```
