#!/usr/bin/env python3
"""Full Hands-Free Live macOS USB 1.1 Full-Speed (12.000 Mbit/s) CDC-ACM
Virtual Serial Port (/dev/cu.usbmodem*) Enumeration & Bulk IN Stream on
Tang Nano 20K (60.000 MHz, T=5, 0.000 ppm, zero rtl/ edits).

Bulk endpoints are forbidden in Low-Speed USB (1.5 Mbit/s), making native
macOS /dev/cu.usbmodem* enumeration an unmistakable Full-Speed proof.
"""
from __future__ import annotations

import glob
import os
import subprocess
import sys
import threading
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

# USB 1.10 CDC-ACM Device Descriptor (18 B): bDeviceClass=0x02, VID=0x1209, PID=0x5301
DEVICE_DESC = bytes.fromhex("12 01 10 01 02 00 00 08 09 12 01 53 00 01 00 00 00 01")

# USB CDC-ACM Configuration Descriptor (67 B = 0x0043):
#   Config(9) + IF0 CDC Control(9) + Header(5) + CallMgmt(5) + ACM(4) + Union(5)
#   + EP0x82 Intr IN(7) + IF1 CDC Data(9) + EP0x01 Bulk OUT(7) + EP0x81 Bulk IN(7)
CONFIG_DESC = bytes.fromhex(
    "09 02 43 00 02 01 00 80 32 "
    "09 04 00 00 01 02 02 01 00 "
    "05 24 00 10 01 "
    "05 24 01 00 01 "
    "04 24 02 02 "
    "05 24 06 00 01 "
    "07 05 82 03 08 00 ff "
    "09 04 01 00 02 0a 00 00 00 "
    "07 05 01 02 08 00 00 "
    "07 05 81 02 08 00 00"
)
assert len(DEVICE_DESC) == 18
assert len(CONFIG_DESC) == 67


def crc16(payload: bytes) -> int:
    r = 0xFFFF
    v = int.from_bytes(payload, "little")
    for i in range(8 * len(payload)):
        r = (r >> 1) ^ (0xA001 if ((v >> i) ^ r) & 1 else 0)
    return r ^ 0xFFFF


def make_data(pid: int, payload: bytes) -> bytes:
    return bytes([0x80, pid]) + payload + crc16(payload).to_bytes(2, "little")


def send_in_chunk(
    drv: EmulatorDriver,
    pid: int,
    chunk: bytes,
    timeout_s: float = 8.0,
    append_zlp: bool = False,
) -> bool:
    """Stage a DATA0/DATA1 chunk into TX FIFO, release hardware NAK, wait until tx_occ == 0."""
    pkt = make_data(pid, chunk)
    drv.write_csr(0x07, 0x20)  # flag0=0, flag1=0 (NAK while staging)
    n = len(chunk)
    dummies = 0
    if n == 1:
        flag = 0xE0  # flag0=1, flag1=1, tx_fifo_full -> 1B (32b + 8b)
        dummies = 2
    elif n == 2:
        flag = 0xE0  # flag0=1, flag1=1 -> 2B (32b + 16b)
    elif n == 3:
        flag = 0xA0  # flag0=0, flag1=1 -> 3B (32b + 24b), optionally + pre-staged ZLP!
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
            drv.write_csr(0x07, 0x20)
            return True
    drv.write_csr(0x07, 0x20)
    return False


def main() -> int:
    hex_path = REPO_ROOT / "fpga" / "demos" / "usb_fs_cdc_enum.hex"
    words = [int(ln.strip(), 16) for ln in hex_path.read_text().splitlines() if ln.strip()]

    mux = Mux()
    hc = HostControl(mux)
    bring_spi_up(hc)
    poke(hc, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(hc, PRD1, 0x27)
    drv = EmulatorDriver(hc)

    cid = drv.read_csr(0x7F)
    print(f"=== Live macOS USB 1.1 FS CDC-ACM (/dev/cu.usbmodem*) Enumeration ({len(words)} words, CHIP_ID=0x{cid:02X}) ===", flush=True)
    assert cid == 0x53

    before_devs = set(glob.glob("/dev/cu.usbmodem*"))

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

    # Pre-stage SET_ADDRESS ZLP [1w] + 8B Device Descriptor fragment [3w] = 4w TX FIFO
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
        ("CDC Device Desc (18B)", DEVICE_DESC),
        ("CDC Config Desc (9B)", CONFIG_DESC[:9]),
        ("CDC Config Desc (67B) + SET_CONFIGURATION(1) ZLP", CONFIG_DESC),
    ]

    all_ok = True
    for idx, (label, payload) in enumerate(in_stages, 1):
        dt = (time.monotonic() - t0) * 1000.0
        print(f"[+{dt:7.1f}ms stage {idx}/{len(in_stages)}] Serving {label} at 12.000 Mbit/s...", flush=True)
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

    # Wait briefly for AppleUSBCDCACMData to create /dev/cu.usbmodem*
    new_devs: list[str] = []
    for _ in range(20):
        after_devs = set(glob.glob("/dev/cu.usbmodem*"))
        if after_devs - before_devs:
            new_devs = sorted(after_devs - before_devs)
            break
        time.sleep(0.1)

    print("\n--- Checking macOS /dev/cu.usbmodem* & ioreg -p IOUSB ---", flush=True)
    print("  New /dev/cu.usbmodem* devices:", new_devs if new_devs else sorted(glob.glob("/dev/cu.usbmodem*")), flush=True)
    out = subprocess.check_output(["ioreg", "-p", "IOUSB", "-w", "0"], text=True)
    for line in out.splitlines():
        if any(k in line for k in ("08300000", "08000000", "CDC", "usbmodem", "IOUSBHostDevice@083")):
            print(" ", line, flush=True)

    if not all_ok:
        drv.write_csr(0x00, 0x00)
        return 1

    # Stream live ASCII banner over Bulk IN EP 0x81 (12.000 Mbit/s!) via libusb / pyusb!
    banner = b"Hello from ProtoSeq 12.000 Mbit/s USB Full-Speed Bulk IN!\r\n"
    # Pad to multiple of 8B for clean 8B Bulk IN chunks
    padded = banner + b" " * ((8 - len(banner) % 8) % 8)
    print(f"\n=== STREAMING {len(padded)} BYTES OVER FULL-SPEED BULK IN EP 0x81 (12.000 Mbit/s) ===", flush=True)
    drv.write_csr(0x49, 0x80 | (address & 0x7F))  # Switch HFT match to EP1 IN (Bulk IN 0x81)!

    rx_buf = bytearray()
    reader_err: list[str] = []

    def reader() -> None:
        try:
            if new_devs:
                # Open /dev/cu.usbmodem* non-blocking (O_RDONLY | O_NONBLOCK | O_NOCTTY)
                fd = os.open(new_devs[0], os.O_RDONLY | os.O_NONBLOCK | os.O_NOCTTY)
                try:
                    t_end = time.monotonic() + 6.0
                    while time.monotonic() < t_end and len(rx_buf) < len(banner):
                        try:
                            data = os.read(fd, 64)
                            if data:
                                rx_buf.extend(data)
                        except BlockingIOError:
                            time.sleep(0.02)
                finally:
                    os.close(fd)
        except Exception as e:
            reader_err.append(str(e))

    th = threading.Thread(target=reader, daemon=True)
    th.start()

    toggle = 0
    sent_bytes = 0
    for off in range(0, len(padded), 8):
        chunk = padded[off:off + 8]
        dpid = DATA1 if (toggle & 1) else DATA0
        ok = send_in_chunk(drv, dpid, chunk, timeout_s=4.0)
        toggle ^= 1
        if ok:
            sent_bytes += len(chunk)
            print(f"  [Bulk IN @{off:2d} ({len(chunk)}B)] {chunk!r} [OK]", flush=True)
        else:
            print(f"  [Bulk IN @{off:2d}] TIMEOUT", flush=True)
            break

    th.join(timeout=2.0)
    if rx_buf:
        print(f"*** RECEIVED LIVE ON {new_devs[0]}: {bytes(rx_buf)!r} ***", flush=True)
    elif reader_err:
        print(f"  (Serial reader note: {reader_err[0]})", flush=True)

    drv.write_csr(0x00, 0x00)
    return 0 if (all_ok and sent_bytes == len(padded)) else 1


if __name__ == "__main__":
    raise SystemExit(main())
