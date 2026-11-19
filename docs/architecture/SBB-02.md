# SBB-02: Line Coding & Parameterized Bit-Stuffing Engine-Let

> **Document Status:** Implemented (RTL, simulation, formal BMC, FPGA and Tiny Tapeout harden verified)  
> **Assigned Tile Footprint:** ~1,390 generic standard cells, ~128 flops (measured; the original ~300 estimate was low)  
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

`CSR_STUFFER_CONFIG` (0x19): `[3:0]` N (0 disables), `[4]` enable, `[5]` **rule select** (0 = CAN: stuff after N identical bits of either value; 1 = USB/HDLC-style: stuff after N consecutive `1`s only), `[6]` **run polarity** for rule 1 (1 = count `0`s and stuff a `1`, for inverted-polarity links; ignored by the CAN rule), `[7]` **stream mode** for multi-word frames (§1.6).

- At each autonomous bit strobe, if the run count reached N the stuffer inserts `~run_val` (inverted bit) for one full bit period. The serializer holds its shift register and bit counter during the stuff bit.
- The SBB-01 CRC auto-step is suppressed for stuff bits (CRC covers data bits only, as CAN/USB require).
- A pending stuff bit takes priority over the frame-end strobe, so a frame ending on a run of N gets a trailing stuff bit.
- The stuff bit itself starts the next run (CAN, N>1: count 1; USB: count 0). **CAN with N = 1 is degenerate** and is defined as "stuff after every data bit" (run count restarts at 0 after each stuff bit, in both TX and RX).

### 1.4 RX chain (`sbb02_rx_decode.sv`)

- **NRZI decode:** data = XNOR of consecutive sampled levels (idle level 1).
- **Manchester decode:** self-clocked from the pin. Locks on the first falling edge after idle, so by default the frame must start with a low-to-high wire pattern (a preamble beginning with `1` at IEEE polarity); `CSR_LINE_MOD_CONFIG[3] = 1` locks on the rising edge instead, for lines that idle low and frames that start with a `0`. It expects one edge in the middle half of each slot `[T/4, 3T/4]`; the edge direction is the data bit and every mid-bit edge re-centres the phase. A missing or duplicate edge is sync loss: the decoder returns to idle and raises `rx_abort`, which drops the partial word in the deserializer. T is taken from `CSR_TIMER1_RELOAD_HI:LO` (16 bits, 4..65535 clocks; values below 4 are forced up to 4..7), which covers wM-Bus mode S (32.768 kcps at 50 MHz: about 3,050 clocks per bit) and slower links. Manchester RX forces the deserializer into streaming (auto-armed, clocked) mode.
- **IrDA SIR decode** (mode `11`): RX pulses are active low, as transceiver RXD outputs are. A pulse that starts since the last sample strobe makes the bit a `0`; only the onset counts, so a pulse that straddles a strobe belongs to one bit. The UART start-edge detector sees the start-bit pulse's falling edge, so ordinary 8N1 auto-arm reception works unchanged. `[3] = 1` ignores pulses while a TX frame is busy (the transceiver echoes its own transmission).
- **Destuffer:** removes the stuff bit after N bits (same rule select as TX). A stuff violation (N+1 identical bits) sets the sticky `stuff_err` flag and delivers the bit as data. A trailing stuff bit after a frame ending on a run of N is consumed by the next strobe.

### 1.6 Multi-word frames (TX chaining, RX stream mode)

- **TX:** with SBB-01 word chaining, each chained word carries its own `STUFF_EN` (sampled at its `SHIFT_LOAD`) and the stuff run continues across word boundaries, so a CAN frame goes out as SOF..CRC words with stuffing on followed by a tail word (CRC delimiter, ACK, EOF) with stuffing off. A stuff bit due at a word boundary is inserted before the next word starts. If stuffing switches on at a chained word, the run starts fresh there. SBB-02 resets its frame state only on a frame-starting load.
- **RX:** stream mode (`CSR_STUFFER_CONFIG[7]`) keeps the destuff run and the NRZI reference level across the deserializer's idle cycle between words; microcode `STUFF_ERR_CLR` restarts them. With the CAN rule the decoder also frames the bus: between frames it is gated (no bits are delivered while the bus idles); the first falling edge (SOF) arms Timer 1 for half a bit (`sof_sync`, hard sync, also the SFD timestamp trigger) and opens the frame; a run of N+1 recessive bits (CRC/ACK delimiters and EOF) closes it without a stuff error and completes the word in the deserializer at once with recessive bits (one per clock), so the RX FIFO holds the unstuffed frame from SOF, padded with `1`s, and the next SOF starts a new word. N+1 dominant bits inside a frame (an error flag) still raise the stuff error.
- **Verified:** `tb_proto_core` Test 15 sends the 118-bit extended CAN golden frame as five chained words (32+32+32+22 stuffed, then a 10-bit tail): the pad carries the 129 golden wire bits with no gap, and the same pad looped to the RX pin yields the 118 unstuffed bits in four RX FIFO words with no stuff error. Mutations (no chaining, no stream continuity, no EOF detection, no SOF sync, no per-word `STUFF_EN`) each fail the test. The stuffer formal harness covers chained words with free `STUFF_EN` per word.

### 1.7 CAN Stream Primitives & Unified 245-Word Transceiver Microcode (Step F6)

In accordance with Step F6 of `docs/plans/FOUNDATIONS.md`, the dedicated hardware CAN frame engine (`sbb02_can_frame` and `CSR_CAN_CTRL`/`STATUS`/`TEC`/`REC` at `0x1A`–`0x1D`) was decommissioned. Instead, a complete CAN 2.0B transceiver node is implemented in a **single unified 254-word microcode program** (`compiler/proto-asm/examples/can.pasm` $\to$ `can.hex`, 254 words $\le 256$ words; originally 245 words at F7 before adding Bus-Off 11-recessive-bit reporting) paired with composable hardware primitives across SBB-01..SBB-07 and host fault-confinement firmware (`firmware/host-bus/src/can.rs`):
- **Unified Idle Loop & Mode Switching:** In its idle loop (`idle_loop`), the unified CAN node watches both for an incoming SOF (`pin_low` on `uio[5]`) and for a queued host TX frame (`!tx_fifo_empty` when `host_flag1` / `bus_off` is clear). On SOF it enters RX mode (`CSR_IO_ARB_CTRL = 0x00`); when a TX frame is queued on an idle bus it starts transmission in arbitration mode (`CSR_IO_ARB_CTRL = 0x01`), sharing the same header/DLC/payload/CRC/ACK/EOF engine across both RX and TX.
- **Stream Framing & Edge Resynchronization (`sbb02_rx_decode.sv`):** With stream mode (`CSR_STUFFER_CONFIG[7] = 1`) and the CAN rule (`[5] = 0`, `N = 5`), `sbb02_rx_decode` gates bits between frames (`rx_gate = 1`) and emits `sof_sync` on the SOF falling edge and on every subsequent recessive-to-dominant edge inside the frame. `sof_sync` and `CSR_TIMER_RESYNC` (`0x47`, SBB-05) re-arm Timer 1 for either a half-bit (`N / 2`) or a programmable sample point (`N - 1 - CSR_TIMER_SAMPLE_PT` when `CSR_TIMER_RESYNC[3] = 1`), dropping any stale sample strobe in the re-arming cycle.
- **Unstuffed Bit-Strobe Pacing (`proto_core.sv`):** During active CAN frames, `COND_TIMER1_ZERO` evaluates `rx_dec_strobe` (the destuffed sample strobe from SBB-02). After winning arbitration (`CSR_IO_ARB_CTRL = 0x09` and `CSR_TIMER_RESYNC = 0x11` `ignore_own_tx`), SBB-02 tracks the node's own transmitted stream on `uio_out[0]` while SBB-04 continuously checks `sync_uio_in[5]` against `uio_out[0]` for bit errors (`bit_monitor_err`).
- **Variable IDE, RTR & DLC Framing (RX and TX):** Microcode samples the IDE bit (bit 13: Standard 11-bit vs. Extended 29-bit ID), the RTR bit (bit 12 for Standard, bit 32 for Extended), and each DLC bit through `CSR_COND_PIN_SEL = 8` (`rx_sampled_bit`, the registered decoded/destuffed RX bit). Remote frames (`RTR = 1`) bypass the payload and step straight into the 15-bit CRC (`loop_load 14`); data frames (`RTR = 0`) decode DLC[3:0] with a 4-level branch tree and load the matching count (`loop_load (8 * min(DLC, 8) + 15) - 1`) to walk the payload and CRC-15 bits. For TX frames of any format (`IDE`, `RTR`, `DLC 0..8, 9, 15`), `CSR_TX_SHIFTER_CTRL[7]` (`tx_auto_fifo_chain`) chains remaining TX payload words on 32-bit boundaries while `CSR_TX_FRAME_LEN` (`0x11`) in-flight commands (`[7:6] = 2'b10` CRC append with `[4]` gating on `!rx_sampled_bit`, and `[7:6] = 2'b11` unstuffed recessive tail append) append the 15-bit hardware CRC-15 residue (`crc_out`) and the 10-bit recessive tail when the last payload bit finishes shifting.
- **CRC Verification, Real Wired-AND ACK Slot & Overload/Error Flags:** After the 15th CRC bit, microcode disables bit-stuffing (`CSR_STUFFER_CONFIG = 0x80`), checks `COND_CRC_VALID` at the CRC delimiter (in RX mode), drives the ACK slot dominant in RX mode or samples the peer's dominant ACK on `uio[5]` in TX mode (no pad-4 test hook), verifies the ACK delimiter and 7-bit EOF, answers dominant EOF-7 or intermission bits with a 6-bit overload flag, and pushes a tagged Layer 1 status word via `CSR_PUSH_RX_STATUS` (`0x1F`: `0x10` FRAME_OK, `0x02` CRC_ERR, `0x04` FORM_ERR, `0x01` STUFF_ERR, `0x08` ACK_ERR, `0x20` BIT_ERR, `0x40` ARB_LOST).
- **TX Bit-Error & Arbitration Monitoring:** During the identifier/RTR arbitration window (`CSR_IO_ARB_CTRL = 0x01`), SBB-04's latency-matched comparator detects arbitration loss (`COND_ARB_LOST`, seamlessly switching the unified program into RX mode (`CSR_IO_ARB_CTRL = 0x00`) without losing a single bit) and exposes `bit_monitor_err` on `CSR_COND_PIN_SEL = 9` for active TX bit-error detection after arbitration (`CSR_IO_ARB_CTRL = 0x09`).
- **Host Fault Confinement (`firmware/host-bus/src/can.rs`):** The host driver consumes Layer 1 status words from the RX FIFO, maintains ISO 11898-1 `TEC`/`REC` counters and bus-off recovery in software, and syncs `host_flag0` (`error_passive`, `CSR_COND_PIN_SEL[6]`, condition pin 11) and `host_flag1` (`bus_off`, `CSR_COND_PIN_SEL[7]`, condition pin 12) back to the core using `HOST_FLAGS_ONLY` (`CSR_COND_PIN_SEL[5] = 1`).

**Verified:** `tb_proto_core` Tests 17, 18, and 19 all run the **identical 254-word unified transceiver image** (`can.hex`): Test 17 verifies RX on a wired-AND bus at a 16.5/16 clock offset across Standard (`DLC=2`), CRC error + 6-bit active error flag, recovery, stuff error trap, 118-bit Extended (`IDE=1, DLC=8`), and all remaining `DLC` (`0..8`, `9`, `15`) and `RTR=1` combinations (18 frame layouts total). Test 18 verifies TX across (A) 16 unacknowledged frames to error-passive, (B) passive error flag + peer-acknowledged frame (`FRAME_OK`), (C) forced bit errors to bus-off silence, (D) $128 \times 11$ recessive-bit bus-off recovery + peer-acknowledged frame, (E) arbitration loss seamlessly yielding into receiver ACK, (F) dominant bit error during passive error flag, (G) direct reception of an incoming frame from the idle loop while armed for TX, and (H) variable-length TX across all **18 frame layouts** (the 4 `can_golden.json` frames plus all 14 `IDE`/`RTR`/`DLC 0..8, 9, 15` frames from Test 17 F) verified bit-for-bit on the wire. Test 19 verifies programmable 75% sample point, overload flags, and back-to-back frames.

### 1.8 RX sync-word detector (`CSR_SYNC_CTRL`, 0x1E)

`CSR_SYNC_CTRL[0]` holds the decoded RX bits back from the deserializer until the last L bits (L = `CSR_SYNC_CTRL[4:1]` + 1, 1..16) equal the pattern in `CSR_SYNC_PAT_HI:LO` (0x17:0x16). Bit L-1 of the pattern is the first bit on the wire, bit 0 the last. The match locks the detector, and the next bit is the first bit the deserializer sees, so RX words are aligned to the payload whatever the preamble length. Examples:

| Use | Pattern | L | `CSR_SYNC_CTRL` |
|---|---|---|---|
| 10BASE-T / Ethernet: last preamble byte + SFD (`0x55`, `0xD5`, LSB first) | `0xAAAB` | 16 | `0x3F` (CRC reset on) |
| HDLC / SDLC opening flag `01111110` | `0x007E` | 8 | `0x2F` |

- The bits are taken after line decoding (NRZI, Manchester, IrDA). While hunting, the destuff run is held at zero, so a pattern with a long run (the HDLC flag's six 1s) raises no stuff error, and the run starts fresh at the first payload bit.
- A match pulses `sync_hit`. It is the SBB-05 timestamp's "SFD" source (`CSR_TIMESTAMP_CFG[1:0] = 11`) while the detector is on (otherwise that source stays the RX start edge / CAN SOF). With `CSR_SYNC_CTRL[5]`, the match also resets the CRC to its seed, so a CRC stepped on the RX bits (`CSR_RX_SHIFTER_CTRL[6]`) covers exactly the payload.
- `CSR_SYNC_CTRL[7]` (read-only) is 1 while locked. The detector re-arms (hunts again, needing L new bits) on a line abort (Manchester sync loss, which is how a 10BASE-T frame ends; CAN error), on microcode `STUFF_ERR_CLR` and when `[0]` is cleared.
- The compare runs one cycle after the bit on a registered 16-bit window (off the RX pin path), which is in time for the next bit at 2 or more clocks per bit. Cost: 24 flops and about 120 cells in SBB-02, 22 CSR flops in SBB-07.
- **Verified:** `tb_proto_core` Test 20 drives Manchester frames on the RX pin: preambles of 8, 22 and 56 bits followed by the SFD give RX words equal to the payload with nothing from the preamble, a CRC-16 reset by the match and stepped on the RX bits checks the appended CRC, the SFD timestamp is taken a fixed 5 clocks after the last SFD mid-bit edge, the CSR reads back locked during the payload and re-armed after the carrier drops; a corrupted SFD delivers nothing; a 6-bit periodic pattern (`101010`) whose re-armed window still ends in the old match needs 6 new bits; an HDLC flag hunt with zero-insertion destuffing delivers the stuffed payload aligned with no stuff error. Removing the hold, the CRC reset, the L-bit count after re-arm, the re-arm on abort, the timestamp source, the destuff-run hold, the length mask or the locked readback each fails the test. Formal harness `fv_sbb02_sync` (P8-P11) checks the detector against a reference model with free pattern, length, enable and re-arm.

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

Measured, not estimated. Following the Step F6 decommissioning of `sbb02_can_frame` (~680 logic cells and ~82 flops removed), `sbb02_line` (including 16-bit Manchester RX period, IrDA SIR mode, multi-word stream framing, and the 16-bit RX sync-word detector) synthesizes to **~830 logic cells and ~74 flops**. Tiny Tapeout harden and FPGA results are in `tinytapeout/README.md` and `fpga/README.md`.

---

## 4. Known Limits

1. Manchester RX frames must begin with a low-to-high wire pattern (preamble starting with `1` for IEEE polarity).
2. Manchester RX bit period is 4..65535 clocks.
3. If `SHIFT_LOAD` and `TIMER_START` share a word, the first TX bit is one clock longer than the rest.
4. Stuffing/coding are not applied to externally clocked (SPI-style) frames.
5. The trailing stuff bit is consumed by the next RX strobe, not flagged at frame end.
6. CAN N=1 is degenerate (see 1.3).
6a. Stuffing needs at least 2 clocks per bit: the stuff run starts one cycle after a frame-starting `SHIFT_LOAD`, from the bit then on the wire (`tx_serial_out`), and follows the autonomous next bit (`tx_next_auto`, registers and timer strobe only). This keeps the microcode SRAM read and the SHIFT_LOAD decode off the stuffer's run counter, which was the FPGA critical path.
7. IrDA: RX pulses must be active low; the TX polarity is programmable. The first pulse of a frame is one clock longer than the rest when `TIMER_START` shares the `SHIFT_LOAD` word (well inside the IrPHY pulse tolerance). Only SIR (and MIR pulse shapes via the sample point); FIR 4-PPM is not supported. IrLAP byte stuffing (`0x7D` escape) is left to host firmware.
8. Multi-word frames need TX word chaining (`CSR_TX_SHIFTER_CTRL[6]`, SBB-01) and stream mode (`CSR_STUFFER_CONFIG[7]`). Without them each 32-bit word returns to idle (9 idle clocks between words with the Test 13 program) and the RX run state restarts every word. In pure hardware CAN RX stream mode (without `can.pasm` disabling stuffing after the CRC sequence), a frame closes on N+1 recessive bits, so a run of N+1 recessive bits inside a frame ends it early (the frame then fails its CRC check rather than raising a stuff error).
9. CAN microcode (`can.pasm`): overload frames are answered (dominant intermission bit 1–2 or EOF bit 7) with a 6-bit overload flag; every resynchronisation is a hard edge re-arm of Timer 1 (`sof_sync` / `CSR_TIMER_RESYNC`), and TX bit timing (Timer 0) remains fixed. Fault confinement (`TEC`/`REC`, error-passive, bus-off) is maintained by the host driver (`firmware/host-bus/src/can.rs`) from Layer 1 status words and synced to `CSR_COND_PIN_SEL[7:6]`.
10. RX sync-word detector: at most 16 pattern bits, exact match only (no bit-error tolerance). It finds the start of a frame, not its end: the bits of a closing HDLC flag reach the deserializer (its six 1s raise the stuff error, which marks the frame end), so firmware drops the last 7 bits and checks the CRC over the payload itself. A 10BASE-T frame ends on carrier loss, which flushes or drops a partial last word (see `docs/plans/10BASE-T.md`).

---

## 5. Verification

| Level | Artifact | Result |
|---|---|---|
| Module bench | `sim/regress/tb_sbb02_line.sv` (CAN N=5/1/2/15, USB N=6 + NRZI, NRZI, latch, violation/clear, Manchester IEEE/inverted, T=4/5/6/8, early frame end + recovery, Manchester + stuffing, Manchester period 256/300/3052 clocks, rising-edge lock, inverted-run rule, IrDA pulse widths for both TX polarities, IrDA loopback decode and echo gate) | PASS |
| Core bench | `tb_proto_core.sv` Test 13 (stuffing waveform on the pad, Manchester half-bits + RX FIFO loopback, violation flag + ack), Test 14 (IrDA 3/16 pulses on the pad, 8N1 UART RX of the pulses into the RX FIFO), Test 15 (118-bit CAN golden frame end to end: chained TX words, CAN stream RX), Test 16 (CRC appended by hardware, CAN frame engine on the own frame), Test 17 (CAN receiving node: edge resync at a 3 % clock offset, ACK, CRC and stuff error flags, recovery, REC, all DLC 0..8 and DLC>8 clamp, Standard and Extended RTR=1 remote frames), Test 18 (CAN fault confinement & full 18-frame TX: TEC, error passive, bit error, bus-off and recovery, lost arbitration, acknowledged frame, idle-loop RX, and 18-frame variable-length TX), Test 19 (CAN sample point at 75 %, overload flags after a dominant intermission or last EOF bit, SOF in the third intermission bit), Test 20 (RX sync-word detector: preamble/SFD hunt, CRC reset, SFD timestamp, re-arm, HDLC flag hunt with destuffing), and Test 14B (real 115.2 kbit/s with /2 prescaler: 1.64 µs pulses and clean 0xA5 decode) | 24/24 PASS |
| Golden vectors | `sim/regress/tb_sbb02_golden.sv` (stimulus from `tests/oracles/gen_sbb02_golden.py`): 4 CAN frames (50 to 118 data bits) and 4 USB packets (SETUP/IN tokens, DATA0/DATA1) through the stuffer + line coder and the RX decoder, bit-exact against `can_golden.json` / `usb_golden.json`; CRC-15, CRC-5 and CRC-16 from the SBB-01 engine equal the golden CRCs; a broken CAN stuff bit raises the stuff error. Serializer-model level: frames of any length, word boundaries not covered (limit 8). | PASS |
| USB 1.1 Low-Speed (`1.5 Mbit/s`) Full-Core Packet Bench | `sim/regress/tb_usb_ls.sv` + `compiler/proto-asm/examples/usb_ls.pasm` (`45` words, lowered from `usb_ls_spec` in `compiler/proto-dsl/lib/specs.ml` with **zero RTL modifications** after the `F7` freeze): Step 1 verifies 32-bit `SETUP` token TX (`SYNC=0x80, PID=0x2D, ADDR=1, ENDP=0, CRC5=0x17`) NRZI waveform (`32/32` bits) + exact `2.0`-bit `SE0` (`32` clocks) + `1.0`-bit `J` (`16` clocks) EOP on `uio[1:0]`; Step 2 verifies 96-bit 3-word auto-chained `DATA0` TX with `0xFF` payload forcing hardware 6-ones bit stuffing (`96 -> 98` wire bits, `0` mismatches) + `SE0`/`J` EOP; Step 3 verifies device `ACK` (`0xD2`) handshake RX via `SBB-05` edge-resync timer (`0x15`) + `SBB-02` 8-bit `SYNC` hunter (`0x2F`) + Layer-1 tagged status word (`0x10004008`); Step 4 verifies RX 6-ones destuffing (`0xFF` + stuff bit $\to$ `0xFF`, `stuff_err=0`). | PASS |
| Regression | `sim/run_regress.sh` (29/29 benches) | PASS |
| Formal | `formal/sbb02/run_formal.sh` (yosys `sat` BMC, N, rule and run polarity free): P1-P4 stuffer (insert exactly at N, never exceeds N, no insert when disabled, run restart) and P5-P6 stuff→wire→destuff round-trip (identical data, no false violation); P8-P11 sync-word detector against a reference model (no bit delivered while hunting, `sync_hit` exactly on an L-bit match after re-arm, locked state, every bit delivered once locked) | PASS: stuffer (`fv_sbb02_stuffer`) and round-trip (`fv_sbb02_roundtrip`) rerun and verified on the current RTL at default depth 24 (~67s total, covering the maximum $N=15$ run + stuff insertion + chained-word transition in $\le 17$ steps; depth 32 was run prior to the serializer changes); sync-word harness (`fv_sbb02_sync`) verified at `SYNC_DEPTH=20` |
| TLA+ replay | `formal/tla/rtl_replay/run_replay.sh` (SBB-06/SBB-07 host bus & DMA/IRQ traces) | 68/68 |
| cocotb (top) | `tinytapeout/test/test.py::test_line_coding` | RTL PASS |
