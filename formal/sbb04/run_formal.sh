#!/usr/bin/env bash
# Formal verification of SBB-04 (I/O Conditioning & Crossbar Matrix) via Yosys `sat`.
# Zero modifications to frozen Gate G1 rtl/sbb04_io/sbb04_io.sv.
#   ./formal/sbb04/run_formal.sh [depth]     (default depth 24)
#
# Checks:
#   1. fv_sbb04_open_drain_induct (UNBOUNDED k-induction + BMC):
#        - P1: Open-drain pad invariant !(uio_oe[p] && uio_out[p]) across all 8 pads
#        - P3: Arbitration-loss forced pad release (uio_oe[p] == 0)
#   2. fv_sbb04_open_drain_func (BMC depth D from reset):
#        - P2: Exact open-drain drive-low / release functional equivalence across all 6 data sources
#   3. fv_sbb04_cover (non-vacuous witness traces):
#        - C1: cov_od_drive_low (pad actively drives 0)
#        - C2: cov_od_release_after_low (pad transitions drive-low -> release Hi-Z)
#        - C3: cov_arb_loss_release (CAN arbitration loss forces pad Hi-Z)
set -eu
cd "$(dirname "$0")/../.."
DEPTH=${1:-24}
YOSYS=${YOSYS:-$(which yowasp-yosys 2>/dev/null || which yosys 2>/dev/null || echo yowasp-yosys)}
SRCS="rtl/sbb04_io/sbb04_io.sv formal/sbb04/fv_sbb04.sv"

echo "== fv_sbb04_open_drain_induct (unbounded temporal induction: P1 & P3) =="
out_ind=$($YOSYS -p "read_verilog -sv -formal -I rtl/include $SRCS; prep -top fv_sbb04_open_drain_induct; flatten; async2sync; dffunmap; sat -tempinduct -maxsteps 4 -prove-asserts -set-assumes -set-init-zero -set-at 1 rst_n 0 -set-at 1 core_rst_n 0 -verify" 2>&1 || true)
if echo "$out_ind" | grep -q "Induction step proven: SUCCESS"; then
  echo "PASS  fv_sbb04_open_drain_induct: P1 (open-drain never drives 1) & P3 (arb-loss release) PROVED UNBOUNDED across all 8 pads"
else
  echo "FAIL  fv_sbb04_open_drain_induct (k-induction)"
  echo "$out_ind" | tail -40
  exit 1
fi

echo "== fv_sbb04_open_drain_func (BMC depth $DEPTH: P2 across all 6 data sources) =="
out_bmc=$($YOSYS -p "read_verilog -sv -formal -I rtl/include $SRCS; prep -top fv_sbb04_open_drain_func; flatten; async2sync; dffunmap; sat -seq $DEPTH -prove-asserts -set-assumes -set-init-zero -set-at 1 rst_n 0 -set-at 1 core_rst_n 0 -verify -show-ports" 2>&1 || true)
if echo "$out_bmc" | grep -q "no model found: SUCCESS"; then
  echo "PASS  fv_sbb04_open_drain_func: P2 (exact OD drive-low/release) holds for all $DEPTH steps across all 8 pads"
else
  echo "FAIL  fv_sbb04_open_drain_func (BMC)"
  echo "$out_bmc" | grep -E "ERROR|rror|Time Signal Name" -A40 | head -80
  exit 1
fi

for cov in cov_od_drive_low cov_od_release_after_low cov_arb_loss_release; do
  step=8
  [ "$cov" = "cov_arb_loss_release" ] && step=10
  echo "== fv_sbb04_cover: $cov (step $step) =="
  out_cov=$($YOSYS -p "read_verilog -sv -formal -I rtl/include $SRCS; prep -top fv_sbb04_cover; flatten; async2sync; dffunmap; sat -seq $step -set-init-zero -set-at 1 rst_n 0 -set-at 1 core_rst_n 0 -set-at $step $cov 1 -verify -show uio_oe,uio_out,arb_lost,$cov" 2>&1 || true)
  if echo "$out_cov" | grep -q "SAT solving finished - model found:"; then
    echo "PASS  cover $cov: witness trace found at step $step"
  else
    echo "FAIL  cover $cov: unreachable!"
    echo "$out_cov" | tail -30
    exit 1
  fi
done
