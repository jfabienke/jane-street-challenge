# SBB-06: Split TX/RX Staging FIFO Subsystem

> **Document Status:** Technical Architecture Baseline (Release 2.2)  
> **Assigned Tile Footprint:** 1–2 Tiles (~900 equivalent standard cells)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [docs/reviews/REVIEW-2.md](docs/reviews/REVIEW-2.md)  

---

## 1. Architectural Overview & Split-FIFO Structure

`SBB-06` decouples high-speed serial shift registers from external host DMA bandwidth. To enable true **full-duplex protocols** (e.g. concurrent UART TX/RX, SPI full-duplex transactions), `SBB-06` is split into dedicated, independent transmit and receive FIFO channels.

*(Note: In accordance with [docs/reviews/REVIEW-1.md](docs/reviews/REVIEW-1.md) §3.2, microcode instruction fetch address generation has been relocated to [SBB-03](SBB-03.md) where it structurally belongs).*

### 1.1 2-Entry 32-Bit Register-Based TX FIFO (~450 standard cells)
- **Transmit Payload Decoupling:** Buffers outgoing payload words streamed from the host companion MCU over DMA.
- **Single-Cycle Parallel Unload:** The head 32-bit word is loaded directly into the SBB-01 barrel shifter upon assertion of `SHIFT_LOAD`.
- **Status Flags:** Emits continuous status flags: `TX_FIFO_EMPTY`, `TX_FIFO_FULL`, and programmable watermark strobes to drive host DMA requests via [SBB-07](SBB-07.md).

### 1.2 2-Entry 32-Bit Register-Based RX FIFO (~450 standard cells)
- **Receive Ingress Decoupling:** Buffers completed incoming frames from SBB-01 before DMA transfer into MCU memory.
- **Source Selection (`RX_SRC_SEL`):** Accepts parallel data from either the SBB-01 serial shift register (`0`) or direct multi-pin synchronized inputs (`1`) for logic analysis and glitch capture.
- **Status Flags:** Emits continuous status flags: `RX_FIFO_EMPTY`, `RX_FIFO_FULL`, and watermark triggers.

---

## 2. Microcode Control Bitfields

FIFO operations are driven by bits [12:10] of the 64-bit microcode word ([SBB-08](SBB-08.md)):

| Bit | Field Name | Function & Architectural Description |
|---|---|---|
| `[12]` | `TX_FIFO_POP` | Pops head 32-bit word from TX FIFO into staging registers. |
| `[11]` | `RX_FIFO_PUSH`| Pushes active received word into RX FIFO. |
| `[10]` | `RX_SRC_SEL` | Selects RX input source: `0` = SBB-01 Shift Register, `1` = Direct Synchronized Pin Capture. |

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **2-Entry 32-Bit TX FIFO** | ~450 cells | 64 storage D-flip-flops, read/write multiplexers, pointer logic. |
| **2-Entry 32-Bit RX FIFO** | ~450 cells | 64 storage D-flip-flops, read/write multiplexers, pointer logic. |
| **Status Flags & Comparators** | ~100 cells | Circular pointer difference comparators and watermark gates. |
| **TOTAL FOR SBB-06** | **~900 cells** | **Comfortably fits in 1 Tiny Tapeout tile (<75% density).** |

---

## 4. Formal Verification Invariants

```systemverilog
// FIFO occupancy bounds (underflow/overflow impossible):
assert property (@(posedge clk) (tx_fifo_occupancy <= 2));
assert property (@(posedge clk) (rx_fifo_occupancy <= 2));

// Push on full raises error:
assert property (@(posedge clk) (tx_fifo_full && tx_fifo_push && !tx_fifo_pop) |-> error_flag);
```
