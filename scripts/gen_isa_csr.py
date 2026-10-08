#!/usr/bin/env python3
"""
scripts/gen_isa_csr.py
Generates SystemVerilog packages, Rust CSR modules, and Python constants
from the single-source machine-readable specification in spec/isa_csr.toml.
Single-source promise of REQ-FR-COMP-07 (Phase F3).
"""

import sys
import tomllib
from pathlib import Path

def generate():
    root = Path(__file__).resolve().parent.parent
    toml_path = root / "spec" / "isa_csr.toml"
    
    if not toml_path.exists():
        print(f"Error: {toml_path} not found", file=sys.stderr)
        sys.exit(1)
        
    with open(toml_path, "rb") as f:
        spec = tomllib.load(f)
        
    meta = spec["meta"]
    ucode = spec["microcode"]
    csrs = spec["csr"]
    bitfields = spec.get("bitfields", {})

    # -------------------------------------------------------------------------
    # 1. Generate SystemVerilog proto_pkg.sv
    # -------------------------------------------------------------------------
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
    for idx, (k, v) in enumerate(imm_items):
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
    sv.append(f"  localparam int NEXT_ADDR_MSB  = {ucode['sbb03']['next_addr_msb']};")
    sv.append(f"  localparam int NEXT_ADDR_LSB  = {ucode['sbb03']['next_addr_lsb']};")
    sv.append("  typedef enum logic [2:0] {")
    na_items = list(ucode["next_addr_sel"].items())
    for idx, (k, v) in enumerate(na_items):
        comma = "," if idx < len(na_items) - 1 else ""
        sv.append(f"    {v['sv']:<16}= {v['code']}{comma}")
    sv.append("  } next_addr_sel_t;")
    sv.append("")
    sv.append("  // 4-way clock selector for TX & RX shifters")
    sv.append("  typedef enum logic [1:0] {")
    sc_items = list(ucode["shift_clk_sel"].items())
    for idx, (k, v) in enumerate(sc_items):
        comma = "," if idx < len(sc_items) - 1 else ""
        sv.append(f"    {v['sv']:<18}= {v['code']}{comma}")
    sv.append("  } shift_clk_sel_t;")
    sv.append("")
    sv.append("  localparam int COND_CODE_MSB  = 37;")
    sv.append("  localparam int COND_CODE_LSB  = 34;")
    sv.append("  typedef enum logic [3:0] {")
    cc_items = list(ucode["cond_code"].items())
    for idx, (k, v) in enumerate(cc_items):
        comma = "," if idx < len(cc_items) - 1 else ""
        sv.append(f"    {v['sv']:<20}= {v['code']}{comma}")
    sv.append("  } cond_code_t;")
    sv.append("")
    sv.append("  localparam int LOOP_CTRL_MSB  = 33;")
    sv.append("  localparam int LOOP_CTRL_LSB  = 32;")
    sv.append("  typedef enum logic [1:0] {")
    lc_items = list(ucode["loop_ctrl"].items())
    for idx, (k, v) in enumerate(lc_items):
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
    for idx, (k, v) in enumerate(tm_items):
        comma = "," if idx < len(tm_items) - 1 else ""
        sv.append(f"    {v['sv']:<20}= {v['code']}{comma}")
    sv.append("  } timer_mode_t;")
    sv.append("")
    sv.append("  typedef enum logic [1:0] {")
    tt_items = list(ucode["timestamp_trig"].items())
    for idx, (k, v) in enumerate(tt_items):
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
    
    sv_text = "\n".join(sv)

    # Write to rtl/include/proto_pkg.sv and tinytapeout/src/proto_pkg.sv
    rtl_pkg = root / "rtl" / "include" / "proto_pkg.sv"
    tt_pkg  = root / "tinytapeout" / "src" / "proto_pkg.sv"
    rtl_pkg.write_text(sv_text, encoding="utf-8")
    tt_pkg.write_text(sv_text, encoding="utf-8")
    print(f"Generated {rtl_pkg} and {tt_pkg}")

    # -------------------------------------------------------------------------
    # 2. Generate Rust firmware/host-bus/src/csr.rs
    # -------------------------------------------------------------------------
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

    rs_text = "\n".join(rs)
    csr_rs_path = root / "firmware" / "host-bus" / "src" / "csr.rs"
    csr_rs_path.write_text(rs_text, encoding="utf-8")
    print(f"Generated {csr_rs_path}")

    # -------------------------------------------------------------------------
    # 3. Generate Python scripts/proto_constants.py
    # -------------------------------------------------------------------------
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

    py_text = "\n".join(py)
    py_path = root / "scripts" / "proto_constants.py"
    py_path.write_text(py_text, encoding="utf-8")
    print(f"Generated {py_path}")

    # Update scripts/gen_csr.py wrapper to point to gen_isa_csr
    wrapper_py = root / "scripts" / "gen_csr.py"
    wrapper_content = (
        "#!/usr/bin/env python3\n"
        "# Wrapper delegating to gen_isa_csr.py (REQ-FR-COMP-07)\n"
        "from gen_isa_csr import generate\n"
        "if __name__ == '__main__':\n"
        "    generate()\n"
    )
    wrapper_py.write_text(wrapper_content, encoding="utf-8")
    print(f"Updated wrapper {wrapper_py}")

if __name__ == "__main__":
    generate()
