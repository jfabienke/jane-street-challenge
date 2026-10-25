#!/usr/bin/env python3
"""Hardware Demonstration: Physical SPI Flash Read (4-Wire) & Full-Duplex Engine
for the Jane Street Protocol Emulator on the Tang Nano 20K FPGA.

Roadmap Reference: Workstream 2, Item 5.

Hardware Wiring (Tang Nano 20K Header, 3.3V Logic):
  MOSI : Pin 25 (ext_uio[0], CH0, driven by SBB-01 TX serializer)
  SCK  : Pin 29 (ext_uio[4], CH1, SBB-04 SPI clock output, CPOL=0 CPHA=0)
  MISO : Pin 30 (ext_uio[5], SBB-01 RX deserializer input)
  CS#  : Pin 31 (ext_uio[6], CH2, SBB-04 pin latch active-low chip select)
  GND  : Common Ground with SPI Flash module
  3V3  : 3.3V VCC to SPI Flash module

Self-Test / Loopback Mode (--loopback):
  Jumper Pin 25 (MOSI) -> Pin 30 (MISO)
  In this mode, wire transmission is echoed straight back into the RX FIFO,
  verifying the SBB-04 crossbar, SBB-01 serializers, SBB-06 FIFOs, and microcode
  without requiring external flash silicon.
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
CSR_DMA_CTRL         = 0x02  # [0]=dma_en, [1]=dir (0=TX, 1=RX)
CSR_DMA_STATUS       = 0x03  # [2:0]=tx_occ, [5:3]=rx_occ, [6]=rx_overrun, [7]=tx_underrun
CSR_IRQ_MASK         = 0x04
CSR_IRQ_STATUS       = 0x05  # W1C latched IRQ flags
CSR_TIMER0_RELOAD_LO = 0x08
CSR_TIMER0_RELOAD_HI = 0x09
CSR_TIMER0_FRAC      = 0x0A
CSR_TIMER_SAMPLE_PT  = 0x0E
CSR_TX_SHIFTER_CTRL  = 0x10  # [1:0]=clk_sel, [2]=dir (1=MSB), [4]=load_src
CSR_TX_FRAME_LEN     = 0x11  # Frame length (8 bits)
CSR_RX_SHIFTER_CTRL  = 0x12  # [1:0]=clk_sel, [2]=dir, [3]=auto_arm, [4]=auto_push
CSR_RX_FRAME_LEN     = 0x13
CSR_SHIFT_CLK_PIN    = 0x14  # [2:0]=pin (4=uio[4]), [3]=edge (0=rising)
CSR_DESER_IN_PIN     = 0x15  # [2:0]=pin (5=uio[5])
CSR_LINE_MOD_CONFIG  = 0x18  # [1:0]=mod, [2]=pol, [3]=lock_edge
CSR_STUFFER_CONFIG   = 0x19  # [3:0]=threshold, [4]=en
CSR_CH1_OUT_SRC      = 0x32  # 5 = SPI Clock
CSR_CH1_OE_SRC       = 0x33  # 4 = Output Always Enabled
CSR_CH2_OUT_SRC      = 0x34  # 0 = Pin Latch
CSR_CH2_OE_SRC       = 0x35  # 0 = Output Enabled via Latch
CSR_IO_CROSSBAR_CH1  = 0x39  # Target pin for CH1 (4 = uio[4] / Pin 29)
CSR_IO_CROSSBAR_CH2  = 0x3A  # Target pin for CH2 (6 = uio[6] / Pin 31)
CSR_IO_SPI_MODE      = 0x3F  # [0]=CPHA, [1]=CPOL (0 = Mode 0)
CSR_CHIP_ID_REV      = 0x7F  # Expected 0x53 ('S')

# Known SPI NOR Flash Manufacturers (JEDEC JEP106)
FLASH_MFG_TABLE = {
    0x85: "PUYA Semiconductor (P25Qxx)",
    0xEF: "Winbond Electronics (W25Qxx)",
    0xC2: "Macronix (MX25Lxx)",
    0xC8: "GigaDevice (GD25Qxx)",
    0x1F: "Adesto / Atmel",
    0x20: "Micron / Numonyx",
    0x01: "Spansion / Cypress / Infineon",
    0x9D: "ISSI (Integrated Silicon Solution)",
}

# Compiled Microcode: compiler/proto-asm/examples/spi_flash.pasm (13 words)
SPI_FLASH_MICROCODE = [
    0x0080009800000000,  # PC  0: branch_abs 0 if tx_fifo_empty
    0x0000000000000000,  # PC  1: nop
    0x0000000000100000,  # PC  2: pin_oe 0x4 (Assert CS# Low)
    0x0000400000025000,  # PC  3: shift_load, timer0 start periodic, tx_pop
    0x048000B800000000,  # PC  4: branch_abs 4 if tx_frame_busy
    0x0000000000000000,  # PC  5: nop
    0x0A80009800000000,  # PC  6: branch_abs 10 if tx_fifo_empty
    0x0000000000000000,  # PC  7: nop
    0x0380008000000000,  # PC  8: branch_abs 3 (continue burst)
    0x0000000000000000,  # PC  9: nop
    0x0000000001000000,  # PC 10: pin_out 0x4 (Deassert CS# High)
    0x0080008000000000,  # PC 11: branch_abs 0 (return to idle)
    0x0000000000000000,  # PC 12: nop
]


class SpiFlashDriver(EmulatorDriver):
    """Driver subclass providing full-duplex SPI streaming and hardware pacing."""

    def get_dma_status(self):
        st = self.read_csr(CSR_DMA_STATUS)
        return {
            "raw": st,
            "tx_occ": st & 0x07,
            "rx_occ": (st >> 3) & 0x07,
            "rx_overrun": bool(st & 0x40),
            "tx_underrun": bool(st & 0x80),
        }

    def write_tx_byte(self, byte_val):
        """Pushes a single byte to the TX FIFO via shim command 0x04 (MSB-first: bits [31:24])."""
        self.wait_ready()
        payload = [0x04, 0x00, 0x00, 0x00, byte_val & 0xFF]
        raw_frame(self.h, payload)

    def read_rx_byte(self, timeout_s=1.0):
        """Reads and pops a single byte from the RX FIFO via shim command 0x05."""
        deadline = time.time() + timeout_s
        while time.time() < deadline:
            st = self.get_dma_status()
            if st["rx_occ"] > 0:
                self.wait_ready()
                raw_frame(self.h, [0x05])
                for _ in range(100):
                    rep = raw_frame(self.h, [0x00] * 5)
                    if len(rep) >= 5 and (rep[0] & 0x80) == 0:
                        return rep[1]  # LSB of 32-bit word
            time.sleep(0.0005)
        raise TimeoutError("Timeout waiting for RX FIFO byte")

    def transfer(self, tx_bytes, timeout_s=3.0):
        """Executes a full-duplex SPI burst transfer while maintaining FIFO depth-4 limits.
        
        Asserts CS#, clocks all bytes through TX and RX shifters in lockstep,
        and releases CS# once the TX FIFO empties.
        """
        rx_bytes = []
        tx_idx = 0
        total = len(tx_bytes)
        deadline = time.time() + timeout_s

        # Feed initial words (up to FIFO depth 4)
        while tx_idx < total and tx_idx < 3:
            self.write_tx_byte(tx_bytes[tx_idx])
            tx_idx += 1

        # Stream remaining bytes in lockstep: drain 1 RX word, then push 1 TX word
        while (tx_idx < total or len(rx_bytes) < total) and time.time() < deadline:
            st = self.get_dma_status()
            if st["rx_occ"] > 0:
                b = self.read_rx_byte()
                rx_bytes.append(b)

            if tx_idx < total and st["tx_occ"] < 3:
                self.write_tx_byte(tx_bytes[tx_idx])
                tx_idx += 1

            if st["rx_occ"] == 0 and tx_idx >= total:
                time.sleep(0.0005)

        if len(rx_bytes) < total:
            raise TimeoutError(f"SPI transfer timed out: received {len(rx_bytes)}/{total} bytes")

        # Allow microcode to deassert CS# after FIFO empty
        time.sleep(0.002)
        return rx_bytes


def format_hex_dump(data, base_addr=0):
    lines = []
    for i in range(0, len(data), 16):
        chunk = data[i:i+16]
        hex_str = " ".join(f"{b:02X}" for b in chunk)
        ascii_str = "".join(chr(b) if 32 <= b < 127 else "." for b in chunk)
        lines.append(f"  {base_addr + i:06X}:  {hex_str:<48}  |{ascii_str}|")
    return "\n".join(lines)


def setup_spi_hardware(drv, spi_khz=500):
    """Initializes SBB-04 crossbar, SBB-01 shifters, and SBB-05 timer for SPI Mode 0."""
    # Reset and halt core
    drv.write_csr(CSR_CORE_CTRL, 0x04)  # RESET
    time.sleep(0.001)
    drv.write_csr(CSR_CORE_CTRL, 0x00)  # HALT
    time.sleep(0.001)

    # 1. Timer 0 Reload calculation for SPI clock (50.143 MHz core clock)
    # Timer 0 period = 2 * reload clocks (high phase + low phase)
    # reload = 50,143 / (2 * spi_khz)
    reload_cycles = int(round((27000.0 * 13.0 / 7.0) / (2 * spi_khz)))
    if reload_cycles < 2:
        reload_cycles = 2
    sample_pt = reload_cycles // 2

    drv.write_csr(CSR_TIMER0_RELOAD_LO, reload_cycles & 0xFF)
    drv.write_csr(CSR_TIMER0_RELOAD_HI, (reload_cycles >> 8) & 0xFF)
    drv.write_csr(CSR_TIMER0_FRAC, 0)
    drv.write_csr(CSR_TIMER_SAMPLE_PT, sample_pt)

    # 2. SBB-04 Crossbar routing
    # CH0 -> uio[0] (MOSI, Pin 25) default TX serializer
    # CH1 -> uio[4] (SCK,  Pin 29) SPI Clock output
    drv.write_csr(CSR_CH1_OUT_SRC, 5)        # 5 = SPI Clock
    drv.write_csr(CSR_CH1_OE_SRC, 4)         # 4 = Always Enabled Output
    drv.write_csr(CSR_IO_CROSSBAR_CH1, 4)    # Pin uio[4] (Pin 29)

    # CH2 -> uio[6] (CS#, Pin 31) Pin Latch (controlled by microcode pin_oe/pin_out)
    drv.write_csr(CSR_CH2_OUT_SRC, 0)        # 0 = Pin Latch
    drv.write_csr(CSR_CH2_OE_SRC, 0)         # 0 = Output Enabled via Latch
    drv.write_csr(CSR_IO_CROSSBAR_CH2, 6)    # Pin uio[6] (Pin 31)
    drv.write_csr(CSR_IO_SPI_MODE, 0)        # Mode 0 (CPOL=0, CPHA=0)

    # 3. SBB-01 Serializer / Deserializer configuration
    drv.write_csr(CSR_LINE_MOD_CONFIG, 0x00) # NRZ line mode (disable Manchester/IrDA)
    drv.write_csr(CSR_STUFFER_CONFIG, 0x00)  # Disable bit stuffer/destuffer
    drv.write_csr(CSR_TX_SHIFTER_CTRL, 0x05) # Timer 0 clock, MSB first
    drv.write_csr(CSR_TX_FRAME_LEN, 8)       # 8 bits per frame
    drv.write_csr(CSR_RX_FRAME_LEN, 8)       # 8 bits per frame
    drv.write_csr(CSR_DESER_IN_PIN, 5)       # MISO on uio[5] (Pin 30)
    drv.write_csr(CSR_SHIFT_CLK_PIN, 0x04)   # SCK feedback on uio[4] (Pin 29), sample on rising edge
    drv.write_csr(CSR_RX_SHIFTER_CTRL, 0x17) # Ext clock, MSB first, auto-push to RX FIFO

    # 4. DMA Flow Control (RX direction)
    drv.write_csr(CSR_DMA_CTRL, 0x03)
    for _ in range(8):
        st = drv.get_dma_status()
        if st["rx_occ"] == 0:
            break
        try:
            drv.read_rx_byte(timeout_s=0.05)
        except TimeoutError:
            break

    # 5. Load Microcode
    for pc, word in enumerate(SPI_FLASH_MICROCODE):
        drv.write_sram_word(pc, word)

    # 6. Clear IRQ flags and start core
    drv.read_csr(CSR_IRQ_STATUS)
    drv.write_csr(CSR_IRQ_STATUS, 0xFF)
    drv.write_csr(CSR_CORE_CTRL, 0x01)       # RUN
    time.sleep(0.005)


def main():
    parser = argparse.ArgumentParser(
        description="Live Hardware SPI Flash Read (4-Wire) & Full-Duplex Demo"
    )
    parser.add_argument("--read-addr", type=lambda x: int(x, 0), default=0x000000,
                        help="24-bit Flash read address in hex (default: 0x000000)")
    parser.add_argument("--read-len", type=int, default=32,
                        help="Number of bytes to read from Flash (default: 32)")
    parser.add_argument("--spi-khz", type=int, default=500,
                        help="SPI clock frequency in kHz (default: 500)")
    parser.add_argument("--loopback", action="store_true",
                        help="Run in MOSI->MISO loopback verification mode (Pin 25 jumpered to Pin 30)")
    args = parser.parse_args()

    print("=" * 72)
    print("  Jane Street Protocol Emulator - 4-Wire SPI Flash Hardware Demo")
    print("=" * 72)

    print("\n[1/5] Connecting to BL616 Companion MCU via USB...")
    mux = Mux()
    h = HostControl(mux)
    bring_spi_up(h)

    # Set SPI host link to 2.0 MHz
    poke(h, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(h, PRD1, 0x27)
    drv = SpiFlashDriver(h)
    print("      SPI Host Link connected at 2.0 MHz.")

    # Step 1: Query Silicon Chip ID
    print("\n[2/5] Reading Silicon Chip ID over Host SPI...")
    chip_id = drv.read_csr(CSR_CHIP_ID_REV)
    print(f"      CSR_CHIP_ID_REV (0x7F) = 0x{chip_id:02X} ('{chr(chip_id) if 32 <= chip_id < 127 else '?' }')")
    if chip_id != 0x53:
        print(f"      [FAIL] Expected 0x53 ('S'), received 0x{chip_id:02X}")
        sys.exit(1)
    print("      [PASS] Chip ID 0x53 ('S') successfully verified!")

    # Step 2: Configure Hardware & Load Microcode
    print(f"\n[3/5] Initializing SBB-04 Crossbar, SBB-01 Shifters & Microcode ({args.spi_khz} kHz SCK)...")
    setup_spi_hardware(drv, spi_khz=args.spi_khz)
    st = drv.read_csr(CSR_CORE_STATUS)
    print(f"      Core RUN active. CSR_CORE_STATUS = 0x{st:02X} (halted={st&1}, trapped={(st>>1)&1})")
    print("      Pin Configuration:")
    print("        MOSI : ext_uio[0] (Pin 25) - TX Serializer")
    print("        SCK  : ext_uio[4] (Pin 29) - SPI Clock Output (Mode 0)")
    print("        MISO : ext_uio[5] (Pin 30) - RX Deserializer Input")
    print("        CS#  : ext_uio[6] (Pin 31) - Pin Latch Active-Low CS#")

    if args.loopback:
        # Loopback self-test mode
        print("\n[4/5] Executing MOSI->MISO Loopback Verification (Pin 25 -> Pin 30)...")
        test_pattern = [0x55, 0xAA, 0x12, 0x34, 0x78, 0x9A, 0xBC, 0xDE]
        rx = drv.transfer(test_pattern)
        print(f"      Sent TX     : {' '.join(f'{b:02X}' for b in test_pattern)}")
        print(f"      Received RX : {' '.join(f'{b:02X}' for b in rx)}")
        if rx == test_pattern:
            print("      [PASS] Loopback test perfectly matched byte-for-byte!")
        else:
            print("      [FAIL] Loopback mismatch! Ensure Pin 25 is jumpered to Pin 30.")
            sys.exit(1)
    else:
        # Step 3: Query JEDEC ID (0x9F)
        print("\n[4/5] Step 1: Querying JEDEC ID (Command 0x9F)...")
        # Command 0x9F followed by 3 dummy clocks
        jedec_cmd = [0x9F, 0x00, 0x00, 0x00]
        resp = drv.transfer(jedec_cmd)
        mfg_id = resp[1]
        mem_type = resp[2]
        cap_id = resp[3]

        mfg_name = FLASH_MFG_TABLE.get(mfg_id, "Unknown Manufacturer")
        cap_bytes = 1 << cap_id if (16 <= cap_id <= 32) else 0
        cap_mb = cap_bytes / (1024 * 1024) if cap_bytes else 0

        print(f"      Raw Response    : {' '.join(f'0x{b:02X}' for b in resp)}")
        print(f"      Manufacturer ID : 0x{mfg_id:02X} -> {mfg_name}")
        print(f"      Memory Type     : 0x{mem_type:02X}")
        print(f"      Capacity Code   : 0x{cap_id:02X} ({cap_mb:.1f} MB / {cap_mb*8:.0f} Mb)")

        if mfg_id in (0x00, 0xFF):
            print("      [WARN] Bus returned all 0x00 or 0xFF. Check wiring to external SPI Flash:")
            print("             MOSI->Pin 25, SCK->Pin 29, MISO->Pin 30, CS#->Pin 31, 3.3V & GND.")
            print("             (To verify the digital core without external flash, use --loopback).")
        else:
            print("      [PASS] JEDEC ID successfully decoded from physical Flash silicon!")

        # Step 4: Read Flash Memory Data (0x03)
        print(f"\n[5/5] Step 2: Reading {args.read_len} Bytes from Flash Address 0x{args.read_addr:06X} (Command 0x03)...")
        addr = args.read_addr
        cmd = [0x03, (addr >> 16) & 0xFF, (addr >> 8) & 0xFF, addr & 0xFF] + [0x00] * args.read_len
        read_resp = drv.transfer(cmd)
        data = read_resp[4:]  # Skip command + 3 address bytes

        print("      Flash Hex Dump:")
        print(format_hex_dump(data, base_addr=addr))

    # Verify FIFO Telemetry & Integrity
    dma_st = drv.get_dma_status()
    core_st = drv.read_csr(CSR_CORE_STATUS)
    print("\n" + "-" * 72)
    print("  Engine Telemetry & Integrity Check:")
    print(f"    CSR_CORE_STATUS : 0x{core_st:02X} (halted={core_st&1}, trapped={(core_st>>1)&1})")
    print(f"    CSR_DMA_STATUS  : 0x{dma_st['raw']:02X} (tx_occ={dma_st['tx_occ']}, rx_occ={dma_st['rx_occ']}, "
          f"rx_overrun={dma_st['rx_overrun']}, tx_underrun={dma_st['tx_underrun']})")

    if dma_st['rx_overrun']:
        print("    [FAIL] RX FIFO overrun detected!")
        sys.exit(1)
    if dma_st['tx_underrun']:
        print("    [FAIL] TX FIFO underrun detected!")
        sys.exit(1)

    print("    [PASS] Transaction completed with 0 FIFO errors and 0 bus faults.")
    print("=" * 72)


if __name__ == "__main__":
    main()
