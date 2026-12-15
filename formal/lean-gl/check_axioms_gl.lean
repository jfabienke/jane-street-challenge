import ProtoSeqGL

/-!
# Strict Axiom Audit for `ProtoSeqGL` Full-Chip `4×4` `sg13cmos5l` Refinement

Prints the exact axiom dependencies of the full-chip routed netlist refinement
theorems. `formal/lean-gl/run_formal_gl.sh` verifies:
- ZERO `sorryAx`, ZERO custom axioms.
- ONLY standard Lean 4 axioms (`propext`, `Quot.sound`, `Classical.choice`) plus
  Lean 4's compiled LRAT certificate checker (`Lean.ofReduceBool`, `Lean.trustCompiler`)
  for `bv_decide` (matching Axilicon's exact trust boundary, arXiv:2612.18767).
-/

#print axioms ProtoSeqGL.Sg13Cells.sg13_mux2_a22oi_equiv
#print axioms ProtoSeqGL.FullChipRefinement.full_chip_routed_refines_rtl_step
#print axioms ProtoSeqGL.FullChipRefinement.full_chip_routed_refines_rtl_out
#print axioms ProtoSeqGL.FullChipRefinement.full_chip_routed_refines_rtl_forever
