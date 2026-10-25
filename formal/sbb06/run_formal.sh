#!/usr/bin/env bash
# Bounded model check of SBB-06 with Yosys (`sat`); no SymbiYosys needed.
#   ./formal/sbb06/run_formal.sh [depth]     (default depth 24)
# Checks the `ifdef FORMAL_SBB06 assertions in rtl/sbb06_fifo/ (occupancy
# bounds, pointer consistency, RX staging commit order) with every input of
# sbb06_fifos free, from reset.
set -eu
cd "$(dirname "$0")/../.."
DEPTH=${1:-24}
YOSYS=${YOSYS:-$(which yowasp-yosys 2>/dev/null || which yosys 2>/dev/null || echo yowasp-yosys)}
SRCS="rtl/sbb06_fifo/sbb06_fifo.sv rtl/sbb06_fifo/sbb06_fifos.sv"
top=sbb06_fifos
echo "== $top (depth $DEPTH) =="
out=$($YOSYS -p "read_verilog -sv -formal -DFORMAL_SBB06 -I rtl/include $SRCS; prep -top $top; memory_map; flatten; async2sync; dffunmap; sat -seq $DEPTH -prove-asserts -set-init-zero -set-at 1 rst_n 0 -verify -show-ports" 2>&1 || true)
if echo "$out" | grep -q "no model found: SUCCESS"; then
  echo "PASS  $top: no assertion violated in $DEPTH steps"
else
  echo "FAIL  $top"; echo "$out" | grep -E "ERROR|rror|Time Signal Name" -A60 | head -80; exit 1
fi
