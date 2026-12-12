#!/usr/bin/env bash
# Independent induction checks for the USB CRC, PC and fractional pacer.
set -euo pipefail
cd "$(dirname "$0")/../.."
for top in crc16_contract pc_contract frac_contract; do
  case "$top" in
    crc16_contract) src=rtl/sbb01_shift/sbb01_galois_crc.sv ;;
    pc_contract)    src=rtl/sbb03_seq/sbb03_pc_gen.sv ;;
    frac_contract)  src=rtl/sbb05_time/sbb05_frac_baud.sv ;;
  esac
  log=$("${YOSYS:-yosys}" -p "
    read_verilog -sv -formal -Irtl/include rtl/include/proto_pkg.sv $src formal/enginelets/contracts.sv
    prep -top $top -flatten
    async2sync
    chformal -lower
    dffunmap
    sat -tempinduct -maxsteps 6 -set-at 1 rst_n 0 -prove-asserts -verify" 2>&1) ||
    { echo "$log" | tail -30; exit 1; }
  grep -q 'Induction step proven: SUCCESS' <<<"$log" || { echo "$log" | tail -30; exit 1; }
  echo "PASS $top (temporal induction)"
done
