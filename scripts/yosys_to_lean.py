#!/usr/bin/env python3
"""Strict Axilicon-style Yosys JSON -> Lean 4 netlist compiler for ProtoSeq.

Synthesizes selected frozen Gate G1 SystemVerilog modules through Yosys
(`prep -top <mod>; opt_clean; write_json`) and translates each netlist into a
pure-kernel executable Lean 4 model in `formal/lean/ProtoSeq/RtlNetlist.lean`.

Strict semantics (inspired by Axilicon, arXiv:2612.18767):
  - Exactly one fixed Lean 4 rule per Yosys RTLIL cell (`ProtoSeq.YosysCell`).
  - Any unrecognized cell type is rejected immediately (never approximated).
  - Any Yosys `"x"` or `"z"` constant bit becomes an explicit unconstrained free
    input (`BitVec 1`) in the generated Lean module.
  - Zero edits to `rtl/` (`git diff 18493a2 HEAD -- rtl/` stays empty).

Usage:
  python3 scripts/yosys_to_lean.py          # regenerate formal/lean/ProtoSeq/RtlNetlist.lean
  python3 scripts/yosys_to_lean.py --check  # verify committed RtlNetlist.lean matches Yosys(rtl/)
"""

from __future__ import annotations

import argparse
import difflib
import hashlib
import json
import re
import subprocess
import sys
import tempfile
from collections import defaultdict, deque
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT_PATH = REPO_ROOT / "formal/lean/ProtoSeq/RtlNetlist.lean"

TARGETS = [
    ("rtl/sbb05_time/sbb05_frac_baud.sv", "sbb05_frac_baud"),
    ("rtl/sbb03_seq/sbb03_loop_engine.sv", "sbb03_loop_engine"),
    ("rtl/sbb03_seq/sbb03_pc_gen.sv", "sbb03_pc_gen"),
]

SUPPORTED_COMB = {
    "$add", "$sub", "$and", "$or", "$xor", "$not",
    "$eq", "$ne", "$reduce_bool", "$reduce_or",
    "$logic_not", "$logic_and", "$logic_or",
    "$mux", "$pmux",
}
SUPPORTED_SEQ = {"$dff", "$adff"}
SUPPORTED_ALL = SUPPORTED_COMB | SUPPORTED_SEQ


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def parse_param_int(val: str | int) -> int:
    if isinstance(val, int):
        return val
    s = str(val).strip()
    if all(c in "01" for c in s) and len(s) > 0:
        return int(s, 2)
    return int(s, 0)


def sanitize_ident(name: str) -> str:
    s = name.lstrip("\\").lstrip("$")
    s = re.sub(r"[^A-Za-z0-9_]", "_", s)
    if not s or s[0].isdigit():
        s = "n_" + s
    if s in {"end", "in", "let", "def", "match", "where", "if", "then", "else", "type", "open"}:
        s = s + "_sig"
    return s


def camel_case(name: str) -> str:
    return "".join(part.capitalize() for part in name.split("_"))


def run_yosys_json(sv_rel: str, top: str) -> dict:
    with tempfile.TemporaryDirectory(prefix="yosys_lean_") as td:
        out_json = Path(td) / f"{top}.json"
        cmd = [
            "yosys", "-q", "-p",
            f"read_verilog -sv -Irtl/include rtl/include/proto_pkg.sv {sv_rel}; "
            f"prep -top {top}; opt_clean; write_json {out_json}",
        ]
        res = subprocess.run(cmd, cwd=REPO_ROOT, capture_output=True, text=True)
        if res.returncode != 0:
            raise RuntimeError(f"Yosys failed on {top}:\n{res.stderr}\n{res.stdout}")
        data = json.loads(out_json.read_text(encoding="utf-8"))
        return data["modules"][top]


def compile_module(sv_rel: str, top: str) -> str:
    mod = run_yosys_json(sv_rel, top)
    ports = mod["ports"]
    cells = mod["cells"]
    netnames = mod.get("netnames", {})

    # Strict cell check (Axilicon discipline: reject any unsupported cell)
    for cname, cell in sorted(cells.items()):
        ctype = cell["type"]
        if ctype not in SUPPORTED_ALL:
            raise ValueError(f"{top}: unsupported Yosys cell '{ctype}' ({cname})")

    # Map every bit id -> source expression (port input, register Q, or comb cell Y)
    bit_source: dict[int, tuple[str, int]] = {}  # bit_id -> (expr_name, bit_idx_in_expr)
    expr_width: dict[str, int] = {}

    # 1. Inputs (exclude clk — single-clock synchronous step semantics)
    input_ports: list[tuple[str, int, list[int | str]]] = []
    output_ports: list[tuple[str, int, list[int | str]]] = []
    for pname, pinfo in ports.items():
        bits = pinfo["bits"]
        direction = pinfo["direction"]
        if direction == "input":
            if pname == "clk":
                continue
            ident = sanitize_ident(pname)
            input_ports.append((ident, len(bits), bits))
            expr_width[f"inp.{ident}"] = len(bits)
            for idx, b in enumerate(bits):
                if isinstance(b, int):
                    bit_source[b] = (f"inp.{ident}", idx)
        elif direction == "output":
            ident = sanitize_ident(pname)
            output_ports.append((ident, len(bits), bits))
        else:
            raise ValueError(f"{top}: unsupported port direction '{direction}' on {pname}")

    # Build nice register names from netnames (matching Q bit vectors)
    bits_to_netname: dict[tuple[int | str, ...], str] = {}
    for nname, ninfo in netnames.items():
        if ninfo.get("hide_name", 0) == 0:
            bits_to_netname[tuple(ninfo["bits"])] = sanitize_ident(nname)

    # 2. Sequential state registers ($dff / $adff)
    seq_cells: list[tuple[str, str, dict]] = []  # (reg_ident, cell_name, cell_dict)
    used_reg_names: set[str] = set()
    for cname, cell in sorted(cells.items()):
        if cell["type"] in SUPPORTED_SEQ:
            q_bits = cell["connections"]["Q"]
            rname = bits_to_netname.get(tuple(q_bits))
            if not rname:
                rname = sanitize_ident(cname)
            base = rname
            k = 1
            while rname in used_reg_names:
                rname = f"{base}_{k}"
                k += 1
            used_reg_names.add(rname)
            seq_cells.append((rname, cname, cell))
            expr_width[f"st.{rname}"] = len(q_bits)
            for idx, b in enumerate(q_bits):
                if isinstance(b, int):
                    bit_source[b] = (f"st.{rname}", idx)

    # Sort state registers deterministically by name
    seq_cells.sort(key=lambda x: x[0])

    # 3. Combinational cells & topological sort
    comb_cells: dict[str, dict] = {
        cname: cell for cname, cell in sorted(cells.items()) if cell["type"] in SUPPORTED_COMB
    }
    bit_to_comb_cell: dict[int, str] = {}
    comb_var_name: dict[str, str] = {}
    for idx, (cname, cell) in enumerate(comb_cells.items()):
        vname = f"c_{idx}"
        comb_var_name[cname] = vname
        y_bits = cell["connections"]["Y"]
        expr_width[vname] = len(y_bits)
        for b_idx, b in enumerate(y_bits):
            if isinstance(b, int):
                bit_to_comb_cell[b] = cname
                bit_source[b] = (vname, b_idx)

    # Dependencies among combinational cells
    in_deg: dict[str, int] = {cname: 0 for cname in comb_cells}
    adj: dict[str, list[str]] = defaultdict(list)
    for cname, cell in comb_cells.items():
        deps: set[str] = set()
        for port_name, bits in cell["connections"].items():
            if port_name == "Y":
                continue
            for b in bits:
                if isinstance(b, int) and b in bit_to_comb_cell:
                    src = bit_to_comb_cell[b]
                    if src != cname:
                        deps.add(src)
        in_deg[cname] = len(deps)
        for src in deps:
            adj[src].append(cname)

    q = deque(sorted(c for c, d in in_deg.items() if d == 0))
    topo: list[str] = []
    while q:
        u = q.popleft()
        topo.append(u)
        for v in sorted(adj[u]):
            in_deg[v] -= 1
            if in_deg[v] == 0:
                q.append(v)
    if len(topo) != len(comb_cells):
        raise RuntimeError(f"{top}: combinational cycle detected in Yosys netlist")

    # Track any Yosys 'x'/'z' constant bits as unconstrained free inputs
    free_x_vars: list[str] = []

    def emit_bits(bits: list[int | str]) -> str:
        """Emit a Lean BitVec expression for a Yosys bit-list (LSB-first)."""
        w = len(bits)
        if w == 0:
            return "0#0"
        # Fast path: all constant 0/1
        if all(b in ("0", "1") for b in bits):
            val = sum((1 << i) for i, b in enumerate(bits) if b == "1")
            return f"{val}#{w}"
        # Fast path: contiguous slice of a single source expression
        if all(isinstance(b, int) for b in bits):
            srcs = [bit_source[b] for b in bits]  # type: ignore[index]
            first_expr, first_idx = srcs[0]
            if all(e == first_expr and idx == first_idx + i for i, (e, idx) in enumerate(srcs)):
                if first_idx == 0 and expr_width[first_expr] == w:
                    return first_expr
                return f"(ySlice {first_expr} {first_idx} {w})"
        # General path: group contiguous runs (MSB-first for BitVec.append `++`)
        runs: list[str] = []
        i = 0
        while i < w:
            b = bits[i]
            if b in ("0", "1"):
                j = i
                val = 0
                while j < w and bits[j] in ("0", "1"):
                    if bits[j] == "1":
                        val |= 1 << (j - i)
                    j += 1
                runs.append(f"{val}#{j - i}")
                i = j
            elif b in ("x", "z"):
                xname = f"freeX_{len(free_x_vars)}"
                free_x_vars.append(xname)
                runs.append(f"inp.{xname}")
                i += 1
            elif isinstance(b, int):
                e0, idx0 = bit_source[b]
                j = i + 1
                while j < w and isinstance(bits[j], int):
                    ej, idxj = bit_source[bits[j]]  # type: ignore[index]
                    if ej == e0 and idxj == idx0 + (j - i):
                        j += 1
                    else:
                        break
                run_w = j - i
                if idx0 == 0 and expr_width[e0] == run_w:
                    runs.append(e0)
                elif run_w == 1:
                    runs.append(f"(yBit {e0} {idx0})")
                else:
                    runs.append(f"(ySlice {e0} {idx0} {run_w})")
                i = j
            else:
                raise ValueError(f"{top}: unexpected bit value {b!r}")
        # In Lean, `a ++ b` puts `a` in the MSBs and `b` in the LSBs
        runs.reverse()
        if len(runs) == 1:
            return runs[0]
        return "(" + " ++ ".join(runs) + ")"

    def emit_comb_rhs(cell: dict) -> str:
        ctype = cell["type"]
        params = cell.get("parameters", {})
        conns = cell["connections"]
        wy = len(conns["Y"])
        a_s = "true" if parse_param_int(params.get("A_SIGNED", 0)) else "false"
        b_s = "true" if parse_param_int(params.get("B_SIGNED", 0)) else "false"

        if ctype == "$add":
            return f"yAdd {emit_bits(conns['A'])} {emit_bits(conns['B'])} {a_s} {b_s} {wy}"
        if ctype == "$sub":
            return f"ySub {emit_bits(conns['A'])} {emit_bits(conns['B'])} {a_s} {b_s} {wy}"
        if ctype == "$and":
            return f"yAnd {emit_bits(conns['A'])} {emit_bits(conns['B'])} {a_s} {b_s} {wy}"
        if ctype == "$or":
            return f"yOr {emit_bits(conns['A'])} {emit_bits(conns['B'])} {a_s} {b_s} {wy}"
        if ctype == "$xor":
            return f"yXor {emit_bits(conns['A'])} {emit_bits(conns['B'])} {a_s} {b_s} {wy}"
        if ctype == "$not":
            return f"yNot {emit_bits(conns['A'])} {a_s} {wy}"
        if ctype == "$eq":
            return f"yEq {emit_bits(conns['A'])} {emit_bits(conns['B'])} {a_s} {b_s}"
        if ctype == "$ne":
            return f"yNe {emit_bits(conns['A'])} {emit_bits(conns['B'])} {a_s} {b_s}"
        if ctype == "$reduce_bool":
            return f"yReduceBool {emit_bits(conns['A'])}"
        if ctype == "$reduce_or":
            return f"yReduceOr {emit_bits(conns['A'])}"
        if ctype == "$logic_not":
            return f"yLogicNot {emit_bits(conns['A'])}"
        if ctype == "$logic_and":
            return f"yLogicAnd {emit_bits(conns['A'])} {emit_bits(conns['B'])}"
        if ctype == "$logic_or":
            return f"yLogicOr {emit_bits(conns['A'])} {emit_bits(conns['B'])}"
        if ctype == "$mux":
            return f"yMux {emit_bits(conns['A'])} {emit_bits(conns['B'])} {emit_bits(conns['S'])}"
        if ctype == "$pmux":
            k = len(conns["S"])
            return f"@yPmux {wy} {k} {emit_bits(conns['A'])} {emit_bits(conns['B'])} {emit_bits(conns['S'])}"
        raise ValueError(f"{top}: unhandled comb cell {ctype}")

    # Pre-emit all comb bindings, output exprs, and seq next-state exprs so free_x_vars is complete
    comb_lines: list[str] = []
    for cname in topo:
        vname = comb_var_name[cname]
        w = expr_width[vname]
        rhs = emit_comb_rhs(comb_cells[cname])
        comb_lines.append(f"  let {vname} : BitVec {w} := {rhs}")

    out_fields: list[tuple[str, int, str]] = []
    for oname, ow, obits in output_ports:
        out_fields.append((oname, ow, emit_bits(obits)))

    seq_fields: list[tuple[str, int, str]] = []
    for rname, cname, cell in seq_cells:
        ctype = cell["type"]
        conns = cell["connections"]
        params = cell.get("parameters", {})
        rw = len(conns["Q"])
        d_expr = emit_bits(conns["D"])
        if ctype == "$dff":
            seq_fields.append((rname, rw, f"yDff {d_expr}"))
        elif ctype == "$adff":
            arst_expr = emit_bits(conns["ARST"])
            arst_pol = "true" if parse_param_int(params["ARST_POLARITY"]) else "false"
            arst_val = parse_param_int(params["ARST_VALUE"])
            seq_fields.append((rname, rw, f"yAdff {arst_expr} {arst_pol} {arst_val}#{rw} {d_expr}"))
        else:
            raise ValueError(f"{top}: unhandled seq cell {ctype}")

    pascal = camel_case(top)
    sv_sha = sha256_file(REPO_ROOT / sv_rel)

    lines: list[str] = []
    lines.append(f"-- ============================================================================")
    lines.append(f"-- Module: `{top}` (from `{sv_rel}`, SHA-256 `{sv_sha[:16]}...`)")
    lines.append(f"-- Yosys cells: {len(cells)} total ({len(comb_cells)} comb + {len(seq_cells)} seq, {len(free_x_vars)} free X bits)")
    lines.append(f"-- ============================================================================")
    lines.append("")

    # Input structure
    lines.append(f"structure {pascal}Input where")
    for iname, iw, _ in input_ports:
        lines.append(f"  {iname} : BitVec {iw}")
    for xname in free_x_vars:
        lines.append(f"  {xname} : BitVec 1")
    lines.append("  deriving DecidableEq, Repr")
    lines.append("")

    # State structure
    lines.append(f"structure {pascal}State where")
    for rname, rw, _ in seq_fields:
        lines.append(f"  {rname} : BitVec {rw}")
    lines.append("  deriving DecidableEq, Repr")
    lines.append("")

    # Output structure
    lines.append(f"structure {pascal}Output where")
    for oname, ow, _ in out_fields:
        lines.append(f"  {oname} : BitVec {ow}")
    lines.append("  deriving DecidableEq, Repr")
    lines.append("")

    # Combined eval function returning (nextState, outputs)
    lines.append(f"def {top}_eval (st : {pascal}State) (inp : {pascal}Input) : {pascal}State × {pascal}Output :=")
    lines.extend(comb_lines)
    lines.append("  let nextSt : " + f"{pascal}State := {{")
    for rname, _, rexpr in seq_fields:
        lines.append(f"    {rname} := {rexpr}")
    lines.append("  }")
    lines.append("  let out : " + f"{pascal}Output := {{")
    for oname, _, oexpr in out_fields:
        lines.append(f"    {oname} := {oexpr}")
    lines.append("  }")
    lines.append("  (nextSt, out)")
    lines.append("")
    lines.append(f"@[inline] def {top}_step (st : {pascal}State) (inp : {pascal}Input) : {pascal}State :=")
    lines.append(f"  ({top}_eval st inp).1")
    lines.append("")
    lines.append(f"@[inline] def {top}_out (st : {pascal}State) (inp : {pascal}Input) : {pascal}Output :=")
    lines.append(f"  ({top}_eval st inp).2")
    lines.append("")
    return "\n".join(lines)


def generate_all() -> str:
    header = """import ProtoSeq.YosysCell

/-!
# Auto-Generated Yosys RTLIL Netlist Models in Lean 4 (DO NOT EDIT BY HAND)

Generated directly from the frozen Gate `G1` (`18493a2`) SystemVerilog RTL by
`scripts/yosys_to_lean.py` using Yosys (`prep -top <mod>; opt_clean; write_json`).

Every Yosys primitive cell is lowered using one fixed rule in `ProtoSeq.YosysCell`;
unrecognized cells are rejected, and undefined (`x`/`z`) bits become free inputs.
-/

namespace ProtoSeq.RtlNetlist

open ProtoSeq.YosysCell

"""
    body = "\n".join(compile_module(sv_rel, top) for sv_rel, top in TARGETS)
    footer = "end ProtoSeq.RtlNetlist\n"
    return header + body + footer


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--check", action="store_true", help="Verify committed RtlNetlist.lean matches Yosys(rtl/)")
    args = ap.parse_args()

    rendered = generate_all()
    if args.check:
        if not OUT_PATH.exists():
            print(f"ERROR: {OUT_PATH} missing. Run python3 scripts/yosys_to_lean.py", file=sys.stderr)
            return 1
        current = OUT_PATH.read_text(encoding="utf-8")
        if current != rendered:
            diff = difflib.unified_diff(
                current.splitlines(keepends=True),
                rendered.splitlines(keepends=True),
                fromfile=str(OUT_PATH),
                tofile="generated",
            )
            sys.stderr.writelines(list(diff)[:80])
            print("ERROR: formal/lean/ProtoSeq/RtlNetlist.lean is out of sync with Yosys(rtl/).", file=sys.stderr)
            return 1
        print("OK: formal/lean/ProtoSeq/RtlNetlist.lean matches Yosys-compiled frozen Gate G1 Verilog RTL.")
        return 0

    OUT_PATH.write_text(rendered, encoding="utf-8")
    print(f"Wrote {OUT_PATH.relative_to(REPO_ROOT)} ({len(rendered):,} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
