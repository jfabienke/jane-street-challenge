#!/usr/bin/env python3
"""
Automated RTL Mutation Testing Harness for proto_core (SBB-01 .. SBB-07).

Operates strictly on an isolated temporary copy of `rtl/` so the frozen Gate G1
working tree is NEVER modified. For each targeted single-line RTL fault:
  1. Verifies the matching regression bench PASSES on unmutated RTL (baseline).
  2. Injects the single-line mutation into the temporary RTL copy.
  3. Compiles and runs the bench with Icarus Verilog (timeout-guarded).
  4. Marks the mutant KILLED if the bench fails or times out, or SURVIVED if
     the bench still reports REGRESS PASS.

Exit code is 0 iff all baselines pass and 100% of mutants are killed.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time


REPO_ROOT = Path(__file__).resolve().parents[1]
SIM_DIR = REPO_ROOT / "sim"
RTL_DIR = REPO_ROOT / "rtl"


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
        "tb_sbb01_crc_widths": [str(rtl / "sbb01_shift/sbb01_galois_crc.sv")],
        "tb_sbb03_hardcaml_equiv": sbb03 + [str(SIM_DIR / "regress/sbb03_seq_hardcaml.v")],
        "tb_sbb04_io": sbb04,
        "tb_sbb06_fifos": sbb06,
        "tb_usb_fs": core,
        "tb_swd": core,
    }


@dataclass(frozen=True)
class Mutant:
    mutant_id: str
    block: str
    rel_file: str
    bench: str
    description: str
    target: str
    replacement: str


MUTANTS: list[Mutant] = [
    Mutant(
        mutant_id="M01",
        block="SBB-01",
        rel_file="sbb01_shift/sbb01_galois_crc.sv",
        bench="tb_sbb01_crc_widths",
        description="Disable Galois CRC polynomial feedback XOR",
        target="wire [31:0] next_crc    = fb_bit ? (shifted_crc ^ (csr_crc_poly & width_mask)) : shifted_crc;",
        replacement="wire [31:0] next_crc    = shifted_crc;",
    ),
    Mutant(
        mutant_id="M02",
        block="SBB-01",
        rel_file="sbb01_shift/sbb01_tx_serializer.sv",
        bench="tb_usb_fs",
        description="Invert TX serializer LSB/MSB shift direction",
        target="wire active_load_dir = (csr_tx_clk_sel == SHIFT_CLK_UCODE) ? shift_dir : csr_tx_shifter_dir;",
        replacement="wire active_load_dir = ~((csr_tx_clk_sel == SHIFT_CLK_UCODE) ? shift_dir : csr_tx_shifter_dir);",
    ),
    Mutant(
        mutant_id="M03",
        block="SBB-02",
        rel_file="sbb02_line/sbb02_tx_stuffer.sv",
        bench="tb_usb_fs",
        description="Off-by-one TX bit-stuffer threshold (N -> N+1)",
        target="assign stuff_insert  = active && (run_cnt == n);",
        replacement="assign stuff_insert  = active && (run_cnt == (n + 4'd1));",
    ),
    Mutant(
        mutant_id="M04",
        block="SBB-02",
        rel_file="sbb02_line/sbb02_line_coder.sv",
        bench="tb_usb_fs",
        description="Invert NRZI toggle polarity (toggle on 1 instead of 0)",
        target="(* keep *) wire nrzi_d     = tx_ev_term ? 1'b1 : (nrzi_prev ^ ~tx_next_out);",
        replacement="(* keep *) wire nrzi_d     = tx_ev_term ? 1'b1 : (nrzi_prev ^ tx_next_out);",
    ),
    Mutant(
        mutant_id="M05",
        block="SBB-02",
        rel_file="sbb02_line/sbb02_rx_decode.sv",
        bench="tb_usb_fs",
        description="Suppress RX SYNC pattern hunter match",
        target="wire        sync_match = sync_chk && (sync_seen > {1'b0, sync_lm1}) &&",
        replacement="wire        sync_match = 1'b0 && sync_chk && (sync_seen > {1'b0, sync_lm1}) &&",
    ),
    Mutant(
        mutant_id="M06",
        block="SBB-03",
        rel_file="sbb03_seq/sbb03_cond_eval.sv",
        bench="tb_usb_fs",
        description="Invert sequencer branch condition predicate (quarter 1)",
        target="2'b01: cond_met = cond_quarter[1];",
        replacement="2'b01: cond_met = ~cond_quarter[1];",
    ),
    Mutant(
        mutant_id="M07",
        block="SBB-03",
        rel_file="sbb03_seq/sbb03_loop_engine.sv",
        bench="tb_sbb03_hardcaml_equiv",
        description="Freeze hardware loop down-counter decrement",
        target="loop_cnt <= loop_cnt - 8'd1;",
        replacement="loop_cnt <= loop_cnt;",
    ),
    Mutant(
        mutant_id="M08",
        block="SBB-04",
        rel_file="sbb04_io/sbb04_io.sv",
        bench="tb_sbb04_io",
        description="Invert open-drain OE polarity (drive high instead of low)",
        target="3'd3:    ch_oe_raw[k] = ~ch_data[k];          // open drain: drive low only",
        replacement="3'd3:    ch_oe_raw[k] = ch_data[k];           // MUTANT: inverted open drain",
    ),
    Mutant(
        mutant_id="M09",
        block="SBB-04",
        rel_file="sbb04_io/sbb04_io.sv",
        bench="tb_sbb04_io",
        description="Disable CAN arbitration-loss trip detector",
        target="wire arb_trip     = arb_en && !arb_mode && tx_frame_busy && timer0_sample_strobe && tx_delayed && !rx_bus;",
        replacement="wire arb_trip     = 1'b0;",
    ),
    Mutant(
        mutant_id="M10",
        block="SBB-05",
        rel_file="sbb05_time/sbb05_time.sv",
        bench="tb_usb_fs",
        description="Disable Timer 1 edge-resynchronization arm strobe",
        target="wire eff_t1_arm = timer1_arm_half_bit || resync_arm_strobe;",
        replacement="wire eff_t1_arm = timer1_arm_half_bit;",
    ),
    Mutant(
        mutant_id="M11",
        block="SBB-06",
        rel_file="sbb06_fifo/sbb06_fifo.sv",
        bench="tb_sbb06_fifos",
        description="Off-by-one FIFO empty flag (empty when count <= 1)",
        target="assign empty = (count == '0);",
        replacement="assign empty = (count <= 1);",
    ),
    Mutant(
        mutant_id="M12",
        block="SBB-07",
        rel_file="sbb07_host/sbb07_framer.sv",
        bench="tb_swd",
        description="Drop Layer-1 status tag bit 5 on RX egress nibble",
        target="tag = {rx_is_status, b_cnt[0]};",
        replacement="tag = {1'b0, b_cnt[0]};",
    ),
]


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


def run_bench(bench: str, rtl_root: Path, build_dir: Path, ivl_flags: list[str], timeout_s: int = 30) -> tuple[bool, str]:
    groups = rtl_groups(rtl_root)
    if bench not in groups:
        raise KeyError(f"Unknown bench: {bench}")
    vvp_out = build_dir / f"{bench}.vvp"
    cmd_compile = [
        "iverilog",
        *ivl_flags,
        "-g2012",
        f"-I{rtl_root / 'include'}",
        "-o",
        str(vvp_out),
        str(rtl_root / "include/proto_pkg.sv"),
        *groups[bench],
        str(SIM_DIR / "regress" / f"{bench}.sv"),
    ]
    cproc = subprocess.run(cmd_compile, cwd=SIM_DIR, capture_output=True, text=True)
    if cproc.returncode != 0:
        return False, f"compile_error: {(cproc.stdout + cproc.stderr).strip()[:200]}"

    try:
        rproc = subprocess.run(
            ["vvp", "-N", str(vvp_out)],
            cwd=SIM_DIR,
            capture_output=True,
            text=True,
            timeout=timeout_s,
        )
    except subprocess.TimeoutExpired:
        return False, "timeout (killed)"

    out = rproc.stdout + "\n" + rproc.stderr
    passed = (
        rproc.returncode == 0
        and f"REGRESS PASS: {bench}" in out
        and not re.search(r"^\s*FAIL", out, re.MULTILINE)
    )
    if passed:
        return True, "PASS"
    # Extract first diagnostic line
    for line in out.splitlines():
        if "FAIL" in line or "Error" in line or "ERROR" in line:
            return False, line.strip()[:120]
    return False, f"exit={rproc.returncode}"


def main() -> int:
    parser = argparse.ArgumentParser(description="Run isolated RTL mutation tests against self-checking benches.")
    parser.add_argument(
        "--append-report",
        type=Path,
        default=None,
        help="Append a dated Markdown result section to the given report file (append-only).",
    )
    parser.add_argument("--timeout", type=int, default=30, help="Per-simulation timeout in seconds (default: 30).")
    args = parser.parse_args()

    ivl_flags = find_ivl_flags()
    t0 = time.monotonic()

    with tempfile.TemporaryDirectory(prefix="proto_mut_") as tmp:
        tmp_path = Path(tmp)
        clean_rtl = tmp_path / "rtl_clean"
        shutil.copytree(RTL_DIR, clean_rtl)
        build_dir = tmp_path / "build"
        build_dir.mkdir()

        # Step 1: Verify all unique target benches pass on unmutated RTL
        benches = sorted({m.bench for m in MUTANTS})
        print(f"=== Baseline Verification ({len(benches)} benches on unmutated RTL copy) ===")
        for bench in benches:
            ok, detail = run_bench(bench, clean_rtl, build_dir, ivl_flags, timeout_s=args.timeout)
            status = "PASS" if ok else "FAIL"
            print(f"  [{status}] {bench}: {detail}")
            if not ok:
                print(f"ERROR: Baseline bench {bench} failed on unmutated RTL!", file=sys.stderr)
                return 2

        # Step 2: Run each mutant in its own clean RTL copy
        print(f"\n=== Mutation Campaign ({len(MUTANTS)} targeted RTL faults) ===")
        results: list[tuple[Mutant, bool, str, float]] = []
        killed = 0

        for m in MUTANTS:
            m_rtl = tmp_path / f"rtl_{m.mutant_id}"
            shutil.copytree(RTL_DIR, m_rtl)
            fpath = m_rtl / m.rel_file
            src = fpath.read_text()
            count = src.count(m.target)
            if count != 1:
                print(f"ERROR: {m.mutant_id} target matched {count} times in {m.rel_file}", file=sys.stderr)
                return 2
            fpath.write_text(src.replace(m.target, m.replacement, 1))

            mt0 = time.monotonic()
            passed, detail = run_bench(m.bench, m_rtl, build_dir, ivl_flags, timeout_s=args.timeout)
            dt = time.monotonic() - mt0
            is_killed = not passed
            if is_killed:
                killed += 1
            verdict = "KILLED" if is_killed else "SURVIVED"
            print(f"  [{verdict:8s}] {m.mutant_id} ({m.block}) {m.bench:20s} ({dt:4.2f}s) - {m.description}")
            if is_killed:
                print(f"             detector: {detail}")
            results.append((m, is_killed, detail, dt))

    total = len(MUTANTS)
    elapsed = time.monotonic() - t0
    score_pct = (100.0 * killed / total) if total else 0.0
    print(f"\n=== Summary: {killed}/{total} mutants KILLED ({score_pct:.1f}%) in {elapsed:.2f}s ===")

    if args.append_report is not None:
        now = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
        rev = subprocess.run(
            ["git", "rev-parse", "--short", "HEAD"], cwd=REPO_ROOT, capture_output=True, text=True
        ).stdout.strip()
        lines = []
        if not args.append_report.exists():
            lines.append("# RTL Mutation Testing Report\n\n")
            lines.append("> **Policy:** Append-only verification log generated by `scripts/run_mutations.py`. ")
            lines.append("All mutations execute against isolated temporary copies of `rtl/`; committed Gate G1 RTL is never altered.\n\n")
        lines.append(f"## Run — {now} (`HEAD {rev}`, Icarus Verilog)\n\n")
        lines.append(f"- **Mutation Kill Score:** **{killed}/{total} ({score_pct:.1f}%)** in `{elapsed:.2f}s`\n")
        lines.append(f"- **Baselines Verified:** {', '.join(f'`{b}`' for b in benches)}\n\n")
        lines.append("| ID | Block | Target File | Bench | Injected Fault | Outcome | Time |\n")
        lines.append("| :--- | :--- | :--- | :--- | :--- | :--- | ---: |\n")
        for m, is_killed, _detail, dt in results:
            outcome = "**KILLED**" if is_killed else "SURVIVED"
            lines.append(
                f"| `{m.mutant_id}` | `{m.block}` | `rtl/{m.rel_file}` | `{m.bench}` | {m.description} | {outcome} | `{dt:.2f}s` |\n"
            )
        lines.append("\n")
        args.append_report.parent.mkdir(parents=True, exist_ok=True)
        with args.append_report.open("a", encoding="utf-8") as fh:
            fh.writelines(lines)
        print(f"Appended report to {args.append_report}")

    return 0 if killed == total else 1


if __name__ == "__main__":
    raise SystemExit(main())
