# SBB-02: Line Coding & Parameterized Bit-Stuffing Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.2)  
> **Assigned Tile Footprint:** 1 Tile (~300 equivalent standard cells)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [docs/reviews/REVIEW-2.md](docs/reviews/REVIEW-2.md)  

---

## 1. Architectural Overview & Datapath Components

`SBB-02` offloads low-level physical modulation and framing bit-stuffing rules from software microcode, enabling line-rate execution without instruction overhead.

### 1.1 Physical Line Modulation Engine (~150 standard cells)
Configured via `CSR_LINE_MOD_CONFIG` ([SBB-07.md](SBB-07.md)), the modulator supports three primary physical modes:
- **NRZ (Non-Return-to-Zero):** Standard wire format used in UART, SPI, and **CAN Bus**. (CAN uses standard NRZ with bit-stuffing; it does *not* use NRZI).
- **NRZI (Non-Return-to-Zero Inverted):** Used in USB Full/Low-Speed. Toggles wire state on logical `0`, holds state on logical `1`.
- **Manchester Phase Encoding:** Used in 10Mbit Ethernet (10BASE-T). Synthesizes synchronous mid-bit edge transitions.
  - **Standard Conformance (IEEE 802.3 Clause 14):** Logical **`1` is a Low-to-High** transition; Logical **`0` is a High-to-Low** transition.
  - **Configurable Inversion:** Bit 2 of `CSR_LINE_MOD_CONFIG` supports inverting edge polarity for proprietary biphase links.

### 1.2 Parameterized Hardware Run-Length Bit-Stuffer (~150 standard cells)
`SBB-02` implements a **parameterizable run-length counter** governed by `CSR_STUFFER_CONFIG`:
- **Programmable Threshold ($N = 1\dots 15$):**
  - **USB Mode ($N = 6$):** Automatically halts the serializer and inserts an inverted `0` after **six consecutive `1`s**. During reception, automatically strips the stuffed `0`.
  - **CAN Mode ($N = 5$):** Automatically halts the serializer and inserts an inverted bit after **five consecutive identical bits**.
  - **Custom Thresholds:** Arbitrary run lengths supported for proprietary serial framing.
- **Violation Detection & Trapping:**
  - Detects run-length threshold violations (e.g. 6 consecutive identical bits on CAN indicating error frames or delimiters).
  - Asserts an immediate single-cycle exception flag to the sequencer ([SBB-03.md](SBB-03.md)).

---

## 2. Microcode Control Bitfields

Dynamic cycle-by-cycle control is driven by bits [43:41] of the 64-bit microcode word ([SBB-08.md](SBB-08.md)):

| Bit | Field Name | Function & Architectural Description |
|---|---|---|
| `[43]` | `LINE_MOD_EN` | Enables active line modulation (NRZ/NRZI/Manchester per CSR configuration). |
| `[42]` | `STUFF_EN` | Enables active run-length tracking and automatic bit stuffing/destuffing. |
| `[41]` | `STUFF_ERR_CLR`| Strobes clear signal on the latched bit-stuff error exception flag. |

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **NRZI Modulator / Demodulator** | ~25 cells | 2 flip-flops, 2 XOR gates, differential polarity multiplexer. |
| **Manchester Phase Encoder / Edge Detector**| ~120 cells | Half-bit phase discriminator, edge transition flip-flops. |
| **Parameterized Run-Length Stuffer** | ~150 cells | 4-bit synchronous counter, comparator, insert/discard multiplexer. |
| **TOTAL FOR SBB-02** | **~300 cells** | **Occupies <0.5 Tiny Tapeout tiles (<30% density).** |

---

## 4. Formal Verification Invariants

```systemverilog
// Formal SymbiYosys proof: Bit insertion occurs exactly on programmed threshold N
assert property (@(posedge clk) (stuff_en && (run_counter == csr_stuff_threshold)) |-> ##1 bit_stuffed);

// Run counter never exceeds N without triggering either stuff or error trap:
assert property (@(posedge clk) (stuff_en && !stuff_trap) |-> (run_counter <= csr_stuff_threshold));
```
