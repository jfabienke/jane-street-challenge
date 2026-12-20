"""Generate a deterministic host-side FS transaction sequence, LSB first."""

import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
from demo_usb_host_rpi import make_token, usb_crc16


def emit(sender, packet, gap):
    # SYNC ends with the first 1 of a possible six-one run.
    level = 1
    ones = 0
    levels = []
    for byte in packet:
        for i in range(8):
            bit = (byte >> i) & 1
            if not bit:
                level ^= 1
            levels.append(level)
            ones = ones + 1 if bit else 0
            if ones == 6:
                level ^= 1
                levels.append(level)
                ones = 0
    value = sum(v << i for i, v in enumerate(levels))
    print(f"    {sender}({len(levels)},{max(128,len(levels))}'h{value:x},{gap});")


def token(pid, address=6, ep=0, gap=1600):
    emit("host_packet", make_token(pid, address, ep).to_bytes(4, "little"), gap)


def data(payload, one):
    return (
        bytes([0x80, 0x4B if one else 0xC3])
        + payload
        + struct.pack("<H", usb_crc16(payload))
    )


def setup(bm, request, val, length, addr=6):
    token(0x2D, addr)
    emit(
        "host_packet",
        data(struct.pack("<BBHHH", bm, request, val, 0, length), False),
        15,
    )
    emit("check_device", b"\x80\xd2", 0)


def read(payload, one, ep=0, addr=6):
    token(0x69, addr, ep)
    emit("check_device", data(payload, one), 1)
    emit("host_packet", b"\x80\xd2", 15)


def ctrl(payload):
    for i in range(0, len(payload), 8):
        read(payload[i : i + 8], i % 16 == 0)
    token(0xE1, gap=400)
    emit("host_packet", data(b"", True), 15)
    emit("check_device", b"\x80\xd2", 0)


if __name__ == "__main__":
    device = bytes.fromhex("12 01 10 01 00 00 00 08 09 12 03 53 00 01 00 00 00 01")
    config = bytes.fromhex(
        "09 02 20 00 01 01 00 80 32 09 04 00 00 02 08 06 50 00 "
        "07 05 01 02 08 00 00 07 05 81 02 08 00 00"
    )
    setup(0, 5, 6, 0, 0)
    read(b"", True, addr=0)
    for desc, typ in [(device[:8], 1), (device, 1), (config[:9], 2), (config, 2)]:
        setup(0x80, 6, typ << 8, len(desc))
        ctrl(desc)
    setup(0, 9, 1, 0)
    read(b"", True)
    setup(0xA1, 0xFE, 0, 1)
    ctrl(b"\0")
    # SOF and IN copies in the receive FIFO must not be mistaken for CBWs.
    emit("host_packet", bytes.fromhex("80 a5 00 10"), 1800)
    token(0x69, ep=1)
    emit("check_device", bytes.fromhex("80 5a"), 0)
    toggle = False
    for tag, cdb, answer in [
        (
            0x12345678,
            bytes.fromhex("12 00 00 00 24 00"),
            bytes.fromhex("00 80 05 02 1f 00 00 00") + b"PROTOSEQREAD ONLY DISK  0001",
        ),
        (0x12345679, bytes.fromhex("00 00 00 00 00 00"), b""),
        (0x1234567A, bytes.fromhex("1a 00 3f 00 04 00"), bytes.fromhex("03 00 80 00")),
        (
            0x1234567B,
            bytes.fromhex("12 01 00 00 06 00"),
            bytes.fromhex("00 00 00 02 00 80"),
        ),
        (
            0x1234567C,
            bytes.fromhex("03 00 00 00 12 00"),
            bytes.fromhex("70 00 00 00 00 00 00 0a") + bytes(10),
        ),
        (
            0x89ABCDEF,
            bytes.fromhex("25 00 00 00 00 00 00 00 00 00"),
            struct.pack(">II", 2879, 512),
        ),
        # A protected WRITE(10) must report DATA PROTECT. Read the same LBA next.
        (0x1234567D, bytes.fromhex("2a 00 00 00 00 21 00 00 01 00"), b""),
        (
            0x1234567E,
            bytes.fromhex("03 00 00 00 12 00"),
            bytes.fromhex("70 00 07 00 00 00 00 0a 00 00 00 00 27") + bytes(5),
        ),
        (
            0x51303031,
            bytes.fromhex("28 00 00 00 00 21 00 00 01 00"),
            b"ProtoSeq\r\n\r\nThis read-only FAT12 volume comes from the Pico 2 SCSI target.\r\n".ljust(
                512, b"\0"
            ),
        ),
    ]:
        writing = cdb[0] == 0x2A
        residue = 512 if writing else 0
        cbw = struct.pack(
            "<4sIIBBB16s",
            b"USBC",
            tag,
            len(answer) + residue,
            0 if writing else 128,
            0,
            len(cdb),
            cdb,
        )
        for i in range(0, 31, 8):
            token(0xE1, ep=1, gap=1800 if i == 0 else 12)
            emit("host_packet", data(cbw[i : i + 8], i % 16 != 0), 10)
            emit("check_device", b"\x80\xd2", 0)
        if writing:
            for i in range(64):
                token(0xE1, ep=1, gap=12)
                emit("host_packet", data(bytes([0x55]) * 8, i % 2 == 1), 10)
                emit("check_device", b"\x80\xd2", 0)
        for transfer in (
            answer,
            struct.pack("<4sIIB", b"USBS", tag, residue, int(writing)),
        ):
            for i in range(0, len(transfer), 8):
                read(transfer[i : i + 8], toggle, 1)
                toggle = not toggle
