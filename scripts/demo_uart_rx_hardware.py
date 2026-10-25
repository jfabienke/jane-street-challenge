#!/usr/bin/env python3
"""Hardware demonstration: UART RX through the SBB-06 RX FIFO, and full-duplex
UART, on the Tang Nano 20K FPGA (ROADMAP Workstream 1, item 7).

Wiring (3.3 V logic, common GND):
  loopback (default)  jumper Pin 25 (ext_uio[0], TX) -> Pin 26 (ext_uio[1], RX)
  --tx-port PORT      USB-UART TX (e.g. the Rusty Probe Lite) -> Pin 26; the
                      adapter's RX may stay on Pin 25 to watch the TX side.
Pin 26 has no pull-up (PULL_MODE=NONE in tangnano20k.cst): keep it driven,
or the deserializer turns line noise into frames.

Both timers run 115200 baud (N = 435, F = 69 at 50.143 MHz). The TX side is the
microcode loop of demo_uart_hardware.py; on the RX side the SBB-01
deserializer auto-arms on each start bit and auto-pushes every 8N1 frame
into the RX FIFO. The host reads the RX FIFO with shim command 0x05 and
checks HOST_DREQ (CSR_DMA_CTRL = RX) before every word, the SBB-07 section
2.5 host rule. DREQ reports one direction at a time, so in loopback mode the
host switches CSR_DMA_CTRL between TX and RX for each batch. Batches are at
most 4 bytes, the RX FIFO depth: the SPI path is far slower than the line.
"""
import sys
import time
import argparse

from demo_uart_hardware import (EmulatorDriver, Mux, HostControl, UART_TX_MICROCODE,
                                bring_spi_up, poke, PRD0, PRD1)

CSR_CORE_CTRL, CSR_CORE_STATUS, CSR_DMA_CTRL, CSR_DMA_STATUS = 0x00, 0x01, 0x02, 0x03
CSR_IRQ_STATUS = 0x05
DMA_TX, DMA_RX = 0x01, 0x03          # DMA enable, direction, watermark 00
RX_FIFO_DEPTH = 4


def setup(drv):
    """115200 8N1 on both shifters, TX loop microcode, core running."""
    drv.write_csr(CSR_CORE_CTRL, 0x04)       # RESET
    time.sleep(0.001)
    drv.write_csr(CSR_CORE_CTRL, 0x00)       # HALT
    for base in (0x08, 0x0B):                # Timer 0 (TX) and Timer 1 (RX): N=435, F=69 (50.143 MHz)
        drv.write_csr(base + 0, 435 & 0xFF)
        drv.write_csr(base + 1, (435 >> 8) & 0xFF)
        drv.write_csr(base + 2, 69)
    drv.write_csr(0x10, 0x01)                # CSR_TX_SHIFTER_CTRL: Timer 0 clock, LSB first
    drv.write_csr(0x11, 10)                  # CSR_TX_FRAME_LEN: start + 8 data + stop
    drv.write_csr(0x12, 0x3A)                # CSR_RX_SHIFTER_CTRL: Timer 1, LSB first, auto-arm, auto-push, framing check
    drv.write_csr(0x13, 10)                  # CSR_RX_FRAME_LEN
    drv.write_csr(0x15, 1)                   # CSR_DESER_IN_PIN: uio_in[1] = Pin 26
    drv.write_csr(0x18, 0x00)                # CSR_LINE_MOD_CONFIG: NRZ (disable IrDA/Manchester)
    drv.write_csr(0x19, 0x00)                # CSR_STUFFER_CONFIG: disable stuffer/destuffer
    drv.write_csr(0x30, 0x01)                # CSR_CH0_OUT_SRC: TX serializer
    drv.write_csr(0x31, 0x04)                # CSR_CH0_OE_SRC: 4 = always driven output (idle high)
    drv.write_csr(0x38, 0x00)                # CSR_IO_CROSSBAR_CH0: Pin 25
    for pc, w in enumerate(UART_TX_MICROCODE):
        drv.write_sram_word(pc, w)
    # W1C only clears events the host has read since they fired (SBB-07 2.6)
    drv.read_csr(CSR_IRQ_STATUS)
    drv.write_csr(CSR_IRQ_STATUS, 0xFF)
    drv.write_csr(CSR_CORE_CTRL, 0x01)       # RUN: timers (and so both shifters) run only while the core runs
    time.sleep(0.005)


def drain(drv):
    """Reads every RX word waiting (RX flow control must be on)."""
    words = []
    while True:
        w = drv.try_read_rx_word()
        if w is None:
            return words
        words.append(w)


def read_n(drv, n, timeout_s=0.5):
    """Reads n RX words, waiting for each on HOST_DREQ, or fewer on timeout."""
    words = []
    deadline = time.time() + timeout_s
    while len(words) < n and time.time() < deadline:
        w = drv.try_read_rx_word()
        if w is None:
            time.sleep(0.0005)
            continue
        words.append(w)
    return words


def main():
    ap = argparse.ArgumentParser(description="UART RX / full-duplex hardware demo (SBB-06 RX FIFO)")
    ap.add_argument("--tx-port", default=None,
                    help="serial device whose TX drives Pin 26 (otherwise: Pin 25 -> Pin 26 loopback jumper)")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--message", default="Jane Street RX FIFO loopback 0123456789\r\n")
    ap.add_argument("--no-overflow", action="store_true", help="skip the RX FIFO overflow check")
    args = ap.parse_args()

    print("=" * 70)
    print("  Jane Street Protocol Emulator - UART RX / Full-Duplex Hardware Demo")
    print("=" * 70)
    mux = Mux()
    h = HostControl(mux)
    bring_spi_up(h)
    poke(h, PRD0, (0x27 << 24) | (0x27 << 16) | 0x0303)   # SPI 2.0 MHz, as in demo_uart_hardware.py
    poke(h, PRD1, 0x27)
    drv = EmulatorDriver(h)

    chip_id = drv.read_csr(0x7F)
    if chip_id != 0x53:
        print(f"[FAIL] CSR_CHIP_ID_REV = 0x{chip_id:02X}, expected 0x53")
        sys.exit(1)
    print("[1/4] Chip ID 0x53 verified.")

    setup(drv)
    drv.write_csr(CSR_DMA_CTRL, DMA_RX)
    stale = drain(drv)
    print(f"[2/4] 115200 8N1 on Pin 25 (TX) and Pin 26 (RX), core running; "
          f"discarded {len(stale)} word(s) received before the test.")

    ser = None
    if args.tx_port:
        import serial
        ser = serial.Serial(args.tx_port, args.baud, timeout=0.1)
        mode = f"external UART on {args.tx_port} -> Pin 26"
    else:
        mode = "loopback Pin 25 -> Pin 26"

    def send(batch):
        if ser:
            ser.write(batch)
            ser.flush()
        else:
            drv.write_csr(CSR_DMA_CTRL, DMA_TX)          # DREQ = TX FIFO room
            for b in batch:
                drv.send_uart_char(b)                     # DREQ-paced CMD_TX_FIFO word
            drv.write_csr(CSR_DMA_CTRL, DMA_RX)          # DREQ = RX word waiting

    data = args.message.encode("latin1")
    got = bytearray()
    t0 = time.time()
    for i in range(0, len(data), RX_FIFO_DEPTH):
        batch = data[i:i + RX_FIFO_DEPTH]
        send(batch)
        words = read_n(drv, len(batch))
        bad = [w for w in words if w > 0xFF]
        if bad:
            print(f"[FAIL] RX word(s) wider than a byte: {[hex(w) for w in bad]}")
            sys.exit(1)
        got.extend(words)
        if len(words) != len(batch):
            break
    dt = time.time() - t0
    print(f"[3/4] {mode}: sent {len(data)} bytes, read {len(got)} RX words in {dt:.2f} s.")
    if bytes(got) != data:
        n = next((k for k in range(min(len(got), len(data))) if got[k] != data[k]), min(len(got), len(data)))
        print(f"[FAIL] RX mismatch at byte {n}: sent {data[n:n + 8]!r}, read {bytes(got[n:n + 8])!r}")
        sys.exit(1)
    st = drv.read_csr(CSR_DMA_STATUS)
    if st & 0x78:
        print(f"[FAIL] CSR_DMA_STATUS = 0x{st:02X} after the transfer (want RX occupancy 0, no overrun)")
        sys.exit(1)
    print("      [PASS] every byte received once, in order, intact; RX FIFO empty, no overrun.")

    if not args.no_overflow:
        burst = b"ABCDEF"                                 # 6 frames into a 4-word FIFO, host not reading
        if ser:
            send(burst)
        else:
            drv.write_csr(CSR_DMA_CTRL, DMA_TX)
            for b in burst:
                drv.send_uart_char(b)
            drv.write_csr(CSR_DMA_CTRL, DMA_RX)
        time.sleep(0.01)                                  # 6 frames take about 0.5 ms on the line
        st = drv.read_csr(CSR_DMA_STATUS)
        occ, ovr = (st >> 3) & 0x7, (st >> 6) & 1
        words = drain(drv)
        kept = bytes(w & 0xFF for w in words)
        if occ != 4 or not ovr or kept != burst[:4]:
            print(f"[FAIL] overflow: DMA_STATUS = 0x{st:02X} (RX occupancy {occ}, overrun {ovr}), kept {kept!r}")
            sys.exit(1)
        drv.read_csr(CSR_IRQ_STATUS)                     # read, then acknowledge the error (clears RX overrun)
        drv.write_csr(CSR_IRQ_STATUS, 0x08)
        print(f"      [PASS] overflow: kept the oldest 4 of 6 ({kept!r}), RX overrun flagged and cleared.")

    core = drv.read_csr(CSR_CORE_STATUS)
    dma = drv.read_csr(CSR_DMA_STATUS)
    drv.write_csr(CSR_DMA_CTRL, 0x00)
    if ser:
        ser.close()
    if core != 0x00 or dma & 0xC0:
        print(f"[FAIL] final CSR_CORE_STATUS = 0x{core:02X}, CSR_DMA_STATUS = 0x{dma:02X}")
        sys.exit(1)
    print(f"[4/4] Final CSR_CORE_STATUS = 0x{core:02X}, CSR_DMA_STATUS = 0x{dma:02X}.")
    print("=" * 70)
    print("  UART RX DEMO PASSED")
    print("=" * 70)


if __name__ == "__main__":
    main()
