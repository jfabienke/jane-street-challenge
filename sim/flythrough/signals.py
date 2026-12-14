"""Replay actual post-route logic states. All internal time units are picoseconds."""

import gzip
import hashlib
import json
from bisect import bisect_right
from pathlib import Path

from PIL import Image, ImageDraw
from routing import ROOT

WORD = "u_core.u_sbb03.current_instr"
SHIFT = "u_core.u_sbb01.tx_shift_val"
COUNT = "u_core.tx_fifo_occ"
TIMER = "u_core.timer0_running"
FIFO = "u_core.u_sbb06.u_tx_fifo.rd_ptr[0]"
SER = "tx_serial_out"
SCK, MOSI = "uio_out[4]", "uio_out[0]"
ISSUE = 120000
BIT_CHANNEL = {46: 1, 17: 2, 14: 2, 12: 3}


class Trace:
    """Common time lookup and physical projection for a capture."""

    def __init__(self, protocol, field, hero):
        self.hero = hero
        self.protocol = protocol
        with gzip.open(Path(__file__).with_name(f"{protocol}.json.gz")) as f:
            data = json.load(f)
        for file, digest in data["sha256"].items():
            if hashlib.sha256((ROOT / file).read_bytes()).hexdigest() != digest:
                raise ValueError(f"Stale replay for {file}. Rebuild capture and routing.")
        self.disassembly = data.get("disassembly", [])
        self.session = data.get("session")
        self._serial_routes = data["tracks"][hero][1]
        self.series = {}
        self.paths = []
        for name, (events, lines) in data["tracks"].items():
            times, values = zip(*events)
            self.series[name] = (times, values)
            if not lines:
                continue
            # R/G/B/A are independent intensity channels. Draw foreground last.
            if name in field:
                color, intensity, width = field[name], 255, 5
            elif name.startswith("clknet_"):
                color, intensity, width = 0, 22, 1
            elif name.startswith(("mem_rdata", "exec_pc", WORD, "u_core.u_sbb03")):
                color, intensity, width = 0, 125, 2
            elif "sbb01" in name or name.startswith("tx_"):
                color, intensity, width = 1, 130, 3
            elif "sbb05" in name or "timer0" in name:
                color, intensity, width = 2, 125, 3
            elif "fifo" in name:
                color, intensity, width = 3, 126, 2
            else:
                color, intensity, width = 0, 31, 1
            segments = [tuple(round(p * 2.375) for p in line[1:]) for line in lines]
            self.paths.append((intensity, color, width, times, values, segments))
        self.paths.sort(key=lambda r: r[0])

    def bit(self, name, t):
        times, values = self.series[name]
        return int(values[bisect_right(times, t) - 1])

    def bus(self, name, bits, t):
        return sum(self.bit(f"{name}[{b}]", t) << b for b in range(bits))

    def map(self, ps):
        result = Image.new("RGBA", (2048, 1792))
        draw = ImageDraw.Draw(result)
        for level, ch, width, times, values, lines in self.paths:
            idx = bisect_right(times, ps) - 1
            # Suppress the dense clock tree between transitions. A small
            # persistence on background nets keeps narrow pulses visible.
            high = values[idx] == "1"
            if level == 255:
                if not high:
                    continue
                brightness = level
            else:
                age = ps - times[idx]
                decay = max(0, 1 - age / 6000) if idx else 0
                brightness = round(level * ((0.28 if high else 0) + decay * 0.9))
                if brightness < 3:
                    continue
            col = [0] * 4
            col[ch] = brightness
            for line in lines:
                draw.line(line, tuple(col), width=width)
        return result.tobytes()


class Replay(Trace):
    def __init__(self):
        field = {f"{WORD}[{b}]": c for b, c in BIT_CHANNEL.items()}
        field.update({TIMER: 2, SER: 1, SCK: 0, MOSI: 1, FIFO: 3, "tx_frame_busy": 1})
        super().__init__("spi", field, SER)
        self.word = self.bus(WORD, 64, ISSUE)
        self.samples = [
            (t, self.bit(MOSI, t))
            for t, v in zip(*self.series[SCK])
            if v == "1" and self.bit("uio_oe[6]", t)
        ]
        self.validate()

    def validate(self):
        image = (ROOT / "compiler/proto-asm/examples/spi_flash.hex").read_text().splitlines()
        assert self.bus("exec_pc", 8, ISSUE) == 3 and self.word == int(image[3], 16)
        assert self.word == sum(1 << b for b in BIT_CHANNEL)
        assert self.bit("clk", ISSUE - 1) == 0 and self.bit("clk", ISSUE) == 1
        assert self.bus(COUNT, 3, ISSUE) == 1 and self.bus(COUNT, 3, 122000) == 0
        assert not self.bit(TIMER, ISSUE) and self.bit(TIMER, 122000)
        assert self.bus(SHIFT, 32, 122000) >> 24 == 0x9F
        assert len(self.samples) == 8 and [b for t, b in self.samples] == [1, 0, 0, 1, 1, 1, 1, 1]
        for t, b in self.samples:
            assert (
                self.bit("uio_oe[0]", t)
                and self.bit("uio_oe[4]", t)
                and not self.bit("uio_out[6]", t)
            )
        assert not self.bit("uio_oe[6]", 999999)
        assert [3, 547.68, 317.52, 564.0, 317.52] in self._serial_routes
        # The branch and its delay slot repeat autonomously through the last bit.
        for t in range(140000, 760000, 20000):
            assert self.bus("exec_pc", 8, t) == 4 + ((t - 140000) // 20000) % 2
        for i, (t, _) in enumerate(self.samples):
            assert t - self.samples[0][0] == i * 80000
        assert self.bit(SER, 221354) == 0 and self.bit(MOSI, 221354) == 1
        assert self.bit(SER, 381354) == 1 and self.bit(MOSI, 381354) == 0


if __name__ == "__main__":
    r = Replay()
    print(f"PC 03, {r.word:016X}, {len(r.paths)} routes. SCK rising edges (ps) and MOSI", r.samples)
