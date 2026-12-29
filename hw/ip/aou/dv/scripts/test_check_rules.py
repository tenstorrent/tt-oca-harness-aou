#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
"""Self-test of the rule-list checks, the bench's and the UCIe FDI model's own:
python3 scripts/test_check_rules.py"""

import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_rules  # noqa: E402
import rule_inventory  # noqa: E402
import sim_cfg  # noqa: E402

HEAD = "rule,checker,secondary,scope,description,reference\n"


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text)


class Rules(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.bench = os.path.join(self.tmp.name, "bench")
        self.rules = os.path.join(self.bench, "rules.csv")
        write(self.rules, HEAD + "FDI-M01,chk,,DUT,d,r\nREG-R01,seq,,DUT,d,r\n")
        write(os.path.join(self.bench, "a.sv"), '// FDI-R01 too\ns = "FDI-M01: x";\n')

    def tearDown(self):
        self.tmp.cleanup()

    def vip(self, where, rows="FDI-R01,mon,,PL,d,r\n", code='s = "FDI-R01";\n'):
        home = os.path.join(self.tmp.name, where)
        write(os.path.join(home, "rules.csv"), HEAD + rows)
        write(os.path.join(home, "uvm", "m.sv"), code)
        return home

    def bench_errors(self, *vips):
        return check_rules.check(self.rules, self.bench, vips)[0]

    def vip_run(self, home):
        script = os.path.join(sim_cfg.vip_homes()[0], "scripts", "check_rules.py")
        r = subprocess.run([sys.executable, "-I", script, "--home", home], capture_output=True,
                           text=True, check=False)
        return r.returncode, r.stderr

    def test_vip_inside_and_outside_the_bench(self):
        for where in ("bench/vip/m", "elsewhere/m"):
            self.assertEqual(self.bench_errors(self.vip(where)), [], where)

    def test_reference_needs_the_vips_row(self):
        self.assertIn("FDI-R01 is referenced", self.bench_errors()[0])

    def test_rule_in_both_lists(self):
        home = self.vip("m", "FDI-R01,mon,,PL,d,r\nFDI-M01,mon,,PL,d,r\n")
        self.assertIn("FDI-M01 has more than one row", self.bench_errors(home)[0])

    def test_field_count(self):
        # An unquoted comma, a missing field, and a comma quoted as it should be, in each list.
        for row, fields in (("FDI-R01,mon,,PL,a, b,r\n", 7), ("FDI-R01,mon,,PL,d\n", 5),
                            ('FDI-R01,mon,,PL,"a, b",r\n', None)):
            errs = self.bench_errors(self.vip(f"m{fields}", row))
            self.assertEqual(len(errs), 1 if fields else 0, errs)
            if fields:
                self.assertIn(f"line 2: FDI-R01 has {fields} fields, the header 6", errs[0])
        write(self.rules, HEAD + "FDI-M01,chk,,DUT,d, e,r\nREG-R01,seq,,DUT,d,r\n")
        self.assertIn("FDI-M01 has 7 fields", self.bench_errors(self.vip("m"))[0])

    def test_vip_clean(self):
        self.assertEqual(self.vip_run(self.vip("m")), (0, ""))

    def test_vip_errors(self):
        for rows, code, msg in (
                ("", 's = "FDI-R01";\n', "has no rows"),
                ("FDI-R01,mon,,PL,d,r\n", 's = "FDI-R01 FDI-R011";\n', "FDI-R011 has no row"),
                ("FDI-R01,mon,,PL,d,r\n", '// "FDI-R01"\n', "never emitted"),
                ("FDI-R01,mon,,DUT,d,r\n", 's = "FDI-R01";\n', "scope 'DUT'"),
                ("FDI-R01,mon,,PL,d,r, s\n", 's = "FDI-R01";\n', "number of fields"),
                ("FDI-R01,mon,,PL,d\n", 's = "FDI-R01";\n', "number of fields"),
                ("FDI-R01,mon,,PL,d,r\nFDI-R01,mon,,PL,d,r\n", 's = "FDI-R01";\n', "more than one row")):
            rc, err = self.vip_run(self.vip("m", rows, code))
            self.assertEqual(rc, 1, msg)
            self.assertIn(msg, err)

    def test_vip_self_test_does_not_emit(self):
        home = self.vip("m", code="\n")
        write(os.path.join(home, "dv", "t.sv"), 's = "FDI-R01";\n')
        self.assertIn("never emitted", self.vip_run(home)[1])

    def test_inventory_merges_the_vips_rules(self):
        home = self.vip("m", "FDI-R04,not checked,,PL,d,r\nFDI-R05,mon,,Adapter,d,r\n")
        rules = rule_inventory.load_rules(self.rules, [home])
        self.assertEqual(sorted(rules), ["FDI-M01", "FDI-R04", "FDI-R05", "REG-R01"])
        self.assertEqual((rules["FDI-R04"]["checker"], rules["FDI-R04"]["scope"]),
                         ("via AOU-R3", "DUT"))
        self.assertEqual(rules["FDI-R05"]["scope"], "MODEL")


if __name__ == "__main__":
    unittest.main()
