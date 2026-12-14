"""Capture the annotated post-layout simulation using the project's SDF adapters."""

import argparse
import json
import os
import shutil
import subprocess as sp
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tinytapeout/test/sdf"))
import run_sdf_feasibility as sdf


def simulate(work, protocol):
    usb = protocol == "usb"
    stimulus = "usb_stimulus.sv" if usb else "stimulus.sv"
    success = "PASS USB SETUP 33 symbols SE0 J" if usb else "PASS 8 bits 9F"
    if protocol == "eth":
        stimulus, success = "eth_stimulus.sv", "PASS Ethernet SYN"
        frames = json.loads((work / "pio.json").read_text())["frames"]
        op, first, last, _ = frames[2]
        assert op == "TX" and [f[0] for f in frames[:2]] == ["TX", "RX"]
        pins = (work / "pins.txt").read_text().splitlines()
        (work / "syn.txt").write_text(f"{first} {last}\n" + "\n".join(pins[:last]) + "\n")
    pdk = Path(os.environ.get("PDK_ROOT", Path.home() / ".pdk"))
    udp, std = sdf.prepare_ivl_stdcell(pdk, work)
    sram = sdf.prepare_ivl_sram_wrap(work)
    delays = sdf.prepare_ivl_sdfs(work)[0]
    ivl = Path(shutil.which("iverilog")).parent.parent / "lib/ivl"
    flags = ["-B", ivl] if (ivl / "ivl").exists() else []
    sp.run(
        [
            "iverilog",
            *flags,
            "-s",
            "stimulus",
            "-g2012",
            "-gspecify",
            "-ginterconnect",
            "-Tmax",
            f'-DSDF_FILE="{delays}"',
            f'-DTRACE_FILE="{work}/{protocol}.vcd"',
            f'-DPINS_FILE="{work}/syn.txt"',
            "-o",
            work / f"{protocol}.vvp",
            udp,
            std,
            sdf.SRAM_CORE,
            sram,
            sdf.NETLIST,
            ROOT / "sim/flythrough" / stimulus,
        ],
        check=True,
        cwd=ROOT,
    )
    result = sp.run(
        ["vvp", work / f"{protocol}.vvp"],
        cwd=ROOT,
        check=False,
        stdout=sp.PIPE,
        stderr=sp.STDOUT,
        text=True,
    )
    (work / "sim.log").write_text(result.stdout)
    print(result.stdout[-750:])
    if result.returncode or success not in result.stdout or "SDF ERROR" in result.stdout:
        raise RuntimeError(f"Check {work}/sim.log")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("work", type=Path)
    cli.add_argument("--protocol", choices=["spi", "usb", "eth"], default="spi")
    args = cli.parse_args()
    dst = args.work.resolve()
    dst.mkdir(parents=True, exist_ok=True)
    simulate(dst, args.protocol)
