# SBB-07 Host Bus Protocol: TLA+ Formal Verification & Validation

> **Verification Milestone:** ARS `REQ-VER-TLA-01` (Host Bus Protocol Verification — IRQ, TX and RX paths)  
> **Target Module:** SBB-07 Host Bus Interface & DPU Bridge (`sbb07_host`, `sbb07_framer`, `sbb07_csr_bank`) with the SBB-06 FIFOs (`sbb06_fifo`, `sbb06_fifos`) in `proto_core`  
> **Toolchain:** TLA+ Tools (TLC 1.8.0 / 2026.09.25), OpenJDK 26, Icarus Verilog 13  
> **Verification Status:** Bounded model checking complete for IRQ, TX and RX (TLC main table 105 checks; stress sweeps 315 TX + 90 RX configurations; boundary sweeps 100 TX + 64 RX; 68/68 RTL replay matches). Hardware confirmation of the RX path is pending (see §6).

---

## 1. Executive Summary

Cycle-accurate TLA+ formal modeling of the **SBB-07 Host Bus Protocol** was established under [`formal/tla/`](../../formal/tla/), covering:
1. **Interrupt Signaling Path ([`SBB07Irq.tla`](../../formal/tla/SBB07Irq.tla)):** Edge detectors, `CSR_IRQ_STATUS` latching, write-1-to-clear (W1C), re-arming, and the registered `IRQ_LINE` pad (`uo_out[7]`).
2. **TX Flow Control Streaming ([`SBB07TxStream.tla`](../../formal/tla/SBB07TxStream.tla)):** Host driver with asynchronous beat timing, 2-FF input synchronizers, `CMD_TX_FIFO` nibble assembly, the SBB-06 TX FIFO (or the earlier holding register), serializer pop, the microcode `DMA_REQ_TRIG` request, and `HOST_DREQ` flow control (`uo_out[6]`).
3. **RX Flow Control Streaming ([`SBB07RxStream.tla`](../../formal/tla/SBB07RxStream.tla)):** Deserializer frames arriving at any clock edge (dropped when the FIFO is full), the SBB-06 RX FIFO with its first-word-fall-through head, the `CMD_RX_FIFO` read path (per-beat egress register, registered pop at beat 7), `HOST_DREQ` in the RX direction and the microcode `DMA_REQ_TRIG` request.

Model checking with TLC identified two race/timing vulnerabilities in the RTL baseline (prior to `c403138`) and one in the firmware driver (F1-F3), and three more when SBB-06 connected an RX FIFO (F4-F6), before any hardware run. All six were formally repaired and verified against the RTL; F1-F3 were also validated on the Tang Nano 20K FPGA hardware.

> [!NOTE]
> **Scope & Milestone Tracking:** This covers the interrupt, TX streaming and RX streaming obligations of ARS `REQ-VER-TLA-01` (IRQ edge preservation, exactly-once in-order delivery in both directions, `HOST_DREQ` flow control). TLC verifies bounded instances (3 status bits, bursts up to 6 TX words and 5 RX frames); FIFO depths and pipeline stages match the RTL. `REQ-VER-TLA-02` (transport protocol) is not started.

---

## 2. Findings & Architectural Resolutions

| Finding | Subsystem | Vulnerability Description | Root Cause | Resolution | Formal & Empirical Evidence |
|---|---|---|---|---|---|
| **F1** | SBB-07 CSR Bank | **Silent IRQ Event Loss on W1C Race:** If a new event fires between the host's `CSR_IRQ_STATUS` read snapshot and its W1C write-back, the write-back inadvertently clears the newly arrived event unseen. `IRQ_LINE` drops prematurely. | W1C cleared all asserted bits in `host_csr_wdata` indiscriminately. | Added `irq_since_read` register in `sbb07_csr_bank.sv` and `host_csr_rd_take` strobe from `sbb07_framer.sv`. W1C clears **only** events the host has actually read since they last fired. | TLC `NoSilentLoss` and `EventuallySeen` violated in G2 (5-state counterexample); holds in G3 across 29,440 states. Replay Test A matches. |
| **F2** | SBB-07 Framer & Host Bridge | **TX Buffer Overflow Under `HOST_DREQ` Pacing:** With the 1-word holding register, streaming overflowed unless $T_h + T_l \ge 7 + D$ ($D$ = host DREQ latency). A host checking DREQ after its last nibble sampled stale space before the holding register updated. | Buffer occupancy only registered upon final push strobe (`R+4`), lowering DREQ at `R+6`. | Added `tx_word_open` in `sbb07_framer.sv` and `tx_space` in `sbb07_host.sv`. DREQ treats a word as occupying space starting from its **first nibble** (`tx_occ_eff = tx_fifo_occ + tx_word_open`). `TX_FIFO_DEPTH` parameter, set to 4 with SBB-06. | TLC sweep across 100 configs confirms exact boundary; fix verified invariant across 315 configs ($T_h, T_l \in 1..3$, $D \in 0..4$, Depths 1 & 4). Replay Tests B & C match. |
| **F3** | Firmware Driver | **Unpaced TX FIFO Streaming:** `SpiHostBus::write_tx_fifo` in `firmware/host-bus/src/spi_shim.rs` polled only for SPI shim `!busy`, never verifying `HOST_DREQ`. | Missing flow control polling in driver. | Updated `write_tx_fifo` to pace on `!busy && dreq` (`wait_dreq`), and added explicit `enable_tx_flow_control()`. | `cargo test` (8/8 pass, 3 new tests). |
| **F4** | SBB-07 Framer (RX read path) | **Stale First Nibble of an RX Word:** Nibble 0 of the next word is registered at the fall of the previous word's last beat (or of the `CMD_RX_FIFO` header). If the RX FIFO is empty then and a frame lands before the host's next beat, the host reads a stale nibble 0 followed by nibbles 1-7 of the new frame. Any beat timing, any host latency. | The egress register was loaded only on strobe falls; the RX FIFO head can change after the last fall. Latent in the SBB-07 read path, reachable once SBB-06 connected an RX FIFO. | Nibble-0 refresh in `sbb07_framer.sv`: while the host is between words (`beat_cnt == 0`, strobe low in all three synchronizer stages) the framer re-registers nibble 0 of the FIFO head every cycle. | TLC `InOrderRx` violated without the refresh (beat 8+8, $D = 0$), holds with it. Replay Test D: 12/12 mismatch without the refresh, 12/12 match with it. `tb_proto_core` Test 7. |
| **F5** | SBB-07 Host Bridge (RX DREQ) | **RX Read Past the Last Word:** RX `HOST_DREQ` (`!rx_fifo_empty`) stayed high until the pop of the word being read took effect, so a host checking DREQ before nibble 0 of each word read an empty FIFO unless $T_h + T_l \ge 7 + D$, the same boundary as F2. | Mirror of F2: the word under read counted as available until its pop at beat 7 propagated to the DREQ register. | `rx_word_open` from the framer (word has a beat and its pop has not taken effect); `rx_avail = !rx_fifo_empty && !(rx_word_open && rx_fifo_occ <= 1)`, watermarks on `rx_occ_eff = rx_fifo_occ - rx_word_open`. | TLC `--sweep rxrule`: boundary exact over 64 configs. `--sweep rxfix`: holds for every host latency and depth at every beat with $T_h + T_l \ge 5$ (90 configs; slower beats are the §2.3 egress limit, not flow control). Replay Test E: 5 mismatches without the reservation, exactly where the rule predicts; 12/12 with it. |
| **F6** | SBB-07 Host Bridge (DMA trigger) | **Microcode DMA Request Ignores FIFO State:** The `DMA_REQ_TRIG` sticky request (`ucode_dma_sticky`) forced `HOST_DREQ` whatever the FIFO state, so the host could push into a full TX FIFO or read an empty RX FIFO. Documented as a microcode rule since `a22a496`. | Ungated OR into `host_dreq`. | Gated by the direction's availability: `host_dreq = (dma_en & (dma_dir ? rx_ready : tx_ready)) | (ucode_dma_sticky & (dma_dir ? rx_avail : tx_space))`. New SVA: `host_dreq && !dma_dir |-> tx_space`, `host_dreq && dma_dir |-> rx_avail`. | TLC `Sticky = "raw"` violates `NoOverflow` (TX, depths 1 and 4) and `InOrderRx`/`NoUnderflow` (RX); `Sticky = "gated"` holds in both. |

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
- **State Space:** Covers variable host timing ($T_h, T_l \ge 1$), host synchronizer latency ($D \in 0..4$), framer nibble assembly, FIFO push/pop (depth 4 = SBB-06, drop on full; depth 1 = the earlier holding register, overwrite on full), watermark thresholding and the `DMA_REQ_TRIG` request (`Sticky = "off" | "raw" | "gated"`).
- **Model Boundaries & Assumptions:**
  - The model abstracts CSR read/write beats between critical edges to variable cycle delays.
  - Payload skew is zero (absorbed by framer `strobe_rise_d`).
- **Checked Invariants & Properties:**
  - `NoOverflow`: No push lands on a full buffer while the host obeys `HOST_DREQ`.
  - `InOrder`: Every delivered word matches the sent ID in exact sequence without truncation or data corruption.
  - `AllDelivered`: Complete burst delivery under weak fairness of the serializer.

### 3.3 RX Flow Control Model (`SBB07RxStream.tla`)
- **State Space:** Deserializer pushes at any clock edge, including during an open read and into a full FIFO; RX FIFO contents as frame ids with a stale head when empty; the `CMD_RX_FIFO` egress register (which frame and nibble the pins carry), the registered pop at beat 7 and `rx_popped`; host timing ($T_h, T_l \ge 1$), host synchronizer latency ($D \in 0..4$), FIFO depth 1..4. Switches: `Reserve` (F5), `Refresh` (F4), `Sticky` (F6).
- **Model Boundaries & Assumptions:**
  - Watermark 00 is checked. Other watermarks make DREQ a subset of `rx_avail`, and since the model host may always wait, their safety follows; only liveness depends on the watermark (by design, wm 11 waits for a full FIFO).
  - The deserializer, pin capture (`RX_SRC_SEL`) and microcode `RX_FIFO_PUSH` share the FIFO write port and are covered by the abstract push.
  - The host sends the `CMD_RX_FIFO` header once per stream, then samples DREQ before nibble 0 of every word.
- **Checked Invariants & Properties:**
  - `InOrderRx`: Every word the host assembles is one whole frame, nibbles in order, and the words are the kept frames in arrival order (exactly-once, no corruption).
  - `NoUnderflow`: The framer never pops an empty FIFO while the host obeys `HOST_DREQ`.
  - `AllDelivered`: Every frame that was not dropped is eventually read.

---

## 4. Verification Evidence & Co-Simulation

### 4.1 TLC Model Checker Results
- `SBB07Irq`: G3 verifies `SameCycleNoLoss`, `LevelArmed`, `NoSilentLoss` (29,440 states), and `EventuallySeen`.
- `SBB07TxStream`:
  - `--sweep rule` (pre-fix RTL): Explored 100 timing configurations; confirmed overflow occurs if and only if $T_h + T_l < 7 + D$.
  - `--sweep fix` (F2): Explored 315 configurations across fast host beats ($1+1, 2+2, 3+3$), host latencies $D \le 4$, depths 1 & 4, and all watermark thresholds: **100% PASS** (zero overflows, zero out-of-order words).
  - Current RTL (depth 4, F2, gated `DMA_REQ_TRIG`, 6 words): all properties hold (10,871 states); ungated `DMA_REQ_TRIG` violates `NoOverflow` at depths 1 and 4.
- `SBB07RxStream`:
  - Current RTL (depth 4, 5 frames so one is dropped, beat 4+4, $D = 2$, gated `DMA_REQ_TRIG`): all properties hold (12,944 states); also at depth 1 and 2, and at depth 4 with beat 3+3 and $D = 4$.
  - Without the refresh: `InOrderRx` violated. Without the reservation: `InOrderRx` and `NoUnderflow` violated at $D = 2$, hold at $D = 0$. Ungated `DMA_REQ_TRIG`: `InOrderRx` and `NoUnderflow` violated.
  - `--sweep rxrule` (reservation off): read-past-end if and only if $T_h + T_l < 7 + D$ (64 configurations, exact).
  - `--sweep rxfix` (current RTL, $T_h, T_l \in 1..3$, $D \in 0..4$, depths 1 & 2): holds if and only if $T_h + T_l \ge 5$, independent of latency and depth (90 configurations, exact). The failing 4-cycle beats are the zero-margin egress timing that SBB-07 §2.3 already excludes with its 3+3 minimum.

### 4.2 RTL Replay Bench (`formal/tla/rtl_replay/`)
- A cycle-exact Verilog testbench (`tb_tla_replay.sv`) replaying TLC verdicts against `tt_um_proto_emu` via the physical Tiny Tapeout pins:
  - **Test A:** W1C race (second event kept, line stays high) $\to$ **MATCH**.
  - **Test A2:** W1C of seen event (cleared normally) $\to$ **MATCH**.
  - **Test B:** DREQ-paced stream of depth + 1 words into a halted core across 24 beat shapes and latencies $\to$ **MATCH** (zero overflows).
  - **Test C:** 6-word stream with core draining periodically $\to$ **MATCH** (6/6 in-order).
  - **Test D:** One open `CMD_RX_FIFO` read of 3 words while frames trickle in (FIFO empty between words), 12 beat/latency shapes $\to$ **MATCH** (3 intact words, in order).
  - **Test E:** 2 frames queued, host asks for 4 words, 12 shapes $\to$ **MATCH** (reads exactly 2).
  - **Result:** **68/68 checks match TLC predictions** (the `c403138` tree: 44/44, it has no RX FIFO).
  - **Negative controls:** with the F4 refresh removed, Test D mismatches 12/12; with the F5 reservation removed, Tests D and E mismatch in exactly the 5 configurations where $T_h + T_l < 7 + D$.

---

## 5. Physical Signoff & Hardware Validation

1. **ASIC Implementation (Fourth TT Harden, SBB-06, F4-F6):**
   - Timing closure at 50 MHz: $+5.15\text{ ns}$ typ setup slack, $+4.25\text{ ns}$ slow setup slack (0 violations), hold met at every corner.
   - 0 DRC errors, 0 LVS discrepancies, 0 antenna violations, Tiny Tapeout precheck passed, gate-level test 2/2.
   - Standard cells: 12,806 (21.9% density); 1,189 flip-flops. Details in [`TT_HARDENING.md`](TT_HARDENING.md) §6.
2. **ASIC Implementation (Third TT Harden, F1/F2):**
   - Timing closure at 50 MHz: $+5.11\text{ ns}$ typ setup slack, $+4.00\text{ ns}$ slow setup slack (0 violations).
   - 0 DRC errors, 0 LVS discrepancies, 0 antenna violations, 9/9 Tiny Tapeout prechecks passed.
   - Standard cells: 11,007 (18.1% density); 939 flip-flops.
3. **FPGA Hardware Execution (Tang Nano 20K, F1-F3):**
   - Synthesized and placed with Yosys and nextpnr-himbaechel ($F_{\max} = 105.61\text{ MHz}$; earlier builds ranged from 93.8 to 138.6 MHz, and 105.61 MHz provides ~3.9× margin over the 27 MHz clock).
   - Programmed to FPGA SRAM via `mux_program.py`.
   - Verified with live hardware UART demo paced by `HOST_DREQ`: **100% byte-for-byte wire match (328/328 bytes)** captured by Rusty Probe Lite at 115200 baud with `CSR_CORE_STATUS == 0x00`.
   - The SBB-06 build (F4-F6) has not been run on hardware yet. `scripts/demo_uart_rx_hardware.py` (loopback jumper Pin 25 -> Pin 26, or a USB-UART on Pin 26) exercises the RX path through the new SPI shim command `0x05`; the same sequence passes on `fpga_top` in simulation (`sim/regress/tb_fpga_uart_loopback.sv`).

---

## 6. Limits and Obligations

As documented in the authoritative formal specification [`formal/tla/README.md`](../../formal/tla/README.md) and [`SBB-07.md`](../architecture/SBB-07.md) §2.3 / §2.5 / §2.6, integration and software work must adhere to the following contracts:

1. **Host Firmware W1C Read-Before-Clear Contract (F1):**
   - Because `sbb07_csr_bank.sv` maintains `irq_since_read` to prevent silent event loss, issuing a write-1-to-clear to `CSR_IRQ_STATUS` without first reading it will **not** clear unread events.
   - All host driver routines must read `CSR_IRQ_STATUS` before writing W1C bits (as implemented in `HostBus::take_irq_status()` and `HostBus::init()`). Blind W1C writes are prohibited.

2. **Host DREQ Rule, Both Directions (F2, F5):**
   - Sample `HOST_DREQ` before nibble 0 of every 32-bit word and do not start the word while it is low; no check is needed between the nibbles of a word. `CSR_DMA_CTRL.DMA_DIR` selects which FIFO DREQ reports (0 = TX space, 1 = RX data).
   - This is safe for any host DREQ latency at every beat of at least the SBB-07 §2.3 minimum (3+3).

3. **Microcode TX Consumption (SBB-06):**
   - `SHIFT_LOAD` loads the TX FIFO head but does not pop it; microcode consumes a word with `SHIFT_LOAD | TX_FIFO_POP` in one instruction (load-then-pop, SBB-01 §2, SBB-08). A load from the CRC source must not pop.
   - `scripts/demo_uart_hardware.py` (PC 2) and `tb_proto_core` Test 3 are updated; microcode written for the holding register (for example `compiler/proto-asm/examples/uart_tx.pasm`) must add `TX_FIFO_POP`, or it will retransmit the first word forever.

4. **Microcode DMA Trigger (F6):**
   - Retired as a constraint: `DMA_REQ_TRIG` is gated in hardware and may be used in either direction.

5. **Scope of REQ-VER-TLA-01 & Next Steps:**
   - TLC verifies bounded instances (3 status bits; up to 6 TX words and 5 RX frames; pipeline and FIFO depths match RTL).
   - Hardware confirmation of RX on the Tang Nano 20K: run `scripts/demo_uart_rx_hardware.py` (SPI shim command `0x05`; `HostBus::read_rx_fifo` / `EmulatorDriver.read_rx_word`).
   - `sbb06_fifo` carries `FORMAL_SBB06` assertions (occupancy bound, pointer consistency) for the SymbiYosys work in REQ-VER-SVA-02.
   - `REQ-VER-TLA-02` (transport protocol) is not started.
