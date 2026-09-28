// ============================================================================
// File: compiler/proto-asm/src/lib.rs
// Description: SBB-08/09 Microcode Assembler Library Interface
// ============================================================================

pub mod isa;
pub mod lexer;
pub mod parser;
pub mod emitter;
pub mod disasm;

pub use isa::{Word64, ImmDest, NextAddrSel, CondCode, LoopCtrl, TimerMode};
pub use emitter::{Emitter, EmitFormat};
pub use disasm::disassemble_word;

/// Assembles microcode assembly source text into an indexed sequence of 64-bit VLIW instructions.
pub fn assemble(source: &str) -> Result<Vec<(usize, Word64)>, String> {
    let mut lexer = lexer::Lexer::new(source);
    let tokens = lexer.tokenize()?;
    parser::Assembler::assemble_tokens(tokens)
}

/// Disassembles a slice of 64-bit microcode words into human-readable assembly lines with trailing PC comments.
pub fn disassemble_program(words: &[u64]) -> String {
    let mut out = String::new();
    for (pc, &w) in words.iter().enumerate() {
        let dis = disasm::disassemble_word(w);
        if let Some((code, comment)) = dis.split_once("//") {
            out.push_str(&format!("{} // 0x{:02X} ({})\n", code.trim_end(), pc, comment.trim()));
        } else {
            out.push_str(&format!("{} // 0x{:02X}\n", dis, pc));
        }
    }
    out
}
