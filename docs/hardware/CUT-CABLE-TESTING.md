# Live Hardware Testing via Cut-Off Cables: USB & 10BASE-T Ethernet

This document specifies the low-cost breadboard physical-layer bring-up procedure for **USB 1.1 (Low-Speed & Full-Speed)** and **IEEE 802.3 Clause 14 10BASE-T Ethernet** using sacrificial cut-off cables connected to the **Sipeed Tang Nano 20K FPGA** (`Gowin GW2AR-LV18QN88C8/I7`) running the frozen Gate `G1` core (`git diff 18493a2 HEAD -- rtl/` empty).

> [!IMPORTANT]
> ### Scope of Cut-Off Cable Bench Tests vs. Full Round-Trip Interop
> * **Completed live cut-off cable tests with the BL616 USB-SPI bridge (Final USB Milestone — VERIFIED 2026-12-17, see §6):**
>   1. **USB 1.1/2.0 Device Mode (live against macOS, frozen Gate `G1` RTL):**
>      - **Low-Speed (`1.500 Mbit/s`, `0.000 ppm`, `24 MHz` + `USB_DEV_DIFF_PHY=1`):** Hands-free macOS USB 1.1 enumeration (`SET_ADDRESS(6)`, 18-byte Device + 34-byte Config/HID/EP `0x81`, `093A:2510`, verified in `ioreg` & `pyusb`) + live cursor circle.
>      - **Full-Speed (`12.000 Mbit/s`, `0.000 ppm`, `60 MHz` + `USB_FS_DEV_DIFF_PHY=1`):** Six live macOS USB classes on the same frozen bitstream — **HID Boot Mouse** (`48/48` cursor circle), **CDC-ACM Virtual Serial** (`/dev/cu.usbmodem8301`, `64/64` B), **HID Boot Keyboard** (typed `"ProtoSeq"` live), **Mass Storage Class** (`IOUSBMassStorageDriver` + `GET_MAX_LUN=0x00`), **USB MIDI 1.0** (`CoreMIDI`, `14/14` notes), and **Vendor Bulk Benchmark** (`64/64` pkts, `512/512` B, `0` errors).
>   2. **USB 1.1/2.0 Host Mode — Final USB Milestone (Zero External ICs, `60 MHz` + `USB_FS_DEV_DIFF_PHY=1`, see §6.10):**
>      - Live `12.000 Mbit/s` Full-Speed enumeration of a physical **Genesys Logic `GL850G` (`05E3:0610`) 4-Port USB 2.0 Hub** (`51 ms` `SE0` Reset + `+228.7 mV` HS Chirp K verified on Rigol, exact `1.000 ms` `SOF(0)`, `ADDR=2`, `CONFIG=1`, `bNbrPorts=4`).
>      - Live downstream port power-on, discovery (**Port 1** Low-Speed Keyboard + **Port 2** Low-Speed RPi Mouse), and Port 1 `PORT_RESET` (`0x0303`).
>      - Live hardware Full-Speed **`PID_PRE` (`0x3C`)** → `1.500 Mbit/s` Low-Speed (`T=40`) enumeration of the **Holtek `04D9:0006` Raspberry Pi Keyboard** behind the hub (`ADDR=3`, `CONFIG=1`, 18-byte descriptor), **`11/11` live `HID SET_REPORT` NumLock / CapsLock / ScrollLock LED blink chase (visually confirmed)**, and live `EP 1 IN` boot-keyboard report polling (`DATA0`/`DATA1` + hardware `PRE` Auto-`ACK`).
> * **Not yet tested: the Ethernet cable in §4.** The cable has not been made, so ProtoSeq has not been connected to a network adapter. The link-up described in §4 is what we expect, not a measurement. Ethernet transmission has been [checked on an oscilloscope](SCOPE-VERIFICATION.md).
> * **What the FPGA wrapper adds:** with a `DIFF_PHY` option set, [`fpga_top.sv`](../../fpga/rtl/fpga_top.sv) drives the second USB data wire as the inverse of the first while the core transmits. This logic is outside the frozen RTL, which has no inverted output. "Zero external ICs" below describes the FPGA setup. The ASIC would need an external inverter and switch, like the two-chip circuit in §3.4.
> * **What requires the parallel RP2040/RP2350 `PICO_HOST_BUS` + [ProtoSeq Wing Rev B](../../hardware/tt-proto-wing/README.md):**
>   1. **Full `≥ 64`-byte Wireshark-accepted 10BASE-T frames & bidirectional ARP/UDP round-trip:** `SBB-06`'s TX FIFO holds `4` words (`16` bytes = `12.8 µs` at `10 Mbit/s`), whereas the BL616 USB-SPI bridge takes `~150 µs/word` (causing mid-frame underrun beyond 16 bytes), and a bare AC-coupled `RD+` cap cannot cross `3.3 V` LVCMOS `V_IH` into Pin 26's onboard `5.1 kΩ` pull-down `R46`. Full ARP/UDP round-trips stream through the parallel RP2350 host bus (`~300 ns/word`, [`firmware/host-bus/`](../../firmware/host-bus/README.md)) and `ProtoSeq Wing` Rev B's `HR911105A` MagJack + `U5` RX comparator (`~150 mV` squelch threshold).

---

## 1. Safety Warnings & Electrical Constraints

> [!CAUTION]
> ### 1. USB Red Wire (+5 V VBUS) Must Remain Disconnected
> Tang Nano 20K FPGA I/O pins operate at **3.3 V LVCMOS** and are **NOT 5 V tolerant**.
> * Clip the **Red wire (+5 V VBUS)** from the cut-off USB cable short and insulate it with heat-shrink or tape.
> * Power the Tang Nano 20K independently through its onboard USB-C bridge port.

> [!CAUTION]
> ### 2. Non-PoE Ethernet Ports Only
> Plug the cut-off Ethernet cable only into standard PC/laptop NICs, USB-to-Ethernet adapters, or unmanaged non-PoE desktop switches.
> * **DO NOT plug into a Power over Ethernet (PoE / 802.3af/at/bt) port**, which supplies 44–57 V and will destroy the FPGA I/O banks.

---

## 2. Exact FPGA Clock Profiles (`0.000 ppm` USB, `+0.29%` 10BASE-T)

`fpga/rtl/fpga_top.sv` derives `sys_clk` from the Tang Nano 20K's `27.000 MHz` crystal via a Gowin `rPLL` (zero changes to frozen `rtl/`):

| `CLK_PROFILE` | `rPLL` (`IDIV` / `FBDIV` / `ODIV`) | `sys_clk` | Target Use & Bit-Rate Error |
| :--- | :--- | :---: | :--- |
| `50mhz` *(default)* | `/7`, `×13`, `/16` (`VCO = 802.3 MHz`) | **`50.143 MHz`** | General + 10BASE-T (`T = 5` → `10.029 Mbit/s`, `+0.29%`) + USB LS (`T = 33` → `1.520 Mbit/s`, `+1.30%`, inside LS `±1.5%` spec) |
| `24mhz` | `/9`, `×8`, `/32` (`VCO = 768.0 MHz`) | **`24.000 MHz`** | **USB Low-Speed (`usb_ls.hex`, `usb_ls_revb.hex`)**: `T = 16` → **`1.5000 Mbit/s` (`0.000 ppm`)**, native `2T` SE0 + `1T` J EOP |
| `48mhz` | `/9`, `×16`, `/16` (`VCO = 768.0 MHz`) | **`48.000 MHz`** | **USB Full-Speed (4× oversampling):** `T = 4` → **`12.0000 Mbit/s` (`0.000 ppm`)** (superseded for live RX by `60mhz` 5× oversampling) |
| `60mhz` | `/9`, `×20`, `/12` (`VCO = 720.0 MHz`) | **`60.000 MHz`** | **USB Full-Speed (5× oversampling, exact Tiny Tapeout ASIC clock):** `T = 5` → **`12.0000 Mbit/s` (`0.000 ppm`)**, `88.53 MHz` Fmax, `24/24` (`100%`) wire phase/threshold corners |

Build & load an exact USB clock bitstream into Tang Nano 20K SRAM (non-destructive, zero flash wear):
```bash
make -C fpga CLK_PROFILE=24mhz prog                            # exact 24.000 MHz for USB Low-Speed
make -C fpga CLK_PROFILE=60mhz USB_FS_DEV_DIFF_PHY=1 prog      # exact 60.000 MHz for live 12 Mbit/s USB Full-Speed
```

---

## 3. Hardware Setup 1: Cut-Off USB Cable (Low-Speed & Full-Speed)

### 3.1 Cable Preparation & Wire Pinout

Strip ~3–5 cm of outer insulation from a standard USB 2.0 Type-A cable:

| Wire Color | USB Signal | Tang Nano 20K Connection | Role & Required Passives |
| :--- | :--- | :--- | :--- |
| **Red** | `+5 V VBUS` | **DO NOT CONNECT** | Clip short and insulate with heat-shrink/tape. |
| **Black** | `GND` | **Tang Nano `GND`** | Common ground reference. |
| **Green** | `D+` | **Pin 26 (`ext_uio[1]`)** | In series with `27 Ω` resistor. *(FS `1.5 kΩ` pull-up attaches here).* |
| **White** | `D-` | **Pin 25 (`ext_uio[0]`)** | In series with `27 Ω` resistor. *(LS `1.5 kΩ` pull-up attaches here).* |
| **Shield** | Braid | **Tang Nano `GND`** | Optional noise shield. |

### 3.2 Breadboard Schematic

```text
Tang Nano 20K Header         Breadboard Passives                 Cut-Off USB Cable
--------------------         -------------------                 -----------------
Tang Nano 3.3 V Rail ────────[ 1.5 kΩ Pull-Up ]───┬ (attach to D- for LS, or D+ for FS)
                                                  │
Pin 26 (ext_uio[1])  ────────[ 27 Ω Resistor ]────┴────────────── Green (D+)  [FS pull-up]
Pin 25 (ext_uio[0])  ────────[ 27 Ω Resistor ]─────────────────── White (D-)  [LS pull-up]
Tang Nano GND        ──────────────────────────────────────────── Black (GND)
(NOT CONNECTED)      ──────────────────────────────────────────── Red   (+5V — INSULATE!)
```

> [!NOTE]
> **Pin 26 Hardware Note:** Tang Nano 20K Pin 26 carries an onboard `R46 = 5.1 kΩ` pull-down (HDMI HPD). With a `1.5 kΩ` pull-up to `3.3 V`, resting `D+` sits at `3.3 × 5.1 / (1.5 + 5.1) ≈ 2.55 V`, above the USB `V_IH` minimum (`2.0 V`).

### 3.3 Software Runner & Host Verification

```bash
# USB Low-Speed (1.500 Mbit/s exact on 24 MHz bitstream):
python3 scripts/demo_usb_hardware.py --mode ls --sys-clk-mhz 24.0 --repeat 5 --listen 2.0

# USB Low-Speed on the default 50.143 MHz bitstream (T=33 -> 1.520 Mbit/s, +1.30%, auto-patches EOP):
python3 scripts/demo_usb_hardware.py --mode ls --sys-clk-mhz 50.142857 --repeat 5

# USB Full-Speed (12.000 Mbit/s exact on 48 MHz bitstream — required for USB FS +/-0.25% tolerance):
python3 scripts/demo_usb_hardware.py --mode fs --sys-clk-mhz 48.0 --repeat 5 --listen 2.0
```

Expected host diagnostics on attach:
* **Linux (`dmesg -w`):** `new low-speed USB device ... using xhci_hcd` (or `full-speed` with `D+` pull-up), followed by host `SETUP GET_DESCRIPTOR` retries visible in `--listen` RX FIFO output and on `usbmon`/Wireshark.
* **macOS:** `IOUSBHostFamily` attach events in `log stream --predicate 'subsystem == "com.apple.iokit.IOUSBFamily"'` / *System Information → USB*.

### 3.4 Breadboard USB Host Cable (2-IC Differential PHY for Real Raspberry Pi Mouse & Keyboard Hub)

To act as a **real USB Host** and enumerate physical USB peripherals — specifically an **Official Raspberry Pi Mouse** (`1.500 Mbit/s` Low-Speed, `VID:PID 093A:2510`) and an **Official Raspberry Pi Keyboard** (whose built-in 4-port USB 2.0 Hub attaches at `12.000 Mbit/s` Full-Speed, `VID:PID 0424:2514`) — build a breadboard host cable from a cut-off **USB-A Female** extension cable plus two standard 3.3 V-powered DIP ICs (**1× `74HC04`** hex inverter + **1× `74HC125`** quad tri-state buffer, active-low `/OE`).

This matches the exact differential driver architecture of `ProtoSeq Wing` Rev B (`uio[4]` = `J`-line, `uio[5]` = `K`-line, `uio[7]` = `TX_FRAME_BUSY`) and avoids Tang Nano Pin 26's onboard `5.1 kΩ` pull-down `R46`.

#### Bill of Materials (Breadboard Host Cable)
* 1× Cut-off **USB-A Female** extension cable (or USB-A Female breakout)
* 1× **`74HC04`** (or `74HCT04` / `74AHC04`) — powered from **Tang Nano `3.3 V` + `GND`** (add `100 nF` decoupling cap across VCC–GND)
* 1× **`74HC125`** (or `74AHC125`) — powered from **Tang Nano `3.3 V` + `GND`** (add `100 nF` decoupling cap)
* 2× **`27 Ω`** series termination resistors
* 2× **`15 kΩ`** USB Host pull-down resistors (to `GND`)
* 1× **`10 kΩ`** pull-down resistor on `uio[7]` (keeps the `74HC125` tri-stated during FPGA reset/boot)
* Optional: `100 µF` electrolytic cap on `+5 V` VBUS rail to prevent hot-plug brownout

#### Tang Nano 20K Pin Mapping & Breadboard Schematic

```text
Tang Nano 20K Header          Breadboard (3.3 V Powered ICs)                      USB-A Female Socket
--------------------          ------------------------------                      -------------------
Tang Nano 5V Pin      ─────────────────────────────────┬───────────────────────── Red   (+5 V VBUS -> powers Mouse/KB!)
                                                       └─[ 100 µF ]── GND (opt.)
Tang Nano GND         ─────────────────────────────────────────────────────────── Black (GND) + Shield

Pin 29 (ext_uio[4])   ──┬──────────────────────────────[ 27 Ω ]──┬─────────────── J-line: White (D-) for Mouse (LS)
  [J-line]              │                                        └─[ 15 kΩ ]─ GND         Green (D+) for KB Hub (FS)
                        └──► 74HC04 (1A -> 1Y: ~J) ──► 74HC125 (1A)
                                                           │ (1Y)
Pin 30 (ext_uio[5])   ─────────────────────────────────┬───┴─[ 27 Ω ]──┬───────── K-line: Green (D+) for Mouse (LS)
  [K-line]                                             │               └─[ 15 kΩ ]─ GND   White (D-) for KB Hub (FS)
                                                       │
Pin 71 (ext_uio[7])   ──┬──► 74HC04 (2A -> 2Y: /OE) ──► 74HC125 (1/OE, active-LOW)
  [TX_FRAME_BUSY]       └──[ 10 kΩ ]── GND   (keeps 74HC125 Hi-Z when idle or in EOP SE0)
```

> [!TIP]
> **Zero-Rewire LS ↔ FS Switching:** Notice that `Pin 29` (`uio[4]`) is always the **J-line** and `Pin 30` (`uio[5]`) is always the **K-line**:
> * **Official Raspberry Pi Mouse (Low-Speed `1.5 Mbit/s`):** connect **White (`D-`) → J-line (`Pin 29`)** and **Green (`D+`) → K-line (`Pin 30`)**.
> * **Official Raspberry Pi Keyboard Hub (Full-Speed `12.0 Mbit/s`):** simply **swap the Green (`D+`) and White (`D-`) jumper wires** so **Green (`D+`) → J-line (`Pin 29`)** and **White (`D-`) → K-line (`Pin 30`)**!
> * **Safety:** `74HC04` and `74HC125` MUST be powered from **Tang Nano `3.3 V`** (NOT `5 V`!) so their outputs never exceed `3.3 V` into the Tang Nano 20K FPGA pins. Only the USB-A Female socket's **Red VBUS wire** connects to Tang Nano's `5 V` header pin to power the mouse/keyboard. Tie unused `74HC04` / `74HC125` inputs to `GND`.

#### Ready-to-Run Live Enumeration & HID Mouse Polling Commands

```bash
# 1. Official Raspberry Pi Mouse (USB 1.1 Low-Speed, 1.500 Mbit/s @ 24.000 MHz exact):
make -C fpga CLK_PROFILE=24mhz prog
python3 scripts/demo_usb_host_rpi.py --device mouse --poll-seconds 30

# 2. Official Raspberry Pi Keyboard Built-In USB 2.0 Hub (Full-Speed, 12.000 Mbit/s @ 48.000 MHz exact):
#    (Swap Green D+ and White D- jumper wires on the breadboard!)
make -C fpga CLK_PROFILE=48mhz prog
python3 scripts/demo_usb_host_rpi.py --device keyboard-hub
```

Both `usb_ls_host.hex` (`255 / 256` words) and `usb_fs_host.hex` (`222 / 256` words) have passed scripted transfers with simulated peripherals on the frozen Gate `G1` RTL (`sim/regress/tb_usb_ls_host.sv`, `sim/regress/tb_usb_fs_host.sv`) and on the `4×4` post-P&R IHP SG13CMOS5L gate-level netlist (`test_usb_ls_host_gl`, `test_usb_fs_host_gl` in `tinytapeout/test/test.py`).

---

## 4. Hardware Setup 2: Cut-Off 10BASE-T Ethernet Cable (Link Beacon & TX Burst)

### 4.1 Cable Preparation & Wire Pinout (T568B)

Strip ~5 cm of jacket from a Cat5e/Cat6 patch cable:

| Pin | Wire Color | 10BASE-T Signal | Tang Nano 20K Connection | Circuit / Role |
| :---: | :--- | :--- | :--- | :--- |
| **1** | **White/Orange** | `TD+` | **Pin 25 (`ext_uio[0]`)** | Series `51 Ω` resistor + `100 nF` ceramic cap. |
| **2** | **Orange** | `TD-` | **Tang Nano `GND`** | Series `51 Ω` resistor + `100 nF` ceramic cap. |
| — | *(Carrier sense)* | `RD` (`uio[2]`) | **Pin 27 (`ext_uio[2]`) → `GND`** | `eth_10baset.pasm` monitors `uio[2]` (`CSR_EVENT_LATCH_CTRL=0x9A`); tie Pin 27 to `GND` when no RX comparator is attached so TX does not defer on a floating pin. |
| **3, 6** | **W-Green / Green** | `RD+ / RD-` | **Leave unconnected** *(cut-cable TX/link test)* | Real 10BASE-T RX requires a biased differential comparator (`ProtoSeq Wing` Rev B `U5` + `HR911105A` MagJack); a bare cap into Pin 26 (`5.1 kΩ` pull-down) cannot cross `V_IH`. |
| 4, 5, 7, 8 | Blue / Brown pairs | Unused | **DO NOT CONNECT** | Clip and insulate. |

### 4.2 Breadboard Schematic (AC-Coupled Passive TX Drive)

```text
Tang Nano 20K Header         Breadboard Passives                 Cut-Off Cat5e/Cat6 Cable
--------------------         -------------------                 ------------------------
Pin 25 (ext_uio[0])  ────────[ 51 Ω ]───[ 100 nF Cap ]─────────── White/Orange (Pin 1, TD+)
Tang Nano GND        ────────[ 51 Ω ]───[ 100 nF Cap ]─────────── Orange       (Pin 2, TD-)
Pin 27 (ext_uio[2])  ────────[ GND jumper ]                      (Disables false RD deferral)
```

* **Amplitude:** Pin 25 (`0 ↔ 3.3 V`) driving two `51 Ω` series resistors into the `100 Ω` twisted pair produces `±0.8 V` (`~1.6 Vpp`) across the partner's transformer, well above the IEEE 802.3 Clause 14 `±300 mV` squelch threshold.
* **Link Establishment:** `sbb05_glitch_gen` emits autonomous `~100 ns` unipolar Normal Link Pulses (`5` clocks = `99.7 ns` at `50.143 MHz`) every `~16 ms`, which should make a standard 10BASE-T-capable NIC declare **10 Mbps Half Duplex link up**. This has not been tested.

### 4.3 Software Runner & PC Verification

```bash
# Continuous ~16 ms NLP link beacon only (should light the 10BASE-T link LED on the NIC/switch):
python3 scripts/demo_eth_hardware.py --beacon-only

# Link beacon + 10 gapless 4-word (128-bit) Manchester bursts (for Rigol MHO954 / PHY inspection):
python3 scripts/demo_eth_hardware.py --frames 10 --interval 0.5
```

Expected host PC diagnostics (not yet measured):
* **Physical Link LED:** Partner NIC / USB-Ethernet adapter LED turns **solid green/amber**.
* **Linux (`ethtool eth0`):** `Speed: 10Mb/s`, `Duplex: Half`, `Link detected: yes`.
* **macOS:** *System Settings → Network → Ethernet* shows **Connected (10BASE-T)**.
* *(For full `≥ 64`-byte Wireshark-accepted ARP/UDP frames and bidirectional RX+TX round-trip, use `ProtoSeq Wing` Rev B + parallel RP2350 `PICO_HOST_BUS`.)*

---

## 5. Summary of Scripts

| Script | Protocol | Recommended `CLK_PROFILE` | Primary Output Pins |
| :--- | :--- | :--- | :--- |
| [`scripts/demo_usb_hardware.py`](../../scripts/demo_usb_hardware.py) | USB 1.1 LS (`usb_ls.hex`) / FS (`usb_fs.hex`) | `24mhz` (LS `0 ppm`) / `48mhz` (FS `0 ppm`) | Pin 26 (`D+`), Pin 25 (`D-`) |
| [`scripts/demo_eth_hardware.py`](../../scripts/demo_eth_hardware.py) | 10BASE-T (`eth_10baset.hex`) | `50mhz` (default; `40 MHz` ext clk for `0 ppm`) | Pin 25 (`TD+`), GND (`TD-`), Pin 27 (`RD → GND`) |

---

## 6. Live Bench Verification Log

### 6.1 USB 1.1 Full-Speed (`12.000 Mbit/s`, `0.000 ppm`) Cut-Cable TX & Live macOS Hub RX — 2026-12-16

* **Hardware:** Sipeed Tang Nano 20K (`Gowin GW2AR-LV18QN88C8/I7`) running `proto_emu_tangnano20k_48mhz.fs` (`48.000 MHz` `rPLL`, frozen Gate `G1` RTL, `git diff 18493a2 HEAD -- rtl/` empty, `CSR_CHIP_ID_REV = 0x53`).
* **Wiring:** §3.2 passive cut-cable schematic — `Pin 26` (`ext_uio[1]`) → `27 Ω` → Green (`D+`) with `1.5 kΩ` pull-up to `3.3 V`; `Pin 25` (`ext_uio[0]`) → `27 Ω` → White (`D-`); Black → `GND`; Red (`+5 V`) disconnected. USB-A plug connected to a physical Anker USB 2.0 hub (`USB2.0 Hub@05100000`) attached to macOS.
* **Microcode:** `compiler/proto-asm/examples/usb_fs.hex` (`52` words, `Timer0 = Timer1 = 4`, `sample_pt = 2` → `12.0000 Mbit/s`, `+0.000%` error).
* **TX Verification (`scripts/demo_usb_hardware.py --mode fs --sys-clk-mhz 48.0 --repeat 5 --listen 2.0`):**
  * `5/5` gapless 3-word `DATA0 + 2T SE0 + 1T J EOP` packets transmitted (`Final State: Core Status = 0x00, IRQ Status = 0x05`).
* **Live Hub RX Verification (`scripts/demo_usb_hardware.py --mode fs --sys-clk-mhz 48.0 --repeat 0 --listen 15.0`, live USB-A hub replug):**
  * Captured **`72` RX FIFO words** straight off the physical USB 2.0 hub at `12.000 Mbit/s` (`Final State: Core Status = 0x00, IRQ Status = 0x1F`).
  * First decoded packet: `[RX #1] 0x000000A5` (**`PID_SOF = 0xA5`**, valid complementary-nibble USB Full-Speed Start-of-Frame PID) followed immediately by `[RX #2] 0x10004008` (Layer-1 RX status tag: `status_flags = 0x10`, `status_hw_flags = 0x40` → `crc_valid = 1`, `stuff_err = 0`, `sync_locked = 0`, `len = 8 bits`; in `usb_fs.pasm`, `stuff_err_clr` triggers resync immediately before pushing `CSR_PUSH_RX_STATUS`, clearing `sync_locked` before the status word is written — so the status word alone does not prove lock, though RTL replay of a complete SOF token reproduces `0xA5` + `0x10004008` bit-for-bit).
  * Additional valid complementary-nibble PID bytes observed in the raw stream (`0x4B`, `0x5A`): **Caveat (RTL replay verified in both Icarus and Verilator):** `usb_fs.hex` is an 8-bit PID receiver without EOP packet-boundary framing, so replaying four consecutive valid FS `SOF` tokens spaced 1 ms apart produces `A5` on frame 0 followed by false-locked bytes `40 DF`, `2D D5`, `4B` on frames 1–3. Apparent `DATA1` (`0x4B`) or `NAK` (`0x5A`) bytes in the unframed `usb_fs.hex` stream therefore require independent packet-boundary validation and are not proof of non-SOF traffic by themselves.
* **Scope Boundary:** `usb_fs.hex` is a raw packet transceiver (8-bit PID RX / 3-word `DATA0` TX) without differential TX drive or a USB descriptor responder, so this run proves live `12.000 Mbit/s` physical-layer FS attach, CDR edge-resynchronization, NRZI + 6-ones bit-destuffing, and `SYNC` pattern lock against a real USB 2.0 hub — not yet full host-side device enumeration.

### 6.2 Live Hands-Free macOS USB 1.1 Low-Speed (`1.5000 Mbit/s`, `0.000 ppm`) Enumeration — 2026-12-16

* **Hardware:** Sipeed Tang Nano 20K (`Gowin GW2AR-LV18QN88C8/I7`) running `proto_emu_tangnano20k_24mhz_devdphy.fs` (`24.000 MHz` `rPLL`, `87.87 MHz` nextpnr Fmax, `USB_DEV_DIFF_PHY=1` carrier pad wrapper in `fpga/rtl/fpga_top.sv`, frozen Gate `G1` RTL with `git diff 18493a2 HEAD -- rtl/` empty, `CSR_CHIP_ID_REV = 0x53`).
* **Wiring:** Same §3.2 passive cut-cable schematic with the `1.5 kΩ` pull-up moved to White (`D-`, `Pin 25 / ext_uio[0]`); Green (`D+`, `Pin 26 / ext_uio[1]`) via `27 Ω`; Black → `GND`; Red (`+5 V`) disconnected; plugged into the macOS Anker USB 2.0 hub (`USB2.0 Hub@05100000`).
* **Microcode & Runner:** [`fpga/demos/usb_ls_enum.pasm`](../../fpga/demos/usb_ls_enum.pasm) / `.hex` (`199 / 256` words, `T = 16` → `1.5000 Mbit/s`, `+0.000%` error) driven by [`scripts/demo_usb_ls_device_hardware.py`](../../scripts/demo_usb_ls_device_hardware.py). Uses a hardware-timed `495 ms` `SE0` soft-disconnect on boot plus FIFO-free bit-banged differential `ACK` (`80 D2`) and `NAK` (`80 5A`) for spec-compliant hardware `NAK` pacing while the BL616 USB-SPI bridge stages descriptor chunks.
* **Observed Live macOS Enumeration Trace (hands-free):**
  * `+0.0 ms`: `SETUP(addr=0, ep=0)` + `DATA0(00 05 06 00 00 00 00 00)` (`SET_ADDRESS(6)`) hardware-ACKed; `DATA1(ZLP)` delivered (`+38.5 ms`); hardware switched to `addr = 6` in `42 ns`.
  * `+83.9 ms → +630.9 ms`: Full **18-byte USB Device Descriptor** (`8 + 8 + 2`: `12 01 00 02 00 00 00 08 | 3a 09 10 25 00 01 00 00 | 00 01`) delivered with valid CRC-16.
  * `+675.5 ms → +1051.4 ms`: Full **9-byte Configuration Descriptor** (`8 + 1`: `09 02 22 00 01 01 00 80 | 32`) delivered.
  * `+1094.5 ms → +5863.2 ms`: Full **34-byte Configuration + HID + Endpoint `0x81` Descriptor** (`8 + 8 + 8 + 8 + 2`) delivered.
* **Independent macOS Host Verification:**
  * `ioreg -p IOUSB -l`: `IOUSBHostDevice@05110000` (`registered, matched, active`, `UsbLinkSpeed = 1500000`, `idVendor = 2362 (0x093A)`, `idProduct = 9488 (0x2510)`, `bMaxPacketSize0 = 8`, `bNumConfigurations = 1`, `USB Address = 6`, `UsbDeviceSignature = <3a091025000000030102>`, matched `com.apple.driver.usb.AppleUSBHostCompositeDevice`).
  * `libusb` / `pyusb` (`usb.core.find(idVendor=0x093A, idProduct=0x2510)`): enumerated `DEVICE ID 093a:2510 on Bus 005 Address 006` with all fields intact (`CONFIGURATION 1: 100 mA`, `wTotalLength = 34`, `INTERFACE 0: Human Interface Device (0x03/0x01/0x02 Boot Mouse)`, `ENDPOINT 0x81: Interrupt IN, wMaxPacketSize = 4, bInterval = 10 ms`).

![Monochrome console capture of live macOS USB 1.1 Low-Speed enumeration](usb-ls-macos-enumeration-console.svg)
* **Scope Boundary:** `SET_CONFIGURATION(1)` / HID Report Descriptor (`52 B`) / `EP1 IN` live cursor motion was subsequently completed on both Low-Speed (`1.5000 Mbit/s`) and Full-Speed (`12.000 Mbit/s`, see §6.3 below).

### 6.3 Live Hands-Free macOS USB 1.1 Full-Speed (`12.000 Mbit/s`, `60.000 MHz`, `0.000 ppm`) Enumeration & HID Mouse Circle — 2026-12-16

* **Hardware Setup:** Sipeed Tang Nano 20K (`GW2AR-LV18QN88C8/I7`, `CHIP_ID = 0x53`) running the frozen Gate `G1` RTL (`git diff 18493a2 HEAD -- rtl/` empty) wrapped with `CLK_PROFILE=60mhz USB_FS_DEV_DIFF_PHY=1` (`proto_emu_tangnano20k_60mhz_fsdevdphy.fs`, `60.000000 MHz` exact from `27 MHz × 20 / 9`, `88.53 MHz` Fmax — matching the Tiny Tapeout ASIC signoff clock). Cut-off USB-A cable (§3.2, `27 Ω` series resistors on `D+`/`D-`, `1.5 kΩ` pull-up on **Green `D+`**, Pin 26) plugged directly into the Mac Studio root port (`AppleEmbeddedUSBXHCIASMedia3142@08000000`, `pcie-xhci-hs-port3@08300000`).

![Tang Nano 20K and soldered USB cut-cable perfboard (top view)](usb-cut-cable-bench-top.jpg)
![Tang Nano 20K and soldered USB cut-cable perfboard (angled view)](usb-cut-cable-bench-angle.jpg)

* **Microcode & Runner:** `fpga/demos/usb_fs_enum.pasm` / `.hex` (`188 / 256` words, `Timer0 = Timer1 = 5`, `sample_pt = 2` → `12.000000 Mbit/s`, `0.000 ppm`) + `scripts/demo_usb_fs_device_hardware.py` (`CSR_TRAP_VECTOR = 0x06 ← 33` with readback check, non-zero exit on any stage timeout, EP1 gated on full enumeration).
  * Hands-free `348 ms` `SE0` soft-disconnect on boot; FIFO-free bit-banged differential `ACK` (`80 D2`) and `NAK` (`80 5A`); 4-word TX FIFO pre-staging of `SET_ADDRESS` ZLP + 8 B Device Descriptor fragment (`16.7 ns` hardware address switch) and `Config Desc @32 (2B)` + `SET_CONFIGURATION(1)` ZLP.
* **Rigol MHO954 (`125 MSa/s`) Bring-Up Findings:**
  1. Single-shot `125 MSa/s` capture revealed host `D-` clamped at `0.99 V` while FPGA-driven `D-` reached `3.45 V`; inspecting the Gowin JSON netlist showed Yosys `synth_gowin` tied `ext_uio[0]`'s `IOBUF.OEN` to `GND` for a nested tri-state ternary. Rewriting all three `DIFF_PHY` blocks in `fpga/rtl/fpga_top.sv` as a single-level `k_oe ? k_out : 1'bz` fixed `OEN` to a proper `LUT2` (`~(diff_en | core_uio_oe[0])`).
  2. Replaying the exact `125 MSa/s` physical wire capture across 24 clock-phase/threshold corners in Verilator yielded `11/24` (`45.8%`) at `48.0 MHz` (`T = 4`, `4×`) versus **`24/24` (`100.0%`)** at **`60.0 MHz` (`T = 5`, `5×`)** and `72.0 MHz` (`T = 6`, `6×`).
* **Observed Live macOS Full-Speed Enumeration & HID Mouse Circle (`exit 0`):**
  * `HW SET_ADDRESS(39) + 8B Device Desc fragment COMPLETE (12.000 Mbit/s)`.
  * `+11.2 ms → +361.1 ms`: **18 B Device Descriptor** (`8 + 8 + 2`, `bcdUSB = 0x0110`, `0x093A:0x2510`, `bMaxPacketSize0 = 8`) `[3/3 OK]`.
  * `+361.1 ms → +603.1 ms`: **9 B Configuration Descriptor** (`8 + 1`) `[2/2 OK]`.
  * `+603.1 ms → +6249.6 ms`: **34 B Configuration + HID + EP `0x81` Descriptor** (`8 + 8 + 8 + 8 + 2`) + pre-staged **`SET_CONFIGURATION(1)` ZLP** `[5/5 OK]`.
  * `+6249.7 ms → +6401.9 ms`: **`HID SET_IDLE` ZLP** `[OK]`.
  * `+6401.9 ms → +7385.8 ms`: **52 B HID Boot Mouse Report Descriptor** (`6 × 8 B + 4 B`) `[7/7 OK]`.
  * **Live `EP1 IN` (`12.000 Mbit/s`):** **`48/48` live 4-byte HID Mouse reports delivered** — visually confirmed driving the macOS cursor in a full circle on screen!
* **Independent macOS Host Verification:**
  * Kernel (`IOUSBHostFamily`): `pcie-xhci-hs-port3@08300000: enumerated 0x093a/2510/0100 (IOUSBHostDevice) at 12 Mbps` and `AppleUSBHostCompositeDevice selected configuration 1`.
  * `ioreg -p IOUSB -l`: `IOUSBHostDevice@08300000` (`registered, matched, active`, `USBSpeed = 1`, **`UsbLinkSpeed = 12000000`**, `idVendor = 2362 (0x093A)`, `idProduct = 9488 (0x2510)`, `bMaxPacketSize0 = 8`, `UsbDeviceSignature = <3a091025000000030102>`).
  * `libusb` / `pyusb` (`Bus 008`): complete 18 B Device Descriptor, 34 B Configuration Descriptor (`CONFIGURATION 1: 100 mA`), HID Boot Mouse Interface (`0x03/0x01/0x02`), and `ENDPOINT 0x81 Interrupt IN (4 B, bInterval = 0x0A)`.

![Monochrome console capture of live macOS USB 1.1 Full-Speed (12.000 Mbit/s) enumeration](usb-fs-macos-enumeration-console.svg)

### 6.4 Live Hands-Free macOS USB 1.1 Full-Speed CDC-ACM (`/dev/cu.usbmodem8301`) & Bulk IN Stream — 2026-12-16

* **Why CDC-ACM / Bulk Matters:** USB 1.1/2.0 forbids `Bulk` endpoints at Low-Speed (`1.5 Mbit/s`). Enumerating a native macOS `/dev/cu.usbmodem*` serial device with `Bulk OUT (0x01)` and `Bulk IN (0x81)` endpoints and streaming live `Bulk IN` packets is an unmistakable Full-Speed (`12.000 Mbit/s`) capability proof.
* **Microcode & Runner:** `fpga/demos/usb_fs_cdc_enum.pasm` / `.hex` (`203 / 256` words, `60.000 MHz`, `T = 5`, `0.000 ppm`, zero `rtl/` edits; adds `(host_flag1=1, host_flag0=0)` `3B` tail + pre-staged `SET_CONFIGURATION(1)` ZLP path) + `scripts/demo_usb_fs_cdc_hardware.py` (`18 B` CDC Device Descriptor `0x1209:0x5301` + `67 B` CDC-ACM Configuration Descriptor).
* **Observed Live macOS CDC-ACM Enumeration & `Bulk IN` Stream (`exit 0`):**
  * `HW SET_ADDRESS(50) + 8B Device Desc fragment COMPLETE (12.000 Mbit/s)`.
  * `+13.6 ms → +462.1 ms`: **18 B CDC Device Descriptor** (`bDeviceClass = 0x02`, `0x1209:0x5301`) `[3/3 OK]`.
  * `+462.1 ms → +739.6 ms`: **9 B Config Descriptor** (`wTotalLength = 0x0043 = 67 B`, `bNumInterfaces = 2`) `[2/2 OK]`.
  * `+739.7 ms → +6935.8 ms`: **67 B CDC-ACM Config Descriptor** (Config + IF0 CDC Control + Header/CallMgmt/ACM/Union + `EP 0x82 Interrupt IN` + IF1 CDC Data + `EP 0x01 Bulk OUT` + `EP 0x81 Bulk IN`) + pre-staged **`SET_CONFIGURATION(1)` ZLP** `[9/9 OK]`.
  * **Native macOS Serial Device Created:** `crw-rw-rw- 1 root wheel /dev/cu.usbmodem8301` (`IOUSBHostDevice@08300000`, `registered, matched, active`, `UsbLinkSpeed = 12000000`, `USB Product Name = "Generic CDC"`).
  * **Live Full-Speed `Bulk IN` (`EP 0x81` @ `12.000 Mbit/s`):** `8/8` `8`-byte `Bulk IN` packets (`64 / 64` bytes) delivered cleanly: `b"Hello from ProtoSeq 12.000 Mbit/s USB Full-Speed Bulk IN!\r\n     "`.
  * **`libusb` / `pyusb` Verification (`Bus 008 Address 050`):** Complete 18 B Device Descriptor (`0x1209:0x5301`, `bDeviceClass = 0x2`) and complete 67 B Configuration Descriptor (`INTERFACE 0: CDC Communication`, `EP 0x82 Interrupt IN`, `INTERFACE 1: CDC Data`, `EP 0x01 Bulk OUT`, `EP 0x81 Bulk IN`).

### 6.5 Live 12.000 Mbit/s USB 1.1 Full-Speed HID Boot Keyboard Enumeration & Live Keystrokes (2026-12-17)

* **Bench Configuration:** Same `60.000 MHz` (`T = 5`, `0.000 ppm`, `88.53 MHz` Fmax) Tang Nano 20K bitstream (`fpga/build/proto_emu_tangnano20k_60mhz_fsdevdphy.fs`) and frozen Gate `G1` RTL (`git diff 18493a2 HEAD -- rtl/` empty) plugged directly into the Mac Studio's built-in USB-A port (`pcie-xhci-hs-port3@08300000`).
* **Microcode & Host Runner:** Reused `fpga/demos/usb_fs_enum.hex` (`188` words) with dynamic in-RAM `SET_ADDRESS` patching in `scripts/demo_usb_fs_keyboard_hardware.py` (`VID = 0x1209`, `PID = 0x5302`, `34 B` Config with HID Boot Keyboard `0x03/0x01/0x01`, `48 B` USB HID 1.11 Boot Keyboard Report Descriptor, `EP 0x81 Interrupt IN 8 B`).
* **Live macOS Verification (`addr = 51`):**
  * `HW SET_ADDRESS(51) + 8B Device Desc fragment` `[OK]`
  * `18 B` Device Desc `[3/3 OK]`, `9 B` Config Desc `[2/2 OK]`, `34 B` Config Desc + pre-staged `SET_CONFIGURATION(1)` ZLP `[5/5 OK]`, `HID SET_IDLE` ZLP `[OK]`, `48 B` Boot Keyboard Report Desc `[6/6 OK]`
  * `IOUSBHostDevice@08300000` registered, matched, and active; macOS Keyboard Setup Assistant briefly appeared upon attachment.
  * **`32/32` live 8-byte HID Boot Keyboard key reports delivered** (`"ProtoSeq 12Mbps!"`) at `12.000 Mbit/s` — visually confirmed as live `"ProtoSeq"` keystrokes typed directly into an active macOS window.

### 6.6 Live 12.000 Mbit/s USB 1.1 Full-Speed Mass Storage Class (MSC — Bulk-Only Transport) Enumeration (2026-12-17)

* **Microcode & Host Runner:** `fpga/demos/usb_fs_msc_enum.pasm` / `.hex` (`221` words, adding `lbl_send_8b_keep1` for manual 3-word `8 B` chain + pre-staged `SET_CONFIGURATION(1)` ZLP and `lbl_out_bulk` for `88`-bit `Bulk OUT` ACK) and `scripts/demo_usb_fs_msc_hardware.py` (`VID = 0x1209`, `PID = 0x5303`, `32 B` Config with `bInterfaceClass = 0x08` Mass Storage, `bInterfaceSubClass = 0x06` SCSI Transparent, `bInterfaceProtocol = 0x50` Bulk-Only Transport, `EP 0x01 Bulk OUT 8 B`, `EP 0x81 Bulk IN 8 B`).
* **Live macOS Verification (`Bus 008 Addr 067`, `12.000 Mbit/s`):**
  * `HW SET_ADDRESS(67) + 8B Device Desc fragment` `[OK]`
  * `18 B` Device Desc `[3/3 OK]`, `9 B` Config Desc `[2/2 OK]`, `32 B` MSC Config Desc + pre-staged `SET_CONFIGURATION(1)` ZLP `[4/4 + ZLP OK]`
  * `MSC GET_MAX_LUN` (`1 B = 0x00`, 1 LUN) `[OK]` (`152.9 ms` after `SET_CONFIGURATION(1)`)
  * **`ioreg -p IOUSB -l`:** `IOUSBHostDevice@08300000` (`registered, matched, active`, `UsbLinkSpeed = 12000000`, `idVendor = 4617` (`0x1209`), `idProduct = 21251` (`0x5303`), `USB Address = 67`, `bcdUSB = 272` (`0x0110`)).
  * **`libusb` / `pyusb` Verification (`Bus 008 Addr 067`):** `Config 1 wTotalLength=32`, `IF 0 class=0x08/0x06/0x50`, `EP 0x01 attr=0x02 maxPkt=8`, `EP 0x81 attr=0x02 maxPkt=8`.
  * **macOS Kernel Driver Binding:** `com.apple.iokit.IOUSBMassStorageDriver` (`1209530308300000`) bound to the interface and initiated its first SCSI Bulk-Only command (`TEST UNIT READY`, `Tur:1301276010:00040000`).
* **Honest Scope Boundary (Dynamic SCSI BOT / FAT12 Mount):** Because frozen Gate `G1` `rx_frame_done` clears on `rx_fifo_push`, the `1.000 ms` Full-Speed `SOF` stream fills the `4`-word `RX FIFO` in `4 ms`, which is faster than the Tang Nano 20K `BL616-Mux` USB-SPI bridge (`~14 ms`/transaction). Full dynamic SCSI `dCBWTag` and `READ (10)` LBA extraction from `31 B` `Bulk OUT` CBWs therefore requires the `< 2 µs` RP2040/RP2350 PIO host bus (as on the Tiny Tapeout ASIC carrier) rather than `BL616-Mux`.

### 6.7 Live 12.000 Mbit/s USB 1.1 Full-Speed MIDI 1.0 Controller / CoreMIDI Enumeration & Live Note Stream (2026-12-17)

* **Microcode & Host Runner:** Reuses `fpga/demos/usb_fs_msc_enum.hex` (`221` words, zero new microcode) with `scripts/demo_usb_fs_midi_hardware.py` (`VID = 0x1209`, `PID = 0x5304`, `72 B` = `9 × 8 B` exact USB MIDI 1.0 Configuration Descriptor: `IF 0` Audio Control `0x01/0x01/0x00` + `IF 1` MIDI Streaming `0x01/0x03/0x00` + External MIDI IN Jack 1 + Embedded MIDI OUT Jack 2 + `EP 0x81 Bulk IN 8 B` + CS Bulk IN descriptor, with pre-staged `SET_CONFIGURATION(1)` ZLP behind `@64`).
* **Live macOS Verification (`Bus 008 Addr 077`, `12.000 Mbit/s`):**
  * `HW SET_ADDRESS(77) + 8B Device Desc fragment` `[OK]`
  * `18 B` Device Desc `[3/3 OK]`, `9 B` Config Desc `[2/2 OK]`, `72 B` MIDI 1.0 Config Desc + pre-staged `SET_CONFIGURATION(1)` ZLP `[9/9 + ZLP OK]`
  * **`ioreg -p IOUSB -l`:** `IOUSBHostDevice@08300000` (`registered, matched, active`, `busy 0 (12 ms)`, `UsbLinkSpeed = 12000000`, `idVendor = 4617` (`0x1209`), `idProduct = 21252` (`0x5304`), `USB Address = 77`, `bcdUSB = 272` (`0x0110`)).
  * **`libusb` / `pyusb` Verification (`Bus 008 Addr 077`):** `Config 1 wTotalLength=72`, `IF 0 class=0x01/0x01/0x00`, `IF 1 class=0x01/0x03/0x00`, `EP 0x81 attr=0x02 maxPkt=8`.
  * **macOS `CoreMIDI` Live Registration:** `MIDIGetNumberOfSources()` returned `1` live source: **`['USB MIDI Device']`**.
  * **Live USB-MIDI Stream (`Bulk IN EP 0x81`):** **`14/14` live 4-byte USB-MIDI event packets (`56` bytes)** delivered at `12.000 Mbit/s` (`C4–E4–G4–C5–G4–E4–C4` Note On `09 90 <note> 64` + Note Off `08 80 <note> 00`, all `14/14 [OK]`).

### 6.8 Live 12.000 Mbit/s FS USB Latency & Throughput Benchmark (`1209:5305`, 2026-12-17)

* **Benchmark Script:** `scripts/bench_usb_fs_hardware.py` (reuses `fpga/demos/usb_fs_msc_enum.hex`, enumerates a Vendor-Specific Bulk device `VID = 0x1209`, `PID = 0x5305`, `0xFF/0x00/0x00`, claims Interface 0 directly via macOS `pyusb`/`libusb`, and streams `64 × 8 B = 512 B` of sequenced payload over `Bulk IN EP 0x81` at `Bus 008 Addr 078`).
* **Measured Results (`60.000 MHz`, `T = 5`, `0.000 ppm`):**
  * **Bit-exact integrity:** `64/64` packets (`512/512` bytes), `0` mismatches, `0` CRC errors.
  * **Full-Speed enumeration time (`SET_ADDRESS` -> `SET_CONFIGURATION(1)`):** `1,121.2 ms`.
  * **`BL616-Mux` USB-SPI single `read_csr(0x03)` baseline (30 samples):** `min 15.61 ms`, `med 16.48 ms`, `p95 17.79 ms`.
  * **End-to-end `macOS libusb dev.read(0x81, 8)` latency:** `min 102.70 ms`, `med 119.26 ms`, `p95 133.43 ms`, `max 143.56 ms` (`8.31 pkt/s`, **`66.4 B/s`** sustained over `7.705 s`).
  * **Latency attribution:** `101.74 ms` median (`85%`) is Tang Nano `BL616-Mux` USB-SPI staging (`8` SPI transactions) + `16.48 ms` (`14%`) is the single `read_csr` completion poll -> **`~99%` bridge-bound**, leaving `~1.37 ms` for macOS XHCI scheduling and **`~12.8 µs`** on the `12.000 Mbit/s` wire (**`~333 ns`** silicon `IN` -> `DATA` turnaround).
  * **Projected RP2040/RP2350 PIO host ceiling (Tiny Tapeout ASIC carrier, `~1.5 µs`/SPI txn):** `~25 µs`/packet -> **`~152 KB/s`** sustained (`19 × 8 B` Bulk IN txns per `1 ms` USB 1.1 FS frame) / `~623 KB/s` wire burst ceiling.

#### Tang Nano `BL616-Mux` vs. Pico (RP2040/RP2350) PIO Host Bus

| Metric (`8 B` Bulk IN @ `12.000 Mbit/s`) | Tang Nano `BL616-Mux` (Measured) | Pico RP2040/RP2350 PIO (Projected) | Improvement |
| :--- | :---: | :---: | :---: |
| **Single CSR/FIFO op** | `16.48 ms` | `~1.0–1.5 µs` | **~11,000× faster** |
| **Stage 1 `8 B` packet (`8` ops)** | `101.74 ms` | `~10–12 µs` | **~9,000× faster** |
| **USB wire (`IN`+`DATA`+`ACK`)** | `~12.8 µs` | `~12.8 µs` | Same frozen silicon (`~333 ns` turnaround) |
| **Total per-packet latency** | `119.3 ms` | **`~25 µs`** | **~4,800× lower** |
| **Sustained Bulk IN throughput** | `66.4 B/s` | **`~152 KB/s`** (`19` txns / `1 ms` FS frame) | **~2,300× higher** |
| **RX FIFO drain vs. `1 ms` `SOF`** | `16.5 ms` *(overflows in `4 ms`)* | **`~1.5 µs`** *(`667×` faster than `SOF`)* | **Zero RX overflow** (unlocks full-duplex CDC + MSC FAT12) |

### 6.9 Consolidated Live `12.000 Mbit/s` Full-Speed USB Suite (`60.000 MHz`, Frozen Gate `G1` RTL)

All six live macOS runs below executed on the exact same `60.000 MHz` (`T = 5`, `0.000 ppm`) Tang Nano 20K bitstream with **`git diff 18493a2 HEAD -- rtl/` empty**:

| # | USB Device Class | VID:PID | Class / Endpoints | macOS Kernel Driver / API | Live Data / Verification | Script |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- |
| 1 | **HID Boot Mouse** | `1209:5301` | `0x03/0x01/0x02`, `EP 0x81` Int IN (`8 B`) | `IOUSBHostHIDDevice` | **`48/48`** cursor circle reports (visually confirmed) | `scripts/demo_usb_fs_device_hardware.py` |
| 2 | **CDC-ACM Virtual Serial** | `1209:5301` | `0x02/0x02/0x01` + `0x0A/0x00/0x00`, `EP 0x82`, `0x01`, `0x81` | `/dev/cu.usbmodem8301` | **`64/64` B** (`8/8` `Bulk IN EP 0x81`) + `ioreg`/`pyusb` | `scripts/demo_usb_fs_cdc_hardware.py` |
| 3 | **HID Boot Keyboard** | `1209:5302` | `0x03/0x01/0x01`, `EP 0x81` Int IN (`8 B`) | `IOUSBHostHIDDevice` | **`32/32`** key reports; typed `"ProtoSeq"` live | `scripts/demo_usb_fs_keyboard_hardware.py` |
| 4 | **Mass Storage Class (MSC)** | `1209:5303` | `0x08/0x06/0x50` BOT, `EP 0x01` + `0x81` Bulk (`8 B`) | `IOUSBMassStorageDriver` | Full EP0 enum + `GET_MAX_LUN=0x00` + `ioreg`/`pyusb` *(Bulk SCSI needs Pico PIO)* | `scripts/demo_usb_fs_msc_hardware.py` |
| 5 | **USB MIDI 1.0 Controller** | `1209:5304` | `0x01/0x01` AC + `0x01/0x03` MS, `EP 0x81` Bulk IN (`8 B`) | `CoreMIDI` (`'USB MIDI Device'`) | **`14/14`** 4-byte USB-MIDI notes (`C4–E4–G4–C5–G4–E4–C4`) | `scripts/demo_usb_fs_midi_hardware.py` |
| 6 | **Vendor Bulk Benchmark** | `1209:5305` | `0xFF/0x00/0x00`, `EP 0x01` + `0x81` Bulk (`8 B`) | `libusb` / `pyusb` (IF 0 claimed) | **`64/64` pkts (`512/512` B)**, `0` errors, `119.3 ms` med / `66.4 B/s` (`99%` `BL616-Mux`) | `scripts/bench_usb_fs_hardware.py` |

### 6.10 Live Zero-IC Full-Speed USB 2.0 Hub (`05E3:0610`) + `PID_PRE` Low-Speed Keyboard (`04D9:0006`) Host

Using the **exact same `60.000 MHz` (`T = 5`, `0.000 ppm`) Zero-IC Tang Nano 20K bitstream** (`fpga/build/proto_emu_tangnano20k_60mhz_fsdevdphy.fs`, `USB_FS_DEV_DIFF_PHY=1`, frozen Gate `G1` RTL untouched) with two `27 Ω` series resistors and two `10 kΩ` pull-downs on **Pin 26 (`D+`) / Pin 25 (`D-`)** and a `5.0 V` bench PSU powering a cut-off Micro-USB cable into an **Official Raspberry Pi Keyboard & Hub** (with the Official Raspberry Pi Mouse plugged into Port 2):

- **Runner:** `scripts/demo_usb_fs_hub_kbd_hardware.py`
- **Stage 1 Microcode:** `fpga/demos/usb_fs_host_sof.pasm` / `.hex` (`253 / 256` words) — `100 ms` attach debounce, `51 ms` `SE0` Root Hub Reset, and exact **`1.000 ms` autonomous `SOF(0)`** (`80 A5 00 10`, `35` wire bits, `0.9998–1.0001 ms` Rigol-verified using SBB-05's sticky `timer0_zero` event latch `CSR 0x4B = 0xC8`).
- **Stage 2 Microcode:** `fpga/demos/usb_fs_hub_ls_pre.pasm` / `.hex` (`252 / 256` words) — `20 ms` USB Resume `K`, `1.000 ms` `SOF(0)` keep-alive, hardware Full-Speed **`PID_PRE` (`0x3C`)** (`12.000 Mbit/s` via `CSR 0x25:0x26 = 0x80, 0x3C`, `6T(FS)` `J` hold, zero `SE0`) seamlessly switching to **`1.500 Mbit/s` Low-Speed (`T = 40 @ 60 MHz`, `0.000 ppm`)**, including 40-bit chained `DATA1` (`32b + 8b` via `CSR 0x10 = 0x41`) and hardware `PRE + Auto-ACK`.
- **Live Silicon & Rigol MHO954 Verification (`72 mA` active hub + keyboard + mouse):**
  1. **Hub Reset & High-Speed Chirp K:** During the `51 ms` `SE0` Reset, `CH2 (Pin 25 / D-)` captured `GL850G`'s textbook `+154.5 mV → +228.7 mV → +83.4 mV` High-Speed Chirp K pulse at `t = +1..+3 ms` before clean Full-Speed fallback.
  2. **Full-Speed Hub Enumeration (`12.000 Mbit/s`):** `GET_DESCRIPTOR(12B)` returned `12 01 00 02 09 00 00 40 e3 05 10 06` (**`05E3:0610` Genesys Logic `GL850G` 4-Port USB 2.0 Hub**, `bDeviceClass = 0x09`, `bMaxPacketSize0 = 64`), `SET_ADDRESS(2)`, `SET_CONFIGURATION(1)`, and `GET_HUB_DESCRIPTOR` (`09 29 04 e0 00 32 64 00`, `bNbrPorts = 4`).
  3. **Downstream Port Discovery & Reset:** After `SET_PORT_FEATURE(PORT_POWER)` on Ports 1–4:
     - **Port 1:** `status = 0x0301` (`conn=True, LOW-SPEED` — internal Holtek Keyboard) → `PORT_RESET` → **`0x0303`** (`en=True`).
     - **Port 2:** `status = 0x0301` (`conn=True, LOW-SPEED` — Official RPi Mouse `093A:2510`).
     - **Ports 3–4:** `status = 0x0100` (powered, empty).
  4. **Low-Speed Keyboard Enumeration Behind the Hub via `PID_PRE` (`0x3C`):** `GET_DESCRIPTOR(18B)` returned `12 01 00 02 00 00 00 08 d9 04 06 00 50 01 01 02 00 01` (**`04D9:0006` Holtek Raspberry Pi Keyboard**, `bMaxPacketSize0 = 8`), `SET_ADDRESS(3)`, `SET_CONFIGURATION(1)`.
  5. **Live Physical LED Control & HID Report Polling:** `11/11` `HID SET_REPORT` (`0x21 0x09 0x0200 0x0000 1`) 40-bit `DATA1` commands ACKed live — **visually confirmed NumLock (`0x01`), CapsLock (`0x02`), and ScrollLock (`0x04`) LED chase on the physical Raspberry Pi Keyboard**, followed by live `EP 1 IN` boot-keyboard polling (`5` alternating `DATA0 0xC3` / `DATA1 0x4B` 8-byte reports + `8` clean `NAK`s, confirming hardware `PRE + Auto-ACK`).

> [!TIP]
> ### Final USB Milestone Closed (2026-12-17, Frozen Gate `G1` RTL)
> With **zero edits to `rtl/`** (`git diff 18493a2 HEAD -- rtl/` empty) and **zero external transceiver ICs**, ProtoSeq on the Tang Nano 20K (`60.000 MHz`) has now demonstrated live physical USB interoperability in **both roles**:
> - **USB Device Mode (`1.5` & `12 Mbit/s`):** 7 live macOS enumerations (LS HID Mouse + FS HID Mouse, CDC-ACM Serial, HID Keyboard typing `"ProtoSeq"`, MSC, USB MIDI 1.0, and Vendor Bulk `512/512` B benchmark).
> - **USB Host Mode (`12 Mbit/s` FS + `PID_PRE` `1.5 Mbit/s` LS):** Live multi-tier enumeration of a physical USB 2.0 4-port hub (`05E3:0610` `GL850G`), downstream port discovery/reset, `PID_PRE` enumeration of a Low-Speed keyboard behind the hub (`04D9:0006`), live physical NumLock/CapsLock/ScrollLock LED control, and live `EP 1 IN` HID report polling.
>
> This closes the physical USB bring-up milestone on Tang Nano 20K. Further USB throughput scaling (`~25 µs` / `~152 KB/s` Bulk + full-duplex MSC/CDC) awaits the parallel RP2040/RP2350 `PICO_HOST_BUS` carrier.


### 6.11 Replaying the host demonstration · December 18

[Play the 30-second illustrated replay](https://jfabienke.github.io/jane-street-challenge/usb-host.mp4).
The diagram shows transaction direction with compressed timing. The LED masks
come from the nine entries in the checked-in runner. The lab notes above report
11 ACKs without a per-command transcript. The replay uses the recorded totals
for reports and NAKs and makes no assumptions about keystrokes or packet order.
The demo repeats SOF(0). Continuous frame-number progression remains untested.

With Pillow and FFmpeg (libx264) installed, run the following from the repository root.

```sh
python3 scripts/demo_usb_fs_hub_kbd_hardware.py --self-test
python3 sim/scope/render_usb_host.py
```

**Corrections to the device summary.** The FS mouse runner uses
`093A:2510` and a four-byte endpoint. The bulk benchmark compared the
delivered bytes. It did not count link CRC errors or retries. The earlier
152 KB/s projection used a transaction count for a different packet size.
Treat the measured 66.4 B/s as a result for the BL616 setup only.

### 6.12 Full-speed mass storage · December 18 · offline validation

The earlier BL616 run established driver binding and `GET_MAX_LUN`. The
[probe](../../scripts/demo_usb_fs_msc_hardware.py) now fails on a stage
timeout and reports only the canned INQUIRY bytes drained from the FIFO.

The [Pico 2 implementation](../../firmware/pico-bridge/#read-only-usb-mass-storage)
adds a read-only SCSI target. Two separate tests establish the following.

1. **USB pins in Icarus.** At five clocks per bit, the first bulk command
   failed when DATA followed OUT by two bit periods. Arming RX before
   testing the endpoint flags fixed that case in the 254-word profile.
   The host model checks D+ and D− through enumeration and nine SCSI commands,
   including the five-byte status tail. A 512-byte write to LBA 33 returns
   DATA PROTECT (`07/27`). A subsequent read matches the original sector.
2. **Filesystem on macOS.** The native Rust test reconstructed all 2,880
   sectors through `READ(10)`. The image passed `fsck_msdos -n`, mounted
   read-only as **PROTOSEQ** and exposed `README.TXT`.

The mount used an image file. The next physical milestone is a mount through
the Pico, parallel bus and FPGA, followed by a matching file read. Record the
host address, USB transaction trace and filesystem result together.
