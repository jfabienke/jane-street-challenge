#!/usr/bin/env bash
# ============================================================================
# File: sim/run_regress.sh
# Runs the self-checking SystemVerilog regression benches in sim/regress/.
# Uses Icarus Verilog if available, otherwise Verilator (--binary --timing).
# Each bench prints "REGRESS PASS: <name>" on success.
# ============================================================================
set -u
cd "$(dirname "$0")"
RTL=../rtl
INC="-I$RTL/include"
PKG=$RTL/include/proto_pkg.sv
SBB01="$RTL/sbb01_shift/sbb01_tx_serializer.sv $RTL/sbb01_shift/sbb01_rx_deserializer.sv $RTL/sbb01_shift/sbb01_galois_crc.sv $RTL/sbb01_shift/sbb01_hft_filter.sv $RTL/sbb01_shift/sbb01_shift.sv"
SBB03="$RTL/sbb03_seq/sbb03_cond_eval.sv $RTL/sbb03_seq/sbb03_loop_engine.sv $RTL/sbb03_seq/sbb03_pc_gen.sv $RTL/sbb03_seq/sbb03_seq.sv"
SBB05="$RTL/sbb05_time/sbb05_down_counter.sv $RTL/sbb05_time/sbb05_frac_baud.sv $RTL/sbb05_time/sbb05_glitch_gen.sv $RTL/sbb05_time/sbb05_timestamp.sv $RTL/sbb05_time/sbb05_time.sv"
SBB07="$RTL/sbb07_host/sbb07_csr_bank.sv $RTL/sbb07_host/sbb07_framer.sv $RTL/sbb07_host/sbb07_sram_boot.sv $RTL/sbb07_host/sbb07_host.sv"
mkdir -p obj_dir/regress
fail=0
if [ "$(uname -s)" = "Darwin" ]; then
  export SDKROOT="${SDKROOT:-/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk}"
fi
IVL_FLAGS=""
if command -v iverilog >/dev/null 2>&1; then
  _IVL_CANDIDATE="$(dirname "$(command -v iverilog)")/../lib/ivl"
  if [ -d "$_IVL_CANDIDATE" ]; then
    IVL_FLAGS="-B $_IVL_CANDIDATE"
  elif [ -d "/opt/zb/lib/ivl" ]; then
    IVL_FLAGS="-B /opt/zb/lib/ivl"
  fi
fi
TIMEOUT_CMD=""
if command -v timeout >/dev/null 2>&1; then
  TIMEOUT_CMD="timeout 120"
elif command -v gtimeout >/dev/null 2>&1; then
  TIMEOUT_CMD="gtimeout 120"
fi
run_one() {
  local name=$1; shift
  local srcs="$*"
  local log=obj_dir/regress/$name.log
  if [ -z "${REGRESS_SIM:-}" ] && command -v iverilog >/dev/null 2>&1 || [ "${REGRESS_SIM:-}" = "iverilog" ]; then
    iverilog $IVL_FLAGS -g2012 $INC -o obj_dir/regress/$name.vvp $PKG $srcs regress/$name.sv >"$log" 2>&1 \
      && $TIMEOUT_CMD vvp -N obj_dir/regress/$name.vvp >>"$log" 2>&1
  else
    verilator --binary --timing -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-IMPORTSTAR \
      $INC --Mdir obj_dir/regress/$name --top-module $name $PKG $srcs regress/$name.sv >"$log" 2>&1 \
      && obj_dir/regress/$name/V$name >>"$log" 2>&1
  fi
  local rc=$?
  # A bench passes only with its pass line and no FAIL line: under Verilator,
  # $finish(1) ends the simulation after the current time step, so statements
  # after it (including the pass line) can still print.
  if [ "$rc" -eq 0 ] && grep -q "REGRESS PASS: $name" "$log" && ! grep -qE "^[[:space:]]*(FAIL|\[FAIL\]|FATAL:)" "$log"; then
    echo "PASS  $name"
  else
    echo "FAIL  $name  (see $log)"; grep -E "FAIL|rror" "$log" | head -20; fail=1
  fi
}
SHIM=../fpga/rtl/fpga_spi_shim.sv
BIST="$RTL/sbb01_shift/sbb01_galois_crc.sv $RTL/sbb05_time/sbb05_down_counter.sv $RTL/sbb05_time/sbb05_frac_baud.sv ../fpga/rtl/fpga_oracle_bist.sv"
SBB04="$RTL/sbb04_io/sbb04_io.sv"
SBB06="$RTL/sbb06_fifo/sbb06_fifo.sv $RTL/sbb06_fifo/sbb06_fifos.sv"
SBB02="$RTL/sbb02_line/sbb02_tx_stuffer.sv $RTL/sbb02_line/sbb02_line_coder.sv $RTL/sbb02_line/sbb02_rx_decode.sv $RTL/sbb02_line/sbb02_line.sv"
CORE="$SBB01 $SBB02 $SBB03 $SBB04 $SBB05 $SBB06 $SBB07 $RTL/proto_core.sv"
run_one tb_sbb01_uart     $SBB01
run_one tb_sbb01_spi_crc  $SBB01
run_one tb_sbb01_crc_widths "$RTL/sbb01_shift/sbb01_galois_crc.sv"
run_one tb_sbb02_line     "$SBB01 $SBB02"
run_one tb_sbb02_golden   "$SBB02 $RTL/sbb01_shift/sbb01_galois_crc.sv"
run_one tb_sbb03_pace_trap $SBB03
run_one tb_sbb03_pause     $SBB03
run_one tb_sbb03_hardcaml_equiv "$SBB03 regress/sbb03_seq_hardcaml.v"
run_one tb_sbb04_io        "$SBB04"
run_one tb_sbb05_time      $SBB05
run_one tb_sbb05_modes     $SBB05
run_one tb_sbb07_host      $SBB07
run_one tb_sbb07_bus       $SBB07
run_one tb_sbb06_fifos    "$SBB06"
run_one tb_fpga_shim      "$SBB06 $SBB07 $SHIM"
run_one tb_fpga_bist      "$BIST"
run_one tb_proto_core     "$CORE"
run_one tb_proto_core_crv "$CORE"
run_one tb_layer1_stream   "$CORE"
run_one tb_spi_flash      "$CORE"
run_one tb_i2c_eeprom     "$CORE"
run_one tb_lin            "$CORE"
run_one tb_onewire        "$CORE"
run_one tb_dmx512         "$CORE"
run_one tb_smbus          "$CORE"
run_one tb_sent           "$CORE"
run_one tb_usb_ls         "$CORE"
run_one tb_usb_fs         "$CORE"
run_one tb_swd            "$CORE"
run_one tb_jtag           "$CORE"
run_one tb_ps2            "$CORE"
run_one tb_eth_10baset    "$CORE"
run_one tb_eth_10baset_16ms "$CORE"
run_one tb_mdio           "$CORE"
run_one tb_hdlc           "$CORE"
run_one tb_ws2812b        "$CORE"
run_one tb_dshot600       "$CORE"
run_one tb_mdio_c45       "$CORE"
run_one tb_mil1553        "$CORE"
run_one tb_i2s_audio      "$CORE"
run_one tb_nec_ir         "$CORE"
run_one tb_rc5_ir         "$CORE"
run_one tb_iso7816        "$CORE"
run_one tb_modbus_rtu     "$CORE"
run_one tb_midi           "$CORE"
run_one tb_spi_target     "$CORE"
run_one tb_i2c_target     "$CORE"
run_one tb_swd_rw         "$CORE"
run_one tb_hdmi_cec       "$CORE"
run_one tb_wiegand26      "$CORE"
run_one tb_apa102         "$CORE"
run_one tb_dht22          "$CORE"
run_one tb_spdif_bmc      "$CORE"
run_one tb_tdm_audio      "$CORE"
run_one tb_sda2506        "$CORE"
run_one tb_swim           "$CORE"
run_one tb_morse          "$CORE"
run_one tb_dsi            "$CORE"
run_one tb_qi_wpc         "$CORE"
run_one tb_sdcard_spi     "$CORE"
run_one tb_microwire      "$CORE"
run_one tb_hft_tick_trigger "$CORE"
run_one tb_usb_ls_host    "$CORE"
run_one tb_usb_fs_host    "$CORE"
run_one tb_usb_pd         "$CORE"
run_one tb_dali           "$CORE"
run_one tb_lin_hex        "$CORE"
run_one tb_sdcard_sd      "$CORE"
run_one tb_i3c            "$CORE"
run_one tb_can_fd         "$CORE"
run_one tb_usb_ls_device  "$CORE"
run_one tb_flexray        "$CORE"
run_one tb_irda_sir       "$CORE"
run_one tb_bus_probe      "$CORE"
run_one tb_io_link        "$CORE"
run_one tb_mbus           "$CORE"
run_one tb_rc6_ir         "$CORE"
run_one tb_em4100         "$CORE"
run_one tb_avr_pdi        "$CORE"
run_one tb_nes_snes       "$CORE"
run_one tb_biss_c         "$CORE"
run_one tb_spacewire      "$CORE"
run_one tb_fpga_uart_loopback "$CORE $SHIM ../fpga/rtl/fpga_oracle_bist.sv ../fpga/rtl/fpga_sram_macro.sv ../fpga/rtl/fpga_top.sv"
run_one tb_pico_host_bus_latency "$CORE $SHIM ../fpga/rtl/fpga_oracle_bist.sv ../fpga/rtl/fpga_sram_macro.sv ../fpga/rtl/fpga_top.sv"
run_one tb_rp2350_pio_can "$CORE $SHIM ../fpga/rtl/fpga_oracle_bist.sv ../fpga/rtl/fpga_sram_macro.sv ../fpga/rtl/fpga_top.sv"
exit $fail
