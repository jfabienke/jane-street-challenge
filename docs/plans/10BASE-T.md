# 10BASE-T Plan

Status: plan. Item 3 below (the RX sync-word detector) is implemented and verified; items 1 and 2 are not started.
Owner of this page: the stretch target in [STRETCH_GOALS.md](../project/STRETCH_GOALS.md) §3.2 and `REQ-STR-ETH-10M-01` in [ARS.md](../architecture/ARS.md).

## 1. Goal

A 10BASE-T node without a PHY chip: the emulator drives the TD pair and samples the RD pair through magnetics, a small line driver and a comparator. The companion host MCU runs the network stack (smoltcp) and moves frames through the host bus. The demo is ARP, ICMP echo and UDP between the board and a PC or a switch port.

## 2. What runs where

| Layer | Function | Where | Status |
|---|---|---|---|
| PHY | Manchester TX (IEEE 802.3 Clause 14 polarity) | SBB-02 line coder | done |
| PHY | Manchester RX, self-clocked, re-centred on every mid-bit edge | SBB-02 RX decoder | done |
| PHY | Differential TD from two pads (TD+ and its complement) | SBB-04 crossbar | **RTL item 1** |
| PHY | Normal link pulses (100 ns every 16 ± 8 ms) | SBB-05 glitch generator on Timer 1 + SBB-04 CH0 (single-ended TD+). Pulse shape done; interval verified only at 1.0 µs (sim). **16 ms is not reachable while Timer 0 runs the bit clock**: both timers share `CSR_PRESCALER_DIV`, Timer 1 (16-bit) needs /16, Timer 0 needs /1 (§5) | **partial** (`eth_10baset.pasm`, `tb_eth_10baset.sv`) |
| PHY | TP_IDL after the last bit (TD+ high for at least 250 ns, then idle) | microcode: primed pin latch (glitchless; bench measures 500 ns / 20 clocks @ 40 MHz from the last line-coder edge) | **done** (`eth_10baset.pasm`, `tb_eth_10baset.sv`) |
| PHY | Link integrity on RX (link pulses or frames seen in the last 50-150 ms) | host, from a pin-edge timestamp or RX activity | host |
| PHY | Jabber (stop after 20-150 ms of TX) | microcode frame-length limit | microcode |
| MAC | Preamble (7 × `0x55`) and SFD (`0xD5`) on TX | host words `0x55555555`, `0xD5555555` | host + microcode |
| MAC | Find the SFD on RX at any preamble length | SBB-02 sync-word detector, pattern `0xAAAB`, 16 bits | **done (item 3)** |
| MAC | CRC-32 on TX, appended by hardware | SBB-01 CRC append on a chained word | **mechanism done**; config unverified against Ethernet IEEE 802.3 (Test 21 not built yet, §5) |
| MAC | CRC-32 check on RX (residue `0xC704DD7B`) | SBB-01 CRC, stepped on RX bits, reset by the SFD match | done (config to confirm, §5) |
| MAC | Frame end on RX (carrier loss), last partial word | SBB-02 abort + SBB-01 deserializer + layer-1 status push | **RTL item 2** (FOUNDATIONS F4) |
| MAC | SFD timestamp | SBB-05 timestamp source `11` = sync match | done |
| MAC | Inter-frame gap 9.6 µs | microcode: 96 bit times paced by Timer 0 (enforced after frame TX and collision Jam) | **done** (`eth_10baset.pasm`, `tb_eth_10baset.sv`) |
| MAC | Collision detect (RD active while TD active), 32-bit jam | microcode: RD pin level check during TX, aborts shifter, 32-bit Jam, drains FIFO, 9.6 µs IFG, Host IRQ | **sim done** (`tb_eth_10baset.sv` tests constant-level RD; real wire Manchester RD needs generic event latch, FOUNDATIONS F2/F5) |
| MAC | Backoff and retry, padding to 64 bytes, address filter | host | host |
| Upper | ARP, IPv4, ICMP, UDP | host (smoltcp) | host |

Half duplex is the default: with normal link pulses and no auto-negotiation fast link pulses, a link partner that auto-negotiates falls back to 10BASE-T half duplex by parallel detection. Collision detection is therefore required, not optional.

## 3. RTL additions

### 3.1 Inverted line-coder output (`CSR_CHx_OUT_SRC = 6`)

SBB-04 channel output source 6 = the line coder output inverted. With CH0 = source 2 on one pad and CH1 = source 6 on a second pad, the two pads swing in antiphase and form TD+/TD− for the line driver. Idle (no differential voltage) is both pads at the same level, set through the pin latch after TP_IDL. Cost: one mux input per channel. Both pads leave the same SBB-04 output register, so skew is the pad and board skew only.

### 3.2 Manchester frame end with a bit count

Today a Manchester sync loss raises `rx_abort` and the deserializer drops the partial word. A 10BASE-T frame ends exactly that way (carrier loss), so the last 1 to 3 bytes plus the CRC tail would be lost. Change: in stream mode with the sync detector locked, a sync loss after at least one payload bit pushes the partial word right-aligned and records its bit count in a read-only CSR (proposed `CSR_RX_LAST_BITS`, address 0x1F: `[5:0]` bits in the last word, `[7]` frame ended by carrier loss). The CRC residue is then checked over every bit up to the carrier loss, which is the whole frame. A sync loss before the detector locks still drops everything. Two sub-cases to test: the frame ends on a word boundary (push nothing, count 32), and the last bit's mid-bit edge is followed directly by TP_IDL (the line stays high, the decoder sees no next mid-bit edge).

> **Superseded in part by [FOUNDATIONS.md](FOUNDATIONS.md) F4 (planned):** the bit count, CRC result and carrier-loss flag move into the layer-1 tagged RX status word pushed after the last payload word, instead of a separate `CSR_RX_LAST_BITS`. A separate CSR is ambiguous once several frames are queued in the 4-word RX FIFO. The decoder behaviour above (push the partial word right-aligned on carrier loss) is unchanged.

### 3.3 RX sync-word detector (implemented)

`CSR_SYNC_PAT_HI:LO` (0x17:0x16), `CSR_SYNC_CTRL` (0x1E). Holds the decoded bits back until the last L bits equal the pattern, then lets the payload through word-aligned, resets the CRC and pulses the SFD timestamp. Details and verification in [SBB-02.md](../architecture/SBB-02.md) §1.8. For Ethernet: pattern `0xAAAB`, L = 16 (last preamble byte and the SFD, wire order), `CSR_SYNC_CTRL = 0x3F`. A receiver that locks late (the decoder needs one falling edge, the comparator may miss the first preamble bits) still finds the SFD as long as 8 preamble bits remain.

## 4. Clocking

| Clock | Clocks per bit | Manchester half-bit | Notes |
|---|---|---|---|
| 40 MHz | 4 | 2 clocks (exact) | RX accept window [T/4, 3T/4] = ±1 clock (±25 ns). Recommended for the ASIC. |
| 50 MHz | 5 | 2 / 3 clocks | Uneven halves (40 / 60 ns): about ±10 ns of TX duty distortion. RX works; TX is out of spec. Not used. |
| 60 MHz | 6 | 3 clocks (exact) | Finer RX phase (±16.7 ns window). On the ASIC the tenth harden has +3.03 ns slow-corner slack at 20 ns, so about 16.97 ns of path against 16.67 ns at 60 MHz: about 0.3 ns short at the slow corner. FPGA only for now. |

Tiny Tapeout: the demo board's RP2040 supplies the project clock; 40 MHz is a standard PLL setting (`REQ-FR-TIME-04`). FPGA: the Tang Nano 20K's 27 MHz oscillator through the Gowin PLL to 40 or 60 MHz (current FPGA Fmax 99-103 MHz over three seeds).

## 5. Microcode and host (sketch)

TX frame (host pushes the words; microcode paces):

1. Wait out the inter-frame gap: Timer 0 for 9.6 µs (384 clocks at 40 MHz).
2. Before each bit-time of the preamble, check `COND_PIN_*` on RD; if active, defer.
3. `SHIFT_LOAD` the first preamble word with `LINE_MOD_EN`, chain the second (`0xD5555555`), then the payload words; the host has padded the frame to 60 bytes. Last word: a chained CRC append (`CSR_TX_SHIFTER_CTRL[4]`), CRC-32 with `CSR_CRC_CONFIG = 0xDF` (width 32, output reflected for the LSB-first serializer, output inverted), seed `0xFFFFFFFF`. The exact config is to be confirmed bit-exact against `ethernet_golden.json` (Test 21 below); the CAN path already proves the append mechanism with output reflection.
4. While TX is busy, poll RD (`COND_PIN_HIGH/LOW` against the idle level) once per pass of the TX poll loop, about every 4 clocks (one bit time at 40 MHz), not every half bit; activity = collision: load the 32-bit jam (`0x55555555`), end, raise the IRQ; the host backs off and retries.
5. After the last bit: primed pin latch holds TD+ high, then releases to differential 0V. `tb_eth_10baset` measures 500 ns (20 clocks @ 40 MHz) and fails below 250 ns. The 550 ns upper bound used in the bench is **unsourced** (to be checked against IEEE 802.3 Clause 14) and is only a warning until it is cited.
6. Enforce 9.6 µs Inter-Frame Gap (Timer 0 for 96 bit times), restore CH0 to glitch generator, restart Timer 1, and raise Host IRQ.

Link pulses: autonomously generated by SBB-05 Hardware Glitch Generator on Timer 1 terminal count (`CSR_GLITCH_TRIGGER = 3`, `CSR_GLITCH_WIDTH = 4`, `CSR_CH0_OUT_SRC = 4`). Simulation uses 40 clocks (1.0 µs) for test speed. **16 ms is not reachable on the current RTL while Timer 0 paces bits:** 16 ms at 40 MHz is 640,000 clocks, so the 16-bit Timer 1 needs prescaler /16 (40,000 ticks), but both timers share one prescaler (`CSR_PRESCALER_DIV`, `sbb05_time.sv`) and Timer 0 needs /1 for its 4-clock bit time. Counting Timer 1 expiries in software does not help, because the glitch generator fires on every expiry. Options: switch the prescaler (/16 while idle, /1 for a frame, re-scaling Timer 0 reloads and accepting a jitter on the pulse interval), or a per-timer prescaler in a future RTL revision. Non-blocking: microcode never stalls for link pulses; the bench measures 5 clocks (125 ns) from RD release to the first TX edge.

RX: Manchester decode with Timer 1 reload = 4 (or 6), stream mode, auto-push 32-bit words LSB first (each word is four bytes in wire order, little-endian), sync detector on, CRC-32 stepped on RX bits with `CSR_CRC_CONFIG = 0x1F` and expect `0xC704DD7B`; on carrier loss (item 2) the microcode reads `COND_CRC_VALID` and the last-word bit count and pushes a status word.

Host bus throughput: one 32-bit word every 3.2 µs at 10 Mbit/s. The ASIC FIFOs are 4 words deep (12.8 µs of buffering); the host must read a word in under 3.2 µs on average. A host-bus word is 8 nibble beats with Th + Tl ≥ 7 + D clocks each, about 1.6-2 µs at 40 MHz, so the margin is under 2× and the host must be DMA-driven (RP2040 PIO + DMA). The FPGA build can use deeper FIFOs (block RAM) to remove the risk for the demo.

## 6. Board

Candidate parts, not yet validated:

- **Magnetics:** an RJ45 jack with integrated 1:1 transformers (10/100 MagJack type), so no separate transformer module.
- **TX:** two 3.3 V pads in antiphase through series resistors into the TD transformer winding, sized for 2.2-2.8 V peak differential into 100 Ω (a resistor network, or a small differential line driver for margin).
- **RX:** a fast comparator with hysteresis across the RD winding (biased at mid-rail) feeding an emulator input pad. The squelch threshold (about 300-585 mV peak per Clause 14) keeps noise from looking like carrier, which matters because carrier loss ends the frame.
- **Pins:** TD+ and TD− on two uio pads (CH0, CH1), RD on one input pad; no clock pins.

## 7. Verification plan

| Step | Bench | Checks |
|---|---|---|
| Sync detector | `tb_proto_core` Test 20, `fv_sbb02_sync` | **done**: alignment at 8/22/56 preamble bits, CRC reset, SFD timestamp, re-arm, corrupted SFD, HDLC flag hunt |
| Item 1 | `tb_sbb04_io` | source 6 is the exact complement of source 2 on another pad, same cycle |
| Item 2 | `tb_sbb01_*` + `tb_proto_core` Test 21 | frame lengths 64..1518 bytes and 1-3 trailing bytes: last word right-aligned, status word push, CRC residue; word-aligned end; sync loss before lock drops everything |
| TX frame | `tb_proto_core` Test 21 | `ethernet_golden.json` ARP frame bit-exact on the pad (preamble, SFD, payload, appended CRC-32), TP_IDL length, IFG |
| Loopback | `tb_proto_core` Test 21 | pad looped to RD: RX words equal the frame, `COND_CRC_VALID`, timestamp |
| Collision | `tb_eth_10baset`, `tb_proto_core` Test 21 | **sim level check done**: RD active during TX triggers in-flight collision trap, aborts serializer, emits 32-bit jam (`0x55555555`), asserts Host IRQ (bit 4); wire Manchester check pending event latch (FOUNDATIONS F2/F5) |
| Link pulses | `tb_eth_10baset`, `tb_eth_10baset_16ms`, `tb_proto_core` | **done**: periodic NLP beaconing, exact 100.0 ns unipolar pulse (4 clocks @ 40 MHz), full 16 ms interval verified in `tb_eth_10baset_16ms` (16,000,000 ns); autonomous resumption after clean frame and collision recovery verified in `tb_eth_10baset` |
| Gate level | cocotb `test.py` | one RX and one TX frame through `tt_um_proto_emu` |
| Hardware | Tang Nano 20K + RJ45 board | link LED on a PC NIC, ARP reply and `ping` through smoltcp on the host MCU |

## 8. Order of work

1. **Foundations F0:** Apply 10BASE-T prescaler patch for 16 ms link pulses in simulation and verify (done).
2. **Foundations F2/F5:** Event latch for wire-level Manchester RD transition/carrier and collision detection.
3. **Foundations F4 (RTL Item 2):** Carrier loss frame end pushing tagged status word to RX FIFO via `CSR_PUSH_RX_STATUS`.
4. **Foundations RTL window, decision D5 (RTL item 1):** Inverted output source 6 for differential TD−/TD+. Not part of layer 1 (F4); goes into the same batched RTL window if D5 adds it.
5. **Test 21:** Bit-exact verification against `ethernet_golden.json` (preamble, SFD, payload, appended CRC-32) and loopback.
6. **Compiler C3:** 10BASE-T wire part lowered from typed OCaml spec with prescaler switching.
7. **Board bring-up:** Tang Nano 20K + RJ45 MagJack board, smoltcp demo.

## 9. Risks

- Host bus bandwidth with 4-word ASIC FIFOs (§5): needs a DMA-driven host.
- RX at T = 4 has a ±1 clock window: a partner at the 100 ppm limit drifts well under a clock over a 1518-byte frame, because every mid-bit edge re-centres the phase, but comparator delay asymmetry eats into the window. 60 MHz on the FPGA gives margin.
- Comparator squelch and noise between frames: a false edge after carrier loss starts a decoder lock, which the sync detector then ignores (no SFD), so it costs nothing beyond a spurious abort.
- No auto-negotiation: the partner runs half duplex. Full duplex would need fast link pulses (out of scope).
