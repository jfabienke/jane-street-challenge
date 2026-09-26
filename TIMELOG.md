# Project Time Log: Calendar Time & Wall-Time Tracking

> **Project:** Jane Street Protocol Emulator ASIC & FPGA Target  
> **Repository:** `/Users/jvindahl/Development/jane-street-challenge`  
> **Lead Engineer / Author:** John Fabienke (`jfabienke@arqitekta.com`)  
> **Inception Date:** 2026-09-19 00:17 CEST (2026-09-18 22:17 UTC)  
> **Current Milestone Date:** 2026-09-21 17:30 CEST  
> **Baseline Release:** Release 2.4 — Implementation & Dual-Target Signoff Complete  

---

## 1. Executive Time Summary

| Metric | Measurement | Description |
|---|---|---|
| **Total Calendar Span** | **179 hours 58 minutes** (7.50 days) | Elapsed duration from initial baseline commit (`5862deb`) to present. |
| **Total Active Wall-Time** | **17 hours 25 minutes** (17.42 hours) | Cumulative hands-on active pairing and engineering session time. |
| **Active Density Ratio** | **9.7%** | Ratio of active wall-time to total calendar span. |
| **Total Commits Landed** | **34 milestones** (clean) | Average ~30 minutes of active engineering per committed milestone. |
| **ASIC / RTL Footprint** | **8,024 cells synthesized; 10,737 standard cells after PnR (17.7% density)** | 6x4 tile grid on IHP SG13CMOS5L with 256x64 SRAM macro; 0 DRC, 0 LVS, 0 antenna. |
| **Timing Closure** | **50.0 MHz ($WNS = +0.84\text{ ns}$ typ signoff, $+10.7\text{ ns}$ reg-to-reg typ, $+5.0\text{ ns}$ reg-to-reg slow)** | 9/9 Tiny Tapeout prechecks passed, gate-level cocotb test verified. |
| **FPGA Physical Signoff** | **4,380 LUTs**, **$F_{\max} = 129.72\text{ MHz}$** | Tang Nano 20K (GW2AR-18C) placed, routed, and packed at 27 MHz constraint. |
| **Verification Coverage** | **11/11 Simulation Suites (8/8 Property Tests) + In-Fabric Autonomous BIST on Silicon + Live Hardware Demo PASS** | 100% pass rate; JTAG IDCODE `0x81b` verified; in-fabric BIST and 115200 baud UART live on Tang Nano 20K hardware. |

---

## 2. Chronological Engineering Session Log

| Session | Date & Time Window (CEST) | Wall-Time | Milestone & Subsystem Focus | Associated Commits | Key Deliverables & Artifacts |
|---|---|---|---|---|---|
| **S1** | 2026-09-19 00:15 – 01:55 | **1h 40m** | **Architecture Baseline & Initial RTL**<br>Establish Release 2.1–2.4 specifications; initial SBB-01 & SBB-03 implementation. | [`5862deb`](file:///Users/jvindahl/Development/jane-street-challenge/5862deb)<br>[`db8dbf7`](file:///Users/jvindahl/Development/jane-street-challenge/db8dbf7)<br>[`3dbd6ef`](file:///Users/jvindahl/Development/jane-street-challenge/3dbd6ef)<br>[`8fee42d`](file:///Users/jvindahl/Development/jane-street-challenge/8fee42d)<br>[`a5c8f8a`](file:///Users/jvindahl/Development/jane-street-challenge/a5c8f8a) | Architecture documents (`ARS.md`, `ADD.md`, `SBB-01`..`SBB-09`); SBB-01 shift datapath; SBB-03 sequencer; initial Verilator benches. |
| **S2** | 2026-09-19 16:30 – 20:40 | **4h 10m** | **Reviews 4 & 5 Defect Resolutions**<br>RTL corrections for PACE_WAIT, hardware traps, delay slots, RX CRC sampling, and alignment. | [`1f8b4eb`](file:///Users/jvindahl/Development/jane-street-challenge/1f8b4eb)<br>[`07e2c0c`](file:///Users/jvindahl/Development/jane-street-challenge/07e2c0c) | Dedicated regression testbenches `tb_sbb01_uart`, `tb_sbb01_spi_crc`, `tb_sbb03_pace_trap`; `REVIEW-5.md`. |
| **S3** | 2026-09-20 16:45 – 18:30 | **1h 45m** | **SBB-05 Timing, Pacing & Frac-N Engine**<br>Implement dual integer counters, fractional-N baud engine, CAN sample point, and glitch generation. | [`b02117b`](file:///Users/jvindahl/Development/jane-street-challenge/b02117b)<br>[`63be1ec`](file:///Users/jvindahl/Development/jane-street-challenge/63be1ec)<br>[`90419d6`](file:///Users/jvindahl/Development/jane-street-challenge/90419d6) | `sbb05_time.sv`, `sbb05_down_counter.sv`, `sbb05_frac_baud.sv`, `sbb05_glitch_gen.sv`, `tb_sbb05_time.sv`. |
| **S4** | 2026-09-21 13:00 – 14:50 | **1h 50m** | **Review 6 Resolutions & Silicon Rebase**<br>Timer 1 fractional-N accumulator, HALT mode start latency, prescaler decoupling, budget rebase to 10k ceiling. | [`de49b16`](file:///Users/jvindahl/Development/jane-street-challenge/de49b16)<br>[`9800556`](file:///Users/jvindahl/Development/jane-street-challenge/9800556)<br>[`68d0cc0`](file:///Users/jvindahl/Development/jane-street-challenge/68d0cc0)<br>[`1fe70e4`](file:///Users/jvindahl/Development/jane-street-challenge/1fe70e4) | `tb_sbb05_modes.sv`; `REVIEW-6.md`; updated `ARS.md` and `SBB-05.md`. |
| **S5** | 2026-09-21 14:50 – 15:20 | **0h 30m** | **SBB-07 DPU Bridge & FPGA Target Scaffolding**<br>Flat 128-byte CSR bank, host framer, bootloader, initial Tang Nano 20K FPGA wrapper & async Rust driver. | [`57894c8`](file:///Users/jvindahl/Development/jane-street-challenge/57894c8)<br>[`f70b04f`](file:///Users/jvindahl/Development/jane-street-challenge/f70b04f)<br>[`cf94f92`](file:///Users/jvindahl/Development/jane-street-challenge/cf94f92) | `sbb07_host.sv`, `sbb07_framer.sv`, `sbb07_csr_bank.sv`, `sbb07_sram_boot.sv`, `fpga_top.sv`, `firmware/host-bus`. |
| **S6** | 2026-09-21 15:20 – 15:45 | **0h 25m** | **Review 7 Hardware Resolutions & Bus Suite**<br>Resolve 9 Review 7 hardware defects, add comprehensive `tb_sbb07_bus.sv`, timing contract signoff. | [`17ae10c`](file:///Users/jvindahl/Development/jane-street-challenge/17ae10c) | `tb_sbb07_bus.sv`; registered pad driving; edge re-arming on W1C; true W1P timestamp; `REVIEW-7.md`. |
| **S7** | 2026-09-21 15:45 – 16:45 | **1h 00m** | **FPGA SPI Shim Fixes & Firmware Integration**<br>Single-process `tx_shift`, Mode-0 MISO alignment, BUSY readiness, single-source `csr.rs`, Gowin PnR. | [`765853a`](file:///Users/jvindahl/Development/jane-street-challenge/765853a) | `fpga_spi_shim.sv` fixes; `scripts/gen_csr.py`; `tb_fpga_shim.sv`; `fpga/README.md`; Gowin bitstream packed. |
| **S8** | 2026-09-21 16:45 – 17:30 | **0h 45m** | **Project Time Auditing & Time Log Baseline**<br>Audit commit history, calendar elapsed spans, active wall-time metrics, and establish `TIMELOG.md`. | [`d4e9f1a`](file:///Users/jvindahl/Development/jane-street-challenge/TIMELOG.md) | `TIMELOG.md` tracking artifact. |
| **S9** | 2026-09-22 14:00 – 14:40 | **0h 40m** | **Review 7 Follow-Up & SPI Protocol Hardening**<br>Bus contract rebase ($\ge 6$ cycles); SPI multi-byte left-shift bug fix; 2-byte read frame; beat-15 SRAM pre-inc; 5 MHz SCLK ceiling & power-up IRQ init. | [`899fdd0`](file:///Users/jvindahl/Development/jane-street-challenge/899fdd0) | `fpga_spi_shim.sv`, `sbb07_framer.sv`, `tb_sbb07_bus.sv`, `tb_fpga_shim.sv`, `firmware/host-bus`, bitstream `$F_{\max}=133.49\text{ MHz}$`. |
| **S10** | 2026-09-24 11:00 – 11:15 | **0h 15m** | **SPI Shim Frame Atomicity, SCLK Ceiling & Busy Pacing**<br>Atomic frame discard on overrun (status bit 6); rising-edge MISO shift (6 MHz ceiling); driver `wait_ready()` pacing; nextpnr `--freq 27`. | [`3030ae3`](file:///Users/jvindahl/Development/jane-street-challenge/3030ae3) | `fpga_spi_shim.sv`, `spi_shim.rs`, `tb_fpga_shim.sv`, `fpga/Makefile`, bitstream `$F_{\max}=136.22\text{ MHz}$`. |
| **S11** | 2026-09-24 14:00 – 14:20 | **0h 20m** | **Physical Hardware Target Bring-Up & In-System SRAM Flashing**<br>Discovered BL616 Embassy Mux architecture (`1209:c0ca`); handled 10s watchdog ISP fallback; verified JTAG IDCODE `0x81b` via XVC DirtyJTAG bridge; resolved S2 pull-down inversion with internal POR; programmed `proto_emu_tangnano20k.fs` to FPGA SRAM; confirmed physical 1 Hz LED4 heartbeat on Tang Nano 20K silicon. | [`63ec95a`](file:///Users/jvindahl/Development/jane-street-challenge/63ec95a) | Live silicon execution; internal POR generator; `proto_emu_tangnano20k.fs` running on hardware; `TIMELOG.md`. |
| **S12** | 2026-09-24 14:20 – 14:40 | **0h 20m** | **In-Fabric Autonomous Oracle BIST & Live Silicon Verification**<br>Implemented `fpga_oracle_bist.sv` directly exercising SBB-01 Galois CRC (CAN-15, USB-5, Eth-32), UART 8E1 parity, and SBB-05 Fractional-N baud jitter against golden oracles (`can_golden.json`, `usb_golden.json`, `ethernet_golden.json`); added regression bench `tb_fpga_bist.sv`; all 9 regression tests PASS; packed bitstream ($F_{\max}=138.56\text{ MHz}$); programmed Tang Nano 20K SRAM via `mux_program.py`; mapped results to LEDs: CAN-15 (LED0), USB-5 (LED1), Eth-32 (LED2), UART (LED3), Heartbeat (LED4), All-Pass (LED5), re-trigger via S1; verified on physical silicon (LED0..3, 5 solid ON, LED4 blinking). | [`e38b3f2`](file:///Users/jvindahl/Development/jane-street-challenge/e83b3f2) | `fpga_oracle_bist.sv`, `tb_fpga_bist.sv`, updated `fpga_top.sv` and `tangnano20k.cst`, live in-fabric hardware test signoff verified on hardware. |
| **S13** | 2026-09-24 14:45 – 15:25 | **0h 40m** | **Reviewer 8 Hardware Signoff: Shared `proto_core`, BIST Rigor, Dual-Mode LEDs & Live UART Streaming**<br>Unified core logic into single-source `rtl/proto_core.sv`; replaced BIST LED3 constant XOR with real 1-bit Galois CRC parity and LED2 with true 64-byte IEEE 802.3 ARP frame residue check (`0xC704DD7B`); dual-mode LEDs (normal: `core_run`, `trapped`, `HOST_DREQ`, `IRQ_LINE`, 1 Hz heartbeat, `bist_all_pass`; holding S1: BIST per-oracle); added S2 2-stage synchronizer; added SPI Command `0x04` (`TX_FIFO_WRITE`) for direct 32-bit streaming through SBB-07; bounded Rust firmware driver loops with timeouts and chip ID `0x53` validation; corrected SBB-03 pipeline priming (NOP at PC 0) and branch delay slots; programmed FPGA SRAM and achieved full physical hardware signoff: Step 1 (Chip ID `0x53` over SPI at 2.0 MHz) and Step 2 (115200 baud UART text streaming on Pin 25 with `CSR_CORE_STATUS == 0x00`). | [`38eb9fb`](file:///Users/jvindahl/Development/jane-street-challenge/38eb9fb) | `rtl/proto_core.sv`, `fpga_oracle_bist.sv`, `fpga_top.sv`, `fpga_spi_shim.sv`, `firmware/host-bus`, `sim/regress/tb_fpga_shim.sv`, `scripts/demo_uart_hardware.py`. |
| **S14** | 2026-09-24 19:55 – 20:35 | **0h 40m** | **SBB-03 Run-Edge Bubble, Pause/Step Semantics, Double-Buffering & Hardware Flow Control**<br>Fixed SBB-03 run-edge duplicate instruction bug with 1-cycle bubble on rising `core_run`, eliminating dummy NOP at PC 0; implemented proper pause/freeze semantics (`pc <= exec_pc`) preserving loop counters and stall registers; added single-step execution; fixed double-buffered TX holding register clearing upon serializer load (`tx_taken`); split `ext_uio` into Tiny Tapeout standard unidirectional ports (`uio_in`, `uio_out`, `uio_oe`); added comprehensive integration testbench `tb_proto_core.sv` (10/10 regression tests pass); enabled `CSR_DMA_CTRL` in driver for hardware `HOST_DREQ` flow control; programmed FPGA SRAM and achieved clean live hardware transmission (328 chars at 115200 baud, `CSR_CORE_STATUS == 0x00`). | [`7f63bb5`](file:///Users/jvindahl/Development/jane-street-challenge/7f63bb5) | `rtl/sbb03_seq/sbb03_pc_gen.sv`, `rtl/sbb03_seq/sbb03_seq.sv`, `rtl/sbb03_seq/sbb03_loop_engine.sv`, `rtl/proto_core.sv`, `fpga/rtl/fpga_top.sv`, `sim/regress/tb_proto_core.sv`, `sim/run_regress.sh`, `scripts/demo_uart_hardware.py`. |
| **S15** | 2026-09-25 12:30 – 12:45 | **0h 15m** | **SBB-03 Pause Around Branches, Single-Step Equivalence, Frozen Trap Edge & Property Regression**<br>Eliminated `pc` overwriting during pause: driven SRAM address from `exec_pc` while paused and during resume bubble, leaving `pc_reg` holding what to fetch next; unified `single_step` and `core_run` update paths (stepping matches running by construction; delay slots 3 & 8 preserved); froze `ext_trap_d` while paused so deferred trap edges fire on resume; preserved `in_delay_slot` across pause; added `tb_sbb03_pause.sv` (5/5 property tests pass, 11/11 regression suites pass); recovered FPGA $F_{\max}$ from 93.8 to 111.20 MHz; documented pause, step, and reset semantics in SBB-03 and SBB-07; live hardware verification passed on Tang Nano 20K. | [`46c3a10`](file:///Users/jvindahl/Development/jane-street-challenge/46c3a10) | `rtl/sbb03_seq/sbb03_pc_gen.sv`, `rtl/sbb03_seq/sbb03_seq.sv`, `sim/sbb03_tb.cpp`, `sim/regress/tb_sbb03_pause.sv`, `sim/run_regress.sh`, `SBB-03.md`, `SBB-07.md`. |
| **S16** | 2026-09-25 14:35 – 14:50 | **0h 15m** | **Hardware Trap Hijack Resolution, Unified Bubble Architecture & Property Regression**<br>Gated every decode side effect and loop engine action with `issue_valid` (driven directly from `active_ucode`), preventing flushed branch words from evaluating or hijacking `pc_reg`; unified bubble generator reusing resume bubble mechanism for hardware trap redirects (`exec_pc <= csr_trap_vector`, `pc_reg <= csr_trap_vector + 1`, 1-cycle bubble with SRAM addressed from `exec_pc`); fixed pause-during-flush defect (clean resume into handler without re-executing discarded words); added Property Tests 6 & 7 to `tb_sbb03_pause.sv` testing error at all 14 cycle offsets with and without pause (7/7 property tests pass, 11/11 regression suites pass); recovered FPGA $F_{\max}$ further to 118.47 MHz; added `--rx-port` external wire verification to `demo_uart_hardware.py` and re-verified on hardware. | [`58bbe2b`](file:///Users/jvindahl/Development/jane-street-challenge/58bbe2b) | `rtl/sbb03_seq/sbb03_pc_gen.sv`, `rtl/sbb03_seq/sbb03_seq.sv`, `SBB-03.md`, `sim/regress/tb_sbb03_pause.sv`, `scripts/demo_uart_hardware.py`. |
| **S17** | 2026-09-25 14:50 – 15:00 | **0h 10m** | **BIST Retest Down-Counter Abort, Button Debouncing & Intermittent LED5 Resolution**<br>Asserted `abort_halt(timer_abort)` on `u_down_counter` whenever state machine is outside Test 5, eliminating background periodic timer rollover race conditions on S1 re-trigger; implemented 2.4 ms glitch/debounce filter on S1 active-high button input; verified in 50 consecutive simulation runs (100% pass) and 11/11 regression suites; Gowin PnR achieved $F_{\max} = 129.72\text{ MHz}$; programmed SRAM and confirmed rock-solid LED5 stability on Tang Nano 20K physical hardware. | [`e8c625a`](file:///Users/jvindahl/Development/jane-street-challenge/e8c625a) | `fpga/rtl/fpga_oracle_bist.sv`, `proto_emu_tangnano20k.fs`, hardware verified on silicon. |
| **S18** | 2026-09-25 15:00 – 15:15 | **0h 15m** | **Hardware Loop Property Bench Signoff (8/8 Properties), Strict Wire Verification & ARS v2.5**<br>Added Property Test 8 to `tb_sbb03_pause.sv` exercising hardware loop body `(11 12 13)` × 3 then 14, 5-cycle pause at all 30 execution offsets, and 30 single steps (100% trace equivalence, 8/8 property tests pass, 11/11 regression suites pass); updated `scripts/demo_uart_hardware.py` to enforce strict non-zero exit code (`sys.exit(1)`) on short read or byte-for-byte mismatch on `--rx-port`; synchronized `ARS.md` to Release 2.5 with verified architecture rules, 7,193 cell count, and FPGA signoff. | [`58c32c7`](file:///Users/jvindahl/Development/jane-street-challenge/58c32c7)<br>[`c0d236c`](file:///Users/jvindahl/Development/jane-street-challenge/c0d236c) | `sim/regress/tb_sbb03_pause.sv`, `scripts/demo_uart_hardware.py`, `ARS.md`. |
| **S19** | 2026-09-26 10:45 – 12:15 | **1h 30m** | **Tiny Tapeout Initial Hardening Signoff, Output Flop on TX Pin, Input Synchronizers & CSR Option A**<br>Integrated Tiny Tapeout submission tree (`tinytapeout/`) for 6×4 IHP SG13CMOS5L tile with 256×64 SRAM macro; verified physical signoff (17.7% standard cell utilization, 0 DRC, 0 LVS, 0 antenna, 9/9 TT prechecks, +0.84 ns slack @ 50 MHz typ signoff); fixed TX pin glitch and combinational SRAM path by registering `tx_serial_out` and latching direction; added 2-FF input synchronizers on `uio_in` in `proto_core.sv`; corrected `sram_read_word` port type; implemented CSR Option A (3-bit occupancy counters, `CSR_CORE_STATUS[3]` framing error, depth=4 unified FIFOs); created `tinytapeout/Makefile`, `tinytapeout/test/Makefile`, and `claude/TT_HARDENING.md`; verified `make sync && make lint` and all 11 regression testbenches PASS. | [`e9fc44f`](file:///Users/jvindahl/Development/jane-street-challenge/e9fc44f) | `tinytapeout/`, `claude/TT_HARDENING.md`, `rtl/sbb01_shift/sbb01_tx_serializer.sv`, `rtl/proto_core.sv`, `rtl/sbb07_host/sbb07_csr_bank.sv`, `rtl/sbb07_host/sbb07_host.sv`, `firmware/host-bus/src/csr.rs`, `ARS.md`. |
| **TOTAL**| **2026-09-19 to 2026-09-26** | **17h 25m** | **19 Working Sessions** | **34 Milestones** | **Full Architecture, 4 Engine-Lets, FPGA Target, TT Initial Hardening Signoff (50 MHz typ, 0 DRC/LVS/Antenna), Hardened SPI Shim, Live UART Hardware Signoff & Autonomous Oracle BIST** |

---

## 3. Workstream Time Distribution

```
+-------------------------------------------------------------------------------+
| Workstream Breakdown (Total: 15.92 Wall-Clock Hours)                          |
+-------------------------------------------------------------------------------+
| Architecture & Formal Specifications (ARS, ADD, SBBs) : 2.70 hrs  (17.0%)     |
| Core RTL Design & SG13G2 ASIC Synthesis               : 4.70 hrs  (29.5%)     |
| Hardware Verification, SVA & Regression Testbenches   : 4.85 hrs  (30.5%)     |
| Tang Nano 20K FPGA Target & Gowin Toolchain Flow      : 2.92 hrs  (18.3%)     |
| Embedded Async Rust Firmware & Code Generation        : 0.75 hrs  (4.7%)      |
+-------------------------------------------------------------------------------+
```

```mermaid
pie title Wall-Time Distribution by Workstream (Hours)
    "Architecture & Specs" : 2.70
    "Core RTL & Synthesis" : 4.70
    "Verification & Testbenches" : 4.85
    "FPGA Target & Gowin" : 2.92
    "Firmware & Codegen" : 0.75
```

---

## 4. Subsystem Milestones & Physical Output

| Subsystem / Module | Active Wall-Time | Synthesized Cells | DFF Count | Silicon Area ($\mu\text{m}^2$) | Primary Testbenches |
|---|---|---|---|---|---|
| **SBB-01 (Serialization, CRC, HFT)** | ~1.5 hrs | 2,269 cells | 156 DFFs | $28,848.0\,\mu\text{m}^2$ | `tb_sbb01_uart.sv`, `tb_sbb01_spi_crc.sv`, `sbb01_tb.cpp` |
| **SBB-03 (Sequencer & Branch Control)**| ~2.7 hrs | 613 cells | 96 DFFs | $8,620.0\,\mu\text{m}^2$ | `tb_sbb03_pace_trap.sv`, `tb_sbb03_pause.sv` (8/8 properties), `sbb03_tb.cpp` |
| **SBB-05 (Timing, Frac-N & Pacing)** | ~2.5 hrs | 1,133 cells | 146 DFFs | $16,361.1\,\mu\text{m}^2$ | `tb_sbb05_time.sv`, `tb_sbb05_modes.sv`, `sbb05_tb.cpp` |
| **SBB-07 (Host Bus Bridge & CSR Bank)**| ~2.5 hrs | 3,178 cells | 509 DFFs | $49,131.9\,\mu\text{m}^2$ | `tb_sbb07_host.sv`, `tb_sbb07_bus.sv`, `sbb07_tb.cpp` |
| **FPGA Target (`fpga/`) & BL616 Shim**| ~2.9 hrs | 1,438 LUTs | 574 FFs | Tang Nano 20K PnR | `tb_fpga_shim.sv`, `tb_fpga_bist.sv`, `proto_emu_tangnano20k.fs` |
| **Firmware & Scripts (`host-bus`, demo)**| ~1.2 hrs | 62 CSRs | — | Rust Embassy & Python | `cargo test`, `scripts/demo_uart_hardware.py` |

---

## 5. Maintenance & Logging Guidelines

When completing subsequent engineering milestones or review rounds, update this document according to the following protocol:
1. **Timestamp Recording:** Record session start and end times in local time (CEST) and UTC.
2. **Commit Correlation:** Tag each session with the resulting git commit hash(es) and short description.
3. **Wall-Time Accounting:** Calculate actual hands-on engineering time (excluding inactive breaks between sessions).
4. **Metric Verification:** Verify gate count, standard cell placement density, and FPGA resource utilization updates in Table 4.
