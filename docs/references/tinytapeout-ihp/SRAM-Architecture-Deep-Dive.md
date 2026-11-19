# SRAM Macro Integration & Trade-Off Analysis: IHP 130nm on Tiny Tapeout

> **Document Status:** Historical Architectural Evaluation Note *(superseded in [`REVIEW-1.md`](../../reviews/REVIEW-1.md) by `RM_IHPSG13_1P_256x64_c2_bm_bist`)*  
> **Target Process:** IHP 130nm CMOS5L / SG13G2 Open PDK  
> **Evaluated Reference Macro:** `RM_IHPSG13_1P_1024x8_c2_bm_bist` (1024 × 8-bit, 1 KB)  
> **Active Hardened Silicon Macro:** `RM_IHPSG13_1P_256x64_c2_bm_bist` (256 × 64-bit, 2 KB, `4×1` tile footprint, single-cycle 64-bit fetch)  

---

## 1. The Core Problem: Why Flip-Flop Storage Destroys Silicon Budgets

In our 24-tile (6x4) allocation on IHP 130nm:
- **Total Logic Budget:** ~24,000 standard cells (~1,000 equivalent gates/cells per tile).
- **Active Logic Ceiling:** Keeping cell density under 80–85% means only **~19,500 cells** can be utilized for logic; the remaining 4,500 cells are strictly reserved for clock tree synthesis (CTS) buffers, global routing channels, and pad frame routing.

### Flip-Flop Area Penalty
In 130nm CMOS standard cell libraries:
- A single D-Flip-Flop (DFF) with reset costs approximately **6 to 8 equivalent standard cells** (and roughly $25\text{–}35\,\mu\text{m}^2$).
- If microcode instructions are stored in flip-flop registers:
  - Storing a modest **64 instructions** of 64-bit microcode:
    $$64 \times 64 = 4{,}096\text{ bits of DFF storage}$$
  - Standard cell cost:
    $$4{,}096 \times 7 \approx 28{,}672\text{ equivalent cells!}$$
- **Conclusion:** Storing just 64 microcode instructions in standard-cell flip-flops **exceeds the entire 24-tile chip budget**!

---

## 2. The Solution: Foundry SRAM Macros vs. Standard Cells

Foundry SRAM bit-cells use 6-transistor (6T) dense layout structures designed with custom DRC rules that achieve **10× to 20× higher bit density** than synthesized standard-cell flip-flops.

### The IHP 130nm SRAM Macro: `RM_IHPSG13_1P_1024x8_c2_bm_bist`
As proven in Uri Shaked's silicon test design (`tt_um_urish_sram_test`):
- **Capacity:** 1024 words × 8 bits = **1,024 bytes (1 KB)**.
- **Physical Allocation:** Fits completely within **2x2 tiles** (4 tiles total).
- **Read/Write Behavior:** Single-port, synchronous clocking (`A_CLK`), active-low or gated chip select (`A_MEN`), separate read enable (`A_REN`) and write enable (`A_WEN`), with registered outputs (`A_DOUT[7:0]`).
- **Timing:** Single-cycle synchronous read latency (data is valid on the next clock edge).

```
+-------------------------------------------------------------+
|               2x2 Tile Grid (SRAM Macro)                    |
|                                                             |
|   +-----------------------------------------------------+   |
|   |   RM_IHPSG13_1P_1024x8_c2_bm_bist                   |   |
|   |   - 1024 Addresses (A_ADDR[9:0])                    |   |
|   |   - 8-bit Data In / Out (A_DIN[7:0], A_DOUT[7:0])   |   |
|   |   - Synchronous single-cycle read                   |   |
|   +-----------------------------------------------------+   |
|                                                             |
+-------------------------------------------------------------+
```

---

## 3. Microcode Mapping Strategy: 64-Bit VLIW Words from an 8-Bit Macro

Because our horizontal microcode word is **64 bits wide** while the macro is **8 bits wide**, we have two primary implementation options:

### Option A: Prefetch Register Pipeline (Single 1 KB Macro in 2x2 Tiles) — *Recommended*
- **Layout:** One 1 KB macro occupies **4 tiles** (e.g. Tiles (0,0) to (1,1)).
- **Instruction Memory Depth:** $1024 \div 8 = \mathbf{128\text{ microinstructions}}$.
- **Fetch Mechanism:**
  - During execution of microinstruction $N$ (which typically runs over multiple clock ticks due to baud delays in SBB-05), a small 3-bit byte sequencer in SBB-06 prefetches the 8 bytes of microinstruction $N+1$ into an 8-byte prefetch shadow register.
  - When an immediate single-cycle instruction sequence executes, instructions can be fetched in 8-burst cycles or cached in a small 2-entry instruction loop register.
- **Tile Impact:**
  - SRAM Macro: 4 tiles
  - Core Execution Logic (SBB-01 to SBB-05, SBB-07): 16 tiles
  - Routing & Headroom: 4 tiles
  - **Total: Exactly 24 Tiles!**

### Option B: External Microcode Fetch via Tiny Tapeout Harness (Zero Silicon Tiles)
- **Concept:** Store microcode entirely in the companion RP2040 microcontroller's SRAM or Flash.
- **Mechanism:**
  - The Pico streams 64-bit microinstructions or active state-machine overlays over `ui_in[7:0]` on demand into SBB-06.
- **Trade-off:**
  - *Advantage:* Frees 4 entire tiles on the ASIC, allowing all 20 active tiles to be dedicated purely to datapath, CRC engines, and FIFOs.
  - *Disadvantage:* Constrained by the pin toggle rate of `ui_in` when branching frequently.

---

## 4. Architectural Comparison: Internal SRAM vs. External Host Fetch vs. DFFs

| Parameter | Internal IHP SRAM Macro | External RP2040 Fetch | Distributed Flip-Flops |
|---|---|---|---|
| **Area Cost** | 4 Tiles (2x2) | 0 Tiles (on-chip) | > 24 Tiles (Impossible) |
| **Instruction Capacity** | 128 microinstructions (1 KB) | Virtually unlimited (264 KB Pico SRAM) | ~32 microinstructions max |
| **Execution Latency** | 1 clock cycle (synchronous) | Multi-cycle harness streaming | 0 cycles (parallel combinational) |
| **Branch Penalty** | 0–1 cycle (with prefetch buffer) | 8 cycles (to stream 64 bits over byte bus) | 0 cycles |
| **Reprogrammability** | Writable at runtime via CSR writes | Rewritten by firmware at any time | Hardwired or scan-chain loaded |
| **Silicon Feasibility** | **Proven on IHP 130nm (`ttihp-sram-test`)** | **Native to Tiny Tapeout harness** | **Unfeasible (logic overflow)** |

---

## 5. Summary Recommendation for our ASIC Submission

1. **Baseline Architecture:** We specify the **1 KB IHP SRAM macro (`RM_IHPSG13_1P_1024x8_c2_bm_bist`)** occupying a 2x2 tile block for on-chip autonomous microcode execution.
2. **DPU Fallback / Expansion:** In conjunction with **SBB-07**, the ASIC also supports direct **instruction streaming from the Pico**, allowing infinite microcode length when executing complex protocol sequences beyond 128 instructions.
