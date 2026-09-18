# Bosch CAN 2.0B Physical and Data Link Layer Specification

> **Target Standard:** ISO 11898-1 / Bosch CAN Specification 2.0 Part A & B  
> **Bus Speeds:** 125 kbit/s to 1.0 Mbit/s (Bit time $1 \mu\text{s}$ at 1 Mbit/s)  
> **Topology:** Multi-master CSMA/CD with Non-Destructive Bitwise Arbitration  
> **Bus Levels:** Dominant (Logic '0') actively overrides Recessive (Logic '1')  

---

## 1. Physical Bus Driving (Wired-AND / Open-Drain)

- **Recessive State (Logic '1'):** Bus is floating; pulled to nominal bias by terminating resistors. Transmitter driver is high-impedance (`PIN_OE_EN = 0`).
- **Dominant State (Logic '0'):** Bus is actively driven differential low (`PIN_OE_EN = 1, PIN_OUT_VAL = 0`).
- **Non-Destructive Arbitration:** While transmitting an identifier, each node reads the bus line via `SBB-04`. If a node transmits Recessive ('1') but reads Dominant ('0'), it has lost arbitration and immediately switches to receiver mode.

---

## 2. Bit-Stuffing & Framing Rules

- **Stuffing Boundary:** During transmission of SOF, Identifier, Control Field, Data Field, and CRC, after **five consecutive identical bits**, an inverted stuff bit is inserted by the hardware.
- **Fixed Delimiters (Non-stuffed):** CRC Delimiter, ACK Slot, ACK Delimiter, and End-of-Frame (7 Recessive bits) are **never stuffed**.
- **Bit-Stuff Error:** Detection of 6 consecutive identical bits during stuffed fields flags a `Stuff_Error` exception, initiating an Error Frame (6 consecutive dominant bits).

---

## 3. Frame Check Sequence (CRC-15)

The CAN 2.0 standard specifies a 15-bit CRC:
$$G(x) = x^{15} + x^{14} + x^{10} + x^8 + x^7 + x^4 + x^3 + 1 \quad (\text{Hex: } \mathtt{0x4599})$$
- Accumulator initialized to `0x0000`.
- CRC is calculated across SOF, Arbitration Field, and Data Field before bit-stuffing.

---

## 4. Hardware Engine-Let Mapping

- **Open-Drain / Tri-State OE:** Controlled by `SBB-04` with single-cycle response for arbitration readback.
- **Bit-Stuffing & Error Trapping:** `SBB-02` synchronous 5-bit run-length counter.
- **Arbitration Branching:** `SBB-03` conditional branch on `PIN_STATE != TX_BIT`.
- **CRC-15 / LFSR:** `SBB-01` configurable LFSR.
