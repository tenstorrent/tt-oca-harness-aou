#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
"""Self-check for check_run's handling of the RTL's own assertions and of runs whose
simulator never started.

Feeds VCS and Verilator assertion reports to check_run.judge() and reads the
verdict back the way run_list.py, regress.py, plan_status.py and passing_runs.py
do. Nothing is simulated. Run: python3 scripts/test_check_run.py
"""

import argparse
import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_run  # noqa: E402
import passing_runs  # noqa: E402
import plan_status  # noqa: E402
import regress  # noqa: E402
import run_list  # noqa: E402

SUMMARY = "--- UVM Report Summary ---\n"
WLAST = "/w/aou/RTL/AOU_AXI_WLAST_GEN.v"
REMAP = "/w/aou/RTL/AOU_ID_REMAPPER.sv"
SCOPE = "tb_top.u_dut.u_aou_core_top.u_aou_core.gen_aou_core_rp[3].u_aou_core_rp.u_wlast_gen"


def vcs_fail(path, line, label, severity, start=395500, end=895500):
    """One VCS concurrent-assertion failure: header, offending term, severity line, message."""
    out = f'"{path}", {line}: {SCOPE}.{label}: started at {start}ps failed at {end}ps\n'
    out += "\tOffending 'O_S_AWREADY'\n"
    if severity:
        out += f'{severity}: "{path}", {line}: {SCOPE}.{label}: at time {end} ps\n'
        out += f"[{end}] {SCOPE}.{label}: AWREADY not seen within 500 cycles of AWVALID\n"
    return out


class CheckRunRtlAsserts(unittest.TestCase):
    EXPECTED = ("- test: t\n  bug: tenstorrent/tt-oca-harness-aou#999\n"
                "  check_re: 'RTL assertion error: AOU_ID_REMAPPER\\.sv:\\d+: .*hit_onehot'\n"
                "  seed_dependent: true\n")

    def judge(self, body):
        with tempfile.TemporaryDirectory() as t:
            path = os.path.join(t, "ef.yaml")
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(self.EXPECTED)
            return check_run.judge("UVM_INFO start\n" + body + SUMMARY, "sim.log", path, "t")

    def verdict(self, body):
        return next(x for x in self.judge(body) if x.startswith(("PASS", "XFAIL", "FAIL")))

    def test_ordinary_log_unchanged(self):
        body = ('Warning-[TFIPC] Too few instance port connections\n'
                'Warning: "/w/aou/hw/ip/aou/dv/tb/aou_axi4pc_gate.sv", 40: tb_top.g.a: at time 5 ps\n'
                '%Warning: tb_top.sv:12: $value$plusargs ignored\n')
        self.assertEqual(self.judge(body), ["PASS: sim.log"])

    def test_summary_counts_checked(self):
        def run(body, tail):
            return check_run.judge("UVM_INFO start\n" + body + SUMMARY + tail, "sim.log", os.devnull, "t")
        clean = "UVM_ERROR :    0\nUVM_FATAL :    0\n"
        err = "UVM_ERROR a.sv(3) @ 5: x [ID] text\n"
        self.assertEqual(run("", clean), ["PASS: sim.log"])
        self.assertEqual(run("", ""), ["PASS: sim.log"])
        # An error whose line was glued to other output, or lost, is in the count only.
        out = run("some text " + err, "UVM_ERROR :    1\nUVM_FATAL :    0\n")
        self.assertEqual(out[0], "FAIL: 1 unexpected error(s) in sim.log")
        self.assertIn("counts 1 UVM_ERROR, the log shows 0", out[1])
        self.assertTrue(run("", "UVM_ERROR :    0\nUVM_FATAL :    2\n")[0].startswith("FAIL"))
        # Seen errors are not reported a second time, and one after the summary is still an error.
        self.assertEqual(len(run(err, "UVM_ERROR :    1\n")), 2)
        self.assertTrue(run("", clean + err)[0].startswith("FAIL: 1 "))

    def test_vcs_error_fails(self):
        lines = self.judge(vcs_fail(REMAP, 239, "aou_id_remapper_entry_mo_assertion", "Error"))
        self.assertEqual(lines[0], "FAIL: 1 unexpected error(s) in sim.log")
        self.assertEqual(lines[1], f"  RTL assertion error: AOU_ID_REMAPPER.sv:239: "
                                   f"{SCOPE}.aou_id_remapper_entry_mo_assertion")

    def test_vcs_fatal_and_default_action_fail(self):
        body = vcs_fail(REMAP, 1, "a_fatal", "Fatal") + vcs_fail(REMAP, 2, "a_default", None)
        lines = self.judge(body)
        self.assertEqual(lines[0], "FAIL: 2 unexpected error(s) in sim.log")
        self.assertTrue(lines[1].startswith("  RTL assertion fatal: AOU_ID_REMAPPER.sv:1: "))
        self.assertTrue(lines[2].startswith("  RTL assertion error: AOU_ID_REMAPPER.sv:2: "))

    def test_expected_entry_explains_error(self):
        body = vcs_fail(REMAP, 239, "aou_id_remapper_hit_onehot_assertion", "Error")
        self.assertEqual(self.verdict(body),
                         "XFAIL: 1 error(s), all known (tenstorrent/tt-oca-harness-aou#999): sim.log")

    def test_vcs_warnings_counted_once_each(self):
        body = (vcs_fail(WLAST, 247, "ready_valid_assertion", "Warning")
                + vcs_fail(WLAST, 256, "s_awvalid_s_wvalid_assertion", "Warning")
                + vcs_fail(WLAST, 247, "ready_valid_assertion", "Warning", 900000, 1400000))
        self.assertEqual(self.judge(body), ["PASS: sim.log (3 RTL assertion warnings)"])

    def test_warning_kept_with_failure(self):
        body = (vcs_fail(WLAST, 247, "ready_valid_assertion", "Warning")
                + vcs_fail(REMAP, 239, "aou_id_remapper_entry_mo_assertion", "Error"))
        self.assertEqual(self.verdict(body),
                         "FAIL: 1 unexpected error(s) in sim.log (1 RTL assertion warning)")

    def test_rtl_patch_copy_counts(self):
        path = "/w/aou/hw/ip/aou/dv/build/vcs-t1-x-assert-fix-p/rtl/AOU_AXI_WLAST_GEN.v"
        body = vcs_fail(path, 247, "ready_valid_assertion", "Warning")
        self.assertEqual(self.verdict(body), "PASS: sim.log (1 RTL assertion warning)")

    def test_verilator(self):
        warn = (f"[896000] %Warning: AOU_AXI_WLAST_GEN.v:252: TOP.{SCOPE}: "
                f"[896000] TOP.{SCOPE}: AWREADY not seen within 500 cycles of AWVALID\n")
        self.assertEqual(self.verdict(warn * 2), "PASS: sim.log (2 RTL assertion warnings)")
        err = (f"[5000] %Error: AOU_ID_REMAPPER.sv:232: Assertion failed in TOP.{SCOPE}: "
               "[5000] x: Multiple entries match the same WID.\n"
               "%Error: AOU_ID_REMAPPER.sv:232: Verilog $stop\n")
        lines = self.judge(err)
        self.assertEqual(lines[0], "FAIL: 1 unexpected error(s) in sim.log")
        self.assertTrue(lines[1].startswith("  RTL assertion error: AOU_ID_REMAPPER.sv:232: "
                                            "Assertion failed in TOP."))
        bench = "[5000] %Error: aou_t1_tb_chk.sv:10: Assertion failed in TOP.tb_top: x\n"
        self.assertEqual(self.verdict(bench), "PASS: sim.log")

    def test_verdict_readers(self):
        line = "PASS: out/b/t.rid.r.seed.1.time.0.uid.0/sim.log (3 RTL assertion warnings)"
        self.assertEqual(run_list.verdict(line + "\n"), "PASS")
        self.assertEqual(regress.verdict(run_list.verdict(line + "\n")), ("PASS", False))
        xfail = "XFAIL: 1 error(s), all known (B1): sim.log (1 RTL assertion warning)"
        with tempfile.TemporaryDirectory() as t:
            run = os.path.join(t, "t.rid.r.seed.1.time.0.uid.0")
            os.mkdir(run)
            with open(os.path.join(run, "verdict.txt"), "w", encoding="utf-8") as fh:
                fh.write(line + "\n")
            self.assertEqual(passing_runs.scan(t)[0], [run])
            args = argparse.Namespace(judge=False)
            self.assertEqual(plan_status.read_verdict(run, args), ("PASS", set()))
            with open(os.path.join(run, "verdict.txt"), "w", encoding="utf-8") as fh:
                fh.write(xfail + "\n")
            self.assertEqual(plan_status.read_verdict(run, args), ("XFAIL", {"B1"}))
            self.assertEqual(passing_runs.scan(t)[0], [])


class CheckRunExitStatus(unittest.TestCase):
    """A non-zero simulator exit status fails a run whose log alone would pass."""
    EXPECTED = CheckRunRtlAsserts.EXPECTED

    def judge(self, body, rc=0):
        with tempfile.TemporaryDirectory() as t:
            path = os.path.join(t, "ef.yaml")
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(self.EXPECTED)
            return check_run.judge("UVM_INFO start\n" + body + SUMMARY, "sim.log", path, "t", rc)

    def test_clean_log_nonzero_exit_fails(self):
        self.assertEqual(self.judge("", 139),
                         ["FAIL: simulator exit status 139 after the report summary: sim.log"])
        self.assertEqual(run_list.verdict("\n".join(self.judge("", 3))), "FAIL")
        self.assertEqual(self.judge("", "unknown"),
                         ["FAIL: simulator exit status unknown after the report summary: sim.log"])
        self.assertEqual(self.judge("", "0"), ["PASS: sim.log"])

    def test_known_errors_nonzero_exit_fails(self):
        body = vcs_fail(REMAP, 239, "u_remap.hit_onehot", "Error")
        self.assertTrue(self.judge(body)[-1].startswith("XFAIL"))
        self.assertEqual(self.judge(body, 1)[-1],
                         "FAIL: simulator exit status 1 after the report summary: sim.log")

    def test_failure_keeps_its_errors(self):
        lines = self.judge("UVM_ERROR x.sv(1) @ 5: chk [R] bad\n", 2)
        self.assertEqual(lines[0], "FAIL: 1 unexpected error(s) in sim.log (simulator exit status 2)")
        self.assertTrue(lines[1].startswith("  UVM_ERROR"))


LOADER = ("/w/hw/ip/aou/dv/build/vcs-t1-1x512-sp64/simv: error while loading shared libraries: libvirsim.so: "
          "cannot open shared object file: No such file or directory\n")
REASON = ("simv: error while loading shared libraries: libvirsim.so: cannot open shared object file: "
          "No such file or directory")
# Startup lines a simulator prints once it runs; any such line is evidence it started.
BANNER = ("simulator banner line 1\n"
          "Compiler version N; Runtime version N;  Dec 10 06:00 2026\n")


class CheckRunNoStart(unittest.TestCase):
    """NOSTART only on positive evidence that the simulator never executed."""

    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.expected = os.path.join(self.dir, "ef.yaml")
        with open(self.expected, "w", encoding="utf-8") as fh:
            fh.write("- test: t\n  bug: tenstorrent/tt-oca-harness-aou#999\n  check: never\n")
        self.log = os.path.join(self.dir, "sim.log")

    def tearDown(self):
        for name in os.listdir(self.dir):
            os.remove(os.path.join(self.dir, name))
        os.rmdir(self.dir)

    def main(self, text=None, rc=None):
        """(exit status, stdout, stderr) of check_run.py on a sim.log holding text (None: no file)."""
        if text is not None:
            with open(self.log, "w", encoding="utf-8") as fh:
                fh.write(text)
        p = subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                         "check_run.py"),
                            "--test", "t", "--expected", self.expected, self.log]
                           + ([] if rc is None else ["--rc", rc]),
                           capture_output=True, text=True, check=False)
        return p.returncode, p.stdout, p.stderr

    def test_no_log(self):
        rc, out, err = self.main()
        self.assertEqual((rc, out, err),
                         (3, f"NOSTART: the simulator never started (no sim.log): {self.log}\n", ""))

    def test_no_log_exit_status(self):
        # run.sh never ran, so it recorded no exit status.
        rc, out, _ = self.main(rc="unknown")
        self.assertEqual((rc, out), (3, f"NOSTART: the simulator never started (no sim.log): {self.log} "
                                        "(simulator exit status unknown)\n"))

    def test_empty_log(self):
        # A simulator that buffers its output (Verilator) and is killed loses it: not evidence.
        for status in (None, "unknown", "143"):
            rc, out, _ = self.main(" \n\n", status)
            self.assertEqual(rc, 1, status)
            self.assertTrue(out.startswith(f"FAIL: no UVM report summary (crash, kill or timeout): {self.log}"),
                            out)

    def test_no_summary_exit_status(self):
        # A known non-zero exit status is added: it tells a kill (143) from a crash (139).
        rc, out, _ = self.main(BANNER, "139")
        self.assertEqual((rc, out), (1, f"FAIL: no UVM report summary (crash, kill or timeout): {self.log} "
                                        "(simulator exit status 139)\n"))

    def test_loader_error_exit_status(self):
        rc, out, _ = self.main(LOADER, "127")
        self.assertEqual((rc, out), (3, f"NOSTART: the simulator never started ({REASON}): {self.log} "
                                        "(simulator exit status 127)\n"))
        # A recorded exit status of 0 means the simulator ran, whatever its log holds.
        rc, out, _ = self.main(LOADER, "0")
        self.assertEqual((rc, out), (1, f"FAIL: no UVM report summary (crash, kill or timeout): {self.log}\n"))

    def test_no_rc_given(self):
        # check_run.py run by hand without --rc: the log alone decides, as in judge() without rc.
        rc, out, _ = self.main(LOADER)
        self.assertEqual((rc, out), (3, f"NOSTART: the simulator never started ({REASON}): {self.log}\n"))
        rc, out, _ = self.main(BANNER + SUMMARY)
        self.assertEqual(rc, 0, out)
        self.assertEqual(out.splitlines()[-1], f"PASS: {self.log}")

    def test_unreadable_log(self):
        # A sim.log that exists but cannot be read is a FAIL line, not a traceback.
        os.mkdir(self.log)
        try:
            rc, out, err = self.main(rc="0")
        finally:
            os.rmdir(self.log)
        self.assertEqual((rc, err), (1, ""))
        self.assertTrue(out.startswith(f"FAIL: cannot read {self.log} ("), out)

    def test_loader_error(self):
        # judge() without an exit status (plan_status.py --judge, older run directories) still detects it.
        self.assertEqual(check_run.judge(LOADER, "sim.log", self.expected, "t"),
                         [f"NOSTART: the simulator never started ({REASON}): sim.log"])

    def test_shell_messages(self):
        for text in ("run.sh: line 3: /w/build/simv: No such file or directory\n",
                     "run.sh: line 3: simv: command not found\n",
                     "run.sh: line 3: ./simv: No such file or directory\n",
                     "run.sh: line 3: ./simv: cannot execute binary file: Exec format error\n",
                     "run.sh: line 3: ./simv: cannot execute: required file not found\n",
                     "run.sh: line 3: ./simv: Permission denied\n"):
            rc, out, _ = self.main(text, "127")
            self.assertEqual(rc, 3, text)
            self.assertTrue(out.startswith("NOSTART: the simulator never started (run.sh: line "), out)

    def test_other_programs_messages(self):
        # Only the shell's and the loader's own forms count: a program that ran and printed a
        # similar message (a missing input file, say) did start.
        for text in ("Error: /w/cov.vdb: No such file or directory\n",
                     "simv: cannot open /w/x.hex: Permission denied\n",
                     "could not load libfoo: error while loading shared libraries\n",
                     "run.sh: line 3: ./simv: No such file or directory (retrying)\n"):
            rc, out, _ = self.main(text, "unknown")
            self.assertEqual(rc, 1, text)
            self.assertTrue(out.startswith("FAIL: no UVM report summary"), out)

    def test_simulator_ran(self):
        # Any line that is not a "could not execute" message means the simulator ran: an early
        # crash after it started stays a FAIL.
        for text in (BANNER + LOADER, LOADER + BANNER,
                     "UVM_INFO @ 0: reporter [UVM/RELNOTES] \n",
                     BANNER + '"/w/RTL/AOU_AXI_WLAST_GEN.v", 247: x: started at 0ps failed at 3210ns\n'
                     "$finish called from file \"/w/RTL/AOU_AXI_WLAST_GEN.v\", line 250.\n"):
            rc, out, _ = self.main(text)
            self.assertEqual((rc, out), (1, f"FAIL: no UVM report summary (crash, kill or timeout): {self.log}\n"),
                             text)

    def test_no_xpass_notes(self):
        # The entry matches nothing, but a run that never started has nothing to match.
        self.assertEqual(check_run.judge(LOADER, "sim.log", self.expected, "t"),
                         [f"NOSTART: the simulator never started ({REASON}): sim.log"])
        self.assertIn("XPASS", check_run.judge(BANNER + SUMMARY, "sim.log", self.expected, "t")[0])

    def test_verdict_readers(self):
        line = f"NOSTART: the simulator never started (no sim.log): {self.log}"
        self.assertEqual(run_list.verdict(line + "\n"), "NOSTART")
        # regress.py reads anything it does not know as FAIL: conservative, never a pass.
        self.assertEqual(regress.verdict(run_list.verdict(line + "\n")), ("FAIL", False))
        # No output at all (a broken judge) is still FAIL, not NOSTART.
        self.assertEqual(run_list.verdict("Traceback (most recent call last):\n"), "FAIL")
        run = os.path.join(self.dir, "t.rid.r.seed.1.time.0.uid.0")
        os.mkdir(run)
        try:
            with open(os.path.join(run, "verdict.txt"), "w", encoding="utf-8") as fh:
                fh.write(line + "\n")
            passing, counts = passing_runs.scan(self.dir)
            self.assertEqual((passing, counts["PASS"]), ([], 0))
            self.assertNotIn(plan_status.read_verdict(run, argparse.Namespace(judge=False))[0],
                             ("PASS", "XFAIL"))
        finally:
            os.remove(os.path.join(run, "verdict.txt"))
            os.rmdir(run)


if __name__ == "__main__":
    unittest.main(verbosity=1)
