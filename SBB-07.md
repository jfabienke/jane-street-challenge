# SBB-07: DPU Bridge, Host Interface & CSR Subsystem

> **Document Status:** Technical Architecture Baseline (Release 2.4 — Implementation Complete)  
> **Assigned Tile Footprint:** 3–4 Tiles (~2,700 equivalent standard cells, 45,968 µm²)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-04.md](SBB-04.md), [SBB-05.md](SBB-05.md), [SBB-06.md](SBB-06.md), [SBB-08.md](SBB-08.md)  

---

## 1. Executive Summary & Architectural Role

`SBB-07` provides the control-plane interface between the ASIC data-plane engine-lets and the companion RP2040/RP2350 microcontroller executing Embassy async Rust.

### Core Functional Responsibilities:
1. **Collision-Free Host Bus Protocol:** A framed 6-bit nibble protocol over `ui_in[5:0]` and `uo_out[5:0]` with dedicated control lines (`HOST_STROBE`, `HOST_CMD_DATA_N`, `HOST_DREQ`, `IRQ_LINE`).
2. **On-Chip SRAM Bootloader (Halt Mode):** Loads 256×64 microcode words into the SRAM macro while the core is halted (`CSR_CORE_CTRL.run = 0`), guaranteeing clean startup without reset contention.
3. **Full 128-Register Byte-Addressed CSR Map:** Flat byte-addressed memory-mapped registers (`0x00`–`0x7F`) eliminating banking hacks and providing dedicated single-byte addresses for all configuration fields.
4. **RP2040 PIO-Assisted DMA Handshake:** Dedicated hardware flow control line `uo_out[6]` (`HOST_DREQ`) whose direction and watermark semantics are explicitly controlled via `CSR_DMA_CTRL`.

---

## 2. Tiny Tapeout Pinout & Host Bus Protocol

`SBB-07` partitions the 24 pad-ring pins into collision-free functional channels:

```
+-------------------------------------------------------------------------------+
|                      HOST BUS PIN DEFINITIONS & FRAMING                       |
|                                                                               |
|  Host RP2040 (PIO + DMA)                           ASIC Pad Frame             |
|  +---------------------------------------+         +-----------------------+  |
|  | HOST_STROBE (Transaction Strobe)      | ======> | ui_in[7]              |  |
|  | HOST_CMD_DATA_N (1=Addr/Cmd, 0=Data)  | ======> | ui_in[6]              |  |
|  | HOST_PAYLOAD[5:0] (Ingress Nibble)    | ======> | ui_in[5:0]            |  |
|  | IRQ_LINE (Edge Interrupt for Embassy) | <====== | uo_out[7]             |  |
|  | HOST_DREQ (Dedicated DMA Flow Ready)  | <====== | uo_out[6]             |  |
|  | ASIC_DATA_OUT[5:0] (Egress Nibble)    | <====== | uo_out[5:0]           |  |
|  | Host Reference Clock (40/48/50/60 MHz)| ======> | clk                   |  |
|  | Active-Low Hardware Reset             | ======> | rst_n                 |  |
|  +---------------------------------------+         +-----------------------+  |
+-------------------------------------------------------------------------------+
```

### 2.1 Nibble-Serial Transaction Framing
All data transfers across the 6-bit ingress/egress channels (`HOST_PAYLOAD[5:0]` and `ASIC_DATA_OUT[5:0]`) use tagged 4-bit nibbles:
- `PAYLOAD[3:0]`: 4-bit data nibble.
- `PAYLOAD[5:4]`: Nibble index tag: `00` = Low Nibble [3:0], `01` = High Nibble [7:4].
- **Byte Transfer (2 Beats):**
  - Beat 1: Low nibble [3:0] with tag `00`.
  - Beat 2: High nibble [7:4] with tag `01`.

### 2.2 Host Command Header Format (`HOST_CMD_DATA_N = 1`)
When `HOST_CMD_DATA_N = 1`, the first byte transferred defines the operation:
- `ui_in[5]`: `RNW` (`0` = Host Write to ASIC, `1` = Host Read from ASIC).
- `ui_in[4:0]`: Command Type:
  - `00000`: CSR Register Access (`TARGET = CSR_ADDR[6:0]` transferred in beat 2).
  - `00001`: SRAM Microcode Access (`TARGET = PC[7:0]` transferred in beat 2).
  - `00010`: TX FIFO Stream Burst (Host Write only).
  - `00011`: RX FIFO Stream Burst (Host Read only).

### 2.3 Host Read Path & FIFO Advancement
1. **Initiating a Read:** Host asserts `HOST_CMD_DATA_N = 1` with `RNW = 1` and selects CSR address or RX FIFO.
2. **Data Streaming:** Host strobes `ui_in[7]` (`HOST_STROBE`) with `HOST_CMD_DATA_N = 0`. The ASIC output is **registered**: the tagged nibble for a strobe accepted on host-bus edge $k$ is valid on `uo_out[5:0]` from host-bus edge $k+1$ until the next accepted strobe. The PIO program samples with that one-beat offset.
3. **Automatic FIFO Advancement:** When streaming 32-bit words from the RX FIFO (8 nibble beats total), the RX FIFO read pointer advances automatically upon completion of the 8th beat (high nibble of byte 3).

### 2.4 Host Bus Timing (Divided Strobe Rate)
The RP2040 and the ASIC share `clk`, but the Tiny Tapeout pad ring adds up to ~10 ns of clock insertion delay plus pad delays in each direction, so a same-cycle handshake cannot close at 40–60 MHz. The host bus therefore runs at a **divided beat rate**:
- `HOST_STROBE` is held for at least **4 core clock cycles** per beat and is edge-detected inside the ASIC after the 2-stage input synchronizer; payload and command bits must be stable for the whole beat.
- Registered read data on `uo_out[5:0]` is held for the whole following beat.
- At 50 MHz this yields 12.5 M beats/s × 4 data bits = **50 Mbit/s** of host bandwidth in each direction, exceeding every Phase 1–3 protocol's line rate. The divide ratio is a PIO-side parameter and can be reduced once the FPGA + Pico prototype demonstrates margin.

### 2.5 DMA Flow Control & `HOST_DREQ` Semantics
`uo_out[6]` is a **dedicated flow-control line (`HOST_DREQ`)** sampled by the companion MCU PIO state machine. Its semantics are governed strictly by `CSR_DMA_CTRL` (`0x02`):
- **`CSR_DMA_CTRL.DMA_DIR = 0` (Host-to-ASIC / TX Streaming):**
  - `HOST_DREQ` asserts high when the TX FIFO has available space (`!TX_FIFO_FULL` or below programmed watermark).
  - PIO streams words into `ui_in[5:0]` until `HOST_DREQ` deasserts.
- **`CSR_DMA_CTRL.DMA_DIR = 1` (ASIC-to-Host / RX Streaming):**
  - `HOST_DREQ` asserts high when the RX FIFO contains received data (`!RX_FIFO_EMPTY` or at/above programmed watermark).
  - PIO clocks out data from `uo_out[5:0]` until `HOST_DREQ` deasserts.

---

## 3. Microcode Bootloader Protocol (Halt Mode)

Bootloading operates cleanly within standard reset semantics without requiring non-standard reset-hold tricks:
1. **Power-On Reset:** System reset is asserted (`rst_n = 0`), resetting all sequential logic.
2. **Release Reset into Halt Mode:** `rst_n` transitions to `1`. The core enters Halt Mode (`CSR_CORE_CTRL.run = 0`, PC = 0).
3. **SRAM Loading:**
   - Host presents SRAM write command: `HOST_CMD_DATA_N = 1, RNW = 0, TYPE = 00001`, followed by `TARGET_PC[7:0]`.
   - Host streams 16 nibble beats (8 bytes / 64 bits total) into `ui_in[5:0]`.
   - `SBB-07` asserts SRAM macro write enable (`WE = 1`), latching the 64-bit word into the `256x64` macro.
4. **CSR Initialization:** Host writes initial static configuration table (`0x00`–`0x7F`) into CSR space.
5. **Execution Start:** When loading completes, the host writes `1` to `CSR_CORE_CTRL.run`, releasing the sequencer to begin autonomous execution from PC = 0.

---

## 4. Flat 128-Register Byte-Addressed CSR Memory Map (`0x00`–`0x7F`)

The microcode ISA provides a full 7-bit address (`CSR_ADDR[6:0]`), allocating a dedicated, non-banked byte address to every configuration register:

| Address | Register Name | Access | Width | Description & Bitfield Assignments |
|---|---|---|---|---|
| `0x00` | `CSR_CORE_CTRL` | R/W | 8 bits | `[0]`: Core Run (`1`=Execute, `0`=Halt), `[1]`: Single-Step, `[2]`: Core Reset. |
| `0x01` | `CSR_CORE_STATUS` | RO | 8 bits | `[0]`: Halted, `[1]`: Trapped, `[2]`: Error, `[7:3]`: Active microcode status. |
| `0x02` | `CSR_DMA_CTRL` | R/W | 8 bits | `[0]`: DMA Enable, `[1]`: Direction (`0`=TX/Host-to-ASIC, `1`=RX/ASIC-to-Host), `[3:2]`: Watermark. |
| `0x03` | `CSR_DMA_STATUS` | RO | 8 bits | `[1:0]`: TX FIFO occupancy, `[3:2]`: RX FIFO occupancy, `[4]`: RX Overrun, `[5]`: TX Underrun, `[6]`: RX Framing Error (sticky, write-1-clear via `CSR_IRQ_STATUS[3]`). |
| `0x04` | `CSR_IRQ_MASK` | R/W | 8 bits | Interrupt enables: `[0]`: TX Empty, `[1]`: RX Ready, `[2]`: Frame Done, `[3]`: Error/Stuff Trap. |
| `0x05` | `CSR_IRQ_STATUS` | R/Clr | 8 bits | Latched interrupt status flags (write 1 to clear). Writing `1` to bit `[3]` (Error/Stuff Trap) is the single error acknowledge: it clears `CSR_DMA_STATUS[4]` (RX overrun), `CSR_DMA_STATUS[6]` (RX framing error) and the sequencer `trapped` flag (`CSR_CORE_STATUS[1]`), which re-enables hardware exception traps (`csr_error_clear` / `trap_ack` strobes to SBB-01 and SBB-03). |
| `0x06` | `CSR_TRAP_VECTOR` | R/W | 8 bits | Program Counter address loaded upon exception trap. |
| `0x07` | `CSR_COND_PIN_SEL` | R/W | 8 bits | `[2:0]`: Physical pin index evaluated by `COND_CODE = Pin High / Pin Low`. |
| `0x08` | `CSR_TIMER0_RELOAD_LO` | R/W | 8 bits | Timer 0 (TX baud pacer) integer reload low byte [7:0] ($N$). |
| `0x09` | `CSR_TIMER0_RELOAD_HI` | R/W | 8 bits | Timer 0 integer reload high byte [15:8]. |
| `0x0A` | `CSR_TIMER0_FRAC` | R/W | 8 bits | Timer 0 additive Fractional-N accumulator step ($F$). Period = $N + F/256$. |
| `0x0B` | `CSR_TIMER1_RELOAD_LO` | R/W | 8 bits | Timer 1 (RX bit clock / watchdog) reload low byte [7:0]. |
| `0x0C` | `CSR_TIMER1_RELOAD_HI` | R/W | 8 bits | Timer 1 reload high byte [15:8]. |
| `0x0D` | `CSR_TIMER1_FRAC` | R/W | 8 bits | Timer 1 Fractional-N step ($F$). |
| `0x0E` | `CSR_TIMER_SAMPLE_PT` | R/W | 8 bits | Timer 0 count threshold asserting `TIMER0_SAMPLE_STROBE` (CAN arb sample point). |
| `0x0F` | `CSR_PRESCALER_DIV` | R/W | 8 bits | Reference clock prescaler divider: `/1, /2, /4, /8, /16, /32, /64, /128`. |
| `0x10` | `CSR_TX_SHIFTER_CTRL` | R/W | 8 bits | `[1:0]`: Clock Sel (`00`=Microcode, `01`=Timer0, `10`=Timer1, `11`=Ext Pin), `[2]`: Dir (autonomous shifting; the microcode `SHIFT_DIR` bit governs manual shifts only), `[3]`: Bit-Rev, `[4]`: `SHIFT_LOAD` source (`0`=TX FIFO head, `1`=CRC engine output `crc_out`, for hardware CRC transmission), `[5]`: TX CRC auto-step (LFSR advances on every autonomous TX shift strobe with the bit just transmitted). |
| `0x11` | `CSR_TX_FRAME_LEN` | R/W | 8 bits | `[4:0]`: Programmed TX bit count; `1..31` encode 1–31 bits, `0` encodes 32 bits (e.g. 10 for UART 8N1 = start + 8 data + stop). |
| `0x12` | `CSR_RX_SHIFTER_CTRL` | R/W | 8 bits | `[1:0]`: Clock Sel (`00`=Microcode, `01`=Timer0, `10`=Timer1, `11`=Ext Pin), `[2]`: Dir, `[3]`: Auto-Arm on falling edge (asynchronous start-bit mode; `CSR_RX_FRAME_LEN` then counts the start bit), `[4]`: Auto-Push holding word to RX FIFO on frame done, `[5]`: Framing check (last bit must be `1`; the stop bit is verified but not stored), `[6]`: RX CRC auto-step (LFSR advances on every sampled data bit with the *sampled* value, valid down to 1 clock per bit). |
| `0x13` | `CSR_RX_FRAME_LEN` | R/W | 8 bits | `[4:0]`: Programmed RX bit count; `1..31` encode 1–31 bits, `0` encodes 32 bits. With Auto-Arm the count includes the start bit (and the stop bit when the framing check is on); the delivered word is always right-aligned in `rx_holding_reg[N-1:0]` where N = payload bits (see SBB-01 §1.2). |
| `0x14` | `CSR_SHIFT_CLK_PIN` | R/W | 8 bits | `[2:0]`: External shift clock pin from `uio[7:0]`, `[3]`: Active Edge (`0`=Rising, `1`=Falling). |
| `0x15` | `CSR_DESER_IN_PIN` | R/W | 8 bits | `[2:0]`: Physical pin from `uio[7:0]` routing serial data into RX deserializer. |
| `0x18` | `CSR_LINE_MOD_CONFIG` | R/W | 8 bits | `[1:0]`: Modulation (`00`=NRZ, `01`=NRZI, `10`=Manchester), `[2]`: Polarity (`0`=IEEE, `1`=Inv). |
| `0x19` | `CSR_STUFFER_CONFIG` | R/W | 8 bits | `[3:0]`: Run-length threshold (1–15 bits), `[4]`: Stuff enable (ANDed with microcode `STUFF_EN`), `[5]`: Invert polarity. |
| `0x20` | `CSR_CRC_CONFIG` | R/W | 8 bits | `[4:0]`: Exact CRC width minus 1 (`0`=1 bit … `31`=32 bits; 15 vs 16 and 17 vs 21 need distinct LFSR masks), `[5]`: Reflect-In, `[6]`: Reflect-Out, `[7]`: Final XOR (invert output, required when *generating* Ethernet/CAN-FD CRCs; residue checking is unaffected). |
| `0x21` | `CSR_CRC_POLY_B0` | R/W | 8 bits | CRC generator polynomial bits [7:0]. |
| `0x22` | `CSR_CRC_POLY_B1` | R/W | 8 bits | CRC generator polynomial bits [15:8]. |
| `0x23` | `CSR_CRC_POLY_B2` | R/W | 8 bits | CRC generator polynomial bits [23:16]. |
| `0x24` | `CSR_CRC_POLY_B3` | R/W | 8 bits | CRC generator polynomial bits [31:24]. |
| `0x25` | `CSR_CRC_SEED_B0` | R/W | 8 bits | CRC initial seed bits [7:0]. |
| `0x26` | `CSR_CRC_SEED_B1` | R/W | 8 bits | CRC initial seed bits [15:8]. |
| `0x27` | `CSR_CRC_SEED_B2` | R/W | 8 bits | CRC initial seed bits [23:16]. |
| `0x28` | `CSR_CRC_SEED_B3` | R/W | 8 bits | CRC initial seed bits [31:24]. |
| `0x29` | `CSR_CRC_EXPECT_B0` | R/W | 8 bits | CRC expected residue bits [7:0]. |
| `0x2A` | `CSR_CRC_EXPECT_B1` | R/W | 8 bits | CRC expected residue bits [15:8]. |
| `0x2B` | `CSR_CRC_EXPECT_B2` | R/W | 8 bits | CRC expected residue bits [23:16]. |
| `0x2C` | `CSR_CRC_EXPECT_B3` | R/W | 8 bits | CRC expected residue bits [31:24]. |
| `0x30` | `CSR_CH0_OUT_SRC` | R/W | 8 bits | `[2:0]`: 0=Literal, 1=TX Shift, 2=LineCoder, 3=TimerStrobe, 4=Glitch. |
| `0x31` | `CSR_CH0_OE_SRC` | R/W | 8 bits | `[1:0]`: 0=Literal, 1=Fixed Input, 2=TX Frame Active, 3=Open-Drain Active-Low. |
| `0x32` | `CSR_CH1_OUT_SRC` | R/W | 8 bits | Channel 1 (Clock / SCL / SCK) output source. |
| `0x33` | `CSR_CH1_OE_SRC` | R/W | 8 bits | Channel 1 output enable source. |
| `0x34` | `CSR_CH2_OUT_SRC` | R/W | 8 bits | Channel 2 (Chip Select / Control) output source. |
| `0x35` | `CSR_CH2_OE_SRC` | R/W | 8 bits | Channel 2 output enable source. |
| `0x36` | `CSR_CH3_OUT_SRC` | R/W | 8 bits | Channel 3 (Auxiliary / Glitch) output source. |
| `0x37` | `CSR_CH3_OE_SRC` | R/W | 8 bits | Channel 3 output enable source. |
| `0x38` | `CSR_IO_CROSSBAR_CH0` | R/W | 8 bits | `[2:0]`: Physical pin in `uio[7:0]` assigned to Logical Channel 0. |
| `0x39` | `CSR_IO_CROSSBAR_CH1` | R/W | 8 bits | `[2:0]`: Physical pin in `uio[7:0]` assigned to Logical Channel 1. |
| `0x3A` | `CSR_IO_CROSSBAR_CH2` | R/W | 8 bits | `[2:0]`: Physical pin in `uio[7:0]` assigned to Logical Channel 2. |
| `0x3B` | `CSR_IO_CROSSBAR_CH3` | R/W | 8 bits | `[2:0]`: Physical pin in `uio[7:0]` assigned to Logical Channel 3. |
| `0x3C` | `CSR_IO_SYNC_STAGES` | R/W | 8 bits | `[0]`: Synchronizer stages (`0`=2-stage, `1`=3-stage). |
| `0x3D` | `CSR_IO_GLITCH_CFG` | R/W | 8 bits | `[1:0]`: Glitch filter depth (`00`=Bypass, `01`=2-cycle, `10`=4-cycle, `11`=8-cycle). |
| `0x40` | `CSR_GLITCH_WIDTH` | R/W | 8 bits | Glitch pulse width down-counter in clock cycles (1 to 255). |
| `0x41` | `CSR_GLITCH_TRIGGER` | R/W | 8 bits | `[2:0]`: Trigger condition index arming the glitch strobe (0=Off, 1=Manual/SW Strobe, 2=`timer0_zero`, 3=`timer1_zero`, 4=Pin Edge on `CSR_COND_PIN_SEL`, 5=`timer0_sample_strobe`, 6=`hft_match`). |
| `0x42` | `CSR_TIMESTAMP_B0` | RO | 8 bits | Captured 32-bit hardware timestamp bits [7:0]. |
| `0x43` | `CSR_TIMESTAMP_B1` | RO | 8 bits | Captured timestamp bits [15:8]. |
| `0x44` | `CSR_TIMESTAMP_B2` | RO | 8 bits | Captured timestamp bits [23:16]. |
| `0x45` | `CSR_TIMESTAMP_B3` | RO | 8 bits | Captured timestamp bits [31:24]. |
| `0x46` | `CSR_TIMESTAMP_CFG` | R/W | 8 bits | `[1:0]`: Trigger source (0=Pin Edge, 1=Symbol Match, 2=Microcode Strobe, 3=SFD Match), `[3:2]`: Edge polarity for pin trigger (00=Disabled/Reset Default, 01=Rising, 10=Falling, 11=Both), `[4]`: Manual capture strobe (edge-detected in SBB-05 on $0 \to 1$ transition; toggle to re-arm). |
| `0x48` | `CSR_HFT_HASH_LO` | R/W | 8 bits | 16-bit HFT symbol hash match target bits [7:0]. |
| `0x49` | `CSR_HFT_HASH_HI` | R/W | 8 bits | 16-bit HFT symbol hash match target bits [15:8]. |
| `0x4A` | `CSR_HFT_CFG` | R/W | 8 bits | `[0]`: Register slice compared (`0`=RX deserializer [15:0], `1`=[31:16]). |
| `0x7F` | `CSR_CHIP_ID_REV` | RO | 8 bits | Silicon ID signature: reads `0x53` (Protocol Emulator v2.4). |

---

## 5. Physical Area & Gate Count Breakdown

Synthesized against IHP SG13G2 130nm (`sg13g2_stdcell_typ_1p20V_25C.lib`) via Yosys:

| Sub-Component | Standard Cells | DFF Count | Cell Area | Implementation Notes |
|---|---|---|---|---|
| **Flat 128-Byte CSR Bank (`sbb07_csr_bank`)** | ~1,980 cells | 368 DFFs | ~34,100 µm² | Flat 128-byte address space, 40+ config/status registers, 128:1 read multiplexer tree, W1C IRQ clear logic, W1P pulse generators. |
| **Host Framer & Streaming (`sbb07_framer`)** | ~680 cells | 122 DFFs | ~11,350 µm² | 2-stage input synchronizers (`ui_in[7:0]`), strobe edge detectors, 64-bit microcode word & 32-bit TX FIFO stream assembly buffers, registered read egress multiplexer. |
| **SRAM Bootloader (`sbb07_sram_boot`)** | ~36 cells | 8 DFFs | ~518 µm² | Halt-mode lockout gate, 8-bit auto-increment PC register, synchronous SRAM write enable strobe. |
| **TOTAL FOR SBB-07** | **2,696 cells** | **498 DFFs** | **45,968 µm²** | **Occupies 3–4 Tiny Tapeout tiles (~39% placement density across 3 tiles; 100% timing closure at 50 MHz).** |

---

## 6. Formal Verification Invariants

```systemverilog
// HOST_DREQ assertion strictly obeys CSR_DMA_CTRL direction:
assert property (@(posedge clk) (csr_dma_en && (csr_dma_dir == 1'b0)) |-> (host_dreq == !tx_fifo_full));
assert property (@(posedge clk) (csr_dma_en && (csr_dma_dir == 1'b1)) |-> (host_dreq == !rx_fifo_empty));

// Host DMA handshake assumption (modeled as ASSUME, not ASSERT):
assume property (@(posedge clk) host_dreq |-> strong(##[1:32] host_strobe));
```
