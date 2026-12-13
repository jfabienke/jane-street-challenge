#!/usr/bin/env python3
"""Post-P&R slow-corner SDF timing-annotation feasibility check for the 4x4
IHP SG13CMOS5L submission (tt_um_jfabienke_proto_emu).

Proves non-vacuous SDF timing annotation under Icarus Verilog 13.0
(`-gspecify -ginterconnect -Tmax`, without `-DFUNCTIONAL` or `-DUNIT_DELAY`)
by running three simulations at the configured clock against the OpenSTA 2.7.0 slow-corner SDF
(`nom_slow_1p08V_125C`, 1.08 V, 125 C):
  1. Unperturbed slow-corner SDF
  2. Perturbed +5.000 ns on output flip-flop `_23601_` (`CLK -> Q` driving `uo_out[0]`)
  3. Perturbed +3.000 ns on `u_sram` (`A_CLK -> A_DOUT` bus-wide slow max)

Asserts zero SDF annotation errors, functional pass (`CSR_CHIP_ID_REV == 0x53`
and 64-bit `u_sram[0x00] == 0xDEADBEEF_CAFEBABE`), and exact causal edge motion
(`+5.000 ns` on `uo_out[0]`, `+3.000 ns` on `u_sram.A_DOUT[1]`, `0.000 ns` cross-talk).
"""

from __future__ import annotations

import argparse
import gzip
import os
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SDF_GZ = REPO_ROOT / "tinytapeout/tt_submission/tt_um_jfabienke_proto_emu__nom_slow_1p08V_125C.sdf.gz"
NETLIST = REPO_ROOT / "tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v"
SRAM_CORE = REPO_ROOT / "tinytapeout/test/ihp_sram/RM_IHPSG13_1P_core_behavioral_bm_bist.v"
SRAM_WRAP = REPO_ROOT / "tinytapeout/test/ihp_sram/RM_IHPSG13_1P_256x64_c2_bm_bist.v"
TB_SV = Path(__file__).resolve().parent / "tb_sdf_feasibility.sv"


def prepare_ivl_stdcell(pdk_root: Path, work: Path) -> tuple[Path, Path]:
    udp = pdk_root / "ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/verilog/sg13cmos5l_udp.v"
    stdcell = pdk_root / "ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/verilog/sg13cmos5l_stdcell.v"
    if not udp.exists() or not stdcell.exists():
        raise FileNotFoundError(f"IHP SG13CMOS5L stdcell models not found under {pdk_root}")
    # Strip combinational `ifnone` edge-sensitive paths that Icarus 13.0 rejects with `sorry:`
    text = stdcell.read_text()
    cleaned = re.sub(r"^\s*ifnone\s*\n\s*\([^;]+;\s*\n", "", text, flags=re.M)
    cleaned = re.sub(r"^\s*ifnone\s*\([^;]+;\s*\n", "", cleaned, flags=re.M)
    ivl_stdcell = work / "sg13cmos5l_stdcell_ivl.v"
    ivl_stdcell.write_text(cleaned)
    return udp, ivl_stdcell


def prepare_ivl_sram_wrap(work: Path) -> Path:
    """Create an Icarus 12/13-compatible copy of the SRAM wrapper.

    Icarus 12 rejects `$setuphold` on vector data ports (`A_ADDR`, `A_DIN`,
    `A_BM`, and BIST equivalents) at elaboration time, even though Icarus does
    not enforce `TIMINGCHECK`s. Stripping those vector-port `$setuphold` lines
    and driving the corresponding `*_DELAY` wires directly in a temporary copy
    keeps the committed PDK model untouched and preserves the
    `(posedge A_CLK *> (A_DOUT : A_DIN))` IOPATH delay intact.
    """
    text = SRAM_WRAP.read_text()
    cleaned = re.sub(
        r"^\s*\$setuphold\([^\n]*\b(A_ADDR|A_DIN|A_BM|A_BIST_ADDR|A_BIST_DIN|A_BIST_BM)\b[^\n]*;\s*\n",
        "",
        text,
        flags=re.M,
    )
    wire_assigns = (
        "    assign A_ADDR_DELAY = A_ADDR;\n"
        "    assign A_DIN_DELAY = A_DIN;\n"
        "    assign A_BM_DELAY = A_BM;\n"
        "    assign A_BIST_ADDR_DELAY = A_BIST_ADDR;\n"
        "    assign A_BIST_DIN_DELAY = A_BIST_DIN;\n"
        "    assign A_BIST_BM_DELAY = A_BIST_BM;\n\n"
        "    specify"
    )
    cleaned = cleaned.replace("    specify", wire_assigns, 1)
    ivl_sram = work / "RM_IHPSG13_1P_256x64_c2_bm_bist_ivl.v"
    ivl_sram.write_text(cleaned)
    return ivl_sram


def prepare_ivl_sdfs(work: Path) -> tuple[Path, Path, Path, str, str]:
    if not SDF_GZ.exists():
        raise FileNotFoundError(f"Missing slow-corner SDF archive: {SDF_GZ}")
    raw_sdf = gzip.decompress(SDF_GZ.read_bytes()).decode("utf-8")

    # Collapse u_sram's 64 per-bit `IOPATH A_CLK A_DOUT[0..63]` lines to the
    # conservative slow-corner worst-case bus-wide arc `IOPATH A_CLK A_DOUT`
    # matching RM_IHPSG13_1P_256x64_c2_bm_bist.v:154 (Icarus 13.0 SDF parser
    # does not support bit-indexed ports in IOPATH).
    m = re.search(
        r'(\(CELL\s*\n\s*\(CELLTYPE "RM_IHPSG13_1P_256x64_c2_bm_bist"\)\s*\n\s*\(INSTANCE u_sram\))([\s\S]*?)(\n \)\n)',
        raw_sdf,
    )
    if not m:
        raise RuntimeError("Could not locate u_sram CELL block in slow-corner SDF")
    triples = re.findall(r"\(IOPATH A_CLK A_DOUT\[\d+\] \(([^)]+)\) \(([^)]+)\)\)", m.group(2))
    if len(triples) != 64:
        raise RuntimeError(f"Expected 64 u_sram A_DOUT arcs, found {len(triples)}")

    def max_triple(tlist: list[str]) -> str:
        vals = [[float(x) for x in t.split(":")] for t in tlist]
        return ":".join(f"{max(v[i] for v in vals):.3f}" for i in range(3))

    rise_max = max_triple([r for r, _ in triples])
    fall_max = max_triple([f for _, f in triples])
    sram_block = (
        m.group(1)
        + "\n  (DELAY\n   (ABSOLUTE\n"
        + f"    (IOPATH A_CLK A_DOUT ({rise_max}) ({fall_max}))\n"
        + "   )\n  )"
        + m.group(3)
    )
    base_sdf = raw_sdf[: m.start()] + sram_block + raw_sdf[m.end() :]

    real_path = work / "nom_slow_ivl.sdf"
    real_path.write_text(base_sdf)

    # Perturbation 1: +5.000 ns on _23601_ CLK->Q (driving uo_out[0])
    def add_ns(triple: str, delta: float) -> str:
        return ":".join(f"{float(x) + delta:.3f}" for x in triple.split(":"))

    m_ff = re.search(
        r"(  \(INSTANCE _23601_\)\n  \(DELAY\n   \(ABSOLUTE\n    \(IOPATH CLK Q )"
        r"\(([^)]+)\) \(([^)]+)\)\)",
        base_sdf,
    )
    if not m_ff:
        raise RuntimeError("Expected _23601_ CLK->Q IOPATH block not found in SDF")
    old_ff = m_ff.group(0)
    new_ff = f"{m_ff.group(1)}({add_ns(m_ff.group(2), 5.0)}) ({add_ns(m_ff.group(3), 5.0)}))"
    plus5_path = work / "nom_slow_ivl_ff_plus5ns.sdf"
    plus5_path.write_text(base_sdf.replace(old_ff, new_ff, 1))

    # Perturbation 2: +3.000 ns on u_sram A_CLK->A_DOUT
    old_sram = f"(IOPATH A_CLK A_DOUT ({rise_max}) ({fall_max}))"
    new_sram = f"(IOPATH A_CLK A_DOUT ({add_ns(rise_max, 3.0)}) ({add_ns(fall_max, 3.0)}))"
    sram3_path = work / "nom_slow_ivl_sram_plus3ns.sdf"
    sram3_path.write_text(base_sdf.replace(old_sram, new_sram, 1))

    return real_path, plus5_path, sram3_path, rise_max, fall_max


def run_case(name: str, sdf_path: Path, udp: Path, stdcell: Path, sram_wrap: Path, work: Path, half_period: float) -> dict:
    vvp_out = work / f"sim_{name}.vvp"
    compile_cmd = [
        "iverilog",
        "-g2012",
        "-gspecify",
        "-ginterconnect",
        "-Tmax",
        f"-DHALF_PERIOD={half_period:.4f}",
        f'-DSDF_FILE="{sdf_path}"',
        "-o",
        str(vvp_out),
        str(udp),
        str(stdcell),
        str(SRAM_CORE),
        str(sram_wrap),
        str(NETLIST),
        str(TB_SV),
    ]
    res_c = subprocess.run(compile_cmd, capture_output=True, text=True)
    if res_c.returncode != 0:
        raise RuntimeError(f"iverilog failed for {name}:\n{res_c.stderr}")

    res_r = subprocess.run(["vvp", str(vvp_out)], capture_output=True, text=True)
    log = res_r.stdout + "\n" + res_r.stderr
    if res_r.returncode != 0 or "PASS: Timed slow-corner SDF CSR + SRAM feasibility test" not in log:
        raise RuntimeError(f"vvp failed for {name} (rc={res_r.returncode}):\n{log[-1200:]}")

    sdf_errors = len(re.findall(r"SDF ERROR", log))
    timingcheck_warns = len(re.findall(r"TIMINGCHECK not supported", log))
    m_uo0 = re.search(r"EDGE uo_out\[0\] rise #1 at t=[0-9.]+ ns \(clk_to_uo0=([0-9.]+) ns\)", log)
    m_sram = re.search(r"EDGE u_sram\.A_DOUT\[1\] rise #1 at t=[0-9.]+ ns \(clk_to_sram_dout=([0-9.]+) ns\)", log)
    if not m_uo0 or not m_sram:
        raise RuntimeError(f"Missing expected EDGE measurements in {name} log")
    if sdf_errors != 0:
        raise RuntimeError(f"Encountered {sdf_errors} SDF ERRORs in {name}")

    return {
        "name": name,
        "clk_to_uo0_ns": float(m_uo0.group(1)),
        "clk_to_sram_dout_ns": float(m_sram.group(1)),
        "sdf_errors": sdf_errors,
        "timingcheck_warnings": timingcheck_warns,
    }


def run_usb_host(sdf: Path, udp: Path, stdcell: Path, sram_wrap: Path, work: Path, phases_ps: list[int], timeout_s: int = 900) -> None:
    """Run the same wire-level BFM on the routed netlist at the 48 MHz USB profile."""
    sim = REPO_ROOT / "sim"
    rtl = REPO_ROOT / "rtl/include"
    image = work / "usb_fs.vvp"
    words = (REPO_ROOT / "compiler/proto-asm/examples/usb_fs_host.hex").read_text().split()
    if not 0 < len(words) <= 256:
        raise ValueError("Invalid host program length")
    build = subprocess.run([
        "iverilog", "-g2012", "-gspecify", "-ginterconnect", "-Tmax",
        "-s", "tb_usb_fs_host", "-I", rtl, f'-DUSB_HOST_SDF="{sdf}"',
        f"-DUSB_HOST_WORDS={len(words)}", "-o", image, rtl / "proto_pkg.sv",
        udp, stdcell, SRAM_CORE, sram_wrap, NETLIST, "regress/tb_usb_fs_host.sv",
    ], cwd=sim, capture_output=True, text=True)
    if build.returncode:
        raise RuntimeError(build.stderr[-2000:])

    def simulate(phase_ps: int) -> None:
        # Each process boots the same image through the pins, with a fresh
        # peripheral clock. Offset zero exercises capture on the earlier edge.
        run = subprocess.run(["vvp", "-N", image, f"+phase={phase_ps}", "+bitps=83336"],
                             cwd=sim, capture_output=True, text=True, timeout=timeout_s)
        log = run.stderr + run.stdout
        if (run.returncode or "REGRESS PASS: tb_usb_fs_host" not in log
                or "SDF ERROR" in log or "[FAIL]" in log
                or f"SDF host booted {len(words)} words" not in log):
            raise RuntimeError(f"Slow-corner USB FS host failed at {phase_ps} ps\n{log[-2400:]}")
        print(f"PASS USB FS host @ 48 MHz, {len(words)} words, phase {phase_ps} ps, 0 SDF errors, "
              f"{log.count('TIMINGCHECK not supported')} unsupported timing checks", flush=True)

    workers = max(1, min(len(phases_ps), os.cpu_count() or 2))
    with ThreadPoolExecutor(max_workers=workers) as pool:
        list(pool.map(simulate, phases_ps))


def main() -> int:
    import json

    tt_cfg = json.loads((REPO_ROOT / "tinytapeout/src/config.json").read_text())
    default_period = float(tt_cfg.get("CLOCK_PERIOD", 20.0))

    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--pdk-root", default=os.environ.get("PDK_ROOT", str(Path.home() / ".pdk")))
    ap.add_argument("--period-ns", type=float, default=default_period)
    ap.add_argument("--usb-host", action="store_true", help="Also run the full FS hub bench at 48 MHz")
    ap.add_argument("--usb-only", action="store_true", help="Run only the USB FS host SDF phase(s), skipping the 3 perturbation checks")
    ap.add_argument("--usb-phase-ps", type=int, action="append",
                    help="USB launch offset in ps (repeatable, defaults to 0, 1000, 10417, 19834)")
    ap.add_argument("--timeout", type=int, default=900, help="Per-phase vvp timeout in seconds (default: 900)")
    args = ap.parse_args()
    phases = args.usb_phase_ps or [0, 1000, 10417, 19834]
    if any(not 0 <= phase < 20834 for phase in phases):
        ap.error("USB launch offset must lie in [0, 20834) ps")
    pdk_root = Path(args.pdk_root)
    half_period = args.period_ns / 2.0

    with tempfile.TemporaryDirectory(prefix="protoseq_sdf_") as td:
        work = Path(td)
        udp, ivl_stdcell = prepare_ivl_stdcell(pdk_root, work)
        ivl_sram_wrap = prepare_ivl_sram_wrap(work)
        real_sdf, plus5_sdf, sram3_sdf, rise_max, fall_max = prepare_ivl_sdfs(work)

        print("==========================================================================")
        print(f"  Post-P&R Slow-Corner SDF Timing-Annotation Feasibility Check ({1000.0/args.period_ns:.2f} MHz / {args.period_ns:.2f} ns)")
        print(f"  Corner : nom_slow_1p08V_125C (1.08 V, 125 C) | u_sram max=({rise_max})/({fall_max}) ns")
        print("==========================================================================")

        if args.usb_host or args.usb_only or args.usb_phase_ps:
            run_usb_host(real_sdf, udp, ivl_stdcell, ivl_sram_wrap, work, phases, timeout_s=args.timeout)
        if args.usb_only:
            return 0

        r_real = run_case("real", real_sdf, udp, ivl_stdcell, ivl_sram_wrap, work, half_period)
        r_ff5 = run_case("ff_plus5ns", plus5_sdf, udp, ivl_stdcell, ivl_sram_wrap, work, half_period)
        r_sr3 = run_case("sram_plus3ns", sram3_sdf, udp, ivl_stdcell, ivl_sram_wrap, work, half_period)

        for r in (r_real, r_ff5, r_sr3):
            print(
                f"  [{r['name']:12s}] clk->uo_out[0] = {r['clk_to_uo0_ns']:.3f} ns | "
                f"clk->u_sram.A_DOUT[1] = {r['clk_to_sram_dout_ns']:.3f} ns | "
                f"SDF_ERRORS={r['sdf_errors']} | TIMINGCHECK_WARNS={r['timingcheck_warnings']}"
            )

        d_ff_uo0 = r_ff5["clk_to_uo0_ns"] - r_real["clk_to_uo0_ns"]
        d_ff_sram = r_ff5["clk_to_sram_dout_ns"] - r_real["clk_to_sram_dout_ns"]
        d_sr_sram = r_sr3["clk_to_sram_dout_ns"] - r_real["clk_to_sram_dout_ns"]
        d_sr_uo0 = r_sr3["clk_to_uo0_ns"] - r_real["clk_to_uo0_ns"]

        assert abs(d_ff_uo0 - 5.000) < 0.005, f"Expected +5.000 ns shift on uo_out[0], got {d_ff_uo0:+.3f} ns"
        assert abs(d_ff_sram) < 0.005, f"Unexpected SRAM shift during FF perturbation: {d_ff_sram:+.3f} ns"
        assert abs(d_sr_sram - 3.000) < 0.005, f"Expected +3.000 ns shift on u_sram, got {d_sr_sram:+.3f} ns"
        assert abs(d_sr_uo0) < 0.005, f"Unexpected uo_out[0] shift during SRAM perturbation: {d_sr_uo0:+.3f} ns"

        print("--------------------------------------------------------------------------")
        print(f"  PASS: _23601_ (+5.000 ns) moved uo_out[0] by {d_ff_uo0:+.3f} ns (u_sram delta {d_ff_sram:+.3f} ns)")
        print(f"  PASS: u_sram  (+3.000 ns) moved A_DOUT[1] by {d_sr_sram:+.3f} ns (uo_out delta {d_sr_uo0:+.3f} ns)")
        print("==========================================================================")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
