# Formal Verification Suite (`formal/`)

Layered formal methods covering asynchronous host-bus protocols, datapath bit-stuffing/FIFO invariants, unbounded RTL-to-post-P&R gate-level equivalence, and mutation equivalence.

## Verification Layers

| Layer | Location | Tooling | Verified Result |
|---|---|---|---|
| **Host-Bus, IRQ & FIFO TLA+ Models** | [`formal/tla/`](tla/README.md) | TLA+ / TLC + RTL trace replay | `SBB07Irq`, `SBB07TxStream`, `SBB07RxStream` (`68/68` RTL trace replay pass); uncovered hazards `F1`–`F6` prior to Gate `G1` freeze |
| **Line-Coder & FIFO Bounded Proofs** | [`formal/sbb02/`](sbb02/), [`formal/sbb06/`](sbb06/) | Yosys `sat` BMC | Proves `sbb02` stuffer/destuffer, round-trip, and SYNC hunter (`fv_sbb02_*`) + `sbb06` Gray/FIFO pointer safety |
| **I/O Crossbar Open-Drain & Arb-Loss Proofs** | [`formal/sbb04/`](sbb04/) | Yosys `sat` (`-tempinduct` + BMC + cover) | **PROVED UNBOUNDED (k-induction)** across all 8 pads: open-drain pads never drive logic-1 (`!(uio_oe[p] && uio_out[p])`) & arbitration loss forces pad Hi-Z; 24-cycle BMC proves exact OD drive-low/release across all 6 data sources + **3/3 non-vacuous cover witnesses** (`drive_low`, `release_after_low`, `arb_loss_release`) |
| **Engine-let induction** | [`contracts.sv`](enginelets/contracts.sv) | Yosys `sat -tempinduct` | Reset at step 1. SBB-01 checks the USB CRC-16 recurrence and residue. SBB-03 checks fall-through, pause, illegal delay slots and trap redirection. SBB-05 checks fractional accumulator carry, hold and clear. Inputs are symbolic within each monitor's profile. |
| **RTL and 4×4 gate-level equivalence** | [`check_equiv.sh`](equiv/check_equiv.sh) | Yosys + ABC `dprove` | Unbounded sequential equivalence between the frozen core and the submitted LibreLane post-route netlist under the [miter](equiv/equiv_miter.sv) assumptions. |
| **Hardcaml sequencer equivalence** | [`hardcaml-sbb03/`](../compiler/hardcaml-sbb03/README.md) | Hardcaml v0.17.1, Yosys + ABC `dprove` | Unbounded sequential equivalence between the frozen `SBB-03` RTL and a separate Hardcaml description, on all 17 outputs after reset. A broken copy is rejected. |
| **Mutation Equivalence Proof (`A114`)** | [`formal/equiv/prove_a114_equiv.sh`](equiv/prove_a114_equiv.sh) | Yosys + ABC `dprove` | **PROVED (unbounded, `0.04 s`)** — proves sole surviving RTL mutant `A114` (`sbb02_rx_decode.sv:287`) is sequentially equivalent, bringing full non-equivalent mutation kill rate to **`162/162` (`100.0%`)** |
| **Rust Codec & Typestate CBMC Proofs** | [`firmware/host-bus/src/generated_host.rs`](../firmware/host-bus/src/generated_host.rs) | Kani `0.68.0` / CBMC | **5/5 harnesses (`307/307` CBMC checks)** including `K5` arbitrary 32-bit `RxStatus` round-trip proof |
| **Whole-Program Static CFG Timing Certifier** | [`compiler/proto-dsl/lib/timing_cert.ml`](../compiler/proto-dsl/lib/timing_cert.ml) | OCaml `Timing_cert` | **`62/62` committed `.hex` images CERTIFIED** (`0` late paced edges, `0` illegal delay slots, `0` OOB branches — [`TIMING_CERTIFICATES.md`](../docs/reviews/TIMING_CERTIFICATES.md)) |
| **Lean 4 binary certification and RTL** | [Kernel project](lean/README.md) | Lean 4.36.0, Python 3, Yosys | 63 audited theorems cover the ISA, fractional timing, codecs, sequencer, all 62 binaries, three Yosys-derived blocks and a digital two-flop synchronizer model. |
| **Lean 4 RTL to routed netlist** | [Routed project](lean-gl/README.md) | Lean 4.36.0, Yosys, IHP Liberty | 64 generated modules compare 1,580 flip-flops and 306 output bits. Induction extends the one-step result from related states with a one-hot RX state. The separate audit allows native `bv_decide` certificate checking. |

## Reproduce Commands

```sh
# Unbounded RTL <-> 4x4 post-P&R gate-level sequential equivalence
./formal/equiv/check_equiv.sh

# Unbounded equivalence proof of sole surviving RTL mutant A114
./formal/equiv/prove_a114_equiv.sh

# Hardcaml sequencer against the frozen RTL
./compiler/hardcaml-sbb03/check.sh

# CRC, sequencer and timer induction
./formal/enginelets/run_formal.sh

# Yosys SAT proofs for SBB-02, SBB-04 (unbounded OD + cover), and SBB-06
./formal/sbb02/run_formal.sh 24
./formal/sbb04/run_formal.sh 24
./formal/sbb06/run_formal.sh

# Lean 4 pure-kernel proofs (ISA bijection, SBB-02/05 universal bounds, 62/62 .hex binaries, axiom audit)
./formal/lean/run_formal.sh

# Routed equivalence. Set PDK_ROOT as described in lean-gl/README.md.
python3 formal/lean-gl/test_proof_flow.py
./formal/lean-gl/run_formal_gl.sh
```

See [`docs/claude/TLA_VALIDATION.md`](../docs/claude/TLA_VALIDATION.md) and [`docs/reviews/MUTATION_REPORT.md`](../docs/reviews/MUTATION_REPORT.md) for full proof logs and honest scope boundaries.
