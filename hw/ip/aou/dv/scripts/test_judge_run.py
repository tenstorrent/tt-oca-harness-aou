#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
"""Self-test of the run counts of scripts/judge_run.py and scripts/sweep.py:
python3 scripts/test_judge_run.py"""

import contextlib
import csv
import glob
import io
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import judge_run  # noqa: E402
import sweep  # noqa: E402

PASS_LOG = """UVM_INFO @ 0: reporter [RNTST] Running test aou_t1_smoke_test...
--- UVM Report Summary ---
UVM_ERROR :    0
UVM_FATAL :    0
TEST PASSED
"""


class JudgeRun(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.top = os.path.join(self.tmp.name, "sweep")
        self.leaf("good")

    def tearDown(self):
        self.tmp.cleanup()

    def leaf(self, name, text=None, top=None, **fields):
        """A leaf run directory whose log passes; text replaces its result.json."""
        d = os.path.join(top or self.top, "1x512-sp64", name)
        os.makedirs(d)
        with open(os.path.join(d, "sim.log"), "w", encoding="utf-8") as fh:
            fh.write(PASS_LOG)
        data = {"item": name, "seed": 1, "status": "PASS", "target": "1x512-sp64", "tool": "vcs", **fields}
        with open(os.path.join(d, "result.json"), "w", encoding="utf-8") as fh:
            fh.write(json.dumps(data) if text is None else text)

    def judge(self, *args, tops=None):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = judge_run.main([*(tops or [self.top]), "--out-dir", os.path.join(self.tmp.name, "out"), *args])
        return rc, out.getvalue() + err.getvalue()

    def rows(self):
        rows = {}
        for path in glob.glob(os.path.join(self.tmp.name, "out", "*", "results.csv")):
            with open(path, newline="", encoding="utf-8") as fh:
                rows.update({r["name"]: r for r in csv.DictReader(fh)})
        return rows

    def test_all_pass(self):
        # A build stage's record and a rollup are not leaves.
        self.leaf("build", item="")
        self.leaf("rollup", text='{"status": "PASS", "runs": []}')
        rc, text = self.judge()
        self.assertEqual(rc, 0, text)
        self.assertIn("1 leaf run(s), 0 FAIL, 0 divergence(s)", text)

    def test_unreadable_result_fails(self):
        for n, bad in enumerate(('{"item": "x", "se', "", "null")):
            self.leaf(f"cut{n}", text=bad)
        rc, text = self.judge()
        self.assertEqual(rc, 1, text)
        self.assertIn("4 leaf run(s), 3 FAIL", text)
        self.assertIn(os.path.join("cut0", "result.json"), text)

    def test_record_without_item_or_seed_fails(self):
        # Only a rollup ("runs") or a whole run's record ("stages") may lack them.
        self.leaf("rollup", text='{"item": "good", "status": "PASS", "runs": []}')
        self.leaf("run", text='{"status": "PASS", "stages": []}')
        self.assertEqual(self.judge()[0], 0)
        self.leaf("no_seed", text='{"item": "x", "status": "PASS"}')
        self.leaf("no_item", text='{"seed": 1, "status": "PASS"}')
        rc, text = self.judge()
        self.assertEqual(rc, 1, text)
        self.assertIn("3 leaf run(s), 2 FAIL", text)
        self.assertIn(os.path.join("no_seed", "result.json"), text)

    def test_directory_given_twice(self):
        # A run counts once, so a repeated or nested directory can't stand in for a missing run.
        for again in (self.top, self.top + os.sep, os.path.join(self.top, "1x512-sp64")):
            rc, text = self.judge("--expect", "2", tops=[self.top, again])
            self.assertEqual(rc, 1, text)
            self.assertIn("1 leaf run(s) found, 2 expected", text)
            self.assertIn("1 result(s) found again", text)
            self.assertEqual(self.judge("--expect", "1", tops=[self.top, again])[0], 0)

    def test_only_unreadable_results(self):
        top = os.path.join(self.tmp.name, "other")
        self.leaf("cut", text="{", top=top)
        rc, text = self.judge(tops=[top])
        self.assertEqual(rc, 1, text)
        self.assertIn("1 leaf run(s), 1 FAIL", text)

    def test_unknown_status_fails(self):
        # Whatever its log says: the runner did not see the run finish.
        self.leaf("killed", status="KILLED")
        self.leaf("none", status=None)
        rc, text = self.judge()
        self.assertEqual(rc, 1, text)
        self.assertIn("3 leaf run(s), 2 FAIL", text)
        rows = self.rows()
        self.assertEqual((rows["killed"]["status"], rows["killed"]["harness_status"]), ("FAIL", "KILLED"))
        self.assertEqual(rows["none"]["status"], "FAIL")
        self.assertEqual(rows["good"]["status"], "PASS")

    def test_expected_count(self):
        self.assertEqual(self.judge("--expect", "1")[0], 0)
        for n in ("0", "2"):
            rc, text = self.judge("--expect", n)
            self.assertEqual(rc, 1, text)
            self.assertIn(f"1 leaf run(s) found, {n} expected", text)

    def test_run_directory_without_a_leaf_fails(self):
        # A misspelt or empty directory beside a good one.
        rc, text = self.judge(tops=[self.top, self.top + "x"])
        self.assertEqual(rc, 1, text)
        self.assertIn(f"no leaf result.json under {self.top}x", text)
        self.assertEqual(self.judge(tops=[self.top + "x"])[0], 2)

    def test_sweep(self):
        # The sweep gives judge_run.py its number of runs, and no run at all is an error.
        root = os.path.join(self.tmp.name, "harness")
        os.makedirs(os.path.join(root, "tools", "dv"))
        with open(os.path.join(root, "tools", "dv", "run_dv.py"), "w", encoding="utf-8"):
            pass

        def run(*args):
            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = sweep.main(["--root", root, "--dry-run", *args])
            return rc, out.getvalue() + err.getvalue()
        rc, text = run("--group", "aou_t1_slice_test", "--targets", "1x512-sp64", "2x512-tp32_64", "--seeds", "1")
        self.assertEqual(rc, 0, text)
        self.assertIn("--expect 2 ", text)
        rc, text = run("--group", "aou_mrp_test.mrp_scn-indep.2x512-tp32_64", "--targets", "1x512-sp64")
        self.assertEqual(rc, 2, text)
        self.assertIn("no scenario of", text)


if __name__ == "__main__":
    unittest.main()
