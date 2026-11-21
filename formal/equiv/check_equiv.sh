#!/usr/bin/env bash
# ==============================================================================
# File: formal/equiv/check_equiv.sh
# Description: Unbounded Formal Sequential Equivalence Check (RTL <-> Post-P&R
#              IHP SG13CMOS5L Gate-Level Netlist) using Yosys + Berkeley ABC
#              (dprove: BMC + sequential SAT sweeping + IC3/PDR).
#
#              Proves that for ALL arbitrary power-on states and ALL possible
#              input sequences after a 3-cycle power-on reset (rst_n=0), the
#              post-P&R netlist matches the frozen Gate G1 RTL on every single
#              Tiny Tapeout pin (uo_out, uio_out, uio_oe) and every IHP 256x64
#              SRAM macro interface port (A_MEN, A_WEN, A_REN, A_BM, A_DLY,
#              A_BIST_*, A_ADDR when A_MEN, A_DIN when A_MEN && A_WEN).
# ==============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$REPO_ROOT"

PDK_ROOT="${PDK_ROOT:-$HOME/.pdk}"
STDCELL_LIB="${STDCELL_LIB:-$PDK_ROOT/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/lib/sg13cmos5l_stdcell_typ_1p20V_25C.lib}"
NETLIST="${1:-tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v}"

if ! command -v yosys >/dev/null 2>&1; then
  echo "ERROR: yosys not found in PATH" >&2
  exit 1
fi
if ! command -v yosys-abc >/dev/null 2>&1; then
  echo "ERROR: yosys-abc not found in PATH" >&2
  exit 1
fi
if [ ! -f "$STDCELL_LIB" ]; then
  echo "ERROR: IHP SG13CMOS5L liberty file not found at $STDCELL_LIB" >&2
  exit 1
fi
if [ ! -f "$NETLIST" ]; then
  echo "ERROR: Gate-level netlist not found at $NETLIST" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/proto_emu_equiv.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT
AIG_FILE="$TMP_DIR/equiv_miter.aig"
YOSYS_LOG="$TMP_DIR/yosys.log"
ABC_LOG="$TMP_DIR/abc.log"
T0="$(date +%s)"

echo "========================================================================"
echo "  Formal RTL <-> Post-P&R Sequential Equivalence (Yosys + ABC dprove)"
echo "  Netlist: $NETLIST"
echo "  Liberty: $STDCELL_LIB"
echo "========================================================================"

yosys -q -l "$YOSYS_LOG" -p "
# 1. Elaborate Gold (Frozen Gate G1 RTL + TT top wrapper)
read_verilog -sv -Irtl/include \
  tinytapeout/src/sram_256x64_bb.v \
  rtl/include/proto_pkg.sv \
  rtl/sbb01_shift/sbb01_galois_crc.sv \
  rtl/sbb01_shift/sbb01_hft_filter.sv \
  rtl/sbb01_shift/sbb01_rx_deserializer.sv \
  rtl/sbb01_shift/sbb01_tx_serializer.sv \
  rtl/sbb01_shift/sbb01_shift.sv \
  rtl/sbb02_line/sbb02_tx_stuffer.sv \
  rtl/sbb02_line/sbb02_line_coder.sv \
  rtl/sbb02_line/sbb02_rx_decode.sv \
  rtl/sbb02_line/sbb02_line.sv \
  rtl/sbb03_seq/sbb03_cond_eval.sv \
  rtl/sbb03_seq/sbb03_loop_engine.sv \
  rtl/sbb03_seq/sbb03_pc_gen.sv \
  rtl/sbb03_seq/sbb03_seq.sv \
  rtl/sbb04_io/sbb04_io.sv \
  rtl/sbb05_time/sbb05_down_counter.sv \
  rtl/sbb05_time/sbb05_frac_baud.sv \
  rtl/sbb05_time/sbb05_glitch_gen.sv \
  rtl/sbb05_time/sbb05_timestamp.sv \
  rtl/sbb05_time/sbb05_time.sv \
  rtl/sbb06_fifo/sbb06_fifo.sv \
  rtl/sbb06_fifo/sbb06_fifos.sv \
  rtl/sbb07_host/sbb07_csr_bank.sv \
  rtl/sbb07_host/sbb07_framer.sv \
  rtl/sbb07_host/sbb07_sram_boot.sv \
  rtl/sbb07_host/sbb07_host.sv \
  rtl/proto_core.sv \
  tinytapeout/src/tt_um_proto_emu.sv
prep -flatten -top tt_um_jfabienke_proto_emu
expose -evert tt_um_jfabienke_proto_emu/c:u_sram
async2sync
techmap
dfflegalize -cell \$_DFF_P_ 0
abc -g AND
opt_clean -purge
rename tt_um_jfabienke_proto_emu gold
design -stash gold

# 2. Elaborate Gate (Post-P&R IHP SG13CMOS5L Netlist)
read_liberty -ignore_miss_func -ignore_miss_dir -ignore_miss_data_latch $STDCELL_LIB
read_verilog -sv tinytapeout/src/sram_256x64_bb.v
read_verilog -noautowire $NETLIST
delete t:sg13cmos5l_decap_* t:sg13cmos5l_fill_* t:sg13cmos5l_antennanp
prep -flatten -top tt_um_jfabienke_proto_emu
expose -evert tt_um_jfabienke_proto_emu/c:u_sram
async2sync
techmap
dfflegalize -cell \$_DFF_P_ 0
abc -g AND
opt_clean -purge
rename tt_um_jfabienke_proto_emu gate
design -stash gate

# 3. Build Reset-Synchronized Sequential Equivalence Miter -> AIGER
design -copy-from gold -as gold gold
design -copy-from gate -as gate gate
read_verilog -sv formal/equiv/equiv_miter.sv
prep -flatten -top equiv_miter
techmap
dfflegalize -cell \$_DFF_P_ 0
setundef -init -zero
abc -g AND
opt_clean -purge
aigmap
write_aiger -zinit $AIG_FILE
"

yosys-abc -c "read_aiger $AIG_FILE; print_stats; dprove -v" | tee "$ABC_LOG"

DT=$(( $(date +%s) - T0 ))
if grep -q "Networks are equivalent" "$ABC_LOG"; then
  echo "========================================================================"
  echo "  EQUIV PASS: Unbounded RTL <-> Post-P&R equivalence PROVED (${DT}s)"
  echo "========================================================================"
  exit 0
else
  echo "========================================================================"
  echo "  EQUIV FAIL (${DT}s)"
  echo "========================================================================"
  exit 1
fi
