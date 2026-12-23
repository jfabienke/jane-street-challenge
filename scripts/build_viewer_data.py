#!/usr/bin/env python3
"""Build self-contained static data bundle (docs/viewer/viewer_data.js) for the
zero-install ProtoSeq browser trace viewer (docs/viewer/index.html).

Bundles the evidence manifest, signed-draw record, sigrok results, Rigol
waveforms and the single-run UART to SPI trace from render-switch.mjs.

Usage:
  python3 scripts/build_viewer_data.py
"""
from __future__ import annotations

import argparse
import csv
import json
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SCOPE_DIR = REPO_ROOT / "docs/hardware/scope_captures"
VIEWER_DIR = REPO_ROOT / "docs/viewer"
OUT_JS = VIEWER_DIR / "viewer_data.js"


def load_scope_csv_compact(csv_path: Path) -> dict:
    ts: list[float] = []
    cols: list[list[float]] = []
    headers: list[str] = []
    with csv_path.open() as f:
        rdr = csv.reader(f)
        hdr = next(rdr)
        headers = [h.strip() for h in hdr[1:]]
        cols = [[] for _ in headers]
        for row in rdr:
            if len(row) < len(headers) + 1:
                continue
            ts.append(float(row[0]))
            for i in range(len(headers)):
                cols[i].append(round(float(row[i + 1]), 2))
    t0 = ts[0] if ts else 0.0
    dt = (ts[-1] - ts[0]) / max(1, len(ts) - 1) if len(ts) > 1 else 1e-6
    return {
        "kind": "analog",
        "t0_s": t0,
        "dt_s": dt,
        "n": len(ts),
        "channels": [{"name": h.upper().replace("_V", ""), "samples": c} for h, c in zip(headers, cols)],
    }


# Later corrections, shown beside the comparator result as it was recorded.
CORRECTIONS = {
    "hft_tick_trigger": {
        "text": "The trigger leads the end of the last bit by about 40 ns on the wire. "
                "The recorded -21.3 ns uses a nominal bit grid that misses the start bit's extra clock.",
        "url": "https://github.com/jfabienke/jane-street-challenge/blob/main/docs/hardware/"
               "SCOPE-VERIFICATION.md#2026-12-23-correction-to-capture-44",
    },
}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Fail if the viewer bundle is stale")
    args = parser.parse_args()
    manifest = json.loads((REPO_ROOT / "docs/project/EVIDENCE_MANIFEST.json").read_text())
    draw = json.loads((REPO_ROOT / "docs/project/HELD_OUT_DRAW.json").read_text())
    pool = json.loads((REPO_ROOT / "docs/project/HELD_OUT_POOL.json").read_text())
    sigrok = json.loads((REPO_ROOT / "docs/project/SIGROK_VERIFICATION.json").read_text())

    # Index Timing_cert + hex info by name
    hex_map = {img["name"]: img for img in manifest["compiler_and_specs"]["microcode"]["images"]}
    # Index sigrok results
    sr_held = {x["id"]: x for x in sigrok.get("held_out_rtl", [])}
    sr_scope = {x["id"]: x for x in sigrok.get("live_4x4_gl_scope", [])}
    pool_map = {x["id"]: x for x in pool.get("pool", [])}

    # Alias scope capture stem -> microcode .hex stem
    scope_to_hex = {
        "spi_mode0": "spi_flash",
        "i2c_400khz": "i2c_eeprom_looped",
        "smbus": "smbus_pec",
        "onewire": "onewire_master",
        "sent": "sent_frame",
        "swd_tx": "swd",
        "uart": "uart_tx",
    }

    traces: list[dict] = []
    held_ids = {item["id"] for item in draw["drawn"]}
    cap_map = {cap["name"]: cap for cap in manifest["live_hardware_verification"]["captures"]}

    # Missing scope measurements must never turn into simulated passes.
    if not held_ids.issubset(cap_map) or not held_ids.issubset(sr_held):
        raise ValueError("Missing drawn-profile scope trace or independent RTL decode")
    if not all(row["passed"] for row in [*sr_held.values(), *sr_scope.values()]):
        raise ValueError("A sigrok decoder check failed")
    if len(cap_map) != manifest["summary"]["live_scope_captures_total"]:
        raise ValueError("Inconsistent scope census")
    for item in draw["drawn"]:
        pid = item["id"]
        pinfo = pool_map.get(pid, {})
        himg = hex_map.get(pid, {})
        cap = cap_map[pid]
        cmp_data = json.loads((REPO_ROOT / cap["compare_json"]).read_text())
        sr = sr_scope.get(pid) or sr_held.get(pid)
        traces.append({
            "id": pid,
            "title": item["name"],
            "category": "held_out",
            "category_label": f"Held-Out #{item['rank']} (drand 6692565) · FPGA scope",
            "wires": pinfo.get("wires", ""),
            "source": "Rigol MHO954 on Tang Nano 20K" + (
                "" if pid in sr_scope else " · sigrok decode uses a separate RTL trace"),
            "verdict": cmp_data["verdict"],
            "hex_words": himg.get("words"),
            "timing_cert": himg.get("timing_cert"),
            "sigrok": sr,
            "png_rel": f"../hardware/scope_captures/{pid}.png",
            "compare": {
                "mode": cmp_data.get("mode"),
                "timing": cmp_data.get("timing"),
                "checks": cmp_data.get("checks", []),
                "expected": cmp_data.get("expected"),
                "observed": cmp_data.get("observed"),
            },
            "waveform": load_scope_csv_compact(REPO_ROOT / cap["csv"]),
        })

    # Remaining measured traces, including the wire-trigger experiment.
    for cap in manifest["live_hardware_verification"]["captures"]:
        stem = cap["name"]
        if stem in held_ids:
            continue
        cmp_data = json.loads((REPO_ROOT / cap["compare_json"]).read_text())
        hstem = scope_to_hex.get(stem, stem)
        himg = hex_map.get(hstem, {})
        sr = sr_scope.get(stem)
        traces.append({
            "id": stem,
            "title": stem.upper().replace("_", " "),
            "category": "live_scope",
            "category_label": "FPGA scope",
            "wires": cmp_data.get("mode", "Tang Nano 20K FPGA capture"),
            "source": "Rigol MHO954 on Tang Nano 20K" + (
                " · capture predates the continuous-frame TX fix" if hstem == "eth_10baset" else ""),
            "verdict": cmp_data["verdict"],
            "hex_words": himg.get("words"),
            "timing_cert": himg.get("timing_cert"),
            "sigrok": sr,
            "png_rel": f"../hardware/scope_captures/{stem}.png",
            "compare": {
                "mode": cmp_data.get("mode"),
                "timing": cmp_data.get("timing"),
                "checks": cmp_data.get("checks", []),
                "expected": cmp_data.get("expected"),
                "observed": cmp_data.get("observed"),
            },
            "waveform": load_scope_csv_compact(REPO_ROOT / cap["csv"]),
        })

    for trace in traces:
        if trace["id"] in CORRECTIONS:
            trace["correction"] = CORRECTIONS[trace["id"]]
    if not CORRECTIONS.keys() <= {t["id"] for t in traces}:
        raise ValueError("Correction refers to an unknown trace")

    if any(t["verdict"] != "PASS" or t["waveform"]["n"] < 2 for t in traces):
        raise ValueError("Missing samples or failing scope verdict")
    for row in manifest["live_hardware_verification"]["bench_vectors"]:
        name = row["name"]
        wave = load_scope_csv_compact(REPO_ROOT / row["csv"])
        if name in cap_map or wave["n"] != row["samples"]:
            raise ValueError(f"Duplicate or incomplete trace {name}")
        image = hex_map.get(name, {})
        traces.append({
            "id": name, "title": name.upper().replace("_", " "),
            "category": "live_scope", "category_label": "Bench vector",
            "source": "Rigol MHO954 on Tang Nano 20K", "wires": row["detail"],
            "verdict": row["verdict"], "waveform": wave,
            "hex_words": image.get("words"), "timing_cert": image.get("timing_cert"),
            "png_rel": f"../hardware/scope_captures/{name}.png",
        })
    if len({t["id"] for t in traces}) != manifest["summary"]["viewer_scope_traces"]:
        raise ValueError("Inconsistent trace inventory")
    bundle = {
        "mutations": manifest["mutation_testing"],
        "generated_from": "docs/project/EVIDENCE_MANIFEST.json",
        "summary": manifest["summary"],
        "asic_signoff": manifest["asic_signoff"],
        "rtl_freeze": manifest["rtl_freeze"],
        "held_out_draw": draw,
        "handoff": json.loads((REPO_ROOT / "sim/scope/protocol-switch.json").read_text()),
        "sigrok_summary": sigrok["summary"],
        "sigrok_tool": sigrok["tool"],
        "traces": traces,
    }

    VIEWER_DIR.mkdir(parents=True, exist_ok=True)
    js_text = "window.PROTOSEQ_VIEWER_DATA = " + json.dumps(bundle, separators=(",", ":")) + ";\n"
    if args.check:
        if not OUT_JS.exists() or OUT_JS.read_text() != js_text:
            raise SystemExit("Stale viewer data. Run python3 scripts/build_viewer_data.py")
        print(f"Viewer bundle matches {len(traces)} traces and the RTL handoff")
        return
    OUT_JS.write_text(js_text)
    print(f"Wrote {OUT_JS.relative_to(REPO_ROOT)} ({len(js_text)/1024:.1f} KiB, {len(traces)} interactive traces)")


if __name__ == "__main__":
    main()
