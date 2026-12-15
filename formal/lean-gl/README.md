# Routed equivalence in Lean 4

Does the submitted chip implement the same digital state transitions as the frozen RTL? The [generator](../../scripts/gl_to_lean.py) reads the [Gate G1 RTL](../../rtl/) and the [LibreLane IHP SG13CMOS5L 4×4 post-route netlist](../../tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v) through Yosys. It exposes the SRAM ports on both sides and removes physical-only cells from the routed model.

## What the proof establishes

1. **State correspondence.** The generator pairs all 1,580 routed flip-flops with RTL registers. The current mapping preserves 1,560 bits directly and inverts 20. It checks clock paths, port names and widths, and rejects incomplete or duplicate mappings. Signal names identify the RX state and counter even if Yosys renumbers the registers.
2. **One cycle.** Each of 64 generated Lean modules proves part of the next-state and output comparison. Five low bits of the RX bit counter require the three-bit RX state to be one-hot. A separate proof shows that the RTL preserves this invariant.
3. **Every cycle.** Starting from corresponding states with a one-hot RX state, `full_chip_routed_refines_rtl_forever` proves agreement by induction for any shared sequence of 83 input bits, including 64 SRAM read bits. It covers all state bits and 306 output bits, of which 24 go to the Tiny Tapeout interface and 282 to the SRAM boundary.

These are two-state, rising-edge models. The theorem assumes the same memory responses and a related start. It leaves SRAM internals, asynchronous behavior between edges, propagation delays and electrical interoperability to separate checks.

## Trust and review

The result depends on the Yosys transformations, Python translation and [Boolean cell definitions](ProtoSeqGL/Sg13Cells.lean). Generation rejects unknown cell types and unresolved X or Z values in a proof cone. Simulation helps find candidate register pairs. Lean checks the resulting equations.

Lean's `bv_decide` uses CaDiCaL and a native LRAT certificate checker. The [four audit queries](check_axioms_gl.lean) cover a cell lemma, state transitions, outputs and the final inductive theorem. The [audit script](../../scripts/check_lean_axioms.py) allows standard Lean axioms, native evaluation and the generated `bv_decide` dependencies here. The [kernel project](../lean/README.md) rejects native dependencies.

## Reproduce from a clean checkout

Use Python 3.10+, Yosys with ABC and [elan](https://github.com/leanprover/elan) with the [pinned Lean version](lean-toolchain). Set `PDK_ROOT` to an IHP Open PDK checkout or use the following commands to fetch just the Liberty file into a temporary directory. Run from the repository root in Bash.

```bash
export PDK_ROOT="$(mktemp -d)"
rev=2bbec755dc67ca3db0261c3d6163e15735d66710
lib=ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/lib/sg13cmos5l_stdcell_typ_1p20V_25C.lib
mkdir -p "$PDK_ROOT/$(dirname "$lib")"
curl -fsSL "https://raw.githubusercontent.com/IHP-GmbH/IHP-Open-PDK/$rev/$lib" -o "$PDK_ROOT/$lib"
echo "34163f3e7de9f854afac57332ba06f1739b78e7ac35660a8a5ddd39c570124ad  $PDK_ROOT/$lib" | shasum -a 256 -c -
```

```bash
python3 formal/lean-gl/test_proof_flow.py
LEAN_NUM_THREADS=3 ./formal/lean-gl/run_formal_gl.sh
```

Allow at least 15 GB of free build space in addition to the toolchain. The runner regenerates every module on each invocation. Lake can reuse unchanged compiled modules. The generated sources and build products stay outside version control.

[GitHub Actions](../../.github/workflows/lean-gl.yaml) runs the proof when its hardware or verification inputs change and supports manual dispatch. The release check `./scripts/preflight.sh --full` runs both Lean projects.
