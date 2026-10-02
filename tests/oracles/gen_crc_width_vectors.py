#!/usr/bin/env python3
"""Independent CRC reference for the SBB-01 serial Galois engine.

Writes sim/regress/crc_width_vectors.mem (8 hex words per case:
poly, seed, cfg, nbits, data0, data1, data2, expected crc_out).
The model is checked against the published Rocksoft/CRC-catalogue check
values for "123456789" before any vector is written, so the expected values
do not depend on the RTL. Data bit i of the stream is bit (i%32) of data[i//32].
cfg = {xorout, refout, refin(unused), width-1}.
"""
import random, sys, os

def engine(poly, seed, w, bits, refout, xorout):
    m = (1 << w) - 1
    c = seed & m
    for b in bits:
        fb = ((c >> (w - 1)) & 1) ^ b
        c = (c << 1) & m
        if fb: c ^= poly & m
    if refout:
        c = int(format(c, '0%db' % w)[::-1], 2)
    if xorout: c ^= m
    return c

def msg_bits(data, refin):
    out = []
    for byte in data:
        r = range(8) if refin else range(7, -1, -1)
        out += [(byte >> i) & 1 for i in r]
    return out

# name, width, poly, init, refin, refout, xorout(all ones?), check
CATALOG = [
    ("CRC-5/USB",     5, 0x05,       0x1F,       1, 1, 1, 0x19),
    ("CRC-7/MMC",     7, 0x09,       0x00,       0, 0, 0, 0x75),
    ("CRC-8/SMBUS",   8, 0x07,       0x00,       0, 0, 0, 0xF4),
    ("CRC-12/UMTS",  12, 0x80F,      0x000,      0, 1, 0, 0xDAF),
    ("CRC-15/CAN",   15, 0x4599,     0x0000,     0, 0, 0, 0x059E),
    ("CRC-16/ARC",   16, 0x8005,     0x0000,     1, 1, 0, 0xBB3D),
    ("CRC-16/USB",   16, 0x8005,     0xFFFF,     1, 1, 1, 0xB4C8),
    ("CRC-24/OPENPGP",24, 0x864CFB,  0xB704CE,   0, 0, 0, 0x21CF02),
    ("CRC-24/FLEXRAY-A",24,0x5D6DCB, 0xFEDCBA,   0, 0, 0, 0x7979BD),
    ("CRC-32/ISO-HDLC",32,0x04C11DB7,0xFFFFFFFF, 1, 1, 1, 0xCBF43926),
    ("CRC-32/MPEG-2", 32, 0x04C11DB7,0xFFFFFFFF, 0, 0, 0, 0x0376E6E7),
    ("CRC-32/BZIP2",  32, 0x04C11DB7,0xFFFFFFFF, 0, 0, 1, 0xFC891918),
]
cases = []
for name, w, poly, init, rin, rout, xo, chk in CATALOG:
    bits = msg_bits(b"123456789", rin)
    got = engine(poly, init, w, bits, rout, xo)
    if got != chk:
        sys.exit("model mismatch for %s: %x != %x" % (name, got, chk))
    cases.append((poly, init, w, bits, rout, xo))
print("catalogue check values OK (%d algorithms)" % len(CATALOG))

rnd = random.Random(1)
for w in range(1, 33):
    for rout in (0, 1):
        for xo in (0, 1):
            for _ in range(2):
                n = rnd.randint(1, 96)
                cases.append((rnd.getrandbits(w), rnd.getrandbits(w), w,
                              [rnd.getrandbits(1) for _ in range(n)], rout, xo))

path = os.path.join(os.path.dirname(__file__), "..", "..", "sim", "regress", "crc_width_vectors.mem")
with open(path, "w") as f:
    for poly, seed, w, bits, rout, xo in cases:
        assert len(bits) <= 96
        d = [0, 0, 0]
        for i, b in enumerate(bits): d[i // 32] |= b << (i % 32)
        cfg = (w - 1) | (rout << 6) | (xo << 7)
        exp = engine(poly, seed, w, bits, rout, xo)
        f.write(" ".join("%08x" % v for v in (poly, seed, cfg, len(bits), d[0], d[1], d[2], exp)) + "\n")
print("wrote %d cases" % len(cases))
