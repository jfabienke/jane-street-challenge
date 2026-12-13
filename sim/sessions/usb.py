"""Two copies of the frozen core on one simulated low-speed USB bus."""
from core import Core

SETUP, IN, OUT = 0x2d, 0x69, 0xe1
ACK, NAK, DATA0, DATA1 = 0xd2, 0x5a, 0xc3, 0x4b
T = 16


def crc(v, n, width, poly):
    r = (1 << width) - 1
    for i in range(n):
        r = (r >> 1) ^ (poly if ((v >> i) ^ r) & 1 else 0)
    return r


def data(pid, payload):
    check = crc(int.from_bytes(payload, "little"), 8 * len(payload), 16, 0xa001) ^ 65535
    return bytes([128, pid]) + payload + check.to_bytes(2, "little")


def token(pid, address, ep):
    field = address | (ep << 7)
    field |= (31 ^ crc(field, 11, 5, 0x14)) << 11
    return bytes([128, pid]) + field.to_bytes(2, "little")


def transmit(c, packet):
    for i in range(0, len(packet), 4):
        c.push(int.from_bytes(packet[i:i+4], "little"))


def drive(c, shift):
    oe, out = c.oe >> shift, c.out >> shift
    if not oe & 1:
        return None
    j = out & 1
    k = 1 - j if c.oe & c.out & 128 else (out >> 1) & 1
    assert (j, k) != (1, 1)
    return j | (k << 1)


def decode(wave):
    # Independent wire monitor samples mid-bit, including the SYNC octet.
    assert wave[-2*T:] == [0] * (2*T) and 0 not in wave[:-2*T], "invalid SE0"
    prev, ones, value, n = 1, 0, 0, 0
    for state in wave[T//2::T]:
        if state == 0:
            break
        bit = int(prev == state)
        prev = state
        if ones == 6:
            assert bit == 0
            ones = 0
            continue
        ones = ones + 1 if bit else 0
        value |= bit << n
        n += 1
    assert n % 8 == 0 and value & 255 == 128, (n, hex(value))
    return value.to_bytes(n//8, "little")


class Cable:
    def __init__(self):
        self.h, self.d = Core("usb_ls_host"), Core("usb_ls_device")
        self.packets, self.wave = [], []
        self.turnarounds = []
        self.last_eop = None
        self.attached = False
        self.reset = 0
        for c in (self.h, self.d):
            c.run = self.run
            c.config((8, T), (11, T), (14, T//2), (2, 3), (4, 16))
        self.d.config((7, 0x60), (0, 1))
        self.h.config((7, 0xa0), (0, 1))
        self.run(100)
        self.attached = True
        self.h.wait(128)
        assert self.reset >= 2*T and self.h.pop(True) >> 24 == 0x20
        self.clear()

    def clear(self):
        self.h.write(5, self.h.read(5))

    def run(self, n):
        for _ in range(n):
            h, d = drive(self.h, 4), drive(self.d, 0)
            assert h is None or d is None, "bus contention"
            wire = h if h is not None else d if d is not None else int(self.attached)
            if self.attached:
                if not self.wave and wire == 2:
                    self.owner = "H" if h is not None else "D"
                    if self.owner == "D":
                        latency = self.h.cycles - self.last_eop
                        assert 2*T <= latency <= 7.5*T, latency
                        self.turnarounds.append(latency)
                if wire == 2 or self.wave:
                    assert self.owner == ("H" if h is not None else "D") or wire == 1
                    if wire == 1 and self.wave[-1] == 0:
                        self.last_eop = self.h.cycles
                        self.packets.append((self.owner, decode(self.wave)))
                        self.wave.clear()
                    else:
                        self.wave.append(wire)
                elif wire == 0:
                    self.reset += 1
            self.h.edge(wire << 4)
            self.d.edge(wire)

    def transfer(self, pid, address, ep, reply, follow=None, corrupt=False):
        h, d = self.h, self.d
        self.packets.clear()
        tok = token(pid, address, ep)
        expect = int.from_bytes(tok[1:], "little")
        digest = int(f"{crc(expect, 24, 16, 0xa001):016b}"[::-1], 2)
        mode = {SETUP: 1, OUT: 2, IN: 3 if len(reply) == 6 else 0}[pid]
        control = {2: 1, 4: 1, 6: 0x41, 8: 0xc1, 12: 0xc1}[len(reply)]
        d.config((0x48, expect), (0x49, expect >> 8), (0x29, digest),
                 (0x2a, digest >> 8), (0x10, control), (0x11, 16 if len(reply)==2 else 0),
                 (7, 32 | (mode << 6)))
        transmit(d, reply)
        h.write(7, {SETUP: 0x20, OUT: 0xe0, IN: 0x60 if len(reply) in (6,12) else 0xa0}[pid])
        if pid == IN and reply == bytes([128, NAK]):
            bad_crc5 = tok[:-1] + bytes([tok[-1] ^ 0x80])
            for wrong in (token(IN, address + 1, ep), bad_crc5):
                transmit(h, wrong)
                h.wait(128)
                self.clear()
                assert self.packets == [("H", wrong)]
                assert h.pop(True) >> 24 == 0x12
                assert d.pop() == int.from_bytes(wrong[1:], "little")
                self.packets.clear()
        transmit(h, tok)
        if follow:
            transmit(h, follow)
        h.allow_trap = corrupt and pid == IN
        h.wait(128)
        self.clear()
        h.allow_trap = False
        expected = [("H", tok)]
        if follow:
            expected.append(("H", follow))
        if corrupt and pid == SETUP:
            # The device captured the damaged DATA0 but must withhold ACK.
            assert self.packets == expected
            assert h.pop(True) >> 24 == 0x12 and d.pop() == expect
            raw = b"".join(d.pop().to_bytes(n, "little") for n in (3, 4, 4))
            assert raw == follow[1:] and d.read(3) == 0
            return
        expected.append(("D", reply))
        if pid == IN and len(reply) > 2 and not corrupt:
            expected.append(("H", bytes([128, ACK])))
        assert self.packets == expected, (self.packets, expected, hex(d.read(3)), hex(h.read(3)))
        assert d.pop() == expect
        if follow:
            raw = b"".join(d.pop().to_bytes(n, "little") for n in ([3,4,4] if pid == SETUP else [3]))
            assert raw == follow[1:]
            return_data = raw[1:-2]
        if corrupt:
            assert h.pop() == reply[1]
            assert h.pop() == int.from_bytes(reply[2:6], "little")
            assert h.pop() == int.from_bytes(reply[6:10], "little")
            assert h.pop() == int.from_bytes(reply[10:], "little")
            assert h.pop(True) >> 24 == 0x13
            self.run(130*T)
            assert h.read(1) & 2 == 0
            return
        assert h.pop() == reply[1]
        if len(reply) == 2:
            assert h.pop(True) >> 24 == 0x10
        else:
            sizes = {4:[2], 6:[4], 8:[2,2,2], 12:[4,4,2]}[len(reply)]
            result = b"".join(h.pop().to_bytes(n,"little") for n in sizes)
            assert result == reply[2:], result
            assert h.pop(True) >> 24 == 0x11
        assert h.read(3) == d.read(3) == 0
        if follow:
            return return_data
        return result[:-2] if len(reply) > 2 else None


# Fixed-size endpoint profile. Host firmware stages one transfer at a time.
DEVICE = bytes.fromhex("12 01 00 02 00 00 00 08 3a 09 10 25 00 01 00 00 00 01")
REPORT = bytes.fromhex("05 01 09 02 a1 01 09 01 a1 00 05 09 19 01 29 03 15 00 25 01 "
                       "95 03 75 01 81 02 95 01 75 05 81 03 05 01 09 30 09 31 09 38 "
                       "15 81 25 7f 75 08 95 03 81 06 c0 c0")
CONFIG = bytes.fromhex("09 02 22 00 01 01 00 80 32 09 04 00 00 01 03 01 02 00 "
                       "09 21 11 01 00 01 22 34 00 07 05 81 03 04 00 0a")
HANDSHAKE = bytes([128, ACK])


class Mouse:
    def __init__(self, cable):
        self.address, self.configuration = 0, 0
        self.bus = cable

    def control(self, request, inject=False):
        bus = self.bus
        # The device-side policy interprets the bytes actually recovered by
        # the second core, never the caller's request object.
        if inject:
            good = data(DATA0, request)
            bad = good[:-1] + bytes([good[-1] ^ 1])
            bus.transfer(SETUP, self.address, 0, HANDSHAKE, bad, corrupt=True)
        setup = bus.transfer(SETUP, self.address, 0, HANDSHAKE, data(DATA0, request))
        op = setup[1]
        if op in (5, 9):
            assert setup[0] == 0 and not any(setup[3:])
            assert bus.transfer(IN, self.address, 0, data(DATA1, b"")) == b""
            if op == 5:
                self.address = setup[2]
            else:
                self.configuration = setup[2]
            return
        assert op == 6 and setup[0] in (0x80, 0x81)
        descriptor = {1: DEVICE, 2: CONFIG, 0x22: REPORT}[setup[3]]
        payload = descriptor[:int.from_bytes(setup[6:], "little")]
        received = bytearray()
        for i in range(0, len(payload), 8):
            reply = data(DATA0 if i & 8 else DATA1, payload[i:i+8])
            if inject and i == 0:
                broken = reply[:-1] + bytes([reply[-1] ^ 1])
                bus.transfer(IN, self.address, 0, broken, corrupt=True)
            received += bus.transfer(IN, self.address, 0, reply)
        bus.transfer(OUT, self.address, 0, HANDSHAKE, data(DATA1, b""))
        return bytes(received)

    def poll(self):
        assert self.address and self.configuration == 1
        self.bus.transfer(IN, self.address, 1, bytes([128, NAK]))
        report = bytes.fromhex("01 0c fb 01")
        return self.bus.transfer(IN, self.address, 1, data(DATA0, report))


def enumerate_mouse():
    bus = Cable()
    mouse = Mouse(bus)
    descriptor = mouse.control(bytes.fromhex("80 06 00 01 00 00 12 00"), inject=True)
    assert descriptor[:2] == bytes([18, 1]) and descriptor[7] == 8
    assert descriptor[8:12] == bytes.fromhex("3a 09 10 25")
    mouse.control(bytes.fromhex("00 05 05 00 00 00 00 00"))
    assert mouse.address == 5
    cfg = mouse.control(bytes.fromhex("80 06 00 02 00 00 22 00"))
    assert len(cfg) == cfg[2] == 34 and cfg[-5:] == bytes([129,3,4,0,10])
    mouse.control(bytes.fromhex("00 09 01 00 00 00 00 00"))
    report = mouse.control(bytes.fromhex("81 06 00 22 00 00 34 00"))
    assert len(report) == cfg[25] == 52 and report[-2:] == bytes([192,192])
    assert mouse.poll() == bytes([1, 12, 251, 1])
    bus.attached = False
    bus.run(100)
    assert not drive(bus.h, 4) and not drive(bus.d, 0)
    print(f"PASS USB device/config/HID descriptors, address, configuration, corrupt retry, "
          f"NAK and mouse report ({len(bus.turnarounds)} replies, "
          f"{min(bus.turnarounds)}..{max(bus.turnarounds)} clocks)")


if __name__ == "__main__":
    # Disconnect and emulate board reset and firmware reload before reconnect.
    enumerate_mouse()
    enumerate_mouse()
