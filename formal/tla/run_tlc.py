#!/usr/bin/env python3
"""Run the SBB-07 TLA+ models through TLC and print a results table.

Usage:
    python3 run_tlc.py                 # main table (models x properties)
    python3 run_tlc.py --sweep rule    # pre-F2 RTL: find the safe beat for each host latency
    python3 run_tlc.py --sweep fix     # current RTL (F2): stress over timings, latencies, depths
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

def tx(n=3, depth=1, wm=0, th=4, tl=4, sync=2, mode="dreq_per_word", reserve=False):
    return dict(N=n, Depth=depth, Wm=wm, Th=th, Tl=tl, HostSync=sync,
                HostMode=f'"{mode}"', Reserve="TRUE" if reserve else "FALSE")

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
               f"current RTL (F2): depth 1, wm 00, beat {th}+{tl}, host sync {sync}")
    for wm in (1, 2):
        yield (f"tx_d1_wm{wm}_F2", "SBB07TxStream", tx(wm=wm, reserve=True), TX_PROPS,
               f"current RTL (F2): depth 1, wm {wm:02b}, beat 4+4, host sync 2")
    yield ("tx_d4_wm0_F2", "SBB07TxStream", tx(n=6, depth=4, wm=0, reserve=True), TX_PROPS,
           "current RTL (F2): depth 4 (SBB-06), wm 00, beat 4+4, host sync 2, 6 words")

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

def run_tlc(jar, module, cfg, workers):
    jar = os.path.abspath(jar)
    # private TLC state dir per run: parallel-safe, and off network/VM mounts
    # where TLC's end-of-run file renames can fail
    meta = tempfile.mkdtemp(prefix="tlc_states_")
    cmd = ["java", "-XX:+UseParallelGC", "-cp", jar, "tlc2.TLC", "-workers", str(workers),
           "-noGenerateSpecTE", "-metadir", meta,
           "-config", cfg, os.path.join(HERE, module + ".tla")]
    t0 = time.time()
    p = subprocess.run(cmd, cwd=RUNS, capture_output=True, text=True)
    out = p.stdout + p.stderr
    dt = time.time() - t0
    shutil.rmtree(meta, ignore_errors=True)
    m = re.search(r"([\d,]+) distinct states found", out)
    states = f"{int(m.group(1).replace(',', '')):,}" if m else "?"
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
    ap.add_argument("--sweep", choices=["rule", "fix"], default=None)
    ap.add_argument("-j", type=int, default=max(1, (os.cpu_count() or 2) // 2),
                    help="TLC processes in parallel (default: half the cores)")
    a = ap.parse_args()
    if not os.path.exists(a.jar):
        sys.exit(f"tla2tools.jar not found at {a.jar} (see README.md)")

    if a.sweep:
        cases = list(sweep_rule() if a.sweep == "rule" else sweep_fix())
        cases = [c for c in cases if not a.only or re.search(a.only, c[0])]
        jobs = [(n, m, c, p) for n, m, c, p, _ in cases]
        res = run_jobs(jobs, a.jar, a.j, a.trace)
        bad = 0
        if a.sweep == "rule":
            print("\nPre-F2 RTL (c403138), depth 1, wm 00: NoOverflow by beat (Th+Tl) and host latency")
            print("| HostSync | overflow at | holds at | smallest safe Th+Tl | rule Th+Tl >= 7+HostSync |")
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
        else:
            fails = [(n, res[n][0]) for n, _, _, _, _ in cases if res[n][0] != "holds"]
            bad = len(fails)
            print(f"\ncurrent RTL (F2) stress: {len(cases) - bad}/{len(cases)} configurations hold "
                  "NoOverflow and InOrder")
            for n, v in fails:
                print(f"  {n}: {v}")
        sys.exit(1 if bad or any(v[0] == "ERROR" for v in res.values()) else 0)

    cases = [c for c in list(irq_cases()) + list(tx_cases())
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
