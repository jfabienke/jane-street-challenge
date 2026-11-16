# SBB-03: Sequencer & Branch Control Logic Engine-Let

> **Document Status:** Technical Architecture Baseline (Release 2.4 — Frozen Baseline)  
> **Assigned Tile Footprint:** 1–2 Tiles (~740 equivalent standard cells, 10,381 µm² post-synthesis)  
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
  - **Reserved (`011`):** Reserved for future call/return stack extension (currently evaluates in hardware as relative branch by offset; rejected by assembler).
  - **Trap Vector (`100`):** Redirects execution to `CSR_TRAP_VECTOR` ([SBB-07.md](SBB-07.md)) with ordinary branch (delay-slot) semantics.
  - **Wait Until Condition (`101`):** Holds `pc_reg` and `exec_pc` in place (`wait until <cond>`), re-evaluating `COND_CODE` every clock cycle until true, then advances sequentially to `PC + 1` with zero branch delay slot overhead.
- **`PACE_WAIT` Stall Semantics:** A word with `PACE_WAIT` set is captured into a 64-bit hold register on the first stalled cycle (the synchronous SRAM keeps presenting the *next* word while `pc` is held) and is masked to NOP while the selected timer is non-zero. In the cycle the timer reaches zero the held word executes **exactly once** with all of its other fields active, and `pc` advances; the following word executes once, with `exec_pc` correct for relative branches.
- **Hardware Exception Traps (REQ-FR-SEQ-05):** External exception requests (`stuff_err`, latched in SBB-02) are **edge-triggered**: a rising edge immediately redirects execution by setting `exec_pc <= CSR_TRAP_VECTOR`, `pc_reg <= CSR_TRAP_VECTOR + 1`, sets `trapped` (`CSR_CORE_STATUS[1]`), and runs a **1-cycle bubble** (`trap_bubble`) addressing the synchronous SRAM directly from `exec_pc`. All instruction decode fields and side effects (branch evaluation, loop counters, immediate routing) are gated by `issue_valid` (driven directly from `active_ucode`), guaranteeing that the word fetched from the interrupted stream is completely discarded and cannot hijack `pc_reg`. Further hardware traps are **masked while `trapped` is set** and re-enabled by acknowledge (`trap_ack`, i.e. writing `1` to `CSR_IRQ_STATUS[3]`). A hardware trap is taken even while the sequencer is stalled in `PACE_WAIT`; the abandoned waiting word does not execute. The illegal-delay-slot trap and the explicit `NEXT_ADDR_SEL = 100` trap keep branch semantics (the delay slot executes).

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
- `0001` / `0010` = Pin State High / Low (evaluates `CSR_COND_PIN_SEL[3:0]`: `0..7` = synchronized physical pad `uio[7:0]`, `8` = `rx_sampled_bit` (registered SBB-02 decoded/destuffed RX bit), `9` = `bit_monitor_err` (SBB-04 bit comparator / arbitration lost), `10` = `event_latch` (SBB-05 dedicated event latch), `11` = `host_flag0` from `CSR_COND_PIN_SEL[6]` (e.g. CAN `error_passive`), `12` = `host_flag1` from `CSR_COND_PIN_SEL[7]` (e.g. CAN `bus_off`), `13` = `timer0_running`, `14` = `timer1_running`, `15` = `sync_locked` (SBB-02))
- `0011` / `0100` = Timer 0 / Timer 1 Reached Terminal Zero (in CAN stream RX mode when not transmitting, `COND_TIMER1_ZERO` evaluates the destuffed RX sample strobe `rx_dec_strobe`)
- `0101` = CRC Valid (LFSR accumulator matches `CSR_CRC_EXPECT_B0..B3`)
- `0110` / `0111` = TX FIFO Empty / TX FIFO Full
- `1000` / `1001` = RX FIFO Empty / RX FIFO Full
- `1010` = Bit-Stuffing Violation Trap (from SBB-02)
- `1011` = Bus Arbitration Lost (from SBB-04 latency-matched CAN comparator)
- `1100` = Hardware Glitch Strobe Triggered
- `1101` = TX Frame Shift Done (`TX_FRAME_DONE`, from SBB-01 TX serializer). With TX word chaining (`CSR_TX_SHIFTER_CTRL[6]`) it reports "next-word register full" instead, so microcode waits with `branch self if TX_FRAME_DONE` before the next chained `SHIFT_LOAD`
- `1110` = TX Frame Busy (`TX_FRAME_BUSY`, active-high while TX serializer is running; 0 when idle)
- `1111` = RX Frame Done (`RX_FRAME_DONE`, from SBB-01 RX deserializer)

### 1.5 Zero-Overhead Hardware Loop Subsystem (~150 standard cells)
- Eliminates compare-and-branch instructions by maintaining an 8-bit down-counter register (`loop_cnt`, internal to SBB-03; not host-readable: a host read of `0x06` returns `CSR_TRAP_VECTOR`).
- Loaded either from the microcode immediate field (`LOOP_CTRL = 01`, `IMM_DEST = 00`) or dynamically from the RX holding register (`LOOP_CTRL = 11`, `loop_load_rx`: loads `rx_holding_data[7:0] & IMM` when `IMM != 0`, or `rx_holding_data[7:0]` unmasked when `IMM = 0`; no clamping or scaling is applied in hardware, so microcode must place a ready-to-use count in the holding register).
- Decrements and auto-branches (`LOOP_CTRL = 10`) until zero is reached, incurring zero branch penalty bubbles.

### 1.6 Run, Pause, Single-Step, and Reset Execution Semantics
- **Active Execution (`core_run = 1`):** Sequencer runs continuously. The execution pipeline utilizes a **unified bubble architecture** (`bubble = run_rising || trap_bubble`): on the rising edge of `core_run` (0 $\to$ 1) or immediately following a hardware trap redirect, a 1-cycle bubble holds `exec_pc` and `pc_reg` while driving SRAM address from `exec_pc` and masking `active_ucode` to NOP (64'h0). This ensures word 0, resumed instructions, and trap handler vectors execute **exactly once**.
- **Pause / Halt Mode (`core_run = 0`):** Execution freezes cleanly without state loss. The sequencer freezes `exec_pc`, `pc_reg` (holding "what to fetch next"), `branch_taken_prev` (delay-slot tracking), loop counters, and stall registers. The SRAM macro address is driven from `exec_pc`, keeping the next instruction word continuously presented on the synchronous SRAM output. The external hardware exception trap edge detector (`ext_trap_d`) is frozen while paused, ensuring any error edge occurring while paused is latched and taken on the first cycle after resume. A pause occurring at any point—including during a trap bubble cycle—preserves `exec_pc` (pointing to the handler vector) and safely resumes into the handler without re-executing discarded words.
- **Single-Step Execution (`single_step = 1`):** Advances execution by exactly one instruction while paused (`core_run == 0`). A single step issues the instruction at `exec_pc`, updates `exec_pc <= pc_reg`, and computes `pc_reg <= next_fetch_pc` using the **identical sequential update path** as continuous execution. This guarantees by construction that branch delay slots (e.g. at address $N+1$) and branch targets (at address $T$) execute in exact sequence without being skipped or duplicated. Generates a 1-cycle `step_done` status strobe upon completion.
- **Synchronous Core Reset (`CSR_CORE_CTRL[2]` or `rst_n`):** Synchronously resets the execution pipeline to its initial state: `exec_pc <= 0`, `pc_reg <= 1`, clears `branch_taken_prev`, resets loop counters, and clears traps. While held in reset, the SRAM address is held at 0, readying word 0 for initial execution upon release into run mode.

---

## 2. Microcode Control Bitfields

Control flow is driven by bits [40:26] of the 64-bit microcode word ([SBB-08.md](SBB-08.md)):

| Bit Range | Field Name | Width | Function & Architectural Description |
|---|---|---|---|
| `[40:38]` | `NEXT_ADDR_SEL` | 3 bits | `000` = PC + 1, `001` = Relative Branch, `010` = Absolute Branch (`IMM`), `011` = Reserved (hardware relative branch; rejected by assembler), `100` = Trap Vector (`CSR_TRAP_VECTOR`), `101` = Wait Until Condition (`wait until <cond>`). |
| `[37:34]` | `COND_CODE` | 4 bits | 16-condition branch predicate selector. |
| `[33:32]` | `LOOP_CTRL` | 2 bits | `00` = NOP, `01` = Load Counter from `IMM`, `10` = Decrement & Branch if $\ne 0$, `11` = Load Counter from RX holding register (`loop_load_rx`: `rx_holding_data[7:0] & IMM` when `IMM != 0`, else `rx_holding_data[7:0]`). |
| `[31:26]` | `BRANCH_TARGET` | 6 bits | Signed relative branch offset ($-32\dots+31$), measured from the branch word's own address. |

---

## 3. Physical Area & Gate Count Breakdown

| Sub-Component | Standard Cells | Implementation Notes |
|---|---|---|
| **8-Bit PC & Next-Address Adder/Mux** | ~200 cells | Synchronous counter, signed adder, trap mux. |
| **16-Condition Evaluator Matrix** | ~150 cells | Priority multiplexer, latched condition registers. |
| **Hardware Loop Counter & Comparator** | ~150 cells | 8-bit down-counter, zero-comparator, reload shadow latch. |
| **TOTAL FOR SBB-03** | **~740 cells (735 synthesized)** | **Occupies 1–2 Tiny Tapeout tiles (~18% density across 2 tiles / ~36% in 1 tile, 10,381 µm²).** |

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
