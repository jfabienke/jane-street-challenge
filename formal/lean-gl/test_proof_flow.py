"""Small regressions for the hardware translator and the two axiom policies."""

import contextlib
import io
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
from check_lean_axioms import audit
from gl_to_lean import Circuit


def sample_circuit():
    # Deliberately swap the last two state bits relative to the cell names.
    return Circuit({
        "ports": {"clk": {"direction": "input", "bits": [2]}},
        "netnames": {"rx.state": {"bits": [10, 12, 11]}},
        "cells": {
            f"dff{i}": {"type": "$_DFF_P_", "connections": {"C": [2], "D": ["0"], "Q": [10 + i]}}
            for i in range(3)
        },
    }, is_gate=False)


class TranslationTests(unittest.TestCase):
    def test_named_state_uses_net_bit_order(self):
        c = sample_circuit()
        c.check_clocks()
        self.assertEqual(c.register_bits("rx.state", 3), [0, 2, 1])

    def test_missing_or_ambiguous_registers_fail_closed(self):
        for bits in ([], [10, 11], [10, 11, 11], [10, 11, "0"]):
            with self.subTest(bits=bits), self.assertRaises(ValueError):
                c = sample_circuit()
                c.mod["netnames"]["rx.state"]["bits"] = bits
                c.register_bits("rx.state", 3)
        with self.assertRaises(ValueError):
            sample_circuit().register_bits("missing", 3)

    def test_clock_must_reach_every_flop(self):
        c = sample_circuit()
        c.dffs[1][2]["C"] = [42]
        with self.assertRaisesRegex(ValueError, "clocked"):
            c.check_clocks()


class AxiomTests(unittest.TestCase):
    queries = "\n".join(f"#print axioms test{i}" for i in range(63))
    reports = "\n".join(f"'test{i}' depends on axioms: [propext,\n Quot.sound]" for i in range(63))

    def test_reports_are_complete_and_in_order(self):
        self.assertEqual(audit(self.queries, self.reports, routed=False), 63)
        for log in (self.reports.rsplit("\n", 1)[0], self.reports.replace("'test1'", "'test0'")):
            with self.assertRaisesRegex(ValueError, "Incomplete"):
                audit(self.queries, log, routed=False)

    def test_routed_dependencies_cannot_enter_kernel_audit(self):
        for dep in ("Lean.ofReduceBool", "Lean.trustCompiler", "ProtoSeqGL.demo._native.bv_decide.ax_1_5"):
            with self.subTest(dep=dep), self.assertRaisesRegex(ValueError, "disallowed"):
                audit(self.queries, self.reports.replace("propext", dep, 1), routed=False)

    def test_long_routed_report_checks_the_last_dependency(self):
        names = [f"ProtoSeqGL.demo{i}._native.bv_decide.ax_1_5" for i in range(4000)]
        log = self.reports.replace("propext", ",\n ".join(names), 1)
        self.assertGreater(len(log), 131072)
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(audit(self.queries, log, routed=True), 63)
            with self.assertRaisesRegex(ValueError, "disallowed"):
                audit(self.queries, log.replace(names[-1], "sorryAx"), routed=True)

    def test_both_policies_reject_sorry_and_custom_axioms(self):
        for routed in (True, False):
            for dep in ("sorryAx", "User.axiom"):
                with self.subTest(dep=dep, routed=routed), self.assertRaisesRegex(ValueError, "disallowed"):
                    audit(self.queries, self.reports.replace("propext", dep, 1), routed=routed)


if __name__ == "__main__":
    unittest.main()
