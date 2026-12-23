#!/usr/bin/env python3
"""Generate and verify the deterministic machine-readable evidence manifest.

Usage:
  python3 scripts/gen_evidence_manifest.py          # regenerate docs/project/EVIDENCE_MANIFEST.json
  python3 scripts/gen_evidence_manifest.py --check  # verify committed manifest matches repo state
"""

from __future__ import annotations

import argparse
import difflib
import hashlib
import json
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

if __package__:
    from . import scope_vectors
else:
    import scope_vectors

REPO_ROOT = Path(__file__).resolve().parent.parent
MANIFEST_PATH = REPO_ROOT / "docs/project/EVIDENCE_MANIFEST.json"
FREEZE_COMMIT = "18493a2"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def rel(path: Path) -> str:
    return path.relative_to(REPO_ROOT).as_posix()


def collect_rtl_freeze() -> dict:
    proc = subprocess.run(
        ["git", "diff", FREEZE_COMMIT, "--", "rtl/"],
        cwd=REPO_ROOT,
        capture_output=True,
        text=True,
        check=True,
    )
    diff_lines = len(proc.stdout.splitlines())
    rtl_sv_files = sorted(
        rel(p) for p in (REPO_ROOT / "rtl").rglob("*") if p.is_file() and p.suffix in {".sv", ".svh"}
    )
    return {
        "freeze_commit": FREEZE_COMMIT,
        "rtl_diff_lines_since_freeze": diff_lines,
        "rtl_frozen": diff_lines == 0,
        "rtl_file_count": len(rtl_sv_files),
        "rtl_files": rtl_sv_files,
        "verify_command": f"git diff {FREEZE_COMMIT} -- rtl/",
    }


def collect_asic_signoff() -> dict:
    pdk = json.loads((REPO_ROOT / "tinytapeout/tt_submission/pdk.json").read_text())
    info_yaml = (REPO_ROOT / "tinytapeout/info.yaml").read_text()
    top_module = re.search(r'^\s*top_module:\s*"([^"]+)"', info_yaml, re.M)
    tiles = re.search(r'^\s*tiles:\s*"([^"]+)"', info_yaml, re.M)
    clock_hz = re.search(r"^\s*clock_hz:\s*(\d+)", info_yaml, re.M)

    metrics = json.loads((REPO_ROOT / "tinytapeout/signoff/metrics.json").read_text())

    xml_root = ET.parse(REPO_ROOT / "tinytapeout/signoff/precheck_results.xml").getroot()
    prechecks = []
    for tc in xml_root.findall(".//testcase"):
        failed = tc.find("failure") is not None or tc.find("error") is not None
        prechecks.append(
            {
                "name": tc.attrib["name"],
                "passed": not failed,
                "time_s": float(tc.attrib.get("time", "0")),
            }
        )

    submission_files = {}
    for ext in ("gds", "oas", "lef", "v"):
        p = REPO_ROOT / f"tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.{ext}"
        if not p.exists():
            raise FileNotFoundError(f"Missing submission artifact: {p}")
        submission_files[ext] = {
            "path": rel(p),
            "bytes": p.stat().st_size,
            "sha256": sha256_file(p),
        }

    # The hosted run checked this exact GDS. A new layout needs a new run here.
    hosted_precheck = {
        "passed": 10,
        "total": 10,
        "action": "TinyTapeout/tt-gds-action/precheck@ttihp27a",
        "pdk_revision": "e73adb4045731ddec21634146d536380057f6a26",
        "gds_sha256": "6166633d0a8b1c96832c5097434d7078a5dd9b20e9dc215834279d1e88854e50",
        "commit": "85fcfaa68dd20475cf256f0896b29a8fea09f65d",
        "run": "https://github.com/jfabienke/jane-street-challenge/actions/runs/51346993175",
        "workflow": ".github/workflows/precheck.yaml",
    }
    if submission_files["gds"]["sha256"] != hosted_precheck["gds_sha256"]:
        raise ValueError("The submitted GDS changed after the recorded hosted precheck")

    tt_cfg = json.loads((REPO_ROOT / "tinytapeout/src/config.json").read_text())
    clock_period_ns = float(tt_cfg.get("CLOCK_PERIOD", 20.0))

    slow_slack_ns = round(float(metrics["timing__setup__ws__corner:nom_slow_1p08V_125C"]), 3)
    typ_slack_ns = round(float(metrics["timing__setup__ws__corner:nom_typ_1p20V_25C"]), 3)
    fast_slack_ns = round(float(metrics["timing__setup__ws__corner:nom_fast_1p32V_m40C"]), 3)
    slow_fmax_mhz = round(1000.0 / (clock_period_ns - float(metrics["timing__setup__ws__corner:nom_slow_1p08V_125C"])), 2)

    return {
        "flow": (f"{pdk['FLOW_NAME']} {pdk['FLOW_VERSION']} on IHP 130nm SG13CMOS5L "
                 f"(PDK {pdk['PDK_VERSION'][:7]})"),
        "top_module": top_module.group(1) if top_module else "unknown",
        "tiles": tiles.group(1) if tiles else "unknown",
        "clock_hz": int(clock_hz.group(1)) if clock_hz else 0,
        "die_bbox_um": metrics["design__die__bbox"],
        "sram_macro": "RM_IHPSG13_1P_256x64_c2_bm_bist",
        "stdcell_count": int(metrics["design__instance__count__stdcell"]),
        "sequential_cell_count": int(metrics["design__instance__count__class:sequential_cell"]),
        "utilization_total_pct": round(float(metrics["design__instance__utilization"]) * 100.0, 2),
        "utilization_stdcell_pct": round(float(metrics["design__instance__utilization__stdcell"]) * 100.0, 2),
        "wirelength_mm": round(float(metrics["route__wirelength"]) / 1000.0, 2),
        "timing_60mhz_ns": {
            "setup_ws_slow_1p08v_125c": slow_slack_ns,
            "setup_ws_typ_1p20v_25c": typ_slack_ns,
            "setup_ws_fast_1p32v_m40c": fast_slack_ns,
            "hold_ws_min": round(float(metrics["timing__hold__ws"]), 3),
            "setup_violations": int(metrics["timing__setup_vio__count"]),
            "hold_violations": int(metrics["timing__hold_vio__count"]),
            "slow_corner_fmax_mhz": slow_fmax_mhz,
            "slow_max_slew_warnings": int(metrics["design__max_slew_violation__count__corner:nom_slow_1p08V_125C"]),
        },
        "physical_checks": {
            "route_drc_errors": int(metrics["route__drc_errors"]),
            "klayout_drc_errors": int(metrics["klayout__drc_error__count"]),
            "lvs_errors": int(metrics["design__lvs_error__count"]),
            "antenna_violations": int(metrics["route__antenna_violation__count"]),
            "worst_ir_drop_mv": round(float(metrics["ir__drop__worst"]) * 1000.0, 3),
        },
        "tinytapeout_precheck": {
            "passed": sum(1 for c in prechecks if c["passed"]),
            "total": len(prechecks),
            "report_md": "tinytapeout/signoff/precheck_results.md",
            "report_xml": "tinytapeout/signoff/precheck_results.xml",
            "checks": prechecks,
        },
        "hosted_precheck": hosted_precheck,
        "submission_artifacts": submission_files,
        "metrics_json": "tinytapeout/signoff/metrics.json",
    }


def collect_ocaml_specs() -> list[dict]:
    specs = []
    spec_files = [
        ("baseline", REPO_ROOT / "compiler/proto-dsl/lib/specs.ml"),
        ("wave1", REPO_ROOT / "compiler/proto-dsl/lib/specs_wave1.ml"),
        ("wave2", REPO_ROOT / "compiler/proto-dsl/lib/specs_wave2.ml"),
        ("wave3", REPO_ROOT / "compiler/proto-dsl/lib/specs_wave3.ml"),
        ("held_out", REPO_ROOT / "compiler/proto-dsl/lib/specs_held_out.ml"),
        ("usb_host", REPO_ROOT / "compiler/proto-dsl/lib/specs_usb_host.ml"),
        ("wave4", REPO_ROOT / "compiler/proto-dsl/lib/specs_wave4.ml"),
        ("wave5", REPO_ROOT / "compiler/proto-dsl/lib/specs_wave5.ml"),
        ("blind_trial", REPO_ROOT / "compiler/proto-dsl/lib/specs_blind_trial.ml"),
    ]
    declaration = re.compile(r"^let\s+([a-z0-9_]+_spec)\s*:\s*protocol_spec\s*=", re.M)
    # A local pin record may precede the protocol record and also have a name.
    # Inherited specs can override wire without repeating core_clock.
    protocol_name = re.compile(r'\bname\s*=\s*"([^"]+)"\s*;\s*(?:core_clock|wire)\s*=')
    for group, path in spec_files:
        parts = declaration.split(path.read_text())
        for symbol, body in zip(parts[1::2], parts[2::2]):
            match = protocol_name.search(body)
            if not match:
                raise ValueError(f"Missing protocol name for {symbol} in {rel(path)}")
            specs.append(
                {
                    "name": match.group(1),
                    "symbol": symbol,
                    "group": group,
                    "source": rel(path),
                }
            )
    return specs


def collect_microcode_images() -> dict:
    ex_dir = REPO_ROOT / "compiler/proto-asm/examples"
    pasm_files = sorted(ex_dir.glob("*.pasm"))
    hex_files = sorted(ex_dir.glob("*.hex"))

    cert_text = (REPO_ROOT / "docs/reviews/TIMING_CERTIFICATES.md").read_text()
    cert_rows = {}
    row_re = re.compile(
        r"^\|\s*`([^`]+)`\s*\|\s*`(\d+)/256`\s*\|\s*`([^`]+)`\s*\|[^|]*\|[^|]*\|[^|]*\|\s*\*\*`([^`]+)`\*\*\s*\|\s*`(\d+)`\s*\|\s*\*\*([A-Z]+)\*\*\s*\|",
        re.M,
    )
    for m in row_re.finditer(cert_text):
        cert_rows[m.group(1)] = {
            "words": int(m.group(2)),
            "bit_budget": m.group(3),
            "min_slack": m.group(4),
            "delay_slots_ok": int(m.group(5)),
            "status": m.group(6),
        }

    # Map .hex stem -> Timing_cert key where stem differs (`can` -> `can_2_0b`)
    stem_alias = {"can": "can_2_0b"}
    images = []
    for hp in hex_files:
        stem = hp.stem
        lines = [ln.strip() for ln in hp.read_text().splitlines() if ln.strip()]
        pasm = hp.with_suffix(".pasm")
        cert_key = stem_alias.get(stem, stem)
        cert = cert_rows.get(cert_key)
        if not cert or cert["words"] != len(lines) or cert["status"] != "CERTIFIED":
            raise ValueError(f"{stem}: missing or stale Timing_cert row")
        images.append(
            {
                "name": stem,
                "hex": rel(hp),
                "hex_sha256": sha256_file(hp),
                "pasm": rel(pasm) if pasm.exists() else None,
                "words": len(lines),
                "timing_cert": cert,
            }
        )

    certified_count = sum(1 for img in images if img["timing_cert"] and img["timing_cert"]["status"] == "CERTIFIED")
    return {
        "pasm_count": len(pasm_files),
        "hex_count": len(hex_files),
        "timing_cert_certified": certified_count,
        "timing_cert_report": "docs/reviews/TIMING_CERTIFICATES.md",
        "images": images,
    }


def collect_simulation_and_cocotb() -> dict:
    benches = sorted(rel(p) for p in (REPO_ROOT / "sim/regress").glob("tb_*.sv"))

    test_py = (REPO_ROOT / "tinytapeout/test/test.py").read_text()
    cocotb_tests = re.findall(r"(?m)^async\s+def\s+(test_[a-zA-Z0-9_]+)\s*\(", test_py)

    return {
        "sv_regression_benches": {
            "count": len(benches),
            "runner": "sim/run_regress.sh",
            "crv_bench": "sim/regress/tb_proto_core_crv.sv",
            "crv_coverage_bins": 36,
            "hardcaml_equiv_bench": "sim/regress/tb_sbb03_hardcaml_equiv.sv",
            "rp2350_pio_can_bench": "sim/regress/tb_rp2350_pio_can.sv",
            "benches": benches,
        },
        "verilated_sessions": {
            "runner": "bash sim/sessions/run.sh",
            "scope": "sim/sessions/README.md",
            "sources": {
                rel(p): sha256_file(p)
                for p in sorted((REPO_ROOT / "sim/sessions").iterdir())
                if p.suffix in {".cpp", ".py", ".sh"}
            },
            "tls_client": "firmware/host-bus/tests/e2e_tls13_10baset.rs",
        },
        "tinytapeout_blackbox_cocotb": {
            "count": len(cocotb_tests),
            "test_file": "tinytapeout/test/test.py",
            "tests": cocotb_tests,
            "verify_rtl_command": "uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test",
            "verify_gl_command": "uv run --with-requirements tinytapeout/test/requirements.txt make -C tinytapeout/test GATES=yes PDK_ROOT=\"${PDK_ROOT:-$HOME/.pdk}\"",
        },
        "sdf_timing_feasibility": {
            "corner": "nom_slow_1p08V_125C",
            "sdf_gz": "tinytapeout/tt_submission/tt_um_jfabienke_proto_emu__nom_slow_1p08V_125C.sdf.gz",
            "sdf_gz_sha256": sha256_file(
                REPO_ROOT / "tinytapeout/tt_submission/tt_um_jfabienke_proto_emu__nom_slow_1p08V_125C.sdf.gz"
            ),
            "runner": "tinytapeout/test/sdf/run_sdf_feasibility.py",
            "usb_host_command": "python3 tinytapeout/test/sdf/run_sdf_feasibility.py --usb-host",
            "testbench": "tinytapeout/test/sdf/tb_sdf_feasibility.sv",
            "report": "docs/reviews/SDF_TIMING_FEASIBILITY.md",
        },
    }


def collect_formal_verification() -> dict:
    tla_models = sorted(rel(p) for p in (REPO_ROOT / "formal/tla").glob("*.tla"))

    def lean_project(directory: str, runner: str, audit: str, translator: str) -> dict:
        root = REPO_ROOT / "formal" / directory
        queries = (root / audit).read_text()
        return {
            "runner": rel(root / runner),
            "toolchain": (root / "lean-toolchain").read_text().strip(),
            "translator": f"scripts/{translator}",
            "axiom_audit": rel(root / audit),
            "audit_targets": len(set(re.findall(r"^#print axioms (\S+)$", queries, re.MULTILINE))),
        }

    gen_host = (REPO_ROOT / "firmware/host-bus/src/generated_host.rs").read_text()
    kani_harnesses = re.findall(r"#\[kani::proof\]\s*(?:///[^\n]*\n\s*)*fn\s+([a-zA-Z0-9_]+)\s*\(", gen_host)

    return {
        "lean_kernel": lean_project("lean", "run_formal.sh", "check_axioms.lean", "yosys_to_lean.py"),
        "lean_routed": lean_project("lean-gl", "run_formal_gl.sh", "check_axioms_gl.lean", "gl_to_lean.py"),
        "tla_plus": {
            "models": tla_models,
            "readme": "formal/tla/README.md",
            "rtl_trace_replay_checks": 68,
        },
        "yosys_sat_bmc": {
            "sbb01_sbb03_sbb05_runner": "formal/enginelets/run_formal.sh",
            "sbb02_runner": "formal/sbb02/run_formal.sh",
            "sbb04_runner": "formal/sbb04/run_formal.sh",
            "sbb06_runner": "formal/sbb06/run_formal.sh",
        },
        "unbounded_equiv_dprove": {
            "rtl_vs_4x4_gl_script": "formal/equiv/check_equiv.sh",
            "a114_mutant_equiv_script": "formal/equiv/prove_a114_equiv.sh",
        },
        "kani_cbmc": {
            "source": "firmware/host-bus/src/generated_host.rs",
            "harness_count": len(kani_harnesses),
            "harnesses": kani_harnesses,
            "verify_command": "cargo kani --manifest-path firmware/host-bus/Cargo.toml --tests",
        },
        "index_doc": "formal/README.md",
    }


def collect_mutation_testing() -> dict:
    report = (REPO_ROOT / "docs/reviews/MUTATION_REPORT.md").read_text()
    # Ignore later curated-only entries when looking up the last full campaign.
    campaigns = [section for section in report.split("## Run ") if "`120` auto-generated" in section]
    if not campaigns:
        raise ValueError("Missing full mutation campaign")

    def score_for(label: str) -> tuple[int, int]:
        score = re.search(rf"^- \*\*{label}.*?Kill Score:.*?(\d+)/(\d+)", campaigns[-1], re.M)
        if not score:
            raise ValueError(f"Missing full {label} score")
        return int(score[1]), int(score[2])

    rtl_killed, rtl_total = score_for("RTL")
    fw_killed, fw_total = score_for("Firmware")
    if rtl_total - rtl_killed != 1 or "`A114`" not in campaigns[-1]:
        raise ValueError("Recheck the equivalent-mutant exclusion")
    curated_ids = sorted(set(re.findall(r"\|\s*`(M\d+)`\s*\|", report)))
    return {
        "harness": "scripts/run_mutations.py",
        "report": "docs/reviews/MUTATION_REPORT.md",
        "preflight_curated_rtl_mutants": len(curated_ids),
        "preflight_fw_mutants": fw_total,
        "preflight_total": len(curated_ids) + fw_total,
        "full_rtl_mutants": rtl_total,
        "full_rtl_killed": rtl_killed,
        "full_rtl_equivalent_proved": ["A114"],
        "full_rtl_equivalent_proof": "formal/equiv/prove_a114_equiv.sh",
        "full_fw_mutants": fw_total,
        "full_fw_killed": fw_killed,
        "non_equivalent_kill_rate_pct": round(100 * (rtl_killed + fw_killed) / (rtl_total + fw_total - 1), 2),
        "verify_release_command": "python3 scripts/run_mutations.py --release",
        "verify_preflight_command": "python3 scripts/run_mutations.py --fw-mutants --timeout 60 --min-kill-pct 100.0",
    }


def collect_scope_captures() -> dict:
    cap_dir = REPO_ROOT / "docs/hardware/scope_captures"
    compare_files = sorted(cap_dir.glob("*.compare.json"))
    captures = []
    for cf in compare_files:
        stem = cf.name[: -len(".compare.json")]
        png = cap_dir / f"{stem}.png"
        csv = cap_dir / f"{stem}.csv"
        if not png.exists() or not csv.exists():
            raise FileNotFoundError(f"Incomplete capture triplet for {stem}: png={png.exists()}, csv={csv.exists()}")
        data = json.loads(cf.read_text())
        captures.append(
            {
                "name": stem,
                "protocol": data.get("protocol", stem),
                "mode": data.get("mode"),
                "verdict": data.get("verdict"),
                "png": rel(png),
                "csv": rel(csv),
                "compare_json": rel(cf),
            }
        )
    passed = sum(1 for c in captures if c["verdict"] == "PASS")

    swd_ap_json = cap_dir / "swd_rp2350_ap_write.json"
    swd_ap_png = cap_dir / "swd_rp2350_ap_write.png"
    swd_ap_csv = cap_dir / "swd_rp2350_ap_write.csv"
    swd_ap_rw = None
    if swd_ap_json.exists():
        if not swd_ap_png.exists() or not swd_ap_csv.exists():
            raise FileNotFoundError("Incomplete swd_rp2350_ap_write artifact triplet")
        ap_data = json.loads(swd_ap_json.read_text())
        sc = ap_data.get("scope_capture", {})
        swd_ap_rw = {
            "script": "scripts/demo_swd_ap_rw_hardware.py",
            "target_firmware": "firmware/swd-target-rp2350/Cargo.toml",
            "report_json": rel(swd_ap_json),
            "png": rel(swd_ap_png),
            "csv": rel(swd_ap_csv),
            "dpidr": ap_data.get("dpidr"),
            "ap0_idr": ap_data.get("ap0_idr"),
            "sysinfo_chip_id": ap_data.get("sysinfo_chip_id"),
            "written_val": ap_data.get("written_val"),
            "restored_val": ap_data.get("swd_after_restore"),
            "swclk_edges": sc.get("swclk_edges"),
            "req_hex": sc.get("req_hex"),
            "wdata_hex": sc.get("wdata_hex"),
            "wpar_ok": sc.get("wpar_ok"),
            "result": ap_data.get("result"),
        }

    return {
        "instrument": "Rigol MHO954 (4 GSa/s) + Tang Nano 20K (50.143 MHz frozen Gate G1 bitstream)",
        "report": "docs/hardware/SCOPE-VERIFICATION.md",
        "swd_bringup_report": "docs/hardware/SWD-RP2350-BRINGUP.md",
        "swd_ap_rw_hardware": swd_ap_rw,
        "compare_tool": "sim/scope/compare.py",
        "bench_vectors": scope_vectors.collect(REPO_ROOT),
        "passed": passed,
        "total": len(captures),
        "captures": captures,
    }


def collect_companion_pcb() -> dict:
    wing_dir = REPO_ROOT / "hardware/tt-proto-wing"
    v3_zip = wing_dir / "TT-Proto-Wing-V3.zip"
    eth_v3_hex = wing_dir / "profiles/eth_10baset_v3.hex"
    usb_revb_hex = wing_dir / "profiles/usb_ls_revb.hex"
    usb_revb_lines = (
        [ln.strip() for ln in usb_revb_hex.read_text().splitlines() if ln.strip()]
        if usb_revb_hex.exists()
        else []
    )
    return {
        "name": "ProtoSeq Wing V3",
        "dir": "hardware/tt-proto-wing",
        "readme": "hardware/tt-proto-wing/README.md",
        "fab_package_zip": {
            "path": rel(v3_zip),
            "bytes": v3_zip.stat().st_size,
            "sha256": sha256_file(v3_zip),
        },
        "eth_10baset_v3_profile": {
            "patch": rel(eth_v3_hex.with_suffix(".patch")),
            "hex": rel(eth_v3_hex),
            "words": len(eth_v3_hex.read_text().split()),
            "sha256": sha256_file(eth_v3_hex),
        },
        "usb_ls_revb_profile": {
            "pasm": "hardware/tt-proto-wing/profiles/usb_ls_revb.pasm",
            "hex": rel(usb_revb_hex),
            "words": len(usb_revb_lines),
            "sha256": sha256_file(usb_revb_hex),
        },
        "profile_test_runner": "hardware/tt-proto-wing/test-profiles.sh",
    }


def collect_held_out_and_sigrok() -> tuple[dict | None, dict | None]:
    draw_path = REPO_ROOT / "docs/project/HELD_OUT_DRAW.json"
    held_out = None
    if draw_path.exists():
        d = json.loads(draw_path.read_text())
        held_out = {
            "pool_file": d.get("pool_path"),
            "pool_sha256": d.get("pool_sha256"),
            "draw_file": rel(draw_path),
            "report_md": "docs/project/HELD_OUT_ROUND.md",
            "drand_round": d.get("round"),
            "drand_endpoint": d.get("beacon_endpoint"),
            "drand_randomness": d.get("randomness"),
            "draw_count": d.get("draw_count"),
            "drawn_ids": [x["id"] for x in d.get("drawn", [])],
            "verify_command": "uv run --with py-ecc==8.0.0 scripts/held_out_draw.py --verify",
        }
    sigrok_path = REPO_ROOT / "docs/project/SIGROK_VERIFICATION.json"
    sigrok = None
    if sigrok_path.exists():
        s = json.loads(sigrok_path.read_text())
        sigrok = {
            "report_json": rel(sigrok_path),
            "tool": s.get("tool"),
            "summary": s.get("summary"),
            "verify_command": "python3 scripts/verify_sigrok.py",
        }
    return held_out, sigrok


def build_manifest() -> dict:
    ocaml_specs = collect_ocaml_specs()
    microcode = collect_microcode_images()
    sim_cocotb = collect_simulation_and_cocotb()
    scope = collect_scope_captures()
    asic = collect_asic_signoff()
    rtl = collect_rtl_freeze()
    formal = collect_formal_verification()
    mutations = collect_mutation_testing()
    held_out, sigrok = collect_held_out_and_sigrok()

    return {
        "schema_version": "1.3",
        "generator": "scripts/gen_evidence_manifest.py",
        "project": {
            "name": "ProtoSeq (tt_um_jfabienke_proto_emu)",
            "competition": "Jane Street Protocol Emulator ASIC Competition",
            "license": "MIT",
            "readme": "README.md",
            "post_freeze_census": "docs/project/POST_FREEZE_CENSUS.md",
            "handoff_replay": "sim/scope/protocol-switch.json",
            "verify_usb_clocks": "python3 scripts/check_usb_clocks.py",
            "static_trace_viewer": "docs/viewer/index.html",
            "preflight_command": "./scripts/preflight.sh --full",
        },
        "summary": {
            "rtl_frozen_at_18493a2": rtl["rtl_frozen"],
            "ocaml_protocol_specs": len(ocaml_specs),
            "committed_pasm_programs": microcode["pasm_count"],
            "committed_hex_images": microcode["hex_count"],
            "timing_cert_certified_hex": microcode["timing_cert_certified"],
            "sv_regression_benches": sim_cocotb["sv_regression_benches"]["count"],
            "blackbox_cocotb_tests_rtl_and_gl": sim_cocotb["tinytapeout_blackbox_cocotb"]["count"],
            "tinytapeout_prechecks_passed": asic["tinytapeout_precheck"]["passed"],
            "tinytapeout_prechecks_total": asic["tinytapeout_precheck"]["total"],
            "hosted_prechecks_passed": asic["hosted_precheck"]["passed"],
            "hosted_prechecks_total": asic["hosted_precheck"]["total"],
            "asic_tiles": asic["tiles"],
            "asic_slow_setup_slack_ns": asic["timing_60mhz_ns"]["setup_ws_slow_1p08v_125c"],
            "asic_slow_fmax_mhz": asic["timing_60mhz_ns"]["slow_corner_fmax_mhz"],
            "live_scope_captures_passed": scope["passed"],
            "live_scope_captures_total": scope["total"],
            "viewer_scope_traces": scope["total"] + len(scope["bench_vectors"]),
            "scope_vector_checks": {
                label: sum(row["verdict"] == label for row in scope["bench_vectors"])
                for label in ("VECTOR", "PARTIAL", "ACTIVITY")
            },
            "live_swd_ap_rw_verified": bool(scope["swd_ap_rw_hardware"] and scope["swd_ap_rw_hardware"]["result"] == "PASS"),
            "held_out_drand_round": held_out["drand_round"] if held_out else None,
            "held_out_protocols_drawn": held_out["draw_count"] if held_out else 0,
            "sigrok_independent_proofs_passed": sigrok["summary"]["passed"] if sigrok else 0,
            "sigrok_independent_proofs_total": sigrok["summary"]["total"] if sigrok else 0,
            "kani_proof_harnesses": formal["kani_cbmc"]["harness_count"],
            "mutation_non_equivalent_kill_rate_pct": mutations["non_equivalent_kill_rate_pct"],
        },
        "rtl_freeze": rtl,
        "asic_signoff": asic,
        "compiler_and_specs": {
            "single_source_isa_csr": "spec/isa_csr.toml",
            "isa_codegen_check": "python3 scripts/gen_isa_csr.py --check",
            "ocaml_compiler_dir": "compiler/proto-dsl",
            "ocaml_spec_count": len(ocaml_specs),
            "ocaml_specs": ocaml_specs,
            "hardcaml_sbb03_model": "compiler/proto-dsl/lib/sbb03_hardcaml.ml",
            "rust_assembler_dir": "compiler/proto-asm",
            "microcode": microcode,
        },
        "firmware_and_tools": {
            "host_bus_crate": "firmware/host-bus/Cargo.toml",
            "tls13_10baset_e2e_test": "firmware/host-bus/tests/e2e_tls13_10baset.rs",
            "swd_target_rp2350_crate": "firmware/swd-target-rp2350/Cargo.toml",
            "pemctl_crate": "tools/pemctl/Cargo.toml",
            "companion_pcb": collect_companion_pcb(),
        },
        "simulation_and_gate_level": sim_cocotb,
        "formal_verification": formal,
        "mutation_testing": mutations,
        "held_out_sealed_draw": held_out,
        "sigrok_independent_verification": sigrok,
        "live_hardware_verification": scope,
    }


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "--check",
        action="store_true",
        help="Verify committed docs/project/EVIDENCE_MANIFEST.json matches live repo artifacts",
    )
    args = ap.parse_args()

    manifest = build_manifest()
    rendered = json.dumps(manifest, indent=2) + "\n"

    if args.check:
        if not MANIFEST_PATH.exists():
            print(f"ERROR: {rel(MANIFEST_PATH)} does not exist. Run scripts/gen_evidence_manifest.py", file=sys.stderr)
            return 1
        current = MANIFEST_PATH.read_text()
        if current != rendered:
            diff = difflib.unified_diff(
                current.splitlines(keepends=True),
                rendered.splitlines(keepends=True),
                fromfile=rel(MANIFEST_PATH),
                tofile="generated",
            )
            sys.stderr.writelines(list(diff)[:120])
            print(
                f"\nERROR: {rel(MANIFEST_PATH)} is out of sync. Regenerate with: python3 scripts/gen_evidence_manifest.py",
                file=sys.stderr,
            )
            return 1
        s = manifest["summary"]
        print(
            f"OK: {rel(MANIFEST_PATH)} verified "
            f"(frozen={s['rtl_frozen_at_18493a2']}, specs={s['ocaml_protocol_specs']}, "
            f"hex={s['committed_hex_images']}/{s['timing_cert_certified_hex']} cert, "
            f"sv={s['sv_regression_benches']}, cocotb={s['blackbox_cocotb_tests_rtl_and_gl']}, "
            f"precheck={s['tinytapeout_prechecks_passed']}/{s['tinytapeout_prechecks_total']}, "
            f"scope={s['live_scope_captures_passed']}/{s['live_scope_captures_total']})"
        )
        return 0

    MANIFEST_PATH.parent.mkdir(parents=True, exist_ok=True)
    MANIFEST_PATH.write_text(rendered)
    print(f"Wrote {rel(MANIFEST_PATH)} ({len(rendered)} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
