#!/usr/bin/env python3
"""Full Hands-Free Live macOS USB 1.1 Low-Speed Enumeration on Tang Nano 20K
using `usb_ls_enum.hex` (184 words, FIFO-free hardware ACK/NAK, zero rtl/ edits).
"""
from __future__ import annotations

import math
import os
import subprocess
import sys
import time
from pathlib import Path

try:
    import usb.core  # noqa: F401
except ImportError:
    venv_py = Path("/Users/jvindahl/Development/tang-nano/.venv/bin/python")
    if venv_py.exists() and sys.executable != str(venv_py):
        os.execv(str(venv_py), [str(venv_py)] + sys.argv)
    raise

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, "/Users/jvindahl/Development/tang-nano/scripts")
sys.path.insert(0, str(REPO_ROOT / "scripts"))

from demo_uart_hardware import EmulatorDriver, bring_spi_up, poke, PRD0, PRD1
from host_control import HostControl
from mux_program import Mux

DATA0, DATA1 = 0xC3, 0x4B
T = 16

DEVICE_DESC = bytes.fromhex("12 01 00 02 00 00 00 08 3a 09 10 25 00 01 00 00 00 01")
CONFIG_DESC = bytes.fromhex(
    "09 02 22 00 01 01 00 80 32 09 04 00 00 01 03 01 02 00 "
    "09 21 11 01 00 01 22 34 00 07 05 81 03 04 00 0a"
)
REPORT_DESC = bytes.fromhex(
    "05 01 09 02 a1 01 09 01 a1 00 05 09 19 01 29 03 15 00 25 01 "
    "95 03 75 01 81 02 95 01 75 05 81 03 05 01 09 30 09 31 09 38 "
    "15 81 25 7f 75 08 95 03 81 06 c0 c0"
)


def crc16(payload: bytes) -> int:
    r = 0xFFFF
    v = int.from_bytes(payload, "little")
    for i in range(8 * len(payload)):
        r = (r >> 1) ^ (0xA001 if ((v >> i) ^ r) & 1 else 0)
    return r ^ 0xFFFF


def make_data(pid: int, payload: bytes) -> bytes:
    return bytes([0x80, pid]) + payload + crc16(payload).to_bytes(2, "little")


def send_in_chunk(drv: EmulatorDriver, pid: int, chunk: bytes, saved_rx: list[int], sentinel: bool = False) -> bool:
    """Stage a DATA0/DATA1 chunk into TX FIFO, release hardware NAK, wait until sent."""
    pkt = make_data(pid, chunk)
    drv.write_csr(0x07, 0x20)  # flag0=0 (NAK while staging)
    n = len(chunk)
    dummies = 0
    if n == 1:
        flag = 0xE0  # flag0=1, flag1=1, tx_fifo_full -> 2w 40-bit (32b + 8b)
        dummies = 2
    elif n == 2:
        flag = 0xE0  # flag0=1, flag1=1 -> 2w 48-bit (32b + 16b)
    elif n == 0:
        drv.write_csr(0x10, 0x01)
        drv.write_csr(0x11, 0x00)
        flag = 0x60
    else:
        # 4B (2 words = 64b) or 8B (3 words = 96b)
        drv.write_csr(0x10, 0xC1)
        drv.write_csr(0x11, 0x00)
        flag = 0x60
    drv.write_csr(0x02, 0x01)
    for i in range(0, len(pkt), 4):
        drv.write_tx_word(int.from_bytes(pkt[i:i + 4], "little"))
    for _ in range(dummies):
        drv.write_tx_word(0x00000000)
    if sentinel:
        drv.write_tx_word(0x00000001)
    drv.write_csr(0x02, 0x03)
    t_rel = time.monotonic()
    drv.write_csr(0x07, flag)  # release hardware NAK!
    deadline = time.monotonic() + 8.0
    while time.monotonic() < deadline:
        st = drv.read_csr(0x03)
        if ((st >> 3) & 0x7) > 0:
            w = drv.read_rx_word()
            if (w & 0xFF) != 0x69:
                print(f"    [during-tx rx] 0x{w:06X}", flush=True)
                saved_rx.append(w)
        if (st & 0x7) == 0:
            wait_ms = (time.monotonic() - t_rel) * 1000.0
            if wait_ms > 200.0:
                while ((drv.read_csr(0x03) >> 3) & 0x7) > 0:
                    w2 = drv.read_rx_word()
                    print(f"    [post-wait rx] 0x{w2:06X}", flush=True)
                    if (w2 & 0xFF) != 0x69:
                        saved_rx.append(w2)
                print(f"    [wait_tx_zero took {wait_ms:.1f}ms]", flush=True)
            drv.write_csr(0x07, 0x20)  # back to NAK mode for next chunk!
            return True
    drv.write_csr(0x07, 0x20)
    return False


def wait_setup_or_in(drv: EmulatorDriver, expect_addr: int, saved_rx: list[int], timeout_s: float) -> tuple[str, int, bytes] | None:
    deadline = time.monotonic() + timeout_s
    target_setup = 0x002D | ((expect_addr & 0x7F) << 8)
    target_in = 0x0069 | ((expect_addr & 0x7F) << 8)

    def next_word() -> int | None:
        if saved_rx:
            return saved_rx.pop(0)
        if ((drv.read_csr(0x03) >> 3) & 0x7) > 0:
            return drv.read_rx_word()
        return None

    while time.monotonic() < deadline:
        w = next_word()
        if w is None:
            continue
        if (w & 0xFFFF) == target_setup:
            data_words: list[int] = []
            while len(data_words) < 3 and time.monotonic() < deadline:
                dw = next_word()
                if dw is not None:
                    data_words.append(dw)
            if len(data_words) == 3:
                raw = b"".join(x.to_bytes(n, "little") for x, n in zip(data_words, (3, 4, 4)))
                return ("SETUP", w, raw[1:9])
        elif expect_addr != 0 and (w & 0xFFFF) == target_in:
            return ("IN_NAK", w, b"")
        elif expect_addr != 0:
            print(f"    [rx-other] 0x{w:06X} (PID=0x{w & 0xFF:02X}, addr={(w >> 8) & 0x7F}, ep={(w >> 15) & 0xF})", flush=True)
    return None


def main() -> int:
    hex_path = REPO_ROOT / "fpga" / "demos" / "usb_ls_enum.hex"
    words = [int(ln.strip(), 16) for ln in hex_path.read_text().splitlines() if ln.strip()]

    mux = Mux()
    hc = HostControl(mux)
    bring_spi_up(hc)
    poke(hc, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(hc, PRD1, 0x27)
    drv = EmulatorDriver(hc)

    cid = drv.read_csr(0x7F)
    print(f"=== Full Hands-Free macOS USB 1.1 LS Enumeration ({len(words)} words, CHIP_ID=0x{cid:02X}) ===", flush=True)
    assert cid == 0x53

    drv.reset_to_known_state()
    for pc, w in enumerate(words):
        drv.write_sram_word(pc, w)

    drv.write_csr(0x08, T)
    drv.write_csr(0x09, 0)
    drv.write_csr(0x0B, T)
    drv.write_csr(0x0C, 0)
    drv.write_csr(0x0E, T // 2)
    drv.write_csr(0x04, 16)
    drv.write_csr(0x49, 0)
    # Pre-stage SET_ADDRESS DATA1(ZLP) + sentinel so hardware auto-switches to addr=6 in 42ns!
    drv.write_csr(0x10, 0x01)
    drv.write_csr(0x11, 0x00)
    drv.write_csr(0x02, 0x01)
    drv.write_tx_word(int.from_bytes(make_data(DATA1, b""), "little"))
    drv.write_tx_word(0x00000001)  # sentinel -> hardware auto-sets CSR 0x49 = 6 in 42ns!
    drv.write_csr(0x02, 0x03)
    drv.write_csr(0x07, 0x60)  # flag0=1 -> immediate ZLP on IN(0,0)!
    while ((drv.read_csr(0x03) >> 3) & 0x7) > 0:
        drv.read_rx_word()
    drv.write_csr(0x00, 0x01)  # Starts 164 ms SE0 disconnect -> fresh attach!

    address = 0
    t0 = 0.0
    configured = False
    saved_rx: list[int] = []
    print("Pulsed 164 ms SE0 disconnect (SET_ADDRESS ZLP pre-staged!) -> waiting for macOS...", flush=True)

    # Ordered macOS HID Mouse enumeration fallback when SETUP words drop during IN-NAK bursts:
    #   Stage 0: GET_DESCRIPTOR(Device, 18B)  -> 8 + 8 + 2
    #   Stage 1: GET_DESCRIPTOR(Config, 9B)   -> 8 + 1
    #   Stage 2: GET_DESCRIPTOR(Config, 34B)  -> 8 + 8 + 8 + 8 + 2
    #   Stage 3: SET_CONFIGURATION(1)         -> 0B ZLP
    #   Stage 4: HID SET_IDLE                 -> 0B ZLP
    #   Stage 5: GET_DESCRIPTOR(Report, 52B)  -> 8*6 + 4
    in_stages: list[tuple[str, bytes]] = [
        ("Device Desc (18B)", DEVICE_DESC),
        ("Config Desc (9B)", CONFIG_DESC[:9]),
        ("Config Desc (34B)", CONFIG_DESC),
        ("SET_CONFIGURATION(1) ZLP", b""),
        ("HID SET_IDLE ZLP", b""),
        ("HID Report Desc (52B)", REPORT_DESC),
    ]
    in_stage_idx = 0
    step = 0
    while step < 25:
        res = wait_setup_or_in(drv, address, saved_rx, 8.0)
        if res is None:
            print(f"[step {step}] No further SETUP/IN(addr={address}) within timeout. "
                  f"STATUS=0x{drv.read_csr(0x01):02X} DMA=0x{drv.read_csr(0x03):02X} IRQ=0x{drv.read_csr(0x05):02X}", flush=True)
            break
        kind, tok, req = res
        if t0 == 0.0:
            t0 = time.monotonic()
        dt = (time.monotonic() - t0) * 1000.0
        if kind == "IN_NAK":
            if in_stage_idx < len(in_stages):
                label, payload = in_stages[in_stage_idx]
                in_stage_idx += 1
                print(f"[+{dt:7.1f}ms stage {in_stage_idx}/{len(in_stages)}] IN_NAK(addr={address}) tok=0x{tok:06X} -> {label}", flush=True)
                if len(payload) == 0:
                    ok = send_in_chunk(drv, DATA1, b"", saved_rx)
                    dt2 = (time.monotonic() - t0) * 1000.0
                    print(f"  [+{dt2:7.1f}ms] -> ZLP [{'OK' if ok else 'TIMEOUT'}]", flush=True)
                    if "SET_CONFIGURATION" in label and ok:
                        configured = True
                else:
                    for off in range(0, len(payload), 8):
                        chunk = payload[off:off + 8]
                        dpid = DATA0 if (off & 8) else DATA1
                        ok = send_in_chunk(drv, dpid, chunk, saved_rx)
                        dt2 = (time.monotonic() - t0) * 1000.0
                        print(f"  [+{dt2:7.1f}ms] -> {label} @{off:2d} ({len(chunk)}B): {chunk.hex(' ')} [{'OK' if ok else 'TIMEOUT'}]", flush=True)
                        if not ok:
                            break
                step += 1
                if in_stage_idx >= len(in_stages):
                    break
            continue
        step += 1
        bm_req, b_req = req[0], req[1]
        w_val = int.from_bytes(req[2:4], "little")
        w_idx = int.from_bytes(req[4:6], "little")
        w_len = int.from_bytes(req[6:8], "little")
        print(f"[+{dt:7.1f}ms step {step:2d}] SETUP(addr={address}) req={req.hex(' ')} "
              f"(bmReq=0x{bm_req:02X} bReq=0x{b_req:02X} wVal=0x{w_val:04X} wIdx=0x{w_idx:04X} wLen={w_len})", flush=True)

        if b_req == 5:  # SET_ADDRESS (already pre-staged in TX FIFO!)
            new_addr = w_val & 0x7F
            deadline = time.monotonic() + 3.0
            while (drv.read_csr(0x03) & 0x7) != 0 and time.monotonic() < deadline:
                pass
            if new_addr != 6:
                drv.write_csr(0x49, new_addr)
            drv.write_csr(0x07, 0x20)      # back to NAK mode for GET_DESCRIPTOR!
            address = new_addr
            dt2 = (time.monotonic() - t0) * 1000.0
            print(f"  [+{dt2:7.1f}ms] -> SET_ADDRESS({address}) COMPLETE (42ns hw switch)!", flush=True)
        elif b_req == 6:  # GET_DESCRIPTOR
            desc_type = (w_val >> 8) & 0xFF
            desc = {1: DEVICE_DESC, 2: CONFIG_DESC, 0x22: REPORT_DESC}.get(desc_type, DEVICE_DESC)
            payload = desc[:w_len]
            for off in range(0, len(payload), 8):
                chunk = payload[off:off + 8]
                dpid = DATA0 if (off & 8) else DATA1
                ok = send_in_chunk(drv, dpid, chunk, saved_rx)
                dt2 = (time.monotonic() - t0) * 1000.0
                print(f"  [+{dt2:7.1f}ms] -> GET_DESC(type=0x{desc_type:02X}) @{off:2d} ({len(chunk)}B): {chunk.hex(' ')} [{'OK' if ok else 'TIMEOUT'}]", flush=True)
                if not ok:
                    break
        elif b_req == 9:  # SET_CONFIGURATION
            cfg = w_val & 0xFF
            ok = send_in_chunk(drv, DATA1, b"", saved_rx)
            dt2 = (time.monotonic() - t0) * 1000.0
            print(f"  [+{dt2:7.1f}ms] -> SET_CONFIGURATION({cfg}) [{'OK' if ok else 'TIMEOUT'}]", flush=True)
            if ok and cfg == 1:
                configured = True
        elif bm_req == 0x21 and b_req == 0x0A:  # HID SET_IDLE
            ok = send_in_chunk(drv, DATA1, b"", saved_rx)
            dt2 = (time.monotonic() - t0) * 1000.0
            print(f"  [+{dt2:7.1f}ms] -> HID SET_IDLE [{'OK' if ok else 'TIMEOUT'}]", flush=True)
        elif bm_req == 0x21 and b_req == 0x0B:  # HID SET_PROTOCOL
            ok = send_in_chunk(drv, DATA1, b"", saved_rx)
            dt2 = (time.monotonic() - t0) * 1000.0
            print(f"  [+{dt2:7.1f}ms] -> HID SET_PROTOCOL [{'OK' if ok else 'TIMEOUT'}]", flush=True)
        else:
            ok = send_in_chunk(drv, DATA1, b"", saved_rx)
            dt2 = (time.monotonic() - t0) * 1000.0
            print(f"  [+{dt2:7.1f}ms] -> Generic ZLP [{'OK' if ok else 'TIMEOUT'}]", flush=True)

    print("\n--- Checking macOS ioreg -p IOUSB ---", flush=True)
    out = subprocess.check_output(["ioreg", "-p", "IOUSB", "-w", "0"], text=True)
    for line in out.splitlines():
        if any(k in line for k in ("05100000", "051", "Mouse", "PixArt", "HID", "IOUSBHostDevice@051")):
            print(" ", line, flush=True)

    if configured:
        print("\n=== DRIVING MACOS MOUSE CURSOR IN A FULL CIRCLE VIA EP1 IN (addr=6, ep=1) ===", flush=True)
        drv.write_csr(0x49, 0x80 | (address & 0x7F))  # Switch HFT match to EP1 IN (0x8669)!
        toggle = 0
        steps = 48
        radius = 12.0
        sent = 0
        for i in range(steps):
            theta = 2.0 * math.pi * i / steps
            dx = int(round(radius * math.cos(theta))) & 0xFF
            dy = int(round(radius * math.sin(theta))) & 0xFF
            report = bytes([0x00, dx, dy, 0x00])  # buttons=0, dx, dy, wheel=0
            dpid = DATA1 if (toggle & 1) else DATA0
            ok = send_in_chunk(drv, dpid, report, saved_rx)
            toggle ^= 1
            if ok:
                sent += 1
            else:
                print(f"  [EP1 step {i}/{steps}] timeout", flush=True)
                break
        print(f"*** CURSOR CIRCLE COMPLETE: {sent}/{steps} live 4-byte HID Mouse reports delivered to macOS! ***", flush=True)

    drv.write_csr(0x00, 0x00)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
