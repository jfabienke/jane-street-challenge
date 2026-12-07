/-!
# Universal Proofs for `SBB-05` Additive Fractional-N Phase Accumulator

Faithfully models `rtl/sbb05_time/sbb05_frac_baud.sv` (lines 25–40) and
`rtl/sbb05_time/sbb05_down_counter.sv` (lines 37–76), where:
- `next_acc = phase_acc + frac_step` (9-bit sum of two 8-bit unsigned integers)
- `carry_stretch = (frac_step != 0) && (next_acc >= 256)`
- On each `timer_zero` pulse with `frac_step != 0`: `phase_acc <= next_acc % 256`
- Each periodic reload period has length `N + (if carry_stretch then 1 else 0)` cycles
  (for `N ≥ 1`, counting down from `eff_reload = N - 1` or `N` to `0`).
- On `start_strobe`, `phase_acc` clears to `0` and the initial period is unstretched `N`.

All core theorems are proved **universally** for all `N F a0 k : Nat` with
`F < 256` and `a0 < 256` — unbounded over arbitrary trace lengths `k : ℕ`.
-/

namespace ProtoSeq.Sbb05FracBaud

/-- Exact combinational carry output (`rtl/sbb05_time/sbb05_frac_baud.sv:29`). -/
def carryStretch (a F : Nat) : Bool :=
  (F != 0) && (a + F ≥ 256)

/-- Exact next 8-bit phase accumulator value (`sbb05_frac_baud.sv:37-39`). -/
def nextAcc (a F : Nat) : Nat :=
  if F != 0 then (a + F) % 256 else a

/-- Carry as `0` or `1` cycle stretch. -/
def stretchCycles (a F : Nat) : Nat :=
  if carryStretch a F then 1 else 0

/-- Guard `(F != 0)` in RTL is algebraically redundant for `a < 256` (power-saving optimization). -/
theorem nextAcc_eq_mod {a F : Nat} (ha : a < 256) :
    nextAcc a F = (a + F) % 256 := by
  unfold nextAcc
  by_cases hF : F = 0
  · subst hF; simp [Nat.mod_eq_of_lt ha]
  · simp [hF]

theorem stretchCycles_eq_div {a F : Nat} (ha : a < 256) (hF : F < 256) :
    stretchCycles a F = (a + F) / 256 := by
  unfold stretchCycles carryStretch
  by_cases h0 : F = 0
  · subst h0; simp; omega
  · by_cases hc : a + F ≥ 256 <;> simp [h0, hc] <;> omega

/-- Phase accumulator state after `k` `timer_zero` reload pulses. -/
def accAfter (F a0 : Nat) : Nat → Nat
  | 0 => a0
  | k + 1 => nextAcc (accAfter F a0 k) F

/-- Period length (in prescaled clock cycles) of the `i`-th fractional reload. -/
def periodAt (N F a0 i : Nat) : Nat :=
  N + stretchCycles (accAfter F a0 i) F

/-- Total number of `+1` cycle stretches inserted across `k` periodic reloads. -/
def totalStretches (F a0 : Nat) : Nat → Nat
  | 0 => 0
  | k + 1 => totalStretches F a0 k + stretchCycles (accAfter F a0 k) F

/-- Total prescaled clock cycles elapsed across `k` periodic fractional reloads. -/
def totalCycles (N F a0 : Nat) : Nat → Nat
  | 0 => 0
  | k + 1 => totalCycles N F a0 k + periodAt N F a0 k

/-- Fundamental invariant: `accAfter` stays strictly `< 256`. -/
theorem accAfter_lt {F a0 : Nat} (ha : a0 < 256) :
    ∀ k, accAfter F a0 k < 256
  | 0 => ha
  | k + 1 => by
      simp only [accAfter]
      rw [nextAcc_eq_mod (accAfter_lt ha k)]
      exact Nat.mod_lt _ (by omega)

/-- Exact closed form of the phase accumulator after `k` reloads (`∀ k : ℕ`). -/
theorem accAfter_eq_mod {F a0 : Nat} (ha : a0 < 256) :
    ∀ k, accAfter F a0 k = (a0 + k * F) % 256
  | 0 => by simp [accAfter, Nat.mod_eq_of_lt ha]
  | k + 1 => by
      simp only [accAfter]
      rw [nextAcc_eq_mod (accAfter_lt ha k), accAfter_eq_mod ha k]
      have h : (a0 + (k + 1) * F) = (a0 + k * F) + F := by
        rw [Nat.add_mul, Nat.one_mul, Nat.add_assoc]
      rw [h, Nat.add_mod, Nat.mod_mod, ← Nat.add_mod]

/-- Exact closed form of total `+1` carry stretches after `k` reloads (`∀ k : ℕ`). -/
theorem totalStretches_eq_div {F a0 : Nat} (ha : a0 < 256) (hF : F < 256) :
    ∀ k, totalStretches F a0 k = (a0 + k * F) / 256
  | 0 => by simp [totalStretches]; omega
  | k + 1 => by
      simp only [totalStretches]
      rw [totalStretches_eq_div ha hF k,
          stretchCycles_eq_div (accAfter_lt ha k) hF,
          accAfter_eq_mod ha k]
      have h : a0 + (k + 1) * F = (a0 + k * F) + F := by
        rw [Nat.add_mul, Nat.one_mul, Nat.add_assoc]
      rw [h]
      omega

/-- Exact decomposition `totalCycles = k * N + totalStretches`. -/
theorem totalCycles_eq_mul_add_stretches (N F a0 : Nat) :
    ∀ k, totalCycles N F a0 k = k * N + totalStretches F a0 k
  | 0 => by simp [totalCycles, totalStretches]
  | k + 1 => by
      simp only [totalCycles, totalStretches, periodAt]
      rw [totalCycles_eq_mul_add_stretches N F a0 k, Nat.add_mul, Nat.one_mul]
      omega

/-- Exact closed-form cycle count after `k` fractional reloads (`∀ N F a0 k`). -/
theorem totalCycles_eq {N F a0 : Nat} (ha : a0 < 256) (hF : F < 256) (k : Nat) :
    totalCycles N F a0 k = k * N + (a0 + k * F) / 256 := by
  rw [totalCycles_eq_mul_add_stretches, totalStretches_eq_div ha hF]

/--
**Main Zero-Cumulative-Drift Theorem (`∀ N F k`):**
Starting from `phase_acc = 0`, comparing the actual integer cycle count
`totalCycles N F 0 k` against the exact ideal rational duration `k * (N + F / 256)`
(cleared of denominators by multiplying by `256`), the cumulative phase error is
strictly bounded within `[0, 1)` system clock cycles forever (`∀ k : ℕ`).
-/
theorem zero_cumulative_drift {N F : Nat} (hF : F < 256) (k : Nat) :
    256 * totalCycles N F 0 k ≤ k * (256 * N + F) ∧
    k * (256 * N + F) < 256 * (totalCycles N F 0 k + 1) := by
  rw [totalCycles_eq (by omega) hF k]
  simp only [Nat.zero_add]
  have hmul : k * (256 * N + F) = 256 * (k * N) + k * F := by
    rw [Nat.mul_add, ← Nat.mul_assoc, Nat.mul_comm k 256, Nat.mul_assoc]
  omega

/-- Single-period range: every reload period is either `N` or `N + 1`. -/
theorem period_is_N_or_N_succ (N F a0 i : Nat) :
    periodAt N F a0 i = N ∨ periodAt N F a0 i = N + 1 := by
  unfold periodAt stretchCycles
  cases carryStretch (accAfter F a0 i) F <;> simp

/-- Cycle-to-cycle jitter bound: any two reload periods differ by at most `1` clock cycle. -/
theorem period_jitter_le_one (N F a0 i j : Nat) :
    periodAt N F a0 i ≤ periodAt N F a0 j + 1 := by
  rcases period_is_N_or_N_succ N F a0 i with hi | hi <;>
  rcases period_is_N_or_N_succ N F a0 j with hj | hj <;> omega

/-- Exact super-period theorem: any 256 consecutive reloads sum to exactly `256 * N + F` clocks. -/
theorem exact_256_period_sum {N F a0 : Nat} (ha : a0 < 256) (hF : F < 256) :
    totalCycles N F a0 256 = 256 * N + F := by
  rw [totalCycles_eq ha hF 256]
  omega

/--
**RTL-faithful start-strobe theorem (`sbb05_down_counter.sv:64`):**
On explicit `timer start periodic`, `phase_acc` clears to `0` and the very first period
is unstretched (`N` cycles), followed by `k` fractional reloads (`k + 1` ticks total).
Over all `k + 1` ticks (`∀ k : ℕ`), cumulative phase error stays strictly `< 2` clock cycles
(the initial `< 1`-cycle constant offset plus the `< 1`-cycle fractional rounding).
-/
def totalCyclesFromStart (N F k : Nat) : Nat :=
  N + totalCycles N F 0 k

theorem fromStart_totalCycles_eq {N F : Nat} (hF : F < 256) (k : Nat) :
    totalCyclesFromStart N F k = (k + 1) * N + (k * F) / 256 := by
  unfold totalCyclesFromStart
  rw [totalCycles_eq (by omega) hF k, Nat.add_mul, Nat.one_mul]
  omega

theorem fromStart_phase_error_lt_two_cycles {N F : Nat} (hF : F < 256) (k : Nat) :
    256 * totalCyclesFromStart N F k ≤ (k + 1) * (256 * N + F) ∧
    (k + 1) * (256 * N + F) < 256 * (totalCyclesFromStart N F k + 2) := by
  rw [fromStart_totalCycles_eq hF k]
  have hmul : (k + 1) * (256 * N + F) = 256 * ((k + 1) * N) + k * F + F := by
    rw [Nat.mul_add, ← Nat.mul_assoc, Nat.mul_comm (k + 1) 256, Nat.mul_assoc]
    have hkf : (k + 1) * F = k * F + F := by rw [Nat.add_mul, Nat.one_mul]
    rw [hkf, Nat.add_assoc]
  omega

/-- Integer-exact fractional baud error check: `|256 * fClk - baud * (256 * N + F)| * 100000 < baud * (256 * N + F)` (i.e. `< 10 ppm`). -/
def baudErrorLt10Ppm (fClk baud N F : Nat) : Bool :=
  let ideal := 256 * fClk
  let synth := baud * (256 * N + F)
  let diff  := if ideal ≥ synth then ideal - synth else synth - ideal
  diff * 100000 < synth

/-- UART 115200 baud @ 60.000 MHz ASIC signoff clock (`N = 520, F = 213`): `< 10 ppm` (vs ±20,000 ppm RS-232 spec). -/
theorem uart_115200_60mhz_lt_10ppm :
    baudErrorLt10Ppm 60000000 115200 520 213 = true := by decide

/-- UART 115200 baud @ 48.000 MHz USB-FS clock (`N = 416, F = 171`): `< 10 ppm`. -/
theorem uart_115200_48mhz_lt_10ppm :
    baudErrorLt10Ppm 48000000 115200 416 171 = true := by decide

/-- Exact `0 ppm` integer profiles: USB FS (12 Mbit/s @ 48 MHz), USB LS (1.5 Mbit/s @ 24 MHz),
    10BASE-T (10 Mbit/s @ 40 MHz), and MIDI 1.0 (31.25 kbps @ 50 MHz). -/
theorem exact_zero_ppm_profiles :
    48000000 = 12000000 * 4 ∧
    24000000 = 1500000 * 16 ∧
    40000000 = 10000000 * 4 ∧
    50000000 = 31250 * 1600 := by decide

end ProtoSeq.Sbb05FracBaud
