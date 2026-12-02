# Live Hardware Testing via Cut-Off Cables: USB & 10BASE-T Ethernet

This document specifies the low-cost breadboard physical-layer bring-up procedure for **USB 1.1 (Low-Speed & Full-Speed)** and **IEEE 802.3 Clause 14 10BASE-T Ethernet** using sacrificial cut-off cables connected to the **Sipeed Tang Nano 20K FPGA** (`Gowin GW2AR-LV18QN88C8/I7`) running the frozen Gate `G1` core (`git diff 18493a2 HEAD -- rtl/` empty).

> [!IMPORTANT]
> ### Scope of Cut-Off Cable Bench Tests vs. Full Round-Trip Interop
> * **What cut-off cables + BL616 USB-SPI prove cleanly:**
>   1. **10BASE-T physical link-up (`10Mb/s Half Duplex, Link detected: yes`)** via autonomous `16 ms` Normal Link Pulses (`sbb05_glitch_gen`), plus `4`-word (`128`-bit) Manchester TX bursts on an oscilloscope.
>   2. **USB 1.1 Device-side attach + NRZI / 6-ones bit-stuffed `DATA0` + `SE0` EOP packets** at exact `0.000 ppm` bit rates using the Tang Nano 20K `24 MHz` (`CLK_PROFILE=24mhz`) or `48 MHz` (`CLK_PROFILE=48mhz`) `rPLL` bitstreams.
>   3. **Full Bidirectional USB 1.1 Low-Speed (`1.500 Mbit/s`) & Full-Speed (`12.000 Mbit/s`) Host Enumeration & Live HID Mouse Polling** using a sacrificial **USB-A Female** cut-off cable + 2 common 74HC DIP ICs (`74HC04` + `74HC125`) on a breadboard (§3.4 below)! Because `usb_ls_host.hex` (`24 MHz`) and `usb_fs_host.hex` (`48 MHz`) autonomously handle the 100 ms debounce, 12 ms SE0 Reset, 1.000 ms LS Keep-Alive, and hardware USB `ACK` (`SYNC 0x80 + PID 0xD2` via `SBB-01` CRC seed load) directly in silicon, full enumeration and live HID mouse clicks/movement run cleanly even over the slow BL616 USB-SPI bridge with **zero** RX FIFO overflow.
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
| `48mhz` | `/9`, `×16`, `/16` (`VCO = 768.0 MHz`) | **`48.000 MHz`** | **USB Full-Speed (`usb_fs.hex`)**: `T = 4` → **`12.0000 Mbit/s` (`0.000 ppm`)**, inside USB FS `±0.25%` spec |

Build & load an exact USB clock bitstream into Tang Nano 20K SRAM (non-destructive, zero flash wear):
```bash
make -C fpga CLK_PROFILE=24mhz prog   # exact 24.000 MHz for USB Low-Speed
make -C fpga CLK_PROFILE=48mhz prog   # exact 48.000 MHz for USB Full-Speed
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

Both `usb_ls_host.hex` (`250 / 256` words) and `usb_fs_host.hex` (`243 / 256` words) are verified end-to-end on the frozen Gate `G1` RTL (`sim/regress/tb_usb_ls_host.sv`, `sim/regress/tb_usb_fs_host.sv`) and on the `4×4` post-P&R IHP SG13CMOS5L gate-level netlist (`test_usb_ls_host_gl`, `test_usb_fs_host_gl` in `tinytapeout/test/test.py`).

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
* **Link Establishment:** `sbb05_glitch_gen` emits autonomous `~100 ns` unipolar Normal Link Pulses (`5` clocks = `99.7 ns` at `50.143 MHz`) every `~16 ms`, causing a standard 10BASE-T-capable NIC to declare **10 Mbps Half Duplex link up**.

### 4.3 Software Runner & PC Verification

```bash
# Continuous ~16 ms NLP link beacon only (brings up physical 10BASE-T link LED on NIC/switch):
python3 scripts/demo_eth_hardware.py --beacon-only

# Link beacon + 10 gapless 4-word (128-bit) Manchester bursts (for Rigol MHO954 / PHY inspection):
python3 scripts/demo_eth_hardware.py --frames 10 --interval 0.5
```

Expected host PC diagnostics:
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
