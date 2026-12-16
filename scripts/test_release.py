"""Regression cases for clean checkouts and same-commit release evidence."""

import gzip
import json
from pathlib import Path
import shutil
import tempfile
import unittest

from check_release import REQUIRED, latest, verdict
from check_submission import TOP, check_submission


class SubmissionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.tt = Path(temp.name)
        self.sub = self.tt / "tt_submission"
        self.sub.mkdir()
        (self.tt / "test").mkdir()
        (self.tt / "info.yaml").write_text("project: {}")
        for ext in ("gds", "oas", "lef", "v"):
            (self.sub / f"{TOP}.{ext}").write_text("fixture")
        self.pdk = dict(FLOW_NAME="LibreLane", FLOW_VERSION="1", PDK="ihp",
                        PDK_SOURCE="IHP-Open-PDK", PDK_VERSION="original")
        (self.sub / "pdk.json").write_text(json.dumps(self.pdk))
        (self.sub / "resolved.json").write_text(json.dumps(
            {"meta": {"librelane_version": "1"}, "PDK": "ihp"}))
        self.sdf = self.sub / f"{TOP}__nom_slow_1p08V_125C.sdf.gz"
        self.sdf.write_bytes(gzip.compress(b"timing"))

    def test_tracked_inputs_suffice_but_a_stale_copy_still_fails(self):
        check_submission(self.tt)
        (self.tt / "test/gate_level_netlist.v").write_text("stale")
        with self.assertRaisesRegex(ValueError, "Stale"):
            check_submission(self.tt)

    def test_rebuild_requires_spef_and_both_pins(self):
        new = self.tt / "rebuilt"
        shutil.copytree(self.sub, new)
        with self.assertRaisesRegex(ValueError, "spef"):
            check_submission(self.tt, new)
        (new / f"{TOP}.nom.spef").write_text("parasitics")
        check_submission(self.tt, new)
        for key in ("PDK_VERSION", "FLOW_VERSION"):
            with self.subTest(key=key):
                (new / "pdk.json").write_text(json.dumps({**self.pdk, key: "changed"}))
                with self.assertRaisesRegex(ValueError, key):
                    check_submission(self.tt, new)

    def test_timing_data_and_netlist_are_required(self):
        payload = self.sdf.read_bytes()
        self.sdf.write_bytes(payload[:-2])
        with self.assertRaises(EOFError):
            check_submission(self.tt)
        self.sdf.write_bytes(payload)
        (self.sub / f"{TOP}.v").unlink()
        with self.assertRaisesRegex(ValueError, "Missing"):
            check_submission(self.tt)


class ReleaseTests(unittest.TestCase):
    run_info = dict(head_sha="candidate", head_branch="main", event="workflow_dispatch",
                    path=".github/workflows/mutation.yaml", run_number=1,
                    status="completed", conclusion="success")

    def test_latest_run_must_match_branch_commit_and_workflow(self):
        for key, value in (("head_sha", "old"), ("head_branch", "feature"),
                           ("path", ".github/workflows/other.yaml"), ("event", "pull_request")):
            other = {**self.run_info, key: value}
            self.assertIsNone(latest([other], "candidate", "mutation"))
        newer = dict(self.run_info, run_number=2, conclusion="failure")
        run = latest([newer, self.run_info], "candidate", "mutation")
        self.assertEqual(verdict("mutation", run, []), "failure")

    def test_skipped_or_sampled_campaign_is_incomplete(self):
        step = dict(name="Run release mutation campaign", conclusion="skipped")
        job = dict(name="Mutation", conclusion="success", steps=[step])
        self.assertEqual(verdict("mutation", self.run_info, [job]), "incomplete")
        step["conclusion"] = "success"
        self.assertEqual(verdict("mutation", self.run_info, [job]), "success")
        job["conclusion"] = "skipped"
        self.assertEqual(verdict("mutation", self.run_info, [job]), "incomplete")

    def test_required_jobs_and_steps_still_exist(self):
        workflows = Path(__file__).resolve().parents[1] / ".github/workflows"
        for name, checks in REQUIRED.items():
            text = (workflows / f"{name}.yaml").read_text()
            for check in checks:
                with self.subTest(workflow=name, check=check):
                    self.assertTrue(any(f"name: {check}" in text.replace("${{ matrix.shard }}", str(i))
                                        for i in range(4)))


if __name__ == "__main__":
    unittest.main()
