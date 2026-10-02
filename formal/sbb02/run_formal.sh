#!/usr/bin/env bash
# Bounded model check of SBB-02 with Yosys (`sat`); no SymbiYosys needed.
#   ./formal/sbb02/run_formal.sh [depth]     (default depth 40)
set -eu
cd "$(dirname "$0")/../.."
DEPTH=${1:-40}
YOSYS=${YOSYS:-$(which yowasp-yosys 2>/dev/null || which yosys 2>/dev/null || echo yowasp-yosys)}
SRCS="rtl/sbb02_line/sbb02_tx_stuffer.sv rtl/sbb02_line/sbb02_rx_decode.sv formal/sbb02/fv_sbb02.sv"
rc=0
for top in fv_sbb02_stuffer fv_sbb02_roundtrip; do
  echo "== $top (depth $DEPTH) =="
  out=$($YOSYS -p "read_verilog -sv -formal -I rtl/include $SRCS; prep -top $top; flatten; async2sync; dffunmap; sat -seq $DEPTH -prove-asserts -set-assumes -set-init-zero -set-at 1 rst_n 0 -verify -show-ports -show-regs" 2>&1 || true)
  if echo "$out" | grep -q "no model found: SUCCESS"; then echo "PASS  $top: no assertion violated in $DEPTH steps"
  else echo "FAIL  $top"; echo "$out" | grep -A400 "Time Signal Name" | head -80; rc=1; fi
done
exit $rc
