# ProtoSeq Wing V3

ProtoSeq Wing connects the ASIC’s eight 3.3 V Tiny Tapeout UIO signals to Ethernet, USB low-speed, CAN, DMX and on-board targets. J1 plugs into the demo board's bidirectional Pmod. On a Tang Nano 20K, use the [FPGA pin assignments](../../fpga/constraints/tangnano20k_pico.cst) and wire all eight signals, 3.3 V and a common ground.

The PCB silkscreen, KiCad project and fabrication files use the board identifier `TT-Proto-Wing`. Open [the KiCad project](TT-Proto-Wing.kicad_pro) for the editable schematic and routed 65 × 55 mm board. F.Cu and B.Cu carry signals. In1.Cu carries ground and In2.Cu carries 3.3 V. Both planes pull back under the MagJack. The two M3 holes are unplated. The board targets a 1.6 mm four-layer FR-4 prototype.

[Board preview](TT-Proto-Wing.png) · [Schematic PDF](TT-Proto-Wing.pdf) · [V3 fabrication and assembly files](TT-Proto-Wing-V3.zip) · [BOM](bom.csv) · [Pad-to-net table](netlist.toml)

## What changed in V3

- **Ethernet starts disabled.** SW1.1 now connects UIO6 to the enable circuit. R6 keeps U4 and U5 off while UIO6 is released. The V3 program sets both TX legs to idle before pulling UIO6 low. C19 and C20 block sustained DC through the transmit winding. The two routed TX paths from U4 to J2 measure about 20.2 and 19.3 mm along the copper, excluding components and via barrels.
- **Ethernet RX idles high.** R11 now returns to ground. U5 sees a positive input difference at zero line voltage, so the first falling preamble edge starts clock recovery. The microcode checks for sustained low carrier and monitors both edges. A simulated idle-low input had timed out waiting for the first ARP frame.
- **USB gets a defined idle state and a fault probe.** R27 pulls UIO4 low even with JP2 removed. With JP2 fitted, R18 and R27 give D− about 15.1 kΩ to ground. U15 has a Schmitt input and D1 protects the data pair at J3. **TP5 is pulled up to 5 V. Probe it only. Never connect it directly to a 3.3 V UIO pin.**

[Archived Rev B package](TT-Proto-Wing-Rev-B.zip) · [Archived Rev A package](TT-Proto-Wing-Rev-A.zip)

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

Start with all eight switches open and all shunts removed. Disable the current mode and reset the core before changing protocols. Fit only the shunts and switches in the selected row. Add termination only at a bus endpoint.

**Never close SW1.1 and SW1.5 together.** UIO6 is both the V3 Ethernet enable and the SPI flash chip select. The switches have no mechanical interlock.

| Mode | Switches and shunts | Electrical behavior |
|---|---|---|
| Ethernet | SW1.1 on, JP1 fitted | UIO6 low enables U4 and U5. UIO0 drives TX and UIO7 gates the inverted leg. JP1 connects the receiver to UIO2. Remove JP1 for other modes. |
| USB host | SW1.2 on, shunts across JP2 **1–2 and 3–4**, regulated 5 V at J7 | U11 switches and current-limits VBUS. D− uses UIO4 and D+ uses UIO5. TP5 on the underside shows the active-low overcurrent signal. Leave SW1.5 open to deselect the SPI flash. Remove both data shunts when changing modes. |
| CAN | SW1.3 on, JP3 fitted | U6 leaves standby and U13 connects TX/RX. JP3 supplies recessive TX bias. SW1.8 adds 120 Ω across CANH/CANL. With CAN off, other UIO0 activity cannot drive the bus. |
| DMX transmit | SW1.4 on | U7 enables the RS-485 driver. JP4 adds 120 Ω if needed. |
| SPI NOR | SW1.5 on | Connects UIO6 to flash CS#. The flash releases MISO when deselected. |
| I²C | SW1.6 on | U14 connects SDA and SCL to the local 4.7 kΩ pull-ups, Qwiic, 24LC64 at 0x50 and TMP1075 at 0x48. Opening SW1.6 disconnects both signals from the carrier. Read the sensor's temperature register at 0x00. The PMBus PEC demo uses a different target transaction. |
| 1-Wire | SW1.7 on | Connects UIO0 to the locally pulled-up DS2401 DQ. The TO-92 formed-lead device has ground on pad 1 and data on pad 2. |
| UART / SENT / external logic | All off | Use J6 and TP2 ground. TP1 exposes UIO7. |

## Board microcode

| V3 mode | Image and clock | Setup |
|---|---|---|
| 10BASE-T | [V3 Ethernet](profiles/eth_10baset_v3.hex) at **40 MHz** | Use Timer 0 reload 4 and sample point 1. The [V3 patch](profiles/eth_10baset_v3.patch) adds UIO6 arming, UIO7 control and the idle-high RX convention to the [base program](../../compiler/proto-asm/examples/eth_10baset.pasm). |
| USB low-speed host | [Rev B USB](profiles/usb_ls_revb.hex) at **24 MHz** | V3 keeps the [Rev B program](profiles/usb_ls_revb.pasm) and pin map. UIO7 selects inverted D− during data. UIO5 controls D+ during EOP and receive. |

Start from reset. Use the timer and CRC settings in the corresponding benches. The [16 ms link-pulse test](../../sim/regress/tb_eth_10baset_16ms.sv) sets Timer 1 reload to 40,000 (`0x9C40`) with a divide-by-16 idle prescaler. The [ARP test](../../sim/regress/tb_eth_10baset.sv) switches Timer 1 to 4 for Manchester RX. These are separate configurations. Sustained frames also need a host that can keep up with the FIFO.

Verify the core clock before using Ethernet. The [Tang Nano build](../../fpga/Makefile) has no 40 MHz profile. Passing `CLK_PROFILE=40mhz` falls through to the default 50.143 MHz build. The generic Ethernet program lacks the V3 enable sequence.

The [USB bench](../../sim/regress/tb_usb_ls.sv) exercises attach bounce, at least 100 ms of debounce, 10 ms of reset, 10 ms of recovery and unplug during a packet. V3 adds a stress case with 5 ns of inverter delay and 35 ns of selector delay. These are simulation assumptions awaiting measurement.

From the repository root, run the following with Cargo, `patch`, Verilator and a C++ toolchain installed. The script reassembles four images, compares the results byte for byte and runs six board configurations against the frozen core.

```sh
./hardware/tt-proto-wing/test-profiles.sh
```

For legacy boards, Rev A uses the [original USB image](profiles/usb_ls.hex) on UIO0/1. Rev A and B use the [older Ethernet image](profiles/eth_10baset.hex). On Rev B, SW1.1 directly enables the drivers. Leave it open during reset and loading, and verify TX idle before closing it.

## CAD checks and assembly

Stock KiCad 10.0.8 reported zero ERC messages, DRC violations, unconnected pads or schematic parity errors for V3. The [V3 ZIP](TT-Proto-Wing-V3.zip) includes the reports. Backplane's bundled KiCad 10.99.0-bp.13.5 stopped during macOS startup, so a separate V3 check in Backplane remains open.

Repeat the checks from this directory.

```sh
kicad-cli sch erc --exit-code-violations -o /tmp/wing-erc.rpt TT-Proto-Wing.kicad_sch
kicad-cli pcb drc --schematic-parity --exit-code-violations -o /tmp/wing-drc.rpt TT-Proto-Wing.kicad_pcb
```

The V3 ZIP contains both paste layers, separate plated and unplated drill files, two assembly drawings, a BOM and 64 SMD placements. **Fit 51 on top and 13 underneath.** The bottom parts are C5, C7, C19, C20, D1, R9–R11, R16–R19 and R28. Check C14 polarity and its 150 µF, 16 V rating. TP4 is on top and TP5 is underneath.

## First-article measurements

V3 awaits physical bring-up. Check J1 power and ground continuity with the board disconnected. Apply current-limited 3.3 V with all modes off, check CAN standby and verify J7 polarity before applying USB power. The digital tests do not establish cable performance or electrical compliance.

| Interface | Measurement |
|---|---|
| Ethernet TX | Scope ETH_OFF, UIO0 and both TX legs at power-up, image load, enable and reset. Check transients with and without a cable. Measure loaded differential amplitude, droop, skew and eye at J2. Confirm link pulses and frame reception on an independent NIC. |
| Ethernet RX | At 3.3 V, expect roughly 1.58 V on RX_MID and RX_REF about 0.14 V below RD− at idle. Verify TP4 is high once enabled. Compare TP4 and the receive pair through link pulses, preamble, ARP requests and replies. |
| USB LS | With JP2 fitted and no target, confirm both lines settle low. Check switched VBUS and TP5. Scope both lines and TP1 during reset, data, EOP and turnaround with the intended cable and load. Measure edge rates and selector release. |
| I²C | With SW1.6 open, toggle local SDA/SCL at J5 and confirm the carrier pins stay independent. Close SW1.6 and read the EEPROM and temperature sensor at 0x50 and 0x48. |

## Component references

- R6 holds the [SN74LVC2G125](https://www.ti.com/lit/ds/symlink/sn74lvc2g125.pdf) output enables and [TLV3501](https://www.ti.com/lit/ds/symlink/tlv3501.pdf) shutdown input high until the Ethernet program starts.
- The USB path uses a [SN74LVC1G14](https://www.ti.com/lit/ds/symlink/sn74lvc1g14.pdf) inverter and a [PESD5V0X2UT](https://assets.nexperia.com/documents/data-sheet/PESD5V0X2UT.pdf) dual clamp with pin 3 grounded. C14 is a [Nichicon UWT1C151MCL1GS](https://www.nichicon.co.jp/series_items/catalog_pdf/ja/pdf/xja043/uwt.pdf#page=2).
- U14 uses both channels of a normally open bilateral switch. R26 holds both control pins low when SW1.6 is open. [TI SN74LVC2G66 pin functions](https://www.ti.com/lit/ds/symlink/sn74lvc2g66.pdf)
- SW1 uses the full-pitch, through-hole CTS 210-8LPST. [CTS 210 series](https://www.ctscorp.com/Product-Series/210.htm)
- The project-local Pmod footprint comes from Tiny Tapeout commit `9ee6345`, with board-edge silk trimmed and the STEP path updated. Its license is in `TT_Pmod.pretty/LICENSE`. [Tiny Tapeout peripheral footprint](https://github.com/TinyTapeout/kicad-tinytapeout-pmod-lib/tree/9ee6345a6153ca20004fca47eec910166af836d7)
- J2 uses the exact HR911105A STEP model from the JLCEDA/EasyEDA Official Library (C12074). The footprint applies a (+4.445, −6.555, 0) mm offset. The twelve signal and LED lead centers agree with the pads within 0.015 mm. The STEP model reaches 13.84 mm above the board. HanRun's Rev A/6 drawing gives 13.30 mm for dimension C. Check a physical sample before freezing enclosure clearance. [EasyEDA component](https://easyeda.com/component/98f7ca62f47e0043e9aec7981d9b59d0) · [HanRun drawing](https://hrdzcn.oss-cn-beijing.aliyuncs.com/202601/26c2884b07a6bfa.pdf)
- J4 uses a project-built STEP model of METZ CONNECT 31059104 (RT06304HBWC). Its black housing measures 14 × 6.5 × 8.2 mm. The four solder pins are on 3.5 mm centers. Screw recesses, wire entries and clamp details approximate the product illustration. METZ lists its own four-pole CAD download under **3D-Data (3D_RT06304HBWC)** and requires registration. [METZ product and CAD listing](https://www.metz-connect.com/home/products/device-connectivity/pc-board-terminal-blocks/screw-type-terminal-blocks.7f.en.html?id=310591) · [Dimension drawing](https://www.metz-connect.com/products/file/8a8a80eaa1b9885701a1c734811209be.de.0/871553.PNG)
- The receive comparator, USB selector and power switch use their DBV package pin numbers. [TLV3501](https://www.ti.com/lit/ds/symlink/tlv3501.pdf) · [SN74LVC1G3157](https://www.ti.com/lit/ds/symlink/sn74lvc1g3157.pdf) · [TPS2051B](https://www.ti.com/lit/ds/symlink/tps2051b.pdf)

### Connector model sources

The original [HR911105A STEP](models/HR911105A.step) is included with its [library notice](models/HR911105A-notice.txt). Its SHA-256 is `a858aa00fec9bcfc9694e33d1f41fc26de2eb34ce7a6147155dd4546b28899ca`. [Upstream STEP download](https://modules.easyeda.com/qAxj6KHrDKw4blvCG8QJPs7Y/269ece015cf14129b359f9a66aa2dc0d)

The [four-pole terminal STEP](models/RT06304HBWC.step) includes the housing, screws, clamps and pins. The [Open Cascade generator](models/generate_terminal.py) records the geometry in millimetres and can regenerate the assembly with `uv run --python 3.12 --with cadquery-ocp-novtk==8.0.1.1.0 models/generate_terminal.py models/RT06304HBWC.step`.
