# Guide for AI agents

ProtoSeq is a programmable protocol chip and an entry in the Jane Street Protocol Emulator ASIC Competition. A 64-bit sequencer runs programs of up to 256 instructions and drives eight pins through shared hardware blocks. The [README](README.md) explains the project. This file helps an agent check its claims, try the design and make changes safely.

## Current results

[`docs/project/EVIDENCE_MANIFEST.json`](docs/project/EVIDENCE_MANIFEST.json) is the machine-readable index. If a number elsewhere disagrees with it, trust the manifest. Reviews, plans, the roadmap and dated log entries record earlier states of the project.

| Claim | Result | Check it |
|---|---|---|
| The RTL has not changed since the freeze on October 25, 2026 | Empty diff | `git diff 18493a2 -- rtl/` |
| Protocol profiles | 62, of which 51 were added after the freeze | [Protocol list](docs/PROTOCOLS.md) |
| Profiles that complete a transaction with a responding device or model | 28 of 62 | [Depth table](docs/project/PROTOCOL_DEPTH.md) |
| Protocols chosen before their programs were written | 20 of 20 from a published list, 8 of 8 from a random draw | [Census](docs/project/POST_FREEZE_CENSUS.md), [draw](docs/project/HELD_OUT_ROUND.md) |
| Self-checking RTL benches | 85 pass | `./sim/run_regress.sh` |
| Pin-level tests | 61 pass on the RTL and on the routed netlist | [Test file](tinytapeout/test/test.py) |
| Compiler checks | 537 pass, covering 65 specifications | `(cd compiler/proto-dsl && dune test)` |
| Program images with certified control flow and timing | 62 of 62 | [Certificates](docs/reviews/TIMING_CERTIFICATES.md), [Lean proofs](formal/lean/README.md) |
| Routed netlist matches the RTL | Proved separately in ABC and Lean | [Formal guide](formal/README.md) |
| Injected faults | 172 of 173 caught, and the last is proved equivalent | [Mutation report](docs/reviews/MUTATION_REPORT.md) |
| Independent sigrok decodes | 39 of 39 pass | `python3 scripts/verify_sigrok.py` |
| FPGA oscilloscope captures | 44 of 44 pass, plus 14 graded by strength | [Scope record](docs/hardware/SCOPE-VERIFICATION.md) |
| Layout | 4x4 tiles, 60 MHz, +0.268 ns slow-corner setup slack | [Submission guide](tinytapeout/README.md) |
| Hosted Tiny Tapeout ttihp27a precheck | 10 of 10 checks pass on the submitted GDS | [Run](https://github.com/jfabienke/jane-street-challenge/actions/runs/51346993175) |

## Known limits

- The chip has not been fabricated. Hardware results come from an FPGA.
- Protocol depth varies. 34 of the 62 profiles check a frame or part of one, not a full transaction.
- Live USB used extra FPGA logic to make the second data signal. The chip would need an external inverter and switch.
- Ethernet has not been connected to a physical network device.
- The parallel link to a Pico has only been simulated, and the Wing board has not been tested on the bench.
- The blind trial's six programs needed syntax translation, and four needed changes to setup or timing. [Details](docs/project/BLIND_ISA_TRIAL.md)

## Quick checks

Run these from the root of a full clone. The freeze check needs the Git history.

```sh
git diff 18493a2 -- rtl/          # prints nothing
make check-generated              # Python 3.11+, no simulator or network needed
./sim/run_regress.sh              # Icarus Verilog or Verilator
```

To edit a program, build it and load it through the chip's host pins in simulation, follow [Change a program](docs/BUILD.md#change-a-program). It needs Cargo, `uv` and Icarus Verilog.

[`docs/BUILD.md`](docs/BUILD.md) has every other command and its requirements. `./scripts/preflight.sh --fast` runs the quicker checks, and `--full` runs the complete local release check.

## Where things are

| Path | Contents |
|---|---|
| [`rtl/`](rtl/) | Frozen SystemVerilog. Start with `proto_core.sv`, then `sbb03_seq/` |
| [`spec/isa_csr.toml`](spec/isa_csr.toml) | Source of truth for instructions and registers |
| [`compiler/proto-asm/`](compiler/proto-asm/README.md) | Assembler, disassembler and [example programs](compiler/proto-asm/examples/) |
| [`compiler/proto-dsl/`](compiler/proto-dsl/README.md) | OCaml compiler and timing checker |
| [`compiler/hardcaml-sbb03/`](compiler/hardcaml-sbb03/README.md) | Second description of the sequencer, proved equivalent to the RTL |
| [`firmware/host-bus/`](firmware/host-bus/README.md) | Rust host driver, codecs and the offline HTTPS test |
| [`firmware/pico-bridge/`](firmware/pico-bridge/README.md) | Pico 2 firmware |
| [`tools/pemctl/`](tools/pemctl/README.md) | Capture inspector. Use `pemctl --agent-json` for structured output |
| [`sim/`](sim/README.md) | RTL benches, longer protocol sessions and scope tools |
| [`formal/`](formal/README.md) | TLA+, Yosys, ABC and Lean proofs |
| [`fpga/`](fpga/README.md) | Tang Nano 20K build and live demos |
| [`tinytapeout/`](tinytapeout/README.md) | Layout, submission files, signoff results and pin-level tests |
| [`hardware/tt-proto-wing/`](hardware/tt-proto-wing/README.md) | Companion board |
| [`docs/`](docs/README.md) | Architecture, evidence, hardware records and reviews |

## Rules for changes

- **Leave `rtl/` alone.** It is frozen, and `tinytapeout/src/` holds synchronized copies. Check them with `make -C tinytapeout check-sync`.
- **Leave measured and signed-off results alone.** That covers scope captures, `tinytapeout/tt_submission/` and `tinytapeout/signoff/`.
- **Do not weaken a specification or test to make a check pass.** An intentional change to `spec/isa_csr.toml` or a timing requirement needs a written decision and updated bindings.
- **Keep pin-level tests black-box.** `tinytapeout/test/test.py` may use only the top-level pins and host-bus commands, so the same tests run on the RTL and the routed netlist.
- **Back every protocol claim.** It needs a committed program and a self-checking test against an independent model, golden vector or live capture.
- **Keep verification history.** Add a new dated entry that supersedes an old result. Do not erase the old one.
- **Name the flow behind each hardware number,** such as Yosys synthesis, LibreLane after routing, or FPGA place-and-route.
- **Regenerate, don't hand-edit.** After changing a program or specification, run `make regenerate` and review the diff.

Match the style around your change. Use `cargo fmt` for Rust, and the existing `sbbNN_*` and `tb_*.sv` names for SystemVerilog. Add a focused test beside the existing ones, and run the checks for the parts you touched. Use scoped commit subjects such as `test(host-bus): add ...`, and say what you verified.
