#!/usr/bin/env python3
"""Cryptographically verifiable sealed-draw selector for the ProtoSeq Held-Out Round.

Uses the League of Entropy drand public randomness beacon at a pre-registered
future round committed BEFORE the beacon pulse was emitted.

Usage:
  uv run --with py-ecc==8.0.0 scripts/held_out_draw.py --fetch    # fetch drand round & write HELD_OUT_DRAW.json
  uv run --with py-ecc==8.0.0 scripts/held_out_draw.py --verify   # verify HELD_OUT_DRAW.json against HELD_OUT_POOL.json
"""
from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import urllib.request
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
POOL_PATH = REPO / "docs/project/HELD_OUT_POOL.json"
DRAW_PATH = REPO / "docs/project/HELD_OUT_DRAW.json"


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def deterministic_draw(pool: list[dict], pool_sha256: str, randomness_hex: str, k: int) -> list[dict]:
    """Replay the registered 64-bit index modulo remaining pool size."""
    items = list(pool)
    selected = []
    for step in range(k):
        digest = hashlib.sha256(f"{pool_sha256}:{randomness_hex}:{step}".encode("ascii")).digest()
        idx = int.from_bytes(digest[:8], "big") % len(items)
        selected.append(items.pop(idx))
    return selected


# Default pedersen-bls-chained network, https://api.drand.sh/info
CHAIN = "8990e7a9aaed2ffed73dbd7092123d6f289930540d7651336225dc172e51b2ce"
KEY = bytes.fromhex("868f005eb8e6e4ca0a47c8a77ceaa5309a47978a7c71bc5c"
                    "ce96366b5d7a569937c529eeda66c7293784a9402801af31")
REGISTRATION = "626a316ec006ca88084ccd007584ec351e2f0d2c"


def verify_beacon(pulse: dict, cfg: dict) -> None:
    try:
        from py_ecc.bls import G2Basic
    except ImportError:
        raise SystemExit("Run uv run --with py-ecc==8.0.0 scripts/held_out_draw.py --verify")
    if cfg["chain_hash"] != CHAIN or pulse["round"] != cfg["target_round"]:
        raise SystemExit("Unexpected drand chain or round")
    sig = bytes.fromhex(pulse["signature"])
    prev = bytes.fromhex(pulse["previous_signature"])
    msg = hashlib.sha256(prev + pulse["round"].to_bytes(8, "big")).digest()
    if len(prev) != 96 or not G2Basic.Verify(KEY, msg, sig):
        raise SystemExit("Invalid drand BLS signature")
    if sha256_bytes(sig) != pulse["randomness"]:
        raise SystemExit("Randomness does not match signed beacon")


def draw_rows(pool, pool_sha, pulse, k):
    selected = deterministic_draw(pool, pool_sha, pulse["randomness"], k)
    return [{"rank": i, **{key: item[key] for key in ("id", "name", "sigrok_decoder", "prediction")}}
            for i, item in enumerate(selected, 1)]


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

    if args.fetch or args.verify:
        registered = subprocess.check_output(
            ["git", "show", f"{REGISTRATION}:docs/project/HELD_OUT_POOL.json"], cwd=REPO)
        if registered != pool_raw:
            raise SystemExit("Pool differs from the pre-registration commit")
    if args.fetch:
        pulse = fetch_beacon(beacon_cfg["endpoint"])
        if int(pulse["round"]) != int(beacon_cfg["target_round"]):
            raise SystemExit(f"Round mismatch: got {pulse['round']} expected {beacon_cfg['target_round']}")
        verify_beacon(pulse, beacon_cfg)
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
            "drawn": draw_rows(pool_doc["pool"], pool_sha, pulse, k),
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
        verify_beacon(rec, beacon_cfg)
        if (rec["chain_hash"] != CHAIN or rec["beacon_endpoint"] != beacon_cfg["endpoint"]
                or rec["pool_path"] != str(POOL_PATH.relative_to(REPO)) or rec["draw_count"] != k
                or rec["drawn"] != draw_rows(pool_doc["pool"], pool_sha, rec, k)):
            raise SystemExit("Draw or recorded metadata mismatch")
        recorded = [item["id"] for item in rec["drawn"]]
        print(f"OK: sealed draw verified (round={rec['round']}, {len(recorded)}/{len(pool_doc['pool'])} protocols: {recorded})")
        return 0

    ap.print_help()
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
