# OCaml Protocol-Spec Front End Plan

Status: proposal, revision 4. Nothing here is implemented. There is no OCaml code in the repo, and `proto-c` ([SBB-09.md](../../SBB-09.md)) does not exist yet; only the assembler `compiler/proto-asm` does.
Related: [JANE_STREET_CHALLENGE.md](../../JANE_STREET_CHALLENGE.md) §4.1-4.2, [SBB-09.md](../../SBB-09.md) (compiler architecture, frozen baseline), [SBB-07.md](../../SBB-07.md) (host bus), [ADD.md](../../ADD.md) §7 (PIO/PRU comparison), [ARS.md](../../ARS.md) `DRV-04`, `REQ-FR-COMP-07`, `REQ-INT-DMA-01`, [formal/tla](../../formal/tla/README.md), `firmware/host-bus/`, [10BASE-T.md](10BASE-T.md), [OCAML-DSL-AMENDMENTS.md](OCAML-DSL-AMENDMENTS.md) (draft amendments, on hold).

Decisions taken (2026-10-08):
1. The end state is an OCaml spec that **replaces the SBB-09 front end**.
2. Each protocol declares its **host half** and can place work on three tiers: **ASIC, RP2040 PIO, Embassy**.
3. Host contracts become compiler checks.
4. The golden model checks host behaviour as well as wire timing.
5. **Build order (revision 4):** for M1-M6 the OCaml side lowers directly to `.pasm` plus a CSR JSON table, and the existing Rust `proto-asm` assembles it. Whether `ProtocolDialect` + Rust `proto-c` (SBB-09) takes over the lowering is decided at the M7 go/no-go, not before.

Revision 4 changes (from revision 3):
- The `ProtocolDialect` boundary is no longer the first deliverable; the first generated `.hex` needs only the OCaml side (§4).
- The resource check models shared CSR fields, and an initialise-on-entry check is added (§7.1).
- PIO protocol lanes and the ASIC-vs-PIO cross-check move after M7; the PIO host-bus transport stays in scope (§5, §11).
- M6 is a second protocol (§11).
- Evidence claims are corrected: phase aliasing is untested, the TP_IDL upper bound is unsourced, and only some checks map to the 10BASE-T bugs (§3).

## 1. Goal

Write each protocol once, as a typed OCaml specification that says what happens on the wire, on the host bus, and in host firmware. From that one source:

| Output | Produced by (M1-M6) | Produced by (after M7, if approved) | Runs on |
|---|---|---|---|
| Microcode `.pasm` + CSR init table (JSON) | OCaml lowering | Rust `proto-c` (SBB-09 target A) | ASIC / FPGA (via `proto-asm`) |
| Host-bus transport PIO program | OCaml lowering (emits a `pio` crate program) | Rust `proto-c` (new target) | RP2040 / RP2350 PIO |
| Embassy crate (framing, IRQ handlers, DMA, retries) | OCaml code generator (Rust source) | Rust `proto-c` (SBB-09 target B) | RP2040 / RP2350 Cortex-M |
| Spec-level golden model + checker | OCaml | OCaml | CI |
| Cycle-exact test vectors | not in scope | Rust `proto-c` (SBB-09 target C) | benches |
| PIO protocol lanes | not in scope | Rust `proto-c` (new target) | RP2040 / RP2350 PIO |

Today the microcode, the bench and the host driver are written separately by hand. They can disagree, and a claim in a comment is not tied to any check.

## 2. Fit with the challenge brief

| Brief item | How this design answers it |
|---|---|
| §4.2 "DSLs and compilers that map high-level protocol definitions down to microcode or state-machine schedules" | One spec lowers to ASIC microcode and to the PIO host-bus program; PIO protocol lanes follow after M7 |
| §4.2 "clean software-hardware co-design" | The same spec places each part of a protocol on ASIC, PIO or CPU and generates all three |
| §4.1 golden software models, verification as the critical criterion | The golden model interprets the spec, independently of the lowering, and is accepted by mutation testing (§9) |
| Competition prompt "rethink the PIO / PRU paradigm" ([ADD.md](../../ADD.md) §7) | After M7, compiling one `wire` block to both ASIC and PIO turns the ADD §7 instruction counts into measured outputs |
| §4.1 / §4.2 Hardcaml | Optional, after M7: Hardcaml model of the sequencer. Not on the critical path; the RTL stays in signed-off Verilog |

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

Bounded waits (§7.1.6) protect against hangs only; they would not have caught any bug in this table.

## 4. Architecture

### 4.1 M1-M6: OCaml lowers to `.pasm`

```
OCaml spec (EDSL)  ── type + unit checks, abort pairing, shared-field ownership,
   │                  init-on-entry, strobe polling, tier legality, host contracts
   │
   ├── interpret ──> golden trace: wire events + host events, with bounds
   │                       ▲ compared with RTL bench log and MockHostBus log (expect tests)
   │
   └── lower (OCaml)
         ├─ .pasm + CSR JSON ──> proto-asm (Rust, existing) ──> .hex       (ASIC)
         ├─ host-bus transport ──> Rust source using the `pio` crate      (PIO)
         └─ host block ──> Rust source, async Embassy, generic over HostBus (CPU)
```

| Stage | Language | Responsibility |
|---|---|---|
| Spec and checks | OCaml | embedded DSL, types, units, all compile-time checks of §7 |
| Lowering | OCaml | timing to cycle counts, prescaler scheduling, delay slots, `.pasm` text, CSR JSON, PIO transport, Embassy source |
| Assembler | Rust (`proto-asm`, existing) | `.pasm` to `.hex`; unchanged |
| Golden model and checker | OCaml | interprets the spec; compares with bench and mock logs via `ppx_expect` |

**Why lower in OCaml first.** The 10BASE-T microcode is about 60 instructions. Emitting `.pasm` for it is small, and the first generated `.hex` then needs one new tool, not two. The check that matters for M2 (`tb_eth_10baset` passes with generated microcode) does not depend on where the lowering runs.

**Why the golden model is separate from the lowering.** It interprets the spec, not the lowered code, so a lowering bug shows up as a mismatch against the bench. This holds in both phases.

### 4.2 After M7 (if approved): `ProtocolDialect` + `proto-c`

```
OCaml spec ── checks ──> serialize ProtocolDialect (versioned)
                               │
                               ▼
                   Rust proto-c (SBB-09, from the timing solver onward)
                     ├─ TimedCFG ─> VLIW bundler / delay slots ─> .pasm ─> proto-asm ─> .hex
                     ├─ TimedCFG ─> PIO scheduler ─> PIO programs (transport + lanes)
                     ├─ host block ─> Embassy code
                     └─ cycle-exact vectors (target C)
```

The OCaml lowering from §4.1 is then kept as a **reference lowering**: for every protocol, the `.pasm` from `proto-c` and from OCaml must give the same bench trace (same bytes optional). That makes the switch to `proto-c` testable instead of a rewrite on trust.

The M7 decision weighs: SBB-09 conformance and one lowering in Rust, against a second compiler to build (timing solver, TimedCFG, VLIW bundler, PIO scheduler). The serialized dialect becomes "the only interface" between the toolchains only if M7 approves it.

## 5. The three tiers

| Tier | Good at | Not available | Default use |
|---|---|---|---|
| **ASIC** (SBB-01..07 microcode) | wire-rate bit timing, Manchester/NRZI, bit stuffing, CRC, collision and jam, 20 ns glitches | general computation, large buffers | the wire (PHY and the timing-critical MAC parts) |
| **PIO** (RP2040: 2 blocks, RP2350: 3 blocks; 4 state machines and 32 instruction slots per block) | cycle-exact pin sequencing, side-set, DREQ to DMA, autonomous FIFO-to-pin streaming | CRC, line coding, arithmetic beyond simple counters | the host-bus transport |
| **Embassy** (Cortex-M, async Rust) | framing, padding, retries, backoff, filtering, link state, buffering, upper layers | deterministic sub-microsecond timing | everything above the wire |

Placement is **explicit** in the spec (`asic [...]`, `pio [...]`, `embassy [...]`); automatic placement is not in scope. The compiler checks that each placed part is legal for its tier (§7.2).

PIO roles:
1. **Host-bus transport (in scope, M5).** The compiler generates the PIO program for the SBB-07 nibble-beat bus (strobe, command and data beats, `HOST_DREQ` to DMA pacing) from the declared beat timing, with the F2 check (§7.3). This also gives the missing `ParallelHostBus` back end of `firmware/host-bus`. The BL616 host uses the SPI shim instead and has no PIO tier.
2. **Protocol lanes (deferred until after M7).** A protocol, or a sideband of one, whose wire part needs no CRC or line coding (UART, SPI, WS2812, an SMBus `ALERT#` line) could be placed on PIO, and the same `wire` block compiled for both `asic` and `pio` for a cross-check. Deferred because there is no PIO simulator in the repo, so neither the lanes nor the cross-check can be verified yet. The spec API keeps the `pio` placement so that lanes do not need a language change later.

## 6. Spec sketch

Illustrative OCaml; the exact API is fixed in M1.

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
                       ; on Tx_done (goto Tp_idl) ]
      ; state Collision
          [ abort Tx_shifter ~restore:(csr Tx_shifter_ctrl 0x41)
              ~then_:[ emit_jam; on_abort Drop_pending_tx ]
          ; enforce ifg; raise_irq Collision; goto Idle ] ])

    ~transport:(pio_host_bus ~beat:(cycles 8) ~dreq_latency:(cycles 2))

    ~host:(embassy
      [ on_send (fun frame -> frame |> pad_to (bytes 60) |> prepend preamble_sfd)
      ; on_irq Collision (retry ~backoff:Truncated_binary_exponential
                                ~slot:(bit_times 512) ~max_attempts:16)
      ; on_receive (fun frame -> frame |> check Crc_status |> filter ~dst:Own_mac_or_broadcast) ])
```

**This sketch does not compile against the current RTL, on purpose.** `hw_pulse ~period:(ms 16)` on Timer 1 needs prescaler /16, and `timer0_reload (clocks 4)` needs /1, on the one shared `CSR_PRESCALER_DIV`. The shared-field check (§7.1.4) must either schedule a prescaler switch (/16 while idle, /1 during a frame, with Timer 0 reloads rescaled and the pulse-interval jitter reported) or reject the spec with both requirements named. Silently picking one would repeat the bug in §3.

Notes:
- `activity` stands for edge or transition detection over a window. It needs RTL support that does not exist yet: a latched edge flag or a transition watchdog. Until then the compiler reports it as unsupported rather than falling back to sampling a level.
- `hw_pulse` lowers to the SBB-05 glitch generator, which is how `eth_10baset.pasm` already makes link pulses. The simulation build overrides the period and records the override.
- `tp_idl ~max` is left out until it has a source. The 550 ns figure used in `tb_eth_10baset` has no citation in the repo; the bench treats it as a warning only.
- `retry` on the host follows IEEE 802.3 truncated binary exponential backoff: after collision n, wait r slot times with r uniform in [0, 2^min(n,10) - 1]; give up after 16 attempts.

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
    ~host:(embassy [ on_irq Nack (retry ~max_attempts:3) ])
```

## 7. Compiler checks

### 7.1 Wire (all tiers)
1. **Units:** every timing value carries a unit (clocks, ns, bit-times) and is converted with the declared clock; mixing units without conversion is a type error.
2. **Abort pairing:** a construct that clears a CSR must state its restore in the same block.
3. **Strobe polling:** a 1-clock strobe cannot be polled from a loop; use a hardware output (the glitch generator) or a latched flag. Note: SBB-05's `glitch_trig` flag is sticky, but `clear_glitch_trig` is tied to `1'b0` in `rtl/proto_core.sv:421`, so it latches once and cannot be re-armed. It is not usable as a repeating latch on the current RTL.
4. **Resource and shared-field ownership:** each timer, channel and state machine belongs to one declared purpose, **and every CSR field shared between resources is modelled as its own resource**. Example: `CSR_PRESCALER_DIV[2:0]` (`rtl/sbb05_time/sbb05_time.sv`) drives both Timer 0 and Timer 1. If two users need different values, the lowering must schedule switches between them at state boundaries (rescaling dependent reloads and reporting the timing error), or reject the spec.
5. **Initialise on entry:** any state carried in hardware between transactions (CRC accumulator, shifter control, channel source, timer reloads) must be set at the entry of each transaction, not only at reset. A transaction can abort part way, and the next one would start from stale state. Example: SMBus PEC after a NACK.
6. **Bounded waits:** every wait has an exit condition or a timeout. This protects against hangs only.

### 7.2 Tier legality and budgets
| Tier | Checked |
|---|---|
| ASIC | delay slots, loop and immediate ranges, 256-word SRAM, 4 I/O channels, shared CSR fields (§7.1.4) |
| PIO (transport, M5) | instructions per block, state machines per block, clock divider (16.8 fixed point) error at the beat rate, side-set and delay bits, FIFO depth |
| PIO (lanes, after M7) | as above, plus shared budget with the transport; CRC, line coding or stuffing on a PIO lane is rejected |
| Embassy | handlers use only `HostBus` operations; no busy-wait in async code |

### 7.3 Host contracts (from the TLA+ findings in [formal/tla](../../formal/tla/README.md))
| Contract | Origin | Enforcement |
|---|---|---|
| Read `CSR_IRQ_STATUS` before writing W1C bits | F1 | generated handlers call only `HostBus::take_irq_status()` |
| Pace TX FIFO writes on `HOST_DREQ` | F3 | generated TX path uses DREQ-paced `write_tx_fifo` and enables TX flow control at init |
| Host-bus beat timing Th + Tl ≥ 7 + D | F2 | the PIO transport generator rejects beat settings that break the rule for the declared DREQ latency D |
| FIFO service deadline | 10BASE-T plan §5 | compiler computes the word period at the line rate against the host-bus transfer time for one word (8 beats) and the FIFO depth; it reports the margin and fails below a configurable minimum (10BASE-T today: one word per 3.2 µs, margin under 2×) |

## 8. Golden model and checker

### 8.1 Wire events
Interpreting the spec gives an ordered event trace with bounds:

```
link_pulse   width = 100 ns
defer        while activity(rd)
tx_start     latency <= bound
tp_idl       width >= 250 ns            (upper bound only once cited)
ifg          >= 9.6 us
collision -> abort -> restore(Tx_shifter_ctrl = 0x41)
jam          pulses = 16 (32 bits)
tx_attempts  = 1 per collision event at the wire
crc_init     at every transaction entry (SMBus)
```

The RTL bench prints a machine-readable event log, or a VCD is post-processed (chosen in M3). A `ppx_expect` test runs the bench, maps the log to events and prints the comparison; the expected output is checked in.

### 8.2 Host events
The generated Embassy code runs against `MockHostBus` (existing in `firmware/host-bus`) with injected IRQs and RX words. The checker compares the host event log with the spec:

```
on collision n:    backoff r in [0, 2^min(n,10) - 1] slots, slot = 51.2 us
after 16 attempts: frame dropped, error reported
send:              frame padded to 60 bytes, preamble + SFD prepended
receive:           frames with bad CRC status or foreign destination dropped
irq handling:      every W1C write preceded by a status read
```

Backoff is random, so it is checked over many runs: values in range, the range doubling per collision up to n = 10, and the attempt limit.

### 8.3 ASIC-vs-PIO cross-check (after M7)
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
| 16 ms link pulse with Timer 0 at /1 | shared-field ownership (compile time) |
| remove SMBus CRC reset on entry | initialise on entry (compile time); bench: transaction after a NACK fails PEC |
| poll `timer1_zero` from a loop | strobe polling (compile time) |
| backoff range not doubled / no attempt limit | host backoff check |
| W1C write without status read | host contract check (F1) |
| TX write without DREQ pacing | host contract check (F3) |
| beat timing Th + Tl < 7 + D | host contract check (F2) |

## 10. Costs and risks

| Risk | Mitigation |
|---|---|
| OCaml lowering diverges from SBB-09's frozen architecture | recorded as a temporary phase; M7 decides; the OCaml lowering stays as a reference if `proto-c` is built |
| Building `proto-c` later duplicates work | the OCaml lowering is the test oracle for `proto-c` (§4.2), so the work is reused |
| Two toolchains (opam and cargo) | pin versions in CI; coupling in M1-M6 is `.pasm` text, CSR JSON and generated Rust source, all already-defined formats |
| ISA facts drift between `proto_pkg.sv`, `proto-asm` and the OCaml lowering | one ISA description shared by all three (open question 2) |
| `activity` needs RTL that does not exist | reported as unsupported; RTL change tracked in [10BASE-T.md](10BASE-T.md) |
| Shared prescaler limits the 10BASE-T spec | the compiler schedules switches or rejects; a per-timer prescaler is an RTL option for a future revision |
| Amendments to frozen docs | drafted in [OCAML-DSL-AMENDMENTS.md](OCAML-DSL-AMENDMENTS.md); on hold until at least M2, and the `proto-c`/dialect parts until M7 |
| Not worth it for about 10 protocols | go/no-go at M7 |

**Alternative considered:** a Rust-embedded DSL with no OCaml. One toolchain, and SBB-09 needs no front-end amendment. The case for OCaml: stronger types for units and states, `ppx_expect`, and fit with the Hardcaml ecosystem the brief points to. `REQ-FR-COMP-06` asks for Rust affine typestates; OCaml has none, so the plan uses phantom types plus a checker pass (OxCaml uniqueness is an unverified option).

## 11. Milestones

| Step | Content | Exit criterion |
|---|---|---|
| M0 | Build order decided (this revision); confirm opam is acceptable | decision recorded here |
| M1 | OCaml spec API, units, checks §7.1 (all six), `.pasm` + CSR JSON emitter for a minimal spec | a minimal spec assembles with `proto-asm`; each §7.1 check has a failing example |
| M2 | 10BASE-T wire part lowered to `.pasm`, including prescaler handling for link pulses | `tb_eth_10baset` passes with generated microcode (same behaviour required, same bytes optional) |
| M3 | Wire golden model, bench event log, expect-test checker | the wire mutations in §9 are caught |
| M4 | Embassy tier: 10BASE-T host block over `HostBus`; host checks against `MockHostBus` | the host mutations in §9 are caught; the crate builds for `thumbv6m` |
| M5 | PIO host-bus transport (`ParallelHostBus`) with the F2 check | the program loads under `embassy-rp`; FPGA + Pico bench transfers CSR, SRAM and FIFO words |
| M6 | Second protocol: SMBus PEC write (exercises initialise-on-entry and NACK abort), or UART | `tb_smbus` passes with generated microcode; the CRC-reset mutation is caught |
| M7 | Go/no-go | weigh effort against bug classes prevented. Decide: (a) adopt `ProtocolDialect` + `proto-c`, (b) keep OCaml lowering, or (c) drop. Apply or discard the frozen-doc amendments |

After M7, if (a):

| Step | Content | Exit criterion |
|---|---|---|
| P1 | `ProtocolDialect` schema, `proto-c` reader, timing solver, TimedCFG, VLIW bundler | for 10BASE-T and SMBus, `proto-c` output gives the same bench trace as the OCaml reference lowering |
| P2 | PIO protocol lanes and a PIO simulator (or Pico bench) | a UART spec passes its bounds on both ASIC and PIO; instruction counts reported for ADD §7 |
| P3 | ASIC-vs-PIO cross-check (§8.3) | both traces satisfy the same bounds |
| P4 (optional) | Hardcaml model of the SBB-03 sequencer against the same golden trace | Hardcaml simulation and RTL agree on the 10BASE-T trace |

## 12. Open questions

1. Is opam acceptable in the toolchain and CI?
2. Where do ISA facts live, so that `proto_pkg.sv`, `proto-asm` and the OCaml lowering cannot drift?
3. Bench event log or VCD post-processing as checker input?
4. Does the first version cover RX wire flows (sync word, CRC residue, frame end), or only TX and timing?
5. Which RTL feature backs `activity`: a latched edge flag or a transition watchdog?
6. Prescaler switching for 10BASE-T link pulses (accept interval jitter) or a per-timer prescaler in the next RTL revision?
7. What is the cited TP_IDL upper bound in IEEE 802.3 Clause 14?
8. Should the phase-aliasing explanation for the missed link pulses be confirmed with a directed test before M1 relies on it as a motivating example?
9. RP2040 only, or RP2350 as well (third PIO block, more instruction space)?
10. Is P4 wanted? I have not confirmed whether Hardcaml can simulate our existing Verilog directly; if not, P4 means re-modelling the sequencer.
