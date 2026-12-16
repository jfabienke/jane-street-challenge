#!/usr/bin/env python3
"""Hardware Demonstration: USB 1.1 Low-Speed / Full-Speed Packet Engine
on the Sipeed Tang Nano 20K FPGA (frozen Gate G1 bitstream).

Recommended FPGA Clock Profiles (exact 0.000 ppm from Tang Nano 20K 27 MHz crystal):
  - USB Full-Speed (12.000 Mbit/s, usb_fs.hex): make -C fpga CLK_PROFILE=48mhz prog
      48.000 MHz / 4  = 12.000 Mbit/s (0.000 ppm, USB FS spec: +/-0.25%)
  - USB Low-Speed  (1.500  Mbit/s, usb_ls.hex): make -C fpga CLK_PROFILE=24mhz prog
      24.000 MHz / 16 =  1.500 Mbit/s (0.000 ppm, USB LS spec: +/-1.50%)
  - Default 50.143 MHz bitstream:
      LS mode uses T=33 (1.5195 Mbit/s, +1.30%, inside LS +/-1.5% spec) with an
      automatic SRAM EOP timer patch (15->32, 16->33). FS mode at 50.143 MHz
      gives 12.536 Mbit/s (+4.46%, outside FS +/-0.25% spec; scope-only).

Hardware Wiring (Tang Nano 20K Header to Cut-Off USB Cable):
  Pin 26 (ext_uio[1]): USB D+ (Green) via 27 Ohm series resistor
  Pin 25 (ext_uio[0]): USB D- (White) via 27 Ohm series resistor
  3.3V Rail:           1.5 kOhm pull-up to D+ (FS) or D- (LS)
  GND:                 USB GND (Black)
  WARNING:             DO NOT connect USB Red (+5V VBUS)! Clip and insulate.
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

from demo_uart_hardware import EmulatorDriver, bring_spi_up, poke, PRD0, PRD1  # noqa: E402
from host_control import HostControl  # noqa: E402
from mux_program import Mux  # noqa: E402

CSR_CORE_CTRL        = 0x00
CSR_CORE_STATUS      = 0x01
CSR_DMA_CTRL         = 0x02
CSR_IRQ_STATUS       = 0x05
CSR_TIMER0_RELOAD_LO = 0x08
CSR_TIMER0_RELOAD_HI = 0x09
CSR_TIMER1_RELOAD_LO = 0x0B
CSR_TIMER1_RELOAD_HI = 0x0C
CSR_TIMER_SAMPLE_PT  = 0x0E
CSR_CHIP_ID_REV      = 0x7F

DMA_TX = 0x01
DMA_RX = 0x03


def parse_args():
    parser = argparse.ArgumentParser(description="USB 1.1 LS/FS Hardware Transceiver on Tang Nano 20K")
    parser.add_argument("--mode", choices=["ls", "fs"], default="ls",
                        help="USB speed mode: 'ls' (1.5 Mbit/s, default) or 'fs' (12.0 Mbit/s)")
    parser.add_argument("--sys-clk-mhz", type=float, default=None,
                        help="FPGA sys_clk in MHz (default: 24.0 for ls, 48.0 for fs; pass 50.142857 for default bitstream)")
    parser.add_argument("--repeat", type=int, default=1,
                        help="Number of gapless 3-word DATA0 packets to transmit (default: 1)")
    parser.add_argument("--interval", type=float, default=0.5,
                        help="Interval between packets in seconds (default: 0.5s)")
    parser.add_argument("--listen", type=float, default=0.0,
                        help="Optional seconds to poll RX FIFO for incoming USB tokens/packets after TX")
    return parser.parse_args()


def patch_usb_ls_eop_reload(words: list[int], t_bit: int) -> list[int]:
    """Patches usb_ls.pasm lines 56-57 (`csr_write 0x08, 15` and `pace_wait ..., csr_write 0x08, 16`)
    when running at a clock rate other than 24.0 MHz (T != 16) so 2T SE0 + 1T J EOP and
    subsequent packet bit timing match `t_bit`."""
    if t_bit == 16:
        return words
    out = list(words)
    for i, w in enumerate(out):
        if ((w >> 54) & 0x3) == 3 and ((w >> 7) & 1) == 1 and (w & 0x7F) == CSR_TIMER0_RELOAD_LO:
            imm = (w >> 56) & 0xFF
            if imm == 15:
                out[i] = (w & ~(0xFF << 56)) | ((t_bit - 1) << 56)
            elif imm == 16:
                out[i] = (w & ~(0xFF << 56)) | (t_bit << 56)
    return out


def main():
    args = parse_args()
    sys_clk_mhz = args.sys_clk_mhz
    if sys_clk_mhz is None:
        sys_clk_mhz = 24.0 if args.mode == "ls" else 48.0

    nominal_mbps = 1.5 if args.mode == "ls" else 12.0
    spec_tol_pct = 1.5 if args.mode == "ls" else 0.25
    t_bit = max(2, round(sys_clk_mhz / nominal_mbps))
    sample_pt = t_bit // 2
    actual_mbps = sys_clk_mhz / t_bit
    err_pct = (actual_mbps - nominal_mbps) / nominal_mbps * 100.0

    hex_filename = "usb_fs.hex" if args.mode == "fs" else "usb_ls.hex"
    hex_path = REPO_ROOT / "compiler" / "proto-asm" / "examples" / hex_filename
    if not hex_path.exists():
        print(f"Error: {hex_path} not found.")
        sys.exit(1)

    print(f"=== Tang Nano 20K USB {args.mode.upper()} Bring-Up ({hex_filename}) ===")
    print(f"sys_clk={sys_clk_mhz:.6f} MHz | Timer0/Timer1 T={t_bit} (sample_pt={sample_pt}) -> "
          f"{actual_mbps:.4f} Mbit/s ({err_pct:+.3f}%, USB spec +/-{spec_tol_pct:.2f}%)")
    if abs(err_pct) > spec_tol_pct:
        rec = "CLK_PROFILE=48mhz" if args.mode == "fs" else "CLK_PROFILE=24mhz"
        print(f"WARNING: Bit-rate error {err_pct:+.2f}% exceeds USB {args.mode.upper()} +/-{spec_tol_pct:.2f}% spec! "
              f"For real USB host/device interop, build & load: make -C fpga {rec} prog")

    mux = Mux()
    hc = HostControl(mux)
    bring_spi_up(hc)
    # Slow BL616 SPI clock to 2.0 MHz for reliable sampling at 24/48/50 MHz FPGA sys_clk
    poke(hc, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(hc, PRD1, 0x27)
    drv = EmulatorDriver(hc)

    chip_id = drv.read_csr(CSR_CHIP_ID_REV)
    print(f"DUT Silicon Signature: 0x{chip_id:02X} ('{chr(chip_id) if 32 <= chip_id < 127 else '?'}')")
    if chip_id != 0x53:
        raise RuntimeError(f"Expected CSR_CHIP_ID_REV=0x53 ('S'), got 0x{chip_id:02X}")

    drv.reset_to_known_state()

    words = [int(ln.strip(), 16) for ln in hex_path.read_text().splitlines()
             if ln.strip() and not ln.strip().startswith("//")]
    if args.mode == "ls" and t_bit != 16:
        words = patch_usb_ls_eop_reload(words, t_bit)
        print(f"Patched usb_ls EOP reload immediates for T={t_bit} (15->{t_bit - 1}, 16->{t_bit}).")
    for pc, w in enumerate(words):
        drv.write_sram_word(pc, w)
    print(f"Loaded {len(words)} microcode words.")

    # Configure BOTH Timer0 (TX bit clock) and Timer1 (RX CDR deserializer bit clock)
    drv.write_csr(CSR_TIMER0_RELOAD_LO, t_bit & 0xFF)
    drv.write_csr(CSR_TIMER0_RELOAD_HI, (t_bit >> 8) & 0xFF)
    drv.write_csr(CSR_TIMER1_RELOAD_LO, t_bit & 0xFF)
    drv.write_csr(CSR_TIMER1_RELOAD_HI, (t_bit >> 8) & 0xFF)
    drv.write_csr(CSR_TIMER_SAMPLE_PT, sample_pt & 0xFF)
    drv.write_csr(CSR_DMA_CTRL, DMA_TX)

    drv.write_csr(CSR_CORE_CTRL, 0x01)
    status = drv.query_status()
    print(f"Core running (Status: 0x{status:02X}).")

    # 3-word auto-chained DATA0 packet (SYNC 0x80 + PID 0xC3 + 8-byte SETUP GET_DESCRIPTOR + CRC16)
    packet_words = [0x0680C380, 0x00FF0100, 0x947E0008]

    print(f"\nTransmitting {args.repeat} gapless 3-word USB {args.mode.upper()} DATA0 packet(s)...")
    for i in range(args.repeat):
        # Pause core briefly while preloading all 3 words so auto-chain fires gaplessly
        drv.write_csr(CSR_CORE_CTRL, 0x00)
        for w in packet_words:
            drv.write_tx_word(w)
        drv.write_csr(CSR_CORE_CTRL, 0x01)
        time.sleep(0.005)
        print(f"  [{i + 1}/{args.repeat}] Transmitted 3-word DATA0 + 2T SE0 + 1T J EOP.")
        if i + 1 < args.repeat:
            time.sleep(args.interval)

    if args.listen > 0:
        print(f"\nListening on RX FIFO for {args.listen:.1f}s...")
        drv.write_csr(CSR_DMA_CTRL, DMA_RX)
        deadline = time.monotonic() + args.listen
        rx_count = 0
        while time.monotonic() < deadline:
            w = drv.try_read_rx_word()
            if w is not None:
                rx_count += 1
                print(f"  [RX #{rx_count}] 0x{w:08X}")
            else:
                time.sleep(0.01)
        print(f"Captured {rx_count} RX FIFO word(s).")

    status = drv.query_status()
    irq_st = drv.read_csr(CSR_IRQ_STATUS)
    print(f"\nFinal State: Core Status = 0x{status:02X}, IRQ Status = 0x{irq_st:02X}")


if __name__ == "__main__":
    main()
