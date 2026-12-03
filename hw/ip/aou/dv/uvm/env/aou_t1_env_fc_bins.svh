// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of the env checkers' covergroups (aou_fc_macros.svh).
// aou_t1_crd_flow_chk: an RP held work of a class with no credit for it
// (starved), and an RP with credit and work of the class while another RP was
// starved.
`define AOU_T1_CRD_FC_CLS(B) `B``_VALS(c, 0, 4)
`define AOU_T1_CRD_FC_EV(B) `B``_BIN(starved, 0, 0) `B``_BIN(eligible_beside_starved, 1, 1)
// aou_t1_early_tbl_chk: the early table filled (an AW held), and a held AW
// was accepted once an entry was freed; and a local read that overlapped a
// write answered early and not yet landed at the remote die, whose data the
// scoreboard did not compare (the DUT does not order such a read behind the
// write).
`define AOU_T1_EARLY_FC_EV(B) \
  `B``_BIN(full_stall, 0, 0) `B``_BIN(stall_resumed, 1, 1) `B``_BIN(rd_data_unchecked, 2, 2)
// aou_t1_crd_rr_chk: RPs owed credit when a test opened a round-robin window.
// With fewer than two there is nothing to order, so that is no target.
`define AOU_T1_RR_FC_OWED(B) `B``_IGN(under_two, 0, 1) `B``_VALS(rps, 2, 4)
// aou_t1_wdt_chk: write-watchdog expiries (early response off/on, the
// threshold's class, masked, per RP, again after a software or hard reset),
// an AW restarting the count just before the threshold (aw_restart_edge: in
// the cycle that would have expired), a W1C with the RP still hung and
// WDT_EN set, the mask cleared with a status set, two or more RPs set at once.
`define AOU_T1_WDT_FC_EV(B) \
  `B``_BIN(expiry_early_off, 0, 0) `B``_BIN(expiry_early_on, 1, 1) \
  `B``_BIN(expiry_thr_zero, 2, 2) `B``_BIN(expiry_thr_small, 3, 3) \
  `B``_BIN(expiry_thr_large, 4, 4) `B``_BIN(expiry_masked, 5, 5) \
  `B``_BIN(aw_restart_near, 6, 6) `B``_BIN(aw_restart_edge, 7, 7) \
  `B``_BIN(w1c_while_hung, 8, 8) `B``_BIN(unmask_while_set, 9, 9) \
  `B``_BIN(multi_rp_set, 10, 10) `B``_BIN(re_expiry_after_sw, 11, 11) \
  `B``_BIN(re_expiry_after_hard, 12, 12) `B``_VALS(expiry_rp, 13, 16)
// aou_t1_status: an injected DeactivateAck in ENABLED, which no compliant peer
// sends, reached one of the accepted endings: ignored (0), flagged as an error
// on arrival while still ENABLED (1), or an error at the next deactivation (2).
// The endings are alternatives and one DUT shows one or two of them, so the
// target is that one was reached; the log names which.
`define AOU_T1_STRAY_FC_OUTCOME(B) `B``_BIN(accepted_ending, 0, 2)
// aou_t1_irq_chk: the interrupt outputs (aou_t1_status::sample() order), and at
// every read of a register holding one of an interrupt's status bits, the
// combination read: status (any of its bits in that register set), mask, pin
// (s<status>m<mask>p<pin>; for INT_REQ_LINKRESET the mask is that of the set
// bits, or of any bit when none is set). A pin high with nothing set in the
// register read is legal only for an interrupt with several RPs' registers
// (another RP's bit), and a set, unmasked bit with the pin low never is; both
// are no target. Write-1-to-clear cases: a clear with nothing pending (pin low,
// unmasked), a clear of a bit a read showed set, and a clear racing a new
// error set on the same edge (the pin rises in the cycle after it, or stays
// high after clearing the only set bit of a one-register interrupt).
`define AOU_T1_IRQ_FC_SRC(B) \
  `B``_BIN(linkreset, 0, 0) `B``_BIN(si0_id, 1, 1) `B``_BIN(mi0_id, 2, 2) \
  `B``_BIN(early_resp, 3, 3) `B``_BIN(act_start, 4, 4) `B``_BIN(deact_start, 5, 5) \
  `B``_BIN(link_down, 6, 6) `B``_BIN(early_wdt, 7, 7)
`define AOU_T1_IRQ_FC_STATE(B) \
  `B``_BIN(s0m0p0, 0, 0) `B``_IGN(s0m0p1, 1, 1) `B``_BIN(s0m1p0, 2, 2) \
  `B``_IGN(s0m1p1, 3, 3) `B``_IGN(s1m0p0, 4, 4) `B``_BIN(s1m0p1, 5, 5) \
  `B``_BIN(s1m1p0, 6, 6) `B``_IGN(s1m1p1, 7, 7)
`define AOU_T1_IRQ_FC_W1C(B) \
  `B``_BIN(clear_none, 0, 0) `B``_BIN(clear_set, 1, 1) `B``_BIN(clear_race, 2, 2)
