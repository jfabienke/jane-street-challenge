#!/usr/bin/env python3
"""Offline unit tests for sim/scope/compare.py using golden vectors and synthetic captures."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import compare as cmp

REPO_ROOT = Path(__file__).resolve().parents[2]
GOLDEN_DIR = REPO_ROOT / "tests" / "golden_vectors"


def wrap_rigol_decode(variant: str, body: dict, capture_id: str = "cap-1") -> dict:
    """Build exact `rigol --json gateway decode` Success<DecodeResult> JSON."""
    return {
        "v": 1,
        "data": {
            "capture": capture_id,
            "decoded": True,
            "declined": "",
            "traces": [
                {
                    "channel": 1,
                    "role": "rx",
                    "digital": True,
                    "amplitude_v": 3.30,
                    "threshold_v": 1.65,
                    "transitions": 120,
                    "bimodal": True,
                }
            ],
            "result": {variant: body},
            "decode_ms": 12.3,
            "t": None,
        },
    }


def build_async_byte_edges(
    byte_val: int,
    start_s: float,
    bit_s: float,
    stop_bits: int = 1,
) -> list[cmp.Edge]:
    """Generate transitions for an LSB-first asynchronous byte (start=0, 8 data, stop=1)."""
    bits = [0] + [(byte_val >> i) & 1 for i in range(8)] + [1] * stop_bits
    edges: list[cmp.Edge] = []
    prev = 1
    for i, b in enumerate(bits):
        if b != prev:
            edges.append(cmp.Edge(time_s=start_s + i * bit_s, level=b))
            prev = b
    return edges


def build_sent_edges(
    status: int,
    ch1: int,
    ch2: int,
    tick_s: float = 3.0e-6,
    pulse_shifts_s: dict[int, float] | None = None,
    corrupt_crc: bool = False,
) -> tuple[list[cmp.Edge], list[float]]:
    """Build synthetic SAE J2716 SENT edges and falling-edge intervals (ns)."""
    nibbles = [
        (ch1 >> 8) & 0xF,
        (ch1 >> 4) & 0xF,
        (ch1 >> 0) & 0xF,
        (ch2 >> 8) & 0xF,
        (ch2 >> 4) & 0xF,
        (ch2 >> 0) & 0xF,
    ]
    crc = cmp.compute_sent_crc4(nibbles)
    if corrupt_crc:
        crc ^= 0x1
    pulses_ticks = [56, 12 + (status & 0xF)] + [12 + n for n in nibbles] + [12 + crc, 5]
    shifts = pulse_shifts_s or {}
    t = 10.0 * tick_s
    edges = [cmp.Edge(time_s=0.0, level=1)]
    falling_times: list[float] = []
    for idx, p_ticks in enumerate(pulses_ticks):
        falling_times.append(t)
        edges.append(cmp.Edge(time_s=t, level=0))
        edges.append(cmp.Edge(time_s=t + 5.0 * tick_s, level=1))
        t += p_ticks * tick_s + shifts.get(idx, 0.0)
    intervals_ns = [(b - a) * 1e9 for a, b in zip(falling_times, falling_times[1:])]
    return edges, intervals_ns


def build_dmx_edges(
    start_code: int,
    channels: list[int],
    baud: float = 250_000.0,
    break_bits: float = 22.0,
    mab_bits: float = 2.0,
) -> list[cmp.Edge]:
    """Build synthetic ANSI E1.11 DMX512 edge list (Break + MAB + 8N2 slots)."""
    bit_s = 1.0 / baud
    t = 20.0 * bit_s
    edges = [cmp.Edge(time_s=0.0, level=1)]
    # Break (low)
    edges.append(cmp.Edge(time_s=t, level=0))
    t += break_bits * bit_s
    # MAB (high)
    edges.append(cmp.Edge(time_s=t, level=1))
    t += mab_bits * bit_s
    for slot in [start_code] + channels:
        edges.extend(build_async_byte_edges(slot, start_s=t, bit_s=bit_s, stop_bits=2))
        t += 11.0 * bit_s
    return edges


class GoldenVectorComparisonTests(unittest.TestCase):
    """Verify bit-exact matching against real tests/golden_vectors/*.json files."""

    def test_uart_golden_pass_and_bitflip_fail(self) -> None:
        golden = json.loads((GOLDEN_DIR / "uart_golden.json").read_text(encoding="utf-8"))
        vec = golden["vectors"][0]
        val = int(vec["byte_val"])

        ok_decode = wrap_rigol_decode(
            "Uart",
            {
                "baud": 115200.0,
                "frames_total": 1,
                "framing_errors": 0,
                "parity_errors": 0,
                "frames": [
                    {"time_s": 0.001, "value": val, "framing_error": False, "parity_error": False}
                ],
                "bytes_preview": vec["char"],
                "preview_truncated": False,
                "messages": [],
                "messages_total": 1,
            },
        )
        rep = cmp.compare_uart(ok_decode, golden=golden, vector_index=0, nominal_baud=115200.0)
        self.assertTrue(rep.passed, rep.format_text())
        self.assertTrue(rep.frame_match)

        # Flip 1 bit -> MUST FAIL
        bad_decode = json.loads(json.dumps(ok_decode))
        bad_decode["data"]["result"]["Uart"]["frames"][0]["value"] = val ^ 0x04
        rep_bad = cmp.compare_uart(bad_decode, golden=golden, vector_index=0, nominal_baud=115200.0)
        self.assertFalse(rep_bad.passed)
        self.assertFalse(rep_bad.frame_match)

    def test_can_golden_pass_and_crc_flip_fail(self) -> None:
        golden = json.loads((GOLDEN_DIR / "can_golden.json").read_text(encoding="utf-8"))
        vec = golden["vectors"][0]
        ok_decode = wrap_rigol_decode(
            "Can",
            {
                "bitrate": 500_000.0,
                "frames_total": 1,
                "crc_failures": 0,
                "frames": [
                    {
                        "time_s": 0.0002,
                        "id": int(vec["can_id"], 16),
                        "extended": False,
                        "rtr": bool(vec["rtr"]),
                        "dlc": int(vec["dlc"]),
                        "data": [int(x, 16) for x in vec["data_bytes_hex"]],
                        "crc": int(vec["crc15_hex"], 16),
                        "crc_valid": True,
                        "acked": True,
                        "stuff_bits_removed": int(vec["stuff_count"]),
                    }
                ],
            },
        )
        rep = cmp.compare_can(ok_decode, golden=golden, vector_index=0, nominal_bitrate=500_000.0)
        self.assertTrue(rep.passed, rep.format_text())

        # Flip 1 payload bit -> MUST FAIL
        bad = json.loads(json.dumps(ok_decode))
        bad["data"]["result"]["Can"]["frames"][0]["data"][0] ^= 0x01
        self.assertFalse(cmp.compare_can(bad, golden=golden, vector_index=0).passed)

    def test_spi_and_i2c_and_swd_golden_pass_and_fail(self) -> None:
        spi_golden = json.loads((GOLDEN_DIR / "spi_golden.json").read_text(encoding="utf-8"))
        svec = spi_golden["vectors"][0]
        spi_ok = wrap_rigol_decode(
            "Spi",
            {
                "words_total": len(svec["mosi_hex"]),
                "mosi": [int(x, 16) for x in svec["mosi_hex"]],
                "miso": [int(x, 16) for x in svec["miso_hex"]],
                "clock_hz": 500_000.0,
                "transactions": 1,
            },
        )
        self.assertTrue(cmp.compare_spi(spi_ok, golden=spi_golden, nominal_clock_hz=500_000.0).passed)
        spi_bad = json.loads(json.dumps(spi_ok))
        spi_bad["data"]["result"]["Spi"]["mosi"][1] ^= 0x80
        self.assertFalse(cmp.compare_spi(spi_bad, golden=spi_golden).passed)

        i2c_golden = json.loads((GOLDEN_DIR / "i2c_golden.json").read_text(encoding="utf-8"))
        ivec = i2c_golden["vectors"][0]
        i2c_ok = wrap_rigol_decode(
            "I2c",
            {
                "transfers_total": 1,
                "clock_hz": 100_000.0,
                "transfers": [
                    {
                        "time_s": 0.0001,
                        "address": int(ivec["addr_7bit"], 16),
                        "direction": "write",
                        "address_acked": True,
                        "data": [int(x, 16) for x in ivec["data_hex"]],
                        "acks": [True] * len(ivec["data_hex"]),
                        "complete": True,
                    }
                ],
            },
        )
        self.assertTrue(cmp.compare_i2c(i2c_ok, golden=i2c_golden, nominal_clock_hz=100_000.0).passed)
        i2c_bad = json.loads(json.dumps(i2c_ok))
        i2c_bad["data"]["result"]["I2c"]["transfers"][0]["data"][2] ^= 0x01
        self.assertFalse(cmp.compare_i2c(i2c_bad, golden=i2c_golden).passed)

        swd_golden = json.loads((GOLDEN_DIR / "swd_jtag_golden.json").read_text(encoding="utf-8"))
        wvec = swd_golden["swd_vectors"][0]
        swd_ok = wrap_rigol_decode(
            "Swd",
            {
                "transactions_total": 1,
                "clock_hz": 1_002_857.0,
                "line_resets": 1,
                "jtag_to_swd_sequence": True,
                "parity_failures": 0,
                "transactions": [
                    {
                        "time_s": 0.0001,
                        "ap": False,
                        "read": True,
                        "addr": 0,
                        "register": "DPIDR",
                        "ack": "ok",
                        "data": int(wvec["idcode_hex"], 16),
                        "request_parity_ok": True,
                        "data_parity_ok": True,
                    }
                ],
            },
        )
        self.assertTrue(cmp.compare_swd(swd_ok, golden=swd_golden, nominal_clock_hz=1_002_857.0).passed)
        swd_bad = json.loads(json.dumps(swd_ok))
        swd_bad["data"]["result"]["Swd"]["transactions"][0]["data"] ^= 0x00010000
        self.assertFalse(cmp.compare_swd(swd_bad, golden=swd_golden).passed)


class PriorityFiveProtocolsTests(unittest.TestCase):
    """Cover SMBus, 1-Wire, SENT, DMX512, LIN (README rows 5-9) plus IrDA SIR."""

    def test_smbus_i2c_decode_and_pec_mutation(self) -> None:
        pec = cmp.compute_smbus_pec([0xB4, 0x21, 0x5A])
        self.assertEqual(pec, 0x7B)
        ok_decode = wrap_rigol_decode(
            "I2c",
            {
                "transfers_total": 1,
                "clock_hz": 100_000.0,
                "transfers": [
                    {
                        "time_s": 0.0001,
                        "address": 0x5A,
                        "direction": "write",
                        "address_acked": False,
                        "data": [0x21, 0x5A, pec],
                        "acks": [False, False, False],
                        "complete": True,
                    }
                ],
            },
        )
        rep = cmp.compare_smbus(ok_decode, expected_addr_7bit=0x5A, expected_cmd=0x21, expected_data=[0x5A], require_ack=False, nominal_clock_hz=100_000.0)
        self.assertTrue(rep.passed, rep.format_text())

        # Flip 1 bit in PEC -> MUST FAIL
        bad = json.loads(json.dumps(ok_decode))
        bad["data"]["result"]["I2c"]["transfers"][0]["data"][2] ^= 0x01
        rep_bad = cmp.compare_smbus(bad, expected_addr_7bit=0x5A, expected_cmd=0x21, expected_data=[0x5A])
        self.assertFalse(rep_bad.passed)

    def test_smbus_wasm_module_result(self) -> None:
        mod_ok = {
            "v": 1,
            "data": {
                "module": "smbus",
                "capture": "cap-2",
                "ok": True,
                "json": json.dumps({"bytes": 3, "command": "0x21", "protocol": "write_word", "payload": [0x5A, 0x7B], "pec_valid": True}),
                "error": "",
                "input_bytes": 3,
                "fuel_used": 1000,
                "wasm_ms": 0.2,
                "total_ms": 1.1,
                "traces": [],
            },
        }
        self.assertTrue(cmp.compare_smbus(mod_ok).passed)

    def test_onewire_decode_and_edge_list(self) -> None:
        ok_decode = wrap_rigol_decode(
            "Onewire",
            {
                "speed": "standard",
                "resets": 1,
                "presence_detected": False,
                "bits_total": 24,
                "bytes_total": 3,
                "rom_command": "READ_ROM",
                "bytes": [
                    {"time_s": 0.00060, "value": 0x33},
                    {"time_s": 0.00110, "value": 0xCC},
                    {"time_s": 0.00160, "value": 0x44},
                ],
            },
        )
        self.assertTrue(cmp.compare_onewire(decode_payload=ok_decode, expected_bytes=[0x33, 0xCC, 0x44]).passed)
        bad = json.loads(json.dumps(ok_decode))
        bad["data"]["result"]["Onewire"]["bytes"][1]["value"] = 0xCD
        self.assertFalse(cmp.compare_onewire(decode_payload=bad, expected_bytes=[0x33, 0xCC, 0x44]).passed)

        # Edge-list 1-Wire (480 us reset + 60 us slots: 10 us low for '1', 50 us low for '0')
        edges = [cmp.Edge(0.0, 1)]
        t = 100e-6
        edges.extend([cmp.Edge(t, 0), cmp.Edge(t + 480e-6, 1)])
        t += 600e-6
        for byte in (0x33, 0xCC, 0x44):
            for b in range(8):
                low_w = 10e-6 if ((byte >> b) & 1) else 50e-6
                edges.extend([cmp.Edge(t, 0), cmp.Edge(t + low_w, 1)])
                t += 60e-6
        self.assertTrue(cmp.compare_onewire(edges=edges, expected_bytes=[0x33, 0xCC, 0x44]).passed)

    def test_sent_edge_list_and_flux_pass_and_perturb_fail(self) -> None:
        edges, intervals_ns = build_sent_edges(status=0, ch1=0x123, ch2=0x456, tick_s=3.0e-6)
        rep_edges = cmp.compare_sent(edges=edges, expected_status=0, expected_ch1=0x123, expected_ch2=0x456, nominal_tick_us=3.0)
        self.assertTrue(rep_edges.passed, rep_edges.format_text())
        self.assertTrue(rep_edges.frame_match)

        # Flux JSON input (directly from `rigol --json gateway decode ... flux`)
        flux_json = wrap_rigol_decode(
            "Flux",
            {
                "pulses": len(intervals_ns) + 1,
                "intervals_ns": intervals_ns,
                "cell_ns": 3000.0,
                "encoding": "unknown",
                "density": "",
                "data_rate_bps": None,
                "peaks": [],
                "off_grid": 0,
                "cells": 0,
                "syncs": [],
                "data": [],
                "bytes_total": 0,
                "undecodable": 0,
                "revolutions": [],
            },
        )
        rep_flux = cmp.compare_sent(decode_payload=flux_json, expected_status=0, expected_ch1=0x123, expected_ch2=0x456, nominal_tick_us=3.0)
        self.assertTrue(rep_flux.passed, rep_flux.format_text())

        # Native `rigol --json gateway decode ... sent` JSON input
        sent_json = wrap_rigol_decode(
            "Sent",
            {
                "tick_us": 3.000,
                "frames_total": 1,
                "crc_failures": 0,
                "frames": [
                    {
                        "time_s": 0.0001,
                        "tick_us": 3.000,
                        "sync_us": 168.001,
                        "status": 0,
                        "data": [1, 2, 3, 4, 5, 6],
                        "crc": 8,
                        "crc_valid": True,
                        "crc_kind": "legacy",
                        "max_nibble_error_ticks": 0.003,
                    }
                ],
            },
        )
        rep_native = cmp.compare_sent(decode_payload=sent_json, expected_status=0, expected_ch1=0x123, expected_ch2=0x456, nominal_tick_us=3.0)
        self.assertTrue(rep_native.passed, rep_native.format_text())
        bad_sent_json = json.loads(json.dumps(sent_json))
        bad_sent_json["data"]["result"]["Sent"]["frames"][0]["crc"] = 9
        bad_sent_json["data"]["result"]["Sent"]["frames"][0]["crc_valid"] = False
        self.assertFalse(cmp.compare_sent(decode_payload=bad_sent_json, nominal_tick_us=3.0).passed)

        # Perturb CRC -> MUST FAIL
        bad_edges, _ = build_sent_edges(status=0, ch1=0x123, ch2=0x456, tick_s=3.0e-6, corrupt_crc=True)
        self.assertFalse(cmp.compare_sent(edges=bad_edges, nominal_tick_us=3.0).passed)

        # Shift pulse 3 by +1.5 us (0.5 tick > 0.45 tick tol) -> MUST FAIL
        shifted_edges, _ = build_sent_edges(status=0, ch1=0x123, ch2=0x456, tick_s=3.0e-6, pulse_shifts_s={3: 1.5e-6})
        self.assertFalse(cmp.compare_sent(edges=shifted_edges, nominal_tick_us=3.0).passed)

    def test_dmx512_edge_list_and_uart_fallback(self) -> None:
        chans = [255, 128, 0, 64, 192, 255, 0, 128]
        edges = build_dmx_edges(0x00, chans, baud=250_000.0, break_bits=22.0, mab_bits=2.0)
        rep = cmp.compare_dmx512(edges=edges, expected_start_code=0x00, expected_channels=chans, nominal_baud=250_000.0)
        self.assertTrue(rep.passed, rep.format_text())

        # Short break (10 bits = 40 us < 88 us) -> MUST FAIL
        short_brk = build_dmx_edges(0x00, chans, baud=250_000.0, break_bits=10.0, mab_bits=2.0)
        self.assertFalse(cmp.compare_dmx512(edges=short_brk, expected_channels=chans, nominal_baud=250_000.0).passed)

        # Flip 1 channel byte -> MUST FAIL
        bad_chans = list(chans)
        bad_chans[3] ^= 0x02
        bad_edges = build_dmx_edges(0x00, bad_chans, baud=250_000.0)
        self.assertFalse(cmp.compare_dmx512(edges=bad_edges, expected_channels=chans, nominal_baud=250_000.0).passed)

        # UART fallback JSON from `rigol --json gateway decode ... uart --baud 250000`
        uart_dmx = wrap_rigol_decode(
            "Uart",
            {
                "baud": 250_000.0,
                "frames_total": 10,
                "framing_errors": 1,
                "parity_errors": 0,
                "frames": [{"time_s": 0.0, "value": 0, "framing_error": True, "parity_error": False}]
                + [
                    {"time_s": 0.0001 + i * 44e-6, "value": b, "framing_error": False, "parity_error": False}
                    for i, b in enumerate([0x00] + chans)
                ],
                "bytes_preview": "",
                "preview_truncated": False,
                "messages": [],
                "messages_total": 1,
            },
        )
        self.assertTrue(cmp.compare_dmx512(decode_payload=uart_dmx, expected_channels=chans, nominal_baud=250_000.0).passed)

        # Native `rigol --json gateway decode ... dmx512` JSON input
        native_dmx = wrap_rigol_decode(
            "Dmx512",
            {
                "baud": 250_000.0,
                "frames_total": 1,
                "breaks_seen": 1,
                "framing_errors": 0,
                "frames": [
                    {
                        "time_s": 0.0001,
                        "break_us": 88.1,
                        "mab_us": 8.01,
                        "break_ok": True,
                        "mab_ok": True,
                        "start_code": 0,
                        "slots_total": len(chans),
                        "slots": chans,
                        "framing_errors": 0,
                    }
                ],
            },
        )
        self.assertTrue(cmp.compare_dmx512(decode_payload=native_dmx, expected_channels=chans, nominal_baud=250_000.0).passed)
        bad_native_dmx = json.loads(json.dumps(native_dmx))
        bad_native_dmx["data"]["result"]["Dmx512"]["frames"][0]["break_us"] = 50.0
        self.assertFalse(cmp.compare_dmx512(decode_payload=bad_native_dmx, expected_channels=chans, nominal_baud=250_000.0).passed)

    def test_lin_decode_and_edge_list_pass_and_fail(self) -> None:
        fid = 0x23
        pid = cmp.compute_lin_pid(fid)
        data = [0x11, 0x22, 0x33, 0x44]
        cksum = cmp.compute_lin_checksum(pid, data, enhanced=True)

        ok_decode = wrap_rigol_decode(
            "Lin",
            {
                "bitrate": 19200.0,
                "frames_total": 1,
                "integrity_failures": 0,
                "breaks_seen": 1,
                "frames": [
                    {
                        "time_s": 0.001,
                        "pid": pid,
                        "id": fid,
                        "parity_ok": True,
                        "data": data,
                        "checksum": cksum,
                        "checksum_kind": "enhanced",
                        "sync_ok": True,
                        "break_bits": 13.0,
                    }
                ],
            },
        )
        self.assertTrue(cmp.compare_lin(decode_payload=ok_decode, expected_id=fid, expected_data=data).passed)

        # Bad checksum -> MUST FAIL
        bad_decode = json.loads(json.dumps(ok_decode))
        bad_decode["data"]["result"]["Lin"]["frames"][0]["checksum"] ^= 0x01
        bad_decode["data"]["result"]["Lin"]["frames"][0]["checksum_kind"] = "neither"
        bad_decode["data"]["result"]["Lin"]["integrity_failures"] = 1
        self.assertFalse(cmp.compare_lin(decode_payload=bad_decode, expected_id=fid, expected_data=data).passed)

        # Edge-list LIN frame
        bit_s = 1.0 / 19200.0
        t = 5.0 * bit_s
        edges = [cmp.Edge(0.0, 1), cmp.Edge(t, 0), cmp.Edge(t + 13.0 * bit_s, 1)]
        t += 14.0 * bit_s
        for b in [0x55, pid] + data + [cksum]:
            edges.extend(build_async_byte_edges(b, start_s=t, bit_s=bit_s, stop_bits=1))
            t += 10.5 * bit_s
        self.assertTrue(cmp.compare_lin(edges=edges, expected_id=fid, expected_data=data, nominal_baud=19200.0).passed)

    def test_sir_decode_pass_and_ratio_fail(self) -> None:
        ok_sir = wrap_rigol_decode(
            "Sir",
            {
                "baud": 115200.0,
                "pulses": 16,
                "pulse_width_us": 1.628,
                "pulse_width_stddev_us": 0.02,
                "pulse_ratio": 1.00,
                "looks_like_sir": True,
                "gap_clusters": [],
                "bits": 30,
                "frames_total": 3,
                "integrity_failures": 0,
                "frames": [
                    {"time_s": 0.001, "value": 0x41, "framing_ok": True, "parity_ok": True},
                    {"time_s": 0.002, "value": 0x00, "framing_ok": True, "parity_ok": True},
                    {"time_s": 0.003, "value": 0xA5, "framing_ok": True, "parity_ok": True},
                ],
            },
        )
        self.assertTrue(cmp.compare_sir(ok_sir, expected_bytes=[0x41, 0x00, 0xA5], nominal_baud=115200.0).passed)

        bad_sir = json.loads(json.dumps(ok_sir))
        bad_sir["data"]["result"]["Sir"]["pulse_ratio"] = 0.45
        self.assertFalse(cmp.compare_sir(bad_sir, expected_bytes=[0x41, 0x00, 0xA5], nominal_baud=115200.0).passed)


class ScopeTraceComparisonTests(unittest.TestCase):
    """Compare capture edge lists against sim/scope/capture.py `SCOPE <cycle> <bits>` traces."""

    def test_scope_log_conversion_pass_and_edge_shift_fail(self) -> None:
        clk_hz = 50_142_857.142857
        # Synthetic UART 0x41 ('A' = 0b01000001) at 16 cycles/bit in SCOPE format (bit0 = TX)
        scope_log = "\n".join(
            [
                "SCOPE 10 01",
                "[Test 3] UART TX",
                "SCOPE 100 10",  # Start bit (0)
                "SCOPE 116 11",  # D0 = 1
                "SCOPE 132 10",  # D1..D5 = 0 (5 bits = 80 cycles)
                "SCOPE 212 11",  # D6 = 1
                "SCOPE 228 10",  # D7 = 0
                "SCOPE 244 11",  # Stop = 1
                "[PASS] Test 3",
            ]
        )
        ref_edges = cmp.parse_scope_log(
            scope_log,
            clock_hz=clk_hz,
            bit_index=1,
            start_marker="[Test 3]",
            stop_marker="[PASS] Test 3",
        )
        # Drop lead-in steady-state entry and add a tiny 5 ns offset + 2 ns jitter (within 20 ns tol)
        clean_measured = [
            cmp.Edge(time_s=e.time_s + 1.0e-3 + (2e-9 if i % 2 else -1e-9), level=e.level)
            for i, e in enumerate(ref_edges[1:])
        ]
        rep_ok = cmp.compare_edge_traces(clean_measured, ref_edges, timing_tol_s=20e-9, protocol="uart")
        self.assertTrue(rep_ok.passed, rep_ok.format_text())
        self.assertTrue(rep_ok.frame_match)
        self.assertIsNotNone(rep_ok.timing.bit_period_s)
        self.assertIsNotNone(rep_ok.timing.jitter_pp_s)
        self.assertLessEqual(rep_ok.timing.max_edge_error_s, 20e-9)

        # Shift edge #3 by +80 ns (> 20 ns tolerance) -> MUST FAIL and pinpoint edge #3
        shifted = list(clean_measured)
        shifted[3] = cmp.Edge(time_s=shifted[3].time_s + 80e-9, level=shifted[3].level)
        rep_fail = cmp.compare_edge_traces(shifted, ref_edges, timing_tol_s=20e-9, protocol="uart")
        self.assertFalse(rep_fail.passed)
        self.assertEqual(rep_fail.timing.worst_edge_index, 3)
        self.assertGreater(rep_fail.timing.max_edge_error_s, 70e-9)

    def test_rigol_dsp_edges_json_and_csv_parsers(self) -> None:
        dsp_edges = {
            "dt": 1e-9,
            "x_origin": 0.0,
            "rising": [200, 600],
            "falling": [100, 400],
        }
        parsed = cmp.parse_edge_list_json(dsp_edges)
        self.assertEqual([(round(e.time_s * 1e9), e.level) for e in parsed], [(100, 0), (200, 1), (400, 0), (600, 1)])

        csv_text = "time_ns,volts\n0,3.3\n100,0.1\n200,3.2\n400,0.0\n600,3.3\n"
        parsed_csv = cmp.parse_edge_list_csv(csv_text, threshold_v=1.65)
        self.assertEqual([(round(e.time_s * 1e9), e.level) for e in parsed_csv], [(0, 1), (100, 0), (200, 1), (400, 0), (600, 1)])

        # Scope waveform CSV header (time_s,ch1_v) + pulse width comparator
        pulse_csv = "time_s,ch1_v\n0.0,0.05\n1.0e-8,3.28\n3.0e-8,0.04\n"
        pulse_edges = cmp.parse_edge_list_csv(pulse_csv, threshold_v=1.65)
        self.assertTrue(cmp.compare_pulse(pulse_edges, nominal_width_ns=19.943, width_tol_ns=3.0).passed)
        self.assertFalse(cmp.compare_pulse(pulse_edges, nominal_width_ns=30.0, width_tol_ns=3.0).passed)

    def test_ps2_and_intervals_comparators(self) -> None:
        ps2_ok = wrap_rigol_decode(
            "Ps2",
            {
                "clock_hz": 12_535.1,
                "integrity_failures": 0,
                "frames": [
                    {"value": 0x1C, "parity_ok": True, "framing_ok": True},
                    {"value": 0xF0, "parity_ok": True, "framing_ok": True},
                    {"value": 0x1C, "parity_ok": True, "framing_ok": True},
                ],
            },
        )
        self.assertTrue(cmp.compare_ps2(ps2_ok, expected_bytes=[0x1C, 0xF0, 0x1C], nominal_clock_hz=12_535.7).passed)
        self.assertFalse(cmp.compare_ps2(ps2_ok, expected_bytes=[0x1C, 0xF0, 0x1D], nominal_clock_hz=12_535.7).passed)

        flux_ok = wrap_rigol_decode(
            "Flux",
            {"pulses": 5, "intervals_ns": [100.0, 199.5, 99.8, 139.6, 159.5]},
        )
        self.assertTrue(cmp.compare_intervals(flux_ok, expected_units=[10, 5, 7, 8], unit_ns=19.943, max_err_ns=5.0, protocol_label="eth_10baset").passed)
        self.assertFalse(cmp.compare_intervals(flux_ok, expected_units=[10, 5, 6, 8], unit_ns=19.943, max_err_ns=5.0).passed)


class CliExitCodeTests(unittest.TestCase):
    """End-to-end CLI exit code and JSON output contract checks."""

    def test_cli_pass_fail_error_exit_codes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tdir = Path(tmp)
            # 1. Passing LIN decode JSON -> exit 0
            pid = cmp.compute_lin_pid(0x23)
            cksum = cmp.compute_lin_checksum(pid, [0x11, 0x22, 0x33, 0x44], enhanced=True)
            lin_ok = tdir / "lin_ok.json"
            lin_ok.write_text(
                json.dumps(
                    wrap_rigol_decode(
                        "Lin",
                        {
                            "bitrate": 19200.0,
                            "frames_total": 1,
                            "integrity_failures": 0,
                            "breaks_seen": 1,
                            "frames": [
                                {
                                    "time_s": 0.001,
                                    "pid": pid,
                                    "id": 0x23,
                                    "parity_ok": True,
                                    "data": [0x11, 0x22, 0x33, 0x44],
                                    "checksum": cksum,
                                    "checksum_kind": "enhanced",
                                    "sync_ok": True,
                                    "break_bits": 13.0,
                                }
                            ],
                        },
                    )
                ),
                encoding="utf-8",
            )
            code, _, out = cmp.run_cli(["--protocol", "lin", "--decode", str(lin_ok), "--json"])
            self.assertEqual(code, cmp.EXIT_PASS, out)
            parsed = json.loads(out)
            self.assertEqual(parsed["verdict"], "PASS")
            self.assertTrue(parsed["frame_match"])

            # 2. Failing LIN decode (wrong expected data) -> exit 1
            code_fail, _, out_fail = cmp.run_cli(
                ["--protocol", "lin", "--decode", str(lin_ok), "--expected-hex", "11 22 33 45", "--json"]
            )
            self.assertEqual(code_fail, cmp.EXIT_FAIL, out_fail)
            self.assertEqual(json.loads(out_fail)["verdict"], "FAIL")

            # 3. Declined decode -> exit 2
            declined = tdir / "declined.json"
            declined.write_text(
                json.dumps({"v": 1, "data": {"capture": "cap-9", "decoded": False, "declined": "not a digital line", "traces": [], "result": None}}),
                encoding="utf-8",
            )
            code_err, _, out_err = cmp.run_cli(["--protocol", "lin", "--decode", str(declined), "--json"])
            self.assertEqual(code_err, cmp.EXIT_ERROR, out_err)
            self.assertEqual(json.loads(out_err)["verdict"], "ERROR")


if __name__ == "__main__":
    unittest.main(verbosity=2)
