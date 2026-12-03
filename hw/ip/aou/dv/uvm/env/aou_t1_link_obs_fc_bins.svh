// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of aou_t1_rx_fifo_chk's link observations (aou_fc_macros.svh).
// env.cg_crdtgrant, per CrdtGrant the DUT sends: the first of an activation
// (the initial advertisement, AoU v0.8 6.4.3) or a later one. AoU v0.8 6.4
// allows credit grants by CrdtGrant at any time; this DUT sends only the
// initial advertisement as a CrdtGrant and returns credit in the header's
// MsgCredit afterwards (MAS 3.9), so "later" is tagged rtl-limit: reported
// apart, and a hit shows the RTL changed.
`define AOU_T1_LINK_FC_GRANT(B) `B``_BIN(first, 0, 0) `B``_BIN(later, 1, 1)
`define AOU_T1_LINK_FC_GRANT_TAG(B) `B``_TAG("later", "rtl-limit")
// env.cg_quiet, per DeactivateReq the DUT sends (not DEACTIVATE_FORCE's):
// DEACTIVATE_TIME_OUT_VALUE v and the DUT's quiet time before it (cycles since
// its last credited message) against the window 2^(v+3): within 64 cycles of
// the window's end, up to four windows, or longer (the TX path was already
// quiet when software asked, MAS 7.1). Shorter than the window is a T1-L46
// error, not a bin.
`define AOU_T1_LINK_FC_TOV(B) `B``_VALS(v, 0, 7)
`define AOU_T1_LINK_FC_QUIET(B) \
  `B``_BIN(at_window, 0, 0) `B``_BIN(late, 1, 1) `B``_BIN(long_quiet, 2, 2)
