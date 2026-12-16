"""Check the tracked ASIC inputs and, optionally, a new Tiny Tapeout build."""

import argparse
import filecmp
import gzip
import json
from pathlib import Path

TT = Path(__file__).resolve().parents[1] / "tinytapeout"
TOP = "tt_um_jfabienke_proto_emu"


def require_file(path):
    if not path.is_file() or path.stat().st_size == 0:
        raise ValueError(f"Missing or empty submission artifact: {path}")


def check_build(directory, expected):
    for suffix in ("gds", "oas", "lef", "v"):
        require_file(directory / f"{TOP}.{suffix}")
    actual = json.loads((directory / "pdk.json").read_text())
    resolved = json.loads((directory / "resolved.json").read_text())
    for key in ("FLOW_NAME", "FLOW_VERSION", "PDK", "PDK_SOURCE", "PDK_VERSION"):
        if actual[key] != expected[key]:
            raise ValueError(f"{directory}: {key} {actual[key]} differs from submitted {expected[key]}")
    if (resolved["meta"]["librelane_version"], resolved["PDK"]) != (expected["FLOW_VERSION"], expected["PDK"]):
        raise ValueError(f"{directory}: LibreLane resolved.json disagrees with pdk.json")


def check_submission(tt=TT, rebuilt=None):
    sub = tt / "tt_submission"
    expected = json.loads((sub / "pdk.json").read_text())
    require_file(tt / "info.yaml")
    check_build(sub, expected)
    # The tracked SDF is the timing input used by simulation. Verify its gzip CRC.
    with gzip.open(sub / f"{TOP}__nom_slow_1p08V_125C.sdf.gz") as f:
        if not f.read():
            raise ValueError("Empty slow-corner SDF")
    # Keep detecting stale copies left by older local or standalone TT runs.
    legacy = tt / "test/gate_level_netlist.v"
    if (legacy.exists() or legacy.is_symlink()) and not filecmp.cmp(legacy, sub / f"{TOP}.v", shallow=False):
        raise ValueError(f"Stale gate netlist: {legacy} differs from the submission")
    # Raw parasitics are produced by hardening and intentionally excluded from Git.
    spef = sub / f"{TOP}.nom.spef"
    if spef.exists():
        require_file(spef)
    if rebuilt is not None:
        check_build(rebuilt, expected)
        require_file(rebuilt / spef.name)
    return expected


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rebuilt", type=Path, help="Additional tt_submission from a fresh hardening run")
    try:
        metadata = check_submission(rebuilt=parser.parse_args().rebuilt)
        print(f"Submission OK: {metadata['FLOW_NAME']} {metadata['FLOW_VERSION']}, "
              f"{metadata['PDK']} @ {metadata['PDK_VERSION']}")
    except (OSError, EOFError, ValueError, KeyError) as error:
        parser.exit(1, f"Submission check failed: {error}\n")
