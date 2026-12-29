// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of aou_t1_stim_ctl (aou_fc_macros.svh).
// cg_stim_draw, once per test: the stimulus profile and what its knob groups
// drew, after the test's own settings: the local agents' AXI timing profile,
// pl_trdy (ideal ALWAYS, the common HOLES, the odd RANDOM or BURSTY),
// stand-alone FDI stalls, a BREADY/RREADY fill hold on any port, WriteResp
// batches, the kind of remote die, and the breadth draws: random traffic
// windows moved to 2^39 or above (cp_far), random IDs spread over the 10-bit
// ID space (cp_ids), a filling local manager allowed past the S port's
// outstanding limit on some port (cp_over), and an invalid lane select applied
// once (cp_lane_bad, +rp_map_bad; "on" ignored on builds other than 2 and 3
// RPs). The profile crosses show that default lands mostly on the common case
// and still reaches every odd one; the ideal profile only ever draws the ideal
// case, so its odd cells are no target. A run
// that takes a knob group from another profile (+<group>_wts) leaves cp_profile
// and the profile crosses unsampled, as its draw is not that profile's.
`define AOU_T1_STIM_FC_PROFILE(B) `B``_BIN(perf, 0, 0) `B``_BIN(dflt, 1, 1) `B``_BIN(stress, 2, 2)
`define AOU_T1_STIM_FC_TIMING(B) \
  `B``_BIN(zero, 0, 0) `B``_BIN(random, 1, 1) `B``_BIN(stall, 2, 2) `B``_BIN(slow_sub, 3, 3) \
  `B``_BIN(slow_mgr, 4, 4)
`define AOU_T1_STIM_FC_TRDY(B) `B``_BIN(ideal, 0, 0) `B``_BIN(holes, 1, 1) `B``_BIN(odd, 2, 2)
`define AOU_T1_STIM_FC_OFFON(B) `B``_BIN(off, 0, 0) `B``_BIN(on, 1, 1)
// cp_lane_bad: "on" exists only on a build with 2 or 3 RPs (the only RP counts
// with an invalid lane select); elsewhere it is ignored, not a hole.
`define AOU_T1_STIM_FC_LANE_BAD_CG \
  bins off = {0}; bins on = {1}; \
  ignore_bins on_no_invalid_select = {(AOU_T1_RP_COUNT inside {2, 3}) ? -1 : 1};
`define AOU_T1_STIM_FC_LANE_BAD_REG \
  p.bin("off", 0, 0); \
  p.bin("on", 1, 1, (AOU_T1_RP_COUNT inside {2, 3}) ? aou_fc_point::KIND_BIN : \
                                                      aou_fc_point::KIND_IGNORE);
`define AOU_T1_STIM_FC_REMOTE(B) \
  `B``_BIN(matched, 0, 0) `B``_BIN(width, 1, 1) `B``_BIN(fewer, 2, 2) `B``_BIN(more, 3, 3) \
  `B``_BIN(mixed, 4, 4)
// cg_stim_link, with it: what the remote die drew for the link: its flit layout
// (cp_layout), credit return (cp_credit) and WriteReq and WriteData sizing
// (cp_wreq). A test that lays the link out itself
// (aou_t1_env_cfg::plain_link()) counts as "dut".
`define AOU_T1_STIM_FC_LAYOUT(B) \
  `B``_BIN(dut, 0, 0) `B``_BIN(sparse, 1, 1) `B``_BIN(single, 2, 2) `B``_BIN(split, 3, 3) \
  `B``_BIN(random, 4, 4)
`define AOU_T1_STIM_FC_CREDIT(B) \
  `B``_BIN(dut, 0, 0) `B``_BIN(hdr, 1, 1) `B``_BIN(grant, 2, 2) `B``_BIN(mixed, 3, 3) \
  `B``_BIN(slow, 4, 4)
`define AOU_T1_STIM_FC_WREQ(B) `B``_BIN(awsize, 0, 0) `B``_BIN(upsize, 1, 1) `B``_BIN(wide, 2, 2)
`define AOU_T1_STIM_FC_X_LAYOUT(B) `B``_XIGN("perf,sparse|single|split|random")
`define AOU_T1_STIM_FC_X_CREDIT(B) `B``_XIGN("perf,hdr|grant|mixed|slow")
`define AOU_T1_STIM_FC_X_WREQ(B) `B``_XIGN("perf,upsize|wide")
`define AOU_T1_STIM_FC_X_TIMING(B) `B``_XIGN("perf,random|stall|slow_sub|slow_mgr")
// Only perf draws the ideal pl_trdy, and nothing else.
`define AOU_T1_STIM_FC_X_TRDY(B) `B``_XIGN("perf,holes|odd") `B``_XIGN("dflt|stress,ideal")
`define AOU_T1_STIM_FC_X_REMOTE(B) `B``_XIGN("perf,width|fewer|more|mixed")
// cg_stim_phase, once per stress phase (aou_t1_stim_ctl): its kind (calm: full
// rate everywhere; base: as drawn; heavy: backpressure), the pressure point of
// a heavy phase (the local AXI ports, the remote die's responses, the DUT's TX
// on the FDI, the DUT's RX on the FDI, or all at once), and the kind of the
// phase before it (first: the phase the test starts in), so every transition
// is seen.
`define AOU_T1_STIM_FC_KIND(B) `B``_BIN(calm, 0, 0) `B``_BIN(base, 1, 1) `B``_BIN(heavy, 2, 2)
`define AOU_T1_STIM_FC_PREV(B) \
  `B``_BIN(calm, 0, 0) `B``_BIN(base, 1, 1) `B``_BIN(heavy, 2, 2) `B``_BIN(first, 3, 3)
`define AOU_T1_STIM_FC_POINT(B) \
  `B``_BIN(axi, 0, 0) `B``_BIN(remote, 1, 1) `B``_BIN(fdi_tx, 2, 2) `B``_BIN(fdi_rx, 3, 3) \
  `B``_BIN(all, 4, 4) `B``_IGN(none, 5, 5)
// cg_feat, at every completed activation and every deactivation the bench
// starts (aou_t1_stim_ctl::sample_features()), from the register mirror: the
// DUT features in effect, whatever set them (the seed's draw or the test).
//   cp_event   an activation, or a deactivation by the traffic since the
//              activation: none, local to remote only, remote to local only,
//              both
//   cp_agg     aggregator on no RP, some RPs or every RP
//   cp_split   shortest split length over the RPs and directions: under 16
//              beats, 16 (reset), over 16
//   cp_remote  the kind of remote die (as in cg_stim_draw)
//   cp_early   early response off on every RP, on (bufferable writes) on some,
//              or EARLY_ALWAYS_EN on some
//   cp_qos     ARB_MODE: round-robin, port QoS, AXI QoS, reserved 3
//   cp_map     asymmetric RP mapping off, a permutation, ports merged
//   cp_lp      TX_LP_MODE off, on with threshold 0, 1 to 4, or more
//   cp_idchk   the check of the remote die's response IDs
//              (AXI_SLV_ID_MISMATCH_EN) off on every RP, or on on some
`define AOU_T1_STIM_FC_EVENT(B) \
  `B``_BIN(activate, 0, 0) `B``_BIN(deact_idle, 1, 1) `B``_BIN(deact_l2r, 2, 2) \
  `B``_BIN(deact_r2l, 3, 3) `B``_BIN(deact_both, 4, 4)
`define AOU_T1_STIM_FC_NSOME(B) `B``_BIN(none, 0, 0) `B``_BIN(some, 1, 1) `B``_BIN(all, 2, 2)
`define AOU_T1_STIM_FC_SPLIT(B) `B``_BIN(short, 0, 0) `B``_BIN(b16, 1, 1) `B``_BIN(long, 2, 2)
`define AOU_T1_STIM_FC_EARLY(B) `B``_BIN(off, 0, 0) `B``_BIN(on, 1, 1) `B``_BIN(always_en, 2, 2)
`define AOU_T1_STIM_FC_QOS(B) \
  `B``_BIN(rr, 0, 0) `B``_BIN(port, 1, 1) `B``_BIN(axi, 2, 2) `B``_BIN(rsvd, 3, 3)
`define AOU_T1_STIM_FC_MAP(B) `B``_BIN(off, 0, 0) `B``_BIN(permute, 1, 1) `B``_BIN(merged, 2, 2)
`define AOU_T1_STIM_FC_LP(B) \
  `B``_BIN(off, 0, 0) `B``_BIN(thr0, 1, 1) `B``_BIN(short, 2, 2) `B``_BIN(long, 3, 3)
// cg_static_change, at a deactivation the bench starts, once per kind of static
// configuration that had another value at the activation it ends than at the
// activation before, with no core reset between the two, when traffic the
// value steers has passed since: the RP mapping and the arbitration settings
// need local-to-remote traffic, the splitter and the aggregator (M ports)
// remote-to-local traffic, DEST_RP either. From the register mirror; the
// scoreboard and the checkers of each feature judge that traffic. The arb bin
// needs no contention, and without it the order shows nothing of the settings:
// only the QoS order test (+qos_sessions) judges a change of them, all but the
// timer, which its timer rounds (+qos_timer=mid) change within an activation.
// On a 1-RP build the mapping, DEST_RP and the arbitration steer nothing and are ignored.
`define AOU_T1_STIM_FC_STATIC_CG \
  bins rp_map = {0}; bins dest_rp = {1}; bins arb = {2}; bins split = {3}; bins agg = {4}; \
  ignore_bins one_rp = {(AOU_T1_RP_COUNT > 1) ? -1 : 0, (AOU_T1_RP_COUNT > 1) ? -1 : 1, \
                        (AOU_T1_RP_COUNT > 1) ? -1 : 2};
`define AOU_T1_STIM_FC_MULTI_RP \
  ((AOU_T1_RP_COUNT > 1) ? aou_fc_point::KIND_BIN : aou_fc_point::KIND_IGNORE)
`define AOU_T1_STIM_FC_STATIC_REG \
  p.bin("rp_map", 0, 0, `AOU_T1_STIM_FC_MULTI_RP); \
  p.bin("dest_rp", 1, 1, `AOU_T1_STIM_FC_MULTI_RP); \
  p.bin("arb", 2, 2, `AOU_T1_STIM_FC_MULTI_RP); \
  p.bin("split", 3, 3); p.bin("agg", 4, 4);
// cg_stray_rsp, once per stray AXI response the ID-mismatch test injects
// (aou_id_mismatch_vseq): the side (the local subordinate's B or R on an M
// port, or the remote die's WriteResp or ReadData towards an S port), its kind,
// and the port's traffic when it arrives: none, requests outstanding,
// (M port only) outstanding requests the DUT split into sub-bursts (MAS 3.6),
// or (S port only) requests outstanding with the local manager holding RREADY
// (a ReadData) or BREADY (a WriteResp) low when the stray arrives. A stray
// WriteResp counts there only when it had to wait: its status still read clear
// before BREADY was released (MAS 7.2.2).
// The S side has no splitter, so its split cells are no target; the bench
// holds only the S port's READY that way, so the M port's stalled cells are none.
`define AOU_T1_STRAY_RSP_FC_SIDE(B) `B``_BIN(mgr, 0, 0) `B``_BIN(sub, 1, 1)
`define AOU_T1_STRAY_RSP_FC_KIND(B) `B``_BIN(b, 0, 0) `B``_BIN(r, 1, 1)
`define AOU_T1_STRAY_RSP_FC_CTX(B) \
  `B``_BIN(idle, 0, 0) `B``_BIN(inflight, 1, 1) `B``_BIN(inflight_split, 2, 2) \
  `B``_BIN(inflight_stalled, 3, 3)
`define AOU_T1_STRAY_RSP_FC_X(B) `B``_XIGN("sub,*,inflight_split") \
  `B``_XIGN("mgr,*,inflight_stalled")
