# SBB-04: I/O Conditioning & Crossbar Matrix Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.1)  
> **Assigned Tile Footprint:** 1 Tile (~400 equivalent standard cells)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [REVIEW.md](REVIEW.md)  

---

## 1. Architectural Overview & Datapath Components

`SBB-04` conditions external asynchronous signals entering the chip across `uio[7:0]` and drives bidirectional pad lines with cycle accuracy.

### 1.1 Multi-Stage DFF Synchronizers & Latency Budget (~150 standard cells)
- **Metastability Hardening:** All 8 bidirectional inputs pass through dedicated flip-flop synchronizers configurable via `CSR_IO_SYNC_STAGES` ([SBB-07](SBB-07.md)) for 2-stage or 3-stage synchronization.
- **Explicit Input Latency Budget:** External pin transitions are **not** instantaneous. Total input pipeline latency before evaluation by the sequencer ([SBB-03](SBB-03.md)) is strictly bounded by:
  $$T_{\text{input\_latency}} = T_{\text{sync}}\ (2\text{ or }3\text{ cycles}) + T_{\text{filter}}\ (0, 2, 4, \text{ or } 8\text{ cycles}) = 2\text{ to }11\text{ clock cycles}$$
  *(All protocol state machine timings, CAN arbitration sample points, and timestamping equations account for this calibrated pipeline latency).*

### 1.2 Digital Glitch Filtering Logic (~150 standard cells)
- Up/down digital integration counters configurable via `CSR_IO_GLITCH_CFG`:
  - `00` = Bypass (0 cycles)
  - `01` = 2-Cycle Filter
  - `10` = 4-Cycle Filter
  - `11` = 8-Cycle Filter
- Rejects sub-clock bounce spikes on noisy automotive CAN buses and open-drain I2C edges.

### 1.3 4-Channel Pin-Mux Crossbar & Tri-State Drivers (~100 standard cells)
To optimize microcode word width, the 64-bit microcode word carries 4 logical output channels (`PIN_OUT_VAL[3:0]`, `PIN_OE_EN[3:0]`). These 4 logical channels are dynamically routed to any of the 8 physical `uio[7:0]` pins via memory-mapped crossbar registers:
- `CSR_IO_CROSSBAR_CH0`: Maps Logical Channel 0 (Serial Data Out/In) to physical `uio[X]`.
- `CSR_IO_CROSSBAR_CH1`: Maps Logical Channel 1 (Clock / SCL Out) to physical `uio[Y]`.
- `CSR_IO_CROSSBAR_CH2`: Maps Logical Channel 2 (Chip Select / Output Enable) to physical `uio[Z]`.
- `CSR_IO_CROSSBAR_CH3`: Maps Logical Channel 3 (Auxiliary / Glitch Trigger) to physical `uio[W]`.
- **Open-Drain Support:** Driving logical `0` asserts active low (`PIN_OE_EN = 1, PIN_OUT_VAL = 0`). Driving logical `1` releases the line to high-impedance pull-up (`PIN_OE_EN = 0`).

---

## 2. Microcode Control Bitfields

I/O pin controls are driven by bits [25:18] of the 64-bit microcode word ([SBB-08](SBB-08.md)):

| Bit Range | Field Name | Width | Function & Architectural Description |
|---|---|---|---|
| `[25:22]` | `PIN_OUT_VAL` | 4 bits | Direct logic levels driven onto crossbar logical channels [3:0]. |
| `[21:18]` | `PIN_OE_EN` | 4 bits | Output enable masks for crossbar channels [3:0]: `0` = High-Z / Input, `1` = Active Output. |

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **8-Channel Multi-Stage Synchronizers** | ~150 cells | 24 D-flip-flops across 8 channels. |
| **8-Channel Glitch Filter Counters** | ~150 cells | Up/down integration counters and comparators. |
| **Crossbar Matrix & Tri-State Control Logic**| ~100 cells | 8:4 crossbar multiplexers and OE driver gates. |
| **TOTAL FOR SBB-04** | **~400 cells** | **Occupies <1 Tiny Tapeout tile (<40% density).** |

---

## 4. Formal Verification Invariants

```systemverilog
// Mutual exclusion: Output enable must never be active on pins designated as external inputs:
assert property (@(posedge clk) (csr_ch0_input_only) |-> !pin_oe_ch0);

// Glitch filter rejection: Single-cycle spikes must not alter internal sampled state:
assert property (@(posedge clk) ($rose(raw_pin) && ##1 !raw_pin && filter_enabled) |-> !filtered_pin);
```
