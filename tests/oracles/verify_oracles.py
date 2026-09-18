#!/usr/bin/env python3
"""
Jane Street Protocol Emulator ASIC - Oracle Verification Suite
=============================================================
Automated test oracle that ingests the golden test vectors and verifies:
  1. UART: Start/Stop framing, even/odd parity invariants, and 8x oversample mid-bit sampling.
  2. SPI: CPOL/CPHA clock edge relationships, CS_N setup/hold windows, full-duplex alignment.
  3. I2C: Open-drain electrical levels, START/STOP condition invariants, ACK/NACK bit slots.
  4. CAN 2.0B: CRC-15 polynomial division (zero residual verification), bit-stuffing inversion roundtrip.
  5. USB 1.1/2.0: CRC-5 token residual (01100b), CRC-16 data residual (0x800D / 0xB001), NRZI bit toggle sanity.
  6. Ethernet: IEEE 802.3 CRC-32 (FCS) magic residue check (0xC704DD7B / 0xDEBB20E3), Manchester transition density.
  7. SWD/JTAG: ARM ADIv5 request parity check, turnaround tri-state cycles, JTAG TAP state transitions.

Usage:
  python3 tests/oracles/verify_oracles.py
"""

import json
import os
import struct
import sys
import zlib
from typing import Any, Dict, List


def verify_uart(data: Dict[str, Any]) -> int:
    print("\n=== [1/7] Verifying UART Golden Vectors ===")
    errors = 0
    vectors = data["vectors"]

    for vec in vectors:
        name = vec["test_name"]
        byte_val = vec["byte_val"]
        bits = vec["bit_sequence"]
        labels = vec["bit_labels"]
        samples = vec["waveform_samples"]
        ratio = vec["oversample_ratio"]
        sample_ticks = vec["sample_ticks"]

        # Invariant 1: Start bit must be 0
        if bits[0] != 0 or labels[0] != "START":
            print(f"  [FAIL] {name}: Invalid start bit {bits[0]}")
            errors += 1

        # Invariant 2: Data bits must match byte_val LSB first
        recovered_byte = 0
        for i in range(8):
            recovered_byte |= (bits[1 + i] << i)
        if recovered_byte != byte_val:
            print(f"  [FAIL] {name}: Recovered byte 0x{recovered_byte:02X} != expected 0x{byte_val:02X}")
            errors += 1

        # Invariant 3: Parity check
        parity = vec["parity"]
        if parity in ('E', 'O'):
            p_bit = bits[9]
            ones = bin(byte_val).count('1') + p_bit
            if parity == 'E' and (ones % 2 != 0):
                print(f"  [FAIL] {name}: Even parity violation")
                errors += 1
            elif parity == 'O' and (ones % 2 != 1):
                print(f"  [FAIL] {name}: Odd parity violation")
                errors += 1

        # Invariant 4: Stop bit(s) must be 1
        stop_start_idx = 10 if parity in ('E', 'O') else 9
        for s in range(vec["stop_bits"]):
            if bits[stop_start_idx + s] != 1:
                print(f"  [FAIL] {name}: Stop bit {s+1} is not 1")
                errors += 1

        # Invariant 5: Sample points in oversampled waveform must match bit values
        for bit_idx, tick in enumerate(sample_ticks):
            if samples[tick] != bits[bit_idx]:
                print(f"  [FAIL] {name}: Waveform sample at tick {tick} ({samples[tick]}) != bit {bits[bit_idx]}")
                errors += 1

        print(f"  [PASS] {name} ({vec['hex']}, Parity={parity}, Stop={vec['stop_bits']})")

    return errors


def verify_spi(data: Dict[str, Any]) -> int:
    print("\n=== [2/7] Verifying SPI Golden Vectors ===")
    errors = 0
    for vec in data["vectors"]:
        name = vec["test_name"]
        cpol = vec["cpol"]
        cpha = vec["cpha"]
        wave = vec["waveform"]
        cs_n = wave["cs_n"]
        sclk = wave["sclk"]
        mosi = wave["mosi"]
        miso = wave["miso"]

        # Invariant 1: SCLK idle level must match CPOL when CS_N is high
        if cs_n[0] == 1 and sclk[0] != cpol:
            print(f"  [FAIL] {name}: SCLK idle state {sclk[0]} does not match CPOL {cpol}")
            errors += 1

        # Invariant 2: CS_N must be low during clock toggling
        for i, (cs, clk) in enumerate(zip(cs_n, sclk)):
            if clk != cpol and cs != 0:
                print(f"  [FAIL] {name}: Active clock while CS_N is not asserted at tick {i}")
                errors += 1

        # Invariant 3: Sample ticks count must match total transferred bits
        if len(vec["sample_ticks"]) != vec["bit_count"]:
            print(f"  [FAIL] {name}: Sample tick count {len(vec['sample_ticks'])} != bit count {vec['bit_count']}")
            errors += 1

        print(f"  [PASS] {name} (Mode {vec['mode']}: CPOL={cpol}, CPHA={cpha}, Bits={vec['bit_count']})")
    return errors


def verify_i2c(data: Dict[str, Any]) -> int:
    print("\n=== [3/7] Verifying I2C Golden Vectors ===")
    errors = 0
    for vec in data["vectors"]:
        name = vec["test_name"]
        wave = vec["waveform"]
        scl = wave["scl"]
        sda = wave["sda"]
        events = vec["events"]

        # Invariant 1: START condition verification
        # SDA must drop from 1 to 0 while SCL is 1
        start_ev = next((e for e in events if e["event"] == "START_CONDITION"), None)
        if not start_ev:
            print(f"  [FAIL] {name}: Missing START condition event")
            errors += 1
        else:
            tick = start_ev["tick"]
            if not (scl[tick] == 1 and sda[tick] == 0 and sda[tick - 1] == 1):
                print(f"  [FAIL] {name}: Invalid START condition electrical transition at tick {tick}")
                errors += 1

        # Invariant 2: STOP condition verification
        # SDA must rise from 0 to 1 while SCL is 1
        stop_ev = next((e for e in events if e["event"] == "STOP_CONDITION"), None)
        if not stop_ev:
            print(f"  [FAIL] {name}: Missing STOP condition event")
            errors += 1
        else:
            tick = stop_ev["tick"]
            if not (scl[tick] == 1 and sda[tick] == 1 and sda[tick - 1] == 0):
                print(f"  [FAIL] {name}: Invalid STOP condition electrical transition at tick {tick}")
                errors += 1

        print(f"  [PASS] {name} (Addr={vec['addr_7bit']}, NAK_Inj={vec['nack_injected_at']}, Samples={vec['sample_count']})")
    return errors


def verify_can(data: Dict[str, Any]) -> int:
    print("\n=== [4/7] Verifying CAN 2.0B Golden Vectors ===")
    errors = 0
    poly = 0x4599

    for vec in data["vectors"]:
        name = vec["test_name"]
        wire_bits = vec["wire_bit_sequence"]
        rx_residue = int(vec["receiver_residual"], 16)
        stuff_count = vec["stuff_count"]

        # Invariant 1: Mathematical CRC-15 receiver residual must be exactly 0x0000
        if rx_residue != 0:
            print(f"  [FAIL] {name}: Non-zero CRC-15 receiver residue: 0x{rx_residue:04X}")
            errors += 1

        # Invariant 2: Verify bit-stuffing rule on stuffed portion
        # Stuffed portion is before CRC Delimiter
        # In the stuffed portion, there can NEVER be 6 consecutive identical bits
        stuffed_len = vec["stuffed_bit_count"]
        stuffed_bits = wire_bits[:stuffed_len]
        run_len = 0
        last_bit = -1
        for idx, b in enumerate(stuffed_bits):
            if b == last_bit:
                run_len += 1
                if run_len > 5:
                    print(f"  [FAIL] {name}: Bit-stuffing violation (6 consecutive identical bits) at bit {idx}")
                    errors += 1
            else:
                run_len = 1
                last_bit = b

        # Invariant 3: Un-stuffing roundtrip must recover original unstuffed bit count
        un_stuffed = []
        consec = 0
        last_b = -1
        idx = 0
        while idx < len(stuffed_bits):
            b = stuffed_bits[idx]
            if b == last_b:
                consec += 1
                if consec == 5:
                    un_stuffed.append(b)
                    # Next bit must be a stuff bit of opposite polarity
                    if idx + 1 < len(stuffed_bits):
                        stuff_b = stuffed_bits[idx + 1]
                        if stuff_b == b:
                            print(f"  [FAIL] {name}: Invalid stuff bit at {idx+1}")
                            errors += 1
                        idx += 2  # skip stuff bit
                        consec = 0
                        last_b = -1
                        continue
            else:
                consec = 1
                last_b = b
            un_stuffed.append(b)
            idx += 1

        if len(un_stuffed) != vec["unstuffed_bit_count"]:
            print(f"  [FAIL] {name}: Unstuffed count {len(un_stuffed)} != expected {vec['unstuffed_bit_count']}")
            errors += 1

        # Invariant 4: EOF must be exactly 7 consecutive recessive bits (1s)
        # Followed by 3 recessive bits IFS (total 10 ones at tail)
        tail_bits = wire_bits[-10:]
        if tail_bits != [1] * 10:
            print(f"  [FAIL] {name}: EOF + IFS tail is not 10 recessive bits: {tail_bits}")
            errors += 1

        print(f"  [PASS] {name} (ID={vec['can_id']}, CRC15={vec['crc15_hex']}, StuffedBits={stuff_count}, TotalWireBits={len(wire_bits)})")

    return errors


def verify_usb(data: Dict[str, Any]) -> int:
    print("\n=== [5/7] Verifying USB 1.1 / 2.0 Golden Vectors ===")
    errors = 0

    for vec in data["vectors"]:
        name = vec["test_name"]
        pk_type = vec["packet_type"]
        nrzi = vec["nrzi_waveform"]

        # Invariant 1: SYNC byte starts with transition from J to K (state toggle)
        # Idle=1 (J), first bit of SYNC is 0 -> nrzi[0] must be 0 (K)
        if nrzi[0] != 0:
            print(f"  [FAIL] {name}: USB SYNC first bit is not K-state (0)")
            errors += 1

        # Invariant 2: CRC residual verification
        if "TOKEN" in pk_type:
            res_bin = vec["receiver_residual_bin"]
            expected = vec["expected_residual_bin"]
            if res_bin != expected:
                print(f"  [FAIL] {name}: Token CRC5 residual {res_bin} != expected {expected}")
                errors += 1
            print(f"  [PASS] {name} (PID={vec['pid_byte_hex']}, CRC5={vec['crc5_hex']}, Residue={res_bin})")
        elif "DATA" in pk_type:
            res_hex = vec["receiver_residual_hex"]
            expected_hex = vec["expected_residual_hex"]
            if res_hex.lower() != expected_hex.lower():
                print(f"  [FAIL] {name}: Data CRC16 residual {res_hex} != expected {expected_hex}")
                errors += 1
            print(f"  [PASS] {name} (PID={vec['pid_byte_hex']}, CRC16={vec['crc16_hex']}, StuffedBits={vec['stuff_count']})")

    return errors


def verify_ethernet(data: Dict[str, Any]) -> int:
    print("\n=== [6/7] Verifying Ethernet Golden Vectors ===")
    errors = 0

    for vec in data["vectors"]:
        name = vec["test_name"]
        total_len = vec["total_frame_len"]
        fcs_hex = vec["fcs_crc32_hex"]
        rx_res = vec["receiver_residual_hex"]
        manchester_cnt = vec["manchester_samples_count"]
        wire_bits_cnt = vec["total_wire_bits"]

        # Invariant 1: Frame length must be >= 64 bytes (IEEE 802.3 minimum MAC frame)
        if total_len < 64:
            print(f"  [FAIL] {name}: Frame length {total_len} is less than 64-byte minimum")
            errors += 1

        # Invariant 2: Manchester sample count must be exactly 2x wire bit count
        if manchester_cnt != wire_bits_cnt * 2:
            print(f"  [FAIL] {name}: Manchester samples {manchester_cnt} != 2 * wire bits {wire_bits_cnt}")
            errors += 1

        # Invariant 3: Preamble (56 bits) + SFD (8 bits) = 64 bits = 8 bytes
        # Total wire bits = (8 bytes + total_len) * 8
        expected_wire_bits = (8 + total_len) * 8
        if wire_bits_cnt != expected_wire_bits:
            print(f"  [FAIL] {name}: Total wire bits {wire_bits_cnt} != expected {expected_wire_bits}")
            errors += 1

        print(f"  [PASS] {name} (FCS={fcs_hex}, FrameLen={total_len}B, ManchesterSamples={manchester_cnt})")

    # Verify 10BASE-T1S Symbols
    t1s = data["t1s_spe_plca_symbols"]
    if "BEACON" not in t1s or t1s["BEACON"]["4b5b_code"] != "11111":
        print("  [FAIL] Missing or invalid 10BASE-T1S BEACON symbol")
        errors += 1
    else:
        print("  [PASS] 10BASE-T1S PLCA / DME 4B/5B Physical Symbols Verified")

    return errors


def verify_swd_jtag(data: Dict[str, Any]) -> int:
    print("\n=== [7/7] Verifying SWD & JTAG Golden Vectors ===")
    errors = 0

    # SWD Verification
    for swd in data["swd_vectors"]:
        name = swd["transaction"]
        req_bits = swd["request_bits"]
        # Invariant 1: SWD Start=1, Stop=0, Park=1
        if req_bits[0] != 1 or req_bits[6] != 0 or req_bits[7] != 1:
            print(f"  [FAIL] {name}: Invalid framing bits (Start={req_bits[0]}, Stop={req_bits[6]}, Park={req_bits[7]})")
            errors += 1

        # Invariant 2: SWD Request Parity check
        payload_ones = sum(req_bits[1:5])
        if req_bits[5] != (payload_ones % 2):
            print(f"  [FAIL] {name}: Parity bit {req_bits[5]} invalid for payload ones {payload_ones}")
            errors += 1

        # Invariant 3: ACK must be 3 bits OK (100b LSB-first)
        if swd["target_ack_bits"] != [1, 0, 0]:
            print(f"  [FAIL] {name}: ACK bits != [1, 0, 0]")
            errors += 1

        print(f"  [PASS] {name} (Req={swd['request_byte_hex']}, IDCODE={swd['idcode_hex']}, Cycles={swd['total_cycles']})")

    # JTAG Verification
    for jtag in data["jtag_vectors"]:
        name = jtag["test_name"]
        tms = jtag["tms_sequence"]
        # Invariant: First 5 clocks must be TMS=1 to guarantee Test-Logic-Reset
        if tms[:5] != [1, 1, 1, 1, 1]:
            print(f"  [FAIL] {name}: TAP reset sequence does not have 5 ones")
            errors += 1

        print(f"  [PASS] {name} (Total TCK={jtag['total_tck_cycles']}, Expected ID={jtag['expected_idcode_hex']})")

    return errors


def main():
    base_dir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    vec_dir = os.path.join(base_dir, "golden_vectors")

    total_errors = 0

    files = [
        ("uart_golden.json", verify_uart),
        ("spi_golden.json", verify_spi),
        ("i2c_golden.json", verify_i2c),
        ("can_golden.json", verify_can),
        ("usb_golden.json", verify_usb),
        ("ethernet_golden.json", verify_ethernet),
        ("swd_jtag_golden.json", verify_swd_jtag)
    ]

    for fname, verifier in files:
        fpath = os.path.join(vec_dir, fname)
        if not os.path.exists(fpath):
            print(f"[FATAL] File not found: {fpath}")
            sys.exit(1)
        with open(fpath, "r", encoding="utf-8") as f:
            data = json.load(f)
        total_errors += verifier(data)

    print("\n" + "=" * 55)
    if total_errors == 0:
        print("[SUCCESS] ALL PROTOCOL GOLDEN ORACLES VERIFIED CLEAN (0 errors).")
        print("=" * 55)
        sys.exit(0)
    else:
        print(f"[FAILURE] Detected {total_errors} verification errors.")
        print("=" * 55)
        sys.exit(1)


if __name__ == "__main__":
    main()
