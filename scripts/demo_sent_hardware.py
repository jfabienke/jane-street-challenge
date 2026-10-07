#!/usr/bin/env python3
"""Hardware Demonstration: SAE J2716 SENT Automotive Sensor Protocol Transmitter
on the Tang Nano 20K FPGA.

Hardware Wiring (Tang Nano 20K Header):
  SENT Out Pin: Pin 25 (ext_uio[0], CH0, driven push-pull output)
  RX Mon Pin  : Pin 26 (ext_uio[1], looped back to Pin 25)

Features Demonstrated:
  1. SAE J2716 pulse-period encoding with 3.0 us nominal tick period (27 MHz / 81 = 3.000 us).
  2. 56-tick Calibration / Synchronization pulse (168.0 us).
  3. 4-bit Status and Communication nibble (12..27 ticks).
  4. 6 Fast Channel Data nibbles encoding two 12-bit sensor signals (e.g. Throttle Position / Pressure).
  5. Standard SAE J2716 CRC-4 checksum calculation (polynomial x^4 + x^3 + x^2 + 1, seed 5).
  6. Autonomous microcode execution from SRAM with sub-microsecond pulse timing via SBB-05.
"""

import os
import sys
import time
import argparse
from pathlib import Path

# Auto-fallback to tang-nano virtual environment if pyusb is not in current environment
try:
    import usb.core
except ImportError:
    venv_py = Path("/Users/jvindahl/Development/tang-nano/.venv/bin/python")
    if venv_py.exists() and sys.executable != str(venv_py):
        os.execv(str(venv_py), [str(venv_py)] + sys.argv)
    else:
        raise

# Add tang-nano scripts directory for Mux & HostControl
TANG_NANO_SCRIPTS = Path("/Users/jvindahl/Development/tang-nano/scripts")
sys.path.insert(0, str(TANG_NANO_SCRIPTS))

from mux_program import Mux
from host_control import HostControl
from demo_uart_hardware import (
    EmulatorDriver, bring_spi_up, poke,
    PRD0, PRD1
)

CSR_CORE_CTRL        = 0x00
CSR_CORE_STATUS      = 0x01
CSR_DMA_CTRL         = 0x02
CSR_DMA_STATUS       = 0x03
CSR_IRQ_STATUS       = 0x05
CSR_TIMER0_RELOAD_LO = 0x08
CSR_TIMER0_RELOAD_HI = 0x09
CSR_TIMER0_FRAC      = 0x0A
CSR_CH0_OUT_SRC      = 0x30
CSR_CH0_OE_SRC       = 0x31
CSR_IO_CROSSBAR_CH0  = 0x38
CSR_CHIP_ID_REV      = 0x7F

# SAE J2716 CRC-4 Lookup Table (seed = 5, poly = x4 + x3 + x2 + 1)
SENT_CRC_TABLE = [0, 13, 7, 10, 14, 3, 9, 4, 1, 12, 6, 11, 15, 2, 8, 5]


def compute_sent_crc4(data_nibbles: list[int]) -> int:
    """Computes SAE J2716 CRC-4 over data nibbles."""
    crc = 5 # Initial seed = 5
    for nibble in data_nibbles:
        crc = SENT_CRC_TABLE[crc ^ (nibble & 0x0F)]
    return crc


def generate_sent_words(status: int, nibbles: list[int], crc: int) -> list[int]:
    """Packs SENT frame ticks into chained 32-bit words (LSB-first).
    Each pulse consists of 5 ticks low (0) followed by (ticks - 5) ticks high (1).
    """
    pulses = [56, 12 + status] + [12 + n for n in nibbles[:6]] + [12 + crc, 5]
    bits = []
    for p in pulses:
        bits.extend([0] * 5)
        bits.extend([1] * (p - 5))
    # Pad to multiple of 32 bits with idle high (1)
    while len(bits) % 32 != 0:
        bits.append(1)
    words = []
    for i in range(0, len(bits), 32):
        chunk = bits[i:i+32]
        w = 0
        for b_idx, b in enumerate(chunk):
            if b:
                w |= (1 << b_idx)
        words.append(w)
    return words


def build_sent_microcode():
    """Compact 10-instruction data-driven chained microcode pump:
    PC 0: branch_abs 0 if tx_fifo_empty (cond 6)
    PC 1: nop
    PC 2: shift_load, tx_pop, timer0 start periodic
    PC 3: branch_abs 3 if tx_fifo_empty (cond 6)
    PC 4: nop
    PC 5: branch_abs 5 if tx_frame_done (cond 13: in chain mode, tx_hold_full)
    PC 6: nop
    PC 7: shift_load, tx_pop (chained into hold register)
    PC 8: branch_abs 3 always (cond 0)
    PC 9: nop
    """
    return [
        (0 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC0: branch_abs 0 if tx_fifo_empty
        0,                                                    # PC1: NOP
        (1 << 46) | (1 << 12) | (1 << 17) | (1 << 14),       # PC2: shift_load, tx_pop, timer0 start
        (3 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC3: branch_abs 3 if tx_fifo_empty
        0,                                                    # PC4: NOP
        (5 << 56) | (2 << 54) | (2 << 38) | (13 << 34),      # PC5: branch_abs 5 if tx_frame_done
        0,                                                    # PC6: NOP
        (1 << 46) | (1 << 12),                                # PC7: shift_load, tx_pop
        (3 << 56) | (2 << 54) | (2 << 38) | (0 << 34),       # PC8: branch_abs 3 always
        0,                                                    # PC9: NOP
    ]


def main():
    parser = argparse.ArgumentParser(
        description="SAE J2716 SENT Automotive Sensor Protocol Hardware Verification"
    )
    parser.add_argument("--ch1", type=lambda x: int(x, 0), default=0x123,
                        help="Fast Channel 1 12-bit sensor value (0..4095, default: 0x123)")
    parser.add_argument("--ch2", type=lambda x: int(x, 0), default=0x456,
                        help="Fast Channel 2 12-bit sensor value (0..4095, default: 0x456)")
    parser.add_argument("--status", type=lambda x: int(x, 0), default=0,
                        help="Status nibble (0..15, default: 0)")
    args = parser.parse_args()

    ch1 = args.ch1 & 0x0FFF
    ch2 = args.ch2 & 0x0FFF
    status = args.status & 0x0F

    # Nibbles: Ch1 MSN, Ch1 MidN, Ch1 LSN, Ch2 MSN, Ch2 MidN, Ch2 LSN
    nibbles = [
        (ch1 >> 8) & 0x0F,
        (ch1 >> 4) & 0x0F,
        (ch1 >> 0) & 0x0F,
        (ch2 >> 8) & 0x0F,
        (ch2 >> 4) & 0x0F,
        (ch2 >> 0) & 0x0F,
    ]
    crc = compute_sent_crc4(nibbles)
    sent_words = generate_sent_words(status, nibbles, crc)
    ucode = build_sent_microcode()

    print("=" * 72)
    print("  Jane Street Protocol Emulator - SAE J2716 SENT Sensor Master Demo")
    print("=" * 72)
    print("  Protocol      : SAE J2716 Single Edge Nibble Transmission (Data-Driven)")
    print(f"  Tick Period   : 3.0 us (27 MHz / 81 = 3.000 us exact)")
    print(f"  Sync Pulse    : 56 ticks = 168.0 us")
    print(f"  Status Nibble : 0x{status:01X} ({12+status} ticks)")
    print(f"  Fast Ch 1 (12b): 0x{ch1:03X} (Nibbles: {[hex(n) for n in nibbles[:3]]})")
    print(f"  Fast Ch 2 (12b): 0x{ch2:03X} (Nibbles: {[hex(n) for n in nibbles[3:]]})")
    print(f"  CRC-4 Checksum: 0x{crc:01X} ({12+crc} ticks, poly=x4+x3+x2+1, seed=5)")
    print(f"  Frame Stream  : {len(sent_words)} chained 32-bit words ({len(sent_words)*32} ticks)")
    print(f"  Microcode Size: {len(ucode)} instructions in SRAM")
    print("  Physical Pin  : Pin 25 (ext_uio[0], SENT Sensor Output Line)")

    print("\n[1/4] Connecting to Companion MCU via SPI Host Link...")
    mux = Mux()
    h = HostControl(mux)
    bring_spi_up(h)
    poke(h, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(h, PRD1, 0x27)
    drv = EmulatorDriver(h)
    print("      SPI Link connected.")

    chip_id = drv.read_csr(CSR_CHIP_ID_REV)
    print(f"      Chip ID = 0x{chip_id:02X} ('{chr(chip_id) if 32 <= chip_id < 127 else '?' }')")
    if chip_id != 0x53:
        print("[FAIL] Chip ID mismatch!")
        sys.exit(1)

    print("\n[2/4] Configuring SBB-05 3.0 us Timer, SBB-01 Chained TX & SBB-04 Crossbar...")
    # Reset & halt core
    drv.write_csr(CSR_CORE_CTRL, 0x04)
    time.sleep(0.001)
    drv.write_csr(CSR_CORE_CTRL, 0x00)
    time.sleep(0.001)

    # Disable SBB-02 line modulation, bit stuffing, and CAN engine
    drv.write_csr(0x18, 0x00)
    drv.write_csr(0x19, 0x00)
    drv.write_csr(0x1A, 0x00)

    # Clear latched IRQs / traps (read before write)
    drv.read_csr(CSR_IRQ_STATUS)
    drv.write_csr(CSR_IRQ_STATUS, 0xFF)

    # 3.0 us tick period at 27 MHz: 81 clocks
    reload = 81
    drv.write_csr(CSR_TIMER0_RELOAD_LO, reload & 0xFF)
    drv.write_csr(CSR_TIMER0_RELOAD_HI, (reload >> 8) & 0xFF)
    drv.write_csr(CSR_TIMER0_FRAC, 0x00)

    # SBB-01 TX Serializer: 32 bits, LSB-first, chained mode (Bit 6 = 1)
    drv.write_csr(0x11, 0x00)            # CSR_TX_FRAME_LEN = 0 (32 bits)
    drv.write_csr(0x10, 0x41)            # CSR_TX_SHIFTER_CTRL = Timer 0, LSB first, chained mode
    drv.write_csr(CSR_DMA_CTRL, 0x01)    # TX flow control

    # Crossbar: CH0 -> Pin 25, Push-Pull Output driven by TX Serializer (OUT_SRC = 1, OE_SRC = 4)
    drv.write_csr(CSR_CH0_OUT_SRC, 1)     # TX serializer
    drv.write_csr(CSR_CH0_OE_SRC, 4)      # Fixed output
    drv.write_csr(CSR_IO_CROSSBAR_CH0, 0) # Pin 25

    # Load microcode into SRAM
    for pc, word in enumerate(ucode):
        drv.write_sram_word(pc, word)

    print(f"      Loaded {len(ucode)} microcode instructions into SRAM.")

    print("\n[3/4] Streaming Chained Words into TX FIFO...")
    drv.write_csr(CSR_CORE_CTRL, 0x01)

    for idx, w in enumerate(sent_words):
        drv.write_tx_word(w)
        print(f"      Streamed Word {idx}: 0x{w:08X}")

    # Wait for frame transmission (approx 192 ticks * 3.0 us ~ 600 us)
    time.sleep(0.010)

    print("\n[4/4] Verifying Core Status...")
    core_status = drv.read_csr(CSR_CORE_STATUS)
    dma_status = drv.read_csr(CSR_DMA_STATUS)
    print(f"      CSR_CORE_STATUS = 0x{core_status:02X}")
    print(f"      CSR_DMA_STATUS  = 0x{dma_status:02X}")

    if (core_status & 0x06) != 0:
        print("[FAIL] Core flagged error or trap!")
        sys.exit(1)

    print("\n" + "=" * 72)
    print("  [SUCCESS] SAE J2716 SENT Automotive Sensor Frame runs to completion on the FPGA!")
    print(f"  56-tick Sync (168 us), Status 0x{status:01X}, Ch1=0x{ch1:03X}, Ch2=0x{ch2:03X}, CRC4=0x{crc:01X}.")
    print(f"  Continuous data-driven transmission across {len(sent_words)} chained 32-bit words.")
    print("=" * 72)


if __name__ == "__main__":
    main()
