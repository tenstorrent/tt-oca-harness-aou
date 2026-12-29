#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
"""Self-check for perf_report's comparison with MAS Table 8.

Builds run directories under a temporary directory. Run:
python3 scripts/test_perf_report.py
"""

import os
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import perf_report as pr  # noqa: E402

ARGS = "simv +perf_mode=rxlat +perf_l3_one_msg=1 +perf_w_before_aw=1\n"


class Table8(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.out = tmp.name

    def run_dir(self, name="a", build="vcs-t1-1x1024-sp128-axi4pc", verdict="PASS", args=ARGS,
                rid="r1", drop=(), **change):
        d = os.path.join(self.out, build, f"aou_perf_test.{name}.rid.{rid}.seed.1")
        os.makedirs(d)
        vals = {}
        for _, tx, rx, tx_m, rx_m in pr.TABLE8:
            vals[tx_m] = tx
            vals[rx_m] = rx
        for k, v in change.items():
            vals[pr.TABLE8[int(k[1])][3 if k[0] == "t" else 4]] = v
        for name_, text in (("verdict.txt", verdict), ("run.sh", args),
                            ("perf.txt", "".join(f"{k} {v}\n" for k, v in vals.items()
                                                 if k not in drop))):
            with open(os.path.join(d, name_), "w", encoding="utf-8") as fh:
                fh.write(text)

    def text(self, rid=None):
        return "\n".join(pr.table8_section(self.out, rid))

    def test_equal(self):
        self.run_dir()
        t = self.text()
        self.assertEqual(t.count("| equal |"), 5)
        self.assertIn("Every figure equals", t)

    def test_one_part_differs(self):
        self.run_dir(r2=10)
        t = self.text()
        self.assertIn("| AW, WriteReq | 3 | 3.00 | 9 | 10.00 | 12 | 13.00 | DIFFERS (+1.00) |", t)
        self.assertEqual(t.count("| equal |"), 4)
        self.assertIn("1 of 5 channels", t)

    def test_differences_that_cancel(self):
        self.run_dir(t0=4, r0=4)
        self.assertIn("DIFFERS (+0.00)", self.text())

    def test_runs_that_cancel(self):
        self.run_dir("a", t4=3)
        self.run_dir("b", t4=5)
        self.assertIn("DIFFERS (+0.00)", self.text())

    def test_missing_metric(self):
        self.run_dir(drop=(pr.TABLE8[1][3],))
        t = self.text()
        self.assertIn("not measured", t)
        self.assertNotIn("Every figure equals", t)

    def test_other_runs_are_left_out(self):
        self.run_dir("fail", verdict="FAIL: x", t0=9)
        self.run_dir("args", args="simv +perf_mode=rxlat\n", t0=9)
        self.run_dir("cfg", build="vcs-t1-1x512-sp64-axi4pc", t0=9)
        self.run_dir("nxt", build="vcs-t1-1x1024-sp128-nxt-axi4pc", t0=9)
        self.assertIn("No passing run", self.text())
        self.run_dir("ok", build="vcs-t1-1x1024-sp128")
        self.assertEqual(self.text().count("| equal |"), 5)

    def test_rid(self):
        self.run_dir("a", rid="r1")
        self.run_dir("b", rid="r2", t0=9)
        self.assertIn("Every figure equals", self.text("r1"))
        self.assertIn("DIFFERS", self.text("r2"))


if __name__ == "__main__":
    unittest.main()
