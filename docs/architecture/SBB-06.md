# SBB-06: Split TX/RX Staging FIFO Subsystem

> **Document Status:** Implemented (Release 2.5): `rtl/sbb06_fifo/sbb06_fifo.sv`, `rtl/sbb06_fifo/sbb06_fifos.sv`, instantiated in `rtl/proto_core.sv`  
> **Assigned Tile Footprint:** 1–2 Tiles (see §3 for measured size)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md) (REQ-FR-FIFO-01..03, REQ-INT-DMA-03), [SBB-01.md](SBB-01.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [formal/tla/README.md](../../formal/tla/README.md)  

---

## 1. Architectural Overview & Split-FIFO Structure

`SBB-06` decouples high-speed serial shift registers from external host DMA bandwidth. To enable true **full-duplex protocols** (e.g. concurrent UART TX/RX, SPI full-duplex transactions), `SBB-06` is split into dedicated, independent transmit and receive FIFO channels.

*(Note: In accordance with [docs/reviews/REVIEW-1.md](../reviews/REVIEW-1.md) §3.2, microcode instruction fetch address generation has been relocated to [SBB-03](SBB-03.md) where it structurally belongs).*

Both channels are instances of one synchronous register FIFO (`sbb06_fifo`, `DEPTH = 4`; `WIDTH = 32` for TX, `WIDTH = 33` for RX to carry the Layer 1 status-word tag in bit `[32]`, ARS REQ-INT-DMA-03 Option A), wrapped by `sbb06_fifos`.

### 1.1 4-Entry 32-Bit Register-Based TX FIFO
- **Transmit Payload Decoupling:** Buffers outgoing payload words streamed from the host companion MCU (`CMD_TX_FIFO`, pushed by the SBB-07 framer after the 8th nibble).
- **Head Read / Explicit Pop:** The head word is always presented to the SBB-01 serializer (`tx_fifo_head`, first-word-fall-through). `SHIFT_LOAD` loads it; `TX_FIFO_POP` advances the read pointer. `SHIFT_LOAD` alone never pops, so a load from the CRC source (`CSR_TX_SHIFTER_CTRL[4]`) leaves the FIFO untouched, and a word is consumed with `SHIFT_LOAD | TX_FIFO_POP` in one microcode word (load-then-pop, SBB-01 §2).
- **Status Flags:** `TX_FIFO_EMPTY`, `TX_FIFO_FULL` (sequencer conditions and `IRQ_STATUS[0]` source), 3-bit occupancy in `CSR_DMA_STATUS[2:0]`; SBB-07 derives `HOST_DREQ` from occupancy plus the word the framer is assembling (SBB-07 §2.5).

### 1.2 4-Entry 33-Bit Register-Based RX FIFO & 1-Word Status Holding Register
- **Receive Ingress Decoupling:** Buffers completed incoming frames from SBB-01 until the host reads them (`CMD_RX_FIFO`, popped by the SBB-07 framer after the 8th nibble).
- **Push Sources:** 
  1. Deserializer hardware auto-push (`CSR_RX_SHIFTER_CTRL[4]`, frame complete).
  2. Microcode `RX_FIFO_PUSH`: `RX_SRC_SEL` selects `0` = SBB-01 RX holding register, `1` = synchronized `uio_in[7:0]` in bits `[7:0]` (upper bits zero) for logic analysis.
  3. Layer 1 status frame push (`CSR_PUSH_RX_STATUS`, `0x1F`): pushes a 33-bit tagged status word (`[32]` = `1` status tag, `[31:0]` = `{ucode_flags[7:0], timestamp_b0[7:0], hw_status[7:0], rx_last_bit_cnt[7:0]}`, see SBB-07 §8.3).
- **Ordering & Loss Rule:** Each cycle has up to three candidates, in arrival order: **P** a status word held from an earlier cycle (`status_pending`), **D** a data word (1 or 2 above), **S** a new status word (3 above). The RX FIFO stores up to two entries per cycle (second write port, `push2`), so the first two present candidates are committed in that order as far as there are free slots (counting a same-cycle host pop). What does not fit:
  - **P** stays held; the D and S of that cycle are then lost.
  - **D** is lost (a held status counts as an occupied entry).
  - **S** becomes the held status if the holding register is free (P absent or committed this cycle), otherwise it is lost.

  Every loss sets `RX overflow` (`CSR_DMA_STATUS[6]`). Entries are never overwritten or reordered, and a held status is committed before anything that arrives after it. Verified by `tb_sbb06_fifos` (directed cases plus 15,000 random cycles against order, no-silent-loss, no-spurious-flag and loss-only-when-full properties) and `tb_layer1_stream` Tests 6A/6B. This replaced a one-entry buffer that could overwrite a held status, lose a status pushed in the drain cycle, and let a later data word overtake a held status, all without raising `RX overflow`.
- **Status Flags:** `RX_FIFO_EMPTY`, `RX_FIFO_FULL` (sequencer conditions and `IRQ_STATUS[1]` source), 3-bit occupancy in `CSR_DMA_STATUS[5:3]`.

### 1.3 FIFO Semantics (both channels)
- A pop is honoured only when the FIFO is not empty; a push is honoured when there is a free slot, counting a slot freed by an honoured pop in the same cycle. The optional second write port (`push2`/`wdata2`, used by RX only, tied low on TX) stores `wdata2` directly behind `wdata` when a second slot is free.
- A push that cannot be honoured is **dropped**: stored words are never overwritten. A pop of an empty FIFO is ignored.
- Sticky error flags, cleared by the error acknowledge (`CSR_IRQ_STATUS[3]` W1C, `csr_error_clear`):
  - `TX_UNDERRUN` (`CSR_DMA_STATUS[7]`): `TX_FIFO_POP` on an empty TX FIFO.
  - RX overflow: a data or status word lost under the §1.2 rule; ORed with the SBB-01 deserializer overrun into `CSR_DMA_STATUS[6]` (RX overrun) and the core error IRQ. Set one cycle after the loss.
- A TX push to a full FIFO is not an error source: a host that obeys `HOST_DREQ` cannot cause one (formal/tla `SBB07TxStream`), and the dropped word is visible in simulation as `u_tx_fifo.overflow`.
- Storage has no reset; an entry is read only after it has been written. When a FIFO is empty its head output shows a stale entry, which is why the host bridge must not serve it: see SBB-07 §2.3 item 4 (nibble-0 refresh) and §2.5 (RX reservation).

---

## 2. Microcode Control Bitfields

FIFO operations are driven by bits [12:10] of the 64-bit microcode word ([SBB-08](SBB-08.md)):

| Bit | Field Name | Function & Architectural Description |
|---|---|---|
| `[12]` | `TX_FIFO_POP` | Pops the head 32-bit word from the TX FIFO. With `SHIFT_LOAD` in the same word, the load captures the head first. |
| `[11]` | `RX_FIFO_PUSH`| Pushes a word into the RX FIFO (source per `RX_SRC_SEL`); also clears the SBB-01 sticky `RX_FRAME_DONE`. |
| `[10]` | `RX_SRC_SEL` | Data for `RX_FIFO_PUSH`: `0` = SBB-01 RX holding register, `1` = direct synchronized pin capture. |

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Flip-Flops | Implementation Notes |
|---|---|---|
| **4-Entry 32-Bit TX FIFO** | 128 storage + 7 control | Storage without reset, 2-bit pointers, 3-bit count, 4:1 read multiplexer. |
| **4-Entry 33-Bit RX FIFO** | 132 storage + 7 control | As TX (32-bit payload + 1-bit `is_status` tag), plus the source multiplexer and a second write port (per-entry 2:1 write-data mux). |
| **Status holding & sticky flags** | 33 + 8 | 1-word `status_pending` holding register (32-bit word + valid flag), overflow/underflow pulses, `TX_UNDERRUN`, RX overflow. |
| **TOTAL FOR SBB-06** | **315** | Flip-flop count derived from the RTL (not re-synthesized after the 33-bit RX FIFO, `status_pending` and second write port changes); the hardened total in `tinytapeout/README.md` predates them. |

---

## 4. Formal Verification Invariants

```systemverilog
// sbb06_fifo.sv, `ifdef FORMAL_SBB06: occupancy bounds and pointer consistency
assert (count <= DEPTH);
assert (wr_ptr - rd_ptr == count);   // modulo DEPTH
// sbb06_fifos.sv, `ifdef FORMAL_SBB06: commit order & 5-deep reference queue scoreboard
assert (!(rx_w2 && !rx_w1));                         // second write only behind a first
assert (!(p_stays && (d_written || s_written)));     // nothing overtakes a held status
assert (!(s_pend && p_stays));                       // the holding register is never overwritten
assert (rx_w1 + rx_w2 == (cand_p && !p_stays) + d_written + s_written);  // writes accounted
assert (!status_pending || rx_occ == DEPTH);         // a status is only held while the FIFO is full
// Data-level ordering & no-silent-loss scoreboard (ref_total, watch_v/watch_pos/watch_ent):
assert (ref_total == rx_occ_w + status_pending);
assert (d_drop == (cand_d && !ref_d_keep));          // no silent data loss
assert (s_drop == (cand_s && !ref_s_keep));          // no silent status loss
if (watch_v && watch_pos == 0) assert ({rx_head_is_status, rx_head[8], rx_head[0]} == watch_ent);
```

These are checked by `formal/sbb06/run_formal.sh` (yosys `sat` BMC from reset, all inputs free; PASS at depth 24 and at depth 40). Because `sbb06_fifos` is bit-sliced with zero data-dependent control (`[7:0]` symmetric, `[31:8]` symmetric), the Wolper watched-entry reference scoreboard tracks `{is_status, data[8], data[0]}` (`watch_ent`) and its remaining queue position (`watch_pos`, decrementing by 1 on each pop) for any nondeterministically selected kept `D` or `S` arrival, proving data-level FIFO ordering and no-silent-loss alongside the internal staging assertions. Mutations caught: held status overwritten, count ignoring the pop, a data word counted as written but not stored, or any reordering between data and status words. The cross-agent properties (a host that obeys `HOST_DREQ` never overflows the TX FIFO, never reads past the last RX word, and receives every kept frame exactly once, in order and intact) are model-checked with TLA+/TLC in `formal/tla/` (`SBB07TxStream`, `SBB07RxStream`) and replayed on the RTL (`formal/tla/rtl_replay`, tests B–E). Regression coverage: `sim/regress/tb_sbb06_fifos.sv` (RX staging, see §1.2), `sim/regress/tb_proto_core.sv` Tests 5–7 (DREQ-paced TX into a full FIFO, UART RX through the RX FIFO with overflow, RX words arriving during an open read).
