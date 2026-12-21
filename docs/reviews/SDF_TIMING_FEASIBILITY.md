# Post-P&R Slow-Corner SDF Timing-Annotation Feasibility Report (`8x4` IHP SG13CMOS5L)

> **Date:** 2026-11-25  
> **Target Design:** `tt_um_jfabienke_proto_emu` (`8x4` Twelfth Harden, Gate `G1` frozen RTL `18493a2`, `0` post-freeze RTL edits)  
> **Corner:** `nom_slow_1p08V_125C` (`1.08 V`, `125 °C`, OpenSTA `2.7.0` post-P&R extracted SDF)  
> **Artifacts:** [`tt_um_jfabienke_proto_emu__nom_slow_1p08V_125C.sdf.gz`](../../tinytapeout/tt_submission/tt_um_jfabienke_proto_emu__nom_slow_1p08V_125C.sdf.gz) · [`tb_sdf_feasibility.sv`](../../tinytapeout/test/sdf/tb_sdf_feasibility.sv) · [`run_sdf_feasibility.py`](../../tinytapeout/test/sdf/run_sdf_feasibility.py)

> **Reading the results.** This report preserves the original 8×4 study and the subsequent 4×4 runs. For the [USB verification and validation case study](../VERIFICATION.md#full-speed-usb-verification-and-validation-case-study), see the [4×4 diagnosis](#full-speed-usb-turnaround-fix) and [RTL replay](#replay-the-failure-on-frozen-rtl).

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

## 2026-12-12 · Full-speed USB host on the routed netlist

> **Historical run with the 224-word image.** The [222-word correction](#full-speed-usb-turnaround-fix) supersedes this result. The current program passes the original 0 ps test.

Run `python3 tinytapeout/test/sdf/run_sdf_feasibility.py --usb-host` with Icarus 13 and the IHP PDK. The same [hub model](../../sim/regress/tb_usb_fs_host.sv) boots all 224 instructions through the package pins. The 4×4 IHP SG13CMOS5L LibreLane netlist uses the committed `nom_slow_1p08V_125C` delays. The USB profile uses a 20,834 ps clock period and 83,336 ps response bits. The separate CSR and SRAM delay perturbations still use 16.66 ns.

| Device launch offset (`--usb-phase-ps`) | Result |
| ---: | --- |
| 0 ps | Failed. The first valid descriptor retry returned PID `40` and error status `13`. |
| 1,000 ps | Passed |
| 10,417 ps (default) | Passed |
| 19,834 ps | Passed |

All three successful runs finished configuration and endpoint polling. The 0 ps case is reproducible with `--usb-host --usb-phase-ps 0`. Its cause is unresolved. Launching at exactly the sampling edge is sensitive to simulation event ordering. The passing phases do not establish an asynchronous input margin.

The default run reported zero SDF errors and 1,580 unsupported timing checks. The two perturbations moved their respective observed outputs by +5 ns and +3 ns with zero cross-effect. These tests exercise annotated propagation delays. They cannot establish setup/hold compliance, metastability behavior or electrical interoperability. The independent [RTL sweep](../../scripts/check_usb_clocks.py) checks response phases and rates without post-route delays.

## Full-speed USB turnaround fix

**2026-12-12 · Supersedes the USB results above.** The 222-word host program completed descriptor retries, address assignment, configuration and endpoint polling at all four launch offsets. The routed 4×4 LibreLane IHP SG13CMOS5L netlist, slow-corner SDF, 48 MHz clock profile and device turnaround were unchanged.

| Device launch offset | Original 224 words | Revised 222 words |
| ---: | --- | --- |
| 0 ps | Missed SYNC, PID `0x40` | Pass |
| 1,000 ps | Pass | Pass |
| 10,417 ps | Pass | Pass |
| 19,834 ps | Pass | Pass |

At 0 ps, a diagnostic trace of the first valid descriptor retry showed D+ reaching the first input synchronizer 134 ps after launch. Its local clock arrived 1,030 ps after launch. That clock captured the transition. At 1,000 ps the input arrived after the local clock, moving the capture to the next cycle. These are simulated propagation delays at one corner.

In the original program, Timer 1 pulsed for the first SYNC bit one cycle before `CSR_RX_SHIFTER_CTRL` selected it. The detector missed the packet boundary and matched a second SYNC pattern 34 bits into the response. The next eight bits explain the unexpected PID `0x40` and rejection status `0x13`.

| Zero-offset retry | SYNC start bit | SYNC detected at clock | Next eight bits in wire order | Decoded PID |
| --- | ---: | ---: | --- | --- |
| Original | 34 | 169 | `00000010` | `0x40` |
| Revised | 0 | 33 | `11010010` | `0x4B` (DATA1) |

Clock 0 is the first falling edge after the device starts driving. The 136-clock difference equals 34 bits at four clocks per bit. Both byte sequences can be checked against the start of the modeled response, `80 4B 12 01 00 02 09 00 01 40`, read least-significant bit first.

The [OCaml specification](../../compiler/proto-dsl/lib/specs_usb_host.ml) and [assembly](../../compiler/proto-asm/examples/usb_fs_host.pasm) now branch directly from `flag0_hi` to `rx_enter` for a descriptor IN. OUT with a zero-length packet falls through. Removing the extra jump and delay slot makes receive mode ready two clocks earlier, about 41.7 ns at 48 MHz. The change leaves the bit period, sample point, SYNC pattern and CRC checks intact.

### Which check caught the failure?

The [SDF runner](../../tinytapeout/test/sdf/run_sdf_feasibility.py) applied the extracted interconnect and cell delays. The [hub bench](../../sim/regress/tb_usb_fs_host.sv#L375-L388) sent two corrupt packets and a valid retry. Its [eight-byte descriptor check](../../sim/regress/tb_usb_fs_host.sv#L500-L512) caught the bad PID on the valid retry. The [shared checks](../../sim/regress/usb_host_checks.svh) now also require the expected PID on each corrupt packet. Otherwise, a framing error could return the expected rejection status for the wrong reason.

| Question | Evidence | Scope |
| --- | --- | --- |
| Can the sequencer meet its programmed deadlines? | [Binary timing certificates](TIMING_CERTIFICATES.md) | Paced instruction paths and delay slots. The external device controls when it replies. |
| Does the host start sampling in time? | [Routed simulation](#full-speed-usb-turnaround-fix) and [controlled RTL comparison](#replay-the-failure-on-frozen-rtl) | The same earlier input capture exposed the missed SYNC in both models. |
| Does the modeled device complete enumeration? | [Hub transactions](../../sim/regress/tb_usb_fs_host.sv) | The host must reject corrupt packets, ACK valid retries, set the address and configuration, and poll endpoint 1. A physical hub remains a separate validation step. |

### Replay the failure on frozen RTL

From the repository root, use Python 3, Rust with Cargo and Icarus Verilog (`iverilog` and `vvp`). This comparison needs no PDK. The [replay script](../../scripts/check_usb_clocks.py) restores the original branch sequence in a temporary directory, assembles it and checks its SHA-256 against the failing image. It runs both images on one compiled bench at 0 ppm with a 10,417 ps launch offset. The early case advances the device stimulus one clock to reproduce the capture order observed with routed delays.

```sh
python3 scripts/check_usb_clocks.py --replay-turnaround
```

| Host program | Nominal capture | One clock earlier |
| --- | --- | --- |
| Original, 224 words | `0x4B`, enumerates | `0x40`, descriptor check fails |
| Revised, 222 words | `0x4B`, enumerates | `0x4B`, enumerates |

The command succeeds only if it reproduces the specific descriptor failure and all three controls pass. An unexpected pass of the failing case also fails the replay. Use the SDF run below to test the actual extracted delays.

### Reproduce the checks

```sh
python3 scripts/check_usb_clocks.py
python3 tinytapeout/test/sdf/run_sdf_feasibility.py --usb-host
```

The first command adds a one-clock advance (`+early_capture`) to the full-speed device stimulus in plain RTL. The old image passed with nominal launch and failed with the advance at 10,417 ps and 0 ppm. The new image passed both sets of 40 combinations. The 40 low-speed cases also passed. Both models verify the PID returned for each corrupt response, so a missed SYNC cannot count as a successful CRC or PID rejection.

The second command uses the original device turnaround and runs the four offsets in the table by default. Append `--usb-phase-ps 0` to isolate the original USB case.

### Additional checks near the simulated capture boundary

The 1,030 ps clock delay and 134 ps input delay place the first falling D+ transition at the local clock edge for a launch offset of about 896 ps. All four additional runs at 894, 895, 896 and 897 ps completed the exchange.

```sh
python3 tinytapeout/test/sdf/run_sdf_feasibility.py --usb-host \
  --usb-phase-ps 894 --usb-phase-ps 895 --usb-phase-ps 896 --usb-phase-ps 897
```

All eight offsets reported zero SDF errors and 1,580 unsupported timing checks per run under Icarus 13. These are digital simulation results. The 1 ps spacing is a test stimulus resolution. It does not measure setup or hold margin, metastability or physical interoperability.
