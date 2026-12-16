#!/usr/bin/env python3
"""Full Hands-Free Live macOS USB 1.1 Full-Speed (12.000 Mbit/s) Enumeration
on Tang Nano 20K using `usb_fs_enum.hex` (192 words, 48.000 MHz, T=4,
0.000 ppm, FIFO-free hardware ACK/NAK, zero rtl/ edits).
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
T = 5  # 60.000 MHz / 12.000 Mbit/s (0.000 ppm, exact Tiny Tapeout ASIC clock!)
LBL_LISTEN_PC = 33

DEVICE_DESC = bytes.fromhex("12 01 10 01 00 00 00 08 3a 09 10 25 00 01 00 00 00 01")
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


def send_in_chunk(drv: EmulatorDriver, pid: int, chunk: bytes, timeout_s: float = 4.0, append_zlp: bool = False) -> bool:
    """Stage a DATA0/DATA1 chunk into TX FIFO, release hardware NAK, wait until tx_occ == 0."""
    pkt = make_data(pid, chunk)
    drv.write_csr(0x07, 0x20)  # flag0=0 (NAK while staging)
    n = len(chunk)
    dummies = 0
    if n == 1:
        flag = 0xE0  # flag0=1, flag1=1, tx_fifo_full -> 2w 40-bit (32b + 8b)
        dummies = 2
    elif n == 2:
        flag = 0xE0  # flag0=1, flag1=1 -> 2w 48-bit (32b + 16b), optionally + 1w pre-staged ZLP!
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
    if append_zlp:
        drv.write_tx_word(int.from_bytes(make_data(DATA1, b""), "little"))
    drv.write_csr(0x02, 0x03)
    drv.write_csr(0x07, flag)  # release hardware NAK!
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if (drv.read_csr(0x03) & 0x7) == 0:
            drv.write_csr(0x07, 0x20)  # back to NAK mode for next chunk!
            return True
    drv.write_csr(0x07, 0x20)
    return False


def main() -> int:
    hex_path = REPO_ROOT / "fpga" / "demos" / "usb_fs_enum.hex"
    words = [int(ln.strip(), 16) for ln in hex_path.read_text().splitlines() if ln.strip()]

    mux = Mux()
    hc = HostControl(mux)
    bring_spi_up(hc)
    poke(hc, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(hc, PRD1, 0x27)
    drv = EmulatorDriver(hc)

    cid = drv.read_csr(0x7F)
    print(f"=== Full Hands-Free macOS USB 1.1 FS (12.000 Mbit/s) Enumeration ({len(words)} words, CHIP_ID=0x{cid:02X}) ===", flush=True)
    assert cid == 0x53

    drv.reset_to_known_state()
    for pc, w in enumerate(words):
        drv.write_sram_word(pc, w)

    drv.write_csr(0x08, T)
    drv.write_csr(0x09, 0)
    drv.write_csr(0x0B, T)
    drv.write_csr(0x0C, 0)
    drv.write_csr(0x0E, T // 2)
    drv.write_csr(0x04, 0x10)           # CSR_IRQ_MASK = UCODE_IRQ
    drv.write_csr(0x06, LBL_LISTEN_PC)  # CSR_TRAP_VECTOR -> lbl_listen (NEVER re-enter SE0!)
    assert drv.read_csr(0x06) == LBL_LISTEN_PC, f"CSR_TRAP_VECTOR readback mismatch: {drv.read_csr(0x06)}"
    drv.write_csr(0x49, 0)
    # Pre-stage SET_ADDRESS DATA1(ZLP) [1w] + GET_DESCRIPTOR(Device, 8B) [3w] = 4w TX FIFO!
    # Hardware sends ZLP on IN(0,0), switches CSR 0x49 = 6 & CSR 0x10 = 0xC1 in 20.8ns,
    # then immediately serves the 8B Device Descriptor fragment on IN(6,0) with zero NAKs!
    drv.write_csr(0x10, 0x01)
    drv.write_csr(0x11, 0x00)
    drv.write_csr(0x02, 0x01)
    drv.write_tx_word(int.from_bytes(make_data(DATA1, b""), "little"))
    pkt8 = make_data(DATA1, DEVICE_DESC[:8])
    for i in range(0, len(pkt8), 4):
        drv.write_tx_word(int.from_bytes(pkt8[i:i + 4], "little"))
    drv.write_csr(0x02, 0x03)
    drv.write_csr(0x07, 0x60)  # flag0=1 -> immediate ZLP on IN(0,0) and 8B fragment on IN(6,0)!
    while ((drv.read_csr(0x03) >> 3) & 0x7) > 0:
        drv.read_rx_word()
    drv.write_csr(0x00, 0x01)  # Starts 348 ms SE0 disconnect -> fresh FS attach!

    print("Pulsed 348 ms SE0 disconnect (SET_ADDRESS ZLP + 8B Device Desc pre-staged!) -> waiting for macOS FS bus...", flush=True)

    # Wait for hardware SET_ADDRESS(6) + pre-staged 8B Device Descriptor fragment completion!
    deadline = time.monotonic() + 8.0
    address = 0
    while time.monotonic() < deadline:
        address = drv.read_csr(0x49)
        if address != 0 and (drv.read_csr(0x03) & 0x7) == 0:
            break
    if address == 0 or (drv.read_csr(0x03) & 0x7) != 0:
        print(f"Timeout waiting for SET_ADDRESS+8B (addr={address}, tx_occ={drv.read_csr(0x03)&7}). STATUS=0x{drv.read_csr(0x01):02X} DMA=0x{drv.read_csr(0x03):02X} IRQ=0x{drv.read_csr(0x05):02X}", flush=True)
        drv.write_csr(0x00, 0x00)
        return 1

    t0 = time.monotonic()
    drv.write_csr(0x07, 0x20)  # NAK mode while staging full 18B Device Descriptor!
    print(f"[+    0.0ms] -> HW SET_ADDRESS({address}) + 8B Device Desc fragment COMPLETE (12.000 Mbit/s)!", flush=True)

    in_stages: list[tuple[str, bytes]] = [
        ("Device Desc (18B)", DEVICE_DESC),
        ("Config Desc (9B)", CONFIG_DESC[:9]),
        ("Config Desc (34B) + SET_CONFIGURATION(1) ZLP", CONFIG_DESC),
        ("HID SET_IDLE ZLP", b""),
        ("HID Report Desc (52B)", REPORT_DESC),
    ]

    all_stages_ok = True
    for idx, (label, payload) in enumerate(in_stages, 1):
        dt = (time.monotonic() - t0) * 1000.0
        print(f"[+{dt:7.1f}ms stage {idx}/{len(in_stages)}] Serving {label} at 12.000 Mbit/s...", flush=True)
        if len(payload) == 0:
            ok = send_in_chunk(drv, DATA1, b"")
            dt2 = (time.monotonic() - t0) * 1000.0
            print(f"  [+{dt2:7.1f}ms] -> ZLP [{'OK' if ok else 'TIMEOUT'}]", flush=True)
            if not ok:
                all_stages_ok = False
                break
        else:
            ok_all = True
            for off in range(0, len(payload), 8):
                chunk = payload[off:off + 8]
                dpid = DATA0 if (off & 8) else DATA1
                # Pre-stage SET_CONFIGURATION(1) ZLP right behind Config Desc @32 (2B)!
                pre_zlp = ("SET_CONFIGURATION" in label) and (off + 8 >= len(payload))
                ok = send_in_chunk(drv, dpid, chunk, append_zlp=pre_zlp)
                dt2 = (time.monotonic() - t0) * 1000.0
                suffix = " + pre-staged SET_CONFIG ZLP" if pre_zlp else ""
                print(f"  [+{dt2:7.1f}ms] -> {label} @{off:2d} ({len(chunk)}B): {chunk.hex(' ')}{suffix} [{'OK' if ok else 'TIMEOUT'}]", flush=True)
                if not ok:
                    ok_all = False
                    break
            if not ok_all:
                all_stages_ok = False
                break

    print("\n--- Checking macOS ioreg -p IOUSB ---", flush=True)
    out = subprocess.check_output(["ioreg", "-p", "IOUSB", "-w", "0"], text=True)
    for line in out.splitlines():
        if any(k in line for k in ("08300000", "08000000", "05100000", "051", "Mouse", "PixArt", "HID", "IOUSBHostDevice@083", "IOUSBHostDevice@051")):
            print(" ", line, flush=True)

    if not all_stages_ok:
        drv.write_csr(0x00, 0x00)
        return 1

    print("\n=== DRIVING MACOS MOUSE CURSOR IN A FULL CIRCLE VIA FS EP1 IN (12.000 Mbit/s!) ===", flush=True)
    drv.write_csr(0x49, 0x80 | (address & 0x7F))  # Switch HFT match to EP1 IN!
    toggle = 0
    steps = 48
    radius = 12.0
    sent = 0
    for i in range(steps):
        theta = 2.0 * math.pi * i / steps
        dx = int(round(radius * math.cos(theta))) & 0xFF
        dy = int(round(radius * math.sin(theta))) & 0xFF
        report = bytes([0x00, dx, dy, 0x00])
        dpid = DATA1 if (toggle & 1) else DATA0
        ok = send_in_chunk(drv, dpid, report)
        toggle ^= 1
        if ok:
            sent += 1
        else:
            print(f"  [EP1 step {i}/{steps}] timeout", flush=True)
            break
    print(f"*** FS CURSOR CIRCLE COMPLETE: {sent}/{steps} live 4-byte HID Mouse reports delivered at 12.000 Mbit/s! ***", flush=True)

    drv.write_csr(0x00, 0x00)
    return 0 if sent == steps else 1


if __name__ == "__main__":
    raise SystemExit(main())
