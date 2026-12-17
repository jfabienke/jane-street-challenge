#!/usr/bin/env python3
"""Full Hands-Free Live macOS USB 1.1 Full-Speed (12.000 Mbit/s) MIDI 1.0 Controller
(Audio/MIDI Streaming 0x01/0x03, CoreMIDI Source + live 4-byte USB-MIDI notes on Bulk IN EP 0x81)
on Tang Nano 20K (60.000 MHz, T=5, 0.000 ppm, zero rtl/ edits).
"""
from __future__ import annotations

import argparse
import ctypes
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

# USB 1.10 MIDI 1.0 Device Descriptor (18 B): VID=0x1209, PID=0x5304
DEVICE_DESC = bytes.fromhex("12 01 10 01 00 00 00 08 09 12 04 53 00 01 00 00 00 01")

# USB MIDI 1.0 Configuration Descriptor (72 B = 0x0048 = 9 x 8 B exact, zero odd tail!):
#   Config(9: wTotalLength=72, bNumInterfaces=2)
#   IF 0: Audio Control(9: class=0x01, subclass=0x01, 0 EPs)
#   CS AC Interface Header(9: bcdADC=0x0100, wTotalLength=9, bInCollection=1, baInterfaceNr=1)
#   IF 1: MIDI Streaming(9: class=0x01, subclass=0x03, 1 EP)
#   CS MS Interface Header(7: bcdMSC=0x0100, wTotalLength=36=0x0024)
#   MIDI IN Jack External(6: bJackType=0x02, bJackID=1)
#   MIDI OUT Jack Embedded(9: bJackType=0x01, bJackID=2, bNrInputPins=1, BaSourceID=1, BaSourcePin=1)
#   Standard Bulk IN EP 0x81(9: bmAttr=0x02 Bulk, wMaxPacketSize=8)
#   CS MS Bulk IN EP(5: bNumEmbMIDIJack=1, baAssocJackID=2)
CONFIG_DESC = bytes.fromhex(
    "09 02 48 00 02 01 00 80 32 "
    "09 04 00 00 00 01 01 00 00 "
    "09 24 01 00 01 09 00 01 01 "
    "09 04 01 00 01 01 03 00 00 "
    "07 24 01 00 01 24 00 "
    "06 24 02 02 01 00 "
    "09 24 03 01 02 01 01 01 00 "
    "09 05 81 02 08 00 00 00 00 "
    "05 25 01 01 02"
)
assert len(DEVICE_DESC) == 18
assert len(CONFIG_DESC) == 72

# C-major arpeggio (C4, E4, G4, C5, G4, E4, C4) as 4-byte USB-MIDI event packets
MIDI_NOTES = [
    ("C4", 60),
    ("E4", 64),
    ("G4", 67),
    ("C5", 72),
    ("G4", 67),
    ("E4", 64),
    ("C4", 60),
]


def crc16(payload: bytes) -> int:
    r = 0xFFFF
    v = int.from_bytes(payload, "little")
    for i in range(8 * len(payload)):
        r = (r >> 1) ^ (0xA001 if ((v >> i) ^ r) & 1 else 0)
    return r ^ 0xFFFF


def make_data(pid: int, payload: bytes) -> bytes:
    return bytes([0x80, pid]) + payload + crc16(payload).to_bytes(2, "little")


def patch_auto_addr(words: list[int], addr: int) -> list[int]:
    out = list(words)
    patched = 0
    for pc, w in enumerate(out):
        if (w & 0xFFFF) == 0x00C9 and ((w >> 48) & 0xFF) == 0xC0 and pc > 150:
            out[pc] = (w & ~(0xFF << 56)) | ((addr & 0x7F) << 56)
            patched += 1
    assert patched == 1, f"Expected 1 csr_write 0x49 instruction, found {patched}"
    return out


def list_coremidi_sources() -> list[str]:
    """Query macOS CoreMIDI for all registered live MIDI sources."""
    try:
        cm = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/CoreMIDI.framework/CoreMIDI")
        cf = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        cm.MIDIGetNumberOfSources.restype = ctypes.c_size_t
        cm.MIDIGetSource.argtypes = [ctypes.c_size_t]
        cm.MIDIGetSource.restype = ctypes.c_uint32
        cm.MIDIObjectGetStringProperty.argtypes = [ctypes.c_uint32, ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p)]
        cm.MIDIObjectGetStringProperty.restype = ctypes.c_int32
        cf.CFStringCreateWithCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
        cf.CFStringCreateWithCString.restype = ctypes.c_void_p
        cf.CFStringGetCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]
        cf.CFStringGetCString.restype = ctypes.c_bool
        cf.CFRelease.argtypes = [ctypes.c_void_p]

        k_name = cf.CFStringCreateWithCString(None, b"displayName", 0x08000100)
        n = cm.MIDIGetNumberOfSources()
        names = []
        buf = ctypes.create_string_buffer(256)
        for i in range(n):
            src = cm.MIDIGetSource(i)
            out_str = ctypes.c_void_p()
            if cm.MIDIObjectGetStringProperty(src, k_name, ctypes.byref(out_str)) == 0 and out_str.value:
                if cf.CFStringGetCString(out_str, buf, 256, 0x08000100):
                    names.append(buf.value.decode("utf-8", errors="replace"))
                cf.CFRelease(out_str)
        cf.CFRelease(k_name)
        return names
    except Exception as exc:
        return [f"<CoreMIDI query error: {exc}>"]


def send_in_chunk(
    drv: EmulatorDriver,
    pid: int,
    payload: bytes,
    timeout_s: float = 4.0,
    append_zlp: bool = False,
) -> bool:
    pkt = make_data(pid, payload)
    drv.write_csr(0x07, 0x20)
    drv.write_csr(0x02, 0x01)
    if len(payload) == 1:
        drv.write_csr(0x10, 0x41)
        drv.write_csr(0x11, 0x00)
        for i in range(0, len(pkt), 4):
            drv.write_tx_word(int.from_bytes(pkt[i:i + 4], "little"))
        drv.write_tx_word(0)
        drv.write_tx_word(0)
        drv.write_csr(0x07, 0xE0)
    elif len(payload) == 2:
        drv.write_csr(0x10, 0x41)
        drv.write_csr(0x11, 0x00)
        for i in range(0, len(pkt), 4):
            drv.write_tx_word(int.from_bytes(pkt[i:i + 4], "little"))
        drv.write_csr(0x07, 0xE0)
    elif len(payload) == 0:
        drv.write_csr(0x10, 0x01)
        drv.write_csr(0x11, 0x00)
        drv.write_tx_word(int.from_bytes(pkt, "little"))
        drv.write_csr(0x07, 0x60)
    elif len(payload) in (4, 8):
        if append_zlp:
            drv.write_csr(0x10, 0x41)
            drv.write_csr(0x11, 0x00)
            for i in range(0, len(pkt), 4):
                drv.write_tx_word(int.from_bytes(pkt[i:i + 4], "little"))
            drv.write_tx_word(int.from_bytes(make_data(DATA1, b""), "little"))
            drv.write_csr(0x07, 0xA0)  # host_flag0=0, host_flag1=1 -> lbl_send_8b_keep1
        else:
            drv.write_csr(0x10, 0xC1)
            drv.write_csr(0x11, 0x00)
            for i in range(0, len(pkt), 4):
                drv.write_tx_word(int.from_bytes(pkt[i:i + 4], "little"))
            drv.write_csr(0x07, 0x60)
    else:
        raise ValueError(f"Unsupported payload len {len(payload)}")

    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if (drv.read_csr(0x03) & 0x7) == 0:
            return True
    return False


def main() -> int:
    ap = argparse.ArgumentParser(description="Live macOS 12.000 Mbit/s USB 1.1 FS MIDI 1.0 Controller")
    ap.add_argument("--addr", type=int, default=68, help="Expected macOS USB address")
    args = ap.parse_args()

    hex_path = REPO_ROOT / "fpga/demos/usb_fs_msc_enum.hex"
    words = [int(line.strip(), 16) for line in hex_path.read_text().splitlines() if line.strip()]
    words = patch_auto_addr(words, args.addr)

    mux = Mux()
    hc = HostControl(mux)
    bring_spi_up(hc)
    poke(hc, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(hc, PRD1, 0x27)
    drv = EmulatorDriver(hc)

    cid = drv.read_csr(0x7F)
    print(f"=== Live macOS USB 1.1 FS MIDI 1.0 Controller (12.000 Mbit/s, addr={args.addr}, {len(words)} words, CHIP_ID=0x{cid:02X}) ===", flush=True)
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
        ("MIDI Device Desc (18B)", DEVICE_DESC),
        ("MIDI Config Desc (9B)", CONFIG_DESC[:9]),
        ("MIDI Config Desc (72B: Audio Control + MIDI Streaming + EP81) + SET_CONFIGURATION(1) ZLP", CONFIG_DESC),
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

    # Switch HFT immediately to EP 0x81 Bulk IN so macOS CoreMIDI can start polling!
    drv.write_csr(0x07, 0x20)
    drv.write_csr(0x49, 0x80 | (address & 0x7F))
    time.sleep(0.3)

    print("\n--- Checking macOS ioreg -p IOUSB -l ---", flush=True)
    out = subprocess.check_output(["ioreg", "-p", "IOUSB", "-l", "-w", "0"], text=True)
    in_dev = False
    for line in out.splitlines():
        if "IOUSBHostDevice@08300000" in line:
            in_dev = True
        if in_dev:
            if any(k in line for k in (
                "IOUSBHostDevice@08300000", "IOUSBHostInterface", "MIDI", "Audio",
                "idVendor", "idProduct", "UsbLinkSpeed", "USB Address",
                "bDeviceClass", "bMaxPacketSize0", "bcdUSB",
                "bInterfaceClass", "bInterfaceSubClass", "bInterfaceProtocol",
            )):
                print(" ", line.strip(), flush=True)
            if "+-o " in line and not any(k in line for k in ("08300000", "IOUSBHostInterface", "MIDI", "Audio")):
                in_dev = False

    print("\n--- Checking pyusb / libusb live descriptors (1209:5304) ---", flush=True)
    try:
        dev = usb.core.find(idVendor=0x1209, idProduct=0x5304)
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
        print(f"  pyusb note: {exc}", flush=True)

    print("\n--- Checking macOS CoreMIDI Sources ---", flush=True)
    sources = list_coremidi_sources()
    print(f"  CoreMIDI sources ({len(sources)}): {sources}", flush=True)

    print("\n=== STREAMING LIVE 4-BYTE USB-MIDI NOTES ON BULK IN EP 0x81 (12.000 Mbit/s!) ===", flush=True)
    toggle = 0
    sent_pkts = 0
    total_pkts = len(MIDI_NOTES) * 2
    for name, note in MIDI_NOTES:
        for ev_label, pkt in (
            (f"NoteOn  {name} ({note})", bytes([0x09, 0x90, note, 100])),
            (f"NoteOff {name} ({note})", bytes([0x08, 0x80, note, 0])),
        ):
            dpid = DATA1 if (toggle & 1) else DATA0
            ok = send_in_chunk(drv, dpid, pkt, timeout_s=4.0)
            toggle ^= 1
            dt2 = (time.monotonic() - t0) * 1000.0
            print(f"  [+{dt2:7.1f}ms] -> Bulk IN EP 0x81 {ev_label}: {pkt.hex(' ')} [{'OK' if ok else 'TIMEOUT'}]", flush=True)
            if ok:
                sent_pkts += 1
            else:
                drv.write_csr(0x00, 0x00)
                return 1

    print(f"*** FS USB MIDI 1.0 COMPLETE: {sent_pkts}/{total_pkts} live 4-byte USB-MIDI packets ({sent_pkts * 4} bytes) delivered on Bulk IN EP 0x81 at 12.000 Mbit/s! ***", flush=True)
    drv.write_csr(0x00, 0x00)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
