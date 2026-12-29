// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of aou_t1_rp_map_chk (aou_fc_macros.svh).
// cg_rp_map_req, one sample per WriteReq/ReadReq the DUT sends: its direction,
// the local port it came from, the TX lane it went on, and how the port was
// routed (mapping disabled; enabled, alone on its own lane; alone on another
// port's lane; merged with other ports).
`define AOU_T1_RPMAP_FC_DIR(B) `B``_BIN(wr, 0, 0) `B``_BIN(rd, 1, 1)
`define AOU_T1_RPMAP_FC_PORT(B) `B``_VALS(port, 0, 3)
`define AOU_T1_RPMAP_FC_LANE(B) `B``_VALS(lane, 0, 3)
`define AOU_T1_RPMAP_FC_ROUTE(B) \
  `B``_BIN(disabled, 0, 0) `B``_BIN(own_lane, 1, 1) `B``_BIN(moved, 2, 2) `B``_BIN(merged, 3, 3)
// cg_rp_map_cfg, one sample per mapping that carried a request (the first
// request after it was programmed or the link was activated again):
// - shape: disabled (with the lane selects at reset or not), enabled as the
//   identity, singletons only with some moved, one merge group of 2, 3 or 4
//   ports, two groups of 2 (MAS 3.10.4);
// - the DUT's RP count against the remote die's (r<DUT>p<remote>);
// - whether a merge group mixes AXI data widths, and whether a port sends on a
//   lane whose own port is narrower (MAS 3.10.4 "Data width");
// - the remote die's width on the RPs the DUT's lanes in use send to, against
//   the widest port on each lane: all as wide, some narrower, some wider, or
//   both (every pairing is legal; the width converters handle it).
`define AOU_T1_RPMAP_FC_SHAPE(B) \
  `B``_BIN(off_reset, 0, 0) `B``_BIN(off_sel, 1, 1) `B``_BIN(identity, 2, 2) \
  `B``_BIN(moved, 3, 3) `B``_BIN(pair, 4, 4) `B``_BIN(triple, 5, 5) `B``_BIN(quad, 6, 6) \
  `B``_BIN(two_pairs, 7, 7)
`define AOU_T1_RPMAP_FC_PAIR(B) \
  `B``_BIN(r2p1, 21, 21) `B``_BIN(r2p2, 22, 22) `B``_BIN(r2p3, 23, 23) `B``_BIN(r2p4, 24, 24) \
  `B``_BIN(r3p1, 31, 31) `B``_BIN(r3p2, 32, 32) `B``_BIN(r3p3, 33, 33) `B``_BIN(r3p4, 34, 34) \
  `B``_BIN(r4p1, 41, 41) `B``_BIN(r4p2, 42, 42) `B``_BIN(r4p3, 43, 43) `B``_BIN(r4p4, 44, 44)
`define AOU_T1_RPMAP_FC_MERGE(B) `B``_BIN(none, 0, 0) `B``_BIN(merged, 1, 1)
`define AOU_T1_RPMAP_FC_WIDTH(B) \
  `B``_IGN(no_group, 0, 0) `B``_BIN(same_width, 1, 1) `B``_BIN(mixed_width, 2, 2)
`define AOU_T1_RPMAP_FC_WIDE(B) `B``_IGN(no, 0, 0) `B``_BIN(wider_port_on_lane, 1, 1)
`define AOU_T1_RPMAP_FC_REMOTE(B) \
  `B``_BIN(remote_matched, 0, 0) `B``_BIN(remote_narrower, 1, 1) `B``_BIN(remote_wider, 2, 2) \
  `B``_BIN(remote_both, 3, 3)
// cg_rp_map_dest, once per mapping and activation, when every TX lane of the
// build has carried a request the DUT sent: the DEST_RP permutation in effect,
// as the remote RP of lane 0, 1, ... (r4_1032: lane 0 sends to remote RP 1,
// lane 1 to RP 0, lane 2 to RP 3, lane 3 to RP 2). Every permutation of the
// build's RPs over its lanes is a valid DEST_RP (MAS 3.10.1: the lanes in use
// need unique values); the value is 256 x RP_COUNT plus RPn_DEST at bits
// 2n+1:2n. A mapping that names a remote RP at or above the build's RP_COUNT
// (valid against a wider remote die) is no permutation and falls outside the
// bins; one with merged ports leaves lanes idle and is not sampled.
`define AOU_T1_RPMAP_FC_PERM(B) \
  `B``_BIN(r2_01, 516, 516) `B``_BIN(r2_10, 513, 513) `B``_BIN(r3_012, 804, 804) \
  `B``_BIN(r3_021, 792, 792) `B``_BIN(r3_102, 801, 801) `B``_BIN(r3_120, 777, 777) \
  `B``_BIN(r3_201, 786, 786) `B``_BIN(r3_210, 774, 774) `B``_BIN(r4_0123, 1252, 1252) \
  `B``_BIN(r4_0132, 1204, 1204) `B``_BIN(r4_0213, 1240, 1240) `B``_BIN(r4_0231, 1144, 1144) \
  `B``_BIN(r4_0312, 1180, 1180) `B``_BIN(r4_0321, 1132, 1132) `B``_BIN(r4_1023, 1249, 1249) \
  `B``_BIN(r4_1032, 1201, 1201) `B``_BIN(r4_1203, 1225, 1225) `B``_BIN(r4_1230, 1081, 1081) \
  `B``_BIN(r4_1302, 1165, 1165) `B``_BIN(r4_1320, 1069, 1069) `B``_BIN(r4_2013, 1234, 1234) \
  `B``_BIN(r4_2031, 1138, 1138) `B``_BIN(r4_2103, 1222, 1222) `B``_BIN(r4_2130, 1078, 1078) \
  `B``_BIN(r4_2301, 1102, 1102) `B``_BIN(r4_2310, 1054, 1054) `B``_BIN(r4_3012, 1171, 1171) \
  `B``_BIN(r4_3021, 1123, 1123) `B``_BIN(r4_3102, 1159, 1159) `B``_BIN(r4_3120, 1063, 1063) \
  `B``_BIN(r4_3201, 1099, 1099) `B``_BIN(r4_3210, 1051, 1051)
// cg_rp_map_wdata, one sample per 128-byte half of a flit in which the DUT
// starts a WriteData longer than the own width of the lane it is on (a wider
// port's write on a narrower port's lane, MAS 3.10.4 "Data width"): alone, or
// with WriteData of other RPs starting in the same half. On a 128-byte FDI
// with several RPs the TX core sends WriteData of several RPs per cycle and
// sizes that for the lanes' own widths (MAS 3.2), so the second bin is the
// long message taking part in it.
`define AOU_T1_RPMAP_FC_WIDE_HALF(B) `B``_BIN(alone, 0, 0) `B``_BIN(with_other_rps, 1, 1)
// cg_rp_map_hold, one sample each time a merged port starts to hold a request
// (AWVALID or ARVALID high with ready low) while its ID remap table is full
// (MAS 3.10.5): as many distinct IDs outstanding as the table has entries
// (RPn_S_WR_MO_CNT, RPn_S_RD_MO_CNT), or as many requests outstanding of the
// ID held. A hold with room in the table is not sampled.
`define AOU_T1_RPMAP_FC_FULL(B) `B``_BIN(ids_full, 0, 0) `B``_BIN(one_id_full, 1, 1)
