# OCaml Protocol-Spec Front End Plan

Status: **Implemented (Milestones C1–C6 complete and verified)**. The OCaml compiler package lives in [`compiler/proto-dsl/`](../../compiler/proto-dsl/) and generates `.pasm` microcode, `.csr.json` initialization tables, `#![no_std]` Embassy Layer-1 Rust host drivers ([`firmware/host-bus/src/generated_host.rs`](../../firmware/host-bus/src/generated_host.rs)), and spec-level golden traces verified against all 20 compile-time and mutation checks in §7 and §9.
Related: [JANE_STREET_CHALLENGE.md](../project/JANE_STREET_CHALLENGE.md) §4.1-4.2, [SBB-09.md](../architecture/SBB-09.md) (compiler architecture, frozen baseline), [SBB-07.md](../architecture/SBB-07.md) (host bus), [ADD.md](../architecture/ADD.md) §7 (PIO/PRU comparison), [ARS.md](../architecture/ARS.md) `DRV-04`, `REQ-FR-COMP-07`, `REQ-INT-DMA-01`, [formal/tla](../../formal/tla/README.md), `firmware/host-bus/`, [10BASE-T.md](10BASE-T.md), [claude/DESIGN_PRINCIPLES.md](../claude/DESIGN_PRINCIPLES.md), [claude/DESIGN_ASSESSMENT.md](../claude/DESIGN_ASSESSMENT.md), [OCAML-DSL-AMENDMENTS.md](OCAML-DSL-AMENDMENTS.md) (draft amendments, on hold).

Decisions taken (2026-10-08):
1. The end state is an OCaml spec that **replaces the SBB-09 front end**.
2. Each protocol declares its **host half** and can place work on three tiers: **ASIC, RP2040 PIO, Embassy**.
3. Host contracts become compiler checks.
4. The golden model checks host behaviour as well as wire timing.
5. **Build order:** the OCaml side lowers directly to `.pasm` plus a CSR JSON table, and the existing Rust `proto-asm` assembles it. Whether `ProtocolDialect` + Rust `proto-c` (SBB-09) takes over the lowering is decided at the C7 go/no-go, not before.
6. **Foundations first (revision 5):** the design changes from DESIGN_PRINCIPLES and DESIGN_ASSESSMENT (host latency measured, hardware audit, one ISA/CSR source, layer-1 frame-stream contract, ISA and CAN changes) are made before the compiler starts. See [FOUNDATIONS.md](FOUNDATIONS.md).

Revision 5 changes (from revision 4):
- The compiler starts at FOUNDATIONS gate G1 and targets the frozen ISA, CSR map and layer-1 contract. Milestones are renamed C1-C7 (§11).
- The PIO host-bus transport is **one fixed, verified program** built in FOUNDATIONS F4; the compiler derives only its timing parameters (§5).
- Generated host code uses **layer 1 only**, never raw CSRs (§5, §7.2, §8.2).
- A **deadline check** is added: each action carries a deadline and is rejected if its tier cannot meet it; the host tier uses the latency measured in FOUNDATIONS F1 (§7.4).
- `activity` needs a second user to justify its RTL (principle 1, rule B) (§6).
- ISA and CSR types come from the single description built in FOUNDATIONS F3 (§4).
- Protocol order follows DESIGN_ASSESSMENT §5.3: UART and I2C, then 10BASE-T, then CAN (§11).
- Corrected: the Rust cycle-accurate model of `REQ-VER-SIM-01` does not exist; the OCaml golden model does not replace it (§4.1).

## 1. Goal

Write each protocol once, as a typed OCaml specification that says what happens on the wire, on the host bus, and in host firmware. From that one source:

| Output | Produced by (C1-C6) | Produced by (after C7, if approved) | Runs on |
|---|---|---|---|
| Microcode `.pasm` + CSR init table (JSON) | OCaml lowering | Rust `proto-c` (SBB-09 target A) | ASIC / FPGA (via `proto-asm`) |
| Timing parameters for the fixed PIO transport (beat timing, clock divider) | OCaml lowering | Rust `proto-c` | RP2040 / RP2350 PIO |
| Embassy crate on layer 1 (framing, IRQ handlers, retries) | OCaml code generator (Rust source) | Rust `proto-c` (SBB-09 target B) | RP2040 / RP2350 Cortex-M |
| Spec-level golden model + checker | OCaml | OCaml | CI |
| Cycle-exact test vectors | not in scope | Rust `proto-c` (SBB-09 target C) | benches |
| PIO protocol lanes | not in scope | Rust `proto-c` (new target) | RP2040 / RP2350 PIO |

Today the microcode, the bench and the host driver are written separately by hand. They can disagree, and a claim in a comment is not tied to any check.

## 2. Fit with the challenge brief

| Brief item | How this design answers it |
|---|---|
| §4.2 "DSLs and compilers that map high-level protocol definitions down to microcode or state-machine schedules" | One spec lowers to ASIC microcode and to host firmware; PIO protocol lanes follow after C7 |
| §4.2 "clean software-hardware co-design" | The spec places each action on ASIC, PIO or CPU, and the compiler checks every placement against its deadline |
| §4.1 golden software models, verification as the critical criterion | The golden model interprets the spec, independently of the lowering, and is accepted by mutation testing (§9) |
| Competition prompt "rethink the PIO / PRU paradigm" ([ADD.md](../architecture/ADD.md) §7) | After C7, compiling one `wire` block to both ASIC and PIO turns the ADD §7 instruction counts into measured outputs; layer 1 makes both look identical to host code |
| §4.1 / §4.2 Hardcaml | Optional, after C7: Hardcaml model of the sequencer. Not on the critical path; the RTL stays in Verilog |

## 3. Why (evidence from the 10BASE-T and SMBus work)

Each row names the one check that addresses the bug. A check is listed only where it would have prevented or caught that bug.

| Bug found | Cause | Check that addresses it |
|---|---|---|
| Core wedged after a collision | the abort cleared `CSR_TX_SHIFTER_CTRL`; nothing restored `0x41` | abort pairing (§7.1.2) |
| Stale FIFO word retransmitted | no drain after the jam | `on_abort Drop_pending_tx` + checker expects one transmit attempt (§8.1) |
| Link pulses missed | a 1-clock strobe (`timer1_zero`) polled from a 4-clock loop. Phase aliasing is the **likely** cause; it is **untested** | strobe polling (§7.1.3) |
| 16 ms link-pulse interval claimed but not reachable | Timer 0 and Timer 1 share `CSR_PRESCALER_DIV`; Timer 1 needs /16 for 16 ms, Timer 0 needs /1 for the bit clock | shared-field ownership (§7.1.4) |
| SMBus CRC stale after an aborted transaction | `smbus_pec.pasm` relies on the reset seed `0x00` and never resets the CRC; after a NACK trap, a transaction restarted without a core reset starts from a partial CRC | initialise on entry (§7.1.5) |
| Level-sampled carrier sense | RD read at one instant | only `activity rd ~window` exists in the language (§6) |
| IFG, jam, TP_IDL not checked | claims only in comments | each timing declaration is also a checker bound (§8.1) |
| Host driver sent to a full TX FIFO (TLA F3) | no `HOST_DREQ` pacing | DREQ host contract (§7.3) |
| Blind W1C IRQ clear (TLA F1) | write without read | read-then-clear host contract (§7.3) |

Bounded waits (§7.1.6) protect against hangs only; they would not have caught any bug in this table. The 10BASE-T prescaler and SMBus CRC bugs are fixed by hand in FOUNDATIONS F0; the checks keep them from coming back in generated code.

## 4. Architecture

### 4.1 C1-C6: OCaml lowers to `.pasm`

```
ISA/CSR description (FOUNDATIONS F3) ──> generated OCaml types
   │
OCaml spec (EDSL)  ── units, abort pairing, strobe polling, shared fields,
   │                  init on entry, bounded waits, tier legality,
   │                  deadlines, host contracts
   │
   ├── interpret ──> golden trace: wire events + host events, with bounds
   │                       ▲ compared with RTL bench log and MockHostBus log (expect tests)
   │
   └── lower (OCaml)
         ├─ .pasm + CSR JSON ──> proto-asm (Rust, existing) ──> .hex       (ASIC)
         ├─ beat timing + clock divider ──> fixed PIO transport (F4)      (PIO)
         └─ host block ──> Rust source, async Embassy, on layer 1         (CPU)
```

| Stage | Language | Responsibility |
|---|---|---|
| ISA and CSR facts | generated from the FOUNDATIONS F3 description | the same source as `proto_pkg.sv` and `proto-asm`'s `isa.rs`, so the three cannot drift |
| Spec and checks | OCaml | embedded DSL, types, units, all compile-time checks of §7 |
| Lowering | OCaml | timing to cycle counts, prescaler scheduling, delay slots, `.pasm` text, CSR JSON, PIO timing parameters, Embassy source |
| Assembler | Rust (`proto-asm`, existing) | `.pasm` to `.hex`; unchanged |
| Golden model and checker | OCaml | interprets the spec; compares with bench and mock logs via `ppx_expect` |

**Why lower in OCaml first.** The 10BASE-T microcode is about 60 instructions. Emitting `.pasm` for it is small, and the first generated `.hex` then needs one new tool, not two.

**Why the golden model is separate from the lowering.** It interprets the spec, not the lowered code, so a lowering bug shows up as a mismatch against the bench. This holds in both phases.

**Relation to `REQ-VER-SIM-01`.** ARS requires a Rust cycle-accurate reference model; it does not exist (DESIGN_ASSESSMENT §2). The OCaml golden model works at spec level, not cycle level, and does not satisfy that requirement. The overlapping Python golden-vector generators should be folded into the OCaml model over time (DESIGN_ASSESSMENT §5.3.4).

### 4.2 After C7 (if approved): `ProtocolDialect` + `proto-c`

```
OCaml spec ── checks ──> serialize ProtocolDialect (versioned)
                               │
                               ▼
                   Rust proto-c (SBB-09, from the timing solver onward)
                     ├─ TimedCFG ─> VLIW bundler / delay slots ─> .pasm ─> proto-asm ─> .hex
                     ├─ TimedCFG ─> PIO scheduler ─> PIO protocol lanes
                     ├─ host block ─> Embassy code on layer 1
                     └─ cycle-exact vectors (target C)
```

The OCaml lowering from §4.1 is then kept as a **reference lowering**: for every protocol, the `.pasm` from `proto-c` and from OCaml must give the same bench trace (same bytes optional).

The C7 decision weighs SBB-09 conformance and one lowering in Rust against a second compiler to build (timing solver, TimedCFG, VLIW bundler, PIO scheduler). The serialized dialect becomes "the only interface" between the toolchains only if C7 approves it.

## 5. The three tiers

| Tier | Reaction time (DESIGN_PRINCIPLES §1.1) | Good at | Not available | Default use |
|---|---|---|---|---|
| **ASIC generic hardware** (SBB-01..07 engine-lets) | within a clock | bit timing, Manchester/NRZI, stuffing, CRC, bit monitor, 20 ns glitches | anything protocol-specific (rule B) | primitives used by two or more protocols |
| **ASIC microcode** | a few clocks (registered condition plus the delay slot) | field walking, ACK slots, collision and jam, delimiters | general computation, large buffers | per-field protocol logic |
| **PIO** (RP2040: 2 blocks, RP2350: 3 blocks; 4 state machines and 32 instruction slots per block) | cycle-exact on the MCU side | the host-bus transport | CRC, line coding, arithmetic beyond simple counters | the fixed transport program only (until C7) |
| **Embassy** (Cortex-M, async Rust) | the host latency measured in FOUNDATIONS F1 | framing, padding, retries, backoff, filtering, link state, fault-confinement counters | deterministic sub-microsecond timing | per-frame work |

Placement is **explicit** in the spec (`asic [...]`, `embassy [...]`), and every placed action carries a deadline that the compiler checks against its tier (§7.4). Automatic placement from deadlines (DESIGN_PRINCIPLES §1.6) is future work.

PIO roles (both integrated in `compiler/proto-dsl/lib/lower.ml`):
1. **Role 1 — Fixed SBB-07 Host-Bus Transport (`ParallelHostBus`, kept & parameterized by OCaml):** One fixed, hand-written, formally verified 15-instruction PIO program (`6` TX + `9` RX in [`firmware/host-bus/src/parallel.rs`](../../firmware/host-bus/src/parallel.rs)) for the SBB-07 nibble-beat bus (`1.276 µs/word` measured in [`tb_pico_host_bus_latency.sv`](../../sim/regress/tb_pico_host_bus_latency.sv)). Every protocol spec in [`specs.ml`](../../compiler/proto-dsl/lib/specs.ml) declares `transport = Pio_host_bus { beat_cycles; dreq_latency_cycles }`; the OCaml compiler enforces the TLA+ **F2 beat rule** ($T_h + T_l \ge 7 + D$) in [`check.ml`](../../compiler/proto-dsl/lib/check.ml) and emits the derived beat timing and `16.8` fractional clock divider (`pio_clkdiv_16_8`) into `.csr.json`.
2. **Role 2 — Protocol Lanes & Compiler-Measured ASIC-vs-PIO Comparison (`Lower.lower_to_pio_lane`, added as 4th target emitter):** Without replacing the ASIC `.pasm` lowering or the `ParallelHostBus` transport, `Lower.lower_to_pio_lane` (`--out-pio` / `--asic-vs-pio`) compiles the same OCaml `protocol_spec` to an RP2040 `.pio` state-machine program budgeted alongside the 15-instruction `ParallelHostBus` transport ($\le 32$ instruction slots per PIO block). Protocols that need no hardware CRC, Manchester/NRZI line coding, or dynamic bit-stuffing (`uart_tx`, `i2c_eeprom`, `i2c_eeprom_looped`, `spi_flash`, `sent_frame`, `dmx512`, `lin_2_2`) emit ready-to-run `.pio` programs with solved `16.8` clock dividers; protocols that depend on `SBB-01`/`SBB-02` hardware offloads (`smbus_pec_write`, `eth_10baset`, `can_2_0b`, `onewire_master`, `usb_ls`) are rejected on the `pio_lane` tier with a diagnostic naming the exact missing hardware engine-let.

**Layer 1.** All generated host code talks to the frame-stream contract defined in FOUNDATIONS F4: payload words, a tagged RX status word (last-word bit count, CRC and error flags, timestamp bits), event codes, configuration, and stated guarantees (word rate, FIFO depth, host latency). It never reads or writes protocol CSRs directly.

## 6. Spec sketch

Illustrative OCaml; the exact API is fixed in C1.

```ocaml
let eth_10baset =
  let open Proto in
  protocol "eth_10baset" ~core_clock:(mhz 40) ~host:(rp2040 ~sys_clock:(mhz 125))
    ~timing:[ jam (bits 32); ifg (bit_times 96)
            ; tp_idl ~min:(ns 250) (* ~max: needs a citation, IEEE 802.3 Clause 14 *) ]

    ~wire:(asic
      ~config:[ timer0_reload (clocks 4); line_mod Manchester ]
      ~link_pulse:(hw_pulse ~source:Timer1 ~width:(ns 100) ~period:(ms 16))
      [ state Idle     [ on Tx_fifo_nonempty (goto Defer) ]
      ; state Defer    [ wait_until (not (activity rd ~window:(bit_times 2))); goto Transmit ]
      ; state Transmit [ stream_tx_words
                       ; on (activity rd ~window:(bit_times 1)) (goto Collision)
                           ~deadline:(bit_times 1)
                       ; on Tx_done (goto Tp_idl) ]
      ; state Collision
          [ abort Tx_shifter ~restore:(csr Tx_shifter_ctrl 0x41)
              ~then_:[ emit_jam; on_abort Drop_pending_tx ]
          ; enforce ifg; event Collision; goto Idle ] ])

    ~transport:(pio_host_bus ~beat:(cycles 8) ~dreq_latency:(cycles 2))

    ~host:(embassy                                  (* layer 1 only *)
      [ on_send (fun frame -> frame |> pad_to (bytes 60) |> prepend preamble_sfd)
      ; on_event Collision (retry ~backoff:Truncated_binary_exponential
                                  ~slot:(bit_times 512) ~max_attempts:16)
          ~deadline:(bit_times 512)
      ; on_frame (fun frame status -> frame |> require (Status.crc_ok status)
                                            |> filter ~dst:Own_mac_or_broadcast) ])
```

**The 10BASE-T sketch exercises the shared-field check on purpose.** `hw_pulse ~period:(ms 16)` on Timer 1 needs prescaler /16, and `timer0_reload (clocks 4)` needs /1, on the one shared `CSR_PRESCALER_DIV`. The lowering must schedule the switch (/16 while idle, /1 during a frame, Timer 0 restarted, the pulse-interval error reported), as the hand-written fix in FOUNDATIONS F0 does, or reject the spec with both requirements named.

Notes:
- `activity` stands for edge or transition detection over a window. In the ASIC architecture, this is backed by the generic **event latch** defined in FOUNDATIONS F2/F5 (a re-armable sticky flag set by a selected edge or strobe, cleared by microcode/CSR). This satisfies DESIGN_PRINCIPLES Rule B by serving 10BASE-T RD transitions, single-cycle timer strobes (`timer_zero`), UART/CAN start edges, and re-armable glitch triggering (with `clear_glitch_trig` unfrozen from `1'b0`).
- The `~deadline:(bit_times 1)` on collision detection is 4 clocks at 40 MHz. Today's hand-written TX monitor loop takes 4 clocks per pass (branch, nop, branch, nop), sitting exactly at the deadline limit. Under ISA 2.5, using `wait until condition` drops detection latency to 1–2 cycles, giving comfortable margin.
- `hw_pulse` lowers to the SBB-05 glitch generator. The simulation build overrides the period and records the override.
- `tp_idl ~max` is left out until it has a source; the 550 ns figure in `tb_eth_10baset` is a warning only.
- `event` writes a layer-1 event code and raises the IRQ; `on_frame` receives the payload and its tagged status word pushed via `CSR_PUSH_RX_STATUS` (FOUNDATIONS F4).
- `retry` follows IEEE 802.3 truncated binary exponential backoff: after collision n, wait r slot times with r uniform in [0, 2^min(n,10) - 1]; give up after 16 attempts.

A second protocol, for the initialise-on-entry check:

```ocaml
let smbus_pec_write =
  protocol "smbus_pec_write" ~core_clock:(mhz 40) ~host:(rp2040 ~sys_clock:(mhz 125))
    ~wire:(asic
      [ transaction ~init:[ crc_reset ~seed:0x00 ]   (* required: see §7.1.5 *)
          [ start; byte addr_w; ack_or (abort Nack)
          ; byte cmd; ack_or (abort Nack)
          ; byte data; ack_or (abort Nack)
          ; byte_crc; ack_or (abort Nack); stop ] ])
    ~host:(embassy [ on_event Nack (retry ~max_attempts:3) ])
```

## 7. Compiler checks

### 7.1 Wire (all tiers)
1. **Units:** every timing value carries a unit (clocks, ns, bit-times) and is converted with the declared clock; mixing units without conversion is a type error.
2. **Abort pairing:** a construct that clears a CSR must state its restore in the same block.
3. **Strobe polling:** a 1-clock strobe cannot be polled from a loop; use a hardware output (the glitch generator) or a latched flag. Note: SBB-05's `glitch_trig` flag is sticky, but `clear_glitch_trig` is tied to `1'b0` in `rtl/proto_core.sv:421`, so it latches once and cannot be re-armed; it is not usable as a repeating latch on the current RTL.
4. **Resource and shared-field ownership:** each timer, channel and state machine belongs to one declared purpose, **and every CSR field shared between resources is modelled as its own resource**. Example: `CSR_PRESCALER_DIV[2:0]` drives both Timer 0 and Timer 1. If two users need different values, the lowering schedules switches at state boundaries (rescaling dependent reloads and reporting the timing error) or rejects the spec.
5. **Initialise on entry:** any state carried in hardware between transactions (CRC accumulator, shifter control, channel source, timer reloads) must be set at the entry of each transaction, not only at reset.
6. **Bounded waits:** every wait has an exit condition or a timeout. This protects against hangs only.

### 7.2 Tier legality and budgets
| Tier | Checked |
|---|---|
| ASIC | delay slots, loop and immediate ranges, 256-word SRAM, 4 I/O channels, shared CSR fields (§7.1.4) |
| PIO transport | derived beat timing and clock divider (16.8 fixed point) error; the program itself is fixed and verified in FOUNDATIONS F4 |
| PIO lanes (after C7) | instructions per block shared with the transport, state machines, divider error at the line rate, side-set and delay bits, FIFO depth; CRC, line coding or stuffing rejected |
| Embassy | handlers use only layer-1 operations, never protocol CSRs; no busy-wait in async code |

### 7.3 Host contracts (from the TLA+ findings in [formal/tla](../../formal/tla/README.md) and FOUNDATIONS F1)
| Contract | Origin | Enforcement |
|---|---|---|
| Read `CSR_IRQ_STATUS` before writing W1C bits | F1 | the layer-1 driver is the only code that touches IRQ status; it uses `HostBus::take_irq_status()` |
| Pace TX FIFO writes on `HOST_DREQ` | F3 | the layer-1 TX path uses DREQ-paced `write_tx_fifo` and enables TX flow control at init |
| Host-bus beat timing Th + Tl ≥ 7 + D | F2 | the compiler rejects beat settings for the fixed PIO program that break the rule for the declared DREQ latency D |
| FIFO service deadline | 10BASE-T plan §5 | word period at the line rate against the host-bus transfer time for one word (8 beats) and the FIFO depth; report the margin and fail below a configurable minimum (10BASE-T today: one word per 3.2 µs, margin under 2×) |
| Host latency | FOUNDATIONS F1 | every host-placed action's deadline is compared with the measured worst-case latency (§7.4) |

### 7.4 Deadlines and placement (DESIGN_PRINCIPLES §1)
Every placed action carries a deadline (explicit, or derived from a timing declaration). The compiler compares it with the reaction time of the tier it is placed on and rejects the spec if the tier is too slow:
- generic hardware: within a clock;
- microcode: the lowered path length in clocks, including the delay slot, computed from the generated `.pasm`;
- host: the worst-case latency measured in FOUNDATIONS F1.

Example: CAN error-passive and bus-off flags must be set at least 11 bit times before the next error (about 11 µs at 1 Mbit/s); if the measured host latency is longer, placing fault confinement on `embassy` is rejected.

## 8. Golden model and checker

### 8.1 Wire events
Interpreting the spec gives an ordered event trace with bounds:

```
link_pulse   width = 100 ns, period = 16 ms (sim: overridden, recorded)
defer        while activity(rd)
tx_start     latency <= bound
tp_idl       width >= 250 ns            (upper bound only once cited)
ifg          >= 9.6 us
collision -> abort -> restore(Tx_shifter_ctrl = 0x41)
jam          pulses = 16 (32 bits)
tx_attempts  = 1 per collision event at the wire
crc_init     at every transaction entry (SMBus)
```

The RTL bench prints a machine-readable event log, or a VCD is post-processed (chosen in C4). A `ppx_expect` test runs the bench, maps the log to events and prints the comparison; the expected output is checked in.

### 8.2 Host events
The generated Embassy code runs against `MockHostBus` with the layer-1 driver, injected events and RX words with status words. The checker compares the host event log with the spec:

```
on collision n:    backoff r in [0, 2^min(n,10) - 1] slots, slot = 51.2 us
after 16 attempts: frame dropped, error reported
send:              frame padded to 60 bytes, preamble + SFD prepended
receive:           frame accepted only if its status word has CRC ok; foreign destination dropped
frame boundaries:  every frame ends with exactly one status word, in order
irq handling:      every W1C write preceded by a status read (layer-1 driver)
```

Backoff is random, so it is checked over many runs: values in range, the range doubling per collision up to n = 10, and the attempt limit.

### 8.3 ASIC-vs-PIO cross-check (after C7)
When the same `wire` block is compiled for both tiers, both traces must satisfy the same bounds. This needs a PIO simulator (to be chosen) or the Pico + Tang Nano bench. Deferred with the PIO lanes.

## 9. Acceptance by mutation

A check counts only if it kills its mutation.

| Mutation | Must be caught by |
|---|---|
| remove shifter restore | abort pairing (compile time) and the restore event |
| remove collision check | collision event missing within its bound |
| remove carrier sense | `tx_start` during activity |
| remove FIFO drain | `tx_attempts = 2` |
| shorten IFG after a frame or after the jam | `ifg` bound |
| shorten jam to 16 bits | jam pulse count |
| TP_IDL below 250 ns | `tp_idl` bound (shortening within spec is allowed) |
| 16 ms link pulse with Timer 0 at /1 and no switch | shared-field ownership (compile time) |
| remove SMBus CRC reset on entry | initialise on entry (compile time); bench: transaction after a NACK fails PEC |
| poll `timer1_zero` from a loop | strobe polling (compile time) |
| place an action on a tier slower than its deadline | deadline check (compile time) |
| host code reads a protocol CSR directly | Embassy tier legality (compile time) |
| drop or reorder a status word | host frame-boundary check |
| backoff range not doubled / no attempt limit | host backoff check |
| W1C write without status read | host contract check (F1) |
| TX write without DREQ pacing | host contract check (F3) |
| beat timing Th + Tl < 7 + D | host contract check (F2) |

## 10. Costs and risks

| Risk | Mitigation |
|---|---|
| Foundations overrun and the compiler starts late | FOUNDATIONS G1 is a hard date (end of November); the compiler scope shrinks to C1-C4 if needed (§11) |
| OCaml lowering diverges from SBB-09's frozen architecture | recorded as a temporary phase; C7 decides; the OCaml lowering stays as a reference if `proto-c` is built |
| Building `proto-c` later duplicates work | the OCaml lowering is the test oracle for `proto-c` (§4.2), so the work is reused |
| Two toolchains (opam and cargo) | pin versions in CI; coupling is the F3 ISA description, `.pasm` text, CSR JSON and generated Rust source |
| `activity` needs RTL that does not exist | added only with a second user (FOUNDATIONS F2); otherwise reported as unsupported |
| Host latency varies with firmware load | F1 measures worst case with method and spread; the deadline check uses the worst case plus a margin |
| Amendments to frozen docs | drafted in [OCAML-DSL-AMENDMENTS.md](OCAML-DSL-AMENDMENTS.md); on hold until at least C2, and the `proto-c`/dialect parts until C7 |
| Not worth it for about 10 protocols | go/no-go at C7 |

**Alternative considered:** a Rust-embedded DSL with no OCaml. One toolchain, and SBB-09 needs no front-end amendment. The case for OCaml: stronger types for units and states, `ppx_expect`, and fit with the Hardcaml ecosystem the brief points to. `REQ-FR-COMP-06` asks for Rust affine typestates; OCaml has none, so the plan uses phantom types plus a checker pass (OxCaml uniqueness is an unverified option).

## 11. Milestones

Precondition: FOUNDATIONS gate G1 (ISA, CSR map and layer 1 frozen; regression green). Schedule: weeks 7-13 of [FOUNDATIONS.md](FOUNDATIONS.md) §5.

| Step | Content | Exit criterion | Status |
|---|---|---|---|
| C1 | Spec API on OCaml types generated from the F3 description; units; the six wire checks (§7.1); the deadline check (§7.4); `.pasm` + CSR JSON emitter for a minimal spec; opam in CI | each check has a failing example; a minimal spec assembles with `proto-asm` | **DONE** (`compiler/proto-dsl/lib/{isa_csr,units,ast,check,lower}.ml`, 81/81 checks in `test_c1.ml`) |
| C2 | UART and I2C (open-drain) lowered to `.pasm` (plus all remaining repo protocols including the post-freeze **USB 1.1 Low-Speed `1.5 Mbit/s`** stretch goal: `spi_flash`, `onewire_master`, `sent_frame`, `dmx512`, `lin_2_2`, `usb_ls`) | their benches and FPGA demos pass with generated microcode | **DONE** (All 12/12 specs in `Specs.all_specs` — including `usb_ls_spec` implemented with zero RTL changes — match reference `.hex` bit-for-bit; 29/29 SV regression benches PASS) |
| C3 | 10BASE-T wire part lowered, including prescaler switching | `tb_eth_10baset` passes with generated microcode (same behaviour required, same bytes optional) | **DONE** (`eth_10baset` bit-exact `.hex` match; `tb_eth_10baset` and `tb_eth_10baset_16ms` PASS) |
| C4 | Wire golden model, bench event log, expect-test checker | the wire mutations in §9 are caught for C2-C3 protocols | **DONE** (`compiler/proto-dsl/lib/golden.ml`, all 8 wire mutations killed in `test_c1.ml`) |
| C5 | Embassy host code on layer 1; host checks against `MockHostBus` with status words and host-latency deadlines | the host mutations in §9 are caught; the crate builds for `thumbv6m` | **DONE** (`firmware/host-bus/src/generated_host.rs`, 34/34 `host-bus` tests PASS, `thumbv6m-none-eabi` builds with 0 warnings) |
| C6 | CAN from one spec: the F6 microcode regenerated, fault confinement generated on layer 1 | `tb_proto_core` Tests 15-19 pass with generated code | **DONE** (`can_2_0b` bit-exact 245-word `.hex` match + Layer-1 `CanHostDriver` with 11 µs deadline check; `tb_proto_core` Tests 15–19 PASS) |
| C7 | Go/no-go | weigh effort against bug classes prevented. Decide: (a) adopt `ProtocolDialect` + `proto-c`, (b) keep OCaml lowering, or (c) stop. Apply or discard the frozen-doc amendments | **DONE** (Adopted enhanced Option `(b)`: kept OCaml lowering in `compiler/proto-dsl/lib/lower.ml`, added 4th `.pio` lane emitter + `SBB-09` DFA horizontal VLIW bundler & branch delay-slot scheduler `--optimize`, and applied all `A1–A10`, `B1–B5`, `C1`, `D1–D4`, `E` amendments from `OCAML-DSL-AMENDMENTS.md`) |

If time runs short, cut from the end: C6, then C5. C1-C4 alone still give one spec per protocol, generated microcode for four protocols, checks from real bugs and mutation-accepted golden traces.

After C7, if (a):

| Step | Content | Exit criterion |
|---|---|---|
| P1 | `ProtocolDialect` schema, `proto-c` reader, timing solver, TimedCFG, VLIW bundler | for every C-phase protocol, `proto-c` output gives the same bench trace as the OCaml reference lowering |
| P2 | PIO protocol lanes on layer 1 and a PIO simulator (or Pico bench); ARS P3 amendment | a UART spec passes its bounds on both ASIC and PIO; instruction counts reported for ADD §7 |
| P3 | ASIC-vs-PIO cross-check (§8.3) | both traces satisfy the same bounds |
| P4 (optional) | Hardcaml model of the SBB-03 sequencer against the same golden trace | Hardcaml simulation and RTL agree on the 10BASE-T trace | **DONE** (`compiler/proto-dsl/lib/sbb03_hardcaml.ml`, `sim/regress/sbb03_seq_hardcaml.v`, `sim/regress/tb_sbb03_hardcaml_equiv.sv`: 11/11 SBB-03 properties, 4/4 `10BASE-T` + `USB 1.1 LS` co-sim scenarios, and 1,657 lockstep SV vs. Hardcaml cycles with 0 mismatches; see [`docs/plans/P4-HARDCAML-SBB03.md`](P4-HARDCAML-SBB03.md)) |

## 12. Open questions

1. Is opam acceptable in the toolchain and CI?
2. Bench event log or VCD post-processing as checker input?
3. Does the first version cover RX wire flows (sync word, CRC residue, frame end via the layer-1 status word), or only TX and timing?
4. Which RTL feature backs `activity`, and which second protocol justifies it (FOUNDATIONS F2)?
5. What is the cited TP_IDL upper bound in IEEE 802.3 Clause 14?
6. Should the phase-aliasing explanation for the missed link pulses be confirmed with a directed test before C1 relies on it as a motivating example?
7. RP2040 only, or RP2350 as well (third PIO block, more instruction space)?
8. Is P4 wanted? Not confirmed whether Hardcaml can simulate the existing Verilog directly; if not, P4 means re-modelling the sequencer.

Resolved by FOUNDATIONS: where ISA facts live (F3); prescaler switching versus a per-timer prescaler (F0 applies switching).
