# Design Principles: Placement by Deadline and One Frame-Stream Contract

> **Date:** 2026-10-08  
> **Status:** proposed. Not yet adopted into ADD; the frozen documents (ARS, ADD, SBB-07, SBB-08) are unchanged.  
> **Related:** [DESIGN_ASSESSMENT.md](DESIGN_ASSESSMENT.md) (brief alignment, CAN redesign, elegance), [SBB-07.md](../architecture/SBB-07.md) (host bus), `formal/tla/README.md` (host-bus findings F1-F6), `docs/plans/OCAML-DSL.md` (compiler plan).

The two principles are mirror images. On the chip: generic primitives, with each protocol written in microcode. On the host: one frame-stream contract, with each protocol written as code on top of it.

---

## 1. Principle 1: place each action by its deadline

**Shorthand:** generic hardware within a bit, microcode within a field, host firmware per frame. The shorthand is wrong in a few places (1.4), so the rule is stated by deadline, with two companion rules.

### 1.1 Rule A: placement by deadline

Each action goes to the cheapest tier that meets its deadline.

| Tier | Reaction time | Gets the action when |
|---|---|---|
| Generic hardware | within a clock | the deadline is shorter than microcode can react |
| Microcode | a few clocks: registered condition plus the delay slot, about 60 ns at 50 MHz | the deadline is shorter than the host's guaranteed latency |
| Host firmware | **RP2040 parallel bus contract:** ~1.5–3.0 µs (0.96 µs 6-beat CSR write @ 50 MHz + 120 ns NVIC IRQ latency + Embassy task dispatch); **BL616 SPI shim baseline (measured on Tang Nano 20K):** 13.06 ms mean IRQ-to-CSR latency (11.98 ms min, 14.31 ms max), 64.7 words/s sustained FIFO rate via USB/Python | otherwise |

The host contract (~1.5–3.0 µs on RP2040 PIO) governs protocol placement; the BL616 figure (13 ms) is a functional debug baseline only.

### 1.2 Rule B: generality for hardware

A hardware feature must be a parameterised primitive used by at least two protocols. If only one protocol needs it, look for the more general primitive first. This is the brief's "programmable, not fixed-function" intent (§2.1) made checkable.

### 1.3 Rule C: data by DMA

Payload moves through the FIFOs by DMA, never by a host action per word. Example: 10BASE-T delivers a 32-bit word every 3.2 µs.

### 1.4 Where the shorthand misleads

| Case | Shorthand says | Deadline says |
|---|---|---|
| USB low-speed ACK/NAK answer | per packet → host | must answer within a few bit times → microcode |
| CAN error-passive / bus-off state | per frame → host | must be right before the next error, ≥ 11 bit times (≈ 11 µs at 1 Mbit/s) → host only if its latency is guaranteed below that, else microcode or a small generic counter |
| USB full speed at 48 MHz (4 clocks per bit) | within a field → microcode | microcode can act per byte, not per bit; some field work may need hardware help |
| 10BASE-T payload | per frame → host | the host handles frames, but words must move by DMA (Rule C) |

### 1.5 Review test

For every hardware feature: (a) is its deadline shorter than microcode can react, and (b) is it a parameterised primitive used by two or more protocols? If not, it moves to microcode or becomes a primitive.
For every microcode function: is its deadline shorter than the host's guaranteed latency? If not, it moves to host firmware.

### 1.6 Consequences

- **Audit every hardware block**, not only CAN: IrDA 3/16 pulse mode, USB SE0 handling, `sbb01_hft_filter.sv` (likeliest to fail Rule B), the glitch generator, the timestamp unit, the sync detector. The CAN frame engine already fails (plan in DESIGN_ASSESSMENT §3).
- **More microcode.** Work leaving hardware lands in microcode, and the 256-word SRAM is already the binding limit (`i2c_eeprom` 198 words, `sent_frame` 191, `smbus_pec` 131, each for one fixed transaction; `spi_flash` 13, where the engines do the work). The ISA redesign with data-driven loops (X/Y counters, out/in bit steps, wait on any condition) is what makes the principle affordable.
- **Host latency becomes a contract**, checked for every host-placed action (as the plan already does for F1-F3).
- **The compiler can derive placement.** If each action in a spec carries its deadline, the compiler places it on a tier and rejects a placement that misses the deadline, instead of the author choosing tiers by hand.

---

## 2. Principle 2: one frame-stream contract for every protocol

**Statement:** every protocol presents the same frame and event stream to the host, whatever implements its wire: ASIC microcode or a PIO lane.

### 2.1 What is already generic

The SBB-07 host bus carries the same operations for any protocol: CSR read/write, SRAM load, TX word push, RX word pop, DREQ and IRQ. The `HostBus` trait in `firmware/host-bus` exposes exactly these, and the TLA+ models and RTL replay check their pacing rules (F1-F6).

### 2.2 Layers

| Layer | Content | Protocol-specific? |
|---|---|---|
| 0. Transport | SBB-07 bus; **one fixed, verified PIO program** on RP2040 (or the SPI shim on BL616 / FPGA), parameterised only by beat timing and clock divider; the `HostBus` trait | No |
| 1. Frame stream (new) | framing, status, events, configuration and stated guarantees (2.3) | No |
| 2. Protocol host code | padding, retries, backoff, filtering, link state; written against layer 1 only, never against raw CSRs | Yes |

Change to the compiler plan: the PIO transport program is fixed, not generated per protocol; the compiler derives only its timing parameters.

### 2.3 Layer 1 (proposed; exact layouts to be fixed in an SBB-07 section)

| Element | Proposal |
|---|---|
| RX framing | payload words, then one **tagged status word**: bit count of the last word, CRC and error flags, optional timestamp low bits |
| TX framing | payload words with the same framing; optionally a length descriptor at the head of a frame, once the ISA can load a counter from a field |
| Events | an event-code CSR written by microcode, plus IRQ; codes declared per protocol |
| Configuration | SRAM image plus CSR initialisation table |
| Guarantees | sustained word rate of the bus, FIFO depth (4 each way), worst-case host latency (measured), DREQ direction rules |

Each protocol declares its required word rate and response deadlines; a check (a bench now, the compiler later) compares them with the layer-1 guarantees. This is Principle 1 applied to the host side.

### 2.4 Gaps it closes

- Received words carry no frame-end marker today; the last word's bit count, the CRC result and error flags sit in separate CSRs, which are ambiguous once several frames are queued in the 4-word FIFO.
- The microcode raises one IRQ bit, and event meaning is per protocol.
- No stated word rate or host-latency figure exists, so each protocol rediscovers its margin (10BASE-T: under 2×).

### 2.5 Cost

- **RTL (small):** a 33rd status bit per RX FIFO entry in SBB-06 (4 flops); the read path's 2-bit nibble tag uses only `00`/`01`, so `10`/`11` can mark status-word nibbles with no pin change; a third source for `RX_FIFO_PUSH` that builds the status word; optionally a two-direction DREQ mode.
- **Microcode:** each protocol ends a received frame by pushing the status word (10BASE-T already plans this).
- **Firmware and verification:** one generic layer-1 driver in `firmware/host-bus`; `MockHostBus` support; extend the TLA RX model (`SBB07RxStream`) so `InOrderRx` covers status words.
- **Migration:** existing demo scripts and protocol host code move onto layer 1.

### 2.6 Open decision

Full duplex: there is one DREQ pin and it reports one direction at a time (`CSR_DMA_CTRL` direction), so a full-duplex protocol must keep switching direction with CSR writes. Choose between keeping the switch and adding a two-direction DREQ mode after the host latency is measured.

### 2.7 Limits of PIO

As a wire engine, PIO handles only simple lanes (UART, SPI, WS2812): no CRC, line coding or stuffing, and 32 instructions per block shared with the transport program. A PIO lane can still implement layer 1, so a UART on PIO and a UART on the ASIC look identical to layer-2 code. That gives a clean ASIC-vs-PIO comparison for the brief's "rethink PIO/PRU" prompt (ADD §7).

---

## 3. Next steps

1. Measure worst-case host latency on the RP2040 (interrupt to completed CSR write); both principles need it.
2. Draft an ADD section adopting Principle 1 (rules A-C, review test) as the top design rule.
3. Run the hardware audit with the review test (1.5).
4. Draft the SBB-07 "Frame stream contract" section with the exact status-word layout and the TLA extension.
5. Decide on the ISA redesign (full redesign merged with CAN, timeboxed about 5 weeks, or ISA 2.5 from spare encodings); it is the enabler for Principle 1.
