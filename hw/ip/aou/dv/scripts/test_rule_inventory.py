#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
"""Self-test of scripts/rule_inventory.py's run selection: python3 scripts/test_rule_inventory.py"""

import contextlib
import io
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rule_inventory  # noqa: E402

BUILD = "vcs-t1-1x512-sp64"


def run_dir(root, rid, test="t", seed=1, checks=1, build=BUILD):
    d = os.path.join(root, build, f"{test}.rid.{rid}.seed.{seed}.time.2026.10.26-10.00.00.uid.1")
    os.makedirs(d)
    with open(os.path.join(d, "sim.log"), "w", encoding="utf-8") as fh:
        fh.write(f"RULE-LEDGER AOU-R1 some_chk checks={checks} fires=0\n")
    with open(os.path.join(d, "verdict.txt"), "w", encoding="utf-8") as fh:
        fh.write("PASS\n")


class Select(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.out = self.tmp.name
        # rids sharing a prefix: a, a.b (dotted), ab; checks tell them apart.
        run_dir(self.out, "a", checks=1)
        run_dir(self.out, "a.b", checks=10)
        run_dir(self.out, "ab", checks=100)
        run_dir(self.out, "a", seed=2, checks=1000, build="vcs-t1-1x512-sp64-axi4pc-nowaves")

    def tearDown(self):
        self.tmp.cleanup()

    def checks(self, rids):
        led, nruns, matched = rule_inventory.scan(self.out, rids)
        return led[("AOU-R1", "some_chk")]["checks"], nruns, matched

    def test_rid_of(self):
        self.assertEqual(rule_inventory.rid_of("/o/b/t.rid.a.b.seed.3.time.x"), "a.b")
        self.assertEqual(rule_inventory.rid_of("/o/b/t.rid.a.seed.3.time.x"), "a")
        self.assertIsNone(rule_inventory.rid_of("/o/b/t.rid.a"))

    def test_all(self):
        self.assertEqual(self.checks(None)[:2], (1111, 4))

    def test_exact(self):
        self.assertEqual(self.checks(["a"]), (1001, 2, {"a": 2}))
        self.assertEqual(self.checks(["a.b"]), (10, 1, {"a.b": 1}))
        self.assertEqual(self.checks(["ab"]), (100, 1, {"ab": 1}))
        self.assertEqual(self.checks(["a", "ab"])[:2], (1101, 3))

    def main(self, *args):
        outp = os.path.join(self.out, "inv.md")
        err = io.StringIO()
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
            rc = rule_inventory.main(["--out-dir", self.out, "-o", outp, *args])
        return rc, os.path.exists(outp), err.getvalue()

    def test_unknown_rid_is_an_error(self):
        # No run of rid "a." or "" (an empty selection never means "all").
        for rid in ("zz", "a.", ""):
            rc, wrote, err = self.main("--rid", rid)
            self.assertEqual((rc, wrote), (1, False), rid)
            self.assertIn("nothing written", err)
        rc, wrote, _ = self.main("--rid", "a", "--rid", "zz")
        self.assertEqual((rc, wrote), (1, False))

    def test_known_rid_writes(self):
        rc, wrote, _ = self.main("--rid", "a.b")
        self.assertEqual((rc, wrote), (0, True))
        with open(os.path.join(self.out, "inv.md"), encoding="utf-8") as fh:
            self.assertIn("Runs with a ledger: 1.", fh.read())


if __name__ == "__main__":
    unittest.main()
