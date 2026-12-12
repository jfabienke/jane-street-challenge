#!/usr/bin/env python3
"""
Parallel RTL & Firmware Mutation Testing Harness for proto_core (SBB-01..07).

Operates strictly on isolated temporary copies of `rtl/` and `.hex` binaries so
the frozen Gate G1 working tree is NEVER modified.

Modes:
  - Curated RTL mutants (M01..M12): 12 hand-picked high-severity faults spanning
    every building block (SBB-01 .. SBB-07).
  - Automated RTL mutants (--auto-rtl N): deterministically samples N single-line
    operator/constant/polarity faults stratified evenly across SBB-01 .. SBB-07,
    escalating through fast block-level and full-core self-checking benches in
    parallel via ProcessPoolExecutor.
  - Firmware mutants (--fw-mutants): injects realistic microcode faults into
    temporary copies of committed `.hex` protocol binaries (clearing line_mod_en
    / stuff_en, corrupting CSR init bytes, flipping pin_out/pin_oe, flipping
    branch targets) to prove our protocol testbenches actually guard firmware
    integrity.

Exit code is 0 iff all baselines pass and kill rate meets `--min-kill-pct`
(default 100.0% for curated-only, or configurable for large automated sweeps).
"""

from __future__ import annotations

import argparse
from collections import defaultdict
from concurrent.futures import ProcessPoolExecutor, as_completed
from dataclasses import dataclass
from datetime import datetime, timezone
import os
from pathlib import Path
import random
import re
import shutil
import subprocess
import sys
import tempfile
import time


REPO_ROOT = Path(__file__).resolve().parents[1]
SIM_DIR = REPO_ROOT / "sim"
RTL_DIR = REPO_ROOT / "rtl"
EXAMPLES_DIR = REPO_ROOT / "compiler" / "proto-asm" / "examples"


# Maintain the original F01..F31 numbering. Probe framing on the sealed
# images and residue checking on the two autonomous USB host images.
EXTRA_FW = {
    **{name: (0x11, "TX frame length") for name in (
        "tdm_audio", "sda2506", "swim", "morse", "dsi", "qi_wpc", "sdcard_spi", "microwire",
    )},
    "usb_ls_host": (0x29, "CRC16 residue"),
    "usb_fs_host": (0x29, "CRC16 residue"),
}


def rtl_groups(rtl: Path) -> dict[str, list[str]]:
    sbb01 = [
        str(rtl / "sbb01_shift/sbb01_tx_serializer.sv"),
        str(rtl / "sbb01_shift/sbb01_rx_deserializer.sv"),
        str(rtl / "sbb01_shift/sbb01_galois_crc.sv"),
        str(rtl / "sbb01_shift/sbb01_hft_filter.sv"),
        str(rtl / "sbb01_shift/sbb01_shift.sv"),
    ]
    sbb02 = [
        str(rtl / "sbb02_line/sbb02_tx_stuffer.sv"),
        str(rtl / "sbb02_line/sbb02_line_coder.sv"),
        str(rtl / "sbb02_line/sbb02_rx_decode.sv"),
        str(rtl / "sbb02_line/sbb02_line.sv"),
    ]
    sbb03 = [
        str(rtl / "sbb03_seq/sbb03_cond_eval.sv"),
        str(rtl / "sbb03_seq/sbb03_loop_engine.sv"),
        str(rtl / "sbb03_seq/sbb03_pc_gen.sv"),
        str(rtl / "sbb03_seq/sbb03_seq.sv"),
    ]
    sbb04 = [str(rtl / "sbb04_io/sbb04_io.sv")]
    sbb05 = [
        str(rtl / "sbb05_time/sbb05_down_counter.sv"),
        str(rtl / "sbb05_time/sbb05_frac_baud.sv"),
        str(rtl / "sbb05_time/sbb05_glitch_gen.sv"),
        str(rtl / "sbb05_time/sbb05_timestamp.sv"),
        str(rtl / "sbb05_time/sbb05_time.sv"),
    ]
    sbb06 = [
        str(rtl / "sbb06_fifo/sbb06_fifo.sv"),
        str(rtl / "sbb06_fifo/sbb06_fifos.sv"),
    ]
    sbb07 = [
        str(rtl / "sbb07_host/sbb07_csr_bank.sv"),
        str(rtl / "sbb07_host/sbb07_framer.sv"),
        str(rtl / "sbb07_host/sbb07_sram_boot.sv"),
        str(rtl / "sbb07_host/sbb07_host.sv"),
    ]
    core = sbb01 + sbb02 + sbb03 + sbb04 + sbb05 + sbb06 + sbb07 + [str(rtl / "proto_core.sv")]
    return {
        "tb_sbb01_uart": sbb01,
        "tb_sbb01_spi_crc": sbb01,
        "tb_sbb01_crc_widths": [str(rtl / "sbb01_shift/sbb01_galois_crc.sv")],
        "tb_sbb02_line": sbb01 + sbb02,
        "tb_sbb02_golden": sbb02 + [str(rtl / "sbb01_shift/sbb01_galois_crc.sv")],
        "tb_sbb03_pace_trap": sbb03,
        "tb_sbb03_pause": sbb03,
        "tb_sbb03_hardcaml_equiv": sbb03 + [str(SIM_DIR / "regress/sbb03_seq_hardcaml.v")],
        "tb_sbb04_io": sbb04,
        "tb_sbb05_time": sbb05,
        "tb_sbb05_modes": sbb05,
        "tb_sbb06_fifos": sbb06,
        "tb_sbb07_host": sbb07,
        "tb_sbb07_bus": sbb07,
        "tb_layer1_stream": core,
        "tb_proto_core": core,
        "tb_proto_core_crv": core,
        **{f"tb_{name}": core for name in EXTRA_FW},
        "tb_usb_fs": core,
        "tb_usb_ls": core,
        "tb_eth_10baset": core,
        "tb_swd": core,
        "tb_jtag": core,
        "tb_ps2": core,
        "tb_spi_flash": core,
        "tb_onewire": core,
        "tb_smbus": core,
        "tb_sent": core,
        "tb_i2c_eeprom": core,
        "tb_i2c_target": core,
        "tb_lin": core,
        "tb_dmx512": core,
        "tb_fpga_shim": sbb06 + sbb07 + [str(REPO_ROOT / "fpga/rtl/fpga_spi_shim.sv")],
    }


BLOCK_BENCHES: dict[str, list[str]] = {
    "SBB-01": [
        "tb_sbb01_crc_widths", "tb_sbb01_uart", "tb_sbb01_spi_crc",
        "tb_i2c_target", "tb_usb_fs", "tb_swd", "tb_lin", "tb_dmx512", "tb_proto_core", "tb_proto_core_crv",
    ],
    "SBB-02": [
        "tb_sbb02_line", "tb_sbb02_golden", "tb_usb_fs", "tb_eth_10baset", "tb_proto_core_crv",
    ],
    "SBB-03": [
        "tb_sbb03_hardcaml_equiv", "tb_sbb03_pace_trap", "tb_sbb03_pause", "tb_proto_core_crv",
    ],
    "SBB-04": [
        "tb_sbb04_io", "tb_eth_10baset", "tb_swd", "tb_proto_core_crv",
    ],
    "SBB-05": [
        "tb_sbb05_time", "tb_sbb05_modes", "tb_usb_fs", "tb_eth_10baset",
        "tb_lin", "tb_proto_core", "tb_proto_core_crv",
    ],
    "SBB-06": [
        "tb_sbb06_fifos", "tb_layer1_stream", "tb_fpga_shim", "tb_proto_core_crv",
    ],
    "SBB-07": [
        "tb_sbb07_host", "tb_sbb07_bus", "tb_fpga_shim", "tb_layer1_stream",
        "tb_swd", "tb_proto_core", "tb_proto_core_crv",
    ],
}


@dataclass(frozen=True)
class RtlMutant:
    mutant_id: str
    block: str
    rel_file: str
    line_no: int  # 0 for curated whole-file exact match
    benches: tuple[str, ...]
    description: str
    target: str
    replacement: str


CURATED_MUTANTS: list[RtlMutant] = [
    RtlMutant(
        "M01", "SBB-01", "sbb01_shift/sbb01_galois_crc.sv", 0, ("tb_sbb01_crc_widths",),
        "Disable Galois CRC polynomial feedback XOR",
        "wire [31:0] next_crc    = fb_bit ? (shifted_crc ^ (csr_crc_poly & width_mask)) : shifted_crc;",
        "wire [31:0] next_crc    = shifted_crc;",
    ),
    RtlMutant(
        "M02", "SBB-01", "sbb01_shift/sbb01_tx_serializer.sv", 0, ("tb_usb_fs",),
        "Invert TX serializer LSB/MSB shift direction",
        "wire active_load_dir = (csr_tx_clk_sel == SHIFT_CLK_UCODE) ? shift_dir : csr_tx_shifter_dir;",
        "wire active_load_dir = ~((csr_tx_clk_sel == SHIFT_CLK_UCODE) ? shift_dir : csr_tx_shifter_dir);",
    ),
    RtlMutant(
        "M03", "SBB-02", "sbb02_line/sbb02_tx_stuffer.sv", 0, ("tb_usb_fs",),
        "Off-by-one TX bit-stuffer threshold (N -> N+1)",
        "assign stuff_insert  = active && (run_cnt == n);",
        "assign stuff_insert  = active && (run_cnt == (n + 4'd1));",
    ),
    RtlMutant(
        "M04", "SBB-02", "sbb02_line/sbb02_line_coder.sv", 0, ("tb_usb_fs",),
        "Invert NRZI toggle polarity (toggle on 1 instead of 0)",
        "(* keep *) wire nrzi_d     = tx_ev_term ? 1'b1 : (nrzi_prev ^ ~tx_next_out);",
        "(* keep *) wire nrzi_d     = tx_ev_term ? 1'b1 : (nrzi_prev ^ tx_next_out);",
    ),
    RtlMutant(
        "M05", "SBB-02", "sbb02_line/sbb02_rx_decode.sv", 0, ("tb_usb_fs",),
        "Suppress RX SYNC pattern hunter match",
        "wire        sync_match = sync_chk && (sync_seen > {1'b0, sync_lm1}) &&",
        "wire        sync_match = 1'b0 && sync_chk && (sync_seen > {1'b0, sync_lm1}) &&",
    ),
    RtlMutant(
        "M06", "SBB-03", "sbb03_seq/sbb03_cond_eval.sv", 0, ("tb_usb_fs",),
        "Invert sequencer branch condition predicate (quarter 1)",
        "2'b01: cond_met = cond_quarter[1];",
        "2'b01: cond_met = ~cond_quarter[1];",
    ),
    RtlMutant(
        "M07", "SBB-03", "sbb03_seq/sbb03_loop_engine.sv", 0, ("tb_sbb03_hardcaml_equiv",),
        "Freeze hardware loop down-counter decrement",
        "loop_cnt <= loop_cnt - 8'd1;",
        "loop_cnt <= loop_cnt;",
    ),
    RtlMutant(
        "M08", "SBB-04", "sbb04_io/sbb04_io.sv", 0, ("tb_sbb04_io",),
        "Invert open-drain OE polarity (drive high instead of low)",
        "3'd3:    ch_oe_raw[k] = ~ch_data[k];          // open drain: drive low only",
        "3'd3:    ch_oe_raw[k] = ch_data[k];           // MUTANT: inverted open drain",
    ),
    RtlMutant(
        "M09", "SBB-04", "sbb04_io/sbb04_io.sv", 0, ("tb_sbb04_io",),
        "Disable CAN arbitration-loss trip detector",
        "wire arb_trip     = arb_en && !arb_mode && tx_frame_busy && timer0_sample_strobe && tx_delayed && !rx_bus;",
        "wire arb_trip     = 1'b0;",
    ),
    RtlMutant(
        "M10", "SBB-05", "sbb05_time/sbb05_time.sv", 0, ("tb_usb_fs",),
        "Disable Timer 1 edge-resynchronization arm strobe",
        "wire eff_t1_arm = timer1_arm_half_bit || resync_arm_strobe;",
        "wire eff_t1_arm = timer1_arm_half_bit;",
    ),
    RtlMutant(
        "M11", "SBB-06", "sbb06_fifo/sbb06_fifo.sv", 0, ("tb_sbb06_fifos",),
        "Off-by-one FIFO empty flag (empty when count <= 1)",
        "assign empty = (count == '0);",
        "assign empty = (count <= 1);",
    ),
    RtlMutant(
        "M12", "SBB-07", "sbb07_host/sbb07_framer.sv", 0, ("tb_swd",),
        "Drop Layer-1 status tag bit 5 on RX egress nibble",
        "tag = {rx_is_status, b_cnt[0]};",
        "tag = {1'b0, b_cnt[0]};",
    ),
]


BLOCK_DIRS: list[tuple[str, str]] = [
    ("SBB-01", "sbb01_shift"),
    ("SBB-02", "sbb02_line"),
    ("SBB-03", "sbb03_seq"),
    ("SBB-04", "sbb04_io"),
    ("SBB-05", "sbb05_time"),
    ("SBB-06", "sbb06_fifo"),
    ("SBB-07", "sbb07_host"),
]

# Single-line mutation patterns (code portion before // comment only)
AUTO_OPS: list[tuple[str, str, str]] = [
    ("eq_to_ne", r"(?<![=!<>])==(?!=)", "!="),
    ("ne_to_eq", r"!=(?!=)", "=="),
    ("and_to_or", r"&&", "||"),
    ("or_to_and", r"\|\|", "&&"),
    ("inc_to_dec", r"\+\s*(\d+'d1)\b", r"- \1"),
    ("dec_to_inc", r"-\s*(\d+'d1)\b", r"+ \1"),
    ("nb_1_to_0", r"(<=[^;\n]*\b)1'b1(\s*;)", r"\g<1>1'b0\2"),
    ("nb_0_to_1", r"(<=[^;\n]*\b)1'b0(\s*;)", r"\g<1>1'b1\2"),
]

SKIP_LINE_RE = re.compile(
    r"^\s*(//|/\*|\*|module\b|endmodule\b|input\b|output\b|localparam\b|parameter\b|"
    r"typedef\b|import\b|`include\b|`define\b|`ifdef\b|`ifndef\b|`else\b|`endif\b|`timescale\b|"
    r"`default_nettype\b|assert\b|assume\b|cover\b|\$display|\$fatal|for\s*\(|genvar\b|generate\b|"
    r"if\s*\(\s*!rst_n|if\s*\(\s*!core_rst_n)"
)


def generate_auto_rtl_mutants(limit: int, seed: int) -> list[RtlMutant]:
    """Deterministically generate single-line RTL mutants stratified evenly across SBB-01..07."""
    if limit <= 0:
        return []
    by_block: dict[str, list[RtlMutant]] = defaultdict(list)

    for block, subdir in BLOCK_DIRS:
        benches = tuple(BLOCK_BENCHES[block])
        for sv_path in sorted((RTL_DIR / subdir).glob("*.sv")):
            rel = str(sv_path.relative_to(RTL_DIR))
            lines = sv_path.read_text().splitlines()
            in_formal = False
            in_reset_branch = False
            for idx, line in enumerate(lines, start=1):
                stripped = line.strip()
                if re.match(r"^\s*`ifdef\s+(FORMAL\w*|ASSERT|SVA|VERILATOR)\b", stripped):
                    in_formal = True
                    continue
                if in_formal:
                    if stripped.startswith("`endif"):
                        in_formal = False
                    continue
                if re.match(r"^\s*if\s*\(\s*!(rst_n|core_rst_n)\b", line):
                    in_reset_branch = True
                    continue
                if in_reset_branch:
                    if "else" in stripped or stripped.startswith("end"):
                        in_reset_branch = False
                    continue
                if not stripped or SKIP_LINE_RE.match(line):
                    continue
                # Skip declaration-only lines or generate/case-item labels
                if re.match(r"^\s*(reg|logic|integer)\b", line) and "<=" not in line and "=" not in line:
                    continue
                code, sep, comment = line.partition("//")
                if any(tok in code for tok in ("assert", "cover", "assume", "|->", "|=>", "property")):
                    continue
                # Avoid mutating constant expressions inside [msb:lsb] or bit-slices
                for op_name, pat, repl in AUTO_OPS:
                    m = re.search(pat, code)
                    if not m:
                        continue
                    # Don't mutate inside [...] index expressions
                    prefix = code[: m.start()]
                    if prefix.count("[") != prefix.count("]"):
                        continue
                    # Don't turn `<= 1'b0` in reset-like clear-all blocks or `wire` width params
                    if op_name in ("nb_1_to_0", "nb_0_to_1") and "if (!" in code:
                        continue
                    new_code = code[: m.start()] + re.sub(pat, repl, m.group(0), count=1) + code[m.end() :]
                    if new_code == code:
                        continue
                    new_line = new_code + (sep + comment if sep else "")
                    by_block[block].append(
                        RtlMutant(
                            mutant_id="",
                            block=block,
                            rel_file=rel,
                            line_no=idx,
                            benches=benches,
                            description=f"{rel}:{idx} [{op_name}]",
                            target=line,
                            replacement=new_line,
                        )
                    )
                    break  # At most 1 auto mutant per source line for broad coverage

    rng = random.Random(seed)
    selected: list[RtlMutant] = []
    # Stratified round-robin sampling across all 7 blocks
    pools: list[list[RtlMutant]] = []
    for block, _ in BLOCK_DIRS:
        pool = list(by_block[block])
        rng.shuffle(pool)
        pools.append(pool)

    idx_counter = 1
    while len(selected) < limit and any(pools):
        for pool in pools:
            if len(selected) >= limit:
                break
            if pool:
                cand = pool.pop()
                selected.append(
                    RtlMutant(
                        mutant_id=f"A{idx_counter:03d}",
                        block=cand.block,
                        rel_file=cand.rel_file,
                        line_no=cand.line_no,
                        benches=cand.benches,
                        description=cand.description,
                        target=cand.target,
                        replacement=cand.replacement,
                    )
                )
                idx_counter += 1
    return selected


@dataclass(frozen=True)
class FwMutant:
    mutant_id: str
    protocol: str
    hex_rel: str
    bench: str
    word_idx: int
    orig_word: int
    mut_word: int
    description: str


def generate_fw_mutants() -> list[FwMutant]:
    """Generate targeted microcode mutants across headline .hex protocol binaries."""
    specs = [
        ("eth_10baset", "eth_10baset.hex", "tb_eth_10baset"),
        ("usb_fs", "usb_fs.hex", "tb_usb_fs"),
        ("usb_ls", "usb_ls.hex", "tb_usb_ls"),
        ("swd", "swd.hex", "tb_swd"),
        ("jtag", "jtag.hex", "tb_jtag"),
        ("spi_flash", "spi_flash.hex", "tb_spi_flash"),
        ("onewire", "onewire_master.hex", "tb_onewire"),
        ("smbus", "smbus_pec.hex", "tb_smbus"),
        ("i2c_eeprom", "i2c_eeprom_looped.hex", "tb_i2c_eeprom"),
        ("ps2", "ps2.hex", "tb_ps2"),
    ]
    mutants: list[FwMutant] = []
    mid = 1

    for proto, hex_name, bench in specs:
        hex_path = EXAMPLES_DIR / hex_name
        words = [
            int(line.strip(), 16)
            for line in hex_path.read_text().splitlines()
            if line.strip() and not line.strip().startswith("//")
        ]
        added_for_proto = 0

        # 1. Clear line_mod_en (bit 43) on first shift_load carrying line_mod_en
        for idx, w in enumerate(words):
            if ((w >> 46) & 1) and ((w >> 43) & 1):
                mutants.append(
                    FwMutant(
                        f"F{mid:02d}", proto, hex_name, bench, idx, w, w & ~(1 << 43),
                        f"{hex_name}[PC {idx}]: clear line_mod_en on shift_load",
                    )
                )
                mid += 1
                added_for_proto += 1
                break

        # 2. Corrupt CSR_STUFFER_CONFIG (0x19) if configured in microcode (disable stuffer)
        for idx, w in enumerate(words):
            if ((w >> 7) & 1) and ((w >> 54) & 3) == 3 and (w & 0x7F) == 0x19:
                mutants.append(
                    FwMutant(
                        f"F{mid:02d}", proto, hex_name, bench, idx, w, w & ~(0xFF << 56),
                        f"{hex_name}[PC {idx}]: zero CSR_STUFFER_CONFIG (disable bit stuffing)",
                    )
                )
                mid += 1
                added_for_proto += 1
                break

        # 3. Clear tx_pop (bit 12) on first shift_load carrying tx_pop
        for idx, w in enumerate(words):
            if ((w >> 46) & 1) and ((w >> 12) & 1):
                mutants.append(
                    FwMutant(
                        f"F{mid:02d}", proto, hex_name, bench, idx, w, w & ~(1 << 12),
                        f"{hex_name}[PC {idx}]: drop tx_pop on shift_load",
                    )
                )
                mid += 1
                added_for_proto += 1
                break

        # 4. Corrupt a key CSR write immediate (non-pin-sel datapath CSR: 0x10..0x3F)
        for idx, w in enumerate(words):
            csr_strobe = (w >> 7) & 1
            imm_dest = (w >> 54) & 3
            addr = w & 0x7F
            if csr_strobe and imm_dest == 3 and addr in (0x10, 0x12, 0x18, 0x30, 0x40):
                mutants.append(
                    FwMutant(
                        f"F{mid:02d}", proto, hex_name, bench, idx, w, w ^ (1 << 56),
                        f"{hex_name}[PC {idx}]: corrupt CSR init data LSB (addr 0x{addr:02X})",
                    )
                )
                mid += 1
                added_for_proto += 1
                break

        # 5. Corrupt a branch condition or target PC on first active conditional branch
        for idx, w in enumerate(words):
            next_sel = (w >> 38) & 7
            cond = (w >> 34) & 0xF
            if next_sel in (1, 2) and cond != 0:
                mutants.append(
                    FwMutant(
                        f"F{mid:02d}", proto, hex_name, bench, idx, w, w ^ (1 << 34),
                        f"{hex_name}[PC {idx}]: corrupt branch condition code",
                    )
                )
                mid += 1
                added_for_proto += 1
                break

        # 6. Fallback: invert active pin_out bit on a mid-program paced pin-drive word
        if added_for_proto < 2:
            for idx, w in enumerate(words):
                pin_oe = (w >> 18) & 0xF
                if idx >= 4 and ((w >> 13) & 1) and (pin_oe != 0):
                    active_ch = (pin_oe & -pin_oe).bit_length() - 1
                    mutants.append(
                        FwMutant(
                            f"F{mid:02d}", proto, hex_name, bench, idx, w, w ^ (1 << (22 + active_ch)),
                            f"{hex_name}[PC {idx}]: invert pin_out[{active_ch}] on paced pin-drive word",
                        )
                    )
                    mid += 1
                    break

    for name, (addr, field) in EXTRA_FW.items():
        filename = f"{name}.hex"
        words = [int(line, 16) for line in (EXAMPLES_DIR / filename).read_text().splitlines()
                 if line.strip() and not line.lstrip().startswith("//")]
        for idx, word in enumerate(words):
            if (word & 0xFF) == (0x80 | addr) and (word >> 54) & 3 == 3:
                mutants.append(FwMutant(
                    f"F{mid:02d}", name, filename, f"tb_{name}", idx, word, word ^ (1 << 56),
                    f"{filename}[PC {idx}] flip bit 0 of {field}",
                ))
                mid += 1
                break
        else:
            raise ValueError(f"{filename} has no {field} write")

    return mutants


def find_ivl_flags() -> list[str]:
    ivl = shutil.which("iverilog")
    if not ivl:
        raise RuntimeError("iverilog not found in PATH")
    cand = Path(ivl).resolve().parent.parent / "lib" / "ivl"
    if cand.is_dir():
        return ["-B", str(cand)]
    zb_cand = Path("/opt/zb/lib/ivl")
    if zb_cand.is_dir():
        return ["-B", str(zb_cand)]
    return []


def run_bench_sim(
    bench: str,
    rtl_root: Path,
    build_dir: Path,
    ivl_flags: list[str],
    timeout_s: int = 60,
    tb_override: Path | None = None,
) -> tuple[bool, str]:
    groups = rtl_groups(rtl_root)
    vvp_out = build_dir / f"{bench}.vvp"
    tb_file = tb_override if tb_override is not None else (SIM_DIR / "regress" / f"{bench}.sv")
    cmd_compile = [
        "iverilog",
        *ivl_flags,
        "-g2012",
        f"-I{rtl_root / 'include'}",
        "-o",
        str(vvp_out),
        str(rtl_root / "include/proto_pkg.sv"),
        *groups[bench],
        str(tb_file),
    ]
    cproc = subprocess.run(cmd_compile, cwd=SIM_DIR, capture_output=True, text=True)
    if cproc.returncode != 0:
        raise RuntimeError(f"{bench} compile failed: {(cproc.stdout + cproc.stderr).strip()[-500:]}")

    try:
        rproc = subprocess.run(
            ["vvp", "-N", str(vvp_out)],
            cwd=SIM_DIR,
            capture_output=True,
            text=True,
            timeout=timeout_s,
        )
    except subprocess.TimeoutExpired:
        raise RuntimeError(f"{build_dir.parent.name}: {bench} exceeded {timeout_s}s. Infrastructure timeouts are inconclusive.")

    out = rproc.stdout + "\n" + rproc.stderr
    passed = (
        rproc.returncode == 0
        and f"REGRESS PASS: {bench}" in out
        and not re.search(r"^\s*FAIL", out, re.MULTILINE)
    )
    if passed:
        return True, "PASS"
    for line in out.splitlines():
        if "FAIL" in line or "Error" in line or "ERROR" in line:
            return False, line.strip()[:110]
    return False, f"exit={rproc.returncode}"


def eval_rtl_mutant_worker(args_tuple: tuple[RtlMutant, list[str], int]) -> tuple[RtlMutant, bool, str, str, float]:
    m, ivl_flags, timeout_s = args_tuple
    t0 = time.monotonic()
    with tempfile.TemporaryDirectory(prefix=f"proto_mut_{m.mutant_id}_") as tmp:
        tmp_path = Path(tmp)
        m_rtl = tmp_path / "rtl"
        shutil.copytree(RTL_DIR, m_rtl)
        build_dir = tmp_path / "build"
        build_dir.mkdir()

        fpath = m_rtl / m.rel_file
        if m.line_no > 0:
            lines = fpath.read_text().splitlines()
            if lines[m.line_no - 1] != m.target:
                return m, False, "", "line_mismatch", time.monotonic() - t0
            lines[m.line_no - 1] = m.replacement
            fpath.write_text("\n".join(lines) + "\n")
        else:
            src = fpath.read_text()
            if src.count(m.target) != 1:
                return m, False, "", f"target_count={src.count(m.target)}", time.monotonic() - t0
            fpath.write_text(src.replace(m.target, m.replacement, 1))

        for bench in m.benches:
            passed, detail = run_bench_sim(bench, m_rtl, build_dir, ivl_flags, timeout_s=timeout_s)
            if not passed:
                return m, True, bench, detail, time.monotonic() - t0
        return m, False, m.benches[-1], "SURVIVED", time.monotonic() - t0


def eval_fw_mutant_worker(args_tuple: tuple[FwMutant, list[str], int]) -> tuple[FwMutant, bool, str, float]:
    fm, ivl_flags, timeout_s = args_tuple
    t0 = time.monotonic()
    with tempfile.TemporaryDirectory(prefix=f"proto_fwmut_{fm.mutant_id}_") as tmp:
        tmp_path = Path(tmp)
        build_dir = tmp_path / "build"
        build_dir.mkdir()

        # Write mutated .hex in temp dir
        orig_lines = (EXAMPLES_DIR / fm.hex_rel).read_text().splitlines()
        out_lines = []
        w_idx = 0
        for line in orig_lines:
            s = line.strip()
            if s and not s.startswith("//"):
                if w_idx == fm.word_idx:
                    out_lines.append(f"{fm.mut_word:016X}")
                else:
                    out_lines.append(s)
                w_idx += 1
            else:
                out_lines.append(line)
        mut_hex = tmp_path / fm.hex_rel
        mut_hex.write_text("\n".join(out_lines) + "\n")

        # Point a temp copy of the bench to the mutated .hex
        tb_src = (SIM_DIR / "regress" / f"{fm.bench}.sv").read_text()
        needle = f"../compiler/proto-asm/examples/{fm.hex_rel}"
        if needle not in tb_src:
            return fm, False, f"bench_missing_hex_ref:{needle}", time.monotonic() - t0
        tb_tmp = tmp_path / f"{fm.bench}.sv"
        tb_tmp.write_text(tb_src.replace(needle, str(mut_hex)))

        passed, detail = run_bench_sim(
            fm.bench, RTL_DIR, build_dir, ivl_flags, timeout_s=timeout_s, tb_override=tb_tmp
        )
        return fm, (not passed), detail, time.monotonic() - t0


def eval_baseline_worker(args_tuple: tuple[str, list[str], int]) -> tuple[str, bool, str]:
    bench, ivl_flags, timeout_s = args_tuple
    with tempfile.TemporaryDirectory(prefix=f"proto_base_{bench}_") as tmp:
        ok, detail = run_bench_sim(bench, RTL_DIR, Path(tmp), ivl_flags, timeout_s=timeout_s)
        return bench, ok, detail


def main() -> int:
    parser = argparse.ArgumentParser(description="Parallel isolated RTL & firmware mutation testing harness.")
    parser.add_argument(
        "--auto-rtl",
        type=int,
        default=0,
        help="Number of additional auto-generated RTL mutants stratified across SBB-01..07 (default: 0 = curated 12 only).",
    )
    parser.add_argument("--release", action="store_true",
                        help="Require the registered 132 RTL + 41 firmware campaign with only A114 surviving.")
    parser.add_argument("--fw-mutants", action="store_true", help="Also run firmware (.hex) mutation campaign.")
    parser.add_argument("--seed", type=int, default=0x532026, help="Deterministic seed for auto-mutant sampling.")
    parser.add_argument(
        "--jobs",
        type=int,
        default=min(12, max(1, os.cpu_count() or 4)),
        help="Parallel worker processes (default: min(12, ncpu)).",
    )
    parser.add_argument("--timeout", type=int, default=120, help="Per-simulation timeout in seconds (default: 120).")
    parser.add_argument(
        "--min-kill-pct",
        type=float,
        default=None,
        help="Minimum required kill percentage (default: 100.0 for curated-only, 85.0 when --auto-rtl > 0).",
    )
    parser.add_argument(
        "--append-report",
        type=Path,
        default=None,
        help="Append a dated Markdown section to the given report file (append-only).",
    )
    args = parser.parse_args()

    if args.release:
        if args.auto_rtl not in (0, 120) or args.seed != 0x532026:
            parser.error("--release uses 120 auto RTL mutants and the registered seed")
        args.auto_rtl = 120
        args.fw_mutants = True
    ivl_flags = find_ivl_flags()
    t0 = time.monotonic()

    rtl_mutants = list(CURATED_MUTANTS) + generate_auto_rtl_mutants(args.auto_rtl, args.seed)
    fw_mutants = generate_fw_mutants() if args.fw_mutants else []

    # Collect unique baseline benches needed
    needed_benches = sorted(
        {b for m in rtl_mutants for b in m.benches} | {fm.bench for fm in fw_mutants}
    )

    print(f"=== Baseline Verification ({len(needed_benches)} benches, {args.jobs} workers) ===")
    with ProcessPoolExecutor(max_workers=args.jobs) as ex:
        base_futs = [ex.submit(eval_baseline_worker, (b, ivl_flags, args.timeout)) for b in needed_benches]
        for fut in as_completed(base_futs):
            bench, ok, detail = fut.result()
            print(f"  [{'PASS' if ok else 'FAIL'}] {bench}: {detail}")
            if not ok:
                print(f"ERROR: Baseline bench {bench} failed on unmutated RTL!", file=sys.stderr)
                return 2

    # Run RTL mutants in parallel
    print(f"\n=== RTL Mutation Campaign ({len(rtl_mutants)} mutants across SBB-01..07, {args.jobs} workers) ===")
    rtl_results: list[tuple[RtlMutant, bool, str, str, float]] = []
    with ProcessPoolExecutor(max_workers=args.jobs) as ex:
        futs = [ex.submit(eval_rtl_mutant_worker, (m, ivl_flags, args.timeout)) for m in rtl_mutants]
        for fut in as_completed(futs):
            rtl_results.append(fut.result())
    rtl_results.sort(key=lambda r: r[0].mutant_id)

    rtl_killed = sum(1 for r in rtl_results if r[1])
    rtl_total = len(rtl_results)
    rtl_pct = 100.0 * rtl_killed / rtl_total if rtl_total else 100.0

    block_stats: dict[str, list[int]] = defaultdict(lambda: [0, 0])
    survivors: list[tuple[RtlMutant, str]] = []
    for m, is_killed, killer_bench, detail, dt in rtl_results:
        block_stats[m.block][1] += 1
        if is_killed:
            block_stats[m.block][0] += 1
        else:
            survivors.append((m, detail))
        if m.mutant_id.startswith("M") or not is_killed:
            verdict = "KILLED" if is_killed else "SURVIVED"
            print(f"  [{verdict:8s}] {m.mutant_id:4s} ({m.block}) {killer_bench:22s} ({dt:4.2f}s) - {m.description}")
            if is_killed and m.mutant_id.startswith("M"):
                print(f"             detector: {detail}")

    print("\n  Per-Block RTL Kill Breakdown:")
    for block in sorted(block_stats):
        k, tot = block_stats[block]
        print(f"    {block}: {k:3d}/{tot:3d} ({100.0 * k / tot:5.1f}%)")

    # Run firmware mutants in parallel
    fw_results: list[tuple[FwMutant, bool, str, float]] = []
    if fw_mutants:
        print(f"\n=== Firmware Mutation Campaign ({len(fw_mutants)} .hex mutants, {args.jobs} workers) ===")
        with ProcessPoolExecutor(max_workers=args.jobs) as ex:
            futs = [ex.submit(eval_fw_mutant_worker, (fm, ivl_flags, args.timeout)) for fm in fw_mutants]
            for fut in as_completed(futs):
                fw_results.append(fut.result())
        fw_results.sort(key=lambda r: r[0].mutant_id)
        for fm, is_killed, detail, dt in fw_results:
            verdict = "KILLED" if is_killed else "SURVIVED"
            print(f"  [{verdict:8s}] {fm.mutant_id:4s} ({fm.protocol:11s}) {fm.bench:16s} ({dt:4.2f}s) - {fm.description}")

    fw_killed = sum(1 for r in fw_results if r[1])
    fw_total = len(fw_results)
    fw_pct = 100.0 * fw_killed / fw_total if fw_total else 100.0

    elapsed = time.monotonic() - t0
    all_killed = rtl_killed + fw_killed
    all_total = rtl_total + fw_total
    all_pct = 100.0 * all_killed / all_total if all_total else 100.0

    print(
        f"\n=== Summary: RTL {rtl_killed}/{rtl_total} ({rtl_pct:.1f}%)"
        + (f" | FW {fw_killed}/{fw_total} ({fw_pct:.1f}%)" if fw_total else "")
        + f" | Combined {all_killed}/{all_total} ({all_pct:.1f}%) in {elapsed:.2f}s ==="
    )

    if args.append_report is not None:
        now = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
        rev = subprocess.run(
            ["git", "rev-parse", "--short", "HEAD"], cwd=REPO_ROOT, capture_output=True, text=True
        ).stdout.strip()
        if subprocess.run(["git", "diff", "--quiet", "HEAD", "--", "rtl", "sim/regress",
                           "compiler/proto-asm/examples", "scripts/run_mutations.py"], cwd=REPO_ROOT).returncode:
            rev += " + working tree"
        lines: list[str] = []
        if not args.append_report.exists():
            lines.append("# RTL & Firmware Mutation Testing Report\n\n")
            lines.append(
                "> **Policy:** Append-only verification log generated by `scripts/run_mutations.py`. "
                "All mutations execute against isolated temporary copies of `rtl/` and `.hex` binaries; "
                "committed Gate G1 RTL is never altered.\n\n"
            )
        label = "Scaled Parallel RTL + Firmware" if (args.auto_rtl > 0 or args.fw_mutants) else "Curated RTL"
        lines.append(f"## Run — {now} (`HEAD {rev}`, {label}, Icarus Verilog, `{args.jobs}` workers)\n\n")
        lines.append(
            f"- **RTL Mutation Kill Score:** **{rtl_killed}/{rtl_total} ({rtl_pct:.1f}%)** "
            f"(`{len(CURATED_MUTANTS)}` curated + `{args.auto_rtl}` auto-generated, seed `0x{args.seed:X}`)\n"
        )
        if fw_total:
            lines.append(f"- **Firmware (`.hex`) Mutation Kill Score:** **{fw_killed}/{fw_total} ({fw_pct:.1f}%)**\n")
        lines.append(f"- **Combined Kill Score:** **{all_killed}/{all_total} ({all_pct:.1f}%)** in `{elapsed:.2f}s`\n\n")
        lines.append("### Per-Block RTL Kill Breakdown\n\n")
        lines.append("| Block | Killed | Total | Kill Rate |\n")
        lines.append("| :--- | ---: | ---: | ---: |\n")
        for block in sorted(block_stats):
            k, tot = block_stats[block]
            lines.append(f"| `{block}` | `{k}` | `{tot}` | **`{100.0 * k / tot:.1f}%`** |\n")
        lines.append("\n")

        if survivors:
            lines.append("### Surviving RTL Mutants (Explicitly Triaged)\n\n")
            lines.append("| ID | Block | Location | Description |\n")
            lines.append("| :--- | :--- | :--- | :--- |\n")
            for m, _det in survivors:
                loc = f"`rtl/{m.rel_file}:{m.line_no}`" if m.line_no else f"`rtl/{m.rel_file}`"
                lines.append(f"| `{m.mutant_id}` | `{m.block}` | {loc} | `{m.target.strip()[:80]}` -> `{m.replacement.strip()[:80]}` |\n")
            lines.append("\n")

        if fw_results:
            lines.append("### Firmware (`.hex`) Mutation Results\n\n")
            lines.append("| ID | Protocol | Bench | Injected Fault | Outcome |\n")
            lines.append("| :--- | :--- | :--- | :--- | :---: |\n")
            for fm, is_killed, _det, _dt in fw_results:
                outcome = "**KILLED**" if is_killed else "SURVIVED"
                lines.append(f"| `{fm.mutant_id}` | `{fm.protocol}` | `{fm.bench}` | {fm.description} | {outcome} |\n")
            lines.append("\n")

        args.append_report.parent.mkdir(parents=True, exist_ok=True)
        with args.append_report.open("a", encoding="utf-8") as fh:
            fh.writelines(lines)
        print(f"Appended report to {args.append_report}")

    if args.release:
        remaining = [(m.mutant_id, m.rel_file, m.line_no) for m, _ in survivors]
        if (rtl_total != 132 or fw_total != 41 or fw_killed != fw_total or
                remaining != [("A114", "sbb02_line/sbb02_rx_decode.sv", 287)]):
            print("Release mutation census or survivors changed. Review the report.", file=sys.stderr)
            return 1
    min_pct = args.min_kill_pct
    if min_pct is None:
        min_pct = 100.0 if args.auto_rtl == 0 else 85.0
    curated_all_killed = all(r[1] for r in rtl_results if r[0].mutant_id.startswith("M"))
    return 0 if (curated_all_killed and all_pct >= min_pct) else 1


if __name__ == "__main__":
    raise SystemExit(main())
