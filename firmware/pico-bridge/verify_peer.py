#!/usr/bin/env python3
"""Check an offline Ethernet PCAP from the isolated Wing V3 ARP experiment."""
import argparse
import hashlib
from pathlib import Path
import struct
import zlib

REQUEST = bytes.fromhex("ffffffffffff 020000000001 0806 0001 0800 0604 0001 "
                        "020000000001 c0000201 000000000000 c0000202")
REPLY = bytes.fromhex("020000000001 020000000002 0806 0001 0800 0604 0002 "
                      "020000000002 c0000202 020000000001 c0000201")


def verify(raw):
    endian, units = {
        bytes.fromhex("d4c3b2a1"): ("<", 1_000_000),
        bytes.fromhex("a1b2c3d4"): (">", 1_000_000),
        bytes.fromhex("4d3cb2a1"): ("<", 1_000_000_000),
        bytes.fromhex("a1b23c4d"): (">", 1_000_000_000),
    }.get(raw[:4], ("", 0))
    if not units or len(raw) < 24 or struct.unpack_from(endian+"I", raw, 20)[0] != 1:
        raise ValueError("Expected classic PCAP with Ethernet link type 1")
    offset, request, result = 24, None, None
    while offset < len(raw):
        if len(raw)-offset < 16:
            raise ValueError("Truncated record")
        sec, frac, length, original = struct.unpack_from(endian+"4I", raw, offset)
        offset += 16
        frame = raw[offset:offset+length]
        if len(frame) != length or length != original or frac >= units:
            raise ValueError("Invalid or clipped record")
        offset += length
        timestamp = sec*units + frac
        if frame[:42] not in (REQUEST, REPLY):
            continue
        if len(frame) not in (42, 60, 64):
            raise ValueError("Unexpected ARP length")
        if len(frame) == 64 and zlib.crc32(frame[:60]) != int.from_bytes(frame[60:], "little"):
            raise ValueError("Bad FCS")
        if frame.startswith(REQUEST):
            request = timestamp
        elif request is not None and 0 < timestamp-request <= units:
            result = (timestamp-request)/units, len(frame) == 64
    if result is None:
        raise ValueError("Missing matching request followed by reply within one second")
    return result


def self_test():
    header = struct.pack("<IHHIIII", 0xa1b2c3d4, 2, 4, 0, 0, 65535, 1)

    def packet(t, frame):
        return struct.pack("<4I", 1, t, len(frame), len(frame)) + frame

    a = packet(1, REQUEST)
    b = packet(1001, REPLY.ljust(60, b"\0") + bytes.fromhex("b835d96a"))
    assert verify(header+a+b) == (0.001, True)
    assert verify(header+a+packet(1001, REPLY)) == (0.001, False)
    for data in (b+a, a, a+b[:-1], a+b[:-1]+b"x", a+packet(32, REPLY[1:])):
        try:
            verify(header+data)
        except ValueError:
            continue
        raise AssertionError("Invalid trace accepted")
    print("Synthetic PCAP checks passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pcap", type=Path, nargs="?")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
    elif args.pcap:
        data = args.pcap.read_bytes()
        delay, fcs = verify(data)
        print(f"ARP pair matched, capture delta {delay*1e6:.1f} us, "
              f"reply FCS {'verified' if fcs else 'absent'}, SHA256 {hashlib.sha256(data).hexdigest()}")
    else:
        parser.error("Provide a PCAP or --self-test")
