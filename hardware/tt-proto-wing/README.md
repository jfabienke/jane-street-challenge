# TT-Proto-Wing: Multi-Protocol PHY & Target Companion PMOD PCB

**Target Carrier Boards:**
1. **Tiny Tapeout Demo Board** (plugs directly into the 2×6 `UIO` bidirectional PMOD socket)
2. **Sipeed Tang Nano 20K FPGA** (connects via 2×6 PMOD ribbon / jumper header using [`fpga/constraints/tangnano20k_pico.cst`](../../fpga/constraints/tangnano20k_pico.cst) or [`fpga/constraints/tangnano20k.cst`](../../fpga/constraints/tangnano20k.cst))

**Related Documents:**
- [`SBB-04`: I/O Conditioning & Crossbar](../../SBB-04.md)
- [`SBB-07`: Host Interface & Companion Bridge](../../SBB-07.md)
- [`compiler/proto-dsl/lib/specs.ml`](../../compiler/proto-dsl/lib/specs.ml) (All 12 OCaml protocol specifications)
- [`hardware/tt-proto-wing/bom.csv`](bom.csv) (Bill of Materials)
- [`hardware/tt-proto-wing/netlist.toml`](netlist.toml) (Machine-readable netlist & pin mapping)

---

## 1. Purpose & Design Rationale

The Programmable Protocol Emulator ASIC (`tt_um_proto_emu`) exposes its 4 configurable I/O channels across the 8 bidirectional `uio[7:0]` pads (`3.3 V` CMOS push-pull or open-drain via [`rtl/sbb04_io/sbb04_io.sv`](../../rtl/sbb04_io/sbb04_io.sv)). While protocols like UART, SPI, I2C, SMBus, 1-Wire, and SENT operate directly at `3.3 V` CMOS/open-drain levels, industrial and differential wire standards require external physical layer (PHY) conditioning or target devices:

- **10BASE-T Ethernet ([`eth_10baset.pasm`](../../compiler/proto-asm/examples/eth_10baset.pasm)):** Needs complementary `TD+/TD-` differential drive through `49.9 Ω` termination and `1:1` transformer magnetics (`RJ45` MagJack), plus a fast differential comparator (`TLV3501`, `4.5 ns`) to slice incoming Manchester `RD+/RD-` waveforms onto `uio[2]`.
- **USB 1.1 Low-Speed `1.5 Mbit/s` ([`usb_ls.pasm`](../../compiler/proto-asm/examples/usb_ls.pasm)):** Needs `27 Ω` series damping resistors, a `1.5 kΩ` pull-up on `D-`, and complementary `D+`/`D-` signaling during `J`/`K` data bits while allowing `uio[1]` to force both `D- = 0` and `D+ = 0` during the 2-bit Single-Ended Zero (`SE0`) End-of-Packet delimiter.
- **CAN 2.0A/2.0B `1 Mbit/s` ([`can.pasm`](../../compiler/proto-asm/examples/can.pasm)):** Needs a `3.3 V` ISO 11898-2 transceiver (`SN65HVD230`) converting `CAN_TX` (`uio[0]`) and `CAN_RX` (`uio[5]`) to differential `CANH`/`CANL` with switchable `120 Ω` termination.
- **DMX512 (`250 kbaud`) & LIN 2.2A (`19.2 kbaud`):** Needs a `3.3 V` RS-485 transceiver (`THVD1450`) for DMX512 lighting buses and a 1-pin header for LIN/SENT/UART.
- **Self-Contained On-Board Target ICs:** Includes an on-board **SPI NOR Flash (`W25Q32JV`)**, **I2C EEPROM (`24LC64`)**, **SMBus PEC Temperature Sensor (`TMP1075`)**, and **1-Wire 64-bit ROM ID (`DS2401`)** so all baseline protocols run end-to-end on real silicon without external wiring.

---

## 2. Top-Down Mechanical & Component Layout (`65 mm × 55 mm`)

```text
                        [J_QWIIC] 4-Pin JST-SH (I2C / SMBus 3.3V)
                              +-----------+   [TP_TRIG] uio[7] Scope Turret
                              | o  o  o  o|      (O)    (O) GND
      +-----------------------+-----------+-------+------+--------------------+
      |  ( ) M3 Mount       R1 R2 (4.7k Pull-ups)        |                    |
      |                                                  |                    |
      |   +----------+     +----------+    +----------+  |    [J_ETH]         |
      |   |  U1      |     |  U2      |    |  U3      |  |    RJ45 MagJack    |
      |   | W25Q32JV |     |  24LC64  |    | TMP1075  |  |    10BASE-T        |
      |   | SPI NOR  |     |I2C EEPROM|    |SMBus PEC |  |  (1:1 Magnetics)   |
      |   | (SOIC-8) |     | (SOIC-8) |    | (SOIC-8) |  |  +--------------+  |
      |   +----------+     +----------+    +----------+  |  | [LED]  [LED] |  |
      |    uio[0,4,5,6]      uio[2,3]        uio[2,3]    |  |              |  |
      |                                                  |  |  TD+/TD-     |==|==> Ethernet
+-----+---+---+          +------------------------+      |  |  RD+/RD-     |==|==> Cat5e
| uio[0] | 1  7 | uio[4] |      SW1 (8-Way DIP)   |      |  +--------------+  |
| uio[1] | 2  8 | uio[5] |  [1] ETH_EN [5] SPI_CS |      +--------------------+
| uio[2] | 3  9 | uio[6] |  [2] USB_EN [6] I2C_PU |      |  U4: 74LVC2G240    |
| uio[3] | 4 10 | uio[7] |  [3] CAN_EN [7] 1W_PU  |      |  (TD- & D+ Inv)    |
| GND    | 5 11 | GND    |  [4] DMX_EN [8] TERM   |      |  U5: TLV3501       |
| +3V3   | 6 12 | +3V3   +------------------------+      |  (RD Comparator)   |
+-----+---+---+                                          +--------------------+
      |  J_PMOD          +----------+    +----------+    |    [J_USB]         |
      |  (2x6 Right-     |  U6      |    |  U7      |    |  USB-A / USB-C     |
      |   Angle Plug     |SN65HVD230|    | THVD1450 |    |  1.5 Mbps Low-Spd  |
      |   to TT Board)   | CAN PHY  |    |RS485/DMX |    |  +--------------+  |
      |                  | (SOIC-8) |    | (SOIC-8) |    |  | VBUS D- D+ G |==|==> USB Device
      |   +--------+     +----------+    +----------+    |  +--------------+  |
      |   |  U8    |      uio[0,5]         uio[0]        |   27R + 1.5k D- PU |
      |   | DS2401 |                                     +--------------------+
      |   | 1-Wire |     [JP_TERM] 120R  [JP_DMX] 120R   |  [J_CAN_DMX]       |
      |   | (SOT23)|       [o-o]           [o-o]         |  4-Pin Phoenix TB  |
      |   +--------+                                     |  +--------------+  |
      |     uio[0]       [J_AUX] 1x6 2.54mm Header       |  |CANH|CANL|A |B|==|==> CAN / DMX
      |  ( ) M3 Mount    [UART_TX|RX|SENT|LIN|1W|GND]    |  +--------------+  |
      +------------------+---+---+---+----+--+---+-------+--------------------+
```

---

## 3. Unified `uio[7:0]` Pin Allocation Across All 12 Protocols

| PMOD Pin | ASIC Pad | Protocol Signal Assignments (`SBB-04` Crossbar) | Companion Wing Destination |
| :---: | :---: | :--- | :--- |
| **Pin 1** | `uio[0]` | `UART_TX`, `SPI_MOSI`, `CAN_TX`, `ETH_TD+`, `USB_D-`, `1-Wire DQ`, `SENT`, `DMX_TX`, `LIN_TX` | Shared primary TX / bidirectional line routed to `U1` (`DI`), `U4` (`TD+`/`D-`), `U6` (`CAN_D`), `U7` (`RS485_DI`), `U8` (`1-Wire DQ`), and `J_AUX[1]` |
| **Pin 2** | `uio[1]` | `UART_RX`, `USB_D+` (`SE0` clamp), `SMBus_SCL`, `LIN_RX` | Routed to `J_USB` (`D+` / `SE0` gate), `U3` (`SMBus SCL`), and `J_AUX[2]` (`UART_RX` / `LIN_RX`) |
| **Pin 3** | `uio[2]` | `I2C_SCL`, `SMBus_SDA`, `ETH_RD` | Routed to `U2` (`24LC64 SCL`), `U3` (`TMP1075 SDA`), `J_QWIIC[4]`, and `U5` (`TLV3501` Ethernet `RD` comparator output via `SW1[1]`) |
| **Pin 4** | `uio[3]` | `I2C_SDA` | Routed to `U2` (`24LC64 SDA`) and `J_QWIIC[3]` |
| **Pin 7** | `uio[4]` | `SPI_SCK` | Routed to `U1` (`W25Q32JV CLK`) |
| **Pin 8** | `uio[5]` | `SPI_MISO`, `CAN_RX` | Shared RX input from `U1` (`W25Q32JV DO`, tri-stated when `CS#` high) and `U6` (`SN65HVD230 CAN_R` via `SW1[3]`) |
| **Pin 9** | `uio[6]` | `SPI_CS#` | Routed to `U1` (`W25Q32JV CS#` with `10 kΩ` pull-up `R3` to `+3.3 V`) |
| **Pin 10** | `uio[7]` | `SCOPE_TRIG` / `AUX` | Routed to `TP_TRIG` turret for oscilloscope / logic-analyzer frame trigger |
| **Pins 5, 11** | `GND` | Ground Reference | Solid bottom ground plane |
| **Pins 6, 12** | `+3V3` | `+3.3 V` Supply | Decoupled with `10 µF` bulk + `100 nF` ceramic per IC |

---

## 4. Differential Front-End Schematics (`USB 1.1` & `10BASE-T`)

```text
  =============================================================================
  A. USB 1.1 Low-Speed Differential Driver + Hardware SE0 Override
  =============================================================================

  ASIC Pad uio[0] (D- / NRZI) ----+-------------------------[27R]----> USB D-
  (OE = tx_frame_busy | EOP)      |                                     |
                                  |                                   [1.5k] (LS Pull-Up)
                                  |    +-------------+                  |
                                  +--->| 74LVC1G02   |                +3.3V
                                       |   NOR Gate  |--[27R]--------> USB D+
  ASIC Pad uio[1] (SE0 Force) -------->| ~(D- | SE0) |
  (JP_USB Pos A: direct uio[1];        +-------------+
   JP_USB Pos B: auto-diff NOR)

  =============================================================================
  B. 10BASE-T Ethernet Differential TX & Comparator RX Front-End
  =============================================================================

  ASIC Pad uio[0] (TD+) ------+-----------------------------[49.9R]---+
                              |                                       |  1:1 Magnetics
                              |   +--------------+                    |   (J_ETH RJ45)
                              +-->| 74LVC1G04    |--[49.9R]---+       +---||---> TD+
                                  | Inverter     |            +-----------||---> TD-
                                  +--------------+

                                  +--------------+
  ASIC Pad uio[2] (RD) <----------| TLV3501      |<--[100R Term]----------||<--- RD+
  (SBB-05 Event Latch)            | 4.5ns Comp   |<--[Bias 1.65V]---------||<--- RD-
                                  +--------------+
```

---

## 5. Protocol Selection Matrix (`SW1` 8-Way DIP Switch)

| Protocol (`.hex` / OCaml Spec) | `SW1[1]` `ETH_EN` | `SW1[2]` `USB_EN` | `SW1[3]` `CAN_EN` | `SW1[4]` `DMX_EN` | `SW1[5]` `SPI_CS` | `SW1[6]` `I2C_PU` | `SW1[7]` `1W_PU` | `SW1[8]` `120R` |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **1. `uart_tx` / `lin_2_2` / `sent_frame`** | OFF | OFF | OFF | OFF | OFF | OFF | OFF | OFF |
| **2. `spi_flash` (`W25Q32JV`)** | OFF | OFF | OFF | OFF | **ON** | OFF | OFF | OFF |
| **3. `i2c_eeprom` / `i2c_eeprom_looped` (`24LC64`)** | OFF | OFF | OFF | OFF | OFF | **ON** | OFF | OFF |
| **4. `smbus_pec_write` (`TMP1075`)** | OFF | OFF | OFF | OFF | OFF | **ON** | OFF | OFF |
| **5. `onewire_master` (`DS2401`)** | OFF | OFF | OFF | OFF | OFF | OFF | **ON** | OFF |
| **6. `eth_10baset` (`J_ETH` RJ45)** | **ON** | OFF | OFF | OFF | OFF | OFF | OFF | OFF |
| **7. `can_2_0b` (`SN65HVD230`)** | OFF | OFF | **ON** | OFF | OFF | OFF | OFF | **ON** |
| **8. `usb_ls` (`J_USB` Type-A/C)** | OFF | **ON** | OFF | OFF | OFF | OFF | OFF | OFF |
| **9. `dmx512` (`THVD1450` RS-485)** | OFF | OFF | OFF | **ON** | OFF | OFF | OFF | **ON** |
