# Architecture Review Findings & Remediation Plan

> **Document Status:** Architectural Remediation Action Plan & Verification Checklist  
> **Source:** Expert Hardware Review of Baseline Specification (ARS, ADD, STRETCH_GOALS, SBB-01..09)  
> **Target Shuttle:** March 2027 Tiny Tapeout IHP CMOS5L (Submission: January 18, 2027)  

---

## 1. Executive Summary & Review Verdict

The architecture baseline has a solid conceptual foundation: a horizontal microcoded execution engine with parameterized physical primitives ("engine-lets") and a companion RP2040 DPU control plane. However, the review correctly identified critical engineering inconsistencies, protocol errors, ISA operand deficiencies, unrealistic area estimates, and unachievable verification claims that must be resolved prior to publication.

This document tags every finding with affected Solution Building Blocks (SBBs) and Requirement IDs, and provides the concrete engineering fixes to be propagated across the document set.

---

## 2. Priority Findings & Remediation Matrix

| Finding ID | Severity | Affected SBBs | Affected Requirements | Core Remediation Action |
|---|---|---|---|---|
| **REV-01** | **Critical** | `SBB-06`, `ADD`, `ARS` | `REQ-FR-ISA-03`, `REQ-INT-MEM-01`, `P5` | Replace 1024×8 SRAM with Tiny Tapeout's **256×64 single-port macro** (4×1 tiles). Define bootloader protocol via `ui_in` while in reset. Fix DFF cell count comparison. |
| **REV-02** | **Critical** | `SBB-03`, `SBB-09`, `ADD`, `ARS` | `REQ-FR-SEQ-01`, `REQ-FR-SEQ-02`, `REQ-FR-FIFO-03` | Explicitly specify a **1-cycle branch delay slot** for synchronous SRAM reads. Move branch target address generation from SBB-06 to SBB-03. |
| **REV-03** | **Critical** | `SBB-08`, `SBB-03`, `SBB-05`, `SBB-07`, `SBB-09` | `REQ-FR-ISA-01..02`, `REQ-FR-BRG-02`, `REQ-STR-CANFD-02` | **Reallocate 64-bit microcode word**: Move static config to CSRs; add **8-bit Immediate** (`IMM[7:0]`) and 2-bit destination selector. Expand CSR bank to 32 registers with enumerated register map. |
| **REV-04** | **Major** | `SBB-01`, `SBB-02`, `ARS`, `Oracles` | `REQ-FR-LC-01..03`, `REQ-STR-USB-02..03`, `REQ-PROT-CAN-01` | Fix protocol facts: USB CRC-16 polynomial is `0x8005`; USB bit-stuffing is 6 consecutive 1s; CAN uses NRZ (not NRZI); Manchester polarity configurable. Replace fixed CRC taps with **programmable 32-bit polynomial CSR**. |
| **REV-05** | **Major** | `SBB-05`, `SBB-09`, `ARS`, `STRETCH` | `REQ-NFR-PERF-01`, `REQ-STR-USB-01`, `REQ-STR-SPE-01` | Stop hardcoding 50 MHz / 20 ns everywhere. Support protocol-specific clocks (48 MHz USB, 40/60 MHz 10BASE-T). Add **Fractional-N / Phase Accumulator baud generator** to SBB-05. |
| **REV-06** | **Major** | `SBB-04`, `SBB-07`, `STRETCH`, `ADD` | `REQ-STR-RMII-01..03`, `REQ-INT-PIN-01..03` | Drop RMII tap (exceeds 8 pins, async CDC hazard). Define concrete **byte-serial host bus protocol** on `ui_in`/`uo_out` (strobe, cmd/data). Clarify RP2040 PIO handles DREQ and parallel bus timing. |
| **REV-07** | **Major** | `SBB-06`, `SBB-03`, `ADD` | `REQ-FR-FIFO-01`, `REQ-PROT-UART-01` | Split SBB-06 into separate **TX FIFO (2×32)** and **RX FIFO (2×32)**. Add RX shifter input mux bit in ISA/CSR. Add worked full-duplex UART microcode example. |
| **REV-08** | **Medium** | `SBB-01..07`, `ADD`, `ARS` | `REQ-NFR-AREA-01..03` | Replace fictional cell numbers with realistic gate-level estimates (~200–300 cells per block; ~4k–6k total cells). Acknowledge vast routing/logic headroom. |
| **REV-09** | **Medium** | Verification, `ARS`, `ADD` | `REQ-VER-TLA-01..03`, `REQ-VER-SVA-01..02` | Drop bogus "SymbiYosys metastability check". Change external DMA response from `assert` to `assume`. De-emphasize unlinked TLA+; focus on Rust golden model vs Verilator + targeted SVA proofs. |
| **REV-10** | **Medium** | Positioning & Scope, all docs | `DRV-01`, `REQ-FR-DSL-01`, Scope | Scope down to explicit MVP (Baseline $\rightarrow$ USB-LS/10BASE-T $\rightarrow$ 20ns Glitcher). Soften compiler analogies. Add PIO/PRU cycle/instruction count comparison. Convert all links to relative markdown links. |

---

## 3. Detailed Technical Remediation Specifications

### 3.1 REV-01: 256×64 SRAM Macro & Single-Cycle Microcode Fetch
* **The Problem:** The current docs cite `RM_IHPSG13_1P_1024x8_c2_bm_bist` (8-bit wide). Fetching a 64-bit microcode word requires 8 sequential clock cycles, violating single-cycle execution (`P5`, `REQ-FR-ISA-03`).
* **The Solution:**
  1. Specify the Tiny Tapeout IHP **`256x64` single-port SRAM macro** occupying a **4×1 tile footprint** (or `512x64` in 4×2 tiles).
  2. Yields **256 full 64-bit instructions** fetched in a single clock cycle ($T_{\text{clk}}$).
  3. **Bootloader Protocol:** When the ASIC is held in reset (`rst_n = 0`), `ui_in` enters a byte-wide bootload mode. An external controller (Pico) shifts address and 64-bit instruction data into the SRAM macro before deasserting reset.
  4. **Cell Count Correction:** Correct the text in ADD §4.1: A 64×64 register file in standard-cell DFFs consumes $\approx 4\text{k}$ DFFs plus mux logic ($\approx 8\text{k} - 9\text{k}$ standard cells), not 28k.

### 3.2 REV-02: Synchronous SRAM Read Latency & 1-Cycle Branch Delay Slot
* **The Problem:** Synchronous SRAM exhibits a 1-cycle read latency: PC presented at clock edge $n$ produces microcode at edge $n+1$. A conditional branch decided during cycle $n$ cannot alter the fetch address until cycle $n+2$.
* **The Solution:**
  1. Formally document a **1-cycle branch delay slot** in `SBB-03` and `SBB-08`. The instruction immediately following any branch or jump always executes.
  2. The `SBB-09` compiler optimizer fills this delay slot with useful, non-dependent operations or a single NOP.
  3. Relocate "prefetch address generation" from `SBB-06` (FIFO) to `SBB-03` (Sequencer), where it belongs.

### 3.3 REV-03: 64-Bit Microcode Word Refactoring & Operands
* **The Problem:** The 64-bit word lacks an immediate operand field (cannot pass loop counts, timer reloads, or absolute addresses), only covers 4 of 8 `uio` pins, and wastes bits on static configuration.
* **The Solution:**
  1. **Move Static Configuration to CSRs:**
     - `GLITCH_FILTER_LEN` (2 bits), `SYNC_DEPTH` (1 bit) $\rightarrow$ `CSR_IO_CONFIG`
     - `WATERMARK_SEL` (2 bits) $\rightarrow$ `CSR_FIFO_CONFIG`
     - `IRQ_MASK` (3 bits) $\rightarrow$ `CSR_IRQ_CONFIG`
     - `STUFF_MODE` (2 bits), `LINE_CODING_MODE` (2 bits) $\rightarrow$ `CSR_LINE_CONFIG`
     - `REG_ADDR` (3 bits) $\rightarrow$ accessed via dedicated CSR strobe.
     *(Total bits freed: $2 + 1 + 2 + 3 + 2 + 2 + 3 = 15\text{ bits}$)*
  2. **Introduce Immediate Field & 8-Pin Controls:**
     - `IMM` [8 bits]: Carries 8-bit literal operand.
     - `IMM_DEST` [2 bits]: Directs immediate value: `00` = Loop Counter, `01` = Timer Reload, `10` = PC Page/Absolute, `11` = CSR Write.
     - Expand `PIN_OUT_VAL` to 8 bits and `PIN_OE_EN` to 8 bits (or a 4-bit pin mask + 1-bit value + 1-bit OE toggle), ensuring all 8 `uio` pins are controllable.
  3. **Enumerate 32-Register CSR Map in SBB-07:**
     - `0x00`: `CSR_CORE_CTRL` (Reset, Run, Single-Step)
     - `0x01`: `CSR_TIMER0_RELOAD_LO` / `0x02`: `CSR_TIMER0_RELOAD_HI`
     - `0x03`: `CSR_TIMER1_RELOAD_LO` / `0x04`: `CSR_TIMER1_RELOAD_HI`
     - `0x05`: `CSR_PRESCALER_DIV`
     - `0x06`: `CSR_FRACTIONAL_BAUD_ACC` (Fractional-N phase accumulator)
     - `0x07`: `CSR_CRC_POLY` (32-bit programmable polynomial)
     - `0x08`: `CSR_CRC_CONFIG` (Width, reflect-in, reflect-out, init seed)
     - `0x09`: `CSR_STUFFER_CONFIG` (Run-length threshold 1–8, invert polarity)
     - `0x0A`: `CSR_IO_CROSSBAR_MAP` (8-pin source/sink routing)
     - `0x0B`: `CSR_IO_GLITCH_SYNC` (Filter lengths and synchronizer stages)
     - `0x0C`: `CSR_FIFO_WATERMARK` (TX/RX watermark thresholds)
     - `0x0D`: `CSR_IRQ_MASK` & `0x0E`: `CSR_IRQ_STATUS`

### 3.4 REV-04: Protocol Inaccuracies & Programmable Hardware Primitives
* **The Problem:** 
  - USB CRC-16 polynomial stated as CCITT (`0x1021`) instead of `0x8005` ($x^{16}+x^{15}+x^2+1$).
  - USB bit-stuffing is 6 consecutive 1s (insert a 0), not 5.
  - CAN is NRZ with bit-stuffing, not NRZI.
  - Fixed 3-slot `CRC_POLY_SEL` cannot cover CAN CRC-15 or CAN-FD CRC-17/21.
* **The Solution:**
  1. Correct polynomial and stuffing constants across `ARS.md`, `ADD.md`, `SBB-01.md`, and `SBB-02.md`.
  2. **Programmable 32-Bit CRC Engine:** In `SBB-01`, replace fixed LFSR multiplexers with a **parameterized 32-bit Galois LFSR** configured via CSRs (`CSR_CRC_POLY`, `CSR_CRC_CONFIG`). Supports arbitrary polynomials (CRC-5, CRC-8, CRC-15 CAN, CRC-16 USB, CRC-17/21 CAN-FD, CRC-32 Ethernet, or custom proprietary CRCs) without redesigning silicon.
  3. **Parameterizable Bit-Stuffer:** In `SBB-02`, replace hard-coded "USB/CAN modes" with a configurable 4-bit run-length register ($N = 1\dots 15$) and polarity bit.

### 3.5 REV-05: Clocking, Jitter & Fractional-N Baud Generation
* **The Problem:** Hardcoding 50 MHz / 20 ns everywhere breaks USB 12 Mbit/s ($4.1667\text{ cycles}$), 10BASE-T 50 ns ($2.5\text{ cycles}$), and 10BASE-T1S DME ($25\text{ MHz}$ remote clock sampling).
* **The Solution:**
  1. Decouple clock frequency into a compiler parameter.
  2. Explicitly recommend target clock inputs:
     - **48.0 MHz:** For USB Full-Speed (exact 4.0 cycles per bit) and USB Low-Speed (exact 32 cycles per bit).
     - **40.0 MHz or 60.0 MHz:** For 10BASE-T Ethernet (exact 2 or 3 cycles per 50 ns Manchester half-bit).
     - **50.0 MHz:** For CAN-FD (10 cycles data / 100 cycles arb) and general high-speed UART/SPI.
  3. **Fractional-N Accumulator in SBB-05:** Add an 8-bit phase accumulator down-counter:
     $$\text{Baud Strobe asserted when } \text{accum} \ge \text{reload}$$
     Enables arbitrary standard baud rates from any system clock with strictly bounded $\pm 1$ cycle jitter.

### 3.6 REV-06: Host Bus Protocol & Pin Budget
* **The Problem:** RMII tap requires 14 pins (exceeding 8 `uio` pins). Host interface on `ui_in`/`uo_out` lacks a concrete bus protocol. RP2040 DMA cannot pace on raw external GPIO without PIO.
* **The Solution:**
  1. **Drop RMII tap:** Remove the 2-port hardware-in-the-middle tap. Support only single-port passive RMII packet capture with `REF_CLK` routed to ASIC `clk`.
  2. **Formal Host Bus Interface (SBB-07):**
     - `ui_in[7]`: `HOST_STROBE` (Active-high transaction valid)
     - `ui_in[6]`: `HOST_CMD_DATA_N` (1 = CSR Address/Command, 0 = Data Byte)
     - `ui_in[5:0]`: `HOST_PAYLOAD[5:0]` (Transfers payload in 2-beat nibble/byte bursts)
     - `uo_out[6:0]`: `ASIC_DATA_OUT[6:0]` (Telemetry & RX payload)
     - `uo_out[7]`: `IRQ_LINE` (Edge interrupt)
  3. **Acknowledge RP2040 PIO:** Explicitly state that RP2040 uses a PIO state machine to drive the host bus protocol and provide the hardware DREQ pace signals to the DMA controller.

### 3.7 REV-07: Full-Duplex Architecture & Split FIFOs
* **The Problem:** A single 4×32 FIFO and single sequencer cannot cleanly execute independent full-duplex UART or concurrent TX/RX without complex microcode interleaving.
* **The Solution:**
  1. Split `SBB-06` into a **2×32 TX FIFO** and a **2×32 RX FIFO**.
  2. Provide independent status flags: `TX_FIFO_FULL`, `TX_FIFO_EMPTY`, `RX_FIFO_FULL`, `RX_FIFO_EMPTY`.
  3. Add an explicit `RX_INPUT_SEL` field in `CSR_IO_CROSSBAR_MAP` routing either raw synchronized pin data or line-decoder (NRZI/Manchester) output into the `SBB-01` shift register.
  4. Include a fully worked microcode example of full-duplex UART in `SBB-08`.

### 3.8 REV-08: Realistic Standard-Cell Area Estimates
* **The Problem:** The current sub-block cell estimates are exaggerated (e.g., 1,800 cells for a 32-bit shifter, 600 cells for NRZI).
* **The Solution:**
  Update the gate estimates to reflect real synthesis numbers:
  - 32-bit Logarithmic Barrel Shifter: $\approx 250$ cells
  - Dynamic Bit Reversal Matrix: $\approx 100$ cells
  - 32-Bit Programmable CRC LFSR: $\approx 350$ cells
  - NRZI Encoder/Decoder: $\approx 25$ cells
  - Manchester Phase Decoder: $\approx 120$ cells
  - Programmable Run-Length Stuffer: $\approx 150$ cells
  - Sequencer PC & Branch Evaluator: $\approx 500$ cells
  - Dual 2×32 Register FIFO: $\approx 900$ cells
  - SBB-04 I/O Synchronizers & Filters: $\approx 400$ cells
  - SBB-05 Timers & Fractional Accumulator: $\approx 350$ cells
  - SBB-07 DPU Bridge & CSRs: $\approx 600$ cells
  - **Total Active Core Logic:** $\approx \mathbf{3,750\text{ standard cells}}$.
  - **Implication:** The design easily fits within the 24-tile budget alongside the 4-tile SRAM macro, with immense margin ($\approx 70\%$ routing relief) guaranteeing clean OpenLane timing closure.

### 3.9 REV-09: Grounded Formal Verification & RTL Tooling
* **The Problem:** Claims like "SymbiYosys metastability check" are physically meaningless. External DMA responses must be assumptions, not assertions. TLA+ is unlinked to RTL.
* **The Solution:**
  1. Remove metastability checks from SymbiYosys scope; classify metastability as a static MTBF and CDC-lint metric.
  2. Change external MCU DMA handshake SVA:
     ```systemverilog
     // On ASIC side, host response is an ASSUME, not an ASSERT:
     assume property (@(posedge clk) dma_req |-> ##[1:16] dma_ack);
     ```
  3. Re-focus the verification strategy:
     - **Rust Cycle-Accurate Model:** Golden reference simulator cross-checked against gate-level Verilator in CI.
     - **Targeted SymbiYosys Formal Proofs:** Focused strictly where formal excels:
       - Run-length stuffing counter bounds.
       - FIFO read/write pointer invariants and no-overrun proofs.
       - I/O Output Enable (`OE`) mutual exclusion (no internal bus contention).
       - Timer reload terminal count safety.

### 3.10 REV-10: Scope, MVP & Comparison against PIO / PRU
* **The Problem:** Scope is currently 3–4× larger than realistic for a January 18 tapeout.
* **The Solution:**
  1. **Define Explicit Milestone MVP:**
     - *Phase 1 (Core MVP):* Baseline UART, SPI, I2C end-to-end (DSL $\rightarrow$ Microcode $\rightarrow$ Verilator $\rightarrow$ FPGA + Pico demo).
     - *Phase 2 (Official Stretch):* USB Low-Speed (1.5 Mbps) and 10BASE-T Ethernet.
     - *Phase 3 (Novel Stretch):* 20 ns Cycle-Exact Hardware Glitcher / Fault Injector.
     - *Phase 4 (Post-MVP / Research):* CAN-FD, USB-FS. (RMII tap and 10BASE-T1S dropped).
  2. **Add Concrete Architecture Comparison Matrix (vs. RP2040 PIO & TI PRU):**
     Include exact instruction count and cycle budget comparisons per bit for UART, SPI, and USB.
  3. **Relative Links:** Convert all `file:///Users/jvindahl/...` links to relative markdown links (`[ADD.md](ADD.md)`).
