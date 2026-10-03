# SBB-02: Line Coding & Parameterized Bit-Stuffing Engine-Let

> **Document Status:** Implemented (RTL, simulation, formal BMC, FPGA and Tiny Tapeout harden verified)  
> **Assigned Tile Footprint:** ~670 generic standard cells, ~42 flops (measured; the original ~300 estimate was low)  
> **Target Process:** IHP 130nm CMOS5L (Tiny Tapeout shuttle)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md)  
> **RTL:** `rtl/sbb02_line/` (`sbb02_line.sv` top, `sbb02_tx_stuffer.sv`, `sbb02_line_coder.sv`, `sbb02_rx_decode.sv`)

---

## 1. Architectural Overview

`SBB-02` offloads physical line modulation and run-length bit-stuffing from microcode. It sits on both sides of the SBB-01 shifters:

```
TX: SBB-01 serializer --(stuff_insert/stuff_bit)--> tx_stuffer
    SBB-01 tx_serial_out --> line_coder --> line_coder_out --> SBB-04 (pin crossbar)
RX: pin --> NRZI / Manchester decode --> destuffer --> SBB-01 deserializer
```

With every feature off, both paths are combinational pass-throughs (no added latency, no behaviour change for UART/SPI/I2C).

### 1.1 Enable model

- **TX:** `LINE_MOD_EN` (ucode bit 43) and `STUFF_EN` (bit 42) are **latched at `SHIFT_LOAD`** (bit 46) and ANDed with the CSR enable (`CSR_STUFFER_CONFIG[4]`; the line coder has no CSR enable, only its mode). The latched value holds for the whole frame, so the control bits need only be set on the load word.
- **RX:** uses the CSR enable/mode alone (the receiver is not started by a microcode word).
- Stuffing and coding apply to **autonomous-clocked** (Timer 0) frames only.

### 1.2 Line coder (`sbb02_line_coder.sv`)

`CSR_LINE_MOD_CONFIG` (0x18): `[1:0]` mode; `[2]` Manchester polarity, or IrDA TX pulse polarity (0 active high, 1 active low); `[3]` Manchester RX lock edge (0 falling, 1 rising), or IrDA RX echo gate (1 = ignore RX pulses while a TX frame is busy).

| Mode | Behaviour |
|---|---|
| `00` NRZ | Pass-through (CAN, UART, SPI). CAN uses NRZ + stuffing, never NRZI. |
| `01` NRZI | Idle level 1; toggles on logical `0`, holds on `1` (USB). |
| `10` Manchester | Two half-bit levels per bit. IEEE 802.3: `1` = low-to-high (first half `~b`, second half `b`), `0` = high-to-low. `[2]=1` inverts. Second half is launched at the Timer 0 sample strobe. |
| `11` IrDA SIR | Each `0` bit is a pulse from the start of the bit to the Timer 0 sample strobe; a `1` sends nothing (IrPHY SIR, 3/16-bit pulses). Program `CSR_TIMER_SAMPLE_PT = N - 1 - round(3N/16)` with N the Timer 0 reload. The sample point is 8 bits, so slow rates use the prescaler (115.2 kbit/s: /2, N = 217, sample point 175, 41-tick pulse = 1.64 µs; 9.6 kbit/s: /32, N = 163, sample point 131). In this mode the wire rests at the LED-off level (`[2]`) whenever no frame is active, even before the first frame. |

The coder updates on the same clock edge as `tx_serial_out`, so it adds **no latency** to the SBB-04 arbitration tap. For exact half-bits, program `CSR_TIMER_SAMPLE_PT = T/2 - 1` (T = bit period in clocks).

### 1.3 TX bit-stuffer (`sbb02_tx_stuffer.sv`)

`CSR_STUFFER_CONFIG` (0x19): `[3:0]` N (0 disables), `[4]` enable, `[5]` **rule select** (0 = CAN: stuff after N identical bits of either value; 1 = USB/HDLC-style: stuff after N consecutive `1`s only), `[6]` **run polarity** for rule 1 (1 = count `0`s and stuff a `1`, for inverted-polarity links; ignored by the CAN rule).

- At each autonomous bit strobe, if the run count reached N the stuffer inserts `~run_val` (inverted bit) for one full bit period. The serializer holds its shift register and bit counter during the stuff bit.
- The SBB-01 CRC auto-step is suppressed for stuff bits (CRC covers data bits only, as CAN/USB require).
- A pending stuff bit takes priority over the frame-end strobe, so a frame ending on a run of N gets a trailing stuff bit.
- The stuff bit itself starts the next run (CAN, N>1: count 1; USB: count 0). **CAN with N = 1 is degenerate** and is defined as "stuff after every data bit" (run count restarts at 0 after each stuff bit, in both TX and RX).

### 1.4 RX chain (`sbb02_rx_decode.sv`)

- **NRZI decode:** data = XNOR of consecutive sampled levels (idle level 1).
- **Manchester decode:** self-clocked from the pin. Locks on the first falling edge after idle, so by default the frame must start with a low-to-high wire pattern (a preamble beginning with `1` at IEEE polarity); `CSR_LINE_MOD_CONFIG[3] = 1` locks on the rising edge instead, for lines that idle low and frames that start with a `0`. It expects one edge in the middle half of each slot `[T/4, 3T/4]`; the edge direction is the data bit and every mid-bit edge re-centres the phase. A missing or duplicate edge is sync loss: the decoder returns to idle and raises `rx_abort`, which drops the partial word in the deserializer. T is taken from `CSR_TIMER1_RELOAD_HI:LO` (16 bits, 4..65535 clocks; values below 4 are forced up to 4..7), which covers wM-Bus mode S (32.768 kcps at 50 MHz: about 3,050 clocks per bit) and slower links. Manchester RX forces the deserializer into streaming (auto-armed, clocked) mode.
- **IrDA SIR decode** (mode `11`): RX pulses are active low, as transceiver RXD outputs are. A pulse that starts since the last sample strobe makes the bit a `0`; only the onset counts, so a pulse that straddles a strobe belongs to one bit. The UART start-edge detector sees the start-bit pulse's falling edge, so ordinary 8N1 auto-arm reception works unchanged. `[3] = 1` ignores pulses while a TX frame is busy (the transceiver echoes its own transmission).
- **Destuffer:** removes the stuff bit after N bits (same rule select as TX). A stuff violation (N+1 identical bits) sets the sticky `stuff_err` flag and delivers the bit as data. A trailing stuff bit after a frame ending on a run of N is consumed by the next strobe.

### 1.5 Violation flag and trap

`stuff_err` is sticky. It feeds the SBB-03 hardware trap (edge-triggered, `COND_STUFF_ERR = 1010`) and `CORE_STATUS.core_error` in SBB-07. It is cleared by microcode `STUFF_ERR_CLR` (bit 41) or by a `CSR_IRQ_STATUS` write of bit 3 (ack), which also raises `csr_error_clear` (clearing `rx_overrun` and `rx_framing_err` too).

---

## 2. Microcode Control Bitfields

| Bit | Field | Function |
|---|---|---|
| `[43]` | `LINE_MOD_EN` | Enable line modulation for the frame started by this `SHIFT_LOAD`. |
| `[42]` | `STUFF_EN` | Enable stuffing for the frame started by this `SHIFT_LOAD` (ANDed with `CSR_STUFFER_CONFIG[4]`). |
| `[41]` | `STUFF_ERR_CLR` | Clears the sticky stuff-violation flag. |

---

## 3. Area

Measured, not estimated. Generic yosys synthesis of `sbb02_line`: **~670 logic cells, ~42 flops**. The first version measured ~400 cells with an 8-bit Manchester RX period; widening the period to 16 bits and adding the rising-edge lock and run-polarity options cost about 250 cells, and the IrDA SIR mode about 20 cells and 2 flops. Tiny Tapeout harden and FPGA results are in `tinytapeout/README.md` and `fpga/README.md`.

---

## 4. Known Limits

1. Manchester RX frames must begin with a low-to-high wire pattern (preamble starting with `1` for IEEE polarity).
2. Manchester RX bit period is 4..65535 clocks.
3. If `SHIFT_LOAD` and `TIMER_START` share a word, the first TX bit is one clock longer than the rest.
4. Stuffing/coding are not applied to externally clocked (SPI-style) frames.
5. The trailing stuff bit is consumed by the next RX strobe, not flagged at frame end.
6. CAN N=1 is degenerate (see 1.3).
7. IrDA: RX pulses must be active low; the TX polarity is programmable. The first pulse of a frame is one clock longer than the rest when `TIMER_START` shares the `SHIFT_LOAD` word (well inside the IrPHY pulse tolerance). Only SIR (and MIR pulse shapes via the sample point); FIR 4-PPM is not supported. IrLAP byte stuffing (`0x7D` escape) is left to host firmware.
8. **Frames longer than one 32-bit word are not continuous on the wire.** The SBB-01 serializer ends every word with a return to idle, and the next `SHIFT_LOAD` can only follow once microcode sees the frame end: with the Test 13 program the wire idles high for 9 clocks between two 32-bit words, and the next word's first bit is one clock longer. On RX, the deserializer goes idle between streamed words, which resets the destuffer's run counter and the NRZI reference level, so a stuff bit at a word boundary is delivered as data (seen with the 129-bit extended CAN golden frame). The destuffer also has no notion of the stuffed region (CAN EOF and IFS are seven or more recessive bits and count as a violation unless microcode turns destuffing off). So stuffing, NRZI and CRC are bit-exact against the CAN and USB golden vectors (`tb_sbb02_golden`), but end-to-end CAN frames over 32 bits and USB data packets need serializer chaining (a next-word holding register) and a run state that survives word boundaries. Open.

---

## 5. Verification

| Level | Artifact | Result |
|---|---|---|
| Module bench | `sim/regress/tb_sbb02_line.sv` (CAN N=5/1/2/15, USB N=6 + NRZI, NRZI, latch, violation/clear, Manchester IEEE/inverted, T=4/5/6/8, early frame end + recovery, Manchester + stuffing, Manchester period 256/300/3052 clocks, rising-edge lock, inverted-run rule, IrDA pulse widths for both TX polarities, IrDA loopback decode and echo gate) | PASS |
| Core bench | `tb_proto_core.sv` Test 13 (stuffing waveform on the pad, Manchester half-bits + RX FIFO loopback, violation flag + ack), Test 14 (IrDA 3/16 pulses on the pad, 8N1 UART RX of the pulses into the RX FIFO), and Test 14B (real 115.2 kbit/s with /2 prescaler: 1.64 µs pulses and clean 0xA5 decode) | 16/16 PASS |
| Golden vectors | `sim/regress/tb_sbb02_golden.sv` (stimulus from `tests/oracles/gen_sbb02_golden.py`): 4 CAN frames (50 to 118 data bits) and 4 USB packets (SETUP/IN tokens, DATA0/DATA1) through the stuffer + line coder and the RX decoder, bit-exact against `can_golden.json` / `usb_golden.json`; CRC-15, CRC-5 and CRC-16 from the SBB-01 engine equal the golden CRCs; a broken CAN stuff bit raises the stuff error. Serializer-model level: frames of any length, word boundaries not covered (limit 8). | PASS |
| Regression | `sim/run_regress.sh` | PASS |
| Formal | `formal/sbb02/run_formal.sh` (yosys `sat` BMC, N, rule and run polarity free): P1-P4 stuffer (insert exactly at N, never exceeds N, no insert when disabled, run restart) and P5-P6 stuff→wire→destuff round-trip (identical data, no false violation) | PASS at depth 20 and depth 40 (no assertion violated in 40 steps, both harnesses) |
| TLA+ replay | `formal/tla/rtl_replay/run_replay.sh` (now includes SBB-02) | 68/68 |
| cocotb (top) | `tinytapeout/test/test.py::test_line_coding` | RTL PASS |
