"""Follow the first IPv4 frame of the offline Rust/Pico run through the routed macro."""

import json
import re
import zlib

from signals import COUNT, FIFO, ROOT, SER, SHIFT, TIMER, WORD, Trace

CLK = 25000  # picoseconds, ideal PIO tick and 40 MHz core
TD = "uio_out[0]"
CHANNELS = {46: 1, 43: 2, 12: 3}


def summarize(work):
    """Keep the SYN, its return path and aggregate checks. Discard TLS session traffic."""
    report = (work / "test.log").read_text()
    assert "local_loopback ... ok" in report and "Some(TLSv1_3)" in report
    match = re.search(
        r"TX=(\d+) frames, RX=(\d+) frames, Manchester half-bits=(\d+) \| Decrypted HTTP bytes=(\d+)",
        report,
    )
    tx, rx, halves, decrypted = map(int, match.groups())
    data = json.loads((work / "pio.json").read_text())
    frames = data.pop("frames")
    pins = (work / "pins.txt").read_text().splitlines()
    assert len(pins) == frames[-1][2]
    assert [f[0] for f in frames].count("TX") == tx and len(frames) == tx + rx
    assert [f[0] for f in frames[:4]] == ["TX", "RX", "TX", "RX"]
    total = 0
    syn_seq = None
    payloads = []
    for i, (direction, start, end, packed) in enumerate(frames):
        buf = bytes.fromhex(packed)
        edges = [
            (bytes.fromhex(bus), int(pc)) for bus, pc in (line.split() for line in pins[start:end])
        ]
        if direction == "TX":
            # OUT PINS sends the seven low bits of each Rust DMA byte.
            beats = [
                b[0] & 127 for j, (b, pc) in enumerate(edges) if pc == 3 and edges[j - 1][1] != 3
            ]
            assert bytes(x << 1 for x in beats) == buf
            wire = bytes((lo & 15) | ((hi & 15) << 4) for lo, hi in zip(beats[::2], beats[1::2]))
            assert wire[:8] == b"\x55" * 7 + b"\xd5"
            total += len(wire) * 16 + 6
            mac = wire[8:]
            if i == 2:
                assert mac[12:14] == b"\x08\x00" and mac[23] == 6 and mac[47] == 2
                syn_seq = int.from_bytes(mac[38:42], "big")
                data["dma"] = [int.from_bytes(buf[k : k + 4], "little") for k in (0, 4)]
                data.update(syn=wire.hex(), tx_bus=[[b[0], b[2], pc] for b, pc in edges])
        else:
            # IN PINS samples the previous settled GPIO value before this tick.
            samples = [edges[j - 1][0][2] & 63 for j, (_, pc) in enumerate(edges) if pc in (4, 12)]
            assert len(samples) == 2 * len(buf)
            assert all(
                (n >> 4) == (j % 2 + 2 * (j >= len(samples) - 8)) for j, n in enumerate(samples)
            )
            assert (
                bytes((lo & 15) | ((hi & 15) << 4) for lo, hi in zip(samples[::2], samples[1::2]))
                == buf
            )
            assert buf[-4:] == bytes.fromhex("204000a5")
            mac = buf[:-4]
            if i == 1:
                assert mac[12:14] == b"\x08\x06" and mac[20:22] == b"\x00\x02"
                data["gateway"] = mac[6:12].hex(":")
            if i == 3:
                assert mac[47] == 0x12
                assert int.from_bytes(mac[42:46], "big") == (syn_seq + 1) % (1 << 32)
                data.update(status=buf[-4:].hex(), rx_bus=[[b[0], b[2], pc] for b, pc in edges])
        if i >= 2:
            end_ip = 14 + int.from_bytes(mac[16:18], "big")
            segment = mac[34 + 4 * (mac[46] >> 4) : end_ip]
            if segment:
                payloads.append((direction, segment))
        assert zlib.crc32(mac[:-4]) == int.from_bytes(mac[-4:], "little")
    assert total == halves and bytes.fromhex(data["syn"])[8:14].hex(":") == data["gateway"]
    # Record TCP payload sizes, never keys or encrypted records. Consecutive
    # packets in one direction may be split differently by the local socket.
    flights = []
    for direction, payload in payloads:
        if flights and flights[-1][0] == direction:
            flights[-1][1] += payload
        else:
            flights.append([direction, payload])
    assert [d for d, _ in flights] == ["TX", "RX", "TX", "RX"]
    assert flights[0][1][5] == 1 and flights[1][1][5] == 2  # ClientHello / ServerHello
    assert flights[3][1][0] == 23
    data["tcp_bytes"] = [len(buf) for _, buf in flights]
    return dict(data, sent=tx, received=rx, halves=halves, decrypted=decrypted)


class EthernetReplay(Trace):
    def __init__(self):
        fields = {f"{WORD}[{b}]": c for b, c in CHANNELS.items()}
        fields.update({FIFO: 3, SER: 1, TIMER: 0, TD: 2, "ui_in[7]": 0, "uo_out[6]": 2})
        super().__init__("eth", fields, SER)
        self.wire = bytes.fromhex(self.session["syn"])
        self.bits = [(b >> i) & 1 for b in self.wire for i in range(8)]
        self.tx = self.session["tx_bus"]
        self.rx = self.session["rx_bus"]
        self.status = int.from_bytes(bytes.fromhex(self.session["status"]), "little")
        self.image = [
            int(x, 16)
            for x in (ROOT / "compiler/proto-asm/examples/eth_10baset.hex").read_text().split()
        ]
        self.issue = next(i for i in range(len(self.tx)) if self.instruction(i * CLK)[0] == 31)
        self.start = next(i for i in range(len(self.tx)) if self.bit("uio_oe[1]", i * CLK + 22500))
        self.irq = next(i for i, (_, uo, pc) in enumerate(self.rx) if pc == 9)
        self.validate()

    def instruction(self, ps):
        t = ps // CLK * CLK
        return self.bus("exec_pc", 8, t), self.bus(WORD, 64, t)

    def validate(self):
        assert len(self.image) == len(self.disassembly) == 111
        assert [3, 547.68, 317.52, 564.0, 317.52] in self._serial_routes
        assert len(self.wire) == 80 and self.image[31] == sum(1 << b for b in CHANNELS)
        assert int.from_bytes(self.wire[-4:], "little") == zlib.crc32(self.wire[8:-4])
        assert self.status == 0xA5004020
        assert self.tx[208][2] == 0 and self.rx[self.irq][1] & 32
        # The close-up shows the first eight OUT strobes and one status read.
        assert [pc for _, _, pc in self.tx[208:282]] == [0, 1] + [2, 3, 3, 3, 3, 4, 4, 4, 5] * 8
        assert [pc for _, _, pc in self.rx[self.irq :]] == [9, 10] + [
            11,
            11,
            11,
            12,
            13,
            13,
            13,
            14,
        ] * 8 + [15]
        assert [ui for ui, _, _ in self.tx[211:282:9]] == [0x85, 0x95] * 4
        assert self.session["dma"] == [0x2A0A2A0A] * 2
        assert self.session["decrypted"] > 0
        assert [
            self.instruction(t * CLK)[0] for t in range(self.issue - 4, self.issue + 5)
        ] == list(range(27, 36))
        for i, (ui, uo, _) in enumerate(self.tx):
            assert (
                self.bus("ui_in", 8, i * CLK) == ui and self.bus("uo_out", 8, i * CLK + 22500) == uo
            )
            addr, word = self.instruction(i * CLK)
            if self.bit("u_core.u_sbb03.issue_valid", i * CLK):
                assert self.image[addr] == word, (i, addr)
        for j, bit in enumerate(self.bits):
            at = (self.start + 4 * j + 1) * CLK + 22500
            assert self.bit(TD, at) == 1 - bit and self.bit(TD, at + 2 * CLK) == bit, j
        assert all(
            self.bit(TD, (self.start + 4 * len(self.bits) + 1 + 2 * j) * CLK + 22500)
            for j in range(6)
        )
        assert not self.bit("uio_oe[1]", (self.start + 4 * len(self.bits)) * CLK + 22500)
        assert self.bus(SHIFT, 32, self.issue * CLK + 22500) == int.from_bytes(
            self.wire[:4], "little"
        )
        assert self.bus(COUNT, 3, self.issue * CLK) == 1

    def clock(self):
        # Optical time in seconds, simulation time in nanoseconds.
        i, b = self.issue, self.start
        return [
            (t, 25 * k)
            for t, k in [
                (0, 0),
                (9.5, 199),
                (10.2, 208),
                (11.3, 211),
                (12.3, 214),
                (14.6, 236),
                (17.9, 281),
                (18.6, 284),
                (20, i - 7),
                (21.3, i - 2),
                (22.4, i),
                (24.3, i + 0.36),
                (25.8, i + 0.91),
                (27, b + 3),
                (29.2, b + 16),
                (31.7, b + 32),
                (33.8, b + 117),
                (35.2, b + 140),
                (36.6, b + 224),
                (38, b + 256),
                (40.7, b + 2560),
                (41.8, len(self.tx) - 1),
                (59, len(self.tx) - 0.1),
            ]
        ]

    def rx_tick(self, t):
        from film import curve

        return int(
            curve(
                t,
                [
                    (41.8, 0),
                    (42.7, 540),
                    (43.65, self.irq - 2),
                    (44.4, self.irq),
                    (46.05, len(self.rx) - 1),
                ],
            )
        )

    def levels(self, t, cam):
        if t < 9.8 or t > 47.15:
            return -65536
        if t < 41.8:
            ui, uo, _ = self.tx[cam.ps // CLK]
        else:
            ui, uo, _ = self.rx[self.rx_tick(t)]
        return -(65536 + ui + (uo << 8))


if __name__ == "__main__":
    s = EthernetReplay()
    print(
        f"PASS TCP SYN: {len(s.tx)} SDF cycles, PC 31 at {s.issue}, TD+ at {s.start}, {len(s.bits) * 2} half-bits"
    )
    print(
        f"RX PIO IRQ at {s.irq}, status {s.status:08X}, HTTP 200 / {s.session['decrypted']} bytes"
    )
