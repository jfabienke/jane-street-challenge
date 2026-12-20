#!/usr/bin/env python3
"""Exercise the CLI, assemble each advertised PIO program and replay pin traces."""

import argparse
import json
import re
import subprocess as sp
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DSL = ROOT / "compiler/proto-dsl"
BRIDGE = ROOT / "firmware/pico-bridge"
LANES = {
    "uart_tx",
    "midi",
    "i2c_eeprom",
    "i2c_eeprom_looped",
    "spi_flash",
    "jtag",
    "apa102",
    "sent_frame",
    "dmx512",
    "lin",
    "lin_2_2",
    "ws2812b",
    "dshot600",
    "irda_sir",
}


def pairwise(seq):
    # The Xcode command line tools still ship Python 3.9.
    for i in range(1, len(seq)):
        yield seq[i - 1], seq[i]


def run(code, pulls, samples=(), *, left=False, limit=5000, auto=None):
    """Execute the subset used by these lanes, including delay slots and wrap.
    Trace rows are SIDE, OUT (or PINDIRS), and the cumulative IN sample count.
    Pulls are already aligned in the host's shift direction.
    """
    pulls, samples = iter(pulls), iter(samples)
    x = y = pc = pin = side = osr = used = 0
    trace, read = [], []
    while len(trace) < limit:
        word = code[pc]
        op, dst, arg = word >> 13, (word >> 5) & 7, word & 31
        if word & 0x1000:
            side = (word >> 11) & 1
        pc = (pc + 1) % len(code)
        if op == 4 and word & 128 or op == 3 and auto and used % auto == 0:
            osr = next(pulls, None)
            if osr is None:
                break
        if op == 0:
            assert dst in (0, 1, 2, 4)
            if (True, not x, x != 0, False, y != 0)[dst]:
                pc = arg
            if dst == 2:
                x = (x - 1) & 0xFFFFFFFF
            elif dst == 4:
                y = (y - 1) & 0xFFFFFFFF
        elif op == 2:
            assert dst == 0 and arg == 1
            read.append(next(samples))
        elif op in (3, 7):
            if op == 3:
                n = arg or 32
                arg = osr >> (32 - n) if left else osr & ((1 << n) - 1)
                osr = (osr << n) & 0xFFFFFFFF if left else osr >> n
                used += n
            if dst == 1:
                x = arg
            elif dst == 2:
                y = arg
            else:
                assert dst in (0, 4)
                pin = arg
        elif op == 5:
            assert word & 255 == 0x42  # MOV Y,Y
        else:
            assert op == 4
        trace.extend([(side, pin, len(read))] * (((word >> 8) & 7) + 1))
    assert len(trace) < limit
    return trace, read


def bits(value, count):
    return [(value >> i) & 1 for i in range(count)]


def check_pins(name, code):
    if name in ("uart_tx", "midi", "lin", "lin_2_2", "dmx512"):
        framed = name not in ("uart_tx", "midi")
        trace, _ = run(code, ([1] if framed else []) + [0x55, 0xA3])
        # These lanes map SET/OUT and side-set to the same pad.
        start = 8
        if framed:
            start = 2 + (27 if name == "dmx512" else 14) * 8
            assert (
                sum(1 for s, _, _ in trace[:start] if not s)
                == (24 if name == "dmx512" else 13) * 8
            )
        for b in (0x55, 0xA3):
            assert [v[0] for v in trace[start : start + 8]] == [0] * 8, (
                name,
                start,
                trace[start : start + 9],
            )
            assert [v[1] for v in trace[start + 8 : start + 72]] == [
                i for i in bits(b, 8) for _ in range(8)
            ]
            start += 88 if name == "dmx512" else 80
    elif name.startswith("i2c_"):
        data = [0xA0, 0, 0x10, 0xDE, 0xAD, 0xBE, 0xEF]
        trace, read = run(
            code, [(v ^ 255) << 24 for v in data], [0, 0, 1, 0, 0, 1, 0], left=True
        )
        rising = [1 - b[1] for a, b in pairwise(trace) if a[0] and not b[0]]
        assert rising == [bit for v in data for bit in bits(v, 8)[::-1] + [1]] + [0]
        assert trace[0][:2] == trace[-1][:2] == (0, 0) and read == [0, 0, 1, 0, 0, 1, 0]
    elif name == "jtag":
        expected = bits(0x0BC12477, 32)
        trace, read = run(code, [0x5F, 0x80000000], expected)
        tms = [b[1] for a, b in pairwise(trace) if not a[0] and b[0]]
        assert tms == [1] * 5 + [0, 1, 0, 0] + [0] * 31 + [1, 1, 0] and read == expected
    elif name in ("spi_flash", "apa102"):
        n = 8 if name == "spi_flash" else 32
        trace, read = run(code, [0x9FE157A3], bits(0x85, 8), left=True, auto=n)
        assert [x[0] for x in trace] == ([0] * 4 + [1] * 4) * n
        assert [x[1] for x in trace[4::8]] == bits(0x9FE157A3, 32)[::-1][:n]
        assert read == (bits(0x85, 8) if n == 8 else [])
    elif name in ("ws2812b", "dshot600"):
        n = 24 if name == "ws2812b" else 16
        trace, _ = run(code, [0x82F5CC00], left=True, auto=n)
        assert len(trace) == 8 * n
        assert [
            sum(t[0] for t in trace[i : i + 8]) for i in range(0, len(trace), 8)
        ] == [(5 if n == 24 else 6) if b else 3 for b in bits(0x82F5CC00, 32)[::-1][:n]]
    elif name == "sent_frame":
        trace, _ = run(code, [49, 5, 20, 5])
        falls = [i + 1 for i, (a, b) in enumerate(pairwise(trace)) if a[0] and not b[0]]
        assert [b - a for a, b in pairwise(falls)] == [56 * 8, 12 * 8, 27 * 8]
        assert all([t[0] for t in trace[i : i + 41]] == [0] * 40 + [1] for i in falls)
    elif name == "irda_sir":
        trace, _ = run(code, [0x2AA], auto=10)
        assert [t[0] for t in trace] == ([0] * 2 + [1] * 3 + [0] * 27) * 5
    else:
        raise AssertionError(name)


def build_catalog(tmp, names, write):
    """Derive board bindings from the actual compiler exports, never a parallel list."""
    host = ROOT / "firmware/host-bus"
    images = ROOT / "compiler/proto-asm/examples"
    aliases = {"smbus_pec_write": "smbus_pec", "can_2_0b": "can"}
    out = [
        "// Generated by scripts/check_protocol_backends.py --write. Do not edit.",
        "use super::Binding;",
        "use host_bus::codecs::*;",
        "",
    ]
    summary = [
        "# Protocol backends",
        "",
        "All 65 profiles have [Rust codecs](../host-bus/src/codecs/) and a [Pico binding](src/catalog.rs) for the shared PIO host bus. The ASIC executes the wire protocol at the listed core clock. The [bench fixtures](README.md#protocol-fixtures) use separate timing overrides.",
        "",
        "A named standalone lane can also drive pins directly from RP2040 or RP2350 PIO. The lane column describes the exact transaction covered by assembly and pin replay. ASIC entries require the shared bus. Compilation and upload tests do not establish physical interoperability.",
        "",
        "Regenerate this table and the bindings from the repository root with `python3 scripts/check_protocol_backends.py --write`.",
        "",
        "| Profile | Core MHz | VLIW words | Rust codec types | Standalone PIO |",
        "|---|---:|---:|---|---|",
    ]
    paths = []
    build = sp.check_output(
        [
            "cargo",
            "build",
            "--quiet",
            "--locked",
            "--message-format=json",
            "--manifest-path",
            ROOT / "compiler/proto-asm/Cargo.toml",
        ],
        text=True,
    )
    assembler = next(
        m["executable"]
        for m in map(json.loads, build.splitlines())
        if m.get("executable") and m["target"]["name"] == "proto-asm"
    )
    for name in names:
        source = (tmp / f"{name}.rs").read_text()
        codecs = re.findall(
            r"^pub type Selected(?:Codec|Data) = crate::codecs::(\w+);",
            source,
            re.MULTILINE,
        )
        desc = re.search('SESSION_PATTERN_DESC: .*? = "(.*?)"', source)[1]
        assert codecs == desc.split(":")[1].split("+"), name
        paths.append(f'#[path="{name}.rs"] pub mod {name};')
        csr = json.loads((tmp / f"{name}.json").read_text())
        regs = ", ".join(f"({v['addr']}, 0x{v['value']:02x})" for v in csr["csrs"])
        image = aliases.get(name, name)
        dest = tmp / f"{name}.hex"
        sp.run([assembler, tmp / f"{name}.pasm", "-o", dest], check=True)
        words = dest.read_text().split()
        assert 0 < len(words) <= 256 and all(
            re.fullmatch(r"[a-fA-F0-9]{16}", w) for w in words
        ), name
        if name in {"uart_tx", "dmx512", "lin_2_2"}:
            data = json.dumps(dest.read_text())
        else:
            assert dest.read_bytes() == (images / f"{image}.hex").read_bytes(), name
            data = f'include_str!("../../../compiler/proto-asm/examples/{image}.hex")'
        lane = "ASIC"
        if name in LANES:
            lane = (
                (tmp / f"{name}.pio")
                .read_text()
                .split(".program ", 1)[1]
                .splitlines()[1]
                .removeprefix("; ")
            )
        codec_names = ", ".join(f"`{c}`" for c in codecs)
        summary.append(
            f"| `{name}` | {csr['core_clock_hz'] / 1e6:g} | {len(words)} | {codec_names} | {lane} |"
        )
        out.append(
            f'pub const {name.upper()}: Binding<{", ".join(codecs)}> = Binding::new("{name}", {csr["core_clock_hz"]}, &[{regs}], {data});'
        )
    out += [
        "",
        "pub const ALL: &[super::Program] = &[",
        *(f"    {n.upper()}.program," for n in names),
        "];",
        "",
    ]
    for file, content in [
        (BRIDGE / "PROTOCOLS.md", "\n".join(summary) + "\n"),
        (BRIDGE / "src/catalog.rs", "\n".join(out)),
        (host / "src/generated_host.rs", (tmp / "eth_10baset.rs").read_text()),
    ]:
        if write:
            file.write_text(content)
        if content != file.read_text():
            raise SystemExit(f"stale {file}, run with --write")
    # Compile all generated modules against the real host library without std.
    lib = tmp / "libhost_bus.rlib"
    rustc = [
        "rustc",
        "--edition=2024",
        "--crate-type=lib",
        "--target",
        "thumbv6m-none-eabi",
    ]
    sp.run(
        [*rustc, "--crate-name", "host_bus", host / "src/lib.rs", "-o", lib], check=True
    )
    root = tmp / "profiles.rs"
    root.write_text("#![no_std]\npub use host_bus::*;\n" + "\n".join(paths))
    sp.run(
        [
            *rustc,
            "--extern",
            f"host_bus={lib}",
            root,
            "--emit=metadata",
            "-o",
            tmp / "profiles.rmeta",
        ],
        check=True,
    )
    print(
        f"Rust: {len(names)} generated no_std modules typechecked on thumbv6m-none-eabi"
    )


def main(tmp):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--write", action="store_true", help="refresh checked-in firmware exports"
    )
    opts = parser.parse_args()
    sp.run(["dune", "build", "bin/main.exe"], cwd=DSL, check=True)
    exe = DSL / "_build/default/bin/main.exe"
    table = sp.check_output([exe, "--asic-vs-pio"], text=True)
    names = re.findall(r"^\| `(\w+)`", table, re.MULTILINE)
    assert len(set(names)) == len(names) == 65
    for name in names:
        path = tmp / name
        cmd = [
            exe,
            "--spec",
            name,
            "--out-pasm",
            path.with_suffix(".pasm"),
            "--out-rust",
            path.with_suffix(".rs"),
            "--out-csr",
            path.with_suffix(".json"),
        ]
        sp.run(cmd, check=True)
        assert (
            json.loads(path.with_suffix(".json").read_text())["transport"]["kind"]
            == "pio_parallel_host_bus"
        )
        lane = path.with_suffix(".pio")
        proc = sp.run(
            [exe, "--spec", name, "--out-pio", lane], capture_output=True, check=False
        )
        if name in LANES:
            assert proc.returncode == 0 and lane.exists(), (name, proc.stderr)
        else:
            assert (
                proc.returncode == 1
                and b"PIO ERROR" in proc.stderr
                and not lane.exists()
            ), name
    sentinel = tmp / "no-change.rs"
    sentinel.write_text("unchanged")
    proc = sp.run(
        [
            exe,
            "--spec",
            "can_2_0b",
            "--out-pio",
            tmp / "bad.pio",
            "--out-rust",
            sentinel,
        ],
        capture_output=True,
        check=False,
    )
    assert proc.returncode == 1 and sentinel.read_text() == "unchanged"
    build_catalog(tmp, names, opts.write)
    words = sp.check_output(
        [
            "cargo",
            "run",
            "--quiet",
            "--locked",
            "--example",
            "assemble",
            "--",
            *sorted(tmp.glob("*.pio")),
        ],
        cwd=BRIDGE,
        text=True,
    )
    programs = {
        k.removesuffix("_lane"): json.loads(v)
        for k, v in (line.split(" ", 1) for line in words.splitlines())
    }
    assert set(programs) == LANES
    for name, code in programs.items():
        check_pins(name, code)
    print(
        f"Standalone PIO: {len(programs)} assembled and replayed, {len(names) - len(programs)} rejected"
    )


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        main(Path(work))
