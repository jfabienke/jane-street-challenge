#!/usr/bin/env python3
"""Full Hands-Free Live macOS USB 1.1 Full-Speed (12.000 Mbit/s) HID Boot Keyboard
Enumeration & Live Keystroke Typing on Tang Nano 20K (60.000 MHz, T=5, 0.000 ppm,
zero rtl/ edits).
"""
from __future__ import annotations

import argparse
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
T = 5  # 60.000 MHz / 12.000 Mbit/s (0.000 ppm, exact Tiny Tapeout ASIC clock)
LBL_LISTEN_PC = 33

# USB 1.10 HID Boot Keyboard Device Descriptor (18 B): VID=0x1209, PID=0x5302
DEVICE_DESC = bytes.fromhex("12 01 10 01 00 00 00 08 09 12 02 53 00 01 00 00 00 01")

# USB HID Boot Keyboard Configuration Descriptor (34 B = 0x0022):
#   Config(9) + IF0 HID Boot Keyboard(9: 0x03/0x01/0x01) + HID Desc(9: ReportLen=48)
#   + EP 0x81 Interrupt IN(7: 8B, bInterval=10ms)
CONFIG_DESC = bytes.fromhex(
    "09 02 22 00 01 01 00 80 32 "
    "09 04 00 00 01 03 01 01 00 "
    "09 21 11 01 00 01 22 30 00 "
    "07 05 81 03 08 00 0a"
)

# Standard USB HID 1.11 Boot Keyboard Report Descriptor (48 B = 6 x 8 B, zero odd tail):
#   8-bit Modifier + 8-bit Reserved + 6 x 8-bit Keycode Array
REPORT_DESC = bytes.fromhex(
    "05 01 09 06 a1 01 "
    "05 07 19 e0 29 e7 15 00 25 01 75 01 95 08 81 02 "
    "95 01 75 08 81 01 "
    "95 06 75 08 16 00 00 26 65 00 05 07 19 00 2a 65 00 81 00 "
    "c0"
)
assert len(DEVICE_DESC) == 18
assert len(CONFIG_DESC) == 34
assert len(REPORT_DESC) == 48

# Minimal ASCII -> (HID modifier, HID usage) map for Boot Keyboard typing
HID_MOD_LSHIFT = 0x02
ASCII_TO_HID: dict[str, tuple[int, int]] = {
    " ": (0, 0x2C),
    "!": (HID_MOD_LSHIFT, 0x1E),
    ".": (0, 0x37),
    "-": (0, 0x2D),
    "/": (0, 0x38),
    "0": (0, 0x27),
}
for i, ch in enumerate("123456789"):
    ASCII_TO_HID[ch] = (0, 0x1E + i)
for i, ch in enumerate("abcdefghijklmnopqrstuvwxyz"):
    ASCII_TO_HID[ch] = (0, 0x04 + i)
    ASCII_TO_HID[ch.upper()] = (HID_MOD_LSHIFT, 0x04 + i)


def crc16(payload: bytes) -> int:
    r = 0xFFFF
    v = int.from_bytes(payload, "little")
    for i in range(8 * len(payload)):
        r = (r >> 1) ^ (0xA001 if ((v >> i) ^ r) & 1 else 0)
    return r ^ 0xFFFF


def make_data(pid: int, payload: bytes) -> bytes:
    return bytes([0x80, pid]) + payload + crc16(payload).to_bytes(2, "little")


def patch_auto_addr(words: list[int], addr: int) -> list[int]:
    """Patch the single `csr_write 0x49, <addr>` instruction in usb_fs_enum.hex."""
    out = list(words)
    patched = 0
    for pc, w in enumerate(out):
        if (w & 0xFFFF) == 0x00C9 and ((w >> 48) & 0xFF) == 0xC0 and pc > 150:
            out[pc] = (w & ~(0xFF << 56)) | ((addr & 0x7F) << 56)
            patched += 1
    assert patched == 1, f"Expected 1 csr_write 0x49 instruction, found {patched}"
    return out


def send_in_chunk(
    drv: EmulatorDriver,
    pid: int,
    chunk: bytes,
    timeout_s: float = 8.0,
    append_zlp: bool = False,
) -> bool:
    pkt = make_data(pid, chunk)
    drv.write_csr(0x07, 0x20)  # flag0=0 (NAK while staging)
    n = len(chunk)
    dummies = 0
    if n == 1:
        flag = 0xE0  # 1B tail (32b + 8b)
        dummies = 2
    elif n == 2:
        flag = 0xE0  # 2B tail (32b + 16b), optionally + pre-staged ZLP
    elif n == 0:
        drv.write_csr(0x10, 0x01)
        drv.write_csr(0x11, 0x00)
        flag = 0x60
    else:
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
    drv.write_csr(0x07, flag)
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if (drv.read_csr(0x03) & 0x7) == 0:
            drv.write_csr(0x07, 0x20)
            return True
    drv.write_csr(0x07, 0x20)
    return False


def main() -> int:
    ap = argparse.ArgumentParser(description="Live macOS 12 Mbit/s USB FS HID Boot Keyboard demo")
    ap.add_argument("--addr", type=int, default=51, help="Expected macOS USB address (default: 51)")
    ap.add_argument("--text", default="ProtoSeq 12Mbps!", help="Text to type over HID EP1 IN (no Enter)")
    args = ap.parse_args()

    hex_path = REPO_ROOT / "fpga" / "demos" / "usb_fs_enum.hex"
    words = [int(ln.strip(), 16) for ln in hex_path.read_text().splitlines() if ln.strip()]
    words = patch_auto_addr(words, args.addr)

    mux = Mux()
    hc = HostControl(mux)
    bring_spi_up(hc)
    poke(hc, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(hc, PRD1, 0x27)
    drv = EmulatorDriver(hc)

    cid = drv.read_csr(0x7F)
    print(f"=== Live macOS USB 1.1 FS HID Boot Keyboard (12.000 Mbit/s, addr={args.addr}, {len(words)} words, CHIP_ID=0x{cid:02X}) ===", flush=True)
    assert cid == 0x53

    drv.reset_to_known_state()
    for pc, w in enumerate(words):
        drv.write_sram_word(pc, w)

    drv.write_csr(0x08, T)
    drv.write_csr(0x09, 0)
    drv.write_csr(0x0B, T)
    drv.write_csr(0x0C, 0)
    drv.write_csr(0x0E, T // 2)
    drv.write_csr(0x04, 0x10)
    drv.write_csr(0x06, LBL_LISTEN_PC)
    assert drv.read_csr(0x06) == LBL_LISTEN_PC
    drv.write_csr(0x49, 0)

    # Pre-stage SET_ADDRESS ZLP [1w] + 8B Device Desc fragment [3w] = 4w TX FIFO
    drv.write_csr(0x10, 0x01)
    drv.write_csr(0x11, 0x00)
    drv.write_csr(0x02, 0x01)
    drv.write_tx_word(int.from_bytes(make_data(DATA1, b""), "little"))
    pkt8 = make_data(DATA1, DEVICE_DESC[:8])
    for i in range(0, len(pkt8), 4):
        drv.write_tx_word(int.from_bytes(pkt8[i:i + 4], "little"))
    drv.write_csr(0x02, 0x03)
    drv.write_csr(0x07, 0x60)
    while ((drv.read_csr(0x03) >> 3) & 0x7) > 0:
        drv.read_rx_word()
    drv.write_csr(0x00, 0x01)

    print("Pulsed 348 ms SE0 disconnect (SET_ADDRESS ZLP + 8B Device Desc pre-staged!) -> waiting for macOS FS bus...", flush=True)

    deadline = time.monotonic() + 8.0
    address = 0
    while time.monotonic() < deadline:
        address = drv.read_csr(0x49)
        if address != 0 and (drv.read_csr(0x03) & 0x7) == 0:
            break
    if address == 0 or (drv.read_csr(0x03) & 0x7) != 0:
        print(f"Timeout waiting for SET_ADDRESS+8B (addr={address}, tx_occ={drv.read_csr(0x03)&7}).", flush=True)
        drv.write_csr(0x00, 0x00)
        return 1

    t0 = time.monotonic()
    drv.write_csr(0x07, 0x20)
    print(f"[+    0.0ms] -> HW SET_ADDRESS({address}) + 8B Device Desc fragment COMPLETE (12.000 Mbit/s)!", flush=True)

    in_stages: list[tuple[str, bytes]] = [
        ("Keyboard Device Desc (18B)", DEVICE_DESC),
        ("Keyboard Config Desc (9B)", CONFIG_DESC[:9]),
        ("Keyboard Config Desc (34B) + SET_CONFIGURATION(1) ZLP", CONFIG_DESC),
        ("HID SET_IDLE ZLP", b""),
        ("HID Boot Keyboard Report Desc (48B)", REPORT_DESC),
    ]

    all_ok = True
    for idx, (label, payload) in enumerate(in_stages, 1):
        dt = (time.monotonic() - t0) * 1000.0
        print(f"[+{dt:7.1f}ms stage {idx}/{len(in_stages)}] Serving {label} at 12.000 Mbit/s...", flush=True)
        if len(payload) == 0:
            ok = send_in_chunk(drv, DATA1, b"")
            dt2 = (time.monotonic() - t0) * 1000.0
            print(f"  [+{dt2:7.1f}ms] -> ZLP [{'OK' if ok else 'TIMEOUT'}]", flush=True)
            if not ok:
                all_ok = False
                break
        else:
            for off in range(0, len(payload), 8):
                chunk = payload[off:off + 8]
                dpid = DATA0 if (off & 8) else DATA1
                pre_zlp = ("SET_CONFIGURATION" in label) and (off + 8 >= len(payload))
                ok = send_in_chunk(drv, dpid, chunk, append_zlp=pre_zlp)
                dt2 = (time.monotonic() - t0) * 1000.0
                suffix = " + pre-staged SET_CONFIG ZLP" if pre_zlp else ""
                print(f"  [+{dt2:7.1f}ms] -> {label} @{off:2d} ({len(chunk)}B): {chunk.hex(' ')}{suffix} [{'OK' if ok else 'TIMEOUT'}]", flush=True)
                if not ok:
                    all_ok = False
                    break
            if not all_ok:
                break

    print("\n--- Checking macOS ioreg -p IOUSB -l ---", flush=True)
    out = subprocess.check_output(["ioreg", "-p", "IOUSB", "-l", "-w", "0"], text=True)
    in_dev = False
    for line in out.splitlines():
        if "IOUSBHostDevice@08300000" in line:
            in_dev = True
        if in_dev:
            if any(k in line for k in (
                "IOUSBHostDevice@08300000", "idVendor", "idProduct", "UsbLinkSpeed",
                "USB Address", "bDeviceClass", "bMaxPacketSize0", "bcdUSB",
                "bInterfaceClass", "bInterfaceSubClass", "bInterfaceProtocol",
                "IOUSBHostHIDDevice", "Transport", "Product",
            )):
                print(" ", line.strip(), flush=True)
            if "+-o " in line and "08300000" not in line and "IOUSBHostInterface" not in line and "IOUSBHostHIDDevice" not in line and "AppleUser" not in line and "IOHID" not in line:
                in_dev = False

    if not all_ok:
        drv.write_csr(0x00, 0x00)
        return 1

    print(f"\n=== TYPING {args.text!r} VIA FS HID KEYBOARD EP 0x81 (12.000 Mbit/s!) ===", flush=True)
    drv.write_csr(0x49, 0x80 | (address & 0x7F))  # Switch HFT match to EP1 IN (0x81)!
    toggle = 0
    sent_reports = 0
    total_reports = 0
    for ch in args.text:
        if ch not in ASCII_TO_HID:
            continue
        mod, usage = ASCII_TO_HID[ch]
        for rep in (bytes([mod, 0, usage, 0, 0, 0, 0, 0]), bytes(8)):
            total_reports += 1
            dpid = DATA1 if (toggle & 1) else DATA0
            ok = send_in_chunk(drv, dpid, rep, timeout_s=4.0)
            toggle ^= 1
            if ok:
                sent_reports += 1
            else:
                print(f"  [EP1 key {ch!r}] TIMEOUT", flush=True)
                drv.write_csr(0x00, 0x00)
                return 1
    print(f"*** FS HID KEYBOARD COMPLETE: {sent_reports}/{total_reports} live 8-byte key reports delivered ({args.text!r}) at 12.000 Mbit/s! ***", flush=True)

    drv.write_csr(0x00, 0x00)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
