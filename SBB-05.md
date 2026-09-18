# SBB-05: Timing, Pacing & Fractional-N Baud Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.2)  
> **Assigned Tile Footprint:** 1–2 Tiles (~650 equivalent standard cells)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-04.md](SBB-04.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [SBB-09.md](SBB-09.md), [docs/reviews/REVIEW-2.md](docs/reviews/REVIEW-2.md)  

---

## 1. Architectural Overview & Pacing Subsystems

`SBB-05` provides cycle-accurate timing delays, baud rate clocks, pulse measurements, and hardware timestamping without burning sequencer cycles.

### 1.1 Dual Independent 16-Bit Synchronous Down-Counters (~200 cells)
- **Timer 0 (Bit-Rate Pacing Down-Counter):** Reloaded from `CSR_TIMER0_RELOAD` or microcode `IMM`. Emits a single-cycle strobe upon reaching zero (`TIMER0_ZERO`), which can either branch execution, gate the sequencer via `PACE_WAIT`, or clock the SBB-01 shifter autonomously.
- **Timer 1 (Frame Watchdog & Timeout Counter):** Reloaded from `CSR_TIMER1_RELOAD`. Runs concurrently with Timer 0 to detect missing ACKs or bus stalls.

### 1.2 Additive Fractional-N Baud Generator (~80 cells)
An 8-bit accumulator alone cannot synthesize low baud frequencies. Instead, the 8-bit accumulator **supplements the 16-bit integer counter**, synthesizing exact average cycle counts with fractional precision:
$$\text{Average Bit Period } T = N + \frac{F}{256}\text{ clock cycles}$$
- **Integer Reload ($N$):** Programmed into `CSR_TIMER0_RELOAD`.
- **Fractional Step ($F$):** Programmed into `CSR_FRACTIONAL_ACC`.
- **Cycle-Stretch Logic:** On every Timer 0 expiration, the 8-bit phase accumulator adds $F$. Whenever the accumulator overflows ($\ge 256$), the down-counter reload value is incremented by $+1$ for that single cycle ($N+1$).
- **Bounded Phase Jitter:** Jitter is strictly bounded to $\pm 1$ clock cycle. The relative phase error is $1/N$ (e.g. $1/434 \approx 0.23\%$ for 115.2 kbaud at 50 MHz; $1/54 \approx 1.8\%$ for 8× oversampled UART; $1/10 = 10\%$ for CAN-FD 5.0 Mbit/s).

### 1.3 32-Bit Freerunning Hardware Timestamp Counter (~220 cells)
- A 32-bit freerunning synchronous counter incrementing on every clock cycle.
- **Single-Cycle Latch:** Latches the instantaneous 32-bit count into a shadow register on the exact clock edge where the Start-of-Frame Delimiter (SFD) enters the pin synchronizer.
- Exposes the captured timestamp to firmware via `CSR_TIMESTAMP_B0..B3` for high-frequency trading (HFT) market data logging.

### 1.4 Cycle-Exact (20 ns) Hardware Glitch Pulse Generator (~80 cells)
- An 8-bit down-counter configured via `CSR_GLITCH_WIDTH` that outputs a high/low pulse configurable down to a **single clock cycle ($20\text{ ns}$ at 50 MHz)**.
- Triggered by `CSR_GLITCH_TRIGGER` when a designated protocol state is entered, routing directly to physical pins via Logical Channel 3 ([SBB-04.md](SBB-04.md)).

### 1.5 Host RP2040 Reference Clock Settings
To ensure exact integer division, the companion RP2040 PLL is configured to integer multiples:
- **48.0 MHz:** RP2040 PLL set to 144 MHz, divided by 3 (USB Full-Speed: 4.0 cycles/bit; Low-Speed: 32.0 cycles/bit).
- **40.0 / 60.0 MHz:** RP2040 PLL set to 120 MHz (divided by 3 for 40 MHz, by 2 for 60 MHz). For 10BASE-T Ethernet RX, **60.0 MHz is recommended** to provide 3 samples per 50 ns half-bit.
- **50.0 MHz:** RP2040 PLL set to 100 MHz / 2 or 150 MHz / 3 (CAN-FD: 100 cycles arb / 10 cycles data).

---

## 2. Microcode Control Bitfields

Timing controls are driven by bits [17:13] of the 64-bit microcode word ([SBB-08.md](SBB-08.md)):

| Bit | Field Name | Function & Architectural Description |
|---|---|---|
| `[17]` | `TIMER_START` | Strobes countdown reload on selected timer. |
| `[16]` | `TIMER_SEL` | Selects target timer: `0` = Timer 0 (baud down-counter), `1` = Timer 1 (timeout). |
| `[15:14]`| `TIMER_MODE` | `00` = One-Shot Delay, `01` = Periodic Auto-Reload, `10` = Fractional-N Accumulator, `11` = Halt. |
| `[13]` | `PACE_WAIT` | Sequencer Gating: When set, sequencer halts execution until active timer expires (zero-overhead wait). |

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **Dual 16-Bit Synchronous Down-Counters** | ~200 cells | 32 counter flip-flops, reload shadow registers, zero comparators. |
| **8-Bit Additive Fractional-N Accumulator**| ~80 cells | 8-bit accumulator register, adder, overflow cycle-stretch gate. |
| **32-Bit Freerunning Timestamp Counter** | ~220 cells | 32-bit counter, 32-bit shadow capture latch, read multiplexers. |
| **Hardware Glitch Pulse Generator** | ~80 cells | 8-bit down-counter, pulse shaper, trigger gate. |
| **Prescalers & Edge Detectors** | ~70 cells | Integer divider ripple stages and transition latches. |
| **TOTAL FOR SBB-05** | **~650 cells** | **Occupies <1 Tiny Tapeout tile (<65% density).** |

---

## 4. Formal Verification Invariants

```systemverilog
// Auto-reload invariance: Terminal zero reload is cycle-exact:
assert property (@(posedge clk) (timer0_val == 0 && auto_reload && !frac_overflow) 
                 |-> ##1 (timer0_val == csr_timer0_reload));

// Fractional cycle stretch: Accumulator overflow extends counter period by exactly 1 cycle:
assert property (@(posedge clk) (timer0_val == 0 && auto_reload && frac_overflow) 
                 |-> ##1 (timer0_val == csr_timer0_reload + 1));
```
