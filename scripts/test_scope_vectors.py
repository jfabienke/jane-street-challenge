"""Mutation checks against the sampled captures used by the static viewer."""
import csv
from pathlib import Path
import unittest

import scope_vectors as scope


ROOT = Path(__file__).resolve().parents[1]


class BenchVectors(unittest.TestCase):
    def test_inventory(self):
        rows = scope.collect(ROOT)
        directory = ROOT / "docs/hardware/scope_captures"
        separate = {"swd_rp2350_ap_write"}
        covered = {p.name.split(".")[0] for p in directory.glob("*.compare.json")}
        covered.update(r["name"] for r in rows)
        for ext in ("*.csv", "*.png"):
            self.assertEqual(covered | separate, {p.stem for p in directory.glob(ext)})

    def test_corruption(self):
        for name in scope.FORMATS:
            with self.subTest(name=name):
                with (ROOT / f"docs/hardware/scope_captures/{name}.csv").open() as stream:
                    rows = csv.reader(stream)
                    next(rows)
                    lines = [[int(float(v) > 1.65) for v in column]
                             for column in list(zip(*rows))[1:]]
                scope.decode(name, lines)
                if name in ("can_fd", "flexray"):
                    start = scope.edges(lines[0])[0]
                    # Flip a bit in just the sampled CRC, leaving the data intact.
                    i = start + (round(340 + 21.5*4.8) if name == "can_fd" else 4 + 8*63)
                    lines[0][i] ^= 1
                else:
                    lines[-1] = [0] * len(lines[-1])
                with self.assertRaises(ValueError):
                    scope.decode(name, lines)


if __name__ == "__main__":
    unittest.main()
