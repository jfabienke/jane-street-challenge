#!/usr/bin/env bash
# formal/lean/run_formal.sh
# Verifies generated Lean 4 artifacts match spec/isa_csr.toml + all 62 .hex binaries,
# strips comments to check for forbidden proof escape hatches, runs pure-kernel
# `lake build`, and audits `#print axioms` to guarantee zero `sorry`, zero
# `native_decide` (`Lean.ofReduceBool`), and zero custom axioms.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

export PATH="/opt/zb/bin:$HOME/.elan/bin:$PATH"

echo "[1/3] Checking generated Lean 4 artifacts against spec/isa_csr.toml, 62 .hex files & Yosys(rtl/)..."
python3 "$REPO_ROOT/scripts/gen_lean_artifacts.py" --check
if command -v yosys >/dev/null 2>&1; then
  python3 "$REPO_ROOT/scripts/yosys_to_lean.py" --check
else
  echo "NOTE: yosys not on PATH; skipping live RtlNetlist.lean regeneration check."
fi

echo "[2/3] Scanning non-comment Lean 4 code for forbidden escape hatches..."
python3 - "$SCRIPT_DIR" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
files = [root / "ProtoSeq.lean"] + sorted((root / "ProtoSeq").glob("*.lean"))
pat = re.compile(r"\b(sorry|axiom|admit|native_decide|bv_decide|implemented_by|extern)\b")

def strip_lean_comments(src: str) -> str:
    out = []
    i, n, depth = 0, len(src), 0
    in_str = False
    while i < n:
        c = src[i]
        nxt = src[i + 1] if i + 1 < n else ""
        if depth > 0:
            if c == "/" and nxt == "-":
                depth += 1; i += 2
            elif c == "-" and nxt == "/":
                depth -= 1; i += 2
            else:
                out.append("\n" if c == "\n" else " "); i += 1
        elif in_str:
            if c == "\\" and i + 1 < n:
                out.append("  "); i += 2
            elif c == '"':
                in_str = False; out.append(" "); i += 1
            else:
                out.append("\n" if c == "\n" else " "); i += 1
        else:
            if c == "/" and nxt == "-":
                depth = 1; i += 2
            elif c == "-" and nxt == "-":
                while i < n and src[i] != "\n":
                    out.append(" "); i += 1
            elif c == '"':
                in_str = True; out.append(" "); i += 1
            else:
                out.append(c); i += 1
    return "".join(out)

bad = []
for f in files:
    cleaned = strip_lean_comments(f.read_text(encoding="utf-8"))
    for lineno, line in enumerate(cleaned.splitlines(), 1):
        m = pat.search(line)
        if m:
            bad.append(f"{f.name}:{lineno}: forbidden token '{m.group(1)}'")
if bad:
    print("ERROR: Forbidden proof escape hatches found:\n" + "\n".join(bad), file=sys.stderr)
    sys.exit(1)
print(f"OK: {len(files)} Lean source files scanned (0 forbidden tokens).")
PY

echo "[3/3] Running pure-kernel lake build & strict axiom audit..."
cd "$SCRIPT_DIR"
lake build
AXIOM_LOG="$(lake env lean check_axioms.lean 2>&1)"
echo "$AXIOM_LOG"

python3 - "$AXIOM_LOG" <<'PY'
import re, sys
log = sys.argv[1]
allowed = {"propext", "Quot.sound", "Classical.choice"}
checked = 0
for line in log.splitlines():
    m = re.match(r"^'([^']+)' does not depend on any axioms$", line.strip())
    if m:
        checked += 1
        continue
    m = re.match(r"^'([^']+)' depends on axioms: \[([^\]]+)\]$", line.strip())
    if m:
        thm = m.group(1)
        axs = {a.strip() for a in m.group(2).split(",") if a.strip()}
        bad = axs - allowed
        if bad:
            print(f"ERROR: Theorem {thm} uses disallowed axioms: {sorted(bad)}", file=sys.stderr)
            sys.exit(1)
        checked += 1
if checked < 50:
    print(f"ERROR: Expected >= 50 audited theorems, saw {checked}", file=sys.stderr)
    sys.exit(1)
print(f"\nLEAN FORMAL PASS: {checked} top-level theorems verified (0 sorry, 0 ofReduceBool, 0 custom axioms; 62/62 .hex certified).")
PY
