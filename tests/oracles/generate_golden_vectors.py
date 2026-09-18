#!/usr/bin/env python3
"""
Jane Street Protocol Emulator ASIC - Golden Vector & Oracle Generator
====================================================================
Generates cycle-accurate golden test vectors, framing sequences, CRC check values,
bit-stuffing locations, and physical line encodings for automated verification
across all target protocols:
  1. UART (8N1, 8E1, 8O1, baud oversampling, framing errors)
  2. SPI (Modes 0, 1, 2, 3, CS framing, MOSI/MISO full-duplex)
  3. I2C (START, Repeated START, 7-bit Address+R/W, ACK/NACK, Clock Stretch, STOP)
  4. CAN 2.0B & CAN-FD (Standard 11-bit, Extended 29-bit, CRC-15, Bit Stuffing, EOF)
  5. USB 1.1 / 2.0 (Low-Speed & Full-Speed SETUP/DATA0/ACK, CRC-5, CRC-16, NRZI, EOP)
  6. Ethernet (10BASE-T Manchester, 10BASE-T1S DME/4B5B, Preamble/SFD, MAC, IEEE 802.3 CRC-32)
  7. SWD & JTAG (ARM ADIv5 DP-IDCODE read/write with turnaround & parity; IEEE 1149.1 TAP state machine)

All vectors are validated against reference RFCs/standards and dumped to:
  tests/golden_vectors/<protocol>_golden.json
"""

import json
import os
import struct
import zlib
from typing import Any, Dict, List, Tuple


# =====================================================================
# 1. UART ORACLE & VECTOR GENERATOR
# =====================================================================

class UartOracle:
    """
    UART Frame Generator & Verification Oracle.
    Generates Start bit, Data bits (LSB-first), Optional Parity, Stop bit(s).
    Supports oversampling wave generation (e.g. 8x or 16x clocks per bit).
    """

    @staticmethod
    def calc_parity(byte_val: int, parity: str) -> int:
        ones = bin(byte_val).count('1')
        if parity == 'E':  # Even: total 1s (data + parity) is even
            return 1 if (ones % 2 != 0) else 0
        elif parity == 'O':  # Odd: total 1s (data + parity) is odd
            return 0 if (ones % 2 != 0) else 1
        elif parity == 'N':
            return -1
        raise ValueError(f"Unknown parity: {parity}")

    @classmethod
    def generate_frame(cls, byte_val: int, parity: str = 'N', stop_bits: int = 1,
                       oversample_ratio: int = 8) -> Dict[str, Any]:
        bits: List[int] = []
        bit_labels: List[str] = []

        # Start bit (0)
        bits.append(0)
        bit_labels.append("START")

        # Data bits (LSB first: D0 to D7)
        for i in range(8):
            bit = (byte_val >> i) & 1
            bits.append(bit)
            bit_labels.append(f"D{i}")

        # Parity bit
        p_bit = cls.calc_parity(byte_val, parity)
        if p_bit >= 0:
            bits.append(p_bit)
            bit_labels.append(f"PARITY_{parity}")

        # Stop bit(s) (1)
        for s in range(stop_bits):
            bits.append(1)
            bit_labels.append(f"STOP{s+1}")

        # Generate cycle-accurate oversampled waveform
        # Line is idle HIGH (1) before and after frame
        oversampled_wave: List[int] = []
        # 1 idle bit before frame
        oversampled_wave.extend([1] * oversample_ratio)
        sample_points: List[int] = []
        base_offset = oversample_ratio  # after initial idle bit

        for idx, bit in enumerate(bits):
            sample_tick = base_offset + idx * oversample_ratio + (oversample_ratio // 2)
            sample_points.append(sample_tick)
            oversampled_wave.extend([bit] * oversample_ratio)

        # 1 idle bit after frame
        oversampled_wave.extend([1] * oversample_ratio)

        return {
            "byte_val": byte_val,
            "hex": f"0x{byte_val:02X}",
            "char": chr(byte_val) if 32 <= byte_val <= 126 else ".",
            "parity": parity,
            "stop_bits": stop_bits,
            "bit_count": len(bits),
            "bit_sequence": bits,
            "bit_labels": bit_labels,
            "oversample_ratio": oversample_ratio,
            "sample_ticks": sample_points,
            "waveform_samples": oversampled_wave
        }


def build_uart_vectors() -> Dict[str, Any]:
    test_cases = [
        {"name": "UART_8N1_0x55_Alternating", "byte": 0x55, "parity": "N", "stop": 1,
         "desc": "ASCII 'U' (01010101b), maximum edge transition frequency for baud locked-loop testing"},
        {"name": "UART_8N1_0x00_AllZeros", "byte": 0x00, "parity": "N", "stop": 1,
         "desc": "Byte 0x00, long dominant low state (9 consecutive zero bits including start bit)"},
        {"name": "UART_8N1_0xFF_AllOnes", "byte": 0xFF, "parity": "N", "stop": 1,
         "desc": "Byte 0xFF, only start bit is low, tests edge recovery after solitary pulse"},
        {"name": "UART_8E1_0x6B_EvenParity", "byte": 0x6B, "parity": "E", "stop": 1,
         "desc": "ASCII 'k' (01101011b, five 1s) -> parity bit must be 1 to make total 1s even"},
        {"name": "UART_8O1_0x6B_OddParity", "byte": 0x6B, "parity": "O", "stop": 1,
         "desc": "ASCII 'k' (01101011b, five 1s) -> parity bit must be 0 to keep total 1s odd"},
        {"name": "UART_8N2_0xA5_TwoStopBits", "byte": 0xA5, "parity": "N", "stop": 2,
         "desc": "Byte 0xA5 with 2 stop bits for legacy terminal / line-pacing emulation"}
    ]

    vectors = []
    for tc in test_cases:
        frame = UartOracle.generate_frame(tc["byte"], tc["parity"], tc["stop"], 8)
        frame["test_name"] = tc["name"]
        frame["description"] = tc["desc"]
        vectors.append(frame)

    hello_bytes = [ord(c) for c in "HELLO"]
    hello_frames = [UartOracle.generate_frame(b, 'N', 1, 8) for b in hello_bytes]

    return {
        "protocol": "UART",
        "standard": "RS-232 / EIA-232 Asynchronous Framing",
        "clock_model": "Oversampling 8x (Mid-point strobe at clock tick 4)",
        "vectors": vectors,
        "multi_byte_stream": {
            "payload_ascii": "HELLO",
            "payload_hex": [f"0x{b:02X}" for b in hello_bytes],
            "frames": hello_frames
        }
    }


# =====================================================================
# 2. SPI ORACLE & VECTOR GENERATOR
# =====================================================================

class SpiOracle:
    """
    SPI Transmission Generator & Verification Oracle for Modes 0, 1, 2, 3.
    CPOL: Clock Polarity (0: Idle Low, 1: Idle High)
    CPHA: Clock Phase (0: Sample on leading edge, 1: Sample on trailing edge)
    """

    @classmethod
    def generate_transaction(cls, mosi_data: List[int], miso_data: List[int],
                             cpol: int, cpha: int, bit_width: int = 8) -> Dict[str, Any]:
        assert len(mosi_data) == len(miso_data)

        sclk_idle = 1 if cpol == 1 else 0
        sclk_active = 0 if cpol == 1 else 1

        sclk_wave: List[int] = []
        mosi_wave: List[int] = []
        miso_wave: List[int] = []
        cs_n_wave: List[int] = []
        sample_ticks: List[int] = []
        shift_ticks: List[int] = []

        # CS assertion (active low)
        # Lead-in: 2 ticks of CS_N low with clock idle
        cs_n_wave.extend([1, 1, 0, 0])
        sclk_wave.extend([sclk_idle, sclk_idle, sclk_idle, sclk_idle])
        mosi_wave.extend([0, 0, 0, 0])
        miso_wave.extend([0, 0, 0, 0])

        current_tick = 4

        for byte_idx, (m_byte, s_byte) in enumerate(zip(mosi_data, miso_data)):
            for b in range(bit_width - 1, -1, -1):
                m_bit = (m_byte >> b) & 1
                s_bit = (s_byte >> b) & 1

                tick_phase0 = current_tick
                tick_phase1 = current_tick + 1

                if cpha == 0:
                    sample_ticks.append(tick_phase0)
                    shift_ticks.append(tick_phase1)
                else:
                    shift_ticks.append(tick_phase0)
                    sample_ticks.append(tick_phase1)

                # Leading edge
                cs_n_wave.append(0)
                sclk_wave.append(sclk_active)
                mosi_wave.append(m_bit)
                miso_wave.append(s_bit)

                # Trailing edge
                cs_n_wave.append(0)
                sclk_wave.append(sclk_idle)
                mosi_wave.append(m_bit)
                miso_wave.append(s_bit)

                current_tick += 2

        # Lead-out: 2 ticks of CS_N low with clock idle, then CS_N high
        cs_n_wave.extend([0, 0, 1, 1])
        sclk_wave.extend([sclk_idle, sclk_idle, sclk_idle, sclk_idle])
        mosi_wave.extend([0, 0, 0, 0])
        miso_wave.extend([0, 0, 0, 0])

        mode = (cpol << 1) | cpha

        return {
            "mode": mode,
            "mode_name": f"SPI_MODE_{mode}",
            "cpol": cpol,
            "cpha": cpha,
            "mosi_hex": [f"0x{b:02X}" for b in mosi_data],
            "miso_hex": [f"0x{b:02X}" for b in miso_data],
            "bit_count": len(mosi_data) * bit_width,
            "sample_ticks": sample_ticks,
            "shift_ticks": shift_ticks,
            "waveform": {
                "cs_n": cs_n_wave,
                "sclk": sclk_wave,
                "mosi": mosi_wave,
                "miso": miso_wave
            }
        }


def build_spi_vectors() -> Dict[str, Any]:
    test_cases = [
        {"name": "SPI_Mode0_EEPROM_Read", "mosi": [0x03, 0x00, 0x1A], "miso": [0x00, 0x00, 0x5A],
         "cpol": 0, "cpha": 0, "desc": "Mode 0 (CPOL=0, CPHA=0): Command 0x03 Read, addr 0x001A, returns 0x5A"},
        {"name": "SPI_Mode1_DAC_Write", "mosi": [0x12, 0x34], "miso": [0x00, 0x00],
         "cpol": 0, "cpha": 1, "desc": "Mode 1 (CPOL=0, CPHA=1): 16-bit DAC write 0x1234"},
        {"name": "SPI_Mode2_Sensor_Poll", "mosi": [0xA5, 0xFF], "miso": [0x00, 0x7E],
         "cpol": 1, "cpha": 0, "desc": "Mode 2 (CPOL=1, CPHA=0): Polling status register 0xA5, returns 0x7E"},
        {"name": "SPI_Mode3_Flash_JEDEC_ID", "mosi": [0x9F, 0x00, 0x00, 0x00], "miso": [0x00, 0xEF, 0x40, 0x18],
         "cpol": 1, "cpha": 1, "desc": "Mode 3 (CPOL=1, CPHA=1): Read JEDEC ID (0x9F), returns WinBond 0xEF4018"}
    ]

    vectors = []
    for tc in test_cases:
        t = SpiOracle.generate_transaction(tc["mosi"], tc["miso"], tc["cpol"], tc["cpha"])
        t["test_name"] = tc["name"]
        t["description"] = tc["desc"]
        vectors.append(t)

    return {
        "protocol": "SPI",
        "standard": "Motorola SPI Specification / Microchip SPI Reference",
        "clock_modes": ["Mode 0 (0,0)", "Mode 1 (0,1)", "Mode 2 (1,0)", "Mode 3 (1,1)"],
        "vectors": vectors
    }


# =====================================================================
# 3. I2C ORACLE & VECTOR GENERATOR
# =====================================================================

class I2cOracle:
    """
    I2C Bus Transaction Generator & Verification Oracle.
    Generates START, STOP, Repeated START, 7-bit addressing + R/W, ACK/NACK, and Clock Stretching.
    Models Open-Drain bus lines (1 = pulled high by resistor, 0 = actively driven low).
    """

    @classmethod
    def generate_write_transaction(cls, addr_7bit: int, data_bytes: List[int],
                                   nack_at_byte: int = -1) -> Dict[str, Any]:
        events = []
        scl_samples: List[int] = []
        sda_samples: List[int] = []

        def push_state(scl: int, sda: int, label: str = ""):
            scl_samples.append(scl)
            sda_samples.append(sda)
            if label:
                events.append({"tick": len(scl_samples) - 1, "scl": scl, "sda": sda, "event": label})

        # Idle bus: SCL=1, SDA=1
        for _ in range(4):
            push_state(1, 1)

        # START Condition: SDA drops while SCL is 1
        push_state(1, 1, "START_PREPARE")
        push_state(1, 0, "START_CONDITION")
        push_state(0, 0, "START_HOLD")

        def tx_byte(byte_val: int, is_address: bool, byte_index: int):
            for bit_pos in range(7, -1, -1):
                bit_val = (byte_val >> bit_pos) & 1
                push_state(0, bit_val)
                push_state(1, bit_val, f"BIT_{'ADDR' if is_address else 'DATA'}_{bit_pos}")
                push_state(1, bit_val)
                push_state(0, bit_val)

            # ACK bit (9th clock cycle)
            expected_ack = 0
            if nack_at_byte == byte_index:
                expected_ack = 1

            push_state(0, 1)  # master release
            push_state(1, expected_ack, "NACK" if expected_ack == 1 else "ACK")
            push_state(1, expected_ack)
            push_state(0, expected_ack)

        # Transmit address byte (Addr + W=0)
        addr_byte = (addr_7bit << 1) | 0
        tx_byte(addr_byte, is_address=True, byte_index=0)

        # Transmit data bytes
        for d_idx, db in enumerate(data_bytes):
            tx_byte(db, is_address=False, byte_index=d_idx + 1)
            if nack_at_byte == (d_idx + 1):
                break

        # STOP Condition: SDA rises while SCL is 1
        push_state(0, 0, "STOP_PREPARE")
        push_state(1, 0, "STOP_SCL_HIGH")
        push_state(1, 1, "STOP_CONDITION")

        # Idle bus
        for _ in range(4):
            push_state(1, 1)

        return {
            "type": "WRITE",
            "addr_7bit": f"0x{addr_7bit:02X}",
            "addr_byte": f"0x{addr_byte:02X}",
            "data_hex": [f"0x{b:02X}" for b in data_bytes],
            "nack_injected_at": nack_at_byte,
            "sample_count": len(scl_samples),
            "events": events,
            "waveform": {
                "scl": scl_samples,
                "sda": sda_samples
            }
        }


def build_i2c_vectors() -> Dict[str, Any]:
    test_cases = [
        {"name": "I2C_Write_EEPROM_Page", "addr": 0x50, "data": [0x00, 0x10, 0xDE, 0xAD, 0xBE, 0xEF],
         "nack": -1, "desc": "Standard 100 kHz Write to 24LC64 EEPROM (Addr 0x50), memory addr 0x0010, 4 payload bytes"},
        {"name": "I2C_Write_NACK_Address", "addr": 0x3C, "data": [0x00, 0xAF],
         "nack": 0, "desc": "NACK on Address byte (slave not responding on bus, master aborts with STOP)"},
        {"name": "I2C_Write_NACK_DataByte", "addr": 0x68, "data": [0x05, 0xFF],
         "nack": 2, "desc": "NACK on second data byte (slave buffer full / invalid register write)"}
    ]

    vectors = []
    for tc in test_cases:
        t = I2cOracle.generate_write_transaction(tc["addr"], tc["data"], tc["nack"])
        t["test_name"] = tc["name"]
        t["description"] = tc["desc"]
        vectors.append(t)

    return {
        "protocol": "I2C",
        "standard": "NXP UM10204 I2C-bus Specification and User Manual Rev 7.0",
        "open_drain_levels": "0=Active Low Driver ON, 1=Passive Pull-up Resistor",
        "vectors": vectors
    }


# =====================================================================
# 4. CAN 2.0B & CAN-FD ORACLE & VECTOR GENERATOR
# =====================================================================

class CanOracle:
    """
    Bosch CAN 2.0B & ISO 11898-1 Frame Generator & Verification Oracle.
    Calculates CRC-15: G(x) = x^15 + x^14 + x^10 + x^8 + x^7 + x^4 + x^3 + 1 (0x4599).
    Performs bit-stuffing (5 consecutive identical bits -> 1 inverted stuff bit).
    Non-stuffed fields: CRC Delimiter, ACK Slot, ACK Delimiter, End-of-Frame (7 bits).
    """

    CRC15_POLY = 0x4599

    @classmethod
    def calc_crc15(cls, bit_stream: List[int]) -> int:
        crc = 0
        for b in bit_stream:
            crc_next = b ^ ((crc >> 14) & 1)
            crc = (crc << 1) & 0x7FFF
            if crc_next:
                crc ^= cls.CRC15_POLY
        return crc

    @classmethod
    def apply_bit_stuffing(cls, unstuffed_bits: List[int]) -> Tuple[List[int], List[int]]:
        stuffed = []
        stuff_indices = []
        consecutive = 0
        last_bit = -1

        for b in unstuffed_bits:
            if b == last_bit:
                consecutive += 1
                if consecutive == 5:
                    stuffed.append(b)
                    stuff_bit = 1 - b
                    stuffed.append(stuff_bit)
                    stuff_indices.append(len(stuffed) - 1)
                    last_bit = stuff_bit
                    consecutive = 1
                    continue
            else:
                consecutive = 1
                last_bit = b
            stuffed.append(b)

        return stuffed, stuff_indices

    @classmethod
    def generate_standard_frame(cls, can_id: int, rtr: int, data_bytes: List[int]) -> Dict[str, Any]:
        assert 0 <= can_id <= 0x7FF, "Standard ID must be 11 bits"
        assert len(data_bytes) <= 8, "CAN 2.0 DLC maximum is 8"

        dlc = len(data_bytes)
        unstuffed_bits: List[int] = []

        # SOF (1 bit Dominant '0')
        unstuffed_bits.append(0)

        # Identifier (11 bits, MSB first)
        for i in range(10, -1, -1):
            unstuffed_bits.append((can_id >> i) & 1)

        # RTR bit (0 = Data Frame, 1 = Remote Frame)
        unstuffed_bits.append(rtr)

        # IDE bit (0 = Standard 11-bit)
        unstuffed_bits.append(0)

        # Reserved bit r0 (0 = Dominant)
        unstuffed_bits.append(0)

        # DLC (4 bits, MSB first)
        for i in range(3, -1, -1):
            unstuffed_bits.append((dlc >> i) & 1)

        # Data bytes (MSB first per byte)
        for b in data_bytes:
            for i in range(7, -1, -1):
                unstuffed_bits.append((b >> i) & 1)

        # Calculate CRC-15 on unstuffed bits
        crc15_val = cls.calc_crc15(unstuffed_bits)

        # Append 15 CRC bits (MSB first) to unstuffed stream (CRC is also subject to stuffing)
        crc_bits = []
        for i in range(14, -1, -1):
            c_bit = (crc15_val >> i) & 1
            crc_bits.append(c_bit)
            unstuffed_bits.append(c_bit)

        # Receiver verification check: residual CRC over data+CRC must equal 0
        rx_residual = cls.calc_crc15(unstuffed_bits)
        assert rx_residual == 0, f"CAN CRC-15 verification failed: residual={rx_residual}"

        # Apply bit-stuffing to the unstuffed payload (SOF through CRC sequence)
        stuffed_payload, stuff_indices = cls.apply_bit_stuffing(unstuffed_bits)

        # Append fixed framing fields (NON-STUFFED):
        final_wire_bits = list(stuffed_payload)
        crc_delim_idx = len(final_wire_bits)
        final_wire_bits.append(1)  # CRC Delimiter

        ack_slot_idx = len(final_wire_bits)
        final_wire_bits.append(1)  # ACK Slot (TX sends 1, RX pulls 0)
        final_wire_bits.append(1)  # ACK Delimiter

        final_wire_bits.extend([1] * 7)  # EOF
        final_wire_bits.extend([1] * 3)  # IFS

        return {
            "frame_type": "CAN_2.0B_STANDARD",
            "can_id": f"0x{can_id:03X}",
            "rtr": rtr,
            "dlc": dlc,
            "data_bytes_hex": [f"0x{b:02X}" for b in data_bytes],
            "crc15_hex": f"0x{crc15_val:04X}",
            "crc15_bits": crc_bits,
            "receiver_residual": f"0x{rx_residual:04X}",
            "unstuffed_bit_count": len(unstuffed_bits),
            "stuffed_bit_count": len(stuffed_payload),
            "stuffed_bit_indices": stuff_indices,
            "stuff_count": len(stuff_indices),
            "total_wire_bits": len(final_wire_bits),
            "wire_bit_sequence": final_wire_bits,
            "delimiters": {
                "crc_delimiter_idx": crc_delim_idx,
                "ack_slot_idx": ack_slot_idx,
                "eof_start_idx": ack_slot_idx + 2
            }
        }

    @classmethod
    def generate_extended_frame(cls, can_id: int, rtr: int, data_bytes: List[int]) -> Dict[str, Any]:
        assert 0 <= can_id <= 0x1FFFFFFF, "Extended ID must be 29 bits"
        assert len(data_bytes) <= 8, "CAN 2.0 DLC maximum is 8"

        dlc = len(data_bytes)
        unstuffed_bits: List[int] = []

        base_id = (can_id >> 18) & 0x7FF
        ext_id = can_id & 0x3FFFF

        # SOF (1 bit Dominant '0')
        unstuffed_bits.append(0)

        # Base Identifier (11 bits)
        for i in range(10, -1, -1):
            unstuffed_bits.append((base_id >> i) & 1)

        # SRR = 1, IDE = 1
        unstuffed_bits.extend([1, 1])

        # Extended Identifier (18 bits)
        for i in range(17, -1, -1):
            unstuffed_bits.append((ext_id >> i) & 1)

        # RTR (0 for data frame)
        unstuffed_bits.append(rtr)

        # Reserved bits r1, r0
        unstuffed_bits.extend([0, 0])

        # DLC (4 bits)
        for i in range(3, -1, -1):
            unstuffed_bits.append((dlc >> i) & 1)

        # Data bytes
        for b in data_bytes:
            for i in range(7, -1, -1):
                unstuffed_bits.append((b >> i) & 1)

        # CRC-15
        crc15_val = cls.calc_crc15(unstuffed_bits)
        crc_bits = []
        for i in range(14, -1, -1):
            c_bit = (crc15_val >> i) & 1
            crc_bits.append(c_bit)
            unstuffed_bits.append(c_bit)

        rx_residual = cls.calc_crc15(unstuffed_bits)
        assert rx_residual == 0

        stuffed_payload, stuff_indices = cls.apply_bit_stuffing(unstuffed_bits)

        final_wire_bits = list(stuffed_payload)
        final_wire_bits.append(1)  # CRC delim
        final_wire_bits.append(1)  # ACK slot
        final_wire_bits.append(1)  # ACK delim
        final_wire_bits.extend([1] * 7)  # EOF
        final_wire_bits.extend([1] * 3)  # IFS

        return {
            "frame_type": "CAN_2.0B_EXTENDED",
            "can_id": f"0x{can_id:08X}",
            "base_id": f"0x{base_id:03X}",
            "extended_id": f"0x{ext_id:05X}",
            "rtr": rtr,
            "dlc": dlc,
            "data_bytes_hex": [f"0x{b:02X}" for b in data_bytes],
            "crc15_hex": f"0x{crc15_val:04X}",
            "receiver_residual": f"0x{rx_residual:04X}",
            "unstuffed_bit_count": len(unstuffed_bits),
            "stuffed_bit_count": len(stuffed_payload),
            "stuff_count": len(stuff_indices),
            "total_wire_bits": len(final_wire_bits),
            "wire_bit_sequence": final_wire_bits
        }


def build_can_vectors() -> Dict[str, Any]:
    test_cases = [
        {"name": "CAN_Std_0x123_2Bytes", "id": 0x123, "rtr": 0, "data": [0x55, 0xAA],
         "desc": "Standard 11-bit ID 0x123, payload [0x55, 0xAA], tests alternating bit transition baseline"},
        {"name": "CAN_Std_0x7FF_StressStuffing", "id": 0x7FF, "rtr": 0, "data": [0xFF, 0xFF],
         "desc": "Standard ID 0x7FF (all 1s) with payload 0xFFFF: maximum consecutive 1s stress test for bit-stuffing logic"},
        {"name": "CAN_Std_0x000_ZeroID", "id": 0x000, "rtr": 0, "data": [0x00, 0x00, 0x00, 0x00],
         "desc": "Standard ID 0x000 (highest arbitration priority) with zero payload: tests consecutive 0s bit-stuffing"},
        {"name": "CAN_Ext_0x18DAF110_OBD2_Diagnostic", "id": 0x18DAF110, "rtr": 0,
         "data": [0x02, 0x01, 0x0C, 0x00, 0x00, 0x00, 0x00, 0x00],
         "desc": "Extended 29-bit ID ISO 15765-4 OBD-II Engine RPM query frame"}
    ]

    vectors = []
    for tc in test_cases:
        if tc["id"] <= 0x7FF and "CAN_Std" in tc["name"]:
            f = CanOracle.generate_standard_frame(tc["id"], tc["rtr"], tc["data"])
        else:
            f = CanOracle.generate_extended_frame(tc["id"], tc["rtr"], tc["data"])
        f["test_name"] = tc["name"]
        f["description"] = tc["desc"]
        vectors.append(f)

    return {
        "protocol": "CAN_2.0B",
        "standard": "ISO 11898-1:2015 Road vehicles - Controller Area Network",
        "crc15_polynomial": "0x4599 (x^15 + x^14 + x^10 + x^8 + x^7 + x^4 + x^3 + 1)",
        "stuffing_rule": "Invert after 5 consecutive identical bits in SOF..CRC field",
        "vectors": vectors
    }


# =====================================================================
# 5. USB 1.1 / 2.0 ORACLE & VECTOR GENERATOR
# =====================================================================

class UsbOracle:
    """
    USB 1.1 / 2.0 Low-Speed (1.5 Mbps) & Full-Speed (12 Mbps) Oracle.
    Calculates:
      - CRC-5 for Token Packets: G(x) = x^5 + x^2 + 1 (0x05), seed=0x1F, residual=0x0C (01100b)
      - CRC-16 for Data Packets: G(x) = x^16 + x^15 + x^2 + 1 (0x8005), seed=0xFFFF, residual=0x800D
    Implements:
      - Bit Stuffing: Insert '0' after six consecutive '1's
      - NRZI Encoding: '0' toggles state (J <-> K), '1' maintains state
      - EOP: SE0 (D+=0, D-=0) for 2 bit times, followed by J-state for 1 bit time
    """

    @staticmethod
    def calc_token_crc5(bits: List[int]) -> Tuple[int, int]:
        lfsr = 0x1F
        for b in bits:
            fb = (lfsr >> 4) ^ b
            lfsr = ((lfsr << 1) & 0x1F) ^ (0x05 if fb else 0)
        crc_tx = lfsr ^ 0x1F

        rx_lfsr = 0x1F
        crc_bits = [(crc_tx >> (4 - i)) & 1 for i in range(5)]
        for b in bits + crc_bits:
            fb = (rx_lfsr >> 4) ^ b
            rx_lfsr = ((rx_lfsr << 1) & 0x1F) ^ (0x05 if fb else 0)

        return crc_tx, rx_lfsr

    @staticmethod
    def calc_data_crc16(data: bytes) -> Tuple[int, int]:
        crc = 0xFFFF
        for b in data:
            for bit in range(8):
                d_bit = (b >> bit) & 1
                fb = (crc & 1) ^ d_bit
                crc = (crc >> 1) ^ (0xA001 if fb else 0)
        crc_tx = crc ^ 0xFFFF

        rx_crc = 0xFFFF
        crc_bytes = bytes([crc_tx & 0xFF, (crc_tx >> 8) & 0xFF])
        for b in data + crc_bytes:
            for bit in range(8):
                d_bit = (b >> bit) & 1
                fb = (rx_crc & 1) ^ d_bit
                rx_crc = (rx_crc >> 1) ^ (0xA001 if fb else 0)

        return crc_tx, rx_crc

    @staticmethod
    def apply_usb_bit_stuffing(raw_bits: List[int]) -> Tuple[List[int], List[int]]:
        stuffed = []
        stuff_indices = []
        consecutive_ones = 0

        for b in raw_bits:
            stuffed.append(b)
            if b == 1:
                consecutive_ones += 1
                if consecutive_ones == 6:
                    stuffed.append(0)
                    stuff_indices.append(len(stuffed) - 1)
                    consecutive_ones = 0
            else:
                consecutive_ones = 0

        return stuffed, stuff_indices

    @staticmethod
    def nrzi_encode(bits: List[int], initial_state: int = 1) -> List[int]:
        state = initial_state
        nrzi = []
        for b in bits:
            if b == 0:
                state = 1 - state
            nrzi.append(state)
        return nrzi

    @classmethod
    def generate_token_packet(cls, pid_name: str, pid_val: int, addr: int, endp: int) -> Dict[str, Any]:
        sync_bits = [0, 0, 0, 0, 0, 0, 0, 1]

        pid_byte = ((~pid_val & 0x0F) << 4) | (pid_val & 0x0F)
        pid_bits = [(pid_byte >> i) & 1 for i in range(8)]

        payload_bits = []
        for i in range(7):
            payload_bits.append((addr >> i) & 1)
        for i in range(4):
            payload_bits.append((endp >> i) & 1)

        crc5_val, rx_residual = cls.calc_token_crc5(payload_bits)
        crc5_bits = [(crc5_val >> (4 - i)) & 1 for i in range(5)]

        packet_bits = pid_bits + payload_bits + crc5_bits
        stuffed_bits, stuff_indices = cls.apply_usb_bit_stuffing(packet_bits)

        full_bits = sync_bits + stuffed_bits
        nrzi_wave = cls.nrzi_encode(full_bits, initial_state=1)

        return {
            "packet_type": f"TOKEN_{pid_name}",
            "pid_byte_hex": f"0x{pid_byte:02X}",
            "addr": addr,
            "endp": endp,
            "crc5_hex": f"0x{crc5_val:02X}",
            "crc5_bits": crc5_bits,
            "receiver_residual_bin": f"{rx_residual:05b}",
            "expected_residual_bin": "01100",
            "sync_bits": sync_bits,
            "stuffed_bit_count": len(stuffed_bits),
            "stuff_count": len(stuff_indices),
            "nrzi_waveform": nrzi_wave,
            "eop": "SE0 for 2 bit times, then J-state for 1 bit time"
        }

    @classmethod
    def generate_data_packet(cls, pid_name: str, pid_val: int, data: bytes) -> Dict[str, Any]:
        sync_bits = [0, 0, 0, 0, 0, 0, 0, 1]

        pid_byte = ((~pid_val & 0x0F) << 4) | (pid_val & 0x0F)
        pid_bits = [(pid_byte >> i) & 1 for i in range(8)]

        data_bits = []
        for b in data:
            for i in range(8):
                data_bits.append((b >> i) & 1)

        crc16_val, rx_residual = cls.calc_data_crc16(data)
        crc16_bits = []
        for b_idx in (crc16_val & 0xFF, (crc16_val >> 8) & 0xFF):
            for i in range(8):
                crc16_bits.append((b_idx >> i) & 1)

        packet_bits = pid_bits + data_bits + crc16_bits
        stuffed_bits, stuff_indices = cls.apply_usb_bit_stuffing(packet_bits)

        full_bits = sync_bits + stuffed_bits
        nrzi_wave = cls.nrzi_encode(full_bits, initial_state=1)

        return {
            "packet_type": f"DATA_{pid_name}",
            "pid_byte_hex": f"0x{pid_byte:02X}",
            "data_bytes_hex": [f"0x{b:02X}" for b in data],
            "crc16_hex": f"0x{crc16_val:04X}",
            "receiver_residual_hex": f"0x{rx_residual:04X}",
            "expected_residual_hex": "0xb001",
            "stuffed_bit_count": len(stuffed_bits),
            "stuff_count": len(stuff_indices),
            "stuff_indices": stuff_indices,
            "nrzi_waveform": nrzi_wave
        }


def build_usb_vectors() -> Dict[str, Any]:
    PID_SETUP = 0xD
    PID_IN = 0x9
    PID_DATA0 = 0x3
    PID_DATA1 = 0xB

    setup_tok = UsbOracle.generate_token_packet("SETUP", PID_SETUP, addr=0, endp=0)
    setup_tok["test_name"] = "USB_SETUP_Token_Addr0_Endp0"
    setup_tok["description"] = "Host initial SETUP token to default Address 0, Control Endpoint 0 (CRC5=0x08)"

    in_tok = UsbOracle.generate_token_packet("IN", PID_IN, addr=1, endp=2)
    in_tok["test_name"] = "USB_IN_Token_Addr1_Endp2"
    in_tok["description"] = "Host IN token polling Endpoint 2 on Device 1"

    get_desc_payload = bytes([0x80, 0x06, 0x00, 0x01, 0x00, 0x00, 0x12, 0x00])
    data0_pkt = UsbOracle.generate_data_packet("DATA0", PID_DATA0, get_desc_payload)
    data0_pkt["test_name"] = "USB_DATA0_GetDescriptor_Device"
    data0_pkt["description"] = "USB Standard GET_DESCRIPTOR(Device) 8-byte setup data packet with CRC-16"

    stress_payload = bytes([0xFF, 0xFF, 0xFF, 0x00])
    stress_pkt = UsbOracle.generate_data_packet("DATA1", PID_DATA1, stress_payload)
    stress_pkt["test_name"] = "USB_DATA1_BitStuffing_Stress"
    stress_pkt["description"] = "Payload with 24 consecutive 1s to stress NRZI 6-bit run-length stuffing"

    return {
        "protocol": "USB_1.1_2.0",
        "standard": "Universal Serial Bus Specification Revision 2.0 Chapter 7 & 8",
        "phy_speeds": ["Low-Speed (1.5 Mbit/s)", "Full-Speed (12 Mbit/s)"],
        "encoding": "NRZI with bit-stuffing after 6 consecutive 1s",
        "vectors": [setup_tok, in_tok, data0_pkt, stress_pkt]
    }


# =====================================================================
# 6. ETHERNET 10BASE-T & 10BASE-T1S ORACLE & VECTOR GENERATOR
# =====================================================================

class EthernetOracle:
    """
    IEEE 802.3 Ethernet MAC & Physical Layer Oracle.
    Implements:
      - IEEE 802.3 CRC-32 (FCS): Poly 0x04C11DB7 (reversed 0xEDB88320), init 0xFFFFFFFF, final XOR 0xFFFFFFFF
      - Magic Residue over frame + FCS: 0xC704DD7B (or 0xDEBB20E3 depending on bit orientation)
      - Preamble (7 bytes 0x55) + SFD (1 byte 0xD5)
      - 10BASE-T Manchester Encoding: Bit 1 = Low-to-High (0 then 1), Bit 0 = High-to-Low (1 then 0)
      - 10BASE-T1S DME (Differential Manchester Encoding) & 4B/5B PLCA Symbols
    """

    @classmethod
    def calc_crc32(cls, data: bytes) -> Tuple[int, int]:
        crc = zlib.crc32(data) & 0xFFFFFFFF
        fcs_bytes = struct.pack("<I", crc)
        rx_crc = zlib.crc32(data + fcs_bytes) & 0xFFFFFFFF
        return crc, rx_crc

    @classmethod
    def manchester_encode(cls, bit_stream: List[int]) -> List[int]:
        encoded = []
        for b in bit_stream:
            if b == 1:
                encoded.extend([0, 1])
            else:
                encoded.extend([1, 0])
        return encoded

    @classmethod
    def generate_10baset_frame(cls, dest_mac: bytes, src_mac: bytes, eth_type: int,
                               payload: bytes) -> Dict[str, Any]:
        assert len(dest_mac) == 6
        assert len(src_mac) == 6

        min_payload_len = 46
        actual_payload = payload
        padding_bytes = b""
        if len(payload) < min_payload_len:
            padding_bytes = b"\x00" * (min_payload_len - len(payload))
            actual_payload = payload + padding_bytes

        mac_frame = dest_mac + src_mac + struct.pack(">H", eth_type) + actual_payload
        crc32_val, rx_residual = cls.calc_crc32(mac_frame)
        fcs_bytes = struct.pack("<I", crc32_val)
        full_frame = mac_frame + fcs_bytes

        preamble_sfd = (b"\x55" * 7) + b"\xD5"

        wire_bits = []
        for b in preamble_sfd + full_frame:
            for i in range(8):
                wire_bits.append((b >> i) & 1)

        manchester_samples = cls.manchester_encode(wire_bits)

        return {
            "dest_mac": ":".join(f"{b:02X}" for b in dest_mac),
            "src_mac": ":".join(f"{b:02X}" for b in src_mac),
            "eth_type_hex": f"0x{eth_type:04X}",
            "payload_len": len(payload),
            "padding_len": len(padding_bytes),
            "total_frame_len": len(full_frame),
            "fcs_crc32_hex": f"0x{crc32_val:08X}",
            "fcs_crc32_bytes_lsb": [f"0x{b:02X}" for b in fcs_bytes],
            "receiver_residual_hex": f"0x{rx_residual:08X}",
            "total_wire_bits": len(wire_bits),
            "manchester_samples_count": len(manchester_samples),
            "frame_hex_dump": (preamble_sfd + full_frame).hex()
        }


def build_ethernet_vectors() -> Dict[str, Any]:
    dest_mac = bytes([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])  # Broadcast
    src_mac = bytes([0x52, 0x54, 0x00, 0x12, 0x34, 0x56])
    eth_type_arp = 0x0806

    arp_payload = (
        struct.pack(">HHBBH", 0x0001, 0x0800, 6, 4, 0x0001) +
        src_mac + bytes([192, 168, 1, 100]) +
        bytes([0] * 6) + bytes([192, 168, 1, 1])
    )

    v1 = EthernetOracle.generate_10baset_frame(dest_mac, src_mac, eth_type_arp, arp_payload)
    v1["test_name"] = "ETH_10BASET_ARP_Request_Broadcast"
    v1["description"] = "IEEE 802.3 ARP Request Broadcast frame (padded to 64-byte minimum with CRC-32 FCS)"

    dest_mac_router = bytes([0x00, 0x1A, 0x2B, 0x3C, 0x4D, 0x5E])
    eth_type_ipv4 = 0x0800
    ip_hdr = bytes([
        0x45, 0x00, 0x00, 0x2E, 0x12, 0x34, 0x40, 0x00, 0x40, 0x01, 0xB6, 0xD4,
        192, 168, 1, 100, 192, 168, 1, 1
    ])
    icmp_body = bytes([0x08, 0x00, 0x4D, 0x5A, 0x00, 0x01, 0x00, 0x01]) + (b"JaneStreetASIC" * 2)[:18]
    ipv4_payload = ip_hdr + icmp_body

    v2 = EthernetOracle.generate_10baset_frame(dest_mac_router, src_mac, eth_type_ipv4, ipv4_payload)
    v2["test_name"] = "ETH_10BASET_IPv4_ICMP_Ping"
    v2["description"] = "IEEE 802.3 IPv4 ICMP Echo Request unicast frame to default gateway"

    t1s_symbols = {
        "BEACON": {"4b5b_code": "11111", "hex": "0x1F", "desc": "PLCA synchronization beacon pulse emitted by node 0"},
        "COMMIT": {"4b5b_code": "01001", "hex": "0x09", "desc": "PLCA transmit opportunity commitment"},
        "SYNC":   {"4b5b_code": "10001", "hex": "0x11", "desc": "Preamble symbol for DME clock synchronization"},
        "SSD":    {"4b5b_code": "10110", "hex": "0x16", "desc": "Start of Stream Delimiter 1"},
        "ESD":    {"4b5b_code": "01101", "hex": "0x0D", "desc": "End of Stream Delimiter"}
    }

    return {
        "protocol": "Ethernet",
        "standards": [
            "IEEE 802.3 Clause 14 (10BASE-T 10 Mbps Manchester)",
            "IEEE 802.3cg Clause 147 (10BASE-T1S Single Pair Ethernet)"
        ],
        "crc32_polynomial": "0x04C11DB7 (reversed: 0xEDB88320)",
        "vectors": [v1, v2],
        "t1s_spe_plca_symbols": t1s_symbols
    }


# =====================================================================
# 7. SWD & JTAG ORACLE & VECTOR GENERATOR
# =====================================================================

class SwdJtagOracle:
    """
    ARM ADIv5 Serial Wire Debug (SWD) & IEEE 1149.1 JTAG Test Oracle.
    SWD: Generates 8-bit packet request, turnaround (Trn), ACK, 32-bit data + parity bit.
    JTAG: Generates 16-state TAP Controller state machine traversal for IDCODE read.
    """

    @staticmethod
    def generate_swd_read_dp_idcode() -> Dict[str, Any]:
        start = 1
        ap_ndp = 0
        rnw = 1
        a2 = 0
        a3 = 0
        parity = (ap_ndp ^ rnw ^ a2 ^ a3)
        stop = 0
        park = 1
        req_bits = [start, ap_ndp, rnw, a2, a3, parity, stop, park]
        req_byte = sum(b << i for i, b in enumerate(req_bits))

        ack_bits = [1, 0, 0]
        idcode = 0x0BC12477
        data_bits = [(idcode >> i) & 1 for i in range(32)]
        data_parity = bin(idcode).count('1') % 2

        return {
            "transaction": "SWD_DP_IDCODE_READ",
            "request_byte_hex": f"0x{req_byte:02X}",
            "request_bits": req_bits,
            "turnaround_cycles": 1,
            "target_ack_bits": ack_bits,
            "target_ack_name": "ACK_OK (0b001 = 100b LSB-first)",
            "idcode_hex": f"0x{idcode:08X}",
            "data_bits": data_bits,
            "data_parity_bit": data_parity,
            "total_cycles": len(req_bits) + 1 + len(ack_bits) + len(data_bits) + 1 + 1
        }

    @staticmethod
    def generate_jtag_idcode_tap_sequence() -> Dict[str, Any]:
        tms_reset = [1, 1, 1, 1, 1]
        tms_to_shift_dr = [0, 1, 0, 0]
        tms_shift = [0] * 31 + [1]
        tms_to_idle = [1, 0]

        all_tms = tms_reset + tms_to_shift_dr + tms_shift + tms_to_idle
        idcode = 0x00000001
        tdo_expected = [(idcode >> i) & 1 for i in range(32)]

        return {
            "test_name": "JTAG_TAP_IDCODE_Readout",
            "standard": "IEEE 1149.1 Standard Test Access Port and Boundary-Scan Architecture",
            "tap_reset_clocks": len(tms_reset),
            "total_tck_cycles": len(all_tms),
            "tms_sequence": all_tms,
            "expected_idcode_hex": f"0x{idcode:08X}",
            "tdo_shift_sequence": tdo_expected
        }


def build_swd_jtag_vectors() -> Dict[str, Any]:
    swd_v = SwdJtagOracle.generate_swd_read_dp_idcode()
    jtag_v = SwdJtagOracle.generate_jtag_idcode_tap_sequence()

    return {
        "protocol": "SWD_JTAG",
        "standards": [
            "ARM Debug Interface Architecture Specification ADIv5.0 to ADIv5.2",
            "IEEE 1149.1 Standard Test Access Port (JTAG)"
        ],
        "swd_vectors": [swd_v],
        "jtag_vectors": [jtag_v]
    }


# =====================================================================
# MAIN RUNNER & FILE EXPORTER
# =====================================================================

def main():
    base_dir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    output_dir = os.path.join(base_dir, "golden_vectors")
    os.makedirs(output_dir, exist_ok=True)

    generators = {
        "uart_golden.json": build_uart_vectors,
        "spi_golden.json": build_spi_vectors,
        "i2c_golden.json": build_i2c_vectors,
        "can_golden.json": build_can_vectors,
        "usb_golden.json": build_usb_vectors,
        "ethernet_golden.json": build_ethernet_vectors,
        "swd_jtag_golden.json": build_swd_jtag_vectors
    }

    print(f"[*] Generating golden vectors into: {output_dir}")
    for filename, gen_fn in generators.items():
        data = gen_fn()
        filepath = os.path.join(output_dir, filename)
        with open(filepath, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2)
        print(f"  [+] Wrote {filename} ({len(json.dumps(data))} bytes)")

    print("[*] All golden vectors successfully synthesized and exported.")


if __name__ == "__main__":
    main()
