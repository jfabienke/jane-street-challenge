# SBB-01: Serialization & Shift Datapath Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.2)  
> **Assigned Tile Footprint:** 1–2 Tiles (~760 equivalent standard cells)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-04.md](SBB-04.md), [SBB-06.md](SBB-06.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [docs/reviews/REVIEW-2.md](docs/reviews/REVIEW-2.md)  

---

## 1. Architectural Overview & Datapath Components

`SBB-01` executes high-throughput bit-level transformations in hardware: serialization, multi-bit barrel shifting, dynamic bit-reversal, and cyclic redundancy checks (CRC).

### 1.1 32-Bit Bidirectional Logarithmic Barrel Shifter (~250 standard cells)
- Implemented as a 5-stage multiplexer tree ($2^0, 2^1, 2^2, 2^3, 2^4$ bit offsets).
- Executes single-cycle logical left, logical right, and arithmetic right shifts of 0 to 31 bit positions under direct microcode control (`SHIFT_AMT`, `SHIFT_DIR`).

### 1.2 Autonomous Hardware-Clocked Shifting & Deserialization
To support true full-duplex operation and high-speed slave modes (e.g. SPI slave up to 25 MHz), `SBB-01` does not require microcode execution on every single serial bit. The shift clock source is configured via `CSR_SHIFTER_CONFIG` ([SBB-07.md](SBB-07.md)):
- **`SHIFT_CLK_SEL = 00` (Microcode Driven):** Shifted manually via the microcode `SHIFT_EN` bit.
- **`SHIFT_CLK_SEL = 01` (Timer 0 Strobe):** Automatically shifts 1 bit on every Timer 0 expiration (autonomous baud pacing for UART TX/RX).
- **`SHIFT_CLK_SEL = 10` (Timer 1 Strobe):** Automatically shifts on Timer 1 strobe.
- **`SHIFT_CLK_SEL = 11` (External Pin Clock):** Automatically shifts on the rising/falling edge of the physical pin selected by `CSR_DESER_IN_PIN` (enables 25 MHz SPI slave and I2C slave with zero sequencer polling).
- **Hardware Bit-Done Flag:** When the programmed bit count ($1\dots 32$) has shifted, `SBB-01` asserts `FRAME_SHIFT_DONE` to the sequencer branch evaluators ([SBB-03.md](SBB-03.md)), alerting microcode to unload/push the FIFO.

### 1.3 Dynamic Bit-Reversal Matrix (~100 standard cells)
- Provides single-cycle conversion between MSB-first and LSB-first wire formats.
- Implemented as a 32-bit wide multiplexer array swapping bit $i$ with bit $31-i$.

### 1.4 Programmable 32-Bit Galois LFSR & Residue Comparator (~350 standard cells)
`SBB-01` incorporates a parameterizable 32-bit Galois LFSR configured via memory-mapped CSRs:
- **`CSR_CRC_POLY` (32 bits):** Programmable generator polynomial coefficients (CRC-5, CRC-15 CAN, CRC-16 USB `0x8005`, CRC-17/21 CAN-FD, CRC-32 Ethernet `0x04C11DB7`, or proprietary).
- **`CSR_CRC_SEED` (32 bits, 4 bytes):** Programmed initial seed value.
- **`CSR_CRC_EXPECT` (32 bits, 4 bytes):** Programmed expected residual constant.
- **`CRC_VALID` Evaluation:** Hardware comparator continuously evaluates `(crc_reg == CSR_CRC_EXPECT)`. Evaluates to true when the calculated checksum matches:
  - CAN CRC-15: `0x0000`
  - USB Token CRC-5: `01100b` (`0x0C`)
  - USB Data CRC-16: `0x800D` ($x^{16}+x^{15}+x^2+1$, `0x8005`)
  - Ethernet CRC-32: `0xC704DD7B`

### 1.5 Hardware Symbol Hash Comparator (~60 standard cells)
- A 16-bit combinational comparator that matches incoming deserialized message headers against `CSR_HFT_HASH_LO/HI`.
- Asserts a single-cycle match flag to `SBB-03`, enabling zero-latency packet dropping before FIFO ingestion.

---

## 2. Microcode Control Bitfields

Cycle-by-cycle control is driven by bits [53:44] of the 64-bit microcode word ([SBB-08.md](SBB-08.md)):

| Bit | Field Name | Function & Architectural Description |
|---|---|---|
| `[53]` | `SHIFT_DIR` | `0` = Shift Right (LSB first), `1` = Shift Left (MSB first). |
| `[52]` | `SHIFT_EN` | Strobes manual shifter execution enable (active when `SHIFT_CLK_SEL = 00`). |
| `[51:47]` | `SHIFT_AMT` | Shift amount per cycle (0 to 31 bits). |
| `[46]` | `SHIFT_LOAD`| Parallel loads 32-bit word from TX FIFO into active shift register. |
| `[45]` | `CRC_EN` | Advances the Galois LFSR by one serial bit position. |
| `[44]` | `CRC_RESET` | Resets CRC accumulator register to the seed value in `CSR_CRC_SEED`. |

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **32-Bit Logarithmic Barrel Shifter** | ~250 cells | 5-stage 2:1 mux array across 32 bit-slices. |
| **Autonomous Clock Mux & Bit Counter** | ~100 cells | Clock source multiplexer and 5-bit shift counter. |
| **Dynamic Bit-Reversal Matrix** | ~100 cells | Wiring crossbar plus 32 2:1 selection muxes. |
| **Programmable 32-Bit Galois LFSR** | ~250 cells | 32 flip-flops, 32 XOR gates, 32 mask AND gates. |
| **32-Bit Expected Residue Comparator**| ~100 cells | 32-bit XOR/XNOR comparator against `CSR_CRC_EXPECT`. |
| **HFT 16-Bit Symbol Hash Comparator** | ~60 cells | 16-bit comparator against `CSR_HFT_HASH`. |
| **TOTAL FOR SBB-01** | **~760 cells** | **Occupies <1 Tiny Tapeout tile (<76% density).** |

---

## 4. Formal Verification Invariants

```systemverilog
// CRC valid flag matches comparison against programmed CSR_CRC_EXPECT:
assert property (@(posedge clk) (crc_valid == (crc_reg == csr_crc_expect)));

// Parallel load invariant from TX FIFO:
assert property (@(posedge clk) (shift_load && !tx_fifo_empty) |-> ##1 (shift_reg == tx_fifo_head));
```
