#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
"""Check the model's rules.csv against the rule IDs its code and texts use.

A rule is emitted when its ID is inside a string literal of the model's own
source (uvm/, interface/); the self-test only refers to rules, as comments and
the README do.

Errors (exit status 1):
  - an ID that is emitted or referred to and has no row;
  - a row that is never emitted, unless its checker is "by construction ...",
    "n/a" or "not checked ...";
  - a row with more or fewer fields than the header (an unquoted comma);
  - a duplicated row, or a scope other than PL (the rule binds the Protocol
    Layer), Adapter or N/A (the model's interfaces cannot show it).
"""

import argparse
import csv
import os
import re
import sys

HOME = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ID_RE = re.compile(r"(?<![A-Za-z0-9_-])FDI-R[0-9]+(?![A-Za-z0-9_])")
STRING_RE = re.compile(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\\n])*"', re.S)
UNEMITTED_OK = ("by construction", "n/a", "not checked")
SCOPES = ("PL", "Adapter", "N/A")


def files(root, exts):
    for dirpath, dirnames, names in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if d != "build")
        for n in sorted(names):
            if n.endswith(exts):
                yield os.path.join(dirpath, n)


def read(path):
    with open(path, encoding="utf-8", errors="replace") as fh:
        return fh.read()


def check(home):
    """(errors, number of rows, number of emitted rules)"""
    with open(os.path.join(home, "rules.csv"), encoding="utf-8") as fh:
        table = list(csv.DictReader(fh))
    rules = {r["rule"]: r for r in table}
    # DictReader files extra fields under None and fills missing ones with None.
    errors = [f"rules.csv: {r['rule']} does not have the header's number of fields"
              for r in table if None in r or None in r.values()]
    if errors:
        return errors, len(rules), 0
    if not rules:
        errors.append("rules.csv has no rows")
    if len(rules) != len(table):
        errors.append("rules.csv: a rule has more than one row")
    emitted, referenced = {}, {}
    for sub in ("uvm", "interface"):
        for path in files(os.path.join(home, sub), (".sv", ".svh")):
            for tok in STRING_RE.findall(read(path)):
                if tok.startswith('"'):
                    for rid in ID_RE.findall(tok):
                        emitted.setdefault(rid, os.path.relpath(path, home))
    for path in files(home, (".sv", ".svh", ".md", ".txt", ".toml")):
        for rid in ID_RE.findall(read(path)):
            referenced.setdefault(rid, os.path.relpath(path, home))
    for rid, where in sorted(referenced.items()):
        if rid not in rules:
            errors.append(f"{where}: {rid} has no row in rules.csv")
    for rid, row in sorted(rules.items()):
        if row["scope"] not in SCOPES:
            errors.append(f"rules.csv: {rid}: scope {row['scope']!r} is none of {SCOPES}")
        if rid not in emitted and not row["checker"].startswith(UNEMITTED_OK):
            errors.append(f"rules.csv: {rid} ({row['checker']}) is never emitted by the model")
    return errors, len(rules), len(emitted)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--home", default=HOME, help="the model's directory (default: this copy)")
    args = ap.parse_args(argv)
    errors, nrules, nemitted = check(args.home)
    for e in errors:
        print(e, file=sys.stderr)
    if errors:
        return 1
    print(f"UCIe FDI model rules: {nrules} rules, {nemitted} emitted, all listed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
