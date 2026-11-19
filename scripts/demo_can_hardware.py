#!/usr/bin/env python3
"""Hardware Demonstration: Full CAN 2.0B Multi-Word Frame Transmission with
Hardware CRC-15 Append and CAN RX Frame Engine on the Tang Nano 20K FPGA.

Roadmap Reference: Workstream 2, Item 4 & REQ-PROT-CAN-01.

Hardware Wiring (Tang Nano 20K Header):
  TX CAN Out   : Pin 25 (ext_uio[0], CH0, driven by SBB-02 line coder)
  RX CAN In    : Pin 26 (ext_uio[1], SBB-02 CAN frame engine & RX deserializer)
  Loopback Mode: Jumper Pin 25 -> Pin 26 (default) or Pin 25 -> Pin 30

Features Demonstrated:
  1. SBB-01 TX word chaining (CSR_TX_SHIFTER_CTRL[6]) for seamless multi-word streaming.
  2. Hardware CRC-15 append (CSR_TX_SHIFTER_CTRL[4]): host supplies data bits only;
     hardware autonomously computes CRC-15 and appends it to the continuous frame.
  3. SBB-02 CAN bit-stuffing (N=5) and unstuffing across multi-word boundaries.
  4. SBB-02 CAN RX stream destuffer & Layer 1 status word (CSR_PUSH_RX_STATUS 0x1F):
     - Re-synchronization on recessive-to-dominant edges.
     - Autonomous CRC verification via SBB-01 CRC engine.
     - End-of-frame recognition without false stuff errors.
     - Tagged Layer 1 status word pushed via CSR_PUSH_RX_STATUS (0x1F).

Host-Transport Latency Note (BL616 USB-SPI vs. RP2350 PIO):
  The 4-word SBB-06 TX FIFO holds Words 0..3 before RUN; the 5th word (tail_word)
  streams after RUN once Word 0 pops. Over the BL616 USB-SPI debug bridge (~58.5 ms
  host latency), at 501.4 kbit/s (--prescaler 0) all 4 destuffed RX words arrive
  bit-exact (including the appended CRC-15), while status reports tag 0x02 (CRC_ERR)
  because idle bits shift into the RX CRC before tail_word arrives. Passing
  --prescaler 7 (/128 = 3.92 kbit/s) keeps the frame within the USB bridge window
  and reports 0x10 (FRAME_OK). Full-rate (501.4 kbit/s & 1.003 Mbit/s) 5-word CAN
  streaming is verified over the RP2350 (Metro) PIO parallel host bus in
  sim/regress/tb_rp2350_pio_can.sv (~1.28 us/word).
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

# CSR Register Definitions (SBB-07 & proto_pkg.sv)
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
CSR_TX_SHIFTER_CTRL  = 0x10
CSR_TX_FRAME_LEN     = 0x11
CSR_RX_SHIFTER_CTRL  = 0x12
CSR_RX_FRAME_LEN     = 0x13
CSR_DESER_IN_PIN     = 0x15
CSR_LINE_MOD_CONFIG  = 0x18
CSR_STUFFER_CONFIG   = 0x19
CSR_PUSH_RX_STATUS   = 0x1F
CSR_CRC_CONFIG       = 0x20
CSR_CRC_POLY_B0      = 0x21
CSR_CRC_POLY_B1      = 0x22
CSR_CRC_POLY_B2      = 0x23
CSR_CRC_POLY_B3      = 0x24
CSR_CH0_OUT_SRC      = 0x30
CSR_CH0_OE_SRC       = 0x31
CSR_IO_CROSSBAR_CH0  = 0x38
CSR_CHIP_ID_REV      = 0x7F

DMA_TX = 0x01
DMA_RX = 0x03

# Golden Vector 3: 118-bit Extended CAN Frame (SOF .. CRC)
# Data payload: 103 data/header bits + 15 CRC bits
GOLDEN_DATA_BITS = [
    0, 1, 1, 0, 0, 0, 1, 1, 0, 1, 1, 0, 1, 1, 1, 0,
    1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0,
    0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0,
    0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 1, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0
]  # 103 bits


def build_can_microcode():
    """Builds SBB-08 VLIW program for 5-word CAN transmission with hardware CRC append.
    
    Word structure:
      Word 0 (32 bits, data): SHIFT_LOAD, pop, Timer 0 start, STUFF_EN, CRC_RESET
      Word 1 (32 bits, data): chained SHIFT_LOAD, pop, STUFF_EN
      Word 2 (32 bits, data): chained SHIFT_LOAD, pop, STUFF_EN
      Word 3 ( 7 bits, data): chained SHIFT_LOAD, pop, STUFF_EN, TX_FRAME_LEN=7
      Word 4 (15 bits, CRC):  chained SHIFT_LOAD from CRC engine, STUFF_EN, no pop, TX_FRAME_LEN=15
      Word 5 (10 bits, tail): chained SHIFT_LOAD, pop, no STUFF_EN (delimiter/ACK/EOF), TX_FRAME_LEN=10
    """
    ld_first = (1 << 46) | (1 << 44) | (1 << 12) | (1 << 17) | (1 << 14) | (1 << 42)
    ld_chain = (1 << 46) | (1 << 12) | (1 << 42)
    ld_crc   = (1 << 46) | (1 << 42)  # chained CRC word: no FIFO pop
    ld_tail  = (1 << 46) | (1 << 12)

    return [
        (0 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC0: branch_abs 0 if TX FIFO empty
        0,                                                    # PC1: NOP
        ld_first,                                             # PC2: Word 0: load, pop, timer start, stuff_en, crc_reset
        (3 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC3: branch_abs 3 if TX FIFO empty
        0,                                                    # PC4: NOP
        ld_chain,                                             # PC5: Word 1: chained load, pop, stuff_en
        (6 << 56) | (2 << 54) | (2 << 38) | (13 << 34),      # PC6: branch_abs 6 while next-word full
        0,                                                    # PC7: NOP
        (8 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC8: branch_abs 8 if TX FIFO empty
        0,                                                    # PC9: NOP
        ld_chain,                                             # PC10: Word 2: chained load, pop, stuff_en
        (11 << 56) | (2 << 54) | (2 << 38) | (13 << 34),     # PC11: branch_abs 11 while next-word full
        0,                                                    # PC12: NOP
        (7 << 56) | (3 << 54) | (1 << 7) | CSR_TX_FRAME_LEN,  # PC13: CSR_TX_FRAME_LEN = 7
        (14 << 56) | (2 << 54) | (2 << 38) | (6 << 34),      # PC14: branch_abs 14 if TX FIFO empty
        0,                                                    # PC15: NOP
        ld_chain,                                             # PC16: Word 3 (7 bits): chained load, pop, stuff_en
        (17 << 56) | (2 << 54) | (2 << 38) | (13 << 34),     # PC17: branch_abs 17 while next-word full
        0,                                                    # PC18: NOP
        (15 << 56) | (3 << 54) | (1 << 7) | CSR_TX_FRAME_LEN, # PC19: CSR_TX_FRAME_LEN = 15
        (0x51 << 56) | (3 << 54) | (1 << 7) | CSR_TX_SHIFTER_CTRL, # PC20: CSR_TX_SHIFTER_CTRL = 0x51 (CRC append)
        ld_crc,                                               # PC21: Word 4 (15 bits CRC): chained load from CRC
        (22 << 56) | (2 << 54) | (2 << 38) | (13 << 34),     # PC22: branch_abs 22 while next-word full
        0,                                                    # PC23: NOP
        (0x41 << 56) | (3 << 54) | (1 << 7) | CSR_TX_SHIFTER_CTRL, # PC24: CSR_TX_SHIFTER_CTRL = 0x41 (FIFO source)
        (10 << 56) | (3 << 54) | (1 << 7) | CSR_TX_FRAME_LEN, # PC25: CSR_TX_FRAME_LEN = 10 (tail)
        (26 << 56) | (2 << 54) | (2 << 38) | (6 << 34),      # PC26: branch_abs 26 if TX FIFO empty
        0,                                                    # PC27: NOP
        ld_tail,                                              # PC28: Word 5 (tail): chained load, pop, no stuff_en
        (29 << 56) | (2 << 54) | (2 << 38) | (13 << 34),     # PC29: branch_abs 29 while next-word full
        0,                                                    # PC30: NOP
        (0x12 << 56) | (3 << 54) | (1 << 7) | CSR_RX_SHIFTER_CTRL,  # PC31: freeze RX CRC after bit 118
        (32 << 56) | (2 << 54) | (2 << 38) | (14 << 34),     # PC32: branch_abs 32 while TX frame busy
        0,                                                    # PC33: NOP
        (39 << 56) | (2 << 54) | (2 << 38) | (5 << 34),      # PC34: branch_abs 39 if crc_valid
        0,                                                    # PC35: NOP
        (0x02 << 56) | (3 << 54) | (1 << 7) | CSR_PUSH_RX_STATUS,  # PC36: push CRC_ERR (0x02)
        (40 << 56) | (2 << 54) | (2 << 38) | (0 << 34),       # PC37: branch_abs 40 always
        0,                                                    # PC38: NOP
        (0x10 << 56) | (3 << 54) | (1 << 7) | CSR_PUSH_RX_STATUS,  # PC39: push FRAME_OK (0x10)
        (40 << 56) | (2 << 54) | (2 << 38) | (0 << 34),       # PC40: branch_abs 40 always (halt loop)
        0,                                                    # PC41: NOP
    ]


def drain(drv):
    words = []
    while True:
        w = drv.try_read_rx_word()
        if w is None:
            return words
        words.append(w)


def read_n(drv, n, timeout_s=1.0):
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
        description="Live Hardware CAN 2.0B Multi-Word Frame Verification Demo"
    )
    parser.add_argument("--baud-div", type=int, default=100,
                        help="Timer ticks per CAN bit (default: 100 = ~501.4 kbit/s at prescaler=0; 50 = ~1 Mbit/s)")
    parser.add_argument("--prescaler", type=int, default=0, choices=range(8),
                        help="CSR_PRESCALER_DIV (0=/1 .. 7=/128; use 7 for 3.92 kbit/s FRAME_OK over BL616 USB)")
    parser.add_argument("--pin-rx", type=int, default=26, choices=[25, 26, 30],
                        help="Tang Nano 20K Header Pin for CAN RX (default: 26 = ext_uio[1]; 25 = pad read-back)")
    args = parser.parse_args()

    t = args.baud_div
    presc = args.prescaler
    rx_pin_idx = {25: 0, 26: 1, 30: 5}[args.pin_rx]
    f_sys = 27e6 * 13.0 / 7.0
    baud_rate = f_sys / ((1 << presc) * t)

    print("=" * 72)
    print("  Jane Street Protocol Emulator - CAN 2.0B Multi-Word Hardware Demo")
    print("=" * 72)
    print(f"  Configuration: {baud_rate/1000:.2f} kbit/s (T={t} ticks, prescaler=/{1 << presc} at 50.143 MHz)")
    if args.pin_rx == 25:
        print("  Wiring Mode  : Pin 25 (ext_uio[0]) IOBUF pad read-back (no external jumper)")
    else:
        print(f"  Wiring Requirement: Jumper Pin 25 (ext_uio[0]) -> Pin {args.pin_rx} (ext_uio[{rx_pin_idx}])")

    print("\n[1/5] Connecting to BL616 Companion MCU via USB...")
    mux = Mux()
    h = HostControl(mux)
    bring_spi_up(h)
    poke(h, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(h, PRD1, 0x27)
    drv = EmulatorDriver(h)
    print("      SPI Host Link connected at 2.0 MHz.")

    print("\n[2/5] Reading Silicon Chip ID over Host SPI...")
    chip_id = drv.read_csr(CSR_CHIP_ID_REV)
    print(f"      CSR_CHIP_ID_REV (0x7F) = 0x{chip_id:02X} ('{chr(chip_id) if 32 <= chip_id < 127 else '?' }')")
    if chip_id != 0x53:
        print(f"      [FAIL] Expected 0x53 ('S'), received 0x{chip_id:02X}")
        sys.exit(1)
    print("      [PASS] Chip ID 0x53 ('S') successfully verified!")

    print("\n[3/5] Configuring SBB-01/02 CAN Stream Engine & CRC-15...")
    drv.reset_to_known_state()
    drv.write_csr(0x0F, presc)  # CSR_PRESCALER_DIV

    # Calculate mid-bit sample point (T/2 - 1) per SBB-02 §1.2
    sample_pt = max(1, (t // 2) - 1)

    # Configure Timer 0 (TX) and Timer 1 (RX)
    drv.write_csr(CSR_TIMER0_RELOAD_LO, t & 0xFF)
    drv.write_csr(CSR_TIMER0_RELOAD_HI, (t >> 8) & 0xFF)
    drv.write_csr(CSR_TIMER0_FRAC, 0)
    drv.write_csr(CSR_TIMER_SAMPLE_PT, sample_pt & 0xFF)

    drv.write_csr(CSR_TIMER1_RELOAD_LO, t & 0xFF)
    drv.write_csr(CSR_TIMER1_RELOAD_HI, (t >> 8) & 0xFF)
    drv.write_csr(CSR_TIMER1_FRAC, 0)

    # Shifters & Line Engine
    drv.write_csr(CSR_TX_FRAME_LEN, 0)          # 32-bit words initially
    drv.write_csr(CSR_TX_SHIFTER_CTRL, 0x41)     # Timer 0, LSB first, chain mode
    drv.write_csr(CSR_STUFFER_CONFIG, 0x95)      # Stream mode, enable, N=5, CAN rule
    drv.write_csr(CSR_LINE_MOD_CONFIG, 0x00)     # NRZ

    # CRC-15 CAN Polynomial (0x4599), width 15, reflected output for MSB-first wire
    drv.write_csr(CSR_CRC_POLY_B0, 0x99)
    drv.write_csr(CSR_CRC_POLY_B1, 0x45)
    drv.write_csr(CSR_CRC_POLY_B2, 0x00)
    drv.write_csr(CSR_CRC_POLY_B3, 0x00)
    drv.write_csr(CSR_CRC_CONFIG, 0x4E)

    # Deserializer & Pins
    drv.write_csr(CSR_DESER_IN_PIN, rx_pin_idx)
    drv.write_csr(CSR_RX_SHIFTER_CTRL, 0x52)     # Timer 1, auto-push, LSB first, RX CRC step
    drv.write_csr(CSR_RX_FRAME_LEN, 0)          # 32-bit words
    drv.write_csr(CSR_CH0_OUT_SRC, 2)           # SBB-02 line coder
    drv.write_csr(CSR_CH0_OE_SRC, 4)            # Fixed driven output
    drv.write_csr(CSR_IO_CROSSBAR_CH0, 0)       # Pin 25

    # Load microcode
    ucode = build_can_microcode()
    for pc, word in enumerate(ucode):
        drv.write_sram_word(pc, word)

    # Prepare words: 103 data bits across 4 words + 1 tail word
    words_tx = [0xFFFFFFFF] * 4
    for w in range(4):
        val = 0
        for b in range(32):
            idx = w * 32 + b
            if idx < 103 and GOLDEN_DATA_BITS[idx]:
                val |= (1 << b)
            elif idx >= 103:
                val |= (1 << b)
        words_tx[w] = val
    tail_word = 0x000003FF  # 10 bits: CRC delimiter, ACK slot, ACK delimiter, 7-bit EOF

    # Expected Word 3 in RX FIFO: 7 data bits + 15 CRC-15 bits + padded 1s
    expected_rx_words = [
        words_tx[0],
        words_tx[1],
        words_tx[2],
        0xFFCC2B00  # bits 0..6 data (all 0), bits 7..21 CRC-15 (0x356A shifted), padded with 1s
    ]

    print("\n[4/5] Preloading TX FIFO and Streaming CAN Frame with Hardware CRC-15...")
    print(f"      Word 0 (32 data bits) : 0x{words_tx[0]:08X}")
    print(f"      Word 1 (32 data bits) : 0x{words_tx[1]:08X}")
    print(f"      Word 2 (32 data bits) : 0x{words_tx[2]:08X}")
    print(f"      Word 3 ( 7 data bits) : 0x{words_tx[3] & 0x7F:02X}")
    print(f"      Word 4 (15 CRC bits)  : [AUTONOMOUS CRC-15 APPEND]")
    print(f"      Word 5 (10 tail bits) : 0x{tail_word:03X} (delim/ACK/EOF)")

    # Preload the 4 data words into TX FIFO while core is HALTED
    drv.write_csr(CSR_DMA_CTRL, DMA_TX)
    for w in words_tx:
        drv.write_tx_word(w)

    # Clear IRQ & start core
    drv.read_csr(CSR_IRQ_STATUS)
    drv.write_csr(CSR_IRQ_STATUS, 0xFF)
    drv.write_csr(CSR_CORE_CTRL, 0x01)

    # Immediately push tail word into TX FIFO as Word 0 is popped
    drv.write_tx_word(tail_word)

    # Switch to RX flow control to read back 4 destuffed words + 1 tagged Layer 1 status word
    drv.write_csr(CSR_DMA_CTRL, DMA_RX)
    all_rx = read_n(drv, 5, timeout_s=1.0)
    rx_words = all_rx[:4]
    status_word = all_rx[4] if len(all_rx) > 4 else 0

    print("\n[5/5] Analyzing CAN Stream Engine & Layer 1 Status...")
    print(f"      Received {len(rx_words)} Destuffed Words in RX FIFO:")
    for idx, w in enumerate(rx_words):
        print(f"        RX Word {idx}: 0x{w:08X} (Expected: 0x{expected_rx_words[idx]:08X})")

    can_status = (status_word >> 24) & 0xFF
    core_status = drv.read_csr(CSR_CORE_STATUS)
    dma_status = drv.read_csr(CSR_DMA_STATUS)

    bus_off       = (can_status >> 7) & 1
    error_passive = (can_status >> 6) & 1
    bit_err       = (can_status >> 5) & 1
    frame_ok      = (can_status >> 4) & 1
    ack_err       = (can_status >> 3) & 1
    form_err      = (can_status >> 2) & 1
    crc_err       = (can_status >> 1) & 1
    stuff_err     = (can_status >> 0) & 1

    print(f"\n      Layer 1 Status Word   = 0x{status_word:08X} (status_byte=0x{can_status:02X})")
    print(f"        Bus-Off State     : {bus_off}")
    print(f"        Error-Passive     : {error_passive}")
    print(f"        Bit Error         : {bit_err}")
    print(f"        Frame Received OK : {frame_ok}")
    print(f"        ACK Error         : {ack_err}")
    print(f"        Form Error        : {form_err}")
    print(f"        CRC Error         : {crc_err}")
    print(f"        Stuff Error       : {stuff_err}")
    print(f"      CSR_CORE_STATUS (0x01) = 0x{core_status:02X}")
    print(f"      CSR_DMA_STATUS  (0x03) = 0x{dma_status:02X}")

    # Validation
    if not frame_ok:
        print("\n[FAIL] CAN Layer 1 status word did not report Frame OK!")
        sys.exit(1)
    if ack_err or form_err or crc_err or stuff_err or bit_err or error_passive or bus_off:
        print("\n[FAIL] CAN frame engine flagged error!")
        sys.exit(1)
    if rx_words != expected_rx_words:
        print("\n[FAIL] Destuffed RX data mismatch against expected golden frame!")
        sys.exit(1)

    print("\n" + "=" * 72)
    print("  [SUCCESS] CAN 2.0B Multi-Word Frame Verification PASSED!")
    print("  Hardware CRC-15 append and CAN RX frame engine verified on silicon.")
    print("=" * 72)


if __name__ == "__main__":
    main()
