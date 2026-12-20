"""Golden IP, UDP and Ethernet wire bytes. Both peers use TEST-NET-1."""

import struct
import zlib


def checksum(packet):
    value = sum(struct.unpack(f"!{len(packet) // 2}H", packet))
    while value >> 16:
        value = (value & 65535) + (value >> 16)
    return struct.pack("!H", value ^ 65535)


def packet(i, response=False, corrupt=False):
    a, b = (2, 1) if response else (1, 2)
    mac = bytes([2, 0, 0, 0, 0, b, 2, 0, 0, 0, 0, a, 8, 0])
    pair = bytes([192, 0, 2, a, 192, 0, 2, b])
    ip = struct.pack("!BBHHHBB", 69, 0, 46, i, 16384, 64 if response else 37, 17)
    ip += checksum(ip + pair) + pair
    payload = bytes((i * j + 31) % 256 for j in range(18))
    udp = struct.pack("!HHH", 49151 + a, 49151 + b, 26)
    udp += checksum(pair + b"\x00\x11\x00\x1a" + udp + payload) + payload
    if corrupt:
        udp = udp[:-1] + bytes([udp[-1] ^ 1])
    frame = mac + ip + udp
    return (b"\x55" * 7 + b"\xd5" + frame + struct.pack("<I", zlib.crc32(frame)))[
        ::-1
    ].hex()


print("case (served)")
for i in range(1, 9):
    print(f"{i}: begin req=576'h{packet(i)}; reply=576'h{packet(i, True)}; end")
print('default: $fatal(1,"unexpected UDP request"); endcase')
print(f'if ($test$plusargs("bad_udp")) req=576\'h{packet(1, corrupt=True)};')
