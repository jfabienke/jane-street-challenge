"""Connect the flat GL waveform IDs to routed DEF segments, in microns."""

import hashlib
import re
import subprocess
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SUB = ROOT / "tinytapeout/tt_submission"
FINAL = ROOT / "tinytapeout/runs/wokwi/final"


def routes():
    # The DEF is a local hardening artifact. Require its companion GDS + netlist
    # to be byte-identical to the submission before using any coordinates.
    for folder, ext, subext in [("gds", "gds", "gds"), ("nl", "nl.v", "v")]:
        assert (
            next((FINAL / folder).glob("*." + ext)).read_bytes()
            == next(SUB.glob("*." + subext)).read_bytes()
        )
    source = next((FINAL / "def").glob("*.def")).read_text()
    assert "UNITS DISTANCE MICRONS 1000 ;" in source
    data = source.split("\nNETS ")[1].split("END NETS")[0]
    wire = re.compile(
        r"(?:ROUTED|NEW) Metal([1-4]) \( (\d+) (\d+)(?: \d+)? \) \( (\*|\d+) (\*|\d+)(?: \d+)? \)"
    )
    nets = {}
    for entry in data.split("\n    - ")[1:]:
        name = entry.split(" ", 1)[0].replace("\\", "")
        lines = []
        for layer, x, y, x1, y1 in wire.findall(entry):
            x1, y1 = (x if x1 == "*" else x1), (y if y1 == "*" else y1)
            lines.append([int(layer), int(x) / 1000, int(y) / 1000, int(x1) / 1000, int(y1) / 1000])
        if lines:
            nets[name] = lines
    assert len(nets) > 10000
    return nets


def read_trace(path):
    ids = defaultdict(list)
    events = defaultdict(list)
    with path.open() as f:
        for line in f:
            if line.startswith("$var "):
                _, _, w, code, name, *_ = line.split()
                ids[code].append((name.lstrip("\\"), int(w)))
            if line.startswith("$enddefinitions"):
                break
        for line in f:
            if line.startswith("#"):
                tick = int(line[1:])
            elif line[0] in "10xz":
                for name, _ in ids[line[1:].strip()]:
                    events[name].append((tick, line[0]))
            elif line[0] == "b":
                bits, code = line[1:].split()
                for name, w in ids[code]:
                    bits = bits.rjust(w, bits[0] if bits[0] in "xz" else "0")
                    for i, b in enumerate(reversed(bits)):
                        key = f"{name}[{i}]"
                        if not events[key] or events[key][-1][1] != b:
                            events[key].append((tick, b))
    return dict(events)


if __name__ == "__main__":
    import argparse
    import gzip
    import json

    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("work", type=Path)
    cli.add_argument("--protocol", choices=["spi", "usb", "eth"], default="spi")
    args = cli.parse_args()
    usb = args.protocol == "usb"
    eth = args.protocol == "eth"
    wave = read_trace(args.work / f"{args.protocol}.vcd")
    paths = routes()
    # Relative picoseconds. Origin is the rising core clock 6 cycles before issue.
    load = next(t for t, b in wave["u_core.u_sbb03.current_instr[46]"] if b == "1")
    edges = [t for t, b in wave["clk"] if b == "1"]
    start = edges[next(i for i, t in enumerate(edges) if t > load) - 6]
    end = edges[-1] if usb else start + 1_000_000
    keep = ("uio_in[", "u_core.u_sbb02.u_tx_stuffer.run_cnt[") if usb else ()
    if eth:
        start, end = edges[0], edges[-1] + 22500
        keep = ("ui_in[", "uo_out[", "u_core.u_sbb03.issue_valid", "u_core.timer0_running")

    tracks = {}
    for net, series in sorted(wave.items()):
        # The clock tree dominates long packets. Keep the primary clock.
        if (usb or eth) and net.startswith("clknet_"):
            continue
        before = [(t, b) for t, b in series if t <= start]
        changes = [(t - start, b) for t, b in series if start < t <= end]
        if not changes and not net.startswith(
            (
                "u_core.u_sbb03.current_instr[",
                "exec_pc[",
                "u_core.u_sbb01.tx_shift_val[",
                "u_core.tx_fifo_occ[",
                "uio_oe[",
                "uio_out[",
                *keep,
            )
        ):
            continue
        if eth and not net.startswith(
            ("u_core.", "exec_pc", "tx_", "uio_", "ui_", "uo_", "clk", "mem_")
        ):
            continue
        tracks[net] = [[(0, before[-1][1])] + changes, paths.get(net, []) if changes else []]
    sources = [next(SUB.glob("*." + e)) for e in ("v", "gds", "sdf.gz")]
    sources += [
        ROOT
        / (
            "hardware/tt-proto-wing/profiles/usb_ls.hex"
            if usb
            else "compiler/proto-asm/examples/spi_flash.hex"
        ),
        Path(__file__).with_name("usb_stimulus.sv" if usb else "stimulus.sv"),
    ]
    if eth:
        sources[-2:] = [
            ROOT / "firmware/host-bus/src/parallel.rs",
            ROOT / "sim/sessions/pico.py",
            ROOT / "sim/sessions/ethernet.py",
            ROOT / "firmware/host-bus/tests/e2e_tls13_10baset.rs",
            ROOT / "compiler/proto-asm/examples/eth_10baset.hex",
            Path(__file__).with_name("eth_stimulus.sv"),
        ]
    hashes = {str(f.relative_to(ROOT)): hashlib.sha256(f.read_bytes()).hexdigest() for f in sources}
    replay = {"sha256": hashes, "tracks": tracks}
    if eth:
        from eth import summarize

        replay["session"] = summarize(args.work)
    if usb or eth:
        # Keep the exact assembler output with the raw words. Rendering does
        # not require a Rust toolchain.
        result = subprocess.run(
            [
                "cargo",
                "run",
                "--quiet",
                "--locked",
                "--target-dir",
                args.work / "asm-build",
                "--manifest-path",
                ROOT / "compiler/proto-asm/Cargo.toml",
                "--",
                "--disasm",
                sources[-2],
            ],
            check=True,
            capture_output=True,
            text=True,
        )
        decoded = []
        for i, line in enumerate(result.stdout.splitlines()):
            text, pc = line.split(" // ")
            assert int(pc, 16) == i
            decoded.append(text)
        assert len(decoded) == len(sources[-2].read_text().splitlines())
        replay["disassembly"] = decoded
    data = json.dumps(replay, separators=(",", ":")).encode()
    file = Path(__file__).with_name(f"{args.protocol}.json.gz")
    file.write_bytes(gzip.compress(data, mtime=0))
    print(
        len(tracks),
        "signals,",
        sum(bool(x[1]) for x in tracks.values()),
        "routed,",
        file.stat().st_size,
        "bytes",
    )
