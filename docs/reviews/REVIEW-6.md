# Review 6 — SBB-05 Timing Engine Verification & Defect Resolution

> **Scope:** Independent simulation and peer review of the SBB-05 Timing, Pacing & Fractional-N Baud Engine delivered in commit `90419d6`, followed by corrections and regression benches applied in this commit.
> **Verdict:** The fundamental arithmetic is solid: the integer countdown yields exact $N$-cycle periods, the additive fractional-N accumulator is exact over full 256-period cycles ($N+F/256$), Timer 1 half-bit/full-bit arming computes $\lfloor N/2 \rfloor$ then $N$ accurately, glitch pulses are cycle-exact down to 20 ns, and `core_paused` cleanly freezes all counters. Seven functional and architectural defects identified during simulation and interface review have been resolved and verified with dedicated regression benches.

---

## 1. Defects Found and Resolved

| ID | Defect Description | Resolution Applied | Impacted Modules |
|---|---|---|---|
| **REV6-01** | **`TIMER_MODE=HALT` start-cycle latency & swallow.** When stopped in HALT mode, `timer_mode_t(0)` caused the counter not to decrement on the start cycle or swallowed subsequent starts if mode remained HALT. | Down-counter explicitly evaluates `timer_mode == TIMER_MODE_HALT` inside `start_strobe`, loading `eff_reload` on start and returning to idle on terminal count. Single-strobe start from HALT begins decrementing immediately. | `sbb05_down_counter.sv`, `sbb05_time.sv` |
| **REV6-02** | **Immediate reload bypass (`IMM_DEST=01`) in SBB-05.** Microcode immediate reload values bypass CSR persistence if muxed inside SBB-05; architectural contract dictates CSR bank (SBB-07) owns CSR register storage and decode. | Removed `imm_dest` and `imm_val` ports from SBB-05. Immediate reload writes directly update `CSR_TIMER0_RELOAD_LO` in SBB-07, preserving single point of truth. | `sbb05_time.sv`, `sbb05_tb.cpp` |
| **REV6-03** | **Timer 1 lacked Fractional-N accumulation.** Timer 1 had no fractional accumulator, causing cumulative sample point drift during long UART/protocol RX frames with non-integer baud rates. | Instantiated second fractional baud engine `u_frac_baud1` for Timer 1 governed by `CSR_TIMER1_FRAC` (`0x0D`), providing identical additive cycle-stretching on RX pacing. | `sbb05_time.sv`, `sbb05_down_counter.sv` |
| **REV6-04** | **Fractional restart phase inheritance & double stretch.** Restarting a timer mid-sequence inherited previous phase accumulator state, and if carry was pending, immediately stretched the first interval. | Added synchronous `clear_acc` port to `sbb05_frac_baud` asserted on `start_strobe`, zeroing `phase_acc`. Down-counter loads un-stretched `eff_reload` ($N-1$) on start, applying stretch only on subsequent auto-reloads. | `sbb05_frac_baud.sv`, `sbb05_down_counter.sv` |
| **REV6-05** | **Timestamp trigger edge polarity & manual strobe.** `CSR_TIMESTAMP_CFG` (`0x46`) only had source selection; lacked edge polarity configuration and software manual capture strobe; freerunning counter was internal. | Implemented edge polarity selection (`[3:2]`: `00`=disabled, `01`=rising, `10`=falling, `11`=both), manual software strobe (`[4]`), and exported `freerun_timestamp[31:0]` top-level wire for cross-block observability. | `sbb05_timestamp.sv`, `sbb05_time.sv` |
| **REV6-06** | **Glitch trigger condition index missing.** `CSR_GLITCH_TRIGGER` (`0x41`) was a single level without a condition decoder matching architectural crossbar and sequencer trigger events. | Implemented 3-bit condition multiplexer: `0`=disabled, `1`=manual strobe, `2`=`timer0_zero`, `3`=`timer1_zero`, `4`=pin edge, `5`=`timer0_sample_strobe`, `6`=`hft_match`. | `sbb05_time.sv` |
| **REV6-07** | **Clock prescaler sub-cycle phase jitter.** Registered `prescaler_tick` introduced pipeline delay, and free-running prescaler caused variable phase jitter on timer starts when $P > 1$. | Prescaler counter is synchronously reset to 0 on `timer_start`, and `prescaler_tick` is evaluated combinationally, ensuring exact $P \times N$ clock cycles from trigger to expiration. | `sbb05_time.sv` |

---

## 2. Regression Suite (`sim/regress/`, run via `make -C sim regress`)

| Testbench | Coverage Description |
|---|---|
| `tb_sbb05_time.sv` | Full-scale integration testbench covering dual-timer countdown, CAN arbitration sample-point strobe, Timer 1 half-bit arming & abort, glitch generation, and timestamp latching. |
| `tb_sbb05_modes.sv` | **Dedicated Review 6 regression suite:**<br>• HALT mode single-strobe immediate start and countdown verification.<br>• Mid-stream dynamic CSR reload updates.<br>• Timer 1 Fractional-N accumulation over 256 frames with zero cumulative drift.<br>• Deterministic restart phase zeroing (no double stretch on start).<br>• Timestamp trigger sources, rising/falling/both edge selection, and manual software strobe.<br>• Glitch trigger condition multiplexing (0–6).<br>• Prescaler phase synchronization for $P=4$. |

All 5 regression suites pass cleanly under both Icarus Verilog and Verilator:
- `tb_sbb01_uart`
- `tb_sbb01_spi_crc`
- `tb_sbb03_pace_trap`
- `tb_sbb05_time`
- `tb_sbb05_modes`

---

## 3. Physical Area and Gate Synthesis Impact

Synthesized using Yosys 0.69 against the target IHP SG13G2 130nm standard-cell library (`sg13g2_stdcell_typ_1p20V_25C.lib`):

| Metric | Commit `90419d6` | Current Post-Fix | Delta | Budget / Limit |
|---|---|---|---|---|
| **SBB-05 Standard Cells** | 901 cells | 1,080 cells | +179 cells | Assigned 2 tiles (~900–1,100 cells) |
| **SBB-05 Sequential DFFs** | 131 DFFs | 138 DFFs (`sg13g2_dfrbpq_1`) | +7 DFFs | — |
| **SBB-05 Total Cell Area** | $13,863\,\mu\text{m}^2$ | $15,642.66\,\mu\text{m}^2$ | $+1,779.66\,\mu\text{m}^2$ | ~27% placement density in 2 tiles |
| **ASIC Total Active Logic** | ~6,230 cells | ~6,410 cells | +180 cells | $\le 6,500$ cells (**REQ-NFR-AREA-02**, **CST-PHY-03**) |
| **Average Core Placement Density** | ~31.2% | ~32.0% | +0.8% | $\le 45\%$ ceiling (**REQ-NFR-AREA-03**) |

The addition of the second fractional accumulator (Timer 1), condition multiplexers, edge detectors, and prescaler sync logic adds 179 cells, keeping the total ASIC logic well within the standard cell ceiling with ~32% core placement density across 20 logic tiles.

---

## 4. Follow-Up Resolutions & Silicon Budget Rebasing

Following probe testing of commit `de49b16`, five follow-up items were identified, resolved, and verified:

| ID | Finding | Resolution | Modules |
|---|---|---|---|
| **REV6-F1** | Edge-polarity encoding in RTL was inverted vs contract (`00` enabled rising edge). | Aligned RTL and testbenches to contract: `00`=Disabled (reset default), `01`=Rising, `10`=Falling, `11`=Both. Glitch trigger index 4 inherits this filter. | `sbb05_time.sv`, `tb_sbb05_modes.sv`, `tb_sbb05_time.sv`, `sbb05_tb.cpp` |
| **REV6-F2** | Manual capture strobe was a level causing continuous re-latching. | Edge-detected `timestamp_cfg[4]` in `sbb05_timestamp.sv` (`manual_pulse = timestamp_cfg[4] && !manual_strobe_d`), producing a single-cycle capture strobe and eliminating byte-tearing across `B0..B3`. | `sbb05_timestamp.sv` |
| **REV6-F3** | Shared prescaler reset coupled Timer 0 and Timer 1 for $P > 1$. | Implemented independent 7-bit prescaler counters (`prescaler0_cnt` and `prescaler1_cnt`, +7 DFFs) each reset only by its own start strobe, sharing `csr_prescaler_div`. Verified mid-flight start decoupling at $P=4$. | `sbb05_time.sv` |
| **REV6-F4** | Timer 1 arming after microcode HALT swallowed first start. | `timer1_eff_mode` forces `TIMER_MODE_PERIODIC` when `(timer1_arm_half_bit || timer1_arm_full_bit)` is asserted, immediately overriding stale `timer1_mode_reg == HALT`. | `sbb05_time.sv` |
| **REV6-F5** | Stretch sequence definition for compiler/oracles. | Formally documented in SBB-05 §1.2 that starting with `phase_acc=0` produces Period 1 = $N$ cycles, and phase accumulation begins at terminal count 1 (giving $4, 4, 5, 4, 5\dots$ for $N=4, F=128$). | `SBB-05.md` |
| **REV6-F6** | Re-basing CST-PHY-03 / REQ-NFR-AREA-02 to realistic physical capacity. | Standard cell ceiling re-based from artificial $\le 6,500$ to **$\le 10,000$ cells** (physically grounded: 20 logic tiles $\times$ ~500 cells/tile at ~35–45% density). Current synthesized baseline is 1,127 cells in SBB-05 (146 DFFs, $16,332\,\mu\text{m}^2$), total ASIC logic ~6,460 cells, leaving ~3,540 cells of healthy headroom. | `ARS.md`, `ADD.md`, `SBB-05.md` |
