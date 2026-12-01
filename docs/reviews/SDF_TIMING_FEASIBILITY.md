# Post-P&R Slow-Corner SDF Timing-Annotation Feasibility Report (`8x4` IHP SG13CMOS5L)

> **Date:** 2026-11-25  
> **Target Design:** `tt_um_jfabienke_proto_emu` (`8x4` Twelfth Harden, Gate `G1` frozen RTL `18493a2`, `0` post-freeze RTL edits)  
> **Corner:** `nom_slow_1p08V_125C` (`1.08 V`, `125 °C`, OpenSTA `2.7.0` post-P&R extracted SDF)  
> **Artifacts:** [`tt_um_jfabienke_proto_emu__nom_slow_1p08V_125C.sdf.gz`](../../tinytapeout/tt_submission/tt_um_jfabienke_proto_emu__nom_slow_1p08V_125C.sdf.gz) · [`tb_sdf_feasibility.sv`](../../tinytapeout/test/sdf/tb_sdf_feasibility.sv) · [`run_sdf_feasibility.py`](../../tinytapeout/test/sdf/run_sdf_feasibility.py)

## 1. Objective

The primary `32/32` Tiny Tapeout `GATES=yes` regression suite ([`tinytapeout/test/Makefile`](../../tinytapeout/test/Makefile)) runs Icarus Verilog with `-DFUNCTIONAL -DUNIT_DELAY=#1` (unit-delay functional netlist verification). While that proves logical correctness of the placed-and-routed netlist, it does not apply extracted post-P&R delays.

This feasibility study establishes one reproducible, non-vacuous timed gate simulation on **one corner (`nom_slow_1p08V_125C`)**, **two short 50 MHz transactions (`CSR_CHIP_ID_REV = 0x53` read and 64-bit `u_sram[0x00] = 0xDEADBEEF_CAFEBABE` write/readback)**, and **two observable paths** (standard-cell output flop `_23601_` driving `uo_out[0]`, and SRAM macro `u_sram` driving `A_DOUT[1]`), proving causally that perturbing the annotated SDF moves the observed edges by the exact injected delay.

## 2. Measured Results (`50.000 MHz`, `iverilog -g2012 -gspecify -ginterconnect -Tmax`)

| Run | Annotated Slow-Corner SDF Modification | `CSR_CHIP_ID_REV` | `u_sram[0x00]` | `clk → uo_out[0]` (`$realtime`) | `clk → u_sram.A_DOUT[1]` (`$realtime`) | `SDF ERROR` |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: |
| **1. `real`** | Unperturbed OpenSTA `nom_slow_1p08V_125C` (bus-wide `u_sram` max `5.315 ns`) | `0x53` PASS | `0xDEADBEEF_CAFEBABE` PASS | **`1.945 ns`** (`1.108 ns` CTS + `0.837 ns` `_23601_`) | **`6.088 ns`** (`0.773 ns` CTS + `5.315 ns` `u_sram`) | `0` |
| **2. `ff_plus5ns`** | `_23601_` `CLK → Q` perturbed **`+5.000 ns`** (`0.837 → 5.837 ns`) | `0x53` PASS | `0xDEADBEEF_CAFEBABE` PASS | **`6.945 ns`** (**`+5.000 ns`**) | **`6.088 ns`** (`+0.000 ns`) | `0` |
| **3. `sram_plus3ns`** | `u_sram` `A_CLK → A_DOUT` perturbed **`+3.000 ns`** (`5.315 → 8.315 ns`) | `0x53` PASS | `0xDEADBEEF_CAFEBABE` PASS | **`1.945 ns`** (`+0.000 ns`) | **`9.088 ns`** (**`+3.000 ns`**) | `0` |

## 3. Honest Tooling & SRAM Model Coverage Record

To avoid overstating what Icarus Verilog 13.0 SDF simulation covers, the following exact boundaries are recorded:

1. **Standard-cell `IOPATH` & wire `INTERCONNECT` propagation delays:** Annotated cleanly across all `18,045` standard cells and routed interconnects (`0` `SDF ERROR`s) once IHP's combinational `ifnone` edge-sensitive `specify` lines (which Icarus 13.0 rejects at compile time with `sorry: ifnone with an edge-sensitive path is not supported`) are stripped in a temporary Icarus-compatible copy of `sg13cmos5l_stdcell.v`.
2. **SRAM macro (`RM_IHPSG13_1P_256x64_c2_bm_bist`) coverage:**
   - OpenSTA 2.7.0 emits 64 per-bit `(IOPATH A_CLK A_DOUT[0..63])` entries (`5.081–5.315 ns` slow corner), whereas IHP's behavioral Verilog model declares a single bus-wide path `(posedge A_CLK *> (A_DOUT : A_DIN))` and Icarus 13.0's SDF parser rejects bit-indexed port names in `IOPATH`.
   - `run_sdf_feasibility.py` collapses the 64 arcs to the **conservative slow-corner worst-case bus-wide max** (`(5.312:5.313:5.315)` rise / `(5.172:5.173:5.174)` fall). Even though Icarus prints a `sorry: multi-bit module path delays are currently not fully supported` notice, Run 3 directly proves that the bus-wide annotated delay moves `u_sram.A_DOUT[1]` by exact `+3.000 ns` (`6.088 → 9.088 ns`).
3. **`TIMINGCHECK` (`$setuphold`, `$recovery`, `$removal`, `$width`) not enforced by Icarus 13.0:**
   - Icarus 13.0 emits `1,580` `TIMINGCHECK not supported` warnings (one per sequential cell) and ignores setup/hold/recovery/removal violation checks during simulation.
   - Static setup/hold signoff across all three PVT corners (`nom_slow_1p08V_125C`: `+3.613 ns` setup / `61.02 MHz`, min hold `+0.175 ns`, `0` violations) remains owned by **OpenSTA 2.7.0** ([`tinytapeout/signoff/metrics.json`](../../tinytapeout/signoff/metrics.json)).
4. **Relationship to `32/32` cocotb `GATES=yes`:** The main `32/32` black-box cocotb gate-level suite remains functional/unit-delay (`-DFUNCTIONAL -DUNIT_DELAY=#1`); expanding timed SDF simulation to longer protocol benches (e.g. USB/Ethernet) is a follow-up built on this verified harness.

## 4. Reproduce

```bash
python3 tinytapeout/test/sdf/run_sdf_feasibility.py --pdk-root "${PDK_ROOT:-$HOME/.pdk}"
```

---

## 5. `4x4` @ `60.02 MHz` (`16.66 ns`) Superseding Run (2026-12-01, Thirteenth Harden)

After compacting the frozen Gate `G1` RTL to **`4x4`** (`854.40 × 710.64 µm`, `17,984` stdcells, `56.44%` total / `48.38%` stdcell utilization, `+0.268 ns` slow-corner setup slack @ `16.66 ns` / `61.01 MHz` Fmax), `run_sdf_feasibility.py` was generalized to read `CLOCK_PERIOD` (`16.66 ns` ⇒ `60.02 MHz`) from `tinytapeout/src/config.json` and re-executed against the `4x4` OpenSTA `2.7.0` `nom_slow_1p08V_125C` SDF (`u_sram` bus-wide slow max `(5.318:5.319:5.321)` / `(5.177:5.178:5.180)` ns):

| Run (`60.02 MHz` / `16.66 ns`) | Annotated Slow-Corner SDF Modification | `CSR_CHIP_ID_REV` | `u_sram[0x00]` | `clk → uo_out[0]` (`$realtime`) | `clk → u_sram.A_DOUT[1]` (`$realtime`) | `SDF ERROR` |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: |
| **1. `real`** | Unperturbed `4x4` OpenSTA `nom_slow_1p08V_125C` (`u_sram` max `5.321 ns`) | `0x53` PASS | `0xDEADBEEF_CAFEBABE` PASS | **`1.735 ns`** (`210 ps` faster than `8x4`) | **`6.098 ns`** | `0` |
| **2. `ff_plus5ns`** | `_23601_` `CLK → Q` perturbed **`+5.000 ns`** | `0x53` PASS | `0xDEADBEEF_CAFEBABE` PASS | **`6.735 ns`** (**`+5.000 ns`**) | **`6.098 ns`** (`+0.000 ns`) | `0` |
| **3. `sram_plus3ns`** | `u_sram` `A_CLK → A_DOUT` perturbed **`+3.000 ns`** (`5.321 → 8.321 ns`) | `0x53` PASS | `0xDEADBEEF_CAFEBABE` PASS | **`1.735 ns`** (`+0.000 ns`) | **`9.098 ns`** (**`+3.000 ns`**) | `0` |

All Icarus Verilog 13.0 caveats in Section 3 (`ifnone` stripping, conservative bus-wide `u_sram` max, and `1,580` `TIMINGCHECK` warnings owned by OpenSTA 2.7.0) remain identical.
