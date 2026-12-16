#!/usr/bin/env python3
"""Verify one commit across the five independent GitHub Actions workflows."""

import argparse
import json
from pathlib import Path
import subprocess
import sys

# Require named checks as well as a successful run. A custom mutation sample
# or a skipped release step must never certify a candidate.
REQUIRED = {
    "test": {
        "Submission and generated evidence",
        "USB host models and clock sweep",
        "SystemVerilog regressions",
        "Verilated protocol sessions and local HTTPS",
        "Wing board profiles",
        "Tiny Tapeout Black-Box Cocotb RTL",
        "Lean 4 Pure-Kernel Proofs & .hex Certifier",
        "Independent sigrok-cli Decodes & Sealed Held-Out Draw",
        "Rust Assembler, Host Driver & Bare-Metal Check",
        "OCaml proto-dsl, Hardcaml & Timing Certifier",
        *(f"Tiny Tapeout Black-Box Cocotb GL (shard {i}/4)" for i in range(4)),
    },
    "formal": {
        "Prove unbounded sequential equivalence (RTL <-> Post-P&R netlist)",
        "Prove USB CRC, PC and fractional baud contracts",
        "Run TLA+ current-RTL (G3 / F2) safety & liveness properties",
        "Check Yosys translation, ISA, all .hex images and Lean proof dependencies",
    },
    "mutation": {"Run release mutation campaign"},
    "gds": {"Run Tiny Tapeout prechecks on the rebuilt GDS"},
    "lean-gl": {"Build all shards and audit the inductive proof"},
}


def api(path):
    return json.loads(subprocess.check_output(["gh", "api", "repos/{owner}/{repo}/" + path]))


def latest(runs, sha, workflow):
    matching = (r for r in runs if r["head_sha"] == sha and r["head_branch"] == "main"
                and r["event"] in ("push", "workflow_dispatch")
                and r["path"] == f".github/workflows/{workflow}.yaml")
    return max(matching, key=lambda r: r["run_number"], default=None)


def verdict(workflow, run, jobs):
    if not run:
        return "missing"
    if run["status"] != "completed":
        return run["status"]
    if run["conclusion"] != "success":
        return run["conclusion"]
    if not jobs or any(j["conclusion"] != "success" for j in jobs):
        return "incomplete"
    passed = {j["name"] for j in jobs}
    passed.update(step["name"] for j in jobs for step in j["steps"] if step["conclusion"] == "success")
    return "success" if REQUIRED[workflow] <= passed else "incomplete"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dispatch", action="store_true", help="Start missing or failed checks on main")
    args = parser.parse_args()
    sha = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    if args.dispatch and api("commits/main")["sha"] != sha:
        sys.exit("Push or check out the current main commit before dispatching release checks.")
    print(f"Release candidate {sha}", flush=True)
    data = api(f"actions/runs?head_sha={sha}&branch=main&per_page=100")
    if data["total_count"] != len(data["workflow_runs"]):
        sys.exit("Partial workflow list. Cannot verify this release.")
    report = {}
    for workflow in REQUIRED:
        run = latest(data["workflow_runs"], sha, workflow)
        jobs = []
        if run and run["conclusion"] == "success":
            response = api(f"actions/runs/{run['id']}/jobs?per_page=100")
            if response["total_count"] != len(response["jobs"]):
                sys.exit("Partial job list. Cannot verify this release.")
            jobs = response["jobs"]
        state = verdict(workflow, run, jobs)
        link = run["html_url"] if run else ""
        if args.dispatch and (not run or (run["status"] == "completed" and state != "success")):
            cmd = ["gh", "workflow", "run", workflow + ".yaml", "--ref", "main"]
            if workflow == "mutation":
                cmd.extend(["-f", "auto_rtl=120"])
            subprocess.run(cmd, check=True)
            state, link = "dispatched", ""
        print(f"{workflow:10} {state:14} {link}", flush=True)
        report[workflow] = {"status": state, "url": link, "attempt": run["run_attempt"] if run else None}
    if args.dispatch:
        return
    if not all(row["status"] == "success" for row in report.values()):
        sys.exit("No baseline issued. Every required workflow must pass on this commit.")
    output = Path("build") / f"release-{sha}.json"
    output.parent.mkdir(exist_ok=True)
    output.write_text(json.dumps({"commit": sha, "workflows": report}, indent=2) + "\n")
    print(f"Verified release baseline written to {output}")


if __name__ == "__main__":
    main()
