# IEEE 802.3 10BASE-T Ethernet Physical Layer Specification

> **Target Standard:** IEEE 802.3 Clause 14 (10BASE-T Physical Layer)  
> **Signalling Rate:** 10.000 Mbit/s ± 0.01% (Bit period $T = 100 \text{ ns}$)  
> **Line Encoding:** Manchester Phase Modulation (Biphase-L)  
> **Medium:** Unshielded Twisted Pair (UTP) differential lines: TX+ / TX- and RX+ / RX-  

---

## 1. Manchester Line Modulation

In Manchester encoding, each 100 ns bit slot has a transition in the exact middle ($50 \text{ ns}$):

```
Bit '1': Low level for first 50 ns, High level for second 50 ns (Rising Edge at midpoint)
Bit '0': High level for first 50 ns, Low level for second 50 ns (Falling Edge at midpoint)
```

```
       +----+          +----+
Bit 1: |    |   Bit 0: |    |
   ----+    +---   ----+    +---
       ^ 50ns          ^ 50ns
      (Rising)        (Falling)
```

- **Self-Clocking:** Guarantees at least one edge transition per bit period, preventing DC bias and enabling clock recovery.
- **End-of-Packet (TP_IDL):** Following the final bit, the transmitter outputs a positive pulse ($300 \text{ ns}$ minimum), followed by silence.

---

## 2. Packet Framing & IEEE 802.3 MAC Frame

```
+----------------+----------------+----------------+----------------+----------------+----------------+
| Preamble (56b) |   SFD (8 bits) | Dest & Src MAC | Length / Type  |    Payload     |  FCS / CRC-32  |
| 7 bytes 0x55   |      0xD5      |    12 bytes    |    2 bytes     | 46–1500 bytes  |    4 bytes     |
+----------------+----------------+----------------+----------------+----------------+----------------+
```

### Frame Check Sequence (CRC-32):
Standard Ethernet 32-bit polynomial:
$$G(x) = x^{32} + x^{26} + x^{23} + x^{22} + x^{16} + x^{12} + x^{11} + x^{10} + x^8 + x^7 + x^5 + x^4 + x^2 + x + 1$$
- **Hex Representation:** `0x04C11DB7` (reversed: `0xEDB88320`)
- **Initial Accumulator:** `0xFFFFFFFF`
- **Final XOR:** `0xFFFFFFFF`

---

## 3. Hardware Engine-Let Mapping

- **Manchester Modulation:** Handled natively by `SBB-02` (Manchester mode generates dual-phase transitions without double instruction rate).
- **Serialization:** `SBB-01` single-cycle 32-bit barrel shifter.
- **CRC-32 Acceleration:** `SBB-01` multi-polynomial CRC engine configured for 32-bit Ethernet polynomial.
- **Pacing:** `SBB-05` down-counter tuned to $100 \text{ ns}$ (or $50 \text{ ns}$ phase edge strobe).
