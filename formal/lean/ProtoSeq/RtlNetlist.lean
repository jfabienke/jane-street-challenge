import ProtoSeq.YosysCell

/-!
# Auto-Generated Yosys RTLIL Netlist Models in Lean 4 (DO NOT EDIT BY HAND)

Generated directly from the frozen Gate `G1` (`18493a2`) SystemVerilog RTL by
`scripts/yosys_to_lean.py` using Yosys (`prep -top <mod>; opt_clean; write_json`).

Every Yosys primitive cell is lowered using one fixed rule in `ProtoSeq.YosysCell`;
unrecognized cells are rejected, and undefined (`x`/`z`) bits become free inputs.
-/

namespace ProtoSeq.RtlNetlist

open ProtoSeq.YosysCell

-- ============================================================================
-- Module: `sbb05_frac_baud` (from `rtl/sbb05_time/sbb05_frac_baud.sv`, SHA-256 `05c03afaf8bbbc67...`)
-- Yosys cells: 9 total (8 comb + 1 seq, 0 free X bits)
-- ============================================================================

structure Sbb05FracBaudInput where
  rst_n : BitVec 1
  core_paused : BitVec 1
  clear_acc : BitVec 1
  timer_zero : BitVec 1
  frac_step : BitVec 8
  deriving DecidableEq, Repr

structure Sbb05FracBaudState where
  phase_acc : BitVec 8
  deriving DecidableEq, Repr

structure Sbb05FracBaudOutput where
  carry_stretch : BitVec 1
  phase_acc : BitVec 8
  deriving DecidableEq, Repr

def sbb05_frac_baud_eval (st : Sbb05FracBaudState) (inp : Sbb05FracBaudInput) : Sbb05FracBaudState × Sbb05FracBaudOutput :=
  let c_4 : BitVec 9 := yAdd st.phase_acc inp.frac_step false false 9
  let c_7 : BitVec 1 := yReduceBool inp.frac_step
  let c_5 : BitVec 1 := yLogicAnd c_7 (ySlice c_4 8 1)
  let c_6 : BitVec 1 := yLogicAnd inp.timer_zero c_7
  let c_3 : BitVec 8 := yMux st.phase_acc (ySlice c_4 0 8) c_6
  let c_0 : BitVec 8 := yMux c_3 0#8 inp.clear_acc
  let c_1 : BitVec 8 := yMux c_0 st.phase_acc inp.core_paused
  let c_2 : BitVec 8 := yMux 0#8 c_1 inp.rst_n
  let nextSt : Sbb05FracBaudState := {
    phase_acc := yDff c_2
  }
  let out : Sbb05FracBaudOutput := {
    carry_stretch := c_5
    phase_acc := st.phase_acc
  }
  (nextSt, out)

@[inline] def sbb05_frac_baud_step (st : Sbb05FracBaudState) (inp : Sbb05FracBaudInput) : Sbb05FracBaudState :=
  (sbb05_frac_baud_eval st inp).1

@[inline] def sbb05_frac_baud_out (st : Sbb05FracBaudState) (inp : Sbb05FracBaudInput) : Sbb05FracBaudOutput :=
  (sbb05_frac_baud_eval st inp).2

-- ============================================================================
-- Module: `sbb03_loop_engine` (from `rtl/sbb03_seq/sbb03_loop_engine.sv`, SHA-256 `e102d8098e803f3e...`)
-- Yosys cells: 15 total (14 comb + 1 seq, 0 free X bits)
-- ============================================================================

structure Sbb03LoopEngineInput where
  rst_n : BitVec 1
  core_run : BitVec 1
  single_step : BitVec 1
  loop_ctrl : BitVec 2
  imm_val : BitVec 8
  rx_field_val : BitVec 8
  deriving DecidableEq, Repr

structure Sbb03LoopEngineState where
  loop_cnt : BitVec 8
  deriving DecidableEq, Repr

structure Sbb03LoopEngineOutput where
  loop_cnt : BitVec 8
  loop_branch_req : BitVec 1
  deriving DecidableEq, Repr

def sbb03_loop_engine_eval (st : Sbb03LoopEngineState) (inp : Sbb03LoopEngineInput) : Sbb03LoopEngineState × Sbb03LoopEngineOutput :=
  let c_4 : BitVec 1 := yEq inp.loop_ctrl 1#1 false false
  let c_5 : BitVec 1 := yEq inp.loop_ctrl 3#2 false false
  let c_6 : BitVec 1 := yEq inp.loop_ctrl 2#2 false false
  let c_7 : BitVec 8 := yAnd inp.rx_field_val inp.imm_val false false 8
  let c_8 : BitVec 1 := yReduceBool inp.imm_val
  let c_10 : BitVec 1 := yLogicOr inp.core_run inp.single_step
  let c_12 : BitVec 1 := yReduceBool st.loop_cnt
  let c_13 : BitVec 8 := ySub st.loop_cnt 1#1 false false 8
  let c_9 : BitVec 8 := yMux inp.rx_field_val c_7 c_8
  let c_11 : BitVec 1 := yLogicAnd c_6 c_12
  let c_0 : BitVec 8 := yMux st.loop_cnt c_13 c_11
  let c_1 : BitVec 8 := yMux c_0 c_9 c_5
  let c_2 : BitVec 8 := yMux c_1 inp.imm_val c_4
  let c_3 : BitVec 8 := yMux st.loop_cnt c_2 c_10
  let nextSt : Sbb03LoopEngineState := {
    loop_cnt := yAdff inp.rst_n false 0#8 c_3
  }
  let out : Sbb03LoopEngineOutput := {
    loop_cnt := st.loop_cnt
    loop_branch_req := c_11
  }
  (nextSt, out)

@[inline] def sbb03_loop_engine_step (st : Sbb03LoopEngineState) (inp : Sbb03LoopEngineInput) : Sbb03LoopEngineState :=
  (sbb03_loop_engine_eval st inp).1

@[inline] def sbb03_loop_engine_out (st : Sbb03LoopEngineState) (inp : Sbb03LoopEngineInput) : Sbb03LoopEngineOutput :=
  (sbb03_loop_engine_eval st inp).2

-- ============================================================================
-- Module: `sbb03_pc_gen` (from `rtl/sbb03_seq/sbb03_pc_gen.sv`, SHA-256 `2775a49b0ebec8d8...`)
-- Yosys cells: 79 total (71 comb + 8 seq, 0 free X bits)
-- ============================================================================

structure Sbb03PcGenInput where
  rst_n : BitVec 1
  core_run : BitVec 1
  single_step : BitVec 1
  stall : BitVec 1
  next_addr_sel : BitVec 3
  cond_met : BitVec 1
  branch_target : BitVec 6
  imm_val : BitVec 8
  csr_trap_vector : BitVec 8
  loop_branch_req : BitVec 1
  external_trap_req : BitVec 1
  trap_mask : BitVec 1
  deriving DecidableEq, Repr

structure Sbb03PcGenState where
  branch_taken_prev : BitVec 1
  core_run_d : BitVec 1
  exec_pc : BitVec 8
  ext_trap_d : BitVec 1
  illegal_insn_trap : BitVec 1
  pc_reg : BitVec 8
  trap_bubble : BitVec 1
  trap_triggered : BitVec 1
  deriving DecidableEq, Repr

structure Sbb03PcGenOutput where
  pc : BitVec 8
  exec_pc : BitVec 8
  illegal_insn_trap : BitVec 1
  branch_taken_prev : BitVec 1
  trap_triggered : BitVec 1
  bubble : BitVec 1
  deriving DecidableEq, Repr

def sbb03_pc_gen_eval (st : Sbb03PcGenState) (inp : Sbb03PcGenInput) : Sbb03PcGenState × Sbb03PcGenOutput :=
  let c_10 : BitVec 8 := yMux st.pc_reg st.exec_pc inp.stall
  let c_15 : BitVec 1 := yEq inp.next_addr_sel 4#3 false false
  let c_16 : BitVec 1 := yEq inp.next_addr_sel 3#2 false false
  let c_17 : BitVec 1 := yEq inp.next_addr_sel 2#2 false false
  let c_18 : BitVec 1 := yEq inp.next_addr_sel 1#1 false false
  let c_37 : BitVec 1 := yReduceBool inp.next_addr_sel
  let c_38 : BitVec 1 := yNe inp.next_addr_sel 5#3 false false
  let c_50 : BitVec 1 := yLogicNot inp.core_run
  let c_51 : BitVec 1 := yLogicNot inp.single_step
  let c_53 : BitVec 1 := yLogicNot st.core_run_d
  let c_57 : BitVec 8 := yAdd st.exec_pc ((yBit inp.branch_target 5) ++ (yBit inp.branch_target 5) ++ inp.branch_target) false false 8
  let c_58 : BitVec 8 := yAdd st.pc_reg 1#1 false false 8
  let c_59 : BitVec 8 := yAdd inp.csr_trap_vector 1#1 false false 8
  let c_69 : BitVec 1 := yLogicNot st.ext_trap_d
  let c_70 : BitVec 1 := yLogicNot inp.trap_mask
  let c_46 : BitVec 1 := yLogicOr st.branch_taken_prev c_15
  let c_64 : BitVec 1 := yLogicAnd c_15 inp.cond_met
  let c_0 : BitVec 1 := yReduceOr (c_18 ++ c_16)
  let c_36 : BitVec 1 := yLogicAnd c_37 c_38
  let c_49 : BitVec 1 := yLogicAnd c_50 c_51
  let c_52 : BitVec 1 := yLogicAnd inp.core_run c_53
  let c_41 : BitVec 8 := yMux c_57 inp.csr_trap_vector st.branch_taken_prev
  let c_67 : BitVec 1 := yLogicAnd inp.external_trap_req c_69
  let c_14 : BitVec 8 := @yPmux 8 3 c_58 (inp.csr_trap_vector ++ c_57 ++ inp.imm_val) (c_15 ++ c_0 ++ c_17)
  let c_44 : BitVec 1 := yLogicOr inp.loop_branch_req c_36
  let c_60 : BitVec 1 := yLogicAnd c_36 inp.cond_met
  let c_28 : BitVec 1 := yMux inp.external_trap_req st.ext_trap_d c_52
  let c_54 : BitVec 1 := yLogicOr c_52 st.trap_bubble
  let c_68 : BitVec 1 := yLogicAnd c_67 c_70
  let c_19 : BitVec 8 := yMux c_14 c_57 inp.loop_branch_req
  let c_62 : BitVec 1 := yLogicOr inp.loop_branch_req c_60
  let c_29 : BitVec 1 := yMux inp.external_trap_req c_28 c_54
  let c_43 : BitVec 1 := yLogicNot c_54
  let c_55 : BitVec 1 := yLogicOr c_49 c_54
  let c_11 : BitVec 8 := yMux c_10 inp.csr_trap_vector c_68
  let c_20 : BitVec 1 := yMux 0#1 1#1 c_68
  let c_47 : BitVec 8 := yMux c_19 inp.csr_trap_vector c_46
  let c_30 : BitVec 1 := yMux c_29 st.ext_trap_d c_49
  let c_39 : BitVec 1 := yLogicAnd c_43 inp.loop_branch_req
  let c_42 : BitVec 1 := yLogicAnd c_43 c_44
  let c_61 : BitVec 1 := yLogicAnd c_43 c_62
  let c_56 : BitVec 8 := yMux st.pc_reg st.exec_pc c_55
  let c_12 : BitVec 8 := yMux c_11 st.exec_pc c_54
  let c_21 : BitVec 1 := yMux c_20 0#1 c_54
  let c_40 : BitVec 8 := yMux c_58 c_41 c_39
  let c_45 : BitVec 8 := yMux c_58 c_47 c_42
  let c_63 : BitVec 1 := yLogicAnd st.branch_taken_prev c_61
  let c_13 : BitVec 8 := yMux c_12 st.exec_pc c_49
  let c_22 : BitVec 1 := yMux c_21 0#1 c_49
  let c_48 : BitVec 8 := yMux c_40 c_45 inp.cond_met
  let c_66 : BitVec 1 := yLogicOr c_63 c_64
  let c_31 : BitVec 8 := yMux c_48 st.pc_reg inp.stall
  let c_65 : BitVec 1 := yLogicAnd c_43 c_66
  let c_32 : BitVec 8 := yMux c_31 c_59 c_68
  let c_5 : BitVec 1 := yMux 0#1 c_63 c_65
  let c_23 : BitVec 1 := yMux 0#1 1#1 c_65
  let c_35 : BitVec 1 := yMux c_61 0#1 c_65
  let c_33 : BitVec 8 := yMux c_32 st.pc_reg c_54
  let c_6 : BitVec 1 := yMux c_5 st.illegal_insn_trap inp.stall
  let c_24 : BitVec 1 := yMux c_23 0#1 inp.stall
  let c_1 : BitVec 1 := yMux c_35 st.branch_taken_prev inp.stall
  let c_34 : BitVec 8 := yMux c_33 st.pc_reg c_49
  let c_7 : BitVec 1 := yMux c_6 0#1 c_68
  let c_25 : BitVec 1 := yMux c_24 1#1 c_68
  let c_2 : BitVec 1 := yMux c_1 0#1 c_68
  let c_8 : BitVec 1 := yMux c_7 st.illegal_insn_trap c_54
  let c_26 : BitVec 1 := yMux c_25 0#1 c_54
  let c_3 : BitVec 1 := yMux c_2 st.branch_taken_prev c_54
  let c_9 : BitVec 1 := yMux c_8 st.illegal_insn_trap c_49
  let c_27 : BitVec 1 := yMux c_26 0#1 c_49
  let c_4 : BitVec 1 := yMux c_3 st.branch_taken_prev c_49
  let nextSt : Sbb03PcGenState := {
    branch_taken_prev := yAdff inp.rst_n false 0#1 c_4
    core_run_d := yAdff inp.rst_n false 0#1 inp.core_run
    exec_pc := yAdff inp.rst_n false 0#8 c_13
    ext_trap_d := yAdff inp.rst_n false 0#1 c_30
    illegal_insn_trap := yAdff inp.rst_n false 0#1 c_9
    pc_reg := yAdff inp.rst_n false 1#8 c_34
    trap_bubble := yAdff inp.rst_n false 0#1 c_22
    trap_triggered := yAdff inp.rst_n false 0#1 c_27
  }
  let out : Sbb03PcGenOutput := {
    pc := c_56
    exec_pc := st.exec_pc
    illegal_insn_trap := st.illegal_insn_trap
    branch_taken_prev := st.branch_taken_prev
    trap_triggered := st.trap_triggered
    bubble := c_54
  }
  (nextSt, out)

@[inline] def sbb03_pc_gen_step (st : Sbb03PcGenState) (inp : Sbb03PcGenInput) : Sbb03PcGenState :=
  (sbb03_pc_gen_eval st inp).1

@[inline] def sbb03_pc_gen_out (st : Sbb03PcGenState) (inp : Sbb03PcGenInput) : Sbb03PcGenOutput :=
  (sbb03_pc_gen_eval st inp).2
end ProtoSeq.RtlNetlist
