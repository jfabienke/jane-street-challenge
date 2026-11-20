#!/usr/bin/env python3
"""Compare Rigol MHO954 captures and decodes against golden vectors and RTL traces.

Supports:
  1. `rigol --json gateway decode` (Success<DecodeResult> or unwrapped DecodeResult)
     and `rigol --json gateway run-module` (Success<ModuleResult>) outputs from
     ~/Development/rigol (proto schema: crates/rigol-grpc/proto/rigol.proto).
  2. Capture edge lists (JSON edge list, rigol-dsp `Edges` JSON, `flux` intervals,
     CSV time/level, or `SCOPE <cycle> <bits>` logs from sim/scope/capture.py).
  3. Comparisons against:
     (a) tests/golden_vectors/*.json frames (bit-exact)
     (b) protocol frame/pulse-width rules for SMBus, 1-Wire, SENT, DMX512, LIN,
         UART, IrDA SIR, SPI, SWD, CAN, I2C, JTAG, and USB
     (c) sim/scope/capture.py `SCOPE <cycle> <bits>` edge traces converted to
         seconds via --clock-hz with a configurable timing tolerance.

Exit codes:
  0  PASS
  1  FAIL (frame mismatch, CRC/parity/framing error, or timing error > tolerance)
  2  INPUT / CLI ERROR (bad JSON, declined decode, missing file, invalid arguments)
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import statistics
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Sequence

EXIT_PASS = 0
EXIT_FAIL = 1
EXIT_ERROR = 2

# ---------------------------------------------------------------------------
# Protocol CRC / Parity helpers (matching repo scripts & RTL)
# ---------------------------------------------------------------------------

SENT_CRC_TABLE = (0, 13, 7, 10, 14, 3, 9, 4, 1, 12, 6, 11, 15, 2, 8, 5)


def compute_smbus_pec(data: Sequence[int]) -> int:
    """SMBus / PMBus CRC-8: poly x^8 + x^2 + x + 1 (0x07), init 0x00."""
    crc = 0
    for byte in data:
        crc ^= byte & 0xFF
        for _ in range(8):
            crc = ((crc << 1) ^ 0x07) & 0xFF if (crc & 0x80) else (crc << 1) & 0xFF
    return crc


def compute_dallas_crc8(data: Sequence[int]) -> int:
    """Dallas / Maxim 1-Wire CRC-8: reflected poly 0x8C, init 0x00."""
    crc = 0
    for byte in data:
        cur = byte & 0xFF
        for _ in range(8):
            mix = (crc ^ cur) & 1
            crc >>= 1
            if mix:
                crc ^= 0x8C
            cur >>= 1
    return crc


def compute_lin_pid(frame_id: int) -> int:
    """LIN 2.2A Protected Identifier with P0 (bit 6) and P1 (bit 7)."""
    fid = frame_id & 0x3F
    p0 = ((fid >> 0) ^ (fid >> 1) ^ (fid >> 2) ^ (fid >> 4)) & 1
    p1 = (~((fid >> 1) ^ (fid >> 3) ^ (fid >> 4) ^ (fid >> 5))) & 1
    return fid | (p0 << 6) | (p1 << 7)


def compute_lin_checksum(pid: int, data: Sequence[int], enhanced: bool = True) -> int:
    """LIN 8-bit ones-complement sum with carry over [pid] + data (or data only)."""
    total = (pid & 0xFF) if enhanced else 0
    for byte in data:
        total += byte & 0xFF
        if total > 0xFF:
            total = (total & 0xFF) + 1
    return (~total) & 0xFF


def compute_sent_crc4(nibbles: Sequence[int]) -> int:
    """SAE J2716 SENT CRC-4: poly x^4 + x^3 + x^2 + 1, seed 5."""
    crc = 5
    for nib in nibbles:
        crc = SENT_CRC_TABLE[crc ^ (nib & 0x0F)]
    return crc


def parse_hex_bytes(spec: str) -> list[int]:
    """Parse space/comma/colon-separated hex bytes (e.g. '33 CC 44' or '0x33,0xCC')."""
    cleaned = spec.replace(",", " ").replace(":", " ").strip()
    if not cleaned:
        return []
    out: list[int] = []
    for tok in cleaned.split():
        val = int(tok, 16)
        if not 0 <= val <= 0xFF:
            raise ValueError(f"Byte out of range 0x00..0xFF: {tok}")
        out.append(val)
    return out


def parse_int_auto(val: Any) -> int:
    if isinstance(val, int):
        return val
    return int(str(val).strip(), 0)


# ---------------------------------------------------------------------------
# Data structures
# ---------------------------------------------------------------------------


@dataclass
class Edge:
    time_s: float
    level: int  # 0 or 1 after the transition at time_s


@dataclass
class CheckResult:
    name: str
    passed: bool
    detail: str


@dataclass
class TimingMetrics:
    bit_period_s: float | None = None
    nominal_bit_period_s: float | None = None
    measured_rate_hz: float | None = None
    nominal_rate_hz: float | None = None
    rate_error_pct: float | None = None
    jitter_pp_s: float | None = None
    jitter_rms_s: float | None = None
    max_edge_error_s: float | None = None
    rms_edge_error_s: float | None = None
    worst_edge_index: int | None = None
    per_edge_errors_s: list[float] = field(default_factory=list)


@dataclass
class ComparisonReport:
    protocol: str
    mode: str
    passed: bool
    frame_match: bool
    checks: list[CheckResult] = field(default_factory=list)
    timing: TimingMetrics = field(default_factory=TimingMetrics)
    expected: dict[str, Any] = field(default_factory=dict)
    observed: dict[str, Any] = field(default_factory=dict)

    def add_check(self, name: str, passed: bool, detail: str) -> None:
        self.checks.append(CheckResult(name=name, passed=passed, detail=detail))

    def finalize(self) -> "ComparisonReport":
        self.passed = all(c.passed for c in self.checks) and len(self.checks) > 0
        return self

    def to_dict(self) -> dict[str, Any]:
        return {
            "verdict": "PASS" if self.passed else "FAIL",
            "protocol": self.protocol,
            "mode": self.mode,
            "frame_match": self.frame_match,
            "checks": [
                {"name": c.name, "passed": c.passed, "detail": c.detail}
                for c in self.checks
            ],
            "timing": {
                "bit_period_s": self.timing.bit_period_s,
                "nominal_bit_period_s": self.timing.nominal_bit_period_s,
                "measured_rate_hz": self.timing.measured_rate_hz,
                "nominal_rate_hz": self.timing.nominal_rate_hz,
                "rate_error_pct": self.timing.rate_error_pct,
                "jitter_pp_s": self.timing.jitter_pp_s,
                "jitter_rms_s": self.timing.jitter_rms_s,
                "max_edge_error_s": self.timing.max_edge_error_s,
                "rms_edge_error_s": self.timing.rms_edge_error_s,
                "worst_edge_index": self.timing.worst_edge_index,
                "edge_error_count": len(self.timing.per_edge_errors_s),
                "per_edge_errors_s": self.timing.per_edge_errors_s,
            },
            "expected": self.expected,
            "observed": self.observed,
        }

    def format_text(self) -> str:
        lines = [
            f"[{ 'PASS' if self.passed else 'FAIL' }] protocol={self.protocol} mode={self.mode} frame_match={self.frame_match}",
        ]
        t = self.timing
        if t.bit_period_s is not None or t.measured_rate_hz is not None:
            parts = []
            if t.bit_period_s is not None:
                parts.append(f"bit_period={t.bit_period_s * 1e6:.4f} us")
            if t.measured_rate_hz is not None:
                parts.append(f"rate={t.measured_rate_hz:.2f} Hz")
            if t.rate_error_pct is not None:
                parts.append(f"rate_err={t.rate_error_pct:+.3f}%")
            if t.jitter_pp_s is not None:
                parts.append(f"jitter_pp={t.jitter_pp_s * 1e9:.2f} ns")
            if t.jitter_rms_s is not None:
                parts.append(f"jitter_rms={t.jitter_rms_s * 1e9:.2f} ns")
            if t.max_edge_error_s is not None:
                parts.append(
                    f"max_edge_err={t.max_edge_error_s * 1e9:.2f} ns (edge #{t.worst_edge_index})"
                )
            lines.append("  timing: " + ", ".join(parts))
        for chk in self.checks:
            tag = "OK  " if chk.passed else "FAIL"
            lines.append(f"  [{tag}] {chk.name}: {chk.detail}")
        return "\n".join(lines)


# ---------------------------------------------------------------------------
# Input Parsers: Rigol Gateway JSON, Edge Lists, and SCOPE Logs
# ---------------------------------------------------------------------------


class InputError(ValueError):
    """Raised when input JSON/CSV/SCOPE data is malformed or declined."""


def unwrap_rigol_envelope(payload: dict[str, Any]) -> dict[str, Any]:
    """Unwrap rigol-core Success<T> = {"v": 1, "data": T} if present."""
    if not isinstance(payload, dict):
        raise InputError("Expected a JSON object at top level")
    if "error" in payload and "data" not in payload:
        raise InputError(f"Rigol CLI reported failure: {payload['error']}")
    if "data" in payload and isinstance(payload["data"], dict):
        return payload["data"]
    return payload


def extract_decode_variant(payload: dict[str, Any]) -> tuple[str, dict[str, Any], dict[str, Any]]:
    """Extract (variant_name, variant_body, raw_decode_result) from rigol decode JSON.

    Handles both prost-serde PascalCase externally tagged enums
    (`{"result": {"Lin": {...}}}`) and lowercase variant keys (`{"result": {"lin": {...}}}`).
    """
    data = unwrap_rigol_envelope(payload)
    if data.get("decoded") is False:
        reason = data.get("declined") or "unspecified reason"
        raise InputError(f"Rigol decode declined: {reason}")
    res = data.get("result")
    if not isinstance(res, dict) or len(res) != 1:
        raise InputError(
            "Expected DecodeResult.result to be a single-key object (e.g. {'Lin': {...}})"
        )
    variant, body = next(iter(res.items()))
    if not isinstance(body, dict):
        raise InputError(f"DecodeResult.result.{variant} must be an object")
    return variant.lower(), body, data


def extract_module_result(payload: dict[str, Any]) -> tuple[str, dict[str, Any], dict[str, Any]]:
    """Extract (module_name, parsed_module_json, raw_module_result) from run-module JSON."""
    data = unwrap_rigol_envelope(payload)
    if "module" not in data or "json" not in data:
        raise InputError("Not a Rigol ModuleResult JSON object")
    if not data.get("ok", False):
        raise InputError(f"Rigol WASM module {data.get('module')!r} failed: {data.get('error')}")
    inner = data["json"]
    parsed = json.loads(inner) if isinstance(inner, str) else inner
    if not isinstance(parsed, dict):
        raise InputError("Parsed ModuleResult.json must be a JSON object")
    return str(data["module"]), parsed, data


def parse_scope_log(
    text: str,
    clock_hz: float,
    bit_index: int = -1,
    start_marker: str | None = None,
    stop_marker: str | None = None,
) -> list[Edge]:
    """Parse sim/scope/capture.py `SCOPE <cycle> <bits>` lines into Edge list in seconds."""
    if clock_hz <= 0.0:
        raise InputError(f"clock_hz must be positive, got {clock_hz}")
    body = text
    lead_in_line: str | None = None
    if start_marker is not None:
        if start_marker not in body:
            raise InputError(f"start_marker {start_marker!r} not found in SCOPE log")
        before, body = body.split(start_marker, 1)
        prev_scope = [ln for ln in before.splitlines() if ln.strip().startswith("SCOPE ")]
        if prev_scope:
            lead_in_line = prev_scope[-1]
    if stop_marker is not None:
        if stop_marker not in body:
            raise InputError(f"stop_marker {stop_marker!r} not found in SCOPE log")
        body, _ = body.split(stop_marker, 1)

    raw_lines: list[str] = []
    if lead_in_line is not None:
        raw_lines.append(lead_in_line)
    for ln in body.splitlines():
        if ln.strip().startswith("SCOPE "):
            raw_lines.append(ln.strip())

    if not raw_lines:
        raise InputError("No 'SCOPE <cycle> <bits>' lines found")

    edges: list[Edge] = []
    prev_level: int | None = None
    for ln in raw_lines:
        parts = ln.split()
        if len(parts) < 3:
            continue
        cycle = int(parts[1])
        bits = parts[2]
        idx = bit_index if bit_index >= 0 else len(bits) + bit_index
        if not 0 <= idx < len(bits):
            raise InputError(f"bit_index {bit_index} out of range for bits {bits!r}")
        ch = bits[idx]
        if ch not in ("0", "1"):
            continue
        level = int(ch)
        time_s = cycle / clock_hz
        if prev_level is None or level != prev_level:
            edges.append(Edge(time_s=time_s, level=level))
            prev_level = level
    return edges


def parse_edge_list_json(payload: Any) -> list[Edge]:
    """Parse capture edge list from several supported JSON shapes:
      1. {"edges": [{"time_s": ..., "level": 0|1}, ...]}  (or "time_ns" / "time_us")
      2. rigol-dsp `Edges` JSON: {"dt": ..., "rising": [...], "falling": [...]}
      3. [{"time_s": ..., "level": 0|1}, ...]
    """
    if isinstance(payload, dict) and "data" in payload and isinstance(payload["data"], dict):
        payload = payload["data"]

    if isinstance(payload, list):
        raw_edges = payload
    elif isinstance(payload, dict) and "edges" in payload:
        raw_edges = payload["edges"]
    elif isinstance(payload, dict) and "rising" in payload and "falling" in payload:
        dt = float(payload.get("dt", 0.0))
        if dt <= 0.0:
            sr = float(payload.get("sample_rate_hz", 0.0))
            if sr <= 0.0:
                raise InputError("rigol-dsp Edges JSON requires positive 'dt' or 'sample_rate_hz'")
            dt = 1.0 / sr
        x0 = float(payload.get("x_origin", 0.0))
        combined: list[Edge] = []
        for idx in payload["rising"]:
            combined.append(Edge(time_s=x0 + float(idx) * dt, level=1))
        for idx in payload["falling"]:
            combined.append(Edge(time_s=x0 + float(idx) * dt, level=0))
        combined.sort(key=lambda e: e.time_s)
        return _dedupe_edges(combined)
    else:
        raise InputError("Unrecognized edge-list JSON format")

    edges: list[Edge] = []
    for item in raw_edges:
        if not isinstance(item, dict):
            raise InputError("Each entry in 'edges' must be an object")
        if "time_s" in item:
            t_s = float(item["time_s"])
        elif "time_us" in item:
            t_s = float(item["time_us"]) * 1e-6
        elif "time_ns" in item:
            t_s = float(item["time_ns"]) * 1e-9
        elif "t" in item:
            t_s = float(item["t"])
        else:
            raise InputError(f"Edge entry missing timestamp field: {item}")
        if "level" in item:
            lvl = int(item["level"])
        elif "value" in item:
            lvl = int(item["value"])
        elif "kind" in item:
            lvl = 1 if str(item["kind"]).lower().startswith("ris") else 0
        else:
            raise InputError(f"Edge entry missing level/value/kind field: {item}")
        if lvl not in (0, 1):
            raise InputError(f"Edge level must be 0 or 1, got {lvl}")
        edges.append(Edge(time_s=t_s, level=lvl))
    edges.sort(key=lambda e: e.time_s)
    return _dedupe_edges(edges)


def parse_edge_list_csv(text: str, threshold_v: float | None = None) -> list[Edge]:
    """Parse CSV edge or voltage trace (`time_s,level` or `time_ns,level` or `time_s,volts`)."""
    reader = csv.DictReader(text.splitlines())
    if not reader.fieldnames:
        raise InputError("CSV edge list is missing a header row")
    fields = [f.strip().lower() for f in reader.fieldnames]
    time_col = next((c for c in ("time_s", "time_us", "time_ns", "t") if c in fields), None)
    val_col = next((c for c in ("level", "bit", "volts", "ch1_v", "v") if c in fields), None)
    if time_col is None or val_col is None:
        raise InputError(f"CSV header must include time and level/volts columns, got {fields}")
    scale = 1.0 if time_col in ("time_s", "t") else (1e-6 if time_col == "time_us" else 1e-9)
    rows: list[tuple[float, float]] = []
    for row in reader:
        norm = {k.strip().lower(): v.strip() for k, v in row.items() if k is not None}
        rows.append((float(norm[time_col]) * scale, float(norm[val_col])))
    if not rows:
        raise InputError("CSV contains no data rows")
    if val_col in ("volts", "ch1_v", "v"):
        if threshold_v is None:
            vals = [v for _, v in rows]
            threshold_v = 0.5 * (min(vals) + max(vals))
        edges = [Edge(time_s=t, level=1 if v >= threshold_v else 0) for t, v in rows]
    else:
        edges = [Edge(time_s=t, level=1 if v >= 0.5 else 0) for t, v in rows]
    return _dedupe_edges(edges)


def load_edges_from_path(
    path: Path,
    clock_hz: float | None = None,
    bit_index: int = -1,
    threshold_v: float | None = None,
) -> list[Edge]:
    text = path.read_text(encoding="utf-8")
    stripped = text.lstrip()
    if stripped.startswith("{") or stripped.startswith("["):
        return parse_edge_list_json(json.loads(text))
    if any(ln.strip().startswith("SCOPE ") for ln in text.splitlines()[:50]):
        if clock_hz is None:
            raise InputError(f"SCOPE trace {path} requires --clock-hz")
        return parse_scope_log(text, clock_hz=clock_hz, bit_index=bit_index)
    return parse_edge_list_csv(text, threshold_v=threshold_v)


def _dedupe_edges(edges: Sequence[Edge]) -> list[Edge]:
    out: list[Edge] = []
    for e in edges:
        if not out or e.level != out[-1].level:
            out.append(e)
    return out


# ---------------------------------------------------------------------------
# Edge Timing & Jitter Analysis
# ---------------------------------------------------------------------------


def level_at_edges(edges: Sequence[Edge], t_s: float) -> int:
    """Return signal level at time t_s from a sorted transition list."""
    if not edges:
        raise InputError("Empty edge list")
    if t_s < edges[0].time_s:
        return 1 - edges[0].level
    lo, hi = 0, len(edges) - 1
    while lo < hi:
        mid = (lo + hi + 1) // 2
        if edges[mid].time_s <= t_s:
            lo = mid
        else:
            hi = mid - 1
    return edges[lo].level


def pulse_durations_s(edges: Sequence[Edge]) -> list[tuple[float, int, float]]:
    """Return list of (start_time_s, level, duration_s) between consecutive edges."""
    out: list[tuple[float, int, float]] = []
    for a, b in zip(edges, edges[1:]):
        out.append((a.time_s, a.level, b.time_s - a.time_s))
    return out


def compute_bit_timing_from_edges(
    edges: Sequence[Edge],
    nominal_bit_s: float | None = None,
) -> TimingMetrics:
    """Estimate bit period and edge jitter relative to a bit grid from transitions."""
    metrics = TimingMetrics(nominal_bit_period_s=nominal_bit_s)
    if nominal_bit_s and nominal_bit_s > 0:
        metrics.nominal_rate_hz = 1.0 / nominal_bit_s
    pulses = pulse_durations_s(edges)
    if not pulses:
        return metrics
    durations = [d for _, _, d in pulses if d > 0.0]
    if not durations:
        return metrics

    est_bit = nominal_bit_s if (nominal_bit_s and nominal_bit_s > 0) else min(durations)
    # Refine bit period from all pulses that round cleanly to integer bit multiples
    bit_estimates: list[float] = []
    residuals: list[float] = []
    t0 = edges[0].time_s
    for d in durations:
        k = max(1, round(d / est_bit))
        per_bit = d / k
        if abs(per_bit - est_bit) / est_bit <= 0.25:
            bit_estimates.append(per_bit)
    if bit_estimates:
        measured_bit = statistics.mean(bit_estimates)
    else:
        measured_bit = est_bit
    metrics.bit_period_s = measured_bit
    metrics.measured_rate_hz = 1.0 / measured_bit if measured_bit > 0 else None
    if nominal_bit_s and nominal_bit_s > 0 and metrics.measured_rate_hz is not None:
        nom_rate = 1.0 / nominal_bit_s
        metrics.rate_error_pct = 100.0 * (metrics.measured_rate_hz - nom_rate) / nom_rate

    for e in edges:
        rel = e.time_s - t0
        nearest = round(rel / measured_bit) * measured_bit
        residuals.append(rel - nearest)
    if len(residuals) >= 2:
        metrics.jitter_pp_s = max(residuals) - min(residuals)
        metrics.jitter_rms_s = math.sqrt(sum(r * r for r in residuals) / len(residuals))
    return metrics


def compare_edge_traces(
    measured_edges: Sequence[Edge],
    ref_edges: Sequence[Edge],
    timing_tol_s: float,
    protocol: str = "edge_trace",
    nominal_bit_s: float | None = None,
) -> ComparisonReport:
    """Compare measured edge transitions against a reference edge trace (e.g. SCOPE)."""
    report = ComparisonReport(protocol=protocol, mode="edge_trace", passed=False, frame_match=False)

    # Drop any synthetic initial steady-state lead-in before the first actual transition
    # when aligning: align on first transition of both traces.
    m_edges = _dedupe_edges(measured_edges)
    r_edges = _dedupe_edges(ref_edges)

    # Strip lead-in state entry if first edge matches the level before the first real transition
    if len(r_edges) >= 2 and len(m_edges) == len(r_edges) - 1 and m_edges[0].level == r_edges[1].level:
        r_edges = r_edges[1:]
    elif len(m_edges) >= 2 and len(r_edges) == len(m_edges) - 1 and r_edges[0].level == m_edges[1].level:
        m_edges = m_edges[1:]

    report.expected = {
        "edge_count": len(r_edges),
        "first_level": r_edges[0].level if r_edges else None,
        "timing_tol_s": timing_tol_s,
    }
    report.observed = {
        "edge_count": len(m_edges),
        "first_level": m_edges[0].level if m_edges else None,
    }

    if not r_edges:
        raise InputError("Reference trace has no edges")
    if not m_edges:
        report.add_check("edge_count", False, f"Measured 0 edges (expected {len(r_edges)})")
        return report.finalize()

    count_ok = len(m_edges) == len(r_edges)
    report.add_check(
        "edge_count",
        count_ok,
        f"measured={len(m_edges)}, expected={len(r_edges)}",
    )

    n_cmp = min(len(m_edges), len(r_edges))
    pol_mismatches = [
        i for i in range(n_cmp) if m_edges[i].level != r_edges[i].level
    ]
    pol_ok = len(pol_mismatches) == 0
    report.add_check(
        "edge_polarity",
        pol_ok,
        "all matched" if pol_ok else f"polarity mismatch at edge indices {pol_mismatches[:8]}",
    )

    m0 = m_edges[0].time_s
    r0 = r_edges[0].time_s
    errors = [(m_edges[i].time_s - m0) - (r_edges[i].time_s - r0) for i in range(n_cmp)]
    abs_errors = [abs(e) for e in errors]
    max_err = max(abs_errors) if abs_errors else 0.0
    worst_idx = abs_errors.index(max_err) if abs_errors else 0
    rms_err = math.sqrt(sum(e * e for e in errors) / len(errors)) if errors else 0.0

    # Derive timing & jitter stats
    ref_pulses = [d for _, _, d in pulse_durations_s(r_edges) if d > 0]
    inferred_bit = nominal_bit_s or (min(ref_pulses) if ref_pulses else None)
    timing = compute_bit_timing_from_edges(m_edges, nominal_bit_s=inferred_bit)
    timing.per_edge_errors_s = errors
    timing.max_edge_error_s = max_err
    timing.rms_edge_error_s = rms_err
    timing.worst_edge_index = worst_idx
    if len(errors) >= 2:
        timing.jitter_pp_s = max(errors) - min(errors)
        timing.jitter_rms_s = rms_err
    report.timing = timing

    tol_ok = max_err <= timing_tol_s
    report.add_check(
        "edge_timing",
        tol_ok,
        f"max_err={max_err * 1e9:.2f} ns (edge #{worst_idx}), rms={rms_err * 1e9:.2f} ns, tol={timing_tol_s * 1e9:.2f} ns",
    )

    report.frame_match = count_ok and pol_ok
    return report.finalize()


# ---------------------------------------------------------------------------
# Protocol Comparators (Golden Vector + Decode JSON + Edge-List)
# ---------------------------------------------------------------------------


def _select_golden_vector(
    golden: dict[str, Any],
    list_key: str = "vectors",
    index: int = 0,
    test_name: str | None = None,
) -> dict[str, Any]:
    vecs = golden.get(list_key)
    if not isinstance(vecs, list) or not vecs:
        raise InputError(f"Golden JSON missing non-empty '{list_key}' list")
    if test_name is not None:
        for v in vecs:
            if v.get("test_name") == test_name or v.get("transaction") == test_name:
                return v
        raise InputError(f"Golden vector {test_name!r} not found in '{list_key}'")
    if not 0 <= index < len(vecs):
        raise InputError(f"Golden vector index {index} out of range (0..{len(vecs)-1})")
    return vecs[index]


def _check_rate_tolerance(
    report: ComparisonReport,
    measured_hz: float | None,
    nominal_hz: float | None,
    tol_pct: float,
    label: str = "bitrate",
) -> None:
    if measured_hz is None or measured_hz <= 0:
        return
    report.timing.measured_rate_hz = measured_hz
    report.timing.bit_period_s = 1.0 / measured_hz
    if nominal_hz is not None and nominal_hz > 0:
        report.timing.nominal_rate_hz = nominal_hz
        report.timing.nominal_bit_period_s = 1.0 / nominal_hz
        err_pct = 100.0 * (measured_hz - nominal_hz) / nominal_hz
        report.timing.rate_error_pct = err_pct
        ok = abs(err_pct) <= tol_pct
        report.add_check(
            label,
            ok,
            f"measured={measured_hz:.2f} Hz vs nominal={nominal_hz:.2f} Hz ({err_pct:+.3f}%, tol=±{tol_pct:.2f}%)",
        )


def _frame_timestamp_jitter(times_s: Sequence[float], nominal_step_s: float | None = None) -> tuple[float | None, float | None]:
    if len(times_s) < 3:
        return None, None
    gaps = [b - a for a, b in zip(times_s, times_s[1:]) if b > a]
    if len(gaps) < 2:
        return None, None
    ref = nominal_step_s if (nominal_step_s and nominal_step_s > 0) else min(gaps)
    # Keep gaps within 1.5x of minimum gap (adjacent frames, excluding inter-burst idle)
    adj = [g for g in gaps if g <= 1.5 * ref]
    if len(adj) < 2:
        adj = gaps
    mean_g = statistics.mean(adj)
    residuals = [g - mean_g for g in adj]
    j_pp = max(residuals) - min(residuals)
    j_rms = math.sqrt(sum(r * r for r in residuals) / len(residuals))
    return j_pp, j_rms


def compare_uart(
    decode_payload: dict[str, Any],
    golden: dict[str, Any] | None = None,
    expected_bytes: Sequence[int] | None = None,
    vector_index: int = 0,
    nominal_baud: float | None = None,
    rate_tol_pct: float = 2.0,
) -> ComparisonReport:
    variant, body, _ = extract_decode_variant(decode_payload)
    if variant != "uart":
        raise InputError(f"Expected Uart decode variant, got {variant!r}")

    report = ComparisonReport(protocol="uart", mode="rigol_decode", passed=False, frame_match=False)
    frames = body.get("frames", [])
    obs_bytes = [int(f["value"]) & 0xFF for f in frames]
    framing_errs = int(body.get("framing_errors", 0))
    parity_errs = int(body.get("parity_errors", 0))
    baud = float(body.get("baud", 0.0)) or None

    if expected_bytes is None and golden is not None:
        vec = _select_golden_vector(golden, "vectors", index=vector_index)
        expected_bytes = [int(vec["byte_val"]) & 0xFF]

    report.expected = {"bytes": [f"0x{b:02X}" for b in (expected_bytes or [])]}
    report.observed = {
        "bytes": [f"0x{b:02X}" for b in obs_bytes],
        "frames_total": body.get("frames_total", len(frames)),
        "framing_errors": framing_errs,
        "parity_errors": parity_errs,
        "baud": baud,
    }

    report.add_check("framing_errors", framing_errs == 0, f"framing_errors={framing_errs}")
    report.add_check("parity_errors", parity_errs == 0, f"parity_errors={parity_errs}")

    if expected_bytes is not None:
        exp_list = list(expected_bytes)
        match = obs_bytes[: len(exp_list)] == exp_list and len(obs_bytes) >= len(exp_list)
        report.frame_match = match and framing_errs == 0 and parity_errs == 0
        report.add_check(
            "bytes_match",
            match,
            f"observed={[f'0x{b:02X}' for b in obs_bytes[:len(exp_list)]]} vs expected={[f'0x{b:02X}' for b in exp_list]}",
        )
    else:
        report.frame_match = len(obs_bytes) > 0 and framing_errs == 0 and parity_errs == 0
        report.add_check("frames_present", len(obs_bytes) > 0, f"decoded {len(obs_bytes)} frame(s)")

    _check_rate_tolerance(report, baud, nominal_baud, rate_tol_pct, label="baud")
    times = [float(f["time_s"]) for f in frames if "time_s" in f]
    j_pp, j_rms = _frame_timestamp_jitter(times, (10.0 / baud) if baud else None)
    report.timing.jitter_pp_s = j_pp
    report.timing.jitter_rms_s = j_rms
    return report.finalize()


def compare_sir(
    decode_payload: dict[str, Any],
    golden: dict[str, Any] | None = None,
    expected_bytes: Sequence[int] | None = None,
    vector_index: int = 0,
    nominal_baud: float | None = None,
    rate_tol_pct: float = 3.0,
    ratio_tol: float = 0.25,
) -> ComparisonReport:
    variant, body, _ = extract_decode_variant(decode_payload)
    if variant != "sir":
        raise InputError(f"Expected Sir decode variant, got {variant!r}")

    report = ComparisonReport(protocol="sir", mode="rigol_decode", passed=False, frame_match=False)
    frames = body.get("frames", [])
    obs_bytes = [int(f["value"]) & 0xFF for f in frames]
    integrity_failures = int(body.get("integrity_failures", 0))
    looks_like_sir = bool(body.get("looks_like_sir", False))
    pulse_ratio = float(body.get("pulse_ratio", 0.0))
    pulse_width_us = float(body.get("pulse_width_us", 0.0))
    pulse_std_us = float(body.get("pulse_width_stddev_us", 0.0))
    baud = float(body.get("baud", 0.0)) or None

    if expected_bytes is None and golden is not None:
        vec = _select_golden_vector(golden, "vectors", index=vector_index)
        expected_bytes = [int(vec["byte_val"]) & 0xFF]

    report.expected = {"bytes": [f"0x{b:02X}" for b in (expected_bytes or [])]}
    report.observed = {
        "bytes": [f"0x{b:02X}" for b in obs_bytes],
        "baud": baud,
        "pulse_width_us": pulse_width_us,
        "pulse_width_stddev_us": pulse_std_us,
        "pulse_ratio": pulse_ratio,
        "looks_like_sir": looks_like_sir,
        "integrity_failures": integrity_failures,
    }

    report.add_check("looks_like_sir", looks_like_sir, f"looks_like_sir={looks_like_sir}")
    report.add_check(
        "pulse_ratio",
        abs(pulse_ratio - 1.0) <= ratio_tol,
        f"pulse_ratio={pulse_ratio:.3f} (3/16 nominal=1.000, tol=±{ratio_tol:.2f})",
    )
    report.add_check(
        "integrity_failures",
        integrity_failures == 0,
        f"integrity_failures={integrity_failures}",
    )

    if expected_bytes is not None:
        exp_list = list(expected_bytes)
        match = obs_bytes[: len(exp_list)] == exp_list and len(obs_bytes) >= len(exp_list)
        report.frame_match = match and integrity_failures == 0
        report.add_check(
            "bytes_match",
            match,
            f"observed={[f'0x{b:02X}' for b in obs_bytes[:len(exp_list)]]} vs expected={[f'0x{b:02X}' for b in exp_list]}",
        )
    else:
        report.frame_match = len(obs_bytes) > 0 and integrity_failures == 0
        report.add_check("frames_present", len(obs_bytes) > 0, f"decoded {len(obs_bytes)} frame(s)")

    _check_rate_tolerance(report, baud, nominal_baud, rate_tol_pct, label="baud")
    report.timing.jitter_rms_s = pulse_std_us * 1e-6
    return report.finalize()


def compare_lin(
    decode_payload: dict[str, Any] | None = None,
    edges: Sequence[Edge] | None = None,
    expected_id: int = 0x23,
    expected_data: Sequence[int] = (0x11, 0x22, 0x33, 0x44),
    enhanced: bool = True,
    nominal_baud: float | None = 19200.0,
    rate_tol_pct: float = 2.0,
    min_break_bits: float = 12.5,
) -> ComparisonReport:
    exp_id = expected_id & 0x3F
    exp_pid = compute_lin_pid(exp_id)
    exp_data = [b & 0xFF for b in expected_data]
    exp_cksum = compute_lin_checksum(exp_pid, exp_data, enhanced=enhanced)
    exp_kind = "enhanced" if enhanced else "classic"

    if decode_payload is not None:
        variant, body, _ = extract_decode_variant(decode_payload)
        if variant != "lin":
            raise InputError(f"Expected Lin decode variant, got {variant!r}")
        report = ComparisonReport(protocol="lin", mode="rigol_decode", passed=False, frame_match=False)
        frames = body.get("frames", [])
        bitrate = float(body.get("bitrate", 0.0)) or None
        integrity_failures = int(body.get("integrity_failures", 0))
        breaks_seen = int(body.get("breaks_seen", 0))
        report.expected = {
            "id": f"0x{exp_id:02X}",
            "pid": f"0x{exp_pid:02X}",
            "data": [f"0x{b:02X}" for b in exp_data],
            "checksum": f"0x{exp_cksum:02X}",
            "checksum_kind": exp_kind,
            "min_break_bits": min_break_bits,
        }
        if not frames:
            report.observed = {"frames_total": 0, "breaks_seen": breaks_seen, "bitrate": bitrate}
            report.add_check("frame_present", False, f"0 LIN frames decoded (breaks_seen={breaks_seen})")
            return report.finalize()
        f0 = frames[0]
        obs_id = int(f0["id"]) & 0x3F
        obs_pid = int(f0["pid"]) & 0xFF
        obs_data = [int(b) & 0xFF for b in f0.get("data", [])]
        obs_cksum = int(f0["checksum"]) & 0xFF
        obs_kind = str(f0.get("checksum_kind", "")).lower()
        obs_sync_ok = bool(f0.get("sync_ok", False))
        obs_parity_ok = bool(f0.get("parity_ok", False))
        obs_break = float(f0.get("break_bits", 0.0))

        report.observed = {
            "id": f"0x{obs_id:02X}",
            "pid": f"0x{obs_pid:02X}",
            "data": [f"0x{b:02X}" for b in obs_data],
            "checksum": f"0x{obs_cksum:02X}",
            "checksum_kind": obs_kind,
            "sync_ok": obs_sync_ok,
            "parity_ok": obs_parity_ok,
            "break_bits": obs_break,
            "bitrate": bitrate,
        }
        report.add_check("break_length", obs_break >= min_break_bits, f"break={obs_break:.2f} bits (min {min_break_bits})")
        report.add_check("sync_byte", obs_sync_ok, f"sync_ok={obs_sync_ok}")
        report.add_check("pid_match", obs_pid == exp_pid and obs_parity_ok, f"observed=0x{obs_pid:02X} (parity_ok={obs_parity_ok}) vs expected=0x{exp_pid:02X}")
        report.add_check("data_match", obs_data == exp_data, f"observed={[f'0x{b:02X}' for b in obs_data]} vs expected={[f'0x{b:02X}' for b in exp_data]}")
        cksum_ok = obs_cksum == exp_cksum and obs_kind in (exp_kind, "either")
        report.add_check("checksum_match", cksum_ok, f"observed=0x{obs_cksum:02X} ({obs_kind}) vs expected=0x{exp_cksum:02X} ({exp_kind})")
        report.add_check("integrity_failures", integrity_failures == 0, f"integrity_failures={integrity_failures}")
        report.frame_match = obs_sync_ok and obs_parity_ok and obs_pid == exp_pid and obs_data == exp_data and cksum_ok
        _check_rate_tolerance(report, bitrate, nominal_baud, rate_tol_pct, label="bitrate")
        return report.finalize()

    if edges is None:
        raise InputError("LIN comparison requires either Rigol decode JSON or an edge list")

    # Edge-list LIN decoder
    report = ComparisonReport(protocol="lin", mode="edge_list", passed=False, frame_match=False)
    pulses = pulse_durations_s(edges)
    if not pulses:
        raise InputError("LIN edge list contains fewer than 2 transitions")
    low_pulses = [(t, d) for t, lvl, d in pulses if lvl == 0 and d > 0]
    if not low_pulses:
        raise InputError("LIN edge list contains no low pulses")

    bit_s = (1.0 / nominal_baud) if (nominal_baud and nominal_baud > 0) else min(d for _, _, d in pulses if d > 0)
    # Locate break: longest low pulse >= 10 bit times
    break_candidates = [(t, d) for t, d in low_pulses if d >= 10.0 * bit_s]
    if not break_candidates:
        report.add_check("break_present", False, f"no low pulse >= 10 bit times (bit={bit_s*1e6:.2f} us)")
        return report.finalize()
    brk_t, brk_d = break_candidates[0]
    brk_end = brk_t + brk_d

    # Decode 8N1 bytes after break_end (allowing arbitrary inter-byte gaps for host-driven demos)
    decoded_bytes, byte_bit_s, framing_errors = _decode_8n_bytes_from_edges(
        edges, start_after_s=brk_end, nominal_bit_s=bit_s, stop_bits=1
    )
    eff_bit_s = byte_bit_s or bit_s
    break_bits = brk_d / eff_bit_s
    report.timing = compute_bit_timing_from_edges(edges, nominal_bit_s=bit_s)
    if byte_bit_s:
        report.timing.bit_period_s = byte_bit_s
        report.timing.measured_rate_hz = 1.0 / byte_bit_s
        if nominal_baud:
            report.timing.nominal_rate_hz = nominal_baud
            report.timing.nominal_bit_period_s = 1.0 / nominal_baud
            report.timing.rate_error_pct = 100.0 * (report.timing.measured_rate_hz - nominal_baud) / nominal_baud

    report.expected = {
        "sync": "0x55",
        "pid": f"0x{exp_pid:02X}",
        "data": [f"0x{b:02X}" for b in exp_data],
        "checksum": f"0x{exp_cksum:02X}",
    }
    report.observed = {
        "break_bits": round(break_bits, 3),
        "raw_bytes": [f"0x{b:02X}" for b in decoded_bytes],
        "framing_errors": framing_errors,
    }
    report.add_check("break_length", break_bits >= min_break_bits, f"break={break_bits:.2f} bits (min {min_break_bits})")
    report.add_check("framing_errors", framing_errors == 0, f"framing_errors={framing_errors}")
    if len(decoded_bytes) < 3:
        report.add_check("frame_length", False, f"decoded only {len(decoded_bytes)} byte(s) after break")
        return report.finalize()

    obs_sync = decoded_bytes[0]
    obs_pid = decoded_bytes[1]
    obs_data = decoded_bytes[2:-1]
    obs_cksum = decoded_bytes[-1]
    report.add_check("sync_byte", obs_sync == 0x55, f"observed=0x{obs_sync:02X} vs expected=0x55")
    report.add_check("pid_match", obs_pid == exp_pid, f"observed=0x{obs_pid:02X} vs expected=0x{exp_pid:02X}")
    report.add_check("data_match", obs_data == exp_data, f"observed={[f'0x{b:02X}' for b in obs_data]} vs expected={[f'0x{b:02X}' for b in exp_data]}")
    report.add_check("checksum_match", obs_cksum == exp_cksum, f"observed=0x{obs_cksum:02X} vs expected=0x{exp_cksum:02X}")
    report.frame_match = (
        framing_errors == 0
        and obs_sync == 0x55
        and obs_pid == exp_pid
        and obs_data == exp_data
        and obs_cksum == exp_cksum
    )
    if nominal_baud and report.timing.measured_rate_hz:
        _check_rate_tolerance(report, report.timing.measured_rate_hz, nominal_baud, rate_tol_pct, label="bitrate")
    return report.finalize()


def _decode_8n_bytes_from_edges(
    edges: Sequence[Edge],
    start_after_s: float,
    nominal_bit_s: float,
    stop_bits: int = 1,
) -> tuple[list[int], float | None, int]:
    """Decode asynchronous 8N1 or 8N2 bytes from an edge list starting after start_after_s."""
    # Find falling edges after start_after_s
    falling = [e.time_s for e in edges if e.level == 0 and e.time_s >= start_after_s]
    if not falling:
        return [], None, 0
    # Refine bit period from pulses >= 0.5*nominal_bit_s and <= 1.5*nominal_bit_s after start_after_s
    single_bits = [
        d
        for t, _, d in pulse_durations_s(edges)
        if t >= start_after_s and 0.6 * nominal_bit_s <= d <= 1.4 * nominal_bit_s
    ]
    bit_s = statistics.mean(single_bits) if single_bits else nominal_bit_s

    decoded: list[int] = []
    framing_errors = 0
    cursor = start_after_s
    frame_bits = 1 + 8 + stop_bits
    last_t = edges[-1].time_s + frame_bits * bit_s

    for f_t in falling:
        if f_t < cursor - 0.15 * bit_s:
            continue
        if f_t + (frame_bits - 0.5) * bit_s > last_t + 1e-12:
            break
        start_lvl = level_at_edges(edges, f_t + 0.5 * bit_s)
        if start_lvl != 0:
            continue
        val = 0
        for b in range(8):
            if level_at_edges(edges, f_t + (1.5 + b) * bit_s) == 1:
                val |= 1 << b
        stops_ok = all(
            level_at_edges(edges, f_t + (9.5 + s) * bit_s) == 1 for s in range(stop_bits)
        )
        if not stops_ok:
            framing_errors += 1
        decoded.append(val)
        cursor = f_t + (frame_bits - 0.25) * bit_s

    return decoded, bit_s, framing_errors


def compare_dmx512(
    edges: Sequence[Edge] | None = None,
    decode_payload: dict[str, Any] | None = None,
    expected_start_code: int = 0x00,
    expected_channels: Sequence[int] = (255, 128, 0, 64, 192, 255, 0, 128),
    nominal_baud: float = 250_000.0,
    rate_tol_pct: float = 2.0,
    min_break_us: float = 88.0,
    min_mab_us: float = 8.0,
) -> ComparisonReport:
    """Verify ANSI E1.11 DMX512 frame (Break + MAB + Start Code + 8N2 slots)."""
    exp_slots = [expected_start_code & 0xFF] + [c & 0xFF for c in expected_channels]

    if edges is not None:
        report = ComparisonReport(protocol="dmx512", mode="edge_list", passed=False, frame_match=False)
        pulses = pulse_durations_s(edges)
        if not pulses:
            raise InputError("DMX512 edge list contains fewer than 2 transitions")
        bit_s = 1.0 / nominal_baud
        # Find Break: first low pulse >= 18 bit times (nominal 22 bits = 88 us @ 250kbaud)
        brk_idx = next(
            (i for i, (_, lvl, d) in enumerate(pulses) if lvl == 0 and d >= 18.0 * bit_s),
            None,
        )
        if brk_idx is None:
            report.add_check("break_present", False, f"no low Break pulse >= {18*bit_s*1e6:.1f} us found")
            return report.finalize()
        brk_t, _, brk_d = pulses[brk_idx]
        if brk_idx + 1 >= len(pulses) or pulses[brk_idx + 1][1] != 1:
            report.add_check("mab_present", False, "missing high Mark-After-Break pulse after Break")
            return report.finalize()
        mab_t, _, mab_d = pulses[brk_idx + 1]
        slots_start = mab_t + mab_d

        obs_slots, meas_bit_s, framing_errs = _decode_8n_bytes_from_edges(
            edges, start_after_s=slots_start - 0.1 * bit_s, nominal_bit_s=bit_s, stop_bits=2
        )
        slot_edges = [e for e in edges if e.time_s >= slots_start - 0.1 * bit_s]
        report.timing = compute_bit_timing_from_edges(slot_edges or edges, nominal_bit_s=bit_s)
        if meas_bit_s:
            report.timing.bit_period_s = meas_bit_s
            report.timing.measured_rate_hz = 1.0 / meas_bit_s
            report.timing.nominal_rate_hz = nominal_baud
            report.timing.nominal_bit_period_s = bit_s
            report.timing.rate_error_pct = 100.0 * (report.timing.measured_rate_hz - nominal_baud) / nominal_baud

        report.expected = {
            "min_break_us": min_break_us,
            "min_mab_us": min_mab_us,
            "start_code": f"0x{expected_start_code:02X}",
            "channels": list(expected_channels),
        }
        report.observed = {
            "break_us": round(brk_d * 1e6, 3),
            "mab_us": round(mab_d * 1e6, 3),
            "slots": obs_slots,
            "framing_errors": framing_errs,
        }
        # Allow small sample-quantization margin (1% below spec floor if nominal_baud was scaled)
        brk_ok = brk_d * 1e6 >= min_break_us * 0.98
        mab_ok = mab_d * 1e6 >= min_mab_us * 0.98
        report.add_check("break_width", brk_ok, f"break={brk_d*1e6:.2f} us (min {min_break_us:.1f} us)")
        report.add_check("mab_width", mab_ok, f"mab={mab_d*1e6:.2f} us (min {min_mab_us:.1f} us)")
        report.add_check("framing_8n2", framing_errs == 0, f"8N2 framing_errors={framing_errs}")
        slots_ok = obs_slots[: len(exp_slots)] == exp_slots and len(obs_slots) >= len(exp_slots)
        report.add_check(
            "slots_match",
            slots_ok,
            f"observed={obs_slots[:len(exp_slots)]} vs expected={exp_slots}",
        )
        _check_rate_tolerance(report, report.timing.measured_rate_hz, nominal_baud, rate_tol_pct, label="baud")
        report.frame_match = brk_ok and mab_ok and framing_errs == 0 and slots_ok
        return report.finalize()

    if decode_payload is not None:
        variant, body, _ = extract_decode_variant(decode_payload)
        if variant == "dmx512":
            report = ComparisonReport(protocol="dmx512", mode="rigol_decode", passed=False, frame_match=False)
            frames = body.get("frames", [])
            baud = float(body.get("baud", 0.0)) or None
            breaks_seen = int(body.get("breaks_seen", 0))
            report.expected = {
                "min_break_us": min_break_us,
                "min_mab_us": min_mab_us,
                "start_code": f"0x{expected_start_code:02X}",
                "channels": list(expected_channels),
            }
            if not frames:
                report.observed = {"frames_total": 0, "breaks_seen": breaks_seen, "baud": baud}
                report.add_check("frame_present", False, f"0 DMX512 frames decoded (breaks_seen={breaks_seen})")
                return report.finalize()
            f0 = frames[0]
            brk_us = float(f0.get("break_us", 0.0))
            mab_us = float(f0.get("mab_us", 0.0))
            obs_sc = int(f0.get("start_code", 0)) & 0xFF
            obs_ch = [int(b) & 0xFF for b in f0.get("slots", [])]
            obs_slots = [obs_sc] + obs_ch
            slot_errs = int(f0.get("framing_errors", 0))
            report.observed = {
                "break_us": round(brk_us, 3),
                "mab_us": round(mab_us, 3),
                "start_code": f"0x{obs_sc:02X}",
                "slots": obs_slots,
                "framing_errors": slot_errs,
                "baud": baud,
            }
            brk_ok = brk_us >= min_break_us * 0.98
            mab_ok = mab_us >= min_mab_us * 0.98
            report.add_check("break_width", brk_ok, f"break={brk_us:.2f} us (min {min_break_us:.1f} us)")
            report.add_check("mab_width", mab_ok, f"mab={mab_us:.2f} us (min {min_mab_us:.1f} us)")
            report.add_check("framing_8n2", slot_errs == 0, f"8N2 framing_errors={slot_errs}")
            slots_ok = obs_slots[: len(exp_slots)] == exp_slots and len(obs_slots) >= len(exp_slots)
            report.add_check(
                "slots_match",
                slots_ok,
                f"observed={obs_slots[:len(exp_slots)]} vs expected={exp_slots}",
            )
            _check_rate_tolerance(report, baud, nominal_baud, rate_tol_pct, label="baud")
            report.frame_match = brk_ok and mab_ok and slot_errs == 0 and slots_ok
            return report.finalize()
        if variant != "uart":
            raise InputError(f"DMX512 decode expects Dmx512 or Uart variant, got {variant!r}")
        # Fallback: `rigol gateway decode uart --baud 250000` decodes Break as a 0x00 framing_error frame,
        # followed by clean 8N2 slots (second stop bit acts as idle).
        report = ComparisonReport(protocol="dmx512", mode="rigol_uart_fallback", passed=False, frame_match=False)
        frames = body.get("frames", [])
        baud = float(body.get("baud", 0.0)) or None
        # First framing-error 0x00 corresponds to DMX Break
        idx = 0
        saw_break = False
        if frames and frames[0].get("framing_error") and int(frames[0]["value"]) == 0:
            saw_break = True
            idx = 1
        data_frames = frames[idx:]
        obs_slots = [int(f["value"]) & 0xFF for f in data_frames]
        slot_errs = sum(1 for f in data_frames if f.get("framing_error") or f.get("parity_error"))
        report.expected = {"start_code": f"0x{expected_start_code:02X}", "channels": list(expected_channels)}
        report.observed = {"saw_break_framing_err": saw_break, "slots": obs_slots, "slot_framing_errors": slot_errs, "baud": baud}
        report.add_check("break_detected", saw_break, f"leading break framing_error={saw_break}")
        report.add_check("slot_framing", slot_errs == 0, f"slot_framing_errors={slot_errs}")
        slots_ok = obs_slots[: len(exp_slots)] == exp_slots and len(obs_slots) >= len(exp_slots)
        report.add_check("slots_match", slots_ok, f"observed={obs_slots[:len(exp_slots)]} vs expected={exp_slots}")
        _check_rate_tolerance(report, baud, nominal_baud, rate_tol_pct, label="baud")
        report.frame_match = saw_break and slot_errs == 0 and slots_ok
        return report.finalize()

    raise InputError("DMX512 comparison requires either an edge list or a Rigol UART decode JSON")


def compare_sent(
    edges: Sequence[Edge] | None = None,
    decode_payload: dict[str, Any] | None = None,
    expected_status: int = 0,
    expected_ch1: int = 0x123,
    expected_ch2: int = 0x456,
    nominal_tick_us: float = 3.0,
    tick_tol_pct: float = 5.0,
    pulse_tol_ticks: float = 0.45,
) -> ComparisonReport:
    """Verify SAE J2716 SENT frame from edge list OR `rigol gateway decode flux` intervals_ns."""
    exp_nibbles = [
        (expected_ch1 >> 8) & 0xF,
        (expected_ch1 >> 4) & 0xF,
        (expected_ch1 >> 0) & 0xF,
        (expected_ch2 >> 8) & 0xF,
        (expected_ch2 >> 4) & 0xF,
        (expected_ch2 >> 0) & 0xF,
    ]
    exp_crc = compute_sent_crc4(exp_nibbles)
    exp_ticks = [56, 12 + (expected_status & 0xF)] + [12 + n for n in exp_nibbles] + [12 + exp_crc]

    low_widths_s: list[float] | None = None
    periods_s: list[float]
    mode: str

    if decode_payload is not None:
        variant, body, _ = extract_decode_variant(decode_payload)
        if variant == "sent":
            report = ComparisonReport(protocol="sent", mode="rigol_decode", passed=False, frame_match=False)
            frames = body.get("frames", [])
            nom_tick_s = nominal_tick_us * 1e-6
            report.expected = {
                "tick_us": nominal_tick_us,
                "status": expected_status & 0xF,
                "ch1": f"0x{expected_ch1 & 0xFFF:03X}",
                "ch2": f"0x{expected_ch2 & 0xFFF:03X}",
                "nibbles": exp_nibbles,
                "crc4": f"0x{exp_crc:01X}",
            }
            if not frames:
                report.observed = {"frames_total": 0}
                report.add_check("frame_present", False, "0 SENT frames decoded")
                return report.finalize()
            f0 = frames[0]
            tick_us = float(f0.get("tick_us", 0.0))
            tick_s = tick_us * 1e-6
            obs_status = int(f0.get("status", 0)) & 0xF
            obs_nibbles = [int(n) & 0xF for n in f0.get("data", [])]
            obs_crc = int(f0.get("crc", 0)) & 0xF
            crc_valid_flag = bool(f0.get("crc_valid", False))
            max_tick_err = float(f0.get("max_nibble_error_ticks", 0.0))
            obs_ch1 = (
                ((obs_nibbles[0] << 8) | (obs_nibbles[1] << 4) | obs_nibbles[2])
                if len(obs_nibbles) >= 6
                else -1
            )
            obs_ch2 = (
                ((obs_nibbles[3] << 8) | (obs_nibbles[4] << 4) | obs_nibbles[5])
                if len(obs_nibbles) >= 6
                else -1
            )
            tick_err_pct = 100.0 * (tick_us - nominal_tick_us) / nominal_tick_us
            report.timing = TimingMetrics(
                bit_period_s=tick_s if tick_s > 0 else None,
                nominal_bit_period_s=nom_tick_s,
                measured_rate_hz=(1.0 / tick_s) if tick_s > 0 else None,
                nominal_rate_hz=1.0 / nom_tick_s,
                rate_error_pct=-tick_err_pct / (1.0 + tick_err_pct / 100.0) if tick_us > 0 else None,
                max_edge_error_s=max_tick_err * tick_s if tick_s > 0 else None,
            )
            report.observed = {
                "tick_us": round(tick_us, 4),
                "sync_us": round(float(f0.get("sync_us", 0.0)), 3),
                "status": obs_status,
                "ch1": f"0x{obs_ch1:03X}" if obs_ch1 >= 0 else None,
                "ch2": f"0x{obs_ch2:03X}" if obs_ch2 >= 0 else None,
                "nibbles": obs_nibbles,
                "crc4": f"0x{obs_crc:01X}",
                "crc_kind": f0.get("crc_kind"),
                "max_nibble_error_ticks": round(max_tick_err, 4),
            }
            tick_rate_ok = abs(tick_err_pct) <= tick_tol_pct
            report.add_check(
                "tick_period",
                tick_rate_ok,
                f"calibrated tick={tick_us:.4f} us vs nominal={nominal_tick_us:.4f} us ({tick_err_pct:+.2f}%, tol=±{tick_tol_pct:.1f}%)",
            )
            grid_ok = max_tick_err <= pulse_tol_ticks
            report.add_check(
                "pulse_grid",
                grid_ok,
                f"max pulse rounding err={max_tick_err:.3f} ticks (tol={pulse_tol_ticks:.2f} ticks)",
            )
            calc_crc = compute_sent_crc4(obs_nibbles) if len(obs_nibbles) == 6 else -1
            crc_ok = crc_valid_flag and obs_crc == calc_crc and obs_crc == exp_crc
            report.add_check(
                "crc4",
                crc_ok,
                f"observed=0x{obs_crc:X}, computed=0x{calc_crc:X}, expected=0x{exp_crc:X}, crc_valid={crc_valid_flag} ({f0.get('crc_kind')})",
            )
            payload_ok = obs_status == (expected_status & 0xF) and obs_nibbles == exp_nibbles
            report.add_check(
                "payload_match",
                payload_ok,
                f"status={obs_status} ch1=0x{obs_ch1:03X} ch2=0x{obs_ch2:03X} vs expected status={expected_status&0xF} ch1=0x{expected_ch1&0xFFF:03X} ch2=0x{expected_ch2&0xFFF:03X}",
            )
            report.frame_match = crc_ok and payload_ok
            return report.finalize()
        if variant != "flux":
            raise InputError(f"SENT Rigol decode expects Sent or Flux variant, got {variant!r}")
        mode = "rigol_flux_intervals"
        intervals_ns = body.get("intervals_ns", [])
        if len(intervals_ns) < 9:
            raise InputError(f"SENT needs >= 9 falling-edge intervals (Sync+Status+6Data+CRC), got {len(intervals_ns)}")
        periods_s = [float(x) * 1e-9 for x in intervals_ns]
    elif edges is not None:
        mode = "edge_list"
        falling_t = [e.time_s for e in edges if e.level == 0]
        if len(falling_t) < 10:
            raise InputError(f"SENT needs >= 10 falling edges (9 intervals), got {len(falling_t)}")
        periods_s = [b - a for a, b in zip(falling_t, falling_t[1:])]
        pulses = pulse_durations_s(edges)
        low_widths_s = [d for _, lvl, d in pulses if lvl == 0]
    else:
        raise InputError("SENT comparison requires either an edge list or Rigol Flux decode JSON")

    report = ComparisonReport(protocol="sent", mode=mode, passed=False, frame_match=False)

    # Locate the 56-tick calibration/sync pulse (longest period in first few pulses, >= 45 nominal ticks)
    # Using ratio vs subsequent pulses: sync (~56 ticks) is 2.07x..4.67x any nibble (12..27 ticks).
    sync_idx = 0
    for i in range(len(periods_s) - 8):
        cand_tick = periods_s[i] / 56.0
        nxt = periods_s[i + 1 : i + 9]
        if all(11.0 * cand_tick <= p <= 28.0 * cand_tick for p in nxt):
            sync_idx = i
            break

    frame_periods = periods_s[sync_idx : sync_idx + 9]
    if len(frame_periods) < 9:
        report.add_check("frame_length", False, f"found only {len(frame_periods)} intervals from sync")
        return report.finalize()

    tick_s = frame_periods[0] / 56.0
    measured_ticks = [p / tick_s for p in frame_periods]
    rounded_ticks = [round(t) for t in measured_ticks]
    tick_errors = [m - r for m, r in zip(measured_ticks, rounded_ticks)]
    time_errors_s = [(m - e) * tick_s for m, e in zip(measured_ticks, exp_ticks)]

    obs_status = rounded_ticks[1] - 12
    obs_nibbles = [t - 12 for t in rounded_ticks[2:8]]
    obs_crc = rounded_ticks[8] - 12
    calc_crc = compute_sent_crc4(obs_nibbles) if all(0 <= n <= 15 for n in obs_nibbles) else -1
    obs_ch1 = ((obs_nibbles[0] & 0xF) << 8) | ((obs_nibbles[1] & 0xF) << 4) | (obs_nibbles[2] & 0xF)
    obs_ch2 = ((obs_nibbles[3] & 0xF) << 8) | ((obs_nibbles[4] & 0xF) << 4) | (obs_nibbles[5] & 0xF)

    nom_tick_s = nominal_tick_us * 1e-6
    tick_err_pct = 100.0 * (tick_s - nom_tick_s) / nom_tick_s
    max_tick_err = max(abs(e) for e in tick_errors)
    abs_time_errs = [abs(e) for e in time_errors_s]
    max_time_err = max(abs_time_errs)
    worst_idx = abs_time_errs.index(max_time_err)
    rms_time_err = math.sqrt(sum(e * e for e in time_errors_s) / len(time_errors_s))

    report.timing = TimingMetrics(
        bit_period_s=tick_s,
        nominal_bit_period_s=nom_tick_s,
        measured_rate_hz=1.0 / tick_s,
        nominal_rate_hz=1.0 / nom_tick_s,
        rate_error_pct=-tick_err_pct / (1.0 + tick_err_pct / 100.0),
        jitter_pp_s=max(time_errors_s) - min(time_errors_s),
        jitter_rms_s=rms_time_err,
        max_edge_error_s=max_time_err,
        rms_edge_error_s=rms_time_err,
        worst_edge_index=worst_idx,
        per_edge_errors_s=time_errors_s,
    )
    report.expected = {
        "tick_us": nominal_tick_us,
        "status": expected_status & 0xF,
        "ch1": f"0x{expected_ch1 & 0xFFF:03X}",
        "ch2": f"0x{expected_ch2 & 0xFFF:03X}",
        "nibbles": exp_nibbles,
        "crc4": f"0x{exp_crc:01X}",
    }
    report.observed = {
        "tick_us": round(tick_s * 1e6, 4),
        "status": obs_status,
        "ch1": f"0x{obs_ch1:03X}",
        "ch2": f"0x{obs_ch2:03X}",
        "nibbles": obs_nibbles,
        "crc4": f"0x{obs_crc:01X}" if 0 <= obs_crc <= 15 else obs_crc,
        "measured_ticks": [round(t, 3) for t in measured_ticks],
    }

    tick_rate_ok = abs(tick_err_pct) <= tick_tol_pct
    report.add_check(
        "tick_period",
        tick_rate_ok,
        f"calibrated tick={tick_s*1e6:.4f} us vs nominal={nominal_tick_us:.4f} us ({tick_err_pct:+.2f}%, tol=±{tick_tol_pct:.1f}%)",
    )
    grid_ok = max_tick_err <= pulse_tol_ticks
    report.add_check(
        "pulse_grid",
        grid_ok,
        f"max pulse rounding err={max_tick_err:.3f} ticks (tol={pulse_tol_ticks:.2f} ticks)",
    )
    if low_widths_s is not None and len(low_widths_s) >= sync_idx + 9:
        frame_lows_ticks = [w / tick_s for w in low_widths_s[sync_idx : sync_idx + 9]]
        low_ok = all(abs(lt - 5.0) <= max(0.6, pulse_tol_ticks) for lt in frame_lows_ticks)
        report.add_check(
            "low_pulse_width",
            low_ok,
            f"low widths in ticks={[round(x, 2) for x in frame_lows_ticks]} (expected 5.0)",
        )
    crc_ok = obs_crc == calc_crc and obs_crc == exp_crc
    report.add_check("crc4", crc_ok, f"observed=0x{obs_crc:X}, computed=0x{calc_crc:X}, expected=0x{exp_crc:X}")
    payload_ok = obs_status == (expected_status & 0xF) and obs_nibbles == exp_nibbles
    report.add_check(
        "payload_match",
        payload_ok,
        f"status={obs_status} ch1=0x{obs_ch1:03X} ch2=0x{obs_ch2:03X} vs expected status={expected_status&0xF} ch1=0x{expected_ch1&0xFFF:03X} ch2=0x{expected_ch2&0xFFF:03X}",
    )
    report.frame_match = crc_ok and payload_ok
    return report.finalize()


def compare_onewire(
    decode_payload: dict[str, Any] | None = None,
    edges: Sequence[Edge] | None = None,
    expected_bytes: Sequence[int] = (0x33, 0xCC, 0x44),
    expected_speed: str = "standard",
    require_presence: bool = False,
    min_reset_us: float = 440.0,
    bit_boundary_us: float = 30.0,
) -> ComparisonReport:
    exp_list = [b & 0xFF for b in expected_bytes]

    if decode_payload is not None:
        variant, body, _ = extract_decode_variant(decode_payload)
        if variant != "onewire":
            raise InputError(f"Expected Onewire decode variant, got {variant!r}")
        report = ComparisonReport(protocol="onewire", mode="rigol_decode", passed=False, frame_match=False)
        resets = int(body.get("resets", 0))
        presence = bool(body.get("presence_detected", False))
        speed = str(body.get("speed", "")).lower()
        obs_entries = body.get("bytes", [])
        obs_bytes = [int(b["value"]) & 0xFF for b in obs_entries]
        rom_cmd = str(body.get("rom_command", ""))

        report.expected = {
            "speed": expected_speed,
            "bytes": [f"0x{b:02X}" for b in exp_list],
            "require_presence": require_presence,
        }
        report.observed = {
            "speed": speed,
            "resets": resets,
            "presence_detected": presence,
            "bytes": [f"0x{b:02X}" for b in obs_bytes],
            "rom_command": rom_cmd,
        }
        report.add_check("reset_pulse", resets >= 1, f"resets={resets}")
        report.add_check("speed", speed == expected_speed.lower(), f"observed={speed!r} vs expected={expected_speed!r}")
        if require_presence:
            report.add_check("presence_pulse", presence, f"presence_detected={presence}")
        match = obs_bytes[: len(exp_list)] == exp_list and len(obs_bytes) >= len(exp_list)
        report.add_check(
            "bytes_match",
            match,
            f"observed={[f'0x{b:02X}' for b in obs_bytes[:len(exp_list)]]} vs expected={[f'0x{b:02X}' for b in exp_list]}",
        )
        times = [float(b["time_s"]) for b in obs_entries if "time_s" in b]
        j_pp, j_rms = _frame_timestamp_jitter(times)
        report.timing.jitter_pp_s = j_pp
        report.timing.jitter_rms_s = j_rms
        report.frame_match = resets >= 1 and match and (presence or not require_presence)
        return report.finalize()

    if edges is None:
        raise InputError("1-Wire comparison requires either Rigol decode JSON or an edge list")

    report = ComparisonReport(protocol="onewire", mode="edge_list", passed=False, frame_match=False)
    scale = 0.1 if expected_speed.lower() == "overdrive" else 1.0
    rst_min = min_reset_us * scale
    bnd = bit_boundary_us * scale
    lows = [(t, d * 1e6) for t, lvl, d in pulse_durations_s(edges) if lvl == 0 and d > 0]
    resets = [d for _, d in lows if d >= rst_min]
    bits: list[tuple[float, int]] = []
    for t, d_us in lows:
        if d_us >= rst_min or d_us < 1.0 * scale:
            continue
        bits.append((t, 1 if d_us < bnd else 0))

    obs_bytes: list[int] = []
    for i in range(0, len(bits) - 7, 8):
        val = 0
        for b in range(8):
            if bits[i + b][1]:
                val |= 1 << b
        obs_bytes.append(val)

    slot_starts = [t for t, _ in bits]
    slot_periods = [b - a for a, b in zip(slot_starts, slot_starts[1:]) if 0 < (b - a) < 500e-6]
    if slot_periods:
        mean_slot = statistics.mean(slot_periods)
        report.timing.bit_period_s = mean_slot
        report.timing.measured_rate_hz = 1.0 / mean_slot
        if len(slot_periods) >= 2:
            report.timing.jitter_pp_s = max(slot_periods) - min(slot_periods)
            report.timing.jitter_rms_s = math.sqrt(
                sum((p - mean_slot) ** 2 for p in slot_periods) / len(slot_periods)
            )

    report.expected = {"min_reset_us": rst_min, "bytes": [f"0x{b:02X}" for b in exp_list]}
    report.observed = {
        "reset_widths_us": [round(r, 2) for r in resets],
        "bytes": [f"0x{b:02X}" for b in obs_bytes],
    }
    report.add_check("reset_pulse", len(resets) >= 1, f"resets_us={[round(r, 1) for r in resets]} (min {rst_min:.1f} us)")
    match = obs_bytes[: len(exp_list)] == exp_list and len(obs_bytes) >= len(exp_list)
    report.add_check(
        "bytes_match",
        match,
        f"observed={[f'0x{b:02X}' for b in obs_bytes[:len(exp_list)]]} vs expected={[f'0x{b:02X}' for b in exp_list]}",
    )
    report.frame_match = len(resets) >= 1 and match
    return report.finalize()


def compare_smbus(
    decode_payload: dict[str, Any],
    expected_addr_7bit: int = 0x5A,
    expected_cmd: int = 0x21,
    expected_data: Sequence[int] = (0x5A,),
    require_ack: bool = False,
    nominal_clock_hz: float | None = 100_000.0,
    rate_tol_pct: float = 5.0,
) -> ComparisonReport:
    """Verify SMBus / PMBus Write with PEC from `rigol gateway decode i2c` or `run-module smbus`."""
    addr_byte = (expected_addr_7bit << 1) & 0xFE
    payload_bytes = [expected_cmd & 0xFF] + [b & 0xFF for b in expected_data]
    exp_pec = compute_smbus_pec([addr_byte] + payload_bytes)
    exp_wire_data = payload_bytes + [exp_pec]

    data = unwrap_rigol_envelope(decode_payload)
    if "module" in data and "json" in data:
        mod_name, mod_json, _ = extract_module_result(decode_payload)
        report = ComparisonReport(protocol="smbus", mode=f"rigol_module:{mod_name}", passed=False, frame_match=False)
        obs_cmd = parse_int_auto(mod_json["command"]) if "command" in mod_json else None
        obs_payload = [parse_int_auto(x) for x in mod_json.get("payload", [])]
        obs_pec_ok = bool(mod_json.get("pec_valid", False))
        report.expected = {"command": f"0x{expected_cmd:02X}", "payload_with_pec": [f"0x{b:02X}" for b in exp_wire_data[1:]]}
        report.observed = {"command": f"0x{obs_cmd:02X}" if obs_cmd is not None else None, "payload": [f"0x{b:02X}" for b in obs_payload], "pec_valid": obs_pec_ok}
        cmd_ok = obs_cmd == (expected_cmd & 0xFF)
        pay_ok = obs_payload == exp_wire_data[1:]
        report.add_check("command_match", cmd_ok, f"observed={report.observed['command']} vs expected=0x{expected_cmd:02X}")
        report.add_check("payload_and_pec", pay_ok, f"observed={report.observed['payload']} vs expected={report.expected['payload_with_pec']}")
        report.add_check("pec_valid", obs_pec_ok, f"module pec_valid={obs_pec_ok}")
        report.frame_match = cmd_ok and pay_ok and obs_pec_ok
        return report.finalize()

    variant, body, _ = extract_decode_variant(decode_payload)
    if variant != "i2c":
        raise InputError(f"SMBus decode expects I2c variant or smbus ModuleResult, got {variant!r}")

    report = ComparisonReport(protocol="smbus", mode="rigol_decode_i2c", passed=False, frame_match=False)
    transfers = body.get("transfers", [])
    clk_hz = body.get("clock_hz")
    report.expected = {
        "addr_7bit": f"0x{expected_addr_7bit:02X}",
        "direction": "write",
        "data_with_pec": [f"0x{b:02X}" for b in exp_wire_data],
        "pec": f"0x{exp_pec:02X}",
        "pec_residue": "0x00",
    }
    if not transfers:
        report.observed = {"transfers_total": 0}
        report.add_check("transfer_present", False, "0 I2C/SMBus transfers decoded")
        return report.finalize()

    tx = transfers[0]
    obs_addr = int(tx["address"]) & 0x7F
    obs_dir = str(tx.get("direction", "")).lower()
    obs_data = [int(b) & 0xFF for b in tx.get("data", [])]
    obs_complete = bool(tx.get("complete", False))
    obs_addr_acked = bool(tx.get("address_acked", False))
    obs_acks = [bool(a) for a in tx.get("acks", [])]
    obs_addr_byte = (obs_addr << 1) | (1 if obs_dir == "read" else 0)
    residue = compute_smbus_pec([obs_addr_byte] + obs_data) if obs_data else -1

    report.observed = {
        "addr_7bit": f"0x{obs_addr:02X}",
        "direction": obs_dir,
        "data_with_pec": [f"0x{b:02X}" for b in obs_data],
        "pec_residue": f"0x{residue:02X}" if residue >= 0 else None,
        "complete": obs_complete,
        "address_acked": obs_addr_acked,
        "acks": obs_acks,
        "clock_hz": clk_hz,
    }
    addr_ok = obs_addr == (expected_addr_7bit & 0x7F) and obs_dir == "write"
    data_ok = obs_data == exp_wire_data
    pec_ok = residue == 0x00
    report.add_check("address_and_dir", addr_ok, f"observed=0x{obs_addr:02X} {obs_dir} vs expected=0x{expected_addr_7bit:02X} write")
    report.add_check("data_and_pec_bytes", data_ok, f"observed={[f'0x{b:02X}' for b in obs_data]} vs expected={[f'0x{b:02X}' for b in exp_wire_data]}")
    report.add_check("pec_crc8_residue", pec_ok, f"CRC-8 residue=0x{residue:02X} (expected 0x00)")
    report.add_check("stop_condition", obs_complete, f"complete={obs_complete}")
    if require_ack:
        acks_ok = obs_addr_acked and all(obs_acks)
        report.add_check("acks", acks_ok, f"address_acked={obs_addr_acked}, acks={obs_acks}")
    if clk_hz is not None:
        _check_rate_tolerance(report, float(clk_hz), nominal_clock_hz, rate_tol_pct, label="scl_clock")
    report.frame_match = addr_ok and data_ok and pec_ok and obs_complete
    return report.finalize()


def compare_i2c(
    decode_payload: dict[str, Any],
    golden: dict[str, Any] | None = None,
    vector_index: int = 0,
    require_ack: bool = True,
    nominal_clock_hz: float | None = None,
    rate_tol_pct: float = 5.0,
) -> ComparisonReport:
    variant, body, _ = extract_decode_variant(decode_payload)
    if variant != "i2c":
        raise InputError(f"Expected I2c decode variant, got {variant!r}")
    report = ComparisonReport(protocol="i2c", mode="rigol_decode", passed=False, frame_match=False)
    transfers = body.get("transfers", [])
    clk_hz = body.get("clock_hz")
    if golden is None:
        raise InputError("I2C comparison requires --golden tests/golden_vectors/i2c_golden.json")
    vec = _select_golden_vector(golden, "vectors", index=vector_index)
    exp_addr = parse_int_auto(vec["addr_7bit"])
    exp_dir = str(vec["type"]).lower()
    exp_data = [parse_int_auto(x) for x in vec["data_hex"]]
    report.expected = {"addr_7bit": f"0x{exp_addr:02X}", "direction": exp_dir, "data": [f"0x{b:02X}" for b in exp_data]}
    if not transfers:
        report.add_check("transfer_present", False, "0 I2C transfers decoded")
        return report.finalize()
    tx = transfers[0]
    obs_addr = int(tx["address"]) & 0x7F
    obs_dir = str(tx.get("direction", "")).lower()
    obs_data = [int(b) & 0xFF for b in tx.get("data", [])]
    obs_complete = bool(tx.get("complete", False))
    report.observed = {"addr_7bit": f"0x{obs_addr:02X}", "direction": obs_dir, "data": [f"0x{b:02X}" for b in obs_data], "complete": obs_complete}
    addr_ok = obs_addr == exp_addr and obs_dir == exp_dir
    data_ok = obs_data == exp_data
    report.add_check("address_and_dir", addr_ok, f"observed=0x{obs_addr:02X} {obs_dir} vs expected=0x{exp_addr:02X} {exp_dir}")
    report.add_check("data_match", data_ok, f"observed={[f'0x{b:02X}' for b in obs_data]} vs expected={[f'0x{b:02X}' for b in exp_data]}")
    report.add_check("stop_condition", obs_complete, f"complete={obs_complete}")
    if require_ack and int(vec.get("nack_injected_at", -1)) < 0:
        acks_ok = bool(tx.get("address_acked", False)) and all(tx.get("acks", []))
        report.add_check("acks", acks_ok, f"address_acked={tx.get('address_acked')}, acks={tx.get('acks')}")
    if clk_hz is not None:
        _check_rate_tolerance(report, float(clk_hz), nominal_clock_hz, rate_tol_pct, label="scl_clock")
    report.frame_match = addr_ok and data_ok and obs_complete
    return report.finalize()


def compare_spi(
    decode_payload: dict[str, Any],
    golden: dict[str, Any] | None = None,
    expected_mosi: Sequence[int] | None = None,
    expected_miso: Sequence[int] | None = None,
    vector_index: int = 0,
    nominal_clock_hz: float | None = None,
    rate_tol_pct: float = 5.0,
) -> ComparisonReport:
    variant, body, _ = extract_decode_variant(decode_payload)
    if variant != "spi":
        raise InputError(f"Expected Spi decode variant, got {variant!r}")
    report = ComparisonReport(protocol="spi", mode="rigol_decode", passed=False, frame_match=False)
    obs_mosi = [int(w) for w in body.get("mosi", [])]
    obs_miso = [int(w) for w in body.get("miso", [])]
    clk_hz = body.get("clock_hz")

    if expected_mosi is None and golden is not None:
        vec = _select_golden_vector(golden, "vectors", index=vector_index)
        expected_mosi = [parse_int_auto(x) for x in vec["mosi_hex"]]
        if expected_miso is None and obs_miso:
            expected_miso = [parse_int_auto(x) for x in vec["miso_hex"]]

    report.expected = {
        "mosi": [f"0x{b:02X}" for b in (expected_mosi or [])],
        "miso": [f"0x{b:02X}" for b in (expected_miso or [])] if expected_miso is not None else None,
    }
    report.observed = {
        "mosi": [f"0x{b:02X}" for b in obs_mosi],
        "miso": [f"0x{b:02X}" for b in obs_miso],
        "clock_hz": clk_hz,
    }
    mosi_ok = True
    if expected_mosi is not None:
        exp_m = list(expected_mosi)
        mosi_ok = obs_mosi[: len(exp_m)] == exp_m and len(obs_mosi) >= len(exp_m)
        report.add_check("mosi_match", mosi_ok, f"observed={[f'0x{b:02X}' for b in obs_mosi[:len(exp_m)]]} vs expected={[f'0x{b:02X}' for b in exp_m]}")
    miso_ok = True
    if expected_miso is not None:
        exp_mi = list(expected_miso)
        miso_ok = obs_miso[: len(exp_mi)] == exp_mi and len(obs_miso) >= len(exp_mi)
        report.add_check("miso_match", miso_ok, f"observed={[f'0x{b:02X}' for b in obs_miso[:len(exp_mi)]]} vs expected={[f'0x{b:02X}' for b in exp_mi]}")
    if clk_hz is not None:
        _check_rate_tolerance(report, float(clk_hz), nominal_clock_hz, rate_tol_pct, label="sck_clock")
    report.frame_match = mosi_ok and miso_ok
    return report.finalize()


def compare_swd(
    decode_payload: dict[str, Any],
    golden: dict[str, Any] | None = None,
    expected_dpidr: int | None = None,
    expected_ack: str = "ok",
    vector_index: int = 0,
    nominal_clock_hz: float | None = None,
    rate_tol_pct: float = 5.0,
) -> ComparisonReport:
    variant, body, _ = extract_decode_variant(decode_payload)
    if variant != "swd":
        raise InputError(f"Expected Swd decode variant, got {variant!r}")
    report = ComparisonReport(protocol="swd", mode="rigol_decode", passed=False, frame_match=False)
    txns = body.get("transactions", [])
    clk_hz = body.get("clock_hz")
    parity_failures = int(body.get("parity_failures", 0))

    exp_ap = False
    exp_read = True
    exp_addr = 0x0
    if expected_dpidr is None and golden is not None:
        vec = _select_golden_vector(golden, "swd_vectors", index=vector_index)
        expected_dpidr = parse_int_auto(vec["idcode_hex"])
        req = parse_int_auto(vec["request_byte_hex"])
        exp_ap = bool((req >> 1) & 1)
        exp_read = bool((req >> 2) & 1)
        exp_addr = ((req >> 3) & 0x3) << 2

    report.expected = {
        "ap": exp_ap,
        "read": exp_read,
        "addr": f"0x{exp_addr:X}",
        "ack": expected_ack,
        "data": f"0x{expected_dpidr:08X}" if expected_dpidr is not None else None,
    }
    if not txns:
        report.observed = {"transactions_total": 0, "parity_failures": parity_failures}
        report.add_check("transaction_present", False, "0 SWD transactions decoded")
        return report.finalize()

    t0 = txns[0]
    obs_data = t0.get("data")
    obs_ack = str(t0.get("ack", "")).lower()
    req_par = bool(t0.get("request_parity_ok", False))
    dat_par = t0.get("data_parity_ok")
    report.observed = {
        "ap": t0.get("ap"),
        "read": t0.get("read"),
        "addr": f"0x{int(t0.get('addr', 0)):X}",
        "ack": obs_ack,
        "data": f"0x{int(obs_data):08X}" if obs_data is not None else None,
        "request_parity_ok": req_par,
        "data_parity_ok": dat_par,
        "parity_failures": parity_failures,
        "clock_hz": clk_hz,
    }
    hdr_ok = bool(t0.get("ap")) == exp_ap and bool(t0.get("read")) == exp_read and int(t0.get("addr", -1)) == exp_addr
    ack_ok = obs_ack == expected_ack.lower()
    data_ok = expected_dpidr is None or (obs_data is not None and int(obs_data) == expected_dpidr)
    par_ok = req_par and (dat_par is not False) and parity_failures == 0

    report.add_check("request_header", hdr_ok, f"ap={t0.get('ap')} read={t0.get('read')} addr=0x{int(t0.get('addr',0)):X}")
    report.add_check("ack", ack_ok, f"observed={obs_ack!r} vs expected={expected_ack!r}")
    report.add_check("data_match", data_ok, f"observed={report.observed['data']} vs expected={report.expected['data']}")
    report.add_check("parity", par_ok, f"req_ok={req_par}, data_ok={dat_par}, total_failures={parity_failures}")
    if clk_hz is not None:
        _check_rate_tolerance(report, float(clk_hz), nominal_clock_hz, rate_tol_pct, label="swclk")
    report.frame_match = hdr_ok and ack_ok and data_ok and par_ok
    return report.finalize()


def compare_can(
    decode_payload: dict[str, Any],
    golden: dict[str, Any] | None = None,
    vector_index: int = 0,
    test_name: str | None = None,
    nominal_bitrate: float | None = None,
    rate_tol_pct: float = 2.0,
) -> ComparisonReport:
    variant, body, _ = extract_decode_variant(decode_payload)
    if variant != "can":
        raise InputError(f"Expected Can decode variant, got {variant!r}")
    report = ComparisonReport(protocol="can", mode="rigol_decode", passed=False, frame_match=False)
    frames = body.get("frames", [])
    bitrate = float(body.get("bitrate", 0.0)) or None
    crc_failures = int(body.get("crc_failures", 0))
    if golden is None:
        raise InputError("CAN comparison requires --golden tests/golden_vectors/can_golden.json")
    vec = _select_golden_vector(golden, "vectors", index=vector_index, test_name=test_name)
    exp_id = parse_int_auto(vec["can_id"])
    exp_ext = "EXTENDED" in str(vec.get("frame_type", "")).upper()
    exp_rtr = bool(int(vec.get("rtr", 0)))
    exp_dlc = int(vec["dlc"])
    exp_data = [parse_int_auto(x) for x in vec["data_bytes_hex"]]
    exp_crc = parse_int_auto(vec["crc15_hex"])

    report.expected = {
        "id": f"0x{exp_id:X}",
        "extended": exp_ext,
        "rtr": exp_rtr,
        "dlc": exp_dlc,
        "data": [f"0x{b:02X}" for b in exp_data],
        "crc": f"0x{exp_crc:04X}",
    }
    if not frames:
        report.add_check("frame_present", False, "0 CAN frames decoded")
        return report.finalize()
    f0 = frames[0]
    obs_id = int(f0["id"])
    obs_ext = bool(f0.get("extended", False))
    obs_rtr = bool(f0.get("rtr", False))
    obs_dlc = int(f0["dlc"])
    obs_data = [int(b) & 0xFF for b in f0.get("data", [])]
    obs_crc = int(f0["crc"])
    obs_crc_valid = bool(f0.get("crc_valid", False))

    report.observed = {
        "id": f"0x{obs_id:X}",
        "extended": obs_ext,
        "rtr": obs_rtr,
        "dlc": obs_dlc,
        "data": [f"0x{b:02X}" for b in obs_data],
        "crc": f"0x{obs_crc:04X}",
        "crc_valid": obs_crc_valid,
        "bitrate": bitrate,
    }
    id_ok = obs_id == exp_id and obs_ext == exp_ext and obs_rtr == exp_rtr and obs_dlc == exp_dlc
    data_ok = obs_data == exp_data
    crc_ok = obs_crc == exp_crc and obs_crc_valid and crc_failures == 0
    report.add_check("header_match", id_ok, f"id=0x{obs_id:X} ext={obs_ext} rtr={obs_rtr} dlc={obs_dlc}")
    report.add_check("data_match", data_ok, f"observed={[f'0x{b:02X}' for b in obs_data]} vs expected={[f'0x{b:02X}' for b in exp_data]}")
    report.add_check("crc15", crc_ok, f"observed=0x{obs_crc:04X} valid={obs_crc_valid} vs expected=0x{exp_crc:04X}")
    _check_rate_tolerance(report, bitrate, nominal_bitrate, rate_tol_pct, label="bitrate")
    report.frame_match = id_ok and data_ok and crc_ok
    return report.finalize()


def compare_ps2(
    decode_payload: dict[str, Any],
    expected_bytes: Sequence[int],
    nominal_clock_hz: float | None = 12_500.0,
    rate_tol_pct: float = 5.0,
) -> ComparisonReport:
    variant, body, _ = extract_decode_variant(decode_payload)
    if variant != "ps2":
        raise InputError(f"Expected Ps2 decode variant, got {variant!r}")
    report = ComparisonReport(protocol="ps2", mode="rigol_decode", passed=False, frame_match=False)
    frames = body.get("frames", [])
    clk_hz = float(body["clock_hz"]) if body.get("clock_hz") is not None else None
    integrity_failures = int(body.get("integrity_failures", 0))
    exp = [b & 0xFF for b in expected_bytes]
    obs = [int(f["value"]) & 0xFF for f in frames]
    all_par = all(bool(f.get("parity_ok", False)) for f in frames) and len(frames) > 0
    all_frm = all(bool(f.get("framing_ok", False)) for f in frames) and len(frames) > 0
    report.expected = {"bytes": [f"0x{b:02X}" for b in exp], "clock_hz": nominal_clock_hz}
    report.observed = {
        "bytes": [f"0x{b:02X}" for b in obs],
        "clock_hz": clk_hz,
        "integrity_failures": integrity_failures,
        "all_parity_ok": all_par,
        "all_framing_ok": all_frm,
    }
    bytes_ok = obs == exp
    report.add_check("bytes_match", bytes_ok, f"observed={[f'0x{b:02X}' for b in obs]} vs expected={[f'0x{b:02X}' for b in exp]}")
    report.add_check("integrity", all_par and all_frm and integrity_failures == 0, f"parity_ok={all_par}, framing_ok={all_frm}, failures={integrity_failures}")
    if clk_hz is not None and nominal_clock_hz is not None:
        _check_rate_tolerance(report, clk_hz, nominal_clock_hz, rate_tol_pct, label="ps2_clk")
    report.frame_match = bytes_ok and all_par and all_frm and integrity_failures == 0
    return report.finalize()


def compare_intervals(
    decode_payload: dict[str, Any],
    expected_units: Sequence[int],
    unit_ns: float,
    max_err_ns: float,
    protocol_label: str = "intervals",
) -> ComparisonReport:
    """Verify falling-edge interval ratios from a `rigol --json gateway decode ... flux` JSON."""
    variant, body, _ = extract_decode_variant(decode_payload)
    if variant != "flux":
        raise InputError(f"Expected Flux decode variant for interval verification, got {variant!r}")
    ivs = [float(x) for x in body.get("intervals_ns", [])]
    obs_units = [round(x / unit_ns) for x in ivs]
    exp = [int(u) for u in expected_units]
    report = ComparisonReport(protocol=protocol_label, mode="rigol_flux_intervals", passed=False, frame_match=False)
    report.expected = {"unit_ns": unit_ns, "interval_count": len(exp), "units": exp}

    matched_off: int | None = None
    for off in range(max(0, len(obs_units) - len(exp) + 1)):
        if obs_units[off : off + len(exp)] == exp:
            matched_off = off
            break

    if matched_off is None:
        report.observed = {"interval_count": len(obs_units), "units_preview": obs_units[: min(len(obs_units), len(exp) + 5)]}
        report.add_check("interval_sequence_match", False, f"expected {len(exp)}-interval sequence not found in {len(obs_units)} observed intervals")
        return report.finalize()

    errs_ns = [ivs[matched_off + i] - exp[i] * unit_ns for i in range(len(exp))]
    abs_errs = [abs(e) for e in errs_ns]
    worst_ns = max(abs_errs) if abs_errs else 0.0
    worst_idx = abs_errs.index(worst_ns) if abs_errs else 0
    rms_ns = math.sqrt(sum(e * e for e in errs_ns) / len(errs_ns)) if errs_ns else 0.0

    report.timing = TimingMetrics(
        bit_period_s=unit_ns * 1e-9,
        nominal_bit_period_s=unit_ns * 1e-9,
        measured_rate_hz=1e9 / unit_ns,
        nominal_rate_hz=1e9 / unit_ns,
        rate_error_pct=0.0,
        jitter_pp_s=(max(errs_ns) - min(errs_ns)) * 1e-9 if errs_ns else 0.0,
        jitter_rms_s=rms_ns * 1e-9,
        max_edge_error_s=worst_ns * 1e-9,
        rms_edge_error_s=rms_ns * 1e-9,
        worst_edge_index=worst_idx,
        per_edge_errors_s=[e * 1e-9 for e in errs_ns],
    )
    report.observed = {
        "matched_offset": matched_off,
        "interval_count": len(exp),
        "max_error_ns": round(worst_ns, 2),
        "rms_error_ns": round(rms_ns, 2),
    }
    err_ok = worst_ns <= max_err_ns
    report.add_check("interval_sequence_match", True, f"matched {len(exp)}/{len(exp)} intervals at offset {matched_off}")
    report.add_check("timing_tolerance", err_ok, f"max_err={worst_ns:.2f} ns (rms={rms_ns:.2f} ns, tol={max_err_ns:.1f} ns)")
    report.frame_match = err_ok
    return report.finalize()


def compare_pulse(
    edges: Sequence[Edge],
    nominal_width_ns: float,
    width_tol_ns: float = 5.0,
    polarity: int = 1,
) -> ComparisonReport:
    """Verify a single-shot pulse width (e.g. 20 ns hardware fault-injection glitcher)."""
    pulses = [d * 1e9 for _, lvl, d in pulse_durations_s(edges) if lvl == polarity]
    report = ComparisonReport(protocol="pulse", mode="edge_list", passed=False, frame_match=False)
    report.expected = {"nominal_width_ns": nominal_width_ns, "tol_ns": width_tol_ns, "polarity": polarity}
    if not pulses:
        report.observed = {"pulses_found": 0}
        report.add_check("pulse_present", False, f"no polarity={polarity} pulse found in edge list")
        return report.finalize()
    meas_ns = pulses[0]
    err_ns = meas_ns - nominal_width_ns
    ok = abs(err_ns) <= width_tol_ns
    report.timing = TimingMetrics(
        bit_period_s=meas_ns * 1e-9,
        nominal_bit_period_s=nominal_width_ns * 1e-9,
        max_edge_error_s=abs(err_ns) * 1e-9,
    )
    report.observed = {"measured_width_ns": round(meas_ns, 3), "error_ns": round(err_ns, 3), "pulses_found": len(pulses)}
    report.add_check("pulse_present", True, f"found {len(pulses)} pulse(s)")
    report.add_check("pulse_width", ok, f"measured={meas_ns:.2f} ns vs nominal={nominal_width_ns:.2f} ns (err={err_ns:+.2f} ns, tol=±{width_tol_ns:.1f} ns)")
    report.frame_match = ok
    return report.finalize()


# ---------------------------------------------------------------------------
# CLI Entry Point
# ---------------------------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        description="Compare Rigol MHO954 decode JSON or capture edge lists against golden vectors and RTL SCOPE traces."
    )
    p.add_argument(
        "--protocol",
        required=True,
        choices=["smbus", "onewire", "sent", "dmx512", "lin", "uart", "sir", "spi", "swd", "can", "i2c", "ps2", "intervals", "pulse", "edges"],
        help="Protocol or comparison mode",
    )
    p.add_argument("--decode", type=Path, help="Path to `rigol --json gateway decode` (or `run-module`) JSON file")
    p.add_argument("--edges", type=Path, help="Path to capture edge list (JSON, rigol-dsp Edges JSON, CSV, or SCOPE log)")
    p.add_argument("--golden", type=Path, help="Path to tests/golden_vectors/*.json reference file")
    p.add_argument("--scope-ref", type=Path, help="Path to sim/scope/capture.py SCOPE <cycle> <bits> reference log")
    p.add_argument("--clock-hz", type=float, default=50_142_857.142857, help="Core clock Hz for SCOPE cycle-to-seconds conversion (default: 50.142857 MHz Tang Nano rPLL)")
    p.add_argument("--bit-index", type=int, default=-1, help="Bit column index in SCOPE <cycle> <bits> (default: -1, rightmost bit)")
    p.add_argument("--start-marker", type=str, help="Optional start marker line substring for --scope-ref")
    p.add_argument("--stop-marker", type=str, help="Optional stop marker line substring for --scope-ref")
    p.add_argument("--timing-tol-s", type=float, default=500e-9, help="Max per-edge timing error in seconds for --scope-ref (default: 500 ns)")
    p.add_argument("--vector-index", type=int, default=0, help="Golden vector index (default: 0)")
    p.add_argument("--test-name", type=str, help="Golden vector test_name selector")
    p.add_argument("--expected-hex", type=str, help="Expected hex byte sequence (space/comma separated)")
    p.add_argument("--nominal-rate", type=float, help="Expected baud/bit/clock rate in Hz")
    p.add_argument("--rate-tol-pct", type=float, default=2.0, help="Allowed rate deviation in percent (default: 2.0)")
    p.add_argument("--threshold-v", type=float, help="Voltage threshold for raw CSV voltage traces")
    # Protocol-specific options
    p.add_argument("--lin-id", type=lambda x: int(x, 0), default=0x23)
    p.add_argument("--lin-classic", action="store_true", help="Expect LIN classic checksum instead of enhanced")
    p.add_argument("--min-break-bits", type=float, default=12.5)
    p.add_argument("--smbus-addr", type=lambda x: int(x, 0), default=0x5A)
    p.add_argument("--smbus-cmd", type=lambda x: int(x, 0), default=0x21)
    p.add_argument("--require-ack", action="store_true", help="Require slave ACK on SMBus/I2C")
    p.add_argument("--require-presence", action="store_true", help="Require 1-Wire slave presence pulse")
    p.add_argument("--onewire-speed", choices=["standard", "overdrive"], default="standard")
    p.add_argument("--sent-tick-us", type=float, default=3.0)
    p.add_argument("--sent-ch1", type=lambda x: int(x, 0), default=0x123)
    p.add_argument("--sent-ch2", type=lambda x: int(x, 0), default=0x456)
    p.add_argument("--sent-status", type=lambda x: int(x, 0), default=0)
    p.add_argument("--dmx-start-code", type=lambda x: int(x, 0), default=0x00)
    p.add_argument("--dmx-min-break-us", type=float, default=88.0)
    p.add_argument("--dmx-min-mab-us", type=float, default=8.0)
    p.add_argument("--swd-dpidr", type=lambda x: int(x, 0), help="Expected 32-bit SWD DPIDR (e.g. 0x4C013477 for RP2350)")
    p.add_argument("--swd-ack", type=str, default="ok")
    p.add_argument("--expected-intervals", type=str, help="Comma/space-separated expected integer interval units for --protocol intervals")
    p.add_argument("--unit-ns", type=float, help="Unit interval duration in ns for --protocol intervals")
    p.add_argument("--nominal-width-ns", type=float, default=19.943, help="Nominal pulse width in ns for --protocol pulse")
    p.add_argument("--width-tol-ns", type=float, default=5.0, help="Pulse width tolerance in ns for --protocol pulse")
    p.add_argument("--json", action="store_true", help="Emit machine-readable JSON report")
    return p


def run_cli(argv: Sequence[str] | None = None) -> tuple[int, ComparisonReport | None, str]:
    parser = build_parser()
    try:
        args = parser.parse_args(argv)
    except SystemExit as exc:
        code = exc.code if isinstance(exc.code, int) else EXIT_ERROR
        return (EXIT_PASS if code == 0 else EXIT_ERROR), None, ""

    try:
        decode_payload = json.loads(args.decode.read_text(encoding="utf-8")) if args.decode else None
        golden = json.loads(args.golden.read_text(encoding="utf-8")) if args.golden else None
        edges = (
            load_edges_from_path(args.edges, clock_hz=args.clock_hz, bit_index=args.bit_index, threshold_v=args.threshold_v)
            if args.edges
            else None
        )
        exp_bytes = parse_hex_bytes(args.expected_hex) if args.expected_hex is not None else None

        if args.scope_ref is not None:
            if edges is None:
                raise InputError("--scope-ref requires --edges")
            ref_edges = parse_scope_log(
                args.scope_ref.read_text(encoding="utf-8"),
                clock_hz=args.clock_hz,
                bit_index=args.bit_index,
                start_marker=args.start_marker,
                stop_marker=args.stop_marker,
            )
            nom_bit = (1.0 / args.nominal_rate) if args.nominal_rate else None
            report = compare_edge_traces(
                measured_edges=edges,
                ref_edges=ref_edges,
                timing_tol_s=args.timing_tol_s,
                protocol=args.protocol,
                nominal_bit_s=nom_bit,
            )
        elif args.protocol == "uart":
            if decode_payload is None:
                raise InputError("uart requires --decode")
            report = compare_uart(decode_payload, golden=golden, expected_bytes=exp_bytes, vector_index=args.vector_index, nominal_baud=args.nominal_rate, rate_tol_pct=args.rate_tol_pct)
        elif args.protocol == "sir":
            if decode_payload is None:
                raise InputError("sir requires --decode")
            report = compare_sir(decode_payload, golden=golden, expected_bytes=exp_bytes, vector_index=args.vector_index, nominal_baud=args.nominal_rate, rate_tol_pct=args.rate_tol_pct)
        elif args.protocol == "lin":
            report = compare_lin(
                decode_payload=decode_payload,
                edges=edges,
                expected_id=args.lin_id,
                expected_data=exp_bytes if exp_bytes is not None else (0x11, 0x22, 0x33, 0x44),
                enhanced=not args.lin_classic,
                nominal_baud=args.nominal_rate if args.nominal_rate is not None else 19200.0,
                rate_tol_pct=args.rate_tol_pct,
                min_break_bits=args.min_break_bits,
            )
        elif args.protocol == "dmx512":
            report = compare_dmx512(
                edges=edges,
                decode_payload=decode_payload,
                expected_start_code=args.dmx_start_code,
                expected_channels=exp_bytes if exp_bytes is not None else (255, 128, 0, 64, 192, 255, 0, 128),
                nominal_baud=args.nominal_rate if args.nominal_rate is not None else 250_000.0,
                rate_tol_pct=args.rate_tol_pct,
                min_break_us=args.dmx_min_break_us,
                min_mab_us=args.dmx_min_mab_us,
            )
        elif args.protocol == "sent":
            report = compare_sent(
                edges=edges,
                decode_payload=decode_payload,
                expected_status=args.sent_status,
                expected_ch1=args.sent_ch1,
                expected_ch2=args.sent_ch2,
                nominal_tick_us=args.sent_tick_us,
                tick_tol_pct=args.rate_tol_pct if args.rate_tol_pct != 2.0 else 5.0,
            )
        elif args.protocol == "onewire":
            report = compare_onewire(
                decode_payload=decode_payload,
                edges=edges,
                expected_bytes=exp_bytes if exp_bytes is not None else (0x33, 0xCC, 0x44),
                expected_speed=args.onewire_speed,
                require_presence=args.require_presence,
            )
        elif args.protocol == "smbus":
            if decode_payload is None:
                raise InputError("smbus requires --decode")
            report = compare_smbus(
                decode_payload=decode_payload,
                expected_addr_7bit=args.smbus_addr,
                expected_cmd=args.smbus_cmd,
                expected_data=exp_bytes if exp_bytes is not None else (0x5A,),
                require_ack=args.require_ack,
                nominal_clock_hz=args.nominal_rate,
                rate_tol_pct=args.rate_tol_pct if args.rate_tol_pct != 2.0 else 5.0,
            )
        elif args.protocol == "i2c":
            if decode_payload is None:
                raise InputError("i2c requires --decode")
            report = compare_i2c(
                decode_payload,
                golden=golden,
                vector_index=args.vector_index,
                require_ack=args.require_ack,
                nominal_clock_hz=args.nominal_rate,
                rate_tol_pct=args.rate_tol_pct,
            )
        elif args.protocol == "spi":
            if decode_payload is None:
                raise InputError("spi requires --decode")
            report = compare_spi(
                decode_payload,
                golden=golden,
                expected_mosi=exp_bytes,
                vector_index=args.vector_index,
                nominal_clock_hz=args.nominal_rate,
                rate_tol_pct=args.rate_tol_pct,
            )
        elif args.protocol == "swd":
            if decode_payload is None:
                raise InputError("swd requires --decode")
            report = compare_swd(
                decode_payload,
                golden=golden,
                expected_dpidr=args.swd_dpidr,
                expected_ack=args.swd_ack,
                vector_index=args.vector_index,
                nominal_clock_hz=args.nominal_rate,
                rate_tol_pct=args.rate_tol_pct,
            )
        elif args.protocol == "can":
            if decode_payload is None:
                raise InputError("can requires --decode")
            report = compare_can(
                decode_payload,
                golden=golden,
                vector_index=args.vector_index,
                test_name=args.test_name,
                nominal_bitrate=args.nominal_rate,
                rate_tol_pct=args.rate_tol_pct,
            )
        elif args.protocol == "ps2":
            if decode_payload is None:
                raise InputError("ps2 requires --decode")
            if exp_bytes is None:
                raise InputError("ps2 requires --expected-hex")
            report = compare_ps2(
                decode_payload,
                expected_bytes=exp_bytes,
                nominal_clock_hz=args.nominal_rate,
                rate_tol_pct=args.rate_tol_pct if args.rate_tol_pct != 2.0 else 5.0,
            )
        elif args.protocol == "intervals":
            if decode_payload is None or not args.expected_intervals or not args.unit_ns:
                raise InputError("intervals requires --decode, --expected-intervals, and --unit-ns")
            units = [int(tok) for tok in args.expected_intervals.replace(",", " ").split() if tok.strip()]
            report = compare_intervals(
                decode_payload,
                expected_units=units,
                unit_ns=args.unit_ns,
                max_err_ns=args.timing_tol_s * 1e9,
                protocol_label=args.test_name or "intervals",
            )
        elif args.protocol == "pulse":
            if edges is None:
                raise InputError("pulse requires --edges")
            report = compare_pulse(
                edges,
                nominal_width_ns=args.nominal_width_ns,
                width_tol_ns=args.width_tol_ns,
            )
        else:
            raise InputError("--protocol edges requires --scope-ref and --edges")

        output = json.dumps(report.to_dict(), indent=2) if args.json else report.format_text()
        return (EXIT_PASS if report.passed else EXIT_FAIL), report, output
    except (InputError, FileNotFoundError, json.JSONDecodeError, ValueError) as exc:
        err_out = json.dumps({"verdict": "ERROR", "error": str(exc)}, indent=2) if args.json else f"[ERROR] {exc}"
        return EXIT_ERROR, None, err_out


def main(argv: Sequence[str] | None = None) -> int:
    code, _, output = run_cli(argv)
    if output:
        stream = sys.stderr if code == EXIT_ERROR else sys.stdout
        print(output, file=stream)
    return code


if __name__ == "__main__":
    raise SystemExit(main())
