#!/usr/bin/env python3
"""Live Zero-IC Full-Speed USB 2.0 Hub + PID_PRE Low-Speed Keyboard Host Demo
on the Sipeed Tang Nano 20K FPGA (frozen Gate G1 RTL, 60.000 MHz, T=5 FS / T=40 LS).

Hardware Setup (Zero External ICs — USB_FS_DEV_DIFF_PHY=1 in fpga_top.sv):
  - Bitstream: fpga/build/proto_emu_tangnano20k_60mhz_fsdevdphy.fs
  - Pin 26 (uio[1]): 27 Ohm -> Green D+ (10 kOhm pull-down on Nano side)
  - Pin 25 (uio[0]): 27 Ohm -> White D- (10 kOhm pull-down on Nano side)
  - Bench PSU 5.0 V -> Micro-USB VBUS + shared GND to Raspberry Pi Keyboard & Hub

Two-Stage Autonomous Microcode Flow:
  Stage 1 (fpga/demos/usb_fs_host_sof.hex, 253/256 words):
    - 100 ms attach debounce + 51 ms SE0 Root Hub Reset + exact 1.000 ms FS SOF(0)
    - Enumerates Genesys Logic GL850G 4-Port Hub (05E3:0610) -> ADDR=2, CONFIG=1
    - Powers on all 4 downstream ports, discovers Low-Speed devices, resets Port 1
  Stage 2 (fpga/demos/usb_fs_hub_ls_pre.hex, 252/256 words):
    - 20 ms USB Resume K + exact 1.000 ms FS SOF(0) keep-alive
    - Hardware FS PID_PRE (0x3C @ 12 Mbit/s) + 1.500 Mbit/s LS transactions
    - Enumerates Holtek Keyboard (04D9:0006) behind Hub -> ADDR=3, CONFIG=1
    - Blinks NumLock / CapsLock / ScrollLock LEDs via HID SET_REPORT (40b DATA1)
    - Polls live 8-byte HID Boot Keyboard reports on EP 1 IN (DATA0/DATA1 + PRE Auto-ACK)
"""

from __future__ import annotations

import argparse
import os
import struct
import sys
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "scripts"))

import demo_usb_host_rpi as usb_host  # noqa: E402

HID_BOOT_KEYS = {
    0x04: "a", 0x05: "b", 0x06: "c", 0x07: "d", 0x08: "e", 0x09: "f",
    0x0A: "g", 0x0B: "h", 0x0C: "i", 0x0D: "j", 0x0E: "k", 0x0F: "l",
    0x10: "m", 0x11: "n", 0x12: "o", 0x13: "p", 0x14: "q", 0x15: "r",
    0x16: "s", 0x17: "t", 0x18: "u", 0x19: "v", 0x1A: "w", 0x1B: "x",
    0x1C: "y", 0x1D: "z", 0x1E: "1", 0x1F: "2", 0x20: "3", 0x21: "4",
    0x22: "5", 0x23: "6", 0x24: "7", 0x25: "8", 0x26: "9", 0x27: "0",
    0x28: "ENTER", 0x29: "ESC", 0x2A: "BKSP", 0x2B: "TAB", 0x2C: "SPACE",
    0x39: "CAPSLOCK", 0x47: "SCROLLLOCK", 0x53: "NUMLOCK",
}

LED_CHASE_PATTERN = [
    (0x07, "ALL ON  (Num + Caps + Scroll)"),
    (0x00, "ALL OFF"),
    (0x01, "NumLock ON"),
    (0x02, "CapsLock ON"),
    (0x04, "ScrollLock ON"),
    (0x02, "CapsLock ON"),
    (0x01, "NumLock ON"),
    (0x07, "ALL ON"),
    (0x00, "ALL OFF"),
]


def pack_led_data1_words(led_mask: int) -> tuple[int, int]:
    """Pack 40-bit USB DATA1 packet (SYNC 0x80 + PID 0x4B + 1B LED + CRC16) into (w0_32b, w1_8b)."""
    b = led_mask & 0xFF
    c16 = usb_host.usb_crc16([b])
    w0 = 0x80 | (usb_host.PID_DATA1 << 8) | (b << 16) | ((c16 & 0xFF) << 24)
    w1 = (c16 >> 8) & 0xFF
    return w0, w1


def decode_boot_kbd_report(raw: bytes) -> tuple[int, list[str]]:
    """Decode an 8-byte USB HID Boot Keyboard report into (modifier_mask, key_names)."""
    if len(raw) < 8:
        return 0, []
    mod = raw[0]
    keys = [HID_BOOT_KEYS.get(code, f"0x{code:02X}") for code in raw[2:8] if code != 0]
    return mod, keys


def run_self_test() -> None:
    for rel in ("fpga/demos/usb_fs_host_sof.hex", "fpga/demos/usb_fs_hub_ls_pre.hex"):
        p = REPO_ROOT / rel
        assert p.exists(), f"Missing {p}"
        words = [ln.strip() for ln in p.read_text().splitlines() if ln.strip() and not ln.strip().startswith("//")]
        assert 1 <= len(words) <= 256, f"{rel} has {len(words)} words (> 256)"

    # Verify 40-bit DATA1 LED report packing + CRC16
    w0, w1 = pack_led_data1_words(0x07)
    assert (w0 & 0xFFFF) == 0x4B80
    assert ((w0 >> 16) & 0xFF) == 0x07
    assert ((w1 << 8) | ((w0 >> 24) & 0xFF)) == usb_host.usb_crc16([0x07])

    # Verify HID Boot Keyboard report decoder
    mod, keys = decode_boot_kbd_report(bytes([0x02, 0x00, 0x13, 0x04, 0x00, 0x00, 0x00, 0x00]))
    assert mod == 0x02 and keys == ["p", "a"]
    print("SELF-TEST PASS: FS Hub + PID_PRE LS Keyboard .hex images, 40-bit LED DATA1 packer, and HID decoder OK.")


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description="Live Zero-IC Full-Speed USB 2.0 Hub + PID_PRE Keyboard Host Demo")
    p.add_argument("--port", type=int, default=1, help="Hub downstream port to reset & enumerate (default: 1)")
    p.add_argument("--no-blink", action="store_true", help="Skip the NumLock/CapsLock/ScrollLock LED chase")
    p.add_argument("--poll-seconds", type=float, default=5.0, help="Seconds to poll live EP 1 IN HID reports (default: 5.0)")
    p.add_argument("--self-test", action="store_true", help="Run offline self-test without FPGA hardware")
    return p.parse_args()


def main() -> None:
    args = parse_args()
    if args.self_test:
        run_self_test()
        return

    try:
        import usb.core  # noqa: F401
    except ImportError:
        venv_py = Path("/Users/jvindahl/Development/tang-nano/.venv/bin/python")
        if venv_py.exists() and sys.executable != str(venv_py):
            os.execv(str(venv_py), [str(venv_py)] + sys.argv)
        raise

    tang_scripts = Path("/Users/jvindahl/Development/tang-nano/scripts")
    if tang_scripts.exists():
        sys.path.insert(0, str(tang_scripts))

    from demo_uart_hardware import EmulatorDriver, bring_spi_up, poke, PRD0, PRD1  # noqa: E402
    from host_control import HostControl  # noqa: E402
    from mux_program import Mux  # noqa: E402

    mux = Mux()
    hc = HostControl(mux)
    bring_spi_up(hc)
    poke(hc, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(hc, PRD1, 0x27)
    drv = EmulatorDriver(hc)
    chip_id = drv.read_csr(usb_host.CSR_CHIP_ID_REV)
    print(f"DUT Silicon Signature: 0x{chip_id:02X}")
    if chip_id != 0x53:
        raise RuntimeError(f"Expected CHIP_ID=0x53, got 0x{chip_id:02X}")

    session = usb_host.UsbHostSession(drv, "fs")

    def load_and_start(hex_rel: str, t_rx: int, sample_pt: int) -> list[int]:
        drv.reset_to_known_state()
        for csr in (0x31, 0x33, 0x35, 0x37):
            drv.write_csr(csr, 0x00)
        words = [int(ln.strip(), 16) for ln in (REPO_ROOT / hex_rel).read_text().splitlines()
                 if ln.strip() and not ln.strip().startswith("//")]
        for pc, w in enumerate(words):
            drv.write_sram_word(pc, w)
        drv.write_csr(0x08, 5); drv.write_csr(0x09, 0)
        drv.write_csr(0x0B, t_rx); drv.write_csr(0x0C, 0)
        drv.write_csr(0x0E, sample_pt)
        drv.write_csr(0x07, 0x20)
        drv.write_csr(0x05, 0xFF)
        drv.write_csr(0x02, 0x03)
        drv.write_csr(0x00, 0x01)
        return session.wait_ucode_irq(2.0)

    def run_sof_txn(mode: int, tx_words: list[int], timeout_s: float = 0.5) -> tuple[int, list[int]]:
        padded = list(tx_words) + [0] * (4 - len(tx_words))
        irq = drv.read_csr(0x05)
        if irq:
            drv.write_csr(0x05, irq)
        drv.write_csr(0x07, mode)
        drv.write_csr(0x02, 0x01)
        for w in padded:
            drv.write_tx_word(w)
        rx = session.wait_ucode_irq(timeout_s)
        if not rx:
            return 0xFF, []
        return (rx[-1] >> 24) & 0xFF, rx[:-1]

    def setup(addr: int, bm: int, breq: int, wval: int, widx: int, wlen: int) -> None:
        tok = usb_host.make_token(usb_host.PID_SETUP, addr, 0)
        data = usb_host.make_setup_data0(bm, breq, wval, widx, wlen)
        for _ in range(8):
            st, rx = run_sof_txn(usb_host.MODE_SETUP_DATA0, [tok] + data)
            if st == 0x10 and rx and (rx[0] & 0xFF) == usb_host.PID_ACK:
                return
        raise RuntimeError(f"SETUP({addr}) failed: st=0x{st:02X} rx={[hex(x) for x in rx]}")

    def ctrl_in(addr: int, ep: int = 0, use_hid16: bool = False) -> tuple[int, bytes]:
        tok = usb_host.make_token(usb_host.PID_IN, addr, ep)
        mode = usb_host.MODE_IN_HID16 if use_hid16 else usb_host.MODE_IN_CTRL32
        for _ in range(20):
            st, rx = run_sof_txn(mode, [tok])
            if st == 0x10 and rx and (rx[0] & 0xFF) == usb_host.PID_NAK:
                time.sleep(0.005)
                continue
            if st == 0x11 and rx:
                pid = rx[0] & 0xFF
                if not use_hid16:
                    raw = b"".join(struct.pack("<I", w) for w in rx[1:])
                else:
                    raw = b"".join(struct.pack("<H", w & 0xFFFF) for w in rx[1:])
                    raw = raw[:-2] if len(raw) >= 2 else raw
                return pid, raw
        raise RuntimeError(f"ctrl_in({addr}, ep={ep}) failed: st=0x{st:02X} rx={[hex(x) for x in rx]}")

    def out_zlp(addr: int) -> None:
        tok = usb_host.make_token(usb_host.PID_OUT, addr, 0)
        zlp = 0x80 | (usb_host.PID_DATA1 << 8)
        for _ in range(10):
            st, rx = run_sof_txn(usb_host.MODE_OUT_ZLP, [tok, zlp])
            if st == 0x10 and rx and (rx[0] & 0xFF) == usb_host.PID_ACK:
                return
            if st == 0x10 and rx and (rx[0] & 0xFF) == usb_host.PID_NAK:
                time.sleep(0.005)
                continue
        raise RuntimeError(f"out_zlp({addr}) failed: st=0x{st:02X} rx={[hex(x) for x in rx]}")

    def out_1b_led(addr: int, led_mask: int) -> None:
        tok = usb_host.make_token(usb_host.PID_OUT, addr, 0)
        w0, w1 = pack_led_data1_words(led_mask)
        for _ in range(10):
            st, rx = run_sof_txn(0xA0, [tok, w0, w1])
            if st == 0x10 and rx and (rx[0] & 0xFF) == usb_host.PID_ACK:
                return
            if st == 0x10 and rx and (rx[0] & 0xFF) == usb_host.PID_NAK:
                time.sleep(0.005)
                continue
        raise RuntimeError(f"out_1b_led({addr}, 0x{led_mask:02X}) failed: st=0x{st:02X} rx={[hex(x) for x in rx]}")

    try:
        print("=== STAGE 1: Full-Speed USB 2.0 Hub Enumeration + Downstream Port Discovery ===")
        rx0 = load_and_start("fpga/demos/usb_fs_host_sof.hex", t_rx=5, sample_pt=2)
        print(f"  Hub attach + 51 ms SE0 Reset: {[hex(x) for x in rx0]}")
        time.sleep(0.02)

        setup(0, 0x80, 6, 0x0100, 0, 12)
        _, hdev = ctrl_in(0)
        out_zlp(0)
        h_vid, h_pid = struct.unpack_from("<HH", hdev, 8)
        print(f"  Hub Device Descriptor (12B): {hdev.hex(' ')} -> VID:PID = {h_vid:04X}:{h_pid:04X}")

        setup(0, 0x00, 5, 2, 0, 0); ctrl_in(0)
        time.sleep(0.01)
        setup(2, 0x00, 9, 1, 0, 0); ctrl_in(2)
        setup(2, 0xA0, 6, 0x2900, 0, 8); _, hdesc = ctrl_in(2); out_zlp(2)
        nports = hdesc[2] if len(hdesc) > 2 else 4
        print(f"  Hub Configured (ADDR=2, CONFIG=1, bNbrPorts={nports})")

        for port in range(1, nports + 1):
            setup(2, 0x23, 3, 8, port, 0); ctrl_in(2)
        time.sleep(0.15)
        for port in range(1, nports + 1):
            setup(2, 0xA3, 0, 0, port, 4); _, pstat = ctrl_in(2, use_hid16=True); out_zlp(2)
            wps, wpc = struct.unpack("<HH", pstat[:4])
            spd = "LOW-SPEED" if (wps & 0x0200) else ("HIGH-SPEED" if (wps & 0x0400) else "FULL-SPEED")
            print(f"  Port {port}: status=0x{wps:04X} change=0x{wpc:04X} | {'conn ' + spd if (wps & 1) else 'empty'}")

        setup(2, 0x23, 3, 4, args.port, 0); ctrl_in(2)
        time.sleep(0.08)
        setup(2, 0xA3, 0, 0, args.port, 4); _, pstat = ctrl_in(2, use_hid16=True); out_zlp(2)
        wps, wpc = struct.unpack("<HH", pstat[:4])
        print(f"  Port {args.port} after PORT_RESET: status=0x{wps:04X} change=0x{wpc:04X} (en={bool(wps & 2)})")
        setup(2, 0x23, 1, 20, args.port, 0); ctrl_in(2)
        setup(2, 0x23, 1, 16, args.port, 0); ctrl_in(2)

        print("\n=== STAGE 2: Hardware PID_PRE (0x3C) Low-Speed Keyboard Behind Hub ===")
        rx1 = load_and_start("fpga/demos/usb_fs_hub_ls_pre.hex", t_rx=40, sample_pt=20)
        print(f"  Hub 20 ms Resume K + LS PRE ready: {[hex(x) for x in rx1]}")
        time.sleep(0.03)

        setup(0, 0x80, 6, 0x0100, 0, 8); _, k8 = ctrl_in(0); out_zlp(0)
        setup(0, 0x00, 5, 3, 0, 0); ctrl_in(0)
        time.sleep(0.01)

        setup(3, 0x80, 6, 0x0100, 0, 18)
        _, d0 = ctrl_in(3)
        _, d1 = ctrl_in(3)
        _, d2 = ctrl_in(3)
        out_zlp(3)
        full_desc = (d0 + d1 + d2)[:18]
        k_vid, k_pid = struct.unpack_from("<HH", full_desc, 8)
        print(f"  Keyboard Descriptor (18B): {full_desc.hex(' ')}")
        print(f"  Keyboard Enumerated: VID:PID = {k_vid:04X}:{k_pid:04X}, ADDR=3, bMaxPacketSize0={full_desc[7]}")

        setup(3, 0x00, 9, 1, 0, 0); ctrl_in(3)
        print("  Keyboard SET_CONFIGURATION(1) OK!")

        if not args.no_blink:
            print("\n  Running live HID SET_REPORT LED chase...")
            for mask, label in LED_CHASE_PATTERN:
                setup(3, 0x21, 0x09, 0x0200, 0x0000, 1)
                out_1b_led(3, mask)
                ctrl_in(3)
                print(f"    LED 0x{mask:02X}: {label}", flush=True)
                time.sleep(0.25)

        if args.poll_seconds > 0:
            print(f"\n  Polling Keyboard EP 1 IN (ADDR=3, EP=1) for {args.poll_seconds:.1f}s (press keys!)...")
            tok_ep1 = usb_host.make_token(usb_host.PID_IN, 3, 1)
            naks, reports = 0, 0
            t0 = time.monotonic()
            while time.monotonic() - t0 < args.poll_seconds:
                st, rx = run_sof_txn(usb_host.MODE_IN_CTRL32, [tok_ep1])
                if st == 0x10 and rx and (rx[0] & 0xFF) == usb_host.PID_NAK:
                    naks += 1
                elif st == 0x11 and rx:
                    reports += 1
                    raw = b"".join(struct.pack("<I", w) for w in rx[1:])
                    mod, keys = decode_boot_kbd_report(raw)
                    print(f"    Report #{reports}: PID=0x{rx[0]&0xFF:02X} raw={raw.hex(' ')} mod=0x{mod:02X} keys={keys}")
                time.sleep(0.01)
            print(f"  Poll summary: {reports} HID reports, {naks} NAKs in {args.poll_seconds:.1f}s.")
    finally:
        mux.close()


if __name__ == "__main__":
    main()
