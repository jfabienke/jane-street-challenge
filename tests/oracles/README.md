# Automated Protocol Oracles & Golden Vectors

Python reference models that generate and check expected waveforms, checksums and frames for seven protocol families. They share no code with the RTL.

> **Reference specs:** ISO 11898-1, USB 2.0 Ch 7 & 8, IEEE 802.3 Cl 14 & 147, ARM ADIv5, IEEE 1149.1, NXP UM10204

---

## 1. Quick check

```sh
python3 tests/oracles/verify_oracles.py
```

It ends with `ALL PROTOCOL GOLDEN ORACLES VERIFIED CLEAN (0 errors)`. [Section 5](#5-where-the-vectors-are-used) lists the RTL benches and tools that use the vectors.

---

## 2. Directory Layout

```
tests/
├── oracles/
│   ├── README.md                    # This master documentation
│   ├── generate_golden_vectors.py   # Synthesizes all protocol golden vectors to JSON
│   └── verify_oracles.py            # Automated test oracle checking all invariants & residues
└── golden_vectors/
    ├── uart_golden.json             # 8N1, 8E1, 8O1 oversampled waveforms and framing
    ├── spi_golden.json              # SPI Modes 0, 1, 2, 3 full-duplex transactions
    ├── i2c_golden.json              # START/STOP, ACK/NACK, open-drain bus waveforms
    ├── can_golden.json              # Standard/Extended CAN 2.0B frames with CRC-15 & bit-stuffing
    ├── usb_golden.json              # Low/Full-Speed SETUP/DATA0/ACK with CRC-5, CRC-16, NRZI
    ├── ethernet_golden.json         # 10BASE-T Manchester & 10BASE-T1S SPE with IEEE 802.3 CRC-32
    └── swd_jtag_golden.json         # ARM ADIv5 SWD packets & IEEE 1149.1 JTAG TAP state traversals
```

---

## 3. Protocol Oracle Specifications & Mathematical Formulations

### 3.1 UART (Universal Asynchronous Receiver-Transmitter)
* **Reference:** EIA/TIA-232-F / Standard Asynchronous Framing.
* **Framing:** 1 Start bit (`0`), 8 Data bits (LSB-first), Optional Parity bit, 1 or 2 Stop bits (`1`).
* **Parity Rules:**
  * **Even (`8E1`):** Parity bit is set such that total number of `1`s (Data + Parity) is **even**.
  * **Odd (`8O1`):** Parity bit is set such that total number of `1`s (Data + Parity) is **odd**.
* **Oversampling Clock Model:** Standard 8x oversampling ratio ($T_{\text{sample}} = T_{\text{bit}} / 8$). Receiver samples bit state on clock tick $4$ (mid-point strobe).
* **Hardware Engine Mapping:** Handled by `SBB-05` (Baud Down-Counter) and `SBB-01` (Shift In/Out).

### 3.2 SPI (Serial Peripheral Interface)
* **Reference:** Motorola SPI / Microchip Serial Flash Interface.
* **Modes:**
  | Mode | CPOL (Clock Polarity) | CPHA (Clock Phase) | Leading Edge | Trailing Edge |
  |:---:|:---:|:---:|:---:|:---:|
  | **0** | `0` (Idle Low) | `0` | Rising (Sample) | Falling (Shift) |
  | **1** | `0` (Idle Low) | `1` | Rising (Shift) | Falling (Sample) |
  | **2** | `1` (Idle High) | `0` | Falling (Sample) | Rising (Shift) |
  | **3** | `1` (Idle High) | `1` | Falling (Shift) | Rising (Sample) |
* **Framing Invariants:** Active-low Chip Select (`CS_N`) asserted at least 1/2 bit time prior to first active clock edge, and held low until trailing edge completion.
* **Hardware Engine Mapping:** `SBB-01` TX serializer (MOSI, paced by Timer 0) and RX deserializer (MISO, clocked by the SCK pad on the sampling edge); `SBB-04` SPI clock source (`CSR_CHx_OUT_SRC = 101`, mode in `CSR_IO_SPI_MODE`, [SBB-04](../../docs/architecture/SBB-04.md) §1.7) and a pin latch channel for `CS_N`.

### 3.3 I2C (Inter-Integrated Circuit)
* **Reference:** NXP UM10204 I2C-bus Specification Rev 7.0.
* **Electrical Representation:** Open-drain wired-AND topology. Logic `0` is actively driven low (pin latch command drive 0: `PIN_OE_EN = 1, PIN_OUT_VAL = 0`, or channel OE source open drain). Logic `1` is passive pull-up (command release: `PIN_OE_EN = 0, PIN_OUT_VAL = 1`; see SBB-04 §1.3).
* **Key Framing Conditions:**
  * **START Condition:** SDA transitions High-to-Low while SCL remains High.
  * **STOP Condition:** SDA transitions Low-to-High while SCL remains High.
  * **Repeated START ($S_r$):** New START generated without preceding STOP.
  * **Data Validity:** SDA must remain stable during the entire SCL High pulse; SDA only changes when SCL is Low.
  * **Acknowledge (ACK/NACK):** 9th clock pulse. Transmitter releases SDA; receiver pulls low for ACK (`0`) or leaves high for NACK (`1`).
* **Hardware Engine Mapping:** `SBB-04` Pin Driver & `SBB-03` Branch Engine.

### 3.4 CAN 2.0B (Controller Area Network)
* **Reference:** ISO 11898-1:2015 Road vehicles — Controller Area Network.
* **Identifier Formats:** Standard 11-bit ID (CAN 2.0A) and Extended 29-bit ID (CAN 2.0B).
* **CRC-15 Polynomial:**
  $$G(x) = x^{15} + x^{14} + x^{10} + x^8 + x^7 + x^4 + x^3 + 1 \quad (\mathtt{0x4599})$$
  * **Seed:** `0x0000`
  * **Receiver Residual Invariant:** Feeding data bits followed by the 15-bit CRC yields **`0x0000`**.
* **Bit-Stuffing Rule:**
  * Within SOF, Arbitration Field, Control Field, Data Field, and CRC Sequence: after **5 consecutive identical bits**, an inverted stuff bit is inserted.
  * **Delimiters (Never Stuffed):** CRC Delimiter (`1`), ACK Slot (`1`), ACK Delimiter (`1`), End-of-Frame (`7x 1`), Intermission (`3x 1`).
* **Hardware Engine Mapping:** `SBB-02` (5-bit run-length counter) & `SBB-01` (LFSR CRC engine).

### 3.5 USB 1.1 / 2.0 (Low-Speed & Full-Speed)
* **Reference:** USB 2.0 Specification, Chapters 7 (Electrical) & 8 (Protocol).
* **Signalling Rates:** Low-Speed (1.5 Mbit/s) and Full-Speed (12 Mbit/s).
* **CRC Specifications:**
  * **Token CRC-5:**
    $$G(x) = x^5 + x^2 + 1 \quad (\mathtt{0x05})$$
    Seed: `0x1F`. Remainder complemented. Transmitted MSB-first.  
    **Receiver Residual Invariant:** **`01100b`** (`0x0C`).
  * **Data CRC-16:**
    $$G(x) = x^{16} + x^{15} + x^2 + 1 \quad (\mathtt{0x8005})$$
    Seed: `0xFFFF`. Reflected in/out. Final XOR: `0xFFFF`.  
    **Receiver Residual Invariant:** **`0x800D`** (bit-reversed: `0xB001`).
* **Line Encoding:**
  * **NRZI:** Logic `0` toggles line state (J $\leftrightarrow$ K); Logic `1` maintains current state.
  * **Bit-Stuffing:** A `0` bit is inserted after **6 consecutive `1`s** to guarantee clock transitions.
  * **EOP (End-of-Packet):** Single-Ended Zero (SE0: $D+=0, D-=0$) for 2 bit times, followed by J-state for 1 bit time.
* **Hardware Engine Mapping:** `SBB-02` (NRZI & 6-bit counter) & `SBB-01` (CRC engine).

### 3.6 Ethernet (10BASE-T & 10BASE-T1S)
* **Reference:** IEEE 802.3 Clause 14 (10BASE-T) & IEEE 802.3cg Clause 147 (10BASE-T1S Single Pair Ethernet).
* **Framing:**
  * **Preamble + SFD:** 7 bytes `0x55` + 1 byte `0xD5`.
  * **Minimum Frame Length:** 64 bytes (Destination MAC [6B], Source MAC [6B], EtherType [2B], Payload [$\ge 46\text{B}$], FCS [4B]).
* **FCS (IEEE 802.3 CRC-32):**
  $$G(x) = x^{32} + x^{26} + x^{23} + x^{22} + x^{16} + x^{12} + x^{11} + x^{10} + x^8 + x^7 + x^5 + x^4 + x^2 + x + 1$$
  * Polynomial: `0x04C11DB7` (reflected: `0xEDB88320`).
  * Initial Seed: `0xFFFFFFFF`, Final XOR: `0xFFFFFFFF`. Transmitted LSB-first.
  * **Magic Residue Invariant:** Passing frame + FCS through CRC-32 yields **`0xC704DD7B`** (or `0xDEBB20E3`).
* **Physical Modulation:**
  * **10BASE-T:** Manchester (Biphase-L) modulation. Logic `1` = Low-to-High transition; Logic `0` = High-to-Low transition. Mid-bit transition guaranteed every 100 ns bit cell.
  * **10BASE-T1S:** Differential Manchester Encoding (DME) with 4B/5B PLCA symbols (`BEACON` = `11111`, `COMMIT` = `01001`, `SYNC` = `10001`).
* **Hardware Engine Mapping:** `SBB-02` (Manchester encoder) & `SBB-01` (32-bit CRC engine).

### 3.7 SWD & JTAG (Hardware Debug & Boundary Scan)
* **Reference:** ARM Debug Interface v5 Architecture (ADIv5) & IEEE 1149.1 Standard Test Access Port.
* **SWD (Serial Wire Debug):**
  * **Packet Request (8 bits):** `Start` (1) + `APnDP` (1b) + `RnW` (1b) + `A[2:3]` (2b) + `Parity` (1b) + `Stop` (0) + `Park` (1).
  * **Turnaround (Trn):** Exactly 1 clock cycle tri-state transition between host driving and target driving.
  * **Acknowledge:** 3 bits (`100b` = `ACK_OK` LSB-first).
  * **Data Phase:** 32 bits (LSB-first) + 1 Even Parity bit.
* **JTAG (IEEE 1149.1):**
  * **TAP Controller:** 16-state finite state machine controlled by TMS sampled on rising edge of TCK.
  * **TAP Reset:** 5 consecutive clocks with TMS=`1` unconditionally drives TAP to `Test-Logic-Reset`.
  * **IDCODE Readout:** Navigates `Select-DR-Scan` $\rightarrow$ `Capture-DR` $\rightarrow$ `Shift-DR` (shifts 32-bit Device ID out on TDO) $\rightarrow$ `Update-DR` $\rightarrow$ `Run-Test/Idle`.
* **Hardware Engine Mapping:** `SBB-03` Branch / Subroutine Engine & `SBB-04` Pin Driver.

---

## 4. Execution & Verification Workflow

### 4.1 Generating Fresh Vectors
To regenerate all JSON test suites from the reference oracle implementation:
```bash
python3 tests/oracles/generate_golden_vectors.py
```
Output files are written into [`tests/golden_vectors/`](../golden_vectors/).

### 4.2 Running the Oracle Verification Suite
To run the automated verification suite checking all 7 protocols against their mathematical invariants, run-length rules, and receiver residuals:
```bash
python3 tests/oracles/verify_oracles.py
```

Expected output:
```
=== [1/7] Verifying UART Golden Vectors ===
  [PASS] UART_8N1_0x55_Alternating (0x55, Parity=N, Stop=1)
  ...
=== [4/7] Verifying CAN 2.0B Golden Vectors ===
  [PASS] CAN_Std_0x123_2Bytes (ID=0x123, CRC15=0x1095, StuffedBits=1, TotalWireBits=64)
  ...
=== [5/7] Verifying USB 1.1 / 2.0 Golden Vectors ===
  [PASS] USB_SETUP_Token_Addr0_Endp0 (PID=0x2D, CRC5=0x08, Residue=01100)
  ...
=== [6/7] Verifying Ethernet Golden Vectors ===
  [PASS] ETH_10BASET_ARP_Request_Broadcast (FCS=0x67F89FE7, FrameLen=64B, ManchesterSamples=1152)
  ...
=======================================================
[SUCCESS] ALL PROTOCOL GOLDEN ORACLES VERIFIED CLEAN (0 errors).
=======================================================
```

---

## 5. Where the vectors are used

| User | What it checks |
|---|---|
| [`verify_oracles.py`](verify_oracles.py) | All seven JSON files against their framing rules, checksums and receiver residues |
| [`gen_sbb02_golden.py`](gen_sbb02_golden.py) and [`tb_sbb02_golden.sv`](../../sim/regress/tb_sbb02_golden.sv) | CAN and USB bit stuffing, NRZI and CRC in the frozen RTL |
| [`compare.py`](../../sim/scope/compare.py) | Oscilloscope captures from the FPGA |
| [`gen_crc_width_vectors.py`](gen_crc_width_vectors.py) and [`tb_sbb01_crc_widths.sv`](../../sim/regress/tb_sbb01_crc_widths.sv) | The CRC engine at every width from 1 to 32 |

The JSON files also contain cases that no RTL test uses, such as 10BASE-T1S. A vector here is not a claim that ProtoSeq supports that protocol. See the [depth table](../../docs/project/PROTOCOL_DEPTH.md) for what each profile has shown.

## CRC width oracle (`gen_crc_width_vectors.py`)

Independent Python model of the SBB-01 serial Galois CRC engine. It first
checks itself against the catalogue check values for `123456789` (CRC-5/USB,
7/MMC, 8/SMBUS, 12/UMTS, 15/CAN, 16/ARC, 16/USB, 24/OPENPGP, 24/FLEXRAY-A,
32/ISO-HDLC, 32/MPEG-2, 32/BZIP2), then writes
`sim/regress/crc_width_vectors.mem`: those 12 algorithms plus random
polynomial/seed/length cases at every width 1..32 with output reflection and
final XOR on and off (268 cases). `tb_sbb01_crc_widths` replays them against
`sbb01_galois_crc`. Regenerate with `python3 tests/oracles/gen_crc_width_vectors.py`.

## SBB-02 golden-vector stimulus (`gen_sbb02_golden.py`)

Reads `tests/golden_vectors/can_golden.json` and `usb_golden.json` and writes
`sim/regress/sbb02_golden.txt` for `tb_sbb02_golden`: per vector the unstuffed
logical stream (CAN SOF..CRC, USB SYNC + PID..CRC), the golden wire bits (CAN
stuffed NRZ, USB NRZI waveform) and a CRC slice with the SBB-01 engine settings
(CAN CRC-15 `0x4599`; USB CRC-5 `0x05`/init `0x1F`/final XOR; USB CRC-16
`0x8005`/init `0xFFFF`/reflected/final XOR). Before writing, it re-derives the
stuffing (and the CAN stuff-bit indices) and the CRCs from the stream and
asserts that they match the JSON, so a mismatch in the golden files stops the
generator rather than the bench. Regenerate with
`python3 tests/oracles/gen_sbb02_golden.py`.

Note: the USB oracle starts the ones-run count at the PID, not at the last
SYNC bit as USB 2.0 §7.1.9 does. None of the four packets starts its PID with
five ones, so the vectors are unaffected.

