# SBB-01: Serialization & Shift Datapath Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.3)  
> **Assigned Tile Footprint:** 1–2 Tiles (~960 equivalent standard cells)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-04.md](SBB-04.md), [SBB-05.md](SBB-05.md), [SBB-06.md](SBB-06.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md)  

---

## 1. Architectural Overview & Datapath Components

`SBB-01` executes high-throughput bit-level transformations in hardware: independent full-duplex serialization and deserialization, multi-bit barrel shifting, dynamic bit-reversal, cyclic redundancy checks (CRC), and line-rate symbol filtering.

To support true full-duplex protocols (e.g. concurrent UART TX/RX with unrelated clock phases, or SPI full-duplex transactions), `SBB-01` implements **two physically separate 32-bit shift registers** with decoupled clock and pacing sources.

```
+---------------------------------------------------------------------------------------+
|                                    SBB-01 DATAPATH                                    |
|                                                                                       |
|  [TX DATAPATH]                                                                        |
|  TX FIFO Head ===(SHIFT_LOAD)===> [32-bit TX Serializer] ───> To SBB-02 Line Coder /  |
|                                         │                      Crossbar Output        |
|  Clock Sources:                         ├──> 5-bit TX Counter  (TX_FRAME_DONE / BUSY) |
|  - Microcode SHIFT_EN                   └──> Bit Reversal                               |
|  - Timer 0 Strobe (Baud Pacing)                                                       |
|  - External Pin Clock (CSR_SHIFT_CLK_PIN)                                             |
|                                                                                       |
|  [RX DATAPATH]                                                                        |
|  RX Input Pin ===> [RX Start-Edge Det] ===> Arm Timer 1 (1/2 Bit Delay + Full Bit)    |
|  (CSR_DESER_IN_PIN)       │                                                           |
|                           v                                                           |
|  Sample Strobe ───> [32-bit RX Deserializer] ===(RX_FIFO_PUSH)===> RX FIFO Ingress    |
|                           │                                                           |
|                           ├──> 5-bit RX Counter (RX_FRAME_DONE)                       |
|                           └──> [16-bit HFT Hash Match] ───> Drop Filter               |
|                                                                                       |
|  [CRC ACCUMULATOR]                                                                    |
|  TX/RX Serial Bit ===> [32-bit Galois LFSR] ───> Comparator ===> CRC_VALID Condition   |
|                                                     ^                                 |
|                                                     └── CSR_CRC_EXPECT[31:0]          |
+---------------------------------------------------------------------------------------+
```

---

### 1.1 32-Bit TX Serializer & Logarithmic Barrel Shifter (~350 standard cells)
- **Logarithmic Shifter:** Implemented as a 5-stage multiplexer tree ($2^0, 2^1, 2^2, 2^3, 2^4$ bit offsets) executing single-cycle logical left, logical right, and arithmetic right shifts under microcode control (`SHIFT_AMT`, `SHIFT_DIR`).
- **Parallel Load:** The head 32-bit word from the TX FIFO ([SBB-06.md](SBB-06.md)) is loaded in a single clock cycle upon assertion of `SHIFT_LOAD`.
- **Programmable Bit Length:** Hardware 5-bit down-counter configured via `CSR_TX_FRAME_LEN` ($1\dots 32$ bits, e.g. 10 bits for UART 8N1 including start and stop bits).
- **TX Status Flags:** Continuously emits:
  - `TX_FRAME_BUSY`: Active-high while transmission is in progress; drops low when the frame completes.
  - `TX_FRAME_DONE`: Single-cycle strobe asserted on the terminal bit transition.

### 1.2 32-Bit RX Deserializer & Start-Edge Phase Synchronizer (~260 standard cells)
- **Independent Shift Storage:** Dedicated 32-bit shift register completely independent of the TX datapath, accepting serial data from the physical pin selected by `CSR_DESER_IN_PIN`.
- **Automatic Start-Edge Detector:** When armed by microcode or CSR (`CSR_RX_SHIFTER_CTRL.auto_arm = 1`), hardware edge-detection logic monitors the incoming RX line for a falling edge (UART start bit):
  1. On the falling edge, hardware automatically arms Timer 1 with an initial half-bit delay:
     $$T_{1/2} = \left\lfloor \frac{N}{2} \right\rfloor$$
  2. Upon Timer 1 expiration at mid-bit, the start bit is verified (must be low), and Timer 1 is automatically reloaded with the full-bit period $N$.
  3. Timer 1 then clocks the RX deserializer at the center of each incoming bit cell, achieving optimal sample margin with zero phase coupling to the TX clock.
- **RX Status Flags:** Emits `RX_FRAME_DONE` upon shifting the programmed number of bits (`CSR_RX_FRAME_LEN`), allowing microcode to push the completed word into the RX FIFO via `RX_FIFO_PUSH`.

### 1.3 External Clock Shifting (SPI Slave / High-Speed Synch) (~70 standard cells)
For externally clocked protocols (e.g. SPI slave up to 25 MHz):
- **Clock Pin Selector (`CSR_SHIFT_CLK_PIN[2:0]`):** Routes any physical pin in `uio[7:0]` (e.g. `uio[0]` = SCK) directly to the shifter clock input, independent of `CSR_DESER_IN_PIN` (which selects the data line, e.g. `uio[1]` = MOSI).
- **Edge Polarity (`CSR_SHIFT_CLK_EDGE`):** Configures active clock edge (`0` = rising edge, `1` = falling edge), supporting all four SPI modes (CPOL/CPHA) without sequencer intervention.

### 1.4 Dynamic Bit-Reversal Matrix (~100 standard cells)
- Provides single-cycle transformation between MSB-first and LSB-first wire formats.
- Implemented as a 32-bit wide multiplexer array swapping bit $i$ with bit $31-i$.

### 1.5 Programmable 32-Bit Galois LFSR & Residue Comparator (~350 standard cells)
Configured across dedicated, single-byte CSR addresses ([SBB-07.md](SBB-07.md)):
- **Polynomial (`CSR_CRC_POLY_B0..B3`, 32 bits):** Programmable generator polynomial coefficients (CRC-5, CRC-15 CAN, CRC-16 USB `0x8005`, CRC-17/21 CAN-FD, CRC-32 Ethernet `0x04C11DB7`, or proprietary).
- **Seed (`CSR_CRC_SEED_B0..B3`, 32 bits):** Programmed initial seed value.
- **Expected Residue (`CSR_CRC_EXPECT_B0..B3`, 32 bits):** Programmed expected residual constant.
- **`CRC_VALID` Evaluation:** Hardware comparator continuously evaluates `(crc_reg == CSR_CRC_EXPECT)`. Evaluates to true when the calculated checksum matches:
  - CAN CRC-15: `0x0000`
  - USB Token CRC-5: `01100b` (`0x0C`)
  - USB Data CRC-16: `0x800D` ($x^{16}+x^{15}+x^2+1$, `0x8005`)
  - Ethernet CRC-32: `0xC704DD7B`

### 1.6 Hardware Symbol Hash Comparator (~60 standard cells)
- A 16-bit combinational comparator that matches incoming deserialized message headers against `CSR_HFT_HASH_LO` and `CSR_HFT_HASH_HI`.
- `CSR_HFT_CFG` selects whether the 16-bit hash is compared against RX deserializer bits `[15:0]` (standard 2-byte symbol ID) or bits `[31:16]`.
- Asserts a single-cycle match flag to `SBB-03`, enabling zero-latency packet dropping before FIFO ingestion.

---

## 2. Microcode Control Bitfields

Cycle-by-cycle datapath operations are driven by bits [53:44] of the 64-bit microcode word ([SBB-08.md](SBB-08.md)):

| Bit | Field Name | Width | Function & Architectural Description |
|---|---|---|---|
| `[53]` | `SHIFT_DIR` | 1 bit | `0` = Shift Right (LSB first), `1` = Shift Left (MSB first). |
| `[52]` | `SHIFT_EN` | 1 bit | Strobes manual single-bit shift step (active when clock select = Microcode). |
| `[51:47]` | `SHIFT_AMT` | 5 bits | Logarithmic barrel shift amount per cycle (0 to 31 bits). |
| `[46]` | `SHIFT_LOAD`| 1 bit | Parallel loads 32-bit word from TX FIFO into TX serializer. |
| `[45]` | `CRC_EN` | 1 bit | Advances Galois LFSR by one serial bit position. |
| `[44]` | `CRC_RESET` | 1 bit | Resets CRC accumulator register to the seed value in `CSR_CRC_SEED_B0..B3`. |

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **32-Bit TX Serializer & Logarithmic Shifter** | ~350 cells | 5-stage 2:1 mux array across 32 bit-slices plus load logic. |
| **32-Bit RX Deserializer & Bit Counter** | ~180 cells | 32 flip-flops, 5-bit bit counter, and FIFO unload multiplexers. |
| **Start-Edge Detector & Clock Multiplexers** | ~80 cells | Glitch-free clock muxes, edge flip-flops, and Timer 1 trigger logic. |
| **Dynamic Bit-Reversal Matrix** | ~100 cells | Wiring crossbar plus 32 2:1 selection muxes. |
| **Programmable 32-Bit Galois LFSR** | ~250 cells | 32 flip-flops, 32 XOR gates, 32 mask AND gates. |
| **32-Bit Expected Residue Comparator**| ~100 cells | 32-bit XOR/XNOR comparator against `CSR_CRC_EXPECT_B0..B3`. |
| **HFT 16-Bit Symbol Hash Comparator** | ~60 cells | 16-bit comparator against `CSR_HFT_HASH_LO/HI`. |
| **TOTAL FOR SBB-01** | **~960 cells** | **Occupies 1–2 Tiny Tapeout tiles (~48% density per tile).** |

---

## 4. Formal Verification Invariants

```systemverilog
// CRC valid flag matches comparison against programmed CSR_CRC_EXPECT:
assert property (@(posedge clk) (crc_valid == (crc_reg == {csr_crc_expect_b3, csr_crc_expect_b2, csr_crc_expect_b1, csr_crc_expect_b0})));

// Parallel load invariant from TX FIFO:
assert property (@(posedge clk) (shift_load && !tx_fifo_empty) |-> ##1 (tx_serializer_reg == tx_fifo_head));

// Full-duplex shift independence (TX load does not mutate RX deserializer):
assert property (@(posedge clk) (shift_load) |-> ##1 (rx_deserializer_reg == $past(rx_deserializer_reg)));
```
