# SBB-09: Protocol Compiler (OCaml Front End, Rust Back End) & Code Generator Architecture

> **Document Status:** Technical Architecture Baseline (Release 2.5 — Milestones C1–C7 Complete)  
> **Assigned Scope:** Software Toolchain, Optimizing Compiler & Code Generator (`compiler/proto-dsl` + `compiler/proto-asm`)  
> **Primary References:** [ADD.md](ADD.md), [ARS.md](ARS.md), [SBB-01.md](SBB-01.md), [SBB-03.md](SBB-03.md), [SBB-04.md](SBB-04.md), [SBB-05.md](SBB-05.md), [SBB-07.md](SBB-07.md), [SBB-08.md](SBB-08.md)  
> **Architectural Inspirations:** **P4-16** (Parser FSM, match-action filtering), **LLVM** (DFA resource packetizer, TableGen declarative ISA in `spec/isa_csr.toml`), **MLIR** (Progressive dialect lowering), **OCaml embedded DSLs** (typed specifications, phantom units/pins, expect testing), **Rustc** (source-located assembler & VLIW hazard diagnostics).  

---

## 1. Executive Summary & Architectural Role

`SBB-09` defines the architecture of our two-stage protocol compiler toolchain (`compiler/proto-dsl` in OCaml + `compiler/proto-asm` in Rust, both generated from the single machine-readable ISA/CSR specification [`spec/isa_csr.toml`](../../spec/isa_csr.toml)). Protocol specifications are written as strongly typed OCaml EDSL modules ([`compiler/proto-dsl/lib/specs.ml`](../../compiler/proto-dsl/lib/specs.ml)); the OCaml front end checks them ([`lib/check.ml`](../../compiler/proto-dsl/lib/check.ml)) and lowers them ([`lib/lower.ml`](../../compiler/proto-dsl/lib/lower.ml)) together with the Rust microcode assembler ([`compiler/proto-asm`](../../compiler/proto-asm/src/main.rs)) into:
1. **64-Bit Horizontal Microcode Binaries (`.pasm` $\rightarrow$ `.hex` / `.bin`):** Packaged for on-chip single-port $256 \times 64$ SRAM execution in silicon ([SBB-08](SBB-08.md)), with automated DFA horizontal VLIW bundling and branch delay-slot scheduling (`--optimize`).
2. **Static CSR Initialization Tables (`.csr.json`):** 128-entry byte-addressed register maps (`0x00`–`0x7F`) configured by the companion MCU bootloader before core release ([SBB-07](SBB-07.md)).
3. **Embassy Companion MCU Crates (`generated_host.rs`):** Emitting `#![no_std]` `#[repr(C)]` zero-copy packet codecs and asynchronous handlers for the RP2040/RP2350 DPU, written strictly against the SBB-07 Layer-1 frame-stream contract (never protocol CSRs) and obeying the TLA+ host contracts in §6.
4. **Automated Verification Fixtures:** Emitting cycle-accurate JSON golden test vectors, SystemVerilog testbenches, and Cocotb test suites.
5. **RP2040/RP2350 PIO Output (`.csr.json` & `.pio`):** Beat timing and `16.8` fractional clock divider for the fixed SBB-07 `ParallelHostBus` transport program, plus `.pio` state-machine programs (`--out-pio`) and compiler-measured ASIC-vs-PIO resource tables (`--asic-vs-pio`) for protocol lanes placed on PIO (§5).

In addition, the OCaml front end produces:
6. **Spec-Level Golden Model ([`lib/golden.ml`](../../compiler/proto-dsl/lib/golden.ml)):** An ordered trace of wire and host events with timing bounds, used by expect tests against the RTL benches and `MockHostBus`, verified against a 9-category mutation suite (`ARS` `REQ-VER-SIM-04`).

---

## 2. Progressive Lowering Pipeline

To preserve domain-specific semantic intent, the toolchain lowers protocol specifications through three progressive representations across `compiler/proto-dsl` and `compiler/proto-asm`:

```
[OCaml protocol specification (embedded DSL, compiler/proto-dsl/lib/specs.ml)]
               │
               ▼ (OCaml front end — lib/check.ml: phantom units & pins, abort pairing,
               │   strobe polling, shared CSR fields, init on entry, tier legality,
               │   deadline verification, TLA+ F1/F2/F3 host checks; source-located errors)
┌─────────────────────────────────────────────────────────────────────────────┐
│ 1. ProtocolDialect (Typed OCaml AST — lib/ast.ml)                           │
│    - P4-style packet parser & framing FSM (`wire_op`, `frame_step`).        │
│    - Match-action line-rate filtering (e.g. 16-bit HFT symbol hash match).  │
│    - Shifting strategy selection: Dual Autonomous Shifters vs. Paced.       │
│    - Explicit tier placement & deadlines: ASIC / RP2040 PIO / Embassy.      │
└─────────────────────────────────────────────────────────────────────────────┘
               │
               ▼ (Timing Solver & Additive Fractional-N Accumulator — lib/units.ml)
┌─────────────────────────────────────────────────────────────────────────────┐
│ 2. TimedCFGDialect (Mid-Level Temporal Control Flow — lib/lower.ml)         │
│    - Basic blocks weighted with cycle-accurate delay bounds.                │
│    - Additive Fractional-N parameter synthesis ($N + F/256$).               │
│    - RP2040 PIO 16.8 fractional clock divider & 32-slot block budgeting.    │
└─────────────────────────────────────────────────────────────────────────────┘
               │
               ▼ (DFA VLIW Bundler & Delay Slot Scheduler — lib/lower.ml + proto-asm)
┌─────────────────────────────────────────────────────────────────────────────┐
│ 3. VLIWMicrocodeDialect (Machine-Level Horizontal ISA Representation)       │
│    - 8-bit DFA resource tracker (`dfa_resource_mask`): enforces exclusivity.│
│    - Greedy Horizontal VLIW Bundler (`pass1_bundle`): merges disjoint ops.  │
│    - Branch Delay Slot Scheduler (`pass2_delay`): hoists safe single-cycle  │
│      instructions into 1-cycle branch delay slots (`--optimize`).           │
│    - Delay Slot Safety Check (`proto-asm`): forbids branches in delay slots.│
│    - Immediate & CSR Static Allocator: maps `IMM[7:0]` + 128-byte CSR map.  │
└─────────────────────────────────────────────────────────────────────────────┘
               │
       ┌───────┴───────────────────┬─────────────────────────┬────────────────────────┐
       ▼                           ▼                         ▼                        ▼
[Target A: ASIC Silicon]    [Target B: Embassy Crate] [Target C: Test Oracles] [Target D: PIO]
- `.pasm` -> `.hex` / `.bin`- `#![no_std]` codecs     - Spec-level golden      - `ParallelHostBus`
- 128-entry `.csr.json`     - Async handlers on the     expect traces            beat timing & clkdiv
- Verilog `$readmemh`         Layer-1 frame stream    - 9-mutation suite       - `.pio` protocol lanes
```

---

## 3. Core Compiler Subsystems

### 3.1 Timing Solver & Additive Fractional-N Synthesis
Given the target reference clock $f_{\text{clk}}$ (e.g. 48.0 MHz for USB, 40.0/60.0 MHz for 10BASE-T, 50.0 MHz for CAN-FD) and desired baud rate $B$:
1. The compiler calculates the integer reload $N$ and 8-bit fractional step $F$:
   $$N = \left\lfloor \frac{f_{\text{clk}}}{B} \right\rfloor$$
   $$F = \text{round}\left( 256 \times \left( \frac{f_{\text{clk}}}{B} - N \right) \right)$$
2. **Integer Division ($F = 0$):** Exactly divisible rates require no phase stretching:
   `CSR_TIMER0_RELOAD_LO/HI = N`, `CSR_TIMER0_FRAC = 0`.
3. **Fractional Division ($F > 0$):** For non-integer baud rates, `SBB-05` supplements the 16-bit integer down-counter with the 8-bit accumulator:
   $$\text{Average Bit Period } T = N + \frac{F}{256} \text{ clock cycles}$$
   $$\text{Synthesized Baud Rate } f_{\text{baud}} = \frac{f_{\text{clk}}}{N + F/256}$$
   - On every Timer 0 expiration, accumulator adds $F$. On overflow ($\ge 256$), the down-counter reload value is incremented by $+1$ cycle ($N + 1$).
   - Phase jitter is strictly bounded to $\pm 1$ clock cycle ($1/N$ relative error), with zero cumulative drift over arbitrary transmission lengths.

| Target Protocol | $f_{\text{clk}}$ | Baud Rate $B$ | Integer $N$ | Fractional $F$ | Residual Error | Jitter Bound |
|---|---|---|---|---|---|---|
| **UART 115,200** | 50.0 MHz | 115,200 baud | 434 | 7 | $+0.003\%$ | $\pm 1$ cycle ($0.23\%$) |
| **UART 9,600** | 50.0 MHz | 9,600 baud | 5208 | 85 | $+0.0007\%$ | $\pm 1$ cycle ($0.019\%$) |
| **USB Low-Speed** | 48.0 MHz | 1.500 Mbit/s | 32 | 0 | $0.0000\%$ | 0 (Integer exact) |
| **USB Full-Speed**| 48.0 MHz | 12.00 Mbit/s | 4 | 0 | $0.0000\%$ | 0 (Integer exact) |
| **10BASE-T Half-Bit** | 60.0 MHz | 20.0 MHz edges | 3 | 0 | $0.0000\%$ | 0 (Integer exact) |
| **CAN-FD Data** | 50.0 MHz | 5.00 Mbit/s | 10 | 0 | $0.0000\%$ | 0 (Integer exact) |
| **CAN-FD Nom.** | 50.0 MHz | 500 kbit/s | 100 | 0 | $0.0000\%$ | 0 (Integer exact) |

---

### 3.2 Shifting Strategy Selection: Dual Autonomous vs. Microcode-Paced
To enable true full-duplex operation, `proto-c` partitions serialization into two decoupled paths:

1. **Autonomous Dual Hardware Shifting:**
   - **TX Serializer:** Clocked autonomously by Timer 0 (`CSR_TX_SHIFTER_CTRL = 01`) or external pin clock (`11`). Shifter executes $N$ bits (`CSR_TX_FRAME_LEN`) while microcode monitors `TX_FRAME_BUSY`.
   - **RX Deserializer:** Clocked autonomously by Timer 1 (`CSR_RX_SHIFTER_CTRL = 10`) or external pin clock (`11`). When armed, the hardware start-edge detector automatically triggers Timer 1 with an initial half-bit delay $T_{1/2} = \lfloor N/2 \rfloor$, sampling all incoming data bits at mid-bit with zero phase dependence on the TX clock.
   - Microcode is completely unblocked during frame shifting, only handling FIFO transfers and frame status monitoring.
2. **Microcode-Paced Bit-Banging (`PACE_WAIT`):**
   - Emitted for protocols requiring cycle-exact bit-level mutation (e.g. 20 ns glitch pulse injection, 1-Wire open-drain handshakes, or JTAG state-walking).
   - The sequencer gates instruction dispatch using `PACE_WAIT = 1`, halting the PC until Timer 0 or Timer 1 expires.

---

### 3.3 Branch Delay Slot Scheduler & Safety Enforcement
Because synchronous SRAM requires a 1-cycle access latency, `SBB-03` executes a 1-cycle branch delay slot on all control transfer instructions (`BRANCH_ABS`, `BRANCH_REL`, `TRAP`, and loop branches). The instruction immediately following a branch is **always executed**.

The `VLIWMicrocodeDialect` scheduler performs an automated delay-slot filling pass:
1. **Candidate Selection:** Scans candidate instructions within the preceding basic block that do not have data hazards with the branch condition.
2. **Productive Relocation:** Safe operations (such as `TIMER_START`, `SHIFT_LOAD`, FIFO push/pop, pin drive updates, or CSR strobes) are relocated into the delay slot.
3. **Execution Priority Adherence:** In `SBB-03`, `LOOP_CTRL` takes absolute precedence over `NEXT_ADDR_SEL`. The compiler ensures no conflicting branch instructions are placed in the delay slot of an active hardware loop.
4. **Strict Ban on Delay Slot Branches:** Placing any branch, jump, trap, or loop-branch instruction within a delay slot generates a fatal compile-time error.
5. **Zero-Overhead NOP Insertion:** If no productive, independent operation is available, an explicit 64-bit `NOP` (all zeros) is emitted.

---

### 3.4 DFA-Based VLIW Packetizer
A Deterministic Finite Automaton (DFA) models hardware resource availability across all seven engine-lets to pack parallel operations into a single 64-bit microcode word ([SBB-08](SBB-08.md)):
- **Exclusivity Enforcement:** Enforces single-use rules per cycle:
  - $\le 1$ Shift register command (`SHIFT_LOAD`, `SHIFT_EN`).
  - $\le 1$ Sequencer control transfer (`NEXT_ADDR_SEL`, `LOOP_CTRL`).
  - $\le 1$ Pin direction and drive update (`PIN_OE_EN`, `PIN_OUT_VAL`).
  - $\le 1$ Timer action (`TIMER_START`, `PACE_WAIT`).
  - $\le 1$ FIFO push or pop (`TX_FIFO_POP`, `RX_FIFO_PUSH`).
  - $\le 1$ CSR strobe (`CSR_STROBE`).
  - $\le 1$ Immediate literal operand (`IMM[7:0]`, `IMM_DEST[1:0]`).
- **Greedy Bundling:** Greedily merges non-conflicting statements from the `TimedCFGDialect` into a single 64-bit microcode word, saturating hardware parallelism and minimizing microcode footprint within the 256-word SRAM budget.

---

### 3.5 Immediate Operand & CSR Static Allocator
The compiler handles runtime literals and static hardware configurations through two distinct pathways:

1. **Microcode Immediate Channel (`IMM[7:0]` & `IMM_DEST[1:0]`):**
   - Bits `[63:56]` carry an 8-bit literal operand.
   - Bits `[55:54]` dynamically steer the literal to the appropriate internal destination (strictly adhering to [SBB-08](SBB-08.md)):
     - `00`: `LOOP_COUNT` (Hardware loop counter reload value, $1\dots 256$).
     - `01`: `TIMER0_RELOAD` (Timer 0 reload value low byte).
     - `10`: `BRANCH_ABS` (Absolute jump target PC, `0x00`–`0xFF`).
     - `11`: `CSR_DATA` (Paired with `CSR_STROBE` [bit 7] and `CSR_ADDR[6:0]` [bits 6:0] across the 128-byte CSR space).
2. **Static CSR Initialization Generator:**
   - Static parameters (pin crossbar mappings `CSR_CHx_OUT_SRC` and `CSR_CHx_OE_SRC`, bit-stuff thresholds, CRC polynomials and seeds, glitch widths, and synchronizer depths) are extracted during lowering.
   - Generates a flat 128-entry configuration table (`csr_init_table[128]`).
   - The companion MCU bootloader streams this table over the host bus while holding `CSR_CORE_CTRL.run = 0`, completing hardware initialization before the ASIC microcode core begins execution.

---

## 4. Static Safety Checks (Tier 2)

Physical-safety checks run in two places across the toolchain. The OCaml front end ([`compiler/proto-dsl/lib/check.ml`](../../compiler/proto-dsl/lib/check.ml)) checks the specification before lowering: drive contention, FIFO hazards, physical units ([`lib/units.ml`](../../compiler/proto-dsl/lib/units.ml)), abort-restore pairing, 1-cycle strobe polling in loops, shared CSR fields (such as the Timer 0 / Timer 1 prescaler), transaction-entry hardware initialization, bounded waits, tier legality, and deadlines ([ARS.md](ARS.md) `REQ-FR-COMP-06`, `REQ-FR-COMP-08`). Pin directions and roles are tracked with OCaml phantom types ([`lib/proto.ml`](../../compiler/proto-dsl/lib/proto.ml)):

```ocaml
type input_mode
type output_mode
type bidir_mode
type ('dir, 'role) pin

val input_pin  : string -> int -> (input_mode, 'role) pin
val output_pin : string -> int -> (output_mode, 'role) pin
val bidir_pin  : string -> int -> (bidir_mode, 'role) pin
```

Standard OCaml does not prevent a value from being used twice, so single use and cross-channel contention of pin handles are enforced by the front-end checker pass (`Check.check_protocol`), not by affine types alone.

The lowering stage ([`lib/lower.ml`](../../compiler/proto-dsl/lib/lower.ml)) and Rust back-end assembler ([`compiler/proto-asm/src/parser.rs`](../../compiler/proto-asm/src/parser.rs)) check what only exists after lowering:
1. **Delay Slot Branch Ban:** Placing any branch, jump, or trap instruction inside the 1-cycle delay slot of another branch is rejected as a fatal error.
2. **Packing and Budgets:** Engine-let resource exclusivity per 64-bit VLIW word (`dfa_resource_mask` and `proto-asm` field conflict checks), the 256-word ASIC SRAM ceiling, and RP2040 PIO 32-instruction block budgets.

---

## 5. Tier Placement, Deadlines & PIO

Each protocol action is placed explicitly on the ASIC, RP2040/RP2350 PIO, or Embassy tier and carries a deadline; a placement whose tier cannot meet its deadline is rejected (generic hardware within a clock, microcode by its lowered path length including the 1-cycle branch delay slot, and host firmware by the measured worst-case latency in [SBB-07](SBB-07.md)). The SBB-07 host-bus program on RP2040/RP2350 hosts (`ParallelHostBus` in [`firmware/host-bus/src/parallel.rs`](../../firmware/host-bus/src/parallel.rs)) is fixed and verified separately; the compiler derives only its beat timing and `16.8` fractional clock divider (the BL616 host uses the SPI shim and has no PIO tier). PIO protocol lanes (`Lower.lower_to_pio_lane`, `--out-pio` / `--asic-vs-pio`), for protocols that need no hardware CRC, Manchester/NRZI line coding, or dynamic bit-stuffing, present the same Layer-1 frame stream as an ASIC implementation and are budgeted alongside the 15-instruction `ParallelHostBus` transport ($\le 32$ slots per PIO block). Budgets and legality: [ARS.md](ARS.md) `REQ-FR-COMP-08`.

---

## 6. Host Contracts

Generated host code ([`firmware/host-bus/src/generated_host.rs`](../../firmware/host-bus/src/generated_host.rs)) uses only the SBB-07 Layer-1 frame-stream operations ([`firmware/host-bus/src/layer1.rs`](../../firmware/host-bus/src/layer1.rs)), never protocol CSRs directly. The Layer-1 driver reads `CSR_IRQ_STATUS` before W1C writes (TLA+ finding `F1`) and paces TX FIFO writes on `HOST_DREQ` with TX flow control enabled at initialization (`F3`); beat settings for the host-bus PIO program satisfy $T_h + T_l \ge 7 + D$ (`F2`); and the FIFO service margin is computed per protocol at the line rate. Details: [ARS.md](ARS.md) `REQ-FR-COMP-09`, [`formal/tla/`](../../formal/tla/README.md).

---

## 7. Upper-Layer MCU Typestate Session Machines & Zero-Copy Frame Codecs

Above the Layer-1 frame-stream driver, `compiler/proto-dsl` (`Lower.lower_to_rust_host`) provisions **strongly typed `#![no_std]` Rust session state machines and zero-copy packet codecs** (`REQ-INT-DMA-02`, [`docs/plans/UPPER-LAYER-TYPESTATE.md`](../plans/UPPER-LAYER-TYPESTATE.md)) across all **15 repository and roadmap protocols**:

1. **Zero-Cost Compile-Time Typestates + Exhaustive `#[must_use]` Branch Outcomes:**
   - **Deterministic Phase Transitions:** Each protocol phase is represented by a Zero-Sized Type (`ZST`, `0` bytes of SRAM). Transition methods consume `self` by value (`Session<B, S1> -> Session<B, S2>`), making out-of-order protocol steps a compile-time error in `rustc`.
   - **Wire-Dependent Branching:** When a transition depends on a physical bus outcome (e.g., `RxStatus`, `crc_valid`, `ACK`/`NAK`/`WAIT`, collision IRQ, or CAN error flags), the transition consumes `self` and returns a `#[must_use] enum` whose variants wrap the distinct next typestates (`EthTxOutcome`, `UsbHandshakeOutcome`, `CanNodeState`, `SwdOutcome`).
2. **Four Canonical Upper-Layer Patterns Across All 15 Protocols:**
   - **Pattern 1 — Multi-Stage Control & Debug Transactions (`Token/Req` $\to$ `Data` $\to$ `Handshake/Parity`):**
     - **USB 1.1 Low-Speed (`usb_ls`):** `UsbIdle` $\to$ `UsbTokenSent` $\to$ `UsbData0Sent` $\to$ `UsbHandshakeOutcome { Ack(UsbIdle), Nak(UsbRetry), Stall }`, paired with `UsbTokenPacket` (`u32`) and `UsbSetupPacket` (`[u32; 3]`).
     - **ARM SWD (`swd`):** `SwdIdle` $\to$ `SwdRequestSent` $\to$ `SwdOutcome { Ok(u32, SwdIdle), Wait(SwdRetry), Fault }`, paired with `SwdRequest` (`0xA5` `DP_IDCODE_READ` with even parity) and 33rd-bit hardware parity check (`status.crc_valid`).
     - **IEEE 1149.1 JTAG (`jtag`):** `JtagReset` $\to$ `JtagRunTestIdle` $\to$ `JtagShiftDr` $\to$ `(JtagIdcode, JtagRunTestIdle)`, paired with `JtagIdcode` bitfield extractor.
   - **Pattern 2 — Contention, Exponential Backoff & Fault Confinement (`Idle` $\to$ `InFlight` $\to$ `Clean | Backoff | BusOff`):**
     - **10BASE-T Ethernet (`eth_10baset`):** `EthIdle` $\to$ `EthInFlight` $\to$ `EthTxOutcome { Sent(EthIdle), Collided(EthBackoffRequired) }` (where `EthBackoffRequired` has no `.send_frame()` method and must call `.apply_backoff(prng_seed)` first), paired with `EthernetFrameCodec` and `ArpPacket`.
     - **CAN 2.0A / 2.0B (`can_2_0b`):** `CanSession<B, CanErrorActive>` $\leftrightarrow$ `CanSession<B, CanErrorPassive>` $\to$ `CanSession<B, CanBusOff>` (where `CanBusOff` has no `.transmit()` method until `.recover_128_idle_occurrences()` completes), paired with `CanFrame20B` (`[u32; 4]` bit-packer/unpacker).
   - **Pattern 3 — Command / Address $\to$ ACK & Hardware CRC-Checked Bus Transactions:**
     - **I2C EEPROM (`i2c_eeprom`, `i2c_eeprom_looped`):** `I2cIdle` $\to$ `I2cInFlight` $\to$ `I2cOutcome { Acked(I2cIdle), NackAborted(I2cIdle) }`, paired with `I2cEepromWrite`.
     - **SMBus / PMBus PEC (`smbus_pec_write`):** `SmbusIdle` $\to$ `SmbusInFlight` $\to$ `SmbusOutcome { PecVerified(SmbusIdle), NackOrPecErr }`, paired with `SmbusWriteBytePec` (CRC-8 `poly=0x07`).
     - **SPI Flash (`spi_flash`) & Dallas 1-Wire (`onewire_master`):** `SpiIdle` $\to$ `SpiCommandIssued` $\to$ `(u32, SpiIdle)` (`SpiFlashCmd`); `OnewireIdle` $\to$ `OnewireRomSearch` $\to$ `Result<(OnewireRom64, OnewireIdle), CrcMismatch>` (Dallas CRC-8 `poly=0x31`).
   - **Pattern 4 — Framed Sensor, Lighting, Automotive & Peripheral Streams:**
     - **LIN 2.2A (`lin_2_2`):** `LinIdle` $\to$ `LinHeaderSent` $\to$ `LinIdle` (`LinProtectedId` $P_0/P_1$ parity + enhanced checksum).
     - **SAE J2716 SENT (`sent_frame`):** `SentIdle` $\to$ `SentStreaming` $\to$ `SentIdle` (`SentFastFrame` with CRC-4 `poly=0x1D, seed=0x5`).
     - **ANSI E1.11 DMX512 (`dmx512`) & UART 8N1 (`uart_tx`):** `DmxIdle` $\to$ `DmxBreakSent` $\to$ `DmxIdle` (`DmxUniverseFrame`); `UartIdle` $\to$ `UartStreaming` $\to$ `UartIdle` (`UartFrameCodec`).
     - **PS/2 Keyboard/Mouse (`ps2`):** `Ps2HostSession<B, S>` (`CmdIdle` $\to$ `CmdInFlight` $\to$ `CmdIdle`) + `Ps2ScanCodeFrame` (11-bit frame builder/parser + Set-2 make/break decoder + hardware odd-parity check).
3. **Complementary Formal Verification Chain (`TLA+` $\leftrightarrow$ `check.ml` $\leftrightarrow$ `Kani`):**
   - **TLA+ ([`formal/tla/`](../../formal/tla/README.md))** abstracts data words to small IDs (`Ids == 0..N`) to prove over all asynchronous clock/synchronizer interleavings (`sync0..2`, `Th`, `Tl`, `HostSync`) that 8-nibble words and 33rd-bit status tags never tear, drop, or lose IRQs (`F1`–`F4`).
   - **Kani Bounded Model Checking (`#[cfg(kani)]` in [`generated_host.rs`](../../firmware/host-bus/src/generated_host.rs))** takes over at the untorn 32-bit `u32` boundary and proves over all $2^{32}$ / $2^{64}$ symbolic bit-vector inputs (`CBMC 6.11.0`, `307/307` checks across `K1`–`K5`) that codec round-trips are lossless and panic-free (`K1`), single-bit wire corruptions are 100% rejected (`K2`), the `SBB-01` 1-bit Galois LFSR agrees bit-for-bit with software parity (`K3`), CAN ISO 11898-1 Rule 6 holds (`K4`), and IEEE 802.3 backoff + `RxStatus::from_raw` / `to_raw` never overflow (`K5`). Details: [`docs/plans/UPPER-LAYER-TYPESTATE.md` (§7)](../plans/UPPER-LAYER-TYPESTATE.md).
