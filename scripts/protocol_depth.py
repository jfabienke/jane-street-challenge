"""Render the reviewed profile inventory and check links to its evidence."""
import argparse
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "docs/project/PROTOCOL_DEPTH.md"

# Review decisions, ordered as in the main profile table. A scope capture alone
# is never evidence of a working external peer.
AUDIT = """uart_tx 2 8N1 loopback and FIFO handling
spi_flash 3 JEDEC ID and data read against flash model
i2c_eeprom 3 EEPROM write with target ACK
smbus_pec_write 3 Write, NACK and invalid PEC
onewire_master 3 READ ROM with Dallas CRC
dmx512 2 Break through sixteen channel slots
lin_2_2 2 Kernel with bench framing and checksum
sent_frame 2 Pulse intervals and CRC
can_2_0b 4 Arbitration, fault state and Bus-Off recovery
eth_10baset 4 ARP, UDP echo and local HTTPS with software collision and hardware FCS checks
usb_ls 3 SETUP, DATA0 and ACK
swd 5 Live RP2350 DP read
jtag 3 TAP walk and IDCODE
ps2 3 Host and device exchange with parity injection
usb_fs 3 SETUP, DATA0 and ACK
i2c_eeprom_looped 3 Looped page write
mdio 3 Register read and missing ACK
hdlc 2 Flag, stuffing and CRC
ws2812b 2 Color word and latch
dshot600 2 Duty, checksum and gap
mdio_c45 3 Address, write and read
mil1553 2 Command and data sync with parity
i2s_audio 2 Stereo samples and channel timing
nec_ir 2 Leader, payload and stop
rc5_ir 2 Manchester frame
iso7816 3 Guard time, NACK and ATR
modbus_rtu 2 Direction control, frame gap and CRC
midi 2 Running status and byte stream
spi_target 3 External controller and MISO release
i2c_target 3 Address match and selective ACK
swd_rw 5 Live RP2350 AP memory write and readback
hdmi_cec 3 ACK, NACK and arbitration
wiegand26 2 Dual-line frame and parity
apa102 2 Chained pixel burst
dht22 3 Start pulse and 40-bit sensor response
spdif_bmc 2 Preambles and subframes
tdm_audio 2 Four slots per frame
sda2506 2 EEPROM write waveform
swim 2 Synchronization and reset sequence
morse 2 SOS symbol sequence
dsi 2 Lighting level frame
qi_wpc 2 Signal-strength packet
sdcard_spi 3 Command and R1 polling
microwire 3 Read command and modeled data return
usb_pd 4 Fixed supply negotiation, rejected request, CRC fault and duplicate retry
dali 2 Forward address and command
lin 2 Compiled master frame
sdcard_sd 4 SDHC initialization, two 512-byte reads and failed CRC retries
i3c 4 Single-target ENTDAA, absent-address NACK and private write/read
can_fd 4 Fixed-rate transfers with host CRC-17/21 and ACK retries, separate BRS test
usb_ls_device 4 Pre-armed HID enumeration, wrong address, bad CRC retry and report
flexray 1 CRC width switch within a synthetic frame
irda_sir 2 Dedicated 8N1 optical pulse image
bus_probe 1 Edge timestamps and reply byte
io_link 2 COM2 M-sequence
mbus 2 Short frame and checksum
rc6_ir 2 Mode 0 frame
em4100 2 Manchester tag and parity
avr_pdi 2 Synchronous character with parity
nes_snes 3 Controller latch and eight-button read
biss_c 2 Sensor word with hardware CRC-6 and 24 single-bit corruptions
spacewire 1 Data/strobe character"""


def render():
    evidence = json.loads((ROOT / "docs/project/EVIDENCE_MANIFEST.json").read_text())
    specs = {s["name"] for s in evidence["compiler_and_specs"]["ocaml_specs"]}
    sig = json.loads((ROOT / "docs/project/SIGROK_VERIFICATION.json").read_text())
    measured = {r["id"] for r in sig["live_4x4_gl_scope"] if r["passed"]}
    simulated = {r["id"] for r in sig["held_out_rtl"] if r["passed"]}
    pins = (ROOT / "tinytapeout/test/test.py").read_text()
    captures = {c["name"] for c in evidence["live_hardware_verification"]["captures"]}
    vectors = {c["name"]: c["verdict"].lower() for c in evidence["live_hardware_verification"]["bench_vectors"]}
    rows = re.findall(
        r"^\| (\d+) \| [^|\n]+\| [^|\n]+\| (\d+) \| .*?\(sim/regress/(tb_\w+)\.sv\)",
        (ROOT / "README.md").read_text(), re.M,
    )
    sessions = {"i3c": "storage", "sdcard_sd": "storage", "usb_ls_device": "usb",
                "eth_10baset": "ethernet", "can_fd": "can_fd", "usb_pd": "usb_pd"}
    benches = {"uart_tx": "fpga_uart_loopback", "smbus_pec_write": "smbus",
               "onewire_master": "onewire", "lin_2_2": "lin", "sent_frame": "sent",
               "can_2_0b": "proto_core", "i2c_eeprom_looped": "i2c_eeprom", "lin": "lin_hex"}
    aliases = {"uart_tx": "uart", "i2c_eeprom": "i2c_400khz", "i2c_eeprom_looped": None,
               "spi_flash": "spi_mode0", "smbus_pec_write": "smbus", "lin_2_2": "lin",
               "onewire_master": "onewire", "can_2_0b": "can", "swd": "swd_tx",
               "sent_frame": "sent", "lin": None, "irda_sir": None}
    gl = {"can_2_0b": "can_frame_engine", "usb_fs": "usb_fs_post_freeze"}
    lines = ["""# Protocol depth

This is a conservative assessment of the numbered [profiles](../../README.md#2-verified-protocols-and-line-coding-modes). A level describes the strongest reviewed example, without implying standard compliance.

- **L1** checks a primitive or partial frame.
- **L2** checks a complete frame or message against an independent expectation.
- **L3** exercises a transaction with a responding model.
- **L4** exercises a stateful session including failure and recovery.
- **L5** demonstrates interoperability with a [physical peer](../hardware/SWD-RP2350-BRINGUP.md).

The behavior column links to [longer Verilator sessions](../../sim/sessions/README.md) where applicable. These combine host policy with the frozen core. RTL links to the focused bench. GL links to a dedicated [black-box test](../../tinytapeout/test/test.py) shared by RTL and the routed netlist. Cert links to a [certified image](../reviews/TIMING_CERTIFICATES.md). Decode identifies the [sigrok input](SIGROK_VERIFICATION.json), sometimes only the underlying UART or I²C fields. Scope links a [related FPGA capture](../hardware/SCOPE-VERIFICATION.md), which can predate the current image. A dash means no dedicated artifact is credited here.

The [low-speed](../../sim/regress/tb_usb_ls_host.sv) and [full-speed](../../sim/regress/tb_usb_fs_host.sv) USB host sessions are separate L4 examples. The symbol trigger is an additional application. Run `python3 scripts/protocol_depth.py --check` to verify this table against the repository. Edit the review in the script and regenerate without `--check`.

| # | Profile | Level | Verified behavior | RTL | GL | Cert | Decode | Scope |
|---:|---|---|---|---|---|---|---|---|"""]
    unlisted = specs - {"usb_ls_host", "usb_fs_host", "hft_tick_trigger"}
    for i, (entry, (number, words, bench)) in enumerate(zip(AUDIT.splitlines(), rows, strict=True), 1):
        name, level, what = entry.split(" ", 2)
        unlisted.remove(name)
        stem = bench.removeprefix("tb_")
        if (int(number) != i or stem != benches.get(name, name)
                or not (ROOT / f"sim/regress/{bench}.sv").exists() or level not in {"1", "2", "3", "4", "5"}):
            raise ValueError(f"Check row {i} for {name}")
        if name in sessions:
            session = f"sim/sessions/{sessions[name]}.py"
            if not (ROOT / session).is_file():
                raise ValueError(f"Missing session {session}")
            what += f" [session](../../{session})"
        image = {"can_2_0b": "can", "smbus_pec_write": "smbus_pec"}.get(name, name)
        test = gl.get(name, stem + "_gl")
        match = re.search(rf"^async def test_{test}\(", pins, re.M)
        if match and name not in ("lin_2_2", "i2c_eeprom"):
            gate = f"[pins](../../tinytapeout/test/test.py#L{pins.count(chr(10), 0, match.start())+1})"
        else:
            gate = "—"
        path = f"compiler/proto-asm/examples/{image}.hex"
        cert = "—"
        if name not in ("uart_tx", "lin_2_2", "dmx512"):
            if len((ROOT / path).read_text().split()) != int(words):
                raise ValueError(f"Update README word count for {name}")
            cert = f"[hex](../../{path})"
        cap = aliases.get(name, name)
        scope = f"[trace](../hardware/scope_captures/{cap}.png)" if cap in captures else "—"
        if cap in vectors:
            scope = f"[{vectors[cap]}](../hardware/scope_captures/{cap}.png)"
        decode = " + ".join(x for x, ok in [("RTL", stem in simulated), ("FPGA", cap in measured)] if ok) or "—"
        if scope != "—" and not (ROOT / f"docs/hardware/scope_captures/{cap}.png").exists():
            raise ValueError(f"Missing scope image for {cap}")
        lines.append(f"| {i} | `{name}` | L{level} | {what} | [SV](../../sim/regress/{bench}.sv) | {gate} | {cert} | {decode} | {scope} |")
    if unlisted:
        raise ValueError(f"Unreviewed profiles: {unlisted}")
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    table = render()
    if args.check:
        if OUT.read_text() != table:
            raise SystemExit("Stale depth matrix. Run python3 scripts/protocol_depth.py")
    else:
        OUT.write_text(table)
