// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins table of aou_t1_mo_chk's covergroup (aou_fc_macros.svh): remote
// requests of one RP and kind in service at the M port after each request's
// first AR/AW handshake, against the depth of that RP's pending-ID table
// (AOU_T1_M_MO_CNT): one, below half, from half, and full (aou_t1_mo_occ()).
// Every RP has tables of its own, so the occupancy is crossed with the RP too.
`define AOU_T1_MO_FC_DIR(B) `B``_BIN(wr, 0, 0) `B``_BIN(rd, 1, 1)
`define AOU_T1_MO_FC_RP(B) `B``_VALS(rp, 0, 3)
`define AOU_T1_MO_FC_OCC(B) \
  `B``_BIN(one, 0, 0) `B``_BIN(below_half, 1, 1) `B``_BIN(from_half, 2, 2) \
  `B``_BIN(full, 3, 3)
// Which limit was reached, counted only on a build where every RP and
// direction has its own (AOU_MO_CNT_ALT; aou_t1_mo_own()). Shared by cg_mo
// (M ports) and cg_rp_map_hold (S ports).
`define AOU_T1_MO_FC_OWN(B) \
  `B``_BIN(rp0_wr, 0, 0) `B``_BIN(rp0_rd, 1, 1) `B``_BIN(rp1_wr, 2, 2) \
  `B``_BIN(rp1_rd, 3, 3) `B``_BIN(rp2_wr, 4, 4) `B``_BIN(rp2_rd, 5, 5) \
  `B``_BIN(rp3_wr, 6, 6) `B``_BIN(rp3_rd, 7, 7)

// The occupancy bin of n requests against limit lim; -1 above it (FEAT-R22).
function automatic int aou_t1_mo_occ(int unsigned n, int unsigned lim);
  return (n > lim) ? -1 : (n == lim) ? 3 : (n >= lim / 2) ? 2 : (n > 1) ? 1 : 0;
endfunction

// The AOU_T1_MO_FC_OWN bin of a limit reached, -1 for no sample.
function automatic int aou_t1_mo_own(int unsigned r, int d, bit reached);
  return (AOU_T1_MO_OWN && reached) ? int'(2 * r) + d : -1;
endfunction
