"""Base-ID CAN FD sessions at a single nominal rate. Host-side FD codecs."""
from stream import Stream, bits, pack

LENGTHS = (*range(9), 12, 16, 20, 24, 32, 48, 64)
POLY = {17: 0x1685b, 21: 0x102899}


def frame(identifier, payload, fault=None):
    """Emit the stuffed portion, CRC delimiter, released ACK, EOF and IFS."""
    assert 0 <= identifier < 2048
    raw = [0] + bits(identifier, 11) + [0, 0, 1, 0, 0, 0]  # RRS, IDE, FDF, res, BRS, ESI
    raw += bits(LENGTHS.index(len(payload)), 4)
    for byte in payload:
        raw += bits(byte, 8)
    body = []
    for bit in raw:
        if len(body) >= 5 and len(set(body[-5:])) == 1:
            body.append(1 - body[-1])
        body.append(bit)

    count = (len(body) - len(raw)) % 8
    sbc = bits(count ^ (count >> 1), 3)
    sbc.append(sum(sbc) % 2)
    width = 17 if len(payload) <= 16 else 21
    crc = 1 << (width - 1)
    for bit in body + sbc:
        feedback = bit ^ (crc >> (width-1))
        crc = ((crc << 1) & ((1 << width)-1)) ^ (POLY[width] if feedback else 0)
    field = sbc + bits(crc ^ int(fault == "CRC"), width)
    first_fixed = len(body)
    for i, bit in enumerate(field):
        if i % 4 == 0:
            body.append(1 - body[-1])
        body.append(bit)
    if fault == "fixed":
        body[first_fixed] ^= 1
    if fault == "count":
        body[first_fixed+1] ^= 1
    return body + [1]*13


def decode(wire):
    """Independent receive path. Recover DLC before locating SBC and CRC.
    Check a polynomial remainder over the received bits including the CRC.
    """
    raw = []
    i = run = stuff = 0
    end = 22
    while len(raw) < end:
        b = wire[i]
        if run == 5:
            if b == wire[i-1]:
                raise ValueError("dynamic")
            stuff += 1
            run = 1
        else:
            run = run+1 if i and b == wire[i-1] else 1
            raw.append(b)
        i += 1
        if len(raw) == 22:
            end = 22 + LENGTHS[pack(raw[18:22])] * 8
    if raw[0] or raw[12:18] != [0, 0, 1, 0, 0, 0]:
        raise ValueError("format")
    data = bytes(pack(raw[j:j+8]) for j in range(22, end, 8))
    width = 21 if len(data) > 16 else 17
    coded = wire[:i]
    field = []
    for j in range(4+width):
        if j % 4 == 0:
            if wire[i] == wire[i-1]:
                raise ValueError("fixed")
            i += 1
        field.append(wire[i])
        i += 1
    if sum(field[:4]) % 2 or (0,1,3,2,7,6,4,5)[pack(field[:3])] != stuff % 8:
        raise ValueError("count")
    dividend = pack(coded + field) ^ (1 << (len(coded) + 4 + width-1))
    divisor = (1 << width) | POLY[width]
    while dividend.bit_length() > width:
        dividend ^= divisor << (dividend.bit_length()-width-1)
    if dividend:
        raise ValueError("CRC")
    if len(wire) != i+13 or wire[i] != 1 or wire[i+2:] != [1]*11:
        raise ValueError("delimiter")
    return pack(raw[1:12]), data


class Peer:
    """Resolve the ACK slot only after validating the sampled TXD prefix."""
    def __init__(self, length, silent=False):
        self.slot = length-12
        self.silent = silent
        self.message = self.error = None

    def __call__(self, bit, wave):
        offset = len(wave)-1 - 50*self.slot
        if offset == 0:
            try:
                self.message = decode(wave[25::50] + [1]*12)
            except ValueError as exc:
                self.error = str(exc)
        if 0 <= offset < 50 and self.message and not self.silent:
            return 0
        return bit


def exercise():
    link = Stream("can_fd")
    for n in LENGTHS:
        payload = bytes((0, 255, 31, 170, 85, 128, 0, 15)[i % 8] for i in range(n))
        for fault in ("CRC", "fixed", "count", "lost ACK", None):
            sent = frame(0x136, payload, fault)
            peer = Peer(len(sent), silent=fault == "lost ACK")
            echo = link.send(sent, peer)
            # ACK is observed through the core's RX FIFO, including a retry
            # after an otherwise valid unacknowledged transfer.
            assert echo[:-12] == sent[:-12] and echo[-11:] == [1]*11
            assert echo[-12] == int(fault is not None)
            if fault in ("CRC", "fixed", "count"):
                assert peer.error == fault and peer.message is None
            else:
                assert peer.message == (0x136, payload)

        # A second talker sends the response. The scripted bus includes the
        # ACK from another node. The DUT is a listener on this leg.
        answer = payload[::-1]
        for fault in ("CRC", None):
            sent = frame(0x341, answer, fault)
            if not fault:
                sent[-12] = 0
            received = link.receive(sent)
            try:
                response = decode(received)
            except ValueError as exc:
                assert fault and str(exc) == fault
            else:
                assert fault is None and response == (0x341, answer)
    # This identifier forces a dynamic stuff bit directly after SOF + 0000.
    broken = frame(0, b"")
    assert broken[:6] == [0]*5 + [1]
    broken[5] = 0
    peer = Peer(len(broken))
    assert link.send(broken, peer)[-12] == 1 and peer.error == "dynamic"
    print("PASS CAN FD 16 DLCs, CRC-17/21, SBC, fixed stuffing, lost ACK and retry")


if __name__ == "__main__":
    exercise()
