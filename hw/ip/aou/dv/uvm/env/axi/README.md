<!--
SPDX-License-Identifier: Apache-2.0
SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
-->

# axi/: L4 AXI agents, transaction, memory and remote model

Package `aou_axi_pkg` (`aou_axi_pkg.sv`, with `aou_axi_bus_if.sv`). Everything outside the agents sees only
`aou_axi_txn`.

## Why our own agents

The M0 spike evaluated pulp-platform/axi (see `docs/VIP_EVALUATION.md`). It isn't
UVM-shaped and lacks out-of-order B, timing policies, a transaction-rebuilding
monitor and an exclusive monitor. On Verilator it runs about 160x slower than VCS.
These agents are written from the AXI4 spec instead. The address and lane helpers
in `aou_axi_txn` follow AXI4 A3.4, and the monitor's handshake rules were
cross-checked against pulp's `AXI_BUS_DV` assertion list. No pulp code is copied.

## Pieces

| Class | Role |
|---|---|
| `aou_axi_bus_if #(DATA_W=1024)` | One AXI4 port. Clocking blocks `mgr_cb`, `sub_cb`, `mon_cb`. ID 10, ADDR 64, LEN 8 bits |
| `aou_axi_txn` | The contract transaction, plus `beats`, `beat_addr`, `beat_base`, `lane_lo/hi`, `lane_mask`, `crosses_4k`, `to_bytes` and `fill_wdata` |
| `aou_axi_cfg` | Per-agent config: `vif_key`/`vif`, `data_bytes`, `rp`, `local_side`, outstanding limits, `w_before_aw_en`, `reorder_en`, `r_interleave_en`, `exclusive_en`, `mem`, `checks_en`, `cov_en`, `timing` |
| `aou_axi_timing`, `aou_axi_delay` | Per-channel delays: zero, fixed, range or bursty. `apply(AOU_AXI_TIMING_*)` sets a profile |
| `aou_mem` | Sparse memory with seeded hashed initial contents, error regions (SLVERR/DECERR) and an exclusive monitor, absent on `no_excl_pct`% of its 4 KB pages |
| `aou_axi_mgr_agent` | `sqr` (`aou_axi_sequencer`), `drv`, `mon`, `ap` |
| `aou_axi_sub_agent` | `drv` (answers from `cfg.mem`), `mon`, `ap` |
| `aou_axi_monitor` | Rebuilds transactions and publishes them on `ap` (writes after B, reads after RLAST). Checks rules AXI-R01..R20 (`checkers/rules.csv`) and counts them in the rule ledger; `aou_axi_selftest_neg_test` breaks each one on purpose (AXI-R18, unknown values, only on a four-state simulator). Coverage in `txn_cg`, `zero_cg`, `depth_cg` (writes and reads outstanding together, same-ID requests in flight) and `order_cg` (responses out of request order) |
| `aou_remote_axi_model` | L4a remote subordinate: `execute(req, rsp)`. See AOU_TB_ARCH.adoc |
| `aou_axi_rand_seq` | Random legal traffic. Each in-flight transaction gets its own 4KB slot; `overlap_pct`% of the INCR writes of more than one beat are followed at once by a same-ID write over some of the same bytes, then by a read-back |
| `aou_axi_idle` | Payload values while VALID is low: random on half the ports of a seed, unchanged on the others (`+axi_idle=random` or `quiet` fixes it) |
| `aou_axi_unaligned_wr_seq` | #56: single-beat writes and reads of every size at every offset |
| `aou_axi_b_zero_seq` | #64: back-to-back single-beat writes, then reads |

## Timing

- Manager: `*_valid` is the idle gap before each AW, W beat or AR. `b_ready` and
  `r_ready` are the cycles that ready stays low after each handshake.
  `aw_ahead` (0: off) holds each burst's W until that many later AWs have been
  accepted, or `aw_ahead_wait` cycles pass without one, so several W bursts are
  open while new AWs go; `+aw_ahead=n` fixes it on every manager.
- Subordinate: `*_ready` is the cycles ready stays low after each handshake.
  `b_lat` counts from the write's last AW/W handshake to BVALID, `r_lat` from the
  AR handshake to the first RVALID, and `r_beat` is the gap between R beats.
- A delay of 0 means ready is held high, or B/R valid is driven right after the
  handshake edge, so it is seen at the next edge (the #64 pattern).

## Driver boundary (for a VIP swap)

The drivers are the only VIP-replaceable part. The rest depends on them only as
follows:

- Sequences run on `aou_axi_sequencer` (`uvm_sequencer #(aou_axi_txn)` with a
  `cfg` handle) and send fully formed `aou_axi_txn`s.
- `item_done()` is called once a transaction is accepted. When it completes, the
  same object, with `bresp` or `data`/`rresp` filled in, is returned through
  `put_response()`.
- A subordinate answers from `cfg.mem` using `aou_mem::axi_write`,
  `axi_read_start` and `axi_read_resp`, so its responses match the scoreboard.
- The monitor depends only on `mon_cb`.

A VIP adapter has to keep these four points.

## Known limits

- A reset in mid-test needs the env's reset contract (`reset_flush()`, AOU_TB_ARCH.adoc): the
  drivers and monitors drop their state and every cut-off transaction goes back to its sequence
  marked `aborted`. After a port reset a response to one of them is an error.
- The monitor checks a Verilator-safe subset of AXI4. `Axi4PC` (optional, see the
  top-level README) covers the rest.
- Verilator 5.052 builds the covergroups but `get_coverage()` returns 0. The
  monitor's counters (`n_b_zero`, `n_r_zero`) are what tests check.

The monitor's rules, the subordinate's W-beat count and the manager's check that a response matches a
request are reported through `aou_unjudged::report()` (`checkers/aou_unjudged.svh`, called through
the `` `AOU_UJ_ERROR`` and `` `AOU_UJ_RULE_ERROR`` macros of `pkg/aou_macros.svh`, which add the caller's file and line): while
a test has given up on the port until its reset they are only logged. `cfg.uj_path` names the path:
a DUT M or S port, the remote die's manager plane whose requests land on a DUT M port
(`AOU_UJ_M_PEER`), or none (the default `AOU_UJ_NONE`, always judged); `cfg.rp` names the port or the
plane.
