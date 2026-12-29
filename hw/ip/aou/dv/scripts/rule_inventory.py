#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
"""Checker inventory: AoU and FDI rules -> primary checker -> evidence.

Reads checkers/rules.csv, and the rules.csv of each VIP that keeps its own (the
UCIe FDI model's FDI-Rnn, found through the sim config) (rule, checker, secondary, scope, description,
reference) and the rule ledger every T1 run prints at its end
("RULE-LEDGER <rule> <checker> checks=<n> fires=<n>", checkers/aou_rule_log.svh)
from the runs under out/. For each rule of the two normative lists (AOU-R1..R45,
the AoU spec's checkable rules; FDI-R01..R41, FDI handshake rules from UCIe r3.0
chapter 10) it reports the primary checker, the test that exercises it most, and
the evidence: fires in a passing negative test (the test expected them) and
checks in passing runs.

A checker named "via AOU-Rn" reports under that rule's ID; its evidence is that
rule's. Scope DUT: the rule binds the DUT; MODEL: it binds our model of the partner
(remote die or Adapter: self-checked, or held by construction); N/A: the DUT's interface cannot
exercise it (the reason is in the description).

Every run under --out-dir counts unless --rid names the run sets to use (repeat
it, e.g. a full regression's rid and an L3 unit list's), so the inventory can be
regenerated from known runs only; name the head and the rids in the commit. A rid
matches exactly (--rid full does not take the runs of rid full.rerun), and a rid
that matches no run directory is an error, not an inventory of fewer runs.

Writes docs/checker_inventory.md (or -o) and prints the summary counts.

--check reads no runs and writes nothing: it fails when --refresh would change the inventory (-o).
`make check-config` runs it.

--refresh reads no runs either: it rewrites the inventory from the rules.csv files and keeps the
evidence already in it. A rule that is new, or whose checker changed, gets none (0 checks).

--never FILE writes a different page instead: every rule of these rules.csv files, of
every family, that binds the DUT or our models and that no checker evaluated (ledger lines
with checks=0 or none at all) in the passing and expected-fail runs of the T1 and register
benches. Failing runs and the unit benches, which have no DUT, don't count. A rule on
it was not proven by those runs, whatever its checker would have said. Rules
held by construction or marked "not checked" have no ledger line and are listed
apart. --build keeps only the named builds. scripts/regress.py writes the page as
never_evaluated.md beside each regression's summary.
"""

import argparse
import csv
import glob
import os
import re
import sys
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sim_cfg  # noqa: E402

UVM_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LEDGER = re.compile(r"RULE-LEDGER (\S+) (\S+) checks=(\d+) fires=(\d+)")
NORMATIVE = [f"AOU-R{i}" for i in range(1, 46)] + [f"FDI-R{i:02d}" for i in range(1, 42)]


# Rules of the UCIe FDI model that its own monitors do not check, and the bench's rule
# whose checker covers them on this DUT.
COVERED_BY = {
    "FDI-R04": "AOU-R3",   # a mis-mapped DUT flit decodes to undefined granules
    "FDI-R24": "FDI-M01",  # the bringup model predicts lp_state_req from pl_inband_pres
}
# Which side a VIP's rule binds, seen from this bench: the DUT is the Protocol Layer.
VIP_SCOPE = {"PL": "DUT", "Adapter": "MODEL"}
# Rules on signals this DUT has no pin for (lp_corrupt_crc, lp_dllp_valid, lp_retimer_crd,
# lp_stream): the top ties them off, so the rules judge nothing of the DUT.
NO_PIN = {"FDI-R59", "FDI-R60", "FDI-R61", "FDI-R62", "FDI-R63", "FDI-R64"}


def load_rules(path, vips=()):
    """The rows of the bench's rules.csv and of each VIP home's, by rule."""
    with open(path, encoding="utf-8") as fh:
        rules = {r["rule"]: r for r in csv.DictReader(fh)}
    for home in vips:
        with open(os.path.join(home, "rules.csv"), encoding="utf-8") as fh:
            for r in csv.DictReader(fh):
                r["scope"] = "N/A" if r["rule"] in NO_PIN else VIP_SCOPE.get(r["scope"], r["scope"])
                if r["rule"] in COVERED_BY and r["checker"].startswith("not checked"):
                    r["checker"] = f"via {COVERED_BY[r['rule']]}"
                rules[r["rule"]] = r
    return rules


def verdict_of(run):
    p = os.path.join(run, "verdict.txt")
    if not os.path.exists(p):
        return "unjudged"
    with open(p, encoding="utf-8", errors="replace") as fh:
        words = [ln.split(":")[0].split()[0] for ln in fh if ln.split(":")[0].strip()]
    # XPASS notes come before the verdict.
    return next((w for w in words if w != "XPASS"), "unjudged")


def rid_of(run):
    """The rid of a run directory named <test>.rid.<rid>.seed.<seed>... (a rid may
    contain dots), or None when the name has no such part."""
    m = re.search(r"\.rid\.(.+?)\.seed\.", os.path.basename(run))
    return m.group(1) if m else None


# A run prints its ledger at the end; a whole sim.log can be hundreds of MB.
TAIL = 4 << 20


def ledger_lines(log):
    """The (rule, checker, checks, fires) lines of a sim.log, from its last TAIL bytes
    (the whole file when those hold none)."""
    size = os.path.getsize(log)
    for start in ([size - TAIL, 0] if size > TAIL else [0]):
        with open(log, "rb") as fh:
            fh.seek(start)
            text = fh.read().decode("utf-8", errors="replace")
        lines = [m.groups() for m in LEDGER.finditer(text)]
        if lines:
            return lines
    return []


def scan(out_dir, rids=None, builds=None):
    """({(rule, checker): {"checks": n, "fires": [(test, n, verdict, build)], ...}},
    runs with a ledger, how many of them count for "checks", {rid: run directories it matched})

    rids: run sets to read, each matched exactly against the run directory's rid;
    None: all. builds: build directory names to read; None: all."""
    led = defaultdict(lambda: {"checks": 0, "check_tests": defaultdict(int), "fires": []})
    nruns = ncounted = 0
    matched = {r: 0 for r in rids or ()}
    for run in sorted(glob.glob(os.path.join(out_dir, "*", "*.rid.*"))):
        if builds is not None and os.path.basename(os.path.dirname(run)) not in builds:
            continue
        if rids is not None:
            rid = rid_of(run)
            if rid not in matched:
                continue
            matched[rid] += 1
        log = os.path.join(run, "sim.log")
        if not os.path.exists(log):
            continue
        build = os.path.basename(os.path.dirname(run))
        test = os.path.basename(run).split(".rid.")[0]
        verdict = verdict_of(run)
        lines = ledger_lines(log)
        if not lines:
            continue
        nruns += 1
        # Hits count on the DUT only (the T1 and register benches); unit
        # benches check our models.
        counted = verdict in ("PASS", "XFAIL") and ("-t1-" in build or "-reg-" in build)
        ncounted += counted
        for rule, who, checks, fires in lines:
            e = led[(rule, who)]
            checks, fires = int(checks), int(fires)
            if counted:
                e["checks"] += checks
                e["check_tests"][test] += checks
            if fires:
                kind = "negative" if verdict in ("PASS", "XFAIL") else "failing"
                e["fires"].append((test, fires, kind, build))
    return led, nruns, ncounted, matched


def never_evaluated(rules, led):
    """(never, apart): the rules that bind the DUT or our models and have no evaluation by
    any checker, as [(rule row, rule whose evidence counts)], and those with no ledger line by
    design (held by construction, or not checked)."""
    checks = defaultdict(int)
    for (rule, _who), e in led.items():
        checks[rule] += e["checks"]
    never, apart = [], []
    for rule, row in rules.items():
        if (row.get("scope") or "").strip() == "N/A":
            continue
        _who, via, kind = primary_of(row)
        if kind in ("construction", "none"):
            apart.append((row, rule))
        elif not checks[via or rule]:
            never.append((row, via or rule))
    return never, apart


def write_never(path, rules, led, ncounted, what):
    never, apart = never_evaluated(rules, led)
    n = sum(1 for r in rules.values() if (r.get("scope") or "").strip() != "N/A")

    def table(rows):
        out = ["| Rule | Scope | Checker | Rule (summary) |", "|---|---|---|---|"]
        for row, _ in rows:
            out.append("| " + " | ".join((row.get(k) or "").replace("|", "/") for k in
                                         ("rule", "scope", "checker", "description")) + " |")
        return out
    lines = ["# Rules never evaluated", "",
             "Rules of `checkers/rules.csv` and the UCIe FDI model's `rules.csv` that no checker evaluated "
             f"in {what}: the rule ledgers of {ncounted} T1 and register-bench runs that passed or failed as "
             "expected. Other failing runs and the unit benches are not counted, so a rule evaluated only "
             "there is listed. The counted runs prove nothing about a rule listed here: its checker was not "
             "built, its condition never arose, or it does not report to the ledger.", "",
             f"{len(never)} of {n} rules that bind the DUT or the bench's models "
             f"({sum(1 for r, _ in never if r['scope'].strip() == 'DUT')} of them on the DUT); "
             f"{len(apart)} of the rest have no evaluation to count.", ""]
    lines += table(never) if never else ["None."]
    if apart:
        lines += ["", "## Held by construction or not checked", "",
                  "The bench's model can't break the first kind; the CSV gives the reason for the second.", ""]
        lines += table(apart)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")
    print(f"never evaluated: {len(never)} of {n} rules")
    print(f"wrote {path}")


def primary_of(row):
    """(class name or None, via-rule or None, kind) of the checker column."""
    c = (row.get("checker") or "").strip()
    m = re.match(r"via (\S+)", c)
    if m:
        return None, m.group(1), "via"
    if c.startswith("by construction"):
        return c, None, "construction"
    if c.startswith("n/a") or c.startswith("not checked") or not c:
        return None, None, "none"
    if any(sep in c for sep in (";", "/", ",")):
        return c, None, "multiple"
    return c, None, "checker"


def extra_rules(rules):
    """The rules the inventory lists beyond NORMATIVE."""
    return sorted((k for k in rules if k.startswith(("AOU-", "FDI-", "AXI-R")) and k not in NORMATIVE),
                  key=lambda s: (s.split("-")[0], s))


def evidence_key(rules, rule):
    """The (rule, checker) whose ledger lines are the evidence for rule; checker None: none."""
    who, via, _ = primary_of(rules[rule])
    return (via, primary_of(rules.get(via, {}))[0]) if via else (rule, who)


def old_evidence(path, rules):
    """(led, runs) as scan() gives them, from the tables of the inventory at path, for the
    rules whose checker, and that of the rule they are "via", is still the same."""
    rows, nruns = {}, 0
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            if m := re.match(r"Runs with a ledger: (\d+)", line):
                nruns = int(m.group(1))
            c = [x.strip() for x in line.strip().strip("|").split("|")]
            if re.fullmatch(r"(AOU|FDI|AXI)-\w+", c[0]) and c[0] in rules:
                rows[c[0]] = (c[3], *c[5:8]) if c[0] in NORMATIVE else (c[1], "", *c[3:5])
    changed = {r for r in rows if rows[r][0] != rules[r]["checker"].replace("|", "/").strip()}
    led = {}
    for rule, (_checker, top, checks, fired) in rows.items():
        key = evidence_key(rules, rule)
        # A row of the second table names no test, so it doesn't replace that of a "via" rule.
        if rule not in changed and key[0] not in changed and (top or key not in led):
            led[key] = {"checks": int(checks), "check_tests": {top: int(checks)} if top else {},
                        "fires": [(t, int(n), kind, "") for kind, t, n in
                                  re.findall(r"(negative|failing): (\S+) \((\d+)\)", fired)]}
    return led, nruns


def evidence(led, rule, who):
    e = led.get((rule, who))
    if e is None:
        return 0, [], ""
    top = max(e["check_tests"].items(), key=lambda kv: kv[1])[0] if e["check_tests"] else ""
    return e["checks"], e["fires"], top


def fmt_fires(fires):
    best = {}
    for test, n, kind, _build in fires:
        k = (kind, test)
        best[k] = best.get(k, 0) + n
    order = {"negative": 0, "failing": 1}
    parts = [f"{kind}: {test} ({n})" for (kind, test), n in
             sorted(best.items(), key=lambda kv: (order[kv[0][0]], -kv[1]))[:3]]
    return "; ".join(parts)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--rules", default=os.path.join(UVM_ROOT, "uvm", "env", "checkers", "rules.csv"))
    ap.add_argument("--out-dir", default=os.path.join(UVM_ROOT, "out"))
    ap.add_argument("--rid", action="append", default=None,
                    help="read only runs of exactly this rid (repeatable; default: every run; "
                         "a rid with no run is an error)")
    ap.add_argument("--build", action="append", default=None,
                    help="read only the runs under this build directory of --out-dir (repeatable)")
    ap.add_argument("--never", metavar="FILE",
                    help="write only the page of rules no counted run evaluated, here")
    ap.add_argument("--check", action="store_true",
                    help="fail when --refresh would change the inventory; reads no runs, writes nothing")
    ap.add_argument("--refresh", action="store_true",
                    help="rewrite the inventory from the rules.csv files, keeping its evidence; reads no runs")
    ap.add_argument("-o", "--output", default=os.path.join(UVM_ROOT, "docs", "checker_inventory.md"))
    args = ap.parse_args(argv)

    rules = load_rules(args.rules, sim_cfg.vip_homes())
    if args.refresh or args.check:
        led, nruns = old_evidence(args.output, rules)
        ncounted, matched = 0, {}
    else:
        led, nruns, ncounted, matched = scan(args.out_dir, args.rid, args.build)
    unmatched = [r for r, n in matched.items() if n == 0]
    if unmatched:
        print(f"no run under {args.out_dir} has rid " + ", ".join(repr(r) for r in unmatched) +
              " (a rid matches exactly); nothing written", file=sys.stderr)
        return 1
    if not (nruns or args.never or args.refresh or args.check):
        print(f"no run under {args.out_dir}" + (" in build " + ", ".join(args.build) if args.build else "") +
              " has a rule ledger; nothing written", file=sys.stderr)
        return 1
    if args.never:
        if not ncounted:
            print("no passing T1 or register-bench run has a rule ledger; nothing written", file=sys.stderr)
            return 1
        write_never(args.never, rules, led, ncounted,
                    "regression " + ", ".join(args.rid) if args.rid else f"the runs under {args.out_dir}")
        return 0
    missing_rows = [r for r in NORMATIVE if r not in rules]
    if missing_rows:
        print("rules.csv lacks normative rules: " + " ".join(missing_rows), file=sys.stderr)
        return 1

    rows, counts = [], defaultdict(list)
    for rule in NORMATIVE:
        row = rules[rule]
        scope = (row.get("scope") or "").strip()
        kind = primary_of(row)[2]
        ev_rule, ev_who = evidence_key(rules, rule)
        checks, fires, top = evidence(led, ev_rule, ev_who) if ev_who else (0, [], "")
        good_fire = [f for f in fires if f[2] == "negative"]
        if scope == "N/A":
            status = "n/a"
        elif kind == "none":
            status = "missing"
        elif kind == "multiple":
            status = "duplicated"
        elif kind == "construction":
            status = "by construction"
        elif checks == 0 and not fires:
            status = "never runs"
        elif good_fire:
            status = "fired"
        else:
            status = "hit"
        if scope != "N/A" and kind in ("checker", "via") and not good_fire:
            counts["never fired"].append(rule)
        counts[status].append(rule)
        if scope != "N/A" and kind in ("checker", "via"):
            counts["one primary"].append(rule)
        prim = row.get("checker", "")
        rows.append((rule, scope, row.get("description", ""), prim, row.get("secondary", ""),
                     top, checks, fmt_fires(fires), status))

    total = len(NORMATIVE)
    applicable = [r for r in NORMATIVE if (rules[r].get("scope") or "") != "N/A"]
    lines = [
        "<!--", "SPDX-License-Identifier: Apache-2.0",
        "SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc", "-->", "",
        "# Checker inventory", "",
        "Generated by `scripts/rule_inventory.py` (`make rule_inventory`) from "
        "`checkers/rules.csv`, the UCIe FDI model's `rules.csv` and the rule ledgers of the runs "
        "under `out/`; edit the CSVs, "
        "not this file. The normative lists are the AoU specification's 45 checkable rules "
        "(the T1 bench runs v0.8 by default; rules that exist only in v0.8 are marked) and "
        "41 FDI handshake rules (FDI-R01..R41) from UCIe r3.0 chapter 10. Rule texts are "
        "summaries; the reference column of the CSV gives the section.", "",
        "Scope: **DUT** rules bind the DUT and are checked on its outputs. **MODEL** rules "
        "bind the partner the testbench models (the Adapter or the remote die, our L1/L2/L3 "
        "models): they are self-checked or held by construction. **N/A** rules cannot be exercised through this DUT's interface. A "
        "checker written `via AOU-Rn` reports under that rule's ID.", "",
        "Evidence: *checks* counts the rule's evaluations by its primary checker in "
        "passing clean T1 and register-bench runs (hits on the DUT); *fired* lists runs where it reported a "
        "violation: a *negative* test that expected it (injection, including the L3 unit "
        "bench) or a *failing* run. Status *fired* means fired in a negative test; *hit* "
        "means only evaluated in passing runs. A rule added or given another checker since those "
        "runs (`--refresh`) shows 0 checks and *never runs* until the next regeneration.", "",
        f"Runs with a ledger: {nruns}.", "",
        "## Summary", "",
        "| | Rules |", "|---|---|",
        f"| Normative rules | {total} (AoU 45, FDI 41) |",
        f"| Applicable (DUT or MODEL) | {len(applicable)} |",
        f"| N/A for this DUT | {len(counts['n/a'])} |",
        f"| Exactly one primary checker | {len(counts['one primary'])} |",
        f"| Held by construction (model side) | {len(counts['by construction'])} |",
        f"| Missing a checker | {len(counts['missing'])} {' '.join(counts['missing'])} |",
        f"| Two or more primary checkers | {len(counts['duplicated'])} "
        f"{' '.join(counts['duplicated'])} |",
        f"| Checker never runs | {len(counts['never runs'])} {' '.join(counts['never runs'])} |",
        f"| Fired in a negative test | {len(counts['fired'])} |",
        f"| Hit in passing runs only (never fired) | {len(counts['hit'])} "
        f"{' '.join(counts['hit'])} |",
        f"| Primary never fired (hit-only plus never-runs) | {len(counts['never fired'])} |",
        "",
        "## Rules", "",
        "| Rule | Scope | Rule (summary) | Primary checker | Secondary | Exercised by | Checks | "
        "Fired | Status |",
        "|---|---|---|---|---|---|---|---|---|",
    ]
    for r in rows:
        lines.append("| " + " | ".join(str(x).replace("|", "/") for x in r) + " |")
    extra = extra_rules(rules)
    if extra:
        lines += ["", "## Additional AoU, FDI and AXI rules", "",
                  "Rules the testbench checks beyond the two normative lists. The AXI rules are the "
                  "port monitor's; each is broken on purpose in the AXI self-test "
                  "(`aou_axi_selftest_neg_test`; AXI-R18 only on a four-state simulator).", "",
                  "| Rule | Checker | Rule (summary) | Checks | Fired |", "|---|---|---|---|---|"]
        for k in extra:
            who, _, _ = primary_of(rules[k])
            checks, fires, _ = evidence(led, k, who) if who else (0, [], "")
            lines.append(f"| {k} | {rules[k]['checker']} | {rules[k]['description']} | {checks} | "
                         f"{fmt_fires(fires)} |")
    text = "\n".join(lines) + "\n"
    if args.check:
        with open(args.output, encoding="utf-8") as fh:
            if fh.read() == text:
                return 0
        print(f"{args.output} is out of date; run scripts/rule_inventory.py --refresh", file=sys.stderr)
        return 1
    with open(args.output, "w", encoding="utf-8") as fh:
        fh.write(text)
    quiet = ("one primary", "fired", "n/a", "by construction")
    for k in ("one primary", "by construction", "n/a", "missing", "duplicated", "never runs",
              "fired", "hit", "never fired"):
        print(f"{k:16} {len(counts[k]):3} {'' if k in quiet else ' '.join(counts[k])}")
    print(f"wrote {args.output}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
