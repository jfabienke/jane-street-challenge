# SBB-05: Timing, Pacing & Fractional-N Baud Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.4 — Frozen Baseline)  
> **Assigned Tile Footprint:** 2 Tiles (~900–1,100 equivalent standard cells; synthesized: 1,127 cells, 16,332 µm²)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-04.md](SBB-04.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [SBB-09.md](SBB-09.md)  

---

## 1. Architectural Overview & Pacing Subsystems

`SBB-05` provides cycle-accurate timing delays, baud rate clocks, pulse measurements, and hardware timestamping without burning sequencer cycles.

### 1.1 Dual Synchronous Down-Counters & RX Pacing (~300 cells)
- **Timer 0 (TX Bit-Rate Pacing Down-Counter):**
  - Reloaded from `CSR_TIMER0_RELOAD_LO/HI` (`0x08`/`0x09`) via SBB-07 CSR writes (or microcode `IMM` mapped to CSR).
  - Emits a single-cycle strobe upon reaching terminal count (`TIMER0_ZERO`), which can branch execution, gate the sequencer via `PACE_WAIT`, or clock the SBB-01 TX serializer autonomously.
  - Emits `TIMER0_SAMPLE_STROBE` when the down-counter matches `CSR_TIMER_SAMPLE_PT` (`0x0E`), providing a programmable intermediate strobe (e.g. at remaining count $t = N - 1 - e$ for an $e$-cycle sample point) to qualify CAN arbitration checks or pin sampling. SBB-04 also places the sampling edge of its SPI clock output at this strobe ([SBB-04.md](SBB-04.md) §1.7).
- **Timer 1 (Dual-Mode: RX Bit Clock / Watchdog Counter):**
  - Reloaded from `CSR_TIMER1_RELOAD_LO/HI` (`0x0B`/`0x0C`).
  - **Mode A (Asynchronous RX Bit Clock & Edge Resynchronization):** When armed by the SBB-01 start-edge detector on a falling RX edge or by SBB-02 `sof_sync` / `CSR_TIMER_RESYNC` (`0x47`), Timer 1 initializes with a half-bit delay:
    $$T_{1/2} = \left\lfloor \frac{N}{2} \right\rfloor$$
    or, when `CSR_TIMER_RESYNC[3]` (`SAMPLE_PT_ARM`) is set, with $N - 1 - \text{CSR\_TIMER\_SAMPLE\_PT}$ (programmable sample point, e.g. 75% of the bit period). `CSR_TIMER_RESYNC` (`0x47`) also provides autonomous edge resynchronization on `CSR_DESER_IN_PIN`: `[0]` enables it, `[2:1]` selects the edge (`00` falling, `01` rising, `1x` both), and `[4]` suppresses resynchronization while `tx_frame_busy` is active. Upon reaching zero at the sample point, Timer 1 clocks the RX deserializer and reloads with the full-bit period $N$. When armed by hardware (`timer1_arm_half_bit`, `timer1_arm_full_bit`, or resync), the effective mode is immediately forced to Periodic, preventing swallowed starts if previously in microcode HALT.
  - **Mode B (Frame Watchdog & Timeout):** When RX clocking is external or disabled, Timer 1 runs as a general-purpose countdown timer to detect bus timeouts, missing ACKs, or deadlocks.
- **Decoupled Prescalers:** Independent 7-bit prescaler counters (`prescaler0_cnt` and `prescaler1_cnt`) are clocked by the reference clock and shared `CSR_PRESCALER_DIV` divisor, each reset exclusively by its own timer start to ensure zero cross-timer stretch or phase disturbance when $P > 1$.

### 1.2 Additive Fractional-N Baud Generator (~170 cells)
Dual 8-bit accumulators supplement the 16-bit integer counters to synthesize exact non-integer baud rates for both TX and RX:
$$\text{Average Bit Period } T = N + \frac{F}{256}\text{ clock cycles}$$
- **Integer Reload ($N$):** Programmed into `CSR_TIMER0_RELOAD_LO/HI` (Timer 0) or `CSR_TIMER1_RELOAD_LO/HI` (Timer 1).
- **Fractional Step ($F$):** Programmed into `CSR_TIMER0_FRAC` (`0x0A`, Timer 0) and `CSR_TIMER1_FRAC` (`0x0D`, Timer 1).
- **Cycle-Stretch Logic:** On every timer expiration, the respective 8-bit phase accumulator adds $F$. Whenever the accumulator overflows ($\ge 256$), the down-counter reload value is incremented by $+1$ for that single cycle ($N+1$).
- **Deterministic Restart & Stretch Sequence:** On a timer start strobe (`ucode_timer_start` or RX auto-arm), `phase_acc` is synchronously cleared to 0 and the un-stretched reload value ($N-1$) is loaded. Therefore, Period 1 is always exactly $N$ clock cycles, and fractional phase accumulation begins at the first terminal count (e.g. for $N=4, F=128$, the period sequence is $4, 4, 5, 4, 5, 4, 5\dots$). SBB-09's phase solver and golden oracles model this exact start-phase sequence.
- **Bounded Phase Jitter:** Jitter is strictly bounded to $\pm 1$ clock cycle ($1/N$ relative phase error, e.g. $0.23\%$ for 115.2 kbaud at 50 MHz; $1.8\%$ for 8× oversampled UART; $10\%$ for CAN-FD 5.0 Mbit/s) with zero long-term cumulative phase drift across both TX and RX.

### 1.3 32-Bit Freerunning Hardware Timestamp Counter (~390 cells)
- A 32-bit freerunning synchronous counter incrementing on every clock cycle.
- **Single-Cycle Latch:** Latches the instantaneous 32-bit count into shadow registers (`CSR_TIMESTAMP_B0..B3`, `0x42`–`0x45`).
- **Trigger Source Selection (`CSR_TIMESTAMP_CFG[1:0]`, `0x46`):**
  - `00`: Physical pin edge on `CSR_COND_PIN_SEL`
  - `01`: HFT symbol hash match from SBB-01
  - `10`: Microcode explicit strobe
  - `11`: Start of frame: the SBB-02 RX sync-word match (`sync_hit`, e.g. the Ethernet SFD) while `CSR_SYNC_CTRL[0]` is set, otherwise the RX start edge (SBB-01 half-bit arm) or the CAN SOF. With the detector, the capture is a fixed 5 clocks after the last SFD mid-bit edge on the pin (`tb_proto_core` Test 20), the same for every frame.
- **Edge Polarity Configuration (`CSR_TIMESTAMP_CFG[3:2]`):** `00` = Disabled (reset default; pin capture off), `01` = Rising edge, `10` = Falling edge, `11` = Both edges.
- **Manual Capture Strobe (`CSR_TIMESTAMP_CFG[4]`):** Edge-detected inside SBB-05 on a $0 \to 1$ transition, emitting a single-cycle capture strobe. While bit 4 remains high, the shadow register does not re-latch, preventing byte-tearing across sequential reads of `B0..B3`. Software clears bit 4 to 0 to re-arm.
- **Exported Wall Clock:** The continuous 32-bit count is exported as `freerun_timestamp[31:0]` for cross-block observability.

### 1.4 Cycle-Exact (20 ns) Hardware Glitch Pulse Generator (~130 cells)
- An 8-bit down-counter configured via `CSR_GLITCH_WIDTH` (`0x40`) that outputs a high/low pulse configurable down to a **single clock cycle ($20\text{ ns}$ at 50 MHz)**.
- Triggered by `CSR_GLITCH_TRIGGER[2:0]` (`0x41`) condition multiplexer:
  - `0`: Disabled / Off
  - `1`: Manual software trigger (`CSR_GLITCH_TRIGGER[0] = 1`)
  - `2`: Timer 0 terminal count (`timer0_zero`)
  - `3`: Timer 1 terminal count (`timer1_zero`)
  - `4`: Physical pin edge on `CSR_COND_PIN_SEL` (inherits `CSR_TIMESTAMP_CFG[3:2]` edge polarity filter)
  - `5`: CAN sample point strobe (`timer0_sample_strobe`)
  - `6`: HFT symbol hash match (`hft_match`)
  - `7`: Reserved
- Sticky trigger flag `glitch_trig` (`COND_GLITCH_TRIG`) is cleared via `CSR_GLITCH_TRIGGER[7]` (W1C).
- Routes to a pad through any crossbar channel with `CSR_CHx_OUT_SRC = 100` ([SBB-04.md](SBB-04.md) §1.4).

### 1.5 Dedicated Event Latch (`CSR_EVENT_LATCH_CTRL`, `0x4B`)
- A dedicated sticky event latch (`event_latch`, exposed to the sequencer as `CSR_COND_PIN_SEL = 10`) implemented in `sbb05_time.sv` with its own configuration CSR (`CSR_EVENT_LATCH_CTRL` at `0x4B`), completely independent of `CSR_GLITCH_TRIGGER`, `CSR_COND_PIN_SEL[2:0]`, and `CSR_TIMESTAMP_CFG[3:2]`:
  - **`[2:0]` (`PIN_SEL`):** Selects the physical pin in `uio_in[7:0]` watched by the event latch's own edge/level detector.
  - **`[4:3]` (`MODE`):** Mode qualifier whose meaning depends on `SRC_SEL[6:5]` (`00` = Disabled at reset).
  - **`[6:5]` (`SRC_SEL`):** Selects the event source that sets `event_latch`:
    - `00` (Pin Edge): watches `uio_in[PIN_SEL]` with `MODE` = `01` rising edge, `10` falling edge, `11` both edges (`00` disabled).
    - `01` (Pin Level / Pulse Catch): watches `uio_in[PIN_SEL]` with `MODE` = `01` high level, `10` low level, `11` both edges (`00` disabled).
    - `10` (Timer Terminal Zero): latches `timer0_zero` when `MODE[0] = 1` and/or `timer1_zero` when `MODE[1] = 1`.
    - `11` (Match): latches `sfd_event` (RX sync-word / SOF) when `MODE[0] = 1` and/or `hft_match` when `MODE[1] = 1`.
  - **`[7]` (`CLEAR`, W1C):** Writing `1` to bit 7 clears `event_latch` (`clear_event_latch` takes priority over `eff_event_trig` in the clear cycle; reads back as `0`).
- **Architectural Decoupling:** Because `event_latch` has its own source, pin, and edge/level mode fields, protocols such as 10BASE-T (`eth_10baset.pasm`) can latch RD wire Manchester activity (`CSR_EVENT_LATCH_CTRL = 0x9A`: pin `uio[2]`, both edges + W1C clear; `0xAA`: pin `uio[2]` high-level catch + W1C clear) and branch on `CSR_COND_PIN_SEL = 10` (`event_latch`) for 2-bit-time carrier-sense deferral, in-flight collision detection, and single-NLP link pulse filtering while `CSR_GLITCH_TRIGGER` (`0x41 = 0x03`) simultaneously drives 100 ns NLP link pulses from `timer1_zero`.

### 1.6 Host RP2040 Reference Clock Settings
To ensure exact integer division, the companion RP2040 PLL is configured to integer multiples:
- **48.0 MHz (USB):** Standard rated: 96 MHz PLL / 2. (Overclocked option: 144 MHz PLL / 3).
- **50.0 MHz (CAN-FD):** Standard rated: 100 MHz PLL / 2. (Overclocked option: 150 MHz PLL / 3).
- **60.0 MHz (10BASE-T):** Standard rated: 120 MHz PLL / 2. Provides 3 exact samples per 50 ns half-bit.

---

## 2. Microcode Control Bitfields

Timing controls are driven by bits [17:13] of the 64-bit microcode word ([SBB-08.md](SBB-08.md)):

| Bit | Field Name | Width | Function & Architectural Description |
|---|---|---|---|
| `[17]` | `TIMER_START` | 1 bit | Strobes countdown reload on selected timer. |
| `[16]` | `TIMER_SEL` | 1 bit | Selects target timer: `0` = Timer 0 (TX baud pacer), `1` = Timer 1 (RX bit clock / watchdog). |
| `[15:14]` | `TIMER_MODE` | 2 bits | `00` = One-Shot, `01` = Periodic Auto-Reload, `10` = Reserved (behaves as `01`), `11` = Halt. Fractional-N cycle stretching applies in modes `00`/`01` whenever `CSR_TIMERx_FRAC ≠ 0`; it is not a separate mode. |
| `[13]` | `PACE_WAIT` | 1 bit | Sequence Gating: Halts sequencer until active timer expires (zero-overhead wait). |

---

## 3. Physical Area & Gate Count Breakdown
 
| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **Dual 16-Bit Synchronous Down-Counters** | ~300 cells | 32 DFFs, loadable decrementers, terminal zero comparators, RX half-bit arming, immediate start from HALT. |
| **Dual Additive Fractional-N Accumulators**| ~170 cells | Dual 8-bit adders, phase accumulator registers (18 DFFs), synchronous clear on start, combinational cycle stretch. |
| **32-Bit Freerunning Timestamp Counter** | ~395 cells | 32-bit counter, 32-bit shadow capture registers, edge-detected manual strobe (65 DFFs), 4-way trigger selector. |
| **Cycle-Exact Glitch Pulse Generator** | ~130 cells | 8-bit fast counter, trigger SR latch (10 DFFs), 7-way condition multiplexer, pulse output gate. |
| **Sample-Point Strobe & Decoupled Prescalers**| ~130 cells | Threshold comparator, dual independent 7-bit divider counters with synchronous phase reset (14 DFFs). |
| **TOTAL FOR SBB-05** | **1,127 cells (16,332 µm²)** | **Occupies 2 Tiny Tapeout tiles (~28% placement density across 2 tiles, 146 DFFs).** |

---

## 4. Formal Verification Invariants

```systemverilog
// Auto-reload down-counter terminal state reload invariant:
assert property (@(posedge clk) (timer0_val == 0 && timer_mode == 2'b01) |-> ##1 (timer0_val == csr_timer0_reload));

// Sequence gating: Sequencer halts while PACE_WAIT is asserted and timer is non-zero:
assert property (@(posedge clk) (pace_wait && (timer0_val > 0)) |-> (pc == $past(pc)));

// Timestamp capture latch stability:
assert property (@(posedge clk) (timestamp_trigger) |-> ##1 (csr_timestamp == $past(freerun_counter)));
```
