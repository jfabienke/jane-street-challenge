import ProtoSeq.IsaSpec

/-!
# ProtoSeq 64-Bit Horizontal VLIW ISA Specification & Encoding Bijection

Formalizes the complete 64-bit VLIW instruction word defined in `spec/isa_csr.toml`
(via the single-source generated module `ProtoSeq.IsaSpec`) and proves:

1. The 28 VLIW bitfield slices are valid (`lsb ≤ msb < 64`), pairwise disjoint,
   and partition `[63:0]` exactly (`sum of widths = 64`).
2. `encode` and `decode` form a total bijection on `BitVec 64`
   (`encode (decode w) = w` and `decode (encode ins) = ins`).
3. The all-zero SRAM word `0` corresponds bijectively to `VliwInsn.nop`.
4. All CSR addresses in `spec/isa_csr.toml` are `< 0x80` (7-bit addressable)
   and pairwise distinct.
5. The fast `Nat`-based field extractor used inside the kernel binary certifier
   (`ProtoSeq.Sbb03Cert`) agrees bit-for-bit with `BitVec 64` `decode`.

All proofs use pure Lean kernel reduction / structural arithmetic — zero `sorry`,
zero `native_decide`, zero `bv_decide` (`Lean.ofReduceBool`).
-/

namespace ProtoSeq.Isa

open ProtoSeq.IsaSpec

/-- Total width of all 28 VLIW fields in `spec/isa_csr.toml`. -/
def totalSliceWidth : Nat :=
  vliwFieldSlices.foldl (fun acc (_, msb, lsb) => acc + (msb - lsb + 1)) 0

/-- Every slice satisfies `lsb ≤ msb < 64`. -/
def allSlicesInBounds : Bool :=
  vliwFieldSlices.all fun (_, msb, lsb) => lsb ≤ msb && msb < microcodeWidth

/-- Number of slices claiming bit position `b`. -/
def sliceOwners (b : Nat) : Nat :=
  vliwFieldSlices.foldl (fun acc (_, msb, lsb) => if lsb ≤ b && b ≤ msb then acc + 1 else acc) 0

/-- Every bit in `0..63` is owned by exactly one VLIW field. -/
def slicesPartition64 : Bool :=
  (List.range microcodeWidth).all fun b => sliceOwners b == 1

theorem vliw_total_width_eq_64 : totalSliceWidth = 64 := by decide

theorem vliw_slices_in_bounds : allSlicesInBounds = true := by decide

theorem vliw_slices_partition_64 : slicesPartition64 = true := by decide

/-- Pairwise uniqueness check for a list of `Nat`s. -/
def allDistinct : List Nat → Bool
  | [] => true
  | x :: xs => !(xs.contains x) && allDistinct xs

theorem csr_addresses_fit_7bit :
    (csrMap.all fun (_, addr) => addr < 128) = true := by decide

theorem csr_addresses_pairwise_distinct :
    allDistinct (csrMap.map Prod.snd) = true := by decide

/-- Complete 28-field representation of a 64-bit ProtoSeq VLIW instruction word. -/
structure VliwInsn where
  imm          : BitVec 8   -- [63:56]
  immDest      : BitVec 2   -- [55:54]
  shiftDir     : Bool       -- [53]
  shiftEn      : Bool       -- [52]
  shiftAmt     : BitVec 5   -- [51:47]
  shiftLoad    : Bool       -- [46]
  crcEn        : Bool       -- [45]
  crcReset     : Bool       -- [44]
  lineModEn    : Bool       -- [43]
  stuffEn      : Bool       -- [42]
  stuffErrClr  : Bool       -- [41]
  nextAddrSel  : BitVec 3   -- [40:38]
  condCode     : BitVec 4   -- [37:34]
  loopCtrl     : BitVec 2   -- [33:32]
  branchTarget : BitVec 6   -- [31:26]
  pinOut       : BitVec 4   -- [25:22]
  pinOe        : BitVec 4   -- [21:18]
  timerStart   : Bool       -- [17]
  timerSel     : Bool       -- [16]
  timerMode    : BitVec 2   -- [15:14]
  paceWait     : Bool       -- [13]
  txFifoPop    : Bool       -- [12]
  rxFifoPush   : Bool       -- [11]
  rxSrcSel     : Bool       -- [10]
  dmaReqTrig   : Bool       -- [9]
  irqAssert    : Bool       -- [8]
  csrStrobe    : Bool       -- [7]
  csrAddr      : BitVec 7   -- [6:0]
  deriving DecidableEq, Repr

/-- Canonical all-zero NOP instruction (matches SRAM reset / `active_ucode` mask). -/
def VliwInsn.nop : VliwInsn :=
  { imm := 0, immDest := 0,
    shiftDir := false, shiftEn := false, shiftAmt := 0, shiftLoad := false,
    crcEn := false, crcReset := false,
    lineModEn := false, stuffEn := false, stuffErrClr := false,
    nextAddrSel := 0, condCode := 0, loopCtrl := 0, branchTarget := 0,
    pinOut := 0, pinOe := 0,
    timerStart := false, timerSel := false, timerMode := 0, paceWait := false,
    txFifoPop := false, rxFifoPush := false, rxSrcSel := false,
    dmaReqTrig := false, irqAssert := false, csrStrobe := false, csrAddr := 0 }

/-- Pack a `VliwInsn` into its canonical 64-bit word using `BitVec` concatenation. -/
def encode (i : VliwInsn) : BitVec 64 :=
  let hi : BitVec 32 :=
    i.imm ++ i.immDest ++
    BitVec.ofBool i.shiftDir ++ BitVec.ofBool i.shiftEn ++ i.shiftAmt ++
    BitVec.ofBool i.shiftLoad ++ BitVec.ofBool i.crcEn ++ BitVec.ofBool i.crcReset ++
    BitVec.ofBool i.lineModEn ++ BitVec.ofBool i.stuffEn ++ BitVec.ofBool i.stuffErrClr ++
    i.nextAddrSel ++ i.condCode ++ i.loopCtrl
  let lo : BitVec 32 :=
    i.branchTarget ++ i.pinOut ++ i.pinOe ++
    BitVec.ofBool i.timerStart ++ BitVec.ofBool i.timerSel ++ i.timerMode ++
    BitVec.ofBool i.paceWait ++
    BitVec.ofBool i.txFifoPop ++ BitVec.ofBool i.rxFifoPush ++ BitVec.ofBool i.rxSrcSel ++
    BitVec.ofBool i.dmaReqTrig ++ BitVec.ofBool i.irqAssert ++ BitVec.ofBool i.csrStrobe ++
    i.csrAddr
  hi ++ lo

/-- Unpack a 64-bit word into `VliwInsn` using the bit positions from `ProtoSeq.IsaSpec`. -/
def decode (w : BitVec 64) : VliwInsn :=
  { imm          := w.extractLsb' immLsb 8
    immDest      := w.extractLsb' immDestLsb 2
    shiftDir     := w.getLsbD shiftDirBit
    shiftEn      := w.getLsbD shiftEnBit
    shiftAmt     := w.extractLsb' shiftAmtLsb 5
    shiftLoad    := w.getLsbD shiftLoadBit
    crcEn        := w.getLsbD crcEnBit
    crcReset     := w.getLsbD crcResetBit
    lineModEn    := w.getLsbD lineModEnBit
    stuffEn      := w.getLsbD stuffEnBit
    stuffErrClr  := w.getLsbD stuffErrClrBit
    nextAddrSel  := w.extractLsb' nextAddrLsb 3
    condCode     := w.extractLsb' condCodeLsb 4
    loopCtrl     := w.extractLsb' loopCtrlLsb 2
    branchTarget := w.extractLsb' branchTargetLsb 6
    pinOut       := w.extractLsb' pinOutLsb 4
    pinOe        := w.extractLsb' pinOeLsb 4
    timerStart   := w.getLsbD timerStartBit
    timerSel     := w.getLsbD timerSelBit
    timerMode    := w.extractLsb' timerModeLsb 2
    paceWait     := w.getLsbD paceWaitBit
    txFifoPop    := w.getLsbD txFifoPopBit
    rxFifoPush   := w.getLsbD rxFifoPushBit
    rxSrcSel     := w.getLsbD rxSrcSelBit
    dmaReqTrig   := w.getLsbD dmaReqTrigBit
    irqAssert    := w.getLsbD irqAssertBit
    csrStrobe    := w.getLsbD csrStrobeBit
    csrAddr      := w.extractLsb' csrAddrLsb 7 }

private theorem getLsbD_ofBool_zero (b : Bool) (i : Nat) (hi : i = 0) :
    (BitVec.ofBool b).getLsbD i = b := by
  subst hi; cases b <;> rfl

private theorem getLsbD_extractLsb'_lt {m : Nat} (w : BitVec m) (s n i : Nat) (h : i < n) :
    (w.extractLsb' s n).getLsbD i = w.getLsbD (s + i) := by
  rw [BitVec.getLsbD_extractLsb']
  simp [h]

/-- Right inverse: `encode (decode w) = w` for every 64-bit word `w`. -/
theorem encode_decode (w : BitVec 64) : encode (decode w) = w := by
  apply BitVec.eq_of_getLsbD_eq
  intro i hi
  simp only [encode, decode,
    immLsb, immDestLsb, shiftDirBit, shiftEnBit, shiftAmtLsb, shiftLoadBit,
    crcEnBit, crcResetBit, lineModEnBit, stuffEnBit, stuffErrClrBit,
    nextAddrLsb, condCodeLsb, loopCtrlLsb, branchTargetLsb,
    pinOutLsb, pinOeLsb, timerStartBit, timerSelBit, timerModeLsb, paceWaitBit,
    txFifoPopBit, rxFifoPushBit, rxSrcSelBit, dmaReqTrigBit, irqAssertBit,
    csrStrobeBit, csrAddrLsb]
  repeat' (rw [BitVec.getLsbD_append]; split)
  all_goals (
    first
    | (rw [getLsbD_ofBool_zero _ _ (by omega)]; congr 1; omega)
    | (rw [getLsbD_extractLsb'_lt _ _ _ _ (by omega)]; congr 1; omega)
  )

/-- Left inverse: `decode (encode i) = i` for every 28-field `VliwInsn`. -/
theorem decode_encode (i : VliwInsn) : decode (encode i) = i := by
  rcases i with ⟨imm, immDest, shiftDir, shiftEn, shiftAmt, shiftLoad, crcEn, crcReset,
    lineModEn, stuffEn, stuffErrClr, nextAddrSel, condCode, loopCtrl, branchTarget,
    pinOut, pinOe, timerStart, timerSel, timerMode, paceWait, txFifoPop, rxFifoPush,
    rxSrcSel, dmaReqTrig, irqAssert, csrStrobe, csrAddr⟩
  simp only [decode, encode,
    immLsb, immDestLsb, shiftDirBit, shiftEnBit, shiftAmtLsb, shiftLoadBit,
    crcEnBit, crcResetBit, lineModEnBit, stuffEnBit, stuffErrClrBit,
    nextAddrLsb, condCodeLsb, loopCtrlLsb, branchTargetLsb,
    pinOutLsb, pinOeLsb, timerStartBit, timerSelBit, timerModeLsb, paceWaitBit,
    txFifoPopBit, rxFifoPushBit, rxSrcSelBit, dmaReqTrigBit, irqAssertBit,
    csrStrobeBit, csrAddrLsb]
  congr 1
  all_goals (
    first
    | (apply BitVec.eq_of_getLsbD_eq; intro k hk
       rw [getLsbD_extractLsb'_lt _ _ _ _ hk]
       repeat' (rw [BitVec.getLsbD_append]; split <;> try omega)
       first | rfl | (congr 1; omega))
    | (repeat' (rw [BitVec.getLsbD_append]; split <;> try omega)
       exact getLsbD_ofBool_zero _ _ (by omega))
  )

theorem encode_nop : encode VliwInsn.nop = 0 := by decide

theorem decode_zero : decode 0 = VliwInsn.nop := by decide

/-- Equivalence of `Nat` bit-slice extraction with `BitVec.extractLsb'`. -/
def natBits (w lo width : Nat) : Nat :=
  (w >>> lo) % (2 ^ width)

def natBit (w idx : Nat) : Bool :=
  w.testBit idx

theorem natBits_eq_extractLsb' (w lo width : Nat) (hw : w < 2 ^ 64) :
    natBits w lo width = ((BitVec.ofNat 64 w).extractLsb' lo width).toNat := by
  simp [natBits, BitVec.extractLsb', BitVec.toNat_ofNat, Nat.mod_eq_of_lt hw]

theorem natBit_eq_getLsbD (w idx : Nat) (hi : idx < 64) :
    natBit w idx = (BitVec.ofNat 64 w).getLsbD idx := by
  rw [natBit, BitVec.getLsbD_ofNat]
  simp [hi]

/-- Sign-extended 6-bit relative target `(pc + sext6(rawOff)) mod 256` equals `BitVec 8` arithmetic. -/
def relTargetNat (pc rawOff : Nat) : Nat :=
  (pc + if rawOff ≥ 32 then rawOff + 192 else rawOff) % 256

theorem relTargetNat_eq_bv (pc : BitVec 8) (off : BitVec 6) :
    relTargetNat pc.toNat off.toNat = (pc + off.signExtend 8).toNat := by
  have hpc : pc.toNat < 256 := pc.isLt
  have hoff : off.toNat < 64 := off.isLt
  simp only [relTargetNat, BitVec.toNat_add, BitVec.signExtend, BitVec.toInt]
  split <;> simp <;> omega

end ProtoSeq.Isa
