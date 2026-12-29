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
// its last credited message) against the window W = 2^(v+3): within 64 cycles of
// the window's end (gap <= W + 64), up to four windows (W + 64 < gap <= 4W), or
// longer (the TX path was already quiet when software asked, MAS 7.1). Shorter
// than the window is no bin: a T1-L46 error, unless the window had passed
// before the last responses.
`define AOU_T1_LINK_FC_TOV(B) `B``_VALS(v, 0, 7)
`define AOU_T1_LINK_FC_QUIET(B) \
  `B``_BIN(at_window, 0, 0) `B``_BIN(late, 1, 1) `B``_BIN(long_quiet, 2, 2)
// "late" is empty by arithmetic for v = 0 and v = 1: it needs W + 64 < gap <=
// 4W, so 3W > 64, W > 21.3, and W is 8 for v = 0 and 16 for v = 1 (4W = 32 and
// 64, both at most W + 64 = 72 and 80). From v = 2 (W = 32: 96 < gap <= 128) on
// the cell has room. Those two cells are ignored: they can't mean anything.
`define AOU_T1_LINK_FC_X_QUIET(B) `B``_XIGN("v[0]|v[1],late")
// env.cg_deact_race, the DUT's DeactivateReq decision against a request at an
// S port (MAS 7.3.3: a request accepted after the DEACTIVATE_START write holds
// the DeactivateReq back). The DUT may decide its DeactivateReq in the first
// cycle every condition it waits for holds: DEACTIVATE_START set, its own
// requests all answered and the quiet window over (MAS 7.1, 7.3.3). Seen from
// the ports, that cycle follows the B or last R that leaves every S port with
// nothing outstanding (and no write outstanding behind an early response),
// while DEACTIVATE_START has been written, the window has passed since the
// DUT's last credited message and the DUT has sent no DeactivateReq yet. From
// that cycle the next AW or AR handshake on any S port is sampled by how many
// cycles later it came: in that very cycle (the decision cycle: the request
// must hold the DeactivateReq back; a DUT that sends the DeactivateReq anyway
// can lose track of the request's credit across the reactivation),
// the cycle after (the request comes after the decision and waits for the next
// activation, MAS 7.3.1), 2-3 cycles or later; or no request before the
// DeactivateReq (none).
`define AOU_T1_LINK_FC_RACE(B) \
  `B``_BIN(none, -1, -1) `B``_BIN(decision, 0, 0) `B``_BIN(next, 1, 1) \
  `B``_BIN(near, 2, 3) `B``_BIN(later, 4, 32'h7fff_ffff)
// env.cg_link_event, at each link event: the FDI link entering Retrain,
// LinkError, L1, or LinkReset or Disabled (linkdown), as pl_state_sts shows
// it, and each core reset (I_RESETN or AOU_SW_RESET); with the activation state
// (the remote die's, which follows the DUT's handshake) and whether the DUT's S
// ports (requests the DUT took from local managers) and M ports (remote
// requests the DUT issued) had a transaction outstanding.
`define AOU_T1_LINK_FC_EVENT(B) \
  `B``_BIN(retrain, 0, 0) `B``_BIN(linkerror, 1, 1) `B``_BIN(l1, 2, 2) \
  `B``_BIN(linkdown, 3, 3) `B``_BIN(core_reset, 4, 4)
`define AOU_T1_LINK_FC_ACT(B) \
  `B``_BIN(disabled, 0, 0) `B``_BIN(activate, 1, 1) `B``_BIN(enabled, 2, 2) \
  `B``_BIN(deactivate, 3, 3) `B``_BIN(error, 4, 4)
// ERROR is AoU v0.8's non-orderly shutdown, which the RTL doesn't implement yet.
`define AOU_T1_LINK_FC_ACT_TAG(B) `B``_TAG("error", "v0.8")
`define AOU_T1_LINK_FC_X_ACT_TAG(B) `B``_TAG("*,error", "v0.8")
`define AOU_T1_LINK_FC_OUT(B) \
  `B``_BIN(none, 0, 0) `B``_BIN(s_only, 1, 1) `B``_BIN(m_only, 2, 2) `B``_BIN(s_and_m, 3, 3)
// L1 is entered only from DISABLED with nothing outstanding: MAS 7.3.6
// documents PM entry only after software has deactivated AoU and both
// SLV_TR_COMPLETE and MST_TR_COMPLETE are set, and the project takes that as
// its rule, with no exceptions. L1 in ACTIVATE, ENABLED or DEACTIVATE, or with
// a transaction outstanding, is outside it, so those cells are ignored.
`define AOU_T1_LINK_FC_X_ACT_L1(B) `B``_XIGN("l1,activate|enabled|deactivate")
`define AOU_T1_LINK_FC_X_OUT_L1(B) `B``_XIGN("l1,s_only|m_only|s_and_m")
