import Std.Tactic.BVDecide

/-!
# IHP 130nm `sg13cmos5l` Standard-Cell & Yosys Bit-Cell Semantics in Lean 4

One fixed, bit-exact Boolean rule per functional `sg13cmos5l_*` standard cell
present in the committed `4×4` post-P&R routed netlist
`tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v` (34 functional cell types,
verified against `sg13cmos5l_stdcell_typ_1p20V_25C.lib` from IHP-Open-PDK `2bbec75`),
plus the Yosys bit-level gate primitives (`$_AND_`, `$_NOT_`, etc.) used for the
frozen Gate `G1` RTL reference model.

Follows Axilicon's strict translation discipline (arXiv:2612.18767):
- Exactly one canonical definition per standard cell.
- Any unrecognized cell type is rejected by `scripts/gl_to_lean.py`.
- Any undefined (`x`/`z`) net becomes an explicit unconstrained free input.
-/

namespace ProtoSeqGL.Sg13Cells

-- ============================================================================
-- IHP SG13CMOS5L Standard Cells (34 functional types from PDK 2bbec75)
-- ============================================================================

abbrev sg13_tiehi : Bool := true
abbrev sg13_tielo : Bool := false

abbrev sg13_buf_1 (a : Bool) : Bool := a
abbrev sg13_buf_8 (a : Bool) : Bool := a
abbrev sg13_dlygate4sd3_1 (a : Bool) : Bool := a

abbrev sg13_inv_1 (a : Bool) : Bool := !a
abbrev sg13_inv_2 (a : Bool) : Bool := !a
abbrev sg13_inv_4 (a : Bool) : Bool := !a
abbrev sg13_inv_8 (a : Bool) : Bool := !a

abbrev sg13_and2_1 (a b : Bool) : Bool := a && b
abbrev sg13_and3_1 (a b c : Bool) : Bool := a && b && c
abbrev sg13_and4_1 (a b c d : Bool) : Bool := a && b && c && d

abbrev sg13_or2_1 (a b : Bool) : Bool := a || b
abbrev sg13_or3_1 (a b c : Bool) : Bool := a || b || c
abbrev sg13_or4_1 (a b c d : Bool) : Bool := a || b || c || d

abbrev sg13_nand2_1 (a b : Bool) : Bool := !(a && b)
abbrev sg13_nand2b_1 (a_n b : Bool) : Bool := !((!a_n) && b)
abbrev sg13_nand3_1 (a b c : Bool) : Bool := !(a && b && c)
abbrev sg13_nand3b_1 (a_n b c : Bool) : Bool := !((!a_n) && b && c)
abbrev sg13_nand4_1 (a b c d : Bool) : Bool := !(a && b && c && d)

abbrev sg13_nor2_1 (a b : Bool) : Bool := !(a || b)
abbrev sg13_nor2b_1 (a b_n : Bool) : Bool := !(a || (!b_n))
abbrev sg13_nor3_1 (a b c : Bool) : Bool := !(a || b || c)
abbrev sg13_nor4_1 (a b c d : Bool) : Bool := !(a || b || c || d)

abbrev sg13_xor2_1 (a b : Bool) : Bool := xor a b
abbrev sg13_xnor2_1 (a b : Bool) : Bool := !(xor a b)

abbrev sg13_a21o_1 (a1 a2 b1 : Bool) : Bool := (a1 && a2) || b1
abbrev sg13_a21oi_1 (a1 a2 b1 : Bool) : Bool := !((a1 && a2) || b1)
abbrev sg13_a22oi_1 (a1 a2 b1 b2 : Bool) : Bool := !((a1 && a2) || (b1 && b2))
abbrev sg13_a221oi_1 (a1 a2 b1 b2 c1 : Bool) : Bool := !((a1 && a2) || (b1 && b2) || c1)
abbrev sg13_o21ai_1 (a1 a2 b1 : Bool) : Bool := !((a1 || a2) && b1)

abbrev sg13_mux2_1 (a0 a1 s : Bool) : Bool := if s then a1 else a0
abbrev sg13_mux4_1 (a0 a1 a2 a3 s0 s1 : Bool) : Bool :=
  if s1 then (if s0 then a3 else a2) else (if s0 then a1 else a0)

/-- `sg13cmos5l_dfrbpq_1`: rising-edge DFF with active-low async reset `RESET_B` (resets to `false`). -/
abbrev sg13_dfrbpq_1 (d reset_b : Bool) : Bool :=
  if !reset_b then false else d

-- ============================================================================
-- Yosys Bit-Level Gate Primitives (for frozen Gate G1 RTL reference netlist)
-- ============================================================================

abbrev y_not (a : Bool) : Bool := !a
abbrev y_and (a b : Bool) : Bool := a && b
abbrev y_or (a b : Bool) : Bool := a || b
abbrev y_xor (a b : Bool) : Bool := xor a b
abbrev y_xnor (a b : Bool) : Bool := !(xor a b)
abbrev y_nand (a b : Bool) : Bool := !(a && b)
abbrev y_nor (a b : Bool) : Bool := !(a || b)
abbrev y_andnot (a b : Bool) : Bool := a && (!b)
abbrev y_ornot (a b : Bool) : Bool := a || (!b)
abbrev y_mux (a b s : Bool) : Bool := if s then b else a
abbrev y_nmux (a b s : Bool) : Bool := !(if s then b else a)
abbrev y_aoi3 (a b c : Bool) : Bool := !((a && b) || c)
abbrev y_oai3 (a b c : Bool) : Bool := !((a || b) && c)
abbrev y_aoi4 (a b c d : Bool) : Bool := !((a && b) || (c && d))
abbrev y_oai4 (a b c d : Bool) : Bool := !((a || b) && (c || d))

/-- Yosys `$_DFF_P_` (no async reset). -/
abbrev y_dff_p (d : Bool) : Bool := d

/-- Yosys `$_DFF_PN0_` (active-low async reset `R` -> `false`). -/
abbrev y_dff_pn0 (d r : Bool) : Bool := if !r then false else d

/-- Yosys `$_DFF_PN1_` (active-low async reset `R` -> `true`). -/
abbrev y_dff_pn1 (d r : Bool) : Bool := if !r then true else d

-- Sanity check that `bv_decide` (CaDiCaL + LRAT) works cleanly on `sg13cmos5l` cells
theorem sg13_mux2_a22oi_equiv (a0 a1 s : Bool) :
    sg13_mux2_1 a0 a1 s = sg13_inv_1 (sg13_a22oi_1 (sg13_inv_1 s) a0 s a1) := by
  bv_decide

end ProtoSeqGL.Sg13Cells
