# SBB-03: Sequencer & Branch Control Logic Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.1)  
> **Assigned Tile Footprint:** 1–2 Tiles (~500 equivalent standard cells)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [SBB-09.md](SBB-09.md), [REVIEW.md](REVIEW.md)  

---

## 1. Architectural Overview & Execution Engine

`SBB-03` directs the execution control flow of the protocol engine, evaluating branch predicates, maintaining the microcode Program Counter (PC), executing zero-overhead hardware loops, and managing the 1-cycle branch delay slot architecture.

### 1.1 Program Counter & Next-Address Multiplexer (~200 standard cells)
- **Sequential Fetching & Address Generation:** Maintains an 8-bit Program Counter ($0\dots 255$) addressing the on-chip 256×64 SRAM macro ([SBB-07](SBB-07.md)).
- **Synchronous SRAM Delay Slot Architecture:** Synchronous SRAM exhibits a 1-cycle read latency. A conditional branch evaluated during cycle $n$ allows cycle $n+1$ (the **delay slot**) to execute unconditionally, with the branch target taking effect at cycle $n+2$.
- **Addressing Modes:**
  - **PC + 1:** Sequential increment.
  - **Branch Relative:** Signed 6-bit offset ($\pm 32$ instructions relative to current PC).
  - **Branch Absolute:** 8-bit destination loaded directly from the `IMM` field ([SBB-08](SBB-08.md)).
  - **Trap Vector:** Redirects to hardware exception handlers (e.g. bit-stuffing error or arbitration collision).

### 1.2 Conditional Flag Evaluator Matrix (~150 standard cells)
Evaluates 16 single-cycle branch predicates (`COND_CODE[3:0]`) derived from internal engine-let flags:
- `0000` = Unconditional (Always)
- `0001` / `0010` = Pin State High / Low (post-synchronization in SBB-04)
- `0011` / `0100` = Timer 0 / Timer 1 Reached Terminal Zero
- `0101` = CRC Valid (LFSR residue equals expected zero/checksum)
- `0110` / `0111` = TX FIFO Empty / TX FIFO Full
- `1000` / `1001` = RX FIFO Empty / RX FIFO Full
- `1010` = Bit-Stuffing Violation Trap (from SBB-02)
- `1011` = Bus Arbitration Lost (from SBB-04 / CAN)
- `1100` = Hardware Glitch Strobe Trigger

### 1.3 Zero-Overhead Hardware Loop Subsystem (~150 standard cells)
- Eliminates compare-and-branch instructions by maintaining an 8-bit down-counter register.
- Loaded directly from the microcode immediate field (`IMM_DEST = LOOP`).
- In parallel with datapath execution, decrements the counter and auto-branches until zero is reached, incurring zero branch bubbles.

---

## 2. Microcode Control Bitfields

Control flow is driven by bits [40:26] of the 64-bit microcode word ([SBB-08](SBB-08.md)):

| Bit Range | Field Name | Width | Function & Architectural Description |
|---|---|---|---|
| `[40:38]` | `NEXT_ADDR_SEL` | 3 bits | `000` = PC + 1, `001` = Relative Branch, `010` = Absolute Branch (`IMM`), `011` = Loop Return, `100` = Trap Vector. |
| `[37:34]` | `COND_CODE` | 4 bits | 16-condition branch predicate selector. |
| `[33:32]` | `LOOP_CTRL` | 2 bits | `00` = NOP, `01` = Load Counter (`IMM`), `10` = Decrement & Branch if $\ne 0$, `11` = Pop Stack. |
| `[31:26]` | `BRANCH_TARGET` | 6 bits | Signed relative branch offset ($\pm 32$ instructions). |

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **8-Bit PC & Next-Address Adder/Mux** | ~200 cells | Synchronous counter, signed adder, trap mux. |
| **16-Condition Evaluator Matrix** | ~150 cells | Priority multiplexer, latched condition registers. |
| **Hardware Loop Counter & Comparator** | ~150 cells | 8-bit down-counter, zero-comparator, reload shadow latch. |
| **TOTAL FOR SBB-03** | **~500 cells** | **Occupies <1 Tiny Tapeout tile (<50% density).** |

---

## 4. Formal Verification Invariants

```systemverilog
// Branch reachability: All relative branches land within legal instruction memory bounds (0..255):
assert property (@(posedge clk) (branch_taken) |-> (next_pc <= 255));

// Delay slot execution guarantee: The instruction following a branch always executes:
assert property (@(posedge clk) (branch_taken) |-> ##1 (pc == $past(pc) + 1));
```
