"""Read digital waveforms from unmodified, self-checking Icarus testbenches."""
from bisect import bisect_right
from pathlib import Path
from shutil import which
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[2]
# Bus on the left is printed as the most significant bit.
PROBES = {
    "tb_proto_core": ["tx_frame_busy", "uio_out[0]"],
    "tb_spi_flash": ["cs_n", "sck", "mosi"],
    "tb_i2c_eeprom": ["scl_line", "sda_line"],
    "tb_usb_ls": ["tx_frame_busy", "uio_oe[0]", "bus_dp", "bus_dm"],
    "tb_eth_10baset": ["tx_frame_busy", "wing_active", "td_plus"],
}


def run_bench(name, work):
    signals = PROBES[name]
    pins = ", ".join("bench." + signal for signal in signals)
    tap = work / "tap.sv"
    tap.write_text(f"""
module scope_capture;
  {name} bench();
  wire [{len(signals)-1}:0] pins = {{{pins}}};
  integer cycle = 0;
  reg [{len(signals)-1}:0] previous;
  always @(negedge bench.clk) begin
    cycle = cycle + 1;
    if (cycle == 1 || pins !== previous) $display("SCOPE %0d %b", cycle, pins);
    previous = pins;
  end
endmodule
""")
    rtl = ROOT / "rtl"
    package = rtl / "include/proto_pkg.sv"
    binary = work / name
    install = which("iverilog")
    if not install:
        raise RuntimeError("The scope capture requires Icarus Verilog (iverilog and vvp).")
    ivl = Path(install).parent.parent / "lib/ivl"
    flags = ["-B", str(ivl)] if ivl.is_dir() else []
    build = subprocess.run([install, *flags, "-g2012", "-s", "scope_capture", "-I", rtl / "include",
                    "-o", binary, package, *sorted(set(rtl.rglob("*.sv")) - {package}),
                    ROOT / f"sim/regress/{name}.sv", tap], capture_output=True, text=True, cwd=work)
    if build.returncode:
        raise RuntimeError(f"{name} compilation failed:\n{build.stderr}")
    run = subprocess.run(["vvp", "-N", binary, "+TT_PROTO_WING"], cwd=ROOT / "sim",
                         capture_output=True, text=True, timeout=180)
    if run.returncode or f"REGRESS PASS: {name}" not in run.stdout or "FAIL" in run.stdout:
        raise RuntimeError(f"{name} failed:\n{run.stdout[-2000:]}\n{run.stderr}")
    print(f"{name} passed", flush=True)
    return run.stdout


def section(log, start, stop):
    """Keep the last pin value before the marked transaction for its idle lead-in."""
    before, body = log.split(start, 1)
    body, _ = body.split(stop, 1)
    lines = [line for line in before.splitlines() if line.startswith("SCOPE ")][-1:]
    lines += [line for line in body.splitlines() if line.startswith("SCOPE ")]
    return [(int(cycle), bits) for _, cycle, bits in (line.split() for line in lines)]


def samples(events, start, count):
    times = [time for time, _ in events]
    if start < times[0]:
        raise ValueError("Trace starts before the first recorded pin state")
    return [events[bisect_right(times, t) - 1][1] for t in range(start, start + count)]


def first(events, condition):
    return next(time for time, bits in events if condition(bits))


def take_column(values, index):
    return [int(bits[index]) for bits in values]


def level_runs(values, target):
    return [i for i, val in enumerate(values) if val == target and (i == 0 or values[i-1] != target)]


def get_rows():
    if not __debug__:
        raise RuntimeError("Run with Python assertions enabled to verify the decoded captures.")
    with TemporaryDirectory() as temp:
        logs = {name: run_bench(name, Path(temp)) for name in PROBES}

    core = logs["tb_proto_core"]
    uart = section(core, "[Test 3]", "[PASS] Test 3")
    start = first(uart, lambda bits: bits == "10")
    u = take_column(samples(uart, start - 6, 176), 1)
    expected = [0, 1, 0, 0, 0, 0, 0, 1, 0, 1]  # 0x41, LSB first
    assert [u[6 + 8 + 16*i] for i in range(10)] == expected

    spi = section(logs["tb_spi_flash"], "[Step 3]", "[Step 4]")
    edge = first(spi, lambda bits: bits[:2] == "01")
    sp = samples(spi, edge - 12, 137)
    sck, mosi = take_column(sp, 1), take_column(sp, 2)
    rises = level_runs(sck, 1)
    assert len(rises) >= 8 and [mosi[i] for i in rises[:8]] == list(map(int, "10011111"))

    i2c = section(logs["tb_i2c_eeprom"], "[Step 3]", "[Step 4]")
    start = first(i2c, lambda bits: bits == "10")
    edges = [time for (old, prev), (time, bits) in zip(i2c, i2c[1:])
             if time > start and prev[0] == "0" and bits[0] == "1"]
    i_samples = samples(i2c, start - 8, edges[8] - start + 22)
    scl, sda = take_column(i_samples, 0), take_column(i_samples, 1)
    assert [sda[t-start+8] for t in edges[:9]] == list(map(int, "101000000"))  # A0 + ACK

    usb = section(logs["tb_usb_ls"], "[Step 1]", "[Step 2]")
    active = first(usb, lambda bits: bits[0] == "1")
    eop = first([(t, v) for t, v in usb if t > active], lambda bits: bits == "0100")
    packet = samples(usb, eop - 144, 208)
    assert all(v[2] != v[3] for v in packet[:144])
    assert packet[144:176] == ["0100"]*32 and packet[176:192] == ["0101"]*16
    assert all(v[1:] == "001" for v in packet[192:])  # pad released, J maintained by the pull resistors

    eth = section(logs["tb_eth_10baset"], "[Step 5]", "[Step 5b]")
    start = first(eth, lambda bits: bits[:2] == "11")
    ethernet = samples(eth, start + 4, 64)
    assert all(v[:2] == "11" for v in ethernet)
    td = take_column(ethernet, 2)
    # The queued 0x55555555 preamble alternates rising and falling mid-bit edges.
    for bit in range(16):
        first_half = bit % 2
        assert td[4*bit:4*bit+4] == [first_half]*2 + [1-first_half]*2

    ir = section(core, "[Test 14]", "[PASS] Test 14")
    start = first(ir, lambda bits: bits == "10")
    ir_tx = take_column(samples(ir, start - 8, 336), 1)
    begins = level_runs(ir_tx, 0)
    widths = [ir_tx[i:].index(1) for i in begins]
    assert widths[0] in (6,7) and widths[1:] == [6]*len([v for v in expected[1:] if v==0])

    return [
        ("UART", "8N1  /  0x41", [("TX", u)]),
        ("SPI", "JEDEC ID  /  0x9F", [("SCK", sck), ("MOSI", mosi)]),
        ("I²C", "0x50  /  WRITE + ACK", [("SCL", scl), ("SDA", sda)]),
        ("USB LS", "SETUP  /  PACKET END", [("D+", take_column(packet, 2)), ("D−", take_column(packet, 3))]),
        ("10BASE-T", "MANCHESTER  /  TX", [("TD+", td)]),
        ("IrDA SIR", "3/16 PULSE  /  0x41", [("TX#", ir_tx)]),
    ]
