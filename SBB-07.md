# SBB-07: DPU Bridge, Host Interface & CSR Subsystem

> **Document Status:** Technical Architecture Baseline (Release 2.2)  
> **Assigned Tile Footprint:** 1–2 Tiles (~680 equivalent standard cells)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-04.md](SBB-04.md), [SBB-06.md](SBB-06.md), [SBB-08.md](SBB-08.md), [docs/reviews/REVIEW-2.md](docs/reviews/REVIEW-2.md)  

---

## 1. Executive Summary & Architectural Role

`SBB-07` provides the control-plane interface between the ASIC data-plane engine-lets and the companion RP2040/RP2350 microcontroller executing Embassy async Rust.

### Core Functional Responsibilities:
1. **Collision-Free Host Bus Protocol:** A framed 6-bit nibble protocol over `ui_in[5:0]` and `uo_out[5:0]` with dedicated control lines (`HOST_STROBE`, `HOST_CMD_DATA_N`, `HOST_DREQ`, `IRQ_LINE`).
2. **On-Chip SRAM Bootloader (Halt Mode):** Loads 256×64 microcode words into the SRAM macro while the core is halted (`CSR_CORE_CTRL.run = 0`), avoiding reset-state circuit violations.
3. **Comprehensive 32-Register CSR Map:** Memory-mapped registers (`0x00`–`0x1F`) configuring crossbar routing, shifter clock sources, programmable Galois CRC polynomials, 32-bit expected residues, and stuffer parameters.
4. **RP2040 PIO-Assisted DMA Flow Control:** Dedicated hardware flow control line `uo_out[6]` (`HOST_DREQ`) sampled by an RP2040 PIO state machine to pace DMA descriptor rings without CPU polling.

---

## 2. Tiny Tapeout Pinout & Formal Host Bus Protocol

To completely resolve pin multiplexing collisions ([docs/reviews/REVIEW-2.md](docs/reviews/REVIEW-2.md) §REV2-05), `SBB-07` partitions the 24 pad-ring pins as follows:

```
+-------------------------------------------------------------------------------+
|                      HOST BUS PIN DEFINITIONS & FRAMING                       |
|                                                                               |
|  Host RP2040 (PIO + DMA)                           ASIC Pad Frame             |
|  +---------------------------------------+         +-----------------------+  |
|  | HOST_STROBE (Transaction Strobe)      | ======> | ui_in[7]              |  |
|  | HOST_CMD_DATA_N (1=Addr/Cmd, 0=Data)  | ======> | ui_in[6]              |  |
|  | HOST_PAYLOAD[5:0] (Nibble Channel)    | ======> | ui_in[5:0]            |  |
|  | IRQ_LINE (Edge Interrupt for Embassy) | <====== | uo_out[7]             |  |
|  | HOST_DREQ (Dedicated DMA Flow Ready) | <====== | uo_out[6]             |  |
|  | ASIC_DATA_OUT[5:0] (Read Data Stream) | <====== | uo_out[5:0]           |  |
|  | Host Reference Clock (40/48/50 MHz)   | ======> | clk                   |  |
|  | Active-Low Hardware Reset             | ======> | rst_n                 |  |
|  +---------------------------------------+         +-----------------------+  |
+-------------------------------------------------------------------------------+
```

### 2.1 Nibble-Serial Transaction Framing:
All transfers across the 6-bit data channel (`HOST_PAYLOAD[5:0]` and `ASIC_DATA_OUT[5:0]`) are formatted as 4-bit nibbles:
- `PAYLOAD[3:0]`: Carries the 4-bit data nibble.
- `PAYLOAD[5:4]`: Carries the nibble index tag: `00` = Low Nibble [3:0], `01` = High Nibble [7:4].
- **Byte Transfer (2 Beats):**
  - Beat 1: Low nibble [3:0] with tag `00`.
  - Beat 2: High nibble [7:4] with tag `01`.
- **32-Bit Word Transfer (8 Beats):** Transferred sequentially as 4 byte transactions, advancing the FIFO upon the 8th beat.

### 2.2 RP2040 PIO DMA Pacing (`HOST_DREQ`):
- `uo_out[6]` is a **dedicated flow-control line (`HOST_DREQ`)**, completely separated from data bits `uo_out[5:0]`.
- For TX: `HOST_DREQ = 1` indicates the TX FIFO is not full.
- For RX: `HOST_DREQ = 1` indicates the RX FIFO has valid data.
- The RP2040 PIO state machine samples `HOST_DREQ` and asserts internal DMA pacing strobes with zero CPU cycles.

---

## 3. Microcode Bootloader Protocol (Halt Mode)

Bootloading operates cleanly within standard reset semantics:
1. **Power-On Reset:** System reset is asserted (`rst_n = 0`), resetting all registers.
2. **Release Reset into Halt Mode:** `rst_n` transitions to `1`. The core boots with `CSR_CORE_CTRL.run = 0` (Execution Halted, PC = 0).
3. **SRAM Loading:**
   - Host presents microcode write command: `HOST_CMD_DATA_N = 1, PAYLOAD = {WRITE_SRAM, TARGET_PC[7:0]}` (2 beats).
   - Host streams 16 nibble beats (8 bytes / 64 bits total) into `ui_in[5:0]`.
   - `SBB-07` asserts SRAM macro write enable (`WE = 1`), latching the 64-bit word into the `256x64` macro.
4. **Execution Start:** When loading completes, the host writes `1` to `CSR_CORE_CTRL.run`, releasing the sequencer to execute from PC = 0.

---

## 4. Enumerated 32-Register CSR Memory Map

| Address | Register Name | Access | Width | Description & Bitfield Assignments |
|---|---|---|---|---|
| `0x00` | `CSR_CORE_CTRL` | R/W | 8 bits | `[0]`: Core Run (`1`=Execute, `0`=Halt), `[1]`: Single-Step, `[2]`: Debug Halt. |
| `0x01` | `CSR_TIMER0_RELOAD_LO` | R/W | 8 bits | Timer 0 integer reload low byte [7:0] ($N$). |
| `0x02` | `CSR_TIMER0_RELOAD_HI` | R/W | 8 bits | Timer 0 integer reload high byte [15:8]. |
| `0x03` | `CSR_TIMER1_RELOAD_LO` | R/W | 8 bits | Timer 1 (timeout) reload low byte [7:0]. |
| `0x04` | `CSR_TIMER1_RELOAD_HI` | R/W | 8 bits | Timer 1 (timeout) reload high byte [15:8]. |
| `0x05` | `CSR_PRESCALER_DIV` | R/W | 8 bits | Clock divider: `/1, /2, /4, /8, /16, /32, /64, /128`. |
| `0x06` | `CSR_FRACTIONAL_ACC`| R/W | 8 bits | Additive Fractional-N baud step ($F$). Period = $N + F/256$. |
| `0x07` | `CSR_SHIFTER_CONFIG`| R/W | 8 bits | `[1:0]`: `SHIFT_CLK_SEL` (`00`=Microcode, `01`=Timer0, `10`=Timer1, `11`=External Pin). |
| `0x08` | `CSR_CRC_CONFIG` | R/W | 8 bits | `[4:0]`: CRC width (1 to 32 bits), `[5]`: Reflect-In, `[6]`: Reflect-Out, `[7]`: Invert. |
| `0x09` | `CSR_CRC_POLY_B0` | R/W | 8 bits | Programmable Galois CRC polynomial bits [7:0]. |
| `0x0A` | `CSR_CRC_POLY_B1..B3`| R/W | 24 bits| Banked writes to CRC polynomial bits [31:8]. |
| `0x0B` | `CSR_CRC_EXPECT_B0..B3`| R/W | 32 bits| Banked writes to expected 32-bit residue (e.g. `0x800D`, `0xC704DD7B`). |
| `0x0C` | `CSR_CRC_SEED_B0..B3` | R/W | 32 bits| Banked writes to initial 32-bit CRC seed value. |
| `0x0D` | `CSR_STUFFER_CONFIG`| R/W | 8 bits | `[3:0]`: Run-length threshold (1–15 bits), `[4]`: Stuff polarity. |
| `0x0E` | `CSR_LINE_MOD_CONFIG`| R/W | 8 bits | `[1:0]`: Modulation (`00`=NRZ, `01`=NRZI, `10`=Manchester), `[2]`: Manchester polarity (`0`=IEEE 802.3, `1`=Inverted). |
| `0x0F` | `CSR_CH0_OUT_SRC` | R/W | 8 bits | Channel 0 output source: `0`=Literal, `1`=Shifter, `2`=LineCoder, `3`=TimerStrobe, `4`=Glitch. |
| `0x10` | `CSR_CH1_OUT_SRC` | R/W | 8 bits | Channel 1 (Clock) output source. |
| `0x11` | `CSR_CH2_OUT_SRC` | R/W | 8 bits | Channel 2 (Chip Select / Control) output source. |
| `0x12` | `CSR_CH3_OUT_SRC` | R/W | 8 bits | Channel 3 (Auxiliary / Glitch) output source. |
| `0x13` | `CSR_IO_CROSSBAR_MAP`| R/W | 8 bits | Maps logical channels [3:0] to physical `uio[7:0]` pins. |
| `0x14` | `CSR_PIN_INPUT_SEL` | R/W | 8 bits | `[2:0]`: `DESER_IN_PIN` (shifter input), `[5:3]`: `COND_PIN_SEL` (branch condition pin). |
| `0x15` | `CSR_IO_GLITCH_SYNC`| R/W | 8 bits | `[1:0]`: Glitch filter depth (0, 2, 4, 8 cycles), `[2]`: Synchronizer stages (2 or 3). |
| `0x16` | `CSR_TX_WATERMARK` | R/W | 8 bits | TX FIFO DREQ trigger threshold (0 or 1 words). |
| `0x17` | `CSR_RX_WATERMARK` | R/W | 8 bits | RX FIFO DREQ trigger threshold (1 or 2 words). |
| `0x18` | `CSR_IRQ_MASK` | R/W | 8 bits | `[0]`: TX Empty, `[1]`: RX Full, `[2]`: Frame Complete, `[3]`: Error/Stuff Trap. |
| `0x19` | `CSR_IRQ_STATUS` | R/Clr | 8 bits | Latched interrupt status flags (write 1 to clear). |
| `0x1A` | `CSR_HFT_HASH_LO/HI`| R/W | 16 bits| HFT symbol hash match ID. |
| `0x1B` | `CSR_TIMESTAMP_B0..B3`| RO | 32 bits| Banked read of captured 32-bit hardware timestamp. |
| `0x1C` | `CSR_GLITCH_WIDTH` | R/W | 8 bits | Glitch pulse width in clock cycles (1 to 255 cycles). |
| `0x1D` | `CSR_GLITCH_TRIGGER`| R/W | 8 bits | Protocol state index arming the glitch strobe. |
| `0x1E` | `CSR_TRAP_VECTOR` | R/W | 8 bits | Program Counter address loaded upon exception trap. |
| `0x1F` | `CSR_CHIP_ID_REV` | RO | 8 bits | Silicon ID signature: reads `0x51` (Protocol Emulator v2.2). |

---

## 5. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **Host Bus Framing & Nibble Logic** | ~200 cells | Shift register, command/address decoder, strobe state machine. |
| **32-Entry CSR Register Bank** | ~360 cells | 32 byte registers with read/write multiplexer trees. |
| **Dedicated DREQ & IRQ Router** | ~120 cells | Dedicated flow control latch, edge-triggered interrupt circuit. |
| **TOTAL FOR SBB-07** | **~680 cells** | **Comfortably fits in 1 Tiny Tapeout tile (<70% density).** |

---

## 6. Formal Verification Invariants

```systemverilog
// Dedicated HOST_DREQ assertion corresponds strictly to FIFO availability:
assert property (@(posedge clk) (host_dreq == (!tx_fifo_full || !rx_fifo_empty)));

// Host DMA handshake assumption (modeled as ASSUME, not ASSERT):
assume property (@(posedge clk) host_dreq |-> strong(##[1:32] host_strobe));
```
