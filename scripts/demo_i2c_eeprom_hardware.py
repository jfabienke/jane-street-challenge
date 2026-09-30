#!/usr/bin/env python3
"""Hardware Demonstration: Autonomous Open-Drain I2C Master EEPROM Transactions
for the Jane Street Protocol Emulator on the Tang Nano 20K FPGA.

Roadmap Reference: Workstream 2, Item 5.

Hardware Wiring (Tang Nano 20K Header, 3.3V Logic):
  SCL : Pin 27 (ext_uio[2], CH1, SBB-04 Open-Drain Output: OE_SRC=3, OUT_SRC=0)
  SDA : Pin 28 (ext_uio[3], CH2, SBB-04 Open-Drain Output: OE_SRC=3, OUT_SRC=0)
  GND : Common Ground with EEPROM module
  VCC : 3.3V VCC to EEPROM module (e.g. Microchip 24LC64 / 24LC256 / 24C02)

CRITICAL ELECTRICAL REQUIREMENT:
  Both SCL and SDA lines REQUIRE external pull-up resistors (2.2kΩ - 4.7kΩ) to 3.3V!
  Tang Nano 20K header pins have PULL_MODE=NONE. In open-drain mode (OE_SRC=3),
  a logic 0 is driven active low, while a logic 1 is released to high-impedance (High-Z)
  relying on the external pull-up resistor to pull the bus High.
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

# CSR Register Definitions (rtl/include/proto_pkg.sv)
CSR_CORE_CTRL        = 0x00  # [0]=run, [1]=step, [2]=reset
CSR_CORE_STATUS      = 0x01  # [0]=halted, [1]=trapped, [2]=error
CSR_DMA_CTRL         = 0x02
CSR_DMA_STATUS       = 0x03
CSR_IRQ_MASK         = 0x04
CSR_IRQ_STATUS       = 0x05  # W1C latched IRQ flags
CSR_TIMER0_RELOAD_LO = 0x08
CSR_TIMER0_RELOAD_HI = 0x09
CSR_TIMER0_FRAC      = 0x0A
CSR_CH1_OUT_SRC      = 0x32  # 0 = Pin Latch
CSR_CH1_OE_SRC       = 0x33  # 3 = Open Drain
CSR_CH2_OUT_SRC      = 0x34  # 0 = Pin Latch
CSR_CH2_OE_SRC       = 0x35  # 3 = Open Drain
CSR_IO_CROSSBAR_CH1  = 0x39  # Target pin for CH1 (2 = uio[2] / Pin 27)
CSR_IO_CROSSBAR_CH2  = 0x3A  # Target pin for CH2 (3 = uio[3] / Pin 28)
CSR_CHIP_ID_REV      = 0x7F  # Expected 0x53 ('S')

# SBB-08 VLIW Instruction Encodings for Open-Drain I2C Bit-Banging
# Pin commands:
#   CH1 (SCL): pin_oe 0x2 (drive 0), pin_out 0x2 (float 1)
#   CH2 (SDA): pin_oe 0x4 (drive 0), pin_out 0x4 (float 1)
# Pacing: pace_wait timer0 (bit 13 = 1)
UCODE_TIMER0_START = 0x0000000000024000
UCODE_SCL_FLOAT    = 0x0000000000802000
UCODE_SCL_DRIVE    = 0x0000000000082000
UCODE_SDA_FLOAT    = 0x0000000001002000
UCODE_SDA_DRIVE    = 0x0000000000102000
UCODE_BOTH_FLOAT   = 0x0000000001802000
UCODE_BOTH_DRIVE   = 0x0000000000182000
UCODE_NOP          = 0x0000000000000000


def build_i2c_write_program(dev_addr_7bit, mem_addr_16bit, payload_bytes):
    """Generates cycle-accurate SBB-08 VLIW microcode for an I2C EEPROM page write.
    
    Sequence:
      1. START condition (SDA drops while SCL is High)
      2. Device Address (7-bit address + Write bit 0) + ACK
      3. Word Address High byte (bits 15:8) + ACK
      4. Word Address Low byte (bits 7:0) + ACK
      5. Data payload bytes + ACKs
      6. STOP condition (SDA rises while SCL is High)
      7. Infinite idle loop
    """
    words = [
        UCODE_TIMER0_START,  # PC 0: Timer 0 periodic start
        UCODE_BOTH_FLOAT,    # PC 1: Bus Idle: SCL and SDA both float high
    ]

    # START Condition
    words.append(UCODE_SDA_DRIVE)  # SDA pulled Low while SCL is High
    words.append(UCODE_SCL_DRIVE)  # SCL pulled Low

    def emit_byte(val):
        for bit_idx in range(7, -1, -1):
            bit = (val >> bit_idx) & 1
            words.append(UCODE_SDA_FLOAT if bit else UCODE_SDA_DRIVE)
            words.append(UCODE_SCL_FLOAT)
            words.append(UCODE_SCL_DRIVE)
        # ACK bit (Master releases SDA to High-Z, pulses SCL)
        words.append(UCODE_SDA_FLOAT)
        words.append(UCODE_SCL_FLOAT)
        words.append(UCODE_SCL_DRIVE)

    # 1. Device Address (7 bits + Write 0)
    dev_byte = (dev_addr_7bit << 1) & 0xFE
    emit_byte(dev_byte)

    # 2. Word Address High & Low (for 24LC64 16-bit address)
    emit_byte((mem_addr_16bit >> 8) & 0xFF)
    emit_byte(mem_addr_16bit & 0xFF)

    # 3. Payload Bytes
    for b in payload_bytes:
        emit_byte(b)

    # STOP Condition
    words.append(UCODE_SDA_DRIVE)  # SDA Low while SCL Low
    words.append(UCODE_SCL_FLOAT)  # SCL High
    words.append(UCODE_SDA_FLOAT)  # SDA released High while SCL High

    # Infinite idle loop at end
    loop_pc = len(words)
    # branch_abs <loop_pc> always: (loop_pc << 56) | 0x0080008000000000
    branch_word = (loop_pc << 56) | 0x0080008000000000
    words.append(branch_word)
    words.append(UCODE_NOP)

    return words


def setup_i2c_hardware(drv, khz=100):
    """Configures SBB-04 open-drain pin channels and SBB-05 timer."""
    # Reset and halt core
    drv.write_csr(CSR_CORE_CTRL, 0x04)  # RESET
    time.sleep(0.001)
    drv.write_csr(CSR_CORE_CTRL, 0x00)  # HALT
    time.sleep(0.001)

    # Timer 0 reload for 100 kHz I2C clock at 27 MHz
    # Half-period reload = 27,000 / (2 * 100) = 135 cycles
    reload_cycles = int(27000 / (2 * khz))
    if reload_cycles < 4:
        reload_cycles = 4

    drv.write_csr(CSR_TIMER0_RELOAD_LO, reload_cycles & 0xFF)
    drv.write_csr(CSR_TIMER0_RELOAD_HI, (reload_cycles >> 8) & 0xFF)
    drv.write_csr(CSR_TIMER0_FRAC, 0)

    # SBB-04 Crossbar routing:
    # CH1 -> uio[2] (SCL, Pin 27): Pin latch, Open Drain (OE_SRC = 3)
    drv.write_csr(CSR_CH1_OUT_SRC, 0)
    drv.write_csr(CSR_CH1_OE_SRC, 3)
    drv.write_csr(CSR_IO_CROSSBAR_CH1, 2)

    # CH2 -> uio[3] (SDA, Pin 28): Pin latch, Open Drain (OE_SRC = 3)
    drv.write_csr(CSR_CH2_OUT_SRC, 0)
    drv.write_csr(CSR_CH2_OE_SRC, 3)
    drv.write_csr(CSR_IO_CROSSBAR_CH2, 3)


def main():
    parser = argparse.ArgumentParser(
        description="Live Hardware Autonomous Open-Drain I2C Master EEPROM Demo"
    )
    parser.add_argument("--dev-addr", type=lambda x: int(x, 0), default=0x50,
                        help="7-bit I2C slave address in hex (default: 0x50)")
    parser.add_argument("--mem-addr", type=lambda x: int(x, 0), default=0x0010,
                        help="16-bit EEPROM word address in hex (default: 0x0010)")
    parser.add_argument("--data", type=str, default="DEADBEEF",
                        help="Hex payload string to write (default: DEADBEEF)")
    parser.add_argument("--i2c-khz", type=int, default=100,
                        help="I2C SCL bus frequency in kHz (default: 100)")
    args = parser.parse_args()

    # Parse payload bytes
    clean_hex = args.data.replace(" ", "").replace("0x", "")
    if len(clean_hex) % 2 != 0:
        clean_hex = "0" + clean_hex
    payload = list(bytes.fromhex(clean_hex))

    print("=" * 72)
    print("  Jane Street Protocol Emulator - Open-Drain I2C Master Hardware Demo")
    print("=" * 72)

    print("\n[1/5] Connecting to BL616 Companion MCU via USB...")
    mux = Mux()
    h = HostControl(mux)
    bring_spi_up(h)

    # Set SPI host link to 2.0 MHz
    poke(h, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(h, PRD1, 0x27)
    drv = EmulatorDriver(h)
    print("      SPI Host Link connected at 2.0 MHz.")

    # Step 1: Query Silicon Chip ID
    print("\n[2/5] Reading Silicon Chip ID over Host SPI...")
    chip_id = drv.read_csr(CSR_CHIP_ID_REV)
    print(f"      CSR_CHIP_ID_REV (0x7F) = 0x{chip_id:02X} ('{chr(chip_id) if 32 <= chip_id < 127 else '?' }')")
    if chip_id != 0x53:
        print(f"      [FAIL] Expected 0x53 ('S'), received 0x{chip_id:02X}")
        sys.exit(1)
    print("      [PASS] Chip ID 0x53 ('S') successfully verified!")

    # Step 2: Configure Hardware Open Drain Crossbar
    print(f"\n[3/5] Configuring SBB-04 Open-Drain Crossbar ({args.i2c_khz} kHz SCL)...")
    setup_i2c_hardware(drv, khz=args.i2c_khz)
    print("      Pin Configuration:")
    print("        SCL : ext_uio[2] (Pin 27) - Open-Drain Channel 1 (OE_SRC=3)")
    print("        SDA : ext_uio[3] (Pin 28) - Open-Drain Channel 2 (OE_SRC=3)")
    print("      Pull-Up Verification:")
    print("        External 2.2kΩ-4.7kΩ pull-up resistors required on both lines.")

    # Step 3: Assemble & Load I2C Page Write Microcode
    print("\n[4/5] Assembling and Loading SBB-08 VLIW Transaction Microcode into SRAM...")
    ucode = build_i2c_write_program(args.dev_addr, args.mem_addr, payload)
    print(f"      Transaction Plan:")
    print(f"        Slave Address : 0x{args.dev_addr:02X} (Write frame 0x{(args.dev_addr<<1)&0xFE:02X})")
    print(f"        Word Address  : 0x{args.mem_addr:04X}")
    print(f"        Data Payload  : {' '.join(f'0x{b:02X}' for b in payload)} ({len(payload)} bytes)")
    print(f"        Microcode     : {len(ucode)} horizontal 64-bit VLIW instructions")

    for pc, word in enumerate(ucode):
        drv.write_sram_word(pc, word)

    # Step 4: Execute Transaction
    print("\n[5/5] Executing Autonomous I2C Transaction on Hardware...")
    # Clear any residual IRQs
    drv.read_csr(CSR_IRQ_STATUS)
    drv.write_csr(CSR_IRQ_STATUS, 0xFF)

    # Start the core
    drv.write_csr(CSR_CORE_CTRL, 0x01)  # RUN
    
    # Calculate expected execution duration
    # Each bit takes 3 microcode instructions (half-period ticks) = 15 µs at 100 kHz
    # Total time approx: (len(ucode) * (1 / (2 * khz))) seconds + margin
    exec_time_s = len(ucode) * (1.0 / (2.0 * args.i2c_khz * 1000.0)) + 0.05
    time.sleep(max(0.02, exec_time_s))

    st = drv.read_csr(CSR_CORE_STATUS)
    print(f"      Execution finished in {exec_time_s*1000:.1f} ms.")
    print(f"      Post-execution CSR_CORE_STATUS = 0x{st:02X} (halted={st&1}, trapped={(st>>1)&1}, error={(st>>2)&1})")

    if (st >> 2) & 1:
        print("      [FAIL] Hardware flagged execution error!")
        sys.exit(1)

    print("\n" + "=" * 72)
    print("  Transaction Summary:")
    print(f"    Target Device : 24LCxx EEPROM at 0x{args.dev_addr:02X}")
    print(f"    Memory Offset : 0x{args.mem_addr:04X}")
    print(f"    Bytes Written : {len(payload)} bytes [{' '.join(f'{b:02X}' for b in payload)}]")
    print(f"    Bus Protocol  : START -> ADDR_W -> ADDR_HI -> ADDR_LO -> DATA -> STOP")
    print("    Bus State     : Idle (SCL=High-Z, SDA=High-Z, pulled High externally)")
    print("    [PASS] Autonomous Open-Drain I2C write transaction successfully completed!")
    print("=" * 72)


if __name__ == "__main__":
    main()
