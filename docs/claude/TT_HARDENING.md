# Tiny Tapeout Initial Hardening Run & Architecture Decisions

## 1. Executive Summary

The initial hardening run of the Jane Street Protocol Emulator (`tt_um_jfabienke_proto_emu`, originally named `tt_um_proto_emu` during runs 1–11 prior to the pre-submission rename) with the shared `proto_core` and the 256×64 IHP SRAM macro was completed using the official Tiny Tapeout pipeline.

- **Toolchain:** `tt-support-tools` (branch `ihp-sg13cmos5l` @ `d66cf17`), LibreLane 3.1.0.dev3 in Docker, `IHP-Open-PDK` @ `2bbec75`.
- **Tile Footprint:** $6\times4$ tiles ($1289.28 \times 710.64\ \mu\text{m}$) on IHP SG13CMOS5L.
- **SRAM Macro:** `RM_IHPSG13_1P_256x64_c2_bm_bist` placed at $(3.36, 3.78)\ \mu\text{m}$, orientation `FS` (pins facing upward into logic rows at $y = 122.56\ \mu\text{m}$).
- **Standard Cell Utilization:** **17.7%** standard cell area (26% total including macro). Massive headroom remains for SBB-02, SBB-04, and SBB-06.
- **Routing & Physical Verification:** 0 DRC violations, 0 LVS differences, 0 antenna violations. Global/detailed routing converged in 5 iterations.
- **Tiny Tapeout Precheck:** All 9 checks passed, including the full KLayout IHP DRC deck (290 s runtime).
- **Gate-Level Simulation:** Cocotb gate-level smoke test passed (2/2).
- **Timing Closure:**
  - **Typical Corner (TT Signoff):** Meets 50 MHz with **+0.84 ns setup slack** (reg-to-reg slack +10.7 ns).
  - **Slow Corner:** Reg-to-reg slack is **+5.0 ns**. Setup slack was $-2.90\text{ ns}$ across 19 I/O endpoints due to two specific RTL issues now resolved below.

---

## 2. RTL Defects Surfaced & Fixes Applied

### 1. Unregistered TX Serial Pin (`uio_out[0]`) & Combinational Glitch Path
- **Defect:** In `sbb01_tx_serializer.sv`, `eff_dir` followed microcode instruction fields (`shift_en`, `shift_dir`) directly from SRAM `A_DOUT`. This caused `uio_out[0]` to glitch on clock edges and created a long combinational path from SRAM to the output pad (worst path at every corner: $+0.84\text{ ns}$ typ, $-2.90\text{ ns}$ slow).
- **Fix:**
  - Shift direction is now latched (`latched_dir`) at parallel load and manual shift strobe.
  - `tx_serial_out` is now a registered output (`output reg tx_serial_out`) updated synchronously on `posedge clk`.

### 2. Missing Input Synchronizers on `uio_in` (Metastability & Setup Violations)
- **Defect:** `uio_in` was connected directly to core logic; `uio_in[6]` routed through ~20 cells directly into `crc_reg_val`, causing 18 slow-corner timing violations and a severe CDC metastability hazard.
- **Fix:**
  - Added a dedicated 2-FF synchronizer stage on all 8 protocol input channels in `proto_core.sv`.
  - Connected `sync_uio_in` to SBB-01, SBB-03, and SBB-05. Both ASIC and FPGA builds now share this protection.

### 3. SRAM Read Word Output Port
- **Defect:** `sbb07_sram_boot.sv` declared `output reg [63:0] sram_read_word` but assigned it via continuous `assign`.
- **Fix:** Changed declaration to `output wire [63:0] sram_read_word`.

---

## 3. Register Map & Architectural Decisions (Option A)

### Register Bitfield Allocations
1. **`CSR_DMA_STATUS` (`0x03`):**
   - `[2:0]`: `tx_fifo_occ` (0..4 words)
   - `[5:3]`: `rx_fifo_occ` (0..4 words)
   - `[6]`: `rx_overrun` (sticky DMA/FIFO overflow)
   - `[7]`: `tx_underrun` (sticky DMA underrun)
2. **`CSR_CORE_STATUS` (`0x01`):**
   - `[0]`: `halted` (`~core_run`)
   - `[1]`: `trapped` (`core_trapped`)
   - `[2]`: `error` (`core_error`)
   - `[3]`: `rx_framing_err` (UART stop-bit check failure)
   - `[7:4]`: `4'b0000` (reserved, reads zero)
3. **`CSR_DMA_CTRL` (`0x02`) Watermark Semantics:**
   - Evaluated in words to match occupancy counters:
   - **TX Mode (`dma_dir = 0`):**
     - `00`: `!tx_fifo_full` (space available, occ $\le 3$)
     - `01`: Half empty (occ $\le 2$)
     - `10`: Near empty (occ $\le 1$)
     - `11`: Empty (occ $== 0$)
   - **RX Mode (`dma_dir = 1`):**
     - `00`: `!rx_fifo_empty` (data ready, occ $\ge 1$)
     - `01`: Half full (occ $\ge 2$)
     - `10`: Near full (occ $\ge 3$)
     - `11`: Full (occ $== 4$)

### Unified FIFO Depth
- FIFO depth is set to **4 entries** across both ASIC (flip-flops, ~500–600 cells) and FPGA builds, guaranteeing register map compatibility. Extra buffering for host transport is confined to the SPI shim.

### Architecture Naming Conventions
- **SBB-01:** Shift Datapath, CRC & HFT Match
- **SBB-02:** Line Coding & Bit Stuffing
- **SBB-03:** 64-bit VLIW Sequencer
- **SBB-04:** I/O Crossbar & Synchronizers
- **SBB-05:** Timers, Pacing & Glitch Generation
- **SBB-06:** Split DMA FIFOs
- **SBB-07:** Host Bus Interface, Bootloader & CSR Bank
- **SBB-08:** Software Toolchain & Microcode Assembler

---

## 4. Second Harden Run (2026-09-26, RTL at `e9fc44f`)

Same flow and versions as the first run, with the registered TX pin, the `uio_in` synchronizers and the CSR Option A changes.

| Check | Result |
|---|---|
| Setup, typ | +5.21 ns (was +0.84 ns) |
| Setup, slow | +4.34 ns, 0 violations (was -2.90 ns, 19 endpoints) |
| Hold | +0.28 typ, +0.11 fast, +0.55 slow |
| KLayout DRC / LVS / antenna | 0 / clean / 0 |
| TT precheck | all 9 checks pass |
| GL test | 2/2 pass |

---

## 5. Third Harden Run (2026-09-27, RTL at `c403138` + formal/tla fixes F1/F2)

Same flow and PDK versions, with the `c403138` serializer manual shift fix and the SBB-07 fixes from `formal/tla` (F1 `irq_since_read`, F2 TX DREQ reservation; 5 more flops in `sbb07_csr_bank`).

| Check | Result |
|---|---|
| Setup, typ | +5.11 ns (was +5.21 ns) |
| Setup, slow | +4.00 ns, 0 violations (was +4.34 ns) |
| Setup, fast | +5.66 ns |
| Hold | +0.27 typ, +0.09 fast, +0.53 slow, 0 violations |
| Standard cells | 11,007 (was 10,891), 939 flops, 18.1% utilisation |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap | 0 violations (was 2) |
| Max slew, slow corner | 31 pins on 5 nets (was 9 on 1), worst 2.97 ns against 2.51 ns limit (warning only, +4.0 ns timing slack) |
| TT precheck | all 9 checks pass |
| GL test | 2/2 pass (with `ihp-sg13cmos5l` cell model paths) |

---

## 6. Fourth Harden Run (2026-09-27, SBB-06 FIFOs + formal/tla F4-F6)

Same flow and PDK versions, with the SBB-06 split FIFOs (4 x 32-bit TX and RX, replacing the 1-word TX holding register), the RX read-path fixes from `formal/tla` (F4 nibble-0 refresh, F5 RX `HOST_DREQ` reservation) and the gated microcode `DMA_REQ_TRIG` request (F6).

| Check | Result |
|---|---|
| Setup, typ | +5.15 ns (was +5.11 ns) |
| Setup, slow | +4.25 ns, 0 violations (was +4.00 ns) |
| Setup, fast | +5.69 ns |
| Hold | +0.27 typ, +0.10 fast, +0.59 slow, 0 violations |
| Standard cells | 12,806 (was 11,007), 1,189 flops (was 939), 21.9% utilisation (30.0% with the macro) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap | 2 pins at typ and slow, 3 at fast (was 0): SRAM `A_DOUT[33]` 89 fF and `A_DOUT[3]` 75 fF against 64 fF; `A_DOUT[1]` 64.4 fF at fast (warning only) |
| Max slew, slow corner | 16 pins on 4 nets (was 31 on 5), worst 3.04 ns against 2.51 ns (warning only) |
| TT precheck | passes (same checks as the third run) |
| GL test | 2/2 pass |

The FIFOs add 250 flops net (256 storage bits without reset, pointers and counters, less the 33-flop holding register). Utilisation stays low enough for SBB-04 and SBB-02. The max-cap warnings are SRAM data outputs driving long routes, as in the first run; they are not precheck items and the affected paths keep more than 4 ns of setup slack.

## 7. Fifth Harden Run (2026-09-28, SBB-04 I/O Crossbar)

Same flow and PDK versions, with SBB-04 (`rtl/sbb04_io`: synchronizers and glitch filters on all eight `uio` inputs, microcode pin latch, four output channels with data/OE sources including the SPI clock, crossbar, CAN arbitration comparator) and the new CSRs `CSR_IO_ARB_CTRL` (`0x3E`) and `CSR_IO_SPI_MODE` (`0x3F`).

**Finding (same class as §2.1).** The first SBB-04 run drove `uio_out`/`uio_oe` combinationally through the source, open-drain OE and channel-priority logic. It routed clean but closed the slow corner at **+0.03 ns** on `uio_out[0]` (typ +2.49 ns), because `src/base.sdc` leaves only 35 % of the 20 ns period (6.75 ns) for clock-to-pad on the premise that every output is a flop. **Fix:** SBB-04 registers the pads (16 flops, reset to `uio_oe = 0x01`, `uio_out[0] = 1`); every output moves by one cycle, so MOSI/SCK/CS alignment and glitch-pulse width are unchanged, and the CAN comparator's delay tap moved from `L - 1` to `L` (12-stage line).

| Check | Result |
|---|---|
| Setup, typ | +5.62 ns (was +5.15 ns) |
| Setup, slow | +3.76 ns, 0 violations (was +4.25 ns) |
| Setup, fast | +6.00 ns (was +5.69 ns) |
| Hold | +0.29 typ, +0.11 fast, +0.47 slow, 0 violations |
| Standard cells | 13,786 (was 12,806), 1,303 flops (was 1,189), 23.8% utilisation (31.7% with the macro) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap | 7 pins at every corner (was 2-3), all SRAM `A_DOUT` bits (worst `A_DOUT[44]` 89 fF against 64 fF) (warning only) |
| Max slew, slow corner | 22 pins (was 16), worst 3.18 ns against 2.51 ns on one internal 16-load net (warning only) |
| TT precheck | passes |
| GL test | 3/3 pass (new `test_io_crossbar` exercises SBB-04 on the pins) |

The worst slow-corner path is internal (SRAM read to a Timer 1 counter bit); the 0.5 ns lost against the fourth run is on SRAM-to-sequencer paths outside SBB-04's logic, most likely from the larger placement. The extra flops are SBB-04 (104), the two CSRs, and the SBB-05 glitch generator, which synthesis removed while no pad could carry its pulse. Utilisation still leaves room for SBB-02.

The Gowin build (open-source flow in the cloud workspace, `yowasp` Yosys and nextpnr-himbaechel, 3 placement seeds) reports **97-102 MHz** Fmax with SBB-04 against **123-135 MHz** for the same flow on the pre-SBB-04 RTL. The critical path is SRAM read → sequencer issue mask → TX shifter/CRC → `tx_shift_reg` (about 4.5 ns logic, 5.8 ns routing), none of it SBB-04 logic; tying SBB-04's microcode inputs or `ARB_LOST` off does not recover it, so it looks like placement rather than a new logic path. It is still over 3.5× the 27 MHz board clock, but below the 120 MHz of REQ-PROT-FPGA-01.

## 8. Sixth Harden Run (2026-09-30, SBB-02 Line Coding & Bit-Stuffer)

> **Note (2026-09-30):** this run used the RTL before the SBB-02 generalizations (16-bit Manchester RX period, rising-edge lock, run-polarity bit) and the width-aware CRC reflection register, which add about 550 standard cells and about 40 flops before place and route. The FPGA build with them closes at 103.9 and 102.7 MHz (seeds 1 and 2). A new harden and gate-level run are still pending.

Same flow and PDK versions, with `rtl/sbb02_line` and the SBB-01 serializer/deserializer hooks. No physical-design changes were needed.

| Check | Result |
|---|---|
| Setup, typ / slow / fast | +5.59 / +3.75 / +5.97 ns (was +5.62 / +3.76 / +6.00) |
| Hold | +0.29 typ, +0.11 fast, +0.46 slow, 0 violations |
| Standard cells | 14,406 (was 13,786), 1,339 flops (was 1,303), 24.7% utilisation (32.5% with the macro) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap / max slew | 1-2 pins per corner / 12 pins slow corner (warnings only) |
| TT precheck | passes |
| GL test | 4/4 pass (new `test_line_coding`) |

SBB-02 adds about 620 cells and 36 flops with no timing impact. The Gowin build (3 seeds) reports **99-111 MHz** Fmax with SBB-02, above the 90 MHz floor of REQ-PROT-FPGA-01.

## 9. Seventh Harden Run (2026-10-02, SBB-02 Generalizations & CRC-1..32)

> **Note:** Synthesis ran on commit `6a72eb1` before the IrDA SIR additions. Precheck was not run on this run.

Same flow and PDK versions, with the generalized SBB-02 line coder (16-bit Manchester RX period range 4 to 65,535 clocks covering wM-Bus Mode S, T2, and R; `CSR_LINE_MOD_CONFIG[3]` rising-edge/idle-low lock edge; run-polarity bit for HDLC bit-stuffing) and the width-aware CRC reflection engine verified for all widths 1 to 32 against Rocksoft catalogue values (`tb_sbb01_crc_widths.sv`).

| Check | Result |
|---|---|
| Setup, typ / slow / fast | +5.54 / +1.97 / +5.94 ns (was +5.59 / +3.75 / +5.97) |
| Reg-to-reg setup, typ / slow / fast | +8.77 / +1.97 / +12.80 ns |
| Hold, typ / slow / fast | +0.29 / +0.42 / +0.11 ns, 0 violations |
| Standard cells | 15,225 (was 14,406), 1,379 flops (was 1,339), 26.0% utilisation (33.6% with the macro) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap / max slew | 3 pins per corner (warning only) / 0 violations |
| TT precheck | not run (IrDA not included) |
| GL test | 4/4 pass on `tt_um_proto_emu.nl.v` |

The generalizations add 819 standard cells and 40 flops post-PnR, with 22.4% routing utilization and 749.6 mm wirelength. Timing closes with +1.97 ns of slack at 50 MHz under the slow corner (1.08 V, 125 °C), with 0 DRC, clean LVS, and 0 antenna violations. Gate-level simulation passes all 4 cocotb tests against the hardened netlist.

## 10. Eighth Harden Run (2026-10-02, Full SBB-02 with IrDA SIR Mode)

Same flow and PDK versions (`IHP-Open-PDK` @ `2bbec75`, LibreLane 3.1.0.dev3 in Docker). Includes the complete SBB-02 line coding block: 16-bit Manchester RX period, rising-edge lock edge, HDLC run-polarity bit, CRC-1..32 reflection engine, and the IrDA SIR pulse generator (`ir_q`) and pulse decoder (`ir_catch`).

| Check | Result |
|---|---|
| Setup, typ / slow / fast | +5.51 / +3.03 / +5.94 ns (was +5.54 / +1.97 / +5.94) |
| Reg-to-reg setup, typ / slow / fast | +9.49 / +3.03 / +13.17 ns |
| Hold, typ / slow / fast | +0.28 / +0.45 / +0.10 ns, 0 violations |
| Standard cells | 15,190 (was 15,225), 1,381 flops (+2 flops for `ir_q` & `ir_catch`), 25.87% utilisation (33.52% with the macro) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap / max slew | 6 pins per corner (warning only) / 11 pins slow corner (warning only) |
| TT precheck | all 9 checks pass (full PDK DRC deck, 172.3 s) |
| GL test | 5/5 pass on `tt_submission/tt_um_proto_emu.v` |

**Slow-corner analysis:** Setup slack at the slow corner (1.08 V, 125 °C) recovered from +1.97 ns to **+3.03 ns** (+1.06 ns margin gain), confirming that the 7th run's variation was placement-induced. The critical path remains the architectural SRAM instruction fetch: `u_sram/A_DOUT[16]` (access delay 5.57 ns) → instruction decode & branch logic → `u_sbb03.u_pc_gen.pc_reg[0]` (`_19106_/D`), closing with +3.03 ns of setup slack. All 9 TT prechecks passed cleanly on `tt_submission/tt_um_proto_emu.gds`, and all 5 cocotb gate-level tests passed on the submission netlist (including `test_irda`).

## 11. Ninth Harden Run (2026-10-05, CAN 2.0B Fault Confinement, TEC/REC, Bus-Off & Overload Frames)

Same flow and PDK versions (`IHP-Open-PDK` @ `2bbec75`, LibreLane 3.1.0.dev3 in Docker). Includes hardware CRC append in SBB-01 (`CSR_TX_SHIFTER_CTRL[4]`), CAN frame engine in SBB-02 with autonomous edge re-sync, ACK generation and verification, CAN 2.0B / ISO 11898-1 fault confinement with Transmit and Receive Error Counters (`CSR_CAN_TEC`, `CSR_CAN_REC`), Error-Passive state, Bus-Off state with 128-event recovery counter, Overload frame generator, and programmable sample point (`CSR_TIMER_SAMPLE_PT`).

| Check | Result |
|---|---|
| Setup, typ / slow / fast | +5.56 / +1.93 / +5.95 ns (was +5.51 / +3.03 / +5.94) |
| Reg-to-reg setup, typ / slow / fast | +9.52 / +1.93 / +13.19 ns |
| Hold, typ / slow / fast | +0.27 / +0.43 / +0.10 ns, 0 violations |
| Standard cells | 16,739 (was 15,190), 1,510 sequential cells (+129 flops for CAN fault confinement & counters), 35.89% utilisation (with the macro) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean / 0 |
| Max cap / max slew | 3 corners (warning only) / slow corner (warning only) |
| TT precheck | all 9 checks pass (full PDK DRC deck, 180.2 s) |
| GL test | 5/5 pass on `tt_submission/tt_um_proto_emu.v` |

**Analysis:**
- **Area & Headroom:** The standard cell count grew from 15,190 to 16,739 (+1,549 cells including hold/timing repair buffers), and sequential cells increased from 1,381 to 1,510 (+129 flops for CAN fault confinement, error counters, and bus-off recovery). Tile utilization is 35.89% (well within the $\le 45\%$ REQ-NFR-AREA-03 limit). Wirelength increased from 749.6 mm to 848.5 mm.
- **Timing Closure:** Closes comfortably at 50 MHz across all three corners (+1.93 ns setup slack at the worst-case slow corner: 1.08 V, 125 °C, 0 violations).
- **Physical Verification:** 0 routing DRC errors, 0 KLayout DRC errors, 0 antenna violations, clean LVS (0 net differences, 0 device differences). All 9 Tiny Tapeout prechecks passed on `tt_submission/tt_um_proto_emu.gds`.
- **Silicon Gate-Level Signoff:** All 5 cocotb gate-level simulation tests pass on `tt_submission/tt_um_proto_emu.v` (`test_host_bus_and_sram`, `test_microcode_fetch`, `test_io_crossbar`, `test_line_coding`, `test_irda`).

## 12. Tenth Harden Run (2026-10-05, Corrected CAN Fault Confinement, Stuffer Timing Fix & CAN Gate-Level Signoff)

Built from the corrected CAN fault-confinement replacement (read-only `CSR_CAN_TEC`/`REC`, new status register layout `[5]` bit error, `[6]` error passive, `[7]` bus-off), the stuffer timing fix, and the new gate-level CAN testbench (`test_can_frame_engine`). Flow and PDK versions: `IHP-Open-PDK` @ `2bbec75`, LibreLane 3.1.0.dev3 in Docker.

| Check | Result |
|---|---|
| Setup, typ / slow / fast | +5.59 / +3.03 / +5.97 ns (was +5.56 / +1.93 / +5.95 ns) |
| Reg-to-reg setup, typ / slow / fast | +9.53 / +3.03 / +13.08 ns |
| Hold, typ / slow / fast | +0.29 / +0.43 / +0.11 ns, 0 violations |
| Standard cells | 16,931 (was 16,739), 1,522 sequential cells (+12 flops), 36.10% utilisation with macro (28.74% stdcell) |
| Routing DRC / KLayout DRC / LVS / antenna | 0 / 0 / clean (0 net/device diffs) / 0 |
| Wirelength | 858.65 mm (was 848.5 mm) |
| Max cap / max slew | 5 pins per corner (warning only) / 49 pins slow corner (warning only) |
| TT precheck | all 9 checks pass (full PDK DRC deck in 167.3 s) |
| GL test | **6/6 pass** on `tt_submission/tt_um_proto_emu.v` (including `test_can_frame_engine`) |

**Analysis:**
- **Area & Headroom:** Standard cell count reached 16,931 (+192 cells over 9th harden), and sequential cells reached 1,522 (+12 flops). Total tile utilization is 36.10% with the macro (8.90% headroom remaining under the 45.0% `REQ-NFR-AREA-03` ceiling).
- **Timing Closure:** Slow-corner setup slack improved to **+3.03 ns** at 50 MHz (1.08 V, 125 °C), with 0 setup violations and 0 hold violations (+0.107 ns worst hold slack).
- **Physical Verification:** Zero DRC errors (routing and KLayout), zero antenna violations, clean LVS. All 9 Tiny Tapeout prechecks passed cleanly on `tt_submission/tt_um_proto_emu.gds`.
- **Silicon Netlist Gate-Level Signoff:** All 6 cocotb gate-level simulation tests pass on `tt_submission/tt_um_proto_emu.v`:
  1. `test_host_bus_and_sram`: Host bus protocol, chip ID, CSR read/write, SRAM walking ones/zeros/random patterns.
  2. `test_microcode_fetch`: Microcode execution from SRAM macro.
  3. `test_io_crossbar`: Registered pad states, TX channel remap, push-pull/open-drain pin commands, SPI clock modes 0–3.
  4. `test_line_coding`: SBB-02 CAN stuffing (N=5), Manchester loopback, stuff violation flags and ACK.
  5. `test_irda`: IrDA SIR 3/16-pulse wire encoding and RX decode.
  6. `test_can_frame_engine`: **Full CAN 2.0B multi-word frame with autonomous hardware CRC-15 append**, bit-destuffing, CRC residue verification, EOF detection, verifying `CSR_CAN_STATUS = 0x10` (`frame_ok = 1`), `TEC = 0`, `REC = 0`, and exact destuffed golden words in RX FIFO.

## 13. Eleventh Harden Run (2026-10-25, Gate G1 Frozen RTL Signoff — Layer 1 Status Stream, ISA 2.5 Primitives & Microcoded CAN 2.0B)

Built from the frozen Gate G1 RTL (Milestone F7): Layer 1 33-bit tagged RX status stream (`CSR_PUSH_RX_STATUS = 0x1F`, dual-write FIFO port in `sbb06_fifo.sv` with Wolper scoreboard formal signoff), ISA 2.5 generic primitives (`wait until <cond>`, `loop_load_rx`, `CSR_COND_PIN_SEL` internal signals 8–15, `CSR_TIMER_RESYNC = 0x47`, `CSR_IO_ARB_CTRL[3:0]` bit-monitor modes, dedicated event latch `CSR_EVENT_LATCH_CTRL = 0x4B`), decoupled TX auto-FIFO chaining (`CSR_TX_SHIFTER_CTRL[7]`) and tail/CRC chaining (`CSR_TX_FRAME_LEN[7:6]`), removal of fixed-function CAN frame hardware in favor of the unified `can.pasm` transceiver microcode (245 words at F7; 254 words post-freeze with Bus-Off 11-recessive-bit reporting), and timing-path optimizations in `sbb01_galois_crc.sv` (per-bit thermometer `width_mask`, registered `width_mask_q`, and split 16-bit equality comparators `crc_eq_lo && crc_eq_hi`) and `sbb03_seq.sv` / `sbb03_pc_gen.sv` (unmasked instruction fields into PC/loop units with Shannon-factored `next_fetch_pc`). Flow and PDK versions: `IHP-Open-PDK` @ `2bbec75`, LibreLane 3.1.0.dev3 in Docker.

| Check | Result |
|---|---|
| Setup, typ / slow / fast | **+5.45 / +1.20 / +5.88 ns** (0 setup violations across all 3 corners) |
| Reg-to-reg setup, typ / slow / fast | +8.28 / +1.20 / +12.25 ns |
| Hold, typ / slow / fast | **+0.29 / +0.41 / +0.11 ns** (+0.106 ns worst hold slack, 0 violations) |
| Standard cells | 18,029 (was 16,931), 1,580 sequential cells (+58 flops), 37.29% utilisation with macro (30.07% stdcell) |
| Routing DRC / KLayout DRC / LVS / antenna | **0 / 0 / clean (0 net/device diffs) / 0** (406 antenna cells, 43 inserted diodes) |
| Wirelength | 908.38 mm (was 858.65 mm) |
| Max cap / max slew | 1–2 pins per corner (warning only) / 57 pins slow corner (warning only) |
| TT precheck | all 9 checks pass (0 KLayout DRC errors on `tt_submission/tt_um_jfabienke_proto_emu.gds`, renamed from `tt_um_proto_emu.gds`) |
| GL test | **6/6 pass** on `tt_submission/tt_um_jfabienke_proto_emu.v` (including microcoded CAN 2.0B frame reception with hardware CRC-15 append and tagged Layer 1 RX status word `0x04078010`) |

**Analysis:**
- **Area & Headroom:** Standard cell count is 18,029 (including 3,701 timing repair buffers, 2,164 hold buffers, and 406 antenna cells), and sequential cells reached 1,580 (+58 flops for the 33-bit RX FIFO tag bits, `CSR_EVENT_LATCH_CTRL`, `CSR_TIMER_RESYNC`, `CSR_HOST_FLAGS`, and registered `width_mask_q`). Total tile utilization with the macro is **37.29%** (7.71% headroom remaining under the 45.0% `REQ-NFR-AREA-03` ceiling).
- **Timing Closure (ASIC & FPGA):**
  - **ASIC (IHP 130nm SG13CMOS5L):** Closes 50 MHz static timing across all three PVT corners with **+1.204 ns** setup slack at the worst-case slow corner (`nom_slow_1p08V_125C`, $F_{\max} = 53.20\text{ MHz}$), **+5.446 ns** at typical (`nom_typ_1p20V_25C`, $F_{\max} = 68.71\text{ MHz}$), and **+5.880 ns** at fast (`nom_fast_1p32V_m40C`, $F_{\max} = 70.82\text{ MHz}$), with 0 setup violations and 0 hold violations (**+0.106 ns** worst hold slack).
  - **FPGA (Tang Nano 20K Gowin GW2AR-LV18QN88C8/I7):** Upgraded system clock from 27 MHz to **50.143 MHz** ($27\text{ MHz} \times 13 / 7$) via on-chip `rPLL`, closing static timing above the 90.0 MHz signoff floor across all 3 placement seeds: **114.44 MHz** (Seed 1), **93.96 MHz** (Seed 2), and **103.31 MHz** (Seed 3), averaging **103.90 MHz** ($2.07\times$ margin over the 50.143 MHz operating clock).
- **Physical & Gate-Level Verification:** Zero routing DRC errors, zero KLayout DRC errors, zero antenna violations, clean LVS. All 9 Tiny Tapeout prechecks passed cleanly on `tt_submission/tt_um_jfabienke_proto_emu.gds`, and all 6 cocotb gate-level simulation tests pass on `tt_submission/tt_um_jfabienke_proto_emu.v`.

---

## 14. Twelfth Harden Run (2026-11-21, Final `8x4` Competition Tile Allocation — Frozen Gate `G1` RTL Signoff)

Built from the **exact same unmodified frozen Gate `G1` RTL** (`18493a2`, `git diff 18493a2 HEAD -- rtl/` empty) after expanding `tinytapeout/info.yaml` from `6x4` to the confirmed competition `8x4` tile allocation (`1724.16 × 710.64 µm`, `tt_block_8x4_pgvdd.def`). Flow and PDK versions: `IHP-Open-PDK` @ `2bbec75`, LibreLane `3.1.0.dev3` in Docker (`tt_um_jfabienke_proto_emu`).

| Check | Result (`8x4` Final Submission — Supersedes §13 `6x4`) |
|---|---|
| Setup, typ / slow / fast (`50 MHz`) | **`+5.19 / +3.613 / +5.70 ns`** (`Fmax = 61.02 MHz` at slow `1.08 V, 125 °C`; 0 setup violations across all 3 corners) |
| Reg-to-reg setup, typ / slow / fast | `+9.81 / +3.613 / +13.08 ns` |
| Hold, typ / slow / fast | **`+0.28 / +0.41 / +0.106 ns`** (`0` hold violations) |
| Standard cells & utilization | `18,045` stdcells, `1,580` sequential cells, **`27.94%`** utilization with macro (`21.92%` stdcell) |
| Routing DRC / KLayout DRC / LVS / antenna | **`0 / 0 / clean (0 net/device diffs) / 0`** (`0.134 mV` worst IR drop) |
| Wirelength | **`777.98 mm`** (`−14.4%` vs. `908.38 mm` on `6x4`) |
| Max slew warnings (slow corner) | **`6`** pins (down from `57` pins on `6x4`) |
| TT precheck | **`9/9` PASS** ([`tinytapeout/signoff/precheck_results.md`](../../tinytapeout/signoff/precheck_results.md)) on committed [`tt_um_jfabienke_proto_emu.gds`](../../tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.gds) |
| Unbounded RTL ↔ GL Equivalence | **PROVED** via Yosys + ABC `dprove` ([`formal/equiv/check_equiv.sh`](../../formal/equiv/check_equiv.sh), `3,166` latches, `39,343` nodes in `32 s`) |
| Black-Box GL Cocotb | **`32/32` PASS** on [`tt_um_jfabienke_proto_emu.v`](../../tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v) (`142.13 s`, covering all baseline protocols + all 20/20 post-freeze census protocols) |

**Analysis:** Expanding from `6x4` to `8x4` decongested placement around the `256×64` SRAM-to-sequencer paths, cutting total wirelength by `14.4%`, reducing slow-corner slew warnings from `57` to `6`, and **tripling worst-case slow-corner setup margin** (`+1.204 ns` → **`+3.613 ns`**). Committed submission artifacts and machine-readable metrics live in [`tinytapeout/tt_submission/`](../../tinytapeout/tt_submission/) and [`tinytapeout/signoff/metrics.json`](../../tinytapeout/signoff/metrics.json).







