// ============================================================================
// File: compiler/proto-asm/src/main.rs
// Description: SBB-08/09 Microcode Assembler CLI Tool (proto-asm)
// ============================================================================

use std::fs;
use std::io::{self, Read, Write};
use std::path::PathBuf;
use clap::{Parser, ValueEnum};
use proto_asm::{assemble, disassemble_program, Emitter, EmitFormat};

#[derive(Parser, Debug)]
#[command(author, version, about = "SBB-08 64-Bit VLIW Microcode Assembler for Jane Street Protocol Emulator ASIC")]
struct Args {
    /// Input assembly file (.pasm / .s) or binary/hex file when disassembling
    #[arg(value_name = "INPUT")]
    input: Option<PathBuf>,

    /// Output file path (defaults to stdout)
    #[arg(short, long, value_name = "FILE")]
    output: Option<PathBuf>,

    /// Output code generation format
    #[arg(short, long, value_enum, default_value_t = CliFormat::Hex)]
    format: CliFormat,

    /// Disassemble raw 64-bit hex words from input instead of assembling
    #[arg(short, long)]
    disasm: bool,
}

#[derive(Copy, Clone, PartialEq, Eq, PartialOrd, Ord, ValueEnum, Debug)]
enum CliFormat {
    Hex,
    Bin,
    Rust,
    Python,
    Json,
}

impl From<CliFormat> for EmitFormat {
    fn from(val: CliFormat) -> Self {
        match val {
            CliFormat::Hex => EmitFormat::Hex,
            CliFormat::Bin => EmitFormat::Binary,
            CliFormat::Rust => EmitFormat::Rust,
            CliFormat::Python => EmitFormat::Python,
            CliFormat::Json => EmitFormat::Json,
        }
    }
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args = Args::parse();

    // Read input content
    let input_content = match &args.input {
        Some(path) => fs::read_to_string(path)
            .map_err(|e| format!("Failed to read input file '{}': {}", path.display(), e))?,
        None => {
            let mut buf = String::new();
            io::stdin().read_to_string(&mut buf)?;
            buf
        }
    };

    if args.disasm {
        // Disassemble mode: parse lines of hex (e.g. 0x0000000000000000 or raw hex)
        let mut words = Vec::new();
        for line in input_content.lines() {
            let trimmed = line.trim();
            if trimmed.is_empty() || trimmed.starts_with("//") || trimmed.starts_with('#') {
                continue;
            }
            let hex_clean = trimmed.trim_start_matches("0x").trim_start_matches("0X");
            let val = u64::from_str_radix(hex_clean, 16)
                .map_err(|e| format!("Invalid hex value '{}': {}", trimmed, e))?;
            words.push(val);
        }

        let dis = disassemble_program(&words);
        match &args.output {
            Some(path) => fs::write(path, dis)?,
            None => io::stdout().write_all(dis.as_bytes())?,
        }
    } else {
        // Assemble mode
        let compiled = assemble(&input_content)
            .map_err(|e| format!("Assembly failed:\n{}", e))?;

        let bytes = Emitter::emit(&compiled, args.format.into())
            .map_err(|e| format!("Code generation failed:\n{}", e))?;

        match &args.output {
            Some(path) => fs::write(path, bytes)?,
            None => io::stdout().write_all(&bytes)?,
        }
    }

    Ok(())
}
