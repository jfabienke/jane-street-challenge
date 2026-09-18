# Architecture Review 2: Deep Microarchitectural Audit & Remediation Plan

> **Document Status:** Active Remediation Action Plan (Round 2 Engineering Audit)  
> **Target Substrate:** Tiny Tapeout IHP 130nm CMOS5L (6×4 Tile Grid, 256×64 SRAM Macro)  
> **Audit Date:** September 19, 2026  

---

## 1. Executive Summary & Audit Scorecard

Round 1 successfully closed major structural contradictions (switching to the 256×64 single-port macro, defining 1-cycle branch delay slots, restructuring the 64-bit word, correcting standard-cell area orders of magnitude, and grounding the verification scope).

However, Round 2 microarchitectural analysis revealed that several physical datapaths were still incomplete or contradictory in the specification:
1. **Serial datapath lacked plumbing to physical pins in the ISA:** `PIN_OUT_VAL` was a literal; the serializer/line-coder output had no path to crossbar channels, and `COND_CODE = Pin High/Low` had no pin-selector register.
2. **Full duplex remained impossible with single-thread microcode + `PACE_WAIT`:** Stalling the sequencer for TX bit pacing prevents RX sampling; slave modes (SPI/I2C at 25 MHz) cannot be polled with 2–3 cycles of synchronizer latency.
3. **Fractional-N baud math was inverted/incomplete:** An 8-bit accumulator alone gives 195 kHz resolution; it must supplement the integer down-counter as an additive cycle skip/stretch ($N + F/256$).
4. **Manchester polarity regressed:** Incorrectly stated IEEE 802.3 as "high-to-low for 1", contradicting the standard and our own golden vectors (`generate_golden_vectors.py` line 818).
5. **Host bus pin conflicts on `ui_in` / `uo_out`:** 8-bit bootloader address on a 7-bit payload; `uo_out[6]` collision between DREQ and data bit 6; bootloading during `rst_n = 0`.
6. **Immediate field & CSR plumbing gaps:** `IMM_DEST = 11` duplicate; 8-bit immediate into 16-bit timer reload; undefined priority between `NEXT_ADDR_SEL` and `LOOP_CTRL`; missing `CSR_TRAP_VECTOR`.
7. **CRC engine parameters:** `CSR_CRC_SEED` lacked 32 bits; `CRC_VALID` assumed zero residue instead of comparing against `CSR_CRC_EXPECT`.
8. **Under-specified features:** HFT hash comparator, 32-bit timestamp counter, CAN arbitration lost detector, and glitch pulse counter lacked microarchitectural descriptions and cell counts.
9. **Clock generation realities:** Required explicit RP2040 PLL divisor multiples; 10BASE-T RX sampling rate considerations.
10. **Area density & OpenLane constraints:** Dropping artificial $\le 30\%$ density limits to let OpenLane use standard placement targets (~40–50%).

---

## 2. Remediation Item Matrix

| Finding ID | Severity | Subsystems Affected | Core Remediation Action |
|---|---|---|---|
| **REV2-01** | **Critical** | `SBB-04`, `SBB-01`, `SBB-08`, `ARS` | Add **`CSR_CHx_OUT_SRC`** (Muxes: Microcode literal, Shifter out, Line-coder out, Baud clock, Glitch pulse). Add **`CSR_DESER_IN_PIN`** and **`CSR_COND_PIN_SEL`** to select physical pins for deserializer and `Pin High/Low` branches. |
| **REV2-02** | **Critical** | `SBB-01`, `SBB-05`, `SBB-06`, `SBB-08` | Implement **autonomous hardware-clocked shifting** via `SHIFT_CLK_SEL` (Microcode, Timer 0 strobe, Timer 1 strobe, External pin edge). Sequencer only manages frame boundaries; full-duplex UART, SPI slave, and I2C slave execute with zero CPU/sequencer bit-polling. |
| **REV2-03** | **Critical** | `SBB-05`, `SBB-09`, `ARS` | Correct Fractional-N math: Period = $N + F/256$ cycles. 16-bit integer counter reloads $N$, adds $+1$ cycle on 8-bit accumulator overflow. Relative phase jitter is $1/N$. |
| **REV2-04** | **Major** | `SBB-02`, `STRETCH`, `ADD`, `ARS` | Fix Manchester polarity regression: IEEE 802.3 Clause 14 defines **`1` as Low-to-High** mid-bit transition and **`0` as High-to-Low**. Matches golden vectors. |
| **REV2-05** | **Major** | `SBB-07`, `ADD`, `ARS` | Resolve host bus conflicts: Dedicate `uo_out[6]` to `HOST_DREQ`; output data is 6 bits wide (`uo_out[5:0]`). Move bootloader from `rst_n = 0` to **Halt/Config mode** (`rst_n = 1`, `CSR_CORE_CTRL.run = 0`). Format byte transfers as two 4-bit nibbles. |
| **REV2-06** | **Major** | `SBB-08`, `SBB-03`, `SBB-07` | Clean up immediate plumbing: `IMM_DEST` = Loop count (`00`), Timer0 reload low (`01`), Absolute PC (`10`), CSR data write (`11`). Formally define `LOOP_CTRL` priority over `NEXT_ADDR_SEL`. Add `CSR_TRAP_VECTOR` (`0x1F`). |
| **REV2-07** | **Major** | `SBB-01`, `SBB-07` | Expand `CSR_CRC_SEED` to 32 bits (4 bytes). Add 32-bit **`CSR_CRC_EXPECT`** (4 bytes) so `CRC_VALID` compares against polynomial-specific residues (e.g. `0x800D`, `0xC704DD7B`, `0x0C`). |
| **REV2-08** | **Medium** | `SBB-01`, `SBB-04`, `SBB-05` | Specify microarchitecture and cell counts for: HFT 16-bit comparator (~60 cells), 32-bit timestamp counter (~220 cells), CAN arbitration lost comparator (~30 cells), 20ns glitch pulse counter (~80 cells). |
| **REV2-09** | **Medium** | `SBB-05`, `ADD`, `ARS` | Document RP2040 PLL settings (144 MHz / 3 = 48 MHz, 120 MHz / 2 or 3 = 40/60 MHz, 100/150 MHz = 50 MHz). Recommend 60 MHz for 10BASE-T RX (3 samples/half-bit). |
| **REV2-10** | **Medium** | `ADD`, `ARS`, SVA | Drop artificial $\le 30\%$ density limits. Correct SVA syntax for glitch filter and non-vacuous assertions. Update ADD §7 UART instruction count to 4 words. Move reviews to `docs/reviews/`. |
