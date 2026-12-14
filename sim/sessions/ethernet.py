"""40 MHz proto_core link. One persistent core, explicit host-managed turnarounds."""
import struct
import sys
import zlib

from core import Core


class Ethernet:
    def __init__(self, core_type=Core):
        c = self.core = core_type("eth_10baset")
        # CH1 on pin 1 exposes TX enable via the standard output-enable mux.
        c.config((0x31, 4), (0x38, 0), (0x39, 1), (0x33, 2), (7, 2),
                 (0x18, 2), (8, 4), (14, 1), (11, 4), (0x10, 0x41),
                 (0x15, 2), (0x20, 0x1f), (0x16, 0xab), (0x17, 0xaa))
        for base, val in [(0x21, 0x04c11db7), (0x25, 0xffffffff), (0x29, 0xc704dd7b)]:
            for i, b in enumerate(val.to_bytes(4, "little")):
                c.write(base+i, b)
        self.rd = 0
        self.wave = []
        c.peer = self.sample
        c.config((4, 16), (0, 1))
        c.run(40)

    def sample(self, out, oe):
        if oe & 2 or self.wave:
            self.wave.append(out & 1)
        return self.rd

    def tx(self, packet):
        return self.transmit([word for word, in struct.iter_unpack("<I", packet)])

    def transmit(self, words):
        c = self.core
        self.rd = 0
        c.config((0x12, 0), (0x1e, 0), (2, 1))
        c.write(5, c.read(5))
        self.wave.clear()
        for word in words:
            c.wait(64)
            c.push(word)
        c.wait(128, 100000)
        assert c.read(3) == 0
        # Sample TD+ at a fixed 50 ns cadence, never resynchronizing on words.
        wave, self.wave = self.wave, []
        n = len(words)*64
        halves = bytes(wave[1::2])
        assert len(halves) > n+6 and halves[n:n+6] == bytes([1])*6, halves[n:n+15]
        end = halves.index(0, n)
        assert 6 <= end-n <= 10 and not any(halves[end:end+24]), "unexpected TX tail"
        return halves[:n+6]

    def rx(self, halves):
        c = self.core
        assert (len(halves)-6) % 64 == 0
        words = (len(halves)-6)//64 - 2
        self.rd = 4
        c.config((0x12, 0x52), (0x1e, 0x3f), (2, 3))
        c.run(24)
        start = c.cycles

        def drive(out, oe):
            i = (c.cycles - start)//2
            return halves[i] << 2 if i < len(halves) else 4

        c.peer = drive
        body = bytearray()
        for _ in range(words):
            c.wait(64, 800)
            body.extend(c.pop().to_bytes(4, "little"))
        assert c.cycles - start >= 2*len(halves)
        c.peer = self.sample
        c.write(0x1f, 0xa5)
        status = c.pop(True)
        assert status >> 24 == 0xa5 and not status & 0x1000 and not (c.uo & 64)
        return body + status.to_bytes(4, "little")


def wire(frame):
    assert len(frame) % 4 == 0 and len(frame) >= 60
    return b"\x55"*7 + b"\xd5" + frame + struct.pack("<I", zlib.crc32(frame))


def manchester(raw):
    return bytes(v for b in raw for i in range(8) for v in (1 ^ (b >> i & 1), b >> i & 1)) + b"\1"*6


def serve(link):
    # Length-framed binary pipe. TX sends packed FIFO words, RX sends half-bits.
    while header := sys.stdin.buffer.read(5):
        op, n = struct.unpack("<cI", header)
        assert op in (b"T", b"R") and 0 < n <= 25000
        frame = sys.stdin.buffer.read(n)
        assert len(frame) == n
        result = link.tx(frame) if op == b"T" else link.rx(frame)
        sys.stdout.buffer.write(struct.pack("<I", len(result)) + result)
        sys.stdout.buffer.flush()


def checksum(body):
    if len(body) % 2:
        body += bytes(1)
    total = sum(v for v, in struct.iter_unpack("!H", body))
    while total >> 16:
        total = (total & 65535) + (total >> 16)
    return 65535 ^ total


def udp(source, dest, sport, dport, payload):
    ip = struct.pack("!BBHHHBBH", 0x45, 0, len(payload)+28, 1, 0, 64, 17, 0)
    ip += source[6:] + dest[6:]
    ip = ip[:10] + struct.pack("!H", checksum(ip)) + ip[12:]
    body = struct.pack("!HHHH", sport, dport, len(payload)+8, 0) + payload
    pseudo = ip[12:] + struct.pack("!HH", 17, len(body))
    check = checksum(pseudo + body) or 65535
    frame = dest[:6] + source[:6] + bytes.fromhex("0800") + ip + body[:6] + struct.pack("!H", check) + payload
    return wire(frame.ljust(max(60, (len(frame)+3) & ~3), bytes(1)))


def echo(link):
    a = bytes.fromhex("020000000001 c0000201")
    b = bytes.fromhex("020000000002 c0000202")
    for n in (1, 18, 19, 127, 512, 1470):
        payload = bytes((i*37 + n) % 256 for i in range(n))
        request = udp(a, b, 13000, 7, payload)
        damaged = request[:-1] + bytes([request[-1] ^ 1])
        bad = link.rx(manchester(damaged))
        assert not bad[-3] & 64 and bad[:-4] == damaged[8:]
        captured = link.rx(manchester(request))
        assert captured[-3] & 64 and captured[:-4] == request[8:]
        packet = captured[:-8]
        assert packet[:6] == b[:6] and packet[12:14] == bytes.fromhex("0800")
        ip = bytes(packet[14:34])
        length = int.from_bytes(ip[2:4], "big")
        datagram = packet[34:14+length]
        sport, dport, size = struct.unpack("!HHH", datagram[:6])
        assert checksum(ip) == 0 and ip[9] == 17 and dport == 7 and size == len(datagram)
        assert checksum(ip[12:] + struct.pack("!HH", 17, size) + datagram) == 0
        reply = udp(b, packet[6:12]+ip[12:16], dport, sport, datagram[8:])
        assert link.tx(reply) == manchester(udp(b, a, 7, 13000, payload))
    print("PASS 10BASE-T UDP echo, six lengths and six damaged FCS rejections")


if __name__ == "__main__":
    link = Ethernet()
    if sys.argv[1:] == ["--pipe"]:
        serve(link)
    else:
        echo(link)
