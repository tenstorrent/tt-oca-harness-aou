#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
"""Judge a run's sim.log against expected_fail.yaml.

PASS   no UVM_ERROR/UVM_FATAL or RTL assertion error, and the log reached the
       UVM report summary.
XFAIL  every error matches an expected-fail entry for this test (a listed known
       DUT bug, or a fault injected on purpose).
FAIL   any error that no entry explains, or no report summary (crash, hang, kill),
       or (with --rc) a simulator exit status that is not 0: a crash or error
       after the report summary was printed, e.g. while writing coverage at exit.
       An empty sim.log is a FAIL too: a killed or crashed simulator may lose
       the output it buffered.
NOSTART the simulator never executed: no sim.log; or a sim.log holding nothing
       but the shell's or the dynamic loader's "could not execute" messages (a
       host without the simulator's install, say) and no recorded exit status of
       0 (without --rc the log alone decides). The run has no result; rerun it.
       scripts/run_list.py does so by itself, avoiding that host where the site
       maps SUBMIT_AVOID_HOSTS (README "Regressions").
A run whose report summary counts more UVM_ERROR or UVM_FATAL than the log shows
lines for is a FAIL too: an error line the judge could not read (glued to other
output, say) must not pass.
An entry that matched nothing is reported as XPASS (the bug may be fixed, so
review the entry), unless it is marked `seed_dependent: true`. Exit status is 0
for PASS and XFAIL, 3 for NOSTART, 1 otherwise.

An entry with `requires: <bug>` is a follow-on: a generic symptom (traffic did
not complete, not drained, ...) that the bug causes but that any other failure
could cause too. It explains an error only when an entry without `requires:`
for that bug, a bug-specific check, matched another error of the same run, so
a follow-on entry can never hide a new failure on its own.

An entry may give `check_re:` (a Python regular expression searched in the
error) instead of `check:`, for a bug whose signature is spread over fields of
one message (a rule ID and the transaction's size and address, say).

An entry with `when_re:` (a regular expression) applies only to runs whose log
matches it, e.g. one CONFIG of a test that runs on several: elsewhere it neither
explains errors nor reports XPASS.

The UVM_FATAL that stops a run after +aou_axi4pc_max Axi4PC errors
(uvm/env/axi4pc/aou_axi4pc_pkg.sv) adds nothing of its own: the run is judged
by the errors before it.

The RTL's own assertions (ASSERTION_ON builds) report through the simulator,
not UVM. A failing one of severity error or fatal counts as an error, written
"RTL assertion error: <file>:<line>: <scope or message>" so an entry's check_re
can name it on either simulator. Warnings leave the verdict as it is, and the
verdict line ends with their count, e.g. "PASS: <log> (3 RTL assertion
warnings)". Only reports from a source file in RTL/ count, once per failure.
"""

import argparse
import collections
import os
import re
import sys

ERR_RE = re.compile(r"^#?\s*(UVM_ERROR|UVM_FATAL)\s+(?!:)(.*)$")
# The report summary's own totals, "UVM_ERROR :    3".
COUNT_RE = re.compile(r"^#?\s*(UVM_ERROR|UVM_FATAL)\s*:\s*(\d+)\s*$")
TEST_RE = re.compile(r"\+UVM_TESTNAME=(\S+)|Running test (\S+)\.\.\.")
AXI4PC_STOP_RE = re.compile(r"\[AXI4PC\] \d+ Axi4PC violations, stopping")

# VCS reports a failing assertion as '"<file>", <line>: <scope>: started at ...
# failed at ...', then its action block's $error/$warning/$fatal as
# '<Severity>: "<file>", <line>: <scope>: at time ...' (one line each per failure).
VCS_FAILED_RE = re.compile(r'^"([^"]+)", (\d+): (\S+): started at .* failed at ')
VCS_SEVERITY_RE = re.compile(r'^(Error|Warning|Fatal): "([^"]+)", (\d+): (\S+): at time ')
# Verilator: '[<time>] %<Severity>: <file base name>:<line>: <scope>[: message]'. The
# '%Error: <file>:<line>: Verilog $stop' that may follow has no time prefix.
VLT_SEVERITY_RE = re.compile(r"^\[[^\]]*\]\s*%(Error|Warning|Fatal): ([^\s:]+):(\d+): (.*)$")
# What a process that could not be executed leaves in sim.log, in the forms the dynamic
# loader and bash (running run.sh) print them, and nothing else:
#   <program>: error while loading shared libraries: <library>: <why>
#   <script>: line <n>: <path>: No such file or directory | Permission denied |
#                               command not found | cannot execute binary file[: <why>] |
#                               cannot execute: required file not found (bash 5.2 and later)
NOSTART_RE = re.compile(r"\S+: error while loading shared libraries: \S+: .*|"
                        r"\S+: line \d+: \S+: (?:No such file or directory|Permission denied|"
                        r"command not found|cannot execute binary file(?:: .*)?|"
                        r"cannot execute: required file not found)")
RTL_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), *[os.pardir] * 5, "RTL")
# By base name: Verilator prints only that, and RTL_PATCH builds compile a copy of RTL/.
RTL_FILES = frozenset(f for _, _, files in os.walk(RTL_DIR) for f in files)


def is_rtl(path):
    return os.path.basename(path) in RTL_FILES


def rtl_asserts(lines):
    """(errors, warning count) of the RTL assertion failures reported in a sim.log."""
    errors, warnings = [], 0
    unreported = collections.defaultdict(collections.deque)  # VCS scope -> failures
    for line in lines:
        m = VCS_FAILED_RE.match(line)
        if m and is_rtl(m.group(1)):
            unreported[m.group(3)].append(
                f"RTL assertion error: {os.path.basename(m.group(1))}:{m.group(2)}: {m.group(3)}")
            continue
        m = VCS_SEVERITY_RE.match(line)
        if m and is_rtl(m.group(2)):
            sev, path, num, rest = m.groups()
            if unreported[rest]:
                unreported[rest].popleft()
        else:
            m = VLT_SEVERITY_RE.match(line)
            if not (m and is_rtl(m.group(2))):
                continue
            sev, path, num, rest = m.groups()
        if sev == "Warning":
            warnings += 1
        else:
            errors.append(f"RTL assertion {sev.lower()}: {os.path.basename(path)}:{num}: {rest}")
    # A VCS failure without a severity line took the default action, which is $error.
    errors += [e for failures in unreported.values() for e in failures]
    return errors, warnings


def unseen(lines):
    """One message per severity whose report summary total is above the lines ERR_RE finds.

    More lines than the total is normal: an error after the summary (an end-of-simulation
    check) is not in it. A log with several summaries is held to the last one.
    """
    seen, total = collections.Counter(), {}
    for line in lines:
        if m := COUNT_RE.match(line):
            total[m.group(1)] = int(m.group(2))
        elif m := ERR_RE.match(line):
            seen[m.group(1)] += 1
    return [f"the UVM report summary counts {n} {sev}, the log shows {seen[sev]}"
            for sev, n in total.items() if n > seen[sev]]


def not_started(text):
    """Why the simulator never started, judged from its sim.log text, or None if it ran.

    Only positive evidence counts: a log whose every line is a "could not execute"
    message. Any other line (the simulator's banner, a UVM message, anything) means
    it ran, and the run is judged as usual. So does an empty log: a simulator that
    buffers its output (Verilator does) and is killed or crashes loses what it
    printed.
    """
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    if lines and all(NOSTART_RE.fullmatch(line) for line in lines):
        # The program's directory (an absolute build path) would crowd out the message.
        return re.sub(r"^\S*/(?=\S+: )", "", lines[0])[:160]
    return None


def status_note(rc):
    """The note " (simulator exit status N)" for a known exit status that is not 0, else ""."""
    return f" (simulator exit status {rc})" if rc is not None and str(rc) != "0" else ""


def nostart_line(reason, log, rc=None):
    return f"NOSTART: the simulator never started ({reason}): {log}{status_note(rc)}"


def load_entries(path):
    """Read the simple list-of-maps YAML used by expected_fail.yaml."""
    entries, cur = [], None
    with open(path, encoding="utf-8") as fh:
        for raw in fh:
            # Only whole-line comments: check strings may contain '#'.
            line = raw.rstrip()
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            m = re.match(r"^\s*(-\s+)?(\w+):\s*(.*)$", line)
            if not m:
                continue
            if m.group(1):
                cur = {}
                entries.append(cur)
            val = m.group(3).strip()
            if len(val) >= 2 and val[0] == val[-1] and val[0] in "'\"":
                val = val[1:-1]
            if cur is not None:
                cur[m.group(2)] = val
    return entries


def judge(text, log, expected, test=None, rc=None):
    """Return the verdict lines for one sim.log's text (last line PASS/XFAIL/FAIL/NOSTART).

    rc is the simulator's exit status (a number, or "unknown" when none was recorded;
    None when not known to the caller); anything but 0 or None fails the run whatever
    the log says.
    """
    # Before anything else: a run that never started has no errors or entries to match.
    # A recorded exit status of 0 means the simulator ran, whatever its log holds.
    reason = not_started(text) if str(rc) != "0" else None
    if reason:
        return [nostart_line(reason, log, rc)]
    if not test:
        m = TEST_RE.search(text)
        test = next((g for g in (m.groups() if m else ()) if g), "")

    if "UVM Report Summary" not in text:
        # The exit status tells a kill (143) from a crash (139, say).
        return [f"FAIL: no UVM report summary (crash, kill or timeout): {log}{status_note(rc)}"]

    errors = [m.group(0).strip() for m in map(ERR_RE.match, text.splitlines()) if m]
    errors = [e for e in errors if not AXI4PC_STOP_RE.search(e)]
    rtl_errors, rtl_warnings = rtl_asserts(text.splitlines())
    errors += rtl_errors
    warned = f" ({rtl_warnings} RTL assertion warning{'s' * (rtl_warnings != 1)})" if rtl_warnings else ""
    entries = [e for e in load_entries(expected) if e.get("test") in (test, "*")
               and (not e.get("when_re") or re.search(e["when_re"], text, re.M))]
    used, bugs = set(), set()

    def match(err, follow_on, evidenced=frozenset()):
        for i, e in enumerate(entries):
            if e.get("check_re"):
                if not re.search(e["check_re"], err):
                    continue
            elif not e.get("check") or e["check"] not in err:
                continue
            req = e.get("requires")
            if (req is not None) == follow_on and (req is None or req in evidenced):
                return i
        return None

    # Bug-specific entries first: they decide which bugs this run evidences.
    pending = []
    for err in errors:
        hit = match(err, False)
        if hit is None:
            pending.append(err)
        else:
            used.add(hit)
            bugs.add(entries[hit].get("bug", "?"))
    evidenced = frozenset(bugs)
    unexplained = []
    for err in pending:
        hit = match(err, True, evidenced)
        if hit is None:
            unexplained.append(err)
        else:
            used.add(hit)

    unexplained += unseen(text.splitlines())

    out = []
    for i, e in enumerate(entries):
        if i not in used and e.get("seed_dependent") != "true":
            out.append(f"XPASS: expected failure did not occur ({e.get('bug', '?')}: {e.get('check') or e.get('check_re', '')}); review the entry")

    if unexplained:
        out.append(f"FAIL: {len(unexplained)} unexpected error(s) in {log}{warned}")
        out += [f"  {err[:200]}" for err in unexplained[:10]]
    elif errors:
        out.append(f"XFAIL: {len(errors)} error(s), all known ({', '.join(sorted(bugs))}): {log}{warned}")
    else:
        out.append(f"PASS: {log}{warned}")
    if rc is not None and str(rc) != "0":
        i = next(i for i, line in enumerate(out) if line.startswith(("PASS", "XFAIL", "FAIL")))
        if out[i].startswith("FAIL"):
            out[i] += status_note(rc)
        else:
            out[i] = f"FAIL: simulator exit status {rc} after the report summary: {log}{warned}"
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("log")
    ap.add_argument("--test", help="test name (default: read from the log)")
    ap.add_argument("--expected", required=True, help="expected_fail.yaml")
    ap.add_argument("--rc",
                    help="the simulator's exit status, or 'unknown' when the job recorded none; "
                         "anything but 0 fails the run (default: none given, the log alone decides)")
    args = ap.parse_args()

    try:
        with open(args.log, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    except FileNotFoundError:
        # The job never ran run.sh (or ran it where the run directory is not visible).
        lines = [nostart_line("no sim.log", args.log, args.rc)]
    except OSError as err:
        lines = [f"FAIL: cannot read {args.log} ({err.strerror or err})"]
    else:
        lines = judge(text, args.log, args.expected, args.test, args.rc)
    print("\n".join(lines))
    if lines[-1].startswith("NOSTART"):
        return 3
    return 1 if any(line.startswith("FAIL") for line in lines) else 0


if __name__ == "__main__":
    sys.exit(main())
