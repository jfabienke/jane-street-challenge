#!/usr/bin/env python3
"""Hardware Demonstration: Live Arm SWD (ADIv6) AHB5 MEM-AP Write, Independent
Target Verification, SWD Readback, and Restoration on Adafruit Metro RP2350
using the frozen Gate G1 Protocol Emulator on the Tang Nano 20K FPGA.

Target Hardware:
  Host Probe : Sipeed Tang Nano 20K (Gowin GW2AR-LV18, sys_clk = 50.142857 MHz)
               running frozen Gate G1 bitstream (fpga/build/proto_emu_tangnano20k.fs)
               and committed compiler/proto-asm/examples/swd_rw.hex (zero RTL edits)
  DUT Target : Adafruit Metro RP2350 running firmware/swd-target-rp2350
               (reserves SWD_SCRATCH @ 0x20000000 = 0xCAFEBABE,
                SWD_SCRATCH_MAGIC @ 0x20000004 = 0x53574431, reported over USB CDC)
  Wiring     : Pin 25 (ext_uio[0]) -> SWCLK, Pin 26 (ext_uio[1]) -> SWDIO, GND -> GND
  Scope      : Optional Rigol MHO954 (CH1 = SWCLK, CH2 = SWDIO)

Sequence:
  1. Independent target read via USB CDC -> confirms initial 0xCAFEBABE.
  2. RP2350 Dormant-to-SWD wakeup + load committed swd_rw.hex.
  3. DPIDR (0x4C013477), DP ABORT (0x1E), DP CTRL/STAT power-up (0x50000000 -> 0xF0000000).
  4. ADIv6 Core 0 AHB5 MEM-AP IDR (0x34770008), CSW (0x22000012), SYSINFO_CHIP_ID (0x20004927).
  5. SWD AP read of SWD_SCRATCH_MAGIC (0x53574431) and initial SWD_SCRATCH (0xCAFEBABE).
  6. SWD AP write of SWD_SCRATCH <- 0x1337C0DF (odd parity = 1) with optional MHO954
     CH1 (SWCLK) + CH2 (SWDIO) contiguous 54-clock capture & wire-level decode.
  7. Independent target read via USB CDC -> confirms Core 0 observes 0x1337C0DF.
  8. SWD AP readback -> confirms 0x1337C0DF (parity_ok = True).
  9. SWD AP restoration write <- 0xCAFEBABE (even parity = 0).
 10. Independent target read via USB CDC + SWD AP readback -> confirms 0xCAFEBABE restored.
"""

import argparse
import csv
import json
import os
import re
import select
import subprocess
import sys
import termios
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

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "scripts"))
sys.path.insert(0, "/Users/jvindahl/Development/tang-nano/scripts")

from demo_swd_hardware import (  # noqa: E402
    EmulatorDriver,
    HostControl,
    Mux,
    SWD_REQ_DPIDR,
    SYS_CLK_HZ,
    bring_spi_up,
    build_wakeup_and_swd_program,
    flush_engine,
    swd_read_register,
)

RP2350_DPIDR_EXP = 0x4C013477
RP2350_AP0_IDR_EXP = 0x34770008
RP2350_SYSINFO_CHIP_ID_ADDR = 0x40000000
RP2350_SYSINFO_CHIP_ID_EXP = 0x20004927  # RP2350 A2 (JEDEC 0x927, PART 0x0004, REV 2)

SWD_SCRATCH_MAGIC_EXP = 0x53574431
SWD_TEST_WRITE_VAL = 0x1337C0DF  # popcount=17 -> odd parity=1
SWD_RESTORE_VAL = 0xCAFEBABE     # popcount=22 -> even parity=0

RIGOL_BIN = "/Users/jvindahl/Development/rigol/target/release/rigol"


def swd_req(apndp: int, rnw: int, addr: int) -> int:
    a2 = (addr >> 2) & 1
    a3 = (addr >> 3) & 1
    par = apndp ^ rnw ^ a2 ^ a3
    return 0x81 | (apndp << 1) | (rnw << 2) | (a2 << 3) | (a3 << 4) | (par << 5)


def load_swd_rw_hex(swdio_pin: int = 1, swclk_pin: int = 0) -> list[int]:
    """Loads committed compiler/proto-asm/examples/swd_rw.hex and remaps pin CSRs
    for the Tang Nano 20K JST-SH debug header wiring (Pin 25=SWCLK=uio[0], Pin 26=SWDIO=uio[1]).
    """
    hex_path = REPO_ROOT / "compiler/proto-asm/examples/swd_rw.hex"
    words = []
    for line in hex_path.read_text().splitlines():
        s = line.strip()
        if not s or s.startswith("//"):
            continue
        w = int(s, 16)
        if ((w >> 54) & 0x3) == 3 and ((w >> 7) & 1) == 1:
            addr = w & 0x7F
            imm = (w >> 56) & 0xFF
            if addr == 0x15 and imm == 0:
                w = (w & ~(0xFF << 56)) | (swdio_pin << 56)
            elif addr == 0x38 and imm == 0:
                w = (w & ~(0xFF << 56)) | (swdio_pin << 56)
            elif addr == 0x39 and imm == 1:
                w = (w & ~(0xFF << 56)) | (swclk_pin << 56)
            elif addr == 0x07 and imm == 0:
                w = (w & ~(0xFF << 56)) | (swdio_pin << 56)
        words.append(w)
    return words


def query_target_cdc(port: str) -> dict:
    """Independently queries the RP2350 target firmware over USB CDC-ACM."""
    fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    try:
        attrs = termios.tcgetattr(fd)
        attrs[3] &= ~(termios.ECHO | termios.ICANON | termios.ISIG)
        attrs[0] &= ~(termios.ICRNL | termios.IXON)
        termios.tcsetattr(fd, termios.TCSANOW, attrs)
        # Drain any stale bytes
        while select.select([fd], [], [], 0.02)[0]:
            os.read(fd, 512)
        os.write(fd, b"READ\n")
        buf = b""
        deadline = time.monotonic() + 1.0
        while time.monotonic() < deadline:
            if select.select([fd], [], [], 0.05)[0]:
                buf += os.read(fd, 512)
                if b"\n" in buf:
                    break
        line = buf.decode(errors="replace").strip()
        m = re.search(
            r"SWD_TARGET addr=0x([0-9A-Fa-f]+) val=0x([0-9A-Fa-f]+) "
            r"magic_addr=0x([0-9A-Fa-f]+) magic=0x([0-9A-Fa-f]+)",
            line,
        )
        if not m:
            raise RuntimeError(f"Unexpected CDC reply from {port}: {line!r}")
        return {
            "raw": line,
            "addr": int(m.group(1), 16),
            "val": int(m.group(2), 16),
            "magic_addr": int(m.group(3), 16),
            "magic": int(m.group(4), 16),
        }
    finally:
        os.close(fd)


class SwdRwSession:
    def __init__(self, drv: EmulatorDriver):
        self.drv = drv

    def read_reg(self, apndp: int, addr: int):
        self.drv.write_csr(0x07, 0x20)  # host_flag0 = 0 (SWD Read)
        return swd_read_register(self.drv, swd_req(apndp, 1, addr))

    def write_reg(self, apndp: int, addr: int, val: int, pre_arm_hook=None):
        """Executes a 54-clock SWD Write. If pre_arm_hook is provided, pauses the
        protocol core at poll_req, preloads both REQ and WDATA into the 4-word
        TX FIFO, invokes pre_arm_hook() (e.g. to arm a single-shot scope trigger),
        and unpauses the core so all 54 SWCLK cycles execute back-to-back with
        zero host-bus stall."""
        req = swd_req(apndp, 0, addr)
        if pre_arm_hook is not None:
            self.drv.write_csr(0x00, 0x00)  # Pause core at poll_req
            self.drv.write_csr(0x07, 0x60)  # host_flag0 = 1 (SWD Write)
            self.drv.write_csr(0x02, 0x01)
            self.drv.write_tx_word(req)
            self.drv.write_tx_word(val & 0xFFFFFFFF)
            pre_arm_hook()
            self.drv.write_csr(0x00, 0x01)  # Unpause -> contiguous 54-clock burst!
            self.drv.write_csr(0x02, 0x03)
            self.drv.wait_ready()
            st = self.drv.try_read_rx_word()
        else:
            self.drv.write_csr(0x07, 0x60)
            self.drv.write_csr(0x02, 0x01)
            self.drv.write_tx_word(req)
            self.drv.write_tx_word(val & 0xFFFFFFFF)
            self.drv.write_csr(0x02, 0x03)
            self.drv.wait_ready()
            st = self.drv.try_read_rx_word()
        ack = (st >> 24) & 0xFF if st is not None else 0
        if ack != 0x11:
            raise RuntimeError(
                f"SWD write failed (apndp={apndp}, addr=0x{addr:X}, val=0x{val:08X}): "
                f"ack=0x{ack:02X}, st=0x{st or 0:08X}"
            )
        return ack, st

    def mem_read32(self, addr: int) -> tuple[int, bool]:
        self.write_reg(1, 0x4, addr)
        ack1, _, p1, _ = self.read_reg(1, 0xC)  # Posted AP DRW read
        ack2, val, p2, _ = self.read_reg(0, 0xC)  # DP RDBUFF
        if ack1 != 0x01 or ack2 != 0x01 or not p1 or not p2:
            raise RuntimeError(
                f"MEM-AP read32(0x{addr:08X}) failed: ack1=0x{ack1:02X} p1={p1} "
                f"ack2=0x{ack2:02X} p2={p2}"
            )
        return val, (p1 and p2)

    def mem_write32(self, addr: int, val: int, pre_arm_hook=None):
        self.write_reg(1, 0x4, addr)
        return self.write_reg(1, 0xC, val, pre_arm_hook=pre_arm_hook)


def rigol_cmd(scope_addr: str, *args: str) -> str:
    cmd = [RIGOL_BIN, "--allow-risk", "configure", "mho954", args[0], "--address", scope_addr, *args[1:]]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"rigol {args[0]} failed: {res.stderr.strip()}")
    return res.stdout.strip()


def decode_swd_write_csv(ch1_csv: Path, ch2_csv: Path, min_edge_sep_s: float = 0.35e-6) -> dict:
    """Independently decodes an SWD Write packet from captured MHO954 CH1 (SWCLK)
    and CH2 (SWDIO) waveform CSVs."""
    def load(p: Path):
        t, v = [], []
        with p.open() as f:
            r = csv.reader(f)
            next(r)
            for row in r:
                t.append(float(row[1]))
                v.append(float(row[2]))
        return t, v

    t1, v1 = load(ch1_csv)
    t2, v2 = load(ch2_csv)
    assert len(v1) == len(v2) and len(v1) > 100

    clk_lo, clk_hi = min(v1), max(v1)
    dio_lo, dio_hi = min(v2), max(v2)
    clk_thr = 0.5 * (clk_lo + clk_hi)
    dio_thr = 0.5 * (dio_lo + dio_hi)

    # Detect debounced SWCLK rising edges
    edges = []
    for i in range(1, len(v1)):
        if v1[i - 1] < clk_thr and v1[i] >= clk_thr:
            if not edges or (t1[i] - t1[edges[-1]]) > min_edge_sep_s:
                edges.append(i)

    # Sample SWDIO at each SWCLK rising edge
    bits = [1 if v2[idx] >= dio_thr else 0 for idx in edges]
    req = sum((bits[i] << i) for i in range(min(8, len(bits))))
    ack_bits = bits[9:12] if len(bits) >= 12 else []
    ack_val = sum((b << i) for i, b in enumerate(ack_bits))
    wdata = sum((bits[13 + i] << i) for i in range(32)) if len(bits) >= 45 else 0
    wpar = bits[45] if len(bits) >= 46 else None
    idle_bits = bits[46:] if len(bits) > 46 else []

    periods = [t1[edges[i + 1]] - t1[edges[i]] for i in range(len(edges) - 1)]
    avg_freq_hz = (1.0 / (sum(periods) / len(periods))) if periods else 0.0
    total_dur_us = (t1[edges[-1]] - t1[edges[0]]) * 1e6 if len(edges) >= 2 else 0.0

    return {
        "samples": len(v1),
        "swclk_edges": len(edges),
        "swclk_v_min": round(clk_lo, 4),
        "swclk_v_max": round(clk_hi, 4),
        "swclk_vpp": round(clk_hi - clk_lo, 4),
        "swdio_v_min": round(dio_lo, 4),
        "swdio_v_max": round(dio_hi, 4),
        "swdio_vpp": round(dio_hi - dio_lo, 4),
        "swclk_avg_hz": round(avg_freq_hz, 2),
        "burst_duration_us": round(total_dur_us, 3),
        "req_hex": f"0x{req:02X}",
        "ack_bits_lsb": ack_bits,
        "ack_val": ack_val,
        "wdata_hex": f"0x{wdata:08X}",
        "wpar": wpar,
        "wpar_expected": bin(wdata).count("1") & 1,
        "wpar_ok": (wpar == (bin(wdata).count("1") & 1)),
        "idle_bits": idle_bits,
        "all_idle_low": (len(idle_bits) == 8 and all(b == 0 for b in idle_bits)),
    }


def main():
    ap = argparse.ArgumentParser(description="Live Arm SWD ADIv6 MEM-AP Write/Readback/Restore Demo")
    ap.add_argument("--cdc-port", default="/dev/cu.usbmodem4101", help="Metro RP2350 USB CDC port")
    ap.add_argument("--reload-t", type=int, default=50, help="Timer0 reload ticks (50 -> 1.003 MHz SWCLK)")
    ap.add_argument("--scope-addr", default=None, help="Rigol MHO954 SCPI TCP address (e.g. 192.168.25.32:5555)")
    ap.add_argument("--capture-prefix", default="docs/hardware/scope_captures/swd_rp2350_ap_write",
                    help="Output path prefix for scope PNG/CSV/JSON artifacts")
    args = ap.parse_args()

    swclk_hz = SYS_CLK_HZ / args.reload_t
    sample_pt = max(1, args.reload_t // 2 - 1)

    print("==========================================================================")
    print("  Arm SWD ADIv6 MEM-AP Write / Readback / Restoration on Metro RP2350")
    print(f"  Frozen Gate G1 FPGA (50.143 MHz) | swd_rw.hex | SWCLK={swclk_hz/1e6:.3f} MHz")
    print("==========================================================================")

    # Step 1: Independent target pre-check via USB CDC
    cdc0 = query_target_cdc(args.cdc_port)
    print(f"[1] Target CDC (before)  : {cdc0['raw']}")
    assert cdc0["magic"] == SWD_SCRATCH_MAGIC_EXP, f"Bad target magic: {cdc0}"
    orig_val = cdc0["val"]
    scratch_addr = cdc0["addr"]
    magic_addr = cdc0["magic_addr"]

    # Step 2: Connect Tang Nano 20K, wake RP2350 SW-DP, and load committed swd_rw.hex
    mux = Mux()
    hc = HostControl(mux)
    bring_spi_up(hc)
    drv = EmulatorDriver(hc)

    flush_engine(drv, reload_t=args.reload_t, sample_pt=sample_pt)
    for pc_addr, w in enumerate(build_wakeup_and_swd_program(swdio_pin=1, swclk_pin=0)):
        drv.write_sram_word(pc_addr, w)
    drv.write_csr(0x00, 0x01)
    time.sleep(0.01)
    ack_w, dpidr_w, par_w, _ = swd_read_register(drv, SWD_REQ_DPIDR)
    assert ack_w == 0x01 and dpidr_w == RP2350_DPIDR_EXP and par_w
    print(f"[2] Dormant-to-SWD Wakeup: DPIDR=0x{dpidr_w:08X} (ACK=0x{ack_w:02X}, par_ok={par_w})")

    flush_engine(drv, reload_t=args.reload_t, sample_pt=sample_pt)
    swd_rw_prog = load_swd_rw_hex(swdio_pin=1, swclk_pin=0)
    for pc_addr, w in enumerate(swd_rw_prog):
        drv.write_sram_word(pc_addr, w)
    drv.write_csr(0x00, 0x01)
    time.sleep(0.01)
    swd = SwdRwSession(drv)

    # Step 3: DP bring-up and ADIv6 Core 0 AHB5 MEM-AP identification
    ack, dpidr, par, _ = swd.read_reg(0, 0x0)
    assert ack == 0x01 and dpidr == RP2350_DPIDR_EXP and par
    swd.write_reg(0, 0x0, 0x0000001E)  # DP ABORT clear sticky flags
    swd.write_reg(0, 0x4, 0x50000000)  # DP CTRL/STAT: CDBGPWRUPREQ | CSYSPWRUPREQ
    time.sleep(0.01)
    ack, ctrl_stat, par, _ = swd.read_reg(0, 0x4)
    assert ack == 0x01 and par and (ctrl_stat & 0xF0000000) == 0xF0000000
    print(f"[3] DP Power-Up          : CTRL/STAT=0x{ctrl_stat:08X} (CDBGPWRUPACK|CSYSPWRUPACK)")

    swd.write_reg(0, 0x8, 0x00002DF0)  # Core 0 AHB5 MEM-AP IDR bank
    ack1, _, p1, _ = swd.read_reg(1, 0xC)
    ack2, ap0_idr, p2, _ = swd.read_reg(0, 0xC)
    assert ack1 == 0x01 and ack2 == 0x01 and p1 and p2 and ap0_idr == RP2350_AP0_IDR_EXP
    print(f"[4] Core 0 AHB5 MEM-AP   : AP0_IDR=0x{ap0_idr:08X} (par_ok=True)")

    swd.write_reg(0, 0x8, 0x00002D00)  # Core 0 AHB5 MEM-AP CSW/TAR/DRW bank
    swd.write_reg(1, 0x0, 0x22000012)  # CSW: 32-bit Secure Data Privileged, auto-inc off
    chip_id, _ = swd.mem_read32(RP2350_SYSINFO_CHIP_ID_ADDR)
    assert chip_id == RP2350_SYSINFO_CHIP_ID_EXP, f"Unexpected CHIP_ID: 0x{chip_id:08X}"
    print(f"[5] RP2350 SYSINFO       : CHIP_ID=0x{chip_id:08X} (RP2350 A2 silicon)")

    # Step 4: Verify target SRAM magic & initial scratch value over SWD
    swd_magic, _ = swd.mem_read32(magic_addr)
    swd_before, _ = swd.mem_read32(scratch_addr)
    assert swd_magic == SWD_SCRATCH_MAGIC_EXP and swd_before == orig_val
    if orig_val == SWD_TEST_WRITE_VAL:
        swd.mem_write32(scratch_addr, SWD_RESTORE_VAL)
        orig_val = SWD_RESTORE_VAL
        cdc0 = query_target_cdc(args.cdc_port)
        swd_before, _ = swd.mem_read32(scratch_addr)
        assert cdc0["val"] == SWD_RESTORE_VAL and swd_before == SWD_RESTORE_VAL
    print(f"[6] SWD AP Read (before) : [0x{scratch_addr:08X}]=0x{swd_before:08X}, "
          f"[0x{magic_addr:08X}]=0x{swd_magic:08X}")

    # Step 5: Live SWD AP Write (0xCAFEBABE -> 0x1337C0DF) with optional MHO954 CH1/CH2 capture
    scope_summary = None
    pre_arm = None
    if args.scope_addr:
        prefix = (REPO_ROOT / args.capture_prefix) if not Path(args.capture_prefix).is_absolute() else Path(args.capture_prefix)
        prefix.parent.mkdir(parents=True, exist_ok=True)
        for ext in [".png", ".csv", "_ch1.bin", "_ch1.bin.json", "_ch1.csv", "_ch2.bin", "_ch2.bin.json", "_ch2.csv", ".json"]:
            p = Path(f"{prefix}{ext}")
            if p.exists():
                p.unlink()

        # Frame 54 contiguous SWCLK clocks (~54 us at 1 MHz) across 10x10us=100us screen
        bit_s = args.reload_t / SYS_CLK_HZ
        burst_s = 54 * bit_s
        scale_s = 10e-6 if burst_s <= 75e-6 else 20e-6
        offset_s = 0.45 * burst_s

        def _arm_scope():
            # Configure and arm AFTER AP0_TAR has completed and while CORE_CTRL=0
            # holds REQ (0x9B) + WDATA (0x1337C0DF) preloaded in the TX FIFO.
            rigol_cmd(args.scope_addr, "configure-channel", "--channel", "1", "--enabled", "true",
                      "--coupling", "dc", "--probe-ratio", "10", "--scale-v-per-div", "2.0",
                      "--offset-v=0.0", "--bandwidth-limit", "mhz20",
                      "--label", "SWCLK", "--label-visible", "true")
            rigol_cmd(args.scope_addr, "configure-channel", "--channel", "2", "--enabled", "true",
                      "--coupling", "dc", "--probe-ratio", "10", "--scale-v-per-div", "2.0",
                      "--offset-v=-5.5", "--bandwidth-limit", "mhz20",
                      "--label", "SWDIO", "--label-visible", "true")
            rigol_cmd(args.scope_addr, "configure-timebase",
                      "--scale-s-per-div", f"{scale_s:.6g}", "--offset-s", f"{offset_s:.6g}")
            rigol_cmd(args.scope_addr, "configure-edge-trigger",
                      "--source", "CH2", "--coupling", "dc", "--slope", "rising",
                      "--level", "1.5", "--sweep", "single", "--holdoff-s", "16e-9", "--noise-reject", "false")
            rigol_cmd(args.scope_addr, "single")
            time.sleep(0.35)

        pre_arm = _arm_scope

    ack_wr, st_wr = swd.mem_write32(scratch_addr, SWD_TEST_WRITE_VAL, pre_arm_hook=pre_arm)
    print(f"[7] SWD AP Write (DRW)   : [0x{scratch_addr:08X}] <- 0x{SWD_TEST_WRITE_VAL:08X} "
          f"(par=1, ack=0x{ack_wr:02X}, st=0x{st_wr:08X})")

    if args.scope_addr:
        time.sleep(0.35)
        png_path = Path(f"{prefix}.png")
        ch1_bin = Path(f"{prefix}_ch1.bin")
        ch1_csv = Path(f"{prefix}_ch1.csv")
        ch2_bin = Path(f"{prefix}_ch2.bin")
        ch2_csv = Path(f"{prefix}_ch2.csv")
        rigol_cmd(args.scope_addr, "screenshot", "--output", str(png_path))
        rigol_cmd(args.scope_addr, "waveform", "--channel", "1", "--mode", "raw",
                  "--start", "1", "--stop", "100000", "--output", str(ch1_bin), "--csv-output", str(ch1_csv))
        rigol_cmd(args.scope_addr, "waveform", "--channel", "2", "--mode", "raw",
                  "--start", "1", "--stop", "100000", "--output", str(ch2_bin), "--csv-output", str(ch2_csv))
        scope_summary = decode_swd_write_csv(ch1_csv, ch2_csv)
        # Merge into one portable combined CSV (10 ns/pt, 10,000 pts across 100 us = 100 samples/SWCLK)
        combined_csv = Path(f"{prefix}.csv")
        with ch1_csv.open() as f1, ch2_csv.open() as f2, combined_csv.open("w", newline="") as fo:
            r1, r2 = csv.reader(f1), csv.reader(f2)
            next(r1)
            next(r2)
            w = csv.writer(fo)
            w.writerow(["time_s", "ch1_v", "ch2_v"])
            for idx, (row1, row2) in enumerate(zip(r1, r2)):
                if idx % 10 == 0:
                    w.writerow([f"{float(row1[1]):.10e}", f"{float(row1[2]):.5f}", f"{float(row2[2]):.5f}"])
        # Remove temporary raw binary/sidecar/per-channel files (keep portable PNG + combined CSV + JSON)
        for tmp in [ch1_bin, ch2_bin, ch1_csv, ch2_csv, Path(f"{ch1_bin}.json"), Path(f"{ch2_bin}.json")]:
            if tmp.exists():
                tmp.unlink()
        print(f"    MHO954 CH1/CH2 Decode: edges={scope_summary['swclk_edges']}, "
              f"req={scope_summary['req_hex']}, ack={scope_summary['ack_bits_lsb']}, "
              f"wdata={scope_summary['wdata_hex']}, par={scope_summary['wpar']} "
              f"(ok={scope_summary['wpar_ok']}), idle_8_low={scope_summary['all_idle_low']}, "
              f"f_swclk={scope_summary['swclk_avg_hz']/1e6:.3f} MHz")
        exp_req_hex = f"0x{swd_req(1, 0, 0xC):02X}"
        assert scope_summary["swclk_edges"] == 54, f"Expected 54 SWCLK edges: {scope_summary}"
        assert scope_summary["req_hex"] == exp_req_hex, f"Expected AP Write DRW {exp_req_hex}: {scope_summary}"
        assert scope_summary["ack_val"] == 1, f"Expected ACK=001: {scope_summary}"
        assert scope_summary["wdata_hex"] == f"0x{SWD_TEST_WRITE_VAL:08X}", f"WDATA mismatch: {scope_summary}"
        assert scope_summary["wpar_ok"] and scope_summary["all_idle_low"], f"Parity/idle check failed: {scope_summary}"

    # Step 6: Independent target verification over USB CDC (Core 0 observes new value!)
    cdc1 = query_target_cdc(args.cdc_port)
    print(f"[8] Target CDC (written) : {cdc1['raw']}")
    assert cdc1["addr"] == scratch_addr and cdc1["val"] == SWD_TEST_WRITE_VAL, (
        f"Target CDC did not observe written value! {cdc1}"
    )

    # Step 7: SWD AP readback verification
    swd_readback, par_rb = swd.mem_read32(scratch_addr)
    assert swd_readback == SWD_TEST_WRITE_VAL and par_rb
    print(f"[9] SWD AP Readback      : [0x{scratch_addr:08X}]=0x{swd_readback:08X} (par_ok={par_rb})")

    # Step 8: SWD AP restoration write (0x1337C0DF -> 0xCAFEBABE, even parity = 0)
    ack_rs, st_rs = swd.mem_write32(scratch_addr, orig_val)
    print(f"[10] SWD AP Restore      : [0x{scratch_addr:08X}] <- 0x{orig_val:08X} "
          f"(par={bin(orig_val).count('1')&1}, ack=0x{ack_rs:02X}, st=0x{st_rs:08X})")

    # Step 9: Dual verification after restoration (Target CDC + SWD Readback)
    cdc2 = query_target_cdc(args.cdc_port)
    swd_restored, par_rs = swd.mem_read32(scratch_addr)
    print(f"[11] Target CDC (restored): {cdc2['raw']}")
    print(f"[12] SWD AP Read (final)  : [0x{scratch_addr:08X}]=0x{swd_restored:08X} (par_ok={par_rs})")
    assert cdc2["val"] == orig_val and swd_restored == orig_val and par_rs

    report = {
        "protocol": "swd_rw",
        "bitstream": "fpga/build/proto_emu_tangnano20k.fs (frozen Gate G1, 50.143 MHz)",
        "program": "compiler/proto-asm/examples/swd_rw.hex",
        "target": "Adafruit Metro RP2350 (A2 QFN80) running firmware/swd-target-rp2350",
        "probing": "Rigol MHO954 10x probes attached directly at Tang Nano 20K GPIO pins 25 (CH1=SWCLK) and 26 (CH2=SWDIO); ~20 cm flying SWD leads + GND to Metro RP2350 JST-SH debug header",
        "swclk_hz": round(swclk_hz, 2),
        "dpidr": f"0x{dpidr:08X}",
        "ctrl_stat": f"0x{ctrl_stat:08X}",
        "ap0_idr": f"0x{ap0_idr:08X}",
        "sysinfo_chip_id": f"0x{chip_id:08X}",
        "scratch_addr": f"0x{scratch_addr:08X}",
        "magic_addr": f"0x{magic_addr:08X}",
        "initial_val": f"0x{orig_val:08X}",
        "written_val": f"0x{SWD_TEST_WRITE_VAL:08X}",
        "cdc_before": cdc0["raw"],
        "cdc_after_write": cdc1["raw"],
        "swd_readback": f"0x{swd_readback:08X}",
        "cdc_after_restore": cdc2["raw"],
        "swd_after_restore": f"0x{swd_restored:08X}",
        "scope_capture": scope_summary,
        "result": "PASS",
    }
    if args.scope_addr:
        json_path = Path(f"{prefix}.json")
        json_path.write_text(json.dumps(report, indent=2) + "\n")
        print(f"\nSaved verified scope & session evidence to {json_path}")

    print("\nALL LIVE SWD ADIv6 MEM-AP WRITE / READBACK / RESTORATION CHECKS PASSED!")


if __name__ == "__main__":
    main()
