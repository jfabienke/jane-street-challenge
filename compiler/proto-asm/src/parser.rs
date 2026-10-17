// ============================================================================
// File: compiler/proto-asm/src/parser.rs
// Description: Two-Pass Parser, Delay-Slot Validator, and VLIW Bundler
// ============================================================================

use std::collections::HashMap;
use crate::isa::*;
use crate::lexer::{Token, TokenKind, Span};

#[derive(Debug, Clone)]
pub enum TargetExpr {
    Offset(i8),
    Literal(i128),
    Label(String),
}

#[derive(Debug, Clone)]
pub enum Op {
    Nop,
    Raw(u64),

    // Immediate
    Imm { val: i128, dest: ImmDest },

    // SBB-01
    ShiftLoad(Option<bool>),
    ShiftRight(u8),
    ShiftLeft(u8),
    ShiftEn,
    CrcEn,
    CrcReset,

    // SBB-02
    LineModEn,
    StuffEn,
    StuffErrClr,

    // SBB-03
    BranchAbs { target: TargetExpr, cond: CondCode },
    BranchRel { target: TargetExpr, cond: CondCode },
    Wait(CondCode),
    LoopLoad(TargetExpr),
    LoopLoadRx(Option<TargetExpr>),
    LoopDecrBranch(TargetExpr),
    Trap(CondCode),

    // SBB-04
    PinOut(u8),
    PinOe(u8),

    // SBB-05
    TimerStart { timer_sel: u8, mode: TimerMode },
    TimerHalt { timer_sel: u8 },
    PaceWait(u8),

    // SBB-06
    TxFifoPop,
    RxFifoPush,
    RxSrcSel(bool),

    // SBB-07
    DmaReqTrig,
    IrqAssert,
    CsrStrobe,
    CsrStrobeWithAddr(u8),
    CsrAddr(u8),
    CsrWrite { addr: u8, data: u8 },
}

#[derive(Debug, Clone)]
pub struct SpannedOp {
    pub op: Op,
    pub span: Span,
}

#[derive(Debug, Clone)]
pub struct InstructionLine {
    pub ops: Vec<SpannedOp>,
    pub span: Span,
}

#[derive(Debug, Clone)]
pub enum Statement {
    Label(String, Span),
    Org(usize, Span),
    Equ(String, i128, Span),
    Inst(InstructionLine),
}

pub struct Parser {
    tokens: Vec<Token>,
    pos: usize,
    constants: HashMap<String, i128>,
}

impl Parser {
    pub fn new(tokens: Vec<Token>) -> Self {
        Self {
            tokens,
            pos: 0,
            constants: HashMap::new(),
        }
    }

    fn peek(&self) -> &Token {
        &self.tokens[self.pos.min(self.tokens.len() - 1)]
    }

    fn advance(&mut self) -> &Token {
        let tok = &self.tokens[self.pos.min(self.tokens.len() - 1)];
        if self.pos < self.tokens.len() - 1 {
            self.pos += 1;
        }
        tok
    }

    fn match_token(&mut self, kind: &TokenKind) -> bool {
        if &self.peek().kind == kind {
            self.advance();
            true
        } else {
            false
        }
    }

    pub fn parse_statements(&mut self) -> Result<Vec<Statement>, String> {
        let mut stmts = Vec::new();

        while self.peek().kind != TokenKind::Eof {
            if self.match_token(&TokenKind::Newline) {
                continue;
            }

            // Directives (.org, .equ, .const, .raw)
            if self.match_token(&TokenKind::Dot) {
                let directive_token = self.advance().clone();
                match &directive_token.kind {
                    TokenKind::Ident(name) => match name.to_lowercase().as_str() {
                        "org" => {
                            let val = self.parse_number_or_const()?;
                            if !(0..=255).contains(&val) {
                                return Err(format!(".org address {} out of 8-bit range (0..255) at line {}:{}", val, directive_token.span.line, directive_token.span.col));
                            }
                            self.expect_line_end()?;
                            stmts.push(Statement::Org(val as usize, directive_token.span));
                        }
                        "equ" | "const" => {
                            let name = self.expect_ident()?;
                            let _ = self.match_token(&TokenKind::Equal);
                            let _ = self.match_token(&TokenKind::Comma);
                            let val = self.parse_number_or_const()?;
                            self.constants.insert(name.clone(), val);
                            self.expect_line_end()?;
                            stmts.push(Statement::Equ(name, val, directive_token.span));
                        }
                        "raw" | "word" => {
                            let val = self.parse_number_or_const()?;
                            if val < 0 || val > (u64::MAX as i128) {
                                return Err(format!(".raw value out of 64-bit unsigned range at line {}:{}", directive_token.span.line, directive_token.span.col));
                            }
                            self.expect_line_end()?;
                            stmts.push(Statement::Inst(InstructionLine {
                                ops: vec![SpannedOp {
                                    op: Op::Raw(val as u64),
                                    span: directive_token.span.clone(),
                                }],
                                span: directive_token.span,
                            }));
                        }
                        other => return Err(format!("Unknown directive '.{}' at line {}:{}", other, directive_token.span.line, directive_token.span.col)),
                    },
                    _ => return Err(format!("Expected identifier after '.' at line {}:{}", directive_token.span.line, directive_token.span.col)),
                }
                continue;
            }

            // Labels: ident followed by ':'
            if let TokenKind::Ident(name) = &self.peek().kind
                && self.pos + 1 < self.tokens.len() && self.tokens[self.pos + 1].kind == TokenKind::Colon {
                    let label_name = name.clone();
                    let span = self.peek().span.clone();
                    self.advance(); // ident
                    self.advance(); // colon
                    stmts.push(Statement::Label(label_name, span));
                    continue;
                }

            // Instruction bundle
            let inst = self.parse_instruction_line()?;
            stmts.push(Statement::Inst(inst));
        }

        Ok(stmts)
    }

    fn parse_instruction_line(&mut self) -> Result<InstructionLine, String> {
        let span = self.peek().span.clone();
        let mut ops = Vec::new();

        while self.peek().kind != TokenKind::Newline && self.peek().kind != TokenKind::Eof {
            let op_span = self.peek().span.clone();
            let op = self.parse_op()?;
            ops.push(SpannedOp { op, span: op_span });

            // Optional comma or separator between bundle operations
            let _ = self.match_token(&TokenKind::Comma);
        }

        self.expect_line_end()?;
        Ok(InstructionLine { ops, span })
    }

    fn parse_op(&mut self) -> Result<Op, String> {
        let tok = self.advance().clone();
        match &tok.kind {
            TokenKind::Ident(id) => {
                let lower = id.to_lowercase();
                match lower.as_str() {
                    "nop" => Ok(Op::Nop),

                    // SBB-01
                    "shift_load" => {
                        let dir = if let TokenKind::Ident(d) = &self.peek().kind {
                            let dl = d.to_lowercase();
                            if dl == "left" || dl == "l" {
                                self.advance();
                                Some(true)
                            } else if dl == "right" || dl == "r" {
                                self.advance();
                                Some(false)
                            } else {
                                None
                            }
                        } else {
                            None
                        };
                        Ok(Op::ShiftLoad(dir))
                    }
                    "shift_en" => Ok(Op::ShiftEn),
                    "shift_right" | "shift_r" => {
                        let amt = self.parse_optional_number(1)?;
                        if !(0..=31).contains(&amt) {
                            return Err(format!("Shift amount {} out of 5-bit range (0..31) at line {}:{}", amt, tok.span.line, tok.span.col));
                        }
                        Ok(Op::ShiftRight(amt as u8))
                    }
                    "shift_left" | "shift_l" => {
                        let amt = self.parse_optional_number(1)?;
                        if !(0..=31).contains(&amt) {
                            return Err(format!("Shift amount {} out of 5-bit range (0..31) at line {}:{}", amt, tok.span.line, tok.span.col));
                        }
                        Ok(Op::ShiftLeft(amt as u8))
                    }
                    "shift" => {
                        // "shift right 5" or "shift left 1"
                        let dir = self.expect_ident()?.to_lowercase();
                        let amt = self.parse_optional_number(1)?;
                        if !(0..=31).contains(&amt) {
                            return Err(format!("Shift amount {} out of 5-bit range (0..31) at line {}:{}", amt, tok.span.line, tok.span.col));
                        }
                        if dir == "right" || dir == "r" {
                            Ok(Op::ShiftRight(amt as u8))
                        } else if dir == "left" || dir == "l" {
                            Ok(Op::ShiftLeft(amt as u8))
                        } else {
                            Err(format!("Expected 'left' or 'right' after 'shift' at line {}:{}", tok.span.line, tok.span.col))
                        }
                    }
                    "crc_en" => Ok(Op::CrcEn),
                    "crc_reset" => Ok(Op::CrcReset),

                    // SBB-02
                    "line_mod_en" | "line_mod" => Ok(Op::LineModEn),
                    "stuff_en" | "bit_stuff" => Ok(Op::StuffEn),
                    "stuff_err_clr" => Ok(Op::StuffErrClr),

                    // SBB-03 Control Flow
                    "branch_abs" | "jmp_abs" => {
                        let target = self.parse_target_expr()?;
                        if let TargetExpr::Offset(_) = &target {
                            return Err(format!("Branch absolute target cannot be a relative offset at line {}:{}", tok.span.line, tok.span.col));
                        }
                        let cond = self.parse_optional_cond()?;
                        Ok(Op::BranchAbs { target, cond })
                    }
                    "branch_rel" | "jmp_rel" => {
                        let target = self.parse_target_expr()?;
                        let cond = self.parse_optional_cond()?;
                        Ok(Op::BranchRel { target, cond })
                    }
                    "jmp" | "branch" => {
                        let target = self.parse_target_expr()?;
                        if let TargetExpr::Offset(_) = &target {
                            return Err(format!("Branch absolute target cannot be a relative offset at line {}:{}", tok.span.line, tok.span.col));
                        }
                        let cond = self.parse_optional_cond()?;
                        Ok(Op::BranchAbs { target, cond })
                    }
                    "jmp_if" | "branch_if" => {
                        let cond = self.parse_cond_code()?;
                        let _ = self.match_token(&TokenKind::Comma);
                        let target = self.parse_target_expr()?;
                        if let TargetExpr::Offset(_) = &target {
                            return Err(format!("Branch absolute target cannot be a relative offset at line {}:{}", tok.span.line, tok.span.col));
                        }
                        Ok(Op::BranchAbs { target, cond })
                    }
                    "loop_load" => {
                        let is_rx = if let TokenKind::Ident(ref id) = self.peek().kind {
                            id.to_lowercase() == "rx"
                        } else {
                            false
                        };
                        if is_rx {
                            self.advance();
                            let has_expr = match &self.peek().kind {
                                TokenKind::Number(_) | TokenKind::NumberWithPlus(_) | TokenKind::Ident(_) => true,
                                _ => false,
                            };
                            let target = if has_expr {
                                let t = self.parse_target_expr()?;
                                if let TargetExpr::Offset(_) = &t {
                                    return Err(format!("Loop mask cannot be a relative offset at line {}:{}", tok.span.line, tok.span.col));
                                }
                                Some(t)
                            } else {
                                None
                            };
                            Ok(Op::LoopLoadRx(target))
                        } else {
                            let target = self.parse_target_expr()?;
                            if let TargetExpr::Offset(_) = &target {
                                return Err(format!("Loop count cannot be a relative offset at line {}:{}", tok.span.line, tok.span.col));
                            }
                            Ok(Op::LoopLoad(target))
                        }
                    }
                    "loop_load_rx" => {
                        let has_expr = match &self.peek().kind {
                            TokenKind::Number(_) | TokenKind::NumberWithPlus(_) | TokenKind::Ident(_) => true,
                            _ => false,
                        };
                        let target = if has_expr {
                            let t = self.parse_target_expr()?;
                            if let TargetExpr::Offset(_) = &t {
                                return Err(format!("Loop mask cannot be a relative offset at line {}:{}", tok.span.line, tok.span.col));
                            }
                            Some(t)
                        } else {
                            None
                        };
                        Ok(Op::LoopLoadRx(target))
                    }
                    "loop_decr" | "loop_decr_branch" => {
                        let target = self.parse_target_expr()?;
                        Ok(Op::LoopDecrBranch(target))
                    }
                    "loop_pop" => {
                        Err(format!(
                            "'loop_pop' is not supported: hardware has no loop stack at line {}:{}",
                            tok.span.line, tok.span.col
                        ))
                    }
                    "loop_ret" => {
                        Err(format!(
                            "'loop_ret' is not supported: hardware has no return address stack (evaluates as infinite loop) at line {}:{}",
                            tok.span.line, tok.span.col
                        ))
                    }
                    "wait" | "wait_until" => {
                        let is_until = if let TokenKind::Ident(ref id) = self.peek().kind {
                            id.to_lowercase() == "until"
                        } else {
                            false
                        };
                        if is_until {
                            self.advance();
                        }
                        let cond = self.parse_cond_code()?;
                        Ok(Op::Wait(cond))
                    }
                    "trap" => {
                        let cond = self.parse_optional_cond()?;
                        Ok(Op::Trap(cond))
                    }

                    // SBB-04 Pins
                    "pin_out" => {
                        let val = self.parse_number_or_const()?;
                        if !(0..=15).contains(&val) {
                            return Err(format!("pin_out value {} out of 4-bit range (0..15) at line {}:{}", val, tok.span.line, tok.span.col));
                        }
                        Ok(Op::PinOut(val as u8))
                    }
                    "pin_oe" => {
                        let val = self.parse_number_or_const()?;
                        if !(0..=15).contains(&val) {
                            return Err(format!("pin_oe value {} out of 4-bit range (0..15) at line {}:{}", val, tok.span.line, tok.span.col));
                        }
                        Ok(Op::PinOe(val as u8))
                    }

                    // SBB-05 Timers
                    "timer0" | "timer1" => {
                        let timer_sel = if lower == "timer0" { 0 } else { 1 };
                        let action = self.expect_ident()?.to_lowercase();
                        if action == "start" {
                            let mode = self.parse_timer_mode()?;
                            Ok(Op::TimerStart { timer_sel, mode })
                        } else if action == "halt" || action == "stop" {
                            Ok(Op::TimerHalt { timer_sel })
                        } else if action == "periodic" {
                            Ok(Op::TimerStart { timer_sel, mode: TimerMode::Periodic })
                        } else if action == "oneshot" {
                            Ok(Op::TimerStart { timer_sel, mode: TimerMode::OneShot })
                        } else {
                            Err(format!("Unknown timer action '{}' at line {}:{}", action, tok.span.line, tok.span.col))
                        }
                    }
                    "pace_wait" => {
                        let timer_sel = if let TokenKind::Ident(t) = &self.peek().kind {
                            if t.to_lowercase() == "timer1" {
                                self.advance();
                                1
                            } else if t.to_lowercase() == "timer0" {
                                self.advance();
                                0
                            } else {
                                0
                            }
                        } else {
                            0
                        };
                        Ok(Op::PaceWait(timer_sel))
                    }

                    // SBB-06 FIFOs
                    "tx_pop" | "tx_fifo_pop" => Ok(Op::TxFifoPop),
                    "rx_push" | "rx_fifo_push" => Ok(Op::RxFifoPush),
                    "rx_src" => {
                        let src = self.expect_ident()?.to_lowercase();
                        if src == "deser" || src == "deserializer" {
                            Ok(Op::RxSrcSel(false))
                        } else if src == "pin" || src == "direct" {
                            Ok(Op::RxSrcSel(true))
                        } else {
                            Err(format!("Unknown rx_src '{}' at line {}:{}", src, tok.span.line, tok.span.col))
                        }
                    }

                    // SBB-07 Host / CSR
                    "dma_req_trig" | "dma_req" => Ok(Op::DmaReqTrig),
                    "irq_assert" | "irq" => Ok(Op::IrqAssert),
                    "csr_strobe" => {
                        if let TokenKind::Number(_) | TokenKind::NumberWithPlus(_) = &self.peek().kind {
                            let addr = self.parse_number_or_const()?;
                            if !(0..=127).contains(&addr) {
                                return Err(format!("CSR address 0x{:X} out of 7-bit range (0x00..0x7F) at line {}:{}", addr, tok.span.line, tok.span.col));
                            }
                            Ok(Op::CsrStrobeWithAddr(addr as u8))
                        } else {
                            Ok(Op::CsrStrobe)
                        }
                    }
                    "csr_addr" => {
                        let addr = self.parse_number_or_const()?;
                        if !(0..=127).contains(&addr) {
                            return Err(format!("CSR address 0x{:X} out of 7-bit range (0x00..0x7F) at line {}:{}", addr, tok.span.line, tok.span.col));
                        }
                        Ok(Op::CsrAddr(addr as u8))
                    }
                    "csr_write" => {
                        let addr = self.parse_number_or_const()?;
                        if !(0..=127).contains(&addr) {
                            return Err(format!("CSR address 0x{:X} out of 7-bit range (0x00..0x7F) at line {}:{}", addr, tok.span.line, tok.span.col));
                        }
                        let _ = self.match_token(&TokenKind::Comma);
                        let data = self.parse_number_or_const()?;
                        if !(-128..=255).contains(&data) {
                            return Err(format!("CSR data {} out of 8-bit range (0..255) at line {}:{}", data, tok.span.line, tok.span.col));
                        }
                        Ok(Op::CsrWrite { addr: addr as u8, data: (data & 0xFF) as u8 })
                    }
                    "imm" => {
                        let val = self.parse_number_or_const()?;
                        if !(-128..=255).contains(&val) {
                            return Err(format!("Immediate value {} out of 8-bit range (-128..255) at line {}:{}", val, tok.span.line, tok.span.col));
                        }
                        let _ = self.match_token(&TokenKind::Arrow);
                        let dest_name = self.expect_ident()?.to_lowercase();
                        let dest = match dest_name.as_str() {
                            "loop_count" | "loop" => ImmDest::LoopCount,
                            "timer0_reload" | "timer0" => ImmDest::Timer0Reload,
                            "branch_abs" | "abs_pc" | "pc" => ImmDest::BranchAbs,
                            "csr_data" | "csr" => ImmDest::CsrData,
                            _ => return Err(format!("Unknown imm dest '{}' at line {}:{}", dest_name, tok.span.line, tok.span.col)),
                        };
                        Ok(Op::Imm { val, dest })
                    }
                    other => Err(format!("Unknown instruction mnemonic '{}' at line {}:{}", other, tok.span.line, tok.span.col)),
                }
            }
            _ => Err(format!("Expected instruction opcode at line {}:{}", tok.span.line, tok.span.col)),
        }
    }

    fn parse_target_expr(&mut self) -> Result<TargetExpr, String> {
        let _ = self.match_token(&TokenKind::At);
        match &self.peek().kind {
            TokenKind::NumberWithPlus(n) => {
                let val = *n;
                self.advance();
                if !(-32..=31).contains(&val) {
                    return Err(format!("Relative branch offset {} out of range (-32..+31)", val));
                }
                Ok(TargetExpr::Offset(val as i8))
            }
            TokenKind::Number(n) => {
                let val = *n;
                self.advance();
                if val < 0 {
                    if val < -32 {
                        return Err(format!("Relative branch offset {} out of range (-32..+31)", val));
                    }
                    Ok(TargetExpr::Offset(val as i8))
                } else {
                    Ok(TargetExpr::Literal(val))
                }
            }
            TokenKind::Ident(name) => {
                let s = name.clone();
                self.advance();
                if let Some(&val) = self.constants.get(&s) {
                    if val < 0 {
                        if val < -32 {
                            return Err(format!("Relative branch offset constant {} out of range (-32..+31)", val));
                        }
                        Ok(TargetExpr::Offset(val as i8))
                    } else {
                        Ok(TargetExpr::Literal(val))
                    }
                } else {
                    Ok(TargetExpr::Label(s))
                }
            }
            _ => Err(format!("Expected target address or label at line {}:{}", self.peek().span.line, self.peek().span.col)),
        }
    }

    fn parse_optional_cond(&mut self) -> Result<CondCode, String> {
        if let TokenKind::Ident(kw) = &self.peek().kind
            && kw.to_lowercase() == "if" {
                self.advance();
                return self.parse_cond_code();
            }
        if let TokenKind::Ident(kw) = &self.peek().kind
            && let Ok(cond) = self.ident_to_cond_code(kw) {
                self.advance();
                return Ok(cond);
            }
        Ok(CondCode::Always)
    }

    fn parse_cond_code(&mut self) -> Result<CondCode, String> {
        let tok = self.advance().clone();
        if let TokenKind::Ident(name) = &tok.kind {
            self.ident_to_cond_code(name)
                .map_err(|e| format!("{} at line {}:{}", e, tok.span.line, tok.span.col))
        } else {
            Err(format!("Expected condition code at line {}:{}", tok.span.line, tok.span.col))
        }
    }

    fn ident_to_cond_code(&self, name: &str) -> Result<CondCode, String> {
        match name.to_lowercase().as_str() {
            "always" | "true" => Ok(CondCode::Always),
            "pin_high" => Ok(CondCode::PinHigh),
            "pin_low" => Ok(CondCode::PinLow),
            "timer0_zero" | "timer0_eq_0" => Ok(CondCode::Timer0Zero),
            "timer1_zero" | "timer1_eq_0" => Ok(CondCode::Timer1Zero),
            "crc_valid" => Ok(CondCode::CrcValid),
            "tx_fifo_empty" | "tx_empty" => Ok(CondCode::TxFifoEmpty),
            "tx_fifo_full" | "tx_full" => Ok(CondCode::TxFifoFull),
            "rx_fifo_empty" | "rx_empty" => Ok(CondCode::RxFifoEmpty),
            "rx_fifo_full" | "rx_full" => Ok(CondCode::RxFifoFull),
            "stuff_err" => Ok(CondCode::StuffErr),
            "arb_lost" => Ok(CondCode::ArbLost),
            "glitch_trig" => Ok(CondCode::GlitchTrig),
            "tx_frame_done" => Ok(CondCode::TxFrameDone),
            "tx_frame_busy" | "tx_busy" => Ok(CondCode::TxFrameBusy),
            "rx_frame_done" => Ok(CondCode::RxFrameDone),
            other => Err(format!("Unknown condition code '{}'", other)),
        }
    }

    fn parse_timer_mode(&mut self) -> Result<TimerMode, String> {
        let tok = self.advance().clone();
        if let TokenKind::Ident(name) = &tok.kind {
            match name.to_lowercase().as_str() {
                "oneshot" => Ok(TimerMode::OneShot),
                "periodic" => Ok(TimerMode::Periodic),
                "reserved" => Ok(TimerMode::Reserved),
                "halt" => Ok(TimerMode::Halt),
                other => Err(format!("Unknown timer mode '{}' at line {}:{}", other, tok.span.line, tok.span.col)),
            }
        } else {
            Err(format!("Expected timer mode at line {}:{}", tok.span.line, tok.span.col))
        }
    }

    fn parse_number_or_const(&mut self) -> Result<i128, String> {
        let tok = self.advance().clone();
        match &tok.kind {
            TokenKind::Number(n) | TokenKind::NumberWithPlus(n) => Ok(*n),
            TokenKind::Ident(name) => {
                if let Some(&val) = self.constants.get(name) {
                    Ok(val)
                } else {
                    Err(format!("Undefined constant '{}' at line {}:{}", name, tok.span.line, tok.span.col))
                }
            }
            _ => Err(format!("Expected integer or constant at line {}:{}", tok.span.line, tok.span.col)),
        }
    }

    fn parse_optional_number(&mut self, default: i128) -> Result<i128, String> {
        if let TokenKind::Number(n) | TokenKind::NumberWithPlus(n) = &self.peek().kind {
            let val = *n;
            self.advance();
            Ok(val)
        } else if let TokenKind::Ident(name) = &self.peek().kind {
            if let Some(&val) = self.constants.get(name) {
                self.advance();
                Ok(val)
            } else {
                Ok(default)
            }
        } else {
            Ok(default)
        }
    }

    fn expect_ident(&mut self) -> Result<String, String> {
        let tok = self.advance().clone();
        if let TokenKind::Ident(s) = tok.kind {
            Ok(s)
        } else {
            Err(format!("Expected identifier at line {}:{}", tok.span.line, tok.span.col))
        }
    }

    fn expect_line_end(&mut self) -> Result<(), String> {
        if self.match_token(&TokenKind::Newline) || self.peek().kind == TokenKind::Eof {
            Ok(())
        } else {
            let tok = self.peek();
            Err(format!("Unexpected token '{:?}' at line {}:{}", tok.kind, tok.span.line, tok.span.col))
        }
    }
}

// ----------------------------------------------------------------------------
// Bundle Conflict Validator
// ----------------------------------------------------------------------------

fn validate_bundle(inst: &InstructionLine) -> Result<(), String> {
    if inst.ops.len() > 1 {
        for sop in &inst.ops {
            if let Op::Raw(_) = sop.op {
                return Err(format!(
                    "Conflict in instruction bundle at line {}:{}: .raw instruction cannot be bundled with other operations",
                    sop.span.line, sop.span.col
                ));
            }
        }
    }

    let mut imm_driver: Option<(&'static str, &Span)> = None;
    let mut next_addr_driver: Option<(&'static str, &Span)> = None;
    let mut loop_ctrl_driver: Option<(&'static str, &Span)> = None;
    let mut branch_target_driver: Option<(&'static str, &Span)> = None;
    let mut shift_driver: Option<(&'static str, &Span)> = None;
    let mut shift_load_driver: Option<&Span> = None;
    let mut shift_dir_driver: Option<(bool, &'static str, &Span)> = None;
    let mut crc_en_driver: Option<&Span> = None;
    let mut crc_reset_driver: Option<&Span> = None;
    let mut line_mod_driver: Option<&Span> = None;
    let mut stuff_en_driver: Option<&Span> = None;
    let mut stuff_err_clr_driver: Option<&Span> = None;
    let mut pin_out_driver: Option<&Span> = None;
    let mut pin_oe_driver: Option<&Span> = None;
    let mut timer_start_driver: Option<(u8, &Span)> = None;
    let mut pace_wait_driver: Option<(u8, &Span)> = None;
    let mut tx_fifo_pop_driver: Option<&Span> = None;
    let mut rx_fifo_push_driver: Option<&Span> = None;
    let mut rx_src_sel_driver: Option<&Span> = None;
    let mut dma_req_driver: Option<&Span> = None;
    let mut irq_assert_driver: Option<&Span> = None;
    let mut csr_write_driver: Option<(u8, &Span)> = None;
    let mut csr_addr_driver: Option<(u8, &Span)> = None;
    let mut csr_strobe_driver: Option<&Span> = None;

    for sop in &inst.ops {
        match &sop.op {
            Op::Nop | Op::Raw(_) => {}
            Op::Imm { .. } => {
                if let Some((prev_op, prev_span)) = imm_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'imm' conflicts with '{}' at line {}:{} (both assign IMM / IMM_DEST)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                imm_driver = Some(("imm", &sop.span));
            }
            Op::BranchAbs { .. } => {
                if let Some((prev_op, prev_span)) = next_addr_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'branch_abs' conflicts with '{}' at line {}:{} (multiple control transfer operations)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                next_addr_driver = Some(("branch_abs", &sop.span));

                if let Some((prev_op, prev_span)) = imm_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'branch_abs' conflicts with '{}' at line {}:{} (both assign IMM / IMM_DEST)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                imm_driver = Some(("branch_abs", &sop.span));
            }
            Op::BranchRel { .. } => {
                if let Some((prev_op, prev_span)) = next_addr_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'branch_rel' conflicts with '{}' at line {}:{} (multiple control transfer operations)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                next_addr_driver = Some(("branch_rel", &sop.span));

                if let Some((prev_op, prev_span)) = branch_target_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'branch_rel' conflicts with '{}' at line {}:{} (both drive branch_target offset)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                branch_target_driver = Some(("branch_rel", &sop.span));
            }
            Op::Wait(_) => {
                if let Some((prev_op, prev_span)) = next_addr_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'wait' conflicts with '{}' at line {}:{} (multiple next-address operations)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                next_addr_driver = Some(("wait", &sop.span));
            }
            Op::Trap(_) => {
                if let Some((prev_op, prev_span)) = next_addr_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'trap' conflicts with '{}' at line {}:{} (multiple control transfer operations)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                next_addr_driver = Some(("trap", &sop.span));
            }
            Op::LoopLoad(_) => {
                if let Some((prev_op, prev_span)) = loop_ctrl_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'loop_load' conflicts with '{}' at line {}:{} (multiple loop control operations)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                loop_ctrl_driver = Some(("loop_load", &sop.span));

                if let Some((prev_op, prev_span)) = imm_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'loop_load' conflicts with '{}' at line {}:{} (both assign IMM / IMM_DEST)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                imm_driver = Some(("loop_load", &sop.span));
            }
            Op::LoopLoadRx(target) => {
                if let Some((prev_op, prev_span)) = loop_ctrl_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'loop_load_rx' conflicts with '{}' at line {}:{} (multiple loop control operations)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                loop_ctrl_driver = Some(("loop_load_rx", &sop.span));

                if target.is_some() {
                    if let Some((prev_op, prev_span)) = imm_driver {
                        return Err(format!(
                            "Conflict in instruction bundle at line {}:{}: Operation 'loop_load_rx' conflicts with '{}' at line {}:{} (both assign IMM / IMM_DEST)",
                            sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                        ));
                    }
                    imm_driver = Some(("loop_load_rx", &sop.span));
                }
            }
            Op::LoopDecrBranch(_) => {
                if let Some((prev_op, prev_span)) = loop_ctrl_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'loop_decr' conflicts with '{}' at line {}:{} (multiple loop control operations)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                loop_ctrl_driver = Some(("loop_decr", &sop.span));

                if let Some((prev_op, prev_span)) = branch_target_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'loop_decr' conflicts with '{}' at line {}:{} (both drive branch_target offset)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                branch_target_driver = Some(("loop_decr", &sop.span));
            }
            Op::ShiftLoad(dir) => {
                if let Some(prev_span) = shift_load_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Duplicate 'shift_load' (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                shift_load_driver = Some(&sop.span);

                if let Some(load_dir) = dir {
                    if let Some((prev_dir, prev_op, prev_span)) = shift_dir_driver
                        && prev_dir != *load_dir {
                            return Err(format!(
                                "Conflict in instruction bundle at line {}:{}: Shift direction in 'shift_load' conflicts with '{}' at line {}:{} (conflicting shift directions)",
                                sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                            ));
                        }
                    shift_dir_driver = Some((*load_dir, "shift_load", &sop.span));
                }
            }
            Op::ShiftRight(_) => {
                if let Some((prev_op, prev_span)) = shift_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'shift_right' conflicts with '{}' at line {}:{} (multiple shift operations)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                shift_driver = Some(("shift_right", &sop.span));

                if let Some((prev_dir, prev_op, prev_span)) = shift_dir_driver
                    && prev_dir {
                        return Err(format!(
                            "Conflict in instruction bundle at line {}:{}: Operation 'shift_right' conflicts with '{}' at line {}:{} (conflicting shift directions)",
                            sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                        ));
                    }
                shift_dir_driver = Some((false, "shift_right", &sop.span));
            }
            Op::ShiftLeft(_) => {
                if let Some((prev_op, prev_span)) = shift_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'shift_left' conflicts with '{}' at line {}:{} (multiple shift operations)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                shift_driver = Some(("shift_left", &sop.span));

                if let Some((prev_dir, prev_op, prev_span)) = shift_dir_driver
                    && !prev_dir {
                        return Err(format!(
                            "Conflict in instruction bundle at line {}:{}: Operation 'shift_left' conflicts with '{}' at line {}:{} (conflicting shift directions)",
                            sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                        ));
                    }
                shift_dir_driver = Some((true, "shift_left", &sop.span));
            }
            Op::ShiftEn => {
                if let Some((prev_op, prev_span)) = shift_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'shift_en' conflicts with '{}' at line {}:{} (multiple shift operations)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                shift_driver = Some(("shift_en", &sop.span));
            }
            Op::CrcEn => {
                if let Some(prev_span) = crc_en_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Duplicate 'crc_en' (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                crc_en_driver = Some(&sop.span);
            }
            Op::CrcReset => {
                if let Some(prev_span) = crc_reset_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Duplicate 'crc_reset' (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                crc_reset_driver = Some(&sop.span);
            }
            Op::LineModEn => {
                if let Some(prev_span) = line_mod_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Duplicate 'line_mod_en' (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                line_mod_driver = Some(&sop.span);
            }
            Op::StuffEn => {
                if let Some(prev_span) = stuff_en_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Duplicate 'stuff_en' (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                stuff_en_driver = Some(&sop.span);
            }
            Op::StuffErrClr => {
                if let Some(prev_span) = stuff_err_clr_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Duplicate 'stuff_err_clr' (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                stuff_err_clr_driver = Some(&sop.span);
            }
            Op::PinOut(_) => {
                if let Some(prev_span) = pin_out_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Multiple pin_out operations (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                pin_out_driver = Some(&sop.span);
            }
            Op::PinOe(_) => {
                if let Some(prev_span) = pin_oe_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Multiple pin_oe operations (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                pin_oe_driver = Some(&sop.span);
            }
            Op::TimerStart { timer_sel, .. } | Op::TimerHalt { timer_sel } => {
                if let Some((_, prev_span)) = timer_start_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Multiple timer start/halt operations (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                timer_start_driver = Some((*timer_sel, &sop.span));
            }
            Op::PaceWait(timer_sel) => {
                if let Some((_, prev_span)) = pace_wait_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Multiple pace_wait operations (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                pace_wait_driver = Some((*timer_sel, &sop.span));
            }
            Op::TxFifoPop => {
                if let Some(prev_span) = tx_fifo_pop_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Duplicate 'tx_pop' (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                tx_fifo_pop_driver = Some(&sop.span);
            }
            Op::RxFifoPush => {
                if let Some(prev_span) = rx_fifo_push_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Duplicate 'rx_push' (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                rx_fifo_push_driver = Some(&sop.span);
            }
            Op::RxSrcSel(_) => {
                if let Some(prev_span) = rx_src_sel_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Multiple 'rx_src' operations (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                rx_src_sel_driver = Some(&sop.span);
            }
            Op::DmaReqTrig => {
                if let Some(prev_span) = dma_req_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Duplicate 'dma_req' (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                dma_req_driver = Some(&sop.span);
            }
            Op::IrqAssert => {
                if let Some(prev_span) = irq_assert_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Duplicate 'irq_assert' (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                irq_assert_driver = Some(&sop.span);
            }
            Op::CsrWrite { addr, .. } => {
                if let Some((_, prev_span)) = csr_write_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Multiple csr_write operations (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                csr_write_driver = Some((*addr, &sop.span));

                if let Some((prev_op, prev_span)) = imm_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'csr_write' conflicts with '{}' at line {}:{} (both assign IMM / IMM_DEST)",
                        sop.span.line, sop.span.col, prev_op, prev_span.line, prev_span.col
                    ));
                }
                imm_driver = Some(("csr_write", &sop.span));

                if let Some(prev_span) = csr_strobe_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Operation 'csr_write' redundantly specifies 'csr_strobe' (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                csr_strobe_driver = Some(&sop.span);

                if let Some((prev_addr, prev_span)) = csr_addr_driver
                    && prev_addr != *addr {
                        return Err(format!(
                            "Conflict in instruction bundle at line {}:{}: csr_write address 0x{:02X} conflicts with csr_addr 0x{:02X} at line {}:{}",
                            sop.span.line, sop.span.col, *addr, prev_addr, prev_span.line, prev_span.col
                        ));
                    }
            }
            Op::CsrAddr(addr) => {
                if let Some((prev_addr, prev_span)) = csr_addr_driver
                    && prev_addr != *addr {
                        return Err(format!(
                            "Conflict in instruction bundle at line {}:{}: Multiple conflicting csr_addr operations (0x{:02X} vs 0x{:02X} at line {}:{})",
                            sop.span.line, sop.span.col, *addr, prev_addr, prev_span.line, prev_span.col
                        ));
                    }
                csr_addr_driver = Some((*addr, &sop.span));

                if let Some((write_addr, prev_span)) = csr_write_driver
                    && write_addr != *addr {
                        return Err(format!(
                            "Conflict in instruction bundle at line {}:{}: csr_addr 0x{:02X} conflicts with csr_write address 0x{:02X} at line {}:{}",
                            sop.span.line, sop.span.col, *addr, write_addr, prev_span.line, prev_span.col
                        ));
                    }
            }
            Op::CsrStrobe => {
                if let Some(prev_span) = csr_strobe_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Duplicate 'csr_strobe' (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                csr_strobe_driver = Some(&sop.span);
            }
            Op::CsrStrobeWithAddr(addr) => {
                if let Some(prev_span) = csr_strobe_driver {
                    return Err(format!(
                        "Conflict in instruction bundle at line {}:{}: Duplicate 'csr_strobe' (previously at line {}:{})",
                        sop.span.line, sop.span.col, prev_span.line, prev_span.col
                    ));
                }
                csr_strobe_driver = Some(&sop.span);

                if let Some((prev_addr, prev_span)) = csr_addr_driver
                    && prev_addr != *addr {
                        return Err(format!(
                            "Conflict in instruction bundle at line {}:{}: csr_strobe address 0x{:02X} conflicts with csr_addr 0x{:02X} at line {}:{}",
                            sop.span.line, sop.span.col, *addr, prev_addr, prev_span.line, prev_span.col
                        ));
                    }
                csr_addr_driver = Some((*addr, &sop.span));
            }
        }
    }

    if let (Some((t1, s1)), Some((t2, s2))) = (timer_start_driver, pace_wait_driver)
        && t1 != t2 {
            return Err(format!(
                "Conflict in instruction bundle at line {}:{}: Conflicting TIMER_SEL bitfield: timer{} start at line {}:{} vs pace_wait timer{} at line {}:{}",
                s2.line, s2.col, t1, s1.line, s1.col, t2, s2.line, s2.col
            ));
        }

    Ok(())
}

// ----------------------------------------------------------------------------
// Assembler Two-Pass Engine
// ----------------------------------------------------------------------------

pub struct Assembler;

impl Assembler {
    pub fn assemble_tokens(tokens: Vec<Token>) -> Result<Vec<(usize, Word64)>, String> {
        let mut parser = Parser::new(tokens);
        let stmts = parser.parse_statements()?;

        // Pass 1: Layout instructions and collect labels
        let mut current_pc: usize = 0;
        let mut labels: HashMap<String, usize> = HashMap::new();
        let mut occupied_pcs: HashMap<usize, Span> = HashMap::new();
        let mut raw_instructions: Vec<(usize, InstructionLine)> = Vec::new();

        for stmt in stmts {
            match stmt {
                Statement::Label(name, span) => {
                    if labels.contains_key(&name) {
                        return Err(format!("Duplicate label '{}' at line {}:{}", name, span.line, span.col));
                    }
                    labels.insert(name, current_pc);
                }
                Statement::Org(pc, span) => {
                    if pc > 255 {
                        return Err(format!(".org PC {} out of 8-bit address range (0..255) at line {}:{}", pc, span.line, span.col));
                    }
                    current_pc = pc;
                }
                Statement::Equ(name, val, _span) => {
                    let _ = (name, val);
                }
                Statement::Inst(inst) => {
                    if current_pc > 255 {
                        return Err(format!("PC {} exceeded microcode ROM capacity (256 words) at line {}:{}", current_pc, inst.span.line, inst.span.col));
                    }
                    if let Some(prev_span) = occupied_pcs.get(&current_pc) {
                        return Err(format!(
                            "Overlapping PC {} assigned to multiple instructions at line {}:{} (previously defined at line {}:{})",
                            current_pc, inst.span.line, inst.span.col, prev_span.line, prev_span.col
                        ));
                    }
                    occupied_pcs.insert(current_pc, inst.span.clone());
                    raw_instructions.push((current_pc, inst));
                    current_pc += 1;
                }
            }
        }

        // Sort instructions by PC for deterministic ordering
        raw_instructions.sort_by_key(|(pc, _)| *pc);

        // Pass 2: Validate bundle conflicts, resolve targets, build Word64
        let mut compiled_words: Vec<(usize, Word64)> = Vec::new();

        for (pc, inst) in &raw_instructions {
            validate_bundle(inst)?;

            let mut word = Word64::NOP;

            for sop in &inst.ops {
                match &sop.op {
                    Op::Nop => {}
                    Op::Raw(w) => {
                        word = Word64::from_u64(*w);
                    }
                    Op::Imm { val, dest } => {
                        word.imm = (*val & 0xFF) as u8;
                        word.imm_dest = *dest;
                    }
                    Op::ShiftLoad(dir) => {
                        word.shift_load = true;
                        if let Some(d) = dir {
                            word.shift_dir = *d;
                        }
                    }
                    Op::ShiftRight(amt) => {
                        word.shift_dir = false;
                        word.shift_en = true;
                        word.shift_amt = *amt & 0x1F;
                    }
                    Op::ShiftLeft(amt) => {
                        word.shift_dir = true;
                        word.shift_en = true;
                        word.shift_amt = *amt & 0x1F;
                    }
                    Op::ShiftEn => {
                        word.shift_en = true;
                    }
                    Op::CrcEn => {
                        word.crc_en = true;
                    }
                    Op::CrcReset => {
                        word.crc_reset = true;
                    }
                    Op::LineModEn => {
                        word.line_mod_en = true;
                    }
                    Op::StuffEn => {
                        word.stuff_en = true;
                    }
                    Op::StuffErrClr => {
                        word.stuff_err_clr = true;
                    }
                    Op::BranchAbs { target, cond } => {
                        let abs_target = resolve_target(target, &labels, sop.span.line, sop.span.col)?;
                        word.next_addr_sel = NextAddrSel::BranchAbs;
                        word.cond_code = *cond;
                        word.imm = (abs_target & 0xFF) as u8;
                        word.imm_dest = ImmDest::BranchAbs;
                    }
                    Op::BranchRel { target, cond } => {
                        let offset = match target {
                            TargetExpr::Offset(off) => *off as i64,
                            _ => {
                                let abs_target = resolve_target(target, &labels, sop.span.line, sop.span.col)?;
                                (abs_target as i64) - (*pc as i64)
                            }
                        };
                        if !(-32..=31).contains(&offset) {
                            return Err(format!(
                                "Branch relative target offset {} out of signed 6-bit range (-32..+31) at PC {} (line {}:{})",
                                offset, pc, sop.span.line, sop.span.col
                            ));
                        }
                        word.next_addr_sel = NextAddrSel::BranchRel;
                        word.cond_code = *cond;
                        word.branch_target = offset as i8;
                    }
                    Op::Wait(cond) => {
                        word.next_addr_sel = NextAddrSel::WaitCond;
                        word.cond_code = *cond;
                    }
                    Op::LoopLoad(target) => {
                        let count = resolve_target(target, &labels, sop.span.line, sop.span.col)?;
                        word.loop_ctrl = LoopCtrl::Load;
                        word.imm = (count & 0xFF) as u8;
                        word.imm_dest = ImmDest::LoopCount;
                    }
                    Op::LoopLoadRx(target) => {
                        word.loop_ctrl = LoopCtrl::LoadRx;
                        if let Some(target) = target {
                            let mask = resolve_target(target, &labels, sop.span.line, sop.span.col)?;
                            word.imm = (mask & 0xFF) as u8;
                            word.imm_dest = ImmDest::LoopCount;
                        } else {
                            word.imm = 0;
                            word.imm_dest = ImmDest::LoopCount;
                        }
                    }
                    Op::LoopDecrBranch(target) => {
                        let offset = match target {
                            TargetExpr::Offset(off) => *off as i64,
                            _ => {
                                let abs_target = resolve_target(target, &labels, sop.span.line, sop.span.col)?;
                                (abs_target as i64) - (*pc as i64)
                            }
                        };
                        if !(-32..=31).contains(&offset) {
                            return Err(format!(
                                "Loop decrement branch target offset {} out of range (-32..+31) at PC {} (line {}:{})",
                                offset, pc, sop.span.line, sop.span.col
                            ));
                        }
                        word.loop_ctrl = LoopCtrl::DecrBranch;
                        word.branch_target = offset as i8;
                    }
                    Op::Trap(cond) => {
                        word.next_addr_sel = NextAddrSel::TrapVec;
                        word.cond_code = *cond;
                    }
                    Op::PinOut(val) => {
                        word.pin_out = *val & 0x0F;
                    }
                    Op::PinOe(val) => {
                        word.pin_oe = *val & 0x0F;
                    }
                    Op::TimerStart { timer_sel, mode } => {
                        word.timer_start = true;
                        word.timer_sel = *timer_sel;
                        word.timer_mode = *mode;
                    }
                    Op::TimerHalt { timer_sel } => {
                        word.timer_start = true;
                        word.timer_sel = *timer_sel;
                        word.timer_mode = TimerMode::Halt;
                    }
                    Op::PaceWait(sel) => {
                        word.pace_wait = true;
                        word.timer_sel = *sel;
                    }
                    Op::TxFifoPop => {
                        word.tx_fifo_pop = true;
                    }
                    Op::RxFifoPush => {
                        word.rx_fifo_push = true;
                    }
                    Op::RxSrcSel(is_pin) => {
                        word.rx_src_sel = *is_pin;
                    }
                    Op::DmaReqTrig => {
                        word.dma_req_trig = true;
                    }
                    Op::IrqAssert => {
                        word.irq_assert = true;
                    }
                    Op::CsrStrobe => {
                        word.csr_strobe = true;
                    }
                    Op::CsrStrobeWithAddr(addr) => {
                        word.csr_strobe = true;
                        word.csr_addr = *addr & 0x7F;
                    }
                    Op::CsrAddr(addr) => {
                        word.csr_addr = *addr & 0x7F;
                    }
                    Op::CsrWrite { addr, data } => {
                        word.csr_strobe = true;
                        word.csr_addr = *addr & 0x7F;
                        word.imm = *data;
                        word.imm_dest = ImmDest::CsrData;
                    }
                }
            }

            compiled_words.push((*pc, word));
        }

        // Pass 2.5: Auto-append NOP delay slot if last instruction is a control transfer
        if let Some(&(last_pc, ref last_word)) = compiled_words.last()
            && last_word.is_control_transfer() {
                if last_pc >= 255 {
                    return Err(
                        "Fatal architectural violation: Control transfer instruction at maximum PC 255 cannot execute delay slot (PC 256 exceeds 8-bit memory space)".to_string()
                    );
                }
                compiled_words.push((last_pc + 1, Word64::NOP));
            }

        // --------------------------------------------------------------------
        // Pass 3: Strict Architectural Branch Delay-Slot Safety Enforcement
        // --------------------------------------------------------------------
        // Under SBB-03 / SBB-08, placing a branch, jump, trap, or loop branch
        // inside a branch delay slot produces undefined hardware behavior.
        for i in 0..compiled_words.len() {
            let (pc, word) = compiled_words[i];
            if word.is_control_transfer() {
                // The instruction immediately following (PC + 1) is the delay slot
                if let Some((next_pc, next_word)) = compiled_words.get(i + 1)
                    && *next_pc == pc + 1 && next_word.is_control_transfer() {
                        let span = raw_instructions.get(i + 1)
                            .map(|(_, inst)| &inst.span)
                            .unwrap_or(&raw_instructions[i].1.span);
                        return Err(format!(
                            "Fatal architectural violation: Branch instruction at PC {} (line {}:{}) is scheduled within the branch delay slot of PC {}!",
                            next_pc, span.line, span.col, pc
                        ));
                    }
            }
        }

        Ok(compiled_words)
    }
}

fn resolve_target(expr: &TargetExpr, labels: &HashMap<String, usize>, line: usize, col: usize) -> Result<usize, String> {
    match expr {
        TargetExpr::Offset(_) => Err(format!("Unexpected relative offset where target address/label expected at line {}:{}", line, col)),
        TargetExpr::Literal(val) => {
            if *val < 0 || *val > 255 {
                Err(format!("Target address {} out of 8-bit range (0..255) at line {}:{}", val, line, col))
            } else {
                Ok(*val as usize)
            }
        }
        TargetExpr::Label(name) => {
            labels.get(name).copied().ok_or_else(|| {
                format!("Unresolved label '{}' referenced at line {}:{}", name, line, col)
            })
        }
    }
}
