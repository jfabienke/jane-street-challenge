# Engineering Review Round 3: Architectural Convergence & RTL Readiness

> **Review Date:** September 19, 2026  
> **Review Scope:** Comprehensive audit of Release 2.2 documents (commit `db8dbf7`)  
> **Review Verdict:** Architecture is converging. All ten original resolutions are sound in concept; final localized corrections required to achieve complete RTL readiness.

---

## 1. Status of Round 2 Resolutions

| # | Resolution | Verdict | Comments & Action Required |
|---|---|---|---|
| **1** | Immediate plumbing | Partially | `IMM_DEST` encoding differs between ARS/SBB-09 and SBB-08/SBB-03. Standardize on SBB-08. |
| **2** | Crossbar source/OE muxes, input selects, arb-lost | Needs alignment | Reconcile option lists across documents; add `CSR_CHx_OE_SRC` to CSR map; add latency-matched delay and sample-point qualifier to CAN arbitration comparator. |
| **3** | Loop/branch priority | Done | SBB-03 assertion and hardware rules match. |
| **4** | Hardware-clocked shifting | Incomplete | Full duplex requires two distinct shift registers (TX serializer + RX deserializer) with independent phase pacing. |
| **5** | Additive fractional-N | Done | $N$, $F$, and $1/N$ jitter mathematics in SBB-05 and SBB-09 are correct. |
| **6** | Host bus with dedicated `HOST_DREQ` | Partially | Pin allocation is clean. Define RX read path, DMA handshake advances, and direction semantics in `CSR_DMA_CTRL`. |
| **7** | Halt-mode bootloader | Done | Sequence in SBB-07 §3 is sound. |
| **8** | 32-bit seed / expect | Partially | SBB-01 specification is sound, but CSR map lacks single-byte addresses. Widen `CSR_ADDR` to 7 bits (128 registers). |
| **9** | Manchester polarity | Done | IEEE 802.3 Clause 14 polarity (1 = Low-to-High) verified and matches test oracles. |
| **10** | Cell counts and density | Mostly done | Sums to 4,220 cells. Update two stale 3,750 references (ADD §2.2, ARS CST-PHY-03). |

---

## 2. Core Architectural Refinements for Release 2.3

### 2.1 Independent Dual Shift Registers for True Full Duplex
- **TX Serializer:** 32-bit shift register clocked by Timer 0, external clock pin, or microcode. Emits `TX_FRAME_DONE` and `TX_FRAME_BUSY`.
- **RX Deserializer:** Dedicated 32-bit shift register with 5-bit counter, clocked by Timer 1 (or external clock pin).
- **Start-Edge Detector & Timer 1 Pacing:** Falling edge detector on RX pin automatically triggers Timer 1 with an initial half-bit delay ($T_{1/2} = \lfloor N/2 \rfloor$), sampling incoming bits at mid-bit and reloading full-bit period $N$. This decouples RX sampling from TX phase completely.
- **SPI Full Duplex:** TX shifts out on SCK while RX shifts in on SCK into independent 32-bit registers.

### 2.2 External Clock Shifting Controls
- Add `CSR_SHIFT_CLK_PIN[2:0]` to select external clock input pin from `uio[7:0]`.
- Add `CSR_SHIFT_CLK_EDGE` bit (0 = rising, 1 = falling).
- Frame length registers: `CSR_TX_FRAME_LEN[4:0]` and `CSR_RX_FRAME_LEN[4:0]` (1–32 bits).

### 2.3 Widen `CSR_ADDR` to 7 Bits (128 Byte-Wide Registers)
- Reclaim the two reserved ISA bits `[1:0]` in the 64-bit microcode word, widening `CSR_ADDR` from 5 bits (`[6:2]`) to 7 bits (`[6:0]`).
- Assign a dedicated, single-byte address to every configuration byte (`0x00`–`0x7F`), eliminating all banked/multi-byte registers.

### 2.4 Unify `IMM_DEST` and Crossbar Mux Specifications
- Standardize `IMM_DEST[1:0]` across all documents using SBB-08 as the single source of truth:
  - `00`: `LOOP_COUNT`
  - `01`: `TIMER0_RELOAD`
  - `10`: `BRANCH_ABS`
  - `11`: `CSR_DATA`
- Unify `CSR_CHx_OUT_SRC` (0=Literal, 1=TX Serializer, 2=Line Coder, 3=Timer Clock, 4=Glitch Pulse).
- Unify `CSR_CHx_OE_SRC` (0=Literal `PIN_OE_EN`, 1=Fixed Input / High-Z, 2=TX Frame Active, 3=Open-Drain Active-Low).

### 2.5 Corrected Worked UART Showcase Example
- Pack Start (0) + 8 Data Bits + Stop (1) into 10-bit TX word.
- Microcode polls `TX_FIFO_EMPTY`, pops and loads serializer, starts autonomous shift, waits on `TX_FRAME_BUSY`, and asserts IRQ upon completion.
- Explicitly forbid branch instructions within branch delay slots.

### 2.6 Host Bus Read Protocol & Direction Semantics
- `CSR_DMA_CTRL.DMA_DIR`:
  - `0`: Host-to-ASIC (TX): `HOST_DREQ = !TX_FIFO_FULL`.
  - `1`: ASIC-to-Host (RX): `HOST_DREQ = !RX_FIFO_EMPTY`.
- Host Read Path: Host issues Command with `RNW = 1`; ASIC presents data on `uo_out[5:0]`. Strobe advances the read pointer.

### 2.7 Latency-Matched CAN Arbitration Comparator
- Delay transmitted bit by $T_{\text{input\_latency}}$ (2–11 cycles) to match physical and synchronizer delay.
- Qualify arbitration comparison with the Timer 0 bit sample-point strobe (`TIMER0_SAMPLE_STROBE`) before asserting `ARB_LOST`.

### 2.8 Smaller Errata Fixes
- Clarify RP2040 144 MHz / 150 MHz as standard overclocking options; specify 96 MHz / 100 MHz / 120 MHz for rated operating conditions.
- Define `CSR_TIMESTAMP_CFG` trigger source options.
- Specify HFT symbol hash comparison targets RX deserializer bits `[15:0]`.
- Update ADD §7 regarding USB-LS on RP2040 PIO.
- Fix remaining stale 3,750 references to ~4,220 cells.
