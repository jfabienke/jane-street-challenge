#!/usr/bin/env python3
"""Full Hands-Free Live macOS USB 1.1 Full-Speed (12.000 Mbit/s) Mass Storage Class
(MSC — Bulk-Only Transport / SCSI Transparent) Enumeration & Bulk EP01/EP81 Probe
on Tang Nano 20K (60.000 MHz, T=5, 0.000 ppm, zero rtl/ edits).
"""
from __future__ import annotations

import argparse
import os
import re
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

# USB 1.10 Mass Storage Class Device Descriptor (18 B): VID=0x1209, PID=0x5303
DEVICE_DESC = bytes.fromhex("12 01 10 01 00 00 00 08 09 12 03 53 00 01 00 00 00 01")

# USB Mass Storage Bulk-Only Transport Configuration Descriptor (32 B = 0x0020 = 4 x 8 B):
#   Config(9)
#   + IF0 Mass Storage(9: class=0x08, subclass=0x06 SCSI Transparent, proto=0x50 Bulk-Only, 2 EPs)
#   + EP 0x01 Bulk OUT(7: wMaxPacketSize=8)
#   + EP 0x81 Bulk IN (7: wMaxPacketSize=8)
CONFIG_DESC = bytes.fromhex(
    "09 02 20 00 01 01 00 80 32 "
    "09 04 00 00 02 08 06 50 00 "
    "07 05 01 02 08 00 00 "
    "07 05 81 02 08 00 00"
)
assert len(DEVICE_DESC) == 18
assert len(CONFIG_DESC) == 32

# Standard 36-byte SCSI INQUIRY response ("PROTOSEQ" / "FS RAMDISK 12M  " / "1.00")
SCSI_INQUIRY = (
    bytes([0x00, 0x80, 0x02, 0x02, 31, 0x00, 0x00, 0x00])
    + b"PROTOSEQ"
    + b"FS RAMDISK 12M  "
    + b"1.00"
)
assert len(SCSI_INQUIRY) == 36


def crc16(payload: bytes) -> int:
    r = 0xFFFF
    v = int.from_bytes(payload, "little")
    for i in range(8 * len(payload)):
        r = (r >> 1) ^ (0xA001 if ((v >> i) ^ r) & 1 else 0)
    return r ^ 0xFFFF


def make_data(pid: int, payload: bytes) -> bytes:
    return bytes([0x80, pid]) + payload + crc16(payload).to_bytes(2, "little")


def patch_auto_addr(words: list[int], addr: int) -> list[int]:
    """Patch the single `csr_write 0x49, <addr>` instruction in usb_fs_msc_enum.hex."""
    out = list(words)
    patched = 0
    for pc, w in enumerate(out):
        if (w & 0xFFFF) == 0x00C9 and ((w >> 48) & 0xFF) == 0xC0 and pc > 150:
            out[pc] = (w & ~(0xFF << 56)) | ((addr & 0x7F) << 56)
            patched += 1
    assert patched == 1, f"Expected 1 csr_write 0x49 instruction, found {patched}"
    return out


def detect_next_addr(default_addr: int = 62) -> int:
    """Inspect recent macOS kernel USB logs on 08300000 to predict the next address."""
    try:
        out = subprocess.check_output(
            [
                "/usr/bin/log", "show", "--last", "10m",
                "--predicate", 'eventMessage CONTAINS "08300000"',
                "--style", "compact",
            ],
            text=True,
            stderr=subprocess.DEVNULL,
        )
        matches = re.findall(r"device (\d+) \(IOUSBHostDevice@08300000\)", out)
        if matches:
            return int(matches[-1]) + 1
    except Exception:
        pass
    return default_addr


def send_in_chunk(
    drv: EmulatorDriver,
    pid: int,
    payload: bytes,
    timeout_s: float = 2.0,
    append_zlp: bool = False,
) -> bool:
    pkt = make_data(pid, payload)
    drv.write_csr(0x07, 0x20)  # host_flag0=0, host_flag1=0
    drv.write_csr(0x02, 0x01)  # clear TX FIFO
    if len(payload) == 1:
        # 1B tail (40b = 32b + 8b): host_flag1=1 + tx_fifo_full (2 real + 2 dummy)
        drv.write_csr(0x10, 0x41)
        drv.write_csr(0x11, 0x00)
        for i in range(0, len(pkt), 4):
            drv.write_tx_word(int.from_bytes(pkt[i:i + 4], "little"))
        drv.write_tx_word(0)
        drv.write_tx_word(0)
        drv.write_csr(0x07, 0xE0)  # host_flag0=1, host_flag1=1
    elif len(payload) == 2:
        # 2B tail (48b = 32b + 16b): host_flag1=1 + 2 words
        drv.write_csr(0x10, 0x41)
        drv.write_csr(0x11, 0x00)
        for i in range(0, len(pkt), 4):
            drv.write_tx_word(int.from_bytes(pkt[i:i + 4], "little"))
        drv.write_csr(0x07, 0xE0)  # host_flag0=1, host_flag1=1
    elif len(payload) == 0:
        drv.write_csr(0x10, 0x01)
        drv.write_csr(0x11, 0x00)
        drv.write_tx_word(int.from_bytes(pkt, "little"))
        drv.write_csr(0x07, 0x60)  # host_flag0=1, host_flag1=0
    elif len(payload) in (4, 8):
        if append_zlp:
            # 3w (8B Config @24) + 1w (SET_CONFIGURATION(1) ZLP) = 4w TX FIFO!
            # host_flag0=0, host_flag1=1 (0xA0) -> lbl_send_8b_keep1 (manual 3w + 1w ZLP!)
            drv.write_csr(0x10, 0x41)
            drv.write_csr(0x11, 0x00)
            for i in range(0, len(pkt), 4):
                drv.write_tx_word(int.from_bytes(pkt[i:i + 4], "little"))
            drv.write_tx_word(int.from_bytes(make_data(DATA1, b""), "little"))
            drv.write_csr(0x07, 0xA0)  # host_flag0=0, host_flag1=1
        else:
            drv.write_csr(0x10, 0xC1)
            drv.write_csr(0x11, 0x00)
            for i in range(0, len(pkt), 4):
                drv.write_tx_word(int.from_bytes(pkt[i:i + 4], "little"))
            drv.write_csr(0x07, 0x60)  # host_flag0=1, host_flag1=0
    else:
        raise ValueError(f"Unsupported payload len {len(payload)}")

    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if (drv.read_csr(0x03) & 0x7) == 0:
            return True
    return False


def main() -> int:
    ap = argparse.ArgumentParser(description="Live macOS 12.000 Mbit/s USB 1.1 FS Mass Storage Class (MSC)")
    ap.add_argument("--addr", type=int, default=None, help="Expected macOS USB address (auto-detected if omitted)")
    ap.add_argument("--hold-s", type=float, default=2.0, help="Seconds to keep MSC attached for inspection")
    args = ap.parse_args()

    addr = args.addr if args.addr is not None else detect_next_addr(62)

    hex_path = REPO_ROOT / "fpga/demos/usb_fs_msc_enum.hex"
    words = [int(line.strip(), 16) for line in hex_path.read_text().splitlines() if line.strip()]
    words = patch_auto_addr(words, addr)

    mux = Mux()
    hc = HostControl(mux)
    bring_spi_up(hc)
    poke(hc, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(hc, PRD1, 0x27)
    drv = EmulatorDriver(hc)

    cid = drv.read_csr(0x7F)
    print(f"=== Live macOS USB 1.1 FS Mass Storage Class / MSC (12.000 Mbit/s, addr={addr}, {len(words)} words, CHIP_ID=0x{cid:02X}) ===", flush=True)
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
        ("MSC Device Desc (18B)", DEVICE_DESC),
        ("MSC Config Desc (9B)", CONFIG_DESC[:9]),
        ("MSC Config Desc (32B: 0x08/0x06/0x50 + EP01/EP81) + SET_CONFIGURATION(1) ZLP", CONFIG_DESC),
        ("MSC GET_MAX_LUN (1B = 0x00)", b"\x00"),
    ]

    all_ok = True
    for idx, (label, payload) in enumerate(in_stages, 1):
        dt = (time.monotonic() - t0) * 1000.0
        print(f"[+{dt:7.1f}ms stage {idx}/{len(in_stages)}] Serving {label} at 12.000 Mbit/s...", flush=True)
        for off in range(0, len(payload), 8):
            chunk = payload[off:off + 8]
            dpid = DATA0 if (off & 8) else DATA1
            pre_zlp = ("SET_CONFIGURATION" in label) and (off + 8 >= len(payload))
            ok = send_in_chunk(drv, dpid, chunk, timeout_s=5.0, append_zlp=pre_zlp)
            dt2 = (time.monotonic() - t0) * 1000.0
            suffix = " + pre-staged SET_CONFIG ZLP" if pre_zlp else ""
            print(f"  [+{dt2:7.1f}ms] -> {label} @{off:2d} ({len(chunk)}B): {chunk.hex(' ')}{suffix} [{'OK' if ok else 'TIMEOUT'}]", flush=True)
            if not ok:
                all_ok = False
                break
        if not all_ok:
            break

    if not all_ok:
        drv.write_csr(0x00, 0x00)
        return 1

    # Switch HFT to EP1 (0x01 Bulk OUT + 0x81 Bulk IN) and set host_flag0=0 so Bulk OUT CBWs are ACKed!
    drv.write_csr(0x07, 0x20)
    drv.write_csr(0x49, 0x80 | (address & 0x7F))

    print("\n--- Checking macOS ioreg -p IOUSB -l ---", flush=True)
    out = subprocess.check_output(["ioreg", "-p", "IOUSB", "-l", "-w", "0"], text=True)
    in_dev = False
    for line in out.splitlines():
        if "IOUSBHostDevice@08300000" in line:
            in_dev = True
        if in_dev:
            if any(k in line for k in (
                "IOUSBHostDevice@08300000", "IOUSBHostInterface", "IOUSBMassStorage",
                "idVendor", "idProduct", "UsbLinkSpeed", "USB Address",
                "bDeviceClass", "bMaxPacketSize0", "bcdUSB",
                "bInterfaceClass", "bInterfaceSubClass", "bInterfaceProtocol",
            )):
                print(" ", line.strip(), flush=True)
            if "+-o " in line and not any(k in line for k in ("08300000", "IOUSBHostInterface", "IOUSBMassStorage", "IOSCSI", "IOMedia")):
                in_dev = False

    print("\n--- Checking pyusb / libusb live descriptors (1209:5303) ---", flush=True)
    try:
        dev = usb.core.find(idVendor=0x1209, idProduct=0x5303)
        if dev is not None:
            print(f"  pyusb FOUND: Bus {dev.bus:03d} Addr {dev.address:03d} bcdUSB={dev.bcdUSB:#06x} maxPkt0={dev.bMaxPacketSize0}", flush=True)
            for cfg in dev:
                print(f"    Config {cfg.bConfigurationValue} wTotalLength={cfg.wTotalLength}", flush=True)
                for intf in cfg:
                    print(f"      IF {intf.bInterfaceNumber} class={intf.bInterfaceClass:#04x}/{intf.bInterfaceSubClass:#04x}/{intf.bInterfaceProtocol:#04x}", flush=True)
                    for ep in intf:
                        print(f"        EP {ep.bEndpointAddress:#04x} attr={ep.bmAttributes:#04x} maxPkt={ep.wMaxPacketSize} interval={ep.bInterval}", flush=True)
        else:
            print("  pyusb: device not found", flush=True)
    except Exception as exc:
        print(f"  pyusb descriptor inspection note: {exc}", flush=True)

    # Serve 36B SCSI INQUIRY on Bulk IN EP 0x81 (DATA0/DATA1 toggling: 8+8+8+8+4 B)
    print("\n=== SERVING 36B SCSI INQUIRY ON BULK IN EP 0x81 (12.000 Mbit/s!) ===", flush=True)
    toggle = 0
    sent_bytes = 0
    for off in range(0, len(SCSI_INQUIRY), 8):
        chunk = SCSI_INQUIRY[off:off + 8]
        dpid = DATA1 if (toggle & 1) else DATA0
        ok = send_in_chunk(drv, dpid, chunk, timeout_s=3.0)
        toggle ^= 1
        dt2 = (time.monotonic() - t0) * 1000.0
        print(f"  [+{dt2:7.1f}ms] -> Bulk IN EP 0x81 SCSI INQUIRY @{off:2d} ({len(chunk)}B): {chunk.hex(' ')} [{'OK' if ok else 'TIMEOUT'}]", flush=True)
        if not ok:
            break
        sent_bytes += len(chunk)

    print(f"BL616 probe drained {sent_bytes}/{len(SCSI_INQUIRY)} canned INQUIRY bytes "
          "from the TX FIFO. Host acceptance and disk mounting are unverified.", flush=True)
    if args.hold_s > 0:
        time.sleep(args.hold_s)
    drv.write_csr(0x00, 0x00)
    return 0 if sent_bytes == len(SCSI_INQUIRY) else 1


if __name__ == "__main__":
    raise SystemExit(main())
