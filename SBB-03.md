# SBB-03: Sequencer & Branch Control Logic Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.4 — Frozen Baseline)  
> **Assigned Tile Footprint:** 1–2 Tiles (~780 equivalent standard cells, 10,810 µm² post-synthesis)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-04.md](SBB-04.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md), [SBB-09.md](SBB-09.md)  

---

## 1. Architectural Overview & Execution Engine

`SBB-03` directs the execution control flow of the protocol engine, evaluating branch predicates, maintaining the microcode Program Counter (PC), executing zero-overhead hardware loops, and managing the 1-cycle branch delay slot architecture.

### 1.1 Program Counter & Next-Address Multiplexer (~200 standard cells)
- **Sequential Fetching & Address Generation:** Maintains an 8-bit Program Counter ($0\dots 255$) addressing the on-chip 256×64 SRAM macro ([SBB-07.md](SBB-07.md)).
- **Synchronous SRAM Delay Slot Architecture:** Synchronous SRAM exhibits a 1-cycle read latency. A conditional branch evaluated during cycle $n$ allows cycle $n+1$ (the **delay slot**) to execute unconditionally, with the branch target taking effect at cycle $n+2$.
- **Addressing Modes:**
  - **PC + 1 (`000`):** Sequential increment.
  - **Branch Relative (`001`):** Signed 6-bit offset ($-32\dots+31$) measured from the address of the branch word itself (offset `0` = branch to self; the delay slot is always at `+1`).
  - **Branch Absolute (`010`):** Direct 8-bit destination ($0\dots 255$) loaded from the `IMM` field when `IMM_DEST = 10` ([SBB-08.md](SBB-08.md)).
  - **Loop Return (`011`):** Hardware loop return target.
  - **Trap Vector (`100`):** Redirects execution to `CSR_TRAP_VECTOR` ([SBB-07.md](SBB-07.md)) with ordinary branch (delay-slot) semantics.
- **`PACE_WAIT` Stall Semantics:** A word with `PACE_WAIT` set is captured into a 64-bit hold register on the first stalled cycle (the synchronous SRAM keeps presenting the *next* word while `pc` is held) and is masked to NOP while the selected timer is non-zero. In the cycle the timer reaches zero the held word executes **exactly once** with all of its other fields active, and `pc` advances; the following word executes once, with `exec_pc` correct for relative branches.
- **Hardware Exception Traps (REQ-FR-SEQ-05):** External exception requests (`stuff_err`, latched in SBB-02) are **edge-triggered**: a rising edge redirects `pc` to `CSR_TRAP_VECTOR`, sets `trapped` (`CSR_CORE_STATUS[1]`), and **flushes** the word already fetched from the old stream (one-cycle bubble, no delay slot). Further hardware traps are **masked while `trapped` is set** and re-enabled by the acknowledge (`trap_ack`, i.e. writing `1` to `CSR_IRQ_STATUS[3]`). A hardware trap is taken even while the sequencer is stalled in `PACE_WAIT`; the abandoned waiting word does not execute. The illegal-delay-slot trap and the explicit `NEXT_ADDR_SEL = 100` trap keep branch semantics (the delay slot executes).

### 1.2 Delay Slot Architectural Rules & Constraints
1. **Unconditional Execution:** The instruction immediately following any branch or jump (PC + 1) always executes before control transfers to the target.
2. **Strict Ban on Nested Branches:** **Branches inside branch delay slots are strictly forbidden**. Placing any control-transfer opcode (`BRANCH_REL`, `BRANCH_ABS`, `TRAP`, or loop branch) in a delay slot produces undefined hardware behavior and is flagged as a fatal error at compile time by `proto-c` ([SBB-09.md](SBB-09.md)).

### 1.3 Execution Priority Rule
If `LOOP_CTRL = 10` (Decrement & Branch) is asserted concurrently with `NEXT_ADDR_SEL`:
1. **Loop Active (Counter $\ne 0$):** The loop branch takes **strict precedence**; the decremented branch target is loaded.
2. **Loop Terminal (Counter $= 0$ or `LOOP_CTRL = 00`):** `NEXT_ADDR_SEL` determines the next PC target.

### 1.4 Conditional Flag Evaluator Matrix (~150 standard cells)
Evaluates 16 single-cycle branch predicates (`COND_CODE[3:0]`):
- `0000` = Always (Unconditional)
- `0001` / `0010` = Pin State High / Low (evaluates physical pin selected in `CSR_COND_PIN_SEL`, post-synchronization)
- `0011` / `0100` = Timer 0 / Timer 1 Reached Terminal Zero
- `0101` = CRC Valid (LFSR accumulator matches `CSR_CRC_EXPECT_B0..B3`)
- `0110` / `0111` = TX FIFO Empty / TX FIFO Full
- `1000` / `1001` = RX FIFO Empty / RX FIFO Full
- `1010` = Bit-Stuffing Violation Trap (from SBB-02)
- `1011` = Bus Arbitration Lost (from SBB-04 latency-matched CAN comparator)
- `1100` = Hardware Glitch Strobe Triggered
- `1101` = TX Frame Shift Done (`TX_FRAME_DONE`, from SBB-01 TX serializer)
- `1110` = TX Frame Busy (`TX_FRAME_BUSY`, active-high while TX serializer is running; 0 when idle)
- `1111` = RX Frame Done (`RX_FRAME_DONE`, from SBB-01 RX deserializer)

### 1.5 Zero-Overhead Hardware Loop Subsystem (~150 standard cells)
- Eliminates compare-and-branch instructions by maintaining an 8-bit down-counter register.
- Loaded directly from the microcode immediate field (`IMM_DEST = 00`).
- Decrements and auto-branches until zero is reached, incurring zero branch penalty bubbles.

---

## 2. Microcode Control Bitfields

Control flow is driven by bits [40:26] of the 64-bit microcode word ([SBB-08.md](SBB-08.md)):

| Bit Range | Field Name | Width | Function & Architectural Description |
|---|---|---|---|
| `[40:38]` | `NEXT_ADDR_SEL` | 3 bits | `000` = PC + 1, `001` = Relative Branch, `010` = Absolute Branch (`IMM`), `011` = Loop Return, `100` = Trap Vector (`CSR_TRAP_VECTOR`). |
| `[37:34]` | `COND_CODE` | 4 bits | 16-condition branch predicate selector. |
| `[33:32]` | `LOOP_CTRL` | 2 bits | `00` = NOP, `01` = Load Counter (`IMM`), `10` = Decrement & Branch if $\ne 0$, `11` = Pop Stack. |
| `[31:26]` | `BRANCH_TARGET` | 6 bits | Signed relative branch offset ($-32\dots+31$), measured from the branch word's own address. |

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **8-Bit PC & Next-Address Adder/Mux** | ~200 cells | Synchronous counter, signed adder, trap mux. |
| **16-Condition Evaluator Matrix** | ~150 cells | Priority multiplexer, latched condition registers. |
| **Hardware Loop Counter & Comparator** | ~150 cells | 8-bit down-counter, zero-comparator, reload shadow latch. |
| **TOTAL FOR SBB-03** | **~780 cells (776 synthesized)** | **Occupies 1–2 Tiny Tapeout tiles (~19% density across 2 tiles / ~37% in 1 tile, 10,810 µm²).** |

---

## 4. Formal Verification Invariants

```systemverilog
// Delay slot execution guarantee: The instruction following a branch always executes:
assert property (@(posedge clk) (branch_taken) |-> ##1 (pc == $past(pc) + 1));

// Branch target correctly takes effect after delay slot:
assert property (@(posedge clk) (branch_taken) |-> ##2 (pc == $past(target_address, 2)));

// Priority: Loop decrement branch takes precedence over sequential PC+1 when counter != 0:
assert property (@(posedge clk) ((loop_ctrl == 2'b10) && (loop_count != 0)) 
                 |-> ##2 (pc == loop_target));

// Delay slot safety: Branch instruction in delay slot raises illegal instruction trap:
assert property (@(posedge clk) ($past(branch_taken) && (next_addr_sel != 3'b000)) |-> illegal_insn_trap);
```
