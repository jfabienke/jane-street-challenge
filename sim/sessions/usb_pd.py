"""USB PD 2.0 fixed supply contract. The source and sink are behavioral policy
engines. Only the sink's serial traffic traverses the core. No power is applied.
"""
import struct
import zlib

from stream import Stream, bits, pack

CODES = (30, 9, 20, 21, 10, 11, 14, 15, 18, 19, 22, 23, 26, 27, 28, 29)
GOOD_CRC, CAPABILITIES, REQUEST, ACCEPT, REJECT, READY = 1, 1, 2, 3, 4, 6


def packet(source, kind, message_id, objects=(), damage=False):
    header = kind | 0x40 | (0x120 if source else 0) | (message_id << 9) | (len(objects) << 12)
    body = struct.pack("<H" + "I"*len(objects), header, *objects)
    body += struct.pack("<I", zlib.crc32(body) ^ int(damage))
    symbols = [24, 24, 24, 17]
    for b in body:
        symbols.extend([CODES[b & 15], CODES[b >> 4]])
    symbols.append(13)
    encoded = [0, 1]*32
    for s in symbols:
        encoded += bits(s, 5)[::-1]
    level, waveform = 0, []
    for bit in encoded:
        level ^= 1
        waveform.append(level)
        level ^= bit
        waveform.append(level)
    return waveform + [1-level]


def decode(cells, source):
    """Recover symbols and verify the reflected CRC residue bit by bit."""
    assert len(cells) % 2 == 1 and cells[0] == 1
    assert all(cells[i] != cells[i+1] for i in range(1, len(cells)-1, 2))
    stream = [a ^ b for a, b in zip(cells[::2], cells[1::2])]
    assert stream[:64] == [0, 1]*32 and (len(stream)-64) % 5 == 0
    syms = [pack(stream[i:i+5][::-1]) for i in range(64, len(stream), 5)]
    assert syms[:4] == [24,24,24,17] and syms[-1] == 13
    nibbles = [CODES.index(s) for s in syms[4:-1]]
    body = bytes(lo + 16*hi for lo, hi in zip(nibbles[::2], nibbles[1::2], strict=True))
    crc = 0xffffffff
    for byte in body:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ (0xedb88320 if crc & 1 else 0)
    if crc != 0xdebb20e3:
        return None
    h = int.from_bytes(body[:2], "little")
    assert h & 0x81e0 == (0x160 if source else 0x40)
    assert len(body) == 6 + 4*(h >> 12)
    return h & 31, (h >> 9) & 7, struct.unpack("<" + "I"*(h >> 12), body[2:-4])


class Source:
    """Independent source peer checks the position and both RDO currents."""
    def __init__(self):
        self.offer = (100 << 10) | 150   # 5 V, 1.5 A
        self.state = "advertise"
        self.mid = self.next_sink_id = self.applied = 0

    def request(self, cells):
        kind, seq, (rdo,) = decode(cells, False)
        assert kind == REQUEST
        if seq == self.next_sink_id:
            assert self.state == "request"
            assert rdo >> 28 == 1
            maximum, operating = rdo & 1023, (rdo >> 10) & 1023
            self.state = "accept" if 0 < operating <= maximum <= (self.offer & 1023) else "reject"
            self.last_request = rdo
            self.next_sink_id = (seq+1) % 8
            self.applied += 1
        else:
            assert seq == (self.next_sink_id-1) % 8 and rdo == self.last_request
        return packet(True, GOOD_CRC, seq)

    def send(self, damage=False):
        kind = {"advertise": CAPABILITIES, "accept": ACCEPT, "reject": REJECT, "ready": READY}
        objects = (self.offer,) if self.state == "advertise" else ()
        return packet(True, kind[self.state], self.mid, objects, damage)

    def acknowledge(self, cells):
        assert decode(cells, False) == (GOOD_CRC, self.mid, ())
        self.mid = (self.mid+1) % 8
        self.state = {"advertise": "request", "accept": "ready", "ready": "contract",
                      "reject": "advertise"}[self.state]


def negotiate():
    link, source = Stream("usb_pd"), Source()
    next_id = 0

    def receive(expected, damage=False):
        nonlocal next_id
        message = decode(link.receive(source.send(damage)), True)
        if damage:
            assert message is None
            return
        kind, seq, objects = message
        assert (kind, seq) == (expected, next_id)
        source.acknowledge(link.send(packet(False, GOOD_CRC, seq)))
        next_id = (next_id+1) % 8
        return objects

    receive(CAPABILITIES, damage=True)
    assert source.state == "advertise" and source.mid == 0
    for seq, current in enumerate((200, 100)):
        offer, = receive(CAPABILITIES)
        assert offer >> 30 == 0 and ((offer >> 10) & 1023)*50 == 5000
        # First exercise rejection, then request 1 A from the advertised PDO.
        request = packet(False, REQUEST, seq, [(1 << 28) | (current << 10) | current])
        ack = source.request(link.send(request))
        if seq == 1:
            # Drop this GoodCRC. Retransmit the same message ID with no
            # second policy transition in the peer.
            ack = source.request(link.send(request))
        assert source.applied == seq+1
        assert decode(link.receive(ack), True) == (GOOD_CRC, seq, ())
        if seq == 0:
            assert receive(REJECT) == ()
            assert source.state == "advertise"
    assert receive(ACCEPT) == ()
    assert receive(READY) == () and source.state == "contract"
    print("PASS PD 2.0 simulated 5 V / 1 A contract, bad CRC, Reject, GoodCRC loss and retry")


if __name__ == "__main__":
    negotiate()
