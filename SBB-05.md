# SBB-05: Timing, Pacing & Fractional-N Baud Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.1)  
> **Assigned Tile Footprint:** 1 Tile (~350 equivalent standard cells)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [SBB-09.md](SBB-09.md), [REVIEW.md](REVIEW.md)  

---

## 1. Architectural Overview & Pacing Subsystems

`SBB-05` provides cycle-accurate timing delays, baud rate clocks, and pulse measurements, eliminating microcode spin-wait loops.

### 1.1 Dual Independent 16-Bit Synchronous Down-Counters (~200 standard cells)
- **Timer 0 (Bit-Rate Pacing Down-Counter):** Reloaded from `CSR_TIMER0_RELOAD` or microcode `IMM`. Emits a single-cycle strobe upon reaching zero (`TIMER0_ZERO`), which can either branch execution or gate the sequencer via `PACE_WAIT`.
- **Timer 1 (Frame Watchdog & Timeout Counter):** Reloaded from `CSR_TIMER1_RELOAD`. Runs concurrently with Timer 0 to detect bus timeouts, missing ACKs, or protocol stalls without burning sequencer cycles.

### 1.2 Fractional-N / Phase Accumulator Baud Generator (~80 standard cells)
When the target clock frequency does not divide into the target baud rate by an exact integer, integer division introduces cumulative phase drift. To guarantee zero long-term clock drift across long frames, `SBB-05` incorporates an **8-bit Fractional-N Phase Accumulator** governed by `CSR_FRACTIONAL_ACC`:
$$\text{Accumulator State: } \text{phase}_{n+1} = \text{phase}_n + \text{CSR\_FRACTIONAL\_ACC}$$
- Asserts baud sample strobes with strictly bounded $\pm 1$ cycle jitter ($< 2.5\%$ phase error on any individual bit).
- Eliminates the need for fractional bit-stretching loops in microcode.

### 1.3 Protocol-Specific Clock Recommendations
Rather than hardcoding a rigid 50 MHz clock across all protocols, the architecture formally supports protocol-optimized reference clocks:
- **48.0 MHz Reference Clock:**
  - **USB Full-Speed (12.0 Mbit/s):** Exactly **4.0 clock cycles per bit** ($83.33\text{ ns}$).
  - **USB Low-Speed (1.5 Mbit/s):** Exactly **32.0 clock cycles per bit** ($666.67\text{ ns}$).
- **40.0 MHz or 60.0 MHz Reference Clock:**
  - **10BASE-T Ethernet (10.0 Mbit/s):** Exactly **2.0 clock cycles** (at 40 MHz) or **3.0 clock cycles** (at 60 MHz) per 50 ns Manchester half-bit.
- **50.0 MHz Reference Clock:**
  - **CAN-FD:** Exactly **100 cycles per bit** during 500 kbit/s arbitration, and **10 cycles per bit** during 5.0 Mbit/s data phase.
  - **Fast UART / SPI:** Up to 25.0 Mbit/s SPI master transfers.

---

## 2. Microcode Control Bitfields

Timing controls are driven by bits [17:13] of the 64-bit microcode word ([SBB-08](SBB-08.md)):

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
| **8-Bit Fractional-N Accumulator** | ~80 cells | 8-bit accumulator register, 8-bit adder, overflow detector. |
| **Prescalers & Edge Detectors** | ~70 cells | Integer divider ripple stages and synchronous transition latches. |
| **TOTAL FOR SBB-05** | **~350 cells** | **Occupies <1 Tiny Tapeout tile (<35% density).** |

---

## 4. Formal Verification Invariants

```systemverilog
// Auto-reload invariance: Terminal zero reload is cycle-exact:
assert property (@(posedge clk) (timer0_val == 0 && auto_reload) |-> ##1 (timer0_val == csr_timer0_reload));

// Sequence gating: PACE_WAIT prevents PC advance while timer is non-zero:
assert property (@(posedge clk) (pace_wait && (timer0_val > 0)) |-> (pc == $past(pc)));
```
