#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
"""Test-plan status from the testlists and the runs under out/.

Reads docs/test_plan_items.yaml, every bench's testlist aggregate (the
[testlist] of its sim config, with testlists/plan_ids.yaml for the plan
items each scenario covers) and the run directories
out/<build>/<test>.rid.*/. A run belongs to a scenario when its test class,
its plusargs (from run.sh, ignoring the seed, wave and coverage arguments)
and its build (TB and CONFIG from the build directory name) match the
scenario; a scenario without `target` matches every T1 config, as
scripts/run_list.py runs it on any. Each item is then:

  covered                        PASS runs of the entries that list it, and no other verdict
  covered, with known failures   PASS runs, and XFAIL runs (known DUT bugs) on the
                                 configurations named
  covered, with failures         PASS runs, and FAIL runs on the configurations named
  xfail-only                     no PASS, only XFAIL runs (known DUT bugs, named)
  failing                        no PASS, at least one FAIL run
  blocked                        no runs; every scenario listing it is tagged `blocked`
  not covered                    no entry lists it, or its entries have no judged runs

The report counts items per feature area of the plan (docs/plan_areas.yaml).
--rid takes only one regression's runs. Only PASS counts, as for coverage. A run's
verdict is the PASS/XFAIL/FAIL line of its verdict.txt (scripts/check_run.py); a run
whose simulator never started (NOSTART) has no such line and counts as incomplete.
The exit status is 1, and nothing is written, when no run is judged or when the
coverage given holds no group.

Runs without a verdict.txt are unjudged and ignored unless --judge, which judges
their sim.log with check_run.py's rules (read-only); a run whose sim.log is still
being written is skipped. Dropped items are listed but not counted.

A merged item (merged_into in the plan) reports through its surviving ID: the
scenarios and bins that name it count for that item. It is not counted in the
totals either, but its row reports "<status> via N.M" with the evidence of its
own case: the scenarios that list the merged ID itself and, with --fc, the bins
that name it. A merged item with neither shows "no evidence of its own".

--fc takes the functional coverage (fc_merged.json from scripts/fc_report.py, e.g.
out/<build>/merged/fc/ or a regression's union/fc/; repeatable, unioned). Each bin
names the plan items it is evidence for (plan_ids, set in the bench's coverage
declarations), and the page then lists, per stimulus-shape item (one that bins
name), its bins hit over total and its holes. Illegal bins aren't counted, and
bins tagged with a spec revision the RTL doesn't implement (v0.8) or as beyond
this RTL (rtl-limit) are counted apart. This doesn't change an item's status.
It lists the items no bin names as well: a passing run is their only evidence, so
nothing measures that the run reached the behaviour.
"""

import argparse
import csv
import glob
import io
import json
import os
import re
import sys
import time
from collections import Counter, defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_run  # noqa: E402
import fc_report  # noqa: E402
import listyaml  # noqa: E402
import plan_areas  # noqa: E402
import sim_cfg  # noqa: E402
import testlist  # noqa: E402

UVM_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STATUSES = ["covered", "covered, with known failures", "covered, with failures", "xfail-only",
            "failing", "blocked", "not covered"]
TBS = {"reg", "axi_selftest", "t1", "l3_unit"}


def t1_configs():
    """The T1 CONFIG names: the plain targets of aou_sim_cfg.toml."""
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import sim_cfg
    return set(sim_cfg.t1_configs())


CONFIGS = t1_configs()
# Plusargs the Makefile adds itself: seed, coverage and wave arguments.
# Arguments the Makefile and run_list.py add to every run (seed, waves, coverage
# outputs), not part of what a run-list entry asks for.
INFRA_ARG = re.compile(r"^\+(UVM_TESTNAME=|ntb_random_seed=|aou_seed=|verilator\+|AXI4_FC_|aou_fc_json=|aou_config=|aou_scenario=|waves\b)")
VERDICT_RE = re.compile(r"^(PASS|XFAIL|FAIL)\b")


def build_key(build):
    """(tb, config) from a build directory name such as vcs-t1-1x512-sp64-cov.

    CONFIG names contain '-', so the config is matched as a whole name after the TB.
    A name without a known TB (an old build) gives tb "", which matches no entry."""
    tb, config, flags = "", "", []
    rest = build.split("-", 1)[1] if "-" in build else ""
    head, _, tail = rest.partition("-")
    if head in TBS:
        tb, rest = head, tail
    for c in sorted(CONFIGS, key=len, reverse=True):
        if rest == c or rest.startswith(c + "-"):
            config, rest = c, rest[len(c) + 1:]
            break
    flags = rest.split("-") if rest else []
    if "noaxi" in flags:
        config += "-noaxi"
    if "assert" in flags:
        config += "-assert"
    return tb, config


def norm_plusargs(text):
    return tuple(sorted(t for t in (text or "").split() if t.startswith("+") and not INFRA_ARG.match(t)))


def run_plusargs(run_sh):
    with open(run_sh, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            if "+UVM_TESTNAME=" in line:
                return norm_plusargs(line.split("2>&1")[0])
    return None


def load_entries(paths, aliases, known, plan_ids=None):
    entries, unknown = [], defaultdict(set)
    for path in paths:
        for e in testlist.entries(path, plan_ids):
            if not e["test"]:
                continue
            tb = e["tb"]
            ids, own = [], []
            for pid in testlist.ids(e["plan_ids"]):
                if pid not in known:
                    unknown[pid].add(e["list"] + ".toml")
                ids.append(aliases.get(pid, pid))
                if pid in aliases:
                    own.append(pid)
            entries.append({
                "test": e["test"], "name": e["name"], "tb": tb,
                "config": e["target"] or ("*" if tb in ("t1", "reg") else ""),
                "seeds": set(e["seeds"]), "seeds_run": set(),
                "plusargs": norm_plusargs(e["plusargs"]), "plan_ids": ids, "merged_ids": own,
                "blocked": e["blocked"], "list": e["list"] + ".toml",
                "verdicts": Counter(), "bugs": set(), "xfail_cfgs": set(), "fail_cfgs": set(),
            })
    return entries, unknown


def read_verdict(run, args):
    """PASS/XFAIL/FAIL with the bug IDs, 'unjudged' or 'incomplete'."""
    vfile, log = os.path.join(run, "verdict.txt"), os.path.join(run, "sim.log")
    lines = None
    if os.path.exists(vfile):
        with open(vfile, encoding="utf-8", errors="replace") as fh:
            lines = fh.read().splitlines()
    elif args.judge and os.path.exists(log):
        with open(log, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
        if "UVM Report Summary" not in text and time.time() - os.path.getmtime(log) < args.settle * 60:
            return "incomplete", set()
        test = os.path.basename(run).split(".rid.")[0]
        lines = check_run.judge(text, log, args.expected, test)
    elif args.judge:
        return "incomplete", set()
    if lines is None:
        return "unjudged", set()
    verdict = next((m.group(1) for m in map(VERDICT_RE.match, reversed(lines)) if m), None)
    if verdict is None:
        return "incomplete", set()
    bugs = set()
    for line in lines:
        if line.startswith("XFAIL"):
            m = re.search(r"all known \(([^)]*)\)", line)
            bugs.update(b.strip() for b in (m.group(1).split(",") if m else []) if b.strip())
    return verdict, bugs


def scan_runs(out_dir, entries, args):
    index = defaultdict(list)
    for e in entries:
        index[(e["test"], e["tb"], e["config"], e["plusargs"])].append(e)
    runs = Counter()
    unmatched = Counter()
    # Whole RID only: "a" must not select "a.b" (the same match as passing_runs.scan()).
    pattern = f"*.rid.{glob.escape(args.rid)}.seed.*" if args.rid else "*.rid.*"
    for run in sorted(glob.glob(os.path.join(out_dir, "*", pattern))):
        if not os.path.isdir(run):
            continue
        build = os.path.basename(os.path.dirname(run))
        if args.build and build not in args.build:
            continue
        test = os.path.basename(run).split(".rid.")[0]
        run_sh = os.path.join(run, "run.sh")
        plusargs = run_plusargs(run_sh) if os.path.exists(run_sh) else None
        if plusargs is None:
            runs["incomplete"] += 1
            continue
        verdict, bugs = read_verdict(run, args)
        runs[verdict] += 1
        if verdict not in ("PASS", "XFAIL", "FAIL"):
            continue
        tb, config = build_key(build)
        hits = index.get((test, tb, config, plusargs), []) + index.get((test, tb, "*", plusargs), [])
        if not hits:
            unmatched[(build, test, " ".join(plusargs))] += 1
            continue
        runs["matched"] += 1
        m = re.search(r"\.seed\.(\d+)\.", os.path.basename(run))
        for e in hits:
            if m:
                e["seeds_run"].add(int(m.group(1)))
            e["verdicts"][verdict] += 1
            e["bugs"] |= bugs
            if verdict == "XFAIL":
                e["xfail_cfgs"].add(config or tb)
            elif verdict == "FAIL":
                e["fail_cfgs"].add(config or tb)
    return runs, unmatched


def entry_label(e):
    cfg = f" [{e['tb']}{'/' + e['config'] if e['config'] not in ('', '*') else ''}"
    seeds = f", seeds {len(e['seeds'] & e['seeds_run'])}/{len(e['seeds'])}]"
    return e["test"] + (" " + " ".join(e["plusargs"]) if e["plusargs"] else "") + cfg + seeds


def item_status(entries):
    if not entries:
        return "not covered", "no run-list entry"
    v = Counter()
    bugs = set()
    for e in entries:
        v += e["verdicts"]
        if not e["verdicts"]["PASS"]:
            bugs |= e["bugs"]
    passing = [e for e in entries if e["verdicts"]["PASS"]]
    if passing:
        ev = f"{v['PASS']} PASS: " + "; ".join(entry_label(e) for e in passing[:3]) + \
            (f" (+{len(passing) - 3} more)" if len(passing) > 3 else "")
        fail_cfgs = sorted(set().union(*(e["fail_cfgs"] for e in entries)))
        xf_cfgs = sorted(set().union(*(e["xfail_cfgs"] for e in entries)))
        xf_bugs = sorted(set().union(*(e["bugs"] for e in entries if e["verdicts"]["XFAIL"])))
        if v["FAIL"]:
            return "covered, with failures", f"{v['FAIL']} FAIL on {', '.join(fail_cfgs)}; " + ev
        if v["XFAIL"]:
            return "covered, with known failures", \
                f"{v['XFAIL']} XFAIL on {', '.join(xf_cfgs)} ({', '.join(xf_bugs) or 'bug not named'}); " + ev
        return "covered", ev
    if v["FAIL"]:
        return "failing", f"{v['FAIL']} FAIL, {v['XFAIL']} XFAIL: " + \
            "; ".join(entry_label(e) for e in entries if e["verdicts"]["FAIL"])
    if v["XFAIL"]:
        return "xfail-only", f"{v['XFAIL']} XFAIL ({', '.join(sorted(bugs)) or 'bug not named'})"
    if all(e["blocked"] for e in entries):
        return "blocked", "; ".join(sorted({e["blocked"] for e in entries}))
    return "not covered", "no judged run of " + "; ".join(entry_label(e) for e in entries[:2]) + \
        (f" (+{len(entries) - 2} more)" if len(entries) > 2 else "")


def evaluate(args):
    items = listyaml.load(args.items)
    known = {i["id"] for i in items}
    aliases = {i["id"]: i["merged_into"] for i in items if i.get("merged_into")}
    paths = args.runlist or [os.path.join(UVM_ROOT, sim_cfg.load(tb)["testlist"]["path"])
                             for tb in ("t1", "reg", "l3_unit", "axi_selftest")]
    side = testlist.load_plan_ids(args.plan_ids) if args.plan_ids else None
    entries, unknown = load_entries(paths, aliases, known, side)
    runs, unmatched = scan_runs(args.out_dir, entries, args)
    by_item = defaultdict(list)
    for e in entries:
        for pid in dict.fromkeys(e["plan_ids"] + e["merged_ids"]):
            by_item[pid].append(e)
    fc, fc_groups = None, 0
    if args.fc:
        bins = load_fc(args.fc)
        fc_groups = len({g for g, _, _ in bins})
        fc = fc_by_item(bins, aliases)
        for pid in fc:
            if pid not in known:
                unknown[pid].add("coverage bins")
    try:
        area_of = plan_areas.assign(items)
        titles = {a["key"]: a["title"] for a in plan_areas.areas()}
        order = [a["key"] for a in plan_areas.areas()]
    except plan_areas.PlanAreaError:
        # Items outside the plan's areas (a fixture, an old plan): group by section.
        area_of = {it["id"]: it["section"] for it in items}
        titles = {it["section"]: f"{it['section']} {it.get('section_title', '')}" for it in items}
        order = list(dict.fromkeys(it["section"] for it in items))
    rows = []
    for it in items:
        own = None
        if it.get("merged_into"):
            status = "merged"
            via, _ = item_status(by_item.get(it["merged_into"], []))
            own = own_evidence(by_item.get(it["id"], []), (fc or {}).get(it["id"], []))
            ev = f"{via} via {it['merged_into']}; " + (f"own evidence: {own}" if own else "no evidence of its own")
        elif it.get("dropped"):
            status, ev = "dropped", it["dropped"]
        else:
            status, ev = item_status(by_item.get(it["id"], []))
        rows.append({**it, "status": status, "evidence": ev, "own": bool(own),
                     "area": titles[area_of[it["id"]]], "area_rank": order.index(area_of[it["id"]])})
    return rows, runs, unmatched, unknown, paths, fc, fc_groups


def own_evidence(entries, bins):
    """A merged item's own evidence: the passing runs of the scenarios that list its ID
    and the hit bins that name it ("" when there is neither)."""
    parts = []
    hit = [b for b in bins if b[3]["hits"] and not fc_report.is_apart(b[3]["spec"])]
    if hit:
        total, _, holes = fc_cells(bins)
        parts.append(f"bins {total} hit" + (f" (holes: {holes})" if holes else ""))
    if any(e["verdicts"]["PASS"] for e in entries):
        status, ev = item_status(entries)
        parts.append(ev if status == "covered" else f"{status}: {ev}")
    return "; ".join(parts)


def load_fc(paths):
    """{(group, point, bin): bin} over fc_merged.json files: a bin is hit when any file hit it."""
    bins = {}
    for path in paths:
        with open(path, encoding="utf-8") as fh:
            db = json.load(fh)
        for g, grp in db["groups"].items():
            for pn, p in grp["points"].items():
                for bn, b in p["bins"].items():
                    m = bins.setdefault((g, pn, bn), {"hits": 0, "spec": "", "illegal": False, "plan_ids": []})
                    m["hits"] += b.get("hits", 0)
                    m["spec"] = m["spec"] or b.get("spec", "")
                    m["illegal"] |= bool(b.get("illegal"))
                    m["plan_ids"] += [i for i in b.get("plan_ids", []) if i not in m["plan_ids"]]
    return bins


AXI4_PORT = re.compile(r"^axi4\.[^.]+\.")


def fc_by_item(bins, aliases):
    """{item: [(group, point, bin, b)]} for the counted bins (not illegal) that name it.
    A bin naming a merged item counts for its surviving item and is listed under the
    merged ID as well (its own evidence)."""
    out = defaultdict(list)
    for (g, pn, bn), b in sorted(bins.items()):
        if b["illegal"]:
            continue
        ids = []
        for i in b["plan_ids"]:
            ids += [aliases.get(i, i)] + ([i] if i in aliases else [])
        for pid in dict.fromkeys(ids):
            out[pid].append((g, pn, bn, b))
    return out


def fc_cells(entries):
    """(hit/total, per-point counts, holes) of an item's bins; revision- and rtl-limit-tagged bins apart.
    The AXI4 monitors' points are summed over their ports (axi4.*)."""
    head = [e for e in entries if not fc_report.is_apart(e[3]["spec"])]
    hit = sum(1 for e in head if e[3]["hits"])
    pts = {}
    for g, pn, _bn, b in head:
        c = pts.setdefault(f"{AXI4_PORT.sub('axi4.*.', g)}.{pn}", [0, 0])
        c[0] += 1 if b["hits"] else 0
        c[1] += 1
    tagged = [e for e in entries if fc_report.is_apart(e[3]["spec"])]
    total = f"{hit}/{len(head)}" + (f" (+{sum(1 for e in tagged if e[3]['hits'])}/{len(tagged)} "
                                    f"{'/'.join(sorted({e[3]['spec'] for e in tagged}))})" if tagged else "")
    holes = [f"{g}.{pn} {bn}" for g, pn, bn, b in head if not b["hits"]]
    return (total, "; ".join(f"{k} {h}/{n}" for k, (h, n) in pts.items()),
            "; ".join(holes[:6]) + (f" (+{len(holes) - 6} more)" if len(holes) > 6 else ""))


def counts(rows):
    c = Counter(r["status"] for r in rows)
    return c


def md_escape(s):
    return str(s).replace("|", "\\|")


def render_md(rows, runs, unmatched, unknown, paths, args, fc=None, fc_groups=0):
    out = io.StringIO()
    w = out.write
    active = [r for r in rows if r["status"] in STATUSES]
    c = counts(rows)
    w("# Test-plan status\n\n")
    w(f"Runs under `{os.path.relpath(args.out_dir, UVM_ROOT) if args.out_dir.startswith(UVM_ROOT) else args.out_dir}`: "
      f"{runs['PASS'] + runs['XFAIL'] + runs['FAIL']} judged ({runs['PASS']} PASS, {runs['XFAIL']} XFAIL, "
      f"{runs['FAIL']} FAIL), {runs['matched']} matched to run-list entries, "
      f"{sum(unmatched.values())} unmatched, {runs['unjudged']} unjudged (no verdict.txt"
      f"{'' if args.judge else '; --judge to judge them'}), {runs['incomplete']} incomplete. "
      f"Run lists: {', '.join(os.path.basename(p) for p in paths)}.\n\n")
    w("## Summary\n\nAn item is covered when a passing run of a scenario that lists it exists; "
      "\"with known failures\" adds that some of its runs are XFAIL on the configurations its evidence "
      "names, each tied to a filed DUT issue in expected_fail.yaml.\n\n")
    w("| Status | Items | P0 | P1 | P2 | P3 |\n|---|---|---|---|---|---|\n")
    for s in STATUSES:
        pc = Counter(r["priority"] for r in active if r["status"] == s)
        w(f"| {s} | {c[s]} | {pc['P0']} | {pc['P1']} | {pc['P2']} | {pc['P3']} |\n")
    pc = Counter(r["priority"] for r in active)
    w(f"| **total** | **{len(active)}** | {pc['P0']} | {pc['P1']} | {pc['P2']} | {pc['P3']} |\n\n")
    merged = [r for r in rows if r["status"] == "merged"]
    w(f"{c['merged']} merged items report through their surviving ID, {sum(r['own'] for r in merged)} of them "
      f"with evidence of their own, and {c['dropped']} are dropped; neither is counted above.\n\n")
    w("## Per area\n\n| Area | Items | Covered | With known failures | With failures | XFAIL only | "
      "Failing | Blocked | Not covered | Merged | Dropped |\n|---|---|---|---|---|---|---|---|---|---|---|\n")
    secs = {}
    for r in sorted(rows, key=lambda r: r["area_rank"]):
        secs.setdefault(r["area"], Counter())[r["status"]] += 1
    for title, sc in secs.items():
        n = sum(sc[s] for s in STATUSES)
        w(f"| {title} | {n} | " + " | ".join(str(sc[s]) for s in STATUSES) +
          f" | {sc['merged']} | {sc['dropped']} |\n")
    w("\n## Items\n\n| ID | Area | Pri | Title | Status | Evidence |\n|---|---|---|---|---|---|\n")
    for r in sorted(rows, key=lambda r: r["area_rank"]):
        title = r["title"] if len(r["title"]) <= 90 else r["title"][:87] + "..."
        w(f"| {r['id']} | {r['area']} | {r['priority']} | {md_escape(title)} | {r['status']} | "
          f"{md_escape(r['evidence'])} |\n")
    if fc is not None:
        w(f"\n## Coverage behind stimulus-shape items\n\nThe functional-coverage bins that name each item "
          f"({', '.join(md_escape(p) for p in args.fc)}). Bins hit over total, illegal bins left out and "
          f"spec-revision- and rtl-limit-tagged bins in parentheses; points sum the AXI4 ports (axi4.*); holes list the first "
          f"bins no passing run hit.\n\n| ID | Title | Status | Bins hit | Points | Holes |\n|---|---|---|---|---|---|\n")
        for r in rows:
            if r["id"] in fc:
                total, pts, holes = fc_cells(fc[r["id"]])
                title = r["title"] if len(r["title"]) <= 60 else r["title"][:57] + "..."
                w(f"| {r['id']} | {md_escape(title)} | {r['status']} | {total} | {md_escape(pts)} | "
                  f"{md_escape(holes) or '-'} |\n")
        none = [r for r in active if r["id"] not in fc]
        pc = Counter(r["priority"] for r in none)
        w(f"\n## Items no coverage bin names\n\n{len(none)} of {len(active)} items"
          f"{' (' + ', '.join(f'{n} {p}' for p, n in sorted(pc.items())) + ')' if none else ''}. "
          "Their evidence is the passing runs that list them: a directed test reaches its behaviour by "
          "what it does, but for random traffic no bin shows that a run reached it. "
          f"Computed from {fc_groups} coverage groups in {len(args.fc)} file(s) (named above): an item whose "
          "bins exist only on a configuration or bench missing there is listed too.\n")
        if none:
            w("\n| ID | Area | Pri | Title | Status |\n|---|---|---|---|---|\n")
            for r in sorted(none, key=lambda r: (r["priority"], r["area_rank"])):
                title = r["title"] if len(r["title"]) <= 90 else r["title"][:87] + "..."
                w(f"| {r['id']} | {r['area']} | {r['priority']} | {md_escape(title)} | {r['status']} |\n")
    bare = [r["id"] for r in merged if not r["own"]]
    if bare:
        w("\n## Merged items with no evidence of their own\n\nNo passing scenario lists them"
          f"{' and no hit bin names them' if fc is not None else ''}: {', '.join(bare)}.\n")
    if unknown:
        w("\n## Plan IDs not in the plan\n\n")
        for pid, lists in sorted(unknown.items()):
            w(f"- {pid} ({', '.join(sorted(lists))})\n")
    if unmatched:
        w("\n## Runs that match no run-list entry\n\n| Build | Test | Plusargs | Runs |\n|---|---|---|---|\n")
        for (build, test, pa), n in sorted(unmatched.items()):
            w(f"| {build} | {test} | {md_escape(pa) or '-'} | {n} |\n")
    return out.getvalue()


def render_csv(rows):
    out = io.StringIO()
    cw = csv.writer(out)
    cw.writerow(["id", "area", "priority", "status", "title", "evidence"])
    for r in rows:
        cw.writerow([r["id"], r["area"], r["priority"], r["status"], r["title"], r["evidence"]])
    return out.getvalue()


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--items", default=os.path.join(UVM_ROOT, "docs", "test_plan_items.yaml"))
    ap.add_argument("--runlist", action="append",
                    help="testlist (repeatable; default: every bench's aggregate from its sim config)")
    ap.add_argument("--plan-ids", default=None,
                    help="scenario -> plan items sidecar (default testlists/plan_ids.yaml)")
    ap.add_argument("--out-dir", default=os.path.join(UVM_ROOT, "out"), help="directory holding <build>/ run dirs")
    ap.add_argument("--expected", default=os.path.join(UVM_ROOT, "expected_fail.yaml"))
    ap.add_argument("--rid", help="only the runs of this regression ID (default: every run)")
    ap.add_argument("--build", action="append",
                    help="only the runs under out/<BUILD>/ (repeatable; default: every build)")
    ap.add_argument("--judge", action="store_true", help="judge runs that have no verdict.txt from their sim.log")
    ap.add_argument("--settle", type=float, default=10,
                    help="with --judge: a sim.log without a report summary changed within this many minutes "
                         "is still running (default 10)")
    ap.add_argument("--fc", action="append", metavar="FC_MERGED_JSON",
                    help="functional coverage (fc_report.py's fc_merged.json; repeatable): list the bins "
                         "behind each stimulus-shape item")
    ap.add_argument("--format", choices=["md", "csv"], default="md")
    ap.add_argument("-o", "--output", help="write here instead of stdout")
    args = ap.parse_args(argv)
    args.out_dir = os.path.abspath(args.out_dir)

    rows, runs, unmatched, unknown, paths, fc, fc_groups = evaluate(args)
    if not runs["PASS"] + runs["XFAIL"] + runs["FAIL"]:
        print(f"no judged run under {args.out_dir}" + (f" with rid {args.rid}" if args.rid else "") +
              "; nothing written", file=sys.stderr)
        return 1
    if fc is not None and not fc_groups:
        print(f"no coverage group in {', '.join(args.fc)}; nothing written", file=sys.stderr)
        return 1
    text = render_csv(rows) if args.format == "csv" else render_md(rows, runs, unmatched, unknown,
                                                                     paths, args, fc, fc_groups)
    if args.output:
        with open(args.output, "w", encoding="utf-8") as fh:
            fh.write(text)
    else:
        sys.stdout.write(text)
    c = counts(rows)
    print("plan status: " + ", ".join(f"{c[s]} {s}" for s in STATUSES) +
          f" ({c['merged']} merged, {sum(r['own'] for r in rows if r['status'] == 'merged')} with evidence of "
          f"their own; {c['dropped']} dropped)" + (f" -> {args.output}" if args.output else ""),
          file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
