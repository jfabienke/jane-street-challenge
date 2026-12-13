"""Drive the frozen core through its nibble bus. Call peer once per core clock."""
import ctypes as ct
from pathlib import Path
import weakref

ROOT = Path(__file__).resolve().parents[2]
lib = ct.CDLL(str(ROOT / "sim/obj_dir/sessions/core.so"))
lib.create_core.restype = ct.c_void_p
lib.destroy_core.argtypes = [ct.c_void_p]
lib.destroy_core.restype = None
lib.tick.argtypes = [ct.c_void_p, ct.c_uint, ct.c_uint, ct.c_uint]
lib.tick.restype = ct.c_uint

if not __debug__:
    raise RuntimeError("The simulation requires Python assertions")


class Core:
    def __init__(self, name):
        self.allow_trap = False
        self.ptr = lib.create_core()
        weakref.finalize(self, lib.destroy_core, self.ptr)
        self.cycles = self.ui = self.uo = self.out = self.oe = 0
        self.peer = lambda out, oe: 0
        for _ in range(10):
            lib.tick(self.ptr, 0, 0, 0)
        self.run(10)
        image = (ROOT / f"compiler/proto-asm/examples/{name}.hex").read_text().split()
        assert 0 < len(image) <= 256
        for pc, word in enumerate(image):
            self.header(1, pc)
            self.send(int(word, 16), 16)

    def edge(self, pins):
        v = lib.tick(self.ptr, 1, self.ui, pins)
        self.uo, self.out, self.oe = v & 255, (v >> 8) & 255, (v >> 16) & 255
        self.cycles += 1
        assert self.allow_trap or not v >> 24, f"microcode trap at {self.cycles}"

    def run(self, n):
        for _ in range(n):
            self.edge(self.peer(self.out, self.oe))

    def wait(self, mask, limit=50000):
        for _ in range(limit):
            if self.uo & mask:
                return
            self.run(1)
        raise TimeoutError(f"uo={self.uo:02x} waiting for {mask:02x} at {self.cycles}")

    def beat(self, cmd, data):
        self.ui = 128 | (cmd << 6) | data
        self.run(4)
        result = self.uo & 63
        self.ui &= 127
        self.run(4)
        return result

    def header(self, cmd, addr):
        self.beat(1, cmd)
        self.beat(1, addr & 15)
        self.beat(1, 16 | (addr >> 4))

    def send(self, value, n):
        for i in range(n):
            self.beat(0, ((i & 1) << 4) | ((value >> (4*i)) & 15))

    def receive(self, n, status=False):
        word = 0
        for i in range(n):
            nib = self.beat(0, (i & 1) << 4)
            assert nib >> 4 == (2*status + (i & 1)), (i, nib, status)
            word |= (nib & 15) << (4*i)
        return word

    def write(self, addr, value):
        self.header(0, addr)
        self.send(value, 2)

    def read(self, addr):
        self.header(32, addr)
        return self.receive(2)

    def config(self, *pairs):
        for addr, value in pairs:
            self.write(addr, value)

    def push(self, word):
        self.beat(1, 2)
        self.send(word, 8)

    def pop(self, status=False):
        self.beat(1, 35)
        self.wait(64)
        return self.receive(8, status)
