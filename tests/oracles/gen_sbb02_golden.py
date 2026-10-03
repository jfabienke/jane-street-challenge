#!/usr/bin/env python3
"""Turn the CAN and USB golden vectors into a stimulus file for tb_sbb02_golden.

For every vector the file holds the unstuffed logical bit stream (CAN: SOF..CRC;
USB: SYNC + PID..CRC), the expected wire bits (CAN: stuffed SOF..CRC, NRZ;
USB: the NRZI waveform), and a CRC check that runs the SBB-01 CRC engine model
over a slice of the unstuffed stream. Every expected value is taken from the
golden JSON; the CRC settings are first checked here against the golden CRC
values with the same engine model that tb_sbb01_crc_widths uses.

Output: sim/regress/sbb02_golden.txt, whitespace-separated decimal tokens:
  n_vectors
  per vector: kind(0=CAN,1=USB) n_unstuffed n_wire crc_start crc_len crc_width
              crc_poly crc_seed crc_cfg crc_expected
              <n_unstuffed bits> <n_wire bits>
"""
import json, os, sys

ROOT = os.path.join(os.path.dirname(__file__), "..", "..")

def engine(poly, seed, w, bits, refout, xorout):
    m = (1 << w) - 1
    c = seed & m
    for b in bits:
        fb = ((c >> (w - 1)) & 1) ^ b
        c = (c << 1) & m
        if fb:
            c ^= poly & m
    if refout:
        c = int(format(c, "0%db" % w)[::-1], 2)
    if xorout:
        c ^= m
    return c

def unstuff_can(wire, idx):
    return [b for i, b in enumerate(wire) if i not in set(idx)]

def can_stuff_indices(bits, n=5):
    """CAN rule (stuff bit counts as the first bit of the next run)."""
    out, idx, run, val = [], [], 0, None
    for b in bits:
        out.append(b)
        if b == val:
            run += 1
        else:
            val, run = b, 1
        if run == n:
            out.append(1 - b)
            idx.append(len(out) - 1)
            val, run = 1 - b, 1
    return out, idx

vectors = []
can = json.load(open(os.path.join(ROOT, "tests/golden_vectors/can_golden.json")))
for v in can["vectors"]:
    n_st = v["stuffed_bit_count"]
    wire = v["wire_bit_sequence"][:n_st]
    # rebuild the unstuffed stream by removing stuff bits (rule-based, so the
    # vectors without a stuffed_bit_indices list are covered too)
    unst, k, run, val = [], 0, 0, None
    i = 0
    while i < len(wire):
        b = wire[i]
        unst.append(b)
        if b == val: run += 1
        else: val, run = b, 1
        i += 1
        if run == 5 and i < len(wire):
            val, run = wire[i], 1        # stuff bit: skipped, starts the next run
            i += 1
    assert len(unst) == v["unstuffed_bit_count"], (v["test_name"], len(unst))
    restuffed, idx = can_stuff_indices(unst)
    assert restuffed[:n_st] == wire, v["test_name"]
    if "stuffed_bit_indices" in v:
        assert idx == v["stuffed_bit_indices"], v["test_name"]
    crc_len = len(unst) - 15
    crc = engine(0x4599, 0, 15, unst[:crc_len], 0, 0)
    assert crc == int(v["crc15_hex"], 16), (v["test_name"], hex(crc))
    assert engine(0x4599, 0, 15, unst, 0, 0) == 0          # receiver residual
    vectors.append((0, unst, wire, 0, crc_len, 15, 0x4599, 0, 14, crc))

def nrzi(bits, state=1):
    out = []
    for b in bits:
        if b == 0:
            state ^= 1
        out.append(state)
    return out

usb = json.load(open(os.path.join(ROOT, "tests/golden_vectors/usb_golden.json")))
for v in usb["vectors"]:
    sync = [0, 0, 0, 0, 0, 0, 0, 1]
    pid = int(v["pid_byte_hex"], 16)
    pid_bits = [(pid >> i) & 1 for i in range(8)]
    if v["packet_type"].startswith("TOKEN"):
        payload = [(v["addr"] >> i) & 1 for i in range(7)] + [(v["endp"] >> i) & 1 for i in range(4)]
        crc_bits = v["crc5_bits"]
        crc = engine(0x05, 0x1F, 5, payload, 0, 1)
        assert crc == int(v["crc5_hex"], 16), (v["test_name"], hex(crc))
        assert [(crc >> (4 - i)) & 1 for i in range(5)] == crc_bits
        unst = sync + pid_bits + payload + crc_bits
        cw = (16, len(payload), 5, 0x05, 0x1F, 0x80 | 4, crc)
    else:
        data = [int(x, 16) for x in v["data_bytes_hex"]]
        payload = [(b >> i) & 1 for b in data for i in range(8)]
        c16 = int(v["crc16_hex"], 16)
        crc_bits = [(c16 >> i) & 1 for i in range(16)]
        crc = engine(0x8005, 0xFFFF, 16, payload, 1, 1)
        assert crc == c16, (v["test_name"], hex(crc))
        unst = sync + pid_bits + payload + crc_bits
        cw = (16, len(payload), 16, 0x8005, 0xFFFF, 0xC0 | 15, crc)
    wire = v["nrzi_waveform"]
    vectors.append((1, unst, wire) + cw)

out = os.path.join(ROOT, "sim/regress/sbb02_golden.txt")
with open(out, "w") as f:
    f.write("%d\n" % len(vectors))
    for kind, unst, wire, cs, cl, cwid, poly, seed, cfg, exp in vectors:
        f.write("%d %d %d %d %d %d %d %d %d %d\n" % (kind, len(unst), len(wire), cs, cl, cwid, poly, seed, cfg, exp))
        f.write(" ".join(map(str, unst)) + "\n")
        f.write(" ".join(map(str, wire)) + "\n")
print("golden CRCs and stuffing reproduced; wrote %d vectors to %s" % (len(vectors), os.path.relpath(out, ROOT)))
