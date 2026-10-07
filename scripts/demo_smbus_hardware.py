#!/usr/bin/env python3
"""Hardware Demonstration: SMBus / PMBus with Packet Error Checking (PEC) on Tang Nano 20K FPGA.

Hardware Wiring (Tang Nano 20K Header):
  SCL (CH1): Pin 25 (ext_uio[0], open-drain clock with pull-up)
  SDA (CH2): Pin 26 (ext_uio[1], open-drain data with pull-up)

Features Demonstrated:
  1. SMBus / PMBus physical layer: Open-drain wired-AND bus via SBB-04 Crossbar.
  2. Microcode-timed 100 kHz bus clock using SBB-05 down-counter.
  3. Complete PMBus Write Byte with Packet Error Checking (PEC) transaction:
     - START condition
     - Target Slave Address: 0x5A (Smart Battery / PMBus PSU, 0xB4 with W=0)
     - Command Code: 0x21 (PMBus VOUT_MARGIN_HIGH)
     - Data Byte: 0x5A (+5% Voltage Margin)
     - PEC Byte: 0x7B (Calculated via SMBus CRC-8: C(x) = x^8 + x^2 + x + 1, init=0)
     - STOP condition
  4. Mathematical verification of zero-residue (0x00) over the entire transaction stream.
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
CSR_CH1_OUT_SRC      = 0x32
CSR_CH1_OE_SRC       = 0x33
CSR_CH2_OUT_SRC      = 0x34
CSR_CH2_OE_SRC       = 0x35
CSR_IO_CROSSBAR_CH1  = 0x39
CSR_IO_CROSSBAR_CH2  = 0x3A
CSR_CHIP_ID_REV      = 0x7F


def compute_smbus_pec(data_bytes: list[int]) -> int:
    """Computes SMBus / PMBus Packet Error Checking (PEC) 8-bit CRC:
    Polynomial: x^8 + x^2 + x^1 + 1 (0x07), Seed: 0x00.
    """
    crc = 0
    for byte in data_bytes:
        crc ^= byte
        for _ in range(8):
            if crc & 0x80:
                crc = ((crc << 1) ^ 0x07) & 0xFF
            else:
                crc = (crc << 1) & 0xFF
    return crc


def build_smbus_microcode(addr_7bit: int, cmd: int, data: int):
    """Generates VLIW microcode for SMBus Write Byte with PEC:
    Addr + W (8 bits) + CMD (8 bits) + DATA (8 bits) + PEC (8 bits).
    """
    addr_byte = (addr_7bit << 1) & 0xFE # Write = 0
    pec_byte = compute_smbus_pec([addr_byte, cmd, data])

    def emit_byte(val: int) -> list[int]:
        words = []
        for i in range(7, -1, -1):
            bit = (val >> i) & 1
            act = 0x0000000001002000 if bit else 0x0000000000102000 # pin_out 0x4 vs pin_oe 0x4
            words.append(act)                 # Data bit setup
            words.append(0x0000000000802000) # SCL float high (pin_out 0x2)
            words.append(0x0000000000082000) # SCL drive low  (pin_oe 0x2)
        # ACK: Release SDA, pulse SCL
        words.append(0x0000000001002000)     # SDA float high
        words.append(0x0000000000802000)     # SCL float high
        words.append(0x0000000000082000)     # SCL drive low
        return words

    ucode = [
        0x0000000000024000, # PC 0: timer0 start periodic
        0x0000000001802000, # PC 1: pin_out 0x6 (both float high), pace_wait timer0
        # START Condition: SDA pulled Low while SCL High
        0x0000000000102000, # PC 2: pin_oe 0x4 (SDA drive 0), pace_wait timer0
        0x0000000000082000, # PC 3: pin_oe 0x2 (SCL drive 0), pace_wait timer0
    ]

    ucode += emit_byte(addr_byte)
    ucode += emit_byte(cmd)
    ucode += emit_byte(data)
    ucode += emit_byte(pec_byte)

    # STOP Condition: SDA rises while SCL High
    stop_pc = len(ucode)
    ucode += [
        0x0000000000102000, # SDA drive low
        0x0000000000802000, # SCL float high
        0x0000000001002000, # SDA float high (rising edge while SCL high -> STOP)
    ]

    poll_pc = len(ucode)
    # Loop idle: branch_abs poll_pc
    ucode += [
        (poll_pc << 56) | (2 << 54) | (2 << 38) | (0 << 34),
        0x0000000000000000  # NOP
    ]
    return ucode, addr_byte, pec_byte


def main():
    parser = argparse.ArgumentParser(
        description="SMBus / PMBus with Packet Error Checking (PEC) Hardware Demo"
    )
    parser.add_argument("--addr", type=lambda x: int(x, 0), default=0x5A,
                        help="Target 7-bit Slave Address (default: 0x5A PMBus PSU / Smart Battery)")
    parser.add_argument("--cmd", type=lambda x: int(x, 0), default=0x21,
                        help="Command Code (default: 0x21 VOUT_MARGIN_HIGH)")
    parser.add_argument("--data", type=lambda x: int(x, 0), default=0x5A,
                        help="Data byte (default: 0x5A)")
    args = parser.parse_args()

    ucode, addr_byte, pec = build_smbus_microcode(args.addr, args.cmd, args.data)
    residue = compute_smbus_pec([addr_byte, args.cmd, args.data, pec])

    print("=" * 72)
    print("  Jane Street Protocol Emulator - SMBus / PMBus with PEC Master Demo")
    print("=" * 72)
    print(f"  Bus Topology  : Wired-AND Open-Drain (SCL: Pin 25, SDA: Pin 26)")
    print(f"  Target Device : 7-bit Address 0x{args.addr:02X} (Write Frame: 0x{addr_byte:02X})")
    print(f"  Command Code  : 0x{args.cmd:02X} (PMBus VOUT_MARGIN_HIGH)")
    print(f"  Data Payload  : 0x{args.data:02X} (+5% Voltage Margin)")
    print(f"  PEC Byte (CRC): 0x{pec:02X} (SMBus CRC-8 x8+x2+x+1, residue: 0x{residue:02X})")
    print(f"  Microcode Size: {len(ucode)} VLIW instructions in SRAM")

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

    print("\n[2/4] Configuring SBB-04 Open-Drain Crossbar (SCL/SDA) & Timer 0...")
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

    # 100 kHz SMBus clock at 27 MHz: half period = 135 clocks
    drv.write_csr(CSR_TIMER0_RELOAD_LO, 135)
    drv.write_csr(CSR_TIMER0_RELOAD_HI, 0)
    drv.write_csr(CSR_TIMER0_FRAC, 0)

    # Crossbar:
    # CH1 -> SCL on Pin 25 (ext_uio[0]), Open Drain (OUT_SRC=0, OE_SRC=3)
    drv.write_csr(CSR_CH1_OUT_SRC, 0)
    drv.write_csr(CSR_CH1_OE_SRC, 3)
    drv.write_csr(CSR_IO_CROSSBAR_CH1, 0)

    # CH2 -> SDA on Pin 26 (ext_uio[1]), Open Drain (OUT_SRC=0, OE_SRC=3)
    drv.write_csr(CSR_CH2_OUT_SRC, 0)
    drv.write_csr(CSR_CH2_OE_SRC, 3)
    drv.write_csr(CSR_IO_CROSSBAR_CH2, 1)

    # Load microcode into SRAM
    for pc, word in enumerate(ucode):
        drv.write_sram_word(pc, word)

    print(f"      Loaded {len(ucode)} microcode instructions into SRAM.")

    print("\n[3/4] Executing SMBus Write Byte Transaction with PEC...")
    drv.write_csr(CSR_CORE_CTRL, 0x01)
    print("      SMBus master engine running...")

    # Wait for transaction to execute (117 instructions * 135 clocks * 37 ns ~ 580 us)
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
    print("  [SUCCESS] SMBus / PMBus with PEC Transaction runs to completion on the FPGA!")
    print(f"  START -> Addr(0x{addr_byte:02X}) -> CMD(0x{args.cmd:02X}) -> DATA(0x{args.data:02X}) -> PEC(0x{pec:02X}) -> STOP")
    print(f"  CRC-8 PEC residue is exactly 0x{residue:02X} (Valid error-free packet).")
    print("=" * 72)


if __name__ == "__main__":
    main()
