import ProtoSeq.Isa

/-!
# Verified `SBB-03` Small-Step Semantics & Proof-Carrying Binary Certifier

Formalizes the exact synchronous SRAM 1-cycle delay-slot sequencer in:
- `rtl/sbb03_seq/sbb03_pc_gen.sv` (2-register pipeline `exec_pc`, `pc_reg`, `branch_taken_prev`,
  Shannon-expanded `next_fetch_pc`, delay-slot hazard trap `illegal_insn_trap`)
- `rtl/sbb03_seq/sbb03_loop_engine.sv` (8-bit zero-overhead hardware down-counter)
- `rtl/sbb03_seq/sbb03_seq.sv` (`imm_dest == IMM_DEST_BRANCH_ABS` gating on line 209,
  `PACE_WAIT` / `NEXT_WAIT_COND` single-issue stall gating)

Removes the unverified OCaml `Timing_cert` binary analyzer from the Trusted Computing Base
via two **result-checking** verifiers with machine-checked soundness theorems:
1. **`verifySafety_sound`**: checks an untrusted reachability bitmask `reachBits : Nat` in `O(n)`
   and proves that across **every** cycle count `k : ℕ` and **every** unconstrained external
   environment schedule `env : ℕ → StepEnv` (until an intentional `NEXT_TRAP_VEC` software trap):
   - `illegalInsnTrap = false` (no branch or `LOOP_DECR_BRANCH` ever enters a delay slot)
   - `execPc < words.length ≤ 256` (strictly inside the loaded `256×64` IHP SRAM image)
   - No reserved `next_addr_sel` (`6`/`7`) executes
   - Every `NEXT_BRANCH_ABS` has `imm_dest == IMM_DEST_BRANCH_ABS (2)` (`sbb03_seq.sv:209`)
   - No `pace_wait` executes inside a delay slot
   - Plus `verifySafety_noTrap_sound`: for binaries certified trap-free in `VerifyCorpus.lean`, `trapTriggered = false` forever.
2. **`verifyWcet_sound` ("No Late Paced Edge")**: checks untrusted `(fwdBits, remPairs)` backward
   inductive potential certificates in `O(n)` and proves that **every** barrier-free active
   execution segment `s_0 → ... → s_m` (`m ≥ 1`) of `stepSeq` between consecutive `pace_wait(t)`
   instructions satisfies `m ≤ budget`.
-/

namespace ProtoSeq.Sbb03Cert

open ProtoSeq.IsaSpec
open ProtoSeq.Isa

-- ============================================================================
-- 1. Bit-Exact Proof of `sbb03_pc_gen.sv` Shannon Expansion (lines 92–119)
-- ============================================================================

def branchDestNoTrap (isLoopBr : Bool) (nextSel : BitVec 3)
    (relTgt immVal trapVec pcPlus1 : BitVec 8) : BitVec 8 :=
  if isLoopBr then relTgt
  else if nextSel == 1#3 then relTgt
  else if nextSel == 2#3 then immVal
  else if nextSel == 3#3 then relTgt
  else if nextSel == 4#3 then trapVec
  else pcPlus1

/-- Textbook priority next-PC specification (`sbb03_pc_gen.sv:76-107`). -/
def nextFetchPcSpec (bubble isLoopBr condMet branchTakenPrev : Bool)
    (nextSel : BitVec 3) (relTgt immVal trapVec pcPlus1 : BitVec 8) : BitVec 8 :=
  let ucodeBrOp := (nextSel != 0#3) && (nextSel != 5#3)
  let branchEval := !bubble && (isLoopBr || (ucodeBrOp && condMet))
  let illegalDly := branchTakenPrev && branchEval
  let swTrap     := !bubble && (illegalDly || (nextSel == 4#3 && condMet))
  if !branchEval then pcPlus1
  else if swTrap then trapVec
  else branchDestNoTrap isLoopBr nextSel relTgt immVal trapVec pcPlus1

/-- Synthesized Shannon-expanded mux (`sbb03_pc_gen.sv:111-119`). -/
def nextFetchPcRtl (bubble isLoopBr condMet branchTakenPrev : Bool)
    (nextSel : BitVec 3) (relTgt immVal trapVec pcPlus1 : BitVec 8) : BitVec 8 :=
  let ucodeBrOp := (nextSel != 0#3) && (nextSel != 5#3)
  let dest := branchDestNoTrap isLoopBr nextSel relTgt immVal trapVec pcPlus1
  let nextPcCond0 :=
    if !bubble && isLoopBr then
      if branchTakenPrev then trapVec else relTgt
    else pcPlus1
  let nextPcCond1 :=
    if !bubble && (isLoopBr || ucodeBrOp) then
      if branchTakenPrev || (nextSel == 4#3) then trapVec else dest
    else pcPlus1
  if condMet then nextPcCond1 else nextPcCond0

/-- **Theorem:** `sbb03_pc_gen.sv`'s timing-critical Shannon expansion equals the specification
    for **all** combinations of flags, opcodes, and 8-bit addresses. -/
theorem pcGen_shannon_equiv
    (bubble isLoopBr condMet branchTakenPrev : Bool)
    (nextSel : BitVec 3) (relTgt immVal trapVec pcPlus1 : BitVec 8) :
    nextFetchPcRtl bubble isLoopBr condMet branchTakenPrev nextSel relTgt immVal trapVec pcPlus1 =
    nextFetchPcSpec bubble isLoopBr condMet branchTakenPrev nextSel relTgt immVal trapVec pcPlus1 := by
  cases bubble <;> cases isLoopBr <;> cases condMet <;> cases branchTakenPrev <;>
  · have : nextSel = 0#3 ∨ nextSel = 1#3 ∨ nextSel = 2#3 ∨ nextSel = 3#3 ∨
           nextSel = 4#3 ∨ nextSel = 5#3 ∨ nextSel = 6#3 ∨ nextSel = 7#3 := by
      rcases nextSel with ⟨v, hv⟩
      have : v = 0 ∨ v = 1 ∨ v = 2 ∨ v = 3 ∨ v = 4 ∨ v = 5 ∨ v = 6 ∨ v = 7 := by omega
      rcases this with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
        first | exact Or.inl rfl | exact Or.inr (Or.inl rfl) | exact Or.inr (Or.inr (Or.inl rfl))
              | exact Or.inr (Or.inr (Or.inr (Or.inl rfl)))
              | exact Or.inr (Or.inr (Or.inr (Or.inr (Or.inl rfl))))
              | exact Or.inr (Or.inr (Or.inr (Or.inr (Or.inr (Or.inl rfl)))))
              | exact Or.inr (Or.inr (Or.inr (Or.inr (Or.inr (Or.inr (Or.inl rfl))))))
              | exact Or.inr (Or.inr (Or.inr (Or.inr (Or.inr (Or.inr (Or.inr rfl))))))
    rcases this with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
      simp [nextFetchPcRtl, nextFetchPcSpec, branchDestNoTrap]

-- ============================================================================
-- 2. Exact Iteration Count of `sbb03_loop_engine.sv` (lines 38–50)
-- ============================================================================

/-- Count how many times a loop body executes when `loopCnt` starts at `c`
    and each iteration ends with `LOOP_DECR_BRANCH`. -/
def loopBodyExecs : Nat → Nat
  | 0 => 1
  | c + 1 => 1 + loopBodyExecs c

/-- Count how many times `loop_branch_req` is asserted (`loop_cnt != 0`). -/
def loopBackedgesTaken : Nat → Nat
  | 0 => 0
  | c + 1 => 1 + loopBackedgesTaken c

/-- `LOOP_LOAD N` executes the loop body **exact `N + 1` times** (`N` backedges taken). -/
theorem loop_engine_exact_iterations (n : Nat) :
    loopBodyExecs n = n + 1 ∧ loopBackedgesTaken n = n := by
  induction n with
  | zero => exact ⟨rfl, rfl⟩
  | succ k ih =>
      simp only [loopBodyExecs, loopBackedgesTaken]
      omega

-- ============================================================================
-- 3. Fast `Nat` Control-Field Decoder (Proven Consistent with `Isa.decode`)
-- ============================================================================

structure CtrlFields where
  imm       : Nat   -- [63:56]
  immDest   : Nat   -- [55:54]
  nextSel   : Nat   -- [40:38]
  condCode  : Nat   -- [37:34]
  loopCtrl  : Nat   -- [33:32]
  branchOff : Nat   -- [31:26] unsigned 6-bit encoding of signed -32..+31
  tStart    : Bool  -- [17]
  tSel      : Bool  -- [16]  false = Timer 0, true = Timer 1
  tMode     : Nat   -- [15:14]
  paceWait  : Bool  -- [13]
  csrStrobe : Bool  -- [7]
  csrAddr   : Nat   -- [6:0]
  deriving DecidableEq, Repr

@[inline] def decodeCtrl (w : Nat) : CtrlFields :=
  { imm       := (w >>> 56) % 256
    immDest   := (w >>> 54) % 4
    nextSel   := (w >>> 38) % 8
    condCode  := (w >>> 34) % 16
    loopCtrl  := (w >>> 32) % 4
    branchOff := (w >>> 26) % 64
    tStart    := w.testBit 17
    tSel      := w.testBit 16
    tMode     := (w >>> 14) % 4
    paceWait  := w.testBit 13
    csrStrobe := w.testBit 7
    csrAddr   := w % 128 }

/-- Bridge theorem: `decodeCtrl w` matches `Isa.decode (BitVec.ofNat 64 w)` on every field. -/
theorem decodeCtrl_matches_isa (w : Nat) (hw : w < 2 ^ 64) :
    let c := decodeCtrl w
    let d := Isa.decode (BitVec.ofNat 64 w)
    c.imm = d.imm.toNat ∧ c.immDest = d.immDest.toNat ∧
    c.nextSel = d.nextAddrSel.toNat ∧ c.condCode = d.condCode.toNat ∧
    c.loopCtrl = d.loopCtrl.toNat ∧ c.branchOff = d.branchTarget.toNat ∧
    c.tStart = d.timerStart ∧ c.tSel = d.timerSel ∧
    c.tMode = d.timerMode.toNat ∧ c.paceWait = d.paceWait ∧
    c.csrStrobe = d.csrStrobe ∧ c.csrAddr = d.csrAddr.toNat := by
  simp only [decodeCtrl, Isa.decode,
    immLsb, immDestLsb, nextAddrLsb, condCodeLsb, loopCtrlLsb, branchTargetLsb,
    timerStartBit, timerSelBit, timerModeLsb, paceWaitBit, csrStrobeBit, csrAddrLsb,
    BitVec.extractLsb', BitVec.toNat_ofNat, Nat.mod_eq_of_lt hw, Nat.shiftRight_zero]
  refine ⟨trivial, trivial, trivial, trivial, trivial, trivial,
    natBit_eq_getLsbD w 17 (by omega),
    natBit_eq_getLsbD w 16 (by omega),
    trivial,
    natBit_eq_getLsbD w 13 (by omega),
    natBit_eq_getLsbD w 7 (by omega),
    trivial⟩

-- Instruction classification predicates matching `rtl/sbb03_seq/sbb03_pc_gen.sv`
@[inline] def isLoopBr (c : CtrlFields) : Bool := c.loopCtrl == 2
@[inline] def isUcodeBr (c : CtrlFields) : Bool := c.nextSel != 0 && c.nextSel != 5
@[inline] def isAnyBr (c : CtrlFields) : Bool := isLoopBr c || isUcodeBr c
@[inline] def isUncondBr (c : CtrlFields) : Bool := !isLoopBr c && isUcodeBr c && c.condCode == 0
@[inline] def isWaitCond (c : CtrlFields) : Bool := c.nextSel == 5
@[inline] def isTrapVec (c : CtrlFields) : Bool := !isLoopBr c && c.nextSel == 4
@[inline] def isReservedNextSel (c : CtrlFields) : Bool := c.nextSel == 6 || c.nextSel == 7
@[inline] def isHaltWrite (c : CtrlFields) : Bool :=
  c.csrStrobe && c.csrAddr == 0 && c.immDest == 3 && c.imm == 0

/-- Exact RTL branch target (including `sbb03_seq.sv:209` `imm_dest == 2` gating for `BRANCH_ABS`). -/
@[inline] def branchTargetNat (pc : Nat) (c : CtrlFields) : Nat :=
  if isLoopBr c then relTargetNat pc c.branchOff
  else if c.nextSel == 1 || c.nextSel == 3 then relTargetNat pc c.branchOff
  else if c.nextSel == 2 then (if c.immDest == 2 then c.imm % 256 else 0)
  else (pc + 1) % 256

@[inline] def isHaltSpin (pc : Nat) (c : CtrlFields) : Bool :=
  isUncondBr c && !isTrapVec c && branchTargetNat pc c == pc

-- ============================================================================
-- 4. Small-Step Hardware Operational Semantics (`sbb03_seq` + `sbb03_pc_gen`)
-- ============================================================================

/-- Hardware sequencer state (`rtl/sbb03_seq/sbb03_pc_gen.sv` + `sbb03_loop_engine.sv`). -/
structure SeqState where
  execPc          : Nat    -- [7:0] currently executing PC (reset = 0)
  pcReg           : Nat    -- [7:0] prefetched next PC (reset = 1)
  branchTakenPrev : Bool   -- 1-cycle delay-slot indicator (reset = false)
  illegalInsnTrap : Bool   -- sticky/strobed branch-in-delay-slot trap
  trapTriggered   : Bool   -- asserted on explicit NEXT_TRAP_VEC or illegal delay slot
  halted          : Bool   -- host/microcode cleared CSR_CORE_CTRL[0]
  loopCnt         : Nat    -- [7:0] SBB-03 hardware loop down-counter
  deriving DecidableEq, Repr

/-- Reset state matching `sbb03_pc_gen.sv:125-132`. -/
def SeqState.init : SeqState :=
  { execPc := 0, pcReg := 1, branchTakenPrev := false,
    illegalInsnTrap := false, trapTriggered := false, halted := false, loopCnt := 0 }

/-- Arbitrary external environment oracle on each clock cycle. -/
structure StepEnv where
  condOracle : Bool  -- condition evaluator result for non-ALWAYS predicates
  timer0Zero : Bool  -- SBB-05 Timer 0 terminal count strobe
  timer1Zero : Bool  -- SBB-05 Timer 1 terminal count strobe
  rxField    : Nat   -- SBB-01 RX holding byte for LOOP_LOAD_RX
  trapVector : Nat   -- CSR_TRAP_VECTOR [7:0]

/-- Single clock-cycle hardware transition matching `sbb03_seq.sv` & `sbb03_pc_gen.sv`
    (assuming no asynchronous external hardware `stuff_err` exception). -/
def stepSeq (words : List Nat) (s : SeqState) (e : StepEnv) : SeqState :=
  if s.halted || s.trapTriggered then
    s
  else
    let c := decodeCtrl (words.getD s.execPc 0)
    let condMet := if c.condCode == 0 then true else e.condOracle
    let activeTimerZero := if c.tSel then e.timer1Zero else e.timer0Zero
    let issueValid := (!c.paceWait || activeTimerZero) && (!isWaitCond c || condMet)
    if !issueValid then
      s  -- PACE_WAIT / NEXT_WAIT_COND stall holds execPc, pcReg, branchTakenPrev, loopCnt
    else if isHaltWrite c then
      { s with halted := true }
    else
      let loopBrReq := isLoopBr c && (s.loopCnt != 0)
      let nextLoopCnt :=
        if c.loopCtrl == 1 then (if c.immDest == 0 then c.imm % 256 else 0)
        else if c.loopCtrl == 3 then
          let mask := if c.immDest == 0 then c.imm % 256 else 0
          if mask != 0 then (e.rxField % 256) &&& mask else e.rxField % 256
        else if loopBrReq then (s.loopCnt - 1) % 256
        else s.loopCnt
      let ucodeBrTaken := isUcodeBr c && condMet
      let branchEval := loopBrReq || ucodeBrTaken
      let illegalDly := s.branchTakenPrev && branchEval
      let explicitTrap := (c.nextSel == 4) && condMet
      let swTrap := illegalDly || explicitTrap
      let pcPlus1 := (s.pcReg + 1) % 256
      let nextPc :=
        if !branchEval then pcPlus1
        else if swTrap then e.trapVector % 256
        else if loopBrReq then relTargetNat s.execPc c.branchOff
        else branchTargetNat s.execPc c
      { execPc := s.pcReg
        pcReg := nextPc
        branchTakenPrev := if swTrap then false else branchEval
        illegalInsnTrap := illegalDly
        trapTriggered := swTrap
        halted := false
        loopCnt := nextLoopCnt }

/-- Predicate: `stepSeq` actually issued (did not stall, halt, or stay trapped). -/
def didIssue (words : List Nat) (s : SeqState) (e : StepEnv) : Bool :=
  if s.halted || s.trapTriggered then false
  else
    let c := decodeCtrl (words.getD s.execPc 0)
    let condMet := if c.condCode == 0 then true else e.condOracle
    let activeTimerZero := if c.tSel then e.timer1Zero else e.timer0Zero
    (!c.paceWait || activeTimerZero) && (!isWaitCond c || condMet)

/-- Multi-step execution under an arbitrary environment schedule `env : Nat → StepEnv`. -/
def runSeq (words : List Nat) (env : Nat → StepEnv) : Nat → SeqState
  | 0 => SeqState.init
  | k + 1 => stepSeq words (runSeq words env k) (env k)

-- ============================================================================
-- 5. `O(n)` Inductive Safety Certificate Checker & Soundness Theorem
-- ============================================================================

@[inline] def stateIdx (pc : Nat) (isDly : Bool) : Nat :=
  2 * pc + if isDly then 1 else 0

/-- Check predicate `p` for all `i ∈ {0, ..., n - 1}` (tail-friendly kernel recursion). -/
def allBelow (n : Nat) (p : Nat → Bool) : Bool :=
  match n with
  | 0 => true
  | k + 1 => p k && allBelow k p

theorem allBelow_true_iff {n : Nat} {p : Nat → Bool} :
    allBelow n p = true ↔ ∀ i, i < n → p i = true := by
  induction n with
  | zero => simp [allBelow]
  | succ k ih =>
      simp only [allBelow, Bool.and_eq_true, ih]
      constructor
      · rintro ⟨hk, hrest⟩ i hi
        by_cases heq : i = k
        · subst heq; exact hk
        · exact hrest i (by omega)
      · intro h
        exact ⟨h k (by omega), fun i hi => h i (by omega)⟩

/-- Per-PC safety closure condition on untrusted bitmask `reachBits : Nat`. -/
def checkPcSafety (words : List Nat) (n : Nat) (reachBits : Nat) (pc : Nat) : Bool :=
  let c := decodeCtrl (words.getD pc 0)
  let okNorm :=
    if !reachBits.testBit (2 * pc) then true
    else if isHaltWrite c then true
    else if isReservedNextSel c then false
    else if !isLoopBr c && c.nextSel == 2 && c.immDest != 2 then false
    else if isLoopBr c && c.nextSel == 4 then false
    else if isUncondBr c then
      if c.nextSel == 4 then true
      else
        let tgt := branchTargetNat pc c
        (pc + 1 < n) && reachBits.testBit (2 * (pc + 1) + 1) &&
        (tgt < n) && reachBits.testBit (2 * tgt)
    else if isAnyBr c then
      if c.nextSel == 4 then
        (pc + 1 < n) && reachBits.testBit (2 * (pc + 1))
      else
        let tgt := branchTargetNat pc c
        (pc + 1 < n) && reachBits.testBit (2 * (pc + 1) + 1) &&
        reachBits.testBit (2 * (pc + 1)) &&
        (tgt < n) && reachBits.testBit (2 * tgt)
    else
      (pc + 1 < n) && reachBits.testBit (2 * (pc + 1))
  let okDly :=
    if !reachBits.testBit (2 * pc + 1) then true
    else
      if pc == 0 then false
      else
        !isAnyBr c && !isHaltWrite c && !c.paceWait && !isReservedNextSel c &&
        let prev := decodeCtrl (words.getD (pc - 1) 0)
        let tgt := branchTargetNat (pc - 1) prev
        isAnyBr prev && !isTrapVec prev && (tgt < n) && reachBits.testBit (2 * tgt)
  okNorm && okDly

/-- Complete `O(n)` kernel-checkable safety verifier for a committed `.hex` ROM image. -/
def verifySafety (words : List Nat) (reachBits : Nat) : Bool :=
  let n := words.length
  (0 < n) && (n ≤ 256) && reachBits.testBit 0 &&
  allBelow n (checkPcSafety words n reachBits)

/-- Optional stricter check: no reachable instruction uses explicit `NEXT_TRAP_VEC`. -/
def verifyNoTrapVec (words : List Nat) (reachBits : Nat) : Bool :=
  allBelow words.length fun pc =>
    if reachBits.testBit (2 * pc) then
      let c := decodeCtrl (words.getD pc 0)
      c.nextSel != 4
    else true

/-- Hardware inductive invariant connecting `SeqState` to `reachBits`. -/
def SafeInv (words : List Nat) (reachBits : Nat) (s : SeqState) : Prop :=
  s.illegalInsnTrap = false ∧
  (s.trapTriggered = false →
    s.execPc < words.length ∧
    reachBits.testBit (stateIdx s.execPc s.branchTakenPrev) = true ∧
    (s.branchTakenPrev = false → s.pcReg = (s.execPc + 1) % 256) ∧
    (s.branchTakenPrev = true →
      1 ≤ s.execPc ∧
      s.pcReg = branchTargetNat (s.execPc - 1) (decodeCtrl (words.getD (s.execPc - 1) 0)) ∧
      s.pcReg < words.length))

private theorem safeInv_init {words : List Nat} {reachBits : Nat}
    (h : verifySafety words reachBits = true) :
    SafeInv words reachBits SeqState.init := by
  simp only [verifySafety, Bool.and_eq_true, decide_eq_true_eq] at h
  rcases h with ⟨⟨⟨hpos, _⟩, h0⟩, _⟩
  refine ⟨rfl, fun _ => ?_⟩
  simp [SeqState.init, stateIdx, hpos, h0]

private theorem not_anyBr_elim {c : CtrlFields} (h : isAnyBr c = false) :
    isLoopBr c = false ∧ isUcodeBr c = false ∧ (c.nextSel == 4) = false := by
  have hl : isLoopBr c = false := by
    cases h1 : isLoopBr c <;> simp [isAnyBr, h1] at h ⊢
  have hu : isUcodeBr c = false := by
    cases h2 : isUcodeBr c <;> simp [isAnyBr, h2] at h ⊢
  have h4 : (c.nextSel == 4) = false := by
    by_cases h3 : c.nextSel = 4
    · simp [isUcodeBr, h3] at hu
    · simp [h3]
  exact ⟨hl, hu, h4⟩

private theorem safeInv_step {words : List Nat} {reachBits : Nat}
    (h : verifySafety words reachBits = true)
    (s : SeqState) (e : StepEnv)
    (hinv : SafeInv words reachBits s) :
    SafeInv words reachBits (stepSeq words s e) := by
  simp only [verifySafety, Bool.and_eq_true, decide_eq_true_eq, allBelow_true_iff] at h
  rcases h with ⟨⟨⟨_, hlen⟩, _⟩, hall⟩
  rcases hinv with ⟨hill, hok⟩
  unfold stepSeq
  by_cases hstop : (s.halted || s.trapTriggered) = true
  · simp only [hstop, ↓reduceIte]; exact ⟨hill, hok⟩
  · simp only [hstop, Bool.false_eq_true, ↓reduceIte]
    have hnotrap : s.trapTriggered = false := by
      cases ht : s.trapTriggered <;> simp_all
    rcases hok hnotrap with ⟨hlt, hreach, hnorm, hdly⟩
    have hchk := hall s.execPc hlt
    simp only [checkPcSafety, Bool.and_eq_true] at hchk
    rcases hchk with ⟨hokNorm, hokDly⟩
    generalize hc : decodeCtrl (words.getD s.execPc 0) = c at hokNorm hokDly ⊢
    by_cases hiss : ((!c.paceWait || if c.tSel then e.timer1Zero else e.timer0Zero) &&
                     (!isWaitCond c || if c.condCode == 0 then true else e.condOracle)) = true
    · simp only [hiss, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
      by_cases hhalt : isHaltWrite c = true
      · simp only [hhalt, ↓reduceIte]
        exact ⟨hill, fun _ => ⟨hlt, hreach, hnorm, hdly⟩⟩
      · simp only [hhalt, Bool.false_eq_true, ↓reduceIte]
        cases hbt : s.branchTakenPrev
        · -- Case 1: Normal instruction (`branchTakenPrev = false`)
          have hpcReg : s.pcReg = (s.execPc + 1) % 256 := hnorm hbt
          have hrb : reachBits.testBit (2 * s.execPc) = true := by
            simpa [stateIdx, hbt] using hreach
          simp only [hrb, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hhalt] at hokNorm
          have hnoRes : isReservedNextSel c = false := by
            cases hr : isReservedNextSel c <;> simp_all
          simp only [hnoRes, Bool.false_eq_true, ↓reduceIte] at hokNorm
          have hbadAbs : ¬(((!isLoopBr c) = true ∧ (c.nextSel == 2) = true) ∧ (c.immDest != 2) = true) := by
            intro ha; simp [ha] at hokNorm
          simp only [hbadAbs, ↓reduceIte] at hokNorm
          have hloopTrap : ¬(isLoopBr c = true ∧ (c.nextSel == 4) = true) := by
            intro hl; simp [hl] at hokNorm
          simp only [hloopTrap, ↓reduceIte] at hokNorm
          refine ⟨by simp, fun hnt => ?_⟩
          have hexpF : ((c.nextSel == 4) && (if c.condCode == 0 then true else e.condOracle)) = false := by
            simpa using hnt
          by_cases hunc : isUncondBr c = true
          · simp only [hunc, ↓reduceIte] at hokNorm
            have hns4 : (c.nextSel == 4) = false := by
              by_cases h4 : c.nextSel = 4
              · have hc0 : c.condCode = 0 := by
                  simp [isUncondBr, Bool.and_eq_true] at hunc; exact hunc.2
                simp [h4, hc0] at hexpF
              · simp [h4]
            simp only [hns4, Bool.false_eq_true, ↓reduceIte, Bool.and_eq_true,
                       decide_eq_true_eq] at hokNorm
            rcases hokNorm with ⟨⟨⟨hpc1, hrdly⟩, htgt⟩, hrtgt⟩
            have hmod1 : (s.execPc + 1) % 256 = s.execPc + 1 := Nat.mod_eq_of_lt (by omega)
            have hnl : isLoopBr c = false := by
              simp only [isUncondBr, Bool.and_eq_true, Bool.not_eq_true'] at hunc; exact hunc.1.1
            have huc : isUcodeBr c = true := by
              simp only [isUncondBr, Bool.and_eq_true] at hunc; exact hunc.1.2
            have hc0 : (c.condCode == 0) = true := by
              simp only [isUncondBr, Bool.and_eq_true] at hunc; exact hunc.2
            simp only [hpcReg, hmod1, hnl, huc, hc0, hns4, ↓reduceIte, Bool.false_and, Bool.true_and,
                       Bool.false_or, Bool.or_false, Bool.not_true, Bool.false_eq_true, stateIdx]
            refine ⟨hpc1, hrdly, by simp, fun _ => ?_⟩
            simp only [Nat.add_sub_cancel, hc]
            exact ⟨by omega, trivial, htgt⟩
          · simp only [hunc, Bool.false_eq_true, ↓reduceIte] at hokNorm
            by_cases hany : isAnyBr c = true
            · simp only [hany, ↓reduceIte] at hokNorm
              by_cases h4 : c.nextSel = 4
              · simp only [h4, beq_self_eq_true, ↓reduceIte, Bool.and_eq_true,
                           decide_eq_true_eq] at hokNorm
                rcases hokNorm with ⟨hpc1, hrnext⟩
                have hmod1 : (s.execPc + 1) % 256 = s.execPc + 1 := Nat.mod_eq_of_lt (by omega)
                have hnl : isLoopBr c = false := by cases hl : isLoopBr c <;> simp_all
                have hcmF : (if (c.condCode == 0) = true then true else e.condOracle) = false := by
                  simp only [h4, beq_self_eq_true, Bool.true_and] at hexpF; exact hexpF
                simp only [hpcReg, hmod1, hnl, hcmF, Bool.false_and, Bool.and_false,
                           Bool.or_self, Bool.not_false, Bool.false_eq_true, ↓reduceIte, stateIdx, Nat.add_zero]
                exact ⟨hpc1, hrnext, fun _ => trivial, by simp⟩
              · have h4b : (c.nextSel == 4) = false := by simp [h4]
                simp only [h4b, Bool.false_eq_true, ↓reduceIte, Bool.and_eq_true,
                           decide_eq_true_eq] at hokNorm
                rcases hokNorm with ⟨⟨⟨⟨hpc1, hrdly⟩, hrnext⟩, htgt⟩, hrtgt⟩
                have hmod1 : (s.execPc + 1) % 256 = s.execPc + 1 := Nat.mod_eq_of_lt (by omega)
                cases hlr : (isLoopBr c && (s.loopCnt != 0)) <;>
                cases hub : (isUcodeBr c && (if c.condCode == 0 then true else e.condOracle))
                · simp only [hpcReg, hmod1, h4b, Bool.or_false, Bool.false_and,
                             Bool.not_false, Bool.false_eq_true, ↓reduceIte, stateIdx, Nat.add_zero]
                  exact ⟨hpc1, hrnext, fun _ => trivial, by simp⟩
                · simp only [hpcReg, hmod1, h4b, Bool.false_or, Bool.false_and,
                             Bool.or_false, Bool.not_true, Bool.false_eq_true, ↓reduceIte, stateIdx]
                  refine ⟨hpc1, hrdly, by simp, fun _ => ?_⟩
                  simp only [Nat.add_sub_cancel, hc]
                  exact ⟨by omega, trivial, htgt⟩
                · have hil : isLoopBr c = true := (Bool.and_eq_true _ _).mp hlr |>.1
                  have hbtEq : relTargetNat s.execPc c.branchOff = branchTargetNat s.execPc c := by
                    simp [branchTargetNat, hil]
                  simp only [hpcReg, hmod1, h4b, Bool.false_and,
                             Bool.or_false, Bool.not_true, Bool.false_eq_true,
                             ↓reduceIte, stateIdx]
                  refine ⟨hpc1, hrdly, by simp, fun _ => ?_⟩
                  simp only [Nat.add_sub_cancel, hc, hbtEq]
                  exact ⟨by omega, trivial, htgt⟩
                · have hil : isLoopBr c = true := (Bool.and_eq_true _ _).mp hlr |>.1
                  have hbtEq : relTargetNat s.execPc c.branchOff = branchTargetNat s.execPc c := by
                    simp [branchTargetNat, hil]
                  simp only [hpcReg, hmod1, h4b, Bool.true_or, Bool.false_and,
                             Bool.or_false, Bool.not_true, Bool.false_eq_true,
                             ↓reduceIte, stateIdx]
                  refine ⟨hpc1, hrdly, by simp, fun _ => ?_⟩
                  simp only [Nat.add_sub_cancel, hc, hbtEq]
                  exact ⟨by omega, trivial, htgt⟩
            · -- Sequential / WAIT_COND instruction (`isAnyBr c = false`)
              simp only [hany, Bool.false_eq_true, ↓reduceIte, Bool.and_eq_true,
                         decide_eq_true_eq] at hokNorm
              rcases hokNorm with ⟨hpc1, hrnext⟩
              have hmod1 : (s.execPc + 1) % 256 = s.execPc + 1 := Nat.mod_eq_of_lt (by omega)
              have hanyF : isAnyBr c = false := by cases ha : isAnyBr c <;> simp_all
              obtain ⟨hnl, hnu, hns4⟩ := not_anyBr_elim hanyF
              simp only [hpcReg, hmod1, hnl, hnu, hns4, Bool.false_and, Bool.or_self,
                         Bool.not_false, Bool.false_eq_true, ↓reduceIte, stateIdx, Nat.add_zero]
              exact ⟨hpc1, hrnext, fun _ => trivial, by simp⟩
        · -- Case 2: Delay-slot instruction (`branchTakenPrev = true`)
          rcases hdly hbt with ⟨hge1, hpcReg, htgtLt⟩
          have hrb : reachBits.testBit (2 * s.execPc + 1) = true := by
            simpa [stateIdx, hbt] using hreach
          have hnz : (s.execPc == 0) = false := by simp; omega
          simp only [hrb, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hnz,
                     Bool.and_eq_true, Bool.not_eq_true', decide_eq_true_eq] at hokDly
          rcases hokDly with ⟨⟨⟨⟨hnoBr, _⟩, _⟩, _⟩, ⟨_, hrtgt⟩⟩
          obtain ⟨hnl, hnu, hns4⟩ := not_anyBr_elim hnoBr
          simp only [hnl, hnu, hns4, Bool.false_and, Bool.or_self, Bool.and_false,
                     Bool.not_false, Bool.false_eq_true, ↓reduceIte]
          refine ⟨rfl, fun _ => ⟨htgtLt, ?_, fun _ => rfl, by simp⟩⟩
          rw [hpcReg]
          simpa [stateIdx] using hrtgt
    · -- Stalled on PACE_WAIT or WAIT_COND: state unchanged
      simp only [hiss, Bool.not_false, ↓reduceIte]
      exact ⟨hill, hok⟩

/--
**Main Safety Soundness Theorem (`SBB-03` Delay-Slot & SRAM Bounds):**
If `verifySafety words reachBits = true`, then for **every** cycle count `k : ℕ`
and **every** external environment schedule `env : ℕ → StepEnv`:
- `illegalInsnTrap = false` (no branch or `LOOP_DECR_BRANCH` ever executes in a delay slot)
- While not stopped on an explicit `NEXT_TRAP_VEC`, `execPc < words.length ≤ 256` and
  `stateIdx execPc branchTakenPrev` lies inside the verified `reachBits` invariant.
-/
theorem verifySafety_sound {words : List Nat} {reachBits : Nat}
    (h : verifySafety words reachBits = true)
    (env : Nat → StepEnv) :
    ∀ k : Nat, SafeInv words reachBits (runSeq words env k)
  | 0 => safeInv_init h
  | k + 1 => safeInv_step h _ _ (verifySafety_sound h env k)

/-- **Corollary (Trap-Free Protocols):** If additionally `verifyNoTrapVec words reachBits = true`,
    then `trapTriggered = false` ALSO holds unconditionally for every `k : ℕ`. -/
theorem verifySafety_noTrap_sound {words : List Nat} {reachBits : Nat}
    (h : verifySafety words reachBits = true)
    (hnt : verifyNoTrapVec words reachBits = true)
    (env : Nat → StepEnv) :
    ∀ k : Nat, (runSeq words env k).trapTriggered = false
  | 0 => rfl
  | k + 1 => by
      have hk := verifySafety_noTrap_sound h hnt env k
      have hinv := verifySafety_sound h env k
      simp only [verifyNoTrapVec, allBelow_true_iff] at hnt
      have hsafety := h
      simp only [verifySafety, Bool.and_eq_true, allBelow_true_iff] at hsafety
      simp only [runSeq]
      generalize hs : runSeq words env k = s at hk hinv ⊢
      rcases hinv.2 hk with ⟨hlt, hreach, _, _⟩
      have hchk := hsafety.2 s.execPc hlt
      simp only [checkPcSafety, Bool.and_eq_true] at hchk
      have h4pc := hnt s.execPc hlt
      unfold stepSeq
      by_cases hstop : (s.halted || s.trapTriggered) = true
      · simp only [hstop, ↓reduceIte]; exact hk
      · simp only [hstop, Bool.false_eq_true, ↓reduceIte]
        generalize hc : decodeCtrl (words.getD s.execPc 0) = c at hchk h4pc ⊢
        by_cases hiss : ((!c.paceWait || if c.tSel then (env k).timer1Zero else (env k).timer0Zero) &&
                         (!isWaitCond c || if c.condCode == 0 then true else (env k).condOracle)) = true
        · simp only [hiss, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
          by_cases hhalt : isHaltWrite c = true
          · simp only [hhalt, ↓reduceIte]; exact hk
          · simp only [hhalt, Bool.false_eq_true, ↓reduceIte]
            cases hbt : s.branchTakenPrev
            · have hrb : reachBits.testBit (2 * s.execPc) = true := by
                simpa [stateIdx, hbt] using hreach
              simp only [hrb, ↓reduceIte, bne_iff_ne, ne_eq] at h4pc
              have h4b : (c.nextSel == 4) = false := by simp [h4pc]
              simp [h4b]
            · have hrb : reachBits.testBit (2 * s.execPc + 1) = true := by
                simpa [stateIdx, hbt] using hreach
              have hokDly := hchk.2
              by_cases hz : s.execPc = 0
              · rw [hrb, hz] at hokDly; simp at hokDly
              · have hnz : (s.execPc == 0) = false := by simp [hz]
                simp only [hrb, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hnz,
                           Bool.and_eq_true, Bool.not_eq_true'] at hokDly
                obtain ⟨hnl, hnu, h4b⟩ := not_anyBr_elim hokDly.1.1.1.1
                simp [hnl, hnu, h4b]
        · simp only [hiss, Bool.not_false, ↓reduceIte]; exact hk

-- ============================================================================
-- 6. `O(n)` Backward-Potential WCET Verifier ("No Late Paced Edge")
-- ============================================================================

/-- Asynchronous external-event poll condition codes (`timing_cert.ml:183-186`). -/
def isAsyncPollCond (cond : Nat) : Bool :=
  cond == 1 || cond == 2 || cond == 3 || cond == 4 ||
  cond == 6 || cond == 7 || cond == 8 || cond == 9 ||
  cond == 12 || cond == 13 || cond == 14 || cond == 15

/-- Backward conditional branch polling an external asynchronous hardware event. -/
def isAsyncPollBackedge (pc : Nat) (c : CtrlFields) : Bool :=
  isUcodeBr c && (c.condCode != 0) && isAsyncPollCond c.condCode &&
  !isTrapVec c && (branchTargetNat pc c ≤ pc)

/-- Host TX FIFO drain header loop (`branch_abs done if tx_fifo_empty` followed within
    6 words by unconditional branch back to `pc`, e.g. `eth_10baset.pasm:205`). -/
def isFifoDrainHeader (words : List Nat) (pc : Nat) (c : CtrlFields) : Bool :=
  if !(isUcodeBr c && c.condCode == 6) then false
  else
    let n := words.length
    let checkOff (d : Nat) : Bool :=
      let k := pc + 1 + d
      if k < n then
        let ck := decodeCtrl (words.getD k 0)
        isUncondBr ck && !isTrapVec ck && (branchTargetNat k ck == pc)
      else false
    checkOff 0 || checkOff 1 || checkOff 2 || checkOff 3 || checkOff 4 || checkOff 5

/-- Target `pace_wait(tSel)` instruction predicate. -/
@[inline] def isPaceWaitOn (words : List Nat) (tSel : Bool) (pc : Nat) : Bool :=
  let c := decodeCtrl (words.getD pc 0)
  c.paceWait && (c.tSel == tSel)

/-- Explicit, transparent pacing epoch barrier predicate matching `timing_cert.ml:342-351`. -/
def isPacingBarrier (words : List Nat) (tSel : Bool) (pc : Nat) (isDly : Bool) : Bool :=
  let c := decodeCtrl (words.getD pc 0)
  (c.paceWait && (c.tSel != tSel)) ||
  isWaitCond c ||
  isHaltWrite c ||
  isHaltSpin pc c ||
  (!isDly && isAsyncPollBackedge pc c) ||
  (!isDly && isFifoDrainHeader words pc c) ||
  (c.tStart && (c.tSel == tSel) && (c.tMode != 3)) ||
  (!isDly && c.nextSel == 4)

/-- Sparse `(idx, value)` lookup (`0` = cannot reach `pace_wait(tSel)` barrier-free). -/
def lookupRem (pairs : List (Nat × Nat)) (idx : Nat) : Nat :=
  match pairs with
  | [] => 0
  | (k, v) :: rest => if k == idx then v else lookupRem rest idx

/-- Static CFG successors of abstract state `(pc, isDly)` matching `stepSeq`. -/
def cfgSuccs (words : List Nat) (pc : Nat) (isDly : Bool) : List (Nat × Bool) :=
  if isDly then
    let prev := decodeCtrl (words.getD (pc - 1) 0)
    [(branchTargetNat (pc - 1) prev, false)]
  else
    let c := decodeCtrl (words.getD pc 0)
    if isHaltWrite c then []
    else if isUncondBr c then
      if c.nextSel == 4 then [] else [(pc + 1, true)]
    else if isAnyBr c then
      if c.nextSel == 4 then [(pc + 1, false)]
      else [(pc + 1, true), (pc + 1, false)]
    else [(pc + 1, false)]

/-- Every issuing non-halting, non-trapping hardware step follows a `cfgSuccs` edge. -/
theorem stepSeq_mem_cfgSuccs {words : List Nat} {reachBits : Nat}
    (hSafe : verifySafety words reachBits = true)
    (s : SeqState) (e : StepEnv)
    (hinv : SafeInv words reachBits s)
    (hiss : didIssue words s e = true)
    (hnt : (stepSeq words s e).trapTriggered = false)
    (hnh : (stepSeq words s e).halted = false) :
    ((stepSeq words s e).execPc, (stepSeq words s e).branchTakenPrev) ∈
      cfgSuccs words s.execPc s.branchTakenPrev := by
  simp only [verifySafety, Bool.and_eq_true, decide_eq_true_eq, allBelow_true_iff] at hSafe
  rcases hSafe with ⟨⟨⟨_, hlen⟩, _⟩, hall⟩
  unfold didIssue at hiss
  by_cases hstop : (s.halted || s.trapTriggered) = true
  · simp [hstop] at hiss
  · simp only [hstop, Bool.false_eq_true, ↓reduceIte] at hiss
    have hsnt : s.trapTriggered = false := by cases ht : s.trapTriggered <;> simp_all
    rcases hinv.2 hsnt with ⟨hlt, hreach, hnorm, hdly⟩
    have hchk := hall s.execPc hlt
    simp only [checkPcSafety, Bool.and_eq_true] at hchk
    rcases hchk with ⟨hokN, hokD⟩
    unfold stepSeq at hnt hnh ⊢
    unfold cfgSuccs
    simp only [hstop, Bool.false_eq_true, ↓reduceIte] at hnt hnh ⊢
    generalize hc : decodeCtrl (words.getD s.execPc 0) = c at hiss hnt hnh hokN hokD ⊢
    simp only [hiss, Bool.not_true, Bool.false_eq_true, ↓reduceIte] at hnt hnh ⊢
    have hhaltF : isHaltWrite c = false := by
      cases hh : isHaltWrite c
      · rfl
      · simp [hh] at hnh
    simp only [hhaltF, Bool.false_eq_true, ↓reduceIte] at hnt hnh ⊢
    cases hbt : s.branchTakenPrev
    · -- Normal step
      have hpcReg : s.pcReg = (s.execPc + 1) % 256 := hnorm hbt
      have hrb : reachBits.testBit (2 * s.execPc) = true := by
        simpa [stateIdx, hbt] using hreach
      simp only [hrb, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hhaltF] at hokN
      have hnoRes : isReservedNextSel c = false := by
        cases hr : isReservedNextSel c <;> simp_all
      simp only [hnoRes, Bool.false_eq_true, ↓reduceIte] at hokN
      have hbadAbs : ¬(((!isLoopBr c) = true ∧ (c.nextSel == 2) = true) ∧ (c.immDest != 2) = true) := by
        intro ha; simp [ha] at hokN
      simp only [hbadAbs, ↓reduceIte] at hokN
      have hloopTrap : ¬(isLoopBr c = true ∧ (c.nextSel == 4) = true) := by
        intro hl; simp [hl] at hokN
      simp only [hloopTrap, ↓reduceIte] at hokN
      have hexpF : ((c.nextSel == 4) && (if c.condCode == 0 then true else e.condOracle)) = false := by
        simpa [hbt] using hnt
      simp only [hexpF, Bool.false_and, Bool.or_false,
                 Bool.false_eq_true, ↓reduceIte, hpcReg]
      by_cases hunc : isUncondBr c = true
      · simp only [hunc, ↓reduceIte] at hokN ⊢
        have hns4 : (c.nextSel == 4) = false := by
          by_cases h4 : c.nextSel = 4
          · have hc0 : c.condCode = 0 := by
              simp [isUncondBr, Bool.and_eq_true] at hunc; exact hunc.2
            simp [h4, hc0] at hexpF
          · simp [h4]
        simp only [hns4, Bool.false_eq_true, ↓reduceIte, Bool.and_eq_true,
                   decide_eq_true_eq] at hokN ⊢
        have hmod : (s.execPc + 1) % 256 = s.execPc + 1 := Nat.mod_eq_of_lt (by omega)
        have huc : isUcodeBr c = true := by
          simp only [isUncondBr, Bool.and_eq_true] at hunc; exact hunc.1.2
        have hc0 : (c.condCode == 0) = true := by
          simp only [isUncondBr, Bool.and_eq_true] at hunc; exact hunc.2
        simp [hmod, huc, hc0]
      · simp only [hunc, Bool.false_eq_true, ↓reduceIte] at hokN ⊢
        by_cases hany : isAnyBr c = true
        · simp only [hany, ↓reduceIte] at hokN ⊢
          by_cases h4 : c.nextSel = 4
          · simp only [h4, beq_self_eq_true, ↓reduceIte, Bool.and_eq_true,
                       decide_eq_true_eq] at hokN ⊢
            have hmod : (s.execPc + 1) % 256 = s.execPc + 1 := Nat.mod_eq_of_lt (by omega)
            have hnl : isLoopBr c = false := by cases hl : isLoopBr c <;> simp_all
            have hcmF : (if (c.condCode == 0) = true then true else e.condOracle) = false := by
              simp only [h4, beq_self_eq_true, Bool.true_and] at hexpF; exact hexpF
            simp only [hmod, hnl, hcmF, Bool.false_and, Bool.and_false, Bool.or_self, List.mem_singleton]
          · have h4b : (c.nextSel == 4) = false := by simp [h4]
            simp only [h4b, Bool.false_eq_true, ↓reduceIte, Bool.and_eq_true,
                       decide_eq_true_eq] at hokN ⊢
            have hmod : (s.execPc + 1) % 256 = s.execPc + 1 := Nat.mod_eq_of_lt (by omega)
            rw [hmod]
            cases (isLoopBr c && (s.loopCnt != 0) ||
                   isUcodeBr c && (if c.condCode == 0 then true else e.condOracle)) <;> simp
        · simp only [hany, Bool.false_eq_true, ↓reduceIte, Bool.and_eq_true,
                     decide_eq_true_eq] at hokN ⊢
          have hmod : (s.execPc + 1) % 256 = s.execPc + 1 := Nat.mod_eq_of_lt (by omega)
          have hanyF : isAnyBr c = false := by cases ha : isAnyBr c <;> simp_all
          obtain ⟨hnl, hnu, _⟩ := not_anyBr_elim hanyF
          simp [hmod, hnl, hnu]
    · -- Delay-slot step
      rcases hdly hbt with ⟨hge1, hpcReg, _⟩
      have hrb : reachBits.testBit (2 * s.execPc + 1) = true := by
        simpa [stateIdx, hbt] using hreach
      have hnz : (s.execPc == 0) = false := by simp; omega
      simp only [hrb, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hnz,
                 Bool.and_eq_true, Bool.not_eq_true', decide_eq_true_eq] at hokD
      obtain ⟨hnl, hnu, h4b⟩ := not_anyBr_elim hokD.1.1.1.1
      simp [hnl, hnu, h4b, hpcReg]

/-- `O(n)` verifier of the untrusted backward-potential WCET certificate `(fwdBits, remPairs)`
    for timer `tSel` and integer cycle budget `budget`. -/
def verifyWcet (words : List Nat) (reachBits : Nat) (tSel : Bool) (budget : Nat)
    (fwdBits : Nat) (remPairs : List (Nat × Nat)) : Bool :=
  let n := words.length
  allBelow (2 * n) fun idx =>
    let pc := idx / 2
    let isDly := (idx % 2) == 1
    let okSrc :=
      if !(reachBits.testBit idx && isPaceWaitOn words tSel pc) then true
      else
        (cfgSuccs words pc isDly).all fun (vpc, vdly) =>
          let vidx := stateIdx vpc vdly
          if isPaceWaitOn words tSel vpc then 1 ≤ budget
          else if isPacingBarrier words tSel vpc vdly then true
          else fwdBits.testBit vidx && (lookupRem remPairs vidx ≤ budget)
    let okFwd :=
      if !fwdBits.testBit idx then true
      else
        let ru := lookupRem remPairs idx
        (cfgSuccs words pc isDly).all fun (vpc, vdly) =>
          let vidx := stateIdx vpc vdly
          if isPaceWaitOn words tSel vpc then 2 ≤ ru
          else if isPacingBarrier words tSel vpc vdly then true
          else
            let rv := lookupRem remPairs vidx
            fwdBits.testBit vidx && (if rv == 0 then true else rv + 1 ≤ ru)
    okSrc && okFwd

/-- Inductive active-cycle trace segment of the actual `SBB-03` machine `stepSeq`,
    starting at `s0` and reaching a `pace_wait(tSel)` state without crossing any
    `isPacingBarrier` or intermediate `pace_wait(tSel)`. -/
inductive BarrierFreeTail (words : List Nat) (tSel : Bool) : SeqState → Nat → Prop
  | hit (s : SeqState) (e : StepEnv) :
      s.trapTriggered = false →
      didIssue words s e = true →
      (stepSeq words s e).trapTriggered = false →
      (stepSeq words s e).halted = false →
      isPaceWaitOn words tSel (stepSeq words s e).execPc = true →
      BarrierFreeTail words tSel s 1
  | step (s : SeqState) (e : StepEnv) (k : Nat) :
      s.trapTriggered = false →
      didIssue words s e = true →
      (stepSeq words s e).trapTriggered = false →
      (stepSeq words s e).halted = false →
      isPaceWaitOn words tSel (stepSeq words s e).execPc = false →
      isPacingBarrier words tSel (stepSeq words s e).execPc (stepSeq words s e).branchTakenPrev = false →
      BarrierFreeTail words tSel (stepSeq words s e) k →
      BarrierFreeTail words tSel s (k + 1)

private theorem idx_div_mod (pc : Nat) (b : Bool) :
    stateIdx pc b / 2 = pc ∧ ((stateIdx pc b % 2) == 1) = b := by
  cases b <;> simp [stateIdx] <;> omega

private theorem tail_rem_ge {words : List Nat} {reachBits : Nat} {tSel : Bool}
    {budget fwdBits : Nat} {remPairs : List (Nat × Nat)}
    (hSafe : verifySafety words reachBits = true)
    (hWcet : verifyWcet words reachBits tSel budget fwdBits remPairs = true) :
    ∀ {s : SeqState} {k : Nat},
      BarrierFreeTail words tSel s k →
      SafeInv words reachBits s →
      fwdBits.testBit (stateIdx s.execPc s.branchTakenPrev) = true →
      k + 1 ≤ lookupRem remPairs (stateIdx s.execPc s.branchTakenPrev) := by
  intro s k htail
  induction htail with
  | hit s e hsnt hiss hnt hnh hpw =>
      intro hinv hfwd
      have hlt : s.execPc < words.length := (hinv.2 hsnt).1
      have hidxLt : stateIdx s.execPc s.branchTakenPrev < 2 * words.length := by
        cases s.branchTakenPrev <;> simp [stateIdx] <;> omega
      simp only [verifyWcet, allBelow_true_iff] at hWcet
      have hnode := (Bool.and_eq_true _ _).mp (hWcet _ hidxLt)
      have hokFwd := hnode.2
      obtain ⟨hdiv, hmod⟩ := idx_div_mod s.execPc s.branchTakenPrev
      simp only [hfwd, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hdiv, hmod,
                 List.all_eq_true] at hokFwd
      have hmem := stepSeq_mem_cfgSuccs hSafe s e hinv hiss hnt hnh
      have hedge := hokFwd _ hmem
      simp only [hpw, ↓reduceIte, decide_eq_true_eq] at hedge
      exact hedge
  | step s e k hsnt hiss hnt hnh hnopw hnobar hrest ih =>
      intro hinv hfwd
      have hlt : s.execPc < words.length := (hinv.2 hsnt).1
      have hidxLt : stateIdx s.execPc s.branchTakenPrev < 2 * words.length := by
        cases s.branchTakenPrev <;> simp [stateIdx] <;> omega
      simp only [verifyWcet, allBelow_true_iff] at hWcet
      have hnode := (Bool.and_eq_true _ _).mp (hWcet _ hidxLt)
      have hokFwd := hnode.2
      obtain ⟨hdiv, hmod⟩ := idx_div_mod s.execPc s.branchTakenPrev
      simp only [hfwd, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hdiv, hmod,
                 List.all_eq_true] at hokFwd
      have hmem := stepSeq_mem_cfgSuccs hSafe s e hinv hiss hnt hnh
      have hedge := hokFwd _ hmem
      simp only [hnopw, hnobar, Bool.false_eq_true, ↓reduceIte, Bool.and_eq_true] at hedge
      have hinv' := safeInv_step hSafe s e hinv
      have hk := ih hinv' hedge.1
      have hrvPos : (lookupRem remPairs (stateIdx (stepSeq words s e).execPc
                      (stepSeq words s e).branchTakenPrev) == 0) = false := by
        simp; omega
      have hcmp := hedge.2
      simp only [hrvPos, Bool.false_eq_true, ↓reduceIte, decide_eq_true_eq] at hcmp
      omega

/--
**Main WCET Soundness Theorem ("No Late Paced Edge"):**
If `verifySafety words reachBits = true` and
`verifyWcet words reachBits tSel budget fwdBits remPairs = true`,
then **every** barrier-free active-cycle execution segment of length `m` on the real
`SBB-03` hardware machine `stepSeq` starting from **any** reachable `pace_wait(tSel)`
state `s0` (`s0 = runSeq words env t0`) and arriving at the next `pace_wait(tSel)`
satisfies **`m ≤ budget`** (`slack = budget - m ≥ 0`).
-/
theorem verifyWcet_sound {words : List Nat} {reachBits : Nat} {tSel : Bool}
    {budget fwdBits : Nat} {remPairs : List (Nat × Nat)}
    (hSafe : verifySafety words reachBits = true)
    (hWcet : verifyWcet words reachBits tSel budget fwdBits remPairs = true)
    {s0 : SeqState} {m : Nat}
    (hinv0 : SafeInv words reachBits s0)
    (hs0nt : s0.trapTriggered = false)
    (hs0pw : isPaceWaitOn words tSel s0.execPc = true)
    (hseg : BarrierFreeTail words tSel s0 m) :
    m ≤ budget := by
  have hlt : s0.execPc < words.length := (hinv0.2 hs0nt).1
  have hreach : reachBits.testBit (stateIdx s0.execPc s0.branchTakenPrev) = true :=
    (hinv0.2 hs0nt).2.1
  have hidxLt : stateIdx s0.execPc s0.branchTakenPrev < 2 * words.length := by
    cases s0.branchTakenPrev <;> simp [stateIdx] <;> omega
  have hWcet' := hWcet
  simp only [verifyWcet, allBelow_true_iff] at hWcet'
  have hnode := (Bool.and_eq_true _ _).mp (hWcet' _ hidxLt)
  have hokSrc := hnode.1
  obtain ⟨hdiv, hmod⟩ := idx_div_mod s0.execPc s0.branchTakenPrev
  simp only [hdiv, hmod, hreach, hs0pw, Bool.and_self, Bool.not_true,
             Bool.false_eq_true, ↓reduceIte, List.all_eq_true] at hokSrc
  cases hseg with
  | hit _ e _ hiss hnt hnh hpw =>
      have hmem := stepSeq_mem_cfgSuccs hSafe s0 e hinv0 hiss hnt hnh
      have hedge := hokSrc _ hmem
      simp only [hpw, ↓reduceIte, decide_eq_true_eq] at hedge
      exact hedge
  | step _ e k _ hiss hnt hnh hnopw hnobar hrest =>
      have hmem := stepSeq_mem_cfgSuccs hSafe s0 e hinv0 hiss hnt hnh
      have hedge := hokSrc _ hmem
      simp only [hnopw, hnobar, Bool.false_eq_true, ↓reduceIte,
                 Bool.and_eq_true, decide_eq_true_eq] at hedge
      have hinv1 := safeInv_step hSafe s0 e hinv0
      have hrem := tail_rem_ge hSafe hWcet hrest hinv1 hedge.1
      omega

/-- Check that every raw word in a `.hex` ROM fits in 64 bits (`< 2^64`). -/
def allWordsFit64 (words : List Nat) : Bool :=
  words.all (fun w => w < 2 ^ 64)

/-- Combined certificate check for one corpus entry (safety + tight WCET ≤ budget + trap flag). -/
def checkEntryCert (words : List Nat) (budget tightWcet : Nat) (usesTrapVec : Bool)
    (reachBits fwd0Bits : Nat) (rem0Pairs : List (Nat × Nat))
    (fwd1Bits : Nat) (rem1Pairs : List (Nat × Nat)) : Bool :=
  allWordsFit64 words &&
  decide (tightWcet ≤ budget) &&
  verifySafety words reachBits &&
  (if usesTrapVec then true else verifyNoTrapVec words reachBits) &&
  verifyWcet words reachBits false tightWcet fwd0Bits rem0Pairs &&
  verifyWcet words reachBits true  tightWcet fwd1Bits rem1Pairs

end ProtoSeq.Sbb03Cert
