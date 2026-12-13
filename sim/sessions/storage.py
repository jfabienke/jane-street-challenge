"""Clocked sessions over the simulated core pins. Both peers advance only on observed bus edges."""
import binascii
from collections import deque
import random

from core import Core
from stream import bits, pack


class Link:
    def __init__(self, name, peer, period):
        self.core = c = Core(name)
        c.config((7, 64), (8, period), (14, period//2), (2, 3), (0, 1))
        c.run(40)
        # CH2 is a host-controlled open-drain start/stop override on SDA.
        c.config((0x3a, 0), (0x34, 6), (0x35, 1), (0x31, 1), (0x33, 4))
        c.peer = peer
        self.peer = peer
        c.run(8)

    def transfer(self, n, value=0, drive=1, pin=0):
        c = self.core
        assert 1 <= n <= 32
        c.config((0x15, pin), (0x11, n % 32), (0x13, n % 32), (0x31, drive))
        before = self.peer.edges
        c.push(value << (32-n))
        result = c.pop()
        assert self.peer.edges - before == n
        assert c.read(3) == 0, "FIFO fault or unconsumed word"
        return result

    def read(self, n, pin=0):
        stream = []
        while n:
            width = min(n, 32)
            stream += bits(self.transfer(width, pin=pin), width)
            n -= width
        return stream


def crc7(v, n):
    # Polynomial division over the host bit string.
    v <<= 7
    for i in reversed(range(n)):
        if v & (128 << i):
            v ^= 0x89 << i
    return v


def card_crc(stream, width, poly):
    reg = 0
    for x in stream:
        feedback = x ^ (reg >> (width-1))
        reg = (reg << 1) & ((1 << width)-1)
        if feedback:
            reg ^= poly
    return reg


class Card:
    """Single SDHC card. CMD and DAT0 are separate wires, idle high."""
    def __init__(self):
        self.edges = self.prev = 0
        self.cmd = []
        self.reply, self.data = deque(), deque()
        self.state, self.app, self.attempt = "idle", False, 0
        self.fault = None
        self.blocks = {k: random.Random(k).randbytes(512) for k in (3, 17)}

    def dispatch(self):
        frame = self.cmd
        self.cmd = []
        assert frame[:2] == [0, 1] and frame[-1] == 1
        assert card_crc(frame[:-8], 7, 9) == pack(frame[-8:-1])
        cmd, arg = pack(frame[2:8]), pack(frame[8:40])
        response, code = 0, cmd
        if cmd == 0:
            assert self.edges >= 74 + 48
            self.state = "idle"
            return
        if cmd == 8:
            assert self.state == "idle" and arg == 0x1aa
            response = arg
        elif cmd == 55:
            assert self.state == "idle" and arg == 0
            self.app, response = True, 32
        elif cmd == 41:
            assert self.app and arg & (1 << 30)
            self.attempt += 1
            self.app = False
            code, response = 63, 0x00ff8000
            if self.attempt > 1:
                self.state, response = "ready", 0xc0ff8000
        elif cmd == 2:
            assert self.state == "ready"
            self.state = "ident"
            cid = bits(0x134142434445464701010203040123, 120)
            self.reply.extend([1]*4 + bits(63, 8) + cid + bits(card_crc(cid, 7, 9), 7) + [1])
            return
        elif cmd == 3:
            assert self.state == "ident"
            self.state, response = "standby", 0x12340500
        elif cmd == 7:
            assert self.state == "standby" and arg == 0x12340000
            self.state, response = "transfer", 0x700
        elif cmd == 17:
            assert self.state == "transfer" and arg in self.blocks
            response = 0x900
            body = [b for byte in self.blocks[arg] for b in bits(byte, 8)]
            checksum = card_crc(body, 16, 0x1021)
            if self.fault == "data":
                checksum ^= 1
            self.data.extend([1]*60 + [0] + body + bits(checksum, 16) + [1])
        else:
            raise AssertionError(cmd)
        head = bits(code, 8) + bits(response, 32)
        check = 127 if cmd == 41 else card_crc(head, 7, 9)
        self.reply.extend([1]*4 + head + bits(check ^ (self.fault == "response"), 7) + [1])
        self.fault = None

    def __call__(self, out, oe):
        clk = (out >> 1) & 1
        if self.reply and clk and not self.prev:
            assert not (oe & 1), "CMD contention"
        cmd = out & 1 if oe & 1 else self.reply[0] if self.reply else 1
        dat = self.data[0] if self.data else 1
        if clk and not self.prev:
            self.edges += 1
            if self.data:
                self.data.popleft()
            if self.reply:
                self.reply.popleft()
            elif oe & 1 and (self.cmd or not cmd):
                self.cmd.append(cmd)
                if len(self.cmd) == 48:
                    self.dispatch()
        self.prev = clk
        return (dat << 2) | (clk << 1) | cmd


class SDBus(Link):
    def command(self, cmd, arg=0):
        head = ((64 | cmd) << 32) | arg
        frame = (head << 8) | (crc7(head, 40) << 1) | 1
        self.transfer(32, frame >> 16, 2)
        self.transfer(16, frame & 65535, 2)
        if cmd == 0:
            self.read(8)
            return
        for _ in range(64):
            if self.transfer(1) == 0:
                break
        else:
            raise TimeoutError("no response start")
        resp = [0] + self.read(135 if cmd == 2 else 47)
        assert resp[-1] and pack(resp[:8]) == (63 if cmd in (2, 41) else cmd)
        payload = resp[8:-8]
        if cmd == 41:
            assert pack(resp[-8:]) == 255
        else:
            source = payload if cmd == 2 else resp[:-8]
            if crc7(pack(source), len(source)) != pack(resp[-8:-1]):
                raise ValueError("response CRC")
        self.read(8)
        return pack(payload)

    def block(self, index):
        assert self.command(17, index) == 0x900
        for _ in range(256):
            if self.transfer(1, pin=2) == 0:
                break
        else:
            raise TimeoutError("no data start")
        block = b"".join(self.transfer(32, pin=2).to_bytes(4, "big") for _ in range(128))
        checksum = self.transfer(16, pin=2)
        assert self.transfer(1, pin=2) == 1
        self.read(8)
        if checksum != binascii.crc_hqx(block, 0):
            raise ValueError("data CRC")
        return block


def sd():
    card = Card()
    link = SDBus("sdcard_sd", card, 126)
    link.read(80)
    link.command(0)
    card.fault = "response"
    try:
        link.command(8, 0x1aa)
    except ValueError as exc:
        assert str(exc) == "response CRC"
    else:
        raise AssertionError("corrupt R7 accepted")
    assert link.command(8, 0x1aa) == 0x1aa
    for _ in range(4):
        assert link.command(55) & 32
        ocr = link.command(41, 0x40ff8000)
        if ocr & (1 << 31):
            break
    assert ocr >> 30 == 3 and card.attempt == 2
    assert link.command(2) == 0x134142434445464701010203040123
    rca = link.command(3) & 0xffff0000
    assert link.command(7, rca) == 0x700
    link.core.config((8, 20), (14, 10))
    card.fault = "data"
    try:
        link.block(3)
    except ValueError as exc:
        assert str(exc) == "data CRC"
    else:
        raise AssertionError("corrupt block accepted")
    for index in (3, 17):
        assert link.block(index) == random.Random(index).randbytes(512)
    print("PASS native SD init, response CRC, two 512-byte blocks, CRC-16 fault and retry")


class Target:
    """One unaddressed I3C Basic target. Capture the controller from the bus."""
    identity = 0x123456789abc_0201

    def __init__(self):
        self.edges = 0
        self.last = (1, 1)
        self.active = self.assigning = False
        self.address = None
        self.value = 0x5a
        self.samples = []
        self.pending = deque()
        self.drive = 1

    def sample(self, level, enabled):
        self.samples.append(level)
        n = len(self.samples)
        if n <= 8:
            assert not (level and enabled), "address drove high"
        if n < 8:
            return
        if n == 8:
            self.header = pack(self.samples)
            ack = self.header == 0xfc or (self.assigning and self.header == 0xfd)
            ack |= self.header >> 1 == self.address
            self.pending.append(int(not ack))
        elif n == 9:
            assert not enabled
            if self.header == 0xfd and self.assigning:
                self.pending.extend(bits(self.identity, 64))
            elif self.header & 1 and not level:
                self.pending.extend(bits(self.value, 8) + [0])
        elif self.header == 0xfd and self.assigning:
            if n <= 73:
                assert not enabled
            elif n == 81:
                addr = pack(self.samples[-8:])
                assert sum(self.samples[-8:]) % 2 == 1
                self.address = addr >> 1
                self.pending.append(0)
            elif n == 82:
                assert not enabled
                self.assigning = False
        elif not (self.header & 1) and not self.samples[8] and n <= 18:
            assert enabled, "missing push-pull drive"
            if n == 18:
                assert sum(self.samples[-9:]) % 2 == 1
                value = pack(self.samples[-9:-1])
                if self.header == 0xfc:
                    assert value == 7
                    self.assigning = True
                else:
                    self.value = value

    def __call__(self, out, oe):
        clk = (out >> 1) & 1 if oe & 2 else 1
        data = (out & 1) if oe & 1 else 1
        old_clk, old_data = self.last
        if not clk:
            self.drive = self.pending[0] if self.pending else 1
        data &= self.drive
        if old_clk and clk and data != old_data:
            self.active = not data
            self.samples.clear()
        if clk and not old_clk:
            self.edges += 1
            if self.active:
                if self.pending:
                    assert not (oe & 1), "controller driving target slot"
                    self.pending.popleft()
                self.sample(data, bool(oe & 1))
        self.last = clk, data
        return (clk << 1) | data


class I3C(Link):
    def start(self):
        # Release SDA, raise SCL, pull SDA down, then take SCL low.
        self.core.config((0x31, 1), (0x33, 1), (0x35, 3), (0x33, 4), (0x35, 1))

    def stop(self):
        self.core.config((0x31, 1), (0x35, 3), (0x33, 1), (0x35, 1))
        assert self.peer.last == (1, 1) and not self.peer.active

    def address(self, byte):
        self.start()
        return (self.transfer(9, (byte << 1) | 1, 3) & 1) == 0

    def send(self, value):
        self.transfer(9, (value << 1) | (1 ^ (value.bit_count() & 1)), 4)


def i3c():
    target = Target()
    bus = I3C("i3c", target, 24)
    assert bus.address(0xfc)
    bus.send(0x07)  # ENTDAA
    assert bus.address(0xfd)
    assert pack(bus.read(64)) == 0x123456789abc0201
    address = 0x32
    assigned = (address << 1) | (1 ^ (address.bit_count() & 1))
    assert bus.transfer(9, (assigned << 1) | 1, 3) & 1 == 0
    bus.stop()
    assert target.address == address
    assert not bus.address(0x66)
    bus.stop()
    for value in (0x00, 0x95, 0xff):
        assert bus.address(address << 1)
        bus.send(value)
        bus.stop()
        assert bus.address((address << 1) | 1)
        assert bus.transfer(9) == value << 1  # final T=0
        bus.stop()
    print("PASS I3C single-target ENTDAA, absent-address NACK, private write/read")


if __name__ == "__main__":
    i3c()
    sd()
