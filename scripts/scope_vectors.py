"""Decode the fixed, accelerated bench vectors in the December scope captures.

Every sample offset is relative to a measured edge. These are checks on specific
stimuli, not general packet parsers or tests of compliance at nominal line rate.
"""
import csv
import hashlib
import math
from pathlib import Path

# nanoseconds per sample, expected channels
FORMATS = {
    "avr_pdi": (50, 2), "biss_c": (20, 1), "can_fd": (50, 1),
    "dali": (50, 1), "em4100": (200, 1), "flexray": (50, 1),
    "i3c": (20, 2), "io_link": (50, 1), "mbus": (50, 1),
    "nes_snes": (20, 2), "rc6_ir": (50, 1), "sdcard_sd": (50, 2),
    "spacewire": (10, 2), "usb_pd": (500, 1),
}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def edges(line):
    return [i for i in range(1, len(line)) if line[i] != line[i-1]]


def rising(line):
    return [i for i in edges(line) if line[i]]


def lsb(bits):
    return sum(bit << i for i, bit in enumerate(bits))


def msb(bits):
    return lsb(reversed(bits))


def crc(bits, width, polynomial, seed=0):
    for bit in bits:
        feedback = bit ^ (seed >> (width - 1))
        seed = (seed << 1) & ((1 << width) - 1)
        if feedback:
            seed ^= polynomial
    return seed


def decode(name, channels):
    data = channels[0]
    transitions = edges(data)
    require(len(transitions) >= 2, "missing signal")
    start = transitions[0]
    if len(channels) == 2:
        clk = rising(channels[1])
        bits = [data[i] for i in clk]

    if name == "can_fd":
        arb = [data[start + 10 + 20*i] for i in range(17)]
        fast = [data[round(start + 340 + (i + 0.5)*4.8)] for i in range(38)]
        require(msb(arb) == 0x2465 and msb(fast[:21]) == 0x2A55A, "rate switch or data")
        require(msb(fast[21:]) == crc(arb + fast[:21], 17, 0x1685B), "CRC-17")
        return "VECTOR", "ID 123, switched bit period, DLC 2, A5 5A and CRC-17. Simplified frame."
    if name == "flexray":
        bits = [data[start + 4 + 8*i] for i in range(87)]
        require(msb(bits[:20]) == 0x2A51C and msb(bits[31:63]) == 0xCAFEBABE, "frame fields")
        require(msb(bits[20:31]) == crc(bits[:20], 11, 0x385, 0x1A), "header CRC-11")
        require(msb(bits[63:]) == crc(bits[31:63], 24, 0x5D6DCB, 0xFEDCBA), "payload CRC-24")
        return "VECTOR", "Header CRC-11 and payload-only CRC-24 over CAFEBABE."
    if name == "spacewire":
        clock = [a ^ b for a, b in zip(*channels)]
        symbols = edges(clock)[1:]  # first edge arms the data line
        require(len(symbols) == 10 and all(47 <= b-a <= 51 for a, b in zip(symbols, symbols[1:])),
                "data/strobe cadence")
        require(lsb([data[i] for i in symbols]) == 0xA5 << 2, "character")
        return "VECTOR", "Recovered ten data/strobe symbols via XOR, control bits 00 and byte A5."
    if name == "sdcard_sd":
        require(len(bits) == 56 and msb(bits[:40]) == 0x48000001AA, "CMD8")
        require(msb(bits[40:47]) == crc(bits[:40], 7, 9) and all(bits[47:]), "CRC-7 or end")
        return "VECTOR", "CMD8, argument 000001AA, CRC-7, stop and eight idle clocks."
    if name == "avr_pdi":
        require(len(bits) == 36, "clock count")
        for i, byte in enumerate((0xC2, 0x07, 0xDB)):
            word = bits[12*i:12*i+12]
            require(not word[0] and lsb(word[1:9]) == byte and sum(word[1:10]) % 2 == 0
                    and all(word[10:]), "PDI byte, parity or framing")
        return "VECTOR", "C2 07 DB with start, even parity and two stop bits."
    if name in ("dali", "rc6_ir"):
        offset, count = (start, 34) if name == "dali" else (rising(data)[0], 44)
        halves = [data[offset + 4 + 8*i] for i in range(count)]
        if name == "rc6_ir":
            require(msb(halves[:12]) == 0b100101011100, "mode or toggle")
            halves = halves[12:]
        require(all(a != b for a, b in zip(halves[::2], halves[1::2])), "Manchester coding")
        if name == "dali":
            require(msb(halves[1::2]) == 0x10305, "forward frame")
            return "VECTOR", "Accelerated Manchester start, address byte 03 and command 05."
        require(msb(halves[::2]) == 0x040C, "RC6 data")
        return "VECTOR", "Accelerated mode, double-width toggle and Manchester 04 0C. Leader excluded."
    if name in ("mbus", "io_link"):
        words = []
        next_start = 0
        for i in transitions:
            if data[i] or i < next_start:
                continue
            word = [data[i + 8 + 16*j] for j in range(11)]
            require(not word[0] and word[10] and sum(word[1:10]) % 2 == 0, "8E1 framing")
            words.append(lsb(word[1:9]))
            next_start = i + 161
        if name == "mbus":
            require(words == [0x10, 0x40, 1, 0x41], "short-frame prefix")
            return "PARTIAL", "8E1 bytes 10 40 01 41 include checksum. No 16 terminator captured."
        require(words == [0x80, 0x13, 0x55], "bench bytes")
        return "PARTIAL", "8E1 bytes 80 13 55 differ from the RTL stimulus A2 03 55."
    if name in ("biss_c", "nes_snes", "i3c"):
        pulses = rising(data) if name == "biss_c" else clk
        if name == "i3c":
            require(len(pulses) == 20 and msb(bits[-10:-1]) == 0x0D, "clock or final bits")
            return "PARTIAL", "20 rising edges, final field 06 + T. Narrow pulses limit address decoding."
        n, period = (24, 20) if name == "biss_c" else (8, 40)
        require(len(pulses) == n and all(abs(b-a-period) <= 3 for a, b in zip(pulses, pulses[1:])),
                "clock count or period")
        if name == "nes_snes":
            require(transitions[-1] < pulses[0], "latch ordering")
            return "PARTIAL", "Latch precedes eight clocks. No controller response sampled."
        return "PARTIAL", "24 clock pulses. No data channel sampled."
    if name in ("em4100", "usb_pd"):
        count, shortest, longest = (46, 1, 4) if name == "em4100" else (24, 2, 8)
        widths = [b-a for a, b in zip(transitions, transitions[1:])]
        require(len(transitions) == count and min(widths) == shortest and max(widths) == longest,
                "pulse train")
        return "ACTIVITY", f"{count} edges, {shortest}–{longest} samples per run. Recapture a complete frame."
    raise ValueError("unrecognised trace")


def collect(root):
    results = []
    for name, (step, count) in FORMATS.items():
        base = root / "docs/hardware/scope_captures" / name
        csv_file, png = base.with_suffix(".csv"), base.with_suffix(".png")
        with csv_file.open(newline="") as stream:
            reader = csv.reader(stream)
            require(next(reader) == ["time_s", "ch1_v", "ch2_v"][:count+1], name)
            rows = [list(map(float, row)) for row in reader]
        require(len(rows) >= 2 and all(len(r) == count+1 and all(map(math.isfinite, r))
                                      for r in rows), name)
        require(all(abs((b[0]-a[0])*1e9 - step) < 0.001 for a, b in zip(rows, rows[1:])), name)
        channels = [[int(v > 1.65) for v in column] for column in list(zip(*rows))[1:]]
        try:
            verdict, detail = decode(name, channels)
        except (ValueError, IndexError) as err:
            raise ValueError(f"{name}: {err}") from err
        results.append(dict(name=name, verdict=verdict, detail=detail, samples=len(rows),
                            sample_ns=step, csv=str(csv_file.relative_to(root)),
                            csv_sha256=hashlib.sha256(csv_file.read_bytes()).hexdigest(),
                            png_sha256=hashlib.sha256(png.read_bytes()).hexdigest()))
    return results


if __name__ == "__main__":
    for capture in collect(Path(__file__).resolve().parents[1]):
        print(capture["name"], capture["verdict"], capture["detail"])
