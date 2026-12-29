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
import unittest.mock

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
        led, nruns, _counted, matched = rule_inventory.scan(self.out, rids)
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

    def test_check(self):
        # An inventory just written agrees with the rules files. A rule missing from it, one too
        # many, another scope, checker or wording do not; another evidence count does.
        inv = os.path.join(self.out, "inv.md")
        self.assertEqual(self.main("--rid", "a")[0], 0)
        self.assertEqual(self.main("--check")[0], 0)
        with open(inv, encoding="utf-8") as fh:
            good = fh.read()
        r1 = next(ln for ln in good.splitlines() if ln.startswith("| AOU-R1 |"))
        cells = r1.split(" | ")
        self.assertEqual(cells[1], "DUT")
        axi = next(ln for ln in good.splitlines() if ln.startswith("| AXI-R01 |"))
        for old, new, want in ((r1 + "\n", "", 1),
                               (axi + "\n", "", 1),
                               (r1, r1 + "\n" + r1.replace("AOU-R1", "AOU-R99"), 1),
                               (r1, r1.replace("| DUT |", "| MODEL |"), 1),
                               (r1, r1.replace(f"| {cells[3]} |", "| no_chk |"), 1),
                               (r1, r1.replace(cells[2], "other words"), 1),
                               (axi, axi.replace("| 0 |  |", "| 7 |  |"), 0)):
            self.assertNotEqual(old, new)
            with open(inv, "w", encoding="utf-8") as fh:
                fh.write(good.replace(old, new, 1))
            self.assertEqual(self.main("--check")[0], want, new)

    def test_refresh(self):
        # A refresh keeps the evidence and the totals, brings back a missing rule with none, and
        # drops the evidence of a rule whose checker changed; then --check agrees.
        d = os.path.join(self.out, BUILD, "neg.rid.a.seed.9.time.x")
        os.makedirs(d)
        with open(os.path.join(d, "sim.log"), "w", encoding="utf-8") as fh:
            fh.write("RULE-LEDGER AOU-R3 aou_unpacker checks=7 fires=2\n"
                     "RULE-LEDGER AOU-R9 aou_unpacker checks=4 fires=0\n"
                     "RULE-LEDGER AXI-R01 aou_axi_monitor checks=5 fires=1\n"
                     # FDI-R24 is "via FDI-M01", whose own row names no test.
                     "RULE-LEDGER FDI-M01 aou_bringup_model checks=3 fires=0\n")
        with open(os.path.join(d, "verdict.txt"), "w", encoding="utf-8") as fh:
            fh.write("PASS\n")
        inv = os.path.join(self.out, "inv.md")
        self.main("--rid", "a")
        with open(inv, encoding="utf-8") as fh:
            good = fh.read()
        self.assertIn("negative: neg (2)", good)
        self.assertEqual(self.main("--refresh")[0], 0)
        with open(inv, encoding="utf-8") as fh:
            self.assertEqual(fh.read(), good)
        rows = {ln.split(" | ")[0]: ln for ln in good.splitlines() if ln.startswith("| A")}
        with open(inv, "w", encoding="utf-8") as fh:
            fh.write(good.replace(rows["| AXI-R01"] + "\n", "").replace(
                rows["| AOU-R3"], rows["| AOU-R3"].replace("| aou_unpacker |", "| old_chk |")))
        self.assertEqual(self.main("--check")[0], 1)
        self.assertEqual(self.main("--refresh")[0], 0)
        self.assertEqual(self.main("--check")[0], 0)
        with open(inv, encoding="utf-8") as fh:
            new = {ln.split(" | ")[0]: ln for ln in fh if ln.startswith("| A")}
        self.assertIn("| 0 |  |", new["| AXI-R01"])
        # AOU-R10 is "via AOU-R3", so it loses its evidence with that rule.
        for rule in ("| AOU-R3", "| AOU-R10"):
            self.assertIn("| 0 |  | never runs |", new[rule])
        self.assertIn("| neg | 4 |  | hit |", new["| AOU-R9"])

    def test_never(self):
        # Never evaluated: no ledger line, or checks=0, whatever the family; a "via" rule follows
        # its target. Rules held by construction, not checked or N/A have nothing to evaluate.
        rules = os.path.join(self.out, "rules.csv")
        with open(rules, "w", encoding="utf-8") as fh:
            fh.write("rule,checker,secondary,scope,description,reference\n"
                     "AOU-R1,some_chk,,DUT,seen,x\nAOU-R2,via AOU-R1,,DUT,seen via,x\n"
                     "AXI-R1,axi_chk,,DUT,no line,x\nAXI-R2,via AXI-R1,,MODEL,via unseen,x\n"
                     "REG-R1,reg_chk,,DUT,zero checks,x\nREG-R2,reg_chk,,DUT,register bench,x\n"
                     "FDI-R1,by construction (drv),,MODEL,held,x\nT1-X,n/a,,N/A,none,x\n"
                     "DP-R1,not checked,,DUT,open,x\nT1-F,t_chk,,DUT,failing run only,x\n"
                     "T1-U,u_chk,,MODEL,unit bench only,x\nT1-P,p_chk,,DUT,run with an XPASS note,x\n")
        # A VIP home of the test's own, so the counts don't follow the real model's rules.
        # FDI-R59 is on a signal this DUT has no pin for, so it is N/A here.
        vip = os.path.join(self.out, "vip")
        os.makedirs(vip)
        with open(os.path.join(vip, "rules.csv"), "w", encoding="utf-8") as fh:
            fh.write("rule,checker,secondary,scope,description,reference\n"
                     "FDI-R2,fdi_chk,,PL,VIP rule not seen,x\nFDI-R59,fdi_chk,,PL,no pin,x\n")
        d = os.path.join(self.out, "vcs-reg-1x512-sp64", "r.rid.a.seed.1.time.x")
        os.makedirs(d)
        with open(os.path.join(d, "sim.log"), "w", encoding="utf-8") as fh:
            fh.write("RULE-LEDGER REG-R1 reg_chk checks=0 fires=0\nRULE-LEDGER REG-R2 reg_chk checks=4 fires=0\n")
        with open(os.path.join(d, "verdict.txt"), "w", encoding="utf-8") as fh:
            fh.write("PASS\n")
        d = os.path.join(self.out, BUILD, "f.rid.a.seed.1.time.x")
        os.makedirs(d)
        with open(os.path.join(d, "sim.log"), "w", encoding="utf-8") as fh:
            fh.write("RULE-LEDGER T1-F t_chk checks=5 fires=1\n")
        with open(os.path.join(d, "verdict.txt"), "w", encoding="utf-8") as fh:
            fh.write("FAIL: x\n")
        for build, test, line, verdict in (
                ("vcs-l3_unit", "u", "RULE-LEDGER T1-U u_chk checks=5 fires=0\n", "PASS u\n"),
                (BUILD, "p", "RULE-LEDGER T1-P p_chk checks=5 fires=0\n", "XPASS: review the entry\nPASS p\n")):
            d = os.path.join(self.out, build, f"{test}.rid.a.seed.1.time.x")
            os.makedirs(d)
            with open(os.path.join(d, "sim.log"), "w", encoding="utf-8") as fh:
                fh.write(line)
            with open(os.path.join(d, "verdict.txt"), "w", encoding="utf-8") as fh:
                fh.write(verdict)
        led, nruns, counted, _ = rule_inventory.scan(self.out, ["a"])
        # Two runs of setUp(), the register run and the one with the XPASS note count; the
        # failing and the unit-bench run are read, but their evaluations don't.
        self.assertEqual((nruns, counted), (6, 4))
        never, apart = rule_inventory.never_evaluated(rule_inventory.load_rules(rules, [vip]), led)
        self.assertEqual([r["rule"] for r, _ in never],
                         ["AXI-R1", "AXI-R2", "REG-R1", "T1-F", "T1-U", "FDI-R2"])
        self.assertEqual([r["rule"] for r, _ in apart], ["FDI-R1", "DP-R1"])
        page = os.path.join(self.out, "never.md")
        with unittest.mock.patch.object(rule_inventory.sim_cfg, "vip_homes", return_value=[vip]):
            rc, wrote, _ = self.main("--rules", rules, "--rid", "a", "--never", page)
            self.assertEqual((rc, wrote), (0, False))
            with open(page, encoding="utf-8") as fh:
                text = fh.read()
            self.assertIn("6 of 12 rules", text)
            self.assertIn("rule ledgers of 4 T1 and register-bench runs", text)
            # Without the register bench's build, its rule is never evaluated either.
            self.main("--rules", rules, "--rid", "a", "--build", BUILD, "--never", page)
            with open(page, encoding="utf-8") as fh:
                self.assertIn("7 of 12 rules", fh.read())
            # Only a unit bench's run: nothing counts, so there is no page to write.
            os.remove(page)
            rc, _, err = self.main("--rules", rules, "--rid", "a", "--build", "vcs-l3_unit", "--never", page)
            self.assertEqual((rc, os.path.exists(page)), (1, False))
            self.assertIn("nothing written", err)

    def test_ledger_at_the_end_of_a_long_log(self):
        log = os.path.join(self.out, "long.log")
        with unittest.mock.patch.object(rule_inventory, "TAIL", 200):
            with open(log, "w", encoding="utf-8") as fh:
                fh.write("x\n" * 500 + "RULE-LEDGER AOU-R1 c checks=1 fires=0\n")
            self.assertEqual(len(rule_inventory.ledger_lines(log)), 1)
            with open(log, "a", encoding="utf-8") as fh:
                fh.write("x\n" * 500)     # not in the tail: the whole file is read
            self.assertEqual(len(rule_inventory.ledger_lines(log)), 1)

    def test_nothing_read_writes_nothing(self):
        for args in (("--build", "no-such-build"), ("--out-dir", self.out + "/none")):
            rc, wrote, err = self.main(*args)
            self.assertEqual((rc, wrote), (1, False), args)
            self.assertIn("nothing written", err)

    def test_known_rid_writes(self):
        rc, wrote, _ = self.main("--rid", "a.b")
        self.assertEqual((rc, wrote), (0, True))
        with open(os.path.join(self.out, "inv.md"), encoding="utf-8") as fh:
            self.assertIn("Runs with a ledger: 1.", fh.read())

    def test_axi_rules_listed(self):
        # The port monitor's rules, with fires from a bench that has no DUT; the
        # scoreboard's AXI-S rules keep no ledger and stay out.
        d = os.path.join(self.out, "vcs-axi_selftest", "neg.rid.a.seed.1.time.x")
        os.makedirs(d)
        with open(os.path.join(d, "sim.log"), "w", encoding="utf-8") as fh:
            fh.write("RULE-LEDGER AXI-R01 aou_axi_monitor checks=5 fires=2\n")
        with open(os.path.join(d, "verdict.txt"), "w", encoding="utf-8") as fh:
            fh.write("PASS\n")
        self.main("--rid", "a")
        with open(os.path.join(self.out, "inv.md"), encoding="utf-8") as fh:
            rows = {ln.split("|")[1].strip(): ln for ln in fh if ln.startswith("| ")}
        self.assertIn("| 0 | negative: neg (2) |", rows["AXI-R01"])
        self.assertIn("AXI-R19", rows)
        self.assertNotIn("AXI-S01", rows)


if __name__ == "__main__":
    unittest.main()
