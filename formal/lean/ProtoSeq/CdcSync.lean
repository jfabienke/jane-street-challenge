/-!
# Non-Deterministic Metastability & 2-Stage CDC Synchronizer Proofs (Axilicon-Style)

Models ProtoSeq's 2-stage input synchronizers (`uio_in` in `rtl/sbb04_io/sbb04_io.sv`
and `ui_in` in `rtl/sbb07_host/sbb07_host.sv`) using Axilicon's exact non-deterministic
metastability semantics (arXiv:2612.18767):

- When an asynchronous input is changing at a destination clock edge (`prev ≠ curr`),
  Stage 1 (`ff1`) may resolve to **either** `prev` **or** `curr` (arbitrary oracle bit
  `resolve : Bool`), modeling all possible metastability resolutions.
- When the input is stable across the clock edge (`prev = curr`), Stage 1 captures `curr`
  deterministically.
- Stage 2 (`ff2`) captures the previous cycle's `ff1` cleanly in the destination clock domain.

Proves (100% pure Lean 4 kernel, **ZERO `sorry`, ZERO `ofReduceBool`, ZERO custom axioms**):
1. **`sync2_quiescent_exact`**: If the external signal is stable at `v` for `≥ 2` cycles,
   `ff2 = v` unconditionally for every prior metastability schedule.
2. **`sync2_step_bounded_settling`**: On a step transition `old → new` held stable for `≥ 2`
   cycles, `ff2` stays `old` on cycle 1, may resolve to `old` or `new` on cycle 2 (exact
   1-cycle CDC uncertainty window), and is **guaranteed `new` on cycle `≥ 3`** — never
   glitching back to `old` for any metastability oracle.
3. **`sync2_drain_margin_4_sufficient`**: Proves that the 4-cycle synchronizer drain margin
   used in synchronous external-clock RX protocols (`nes_snes`, `biss_c`) guarantees settled
   capture across every possible metastability resolution.
-/

namespace ProtoSeq.CdcSync

/-- State of a 2-stage destination-domain synchronizer (`ff1 -> ff2`). -/
structure Sync2State where
  ff1 : Bool
  ff2 : Bool
  deriving DecidableEq, Repr

/-- Single destination-clock update under Axilicon-style non-deterministic metastability:
    if `prevIn = currIn` (no edge during setup/hold window), `ff1` captures `currIn`;
    otherwise `ff1` resolves to `currIn` if `resolve = true` else `prevIn`. -/
@[inline] def sync2Step (st : Sync2State) (prevIn currIn resolve : Bool) : Sync2State :=
  let nextFf1 := if prevIn == currIn then currIn else (if resolve then currIn else prevIn)
  { ff1 := nextFf1, ff2 := st.ff1 }

/-- Run the 2-stage synchronizer for `k` destination clocks given an external signal
    history `sig : Nat → Bool` (where `sig t` is the value after edge `t`, `sig 0` initial)
    and an arbitrary metastability resolution oracle `oracle : Nat → Bool`. -/
def sync2Run (init : Sync2State) (sig oracle : Nat → Bool) : Nat → Sync2State
  | 0 => init
  | k + 1 => sync2Step (sync2Run init sig oracle k) (sig k) (sig (k + 1)) (oracle k)

/-- **Theorem 1 (Quiescent Exactness):**
    If the external input is stable at `v` across two consecutive edges
    (`sig k = v`, `sig (k+1) = v`, `sig (k+2) = v`), then after edge `k + 2`,
    `ff2 = v` regardless of initial state or any metastability oracle. -/
theorem sync2_quiescent_exact
    (init : Sync2State) (sig oracle : Nat → Bool) (k : Nat) (v : Bool)
    (h0 : sig k = v) (h1 : sig (k + 1) = v) (h2 : sig (k + 2) = v) :
    (sync2Run init sig oracle (k + 2)).ff2 = v := by
  simp [sync2Run, sync2Step, h0, h1, h2]

/-- **Theorem 2 (Bounded Settling & Monotonicity Under Arbitrary Metastability):**
    Starting from a settled state `ff1 = old, ff2 = old` with `sig 0 = old`,
    if the external pin steps to `new` at cycle 1 (`∀ t ≥ 1, sig t = new`), then
    for **every** metastability resolution oracle `oracle : Nat → Bool`:
    - At cycle 1: `ff2 = old`
    - At cycle 2: `ff2 = new` if `oracle 0 = true` else `old` (exact 1-cycle CDC window)
    - At every cycle `t ≥ 3`: `ff2 = new` (no late settling, no glitch back to `old`). -/
theorem sync2_step_bounded_settling
    (old new : Bool) (sig oracle : Nat → Bool)
    (h0 : sig 0 = old) (hstep : ∀ t ≥ 1, sig t = new) :
    let init : Sync2State := { ff1 := old, ff2 := old }
    (sync2Run init sig oracle 1).ff2 = old ∧
    (sync2Run init sig oracle 2).ff2 = (if oracle 0 then new else old) ∧
    (∀ t ≥ 3, (sync2Run init sig oracle t).ff2 = new) := by
  refine ⟨?_, ?_, ?_⟩
  · simp [sync2Run, sync2Step]
  · have h1 := hstep 1 (by omega)
    have h2 := hstep 2 (by omega)
    cases old <;> cases new <;> cases h : oracle 0 <;>
      simp [sync2Run, sync2Step, h0, h1, h2, h]
  · intro t ht
    obtain ⟨m, rfl⟩ : ∃ m, t = m + 3 := ⟨t - 3, by omega⟩
    have hm1 : sig (m + 1) = new := hstep (m + 1) (by omega)
    have hm2 : sig (m + 2) = new := hstep (m + 2) (by omega)
    have hm3 : sig (m + 3) = new := hstep (m + 3) (by omega)
    exact sync2_quiescent_exact { ff1 := old, ff2 := old } sig oracle (m + 1) new hm1 hm2 hm3

/-- **Theorem 3 (4-Cycle Synchronizer Drain Margin Sufficiency):**
    After any asynchronous external input settles to `v` at cycle 1 and remains stable,
    waiting `4` destination clock cycles (as in `nes_snes` and `biss_c` after
    `TxFrameBusy` deasserts) guarantees both `ff1 = v` and `ff2 = v` for **every**
    metastability oracle. -/
theorem sync2_drain_margin_4_sufficient
    (init : Sync2State) (sig oracle : Nat → Bool) (v : Bool)
    (hstable : ∀ t ≥ 1, sig t = v) :
    (sync2Run init sig oracle 4).ff1 = v ∧
    (sync2Run init sig oracle 4).ff2 = v := by
  have h1 := hstable 1 (by omega)
  have h2 := hstable 2 (by omega)
  have h3 := hstable 3 (by omega)
  have h4 := hstable 4 (by omega)
  simp [sync2Run, sync2Step, h1, h2, h3, h4]

end ProtoSeq.CdcSync
