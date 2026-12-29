#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
"""Performance targets from the message sizes of the d2d-compare model (d2d_model.py).

The model is an optional external dependency: point D2D_COMPARE at a checkout
of d2d-compare. The generated tables record no model version, so they change only
when a target does. Without it,
`check` still judges runs against the committed table. The model supplies the
messages of each transaction; how the perf sequence loads the two links
(model_window) is this script's.

Directions are link directions, as in perf.json (docs/PERF_JSON.md): l2r is
the link from the DUT to the remote die (DUT TX: local requests and write
data at the local RP width, plus responses to remote requests at the remote
width), r2l the reverse. The gated value is application bytes delivered per
core cycle on that link (the FDI clock equals the core clock). Efficiency
(application bytes / wire bytes) and duty (flit slots used) are diagnostics.

  perf_model.py targets [--optional] [-o uvm/env/perf/aou_perf_targets.svh]
      Generate the committed target table from docs/perf_scenarios.yaml,
      uvm/env/perf/perf_overrides.yaml and the aou_sim_cfg.toml targets, and the
      window table uvm/env/perf/aou_perf_windows.svh the perf sequence runs.
  perf_model.py check [--out-dir out] [-o out/perf_check.md]
      Judge every out/**/perf.json against the committed table; with
      D2D_COMPARE set, also recompute the table and each run's own model
      and report drift. Exit 1 on drift or a failing verdict.
  perf_model.py run <perf.json>
      Print the model for each window of one run (JSON).
"""

import argparse
import glob
import json
import math
import os
import re
import sys
from fractions import Fraction
from functools import reduce

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import listyaml  # noqa: E402

UVM_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCENARIOS = os.path.join(UVM_ROOT, "docs", "perf_scenarios.yaml")
OVERRIDES = os.path.join(UVM_ROOT, "uvm", "env", "perf", "perf_overrides.yaml")
TARGETS = os.path.join(UVM_ROOT, "uvm", "env", "perf", "aou_perf_targets.svh")
WINDOWS = os.path.join(UVM_ROOT, "uvm", "env", "perf", "aou_perf_windows.svh")
SIM_CFG = os.path.join(UVM_ROOT, "aou_sim_cfg.toml")

DEFAULT_TOL = 0.03          # gate: measured >= (1 - tol) x model
EPS_BYTES = 256             # above-model margin: one flit per window (quantization only)
AXI_4K = 4096
FDI_PHY_BYTES = {0: [32], 1: [64], 2: [128], 3: [32, 64], 4: [64, 128], 5: [256]}  # FDI_CONFIG -> PHY widths
DIRS = ("l2r", "r2l")
DRIFT_REL = 1e-4

_MODEL = None


# -----------------------------------------------------------------------------
# d2d-compare
# -----------------------------------------------------------------------------
def model():
    """The d2d_model module from $D2D_COMPARE; exits if it is not set."""
    global _MODEL
    if _MODEL is None:
        root = os.environ.get("D2D_COMPARE")
        if not root or not os.path.exists(os.path.join(root, "d2d_model.py")):
            sys.exit("perf_model: set D2D_COMPARE to a d2d-compare checkout (d2d_model.py)")
        sys.path.insert(0, os.path.abspath(root))
        import d2d_model  # noqa: E402
        _MODEL = d2d_model
    return _MODEL


def port_of(m, width):
    for p, w in m.PORT_W.items():
        if w == width:
            return p
    raise ValueError(f"d2d_model has no {8 * width}-bit port")


# -----------------------------------------------------------------------------
# Model of one window
# -----------------------------------------------------------------------------
def dut_sender(m):
    """(Txn class for a write issued at a DUT subordinate port, AoU model of the DUT
    as the sender). This is the one place that models how THIS design sizes its
    WriteData; everything else is the shared model's sender, which uses the shortest
    message AoU v0.8 allows (max(AxSIZE, 256 bits)), as the bench's remote die does.

    This design's documented choice (MAS, architecture chapter, "Asymmetric RP
    Mapping", paragraph "Data width", and the Tx Credit note under "Credit
    Controller"): every W beat is sent as a WriteData of its source port's data
    width, whatever its AWSIZE. A beat narrower than its port strobes only part of
    that width, so it cannot use the Full form and travels as a WriteData with
    strobes. AoU v0.8 (Messages chapter, "Transaction Rules") fixes only the
    ReadData length, so both senders are legal. If the DUT starts sending narrowed
    beats in shorter WriteData, delete the gen() override below."""
    if not hasattr(m, "_bench_dut_sender"):
        class DutWrite(m.Txn):
            """A write issued at a DUT subordinate port (Txn.port: that port's width)."""

        class DutAoU(m.AoU):
            def gen(self, t):
                port_w = m.PORT_W[t.port]
                if not (isinstance(t, DutWrite) and t.kind == "W" and 0 < t.beat < port_w):
                    return super().gen(t)
                out = []
                for b in m.split_axi(t, self.cfg):
                    out.append(("req", self._m("WriteReq", "AW", port=t.port)))
                    for use, _ in m.beats(b.size, b.offset, t.beat):
                        out.append(("req", self._m(f"WriteData{8 * port_w}", "W", use, t.port)))
                    out.append(("rsp", self._m("WriteResp", "B", port=t.port)))
                return out

        m._bench_dut_sender = (DutWrite, DutAoU)
    return m._bench_dut_sender


def _txns(m, side, g=None, dut=False):
    """side: [(kind, size, offset, width, beat, partial, count[, rp, peer])] -> one period
    of Txns, counts divided by g (default: their gcd). width is the issuing port's data
    bytes, beat the transfer's AxSIZE bytes; rp and peer (the RP index and the data
    bytes of the port that serves the request on the other die) only matter to
    port_limit. dut: the side is the DUT's, so its writes are sent the way this design
    sends them (dut_sender); width is then the source port's, also when the asymmetric
    RP mapping routes the port on another RP's lane."""
    g = g or reduce(math.gcd, [e[6] for e in side if e[6] > 0], 0) or 1
    out = []
    for kind, size, offset, width, beat, partial, count in (e[:7] for e in side):
        cls = dut_sender(m)[0] if dut and kind == "W" else m.Txn
        out += [cls(kind, size, offset % AXI_4K, port_of(m, width), partial,
                    beat if beat < width else 0)] * (count // g)
    return out


def port_limit(local, remote, g):
    """Cycles one period of the pattern (counts divided by g) needs at the AXI ports.
    An AXI data channel moves one beat per cycle (the AXI clock equals the core clock),
    so each RP's write or read stream of one issuing side takes at least its bytes /
    min(AxSIZE beat, serving port's bytes) cycles: at the issuing side's subordinate
    port and at the other die's manager port, whichever is narrower. Each such
    stream has its own channels, so the busiest one sets the period. Entries without
    an RP index count as a stream of their own."""
    busy = {}
    for sd, entries in (("l", local), ("r", remote)):
        for i, e in enumerate(entries):
            kind, size, _, width, beat, _, count = e[:7]
            rp = e[7] if len(e) > 7 else ("e", i)
            peer = e[8] if len(e) > 8 else width
            rate = min(beat if 0 < beat < width else width, peer)
            k = (sd, rp, kind)
            busy[k] = busy.get(k, 0) + Fraction(size * (count // g), rate)
    return max(busy.values(), default=0)


def link_rates(g_cycle, own_u, cross_v, cross_u, own_v, cap_u, cap_v):
    """Periods per cycle (u, v) of the two groups of streams the perf sequence issues
    independently. u: the streams whose data ride the DUT-to-remote link (the DUT
    side's writes, the remote side's reads); v: those whose data ride the remote-to-DUT
    link. Granules one period puts on a link: own_u (the u group's requests and data)
    and cross_v (the v group's read requests and write responses) on the DUT-to-remote
    link, own_v and cross_u on the other. g_cycle: granules a link carries per cycle.
    cap_u, cap_v: the most the AXI ports allow (None: no stream in that group).

    Each group issues as fast as its slots free up, so each rate rises until its own
    data link is full or its ports are at one beat per cycle. The requests and
    responses that cross over are few and are sent ahead of data, so they take their
    share of the other link at their own group's rate:
        u = min(cap_u, (g_cycle - cross_v x v) / own_u)
        v = min(cap_v, (g_cycle - cross_u x u) / own_v)"""
    if cap_u is None and cap_v is None:
        raise ValueError("window with no traffic")
    if cap_v is None:
        return min(cap_u, g_cycle / max(own_u, cross_u)), 0.0
    if cap_u is None:
        return 0.0, min(cap_v, g_cycle / max(own_v, cross_v))
    if own_u <= cross_u or own_v <= cross_v:
        raise ValueError("a link carries more requests and responses than data")
    # both links full
    det = own_u * own_v - cross_v * cross_u
    u, v = g_cycle * (own_v - cross_v) / det, g_cycle * (own_u - cross_u) / det
    if u <= cap_u and v <= cap_v:
        return u, v
    # the ports hold one group; the other fills what is left of its own link
    v = min(cap_v, (g_cycle - cross_u * cap_u) / own_v)
    if (g_cycle - cross_v * v) / own_u >= cap_u:
        return cap_u, v
    return (g_cycle - cross_v * cap_v) / own_u, cap_v


def model_window(fdi_bytes, local, remote):
    """Saturated model of a window. local/remote: the traffic each side puts on the
    link as [(kind 'R'|'W', bytes, offset, port bytes, AxSIZE bytes, partial strobes,
    count[, RP index, serving port bytes])]; empty when that side issues nothing.
    Bursts travel the link whole: the DUT's transaction splitter acts on the requests
    it receives, at its manager port, not on what its subordinate port sends.

    The perf sequence issues every manager's writes and reads independently, on both
    dies, so nothing ties the two links' rates but the messages that cross over: a
    transaction's request and data travel on one link, its response on the other. Each
    link is therefore full of its own data streams (DUT to remote: the DUT side's
    write data and the read data returned to the remote side) plus the read requests
    and write responses of the other link's streams at that link's rate (link_rates),
    unless the AXI ports cannot feed it (port_limit, per group of streams). Within a
    link the streams keep their transaction-count ratio: one period of the pattern.
    Both links carry the same load when both sides issue the same pattern, and then
    this is the shared model's saturated two-way packing; they differ when one side
    issues writes and reads (write data one way, read data the other) and where the
    DUT's WriteData is longer than the remote die's.

    Message sizes come from the shared model's sender, except the DUT side's writes,
    which are sized as this design sends them (dut_sender). msgs is the message count
    of one period of the pattern on each link: the whole window carries exactly that
    mix whatever the two rates are, because every transaction issued completes.
    Returns {dir: {bpc, eff, duty, msgs}}."""
    m = model()
    cfg = m.Config(fdi_bytes=fdi_bytes, fdi_ghz=1.0)
    aou, dut = m.AoU(cfg), dut_sender(m)[1](cfg)
    # One period for both sides together, so the streams keep their count ratio.
    g = reduce(math.gcd, [e[6] for e in local + remote if e[6] > 0], 0) or 1

    def stream(proto, entries, kind, is_dut=False):
        """One period of the entries of one kind: granules on the link its requests
        (and write data) take, granules on the other link, data bytes, messages on
        each, and the cycles the AXI ports need for it."""
        sel = [e for e in entries if e[0] == kind]
        gran, msgs = {"req": 0, "rsp": 0}, {"req": {}, "rsp": {}}
        for t in _txns(m, sel, g, dut=is_dut):
            for d, msg in proto.gen(t):
                gran[d] += msg.wire_bits // proto.G_BITS
                msgs[d][msg.name] = msgs[d].get(msg.name, 0) + 1
        return dict(req=gran["req"], rsp=gran["rsp"], msgs=msgs,
                    bytes=sum(e[1] * (e[6] // g) for e in sel),
                    port=port_limit(sel, [], g))

    lw, lr = stream(dut, local, "W", True), stream(aou, local, "R")
    rw, rr = stream(aou, remote, "W"), stream(aou, remote, "R")
    # write data rides its request's link, read data the other one
    data = {"l2r": lw["bytes"] + rr["bytes"], "r2l": rw["bytes"] + lr["bytes"]}
    own = {"l2r": lw["req"] + rr["rsp"], "r2l": rw["req"] + lr["rsp"]}
    cross = {"l2r": lr["req"] + rw["rsp"], "r2l": rr["req"] + lw["rsp"]}
    ports = {"l2r": max(lw["port"], rr["port"]), "r2l": max(rw["port"], lr["port"])}
    g_cycle = m.AoU.G_PER_FLIT / cfg.beats_per_flit
    rate = dict(zip(DIRS, link_rates(
        g_cycle, own["l2r"], cross["l2r"], cross["r2l"], own["r2l"],
        *(1 / float(ports[d]) if data[d] else None for d in DIRS)), strict=True))
    out = {}
    for d, o, (a, b, c, e) in (("l2r", "r2l", (lw, rr, lr, rw)), ("r2l", "l2r", (rw, lr, rr, lw))):
        msgs = {}
        for part in (a["msgs"]["req"], b["msgs"]["rsp"], c["msgs"]["req"], e["msgs"]["rsp"]):
            for k, n in part.items():
                msgs[k] = msgs.get(k, 0) + n
        bpc = rate[d] * data[d]
        duty = (rate[d] * own[d] + rate[o] * cross[d]) / g_cycle
        out[d] = {"bpc": bpc, "eff": bpc / (fdi_bytes * duty) if duty > 0 else 0.0,
                  "duty": duty, "msgs": msgs}
    return out


def mix_fractions(msgs):
    """Message mix as fractions of the data-path messages (credits/activation excluded)."""
    keep = {k: v for k, v in msgs.items()
            if k.startswith(("Read", "Write"))}
    tot = sum(keep.values()) or 1
    return {k: v / tot for k, v in keep.items()}


# -----------------------------------------------------------------------------
# Configs and scenarios
# -----------------------------------------------------------------------------
def read_configs(sim_cfg_path=SIM_CFG):
    """{CONFIG: {rp_bytes: [..per RP..], phy_bytes: [..per PHY..]}} from the T1 sim config's targets."""
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import sim_cfg
    out = {}
    for c, row in sim_cfg.t1_configs(sim_cfg.load_toml(sim_cfg_path)).items():
        out[c] = {"rp_bytes": [w // 8 for w in row["rp_widths"]], "phy_bytes": FDI_PHY_BYTES[row["fdi"]]}
    return out


def load_scenarios(path=SCENARIOS):
    return listyaml.load(path)


def _ilist(v):
    return [int(x) for x in (v if isinstance(v, list) else str(v).split(","))]


def axsize(beats, width):
    """AxSIZE bytes of a `beats`-beat burst on a `width`-byte bus: the bus width, or
    narrower where the burst would exceed 4 KB (docs/perf_scenarios.yaml)."""
    s = width
    while beats * s > AXI_4K and s > 1:
        s //= 2
    return s


def _shares(w, conf):
    """(RPs, share of the transactions per RP, [(kind, fraction)], den): den x share x
    fraction is a whole number of transactions per period for every RP and kind."""
    n = len(conf["rp_bytes"])
    rps = list(range(n)) if w.get("rps", "all") == "all" else [r for r in _ilist(w["rps"]) if r < n]
    if "widest_pct" in w:
        wide = max(rps, key=lambda r: (conf["rp_bytes"][r], -r))
        pct = Fraction(int(w["widest_pct"]), 100)
        others = [r for r in rps if r != wide]
        share = {r: (pct if r == wide else (1 - pct) / len(others)) if others else 1 for r in rps}
    else:
        share = {r: Fraction(1, len(rps)) for r in rps}
    wr = Fraction(int(w.get("wr_pct", 0)), 100)
    kinds = [k for k in (("W", wr), ("R", 1 - wr)) if k[1] > 0]
    den = reduce(lambda a, b: a * b // math.gcd(a, b),
                 [(s * f).denominator for s in share.values() for _, f in kinds], 1)
    return rps, share, kinds, den


def rp_weights(w, conf):
    """Transactions per RP and issuing side in one period of the window's pattern
    (0 for an RP without traffic); the perf sequence issues a multiple of it."""
    rps, share, _, den = _shares(w, conf)
    return [int(share[r] * den) if r in rps else 0 for r in range(len(conf["rp_bytes"]))]


def window_sides(w, conf):
    """Issued traffic of a scenario window on a config: (local, remote), or None
    when a burst would cross 4 KB on some issuing side."""
    n = len(conf["rp_bytes"])
    rps, share, kinds, den = _shares(w, conf)
    # aou_perf_test runs the remote die at each RP's own width unless told otherwise
    rb = _ilist(w["remote_bytes"]) if "remote_bytes" in w else list(conf["rp_bytes"])
    rem = [rb[r] if r < len(rb) else rb[0] for r in range(n)]
    offset = int(w.get("offset", 0))
    partial = w.get("strb", "full") == "partial"

    def side(widths, peers):
        out = []
        for r in rps:
            if "bytes" in w:
                beat, size = widths[r], int(w["bytes"])
            else:
                beat, size = axsize(int(w["beats"]), widths[r]), int(w["beats"]) * axsize(
                    int(w["beats"]), widths[r])
            if offset + size > AXI_4K:
                return None
            for k, f in kinds:
                cnt = int(share[r] * f * den)
                if cnt:
                    e = (k, size, offset, widths[r], beat, partial and k == "W", cnt, r,
                         peers[r])
                    out.append(e)
        return out

    loc, rem_side = side(conf["rp_bytes"], rem), side(rem, conf["rp_bytes"])
    if loc is None or rem_side is None:
        return None
    td = w.get("traffic_dir", "both")
    return (loc if td in ("l2r", "both") else [], rem_side if td in ("r2l", "both") else [])


def load_overrides(path=OVERRIDES):
    out = {}
    if not os.path.exists(path):
        return out
    for e in listyaml.load(path):
        key = (e["config"], int(e.get("active_phy", 0)), e["scenario"], e["window"], e["dir"])
        if not e.get("reason"):
            sys.exit(f"perf_overrides: entry {key} has no reason")
        out[key] = {"tol": float(e["tol"]), "reason": e["reason"]}
    return out


def gen_windows(optional=False, configs=None):
    """[(config, scenario window entry)] for every window a config runs (in file order)."""
    configs = configs or read_configs()
    out = []
    for w in load_scenarios():
        if w.get("optional") == "yes" and not optional:
            continue
        names = list(configs) if w.get("configs", "all") == "all" else w["configs"]
        for c in configs:
            if c in names and window_sides(w, configs[c]) is not None:
                out.append((c, w))
    return out


def gen_targets(optional=False, configs=None):
    """[{config, active_phy, scenario, window, dir, model, eff, duty, tol, eps, reason, mix}]"""
    configs = configs or read_configs()
    ovr = load_overrides()
    rows = []
    for c, w in gen_windows(optional, configs):
        sides = window_sides(w, configs[c])
        for phy, fdi in enumerate(configs[c]["phy_bytes"]):
            res = model_window(fdi, *sides)
            for d in DIRS:
                if res[d]["bpc"] <= 0:
                    continue        # no data on this link: nothing to gate
                key = (c, phy, w["scenario"], w["window"], d)
                o = ovr.get(key, {})
                rows.append(dict(config=c, active_phy=phy, scenario=w["scenario"],
                                 window=w["window"], dir=d, model=res[d]["bpc"],
                                 eff=res[d]["eff"], duty=res[d]["duty"],
                                 tol=o.get("tol", DEFAULT_TOL), eps=EPS_BYTES,
                                 reason=o.get("reason", ""),
                                 mix=mix_fractions(res[d]["msgs"])))
    return rows


def key_of(r):
    return f"{r['config']}|{r['active_phy']}|{r['scenario']}|{r['window']}|{r['dir']}"


# -----------------------------------------------------------------------------
# The committed tables (SystemVerilog)
# -----------------------------------------------------------------------------
SVH_HEAD = """\
// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// GENERATED by scripts/perf_model.py (make perf_targets). Do not edit.
// Performance targets for the windows of docs/perf_scenarios.yaml: each link
// full of its own data, or at the rate of its AXI ports (model_window in
// scripts/perf_model.py), with the message sizes of d2d-compare's
// d2d_model.py. uvm/env/perf/perf_overrides.yaml is applied.
// Key: "<CONFIG>|<active PHY>|<scenario>|<window>|<dir>", dir = link (l2r: DUT TX).
// model: application bytes per core cycle on that link, saturated. aou_perf_chk
// passes a link when measured >= (1 - tol) x model and measured <= model + eps /
// cycles (eps: one flit of bytes, measurement quantization only). eff and duty are
// the model's packing efficiency and FDI duty on that link (diagnostics). mix: the
// share of each data-path message type on the link (T1-P04). A link without
// application data has no entry.
class aou_perf_targets;
  static real         model[string];
  static real         eff[string];
  static real         duty[string];
  static real         tol[string];
  static int unsigned eps_bytes[string];
  static string       reason[string];
  static real         mix_frac[string];   // "<key>#<message>"
  static bit          loaded;

  static function string key(string cfg_name, int unsigned phy, string scenario, string window,
                             string dir);
    return $sformatf("%s|%0d|%s|%s|%s", cfg_name, phy, scenario, window, dir);
  endfunction

  static function bit has(string k);
    load();
    return model.exists(k);
  endfunction

  // Model share of message type msg on the link of key k (0 when the model sends none).
  static function real mix_of(string k, string msg);
    load();
    return mix_frac.exists({k, "#", msg}) ? mix_frac[{k, "#", msg}] : 0.0;
  endfunction

  static function void add(string k, real m, real e, real d, real t, int unsigned eps,
                           string r = "");
    model[k] = m;
    eff[k] = e;
    duty[k] = d;
    tol[k] = t;
    eps_bytes[k] = eps;
    reason[k] = r;
  endfunction

  static function void mix(string k, string msg, real f);
    mix_frac[{k, "#", msg}] = f;
  endfunction

  static function void load();
    if (loaded) return;
    loaded = 1'b1;
"""
SVH_TAIL = """\
  endfunction
endclass
"""
ADD_RE = re.compile(r'^\s*add\("([^"]+)", ([-\d.e]+), ([-\d.e]+), ([-\d.e]+), ([-\d.e]+), (\d+)'
                    r'(?:,\s*"((?:[^"\\]|\\.)*)")?\);')
MIX_RE = re.compile(r'^\s*mix\("([^"]+)", "([^"]+)", ([-\d.e]+)\);')

WIN_HEAD = """\
// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// GENERATED by scripts/perf_model.py (make perf_targets). Do not edit.
// The windows of docs/perf_scenarios.yaml each CONFIG runs, in file order, for
// aou_perf_vseq (+perf_scn=<scenario>). A window whose bursts would cross 4 KB on
// some issuing side is left out for that CONFIG. aou_perf_targets holds their
// targets.
class aou_perf_windows;
  static aou_perf_window wins[$];
  static bit             loaded;

  // weight: transactions per RP and issuing side in one period of the pattern.
  static function void add(string c, string scn, string name, string dir, int wr_pct,
                           int beats, int bytes, int offset, bit partial, int w0, int w1,
                           int w2, int w3);
    aou_perf_window w = aou_perf_window::type_id::create(name);
    w.init(c, scn, name, dir, wr_pct, beats, bytes, offset, partial, '{w0, w1, w2, w3});
    wins.push_back(w);
  endfunction

  // The windows of scenario scn on CONFIG c.
  static function void of(string c, string scn, ref aou_perf_window q[$]);
    load();
    q.delete();
    foreach (wins[i]) if (wins[i].config_name == c && wins[i].scenario == scn) q.push_back(wins[i]);
  endfunction

  static function void load();
    if (loaded) return;
    loaded = 1'b1;
"""


def write_windows_svh(path, optional=False, configs=None):
    configs = configs or read_configs()
    lines = [WIN_HEAD]
    for c, w in gen_windows(optional, configs):
        wt = (rp_weights(w, configs[c]) + [0, 0, 0])[:4]
        lines.append(
            f'    add("{c}", "{w["scenario"]}", "{w["window"]}", "{w.get("traffic_dir", "both")}", '
            f'{int(w.get("wr_pct", 0))}, {int(w.get("beats", 0))}, {int(w.get("bytes", 0))}, '
            f'{int(w.get("offset", 0))}, {int(w.get("strb", "full") == "partial")}, '
            f'{", ".join(str(x) for x in wt)});\n')
    lines.append(SVH_TAIL)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("".join(lines))


def write_svh(rows, path=TARGETS):
    lines = [SVH_HEAD]
    for r in rows:
        args = f'"{key_of(r)}", {r["model"]:.4f}, {r["eff"]:.4f}, {r["duty"]:.4f}, ' \
               f'{r["tol"]:.4f}, {r["eps"]}'
        if r["reason"]:
            reason = r["reason"].replace("\\", "\\\\").replace('"', '\\"')
            lines.append(f'    add({args}, "{reason}");\n')
        else:
            lines.append(f"    add({args});\n")
        for msg, f in sorted((r.get("mix") or {}).items()):
            lines.append(f'    mix("{key_of(r)}", "{msg}", {f:.6f});\n')
    lines.append(SVH_TAIL)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("".join(lines))


def read_svh(path=TARGETS):
    """{key: {model, eff, duty, tol, eps, reason, mix}} from the committed table."""
    rows = {}
    if not os.path.exists(path):
        return rows
    with open(path, encoding="utf-8") as fh:
        text = fh.read().splitlines()
    for line in text:
        mm = ADD_RE.match(line)
        if mm:
            rows[mm.group(1)] = dict(model=float(mm.group(2)), eff=float(mm.group(3)),
                                     duty=float(mm.group(4)), tol=float(mm.group(5)),
                                     eps=int(mm.group(6)), reason=mm.group(7) or "", mix={})
        mm = MIX_RE.match(line)
        if mm and mm.group(1) in rows:
            rows[mm.group(1)]["mix"][mm.group(2)] = float(mm.group(3))
    return rows


# -----------------------------------------------------------------------------
# Runs
# -----------------------------------------------------------------------------
def run_sides(build, win):
    """(local, remote) traffic of a perf.json window on the link, from txn_hist."""
    full_pct = int(build.get("remote_full_pct", 100))
    rpb = build.get("rp_bytes") or []
    rmb = build.get("remote_bytes") or []
    local, remote = [], []
    for h in win.get("txn_hist", []):
        k, rp = h["kind"], int(h.get("rp", 0))
        partial = (k == "W") and not (h.get("full_strb", True) and build.get("writefull", True))
        beat = int(h["beat_bytes"])
        lw = int(rpb[rp]) if rp < len(rpb) else beat
        rw = int(rmb[rp]) if rp < len(rmb) else beat
        if h["init"] == "l2r":
            local.append((k, int(h["bytes"]), int(h.get("offset_mod_4k", 0)), lw, beat,
                          partial, int(h["count"]), rp, rw))
            continue
        ent = (k, int(h["bytes"]), int(h.get("offset_mod_4k", 0)), rw, beat, partial,
               int(h["count"]), rp, lw)
        if k == "W" and not partial and full_pct < 100:
            # the remote die sends WriteDataFull for only full_pct % of its full-strobe writes
            c = ent[6]
            nf = round(c * full_pct / 100)
            remote += [e for e in (ent[:5] + (False, nf) + ent[7:],
                                   ent[:5] + (True, c - nf) + ent[7:]) if e[6]]
        else:
            remote.append(ent)
    return local, remote


def model_run(perf):
    """{window: model_window(...)} for the bandwidth windows of one perf.json."""
    b = perf["build"]
    out = {}
    for w in perf.get("windows", []):
        if not w.get("txn_hist") or w.get("scenario") in ("lat", "drain"):
            continue
        out[w["name"]] = model_window(int(b["beat_bytes"]), *run_sides(b, w))
    return out


def measured(win, d):
    """The gated figures of link d: steady-state bytes/cycle, the whole window's message
    counts (window_msgs; full.msgs_by_msg in older perf.json) and mix_cap, the link's
    saturated capacity for the messages it carried in the steady state."""
    x = (win.get("dir") or {}).get(d) or {}
    if not x.get("cycles"):
        return None
    ss, full = x.get("ss") or {}, x.get("full") or {}
    cap = ss.get("mix_cap")
    return dict(bpc=x["app_bytes"] / x["cycles"], cycles=x["cycles"],
                ss_ok=bool(ss.get("ss_ok")), duty=x.get("duty"), mix_cap=cap or 0.0,
                msgs=(win.get("window_msgs") or {}).get(d) or full.get("msgs_by_msg")
                or ss.get("msgs_by_msg") or {})


MIX_ABS = 1.0       # T1-P04: a message count may differ from the model's share by
MIX_REL = 0.002     # max(MIX_ABS, MIX_REL x data-path messages on the link)


def mix_error(msgs, model_mix):
    """Largest |count - model share x total| over the data-path messages, and the bound."""
    keep = {k: v for k, v in msgs.items() if k.startswith(("Read", "Write"))}
    tot = sum(keep.values())
    if not tot or not model_mix:
        return 0.0, 0.0
    err = max(abs(keep.get(x, 0) - model_mix.get(x, 0.0) * tot) for x in set(keep) | set(model_mix))
    return err, max(MIX_ABS, MIX_REL * tot)


def judge(meas, tgt):
    """PASS, or the failed checks joined by '+': BELOW (T1-P02), ABOVE (T1-P03), MIX
    (T1-P04), SHORT (steady state below min_ss_flits); NO_TARGET without a target.
    Returns (verdict, measured/model). The above-model bound follows the steady
    state's messages: max(model, mix_cap) + eps / cycles (aou_perf_chk)."""
    if tgt is None:
        return "NO_TARGET", None
    m = tgt["model"]
    ratio = meas["bpc"] / m if m else None
    bad = []
    if meas["bpc"] > max(m, meas.get("mix_cap", 0.0)) + tgt["eps"] / meas["cycles"]:
        bad.append("ABOVE")
    if meas["bpc"] < (1 - tgt["tol"]) * m:
        bad.append("BELOW")
    err, lim = mix_error(meas.get("msgs") or {}, tgt.get("mix") or {})
    if err > lim:
        bad.append("MIX")
    if "ss_ok" in meas and not meas["ss_ok"]:
        bad.append("SHORT")
    return ("+".join(bad) or "PASS"), ratio


def collect(out_dir, unread=None):
    """[(run_dir, perf)] for every out/**/perf.json; the paths of those that can't be read
    are added to the list unread."""
    res = []
    for p in sorted(glob.glob(os.path.join(out_dir, "**", "perf.json"), recursive=True)):
        try:
            with open(p, encoding="utf-8") as fh:
                res.append((os.path.dirname(p), json.load(fh)))
        except (OSError, ValueError) as e:
            print(f"skip {p}: {e}", file=sys.stderr)
            if unread is not None:
                unread.append(p)
    return res


def run_verdict(run_dir):
    try:
        with open(os.path.join(run_dir, "verdict.txt"), encoding="utf-8") as fh:
            return fh.read().split()[0].rstrip(":")
    except (OSError, IndexError):
        return "?"


def judge_runs(out_dir, table, live=False, unread=None):
    """Rows: one per (run, bandwidth window, link with data or a target)."""
    rows = []
    for run_dir, perf in collect(out_dir, unread):
        b = perf.get("build", {})
        own = {}
        if live:
            try:
                own = model_run(perf)
            except (KeyError, ValueError) as e:
                print(f"{run_dir}: no run model: {e}", file=sys.stderr)
        for w in perf.get("windows", []):
            if w.get("scenario") in ("lat", "drain", None, ""):
                continue
            for d in DIRS:
                k = f"{b.get('config', '')}|{b.get('active_phy', 0)}|{w['scenario']}|{w['name']}|{d}"
                tgt = table.get(k)
                meas = measured(w, d)
                if meas is None or meas["bpc"] <= 0:
                    if tgt is None:
                        continue
                    meas = dict(bpc=0.0, cycles=1.0, ss_ok=False, duty=0.0, msgs={})
                verdict, ratio = judge(meas, tgt)
                r = dict(run=os.path.relpath(run_dir, out_dir), build=os.path.basename(
                    os.path.dirname(run_dir)), run_verdict=run_verdict(run_dir), key=k,
                    config=b.get("config", ""), active_phy=b.get("active_phy", 0),
                    sim=b.get("sim", ""), seed=b.get("seed"), scenario=w["scenario"],
                    window=w["name"], dir=d, measured=meas["bpc"],
                    model=tgt["model"] if tgt else None, tol=tgt["tol"] if tgt else None,
                    ratio=ratio, verdict=verdict, duty=meas["duty"])
                if tgt:
                    r["mix_err"] = mix_error(meas.get("msgs") or {}, tgt.get("mix") or {})[0]
                if w["name"] in own:
                    r["run_model"] = own[w["name"]][d]["bpc"]
                rows.append(r)
    return rows


def _f(v, fmt="{:.2f}"):
    return "-" if v is None else fmt.format(v)


def write_report(path, text):
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text)


def cmd_check(args):
    if args.output:   # a check that stops part-way must not leave an older report
        write_report(args.output, "# Performance check\n\nThis check did not finish.\n")
    table = read_svh()
    live = bool(os.environ.get("D2D_COMPARE"))
    lines = ["# Performance check", "",
             f"Committed table: `uvm/env/perf/aou_perf_targets.svh`, {len(table)} targets.", ""]
    bad = 0
    if live:
        opt = any(k.split("|")[2] == "S6" for k in table)
        fresh = {key_of(r): r for r in gen_targets(optional=opt)}
        drift = []
        for k in sorted(set(fresh) | set(table)):
            a, t = fresh.get(k), table.get(k)
            if a is None or t is None or abs(a["tol"] - t["tol"]) > 1e-9 or \
                    abs(a["model"] - t["model"]) > max(DRIFT_REL * t["model"], 5e-5) or \
                    any(abs(a["mix"].get(x, 0) - t["mix"].get(x, 0)) > 2e-6
                        for x in set(a["mix"]) | set(t["mix"])):
                drift.append((k, a and a["model"], t and t["model"]))
        lines += [f"Live model (D2D_COMPARE). Drift against the table: {len(drift)}.", ""]
        if drift:
            lines += ["| key | live model | table |", "|---|---|---|"]
            lines += [f"| {k} | {_f(a, '{:.4f}')} | {_f(t, '{:.4f}')} |" for k, a, t in drift]
            lines.append("")
        bad += len(drift)
    else:
        lines += ["D2D_COMPARE not set: no drift check, no per-run model.", ""]
    unread = []
    rows = judge_runs(args.out_dir, table, live, unread)
    if not rows and not unread:
        nothing = f"no perf.json with a bandwidth window under {args.out_dir}"
        print(f"perf_check: {nothing}; nothing judged", file=sys.stderr)
        lines += [f"Nothing judged, which counts as failing: {nothing}.", ""]
        bad += 1
    bad += len(unread)
    if unread:
        lines += ["Not readable, counted as failing:", ""] + [f"- {p}" for p in unread] + [""]
    lines += ["Check: BELOW (T1-P02), ABOVE (T1-P03), MIX (T1-P04), SHORT (steady state below "
              "min_ss_flits). mix err: largest message-count difference from the model's mix.",
              "", "| run | verdict | window | dir | measured B/cyc | model | ratio | check | "
              "run model | mix err |", "|---|---|---|---|---|---|---|---|---|---|"]
    for r in rows:
        lines.append(f"| {r['run']} | {r['run_verdict']} | {r['window']} | {r['dir']} | "
                     f"{_f(r['measured'])} | {_f(r['model'])} | {_f(r['ratio'], '{:.3f}')} | "
                     f"{r['verdict']} | {_f(r.get('run_model'))} | {_f(r.get('mix_err'), '{:.1f}')} |")
        bad += not r["verdict"].startswith("PASS")
    text = "\n".join(lines) + "\n"
    if args.output:
        write_report(args.output, text)
        print(f"wrote {args.output}")
    else:
        sys.stdout.write(text)
    print(f"perf_check: {len(rows)} window links judged, {bad} drift/failing")
    return 1 if bad else 0


def cmd_targets(args):
    rows = gen_targets(optional=args.optional)
    write_svh(rows, args.output)
    write_windows_svh(args.windows, optional=args.optional)
    print(f"wrote {args.output}: {len(rows)} targets; {args.windows}")
    return 0


def cmd_run(args):
    with open(args.perf_json, encoding="utf-8") as fh:
        res = model_run(json.load(fh))
    json.dump(res, sys.stdout, indent=1, sort_keys=True)
    print()
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    t = sub.add_parser("targets")
    t.add_argument("--optional", action="store_true", help="include optional windows (S6)")
    t.add_argument("-o", "--output", default=TARGETS)
    t.add_argument("--windows", default=WINDOWS)
    c = sub.add_parser("check")
    c.add_argument("--out-dir", default=os.path.join(UVM_ROOT, "out"))
    c.add_argument("-o", "--output")
    r = sub.add_parser("run")
    r.add_argument("perf_json")
    args = ap.parse_args()
    return {"targets": cmd_targets, "check": cmd_check, "run": cmd_run}[args.cmd](args)


if __name__ == "__main__":
    sys.exit(main())
