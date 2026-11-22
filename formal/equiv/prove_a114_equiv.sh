#!/usr/bin/env bash
# ==============================================================================
# File: formal/equiv/prove_a114_equiv.sh
# Description: Unbounded Formal Sequential Equivalence Proof for RTL Mutant A114
#              (rtl/sbb02_line/sbb02_rx_decode.sv:287 `rval <= 1'b1;` -> `1'b0;`)
#              using Yosys + Berkeley ABC (`dprove`: BMC + seq SAT sweep + PDR).
#
#              Also runs a negative sanity check (mutating line 286 `rcnt <= 4'd0;`
#              -> `4'd1;`) to prove the miter is non-vacuous and catches real
#              behavioral divergences in <1s.
# ==============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$REPO_ROOT"

if ! command -v yosys >/dev/null 2>&1; then
  echo "ERROR: yosys not found in PATH" >&2
  exit 1
fi
if ! command -v yosys-abc >/dev/null 2>&1; then
  echo "ERROR: yosys-abc not found in PATH" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/proto_emu_a114.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

SRC="rtl/sbb02_line/sbb02_rx_decode.sv"
MUT_A114="$TMP_DIR/sbb02_rx_decode_a114.sv"
MUT_SANITY="$TMP_DIR/sbb02_rx_decode_sanity.sv"

python3 - "$SRC" "$MUT_A114" "$MUT_SANITY" <<'PY'
import sys
from pathlib import Path

src_path, a114_path, sanity_path = map(Path, sys.argv[1:4])
lines = src_path.read_text().splitlines()

# Verify exact line 286 and 287 in frozen Gate G1 RTL
assert lines[285].strip() == "rcnt <= 4'd0;", f"Unexpected line 286: {lines[285]!r}"
assert lines[286].strip() == "rval <= 1'b1;", f"Unexpected line 287: {lines[286]!r}"

a114_lines = list(lines)
a114_lines[286] = lines[286].replace("1'b1", "1'b0", 1)
a114_path.write_text("\n".join(a114_lines) + "\n")

sanity_lines = list(lines)
sanity_lines[285] = lines[285].replace("4'd0", "4'd1", 1)
sanity_path.write_text("\n".join(sanity_lines) + "\n")
PY

run_miter() {
  local label="$1"
  local mut_sv="$2"
  local aig="$TMP_DIR/${label}.aig"
  local ylog="$TMP_DIR/${label}_yosys.log"
  local alog="$TMP_DIR/${label}_abc.log"

  yosys -q -l "$ylog" -p "
read_verilog -sv -Irtl/include $SRC
prep -flatten -top sbb02_rx_decode
techmap
dfflegalize -cell \$_DFF_P_ 0
abc -g AND
opt_clean -purge
rename sbb02_rx_decode gold
design -stash gold

read_verilog -sv -Irtl/include $mut_sv
prep -flatten -top sbb02_rx_decode
techmap
dfflegalize -cell \$_DFF_P_ 0
abc -g AND
opt_clean -purge
rename sbb02_rx_decode mut
design -stash mut

design -copy-from gold -as gold gold
design -copy-from mut  -as mut  mut
read_verilog -sv formal/equiv/a114_miter.sv
prep -flatten -top a114_miter
techmap
dfflegalize -cell \$_DFF_P_ 0
setundef -init -zero
abc -g AND
opt_clean -purge
aigmap
write_aiger -zinit $aig
"
  yosys-abc -c "read_aiger $aig; print_stats; dprove -v" | tee "$alog"
}

echo "========================================================================"
echo "  1/2: Proving Mutant A114 (sbb02_rx_decode.sv:287) Unbounded Equiv"
echo "========================================================================"
run_miter "a114" "$MUT_A114"
if ! grep -q "Networks are equivalent" "$TMP_DIR/a114_abc.log"; then
  echo "FAIL: A114 was NOT proved equivalent!" >&2
  exit 1
fi

echo ""
echo "========================================================================"
echo "  2/2: Negative Sanity Check (line 286 rcnt <= 4'd1 MUST diverge)"
echo "========================================================================"
run_miter "sanity" "$MUT_SANITY"
if ! grep -qi "Networks are not equivalent" "$TMP_DIR/sanity_abc.log"; then
  echo "FAIL: Negative sanity mutant was NOT disproved (vacuous miter)!" >&2
  exit 1
fi

echo ""
echo "========================================================================"
echo "  PROVED: A114 is unboundedly sequentially equivalent (all inputs, all"
echo "          cycles >= 0), and miter is non-vacuous (sanity mutant refuted)."
echo "========================================================================"
