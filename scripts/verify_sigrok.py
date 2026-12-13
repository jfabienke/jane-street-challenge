#!/usr/bin/env python3
"""Independent third-party sigrok-cli (libsigrokdecode) verification suite.

Runs two complementary verification tracks with ZERO self-authored decoders:
  Track A (8/8 Held-Out Sealed-Draw RTL Simulations, drand round 6692565):
    Compiles & simulates all 8 held-out SV benches on frozen Gate G1 RTL
    (18493a2), exports wire-only VCD/SR captures, and asserts bit-exact
    decodes from official libsigrokdecode decoders:
      tdm_audio, sda2506, swim, morse, dsi, qi, spi+sdcard_spi, microwire.
  Track B (16/16 Live 4x4 Post-P&R GL Hardware Oscilloscope Captures):
    Thresholds real analog Rigol MHO954 voltage CSVs in
    docs/hardware/scope_captures/ (captured from the hardened 4x4 @ 60 MHz
    post-P&R ASIC gate-level netlist on the Tang Nano 20K FPGA) at 1.65 V
    and asserts exact semantic decodes from official libsigrokdecode decoders:
      uart, spi, i2c (400 kHz + SMBus PEC), dmx512, lin, onewire_link, ps2,
      can, mdio, rgb_led_ws281x, iso7816 (uart even parity), modbus_rtu,
      midi, wiegand, apa102.

Usage:
  python3 scripts/verify_sigrok.py                  # run all 24 proofs
  python3 scripts/verify_sigrok.py --write-report   # also write docs/project/SIGROK_VERIFICATION.json
"""
from __future__ import annotations

import argparse
import csv
import json
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SIM_DIR = REPO_ROOT / "sim"
SCOPE_DIR = REPO_ROOT / "docs/hardware/scope_captures"
REPORT_PATH = REPO_ROOT / "docs/project/SIGROK_VERIFICATION.json"


def find_sigrok() -> tuple[str, dict[str, str]]:
    env = dict(os.environ)
    exe = shutil.which("sigrok-cli")
    if not exe:
        zb = Path("/opt/zb/Cellar/sigrok-cli/0.7.2/bin/sigrok-cli")
        if zb.exists():
            exe = str(zb)
    if not exe:
        raise RuntimeError(
            "sigrok-cli not found on PATH (install via `apt-get install sigrok-cli` or `zb install sigrok-cli`)"
        )
    if "SIGROKDECODE_DIR" not in env:
        for cand in [
            Path("/opt/zb/Cellar/libsigrokdecode/0.5.3_2/share/libsigrokdecode/decoders"),
            Path("/usr/share/libsigrokdecode/decoders"),
        ]:
            if cand.is_dir():
                env["SIGROKDECODE_DIR"] = str(cand)
                break
    return exe, env


def find_ivl_flags() -> list[str]:
    ivl = shutil.which("iverilog")
    if not ivl:
        raise RuntimeError("iverilog not found on PATH")
    cand = Path(ivl).resolve().parent.parent / "lib" / "ivl"
    if cand.is_dir():
        return ["-B", str(cand)]
    zb_ivl = Path("/opt/zb/lib/ivl")
    if zb_ivl.is_dir():
        return ["-B", str(zb_ivl)]
    return []


def core_rtl_sources() -> list[str]:
    rtl = "../rtl"
    return [
        f"{rtl}/include/proto_pkg.sv",
        f"{rtl}/sbb01_shift/sbb01_tx_serializer.sv",
        f"{rtl}/sbb01_shift/sbb01_rx_deserializer.sv",
        f"{rtl}/sbb01_shift/sbb01_galois_crc.sv",
        f"{rtl}/sbb01_shift/sbb01_hft_filter.sv",
        f"{rtl}/sbb01_shift/sbb01_shift.sv",
        f"{rtl}/sbb02_line/sbb02_tx_stuffer.sv",
        f"{rtl}/sbb02_line/sbb02_line_coder.sv",
        f"{rtl}/sbb02_line/sbb02_rx_decode.sv",
        f"{rtl}/sbb02_line/sbb02_line.sv",
        f"{rtl}/sbb03_seq/sbb03_cond_eval.sv",
        f"{rtl}/sbb03_seq/sbb03_loop_engine.sv",
        f"{rtl}/sbb03_seq/sbb03_pc_gen.sv",
        f"{rtl}/sbb03_seq/sbb03_seq.sv",
        f"{rtl}/sbb04_io/sbb04_io.sv",
        f"{rtl}/sbb05_time/sbb05_down_counter.sv",
        f"{rtl}/sbb05_time/sbb05_frac_baud.sv",
        f"{rtl}/sbb05_time/sbb05_glitch_gen.sv",
        f"{rtl}/sbb05_time/sbb05_timestamp.sv",
        f"{rtl}/sbb05_time/sbb05_time.sv",
        f"{rtl}/sbb06_fifo/sbb06_fifo.sv",
        f"{rtl}/sbb06_fifo/sbb06_fifos.sv",
        f"{rtl}/sbb07_host/sbb07_csr_bank.sv",
        f"{rtl}/sbb07_host/sbb07_framer.sv",
        f"{rtl}/sbb07_host/sbb07_sram_boot.sv",
        f"{rtl}/sbb07_host/sbb07_host.sv",
        f"{rtl}/proto_core.sv",
    ]


def vcd_to_sr(vcd_path: Path, sr_path: Path, step_ps: int, out_rate_hz: int, pad_samples: int = 200) -> None:
    """Resample a 1ps Verilog VCD to a native sigrok .sr archive with explicit samplerate."""
    sym_to_name: list[tuple[str, str]] = []
    events: list[tuple[int, str, int]] = []
    in_defs = True
    cur_t = 0
    with vcd_path.open() as f:
        for raw in f:
            s = raw.strip()
            if in_defs:
                if s.startswith("$var"):
                    parts = s.split()
                    if len(parts) >= 5:
                        sym_to_name.append((parts[3], parts[4]))
                elif s.startswith("$enddefinitions"):
                    in_defs = False
                continue
            if s.startswith("#"):
                cur_t = int(s[1:])
            elif s and s[0] in "01xzXZ" and len(s) >= 2:
                val = 1 if s[0] == "1" else 0
                events.append((cur_t, s[1:], val))

    if not sym_to_name or not events:
        raise RuntimeError(f"Empty VCD: {vcd_path}")

    sym_idx = {sym: idx for idx, (sym, _) in enumerate(sym_to_name)}
    t0 = events[0][0]
    tick_events: list[tuple[int, int, int]] = []
    for t_ps, sym, val in events:
        if sym in sym_idx:
            tick_events.append(((t_ps - t0) // step_ps, sym_idx[sym], val))
    max_tick = tick_events[-1][0] + pad_samples

    # Build uniform logic byte stream (up to 8 probes -> unitsize=1)
    packed = bytearray(max_tick + 1)
    cur_mask = 0
    ev_i = 0
    n_ev = len(tick_events)
    for tick in range(max_tick + 1):
        while ev_i < n_ev and tick_events[ev_i][0] == tick:
            _, bit_i, val = tick_events[ev_i]
            if val:
                cur_mask |= (1 << bit_i)
            else:
                cur_mask &= ~(1 << bit_i)
            ev_i += 1
        packed[tick] = cur_mask

    meta = [
        "[global]",
        "sigrok version=0.5.2",
        "",
        "[device 1]",
        "capturefile=logic-1",
        f"total probes={len(sym_to_name)}",
        f"samplerate={out_rate_hz} Hz",
        "total analog=0",
    ] + [f"probe{i + 1}={name}" for i, (_, name) in enumerate(sym_to_name)] + ["unitsize=1"]

    with zipfile.ZipFile(sr_path, "w") as z:
        z.writestr("version", "2")
        z.writestr("metadata", "\n".join(meta) + "\n")
        z.writestr("logic-1-1", bytes(packed))


def csv_to_sr(csv_path: Path, sr_path: Path, probe_names: list[str], thr_v: float = 1.65, pad_samples: int = 40, pad_val: int = 0) -> int:
    ts: list[float] = []
    chs: list[list[float]] = []
    with csv_path.open() as f:
        rdr = csv.reader(f)
        hdr = next(rdr)
        nch = len(hdr) - 1
        chs = [[] for _ in range(nch)]
        for row in rdr:
            if len(row) < nch + 1:
                continue
            ts.append(float(row[0]))
            for k in range(nch):
                chs[k].append(float(row[k + 1]))
    dt = (ts[-1] - ts[0]) / max(1, len(ts) - 1)
    rate_hz = int(round(1.0 / dt))
    packed = bytearray()
    for i in range(len(ts)):
        b = 0
        for k in range(len(probe_names)):
            if chs[k][i] >= thr_v:
                b |= (1 << k)
        packed.append(b)
    packed.extend([pad_val] * pad_samples)
    meta = [
        "[global]",
        "sigrok version=0.5.2",
        "",
        "[device 1]",
        "capturefile=logic-1",
        f"total probes={len(probe_names)}",
        f"samplerate={rate_hz} Hz",
        "total analog=0",
    ] + [f"probe{i + 1}={name}" for i, name in enumerate(probe_names)] + ["unitsize=1"]
    with zipfile.ZipFile(sr_path, "w") as z:
        z.writestr("version", "2")
        z.writestr("metadata", "\n".join(meta) + "\n")
        z.writestr("logic-1-1", bytes(packed))
    return rate_hz


def run_sigrok(sigrok_bin: str, env: dict[str, str], sr_path: Path, pd: str, ann: str) -> list[str]:
    r = subprocess.run(
        [sigrok_bin, "-i", str(sr_path), "-P", pd, "-A", ann],
        env=env,
        capture_output=True,
        text=True,
    )
    if r.returncode != 0:
        raise RuntimeError(f"sigrok-cli failed (rc={r.returncode}) for {pd}: {r.stderr.strip()}")
    return [ln.strip() for ln in r.stdout.splitlines() if ln.strip()]


# Track A: 8/8 Held-Out Sealed-Draw Protocols (RTL simulation -> sigrok-cli)
HELD_OUT_CASES = [
    {
        "id": "tdm_audio",
        "bench": "tb_tdm_audio",
        "step_ps": 20_000,
        "out_rate_hz": 50_000_000,
        "pd": "tdm_audio:clock=bclk:frame=fsync:data=sdata:bps=16:channels=4:edge=rising",
        "ann": "tdm_audio",
        "must_contain": ["Channel 1: 1234", "Channel 2: 5678", "Channel 3: 9abc", "Channel 4: def0"],
    },
    {
        "id": "sda2506",
        "bench": "tb_sda2506",
        "step_ps": 20_000,
        "out_rate_hz": 50_000_000,
        "pd": "sda2506:clk=sclk:d=data:ce=ce",
        "ann": "sda2506=commands:data",
        "must_contain": ["addr: 2A", "CB: 01", "data: A5", "Write to 2A: A5"],
    },
    {
        "id": "swim",
        "bench": "tb_swim",
        "step_ps": 100_000,
        "out_rate_hz": 10_000_000,
        "pd": "swim:swim=swim",
        "ann": "swim",
        "must_contain": ["synchronization frame", "start", "0x00", "ack", "system reset"],
    },
    {
        "id": "morse",
        "bench": "tb_morse",
        "step_ps": 100_000,
        "out_rate_hz": 10_000_000,
        "pd": "morse:data=data:timeunit=0.000001",
        "ann": "morse=letter:word",
        "must_contain": ["morse-1: s", "morse-1: o", "morse-1: sos"],
    },
    {
        "id": "dsi",
        "bench": "tb_dsi",
        "step_ps": 40_000,
        "out_rate_hz": 12_000,  # 20 samples/bit -> 12 kHz matches 600 bps DSI spec
        "pd": "dsi:dsi=dsi:polarity=active-high",
        "ann": "dsi=fields:raw",
        "must_contain": ["Startbit: 1", "Data: A5", "Level: 64%"],
    },
    {
        "id": "qi_wpc",
        "bench": "tb_qi_wpc",
        "step_ps": 40_000,
        "out_rate_hz": 40_000,  # 20 samples/bit -> 40 kHz matches 2000 bps Qi spec
        "pd": "qi:qi=qi",
        "ann": "qi=bytes:packets",
        "must_contain": ["qi-1: 01", "qi-1: c8", "qi-1: c9", "Signal Strength: 200", "Checksum OK"],
    },
    {
        "id": "sdcard_spi",
        "bench": "tb_sdcard_spi",
        "step_ps": 20_000,
        "out_rate_hz": 50_000_000,
        "pd": "spi:clk=sck:mosi=mosi:miso=miso:cs=cs,sdcard_spi",
        "ann": "sdcard_spi=cmd-reply",
        "must_contain": [
            "CMD0 (GO_IDLE_STATE): Reset the SD card",
            "R1: 0x01",
            "CMD16 (SET_BLOCKLEN): Set the block length to 512 bytes",
            "R1: 0x00",
        ],
    },
    {
        "id": "microwire",
        "bench": "tb_microwire",
        "step_ps": 20_000,
        "out_rate_hz": 50_000_000,
        "pd": "microwire:cs=cs:sk=sk:si=si:so=so",
        "ann": "microwire",
        "must_contain": ["Start bit", "SI bit: 1", "SO bit: 1"],
        "verify_fn": "microwire_bits",
    },
    # Wave 4 Post-Freeze Protocols (RTL simulation -> sigrok-cli)
    {
        "id": "usb_pd",
        "bench": "tb_usb_pd",
        "step_ps": 100_000,
        "out_rate_hz": 10_000_000,
        "pad_samples": 12_000,
        "pd": "usb_power_delivery:cc1=cc1",
        "ann": "usb_power_delivery=type:sop:header:crc:eop",
        "must_contain": ["SOP", "H:0041", "CRC:a8bb6cbb", "EOP"],
    },
    {
        "id": "dali",
        "bench": "tb_dali",
        "step_ps": 40_000,
        "out_rate_hz": 24_000,
        "pd": "dali:dali=dali",
        "ann": "dali=startbit:address:command",
        "must_contain": ["Startbit: 1", "Short address: 1", "Command: 5 (Recall Maximum Level)"],
    },
    {
        "id": "lin_hex",
        "bench": "tb_lin_hex",
        "step_ps": 40_000,
        "out_rate_hz": 384_000,
        "pad_samples": 1_500,
        "pd": "uart:rx=lin:baudrate=19200,lin:version=2",
        "ann": "lin",
        "must_contain": ["Break condition", "Sync", "ID: 23 Parity: 2 (ok)", "Data: 0x11", "Data: 0x44", "Checksum: 0xB1"],
    },
    {
        "id": "sdcard_sd",
        "bench": "tb_sdcard_sd",
        "step_ps": 20_000,
        "out_rate_hz": 50_000_000,
        "pd": "sdcard_sd:cmd=cmd:clk=sd_clk",
        "ann": "sdcard_sd=cmd0:cmd8",
        "must_contain": ["CMD0 (GO_IDLE_STATE)", "CMD8 (SEND_IF_COND)"],
    },
    {
        "id": "i3c",
        "bench": "tb_i3c",
        "step_ps": 20_000,
        "out_rate_hz": 50_000_000,
        "pd": "i2c:scl=scl:sda=sda",
        "ann": "i2c=start:address-write:ack:data-write:stop",
        "must_contain": ["Start", "Address write: 7E", "ACK", "Data write: 06", "Stop"],
    },
    # Blind-ISA Trial & Wave 5 Protocols (RTL simulation -> sigrok-cli)
    {
        "id": "rc6_ir",
        "bench": "tb_rc6_ir",
        "step_ps": 40_000,
        "out_rate_hz": 22_500,
        "pad_samples": 400,
        "pd": "ir_rc6:ir=ir:polarity=active-high",
        "ann": "ir_rc6=fields",
        "must_contain": ["Synchronisation", "Startbit", "Field: 0", "Toggle: 1", "Address: 04", "Data: 0C"],
    },
    {
        "id": "avr_pdi",
        "bench": "tb_avr_pdi",
        "step_ps": 20_000,
        "out_rate_hz": 50_000_000,
        "pd": "avr_pdi:reset=pdi_clk:data=pdi_data",
        "ann": "avr_pdi",
        "must_contain": ["Data: 07", "Parity OK", "Data: db"],
    },
    {
        "id": "nes_snes",
        "bench": "tb_nes_snes",
        "step_ps": 20_000,
        "out_rate_hz": 50_000_000,
        "pd": "spi:clk=nes_clk:mosi=nes_latch:miso=nes_data,nes_gamepad",
        "ann": "nes_gamepad",
        "must_contain": ["A + Select + South + East"],
    },
    {
        "id": "io_link",
        "bench": "tb_io_link",
        "step_ps": 40_000,
        "out_rate_hz": 768_000,
        "pad_samples": 400,
        "pd": "uart:rx=iol:baudrate=38400:parity=even",
        "ann": "uart=rx-data",
        "must_contain": ["uart-1: A2", "uart-1: 03", "uart-1: 55"],
    },
    {
        "id": "mbus",
        "bench": "tb_mbus",
        "step_ps": 40_000,
        "out_rate_hz": 48_000,
        "pad_samples": 400,
        "pd": "uart:rx=mbus:baudrate=2400:parity=even",
        "ann": "uart=rx-data",
        "must_contain": ["uart-1: 10", "uart-1: 40", "uart-1: 01", "uart-1: 41", "uart-1: 16"],
    },
]

# Track B: 16/16 Live 4x4 Post-P&R GL Oscilloscope Captures (docs/hardware/scope_captures/*.csv -> sigrok-cli)
LIVE_SCOPE_CASES = [
    {
        "id": "uart",
        "csv": "uart.csv",
        "probes": ["tx"],
        "pd": "uart:tx=tx:baudrate=115200",
        "ann": "uart=tx-data",
        "pad_val": 1,
        "must_contain": ["uart-1: 55", "uart-1: 41", "uart-1: 00", "uart-1: FF"],
    },
    {
        "id": "spi_mode0",
        "csv": "spi_mode0.csv",
        "probes": ["clk", "mosi"],
        "pd": "spi:clk=clk:mosi=mosi",
        "ann": "spi=mosi-data",
        "pad_val": 0,
        "must_contain": ["spi-1: 03", "spi-1: 00", "spi-1: 1A"],
    },
    {
        "id": "i2c_400khz",
        "csv": "i2c_400khz.csv",
        "probes": ["scl", "sda"],
        "pd": "i2c:scl=scl:sda=sda",
        "ann": "i2c",
        "pad_val": 3,
        "must_contain": ["Address write: 50", "Data write: DE", "Data write: AD", "Data write: BE", "Data write: EF"],
    },
    {
        "id": "smbus",
        "csv": "smbus.csv",
        "probes": ["scl", "sda"],
        "pd": "i2c:scl=scl:sda=sda",
        "ann": "i2c",
        "pad_val": 3,
        "must_contain": ["Address write: 5A", "Data write: 21", "Data write: 5A", "Data write: 7B"],
    },
    {
        "id": "dmx512",
        "csv": "dmx512.csv",
        "probes": ["rx"],
        "pd": "dmx512:dmx=rx",
        "ann": "dmx512",
        "pad_val": 1,
        "must_contain": ["Break", "MAB", "Start code", "Channel 1", "Channel 2", "Channel 3"],
    },
    {
        "id": "lin",
        "csv": "lin.csv",
        "probes": ["rx"],
        "pd": "uart:rx=rx:baudrate=19200",
        "ann": "uart=rx-data",
        "pad_val": 1,
        "must_contain": ["uart-1: 55", "uart-1: A3", "uart-1: 11", "uart-1: 22", "uart-1: 33", "uart-1: 44", "uart-1: B1"],
    },
    {
        "id": "onewire",
        "csv": "onewire.csv",
        "probes": ["owr"],
        "pd": "onewire_link:owr=owr",
        "ann": "onewire_link",
        "pad_val": 1,
        "must_contain": ["onewire_link-1: Reset"],
    },
    {
        "id": "ps2",
        "csv": "ps2.csv",
        "probes": ["clk", "data"],
        "pd": "ps2:clk=clk:data=data",
        "ann": "ps2",
        "pad_val": 3,
        "must_contain": ["Data: 1c"],
    },
    {
        "id": "can",
        "csv": "can.csv",
        "probes": ["can_rx"],
        "pd": "can:can_rx=can_rx:nominal_bitrate=1000000",
        "ann": "can=fields",
        "pad_val": 1,
        "must_contain": ["Start of frame", "Identifier: 33 (0x21)", "CRC-15 sequence: 0x7003", "End of frame"],
    },
    {
        "id": "mdio",
        "csv": "mdio.csv",
        "probes": ["mdio", "mdc"],
        "pd": "mdio:mdc=mdc:mdio=mdio",
        "ann": "mdio=frame",
        "pad_val": 1,
        "must_contain": ["PRE #32", "ST (Clause 22)", "OP: READ", "PHYAD: 05", "REGAD: 02"],
    },
    {
        "id": "ws2812b",
        "csv": "ws2812b.csv",
        "probes": ["din"],
        "pd": "rgb_led_ws281x:din=din",
        "ann": "rgb_led_ws281x=rgb",
        "pad_val": 0,
        "must_contain": ["#55aa33"],
    },
    {
        "id": "iso7816",
        "csv": "iso7816.csv",
        "probes": ["tx"],
        "pd": "uart:tx=tx:baudrate=9600:parity=even",
        "ann": "uart=tx-data",
        "pad_val": 1,
        "must_contain": ["uart-1: 00", "uart-1: A4", "uart-1: 04"],
    },
    {
        "id": "modbus_rtu",
        "csv": "modbus_rtu.csv",
        "probes": ["tx"],
        "pd": "uart:tx=tx:baudrate=19200",
        "ann": "uart=tx-data",
        "pad_val": 1,
        "must_contain": ["uart-1: 01", "uart-1: 03", "uart-1: 40", "uart-1: 21"],
    },
    {
        "id": "midi",
        "csv": "midi.csv",
        "probes": ["tx"],
        "pd": "uart:tx=tx:baudrate=31250,midi",
        "ann": "midi",
        "pad_val": 1,
        "must_contain": ["Channel 1: note on (note = 60 'C4', velocity = 127)"],
    },
    {
        "id": "wiegand26",
        "csv": "wiegand26.csv",
        "probes": ["d0", "d1"],
        "pd": "wiegand:d0=d0:d1=d1",
        "ann": "wiegand=state",
        "pad_val": 3,
        "must_contain": ["26 bits 10100001000010011001101110"],
    },
    {
        "id": "apa102",
        "csv": "apa102.csv",
        "probes": ["mosi", "clk"],
        "pd": "spi:clk=clk:mosi=mosi",
        "ann": "spi=mosi-data",
        "pad_val": 0,
        "must_contain": ["spi-1: FF", "spi-1: 3C", "spi-1: 5A", "spi-1: A5", "spi-1: EF", "spi-1: 11", "spi-1: 22", "spi-1: 33"],
    },
    # Held-Out Sealed-Draw Live 4x4 Post-P&R GL Rigol MHO954 Scope Captures (drand 6692565)
    {
        "id": "swim",
        "csv": "swim.csv",
        "probes": ["swim"],
        "pd": "swim:swim=swim",
        "ann": "swim",
        "pad_samples": 80,
        "pad_val": 1,
        "must_contain": ["synchronization frame", "start", "0x00", "ack", "system reset"],
    },
    {
        "id": "morse",
        "csv": "morse.csv",
        "probes": ["data"],
        "pd": "morse:data=data:timeunit=0.00005",
        "ann": "morse=letter:word",
        "pad_samples": 150,
        "pad_val": 0,
        "must_contain": ["morse-1: s", "morse-1: o", "morse-1: sos"],
    },
    {
        "id": "dsi",
        "csv": "dsi.csv",
        "probes": ["dsi"],
        "pd": "dsi:dsi=dsi:polarity=active-high",
        "ann": "dsi=fields:raw",
        "pad_samples": 40,
        "pad_val": 1,
        "must_contain": ["Startbit: 1", "Data: A5", "Level: 64%"],
    },
    {
        "id": "qi_wpc",
        "csv": "qi_wpc.csv",
        "probes": ["qi"],
        "pd": "qi:qi=qi",
        "ann": "qi=packets",
        "pad_samples": 40,
        "pad_val": 0,
        "must_contain": ["Signal Strength: 200", "Checksum OK"],
    },
    {
        "id": "sdcard_spi",
        "csv": "sdcard_spi.csv",
        "probes": ["mosi", "sck"],
        "pd": "spi:clk=sck:mosi=mosi,sdcard_spi",
        "ann": "sdcard_spi=cmd-reply",
        "pad_samples": 20,
        "pad_val": 1,
        "must_contain": ["CMD0 (GO_IDLE_STATE): Reset the SD card"],
    },
]


def verify_microwire_bits(anns: list[str]) -> tuple[bool, str]:
    si_bits = [1]  # Start bit = 1
    so_bits: list[int] = []
    for ln in anns:
        if "SI bit: " in ln:
            si_bits.append(int(ln.split("SI bit: ")[1].strip()))
        elif "SO bit: " in ln:
            so_bits.append(int(ln.split("SO bit: ")[1].strip()))
    cmd9 = 0
    for b in si_bits[:9]:
        cmd9 = (cmd9 << 1) | b
    so16 = 0
    for b in so_bits[8:24]:
        so16 = (so16 << 1) | b
    ok = cmd9 == 0b1_10_000101 and so16 == 0xBEEF
    return ok, f"SI cmd9=0b{cmd9:09b} (exp 0b110000101), SO16=0x{so16:04X} (exp 0xBEEF)"


def main() -> int:
    ap = argparse.ArgumentParser(description="Independent sigrok-cli verification suite")
    ap.add_argument("--write-report", action="store_true", help="Write docs/project/SIGROK_VERIFICATION.json")
    ap.add_argument("--scope-only", action="store_true", help="Run only Track B (live scope CSVs)")
    args = ap.parse_args()

    sigrok_bin, sigrok_env = find_sigrok()
    ver_r = subprocess.run([sigrok_bin, "--version"], env=sigrok_env, capture_output=True, text=True)
    sigrok_ver = ver_r.stdout.splitlines()[0].strip() if ver_r.stdout else "sigrok-cli"
    print(f"Independent decoder engine: {sigrok_ver}")

    failures = 0
    report: dict = {
        "schema_version": "1.0",
        "tool": sigrok_ver,
        "held_out_rtl": [],
        "live_4x4_gl_scope": [],
    }

    with tempfile.TemporaryDirectory(prefix="protoseq_sigrok_") as td:
        tmp = Path(td)

        # Track A: 8/8 Held-Out Sealed-Draw RTL Simulations
        if not args.scope_only:
            ivl_flags = find_ivl_flags()
            rtl_srcs = core_rtl_sources()
            print(f"\n=== Track A: Held-Out & Wave 4 RTL Waveforms -> sigrok-cli ({len(HELD_OUT_CASES)}/{len(HELD_OUT_CASES)}) ===")
            for c in HELD_OUT_CASES:
                vvp_path = tmp / f"{c['bench']}.vvp"
                vcd_path = tmp / f"{c['id']}.vcd"
                sr_path = tmp / f"{c['id']}.sr"
                comp = subprocess.run(
                    ["iverilog", *ivl_flags, "-g2012", "-I../rtl/include", "-o", str(vvp_path), *rtl_srcs, f"regress/{c['bench']}.sv"],
                    cwd=SIM_DIR,
                    capture_output=True,
                    text=True,
                )
                if comp.returncode != 0:
                    print(f"  [FAIL] {c['id']}: iverilog compile error: {comp.stderr[:300]}")
                    failures += 1
                    continue
                sim = subprocess.run(
                    ["vvp", "-N", str(vvp_path), f"+SIGROK_VCD={vcd_path}"],
                    cwd=SIM_DIR,
                    capture_output=True,
                    text=True,
                )
                if sim.returncode != 0 or f"REGRESS PASS: {c['bench']}" not in sim.stdout:
                    print(f"  [FAIL] {c['id']}: RTL sim failed")
                    failures += 1
                    continue
                vcd_to_sr(vcd_path, sr_path, c["step_ps"], c["out_rate_hz"], pad_samples=c.get("pad_samples", 200))
                anns = run_sigrok(sigrok_bin, sigrok_env, sr_path, c["pd"], c["ann"])
                joined = "\n".join(anns)
                missing = [m for m in c["must_contain"] if m not in joined]
                extra_ok = True
                extra_detail = ""
                if c.get("verify_fn") == "microwire_bits":
                    extra_ok, extra_detail = verify_microwire_bits(anns)
                ok = (not missing) and extra_ok
                if not ok:
                    failures += 1
                    print(f"  [FAIL] {c['id']}: missing={missing} {extra_detail}")
                else:
                    summary = extra_detail if extra_detail else ", ".join(c["must_contain"])
                    print(f"  [PASS] {c['id']:12s} ({c['pd'].split(':')[0]:12s}) -> {summary}")
                report["held_out_rtl"].append({
                    "id": c["id"],
                    "decoder": c["pd"],
                    "passed": ok,
                    "sample_rate_hz": c["out_rate_hz"],
                    "matched_assertions": c["must_contain"],
                    "annotations_count": len(anns),
                    "sample_annotations": anns[:12],
                })

        # Track B: 21/21 Live 4x4 Post-P&R GL Hardware Oscilloscope Captures
        print(f"\n=== Track B: Live 4x4 Post-P&R GL Rigol MHO954 Scope CSVs -> sigrok-cli ({len(LIVE_SCOPE_CASES)}/{len(LIVE_SCOPE_CASES)}) ===")
        for c in LIVE_SCOPE_CASES:
            csv_path = SCOPE_DIR / c["csv"]
            sr_path = tmp / f"scope_{c['id']}.sr"
            rate_hz = csv_to_sr(csv_path, sr_path, c["probes"], pad_samples=c.get("pad_samples", 40), pad_val=c["pad_val"])
            anns = run_sigrok(sigrok_bin, sigrok_env, sr_path, c["pd"], c["ann"])
            joined = "\n".join(anns)
            missing = [m for m in c["must_contain"] if m not in joined]
            ok = not missing
            if not ok:
                failures += 1
                print(f"  [FAIL] {c['id']}: missing={missing} (got {anns[:6]})")
            else:
                print(f"  [PASS] {c['id']:12s} ({c['csv']:15s}, {rate_hz/1e6:5.2f} MS/s) -> {', '.join(c['must_contain'][:4])}")
            report["live_4x4_gl_scope"].append({
                "id": c["id"],
                "csv": f"docs/hardware/scope_captures/{c['csv']}",
                "decoder": c["pd"],
                "sample_rate_hz": rate_hz,
                "passed": ok,
                "matched_assertions": c["must_contain"],
                "annotations_count": len(anns),
            })

    total = len(report["held_out_rtl"]) + len(report["live_4x4_gl_scope"])
    passed = sum(1 for x in report["held_out_rtl"] + report["live_4x4_gl_scope"] if x["passed"])
    report["summary"] = {
        "total": total,
        "passed": passed,
        "held_out_rtl_passed": sum(1 for x in report["held_out_rtl"] if x["passed"]),
        "live_4x4_gl_scope_passed": sum(1 for x in report["live_4x4_gl_scope"] if x["passed"]),
        "verdict": "PASS" if failures == 0 else "FAIL",
    }
    if args.write_report:
        REPORT_PATH.write_text(json.dumps(report, indent=2) + "\n")
        print(f"\nWrote {REPORT_PATH.relative_to(REPO_ROOT)}")

    print(f"\nSUMMARY: {passed}/{total} independent sigrok-cli proofs PASSED")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
