// ============================================================================
// File: compiler/proto-asm/src/disasm.rs
// Description: SBB-08 Microcode Disassembler
// ============================================================================

use crate::isa::*;

pub fn disassemble_word(val: u64) -> String {
    if val == 0 {
        return "nop".to_string();
    }

    let w = Word64::from_u64(val);
    let mut parts: Vec<String> = Vec::new();

    // SBB-03 Control Flow
    match w.next_addr_sel {
        NextAddrSel::PcPlus1 => {}
        NextAddrSel::BranchAbs => {
            let target = if w.imm_dest == ImmDest::BranchAbs { w.imm } else { 0 };
            let cond_str = cond_to_string(w.cond_code);
            if w.cond_code == CondCode::Always {
                parts.push(format!("branch_abs {}", target));
            } else {
                parts.push(format!("branch_abs {} if {}", target, cond_str));
            }
        }
        NextAddrSel::BranchRel => {
            let cond_str = cond_to_string(w.cond_code);
            if w.cond_code == CondCode::Always {
                parts.push(format!("branch_rel {:+}", w.branch_target));
            } else {
                parts.push(format!("branch_rel {:+} if {}", w.branch_target, cond_str));
            }
        }
        NextAddrSel::LoopRet => parts.push("loop_ret".to_string()),
        NextAddrSel::TrapVec => {
            if w.cond_code == CondCode::Always {
                parts.push("trap".to_string());
            } else {
                parts.push(format!("trap if {}", cond_to_string(w.cond_code)));
            }
        }
        NextAddrSel::WaitCond => {
            parts.push(format!("wait until {}", cond_to_string(w.cond_code)));
        }
        NextAddrSel::Reserved6 | NextAddrSel::Reserved7 => {}
    }

    match w.loop_ctrl {
        LoopCtrl::Nop => {}
        LoopCtrl::Load => {
            let count = if w.imm_dest == ImmDest::LoopCount { w.imm } else { 0 };
            parts.push(format!("loop_load {}", count));
        }
        LoopCtrl::DecrBranch => parts.push(format!("loop_decr {:+}", w.branch_target)),
        LoopCtrl::LoadRx => {
            if w.imm != 0 && w.imm_dest == ImmDest::LoopCount {
                parts.push(format!("loop_load_rx 0x{:02X}", w.imm));
            } else {
                parts.push("loop_load_rx".to_string());
            }
        }
    }

    // SBB-01 Shifter / CRC
    if w.shift_load {
        if w.shift_dir && !w.shift_en {
            parts.push("shift_load left".to_string());
        } else {
            parts.push("shift_load".to_string());
        }
    }
    if w.shift_en {
        let dir = if w.shift_dir { "left" } else { "right" };
        parts.push(format!("shift {} {}", dir, w.shift_amt));
    }
    if w.crc_en {
        parts.push("crc_en".to_string());
    }
    if w.crc_reset {
        parts.push("crc_reset".to_string());
    }

    // SBB-02 Line Coding / Stuffing
    if w.line_mod_en {
        parts.push("line_mod_en".to_string());
    }
    if w.stuff_en {
        parts.push("stuff_en".to_string());
    }
    if w.stuff_err_clr {
        parts.push("stuff_err_clr".to_string());
    }

    // SBB-04 Pins
    if w.pin_out != 0 {
        parts.push(format!("pin_out 0x{:X}", w.pin_out));
    }
    if w.pin_oe != 0 {
        parts.push(format!("pin_oe 0x{:X}", w.pin_oe));
    }

    // SBB-05 Timers
    if w.timer_start {
        let mode_str = match w.timer_mode {
            TimerMode::OneShot => "oneshot",
            TimerMode::Periodic => "periodic",
            TimerMode::Reserved => "reserved",
            TimerMode::Halt => "halt",
        };
        parts.push(format!("timer{} start {}", w.timer_sel, mode_str));
    }
    if w.pace_wait {
        parts.push(format!("pace_wait timer{}", w.timer_sel));
    }

    // SBB-06 FIFOs
    if w.tx_fifo_pop {
        parts.push("tx_pop".to_string());
    }
    if w.rx_fifo_push {
        parts.push("rx_push".to_string());
    }
    if w.rx_src_sel {
        parts.push("rx_src pin".to_string());
    }

    // SBB-07 Host / CSR
    if w.dma_req_trig {
        parts.push("dma_req".to_string());
    }
    if w.irq_assert {
        parts.push("irq_assert".to_string());
    }
    if w.csr_strobe && w.imm_dest == ImmDest::CsrData {
        parts.push(format!("csr_write 0x{:02X}, 0x{:02X}", w.csr_addr, w.imm));
    } else {
        if w.csr_strobe {
            if w.csr_addr != 0 {
                parts.push(format!("csr_strobe 0x{:02X}", w.csr_addr));
            } else {
                parts.push("csr_strobe".to_string());
            }
        } else if w.csr_addr != 0 {
            parts.push(format!("csr_addr 0x{:02X}", w.csr_addr));
        }
        if (w.imm != 0 || w.imm_dest != ImmDest::LoopCount)
            && !(w.next_addr_sel == NextAddrSel::BranchAbs && w.imm_dest == ImmDest::BranchAbs)
            && !(w.loop_ctrl == LoopCtrl::Load && w.imm_dest == ImmDest::LoopCount)
            && !(w.loop_ctrl == LoopCtrl::LoadRx && w.imm_dest == ImmDest::LoopCount)
        {
            let dest_str = match w.imm_dest {
                ImmDest::LoopCount => "loop_count",
                ImmDest::Timer0Reload => "timer0_reload",
                ImmDest::BranchAbs => "branch_abs",
                ImmDest::CsrData => "csr_data",
            };
            parts.push(format!("imm {} -> {}", w.imm, dest_str));
        }
    }

    let candidate = if parts.is_empty() {
        "nop".to_string()
    } else {
        parts.join(", ")
    };

    // Self-check safeguard: verify that candidate reassembles to the exact original word
    match crate::assemble(&candidate) {
        Ok(compiled) if !compiled.is_empty() && compiled[0].1.to_u64() == val => candidate,
        _ => {
            if candidate.is_empty() || candidate == "nop" {
                format!(".raw 0x{:016X}", val)
            } else {
                format!(".raw 0x{:016X} // {}", val, candidate)
            }
        }
    }
}

fn cond_to_string(cond: CondCode) -> &'static str {
    match cond {
        CondCode::Always => "always",
        CondCode::PinHigh => "pin_high",
        CondCode::PinLow => "pin_low",
        CondCode::Timer0Zero => "timer0_zero",
        CondCode::Timer1Zero => "timer1_zero",
        CondCode::CrcValid => "crc_valid",
        CondCode::TxFifoEmpty => "tx_fifo_empty",
        CondCode::TxFifoFull => "tx_fifo_full",
        CondCode::RxFifoEmpty => "rx_fifo_empty",
        CondCode::RxFifoFull => "rx_fifo_full",
        CondCode::StuffErr => "stuff_err",
        CondCode::ArbLost => "arb_lost",
        CondCode::GlitchTrig => "glitch_trig",
        CondCode::TxFrameDone => "tx_frame_done",
        CondCode::TxFrameBusy => "tx_frame_busy",
        CondCode::RxFrameDone => "rx_frame_done",
    }
}
