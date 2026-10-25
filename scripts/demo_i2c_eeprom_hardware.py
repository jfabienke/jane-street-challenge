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
CSR_COND_PIN_SEL     = 0x07  # [2:0]=physical pin for COND_PIN_HIGH/LOW (3 = uio[3] / SDA)
CSR_TRAP_VECTOR      = 0x06
CSR_RX_SHIFTER_CTRL  = 0x12  # [1:0]=clk_sel, [2]=dir (1=MSB)
CSR_DESER_IN_PIN     = 0x15  # Deserializer input pin (3 = uio[3] / SDA)
CSR_RX_FRAME_LEN     = 0x13
CSR_CHIP_ID_REV      = 0x7F  # Expected 0x53 ('S')

MAX_I2C_WRITE_PAYLOAD = 6  # Unrolled page write limit to stay within 256-word SRAM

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

# ACK check: during SCL High, if SDA is High (NACK: COND_PIN_HIGH=1), trap to CSR_TRAP_VECTOR
# NEXT_TRAP_VEC = 4 (bits 40:38), COND_PIN_HIGH = 1 (bits 37:34)
UCODE_SCL_FLOAT_CHECK_ACK = UCODE_SCL_FLOAT | (4 << 38) | (1 << 34)

# RX sample: during SCL High, shift_en with shift_dir=1 (MSB first) samples SDA into deserializer
# SHIFT_DIR=1 (bit 53), SHIFT_EN=1 (bit 52)
UCODE_SCL_FLOAT_RX_SAMPLE = UCODE_SCL_FLOAT | (1 << 53) | (1 << 52)

# Push RX holding reg into RX FIFO: RX_FIFO_PUSH = 1 (bit 11)
UCODE_RX_FIFO_PUSH = 1 << 11


def build_i2c_write_program(dev_addr_7bit, mem_addr_16bit, payload_bytes):
    """Generates cycle-accurate SBB-08 VLIW microcode for an I2C EEPROM page write with ACK checks.
    
    Sequence:
      1. START condition (SDA drops while SCL is High)
      2. Device Address (7-bit address + Write bit 0) + ACK check
      3. Word Address High byte (bits 15:8) + ACK check
      4. Word Address Low byte (bits 7:0) + ACK check
      5. Data payload bytes + ACK checks
      6. STOP condition (SDA rises while SCL is High)
      7. Infinite idle loop
    """
    if len(payload_bytes) > MAX_I2C_WRITE_PAYLOAD:
        raise ValueError(
            f"Payload length ({len(payload_bytes)} bytes) exceeds the microcode SRAM budget "
            f"of {MAX_I2C_WRITE_PAYLOAD} bytes. Each unrolled byte requires 27 instructions."
        )

    words = [
        UCODE_TIMER0_START,  # PC 0: Timer 0 periodic start
        UCODE_BOTH_FLOAT,    # PC 1: Bus Idle: SCL and SDA both float high
    ]

    # START Condition
    words.append(UCODE_SDA_DRIVE)  # SDA pulled Low while SCL is High
    words.append(UCODE_SCL_DRIVE)  # SCL pulled Low

    def emit_byte(val, check_ack=True):
        for bit_idx in range(7, -1, -1):
            bit = (val >> bit_idx) & 1
            words.append(UCODE_SDA_FLOAT if bit else UCODE_SDA_DRIVE)
            words.append(UCODE_SCL_FLOAT)
            words.append(UCODE_SCL_DRIVE)
        # ACK bit: Master releases SDA to High-Z, pulses SCL and samples ACK
        words.append(UCODE_SDA_FLOAT)
        words.append(UCODE_SCL_FLOAT_CHECK_ACK if check_ack else UCODE_SCL_FLOAT)
        words.append(UCODE_SCL_DRIVE)

    # 1. Device Address (7 bits + Write 0)
    dev_byte = (dev_addr_7bit << 1) & 0xFE
    emit_byte(dev_byte, check_ack=True)

    # 2. Word Address High & Low (for 24LC64 16-bit address)
    emit_byte((mem_addr_16bit >> 8) & 0xFF, check_ack=True)
    emit_byte(mem_addr_16bit & 0xFF, check_ack=True)

    # 3. Payload Bytes
    for b in payload_bytes:
        emit_byte(b, check_ack=True)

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


def build_i2c_read_program(dev_addr_7bit, mem_addr_16bit, num_bytes):
    """Generates cycle-accurate SBB-08 VLIW microcode for an I2C EEPROM random read of num_bytes.
    
    Sequence:
      1. START condition (SDA drops while SCL is High)
      2. Device Address (7-bit address + Write bit 0) + ACK check
      3. Word Address High byte (bits 15:8) + ACK check
      4. Word Address Low byte (bits 7:0) + ACK check
      5. REPEATED START condition (SDA rises, SCL rises, SDA drops)
      6. Device Address (7-bit address + Read bit 1) + ACK check
      7. Read num_bytes data bytes from Slave:
         - For each byte: float SCL 8 times with shift_en to sample SDA into deserializer
         - Push byte to RX FIFO (UCODE_RX_FIFO_PUSH)
         - Master ACK (SDA Low) for bytes 0..num_bytes-2
         - Master NACK (SDA High) for the final byte
      8. STOP condition
      9. Infinite idle loop
    """
    if num_bytes < 1 or num_bytes > 5:
        raise ValueError(f"Read length ({num_bytes} bytes) must be between 1 and 5 bytes for 256-word SRAM.")

    words = [
        UCODE_TIMER0_START,  # PC 0: Timer 0 periodic start
        UCODE_BOTH_FLOAT,    # PC 1: Bus Idle: SCL and SDA both float high
    ]

    def emit_byte(val, check_ack=True):
        for bit_idx in range(7, -1, -1):
            bit = (val >> bit_idx) & 1
            words.append(UCODE_SDA_FLOAT if bit else UCODE_SDA_DRIVE)
            words.append(UCODE_SCL_FLOAT)
            words.append(UCODE_SCL_DRIVE)
        words.append(UCODE_SDA_FLOAT)
        words.append(UCODE_SCL_FLOAT_CHECK_ACK if check_ack else UCODE_SCL_FLOAT)
        words.append(UCODE_SCL_DRIVE)

    # 1. START condition
    words.append(UCODE_SDA_DRIVE)
    words.append(UCODE_SCL_DRIVE)

    # 2. Device Address + Write (0)
    dev_byte_w = (dev_addr_7bit << 1) & 0xFE
    emit_byte(dev_byte_w, check_ack=True)

    # 3. Word Address High & Low
    emit_byte((mem_addr_16bit >> 8) & 0xFF, check_ack=True)
    emit_byte(mem_addr_16bit & 0xFF, check_ack=True)

    # 4. REPEATED START Condition
    words.append(UCODE_SDA_FLOAT)  # SDA High while SCL Low
    words.append(UCODE_SCL_FLOAT)  # SCL High
    words.append(UCODE_SDA_DRIVE)  # SDA drops while SCL High -> REPEATED START
    words.append(UCODE_SCL_DRIVE)  # SCL drops

    # 5. Device Address + Read (1)
    dev_byte_r = ((dev_addr_7bit << 1) & 0xFE) | 0x01
    emit_byte(dev_byte_r, check_ack=True)

    # 6. Read num_bytes from Slave
    for b_idx in range(num_bytes):
        words.append(UCODE_SDA_FLOAT)  # Master releases SDA
        for _ in range(8):
            words.append(UCODE_SCL_FLOAT_RX_SAMPLE)  # SCL High + sample SDA into shift reg
            words.append(UCODE_SCL_DRIVE)
        # Push 8-bit byte into RX FIFO
        words.append(UCODE_RX_FIFO_PUSH)
        # Master ACK/NACK
        is_last = (b_idx == num_bytes - 1)
        words.append(UCODE_SDA_FLOAT if is_last else UCODE_SDA_DRIVE)
        words.append(UCODE_SCL_FLOAT)
        words.append(UCODE_SCL_DRIVE)

    # 7. STOP Condition
    words.append(UCODE_SDA_DRIVE)
    words.append(UCODE_SCL_FLOAT)
    words.append(UCODE_SDA_FLOAT)

    # 8. Infinite idle loop
    loop_pc = len(words)
    words.append((loop_pc << 56) | 0x0080008000000000)
    words.append(UCODE_NOP)

    return words


def setup_i2c_hardware(drv, khz=100):
    """Configures SBB-04 open-drain pin channels, ACK condition routing, and SBB-05 timer."""
    # Reset and halt core
    drv.write_csr(CSR_CORE_CTRL, 0x04)  # RESET
    time.sleep(0.001)
    drv.write_csr(CSR_CORE_CTRL, 0x00)  # HALT
    time.sleep(0.001)

    # Timer 0 reload for 100 kHz I2C clock at 50.143 MHz
    # Half-period reload = 50,143 / (2 * 100) = 251 cycles
    reload_cycles = int(round((27000.0 * 13.0 / 7.0) / (2 * khz)))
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

    # Route SDA (uio[3]) to condition evaluator for COND_PIN_HIGH/LOW ACK checking
    drv.write_csr(CSR_COND_PIN_SEL, 3)
    drv.write_csr(CSR_TRAP_VECTOR, 0xFE)

    # Set up RX deserializer for byte capture on uio[3] (SDA)
    drv.write_csr(CSR_DESER_IN_PIN, 3)
    drv.write_csr(CSR_RX_SHIFTER_CTRL, 0x04)  # ucode clocked, MSB first
    drv.write_csr(CSR_RX_FRAME_LEN, 8)
    drv.write_csr(CSR_DMA_CTRL, 0x03)        # Enable DMA/FIFO

    # Trap handler loop at PC 0xFE
    drv.write_sram_word(0xFE, (0xFE << 56) | 0x0080008000000000)
    drv.write_sram_word(0xFF, UCODE_NOP)


def main():
    parser = argparse.ArgumentParser(
        description="Live Hardware Autonomous Open-Drain I2C Master EEPROM Demo"
    )
    parser.add_argument("--dev-addr", type=lambda x: int(x, 0), default=0x50,
                        help="7-bit I2C slave address in hex (default: 0x50)")
    parser.add_argument("--mem-addr", type=lambda x: int(x, 0), default=0x0010,
                        help="16-bit EEPROM word address in hex (default: 0x0010)")
    parser.add_argument("--data", type=str, default="DEADBEEF",
                        help="Hex payload string to write (default: DEADBEEF; max 6 bytes)")
    parser.add_argument("--i2c-khz", type=int, default=100,
                        help="I2C SCL bus frequency in kHz (default: 100)")
    parser.add_argument("--read-back", action="store_true",
                        help="Perform random read after write and verify payload fidelity")
    args = parser.parse_args()

    # Parse payload bytes
    clean_hex = args.data.replace(" ", "").replace("0x", "")
    if len(clean_hex) % 2 != 0:
        clean_hex = "0" + clean_hex
    payload = list(bytes.fromhex(clean_hex))

    if len(payload) > MAX_I2C_WRITE_PAYLOAD:
        print(f"Error: payload length ({len(payload)} bytes) exceeds the microcode SRAM budget "
              f"of {MAX_I2C_WRITE_PAYLOAD} bytes. Please provide at most {MAX_I2C_WRITE_PAYLOAD} bytes.")
        sys.exit(1)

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
    exec_time_s = len(ucode) * (1.0 / (2.0 * args.i2c_khz * 1000.0)) + 0.05
    time.sleep(max(0.02, exec_time_s))

    st = drv.read_csr(CSR_CORE_STATUS)
    print(f"      Execution finished in {exec_time_s*1000:.1f} ms.")
    print(f"      Post-execution CSR_CORE_STATUS = 0x{st:02X} (halted={st&1}, trapped={(st>>1)&1}, error={(st>>2)&1})")

    if (st >> 1) & 1:
        print("      [FAIL] I2C NACK detected: slave device did not acknowledge address or data!")
        sys.exit(1)

    if (st >> 2) & 1:
        print("      [FAIL] Hardware flagged execution error!")
        sys.exit(1)

    print("\n" + "=" * 72)
    print("  Transaction Summary:")
    print(f"    Target Device : 24LCxx EEPROM at 0x{args.dev_addr:02X}")
    print(f"    Memory Offset : 0x{args.mem_addr:04X}")
    print(f"    Bytes Written : {len(payload)} bytes [{' '.join(f'{b:02X}' for b in payload)}]")
    print(f"    Bus Protocol  : START -> ADDR_W (ACK) -> ADDR_HI (ACK) -> ADDR_LO (ACK) -> DATA (ACK) -> STOP")
    print("    Bus State     : Idle (SCL=High-Z, SDA=High-Z, pulled High externally)")
    print("    [PASS] Autonomous Open-Drain I2C write transaction successfully completed!")

    if args.read_back:
        print("\n" + "-" * 72)
        print("  Executing Readback Verification...")
        print("-" * 72)
        # Wait 10ms for internal EEPROM page write cycle (t_WR <= 5 ms)
        time.sleep(0.010)

        # Halt and reset core
        drv.write_csr(CSR_CORE_CTRL, 0x04)
        time.sleep(0.001)
        drv.write_csr(CSR_CORE_CTRL, 0x00)

        read_ucode = build_i2c_read_program(args.dev_addr, args.mem_addr, len(payload))
        print(f"  Loading Readback Microcode ({len(read_ucode)} instructions)...")
        for pc, word in enumerate(read_ucode):
            drv.write_sram_word(pc, word)

        # Flush RX FIFO
        for _ in range(8):
            raw_frame(drv.h, [0x05])

        # Run read transaction
        drv.write_csr(CSR_CORE_CTRL, 0x01)
        read_time_s = len(read_ucode) * (1.0 / (2.0 * args.i2c_khz * 1000.0)) + 0.05
        time.sleep(max(0.02, read_time_s))

        st_r = drv.read_csr(CSR_CORE_STATUS)
        if (st_r >> 1) & 1:
            print("  [FAIL] Readback NACK detected: slave did not acknowledge read address!")
            sys.exit(1)

        read_bytes = []
        for _ in range(len(payload)):
            raw_frame(drv.h, [0x05])
            rep = raw_frame(drv.h, [0x00] * 5)
            if len(rep) >= 5:
                read_bytes.append(rep[1])

        print(f"  Bytes Readback: {' '.join(f'0x{b:02X}' for b in read_bytes)}")
        if read_bytes == payload:
            print("  [PASS] Readback payload matches written data byte-for-byte!")
        else:
            print(f"  [FAIL] Readback mismatch: expected {payload}, got {read_bytes}")
            sys.exit(1)

    print("=" * 72)


if __name__ == "__main__":
    main()
