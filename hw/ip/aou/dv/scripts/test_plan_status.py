#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
"""Self-check for listyaml, gen_plan_items, plan_status and check_run.

Builds fixture plans, run lists and run directories under a temporary
directory. Run: python3 scripts/test_plan_status.py
"""

import contextlib
import csv
import io
import itertools
import json
import os
import sys
import tempfile
import time
import unittest
import unittest.mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_run  # noqa: E402
import check_testlists  # noqa: E402
import gen_plan_items  # noqa: E402
import listyaml  # noqa: E402
import plan_status  # noqa: E402

PLAN = """\
## 2. Test Plan

### 2.1 Link Activation Tests

| ID | Test File | Description | Coverage Goals | Priority | Status |
| :---- | :---- | :---- | :---- | :---- | :---- |
| 1.1 | flits_test | Handshake | FSM | P0 | 100% |
| 1.2 | flits_test | **[NEG]** Simultaneous | Concurrent | P1 | |

### 2.10 Performance Tests

| ID | Test File | Description | Coverage Goals | Priority | Status |
| :---- | :---- | :---- | :---- | :---- | :---- |
| 10.1 | tput_test | Write throughput | BW | P1 | |
| 10.10 | gh issue #64 B zero cycles | Backpressure | P1 | |

## 3. Coverage Metrics

| 3.1 | not | an | item | P0 | |
"""

ITEMS = """\
- id: '1.1'
  section: '2.1'
  section_title: Link
  title: covered item
  priority: P0
- id: '1.2'
  section: '2.1'
  section_title: Link
  title: xfail item
  priority: P1
- id: '1.3'
  section: '2.1'
  section_title: Link
  title: failing item
  priority: P1
- id: '1.4'
  section: '2.1'
  section_title: Link
  title: blocked item
  priority: P2
- id: '1.10'
  section: '2.1'
  section_title: Link
  title: not covered item
  priority: P2
- id: '1.5'
  section: '2.1'
  section_title: Link
  title: duplicate of 1.1
  priority: P1
  merged_into: '1.1'
- id: '1.6'
  section: '2.1'
  section_title: Link
  title: obsolete
  priority: P2
  dropped: not in this RTL
"""

RUNLIST = """\
schema_version = 1
[[tests]]
name = "t_pass"
module = { uvm = "t_pass" }
target = "1x512-sp64"
seed = 1
reseed = 2
args = ["+a=1", "+b=2"]
[[tests]]
name = "t_xfail"
seed = 1
reseed = 2
[[tests]]
name = "t_fail"
module = { uvm = "t_fail" }
target = "4x512-sp64"
[[tests]]
name = "t_blocked"
tags = ["blocked"]
[[tests]]
name = "t_norun"
"""
PLAN_IDS = """\
plan_ids:
  t_pass: '1.5'
  t_xfail: '1.2'
  t_fail: '1.3,1.2'
  t_blocked: '1.4'
  t_norun: '1.10,9.9'
blocked:
  t_blocked: 'BUGS/099'
"""


UID = itertools.count()


def make_run(out, build, test, args, verdict=None, log=None, run_sh=True, age=3600, rid="00"):
    d = os.path.join(out, build, f"{test}.rid.{rid}.seed.1.time.x.uid.{next(UID)}")
    os.makedirs(d)
    if run_sh:
        with open(os.path.join(d, "run.sh"), "w") as fh:
            fh.write(f"set -o pipefail\ncd {d}\n/b/simv +UVM_TESTNAME={test} +ntb_random_seed=1 "
                     f"+AXI4_FC_RPT_DIR={d} {args} 2>&1 | tee {d}/sim.log\n")
    if verdict is not None:
        with open(os.path.join(d, "verdict.txt"), "w") as fh:
            fh.write(verdict)
    if log is not None:
        p = os.path.join(d, "sim.log")
        with open(p, "w") as fh:
            fh.write(log)
        os.utime(p, (time.time() - age, time.time() - age))
    return d


class ListYaml(unittest.TestCase):
    def test_parse(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = os.path.join(tmp, "x.yaml")
            with open(p, "w") as fh:
                fh.write("# c\n- test: a  # trailing\n  plan_ids: [4.1, 4.10]\n  q: 'it''s: #x'\n"
                         "  note: >-\n    two\n    lines\n- test: b\n  plusargs: \"+x=1,2\"\n")
            e = listyaml.load(p)
            self.assertEqual(e[0], {"test": "a", "plan_ids": ["4.1", "4.10"], "q": "it's: #x", "note": "two lines"})
            self.assertEqual(listyaml.ids("4.1,4.10"), ["4.1", "4.10"])
            self.assertEqual(listyaml.ids("4.1 4.10"), ["4.1", "4.10"])
            with open(p, "w") as fh:
                fh.write(listyaml.dump([{"id": "4.10", "t": "a: b", "l": ["1.2"]}], ["id", "t", "l"]))
            self.assertEqual(listyaml.load(p), [{"id": "4.10", "t": "a: b", "l": ["1.2"]}])


class GenPlanItems(unittest.TestCase):
    def test_parse_and_correct(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = os.path.join(tmp, "plan.md")
            with open(p, "w") as fh:
                fh.write(PLAN)
            items = gen_plan_items.parse_plan(p)
            self.assertEqual([i["id"] for i in items], ["1.1", "1.2", "10.1", "10.10"])
            self.assertEqual(items[1]["title"], "[NEG] Simultaneous")
            self.assertEqual(items[3]["section"], "2.10")
            self.assertIsNone(items[3]["old_test"])
            errs = gen_plan_items.apply_corrections(items, [
                {"id": "1.2", "merged_into": "1.1", "note": "dup"},
                {"id": "10.1", "title": "new words", "note": "fixed"},
            ])
            self.assertEqual(errs, [])
            self.assertEqual(items[2]["old_title"], "Write throughput")
            errs = gen_plan_items.apply_corrections(items, [
                {"id": "10.10", "merged_into": "1.2", "note": "chain"},
                {"id": "7.7", "note": "x"}, {"id": "1.1", "title": "no note"},
            ])
            self.assertEqual(len(errs), 3)

    def test_added_item(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = os.path.join(tmp, "plan.md")
            with open(p, "w") as fh:
                fh.write(PLAN)
            items = gen_plan_items.parse_plan(p)
            errs = gen_plan_items.apply_corrections(items, [
                {"id": "1.3", "added": "AoU 8.2", "title": "new", "priority": "P2", "note": "gap"},
            ])
            self.assertEqual(errs, [])
            self.assertEqual([i["id"] for i in items], ["1.1", "1.2", "1.3", "10.1", "10.10"])
            self.assertEqual((items[2]["section_title"], items[2]["added"]), ("Link Activation Tests", "AoU 8.2"))
            errs = gen_plan_items.apply_corrections(items, [
                {"id": "1.1", "added": "x", "title": "t", "priority": "P1", "note": "exists"},
                {"id": "10.2", "added": "x", "title": "t", "priority": "P1", "note": "out of order"},
                {"id": "5.1", "added": "x", "title": "t", "priority": "P1", "note": "no section"},
            ])
            self.assertEqual(len(errs), 3)
            # An added item needs a note only once it is merged or dropped.
            errs = gen_plan_items.apply_corrections(items, [
                {"id": "1.4", "added": "x", "title": "t", "priority": "P1"},
                {"id": "1.5", "added": "x", "title": "t", "priority": "P1", "merged_into": "1.3", "note": "dup"},
                {"id": "1.6", "added": "x", "title": "t", "priority": "P1", "merged_into": "1.3"},
            ])
            self.assertEqual(errs, ["correction for 1.6 has no note"])
            by_id = {i["id"]: i for i in items}
            self.assertNotIn("note", by_id["1.4"])
            self.assertEqual(by_id["1.5"]["merged_into"], "1.3")

    def test_check_without_plan(self):
        """--check rebuilds the old plan from the output: in step with the
        corrections it passes, a changed correction makes it stale, a hand edit
        of an old-plan field breaks the digest."""
        with tempfile.TemporaryDirectory() as tmp:
            plan, corr, out = (os.path.join(tmp, n) for n in ("plan.md", "corr.yaml", "items.yaml"))
            with open(plan, "w") as fh:
                fh.write(PLAN)
            with open(corr, "w") as fh:
                fh.write("- id: '10.1'\n  title: new words\n  priority: P0\n  note: fixed\n"
                         "- id: '1.3'\n  added: AoU 8.2\n  title: new\n  priority: P2\n  note: gap\n")

            def gen(*args):
                argv = ["gen_plan_items.py", *args, "--corrections", corr, "-o", out]
                with contextlib.redirect_stdout(io.StringIO()), unittest.mock.patch.object(sys, "argv", argv):
                    try:
                        return gen_plan_items.main()
                    except SystemExit as e:
                        return e.code

            self.assertEqual(gen(plan), 0)
            text = open(out).read()
            self.assertIn("old_priority: P1", text)
            self.assertEqual(gen("--check"), 0)
            self.assertEqual(gen(plan, "--check"), 0)
            with open(corr, "a") as fh:
                fh.write("- id: '1.2'\n  merged_into: '1.1'\n  note: dup\n")
            self.assertEqual(gen("--check"), 1)
            self.assertEqual(gen(), 0)               # regenerated without the plan
            self.assertEqual(gen(plan, "--check"), 0)
            with open(out, "w") as fh:
                fh.write(text.replace("old_test: tput_test", "old_test: edited"))
            self.assertIn("edited by hand", str(gen("--check")))


class PlanStatus(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        t = self.tmp.name
        self.items = os.path.join(t, "items.yaml")
        self.rl = os.path.join(t, "rl.toml")
        self.pids = os.path.join(t, "plan_ids.yaml")
        self.out = os.path.join(t, "out")
        self.exp = os.path.join(t, "expected_fail.yaml")
        for path, text in ((self.items, ITEMS), (self.rl, RUNLIST), (self.pids, PLAN_IDS), (self.exp, "")):
            with open(path, "w") as fh:
                fh.write(text)
        o = self.out
        os.makedirs(o)
        # Plusargs order, wave and coverage arguments don't matter.
        make_run(o, "vcs-t1-1x512-sp64-cov", "t_pass", "+b=2 +a=1 +waves", "XPASS: stale entry\nPASS: log\n")
        make_run(o, "vcs-t1-1x512-sp64", "t_pass", "+a=1", "PASS: log\n")              # other plusargs
        make_run(o, "vcs-t1-4x512-sp64", "t_pass", "+a=1 +b=2", "PASS: log\n")            # other config
        make_run(o, "verilator-t1-1x512-sp64", "t_xfail", "", "XFAIL: 1 error(s), all known (BUGS/001): l\n")
        make_run(o, "vcs-t1-4x512-sp64", "t_fail", "", "FAIL: 1 unexpected error(s) in l\n  UVM_ERROR x\n")
        make_run(o, "vcs-t1-1x512-sp64", "t_xfail", "", None, run_sh=False)            # being created
        make_run(o, "vcs-t1-1x512-sp64", "t_xfail", "", None, log="UVM_INFO\n")        # unjudged
        make_run(o, "vcs-t1-4x512-sp64", "t_xfail", "", "PASS: log\n")                    # no config: any
        make_run(o, "vcs-t1-1x512-sp64", "t_norun", "", None, log="still running\n", age=0)

    def tearDown(self):
        self.tmp.cleanup()

    def run_ps(self, *extra):
        buf, err = io.StringIO(), io.StringIO()
        argv = ["--items", self.items, "--runlist", self.rl, "--plan-ids", self.pids, "--out-dir", self.out,
                "--expected", self.exp, *extra]
        with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(err):
            self.rc = plan_status.main(argv)
        return buf.getvalue(), err.getvalue()

    def statuses(self, *extra):
        out, _ = self.run_ps("--format", "csv", *extra)
        return {row[0]: row[3] for row in list(csv.reader(io.StringIO(out)))[1:]}

    def test_statuses(self):
        st = self.statuses()
        self.assertEqual(st, {"1.1": "covered", "1.2": "covered, with failures", "1.3": "failing", "1.4": "blocked",
                              "1.10": "not covered", "1.5": "merged", "1.6": "dropped"})

    def test_no_judged_run(self):
        out, err = self.run_ps("--rid", "nosuch")
        self.assertEqual((self.rc, out), (1, ""))
        self.assertIn("no judged run", err)

    def test_infra_plusargs_ignored(self):
        with open(self.rl, "a") as fh:
            fh.write('[[tests]]\nname = "t_inf"\ntarget = "1x512-sp64"\nargs = ["+k=1"]\n')
        with open(self.pids, "a") as fh:
            fh.write("plan_ids:\n  t_inf: '1.10'\n")
        make_run(self.out, "vcs-t1-1x512-sp64-fix-p", "t_inf", "+k=1 +x=2 +aou_config=1x512-sp64", "PASS: log\n")
        self.assertEqual(self.statuses()["1.10"], "not covered")
        make_run(self.out, "vcs-t1-1x512-sp64-fix-p", "t_inf",
                 f"+aou_config=1x512-sp64 +aou_scenario=t_inf.k-1 +k=1 +aou_fc_json={self.out}/fc.json +waves", "PASS: log\n")
        self.assertEqual(self.statuses()["1.10"], "covered")

    def test_xfail_only_names_bug(self):
        with open(self.rl, "a") as fh:
            fh.write('[[tests]]\nname = "t_x2"\ntarget = "4x512-sp64"\n')
        with open(self.pids, "a") as fh:
            fh.write("plan_ids:\n  t_x2: '1.4'\n")
        make_run(self.out, "vcs-t1-4x512-sp64", "t_x2", "", "XFAIL: 2 error(s), all known (BUGS/002, BUGS/003): l\n")
        out, _ = self.run_ps()
        row = next(line for line in out.splitlines() if line.startswith("| 1.4 "))
        self.assertIn("xfail-only", row)
        self.assertIn("BUGS/002, BUGS/003", row)

    def test_markdown_summary(self):
        out, err = self.run_ps()
        self.assertIn("| covered | 1 | 1 | 0 | 0 |", out)
        self.assertIn("| covered, with failures | 1 | 0 | 1 | 0 |", out)
        self.assertIn("| 2.1 Link | 5 | 1 | 0 | 1 | 0 | 1 | 1 | 1 | 1 | 1 |", out)
        self.assertIn("1 FAIL on 4x512-sp64; 1 PASS", out)
        self.assertIn("- 9.9 (rl.toml)", out)
        self.assertIn("| vcs-t1-1x512-sp64 | t_pass | +a=1 | 1 |", out)
        self.assertIn("2 unjudged", out)
        self.assertIn("1 incomplete", out)
        self.assertIn("1 covered, 0 covered, with known failures, 1 covered, with failures, 0 xfail-only, "
                      "1 failing, 1 blocked, 1 not covered", err)
        self.assertIn("t_pass +a=1 +b=2 [t1/1x512-sp64, seeds 1/2]", out)

    def test_known_failures_and_rid(self):
        with open(self.rl, "a") as fh:
            fh.write('[[tests]]\nname = "t_k"\n')
        with open(self.pids, "a") as fh:
            fh.write("plan_ids:\n  t_k: '1.10'\n")
        make_run(self.out, "vcs-t1-1x512-sp64", "t_k", "", "PASS: log\n", rid="r2")
        make_run(self.out, "vcs-t1-4x512-sp64", "t_k", "", "XFAIL: 1 error(s), all known (#131): l\n", rid="r2")
        out, _ = self.run_ps()
        row = next(line for line in out.splitlines() if line.startswith("| 1.10 "))
        self.assertIn("covered, with known failures", row)
        self.assertIn("1 XFAIL on 4x512-sp64 (#131)", row)
        self.assertEqual(self.statuses("--rid", "r2")["1.1"], "not covered")

    def test_rid_is_whole_and_builds_filter(self):
        with open(self.rl, "a") as fh:
            fh.write('[[tests]]\nname = "t_k"\n')
        with open(self.pids, "a") as fh:
            fh.write("plan_ids:\n  t_k: '1.10'\n")
        make_run(self.out, "vcs-t1-1x512-sp64", "t_k", "", "PASS: log\n", rid="r2.b")
        self.assertEqual(self.statuses("--rid", "r2.b")["1.10"], "covered")
        for args in (("--rid", "r2"), ("--rid", "r2.b", "--build", "vcs-t1-4x512-sp64")):  # neither has the run
            self.assertEqual(self.statuses(*args), {})
            self.assertEqual(self.rc, 1)

    def test_judge(self):
        log = "UVM_INFO x\n--- UVM Report Summary ---\n"
        make_run(self.out, "vcs-t1-1x512-sp64", "t_norun", "", None, log=log)
        out, _ = self.run_ps("--judge")
        self.assertIn("0 unjudged", out)
        self.assertIn("2 incomplete", out)  # no run.sh, and a log still being written
        self.assertEqual(self.statuses("--judge")["1.10"], "covered")

    def test_fc_bins(self):
        # Two fc_merged.json files (two configurations) are unioned; a merged ID reports
        # through its surviving one; illegal bins don't count, revision-tagged ones apart.
        def fc(path, hits):
            bins = {"a": {"hits": hits[0], "spec": "", "plan_ids": ["1.1"]},
                    "b": {"hits": hits[1], "spec": "", "plan_ids": ["1.1", "1.5"]},
                    "c": {"hits": 0, "spec": "v0.8", "plan_ids": ["1.1"]},
                    "d": {"hits": 3, "spec": "", "illegal": True, "plan_ids": ["1.1"]},
                    "e": {"hits": 0, "spec": "", "plan_ids": ["8.8"]}}
            with open(path, "w") as fh:
                json.dump({"groups": {"axi4.axi_tx_rp0.cg_w": {"points": {"cp": {"bins": bins}}}}}, fh)
        f1, f2 = os.path.join(self.tmp.name, "f1.json"), os.path.join(self.tmp.name, "f2.json")
        fc(f1, [1, 0])
        fc(f2, [0, 0])
        out, _ = self.run_ps("--fc", f1, "--fc", f2)
        row = next(line for line in out.splitlines() if line.startswith("| 1.1 | covered item"))
        self.assertIn("| 1/2 (+0/1 v0.8) | axi4.*.cg_w.cp 1/2 | axi4.axi_tx_rp0.cg_w.cp b |", row)
        self.assertIn("- 8.8 (coverage bins)", out)
        # The live items no bin names are listed; the merged 1.5 and a dropped item aren't.
        page = out.split("## Items no coverage bin names")[1].split("\n## ")[0]
        ids = [line.split(" | ")[0][2:] for line in page.splitlines() if line.startswith("| ") and "| ID" not in line]
        active = [i for i, s in self.statuses().items() if s in plan_status.STATUSES]
        self.assertEqual(sorted(ids), sorted(i for i in active if i != "1.1"))
        self.assertIn(f"{len(ids)} of {len(active)} items (", page)
        self.assertIn("Computed from 1 coverage groups in 2 file(s)", page)
        self.assertEqual(self.rc, 0)
        # Coverage without a group would list every item: refused.
        with open(f1, "w") as fh:
            json.dump({"groups": {}}, fh)
        out, err = self.run_ps("--fc", f1)
        self.assertEqual((self.rc, out), (1, ""))
        self.assertIn("no coverage group", err)
        out, _ = self.run_ps()
        self.assertNotIn("Coverage behind", out)
        self.assertNotIn("Items no coverage bin names", out)

    def test_merged_own_evidence(self):
        # A merged item reports "<status> via <survivor>" with the evidence of its own
        # case: the scenarios that list its ID, and with --fc the bins that name it.
        with open(self.items, "a") as fh:
            fh.write("- id: '1.7'\n  section: '2.1'\n  section_title: Link\n  title: bare duplicate\n"
                     "  priority: P2\n  merged_into: '1.1'\n")
        out, err = self.run_ps()
        row = next(line for line in out.splitlines() if line.startswith("| 1.5 "))
        self.assertIn("| merged | covered via 1.1; own evidence: 1 PASS: t_pass", row)
        row = next(line for line in out.splitlines() if line.startswith("| 1.7 "))
        self.assertIn("| merged | covered via 1.1; no evidence of its own |", row)
        self.assertIn("2 merged items report through their surviving ID, 1 of them with evidence of their own", out)
        self.assertIn("## Merged items with no evidence of their own\n\nNo passing scenario lists them: 1.7.", out)
        self.assertIn("(2 merged, 1 with evidence of their own; 1 dropped)", err)
        self.assertEqual(self.statuses()["1.1"], "covered")    # the merged ID still counts for 1.1
        f = os.path.join(self.tmp.name, "f.json")
        bins = {"a": {"hits": 2, "spec": "", "plan_ids": ["1.1", "1.7"]},
                "b": {"hits": 0, "spec": "", "plan_ids": ["1.1", "1.7"]}}
        with open(f, "w") as fh:
            json.dump({"groups": {"l3.cg_x": {"points": {"cp": {"bins": bins}}}}}, fh)
        out, _ = self.run_ps("--fc", f)
        row = next(line for line in out.splitlines() if line.startswith("| 1.7 | 2.1 Link"))
        self.assertIn("covered via 1.1; own evidence: bins 1/2 hit (holes: l3.cg_x.cp b)", row)
        row = next(line for line in out.splitlines() if line.startswith("| 1.7 | bare"))
        self.assertIn("| merged | 1/2 |", row)
        bins["a"]["hits"] = 0
        with open(f, "w") as fh:
            json.dump({"groups": {"l3.cg_x": {"points": {"cp": {"bins": bins}}}}}, fh)
        out, _ = self.run_ps("--fc", f)
        self.assertIn("No passing scenario lists them and no hit bin names them: 1.7.", out)


class CheckTestlistPlanIds(unittest.TestCase):
    def test_merged_accepted_unknown_and_dropped_not(self):
        with tempfile.TemporaryDirectory() as t:
            items = os.path.join(t, "items.yaml")
            with open(items, "w") as fh:
                fh.write(ITEMS)
            problems = []
            check_testlists.check_plan_ids({"plan_ids": {"a": "1.1,1.5", "b": "1.6,9.9"}}, problems, items)
            self.assertEqual(problems, ["plan_ids.yaml: b: plan ID 1.6 is dropped (not in this RTL)",
                                        "plan_ids.yaml: b: plan ID 9.9 is not an item of the plan"])


class BuildKey(unittest.TestCase):
    def test_hyphenated_configs(self):
        for build, want in (("vcs-t1-1x512-sp64-cov", ("t1", "1x512-sp64")),
                            ("verilator-t1-2xmix-tp64_128", ("t1", "2xmix-tp64_128")),
                            ("vcs-reg-4xmix4211-sp128-cov-fix-p", ("reg", "4xmix4211-sp128")),
                            ("vcs-t1-2x512-tp32_64-noaxi", ("t1", "2x512-tp32_64-noaxi")),
                            ("vcs-t1-4x512-sp64-assert-axi4pc", ("t1", "4x512-sp64-assert")),
                            ("vcs-l3_unit", ("l3_unit", "")), ("vcs", ("", ""))):
            self.assertEqual(plan_status.build_key(build), want, build)


class CheckRun(unittest.TestCase):
    EXPECTED = ("- test: t\n  bug: B1\n  check: 'R1: cut'\n  seed_dependent: true\n"
                "- test: t\n  bug: B1\n  check: 'V8: stall'\n  requires: B1\n  seed_dependent: true\n"
                "- test: t\n  bug: B2\n  check: 'V8: stall'\n  requires: B2\n  seed_dependent: true\n")

    def judge(self, *errors):
        log = "".join(f"UVM_ERROR x @ 1: r [c] {e}\n" for e in errors) + "--- UVM Report Summary ---\n"
        with tempfile.TemporaryDirectory() as t:
            path = os.path.join(t, "ef.yaml")
            with open(path, "w") as fh:
                fh.write(self.EXPECTED)
            lines = check_run.judge(log, "sim.log", path, "t")
            return next(x for x in lines if x.startswith(("PASS", "XFAIL", "FAIL")))

    def test_follow_on_needs_its_bug(self):
        self.assertTrue(self.judge("V8: stall").startswith("FAIL"))

    def test_follow_on_with_specific(self):
        self.assertEqual(self.judge("V8: stall", "R1: cut"), "XFAIL: 2 error(s), all known (B1): sim.log")

    def test_specific_alone(self):
        self.assertTrue(self.judge("R1: cut").startswith("XFAIL"))


if __name__ == "__main__":
    unittest.main(verbosity=1)
