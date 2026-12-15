#!/usr/bin/env bash
# formal/lean-gl/run_formal_gl.sh
# Builds and audits the full-chip 4x4 IHP sg13cmos5l routed netlist refinement
# in Lean 4 across all 1,580 routed flip-flops and 306 boundary outputs.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
export PATH="/opt/zb/bin:$HOME/.elan/bin:$PATH"

# Rebuild from both hardware inputs every time. Lake can still reuse unchanged proofs.
echo "[0/3] Translating RTL and the routed 4x4 netlist into Lean..."
python3 "$REPO_ROOT/scripts/gl_to_lean.py"

echo "[1/3] Scanning ProtoSeqGL Lean 4 sources for forbidden escape hatches (sorry/axiom/admit)..."
python3 - "$SCRIPT_DIR" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
files = [root / "ProtoSeqGL.lean"] + sorted((root / "ProtoSeqGL").glob("*.lean"))
pat = re.compile(r"\b(sorry|axiom|admit|implemented_by|extern)\b")
bad = []
for f in files:
    for lineno, line in enumerate(f.read_text(encoding="utf-8").splitlines(), 1):
        code = line.split("--", 1)[0]
        m = pat.search(code)
        if m:
            bad.append(f"{f.name}:{lineno}: forbidden token '{m.group(1)}'")
if bad:
    print("ERROR: Forbidden tokens found:\n" + "\n".join(bad), file=sys.stderr)
    sys.exit(1)
print(f"OK: {len(files)} Lean GL source files scanned (0 sorry/axiom/admit).")
PY

echo "[2/3] Running parallel lake build across all 64 full-chip shards..."
cd "$SCRIPT_DIR"
lake build

echo "[3/3] Auditing #print axioms on full-chip refinement theorems..."
# The routed audit exceeds Linux's single-argument limit. Stream it instead.
lake env lean check_axioms_gl.lean | python3 "$REPO_ROOT/scripts/check_lean_axioms.py" routed
