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
| [RtlRefinement.lean](ProtoSeq/RtlRefinement.lean) | Yosys translation of the SBB-03 PC generator and loop engine and the SBB-05 fractional accumulator | Seven audited results cover sign extension, accumulator behavior and drift, loop updates, PC reset and active-cycle next-PC selection, and their connection to corpus safety. |
| [CdcSync.lean](ProtoSeq/CdcSync.lean) | Digital two-stage synchronizer | Three audited results cover quiescence, settling by edge three for a held input step and the four-cycle drain margin. |

## Assumptions and proof scope

[The generator](../../scripts/gen_lean_artifacts.py) copies the ISA, raw words and budgets and supplies reachability and timing witnesses. Lean checks the witnesses independently of OCaml. The [audit](check_axioms.lean) requests 63 named theorems and permits only `propext`, `Quot.sound` and `Classical.choice`. The [routed project](../lean-gl/README.md) has a separate policy for native certificate checking.

- **Timing.** The WCET bound applies to segments between the barriers defined by `isPacingBarrier` in [Sbb03Cert.lean](ProtoSeq/Sbb03Cert.lean). Waiting on external events or FIFO drain can take arbitrarily long. Safety checks still apply across those barriers. The sequencer model excludes asynchronous external `stuff_err` traps.
- **RTL.** [Yosys translation](../../scripts/yosys_to_lean.py) is mandatory. The proof depends on faithful extraction and the stated specifications. The active PC theorem assumes reset released, the core already running, no trap bubble and no external trap request. The corpus theorem combines safety with this conditional PC result. Whole-chip lockstep is checked separately against the post-route netlist.
- **Clock crossings.** On an input step the first stage can sample either value. Stable samples resolve normally. From a settled start, the second stage updates on edge two or three for a held step. This model does not predict analog metastability or failure rates.

## Subtle Hardware Observations Captured During Formalization

- **`sbb03_seq.sv:209` `BRANCH_ABS` gating:** Hardware forces `imm_val = 0` when `imm_dest ≠ IMM_DEST_BRANCH_ABS (2)`. `verifySafety` explicitly checks `imm_dest == 2` on every reachable `NEXT_BRANCH_ABS` (all `62/62` pass) and `reject_branch_abs_wrong_imm_dest` confirms violations are caught. This observation was also backported into OCaml `compiler/proto-dsl/lib/timing_cert.ml` (`Invalid_branch_abs_imm_dest` + negative test 4 in `test_c1.ml`, zero edits to frozen `rtl/`).
- **`sbb02_tx_stuffer.sv:14` CAN `n = 1` corner case:** Invertibility (`can_destuff_stuff`) holds universally for all `n ≥ 1`, while strict run-length bound `noIdenticalRunOver n` requires `n ≥ 2` (for `n = 1`, RTL resets `postRun = 0` to guarantee forward progress, allowing run length `2`).
- **`sbb05_down_counter.sv:64` initial unstretched period:** Periodic fractional reloads keep cumulative phase error strictly `< 1` clock cycle forever (`zero_cumulative_drift`), while including the unstretched initial `N`-cycle period after `start_strobe` yields `< 2` clock cycles total (`fromStart_phase_error_lt_two_cycles`).

## Reproduce

Install Python 3, Yosys and [elan](https://github.com/leanprover/elan) with the pinned [Lean toolchain](lean-toolchain). Run from the repository root.

```sh
./formal/lean/run_formal.sh
```

The runner checks both translations against the tracked Lean files before building and auditing the project. Missing Yosys, stale inputs, incomplete reports and unexpected axioms fail the run. [Main CI](../../.github/workflows/test.yaml) and the [formal workflow](../../.github/workflows/formal.yaml) use the same command.

After an intentional change to the ISA or binaries, regenerate with `python3 scripts/gen_lean_artifacts.py`. For an intentional RTL translation update use `python3 scripts/yosys_to_lean.py`. Review the generated diff and rerun the checks.
