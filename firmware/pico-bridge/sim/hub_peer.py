"""Independent FS hub on port one. Verify each token and handshake on the wire."""

import struct

from usb_peer import data, emit, make_token


def check(packet):
    emit("check_host", packet, 0)


def reply(packet):
    emit("hub_packet", packet, 3)


def token(pid, addr, ep=0):
    check(make_token(pid, addr, ep).to_bytes(4, "little"))


ack = b"\x80\xd2"
descriptor = bytes.fromhex("12 01 00 02 09 00 01 40 24 04 14 25")
for addr, req, value, length in [
    (0, 6, 256, 8),
    (0, 5, 2, 0),
    (2, 6, 256, 12),
    (2, 9, 1, 0),
]:
    token(0x2D, addr)
    check(
        data(struct.pack("<BBHHH", 128 if length else 0, req, value, 0, length), False)
    )
    reply(ack)
    token(0x69, addr)
    packet = data(descriptor[:length], True)
    if length == 8:
        # Bad CRC must result in another IN, never an ACK.
        reply(packet[:-1] + bytes([packet[-1] ^ 1]))
        token(0x69, addr)
    reply(packet)
    check(ack)
    if length:
        token(0xE1, addr)
        check(data(b"", True))
        reply(ack)
token(0x69, 2, 1)
reply(b"\x80\x5a")
token(0x69, 2, 1)
reply(data(b"\x02\x00", False))
check(ack)
