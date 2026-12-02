#!/usr/bin/env python3
"""Run the SBB-07 TLA+ models through TLC and print a results table.

Usage:
    python3 run_tlc.py                 # main table (models x properties)
    python3 run_tlc.py --sweep rule    # pre-F2 RTL: find the safe beat for each host latency
    python3 run_tlc.py --sweep fix     # current RTL (F2): stress over timings, latencies, depths
    python3 run_tlc.py --sweep rxrule  # RX without the reservation: safe beat per host latency
    python3 run_tlc.py --sweep rxfix   # current RX path: which beats hold, any latency and depth
    options: --jar PATH  --only REGEX  --trace  -j N

Each case writes its own .cfg into runs/ and runs TLC once per property, so
the table shows every property's verdict, not just the first violation.
Needs Java 11+ and tla2tools.jar (TLC 1.8.0) next to this script or --jar.
"""
import argparse, concurrent.futures as cf, os, re, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
RUNS = os.path.join(HERE, "runs")

# ---------------------------------------------------------------- IRQ model
IRQ_BASE = dict(Bits='{"txe", "fd", "uirq"}', LevelBits='{"txe"}')
IRQ_PROPS = [("SameCycleNoLoss", "inv"), ("LevelArmed", "inv"),
             ("NoSilentLoss", "inv"), ("EventuallySeen", "prop")]

def irq_cases():
    for g, what in [("G0", "57894c8: W1C drops same-cycle edges"),
                    ("G1", "f70b04f: same-cycle edges kept, no re-arm"),
                    ("G2", "17ae10c..c403138: + level re-arm"),
                    ("G3", "current RTL (F1): + keep events since last status read")]:
        yield (f"irq_{g}", "SBB07Irq", dict(IRQ_BASE, Rtl=f'"{g}"'), IRQ_PROPS, what)

# ---------------------------------------------------------------- TX model
TX_PROPS = [("NoOverflow", "inv"), ("InOrder", "inv"), ("AllDelivered", "prop")]

def tx(n=3, depth=1, wm=0, th=4, tl=4, sync=2, mode="dreq_per_word", reserve=False,
       sticky="off"):
    return dict(N=n, Depth=depth, Wm=wm, Th=th, Tl=tl, HostSync=sync,
                HostMode=f'"{mode}"', Reserve="TRUE" if reserve else "FALSE",
                Sticky=f'"{sticky}"')

def tx_cases():
    yield ("tx_fw_nodreq", "SBB07TxStream", tx(mode="no_dreq"), TX_PROPS,
           "firmware before F3: no DREQ check, depth 1")
    for th, tl, sync in [(4, 4, 0), (4, 4, 2), (3, 3, 0), (3, 3, 2), (6, 6, 2), (8, 8, 2)]:
        yield (f"tx_d1_b{th}{tl}_s{sync}", "SBB07TxStream", tx(th=th, tl=tl, sync=sync),
               TX_PROPS, f"pre-F2: depth 1, wm 00, beat {th}+{tl}, host sync {sync}")
    for wm in (1, 2):
        yield (f"tx_d1_wm{wm}", "SBB07TxStream", tx(wm=wm), TX_PROPS,
               f"pre-F2: depth 1, wm {wm:02b}, beat 4+4, host sync 2")
    for wm in (0, 1, 2, 3):
        yield (f"tx_d4_wm{wm}", "SBB07TxStream", tx(n=6, depth=4, wm=wm), TX_PROPS,
               f"pre-F2: depth 4 (SBB-06), wm {wm:02b}, beat 4+4, host sync 2, 6 words")
    for th, tl, sync in [(4, 4, 2), (3, 3, 2)]:
        yield (f"tx_d1_b{th}{tl}_s{sync}_F2", "SBB07TxStream",
               tx(th=th, tl=tl, sync=sync, reserve=True), TX_PROPS,
               f"F2, depth 1 (holding register before SBB-06), wm 00, beat {th}+{tl}, host sync {sync}")
    for wm in (1, 2):
        yield (f"tx_d1_wm{wm}_F2", "SBB07TxStream", tx(wm=wm, reserve=True), TX_PROPS,
               f"F2, depth 1 (holding register before SBB-06), wm {wm:02b}, beat 4+4, host sync 2")
    yield ("tx_d4_wm0_F2", "SBB07TxStream", tx(n=6, depth=4, wm=0, reserve=True), TX_PROPS,
           "current RTL (F2, SBB-06): depth 4, wm 00, beat 4+4, host sync 2, 6 words")
    for depth, n in ((1, 3), (4, 6)):
        yield (f"tx_d{depth}_sticky_raw", "SBB07TxStream",
               tx(n=n, depth=depth, reserve=True, sticky="raw"), TX_PROPS,
               f"F2 + ungated DMA_REQ_TRIG sticky (before SBB-06): depth {depth}, beat 4+4, sync 2")
        yield (f"tx_d{depth}_sticky_gated", "SBB07TxStream",
               tx(n=n, depth=depth, reserve=True, sticky="gated"), TX_PROPS,
               f"current RTL: F2 + sticky gated by tx_space, depth {depth}, beat 4+4, sync 2")

# ---------------------------------------------------------------- RX model
RX_PROPS = [("InOrderRx", "inv"), ("NoUnderflow", "inv"), ("AllDelivered", "prop")]

def rx(n=3, depth=2, beats=8, th=4, tl=4, sync=2, reserve=True, refresh=True, sticky="off", status_words=None):
    if status_words is None:
        sw = f"{{{n}}}" if n < 3 else f"{{2, {n}}}"
    else:
        sw = status_words
    return dict(N=n, Depth=depth, Beats=beats, Th=th, Tl=tl, HostSync=sync,
                Reserve="TRUE" if reserve else "FALSE", Refresh="TRUE" if refresh else "FALSE",
                Sticky=f'"{sticky}"', StatusWords=sw)

def rx_cases():
    yield ("rx_current", "SBB07RxStream", rx(), RX_PROPS,
           "current RTL: reservation + nibble-0 refresh, depth 2, beat 4+4, sync 2, 3 frames")
    yield ("rx_current_d4_b33_s4", "SBB07RxStream", rx(n=4, depth=4, th=3, tl=3, sync=4), RX_PROPS,
           "current RTL: depth 4, beat 3+3, sync 4, 4 frames")
    yield ("rx_current_d1", "SBB07RxStream", rx(depth=1), RX_PROPS,
           "current RTL: depth 1 (frames dropped when full), beat 4+4, sync 2")
    yield ("rx_no_refresh", "SBB07RxStream", rx(refresh=False, th=8, tl=8, sync=0), RX_PROPS,
           "no nibble-0 refresh: beat 8+8, sync 0 (any timing)")
    yield ("rx_no_reserve_b44_s2", "SBB07RxStream", rx(reserve=False), RX_PROPS,
           "no RX reservation: beat 4+4, sync 2")
    yield ("rx_no_reserve_b44_s0", "SBB07RxStream", rx(reserve=False, sync=0), RX_PROPS,
           "no RX reservation: beat 4+4, sync 0")
    # Liveness is not checked here: once the ungated request lets the host read
    # an empty FIFO it can keep reading forever, so the state space is unbounded.
    yield ("rx_sticky_raw", "SBB07RxStream", rx(sticky="raw"), RX_PROPS[:2],
           "ungated DMA_REQ_TRIG sticky in RX direction (as before SBB-06)")
    yield ("rx_sticky_gated", "SBB07RxStream", rx(sticky="gated"), RX_PROPS,
           "current RTL: sticky gated by rx_avail")

# ---------------------------------------------------------------- sweeps
def sweep_rule():
    """Pre-F2 RTL (c403138), depth 1, wm 00: which beats overflow for each host latency?"""
    for sync in range(0, 4):
        for th in range(2, 7):
            for tl in range(2, 7):
                yield (f"rule_b{th}{tl}_s{sync}", "SBB07TxStream",
                       tx(th=th, tl=tl, sync=sync), [("NoOverflow", "inv")],
                       dict(th=th, tl=tl, sync=sync))

def sweep_fix():
    """Current RTL (F2): no overflow, in order, for fast hosts, any latency, depth 1 and 4."""
    for depth, wms in ((1, (0, 1, 2)), (4, (0, 1, 2, 3))):
        for wm in wms:
            for sync in range(0, 5):
                for th in (1, 2, 3):
                    for tl in (1, 2, 3):
                        yield (f"fix_d{depth}_wm{wm}_b{th}{tl}_s{sync}", "SBB07TxStream",
                               tx(n=5 if depth == 4 else 3, depth=depth, wm=wm, th=th, tl=tl,
                                  sync=sync, reserve=True),
                               [("NoOverflow", "inv"), ("InOrder", "inv")],
                               dict(depth=depth, wm=wm, th=th, tl=tl, sync=sync))

def sweep_rxrule():
    """RX without the reservation (Refresh on), depth 2: which beats read past the FIFO?"""
    for sync in range(0, 4):
        for th in range(2, 6):
            for tl in range(2, 6):
                yield (f"rxrule_b{th}{tl}_s{sync}", "SBB07RxStream",
                       rx(n=2, th=th, tl=tl, sync=sync, reserve=False),
                       [("InOrderRx", "inv"), ("NoUnderflow", "inv")],
                       dict(th=th, tl=tl, sync=sync))

def sweep_rxfix():
    """Current RX path: holds for every beat the framer can serve, any latency, depth 1/2."""
    for depth in (1, 2):
        for sync in range(0, 5):
            for th in (1, 2, 3):
                for tl in (1, 2, 3):
                    yield (f"rxfix_d{depth}_b{th}{tl}_s{sync}", "SBB07RxStream",
                           rx(n=3, depth=depth, th=th, tl=tl, sync=sync),
                           [("InOrderRx", "inv"), ("NoUnderflow", "inv")],
                           dict(depth=depth, th=th, tl=tl, sync=sync))

# ---------------------------------------------------------------- TLC driver
def write_cfg(path, consts, props):
    with open(path, "w") as f:
        f.write("CONSTANTS\n")
        for k, v in consts.items():
            f.write(f"    {k} = {v}\n")
        f.write("SPECIFICATION Spec\n")
        f.write("INVARIANT TypeOK\n")
        for prop, kind in props:
            f.write(("INVARIANT " if kind == "inv" else "PROPERTY ") + prop + "\n")
        f.write("CHECK_DEADLOCK TRUE\n")

_NO_SPEC_TE_CACHE = {}

def _supports_no_spec_te(jar):
    if jar not in _NO_SPEC_TE_CACHE:
        p = subprocess.run(["java", "-cp", jar, "tlc2.TLC", "-h"],
                           capture_output=True, text=True)
        _NO_SPEC_TE_CACHE[jar] = "-noGenerateSpecTE" in (p.stdout + p.stderr)
    return _NO_SPEC_TE_CACHE[jar]

def run_tlc(jar, module, cfg, workers):
    jar = os.path.abspath(jar)
    # private TLC state dir per run: parallel-safe, and off network/VM mounts
    # where TLC's end-of-run file renames can fail
    meta = tempfile.mkdtemp(prefix="tlc_states_")
    cmd = ["java", "-XX:+UseParallelGC", "-cp", jar, "tlc2.TLC", "-workers", str(workers)]
    if _supports_no_spec_te(jar):
        cmd.append("-noGenerateSpecTE")
    cmd.extend(["-metadir", meta, "-config", os.path.abspath(cfg), os.path.join(HERE, module + ".tla")])
    t0 = time.time()
    p = subprocess.run(cmd, cwd=meta, capture_output=True, text=True)
    out = p.stdout + p.stderr
    dt = time.time() - t0
    shutil.rmtree(meta, ignore_errors=True)
    m = re.findall(r"([\d,]+) distinct states found", out)   # last = final count
    states = f"{int(m[-1].replace(',', '')):,}" if m else "?"
    if "No error has been found" in out:
        verdict = "holds"
    elif re.search(r"(Invariant|Temporal property) \S+ (is|was) violated", out):
        steps = len(re.findall(r"^State \d+:", out, re.M))
        which = re.search(r"(?:Invariant|Temporal property) (\S+) (?:is|was) violated", out)
        verdict = f"VIOLATED ({steps}-step trace)"
        if which and which.group(1) != "properties":
            verdict = f"{which.group(1)} VIOLATED ({steps}-step trace)"
    else:
        verdict = "ERROR"
    return verdict, states, dt, out

def run_jobs(jobs, jar, parallel, trace):
    """jobs: list of (key, module, consts, props). Returns {key: (verdict, states, dt)}."""
    os.makedirs(RUNS, exist_ok=True)
    workers = "auto" if parallel == 1 else 1

    def one(job):
        key, module, consts, props = job
        cfg = os.path.join(RUNS, key + ".cfg")
        write_cfg(cfg, consts, props)
        verdict, states, dt, out = run_tlc(jar, module, cfg, workers)
        if trace or verdict != "holds":
            with open(cfg[:-4] + ".out", "w") as f:
                f.write(out)
        return key, verdict, states, dt

    res = {}
    with cf.ThreadPoolExecutor(max_workers=parallel) as ex:
        for key, verdict, states, dt in ex.map(one, jobs):
            res[key] = (verdict, states, dt)
            print(f"  {key:44} {verdict:34} {states:>10} states {dt:6.1f}s", flush=True)
    return res

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--jar", default=os.path.join(HERE, "tla2tools.jar"))
    ap.add_argument("--only", default=None, help="regex on case name")
    ap.add_argument("--trace", action="store_true", help="save TLC output for every run")
    ap.add_argument("--sweep", choices=["rule", "fix", "rxrule", "rxfix"], default=None)
    ap.add_argument("-j", type=int, default=max(1, (os.cpu_count() or 2) // 2),
                    help="TLC processes in parallel (default: half the cores)")
    a = ap.parse_args()
    if not os.path.exists(a.jar):
        sys.exit(f"tla2tools.jar not found at {a.jar} (see README.md)")

    if a.sweep:
        cases = list({"rule": sweep_rule, "fix": sweep_fix,
                      "rxrule": sweep_rxrule, "rxfix": sweep_rxfix}[a.sweep]())
        cases = [c for c in cases if not a.only or re.search(a.only, c[0])]
        jobs = [(n, m, c, p) for n, m, c, p, _ in cases]
        res = run_jobs(jobs, a.jar, a.j, a.trace)
        bad = 0
        if a.sweep in ("rule", "rxrule"):
            if a.sweep == "rule":
                print("\nPre-F2 RTL (c403138), depth 1, wm 00: NoOverflow by beat (Th+Tl) and host latency")
            else:
                print("\nRX without the reservation, depth 2: InOrderRx/NoUnderflow by beat and host latency")
            print("| HostSync | fails at | holds at | smallest safe Th+Tl | rule Th+Tl >= 7+HostSync |")
            print("|---|---|---|---|---|")
            for sync in range(0, 4):
                rows = [(p["th"], p["tl"], res[n][0]) for n, _, _, _, p in cases if p["sync"] == sync]
                if not rows:
                    continue
                ovf = sorted({th + tl for th, tl, v in rows if v != "holds"})
                ok = sorted({th + tl for th, tl, v in rows if v == "holds"})
                exact = all((v == "holds") == (th + tl >= 7 + sync) for th, tl, v in rows)
                bad += not exact
                safe = min(ok) if ok else "-"
                print(f"| {sync} | {ovf} | {ok} | {safe} | {'exact' if exact else 'NO'} |")
        elif a.sweep == "rxfix":
            print("\nCurrent RX path: InOrderRx and NoUnderflow by beat (rows) and host latency")
            print("| Th+Tl | " + " | ".join(f"d{d} s{s}" for d in (1, 2) for s in range(5)) + " |")
            print("|---|" + "---|" * 10)
            for th in (1, 2, 3):
                for tl in (1, 2, 3):
                    cells = []
                    for d in (1, 2):
                        for sy in range(5):
                            v = res[f"rxfix_d{d}_b{th}{tl}_s{sy}"][0]
                            cells.append("holds" if v == "holds" else "fails")
                    print(f"| {th}+{tl} | " + " | ".join(cells) + " |")
            rule = lambda p: p["th"] + p["tl"] >= 5
            bad = sum((res[n][0] == "holds") != rule(p) for n, _, _, _, p in cases)
            print(f"\nrule 'holds iff Th+Tl >= 5 (read egress timing, SBB-07 2.3), "
                  f"independent of latency and depth': {'exact' if not bad else f'{bad} exceptions'}")
        else:
            fails = [(n, res[n][0]) for n, _, _, _, _ in cases if res[n][0] != "holds"]
            bad = len(fails)
            print(f"\ncurrent RTL (F2) stress: {len(cases) - bad}/{len(cases)} configurations hold "
                  "NoOverflow and InOrder")
            for n, v in fails:
                print(f"  {n}: {v}")
        sys.exit(1 if bad or any(v[0] == "ERROR" for v in res.values()) else 0)

    cases = [c for c in list(irq_cases()) + list(tx_cases()) + list(rx_cases())
             if not a.only or re.search(a.only, c[0])]
    jobs, meta = [], []
    for name, module, consts, props, what in cases:
        for prop, kind in props:
            jobs.append((f"{name}__{prop}", module, consts, [(prop, kind)]))
            meta.append((name, what, prop))
    res = run_jobs(jobs, a.jar, a.j, a.trace)
    print()
    print("| Case | Configuration | Property | Result | States |")
    print("|---|---|---|---|---|")
    for (name, what, prop), job in zip(meta, jobs):
        verdict, states, _ = res[job[0]]
        print(f"| {name} | {what} | {prop} | {verdict} | {states} |")
    if any(v[0] == "ERROR" for v in res.values()):
        sys.exit(2)

if __name__ == "__main__":
    main()
