"""USB SETUP token. Derive line states, stuffing and field boundaries from the GL trace."""

import argparse
import csv
from bisect import bisect_right
from pathlib import Path

from signals import COUNT, FIFO, ROOT, SER, SHIFT, TIMER, WORD, Trace

DM, DP, ACTIVE = "uio_in[0]", "uio_in[1]", "uio_in[7]"
NRZI = "u_core.u_sbb02.u_line_coder.nrzi_q"
CODER = "u_core.u_sbb02.u_line_coder.lat_en"
STUFFER = "u_core.u_sbb02.u_tx_stuffer.lat_en"
RUN = "u_core.u_sbb02.u_tx_stuffer.run_cnt"
STUFF = "u_core.tx_prev_stuff"
PERIOD = 41666  # ps in usb_stimulus.sv
BIT = PERIOD * 16
CHANNELS = {46: 1, 44: 1, 43: 2, 42: 2, 17: 0, 14: 0, 12: 3}


def token_crc5(field):
    """Reflected CRC-5/USB over ADDR and ENDP, in wire order."""
    crc = 31
    for bit in range(11):
        feedback = ((field >> bit) ^ crc) & 1
        crc = (crc >> 1) ^ (0x14 if feedback else 0)
    return crc ^ 31


class USBReplay(Trace):
    def __init__(self):
        fields = {f"{WORD}[{b}]": c for b, c in CHANNELS.items()}
        fields.update(
            {
                FIFO: 3,
                TIMER: 0,
                SER: 1,
                NRZI: 2,
                CODER: 2,
                STUFFER: 2,
                STUFF: 1,
                "uio_out[0]": 2,
                "uio_oe[7]": 0,
            }
        )
        super().__init__("usb", fields, NRZI)
        self.issue = 6 * PERIOD
        self.word = self.bus(WORD, 64, self.issue)
        self.start, self.se0 = self.edges(ACTIVE)
        self.j = self.edges(DM)[-1]
        self.release = self.edges("uio_oe[0]")[-1]
        self.stuff = self.edges(STUFF)[0]

        # Each falling timer pulse advances the line coder. The pad follows
        # on the next core edge. Snap changes to their actual SDF timestamps.
        ticks = self.edges("u_core.timer0_zero", "0")[:32]
        self.boundaries = [self.start]
        for tick in ticks:
            forecast = tick + PERIOD
            nearest = min(self.edges(DM), key=lambda p: abs(p - forecast))
            self.boundaries.append(nearest if abs(nearest - forecast) < PERIOD // 2 else forecast)
        self.boundaries.append(self.se0)
        # Sample the settled PC, instruction and issue gate on the same core edge.
        self.cycles = []
        self.edges_ps = []
        self.issued = []
        for t, v in zip(*self.series["clk"]):
            if v != "1":
                continue
            pc = self.bus("exec_pc", 8, t)
            word = self.bus(WORD, 64, t)
            valid = self.bit("u_core.u_sbb03.issue_valid", t)
            if valid:
                self.issued.append((t, pc, word))
            self.cycles.append((pc, word, bool(valid), len(self.issued)))
            self.edges_ps.append(t)
        self.validate()

    def instruction(self, ps):
        return self.cycles[bisect_right(self.edges_ps, ps) - 1]

    def write_listing(self, path):
        """Include every clock edge, even when playback skips past several."""
        with path.open("w", newline="") as stream:
            out = csv.writer(stream)
            out.writerow(
                ["time_ps", "pc", "word_hex", "issue_valid", "issued_count", "disassembly"]
            )
            for t, (pc, word, valid, n) in zip(self.edges_ps, self.cycles):
                out.writerow([t, pc, f"{word:016X}", int(valid), n, self.disassembly[pc]])

    def edges(self, name, value=None):
        times, values = self.series[name]
        return [t for t, v in zip(times, values) if t and (value is None or value == v)]

    def validate(self):
        image = (ROOT / "hardware/tt-proto-wing/profiles/usb_ls.hex").read_text().splitlines()
        assert len(self.disassembly) == len(image)
        assert all(w == int(image[pc], 16) for pc, w, _, _ in self.cycles)
        pcs = [pc for t, pc, w in self.issued]
        assert pcs == list(range(25, 33)) + [33, 34] * 266 + list(range(35, 43)) + [25, 26]
        assert [pc for pc, w, v, n in self.cycles if not v] == [36] * 12 + [37] * 15 + [38] * 15
        assert self.word == int(image[31], 16) == sum(1 << b for b in CHANNELS)
        assert self.bus("exec_pc", 8, self.issue) == 31
        assert self.issue in self.edges("clk", "1")
        assert self.bus(COUNT, 3, self.issue) == 1
        settled = self.issue + PERIOD // 2
        assert self.bus(COUNT, 3, settled) == 0
        assert all(self.bit(k, settled) for k in (CODER, STUFFER, TIMER))
        assert [3, 533.28, 332.22, 538.08, 332.22] in self._serial_routes
        assert [3, 538.08, 332.22, 539.52, 332.22] in self._serial_routes

        # Independently decode the sampled pad pair. Don't use the input
        # command, run counter or stuffing flag to construct the decoded data.
        assert len(self.boundaries) == 34
        self.bits = []
        self.insertions = []
        prev = 1
        count = 0
        decoded = []
        for i, (a, b) in enumerate(zip(self.boundaries, self.boundaries[1:])):
            assert abs(b - a - BIT) < 2 * PERIOD
            mid = (a + b) // 2
            dm = self.bit(DM, mid)
            assert self.bit(ACTIVE, mid) and dm != self.bit(DP, mid)
            assert self.bit(NRZI, mid) == dm and self.bit("uio_oe[0]", mid)
            bit = int(prev == dm)
            prev = dm
            self.bits.append(bit)
            if count == 6:
                assert bit == 0
                self.insertions.append(i)
                count = 0
            else:
                decoded.append(bit)
                count = count + 1 if bit else 0
            assert self.bit(STUFF, mid) == int(i in self.insertions)
            assert self.bus(RUN, 4, mid) == count
        assert self.insertions == [22] and len(decoded) == 32
        self.token = sum(v << i for i, v in enumerate(decoded))
        assert self.token == self.bus(SHIFT, 32, settled)
        assert self.token & 0xFFFF == 0x2D80
        field = (self.token >> 16) & 0x7FF
        self.address, self.ep, self.crc = field & 127, field >> 7, self.token >> 27
        assert (self.address, self.ep) == (63, 0) and self.crc == token_crc5(field)
        assert self.stuff < self.boundaries[22] < self.stuff + 2 * PERIOD
        assert not self.bit(DM, self.se0 + PERIOD) and not self.bit(DP, self.se0 + PERIOD)
        assert abs(self.j - self.se0 - 2 * BIT) < PERIOD // 2
        assert abs(self.release - self.j - BIT) < PERIOD // 2
        assert self.bit(DM, self.j + PERIOD) and not self.bit(DP, self.j + PERIOD)
        assert not self.bit("uio_oe[1]", self.release + PERIOD)
        assert self.bit(DM, self.release + PERIOD) and not self.bit(DP, self.release + PERIOD)

    def clock(self):
        # Optical time in seconds, simulation time in nanoseconds.
        b = self.boundaries
        eop = {pc: t / 1000 for t, pc, w in self.issued if 35 <= pc <= 38}
        return [
            (0, 0),
            (3, 93),
            (4.6, 167),
            (5.5, 211),
            (6.2, self.issue / 1000),
            (7.9, 251.3),
            (8.5, 252),
            (10.7, 257),
            (11.6, self.start / 1000),
            (12.03, 328),
            (15.9, b[8] / 1000),
            (18.7, b[16] / 1000),
            (21.8, b[21] / 1000),
            (22.65, (self.stuff - 50000) / 1000),
            (23.15, b[22] / 1000),
            (24.5, b[23] / 1000),
            (26.7, b[28] / 1000),
            (28.7, self.se0 / 1000),
            (28.96, eop[35]),
            (29.27, eop[35] + 41),
            (29.78, eop[36]),
            (30.06, eop[36] + 41),
            (30.45, eop[37]),
            (30.74, self.j / 1000),
            (31.54, eop[38]),
            (31.95, self.release / 1000),
            (33.4, (self.release + 4 * PERIOD) / 1000),
            (35, self.series["clk"][0][-1] / 1000),
        ]


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument(
        "--listing", type=Path, help="Write the full rising-edge instruction trace as CSV"
    )
    args = cli.parse_args()
    r = USBReplay()
    if args.listing:
        r.write_listing(args.listing)
    print(
        f"{len(r.cycles)} clock edges, {len(r.issued)} issued words, {len(r.cycles) - len(r.issued)} holds"
    )
    print(f"PC 31 {r.word:016X} · {len(r.paths)} routes · {r.token:08X} → {len(r.bits)} symbols")
    print(
        f"SETUP addr {r.address} ep {r.ep} CRC5 {r.crc:02X}, inserted zero at index {r.insertions[0]}"
    )
    print(f"SE0 {(r.j - r.se0) / PERIOD:.3f} clocks, J {(r.release - r.j) / PERIOD:.3f} clocks")
