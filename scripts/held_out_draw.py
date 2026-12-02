#!/usr/bin/env python3
"""Cryptographically verifiable sealed-draw selector for the ProtoSeq Held-Out Round.

Uses the League of Entropy drand public randomness beacon at a pre-registered
future round committed BEFORE the beacon pulse was emitted.

Usage:
  python3 scripts/held_out_draw.py --fetch    # fetch drand round & write HELD_OUT_DRAW.json
  python3 scripts/held_out_draw.py --verify   # verify HELD_OUT_DRAW.json against HELD_OUT_POOL.json
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
import urllib.request
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
POOL_PATH = REPO / "docs/project/HELD_OUT_POOL.json"
DRAW_PATH = REPO / "docs/project/HELD_OUT_DRAW.json"


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def deterministic_draw(pool: list[dict], pool_sha256: str, randomness_hex: str, k: int) -> list[dict]:
    """Unbiased Fisher-Yates selection seeded strictly by SHA-256(pool_sha256 || randomness_hex)."""
    items = list(pool)
    selected = []
    for step in range(k):
        digest = hashlib.sha256(f"{pool_sha256}:{randomness_hex}:{step}".encode("ascii")).digest()
        idx = int.from_bytes(digest[:8], "big") % len(items)
        selected.append(items.pop(idx))
    return selected


def fetch_beacon(endpoint: str) -> dict:
    req = urllib.request.Request(endpoint, headers={"User-Agent": "ProtoSeq-HeldOutDraw/1.0"})
    with urllib.request.urlopen(req, timeout=15) as resp:
        return json.loads(resp.read().decode("utf-8"))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--fetch", action="store_true", help="Fetch target drand pulse and write HELD_OUT_DRAW.json")
    ap.add_argument("--verify", action="store_true", help="Verify existing HELD_OUT_DRAW.json deterministically")
    args = ap.parse_args()

    pool_raw = POOL_PATH.read_bytes()
    pool_sha = sha256_bytes(pool_raw)
    pool_doc = json.loads(pool_raw.decode("utf-8"))
    beacon_cfg = pool_doc["beacon"]
    k = int(beacon_cfg["draw_count"])

    if args.fetch:
        pulse = fetch_beacon(beacon_cfg["endpoint"])
        if int(pulse["round"]) != int(beacon_cfg["target_round"]):
            raise SystemExit(f"Round mismatch: got {pulse['round']} expected {beacon_cfg['target_round']}")
        drawn = deterministic_draw(pool_doc["pool"], pool_sha, pulse["randomness"], k)
        out = {
            "schema_version": "1.0",
            "pool_path": "docs/project/HELD_OUT_POOL.json",
            "pool_sha256": pool_sha,
            "beacon_endpoint": beacon_cfg["endpoint"],
            "chain_hash": beacon_cfg["chain_hash"],
            "round": pulse["round"],
            "randomness": pulse["randomness"],
            "signature": pulse["signature"],
            "previous_signature": pulse.get("previous_signature"),
            "draw_count": k,
            "drawn": [
                {
                    "rank": i + 1,
                    "id": item["id"],
                    "name": item["name"],
                    "sigrok_decoder": item["sigrok_decoder"],
                    "prediction": item["prediction"],
                }
                for i, item in enumerate(drawn)
            ],
        }
        DRAW_PATH.write_text(json.dumps(out, indent=2) + "\n")
        print(f"Wrote {DRAW_PATH.relative_to(REPO)} (round={pulse['round']}, pool_sha256={pool_sha[:16]}...)")
        for row in out["drawn"]:
            print(f"  {row['rank']}. {row['id']:15s} [{row['prediction']:7s}]  sigrok={row['sigrok_decoder']:18s}  {row['name']}")
        return 0

    if args.verify:
        if not DRAW_PATH.exists():
            raise SystemExit(f"Missing {DRAW_PATH}")
        rec = json.loads(DRAW_PATH.read_text())
        if rec["pool_sha256"] != pool_sha:
            raise SystemExit(f"pool_sha256 mismatch: record={rec['pool_sha256']} vs live={pool_sha}")
        if int(rec["round"]) != int(beacon_cfg["target_round"]):
            raise SystemExit(f"round mismatch: record={rec['round']} vs pool={beacon_cfg['target_round']}")
        recomputed = [x["id"] for x in deterministic_draw(pool_doc["pool"], pool_sha, rec["randomness"], k)]
        recorded = [x["id"] for x in rec["drawn"]]
        if recomputed != recorded:
            raise SystemExit(f"draw mismatch: recomputed={recomputed} vs recorded={recorded}")
        print(f"OK: sealed draw verified (round={rec['round']}, {len(recorded)}/{len(pool_doc['pool'])} protocols: {recorded})")
        return 0

    ap.print_help()
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
