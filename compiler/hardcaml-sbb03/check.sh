#!/usr/bin/env bash
# Prove that the Hardcaml sequencer and the frozen SBB-03 RTL give the same
# outputs for every input sequence after reset. Needs yosys and yosys-abc.
# With --regenerate, first rebuild the Verilog from sbb03.ml, which needs the
# hardcaml and ppx_hardcaml opam packages, and fail if the committed copy differs.
set -euo pipefail
cd "$(dirname "$0")"
RTL=../../rtl
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

if [ "${1:-}" = "--regenerate" ]; then
  dune build ./emit.exe
  ./_build/default/emit.exe > "$TMP/generated.v"
  diff -u sbb03_seq_hardcaml.v "$TMP/generated.v"
  echo "PASS  committed Verilog matches sbb03.ml"
fi

LOWER='async2sync; techmap; dfflegalize -cell $_DFF_P_ 0; abc -g AND; opt_clean -purge'

# prove <verilog>: leave the ABC result in $TMP/abc.log
prove() {
  yosys -q -p "
    read_verilog -sv -I$RTL/include $RTL/include/proto_pkg.sv \
      $RTL/sbb03_seq/sbb03_cond_eval.sv $RTL/sbb03_seq/sbb03_loop_engine.sv \
      $RTL/sbb03_seq/sbb03_pc_gen.sv $RTL/sbb03_seq/sbb03_seq.sv
    prep -flatten -top sbb03_seq; $LOWER
    rename sbb03_seq gold; design -stash gold
    read_verilog $1
    prep -flatten -top sbb03_seq_hardcaml; $LOWER
    rename sbb03_seq_hardcaml port; design -stash port
    design -copy-from gold -as gold gold
    design -copy-from port -as port port
    read_verilog -sv miter.sv
    prep -flatten -top miter; techmap; dfflegalize -cell \$_DFF_P_ 0
    setundef -init -zero; abc -g AND; opt_clean -purge; aigmap
    write_aiger -zinit $TMP/miter.aig"
  yosys-abc -c "read_aiger $TMP/miter.aig; dprove" > "$TMP/abc.log" 2>&1
}

prove sbb03_seq_hardcaml.v
grep -q "Networks are equivalent" "$TMP/abc.log" || { cat "$TMP/abc.log"; exit 1; }
echo "PASS  Hardcaml sequencer is equivalent to the frozen RTL"

# The proof must also reject a wrong design: subtract the branch offset.
sed 's/= exec_pc_q + /= exec_pc_q - /' sbb03_seq_hardcaml.v > "$TMP/broken.v"
! cmp -s sbb03_seq_hardcaml.v "$TMP/broken.v" || { echo "FAIL  could not break the copy"; exit 1; }
prove "$TMP/broken.v"
grep -qi "Networks are not equivalent" "$TMP/abc.log" || { cat "$TMP/abc.log"; echo "FAIL  broken copy was not rejected"; exit 1; }
echo "PASS  a broken copy is rejected"
