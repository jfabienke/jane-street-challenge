import ProtoSeq

/-!
# Strict Axiom Audit for `ProtoSeq` Lean 4 Proofs

Prints the exact axiom dependencies of every top-level theorem.
`formal/lean/run_formal.sh` asserts that ONLY standard Lean 4 kernel axioms
(`propext`, `Quot.sound`, `Classical.choice` — or none at all) appear, and
FAILS immediately if `sorryAx`, `Lean.ofReduceBool`, `Lean.trustCompiler`,
or any custom axiom is ever introduced.
-/

-- 1. Single-source 64-bit VLIW ISA & CSR map (spec/isa_csr.toml)
#print axioms ProtoSeq.Isa.vliw_total_width_eq_64
#print axioms ProtoSeq.Isa.vliw_slices_in_bounds
#print axioms ProtoSeq.Isa.vliw_slices_partition_64
#print axioms ProtoSeq.Isa.csr_addresses_fit_7bit
#print axioms ProtoSeq.Isa.csr_addresses_pairwise_distinct
#print axioms ProtoSeq.Isa.encode_decode
#print axioms ProtoSeq.Isa.decode_encode
#print axioms ProtoSeq.Isa.encode_nop
#print axioms ProtoSeq.Isa.decode_zero
#print axioms ProtoSeq.Isa.relTargetNat_eq_bv

-- 2. Universal SBB-05 Fractional-N Baud Generator theorems
#print axioms ProtoSeq.Sbb05FracBaud.accAfter_eq_mod
#print axioms ProtoSeq.Sbb05FracBaud.totalStretches_eq_div
#print axioms ProtoSeq.Sbb05FracBaud.totalCycles_eq
#print axioms ProtoSeq.Sbb05FracBaud.zero_cumulative_drift
#print axioms ProtoSeq.Sbb05FracBaud.period_jitter_le_one
#print axioms ProtoSeq.Sbb05FracBaud.exact_256_period_sum
#print axioms ProtoSeq.Sbb05FracBaud.fromStart_phase_error_lt_two_cycles
#print axioms ProtoSeq.Sbb05FracBaud.uart_115200_60mhz_lt_10ppm
#print axioms ProtoSeq.Sbb05FracBaud.uart_115200_48mhz_lt_10ppm
#print axioms ProtoSeq.Sbb05FracBaud.exact_zero_ppm_profiles

-- 3. Universal arbitrary-length SBB-02 Line Coder & Bit-Stuffer theorems
#print axioms ProtoSeq.Sbb02Codecs.nrzi_roundtrip
#print axioms ProtoSeq.Sbb02Codecs.manch_roundtrip
#print axioms ProtoSeq.Sbb02Codecs.manch_midbit_transition
#print axioms ProtoSeq.Sbb02Codecs.manch_dc_balanced
#print axioms ProtoSeq.Sbb02Codecs.usb_destuff_stuff
#print axioms ProtoSeq.Sbb02Codecs.usb_stuff_no_violation
#print axioms ProtoSeq.Sbb02Codecs.usb_stuff_length_bound
#print axioms ProtoSeq.Sbb02Codecs.usb_phy_chain_roundtrip
#print axioms ProtoSeq.Sbb02Codecs.usb_6ones_expansion_bound
#print axioms ProtoSeq.Sbb02Codecs.hdlc_5ones_expansion_bound
#print axioms ProtoSeq.Sbb02Codecs.can_destuff_stuff
#print axioms ProtoSeq.Sbb02Codecs.can_stuff_no_violation
#print axioms ProtoSeq.Sbb02Codecs.can_stuff_length_bound
#print axioms ProtoSeq.Sbb02Codecs.can_2_0b_expansion_bound
#print axioms ProtoSeq.Sbb02Codecs.rx_decode_shannon_equiv

-- 4. SBB-03 Hardware Sequencer Semantics & Certifier Soundness
#print axioms ProtoSeq.Sbb03Cert.pcGen_shannon_equiv
#print axioms ProtoSeq.Sbb03Cert.loop_engine_exact_iterations
#print axioms ProtoSeq.Sbb03Cert.decodeCtrl_matches_isa
#print axioms ProtoSeq.Sbb03Cert.stepSeq_mem_cfgSuccs
#print axioms ProtoSeq.Sbb03Cert.verifySafety_sound
#print axioms ProtoSeq.Sbb03Cert.verifySafety_noTrap_sound
#print axioms ProtoSeq.Sbb03Cert.verifyWcet_sound

-- 5. Pure-Kernel Certification of All 62/62 Committed .hex Binaries
#print axioms ProtoSeq.VerifyCorpus.corpus_count_eq_62
#print axioms ProtoSeq.VerifyCorpus.trap_vec_protocols_exact
#print axioms ProtoSeq.VerifyCorpus.trap_free_count_eq_60
#print axioms ProtoSeq.VerifyCorpus.all_62_entries_certified
#print axioms ProtoSeq.VerifyCorpus.all_62_programs_safe_forever
#print axioms ProtoSeq.VerifyCorpus.all_60_programs_trap_free_forever
#print axioms ProtoSeq.VerifyCorpus.all_62_programs_no_late_paced_edge
#print axioms ProtoSeq.VerifyCorpus.reject_branch_in_delay_slot
#print axioms ProtoSeq.VerifyCorpus.reject_oob_branch_target
#print axioms ProtoSeq.VerifyCorpus.reject_branch_abs_wrong_imm_dest
#print axioms ProtoSeq.VerifyCorpus.reject_late_paced_edge

-- 6. Axilicon-Style Yosys RTL -> Lean 4 Refinement Proofs (Frozen Gate G1 Verilog)
#print axioms ProtoSeq.RtlRefinement.yosys_sext6_to_8_exact
#print axioms ProtoSeq.RtlRefinement.sbb05_frac_baud_rtl_refines_spec
#print axioms ProtoSeq.RtlRefinement.sbb05_frac_baud_rtl_zero_drift
#print axioms ProtoSeq.RtlRefinement.sbb03_loop_engine_rtl_refines_spec
#print axioms ProtoSeq.RtlRefinement.sbb03_pc_gen_rtl_reset_exact
#print axioms ProtoSeq.RtlRefinement.sbb03_pc_gen_rtl_refines_spec
#print axioms ProtoSeq.RtlRefinement.all_62_programs_yosys_rtl_refined

-- 7. Axilicon-Style Non-Deterministic CDC / Metastability Synchronizer Proofs
#print axioms ProtoSeq.CdcSync.sync2_quiescent_exact
#print axioms ProtoSeq.CdcSync.sync2_step_bounded_settling
#print axioms ProtoSeq.CdcSync.sync2_drain_margin_4_sufficient
