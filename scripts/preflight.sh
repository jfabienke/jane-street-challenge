#!/usr/bin/env bash
# ==============================================================================
# File: scripts/preflight.sh
# Description: Single-command release preflight gate for tt_um_jfabienke_proto_emu.
#              Collects all stage results and fails if any
#              artifact, binding, regression, gate-level netlist, or mutation
#              check drifts. Never modifies committed rtl/.
#
# Usage:
#   ./scripts/preflight.sh            # Standard full local verification
#   ./scripts/preflight.sh --fast     # Sync + Rust + OCaml + RTL cocotb
#   ./scripts/preflight.sh --full     # Strict release gate (PDK & all tools required)
# ==============================================================================
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

MODE="standard"
for arg in "$@"; do
  case "$arg" in
    --fast) MODE="fast" ;;
    --full) MODE="full" ;;
    -h|--help)
      sed -n '2,14p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

PDK_ROOT="${PDK_ROOT:-$HOME/.pdk}"
LOG_DIR="${TMPDIR:-/tmp}/proto_emu_preflight"
mkdir -p "$LOG_DIR"

STAGES=()
RESULTS=()
TIMES=()
FAILED=0
TOTAL_T0="$(date +%s)"

run_stage() {
  local name="$1"
  shift
  local log="$LOG_DIR/${name}.log"
  local t0 t1 dt rc
  t0="$(date +%s)"
  printf ">>> [%s] running...\n" "$name"
  if "$@" >"$log" 2>&1; then
    rc=0
  else
    rc=$?
  fi
  t1="$(date +%s)"
  dt=$((t1 - t0))
  STAGES+=("$name")
  TIMES+=("${dt}s")
  if [ "$rc" -eq 0 ]; then
    RESULTS+=("PASS")
    printf "    [PASS] %-24s (%ds)\n" "$name" "$dt"
  else
    RESULTS+=("FAIL")
    FAILED=1
    printf "    [FAIL] %-24s (%ds) — tail of %s:\n" "$name" "$dt" "$log"
    tail -n 20 "$log" | sed 's/^/      | /'
  fi
}

skip_stage() {
  local name="$1"
  local reason="$2"
  STAGES+=("$name")
  RESULTS+=("SKIP")
  TIMES+=("0s")
  printf "    [SKIP] %-24s (%s)\n" "$name" "$reason"
}

check_submission_artifacts() {
  local sub="tinytapeout/tt_submission"
  local required=(
    "$sub/tt_um_jfabienke_proto_emu.gds"
    "$sub/tt_um_jfabienke_proto_emu.lef"
    "$sub/tt_um_jfabienke_proto_emu.oas"
    "$sub/tt_um_jfabienke_proto_emu.v"
    "$sub/tt_um_jfabienke_proto_emu.nom.spef"
    "tinytapeout/info.yaml"
    "tinytapeout/test/gate_level_netlist.v"
  )
  for f in "${required[@]}"; do
    if [ ! -s "$f" ]; then
      echo "Missing or empty submission artifact: $f"
      return 1
    fi
  done
  if ! cmp -s "tinytapeout/test/gate_level_netlist.v" "$sub/tt_um_jfabienke_proto_emu.v"; then
    echo "DRIFT: tinytapeout/test/gate_level_netlist.v differs from $sub/tt_um_jfabienke_proto_emu.v"
    return 1
  fi
  echo "All submission artifacts present and gate_level_netlist.v matches tt_submission byte-for-byte."
}

run_ocaml_tests() {
  local extra_path="$PATH"
  if [ "$(uname -s)" = "Darwin" ] && [ -x /usr/bin/ar ]; then
    # Ensure Apple ar precedes GNU ar (e.g. Zerobrew) so Mach-O archives stay 8-byte aligned
    extra_path="/usr/bin:$PATH"
  fi
  local ocamllib_val="${OCAMLLIB:-}"
  if [ -z "$ocamllib_val" ] && [ -d "/opt/zb/lib/ocaml" ]; then
    ocamllib_val="/opt/zb/lib/ocaml"
  fi
  (
    cd "$REPO_ROOT/compiler/proto-dsl"
    if [ -n "$ocamllib_val" ]; then
      PATH="$extra_path" OCAMLLIB="$ocamllib_val" dune test
    else
      PATH="$extra_path" dune test
    fi
  )
}

echo "========================================================================"
echo "  tt_um_jfabienke_proto_emu — Release Preflight Gate (mode: $MODE)"
echo "========================================================================"

# 1. RTL sync, Tiny Tapeout submission artifact freshness & machine-readable evidence manifest
run_stage "rtl_sync" make -C tinytapeout check-sync
run_stage "submission_artifacts" check_submission_artifacts
run_stage "evidence_manifest" python3 scripts/gen_evidence_manifest.py --check
run_stage "profile_depth" python3 scripts/protocol_depth.py --check
run_stage "viewer_data" python3 scripts/build_viewer_data.py --check
run_stage "usb_driver" python3 scripts/demo_usb_host_rpi.py --self-test
run_stage "isa_bindings" python3 scripts/gen_isa_csr.py --check
if [ "$MODE" = "full" ]; then
  run_stage "signed_draw" uv run --with py-ecc==8.0.0 scripts/held_out_draw.py --verify
  run_stage "decoder_checks" python3 scripts/verify_sigrok.py
  run_stage "protocol_sessions" bash sim/sessions/run.sh
  run_stage "usb_clock_sweep" python3 scripts/check_usb_clocks.py
  run_stage "lean_corpus" ./formal/lean/run_formal.sh
  run_stage "lean_gl_checks" python3 formal/lean-gl/test_proof_flow.py
  run_stage "lean_gl" env "PDK_ROOT=$PDK_ROOT" ./formal/lean-gl/run_formal_gl.sh
  run_stage "enginelet_contracts" ./formal/enginelets/run_formal.sh
  run_stage "line_coder" ./formal/sbb02/run_formal.sh
  run_stage "fifo_contracts" ./formal/sbb06/run_formal.sh
  run_stage "wing_profiles" ./hardware/tt-proto-wing/test-profiles.sh
  run_stage "sdf" python3 tinytapeout/test/sdf/run_sdf_feasibility.py --pdk-root "$PDK_ROOT" --usb-host
fi

# 2. Rust toolchain (assembler, host-bus driver, desktop telemetry CLI, bare-metal RP2040/RP2350 check)
run_stage "rust_proto_asm" cargo test --manifest-path compiler/proto-asm/Cargo.toml
run_stage "rust_host_bus" cargo test --manifest-path firmware/host-bus/Cargo.toml
run_stage "rust_pemctl" cargo test --locked --manifest-path tools/pemctl/Cargo.toml
run_stage "rust_bare_metal" cargo check --manifest-path firmware/host-bus/Cargo.toml --no-default-features --target thumbv6m-none-eabi

# 3. OCaml 3-layer compiler & Hardcaml Cyclesim equivalence
if command -v dune >/dev/null 2>&1; then
  run_stage "ocaml_proto_dsl" run_ocaml_tests
elif [ "$MODE" = "full" ]; then
  run_stage "ocaml_proto_dsl" false
else
  skip_stage "ocaml_proto_dsl" "dune not found"
fi

# 4. Full SystemVerilog RTL regression
if [ "$MODE" = "fast" ]; then
  skip_stage "rtl_regress" "--fast mode"
else
  run_stage "rtl_regress" ./sim/run_regress.sh
fi

# 5. Black-box Tiny Tapeout cocotb (RTL)
run_stage "cocotb_rtl" uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test

# 6. Black-box Tiny Tapeout cocotb (Post-P&R Gate-Level GATES=yes)
if [ "$MODE" = "fast" ]; then
  skip_stage "cocotb_gl" "--fast mode"
elif [ -d "$PDK_ROOT/ihp-sg13cmos5l" ]; then
  run_stage "cocotb_gl" uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test GATES=yes "PDK_ROOT=$PDK_ROOT"
elif [ "$MODE" = "full" ]; then
  echo "PDK_ROOT ($PDK_ROOT/ihp-sg13cmos5l) not found in --full mode"
  run_stage "cocotb_gl" false
else
  skip_stage "cocotb_gl" "PDK not found at $PDK_ROOT/ihp-sg13cmos5l"
fi

# 7. Formal Proofs (SBB-04 Open-Drain Unbounded/Cover + RTL <-> Post-P&R GL + Mutant A114 Equivalence)
if [ "$MODE" = "fast" ]; then
  skip_stage "sbb04_formal" "--fast mode"
  skip_stage "rtl_gl_equiv" "--fast mode"
  skip_stage "a114_mutant_equiv" "--fast mode"
elif [ -d "$PDK_ROOT/ihp-sg13cmos5l" ] && command -v yosys >/dev/null 2>&1 && command -v yosys-abc >/dev/null 2>&1; then
  run_stage "sbb04_formal" ./formal/sbb04/run_formal.sh 24
  run_stage "rtl_gl_equiv" env "PDK_ROOT=$PDK_ROOT" ./formal/equiv/check_equiv.sh
  run_stage "a114_mutant_equiv" ./formal/equiv/prove_a114_equiv.sh
elif [ "$MODE" = "full" ]; then
  echo "yosys/yosys-abc or PDK_ROOT ($PDK_ROOT/ihp-sg13cmos5l) not found in --full mode"
  run_stage "sbb04_formal" false
  run_stage "rtl_gl_equiv" false
  run_stage "a114_mutant_equiv" false
else
  skip_stage "sbb04_formal" "yosys not found"
  skip_stage "rtl_gl_equiv" "yosys/yosys-abc or PDK not found"
  skip_stage "a114_mutant_equiv" "yosys/yosys-abc not found"
fi

# 8. Isolated RTL + Firmware Mutation Testing (12 curated RTL, plus 120 auto in release mode, and 41 firmware mutants)
if [ "$MODE" = "fast" ]; then
  skip_stage "rtl_fw_mutations" "--fast mode"
elif [ "$MODE" = "full" ]; then
  run_stage "rtl_fw_mutations" python3 scripts/run_mutations.py --release
else
  run_stage "rtl_fw_mutations" python3 scripts/run_mutations.py --fw-mutants --timeout 60 --min-kill-pct 100.0
fi

TOTAL_DT=$(( $(date +%s) - TOTAL_T0 ))
echo ""
echo "========================================================================"
printf "  %-26s %-8s %s\n" "STAGE" "STATUS" "TIME"
echo "------------------------------------------------------------------------"
for i in "${!STAGES[@]}"; do
  printf "  %-26s %-8s %s\n" "${STAGES[$i]}" "${RESULTS[$i]}" "${TIMES[$i]}"
done
echo "------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf "  PREFLIGHT PASS (total %ds)\n" "$TOTAL_DT"
else
  printf "  PREFLIGHT FAIL (total %ds, logs in %s)\n" "$TOTAL_DT" "$LOG_DIR"
fi
echo "========================================================================"
exit "$FAILED"
