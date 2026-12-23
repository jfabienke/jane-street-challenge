# Architecture Definition Document (ADD): Programmable Protocol Emulator ASIC

> **Document Status:** Release 2.5, as built (2026-12-23). Release 2.4 set the architecture. This release records the submitted 4×4 layout and the verification that was actually done. The RTL has been frozen since 2026-10-25 (`18493a2`).  
> **Architecture Domain:** Technology, Application & Silicon Microarchitecture  
> **Target Substrate:** IHP 130nm SG13CMOS5L (Tiny Tapeout shuttle, 4×4 tiles)  
> **On-Chip Memory:** Tiny Tapeout 256×64 Single-Port SRAM Macro (4×1 Tile Footprint)  
> **Companion Processing Unit:** RP2040 / RP2350 Microcontroller running Async Rust (`embassy-rp`) with PIO-Assisted DMA  
> **Companion Specification:** [Architecture Requirements Specification (ARS)](ARS.md)  
> **Primary References:** [STRETCH_GOALS.md](../project/STRETCH_GOALS.md), [docs/reviews/REVIEW-3.md](../reviews/REVIEW-3.md), [SBB-01.md](SBB-01.md)–[SBB-09.md](SBB-09.md)  

---

## 1. Executive Summary

This document defines the target hardware and software architecture for a general-purpose, open-source microcoded protocol emulator ASIC, submitted to the **Jane Street Protocol Emulator ASIC Competition**.

Traditional embedded platforms implement serial wire protocols either through fixed-function silicon peripherals (which cannot adapt to custom or proprietary framing post-fabrication) or through software bit-banging on microcontrollers (which suffer from CPU starvation, execution jitter, and severe throughput limits). This design bridges that divide by implementing an ultra-compact, cycle-accurate VLIW execution engine coupled to dedicated hardware primitives ("engine-lets") fabricated on the **IHP 130nm CMOS5L** open-source process via **Tiny Tapeout**.

The architecture employs a modern **Data Processing Unit (DPU) co-design pattern**:
- **Data-Plane (ASIC Silicon):** Real-time nanosecond-level physical transformations (serialization, dynamic bit reversal, programmable Galois CRC calculation, NRZI/Manchester line modulation, parameterized run-length bit-stuffing, and autonomous dual-shifter hardware execution for true full-duplex streaming) execute directly in hardware engine-lets ([SBB-01](SBB-01.md) through [SBB-06](SBB-06.md)).
- **Control-Plane (Companion MCU):** High-level packet framing, session states, protocol reassembly, and host communications are executed asynchronously by an on-board RP2040/RP2350 microcontroller running Embassy async Rust, streaming data over dedicated, collision-free DMA channels via [SBB-07](SBB-07.md).

```
+-----------------------------------------------------------------------------------------+
|                                    DPU CO-DESIGN SYSTEM                                 |
|                                                                                         |
|  +-------------------------------------+      Tiny Tapeout Pad Ring (24 Pins)           |
|  |  Host DPU: RP2040 / RP2350          |                                                |
|  |  Dual ARM Cortex-M0+/M33            |      ui_in[7:0]  (Host Ingress Stream)         |
|  |  Embassy Async Rust Runtime         | ===> ui_in[7]: HOST_STROBE                     |
|  |  Zero-Copy Packet Ring Buffers      |      ui_in[6]: HOST_CMD_DATA_N (1=Cmd, 0=Data) |
|  |  Session & Transport State Machines |      ui_in[5:0]: HOST_PAYLOAD[5:0]             |
|  +-------------------------------------+                                                |
|                    ^                   |      uo_out[7:0] (Host Egress & Flow Control)  |
|                    | PIO DMA Stream    | <=== uo_out[7]: IRQ_LINE (Interrupt Strobe)    |
|                    v                   |      uo_out[6]: HOST_DREQ (Dedicated DREQ)     |
|  +-------------------------------------+      uo_out[5:0]: ASIC_DATA_OUT[5:0]           |
|  |  Data-Plane ASIC: IHP 130nm CMOS5L (4x4 Tile Grid, 17,984 Placed Standard Cells)     |
|  |                                                                                      |
|  |  [SBB-07] Host Bus Bridge & 128-CSR <---> [SBB-06] Split TX/RX FIFOs (4x32 each)     |
|  |  [SBB-05] Dual Timers & Frac-N Baud <---> [SBB-03] Sequencer & Delay Slot Engine     |
|  |  [SBB-01] Dual Shifter & Galois CRC <---> [SBB-02] Line Coder & Run Stuffer          |
|  |  [SBB-04] Crossbar Matrix & Filter  <---> 256x64 Single-Port SRAM Macro (4x1)        |
|  +--------------------------------------------------------------------------------------+
|                                       ||                                                |
|                                       v                                                 |
|                         uio[7:0] (8 Bidirectional Channels)                             |
|                           [Configured via SBB-04 Crossbar]                              |
+-----------------------------------------------------------------------------------------+
```

---

## 2. System Scope & Context

### 2.1 Boundary Definitions
- **In-Scope:** RTL microarchitecture, engine-let decomposition, 64-bit VLIW microcode ISA with embedded immediate operands, 256×64 SRAM macro bootloading, 128-entry byte CSR map, OCaml protocol-specification front end (`compiler/proto-dsl`) with a Rust microcode back end (`compiler/proto-asm`) targeting ASIC microcode, RP2040 PIO and Embassy firmware, a cycle-accurate sequencer model, and formal verification with TLA+, Yosys, ABC, Kani and Lean.
- **Out-of-Scope:** Multi-gigabit SerDes physical layers, full TCP/IP offload engines, and high-order algorithmic trading strategies.

### 2.2 Goals & Key Objectives
1. **Universal Protocol Reconfigurability:** Any serial protocol bounded by pin bandwidth can be emulated purely via microcode and CSR updates post-fabrication.
2. **Cycle Determinism:** Elimination of pipeline bubbles, branch prediction jitter, and cache misses. All operations execute with mathematical cycle determinism.
3. **Silicon Feasibility:** The routed design has 17,984 standard cells and 1,580 flip-flops in 4×4 tiles, with 56.44% utilization including the `256×64` SRAM macro. In LibreLane post-route timing it closes at 60 MHz with +0.268 ns slow-corner setup slack. [Layout record](../../tinytapeout/README.md)
4. **Developer Experience:** One typed OCaml specification per protocol, compiled by our OCaml/Rust toolchain to microcode, PIO programs and Embassy firmware, with source-located diagnostics, a spec-level golden model, and automated test vector generation.

---

## 3. Architecture Principles

1. **P1: Programmable Hardware Primitives:** Low-level bit-banging transformations (shifter arrays, dynamic bit reversal, Galois polynomial LFSRs, line modulation, and run-length stuffing) are handled by dedicated hardware engine-lets rather than microcode spin loops.
2. **P2: Decoupled Control Storage & Single-Cycle Fetch:** Microcode instruction storage is decoupled from logic cells by incorporating an on-chip **256×64 single-port SRAM macro** (4×1 tiles), providing 256 full 64-bit instructions fetched in a single clock cycle.
3. **P3: DPU Partitioning (Nanoseconds in Silicon, Microseconds in Rust):** Physical bit-timing and line coding reside in the ASIC data-plane; upper-layer packetization, session handling, and DMA streaming reside in the companion MCU control-plane.
4. **P4: 1-Cycle Branch Delay Slot Execution:** Synchronous SRAM read latency is managed honestly through a 1-cycle branch delay slot, scheduled productively by the compiler.
5. **P5: Grounded Verification:** Independent models, golden vectors, formal proofs and FPGA measurements check the same frozen RTL. Section 6 lists what each one covers.

---

## 4. Technology Architecture: Hardware Building Blocks (SBBs)

The submitted layout uses 16 tiles (4×4, `854.40 × 710.64 µm` = `0.607 mm²` die area). The cell counts per block below are pre-layout synthesis figures or estimates, used to plan the design. After routing, the blocks share one placement region, so no block owns a fixed set of tiles. The [annotated die image](../../tinytapeout/signoff/tt_um_jfabienke_proto_emu_4x4_annotated.png) shows where each one landed.

| SBB Module | Engine-Let Description | Pre-layout cells | Core Hardware Capabilities |
|---|---|---|---|
| **[SBB-01](SBB-01.md)** | Serialization & Shift Datapath | ~2,270 | 32-bit TX serializer + barrel shifter, 32-bit RX deserializer, start-edge detector, 32-bit Galois LFSR CRC (`CSR_CRC_SEED`/`EXPECT`), 16-bit HFT symbol hash match. (Synthesized: 2,269 cells, 28,848 µm²)|
| **[SBB-02](SBB-02.md)** | Line Coding & Parameterized Stuffer | ~670 (measured) | NRZ, NRZI, Manchester (IEEE 802.3 polarity: 1=Low-to-High); parameterized run-length stuffer (1–15 bits; USB 6-bit stuff; CAN NRZ); Manchester RX self-clocked decode; sticky stuff-violation trap; IrDA SIR 3/16 pulse TX and pulse-decode RX. |
| **[SBB-03](SBB-03.md)** | Sequencer & Branch Control Logic | ~740 | 8-bit PC, 1-cycle branch delay slot engine, 16-condition evaluator matrix, zero-overhead hardware loop counter (`LOOP_CTRL` priority). (Synthesized: 738 cells, 10,381 µm²)|
| **[SBB-04](SBB-04.md)** | I/O Conditioning & Crossbar Matrix | ~450 | 8-channel 2/3-stage synchronizers, 2/4/8-cycle integrating glitch filters, latched microcode pin commands, 4-channel crossbar with `CSR_CHx_OUT_SRC` (6 options, including an SPI clock in modes 0-3 set by `CSR_IO_SPI_MODE`) and `CSR_CHx_OE_SRC` (5 options) and channel priority per pad, latency-matched CAN arbitration comparator (`CSR_IO_ARB_CTRL`), registered pads (Yosys generic synthesis: 104 flops, 766 cells before mapping)|
| **[SBB-05](SBB-05.md)** | Timing & Fractional-N Baud Engine | ~1,150 | Dual 16-bit down-counters, additive Fractional-N baud accumulator ($N + F/256$, $1/N$ jitter), dual-mode Timer 1 RX pacer/watchdog with Fractional-N, 32-bit timestamp counter, 20 ns glitch generator. (Synthesized: 1,133 cells, 16,361 µm²)|
| **[SBB-06](SBB-06.md)** | Split TX/RX Staging FIFOs | ~900 | Dedicated 4-entry 32-bit TX FIFO and 4-entry 32-bit RX FIFO (first-word-fall-through, drop on full, occupancy counts for the `HOST_DREQ` watermarks). (Yosys generic synthesis: 278 flops, 590 cells before mapping)|
| **[SBB-07](SBB-07.md)** | DPU Bridge & CSR Subsystem | ~2,700 | Byte-serial host bus protocol (≥4-cycle beats, registered read data) with dedicated `HOST_DREQ` on `uo_out[6]`, SRAM macro bootloader (`CSR_CORE_CTRL.run = 0`), flat 128-byte CSR map. (Synthesized: 2,696 cells, 45,968 µm²)|
| **SRAM Macro** | 256×64 Single-Port SRAM Memory | Macro | Tiny Tapeout IHP 256×64 SRAM macro (4×1 tile footprint) providing 256 64-bit microcode instruction slots. |
| **Routed total** | **4×4 tiles** | **17,984 placed** | **Includes 3,758 timing-repair buffers (2,224 of them for hold), 191 clock buffers, 307 antenna cells and 1,580 flip-flops. Utilization is 48.38% for standard cells and 56.44% with the SRAM macro. ([metrics](../../tinytapeout/signoff/metrics.json))** |

### 4.1 On-Chip SRAM Macro Integration & Bootloading
- **Memory Macro:** Utilizes the Tiny Tapeout IHP **`256x64` single-port SRAM macro** (4×1 tiles). This provides 256 full 64-bit instruction words fetched in a single clock cycle, eliminating multi-cycle fetch penalties.
- **Bootloader Protocol:** When the ASIC is held in reset (`rst_n = 0`) or in Halt mode (`CSR_CORE_CTRL.run = 0`), `ui_in` enters byte-serial bootload mode ([SBB-07](SBB-07.md)). The companion MCU streams microcode address and data words into the SRAM macro and initializes the 128-register byte CSR space before releasing the core, guaranteeing collision-free startup.
- **Standard-Cell Footprint Comparison:** Storing 64 instructions of 64 bits in standard-cell D-flip-flops requires $\approx 4,096$ DFFs plus multiplexer read trees ($\approx 8,000 - 9,000$ standard cells). The dedicated 4×1 tile SRAM macro saves thousands of standard cells for logic routing.

---

## 5. Software Tier & Toolchain Architecture

The software architecture decouples the language contract from the optimizing compiler:

### 5.1 Language & ISA Contract ([SBB-08](SBB-08.md))
- **OCaml Protocol Specification:** Typed OCaml (embedded DSL in `compiler/proto-dsl`) for defining protocol state machines, header fields, timing annotations, CSR register mappings and tier placement (ASIC, PIO, Embassy).
- **Refactored 64-Bit Horizontal VLIW ISA:**
  ```
  +---------------+----------------+---------------+---------------+---------------+---------------+---------------+---------------+
  | IMM & DEST    | SBB-01 (Shift) | SBB-02 (Line) | SBB-03 (Seq)  | SBB-04 (I/O)  | SBB-05 (Time) | SBB-06 (FIFO) | SBB-07 (CSR)  |
  | [63:54] 10b   | [53:44] 10b    | [43:41] 3b    | [40:26] 15b   | [25:18] 8b    | [17:13] 5b    | [12:10] 3b    | [9:0] 10b     |
  +---------------+----------------+---------------+---------------+---------------+---------------+---------------+---------------+
  *(Total: 10 + 10 + 3 + 15 + 8 + 5 + 3 + 10 = 64 bits)*
  ```
  - **Embedded 8-Bit Immediate:** `IMM[7:0]` and `IMM_DEST[1:0]` (`00`=LOOP_COUNT, `01`=TIMER0_RELOAD, `10`=BRANCH_ABS, `11`=CSR_DATA) allow passing loop counts, timer reloads, absolute addresses, and CSR writes directly in microcode.
  - **Autonomous Dual-Shifter Shifting:** SBB-01 supports hardware-clocked shift via independent clock selectors for TX serialization and RX deserialization, freeing the sequencer to handle concurrent RX/TX for full-duplex protocols.
  - **Static Config in CSR Space:** Glitch filters, synchronizer depths, stuffer thresholds, CRC seeds/expect, and crossbar routing (`CSR_CHx_OUT_SRC`, `CSR_CHx_OE_SRC`) are configured via 128 flat memory-mapped byte CSRs (`0x00`–`0x7F`).

### 5.2 Optimizing Compiler Architecture ([SBB-09](SBB-09.md))
- **P4-16 Inspired Parsing:** Models protocol ingress as a parser state machine (`extract`, `select`, `transition`) and compiles match-action rules for line-rate HFT symbol filtering.
- **LLVM-Style DFA VLIW Packetizer:** Evaluates structural resource availability and bundles independent operations into single 64-bit microcode words per cycle.
- **Branch Delay Slot Scheduling:** Automatically identifies independent operations preceding a branch and relocates them into the 1-cycle delay slot, observing `LOOP_CTRL` priority and strictly forbidding branches inside delay slots.
- **Additive Fractional-N Baud Synthesis:** Calculates exact integer reload $N$ and 8-bit phase accumulator step $F$ ($T = N + F/256$), bounding jitter to $1/N$ with zero cumulative drift.

---

## 6. Verification Architecture & Signoff Strategy

All results below are for the frozen RTL or the layout built from it.

| Layer | What it checks | Result |
|---|---|---|
| **Reference models** | [Python oracles](../../tests/oracles/README.md) generate golden vectors. A [Hardcaml model of SBB-03](../../compiler/proto-dsl/lib/sbb03_hardcaml.ml) runs in lockstep with the RTL sequencer. | Vectors verify clean, and the lockstep bench passes |
| **RTL simulation** | Self-checking [SystemVerilog benches](../../sim/run_regress.sh) in Icarus Verilog or Verilator | 85 of 85 pass |
| **Pin-level tests** | The same [black-box tests](../../tinytapeout/test/test.py) run on the RTL and on the routed netlist | 61 of 61 pass on both |
| **Bounded and inductive proofs** | [Yosys SAT](../../formal/README.md) on the line coder, pad drivers, FIFOs, CRC, sequencer and fractional timer | All pass |
| **Host bus protocol** | [TLA+ models](../../formal/tla/README.md) of interrupts, transmit and receive, replayed on the RTL | 68 of 68 traces replay |
| **Netlist equivalence** | [Yosys with ABC, and Lean](../../formal/README.md), compare the routed netlist with the RTL | Proved separately by each |
| **Program timing** | A [static checker](../reviews/TIMING_CERTIFICATES.md) covers every path through each program, with [Lean proofs](../../formal/lean/README.md) of the same images | 62 of 62 certified |
| **Test quality** | [Injected faults](../reviews/MUTATION_REPORT.md) in the RTL and programs | 172 of 173 caught, and the last is proved equivalent |
| **Hardware** | [Oscilloscope captures](../hardware/SCOPE-VERIFICATION.md) from a Tang Nano 20K FPGA | 44 of 44 pass |

[VERIFICATION.md](../VERIFICATION.md) explains the assumptions and limits of each layer. The chip has not been fabricated.

---

## 7. Architectural Comparison: ASIC vs. RP2040 PIO & TI Sitara PRU

To directly address the competition prompt ("rethink the PIO / PRU paradigm"), the table below compares resource efficiency across representative serial protocols:

| Evaluation Metric | Raspberry Pi RP2040 PIO | TI Sitara PRU (32-bit RISC) | Our Protocol Emulator ASIC |
|---|---|---|---|
| **Architecture Paradigm** | 32-instruction state machines with shift registers | Dedicated 200 MHz 32-bit RISC core with barrel shifter | 64-bit Horizontal VLIW Engine-Lets + On-Chip SRAM |
| **Physical Line Modulation** | Software bit-toggle loops (wastes instruction slots) | Software bit-manipulation loops in assembly | **Dedicated Hardware Engine-Let (SBB-02: NRZ, NRZI, Manchester in 1 cycle)** |
| **Bit-Stuffing Handling** | Software counter loops (impractical at high speed) | Software conditional branching (e.g. 5–8 instructions/bit) | **Hardware Autonomous Stuffer (SBB-02: 0 instruction overhead)** |
| **CRC Calculation** | Handled by host CPU in software | Software LFSR loop (dozens of instructions per byte) | **Programmable 32-bit Galois LFSR (SBB-01: concurrent with shifting)** |
| **Instruction Budget (UART TX 8N1)**| ~6 PIO instructions | ~15 RISC instructions | **4 microcode words (with embedded immediate & autonomous hardware shifting)** |
| **Instruction Budget (USB Low-Speed)**| Requires significant host CPU assistance for bit-stuffing, NRZI, and CRC calculation (e.g. pico-pio-usb offloads CRC and stuffing to ARM core) | ~40–50 RISC instructions (complex NRZI/stuff loops)| **48 microcode words (`usb_ls.hex`: full TX+RX transceiver with NRZI, 6-ones stuffing/destuffing, 8-bit `SYNC` lock, and `2T SE0 + 1T J` EOP; USB Full-Speed `usb_fs.hex`: 52 words @ 48 MHz)** |
| **Silicon Area per Channel** | ~10k gates per PIO block | ~40k–60k gates per PRU core | **17,984 routed standard cells (1,580 flip-flops) for all seven engine-lets, shared by one protocol at a time** |

### 7.1 The Two RP2040 PIO Roles & Compiler-Measured Comparison (`proto-dsl --asic-vs-pio`)

In our co-design architecture ([`docs/plans/OCAML-DSL.md` §5](../plans/OCAML-DSL.md)), RP2040 PIO serves **two distinct roles**, both driven from the single OCaml protocol specification in [`compiler/proto-dsl/lib/specs.ml`](../../compiler/proto-dsl/lib/specs.ml):

1. **Role 1 — Fixed SBB-07 Host-Bus Transport (`ParallelHostBus`, [`firmware/host-bus/src/parallel.rs`](../../firmware/host-bus/src/parallel.rs)):**
   - A fixed, verified 15-instruction PIO program (`6` TX + `9` RX) that streams 32-bit words and CSRs over the nibble-serial `SBB-07` bus at `1.276 µs/word` (`783.7 kwords/s`, [`tb_pico_host_bus_latency.sv`](../../sim/regress/tb_pico_host_bus_latency.sv)). The OCaml compiler validates its TLA+ `F2` beat rule ($T_h + T_l \ge 7 + D$) and emits its `16.8` fractional clock divider into `.csr.json`.
2. **Role 2 — Protocol Lanes & Offload Boundary Verification (`Lower.lower_to_pio_lane`, [`compiler/proto-dsl/lib/lower.ml`](../../compiler/proto-dsl/lib/lower.ml)):**
   - As a 4th compiler target (`--out-pio` / `--asic-vs-pio`), `proto-dsl` lowers each protocol's `wire` specification to an RP2040 `.pio` state-machine lane budgeted alongside the 15-instruction `ParallelHostBus` transport ($\le 32$ slots per PIO block), or formally rejects the PIO placement when the protocol requires `SBB-01`/`SBB-02` hardware offloads:

| Protocol | ASIC VLIW Words (`/256`) | RP2040 PIO Lane Instrs | Shared PIO Block (`/32`) | PIO Verdict / Offload Bottleneck |
| :--- | :---: | :---: | :---: | :--- |
| `uart_tx` | `7` | `4` | `19 / 32` | **Supported on PIO** (`clkdiv=135+162/256`) |
| `i2c_eeprom` | `198` | `12` | `27 / 32` | **Supported on PIO** (`clkdiv=39+16/256`) |
| `i2c_eeprom_looped` | `81` | `12` | `27 / 32` | **Supported on PIO** (`clkdiv=39+16/256`) |
| `smbus_pec_write` | `131` | — | — | **Requires ASIC**: RP2040 PIO lacks a hardware Galois CRC-8 LFSR (`poly=0x7`); requires `SBB-01` ASIC offload (§7.2) |
| `eth_10baset` | `111` | — | — | **Requires ASIC**: RP2040 PIO lacks hardware IEEE 802.3 Manchester modulation and CDR phase lock; requires `SBB-02` ASIC offload (§7.2) |
| `can_2_0b` | `254` | — | — | **Requires ASIC**: RP2040 PIO lacks a hardware Galois CRC-15 LFSR (`poly=0x4599`); requires `SBB-01` ASIC offload (§7.2) |
| `spi_flash` | `13` | `6` | `21 / 32` | **Supported on PIO** (`clkdiv=1+64/256`) |
| `onewire_master` | `74` | — | — | **Requires ASIC**: RP2040 PIO lacks a hardware Galois CRC-8 LFSR (`poly=0x31`); requires `SBB-01` ASIC offload (§7.2) |
| `sent_frame` | `191` | `6` | `21 / 32` | **Supported on PIO** (`clkdiv=46+224/256`) |
| `dmx512` | `7` | `6` | `21 / 32` | **Supported on PIO** (`clkdiv=62+128/256`) |
| `lin_2_2` | `7` | `4` | `19 / 32` | **Supported on PIO** (`clkdiv=813+205/256`) |
| `usb_ls` | `48` | — | — | **Requires ASIC**: RP2040 PIO lacks a hardware Galois CRC-16 LFSR (`poly=0x8005`) and NRZI/6-ones stuffer; requires `SBB-01`/`SBB-02` ASIC offload (§7.2) |
| `usb_fs` *(standalone)* | `52` | — | — | **Requires ASIC**: `12 Mbit/s` @ `48 MHz` (`T=4` clocks/bit) requires `SBB-02` NRZI/6-ones stuffer + `SBB-05` edge-resync CDR |
| `swd` | `106` | — | — | **Requires ASIC**: uses `SBB-01` 1-bit Galois even-parity LFSR + `SBB-04` single-cycle bidirectional `SWDIO` turnaround |
| `jtag` | `38` | `6` | `21 / 32` | **Supported on PIO** (4-wire synchronous TAP shift) |
| `ps2` | `46` | — | — | **Requires ASIC**: uses `SBB-01` 1-bit Galois odd-parity LFSR + `ExtPin` falling-edge `PS2_CLK` deserializer |

---

## 8. Delivery Status

[REVIEW-3](../reviews/REVIEW-3.md) set four phases. This is where each one ended up.

| Phase | Planned scope | Status |
|---|---|---|
| **1. Core** | UART, SPI and I2C from specification to FPGA | Done, with scope captures. The parallel Pico host link has only been simulated |
| **2. Official stretch goals** | USB low-speed and 10BASE-T Ethernet | USB low-speed and full-speed have run live from the FPGA with added logic for the second data signal. 10BASE-T passes in simulation, including HTTPS, but has not been connected to a physical network device |
| **3. New capabilities** | One-clock glitch pulses and symbol matching | Done. The FPGA fired 20 ns pulses on a 16-bit [symbol match](../PROTOCOLS.md#triggering-on-a-symbol) |
| **4. Research** | USB full-speed and CAN FD | USB full-speed as above. CAN FD passes in simulation, with the [rate switch and the longer transfers](../PROTOCOLS.md) tested separately |

The RMII tap and 10BASE-T1S were dropped because of pin count and clock-domain risks. The [protocol list](../PROTOCOLS.md) covers all 62 profiles.

---

## 9. Architectural Principles & Hardware Block Audit (Phase F2 Adoption)

### 9.1 Principle 1: Placement by Deadline

Every protocol action is placed on the cheapest execution tier whose guaranteed latency satisfies the action's physical deadline:

| Tier | Reaction Time | Placement Rule |
|---|---|---|
| **Generic Hardware** | $\le 1$ core clock cycle (20–25 ns) | Assigned when the physical wire deadline is shorter than microcode loop latency (e.g. sub-bit line modulation, bit stuffing, CRC LFSR update). |
| **Microcode (VLIW)** | 2–4 core clock cycles (50–100 ns) | Assigned when the deadline is within a field or bit-time, shorter than host bus latency (e.g. start/stop bit validation, ACK/NAK generation, collision trap abort). |
| **Host Firmware (DPU)** | ~1.5–3.0 µs on RP2040 PIO *(analytical wire-timing bound; 13.06 ms measured on BL616 USB-SPI debug baseline)* | Assigned for frame-level or session-level logic where deadline $\ge$ host latency (e.g. packet routing, CAN fault confinement state transitions with ~11 µs inter-frame deadline at 1 Mbit/s, retransmissions). |

#### Companion Rules:
- **Rule A (Placement by Deadline):** No action is pushed into hardware or microcode if host firmware can meet its deadline.
- **Rule B (Generality for Hardware):** Every hardware feature must be a parameterised primitive used by at least two distinct protocols. Single-protocol fixed-function hardware is strictly prohibited.
- **Rule C (Data by DMA):** All payload words move strictly via hardware DMA channels (`HOST_DREQ` flow control); the host never performs per-word polling.

#### Review Test:
1. *For every hardware feature:* (a) Is its deadline strictly shorter than microcode reaction time? (b) Is it a parameterised primitive used by $\ge 2$ protocols? If not, it moves to microcode or is generalised.
2. *For every microcode function:* Is its deadline strictly shorter than the host's guaranteed response latency? If not, it moves to host firmware.

---

### 9.2 Hardware Block Audit Table

The table records the audit as it was made before the RTL freeze. In the frozen RTL:

- The CAN frame engine is gone, and CAN runs as microcode.
- The event latch was added at `CSR_EVENT_LATCH_CTRL` (`0x4B`).
- IrDA stayed in the line coder as one of its four modes.
- The symbol filter stayed as a 16-bit comparator. It passed Rule B once a second use appeared: the I2C target profile matches its address with it.

| Hardware Block | Current Location | Review Test Verdict | Active Protocol Users / Architectural Justification | Target Implementation Plan |
|---|---|---|---|---|
| **CAN Frame Engine** | SBB-02 (`sbb02_can_engine`) | **REMOVE** | Fails Rule B. Single-protocol fixed state machine with hardcoded frame format. Violates "programmable, not fixed-function". | Replaced in F5/F6 by unified transceiver microcode (`can.pasm`, 254 words with Bus-Off idle reporting) over generic bit-timer + firmware fault confinement on Layer 1. |
| **RX Stream-Framing Gate (`stream_gate`)** | SBB-02 (`sbb02_rx_decode`, `CSR_STUFFER_CONFIG[7]=1, [5]=0`) | **KEEP (PARAMETERISED)** | Sub-bit reaction required: opens on falling SOF edge (`sof_sync` to Timer 1), closes cleanly on $N+1$ recessive bits (`rx_abort` word flush without `stuff_err`), and traps on $N+1$ dominant bits (`stuff_err`). Parameterised by run threshold $N$ (`CSR_STUFFER_CONFIG[3:0]`). | Retained as generic run-delimited stream framing gate. Users: (1) CAN 2.0A/2.0B ($N=5$: 6-recessive ACK/EOF close, 6-dominant error flag detection), (2) any NRZ run-stuffed multi-word bus with $N+1$ recessive idle delimiter. |
| **IrDA 3/16 Pulse Modulator** | SBB-02 (`CSR_LINE_MOD_CONFIG`) | **GENERALISE** | Fails Rule B as an ad-hoc line coder branch. Generalises into a fractional bit-pulse shaper. | Folded into Glitch Generator / Bit-Timer primitive. Users: (1) IrDA SIR optical pulses, (2) 10BASE-T NLP link beacons. |
| **USB SE0 Line Detector / Emitter** | SBB-04 / SBB-02 | **GENERALISE** | Fails Rule B if dedicated. Dual-line state (`D+ == 0 && D- == 0`) is evaluated via crossbar bit condition. | Evaluated via SBB-04 Crossbar bit-condition selection. Users: (1) USB Low-Speed EOP/Reset, (2) Differential idle/squelch detection. |
| **HFT Symbol Filter** | SBB-01 (`sbb01_hft_filter.sv`) | **GENERALISE / REMOVE** | Fails Rule B in hardcoded 16-bit hash form. Generalises into a masked pattern match. | Replaced by generic masked pattern comparator. Users: (1) P4-style match-action packet filtering, (2) Multi-byte sync word hunting. |
| **Glitch Generator** | SBB-05 (`sbb05_glitch_gen.sv`) | **KEEP & FIX** | Passes Rule B. Parameterised cycle counter (1–255 clocks). Cleared via `CSR_GLITCH_TRIGGER[7]` (W1C). | Users: (1) Hardware security fault injection / glitch test, (2) 10BASE-T 100 ns NLP pulses, (3) Optical pulse shaping. |
| **Hardware Timestamp Counter** | SBB-05 (`sbb05_timestamp.sv`) | **KEEP** | Passes Rule B. 32-bit freerunning counter with 4 configurable capture strobe sources. | Users: (1) 10BASE-T SFD frame arrival timestamping, (2) CAN arbitration latency profiling, (3) Host bus latency measurement. |
| **RX Sync Detector** | SBB-02 (`CSR_SYNC_*`) | **KEEP** | Passes Rule B. Parameterised 1–16 bit pattern correlator with autonomous CRC LFSR reset (`sync_crc_reset`). | Users: (1) 10BASE-T Ethernet preamble + SFD (`0xAAAB`), (2) HDLC flag hunt (`0x7E`), (3) Custom framed packet preambles. |
| **Dedicated Event Latch** | SBB-05 (`sbb05_time.sv`, `CSR_EVENT_LATCH_CTRL = 0x4B`) | **ADD (GENERALISE)** | Passes Rule B with 4 distinct protocol users. Dedicated sticky event latch with its own independent pin selector (`[2:0]`), edge mode (`[4:3]`: `00`=Disabled, `01`=Rising, `10`=Falling, `11`=Both; or level `01`=High, `10`=Low when `[6:5]=01`), trigger source (`[6:5]`: `00`=Pin Edge, `01`=Pin Level/Pulse Catch, `10`=`timer1_zero`, `11`=`hft_match`), and W1C clear (`[7]`), decoupled from the glitch generator and timestamp config. | Users: (1) 10BASE-T RD wire Manchester edge deferral, in-flight collision detection & single-NLP filtering while `CSR_GLITCH_TRIGGER` runs NLP link pulses, (2) Single-cycle timer strobes (`timer1_zero`), (3) UART/CAN start edges, (4) HFT pattern match latching. |


