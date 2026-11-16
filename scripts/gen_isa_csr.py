#!/usr/bin/env python3
"""
scripts/gen_isa_csr.py
Generates SystemVerilog packages, Rust ISA & CSR modules, Python constants,
and OCaml ISA & CSR types from the single-source machine-readable specification
in spec/isa_csr.toml.
Single-source promise of REQ-FR-COMP-07 (Phase F3 & C1).

Usage:
  python3 scripts/gen_isa_csr.py          # Regenerates all 6 target files
  python3 scripts/gen_isa_csr.py --check  # Verifies all 6 target files match spec/isa_csr.toml
"""

import argparse
import sys
import tomllib
from pathlib import Path


def build_sv_pkg(meta: dict, ucode: dict, csrs: dict) -> str:
    sv = []
    sv.append("// ============================================================================")
    sv.append("// File: proto_pkg.sv")
    sv.append(f"// Project: {meta['project']}")
    sv.append(f"// Release: {meta['release']} — Single-Source Generated Baseline")
    sv.append(f"// Description: {meta['description']}.")
    sv.append(f"// NOTE: {meta['generated_notice']}")
    sv.append("// ============================================================================")
    sv.append("")
    sv.append("`ifndef PROTO_PKG_SV")
    sv.append("`define PROTO_PKG_SV")
    sv.append("")
    sv.append("package proto_pkg;")
    sv.append("")
    sv.append("  // --------------------------------------------------------------------------")
    sv.append("  // Microcode Instruction Width & Field Positions (64-Bit VLIW Word)")
    sv.append("  // --------------------------------------------------------------------------")
    sv.append(f"  localparam int MICROCODE_WIDTH = {ucode['width']};")
    sv.append("")
    sv.append(f"  // [{ucode['imm_msb']}:{ucode['imm_lsb']}] Immediate Operand ({ucode['imm_width']} bits)")
    sv.append(f"  localparam int IMM_MSB = {ucode['imm_msb']};")
    sv.append(f"  localparam int IMM_LSB = {ucode['imm_lsb']};")
    sv.append(f"  localparam int IMM_WIDTH = {ucode['imm_width']};")
    sv.append("")
    sv.append(f"  // [{ucode['imm_dest_msb']}:{ucode['imm_dest_lsb']}] Immediate Destination Selector (2 bits)")
    sv.append(f"  localparam int IMM_DEST_MSB = {ucode['imm_dest_msb']};")
    sv.append(f"  localparam int IMM_DEST_LSB = {ucode['imm_dest_lsb']};")
    sv.append("  typedef enum logic [1:0] {")
    imm_items = list(ucode["imm_dest"].items())
    for idx, (_k, v) in enumerate(imm_items):
        comma = "," if idx < len(imm_items) - 1 else ""
        sv.append(f"    {v['sv']:<22}= {v['code']}{comma}")
    sv.append("  } imm_dest_t;")
    sv.append("")
    sv.append("  // SBB-01 Control Bits [53:44] (10 bits)")
    sbb01 = ucode["sbb01"]
    sv.append(f"  localparam int SHIFT_DIR_BIT  = {sbb01['shift_dir_bit']['bit']}; // {sbb01['shift_dir_bit']['desc']}")
    sv.append(f"  localparam int SHIFT_EN_BIT   = {sbb01['shift_en_bit']['bit']}; // {sbb01['shift_en_bit']['desc']}")
    sv.append(f"  localparam int SHIFT_AMT_MSB  = {sbb01['shift_amt_msb']['bit']}; // {sbb01['shift_amt_msb']['desc']}")
    sv.append(f"  localparam int SHIFT_AMT_LSB  = {sbb01['shift_amt_lsb']['bit']};")
    sv.append(f"  localparam int SHIFT_LOAD_BIT = {sbb01['shift_load_bit']['bit']}; // {sbb01['shift_load_bit']['desc']}")
    sv.append(f"  localparam int CRC_EN_BIT     = {sbb01['crc_en_bit']['bit']}; // {sbb01['crc_en_bit']['desc']}")
    sv.append(f"  localparam int CRC_RESET_BIT  = {sbb01['crc_reset_bit']['bit']}; // {sbb01['crc_reset_bit']['desc']}")
    sv.append("")
    sv.append("  // SBB-02 Line Coding Bits [43:41] (3 bits)")
    sbb02 = ucode["sbb02"]
    sv.append(f"  localparam int LINE_MOD_EN_BIT   = {sbb02['line_mod_en_bit']['bit']}; // {sbb02['line_mod_en_bit']['desc']}")
    sv.append(f"  localparam int STUFF_EN_BIT      = {sbb02['stuff_en_bit']['bit']}; // {sbb02['stuff_en_bit']['desc']}")
    sv.append(f"  localparam int STUFF_ERR_CLR_BIT = {sbb02['stuff_err_clr_bit']['bit']}; // {sbb02['stuff_err_clr_bit']['desc']}")
    sv.append("")
    sv.append("  // SBB-03 Sequencer Control Bits [40:26] (15 bits)")
    sbb03 = ucode["sbb03"]
    sv.append(f"  localparam int NEXT_ADDR_MSB  = {sbb03['next_addr_msb']};")
    sv.append(f"  localparam int NEXT_ADDR_LSB  = {sbb03['next_addr_lsb']};")
    sv.append("  typedef enum logic [2:0] {")
    na_items = list(ucode["next_addr_sel"].items())
    for idx, (_k, v) in enumerate(na_items):
        comma = "," if idx < len(na_items) - 1 else ""
        sv.append(f"    {v['sv']:<16}= {v['code']}{comma}")
    sv.append("  } next_addr_sel_t;")
    sv.append("")
    sv.append("  // 4-way clock selector for TX & RX shifters")
    sv.append("  typedef enum logic [1:0] {")
    sc_items = list(ucode["shift_clk_sel"].items())
    for idx, (_k, v) in enumerate(sc_items):
        comma = "," if idx < len(sc_items) - 1 else ""
        sv.append(f"    {v['sv']:<18}= {v['code']}{comma}")
    sv.append("  } shift_clk_sel_t;")
    sv.append("")
    sv.append(f"  localparam int COND_CODE_MSB  = {sbb03['cond_code_msb']};")
    sv.append(f"  localparam int COND_CODE_LSB  = {sbb03['cond_code_lsb']};")
    sv.append("  typedef enum logic [3:0] {")
    cc_items = list(ucode["cond_code"].items())
    for idx, (_k, v) in enumerate(cc_items):
        comma = "," if idx < len(cc_items) - 1 else ""
        sv.append(f"    {v['sv']:<20}= {v['code']}{comma}")
    sv.append("  } cond_code_t;")
    sv.append("")
    sv.append(f"  localparam int LOOP_CTRL_MSB  = {sbb03['loop_ctrl_msb']};")
    sv.append(f"  localparam int LOOP_CTRL_LSB  = {sbb03['loop_ctrl_lsb']};")
    sv.append("  typedef enum logic [1:0] {")
    lc_items = list(ucode["loop_ctrl"].items())
    for idx, (_k, v) in enumerate(lc_items):
        comma = "," if idx < len(lc_items) - 1 else ""
        sv.append(f"    {v['sv']:<20}= {v['code']}{comma}")
    sv.append("  } loop_ctrl_t;")
    sv.append("")
    sv.append(f"  localparam int BRANCH_TARGET_MSB = {ucode['branch_target']['msb']};")
    sv.append(f"  localparam int BRANCH_TARGET_LSB = {ucode['branch_target']['lsb']}; // {ucode['branch_target']['desc']}")
    sv.append("")
    sv.append("  // SBB-04 I/O Matrix Bits [25:18] (8 bits)")
    sv.append(f"  localparam int PIN_OUT_MSB    = {ucode['sbb04']['pin_out_msb']}; // PIN_OUT_VAL[3:0]")
    sv.append(f"  localparam int PIN_OUT_LSB    = {ucode['sbb04']['pin_out_lsb']};")
    sv.append(f"  localparam int PIN_OE_MSB     = {ucode['sbb04']['pin_oe_msb']}; // PIN_OE_EN[3:0]")
    sv.append(f"  localparam int PIN_OE_LSB     = {ucode['sbb04']['pin_oe_lsb']};")
    sv.append("")
    sv.append("  // SBB-05 Timing Bits [17:13] (5 bits)")
    sv.append(f"  localparam int TIMER_START_BIT = {ucode['sbb05']['timer_start_bit']};")
    sv.append(f"  localparam int TIMER_SEL_BIT   = {ucode['sbb05']['timer_sel_bit']};")
    sv.append(f"  localparam int TIMER_MODE_MSB  = {ucode['sbb05']['timer_mode_msb']};")
    sv.append(f"  localparam int TIMER_MODE_LSB  = {ucode['sbb05']['timer_mode_lsb']};")
    sv.append(f"  localparam int PACE_WAIT_BIT   = {ucode['sbb05']['pace_wait_bit']};")
    sv.append("")
    sv.append("  typedef enum logic [1:0] {")
    tm_items = list(ucode["timer_mode"].items())
    for idx, (_k, v) in enumerate(tm_items):
        comma = "," if idx < len(tm_items) - 1 else ""
        sv.append(f"    {v['sv']:<20}= {v['code']}{comma}")
    sv.append("  } timer_mode_t;")
    sv.append("")
    sv.append("  typedef enum logic [1:0] {")
    tt_items = list(ucode["timestamp_trig"].items())
    for idx, (_k, v) in enumerate(tt_items):
        comma = "," if idx < len(tt_items) - 1 else ""
        sv.append(f"    {v['sv']:<20}= {v['code']}{comma}")
    sv.append("  } timestamp_trig_t;")
    sv.append("")
    sv.append("  // SBB-06 FIFO Bits [12:10] (3 bits)")
    sv.append(f"  localparam int TX_FIFO_POP_BIT  = {ucode['sbb06']['tx_fifo_pop_bit']['bit']};")
    sv.append(f"  localparam int RX_FIFO_PUSH_BIT = {ucode['sbb06']['rx_fifo_push_bit']['bit']};")
    sv.append(f"  localparam int RX_SRC_SEL_BIT   = {ucode['sbb06']['rx_src_sel_bit']['bit']};")
    sv.append("")
    sv.append("  // SBB-07 Host Bridge / CSR Bits [9:0] (10 bits)")
    sv.append(f"  localparam int DMA_REQ_TRIG_BIT = {ucode['sbb07']['dma_req_trig_bit']['bit']};")
    sv.append(f"  localparam int IRQ_ASSERT_BIT   = {ucode['sbb07']['irq_assert_bit']['bit']};")
    sv.append(f"  localparam int CSR_STROBE_BIT   = {ucode['sbb07']['csr_strobe_bit']['bit']};")
    sv.append(f"  localparam int CSR_ADDR_MSB     = {ucode['sbb07']['csr_addr_msb']};")
    sv.append(f"  localparam int CSR_ADDR_LSB     = {ucode['sbb07']['csr_addr_lsb']}; // 7-bit CSR address [6:0] -> 128 byte CSRs")
    sv.append("")
    sv.append("  // --------------------------------------------------------------------------")
    sv.append("  // Flat 128-Byte CSR Address Map (0x00 - 0x7F) - Authoritative SBB-07 §4")
    sv.append("  // --------------------------------------------------------------------------")
    for name, cinfo in csrs.items():
        addr = cinfo["addr"]
        desc = cinfo.get("desc", "")
        comm_str = f" // {desc}" if desc else ""
        sv.append(f"  localparam logic [6:0] {name:<22} = 7'h{addr:02X};{comm_str}")
    sv.append("")
    sv.append("endpackage : proto_pkg")
    sv.append("")
    sv.append("`endif // PROTO_PKG_SV")
    sv.append("")
    return "\n".join(sv)


def build_isa_rs(meta: dict, ucode: dict, csrs: dict) -> str:
    sbb01 = ucode["sbb01"]
    sbb02 = ucode["sbb02"]
    sbb03 = ucode["sbb03"]
    sbb04 = ucode["sbb04"]
    sbb05 = ucode["sbb05"]
    sbb06 = ucode["sbb06"]
    sbb07 = ucode["sbb07"]

    rs = []
    rs.append("// ============================================================================")
    rs.append("// File: compiler/proto-asm/src/isa.rs")
    rs.append(f"// Project: {meta['project']}")
    rs.append(f"// Release: {meta['release']} — Single-Source Generated Baseline")
    rs.append("// Description: SBB-08 64-Bit Horizontal VLIW Microcode ISA Data Types & Enums")
    rs.append(f"// NOTE: {meta['generated_notice']}")
    rs.append("// ============================================================================")
    rs.append("")
    rs.append("use serde::{Deserialize, Serialize};")
    rs.append("")

    # 1. ImmDest enum
    rs.append("#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]")
    rs.append("#[repr(u8)]")
    rs.append("pub enum ImmDest {")
    for idx, (_k, v) in enumerate(ucode["imm_dest"].items()):
        if idx == 0:
            rs.append("    #[default]")
        rs.append(f"    {v['name']} = 0b{v['value']:02b},")
    rs.append("}")
    rs.append("")
    rs.append("impl ImmDest {")
    rs.append("    pub fn from_u8(val: u8) -> Self {")
    rs.append("        match val & 0x03 {")
    for _k, v in ucode["imm_dest"].items():
        rs.append(f"            0b{v['value']:02b} => ImmDest::{v['name']},")
    rs.append("            _ => unreachable!(),")
    rs.append("        }")
    rs.append("    }")
    rs.append("}")
    rs.append("")

    # 2. NextAddrSel enum (3-bit: populate defined + Reserved6/Reserved7)
    na_by_val = {v["value"]: v["name"] for v in ucode["next_addr_sel"].values()}
    for val in range(8):
        if val not in na_by_val:
            na_by_val[val] = f"Reserved{val}"
    rs.append("#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]")
    rs.append("#[repr(u8)]")
    rs.append("pub enum NextAddrSel {")
    for val in range(8):
        if val == 0:
            rs.append("    #[default]")
        rs.append(f"    {na_by_val[val]} = 0b{val:03b},")
    rs.append("}")
    rs.append("")
    rs.append("impl NextAddrSel {")
    rs.append("    pub fn from_u8(val: u8) -> Self {")
    rs.append("        match val & 0x07 {")
    for val in range(8):
        rs.append(f"            0b{val:03b} => NextAddrSel::{na_by_val[val]},")
    rs.append("            _ => unreachable!(),")
    rs.append("        }")
    rs.append("    }")
    rs.append("}")
    rs.append("")

    # 3. CondCode enum
    rs.append("#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]")
    rs.append("#[repr(u8)]")
    rs.append("pub enum CondCode {")
    for idx, (_k, v) in enumerate(ucode["cond_code"].items()):
        if idx == 0:
            rs.append("    #[default]")
        rs.append(f"    {v['name']} = 0x{v['value']:X},")
    rs.append("}")
    rs.append("")
    rs.append("impl CondCode {")
    rs.append("    pub fn from_u8(val: u8) -> Self {")
    rs.append("        match val & 0x0F {")
    for _k, v in ucode["cond_code"].items():
        rs.append(f"            0x{v['value']:X} => CondCode::{v['name']},")
    rs.append("            _ => unreachable!(),")
    rs.append("        }")
    rs.append("    }")
    rs.append("}")
    rs.append("")

    # 4. LoopCtrl enum
    rs.append("#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]")
    rs.append("#[repr(u8)]")
    rs.append("pub enum LoopCtrl {")
    for idx, (_k, v) in enumerate(ucode["loop_ctrl"].items()):
        if idx == 0:
            rs.append("    #[default]")
        rs.append(f"    {v['name']} = 0b{v['value']:02b},")
    rs.append("}")
    rs.append("")
    rs.append("impl LoopCtrl {")
    rs.append("    pub fn from_u8(val: u8) -> Self {")
    rs.append("        match val & 0x03 {")
    for _k, v in ucode["loop_ctrl"].items():
        rs.append(f"            0b{v['value']:02b} => LoopCtrl::{v['name']},")
    rs.append("            _ => unreachable!(),")
    rs.append("        }")
    rs.append("    }")
    rs.append("}")
    rs.append("")

    # 5. TimerMode enum
    rs.append("#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]")
    rs.append("#[repr(u8)]")
    rs.append("pub enum TimerMode {")
    for idx, (_k, v) in enumerate(ucode["timer_mode"].items()):
        if idx == 0:
            rs.append("    #[default]")
        rs.append(f"    {v['name']} = 0b{v['value']:02b},")
    rs.append("}")
    rs.append("")
    rs.append("impl TimerMode {")
    rs.append("    pub fn from_u8(val: u8) -> Self {")
    rs.append("        match val & 0x03 {")
    for _k, v in ucode["timer_mode"].items():
        rs.append(f"            0b{v['value']:02b} => TimerMode::{v['name']},")
    rs.append("            _ => unreachable!(),")
    rs.append("        }")
    rs.append("    }")
    rs.append("}")
    rs.append("")

    # 6. Word64 struct & bit packing / unpacking from spec bit positions
    imm_lsb = ucode["imm_lsb"]
    imm_dest_lsb = ucode["imm_dest_lsb"]
    shift_dir_bit = sbb01["shift_dir_bit"]["bit"]
    shift_en_bit = sbb01["shift_en_bit"]["bit"]
    shift_amt_lsb = sbb01["shift_amt_lsb"]["bit"]
    shift_load_bit = sbb01["shift_load_bit"]["bit"]
    crc_en_bit = sbb01["crc_en_bit"]["bit"]
    crc_reset_bit = sbb01["crc_reset_bit"]["bit"]
    line_mod_en_bit = sbb02["line_mod_en_bit"]["bit"]
    stuff_en_bit = sbb02["stuff_en_bit"]["bit"]
    stuff_err_clr_bit = sbb02["stuff_err_clr_bit"]["bit"]
    next_addr_lsb = sbb03["next_addr_lsb"]
    cond_code_lsb = sbb03["cond_code_lsb"]
    loop_ctrl_lsb = sbb03["loop_ctrl_lsb"]
    branch_target_lsb = ucode["branch_target"]["lsb"]
    pin_out_lsb = sbb04["pin_out_lsb"]
    pin_oe_lsb = sbb04["pin_oe_lsb"]
    timer_start_bit = sbb05["timer_start_bit"]
    timer_sel_bit = sbb05["timer_sel_bit"]
    timer_mode_lsb = sbb05["timer_mode_lsb"]
    pace_wait_bit = sbb05["pace_wait_bit"]
    tx_fifo_pop_bit = sbb06["tx_fifo_pop_bit"]["bit"]
    rx_fifo_push_bit = sbb06["rx_fifo_push_bit"]["bit"]
    rx_src_sel_bit = sbb06["rx_src_sel_bit"]["bit"]
    dma_req_trig_bit = sbb07["dma_req_trig_bit"]["bit"]
    irq_assert_bit = sbb07["irq_assert_bit"]["bit"]
    csr_strobe_bit = sbb07["csr_strobe_bit"]["bit"]

    rs.append("#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]")
    rs.append("pub struct Word64 {")
    rs.append(f"    // [{ucode['imm_msb']}:{imm_lsb}] Immediate Operand ({ucode['imm_width']} bits)")
    rs.append("    pub imm: u8,")
    rs.append(f"    // [{ucode['imm_dest_msb']}:{imm_dest_lsb}] Immediate Destination Selector (2 bits)")
    rs.append("    pub imm_dest: ImmDest,")
    rs.append("")
    rs.append(f"    // SBB-01 Control Bits [{shift_dir_bit}:{crc_reset_bit}]")
    rs.append(f"    pub shift_dir: bool, // bit {shift_dir_bit}: 0 = Right, 1 = Left")
    rs.append(f"    pub shift_en: bool,  // bit {shift_en_bit}")
    rs.append(f"    pub shift_amt: u8,   // bits {sbb01['shift_amt_msb']['bit']}:{shift_amt_lsb} (5 bits)")
    rs.append(f"    pub shift_load: bool,// bit {shift_load_bit}")
    rs.append(f"    pub crc_en: bool,    // bit {crc_en_bit}")
    rs.append(f"    pub crc_reset: bool, // bit {crc_reset_bit}")
    rs.append("")
    rs.append(f"    // SBB-02 Line Coding Bits [{line_mod_en_bit}:{stuff_err_clr_bit}]")
    rs.append(f"    pub line_mod_en: bool,   // bit {line_mod_en_bit}")
    rs.append(f"    pub stuff_en: bool,      // bit {stuff_en_bit}")
    rs.append(f"    pub stuff_err_clr: bool, // bit {stuff_err_clr_bit}")
    rs.append("")
    rs.append(f"    // SBB-03 Sequencer Control Bits [{sbb03['next_addr_msb']}:{branch_target_lsb}]")
    rs.append(f"    pub next_addr_sel: NextAddrSel, // bits {sbb03['next_addr_msb']}:{next_addr_lsb} (3 bits)")
    rs.append(f"    pub cond_code: CondCode,        // bits {sbb03['cond_code_msb']}:{cond_code_lsb} (4 bits)")
    rs.append(f"    pub loop_ctrl: LoopCtrl,        // bits {sbb03['loop_ctrl_msb']}:{loop_ctrl_lsb} (2 bits)")
    rs.append(f"    pub branch_target: i8,          // bits {ucode['branch_target']['msb']}:{branch_target_lsb} (6-bit signed: -32..+31)")
    rs.append("")
    rs.append(f"    // SBB-04 I/O Matrix Bits [{sbb04['pin_out_msb']}:{pin_oe_lsb}]")
    rs.append(f"    pub pin_out: u8, // bits {sbb04['pin_out_msb']}:{pin_out_lsb} (4 bits)")
    rs.append(f"    pub pin_oe: u8,  // bits {sbb04['pin_oe_msb']}:{pin_oe_lsb} (4 bits)")
    rs.append("")
    rs.append(f"    // SBB-05 Timing Bits [{timer_start_bit}:{pace_wait_bit}]")
    rs.append(f"    pub timer_start: bool,     // bit {timer_start_bit}")
    rs.append(f"    pub timer_sel: u8,         // bit {timer_sel_bit}: 0 = Timer0, 1 = Timer1")
    rs.append(f"    pub timer_mode: TimerMode, // bits {sbb05['timer_mode_msb']}:{timer_mode_lsb} (2 bits)")
    rs.append(f"    pub pace_wait: bool,       // bit {pace_wait_bit}")
    rs.append("")
    rs.append(f"    // SBB-06 FIFO Bits [{tx_fifo_pop_bit}:{rx_src_sel_bit}]")
    rs.append(f"    pub tx_fifo_pop: bool,  // bit {tx_fifo_pop_bit}")
    rs.append(f"    pub rx_fifo_push: bool, // bit {rx_fifo_push_bit}")
    rs.append(f"    pub rx_src_sel: bool,   // bit {rx_src_sel_bit}: 0 = Deserializer, 1 = Direct Pin")
    rs.append("")
    rs.append(f"    // SBB-07 Host Bridge / CSR Bits [{dma_req_trig_bit}:{sbb07['csr_addr_lsb']}]")
    rs.append(f"    pub dma_req_trig: bool, // bit {dma_req_trig_bit}")
    rs.append(f"    pub irq_assert: bool,   // bit {irq_assert_bit}")
    rs.append(f"    pub csr_strobe: bool,   // bit {csr_strobe_bit}")
    rs.append(f"    pub csr_addr: u8,       // bits {sbb07['csr_addr_msb']}:{sbb07['csr_addr_lsb']} (7 bits, 0x00..0x7F)")
    rs.append("}")
    rs.append("")
    rs.append("impl Word64 {")
    rs.append("    pub const NOP: Word64 = Word64 {")
    rs.append("        imm: 0,")
    rs.append("        imm_dest: ImmDest::LoopCount,")
    rs.append("        shift_dir: false,")
    rs.append("        shift_en: false,")
    rs.append("        shift_amt: 0,")
    rs.append("        shift_load: false,")
    rs.append("        crc_en: false,")
    rs.append("        crc_reset: false,")
    rs.append("        line_mod_en: false,")
    rs.append("        stuff_en: false,")
    rs.append("        stuff_err_clr: false,")
    rs.append("        next_addr_sel: NextAddrSel::PcPlus1,")
    rs.append("        cond_code: CondCode::Always,")
    rs.append("        loop_ctrl: LoopCtrl::Nop,")
    rs.append("        branch_target: 0,")
    rs.append("        pin_out: 0,")
    rs.append("        pin_oe: 0,")
    rs.append("        timer_start: false,")
    rs.append("        timer_sel: 0,")
    rs.append("        timer_mode: TimerMode::OneShot,")
    rs.append("        pace_wait: false,")
    rs.append("        tx_fifo_pop: false,")
    rs.append("        rx_fifo_push: false,")
    rs.append("        rx_src_sel: false,")
    rs.append("        dma_req_trig: false,")
    rs.append("        irq_assert: false,")
    rs.append("        csr_strobe: false,")
    rs.append("        csr_addr: 0,")
    rs.append("    };")
    rs.append("")
    rs.append("    /// Converts this high-level struct into the exact 64-bit microcode word.")
    rs.append("    pub fn to_u64(&self) -> u64 {")
    rs.append("        let mut w: u64 = 0;")
    rs.append("")
    rs.append(f"        // [{ucode['imm_msb']}:{imm_lsb}] IMM")
    rs.append(f"        w |= ((self.imm as u64) & 0xFF) << {imm_lsb};")
    rs.append(f"        // [{ucode['imm_dest_msb']}:{imm_dest_lsb}] IMM_DEST")
    rs.append(f"        w |= ((self.imm_dest as u64) & 0x03) << {imm_dest_lsb};")
    rs.append("")
    rs.append(f"        // SBB-01 [{shift_dir_bit}:{crc_reset_bit}]")
    rs.append(f"        if self.shift_dir {{ w |= 1 << {shift_dir_bit}; }}")
    rs.append(f"        if self.shift_en {{ w |= 1 << {shift_en_bit}; }}")
    rs.append(f"        w |= ((self.shift_amt as u64) & 0x1F) << {shift_amt_lsb};")
    rs.append(f"        if self.shift_load {{ w |= 1 << {shift_load_bit}; }}")
    rs.append(f"        if self.crc_en {{ w |= 1 << {crc_en_bit}; }}")
    rs.append(f"        if self.crc_reset {{ w |= 1 << {crc_reset_bit}; }}")
    rs.append("")
    rs.append(f"        // SBB-02 [{line_mod_en_bit}:{stuff_err_clr_bit}]")
    rs.append(f"        if self.line_mod_en {{ w |= 1 << {line_mod_en_bit}; }}")
    rs.append(f"        if self.stuff_en {{ w |= 1 << {stuff_en_bit}; }}")
    rs.append(f"        if self.stuff_err_clr {{ w |= 1 << {stuff_err_clr_bit}; }}")
    rs.append("")
    rs.append(f"        // SBB-03 [{sbb03['next_addr_msb']}:{branch_target_lsb}]")
    rs.append(f"        w |= ((self.next_addr_sel as u64) & 0x07) << {next_addr_lsb};")
    rs.append(f"        w |= ((self.cond_code as u64) & 0x0F) << {cond_code_lsb};")
    rs.append(f"        w |= ((self.loop_ctrl as u64) & 0x03) << {loop_ctrl_lsb};")
    rs.append("        let branch_offset_6bit = (self.branch_target as u64) & 0x3F;")
    rs.append(f"        w |= branch_offset_6bit << {branch_target_lsb};")
    rs.append("")
    rs.append(f"        // SBB-04 [{sbb04['pin_out_msb']}:{pin_oe_lsb}]")
    rs.append(f"        w |= ((self.pin_out as u64) & 0x0F) << {pin_out_lsb};")
    rs.append(f"        w |= ((self.pin_oe as u64) & 0x0F) << {pin_oe_lsb};")
    rs.append("")
    rs.append(f"        // SBB-05 [{timer_start_bit}:{pace_wait_bit}]")
    rs.append(f"        if self.timer_start {{ w |= 1 << {timer_start_bit}; }}")
    rs.append(f"        w |= ((self.timer_sel as u64) & 0x01) << {timer_sel_bit};")
    rs.append(f"        w |= ((self.timer_mode as u64) & 0x03) << {timer_mode_lsb};")
    rs.append(f"        if self.pace_wait {{ w |= 1 << {pace_wait_bit}; }}")
    rs.append("")
    rs.append(f"        // SBB-06 [{tx_fifo_pop_bit}:{rx_src_sel_bit}]")
    rs.append(f"        if self.tx_fifo_pop {{ w |= 1 << {tx_fifo_pop_bit}; }}")
    rs.append(f"        if self.rx_fifo_push {{ w |= 1 << {rx_fifo_push_bit}; }}")
    rs.append(f"        if self.rx_src_sel {{ w |= 1 << {rx_src_sel_bit}; }}")
    rs.append("")
    rs.append(f"        // SBB-07 [{dma_req_trig_bit}:{sbb07['csr_addr_lsb']}]")
    rs.append(f"        if self.dma_req_trig {{ w |= 1 << {dma_req_trig_bit}; }}")
    rs.append(f"        if self.irq_assert {{ w |= 1 << {irq_assert_bit}; }}")
    rs.append(f"        if self.csr_strobe {{ w |= 1 << {csr_strobe_bit}; }}")
    rs.append("        w |= (self.csr_addr as u64) & 0x7F;")
    rs.append("")
    rs.append("        w")
    rs.append("    }")
    rs.append("")
    rs.append("    /// Disassembles an encoded 64-bit integer into this structured format.")
    rs.append("    pub fn from_u64(w: u64) -> Self {")
    rs.append("        // Sign-extend 6-bit branch target")
    rs.append(f"        let raw_branch = ((w >> {branch_target_lsb}) & 0x3F) as u8;")
    rs.append("        let branch_target = if raw_branch & 0x20 != 0 {")
    rs.append("            (raw_branch | 0xC0) as i8")
    rs.append("        } else {")
    rs.append("            raw_branch as i8")
    rs.append("        };")
    rs.append("")
    rs.append("        Word64 {")
    rs.append(f"            imm: ((w >> {imm_lsb}) & 0xFF) as u8,")
    rs.append(f"            imm_dest: ImmDest::from_u8(((w >> {imm_dest_lsb}) & 0x03) as u8),")
    rs.append(f"            shift_dir: (w & (1 << {shift_dir_bit})) != 0,")
    rs.append(f"            shift_en: (w & (1 << {shift_en_bit})) != 0,")
    rs.append(f"            shift_amt: ((w >> {shift_amt_lsb}) & 0x1F) as u8,")
    rs.append(f"            shift_load: (w & (1 << {shift_load_bit})) != 0,")
    rs.append(f"            crc_en: (w & (1 << {crc_en_bit})) != 0,")
    rs.append(f"            crc_reset: (w & (1 << {crc_reset_bit})) != 0,")
    rs.append(f"            line_mod_en: (w & (1 << {line_mod_en_bit})) != 0,")
    rs.append(f"            stuff_en: (w & (1 << {stuff_en_bit})) != 0,")
    rs.append(f"            stuff_err_clr: (w & (1 << {stuff_err_clr_bit})) != 0,")
    rs.append(f"            next_addr_sel: NextAddrSel::from_u8(((w >> {next_addr_lsb}) & 0x07) as u8),")
    rs.append(f"            cond_code: CondCode::from_u8(((w >> {cond_code_lsb}) & 0x0F) as u8),")
    rs.append(f"            loop_ctrl: LoopCtrl::from_u8(((w >> {loop_ctrl_lsb}) & 0x03) as u8),")
    rs.append("            branch_target,")
    rs.append(f"            pin_out: ((w >> {pin_out_lsb}) & 0x0F) as u8,")
    rs.append(f"            pin_oe: ((w >> {pin_oe_lsb}) & 0x0F) as u8,")
    rs.append(f"            timer_start: (w & (1 << {timer_start_bit})) != 0,")
    rs.append(f"            timer_sel: ((w >> {timer_sel_bit}) & 0x01) as u8,")
    rs.append(f"            timer_mode: TimerMode::from_u8(((w >> {timer_mode_lsb}) & 0x03) as u8),")
    rs.append(f"            pace_wait: (w & (1 << {pace_wait_bit})) != 0,")
    rs.append(f"            tx_fifo_pop: (w & (1 << {tx_fifo_pop_bit})) != 0,")
    rs.append(f"            rx_fifo_push: (w & (1 << {rx_fifo_push_bit})) != 0,")
    rs.append(f"            rx_src_sel: (w & (1 << {rx_src_sel_bit})) != 0,")
    rs.append(f"            dma_req_trig: (w & (1 << {dma_req_trig_bit})) != 0,")
    rs.append(f"            irq_assert: (w & (1 << {irq_assert_bit})) != 0,")
    rs.append(f"            csr_strobe: (w & (1 << {csr_strobe_bit})) != 0,")
    rs.append("            csr_addr: (w & 0x7F) as u8,")
    rs.append("        }")
    rs.append("    }")
    rs.append("")
    rs.append("    /// Returns true if this instruction alters sequential control flow (a branch, jump, trap, or loop branch).")
    rs.append("    /// Used for strict compile-time branch delay-slot enforcement.")
    rs.append("    pub fn is_control_transfer(&self) -> bool {")
    rs.append("        match self.next_addr_sel {")
    rs.append("            NextAddrSel::BranchRel | NextAddrSel::BranchAbs | NextAddrSel::LoopRet | NextAddrSel::TrapVec => true,")
    rs.append("            NextAddrSel::PcPlus1 | NextAddrSel::WaitCond | NextAddrSel::Reserved6 | NextAddrSel::Reserved7 => self.loop_ctrl == LoopCtrl::DecrBranch,")
    rs.append("        }")
    rs.append("    }")
    rs.append("}")
    rs.append("")
    rs.append("/// Architectural CSR address constants generated from `spec/isa_csr.toml`.")
    rs.append("#[allow(dead_code)]")
    rs.append("pub mod csr_addrs {")
    for name, cinfo in csrs.items():
        addr = cinfo["addr"]
        desc = cinfo.get("desc", "")
        comm_str = f" // {desc}" if desc else ""
        rs.append(f"    pub const {name:<26}: u8 = 0x{addr:02X};{comm_str}")
    rs.append("}")
    rs.append("")
    return "\n".join(rs)


def build_csr_rs(csrs: dict, bitfields: dict) -> str:
    rs = []
    rs.append("//! CSR register addresses and bitfield definitions for SBB-07.")
    rs.append("//! Automatically generated from spec/isa_csr.toml by scripts/gen_isa_csr.py.")
    rs.append("//! DO NOT HAND EDIT - REQ-FR-COMP-07 single-source architecture.")
    rs.append("")
    rs.append("#![allow(dead_code)]")
    rs.append("")
    for name, cinfo in csrs.items():
        addr = cinfo["addr"]
        desc = cinfo.get("desc", "")
        comm_str = f" // {desc}" if desc else ""
        rs.append(f"pub const {name:<26}: u8 = 0x{addr:02X};{comm_str}")
    rs.append("")

    for bf_name, fields in bitfields.items():
        csr_name = fields.get("csr", "")
        rs.append(f"/// {bf_name} ({csr_name}) Bit definitions")
        rs.append(f"pub struct {bf_name};")
        rs.append(f"impl {bf_name} {{")
        for f_key, f_val in fields.items():
            if f_key == "csr":
                continue
            desc = f_val.get("desc", "")
            desc_str = f" // {desc}" if desc else ""
            if "bit" in f_val:
                rs.append(f"    pub const {f_key:<20}: u8 = 1 << {f_val['bit']};{desc_str}")
            elif "mask" in f_val:
                rs.append(f"    pub const {f_key:<20}: u8 = 0x{f_val['mask']:02X};{desc_str}")
            elif "val" in f_val:
                rs.append(f"    pub const {f_key:<20}: u8 = 0x{f_val['val']:02X};{desc_str}")
        rs.append("}")
        rs.append("")
    return "\n".join(rs)


def build_py_constants(ucode: dict, csrs: dict) -> str:
    py = []
    py.append("#!/usr/bin/env python3")
    py.append('"""')
    py.append("proto_constants.py")
    py.append("Auto-generated from spec/isa_csr.toml by scripts/gen_isa_csr.py.")
    py.append("DO NOT HAND EDIT.")
    py.append('"""')
    py.append("")
    py.append("# CSR Register Addresses")
    for name, cinfo in csrs.items():
        addr = cinfo["addr"]
        desc = cinfo.get("desc", "")
        comm_str = f" # {desc}" if desc else ""
        py.append(f"{name:<26} = 0x{addr:02X}{comm_str}")
    py.append("")
    py.append("# Microcode Condition Codes")
    for k, v in ucode["cond_code"].items():
        py.append(f"{k:<26} = 0x{v['value']:X} # {v['desc']}")
    py.append("")
    py.append("# Microcode Next Address Selectors")
    for k, v in ucode["next_addr_sel"].items():
        py.append(f"{k:<26} = 0x{v['value']:X} # {v['desc']}")
    py.append("")
    py.append("# Microcode Shift Clock Selectors")
    for k, v in ucode["shift_clk_sel"].items():
        py.append(f"{k:<26} = 0x{v['value']:X} # {v['desc']}")
    py.append("")
    py.append("# Microcode Loop Controls")
    for k, v in ucode["loop_ctrl"].items():
        py.append(f"{k:<26} = 0x{v['value']:X} # {v['desc']}")
    py.append("")
    return "\n".join(py)


def build_isa_csr_ml(meta: dict, ucode: dict, csrs: dict, bitfields: dict) -> str:
    ml = []
    ml.append("(* ============================================================================ *)")
    ml.append("(* File: compiler/proto-dsl/lib/isa_csr.ml                                      *)")
    ml.append(f"(* Project: {meta['project']:<67} *)")
    ml.append(f"(* Release: {meta['release']} — Single-Source Generated Baseline{'':<30} *)")
    ml.append(f"(* NOTE: {meta['generated_notice']:<70} *)")
    ml.append("(* ============================================================================ *)")
    ml.append("")
    ml.append(f"let microcode_width = {ucode['width']}")
    ml.append("")

    # 1. imm_dest
    ml.append("type imm_dest =")
    for _k, v in ucode["imm_dest"].items():
        ml.append(f"  | {v['name']} (* {v['desc']} *)")
    ml.append("")
    ml.append("let imm_dest_to_int = function")
    for _k, v in ucode["imm_dest"].items():
        ml.append(f"  | {v['name']} -> {v['value']}")
    ml.append("")

    # 2. next_addr_sel
    ml.append("type next_addr_sel =")
    for _k, v in ucode["next_addr_sel"].items():
        ml.append(f"  | {v['name']} (* {v['desc']} *)")
    ml.append("")
    ml.append("let next_addr_sel_to_int = function")
    for _k, v in ucode["next_addr_sel"].items():
        ml.append(f"  | {v['name']} -> {v['value']}")
    ml.append("")

    # 3. shift_clk_sel
    ml.append("type shift_clk_sel =")
    for _k, v in ucode["shift_clk_sel"].items():
        ml.append(f"  | {v['name']} (* {v['desc']} *)")
    ml.append("")
    ml.append("let shift_clk_sel_to_int = function")
    for _k, v in ucode["shift_clk_sel"].items():
        ml.append(f"  | {v['name']} -> {v['value']}")
    ml.append("")

    # 4. cond_code
    ml.append("type cond_code =")
    for _k, v in ucode["cond_code"].items():
        ml.append(f"  | {v['name']} (* 0x{v['value']:X}: {v['desc']} *)")
    ml.append("")
    ml.append("let cond_code_to_int = function")
    for _k, v in ucode["cond_code"].items():
        ml.append(f"  | {v['name']} -> 0x{v['value']:X}")
    ml.append("")
    ml.append("let cond_code_to_pasm = function")
    for k, v in ucode["cond_code"].items():
        pasm_kw = k.removeprefix("COND_").lower()
        ml.append(f'  | {v["name"]} -> "{pasm_kw}"')
    ml.append("")
    ml.append("let is_single_cycle_strobe = function")
    ml.append("  | Timer0Zero | Timer1Zero -> true")
    ml.append("  | _ -> false")
    ml.append("")

    # 5. loop_ctrl
    ml.append("type loop_ctrl =")
    for _k, v in ucode["loop_ctrl"].items():
        ml.append(f"  | {v['name']} (* {v['desc']} *)")
    ml.append("")
    ml.append("let loop_ctrl_to_int = function")
    for _k, v in ucode["loop_ctrl"].items():
        ml.append(f"  | {v['name']} -> {v['value']}")
    ml.append("")

    # 6. timer_mode
    ml.append("type timer_mode =")
    for _k, v in ucode["timer_mode"].items():
        ml.append(f"  | {v['name']} (* {v['desc']} *)")
    ml.append("")
    ml.append("let timer_mode_to_int = function")
    for _k, v in ucode["timer_mode"].items():
        ml.append(f"  | {v['name']} -> {v['value']}")
    ml.append("")
    ml.append("let timer_mode_to_pasm = function")
    for k, v in ucode["timer_mode"].items():
        pasm_kw = k.removeprefix("TIMER_MODE_").lower()
        ml.append(f'  | {v["name"]} -> "{pasm_kw}"')
    ml.append("")

    # 7. timestamp_trig
    ml.append("type timestamp_trig =")
    for _k, v in ucode["timestamp_trig"].items():
        ml.append(f"  | {v['name']} (* {v['desc']} *)")
    ml.append("")
    ml.append("let timestamp_trig_to_int = function")
    for _k, v in ucode["timestamp_trig"].items():
        ml.append(f"  | {v['name']} -> {v['value']}")
    ml.append("")

    # 8. CSR access & CSR enum
    ml.append("type csr_access = RW | RO | W1C | WO")
    ml.append("")
    ml.append("type csr =")
    for name, cinfo in csrs.items():
        addr = cinfo["addr"]
        desc = cinfo.get("desc", "")
        ml.append(f"  | {name} (* 0x{addr:02X}: {desc} *)")
    ml.append("")
    ml.append("let csr_addr = function")
    for name, cinfo in csrs.items():
        ml.append(f"  | {name} -> 0x{cinfo['addr']:02X}")
    ml.append("")
    ml.append("let csr_name = function")
    for name in csrs.keys():
        ml.append(f'  | {name} -> "{name}"')
    ml.append("")
    ml.append("let csr_access = function")
    for name, cinfo in csrs.items():
        acc = cinfo.get("access", "RW")
        ml.append(f"  | {name} -> {acc}")
    ml.append("")
    ml.append("let csr_of_addr = function")
    for name, cinfo in csrs.items():
        ml.append(f"  | 0x{cinfo['addr']:02X} -> Some {name}")
    ml.append("  | _ -> None")
    ml.append("")
    ml.append("let all_csrs = [")
    for name in csrs.keys():
        ml.append(f"  {name};")
    ml.append("]")
    ml.append("")

    # 9. Named bitfield submodules
    for bf_name, fields in bitfields.items():
        csr_name = fields.get("csr", "")
        ml.append(f"module {bf_name} = struct")
        if csr_name:
            ml.append(f"  let csr = {csr_name}")
        for f_key, f_val in fields.items():
            if f_key == "csr":
                continue
            val_name = f_key.lower()
            if "bit" in f_val:
                ml.append(f"  let {val_name} = 1 lsl {f_val['bit']}")
            elif "mask" in f_val:
                ml.append(f"  let {val_name} = 0x{f_val['mask']:02X}")
            elif "val" in f_val:
                ml.append(f"  let {val_name} = 0x{f_val['val']:02X}")
        ml.append("end")
        ml.append("")

    return "\n".join(ml)


def generate(check_only: bool = False) -> int:
    root = Path(__file__).resolve().parent.parent
    toml_path = root / "spec" / "isa_csr.toml"

    if not toml_path.exists():
        print(f"Error: {toml_path} not found", file=sys.stderr)
        return 1

    with open(toml_path, "rb") as f:
        spec = tomllib.load(f)

    meta = spec["meta"]
    ucode = spec["microcode"]
    csrs = spec["csr"]
    bitfields = spec.get("bitfields", {})

    sv_text = build_sv_pkg(meta, ucode, csrs)
    isa_rs_text = build_isa_rs(meta, ucode, csrs)
    csr_rs_text = build_csr_rs(csrs, bitfields)
    py_text = build_py_constants(ucode, csrs)
    ml_text = build_isa_csr_ml(meta, ucode, csrs, bitfields)

    targets = [
        (root / "rtl" / "include" / "proto_pkg.sv", sv_text),
        (root / "tinytapeout" / "src" / "proto_pkg.sv", sv_text),
        (root / "compiler" / "proto-asm" / "src" / "isa.rs", isa_rs_text),
        (root / "firmware" / "host-bus" / "src" / "csr.rs", csr_rs_text),
        (root / "scripts" / "proto_constants.py", py_text),
        (root / "compiler" / "proto-dsl" / "lib" / "isa_csr.ml", ml_text),
    ]

    if check_only:
        mismatches = []
        for path, expected in targets:
            if not path.exists():
                mismatches.append(f"MISSING: {path}")
                continue
            actual = path.read_text(encoding="utf-8")
            if actual != expected:
                mismatches.append(f"OUT OF SYNC: {path}")
        if mismatches:
            for m in mismatches:
                print(m, file=sys.stderr)
            print("FAIL: Generated files do not match spec/isa_csr.toml. Run `python3 scripts/gen_isa_csr.py`.", file=sys.stderr)
            return 1
        print(f"OK: All {len(targets)} generated files match spec/isa_csr.toml.")
        return 0

    for path, content in targets:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        print(f"Generated {path}")

    wrapper_py = root / "scripts" / "gen_csr.py"
    wrapper_content = (
        "#!/usr/bin/env python3\n"
        "# Wrapper delegating to gen_isa_csr.py (REQ-FR-COMP-07)\n"
        "import sys\n"
        "from gen_isa_csr import main\n"
        "if __name__ == '__main__':\n"
        "    sys.exit(main())\n"
    )
    wrapper_py.write_text(wrapper_content, encoding="utf-8")
    print(f"Updated wrapper {wrapper_py}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate or check ISA & CSR files from spec/isa_csr.toml.")
    parser.add_argument("--check", action="store_true", help="Verify generated files match disk without overwriting")
    args = parser.parse_args()
    return generate(check_only=args.check)


if __name__ == "__main__":
    sys.exit(main())
