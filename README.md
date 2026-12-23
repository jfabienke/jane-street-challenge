# ProtoSeq

**A small chip that learns new hardware protocols by loading a new program.**

ProtoSeq is our open-source entry in the [Jane Street Protocol Emulator ASIC Competition](https://blog.janestreet.com/protocol-emulator-asic-competition/). A 64-bit sequencer runs a program of up to 256 instructions and coordinates a set of shared hardware blocks, which we call *engine-lets*, to drive eight programmable pins.

<table>
<tr>
<td width="50%">
<a href="https://jfabienke.github.io/jane-street-challenge/3d/"><img src="docs/architecture/die-3d.png" alt="3D render of the routed ProtoSeq chip, showing its metal layers and SRAM."></a>
</td>
<td>

**The chip**

- **Process:** IHP SG13CMOS5L, 130 nm, through Tiny Tapeout
- **Size:** 4×4 tiles (0.607 mm²), half of the 8×4 allowance
- **Contents:** 17,984 standard cells and one 256×64 SRAM
- **Clock:** 60 MHz, with +0.268 ns of slow-corner setup slack
- **Signoff:** zero DRC, LVS or antenna errors, and all 10 checks passed in [Tiny Tapeout's hosted precheck](https://github.com/jfabienke/jane-street-challenge/actions/runs/51346993175)

[Orbit it in 3D](https://jfabienke.github.io/jane-street-challenge/3d/) · [Signoff files](tinytapeout/README.md) · [Layout details](docs/IMPLEMENTATION.md)

</td>
</tr>
</table>

We froze the hardware on October 25, 2026. Of the **62 protocol profiles** it now runs, **51 were written after that date**, as microcode alone.

Running on an FPGA, it has worked with a Mac, a USB hub and keyboard, and a live microcontroller. The routed netlist we are submitting for fabrication has also passed all 44 of its oscilloscope checks on that FPGA.

[![Illustrated replay of ProtoSeq driving a USB hub and keyboard. Play the 30-second video.](docs/architecture/usb-host.png)](https://jfabienke.github.io/jane-street-challenge/usb-host.mp4)

*On an FPGA, ProtoSeq enumerated a real USB hub at 12 Mbit/s. The host then loaded a second program, which switched to 1.5 Mbit/s, found the keyboard behind the hub and chased its lock LEDs. The FPGA bitstream never changed. [Watch the replay (30 s)](https://jfabienke.github.io/jane-street-challenge/usb-host.mp4) · [Bench record](docs/hardware/CUT-CABLE-TESTING.md#610-live-zero-ic-full-speed-usb-20-hub-05e30610--pid_pre-low-speed-keyboard-04d90006-host)*

[Browse the scope traces](https://jfabienke.github.io/jane-street-challenge/) · [Watch HTTPS over 10BASE-T (59 s)](https://protoseq.arqitekta.com/watch/ethernet) · [Read the architecture](docs/architecture/ADD.md)

## What makes it different

**Several actions on one clock edge.** Each 64-bit instruction can control several hardware blocks at once. This one, used by both SPI and SWD, loads the shifter, pops the FIFO and starts a timer:

```text
shift_load, tx_pop, timer0 start periodic
```

[![Animated replay of the SPI flash program. One instruction loads the shifter, pops the FIFO and starts a timer on the same clock edge, and the command bits appear on the data pin.](docs/architecture/vliw-execution.svg)](docs/architecture/vliw-execution.svg)

*Replayed from simulation. [Step-by-step explanation](docs/PROTOCOLS.md#watch-the-vliw-sequencer-execute-a-flash-read)*

**Shared hardware for the hard parts.** Line coding, bit stuffing, CRC and clock recovery run in engine-lets that any program can configure. Each protocol combines the ones it needs:

| Protocol | Line coding | Bit stuffing | CRC or parity | Clock recovery |
|---|---|---|---|---|
| **USB full speed** | NRZI | After six 1s | CRC-16 | Yes |
| **CAN 2.0** | – | After five equal bits | CRC-15 | Yes |
| **10BASE-T Ethernet** | Manchester | – | CRC-32 | Yes |
| **HDLC** | – | After five 1s | CRC-16 | Yes |
| **Arm SWD** | – | – | Parity | – |

**Reactions faster than a bit.** On the FPGA, a 16-bit pattern match fired a 20 ns pulse on both target symbols in the capture. Each pulse began about 40 ns *before* the symbol's last bit had ended. [Measurement](docs/PROTOCOLS.md#triggering-on-a-symbol)

**Built-in glitching.** For fault-injection work, a pulse generator can fire a glitch as short as one clock, triggered by a pin edge, a timer or a pattern match. On the FPGA, a one-clock glitch measured 20.2 ns. The same generator produces Ethernet's link pulses. [Measurement](docs/hardware/SCOPE-VERIFICATION.md#316-20-ns-single-cycle-fault-injection-glitcher-sbb05_glitch_gensv)

**Pulses shorter than a bit.** The line coder can send a bit as a pulse of programmable width instead of a steady level. That covers IrDA SIR infrared, where a zero is a pulse lasting 3/16 of a bit. At 115.2 kbit/s on the FPGA, the oscilloscope decoded every byte correctly. [Measurement](docs/hardware/SCOPE-VERIFICATION.md#37-irda-sir-115200-316-bit-active-low-pulse)

[![Three measured pulses. A trigger starts about 40 ns before the last bit of its pattern ends, a one-clock glitch lasts 20.2 ns, and an IrDA zero is a pulse lasting 3/16 of a bit.](docs/architecture/sub-bit-timing.svg)](docs/architecture/sub-bit-timing.svg)

**Timestamps to the clock.** A 32-bit counter can record when a pin edge or pattern match happens. We have tested this in simulation. [Timing block](docs/architecture/SBB-05.md)

**Either side of the bus.** ProtoSeq has worked as both a USB host and a USB device with real equipment. It also has controller and target programs for SPI and I²C, with the targets tested in simulation.

**One specification for the whole stack.** A typed OCaml description of a protocol generates the chip's microcode, the microcontroller's bus settings and the Rust host code. The compiler rejects a specification that puts an action somewhere too slow for its deadline. The generated Rust types catch misuse too: code that tries to send on CAN while the node is bus-off does not compile. [Compiler](compiler/proto-dsl/README.md) · [Assembler](compiler/proto-asm/README.md) · [Instruction set](spec/isa_csr.toml)

[![One OCaml specification for SPI flash compiles to Rust host code, PIO bus settings and chip microcode, each shown with the checks that cover it.](docs/architecture/protocol-toolchain.svg)](docs/architecture/protocol-toolchain.svg)

**A new protocol without a reset.** In this simulation, pad 0 sends a UART character. The host pauses the sequencer and loads 13 instructions, and the same pad starts reading an SPI flash.

[![One simulated chip sends a UART character on pad 0, reloads its program, then uses pad 0 to read an SPI flash ID.](docs/architecture/protocol-switch.svg)](docs/architecture/protocol-switch.svg)

### Compared with the RP2040's PIO

The competition brief points to the Raspberry Pi's programmable I/O (PIO) as an inspiration. ProtoSeq makes a different trade: fewer programs at once, with more help for each one.

| | One RP2040 PIO block | ProtoSeq |
|---|---|---|
| **Program space** | 32 instructions, shared by four state machines | 256 instructions for one sequencer |
| **CRC, bit stuffing and line coding** | Done in PIO instructions or on the CPU | Dedicated hardware blocks |
| **Running at once** | Up to four state machines | One protocol program |

Our compiler can also target PIO directly, and does so for 14 of its 65 specifications, mostly simpler links such as UART, SPI and WS2812B. The others use the ASIC. That is the reach of our compiler, not a limit of PIO, which can handle more with help from the CPU. [Backend for each protocol](firmware/pico-bridge/PROTOCOLS.md)

## Can it run protocols it wasn't designed for?

That is the question we most wanted to answer, so we tested it in three ways that make cherry-picking difficult. All three ran on the frozen RTL.

| Test | How it worked | Result |
|---|---|---|
| [**Pre-registered list**](docs/project/POST_FREEZE_CENSUS.md) | We committed a list of 20 target protocols before any of their programs. | 20 of 20 |
| [**Sealed draw**](docs/project/HELD_OUT_ROUND.md) | We committed a pool of 24, and a future public randomness beacon picked eight. | 8 of 8 |
| [**Blind trial**](docs/project/BLIND_ISA_TRIAL.md) | An isolated AI agent wrote six programs from three public documents, without seeing the RTL or any examples. | 6 of 6, after we translated its pseudo-assembly and corrected setup or timing in four |

The pool also named two protocols we predicted would *not* fit, because they need more than eight pins. Neither was drawn.

Check the freeze yourself. This prints nothing:

```sh
git diff 18493a2 -- rtl/
```

## Validation: does it work with real devices?

Simulation can only test a design against our own understanding of a protocol. So we connected the frozen design, running on a Tang Nano 20K FPGA, to equipment we didn't build.

| Connected to | What happened |
|---|---|
| **A Mac**, over USB | macOS recognized ProtoSeq in seven device configurations. As a mouse it drew a circle, as a keyboard it typed "ProtoSeq", and a 512-byte bulk transfer arrived intact. [Record](docs/hardware/CUT-CABLE-TESTING.md) |
| **A USB hub and keyboard** | ProtoSeq acted as the host. It enumerated both, lit the lock LEDs and read key reports, with no external USB chip. [Record](docs/hardware/CUT-CABLE-TESTING.md#610-live-zero-ic-full-speed-usb-20-hub-05e30610--pid_pre-low-speed-keyboard-04d90006-host) |
| **An RP2350 microcontroller**, over Arm SWD | It read the debug port's ID correctly 1,000 times out of 1,000 at 8.36 MHz. In a separate test at 1 MHz it changed a word in memory, and firmware running on the RP2350 confirmed the new value. [Record](docs/hardware/SWD-RP2350-BRINGUP.md) |
| **An oscilloscope** | We loaded the chip's routed netlist onto the FPGA, using the FPGA's own memory for the SRAM. All 44 captures passed automated checks against the expected signals. [Record](docs/hardware/SCOPE-VERIFICATION.md#7-hardened-4x4--60-mhz-post-pr-asic-gate-level-netlist-live-hardware-verification-2026-12-02-append-only) |

<p align="center">
  <img src="docs/hardware/usb-cut-cable-bench-angle.jpg" height="290" alt="A Tang Nano 20K FPGA board wired to a cut USB cable through a few resistors on a prototype board.">
  <img src="docs/hardware/scope_captures/hft_tick_trigger.png" height="290" alt="Oscilloscope capture of a serial stream, with one narrow pulse on each of the two target symbols.">
</p>

*Left: the USB device setup, with an FPGA board, a few resistors and a cut USB cable. Right: a measured serial stream (yellow) and the 20 ns pulses ProtoSeq fired on the two matching symbols (blue).*

**What the FPGA adds for USB.** USB sends data as two opposite signals. While a packet was being sent, extra logic in the FPGA, outside the frozen design, produced the second one. The chip has no inverted output of its own, so it would need a small external inverter and switch.

**The bench found bugs that simulation had missed:**

- **SWD writes.** The RP2350 acknowledged a write but ignored its data. Our microcode started driving the wire one clock too early, and our simulated target had the same mistake. [Diagnosis](docs/hardware/SWD-RP2350-BRINGUP.md#71-real-silicon-hardware-in-the-loop-finding-swd_rwpasm-write-turnaround)
- **Ethernet.** The scope showed that Manchester encoding was off. The simulation had used a test pattern that looks the same with or without it. [Diagnosis](docs/hardware/SCOPE-VERIFICATION.md#45-latent-line_mod_en-bug-caught-in-eth_10basetpasm)

We fixed both in microcode, without touching the hardware design, and corrected the tests.

A further 14 captures are [labeled by how much each one proves](docs/hardware/SCOPE-VERIFICATION.md#december-18-addendum--14-further-fpga-measurements), including five that are only partial. Ethernet has not yet been connected to a physical network device, and the parallel link to a Pico has only been tested in simulation. In simulation, a Rust client completes a TLS 1.3 HTTPS request with its frames passing through the ProtoSeq RTL. [How that test works](docs/PROTOCOLS.md#an-https-request-over-emulated-10base-t)

## What it speaks

| Area | Examples |
|---|---|
| Board buses | UART, SPI modes 0–3, I²C, I3C, SMBus, 1-Wire, MDIO |
| Networks and packets | 10BASE-T Ethernet, USB low and full speed, USB Power Delivery, CAN 2.0, CAN FD framing, HDLC |
| Debug ports | Arm SWD, JTAG, STM8 SWIM, AVR PDI |
| Automotive, industrial and aerospace | LIN, SENT, Modbus RTU, IO-Link, BiSS-C, MIL-STD-1553B |
| Audio, lighting and consumer | I²S, S/PDIF, MIDI, DMX512, DALI, WS2812B, HDMI-CEC, IrDA, infrared remotes |

Depth varies. In 28 of the 62 profiles, ProtoSeq completes at least one transaction with a responding device or model. The rest check a frame or part of one. The [depth table](docs/project/PROTOCOL_DEPTH.md) grades each profile, and the [protocol list](docs/PROTOCOLS.md) links the evidence.

## How it works

The design rests on one rule: **put each decision in the slowest place that can still meet its deadline.** Only the work that must happen within a bit is built into hardware, and those blocks are shared between protocols.

| Deadline | Where it runs | What it does |
|---|---|---|
| Within a bit | Engine-lets | Shifting, line coding, bit stuffing, CRC, clock recovery, timers |
| Within a frame | Sequencer microcode | Fields, acknowledgements, turnarounds, branches |
| Between frames | Rust on an RP2040 or RP2350 | Retries, error recovery, USB enumeration, TCP and TLS |

[![The host loads microcode into SRAM. The sequencer controls the engine-lets, and frames pass through the FIFOs, shifter, line coder and crossbar to eight pins.](docs/architecture/asic-datapath.svg)](docs/architecture/asic-datapath.svg)

We applied the rule to our own design. An early version had a fixed-function CAN controller. We removed it before the freeze and rebuilt CAN from microcode and shared blocks. It fits, using 254 of the 256 instructions.

## Verification: is the design correct?

Validation shows that it works with real devices. Verification checks the design itself, at each step from source to layout, using independent tools where we could.

| Question | Evidence |
|---|---|
| Does the design behave correctly? | 85 self-checking RTL benches, including constrained-random tests that reach all 36 coverage bins |
| Does a second description agree? | We described the sequencer again in [Hardcaml](compiler/hardcaml-sbb03/README.md) and proved it equivalent to the RTL for every input sequence after reset |
| Is the shipped microcode safe to run? | Lean checks control flow and timing directly in all 62 program images |
| Did place-and-route change the logic? | Two separate proofs, in ABC and Lean, match the routed netlist to the RTL. The same 61 pin-level tests pass on both |
| Would the tests notice a bug? | We injected 173 faults. The tests caught 172, and we proved the last one changes nothing |
| Do outside tools agree? | The open-source sigrok decoders pass all 39 checks, 21 of them on measured FPGA traces |
| Is the host interface sound? | TLA+ models of the bus and Kani proofs of the Rust driver |

These checks found real bugs:

- **USB.** Simulation with post-route delays showed a hub's valid reply being misread as `0x40` instead of `0x4B`, because the receiver started listening too late. A shorter microcode path armed it two clocks earlier. The hardware did not change. [Case study and replay](docs/VERIFICATION.md#full-speed-usb-verification-and-validation-case-study)
- **Compiler.** Lean exposed a branch encoding that our timing checker accepted but the hardware would not follow. The checker now rejects it. [What Lean checks](docs/VERIFICATION.md#what-lean-checks)
- **Host bus.** TLA+ found lost-interrupt and FIFO pacing hazards before the freeze. [Models](formal/tla/README.md)

The [verification guide](docs/VERIFICATION.md) covers every layer and its limits.

## From source to layout

The chip is built with open-source tools: LibreLane and IHP's open process design kit.

[![Frame from a video of the routed chip. One instruction starts a timer, loads the transmit shifter and pops the FIFO, with the wires carrying each signal highlighted.](docs/architecture/silicon-replay.jpg)](https://jfabienke.github.io/jane-street-challenge/silicon.mp4)

*An SPI flash command moves through the routed chip, from one instruction to the output pin. The highlighted wires come from the submitted layout, and their signals from simulation with post-route delays. The package around the chip is illustrative. [Watch the video (28 s)](https://jfabienke.github.io/jane-street-challenge/silicon.mp4) · [How it was made](sim/flythrough/README.md#spi-flash)*

- **Rebuilt on GitHub.** A [workflow](.github/workflows/gds.yaml) with pinned tool versions builds the layout again from source. The [December 16 run](https://github.com/jfabienke/jane-street-challenge/actions/runs/49751713157) took about an hour. Apart from embedded dates, its [layout and netlist are identical](tinytapeout/README.md#rebuild-comparison) to the ones we are submitting, and it passed all nine Tiny Tapeout prechecks.
- **Fitting the SRAM.** The standard flow cuts the power stripes short around this memory, and has no antenna data for its inputs. A small [LibreLane plugin](tinytapeout/librelane_plugin_proto_emu.py) runs the stripes over the memory and adds a protective diode to each input. Most of the plugin comes from [kdp1965's PRISM entry](https://github.com/kdp1965/ihp-um-janestreet-prism).

[Build it yourself](tinytapeout/README.md#running-it) · [Layout details](docs/IMPLEMENTATION.md)

## The Wing board

[![3D render of the ProtoSeq Wing, showing its Ethernet jack, USB port, CAN and DMX screw terminal, and mode switches.](hardware/tt-proto-wing/TT-Proto-Wing.png)](hardware/tt-proto-wing/README.md)

The ProtoSeq Wing gives the chip's eight pins real connectors. It plugs into the Tiny Tapeout demo board and adds Ethernet, USB, CAN and DMX. It also carries an SPI flash, an EEPROM, a temperature sensor and a 1-Wire ID chip, so you can try several protocols with nothing else attached. Load a program, then set the switches to match.

*This is a render of the V3 design. The board has not been tested on the bench yet.*

[Board guide](hardware/tt-proto-wing/README.md) · [Schematic](hardware/tt-proto-wing/TT-Proto-Wing.pdf) · [Fabrication files](hardware/tt-proto-wing/TT-Proto-Wing-V3.zip)

## Try it

With Icarus Verilog installed, run the RTL suite:

```sh
./sim/run_regress.sh
```

With Cargo, run the HTTPS test offline. By default it uses a fast software model of the Ethernet link:

```sh
cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset
```

To change a protocol yourself, [edit a 40-line program](docs/BUILD.md#change-a-program), load it into the simulated chip and see the output pin change.

To send the same HTTPS request through the RTL, run `bash sim/sessions/run.sh`, which needs Verilator. `./scripts/preflight.sh --full` runs the complete release check. [All commands and requirements](docs/BUILD.md)

## Find your way around

| If you want to see | Start here |
|---|---|
| The hardware | [`rtl/proto_core.sv`](rtl/proto_core.sv), then the [sequencer](rtl/sbb03_seq/sbb03_seq.sv) |
| A complete protocol program | [`spi_flash.pasm`](compiler/proto-asm/examples/spi_flash.pasm), 13 instructions |
| Protocol specifications | [`specs.ml`](compiler/proto-dsl/lib/specs.ml) |
| Host firmware | [`firmware/host-bus/`](firmware/host-bus/README.md) and the [Pico bridge](firmware/pico-bridge/README.md) |
| Proofs | [`formal/`](formal/README.md) |
| A guide for AI agents | [`AGENTS.md`](AGENTS.md) |
| Every result, machine-readable | [`EVIDENCE_MANIFEST.json`](docs/project/EVIDENCE_MANIFEST.json) |
| Where the design could go next | [Scaling up](docs/architecture/SCALING_UP.md) |

The [code reading tour](docs/IMPLEMENTATION.md#code-reading-tour) goes deeper.

## How we used AI

AI coding agents were used heavily for RTL iteration, microcode, the compiler, tests, tooling and documentation. Gemini models in Antigravity were the predominant AI, with Claude and GPT models mainly as reviewers. The reviewers also audited the work for overclaims and measurement errors.

John Fabienke was the orchestrator and overseer of the project. That meant directing the AI agents, setting the architecture, deciding to remove the fixed CAN controller, designing the Wing board and running the FPGA and oscilloscope bench. The [time log](docs/project/TIMELOG.md) records the work, and the [reviews](docs/reviews/) record what the audits found.

[MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
