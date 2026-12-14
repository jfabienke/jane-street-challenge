"""Execute the host-bus crate's two PIO streams against the 40 MHz Ethernet core.

One ideal PIO tick per core cycle. DMA is always ready, GPIO inputs are sampled
directly, and the original pin driver performs command headers and CSR accesses.
Only the instruction subset used by parallel_tx and parallel_rx is supported.
"""

import json
import os
import struct
import sys
from pathlib import Path

from core import Core
from ethernet import Ethernet, serve


class PicoCore(Core):
    def __init__(self, name):
        self.pins = [] if os.getenv("PROTOSEQ_PIO_TRACE") else None
        self.pc = -1
        self.tx_program = struct.unpack("<6H", sys.stdin.buffer.read(12))
        self.rx_program = struct.unpack("<16H", sys.stdin.buffer.read(32))
        super().__init__(name)

    def edge(self, pins):
        super().edge(pins)
        if self.pins is not None:
            self.pins.append((self.ui, pins, self.uo, self.out, self.oe, self.pc))

    def stream(self, program, dma=(), status=False):
        pc = x = count = isr = osr = 0
        data = iter(dma)
        shifted = 32
        irq = pushed = False
        self.ui = 0
        for _ in range(1024):
            self.pc = pc
            op = program[pc]
            pc += 1
            base = op & 0xE0FF
            ticks = 1 + ((op >> 8) & 15)
            self.ui = (self.ui & 127) | ((op >> 5) & 128)  # one mandatory side-set bit
            if base == 0x2090:  # wait 1 gpio 16
                if not self.uo & 64:
                    pc -= 1
            elif base == 0xE027:
                x = 7
            elif base == 0x80E0:  # pull ifempty block
                if shifted == 32:
                    osr, shifted = next(data), 0
            elif base == 0x6007:  # out pins, 7. GP3 is CMD, GP4..9 carry data and tag.
                assert not osr & 1 and (osr >> 5) & 3 == count % 2
                self.ui = (self.ui & 128) | ((osr >> 1) & 63)
                osr >>= 7
                shifted += 7
                count += 1
            elif base == 0x6061:  # out null, 1
                osr >>= 1
                shifted += 1
            elif base & 0xFFE0 == 0x0040:  # jmp x--
                if x:
                    pc = base & 31
                x = (x - 1) & 0xFFFFFFFF
            elif base == 0x00C9:  # jmp pin 9, GPIO 15 is the status tag
                if self.uo & 32:
                    pc = 9
            elif base == 0xC000:
                irq = True
            elif base == 0x4004:  # in pins, 4
                assert (self.uo >> 4) & 3 == (2 * status + count % 2)
                isr = (isr >> 4) | ((self.uo & 15) << 28)
                count += 1
            elif base == 0x8020:  # push block
                assert count == 8 and irq == status
                pushed = True
            elif base == 0:
                pc = 0
            elif base != 0xA042:  # nop
                raise ValueError(f"unsupported PIO instruction {op:04x}")
            self.run(ticks)
            if pc == len(program) or (pc == 0 and count):
                assert count == 8 and shifted == 32 and next(data, None) is None
                assert pushed == (program is self.rx_program)
                self.pc = -1
                return isr
        raise TimeoutError("PIO stream did not complete a word")

    def push(self, dma):
        self.beat(1, 2)
        self.stream(self.tx_program, dma)

    def pop(self, status=False):
        self.beat(1, 35)
        return self.stream(self.rx_program, status=status)


class PicoEthernet(Ethernet):
    def __init__(self):
        super().__init__(PicoCore)
        self.frames = []

    def tx(self, packet):
        start = self.core.cycles
        halves = self.transmit(list(struct.iter_unpack("<II", packet)))
        self.frames.append(("TX", start, self.core.cycles, packet.hex()))
        return halves

    def rx(self, halves):
        start = self.core.cycles
        received = super().rx(halves)
        self.frames.append(("RX", start, self.core.cycles, received.hex()))
        return received

    def save(self, path):
        c = self.core
        assert len(c.pins) == c.cycles
        (path / "pio.json").write_text(
            json.dumps({"tx": c.tx_program, "rx": c.rx_program, "frames": self.frames})
        )
        with (path / "pins.txt").open("w") as f:
            for ui, pins, uo, out, oe, pc in c.pins:
                print(f"{ui:02x}{pins:02x}{uo:02x}{out:02x}{oe:02x} {pc}", file=f)


if __name__ == "__main__":
    link = PicoEthernet()
    serve(link)
    if dest := os.getenv("PROTOSEQ_PIO_TRACE"):
        link.save(Path(dest))
