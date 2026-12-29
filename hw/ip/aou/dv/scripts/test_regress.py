#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
"""Self-check for regress.py (make regress).

A fake `make` on PATH stands in for make build, make run and the query targets:
it logs every call, builds nothing, and prints what the real flow prints (the run
directory, check_run.py's verdict). regress.py drives the real run_list.py over
the real sim configs and testlists, restricted with --items so a run takes
seconds. Nothing is simulated and nothing goes to LSF. Run:
python3 scripts/test_regress.py
"""

import argparse
import contextlib
import csv
import glob
import io
import os
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest
import unittest.mock

SCRIPTS = os.path.dirname(os.path.abspath(__file__))
REGRESS = os.path.join(SCRIPTS, "regress.py")
UVM_ROOT = os.path.dirname(SCRIPTS)


def planned(tb, testlist, items):
    """The test of each run run_list.py plans on 1x512-sp64 (its --dry-run), so the expected
    counts follow the testlists instead of being written into this test."""
    p = subprocess.run([sys.executable, "-I", os.path.join(SCRIPTS, "run_list.py"), "--tb", tb,
                        "--target", "1x512-sp64", "--dry-run", os.path.join(UVM_ROOT, testlist),
                        "--items", *items.split()], capture_output=True, text=True, check=True)
    return [ln.split()[1] for ln in p.stdout.splitlines() if ln.startswith("run ")]

FAKE_MAKE = textwrap.dedent("""\
    #!/usr/bin/env python3
    import os, sys
    v = dict(a.split("=", 1) for a in sys.argv[1:] if "=" in a and not a.startswith("-"))
    goal = next(a for a in sys.argv[1:] if "=" not in a and not a.startswith("-"))
    with open(os.environ["FAKE_LOG"], "a") as fh:
        fh.write(goal + " " + " ".join(f"{k}={v[k]}" for k in sorted(v)) + "\\n")
    if goal in ("stale-check", "job-hooks"):
        sys.exit(0)
    if goal == "lsf-bsub":
        print("bsub -K -q normal -env all")
        sys.exit(0)
    tb = v.get("TB", "t1")
    name = v.get("SIM", "vcs") + "-" + tb
    if tb in ("t1", "reg"):
        name += "-" + v.get("CONFIG", "1x512-sp64")
    name += "-cov" if v.get("COV") == "1" else ""
    name += "-assert" if v.get("RTL_ASSERT") == "1" else ""
    name += "-xprop-" + v["XPROP"] if v.get("XPROP") else ""
    if goal == "build-name":
        print(name)
        sys.exit(0)
    if goal == "build":
        sys.exit(1 if name in os.environ.get("FAKE_BUILD_FAIL", "").split() else 0)
    if goal == "run":
        test = v["TEST"]
        run_dir = os.path.join(v["OUT_DIR"], f"{test}.rid.{v['RID']}.seed.{v['SEED']}.uid.{os.getpid()}")
        os.makedirs(run_dir)
        print("Run directory: " + run_dir, flush=True)
        if test in os.environ.get("FAKE_XPASS", "").split():
            print("XPASS: expected failure did not occur; review the entry")
        print(("FAIL" if test in os.environ.get("FAKE_FAIL", "").split() else "PASS") + " " + test)
        sys.exit(0)
    sys.exit("fake make: unknown goal " + goal)
""")


class Regress(unittest.TestCase):

    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.bin = os.path.join(self.dir, "bin")
        os.makedirs(self.bin)
        path = os.path.join(self.bin, "make")
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(FAKE_MAKE)
        os.chmod(path, 0o700)
        self.out = os.path.join(self.dir, "out")
        self.log = os.path.join(self.dir, "make.log")
        self.env = {k: v for k, v in os.environ.items() if k not in ("MAKEFLAGS", "MFLAGS", "MAKELEVEL", "LSF")}
        self.env.update(PATH=self.bin + os.pathsep + os.environ["PATH"], MAKE=path, FAKE_LOG=self.log)

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def regress(self, *argv, **env):
        e = dict(self.env, **env)
        return subprocess.run([sys.executable, REGRESS, "--out-root", self.out, "--lsf", "0", "-j", "4",
                               "--configs", "1x512-sp64", *argv], env=e, capture_output=True, text=True,
                              check=False, timeout=600)

    def calls(self, goal):
        try:
            with open(self.log, encoding="utf-8") as fh:
                return [ln.split(" ", 1)[1].strip() for ln in fh if ln.startswith(goal + " ")]
        except FileNotFoundError:
            return []

    def test_dry_run_verilator(self):
        p = self.regress("--sim", "verilator", "--rid", "d1", "--dry-run")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("assert: skipped", p.stdout)
        self.assertIn("xprop: X-propagation builds need SIM=vcs; skipped", p.stdout)
        self.assertIn("# build: 5 job(s)", p.stdout)     # t1, reg, t1 -assert, l3_unit, axi_selftest
        self.assertIn("run(s) in all", p.stdout)
        self.assertEqual(self.calls("build"), [])
        self.assertEqual(self.calls("run"), [])
        self.assertFalse(os.path.exists(os.path.join(self.out, "regress")))

    def test_dry_run_vcs_cov(self):
        p = self.regress("--sim", "vcs", "--rid", "d2", "--cov", "1", "--dry-run")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("RTL_ASSERT=1", p.stdout)
        self.assertIn("TB=t1 COV=1 CONFIG=1x512-sp64", p.stdout)
        self.assertIn("TB=l3_unit COV=0", p.stdout)
        self.assertIn("cov_report SIM=vcs TB=t1 COV=1 CONFIG=1x512-sp64 COV_RID=d2", p.stdout)
        self.assertIn("--union", p.stdout)
        self.assertIn("COV_EL=cov/config/vcs/cov_exclude.el", p.stdout)

    def test_items_skip_benches_without_them(self):
        p = self.regress("--sim", "vcs", "--rid", "d3", "--items", "smoke", "--dry-run")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("assert-1x512-sp64: none of ITEMS", p.stdout)
        self.assertIn("--items smoke", p.stdout)

    def test_lists_selection(self):
        p = self.regress("--sim", "vcs", "--rid", "d4", "--dry-run")
        self.assertIn("testlists/perf.toml", p.stdout)          # the default runs every list
        p = self.regress("--sim", "vcs", "--rid", "d4", "--lists", "all,-perf", "--dry-run")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn("perf.toml", p.stdout)
        self.assertIn("testlists/errors.toml", p.stdout)
        self.assertIn("testlists/registers.toml", p.stdout)
        p = self.regress("--sim", "vcs", "--rid", "d4", "--lists", "errors,link", "--dry-run")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("testlists/link.toml testlists/errors.toml", p.stdout)
        self.assertIn("reg-1x512-sp64: none of its testlists", p.stdout)
        self.assertIn("# build: 1 job(s)", p.stdout)
        self.assertNotEqual(self.regress("--lists", "bogus", "--dry-run").returncode, 0)
        p = self.regress("--lists=-perf", "--items", "smoke", "--dry-run")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("without ITEMS", p.stdout + p.stderr)

    def test_fast_tier_options(self):
        p = self.regress("--sim", "vcs", "--rid", "d5", "--lists=all,-perf", "--reseed", "1", "--fresh-seeds",
                         "--dry-run")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("--reseed 1 --fresh-seeds", p.stdout)
        self.assertNotIn("perf.toml", p.stdout)

    def test_xprop(self):
        # One build and only the xprop group, on the first configuration.
        p = self.regress("--sim", "vcs", "--rid", "x1", "--dry-run", "--configs", "1x512-sp64 2x512-tp32_64")
        self.assertEqual(p.returncode, 0, p.stderr)
        runs = [ln for ln in p.stdout.splitlines() if "--xprop tmerge" in ln]
        self.assertEqual(len(runs), 1, p.stdout)
        self.assertIn("--target 1x512-sp64 ", runs[0])
        self.assertIn("--items xprop", runs[0])
        self.assertRegex(runs[0], r"# [1-9]\d* run")
        self.assertEqual(p.stdout.count("XPROP=tmerge"), 1)          # the build line
        # A scenario of the list outside the group does not run there, and no other bench is selected.
        p = self.regress("--sim", "vcs", "--rid", "x2", "--benches", "xprop", "--dry-run",
                         "--items", "aou_link_event_test.event-l1")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertIn("no selected bench defines ITEMS aou_link_event_test.event-l1", p.stderr)
        p = self.regress("--sim", "vcs", "--rid", "x3", "--benches", "xprop", "--dry-run", "--lists=all,-lifecycle")
        self.assertIn("xprop-1x512-sp64: none of its testlists", p.stdout)
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)       # nothing left to run
        # Its results are counted apart from the plain build's, and the rerun line keeps the build.
        p = self.regress("--sim", "vcs", "--rid", "x4", "--benches", "xprop", FAKE_FAIL="aou_reset_test")
        self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
        self.assertIn("| vcs-t1-1x512-sp64-xprop-tmerge | 1 | 0 | 0 | 1 | 0 |", p.stdout)
        self.assertRegex(p.stdout, r"rerun with waves: `make run .*XPROP=tmerge")
        self.assertTrue(all("XPROP=tmerge" in c for c in self.calls("run") + self.calls("build")))

    def test_run_summary_resume_rerun(self):
        items = ("--items", "smoke assertions")
        p = self.regress("--sim", "vcs", "--rid", "r1", *items,
                         FAKE_FAIL="aou_t1_deact_test", FAKE_XPASS="aou_reg_hw_reset_test")
        self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
        self.assertEqual(len(self.calls("build")), 5)    # t1, reg, assert, l3_unit, axi_selftest
        self.assertIn("RTL_ASSERT=1", " ".join(self.calls("build")))
        with open(os.path.join(self.out, "regress", "r1", "summary.md"), encoding="utf-8") as fh:
            summary = fh.read()
        for sec in ("## T1", "## reg", "## assert", "## l3_unit", "## axi_selftest"):
            self.assertIn(sec, summary)
        t1 = planned("t1", "testlists/all.toml", "smoke assertions")
        nf = t1.count("aou_t1_deact_test")
        reg = planned("reg", "testlists/registers.toml", "smoke")
        nx = reg.count("aou_reg_hw_reset_test")
        self.assertTrue(nf and nx)
        self.assertIn(f"| vcs-t1-1x512-sp64 | {len(t1)} | {len(t1) - nf} | 0 | {nf} | 0 |", summary)
        self.assertIn(f"| vcs-reg-1x512-sp64 | {len(reg)} | {len(reg)} | 0 | 0 | {nx} |", summary)
        self.assertIn("FAIL vcs-t1-1x512-sp64 aou_t1_deact_test", summary)
        self.assertIn("TEST=aou_t1_deact_test SEED=", summary)
        # The scenario's name seeds its configuration draw, so the rerun line names it.
        self.assertIn("+aou_scenario=aou_t1_deact_test", summary)
        self.assertIn("Result: FAIL", summary)
        # The fake runs print no rule ledger: the summary gives the script's own reason.
        self.assertIn("- not written: no passing T1 or register-bench run has a rule ledger; nothing written", summary)
        self.assertTrue(os.path.exists(os.path.join(self.out, "regress", "r1", "commands.sh")))
        runs = len(self.calls("run"))

        # Resume: every build has results for r1, so nothing is run again.
        p = self.regress("--sim", "vcs", "--rid", "r1", *items, "--steps", "run,summary")
        self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
        self.assertEqual(len(self.calls("run")), runs)
        self.assertEqual(len(self.calls("build")), 5)
        self.assertIn("has results for rid r1; skipped", p.stdout)

        # Rerun the failures under a new RID: only the T1 and reg builds have any.
        p = self.regress("--sim", "vcs", "--rid", "r2", "--rerun-failed", "r1")
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertEqual(len(self.calls("build")), 7)
        new = [c for c in self.calls("run") if "RID=r2" in c]
        self.assertEqual(sorted({c.split("TEST=")[1].split()[0] for c in new}),
                         ["aou_reg_hw_reset_test", "aou_t1_deact_test"])
        self.assertIn("Result: PASS", p.stdout)

    def test_nothing_selected_is_no_pass(self):
        # An unknown ITEMS name stops the regression, alone or beside a known one.
        for items in ("no_such_scenario", "smoke no_such_scenario"):
            for extra in ((), ("--dry-run",), ("--steps", "summary")):
                p = self.regress("--sim", "vcs", "--rid", "n1", "--items", items, *extra)
                self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
                self.assertIn("no selected bench defines ITEMS no_such_scenario", p.stderr)
                self.assertNotIn("Result: PASS", p.stdout)
        # So does a selection that leaves no build: no X-propagation without VCS.
        p = self.regress("--sim", "verilator", "--rid", "n2", "--benches", "xprop")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertIn("nothing to build or run", p.stderr)
        self.assertEqual(self.calls("build") + self.calls("run"), [])

    def test_rerun_failed_with_nothing_to_rerun(self):
        items = ("--items", "smoke", "--benches", "reg")
        p = self.regress("--sim", "vcs", "--rid", "ab", *items)
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        # Every run of that RID passed: that is said, not reported as a PASS of zero runs.
        p = self.regress("--sim", "vcs", "--rid", "n3", "--benches", "reg", "--rerun-failed", "ab")
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn("nothing to rerun", p.stdout)
        self.assertNotIn("Result:", p.stdout)
        # A RID without results (here a prefix of one that has some) is an error.
        p = self.regress("--sim", "vcs", "--rid", "n4", "--benches", "reg", "--rerun-failed", "a")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertIn("no results for RERUN_FAILED rid a", p.stderr)
        # A build without results is told apart from one whose runs all passed.
        p = self.regress("--sim", "vcs", "--rid", "n5", "--benches", "t1 reg", "--rerun-failed", "ab")
        self.assertIn("t1-1x512-sp64: no results for rid ab; not rerun", p.stdout)
        self.assertIn("reg-1x512-sp64: no FAIL or XPASS in rid ab; not rerun", p.stdout)

    def test_rerun_failed_with_a_build_without_results(self):
        # The register bench's build fails and the T1 runs pass: there is no FAIL, yet not all passed.
        both = ("--sim", "vcs", "--benches", "t1 reg")
        p = self.regress(*both, "--rid", "m1", "--items", "smoke", FAKE_BUILD_FAIL="vcs-reg-1x512-sp64")
        self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
        p = self.regress(*both, "--rid", "m2", "--rerun-failed", "m1")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertIn("rid m1 has no results for vcs-reg-1x512-sp64", p.stderr)
        # Without that bench there is nothing to rerun.
        p = self.regress("--sim", "vcs", "--benches", "t1", "--rid", "m2", "--rerun-failed", "m1")
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn("nothing to rerun", p.stdout)
        # Nor may the other build's failures hide it.
        p = self.regress(*both, "--rid", "m3", "--items", "smoke", FAKE_BUILD_FAIL="vcs-reg-1x512-sp64",
                         FAKE_FAIL="aou_t1_deact_test")
        p = self.regress(*both, "--rid", "m4", "--rerun-failed", "m3")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        # Without the record of what the regression ran, a build without results is not taken as left out.
        os.remove(os.path.join(self.out, "regress", "m1", "state.json"))
        p = self.regress(*both, "--rid", "m5", "--rerun-failed", "m1")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertIn("no record of the builds of rid m1", p.stderr)
        self.assertIn('BENCHES="t1" CONFIGS="1x512-sp64"', p.stderr)

    def test_items_pinned_to_another_target(self):
        # A build that skips every ITEMS scenario is not built, not missing and not in the way of a rerun.
        pinned = "aou_axi_err_resp_test.4x512-sp64"
        two = ("--sim", "vcs", "--benches", "t1", "--configs", "1x512-sp64 4x512-sp64")
        p = self.regress(*two, "--rid", "k1", "--items", pinned, FAKE_FAIL="aou_axi_err_resp_test")
        self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
        self.assertIn("t1-1x512-sp64: skips every ITEMS scenario", p.stdout)
        self.assertNotIn("vcs-t1-1x512-sp64:", p.stdout)
        self.assertEqual(len(self.calls("build")), 1)
        p = self.regress(*two, "--rid", "k2", "--rerun-failed", "k1")
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn("Result: PASS", p.stdout)
        # The build that does run it still counts as missing when it has no results.
        p = self.regress(*two, "--rid", "k3", "--items", pinned, FAKE_BUILD_FAIL="vcs-t1-4x512-sp64")
        self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
        self.assertIn("vcs-t1-4x512-sp64: build failed", p.stdout)
        # With no build left that runs it, nothing was tested.
        p = self.regress("--sim", "vcs", "--benches", "t1", "--rid", "k4", "--items", pinned)
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertIn(f"no selected build runs ITEMS {pinned}", p.stderr)

    def test_items_that_no_build_runs(self):
        # What the other names run may not hide a scenario that runs nowhere, on another bench or the same one.
        pinned = "aou_axi_err_resp_test.4x512-sp64"
        one = ("--sim", "vcs", "--configs", "1x512-sp64")
        for rid, benches, other in (("u1", "t1 reg", "aou_reg_access_test"), ("u2", "t1", "smoke")):
            p = self.regress(*one, "--rid", rid, "--benches", benches, "--items", f"{pinned} {other}")
            self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
            self.assertIn(f"no selected build runs ITEMS {pinned} (", p.stderr)
        self.assertEqual(self.calls("build") + self.calls("run"), [])
        # With a build that runs it, the builds that skip it are no reason to stop.
        p = self.regress(*one, "--rid", "u3", "--benches", "t1", "--configs", "1x512-sp64 4x512-sp64",
                         "--items", f"{pinned} smoke", "--dry-run")
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        # A group is only noted: the quick check also works on a configuration without an -assert target.
        p = self.regress("--sim", "vcs", "--configs", "3x512-sp64", "--rid", "u4", "--items", "smoke ci assertions",
                         "--dry-run")
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn("note: no selected build runs a scenario of group assertions", p.stdout)
        self.assertNotIn("of group smoke", p.stdout)

    def test_rerun_failed_scenario_no_longer_planned(self):
        # A failed scenario pinned to another target since is not hidden by the others' reruns.
        pinned = "aou_axi_err_resp_test.4x512-sp64"
        d = os.path.join(self.out, "vcs-t1-1x512-sp64")
        os.makedirs(d)
        with open(os.path.join(d, "results_x.rid.w1.csv"), "w", encoding="utf-8") as fh:
            fh.write("test,seed,plusargs,status,plan_ids,run_dir,name\n"
                     "aou_t1_deact_test,1,,FAIL,,x,aou_t1_deact_test\n"
                     f"aou_axi_err_resp_test,1,,FAIL,,x,{pinned}\n")
        p = self.regress("--sim", "vcs", "--benches", "t1", "--rid", "w2", "--rerun-failed", "w1")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertIn(f"vcs-t1-1x512-sp64 no longer runs {pinned}, which failed in rid w1", p.stderr)
        self.assertEqual(self.calls("build") + self.calls("run"), [])

    def test_items_with_an_unknown_plan_are_kept(self):
        # A build whose plan run_list.py can't give is not one that skips the scenarios.
        sys.path.insert(0, SCRIPTS)
        import regress  # pylint: disable=import-outside-toplevel
        args = argparse.Namespace(rid="q2", sim="vcs", cov="0", jobs=1, out_root=self.out, rtl_patch="",
                                  reseed=0, fresh_seeds=False, configs=["1x512-sp64"], benches=["t1"],
                                  items=[], lists="", rerun_failed="")
        for items, names, builds in ((["smoke", "aou_t1_deact_test"], None, 1), (["smoke"], [], 0)):
            args.items = items
            with unittest.mock.patch.object(regress, "planned_names", return_value=names), \
                    unittest.mock.patch.object(regress, "make", return_value="b"):
                self.assertEqual(len(regress.plan(args)[0]), builds)

    def test_rerun_failed_names_the_builds_with_results(self):
        # A regression not started by regress.py: results, but no record of its builds. A build
        # without results may have failed, so it stops the rerun, with the selections that work.
        def rerun(*argv):
            return self.regress("--sim", "vcs", "--rid", "h2", "--rerun-failed", "h1", "--dry-run", *argv)

        def results(build):
            d = os.path.join(self.out, build)
            os.makedirs(d)
            with open(os.path.join(d, "results_x.rid.h1.csv"), "w", encoding="utf-8") as fh:
                fh.write("test,seed,plusargs,status,plan_ids,run_dir,name\n"
                         "aou_t1_deact_test,1,,FAIL,,x,aou_t1_deact_test\n")

        for build in ("vcs-t1-1x512-sp64", "vcs-t1-4x512-sp64", "vcs-reg-1x512-sp64"):
            results(build)
        two = "1x512-sp64 4x512-sp64"
        p = rerun("--configs", two)
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertIn("vcs-reg-4x512-sp64", p.stderr)
        advice = [ln.strip() for ln in p.stderr.splitlines() if ln.strip().startswith("BENCHES=")]
        self.assertEqual(advice, [f'BENCHES="t1" CONFIGS="{two}"', 'BENCHES="reg" CONFIGS="1x512-sp64"'])
        for ln in advice:
            _, benches, _, configs, _ = ln.split('"')
            p = rerun("--benches", benches, "--configs", configs)
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        # Over every configuration the first selection needs CONFIGS too; the second is the same.
        p = rerun("--configs", "")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertIn(f'BENCHES="t1" CONFIGS="{two}"', p.stderr)
        # Benches with the same configurations share a selection.
        p = rerun("--configs", "1x512-sp64")
        self.assertIn('BENCHES="t1 reg" CONFIGS="1x512-sp64"', p.stderr)
        # CONFIGS is given only where it is needed.
        results("vcs-l3_unit")
        p = rerun("--configs", "", "--benches", "l3_unit axi_selftest")
        self.assertEqual([ln.strip() for ln in p.stderr.splitlines()][-1], 'BENCHES="l3_unit"')

    def test_unknown_plan(self):
        # Results whose plan run_list.py can't give (a scenario renamed since) are not a PASS.
        sys.path.insert(0, SCRIPTS)
        import regress  # pylint: disable=import-outside-toplevel
        u = regress.Unit("reg", "1x512-sp64")
        u.build, u.lists, u.items = "vcs-reg-1x512-sp64", ["testlists/registers.toml"], ["renamed_since"]
        d = os.path.join(self.out, u.build)
        os.makedirs(d)
        with open(os.path.join(d, "results_registers.rid.q1.csv"), "w", encoding="utf-8") as fh:
            fh.write("test,seed,plusargs,status,plan_ids,run_dir,name\nt,1,,PASS,,x,t\n")
        args = argparse.Namespace(rid="q1", sim="vcs", cov="0", jobs=1, out_root=self.out, rtl_patch="",
                                  reseed=0, fresh_seeds=False)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rc = regress.summary(args, [u], [], {}, self.dir)
        self.assertEqual(rc, 1, out.getvalue())
        self.assertIn("the number of runs planned is unknown", out.getvalue())

    def test_partial_results(self):
        # A drained or interrupted run_list.py leaves a results file short of its plan.
        items = ("--items", "smoke", "--benches", "t1")
        n = len(planned("t1", "testlists/all.toml", "smoke"))
        p = self.regress("--sim", "vcs", "--rid", "p1", *items)
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        files = glob.glob(os.path.join(self.out, "vcs-t1-1x512-sp64", "results*.rid.p1.csv"))
        with open(files[0], newline="", encoding="utf-8") as fh:
            rows = list(csv.reader(fh))
        with open(files[0], "w", newline="", encoding="utf-8") as fh:
            csv.writer(fh).writerows(rows[:-1])
        p = self.regress("--sim", "vcs", "--rid", "p1", *items, "--steps", "summary")
        self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
        self.assertIn(f"vcs-t1-1x512-sp64: {n - 1} of {n} runs have results", p.stdout)
        self.assertIn("Result: FAIL", p.stdout)
        runs = len(self.calls("run"))
        p = self.regress("--sim", "vcs", "--rid", "p1", *items, "--steps", "run,summary")
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn(f"has {n - 1} of {n} runs for rid p1; running it again", p.stdout)
        self.assertEqual(len(self.calls("run")), runs + n)
        self.assertIn("Result: PASS", p.stdout)

    def test_reused_rid_with_other_scenarios(self):
        # Results another selection left under the RID are not those of the scenarios asked for now.
        other, cls = "aou_attr_test.attr_user-1.remote_bytes-128", "aou_attr_test"
        t1 = ("--sim", "vcs", "--benches", "t1")
        n = len(planned("t1", "testlists/all.toml", other))
        p = self.regress(*t1, "--rid", "g0", "--items", other, FAKE_FAIL=cls)
        self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
        for rid, sel in (("g1", ("--items", other)), ("g2", ("--rerun-failed", "g0"))):
            p = self.regress(*t1, "--rid", rid, "--items", "smoke")
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
            with self.subTest(sel=sel, steps="summary"):
                p = self.regress(*t1, "--rid", rid, *sel, "--steps", "summary")
                self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
                self.assertIn(f"vcs-t1-1x512-sp64: 0 of {n} runs have results", p.stdout)
            with self.subTest(sel=sel, steps="all"):
                p = self.regress(*t1, "--rid", rid, *sel, FAKE_FAIL=cls)
                self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
                self.assertIn(f"has 0 of {n} runs for rid {rid}; running it again", p.stdout)
                self.assertIn(f"FAIL vcs-t1-1x512-sp64 {other}", p.stdout)

    def test_exit_status_without_the_summary(self):
        t1 = ("--sim", "vcs", "--benches", "t1", "--items", "smoke")
        bad_build = {"FAKE_BUILD_FAIL": "vcs-t1-1x512-sp64"}
        bad_run = {"FAKE_FAIL": "aou_t1_deact_test"}
        for rid, steps, env, rc in (("s1", "build", bad_build, 1), ("s1", "run", {}, 1), ("s2", "build,run", bad_build, 1),
                                    ("s3", "build,run", bad_run, 1), ("s3", "run", {}, 1), ("s3", "build", {}, 0),
                                    ("s4", "build,run", {}, 0)):
            with self.subTest(rid=rid, steps=steps):
                p = self.regress(*t1, "--rid", rid, "--steps", steps, **env)
                self.assertEqual(p.returncode, rc, p.stdout + p.stderr)

    def test_build_failure(self):
        p = self.regress("--sim", "vcs", "--rid", "b1", "--items", "smoke", "--benches", "t1 reg",
                         FAKE_BUILD_FAIL="vcs-reg-1x512-sp64")
        self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
        self.assertNotIn("TB=reg", " ".join(self.calls("run")))
        self.assertIn("vcs-reg-1x512-sp64: build failed", p.stdout)
        rows = []
        for f in glob.glob(os.path.join(self.out, "vcs-t1-1x512-sp64", "results*.rid.b1.csv")):
            with open(f, newline="", encoding="utf-8") as fh:
                rows += list(csv.DictReader(fh))
        self.assertEqual(len(rows), len(planned("t1", "testlists/all.toml", "smoke")))

    def test_rebuild_failure_on_reused_rid(self):
        # Results from an earlier build under the same RID must not hide a failed rebuild.
        items = ("--items", "smoke", "--benches", "t1")
        p = self.regress("--sim", "vcs", "--rid", "f1", *items)
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        p = self.regress("--sim", "vcs", "--rid", "f1", *items, FAKE_BUILD_FAIL="vcs-t1-1x512-sp64")
        self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
        self.assertIn("vcs-t1-1x512-sp64: build failed", p.stdout)
        self.assertIn("Result: FAIL", p.stdout)

    def test_bad_options(self):
        self.assertNotEqual(self.regress("--rid", "a b", "--dry-run").returncode, 0)
        self.assertNotEqual(self.regress("--cov-mem", "16000", "--dry-run").returncode, 0)
        self.assertNotEqual(self.regress("--steps", "cov", "--dry-run").returncode, 0)
        self.assertNotEqual(self.regress("--rid", "x", "--rerun-failed", "x").returncode, 0)


if __name__ == "__main__":
    unittest.main()
