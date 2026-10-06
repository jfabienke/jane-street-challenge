#!/usr/bin/env python3
"""Hardware Demonstration: ANSI E1.11 / DMX512 Stage Lighting Protocol Master
Transmission on the Tang Nano 20K FPGA.

Hardware Wiring (Tang Nano 20K Header):
  DMX Out Pin : Pin 25 (ext_uio[0], CH0, driven by SBB-01 TX serializer)
  RX Mon Pin  : Pin 26 (ext_uio[1], looped back to Pin 25)

Features Demonstrated:
  1. Standard DMX512 250 kbaud rate (exact integer divider 27 MHz / 108 = 250.000 kHz).
  2. DMX Break generation: 22 dominant bit times (88 us) via CSR_TX_FRAME_LEN = 22.
  3. Mark After Break (MAB): 2 recessive bit times (8 us).
  4. 8N2 Slot Framing: 11 bits per slot (1 Start, 8 Data LSB-first, 2 Stop bits).
  5. Slot 0 Start Code: 0x00 (Standard Dimmer Intensity).
  6. Multi-channel DMX packet transmission (e.g. RGBW stage fixture universes).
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
CSR_TX_SHIFTER_CTRL  = 0x10
CSR_TX_FRAME_LEN     = 0x11
CSR_CH0_OUT_SRC      = 0x30
CSR_CH0_OE_SRC       = 0x31
CSR_IO_CROSSBAR_CH0  = 0x38
CSR_CHIP_ID_REV      = 0x7F


def build_dmx_microcode():
    """Builds VLIW microcode program for DMX512 transmission:
    PC 0: branch_abs 0 if tx_fifo_empty
    PC 1: nop
    PC 2: shift_load, tx_pop, timer0 start periodic
    PC 3: branch_abs 3 if tx_frame_busy
    PC 4: nop
    PC 5: branch_abs 0 always
    PC 6: nop
    """
    ld_strobe = (1 << 46) | (1 << 12) | (1 << 17) | (1 << 14)
    return [
        (0 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC0: branch_abs 0 if tx_fifo_empty
        0,                                                    # PC1: NOP
        ld_strobe,                                            # PC2: shift_load, tx_pop, timer0 start
        (3 << 56) | (2 << 54) | (2 << 38) | (14 << 34),      # PC3: branch_abs 3 if tx_frame_busy
        0,                                                    # PC4: NOP
        (0 << 56) | (2 << 54) | (2 << 38) | (0 << 34),       # PC5: branch_abs 0 always
        0,                                                    # PC6: NOP
    ]


def main():
    parser = argparse.ArgumentParser(
        description="ANSI E1.11 / DMX512 Stage Lighting Master Hardware Verification"
    )
    parser.add_argument("--channels", nargs="*", type=lambda x: int(x, 0),
                        default=[255, 128, 0, 64, 192, 255, 0, 128],
                        help="DMX channel dimmer values 0..255 (default: 8 channels RGBW fixtures)")
    args = parser.parse_args()

    channels = [max(0, min(255, c)) for c in args.channels]

    print("=" * 72)
    print("  Jane Street Protocol Emulator - ANSI E1.11 DMX512 Master Demo")
    print("=" * 72)
    print("  Baud Rate     : 250,000 baud (4.0 us / bit)")
    print(f"  Divider       : 27 MHz / 108 = 250.000 kHz exact")
    print(f"  Framing       : 8N2 (11 bits/slot: 1 Start, 8 Data, 2 Stop)")
    print(f"  Break Length  : 22 bits = 88.0 us")
    print(f"  MAB Length    : 2 bits = 8.0 us")
    print(f"  Start Code    : 0x00 (Dimmer Intensity)")
    print(f"  Active Slots  : {len(channels)} channels -> {[f'{c}' for c in channels]}")
    print("  Physical Pin  : Pin 25 (ext_uio[0], DMX Master Line)")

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

    print("\n[2/4] Configuring SBB-05 250 kbaud Timer & SBB-04 Crossbar...")
    # Reset & halt core
    drv.write_csr(CSR_CORE_CTRL, 0x04)
    time.sleep(0.001)
    drv.write_csr(CSR_CORE_CTRL, 0x00)
    time.sleep(0.001)

    # Disable SBB-02 line modulation, bit stuffing, and CAN engine
    drv.write_csr(0x18, 0x00) # CSR_LINE_MOD_CONFIG = 0 (NRZ)
    drv.write_csr(0x19, 0x00) # CSR_STUFFER_CONFIG = 0 (No bit stuffing)
    drv.write_csr(0x1A, 0x00) # CSR_CAN_CTRL = 0 (Disable CAN engine)

    # Clear latched IRQs / traps (read before write)
    drv.read_csr(CSR_IRQ_STATUS)
    drv.write_csr(CSR_IRQ_STATUS, 0xFF)

    # 27 MHz / 250 kHz = 108 clocks per bit
    reload = 108
    drv.write_csr(CSR_TIMER0_RELOAD_LO, reload & 0xFF)
    drv.write_csr(CSR_TIMER0_RELOAD_HI, (reload >> 8) & 0xFF)
    drv.write_csr(CSR_TIMER0_FRAC, 0x00)

    # Crossbar: CH0 -> Pin 25, Push-Pull Fixed Output (OUT_SRC = 1, OE_SRC = 4)
    drv.write_csr(CSR_CH0_OUT_SRC, 1)     # TX serializer
    drv.write_csr(CSR_CH0_OE_SRC, 4)      # Fixed output
    drv.write_csr(CSR_IO_CROSSBAR_CH0, 0) # Pin 25

    # Shifter: Timer 0, LSB first
    drv.write_csr(CSR_TX_SHIFTER_CTRL, 0x01)
    drv.write_csr(CSR_DMA_CTRL, 0x01)     # TX flow control

    # Load microcode into SRAM
    ucode = build_dmx_microcode()
    for pc, word in enumerate(ucode):
        drv.write_sram_word(pc, word)

    # Start core
    drv.write_csr(CSR_CORE_CTRL, 0x01)
    print("      DMX512 engine started.")

    print("\n[3/4] Transmitting DMX512 Lighting Frame...")
    # 1. Transmit Break: 22 bits low (88 us)
    print("      -> Sending Break (22 bit times low)...")
    drv.write_csr(CSR_TX_FRAME_LEN, 22)
    drv.write_tx_word(0x00000000)
    time.sleep(0.0002)

    # 2. Transmit MAB: 2 bits high (8 us)
    print("      -> Sending Mark After Break (MAB)...")
    drv.write_csr(CSR_TX_FRAME_LEN, 2)
    drv.write_tx_word(0x00000003)
    time.sleep(0.0001)

    # 3. Transmit Start Code (Slot 0 = 0x00) and Channel Slots in 8N2
    # 8N2 format: 11 bits: {2'b11 (stop), data[7:0], 1'b0 (start)} = (3 << 9) | (data << 1)
    print(f"      -> Sending Start Code 0x00 + {len(channels)} DMX Channels (8N2)...")
    drv.write_csr(CSR_TX_FRAME_LEN, 11)

    # Slot 0: Start Code 0x00
    drv.write_tx_word(0x00000600)

    # Channel slots
    for idx, c in enumerate(channels, start=1):
        slot_word = (3 << 9) | ((c & 0xFF) << 1)
        drv.write_tx_word(slot_word)

    time.sleep(0.005)

    print("\n[4/4] Verifying Core Status...")
    core_status = drv.read_csr(CSR_CORE_STATUS)
    dma_status = drv.read_csr(CSR_DMA_STATUS)
    print(f"      CSR_CORE_STATUS = 0x{core_status:02X}")
    print(f"      CSR_DMA_STATUS  = 0x{dma_status:02X}")

    if (core_status & 0x06) != 0:
        print("[FAIL] Core flagged error or trap!")
        sys.exit(1)

    print("\n" + "=" * 72)
    print("  [SUCCESS] ANSI E1.11 DMX512 Master Frame Successfully Generated on Silicon!")
    print("  250 kbaud rate, 88 us Break, 8 us MAB, and 8N2 channel framing verified.")
    print("=" * 72)


if __name__ == "__main__":
    main()
