// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of aou_lsm_cov's covergroups (aou_fc_macros.svh), shared by the
// covergroups and the service. A transition is prev * 16 + cur.
`define AOU_LSM_FC_TR(B, n, a, b) `B``_BIN(n, int'(a) * 16 + int'(b), int'(a) * 16 + int'(b))
// A transition that is no target. Active straight to Reset is one: the UCIe
// r3.0 FDI state machine (§10.2.6, Figure 10-19) reaches Reset from
// LinkReset, Disabled, LinkError or L2 (§10.3.3.1), never directly from
// Active. Only a hard reset without warning while Active gets there; that is
// no normal scenario to cover, and resets in traffic stay covered through
// LinkReset and Disabled.
`define AOU_LSM_FC_TR_IGN(B, n, a, b) `B``_IGN(n, int'(a) * 16 + int'(b), int'(a) * 16 + int'(b))
`define AOU_LSM_FC_LINK_TR(B) \
  `AOU_LSM_FC_TR(B, reset_active, LSM_RESET, LSM_ACTIVE) \
  `AOU_LSM_FC_TR(B, active_retrain, LSM_ACTIVE, LSM_RETRAIN) \
  `AOU_LSM_FC_TR(B, retrain_active, LSM_RETRAIN, LSM_ACTIVE) \
  `AOU_LSM_FC_TR(B, active_linkerror, LSM_ACTIVE, LSM_LINKERROR) \
  `AOU_LSM_FC_TR(B, retrain_linkerror, LSM_RETRAIN, LSM_LINKERROR) \
  `AOU_LSM_FC_TR(B, linkerror_reset, LSM_LINKERROR, LSM_RESET) \
  `AOU_LSM_FC_TR(B, active_l1, LSM_ACTIVE, LSM_L1) \
  `AOU_LSM_FC_TR(B, l1_retrain, LSM_L1, LSM_RETRAIN) \
  `AOU_LSM_FC_TR_IGN(B, active_reset, LSM_ACTIVE, LSM_RESET) \
  `AOU_LSM_FC_TR(B, active_linkreset, LSM_ACTIVE, LSM_LINKRESET) \
  `AOU_LSM_FC_TR(B, linkreset_reset, LSM_LINKRESET, LSM_RESET) \
  `AOU_LSM_FC_TR(B, linkreset_disabled, LSM_LINKRESET, LSM_DISABLED) \
  `AOU_LSM_FC_TR(B, active_disabled, LSM_ACTIVE, LSM_DISABLED) \
  `AOU_LSM_FC_TR(B, disabled_reset, LSM_DISABLED, LSM_RESET) \
  `AOU_LSM_FC_TR(B, reset_linkerror, LSM_RESET, LSM_LINKERROR)
`define AOU_LSM_FC_STS(B) \
  `B``_BIN(reset, LSM_RESET, LSM_RESET) `B``_BIN(active, LSM_ACTIVE, LSM_ACTIVE) \
  `B``_BIN(l1, LSM_L1, LSM_L1) `B``_BIN(linkreset, LSM_LINKRESET, LSM_LINKRESET) \
  `B``_BIN(linkerror, LSM_LINKERROR, LSM_LINKERROR) `B``_BIN(disabled, LSM_DISABLED, LSM_DISABLED) \
  `B``_BIN(retrain, LSM_RETRAIN, LSM_RETRAIN)
// The DUT requests NOP, Active and L1 only. Retrain is no request of a
// Protocol Layer outside Raw Format (UCIe r3.0 10.3.3.4, FDI-R47; the
// I_SW_RETRAIN_REQ pin is gone), LinkReset and Disabled are software's on the
// UCIe controller (FDI-M01): the three are ignored, a reserved request is
// FDI-R46's.
`define AOU_LSM_FC_REQ(B) \
  `B``_BIN(nop, LSM_REQ_NOP, LSM_REQ_NOP) `B``_BIN(active, LSM_REQ_ACTIVE, LSM_REQ_ACTIVE) \
  `B``_BIN(l1, LSM_REQ_L1, LSM_REQ_L1) \
  `B``_ILL(reserved, LSM_REQ_RESERVED, LSM_REQ_RESERVED, "") \
  `B``_IGN(retrain, LSM_REQ_RETRAIN, LSM_REQ_RETRAIN) \
  `B``_IGN(linkreset, LSM_REQ_LINKRESET, LSM_REQ_LINKRESET) \
  `B``_IGN(disabled, LSM_REQ_DISABLED, LSM_REQ_DISABLED)
// Status x request pairs UCIe r3.0 Table 10-4 gives a meaning to and the bringup
// model expects (FDI-M01): Reset NOP/Active; Active Active; L1 L1/Active;
// Retrain NOP then Active (the Retrain exit, FDI-R48); LinkError, LinkReset and
// Disabled NOP (the DUT never takes the link down or restarts it: software
// does, on the UCIe controller). Every other pair is ignored, Active/L1 too:
// the DUT has no way to start PM entry (no register or pin asks it to), so it
// requests L1 only after the Adapter reports L1, and PM entry is software's on
// the UCIe controller after a deactivation (MAS 7.3.6).
`define AOU_LSM_FC_X_STS_REQ(B) \
  `B``_XIGN("reset,l1|retrain|linkreset|disabled") \
  `B``_XIGN("active,nop|l1|retrain|linkreset|disabled") \
  `B``_XIGN("l1,nop|retrain|linkreset|disabled") \
  `B``_XIGN("retrain,l1|retrain|linkreset|disabled") \
  `B``_XIGN("linkerror,active|l1|retrain|linkreset|disabled") \
  `B``_XIGN("linkreset,active|l1|retrain|linkreset|disabled") \
  `B``_XIGN("disabled,active|l1|retrain|linkreset|disabled")
// I_SW_LINKERROR_INJECT high in a state that ignores it (integration guide,
// "Supported State Transitions": L1, L1_CLK_WAKE and the wake states, up to the
// Active request). Reset, before a bring-up, is no target.
`define AOU_LSM_FC_INJ_IGN(B) \
  `B``_BIN(l1, BRG_L1, BRG_L1) `B``_BIN(l1_clkwake, BRG_L1_CLK_WAKE, BRG_L1_CLK_WAKE) \
  `B``_BIN(wake_assert, BRG_WAKE_ASSERT, BRG_WAKE_ASSERT) \
  `B``_BIN(wake_waitack, BRG_WAKE_WAIT_ACK, BRG_WAKE_WAIT_ACK) \
  `B``_BIN(req_active, BRG_REQ_ACTIVE, BRG_REQ_ACTIVE) \
  `B``_IGN(reset, BRG_RESET, BRG_WAIT_PRESENCE)
// The corners of the wake handshake (UCIe r3.0 10.2.3.1): a request no longer
// wanted is held for its pl_wake_ack; a new one waits for the previous
// pl_wake_ack to fall; lp_linkerror is high under a status in which the Adapter
// may gate its clocks.
`define AOU_LSM_FC_WAKE(B) \
  `B``_BIN(held_for_ack, BRG_WK_HELD, BRG_WK_HELD) \
  `B``_BIN(waits_for_ack_low, BRG_WK_WAITS, BRG_WK_WAITS) \
  `B``_BIN(linkerror_gated, BRG_WK_LINKERROR, BRG_WK_LINKERROR)
// Every transition the bring-up model can make has a bin. Besides the
// bring-up sequence, its link-loss exits and L1: the Adapter abandoning a
// bring-up or an L1 exit part-way (LinkError from any other state; LinkReset
// or Disabled from any state but LinkError and link-down itself; UCIe r3.0
// §10.3.3), and pl_inband_pres dropping again while the DUT waits for
// pl_wake_ack or has requested Active (back to Reset, UCIe r3.0 10.2.3). L1
// straight to Reset is ignored: the model would take it on pl_state_sts =
// Reset in L1, but UCIe has no such arc (r3.0 §10.2.9 and §10.3.3.1: L1 exits
// through Retrain, and Reset is entered only from LinkReset, Disabled,
// LinkError or L2), so a conforming Adapter never produces it; the code
// coverage of the same transition is excluded in cov_exclude.el.
// WAIT_PRESENCE or L1 straight to LINKDOWN needs LinkReset or Disabled in the
// first clock of that state, under a pl_clk_req raised before the DUT entered
// it and held (UCIe r3.0 §10.2.3.2 rule 7 puts the request before the change;
// the DUT leaves either state on pl_clk_req in the next clock): the remote die
// taking the link down just as it comes up or enters PM (§10.3.3.1 rules 2
// and 3, §10.3.3.8; ucie_lsm_driver::do_abort, early). The L1 is the model's
// own L1 entry, which UCIe r3.0 does not define without a Protocol Layer
// request.
`define AOU_LSM_FC_BRG_TR(B) \
  `AOU_LSM_FC_TR(B, reset_wait, BRG_RESET, BRG_WAIT_PRESENCE) \
  `AOU_LSM_FC_TR(B, wait_reset, BRG_WAIT_PRESENCE, BRG_RESET) \
  `AOU_LSM_FC_TR(B, wait_wake, BRG_WAIT_PRESENCE, BRG_WAKE_ASSERT) \
  `AOU_LSM_FC_TR(B, wake_waitack, BRG_WAKE_ASSERT, BRG_WAKE_WAIT_ACK) \
  `AOU_LSM_FC_TR(B, waitack_req, BRG_WAKE_WAIT_ACK, BRG_REQ_ACTIVE) \
  `AOU_LSM_FC_TR(B, req_active, BRG_REQ_ACTIVE, BRG_ACTIVE) \
  `AOU_LSM_FC_TR(B, active_linkerror, BRG_ACTIVE, BRG_LINKERROR) \
  `AOU_LSM_FC_TR(B, active_retrain, BRG_ACTIVE, BRG_RETRAIN) \
  `AOU_LSM_FC_TR(B, active_l1, BRG_ACTIVE, BRG_L1) \
  `AOU_LSM_FC_TR_IGN(B, active_reset, BRG_ACTIVE, BRG_RESET) \
  `AOU_LSM_FC_TR(B, linkerror_reset, BRG_LINKERROR, BRG_RESET) \
  `AOU_LSM_FC_TR(B, retrain_active, BRG_RETRAIN, BRG_ACTIVE) \
  `AOU_LSM_FC_TR(B, retrain_linkerr, BRG_RETRAIN, BRG_LINKERROR) \
  `AOU_LSM_FC_TR(B, active_linkdown, BRG_ACTIVE, BRG_LINKDOWN) \
  `AOU_LSM_FC_TR(B, linkdown_reset, BRG_LINKDOWN, BRG_RESET) \
  `AOU_LSM_FC_TR(B, l1_clkwake, BRG_L1, BRG_L1_CLK_WAKE) \
  `AOU_LSM_FC_TR(B, l1_wake, BRG_L1, BRG_WAKE_ASSERT) \
  `AOU_LSM_FC_TR(B, clkwake_wake, BRG_L1_CLK_WAKE, BRG_WAKE_ASSERT) \
  `AOU_LSM_FC_TR(B, waitack_reset, BRG_WAKE_WAIT_ACK, BRG_RESET) \
  `AOU_LSM_FC_TR(B, req_reset, BRG_REQ_ACTIVE, BRG_RESET) \
  `AOU_LSM_FC_TR_IGN(B, l1_reset, BRG_L1, BRG_RESET) \
  `AOU_LSM_FC_TR(B, reset_linkerr, BRG_RESET, BRG_LINKERROR) \
  `AOU_LSM_FC_TR(B, wait_linkerr, BRG_WAIT_PRESENCE, BRG_LINKERROR) \
  `AOU_LSM_FC_TR(B, wake_linkerr, BRG_WAKE_ASSERT, BRG_LINKERROR) \
  `AOU_LSM_FC_TR(B, waitack_linkerr, BRG_WAKE_WAIT_ACK, BRG_LINKERROR) \
  `AOU_LSM_FC_TR(B, req_linkerr, BRG_REQ_ACTIVE, BRG_LINKERROR) \
  `AOU_LSM_FC_TR(B, l1_linkerr, BRG_L1, BRG_LINKERROR) \
  `AOU_LSM_FC_TR(B, clkwake_linkerr, BRG_L1_CLK_WAKE, BRG_LINKERROR) \
  `AOU_LSM_FC_TR(B, linkdown_linkerr, BRG_LINKDOWN, BRG_LINKERROR) \
  `AOU_LSM_FC_TR(B, reset_linkdown, BRG_RESET, BRG_LINKDOWN) \
  `AOU_LSM_FC_TR(B, wait_linkdown, BRG_WAIT_PRESENCE, BRG_LINKDOWN) \
  `AOU_LSM_FC_TR(B, wake_linkdown, BRG_WAKE_ASSERT, BRG_LINKDOWN) \
  `AOU_LSM_FC_TR(B, waitack_linkdown, BRG_WAKE_WAIT_ACK, BRG_LINKDOWN) \
  `AOU_LSM_FC_TR(B, req_linkdown, BRG_REQ_ACTIVE, BRG_LINKDOWN) \
  `AOU_LSM_FC_TR(B, retrain_linkdown, BRG_RETRAIN, BRG_LINKDOWN) \
  `AOU_LSM_FC_TR(B, l1_linkdown, BRG_L1, BRG_LINKDOWN) \
  `AOU_LSM_FC_TR(B, clkwake_linkdown, BRG_L1_CLK_WAKE, BRG_LINKDOWN)
