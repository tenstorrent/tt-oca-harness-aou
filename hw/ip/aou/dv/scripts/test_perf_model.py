#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
"""Self-check for perf_model (the d2d_model adapter and the target table).

The model tests need D2D_COMPARE (a d2d-compare checkout) and are skipped
without it. Run: D2D_COMPARE=<checkout> python3 scripts/test_perf_model.py
"""

import argparse
import contextlib
import io
import json
import os
import sys
import tempfile
import unittest
import unittest.mock

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import perf_model as pm  # noqa: E402

HAVE_MODEL = bool(os.environ.get("D2D_COMPARE"))
needs_model = unittest.skipUnless(HAVE_MODEL, "D2D_COMPARE not set")

# MAS Table 9 (DOC/MAS/ppa-appendices.adoc), "AoU limit by spec": 512-bit AXI,
# 64-byte FDI. (beats, data type, uni-direction %, bi-direction %).
MAS_TABLE_9 = [
    (16, "read", 85.7, 84.6), (16, "write", 79.0, 78.7), (16, "writefull", 84.6, 84.2),
    (1, "read", 85.7, 70.6), (1, "write", 66.7, 63.1), (1, "writefull", 70.6, 66.7),
]


def side(kind, beats, width, partial=False, count=1, offset=0):
    return [(kind, beats * width, offset, width, width, partial, count)]


def both_full(own_u, cross_v, cross_u, own_v, g_cycle):
    """Hand solution of the two link equations (granules per period and per cycle):
        own_u x u + cross_v x v = g_cycle     (DUT-to-remote link full)
        cross_u x u + own_v x v = g_cycle     (remote-to-DUT link full)"""
    det = own_u * own_v - cross_v * cross_u
    return g_cycle * (own_v - cross_v) / det, g_cycle * (own_u - cross_u) / det


@needs_model
class ModelTest(unittest.TestCase):
    def test_spec_check(self):
        """d2d_model's own AoU spec reproduction: 24/24 within 0.2 %."""
        m = pm.model()
        rows = m.check_aou_spec(verbose=False)
        self.assertEqual(len(rows), 24)
        self.assertEqual([r for r in rows if abs(r[4]) >= 0.002], [])

    def test_mas_table_9(self):
        """Every MAS Table 9 limit, uni- and bi-directional. The table gives 0.1 pp and
        truncates (63.16 % is listed as 63.1 %)."""
        for beats, typ, uni, bid in MAS_TABLE_9:
            kind = "R" if typ == "read" else "W"
            s = side(kind, beats, 64, partial=(typ == "write"))
            link = "r2l" if kind == "R" else "l2r"    # where the data travels, local issue
            u = pm.model_window(64, s, [])[link]["eff"]
            b = pm.model_window(64, s, s)[link]["eff"]
            with self.subTest(beats=beats, typ=typ):
                self.assertAlmostEqual(100 * u, uni, delta=0.1)
                self.assertAlmostEqual(100 * b, bid, delta=0.1)

    def test_saturated_bandwidth(self):
        """16-beat reads, one side: 85.7 % of a 64 B/cycle link, saturated."""
        r = pm.model_window(64, side("R", 16, 64), [])
        self.assertAlmostEqual(r["r2l"]["bpc"], 64 * 6 / 7, places=3)
        self.assertAlmostEqual(r["r2l"]["duty"], 1.0)
        self.assertEqual(r["l2r"]["bpc"], 0)

    def test_asymmetric_widths(self):
        """Local 16 x 32 B writes, remote 16 x 64 B writes, on a 32 B FDI (6 granules a
        cycle). The two sides issue independently, so each link is full of its own
        write data (WriteDataFull256, 7 granules, one way; WriteDataFull512, 14, the
        other) plus the other side's one-granule write responses; neither link waits
        for the other."""
        r = pm.model_window(32, side("W", 16, 32), side("W", 16, 64))
        u, v = both_full(3 + 16 * 7, 1, 1, 3 + 16 * 14, 6)
        self.assertAlmostEqual(r["l2r"]["bpc"], 512 * u, places=9)
        self.assertAlmostEqual(r["r2l"]["bpc"], 1024 * v, places=9)
        self.assertAlmostEqual(r["l2r"]["duty"], 1.0)
        self.assertAlmostEqual(r["r2l"]["duty"], 1.0)
        self.assertEqual(r["l2r"]["msgs"], {"WriteReq": 1, "WriteDataFull256": 16, "WriteResp": 1})
        self.assertEqual(r["r2l"]["msgs"], {"WriteReq": 1, "WriteDataFull512": 16, "WriteResp": 1})

    def test_asymmetric_reads(self):
        """Reads: local ReadData returns on r2l at the local width; the DUT answers the
        remote's reads on l2r at the remote width. 64 B FDI, 12 granules a cycle. The
        local 256-bit port moves one 32 B beat a cycle, which does not fill the
        remote-to-DUT link (8 of 12 granules); the DUT-to-remote link is full of
        ReadData1024 (27 granules) and the local side's read requests, which arrive at
        the port's rate of one per 16 cycles."""
        r = pm.model_window(64, side("R", 16, 32), side("R", 16, 128))
        self.assertEqual(r["l2r"]["msgs"], {"ReadReq": 1, "ReadData1024": 16})
        self.assertEqual(r["r2l"]["msgs"], {"ReadReq": 1, "ReadData256": 16})
        self.assertAlmostEqual(r["r2l"]["bpc"], 32.0, places=9)
        self.assertLess(r["r2l"]["duty"], 0.7)
        self.assertAlmostEqual(r["l2r"]["bpc"], 2048 * (12 - 3 / 16) / (16 * 27), places=9)
        self.assertAlmostEqual(r["l2r"]["duty"], 1.0)

    def test_one_sided_mix(self):
        """Half writes, half reads, only the DUT side issuing, 1 RP 256-bit on a 32 B FDI
        (6 granules a cycle): the stream mix (16 beats, 512 B) and the data-mover mix
        (32 beats, 1024 B). Granules per transaction: a request 3, a WriteDataFull256 7,
        a ReadData256 8, a WriteResp 1. The DUT-to-remote link carries the writes and
        the read requests, the other link the read data and the write responses; both
        are full, at different transaction rates."""
        conf = {"rp_bytes": [32], "phy_bytes": [32]}
        for beats, want in ((16, (26.09, 23.80)), (32, (26.75, 23.90))):
            w = {"window": "mix_l2r", "traffic_dir": "l2r", "wr_pct": "50", "beats": str(beats)}
            r = pm.model_window(32, *pm.window_sides(w, conf))
            # writes per cycle u, reads per cycle v
            #   (3 + beats x 7) u + 3 v = 6       1 u + (beats x 8) v = 6
            u, v = both_full(3 + beats * 7, 3, 1, beats * 8, 6)
            with self.subTest(beats=beats):
                self.assertAlmostEqual(r["l2r"]["bpc"], 32 * beats * u, places=9)
                self.assertAlmostEqual(r["r2l"]["bpc"], 32 * beats * v, places=9)
                self.assertAlmostEqual(r["l2r"]["bpc"], want[0], delta=0.005)
                self.assertAlmostEqual(r["r2l"]["bpc"], want[1], delta=0.005)
                self.assertAlmostEqual(r["l2r"]["duty"], 1.0)
                self.assertAlmostEqual(r["r2l"]["duty"], 1.0)
                # the whole window's message mix follows the transaction counts
                self.assertEqual(r["l2r"]["msgs"], {"WriteReq": 1, "WriteDataFull256": beats,
                                                    "ReadReq": 1})
                self.assertEqual(r["r2l"]["msgs"], {"ReadData256": beats, "WriteResp": 1})
            # the remote side issuing is the mirror image
            w["traffic_dir"] = "r2l"
            m = pm.model_window(32, *pm.window_sides(w, conf))
            self.assertAlmostEqual(m["r2l"]["bpc"], r["l2r"]["bpc"], places=9)
            self.assertAlmostEqual(m["l2r"]["bpc"], r["r2l"]["bpc"], places=9)

    def test_one_sided_mix_at_port_rate(self):
        """The same mix on 1 RP 1024-bit with a 256 B FDI: a link takes 48 granules a
        cycle, one 128 B beat a cycle is 27, so both links run at the ports' rate."""
        w = {"window": "mix_l2r", "traffic_dir": "l2r", "wr_pct": "50", "beats": "16"}
        r = pm.model_window(256, *pm.window_sides(w, {"rp_bytes": [128], "phy_bytes": [256]}))
        self.assertAlmostEqual(r["l2r"]["bpc"], 128.0, places=9)
        self.assertAlmostEqual(r["r2l"]["bpc"], 128.0, places=9)
        self.assertAlmostEqual(r["l2r"]["duty"], (3 + 16 * 27 + 3) / 16 / 48, places=9)
        self.assertAlmostEqual(r["r2l"]["duty"], (16 * 27 + 1) / 16 / 48, places=9)

    def test_symmetric_matches_bidir(self):
        """A partner pattern equal to the local one is the model's bidir scenario: both
        links full of the same load, which the shared model packs flit by flit and
        model_window takes as a granule sum. This is the one comparison of the bench's
        rate with the shared packer itself, so it uses messages of every length the
        three RP widths give (WriteReq, WriteDataFull and ReadData at 1024, 512 and 256
        bits, a strobed WriteData512, single-beat and 16-beat bursts): a change to that
        packer (alignment, padding, a message that takes link room) shows up here.
        The shared packer has no AXI ports, so the patterns are ones the ports can feed
        faster than the link carries them (duty 1): where a port holds a link below
        full, model_window is lower by design (port_limit, tested on its own)."""
        m = pm.model()
        one = side("W", 4, 64) + side("R", 4, 64)
        three = (side("W", 4, 128) + side("R", 16, 128) + side("W", 8, 64, partial=True) +
                 side("R", 1, 64, count=2) + side("W", 16, 32) + side("R", 4, 32))
        for name, s in (("512-bit", one), ("1024/512/256-bit", three)):
            for fdi in (64, 128):
                r = pm.model_window(fdi, s, s)
                ref = m.run_dirs(m.AoU(m.Config(fdi_bytes=fdi)),
                                 m.Scenario("b", pm._txns(m, s), bidir=True))
                with self.subTest(pattern=name, fdi_bytes=fdi):
                    self.assertAlmostEqual(r["l2r"]["bpc"], ref["Bpb_AB"], places=9)
                    self.assertAlmostEqual(r["r2l"]["bpc"], ref["Bpb_BA"], places=9)
                    self.assertAlmostEqual(r["l2r"]["duty"], 1.0, places=9)
        # every data message length of the three widths is in the wide pattern
        self.assertLessEqual(
            {"WriteDataFull1024", "ReadData1024", "WriteData512", "ReadData512",
             "WriteDataFull256", "ReadData256", "WriteReq", "ReadReq", "WriteResp"},
            set(pm.model_window(64, three, three)["l2r"]["msgs"]))

    def test_remote_only_mirrors_local_only(self):
        a = pm.model_window(64, side("W", 16, 64), [])
        b = pm.model_window(64, [], side("W", 16, 64))
        self.assertAlmostEqual(a["l2r"]["bpc"], b["r2l"]["bpc"], places=9)
        self.assertEqual(a["l2r"]["msgs"], b["r2l"]["msgs"])

    def test_partial_strobe(self):
        r = pm.model_window(64, side("W", 16, 64, partial=True), [])
        self.assertEqual(r["l2r"]["msgs"], {"WriteReq": 1, "WriteData512": 16})
        self.assertAlmostEqual(r["l2r"]["eff"], 0.790, places=3)

    def test_run_from_perf_json(self):
        """A perf.json window rebuilds the model; full_pct splits the remote's writes."""
        perf = {"build": {"beat_bytes": 64, "writefull": True, "remote_full_pct": 50},
                "windows": [{"name": "bw_wr", "scenario": "S1", "txn_hist": [
                    {"init": "l2r", "kind": "W", "rp": 0, "bytes": 1024, "beat_bytes": 64,
                     "offset_mod_4k": 0, "full_strb": True, "count": 32},
                    {"init": "r2l", "kind": "W", "rp": 0, "bytes": 1024, "beat_bytes": 64,
                     "offset_mod_4k": 0, "full_strb": True, "count": 32}]}]}
        loc, rem = pm.run_sides(perf["build"], perf["windows"][0])
        self.assertEqual(loc, [("W", 1024, 0, 64, 64, False, 32, 0, 64)])
        self.assertEqual(sorted(rem), [("W", 1024, 0, 64, 64, False, 16, 0, 64),
                                       ("W", 1024, 0, 64, 64, True, 16, 0, 64)])
        r = pm.model_run(perf)["bw_wr"]
        self.assertEqual(r["r2l"]["msgs"]["WriteData512"], r["r2l"]["msgs"]["WriteDataFull512"])

    def test_local_bursts_whole(self):
        """A 32-beat local write crosses the link as one WriteReq whatever the DUT's
        AXI_SPLIT_TR_RPn holds: the splitter acts on received requests, at the manager
        port, not on what the subordinate port sends."""
        loc = [("W", 2048, 0, 64, 64, False, 1)]
        r = pm.model_window(64, loc, [])
        self.assertEqual(r["l2r"]["msgs"], {"WriteReq": 1, "WriteDataFull512": 32})
        b = {"beat_bytes": 64, "rp_bytes": [64], "remote_bytes": [64], "max_awlen": [15],
             "max_arlen": [15]}
        w = {"txn_hist": [{"init": "l2r", "kind": "W", "rp": 0, "bytes": 2048, "beat_bytes": 64,
                           "offset_mod_4k": 0, "full_strb": True, "count": 4}]}
        self.assertEqual(pm.run_sides(b, w)[0], [("W", 2048, 0, 64, 64, False, 4, 0, 64)])

    def test_narrow_axsize(self):
        """256 beats within 4 KB on a 64 B bus: 16 B AxSIZE, one data message per beat.
        The remote die sends each beat in the shortest message, 256 bits with strobes
        (the message is wider than the beat). The DUT sends a write beat as a WriteData
        of its port's width (MAS "Asymmetric RP Mapping", "Data width"), here 512 bits
        with strobes; the ReadData it returns for the remote's narrow read are 256 bits."""
        w = {"window": "bl_256", "traffic_dir": "l2r", "wr_pct": "100", "beats": "256"}
        loc, _ = pm.window_sides(w, {"rp_bytes": [64], "phy_bytes": [64]})
        self.assertEqual(loc, [("W", 4096, 0, 64, 16, False, 1, 0, 64)])
        r = pm.model_window(64, loc, [])
        self.assertEqual(r["l2r"]["msgs"], {"WriteReq": 1, "WriteData512": 256})
        r = pm.model_window(64, [], loc)
        self.assertEqual(r["r2l"]["msgs"], {"WriteReq": 1, "WriteData256": 256})
        rd = [("R", 4096, 0, 64, 16, False, 1, 0, 64)]
        r = pm.model_window(64, [], rd)
        self.assertEqual(r["l2r"]["msgs"], {"ReadData256": 256})

    def test_narrowed_write_at_port_width(self):
        """Burst-length sweep, 128 beats, 2 RPs 1024/256-bit on a 128 B FDI: 32 B beats on
        both RPs. The DUT sends the 1024-bit port's beats as WriteData1024 (30 granules)
        and the 256-bit port's, full width, as WriteDataFull256; the remote die sends
        WriteDataFull256 for both. The DUT-to-remote link is saturated with the longer
        messages and the remote-to-DUT link with the short ones, each at its own rate."""
        w = {"window": "bl_128", "traffic_dir": "both", "wr_pct": "50", "beats": "128"}
        conf = {"rp_bytes": [128, 32], "phy_bytes": [128]}
        loc, rem = pm.window_sides(w, conf)
        r = pm.model_window(128, loc, rem)
        self.assertEqual(r["l2r"]["msgs"], {"WriteReq": 2, "ReadReq": 2, "WriteData1024": 128,
                                            "WriteDataFull256": 128, "ReadData256": 256,
                                            "WriteResp": 2})
        self.assertEqual(r["r2l"]["msgs"], {"WriteReq": 2, "ReadReq": 2, "WriteDataFull256": 256,
                                            "ReadData256": 256, "WriteResp": 2})
        # granules per period (MAS credit-controller table: WriteData1024 30,
        # WriteDataFull256 7, ReadData256 8; a request 3, a WriteResp 1), 24 a cycle.
        # Each link: its own write requests, write data and read data, plus the two
        # read requests and two write responses of the other link's streams.
        u, v = both_full(2 * 3 + 128 * 30 + 128 * 7 + 256 * 8, 2 * 3 + 2 * 1,
                         2 * 3 + 2 * 1, 2 * 3 + 256 * 7 + 256 * 8, 24)
        self.assertAlmostEqual(r["l2r"]["bpc"], 16384 * u, places=9)
        self.assertAlmostEqual(r["r2l"]["bpc"], 16384 * v, places=9)
        self.assertAlmostEqual(r["l2r"]["bpc"], 57.79, delta=0.005)
        self.assertAlmostEqual(r["l2r"]["duty"], 1.0, places=9)
        self.assertAlmostEqual(r["r2l"]["duty"], 1.0, places=9)
        self.assertGreater(r["r2l"]["bpc"], 1.7 * r["l2r"]["bpc"])
        # full-width beats: the DUT's sender and the shared model's are the same
        w["beats"] = "32"
        loc, rem = pm.window_sides(w, conf)
        r = pm.model_window(128, loc, rem)
        self.assertEqual({k: round(v, 6) for k, v in r["l2r"]["msgs"].items()
                          if k.startswith("WriteData")},
                         {"WriteDataFull1024": 32, "WriteDataFull256": 32})

    def test_port_limit(self):
        """All traffic on one 256-bit RP of a 128 B FDI (2xmix41-sp128 pl_w0): an AXI data
        channel moves 32 B a cycle, so each link carries at most the 32 B/cycle of local
        writes plus the 32 B/cycle of answers to the remote's reads, not what the link
        could pack. Where the link is the bottleneck, nothing changes."""
        w = {"window": "pl_w0", "traffic_dir": "both", "wr_pct": "50", "beats": "16",
             "widest_pct": "0"}
        conf = {"rp_bytes": [128, 32], "phy_bytes": [128]}
        r = pm.model_window(128, *pm.window_sides(w, conf))
        self.assertAlmostEqual(r["l2r"]["bpc"], 64.0, places=6)
        self.assertAlmostEqual(r["r2l"]["bpc"], 64.0, places=6)
        self.assertLess(r["l2r"]["duty"], 1.0)
        # one 512-bit RP on a 64 B FDI: the link, not the 64 B/cycle port, sets the rate
        r = pm.model_window(64, side("W", 16, 64), [])
        self.assertAlmostEqual(r["l2r"]["duty"], 1.0)
        # a 1024-bit read that a 256-bit port on the other die serves: 2048 B / 32 B
        loc = [("R", 2048, 0, 128, 128, False, 1, 0, 32)]
        self.assertEqual(pm.port_limit(loc, [], 1), 64)

    def test_committed_table_current(self):
        """uvm/env/perf/aou_perf_targets.svh matches the live model (make perf_check drift)."""
        table = pm.read_svh()
        opt = any(k.split("|")[2] == "S6" for k in table)
        fresh = {pm.key_of(r): r for r in pm.gen_targets(optional=opt)}
        self.assertEqual(set(fresh), set(table))
        for k, r in fresh.items():
            self.assertAlmostEqual(r["model"], table[k]["model"], delta=1e-4, msg=k)


class ScenarioTest(unittest.TestCase):
    CONFS = {"1x512": {"rp_bytes": [64], "phy_bytes": [64]},
             "4xmix": {"rp_bytes": [128, 32, 64, 32], "phy_bytes": [128]}}

    def test_configs_from_sim_cfg(self):
        c = pm.read_configs()
        self.assertEqual(c["1x512-sp64"], {"rp_bytes": [64], "phy_bytes": [64]})
        self.assertEqual(c["4xmix4211-sp128"]["rp_bytes"], [128, 64, 32, 32])
        self.assertEqual(c["2xmix-tp64_128"]["phy_bytes"], [64, 128])
        self.assertEqual(c["2xmix41-sp128"], {"rp_bytes": [128, 32], "phy_bytes": [128]})

    def test_scenario_file(self):
        wins = pm.load_scenarios()
        names = [w["window"] for w in wins]
        self.assertEqual(len(names), len(set(names)))
        self.assertTrue({"bw_wr", "bw_rd", "bw_mix"} <= set(names))
        self.assertEqual({w["scenario"] for w in wins}, {"S1", "S2", "S3", "S4", "S5", "S6", "S7"})

    def test_4k_boundary(self):
        """Bursts narrow their AxSIZE to stay within 4 KB; a fixed size cannot."""
        self.assertEqual(pm.axsize(128, 64), 32)
        self.assertEqual(pm.axsize(64, 64), 64)
        self.assertEqual(pm.axsize(256, 128), 16)
        w = {"window": "t", "traffic_dir": "both", "wr_pct": "50", "bytes": "4096", "offset": "16"}
        self.assertIsNone(pm.window_sides(w, self.CONFS["1x512"]))
        w["offset"] = "0"
        self.assertIsNotNone(pm.window_sides(w, self.CONFS["1x512"]))

    def test_widest_share(self):
        w = {"window": "pl_w50", "traffic_dir": "both", "wr_pct": "100", "beats": "16",
             "widest_pct": "50"}
        loc, rem = pm.window_sides(w, self.CONFS["4xmix"])
        self.assertEqual([(e[1], e[3], e[6]) for e in loc],
                         [(2048, 128, 3), (512, 32, 1), (1024, 64, 1), (512, 32, 1)])
        self.assertEqual(pm.rp_weights(w, self.CONFS["4xmix"]), [3, 1, 1, 1])
        # the remote die runs each RP at that RP's own width unless the window says otherwise
        self.assertEqual([(e[1], e[3], e[6]) for e in rem],
                         [(2048, 128, 3), (512, 32, 1), (1024, 64, 1), (512, 32, 1)])
        w["remote_bytes"] = "64"
        _, rem = pm.window_sides(w, self.CONFS["4xmix"])
        self.assertEqual({e[3] for e in rem}, {64})
        del w["remote_bytes"]
        w["widest_pct"] = "0"
        loc, _ = pm.window_sides(w, self.CONFS["4xmix"])
        self.assertEqual([e[3] for e in loc], [32, 64, 32])

    def test_direction_and_mix(self):
        w = {"window": "x", "traffic_dir": "r2l", "wr_pct": "50", "beats": "1", "strb": "partial"}
        loc, rem = pm.window_sides(w, self.CONFS["1x512"])
        self.assertEqual(loc, [])
        self.assertEqual(sorted(rem), [("R", 64, 0, 64, 64, False, 1, 0, 64),
                                       ("W", 64, 0, 64, 64, True, 1, 0, 64)])
        self.assertEqual(pm.rp_weights(w, self.CONFS["1x512"]), [2])


class LinkRatesTest(unittest.TestCase):
    """link_rates: granules per period own_u, cross_v on the DUT-to-remote link,
    cross_u, own_v on the other; 6 granules a cycle."""

    def test_both_links_full(self):
        u, v = pm.link_rates(6, 115, 3, 1, 128, 1 / 16, 1 / 16)
        self.assertAlmostEqual(115 * u + 3 * v, 6, places=12)
        self.assertAlmostEqual(u + 128 * v, 6, places=12)

    def test_same_load_is_one_rate(self):
        u, v = pm.link_rates(6, 120, 4, 4, 120, 1, 1)
        self.assertAlmostEqual(u, 6 / 124, places=12)
        self.assertAlmostEqual(v, 6 / 124, places=12)

    def test_port_caps(self):
        # the ports hold both groups
        self.assertEqual(pm.link_rates(6, 115, 3, 1, 128, 0.01, 0.02), (0.01, 0.02))
        # they hold one; the other fills what the first leaves of its own link
        u, v = pm.link_rates(6, 115, 3, 1, 128, 0.01, 1)
        self.assertEqual(u, 0.01)
        self.assertAlmostEqual(0.01 + 128 * v, 6, places=12)
        u, v = pm.link_rates(6, 115, 3, 1, 128, 1, 0.01)
        self.assertEqual(v, 0.01)
        self.assertAlmostEqual(115 * u + 3 * 0.01, 6, places=12)

    def test_one_group(self):
        self.assertEqual(pm.link_rates(6, 115, 0, 1, 0, 1, None), (6 / 115, 0.0))
        self.assertEqual(pm.link_rates(6, 0, 3, 0, 128, None, 0.01), (0.0, 0.01))
        with self.assertRaises(ValueError):
            pm.link_rates(6, 0, 0, 0, 0, None, None)


class TableTest(unittest.TestCase):
    ROWS = [dict(config="1x512-sp64", active_phy=0, scenario="S1", window="bw_wr", dir="l2r",
                 model=53.8947, eff=0.8421, duty=1.0, tol=0.03, eps=256, reason="",
                 mix={"WriteReq": 1 / 18, "WriteDataFull512": 16 / 18, "WriteResp": 1 / 18}),
            dict(config="1x512-sp64", active_phy=0, scenario="S2", window="sm_wr", dir="r2l",
                 model=30.0, eff=0.6, duty=0.9, tol=0.05, eps=256, reason='measured "pad"')]

    def test_svh_round_trip(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "t.svh")
            pm.write_svh(self.ROWS, p)
            t = pm.read_svh(p)
        self.assertEqual(t["1x512-sp64|0|S2|sm_wr|r2l"]["reason"], 'measured \\"pad\\"')
        self.assertEqual(t["1x512-sp64|0|S1|bw_wr|l2r"]["model"], 53.8947)
        self.assertEqual(t["1x512-sp64|0|S1|bw_wr|l2r"]["eps"], 256)
        self.assertAlmostEqual(t["1x512-sp64|0|S1|bw_wr|l2r"]["mix"]["WriteDataFull512"], 16 / 18,
                               places=6)

    def test_committed_one_sided_mix(self):
        """The committed one-sided mixed targets of 1 RP 256-bit on a 32 B FDI against
        the granule count of ModelTest.test_one_sided_mix: per cycle 6 granules; the
        writes' link carries 3 + beats x 7 granules per write and 3 per read, the read
        data's link beats x 8 per read and 1 per write."""
        t = pm.read_svh()
        for scn, win, beats in (("S1", "bw_mix_l2r", 16), ("S1", "bw_mix_r2l", 16),
                                ("S7", "dm_mix_l2r", 32)):
            u, v = both_full(3 + beats * 7, 3, 1, beats * 8, 6)
            wr, rd = ("l2r", "r2l") if win.endswith("l2r") else ("r2l", "l2r")
            for d, rate in ((wr, u), (rd, v)):
                row = t[f"1x256-sp32|0|{scn}|{win}|{d}"]
                with self.subTest(window=win, link=d):
                    self.assertAlmostEqual(row["model"], 32 * beats * rate, delta=1e-4)
                    self.assertAlmostEqual(row["duty"], 1.0, delta=1e-4)
        self.assertAlmostEqual(t["1x256-sp32|0|S1|bw_mix_l2r|l2r"]["model"], 26.09, delta=0.005)
        self.assertAlmostEqual(t["1x256-sp32|0|S7|dm_mix_l2r|l2r"]["model"], 26.75, delta=0.005)

    def test_judge(self):
        tgt = {"model": 50.0, "tol": 0.03, "eps": 256}
        self.assertEqual(pm.judge({"bpc": 48.6, "cycles": 1000}, tgt)[0], "PASS")
        self.assertEqual(pm.judge({"bpc": 48.4, "cycles": 1000}, tgt)[0], "BELOW")
        self.assertEqual(pm.judge({"bpc": 50.25, "cycles": 1000}, tgt)[0], "PASS")
        self.assertEqual(pm.judge({"bpc": 50.3, "cycles": 1000}, tgt)[0], "ABOVE")
        self.assertEqual(pm.judge({"bpc": 50.0, "cycles": 1000}, None)[0], "NO_TARGET")
        # the link's own steady-state messages fit more than the model's rate: the
        # above-model bound is that capacity, the lower bound stays the model's
        self.assertEqual(pm.judge({"bpc": 51.0, "cycles": 1000, "mix_cap": 51.2}, tgt)[0], "PASS")
        self.assertEqual(pm.judge({"bpc": 51.5, "cycles": 1000, "mix_cap": 51.2}, tgt)[0], "ABOVE")
        self.assertEqual(pm.judge({"bpc": 48.4, "cycles": 1000, "mix_cap": 40.0}, tgt)[0], "BELOW")
        self.assertEqual(pm.judge({"bpc": 48.4, "cycles": 1000, "ss_ok": False}, tgt)[0],
                         "BELOW+SHORT")

    def test_mix(self):
        mix = {"WriteReq": 1 / 18, "WriteDataFull512": 16 / 18, "WriteResp": 1 / 18}
        tgt = {"model": 50.0, "tol": 0.03, "eps": 256, "mix": mix}
        ok = {"WriteReq": 100, "WriteDataFull512": 1600, "WriteResp": 100, "CrdtGrant": 7}
        self.assertEqual(pm.judge({"bpc": 50.0, "cycles": 1000, "msgs": ok}, tgt)[0], "PASS")
        bad = dict(ok, WriteDataFull512=1500, WriteData512=100)
        self.assertEqual(pm.judge({"bpc": 50.0, "cycles": 1000, "msgs": bad}, tgt)[0], "MIX")

    def test_check_runs(self):
        """judge_runs reads perf.json link values (steady-state copies) and keys them."""
        win = {"name": "bw_wr", "scenario": "S1", "dir": {
            "l2r": {"app_bytes": 53000, "cycles": 1000, "duty": 0.99,
                    "ss": {"ss_ok": True, "msgs_by_msg": {}}},
            "r2l": {"app_bytes": 40000, "cycles": 1000, "duty": 0.99, "ss": None}}}
        perf = {"build": {"config": "1x512-sp64", "active_phy": 0}, "windows": [win]}
        table = {"1x512-sp64|0|S1|bw_wr|l2r": {"model": 53.8947, "tol": 0.03, "eps": 256},
                 "1x512-sp64|0|S1|bw_wr|r2l": {"model": 53.8947, "tol": 0.03, "eps": 256}}
        with tempfile.TemporaryDirectory() as d:
            run = os.path.join(d, "vcs-t1-1x512-sp64", "aou_perf_test.rid.1")
            os.makedirs(run)
            with open(os.path.join(run, "perf.json"), "w", encoding="utf-8") as fh:
                json.dump(perf, fh)
            rows = {r["dir"]: r for r in pm.judge_runs(d, table)}
        self.assertEqual(rows["l2r"]["verdict"], "PASS")
        self.assertEqual(rows["r2l"]["verdict"], "BELOW+SHORT")
        self.assertEqual(rows["l2r"]["build"], "vcs-t1-1x512-sp64")


class CheckTest(unittest.TestCase):
    def check(self, out, output=None):
        err = io.StringIO()
        with unittest.mock.patch.dict(os.environ), contextlib.redirect_stdout(io.StringIO()) as text, \
                contextlib.redirect_stderr(err):
            os.environ.pop("D2D_COMPARE", None)
            rc = pm.cmd_check(argparse.Namespace(out_dir=out, output=output))
        return rc, text.getvalue() + err.getvalue()

    def test_nothing_judged_fails(self):
        """No perf.json, one without a window, and one that can't be read are not a pass."""
        with tempfile.TemporaryDirectory() as out:
            rc, text = self.check(out)
            self.assertEqual(rc, 1, text)
            self.assertIn("nothing judged", text)
            path = os.path.join(out, "perf.json")
            for body, want in (('{"windows": []}', "nothing judged"),
                               ('{"windows": [', "0 window links judged, 1 drift/failing")):
                with open(path, "w", encoding="utf-8") as fh:
                    fh.write(body)
                rc, text = self.check(out)
                self.assertEqual(rc, 1, text)
                self.assertIn(want, text)

    def test_report_is_this_check(self):
        """With nothing to judge the report says so and keeps the lines before it (the drift, with
        a live model); a check that stops part-way says that it did not finish."""
        with tempfile.TemporaryDirectory() as out:
            report = os.path.join(out, "perf_check.md")

            def old():
                with open(report, "w", encoding="utf-8") as fh:
                    fh.write("an older report\n")
            old()
            self.assertEqual(self.check(out, report)[0], 1)
            with open(report, encoding="utf-8") as fh:
                text = fh.read()
            self.assertNotIn("an older report", text)
            self.assertIn("Nothing judged", text)
            self.assertIn("no drift check", text)
            old()
            with unittest.mock.patch.object(pm, "judge_runs", side_effect=KeyError("x")), \
                    self.assertRaises(KeyError):
                self.check(out, report)
            with open(report, encoding="utf-8") as fh:
                self.assertIn("did not finish", fh.read())


if __name__ == "__main__":
    unittest.main()
