# Milestone P4 Design: Hardcaml SBB-03 Sequencer Model, Golden-Trace Co-Simulation & Lockstep RTL Equivalence

> **Status:** Design & Implementation Specification (Post-`C7` Milestone `P4`)  
> **Parent Plan:** [`docs/plans/OCAML-DSL.md` (§11, line 328 & §12 Q8)](OCAML-DSL.md)  
> **Requirements Covered:** [`docs/architecture/ARS.md`](../architecture/ARS.md) (`REQ-FR-SEQ-01..06`, `REQ-VER-SIM-01`, `REQ-VER-SIM-04`)  
> **Target Modules:** [`compiler/proto-dsl/lib/sbb03_hardcaml.ml`](../../compiler/proto-dsl/lib/sbb03_hardcaml.ml), [`sim/regress/sbb03_seq_hardcaml.v`](../../sim/regress/sbb03_seq_hardcaml.v), [`sim/regress/tb_sbb03_hardcaml_equiv.sv`](../../sim/regress/tb_sbb03_hardcaml_equiv.sv)  
> **Constraint:** Zero modifications to frozen `rtl/` or `tinytapeout/src/`.

---

## 1. Executive Summary & Architectural Goals

In [`docs/plans/OCAML-DSL.md` §11](OCAML-DSL.md#11-milestones), post-`C7` Milestone `P4` specifies:

| Step | Content | Exit Criterion |
| :--- | :--- | :--- |
| **`P4`** | Hardcaml model of the `SBB-03` sequencer against the same golden trace | Hardcaml simulation and RTL agree on the `10BASE-T` trace |

Implementing `P4` achieves three high-leverage objectives for the Jane Street Protocol Emulator ASIC submission:

1. **Direct Alignment with Jane Street's Hardware Engineering Stack ([`JANE_STREET_CHALLENGE.md` §4.2](../project/JANE_STREET_CHALLENGE.md#42-modern-hardware-description--tooling)):**
   - Demonstrates typed OCaml hardware description (`Signal`, `Bits`, `Cyclesim`, `Waveterm`, and `Rtl.Verilog` emission) side-by-side with our OCaml protocol compiler (`compiler/proto-dsl`) and frozen SystemVerilog RTL (`rtl/sbb03_seq/`).
2. **Closes the Cycle-Accurate Reference Simulator Gap (`ARS.md` `REQ-VER-SIM-01` vs. `REQ-VER-SIM-04`):**
   - While `Golden.extract_trace_from_pasm` (`REQ-VER-SIM-04`) interprets protocol specifications at the *event level*, `Sbb03_hardcaml` provides a *cycle-accurate* hardware execution model of the `SBB-03` sequencer coupled to the 1-cycle-latency `256×64` synchronous SRAM macro and `SBB-01`/`SBB-04`/`SBB-05` timer/shifter/pin state.
3. **Answers Open Question #8 (`OCAML-DSL.md` §12) with Dual Verification:**
   - Re-models all four `SBB-03` hardware components in OCaml (`sbb03_cond_eval`, `sbb03_loop_engine`, `sbb03_pc_gen`, `sbb03_seq`) sharing the exact auto-generated ISA constants from [`compiler/proto-dsl/lib/isa_csr.ml`](../../compiler/proto-dsl/lib/isa_csr.ml), simulates them natively in OCaml (`Cyclesim`), **and** emits synthesizable Verilog (`sim/regress/sbb03_seq_hardcaml.v`) verified in lockstep against the frozen SystemVerilog `rtl/sbb03_seq/sbb03_seq.sv` in `sim/regress/tb_sbb03_hardcaml_equiv.sv`.

---

## 2. System Architecture & Dataflow

```text
                      +---------------------------------------+
                      |           spec/isa_csr.toml           |
                      |   (Single Machine-Readable ISA/CSR)   |
                      +-------------------+-------------------+
                                          |
                                scripts/gen_isa_csr.py
                                          |
                      +-------------------v-------------------+
                      |  compiler/proto-dsl/lib/isa_csr.ml    |
                      +-------------------+-------------------+
                                          |
            +-----------------------------+-----------------------------+
            |                                                           |
            v                                                           v
+---------------------------------------+   +---------------------------------------+
|  OCaml Protocol Compiler (proto-dsl)  |   |  P4: Sbb03_hardcaml (OCaml RTL & Sim) |
|  • Specs.eth_10baset_spec / usb_ls    |   |  • Typed Width-Checked Signal.t DAG   |
|  • Lower.lower_to_pasm -> proto-asm   |   |  • sbb03_cond_eval (16 predicates)    |
|  • Golden.extract_trace_from_pasm     |   |  • sbb03_loop_engine (8-bit counter)  |
+-------------------+-------------------+   |  • sbb03_pc_gen (delay slot & bubble) |
                    |                       |  • sbb03_seq (hold_reg stall & traps) |
                    | 64-bit SRAM image     +-------------------+-------------------+
                    |                                           |
                    +---------------------+---------------------+
                                          |
            +-----------------------------+-----------------------------+
            |                             |                             |
            v                             v                             v
+-----------------------+   +---------------------------+   +-----------------------+
| Tier A: OCaml Cyclesim|   | Tier B: 10BASE-T & USB LS |   | Tier C: Lockstep SV   |
| • 11/11 pause, step,  |   | Golden-Trace Co-Sim       |   | Equivalence Bench     |
|   trap, loop & wait   |   | • Executes eth_10baset &  |   | • Rtl.to_verilog ->   |
|   properties from     |   |   usb_ls microcode        |   |   sbb03_seq_hardcaml.v|
|   tb_sbb03_pause.sv   |   | • Matches Golden trace &  |   | • Lockstep vs. frozen |
| • Waveterm ASCII plot |   |   tb_eth_10baset.sv       |   |   rtl/sbb03_seq/*.sv  |
+-----------------------+   +---------------------------+   +-----------------------+
```

---

## 3. Typed Hardcaml EDSL Kernel (`compiler/proto-dsl/lib/sbb03_hardcaml.ml`)

To keep `compiler/proto-dsl` 100% self-contained and reproducible (building in `< 1 s` with standard `ocaml` + `dune` and zero external opam switch breakage), `sbb03_hardcaml.ml` implements the core Hardcaml abstractions directly in OCaml:

1. **`Bits` (Fixed-Width Bitvectors):**
   - Carries explicit `(width : int, value : int64)` pairs with runtime width assertions on every combinational operator (`&:`, `|:`, `^:`, `~:`, `+:` , `-:`, `==:`, `<>:`, `mux2`, `mux`, `concat_msb`, `select`, `uresize`, `sresize`).
2. **`Signal` (Typed Combinational & Sequential Circuit DAG):**
   - Represents hardware netlists (`Wire`, `Const`, `Op2`, `Not`, `Mux2`, `Cat`, `Select`, `Reg`) with compile-time width validation and automatic Verilog netlist emission (`Rtl.to_verilog`).
3. **`Interface` (`I` and `O` Port Records):**
   - Strongly typed input record `I.t` (27 ports matching `rtl/sbb03_seq/sbb03_seq.sv` lines 16–62) and output record `O.t` (18 ports matching `rtl/sbb03_seq/sbb03_seq.sv` lines 64–89, plus internal observability taps `issue_valid`, `bubble`, `sel_pin_val`).
4. **`Cyclesim` (Cycle-Accurate Synchronous Evaluator):**
   - Evaluates two-phase synchronous clock edges (`posedge clk` updates all sequential state registers atomically from pre-clock combinational values) coupled to a `256×64` synchronous SRAM macro model (`sram_q <= mem[pc]`).
5. **`Waveterm` (ASCII Waveform Renderer):**
   - Records per-cycle signal traces and renders box-drawing ASCII timing diagrams (`┌Signals──┐┌Waves──┐`) for inspection and test diagnostics.

---

## 4. Cycle-Exact Sub-Module Specification

### 4.1 `sbb03_cond_eval` — 16-Predicate Condition Evaluator
- **Inputs:** `cond_code[3:0]`, `sync_uio_in[7:0]`, `csr_cond_pin_sel[3:0]`, 13 datapath status flags (`timer0_zero`..`rx_frame_done`), and 8 ISA 2.5 internal condition flags (`rx_sampled_bit`..`sync_locked`).
- **Pin/Internal Selector (`sel_pin_val`):**
  - `csr_cond_pin_sel = 0..7`: `sync_uio_in[csr_cond_pin_sel[2:0]]`
  - `8`: `rx_sampled_bit`, `9`: `bit_monitor_err`, `10`: `event_latch`, `11`: `host_flag0`, `12`: `host_flag1`, `13`: `timer0_running`, `14`: `timer1_running`, `15`: `sync_locked`.
- **16-Way Predicate Vector (`cond_vec[15:0]`):**
  - `0`: `1'b1` (`COND_ALWAYS`), `1`: `sel_pin_val` (`COND_PIN_HIGH`), `2`: `~sel_pin_val` (`COND_PIN_LOW`), `3`: `timer0_zero`, `4`: `timer1_zero`, `5`: `crc_valid`, `6`: `tx_fifo_empty`, `7`: `tx_fifo_full`, `8`: `rx_fifo_empty`, `9`: `rx_fifo_full`, `10`: `stuff_err`, `11`: `arb_lost`, `12`: `glitch_trig`, `13`: `tx_frame_done`, `14`: `tx_frame_busy`, `15`: `rx_frame_done`.

### 4.2 `sbb03_loop_engine` — Zero-Overhead Hardware Loop Counter
- **State:** `loop_cnt[7:0]` (resets to `8'd0` on `rst_n = 0`).
- **Combinational Output:** `loop_branch_req = (loop_ctrl == LOOP_DECR_BRANCH) && (loop_cnt != 8'd0)`.
- **Sequential Update (gated by `issue_valid`):**
  - `LOOP_LOAD` (`2'b01`): `loop_cnt <= is_loop_imm ? raw_imm_val : 8'd0`
  - `LOOP_LOAD_RX` (`2'b11`): `loop_cnt <= (eff_imm != 8'd0) ? (rx_field_val & eff_imm) : rx_field_val`
  - `LOOP_DECR_BRANCH` (`2'b10`) when `loop_cnt != 8'd0`: `loop_cnt <= loop_cnt - 8'd1`

### 4.3 `sbb03_pc_gen` — 8-Bit Program Counter, Delay Slot & Bubble Generator
- **State:**
  - `pc_reg[7:0]` (resets to `8'd1`)
  - `exec_pc[7:0]` (resets to `8'd0`)
  - `core_run_d` (resets to `1'b0`; `run_rising = core_run && !core_run_d`)
  - `trap_bubble` (resets to `1'b0`; `bubble = run_rising || trap_bubble`)
  - `branch_taken_prev` (`in_delay_slot`, resets to `1'b0`)
  - `illegal_insn_trap`, `trap_triggered`, `ext_trap_d` (all reset to `1'b0`)
- **SRAM Address Bus (`pc`):**
  $$\mathtt{pc} = (\neg \mathtt{core\_run} \land \neg \mathtt{single\_step}) \lor \mathtt{bubble} \;?\; \mathtt{exec\_pc} : \mathtt{pc\_reg}$$
- **Next-Fetch Address (`next_fetch_pc`):**
  - Rule-0 relative target: `rel_target = (exec_pc + sext8(branch_target)) & 0xFF`
  - Priority: `is_loop_branch` (`loop_branch_req`) overrides `next_addr_sel`.
  - Delay-slot violation (`branch_taken_prev && branch_evaluated`) or `NEXT_TRAP_VEC` redirects `next_fetch_pc` to `csr_trap_vector` and sets `trap_triggered <= 1'b1`.
  - Hardware exception (`hw_trap = stuff_err && !ext_trap_d && !trapped`): immediately sets `exec_pc <= csr_trap_vector`, `pc_reg <= (csr_trap_vector + 1) & 0xFF`, `trap_triggered <= 1'b1`, `trap_bubble <= 1'b1`, and clears `branch_taken_prev`.

### 4.4 `sbb03_seq` — Stall Hold Register (`hold_reg`) & Top-Level Issue Logic
- **State:** `hold_reg[63:0]` (`reset=0`), `hold_valid` (`reset=0`), `trapped` (`reset=0`), `step_done` (`reset=0`).
- **Instruction Selection:** `current_instr = hold_valid ? hold_reg : instr_word`.
- **Sequence Gating:**
  - `run_no_pace = (core_run || single_step) && !bubble && (!pace_wait || active_timer_zero)`
  - `issue_valid = run_no_pace && (!is_wait_cond || cond_met)`
  - `stall_req = (core_run || single_step) && !bubble && !issue_valid`
  - `active_ucode = issue_valid ? current_instr : 64'd0`
- **Hold Capture on Stall:**
  - On the first stalled cycle (`stall_req && !hold_valid`), `hold_reg <= instr_word` and `hold_valid <= 1'b1` before the synchronous SRAM output advances to `mem[pc_reg]`.
  - On release (`!stall_req && !bubble`), `hold_reg` executes once and `hold_valid <= 1'b0`.
  - On `trap_triggered`, `hold_valid <= 1'b0` (any stalled instruction is abandoned).

---

## 5. Verification Plan

1. **Tier A — OCaml `Cyclesim` 11-Property Suite (`compiler/proto-dsl/test/test_c1.ml`):**
   - Runs all 11 property suites from `sim/regress/tb_sbb03_pause.sv` natively against `Sbb03_hardcaml.Cyclesim` during `dune runtest`.
2. **Tier B — `10BASE-T` (`eth_10baset`) & `USB 1.1` (`usb_ls`) Golden-Trace Co-Simulation (`compiler/proto-dsl/test/test_c1.ml`):**
   - Loads the compiled 64-bit microcode words of `Specs.eth_10baset_spec` (and `Specs.usb_ls_spec`) into `Sbb03_hardcaml`'s `256×64` SRAM + peripheral environment simulator (`ProtoEnv`).
   - Exercises:
     1. **10BASE-T Normal TX + `TP_IDL` + `IFG` + `16 ms` `NLP` Link Pulse:** Verifies carrier sense deferral (`CSR_EVENT_LATCH_CTRL = 0x9A`), frame TX completion (`CSR_TX_SHIFTER_CTRL`), `250 ns` `TP_IDL`, `96`-bit `IFG`, and prescaler switching (`CSR_PRESCALER_DIV = 6` $\leftrightarrow$ `0`) for the `100 ns` link pulse.
     2. **10BASE-T CSMA/CD Collision + `32`-Bit Jam + Abort Restore:** Triggers `event_latch` mid-frame, verifies the 5-clock NLP filter, executes 32 iterations of `jam_loop` (`loop_load 31` + `loop_decr`), and verifies `CSR_TX_SHIFTER_CTRL` restoration to `0x41`.
   - Asserts that the `Sbb03_hardcaml` executed event trace matches `Golden.extract_trace_from_pasm` and the RTL bench expectations.
3. **Tier C — Lockstep SystemVerilog Co-Simulation (`sim/regress/tb_sbb03_hardcaml_equiv.sv`):**
   - Instantiates frozen `rtl/sbb03_seq/sbb03_seq.sv` and generated `sim/regress/sbb03_seq_hardcaml.v` in lockstep across all 11 pause/trap/loop/wait tests, `eth_10baset.hex` execution, and 1,000 cycles of pseudo-random stimulus, checking all 18 output ports every clock cycle (`0` mismatches).
