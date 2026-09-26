#!/usr/bin/env python3
"""
Generate firmware/host-bus/src/csr.rs from rtl/include/proto_pkg.sv.
Single-source promise of REQ-FR-COMP-07.
"""

import re
import sys
from pathlib import Path

def generate():
    root = Path(__file__).resolve().parent.parent
    pkg_file = root / "rtl" / "include" / "proto_pkg.sv"
    out_file = root / "firmware" / "host-bus" / "src" / "csr.rs"

    if not pkg_file.exists():
        print(f"Error: {pkg_file} not found", file=sys.stderr)
        sys.exit(1)

    text = pkg_file.read_text(encoding="utf-8")

    # Match: localparam logic [6:0] CSR_FOO = 7'hXX; // ...
    pattern = re.compile(r"localparam\s+logic\s+\[6:0\]\s+(CSR_[A-Za-z0-9_]+)\s*=\s*7'h([0-9A-Fa-f]+);\s*(?://\s*(.*))?")
    
    entries = []
    for line in text.splitlines():
        m = pattern.search(line)
        if m:
            name = m.group(1)
            addr = int(m.group(2), 16)
            comment = m.group(3).strip() if m.group(3) else ""
            entries.append((name, addr, comment))

    out = []
    out.append("//! CSR register addresses and bitfield definitions for SBB-07.")
    out.append("//! Automatically generated from rtl/include/proto_pkg.sv by scripts/gen_csr.py.")
    out.append("//! DO NOT HAND EDIT - REQ-FR-COMP-07 single-source architecture.")
    out.append("")
    out.append("#![allow(dead_code)]")
    out.append("")

    # Output constants
    for name, addr, comment in entries:
        comm_str = f" // {comment}" if comment else ""
        out.append(f"pub const {name:<26}: u8 = 0x{addr:02X};{comm_str}")

    out.append("")
    out.append("/// CSR_CORE_CTRL (0x00) Bit definitions")
    out.append("pub struct CoreCtrl;")
    out.append("impl CoreCtrl {")
    out.append("    pub const RUN: u8   = 1 << 0;")
    out.append("    pub const STEP: u8  = 1 << 1;")
    out.append("    pub const RESET: u8 = 1 << 2;")
    out.append("}")
    out.append("")
    out.append("/// CSR_CORE_STATUS (0x01) Bit definitions")
    out.append("pub struct CoreStatus;")
    out.append("impl CoreStatus {")
    out.append("    pub const HALTED: u8         = 1 << 0;")
    out.append("    pub const TRAPPED: u8        = 1 << 1;")
    out.append("    pub const ERROR: u8          = 1 << 2;")
    out.append("    pub const RX_FRAMING_ERR: u8 = 1 << 3;")
    out.append("}")
    out.append("")
    out.append("/// CSR_DMA_CTRL (0x02) Bit definitions")
    out.append("pub struct DmaCtrl;")
    out.append("impl DmaCtrl {")
    out.append("    pub const DMA_EN: u8 = 1 << 0;")
    out.append("    pub const DIR_RX: u8 = 1 << 1; // 0 = TX, 1 = RX")
    out.append("    pub const WATERMARK_MASK: u8    = 0x0C;")
    out.append("    pub const WM_NOT_FULL_EMPTY: u8 = 0x00;")
    out.append("    pub const WM_HALF: u8           = 0x04;")
    out.append("    pub const WM_NEAR: u8           = 0x08;")
    out.append("    pub const WM_EMPTY_FULL: u8     = 0x0C;")
    out.append("}")
    out.append("")
    out.append("/// CSR_DMA_STATUS (0x03) Bit definitions")
    out.append("pub struct DmaStatus;")
    out.append("impl DmaStatus {")
    out.append("    pub const TX_OCC_MASK: u8    = 0x07;")
    out.append("    pub const RX_OCC_MASK: u8    = 0x38;")
    out.append("    pub const RX_OVERRUN: u8     = 1 << 6;")
    out.append("    pub const TX_UNDERRUN: u8    = 1 << 7;")
    out.append("}")
    out.append("")
    out.append("/// CSR_IRQ_STATUS (0x05) & CSR_IRQ_MASK (0x04) Bit definitions")
    out.append("pub struct IrqFlags;")
    out.append("impl IrqFlags {")
    out.append("    pub const TX_EMPTY: u8   = 1 << 0;")
    out.append("    pub const RX_READY: u8   = 1 << 1;")
    out.append("    pub const FRAME_DONE: u8 = 1 << 2;")
    out.append("    pub const TRAP_ACK: u8   = 1 << 3;")
    out.append("    pub const UCODE_IRQ: u8  = 1 << 4;")
    out.append("}")
    out.append("")

    out_file.write_text("\n".join(out), encoding="utf-8")
    print(f"Generated {out_file} ({len(entries)} registers)")

if __name__ == "__main__":
    generate()
