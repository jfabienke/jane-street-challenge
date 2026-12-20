"""Generate FIFO transactions from the Python board driver and recorded descriptors."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
from demo_usb_fs_hub_kbd_hardware import LED_CHASE_PATTERN, pack_led_data1_words
from demo_usb_host_rpi import make_setup_data0, make_token, usb_crc16


def emit(mode, tx, rx, code):
    print(mode, *(tx + [0] * (4 - len(tx))), *rx, code << 24)


def setup(addr, bm, req, value, index=0, length=0):
    packet = make_setup_data0(bm, req, value, index, length)
    emit(0x20, [make_token(0x2D, addr, 0), *packet], [0xD2], 0x10)


def read(addr, data=b"", pid=0x4B):
    width = 2 if not pre and len(data) in (0, 4) else 4
    raw = data + usb_crc16(data).to_bytes(2, "little")
    rx = [
        int.from_bytes(raw[i : i + width], "little")
        for i in range(0, len(raw) - width + 1, width)
    ]
    emit(0xA0 if width == 2 else 0x60, [make_token(0x69, addr, 0)], [pid, *rx], 0x11)


def get(addr, bm, req, value, data, index=0):
    setup(addr, bm, req, value, index, len(data))
    for i in range(0, len(data), 8 if pre else 64):
        read(addr, data[i : i + 8] if pre else data, 0xC3 if i == 8 else 0x4B)
    emit(0xE0, [make_token(0xE1, addr, 0), 0x4B80], [0xD2], 0x10)


def set_request(*args):
    setup(*args)
    read(args[0])


pre = False
emit(0, [], [], 0x21)
get(0, 128, 6, 256, bytes.fromhex("12 01 00 02 09 00 00 40 e3 05 10 06"))
set_request(0, 0, 5, 2)
set_request(2, 0, 9, 1)
get(2, 160, 6, 0x2900, bytes.fromhex("09 29 04 e0 00 32 64 00"))
for p in range(1, 5):
    set_request(2, 35, 3, 8, p)
get(2, 163, 0, 0, bytes.fromhex("01 03 01 00"), 1)
set_request(2, 35, 3, 4, 1)
get(2, 163, 0, 0, bytes.fromhex("03 03 11 00"), 1)
for feature in (20, 16):
    set_request(2, 35, 1, feature, 1)
pre = True
emit(0, [], [], 0x22)
keyboard = bytes.fromhex("12 01 00 02 00 00 00 08 d9 04 06 00 50 01 01 02 00 01")
get(0, 128, 6, 256, keyboard[:8])
set_request(0, 0, 5, 3)
get(3, 128, 6, 256, keyboard)
set_request(3, 0, 9, 1)
for mask, _ in LED_CHASE_PATTERN:
    setup(3, 33, 9, 512, 0, 1)
    emit(0xA0, [make_token(0xE1, 3, 0), *pack_led_data1_words(mask)], [0xD2], 0x10)
    read(3)
