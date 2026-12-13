"""Half-duplex pin adapter for the CAN FD and PD transparent stream modes."""
from core import Core


def bits(value, n):
    return [value >> i & 1 for i in reversed(range(n))]


def pack(seq):
    word = 0
    for bit in seq:
        word = word * 2 + bit
    return word


class Stream:
    def __init__(self, name):
        self.pd = name == "usb_pd"
        self.idle = int(not self.pd)
        self.core = Core(name)
        self.bus = None
        self.wave = []
        self.core.peer = self.sample
        self.core.config((7, 0x60), (4, 16), (0, 1))
        self.core.run(40)

    def sample(self, out, oe):
        if oe & 1:
            self.wave.append(out & 1)
            if not self.pd and self.bus:
                return self.bus(out & 1, self.wave)
        return self.idle

    def send(self, cells, bus=None):
        c = self.core
        self.bus = bus
        if bus:
            c.write(0x12, 0x15)  # Sample the resolved CAN bus on Timer 0.
        c.write(2, 1)
        echo = []

        def drain():
            c.write(2, 3)
            c.wait(64, 2000)
            echo.extend(bits(c.pop(), 32))
            c.write(2, 1)

        self.wave.clear()
        padded = cells + [self.idle] * (-len(cells) % 32)
        for i in range(0, len(padded), 32):
            if bus and i >= 96:
                drain()
            c.wait(64)
            c.push(pack(padded[i:i+32]))
        c.wait(128, 100000)
        if bus:
            while len(echo) < len(padded):
                drain()
            c.write(0x12, 0)
        c.write(5, c.read(5))
        assert c.read(3) == 0
        # The independent peer uses an ideal 50 MHz / 600 kHz clock for
        # PD half-bits, or 50 clocks per CAN bit. No word resynchronization.
        period = 250/3 if self.pd else 50
        assert abs(len(self.wave) - len(padded)*period) < 4, (len(self.wave), len(padded)*period)
        received = [self.wave[int((i+0.5)*period)] for i in range(len(padded))]
        assert received == padded
        return (echo if bus else received)[:len(cells)]

    def receive(self, cells):
        c = self.core
        c.config((2, 3), (7, 0xe0))
        c.run(40)
        start = c.cycles

        def drive(out, oe):
            assert not oe & 1
            clocks = c.cycles - start
            i = clocks * 3 // 250 if self.pd else clocks // 50
            return cells[i] if i < len(cells) else self.idle

        c.peer = drive
        rx = []
        while len(rx) < len(cells):
            if len(rx) + 32 >= len(cells):
                c.write(7, 0x60)  # Stop after the last complete word.
            c.wait(64, 3000)
            rx += bits(c.pop(), 32)
        c.peer = self.sample
        assert c.read(3) == 0 and not c.uo & 64
        assert rx[len(cells):] == [self.idle] * (len(rx) - len(cells))
        return rx[:len(cells)]
