#!/usr/bin/env bash
# Replay the TLC verdicts of formal/tla on the RTL with Icarus Verilog (>= 12).
#   ./run_replay.sh              current tinytapeout/src (F1/F2, SBB-06 FIFOs: expects no losses)
#   ./run_replay.sh pre DIR      a pre-fix tree laid out like tinytapeout/src, e.g.
#                                git worktree add /tmp/pre c403138
#                                ./run_replay.sh pre /tmp/pre/tinytapeout/src
#                                (expects the losses TLC predicts for model G2)
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../../.." && pwd)
S=${2:-$REPO/tinytapeout/src}
DEF=()
[ "${1:-}" = "pre" ] && DEF=(-DPRE_F1_F2)
SBB06=()
compgen -G "$S/sbb06_*.sv" >/dev/null && SBB06=("$S"/sbb06_*.sv)   # absent before SBB-06
compgen -G "$S/sbb04_*.sv" >/dev/null && SBB06+=("$S"/sbb04_*.sv)  # absent before SBB-04
log=$(iverilog -g2012 -DSIM -DFUNCTIONAL ${DEF[@]+"${DEF[@]}"} -I"$S" -o "$HERE/replay.vvp" \
  "$S"/proto_pkg.sv "$S"/sbb01_*.sv "$S"/sbb02_*.sv "$S"/sbb03_*.sv "$S"/sbb05_*.sv ${SBB06[@]+"${SBB06[@]}"} "$S"/sbb07_*.sv \
  "$S"/proto_core.sv "$S"/tt_um_proto_emu.sv \
  "$REPO"/tinytapeout/test/ihp_sram/*.v "$HERE/tb_tla_replay.sv" 2>&1) || { echo "$log"; exit 1; }
echo "$log" | grep -v -e "sorry: procedural continuous" -e "^$" || true
out=$(vvp -n "$HERE/replay.vvp")
echo "$out" | grep -v -e '^VCD' -e '\$finish called'
echo "$out" | grep -q "checks match the TLC predictions"
