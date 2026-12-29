#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
#
# Runs the self-test list (tests.txt) through the Makefile's `run` target:
#   regress.sh <parallel jobs> <all | ci | name...>
# One PASS or FAIL line per run, then a total. Exits non-zero when a run
# failed, a name is unknown or nothing was selected. The runs named x.* need a
# simulator with unknown values: with SIM=verilator they are left out. SIM, SEED and UVM_HOME come
# from the environment (`make regress` sets them).

jobs=$1
shift
cd "$(dirname "$0")" || exit 2

if [ "$jobs" = --one ]; then
  # One run: its name; the test and plusargs are the rest of its line.
  line=$(awk -v n="$1" '$1 == n { $1 = ""; print }' tests.txt)
  set -- "$1" $line
  name=$1
  test=$2
  shift 2
  exec "${MAKE:-make}" --no-print-directory run TEST="$test" RUN_TAG="$name" PLUSARGS="$*"
fi

case "$jobs" in
  '' | *[!0-9]*) echo "regress: JOBS must be a number, not '$jobs'"; exit 2 ;;
esac
bad=$(awk '!/^#/ && NF == 1 { print $1 " (no test)" } !/^#/ && NF && n[$1]++ { print $1 " (twice)" }' tests.txt)
[ -z "$bad" ] || { echo "regress: tests.txt: $bad"; exit 2; }
all=$(awk '!/^#/ && NF > 1 { print $1 }' tests.txt)
case "$*" in
  all) names=$all ;;
  ci)  names=$(echo "$all" | grep '^ci\.') ;;
  *)
    names=$(printf '%s\n' "$@")
    for n in $names; do
      echo "$all" | grep -Fqx "$n" || { echo "regress: no run named $n in tests.txt"; exit 2; }
    done ;;
esac
if [ "$SIM" = verilator ]; then
  skipped=$(echo "$names" | grep -c '^x\.')
  names=$(echo "$names" | grep -v '^x\.')
  [ "$skipped" -eq 0 ] || echo "regress: $skipped run(s) with unknown values left out on Verilator"
fi
[ -n "$names" ] || { echo "regress: no run selected"; exit 2; }
total=$(echo "$names" | wc -l)
if echo "$names" | xargs -P "$jobs" -n 1 ./regress.sh --one 2>/dev/null; then
  echo "regress: all $total runs passed"
else
  echo "regress: some of the $total runs failed (FAIL above)"
  exit 1
fi
