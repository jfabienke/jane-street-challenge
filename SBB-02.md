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

### 1.7 CAN frame engine (`CSR_CAN_CTRL`, 0x1A)

With stream mode and the CAN rule, `CSR_CAN_CTRL[0]` turns on a frame engine in the RX decoder that follows the frame layout from the destuffed bits: IDE (bit 13), RTR (bit 12, or 32 in an extended frame) and DLC give the end of the CRC sequence (19 or 39 + 8·min(DLC, 8) + 15, no data for RTR). It
- **resets the CRC at SOF** (`can_crc_reset` to SBB-01; set the CRC-15 polynomial `0x4599`, width 15, expect 0 and the RX CRC auto-step `CSR_RX_SHIFTER_CTRL[6]`), and checks the residue at the CRC delimiter (a registered copy of SBB-01 `crc_valid`, settled since the last CRC bit, keeps the 32-bit compare off the FPGA critical path);
- **stops destuffing after the CRC sequence** (a stuff bit owed by the last CRC bits is still removed), checks the CRC delimiter, ACK delimiter and the first six EOF bits for recessive (form error), and closes the frame after the seventh EOF bit (`CSR_CAN_STATUS[4]` frame OK) instead of the N+1-recessive rule;
- **re-synchronises on every recessive-to-dominant edge** (Timer 1 re-armed for half a bit, as at SOF), except edges it makes itself; with stuffing there is such an edge at least every 10 bits, so the sample stays in the bit with clock offsets of several percent;
- **drives the ACK slot** dominant (`[1]`) when it received a frame with a good CRC and is not the transmitter, and with `[3]` reports an ACK error when it is the transmitter and nobody acknowledged. The node is the transmitter of a frame when its TX was busy at SOF and SBB-04 has not reported `ARB_LOST` since; a node that lost arbitration receives, acknowledges and counts errors as a receiver (SBB-04 lets the engine's drive through the arbitration tri-state);
- **checks its own bits** as the transmitter (bit error, `CSR_CAN_STATUS[5]`): at each RX sample the bus must equal the bit it sent, taken from SBB-04's latency-matched delay line (`tx_mon`), except a recessive bit in the arbitration field (lost arbitration) and the ACK slot;
- on a **stuff, CRC, form, ACK or bit error** sets `CSR_CAN_STATUS[5,3:0]` and the sticky `STUFF_ERR` (trap, COND, IRQ), drops the partial RX word, sends a **6-bit active error flag** (`[2]`, error-active nodes only) and waits for 11 recessive bits (error delimiter + intermission) before it accepts the next SOF;
- keeps the **ISO 11898-1 error counters** (`CSR_CAN_TEC` 0x1C, `CSR_CAN_REC` 0x1D): a receiver error adds 1 to REC, a transmitter error adds 8 to TEC (not for the ACK error of an error-passive transmitter), a completed transmission subtracts 1 from TEC, a completed reception 1 from REC (above 127: back to 127). TEC or REC above 127 is **error passive** (`CSR_CAN_STATUS[6]`): the error flag is passive (the engine does not drive), ACK is still driven. TEC above 255 is **bus-off** (`[7]`): the line output is held recessive, no SOF is accepted, and the node leaves bus-off with both counters at 0 after 128 runs of 11 recessive bits, counted only while `CSR_CAN_CTRL[4]` allows recovery (ISO 11898-1 leaves the start of recovery to the host). Writing `CSR_CAN_CTRL[0]` = 0 clears the counters;
- with `[5]`, uses a **programmable sample point**: on SOF and every resync edge Timer 1 is armed with N − 1 − `CSR_TIMER_SAMPLE_PT` (the same bit position as Timer 0's sample strobe, which the SBB-04 arbitration comparator uses) instead of N / 2, so for example `CSR_TIMER_SAMPLE_PT` = 3 at N = 16 samples at 75 % (keep it below N − 1); the ACK / flag drive boundary follows;
- answers **overload conditions** with a 6-bit overload flag (`[2]`, also when error passive, not when bus-off): a dominant first or second intermission bit, or, as a receiver, a dominant last EOF bit (the frame still counts as received). No error is counted; the node then waits for the 8-bit overload delimiter and the intermission as after an error flag. A dominant edge in the third intermission bit is taken as SOF. The engine never requests an overload frame itself;
- drops a sample strobe that falls in the cycle that re-arms Timer 1 (it still belongs to the old bit grid), so a SOF or resync edge never yields two samples.

The engine drives the bus through the line coder output (`line_coder_out` is forced low while it drives), from bit boundary to bit boundary; the boundary is half a Timer 1 period after a sample point. `CSR_CAN_STATUS` (0x1B, read-only) is cleared with `STUFF_ERR` (microcode `STUFF_ERR_CLR` or the `CSR_IRQ_STATUS` bit 3 acknowledge).

**FPGA:** Gowin build with the full engine (fault confinement, sample point, overload): 96.6, 92.4 and 90.7 MHz on three placement seeds (≥ 90 MHz floor). Getting there took two changes: the counter events and drive requests act one cycle after the sample, and the stuffer starts a frame's run from the bit on the wire one cycle after `SHIFT_LOAD` (Limit 6a), which takes the microcode SRAM read off the stuffer's run counter (that path had held the slowest seed at 87.7-89.8 MHz).

**Verified:** `tb_proto_core` Test 16 transmits the 118-bit extended golden frame with the CRC appended by hardware (103 host bits, CRC-15 from the CRC engine stepped on the RX echo, 10-bit tail): the pad equals the 129 golden wire bits, the engine accepts its own frame (CRC residue zero, frame OK). Test 17 makes the core a receiving node on a wired-AND bus with a testbench node whose bit time is 16.5 clocks against the receiver's 16: the golden standard frame is received and acknowledged (ACK slot dominant on the bus); a frame with a flipped data bit gives a CRC error and a 6-bit error flag and no ACK; the next good frame after the error is received again; six dominant bits give a stuff error; REC follows (1, 0, 1). Test 18 makes the core a transmitter on that bus: unacknowledged frames raise TEC by 8 to error passive at 128, after which an ACK error no longer counts and the error flag is passive; a completed frame brings it back to error active; recessive bits forced dominant give bit errors up to bus-off, where the pad stays recessive; recovery happens only with `CSR_CAN_CTRL[4]` and only after 128 × 11 recessive bits; a testbench node that wins arbitration is received and acknowledged with no error counted; a frame acknowledged by the testbench node completes with TEC − 1. Test 19 moves the sample point to 75 % (the edge-to-sample delay grows by 4 clocks at N = 16, frames are still acknowledged), drives the first intermission bit or the last EOF bit dominant (the engine answers with a 6-bit overload flag and counts no error) and starts the next frame in the third intermission bit (received). Removing edge re-sync, the ACK drive, the CRC check, the 11-bit recovery wait, the post-CRC destuff stop, the CRC append, the bit error check, its arbitration-field or ACK-slot exception, the passive-ACK exception, the passive flag, the bus-off line hold, the recovery count or enable, either counter's decrement, the `ARB_LOST` receiver switch, SBB-04's drive-through after `ARB_LOST`, the sample point select or its drive boundary, either overload trigger, the intermission count, the third-bit SOF or the stale-sample drop each fails the test.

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

Measured, not estimated. Generic yosys synthesis of `sbb02_line`: **~1,390 logic cells, ~128 flops**. The first version measured ~400 cells with an 8-bit Manchester RX period; widening the period to 16 bits and adding the rising-edge lock and run-polarity options cost about 250 cells, the IrDA SIR mode about 20 cells and 2 flops, and the multi-word support (per-word `STUFF_EN`, stream continuity, CAN SOF/EOF framing) about 35 cells and 3 flops, the CAN frame engine (§1.7) about 330 cells and 30 flops, and its fault confinement (TEC, REC, bit error, bus-off recovery) about 240 cells and 37 flops, and the programmable sample point, overload frames and the registered drive requests about 110 cells and 15 flops (total ~1,390 cells, ~128 flops). Tiny Tapeout harden and FPGA results are in `tinytapeout/README.md` and `fpga/README.md`.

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
8. Multi-word frames need TX word chaining (`CSR_TX_SHIFTER_CTRL[6]`, SBB-01) and stream mode (`CSR_STUFFER_CONFIG[7]`). Without them each 32-bit word returns to idle (9 idle clocks between words with the Test 13 program) and the RX run state restarts every word. Without the CAN frame engine (§1.7), CAN RX stream mode closes a frame on N+1 recessive bits, so a run of N+1 recessive bits inside a frame ends it early (the frame then fails its CRC check rather than raising a stuff error).
9. CAN frame engine: overload frames are only answered, never requested; the CRC-error flag starts at the ACK slot (ISO 11898-1: after the ACK delimiter); every resynchronisation is a hard one (no SJW limit), and the TX bit timing (Timer 0) does not follow it; overload flags set no status bit (`CSR_CAN_STATUS` is full). Fault confinement covers the main counter rules; not implemented are REC + 8 for a dominant bit right after the node's own error flag, the + 8 rules for bit errors inside error/overload flags and for 8 dominant bits after a flag, the passive error flag's wait for 6 equal bits, and the error-passive transmitter's suspend-transmission time (the microcode decides when to retransmit). The engine does not retransmit by itself: an error traps the microcode (`STUFF_ERR`), whose handler retries.

---

## 5. Verification

| Level | Artifact | Result |
|---|---|---|
| Module bench | `sim/regress/tb_sbb02_line.sv` (CAN N=5/1/2/15, USB N=6 + NRZI, NRZI, latch, violation/clear, Manchester IEEE/inverted, T=4/5/6/8, early frame end + recovery, Manchester + stuffing, Manchester period 256/300/3052 clocks, rising-edge lock, inverted-run rule, IrDA pulse widths for both TX polarities, IrDA loopback decode and echo gate) | PASS |
| Core bench | `tb_proto_core.sv` Test 13 (stuffing waveform on the pad, Manchester half-bits + RX FIFO loopback, violation flag + ack), Test 14 (IrDA 3/16 pulses on the pad, 8N1 UART RX of the pulses into the RX FIFO), Test 15 (118-bit CAN golden frame end to end: chained TX words, CAN stream RX), Test 16 (CRC appended by hardware, CAN frame engine on the own frame), Test 17 (CAN receiving node: edge resync at a 3 % clock offset, ACK, CRC and stuff error flags, recovery, REC), Test 18 (CAN fault confinement: TEC, error passive, bit error, bus-off and recovery, lost arbitration, acknowledged frame), Test 19 (CAN sample point at 75 %, overload flags after a dominant intermission or last EOF bit, SOF in the third intermission bit), and Test 14B (real 115.2 kbit/s with /2 prescaler: 1.64 µs pulses and clean 0xA5 decode) | 23/23 PASS |
| Golden vectors | `sim/regress/tb_sbb02_golden.sv` (stimulus from `tests/oracles/gen_sbb02_golden.py`): 4 CAN frames (50 to 118 data bits) and 4 USB packets (SETUP/IN tokens, DATA0/DATA1) through the stuffer + line coder and the RX decoder, bit-exact against `can_golden.json` / `usb_golden.json`; CRC-15, CRC-5 and CRC-16 from the SBB-01 engine equal the golden CRCs; a broken CAN stuff bit raises the stuff error. Serializer-model level: frames of any length, word boundaries not covered (limit 8). | PASS |
| Regression | `sim/run_regress.sh` | PASS |
| Formal | `formal/sbb02/run_formal.sh` (yosys `sat` BMC, N, rule and run polarity free): P1-P4 stuffer (insert exactly at N, never exceeds N, no insert when disabled, run restart) and P5-P6 stuff→wire→destuff round-trip (identical data, no false violation) | PASS at depth 20 and depth 40 (no assertion violated in 40 steps, both harnesses) |
| TLA+ replay | `formal/tla/rtl_replay/run_replay.sh` (now includes SBB-02) | 68/68 |
| cocotb (top) | `tinytapeout/test/test.py::test_line_coding` | RTL PASS |
