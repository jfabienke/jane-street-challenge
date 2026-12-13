#!/usr/bin/env python3
"""
scripts/gen_lean_artifacts.py
Generates single-source Lean 4 specification and microcode corpus artifacts from:
  - spec/isa_csr.toml                     -> formal/lean/ProtoSeq/IsaSpec.lean
  - compiler/proto-dsl/lib/timing_cert.ml
    + compiler/proto-asm/examples/*.hex   -> formal/lean/ProtoSeq/HexCorpus.lean

The emitted inductive reachability & backward-potential WCET witnesses in
HexCorpus.lean are UNTRUSTED hints checked strictly inside Lean 4's kernel
(via `decide`, zero `native_decide`, zero `sorry`) by ProtoSeq/Sbb03Cert.lean
and ProtoSeq/VerifyCorpus.lean.

Usage:
  python3 scripts/gen_lean_artifacts.py          # Regenerate both Lean files
  python3 scripts/gen_lean_artifacts.py --check  # Fail if either file is stale
"""
from __future__ import annotations

import argparse
import hashlib
import pathlib
import re
import sys
import tomllib

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
SPEC_PATH = REPO_ROOT / "spec" / "isa_csr.toml"
TIMING_CERT_PATH = REPO_ROOT / "compiler" / "proto-dsl" / "lib" / "timing_cert.ml"
OUT_ISA = REPO_ROOT / "formal" / "lean" / "ProtoSeq" / "IsaSpec.lean"
OUT_CORPUS = REPO_ROOT / "formal" / "lean" / "ProtoSeq" / "HexCorpus.lean"


def build_isa_spec(spec: dict) -> str:
    meta = spec["meta"]
    uc = spec["microcode"]
    csrs = spec["csr"]

    lines: list[str] = [
        "/-!",
        "  AUTO-GENERATED FILE — DO NOT HAND EDIT.",
        f"  Source: `spec/isa_csr.toml` (release {meta['release']})",
        "  Generator: `scripts/gen_lean_artifacts.py`",
        "  Check: `python3 scripts/gen_lean_artifacts.py --check`",
        "-/",
        "",
        "namespace ProtoSeq.IsaSpec",
        "",
        f"def microcodeWidth : Nat := {uc['width']}",
        "",
        "-- Bit positions of the 64-bit horizontal VLIW word [63:0]",
        f"def immMsb : Nat := {uc['imm_msb']}",
        f"def immLsb : Nat := {uc['imm_lsb']}",
        f"def immDestMsb : Nat := {uc['imm_dest_msb']}",
        f"def immDestLsb : Nat := {uc['imm_dest_lsb']}",
        "",
        f"def shiftDirBit : Nat := {uc['sbb01']['shift_dir_bit']['bit']}",
        f"def shiftEnBit : Nat := {uc['sbb01']['shift_en_bit']['bit']}",
        f"def shiftAmtMsb : Nat := {uc['sbb01']['shift_amt_msb']['bit']}",
        f"def shiftAmtLsb : Nat := {uc['sbb01']['shift_amt_lsb']['bit']}",
        f"def shiftLoadBit : Nat := {uc['sbb01']['shift_load_bit']['bit']}",
        f"def crcEnBit : Nat := {uc['sbb01']['crc_en_bit']['bit']}",
        f"def crcResetBit : Nat := {uc['sbb01']['crc_reset_bit']['bit']}",
        "",
        f"def lineModEnBit : Nat := {uc['sbb02']['line_mod_en_bit']['bit']}",
        f"def stuffEnBit : Nat := {uc['sbb02']['stuff_en_bit']['bit']}",
        f"def stuffErrClrBit : Nat := {uc['sbb02']['stuff_err_clr_bit']['bit']}",
        "",
        f"def nextAddrMsb : Nat := {uc['sbb03']['next_addr_msb']}",
        f"def nextAddrLsb : Nat := {uc['sbb03']['next_addr_lsb']}",
        f"def condCodeMsb : Nat := {uc['sbb03']['cond_code_msb']}",
        f"def condCodeLsb : Nat := {uc['sbb03']['cond_code_lsb']}",
        f"def loopCtrlMsb : Nat := {uc['sbb03']['loop_ctrl_msb']}",
        f"def loopCtrlLsb : Nat := {uc['sbb03']['loop_ctrl_lsb']}",
        f"def branchTargetMsb : Nat := {uc['branch_target']['msb']}",
        f"def branchTargetLsb : Nat := {uc['branch_target']['lsb']}",
        "",
        f"def pinOutMsb : Nat := {uc['sbb04']['pin_out_msb']}",
        f"def pinOutLsb : Nat := {uc['sbb04']['pin_out_lsb']}",
        f"def pinOeMsb : Nat := {uc['sbb04']['pin_oe_msb']}",
        f"def pinOeLsb : Nat := {uc['sbb04']['pin_oe_lsb']}",
        "",
        f"def timerStartBit : Nat := {uc['sbb05']['timer_start_bit']}",
        f"def timerSelBit : Nat := {uc['sbb05']['timer_sel_bit']}",
        f"def timerModeMsb : Nat := {uc['sbb05']['timer_mode_msb']}",
        f"def timerModeLsb : Nat := {uc['sbb05']['timer_mode_lsb']}",
        f"def paceWaitBit : Nat := {uc['sbb05']['pace_wait_bit']}",
        "",
        f"def txFifoPopBit : Nat := {uc['sbb06']['tx_fifo_pop_bit']['bit']}",
        f"def rxFifoPushBit : Nat := {uc['sbb06']['rx_fifo_push_bit']['bit']}",
        f"def rxSrcSelBit : Nat := {uc['sbb06']['rx_src_sel_bit']['bit']}",
        "",
        f"def dmaReqTrigBit : Nat := {uc['sbb07']['dma_req_trig_bit']['bit']}",
        f"def irqAssertBit : Nat := {uc['sbb07']['irq_assert_bit']['bit']}",
        f"def csrStrobeBit : Nat := {uc['sbb07']['csr_strobe_bit']['bit']}",
        f"def csrAddrMsb : Nat := {uc['sbb07']['csr_addr_msb']}",
        f"def csrAddrLsb : Nat := {uc['sbb07']['csr_addr_lsb']}",
        "",
        "-- Enum encodings from spec/isa_csr.toml",
    ]

    for tbl_name, prefix in [
        ("imm_dest", "immDest"),
        ("next_addr_sel", "next"),
        ("loop_ctrl", "loop"),
        ("cond_code", "cond"),
        ("timer_mode", "timerMode"),
    ]:
        for _k, v in uc[tbl_name].items():
            lines.append(f"def {prefix}{v['name']} : Nat := {v['value']}")
        lines.append("")

    lines.append("-- Canonical list of all microcode bitfield slices (name, msb, lsb)")
    lines.append("def vliwFieldSlices : List (String × Nat × Nat) := [")
    slices = [
        ("imm", "immMsb", "immLsb"),
        ("imm_dest", "immDestMsb", "immDestLsb"),
        ("shift_dir", "shiftDirBit", "shiftDirBit"),
        ("shift_en", "shiftEnBit", "shiftEnBit"),
        ("shift_amt", "shiftAmtMsb", "shiftAmtLsb"),
        ("shift_load", "shiftLoadBit", "shiftLoadBit"),
        ("crc_en", "crcEnBit", "crcEnBit"),
        ("crc_reset", "crcResetBit", "crcResetBit"),
        ("line_mod_en", "lineModEnBit", "lineModEnBit"),
        ("stuff_en", "stuffEnBit", "stuffEnBit"),
        ("stuff_err_clr", "stuffErrClrBit", "stuffErrClrBit"),
        ("next_addr_sel", "nextAddrMsb", "nextAddrLsb"),
        ("cond_code", "condCodeMsb", "condCodeLsb"),
        ("loop_ctrl", "loopCtrlMsb", "loopCtrlLsb"),
        ("branch_target", "branchTargetMsb", "branchTargetLsb"),
        ("pin_out", "pinOutMsb", "pinOutLsb"),
        ("pin_oe", "pinOeMsb", "pinOeLsb"),
        ("timer_start", "timerStartBit", "timerStartBit"),
        ("timer_sel", "timerSelBit", "timerSelBit"),
        ("timer_mode", "timerModeMsb", "timerModeLsb"),
        ("pace_wait", "paceWaitBit", "paceWaitBit"),
        ("tx_fifo_pop", "txFifoPopBit", "txFifoPopBit"),
        ("rx_fifo_push", "rxFifoPushBit", "rxFifoPushBit"),
        ("rx_src_sel", "rxSrcSelBit", "rxSrcSelBit"),
        ("dma_req_trig", "dmaReqTrigBit", "dmaReqTrigBit"),
        ("irq_assert", "irqAssertBit", "irqAssertBit"),
        ("csr_strobe", "csrStrobeBit", "csrStrobeBit"),
        ("csr_addr", "csrAddrMsb", "csrAddrLsb"),
    ]
    for i, (nm, msb, lsb) in enumerate(slices):
        comma = "," if i + 1 < len(slices) else ""
        lines.append(f'  ("{nm}", {msb}, {lsb}){comma}')
    lines.append("]")
    lines.append("")

    lines.append("-- Flat 128-byte CSR map (name, address) from spec/isa_csr.toml")
    lines.append("def csrMap : List (String × Nat) := [")
    csr_items = list(csrs.items())
    for i, (cname, cval) in enumerate(csr_items):
        comma = "," if i + 1 < len(csr_items) else ""
        lines.append(f'  ("{cname}", 0x{cval["addr"]:02X}){comma}')
    lines.append("]")
    lines.append("")
    lines.append(f"def csrCount : Nat := {len(csr_items)}")
    lines.append("")
    lines.append("end ProtoSeq.IsaSpec")
    lines.append("")
    return "\n".join(lines)


def _decode(pc: int, raw: int) -> dict:
    bits = lambda hi, lo: (raw >> lo) & ((1 << (hi - lo + 1)) - 1)
    bit = lambda i: ((raw >> i) & 1) == 1
    boff = bits(31, 26)
    if boff >= 32:
        boff -= 64
    return {
        "pc": pc,
        "imm": bits(63, 56),
        "imm_dest": bits(55, 54),
        "next_sel": bits(40, 38),
        "cond": bits(37, 34),
        "loop_ctrl": bits(33, 32),
        "boff": boff,
        "t_start": bit(17),
        "t_sel": bits(16, 16),
        "t_mode": bits(15, 14),
        "pace_wait": bit(13),
        "csr_strobe": bit(7),
        "csr_addr": bits(6, 0),
    }


def _is_loop_br(i: dict) -> bool:
    return i["loop_ctrl"] == 2


def _is_uc_br(i: dict) -> bool:
    return i["next_sel"] not in (0, 5)


def _is_any_br(i: dict) -> bool:
    return _is_loop_br(i) or _is_uc_br(i)


def _is_uncond(i: dict) -> bool:
    return (not _is_loop_br(i)) and _is_uc_br(i) and i["cond"] == 0


def _is_wait_cond(i: dict) -> bool:
    return i["next_sel"] == 5


def _is_halt_wr(i: dict) -> bool:
    return i["csr_strobe"] and i["csr_addr"] == 0 and i["imm_dest"] == 3 and i["imm"] == 0


def _br_tgt(i: dict) -> int | None:
    if _is_loop_br(i):
        return (i["pc"] + i["boff"]) & 0xFF
    if i["next_sel"] in (1, 3):
        return (i["pc"] + i["boff"]) & 0xFF
    if i["next_sel"] == 2:
        return (i["imm"] if i["imm_dest"] == 2 else 0) & 0xFF
    return None


def _is_halt_spin(i: dict) -> bool:
    return _is_uncond(i) and _br_tgt(i) == i["pc"]


def _is_async_cond(c: int) -> bool:
    return c in (1, 2, 3, 4, 6, 7, 8, 9, 12, 13, 14, 15)


def _is_async_backedge(i: dict) -> bool:
    t = _br_tgt(i)
    return _is_uc_br(i) and i["cond"] != 0 and _is_async_cond(i["cond"]) and t is not None and t <= i["pc"]


def _is_fifo_drain_hdr(prog: list[dict], i: dict) -> bool:
    if not (_is_uc_br(i) and i["cond"] == 6):
        return False
    for k in range(i["pc"] + 1, min(len(prog), i["pc"] + 7)):
        if _is_uncond(prog[k]) and _br_tgt(prog[k]) == i["pc"]:
            return True
    return False


def _is_barrier(prog: list[dict], t_sel: int, pc: int, is_dly: bool) -> bool:
    ins = prog[pc]
    if ins["pace_wait"] and ins["t_sel"] != t_sel:
        return True
    if _is_wait_cond(ins) or _is_halt_wr(ins) or _is_halt_spin(ins):
        return True
    if (not is_dly) and _is_async_backedge(ins):
        return True
    if (not is_dly) and _is_fifo_drain_hdr(prog, ins):
        return True
    if ins["t_start"] and ins["t_sel"] == t_sel and ins["t_mode"] != 3:
        return True
    if (not is_dly) and ins["next_sel"] == 4:
        return True
    return False


def _succs(prog: list[dict], pc: int, is_dly: bool) -> list[tuple[int, bool]]:
    ins = prog[pc]
    if is_dly:
        t = _br_tgt(prog[pc - 1])
        return [(t, False)] if t is not None else []
    if _is_halt_wr(ins):
        return []
    if _is_uncond(ins):
        if ins["next_sel"] == 4:
            return []
        return [(pc + 1, True)]
    if _is_any_br(ins):
        if ins["next_sel"] == 4:
            return [(pc + 1, False)]
        return [(pc + 1, True), (pc + 1, False)]
    return [(pc + 1, False)]


def compute_witness(words: list[int], budget: int) -> dict:
    n = len(words)
    prog = [_decode(pc, w) for pc, w in enumerate(words)]
    reach = [False] * (2 * n)
    reach[0] = True
    changed = True
    while changed:
        changed = False
        for idx in range(2 * n):
            if not reach[idx]:
                continue
            for vpc, vdly in _succs(prog, idx // 2, (idx % 2) == 1):
                vidx = 2 * vpc + (1 if vdly else 0)
                if not reach[vidx]:
                    reach[vidx] = True
                    changed = True

    uses_trap = any(
        reach[2 * pc] and (not _is_loop_br(prog[pc])) and prog[pc]["next_sel"] == 4
        for pc in range(n)
    )

    fwds: list[list[bool]] = []
    rems: list[list[int]] = []
    wcet_per_timer: list[int] = []
    for t_sel in (0, 1):
        fwd = [False] * (2 * n)
        for idx in range(2 * n):
            if not reach[idx]:
                continue
            pc, is_dly = idx // 2, (idx % 2) == 1
            if prog[pc]["pace_wait"] and prog[pc]["t_sel"] == t_sel:
                for vpc, vdly in _succs(prog, pc, is_dly):
                    if not (prog[vpc]["pace_wait"] and prog[vpc]["t_sel"] == t_sel) and not _is_barrier(
                        prog, t_sel, vpc, vdly
                    ):
                        fwd[2 * vpc + (1 if vdly else 0)] = True
        changed = True
        while changed:
            changed = False
            for idx in range(2 * n):
                if not fwd[idx]:
                    continue
                for vpc, vdly in _succs(prog, idx // 2, (idx % 2) == 1):
                    vidx = 2 * vpc + (1 if vdly else 0)
                    if not (prog[vpc]["pace_wait"] and prog[vpc]["t_sel"] == t_sel) and not _is_barrier(
                        prog, t_sel, vpc, vdly
                    ):
                        if not fwd[vidx]:
                            fwd[vidx] = True
                            changed = True

        rem = [0] * (2 * n)
        for _ in range(2 * n + 2):
            changed = False
            for idx in range(2 * n):
                if not fwd[idx]:
                    continue
                need = rem[idx]
                for vpc, vdly in _succs(prog, idx // 2, (idx % 2) == 1):
                    vidx = 2 * vpc + (1 if vdly else 0)
                    if prog[vpc]["pace_wait"] and prog[vpc]["t_sel"] == t_sel:
                        need = max(need, 2)
                    elif fwd[vidx] and rem[vidx] >= 1:
                        need = max(need, rem[vidx] + 1)
                if need > rem[idx]:
                    rem[idx] = need
                    changed = True
            if not changed:
                break
        if changed:
            raise RuntimeError(f"Backward WCET potential did not converge (timer {t_sel})")

        worst = 0
        for idx in range(2 * n):
            if not reach[idx]:
                continue
            pc, is_dly = idx // 2, (idx % 2) == 1
            if prog[pc]["pace_wait"] and prog[pc]["t_sel"] == t_sel:
                for vpc, vdly in _succs(prog, pc, is_dly):
                    vidx = 2 * vpc + (1 if vdly else 0)
                    w = (
                        1
                        if (prog[vpc]["pace_wait"] and prog[vpc]["t_sel"] == t_sel)
                        else (rem[vidx] if fwd[vidx] else 0)
                    )
                    worst = max(worst, w)
        if worst > budget:
            raise RuntimeError(f"WCET {worst} exceeds budget {budget} (timer {t_sel})")
        fwds.append(fwd)
        rems.append(rem)
        wcet_per_timer.append(worst)

    return {
        "reach": reach,
        "fwd0": fwds[0],
        "rem0": rems[0],
        "fwd1": fwds[1],
        "rem1": rems[1],
        "wcet0": wcet_per_timer[0],
        "wcet1": wcet_per_timer[1],
        "uses_trap": uses_trap,
    }


def _pack_bools_nat(bs: list[bool]) -> int:
    acc = 0
    for i, b in enumerate(bs):
        if b:
            acc |= 1 << i
    return acc


def _fmt_hex_words(words: list[int], indent: str = "    ") -> str:
    chunks = []
    for i in range(0, len(words), 4):
        row = ", ".join(f"0x{w:016X}" for w in words[i : i + 4])
        chunks.append(indent + row)
    return "[\n" + ",\n".join(chunks) + "\n  ]"


def _fmt_nat_list(vals: list[int], indent: str = "    ") -> str:
    if not any(vals):
        return "[]"
    # Sparse (index, value) list for tiny kernel footprint!
    pairs = [(i, v) for i, v in enumerate(vals) if v != 0]
    chunks = []
    for i in range(0, len(pairs), 8):
        row = ", ".join(f"({k}, {v})" for k, v in pairs[i : i + 8])
        chunks.append(indent + row)
    return "[\n" + ",\n".join(chunks) + "\n  ]"


def build_hex_corpus() -> tuple[str, int]:
    tc_text = TIMING_CERT_PATH.read_text()
    entries = re.findall(
        r'entry_name\s*=\s*"([^"]+)";\s*rel_hex\s*=\s*"([^"]+)";\s*entry_budget\s*=\s*([0-9_]+);\s*entry_clock_hz\s*=\s*([0-9_]+);',
        tc_text,
    )
    if not entries:
        raise RuntimeError("No entries parsed from timing_cert.ml")

    # Sanity-check against all committed *.hex files on disk
    disk_hex = sorted(
        str(p.relative_to(REPO_ROOT))
        for p in (REPO_ROOT / "compiler" / "proto-asm" / "examples").glob("*.hex")
    )
    reg_hex = sorted(rel for _n, rel, _b, _c in entries)
    if disk_hex != reg_hex:
        raise RuntimeError(f"Mismatch between disk .hex files ({len(disk_hex)}) and timing_cert.ml ({len(reg_hex)})")

    lines: list[str] = [
        "/-!",
        "  AUTO-GENERATED FILE — DO NOT HAND EDIT.",
        "  Sources:",
        "    - `compiler/proto-dsl/lib/timing_cert.ml` (canonical program registry & budgets)",
        f"    - All {len(entries)} committed `compiler/proto-asm/examples/*.hex` 64-bit VLIW images",
        "  Generator: `scripts/gen_lean_artifacts.py`",
        "  Check: `python3 scripts/gen_lean_artifacts.py --check`",
        "",
        "  NOTE: `reachBits`, `fwd0Bits`, `fwd1Bits`, `rem0Pairs`, and `rem1Pairs` are",
        "  UNTRUSTED static analysis witnesses checked strictly inside Lean 4's kernel",
        "  by `ProtoSeq.Sbb03Cert` (via `decide`, with zero `native_decide` and zero `sorry`).",
        "-/",
        "",
        "namespace ProtoSeq.HexCorpus",
        "",
        "structure ProgramWitness where",
        "  reachBits : Nat",
        "  fwd0Bits  : Nat",
        "  rem0Pairs : List (Nat × Nat)",
        "  fwd1Bits  : Nat",
        "  rem1Pairs : List (Nat × Nat)",
        "  deriving Repr",
        "",
        "structure CorpusEntry where",
        "  name        : String",
        "  relPath     : String",
        "  sha256      : String",
        "  budget      : Nat",
        "  clockHz     : Nat",
        "  tightWcet   : Nat",
        "  usesTrapVec : Bool",
        "  words       : List Nat",
        "  witness     : ProgramWitness",
        "  deriving Repr",
        "",
    ]

    entry_idents: list[str] = []
    for name, rel, bud_s, clk_s in entries:
        bud = int(bud_s.replace("_", ""))
        clk = int(clk_s.replace("_", ""))
        raw_bytes = (REPO_ROOT / rel).read_bytes()
        sha = hashlib.sha256(raw_bytes).hexdigest()
        hex_lines = [
            ln.strip()
            for ln in raw_bytes.decode("utf-8").splitlines()
            if ln.strip() and not ln.strip().startswith("//")
        ]
        words = [int(ln, 16) for ln in hex_lines]
        w = compute_witness(words, bud)
        tight = max(w["wcet0"], w["wcet1"])
        ident = f"prog_{name}"
        entry_idents.append(ident)

        lines.extend(
            [
                f"def {ident} : CorpusEntry :=",
                "  {",
                f'    name        := "{name}"',
                f'    relPath     := "{rel}"',
                f'    sha256      := "{sha}"',
                f"    budget      := {bud}",
                f"    clockHz     := {clk}",
                f"    tightWcet   := {tight}",
                f"    usesTrapVec := {'true' if w['uses_trap'] else 'false'}",
                f"    words       := {_fmt_hex_words(words)}",
                "    witness     := {",
                f"      reachBits := 0x{_pack_bools_nat(w['reach']):x}",
                f"      fwd0Bits  := 0x{_pack_bools_nat(w['fwd0']):x}",
                f"      rem0Pairs := {_fmt_nat_list(w['rem0'])}",
                f"      fwd1Bits  := 0x{_pack_bools_nat(w['fwd1']):x}",
                f"      rem1Pairs := {_fmt_nat_list(w['rem1'])}",
                "    }",
                "  }",
                "",
            ]
        )

    lines.append("def allPrograms : List CorpusEntry := [")
    for i in range(0, len(entry_idents), 4):
        row = ", ".join(entry_idents[i : i + 4])
        comma = "," if i + 4 < len(entry_idents) else ""
        lines.append(f"  {row}{comma}")
    lines.append("]")
    lines.append("")
    lines.append(f"def programCount : Nat := {len(entry_idents)}")
    lines.append("")
    lines.append("end ProtoSeq.HexCorpus")
    lines.append("")
    return "\n".join(lines), len(entries)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--check", action="store_true", help="Verify generated files are up to date")
    args = ap.parse_args()

    spec = tomllib.loads(SPEC_PATH.read_text())
    isa_src = build_isa_spec(spec)
    corpus_src, program_count = build_hex_corpus()

    targets = [(OUT_ISA, isa_src), (OUT_CORPUS, corpus_src)]
    if args.check:
        stale = []
        for path, expected in targets:
            if not path.exists() or path.read_text() != expected:
                stale.append(str(path.relative_to(REPO_ROOT)))
        if stale:
            print(f"ERROR: Stale generated Lean artifacts: {', '.join(stale)}", file=sys.stderr)
            print("Run: python3 scripts/gen_lean_artifacts.py", file=sys.stderr)
            return 1
        print(f"OK: Lean 4 generated artifacts (IsaSpec.lean, HexCorpus.lean) match spec/isa_csr.toml and all {program_count} .hex binaries.")
        return 0

    for path, content in targets:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
        print(f"Wrote {path.relative_to(REPO_ROOT)} ({len(content):,} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
