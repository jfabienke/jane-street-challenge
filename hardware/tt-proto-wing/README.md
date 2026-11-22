# ProtoSeq Wing Rev B

ProtoSeq Wing connects the ASIC’s eight 3.3 V Tiny Tapeout UIO signals to Ethernet, USB low-speed, CAN, DMX and on-board targets. J1 plugs into the demo board's bidirectional Pmod. On a Tang Nano 20K, use the [FPGA pin assignments](../../fpga/constraints/tangnano20k_pico.cst) and wire all eight signals, 3.3 V and a common ground.

The PCB silkscreen, KiCad project and fabrication files use the board identifier `TT-Proto-Wing`. Open [the KiCad project](TT-Proto-Wing.kicad_pro) for the editable schematic and routed 65 × 55 mm board. F.Cu and B.Cu carry signals. In1.Cu carries ground and In2.Cu carries 3.3 V. Both planes pull back under the MagJack. The two M3 holes are unplated. The board targets a 1.6 mm four-layer FR-4 prototype.

[Board preview](TT-Proto-Wing.png) · [Schematic PDF](TT-Proto-Wing.pdf) · [Rev B fabrication and assembly files](TT-Proto-Wing-Rev-B.zip) · [Archived Rev A package](TT-Proto-Wing-Rev-A.zip) · [BOM](bom.csv) · [Pad-to-net table](netlist.toml)

## 3D views

[Connector edge](TT-Proto-Wing.png) · [Component side](renders/component-side.png) · [Pmod and switch bank](renders/pmod-side.png) · [Underside and pin labels](renders/underside.png)

Open the board in KiCad PCB Editor and select **View → 3D Viewer**. Both custom connector STEP files are included in [models](models/). Install KiCad 10’s standard footprint and 3D model libraries for the remaining components.

To rebuild all four PNGs, run `./render-views.sh` from this directory with KiCad 10 installed. To export the seven-sheet drawing, run `kicad-cli sch export pdf -o TT-Proto-Wing.pdf TT-Proto-Wing.kicad_sch`. The checked-in PDF was exported with KiCad 10.0.8.

## Connectors

| Ref | Connection | Mating contacts |
|---|---|---|
| J1 | Samtec 2×6 right-angle male Pmod | 1–4 = UIO0–3, 7–10 = UIO4–7, 5/11 = GND, 6/12 = 3.3 V |
| J2 | HanRun HR911105A MagJack | Discrete 10BASE-T TX and RX. Jack LEDs are open. |
| J3 | Molex USB Type-A host | 1 = switched 5 V, 2 = D−, 3 = D+, 4 = ground |
| J4 | METZ CONNECT 4-position screw terminal | 1 = CANH, 2 = CANL, 3 = DMX A, 4 = DMX B. TP3 supplies a field ground reference. |
| J5 | Qwiic, 1 mm JST-SH | 1 = GND, 2 = 3.3 V, 3 = local SDA, 4 = local SCL. SW1.6 connects them to UIO3 and UIO2. |
| J6 | 3.3 V logic header | 1 = UIO0/TX, 2 = UIO1/RX, 3 = UIO0/SENT, 4 = UIO1/LIN logic, 5 = 1-Wire DQ, 6 = GND |
| J7 | External regulated USB supply | 1 = +5 V, 2 = GND. The Pmod supplies only the 3.3 V circuitry. |

J1 uses Tiny Tapeout's peripheral numbering on both the schematic and copper. The square pad is mating contact 1. The terminal pin numbers and J7 polarity are also marked on the board underside. J6 exposes logic levels. An automotive LIN bus needs an external LIN transceiver.

## Mode selection

Start with all eight switches open and all shunts removed. Stop and reset the core before changing protocol. Enable only the switch and shunts for the selected row. Add termination only when this board is a bus endpoint.

| Mode | Switches and shunts | Electrical behavior |
|---|---|---|
| Ethernet | SW1.1 on, JP1 fitted | U4 enables both TX legs. U5 slices the biased and terminated receive pair onto UIO2 through JP1. Remove JP1 for other modes. |
| USB host | SW1.2 on, shunts across JP2 **1–2 and 3–4**, regulated 5 V at J7 | U11 switches and current-limits VBUS. D− uses UIO4 and D+ uses UIO5. Both have 15 kΩ host pulldowns. Leave SW1.5 open to deselect the SPI flash. Remove both data shunts when changing modes. |
| CAN | SW1.3 on, JP3 fitted | U6 leaves standby and U13 connects TX/RX. JP3 supplies recessive TX bias. SW1.8 adds 120 Ω across CANH/CANL. With CAN off, other UIO0 activity cannot drive the bus. |
| DMX transmit | SW1.4 on | U7 enables the RS-485 driver. JP4 adds 120 Ω if needed. |
| SPI NOR | SW1.5 on | Connects UIO6 to flash CS#. The flash releases MISO when deselected. |
| I²C | SW1.6 on | U14 connects SDA and SCL to the local 4.7 kΩ pull-ups, Qwiic, 24LC64 at 0x50 and TMP1075 at 0x48. Opening SW1.6 disconnects both signals from the carrier. Read the sensor's temperature register at 0x00. The PMBus PEC demo uses a different target transaction. |
| 1-Wire | SW1.7 on | Connects UIO0 to the locally pulled-up DS2401 DQ. The TO-92 formed-lead device has ground on pad 1 and data on pad 2. |
| UART / SENT / external logic | All off | Use J6 and TP2 ground. TP1 exposes UIO7. |

## Board microcode

Use the [Rev B USB host image](profiles/usb_ls_revb.hex) at **24 MHz** and the [Ethernet image](profiles/eth_10baset.hex) at **40 MHz**. Start from a reset core and apply the timer and CRC settings from the corresponding RTL bench. Rev A boards use the [original USB image](profiles/usb_ls.hex) on UIO0/1. Ethernet uses the same image on both revisions.

The Rev B USB profile waits for the low-speed device pull-up on D−. It debounces attach for at least 100 ms, drives both lines low for at least 10 ms, then allows at least 10 ms of recovery before transmitting queued data. A receive timeout returns the port to attach detection. UIO7 selects inverted D− through U15/U12 during data. UIO5 takes over D+ during EOP and receive. On Ethernet, UIO7 enables the inverted transmit leg during data and collision jam.

Run the board tests from the repository root with Cargo, Verilator and a C++ toolchain installed. The script reassembles all three images, compares the binaries, and exercises both USB board revisions and Ethernet against the frozen core. The Rev B USB bench starts with an empty port, injects attach bounce, checks reset and recovery, and transmits again after a mid-packet unplug. A separate case removes the device before the final J and checks for a tagged error.

```sh
./hardware/tt-proto-wing/test-profiles.sh
```

To assemble the [Rev B USB source](profiles/usb_ls_revb.pasm) separately:

```sh
cargo run -q --manifest-path compiler/proto-asm/Cargo.toml -- \
  hardware/tt-proto-wing/profiles/usb_ls_revb.pasm -o /tmp/usb_ls_revb.hex
cmp /tmp/usb_ls_revb.hex hardware/tt-proto-wing/profiles/usb_ls_revb.hex
```

## Checks and first article

The Backplane 0.16.0 local hub registered this project. The design was captured in native KiCad and routed locally with Freerouting. Backplane KiCad 10.99.0-bp.13.1 and stock KiCad 10.0.8 read the design. ERC, routed-board DRC and schematic parity were checked. To repeat the CAD checks from this directory:

```sh
kicad-cli sch erc --exit-code-violations -o /tmp/wing-erc.rpt TT-Proto-Wing.kicad_sch
kicad-cli pcb drc --schematic-parity --exit-code-violations -o /tmp/wing-drc.rpt TT-Proto-Wing.kicad_pcb
```

The Rev B ZIP contains both paste layers, top and bottom assembly drawings, and placement data with the board side for each SMD. **C5, R10 and R11 mount on the underside.** TP4 is an exposed probe pad on the component side.

Rev B awaits physical bring-up. Start with the board disconnected and check continuity on both J1 power and ground contacts. Then apply current-limited 3.3 V with all modes off and check CAN standby. Verify J7 polarity and switched VBUS separately.

| Interface | First-article measurement |
|---|---|
| USB LS | With the target unplugged, confirm D− and D+ both settle low. Attach a low-speed peripheral and scope both lines through reset, data, EOP and turnaround. Measure rise/fall times with the intended cable and load. |
| Ethernet | With RD− at 1.65 V, the 1 kΩ / 10 kΩ network sets the nominal RX threshold about 150 mV above RD−. The routed RX_REF net measures 4.46 mm across both signal layers. Compare TP4 (U5 output) to the receive pair during idle, link pulses and traffic. Probe R7/R8 and measure loaded TX amplitude and eye at the jack. |
| I²C | With SW1.6 open, toggle local SDA/SCL at J5 and confirm the carrier pins stay independent. Close SW1.6 and read the EEPROM and temperature sensor at 0x50 and 0x48. |

## Component references

- U14 uses both channels of a normally open bilateral switch. R26 holds both control pins low when SW1.6 is open. [TI SN74LVC2G66 pin functions](https://www.ti.com/lit/ds/symlink/sn74lvc2g66.pdf)
- SW1 uses the full-pitch, through-hole CTS 210-8LPST. [CTS 210 series](https://www.ctscorp.com/Product-Series/210.htm)

- The project-local Pmod footprint comes from Tiny Tapeout commit `9ee6345`, with board-edge silk trimmed and the STEP path updated. Its license is in `TT_Pmod.pretty/LICENSE`. [Tiny Tapeout peripheral footprint](https://github.com/TinyTapeout/kicad-tinytapeout-pmod-lib/tree/9ee6345a6153ca20004fca47eec910166af836d7)
- J2 uses the exact HR911105A STEP model from the JLCEDA/EasyEDA Official Library (C12074). The footprint applies a (+4.445, −6.555, 0) mm offset. The twelve signal and LED lead centers agree with the pads within 0.015 mm. The STEP model reaches 13.84 mm above the board. HanRun's Rev A/6 drawing gives 13.30 mm for dimension C. Check a physical sample before freezing enclosure clearance. [EasyEDA component](https://easyeda.com/component/98f7ca62f47e0043e9aec7981d9b59d0) · [HanRun drawing](https://hrdzcn.oss-cn-beijing.aliyuncs.com/202601/26c2884b07a6bfa.pdf)
- J4 uses a project-built STEP model of METZ CONNECT 31059104 (RT06304HBWC). Its black housing measures 14 × 6.5 × 8.2 mm. The four solder pins are on 3.5 mm centers. Screw recesses, wire entries and clamp details approximate the product illustration. METZ lists its own four-pole CAD download under **3D-Data (3D_RT06304HBWC)** and requires registration. [METZ product and CAD listing](https://www.metz-connect.com/home/products/device-connectivity/pc-board-terminal-blocks/screw-type-terminal-blocks.7f.en.html?id=310591) · [Dimension drawing](https://www.metz-connect.com/products/file/8a8a80eaa1b9885701a1c734811209be.de.0/871553.PNG)
- The receive comparator, USB selector and power switch use their DBV package pin numbers. [TLV3501](https://www.ti.com/lit/ds/symlink/tlv3501.pdf) · [SN74LVC1G3157](https://www.ti.com/lit/ds/symlink/sn74lvc1g3157.pdf) · [TPS2051B](https://www.ti.com/lit/ds/symlink/tps2051b.pdf)

### Connector model sources

The original [HR911105A STEP](models/HR911105A.step) is included with its [library notice](models/HR911105A-notice.txt). Its SHA-256 is `a858aa00fec9bcfc9694e33d1f41fc26de2eb34ce7a6147155dd4546b28899ca`. [Upstream STEP download](https://modules.easyeda.com/qAxj6KHrDKw4blvCG8QJPs7Y/269ece015cf14129b359f9a66aa2dc0d)

The [four-pole terminal STEP](models/RT06304HBWC.step) includes the housing, screws, clamps and pins. The [Open Cascade generator](models/generate_terminal.py) records the geometry in millimetres and can regenerate the assembly with `uv run --python 3.12 --with cadquery-ocp-novtk==8.0.1.1.0 models/generate_terminal.py models/RT06304HBWC.step`.
