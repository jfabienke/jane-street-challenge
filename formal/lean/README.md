# Lean 4 Kernel-Checked Formal Supplement (`formal/lean/`)

Lightweight, zero-Mathlib **Lean `4.36.0`** formalization (`leanprover/lean4:v4.36.0`) that supplements ProtoSeq's OCaml 5 compiler (`compiler/proto-dsl/`), Yosys/ABC `dprove` equivalence proofs, TLA+ models, and Kani CBMC proofs **without replacing OCaml or modifying the frozen Gate `G1` RTL** (`git diff 18493a2 HEAD -- rtl/` remains empty).

## What It Proves (Zero `sorry`, Zero `native_decide`, Zero Custom Axioms)

Every theorem is checked strictly inside Lean 4's kernel (no `sorryAx`, no `Lean.ofReduceBool` / `native_decide` / `bv_decide`, no `extern` escape hatches — verified by [`check_axioms.lean`](check_axioms.lean) and [`run_formal.sh`](run_formal.sh)).

| Module | Source RTL / Spec | Key Machine-Checked Theorems |
| :--- | :--- | :--- |
| [`ProtoSeq/IsaSpec.lean`](ProtoSeq/IsaSpec.lean) | **Auto-generated** from [`spec/isa_csr.toml`](../../spec/isa_csr.toml) | Single-source microcode bit positions, enums, and flat 128-byte CSR map |
| [`ProtoSeq/Isa.lean`](ProtoSeq/Isa.lean) | `spec/isa_csr.toml` | 28 VLIW fields partition `[63:0]` (`totalSliceWidth = 64`, every bit owned once); total 64-bit bijection `encode_decode` (`∀ w : BitVec 64`) & `decode_encode` (`∀ i : VliwInsn`); `encode_nop` / `decode_zero`; all CSR addresses `< 0x80` and pairwise distinct; `relTargetNat_eq_bv` |
| [`ProtoSeq/Sbb05FracBaud.lean`](ProtoSeq/Sbb05FracBaud.lean) | `rtl/sbb05_time/sbb05_frac_baud.sv` + `sbb05_down_counter.sv` | **Universal (`∀ N F a0 k`):** `accAfter_eq_mod`, `totalStretches_eq_div`, `totalCycles_eq`, **`zero_cumulative_drift`** (strictly `< 1` clock phase error forever), `period_jitter_le_one` (`|T_i - T_j| ≤ 1`), `exact_256_period_sum`, RTL-faithful `fromStart_phase_error_lt_two_cycles` (unstretched first tick on `start_strobe`), UART 115200 `< 10 ppm` @ 60 & 48 MHz |
| [`ProtoSeq/Sbb02Codecs.lean`](ProtoSeq/Sbb02Codecs.lean) | `rtl/sbb02_line/sbb02_{line_coder,tx_stuffer,rx_decode}.sv` | **Universal arbitrary-length (`∀ xs : List Bool`):** `nrzi_roundtrip`, `manch_roundtrip` + `manch_midbit_transition` + `manch_dc_balanced`, parameterized USB/HDLC (`n ≥ 1`, `rpol`) `usb_destuff_stuff` + `usb_stuff_no_violation` + `usb_stuff_length_bound` (`7/6` USB, `6/5` HDLC), full `usb_phy_chain_roundtrip`, parameterized CAN (`n ≥ 1` incl. `n=1` corner case) `can_destuff_stuff` + `can_stuff_no_violation` (`n ≥ 2`) + `can_stuff_length_bound` (`5/4` CAN 2.0B), `rx_decode_shannon_equiv` |
| [`ProtoSeq/Sbb03Cert.lean`](ProtoSeq/Sbb03Cert.lean) | `rtl/sbb03_seq/sbb03_{seq,pc_gen,loop_engine}.sv` | Bit-exact **`pcGen_shannon_equiv`**; **`loop_engine_exact_iterations`** (`N + 1` body execs); `decodeCtrl_matches_isa`; exact 2-register SRAM pipeline `stepSeq`; `O(n)` proof-carrying **`verifySafety_sound`**, **`verifySafety_noTrap_sound`**, and backward-potential **`verifyWcet_sound`** ("No Late Paced Edge") |
| [`ProtoSeq/HexCorpus.lean`](ProtoSeq/HexCorpus.lean) | **Auto-generated** from all 62 `compiler/proto-asm/examples/*.hex` + `timing_cert.ml` | Raw 64-bit ROM images, SHA-256 digests, clock/budget specs, and **untrusted** `(reachBits, fwd, rem)` witnesses |
| [`ProtoSeq/VerifyCorpus.lean`](ProtoSeq/VerifyCorpus.lean) | All `62/62` committed `.hex` binaries | Pure-kernel `decide` certification of **`62/62` binaries**: `all_62_programs_safe_forever` (`0` illegal delay-slot traps, `execPc < len ≤ 256`, `imm_dest == 2` gating on `BRANCH_ABS`, `0` reserved opcodes), `all_60_programs_trap_free_forever` (exact 2 intentional `NEXT_TRAP_VEC` binaries: `onewire_master`, `smbus_pec`), `all_62_programs_no_late_paced_edge` (`m ≤ tightWcet ≤ budget` on Timer 0 & Timer 1), plus 4 negative non-vacuity theorems (incl. universal rejection `∀ fwd rem` of a 3-cycle segment at `budget = 2`) |

## Translation Validation & Honest Trust Boundary

This follows the **translation-validation** pattern:
- **OCaml (`compiler/proto-dsl/`)** remains the production 3-layer protocol EDSL, compiler, and Hardcaml-style `Cyclesim` model.
- **Python (`scripts/gen_lean_artifacts.py`)** generates untrusted static reachability & backward-potential witnesses alongside exact copies of `spec/isa_csr.toml` and all `62` `.hex` files (`--check` enforces byte-exact synchronization).
- **Lean 4's kernel** checks those witnesses directly and composes them with the soundness theorems, removing the OCaml `Timing_cert` binary analyzer from the Trusted Computing Base (TCB).

**What remains in the TCB / trust boundary:**
1. Lean 4.36.0's kernel and standard axioms (`propext`, `Quot.sound`, `Classical.choice`).
2. Faithfulness of the small-step `stepSeq` / `SBB-02` / `SBB-05` Lean definitions to the frozen Gate `G1` SystemVerilog in `rtl/` — bridged experimentally and formally by the `85/85` SV regression benches, the 534 OCaml checks including `SBB-03` `Cyclesim` co-simulation, Yosys `sat` proofs (`formal/sbb02/`, `sbb04/`, `sbb06/`), and unbounded Yosys+ABC `dprove` equivalence against the `4x4` post-P&R netlist (`formal/equiv/check_equiv.sh`).
3. WCET pacing barriers (`isPacingBarrier` in `Sbb03Cert.lean`) exclude asynchronous hardware-event poll backedges, `tx_fifo_empty` FIFO-drain loops (`eth_10baset`, `can_2_0b`), `NEXT_WAIT_COND`, `timer_start`, cross-timer `pace_wait`, `halt`, and explicit `NEXT_TRAP_VEC` — matching `timing_cert.ml` transparently in the theorem statement. `verifySafety_sound` itself requires **zero** barriers or approximations.
4. Asynchronous external hardware `stuff_err` traps are outside `stepSeq` (verified by `sbb03_pc_gen.sv` hardware benches and TLA+ host-bus models).

## Subtle Hardware Observations Captured During Formalization

- **`sbb03_seq.sv:209` `BRANCH_ABS` gating:** Hardware forces `imm_val = 0` when `imm_dest ≠ IMM_DEST_BRANCH_ABS (2)`. `verifySafety` explicitly checks `imm_dest == 2` on every reachable `NEXT_BRANCH_ABS` (all `62/62` pass) and `reject_branch_abs_wrong_imm_dest` confirms violations are caught. This observation was also backported into OCaml `compiler/proto-dsl/lib/timing_cert.ml` (`Invalid_branch_abs_imm_dest` + negative test 4 in `test_c1.ml`, zero edits to frozen `rtl/`).
- **`sbb02_tx_stuffer.sv:14` CAN `n = 1` corner case:** Invertibility (`can_destuff_stuff`) holds universally for all `n ≥ 1`, while strict run-length bound `noIdenticalRunOver n` requires `n ≥ 2` (for `n = 1`, RTL resets `postRun = 0` to guarantee forward progress, allowing run length `2`).
- **`sbb05_down_counter.sv:64` initial unstretched period:** Periodic fractional reloads keep cumulative phase error strictly `< 1` clock cycle forever (`zero_cumulative_drift`), while including the unstretched initial `N`-cycle period after `start_strobe` yields `< 2` clock cycles total (`fromStart_phase_error_lt_two_cycles`).

## Reproduce

```sh
# Regenerate IsaSpec.lean and HexCorpus.lean if spec/isa_csr.toml or *.hex changes
python3 scripts/gen_lean_artifacts.py

# Check sync + scan for forbidden tokens + pure-kernel lake build + strict #print axioms audit
./formal/lean/run_formal.sh
```
