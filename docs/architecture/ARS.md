# Architecture Requirements Specification (ARS)
# Open-Source Reconfigurable Protocol Emulator ASIC

> **Document Identifier:** `ARS-2027-PROTO-EMU`  
> **Version:** 2.6 (as-built record added in [section 12](#12-as-built-record-2026-12-23); requirement text and limits unchanged from 2.5)  
> **Target Process Node:** IHP 130nm CMOS5L (via Tiny Tapeout Shuttle)  
> **Submitted Layout:** 4×4 tiles (`854.40 × 710.64 µm` = `0.607 mm²` die area), within the 6×4 budget these requirements were written for  
> **On-Chip Memory:** Tiny Tapeout 256×64 Single-Port SRAM Macro (4×1 Tile Footprint)  
> **Companion Processing Unit:** RP2040 / RP2350 Microcontroller (Embassy Async Rust DPU with PIO-Assisted DMA)  
> **Companion Specification:** [Architecture Definition Document (ADD)](ADD.md)  
> **Primary References:** [STRETCH_GOALS.md](../project/STRETCH_GOALS.md), [docs/reviews/REVIEW-3.md](../reviews/REVIEW-3.md), [SBB-01.md](SBB-01.md)–[SBB-09.md](SBB-09.md)  
> **Submission Deadline:** January 18, 2027 | **Fabrication Shuttle:** March 2027 Tiny Tapeout CMOS5L  

---

## 1. Document Control & Executive Summary

### 1.1 Executive Summary
This Architecture Requirements Specification (ARS) establishes the formal functional, non-functional, physical, protocol, and verification requirements for the **Open-Source Reconfigurable Protocol Emulator ASIC**, designed in response to the Jane Street Protocol Emulator ASIC Competition.

Traditional embedded systems execute serial communication protocols using either fixed-function silicon peripherals (which lack flexibility for novel or custom protocols) or software bit-banging on microcontrollers (which suffer from CPU starvation, jitter, and low throughput). This project designs an ultra-compact, microcoded protocol emulator execution engine fabricated on the **IHP 130nm CMOS5L** open-source process via **Tiny Tapeout**. 

The ASIC employs a **Data Processing Unit (DPU) co-design pattern**: high-frequency, cycle-accurate physical layer transformations, line coding, and serialization are executed entirely in ASIC hardware engine-lets (Solution Building Blocks [SBB-01](SBB-01.md) through [SBB-06](SBB-06.md)), while high-level framing, session states, and packet buffers are orchestrated asynchronously by an on-board RP2040/RP2350 microcontroller executing Embassy async Rust via PIO-assisted DMA over the Tiny Tapeout pad frame ([SBB-07](SBB-07.md)).

In accordance with [docs/reviews/REVIEW-3.md](../reviews/REVIEW-3.md) and [ROADMAP.md](../project/ROADMAP.md), the architecture establishes a **disciplined four-phase delivery roadmap**:
1. **Phase 1 (Core MVP):** Baseline UART, SPI, and I2C end-to-end (DSL $\rightarrow$ Microcode $\rightarrow$ Verilator $\rightarrow$ FPGA + Pico demo).
2. **Phase 2 (Official Stretch):** USB Low-Speed (1.5 Mbit/s @ 48 MHz) and 10BASE-T Ethernet (10 Mbit/s @ 40/60 MHz).
3. **Phase 3 (Novel Capability):** 20 ns Cycle-Exact Hardware Glitcher / Fault Injector and HFT Binary Stream Filter.
4. **Phase 4 (Extended / Research):** USB 2.0 Full-Speed (12 Mbit/s @ 48 MHz) and CAN-FD (5.0 Mbit/s @ 50 MHz). *(Pruned RMII and 10BASE-T1S SPE due to pin limits and CDC risks).*

```
+-----------------------------------------------------------------------------------------+
|                                    DPU CO-DESIGN SYSTEM                                 |
|                                                                                         |
|  +-------------------------------------+      Tiny Tapeout Pad Ring (24 Pins)           |
|  |  Host DPU: RP2040 / RP2350          |                                                |
|  |  Dual ARM Cortex-M0+/M33            |      ui_in[7:0]  (Host Ingress Stream)         |
|  |  Embassy Async Rust Runtime         | ===> ui_in[7]: HOST_STROBE                     |
|  |  Zero-Copy Packet Ring Buffers      |      ui_in[6]: HOST_CMD_DATA_N (1=Cmd, 0=Data) |
|  |  Session & Transport Logic          |      ui_in[5:0]: HOST_PAYLOAD[5:0]             |
|  +-------------------------------------+                                                |
|                    ^                   |      uo_out[7:0] (Host Egress & Flow Control)  |
|                    | PIO DMA Stream    | <=== uo_out[7]: IRQ_LINE (Interrupt Strobe)    |
|                    v                   |      uo_out[6]: HOST_DREQ (Dedicated DREQ)     |
|  +-------------------------------------+      uo_out[5:0]: ASIC_DATA_OUT[5:0]           |
|  |  Data-Plane ASIC: IHP 130nm CMOS5L (4x4 Tile Grid, 17,984 Placed Standard Cells)     |
|  |                                                                                      |
|  |  [SBB-07] Host Bus Bridge & 128-CSR <---> [SBB-06] Split TX/RX FIFOs (4x32 each)     |
|  |  [SBB-05] Dual Timers & Frac-N Baud <---> [SBB-03] Sequencer & Delay Slot Engine     |
|  |  [SBB-01] Dual Shifter & Galois CRC <---> [SBB-02] Line Coder & Run Stuffer          |
|  |  [SBB-04] Crossbar Matrix & Filter  <---> 256x64 Single-Port SRAM Macro (4x1)        |
|  +--------------------------------------------------------------------------------------+
|                                       ||                                                |
|                                       || uio[7:0] (External Bidirectional PHY)          |
|                                       \/                                                |
|                    +----------------------------------------+                           |
|                    | Physical Busses & Target Devices:      |                           |
|                    | UART, SPI, I2C, CAN Bus, USB, 10BASE-T |                           |
|                    +----------------------------------------+                           |
+-----------------------------------------------------------------------------------------+
```

### 1.2 Document Conventions & Requirement Taxonomy
Each requirement in this specification is assigned a unique identifier:
`REQ-[CATEGORY]-[SUBCATEGORY]-[ID]`

* **`REQ-FR-...`**: Functional Requirements (Datapath, Control, Timing, I/O, ISA, Toolchain)
* **`REQ-NFR-...`**: Non-Functional Requirements (Performance, Area, Frequency, Power, Ergonomics)
* **`REQ-PROT-...`**: Protocol Baseline & Candidate Requirements (UART, SPI, I2C, CAN, SWD/JTAG)
* **`REQ-STR-...`**: High-Performance Stretch Target Requirements (USB, 10BASE-T, Glitcher, HFT, CAN-FD)
* **`REQ-INT-...`**: Interface & Integration Requirements (Harness Pinout, DMA, Register Map, SRAM)
* **`REQ-VER-...`**: Verification & Validation Requirements (Rust Simulator, Verilator, Targeted SVA, TLA+ Protocols, STA)

Requirement priority levels follow RFC 2119 keywords:
- **MUST / SHALL**: Mandatory for tapeout qualification.
- **SHOULD**: High-priority architectural goal, mandatory for stretch compliance.
- **MAY**: Optional capability evaluated against area/congestion trade-offs.

---

## 2. Business & Competition Drivers

| Driver ID | Statement | Architectural Implication |
|---|---|---|
| **DRV-01** | **Universal Programmable Primitives** | The ASIC must provide general-purpose, parameterizable hardware primitives capable of emulating entirely unforeseen protocols post-fabrication via microcode and CSR configuration. |
| **DRV-02** | **Extreme Silicon Area Efficiency** | Hard silicon boundary of 24 Tiny Tapeout tiles. Active logic must remain under ~5,000 standard cells to provide $\ge 70\%$ routing relief margin alongside the 4×1 tile SRAM macro. |
| **DRV-03** | **Grounded Verification Rigor** | Competition emphasizes mathematical correctness. A cycle-accurate Rust reference simulator, gate-level Verilator co-simulation, and targeted SymbiYosys SVA proofs must prove correctness prior to tapeout. |
| **DRV-04** | **Modern Tooling & Ergonomics** | High-level declarative protocol modeling as a typed OCaml specification (embedded DSL, `compiler/proto-dsl`), compiled with the Rust microcode toolchain (`compiler/proto-asm`) to ASIC microcode, RP2040 PIO programs and Embassy firmware from one source, with source-located diagnostics in both stages. |
| **DRV-05** | **100% Open-Source Reproducibility** | All RTL, compiler toolchains, formal models, testbenches, and documentation must be permissively licensed (Apache 2.0 / MIT). |

---

## 3. Architecture Principles & Tenets

1. **P1: Programmable Hardware Primitives:** Complex physical-layer transformations (multi-bit shifts, dynamic bit reversal, Galois LFSR CRC, NRZI/Manchester modulation, and run-length stuffing) MUST be handled by dedicated hardware engine-lets rather than microcode spin-loops.
2. **P2: Decoupled Control Storage via 256×64 Single-Port SRAM:** Microcode instruction memory MUST NOT be synthesized using flip-flops. The ASIC SHALL incorporate a **256×64 single-port SRAM macro** (4×1 tiles), providing 256 full 64-bit microcode instructions fetched in a single clock cycle.
3. **P3: DPU Co-Design Partitioning:** Real-time physical bit timing and line coding MUST execute in the ASIC data-plane (or, for protocols needing no hardware CRC, line coding, or bit-stuffing, optionally on an RP2040/RP2350 PIO protocol lane presenting the identical Layer-1 stream); upper-layer packetization, session handling, and transport state machines MUST execute in the companion MCU control-plane.
4. **P4: 1-Cycle Branch Delay Slot Execution:** Synchronous SRAM read latency SHALL be managed honestly through a 1-cycle branch delay slot, scheduled productively by the compiler.
5. **P5: Zero-Jitter Cycle Determinism:** Instruction execution, branch evaluation, and timer countdowns MUST be strictly cycle-deterministic. The architecture SHALL NOT contain speculative execution, caches, or unpredictable pipeline stalls.

---

## 4. System & Physical Constraints

The 6×4 allocation and October 25 signoff figures in this section and section 6 are the planning baseline. [Section 12](#12-as-built-record-2026-12-23) compares them with the submitted 4×4 layout.

```
+-------------------------------------------------------------------------------+
|                      TINY TAPEOUT 6x4 TILE GRID ALLOCATION                    |
|                                                                               |
|  +------------------------+------------------------+-----------------------+  |
|  | SBB-01: Shift & CRC    | SBB-02: Line Coding    | SBB-03: Sequencer     |  |
|  | (2 Tiles / 2,265 synth)| (1 Tile / ~300 cells)  | (2 Tiles / 735 synth) |  |
|  +------------------------+------------------------+-----------------------+  |
|  | SBB-04: I/O Matrix     | SBB-05: Timing Engine  | SBB-06: Split FIFOs   |  |
|  | (1 Tile / ~450 cells)  | (2 Tiles / 1,127 synth)| (2 Tiles / ~900 cells)|  |
|  +------------------------+------------------------+-----------------------+  |
|  | SBB-07: Host Bridge    | Tiny Tapeout IHP       | Global Routing Margins|  |
|  | (2 Tiles / ~680 cells) | 256x64 SRAM Macro      | & Clock Tree Buffers  |  |
|  |                        | (4x1 Tile Footprint)   | (8 Tiles / Margins)   |  |
|  +------------------------+------------------------+-----------------------+  |
+-------------------------------------------------------------------------------+
```

### 4.1 Physical Silicon Constraints
| Constraint ID | Parameter | Specification | Verification / Enforcement |
|---|---|---|---|
| **CST-PHY-01** | **Process Node** | IHP 130nm BiCMOS/CMOS5L (SG13G2 open PDK) | DRC/LVS via KLayout & Magic |
| **CST-PHY-02** | **Tile Budget** | 6 columns × 4 rows = 24 Tiny Tapeout tiles (`1289.28 × 710.64 µm` = `0.916 mm²` die area; 75% of the confirmed `8×4` cap) | Tiny Tapeout pad frame template |
| **CST-PHY-03** | **Standard Cell Limit** | Pre-PnR generic logic budget $\le 10,000$ cells; final post-PnR Eleventh Harden (`F7`) placed **18,029 standard cells** (incl. 3,701 timing buffers, 2,164 hold buffers, 406 antenna cells) and **1,580 DFFs** at **37.29% utilization** (below the 45% ceiling) | LibreLane / OpenROAD PnR signoff |
| **CST-PHY-04** | **Placement Density** | Maximum cell placement density $\le 45\%$ per tile (~30–35% average core placement density across 20 logic tiles, well within standard OpenLane 40–50% target density) | OpenLane detailed placement check |
| **CST-PHY-05** | **Supply Voltages** | Core $V_{\text{DD}} = 1.2\text{ V} \pm 10\%$, I/O $V_{\text{DDIO}} = 3.3\text{ V} \pm 10\%$ | Tiny Tapeout carrier board regulation |

### 4.2 Pinout & Harness Constraints
| Constraint ID | Signal Group | Pin Count | Function & Restrictions |
|---|---|---|---|
| **CST-PIN-01** | `ui_in[7:0]` | 8 Dedicated Inputs | Framed byte-serial host bus from RP2040: `[7]` `HOST_STROBE`, `[6]` `HOST_CMD_DATA_N`, `[5:0]` `HOST_PAYLOAD[5:0]`. |
| **CST-PIN-02** | `uo_out[5:0]` | 6 Dedicated Outputs | Telemetry status flags and RX FIFO burst read stream to companion MCU (`ASIC_DATA_OUT[5:0]`). |
| **CST-PIN-03** | `uo_out[6]` | 1 Dedicated Output | Dedicated `HOST_DREQ` DMA flow-control request line driving RP2040 PIO state machine. |
| **CST-PIN-04** | `uo_out[7]` | 1 Dedicated Output | Dedicated edge-triggered `IRQ_LINE` to wake companion MCU Embassy tasks. |
| **CST-PIN-05** | `uio[7:0]` | 8 Bidirectional I/Os | External protocol physical interface (open-drain, tri-state, differential pairs). |
| **CST-PIN-06** | `clk`, `rst_n` | 2 Dedicated Inputs | Primary reference clock (40/48/50/60 MHz) and asynchronous active-low system reset. |

---

## 5. Functional Requirements (FR)

### 5.1 SBB-01: Serialization & Shift Datapath Engine-Let
* **REQ-FR-DP-01 (Dual Shift Registers & Wire Hold Semantics):** The ASIC SHALL implement independent dual shift registers: a 32-bit TX serializer with bidirectional logarithmic barrel shifter supporting single-cycle logical left, logical right, and arithmetic right shifts by 0 to 31 bit positions, and an independent 32-bit RX deserializer. Manual microcode shifts (`SHIFT_EN`) SHALL evaluate directly using the instruction's own `SHIFT_DIR` field independently of prior load direction. The TX serial wire output (`tx_serial_out`) SHALL be registered, presenting `tx_shift_reg[0]` (LSB-first) or `tx_shift_reg[31]` (MSB-first) during active frames and holding `1'b1` (idle mark) when idle; manual shifts executed without an active frame SHALL NOT pull the idle wire low.
* **REQ-FR-DP-02 (Dynamic Bit Reversal):** The datapath SHALL provide combinational bit-reversal logic enabling single-cycle transformation between MSB-first and LSB-first bit orders.
* **REQ-FR-DP-03 (Programmable 32-Bit Galois CRC Engine):** The datapath SHALL incorporate a parameterizable 32-bit Galois LFSR configured via memory-mapped CSRs (`CSR_CRC_POLY`, `CSR_CRC_CONFIG`) supporting:
  - CRC-5: $x^5 + x^2 + 1$ (`0x05`, reflected `0x14`, USB token)
  - CRC-15: $x^{15} + x^{14} + x^{10} + x^8 + x^7 + x^4 + x^3 + 1$ (`0x4599`, CAN 2.0B)
  - CRC-16: $x^{16} + x^{15} + x^2 + 1$ (`0x8005`, reflected `0xA001`, USB data packet)
  - CRC-17 / CRC-21: CAN-FD flexible data rate payloads
  - CRC-32: IEEE 802.3 standard Ethernet polynomial (`0x04C11DB7`, reflected `0xEDB88320`)
  - Arbitrary custom polynomials up to 32 bits defined post-fabrication.
* **REQ-FR-DP-04 (CRC Seed & Expected Residue Comparator):** The LFSR SHALL support 32-bit programmable initial seeds (`CSR_CRC_SEED_B0..B3`) and expected residue verification (`CSR_CRC_EXPECT_B0..B3`), asserting the single-cycle `CRC_VALID` condition flag to SBB-03 upon match.
* **REQ-FR-DP-05 (Parallel Load/Store):** The datapath SHALL support single-cycle parallel loading of the TX serializer from the TX FIFO (load-then-pop ordering when `SHIFT_LOAD` and `TX_FIFO_POP` coincide) and parallel unloading of the RX deserializer into the RX FIFO, either by microcode (`RX_FIFO_PUSH`) or autonomously by hardware on frame completion (`CSR_RX_SHIFTER_CTRL[4]`).
* **REQ-FR-DP-06 (RX Holding Register, Sticky Completion & Error Flags):** The RX deserializer SHALL copy each completed frame into a holding register and raise a sticky `RX_FRAME_DONE` flag cleared only by a push; a further completion before the push SHALL latch `RX_OVERRUN` without corrupting the held word; a false start bit SHALL abort and re-arm the detector; and an optional framing check SHALL latch `RX_FRAMING_ERR` when the final bit of a frame samples low.
* **REQ-FR-DP-08 (Autonomous Hardware Shifting & Edge Detection):** The datapath SHALL support autonomous hardware shift clocking via independent clock selectors for TX serialization and RX deserialization (Timer 0, Timer 1, or external pin edge via `CSR_SHIFT_CLK_PIN[2:0]` and `CSR_SHIFT_CLK_EDGE`), independent frame lengths (`CSR_TX_FRAME_LEN[5:0]` and `CSR_RX_FRAME_LEN[5:0]`), and hardware RX start-edge detection triggering Timer 1 with an initial half-bit delay ($\lfloor N/2 \rfloor$) and full-bit pacing, enabling concurrent full-duplex transmission and reception with zero microcode intervention per bit.
* **REQ-FR-DP-07 (Line-Rate HFT Symbol Filter):** SBB-01 SHALL continuously evaluate the lower 16 bits of the RX deserializer (bits `[15:0]`) against a 16-bit hash filter (`CSR_HFT_HASH_LO/HI`) within a single clock cycle, setting the condition flag to drop unmatched frames before FIFO insertion.

### 5.2 SBB-02: Line Coding & Parameterized Bit-Stuffing Engine-Let
* **REQ-FR-LC-01 (Line Modulation):** The engine-let SHALL provide hardware line modulation configurable via `CSR_LINE_MOD_CONFIG` for NRZ (UART/SPI/CAN), NRZI (USB), and Manchester phase encoding (10BASE-T) conforming strictly to IEEE 802.3 Clause 14 polarity (Logic `1` = Low-to-High; Logic `0` = High-to-Low).
* **REQ-FR-LC-02 (CAN Protocol Compliance):** The line coder SHALL treat CAN communication as standard **NRZ with bit-stuffing**; NRZI modulation SHALL NOT be applied to CAN streams.
* **REQ-FR-LC-03 (Parameterized Bit-Stuffer):** The engine-let SHALL maintain a synchronous run-length counter configurable via `CSR_STUFFER_CONFIG` for run-length thresholds $N = 1\dots 15$:
  - Automatically halt serializer and insert an inverted `0` after **six consecutive `1`s** (USB mode).
  - Automatically halt serializer and insert an inverted bit after **five consecutive identical bits** (CAN mode).
  - Automatically strip stuffed bits during reception prior to FIFO ingestion.
* **REQ-FR-LC-04 (Stuff Violation Trapping):** The engine-let SHALL detect run-length threshold violations and assert an immediate single-cycle exception flag to SBB-03.
* **REQ-FR-LC-05 (RX Sync-Word Detector):** The engine-let SHALL hold decoded RX bits back from the deserializer until the last L bits ($L = 1\dots 16$, `CSR_SYNC_CTRL`) equal a programmable pattern (`CSR_SYNC_PAT_HI:LO`), so that RX words are aligned to the first payload bit (Ethernet SFD, HDLC flag) at any preamble length; the match SHALL optionally reset the CRC and SHALL be the SBB-05 SFD timestamp trigger, and the detector SHALL re-arm on line sync loss.

### 5.3 SBB-03: Sequencer & Branch Control Engine-Let
* **REQ-FR-SEQ-01 (Program Counter, Rule 0 Relative & Absolute Addressing):** The sequencer SHALL maintain an 8-bit Program Counter ($0\dots 255$) addressing the on-chip 256×64 SRAM macro, supporting sequential stepping ($PC+1$), Rule 0 relative branch offsets ($\text{exec\_pc} + \text{rel\_offset}$, $-32\dots +31$ relative to the branch instruction itself), and absolute jumps via `IMM[7:0]`.
* **REQ-FR-SEQ-02 (1-Cycle Branch Delay Slot & Unified Priming Bubble):** To account for synchronous SRAM read latency, the sequencer SHALL execute a **1-cycle branch delay slot**: the instruction immediately following any branch or jump SHALL execute unconditionally while the target address is fetched. Placing branch or jump instructions inside a delay slot SHALL be strictly illegal, undefined in hardware, and caught at compile time. Furthermore, the sequencer SHALL implement a **1-cycle priming bubble** on the rising edge of `core_run` and upon resume from pause, with the SRAM address driven directly from `exec_pc` while paused and during bubbles, guaranteeing that Word 0, resumed instructions, and trap handler vectors issue **exactly once** without duplicate execution or dummy NOPs at PC 0.
* **REQ-FR-SEQ-03 (Single-Cycle Conditional Evaluation):** The sequencer SHALL evaluate 16 branch predicates in a single clock cycle based on pin levels, timer zero flags, CRC validity, FIFO status flags, stuff errors, arbitration loss, and frame completion status (`1101`=TX_FRAME_DONE, `1110`=TX_FRAME_BUSY, `1111`=RX_FRAME_DONE).
* **REQ-FR-SEQ-04 (Zero-Overhead Hardware Loops, Priority & Pause Survival):** The sequencer SHALL incorporate an 8-bit hardware loop down-counter loaded via `IMM`. When decremented and non-zero, the loop branch SHALL take absolute execution priority over any simultaneous `NEXT_ADDR_SEL` branch command. The loop down-counter, decrement-and-branch semantics, and body execution sequences SHALL survive continuous execution, arbitrary multi-cycle pauses, and single-step execution with 100% trace equivalence.
* **REQ-FR-SEQ-05 (Hardware Interrupt Trapping & Anti-Hijacking Architecture):** The sequencer SHALL redirect PC execution to hardware exception trap vectors (`CSR_TRAP_VECTOR`) upon error detection (e.g. `stuff_err`). All instruction decode side effects, loop actions, and branch evaluations MUST be strictly gated by `issue_valid` (driven directly from `active_ucode`), preventing flushed branch words from evaluating or hijacking `pc_reg`. The trap redirect SHALL reuse the unified 1-cycle bubble mechanism (`exec_pc <= csr_trap_vector`, `pc_reg <= csr_trap_vector + 1`), ensuring clean entry into the handler without re-executing flushed words with or without intervening pauses.
* **REQ-FR-SEQ-06 (Single-Step & Pause Equivalence):** The sequencer SHALL support single-step execution (`single_step = 1`) that behaves identically to continuous execution (`core_run = 1`) by construction, preserving delay slots, loop counters, and trap edge detection across single steps and arbitrary pause intervals.

### 5.4 SBB-04: I/O Conditioning & Crossbar Matrix Engine-Let
* **REQ-FR-IO-01 (Multi-Stage DFF Synchronizers):** All external input signals on `uio[7:0]` SHALL pass through 2-stage or 3-stage flip-flop synchronizers.
* **REQ-FR-IO-02 (Digital Glitch Filtering):** The engine-let SHALL provide digital integration glitch filters configurable for bypass, 2, 4, or 8 clock cycles of noise rejection.
* **REQ-FR-IO-03 (Calibrated Input Latency Budget):** The sequencer and compiler SHALL calibrate all protocol sample points against the total input pipeline latency:
  $$T_{\text{input\_latency}} = T_{\text{sync}}\ (2\text{ or }3\text{ cycles}) + T_{\text{filter}}\ (0, 2, 4, \text{ or } 8\text{ cycles}) = 2\text{ to }11\text{ clock cycles}$$
* **REQ-FR-IO-04 (4-Channel Crossbar & Pin Multiplexing):** The engine-let SHALL map 4 logical channels to any of the 8 physical `uio[7:0]` pins using per-channel output-source multiplexers (`CSR_CHx_OUT_SRC`: microcode pin latch, TX serializer, line coder, timer clock, glitch pulse, SPI clock in modes 0-3 per `CSR_IO_SPI_MODE`) and per-channel output-enable multiplexers (`CSR_CHx_OE_SRC`: microcode pin latch, fixed input, TX-frame-active, open-drain active-low, fixed output), with input routing via `CSR_DESER_IN_PIN`, `CSR_SHIFT_CLK_PIN` and `CSR_COND_PIN_SEL`. The binary encodings are defined once in [SBB-04.md](SBB-04.md) §1.3-1.6 and the CSR map in [SBB-07.md](SBB-07.md) §4, which are authoritative; this requirement does not restate them. The microcode `PIN_OE_EN`/`PIN_OUT_VAL` fields SHALL act as per-channel commands (hold, release, drive 0, drive 1) on a pin latch that holds its state across NOPs, delay slots, `PACE_WAIT`, halt and bubbles. A pad SHALL be driven by at most one channel (the lowest-numbered channel mapped to it with its output enabled), and `uio_out`/`uio_oe` SHALL be driven directly from flip-flops. After reset `uio[0]` SHALL carry the TX serializer output, always driven, and all other pads SHALL be inputs.
* **REQ-FR-IO-05 (Latency-Matched CAN Arbitration Comparator):** SBB-04 SHALL incorporate a latency-matched shift register delaying the internal transmitted bit by the full pad loop, $T_{\text{delay}} = 1 + T_{\text{input\_latency}}$ (output pad register plus 2 to 11 cycles of input path) and qualify the bit comparison with `TIMER0_SAMPLE_STROBE` (at 75–80% of bit time), asserting `ARB_LOST` without false trips from transceiver or synchronizer propagation delays. The comparator SHALL be enabled by `CSR_IO_ARB_CTRL` (disabled at reset) and qualified by an active TX frame; `ARB_LOST` SHALL be sticky, force the arbitration channel to high-Z (at the pad one cycle after the next), and clear on the next `SHIFT_LOAD` or when arbitration is disabled.

### 5.5 SBB-05: Timing, Pacing & Fractional-N Baud Engine-Let
* **REQ-FR-TIME-01 (Dual 16-Bit Down-Counters):** The timing engine SHALL include two independent 16-bit synchronous down-counters: Timer 0 (TX baud pacing / down-counter) and dual-mode Timer 1 (RX mid-bit sampler or frame watchdog timeout).
* **REQ-FR-TIME-02 (Additive Fractional-N Baud Accumulator):** The engine SHALL supplement the 16-bit integer down-counter with an 8-bit Fractional-N accumulator (`CSR_FRACTIONAL_ACC`), synthesizing average bit periods $T = N + F/256$ clock cycles with bounded $\pm 1$ cycle phase jitter ($1/N$) and zero cumulative drift over arbitrary frame lengths.
* **REQ-FR-TIME-03 (Sequence Gating `PACE_WAIT`):** The microcode word SHALL include a `PACE_WAIT` bit that halts sequencer execution until the active timer reaches zero, eliminating multi-instruction spin-wait loops.
* **REQ-FR-TIME-04 (Protocol-Optimized Clocks):** The engine SHALL support operation at protocol-optimized frequencies generated by standard rated RP2040 PLL settings (48.0 MHz for USB via 96 MHz PLL /2; 50.0 MHz for CAN-FD/UART via 100 MHz PLL /2; 60.0 MHz for 10BASE-T via 120 MHz PLL /2; 40.0 MHz for 10BASE-T via 120 MHz PLL /3).

### 5.6 SBB-06: Split TX/RX Staging FIFO Subsystem
* **REQ-FR-FIFO-01 (Dedicated Split FIFOs):** The ASIC SHALL implement an independent 4-entry 32-bit register-based **TX FIFO** and a 4-entry 32-bit register-based **RX FIFO** (REQ-INT-DMA-03) to guarantee stall-free full-duplex communication. A push to a full FIFO SHALL be dropped and flagged (RX: `CSR_DMA_STATUS[6]`), and a pop of an empty FIFO SHALL be ignored and flagged (TX: `CSR_DMA_STATUS[7]`); stored words are never overwritten.
* **REQ-FR-FIFO-02 (Independent Telemetry Flags):** The subsystem SHALL emit separate continuous status flags: `TX_FIFO_EMPTY`, `TX_FIFO_FULL`, `RX_FIFO_EMPTY`, and `RX_FIFO_FULL`.
* **REQ-FR-FIFO-03 (RX Source Selection):** The RX FIFO input multiplexer SHALL accept data from either the SBB-01 shift register (`RX_SRC_SEL = 0`) or directly from synchronized pin inputs (`RX_SRC_SEL = 1`) for logic analysis and glitch capture.

### 5.7 SBB-07: DPU Bridge & Host Interface Subsystem
* **REQ-FR-BRG-01 (Framed Host Protocol with Dedicated DREQ):** The bridge SHALL communicate across `ui_in[7:0]` using a framed byte-serial protocol (`HOST_STROBE`, `HOST_CMD_DATA_N`, 6-bit payload) and drive a dedicated, non-colliding `HOST_DREQ` flow-control signal on `uo_out[6]` whose transfer direction semantics are configured via `CSR_DMA_CTRL.DMA_DIR` (0: TX FIFO space available; 1: RX FIFO data available).
* **REQ-FR-BRG-06 (Host Bus Timing):** Host-bus beats SHALL be at least 4 core clock cycles long, with `HOST_STROBE` edge-detected after the input synchronizer and read data registered and held for the following beat, so that the handshake closes across the Tiny Tapeout pad-ring insertion delay (up to ~10 ns) at all supported core clocks. The beat divider SHALL be a firmware (PIO) parameter.
* **REQ-FR-BRG-02 (SRAM Macro Bootloader & Halt Mode):** When `rst_n = 0` or in Halt mode (`CSR_CORE_CTRL.run = 0`), `SBB-07` SHALL enter bootloader mode, receiving microcode address and 64-bit instruction words over `ui_in` and initializing the 128-byte CSR memory space prior to releasing the core.
* **REQ-FR-BRG-03 (Flat 128-Byte CSR Map):** The bridge SHALL expose an internal flat 128-byte Control & Status Register map (`0x00`–`0x7F`) configuring timers, prescalers, CRC polynomials, stuffer thresholds, crossbars, frame lengths, and interrupt masks without register banking hacks.
* **REQ-FR-BRG-04 (Hardware Interrupt Signaling):** The bridge SHALL drive `uo_out[7]` as an active-high edge-triggered `IRQ_LINE` to wake companion MCU Embassy async tasks upon frame completion, CRC validation, or error traps.
* **REQ-FR-BRG-05 (Host RX Read Transaction & PIO Pacing):** The host bridge SHALL support RX read transactions initiated by command byte `0x02` on `ui_in`, returning 4 bytes over 8 consecutive 4-bit nibble beats on `uo_out[3:0]` and automatically advancing the RX FIFO on the 8th beat, paced by dedicated `HOST_DREQ` on `uo_out[6]`.

### 5.8 SBB-08: Refactored 64-Bit Microcode ISA
* **REQ-FR-ISA-01 (64-Bit Horizontal VLIW Microcode):** The ASIC execution engine SHALL be driven by a 64-bit horizontal microcode word partitioning control bits directly to each SBB:
  - `IMM` & `IMM_DEST` [63:54]: 8-bit Immediate operand and 2-bit destination selector (`00`=LOOP_COUNT, `01`=TIMER0_RELOAD, `10`=BRANCH_ABS, `11`=CSR_DATA per SBB-08 authority).
  - `SBB-01` [53:44]: `SHIFT_EN` (1), `SHIFT_DIR` (1), `BIT_REV_EN` (1), `CRC_EN` (1), `CRC_POLY_SEL` (1), `SHIFT_LOAD` (1), `SHIFT_START` (1), `SHIFT_CLK_SEL` (2), `FRAME_LEN_SEL` (1).
  - `SBB-02` [43:41]: `LINE_MOD_EN` (1), `STUFF_EN` (1), `STUFF_ERR_CLR` (1).
  - `SBB-03` [40:26]: `NEXT_ADDR_SEL` (3), `COND_CODE` (4), `BRANCH_TARGET` (8).
  - `SBB-04` [25:18]: `PIN_OE_EN` (4), `PIN_OUT_VAL` (4).
  - `SBB-05` [17:13]: `TIMER_START` (1), `TIMER_SEL` (1), `TIMER_MODE` (2; fractional stretch is implicit whenever `CSR_TIMERx_FRAC ≠ 0`), `PACE_WAIT` (1).
  - `SBB-06` [12:10]: `TX_FIFO_POP` (1), `RX_FIFO_PUSH` (1), `RX_SRC_SEL` (1).
  - `SBB-07` [9:0]: `DMA_REQ_TRIG` (1), `IRQ_ASSERT` (1), `CSR_STROBE` (1), `CSR_ADDR` (7).
  *(Total: 10 + 10 + 3 + 15 + 8 + 5 + 3 + 10 = 64 bits, with bits [1:0] reclaimed to address 128 CSR registers directly)*.
* **REQ-FR-ISA-02 (Single-Cycle Dispatch):** All bitfield commands within a 64-bit microcode word SHALL be dispatched and latched into their respective engine-lets simultaneously on the rising clock edge.

### 5.9 SBB-09: Protocol Compiler (OCaml Front End, Rust Back End) & Code Generator Architecture
* **REQ-FR-COMP-01 (Progressive Dialect Lowering):** The compiler SHALL lower protocol specifications through three progressive representations (typed OCaml `protocol_spec` AST $\rightarrow$ timed control-flow & Fractional-N parameter synthesis $\rightarrow$ DFA-bundled horizontal VLIW microcode `.pasm` assembled and validated by `proto-asm`), preserving domain semantics during optimization.
* **REQ-FR-COMP-02 (P4-Style Parser FSM & Match-Action):** The compiler SHALL support declarative packet header definitions, state transitions (`extract`, `select`, `transition`), and match-action tables for line-rate packet dropping (HFT stretch target).
* **REQ-FR-COMP-03 (LLVM DFA-Based VLIW Packetizer):** The compiler SHALL implement a Deterministic Finite Automaton (DFA) resource tracker to pack parallel operations into 64-bit microcode words without structural or data hazards.
* **REQ-FR-COMP-04 (Delay Slot Scheduling):** The compiler optimizer SHALL schedule non-dependent instructions into 1-cycle branch delay slots, emitting explicit `NOP`s only when no independent operation is available.
* **REQ-FR-COMP-05 (Timing & Fractional-N Solver):** The compiler SHALL resolve human-readable timing declarations into exact integer prescaler divisions and 8-bit fractional phase accumulator step values.
* **REQ-FR-COMP-06 (Front-End Safety Checks & Diagnostics):** The OCaml front end SHALL reject, before lowering: bus driver contention, buffer overflows, state non-exhaustiveness, timing values with mismatched units, CSR-clearing aborts without a declared restore, loop polling of single-cycle strobe conditions, conflicting requirements on a CSR field shared between resources (for example the timer prescaler shared by Timer 0 and Timer 1) unless the lowering schedules the switches between them, hardware state carried between transactions (CRC accumulator, shifter control, channel source, timer reloads) that is not initialised at transaction entry, waits without an exit or timeout, and work placed on a tier that cannot perform it. Errors SHALL point to the spec source location. The lowering stage SHALL report lowering errors (packing, delay slots, budgets) with source locations.
* **REQ-FR-COMP-07 (Multi-Target Code Generation):** The compiler back end SHALL emit, from one specification: ASIC microcode binaries (`.bin`, `.hex`, Verilog `$readmemh`) with the 128-entry CSR initialization table; timing parameters for the fixed RP2040/RP2350 PIO host-bus program and PIO programs for protocol lanes (REQ-FR-COMP-08); Embassy companion MCU crates (`#[repr(C)]` zero-copy codecs and async tasks) written against the SBB-07 layer-1 frame-stream contract; and cycle-accurate JSON simulation oracles.
* **REQ-FR-COMP-08 (Tier Placement, Deadlines & PIO Transport Timing):** A specification SHALL place each action of a protocol explicitly on the ASIC, PIO or Embassy tier and SHALL give it a deadline, explicit or derived from a timing declaration. The compiler SHALL reject a placement whose tier cannot meet the deadline: generic hardware within a clock, microcode by the lowered path length including the delay slot, host by the measured worst-case host latency (SBB-07). The SBB-07 host-bus PIO program is fixed and verified separately; the compiler SHALL derive only its beat timing and clock divider and SHALL check the divider error at the beat rate. The compiler SHALL also generate PIO programs for protocol lanes placed on PIO, presenting the same layer-1 frame stream as an ASIC implementation; it SHALL reject PIO placements that need CRC, line coding or bit stuffing, and SHALL budget lanes together with the fixed host-bus program (32 instruction slots per block, shared by its state machines).
* **REQ-FR-COMP-09 (Host Contract Enforcement):** Generated host code SHALL use only the SBB-07 layer-1 frame-stream operations and SHALL NOT access protocol CSRs directly. The layer-1 driver SHALL read `CSR_IRQ_STATUS` before any W1C write (TLA finding F1) and SHALL pace TX FIFO writes on `HOST_DREQ` with TX flow control enabled at initialization (F3). Beat settings for the host-bus PIO program SHALL satisfy $T_h + T_l \ge 7 + D$ for the declared DREQ latency $D$ (F2). The compiler SHALL compute the FIFO service margin at the declared line rate (word period against host-bus word transfer time and FIFO depth) and SHALL fail below a configurable minimum.

---

## 6. Non-Functional Requirements (NFR)

### 6.1 Performance & Timing Determinism
* **REQ-NFR-PERF-01 (Static Timing Signoff):** The ASIC SHALL achieve static timing closure at nominal target clock frequencies (40.0 MHz, 48.0 MHz, and 50.0 MHz) across all PVT corners.
* **REQ-NFR-PERF-02 (Zero Pipeline Jitter):** Microcode execution SHALL exhibit zero cycle jitter: conditional branch latency, hardware loop execution, and shifter operations SHALL have fixed, mathematically provable durations.
* **REQ-NFR-PERF-03 (Clock Tree Skew):** Synthesized clock tree skew across all 24 tiles SHALL maintain a maximum global skew $\le 400\text{ ps}$ to prevent hold-time violations.

### 6.2 Area, Density & Silicon Budget
* **REQ-NFR-AREA-01 (Tile Allocation):** Total active logic footprint SHALL be strictly contained within 24 Tiny Tapeout tiles ($6 \times 4$ array, `1289.28 × 710.64 µm` = `0.916 mm²` die area; comfortably within the Nov 9 `8×4` competition limit).
* **REQ-NFR-AREA-02 (Standard Cell Limit):** Pre-PnR logic budget $\le 10,000$ equivalent logic gates across 20 logic tiles; post-PnR placed standard-cell count SHALL stay within the 45% tile utilization ceiling (**F7 Eleventh Harden signoff: 18,029 placed cells incl. CTS/timing/hold/antenna buffers and 1,580 DFFs at 37.29% utilization**).
* **REQ-NFR-AREA-03 (Placement Density Margin):** Post-placement cell density SHALL NOT exceed 45% in standard-cell tiles, allowing standard OpenLane placement density targets (~40–50%) while reserving ample routing relief tracks for CTS and global interconnect.
* **REQ-NFR-AREA-04 (Routing DRC/LVS):** The final layout SHALL achieve zero Design Rule Check (DRC) violations and zero Layout-Versus-Schematic (LVS) mismatches under Magic and KLayout.

#### Table 6.1: Silicon Budget & Area Allocation Matrix
| SBB Module | Functional Name | Assigned Tiles | Cell Budget | Placement Density Target |
|---|---|---|---|---|
| **[SBB-01](SBB-01.md)** | Serialization & Shift Datapath | 2 | ~2,270 (2,269 synth) | ~49% ($28,848\,\mu\text{m}^2$) |
| **[SBB-02](SBB-02.md)** | Line Coding & Parameterized Stuffer | 1 | ~670 (measured) | ~30% |
| **[SBB-03](SBB-03.md)** | Sequencer & Branch Control Logic | 2 | ~620 (613 synth) | ~15% ($8,620\,\mu\text{m}^2$) |
| **[SBB-04](SBB-04.md)** | I/O Conditioning & Crossbar Matrix | 1 | ~450 | ~45% |
| **[SBB-05](SBB-05.md)** | Timing & Fractional-N Baud Engine | 2 | ~1,150 (1,133 synth) | ~28% ($16,361\,\mu\text{m}^2$) |
| **[SBB-06](SBB-06.md)** | Split TX/RX Staging FIFOs | 2 | ~900 | ~45% |
| **[SBB-07](SBB-07.md)** | DPU Bridge & CSR Subsystem | 3–4 | ~3,200 (3,178 synth) | ~42% ($49,132\,\mu\text{m}^2$) |
| **SRAM Macro** | 256×64 Single-Port SRAM Memory | 4 | Macro | 4×1 Tile Macro Footprint |
| **Routing / CTS** | Clock Tree Synthesis & Routing Relief | 6–7 | Glue | Global Routing Channels & Pad Glue |
| **TOTAL** | **Full Tiny Tapeout 6×4 Grid** | **24** | **18,029 placed** | **Pre-PnR generic logic budget ~8,840 cells; final Eleventh Harden (`F7`) signoff placed 18,029 post-PnR standard cells (1,580 DFFs) at 37.29% total utilization with macro (7.71% headroom below 45% ceiling).** |

---

## 7. Protocol Specification & Emulation Requirements

### 7.1 Baseline Protocol Requirements (Phase 1 MVP)
* **REQ-PROT-UART-01 (UART Framing):** The ASIC SHALL emulate asynchronous UART transmission and reception (8N1, 8E1, 8O1) with standard baud rates up to 3.125 Mbaud via SBB-05 prescalers and Fractional-N baud generation.
* **REQ-PROT-SPI-01 (SPI Multi-Mode):** The ASIC SHALL emulate full-duplex SPI master and slave modes (Modes 0, 1, 2, 3) at SCK clock frequencies up to 25 MHz with programmable `CS_N` setup and hold guards.
* **REQ-PROT-I2C-01 (I2C Open-Drain Bus):** The ASIC SHALL emulate I2C master and slave modes conforming to NXP UM10204 (100 kbit/s Standard, 400 kbit/s Fast) using true open-drain bus driving (`OE=1, OUT=0` for Low; `OE=0` for High-Z) with hardware START/STOP generation and ACK verification.

* **REQ-PROT-CAN-01 (CAN 2.0B Framing):** The ASIC SHALL support CAN 2.0B framing using **NRZ modulation with 5-bit run-length bit-stuffing**, ISO 11898-1 CRC-15 generation ($G(x) = x^{15} + x^{14} + x^{10} + x^8 + x^7 + x^4 + x^3 + 1$, `0x4599`, residue `0x0000`), and single-cycle arbitration backoff.
* **REQ-PROT-DEBUG-01 (ARM SWD & IEEE 1149.1 JTAG):** The ASIC SHALL support ARM SWD single-wire turnaround cycles and IEEE 1149.1 JTAG TAP controller state machine traversals.

### 7.3 High-Value Embedded & Industrial Protocol Emulation (Demonstrated on FPGA)
* **REQ-PROT-LIN-01 (LIN 2.2A / ISO 17987 Master):** The ASIC SHALL emulate Local Interconnect Network (LIN) master frames comprising a 13-bit dominant Synch Break via dynamic frame length (`CSR_TX_FRAME_LEN = 13`), 1-bit recessive Delimiter, Synch byte (`0x55`), software PID formatting with $P0/P1$ parity bits, arbitrary multi-byte data payloads, and Enhanced Checksum (carry wrap-around over PID + Data) with Fractional-N baud timing.
* **REQ-PROT-1WIRE-01 (Dallas / Maxim 1-Wire Master):** The ASIC SHALL emulate Dallas 1-Wire master communication over an open-drain bidirectional pin (`OE_SRC=3`), executing 480 $\mu$s Reset pulses, 60 $\mu$s Write-1/0 time slots, reading 64-bit Laser ROM slots via SBB-01 RX deserializer clocked by Timer 1 mid-slot sampling at ~15 $\mu$s, auto-pushing 32-bit words into RX FIFO, and hardware verification of Dallas 8-bit CRC residue (`0x00`) via SBB-01 Galois engine (polynomial `0x31`, reflected output) with `COND_CRC_VALID` branch.
* **REQ-PROT-DMX-01 (ANSI E1.11 DMX512 Stage Lighting):** The ASIC SHALL emulate ANSI E1.11 DMX512 master universe transmission at 250.000 kbaud (exact integer divider $27\text{ MHz} / 108$), generating $\ge 88\ \mu\text{s}$ Breaks (22 bit times), $\ge 8\ \mu\text{s}$ Mark After Break (MAB), Start Code (`0x00`), and up to 512 channels formatted as 11-bit 8N2 frames.
* **REQ-PROT-SMBUS-01 (SMBus / PMBus with Packet Error Checking):** The ASIC SHALL emulate System Management Bus (SMBus) and PMBus open-drain master transactions with ACK checking on SDA (branching to NACK trap on `COND_PIN_HIGH`), and hardware Packet Error Checking (PEC) in-flight zero-residue verification using SBB-01 Galois CRC-8 engine ($C(x) = x^8 + x^2 + x + 1$, polynomial `0x07`, seed `0x00`) with `COND_CRC_VALID` branch.
* **REQ-PROT-SENT-01 (SAE J2716 Automotive Sensor Protocol):** The ASIC SHALL emulate SAE J2716 SENT point-to-point sensor frames using data-driven autonomous word chaining (`CSR_TX_CHAIN = 1`), where ticks become serializer bits at Timer 0 = 1 tick, streamed across chained 32-bit words via a compact 10-word microcode pump, encoding 56-tick Calibration/Sync pulses, 4-bit Status nibble, 6 Fast Channel Data nibbles, and SAE J2716 CRC-4 checksums ($x^4 + x^3 + x^2 + 1$, seed 5).

### 7.4 FPGA Silicon Prototype & Autonomous BIST Requirements
* **REQ-PROT-FPGA-01 (Tang Nano 20K Dual-Target Physical Signoff):** The complete emulator architecture (all SBB-01..07 engine-lets, SPI host shim, and BSRAM microcode memory) SHALL map cleanly onto the Gowin GW2AR-18C FPGA on Tang Nano 20K, operating at a **50.143 MHz** system clock synthesized by the on-chip `rPLL` ($27.0\text{ MHz} \times 13 / 7$) to match the 50 MHz ASIC reference clock, and achieving closed static timing with $F_{\max} \ge 90\text{ MHz}$ across three placement seeds (**114.44 MHz**, **93.96 MHz**, and **103.31 MHz**; average **103.90 MHz**, $>2\times$ margin over the 50.143 MHz operating clock).
* **REQ-PROT-BIST-01 (In-Fabric Autonomous Oracle BIST):** The FPGA build SHALL integrate an autonomous hardware BIST engine (`fpga_oracle_bist.sv`) directly validating SBB-01 Galois CRC (CAN-15, USB-5, Ethernet-32 residue `0xC704DD7B`), UART 8E1 parity, and SBB-05 Fractional-N baud jitter against golden oracles. The BIST engine SHALL cleanly abort the down-counter outside Test 5 and implement a $\ge 2\text{ ms}$ debounce filter on the S1 retest trigger, guaranteeing 100% deterministic retest stability on physical silicon.
* **REQ-PROT-DEMO-01 (Live Text Streaming & Strict Wire Verification):** The emulator SHALL support live 115200 baud UART transmission over physical Pin 25 (`ext_uio[0]`) paced by `HOST_DREQ` DMA flow control. Verification tooling SHALL enforce strict byte-for-byte wire match with non-zero exit code termination upon short reads or character mismatches.

---

## 8. High-Performance Stretch Target Requirements

### 8.1 Official Competition Stretch Goals (Phase 2)
* **REQ-STR-USB-LS-01 (USB Low-Speed 1.5 Mbit/s):** The ASIC SHALL synthesize a USB Low-Speed transceiver operating at a 48.0 MHz clock (exact 32.0 cycles per bit), executing NRZI line coding, hardware bit-stuffing after 6 consecutive 1s, CRC-5/16 calculation, and SE0 End-of-Packet detection.
* **REQ-STR-ETH-10M-01 (10BASE-T Ethernet 10.0 Mbit/s):** The ASIC SHALL synthesize a 10BASE-T Ethernet interface operating at 40.0 MHz (2 cycles per half-bit) or 60.0 MHz (3 cycles per half-bit), executing IEEE 802.3 Manchester phase encoding, continuous IEEE 802.3 CRC-32 calculation, and DMA frame streaming.

### 8.2 Novel High-Value Stretch Goals (Phase 3)
* **REQ-STR-SEC-01 (20 ns Hardware Glitch Generation):** SBB-05 and SBB-04 SHALL generate single-pulse glitch waveforms with programmable pulse widths down to **20.0 ns** (single clock cycle at 50 MHz).
* **REQ-STR-SEC-02 (Protocol-Triggered Fault Injection):** The sequencer SHALL trigger glitch strobes conditionally based on exact protocol state matches (e.g. pulsing `uio[3]` low for 40 ns exactly $N$ cycles following an ARM SWD authenticate packet).
* **REQ-STR-HFT-01 (Line-Rate SBE/ITCH Message Filtering):** SBB-01 and SBB-03 SHALL inspect incoming serialized binary market data headers at 50 MHz, matching symbol hash IDs against `CSR_HFT_HASH_LO/HI`. Messages that fail symbol filters SHALL be discarded **before FIFO insertion, saving 100% of host CPU and DMA bandwidth**.
* **REQ-STR-HFT-02 (Sub-20ns PTP Hardware Timestamping):** SBB-05 SHALL latch a 32-bit freerunning timer value into a shadow timestamp register on the exact clock cycle where the Start-of-Frame Delimiter (SFD) enters the pin synchronizer.

### 8.3 Extended Research Goals (Phase 4)
* **REQ-STR-USB-FS-01 (USB 2.0 Full-Speed 12.0 Mbit/s):** The ASIC SHALL synthesize a Full-Speed USB transceiver operating at 48.0 MHz (exact 4.0 cycles per bit) with hardware NRZI, 6-bit stuff/destuff, CRC-5/16, and SE0 detection.
* **REQ-STR-CANFD-01 (CAN-FD 5.0 Mbit/s):** The ASIC SHALL support CAN-FD dual-rate timing (500 kbit/s arbitration / 5.0 Mbit/s data at 50 MHz) with single-cycle timer reload switching at the BRS bit, programmable 17/21-bit Galois CRC, and real-time arbitration backoff.

---

## 9. Host-ASIC Interface & DPU Co-Design Requirements

### 9.1 Physical Interconnect Requirements
* **REQ-INT-PIN-01 (Dedicated Input Bus `ui_in[7:0]`):** The ASIC SHALL receive framed host transactions across `ui_in[7:0]`: `[7]` `HOST_STROBE`, `[6]` `HOST_CMD_DATA_N`, `[5:0]` `HOST_PAYLOAD[5:0]`.
* **REQ-INT-PIN-02 (Dedicated Output Data Bus `uo_out[5:0]`):** The ASIC SHALL drive RX FIFO burst data and CSR read telemetry across `uo_out[5:0]` (`ASIC_DATA_OUT[5:0]`).
* **REQ-INT-PIN-03 (Dedicated Host DREQ Line `uo_out[6]`):** The ASIC SHALL drive `uo_out[6]` as a dedicated, non-colliding `HOST_DREQ` flow-control line to pace host DMA transfers without bus conflicts, with transfer direction configured via `CSR_DMA_CTRL.DMA_DIR` (0: TX FIFO space available; 1: RX FIFO data available).
* **REQ-INT-PIN-04 (Hardware IRQ Line `uo_out[7]`):** The ASIC SHALL drive `uo_out[7]` as an active-high edge-triggered interrupt line to wake the companion MCU Embassy runtime.
  - **Acknowledge contract (exactly-once):** A `CSR_IRQ_STATUS` W1C write SHALL clear a status bit only if the host has read `CSR_IRQ_STATUS` since that bit's most recent event; events latched between the host's status read and its write-back SHALL survive the write-back and keep the line asserted. A W1C write without a preceding read does not clear unread events (SBB-07 §2.6).
* **REQ-INT-PIN-05 (Bidirectional PHY Bus `uio[7:0]`):** The ASIC SHALL map external physical serial lines to `uio[7:0]` via the 4-channel crossbar matrix.

### 9.2 DMA Streaming & RP2040 PIO Pacing
* **REQ-INT-DMA-01 (RP2040 PIO Flow Control):** The companion RP2040 SHALL execute a dedicated PIO program that samples the dedicated `HOST_DREQ` line on `uo_out[6]` and asserts hardware DMA `DREQ` pacing signals with zero CPU overhead. This program SHALL be the fixed, verified SBB-07 host-bus program; the protocol compiler SHALL derive only its beat timing and clock divider (REQ-FR-COMP-08, REQ-FR-COMP-09).
* **REQ-INT-DMA-02 (Zero-Copy Frame Codecs):** The Rust toolchain SHALL auto-generate `#[repr(C, packed)]` zero-copy packet structs and deserializers matching the microcode packet definitions.
* **REQ-INT-DMA-03 (DMA Control & Status Register Architecture - Option A):**
  - **`CSR_DMA_STATUS` (`0x03`):** 3-bit occupancy counters: `[2:0]` TX FIFO occupancy ($0..4$ words), `[5:3]` RX FIFO occupancy ($0..4$ words), `[6]` RX overrun, `[7]` TX underrun.
  - **`CSR_CORE_STATUS` (`0x01`):** `[0]` halted, `[1]` trapped, `[2]` error, `[3]` RX framing error (`rx_framing_err`), `[7:4]` reserved zero.
  - **`CSR_DMA_CTRL` (`0x02`):** `[0]` DMA enable, `[1]` direction (`0`=TX, `1`=RX), `[3:2]` watermark evaluated in words:
    - TX: `00` space available ($\le 3$), `01` half-empty ($\le 2$), `10` near-empty ($\le 1$), `11` empty ($== 0$).
    - RX: `00` data available ($\ge 1$), `01` half-full ($\ge 2$), `10` near-full ($\ge 3$), `11` full ($== 4$).
  - **Unified FIFO Depth:** Fixed at 4 entries across both ASIC (flip-flops, ~500–600 cells) and FPGA builds, guaranteeing identical register map and timing semantics.
  - **RX DREQ reservation:** The RX word the host is reading SHALL stop counting as available from its first beat until its pop takes effect, so a host that checks `HOST_DREQ` before nibble 0 of every word never reads past the last received word, for any beat length or host synchronizer latency (SBB-07 §2.5).
  - **TX DREQ reservation:** A TX word SHALL count against FIFO space from its first nibble until it is pushed, and `HOST_DREQ` SHALL never advertise more than the FIFO depth (`sbb07_host` parameter `TX_FIFO_DEPTH`, set to 4 by `proto_core` for the SBB-06 FIFO). A host that checks `HOST_DREQ` before nibble 0 of every word therefore cannot overflow the FIFO, for any beat length or host synchronizer latency (SBB-07 §2.5).

### 9.3 On-Chip SRAM Macro Requirements
* **REQ-INT-MEM-01 (256×64 Single-Port SRAM Macro):** The ASIC SHALL incorporate the Tiny Tapeout IHP **`256x64` single-port SRAM macro** (4×1 tiles), providing 256 instruction slots of 64-bit microcode with single-cycle fetch latency.
* **REQ-INT-MEM-02 (Reset Bootload Mode & Halt Mode):** When `rst_n = 0` or in Halt mode (`CSR_CORE_CTRL.run = 0`), `SBB-07` SHALL enter bootloader mode, receiving microcode address and instruction words over `ui_in` and initializing the 128-byte CSR memory space prior to releasing the core.

---

## 10. Verification, Testing & Correctness Requirements

### 10.1 Tier 1: Reference Behavioral & Hardcaml Sequencer Simulation
* **REQ-VER-SIM-01 (Cycle-Accurate Reference Model):** The toolchain SHALL implement a cycle-accurate software simulator modeling the `SBB-03` sequencer, the `256×64` synchronous SRAM macro, and peripheral timer/shifter/pin interaction (`compiler/proto-dsl/lib/sbb03_hardcaml.ml`, verified in lockstep against SystemVerilog RTL in `sim/regress/tb_sbb03_hardcaml_equiv.sv`).
* **REQ-VER-SIM-02 (Golden Vector Generation):** The reference model SHALL synthesize authoritative golden JSON vectors for all baseline and stretch protocols ([tests/oracles/]).
* **REQ-VER-SIM-03 (CRC Residual Golden Verification):** All generated golden vectors SHALL verify residue invariants:
  - CAN CRC-15 residue: `0x0000`
  - USB Token CRC-5 residue: `01100b` (`0x0C`)
  - USB Data CRC-16 residue: `0x800D` ($x^{16}+x^{15}+x^2+1$, `0x8005`)
  - Ethernet CRC-32 residue: `0xC704DD7B`
* **REQ-VER-SIM-04 (Spec-Level Golden Model):** The OCaml front end SHALL interpret each specification into an ordered trace of wire and host events with timing bounds. Expect tests SHALL compare this trace with the RTL bench event log and with the generated Embassy code run against `MockHostBus`. A check SHALL count as verified only if it fails under its corresponding mutation (`docs/plans/OCAML-DSL.md` §9). This model works at specification level; it SHALL NOT be counted as meeting REQ-VER-SIM-01 (cycle-accurate reference model).

### 10.2 Tier 2: Verilator Gate-Level Co-Simulation
* **REQ-VER-VERIL-01 (Differential Co-Simulation):** The CI testbench SHALL execute all golden vectors against synthesized SystemVerilog RTL in Verilator, requiring 100% bit-for-bit, cycle-for-cycle parity.
* **REQ-VER-VERIL-02 (Code Coverage Threshold):** RTL simulation SHALL achieve $>95\%$ line, branch, and toggle coverage across the regression suite.

### 10.3 Tier 3: Targeted RTL Formal Verification (SymbiYosys / SVA)
* **REQ-VER-SVA-01 (Embedded SystemVerilog Assertions):** All SBB RTL modules SHALL embed SVAs expressing hardware invariants directly in silicon.
* **REQ-VER-SVA-02 (Per-Block Formal Invariants):** SymbiYosys formal model checking SHALL prove localized per-block invariants:
  - SBB-02 bit-stuffer inserts an inverted bit exactly on threshold $N$ and never overflows.
  - SBB-04 bidirectional pins guarantee output enable (`OE`) mutual exclusion (no internal bus fights).
  - SBB-06 split FIFO occupancy strictly satisfies $0 \le \text{occupancy} \le 2$ with zero overruns.
  - SBB-05 auto-reload down-counters reload terminal counts deterministically.
* **REQ-VER-SVA-03 (Host DMA Handshake Assumptions):** Handshakes dependent on external host MCU responses SHALL be modeled as `assume property` on the ASIC interface.

### 10.4 Tier 4: Cross-Agent Concurrent Protocol Verification (TLA+ / TLC)
* **REQ-VER-TLA-01 (Host Bus Protocol & Pacing):** A formal TLA+ / PlusCal specification SHALL model the concurrent interaction between the Host PIO driver, the SBB-07 DPU bridge / CSR bank, and the FIFO/interrupt environment, proving:
  - No FIFO overflow or underflow occurs when the host obeys `HOST_DREQ`.
  - Every 32-bit RX word is delivered exactly once, in order, and atomically with respect to FIFO advance.
  - Zero IRQ or trap events are lost when hardware events coincide with host W1C clearing writes.
  - Absence of protocol deadlocks under weak fairness.
  - **Status (2026-09-27):** `formal/tla/` holds cycle-accurate models of the IRQ path (`SBB07Irq`), `HOST_DREQ`-paced TX streaming (`SBB07TxStream`) and, with SBB-06, RX streaming (`SBB07RxStream`), checked with TLC, and a bench that replays every TLC verdict on `tt_um_proto_emu`. TLC found an IRQ event lost between the host's status read and its W1C, a TX holding-register overflow at the SBB-07 §2.3 default beat with a 2-FF host synchronizer, two RX read-path races (a stale first nibble for any word that lands in an empty FIFO during an open read, and the RX mirror of the TX overflow), and that the microcode `DMA_REQ_TRIG` request could force a transfer the FIFOs cannot take. All are fixed and every TX, RX and IRQ property holds for bounded instances (up to 6 words, FIFO depths as in RTL).
* **REQ-VER-TLA-02 (Credit-Based Flow Control & Retransmission):** A formal TLA+ specification SHALL verify the companion transport protocol, proving exactly-once, in-order, bounded-buffer delivery under arbitrary frame loss and CRC error corruptions.

### 10.5 Physical Tapeout Signoff Requirements
* **REQ-VER-STA-01 (Static Timing Signoff):** OpenSTA SHALL verify setup and hold timing closure at target clock frequencies with positive worst negative slack ($WNS \ge 0.0\text{ ns}$) across all PVT corners.
* **REQ-VER-DRC-01 (Zero DRC / LVS Violations):** Magic and KLayout scripts SHALL report zero DRC errors, zero antenna rule violations, and zero LVS discrepancies prior to GDSII freeze.
* **REQ-VER-TT-01 (Tiny Tapeout Initial Hardening Verification):** The design SHALL pass the complete Tiny Tapeout automated pipeline (tt-support-tools `ihp-sg13cmos5l`, LibreLane 3.1.0.dev3 in Docker, `IHP-Open-PDK` @ `2bbec75`):
  - **Tile Allocation:** $6\times4$ tiles ($1289.28 \times 710.64\ \mu\text{m}$) with $256\times64$ SRAM macro (`RM_IHPSG13_1P_256x64_c2_bm_bist`) placed at $(3.36, 3.78)\ \mu\text{m}$, orientation `FS`.
  - **Physical Signoff:** 0 DRC violations (KLayout IHP deck), 0 LVS discrepancies, 0 antenna violations, 9/9 TT prechecks passed.
  - **Timing & Gate-Level Signoff:** 50 MHz signoff corner (+0.84 ns setup slack typ, +10.7 ns reg-to-reg typ, +5.0 ns reg-to-reg slow), 2/2 cocotb gate-level tests passing.
  - **Eighth Harden with Full SBB-02 & IrDA SIR (2026-10-02):** setup +5.51 ns typ / +3.03 ns slow / +5.94 ns fast (0 violations @ 50 MHz), hold +0.10 ns worst, 0 routing DRC, 0 KLayout DRC, LVS clean, 0 antenna, 9/9 TT prechecks passed on GDS, 4/4 cocotb gate-level tests passing on submission netlist (`tinytapeout/README.md`, eighth harden).
  - **Eleventh Harden — Frozen Gate G1 Signoff (2026-10-25, F7):** 18,029 standard cells and 1,580 sequential cells at 37.29% utilization with macro (30.07% stdcell), setup **+5.45 ns** typ / **+1.20 ns** slow ($53.20\text{ MHz}$ at 1.08 V, 125 °C) / **+5.88 ns** fast (0 setup violations @ 50 MHz), hold **+0.106 ns** worst (0 hold violations), 0 routing DRC, 0 KLayout DRC, LVS clean, 0 antenna violations, 9/9 TT prechecks passed on `tt_submission/tt_um_proto_emu.gds`, and **6/6 cocotb gate-level tests passing** on `tt_submission/tt_um_proto_emu.v` (`tinytapeout/README.md`, eleventh harden).
  - **Thirteenth Harden, submitted 4×4 layout (2026-12-01):** the same frozen RTL at 60 MHz, with 17,984 standard cells and 1,580 sequential cells at 56.44% utilization with macro (48.38% stdcell). Setup **+4.29 ns** typ / **+0.268 ns** slow ($61.01\text{ MHz}$ at 1.08 V, 125 °C) / **+4.72 ns** fast, hold **+0.108 ns** worst, 0 violations. 0 routing DRC, 0 KLayout DRC, LVS clean, 0 antenna violations, and 9/9 TT prechecks. The suite has since grown to 61 pin-level tests, which all pass on this netlist, and the hosted `ttihp27a` precheck passed 10/10 on 2026-12-23 (`tinytapeout/README.md`).
  - **RTL Hardening Rules:** Output flop on `uio_out[0]` (TX pin) with latched shift direction; 2-FF input synchronizers on all `uio_in` channels.
  - **Submission & Verification Flow:** `tinytapeout/Makefile` SHALL enforce canonical RTL freshness checking (`check-sync`) against `../rtl/` before linting or hardening; gate-level simulation SHALL load `sg13cmos5l_io`, `sg13cmos5l_udp`, and `sg13cmos5l_stdcell` models matching the LibreLane synthesis netlist.

---

## 11. Requirements Traceability Matrix (RTM)

| Requirement ID | Description | Solution Component | ADD Section | Verification Tier / Artifact |
|---|---|---|---|---|
| **REQ-FR-DP-01** | Dual shift registers (32b TX + 32b RX) & wire hold | `SBB-01` | §4, SBB-01 | Verilator Shifter TB (Test 5) / Hardware Wire Capture (328B) |
| **REQ-FR-DP-02** | Dynamic bit reversal matrix (MSB/LSB) | `SBB-01` | §4, SBB-01 | Verilator Bit Reversal TB |
| **REQ-FR-DP-03** | Programmable 32-bit Galois CRC LFSR | `SBB-01` | §4, SBB-01 | SymbiYosys Galois proof / `verify_oracles.py` |
| **REQ-FR-DP-04** | CRC seed & expected residue comparator | `SBB-01` | §4, SBB-01 | SVA residue assertion / Golden JSON |
| **REQ-FR-DP-05** | Parallel FIFO load/store (load-then-pop, auto-push) | `SBB-01`, `SBB-06` | §4, SBB-06 | SVA transfer handshake check |
| **REQ-FR-DP-06** | RX holding register, sticky done, overrun/framing flags | `SBB-01` | §4, SBB-01 | Verilator back-to-back RX frame test / SVA |
| **REQ-FR-DP-08** | Autonomous hardware shifting & edge detection | `SBB-01` | §4, SBB-01 | Verilator full-duplex UART/SPI TB |
| **REQ-FR-DP-07** | Line-rate HFT symbol hash filter | `SBB-01` | §4, SBB-01 | SVA drop-before-FIFO check |
| **REQ-FR-LC-01** | Line modulation (NRZ, NRZI, Manchester IEEE 802.3)| `SBB-02` | §4, SBB-02 | `tb_sbb02_line.sv`, `tb_proto_core.sv` Test 13, cocotb `test_line_coding` (implemented) |
| **REQ-FR-LC-02** | CAN uses NRZ with stuffing (not NRZI) | `SBB-02` | §4, SBB-02 | `tb_sbb02_line.sv` CAN N=5 waveform, cocotb `test_line_coding` (implemented) |
| **REQ-FR-LC-03** | Parameterized run-length stuffer (1–15b) | `SBB-02` | §4, SBB-02 | `formal/sbb02/run_formal.sh` yosys BMC: stuffer boundary + stuff/destuff round trip (implemented) |
| **REQ-FR-LC-04** | Stuff violation exception trap | `SBB-02`, `SBB-03` | §4, SBB-02 | `tb_proto_core.sv` Test 13 violation flag + ack; SBB-03 trap path (implemented) |
| **REQ-FR-LC-05** | RX sync-word detector (SFD / flag hunt) | `SBB-02`, `SBB-05` | SBB-02 §1.8 | `tb_proto_core.sv` Test 20; `formal/sbb02/run_formal.sh` `fv_sbb02_sync` P8-P11 (implemented) |
| **REQ-FR-SEQ-01**| PC sequencer with Rule 0 relative & abs branches | `SBB-03` | §4, SBB-03 | SymbiYosys PC reachability check / `tb_sbb03_pause.sv` |
| **REQ-FR-SEQ-02**| 1-cycle branch delay slot & unified priming bubble | `SBB-03` | §4, SBB-03 | `tb_sbb03_pause.sv` (Property Tests 1–3) / Verilator |
| **REQ-FR-SEQ-03**| 16-condition branch evaluator matrix | `SBB-03` | §4, SBB-03 | Verilator branch condition test (`tb_sbb03_pace_trap`) |
| **REQ-FR-SEQ-04**| Zero-overhead hardware loops with priority & pause survival | `SBB-03` | §4, SBB-03 | SymbiYosys proof / `tb_sbb03_pause.sv` (Property 8) |
| **REQ-FR-SEQ-05**| Hardware exception trapping & anti-hijacking architecture | `SBB-03` | §4, SBB-03 | `tb_sbb03_pause.sv` (Property Tests 4, 6, 7) |
| **REQ-FR-SEQ-06**| Single-step & pause equivalence by construction | `SBB-03` | §4, SBB-03 | `tb_sbb03_pause.sv` (8/8 Property Suites PASS) |
| **REQ-FR-IO-01** | Multi-stage DFF synchronizers (2/3-stage)| `SBB-04` | §4, SBB-04 | CDC-lint / MTBF calculation |
| **REQ-FR-IO-02** | 2/4/8-cycle digital glitch filtering | `SBB-04` | §4, SBB-04 | Verilator pulse injection test |
| **REQ-FR-IO-03** | Calibrated input latency budget (2–11c) | `SBB-04` | §4, SBB-04 | Timing model verification |
| **REQ-FR-IO-04** | 4-channel crossbar & pin mux (`OUT_SRC`/`OE_SRC`), latched pin commands| `SBB-04` | §4, SBB-04 | `tb_sbb04_io`, `tb_proto_core` Tests 9-12 (Test 12: SPI master loopback, modes 0-3); one driver per pad by construction (SVA `FORMAL_SBB04`) |
| **REQ-FR-IO-05** | Latency-matched CAN arbitration comparator | `SBB-04` | §4, SBB-04 | `tb_sbb04_io` test 6 (no false trip for all 8 sync/filter settings through the registered pads; tap mutations caught) |
| **REQ-FR-TIME-01**| Dual 16-bit synchronous down-counters | `SBB-05` | §4, SBB-05 | SymbiYosys timer decrement assertion |
| **REQ-FR-TIME-02**| Additive Fractional-N baud accumulator ($N+F/256$)| `SBB-05` | §4, SBB-05 | Verilator jitter bound verification |
| **REQ-FR-TIME-03**| Sequence gating via `PACE_WAIT` | `SBB-05`, `SBB-03` | §4, SBB-05 | SVA sequence gating invariant |
| **REQ-FR-TIME-04**| Protocol-optimized clocks (40/48/50/60 MHz) | `SBB-05` | §4, SBB-05 | OpenSTA multi-frequency timing reports |
| **REQ-FR-FIFO-01**| Dedicated split 4x32 TX & 4x32 RX FIFOs | `SBB-06` | §4, SBB-06 | SymbiYosys FIFO occupancy bounds (0..4)|
| **REQ-FR-FIFO-02**| Independent TX/RX telemetry flags | `SBB-06` | §4, SBB-06 | SVA pointer difference assertions |
| **REQ-FR-FIFO-03**| RX source selection (Shifter vs Direct) | `SBB-06` | §4, SBB-06 | Verilator mux integrity test |
| **REQ-FR-BRG-01**| Framed host bus with dedicated `HOST_DREQ` | `SBB-07` | §4, SBB-07 | Host bus packet framing testbench |
| **REQ-FR-BRG-06**| Host bus beat ≥ 4 cycles, registered read data | `SBB-07`, MCU PIO | §4, SBB-07 | FPGA + Pico host-bus bench test / OpenSTA I/O timing |
| **REQ-FR-BRG-02**| SRAM macro bootloader on `rst_n = 0` / Halt | `SBB-07` | §4, SBB-07 | Bootloader memory load verification |
| **REQ-FR-BRG-03**| Flat 128-byte CSR map | `SBB-07` | §4, SBB-07 | Verilator CSR read/write access TB |
| **REQ-FR-BRG-04**| Edge-triggered hardware IRQ line | `SBB-07` | §4, SBB-07 | Embassy GPIO interrupt latency test |
| **REQ-FR-BRG-05**| Host RX read transaction & PIO DREQ pacing | `SBB-07`, MCU | §4, SBB-07 | Hardware DREQ pacing benchmarks |
| **REQ-FR-ISA-01**| 64-bit horizontal VLIW microcode (7-bit CSR) | `SBB-08` | §5.1, SBB-08 | Microcode disassembler cross-check |
| **REQ-FR-ISA-02**| Embedded 8-bit immediate (`IMM`) & dest selector | `SBB-08` | §5.1, SBB-08 | Rust compiler immediate emitter tests |
| **REQ-FR-COMP-01**| Progressive dialect lowering | `SBB-09` | §5.2, SBB-09 | `compiler/proto-dsl/lib/lower.ml` + `compiler/proto-asm` unit & roundtrip tests |
| **REQ-FR-COMP-02**| P4-style parser FSM & match-action | `SBB-09` | §5.2, SBB-09 | `compiler/proto-dsl/lib/specs.ml` state/frame FSM & HFT match tests |
| **REQ-FR-COMP-03**| LLVM DFA-based VLIW packetizer | `SBB-09` | §5.2, SBB-09 | `Lower.optimize_pasm` (`pass1_bundle`) + `proto-asm` VLIW resource exclusivity checks |
| **REQ-FR-COMP-04**| Branch delay slot scheduling pass | `SBB-09` | §5.2, SBB-09 | `Lower.optimize_pasm` (`pass2_delay`) + `proto-asm` delay-slot safety tests |
| **REQ-FR-COMP-05**| Timing & Fractional-N phase solver | `SBB-09` | §5.2, SBB-09 | `Units.solve_fractional_baud` bounded phase jitter math checks |
| **REQ-FR-COMP-06**| Front-end safety checks & diagnostics | `SBB-09` | §5.2, SBB-09 | OCaml negative-spec expect tests (`compiler/proto-dsl/test/test_proto_dsl.ml`: 107/107 checks) |
| **REQ-FR-COMP-07**| Multi-target code generator | `SBB-09` | §5.2, SBB-09 | End-to-end generation suite: `.hex` passes its bench, derived PIO timing passes the beat check, `.pio` lanes pass budget checks, crate builds for `thumbv6m` |
| **REQ-FR-COMP-08**| Tier placement, deadlines & PIO transport timing | `SBB-09`, MCU PIO | §5.2, SBB-09 | Deadline negative tests (action placed on a too-slow tier); `tb_pico_host_bus_latency.sv` with derived timing; `Lower.lower_to_pio_lane` (`--asic-vs-pio`) |
| **REQ-FR-COMP-09**| Host contract enforcement | `SBB-09`, MCU | §5.2, §9 | Host mutation tests (raw CSR access, W1C without read, unpaced TX, beat rule) against `MockHostBus` (`firmware/host-bus`) |
| **REQ-VER-SIM-04**| Spec-level golden model | `SBB-09` | §10.1 | `Golden.extract_trace_from_pasm` expect suites against RTL bench logs and `MockHostBus`; 9-mutation suite (`Golden.run_mutation_suite`) |
| **REQ-NFR-PERF-01**| Multi-corner static timing closure | All SBBs | §6.1, ADD | OpenSTA multi-corner timing reports |
| **REQ-NFR-PERF-02**| Zero cycle jitter & execution determinism| `SBB-03`, `SBB-05` | §6.1, ADD | Cycle-accurate trace comparison |
| **REQ-NFR-PERF-03**| Global clock tree skew $\le 400\text{ ps}$| Clock Tree | §6.1, ADD | OpenLane CTS post-synthesis report |
| **REQ-NFR-AREA-01**| 24 Tiny Tapeout tiles ($6 \times 4$ array)| All SBBs | §4, ADD | Tiny Tapeout layout configuration |
| **REQ-NFR-AREA-02**| Post-PnR cell count within 45% density ceiling | All SBBs | §4, ADD | LibreLane `F7` signoff: 18,029 placed cells (1,580 DFFs), 37.29% utilization |
| **REQ-NFR-AREA-03**| Placement cell density $\le 45\%$ per tile | All SBBs | §4, ADD | OpenLane detailed placement check |
| **REQ-NFR-AREA-04**| Zero DRC and zero LVS violations | All SBBs | §4, ADD | Magic & KLayout signoff scripts |
| **REQ-PROT-UART-01**| UART 8N1/8E1/8O1 up to 3.125 Mbaud | `SBB-01`, `SBB-05` | §4, SBB-01 | `uart_golden.json` / Verilator UART TB |
| **REQ-PROT-SPI-01**| SPI Modes 0–3 up to 25 MHz | `SBB-01`, `SBB-04` | §4, SBB-01, SBB-04 §1.7 | `spi_golden.json` / Verilator SPI TB; `tb_proto_core` Test 12 (master, modes 0–3, SCK from SBB-04, MISO on the SCK pad clock) |
| **REQ-PROT-I2C-01**| I2C Standard/Fast open-drain bus | `SBB-04`, `SBB-03` | §4, SBB-04 | `i2c_golden.json` / Verilator I2C TB |
| **REQ-PROT-CAN-01**| CAN 2.0B with CRC-15 & 5-bit stuffing | `SBB-01`, `SBB-02` | §4, SBB-02 | `tb_sbb02_golden.sv`: stuffing, NRZ wire and CRC-15 bit-exact against `can_golden.json` (4 frames); `tb_proto_core.sv` Test 15: 118-bit extended frame end to end through the core (chained TX words, CAN stream RX) bit-exact; Test 16: transmit CRC appended by the chain (host supplies only the data bits) bit-exact on the wire, Test 16B the same with the CRC stepped by the TX strobe, Test 16C an MSB-first CRC-8 append; Test 17: unified `can.pasm` receiving node resynchronising on every recessive-to-dominant edge, driving ACK on a good CRC, sending a 6-bit error flag on CRC and stuff errors, recovering after 11 recessive bits, receiving a 29-bit extended frame, and (Part F) receiving all `DLC` branches (`0..8`), `DLC > 8` clamp (`9, 15`), and Standard/Extended `RTR=1` remote frames (18 frames total). Test 18: unified `can.pasm` under host-driven fault confinement (error passive, bit error, bus-off silence and recovery, lost arbitration, idle-loop RX while armed for TX, and Part H bit-exact transmission across all 18 frame layouts; TEC/REC arithmetic modelled by the testbench, `firmware/host-bus/src/can.rs` unit-tested separately); Test 19: programmable sample point, overload frames, SOF in intermission bit 3. Open: SJW-limited resync (resync is hard), TX timing following resync, the remaining ISO +8 counter rules, `can.rs`–RTL co-simulation |
| **REQ-PROT-DEBUG-01**| ARM SWD & IEEE 1149.1 JTAG TAP | `SBB-01`, `SBB-03` | §4, SBB-03 | `swd_jtag_golden.json` / Verilator TB |
| **REQ-PROT-LIN-01**  | LIN 2.2A / ISO 17987 Master Frame   | `SBB-01`, `SBB-05` | §7.3 | `sim/regress/tb_lin.sv` (PASS) / `scripts/demo_lin_hardware.py` (FPGA runs to completion) |
| **REQ-PROT-1WIRE-01**| Dallas 1-Wire DS18B20 Open-Drain    | `SBB-04`, `SBB-01` | §7.3 | `sim/regress/tb_onewire.sv` (PASS: RX deserializer, Timer 1 sampling, RX FIFO push, SBB-01 CRC-8 residue 0x00) / `scripts/demo_onewire_hardware.py` (FPGA runs to completion) |
| **REQ-PROT-DMX-01**  | ANSI E1.11 DMX512 250k 8N2 Lighting | `SBB-01`, `SBB-05` | §7.3 | `sim/regress/tb_dmx512.sv` (PASS) / `scripts/demo_dmx512_hardware.py` (FPGA runs to completion) |
| **REQ-PROT-SMBUS-01**| SMBus/PMBus with CRC-8 PEC Verification | `SBB-04`, `SBB-01` | §7.3 | `sim/regress/tb_smbus.sv` (PASS: COND_PIN_HIGH NACK branch, in-flight hardware CRC-8 PEC poly 0x07 zero-residue verification) / `scripts/demo_smbus_hardware.py` (FPGA runs to completion) |
| **REQ-PROT-SENT-01** | SAE J2716 Automotive Sensor Protocol| `SBB-04`, `SBB-05` | §7.3 | `sim/regress/tb_sent.sv` (PASS: data-driven chained 32-bit words, 10-word microcode, SAE J2716 CRC-4 verified) / `scripts/demo_sent_hardware.py` (FPGA runs to completion) |
| **REQ-PROT-FPGA-01**| Tang Nano 20K physical target signoff | FPGA Target | §7.4 | nextpnr-himbaechel ($F_{\max} = 98.96\text{ MHz}$, 3.66× @ 27 MHz) |
| **REQ-PROT-BIST-01**| In-fabric autonomous oracle BIST (5 tests)| `fpga_oracle_bist` | §7.4 | `tb_fpga_bist.sv` / 50-retest simulation PASS / Silicon LEDs |
| **REQ-PROT-DEMO-01**| Live UART text streaming & strict wire check| `proto_core`, Shim | §7.4 | `scripts/demo_uart_hardware.py` / 100% byte match |
| **REQ-STR-USB-LS-01**| USB Low-Speed (1.5 Mbps, 24/48 MHz) | `SBB-01`, `SBB-02`, `SBB-04`, `SBB-05` | §8, STRETCH | `tb_sbb02_golden.sv` (component level) & `sim/regress/tb_usb_ls.sv` (full packet/transaction level on frozen `F7` RTL with `compiler/proto-asm/examples/usb_ls.pasm`: `SETUP` token TX, 3-word chained `DATA0` TX with 6-ones bit stuffing, exact `2T SE0 + 1T J` EOP, device `ACK` `0xD2` RX with `8`-bit `SYNC` lock & Layer-1 status word `0x10004008`, and bit-stuffed packet RX destuffing) |
| **REQ-STR-ETH-10M-01**| 10BASE-T Ethernet (10 Mbps, 40/60 MHz) | `SBB-02`, `SBB-01`, `SBB-04`, `SBB-05` | §8, STRETCH | `sim/regress/tb_eth_10baset.sv` (`7/7` steps PASS: Manchester TX/RX, SFD `0xD5` hunt + `sync_crc_reset`, CRC-32 residue `0xDEBB20E3`, CSMA/CD collision jam + abort recovery, `250 ns` `TP_IDL`, `96`-bit IFG, and `16 ms` NLP link pulse; `docs/plans/10BASE-T.md`) |
| **REQ-STR-SEC-01** | 20 ns single-pulse glitch generation | `SBB-05`, `SBB-04` | §8, STRETCH | Oscilloscope / Verilator pulse width check |
| **REQ-STR-SEC-02** | Protocol-state triggered glitch strobes | `SBB-03`, `SBB-05` | §8, STRETCH | Verilator SWD authentication glitch TB |
| **REQ-STR-HFT-01** | Line-rate SBE/ITCH stream packet parsing| `SBB-01`, `SBB-03` | §8, STRETCH | Verilator ITCH order stream test |
| **REQ-STR-HFT-02** | Sub-20ns PTP hardware timestamping | `SBB-05`, `SBB-04` | §8, STRETCH | SymbiYosys single-cycle timestamp latch; SFD source = sync-word match, fixed 5-clock latency from the pin edge (`tb_proto_core.sv` Test 20) |
| **REQ-STR-USB-FS-01**| USB Full-Speed (12 Mbps, 48 MHz) | `SBB-01`, `SBB-02` | §8, STRETCH | Verilator 48 MHz co-simulation |
| **REQ-STR-CANFD-01**| CAN-FD 500k arb / 5.0M data dual-rate | `SBB-05`, `SBB-01` | §8, STRETCH | Verilator CAN-FD timing TB |
| **REQ-INT-PIN-01** | Dedicated inputs `ui_in[7:0]` for host bus| `SBB-07` | §4, ADD | Tiny Tapeout harness pin mapping check |
| **REQ-INT-PIN-02** | Dedicated outputs `uo_out[5:0]` for data | `SBB-07` | §4, ADD | Tiny Tapeout harness pin mapping check |
| **REQ-INT-PIN-03** | Dedicated `HOST_DREQ` line `uo_out[6]` | `SBB-07` | §4, ADD | Tiny Tapeout harness pin mapping check |
| **REQ-INT-PIN-04** | Hardware interrupt line `uo_out[7]` | `SBB-07` | §4, ADD | Embassy GPIO interrupt latency test |
| **REQ-INT-PIN-05** | Bidirectional PHY pins `uio[7:0]` | `SBB-04` | §4, ADD | Tiny Tapeout bidir pad drive verification |
| **REQ-INT-DMA-01** | RP2040 PIO flow control & DREQ pacing | `SBB-07`, MCU | §4, ADD | Embassy DMA descriptor ring tests |
| **REQ-INT-DMA-02** | Auto-generated Rust packed frame codecs | Compiler, MCU | §5.2, ADD | Rust deserialization test suite |
| **REQ-INT-MEM-01** | 256×64 single-port SRAM macro (4×1) | SRAM Macro | §4.1, ADD | SRAM macro read/write testbench |
| **REQ-INT-MEM-02** | Microcode bootloader on `rst_n = 0` / Halt| `SBB-07` | §4.1, ADD | Bootloader memory load verification |
| **REQ-VER-SIM-01** | Rust cycle-accurate reference simulator | Toolchain | §6, ADD | Golden vector regression suite |
| **REQ-VER-SIM-02** | Golden vector JSON generation | `tests/oracles/` | §6, ADD | `generate_golden_vectors.py` suite |
| **REQ-VER-SIM-03** | CRC residual verification (15, 5, 16, 32)| `tests/oracles/` | §6, ADD | `verify_oracles.py` test suite |
| **REQ-VER-VERIL-01**| Verilator differential co-simulation | All RTL modules | §6, ADD | Gate-level Verilator regression run |
| **REQ-VER-VERIL-02**| Verilator coverage $>95\%$ threshold | All RTL modules | §6, ADD | Verilator coverage reports |
| **REQ-VER-SVA-01** | Embedded SystemVerilog Assertions | All RTL modules | §10.3, ADD | SVA syntax & synthesis check |
| **REQ-VER-SVA-02** | Per-block Yosys SAT / BMC formal proofs | SBB-02/06 + TLA+ | §10.3, ADD | `formal/sbb02/run_formal.sh` (depth 24/32 PASS), `formal/sbb06/run_formal.sh` (depth 24/40 PASS), `formal/tla/rtl_replay/run_replay.sh` (68/68 PASS) |
| **REQ-VER-SVA-03** | External host handshake modeled as ASSUME| `SBB-07` | §10.3, ADD | SVA assumption check |
| **REQ-VER-TLA-01** | Cross-agent Host Bus & DREQ/IRQ formal model | `SBB-07`, Host PIO | §10.4 | `formal/tla` TLC runs + RTL replay (TX, IRQ done; RX pending SBB-06) |
| **REQ-VER-TLA-02** | Credit-based flow control & retransmit model | SPI Transport | §10.4 | TLC model checker exhaustive run |
| **REQ-VER-STA-01** | Static timing closure ($WNS \ge 0$) | P&R Netlist | §6.1, ADD | OpenSTA multi-frequency timing reports |
| **REQ-VER-DRC-01** | Zero DRC / LVS physical signoff | Layout GDSII | §6.2, ADD | Magic & KLayout signoff logs |

---

## 12. As-Built Record (2026-12-23)

This section compares the submitted 4×4 layout with the physical limits above and lists requirements that are not met. The limits have not been changed. Layout figures come from the LibreLane post-route [metrics](../../tinytapeout/signoff/metrics.json) on IHP SG13CMOS5L.

| Requirement | Limit | Submitted layout | Result |
|---|---|---|---|
| CST-PHY-02, REQ-NFR-AREA-01 | At most 24 tiles | 16 tiles | Met |
| REQ-NFR-PERF-01, REQ-VER-STA-01 | Timing closure at 40, 48 and 50 MHz | Closes at 60 MHz with +0.268 ns slow-corner setup slack and no hold violations | Met |
| REQ-NFR-AREA-04, REQ-VER-DRC-01 | No DRC, LVS or antenna errors | None | Met |
| CST-PHY-03, CST-PHY-04, REQ-NFR-AREA-02, REQ-NFR-AREA-03 | At most 45% density | 48.38% for standard cells, 56.44% with the SRAM macro | **Exceeded** |
| REQ-NFR-PERF-03 | At most 400 ps clock skew | 381 to 523 ps, depending on the corner | **Exceeded** at the typical and slow corners |

The density limit was meant to leave room for routing. The 4×4 layout routed with no DRC errors and slightly less wire than the 8×4 one (773.60 mm against 777.98 mm). The skew limit was meant to prevent hold violations, and post-route timing shows none at any corner.

Two verification requirements also remain open:

- **REQ-VER-VERIL-02:** the project has no recorded line, branch or toggle coverage figure to compare with the 95% threshold. [Mutation testing](../reviews/MUTATION_REPORT.md) measures how well the tests catch faults, which is a different check.
- **REQ-VER-TLA-02:** the transport retransmission model has not been started.

Several traceability rows name the tool that was planned. [VERIFICATION.md](../VERIFICATION.md) lists the tools and results actually used.
