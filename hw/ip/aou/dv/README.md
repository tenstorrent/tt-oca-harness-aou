<!-- SPDX-License-Identifier: Apache-2.0 -->
<!-- SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc -->
# AoU DV

## Overview

DV environment for AoU (AXI-over-UCIe), the adapter in `RTL/` that carries AXI4
traffic from up to four resource planes over the UCIe Flit-Die Interface. It is
one SystemVerilog UVM bench with four tops: `tb/tb_top.sv` puts `AOU_TOP`
against layered models of the remote die (L1 FDI, L2 link state, L3 AoU
protocol, L4 AXI), and three smaller tops cover the register file alone, the L3
model against the FDI checker, and the AXI agents in loopback. No commercial VIP
is used; every model is the bench's own, and the base classes come from the OCAH
library of [tt-oca-harness](https://github.com/tenstorrent/tt-oca-harness).

The bench runs in two ways from the same sources, sim configs and testlists:
standalone from this directory's `Makefile` (VCS or Verilator), which is the
flow of record, and through the tt-oca-harness runner `run_dv.py` once this
repository is vendored into the harness. [docs/DECISIONS.md](docs/DECISIONS.md)
records why the bench is built the way it is, [AGENTS.md](AGENTS.md) holds the
working rules for people and coding agents, and [OPEN_ITEMS.md](OPEN_ITEMS.md)
the running list of what the layout migration left open.

It started from the Verilator UVM flow contributed in GitHub PR 80 by Vinh
Trieu and Quang Le (VNCHIPLabs); see [Acknowledgements](#acknowledgements).

## Prerequisites

| Need | Why | Notes |
| --- | --- | --- |
| Python 3.12 or later | every script | TOML is read with the standard library's `tomllib`; `make lint`, `make script-tests` and `scripts/bugs/*` also need PyYAML (`pip install -r requirements.txt` at the repository root) |
| Ruff | `ruff check`, `make lint` | Lints the Python scripts with the rule set in the repository's `ruff.toml`; CI pins the version in `.github/tool-versions.env` (`RUFF_VERSION`, `.github/workflows/python.yml`) |
| GNU Make, Git, a C++20 compiler | the standalone flow | Verilator builds compile C++20 with coroutines (`--timing`); g++ 8 is too old |
| Verilator 5.052 or later | `SIM=verilator` | CI builds the version pinned in `.github/tool-versions.env` (`VERILATOR_VERSION`, `.github/workflows/uvm-smoke.yml`); `--timing` and `randomize()` through z3 |
| Verible (`verible-verilog-lint`) | `make lint` | The version CI pins in `.github/tool-versions.env` (`VERIBLE_VERSION`) |
| VCS | `SIM=vcs` | The default when `vcs` is on `PATH`; the full regressions and coverage run here |
| LSF (`bsub`) | builds and runs at scale | Optional: `LSF=0` runs on the current host; site options in the git-ignored `site/site.mk` |
| `make setup` | fetches the pinned uvm-core, the OCAH library, z3, PeakRDL and pywellen into the git-ignored `.deps/` | No network after it; the pins are in `scripts/get_*.sh` |
| tt-oca-harness checkout with `uv` | "Through tt-oca-harness" below | Only for the harness leg |

## Getting Started

```sh
cd hw/ip/aou/dv
make setup                                   # one-time: uvm-core, ocah_lib, z3, PeakRDL, pywellen
make test                                    # build TB=t1 CONFIG=1x512-sp64, run aou_sanity_test
make build SIM=verilator                     # or SIM=vcs; TB=reg|l3_unit|axi_selftest for the other tops
make run TEST=aou_dp_random_test SEED=3 PLUSARGS='+dp_dir=both'
python3 scripts/run_list.py --items smoke    # the bring-up gate (4 scenarios)
python3 scripts/run_list.py --items functional -j 16 --rid nightly
python3 scripts/run_list.py --target 4x512-sp64 -j 16   # every scenario on one target
make check-config                            # sim configs, testlists, rules, RAL, plan items and docs freshness (what CI runs before building)
make lint                                    # check-config, script self-tests, ruff, Verible and Verilator lint, FDI checker guards
```

`--items` takes a scenario name or a testlist group (`smoke`, `ci`, the areas `g1a`,
`g1b`, `t1_api`, `fdi`, `datapath`, `features`, `stress`, `link`, `errors`,
`err_int`, `lifecycle`, `matrix`, `perf`, `assertions`, and `functional`,
`all`); `--tb reg` selects the register bench and its testlist. `make help`
lists every make target and variable. GitHub CI (`.github/workflows/uvm-smoke.yml`) runs
the `ci` group on Verilator at seed 1 (`--reseed 1`) on three builds, `1x512-sp64`,
`4xmix4211-sp128` and `2x512-tp32_64`, plus the `registers` group on the first; the
group's comment in `testlists/all.toml` says how it was chosen.

### Run everything

`scripts/regress.py` is the full regression: it builds every bench the testlists need
and runs every scenario on it, then prints one summary. `python3 scripts/regress.py --help`
lists every option and what each step does; `make regress` is a shorthand that passes
make variables to it (table below). It needs the
[prerequisites](#prerequisites) for the simulator you pick, `make setup`, and
preferably LSF. Without `bsub` (or with `LSF=0`) the builds go one after another on
the current host and each list runs as many runs at once as it has CPUs, so use a
machine of your own, never a shared login host.

```sh
python3 scripts/regress.py --help                       # every option, every step
python3 scripts/regress.py --sim vcs --rid full1        # every CONFIG, every bench, every testlist
python3 scripts/regress.py --sim verilator --rid full1v # the same on Verilator
python3 scripts/regress.py --sim vcs --rid pr1 --configs "1x512-sp64 2x512-tp32_64" --items "smoke ci assertions"
python3 scripts/regress.py --sim vcs --rid nop1 --lists all,-perf  # every testlist but perf
python3 scripts/regress.py --sim vcs --rid fast1 --lists all,-perf --reseed 1 --fresh-seeds  # the fast tier
python3 scripts/regress.py --sim vcs --rid full1 --dry-run   # the plan and the run counts only
make regress SIM=vcs RID=full1                          # the same as the second line
```

What it does, in steps (`STEPS=build,run,summary`, plus `cov` with `COV=1`):

1. **build**: `make build` of the T1 bench (`TB=t1`) and the register bench (`TB=reg`)
   for every configuration (`make configs`), the `RTL_ASSERT=1` build of every
   configuration with a `<CONFIG>-assert` target, on VCS the X-propagation build
   (`XPROP=tmerge`) of the first configuration, and the two model unit benches
   (`TB=l3_unit`, `TB=axi_selftest`): 45 builds on VCS, 44 on Verilator.
2. **run**: one `scripts/run_list.py` per build, with `--per-list`: T1 runs every
   testlist `all.toml` includes except `assertions.toml`, which runs on the `-assert`
   builds; the X-propagation build runs the `xprop` group (one run, the core reset
   under traffic); the register bench runs `registers.toml` and the unit benches their own
   lists. That is about 11,000 runs on VCS (10,830 T1, 357 register, 54 assertion, 22 unit).
3. **cov** (`COV=1` only): `make cov_report` per configuration for this RID's
   passing runs, the register bench's folded in, then the union over the
   configurations in `out/regress/<RID>/union/`: code coverage (`urg -map AOU_CORE_TOP`
   on VCS, `verilator_coverage` on Verilator) and functional coverage (`fc_report.py`).
   The unit benches have no DUT and the `-assert` builds are left out of coverage.
   The configurations differ in DUT parameters, so on VCS a module merges across them
   only where its shape matches (urg warns `UCAPI-MAP-SHAPEMISMATCH` for the rest);
   read the union's instance rows, not its module-definition table, which holds the
   first configuration's modules only.
4. **summary**: a table per bench (T1, reg, assert, xprop, l3_unit, axi_selftest) of runs, PASS,
   XFAIL, FAIL and XPASS from the results CSVs, every FAIL and XPASS run with its run
   directory and the `make run ... WAVES=1` line that repeats it, and an overall
   result. A run whose simulator never started (`NOSTART`) counts as FAIL. The exit
   status is 1 when any run is FAIL or XPASS, or a build has no results.

Under LSF every build starts at once, then every `run_list.py`, each with `RUN_JOBS`
runs in flight (default 8; the CPU count with `LSF=0`), steerable live through its
control file `out/<build>/<RID>.ctl` ([Regressions](#regressions)). On VCS the whole
regression is about 14 CPU hours: each build takes about a minute, and the runs take
well under an hour of wall time when LSF grants the slots (up to about 200 at once). A
Verilator run costs about twice the CPU of a VCS run, and a Verilator T1 build takes
several minutes (four or more); `COV=1` costs about three and a half times the CPU of
a plain VCS run. `build/metrics.jsonl` records every job, so your own numbers are there.

**Fast tier.** `--reseed 1 --fresh-seeds --lists all,-perf` runs one run of every scenario
except the throughput list, each with a new random seed, for about 40% of the full
regression's CPU. Two such runs over every configuration each kept 97-99.7% of the
functional bins the full regression reaches on that configuration, and came within about
a point of its line, condition and branch coverage, some configurations above it: new seeds
draw new RP mappings, so they cover a little different code each time.
Use it for quick turnaround; the full regression, with every seed, stays the reference.
`run_list.py --fresh-seeds` prints the key that drew the seeds, and `--seed-key <key>`
draws the same seeds again; each run's seed is in the results either way.

Logs (one per build and per `run_list.py`), the exact commands (`commands.sh`) and
`summary.md` go to `out/regress/<RID>/`; the run directories and the results CSVs
(`results_<list>.rid.<RID>.csv`) are where `make run` and `run_list.py` always put
them, in `out/<build>/`.

`make regress` takes these variables; each is the script option of the same name in lower case
(`RUN_JOBS` is `-j`, `RERUN_FAILED` is `--rerun-failed`, `DRY_RUN=1` is `--dry-run`).

| Variable | Default | Meaning |
|---|---|---|
| `SIM` | `vcs` if on `PATH`, else `verilator` | Simulator |
| `RID` | `r<yymmdd>-<hhmm>` | Regression ID; repeat it to resume |
| `CONFIGS` | every configuration | Configurations, space separated |
| `BENCHES` | `t1 reg assert xprop l3_unit axi_selftest` | Benches to build and run (`xprop` on VCS only) |
| `ITEMS` | everything | Groups or scenarios, run on every bench whose testlist defines them (`ITEMS="smoke ci assertions"` is the quick check); a build that skips them all (pinned to another target) is left out; a name none of them defines, or a scenario no selected build runs, is an error; a group of which none runs a scenario is only noted |
| `COV` | 0 | 1: coverage builds and runs, then the `cov` step |
| `RTL_PATCH` | none | Absolute path of a candidate RTL fix ([below](#building-against-a-candidate-rtl-fix)) |
| `RUN_JOBS` | 8 (LSF), CPU count | Runs in flight per `run_list.py` |
| `STEPS` | `build,run,summary` (`,cov`) | The steps to do, in their fixed order |
| `LISTS` | every testlist | Testlists by name, comma separated: `all` is every list and `-name` drops one (`all,-perf`) |
| `RERUN_FAILED` | none | An earlier RID: run only its scenarios with a FAIL or XPASS run; runs of that RID that have no result are not rerun: resume it first; stops when a selected build of that RID has no results, and gives the `BENCHES` and `CONFIGS` that have them; also stops when a build no longer runs a scenario that failed on it |
| `COV_MEM` | `16GB` | LSF memory of each coverage job, always with a unit |
| `DRY_RUN` | 0 | 1: print the plan, build and run nothing |

Anything else on the `make regress` command line (`LSF=0`, `LSF_EXTRA_OPTS`, `AXI4PC=0`,
...) reaches the `make build` and `make run` calls the regression makes; with the script,
set them in the environment (`LSF_EXTRA_OPTS=... python3 scripts/regress.py ...`).

To **resume** an interrupted regression, repeat it with the same `RID`, leaving out the
steps already done: `make regress RID=full1 STEPS=run,summary`. A build that has
results for every run it plans is skipped, so only the unfinished lists run again (from their
start). Results are counted per scenario, not per seed: new seeds (`--fresh-seeds`) need a new RID.
`STEPS=summary` reprints the summary. To **rerun the failures**, give a new RID:
`make regress RID=full1b RERUN_FAILED=full1` rebuilds only the builds that had a FAIL or
XPASS and runs every seed of each failing scenario; a single run is repeated with the
`make run` line the summary prints for it. `python3 scripts/test_regress.py` tests the
script with a fake `make`.

### Through tt-oca-harness (not yet validated)

Running the bench through the harness runner is a follow-up to the layout
move, not part of it: the sim configs and testlists carry what the runner
needs, and the scripts below exist, but no harness-side regression has been
accepted against the standalone baseline yet (`OPEN_ITEMS.md`, "Harness
leg"). The standalone flow above is the one that is verified.

The bench sits at `hw/ip/aou/dv`, the path the harness's
`hw/<group>/<dut>/dv` convention expects, and its sim configs name every path
from the repository root, so a tt-oca-harness checkout that places this
directory at the same path (the RTL stays vendored under
`vendor/tenstorrent/aou/upstream/`) needs no `duts.toml` entry for `aou`,
`aou_reg`, `aou_l3_unit` or `aou_axi_selftest`; the runner finds them and reads
the same `aou_sim_cfg.toml` and testlists:

```sh
python3 tools/dv/run_dv.py --doctor --dut aou --framework uvm
python3 tools/dv/run_dv.py --dut aou --framework uvm --build-only              # default target 1x512-sp64
python3 tools/dv/run_dv.py --dut aou --framework uvm --items smoke
python3 tools/dv/run_dv.py --dut aou --framework uvm --items all --target 4x512-sp64 --executor lsf
```

The runner's regression mode draws random seeds; a seed-exact sweep for
comparison with a standalone regression goes through `scripts/sweep.py`, and
`scripts/judge_run.py` (with `--expect`, the number of runs the sweep prints) grades the harness run directories with the bench's
grader so `scripts/compare_results.py` can compare the two. The harness side
is a consumer: nothing of the bench moves there, and a later aou-rtl tag is
re-vendored without harness-side work beyond the pin.

## Documents

| Document | What it covers |
| --- | --- |
| [docs/AOU_TB_ARCH.adoc](docs/AOU_TB_ARCH.adoc) | Testbench hierarchy, model ownership, environment components, clock and reset, stimulus, checking and coverage strategies, the SV-UVM realization and its differences from the harness pattern, adding and naming a scenario, and the layer APIs (config_db names, inter-layer APIs, the transaction contract, scoreboard rule, test layer API) |
| [docs/AOU_VPLAN.adoc](docs/AOU_VPLAN.adoc) | The verification plan: summary and road-map, scope and references, how the bench verifies, the 13 feature areas with their plan items, known limitations, and the generated scenario summary, test procedures and regression groups |
| [docs/AOU_FCOV.adoc](docs/AOU_FCOV.adoc) | Functional coverage: summary and real holes, every group in plain terms with its report name, gaps against the spec, plan traceability, goals and closure policy |
| [docs/DECISIONS.md](docs/DECISIONS.md) | Decision records |
| [docs/WAVE_DEBUG.md](docs/WAVE_DEBUG.md), [docs/AXI_OUTSTANDING.md](docs/AXI_OUTSTANDING.md) | Debugging a failure from waves; the outstanding-transaction histogram |
| [docs/PERF_JSON.md](docs/PERF_JSON.md) | The performance record each `aou_perf_test` run writes |
| [docs/checker_inventory.md](docs/checker_inventory.md) | Generated: every rule, its checker and the evidence from the runs |
| [OPEN_ITEMS.md](OPEN_ITEMS.md) | What the tt-oca-dv layout migration left for later |
| [AGENTS.md](AGENTS.md), [CODING_GUIDELINES.md](CODING_GUIDELINES.md) | Working rules; SystemVerilog and Python style |

`make docs` regenerates the tables under `docs/gen/` that the plans include;
`make lint` fails when they are stale. `docs/index.adoc` builds the three plans
into one book with Asciidoctor.

## Layout

| Path | Contents |
| --- | --- |
| `tb/` | `tb_top.sv` (T1), `aou_reg_top.sv`, `aou_l3_unit_top.sv`, `aou_axi_selftest_top.sv`; the status, interrupt and reset interfaces; `aou_waves.sv` |
| `uvm/env/` | The environment: `axi/`, `fdi/` (the bench's layer on the UCIe FDI model in `vip/ucie_fdi`), `l3/`, `apb/`, `checker/` (`AOU_FDI_CHECKER`), `checkers/` (`rules.csv`, the rule ledger), `chk/` and `perf/` (checkers), `gen/` (the committed register model), `pkg/`; the T1 env and its checkers at the top level |
| `uvm/seq_lib/` | Every virtual sequence, by area |
| `uvm/tests/` | `aou_tests.sv` (included by `tb_top.sv` under `UVM`), the test classes by area; `reg/`, `l3_unit/`, `axi_selftest/` for the other tops |
| `vip/` | Verification IP the bench is built on that is not AoU-specific, laid out like tt-oca-harness's shared VIP: `ucie_fdi/`, the UCIe FDI model (its `README.md`; `dv/` its self-test) |
| `cov/` | `sv/`: the coverage service, the AXI4 coverage monitors and binds; `config/vcs/`: coverage scope, exclusion and FSM reset filter files |
| `testlists/` | TOML testlists (`all.toml` and the per-area lists, `registers.toml`, `l3_unit.toml`, `axi_selftest.toml`), `plan_ids.yaml` |
| `docs/` | The documents above; `gen/` is generated |
| `scripts/` | `regress.py` (`make regress`), `run_list.py`, `check_run.py`, `sim_cfg.py`, `testlist.py`, the lint and report scripts, the harness-leg scripts; `bugs/`: the bug-report template and the tools that validate staged drafts, file them as GitHub issues and rewrite the bench's citations |
| `aou_sim_cfg.toml`, `aou_reg_sim_cfg.toml`, `aou_l3_unit_sim_cfg.toml`, `aou_axi_selftest_sim_cfg.toml` | One sim config per top: sources, include directories, `[targets.<CONFIG>]` defines, run modes, testlist |
| `expected_fail.yaml` | Failures the grader accepts as XFAIL, each tied to its GitHub issue (`tenstorrent/tt-oca-harness-aou#<n>`; `BUGS/<NNN>` for a draft staged but not yet filed). It takes no new entries except for faults injected on purpose: a failure from a known DUT bug stays a FAIL (AGENTS.md). The existing entries for the open issue #127 stay until its fix merges |
| `site/` | Git-ignored site settings (`site.mk`, `env.sh`, `public_patterns.txt`) |

## Build configurations

`CONFIG` selects the build parameters of the T1 bench (`TB=t1`) and the register
bench (`TB=reg`): RP count, AXI data width per RP, `FDI_CONFIG`, `TX_NXT_PACKING_EN` and, in the T1 bench,
RX FIFO depths and outstanding limits. Build and
output directories are named after it (`build/vcs-t1-1x512-sp64`,
`out/vcs-t1-1x512-sp64`). `make configs` prints this table.

| CONFIG | RPs | RP widths (bits) | FDI_CONFIG | PHYs | For |
|---|---|---|---|---|---|
| `1x512-sp64` (default) | 1 | 512 | FDI_CFG_SP_64B | 1 | The default: one RP, the usual data path |
| `4x512-sp64` | 4 | 512 each | FDI_CFG_SP_64B | 1 | Multi-RP behaviour (plan items 12.x) at one width |
| `3x512-sp64` | 3 | 512 each | FDI_CFG_SP_64B | 1 | An RP count that is not a power of two |
| `4xmix4211-sp128` | 4 | 1024, 512, 256, 256 | FDI_CFG_SP_128B | 1 | Mixed widths, every local width (plan items 14.x), 128-byte FDI |
| `4xmix2144-sp64` | 4 | 512, 256, 1024, 1024 | FDI_CFG_SP_64B | 1 | Mixed widths with RP2 and RP3 at 1024 bits; with `4xmix4211-sp128`, every RP at every local width |
| `2xmix41-sp128` | 2 | 1024, 256 | FDI_CFG_SP_128B | 1 | A 1024-bit and a 256-bit RP sharing one 128-byte FDI (a common product case), with `TX_NXT_PACKING_EN` 1: the registered output stage of the two-step TX packer. No build has the default packer output with two RPs on one 128-byte PHY: `4xmix4211-sp128` has it with four RPs, `1x1024-sp128` with one, and `2xmix-tp64_128` with two RPs on two PHYs |
| `1x256-sp32` | 1 | 256 | FDI_CFG_SP_32B | 1 | Narrowest RP and FDI (the RTL's default FDI_CONFIG) |
| `2xmix-tp64_128` | 2 | 512, 1024 | FDI_CFG_TP_64B_128B | 2 | Two-PHY FDI, two RPs, mixed widths |
| `2x512-tp32_64` | 2 | 512 each | FDI_CFG_TP_32B_64B | 2 | Two-PHY FDI with a 32-byte PHY0, two RPs at one width |
| `1x512-sp64-nxt` | 1 | 512 | FDI_CFG_SP_64B | 1 | `TX_NXT_PACKING_EN` 1: the registered TX packer output stage |
| `2xmix-sp64-rxf` | 2 | 1024, 256 | FDI_CFG_SP_64B | 1 | Non-default RX FIFO depth per RP and class, RX FIFO register slices off (plan 3.25); outstanding limits 21 per S port and 48 per M port and direction instead of 32. No build has the changed depths with the default limits: `4xmix-sp256` has the default limits with the default depths |
| `1x1024-sp128` | 1 | 1024 | FDI_CFG_SP_128B | 1 | One 1024-bit RP on a 128-byte FDI: the zero-load latency reference (MAS 8.1 Table 8, `aou_perf_test +perf_mode=rxlat`) |
| `1x1024-sp256` | 1 | 1024 | FDI_CFG_SP_256B | 1 | 256-byte FDI: one flit per cycle, one-step TX packer, 48 granules decoded per cycle, whole-flit cancel |
| `1x1024-sp256-nxt` | 1 | 1024 | FDI_CFG_SP_256B | 1 | `1x1024-sp256` with `TX_NXT_PACKING_EN` 1: the registered output stage of the one-step TX packer, which also sends a MsgCredit field with every flit |
| `2x1024-sp256` | 2 | 1024, 1024 | FDI_CFG_SP_256B | 1 | Two 1024-bit RPs on a 256-byte FDI: two full-width beats per cycle are more than one flit carries |
| `4xmix-sp256` | 4 | 1024, 512, 256, 512 | FDI_CFG_SP_256B | 1 | Mixed widths, every local width, 256-byte FDI |
| `4xmix-sp256-rxf` | 4 | 1024, 512, 256, 512 | FDI_CFG_SP_256B | 1 | `4xmix-sp256` with non-default RX FIFO depths (`AOU_RX_FIFO_ALT`) and an outstanding limit of its own for every RP and direction (`AOU_MO_CNT_ALT`, plan 8.17) |

Reading a name:

- `NxW`: N remote ports (RPs), each with a W-bit RP AXI data width.
- `mix`: mixed RP widths, as listed in the table. `mix<digits>` gives one digit
  per RP, RP0 first: that RP's AXI data width in 256-bit units (1 = 256,
  2 = 512, 4 = 1024), so `4xmix4211` is RP0 1024, RP1 512, RP2 and RP3 256.
- `sp<B>`: a single PHY with a B-byte FDI data path (`FDI_CFG_SP_<B>B`).
- `tp<B1>_<B2>`: two PHYs with B1- and B2-byte FDI data paths
  (`FDI_CFG_TP_<B1>B_<B2>B`, built with `TWO_PHY`).
- `-nxt`: `TX_NXT_PACKING_EN` 1 (`AOU_TX_NXT_PACKING=1`): the TX flit packer
  computes each chunk from its look-ahead state and registers it before the FDI
  output; the default (0) drives the chunk combinationally from the flit buffer.
  `2xmix41-sp128` has it on as well.
- `-rxf`: non-default RX FIFO depths (`AOU_T1_RX_DEPTH` in `uvm/env/aou_t1_env_pkg.sv`,
  W and R in granules), passed to `AOU_TOP` under the `AOU_RX_FIFO_ALT` define.
  `2xmix-sp64-rxf` also sets `RPn_S_*_MO_CNT` to 21 (`AOU_S_MO_CNT`) and
  `RPn_M_*_MO_CNT` to 48 (`AOU_M_MO_CNT`): unequal, and no powers of two.
  `4xmix-sp256-rxf` gives each of the 16 parameters its own value, 18 to 30 at the S
  ports and 20 to 49 at the M ports (`AOU_MO_CNT_ALT`; `AOU_T1_S_MO_CNT` and
  `AOU_T1_M_MO_CNT` in the same package), so a mix-up of RPs or directions shows.
- `sp256`: `FDI_CFG_SP_256B`, a 2048-bit FDI carrying one flit per cycle. The
  `AOU_FDI_CHECKER` supports 32/64/128-byte beats only, so these builds have no
  checker (`aou_t1_env_cfg.fdi_chk_en` is off).

The set is pairwise rather than a cross product (DECISIONS.md D9). Testlist
scenarios without `target` run on every configuration; scenarios that need
several RPs or a particular width name theirs.

## Setup and run

`make setup` fetches Accellera UVM-core 2020.3.1 at commit
`78c06547a2a0a29b3dc9dcafae62b75b2ff61544` and the OCAH library at the pin in
`scripts/get_ocah_lib.sh` into the ignored `.deps/` directory. Every simulator
compiles that same UVM source rather than its bundled UVM.

On macOS, the system `make` (3.81) is too old: the flow needs GNU Make 4, Verilator
(the version in `.github/tool-versions.env`), and lz4 for FST waves, found through
`pkg-config`. Homebrew is a quick way to get them
(`brew install make verilator lz4 pkgconf`); its GNU Make is `gmake`, so run
`gmake` wherever this file says `make`. Any other installation works too. On
Darwin the Makefile adds the SDK's `malloc/` directory for uvm-core's
`<malloc.h>`; without `pkg-config`, or to use other paths, set `VL_HOST_CFLAGS`
and `VL_HOST_LDFLAGS`.

### Validating on macOS

CI runs on Linux only, and no full pass of these steps on a Mac is on record. The commands
themselves were checked on Linux, with `make` for `gmake` and `nproc` for
`sysctl -n hw.ncpu`, except the installation and the `ci` group. Work through them in order, in
one shell, and stop at the first step that fails: the later ones need it.

**1. Install the tools.** The Xcode command line tools bring the compiler, Homebrew the rest;
Verible's macOS build, for Apple silicon only, comes from its release page. The pins are in `.github/tool-versions.env`.
Homebrew may install another Verilator than the pin: 5.052 or later will do, but report it. In zsh, first run `setopt interactive_comments`, or the comments below break the
commands. `xcode-select --install` reports an error if the tools are installed; otherwise wait for
its installer to finish.

```sh
xcode-select --install
brew install python@3.12 make verilator lz4 pkgconf
git clone https://github.com/tenstorrent/tt-oca-harness-aou.git   # then check out the branch to validate
cd tt-oca-harness-aou
source .github/tool-versions.env
python3.12 -m venv "$HOME/aou-venv" && source "$HOME/aou-venv/bin/activate"
pip install -r requirements.txt "ruff==$RUFF_VERSION"
mkdir -p "$HOME/verible"
curl -fsSL "https://github.com/chipsalliance/verible/releases/download/$VERIBLE_VERSION/verible-$VERIBLE_VERSION-macOS.tar.gz" | tar xz -C "$HOME/verible"
export PATH="$PATH:$(dirname "$(find "$HOME/verible" -name verible-verilog-lint | head -1)")"
```

**2. Record the versions.** Every command must answer. Python must be 3.12 or later, `gmake` 4 or
later; Ruff and Verible must match the pins.

```sh
cat .github/tool-versions.env
sw_vers; uname -m; xcode-select -p; clang++ --version
python3 --version; gmake --version; verilator --version; ruff --version
verible-verilog-lint --version; pkg-config --modversion liblz4
```

**3. Run the steps,** cheapest first. A step passes when its command exits with status 0
(`echo $?`) and shows what its comment says.

```sh
jobs=$(sysctl -n hw.ncpu)
cd hw/ip/aou/dv
gmake setup            # fills .deps/ (needs the network); a note that Axi4PC is absent is fine
gmake script-tests     # no line starts with "FAILED: "
gmake check-config     # exit status only
gmake lint             # repeats the two above, then Ruff, Verible and Verilator report nothing

# The UCIe FDI model on its own, as .github/workflows/ucie-fdi-model.yml runs it
export UVM_HOME="$PWD/.deps/uvm-core" PATH="$PATH:$PWD/.deps/z3/bin"
gmake -C vip/ucie_fdi/dv lint
gmake -C vip/ucie_fdi/dv build SIM=verilator JOBS="$jobs"
gmake -C vip/ucie_fdi/dv regress SIM=verilator RUNS=ci JOBS="$jobs"   # "regress: all <n> runs passed"

# The T1 bench and its four smoke scenarios
gmake build SIM=verilator TB=t1 CONFIG=1x512-sp64 JOBS="$jobs" LSF=0
python3 scripts/run_list.py --sim verilator --tb t1 --target 1x512-sp64 --items smoke -j "$jobs" --rid mac   # every line of the summary says PASS
```

**4. Optional, much longer:** the `ci` group and the register bench, as
`.github/workflows/uvm-smoke.yml` runs them on this build. Each scenario ends in PASS or XFAIL.

```sh
python3 scripts/run_list.py --sim verilator --tb t1 --target 1x512-sp64 --items ci --reseed 1 -j "$jobs" --rid macci
gmake build SIM=verilator TB=reg JOBS="$jobs" LSF=0
python3 scripts/run_list.py --sim verilator --tb reg --items registers --reseed 1 -j "$jobs" --rid macci
```

**5. Report** the commit, the macOS version and chip, the versions from step 2 and the result of
every step. For a failure add the command, its first error message and the log: the terminal output
for a `gmake build` of the bench, `vip/ucie_fdi/dv/build/verilator/build.log` for the FDI model's,
`sim.log` and `verdict.txt` in the run directory (`out/<build>/<run>/`), or
`build/script_tests/<test>.log`. To tell a known failure from a macOS one, look at
`expected_fail.yaml` (its failures are reported as XFAIL), at the UVM smoke workflow's run of the
same commit on Linux, and at the repository's open issues. A scenario that fails on both systems
is not a macOS fault.

`SIM=verilator`, `SIM=vcs`, `SIM=xcelium` or `SIM=questa` selects the simulator.
The default is VCS when `vcs` is on PATH, otherwise Verilator. Verilator and VCS
are the supported flows; Xcelium has a basic build and run without coverage, and
Questa builds but its run and coverage are untested.

Each bench's sim config lists its sources, include directories and the
`[targets.<CONFIG>]` defines; `scripts/sim_cfg.py` reads it for the Makefile
(`make build` puts `RTL/filelist.f` and uvm-core in front) and `sim_cfg.py check`
validates it against the harness key set (part of `make lint`).

`make build` and `make run` split the two steps, so further tests and seeds reuse
one build. A run passes when its log reaches the UVM report summary with no
`UVM_ERROR` or `UVM_FATAL` and the simulator exits with status 0. The job writes
that status (of the simulator command, or of writing its log) to `exit_status` in
the run directory and `make run` passes it to `scripts/check_run.py --rc`, so a
crash after a clean summary (while writing coverage at exit, say) or a job that
recorded no status is a FAIL, unless the simulator never started at all (`NOSTART`,
see "Regressions"). The build records its exit status the same way, in `exit_status`
in the build directory, and `make build` fails unless it is 0. So a failed build is
reported as a failed build even where the scheduler returns 0 for a failed job.

Run-time plusargs go in `PLUSARGS` (for example
`make run TEST=aou_fdi_t1_linkdown_spec_test PLUSARGS=+ucie_sw_restart_delay=0`).
After LinkError, LinkReset or Disabled -> Reset the link is restarted by
software on the UCIe controller, never by the DUT (integration guide §6.6.2):
the L2 Adapter model stays in Reset for `sw_restart_delay` cycles
(`+ucie_sw_restart_delay=N`, 0 trains at once; random in [50:1500] by default) and
then trains again by itself, and the bringup model checks that the DUT requests
nothing meanwhile (FDI-M01/M02). An AoU deactivation leaves the link Active
(FDI-M06).

After a LinkError the DUT holds the link down until software has written
`AOU_CON0.AOU_SW_RESET` (integration guide §6.6.3). In the FDI T1 tests that
write comes from the test itself, a random number of cycles after
`O_FDI_FSM_STATE` reports LinkError; `+sw_reset_delay_max=N` bounds the delay
(default 300). The lifecycle tests reset through `recover()` as before.

The test also writes the reset before the Adapter reports LinkError to stress
recovery. The register description requires the FDI link to be down. UCIe r3.0
Table 10-3 (`lp_linkerror`) has the Adapter pass the request on and report
LinkError afterwards, with no time given, and it keeps delivering flits
meanwhile. `aou_linkerror_reset_test` covers it under traffic:
the Adapter model stays Active for `+le_react=N` clocks after `lp_linkerror`
(drawn per loop otherwise; the model's `le_react_min`/`le_react_max`, which
`+ucie_le_react_min=N +ucie_le_react_max=N` set in any test), and the reset takes
effect where `+reset_at` puts it: `inside` a 128 B half of a flit the Adapter is
delivering (the RX stream is stopped there with a bubble until the core is in
reset; on a 128 B FDI this is `half`), between the two halves (`half`; on a
256 B FDI, `start`), at the `start` of a flit, `late` (after the Adapter's
report: in LinkError or in Reset), at `any` drawn time, or `rand` (default: one
of them per loop). `+cause=inject|linkreset|adapter|rand` picks who takes the
link down: software's `I_SW_LINKERROR_INJECT`, the DUT's own
`O_AOU_REQ_LINKRESET` (the remote die sends an ActivateReq in ENABLED), or the
Adapter itself inside a flit, where the reset always follows its report.
`+stall_held=1` (with `inject` or `linkreset`, and `inside`, `half` or `start`)
holds an FDI stall handshake across the reset: `pl_stallreq` and `lp_stallack`
are both high when the core reset takes effect, and the stall ends some clocks
later. `lp_stallack` may fall only once `pl_stallreq` is low (FDI-R09, UCIe r3.0
§10.3.2). Without it the model's random stand-alone stalls are off around the reset.
`+le_drain=before|during|after|rand` (with `+cause=adapter`) has the Adapter enter
LinkError between two beats of a DUT TX flit, with `pl_stallreq` high and not yet
acknowledged, and drain that flit there with `pl_trdy` (UCIe r3.0 §10.3.3.7); the
reset takes effect before the first drained beat, part-way (`before` on a 128 B FDI,
which has one beat left), or after the last with `lp_stallack` still high. `rand`
takes the three in turn, so `+loops=3` requests all three. On a 256 B FDI a flit is one
beat, so the reset only meets an acknowledged stall in LinkError. T1-C48 counts TX
transfers in LinkError. It rejects more transfers than the interrupted flit had left
and an acknowledge before those beats finish. Core reset cancels the remaining beats.
The bench progress limit counts eligible clocks without progress within one request,
not total request duration (`+tx_drain_limit=N`, default 100, 0 off). The count does not check beat contents.
`+stall_held` and `+le_drain` start a stand-alone stall in Active. This
is stress beyond UCIe Flit mode; the legal form, a stall the Adapter starts in LinkError
itself, runs in any test that enters LinkError (`+ucie_le_stall_pct`). The drain in LinkError is a separate UCIe
behavior: the Adapter keeps `pl_stallreq` until the DUT acknowledges (UCIe r3.0 §10.3.2
rule 3), drops it 0 to 40 clocks later, and leaves LinkError only once the handshake has
ended. With `+stall_held=1` the reset follows an acknowledged stall and cuts no TX
flit. Otherwise a software reset while the Adapter is Active can still cut a TX flit.
`+loops=N` repeats the other modes. Each loop ends with the link restarted, the DUT
reprogrammed and activated, and checked traffic both ways, which fails if the
DUT's RX path does not start the new link at the start of a flit (integration
guide, FDI RX flush). `env.cg_sw_reset_link` shows where each reset landed.

`+pclk_ps=<period in ps>` sets the APB clock of the T1 and register benches
(default 10000, 100 MHz; the core clock stays 1 GHz). The APB bridge is
asynchronous (integration guide 8.5.3), so the testlists try slow (40000),
fast (600) and near-equal (1013) PCLK:CLK ratios (plan 11.17).

`+v0p9draft` holds the DUT to expectations of the AoU v0.9 draft, as the draft words them
(a placeholder until v0.9 is accepted). The DUT speaks AoU v0.8 except for the ERROR
activation state, and places Activation messages by v0.7.1's rule. Today the switch covers what may share an Activation message's flit (4.4) on the DUT's flits,
AOU-R6: one CrdtGrant after an ActivateReq/Ack, or responses after a DeactivateReq;
nothing follows a DeactivateAck. Without it the DUT is held to v0.7.1's rule (at most one
Activation message per flit, at G0). The v0.8 limit of 2 other Misc messages per
half-flit (AOU-R7; one that crosses G23/G24 counts in both halves, and one that continues
from G47 into the next flit's G0 counts in that flit's first half too: the bench's strict
reading, as v0.8 does not say where it counts) is checked on the DUT's flits either way.
The remote die's own flits follow the draft either way; the share of its Activation
flits that carry the permitted company is `act_share_pct` (default 50).
Further DUT checks from the v0.9 draft belong behind the same switch.

Stimulus profiles (run time, any T1 test; `uvm/env/aou_t1_profile.svh`, docs/AOU_TB_ARCH.adoc
"Stimulus profiles"): every random choice a test makes per seed belongs to a knob group (FDI
timing, AXI port timing, the remote die's configuration, the remote die's responses, stress
phases, DUT features), and a profile gives every group its weights. `+profile=perf|default|stress` picks it
over the test's own choice: `perf` is ideal stimulus (the throughput test's, which refuses any
other `+profile`: its targets hold only under ideal stimulus), `default` mostly
the expected configuration with a small share of odd cases on every group (the odds of the
knobs below), `stress` makes the odd cases common and alternates phases of full rate, the seed's
own draw and heavy backpressure through the test. `+phases=0|1` turns the phases off or on.

The profile stays the main steer; two plusargs refine it:
- `+<group>_wts=perf|default|stress` takes one group's weights from another profile, the rest
  following `+profile`. Groups: `fdi` (FDI timing), `axi` (AXI port timing), `remote` (the
  remote die's RP count and widths, and the share of seeds with an asymmetric RP mapping),
  `resp` (the remote die's responses), `phase` (stress phases; `stress` turns them on, the others
  off), `feat` (DUT features and random traffic shape). Example:
  `+profile=default +fdi_wts=stress` keeps default traffic on a stressed FDI.
  `+remote_wts` also takes explicit weights (below).
- `+feat=<name>:on|off[,...]` forces single DUT features on or off in the feature draw, e.g.
  `+feat=agg:on` or `+feat=early:off,lp:off`. `off`: never drawn, so the feature stays at its
  reset value and nothing is written for it. `on`: on every seed (every RP for per-RP
  features) the feature differs from its reset value where the configuration allows it, with
  its value still drawn where it has one. Names:
  - `split`: on, every RP draws a split other than the reset 16 beats from the profile's split
    weights; off, 16 beats.
  - `agg` (aggregator), `early` (early write response), `always` (`EARLY_ALWAYS_EN`; on also
    turns early response on).
  - `qos`: on, port QoS or AXI QoS arbitration (never round-robin) with a non-zero starvation
    threshold (0 would promote every request, i.e. round-robin); priorities, AXI QoS boundaries
    and timer resolution drawn.
  - `dest`: on, a `DEST_RP` permutation other than the identity (the reset value).
  - `lp`: `TX_LP_MODE` resets to 1 with threshold 0, i.e. low-power mode with no heartbeat
    flits. On, mode 1 with a non-zero threshold (the heartbeat, threshold drawn); off, left at
    reset (still low-power mode, no heartbeat). It also takes a setting, on every seed:
    `lp:mode0` (low-power mode off, `TX_LP_MODE` 0: the DUT sends flits continuously),
    `lp:short` (a heartbeat threshold of 1 to 4 cycles) or `lp:long` (8 or 255). Without
    `+feat`, about one in eight of the seeds that draw low-power mode turn it off (mode 0).
  - `tmo`: on, the time-out values drawn, never all three at their reset values.
  - `excl` (exclusives in random traffic: 3, 10 or 25% of the requests, drawn), `long`
    (random bursts up to 256 beats), `narrow` (requests narrower than 32 bytes). On a share of
    the seeds with long bursts (40% in `default`), a tenth of the random requests are also
    narrow bursts of 16 to 256 beats: at 32 bytes or more a burst stays within a 4 KB page only
    up to 128 beats, so only these reach the splitter's many-sub-burst cases at splits of 8 to
    64 beats. `narrow:off` turns them off too.
  - `idchk`: the DUT's check of the remote die's response IDs (`AXI_SLV_ID_MISMATCH_EN` on every
    RP, written while the DUT is DISABLED, MAS 7.2.2). Without `+feat`, on one seed in five in
    `default` (two in five in `stress`, never in `perf`), so random traffic runs with the check on
    as well as off; a conforming remote die never trips it.

  The draw's safety rules still apply: the remote die's bursts are capped on RPs that split below
  16 beats (Axi4PC below), and `DEST_RP` stays at reset on a 1-RP DUT or when the remote die has
  fewer RPs than the DUT. `+feat_draw=0` turns the whole draw off, `+feat` included.

Same seed, one thing changed: an override changes only what it names. Every knob group, and
inside the feature group every feature, draws from a random stream of its own, seeded from the
run's seed, the scenario's name (`+aou_scenario=<testlist entry>`, which `run_list.py` passes; the
test's class without it), the build configuration (`+aou_config`, which `make run` passes) and
the stream's name (`uvm/env/aou_t1_draw.svh`), and none of them touches the simulator's own random
state that the traffic draws from. So each scenario and build draws its own configuration for a
given seed, and "same seed, one thing changed" holds within one of each. To repeat a regression's
run with `make run`, add its `+aou_scenario` to `PLUSARGS` (the regression summary's rerun line and
the run's `run.sh` have it). So a failing seed rerun with
`+feat=early:off` or `+fdi_wts=stress` keeps its remote die and every other group's and feature's
values, and the draw leaves the traffic's random choices alone;
only the named group or feature differs (and whatever depends on it by rule: the aggregator caps
the write split, a forced `always:on` turns early response on). The streams are `fdi`, `fdi.rx_first`, `axi`,
`resp`, `remote`, `remote.profile`, `remote.grants`, `rp_map`, `phase`, `sw_restart`, `aw_ahead`,
`addr_far`, `id_far`, `fill_over.<rp>.<dir>`, `remote_err`, `rp_map_bad`,
`fdi.rx_early`, `fdi.pid`, `fdi.le_stall`, `fdi.idle`, `resp.layout`, `resp.credit`, `resp.wreq`,
`data_order`, `active_phy`, `mrp_slow`, `redraw.<n>` and `feat.<name>` for each `+feat` name.
A new choice is drawn after a stream's existing values or from a stream of its own, so adding it leaves every earlier choice of the same seed as it was.

An unknown group, feature or profile name is fatal. Precedence, lowest first: `+profile`,
`+<group>_wts`, `+feat`, the test's own settings (its `configure()`, its pinned features), then
the test's specific plusargs (every plusarg below, and a feature test's own such as `+agg_en`,
`+early_en`, `+lp_mode`). The run log's `stimulus:` line shows what each group drew and ends
with `groups from:` when a group override is in effect; the `features:` line gives the feature
settings in effect (the test's own value, else the draw's, else the reset value; splits in beats)
and ends with the `+feat` in effect; `env.cg_stim_draw` / `env.cg_stim_phase` cover the draw (with a group
override, `cg_stim_draw` leaves the profile and its crosses unsampled).

Traffic and remote-die knobs (run time, any T1 test):
- `+redraw_pct=N`: on N% of the reactivations that follow a completed deactivation with
  nothing outstanding, the RP mapping, `DEST_RP`, splitter, aggregator and QoS arbitration
  are drawn again and written before the activation (0: off). Without it the
  activate/deactivate and link event tests use the profile's share and the others none.
- Address and ID breadth, drawn per seed (`aou_t1_env_cfg::draw_breadth()`; the run log's
  `traffic windows moved by` line shows the draw). On half the seeds the random traffic's
  address windows move by one random offset of 2^39 or more, clear of the bench's fixed traffic
  and error windows (the address-corner test uses fixed addresses above 2^39, but runs no random
  traffic), so the upper address bits reach the DUT in both directions; the profiles whose address
  is the point (`low`, `unaligned`, `b_zero`) stay put (`aou_t1_traffic_cfg::far_ok`). On half
  the seeds every local and remote manager maps the IDs its random traffic draws through a
  permutation of the 10-bit ID space (`aou_axi_cfg::id_map`), so the IDs spread over 0-1023
  while as many transactions share each ID as before. `+addr_far_pct=N` and `+id_far_pct=N` set
  the shares (100: every seed, 0: none).
- `+fill_over_pct=N` (default 50): the share of filling S-port directions (`fill_hold`) whose
  local manager may keep 1 to 8 requests more than `S_RD_MO_CNT`/`S_WR_MO_CNT` in flight. Each
  RP's reads and writes draw their own (`fill_over.<rp>.<dir>`), so one seed may mix ports with
  and without the extra requests. AXI sets no limit; where the DUT enforces one (the subordinate
  ID check, early write response) it holds the extra requests back, elsewhere it takes them
  (integration guide "Outstanding Transaction Limits"). Only the plusarg sets it: the knob draw
  uses it before a test's `configure()` runs.
- `+remote_err_pct=N` (default 0, off): N% of the 4 KB pages of every RP's random-traffic
  window, at least one per RP, become error pages of the remote die's memory, each answering
  SLVERR or DECERR (drawn per page from a stream of its own, `remote_err`, so the rest of the
  seed's draw is unchanged; `aou_t1_env_cfg::add_remote_err_pages()`). The local managers' random
  reads and writes that land there get the error back, which the scoreboard expects. With early
  write response on, a bufferable write there gets OKAY on B and the DUT reports the remote error
  by `INT_EARLY_RESP_ERR` and the `WRITE_EARLY_RESPONSE_RPn` capture (MAS 3.7.3), which
  `aou_early_bresp_chk` predicts and checks (FEAT-R07). The profiles with windows of their own
  (`low`, `unaligned`, `b_zero`) get no error pages. The log's `remote error pages:` line gives
  the count. Example: `aou_dp_random_test +dp_dir=both +feat=early:on +remote_err_pct=10`.
  At the end of any test with such an error pending (predicted and not cleared since),
  `aou_base_test` reads every RP's `WRITE_EARLY_RESPONSE_RPn` once, so the checker judges the
  captured ID and type there too. It first waits until every pending error is older than
  `+early_err_slack` (at most four times the slack, since the count pauses while the link is
  down or a B is refused, and new errors may arrive during the wait), so an error predicted
  just before the end is judged as well.
- `+early_err_slack=N` (default 1000): how many core cycles after the remote die answered a write
  answered early with an error the DUT may still be on its way to reporting it
  (`aou_early_bresp_chk`, FEAT-R07). A prediction younger than that at a write of 1 to
  `WRITE_RESP_ERR` is kept (the error may set the bit after the clear), and only one older than
  that is reported as missing, at a read of 0, a clear or the end of the test. Cycles in which
  any S port refuses a B (BVALID without BREADY), or the FDI is not Active (Retrain, L1,
  LinkError, a link loss), are not counted: the DUT takes the remote die's B only once the B it
  offers has been accepted, and only over an Active link. Delays inside the remote die (its
  credited messages held back, a long backlog ahead of the WriteResp) are counted, so a sequence
  that reads or clears `WRITE_EARLY_RESPONSE_RPn` while the remote die holds its responses
  drains first or raises the slack.
- `+early_switch_settle=N` (default 32): after software changes `EARLY_BRESP_EN` with writes in
  flight, how many core cycles, counted as for `+early_err_slack`, `aou_early_bresp_chk` waits once
  every write the RP accepted has had its B and the remote die has sent its WriteResp, with no AW
  meanwhile, before it takes the change as applied. The DUT applies it only with no write
  awaiting its remote completion (MAS 3.7.8) and receives that WriteResp some cycles after the
  remote die sent it; no document bounds that delay, so this is the bench's bound. A write
  accepted while an earlier one still waits for the remote die's WriteResp gets the old setting;
  one accepted after that and before the settle time ends may get either and is not judged for
  B timing where the two differ, except that an error B must still come after the remote
  completion.
- `+early_held_margin=N` (default 64): S-port cycles the remote completion of a bufferable write
  held behind an older same-ID non-bufferable write must come after the older write's B, the
  younger write's WLAST and the B handshake just before the held write's own, for FEAT-R34 to
  judge that its early B rose before that completion (`aou_early_bresp_chk`).
- `+early_slow_pct=N` (`aou_early_bresp_test`): the share of writes the remote die answers 300 to
  600 cycles late, so held early Bs get judged; default 30 with one ID for every write
  (`+dp_ids=same`), else 0; 0 with `+early_full`.
- `+axi_idle=random|quiet` and `+apb_idle=random|quiet`: whether the bench's AXI
  agents and its APB driver put random values on a channel's payload while VALID
  (PSEL) is low, or leave it unchanged. Without them each AXI port and the APB
  driver draw one of the two per seed.
- `+small_size_pct=N`: N% of requests are small, register-like accesses
  (AxSIZE below 5), both from the S ports and from the remote die. The default
  is 0: ordinary random requests are 32 bytes up to the bus (AxSIZE 5 or more),
  so small ones come only from this knob, a test's own size list or the
  directed tests (`aou_dp_size_test`, `aou_small_size_test`, `aou_dw_test`). `+small_size_wt=w0,w1,w2,w3,w4` weights AxSIZE 0..4 (default
  2,4,45,45,4), and `+small_burst_pct=N` (default 10) makes N% of them 2-4 beats
  instead of one. They live in `aou_axi_rand_seq`, which `aou_dp_seq` extends.
- The remote die's RP count and per-RP widths are drawn per test and seed
  (`aou_t1_env_cfg::draw_remote()`) from a set of weights, mostly a matched
  remote die: as many RPs as the DUT, each as wide as the DUT port that sends
  to it. `+remote_wts=default|perf|stress` picks a named weight set, and
  `+remote_wts=<matched>,<width>,<fewer>,<more>,<mixed>[,<merge>]` gives the
  weights of a matched die, other widths, fewer RPs, more RPs, both other count
  and widths, and whether the asymmetric RP mapping may merge ports (default
  `80,8,5,3,4,1`; `perf` is `100,0,0,0,0,0`, `stress` `40,20,15,10,15,1`). The
  profile picks the set; a named set also takes that profile's RP-mapping share
  (`+rp_map_pct` and the test's own setting still win), and either form wins
  over the test's own weights. The run log's `remote die:` line shows the draw.
- `+remote_bytes=N` or `N0,N1,..`: the remote die's AXI data bytes (fixes the
  widths instead of drawing them).
- `+remote_rp_count=N`: the remote die's RP count, 1 to 4 (fixes it instead of
  drawing it).
- `+remote_kind=matched|width|fewer|more|mixed`: the kind of remote die on every seed; its RP
  count and widths are still drawn within the kind. Unlike `+remote_wts` it overrides nothing
  else, so `env.cg_stim_draw` still counts the run under its profile (a stress-profile entry
  that needs a remote die with more RPs than the DUT uses `+profile=stress +remote_kind=more`
  rather than a seed that happens to draw one). A kind the build cannot have is fatal.
- `+rp_map=<hex>` sets `ASYMMETRIC_RP_PROC_CON` instead of drawing it, and `+rp_map_pct=N` is
  the share of seeds that enable a drawn mapping. `+rp_map_bad=<cycles>` (2- and 3-RP builds):
  before the seed's mapping, an invalid one (a lane select of RP_COUNT or above) for that many
  core cycles while the DUT is DISABLED, then corrected; `aou_t1_rp_map_chk` checks that no S
  port accepts a request or drives read data meanwhile (FEAT-R32, MAS 3.10.3). It is fatal on
  other builds, and an error when the test never has the DUT DISABLED with no S-port
  transaction outstanding.
- `+remote_wreq=awsize|upsize|dut_like`: how the remote die sizes its
  WriteReqs and WriteData: AWSIZE and the smallest WriteData that holds a beat, a
  narrow write raised to its bus width, or AWSIZE with WriteData at its bus width, as
  the DUT sends it. All three are legal: a WriteData's DLENGTH gives its own length (AoU
  v0.8 5.4), and AXI4 lets a modifiable write be widened. The `resp` group draws one per seed.
- `+l3_layout=dut|sparse|single|split|random`: how the remote die lays messages into
  flits: as the DUT does; with empty granules between messages in random order; one
  message per flit; every message cut at one drawn granule; or all of it drawn. The `resp`
  group draws it (`dut` on 90% of the seeds in `default`, half in `stress`, all in `perf`).
- `+l3_credit=dut|hdr|grant|mixed|slow`: how the remote die returns credit: as the DUT
  does; only in the flit header's MsgCredit; only in CrdtGrant messages; either, picked per
  flit; or as the DUT does but late. Drawn like the layout; WriteData credit is never late.
- `+remote_max_burst=2^n`: the remote splitter's longest burst (default 256).
  `+remote_max_burst_rand=1` re-picks it whenever the remote is idle.
- The AXI agents of both dies give every request, B and W or R beat a random USER of its own
  on every seed (AoU v0.8 5.2 carries it as FLEX). No USER (0), all ones and a walking one are
  rounds of `aou_attr_test +attr_user=1`.
- `+remote_profile_pct=N`: on N% of the seeds the remote die announces a profile other than
  the Basic Profile for each of its RPs in every ActivateReq (AoU v0.8 Ch. 11; the DUT
  stores it in `PROFILE_RMT_RPn` and nothing acts on it), each RP's ProfileID, Rev and Opt
  of a field shape drawn from its own stream. The `remote` group's `profile_pct` sets the
  share: 5% in `default`, 15% in `stress`, none in `perf`; the `stimulus:` line shows
  `profiles=1` when drawn.
- `+wresp_batch=N` (16-48), `+wresp_batch_wait=C`: the remote die returns its
  WriteResps in batches, holding them until N are queued or C cycles have passed,
  so they leave up to 48 in one flit. About an eighth of the seeds do this in the
  default profile (`aou_t1_env_cfg::randomize_knobs`); `+wresp_batch=0` turns it
  off. The perf profile, the watchdog and back-to-back packing tests keep it off.
- `+l3_data_alt=0|1`: the remote die sends WriteData and ReadData in turn while
  both wait with credit (1), or oldest first (0; a write's data is queued whole,
  so the link then carries long runs of one kind). Both are legal: AoU v0.8 3
  leaves the choice of the next message to the sender. Without the plusarg the
  order is drawn per run from the stimulus profile's response weights
  (`aou_t1_resp_wts_t::data_alt_pct`, in `aou_t1_env_cfg::randomize_knobs`):
  half the runs take each order in the default and stress profiles, and the
  perf profile always takes them in turn. The draw has a stream of its own, so
  it leaves the seed's other choices as they are, and the log says which order
  a run has ("remote die sends WriteData and ReadData in turn" or "oldest
  first"). The performance test's one-message-per-flit latency mode
  (`+perf_l3_one_msg=1`) sets 0.

FDI corner knobs (run time, `testlists/fdi.toml`; without them a seed takes HOLES
mostly, sometimes RANDOM or BURSTY, and few seeds (5% in `default`, 20% in `stress`)
stand-alone stalls, which go beyond UCIe Flit mode ([DECISIONS.md](docs/DECISIONS.md) D21), see
`aou_t1_env_cfg::fdi_knobs`): `+fdi_trdy=always|random|holes|bursty`,
`+fdi_stall_pct=N` stand-alone stalls, `+fdi_stall_mid_pct=N` the share raised
inside a DUT TX flit, `+fdi_stall_trdy_free=1` lets `pl_trdy` drop between
`pl_stallreq` and `lp_stallack` (UCIe r3.0 §10.3.2 rule 7), `+fdi_stall_hold_min=N` and
`+fdi_stall_hold_max=N` the cycles `pl_stallreq` stays high after `lp_stallack` (default
1..8; 0 drops it as soon as the ack is seen), `+l1_cancel_pct=N` and
`+l1_cancel_mix=1` (second-half, both-halves and repeated flit cancels),
`+ucie_nop_pct=N` (the Adapter forwards a NOP flit before N% of the RX flits: uncancelled,
cancelled and replayed, or cancelled and never replayed, UCIe r3.0 Table 10-3; 0, the
default, sends none; `l1.cg_fdi_nop` shows they were reached),
`+ucie_le_mid_flit_pct=N` (Adapter LinkErrors entered mid-flit, UCIe r3.0 §10.3.3.7),
`+ucie_le_react_min=N +ucie_le_react_max=N` (the Adapter stays Active, still passing
flits, for a drawn number of clocks in that range after the DUT's `lp_linkerror` before
it reports LinkError, UCIe r3.0 Table 10-3; 0, the default, reports it at the next flit
boundary),
`+ucie_le_stall_pct=N` (in N% of the LinkErrors entered from Active the Adapter starts a stall
handshake there and drains what the DUT still presents, UCIe r3.0 §10.3.3.7; without it 50 on
half of the seeds, 0 on the rest),
`+ucie_idle_random=0|1` (random `pl_data`, `pl_stream` and DLLP values while nothing marks
them valid; without it drawn per seed, half each),
`+early_down_pct=N` (`aou_link_event_test`: N% of its L1 cycles, default 25, are an early
link-down instead, the remote die taking the link down in the first clock of L1 or as the link
trains again; 0 turns it off),
`+ucie_rx_early=N` (on every Active entry from Reset or Retrain the Adapter may forward RX
flits for 0 to N cycles, drawn per entry, after the rx_active handshake while `pl_state_sts`
still reads Reset or Retrain, as UCIe r3.0 §10.2.7 rule 3 allows when the remote die went
Active first; `+ucie_rx_early_pct=N` makes it N% of the entries. Without them the FDI profile
group turns it on, at 40 cycles on half of the entries, for 20% of the seeds in `default`, 50%
in `stress` and none in `perf`),
`+fdi_error_pct=N` (N% of the RX flits meet a framing error the Adapter detects: `pl_error`
on one transfer of a 128B half, the half cancelled, a Retrain, then the replay, UCIe r3.0
Table 10-3; drawn only while the Receiver is active, so with `+ucie_rx_early` also on flits
before Active, where the Retrain follows once the link is Active; 0, the default, sends none.
The DUT has no `pl_error` input and sees the cancel, the Retrain and the replay; the FDI
model's `cg_rx_early` error bins and its end-of-test count of errors before Active show the
early case was reached) and, in
two-PHY builds, `+active_phy=1 +ucie_park_idle_phy=1` (the unselected PHY stays in Reset,
so state and stalls must come from the selected one). The FDI link-stress test
(`aou_fdi_t1_link_stress_test`) takes `+fdi_trdy` and the `+fdi_stall_*` knobs too,
applied after its own defaults: a `pl_trdy` policy drawn uniformly from the four for
each PHY and 2% stand-alone stalls, the other stall knobs at the FDI model's defaults. The
`l1.cg_fdi_stall`, `cg_fdi_cancel` and `cg_fdi_abandon` bins show the corners were
reached.

Build output is kept under the ignored `build/<sim>-<tb>[-<config>]/` directory. Each run gets
its own directory, `out/<build>/<test>.rid.<RID>.seed.<SEED>.time.<timestamp>.uid.<uid>/`
(the ttem layout), holding `sim.log`, the job script and output, and the run's
coverage data. Run the same test and seed again with another `RID`; directories
never collide. `make cov_report` writes merged reports to `out/<build>/merged/`,
and `make clean` leaves `out/` alone (`make clean-out` removes it).

## Waves

`WAVES=1` on `make run` or `make test` dumps the whole design into the run
directory. It's a run-time option, so it never needs a rebuild:

| Simulator | File | How |
|---|---|---|
| VCS | `waves.fsdb` | A UCLI script (`waves.tcl` in the run directory) calls `fsdbDumpvars ... +all`; open with `verdi -ssf waves.fsdb -dbdir <build>/simv.daidir` |
| Verilator | `waves.fst` | `+waves` starts the trace from `tb/aou_waves.sv`; open with GTKWave or Surfer |
| Xcelium | `waves.shm` | `+waves`, as for Verilator; untested |
| Questa | `waves.vcd` | `+waves`, as for Verilator; untested |

On simulators other than VCS, `PLUSARGS=+waves=<stem>` names the file.

Every build can dump waves, so rerunning a failure with `WAVES=1` never needs a
rebuild. Verilator compiles FST tracing in, because it can only start a trace
from code built with it, and VCS builds the Verdi design database (`-kdb`) for
source and struct debug. `WAVES_BUILD=0` leaves both out, for a lean regression
build in its own `-nowaves` build directory; `WAVES=1` refuses to run against
it.

To read waves as text, `scripts/waveq.py` searches signals and prints value
changes, values at a time, several signals per clock edge, and time ranges where
a signal holds a value. `scripts/axi_outstanding.py` prints a histogram of
outstanding AXI transactions per interface. Both read FST and VCD with pywellen
(installed by `make setup`) and FSDB through Verdi's `fsdb2vcd`, cached next to
the FSDB. Setting `WAVEIO_WQ` to a directory holding a compatible `wq` query tool
sends FSDB there instead. [docs/WAVE_DEBUG.md](docs/WAVE_DEBUG.md) is the
procedure for debugging a failure from waves, and
[docs/AXI_OUTSTANDING.md](docs/AXI_OUTSTANDING.md) explains the histogram.

## Public repository

`make check-public` lists internal references (site paths, private hostnames,
home directories, and the site patterns in `site/public_patterns.txt` when
present) in the tracked files and in the commits since `PUBLIC_BASE` (default
`main`). Site-specific settings live in the git-ignored `site/` directory:
`site.mk` (LSF options, included by the Makefile) and `SITE.md` (notes).

## Compute

Builds and runs are submitted to LSF when `bsub` is available (`LSF=0` runs
them on the current host). Load the simulator modules first; the job inherits
the environment. Requests default to what the jobs actually use: `BUILD_MEM` 4 GB
for Verilator (`JOBS=8` build threads) and 2 GB for VCS, and `RUN_MEM=1` GB with
`RUN_CPUS=1` per simulation. Both are numbers of GB, and the LSF request always
carries the unit (`rusage[mem=<N>GB]`), since a bare number means GB on some clusters
and MB on others. VCS compiles also reserve a VCS licence through LSF. Every build and run appends its CPU time,
peak memory and run time to `build/metrics.jsonl`, which is what the defaults
are tuned from.

## Regressions

`make regress` ([Run everything](#run-everything)) builds and runs the whole
regression through the script described here. `scripts/run_list.py` runs every scenario and seed of a testlist
(`testlists/*.toml`; default: the bench's aggregate, `testlists/all.toml` for
T1) through `make run`, at most `-j` at a time, and writes
`out/<build>/results_rid.<rid>.csv` (one `results_<list>.rid.<rid>.csv` per
included list with `--per-list`); the RID in the name means a later regression
of the same lists never overwrites an earlier one's results. `--items <group|scenario>...` picks groups (`smoke`, `ci`, `g1a`,
`functional`, ...) or scenario names; `--target <CONFIG>` picks the build and
skips scenarios pinned to another target; `--reseed N` caps the seeds per
scenario, and `--fresh-seeds` replaces the testlists' seeds by new random ones. `python3 scripts/check_testlists.py` validates the lists against the
sim configs and the test classes (part of `make lint`).
Several lists in one call share a single pool of `-j` runs. It does not build:
run `make build` for the same SIM/TB/CONFIG first, and again after any testbench
or RTL change, or the runs use a stale `simv`. A stale build is reported, not
rebuilt: `make build` records its compile defines and start time in
`<build>/build.stamp`, and `make run` prints a `WARNING: STALE BUILD` banner when
an RTL or testbench source is newer or the defines differ (`make stale-check`
runs only the check; `STALE_CHECK=0` skips it). `run_list.py` prints the banner
once at the start instead of once per run.

```sh
python3 scripts/run_list.py --sim vcs --target 1x512-sp64 --rid nightly -j 8 \
  --per-list --items g1a link
```

`--rtl-patch`, `--cov` and `--xprop` pick the build as the make variables of the same
names do. `--test <class>` with a class no selected scenario runs is an error, as is a
testlist selection without a scenario; a selection whose scenarios are all skipped on
the build runs nothing, says so and exits 0. On a T1 build without Arm's Axi4PC a note
at the start and beside the result says that only the bench's own subset of the AXI4
rules judged the runs.

Your own bsub options go in `LSF_EXTRA_OPTS`. Every build and run appends it
after the site's options (`LSF_SITE_OPTS` in `site/site.mk`), for example to keep
jobs off a host:

```sh
export LSF_EXTRA_OPTS='-R "select[hname!=hostA]"'
make build SIM=verilator                # or LSF_EXTRA_OPTS=... on the command line
python3 scripts/run_list.py ...         # --lsf-extra-opts; default $LSF_EXTRA_OPTS
```

`run_list.py` hands it to each `make` it starts as a command-line variable. A site can
also set `LSF_VERILATOR_BUILD_OPTS` for Verilator compiles only (hosts that can't
build them), next to `LSF_VCS_BUILD_OPTS` for VCS compiles.

A run whose simulator never started gets the verdict `NOSTART`, not `FAIL`:
`check_run.py` finds no `sim.log`; or a `sim.log` holding nothing but the dynamic
loader's or the shell's "could not execute" messages (a farm host without the
simulator's install, say) and no exit status of 0 recorded by `run.sh`. Any other
line, a recorded exit status of 0, or an empty `sim.log` (a simulator that buffers
its output, as Verilator does, loses it when it is killed or crashes) means the run
is judged as usual, so an empty log is a `FAIL`. A `NOSTART` run has no result, so
`run_list.py` reruns it, up to `--retry-nostart N` times (default 2), and logs the
host it died on with the last lines of `make run`'s output. It keeps the hosts where
a run of this process never started off all its later runs, passing them to `make
run` as `SUBMIT_AVOID_HOSTS` (space-separated); once it has stopped retrying it adds
no more, and with `--retry-nostart 0` it learns none. The hosts are learned at run
time and forgotten when `run_list.py` exits. After 10 such hosts, or when its first
20 attempts all never started, it stops retrying, because the cause is then not one
host. That limit assumes a farm with many more than 10 eligible hosts. On a smaller
one, a cause that is not a host (a build directory removed part-way through) can put
every host on the list, and the scheduler then keeps every later job pending with no
message; there, run with `--retry-nostart 0` or leave `SUBMIT_AVOID_OPTS` unmapped.
A run still `NOSTART` after its retries stays `NOSTART` in the results; it counts as
not passing, and the summary line counts it apart ("N never started").

`SUBMIT_AVOID_HOSTS` is scheduler-neutral; the site maps it to its scheduler with
`SUBMIT_AVOID_OPTS` in `site/site.mk`, which every job's submit line includes.
Without a mapping the hosts are ignored and a rerun may land anywhere. For LSF:

```make
SUBMIT_AVOID_OPTS = $(if $(strip $(SUBMIT_AVOID_HOSTS)),-R "select[$(subst ' hname,' && hname,$(strip \
  $(patsubst %,hname!='%',$(SUBMIT_AVOID_HOSTS))))]")
```

A running regression can be changed without restarting it. At startup
`run_list.py` writes a control file, `out/<build>/<rid>.ctl` (or `--ctl PATH`),
and prints its path; it re-reads it every second. Each change it applies is
logged with a timestamp and the old and new values, on stdout and in the run log
`out/<build>/<rid>.log`. The file is removed when `run_list.py` exits (normally,
on error or on SIGTERM), so an existing control file means a live run, and
`run_ctl.py` refuses a missing one. `scripts/run_ctl.py` edits the file atomically:

```sh
python3 scripts/run_ctl.py out/vcs-t1-1x512-sp64/nightly.ctl jobs=20   # more runs in flight
python3 scripts/run_ctl.py out/vcs-t1-1x512-sp64/nightly.ctl pause=1   # stop launching
python3 scripts/run_ctl.py out/vcs-t1-1x512-sp64/nightly.ctl drain=1   # finish running jobs, then exit
python3 scripts/run_ctl.py out/vcs-t1-1x512-sp64/nightly.ctl           # show the settings
```

| Key | Effect |
|---|---|
| `jobs=N` | Runs in flight at most. Lowering it never kills a running job. |
| `pause=0\|1` | 1 stops launching; running jobs finish. 0 resumes. |
| `drain=0\|1` | 1 lets the running jobs finish, then exits; the runs not launched are listed as `notrun` and the exit status is 1. This is the way to stop a regression: a job killed in the scheduler (`bkill`) before it started leaves no `sim.log`, so it reads `NOSTART` and is submitted again. |
| `priority=P` | Scheduler priority of runs launched from now on (make `JOB_PRIORITY`, `bsub -sp`). Empty means the default. |
| `queue=Q` | Scheduler queue of runs launched from now on (make `JOB_QUEUE`, `bsub -q`). Empty means `LSF_QUEUE`. |
| `order=O` | Launch order of the remaining runs: `fifo` (testlist order), `shortest` (by past run time in `build/metrics.jsonl`) or `failed-first` (tests with a failure in an earlier `results*.csv` or in this run). |

If the site defines `JOB_MODIFY_PRIORITY` and `JOB_MODIFY_QUEUE` (in
`site/site.mk`, for example `bmod -sp {priority} {job}`), a priority or queue
change also goes to the runs this `run_list.py` submitted that are still waiting
to be dispatched. It knows them from the job IDs `bsub` printed for its own
runs; other jobs are never touched. A job that started in the meantime is
refused by the scheduler and logged, unchanged. `kill -USR1 <pid>` raises `jobs` by one and
`kill -USR2 <pid>` lowers it by one, as a fallback. `run_list.py --help` lists
the options, and `python3 scripts/test_run_list.py` tests the control with a
fake `make run`.

## Lint and coding rules

`make lint` runs Verible and Verilator `-Wall` on the testbench (RTL and
uvm-core are excluded; the T1 top is linted with the DUT's parameter defaults
and again with `AOU_TX_NXT_PACKING=1`, the `-nxt` build), after `scripts/check_rules.py`, which fails when a rule
ID the testbench emits has no row in `uvm/env/checkers/rules.csv` or a row's ID is never
emitted (rows checked `via`, by construction, not checked or N/A excepted; any
other exception goes in its `EXEMPT` list with the reason). The UCIe FDI model keeps its own
rule list, rule check and lint configuration; `make lint` runs them from wherever the sim
config's `source_lists` find the model, and the GitHub workflow `ucie-fdi-model.yml` runs its
lint and self-test without the bench. New code follows [CODING_GUIDELINES.md](CODING_GUIDELINES.md)
and gets no lint waivers; `.verible_waivers` and `lint/verilator_lint.vlt` only
list findings in files inherited from PR 80 and the vendored FDI checker.

Python is checked with `ruff check`, run from the repository root: `ruff.toml` there
holds a small rule set aimed at defects (pyflakes, bugbear, permissive file modes,
shell command lines, `eval`, unsafe YAML loading), not style. `make lint` runs it too. The GitHub workflow
`python.yml` runs ruff and every script self-test (`scripts/test_*.py`,
`scripts/bugs/test_*.py`) on Python 3.12; `make script-tests`, part of `make lint`, runs the
self-tests too.

## Optional: Arm AXI4 protocol assertions

Arm's AXI4 protocol checker (`Axi4PC`, BP063) is free from Arm but can't be
redistributed, so it isn't part of this repository and nothing requires it.
To enable it, download BP063 from
https://developer.arm.com/downloads/view/BP063 and unpack it into the
git-ignored `.deps/BP063/` with `make setup AXI4PC_TGZ=<path to the tarball>`
(`scripts/get_axi4pc.sh`), or point `AXI4PC_DIR` at its `sva` directory.

When it is there, T1 builds compile `Axi4PC.sv` unmodified and bind one instance
to each RP's DUT S and M ports (`tb/tb_top.sv`), in a separate `-axi4pc` build
directory; `AXI4PC=0` leaves it out. The recommended MAX_WAIT rules are off,
because the bench stalls READY on purpose. `AXI4PC_MAXBURSTS` (default 512) sizes
its outstanding-burst tracking. The DUT may legally have more bursts outstanding on
an M port: it splits each remote request, exclusives and non-modifiable requests of up to
16 beats excepted, into sub-bursts of
`MAX_ARBURSTLEN`+1 (`MAX_AWBURSTLEN`+1) beats, so with n requests in service up to
n x ceil(beats / (split + 1)), n at most `M_RD_MO_CNT` (`M_WR_MO_CNT`), e.g. 32 x 256
with a 1-beat split (MAS, AXI transaction splitter). The bench keeps its stimulus
within the checker instead: the remote die's random and data-path bursts toward an
RP are capped so that this bound, with n also limited by the remote managers'
outstanding limits, stays within `AXI4PC_MAXBURSTS` (`aou_t1_env_cfg::cap_m_lens()`;
the run log says `burst length cap` when it bites). A write that a data-path test
reads back (loopback) is held to both directions' caps, since its read-back has the
same length. At the defaults only splits
below 16 beats are affected. Builds without Axi4PC apply the same cap, so a seed
draws the same stimulus either way. Each RP is checked at its own data width.
`tb/aou_axi4pc_msg.svh` turns Axi4PC failures into `UVM_ERROR`s (reporter
`AXI4PC`), so a failing assertion fails the run on every simulator. A failing rule
fires on every cycle, so after `+aou_axi4pc_max=<N>` of them (default 10, 1 stops
at the first, 0 never stops) the run ends with `UVM_FATAL [AXI4PC] N Axi4PC
violations, stopping`, `+aou_axi4pc_stop_cycles=<n>` clocks later (default 10;
errors in those cycles are still reported), so the waves of a `WAVES=1` rerun show
what followed. `check_run.py` judges the run by the errors before the fatal.

Each checker's reset (`tb/aou_axi4pc_gate.sv`) is its port's reset: the DUT core
reset (`I_RESETN` and `AOU_SW_RESET`), which the bench's AXI agents are on as well
(the SoC resets the AXI peers with AOU_CORE, MAS 7.3.6). After an `AOU_SW_RESET`
the checker leaves reset only once the port has no VALID up and nothing in
flight, so a handshake the reset cut is never judged. When the FDI
link is lost while AoU isn't DISABLED, the transactions in flight can't complete, so
`uvm/env/aou_t1_axi4pc_ctl.svh` holds every checker in reset from that event until its
port's next reset (then as above), or to the end of the test; each hold and release
is logged. The same component expects the rules a deliberately unmatched response
from the local subordinate trips (`inject_orphan`, the ID-mismatch tests) on that
port while it is presented (`uvm/env/axi4pc/aou_axi4pc_pkg.sv`). Once the DUT takes
such an orphan, Axi4PC's own transaction tracking is wrong (an unmatched B or RLAST
corrupts its CAMs until reset), so that checker is reset once, in the port's next quiet
cycle and only for that cycle, and a reset still waiting at the end of the test is an
error. A port a test has given up on until its reset (illegal input such as an orphan:
the ID-mismatch tests give the port up before they inject) has its checker held as after
a link loss, from the give-up to the port's next reset, so in those tests the hold, not
the one-cycle reset, covers the orphan.

## Coverage

`COV=1` collects code coverage of the DUT (the files under `RTL/`) in a
separate `build/<build>-cov/` directory. Run any number of tests and seeds, then
merge and summarise them (reports go to `out/<build>-cov/merged/`):

```sh
make build COV=1
make run COV=1 TEST=aou_dp_random_test SEED=1
make run COV=1 TEST=aou_dp_random_test SEED=2
make cov_report COV=1
```

Only runs whose verdict is PASS count: `make run` writes each verdict to
`<run>/verdict.txt`, and `cov_report` skips FAIL, XFAIL, NOSTART and unjudged runs,
printing how many it merged and excluded (a NOSTART run is counted as unjudged). It
merges every passing run under `out/<build>/`; `COV_RID=<rid>` (`make cov_report
COV=1 COV_RID=cov4`) takes only the runs of that RID, for the T1 and the folded-in
register runs alike, so a report never mixes two regressions.

The register bench takes the same `CONFIG` as T1, so it builds the same DUT
parameters, and `make cov_report TB=t1` folds in its passing runs from the same
SIM, CONFIG and `RTL_PATCH` (VCS maps them onto `AOU_CORE_TOP` with `urg -map`;
Verilator and Questa merge the files directly). The report stops if that register
build has no runs; `COV_WITH=` leaves them out.

VCS leaves out the cells an integrator replaces (synchroniser, DFT reset mux and
buffer; integration guide 8.7) and the signals that can never toggle (declared but unused,
or tied off), listed with their reasons in
`cov/config/vcs/cov_exclude.hier` and passed to `-cm_hier` with the bench's own scope file, so the exclusion takes
effect on the next `COV=1` build. For databases built before an entry was added,
`make cov_report COV_EXCLUDE_PREVIEW=1` applies the same list with `urg -hier`.
Dead code (single lines and branches no stimulus can reach) is excluded at report
time instead: `cov/config/vcs/cov_exclude.el`, each item with its reason, goes to
`urg -elfile` (`COV_EL=` leaves it out; DECISIONS.md D10).

| SIM | Metrics | Report |
|---|---|---|
| verilator | line, branch, expression, toggle, covergroups | `summary.txt` (per module), `merged.info` (lcov), `annotated/` |
| vcs | line, cond, toggle, FSM, branch, covergroups | `summary.txt`, `urg/` (URG) |
| questa | branch, cond, expr, statement, FSM, toggle (untested) | `summary.txt` (vcover) |

Verilator and the commercial tools count coverage points differently, so
compare uncovered items per module rather than headline percentages.

`COV=1` also binds AXI4 functional coverage monitors (`cov/`) to every
`AOU_CORE_TOP` instance: one per RP on the S port (`axi_tx_rp<n>`) and one on
the M port (`axi_rx_rp<n>`). Each run writes `aou_axi4_fc.<run-id>.txt` in its run directory,
and `make cov_report` union-merges them into `out/<build>/merged/aou_axi4_fc_merged.txt`,
listing the uncovered bins. Compare simulators with the merged report: it counts
bins directly, while each run's own per-channel percentages come from the
simulator's covergroup scoring, which Verilator weights differently.

### Functional coverage report

Every testbench covergroup (L1 `cg_fdi_*`, L2 `cg_link_state` and
`cg_bringup_fsm`, the six L3 groups, the AXI monitor's `txn_cg` and `zero_cg`,
and the T1 env's `xfer.attr_cg`, `xfer.excl_cg` and `xfer.chan_cg`: request
attributes carried, exclusive outcomes and channel orderings) also feeds the coverage service in `cov/sv/aou_fc_pkg.sv`, which counts each bin
itself rather than asking the simulator: Verilator 5.052 compiles covergroups
but scores them as 0%, and VCS weights coverpoints and crosses its own way. A
covergroup and the service take their bins from one table macro
(`*_fc_bins.svh`, see `cov/sv/aou_fc_macros.svh`), which expands to the
covergroup's `bins` and to the service's declaration, so the two can't drift.
Cross exclusions (`ignore`, `illegal`) and spec tags are the service's alone,
since Verible can't parse a macro inside a cross: a coverpoint bin can be
ignored (`IGN`, no target) or illegal (`ILL`, out of the denominator; a hit is
reported under the rule that owns it), and a cross cell is ignored or made
illegal by pattern (`XIGN`, `XILL`; see `aou_fc_point::mark`). The service's
count is the number; the simulators' covergroup scores are not used.

With `COV=1` each run writes `<run>/fc.json`: every group, coverpoint and
cross, every declared bin with its hit count (zero-hit bins included, so holes
show), the samples that fell outside every bin, and `spec` and `plan_ids`
fields. A bin's `spec` is a tag: the spec revision it needs (`v0.8`, or
`v0.9draft` for a draft rule) or a stimulus note (`rare`). An illegal
bin carries `"illegal": true`; ignored bins are not written; `plan_ids` is
empty for now. Without
`COV=1` nothing is written: the AXI4 monitors exist only in COV builds, so a
report from another build would silently leave out their bins.

`make fc_report` (same `SIM`, `TB`, `CONFIG` and `COV=1` as `cov_report`, which
runs it) union-merges the passing runs' `fc.json` and AXI4 text reports (as
groups `axi4.<interface>.<covergroup>`) into `out/<build>/merged/fc/`:
`summary.txt` (bins hit/total per group and coverpoint), `holes.txt` (every
bin no passing run hit), `index.html` (the same, self-contained) and
`fc_merged.json`. It prints the merged/excluded run counts like `cov_report`.
A group's percentage is its hit bins over all its bins, crosses included.
Bins tagged with a spec revision (`v0.8`, `v0.9draft`) are left out of every
total and percentage until the DUT targets that revision; the summary gives
them their own column and total, and `holes.txt` marks them (`[v0.8]`).
`rare` bins stay in the totals and get a column too. Illegal bins are not
counted, and any that a passing run hit are listed.
The closure target is 100% of the headline bins. A bin that turns out to be
unreachable stays a hole until it is reviewed; it then becomes an ignored bin
with its reason in the bins table, never a silent waiver. Closure is measured
on the union of every configuration; the owner's decisions are in
[docs/DECISIONS.md](docs/DECISIONS.md) D10, and the open coverage work in the
verification plan's road-map.

### Reset transitions and X-propagation

VCS FSM coverage leaves out every transition that only the asynchronous reset
makes (an FSM sent to its reset state from the middle of another state), via
`-cm_fsmresetfilter cov/config/vcs/cov_fsm_reset.filter` on `I_RESETN`, `I_PRESETN`,
`I_S_PRESETN` and `I_M_PRESETN`. Transitions that functional logic also makes
stay in. `COV_FSM_RESET=1` keeps the reset transitions (build `<build>-cov-fsmrst`).
Reset correctness is checked instead with an X-propagation build (D10):

```sh
make build XPROP=tmerge                  # or xmerge (more pessimistic)
make run XPROP=tmerge TEST=aou_reset_test PLUSARGS='+reset=core +when=traffic' WAVES=1
python3 scripts/run_list.py --xprop tmerge --items xprop   # the regression's run
```

`scripts/regress.py` on VCS builds it for the first configuration and runs the `xprop`
group of `testlists/lifecycle.toml` on it (bench `xprop`).

`XPROP` (VCS only, `TB=t1` or `reg`) instruments only the DUT (`<top>.u_dut`, an
X-prop configuration file written to the build directory) and builds into
`<build>-xprop-<mode>`; the default build is unchanged. The build directory's
`xprop.log` and `unifiedInference.log` list what was instrumented and which flops
have an asynchronous reset. In the run, the bench's X checks (AXI and APB
monitors, T1-C49 for the FDI flit stream (`lp_valid`, `lp_irdy`, the protocol header,
message headers, write strobes and reserved bits) and the UCIe FDI model's FDI-R68 for
the FDI controls) fail on an X reaching those DUT outputs, and the waves show any
register still X after reset is released.

## Test-plan status

`docs/test_plan_items.yaml` lists every item of the old test plan (sections
2.1-2.22 of an earlier plan that is not in this repository) with the
corrections in `docs/test_plan_corrections.yaml` applied: reworded items,
duplicates merged into one surviving ID, and items dropped as untestable on this
RTL. Change the corrections, never the output, and run
`scripts/gen_plan_items.py` to regenerate it: the file keeps what it took from
the old plan with a digest, so the old plan itself is needed only when that
changes (`scripts/gen_plan_items.py <old plan>`). `make check-config` runs
`gen_plan_items.py --check`, which fails when the file is stale or was edited by
hand.

`testlists/plan_ids.yaml` names the items each scenario covers. `make plan_status`
matches every run under `out/` to its scenario by test class, plusargs (from
`run.sh`) and TB/CONFIG (from the build directory; a scenario without `target`
matches every config), and writes
`out/plan_status.md`. Each item is covered (a PASS run), xfail-only (only XFAIL
runs, with their bugs), failing, blocked (only `blocked:` entries list it) or not
covered, followed by per-section and total counts. As for coverage, only PASS
counts. `make compare BASELINE=<dir>` compares the `results*.csv` under `out/`
with a kept baseline and reports every run whose verdict got worse
(`scripts/compare_results.py`). A run is matched by build (a `-cov` in the build
name is ignored, so a coverage build compares with a plain one), test, plusargs
and seed; a run that occurs twice on a side (two lists running the same test and
seed) is a separate run, paired by occurrence. `COMPARE_OPTS='--base-rid <b>
--after-rid <a>'` (or `--rid` for both) compares only those regressions' runs. It reads files only, so it needs no LSF. `PLAN_OUT=<dir>` reads another
`out/`, and `PLAN_STATUS_OPTS=--judge` also judges runs that have no
`verdict.txt` (`scripts/plan_status.py --format csv` gives CSV).

`python3 scripts/test_plan_status.py` tests these scripts.

## Performance targets

Bandwidth windows are judged against the rate `scripts/perf_model.py` computes
for the exact configuration and traffic: each link full of its own data, or at
the rate of its AXI ports, with the message sizes of `d2d_model.py` from
d2d-compare. d2d-compare is an optional external dependency: set `D2D_COMPARE`
to a checkout. Simulations never need it; they read the committed table.

- `docs/perf_scenarios.yaml` defines the windows (scenarios S1 to S7): traffic
  direction, write share, burst length, strobes, RPs. The perf sequence drives
  the same windows.
- `make perf_targets` (needs `D2D_COMPARE`; `OPTIONAL=1` adds S6) regenerates
  `uvm/env/perf/aou_perf_targets.svh`, keyed by (CONFIG, active PHY, scenario,
  window, link direction). Each entry holds the model's delivered bytes per
  cycle on that link, the tolerance (default 0.03), the above-model margin
  (one flit of bytes per window) and the model's message mix on that link.
  It also regenerates `uvm/env/perf/aou_perf_windows.svh`, the windows each
  CONFIG can run. The regression (`testlists/perf.toml`) runs a subset of
  them; the others, most of the windows of the 128- and 256-byte builds beyond
  the stream scenario among them, are for runs by hand (`+perf_scn=<S>`).
  Commit both
  with the change that caused them. The model is fed the traffic as it
  crosses the link: whole bursts (the DUT's transaction splitter divides the
  requests it receives, at its manager port, and never changes what crosses
  the link), narrow AxSIZE where a burst would exceed 4 KB (d2d-compare's
  `Txn.beat`). On the DUT-to-remote link a write beat narrower than its port
  is modelled as the DUT sends it, a WriteData of the port's width with
  strobes (MAS "Asymmetric RP Mapping", "Data width"; `dut_sender` in
  `perf_model.py` is the one place that holds this); the remote die's writes
  use the shortest message, max(AxSIZE, 256 bits). The perf sequence issues
  every manager's writes and reads independently, so `perf_model.py` takes
  each link as full of its own data, with the read requests and write
  responses that belong to the other link's data crossing at that link's
  rate (`link_rates`). The two links then run at different rates wherever
  their loads differ, as in a half-write window with only one side issuing
  (write data one way, read data the other). A full link is as if the AXI
  ports could feed it without limit; `perf_model.py` caps each link at what
  its ports can move, one
  data beat per cycle on each RP's write and read channels at both dies, so a
  window that loads only narrow RPs (S5 `pl_w0` on 2xmix41-sp128, all on a
  256-bit RP) expects the ports' rate, not the link's. In the long-burst
  windows of S4 one kind of data alone is below the link's rate on most
  builds, so a link is full only while write data and read data both cross;
  the remote die therefore sends the two in turn in this test, as the DUT's
  TX does (`+l3_data_alt`, above; `docs/perf_scenarios.yaml` has the numbers).
- `uvm/env/perf/perf_overrides.yaml` widens the tolerance of single targets, each
  with a measured structural reason. It is empty by default.
- `make perf_check` judges every `out/**/perf.json` (docs/PERF_JSON.md) against
  the table (PASS, BELOW, ABOVE, NO_TARGET), fails when there is none to judge and, with `D2D_COMPARE` set,
  reports drift between the table and the live model plus each run's own model
  and message-mix error. `make perf_report` adds the model, ratio and verdict per
  build and active PHY.

`D2D_COMPARE=<checkout> python3 scripts/test_perf_model.py` tests the adapter,
including the MAS Table 9 limits and the model's own AoU specification check.

Latency is measured per message rather than per window by
`aou_perf_test +perf_mode=rxlat` (`matrix.toml`: six configurations plus
`perf_l3_one_msg-1` on `1x1024-sp128`): idle, streaming, loaded and mixed
windows in each direction. In the mixed window the remote die sends WriteData
and ReadData in turn, as in the bandwidth windows, so its figures (reported, not
judged) differ from runs made while the remote die sent oldest first;
`+l3_data_alt=0` gives that order back. The one-message-per-flit run below is
the exception: it sets the oldest-first order. `aou_rx_lat_mon` times every message
the remote die sends from its FDI beat (first and last granule) to the DUT's
AXI handshake and the credit return; `aou_tx_lat_mon` times every message the DUT sends from the
AXI handshake to the FDI beat carrying its first granule. Both write
`rxlat.<window>.<kind>.{n,min,avg,max}`, `rxlat_first`, `rxcrd`, `rxrate`,
`txlat`, `txlat_flit`, `rxsg`/`txsg` (start granule) lines to `perf.txt`.
`+perf_l3_one_msg=1` makes the remote die send one message per flit at G0
(in the idle windows, a WriteReq with its first WriteData in one flit) and `+perf_w_before_aw=1`
drives AW and W in the same cycle: that run's idle windows are MAS 8.1
Table 8, and `make perf_report` compares the two, per channel. The MAS gives
measured figures, not limits, so a difference is reported and fails no run. `scripts/rx_lat_compare.py --base <perf.txt|dir> --new <perf.txt|dir>`
tabulates two runs side by side (`--markdown`, `--metric avg|min|max`).

## Checker inventory

`uvm/env/checkers/rules.csv` lists every rule the testbench checks, with exactly one
primary checker (`checker`), any cross-checks (`secondary`) and a scope: DUT
(the rule binds the DUT), MODEL (it binds the partner our models play, which
are self-checked or obey it by construction) or N/A (this DUT's interface cannot
exercise it). A checker written `via AOU-Rn` reports under that rule's ID. The rules of the
FDI itself (`FDI-Rnn`) are the UCIe FDI model's, in `vip/ucie_fdi/rules.csv`, where a rule
binds the Protocol Layer (here the DUT) or the Adapter (the model); the inventory reads both.
A checker belongs to the environment and is passive, so its rule is checked in
every test that reaches it; tests provide stimulus. [AGENTS.md](AGENTS.md)
("Where checks live") gives the rule and its carve-outs.

The environment's checkers count their evaluations and violations in a rule ledger
(`uvm/env/checkers/aou_rule_log.svh`), and each T1 and register-bench run prints it at the end as
`RULE-LEDGER <rule> <checker> checks=<n> fires=<n>` lines. `make rule_inventory`
collects them from the runs under `out/` and writes `docs/checker_inventory.md`.
For the AoU specification's 45 checkable rules and 41 FDI handshake rules from
UCIe r3.0 chapter 10, it gives the primary checker, the test that exercises it
most, and the evidence: fires in a negative test, and checks in passing runs.
The summary lists the rules with no checker, two primaries, a checker that
never runs, or one that never fired. `make check-config` fails when `--refresh` (below) would
change the file (`scripts/rule_inventory.py --check`). After a
change to a `rules.csv`, `scripts/rule_inventory.py --refresh` brings the file up to date
without any runs, keeping the evidence of the rules whose checker is the same.
`scripts/rule_inventory.py --never <file>`
(`--help`) writes another list: every rule of the bench's and the UCIe FDI model's
`rules.csv` that no passing or expected-fail run of the T1 and register benches evaluated,
with its checker; a regression writes it as `out/regress/<RID>/never_evaluated.md`. A rule is in it
because no stimulus reached it or because its check does not count in the ledger: the APB
interface's assertions (APB-R01 to APB-R13), UVM's register reset sequence and most checks that
a sequence makes only report a violation.

## RTL assertions

Some RTL modules carry their own checks under `ASSERTION_ON` (FIFO ready/valid,
no push of more lanes than the multi-lane FIFO has entries, M-port AW/AR stability in
the 1xN switch, table ID errors in the early-response, aggregator, splitter and downsizer
tables, AWREADY and WVALID within 500 cycles of
AWVALID in the WLAST generator). All of them are on in `+rtl_asserts=1` runs.
`make build RTL_ASSERT=1` compiles them into its own `-assert` build
directory, and `run_list.py --target <CONFIG>-assert` runs on it. Most report with
`$error`, and some also call `$finish`, which ends the run before the UVM report.
`check_run.py` judges an RTL assertion error like a `UVM_ERROR` (FAIL unless an
`expected_fail.yaml` entry explains it) and a run without the UVM report FAIL. The
WLAST generator's two checks only warn, once per stalled write request: AXI puts no
bound on AWREADY or WREADY, nor AoU on the link's WVALID (#132). Warnings leave the
verdict as it is, and the verdict line ends with their count
(`PASS: <log> (2 RTL assertion warnings)`).
`testlists/assertions.toml` is the representative regression (plan 11.18);
its entries pass `+rtl_asserts=1`, which is fatal on a build without the
assertions, so they cannot pass on an ordinary build. Both simulators build them
(Verilator from 5.052, which handles their SVA ranges such as `##[0:500]`).

## Building against a candidate RTL fix

`make build RTL_PATCH=<absolute path>` copies `RTL/` into the build directory
(`build/<sim>-...-fix-<name>/rtl/`, `<name>` being the patch's file name without its
extension), applies the patch there and compiles that copy, so the source tree is
never modified. Runs of that build go to `out/<build>-fix-<name>/`, and
`run_list.py --rtl-patch <path>` runs a list on it. The patch stays outside the
repository; this is how a proposed RTL fix is tested before it is published.

## Register tests

`TB=reg` builds `tb/aou_reg_top.sv`, which is `AOU_CORE_TOP` with only its APB port
driven, and runs the register tests in `uvm/tests/reg/`: `aou_reg_hw_reset_test`,
`aou_reg_bit_bash_test`, `aou_reg_access_test`, `aou_reg_reserved_test`,
`aou_reg_alias_test` and `aou_reg_feature_seq_test`.

```sh
make build TB=reg
make run TB=reg TEST=aou_reg_access_test SEED=1
```

They use the register model generated from `csr/aou-core.rdl` and committed as
`uvm/env/gen/aou_core_csr_uvm_pkg.sv` (`make ral` regenerates it; `make lint` fails
when it is stale) with explicit prediction from the APB monitor. `uvm/env/apb/aou_reg_policy.svh`
lists which fields are compared and why. A failure caused by a known DUT bug stays a
FAIL, and a comment on the test or its testlist entry cites the GitHub issue
(`expected_fail.yaml` has no entries for the register tests). Rule IDs
(`APB-Rnn`, `REG-Rnn`) are defined in `uvm/env/checkers/rules.csv`.

## Acknowledgements

**GitHub PR 80** ("verif: add Verilator-first UVM verification flow", Vinh
Trieu and Quang Le, VNCHIPLabs, Apache-2.0) is where this testbench started: a
pinned uvm-core compiled from source, a Verilator-first build, AXI, FDI, APB,
reset and status interfaces, AXI and FDI components, a minimal FDI peer and a
deterministic four-RP write/read smoke test. Its three commits are kept with
their authorship. Still in use, with their VNCHIPLabs copyright and SPDX headers
(ours added where we changed a file):

- `uvm_dpi_verilator.cc`: the uvm-core DPI shim for Verilator, written for PR 80.
  It follows the structure of uvm-core's `src/dpi/uvm_dpi.cc` and compiles the
  uvm-core DPI sources it includes.
- `scripts/get_uvm_core.sh`: fetches the pinned uvm-core (`make setup`).
- `uvm/env/pkg/core/aou_pkg.sv`: an independent AoU message and flit encoder, kept
  unchanged as the cross-check of the L3 codec in `aou_l3_codec_test`
  (`TB=l3_unit`).
- `tb/aou_status_if.sv`: T1's `status` interface (moved from `intf/`).
- The Makefile, whose header and basic build/run structure come from PR 80.

`uvm/env/axi/aou_axi_bus_if.sv` and `uvm/env/apb/aou_apb_if.sv` were derived from PR 80's AXI
and APB interfaces, and the clock, reset and tie-off code of `tb/tb_top.sv`
and `tb/aou_reg_top.sv` from its testbench top; each says so in its header.

The smoke bench itself (`aou_tb_top`, `aou_multi_rp_smoke_test`, its
environment, FDI peer, AXI driver and FDI monitor, `aou_uvm_pkg` and its file
list, and the AXI, FDI, APB and reset interfaces only it used) has been retired:
T1 covers the same ground with the layered models, and keeping it meant a
second set of components and lint waivers for code no longer developed
(docs/DECISIONS.md D0). It remains in the history.

**Third-party material.** Nothing below is vendored; `make setup` installs it
into the git-ignored `.deps/`.

| Component | Used for | Licence |
|---|---|---|
| [Accellera uvm-core](https://github.com/accellera-official/uvm-core) 2020.3.1, pinned commit | UVM library on every simulator | Apache-2.0 |
| [z3-solver](https://pypi.org/project/z3-solver/) (Microsoft Z3) | Verilator's `randomize()` solver | MIT |
| [PeakRDL](https://github.com/SystemRDL/PeakRDL), peakrdl-cli, [peakrdl-uvm](https://github.com/SystemRDL/PeakRDL-uvm) | Register model generated from `csr/aou-core.rdl` | LGPL-3.0 |
| [systemrdl-compiler](https://github.com/SystemRDL/systemrdl-compiler) (PeakRDL dependency) | RDL front end | MIT |
| [pywellen](https://pypi.org/project/pywellen/) 0.25.6 | FST/VCD reader for `scripts/waveq.py` and `scripts/axi_outstanding.py` | BSD-3-Clause |
| Arm Axi4PC ([BP063](https://developer.arm.com/downloads/view/BP063)), optional; unpacked only from a tarball the user downloads (`AXI4PC_TGZ`) | AXI4 protocol assertions on the T1 DUT's AXI ports | Arm's, no redistribution |

The APB interface assertions (`uvm/env/apb/aou_apb_if.sv`, rules `APB-R01`..`APB-R14`)
are adapted from the interface checks of
[amiq_apb](https://github.com/amiq-consulting/amiq_apb) (AMIQ Consulting,
Apache-2.0); the file and `uvm/env/checkers/rules.csv` say which.

Protocol rules from specifications are cited by document and section only, and
no specification text is reproduced: AXI4 (Arm IHI 0022, sections such as
A3.4.1), AMBA APB (Arm IHI 0024), UCIe r3.0 chapter 10 (FDI) and the AoU
specification. Arm's AXI4 protocol checker (BP063) is optional and never
committed (see "Optional: Arm AXI4 protocol assertions").
