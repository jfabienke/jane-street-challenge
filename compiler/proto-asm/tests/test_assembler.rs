// ============================================================================
// File: compiler/proto-asm/tests/test_assembler.rs
// Description: Comprehensive Integration Tests for SBB-08/09 Microcode Assembler
// ============================================================================

use proto_asm::{assemble, disassemble_word, disassemble_program, Word64, Emitter, EmitFormat, CondCode, TimerMode, ImmDest, NextAddrSel, LoopCtrl};

#[test]
fn test_uart_demo_golden_bit_equivalence() {
    let source = r#"
// UART 8N1 Transmit Program from scripts/demo_uart_hardware.py (SBB-06 load-then-pop)
poll_tx:
    branch_abs poll_tx if tx_fifo_empty
    nop
    shift_load, tx_pop, timer0 start periodic
wait_wire:
    branch_abs wait_wire if tx_frame_busy
    nop
    branch_abs poll_tx always
    nop
"#;

    let compiled = assemble(source).expect("Failed to assemble UART demo program");
    assert_eq!(compiled.len(), 7);

    // Golden values from demo_uart_hardware.py (SBB-06 semantics: load-then-pop):
    let expected_w0 = (0u64 << 56) | (2u64 << 54) | (2u64 << 38) | (6u64 << 34);                  // PC 0: Branch ABS 0 if COND_TX_FIFO_EMPTY
    let expected_w1 = 0u64;                                                                         // PC 1: NOP
    let expected_w2 = (1u64 << 46) | (1u64 << 17) | (1u64 << 14) | (1u64 << 12);                  // PC 2: shift_load | tx_pop | timer_start | periodic
    let expected_w3 = (3u64 << 56) | (2u64 << 54) | (2u64 << 38) | (14u64 << 34);                 // PC 3: Branch ABS 3 if COND_TX_FRAME_BUSY
    let expected_w4 = 0u64;                                                                         // PC 4: NOP
    let expected_w5 = (0u64 << 56) | (2u64 << 54) | (2u64 << 38) | (0u64 << 34);                  // PC 5: Branch ABS 0 if COND_ALWAYS
    let expected_w6 = 0u64;                                                                         // PC 6: NOP

    let expected = [
        (0, expected_w0),
        (1, expected_w1),
        (2, expected_w2),
        (3, expected_w3),
        (4, expected_w4),
        (5, expected_w5),
        (6, expected_w6),
    ];

    for (i, &(exp_pc, exp_val)) in expected.iter().enumerate() {
        let (actual_pc, actual_word) = compiled[i];
        let actual_val = actual_word.to_u64();
        assert_eq!(actual_pc, exp_pc, "PC mismatch at index {}", i);
        assert_eq!(
            actual_val, exp_val,
            "Bit mismatch at PC {}:\n  Actual:   0x{:016X}\n  Expected: 0x{:016X}\n  Disasm: {}",
            actual_pc, actual_val, exp_val, disassemble_word(actual_val)
        );
    }
}

#[test]
fn test_delay_slot_safety_violation_rejection() {
    // SBB-03 and SBB-08 strictly forbid a branch inside a delay slot.
    let bad_source = r#"
loop:
    branch_abs loop always
    branch_abs loop always // Branch inside delay slot!
"#;

    let res = assemble(bad_source);
    assert!(res.is_err(), "Assembler must reject branch in delay slot!");
    let err_msg = res.unwrap_err();
    assert!(
        err_msg.contains("branch delay slot"),
        "Error message should mention delay slot violation: {}",
        err_msg
    );
}

#[test]
fn test_relative_branch_calculation() {
    let source = r#"
.org 10
target:
    nop
    branch_rel target always
    nop
"#;

    let compiled = assemble(source).expect("Failed to assemble relative branch");
    assert_eq!(compiled.len(), 3);
    let (pc11, word11) = compiled[1];
    assert_eq!(pc11, 11);
    // Offset from PC 11 to target (PC 10) is -1
    assert_eq!(word11.branch_target, -1);
}

#[test]
fn test_sbb_subsystems_encoding() {
    let source = r#"
    // Test CSR write convenience macro
    csr_write 0x10, 0x01
    // Test FIFO pops and pushes
    tx_pop, rx_push, rx_src pin
    // Test Pin controls
    pin_out 0x5, pin_oe 0x3
    // Test Timer and pacing
    timer1 start oneshot, pace_wait timer1
    // Test Barrel shift and CRC
    shift right 8, crc_en
"#;

    let compiled = assemble(source).expect("Failed to assemble multi-subsystem bundles");
    assert_eq!(compiled.len(), 5);

    // Line 1: csr_write 0x10, 0x01
    let w0 = compiled[0].1;
    assert!(w0.csr_strobe);
    assert_eq!(w0.csr_addr, 0x10);
    assert_eq!(w0.imm, 0x01);

    // Line 2: tx_pop, rx_push, rx_src pin
    let w1 = compiled[1].1;
    assert!(w1.tx_fifo_pop);
    assert!(w1.rx_fifo_push);
    assert!(w1.rx_src_sel);

    // Line 3: pin_out 0x5, pin_oe 0x3
    let w2 = compiled[2].1;
    assert_eq!(w2.pin_out, 0x5);
    assert_eq!(w2.pin_oe, 0x3);

    // Line 4: timer1 start oneshot, pace_wait timer1
    let w3 = compiled[3].1;
    assert!(w3.timer_start);
    assert_eq!(w3.timer_sel, 1);
    assert!(w3.pace_wait);

    // Line 5: shift right 8, crc_en
    let w4 = compiled[4].1;
    assert!(!w4.shift_dir);
    assert!(w4.shift_en);
    assert_eq!(w4.shift_amt, 8);
    assert!(w4.crc_en);
}

#[test]
fn test_bundle_conflict_detection() {
    // 1. branch_abs with csr_write (conflict on IMM / IMM_DEST)
    let bad1 = "branch_abs 0, csr_write 0x10, 0x01\n";
    assert!(assemble(bad1).is_err(), "Must reject branch_abs + csr_write in bundle");

    // 2. branch_abs with imm (conflict on IMM / IMM_DEST)
    let bad2 = "branch_abs 0, imm 5 -> loop_count\n";
    assert!(assemble(bad2).is_err(), "Must reject branch_abs + imm in bundle");

    // 3. branch_abs with branch_rel (conflict on NEXT_ADDR_SEL)
    let bad3 = "branch_abs 0, branch_rel +2\n";
    assert!(assemble(bad3).is_err(), "Must reject branch_abs + branch_rel in bundle");

    // 4. timer0 start with pace_wait timer1 (conflicting TIMER_SEL bitfield)
    let bad4 = "timer0 start periodic, pace_wait timer1\n";
    let err4 = assemble(bad4).unwrap_err();
    assert!(err4.contains("TIMER_SEL"), "Expected TIMER_SEL conflict: {}", err4);

    // 5. loop_decr with branch_rel (both drive branch_target offset)
    let bad5 = "loop_decr +2, branch_rel +2\n";
    let err5 = assemble(bad5).unwrap_err();
    assert!(err5.contains("branch_target"), "Expected branch_target conflict: {}", err5);

    // 6. shift left with shift right (conflicting shifter directions)
    let bad6 = "shift left 4, shift right 2\n";
    let err6 = assemble(bad6).unwrap_err();
    assert!(err6.contains("shift"), "Expected shift conflict: {}", err6);

    // 7. multiple pin_out
    let bad7 = "pin_out 1, pin_out 2\n";
    assert!(assemble(bad7).is_err(), "Must reject duplicate pin_out");

    // 8. multiple pin_oe
    let bad8 = "pin_oe 1, pin_oe 2\n";
    assert!(assemble(bad8).is_err(), "Must reject duplicate pin_oe");

    // 9. .raw bundled with other ops
    let bad9 = ".raw 0x1234, nop\n";
    assert!(assemble(bad9).is_err(), "Must reject .raw bundled with other ops");
}

#[test]
fn test_operand_bounds_checking() {
    // 1. branch_abs target out of range (0..255)
    assert!(assemble("branch_abs 256\n").is_err());
    assert!(assemble("branch_abs -1\n").is_err());

    // 2. csr_write address out of range (0..127)
    assert!(assemble("csr_write 0x80, 0\n").is_err());

    // 3. csr_write data out of range
    assert!(assemble("csr_write 0x10, 256\n").is_err());

    // 4. csr_addr out of range (0..127)
    assert!(assemble("csr_addr 0x80\n").is_err());

    // 5. .org out of range (0..255)
    assert!(assemble(".org 256\nnop\n").is_err());
    assert!(assemble(".org -1\nnop\n").is_err());

    // 6. imm out of range (-128..255)
    assert!(assemble("imm 256 -> loop_count\n").is_err());
    assert!(assemble("imm -129 -> loop_count\n").is_err());

    // 7. pin_out and pin_oe out of 4-bit range (0..15)
    assert!(assemble("pin_out 16\n").is_err());
    assert!(assemble("pin_oe 16\n").is_err());

    // 8. shift amount out of 5-bit range (0..31)
    assert!(assemble("shift right 32\n").is_err());
    assert!(assemble("shift left 32\n").is_err());

    // 9. loop_load count out of range
    assert!(assemble("loop_load 256\n").is_err());
    assert!(assemble("loop_load -1\n").is_err());
}

#[test]
fn test_overlapping_pc_rejection() {
    let source = r#"
.org 5
nop
.org 5
nop
"#;
    let res = assemble(source);
    assert!(res.is_err(), "Must reject overlapping PC definition");
    let err = res.unwrap_err();
    assert!(err.contains("Overlapping PC"), "Error message should mention Overlapping PC: {}", err);
}

#[test]
fn test_org_padding_in_emission() {
    let source = r#"
.org 3
shift_load
"#;
    let compiled = assemble(source).unwrap();
    assert_eq!(compiled.len(), 1);
    assert_eq!(compiled[0].0, 3);

    // Hex format should have 4 lines (PCs 0, 1, 2 padded with NOP, PC 3 with shift_load)
    let hex_bytes = Emitter::emit(&compiled, EmitFormat::Hex).unwrap();
    let hex_str = String::from_utf8(hex_bytes).unwrap();
    let lines: Vec<&str> = hex_str.lines().collect();
    assert_eq!(lines.len(), 4, "Hex output should have 4 lines (PCs 0..3)");
    assert_eq!(lines[0], "0000000000000000", "PC 0 must be NOP");
    assert_eq!(lines[1], "0000000000000000", "PC 1 must be NOP");
    assert_eq!(lines[2], "0000000000000000", "PC 2 must be NOP");
    assert_ne!(lines[3], "0000000000000000", "PC 3 is shift_load");

    // Binary format should have 4 * 8 = 32 bytes
    let bin_bytes = Emitter::emit(&compiled, EmitFormat::Binary).unwrap();
    assert_eq!(bin_bytes.len(), 32);
    assert_eq!(&bin_bytes[0..24], &[0u8; 24], "First 24 bytes must be zero (NOPs)");

    // Rust format should define array of size 4
    let rust_code = String::from_utf8(Emitter::emit(&compiled, EmitFormat::Rust).unwrap()).unwrap();
    assert!(rust_code.contains("pub const UCODE_ROM: [u64; 4]"));
}

#[test]
fn test_raw_u64_bit63() {
    let source = r#"
.raw 0x8000000000000000
.raw 0xFFFFFFFFFFFFFFFF
"#;
    let compiled = assemble(source).expect("Failed to assemble full 64-bit literals");
    assert_eq!(compiled.len(), 2);
    assert_eq!(compiled[0].1.to_u64(), 0x8000_0000_0000_0000);
    assert_eq!(compiled[1].1.to_u64(), 0xFFFF_FFFF_FFFF_FFFF);
}

#[test]
fn test_disassembler_assembler_round_trip() {
    // Construct diverse set of valid 64-bit microcode words covering all subsystems
    let test_words: Vec<u64> = vec![
        0u64, // NOP
        // Absolute branches
        Word64 { next_addr_sel: NextAddrSel::BranchAbs, cond_code: CondCode::Always, imm: 42, imm_dest: ImmDest::BranchAbs, ..Word64::NOP }.to_u64(),
        Word64 { next_addr_sel: NextAddrSel::BranchAbs, cond_code: CondCode::TxFifoEmpty, imm: 0, imm_dest: ImmDest::BranchAbs, ..Word64::NOP }.to_u64(),
        Word64 { next_addr_sel: NextAddrSel::BranchAbs, cond_code: CondCode::RxFrameDone, imm: 255, imm_dest: ImmDest::BranchAbs, ..Word64::NOP }.to_u64(),
        // Relative branches
        Word64 { next_addr_sel: NextAddrSel::BranchRel, cond_code: CondCode::Always, branch_target: 5, ..Word64::NOP }.to_u64(),
        Word64 { next_addr_sel: NextAddrSel::BranchRel, cond_code: CondCode::Timer0Zero, branch_target: -10, ..Word64::NOP }.to_u64(),
        Word64 { next_addr_sel: NextAddrSel::BranchRel, cond_code: CondCode::GlitchTrig, branch_target: 0, ..Word64::NOP }.to_u64(),
        // Loops and traps
        Word64 { loop_ctrl: LoopCtrl::Load, imm: 100, imm_dest: ImmDest::LoopCount, ..Word64::NOP }.to_u64(),
        Word64 { loop_ctrl: LoopCtrl::DecrBranch, branch_target: -3, ..Word64::NOP }.to_u64(),
        Word64 { loop_ctrl: LoopCtrl::LoadRx, ..Word64::NOP }.to_u64(),
        Word64 { loop_ctrl: LoopCtrl::LoadRx, imm: 0x0F, imm_dest: ImmDest::LoopCount, ..Word64::NOP }.to_u64(),
        Word64 { next_addr_sel: NextAddrSel::LoopRet, ..Word64::NOP }.to_u64(),
        Word64 { next_addr_sel: NextAddrSel::WaitCond, cond_code: CondCode::PinHigh, ..Word64::NOP }.to_u64(),
        Word64 { next_addr_sel: NextAddrSel::TrapVec, ..Word64::NOP }.to_u64(),
        // Shifter & CRC
        Word64 { shift_load: true, ..Word64::NOP }.to_u64(),
        Word64 { shift_en: true, shift_dir: false, shift_amt: 0, ..Word64::NOP }.to_u64(),
        Word64 { shift_en: true, shift_dir: false, shift_amt: 8, ..Word64::NOP }.to_u64(),
        Word64 { shift_en: true, shift_dir: true, shift_amt: 15, ..Word64::NOP }.to_u64(),
        Word64 { crc_en: true, crc_reset: true, ..Word64::NOP }.to_u64(),
        // Line coding
        Word64 { line_mod_en: true, stuff_en: true, stuff_err_clr: true, ..Word64::NOP }.to_u64(),
        // Pins
        Word64 { pin_out: 0x5, pin_oe: 0x3, ..Word64::NOP }.to_u64(),
        Word64 { pin_out: 0xF, pin_oe: 0xF, ..Word64::NOP }.to_u64(),
        // Timers
        Word64 { timer_start: true, timer_sel: 0, timer_mode: TimerMode::Periodic, ..Word64::NOP }.to_u64(),
        Word64 { timer_start: true, timer_sel: 1, timer_mode: TimerMode::OneShot, ..Word64::NOP }.to_u64(),
        Word64 { timer_start: true, timer_sel: 0, timer_mode: TimerMode::Halt, ..Word64::NOP }.to_u64(),
        Word64 { timer_start: true, timer_sel: 1, timer_mode: TimerMode::Reserved, ..Word64::NOP }.to_u64(),
        Word64 { pace_wait: true, timer_sel: 0, ..Word64::NOP }.to_u64(),
        Word64 { pace_wait: true, timer_sel: 1, ..Word64::NOP }.to_u64(),
        // FIFOs
        Word64 { tx_fifo_pop: true, ..Word64::NOP }.to_u64(),
        Word64 { rx_fifo_push: true, rx_src_sel: true, ..Word64::NOP }.to_u64(),
        Word64 { tx_fifo_pop: true, rx_fifo_push: true, ..Word64::NOP }.to_u64(),
        // Host / CSR
        Word64 { csr_strobe: true, csr_addr: 0x15, imm: 0xAA, imm_dest: ImmDest::CsrData, ..Word64::NOP }.to_u64(),
        Word64 { csr_strobe: true, csr_addr: 0x20, ..Word64::NOP }.to_u64(),
        Word64 { csr_strobe: true, csr_addr: 0, ..Word64::NOP }.to_u64(),
        Word64 { csr_addr: 0x30, ..Word64::NOP }.to_u64(),
        Word64 { dma_req_trig: true, irq_assert: true, ..Word64::NOP }.to_u64(),
        // Immediates
        Word64 { imm: 200, imm_dest: ImmDest::LoopCount, ..Word64::NOP }.to_u64(),
        Word64 { imm: 150, imm_dest: ImmDest::Timer0Reload, ..Word64::NOP }.to_u64(),
        // Complex Valid Bundles
        Word64 { shift_load: true, tx_fifo_pop: true, timer_start: true, timer_sel: 0, timer_mode: TimerMode::Periodic, ..Word64::NOP }.to_u64(),
        Word64 { timer_start: true, timer_sel: 1, timer_mode: TimerMode::OneShot, pace_wait: true, ..Word64::NOP }.to_u64(),
        Word64 { csr_strobe: true, csr_addr: 0x10, imm: 0x01, imm_dest: ImmDest::CsrData, dma_req_trig: true, ..Word64::NOP }.to_u64(),
    ];

    for &w in &test_words {
        let dis = disassemble_word(w);
        let compiled = assemble(&dis)
            .unwrap_or_else(|e| panic!("Failed to re-assemble disassembled text '{}' (word 0x{:016X}): {}", dis, w, e));
        let is_ct = Word64::from_u64(w).is_control_transfer();
        let expected_len = if is_ct { 2 } else { 1 };
        assert_eq!(
            compiled.len(), expected_len,
            "Expected {} words from disassembled string '{}'", expected_len, dis
        );
        if is_ct {
            assert_eq!(compiled[1].1, Word64::NOP, "Expected NOP in delay slot for '{}'", dis);
        }
        let re_encoded = compiled[0].1.to_u64();
        assert_eq!(
            re_encoded, w,
            "Disassembler round-trip bit mismatch:\n  Disasm:      '{}'\n  Original:    0x{:016X}\n  Re-encoded:  0x{:016X}",
            dis, w, re_encoded
        );
    }
}

#[test]
fn test_loop_ret_and_loop_pop_rejection() {
    let res_ret = assemble("loop_ret\n");
    assert!(res_ret.is_err(), "Must reject loop_ret");
    let err_ret = res_ret.unwrap_err();
    assert!(err_ret.contains("loop_ret") && err_ret.contains("stack"), "{}", err_ret);

    let res_pop = assemble("loop_pop\n");
    assert!(res_pop.is_err(), "Must reject loop_pop");
    let err_pop = res_pop.unwrap_err();
    assert!(err_pop.contains("loop_pop") && err_pop.contains("stack"), "{}", err_pop);
}

#[test]
fn test_conditional_trap() {
    let source = "trap if timer0_zero\n";
    let compiled = assemble(source).expect("Conditional trap should assemble");
    assert_eq!(compiled.len(), 2, "Trailing trap should have auto-appended NOP delay slot");
    assert_eq!(compiled[0].1.next_addr_sel, NextAddrSel::TrapVec);
    assert_eq!(compiled[0].1.cond_code, CondCode::Timer0Zero);
    assert_eq!(compiled[1].1, Word64::NOP);

    let dis = disassemble_word(compiled[0].1.to_u64());
    assert_eq!(dis, "trap if timer0_zero");
}

#[test]
fn test_shift_load_direction() {
    let source = "shift_load left\n";
    let compiled = assemble(source).expect("shift_load left should assemble");
    assert!(compiled[0].1.shift_load);
    assert!(compiled[0].1.shift_dir);

    let dis = disassemble_word(compiled[0].1.to_u64());
    assert_eq!(dis, "shift_load left");
}

#[test]
fn test_trailing_jump_appends_nop() {
    let source = "branch_abs 0\n";
    let compiled = assemble(source).expect("Trailing jump should assemble with auto-appended NOP");
    assert_eq!(compiled.len(), 2);
    assert_eq!(compiled[0].0, 0);
    assert_eq!(compiled[1].0, 1);
    assert_eq!(compiled[1].1, Word64::NOP);
}

#[test]
fn test_jump_at_pc_255_rejected() {
    let source = ".org 255\nbranch_abs 0\n";
    let res = assemble(source);
    assert!(res.is_err());
    let err = res.unwrap_err();
    assert!(err.contains("PC 255") || err.contains("delay slot"), "Error should explain PC 255 delay slot: {}", err);
}

#[test]
fn test_randomized_roundtrip_fidelity() {
    // 64-bit LCG pseudo-random generator with fixed seed for deterministic reproducibility
    let mut state: u64 = 0xDEADBEEFCAFE1234;
    for _ in 0..10_000 {
        state = state.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        let w = state;
        let dis = disassemble_word(w);
        let compiled = assemble(&dis)
            .unwrap_or_else(|e| panic!("Failed to re-assemble disassembled text '{}' for word 0x{:016X}: {}", dis, w, e));
        let is_ct = Word64::from_u64(w).is_control_transfer();
        let expected_len = if is_ct { 2 } else { 1 };
        assert_eq!(compiled.len(), expected_len, "Expected {} words from disassembled string '{}'", expected_len, dis);
        if is_ct {
            assert_eq!(compiled[1].1, Word64::NOP);
        }
        let re_encoded = compiled[0].1.to_u64();
        assert_eq!(
            re_encoded, w,
            "Random word bit mismatch!\n  Disasm:      {}\n  Original:    0x{:016X}\n  Re-encoded:  0x{:016X}",
            dis, w, re_encoded
        );
    }
}

#[test]
fn test_emitter_formats() {
    let source = "nop\nshift_load\n";
    let compiled = assemble(source).unwrap();

    let hex = String::from_utf8(Emitter::emit(&compiled, EmitFormat::Hex).unwrap()).unwrap();
    assert!(hex.contains("0000000000000000"));

    let rust_code = String::from_utf8(Emitter::emit(&compiled, EmitFormat::Rust).unwrap()).unwrap();
    assert!(rust_code.contains("pub const UCODE_ROM"));

    let py_code = String::from_utf8(Emitter::emit(&compiled, EmitFormat::Python).unwrap()).unwrap();
    assert!(py_code.contains("ucode_words = ["));

    let json_bytes = Emitter::emit(&compiled, EmitFormat::Json).unwrap();
    let json_str = String::from_utf8(json_bytes).unwrap();
    assert!(json_str.contains("\"pc\": 0"));
}

#[test]
fn test_disassemble_program_reassembles() {
    let source = r#"
poll_tx:
    branch_abs poll_tx if tx_fifo_empty
    nop
    shift_load, tx_pop, timer0 start periodic
wait_wire:
    branch_abs wait_wire if tx_frame_busy
    nop
    branch_abs poll_tx always
    nop
"#;
    let compiled = assemble(source).unwrap();
    let words: Vec<u64> = compiled.iter().map(|(_, w)| w.to_u64()).collect();
    let dis_prog = disassemble_program(&words);

    // Verify trailing comment format (e.g. " // 0x00")
    assert!(dis_prog.contains("// 0x00"));
    assert!(dis_prog.contains("// 0x01"));

    // Ensure dis_prog can be reassembled directly without stripping anything!
    let re_compiled = assemble(&dis_prog).expect("disassemble_program output must reassemble cleanly");
    assert_eq!(re_compiled.len(), compiled.len());
    for i in 0..compiled.len() {
        assert_eq!(re_compiled[i].0, compiled[i].0);
        assert_eq!(re_compiled[i].1.to_u64(), compiled[i].1.to_u64());
    }
}

#[test]
fn test_isa25_wait_and_loop_load_rx() {
    let source = r#"
start:
    wait until pin_high
    wait pin_low
    wait until timer0_zero
    loop_load_rx
    loop_load rx
    loop_load rx 0x0F
    loop_load_rx 0x07
    loop_decr -1
"#;
    let compiled = assemble(source).expect("assemble ISA 2.5 instructions");
    // 8 source instructions + 1 auto-appended NOP for trailing loop branch delay slot
    assert_eq!(compiled.len(), 9);

    // Instruction 0: wait until pin_high
    assert_eq!(compiled[0].1.next_addr_sel, NextAddrSel::WaitCond);
    assert_eq!(compiled[0].1.cond_code, CondCode::PinHigh);
    assert!(!compiled[0].1.is_control_transfer()); // No delay slot required!

    // Instruction 1: wait pin_low
    assert_eq!(compiled[1].1.next_addr_sel, NextAddrSel::WaitCond);
    assert_eq!(compiled[1].1.cond_code, CondCode::PinLow);

    // Instruction 2: wait until timer0_zero
    assert_eq!(compiled[2].1.next_addr_sel, NextAddrSel::WaitCond);
    assert_eq!(compiled[2].1.cond_code, CondCode::Timer0Zero);

    // Instruction 3: loop_load_rx
    assert_eq!(compiled[3].1.loop_ctrl, LoopCtrl::LoadRx);
    assert_eq!(compiled[3].1.imm, 0);

    // Instruction 4: loop_load rx
    assert_eq!(compiled[4].1.loop_ctrl, LoopCtrl::LoadRx);
    assert_eq!(compiled[4].1.imm, 0);

    // Instruction 5: loop_load rx 0x0F
    assert_eq!(compiled[5].1.loop_ctrl, LoopCtrl::LoadRx);
    assert_eq!(compiled[5].1.imm, 0x0F);
    assert_eq!(compiled[5].1.imm_dest, ImmDest::LoopCount);

    // Instruction 6: loop_load_rx 0x07
    assert_eq!(compiled[6].1.loop_ctrl, LoopCtrl::LoadRx);
    assert_eq!(compiled[6].1.imm, 0x07);
    assert_eq!(compiled[6].1.imm_dest, ImmDest::LoopCount);

    // Round-trip disassembly
    let words: Vec<u64> = compiled.iter().map(|(_, w)| w.to_u64()).collect();
    let dis = disassemble_program(&words);
    let re_compiled = assemble(&dis).expect("disassembly must reassemble");
    for i in 0..compiled.len() {
        assert_eq!(compiled[i].1.to_u64(), re_compiled[i].1.to_u64());
    }
}

