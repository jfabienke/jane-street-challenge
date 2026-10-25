# SBB-01: Serialization & Shift Datapath Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.4 — Frozen Baseline)  
> **Assigned Tile Footprint:** 2 Tiles (~2,270 equivalent standard cells, 28,848 µm² post-synthesis)  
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
|  - Microcode SHIFT_EN                   └──> Bit Reversal                             |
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
|  TX/RX Serial Bit ===> [32-bit Galois LFSR] ───> Comparator ===> CRC_VALID Condition  |
|                                                     ^                                 |
|                                                     └── CSR_CRC_EXPECT[31:0]          |
+---------------------------------------------------------------------------------------+
```

---

### 1.1 32-Bit TX Serializer & Logarithmic Barrel Shifter (~350 standard cells)
- **Logarithmic Shifter:** Implemented as a 5-stage multiplexer tree ($2^0, 2^1, 2^2, 2^3, 2^4$ bit offsets) executing single-cycle logical left, logical right, and arithmetic right shifts under microcode control (`SHIFT_AMT`, `SHIFT_DIR`).
- **Parallel Load:** The head 32-bit word from the TX FIFO ([SBB-06.md](SBB-06.md)) is loaded in a single clock cycle upon assertion of `SHIFT_LOAD`. When `TX_FIFO_POP` is asserted in the same word, the load captures the head as of the start of the cycle and the pop advances the read pointer afterwards (load-then-pop).
- **Shift Direction Precedence:**
  - **Manual Microcode Shifts (`SHIFT_EN`):** Governed directly and cycle-by-cycle by the instruction's own `SHIFT_DIR` field (`0` = Right, `1` = Left) and `SHIFT_AMT` (0 = 1 bit, 1..31 bits). Manual shifts execute independently of any previously latched load direction.
  - **Autonomous Shifts (`is_auto_shift`):** When clocked by Timer 0, Timer 1, or external pin, shift direction is latched at parallel load (`latched_dir`) from `CSR_TX_SHIFTER_CTRL[2]` (or `SHIFT_DIR` in microcode clock mode) and held stable for the duration of the frame to prevent mid-frame wire glitches.
- **Wire Output & Idle State (`tx_serial_out`):**
  - **Idle Hold (`tx_frame_busy == 0`):** `tx_serial_out` is registered high (`1'b1`), presenting standard idle mark on the serial wire. Microcode manual shifts executed while no frame is active do not disturb the wire (`tx_serial_out` remains `1'b1`).
  - **Active Frame Presentation (`tx_frame_busy == 1`):**
    - **LSB-First (`dir = 0` / Right shift):** The wire continuously presents the least-significant bit of the shift register (`tx_shift_reg[0]`). Each shift step shifts right (`{1'b0, tx_shift_reg[31:1]}`), placing the next bit onto `tx_shift_reg[0]` and registering it onto `tx_serial_out`. Between shift strobes, the wire solidly holds this bit.
    - **MSB-First (`dir = 1` / Left shift):** The wire continuously presents the most-significant bit of the shift register (`tx_shift_reg[31]`). Each shift step shifts left (`{tx_shift_reg[30:0], 1'b0}`), placing the next bit onto `tx_shift_reg[31]` and registering it onto `tx_serial_out`. Between shift strobes, the wire solidly holds this bit.
  - **Terminal Bit & Clean Stop:** On the terminal shift step (`tx_bit_cnt <= 1`), the transmission completes: `tx_frame_done` strobes for 1 cycle, `tx_frame_busy` drops low, and `tx_serial_out` synchronously returns to `1'b1` without trailing zeros or glitching onto the wire. The serializer exports `tx_last_bit` (`tx_bit_cnt <= 1`, the final bit is on the wire) to SBB-04, so that the CPHA = 1 SPI clock makes no edge at the terminal shift step ([SBB-04.md](SBB-04.md) §1.7).
- **Programmable Bit Length:** Hardware 5-bit down-counter configured via `CSR_TX_FRAME_LEN` ($1\dots 32$ bits, e.g. 10 bits for UART 8N1 including start and stop bits).
- **TX Status Flags:** Continuously emits:
  - `TX_FRAME_BUSY`: Active-high while transmission is in progress; drops low when the frame completes.
  - `TX_FRAME_DONE`: Single-cycle strobe asserted on the terminal bit transition.

### 1.2 32-Bit RX Deserializer & Start-Edge Phase Synchronizer (~260 standard cells)
- **Independent Shift Storage:** Dedicated 32-bit shift register completely independent of the TX datapath, accepting serial data from the physical pin selected by `CSR_DESER_IN_PIN`.
- **Automatic Start-Edge Detector:** When armed by microcode or CSR (`CSR_RX_SHIFTER_CTRL.auto_arm = 1`), hardware edge-detection logic monitors the incoming RX line for a falling edge (UART start bit):
  1. On the falling edge, hardware automatically arms Timer 1 with an initial half-bit delay:
     $$T_{1/2} = \left\lfloor \frac{N}{2} \right\rfloor$$
  2. Upon Timer 1 expiration at mid-bit, the start bit is verified. If the line is still low, Timer 1 is automatically reloaded with the full-bit period $N$. If the line has returned high (false start / glitch), the deserializer aborts, Timer 1 is halted, the bit counter is cleared, and the edge detector re-arms automatically without sequencer involvement.
  3. Timer 1 then clocks the RX deserializer at the center of each incoming bit cell, achieving optimal sample margin with zero phase coupling to the TX clock.
- **Holding Register & Sticky Completion Flag:** On the terminal bit the deserialized word is copied into a 32-bit RX holding register and the **sticky** `RX_FRAME_DONE` flag is set. The shift register is then free to receive the next frame immediately, so back-to-back frames do not corrupt an unread word. The flag is cleared by `RX_FIFO_PUSH` (or by the hardware auto-push below). If a further frame completes while `RX_FRAME_DONE` is still set, the holding register is preserved and `RX_OVERRUN` (`CSR_DMA_STATUS[6]`) is latched.
- **Hardware Auto-Push (`CSR_RX_SHIFTER_CTRL[4]`):** When set, the holding word is pushed into the RX FIFO by hardware on the same cycle `RX_FRAME_DONE` is raised (subject to `RX_FIFO_FULL`, which raises `RX_OVERRUN` instead). In this mode microcode never touches the RX path; the deserializer behaves as a conventional UART/SPI receive peripheral and the sequencer only needs to service the FIFO/DMA side. `RX_FIFO_PUSH` remains available as the manual override when the bit is clear.
- **Payload Alignment & Clean Start:** The RX shift register is cleared when a frame starts (on start-bit confirmation in auto-arm mode, or with the first sampled bit otherwise), so no bits from a previous frame survive. The delivered word is right-aligned for **any** payload length 1–32: MSB-first reception lands the payload in `[N-1:0]` directly; LSB-first reception shifts the accumulated `[31:32-N]` down by `32-N`. N = `CSR_RX_FRAME_LEN` in synchronous modes, `CSR_RX_FRAME_LEN - 1` with auto-arm (start bit not stored) and `CSR_RX_FRAME_LEN - 2` with the framing check (stop bit verified, not stored): 8N1 delivers the data byte in `[7:0]`, 7N1 the seven data bits in `[6:0]`, 8N2 nine bits in `[8:0]` (data plus the first stop bit).
- **Sampled-Bit Output for CRC:** Each sampled data bit is registered together with the sample pulse (`rx_sampled_bit`, `rx_sample_pulse`) so the CRC engine's RX auto-step consumes the value that was actually captured, correct down to one clock per bit.
- **Framing Check (`CSR_RX_SHIFTER_CTRL[5]`):** When set, the final bit of each frame (the UART stop bit) must sample as `1`; otherwise `RX_FRAMING_ERR` (`CSR_CORE_STATUS[3]`) is latched and the `Error` interrupt source is raised. The word is still delivered so firmware can inspect it.
- **Last-Word Bit Count (`rx_last_bit_cnt[5:0]`):** On every completed or aborted/flushed word, the deserializer latches the exact number of payload bits received (`1..32`) into `rx_last_bit_cnt[5:0]` and exports it to SBB-07 for packaging into `LAST_WORD_BITS[7:0]` of the Layer 1 frame status word pushed via `CSR_PUSH_RX_STATUS` (`0x1F`).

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
- **Width (`CSR_CRC_CONFIG[4:0]`, width-1):** Any width from 1 to 32 bits. The polynomial is given without the implicit top term.
- **Seed (`CSR_CRC_SEED_B0..B3`, 32 bits):** Programmed initial seed value.
- **Output options (`CSR_CRC_CONFIG[7:6]`):** `[6]` reflects `crc_out` within the configured width (correct for every width 1..32), `[7]` inverts all bits of `crc_out` (final XOR of all ones). Input reflection comes from the shift direction (`SHIFT_DIR`), so `[5]` has no effect. The engine is verified at every width against CRC-catalogue check values (`tb_sbb01_crc_widths`, vectors from `tests/oracles/gen_crc_width_vectors.py`). A final XOR other than all-ones or zero is not supported. Output reflection is held in a second register that mirrors the CRC bit-reversed (updated by the same steps and loaded by `CRC_RESET`), which keeps the bit-reversal logic off the TX shifter load path; the width, polynomial and seed CSRs must therefore not change between `CRC_RESET` and use of the result.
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
| `[46]` | `SHIFT_LOAD`| 1 bit | Parallel loads 32-bit word from TX FIFO into TX serializer (does not pop; see `TX_FIFO_POP`). |
| `[45]` | `CRC_EN` | 1 bit | Advances Galois LFSR by one serial bit position. |
| `[44]` | `CRC_RESET` | 1 bit | Resets CRC accumulator register to the seed value in `CSR_CRC_SEED_B0..B3`. |

**Word chaining (`CSR_TX_SHIFTER_CTRL[7:6]`) and in-flight CRC/tail chaining (`CSR_TX_FRAME_LEN[7:6]`).** Frames longer than 32 bits (CAN, USB data packets) need one continuous bit stream. In chain mode (`CSR_TX_SHIFTER_CTRL[6] = 1`) a `SHIFT_LOAD` while an autonomous frame is busy does not restart the shifter: it fills a next-word register with the FIFO word and the current `CSR_TX_FRAME_LEN`, so every chained word can have its own length. When the current word's last bit ends and the register is full, the next word's first bit goes out on that same strobe; the frame stays busy, `TX_FRAME_DONE` does not pulse, the CRC auto-step and the SBB-02 stuff run, NRZI level and Manchester phase carry on. `COND_TX_FRAME_DONE` reports "next-word register full" in this mode. **Automatic FIFO word chaining (`CSR_TX_SHIFTER_CTRL[7] = 1`, `tx_auto_fifo_chain`):** when both `[7]` and `[6]` are set during the data phase of an active frame (`tx_data_phase = 1`, `arb_lost = 0`), whenever `tx_bit_cnt == 1`, the next-word holding register is empty, and the TX FIFO is non-empty, the serializer automatically loads the next 32-bit word from `tx_fifo_head` into the holding register and pulses `auto_tx_pop` (keeping SBB-02 `stuff_en` active across the boundary) without microcode issuing `SHIFT_LOAD`. **CRC append:** a chained `SHIFT_LOAD` with `CSR_TX_SHIFTER_CTRL[4]` = 1 queues the CRC itself instead of a FIFO word (no `TX_FIFO_POP` needed). In addition, microcode can trigger **in-flight CRC and tail chaining via `CSR_TX_FRAME_LEN` (`0x11`) writes with `imm[7] = 1`** (which do not overwrite the stored 5-bit `csr_tx_frame_len` register):
- `imm[7:6] = 2'b10` (`tx_crc_chain_req`, e.g. `0x8F` or `0x9F`): queues the hardware CRC (`crc_out`) of length `imm[3:0]` (`1..15` bits; `0` = 32 bits), clears `tx_data_phase` (stopping `tx_auto_fifo_chain`), and truncates the currently shifting payload word (`tx_bit_cnt <= 1`, or transfers immediately if issued on the shift strobe). When `imm[4] = 1` (`0x9F`), the request is gated on `!rx_sampled_bit` (firing only when the last sampled bit is `0`, e.g. `DLC[0] == 0`).
- `imm[7:6] = 2'b11` (`tx_tail_chain_req`, e.g. `0xCA`): queues an unstuffed all-ones tail word (`32'hFFFF_FFFF`, `stuff_en = 0`) of length `imm[3:0]` (`1..15` bits; `0` = 32 bits) into the holding register to follow the CRC word seamlessly.

The last data bit's CRC step can fall on the transfer strobe itself (TX auto-step), so the first CRC bit comes from the CRC engine's next-state bit 0 (`crc_app0` / `crc_app_rev0`, a short path built from the mirror register's bit 0 and a registered polynomial top bit, because it feeds the SBB-02 stuffer look-ahead in the same cycle), and the whole CRC word is reloaded into the shift register one cycle later (`crc_fix`), when the LFSR holds its final value. This needs a bit time of at least 2 clocks. Only the strobe-driven auto-steps (TX or RX) are folded into the first bit; a microcode CRC step (bit 45) on the transfer cycle is not, since it would put the microcode SRAM read on the path into the stuffer. `tb_proto_core` Tests 16 (RX step, LSB first, CAN), 16B (TX step, CAN) and 16C (TX step, MSB first, CRC-8) check the wire bit-exact. With LSB-first shifting the CRC goes out from `crc_out[0]`, so MSB-first CRCs (CAN) use the output reflection (`CSR_CRC_CONFIG[6]`); with MSB-first shifting the CRC goes out left-aligned, most significant bit first. The appended CRC word is not stepped into the CRC. For CAN the CRC can be stepped either by TX (`CSR_TX_SHIFTER_CTRL[5]`) or on the RX side (`CSR_RX_SHIFTER_CTRL[6]`, stuff bits already removed), with microcode issuing `CRC_RESET` at SOF. Generic gate count (yosys, `abc -g` simple gates): the CRC engine grows from 991 to 1,162 cells (`crc_out_rev` and the first-bit path), the serializer from 1,116 to 1,212 (CRC select, reload). A `SHIFT_LOAD` on the very strobe that ends an unchained word starts a new frame, as without chaining. SBB-02 and SBB-04 see only frame-starting loads (`tx_frame_start`), so a chained word does not clear `ARB_LOST` or restart the SPI clock phase. Cost: 39 flops (word, length, flag), about 100 generic cells.

**RX stream (`CSR_STUFFER_CONFIG[7]`).** In streaming (clocked, non-auto-arm) mode the deserializer normally halts Timer 1 after each word; in stream mode it keeps Timer 1 running, so the next word is sampled on the next bit without a gap.

**SBB-02 hooks (see [SBB-02.md](SBB-02.md)):** the serializer takes `stuff_insert`/`stuff_bit`/`tx_prev_stuff` from the bit-stuffer. On a stuff bit it holds the shift register and bit counter for one bit period, and the CRC auto-step (`tx_shift_strobe`) is suppressed for the following strobe so stuff bits never enter the CRC. It exports `tx_ev_any/auto/term` and `tx_next_out` to the stuffer. The deserializer samples a decoded bit and strobe (`rx_data_in`/`rx_strobe_in`) from the SBB-02 RX chain (a combinational pass-through when SBB-02 is off), and honours `rx_abort` (Manchester sync loss) by returning to IDLE and dropping the partial word.

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **32-Bit TX Serializer & Logarithmic Shifter** | ~350 cells | 5-stage 2:1 mux array across 32 bit-slices plus load logic. |
| **32-Bit RX Deserializer, Holding Register & Bit Counter** | ~230 cells | 32 shift flip-flops, 32 holding flip-flops, 5-bit bit counter, auto-push and framing-check logic. |
| **Start-Edge Detector & Clock Multiplexers** | ~80 cells | Glitch-free clock muxes, edge flip-flops, and Timer 1 trigger logic. |
| **Dynamic Bit-Reversal Matrix** | ~100 cells | Wiring crossbar plus 32 2:1 selection muxes. |
| **Programmable 32-Bit Galois LFSR** | ~250 cells | 32 flip-flops, 32 XOR gates, 32 mask AND gates. |
| **32-Bit Expected Residue Comparator**| ~100 cells | 32-bit XOR/XNOR comparator against `CSR_CRC_EXPECT_B0..B3`. |
| **HFT 16-Bit Symbol Hash Comparator** | ~60 cells | 16-bit comparator against `CSR_HFT_HASH_LO/HI`. |
| **TX CRC append (`crc_out_rev`, first-bit path, chain CRC select and reload)** | +~270 gates | Generic yosys with simple gates: Galois CRC 991 → 1,162, TX serializer 1,116 → 1,212. Not yet in the IHP total below; the ninth harden will report it. |
| **TOTAL FOR SBB-01** | **~2,270 cells (2,265 synthesized)** | **Occupies 2 Tiny Tapeout tiles (~49% density across 2 tiles, 28,848 µm²).** |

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
