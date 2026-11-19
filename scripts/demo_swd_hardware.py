#!/usr/bin/env python3
"""Hardware Demonstration: ARM Serial Wire Debug (ADIv6) RP2350 Bring-Up & SWCLK Sweep
for the Jane Street Protocol Emulator on the Tang Nano 20K FPGA.

Target Hardware:
  Host Probe : Sipeed Tang Nano 20K (Gowin GW2AR-LV18, sys_clk = 50.142857 MHz)
  DUT Target : Adafruit Metro RP2350 (Dual Cortex-M33 / Hazard3, ADIv6 SW-DP)
  3-Pin JST-SH Debug Header Wiring (no 3.3V VTarget link):
    Pin 1 (Orange) : SWCLK -> Tang Nano Pin 25 (ext_uio[0], CH1 SPI/SWD Clock)
    Pin 2 (Black)  : GND   -> Tang Nano GND
    Pin 3 (Yellow) : SWDIO -> Tang Nano Pin 26 (ext_uio[1], CH0 BiDi TX/RX)

Follows RP2350 Datasheet Section 3.5.1 (Dormant-to-SWD Wakeup Sequence):
  1. >= 8 SWCLK cycles with SWDIO high (56 cycles)
  2. 31-bit JTAG-to-Dormant-State sequence (0x33BBBBBA, LSB-first)
  3. 8 SWCLK cycles with SWDIO high (0xFF)
  4. 128-bit Selection Alert sequence (0x6209F392, 0x86852D95, 0xE3DDAFE9, 0x19BC0EA2, LSB-first)
  5. 4 SWCLK cycles with SWDIO low + 8-bit SWD Activation Code (0x1A, LSB-first)
  6. >= 50 SWCLK cycles with SWDIO high (56-cycle Line Reset) + 4 idle low cycles
  7. DPIDR Read (0xA5 -> expected 0x4C013477, ACK=3'b001, even parity=1)
  8. Read-only CTRL/STAT Read (0x8D -> expected 0x00000000, ACK=3'b001, even parity=0)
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

TANG_NANO_SCRIPTS = Path("/Users/jvindahl/Development/tang-nano/scripts")
sys.path.insert(0, str(TANG_NANO_SCRIPTS))

from mux_program import Mux
from host_control import HostControl
from demo_uart_hardware import (
    EmulatorDriver, bring_spi_up, poke, peek, raw_frame,
    CONFIG, FIFO0, FIFO1, WDATA, RDATA, BUS_BUSY, PRD0, PRD1
)
import proto_constants as pc

SYS_CLK_HZ       = 27_000_000.0 * 13.0 / 7.0  # 50,142,857.14 Hz
RP2350_DPIDR_EXP = 0x4C013477
SWD_REQ_DPIDR    = 0xA5  # DP Offset 0x0 Read (DPIDR)
SWD_REQ_CTRLSTAT = 0x8D  # DP Offset 0x4 Read (CTRL/STAT, read-only)


def u_csr_write(addr, val):
    return ((val & 0xFF) << 56) | (3 << 54) | (1 << 7) | (addr & 0x7F)


def u_branch_abs(target, cond=pc.COND_ALWAYS):
    return ((target & 0xFF) << 56) | (2 << 54) | (pc.NEXT_BRANCH_ABS << 38) | ((cond & 0xF) << 34)


def u_cmd(shift_load=0, crc_en=0, crc_rst=0, timer0_periodic=0, tx_pop=0, irq=0):
    w = 0
    if shift_load:      w |= (1 << 46)
    if crc_en:          w |= (1 << 45)
    if crc_rst:         w |= (1 << 44)
    if timer0_periodic: w |= (1 << 17) | (0 << 16) | (1 << 14)
    if tx_pop:          w |= (1 << 12)
    if irq:             w |= (1 << 8)
    return w


def flush_engine(drv, reload_t=50, sample_pt=25):
    """Deterministically flushes SBB-01 RX deserializer to RX_IDLE (rx_bit_cnt=0, rx_frame_done=0)
    and drains the SBB-06 RX FIFO before loading a new microcode program.
    """
    drv.write_csr(0x00, 0x04)  # CORE_RESET
    drv.write_csr(0x00, 0x00)  # HALT
    drv.write_csr(0x01, 0xFF)  # Clear sticky error flags
    drv.write_csr(0x08, 4)
    drv.write_csr(0x09, 0)
    drv.write_csr(0x0E, 2)
    for ch in range(4):
        drv.write_csr(0x30 + ch * 2, 0x00)
        drv.write_csr(0x30 + ch * 2 + 1, 0x01)
    drv.write_csr(0x11, 0)
    drv.write_csr(0x13, 1)
    drv.write_csr(0x12, 0x11)  # Timer0 + auto-push clears sticky rx_frame_done
    prog = [
        u_cmd(shift_load=1, timer0_periodic=1),
        u_branch_abs(1, pc.COND_TX_FRAME_BUSY),
        0,
        u_csr_write(0x12, 0x00),
        u_branch_abs(4, pc.COND_ALWAYS),
        0,
    ]
    for addr, w in enumerate(prog):
        drv.write_sram_word(addr, w)
    drv.write_csr(0x00, 0x01)
    time.sleep(0.002)
    drv.write_csr(0x00, 0x04)
    drv.write_csr(0x00, 0x00)
    drv.write_csr(0x12, 0x00)
    drv.write_csr(0x08, reload_t & 0xFF)
    drv.write_csr(0x09, (reload_t >> 8) & 0xFF)
    drv.write_csr(0x0E, sample_pt & 0xFF)
    drv.write_csr(0x02, 0x03)
    for _ in range(8):
        drv.wait_ready()
        if drv.try_read_rx_word() is None:
            break


def build_wakeup_and_swd_program(swdio_pin=1, swclk_pin=0):
    """Builds the RP2350 Section 3.5.1 Dormant-to-SWD wakeup preamble followed by
    the compiler/proto-asm/examples/swd.pasm 46-clock packet transceiver engine.
    """
    prog, labels, fixups = [], {}, []

    def emit(w):
        prog.append(w)

    def label(name):
        labels[name] = len(prog)

    def branch(target_name, cond=pc.COND_ALWAYS):
        fixups.append((len(prog), target_name, cond))
        prog.append(0)
        prog.append(0)

    # 1. RP2350 Dormant-to-SWD Wakeup Preamble (gapless from BSRAM via CRC seed load path)
    emit(u_csr_write(0x20, 31))
    emit(u_csr_write(0x10, 0x11))
    emit(u_csr_write(0x30, 0x01))
    emit(u_csr_write(0x31, 0x04))
    emit(u_csr_write(0x32, 0x05))
    emit(u_csr_write(0x33, 0x04))
    emit(u_csr_write(0x38, swdio_pin))
    emit(u_csr_write(0x39, swclk_pin))
    emit(u_csr_write(0x12, 0x00))

    wakeup_words = [
        (0xFFFFFFFF, 32), (0x00FFFFFF, 24),                                      # 56 high
        (0x33BBBBBA, 31),                                                        # 31b JTAG-to-DS
        (0x000000FF, 8),                                                         # 8 high
        (0x6209F392, 32), (0x86852D95, 32), (0xE3DDAFE9, 32), (0x19BC0EA2, 32),  # 128b Selection Alert
        (0x000001A0, 12),                                                        # 4 low + 0x1A activation
        (0xFFFFFFFF, 32), (0x00FFFFFF, 24),                                      # 56 high Line Reset
        (0x00000000, 4),                                                         # 4 idle low
    ]
    for idx, (w, nbits) in enumerate(wakeup_words):
        emit(u_csr_write(0x25, (w >> 0) & 0xFF))
        emit(u_csr_write(0x26, (w >> 8) & 0xFF))
        emit(u_csr_write(0x27, (w >> 16) & 0xFF))
        emit(u_csr_write(0x28, (w >> 24) & 0xFF))
        emit(u_cmd(crc_rst=1))
        f_len = 0 if nbits == 32 else (nbits & 0x1F)
        emit(u_csr_write(0x11, f_len))
        emit(u_cmd(shift_load=1, timer0_periodic=1))
        label(f"w_busy_{idx}")
        branch(f"w_busy_{idx}", pc.COND_TX_FRAME_BUSY)

    # 2. swd.pasm Transceiver Engine (46 SWCLK cycles on ACK_OK, 13 on WAIT/FAULT)
    emit(u_csr_write(0x10, 0x01))        # CSR_TX_SHIFTER_CTRL = Timer0, LSB-first, TX FIFO
    emit(u_csr_write(0x15, swdio_pin))   # CSR_DESER_IN_PIN = swdio_pin
    emit(u_csr_write(0x20, 0x00))        # CSR_CRC_CONFIG = 1-bit parity (width-1 = 0)
    emit(u_csr_write(0x21, 0x01))        # CSR_CRC_POLY_B0 = 0x01
    emit(u_csr_write(0x25, 0x00))        # CSR_CRC_SEED_B0 = 0x00
    emit(u_csr_write(0x29, 0x00))        # CSR_CRC_EXPECT_B0 = 0x00 (even parity)
    emit(u_csr_write(0x07, swdio_pin))   # CSR_COND_PIN_SEL = swdio_pin

    label("poll_req")
    branch("poll_req", pc.COND_TX_FIFO_EMPTY)

    # Phase 1: 8-bit SWD Request Packet (Cycles 0..7)
    emit(u_csr_write(0x31, 0x02))
    emit(u_csr_write(0x12, 0x00))
    emit(u_csr_write(0x11, 0x08))
    emit(u_cmd(shift_load=1, tx_pop=1, timer0_periodic=1))
    label("wait_req")
    branch("wait_req", pc.COND_TX_FRAME_BUSY)

    # Phase 2: Turnaround + 3-bit Target ACK[2:0] (Cycles 8..10, sampled while SWCLK held low)
    emit(u_csr_write(0x31, 0x01))
    emit(u_csr_write(0x11, 0x01))
    emit(u_cmd(shift_load=1, timer0_periodic=1))  # Cycle 8: posedge 8 launches ACK[0]
    label("wait_ack0")
    branch("wait_ack0", pc.COND_TX_FRAME_BUSY)
    branch("ack0_zero", pc.COND_PIN_LOW)

    emit(u_cmd(shift_load=1, timer0_periodic=1))  # Cycle 9: posedge 9 launches ACK[1]
    label("wait_ack1_ok")
    branch("wait_ack1_ok", pc.COND_TX_FRAME_BUSY)
    branch("ack1_err", pc.COND_PIN_HIGH)

    emit(u_cmd(shift_load=1, timer0_periodic=1))  # Cycle 10: posedge 10 launches ACK[2]
    label("wait_ack2_ok")
    branch("wait_ack2_ok", pc.COND_TX_FRAME_BUSY)
    branch("ack_err_tail", pc.COND_PIN_HIGH)

    # Phase 3: ACK == 3'b001 (ACK_OK) -> 32-bit RDATA (Cycles 11..42, auto-pushed + CRC-1 stepped)
    emit(u_csr_write(0x11, 0x00))
    emit(u_csr_write(0x13, 0x00))
    emit(u_csr_write(0x12, 0x51))
    emit(u_cmd(crc_rst=1, shift_load=1, timer0_periodic=1))
    label("wait_rdata")
    branch("wait_rdata", pc.COND_TX_FRAME_BUSY)

    # Phase 4: Clock 33rd Parity Bit (Cycle 43), sample into 1-bit Galois CRC, then 2 trailing Trn/Idle cycles
    emit(u_csr_write(0x12, 0x00))
    emit(u_csr_write(0x11, 0x01))
    emit(u_cmd(shift_load=1, timer0_periodic=1))
    label("wait_par")
    branch("wait_par", pc.COND_TX_FRAME_BUSY)
    emit(u_cmd(crc_en=1))
    emit(u_csr_write(0x11, 0x02))
    emit(u_cmd(shift_load=1, timer0_periodic=1))
    label("wait_tail")
    branch("wait_tail", pc.COND_TX_FRAME_BUSY)
    emit(u_csr_write(0x31, 0x02))
    emit(u_csr_write(0x1F, 0x01))
    emit(u_cmd(irq=1))
    branch("poll_req", pc.COND_ALWAYS)

    # Non-OK ACK paths (13 total cycles)
    label("ack0_zero")
    emit(u_cmd(shift_load=1, timer0_periodic=1))
    label("wait_ack1_z")
    branch("wait_ack1_z", pc.COND_TX_FRAME_BUSY)
    branch("ack1_hi", pc.COND_PIN_HIGH)

    emit(u_cmd(shift_load=1, timer0_periodic=1))
    label("wait_ack2_f")
    branch("wait_ack2_f", pc.COND_TX_FRAME_BUSY)
    branch("ack2_fault", pc.COND_PIN_HIGH)

    label("ack_err_tail")
    emit(u_csr_write(0x11, 0x02))
    emit(u_cmd(shift_load=1, timer0_periodic=1))
    label("wait_trn_err")
    branch("wait_trn_err", pc.COND_TX_FRAME_BUSY)
    emit(u_csr_write(0x31, 0x02))
    emit(u_csr_write(0x1F, 0x07))
    emit(u_cmd(irq=1))
    branch("poll_req", pc.COND_ALWAYS)

    label("ack1_err")
    emit(u_cmd(shift_load=1, timer0_periodic=1))
    label("wait_ack2_e")
    branch("wait_ack2_e", pc.COND_TX_FRAME_BUSY)
    branch("ack_err_tail", pc.COND_ALWAYS)

    label("ack1_hi")
    emit(u_cmd(shift_load=1, timer0_periodic=1))
    label("wait_ack2_w")
    branch("wait_ack2_w", pc.COND_TX_FRAME_BUSY)
    branch("ack_err_tail", pc.COND_PIN_HIGH)
    emit(u_csr_write(0x11, 0x02))
    emit(u_cmd(shift_load=1, timer0_periodic=1))
    label("wait_trn_wait")
    branch("wait_trn_wait", pc.COND_TX_FRAME_BUSY)
    emit(u_csr_write(0x31, 0x02))
    emit(u_csr_write(0x1F, 0x02))
    emit(u_cmd(irq=1))
    branch("poll_req", pc.COND_ALWAYS)

    label("ack2_fault")
    emit(u_csr_write(0x11, 0x02))
    emit(u_cmd(shift_load=1, timer0_periodic=1))
    label("wait_trn_fault")
    branch("wait_trn_fault", pc.COND_TX_FRAME_BUSY)
    emit(u_csr_write(0x31, 0x02))
    emit(u_csr_write(0x1F, 0x04))
    emit(u_cmd(irq=1))
    branch("poll_req", pc.COND_ALWAYS)

    for idx, name, cond in fixups:
        prog[idx] = u_branch_abs(labels[name], cond)
    return prog


def swd_read_register(drv, req_byte):
    """Executes one read-only SWD transaction through the swd.pasm engine and returns
    (ack_code, rdata, crc_valid, status_word).
    """
    drv.write_csr(0x02, 0x01)
    drv.write_tx_word(req_byte)
    drv.write_csr(0x02, 0x03)
    drv.wait_ready()
    w0 = drv.try_read_rx_word()
    drv.wait_ready()
    w1 = drv.try_read_rx_word()
    if w0 is None:
        return (0x00, None, False, 0)
    if w1 is None:
        # Non-OK ACK pushed only the tagged status word
        status = w0
        return ((status >> 24) & 0xFF, None, False, status)
    rdata = w0
    status = w1
    ack_code = (status >> 24) & 0xFF
    crc_valid = bool((status >> 14) & 1)
    return (ack_code, rdata, crc_valid, status)


def main():
    parser = argparse.ArgumentParser(
        description="Live Hardware ARM SWD (ADIv6) RP2350 Bring-Up & SWCLK Demo"
    )
    parser.add_argument("--reload-t", type=int, default=50,
                        help="Timer0 reload T in sys_clk cycles (default: 50 -> 1.002857 MHz)")
    parser.add_argument("--sample-pt", type=int, default=None,
                        help="Timer0 sample point in sys_clk cycles (default: T // 2)")
    parser.add_argument("--swdio-pin", type=int, default=1,
                        help="ext_uio index for SWDIO (default: 1 = Pin 26 Yellow)")
    parser.add_argument("--swclk-pin", type=int, default=0,
                        help="ext_uio index for SWCLK (default: 0 = Pin 25 Orange)")
    args = parser.parse_args()

    reload_t = args.reload_t
    sample_pt = args.sample_pt if args.sample_pt is not None else (reload_t // 2)
    swclk_mhz = (SYS_CLK_HZ / reload_t) / 1e6

    print("=" * 74)
    print("  Jane Street Protocol Emulator - ARM SWD (ADIv6) RP2350 Hardware Demo")
    print("=" * 74)

    mux = Mux()
    h = HostControl(mux)
    bring_spi_up(h)
    poke(h, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)
    poke(h, PRD1, 0x27)
    drv = EmulatorDriver(h)

    chip_id = drv.read_csr(0x7F)
    print(f"  Chip ID (0x7F) : 0x{chip_id:02X} ('{chr(chip_id) if 32 <= chip_id < 127 else '?'}')")
    print(f"  SWCLK Rate     : {swclk_mhz:.6f} MHz (T={reload_t}, sample_pt={sample_pt}, sys_clk={SYS_CLK_HZ/1e6:.6f} MHz)")
    print(f"  Pin Mapping    : SWCLK=ext_uio[{args.swclk_pin}] (Pin {25+args.swclk_pin}), SWDIO=ext_uio[{args.swdio_pin}] (Pin {25+args.swdio_pin})")

    flush_engine(drv, reload_t=reload_t, sample_pt=sample_pt)
    prog = build_wakeup_and_swd_program(swdio_pin=args.swdio_pin, swclk_pin=args.swclk_pin)
    for addr, w in enumerate(prog):
        drv.write_sram_word(addr, w)
    drv.write_csr(0x00, 0x01)
    time.sleep(0.005)

    ack1, dpidr, par1, st1 = swd_read_register(drv, SWD_REQ_DPIDR)
    ack2, ctrl_stat, par2, st2 = swd_read_register(drv, SWD_REQ_CTRLSTAT)
    drv.write_csr(0x00, 0x00)
    mux.close()

    dpidr_str = f"0x{dpidr:08X}" if dpidr is not None else "None"
    ctrl_str = f"0x{ctrl_stat:08X}" if ctrl_stat is not None else "None"
    print(f"\n  [1] DPIDR Read (0xA5)     : ACK=0x{ack1:02X}, DPIDR={dpidr_str} (expected 0x{RP2350_DPIDR_EXP:08X}), parity_ok={par1}, status=0x{st1:08X}")
    print(f"  [2] CTRL/STAT Read (0x8D) : ACK=0x{ack2:02X}, CTRL/STAT={ctrl_str}, parity_ok={par2}, status=0x{st2:08X}")

    ok = (ack1 == 0x01 and dpidr == RP2350_DPIDR_EXP and par1 and ack2 == 0x01 and par2)
    print(f"\n  Result: {'PASS' if ok else 'FAIL'}")
    print("=" * 74)
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
