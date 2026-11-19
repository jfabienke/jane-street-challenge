# SBB-07: DPU Bridge, Host Interface & CSR Subsystem

> **Document Status:** Technical Architecture Baseline (Release 2.4 — Implementation Complete)  
> **Assigned Tile Footprint:** 3–4 Tiles (~3,200 equivalent standard cells, 49,132 µm²)  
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
### 2.1 Pad Pinout & Tagged Nibble Protocol
To fit within Tiny Tapeout pad constraints while guaranteeing glitch-free, deterministic execution, the host interface uses a tagged 4-bit nibble channel:
- **`ui_in[7]` (`HOST_STROBE`):** Host transaction clock. Driven by companion MCU PIO or SPI shim.
- **`ui_in[6]` (`HOST_CMD_DATA_N`):** Framing type indicator (`1` = Command / Address Phase, `0` = Data Phase).
- **`ui_in[5:0]` (`HOST_PAYLOAD[5:0]`):** Tagged payload nibble:
  - `ui_in[5:4]`: 2-bit tag. Beat 1 must carry tag `00` (low nibble [3:0]), Beat 2 must carry tag `01` (high nibble [7:4]).
  - `ui_in[3:0]`: 4-bit data nibble.
- **`uo_out[5:0]` (`ASIC_DATA_OUT[5:0]`):** Tagged read egress nibble matching input tagging.
- **`uo_out[6]` (`HOST_DREQ`):** Dedicated registered DMA request handshake line (2 DFFs to pad).
- **`uo_out[7]` (`IRQ_LINE`):** Dedicated registered edge-triggered hardware interrupt line (2 DFFs to pad).

**Resynchronization & Tag Validation Rule:**
- The two tagged address beats are **mandatory** (tag `00` for low nibble, tag `01` for high nibble).
- All data write beats must match expected tag sequence (`00` $\to$ `01` $\to$ `00` $\to$ `01`); any tag mismatch immediately aborts the transaction, returns the framer to `ST_IDLE`, and latches a bus error status bit.
- Presenting a valid Command Header (`HOST_CMD_DATA_N = 1` with a valid cmd opcode) in **any state** unconditionally aborts any in-flight transaction and restarts framing, providing a reliable single-beat resynchronization mechanism.

### 2.2 Host Command Header Format (`HOST_CMD_DATA_N = 1`)
When `HOST_CMD_DATA_N = 1`, the first byte transferred defines the operation:
- `ui_in[5]`: `RNW` (`0` = Host Write to ASIC, `1` = Host Read from ASIC).
- `ui_in[4:0]`: Command Type:
  - `00000`: CSR Register Access (`TARGET = CSR_ADDR[6:0]` transferred in 2 tagged beats).
  - `00001`: SRAM Microcode Access (`TARGET = PC[7:0]` transferred in 2 tagged beats).
  - `00010`: TX FIFO Stream Burst (Host Write only).
  - `00011`: RX FIFO Stream Burst (Host Read only).

### 2.3 Host Read Path & Registered Egress
1. **Initiating a Read:** Host asserts `HOST_CMD_DATA_N = 1` with `RNW = 1` and provides the 2 tagged address beats.
2. **Cycle-Exact Read Timing Contract:**
   - Egress data on `uo_out[5:0]` is registered: **nibble $k$ is valid from 4 core clock cycles after the falling edge of strobe beat $k-1$ ($\text{fall}(k-1) + 4$) until 4 core clock cycles after the falling edge of strobe beat $k$ ($\text{fall}(k) + 4$)**.
   - **Host/PIO Sampling Rule:** The host PIO state machine must sample `uo_out[5:0]` **immediately before de-asserting strobe beat $k$** (or at the falling edge of strobe beat $k$).
   - **Setup & Hold Margins:**
     $$\text{Hold Margin} \approx 4\text{ core cycles} - T_{\text{insertion}} - T_{\text{pad\_delay}}$$
     $$\text{Setup Margin} \approx T_{\text{beat}} - 4\text{ core cycles}$$
     At 4-cycle beats ($T_{\text{beat}} = 4$), the setup margin is $\approx 0$ cycles (egress updates coincident with de-assertion, risking stale nibble $k-1$ sampling). Therefore, the **minimum permissible beat length is 6 core clock cycles** (3 cycles high, 3 cycles low, yielding $\approx 2$ core cycles of setup margin).
   - **Recommended Default:** The companion MCU PIO state machine defaults to an **8-cycle beat divider** (4 cycles high, 4 cycles low = 6.25 MHz bus clock at 50 MHz core, 3.375 MHz at 27 MHz), providing 4 core clock cycles of setup margin.
3. **Atomic Status Snapshots:** During CSR read address phase (`ST_ADDR_HI`), an 8-bit snapshot register (`csr_read_snapshot`) captures the target CSR value atomically. Both low and high read nibbles are served from this snapshot, eliminating status tearing across nibble beats on dynamic registers (`CSR_CORE_STATUS`, `CSR_DMA_STATUS`).
4. **Automatic FIFO Advancement:** When streaming 32-bit words from the RX FIFO (8 nibble beats total), the RX FIFO read pointer advances automatically upon completion of the 8th beat (high nibble of byte 3). A host streaming RX words samples `HOST_DREQ` (`CSR_DMA_CTRL.DMA_DIR = 1`) before nibble 0 of each word, as for TX (§2.5). Nibble 0 of the next word is registered at the fall of the previous word's 8th beat (or of the `CMD_RX_FIFO` header), possibly while the RX FIFO is still empty, so the framer re-registers it on every cycle while the host is between words (strobe low in all three synchronizer stages, `beat_cnt == 0`): a word that lands after the previous word finished is still served intact. Without this, the first nibble of every such word was stale (`formal/tla/SBB07RxStream`, `Refresh`).
5. **Multi-Word SRAM Readback Auto-Increment:** During `CMD_SRAM` readback bursts, on the 16th read beat (`beat_cnt == 15` on strobe rise), the SRAM readback address pre-increments (`boot_read_next = 1`), pre-fetching microcode word $N+1$ from the synchronous SRAM macro so that its low nibble is settled and captured onto `uo_out[5:0]` on the falling edge of beat 15, streaming consecutive 64-bit microcode words without stale first nibbles.

### 2.4 Payload/Strobe Skew Protection
To protect against pad-to-pad skew between `ui_in[7]` (`HOST_STROBE`) and `ui_in[5:0]` (`HOST_PAYLOAD` / `HOST_CMD_DATA_N`), the framer samples payload inputs **1 core clock cycle after the detected rising edge of strobe** (`strobe_rise_d`). With beats $\ge 6$ cycles, inputs and registered outputs strictly fulfill all setup and hold requirements.

### 2.5 DMA Flow Control & `HOST_DREQ` Semantics
`uo_out[6]` is a **dedicated registered flow-control line (`HOST_DREQ`)** sampled by the companion MCU PIO state machine. Its semantics are governed strictly by `CSR_DMA_CTRL` (`0x02`):
- **`CSR_DMA_CTRL.DMA_DIR = 0` (Host-to-ASIC / TX Streaming):**
  - `HOST_DREQ` asserts high when the TX FIFO can accept another whole 32-bit word (and the programmed watermark allows it). A word counts against FIFO space from its **first nibble** (`tx_word_open` from the framer: `CMD_TX_FIFO` in progress with `beat_cnt != 0`, or the push in flight) until it lands in the FIFO, and `HOST_DREQ` never advertises more than `TX_FIFO_DEPTH` words (`sbb07_host` parameter, set to `4` by `proto_core` for the SBB-06 FIFO; `RX_FIFO_DEPTH` likewise). In RTL: `tx_space = !tx_fifo_full && (tx_fifo_occ + tx_word_open < TX_FIFO_DEPTH)`, and every watermark is evaluated on `tx_fifo_occ + tx_word_open`.
  - **Host rule:** sample `HOST_DREQ` before nibble 0 of each 32-bit word and do not start the word while it is low; no check is needed between the nibbles of a word. Because the reservation starts at the first nibble, this is safe for any beat of at least the §2.3 minimum and any host-side synchronizer latency (`formal/tla/SBB07TxStream`, 315 configurations). Before this change (up to `c403138`) DREQ counted a word only once it was pushed, and the 1-word holding register overflowed unless every beat satisfied $T_{high} + T_{low} \ge 7 + D$, where $D$ is the host's DREQ latency in core cycles; the §2.3 default 4+4 beat with a registered 2-FF synchronizer ($D = 2$) was one cycle short.
- **`CSR_DMA_CTRL.DMA_DIR = 1` (ASIC-to-Host / RX Streaming):**
  - `HOST_DREQ` asserts high when the RX FIFO holds a whole word the host has not started reading (and the programmed watermark allows it). Mirroring the TX reservation, the word under read stops counting as available from the fall of its first beat until its pop takes effect (`rx_word_open` from the framer): `rx_avail = !rx_fifo_empty && !(rx_word_open && rx_fifo_occ <= 1)`, and every watermark is evaluated on `rx_fifo_occ - rx_word_open`.
  - **Host rule:** sample `HOST_DREQ` before nibble 0 of each 32-bit word and do not start the word while it is low. Without the reservation the host read past the last word unless every beat satisfied $T_{high} + T_{low} \ge 7 + D$, the same boundary as TX (`formal/tla/SBB07RxStream`, `--sweep rxrule`); with it, RX reads are correct for any host latency at every beat of at least the §2.3 minimum (`--sweep rxfix`: every $T_{high} + T_{low} \ge 5$ holds; 4-cycle beats fail on the egress timing derived in §2.3, not on flow control).
- **Microcode `DMA_REQ_TRIG` Support:** When microcode bit 9 asserts, a sticky DMA request flag (`ucode_dma_sticky`) latches high until the next host stream transfer (TX word push or RX word pop) or until DMA is disabled. It forces `HOST_DREQ` only when the requested transfer is possible: `host_dreq = (dma_en & (dma_dir ? rx_ready : tx_ready)) | (ucode_dma_sticky & (dma_dir ? rx_avail : tx_space))`. Ungated, it let the host push into a full TX FIFO or read an empty RX FIFO (`formal/tla`, `Sticky = "raw"`); gated, both models hold. Microcode may therefore use `DMA_REQ_TRIG` in either direction.

### 2.6 Interrupt Acknowledge Contract (`CSR_IRQ_STATUS` W1C)
`CSR_IRQ_STATUS` bits latch on rising edges of their sources and drive `IRQ_LINE` (`uo_out[7]`, registered) through `CSR_IRQ_MASK`. A W1C write clears a bit **only if the host has read `CSR_IRQ_STATUS` since that bit's most recent event**. The CSR bank keeps `irq_since_read`, the events latched since the last status read; it restarts at the clock edge where the framer latches the status byte of a CSR read (`host_csr_rd_take`), and a W1C write computes `status <= (status & ~wdata) | irq_since_read | new_edges`.
- An event that fires between the ISR's status read and its write-back survives the write-back and keeps `IRQ_LINE` asserted, so every event is delivered exactly once. Up to `c403138` the second event of the same bit in that window (at least ~50 core cycles at the default beat) was cleared unseen.
- A blind W1C (no preceding read) does not clear events the host has not read. Firmware reads first and writes back what it read (`HostBus::take_irq_status()`); `init()` reads before its `0xFF` write-back.
- Writing `1` to bit `[3]` still pulses the trap/error acknowledge (`trap_ack`, `csr_error_clear`) whether or not the status bit clears; `HostBus::ack_trap()` reads the status first so the bit also clears.
- Same-cycle events (an edge in the W1C cycle) and level-source re-arm on W1C (`tx_empty`, `rx_ready`) are unchanged.

Verified by `formal/tla/SBB07Irq` (`NoSilentLoss`, `EventuallySeen`), `sim/regress/tb_sbb07_bus.sv` Test 3C, and `formal/tla/rtl_replay`.

---

## 3. Microcode Bootloader Protocol & Single-Step Arbitration

Bootloading operates cleanly within standard reset semantics:
1. **Power-On Reset:** System reset is asserted (`rst_n = 0`), resetting all sequential logic synchronously.
2. **Release Reset into Halt Mode:** `rst_n` transitions to `1`. The core enters Halt Mode (`CSR_CORE_CTRL.run = 0`, PC = 0).
3. **SRAM Loading:**
   - Host presents SRAM write command: `HOST_CMD_DATA_N = 1, RNW = 0, TYPE = 00001`, followed by `TARGET_PC[7:0]` in 2 tagged beats.
   - Host streams 16 nibble beats (8 bytes / 64 bits total) into `ui_in[5:0]`.
   - `SBB-07` asserts SRAM macro write enable (`WE = 1`), latching the 64-bit word into the `256x64` macro, and auto-increments the target PC.
4. **Single-Step SRAM Port Arbitration:**
   - The bootloader owns the SRAM memory port **only during active `CMD_SRAM` transactions** (`sram_boot_active`).
   - When no `CMD_SRAM` transaction is active, the SRAM port is released to the sequencer, enabling single-step execution (`CSR_CORE_CTRL.step = 1`) to fetch instructions even while `core_run == 0`.
5. **CSR Initialization:** Host writes initial static configuration table (`0x00`–`0x7F`) into CSR space.
6. **Execution Start:** When loading completes, the host writes `1` to `CSR_CORE_CTRL.run`, releasing the sequencer to begin autonomous execution from PC = 0.

---

## 4. Flat 128-Register Byte-Addressed CSR Memory Map (`0x00`–`0x7F`)

The microcode ISA provides a full 7-bit address (`CSR_ADDR[6:0]`), allocating a dedicated, non-banked byte address to every configuration register:

| Address | Register Name | Access | Width | Description & Bitfield Assignments |
|---|---|---|---|---|
| `0x00` | `CSR_CORE_CTRL` | R/W | 8 bits | `[0]`: Core Run (`1`=Execute, `0`=Pause/Freeze without state loss), `[1]`: Single-Step (advances 1 instruction through identical execution pipeline; delay slots preserved), `[2]`: Core Soft Reset (self-clearing 1-cycle strobe driving `core_rst_n = rst_n & ~core_reset`: resets **only** `SBB-03` sequencer/PC/loops/traps and `SBB-04` pin latches/timer_clk/spi_clk/arbitration; writing `0x04` also clears `[0]` `core_run`. Does **not** reset `SBB-01`, `SBB-02`, `SBB-05`, `SBB-06`, or `SBB-07` CSRs—see §4.1). |
| `0x01` | `CSR_CORE_STATUS` | RO | 8 bits | `[0]`: Halted, `[1]`: Trapped, `[2]`: Error, `[3]`: RX framing error, `[7:4]`: zero (ARS REQ-INT-DMA-03). |
| `0x02` | `CSR_DMA_CTRL` | R/W | 8 bits | `[0]`: DMA Enable, `[1]`: Direction (`0`=TX/Host-to-ASIC, `1`=RX/ASIC-to-Host), `[3:2]`: Watermark. |
| `0x03` | `CSR_DMA_STATUS` | RO | 8 bits | `[2:0]`: TX FIFO occupancy (0-4), `[5:3]`: RX FIFO occupancy (0-4), `[6]`: RX Overrun (deserializer overrun, or a frame dropped because the RX FIFO was full), `[7]`: TX Underrun (`TX_FIFO_POP` on an empty TX FIFO). Both flags are sticky and cleared by the error acknowledge (`CSR_IRQ_STATUS[3]` W1C). |
| `0x04` | `CSR_IRQ_MASK` | R/W | 8 bits | Interrupt enables: `[0]`: TX Empty, `[1]`: RX Ready, `[2]`: Frame Done, `[3]`: Error/Stuff Trap. |
| `0x05` | `CSR_IRQ_STATUS` | R/Clr | 8 bits | Latched interrupt status flags (write 1 to clear; clears only events the host has read since they fired, §2.6). Writing `1` to bit `[3]` (Error/Stuff Trap) is the single error acknowledge: it clears `CSR_DMA_STATUS[6]` (RX overrun), `CSR_DMA_STATUS[7]` (TX underrun), the RX framing error (`CSR_CORE_STATUS[3]`) and the sequencer `trapped` flag (`CSR_CORE_STATUS[1]`), which re-enables hardware exception traps (`csr_error_clear` / `trap_ack` strobes to SBB-01 and SBB-03). |
| `0x06` | `CSR_TRAP_VECTOR` | R/W | 8 bits | Program Counter address loaded upon exception trap (reads back the written value). |
| `0x07` | `CSR_COND_PIN_SEL` | R/W | 8 bits | `[3:0]`: Condition source evaluated by `COND_CODE = Pin High / Pin Low`: `0..7` = synchronized `uio_in[7:0]`, `8` = `rx_sampled_bit` (registered SBB-02 decoded RX bit), `9` = `bit_monitor_err` (SBB-04), `10` = `event_latch` (SBB-05 dedicated event latch), `11` = `host_flag0` (`[6]`, e.g. CAN `error_passive`), `12` = `host_flag1` (`[7]`, e.g. CAN `bus_off`), `13` = `timer0_running`, `14` = `timer1_running`, `15` = `sync_locked`. `[5]`: `HOST_FLAGS_ONLY` (host writes only; when `1` the write updates `[7:6]` and leaves `[3:0]` unchanged; reads as `0`). `[6]`: `HOST_FLAG0`. `[7]`: `HOST_FLAG1`. Microcode writes set `[3:0]` only. |
| `0x08` | `CSR_TIMER0_RELOAD_LO` | R/W | 8 bits | Timer 0 (TX baud pacer) integer reload low byte [7:0] ($N$). |
| `0x09` | `CSR_TIMER0_RELOAD_HI` | R/W | 8 bits | Timer 0 integer reload high byte [15:8]. |
| `0x0A` | `CSR_TIMER0_FRAC` | R/W | 8 bits | Timer 0 additive Fractional-N accumulator step ($F$). Period = $N + F/256$. |
| `0x0B` | `CSR_TIMER1_RELOAD_LO` | R/W | 8 bits | Timer 1 (RX bit clock / watchdog) reload low byte [7:0]. |
| `0x0C` | `CSR_TIMER1_RELOAD_HI` | R/W | 8 bits | Timer 1 reload high byte [15:8]. |
| `0x0D` | `CSR_TIMER1_FRAC` | R/W | 8 bits | Timer 1 Fractional-N step ($F$). |
| `0x0E` | `CSR_TIMER_SAMPLE_PT` | R/W | 8 bits | Timer 0 count threshold asserting `TIMER0_SAMPLE_STROBE` (CAN arb sample point); with `CSR_TIMER_RESYNC[3]` (`SAMPLE_PT_ARM_EN`) also sets the SBB-02/SBB-05 RX sample point (`timer1_arm_val = N - 1 - CSR_TIMER_SAMPLE_PT` on each resync edge). |
| `0x0F` | `CSR_PRESCALER_DIV` | R/W | 8 bits | Reference clock prescaler divider: `/1, /2, /4, /8, /16, /32, /64, /128`. |
| `0x10` | `CSR_TX_SHIFTER_CTRL` | R/W | 8 bits | `[1:0]`: Clock Sel (`00`=Microcode, `01`=Timer0, `10`=Timer1, `11`=Ext Pin), `[2]`: Dir (autonomous shifting; the microcode `SHIFT_DIR` bit governs manual shifts only), `[3]`: Bit-Rev, `[4]`: `SHIFT_LOAD` source (`0`=TX FIFO head, `1`=CRC engine output `crc_out`, for hardware CRC transmission), `[5]`: TX CRC auto-step (LFSR advances on every autonomous TX shift strobe with the bit just transmitted), `[6]`: TX word chaining (a `SHIFT_LOAD` during an autonomous frame fills the next-word register, or with `[4]` = 1 queues the CRC itself as the next word (CRC append); the next word follows the current one on the same strobe, no return to idle; `COND_TX_FRAME_DONE` then reports "next-word register full"), `[7]`: `tx_auto_fifo_chain` (when `1` and `[6] = 1` during the data phase of an active frame, automatically chains and pops the next 32-bit word from `tx_fifo_head` at `tx_bit_cnt == 1` when the holding register is empty and the TX FIFO is non-empty, keeping SBB-02 `stuff_en` active). |
| `0x11` | `CSR_TX_FRAME_LEN` | R/W | 8 bits | When written with `[7] = 0`: `[4:0]` stores the programmed TX bit count (`1..31` encode 1–31 bits, `0` encodes 32 bits; `[7:5]` read `0`). When written by microcode (`CSR_STROBE`) with `[7] = 1`, triggers an in-flight chain command without modifying the stored 5-bit length: `[7:6] = 2'b10` (`tx_crc_chain_req`, e.g. `0x8F`/`0x9F`) chains the hardware CRC (`crc_out`) of length `[3:0]` (`1..15` bits; `0` = 32), clears `tx_data_phase`, and truncates the current shifting word (`tx_bit_cnt <= 1`), with `[4] = 1` (`CRC_GATE_RX_BIT0`) gating the request on `!rx_sampled_bit`; `[7:6] = 2'b11` (`tx_tail_chain_req`, e.g. `0xCA`) stages an unstuffed all-ones tail word (`32'hFFFF_FFFF`, `stuff_en = 0`) of length `[3:0]` (`1..15` bits; `0` = 32) into the holding register. |
| `0x12` | `CSR_RX_SHIFTER_CTRL` | R/W | 8 bits | `[1:0]`: Clock Sel (`00`=Microcode, `01`=Timer0, `10`=Timer1, `11`=Ext Pin), `[2]`: Dir, `[3]`: Auto-Arm on falling edge (asynchronous start-bit mode; `CSR_RX_FRAME_LEN` then counts the start bit), `[4]`: Auto-Push holding word to RX FIFO on frame done, `[5]`: Framing check (last bit must be `1`; the stop bit is verified but not stored), `[6]`: RX CRC auto-step (LFSR advances on every sampled data bit with the *sampled* value, valid down to 1 clock per bit). |
| `0x13` | `CSR_RX_FRAME_LEN` | R/W | 8 bits | `[4:0]`: Programmed RX bit count; `1..31` encode 1–31 bits, `0` encodes 32 bits. With Auto-Arm the count includes the start bit (and the stop bit when the framing check is on); the delivered word is always right-aligned in `rx_holding_reg[N-1:0]` where N = payload bits (see SBB-01 §1.2). `[7:5]` are not stored (read `0`). |
| `0x14` | `CSR_SHIFT_CLK_PIN` | R/W | 8 bits | `[2:0]`: External shift clock pin from `uio[7:0]`, `[3]`: Active Edge (`0`=Rising, `1`=Falling). |
| `0x15` | `CSR_DESER_IN_PIN` | R/W | 8 bits | `[2:0]`: Physical pin from `uio[7:0]` routing serial data into RX deserializer. |
| `0x16` | `CSR_SYNC_PAT_LO` | R/W | 8 bits | SBB-02 RX sync-word pattern `[7:0]` (bit 0 = last wire bit of the pattern). |
| `0x17` | `CSR_SYNC_PAT_HI` | R/W | 8 bits | SBB-02 RX sync-word pattern `[15:8]`. Ethernet preamble tail + SFD: `0xAAAB` (16 bits); HDLC flag: `0x007E` (8 bits). |
| `0x18` | `CSR_LINE_MOD_CONFIG` | R/W | 8 bits | `[1:0]`: Modulation (`00`=NRZ, `01`=NRZI, `10`=Manchester, `11`=IrDA SIR pulse), `[2]`: Manchester polarity (`0`=IEEE, `1`=Inv) / IrDA TX pulse polarity (`0`=active high, `1`=active low), `[3]`: Manchester RX lock edge (`0`=falling, `1`=rising) / IrDA RX echo gate (`1`=ignore RX pulses while TX is busy). Implemented in [SBB-02.md](SBB-02.md). |
| `0x19` | `CSR_STUFFER_CONFIG` | R/W | 8 bits | `[3:0]`: Run-length threshold (1–15 bits), `[4]`: Stuff enable (ANDed with microcode `STUFF_EN`), `[5]`: Rule select (`0`=CAN: any-identical run, `1`=USB/HDLC-style: ones-only run), `[6]`: Run polarity for rule 1 (`1`=count zeros, stuff a one). `N=0` disables. `[7]`: Stream mode (multi-word frames: the SBB-01 deserializer keeps Timer 1 running between words, and the RX destuff run and NRZI level carry across words; with the CAN rule the decoder is also gated between frames: SOF hard-syncs Timer 1, a run of N+1 recessive bits ends the frame without a stuff error, see [SBB-02.md](SBB-02.md) §1.6). A `CSR_IRQ_STATUS` write of bit 3 (ack) also clears the SBB-02 stuff-violation flag. |
| `0x1A`..`0x1D` | *Reserved* | - | - | Decommissioned in Step F6; formerly dedicated hardware CAN frame engine CSRs. CAN 2.0B frame assembly/disassembly runs in a single unified 254-word transceiver microcode program (`compiler/proto-asm/examples/can.pasm` $\to$ `can.hex`, 254 words $\le 256$ words) while ISO 11898-1 fault confinement (`tec`, `rec`, `CanFaultState`) runs in host firmware (`firmware/host-bus/src/can.rs`) and syncs `host_flag0` (`error_passive`) / `host_flag1` (`bus_off`) via `CSR_COND_PIN_SEL[7:6]`. |
| `0x1E` | `CSR_SYNC_CTRL` | R/W | 8 bits | SBB-02 RX sync-word detector: `[0]`: hunt (decoded RX bits are held back until the pattern matches; the next bit is the first one the deserializer sees), `[4:1]`: pattern length − 1 (1–16 bits), `[5]`: reset the CRC on a match (`sync_crc_reset`), `[6]`: reads 0, `[7]` (read-only): locked. Re-arms on a line abort (Manchester sync loss, CAN error), microcode `STUFF_ERR_CLR` or `[0]` = 0. A match is the timestamp "SFD" source (`0x46[1:0]` = `11`). See [SBB-02.md](SBB-02.md) §1.8. |
| `0x1F` | `CSR_PUSH_RX_STATUS` | WO | 8 bits | Layer 1 status frame push: writing an 8-bit user flags byte pushes a 33-bit tagged status word (`is_status = 1'b1`, payload `{wdata[7:0], csr_timestamp_b0[7:0], hw_status[7:0], rx_last_bit_cnt[7:0]}`, see §8.3) into the RX FIFO (buffered in SBB-06 `status_pending` if a data push coincides or the RX FIFO is full). Also clears sticky `rx_frame_done`. |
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
| `0x30` | `CSR_CH0_OUT_SRC` | R/W | 8 bits | `[2:0]`: 0=Pin Latch, 1=TX Shift, 2=LineCoder, 3=Timer Clock (toggles on each Timer 0 strobe), 4=Glitch, 5=SPI Clock (CPOL/CPHA from `0x3F`: bit change at the Timer 0 strobe, sampling edge at the Timer 0 sample point, idle level outside TX frames), 6-7 reserved (0). Reset: CH0 = 1, CH1-3 = 0. |
| `0x31` | `CSR_CH0_OE_SRC` | R/W | 8 bits | `[2:0]`: 0=Pin Latch, 1=Fixed Input, 2=TX Frame Active, 3=Open-Drain Active-Low, 4=Fixed Output. Reset: CH0 = 4, CH1-3 = 1 ([SBB-04](SBB-04.md) §1.4-1.5). |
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
| `0x3E` | `CSR_IO_ARB_CTRL` | R/W | 8 bits | `[0]`: CAN arbitration comparator enable (reset 0), `[2:1]`: arbitration channel, `[3]`: active TX post-arbitration mode (suppresses arbitration loss while keeping SBB-04 bit-error monitoring active) ([SBB-04](SBB-04.md) §1.6). |
| `0x3F` | `CSR_IO_SPI_MODE` | R/W | 8 bits | `[0]`: CPHA, `[1]`: CPOL of the SPI clock output source `CSR_CHx_OUT_SRC = 5`; reset 0 (mode 0) ([SBB-04](SBB-04.md) §1.7). |
| `0x40` | `CSR_GLITCH_WIDTH` | R/W | 8 bits | Glitch pulse width down-counter in clock cycles (1 to 255). |
| `0x41` | `CSR_GLITCH_TRIGGER` | R/W | 8 bits | `[2:0]`: Trigger condition index arming the glitch strobe (0=Off, 1=Manual/SW Strobe, 2=`timer0_zero`, 3=`timer1_zero`, 4=Pin Edge on `CSR_COND_PIN_SEL`, 5=`timer0_sample_strobe`, 6=`hft_match`). `[7]`: W1C clear `glitch_trig` flag. |
| `0x42` | `CSR_TIMESTAMP_B0` | RO | 8 bits | Captured 32-bit hardware timestamp bits [7:0]. |
| `0x43` | `CSR_TIMESTAMP_B1` | RO | 8 bits | Captured timestamp bits [15:8]. |
| `0x44` | `CSR_TIMESTAMP_B2` | RO | 8 bits | Captured timestamp bits [23:16]. |
| `0x45` | `CSR_TIMESTAMP_B3` | RO | 8 bits | Captured timestamp bits [31:24]. |
| `0x46` | `CSR_TIMESTAMP_CFG` | R/W | 8 bits | `[1:0]`: Trigger source (0=Pin Edge, 1=Symbol Match, 2=Microcode Strobe, 3=SFD Match), `[3:2]`: Edge polarity for pin trigger (00=Disabled/Reset Default, 01=Rising, 10=Falling, 11=Both), `[4]`: Manual capture strobe (edge-detected in SBB-05 on $0 \to 1$ transition; toggle to re-arm). |
| `0x47` | `CSR_TIMER_RESYNC` | R/W | 8 bits | `[0]`: Edge resync enable (re-arms Timer 1 on the selected `CSR_DESER_IN_PIN` edge), `[2:1]`: Edge select (`00`=falling, `01`=rising, `1x`=both), `[3]`: `SAMPLE_PT_ARM` (`0`=arm Timer 1 to the half period, `1`=arm to `N - 1 - CSR_TIMER_SAMPLE_PT`), `[4]`: ignore own TX (no resync while `tx_frame_busy`). See [SBB-05.md](SBB-05.md). |
| `0x48` | `CSR_HFT_HASH_LO` | R/W | 8 bits | 16-bit HFT symbol hash match target bits [7:0]. |
| `0x49` | `CSR_HFT_HASH_HI` | R/W | 8 bits | 16-bit HFT symbol hash match target bits [15:8]. |
| `0x4A` | `CSR_HFT_CFG` | R/W | 8 bits | `[0]`: Register slice compared (`0`=RX deserializer [15:0], `1`=[31:16]). |
| `0x4B` | `CSR_EVENT_LATCH_CTRL` | R/W | 8 bits | Dedicated SBB-05 event latch control (independent of `CSR_GLITCH_TRIGGER`, `CSR_COND_PIN_SEL`, and `CSR_TIMESTAMP_CFG`): `[2:0]`: watched pin select (`uio_in[7:0]`), `[4:3]`: mode qualifier (`00`=Disabled; for `src_sel=00`: `01`=Rising, `10`=Falling, `11`=Both; for `src_sel=01`: `01`=High level, `10`=Low level, `11`=Both edges; for `src_sel=10`: `[3]`=`timer0_zero`, `[4]`=`timer1_zero`; for `src_sel=11`: `[3]`=`sfd_event`, `[4]`=`hft_match`), `[6:5]`: trigger source (`00`=Pin Edge on `[2:0]`, `01`=Pin Level/Pulse Catch on `[2:0]`, `10`=Timer Zero, `11`=Match), `[7]`: W1C clear `event_latch` (reads `0`). |
| `0x7F` | `CSR_CHIP_ID_REV` | RO | 8 bits | Silicon ID signature: reads `0x53` (Protocol Emulator v2.4). |

### 4.1 Reset Scope: `CSR_CORE_CTRL[2]` Soft Reset (`0x04`) vs. System `rst_n`

In frozen Gate `G1` silicon ([`rtl/proto_core.sv`](../../rtl/proto_core.sv)), writing `0x04` to `CSR_CORE_CTRL` (`0x00`) clears `core_run` (`[0] <= 0`) and asserts `core_reset` for one clock cycle (`core_rst_n = rst_n & ~core_reset`). Its scope is narrower than hard system reset (`rst_n`):

| Subsystem | Covered by Soft Reset (`CSR_CORE_CTRL = 0x04`, `core_rst_n`) | Covered **Only** by Hard `rst_n` (Must Be Scrubbed Host-Side Between Programs) |
|---|---|---|
| **SBB-01 (`sbb01_shift`)** | *None* | `tx_serializer` (`tx_frame_busy`, `tx_bit_cnt`, `tx_hold_full`), `rx_deserializer` FSM (`RX_IDLE` / `RX_START_CHECK` / `RX_RECEIVING`, `rx_bit_cnt`, `rx_frame_done`), `rx_overrun`/`rx_framing_err` (also cleared by `CSR_IRQ_STATUS[3]` W1C), Galois `crc_reg`, HFT filter |
| **SBB-02 (`sbb02_line`)** | *None* | Manchester encoder/CDR state, TX/RX bit-stuff run counters, `sync_locked`, `stuff_err` (also cleared by `CSR_IRQ_STATUS[3]` W1C or microcode `STUFF_ERR_CLR`) |
| **SBB-03 (`sbb03_seq`)** | **All state:** `exec_pc <= 0`, `pc_reg <= 1`, `in_delay_slot <= 0`, `hold_valid <= 0`, `loop_cnt <= 0`, `trapped <= 0`, `illegal_insn_trap <= 0`, `ext_trap_d <= 0` | *None* (fully covered by `core_rst_n`) |
| **SBB-04 (`sbb04_io`)** | **Control/output state:** 4-channel `pin_latch` (released, `OUT = 1`, `OE = 0`), `timer_clk <= 0`, `spi_clk <= CPOL`, `arb_lost <= 0`, `bit_monitor_err <= 0` | 2/3-stage input synchronizers and glitch-filter integrators (settle naturally within $\le 11$ clocks) |
| **SBB-05 (`sbb05_time`)** | *None* (frozen while `core_run == 0`, resumes on `core_run == 1`) | Timer 0 & Timer 1 `active` flags, down-counters, fractional accumulators, and mode registers (explicitly stopped via microcode `TIMER_MODE_HALT = 2'b11`), prescaler counters, `glitch_trig` (`0x41[7]` W1C), `event_latch` (`0x4B[7]` W1C), free-running timestamp |
| **SBB-06 (`sbb06_fifos`)** | *None* | 4-word TX FIFO & 4-word 33-bit RX FIFO pointers/occupancy and `status_pending`; `tx_underrun` and `rx_fifo_overflow` (also cleared by `CSR_IRQ_STATUS[3]` W1C) |
| **SBB-07 (`sbb07_host`)** | Clears `core_run <= 0`; `core_reset` self-clears next cycle | All RW configuration CSRs (`0x02..0x4B`), `host_flag0`/`host_flag1` (`0x07` write with `[5]=1`), host nibble framer, `irq_status` / `irq_since_read` (cleared by F1 read-then-W1C on `0x05`) |

- **Host-Side Requirement on Frozen `G1` Silicon:** When switching protocol programs without asserting `rst_n`, host software must execute the shared known-state preamble (`EmulatorDriver.reset_to_known_state()` in [`scripts/demo_uart_hardware.py`](../../scripts/demo_uart_hardware.py)): tri-state all four SBB-04 channels (`OE_SRC = 1`), pop any queued TX words, clock any mid-frame TX/RX shifter state back to `RX_IDLE`, halt both timers via `TIMER_MODE_HALT`, drain the RX FIFO, and perform the F1 read-then-W1C acknowledge on `CSR_IRQ_STATUS`.
- **Post-Freeze RTL Candidate:** Extending `core_rst_n` (or adding a dedicated `CSR_CORE_CTRL[3]` datapath-flush strobe) to reset transient FSMs, active timers, and staging FIFOs in `SBB-01`, `SBB-02`, `SBB-05`, and `SBB-06` while keeping static RW configuration CSRs in `SBB-07` intact is recorded strictly as a post-`G1` candidate (`rtl/` remains frozen at `G1`).

---

## 5. Physical Area & Gate Count Breakdown

Synthesized against IHP SG13G2 130nm (`sg13g2_stdcell_typ_1p20V_25C.lib`) via Yosys:

| Sub-Component | Standard Cells | DFF Count | Cell Area | Implementation Notes |
|---|---|---|---|---|
| **Flat 128-Byte CSR Bank (`sbb07_csr_bank`)** | ~2,010 cells | 333 DFFs | ~32,000 µm² | Flat 128-byte address space, 40+ config/status registers, 128:1 read multiplexer tree, edge re-arming on W1C, true W1P pulse generator. |
| **Host Framer & Streaming (`sbb07_framer`)** | ~1,008 cells | 170 DFFs | ~16,000 µm² | 2-stage input synchronizers (`ui_in[7:0]`), symmetric strobe edge delays, atomic CSR snapshotting, tag sequence validator, 64-bit microcode word & 32-bit TX FIFO stream assembly buffers. |
| **SRAM Bootloader (`sbb07_sram_boot`)** | ~35 cells | 8 DFFs | ~518 µm² | Halt-mode lockout gate, 8-bit auto-increment PC register, burst read advancement, synchronous SRAM write enable strobe. |
| **Top Glue & Registered Pads (`sbb07_host`)** | ~42 cells | 3 DFFs | ~614 µm² | Registered `HOST_DREQ` and `IRQ_LINE` output flip-flops, sticky microcode DREQ latch. |
| **TOTAL FOR SBB-07** | **3,178 cells** | **514 DFFs** | **49,132 µm²** | **Occupies 3–4 Tiny Tapeout tiles (~42% placement density across 3.5 tiles; 100% timing closure at 50 MHz).** |

---

## 6. Formal Verification Invariants

```systemverilog
// HOST_DREQ assertion strictly obeys CSR_DMA_CTRL direction (watermark 00);
// TX space counts the word being assembled (tx_word_open, section 2.5):
assert property (@(posedge clk) (csr_dma_en && (csr_dma_dir == 1'b0)) |-> (host_dreq == tx_space));
assert property (@(posedge clk) (csr_dma_en && (csr_dma_dir == 1'b1)) |-> (host_dreq == rx_avail));
// HOST_DREQ never advertises a transfer the FIFOs cannot take or supply (sticky request included):
assert property (@(posedge clk) (host_dreq && !csr_dma_dir) |-> tx_space);
assert property (@(posedge clk) (host_dreq &&  csr_dma_dir) |-> rx_avail);

// Host DMA handshake assumption (modeled as ASSUME, not ASSERT):
assume property (@(posedge clk) host_dreq |-> strong(##[1:32] host_strobe));
```

Cross-agent properties (DREQ never overflows the TX FIFO for any host timing; every word delivered once and in order; no IRQ event cleared unseen; eventual delivery under fairness) are model-checked with TLA+/TLC in `formal/tla/` (ARS REQ-VER-TLA-01).

---

## 7. Measured Host Latency & Interface Benchmarks (Phase F1 Baseline)

### 7.1 Empirical Hardware Measurements (Tang Nano 20K via BL616 Companion MCU)

Measurements performed on live physical hardware (Tang Nano 20K, Gowin GW2AR-LV18, 27 MHz core clock) communicating over the onboard Bouffalo Lab BL616 MCU bridge via `fpga_spi_shim.sv` (2.0 MHz SPI clock, USB Channel 5 register exchange protocol):

| Metric | Sample Size | Min | Median | Mean | Max | Measurement Method |
|---|---|---|---|---|---|---|
| **IRQ Detected $\to$ Completed CSR Write** | 30 | 11.98 ms | 13.02 ms | **13.06 ms** | 14.31 ms | Microcode fires `irq_assert` at PC 0. Host polls `CSR_IRQ_STATUS` (0x05) over SPI shim until bit 4 (`ucode_irq`) asserts, then writes `CSR_IRQ_STATUS = 0x10` (W1C) to clear it. Monotonic timer measured via `time.perf_counter()`. |
| **Single CSR Read Latency** | 50 | 16.28 ms | 18.22 ms | **18.39 ms** | 28.96 ms | Repeated reads of `CSR_CHIP_ID_REV` (0x7F) over SPI shim. |
| **Single CSR Write Latency** | 50 | 11.83 ms | 12.88 ms | **13.20 ms** | 20.35 ms | Repeated writes to `CSR_TIMER0_RELOAD_LO` (0x08) over SPI shim. |
| **Sustained FIFO Word Push (TX)** | 4 | 14.05 ms | 15.37 ms | **15.46 ms** | 17.04 ms | Host pushes 32-bit words into TX FIFO paced by hardware `HOST_DREQ` with DMA enabled (`CSR_DMA_CTRL = 0x01`). Sustained throughput: **64.7 words/s (258.8 B/s)**. |

#### Architectural Analysis of the BL616 Baseline:
The ~12–18 ms latency measured above is dominated by the multi-tier host USB transport stack:
1. Each SPI shim frame (`raw_frame`) requires 10–12 USB control/bulk transactions to set up, fill, strobe, and read back the BL616 hardware SPI peripheral registers (`CONFIG`, `FIFO0`, `FIFO1`, `BUS_BUSY`, `WDATA`, `RDATA`).
2. Each USB exchange incurs operating system thread scheduling delay and USB frame scheduling (1 ms USB SOF intervals).
3. Therefore, the BL616 path represents a **functional debug / bring-up baseline only** and does not bound the performance of a dedicated bare-metal host.

---

### 7.2 Companion MCU (RP2040) Parallel Host Bus Contract (Analytical & Dual-Clock Cycle-Accurate Benchmarks)

For the primary Tiny Tapeout submission target (RP2040 / RP2350 companion MCU running bare-metal Embassy async Rust over the parallel nibble bus via PIO), the table below states both the **analytical 50.000 MHz wire-timing bounds** derived from the §2.3 8-cycle beat contract and the **cycle-accurate dual-clock measurements** from [`sim/regress/tb_pico_host_bus_latency.sv`](../../sim/regress/tb_pico_host_bus_latency.sv) driving [`fpga/rtl/fpga_top.sv`](../../fpga/rtl/fpga_top.sv) at its `50.143 MHz` `rPLL` clock from a `125.000 MHz` RP2040 PIO model (`16.8` fractional clock divider `638/256 = 2.4922`, `Th = 4, Tl = 4`) over the 16 collision-free `J3`/`J4` pins in §7.3 (physical Raspberry Pi Pico bench measurement is ready to run as soon as the two boards are jumpered):

| Operation | Wire Beats | Analytical Wire Time (50.000 MHz) | Dual-Clock Measured Wire Time (`tb_pico_host_bus_latency`) | Estimated Host Firmware Overhead | Total Latency |
|---|---|---|---|---|---|
| **Single CSR Read** (`CMD_CSR`, `RNW=1`) | 5 beats (40 PIO ticks) | **0.800 µs** | **0.797 µs** | ~0.5–2.0 µs (CPU/ISR dispatch @ 125–133 MHz) | **~1.3 – 2.8 µs** |
| **Single CSR Write** (`CMD_CSR`, `RNW=0`) | 5 beats (40 PIO ticks) | **0.800 µs** | **0.798 µs** | ~0.5–2.0 µs | **~1.3 – 2.8 µs** |
| **32-Bit TX FIFO Word Transfer** (`CMD_TX_FIFO`, DREQ-paced) | 8 beats (64 PIO ticks) | **1.280 µs** | **1.276 µs** (`min=1.272 µs, max=1.280 µs`, **783.7 kwords/s = 3.135 MB/s**) | 0 ns (Hardware DMA streaming) | **1.276 µs / word** |
| **32-Bit Tagged RX FIFO Word Transfer** (`CMD_RX_FIFO`, DREQ-paced) | 8 beats (64 PIO ticks) | **1.280 µs** | **1.280 µs** (including `ASIC_TAG[1]` `is_status` demux on Pin 56 / GPIO 15) | 0 ns (Hardware DMA streaming) | **1.280 µs / word** |
| **IRQ $\to$ F1 Read+W1C $\to$ CAN `sync_csr`** | 15 beats (3 CSR ops) | **2.400 µs** | **2.392 µs** (`IRQ_LINE` on Pin 20 $\to$ read `0x05` $\to$ W1C `0x05` $\to$ write `0x07`) | ~1.5–3.0 µs | **~3.9 – 5.4 µs** ($\le 11.0\text{ µs}$ CAN deadline) |

- **Protocol Deadline Implications (Rule A & Rule C):**
  - Under the calculated RP2040 PIO + DMA timing (`1.28 µs/word`, `~1.5–3.0 µs` CSR turn-around), FIFO streaming satisfies Rule C and host-side CAN 2.0B fault-confinement updates (`CSR_COND_PIN_SEL[7:6]` for `host_flag0`/`host_flag1`) fit within the **~11 µs inter-frame window** at 1 Mbit/s (8-bit error delimiter + 3-bit intermission = 11 bit-times = 11 µs before the next frame's arbitration or error flag).
  - Until empirically measured on a physical Raspberry Pi Pico connected via §7.3, this ~11 µs host-side CAN fault-confinement deadline remains an analytical bound rather than a hardware-measured result. On the measured BL616 USB-SPI debug path (`13.06 ms`), host-side fault-state updates require $\ge 15\text{ ms}$ inter-frame spacing between fault-transition test frames.

---

### 7.3 Raspberry Pi Pico $\to$ Tang Nano 20K Bring-Up Wiring Specification

To measure the RP2040 parallel host contract on physical hardware without colliding with active onboard peripherals on the Sipeed Tang Nano 20K schematic (`MAIN.kicad_sch` rev 3921/3923) or with existing signals in [`fpga/constraints/tangnano20k.cst`](../../fpga/constraints/tangnano20k.cst) — specifically avoiding the onboard **WS2812 RGB LED (`79`)**, **MicroSD/TF-card slot (`80..85`, `SDIO_CLK/CMD/D0..D3`)**, BL616 SPI bridge (`13, 75, 76, 86`), BL616 UART (`69, 70`), user buttons (`87, 88`), 27 MHz oscillator (`4`), HDMI TX (`32..40`), and protocol channels `ext_uio[7:0]` (`25..31, 71`) — the external Raspberry Pi Pico connects to the following 16 verified 2x20 header pins (`J3`/`J4` on the board silkscreen):

| Signal Name | SBB-07 Pad | Direction (Pico $\leftrightarrow$ ASIC/FPGA) | Pico GPIO Pin | Tang Nano 20K QFN88 Pin | Board Schematic Net & Audit Note |
|---|---|---|---|---|---|
| `HOST_STROBE` | `ui_in[7]` | Pico $\to$ ASIC | GPIO 2 | Pin 41 (`J3`) | `LCD_B7` (unpopulated 40-pin FPC LCD `J1` only) |
| `HOST_CMD_DATA_N` | `ui_in[6]` | Pico $\to$ ASIC | GPIO 3 | Pin 42 (`J3`) | `LCD_B6` (unpopulated 40-pin FPC LCD `J1` only) |
| `HOST_PAYLOAD[3:0]` | `ui_in[3:0]` | Pico $\to$ ASIC | GPIO 4..7 | Pins 48, 49, 51, 52 (`J4`) | `LCD_B3`, `LCD_B2`, `PA_EN`/`LCD_B0`, `LCD_G7` (unpopulated FPC LCD `J1`) |
| `HOST_TAG[1:0]` | `ui_in[5:4]` | Pico $\to$ ASIC | GPIO 8..9 | Pins 53, 54 (`J4`/`J3`) | `LCD_G6` (FPC LCD `J1`), `HP_BCK` (high-Z input on MAX98357A I2S DAC) |
| `ASIC_DATA[3:0]` | `uo_out[3:0]`| ASIC $\to$ Pico | GPIO 10..13 | Pins 72, 73, 74, 77 (`J3`/`J4`) | `HSPI_DIN1..3` (high-Z inputs on BL616 in UART/SPI bridge mode), `LCD_CLK` (FPC `J1`) |
| `ASIC_TAG[1:0]` | `uo_out[5:4]`| ASIC $\to$ Pico | GPIO 14..15 | Pins 55, 56 (`J3`) | `HP_WS`, `HP_DIN` (high-Z inputs on MAX98357A I2S DAC; avoids `79..85` WS2812/TF-card) |
| `HOST_DREQ` | `uo_out[6]` | ASIC $\to$ Pico | GPIO 16 | Pin 19 (`J4`) | `LED4` / `HSPI_DIR` (detached from passive `led[4]` in Pico-host CST; 4.7 k$\Omega$ LED pull-up) |
| `IRQ_LINE` | `uo_out[7]` | ASIC $\to$ Pico | GPIO 17 | Pin 20 (`J4`) | `LED5` / `HSPI_DAT0` (detached from passive `led[5]` in Pico-host CST; 4.7 k$\Omega$ LED pull-up) |
| `GND` | Ground | Common | GND | GND | Common reference ground |

---

## 8. Layer 1: Frame-Stream Contract & Tagged Status Word (Phase F4)

### 8.1 Purpose & Architectural Role
As defined in [DESIGN_PRINCIPLES.md](../claude/DESIGN_PRINCIPLES.md) and [FOUNDATIONS.md](../plans/FOUNDATIONS.md) Step F4, Layer 1 establishes a strict boundary between protocol physical-layer timing (microcode running on the ASIC core) and protocol state machine logic (host driver running on the companion MCU):
1. **Unambiguous Multi-Frame Demarcation:** In high-speed protocols (e.g. 10BASE-T at 10 Mbit/s, CAN 2.0B at 1 Mbit/s), multiple frames or frame fragments may queue in the 4-word RX staging FIFO. Reading frame metadata (CRC validity, last-word bit count, framing error flags) out-of-band via separate CSRs is inherently ambiguous once multiple frames are queued.
2. **Atomic In-Band Status Delivery:** Every received frame stream consists of $K \ge 0$ payload data words followed by exactly one **tagged status word**. The status word is queued directly into the RX FIFO as a 33-bit entry.
3. **No Direct Register Polling:** Protocol host firmware talks strictly to the Layer 1 frame stream (`read_frame`, `write_frame`, status flags), never polling protocol CSRs directly during streaming.

### 8.2 33-Bit RX FIFO & Tagged Read Nibble Protocol (`uo_out[5:0]`)
The SBB-06 RX FIFO storage width is expanded from 32 bits to 33 bits (+4 DFFs for a 4-word FIFO):
- `[31:0]`: 32-bit word payload (data or packed status).
- `[32]`: `is_status` indicator (`1'b0` = normal data word, `1'b1` = tagged status word).

During `CMD_RX_FIFO` egress over `uo_out[5:0]`, the 2-bit tag field (`uo_out[5:4]`) encodes both the nibble phase and the word type:

| Tag `uo_out[5:4]` | Tag Bit 5 (`uo_out[5]`) | Tag Bit 4 (`uo_out[4]`) | Meaning |
|---|---|---|---|
| `2'b00` | `0` (Data) | `0` (Low Nibble) | Normal payload data word, low nibble (`beat_cnt[0] == 0`) |
| `2'b01` | `0` (Data) | `1` (High Nibble) | Normal payload data word, high nibble (`beat_cnt[0] == 1`) |
| `2'b10` | `1` (Status) | `0` (Low Nibble) | Tagged frame status word, low nibble (`beat_cnt[0] == 0`) |
| `2'b11` | `1` (Status) | `1` (High Nibble) | Tagged frame status word, high nibble (`beat_cnt[0] == 1`) |

**Key Properties:**
- **Zero Pad Changes:** Utilises previously reserved tag values `10` and `11` on existing `uo_out[5:4]` pins.
- **Backwards Compatibility:** Legacy host code or testbenches that only inspect tag bit 4 for low/high alternating phase continue to function without modification.
- **Immediate Demarcation:** The host DMA or PIO transport inspects bit 5; when bit 5 is high, the word is recognized as the frame-terminating status word.

### 8.3 Push Status Word CSR (`CSR_PUSH_RX_STATUS = 0x1F`)
To avoid modifying the microcode instruction word format or changing the 1-bit `RX_SRC_SEL` field in ISA 2.4, status words are pushed into the RX FIFO via a dedicated write-only CSR:
- **Address:** `0x1F` (`CSR_PUSH_RX_STATUS`, WO).
- **Trigger:** Written by microcode via standard `csr_write` (using `ucode_imm`), or written by host during diagnostics/loopback.
- **Hardware Packing:** Upon a write strobe, hardware automatically captures and packs user flags with real-time hardware metadata into a 32-bit word and pushes it into the RX FIFO with `is_status = 1'b1`:

```
+-------------------------------------------------------------------------------+
|                       32-BIT TAGGED RX STATUS WORD FORMAT                     |
|                                                                               |
| 31          24 23          16 15  14  13  12  11  10   9   8 7              0 |
| +-------------+-------------+---+---+---+---+---+---+---+---+---------------+ |
| | UCODE_FLAGS |  TIMESTAMP  |FD |CV |FE |OV |SE |SL |TU |RES| LAST_WORD_BITS| |
| +-------------+-------------+---+---+---+---+---+---+---+---+---------------+ |
+-------------------------------------------------------------------------------+
```

| Bit Field | Name | Source | Description |
|---|---|---|---|
| `[31:24]` | `UCODE_FLAGS` | `ucode_imm` / `host_wdata` | Protocol-specific user flags or event code (written to `CSR_PUSH_RX_STATUS`) |
| `[23:16]` | `TIMESTAMP` | `csr_timestamp_b0` | Captured low 8 bits of free-running timer / timestamp counter |
| `[15]` | `FD` (`rx_frame_done`) | SBB-01 | Sticky frame completion flag |
| `[14]` | `CV` (`crc_valid`) | SBB-01 | Hardware CRC expected residue match flag |
| `[13]` | `FE` (`rx_framing_err`)| SBB-01 | RX deserializer stop-bit framing error flag |
| `[12]` | `OV` (`rx_overrun`) | SBB-01 / SBB-06 | RX holding register overrun or RX FIFO overflow |
| `[11]` | `SE` (`stuff_err`) | SBB-02 | Line coding / destuffing error flag |
| `[10]` | `SL` (`sync_locked`) | SBB-02 | RX sync-word detector lock state |
| `[9]` | `TU` (`tx_underrun`) | SBB-06 | TX FIFO underrun flag |
| `[8]` | `RES` | Hardwired `1'b0` | Reserved |
| `[7:0]` | `LAST_WORD_BITS` | `rx_last_bit_cnt` (SBB-01, 6 bits) | Number of bits in the most recently completed or flushed RX word (`1..32`), latched in `sbb01_rx_deserializer` when a word completes or when a partial stream-mode word is flushed by an SBB-02 sync-loss `rx_abort`, so a later `CSR_RX_FRAME_LEN` write does not change it. If the latch reads `0`, the field falls back to `CSR_RX_FRAME_LEN` (`0` → 32). |

### 8.4 Layer 1 Guarantees & Host Contracts
Based on the timing analysis in §7 and the formal verification invariants in §6, Layer 1 provides the following contracts to host drivers:
1. **FIFO Capacity & Deadlines:**
   - 4-word FIFO depth provides 16 bytes of staging in each direction.
   - At 10BASE-T (10 Mbit/s = 3.2 µs per 32-bit word), the host has a maximum service window of $4 \times 3.2\text{ µs} = 12.8\text{ µs}$.
2. **Sustained Word Transfer Rate (RP2040 PIO + DMA):**
   - At the §2.3 8-cycle beat divider (50 MHz core), the companion MCU PIO + DMA wire transfer time is **1.280 µs** analytical / **1.276 µs** measured in dual-clock simulation (`tb_pico_host_bus_latency.sv`, 783,699 words/s = 3.135 MB/s), providing $> 2.5\times$ margin over 10BASE-T line rate.
3. **Flow Control Rule:**
   - Host PIO/DMA samples `HOST_DREQ` before beat 0 of each 32-bit word. If `HOST_DREQ` is asserted, the transfer is guaranteed safe without mid-word checks.
4. **Configuration Contract:**
   - Host configures protocol operational mode by loading the 256×64 microcode SRAM image followed by applying the static CSR initialisation table.


