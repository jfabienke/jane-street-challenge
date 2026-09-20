# SBB-05: Timing, Pacing & Fractional-N Baud Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.4 — Frozen Baseline)  
> **Assigned Tile Footprint:** 2 Tiles (~900 equivalent standard cells; synthesized: 901 cells, 13,863 µm²)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-04.md](SBB-04.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [SBB-09.md](SBB-09.md)  

---

## 1. Architectural Overview & Pacing Subsystems

`SBB-05` provides cycle-accurate timing delays, baud rate clocks, pulse measurements, and hardware timestamping without burning sequencer cycles.

### 1.1 Dual Synchronous Down-Counters & RX Pacing (~200 cells)
- **Timer 0 (TX Bit-Rate Pacing Down-Counter):**
  - Reloaded from `CSR_TIMER0_RELOAD_LO/HI` (`0x08`/`0x09`) or microcode `IMM`.
  - Emits a single-cycle strobe upon reaching terminal count (`TIMER0_ZERO`), which can branch execution, gate the sequencer via `PACE_WAIT`, or clock the SBB-01 TX serializer autonomously.
  - Emits `TIMER0_SAMPLE_STROBE` at a programmable intermediate count (e.g. 75%–80% of bit time) to qualify CAN arbitration checks.
- **Timer 1 (Dual-Mode: RX Bit Clock / Watchdog Counter):**
  - Reloaded from `CSR_TIMER1_RELOAD_LO/HI` (`0x0B`/`0x0C`).
  - **Mode A (Asynchronous RX Bit Clock):** When armed by the SBB-01 start-edge detector on a falling RX edge, Timer 1 initializes with a half-bit delay:
    $$T_{1/2} = \left\lfloor \frac{N}{2} \right\rfloor$$
    Upon reaching zero at mid-bit, it clocks the RX deserializer, verifies the start bit, and reloads with the full-bit period $N$. It continues clocking data bits at mid-cell until the frame completes.
  - **Mode B (Frame Watchdog & Timeout):** When RX clocking is external or disabled, Timer 1 runs as a general-purpose countdown timer to detect bus timeouts, missing ACKs, or deadlocks.

### 1.2 Additive Fractional-N Baud Generator (~80 cells)
An 8-bit accumulator supplements the 16-bit integer counter to synthesize exact non-integer baud rates:
$$\text{Average Bit Period } T = N + \frac{F}{256}\text{ clock cycles}$$
- **Integer Reload ($N$):** Programmed into `CSR_TIMER0_RELOAD_LO/HI`.
- **Fractional Step ($F$):** Programmed into `CSR_TIMER0_FRAC` (`0x0A`).
- **Cycle-Stretch Logic:** On every Timer 0 expiration, the 8-bit phase accumulator adds $F$. Whenever the accumulator overflows ($\ge 256$), the down-counter reload value is incremented by $+1$ for that single cycle ($N+1$).
- **Bounded Phase Jitter:** Jitter is strictly bounded to $\pm 1$ clock cycle ($1/N$ relative phase error, e.g. $0.23\%$ for 115.2 kbaud at 50 MHz; $1.8\%$ for 8× oversampled UART; $10\%$ for CAN-FD 5.0 Mbit/s) with zero long-term cumulative phase drift.

### 1.3 32-Bit Freerunning Hardware Timestamp Counter (~220 cells)
- A 32-bit freerunning synchronous counter incrementing on every clock cycle.
- **Single-Cycle Latch:** Latches the instantaneous 32-bit count into shadow registers (`CSR_TIMESTAMP_B0..B3`, `0x42`–`0x45`).
- **Trigger Source Selection (`CSR_TIMESTAMP_CFG`, `0x46`):**
  - `00`: Physical pin edge on `CSR_COND_PIN_SEL`
  - `01`: HFT symbol hash match from SBB-01
  - `10`: Microcode explicit strobe
  - `11`: Start-of-Frame Delimiter (SFD) pattern match

### 1.4 Cycle-Exact (20 ns) Hardware Glitch Pulse Generator (~80 cells)
- An 8-bit down-counter configured via `CSR_GLITCH_WIDTH` (`0x40`) that outputs a high/low pulse configurable down to a **single clock cycle ($20\text{ ns}$ at 50 MHz)**.
- Triggered by `CSR_GLITCH_TRIGGER` (`0x41`) when a designated protocol state is entered, routing directly to physical pins via Channel 3 crossbar ([SBB-04.md](SBB-04.md)).

### 1.5 Host RP2040 Reference Clock Settings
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
| **Dual 16-Bit Synchronous Down-Counters** | ~280 cells | 32 DFFs, loadable decrementers, terminal zero comparators, RX half-bit arming. |
| **Additive Fractional-N Phase Accumulator**| ~90 cells | 8-bit adder, phase accumulator register (9 DFFs), combinational stretch gate. |
| **32-Bit Freerunning Timestamp Counter** | ~370 cells | 32-bit counter, 32-bit shadow capture registers (64 DFFs), 4-way trigger selector. |
| **Cycle-Exact Glitch Pulse Generator** | ~90 cells | 8-bit fast counter, trigger SR latch (10 DFFs), pulse output gate. |
| **Sample-Point Strobe & Prescaler** | ~70 cells | Down-counter threshold comparator for CAN sample point, 7-bit divider counter. |
| **TOTAL FOR SBB-05** | **901 cells (13,863 µm²)** | **Occupies 2 Tiny Tapeout tiles (~24% placement density across 2 tiles).** |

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
