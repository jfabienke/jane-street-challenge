#!/usr/bin/env bash
# Bounded model check of SBB-02 with Yosys (`sat`); no SymbiYosys needed.
#   ./formal/sbb02/run_formal.sh [depth]     (default depth 24, about 1 minute in total)
# The sync-word harness (16-bit window, free pattern) grows much faster with
# depth; it runs at SYNC_DEPTH (default 20, about 10 bits at 2 clocks per bit).
set -eu
cd "$(dirname "$0")/../.."
DEPTH=${1:-24}
YOSYS=${YOSYS:-$(which yowasp-yosys 2>/dev/null || which yosys 2>/dev/null || echo yowasp-yosys)}
SRCS="rtl/sbb02_line/sbb02_tx_stuffer.sv rtl/sbb02_line/sbb02_rx_decode.sv formal/sbb02/fv_sbb02.sv"
rc=0
for top in fv_sbb02_stuffer fv_sbb02_roundtrip fv_sbb02_sync; do
  D=$DEPTH; [ "$top" = fv_sbb02_sync ] && D=${SYNC_DEPTH:-20}
  echo "== $top (depth $D) =="
  out=$($YOSYS -p "read_verilog -sv -formal -I rtl/include $SRCS; prep -top $top; flatten; async2sync; dffunmap; sat -seq $D -prove-asserts -set-assumes -set-init-zero -set-at 1 rst_n 0 -verify -show-ports -show-regs" 2>&1 || true)
  if echo "$out" | grep -q "no model found: SUCCESS"; then echo "PASS  $top: no assertion violated in $D steps"
  else echo "FAIL  $top"; echo "$out" | grep -A400 "Time Signal Name" | head -80; rc=1; fi
done
exit $rc
