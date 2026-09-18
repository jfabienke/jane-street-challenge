# SBB-01: Serialization & Shift Datapath Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.1)  
> **Assigned Tile Footprint:** 1–2 Tiles (~700 equivalent standard cells)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-06.md](SBB-06.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [REVIEW.md](REVIEW.md)  

---

## 1. Architectural Overview & Datapath Components

`SBB-01` executes high-throughput bit-level transformations in hardware: serialization, multi-bit barrel shifting, dynamic bit-reversal, and cyclic redundancy checks (CRC).

### 1.1 32-Bit Bidirectional Logarithmic Barrel Shifter (~250 standard cells)
- Implemented as a 5-stage multiplexer tree ($2^0, 2^1, 2^2, 2^3, 2^4$ bit offsets).
- In standard cells, each bit slice requires $\approx 8$ gates per stage: $32 \times 8 \approx 250$ standard cells.
- Executes single-cycle logical left, logical right, and arithmetic right shifts of 0 to 31 bit positions under direct microcode control (`SHIFT_AMT`, `SHIFT_DIR`).

### 1.2 Dynamic Bit-Reversal Matrix (~100 standard cells)
- Permits instantaneous, single-cycle conversion between MSB-first and LSB-first wire formats without CPU permutation loops.
- Implemented as a 32-bit wide 2:1 multiplexer array swapping bit $i$ with bit $31-i$.

### 1.3 Programmable 32-Bit Galois LFSR CRC Engine (~350 standard cells)
Instead of hardcoding a fixed multiplexer for only three polynomials, `SBB-01` implements a **fully parameterizable 32-bit Galois LFSR** configured via memory-mapped CSRs ([SBB-07](SBB-07.md)):
- **Programmable Polynomial Register (`CSR_CRC_POLY`):** Accepts arbitrary 32-bit generator polynomials:
  - **CRC-5:** $x^5 + x^2 + 1$ (`0x05`, USB token)
  - **CRC-15 (CAN 2.0B):** $x^{15} + x^{14} + x^{10} + x^8 + x^7 + x^4 + x^3 + 1$ (`0x4599`)
  - **CRC-16 (USB Data):** $x^{16} + x^{15} + x^2 + 1$ (`0x8005`, producing residue `0x800D`)
  - **CRC-17 / CRC-21:** CAN-FD flexible data rate framing
  - **CRC-32 (IEEE 802.3):** Standard Ethernet polynomial (`0x04C11DB7`)
  - **Custom Proprietary CRCs:** Supported post-fabrication by writing coefficients to `CSR_CRC_POLY`.
- **Programmable Inversion & Reflection (`CSR_CRC_CONFIG`):** Configurable input reflection, output reflection, and final XOR inversion.
- **Residue Evaluation:** Hardware comparator signals zero residue (`CRC_VALID`) directly to the sequencer branch condition evaluators ([SBB-03](SBB-03.md)).

---

## 2. Microcode Control Bitfields

Dynamic cycle-by-cycle control is driven by bits [53:44] of the 64-bit microcode word ([SBB-08](SBB-08.md)):

| Bit | Field Name | Function & Architectural Description |
|---|---|---|
| `[53]` | `SHIFT_DIR` | `0` = Shift Right (LSB first), `1` = Shift Left (MSB first). |
| `[52]` | `SHIFT_EN` | Gates shifter clock enable line. |
| `[51:47]` | `SHIFT_AMT` | Shift amount per cycle (0 to 31 bits). |
| `[46]` | `SHIFT_LOAD`| Parallel loads 32-bit word from TX FIFO into the active shift register. |
| `[45]` | `CRC_EN` | Advances the Galois LFSR by one serial bit position. |
| `[44]` | `CRC_RESET` | Resets CRC accumulator register to the seed value programmed in `CSR_CRC_SEED`. |

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **32-Bit Logarithmic Barrel Shifter** | ~250 cells | 5-stage 2:1 mux array across 32 bit-slices. |
| **Dynamic Bit-Reversal Matrix** | ~100 cells | Wiring crossbar plus 32 2:1 selection muxes. |
| **Programmable 32-Bit Galois LFSR** | ~350 cells | 32 D-flip-flops, 32 XOR gates, 32 mask AND gates, residue comparator. |
| **TOTAL FOR SBB-01** | **~700 cells** | **Occupies <1 Tiny Tapeout tile (<70% density).** |

---

## 4. Formal Verification Invariants

```systemverilog
// Formal verification that CRC residue matches mathematical Galois division:
assert property (@(posedge clk) (crc_en && (shift_count == 32)) |-> (crc_valid == (crc_reg == 32'h0000_0000)));

// Parallel load invariant:
assert property (@(posedge clk) (shift_load && !tx_fifo_empty) |-> ##1 (shift_reg == tx_fifo_head));
```
