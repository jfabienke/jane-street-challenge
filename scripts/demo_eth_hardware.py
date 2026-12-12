#!/usr/bin/env python3
"""Hardware Demonstration: 10BASE-T Ethernet Link Beacon & Manchester TX Burst
on the Sipeed Tang Nano 20K FPGA (frozen Gate G1 bitstream).

Hardware Wiring (Tang Nano 20K Header to Cut-Off Cat5e/Cat6 Cable):
  Pin 25 (ext_uio[0], CH0): TD+ (White/Orange, Pin 1) via 51 Ohm + 100 nF cap.
  Tang Nano GND:            TD- (Orange,       Pin 2) via 51 Ohm + 100 nF cap.
  Pin 27 (ext_uio[2], RD):  Tie to GND for TX/beacon testing (eth_10baset.pasm
                            monitors uio[2] via CSR_EVENT_LATCH_CTRL=0x9A for
                            carrier sense / collision; floating high defers TX).
  WARNING:                  DO NOT plug into a PoE (Power over Ethernet) port!

Scope & Limitations of BL616 USB-SPI Bridge vs. Parallel RP2350 Host Bus:
  - Autonomous 100 ns Normal Link Pulses (16 ms NLP beacon via SBB-05 glitcher)
    bring up a real 10BASE-T NIC link ('10Mb/s Half Duplex, Link detected: yes').
  - SBB-06 TX FIFO holds 4 words (16 bytes = 12.8 us at 10 Mbit/s). Because the
    BL616 USB-SPI bridge takes ~150 us per host transaction, this script pauses
    CORE_CTRL while preloading a 4-word (128-bit) Manchester burst for gapless
    oscilloscope / PHY inspection.
  - Full >=64-byte IEEE 802.3 Ethernet frames (with valid CRC-32 FCS) and
    bidirectional ARP/UDP round-trips require streaming through the parallel
    RP2040/RP2350 PICO_HOST_BUS (~300 ns/word, firmware/host-bus/) plus a
    biased RX comparator (ProtoSeq Wing Rev B U5 + HR911105A MagJack).
"""

import argparse
import os
import sys
import time
from pathlib import Path

try:
    import usb.core  # noqa: F401
except ImportError:
    venv_py = Path("/Users/jvindahl/Development/tang-nano/.venv/bin/python")
    if venv_py.exists() and sys.executable != str(venv_py):
        os.execv(str(venv_py), [str(venv_py)] + sys.argv)
    else:
        raise

TANG_NANO_SCRIPTS = Path("/Users/jvindahl/Development/tang-nano/scripts")
if TANG_NANO_SCRIPTS.exists():
    sys.path.insert(0, str(TANG_NANO_SCRIPTS))

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "scripts"))

from demo_uart_hardware import EmulatorDriver, bring_spi_up  # noqa: E402
from host_control import HostControl  # noqa: E402
from mux_program import Mux  # noqa: E402

CSR_CORE_CTRL        = 0x00
CSR_CORE_STATUS      = 0x01
CSR_DMA_CTRL         = 0x02
CSR_IRQ_STATUS       = 0x05
CSR_COND_PIN_SEL     = 0x07
CSR_TIMER0_RELOAD_LO = 0x08
CSR_TIMER0_RELOAD_HI = 0x09
CSR_TIMER1_RELOAD_LO = 0x0B
CSR_TIMER1_RELOAD_HI = 0x0C
CSR_TIMER_SAMPLE_PT  = 0x0E
CSR_PRESCALER_DIV    = 0x0F
CSR_TX_SHIFTER_CTRL  = 0x10
CSR_TX_FRAME_LEN     = 0x11
CSR_LINE_MOD_CONFIG  = 0x18
CSR_CH0_OUT_SRC      = 0x30
CSR_CH0_OE_SRC       = 0x31
CSR_IO_CROSSBAR_CH0  = 0x38
CSR_CHIP_ID_REV      = 0x7F

DMA_TX = 0x01


def parse_args():
    parser = argparse.ArgumentParser(description="10BASE-T Hardware Beacon & Manchester TX Burst on Tang Nano 20K")
    parser.add_argument("--sys-clk-mhz", type=float, default=50.142857,
                        help="FPGA sys_clk in MHz (default: 50.142857; use 40.0 for exact 10.000 Mbit/s)")
    parser.add_argument("--frames", type=int, default=1,
                        help="Number of 4-word (128-bit) Manchester bursts to transmit (default: 1)")
    parser.add_argument("--interval", type=float, default=1.0,
                        help="Interval between bursts in seconds (default: 1.0s)")
    parser.add_argument("--beacon-only", action="store_true",
                        help="Only maintain 16 ms Normal Link Pulses (NLPs) without queuing bursts")
    return parser.parse_args()


def main():
    args = parse_args()
    hex_path = REPO_ROOT / "compiler" / "proto-asm" / "examples" / "eth_10baset.hex"
    if not hex_path.exists():
        print(f"Error: {hex_path} not found.")
        sys.exit(1)

    # sbb05_down_counter counts T-1..0 (exact T clocks per bit period):
    #   50.142857 MHz / 5 = 10.02857 Mbit/s (+0.29%)
    #   40.000000 MHz / 4 = 10.00000 Mbit/s (0.000 ppm)
    t_bit = max(2, round(args.sys_clk_mhz / 10.0))
    sample_pt = t_bit - 1 - t_bit // 2  # countdown from N-1
    actual_mbps = args.sys_clk_mhz / t_bit
    err_pct = (actual_mbps - 10.0) / 10.0 * 100.0

    # 16.0 ms NLP interval at /16 prescaler (CSR_PRESCALER_DIV = 4 set by eth_10baset.pasm)
    t1_nlp = min(65535, max(1, round((args.sys_clk_mhz * 1e6 / 16.0) * 0.016)))
    nlp_ms = (t1_nlp * 16.0) / (args.sys_clk_mhz * 1e3)

    print("=== Tang Nano 20K 10BASE-T Ethernet Bring-Up ===")
    print(f"sys_clk={args.sys_clk_mhz:.6f} MHz | Timer0 T={t_bit} (sample_pt={sample_pt}) -> "
          f"{actual_mbps:.4f} Mbit/s ({err_pct:+.3f}%) | NLP={nlp_ms:.2f} ms (T1={t1_nlp})")
    if abs(err_pct) > 0.01:
        print("Note: IEEE 802.3 10BASE-T specifies 10.000 Mbit/s +/-0.01% (40.000 MHz / 4 = exact 0 ppm); "
              "NLPs tolerate wide timing, while strict NIC RX clocks prefer 40.000 MHz.")

    mux = Mux()
    hc = HostControl(mux)
    bring_spi_up(hc)
    drv = EmulatorDriver(hc)

    chip_id = drv.read_csr(CSR_CHIP_ID_REV)
    print(f"DUT Silicon Signature: 0x{chip_id:02X} ('{chr(chip_id) if 32 <= chip_id < 127 else '?'}')")

    drv.reset_to_known_state()

    # Load eth_10baset.hex (note: glitch width in init is 4 clocks -> 79.8 ns @ 50.143 MHz, 100.0 ns @ 40 MHz)
    words = [int(ln.strip(), 16) for ln in hex_path.read_text().splitlines()
             if ln.strip() and not ln.strip().startswith("//")]
    # Patch CSR_GLITCH_WIDTH (0x40) to round(sys_clk * 0.1 us) so NLP width stays ~100 ns at 50 MHz (5 clocks = 99.7 ns)
    nlp_width_clks = max(1, min(255, round(args.sys_clk_mhz * 0.1)))
    for i, w in enumerate(words):
        if ((w >> 54) & 0x3) == 3 and ((w >> 7) & 1) == 1 and (w & 0x7F) == 0x40:
            words[i] = (w & ~(0xFF << 56)) | (nlp_width_clks << 56)
            break
    for pc, w in enumerate(words):
        drv.write_sram_word(pc, w)
    print(f"Loaded {len(words)} microcode words (NLP glitch width = {nlp_width_clks} clks = "
          f"{nlp_width_clks * 1000.0 / args.sys_clk_mhz:.1f} ns).")

    # Required host CSR setup matching sim/regress/tb_eth_10baset.sv
    drv.write_csr(CSR_CH0_OUT_SRC, 0x00)
    drv.write_csr(CSR_CH0_OE_SRC, 0x04)       # Fixed output on TD+ (uio[0] / Pin 25)
    drv.write_csr(CSR_IO_CROSSBAR_CH0, 0x00)  # CH0 -> uio[0]
    drv.write_csr(CSR_COND_PIN_SEL, 0x02)     # uio[2] / Pin 27 = RD (tie to GND if unused)
    drv.write_csr(CSR_LINE_MOD_CONFIG, 0x02)  # SBB-02 IEEE 802.3 Manchester biphase
    drv.write_csr(CSR_TX_SHIFTER_CTRL, 0x41)  # tx_chain=1, clk_sel=Timer0, LSB-first
    drv.write_csr(CSR_TX_FRAME_LEN, 0x00)     # 32-bit words
    drv.write_csr(CSR_PRESCALER_DIV, 0x00)

    drv.write_csr(CSR_TIMER0_RELOAD_LO, t_bit & 0xFF)
    drv.write_csr(CSR_TIMER0_RELOAD_HI, (t_bit >> 8) & 0xFF)
    drv.write_csr(CSR_TIMER_SAMPLE_PT, sample_pt & 0xFF)
    drv.write_csr(CSR_TIMER1_RELOAD_LO, t1_nlp & 0xFF)
    drv.write_csr(CSR_TIMER1_RELOAD_HI, (t1_nlp >> 8) & 0xFF)
    drv.write_csr(CSR_DMA_CTRL, DMA_TX)

    drv.write_csr(CSR_CORE_CTRL, 0x01)
    status = drv.query_status()
    print(f"Core running (Status: 0x{status:02X}). Autonomous ~16 ms 10BASE-T NLPs active on Pin 25.")

    if args.beacon_only:
        print("\nBeacon mode active (tie Pin 27 / uio[2] to GND if RD comparator is not attached). Ctrl+C to exit.")
        try:
            while True:
                time.sleep(1.0)
        except KeyboardInterrupt:
            print("\nStopped beacon.")
            return

    # 4-word (128-bit) Manchester TX burst (fills entire 4-word SBB-06 TX FIFO).
    # Note: Valid >=64-byte Wireshark frames require streaming over the parallel RP2350 PICO_HOST_BUS.
    frame_words = [0x55555555, 0xD5555555, 0x55AAF00F, 0xCAFEBABE]

    print(f"\nTransmitting {args.frames} gapless 4-word (128-bit) Manchester burst(s)...")
    for i in range(args.frames):
        # Pause core briefly while preloading all 4 words so they chain back-to-back with zero gap
        drv.write_csr(CSR_CORE_CTRL, 0x00)
        for w in frame_words:
            drv.write_tx_word(w)
        drv.write_csr(CSR_CORE_CTRL, 0x01)
        time.sleep(0.005)
        irq_st = drv.read_csr(CSR_IRQ_STATUS)
        print(f"  [{i + 1}/{args.frames}] Burst complete (IRQ=0x{irq_st:02X}).")
        if i + 1 < args.frames:
            time.sleep(args.interval)

    status = drv.query_status()
    print(f"\nFinal State: Core Status = 0x{status:02X}. NLP link beacon continues on Pin 25.")


if __name__ == "__main__":
    main()
