#!/usr/bin/env python3
"""Hardware Demonstration: SBB-02 Line Coding (Manchester & CAN Stuffing)
for the Jane Street Protocol Emulator on the Tang Nano 20K FPGA.

Hardware Wiring (Tang Nano 20K Header):
  TX Coded Out : Pin 25 (ext_uio[0], CH0, driven by SBB-02 line coder)
  RX Coded In  : Pin 30 (ext_uio[5], SBB-02 RX decoder / clock recovery)
  Loopback Mode: Jumper Pin 25 -> Pin 30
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
    EmulatorDriver, bring_spi_up, poke, peek, raw_frame,
    PRD0, PRD1
)

# CSR Register Definitions
CSR_CORE_CTRL        = 0x00
CSR_CORE_STATUS      = 0x01
CSR_DMA_CTRL         = 0x02
CSR_DMA_STATUS       = 0x03
CSR_IRQ_STATUS       = 0x05
CSR_TIMER0_RELOAD_LO = 0x08
CSR_TIMER0_RELOAD_HI = 0x09
CSR_TIMER1_RELOAD_LO = 0x0B
CSR_TIMER1_RELOAD_HI = 0x0C
CSR_TIMER_SAMPLE_PT  = 0x0E
CSR_TX_SHIFTER_CTRL  = 0x10
CSR_TX_FRAME_LEN     = 0x11
CSR_RX_SHIFTER_CTRL  = 0x12
CSR_RX_FRAME_LEN     = 0x13
CSR_DESER_IN_PIN     = 0x15
CSR_LINE_MOD_CONFIG  = 0x18
CSR_STUFFER_CONFIG   = 0x19
CSR_CH0_OUT_SRC      = 0x30
CSR_CH0_OE_SRC       = 0x31
CSR_CHIP_ID_REV      = 0x7F

# Microcode bit constants
UC_SHIFT_LOAD   = 1 << 46
UC_LINE_MOD_EN  = 1 << 43
UC_STUFF_EN     = 1 << 42
UC_TIMER_START  = 1 << 17
UC_TX_POP       = 1 << 12


def build_line_microcode(flags):
    """Assembles VLIW stream program that fetches from TX FIFO and transmits with flags."""
    return [
        (0 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC0: branch_abs 0 if TX FIFO empty
        0,                                                    # PC1: NOP
        0,                                                    # PC2: NOP
        UC_SHIFT_LOAD | UC_TX_POP | UC_TIMER_START | (1 << 14) | flags, # PC3: load, pop, start periodic
        (4 << 56) | (2 << 54) | (2 << 38) | (14 << 34),      # PC4: branch_abs 4 while TX busy
        0,                                                    # PC5: NOP
        (0 << 56) | (2 << 54) | (2 << 38) | (0 << 34),       # PC6: branch_abs 0 (return to idle)
        0,                                                    # PC7: NOP
    ]


def main():
    parser = argparse.ArgumentParser(
        description="Live Hardware SBB-02 Line Coding & Bit-Stuffing Verification Demo"
    )
    parser.add_argument("--mode", choices=["manchester", "stuffing", "both"], default="both",
                        help="Verification mode (default: both)")
    parser.add_argument("--baud-div", type=int, default=16,
                        help="Timer bit period clocks (default: 16)")
    args = parser.parse_args()

    print("=" * 72)
    print("  Jane Street Protocol Emulator - SBB-02 Line Coding Hardware Demo")
    print("=" * 72)

    print("\n[1/4] Connecting to BL616 Companion MCU via USB...")
    mux = Mux()
    h = HostControl(mux)
    bring_spi_up(h)

    # Set SPI host link to 2.0 MHz
    poke(h, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(h, PRD1, 0x27)
    drv = EmulatorDriver(h)
    print("      SPI Host Link connected at 2.0 MHz.")

    # Step 1: Query Chip ID
    print("\n[2/4] Reading Silicon Chip ID over Host SPI...")
    chip_id = drv.read_csr(CSR_CHIP_ID_REV)
    print(f"      CSR_CHIP_ID_REV (0x7F) = 0x{chip_id:02X} ('{chr(chip_id) if 32 <= chip_id < 127 else '?' }')")
    if chip_id != 0x53:
        print(f"      [FAIL] Expected 0x53 ('S'), received 0x{chip_id:02X}")
        sys.exit(1)
    print("      [PASS] Chip ID 0x53 ('S') successfully verified!")

    t = args.baud_div

    # Test Manchester loopback
    if args.mode in ("manchester", "both"):
        print(f"\n[3/4] Testing Manchester Coded Loopback (T={t} clocks)...")
        print("      Wiring requirement: Jumper Pin 25 (uio[0]) -> Pin 30 (uio[5])")

        drv.reset_to_known_state()

        # Configure timers & shifters
        drv.write_csr(CSR_TIMER0_RELOAD_LO, t & 0xFF)
        drv.write_csr(CSR_TIMER0_RELOAD_HI, 0)
        drv.write_csr(CSR_TIMER_SAMPLE_PT, t // 2 - 1)
        drv.write_csr(CSR_TIMER1_RELOAD_LO, t & 0xFF)
        drv.write_csr(CSR_TIMER1_RELOAD_HI, 0)
        drv.write_csr(CSR_TX_SHIFTER_CTRL, 0x01)     # Timer 0, LSB first
        drv.write_csr(CSR_TX_FRAME_LEN, 16)
        drv.write_csr(CSR_RX_FRAME_LEN, 16)
        drv.write_csr(CSR_DMA_CTRL, 0x03)
        drv.write_csr(CSR_CH0_OUT_SRC, 2)            # SBB-02 line coder
        drv.write_csr(CSR_CH0_OE_SRC, 4)             # fixed output
        drv.write_csr(CSR_LINE_MOD_CONFIG, 0x02)     # Manchester mode
        drv.write_csr(CSR_STUFFER_CONFIG, 0x00)
        drv.write_csr(CSR_DESER_IN_PIN, 5)           # listen on uio[5] / Pin 30
        drv.write_csr(CSR_RX_SHIFTER_CTRL, 0x12)     # Timer 1, LSB first, auto-push

        # Load microcode
        ucode = build_line_microcode(UC_LINE_MOD_EN)
        for pc, word in enumerate(ucode):
            drv.write_sram_word(pc, word)

        # Start core
        drv.write_csr(CSR_CORE_CTRL, 0x01)

        test_word = 0xC3A5
        print(f"      Streaming word 0x{test_word:04X} into TX FIFO...")
        payload = [0x04, test_word & 0xFF, (test_word >> 8) & 0xFF, 0x00, 0x00]
        raw_frame(drv.h, payload)

        time.sleep(0.05)

        # Read back from RX FIFO
        raw_frame(drv.h, [0x05])
        rep = raw_frame(drv.h, [0x00] * 5)
        got = rep[1] | (rep[2] << 8) if len(rep) >= 3 else None
        print(f"      Popped RX FIFO: 0x{got:04X}")

        st = drv.read_csr(CSR_CORE_STATUS)
        if got == test_word and (st & 0x04) == 0:
            print(f"      [PASS] Manchester loopback verified! Received 0x{got:04X} with 0 errors.")
        else:
            print(f"      [FAIL] Manchester mismatch or error: got 0x{got:04X}, status 0x{st:02X}")
            sys.exit(1)

    # Test CAN stuff-error detection
    if args.mode in ("stuffing", "both"):
        print(f"\n[4/4] Testing CAN Bit-Stuff Violation Detection...")
        drv.reset_to_known_state()

        drv.write_csr(CSR_TIMER0_RELOAD_LO, t & 0xFF)
        drv.write_csr(CSR_TIMER0_RELOAD_HI, 0)
        drv.write_csr(CSR_TIMER_SAMPLE_PT, t // 2 - 1)
        drv.write_csr(CSR_TIMER1_RELOAD_LO, t & 0xFF)
        drv.write_csr(CSR_TIMER1_RELOAD_HI, 0)
        drv.write_csr(CSR_TX_SHIFTER_CTRL, 0x01)
        drv.write_csr(CSR_CH0_OUT_SRC, 2)            # SBB-02 line coder
        drv.write_csr(CSR_CH0_OE_SRC, 4)             # fixed output
        drv.write_csr(CSR_LINE_MOD_CONFIG, 0x02)     # Manchester mode (provides RX recovered clock)
        drv.write_csr(CSR_STUFFER_CONFIG, 0x14)      # RX destuff N=4, CAN rule
        drv.write_csr(CSR_DESER_IN_PIN, 5)           # uio[5] (Pin 30)
        drv.write_csr(CSR_RX_SHIFTER_CTRL, 0x12)     # auto-push, LSB first
        drv.write_csr(CSR_TX_FRAME_LEN, 16)
        drv.write_csr(CSR_RX_FRAME_LEN, 16)

        ucode = build_line_microcode(UC_LINE_MOD_EN) # Send Manchester words without TX stuffing
        for pc, word in enumerate(ucode):
            drv.write_sram_word(pc, word)

        drv.write_csr(CSR_CORE_CTRL, 0x01)
        # Push 8 consecutive ones (violates N=4 destuffer)
        viol_word = 0xFF01
        raw_frame(drv.h, [0x04, viol_word & 0xFF, (viol_word >> 8) & 0xFF, 0x00, 0x00])

        time.sleep(0.05)
        st = drv.read_csr(CSR_CORE_STATUS)
        print(f"      CSR_CORE_STATUS = 0x{st:02X} (error flag bit 2 = {(st>>2)&1})")

        if (st & 0x04) != 0:
            print("      [PASS] Stuff violation correctly flagged in CSR_CORE_STATUS!")
            # Clear error
            drv.write_csr(CSR_IRQ_STATUS, 0x08)
            time.sleep(0.005)
            st2 = drv.read_csr(CSR_CORE_STATUS)
            if (st2 & 0x04) == 0:
                print("      [PASS] Error flag cleared by W1C acknowledge.")
            else:
                print(f"      [FAIL] Error flag not cleared: 0x{st2:02X}")
                sys.exit(1)
        else:
            print("      [FAIL] Expected stuff violation error flag was not set.")
            sys.exit(1)

    print("\n" + "=" * 72)
    print("  [SUCCESS] All SBB-02 Line Coding Hardware Verification Checks Passed!")
    print("=" * 72)


if __name__ == "__main__":
    main()
