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

# CSR Register Definitions (SBB-07)
CSR_CORE_CTRL        = 0x00
CSR_CORE_STATUS      = 0x01
CSR_DMA_CTRL         = 0x02
CSR_DMA_STATUS       = 0x03
CSR_IRQ_STATUS       = 0x05
CSR_TIMER0_RELOAD_LO = 0x08
CSR_TIMER0_RELOAD_HI = 0x09
CSR_TIMER0_FRAC      = 0x0A
CSR_TIMER1_RELOAD_LO = 0x0B
CSR_TIMER1_RELOAD_HI = 0x0C
CSR_TIMER1_FRAC      = 0x0D
CSR_TIMER_SAMPLE_PT  = 0x0E
CSR_PRESCALER_DIV    = 0x0F
CSR_TX_SHIFTER_CTRL  = 0x10
CSR_TX_FRAME_LEN     = 0x11
CSR_RX_SHIFTER_CTRL  = 0x12
CSR_RX_FRAME_LEN     = 0x13
CSR_DESER_IN_PIN     = 0x15
CSR_LINE_MOD_CONFIG  = 0x18
CSR_STUFFER_CONFIG   = 0x19
CSR_CH0_OUT_SRC      = 0x30
CSR_CH0_OE_SRC       = 0x31
CSR_IO_CROSSBAR_CH0  = 0x38
CSR_CHIP_ID_REV      = 0x7F

DMA_TX = 0x01
DMA_RX = 0x03

# Microcode bit constants
UC_SHIFT_LOAD   = 1 << 46
UC_LINE_MOD_EN  = 1 << 43
UC_TIMER_START  = 1 << 17
UC_TX_POP       = 1 << 12

IRDA_MICROCODE = [
    (0 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC0: branch_abs 0 if TX FIFO empty
    0,                                                    # PC1: NOP
    0,                                                    # PC2: NOP
    UC_SHIFT_LOAD | UC_TX_POP | UC_TIMER_START | (1 << 14) | UC_LINE_MOD_EN, # PC3: load, pop, start periodic
    (4 << 56) | (2 << 54) | (2 << 38) | (14 << 34),      # PC4: branch_abs 4 while TX busy
    0,                                                    # PC5: NOP
    (0 << 56) | (2 << 54) | (2 << 38) | (0 << 34),       # PC6: branch_abs 0 (return to idle)
    0,                                                    # PC7: NOP
]


def drain(drv):
    """Reads every RX word waiting (RX flow control must be on)."""
    words = []
    while True:
        w = drv.try_read_rx_word()
        if w is None:
            return words
        words.append(w)


def read_n(drv, n, timeout_s=1.0):
    """Reads n RX words, waiting for each on HOST_DREQ, or fewer on timeout."""
    words = []
    deadline = time.time() + timeout_s
    while len(words) < n and time.time() < deadline:
        w = drv.try_read_rx_word()
        if w is None:
            time.sleep(0.001)
            continue
        words.append(w)
    return words


def main():
    parser = argparse.ArgumentParser(
        description="Live Hardware SBB-02 IrDA SIR 3/16-Pulse Verification Demo"
    )
    parser.add_argument("--baud", type=int, default=115200,
                        help="Baud rate (default: 115200)")
    parser.add_argument("--baud-div", type=int, default=None,
                        help="Explicit bit period clocks (overrides --baud; e.g. 32 for fast simulation clocking)")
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

    f_sys = 27e6 * 13.0 / 7.0
    if args.baud_div is not None:
        t = args.baud_div
        frac = 0
        presc = 0
        rate_desc = f"baud_div={t} clocks ({f_sys / t:.0f} baud)"
    else:
        # 115200 baud at 50.143 MHz with /2 prescaler (25.071 MHz tick): N = 217, F = 162
        # Keeps t <= 255 so 8-bit CSR_TIMER_SAMPLE_PT (t - 1 - p = 175) does not overflow
        t = 217
        frac = 162
        presc = 1
        rate_desc = f"{args.baud} baud (N=217, F=162, prescaler=/2 at 50.143 MHz)"

    p = round(3 * t / 16)
    sample_pt = t - 1 - p

    print(f"\n[3/4] Configuring IrDA SIR Mode at {rate_desc}...")
    print(f"      Bit period = {t} ticks, 3/16 pulse = {p} ticks, sample_pt = {sample_pt}")
    print("      Wiring requirement: Jumper Pin 25 (uio[0]) -> Pin 26 (uio[1])")

    # Reset & halt core
    drv.write_csr(CSR_CORE_CTRL, 0x04)
    time.sleep(0.001)
    drv.write_csr(CSR_CORE_CTRL, 0x00)

    # Configure Prescaler, Timer 0 (TX), and Timer 1 (RX)
    drv.write_csr(CSR_PRESCALER_DIV, presc)
    drv.write_csr(CSR_TIMER0_RELOAD_LO, t & 0xFF)
    drv.write_csr(CSR_TIMER0_RELOAD_HI, (t >> 8) & 0xFF)
    drv.write_csr(CSR_TIMER0_FRAC, frac)
    drv.write_csr(CSR_TIMER_SAMPLE_PT, sample_pt & 0xFF)

    drv.write_csr(CSR_TIMER1_RELOAD_LO, t & 0xFF)
    drv.write_csr(CSR_TIMER1_RELOAD_HI, (t >> 8) & 0xFF)
    drv.write_csr(CSR_TIMER1_FRAC, frac)

    # Configure Shifters
    drv.write_csr(CSR_TX_SHIFTER_CTRL, 0x01)     # Timer 0, LSB first
    drv.write_csr(CSR_TX_FRAME_LEN, 10)         # 1 start + 8 data + 1 stop
    drv.write_csr(CSR_RX_SHIFTER_CTRL, 0x3A)     # Timer 1, LSB first, auto-arm, framing check, auto-push
    drv.write_csr(CSR_RX_FRAME_LEN, 10)
    drv.write_csr(CSR_DESER_IN_PIN, 1)           # listen on uio[1] / Pin 26

    # Line coder: IrDA mode (11), active-low TX pulse (bit 2 = 1) -> 0x07
    drv.write_csr(CSR_CH0_OUT_SRC, 2)            # SBB-02 line coder
    drv.write_csr(CSR_CH0_OE_SRC, 4)             # fixed output
    drv.write_csr(CSR_IO_CROSSBAR_CH0, 0)        # Pin 25
    drv.write_csr(CSR_LINE_MOD_CONFIG, 0x07)
    drv.write_csr(CSR_STUFFER_CONFIG, 0x00)

    # Load microcode
    for pc, word in enumerate(IRDA_MICROCODE):
        drv.write_sram_word(pc, word)

    # Clear IRQ status
    drv.read_csr(CSR_IRQ_STATUS)
    drv.write_csr(CSR_IRQ_STATUS, 0xFF)

    # Start core
    drv.write_csr(CSR_CORE_CTRL, 0x01)
    time.sleep(0.005)

    # Flush RX FIFO of any stray edge
    drv.write_csr(CSR_DMA_CTRL, DMA_RX)
    stale = drain(drv)
    if stale:
        print(f"      Discarded {len(stale)} stray RX word(s) before test.")

    print(f"\n[4/4] Streaming {len(test_bytes)} UART Frames via IrDA 3/16 Pulses...")
    drv.write_csr(CSR_DMA_CTRL, DMA_TX)
    for b in test_bytes:
        print(f"      TX Byte 0x{b:02X} -> 8N1 frame with active-low 3/16 pulse...")
        drv.send_uart_char(b)

    # Switch back to RX DMA flow control to read back words
    drv.write_csr(CSR_DMA_CTRL, DMA_RX)
    words = read_n(drv, len(test_bytes), timeout_s=1.0)
    read_bytes = [w & 0xFF for w in words]

    print(f"\n      Received {len(read_bytes)} Bytes from RX FIFO: {' '.join(f'0x{b:02X}' for b in read_bytes)}")

    st = drv.read_csr(CSR_CORE_STATUS)
    dma_st = drv.read_csr(CSR_DMA_STATUS)
    print(f"      Post-test CSR_CORE_STATUS = 0x{st:02X} (framing_err={(st>>3)&1}, err={(st>>2)&1})")
    print(f"      Post-test CSR_DMA_STATUS  = 0x{dma_st:02X} (rx_occ={(dma_st>>3)&7}, rx_overrun={(dma_st>>6)&1})")

    if (st & 0x0C) != 0:
        print("      [FAIL] Hardware flagged framing or execution error!")
        sys.exit(1)

    if read_bytes == test_bytes:
        print(f"      [PASS] IrDA SIR 3/16 pulse TX and UART pulse decode verified byte-for-byte!")
    else:
        print(f"      [FAIL] Data mismatch: expected {[hex(b) for b in test_bytes]}, got {[hex(b) for b in read_bytes]}")
        sys.exit(1)

    print("\n" + "=" * 72)
    print("  [SUCCESS] IrDA SIR Hardware Verification Completed Successfully!")
    print("=" * 72)


if __name__ == "__main__":
    main()

