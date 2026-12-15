"""Check every requested Lean axiom report, including multiline bv_decide output."""

import re
import sys
from pathlib import Path

STANDARD = {"propext", "Quot.sound", "Classical.choice"}
NATIVE = {"Lean.ofReduceBool", "Lean.trustCompiler"}
CERTIFICATE = re.compile(r"ProtoSeqGL\.[A-Za-z0-9_.]+\._native\.bv_decide\.ax_\d+_\d+✝?")
REPORT = re.compile(
    r"^'([^']+)' (?:does not depend on any axioms|depends on axioms: \[([^\]]*)\])$",
    re.MULTILINE,
)


def audit(source: str, log: str, *, routed: bool) -> int:
    expected = re.findall(r"^#print axioms (\S+)$", source, re.MULTILINE)
    minimum = 4 if routed else 63
    if len(set(expected)) < minimum:
        raise ValueError(f"Expected at least {minimum} distinct theorem queries")

    seen = []
    for name, deps in REPORT.findall(log):
        seen.append(name)
        axioms = {a.strip() for a in deps.split(",") if a.strip()}
        certificates = {a for a in axioms if CERTIFICATE.fullmatch(a)} if routed else set()
        bad = axioms - STANDARD - certificates
        if routed:
            bad -= NATIVE
        if bad:
            raise ValueError(f"{name} uses disallowed axioms: {sorted(bad)}")
        if routed:
            print(f"  OK {name}: bv_decide dependencies={len(certificates)}")
    if seen != expected:
        raise ValueError(f"Incomplete or unexpected axiom reports: {len(seen)}/{len(expected)}")
    return len(seen)


if __name__ == "__main__":
    if sys.argv[1:] not in (["kernel"], ["routed"]):
        sys.exit("Usage: check_lean_axioms.py kernel|routed < Lean-output")
    routed = sys.argv[1] == "routed"
    root = Path(__file__).resolve().parents[1] / "formal"
    queries = root / ("lean-gl/check_axioms_gl.lean" if routed else "lean/check_axioms.lean")
    try:
        count = audit(queries.read_text(), sys.stdin.read(), routed=routed)
    except ValueError as exc:
        sys.exit(f"ERROR: {exc}")
    if routed:
        print(f"LEAN FULL-CHIP GL PASS: {count} theorems audited (0 sorry, 0 custom axioms).")
    else:
        print(f"LEAN FORMAL PASS: {count} theorems audited (0 sorry, 0 ofReduceBool, 0 custom axioms).")
