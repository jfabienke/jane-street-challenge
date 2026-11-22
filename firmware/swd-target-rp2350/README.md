# `swd-target-rp2350` — Designated RP2350 SWD AP Read/Write Verification Target

Minimal `#![no_std]` (`thumbv8m.main-none-eabihf`) Embassy firmware for an **Adafruit Metro RP2350** (RP2350B QFN80) used as the live hardware target for [`scripts/demo_swd_ap_rw_hardware.py`](../../scripts/demo_swd_ap_rw_hardware.py).

## Purpose

Reserves two adjacent, `#[unsafe(no_mangle)]` `AtomicU32` words in SRAM:

| Symbol | Address | Initial Value | Role |
| :--- | :--- | :--- | :--- |
| `SWD_SCRATCH` | `0x20000000` | `0xCAFEBABE` | Live 32-bit scratch word mutated (`0x1337C0DF`) and restored (`0xCAFEBABE`) over Arm ADIv6 AHB5 MEM-AP by the frozen Gate `G1` protocol emulator |
| `SWD_SCRATCH_MAGIC` | `0x20000004` | `0x53574431` (`"SWD1"`) | Constant sentinel confirming address alignment and non-corrupted neighboring memory |

An independent USB CDC-ACM console (`VID=0x2E8A`, `PID=0x000A`, serial `protoemu-swd-target`) exposes two commands:
- `READ\n`: performs `Ordering::SeqCst` loads from SRAM and replies `SWD_TARGET addr=0x20000000 val=0x........ magic_addr=0x20000004 magic=0x53574431\r\n`, proving that Core 0 independently observes external SWD MEM-AP writes.
- `BOOTSEL\n`: invokes RP2350 Bootrom `reboot(REBOOT_TYPE_BOOTSEL, 50, 0, 0)` for buttonless re-flashing.

## Build & Flash

```bash
cd firmware/swd-target-rp2350
cargo build --release
picotool uf2 convert -t elf target/thumbv8m.main-none-eabihf/release/swd-target-rp2350 /tmp/swd-target-rp2350.uf2
picotool load -u -v -x /tmp/swd-target-rp2350.uf2
```
