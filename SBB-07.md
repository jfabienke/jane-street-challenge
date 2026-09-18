# SBB-07: DPU Bridge, Host Interface & CSR Subsystem

> **Document Status:** Technical Architecture Baseline (Release 2.1)  
> **Assigned Tile Footprint:** 1–2 Tiles (~600 equivalent standard cells)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-06.md](SBB-06.md), [SBB-08.md](SBB-08.md), [REVIEW.md](REVIEW.md)  

---

## 1. Executive Summary & Architectural Role

`SBB-07` acts as the physical and logical control-plane bridge between the ASIC data-plane engine-lets and the companion RP2040/RP2350 microcontroller executing Embassy async Rust.

### Core Functional Responsibilities:
1. **Host Bus Transaction Protocol:** A robust, framed byte-serial protocol over the 8-bit `ui_in` and 7-bit `uo_out` harness pins.
2. **On-Chip SRAM Bootloader:** Enables loading microcode images into the 256×64 SRAM macro via `ui_in` while the core sequencer is held in reset (`rst_n = 0`).
3. **Enumerated 32-Register CSR Map:** A memory-mapped register space (`0x00`–`0x1F`) configuring static protocol parameters, baud rates, programmable CRC polynomials, stuffer thresholds, and crossbars.
4. **Hardware DMA Pacing via RP2040 PIO:** Interfacing with a dedicated PIO state machine on the RP2040 to generate hardware DMA request (`DREQ`) handshakes and stream payload words with zero CPU intervention.
5. **Edge-Triggered Interrupt Signaling:** Driving `uo_out[7]` (`IRQ_LINE`) to immediately wake waiting Embassy async tasks upon frame completion or hardware exceptions.

---

## 2. Tiny Tapeout Pinout & Formal Host Bus Protocol

To avoid ambiguous signal multiplexing, `SBB-07` defines a structured transaction protocol across the Tiny Tapeout pad frame:

```
+-------------------------------------------------------------------------------+
|                      HOST BUS PIN DEFINITIONS & FRAMING                       |
|                                                                               |
|  Host RP2040 (PIO + DMA)                           ASIC Pad Frame             |
|  +---------------------------------------+         +-----------------------+  |
|  | HOST_STROBE (Transaction Valid)       | ======> | ui_in[7]              |  |
|  | HOST_CMD_DATA_N (1=Addr/Cmd, 0=Data)  | ======> | ui_in[6]              |  |
|  | HOST_PAYLOAD[5:0] (Data Nibbles)      | ======> | ui_in[5:0]            |  |
|  | ASIC_DATA_OUT[6:0] (Telemetry/RX Stream)| <==== | uo_out[6:0]           |  |
|  | IRQ_LINE (Edge Interrupt for Embassy) | <====== | uo_out[7]             |  |
|  | Host Reference Clock (48/50 MHz)      | ======> | clk                   |  |
|  | Active-Low Hardware Reset             | ======> | rst_n                 |  |
|  +---------------------------------------+         +-----------------------+  |
+-------------------------------------------------------------------------------+
```

### 2.1 Transaction Types:
1. **CSR Register Write (2 Beats):**
   - Beat 1: `HOST_STROBE=1, HOST_CMD_DATA_N=1, HOST_PAYLOAD[5:0] = {WRITE_OP (1b), CSR_ADDR[4:0] (5b)}`.
   - Beat 2: `HOST_STROBE=1, HOST_CMD_DATA_N=0, HOST_PAYLOAD[5:0] = DATA[7:0]` (transferred as 2 nibble beats).
2. **TX FIFO Burst Write:**
   - Sequential data bytes written into the TX FIFO with `HOST_CMD_DATA_N = 0`.
3. **RX FIFO Burst Read:**
   - Host asserts read request; ASIC presents head word of RX FIFO on `uo_out[6:0]`.

### 2.2 RP2040 PIO-Assisted DMA Handshake:
The RP2040's DMA controller cannot directly monitor raw external GPIO edge transitions. The companion firmware utilizes an ultra-compact **PIO state machine** (running in 4 instructions on the RP2040) that:
1. Samples ASIC FIFO watermark status on `uo_out[6]`.
2. Asserts internal DMA `DREQ` whenever the ASIC indicates FIFO room.
3. Automatically serializes 32-bit DMA burst words into the `ui_in` bus protocol.

---

## 3. Microcode Bootloader Protocol (`rst_n = 0`)

When the system reset line is asserted low (`rst_n = 0`), the ASIC execution core is halted, and `SBB-07` reconfigures `ui_in` into **Microcode Bootload Mode**:

1. **Host Action:** The RP2040 presents the 8-bit microcode target address ($0\dots 255$) on `ui_in` with `HOST_STROBE = 1`.
2. **Data Streaming:** The RP2040 streams 8 sequential bytes (64 bits total) per instruction word into an internal holding latch.
3. **SRAM Write Cycle:** `SBB-07` asserts the synchronous SRAM macro write enable (`WE = 1`) and address bus, latching the 64-bit microcode word into the `256x64` macro.
4. **Boot Completion:** After loading all microcode instructions, the host releases `rst_n = 1`. The core begins fetching instruction 0 from SRAM with zero bus contention.

---

## 4. Enumerated 32-Register CSR Memory Map

All static configuration registers are mapped into a 32-entry address space (`0x00`–`0x1F`), accessible by the host over `ui_in` or by internal microcode via the `CSR_ADDR` and `IMM` fields:

| Address | Register Name | Access | Width | Description & Bitfields |
|---|---|---|---|---|
| `0x00` | `CSR_CORE_CTRL` | R/W | 8 bits | `[0]`: Core Enable/Run, `[1]`: Single-Step Strobe, `[2]`: Debug Halt, `[7:3]`: Reserved. |
| `0x01` | `CSR_TIMER0_RELOAD_LO` | R/W | 8 bits | Timer 0 reload value low byte [7:0]. |
| `0x02` | `CSR_TIMER0_RELOAD_HI` | R/W | 8 bits | Timer 0 reload value high byte [15:8]. |
| `0x03` | `CSR_TIMER1_RELOAD_LO` | R/W | 8 bits | Timer 1 (timeout) reload value low byte [7:0]. |
| `0x04` | `CSR_TIMER1_RELOAD_HI` | R/W | 8 bits | Timer 1 (timeout) reload value high byte [15:8]. |
| `0x05` | `CSR_PRESCALER_DIV` | R/W | 8 bits | Clock divider: `/1, /2, /4, /8, /16, /32, /64, /128`. |
| `0x06` | `CSR_FRACTIONAL_ACC`| R/W | 8 bits | Fractional-N baud accumulator phase step value. |
| `0x07` | `CSR_CRC_POLY_B0` | R/W | 8 bits | Programmable Galois CRC polynomial bits [7:0]. |
| `0x08` | `CSR_CRC_POLY_B1` | R/W | 8 bits | Programmable Galois CRC polynomial bits [15:8]. |
| `0x09` | `CSR_CRC_POLY_B2` | R/W | 8 bits | Programmable Galois CRC polynomial bits [23:16]. |
| `0x0A` | `CSR_CRC_POLY_B3` | R/W | 8 bits | Programmable Galois CRC polynomial bits [31:24]. |
| `0x0B` | `CSR_CRC_CONFIG` | R/W | 8 bits | `[4:0]`: CRC width (1 to 32 bits), `[5]`: Reflect-In, `[6]`: Reflect-Out, `[7]`: Invert. |
| `0x0C` | `CSR_CRC_SEED_LO` | R/W | 8 bits | Initial CRC seed low byte [7:0]. |
| `0x0D` | `CSR_CRC_SEED_HI` | R/W | 8 bits | Initial CRC seed high byte [15:8]. |
| `0x0E` | `CSR_STUFFER_CONFIG`| R/W | 8 bits | `[3:0]`: Run-length threshold (1–15 bits), `[4]`: Stuff polarity, `[5]`: Invert stuffing rule. |
| `0x0F` | `CSR_LINE_MOD_CONFIG`| R/W | 8 bits | `[1:0]`: Modulation (`00`=NRZ, `01`=NRZI, `10`=Manchester), `[2]`: Manchester polarity. |
| `0x10` | `CSR_IO_CROSSBAR_CH0`| R/W | 8 bits | `[2:0]`: Physical `uio` pin mapped to Logical Ch0 (Serial Data Out/In). |
| `0x11` | `CSR_IO_CROSSBAR_CH1`| R/W | 8 bits | `[2:0]`: Physical `uio` pin mapped to Logical Ch1 (Clock / SCL Out/In). |
| `0x12` | `CSR_IO_CROSSBAR_CH2`| R/W | 8 bits | `[2:0]`: Physical `uio` pin mapped to Logical Ch2 (Chip Select / OE). |
| `0x13` | `CSR_IO_CROSSBAR_CH3`| R/W | 8 bits | `[2:0]`: Physical `uio` pin mapped to Logical Ch3 (Auxiliary). |
| `0x14` | `CSR_IO_GLITCH_CFG` | R/W | 8 bits | `[1:0]`: Glitch filter duration (`00`=Bypass, `01`=2 cycles, `10`=4 cycles, `11`=8 cycles). |
| `0x15` | `CSR_IO_SYNC_STAGES` | R/W | 8 bits | `[0]`: Synchronizer depth (`0`=2 DFF stages, `1`=3 DFF stages). |
| `0x16` | `CSR_TX_FIFO_WATERMARK`| R/W | 8 bits | TX FIFO watermark trigger threshold (0, 1, or 2 words). |
| `0x17` | `CSR_RX_FIFO_WATERMARK`| R/W | 8 bits | RX FIFO watermark trigger threshold (1 or 2 words). |
| `0x18` | `CSR_IRQ_MASK` | R/W | 8 bits | `[0]`: TX Empty, `[1]`: RX Full, `[2]`: Frame Complete, `[3]`: Error/Stuff Trap. |
| `0x19` | `CSR_IRQ_STATUS` | R/Clr | 8 bits | Latched interrupt status flags (write 1 to clear). |
| `0x1A` | `CSR_DMA_CTRL` | R/W | 8 bits | `[1:0]`: Burst mode (`00`=Single, `01`=Burst-2, `10`=Burst-4), `[2]`: Auto-flush. |
| `0x1B` | `CSR_HFT_HASH_LO` | R/W | 8 bits | HFT Order Book symbol match hash low byte [7:0]. |
| `0x1C` | `CSR_HFT_HASH_HI` | R/W | 8 bits | HFT Order Book symbol match hash high byte [15:8]. |
| `0x1D` | `CSR_GLITCH_WIDTH` | R/W | 8 bits | Glitch pulse width in clock cycles (down to 1 cycle / 20 ns). |
| `0x1E` | `CSR_GLITCH_TRIGGER`| R/W | 8 bits | Protocol state index that arms the hardware glitch strobe. |
| `0x1F` | `CSR_CHIP_ID_REV` | RO | 8 bits | Hardware identification signature: reads `0x50` ('P' for Protocol ASIC v2). |

---

## 5. Logic Element & Area Breakdown

| Sub-Component | Estimated Standard Cells | Implementation Details |
|---|---|---|
| **Host Bus Framing & Deserializer** | ~180 cells | Shift register, command/address decoder, strobe state machine. |
| **32-Entry CSR Register Bank** | ~320 cells | 32 byte registers with read/write multiplexer trees. |
| **DMA Handshake & IRQ Router** | ~100 cells | Edge detector, watermark comparator, interrupt latch. |
| **TOTAL FOR SBB-07** | **~600 cells** | **Comfortably fits in 1 Tiny Tapeout tile (<60% density).** |

---

## 6. Formal Verification & Invariants

```systemverilog
// SVA Invariant on Host Handshake (Host response is an ASSUME, not an ASSERT):
assume property (@(posedge clk) dma_req |-> strong(##[1:32] dma_ack));

// Internal CSR Read/Write Invariant:
assert property (@(posedge clk) (csr_we && (csr_addr == 8'h01)) |-> ##1 (timer0_reload_lo == csr_wdata));
```
