import ProtoSeq.Sbb03Cert
import ProtoSeq.HexCorpus

/-!
# Pure-Kernel Certification of All 62 Committed ProtoSeq `.hex` Microcode Binaries

Verifies **every single committed 64-bit VLIW `.hex` binary** in
`compiler/proto-asm/examples/` (`62 / 62` protocols) strictly inside Lean 4's kernel
via `decide` (**ZERO `sorry`, ZERO `native_decide`, ZERO custom axioms**).

Combines the kernel-checked `checkEntryCert` boolean proofs with the machine-checked
soundness theorems `verifySafety_sound`, `verifySafety_noTrap_sound`, and
`verifyWcet_sound` from `ProtoSeq.Sbb03Cert` to export unconditional operational
theorems over the real `SBB-03` hardware transition function `stepSeq`.
-/

namespace ProtoSeq.VerifyCorpus

open ProtoSeq.Sbb03Cert
open ProtoSeq.HexCorpus

-- `allBelow (2 * n)` recurses up to 508 steps on 254-word binaries (`can.hex`, `usb_ls_host.hex`).
set_option maxRecDepth 4096

def entryCertified (e : CorpusEntry) : Bool :=
  checkEntryCert e.words e.budget e.tightWcet e.usesTrapVec
    e.witness.reachBits
    e.witness.fwd0Bits e.witness.rem0Pairs
    e.witness.fwd1Bits e.witness.rem1Pairs

theorem corpus_count_eq_62 : allPrograms.length = 62 := by decide

theorem trap_vec_protocols_exact :
    (allPrograms.filter (·.usesTrapVec) |>.map (·.name)) =
      ["onewire_master", "smbus_pec"] := by decide

theorem trap_free_count_eq_60 :
    (allPrograms.filter (fun e => !e.usesTrapVec)).length = 60 := by decide

-- Individual per-binary pure-kernel (`decide`) certificates so any failure pinpoints
-- the exact protocol and proofs elaborate independently in parallel.
theorem cert_can_2_0b          : entryCertified prog_can_2_0b          = true := by decide
theorem cert_eth_10baset       : entryCertified prog_eth_10baset       = true := by decide
theorem cert_i2c_eeprom        : entryCertified prog_i2c_eeprom        = true := by decide
theorem cert_i2c_eeprom_looped : entryCertified prog_i2c_eeprom_looped = true := by decide
theorem cert_jtag              : entryCertified prog_jtag              = true := by decide
theorem cert_onewire_master    : entryCertified prog_onewire_master    = true := by decide
theorem cert_ps2               : entryCertified prog_ps2               = true := by decide
theorem cert_sent_frame        : entryCertified prog_sent_frame        = true := by decide
theorem cert_smbus_pec         : entryCertified prog_smbus_pec         = true := by decide
theorem cert_spi_flash         : entryCertified prog_spi_flash         = true := by decide
theorem cert_swd               : entryCertified prog_swd               = true := by decide
theorem cert_usb_fs            : entryCertified prog_usb_fs            = true := by decide
theorem cert_usb_ls            : entryCertified prog_usb_ls            = true := by decide
theorem cert_mdio              : entryCertified prog_mdio              = true := by decide
theorem cert_hdlc              : entryCertified prog_hdlc              = true := by decide
theorem cert_ws2812b           : entryCertified prog_ws2812b           = true := by decide
theorem cert_dshot600          : entryCertified prog_dshot600          = true := by decide
theorem cert_mdio_c45          : entryCertified prog_mdio_c45          = true := by decide
theorem cert_mil1553           : entryCertified prog_mil1553           = true := by decide
theorem cert_i2s_audio         : entryCertified prog_i2s_audio         = true := by decide
theorem cert_nec_ir            : entryCertified prog_nec_ir            = true := by decide
theorem cert_rc5_ir            : entryCertified prog_rc5_ir            = true := by decide
theorem cert_iso7816           : entryCertified prog_iso7816           = true := by decide
theorem cert_modbus_rtu        : entryCertified prog_modbus_rtu        = true := by decide
theorem cert_midi              : entryCertified prog_midi              = true := by decide
theorem cert_spi_target        : entryCertified prog_spi_target        = true := by decide
theorem cert_i2c_target        : entryCertified prog_i2c_target        = true := by decide
theorem cert_swd_rw            : entryCertified prog_swd_rw            = true := by decide
theorem cert_hdmi_cec          : entryCertified prog_hdmi_cec          = true := by decide
theorem cert_wiegand26         : entryCertified prog_wiegand26         = true := by decide
theorem cert_apa102            : entryCertified prog_apa102            = true := by decide
theorem cert_dht22             : entryCertified prog_dht22             = true := by decide
theorem cert_spdif_bmc         : entryCertified prog_spdif_bmc         = true := by decide
theorem cert_tdm_audio         : entryCertified prog_tdm_audio         = true := by decide
theorem cert_sda2506           : entryCertified prog_sda2506           = true := by decide
theorem cert_swim              : entryCertified prog_swim              = true := by decide
theorem cert_morse             : entryCertified prog_morse             = true := by decide
theorem cert_dsi               : entryCertified prog_dsi               = true := by decide
theorem cert_qi_wpc            : entryCertified prog_qi_wpc            = true := by decide
theorem cert_sdcard_spi        : entryCertified prog_sdcard_spi        = true := by decide
theorem cert_microwire         : entryCertified prog_microwire         = true := by decide
theorem cert_hft_tick_trigger  : entryCertified prog_hft_tick_trigger  = true := by decide
theorem cert_usb_ls_host       : entryCertified prog_usb_ls_host       = true := by decide
theorem cert_usb_fs_host       : entryCertified prog_usb_fs_host       = true := by decide
theorem cert_usb_pd            : entryCertified prog_usb_pd            = true := by decide
theorem cert_dali              : entryCertified prog_dali              = true := by decide
theorem cert_lin               : entryCertified prog_lin               = true := by decide
theorem cert_sdcard_sd         : entryCertified prog_sdcard_sd         = true := by decide
theorem cert_i3c               : entryCertified prog_i3c               = true := by decide
theorem cert_can_fd            : entryCertified prog_can_fd            = true := by decide
theorem cert_usb_ls_device     : entryCertified prog_usb_ls_device     = true := by decide
theorem cert_flexray           : entryCertified prog_flexray           = true := by decide
theorem cert_irda_sir          : entryCertified prog_irda_sir          = true := by decide
theorem cert_bus_probe         : entryCertified prog_bus_probe         = true := by decide
theorem cert_io_link           : entryCertified prog_io_link           = true := by decide
theorem cert_mbus              : entryCertified prog_mbus              = true := by decide
theorem cert_rc6_ir            : entryCertified prog_rc6_ir            = true := by decide
theorem cert_em4100            : entryCertified prog_em4100            = true := by decide
theorem cert_avr_pdi           : entryCertified prog_avr_pdi           = true := by decide
theorem cert_nes_snes          : entryCertified prog_nes_snes          = true := by decide
theorem cert_biss_c            : entryCertified prog_biss_c            = true := by decide
theorem cert_spacewire         : entryCertified prog_spacewire         = true := by decide

/-- Unified theorem: **all 62/62 committed `.hex` binaries** pass `entryCertified`. -/
theorem all_62_entries_certified :
    ∀ e ∈ allPrograms, entryCertified e = true := by
  intro e he
  simp only [allPrograms, List.mem_cons, List.not_mem_nil, or_false] at he
  rcases he with
    rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl |
    rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl |
    rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl |
    rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl |
    rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl |
    rfl | rfl | rfl | rfl | rfl | rfl | rfl
  · exact cert_can_2_0b
  · exact cert_eth_10baset
  · exact cert_i2c_eeprom
  · exact cert_i2c_eeprom_looped
  · exact cert_jtag
  · exact cert_onewire_master
  · exact cert_ps2
  · exact cert_sent_frame
  · exact cert_smbus_pec
  · exact cert_spi_flash
  · exact cert_swd
  · exact cert_usb_fs
  · exact cert_usb_ls
  · exact cert_mdio
  · exact cert_hdlc
  · exact cert_ws2812b
  · exact cert_dshot600
  · exact cert_mdio_c45
  · exact cert_mil1553
  · exact cert_i2s_audio
  · exact cert_nec_ir
  · exact cert_rc5_ir
  · exact cert_iso7816
  · exact cert_modbus_rtu
  · exact cert_midi
  · exact cert_spi_target
  · exact cert_i2c_target
  · exact cert_swd_rw
  · exact cert_hdmi_cec
  · exact cert_wiegand26
  · exact cert_apa102
  · exact cert_dht22
  · exact cert_spdif_bmc
  · exact cert_tdm_audio
  · exact cert_sda2506
  · exact cert_swim
  · exact cert_morse
  · exact cert_dsi
  · exact cert_qi_wpc
  · exact cert_sdcard_spi
  · exact cert_microwire
  · exact cert_hft_tick_trigger
  · exact cert_usb_ls_host
  · exact cert_usb_fs_host
  · exact cert_usb_pd
  · exact cert_dali
  · exact cert_lin
  · exact cert_sdcard_sd
  · exact cert_i3c
  · exact cert_can_fd
  · exact cert_usb_ls_device
  · exact cert_flexray
  · exact cert_irda_sir
  · exact cert_bus_probe
  · exact cert_io_link
  · exact cert_mbus
  · exact cert_rc6_ir
  · exact cert_em4100
  · exact cert_avr_pdi
  · exact cert_nes_snes
  · exact cert_biss_c
  · exact cert_spacewire

/-- **End-to-End Hardware Safety Theorem (`62/62` Committed `.hex` Binaries):**
    For every protocol in `HexCorpus.allPrograms`, every cycle count `k : ℕ`,
    and every external environment schedule `env : ℕ → StepEnv`:
    1. Every instruction word fits strictly in 64 bits (`< 2^64`).
    2. Program length fits strictly in the `256×64` IHP SRAM macro (`1 ≤ len ≤ 256`).
    3. `illegalInsnTrap = false` (no branch or `LOOP_DECR_BRANCH` ever executes in a delay slot).
    4. While not stopped on an explicit `NEXT_TRAP_VEC`, `execPc < e.words.length`. -/
theorem all_62_programs_safe_forever
    (e : CorpusEntry) (he : e ∈ allPrograms)
    (env : Nat → StepEnv) (k : Nat) :
    (∀ w ∈ e.words, w < 2 ^ 64) ∧
    (0 < e.words.length ∧ e.words.length ≤ 256) ∧
    (runSeq e.words env k).illegalInsnTrap = false ∧
    ((runSeq e.words env k).trapTriggered = false →
      (runSeq e.words env k).execPc < e.words.length) := by
  have hc := all_62_entries_certified e he
  simp only [entryCertified, checkEntryCert, Bool.and_eq_true, decide_eq_true_eq] at hc
  rcases hc with ⟨⟨⟨⟨⟨hfit, _⟩, hsafe⟩, _⟩, _⟩, _⟩
  have hfit' : ∀ w ∈ e.words, w < 2 ^ 64 := by
    intro w hw
    simp only [allWordsFit64, List.all_eq_true, decide_eq_true_eq] at hfit
    exact hfit w hw
  have hlen : 0 < e.words.length ∧ e.words.length ≤ 256 := by
    have hs := hsafe
    simp only [verifySafety, Bool.and_eq_true, decide_eq_true_eq] at hs
    exact hs.1.1
  have hinv := verifySafety_sound hsafe env k
  exact ⟨hfit', hlen, hinv.1, fun hnt => (hinv.2 hnt).1⟩

/-- **End-to-End Trap-Freedom Theorem (`60/62` Non-Trapping `.hex` Binaries):**
    Every protocol except `onewire_master` and `smbus_pec` (which intentionally assert
    `NEXT_TRAP_VEC` on bus-error conditions) is unconditionally free of software traps
    for all `k : ℕ`. -/
theorem all_60_programs_trap_free_forever
    (e : CorpusEntry) (he : e ∈ allPrograms) (hnotrap : e.usesTrapVec = false)
    (env : Nat → StepEnv) (k : Nat) :
    (runSeq e.words env k).trapTriggered = false := by
  have hc := all_62_entries_certified e he
  simp only [entryCertified, checkEntryCert, hnotrap, Bool.false_eq_true, ↓reduceIte,
             Bool.and_eq_true] at hc
  exact verifySafety_noTrap_sound hc.1.1.1.2 hc.1.1.2 env k

/-- **End-to-End "No Late Paced Edge" Theorem (`62/62` Committed `.hex` Binaries):**
    For every protocol in `HexCorpus.allPrograms`, both hardware timers (`tSel ∈ {0, 1}`),
    every reachable `pace_wait(tSel)` state `s0 = runSeq e.words env t0`, and every
    barrier-free active execution segment `s0 → ... → sm` of length `m` ending at the
    next `pace_wait(tSel)`, we have **`m ≤ e.tightWcet ≤ e.budget`** (slack `≥ 0`). -/
theorem all_62_programs_no_late_paced_edge
    (e : CorpusEntry) (he : e ∈ allPrograms) (tSel : Bool)
    (env : Nat → StepEnv) (t0 m : Nat)
    (hnt : (runSeq e.words env t0).trapTriggered = false)
    (hpw : isPaceWaitOn e.words tSel (runSeq e.words env t0).execPc = true)
    (hseg : BarrierFreeTail e.words tSel (runSeq e.words env t0) m) :
    m ≤ e.tightWcet ∧ e.tightWcet ≤ e.budget := by
  have hc := all_62_entries_certified e he
  simp only [entryCertified, checkEntryCert, Bool.and_eq_true, decide_eq_true_eq] at hc
  rcases hc with ⟨⟨⟨⟨⟨_, htb⟩, hsafe⟩, _⟩, hw0⟩, hw1⟩
  have hinv := verifySafety_sound hsafe env t0
  refine ⟨?_, htb⟩
  cases tSel
  · exact verifyWcet_sound hsafe hw0 hinv hnt hpw hseg
  · exact verifyWcet_sound hsafe hw1 hinv hnt hpw hseg

-- ============================================================================
-- Non-Vacuity / Negative-Witness Regression Theorems (pure kernel `decide`)
-- ============================================================================

-- Helper raw words:
--   branchAbs 0: next_sel=2 (bits 40:38), imm_dest=2 (bits 55:54), imm=0 (bits 63:56)
private def wBranchAbs0 : Nat := (2 <<< 54) ||| (2 <<< 38)
--   branchAbs with WRONG imm_dest=0 (sbb03_seq.sv:209 silently forces target to 0)
private def wBranchAbsBadImmDest : Nat := (1 <<< 56) ||| (2 <<< 38)
--   branchAbs to OOB target 5 in a 2-word ROM
private def wBranchAbsOob5 : Nat := (5 <<< 56) ||| (2 <<< 54) ||| (2 <<< 38)
--   pace_wait on Timer 0 (bit 13)
private def wPaceWait0 : Nat := 1 <<< 13

/-- Rejects a branch inside a 1-cycle delay slot (`[branch_abs 0, branch_abs 0]`). -/
theorem reject_branch_in_delay_slot :
    ∀ r : Nat, r < 16 → verifySafety [wBranchAbs0, wBranchAbs0] r = false := by decide

/-- Rejects an out-of-bounds branch target (`branch_abs 5` in a 2-word ROM). -/
theorem reject_oob_branch_target :
    ∀ r : Nat, r < 16 → verifySafety [wBranchAbsOob5, 0] r = false := by decide

/-- Rejects `NEXT_BRANCH_ABS` without `imm_dest = IMM_DEST_BRANCH_ABS (2)`. -/
theorem reject_branch_abs_wrong_imm_dest :
    ∀ r : Nat, r < 16 → verifySafety [wBranchAbsBadImmDest, 0] r = false := by decide

private def lateProg : List Nat := [wPaceWait0, 0, 0, wPaceWait0, wBranchAbs0, 0]
private def lateReach : Nat := 0x955  -- {0, 2, 4, 6, 8, 11}
private def lateFwd   : Nat := 0x914  -- {2, 4, 8, 11}
private def lateRem   : List (Nat × Nat) := [(2, 3), (4, 2), (8, 3), (11, 2)]

/-- Tightness & non-vacuity: `pace_wait(0) -> nop -> nop -> pace_wait(0)` (3 cycles)
    is **rejected for EVERY possible untrusted witness `(fwd, rem)`** at `budget = 2`,
    and accepted at the exact tight `budget = 3`. -/
theorem reject_late_paced_edge :
    (∀ fwd rem, verifyWcet lateProg lateReach false 2 fwd rem = false) ∧
    verifyWcet lateProg lateReach false 3 lateFwd lateRem = true := by
  refine ⟨fun fwd rem => ?_, by decide⟩
  cases h : verifyWcet lateProg lateReach false 2 fwd rem
  · rfl
  · exfalso
    have hsafe : verifySafety lateProg lateReach = true := by decide
    let e : StepEnv := { condOracle := false, timer0Zero := true, timer1Zero := false,
                         rxField := 0, trapVector := 0 }
    have hinv0 := verifySafety_sound hsafe (fun _ => e) 0
    have hseg : BarrierFreeTail lateProg false SeqState.init 3 := by
      refine BarrierFreeTail.step _ e 2 rfl (by decide) (by decide) (by decide) (by decide) (by decide) ?_
      refine BarrierFreeTail.step _ e 1 (by decide) (by decide) (by decide) (by decide) (by decide) (by decide) ?_
      exact BarrierFreeTail.hit _ e (by decide) (by decide) (by decide) (by decide) (by decide)
    have hle := verifyWcet_sound hsafe h hinv0 rfl (by decide) hseg
    omega

end ProtoSeq.VerifyCorpus
