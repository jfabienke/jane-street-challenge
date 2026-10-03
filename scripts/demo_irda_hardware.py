#!/usr/bin/env python3
"""Hardware Demonstration: SBB-02 IrDA SIR (3/16-Pulse Mode & UART Pulse Decode)
for the Jane Street Protocol Emulator on the Tang Nano 20K FPGA.

Hardware Wiring (Tang Nano 20K Header):
  TX IrDA Out  : Pin 25 (ext_uio[0], CH0, SBB-02 active-low 3/16 pulses)
  RX IrDA In   : Pin 26 (ext_uio[1], UART RX deserializer with IrDA pulse decode)
  Loopback Mode: Jumper Pin 25 -> Pin 26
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
CSR_PRESCALER_DIV    = 0x03  # Prescaler divisor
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
UC_TIMER_START  = 1 << 17
UC_TX_POP       = 1 << 12


def build_irda_microcode():
    """Assembles VLIW stream program that fetches UART frames from TX FIFO and sends with IrDA modulation."""
    return [
        (0 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC0: branch_abs 0 if TX FIFO empty
        0,                                                    # PC1: NOP
        0,                                                    # PC2: NOP
        UC_SHIFT_LOAD | UC_TX_POP | UC_TIMER_START | (1 << 14) | UC_LINE_MOD_EN, # PC3: load, pop, start periodic
        (4 << 56) | (2 << 54) | (2 << 38) | (14 << 34),      # PC4: branch_abs 4 while TX busy
        0,                                                    # PC5: NOP
        (0 << 56) | (2 << 54) | (2 << 38) | (0 << 34),       # PC6: branch_abs 0 (return to idle)
        0,                                                    # PC7: NOP
    ]


def main():
    parser = argparse.ArgumentParser(
        description="Live Hardware SBB-02 IrDA SIR 3/16-Pulse Verification Demo"
    )
    parser.add_argument("--baud-div", type=int, default=32,
                        help="Timer bit period clocks in fast simulation mode, or ticks (default: 32)")
    parser.add_argument("--data", type=str, default="41 00 A5",
                        help="Hex bytes to transmit via IrDA (default: '41 00 A5')")
    args = parser.parse_args()

    # Parse test bytes
    test_bytes = [int(x, 16) for x in args.data.replace(",", " ").split()]

    print("=" * 72)
    print("  Jane Street Protocol Emulator - SBB-02 IrDA SIR Hardware Demo")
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
    p = round(3 * t / 16)
    sample_pt = t - 1 - p

    print(f"\n[3/4] Configuring IrDA SIR Mode (T={t}, 3/16 pulse={p} ticks)...")
    print("      Wiring requirement: Jumper Pin 25 (uio[0]) -> Pin 26 (uio[1])")

    # Reset & halt core
    drv.write_csr(CSR_CORE_CTRL, 0x04)
    time.sleep(0.001)
    drv.write_csr(CSR_CORE_CTRL, 0x00)

    # Configure Timer 0 and Timer 1
    drv.write_csr(CSR_TIMER0_RELOAD_LO, t & 0xFF)
    drv.write_csr(CSR_TIMER0_RELOAD_HI, 0)
    drv.write_csr(CSR_TIMER_SAMPLE_PT, sample_pt)
    drv.write_csr(CSR_TIMER1_RELOAD_LO, t & 0xFF)
    drv.write_csr(CSR_TIMER1_RELOAD_HI, 0)

    # Configure Shifters
    drv.write_csr(CSR_TX_SHIFTER_CTRL, 0x01)     # Timer 0, LSB first
    drv.write_csr(CSR_TX_FRAME_LEN, 10)         # 1 start + 8 data + 1 stop
    drv.write_csr(CSR_RX_FRAME_LEN, 10)
    drv.write_csr(CSR_RX_SHIFTER_CTRL, 0x3A)     # Timer 1, LSB first, auto-arm, framing check, auto-push
    drv.write_csr(CSR_DESER_IN_PIN, 1)           # listen on uio[1] / Pin 26
    drv.write_csr(CSR_DMA_CTRL, 0x03)

    # Line coder: IrDA mode (11), active-low TX pulse (bit 2 = 1) -> 0x07
    drv.write_csr(CSR_CH0_OUT_SRC, 2)            # SBB-02 line coder
    drv.write_csr(CSR_CH0_OE_SRC, 4)             # fixed output
    drv.write_csr(CSR_LINE_MOD_CONFIG, 0x07)
    drv.write_csr(CSR_STUFFER_CONFIG, 0x00)

    # Load microcode
    ucode = build_irda_microcode()
    for pc, word in enumerate(ucode):
        drv.write_sram_word(pc, word)

    # Flush RX FIFO
    for _ in range(8):
        raw_frame(drv.h, [0x05])

    # Clear IRQ
    drv.write_csr(CSR_IRQ_STATUS, 0xFF)

    # Start core
    drv.write_csr(CSR_CORE_CTRL, 0x01)

    print(f"\n[4/4] Streaming {len(test_bytes)} UART Frames via IrDA 3/16 Pulses...")
    for b in test_bytes:
        # 8N1 UART word: start bit (0) + 8 data bits + stop bit (1)
        tx_word = (1 << 9) | (b << 1) | 0
        print(f"      TX Byte 0x{b:02X} -> UART frame 0x{tx_word:03X} (generating pulses for 0s)...")
        payload = [0x04, tx_word & 0xFF, (tx_word >> 8) & 0xFF, 0x00, 0x00]
        raw_frame(drv.h, payload)

    time.sleep(0.05 * len(test_bytes) + 0.05)

    # Read back from RX FIFO
    read_bytes = []
    for _ in range(len(test_bytes)):
        raw_frame(drv.h, [0x05])
        rep = raw_frame(drv.h, [0x00] * 5)
        if len(rep) >= 2:
            read_bytes.append(rep[1])

    print(f"\n      Received Bytes from RX FIFO: {' '.join(f'0x{b:02X}' for b in read_bytes)}")

    st = drv.read_csr(CSR_CORE_STATUS)
    print(f"      Post-test CSR_CORE_STATUS = 0x{st:02X} (framing_err={(st>>3)&1}, err={(st>>2)&1})")

    if (st & 0x0C) != 0:
        print("      [FAIL] Hardware flagged framing or execution error!")
        sys.exit(1)

    if read_bytes == test_bytes:
        print(f"      [PASS] IrDA SIR 3/16 pulse TX and UART pulse decode verified byte-for-byte!")
    else:
        print(f"      [FAIL] Data mismatch: expected {test_bytes}, got {read_bytes}")
        sys.exit(1)

    print("\n" + "=" * 72)
    print("  [SUCCESS] IrDA SIR Hardware Verification Completed Successfully!")
    print("=" * 72)


if __name__ == "__main__":
    main()
