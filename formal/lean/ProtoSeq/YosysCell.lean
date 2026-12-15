/-!
# Strict Yosys RTLIL Cell Semantics in Lean 4 (Axilicon-Style)

Defines **one fixed, bit-exact Lean 4 rule per Yosys RTLIL primitive cell**
matching Yosys `techlibs/common/simlib.v`, inspired by the Axilicon multi-level
verification framework (arXiv:2612.18767):

- Every supported Yosys cell (`$add`, `$sub`, `$and`, `$or`, `$xor`, `$not`,
  `$eq`, `$ne`, `$logic_and`, `$logic_or`, `$logic_not`, `$reduce_bool`,
  `$reduce_or`, `$mux`, `$pmux`, `$dff`, `$adff`) has a single canonical
  `BitVec` definition.
- `scripts/yosys_to_lean.py` rejects any unrecognized cell type rather than
  approximating, and lowers any Yosys `"x"`/`"z"` constant bit to an
  unconstrained free input (`BitVec 1`).
- Every definition uses only pure Lean 4 `BitVec` primitives (**ZERO `sorry`,
  ZERO `bv_decide` / `ofReduceBool`, ZERO custom axioms**).
-/

namespace ProtoSeq.YosysCell

/-- Extend a `BitVec w` to `wOut` bits using unsigned (`signed = false`) or
    two's-complement sign extension (`signed = true`), matching Yosys `simlib.v`. -/
@[inline] def yExt {w : Nat} (v : BitVec w) (signed : Bool) (wOut : Nat) : BitVec wOut :=
  if signed then BitVec.signExtend wOut v else BitVec.zeroExtend wOut v

/-- Yosys `$add`: extend `A` and `B` according to `A_SIGNED`/`B_SIGNED` to `Y_WIDTH` and add. -/
@[inline] def yAdd {wa wb : Nat} (a : BitVec wa) (b : BitVec wb)
    (aSigned bSigned : Bool) (wy : Nat) : BitVec wy :=
  yExt a aSigned wy + yExt b bSigned wy

/-- Yosys `$sub`: extend `A` and `B` according to `A_SIGNED`/`B_SIGNED` to `Y_WIDTH` and subtract. -/
@[inline] def ySub {wa wb : Nat} (a : BitVec wa) (b : BitVec wb)
    (aSigned bSigned : Bool) (wy : Nat) : BitVec wy :=
  yExt a aSigned wy - yExt b bSigned wy

/-- Yosys `$and`: bitwise AND after width/sign extension to `Y_WIDTH`. -/
@[inline] def yAnd {wa wb : Nat} (a : BitVec wa) (b : BitVec wb)
    (aSigned bSigned : Bool) (wy : Nat) : BitVec wy :=
  yExt a aSigned wy &&& yExt b bSigned wy

/-- Yosys `$or`: bitwise OR after width/sign extension to `Y_WIDTH`. -/
@[inline] def yOr {wa wb : Nat} (a : BitVec wa) (b : BitVec wb)
    (aSigned bSigned : Bool) (wy : Nat) : BitVec wy :=
  yExt a aSigned wy ||| yExt b bSigned wy

/-- Yosys `$xor`: bitwise XOR after width/sign extension to `Y_WIDTH`. -/
@[inline] def yXor {wa wb : Nat} (a : BitVec wa) (b : BitVec wb)
    (aSigned bSigned : Bool) (wy : Nat) : BitVec wy :=
  yExt a aSigned wy ^^^ yExt b bSigned wy

/-- Yosys `$not`: bitwise NOT after width/sign extension to `Y_WIDTH`. -/
@[inline] def yNot {wa : Nat} (a : BitVec wa) (aSigned : Bool) (wy : Nat) : BitVec wy :=
  ~~~(yExt a aSigned wy)

/-- Yosys `$eq`: extend operands to `max wa wb`, return `1#1` iff equal. -/
@[inline] def yEq {wa wb : Nat} (a : BitVec wa) (b : BitVec wb)
    (aSigned bSigned : Bool) : BitVec 1 :=
  let w := max wa wb
  if yExt a aSigned w == yExt b bSigned w then 1#1 else 0#1

/-- Yosys `$ne`: extend operands to `max wa wb`, return `1#1` iff not equal. -/
@[inline] def yNe {wa wb : Nat} (a : BitVec wa) (b : BitVec wb)
    (aSigned bSigned : Bool) : BitVec 1 :=
  let w := max wa wb
  if yExt a aSigned w != yExt b bSigned w then 1#1 else 0#1

/-- Yosys `$reduce_bool`: `1#1` iff operand is non-zero. -/
@[inline] def yReduceBool {wa : Nat} (a : BitVec wa) : BitVec 1 :=
  if a != 0#wa then 1#1 else 0#1

/-- Yosys `$reduce_or`: `1#1` iff any bit of operand is `1` (identical to `$reduce_bool`). -/
@[inline] def yReduceOr {wa : Nat} (a : BitVec wa) : BitVec 1 :=
  if a != 0#wa then 1#1 else 0#1

/-- Yosys `$logic_not`: `1#1` iff operand is zero. -/
@[inline] def yLogicNot {wa : Nat} (a : BitVec wa) : BitVec 1 :=
  if a == 0#wa then 1#1 else 0#1

/-- Yosys `$logic_and`: `1#1` iff both operands are non-zero. -/
@[inline] def yLogicAnd {wa wb : Nat} (a : BitVec wa) (b : BitVec wb) : BitVec 1 :=
  if (a != 0#wa) && (b != 0#wb) then 1#1 else 0#1

/-- Yosys `$logic_or`: `1#1` iff either operand is non-zero. -/
@[inline] def yLogicOr {wa wb : Nat} (a : BitVec wa) (b : BitVec wb) : BitVec 1 :=
  if (a != 0#wa) || (b != 0#wb) then 1#1 else 0#1

/-- Yosys `$mux`: selects `b` when `s == 1#1`, else `a`. -/
@[inline] def yMux {w : Nat} (a b : BitVec w) (s : BitVec 1) : BitVec w :=
  if s == 1#1 then b else a

/-- Helper for Yosys `$pmux`: scan selector bits from `0` up to `k - 1`,
    selecting the corresponding `w`-bit slice of `b` (matching `simlib.v`
    for one-hot / disjoint case arms). -/
def yPmuxAux {w k : Nat} (a : BitVec w) (b : BitVec (k * w)) (s : BitVec k) : Nat → BitVec w
  | 0 => a
  | i + 1 =>
      if s.getLsbD i then
        BitVec.extractLsb' (i * w) w b
      else
        yPmuxAux a b s i

/-- Yosys `$pmux`: parallel priority mux with `k` select lines and `k * w`-bit `B` bus. -/
@[inline] def yPmux {w k : Nat} (a : BitVec w) (b : BitVec (k * w)) (s : BitVec k) : BitVec w :=
  yPmuxAux a b s k

/-- Yosys `$dff`: synchronous register next-state capture. -/
@[inline] def yDff {w : Nat} (d : BitVec w) : BitVec w := d

/-- Yosys `$adff`: asynchronous-reset register next-state capture.
    When `(arst == 1#1) == arstPol`, captures `arstVal`; otherwise captures `d`. -/
@[inline] def yAdff {w : Nat} (arst : BitVec 1) (arstPol : Bool) (arstVal d : BitVec w) : BitVec w :=
  if (arst == 1#1) == arstPol then arstVal else d

/-- Extract a single bit at LSB index `idx` as a `BitVec 1`. -/
@[inline] def yBit {w : Nat} (v : BitVec w) (idx : Nat) : BitVec 1 :=
  BitVec.extractLsb' idx 1 v

/-- Extract `len` bits starting at LSB index `lo`. -/
@[inline] def ySlice {w : Nat} (v : BitVec w) (lo len : Nat) : BitVec len :=
  BitVec.extractLsb' lo len v

/-- Convert `Bool` to `BitVec 1`. -/
@[inline] def boolToBit (b : Bool) : BitVec 1 :=
  if b then 1#1 else 0#1

/-- Convert `BitVec 1` to `Bool`. -/
@[inline] def bitToBool (v : BitVec 1) : Bool :=
  v == 1#1

end ProtoSeq.YosysCell
