#!/usr/bin/env python3
"""Full-Chip Axilicon-Style Routed SG13CMOS5L Gate-Level -> Lean 4 Refinement Compiler.

Translates BOTH:
  1. Frozen Gate G1 RTL (`tt_um_jfabienke_proto_emu`, with `u_sram` everted at boundary), AND
  2. Committed 4x4 post-P&R routed IHP SG13CMOS5L netlist
     (`tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v`, with physical-only
     cells removed and no ABC/techmap rewriting on the routed side)

into sharded Lean 4 modules under `formal/lean-gl/ProtoSeqGL/` and discharges
cone-by-cone equivalence for ALL 1,580 routed `sg13cmos5l_dfrbpq_1` flip-flops and
ALL Tiny Tapeout + SRAM macro boundary outputs via Lean 4's `bv_decide`
(CaDiCaL + Lean verified LRAT proof checker), composing them into an unbounded
full-chip lockstep refinement theorem (`full_chip_routed_refines_rtl_forever`).
"""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import random
import subprocess
import sys
import tempfile
from collections import defaultdict, deque

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT_DIR = REPO_ROOT / "formal/lean-gl/ProtoSeqGL"
NETLIST = REPO_ROOT / "tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v"
NUM_SHARDS = 64

OUT_PORT = {
    "sg13cmos5l_tiehi": "L_HI", "sg13cmos5l_tielo": "L_LO",
    "sg13cmos5l_buf_1": "X", "sg13cmos5l_buf_8": "X", "sg13cmos5l_dlygate4sd3_1": "X",
    "sg13cmos5l_and2_1": "X", "sg13cmos5l_and3_1": "X", "sg13cmos5l_and4_1": "X",
    "sg13cmos5l_or2_1": "X", "sg13cmos5l_or3_1": "X", "sg13cmos5l_or4_1": "X",
    "sg13cmos5l_xor2_1": "X", "sg13cmos5l_a21o_1": "X",
    "sg13cmos5l_mux2_1": "X", "sg13cmos5l_mux4_1": "X",
}

CELL_LEAN_SPEC = {
    # IHP SG13CMOS5L standard cells (exact pin order matching Sg13Cells.lean)
    "sg13cmos5l_tiehi": ("sg13_tiehi", []),
    "sg13cmos5l_tielo": ("sg13_tielo", []),
    "sg13cmos5l_buf_1": ("sg13_buf_1", ["A"]),
    "sg13cmos5l_buf_8": ("sg13_buf_8", ["A"]),
    "sg13cmos5l_dlygate4sd3_1": ("sg13_dlygate4sd3_1", ["A"]),
    "sg13cmos5l_inv_1": ("sg13_inv_1", ["A"]),
    "sg13cmos5l_inv_2": ("sg13_inv_2", ["A"]),
    "sg13cmos5l_inv_4": ("sg13_inv_4", ["A"]),
    "sg13cmos5l_inv_8": ("sg13_inv_8", ["A"]),
    "sg13cmos5l_and2_1": ("sg13_and2_1", ["A", "B"]),
    "sg13cmos5l_and3_1": ("sg13_and3_1", ["A", "B", "C"]),
    "sg13cmos5l_and4_1": ("sg13_and4_1", ["A", "B", "C", "D"]),
    "sg13cmos5l_or2_1": ("sg13_or2_1", ["A", "B"]),
    "sg13cmos5l_or3_1": ("sg13_or3_1", ["A", "B", "C"]),
    "sg13cmos5l_or4_1": ("sg13_or4_1", ["A", "B", "C", "D"]),
    "sg13cmos5l_nand2_1": ("sg13_nand2_1", ["A", "B"]),
    "sg13cmos5l_nand2b_1": ("sg13_nand2b_1", ["A_N", "B"]),
    "sg13cmos5l_nand3_1": ("sg13_nand3_1", ["A", "B", "C"]),
    "sg13cmos5l_nand3b_1": ("sg13_nand3b_1", ["A_N", "B", "C"]),
    "sg13cmos5l_nand4_1": ("sg13_nand4_1", ["A", "B", "C", "D"]),
    "sg13cmos5l_nor2_1": ("sg13_nor2_1", ["A", "B"]),
    "sg13cmos5l_nor2b_1": ("sg13_nor2b_1", ["A", "B_N"]),
    "sg13cmos5l_nor3_1": ("sg13_nor3_1", ["A", "B", "C"]),
    "sg13cmos5l_nor4_1": ("sg13_nor4_1", ["A", "B", "C", "D"]),
    "sg13cmos5l_xor2_1": ("sg13_xor2_1", ["A", "B"]),
    "sg13cmos5l_xnor2_1": ("sg13_xnor2_1", ["A", "B"]),
    "sg13cmos5l_a21o_1": ("sg13_a21o_1", ["A1", "A2", "B1"]),
    "sg13cmos5l_a21oi_1": ("sg13_a21oi_1", ["A1", "A2", "B1"]),
    "sg13cmos5l_a22oi_1": ("sg13_a22oi_1", ["A1", "A2", "B1", "B2"]),
    "sg13cmos5l_a221oi_1": ("sg13_a221oi_1", ["A1", "A2", "B1", "B2", "C1"]),
    "sg13cmos5l_o21ai_1": ("sg13_o21ai_1", ["A1", "A2", "B1"]),
    "sg13cmos5l_mux2_1": ("sg13_mux2_1", ["A0", "A1", "S"]),
    "sg13cmos5l_mux4_1": ("sg13_mux4_1", ["A0", "A1", "A2", "A3", "S0", "S1"]),
    # Yosys bit-level primitives for GOLD RTL
    "$_NOT_": ("y_not", ["A"]),
    "$_AND_": ("y_and", ["A", "B"]),
    "$_OR_": ("y_or", ["A", "B"]),
    "$_XOR_": ("y_xor", ["A", "B"]),
    "$_XNOR_": ("y_xnor", ["A", "B"]),
    "$_NAND_": ("y_nand", ["A", "B"]),
    "$_NOR_": ("y_nor", ["A", "B"]),
    "$_ANDNOT_": ("y_andnot", ["A", "B"]),
    "$_ORNOT_": ("y_ornot", ["A", "B"]),
    "$_MUX_": ("y_mux", ["A", "B", "S"]),
    "$_NMUX_": ("y_nmux", ["A", "B", "S"]),
}


def eval_cell(ct: str, conns: dict, val: dict) -> bool:
    g = lambda p: val[conns[p][0]]
    if ct == "sg13cmos5l_tiehi": return True
    if ct == "sg13cmos5l_tielo": return False
    if ct in ("sg13cmos5l_buf_1", "sg13cmos5l_buf_8", "sg13cmos5l_dlygate4sd3_1"): return g("A")
    if ct in ("sg13cmos5l_inv_1", "sg13cmos5l_inv_2", "sg13cmos5l_inv_4", "sg13cmos5l_inv_8", "$_NOT_"): return not g("A")
    if ct in ("sg13cmos5l_and2_1", "$_AND_"): return g("A") and g("B")
    if ct == "sg13cmos5l_and3_1": return g("A") and g("B") and g("C")
    if ct == "sg13cmos5l_and4_1": return g("A") and g("B") and g("C") and g("D")
    if ct in ("sg13cmos5l_or2_1", "$_OR_"): return g("A") or g("B")
    if ct == "sg13cmos5l_or3_1": return g("A") or g("B") or g("C")
    if ct == "sg13cmos5l_or4_1": return g("A") or g("B") or g("C") or g("D")
    if ct in ("sg13cmos5l_nand2_1", "$_NAND_"): return not (g("A") and g("B"))
    if ct == "sg13cmos5l_nand2b_1": return not ((not g("A_N")) and g("B"))
    if ct == "sg13cmos5l_nand3_1": return not (g("A") and g("B") and g("C"))
    if ct == "sg13cmos5l_nand3b_1": return not ((not g("A_N")) and g("B") and g("C"))
    if ct == "sg13cmos5l_nand4_1": return not (g("A") and g("B") and g("C") and g("D"))
    if ct in ("sg13cmos5l_nor2_1", "$_NOR_"): return not (g("A") or g("B"))
    if ct == "sg13cmos5l_nor2b_1": return not (g("A") or (not g("B_N")))
    if ct == "sg13cmos5l_nor3_1": return not (g("A") or g("B") or g("C"))
    if ct == "sg13cmos5l_nor4_1": return not (g("A") or g("B") or g("C") or g("D"))
    if ct in ("sg13cmos5l_xor2_1", "$_XOR_"): return g("A") ^ g("B")
    if ct in ("sg13cmos5l_xnor2_1", "$_XNOR_"): return not (g("A") ^ g("B"))
    if ct == "sg13cmos5l_a21o_1": return (g("A1") and g("A2")) or g("B1")
    if ct == "sg13cmos5l_a21oi_1": return not ((g("A1") and g("A2")) or g("B1"))
    if ct == "sg13cmos5l_a22oi_1": return not ((g("A1") and g("A2")) or (g("B1") and g("B2")))
    if ct == "sg13cmos5l_a221oi_1": return not ((g("A1") and g("A2")) or (g("B1") and g("B2")) or g("C1"))
    if ct == "sg13cmos5l_o21ai_1": return not ((g("A1") or g("A2")) and g("B1"))
    if ct == "sg13cmos5l_mux2_1": return g("A1") if g("S") else g("A0")
    if ct == "sg13cmos5l_mux4_1":
        s0, s1 = g("S0"), g("S1")
        return (g("A3") if s0 else g("A2")) if s1 else (g("A1") if s0 else g("A0"))
    if ct == "$_ANDNOT_": return g("A") and (not g("B"))
    if ct == "$_ORNOT_": return g("A") or (not g("B"))
    if ct == "$_MUX_": return g("B") if g("S") else g("A")
    if ct == "$_NMUX_": return not (g("B") if g("S") else g("A"))
    raise ValueError(f"Unsupported cell: {ct}")


class Circuit:
    def __init__(self, mod: dict, is_gate: bool):
        self.mod = mod
        self.is_gate = is_gate
        self.dffs: list[tuple[str, str, dict]] = []
        self.comb: dict[str, tuple[str, dict, str, int]] = {}
        self.bit_to_comb: dict[int, str] = {}
        self.bit_to_dff: dict[int, int] = {}
        self.bit_to_in: dict[int, int] = {}

        # Canonical ordered input bits (excluding clk; clk handled as input if used)
        self.in_bit_names: list[str] = []
        in_ports = sorted(p for p, pi in mod["ports"].items() if pi["direction"] == "input")
        for p in in_ports:
            bits = mod["ports"][p]["bits"]
            for idx, b in enumerate(bits):
                in_idx = len(self.in_bit_names)
                self.in_bit_names.append(f"{p}[{idx}]" if len(bits) > 1 else p)
                if isinstance(b, int):
                    self.bit_to_in[b] = in_idx

        # Deterministic cell ordering
        for cn, ci in sorted(mod["cells"].items()):
            ct = ci["type"]
            if (is_gate and ct == "sg13cmos5l_dfrbpq_1") or (not is_gate and "DFF" in ct):
                dff_idx = len(self.dffs)
                self.dffs.append((cn, ct, ci["connections"]))
                qb = ci["connections"]["Q"][0]
                if isinstance(qb, int):
                    self.bit_to_dff[qb] = dff_idx
            else:
                if ct not in CELL_LEAN_SPEC:
                    raise ValueError(f"Unsupported cell type '{ct}' ({cn})")
                op = OUT_PORT.get(ct, "Y")
                yb = ci["connections"][op][0]
                self.comb[cn] = (ct, ci["connections"], op, yb)
                if isinstance(yb, int):
                    self.bit_to_comb[yb] = cn

        # Topological sort of comb cells
        indeg = {cn: 0 for cn in self.comb}
        adj: dict[str, list[str]] = defaultdict(list)
        for cn, (ct, conns, op, yb) in self.comb.items():
            deps = set()
            for pn, bits in conns.items():
                if pn == op:
                    continue
                for b in bits:
                    if isinstance(b, int) and b in self.bit_to_comb and self.bit_to_comb[b] != cn:
                        deps.add(self.bit_to_comb[b])
            indeg[cn] = len(deps)
            for d in deps:
                adj[d].append(cn)
        q = deque(sorted(c for c, d in indeg.items() if d == 0))
        self.topo: list[str] = []
        while q:
            u = q.popleft()
            self.topo.append(u)
            for v in sorted(adj[u]):
                indeg[v] -= 1
                if indeg[v] == 0:
                    q.append(v)
        if len(self.topo) != len(self.comb):
            raise RuntimeError(f"Combinational cycle detected ({len(self.topo)} != {len(self.comb)})")

        # Output bit list
        self.out_bits: list[tuple[str, int | str]] = []
        out_ports = sorted(p for p, pi in mod["ports"].items() if pi["direction"] == "output")
        for p in out_ports:
            bits = mod["ports"][p]["bits"]
            for idx, b in enumerate(bits):
                oname = f"{p}[{idx}]" if len(bits) > 1 else p
                self.out_bits.append((oname, b))

    def register_bits(self, net: str, width: int) -> list[int]:
        """Resolve an RTL vector in Yosys bit order, independent of cell numbering."""
        info = self.mod["netnames"].get(net)
        if not info or len(info["bits"]) != width or info.get("offset") or info.get("upto"):
            raise ValueError(f"Expected {net}[{width-1}:0] in the synthesized RTL")
        try:
            indices = [self.bit_to_dff[bit] for bit in info["bits"]]
        except KeyError as e:
            raise ValueError(f"{net} contains a bit not driven by a flip-flop") from e
        if len(set(indices)) != width:
            raise ValueError(f"{net} has aliased flip-flops")
        return indices

    def check_clocks(self) -> None:
        # The Lean transition advances all flops on the same rising edge.
        # Reject gated/inverted clocks instead of silently modeling them as clk.
        clk, = self.mod["ports"]["clk"]["bits"]
        for name, kind, pins in self.dffs:
            if not self.is_gate and kind not in {"$_DFF_P_", "$_DFF_PN0_", "$_DFF_PN1_"}:
                raise ValueError(f"Unsupported flip-flop {kind} at {name}")
            bit, = pins["CLK" if self.is_gate else "C"]
            while bit in self.bit_to_comb:
                ct, conns, _, _ = self.comb[self.bit_to_comb[bit]]
                if ct not in {"sg13cmos5l_buf_1", "sg13cmos5l_buf_8"}:
                    raise ValueError(f"Unexpected {ct} in clock path of {name}")
                bit, = conns["A"]
            if bit != clk:
                raise ValueError(f"{name} is not clocked by clk")

    def step_sim(self, state: list[bool], inp_bits: list[bool]) -> tuple[list[bool], list[bool]]:
        val: dict[int | str, bool] = {"0": False, "1": True, "x": False, "z": False}
        for b, in_idx in self.bit_to_in.items():
            val[b] = inp_bits[in_idx]
        for idx, (cn, ct, conns) in enumerate(self.dffs):
            qb = conns["Q"][0]
            if isinstance(qb, int):
                val[qb] = state[idx]
        for cn in self.topo:
            ct, conns, op, yb = self.comb[cn]
            val[yb] = eval_cell(ct, conns, val)
        outs = [val[b] for _, b in self.out_bits]
        nstate: list[bool] = [False] * len(self.dffs)
        for idx, (cn, ct, conns) in enumerate(self.dffs):
            d = val[conns["D"][0]]
            if self.is_gate:
                nstate[idx] = False if not val[conns["RESET_B"][0]] else d
            elif ct == "$_DFF_P_":
                nstate[idx] = d
            elif ct == "$_DFF_PN0_":
                nstate[idx] = False if not val[conns["R"][0]] else d
            elif ct == "$_DFF_PN1_":
                nstate[idx] = True if not val[conns["R"][0]] else d
            else:
                raise ValueError(f"Unexpected DFF type: {ct}")
        return nstate, outs

    def collect_cone(self, root_bits: list[int | str]) -> list[str]:
        """Return topologically ordered comb cells in transitive fanin of root_bits."""
        visited: set[str] = set()
        order: list[str] = []

        def dfs(b: int | str) -> None:
            if not isinstance(b, int) or b not in self.bit_to_comb:
                return
            cn = self.bit_to_comb[b]
            if cn in visited:
                return
            visited.add(cn)
            ct, conns, op, _ = self.comb[cn]
            _, in_pins = CELL_LEAN_SPEC[ct]
            for pn in in_pins:
                dfs(conns[pn][0])
            order.append(cn)

        for rb in root_bits:
            dfs(rb)
        return order


def run_yosys(pdk_root: pathlib.Path) -> tuple[dict, dict]:
    lib = pdk_root / "ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/lib/sg13cmos5l_stdcell_typ_1p20V_25C.lib"
    if not lib.exists():
        raise FileNotFoundError(f"Missing IHP liberty file: {lib}")
    with tempfile.TemporaryDirectory(prefix="gl_lean_") as td:
        td_p = pathlib.Path(td)
        gold_json = td_p / "gold.json"
        gate_json = td_p / "gate.json"
        subprocess.run(["yosys", "-q", "-p", f"""
read_verilog -sv -Irtl/include \
  tinytapeout/src/sram_256x64_bb.v \
  rtl/include/proto_pkg.sv \
  rtl/sbb01_shift/sbb01_galois_crc.sv \
  rtl/sbb01_shift/sbb01_hft_filter.sv \
  rtl/sbb01_shift/sbb01_rx_deserializer.sv \
  rtl/sbb01_shift/sbb01_tx_serializer.sv \
  rtl/sbb01_shift/sbb01_shift.sv \
  rtl/sbb02_line/sbb02_tx_stuffer.sv \
  rtl/sbb02_line/sbb02_line_coder.sv \
  rtl/sbb02_line/sbb02_rx_decode.sv \
  rtl/sbb02_line/sbb02_line.sv \
  rtl/sbb03_seq/sbb03_cond_eval.sv \
  rtl/sbb03_seq/sbb03_loop_engine.sv \
  rtl/sbb03_seq/sbb03_pc_gen.sv \
  rtl/sbb03_seq/sbb03_seq.sv \
  rtl/sbb04_io/sbb04_io.sv \
  rtl/sbb05_time/sbb05_down_counter.sv \
  rtl/sbb05_time/sbb05_frac_baud.sv \
  rtl/sbb05_time/sbb05_glitch_gen.sv \
  rtl/sbb05_time/sbb05_timestamp.sv \
  rtl/sbb05_time/sbb05_time.sv \
  rtl/sbb06_fifo/sbb06_fifo.sv \
  rtl/sbb06_fifo/sbb06_fifos.sv \
  rtl/sbb07_host/sbb07_csr_bank.sv \
  rtl/sbb07_host/sbb07_framer.sv \
  rtl/sbb07_host/sbb07_sram_boot.sv \
  rtl/sbb07_host/sbb07_host.sv \
  rtl/proto_core.sv \
  tinytapeout/src/tt_um_proto_emu.sv
synth -flatten -top tt_um_jfabienke_proto_emu -noabc
expose -evert tt_um_jfabienke_proto_emu/c:u_sram
dfflegalize -cell $_DFF_PN0_ 0 -cell $_DFF_PN1_ 1 -cell $_DFF_P_ 0
abc -g AND,OR,XOR,MUX
opt_clean -purge
write_json {gold_json}
"""], cwd=REPO_ROOT, check=True)
        subprocess.run(["yosys", "-q", "-p", f"""
read_liberty -lib {lib}
read_verilog -sv tinytapeout/src/sram_256x64_bb.v
read_verilog -noautowire {NETLIST}
delete t:sg13cmos5l_decap_* t:sg13cmos5l_fill_* t:sg13cmos5l_antennanp
hierarchy -top tt_um_jfabienke_proto_emu
expose -evert tt_um_jfabienke_proto_emu/c:u_sram
opt_clean -purge
write_json {gate_json}
"""], cwd=REPO_ROOT, check=True)
        g_mod = json.loads(gold_json.read_text())["modules"]["tt_um_jfabienke_proto_emu"]
        t_mod = json.loads(gate_json.read_text())["modules"]["tt_um_jfabienke_proto_emu"]
        return g_mod, t_mod


def find_flop_mapping(gold: Circuit, gate: Circuit) -> list[tuple[int, bool]]:
    """Find untrusted candidate mapping: gate_dff_idx -> (gold_dff_idx, inverted).
    Uses exact Q-netname (+ buf/inv/dlygate BFS) first, then randomized 1-cycle
    combinational D-cone signature matching on the tiny remaining unmatched pool.
    Lean 4 `bv_decide` subsequently proves this mapping is an exact simulation relation."""
    def bit_names(mod: dict) -> dict[int, list[str]]:
        m: dict[int, list[str]] = {}
        for nn, ni in mod["netnames"].items():
            if ni.get("hide_name", 0) == 0:
                bits = ni["bits"]
                for idx, b in enumerate(bits):
                    if isinstance(b, int):
                        m.setdefault(b, []).append(f"{nn}[{idx}]" if len(bits) > 1 else nn)
        return m

    g_bn = bit_names(gold.mod)
    t_bn = bit_names(gate.mod)
    g_name_to_idx: dict[str, int] = {}
    for idx, (_, _, conns) in enumerate(gold.dffs):
        qb = conns["Q"][0]
        for nm in g_bn.get(qb, []):
            g_name_to_idx[nm] = idx

    # Build buf/inv/dlygate fanout in gate for tracing inverted/buffered Q nets
    fanout: dict[int, list[tuple[int, bool]]] = defaultdict(list)
    for cn, (ct, conns, op, yb) in gate.comb.items():
        if ct in ("sg13cmos5l_buf_1", "sg13cmos5l_buf_8", "sg13cmos5l_dlygate4sd3_1"):
            a = conns["A"][0]
            if isinstance(a, int) and isinstance(yb, int):
                fanout[a].append((yb, False))
        elif ct in ("sg13cmos5l_inv_1", "sg13cmos5l_inv_2", "sg13cmos5l_inv_4", "sg13cmos5l_inv_8"):
            a = conns["A"][0]
            if isinstance(a, int) and isinstance(yb, int):
                fanout[a].append((yb, True))

    mapping: list[tuple[int, bool] | None] = [None] * len(gate.dffs)
    used_gold: set[int] = set()

    # Pass 1: exact Q-netname match (direct or through buf/inv/dlygate, never colliding on used_gold)
    for t_idx, (cn, _, conns) in enumerate(gate.dffs):
        qb = conns["Q"][0]
        seen = {qb: False}
        stack = [(qb, False)]
        found = None
        while stack:
            b, inv = stack.pop()
            for nm in t_bn.get(b, []):
                if nm in g_name_to_idx and g_name_to_idx[nm] not in used_gold:
                    found = (g_name_to_idx[nm], inv)
                    break
            if found is not None:
                break
            for nb, step_inv in fanout.get(b, []):
                if nb not in seen:
                    seen[nb] = inv ^ step_inv
                    stack.append((nb, inv ^ step_inv))
        if found is not None:
            mapping[t_idx] = found
            used_gold.add(found[0])

    # Pass 2: Iterative self-loop-aware pairwise matching on the exact 20-vs-20 unmatched pool.
    # For each unmatched gate flop `ti` whose D-cone depends ONLY on already-matched flops + itself
    # (no other unmatched gate flops), test every unmatched `(gi, inv)` with `t_st[ti]` set to `gi^inv`!
    rng = random.Random(20261215)
    n_in = len(gold.in_bit_names)
    rst_idx = gold.in_bit_names.index("rst_n")
    ena_idx = gold.in_bit_names.index("ena")
    clk_idx = gold.in_bit_names.index("clk")

    unmatched_t = [i for i, m in enumerate(mapping) if m is None]
    unmatched_g = [i for i in range(len(gold.dffs)) if i not in used_gold]
    print(f"      Pass 1 (name/buf/inv): {len(gate.dffs) - len(unmatched_t)}/{len(gate.dffs)} matched; resolving {len(unmatched_t)} <-> {len(unmatched_g)} via self-loop-aware cone matching...", flush=True)

    # Precompute 64 random (g_st, inp, g_nxt) samples
    samples = []
    for cyc in range(64):
        g_st = [bool(rng.getrandbits(1)) for _ in range(len(gold.dffs))]
        inp = [bool(rng.getrandbits(1)) for _ in range(n_in)]
        inp[rst_idx] = not (cyc % 8 == 0)
        inp[ena_idx] = True
        inp[clk_idx] = False
        g_nxt, _ = gold.step_sim(g_st, inp)
        samples.append((g_st, inp, g_nxt))

    # Helper: evaluate a single gate flop's next-state (only its own cone!)
    def eval_gate_flop_cone(ti: int, t_st: list[bool], inp: list[bool]) -> bool:
        _, _, conns = gate.dffs[ti]
        roots = [conns["D"][0], conns["RESET_B"][0]]
        cone = gate.collect_cone(roots)
        val: dict[int | str, bool] = {"0": False, "1": True, "x": False, "z": False}
        for b, ii in gate.bit_to_in.items():
            val[b] = inp[ii]
        for idx, (_, _, c) in enumerate(gate.dffs):
            qb = c["Q"][0]
            if isinstance(qb, int):
                val[qb] = t_st[idx]
        for cn in cone:
            ct, c, op, yb = gate.comb[cn]
            val[yb] = eval_cell(ct, c, val)
        d = val[conns["D"][0]]
        rb = val[conns["RESET_B"][0]]
        return False if not rb else d

    # Precompute each unmatched gate & gold flop's flop-support
    t_cone_st: dict[int, set[int]] = {}
    for ti in unmatched_t:
        _, _, conns = gate.dffs[ti]
        _, _, st_used, _ = emit_cone_expr(gate, [conns["D"][0], conns["RESET_B"][0]], "g", lambda d: "", lambda i: "")
        t_cone_st[ti] = st_used
    g_cone_st: dict[int, set[int]] = {}
    for gi in unmatched_g:
        _, g_ct, conns = gold.dffs[gi]
        roots = [conns["D"][0]] + ([conns["R"][0]] if g_ct != "$_DFF_P_" else [])
        _, _, st_used, _ = emit_cone_expr(gold, roots, "r", lambda d: "", lambda i: "")
        g_cone_st[gi] = st_used

    for _round in range(25):
        if not unmatched_t:
            break
        progress = 0
        unmatched_t_set = set(unmatched_t)
        for ti in list(unmatched_t):
            other_unmatched = (t_cone_st[ti] & unmatched_t_set) - {ti}
            if other_unmatched:
                continue
            mapped_t_sup = {mapping[d][0] for d in t_cone_st[ti] if d != ti and mapping[d] is not None}
            cands = []
            for gi in unmatched_g:
                g_sup = g_cone_st[gi] - {gi}
                if g_sup != mapped_t_sup:
                    continue
                for inv in (False, True):
                    ok = True
                    for g_st, inp, g_nxt in samples:
                        t_st = [False] * len(gate.dffs)
                        for k, m in enumerate(mapping):
                            if m is not None:
                                g_k, inv_k = m
                                t_st[k] = (not g_st[g_k]) if inv_k else g_st[g_k]
                        t_st[ti] = (not g_st[gi]) if inv else g_st[gi]
                        got = eval_gate_flop_cone(ti, t_st, inp)
                        exp = (not g_nxt[gi]) if inv else g_nxt[gi]
                        if got != exp:
                            ok = False
                            break
                    if ok:
                        cands.append((gi, inv))
            if len(cands) == 1:
                gi, inv = cands[0]
                mapping[ti] = (gi, inv)
                used_gold.add(gi)
                unmatched_t.remove(ti)
                unmatched_g.remove(gi)
                unmatched_t_set.remove(ti)
                progress += 1
        if progress == 0:
            # Check for a 2-flop mutual feedback cycle {a, b} whose cones only touch {a, b}
            pair = None
            for a in unmatched_t:
                dep_a = (t_cone_st[a] & unmatched_t_set) - {a}
                if len(dep_a) == 1:
                    b = next(iter(dep_a))
                    dep_b = (t_cone_st[b] & unmatched_t_set) - {b}
                    if dep_b == {a}:
                        pair = (a, b)
                        break
            if pair is None:
                break
            a, b = pair
            # Match {a, b} against pairs (ga, gb) in unmatched_g
            found_pair = None
            for ga in unmatched_g:
                for gb in unmatched_g:
                    if ga == gb:
                        continue
                    for inv_a in (False, True):
                        for inv_b in (False, True):
                            ok = True
                            for g_st, inp, g_nxt in samples:
                                t_st = [False] * len(gate.dffs)
                                for k, m in enumerate(mapping):
                                    if m is not None:
                                        g_k, inv_k = m
                                        t_st[k] = (not g_st[g_k]) if inv_k else g_st[g_k]
                                t_st[a] = (not g_st[ga]) if inv_a else g_st[ga]
                                t_st[b] = (not g_st[gb]) if inv_b else g_st[gb]
                                ga_got = eval_gate_flop_cone(a, t_st, inp)
                                gb_got = eval_gate_flop_cone(b, t_st, inp)
                                ga_exp = (not g_nxt[ga]) if inv_a else g_nxt[ga]
                                gb_exp = (not g_nxt[gb]) if inv_b else g_nxt[gb]
                                if ga_got != ga_exp or gb_got != gb_exp:
                                    ok = False
                                    break
                            if ok:
                                found_pair = ((a, ga, inv_a), (b, gb, inv_b))
                                break
                        if found_pair: break
                    if found_pair: break
                if found_pair: break
            if found_pair is None:
                break
            print(f"      Resolved 2-flop SCC: {found_pair}", flush=True)
            for ti, gi, inv in found_pair:
                mapping[ti] = (gi, inv)
                used_gold.add(gi)
                unmatched_t.remove(ti)
                unmatched_g.remove(gi)
                unmatched_t_set.remove(ti)

    if unmatched_t:
        raise RuntimeError(f"Unmatched gate flops remaining: {len(unmatched_t)} <-> {len(unmatched_g)}: {unmatched_t[:10]}")
    return [m for m in mapping if m is not None]


def emit_cone_expr(
    circ: Circuit,
    root_bits: list[int | str],
    prefix: str,
    state_expr_fn,
    in_expr_fn,
) -> tuple[list[str], dict[int | str, str], set[int], set[int]]:
    """Emit Lean `let` bindings for the transitive fanin of `root_bits`.
    Returns (lines, bit_to_expr, used_state_indices, used_in_indices)."""
    cone = circ.collect_cone(root_bits)
    bit_expr: dict[int | str, str] = {"0": "false", "1": "true"}
    used_st: set[int] = set()
    used_in: set[int] = set()
    free_x: list[str] = []

    def ref(b: int | str) -> str:
        if b in bit_expr:
            return bit_expr[b]
        if b in ("x", "z"):
            xn = f"fx_{len(free_x)}"
            free_x.append(xn)
            return xn
        assert isinstance(b, int)
        if b in circ.bit_to_in:
            ii = circ.bit_to_in[b]
            used_in.add(ii)
            return in_expr_fn(ii)
        if b in circ.bit_to_dff:
            di = circ.bit_to_dff[b]
            used_st.add(di)
            return state_expr_fn(di)
        raise KeyError(f"Unbound net bit {b}")

    lines: list[str] = []
    for k, cn in enumerate(cone):
        ct, conns, op, yb = circ.comb[cn]
        fn_name, in_pins = CELL_LEAN_SPEC[ct]
        args = [ref(conns[pn][0]) for pn in in_pins]
        vname = f"{prefix}_{k}"
        if args:
            lines.append(f"  let {vname} : Bool := {fn_name} " + " ".join(args))
        else:
            lines.append(f"  let {vname} : Bool := {fn_name}")
        bit_expr[yb] = vname

    # Resolve root_bits
    resolved: dict[int | str, str] = {}
    for rb in root_bits:
        resolved[rb] = ref(rb)
    if free_x:
        raise RuntimeError(f"Unexpected free X bits in cone: {free_x}")
    return lines, resolved, used_st, used_in


def emit_binary_expr(var: str, items: list[str], lo: int, hi: int, indent: str = "  ") -> str:
    """Balanced binary tree dispatch on `var < mid` (depth <= 11 for 1,580 items)."""
    if hi - lo == 1:
        return items[lo]
    mid = (lo + hi) // 2
    left = emit_binary_expr(var, items, lo, mid, indent + "  ")
    right = emit_binary_expr(var, items, mid, hi, indent + "  ")
    return f"if {var} < {mid} then\n{indent}  ({left})\n{indent}else\n{indent}  ({right})"


def emit_binary_proof(var: str, tactics: list[str], lo: int, hi: int, indent: str = "  ") -> str:
    """Balanced binary tree proof dispatch using `split` + `omega` (depth <= 11)."""
    if hi - lo == 1:
        return f"{indent}have h_eq : {var} = {lo} := by omega\n{indent}subst h_eq\n{indent}{tactics[lo]}"
    mid = (lo + hi) // 2
    left = emit_binary_proof(var, tactics, lo, mid, indent + "  ")
    right = emit_binary_proof(var, tactics, mid, hi, indent + "  ")
    return (
        f"{indent}by_cases h_{lo}_{hi} : {var} < {mid}\n"
        f"{indent}· simp only [h_{lo}_{hi}, ↓reduceIte]\n"
        f"{left}\n"
        f"{indent}· simp only [h_{lo}_{hi}, ↓reduceIte]\n"
        f"{right}"
    )


def one_hot_hypothesis(a: str, b: str, c: str) -> str:
    return (f"(h_oh : (({a} && !{b} && !{c}) || (!{a} && {b} && !{c}) || "
            f"(!{a} && !{b} && {c})) = true) ")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--pdk-root", default=os.environ.get("PDK_ROOT", str(pathlib.Path.home() / ".pdk")))
    args = ap.parse_args()

    print("[1/3] Running Yosys on frozen Gate G1 RTL & 4x4 routed sg13cmos5l netlist...", flush=True)
    g_mod, t_mod = run_yosys(pathlib.Path(args.pdk_root))
    gold = Circuit(g_mod, is_gate=False)
    gate = Circuit(t_mod, is_gate=True)
    print(f"      GOLD: {len(gold.dffs)} DFFs, {len(gold.comb)} comb | GATE: {len(gate.dffs)} sg13cmos5l_dfrbpq_1, {len(gate.comb)} sg13cmos5l comb", flush=True)

    if gold.in_bit_names != gate.in_bit_names or [p for p, _ in gold.out_bits] != [p for p, _ in gate.out_bits]:
        raise ValueError("RTL and routed chip/SRAM port names or widths differ")
    if (len(gold.dffs), len(gate.dffs), len(gold.in_bit_names), len(gold.out_bits)) != (1580, 1580, 83, 306):
        raise ValueError("Unexpected state or boundary width for the frozen 4x4 design")
    gold.check_clocks()
    gate.check_clocks()

    print("[2/3] Computing 1,580-FF refinement map...", flush=True)
    mapping = find_flop_mapping(gold, gate)
    if sorted(gi for gi, _ in mapping) != list(range(len(gold.dffs))):
        raise ValueError("Routed-to-RTL flip-flop map is not bijective")
    gate_index = {gi: ti for ti, (gi, _) in enumerate(mapping)}
    n_inv = sum(1 for _, inv in mapping if inv)
    print(f"      Matched all {len(mapping)}/{len(gate.dffs)} routed flops (positive={len(mapping)-n_inv}, inverted={n_inv})", flush=True)

    # Only the low five counter bits need the one-hot hypothesis. Prove
    # bit 5 unconditionally, just like every other next-state cone.
    rx = "u_core.u_sbb01.u_rx_deserializer"
    rx_oh_gold = gold.register_bits(f"{rx}.state", 3)
    rx_oh_gate = [gate_index[gi] for gi in rx_oh_gold]
    counter = gold.register_bits(f"{rx}.rx_bit_cnt", 6)
    rx_bit_cnt_gate = {gate_index[gi] for gi in counter[:5]}

    OUT_DIR.mkdir(parents=True, exist_ok=True)

    # 1. Emit ChipTypes.lean
    n_gold = len(gold.dffs)
    n_gate = len(gate.dffs)
    n_in = len(gold.in_bit_names)
    n_out = len(gold.out_bits)

    # Build refineState table (gate_idx -> (gold_idx, inv)) as a depth-11 binary tree
    map_items = [
        (f"!(rs ⟨{gi}, by omega⟩)" if inv else f"rs ⟨{gi}, by omega⟩")
        for gi, inv in mapping
    ]
    refine_body = emit_binary_expr("i.val", map_items, 0, n_gate, "  ")

    chip_types = f"""import Std.Tactic.BVDecide
import ProtoSeqGL.Sg13Cells

/-!
# Full-Chip State & Input Types for `tt_um_jfabienke_proto_emu` (`4×4` IHP `sg13cmos5l`)

- Frozen Gate `G1` RTL state: `{n_gold}` flip-flops (`RtlState := Fin {n_gold} → Bool`)
- Post-P&R `4×4` routed state: `{n_gate}` `sg13cmos5l_dfrbpq_1` flip-flops (`GateState := Fin {n_gate} → Bool`)
- Shared chip + SRAM boundary inputs: `{n_in}` bits (`ChipInput := Fin {n_in} → Bool`)
- Shared chip + SRAM boundary outputs: `{n_out}` bits (`ChipOutput := Fin {n_out} → Bool`)
-/

namespace ProtoSeqGL.ChipTypes

abbrev RtlState  := Fin {n_gold} → Bool
abbrev GateState := Fin {n_gate} → Bool
abbrev ChipInput := Fin {n_in} → Bool
abbrev ChipOutput := Fin {n_out} → Bool

/-- Explicit refinement map from `{n_gold}` RTL flip-flops to `{n_gate}` routed `sg13cmos5l_dfrbpq_1` flip-flops. -/
def refineState (rs : RtlState) : GateState := fun i =>
  {refine_body}

end ProtoSeqGL.ChipTypes
"""
    (OUT_DIR / "ChipTypes.lean").write_text(chip_types, encoding="utf-8")

    rx_oh_rtl_supports: dict[int, tuple[list[int], list[int]]] = {}

    # 2. Emit parallel shard files containing flop + output cones & `bv_decide` proofs
    print(f"[3/3] Emitting {NUM_SHARDS} parallel Lean 4 shards ({n_gate} flop cones + {n_out} output cones)...", flush=True)

    shard_flops: list[list[int]] = [[] for _ in range(NUM_SHARDS)]
    for ti in range(n_gate):
        shard_flops[ti % NUM_SHARDS].append(ti)
    shard_outs: list[list[int]] = [[] for _ in range(NUM_SHARDS)]
    for oi in range(n_out):
        shard_outs[oi % NUM_SHARDS].append(oi)

    for s_idx in range(NUM_SHARDS):
        lines: list[str] = [
            "import Std.Tactic.BVDecide",
            "import ProtoSeqGL.Sg13Cells",
            "import ProtoSeqGL.ChipTypes",
            "",
            f"namespace ProtoSeqGL.Shard{s_idx:02d}",
            "",
            "set_option maxRecDepth 8192",
            "set_option maxHeartbeats 2000000",
            "set_option linter.unusedVariables false",
            "",
            "open ProtoSeqGL.Sg13Cells",
            "open ProtoSeqGL.ChipTypes",
            "",
        ]

        # Flop cones in this shard (each cone emitted ONCE as an abbrev + 1-line wrapper!)
        for ti in shard_flops[s_idx]:
            gi, inv = mapping[ti]
            _, _, t_conns = gate.dffs[ti]
            _, g_ct, g_conns = gold.dffs[gi]

            t_roots = [t_conns["D"][0], t_conns["RESET_B"][0]]
            g_roots = [g_conns["D"][0]] + ([g_conns["R"][0]] if g_ct != "$_DFF_P_" else [])

            # Collect exact support sets first
            _, _, t_st_used, t_in_used = emit_cone_expr(
                gate, t_roots, "g",
                lambda di: f"gs_{di}", lambda ii: f"i_{ii}",
            )
            _, _, g_st_used, g_in_used = emit_cone_expr(
                gold, g_roots, "r",
                lambda di: f"rs_{di}", lambda ii: f"i_{ii}",
            )

            # Separate parameter lists for gateBody (over gate flops) and rtlBody (over rtl flops)
            t_st_list = sorted(t_st_used)
            t_in_list = sorted(t_in_used)
            g_st_list = sorted(g_st_used)
            g_in_list = sorted(g_in_used)

            t_lines, t_res, _, _ = emit_cone_expr(
                gate, t_roots, "g",
                lambda di: f"gs{di}", lambda ii: f"i{ii}",
            )
            g_lines, g_res, _, _ = emit_cone_expr(
                gold, g_roots, "r",
                lambda di: f"rs{di}", lambda ii: f"i{ii}",
            )

            t_ret = f"sg13_dfrbpq_1 {t_res[t_conns['D'][0]]} {t_res[t_conns['RESET_B'][0]]}"
            if g_ct == "$_DFF_P_":
                g_ret = f"y_dff_p {g_res[g_conns['D'][0]]}"
            elif g_ct == "$_DFF_PN0_":
                g_ret = f"y_dff_pn0 {g_res[g_conns['D'][0]]} {g_res[g_conns['R'][0]]}"
            else:
                g_ret = f"y_dff_pn1 {g_res[g_conns['D'][0]]} {g_res[g_conns['R'][0]]}"

            t_params = [f"gs{di}" for di in t_st_list] + [f"i{ii}" for ii in t_in_list]
            g_params = [f"rs{di}" for di in g_st_list] + [f"i{ii}" for ii in g_in_list]
            t_sig = ("(" + " ".join(t_params) + " : Bool) ") if t_params else ""
            g_sig = ("(" + " ".join(g_params) + " : Bool) ") if g_params else ""

            lines.append(f"abbrev gateFlopBody_{ti} {t_sig}: Bool :=")
            lines.extend(t_lines)
            lines.append(f"  {t_ret}")
            lines.append("")
            lines.append(f"abbrev rtlFlopBody_{ti} {g_sig}: Bool :=")
            lines.extend(g_lines)
            lines.append(f"  {g_ret}")
            lines.append("")

            t_call_gs = " ".join([f"(gs ⟨{di}, by omega⟩)" for di in t_st_list] + [f"(inp ⟨{ii}, by omega⟩)" for ii in t_in_list])
            g_call_rs = " ".join([f"(rs ⟨{di}, by omega⟩)" for di in g_st_list] + [f"(inp ⟨{ii}, by omega⟩)" for ii in g_in_list])
            lines.append(f"def gateFlop_{ti} (gs : GateState) (inp : ChipInput) : Bool := gateFlopBody_{ti}" + (f" {t_call_gs}" if t_call_gs else ""))
            lines.append(f"def rtlFlop_{ti} (rs : RtlState) (inp : ChipInput) : Bool := rtlFlopBody_{ti}" + (f" {g_call_rs}" if g_call_rs else ""))

            if ti in rx_oh_gate:
                rx_oh_rtl_supports[ti] = (g_st_list, g_in_list)

            shared_rtl_st = sorted(g_st_used | {mapping[di][0] for di in t_st_used})
            shared_in = sorted(g_in_used | t_in_used)
            needs_oh = ti in rx_bit_cnt_gate
            if needs_oh:
                shared_rtl_st = sorted(set(shared_rtl_st) | set(rx_oh_gold))
            params = [f"s{ri}" for ri in shared_rtl_st] + [f"i{ii}" for ii in shared_in]
            param_sig = ("(" + " ".join(params) + " : Bool) ") if params else ""

            t_call_sym = " ".join(
                [(f"(!s{mapping[di][0]})" if mapping[di][1] else f"s{mapping[di][0]}") for di in t_st_list]
                + [f"i{ii}" for ii in t_in_list]
            )
            g_call_sym = " ".join([f"s{di}" for di in g_st_list] + [f"i{ii}" for ii in g_in_list])
            lhs_sym = f"gateFlopBody_{ti}" + (f" {t_call_sym}" if t_call_sym else "")
            rhs_sym_inner = f"rtlFlopBody_{ti}" + (f" {g_call_sym}" if g_call_sym else "")
            rhs_sym = f"!({rhs_sym_inner})" if inv else rhs_sym_inner
            rhs_top = f"!(rtlFlop_{ti} rs inp)" if inv else f"rtlFlop_{ti} rs inp"

            call_args = [f"(rs ⟨{ri}, by omega⟩)" for ri in shared_rtl_st] + [f"(inp ⟨{ii}, by omega⟩)" for ii in shared_in]
            if needs_oh:
                oh_hyp = one_hot_hypothesis(*(f"s{i}" for i in rx_oh_gold))
                oh_prop = one_hot_hypothesis(*(f"(rs ⟨{i}, by omega⟩)" for i in rx_oh_gold))
                lines.append(f"private theorem flop_{ti}_cone {param_sig}{oh_hyp}: {lhs_sym} = {rhs_sym} := by bv_decide")
                lines.append(f"theorem flop_{ti}_refines (rs : RtlState) (inp : ChipInput) {oh_prop}: gateFlop_{ti} (refineState rs) inp = {rhs_top} :=")
                lines.append(f"  flop_{ti}_cone " + " ".join(call_args + ["h_oh"]))
            else:
                lines.append(f"private theorem flop_{ti}_cone {param_sig}: {lhs_sym} = {rhs_sym} := by bv_decide")
                lines.append(f"theorem flop_{ti}_refines (rs : RtlState) (inp : ChipInput) : gateFlop_{ti} (refineState rs) inp = {rhs_top} :=")
                lines.append(f"  flop_{ti}_cone" + (" " + " ".join(call_args) if call_args else ""))
            lines.append("")

        # Output cones in this shard
        for oi in shard_outs[s_idx]:
            oname, t_ob = gate.out_bits[oi]
            g_oname, g_ob = gold.out_bits[oi]
            assert oname == g_oname

            _, _, t_st_used, t_in_used = emit_cone_expr(gate, [t_ob], "g", lambda di: f"gs_{di}", lambda ii: f"i_{ii}")
            _, _, g_st_used, g_in_used = emit_cone_expr(gold, [g_ob], "r", lambda di: f"rs_{di}", lambda ii: f"i_{ii}")
            t_st_list, t_in_list = sorted(t_st_used), sorted(t_in_used)
            g_st_list, g_in_list = sorted(g_st_used), sorted(g_in_used)

            t_lines, t_res, _, _ = emit_cone_expr(gate, [t_ob], "g", lambda di: f"gs{di}", lambda ii: f"i{ii}")
            g_lines, g_res, _, _ = emit_cone_expr(gold, [g_ob], "r", lambda di: f"rs{di}", lambda ii: f"i{ii}")

            t_params = [f"gs{di}" for di in t_st_list] + [f"i{ii}" for ii in t_in_list]
            g_params = [f"rs{di}" for di in g_st_list] + [f"i{ii}" for ii in g_in_list]
            t_sig = ("(" + " ".join(t_params) + " : Bool) ") if t_params else ""
            g_sig = ("(" + " ".join(g_params) + " : Bool) ") if g_params else ""

            lines.append(f"-- Output {oi}: `{oname}`")
            lines.append(f"abbrev gateOutBody_{oi} {t_sig}: Bool :=")
            lines.extend(t_lines)
            lines.append(f"  {t_res[t_ob]}")
            lines.append("")
            lines.append(f"abbrev rtlOutBody_{oi} {g_sig}: Bool :=")
            lines.extend(g_lines)
            lines.append(f"  {g_res[g_ob]}")
            lines.append("")

            t_call_gs = " ".join([f"(gs ⟨{di}, by omega⟩)" for di in t_st_list] + [f"(inp ⟨{ii}, by omega⟩)" for ii in t_in_list])
            g_call_rs = " ".join([f"(rs ⟨{di}, by omega⟩)" for di in g_st_list] + [f"(inp ⟨{ii}, by omega⟩)" for ii in g_in_list])
            lines.append(f"def gateOut_{oi} (gs : GateState) (inp : ChipInput) : Bool := gateOutBody_{oi}" + (f" {t_call_gs}" if t_call_gs else ""))
            lines.append(f"def rtlOut_{oi} (rs : RtlState) (inp : ChipInput) : Bool := rtlOutBody_{oi}" + (f" {g_call_rs}" if g_call_rs else ""))

            shared_rtl_st = sorted(g_st_used | {mapping[di][0] for di in t_st_used})
            shared_in = sorted(g_in_used | t_in_used)
            params = [f"s{ri}" for ri in shared_rtl_st] + [f"i{ii}" for ii in shared_in]
            param_sig = ("(" + " ".join(params) + " : Bool) ") if params else ""

            t_call_sym = " ".join(
                [(f"(!s{mapping[di][0]})" if mapping[di][1] else f"s{mapping[di][0]}") for di in t_st_list]
                + [f"i{ii}" for ii in t_in_list]
            )
            g_call_sym = " ".join([f"s{di}" for di in g_st_list] + [f"i{ii}" for ii in g_in_list])
            lhs_sym = f"gateOutBody_{oi}" + (f" {t_call_sym}" if t_call_sym else "")
            rhs_sym = f"rtlOutBody_{oi}" + (f" {g_call_sym}" if g_call_sym else "")
            call_args = [f"(rs ⟨{ri}, by omega⟩)" for ri in shared_rtl_st] + [f"(inp ⟨{ii}, by omega⟩)" for ii in shared_in]

            lines.append(f"private theorem out_{oi}_cone {param_sig}: {lhs_sym} = {rhs_sym} := by bv_decide")
            lines.append(f"theorem out_{oi}_refines (rs : RtlState) (inp : ChipInput) : gateOut_{oi} (refineState rs) inp = rtlOut_{oi} rs inp :=")
            lines.append(f"  out_{oi}_cone" + (" " + " ".join(call_args) if call_args else ""))
            lines.append("")

        lines.append(f"end ProtoSeqGL.Shard{s_idx:02d}")
        (OUT_DIR / f"Shard{s_idx:02d}.lean").write_text("\n".join(lines) + "\n", encoding="utf-8")

    # 3. Emit RxInvariant.lean proving oneHot3 is an inductive invariant of rtlStep
    oh_shards = sorted({ti % NUM_SHARDS for ti in rx_oh_gate})
    oh_imports = "\n".join(f"import ProtoSeqGL.Shard{s:02d}" for s in oh_shards)
    oh_opens = "\n".join(f"open ProtoSeqGL.Shard{s:02d}" for s in oh_shards)
    a_g, b_g, c_g = rx_oh_gold
    a_t, b_t, c_t = rx_oh_gate
    oh_all_st = sorted(set(rx_oh_gold).union(*(set(rx_oh_rtl_supports[t][0]) for t in rx_oh_gate)))
    oh_all_in = sorted(set().union(*(set(rx_oh_rtl_supports[t][1]) for t in rx_oh_gate)))
    oh_params = [f"s{ri}" for ri in oh_all_st] + [f"i{ii}" for ii in oh_all_in]
    oh_param_sig = " ".join(oh_params)
    oh_calls = []
    for t in rx_oh_gate:
        st_l, in_l = rx_oh_rtl_supports[t]
        args = " ".join([f"s{ri}" for ri in st_l] + [f"i{ii}" for ii in in_l])
        oh_calls.append(f"(rtlFlopBody_{t}" + (f" {args}" if args else "") + ")")
    oh_raw_args = " ".join(
        [f"(rs ⟨{ri}, by omega⟩)" for ri in oh_all_st] + [f"(inp ⟨{ii}, by omega⟩)" for ii in oh_all_in] + ["h_oh"]
    )
    rx_inv_lean = f"""import Std.Tactic.BVDecide
import ProtoSeqGL.Sg13Cells
import ProtoSeqGL.ChipTypes
{oh_imports}

/-!
# Inductive One-Hot FSM Invariant for `sbb01_rx_deserializer.state[2:0]`

Proves via `bv_decide` (LRAT-checked) that `rxStateOneHot` on RTL flops
`⟨{a_g}⟩`, `⟨{b_g}⟩`, `⟨{c_g}⟩` (`rtlFlop_{a_t}`, `rtlFlop_{b_t}`, `rtlFlop_{c_t}`) is
inductively preserved by the full-chip RTL transition for all states and inputs.
-/

namespace ProtoSeqGL.RxInvariant

set_option maxRecDepth 8192
set_option maxHeartbeats 2000000

open ProtoSeqGL.Sg13Cells
open ProtoSeqGL.ChipTypes
{oh_opens}

abbrev oneHot3 (a b c : Bool) : Bool :=
  (a && !b && !c) || (!a && b && !c) || (!a && !b && c)

abbrev rxStateOneHot (rs : RtlState) : Prop :=
  oneHot3 (rs ⟨{a_g}, by omega⟩) (rs ⟨{b_g}, by omega⟩) (rs ⟨{c_g}, by omega⟩) = true

private theorem rxStateOneHot_step_cone ({oh_param_sig} : Bool)
    (h_oh : oneHot3 s{a_g} s{b_g} s{c_g} = true) :
    oneHot3 {oh_calls[0]} {oh_calls[1]} {oh_calls[2]} = true := by
  bv_decide

theorem rxStateOneHot_preserved_raw (rs : RtlState) (inp : ChipInput) (h_oh : rxStateOneHot rs) :
    oneHot3 (rtlFlop_{a_t} rs inp) (rtlFlop_{b_t} rs inp) (rtlFlop_{c_t} rs inp) = true :=
  rxStateOneHot_step_cone {oh_raw_args}

end ProtoSeqGL.RxInvariant
"""
    (OUT_DIR / "RxInvariant.lean").write_text(rx_inv_lean, encoding="utf-8")

    # 4. Emit FullChipRefinement.lean composing all shards!
    imports = "\n".join(f"import ProtoSeqGL.Shard{s:02d}" for s in range(NUM_SHARDS))
    opens = "\n".join(f"open ProtoSeqGL.Shard{s:02d}" for s in range(NUM_SHARDS))

    gate_step_items = [f"gateFlop_{ti} gs inp" for ti in range(n_gate)]
    rtl_step_items = [
        f"rtlFlop_{gate_index[gi]} rs inp"
        for gi in range(n_gold)
    ]
    gate_out_items = [f"gateOut_{oi} gs inp" for oi in range(n_out)]
    rtl_out_items = [f"rtlOut_{oi} rs inp" for oi in range(n_out)]

    step_proof_tactics = [
        (f"exact flop_{ti}_refines rs inp h_oh" if ti in rx_bit_cnt_gate else f"exact flop_{ti}_refines rs inp")
        for ti in range(n_gate)
    ]
    out_proof_tactics = [f"exact out_{oi}_refines rs inp" for oi in range(n_out)]

    routed_step_body = emit_binary_expr("i.val", gate_step_items, 0, n_gate, "  ")
    rtl_step_body = emit_binary_expr("j.val", rtl_step_items, 0, n_gold, "  ")
    routed_out_body = emit_binary_expr("o.val", gate_out_items, 0, n_out, "  ")
    rtl_out_body = emit_binary_expr("o.val", rtl_out_items, 0, n_out, "  ")
    step_proof_body = emit_binary_proof("i", step_proof_tactics, 0, n_gate, "  ")
    out_proof_body = emit_binary_proof("o", out_proof_tactics, 0, n_out, "  ")

    full_chip = f"""import ProtoSeqGL.Sg13Cells
import ProtoSeqGL.ChipTypes
import ProtoSeqGL.RxInvariant
{imports}

/-!
# Full-Chip Post-P&R `4×4` IHP `sg13cmos5l` Routed Netlist Refinement Theorem

Unifies all `{NUM_SHARDS}` parallel cone-verification shards (`{n_gate}` routed
`sg13cmos5l_dfrbpq_1` flip-flops + `{n_out}` Tiny Tapeout & `RM_IHPSG13_1P_256x64`
SRAM boundary outputs, covering all `17,678` functional `sg13cmos5l_*` standard cells
in `tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v`) into a single machine-checked
full-chip lockstep refinement theorem in Lean 4:

- **`full_chip_routed_refines_rtl_step`**: One-cycle lockstep state & output equivalence
  across all `{n_gate}` routed flip-flops and all `{n_out}` chip/SRAM boundary outputs.
- **`full_chip_routed_refines_rtl_forever`**: Unbounded induction (`∀ k : ℕ`) proving
  that for every cycle `k` and every arbitrary input/SRAM schedule, the `4×4` routed
  `sg13cmos5l` silicon matches the frozen Gate `G1` RTL bit-for-bit on every flip-flop
  and every observable pin.
-/

namespace ProtoSeqGL.FullChipRefinement

set_option maxRecDepth 8192
set_option maxHeartbeats 8000000
set_option linter.unusedVariables false

open ProtoSeqGL.Sg13Cells
open ProtoSeqGL.ChipTypes
open ProtoSeqGL.RxInvariant
{opens}

/-- Full-chip one-cycle state transition of the `4×4` routed `sg13cmos5l` netlist (`{n_gate}` FFs). -/
def routedStep (gs : GateState) (inp : ChipInput) : GateState := fun i =>
  {routed_step_body}

/-- Full-chip one-cycle state transition of the frozen Gate `G1` RTL (`{n_gold}` FFs). -/
def rtlStep (rs : RtlState) (inp : ChipInput) : RtlState := fun j =>
  {rtl_step_body}

/-- Full-chip combinational outputs of the `4×4` routed `sg13cmos5l` netlist (`{n_out}` bits). -/
def routedOut (gs : GateState) (inp : ChipInput) : ChipOutput := fun o =>
  {routed_out_body}

/-- Full-chip combinational outputs of the frozen Gate `G1` RTL (`{n_out}` bits). -/
def rtlOut (rs : RtlState) (inp : ChipInput) : ChipOutput := fun o =>
  {rtl_out_body}

/-- **Full-Chip One-Cycle State Refinement Theorem (`{n_gate}` Routed `sg13cmos5l` Flip-Flops):** -/
theorem full_chip_routed_refines_rtl_step (rs : RtlState) (inp : ChipInput) (h_oh : rxStateOneHot rs) :
    routedStep (refineState rs) inp = refineState (rtlStep rs inp) := by
  funext ⟨i, hi⟩
  simp only [routedStep, refineState]
{step_proof_body}

/-- **Full-Chip Output Refinement Theorem (`{n_out}` Tiny Tapeout & SRAM Boundary Bits):** -/
theorem full_chip_routed_refines_rtl_out (rs : RtlState) (inp : ChipInput) :
    routedOut (refineState rs) inp = rtlOut rs inp := by
  funext ⟨o, ho⟩
  simp only [routedOut, rtlOut]
{out_proof_body}

/-- Iterated `k`-cycle execution of the `4×4` routed `sg13cmos5l` netlist. -/
def routedRun (gs0 : GateState) (env : Nat → ChipInput) : Nat → GateState
  | 0 => gs0
  | k + 1 => routedStep (routedRun gs0 env k) (env k)

/-- Iterated `k`-cycle execution of the frozen Gate `G1` RTL. -/
def rtlRun (rs0 : RtlState) (env : Nat → ChipInput) : Nat → RtlState
  | 0 => rs0
  | k + 1 => rtlStep (rtlRun rs0 env k) (env k)

theorem rxStateOneHot_preserved (rs : RtlState) (inp : ChipInput) (h_oh : rxStateOneHot rs) :
    rxStateOneHot (rtlStep rs inp) :=
  rxStateOneHot_preserved_raw rs inp h_oh

/-- **Unbounded Full-Chip Lockstep Refinement Theorem (`∀ k : ℕ`):**
    For every cycle `k : ℕ`, every initial RTL state `rs0` satisfying `rxStateOneHot rs0`,
    and every arbitrary input & SRAM `A_DOUT` schedule `env : ℕ → ChipInput`:
    1. All `{n_gate}` routed `sg13cmos5l_dfrbpq_1` flip-flops track `refineState (rtlRun rs0 env k)`.
    2. All `{n_out}` Tiny Tapeout pins (`uo_out`, `uio_out`, `uio_oe`) and SRAM macro
       ports (`A_ADDR`, `A_DIN`, `A_BM`, `A_MEN`, `A_WEN`, `A_REN`, ...) match bit-for-bit. -/
theorem full_chip_routed_refines_rtl_forever
    (rs0 : RtlState) (h_oh0 : rxStateOneHot rs0) (env : Nat → ChipInput) (k : Nat) :
    rxStateOneHot (rtlRun rs0 env k) ∧
    routedRun (refineState rs0) env k = refineState (rtlRun rs0 env k) ∧
    routedOut (routedRun (refineState rs0) env k) (env k) = rtlOut (rtlRun rs0 env k) (env k) := by
  have hboth : ∀ n, rxStateOneHot (rtlRun rs0 env n) ∧
      routedRun (refineState rs0) env n = refineState (rtlRun rs0 env n) := by
    intro n
    induction n with
    | zero => exact ⟨h_oh0, rfl⟩
    | succ m ih =>
        refine ⟨rxStateOneHot_preserved (rtlRun rs0 env m) (env m) ih.1, ?_⟩
        simp only [routedRun, rtlRun, ih.2]
        exact full_chip_routed_refines_rtl_step (rtlRun rs0 env m) (env m) ih.1
  have hk := hboth k
  refine ⟨hk.1, hk.2, ?_⟩
  rw [hk.2]
  exact full_chip_routed_refines_rtl_out (rtlRun rs0 env k) (env k)

end ProtoSeqGL.FullChipRefinement
"""
    (OUT_DIR / "FullChipRefinement.lean").write_text(full_chip, encoding="utf-8")

    # 4. Root library file ProtoSeqGL.lean
    root_lean = """import ProtoSeqGL.Sg13Cells
import ProtoSeqGL.ChipTypes
import ProtoSeqGL.FullChipRefinement
"""
    if (REPO_ROOT / "formal/lean-gl/ProtoSeqGL.lean").read_text(encoding="utf-8") != root_lean:
        raise ValueError("ProtoSeqGL.lean must import the full-chip proof")
    print(f"Done! Generated {NUM_SHARDS} shards + FullChipRefinement.lean in {OUT_DIR.relative_to(REPO_ROOT)}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
