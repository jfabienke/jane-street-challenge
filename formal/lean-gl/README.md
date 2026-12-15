# `formal/lean-gl/` — Full-Chip Post-P&R `4×4` IHP `sg13cmos5l` Refinement in Lean 4

Machine-checked Axilicon-style (arXiv:2612.18767) full-chip silicon refinement proof linking the committed `4×4` LibreLane post-P&R routed netlist ([`tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v`](../../tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v)) to the frozen Gate `G1` RTL (`18493a2`).

This project is intentionally separated from [`formal/lean/`](../lean/) so `formal/lean/` preserves its strict `0 ofReduceBool` pure-kernel audit while `formal/lean-gl/` uses Lean 4's `Std.Tactic.BVDecide` (CaDiCaL + Lean LRAT proof certificate checker, matching Axilicon's exact trust boundary).

## Verified Scope
- **Standard Cells:** All **`17,678` functional `sg13cmos5l_*` cells** (`34` combinational cell types extracted directly from the IHP SG13CMOS5L PDK Liberty in `ProtoSeqGL/Sg13Cells.lean`, plus `1,580` `sg13cmos5l_dfrbpq_1` flip-flops and the `RM_IHPSG13_1P_256x64_c2_bm_bist` SRAM boundary).
- **State Bijection:** Exact **`1,580`-to-`1,580`** flip-flop mapping (`1,560` positive + `20` reset-to-1 `$_DFF_PN1_` inverted flops).
- **Inductive FSM Invariant (`RxInvariant.lean`):** Proves `rxStateOneHot_preserved` on `sbb01_rx_deserializer.state[2:0]`, discharging the 5 `rx_bit_cnt[4:0]` flops (`flop_207..211`) whose routed cones depend on one-hotness.
- **Top-Level Theorems (`FullChipRefinement.lean`):**
  - `full_chip_routed_refines_rtl_step` — one-cycle lockstep state equivalence across all `1,580` routed flip-flops (`1,531` LRAT certs + `49` preprocessing).
  - `full_chip_routed_refines_rtl_out` — bit-exact equivalence across all `306` Tiny Tapeout pins and SRAM macro boundary outputs (`9` LRAT certs + `297` direct/constant).
  - `full_chip_routed_refines_rtl_forever` — unbounded `∀ k : ℕ` induction for every arbitrary input & SRAM `A_DOUT` schedule (`1,541` LRAT certs, `0 sorry`, `0 custom axioms`).

## Reproducing
```bash
./formal/lean-gl/run_formal_gl.sh
```
On a clean checkout, `run_formal_gl.sh` invokes `scripts/gl_to_lean.py` to generate the 64 parallel shards (~73 MB, gitignored), runs `lake build` across all 140 jobs, scans all Lean sources for forbidden tokens (`sorry`/`axiom`/`admit`/`implemented_by`/`extern`), and audits `#print axioms` via `check_axioms_gl.lean`.
