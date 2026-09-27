# SBB-07 Host Bus Protocol: TLA+ Formal Verification & Validation

> **Verification Milestone:** ARS `REQ-VER-TLA-01` (Host Bus Protocol Verification — IRQ & TX paths; RX pending SBB-06)  
> **Target Module:** SBB-07 Host Bus Interface & DPU Bridge (`sbb07_host`, `sbb07_framer`, `sbb07_csr_bank`, `proto_core`)  
> **Toolchain:** TLA+ Tools (TLC 1.8.0 / 2026.09.25), OpenJDK 26, Icarus Verilog 13  
> **Verification Status:** Bounded Model Checking Complete (F1/F2 bounded verification; TLC 70 checks, 315-config stress sweep, 44/44 RTL replay matches; full REQ-VER-TLA-01 awaits SBB-06)

---

## 1. Executive Summary

Cycle-accurate TLA+ formal modeling of the **SBB-07 Host Bus Protocol** was established under [`formal/tla/`](../formal/tla/), covering:
1. **Interrupt Signaling Path ([`SBB07Irq.tla`](../formal/tla/SBB07Irq.tla)):** Edge detectors, `CSR_IRQ_STATUS` latching, write-1-to-clear (W1C), re-arming, and the registered `IRQ_LINE` pad (`uo_out[7]`).
2. **TX Flow Control Streaming ([`SBB07TxStream.tla`](../formal/tla/SBB07TxStream.tla)):** Host driver with asynchronous beat timing, 2-FF input synchronizers, `CMD_TX_FIFO` nibble assembly, FIFO/holding register, serializer pop, and `HOST_DREQ` flow control (`uo_out[6]`).

Model checking with TLC identified two race/timing vulnerabilities in the RTL baseline (prior to `c403138`) and one in the firmware driver. All three were formally repaired, verified against the RTL, and physically validated on the Tang Nano 20K FPGA hardware.

> [!NOTE]
> **Scope & Milestone Tracking:** This covers the interrupt and TX streaming obligations of ARS `REQ-VER-TLA-01`. As tracked in [`ARS.md`](../ARS.md), full signoff of `REQ-VER-TLA-01` (specifically RX exactly-once delivery and RX DREQ flow control) awaits the instantiation of SBB-06 split DMA FIFOs. TLC verifies bounded instances (3 status bits, bursts up to 6 words; depths and pipeline stages match RTL).

---

## 2. Findings & Architectural Resolutions

| Finding | Subsystem | Vulnerability Description | Root Cause | Resolution | Formal & Empirical Evidence |
|---|---|---|---|---|---|
| **F1** | SBB-07 CSR Bank | **Silent IRQ Event Loss on W1C Race:** If a new event fires between the host's `CSR_IRQ_STATUS` read snapshot and its W1C write-back, the write-back inadvertently clears the newly arrived event unseen. `IRQ_LINE` drops prematurely. | W1C cleared all asserted bits in `host_csr_wdata` indiscriminately. | Added `irq_since_read` register in `sbb07_csr_bank.sv` and `host_csr_rd_take` strobe from `sbb07_framer.sv`. W1C clears **only** events the host has actually read since they last fired. | TLC `NoSilentLoss` and `EventuallySeen` violated in G2 (5-state counterexample); holds in G3 across 29,440 states. Replay Test A matches. |
| **F2** | SBB-07 Framer & Host Bridge | **TX Buffer Overflow Under `HOST_DREQ` Pacing:** With the 1-word holding register, streaming overflowed unless $T_h + T_l \ge 7 + D$ ($D$ = host DREQ latency). A host checking DREQ after its last nibble sampled stale space before the holding register updated. | Buffer occupancy only registered upon final push strobe (`R+4`), lowering DREQ at `R+6`. | Added `tx_word_open` in `sbb07_framer.sv` and `tx_space` in `sbb07_host.sv`. DREQ treats a word as occupying space starting from its **first nibble** (`tx_occ_eff = tx_fifo_occ + tx_word_open`). Added `TX_FIFO_DEPTH` parameter. | TLC sweep across 100 configs confirms exact boundary; fix verified invariant across 315 configs ($T_h, T_l \in 1..3$, $D \in 0..4$, Depths 1 & 4). Replay Tests B & C match. |
| **F3** | Firmware Driver | **Unpaced TX FIFO Streaming:** `SpiHostBus::write_tx_fifo` in `firmware/host-bus/src/spi_shim.rs` polled only for SPI shim `!busy`, never verifying `HOST_DREQ`. | Missing flow control polling in driver. | Updated `write_tx_fifo` to pace on `!busy && dreq` (`wait_dreq`), and added explicit `enable_tx_flow_control()`. | `cargo test` (8/8 pass, 3 new tests). |

---

## 3. Formal Model Specifications

### 3.1 Interrupt Model (`SBB07Irq.tla`)
- **State Space:** Clock-cycle accurate. Models pulse inputs (`ucode_irq`, `frame_done`, `error`) and level inputs (`tx_empty`, `rx_ready`).
- **Generations:**
  - `G0` (`57894c8`): Overwrites status vector on W1C (drops same-cycle edges).
  - `G1` (`f70b04f`): Preserves same-cycle edges.
  - `G2` (`17ae10c`..`c403138`): Adds level re-arming on W1C. Violates `NoSilentLoss` and `EventuallySeen`.
  - `G3` (Current RTL): Adds `irq_since_read`. Verifies all properties hold across explored states.
- **Checked Invariants & Properties:**
  - `SameCycleNoLoss`: Edges arriving on the W1C cycle are never dropped.
  - `NoSilentLoss`: Any event not yet read by the host remains latched in `CSR_IRQ_STATUS`.
  - `LevelArmed`: Lost-wakeup freedom for level-triggered conditions.
  - `EventuallySeen`: Under weak fairness of host service, all pulse events are eventually observed.

### 3.2 TX Flow Control Model (`SBB07TxStream.tla`)
- **State Space:** Covers variable host timing ($T_h, T_l \ge 1$), host synchronizer latency ($D \in 0..4$), framer nibble assembly, buffer push/pop, and watermark thresholding.
- **Model Boundaries & Assumptions:**
  - `ucode_dma_sticky` is not modelled: it forces `HOST_DREQ` high regardless of FIFO space. The F2 overflow-freedom guarantee therefore assumes microcode never triggers sticky DMA requests (`DMA_REQ_TRIG`) while `CSR_DMA_CTRL` selects TX flow control (`DMA_EN = 1`, `DMA_DIR = 0`).
  - The model abstracts CSR read/write beats between critical edges to variable cycle delays.
  - Payload skew is zero (absorbed by framer `strobe_rise_d`).
- **Checked Invariants & Properties:**
  - `NoOverflow`: No push lands on a full buffer while the host obeys `HOST_DREQ`.
  - `InOrder`: Every delivered word matches the sent ID in exact sequence without truncation or data corruption.
  - `AllDelivered`: Complete burst delivery under weak fairness of the serializer.

---

## 4. Verification Evidence & Co-Simulation

### 4.1 TLC Model Checker Results
- `SBB07Irq`: G3 verifies `SameCycleNoLoss`, `LevelArmed`, `NoSilentLoss` (29,440 states), and `EventuallySeen` (14,536 states).
- `SBB07TxStream`:
  - `--sweep rule` (pre-fix RTL): Explored 100 timing configurations; confirmed overflow occurs if and only if $T_h + T_l < 7 + D$.
  - `--sweep fix` (current RTL): Explored 315 configurations across fast host beats ($1+1, 2+2, 3+3$), host latencies $D \le 4$, depths 1 & 4, and all watermark thresholds: **100% PASS** (zero overflows, zero out-of-order words).

### 4.2 RTL Replay Bench (`formal/tla/rtl_replay/`)
- A cycle-exact Verilog testbench (`tb_tla_replay.sv`) replaying TLC counterexamples against `tt_um_proto_emu` via the physical Tiny Tapeout pins:
  - **Test A:** W1C race (second event kept, line stays high) $\to$ **MATCH**.
  - **Test A2:** W1C of seen event (cleared normally) $\to$ **MATCH**.
  - **Test B:** 2-word stream into halted core across 24 beat shapes and latencies $\to$ **MATCH** (zero overflows).
  - **Test C:** 6-word stream with core draining periodically $\to$ **MATCH** (6/6 in-order).
  - **Result:** **44/44 checks match TLC predictions**.

---

## 5. Physical Signoff & Hardware Validation

1. **ASIC Implementation (Third TT Harden):**
   - Timing closure at 50 MHz: $+5.11\text{ ns}$ typ setup slack, $+4.00\text{ ns}$ slow setup slack (0 violations).
   - 0 DRC errors, 0 LVS discrepancies, 0 antenna violations, 9/9 Tiny Tapeout prechecks passed.
   - Standard cells: 11,007 (18.1% density); 939 flip-flops.
2. **FPGA Hardware Execution (Tang Nano 20K):**
   - Synthesized and placed with Yosys and nextpnr-himbaechel ($F_{\max} = 105.61\text{ MHz}$; earlier builds ranged from 93.8 to 138.6 MHz, and 105.61 MHz provides ~3.9× margin over the 27 MHz clock).
   - Programmed to FPGA SRAM via `mux_program.py`.
   - Verified with live hardware UART demo paced by `HOST_DREQ`: **100% byte-for-byte wire match (328/328 bytes)** captured by Rusty Probe Lite at 115200 baud with `CSR_CORE_STATUS == 0x00`.

---

## 6. Limits and Obligations

As documented in the authoritative formal specification [`formal/tla/README.md`](../formal/tla/README.md) and [`SBB-07.md`](../SBB-07.md) §2.5 / §2.6, subsequent integration and software work must adhere to the following contracts:

1. **Host Firmware W1C Read-Before-Clear Contract (F1):**
   - Because `sbb07_csr_bank.sv` maintains `irq_since_read` to prevent silent event loss, issuing a write-1-to-clear to `CSR_IRQ_STATUS` without first reading it will **not** clear unread events.
   - All host driver routines must read `CSR_IRQ_STATUS` before writing W1C bits (as implemented in `HostBus::take_irq_status()` and `HostBus::init()`). Blind W1C writes are prohibited.

2. **FIFO Depth Parameterization Obligation (F2):**
   - `sbb07_host.sv` parameter `TX_FIFO_DEPTH` defaults to 1 for the standalone holding register.
   - When SBB-06 (split DMA FIFOs) is integrated into `proto_core`, downstream integrators must set `TX_FIFO_DEPTH = 4` to match the SBB-06 FIFO depth.

3. **Microcode DMA Trigger Constraint:**
   - `ucode_dma_sticky` is not in the formal model. It asserts `HOST_DREQ` regardless of FIFO space, so the host may start a word into a full FIFO whether or not a stream is already in progress.
   - Microcode must never trigger sticky DMA requests (`DMA_REQ_TRIG`) while `CSR_DMA_CTRL` selects TX flow control (`DMA_EN = 1`, `DMA_DIR = 0`). Microcode cannot check for the hazard itself: a half-assembled host word (`tx_word_open`) is invisible to it and not counted in `tx_fifo_full`. F2's overflow-freedom result relies on this rule (SBB-07 §2.5).
   - Planned: gate the sticky request with `tx_space` in the TX direction together with SBB-06 integration, before submission, which makes the guarantee unconditional and retires the rule.

4. **Scope of REQ-VER-TLA-01 & Next Steps:**
   - TLC verifies bounded instances (3 status bits; bursts up to 6 words; pipeline and FIFO depths match RTL).
   - REQ-VER-TLA-01 signoff will be finalized when SBB-06 lands, adding the RX FIFO model (`CMD_RX_FIFO` pop timing vs `rx_ready`, watermark thresholds, and RX DREQ staleness analysis).

