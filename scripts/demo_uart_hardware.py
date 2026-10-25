#!/usr/bin/env python3
"""Hardware Demonstration: Step 1 (Chip ID over SPI) and Step 2 (UART TX Microcode Streaming)
for the Jane Street Protocol Emulator on the Tang Nano 20K FPGA.

Pin 25 (ext_uio[0]) outputs 115200 baud 8N1 serial text.
"""
import sys
import time
import argparse
import threading
from pathlib import Path

# Auto-fallback to tang-nano virtual environment if pyusb is not in current environment
try:
    import usb.core
except ImportError:
    venv_py = Path("/Users/jvindahl/Development/tang-nano/.venv/bin/python")
    if venv_py.exists() and sys.executable != str(venv_py):
        import os
        os.execv(str(venv_py), [str(venv_py)] + sys.argv)
    else:
        raise

# Add tang-nano scripts directory for Mux & HostControl
TANG_NANO_SCRIPTS = Path("/Users/jvindahl/Development/tang-nano/scripts")
sys.path.insert(0, str(TANG_NANO_SCRIPTS))

from mux_program import Mux
from host_control import HostControl

SPI_BASE = 0x2000A200
CONFIG    = SPI_BASE + 0x00
BUS_BUSY  = SPI_BASE + 0x08
PRD0      = SPI_BASE + 0x10
PRD1      = SPI_BASE + 0x14
FIFO0     = SPI_BASE + 0x80
FIFO1     = SPI_BASE + 0x84
WDATA     = SPI_BASE + 0x88
RDATA     = SPI_BASE + 0x8C
PEEK      = 0x11BF
POKE      = 0x11C7

def peek(h, addr):
    h.write(PEEK, addr)
    return h.read(PEEK)

def poke(h, addr, val):
    h.write(PEEK, addr)
    h.write(POKE, val)

def bring_spi_up(h):
    if h.read(0x16) != 3:
        h.write(0x15, 1)
        for _ in range(100):
            if h.read(0x16) == 3:
                break
            time.sleep(0.01)
    h.write(0x15, 0)
    time.sleep(0.01)

def raw_frame(h, data):
    """Executes a single chip-select-framed SPI transfer."""
    cfg = peek(h, CONFIG)
    fifo = peek(h, FIFO0) & 0x0F
    quiet = cfg & ~0x1
    poke(h, CONFIG, quiet)
    poke(h, FIFO0, (fifo & ~0x3) | 0x0C)
    poke(h, FIFO0, fifo & ~0x3)
    poke(h, CONFIG, quiet & ~0x0C)  # 8-bit frame mode
    for b in data:
        poke(h, WDATA, b)
    poke(h, CONFIG, (quiet & ~0x0C) | 0x1)  # Assert master enable
    for _ in range(1000):
        if not (peek(h, BUS_BUSY) & 1):
            break
    rx = (peek(h, FIFO1) >> 8) & 0x3F
    reply = [peek(h, RDATA) & 0xFF for _ in range(rx)]
    poke(h, CONFIG, cfg)
    poke(h, FIFO0, fifo | 0x0C)
    poke(h, FIFO0, fifo)
    return reply

# UART TX microcode (SBB-08 words, loaded at PC 0..6; see main() for the listing).
UART_TX_MICROCODE = [
    (0 << 56) | (2 << 54) | (2 << 38) | (6 << 34),   # PC 0: Branch ABS 0 if COND_TX_FIFO_EMPTY
    0,                                               # PC 1: NOP (delay slot)
    (1 << 46) | (1 << 17) | (1 << 14) | (1 << 12),   # PC 2: shift_load | timer_start | periodic | tx_fifo_pop
    (3 << 56) | (2 << 54) | (2 << 38) | (14 << 34),  # PC 3: Branch ABS 3 if COND_TX_FRAME_BUSY
    0,                                               # PC 4: NOP (delay slot)
    (0 << 56) | (2 << 54) | (2 << 38) | (0 << 34),   # PC 5: Branch ABS 0 if COND_ALWAYS
    0,                                               # PC 6: NOP (delay slot)
]


class EmulatorDriver:
    def __init__(self, h):
        self.h = h

    def query_status(self):
        rep = raw_frame(self.h, [0x00])
        return rep[0] if rep else 0

    def wait_ready(self, max_polls=1000):
        for _ in range(max_polls):
            st = self.query_status()
            if (st & 0x80) == 0:
                return st
        raise TimeoutError("Timeout waiting for FPGA shim ready")

    def wait_dreq(self, max_polls=2000):
        """Paces FIFO streaming via hardware flow control (HOST_DREQ, bit 1 of status byte).

        CSR_DMA_CTRL selects the direction: 0x01 = TX (the TX FIFO has room for a
        word), 0x03 = RX (a whole received word is waiting).
        """
        for _ in range(max_polls):
            st = self.query_status()
            # Bit 7 = BUSY (0 = ready), Bit 1 = HOST_DREQ (TX room / RX word, per CSR_DMA_CTRL)
            if (st & 0x80) == 0 and (st & 0x02) != 0:
                return st
            time.sleep(0.00005)
        raise TimeoutError("Timeout waiting for HOST_DREQ")

    def write_csr(self, addr, val):
        self.wait_ready()
        raw_frame(self.h, [0x01, addr & 0x7F, val & 0xFF])
        time.sleep(0.001)

    def read_csr(self, addr):
        self.wait_ready()
        raw_frame(self.h, [0x02, addr & 0x7F])
        time.sleep(0.001)
        rep = raw_frame(self.h, [0x00, 0x00])
        return rep[1] if len(rep) >= 2 else 0

    def write_sram_word(self, pc, word64):
        self.wait_ready()
        payload = [0x03, pc & 0xFF] + list(word64.to_bytes(8, "little"))
        raw_frame(self.h, payload)
        time.sleep(0.001)

    def write_tx_word(self, word32):
        self.wait_dreq()
        payload = [0x04] + list(word32.to_bytes(4, "little"))
        raw_frame(self.h, payload)

    def read_rx_word(self, max_polls=2000):
        """Reads and pops one RX FIFO word (shim command 0x05), paced by HOST_DREQ.

        RX flow control must be enabled first (CSR_DMA_CTRL = 0x03). The word is
        returned in the next frame: [status, w7:0, w15:8, w23:16, w31:24].
        """
        self.wait_dreq(max_polls)
        raw_frame(self.h, [0x05])
        for _ in range(100):
            rep = raw_frame(self.h, [0x00] * 5)
            if len(rep) >= 5 and (rep[0] & 0x80) == 0:
                return int.from_bytes(bytes(rep[1:5]), "little")
        raise TimeoutError("Timeout waiting for the RX FIFO read")

    def try_read_rx_word(self):
        """Returns the next RX word if HOST_DREQ says one is waiting, else None."""
        st = self.query_status()
        if (st & 0x80) == 0 and (st & 0x02) != 0:
            return self.read_rx_word()
        return None

    def send_uart_char(self, char_code):
        # 8N1 UART framing: Start bit = 0 (bit 0), Data bits = 8 (bits 1..8), Stop bit = 1 (bit 9)
        framed_word = ((char_code & 0xFF) << 1) | (1 << 9)
        self.write_tx_word(framed_word)

    def send_uart_string(self, text):
        for ch in text:
            self.send_uart_char(ord(ch))


def main():
    parser = argparse.ArgumentParser(description="Live Hardware UART Demo & Verification")
    parser.add_argument("--rx-port", type=str, default=None, help="Serial device to monitor Pin 25 wire output (e.g. /dev/tty.usbserial-xxx)")
    parser.add_argument("--rx-baud", type=int, default=115200, help="Baud rate for wire monitoring (default: 115200)")
    args = parser.parse_args()

    print("=" * 70)
    print("  Jane Street Protocol Emulator - FPGA Hardware Verification Demo")
    print("=" * 70)

    print("\n[1/4] Connecting to BL616 Companion MCU via USB...")
    mux = Mux()
    h = HostControl(mux)
    bring_spi_up(h)

    # Configure SPI clock to 2.0 MHz (div=39 on 80 MHz clock)
    # Allows safe sampling margin by FPGA 50.143 MHz core clock (>25 core clocks/SPI cycle)
    poke(h, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(h, PRD1, 0x27)
    drv = EmulatorDriver(h)
    print("      SPI link configured at 2.0 MHz.")

    # -------------------------------------------------------------------------
    # Step 1: Read Chip ID over SPI
    # -------------------------------------------------------------------------
    print("\n[2/4] Step 1: Reading Chip ID over SPI from FPGA...")
    chip_id = drv.read_csr(0x7F)  # CSR_CHIP_ID_REV
    print(f"      CSR_CHIP_ID_REV (0x7F) = 0x{chip_id:02X} ('{chr(chip_id) if 32 <= chip_id < 127 else '?' }')")
    if chip_id != 0x53:
        print(f"      [FAIL] Expected 0x53 ('S'), received 0x{chip_id:02X}")
        sys.exit(1)
    print("      [PASS] Chip ID 0x53 ('S') successfully verified over SPI!")

    # -------------------------------------------------------------------------
    # Step 2: Microcode & UART Configuration
    # -------------------------------------------------------------------------
    print("\n[3/4] Step 2: Configuring 115200 Baud Timer & Loading Microcode...")
    # Set Timer 0 for 115200 baud at 50.143 MHz (27 MHz * 13 / 7): N = 435 (LO=179, HI=1), F = 69
    # 50,142,857.14 / 115,200 = 435.2679 ~= 435 + 69/256 (-3.8 ppm error)
    drv.write_csr(0x08, 435 & 0xFF)         # CSR_TIMER0_RELOAD_LO = 179
    drv.write_csr(0x09, (435 >> 8) & 0xFF)  # CSR_TIMER0_RELOAD_HI = 1
    drv.write_csr(0x0A, 69)                 # CSR_TIMER0_FRAC = 69
    print("      Timer 0 Reload: N=435, F=69 (115200 baud at 50.143 MHz)")

    # Configure SBB-01 TX Shifter: Timer 0 clock (clk_sel=01), 10 bits frame (8N1)
    drv.write_csr(0x10, 0x01) # CSR_TX_SHIFTER_CTRL
    drv.write_csr(0x11, 10)   # CSR_TX_FRAME_LEN
    print("      TX Shifter: Timer 0 paced, 10-bit 8N1 framing.")

    # Configure DMA Flow Control: Enable TX DMA flow control (dma_en=1, dir=0, wm=00)
    drv.write_csr(0x02, 0x01) # CSR_DMA_CTRL
    print("      DMA Flow Control: Enabled for TX pacing (HOST_DREQ asserted while the TX FIFO has room).")

    # Reset and halt core before loading microcode
    drv.write_csr(0x00, 0x04) # CSR_CORE_CTRL = RESET
    time.sleep(0.001)
    drv.write_csr(0x00, 0x00) # CSR_CORE_CTRL = HALT
    time.sleep(0.001)
    # Clear any latched IRQs / traps. W1C only clears events the host has
    # read since they fired (SBB-07 section 4), so read before writing back.
    drv.read_csr(0x05)        # CSR_IRQ_STATUS
    drv.write_csr(0x05, 0xFF) # CSR_IRQ_STATUS W1C

    # SBB-03 Delayed-Branch Microcode Program:
    # Thanks to the 1-cycle run-edge bubble implemented in SBB-03, Word 0 is guaranteed
    # to execute exactly once upon RUN assertion, eliminating the need for a dummy NOP at PC 0.
    # Every branch continues to obey standard delay-slot semantics with an explicit NOP.
    #
    # PC 0: Branch to PC 0 while tx_fifo_empty == 1 (spin awaiting host data)
    # PC 1: NOP (delay slot for PC 0)
    # PC 2: Load TX serializer from tx_fifo_head and pop it, start Timer 0 periodic
    #       (SBB-06: SHIFT_LOAD alone does not pop the TX FIFO; TX_FIFO_POP does)
    # PC 3: Branch to PC 3 while tx_frame_busy == 1 (spin awaiting wire completion)
    # PC 4: NOP (delay slot for PC 3)
    # PC 5: Branch to PC 0 (always, loop back for next word)
    # PC 6: NOP (delay slot for PC 5)

    print("      Loading 7-instruction delay-slot-safe UART microcode into SRAM...")
    ucode_words = UART_TX_MICROCODE
    for pc, w in enumerate(ucode_words):
        drv.write_sram_word(pc, w)
    print("      Microcode loaded at PC 0..6 (no dummy NOP at PC 0!).")

    # Start continuous core execution
    drv.write_csr(0x00, 0x01) # CSR_CORE_CTRL = RUN
    time.sleep(0.005)
    st = drv.read_csr(0x01)   # CSR_CORE_STATUS
    print(f"      Core RUN asserted. CSR_CORE_STATUS = 0x{st:02X} (halted={st&1}, trapped={(st>>1)&1})")
    if st != 0x00:
        print(f"      [FAIL] Core status non-zero (0x{st:02X})! Expected 0x00 (untrapped, running)")
        sys.exit(1)
    print("      [PASS] Core executing and untrapped in idle poll loop!")

    # -------------------------------------------------------------------------
    # Step 2 Execution: Stream Text over Pin 25
    # -------------------------------------------------------------------------
    print("\n[4/4] Transmitting ASCII banner over Pin 25 (ext_uio[0])...")
    message = (
        "\r\n"
        "+--------------------------------------------------------+\r\n"
        "| Jane Street Protocol Emulator - Live Tang Nano 20K    |\r\n"
        "| Core: 50.143 MHz | Baud: 115200 8N1 (N=435, F=69)      |\r\n"
        "| Path: Host SPI -> SBB-07 -> SRAM -> SBB-03 -> SBB-01   |\r\n"
        "+--------------------------------------------------------+\r\n"
        "Hello from FPGA Hardware!\r\n"
    )

    rx_thread = None
    rx_buf = bytearray()
    rx_stop = False
    if args.rx_port:
        import serial
        ser = serial.Serial(args.rx_port, args.rx_baud, timeout=0.1)
        ser.reset_input_buffer()
        def reader():
            while not rx_stop:
                chunk = ser.read(128)
                if chunk:
                    rx_buf.extend(chunk)
        rx_thread = threading.Thread(target=reader, daemon=True)
        rx_thread.start()
        print(f"      Listening on {args.rx_port} at {args.rx_baud} baud...")

    drv.send_uart_string(message)
    print(f"      Transmitted {len(message)} characters through the 4-word TX FIFO.")
    print("      Wire output on Pin 25 (ext_uio[0]) active at 115200 baud.")

    if args.rx_port:
        # Wait for all bytes to arrive or up to 1.0s deadline
        deadline = time.time() + 1.0
        while len(rx_buf) < len(message) and time.time() < deadline:
            time.sleep(0.01)
        time.sleep(0.05)  # allow final frame completion
        rx_stop = True
        rx_thread.join(timeout=1.0)
        ser.close()
        rx_text = rx_buf.decode("latin1", errors="replace")
        print(f"      Received {len(rx_buf)} bytes from wire on {args.rx_port}.")
        if rx_text == message:
            print(f"      [PASS] 100% byte-for-byte wire match verified on {args.rx_port}!")
        else:
            print(f"      [FAIL] Wire content mismatch on {args.rx_port}: received {len(rx_buf)} bytes, expected {len(message)} bytes.")
            if len(rx_buf) < len(message):
                print(f"             Short read ({len(rx_buf)}/{len(message)} bytes). Check jumper on Pin 25 and shared GND.")
            else:
                for idx in range(min(len(rx_text), len(message))):
                    if rx_text[idx] != message[idx]:
                        print(f"             First mismatch at byte {idx}: expected {repr(message[idx])} (0x{ord(message[idx]):02X}), got {repr(rx_text[idx])} (0x{ord(rx_text[idx]):02X})")
                        break
            sys.exit(1)

    st_post = drv.read_csr(0x01)
    print(f"      Post-transmission CSR_CORE_STATUS = 0x{st_post:02X} (halted={st_post&1}, trapped={(st_post>>1)&1})")
    if st_post != 0x00:
        print(f"      [FAIL] Core trapped after transmission (0x{st_post:02X})!")
        sys.exit(1)
    print("      [PASS] Post-transmission status verified 0x00 (clean execution)!")

    print("\n" + "=" * 70)
    print("  ALL HARDWARE DEMO STEPS COMPLETED SUCCESSFULLY!")
    print("=" * 70)


if __name__ == "__main__":
    main()
