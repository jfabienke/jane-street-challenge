/-!
# Universal Arbitrary-Length Proofs for `SBB-02` Line Coders & Bit Stuffers

Models the exact algorithms implemented in:
- `rtl/sbb02_line/sbb02_line_coder.sv` (NRZI `mod=01`, Manchester `mod=10` with polarity `pol`)
- `rtl/sbb02_line/sbb02_tx_stuffer.sv` (USB/HDLC `rule=1` with polarity `rpol`, CAN `rule=0`)
- `rtl/sbb02_line/sbb02_rx_decode.sv` (NRZI decode, Manchester decode, destuffer, Shannon muxes)

Whereas bounded model checking (`formal/sbb02/`) checks finite clock depths on the RTL,
these theorems hold universally for **every bitstream length `xs : List Bool`** (`∀ n : ℕ`).
-/

namespace ProtoSeq.Sbb02Codecs

-- ============================================================================
-- 1. NRZI Line Codec (sbb02_line_coder.sv:67, sbb02_rx_decode.sv:148-150)
--    0 toggles the wire level; 1 holds the wire level. Idle level = true (1).
-- ============================================================================

def nrziEncode (prev : Bool) : List Bool → List Bool
  | [] => []
  | b :: bs =>
      let lvl := xor prev (!b)
      lvl :: nrziEncode lvl bs

def nrziDecode (prev : Bool) : List Bool → List Bool
  | [] => []
  | lvl :: lvls =>
      let b := (lvl == prev)
      b :: nrziDecode lvl lvls

theorem nrzi_roundtrip : ∀ (prev : Bool) (xs : List Bool),
    nrziDecode prev (nrziEncode prev xs) = xs
  | _, [] => rfl
  | prev, b :: bs => by
      simp only [nrziEncode, nrziDecode]
      have hb : (xor prev (!b) == prev) = b := by cases prev <;> cases b <;> rfl
      rw [hb, nrzi_roundtrip]

theorem nrzi_encode_length : ∀ (prev : Bool) (xs : List Bool),
    (nrziEncode prev xs).length = xs.length
  | _, [] => rfl
  | prev, _ :: bs => by simp [nrziEncode, nrzi_encode_length]

-- ============================================================================
-- 2. Manchester Line Codec (sbb02_line_coder.sv:66,68, sbb02_rx_decode.sv:107)
--    Each bit b emits (firstHalf, secondHalf) = (!(b ^ pol), b ^ pol).
--    pol = false: IEEE 802.3 Clause 14 (1 = low-to-high, 0 = high-to-low).
-- ============================================================================

def manchEncode (pol : Bool) : List Bool → List (Bool × Bool)
  | [] => []
  | b :: bs =>
      let x := xor b pol
      (!x, x) :: manchEncode pol bs

def manchDecode (pol : Bool) : List (Bool × Bool) → Option (List Bool)
  | [] => some []
  | (h0, h1) :: rest =>
      if h0 == h1 then none
      else (manchDecode pol rest).map (fun bs => xor h1 pol :: bs)

theorem manch_roundtrip : ∀ (pol : Bool) (xs : List Bool),
    manchDecode pol (manchEncode pol xs) = some xs
  | _, [] => rfl
  | pol, b :: bs => by
      simp only [manchEncode, manchDecode]
      have hne : ((!(xor b pol)) == xor b pol) = false := by cases b <;> cases pol <;> rfl
      have hinv : xor (xor b pol) pol = b := by cases b <;> cases pol <;> rfl
      rw [hne]; simp [manch_roundtrip, hinv]

/-- Every Manchester-encoded bit cell has a guaranteed mid-bit transition (self-clocking). -/
theorem manch_midbit_transition (pol : Bool) (xs : List Bool) :
    ∀ c ∈ manchEncode pol xs, c.1 ≠ c.2 := by
  induction xs with
  | nil => intro c hc; cases hc
  | cons b bs ih =>
      intro c hc
      simp only [manchEncode, List.mem_cons] at hc
      rcases hc with rfl | hmem
      · cases b <;> cases pol <;> decide
      · exact ih c hmem

/-- Every Manchester frame is strictly DC-balanced (equal counts of `true` and `false` halves). -/
def countHalves (v : Bool) : List (Bool × Bool) → Nat
  | [] => 0
  | (h0, h1) :: rest => (if h0 == v then 1 else 0) + (if h1 == v then 1 else 0) + countHalves v rest

theorem manch_dc_balanced (pol : Bool) (xs : List Bool) :
    countHalves true (manchEncode pol xs) = xs.length ∧
    countHalves false (manchEncode pol xs) = xs.length := by
  induction xs with
  | nil => simp [manchEncode, countHalves]
  | cons b bs ih =>
      rcases ih with ⟨ht, hf⟩
      cases b <;> cases pol <;> simp [manchEncode, countHalves, ht, hf] <;> omega

-- ============================================================================
-- 3. Parameterized USB / HDLC Bit-Stuffer & Destuffer (CSR_STUFFER_CONFIG[5]=1)
--    Matches sbb02_tx_stuffer.sv:107-116 & sbb02_rx_decode.sv:192-296.
--    When `rpol = false`: counts consecutive `1`s; after `n` ones inserts `0`.
--    When `rpol = true`:  counts consecutive `0`s; after `n` zeros inserts `1`.
-- ============================================================================

/-- Stateful USB/HDLC TX stuffer emitting a stuff bit immediately after completing `n` run bits. -/
def usbStuffAux (n : Nat) (rpol : Bool) (run : Nat) : List Bool → List Bool
  | [] => []
  | b :: bs =>
      if xor b rpol then
        if run + 1 == n then
          b :: rpol :: usbStuffAux n rpol 0 bs
        else
          b :: usbStuffAux n rpol (run + 1) bs
      else
        b :: usbStuffAux n rpol 0 bs

def usbStuff (n : Nat) (rpol : Bool) (xs : List Bool) : List Bool :=
  usbStuffAux n rpol 0 xs

/-- Stateful USB/HDLC RX destuffer returning `none` on a run-length violation (`stuff_err`). -/
def usbDestuffAux (n : Nat) (rpol : Bool) (run : Nat) : List Bool → Option (List Bool)
  | [] => some []
  | b :: bs =>
      if run == n then
        if b == rpol then
          usbDestuffAux n rpol 0 bs
        else
          none
      else
        let run' := if xor b rpol then run + 1 else 0
        (usbDestuffAux n rpol run' bs).map (b :: ·)

def usbDestuff (n : Nat) (rpol : Bool) (ys : List Bool) : Option (List Bool) :=
  usbDestuffAux n rpol 0 ys

private theorem usb_destuff_stuff_aux (n : Nat) (rpol : Bool) :
    ∀ (xs : List Bool) (run : Nat), run < n →
      usbDestuffAux n rpol run (usbStuffAux n rpol run xs) = some xs
  | [], _, _ => rfl
  | b :: bs, run, hrun => by
      have hne : (run == n) = false := by simp; omega
      by_cases hxr : xor b rpol = true
      · by_cases hhit : run + 1 = n
        · simp only [usbStuffAux, hxr, hhit, beq_self_eq_true, ↓reduceIte,
                     usbDestuffAux, hne, Bool.false_eq_true]
          have h0 : 0 < n := by omega
          rw [usb_destuff_stuff_aux n rpol bs 0 h0]
          rfl
        · have hbeq : (run + 1 == n) = false := by simp [hhit]
          simp only [usbStuffAux, hxr, hbeq, ↓reduceIte, Bool.false_eq_true,
                     usbDestuffAux, hne]
          have hlt : run + 1 < n := by omega
          rw [usb_destuff_stuff_aux n rpol bs (run + 1) hlt]
          rfl
      · have hxf : xor b rpol = false := by cases h : xor b rpol <;> simp_all
        simp only [usbStuffAux, hxf, Bool.false_eq_true, ↓reduceIte,
                   usbDestuffAux, hne]
        have h0 : 0 < n := by omega
        rw [usb_destuff_stuff_aux n rpol bs 0 h0]
        rfl

/-- **Universal USB/HDLC Invertibility (`∀ n ≥ 1, ∀ rpol, ∀ xs : List Bool`).** -/
theorem usb_destuff_stuff {n : Nat} (hn : n ≥ 1) (rpol : Bool) (xs : List Bool) :
    usbDestuff n rpol (usbStuff n rpol xs) = some xs :=
  usb_destuff_stuff_aux n rpol xs 0 (by omega)

/-- Predicate: `ys` never contains `> n` consecutive bits equal to `target` (starting from run `r`). -/
def noRunOverAux (target : Bool) (n r : Nat) : List Bool → Bool
  | [] => r ≤ n
  | b :: bs =>
      let r' := if b == target then r + 1 else 0
      decide (r' ≤ n) && noRunOverAux target n r' bs

def noRunOver (target : Bool) (n : Nat) (ys : List Bool) : Bool :=
  noRunOverAux target n 0 ys

private theorem beq_not_eq_xor (b rpol : Bool) : (b == !rpol) = xor b rpol := by
  cases b <;> cases rpol <;> rfl

private theorem usb_stuff_no_run_aux (n : Nat) (rpol : Bool) :
    ∀ (xs : List Bool) (run : Nat), run < n →
      noRunOverAux (!rpol) n run (usbStuffAux n rpol run xs) = true
  | [], run, hrun => by simp [usbStuffAux, noRunOverAux]; omega
  | b :: bs, run, hrun => by
      by_cases hxr : xor b rpol = true
      · have hbt : (b == !rpol) = true := by rw [beq_not_eq_xor]; exact hxr
        have hrt : (rpol == !rpol) = false := by cases rpol <;> rfl
        by_cases hhit : run + 1 = n
        · simp only [usbStuffAux, hxr, hhit, beq_self_eq_true, ↓reduceIte,
                     noRunOverAux, hbt, hrt, Bool.false_eq_true, Nat.le_refl,
                     Nat.zero_le, decide_true, Bool.true_and]
          exact usb_stuff_no_run_aux n rpol bs 0 (by omega)
        · have hbeq : (run + 1 == n) = false := by simp [hhit]
          simp only [usbStuffAux, hxr, hbeq, ↓reduceIte, Bool.false_eq_true,
                     noRunOverAux, hbt]
          have hle : decide (run + 1 ≤ n) = true := by simp; omega
          rw [hle, Bool.true_and]
          exact usb_stuff_no_run_aux n rpol bs (run + 1) (by omega)
      · have hxf : xor b rpol = false := by cases h : xor b rpol <;> simp_all
        have hbt : (b == !rpol) = false := by rw [beq_not_eq_xor]; exact hxf
        simp only [usbStuffAux, hxf, Bool.false_eq_true, ↓reduceIte,
                   noRunOverAux, hbt, Nat.zero_le, decide_true, Bool.true_and]
        exact usb_stuff_no_run_aux n rpol bs 0 (by omega)

/-- **Universal Run-Length Guarantee:** `usbStuff n rpol xs` never has `n + 1` consecutive run bits. -/
theorem usb_stuff_no_violation {n : Nat} (hn : n ≥ 1) (rpol : Bool) (xs : List Bool) :
    noRunOver (!rpol) n (usbStuff n rpol xs) = true :=
  usb_stuff_no_run_aux n rpol xs 0 (by omega)

private theorem usb_stuff_len_aux (n : Nat) (rpol : Bool) :
    ∀ (xs : List Bool) (run : Nat), run < n →
      n * (usbStuffAux n rpol run xs).length ≤ (n + 1) * xs.length + run
  | [], run, _ => by simp [usbStuffAux]
  | b :: bs, run, hrun => by
      by_cases hxr : xor b rpol = true
      · by_cases hhit : run + 1 = n
        · simp only [usbStuffAux, hxr, hhit, beq_self_eq_true, ↓reduceIte, List.length_cons]
          have ih := usb_stuff_len_aux n rpol bs 0 (by omega)
          have h1 : n * ((usbStuffAux n rpol 0 bs).length + 1 + 1) =
                    n * (usbStuffAux n rpol 0 bs).length + 2 * n := by
            simp [Nat.mul_add]; omega
          have h2 : (n + 1) * (bs.length + 1) = (n + 1) * bs.length + n + 1 := by
            simp [Nat.mul_add]; omega
          omega
        · have hbeq : (run + 1 == n) = false := by simp [hhit]
          simp only [usbStuffAux, hxr, hbeq, ↓reduceIte, Bool.false_eq_true, List.length_cons]
          have ih := usb_stuff_len_aux n rpol bs (run + 1) (by omega)
          have h1 : n * ((usbStuffAux n rpol (run + 1) bs).length + 1) =
                    n * (usbStuffAux n rpol (run + 1) bs).length + n := by
            simp [Nat.mul_add]
          have h2 : (n + 1) * (bs.length + 1) = (n + 1) * bs.length + n + 1 := by
            simp [Nat.mul_add]; omega
          omega
      · have hxf : xor b rpol = false := by cases h : xor b rpol <;> simp_all
        simp only [usbStuffAux, hxf, Bool.false_eq_true, ↓reduceIte, List.length_cons]
        have ih := usb_stuff_len_aux n rpol bs 0 (by omega)
        have h1 : n * ((usbStuffAux n rpol 0 bs).length + 1) =
                  n * (usbStuffAux n rpol 0 bs).length + n := by
          simp [Nat.mul_add]
        have h2 : (n + 1) * (bs.length + 1) = (n + 1) * bs.length + n + 1 := by
          simp [Nat.mul_add]; omega
        omega

/-- **Universal Worst-Case Expansion Bound:** `n * |stuff(xs)| ≤ (n + 1) * |xs|`. -/
theorem usb_stuff_length_bound {n : Nat} (hn : n ≥ 1) (rpol : Bool) (xs : List Bool) :
    n * (usbStuff n rpol xs).length ≤ (n + 1) * xs.length := by
  simpa [usbStuff] using usb_stuff_len_aux n rpol xs 0 (by omega)

/-- Specialized USB 1.1/2.0 (6 consecutive 1s) full TX/RX PHY chain: `destuff ∘ nrziDec ∘ nrziEnc ∘ stuff = id`. -/
theorem usb_phy_chain_roundtrip (xs : List Bool) :
    usbDestuff 6 false (nrziDecode true (nrziEncode true (usbStuff 6 false xs))) = some xs := by
  rw [nrzi_roundtrip]
  exact usb_destuff_stuff (by omega) false xs

theorem usb_6ones_expansion_bound (xs : List Bool) :
    6 * (usbStuff 6 false xs).length ≤ 7 * xs.length :=
  usb_stuff_length_bound (by omega) false xs

theorem hdlc_5ones_expansion_bound (xs : List Bool) :
    5 * (usbStuff 5 false xs).length ≤ 6 * xs.length :=
  usb_stuff_length_bound (by omega) false xs

-- ============================================================================
-- 4. Parameterized CAN Bit-Stuffer & Destuffer (CSR_STUFFER_CONFIG[5]=0)
--    Matches sbb02_tx_stuffer.sv:108-116 & sbb02_rx_decode.sv:289-296:
--    After `n` identical bits, insert `!run_val`. The inserted stuff bit
--    counts as bit 1 of the next run when `n ≥ 2` (or 0 when `n = 1`!).
-- ============================================================================

def canStuffAux (n run : Nat) (rval : Bool) : List Bool → List Bool
  | [] => []
  | b :: bs =>
      let r' := if run == 0 || b != rval then 1 else run + 1
      if r' == n then
        let postRun := if n == 1 then 0 else 1
        b :: (!b) :: canStuffAux n postRun (!b) bs
      else
        b :: canStuffAux n r' b bs

def canStuff (n : Nat) (xs : List Bool) : List Bool :=
  canStuffAux n 0 true xs

def canDestuffAux (n run : Nat) (rval : Bool) : List Bool → Option (List Bool)
  | [] => some []
  | b :: bs =>
      if run == n then
        if b == !rval then
          let postRun := if n == 1 then 0 else 1
          canDestuffAux n postRun b bs
        else
          none
      else
        let r' := if run == 0 || b != rval then 1 else run + 1
        (canDestuffAux n r' b bs).map (b :: ·)

def canDestuff (n : Nat) (xs : List Bool) : Option (List Bool) :=
  canDestuffAux n 0 true xs

private theorem can_destuff_stuff_aux (n : Nat) :
    ∀ (xs : List Bool) (run : Nat) (rval : Bool), run < n →
      canDestuffAux n run rval (canStuffAux n run rval xs) = some xs
  | [], _, _, _ => rfl
  | b :: bs, run, rval, hrun => by
      have hne : (run == n) = false := by simp; omega
      let r' := if (run == 0 || b != rval) = true then 1 else run + 1
      have hr'_le : r' ≤ n := by
        dsimp [r']; split <;> omega
      by_cases hhit : r' = n
      · have hrunEq : (if (run == 0 || b != rval) = true then 1 else run + 1) = n := hhit
        simp only [canStuffAux, hrunEq, beq_self_eq_true, ↓reduceIte,
                   canDestuffAux, hne, Bool.false_eq_true]
        have hpost : (if (n == 1) = true then 0 else 1) < n := by
          by_cases hn1 : n = 1 <;> simp [hn1] <;> omega
        rw [can_destuff_stuff_aux n bs _ (!b) hpost]
        rfl
      · have hbeq : (r' == n) = false := by simp [hhit]
        simp only [canStuffAux]
        change canDestuffAux n run rval
          (if (r' == n) = true then b :: (!b) :: canStuffAux n (if (n == 1) = true then 0 else 1) (!b) bs
           else b :: canStuffAux n r' b bs) = some (b :: bs)
        simp only [hbeq, Bool.false_eq_true, ↓reduceIte, canDestuffAux, hne]
        change Option.map (b :: ·) (canDestuffAux n r' b (canStuffAux n r' b bs)) = some (b :: bs)
        rw [can_destuff_stuff_aux n bs r' b (by omega)]
        rfl

/-- **Universal CAN Bit-Stuffing Invertibility (`∀ n ≥ 1`, incl. CAN `n=5` and corner case `n=1`).** -/
theorem can_destuff_stuff {n : Nat} (hn : n ≥ 1) (xs : List Bool) :
    canDestuff n (canStuff n xs) = some xs :=
  can_destuff_stuff_aux n xs 0 true (by omega)

/-- Predicate: `ys` never contains `> n` consecutive identical bits. -/
def noIdenticalRunOverAux (n r : Nat) (rval : Bool) : List Bool → Bool
  | [] => r ≤ n
  | b :: bs =>
      let r' := if r == 0 || b != rval then 1 else r + 1
      decide (r' ≤ n) && noIdenticalRunOverAux n r' b bs

def noIdenticalRunOver (n : Nat) (ys : List Bool) : Bool :=
  noIdenticalRunOverAux n 0 true ys

private theorem can_stuff_no_run_aux (n : Nat) (hn : n ≥ 2) :
    ∀ (xs : List Bool) (run : Nat) (rval : Bool), run < n →
      noIdenticalRunOverAux n run rval (canStuffAux n run rval xs) = true
  | [], run, _, hrun => by simp [canStuffAux, noIdenticalRunOverAux]; omega
  | b :: bs, run, rval, hrun => by
      let r' := if (run == 0 || b != rval) = true then 1 else run + 1
      have hr'_le : r' ≤ n := by dsimp [r']; split <;> omega
      have hnb : ((!b) != b) = true := by cases b <;> rfl
      by_cases hhit : r' = n
      · have hrunEq : (if (run == 0 || b != rval) = true then 1 else run + 1) = n := hhit
        simp only [canStuffAux, hrunEq, beq_self_eq_true, ↓reduceIte,
                   noIdenticalRunOverAux, Nat.le_refl, decide_true, Bool.true_and,
                   hnb, Bool.or_true]
        have h1le : decide (1 ≤ n) = true := by simp; omega
        have hne1 : (n == 1) = false := by simp; omega
        rw [h1le, Bool.true_and, hne1]; simp only [Bool.false_eq_true, ↓reduceIte]
        exact can_stuff_no_run_aux n hn bs 1 (!b) (by omega)
      · have hbeq : (r' == n) = false := by simp [hhit]
        simp only [canStuffAux]
        change noIdenticalRunOverAux n run rval
          (if (r' == n) = true then b :: (!b) :: canStuffAux n (if (n == 1) = true then 0 else 1) (!b) bs
           else b :: canStuffAux n r' b bs) = true
        simp only [hbeq, Bool.false_eq_true, ↓reduceIte, noIdenticalRunOverAux]
        change (decide (r' ≤ n) && noIdenticalRunOverAux n r' b (canStuffAux n r' b bs)) = true
        have hle : decide (r' ≤ n) = true := by simp; omega
        rw [hle, Bool.true_and]
        exact can_stuff_no_run_aux n hn bs r' b (by omega)

/-- **Universal CAN Run-Length Guarantee (`∀ n ≥ 2`, incl. CAN 2.0B `n=5`):**
    `canStuff n xs` never contains `n + 1` consecutive identical bits.
    (For `n = 1`, `sbb02_tx_stuffer.sv:14` intentionally sets `postRun = 0` to guarantee
    forward progress, yielding `canStuff 1 [true, false] = [true, false, false, true]`
    which has run length 2 while remaining strictly invertible by `can_destuff_stuff`.) -/
theorem can_stuff_no_violation {n : Nat} (hn : n ≥ 2) (xs : List Bool) :
    noIdenticalRunOver n (canStuff n xs) = true :=
  can_stuff_no_run_aux n hn xs 0 true (by omega)

private theorem can_stuff_len_aux (n : Nat) (hn : n ≥ 2) :
    ∀ (xs : List Bool) (run : Nat) (rval : Bool), run < n →
      (n - 1) * (canStuffAux n run rval xs).length ≤ n * xs.length + (if run == 0 then 0 else run - 1)
  | [], run, _, _ => by simp [canStuffAux]
  | b :: bs, run, rval, hrun => by
      let r' := if (run == 0 || b != rval) = true then 1 else run + 1
      have hr'_bounds : 1 ≤ r' ∧ r' ≤ n := by dsimp [r']; split <;> omega
      have hne1 : (n == 1) = false := by simp; omega
      have hpot : r' - 1 ≤ (if run == 0 then 0 else run - 1) + 1 := by
        dsimp [r']; by_cases hr0 : run = 0 <;> simp [hr0] <;> split <;> omega
      by_cases hhit : r' = n
      · simp only [canStuffAux]
        change (n - 1) *
          (if (r' == n) = true then b :: (!b) :: canStuffAux n (if (n == 1) = true then 0 else 1) (!b) bs
           else b :: canStuffAux n r' b bs).length ≤
          n * (b :: bs).length + (if run == 0 then 0 else run - 1)
        simp only [hhit, beq_self_eq_true, ↓reduceIte, hne1, Bool.false_eq_true, List.length_cons]
        have ih := can_stuff_len_aux n hn bs 1 (!b) (by omega)
        simp only [show (1 == 0) = false from rfl, Bool.false_eq_true, ↓reduceIte, Nat.sub_self, Nat.add_zero] at ih
        have hlhs : (n - 1) * ((canStuffAux n 1 (!b) bs).length + 1 + 1) =
                    (n - 1) * (canStuffAux n 1 (!b) bs).length + 2 * (n - 1) := by
          simp [Nat.mul_add]; omega
        have hrhs : n * (bs.length + 1) = n * bs.length + n := by
          simp [Nat.mul_add]
        omega
      · have hbeq : (r' == n) = false := by simp [hhit]
        simp only [canStuffAux]
        change (n - 1) *
          (if (r' == n) = true then b :: (!b) :: canStuffAux n (if (n == 1) = true then 0 else 1) (!b) bs
           else b :: canStuffAux n r' b bs).length ≤
          n * (b :: bs).length + (if run == 0 then 0 else run - 1)
        simp only [hbeq, Bool.false_eq_true, ↓reduceIte, List.length_cons]
        have ih := can_stuff_len_aux n hn bs r' b (by omega)
        have hr'_nz : (r' == 0) = false := by simp; omega
        simp only [hr'_nz, Bool.false_eq_true, ↓reduceIte] at ih
        have hlhs : (n - 1) * ((canStuffAux n r' b bs).length + 1) =
                    (n - 1) * (canStuffAux n r' b bs).length + (n - 1) := by
          simp [Nat.mul_add]
        have hrhs : n * (bs.length + 1) = n * bs.length + n := by
          simp [Nat.mul_add]
        omega

/-- **Universal CAN Worst-Case Expansion Bound (`∀ n ≥ 2`):**
    Because inserted stuff bits count as the first bit of the next alternating run,
    a stuff bit can occur after every `n - 1` subsequent data bits (after the initial `n`),
    yielding `(n - 1) * |canStuff n xs| ≤ n * |xs|`. -/
theorem can_stuff_length_bound {n : Nat} (hn : n ≥ 2) (xs : List Bool) :
    (n - 1) * (canStuff n xs).length ≤ n * xs.length := by
  simpa [canStuff] using can_stuff_len_aux n hn xs 0 true (by omega)

/-- Specialized CAN 2.0B (`n = 5`): at most `5/4` expansion (`4 * |stuffed| ≤ 5 * |raw|`). -/
theorem can_2_0b_expansion_bound (xs : List Bool) :
    4 * (canStuff 5 xs).length ≤ 5 * xs.length :=
  can_stuff_length_bound (n := 5) (by omega) xs

-- ============================================================================
-- 5. Equivalence of Shannon-expanded RX strobe mux (sbb02_rx_decode.sv:148-221)
-- ============================================================================

theorem rx_decode_shannon_equiv
    (rxPin manch nrzi irda mBit prevLvl irBit0 irBit1 stuffExp flush strobeEn atStuff : Bool) :
    let bPre0 := if manch then mBit else if nrzi then !prevLvl else if irda then irBit0 else false
    let bPre1 := if manch then mBit else if nrzi then prevLvl else if irda then irBit1 else true
    let bPre  := if rxPin then bPre1 else bPre0
    let ok0   := (bPre0 == stuffExp)
    let ok1   := (bPre1 == stuffExp)
    let ok    := if rxPin then ok1 else ok0
    let st0   := flush || (strobeEn && !(atStuff && ok0))
    let st1   := flush || (strobeEn && !(atStuff && ok1))
    let stRtl := if rxPin then st1 else st0
    let stSpec := flush || (strobeEn && !(atStuff && (bPre == stuffExp)))
    ok = (bPre == stuffExp) ∧ stRtl = stSpec := by
  cases rxPin <;> simp

end ProtoSeq.Sbb02Codecs
