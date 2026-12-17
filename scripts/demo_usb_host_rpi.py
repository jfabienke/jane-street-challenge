#!/usr/bin/env python3
"""Experimental hardware driver for Autonomous USB 1.1 Low-Speed & Full-Speed Host
on the Sipeed Tang Nano 20K FPGA (frozen Gate G1 RTL) via the 2-IC
(74HC04 + 74HC125) Breadboard USB-A Female Host Cable.

Target Peripherals:
  1. --device mouse (default, 1.500 Mbit/s Low-Speed @ 24.000 MHz, T=16):
       Official Raspberry Pi Mouse (VID:PID 093A:2510, PixArt HID Boot Mouse)
       with the modeled packet sizes and endpoint layout.
       Bitstream: make -C fpga CLK_PROFILE=24mhz prog
       Cable:     Pin 29 (uio[4]) = White D-, Pin 30 (uio[5]) = Green D+,
                  Pin 71 (uio[7]) = 74HC125 diff enable, Tang Nano 5V = Red VBUS.

  2. --device keyboard-hub (12.000 Mbit/s Full-Speed @ 48.000 MHz, T=4):
       Official Raspberry Pi Keyboard's built-in 4-port USB 2.0 Hub
       (VID:PID 0424:2514 Microchip USB2514B).
       Bitstream: make -C fpga CLK_PROFILE=48mhz prog
       Cable:     Same breadboard cable — simply SWAP Green D+ and White D-!
                  Pin 29 (uio[4]) = Green D+, Pin 30 (uio[5]) = White D-.

See docs/hardware/CUT-CABLE-TESTING.md §3.4 for the full 2-IC breadboard schematic.
"""

from __future__ import annotations

import argparse
import os
import sys
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

CSR_CORE_CTRL        = 0x00
CSR_CORE_STATUS      = 0x01
CSR_DMA_CTRL         = 0x02
CSR_IRQ_STATUS       = 0x05
CSR_COND_PIN_SEL     = 0x07
CSR_TIMER0_RELOAD_LO = 0x08
CSR_TIMER0_RELOAD_HI = 0x09
CSR_TIMER1_RELOAD_LO = 0x0B
CSR_TIMER1_RELOAD_HI = 0x0C
CSR_TIMER_SAMPLE_PT  = 0x0E
CSR_CHIP_ID_REV      = 0x7F

DMA_TX = 0x01
DMA_RX = 0x03

# Host transaction mode flags written to CSR_COND_PIN_SEL (bit 5=1 preserves microcode pin_sel)
MODE_SETUP_DATA0 = 0x20  # 0b00: SETUP (1w) + DATA0 (3w) -> RX ACK
MODE_IN_CTRL32   = 0x60  # 0b01: IN (1w) -> RX 2B/8B/12B Control DATAx + Auto-ACK
MODE_IN_HID16    = 0xA0  # 0b10: IN (1w) -> RX 0B ZLP / 2B / 4B HID DATAx + Auto-ACK
MODE_OUT_ZLP     = 0xE0  # 0b11: OUT (1w) + DATA1 ZLP (1w) -> RX ACK

PID_OUT   = 0xE1
PID_IN    = 0x69
PID_SETUP = 0x2D
PID_DATA0 = 0xC3
PID_DATA1 = 0x4B
PID_ACK   = 0xD2
PID_NAK   = 0x5A
PID_STALL = 0x1E

KNOWN_DEVICES = {
    (0x093A, 0x2510): "Official Raspberry Pi Mouse (PixArt Optical HID Mouse)",
    (0x0424, 0x2514): "Official Raspberry Pi Keyboard Built-In 4-Port USB 2.0 Hub (Microchip USB2514B)",
    (0x04D9, 0x0006): "Official Raspberry Pi Keyboard (Holtek HID Keyboard)",
    (0x2E8A, 0x0011): "Raspberry Pi USB Keyboard / Hub",
}


def usb_crc5(val11: int) -> int:
    crc = 0x1F
    for b in range(11):
        if ((crc & 1) ^ ((val11 >> b) & 1)) != 0:
            crc = (crc >> 1) ^ 0x14
        else:
            crc >>= 1
    return (~crc) & 0x1F


def usb_crc16(data: bytes | list[int]) -> int:
    crc = 0xFFFF
    for byte in data:
        for b in range(8):
            if ((crc & 1) ^ ((byte >> b) & 1)) != 0:
                crc = (crc >> 1) ^ 0xA001
            else:
                crc >>= 1
    return (~crc) & 0xFFFF


def make_token(pid: int, addr: int, ep: int) -> int:
    body = ((ep & 0xF) << 7) | (addr & 0x7F)
    return 0x80 | ((pid & 0xFF) << 8) | (body << 16) | (usb_crc5(body) << 27)


def make_setup_data0(bm_req_type: int, b_request: int, w_value: int, w_index: int, w_length: int) -> list[int]:
    req = bytes([
        bm_req_type & 0xFF,
        b_request & 0xFF,
        w_value & 0xFF, (w_value >> 8) & 0xFF,
        w_index & 0xFF, (w_index >> 8) & 0xFF,
        w_length & 0xFF, (w_length >> 8) & 0xFF,
    ])
    c16 = usb_crc16(req)
    b = list(req) + [c16 & 0xFF, (c16 >> 8) & 0xFF]
    w0 = 0x80 | (PID_DATA0 << 8) | (b[0] << 16) | (b[1] << 24)
    w1 = b[2] | (b[3] << 8) | (b[4] << 16) | (b[5] << 24)
    w2 = b[6] | (b[7] << 8) | (b[8] << 16) | (b[9] << 24)
    return [w0, w1, w2]


def signed8(v: int) -> int:
    v &= 0xFF
    return v - 256 if v >= 128 else v


def decode_device_descriptor(desc: bytes) -> dict:
    info = {
        "bLength": desc[0] if len(desc) > 0 else 0,
        "bDescriptorType": desc[1] if len(desc) > 1 else 0,
        "bcdUSB": f"{desc[3]:x}.{desc[2]:02x}" if len(desc) >= 4 else "?",
        "bDeviceClass": desc[4] if len(desc) > 4 else 0,
        "bDeviceSubClass": desc[5] if len(desc) > 5 else 0,
        "bDeviceProtocol": desc[6] if len(desc) > 6 else 0,
        "bMaxPacketSize0": desc[7] if len(desc) > 7 else 0,
    }
    if len(desc) >= 12:
        vid = desc[8] | (desc[9] << 8)
        pid = desc[10] | (desc[11] << 8)
        info["idVendor"] = vid
        info["idProduct"] = pid
        info["name"] = KNOWN_DEVICES.get((vid, pid), "Standard USB Peripheral")
    if len(desc) >= 14:
        info["bcdDevice"] = f"{desc[13]:x}.{desc[12]:02x}"
    if len(desc) >= 18:
        info["bNumConfigurations"] = desc[17]
    return info


def decode_hid_mouse_report(words16: list[int]) -> tuple[int, int, int, int] | None:
    if len(words16) < 2:
        return None
    b0 = words16[0] & 0xFF
    b1 = (words16[0] >> 8) & 0xFF
    b2 = words16[1] & 0xFF
    b3 = (words16[1] >> 8) & 0xFF
    return b0, signed8(b1), signed8(b2), signed8(b3)


class UsbHostSession:
    """High-level USB 1.1 LS/FS Host transaction engine over Tang Nano 20K BL616 SPI."""

    def __init__(self, drv, speed: str):
        self.drv = drv
        self.speed = speed  # "ls" or "fs"
        self.next_in_pid: dict[tuple[int, int], int] = {}
        self.pending_configuration: set[int] = set()

    def _accept_data(self, addr: int, ep: int, pid: int) -> bool:
        # The wire engine ACKs valid duplicates. Deliver them only once.
        key = (addr, ep)
        expected = self.next_in_pid.get(key, PID_DATA1 if ep == 0 else PID_DATA0)
        if pid != expected:
            return False
        self.next_in_pid[key] = PID_DATA0 if expected == PID_DATA1 else PID_DATA1
        return True

    def _drain_rx(self) -> list[int]:
        self.drv.write_csr(CSR_DMA_CTRL, DMA_RX)
        words = []
        for _ in range(16):
            w = self.drv.try_read_rx_word()
            if w is None:
                break
            words.append(w)
        return words

    def wait_ucode_irq(self, timeout_s: float = 1.0) -> list[int]:
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            irq = self.drv.read_csr(CSR_IRQ_STATUS)
            if irq & 0x10:
                self.drv.write_csr(CSR_IRQ_STATUS, irq)
                return self._drain_rx()
            time.sleep(0.001)
        raise TimeoutError("Timed out waiting for ASIC microcode IRQ (CSR_IRQ_STATUS[4])")

    def _run_txn(self, mode: int, tx_words: list[int], timeout_s: float = 0.5) -> tuple[int, list[int]]:
        """Pauses the core briefly to preload all TX FIFO words gaplessly over BL616
        SPI, then resumes the core so the USB packet executes at exact wire rate."""
        # Clear any stale ucode IRQ
        irq = self.drv.read_csr(CSR_IRQ_STATUS)
        if irq:
            self.drv.write_csr(CSR_IRQ_STATUS, irq)
        self.drv.write_csr(CSR_CORE_CTRL, 0x00)
        self.drv.write_csr(CSR_COND_PIN_SEL, mode)
        self.drv.write_csr(CSR_DMA_CTRL, DMA_TX)
        for w in tx_words:
            self.drv.write_tx_word(w)
        self.drv.write_csr(CSR_CORE_CTRL, 0x01)
        rx = self.wait_ucode_irq(timeout_s)
        if not rx:
            return 0xFF, []
        status_byte = (rx[-1] >> 24) & 0xFF
        return status_byte, rx[:-1]

    def setup(self, addr: int, bm_req_type: int, b_request: int, w_value: int, w_index: int, w_length: int,
              retries: int = 10) -> bool:
        tok = make_token(PID_SETUP, addr, 0)
        d0 = make_setup_data0(bm_req_type, b_request, w_value, w_index, w_length)
        for _ in range(retries):
            st, words = self._run_txn(MODE_SETUP_DATA0, [tok] + d0)
            if st == 0x10 and words == [PID_ACK]:
                self.next_in_pid[addr, 0] = PID_DATA1
                self.pending_configuration.discard(addr)
                if (bm_req_type, b_request) == (0, 9):
                    self.pending_configuration.add(addr)
                return True
            time.sleep(0.002)
        return False

    def ctrl_in(self, addr: int, ep: int = 0, expect_bytes: int = 8, retries: int = 40) -> bytes | None:
        # Control lengths here are per packet. LS returns the 8-byte
        # packet's CRC as a halfword. FS leaves partial words in the PHY.
        counts = {2: 2, 8: 4} if self.speed == "ls" else {2: 2, 8: 3, 12: 4}
        if expect_bytes not in counts:
            raise ValueError(f"Unsupported {self.speed} control packet size {expect_bytes}")
        tok = make_token(PID_IN, addr, ep)
        for _ in range(retries):
            st, words = self._run_txn(MODE_IN_CTRL32, [tok])
            if st == 0x10 and words == [PID_STALL]:
                return None
            if st == 0x11 and len(words) == counts[expect_bytes] and words[0] in (PID_DATA0, PID_DATA1):
                raw = b"".join(w.to_bytes(4, "little") for w in words[1:])
                data = raw[:expect_bytes]
                if len(raw) > expect_bytes:
                    crc = int.from_bytes(raw[expect_bytes:expect_bytes + 2], "little")
                    if crc != usb_crc16(data):
                        raise ValueError("Host FIFO CRC16 mismatch")
                if self._accept_data(addr, ep, words[0]):
                    return data
            time.sleep(0.002)
        return None

    def in_hid16(self, addr: int, ep: int, retries: int = 1) -> tuple[str, list[int]]:
        tok = make_token(PID_IN, addr, ep)
        result = "TIMEOUT"
        for _ in range(retries):
            st, words = self._run_txn(MODE_IN_HID16, [tok])
            if st == 0x10 and words == [PID_STALL]:
                return "STALL", []
            if st == 0x10 and words == [PID_NAK]:
                result = "NAK"
            elif st == 0x11 and 2 <= len(words) <= 4 and words[0] in (PID_DATA0, PID_DATA1):
                payload = words[1:-1]
                raw = b"".join(w.to_bytes(2, "little") for w in payload)
                if words[-1] != usb_crc16(raw) or (ep == 0 and payload):
                    raise ValueError("Invalid interrupt data or control status ZLP")
                if self._accept_data(addr, ep, words[0]):
                    if ep == 0 and addr in self.pending_configuration:
                        self.pending_configuration.remove(addr)
                        self.next_in_pid = {key: pid for key, pid in self.next_in_pid.items()
                                            if key[0] != addr or key[1] == 0}
                    return "DATA", payload
                result = "DUPLICATE"
            else:
                result = "INVALID" if st != 0x12 else "TIMEOUT"
            if retries > 1:
                time.sleep(0.002)
        return result, []

    def out_zlp(self, addr: int, ep: int = 0, retries: int = 20) -> bool:
        tok = make_token(PID_OUT, addr, ep)
        zlp = 0x0000_4B80  # SYNC 0x80 + DATA1 0x4B + CRC16 0x0000
        for _ in range(retries):
            st, words = self._run_txn(MODE_OUT_ZLP, [tok, zlp])
            if st == 0x10 and words == [PID_ACK]:
                return True
            time.sleep(0.002)
        return False


def run_self_test() -> None:
    assert make_token(PID_SETUP, 0, 0) == 0x10002D80, hex(make_token(PID_SETUP, 0, 0))
    assert make_token(PID_IN, 0, 0) == 0x10006980, hex(make_token(PID_IN, 0, 0))
    assert make_token(PID_OUT, 0, 0) == 0x1000E180, hex(make_token(PID_OUT, 0, 0))
    assert usb_crc16(bytes.fromhex("8006000100001200")) == 0xF4E0
    d_mouse = bytes.fromhex("12010002000000083A091025000101020001")
    info_m = decode_device_descriptor(d_mouse)
    assert info_m["idVendor"] == 0x093A and info_m["idProduct"] == 0x2510
    assert "Raspberry Pi Mouse" in info_m["name"]
    d_hub = bytes.fromhex("120100020900014024041425")
    info_h = decode_device_descriptor(d_hub)
    assert info_h["bDeviceClass"] == 0x09 and info_h["bMaxPacketSize0"] == 64
    assert info_h["idVendor"] == 0x0424 and info_h["idProduct"] == 0x2514
    assert decode_hid_mouse_report([0x0C01, 0x01FB]) == (1, 12, -5, 1)
    for fn in ("usb_ls_host.hex", "usb_fs_host.hex"):
        p = REPO_ROOT / "compiler" / "proto-asm" / "examples" / fn
        assert p.exists(), f"Missing {p}"
        lines = [ln.strip() for ln in p.read_text().splitlines() if ln.strip()]
        assert 1 <= len(lines) <= 256, f"{fn} has {len(lines)} words"
    from unittest.mock import Mock
    session = UsbHostSession(None, "fs")
    packet = [0x02000112, 0x40010009]
    report = [PID_DATA0, 2, usb_crc16([2, 0])]
    session._run_txn = Mock(side_effect=[
        (0x10, [PID_ACK]), (0x13, [PID_DATA1, *packet]), (0x10, [PID_NAK]),
        (0x11, [PID_DATA1, *packet]), (0x11, [PID_DATA1, *packet]),
        (0x11, [PID_DATA0, *packet]), (0x10, [PID_STALL]),
        (0x11, [0x5B, *report[1:]]), (0x11, report), (0x11, report), (0x10, [PID_ACK]), (0x11, [PID_DATA1, 0]),
        (0x11, report),
    ])
    assert session.setup(2, 0x80, 6, 0x100, 0, 16)
    assert session.ctrl_in(2, retries=3) == bytes.fromhex("1201000209000140")
    assert session.ctrl_in(2, retries=1) is None  # ACKed duplicate
    assert session.ctrl_in(2, retries=1) == bytes.fromhex("1201000209000140")
    assert session.in_hid16(2, 1) == ("STALL", [])
    assert session.in_hid16(2, 1) == ("INVALID", [])
    assert session.in_hid16(2, 1) == ("DATA", [2])
    assert session.in_hid16(2, 1) == ("DUPLICATE", [])
    assert session.setup(2, 0, 9, 1, 0, 0)
    assert session.in_hid16(2, 0) == ("DATA", [])
    assert session.in_hid16(2, 1) == ("DATA", [2])
    print("SELF-TEST PASS: CRC5/CRC16, SETUP builder, RPi Mouse & Keyboard Hub decoders, and .hex images OK.")


def parse_args():
    p = argparse.ArgumentParser(description="Live USB 1.1 LS/FS Host Demo for Raspberry Pi Mouse & Keyboard Hub")
    p.add_argument("--device", choices=["mouse", "keyboard-hub"], default="mouse",
                   help="Target peripheral: 'mouse' (LS 1.5M @ 24 MHz) or 'keyboard-hub' (FS 12M @ 48/60 MHz)")
    p.add_argument("--sys-clk-mhz", type=float, default=None,
                   help="FPGA sys_clk in MHz (default: 24 for mouse, 48 for keyboard-hub; pass 60 for 60 MHz T=5 FS)")
    p.add_argument("--pins", choices=["29-30", "25-26"], default="29-30",
                   help="Tang Nano header pin pair: '29-30' (uio[4]/[5], default) or '25-26' (uio[1]=D+, uio[0]=D-)")
    p.add_argument("--attach-timeout", type=float, default=30.0,
                   help="Seconds to wait for physical USB plug-in (default: 30s)")
    p.add_argument("--poll-seconds", type=float, default=30.0,
                   help="Seconds to stream live HID mouse / hub reports (0 = forever, default: 30s)")
    p.add_argument("--self-test", action="store_true",
                   help="Run offline packet/decoder unit self-test without FPGA hardware")
    return p.parse_args()


def main():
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
    sys.path.insert(0, str(REPO_ROOT / "scripts"))

    from demo_uart_hardware import EmulatorDriver, bring_spi_up, poke, PRD0, PRD1  # noqa: E402
    from host_control import HostControl  # noqa: E402
    from mux_program import Mux  # noqa: E402

    is_mouse = args.device == "mouse"
    speed = "ls" if is_mouse else "fs"
    hex_name = "usb_ls_host.hex" if is_mouse else "usb_fs_host.hex"
    clk_mhz = args.sys_clk_mhz if args.sys_clk_mhz is not None else (24.0 if is_mouse else 48.0)
    t_bit = int(round(clk_mhz / (1.5 if is_mouse else 12.0)))
    exp_attach_st = 0x20 if is_mouse else 0x21

    hex_path = REPO_ROOT / "compiler" / "proto-asm" / "examples" / hex_name
    words = [int(ln.strip(), 16) for ln in hex_path.read_text().splitlines()
             if ln.strip() and not ln.strip().startswith("//")]
    if (not is_mouse) and t_bit != 4:
        patched = 0
        for pc, w in enumerate(words):
            if (w & 0xFFFF) == 0x0088 and ((w >> 48) & 0xFF) == 0xC0 and ((w >> 56) & 0xFF) == 4:
                words[pc] = (w & ~(0xFF << 56)) | ((t_bit & 0xFF) << 56)
                patched += 1
        assert patched == 2, f"Expected 2 csr_write 0x08, 4 instructions, patched {patched}"
    if (not is_mouse) and args.pins == "25-26":
        pin_csrs = {0x80 | 0x07, 0x80 | 0x15, 0x80 | 0x38, 0x80 | 0x39, 0x80 | 0x3A}
        remapped = 0
        for pc, w in enumerate(words):
            if (w & 0xFFFF) in pin_csrs and ((w >> 48) & 0xFF) == 0xC0:
                val = (w >> 56) & 0xFF
                if val == 0x04:
                    words[pc] = (w & ~(0xFF << 56)) | (0x01 << 56)  # uio[4] -> uio[1] (Pin 26 D+)
                    remapped += 1
                elif val == 0x05:
                    words[pc] = (w & ~(0xFF << 56)) | (0x00 << 56)  # uio[5] -> uio[0] (Pin 25 D-)
                    remapped += 1
        assert remapped >= 10, f"Expected >=10 pin CSR remaps, got {remapped}"

    print(f"=== ProtoSeq Autonomous USB {'1.1 Low-Speed' if is_mouse else '1.1/2.0 Full-Speed'} Host ===")
    print(f"Target:   {'Official Raspberry Pi Mouse (1.500 Mbit/s @ 24 MHz)' if is_mouse else 'Official Raspberry Pi Keyboard Hub (12.000 Mbit/s @ 48 MHz)'}")
    print(f"Microcode: {hex_name} ({len(words)} / 256 words, T={t_bit} @ {clk_mhz:.0f} MHz)")
    print(f"Reminder: Flash FPGA with `make -C fpga CLK_PROFILE={'24mhz' if is_mouse else '48mhz'} prog` first.")

    mux = Mux()
    hc = HostControl(mux)
    bring_spi_up(hc)
    # Slow BL616 SPI clock to reliable rate for 24/48 MHz FPGA core clock
    poke(hc, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(hc, PRD1, 0x27)
    drv = EmulatorDriver(hc)
    chip_id = drv.read_csr(CSR_CHIP_ID_REV)
    print(f"DUT Silicon Signature: 0x{chip_id:02X}")
    if chip_id != 0x53:
        raise RuntimeError(f"Expected CSR_CHIP_ID_REV=0x53, got 0x{chip_id:02X} (check FPGA bitstream/SPI divider)")

    drv.reset_to_known_state()
    for pc, w in enumerate(words):
        drv.write_sram_word(pc, w)

    drv.write_csr(CSR_TIMER0_RELOAD_LO, t_bit)
    drv.write_csr(CSR_TIMER0_RELOAD_HI, 0)
    drv.write_csr(CSR_TIMER1_RELOAD_LO, t_bit)
    drv.write_csr(CSR_TIMER1_RELOAD_HI, 0)
    drv.write_csr(CSR_TIMER_SAMPLE_PT, t_bit // 2)
    drv.write_csr(CSR_COND_PIN_SEL, 0x20)  # host_flag1=0 -> real 100ms debounce + 12ms SE0 reset
    drv.write_csr(CSR_DMA_CTRL, DMA_RX)
    drv.write_csr(CSR_CORE_CTRL, 0x01)

    host = UsbHostSession(drv, speed)
    print(f"\nPlug the {'Raspberry Pi Mouse' if is_mouse else 'Raspberry Pi Keyboard'} into the breadboard USB-A socket...")
    rx = host.wait_ucode_irq(timeout_s=args.attach_timeout)
    attach_st = (rx[-1] >> 24) & 0xFF if rx else 0
    if attach_st != exp_attach_st:
        print(f"ERROR: Unexpected attach status 0x{attach_st:02X} (expected 0x{exp_attach_st:02X}). Check D+/D- wiring!")
        sys.exit(1)
    print(f"ATTACHED! Autonomous 100 ms debounce + 12 ms SE0 Reset + 12 ms recovery complete (status=0x{attach_st:02X}).")

    if is_mouse:
        # 1. GET_DESCRIPTOR (Device, 18 bytes across 8+8+2B LS packets)
        if not host.setup(0, 0x80, 0x06, 0x0100, 0x0000, 18):
            raise RuntimeError("SETUP GET_DESCRIPTOR(18) failed (no ACK)")
        c0 = host.ctrl_in(0, 0, 8)
        c1 = host.ctrl_in(0, 0, 8)
        c2 = host.ctrl_in(0, 0, 2)
        if not (c0 and c1 and c2):
            raise RuntimeError("Failed reading 18-byte Device Descriptor")
        if not host.out_zlp(0):
            raise RuntimeError("GET_DESCRIPTOR status OUT was not acknowledged")
        desc = c0 + c1 + c2
        info = decode_device_descriptor(desc)
        print(f"\nDevice Descriptor (18B): {desc.hex(' ')}")
        print(f"  Device:          {info['name']}")
        print(f"  VID:PID:         {info['idVendor']:04X}:{info['idProduct']:04X}")
        print(f"  USB / Release:   USB {info['bcdUSB']}  (bcdDevice {info['bcdDevice']})")
        print(f"  MaxPacketSize0:  {info['bMaxPacketSize0']} bytes")

        # 2. SET_ADDRESS(5)
        if not host.setup(0, 0x00, 0x05, 0x0005, 0x0000, 0):
            raise RuntimeError("SET_ADDRESS(5) SETUP failed")
        kind, _ = host.in_hid16(0, 0, retries=30)
        if kind != "DATA":
            raise RuntimeError(f"SET_ADDRESS(5) Status IN ZLP failed ({kind})")
        time.sleep(0.005)
        print("SET_ADDRESS(5):    OK")

        # 3. SET_CONFIGURATION(1)
        if not host.setup(5, 0x00, 0x09, 0x0001, 0x0000, 0):
            raise RuntimeError("SET_CONFIGURATION(1) SETUP failed")
        kind, _ = host.in_hid16(5, 0, retries=30)
        if kind != "DATA":
            raise RuntimeError(f"SET_CONFIGURATION(1) Status IN ZLP failed ({kind})")
        print("SET_CONFIGURATION(1): OK")

        # 4. Live HID Mouse Polling on EP1
        print(f"\nPolling HID Mouse EP1 (addr=5, ep=1) for {args.poll_seconds:.0f}s — move/click/scroll the mouse!")
        deadline = float("inf") if args.poll_seconds <= 0 else (time.monotonic() + args.poll_seconds)
        reports = 0
        try:
            while time.monotonic() < deadline:
                kind, words16 = host.in_hid16(5, 1, retries=1)
                if kind == "DATA":
                    rep = decode_hid_mouse_report(words16)
                    if rep is not None:
                        reports += 1
                        btn, dx, dy, wh = rep
                        bstr = (
                            ("L" if btn & 1 else ".")
                            + ("R" if btn & 2 else ".")
                            + ("M" if btn & 4 else ".")
                        )
                        print(f"  [#{reports:04d}] buttons=[{bstr}] (0x{btn:02X})  dX={dx:+4d}  dY={dy:+4d}  wheel={wh:+3d}")
                time.sleep(0.008)
        except KeyboardInterrupt:
            pass
        print(f"\nDone — captured {reports} live HID mouse report(s).")
    else:
        # 1. GET_DESCRIPTOR (Device, 8B) to learn bDeviceClass & bMaxPacketSize0
        if not host.setup(0, 0x80, 0x06, 0x0100, 0x0000, 8):
            raise RuntimeError("FS SETUP GET_DESCRIPTOR(8) failed")
        d8 = host.ctrl_in(0, 0, 8)
        if not d8:
            raise RuntimeError("Failed reading 8-byte FS Device Descriptor")
        if not host.out_zlp(0):
            raise RuntimeError("GET_DESCRIPTOR status OUT was not acknowledged")
        info8 = decode_device_descriptor(d8)
        print(f"\nFS Device Descriptor[0..7]: {d8.hex(' ')}")
        print(f"  USB Version:     USB {info8['bcdUSB']} | Class=0x{info8['bDeviceClass']:02X} | MaxPacketSize0={info8['bMaxPacketSize0']}")

        # 2. SET_ADDRESS(2)
        if not host.setup(0, 0x00, 0x05, 0x0002, 0x0000, 0):
            raise RuntimeError("FS SET_ADDRESS(2) SETUP failed")
        kind, _ = host.in_hid16(0, 0, retries=30)
        if kind != "DATA":
            raise RuntimeError(f"FS SET_ADDRESS(2) Status IN ZLP failed ({kind})")
        time.sleep(0.005)
        print("SET_ADDRESS(2):    OK")

        # 3. GET_DESCRIPTOR (Device, 12B) in ONE 12 Mbit/s packet to read VID:PID!
        if not host.setup(2, 0x80, 0x06, 0x0100, 0x0000, 12):
            raise RuntimeError("FS SETUP GET_DESCRIPTOR(12) @ addr=2 failed")
        d12 = host.ctrl_in(2, 0, 12)
        if not d12:
            raise RuntimeError("Failed reading 12-byte FS Device Descriptor")
        if not host.out_zlp(2):
            raise RuntimeError("GET_DESCRIPTOR status OUT was not acknowledged")
        info12 = decode_device_descriptor(d12)
        print(f"\nFS Device Descriptor[0..11]: {d12.hex(' ')}")
        print(f"  Device:          {info12['name']}")
        print(f"  VID:PID:         {info12['idVendor']:04X}:{info12['idProduct']:04X}")
        print(f"  Class / MaxPkt0: 0x{info12['bDeviceClass']:02X} / {info12['bMaxPacketSize0']} bytes")

        # 4. SET_CONFIGURATION(1)
        if not host.setup(2, 0x00, 0x09, 0x0001, 0x0000, 0):
            raise RuntimeError("FS SET_CONFIGURATION SETUP failed")
        kind, _ = host.in_hid16(2, 0, retries=30)
        if kind != "DATA":
            raise RuntimeError(f"FS SET_CONFIGURATION status failed ({kind})")

        # 5. If USB Hub (class 0x09), read Hub Descriptor (0x29) to show downstream port count
        if info12["bDeviceClass"] == 0x09:
            if host.setup(2, 0xA0, 0x06, 0x2900, 0x0000, 8):
                hub_d = host.ctrl_in(2, 0, 8)
                if not host.out_zlp(2):
                    raise RuntimeError("GET_DESCRIPTOR status OUT was not acknowledged")
                if hub_d and len(hub_d) >= 3:
                    print(f"USB 2.0 Hub Descriptor: {hub_d.hex(' ')} -> bNbrPorts={hub_d[2]} downstream ports!")

        print("\nFull-Speed 12.000 Mbit/s enumeration complete!")


if __name__ == "__main__":
    main()
