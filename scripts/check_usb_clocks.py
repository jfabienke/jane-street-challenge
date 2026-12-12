#!/usr/bin/env python3
"""Replay both USB peripheral models with independent response bit clocks."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from itertools import product
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RTL = ROOT / "rtl"
SIM = ROOT / "sim"
PHASES = (0.05, 0.20, 0.30, 0.40, 0.55, 0.65, 0.80, 0.95)
RATES_PPM = (-2000, -1000, 0, 1000, 2000)


def compile_bench(work, speed):
    name = f"tb_usb_{speed}_host"
    image = work / name
    ivl = ["-B", "/opt/zb/lib/ivl"] if Path("/opt/zb/lib/ivl").is_dir() else []
    result = subprocess.run(
        ["iverilog", *ivl, "-g2012", "-I", RTL / "include", "-s", name, "-o", image,
         RTL / "include/proto_pkg.sv", *sorted(RTL.glob("sbb*/*.sv")),
         RTL / "proto_core.sv", SIM / "regress" / f"{name}.sv"],
        cwd=SIM, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(result.stderr)
    return image


def replay_turnaround(work):
    """Recreate the pre-fix IN dispatch and isolate its effect on the same RTL."""
    bench = compile_bench(work, "fs")
    asm = ROOT / "compiler/proto-asm"
    source = (asm / "examples/usb_fs_host.pasm").read_text()
    before, _, remainder = source.partition("flag0_hi:")
    _, label, after = remainder.partition("tx_out_zlp:")
    if not label:
        raise RuntimeError("Cannot locate the full-speed IN dispatch")
    original = work / "original.pasm"
    original.write_text(before + """flag0_hi:
    branch_abs tx_out_zlp if pin_high
    nop
    branch_abs rx_enter always
    nop

""" + label + after)

    # The bench reads ../compiler/proto-asm/examples relative to its working
    # directory. Mirror that layout only for the historical negative control.
    old_sim = work / "sim"
    old_sim.mkdir()
    old_hex = work / "compiler/proto-asm/examples/usb_fs_host.hex"
    old_hex.parent.mkdir(parents=True)
    subprocess.run(["cargo", "run", "--quiet", "--locked", "--manifest-path",
                    asm / "Cargo.toml", "--", original, "-o", old_hex], check=True)
    digest = sha256(old_hex.read_bytes()).hexdigest()
    if digest != "68ce0db4e986564261141a5ba52651172c1c36333c01d73e286a684107567aa5":
        raise RuntimeError("Reassembly differs from the original 224-word image")

    for version, cwd in (("original", old_sim), ("revised", SIM)):
        for capture in ("nominal", "early"):
            args = ["vvp", "-N", bench, "+bitps=83336", "+phase=10417"]
            if capture == "early":
                args.append("+early_capture")
            run = subprocess.run(args, cwd=cwd, text=True, capture_output=True, timeout=60)
            log = run.stdout + run.stderr
            passed = "REGRESS PASS: tb_usb_fs_host" in log
            if cwd == old_sim and capture == "early":
                expected = "[FAIL] Hub Desc[0..7]: PID=0x40"
                ok = run.returncode > 0 and not passed and expected in log
                result = "PID 0x40, reproduced missed SYNC"
            else:
                ok = (run.returncode == 0 and passed and "[FAIL]" not in log
                      and "[PASS] Hub Desc[0..7]: PID=0x4b" in log)
                result = "PID 0x4B, enumeration passed"
            if not ok:
                raise RuntimeError(f"Unexpected {version} {capture} result\n{log[-1800:]}")
            print(f"{version:8}  {capture:7}  {result}")


def sweep(work, speed, clock_ps, ticks):
    image = compile_bench(work, speed)
    name = image.name
    # At full speed also reproduce the earlier input capture observed
    # with slow-corner clock insertion delay, without needing the PDK.
    captures = ("nominal", "early") if speed == "fs" else ("nominal",)

    def simulate(params):
        capture, rate, phase = params
        period = round(ticks * clock_ps / (1 + rate / 1e6))
        args = ["vvp", "-N", image, f"+bitps={period}", f"+phase={round(phase * clock_ps)}"]
        if capture == "early":
            args.append("+early_capture")
        run = subprocess.run(
            args,
            cwd=SIM, text=True, capture_output=True, timeout=60)
        if run.returncode or f"REGRESS PASS: {name}" not in run.stdout or "[FAIL]" in run.stdout:
            reason = next((line for line in run.stdout.splitlines() if "[FAIL]" in line),
                          (run.stdout + run.stderr)[-300:])
            print(f"{speed} {capture} {rate:+} ppm phase {phase}T {reason}", flush=True)
            return False
        return True

    with ThreadPoolExecutor(max_workers=5) as pool:
        results = list(pool.map(simulate, product(captures, RATES_PPM, PHASES)))
    print(f"{name} {sum(results)}/{len(results)} independent device clock cases passed", flush=True)
    return all(results)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--replay-turnaround", action="store_true",
                        help="Compare original and revised USB FS microcode on the same RTL")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as work:
        if args.replay_turnaround:
            replay_turnaround(Path(work))
            raise SystemExit(0)
        # Match the rounded 1 ps timescale of each SV oscillator.
        fs = sweep(Path(work), "fs", 20834, 4)
        ls = sweep(Path(work), "ls", 41666, 16)
        raise SystemExit(0 if fs and ls else 1)
