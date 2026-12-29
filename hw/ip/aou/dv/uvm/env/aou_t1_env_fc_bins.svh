// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of the env checkers' covergroups (aou_fc_macros.svh).
// aou_t1_env: env.cg_phy, each PHY that carried flits both ways in a test, by
// the build's PHY count, the PHY and its FDI beat bytes. A single-PHY build
// has only PHY 0; a two-PHY build pairs 32/64 or 64/128 bytes, PHY 0 the
// narrower (FDI_CFG_TP_32B_64B, FDI_CFG_TP_64B_128B), and no 256-byte PHY.
`define AOU_T1_PHY_FC_NPHY(B) `B``_BIN(one, 1, 1) `B``_BIN(two, 2, 2)
`define AOU_T1_PHY_FC_PHY(B) `B``_BIN(phy0, 0, 0) `B``_BIN(phy1, 1, 1)
`define AOU_T1_PHY_FC_BYTES(B) \
  `B``_BIN(b32, 32, 32) `B``_BIN(b64, 64, 64) `B``_BIN(b128, 128, 128) `B``_BIN(b256, 256, 256)
`define AOU_T1_PHY_FC_X_PHY(B) \
  `B``_XIGN("one,phy1,*") `B``_XIGN("two,*,b256") `B``_XIGN("two,phy0,b128") \
  `B``_XIGN("two,phy1,b32")
// aou_t1_crd_flow_chk: an RP held work of a class with no credit for it
// (starved), and an RP with credit and work of the class while another RP was
// starved.
`define AOU_T1_CRD_FC_CLS(B) `B``_VALS(c, 0, 4)
`define AOU_T1_CRD_FC_EV(B) `B``_BIN(starved, 0, 0) `B``_BIN(eligible_beside_starved, 1, 1)
// aou_t1_crd_flow_chk, waits on partial credit: an RP held work of a class with
// some credit for it, but less than the smallest message of the class
// (partial_wait), and the DUT then sent that class on the RP (resumed: the
// rest of the credit had arrived). A WriteResp is one granule, so it has no
// partial credit.
`define AOU_T1_CRD_FC_PART_CLS(B) `B``_VALS(c, 0, 3) `B``_IGN(wresp, 4, 4)
`define AOU_T1_CRD_FC_PART(B) `B``_BIN(partial_wait, 0, 0) `B``_BIN(resumed, 1, 1)
// aou_t1_crd_flow_chk, class independence: the DUT sent a message of one class
// (cp_flow) while some RP had had work of another class (cp_held) waiting
// without credit for at least crd_block_cycles. A class beside itself is
// env.cg_crd's eligible_beside_starved.
`define AOU_T1_CRD_FC_X_CLS(B) \
  `B``_XIGN("c[0],c[0]") `B``_XIGN("c[1],c[1]") `B``_XIGN("c[2],c[2]") `B``_XIGN("c[3],c[3]") \
  `B``_XIGN("c[4],c[4]")
// aou_t1_dbg_fifo_chk: a read and a pop of an RP's empty debug FIFO, and the
// next error read back as the head after a pop of the empty FIFO.
`define AOU_T1_DBG_FC_EMPTY(B) \
  `B``_BIN(read_empty, 0, 0) `B``_BIN(pop_empty, 1, 1) `B``_BIN(head_after_empty_pop, 2, 2)
// aou_t1_early_tbl_chk: the early table filled (an AW held), and a held AW
// was accepted once an entry was freed; and a local read that overlapped a
// write answered early and not yet landed at the remote die, whose data the
// scoreboard did not compare (the DUT does not order such a read behind the
// write).
`define AOU_T1_EARLY_FC_EV(B) \
  `B``_BIN(full_stall, 0, 0) `B``_BIN(stall_resumed, 1, 1) `B``_BIN(rd_data_unchecked, 2, 2)
// aou_t1_early_tbl_chk: an S port with the subordinate ID check on whose AR or
// AW waited with the port's limit of requests outstanding, and one that had one
// or two writes more than the limit outstanding (early response off: their
// responses wait in the register slice behind the ID check).
`define AOU_T1_S_LIMIT_FC_EV(B) \
  `B``_BIN(ar_held, 0, 0) `B``_BIN(aw_held, 1, 1) `B``_BIN(wr_in_slice, 2, 2)
// aou_t1_dbg_fifo_chk: entries free in an RP's debug FIFO when a B and an R
// error enter it in one cycle (MAS 7.2.4: both are pushed, the first four
// entries are kept): both fit, one is lost, or both are.
`define AOU_T1_DBG_FC_PAIR(B) \
  `B``_BIN(full, 0, 0) `B``_BIN(one_free, 1, 1) `B``_BIN(both_fit, 2, 4)
// aou_t1_crd_rr_chk: RPs owed credit when a test opened a credit-return window
// (each owed RP must get a header credit back in it). With fewer than two the
// grants have no order to record, so that is no target.
`define AOU_T1_RR_FC_OWED(B) `B``_IGN(under_two, 0, 1) `B``_VALS(rps, 2, 4)
// aou_t1_crd_rr_chk: the order of a window's header MsgCredits over the owed
// RPs: each owed RP once, in turn (in_turn), an owed RP granted twice before
// all were served (twice), or a grant for an RP owed nothing (unowed). AoU
// v0.8 (Resource Planes Support, implementation note) makes the priority of
// credit grants implementation defined, so all three are legal; this DUT
// grants round robin (MAS 3.9), so twice and unowed are tagged rtl-limit:
// reported apart. A hit on twice shows the RTL changed; a hit on unowed shows
// either that or credit the DUT still owed that the bench's estimate of what
// is owed missed (aou_t1_crd_rr_chk header).
`define AOU_T1_RR_FC_ORDER(B) `B``_BIN(in_turn, 0, 0) `B``_BIN(twice, 1, 1) `B``_BIN(unowed, 2, 2)
`define AOU_T1_RR_FC_ORDER_TAG(B) `B``_TAG("twice", "rtl-limit") `B``_TAG("unowed", "rtl-limit")
// aou_t1_wdt_chk: write-watchdog expiries (early response off/on, the
// threshold's class, masked, per RP, again after a software or hard reset),
// an AW restarting the count just before the threshold (aw_restart_edge: in
// the cycle that would have expired), a W1C with the RP still hung and
// WDT_EN set, the mask cleared with a status set, two or more RPs set at once;
// a remote die's write response that leaves writes outstanding restarting the
// count up to 3 cycles before the threshold (b_restart_near), in the cycle
// that would have expired (b_restart_edge), or arriving up to 4 cycles after
// an expiry (b_after_expiry); an expiry with the early-response table full and
// an AW waiting behind it (expiry_aw_waiting).
`define AOU_T1_WDT_FC_EV(B) \
  `B``_BIN(expiry_early_off, 0, 0) `B``_BIN(expiry_early_on, 1, 1) \
  `B``_BIN(expiry_thr_zero, 2, 2) `B``_BIN(expiry_thr_small, 3, 3) \
  `B``_BIN(expiry_thr_large, 4, 4) `B``_BIN(expiry_masked, 5, 5) \
  `B``_BIN(aw_restart_near, 6, 6) `B``_BIN(aw_restart_edge, 7, 7) \
  `B``_BIN(w1c_while_hung, 8, 8) `B``_BIN(unmask_while_set, 9, 9) \
  `B``_BIN(multi_rp_set, 10, 10) `B``_BIN(re_expiry_after_sw, 11, 11) \
  `B``_BIN(re_expiry_after_hard, 12, 12) `B``_VALS(expiry_rp, 13, 16) \
  `B``_BIN(b_restart_near, 17, 17) `B``_BIN(b_restart_edge, 18, 18) \
  `B``_BIN(b_after_expiry, 19, 19) `B``_BIN(expiry_aw_waiting, 20, 20)
// aou_t1_status: what the DUT did with an injected DeactivateAck in ENABLED,
// which no compliant peer sends, before the test's recovery: not flagged (0)
// or flagged as an error (1). Nothing is judged from it (the DUT owes only the
// documented recovery); one DUT shows one outcome, so the target is that the
// case was observed; the log names which.
`define AOU_T1_STRAY_FC_OUTCOME(B) `B``_BIN(observed, 0, 1)
// aou_t1_status: each reset, core (I_RESETN, or AOU_SW_RESET, which never lands
// in a handshake: software's LinkReset sequence takes the link down first, so
// the bench samples it as outside one) or I_PRESETN alone, by the activation
// handshake it landed in, from the remote die's view: the DUT's ActivateReq
// received and not yet answered (dut_req), the remote
// die's ActivateReq sent and the DUT's ActivateAck not yet received
// (remote_req), or both. A reset outside a handshake is no target here
// (env.cg_link_event counts resets by activation state), nor is both: the
// DUT, activating itself, answers the remote die's ActivateReq within a few
// cycles, before software's reset path (which quiesces APB first) can land.
// The same inside a deactivation, a DeactivateReq crossed and its
// DeactivateAck not back: the DUT's Req received and not answered (dut_dreq),
// or the remote die's sent with the DUT's Ack not yet received (remote_dreq).
// Both unanswered is no target either: the reset test holds one at a time.
`define AOU_T1_RST_FC_KIND(B) `B``_BIN(core, 0, 0) `B``_BIN(apb, 1, 1)
`define AOU_T1_RST_FC_HS(B) \
  `B``_IGN(none, 0, 0) `B``_BIN(remote_req, 1, 1) `B``_BIN(dut_req, 2, 2) `B``_IGN(both, 3, 3) \
  `B``_BIN(remote_dreq, 5, 5) `B``_BIN(dut_dreq, 6, 6) `B``_IGN(both_dreq, 7, 7)
// aou_t1_force_deact_chk: each DEACTIVATE_FORCE write that owes a DeactivateReq,
// by the DUT's activation state at the write (ENABLED, or DEACTIVATE after the
// remote die's DeactivateReq) and whether a request a local manager handed to
// the DUT at an S port was still unanswered (the deactivation is held up).
`define AOU_T1_FORCE_FC_STATE(B) `B``_BIN(enabled, 0, 0) `B``_BIN(deactivate, 1, 1)
`define AOU_T1_FORCE_FC_OUT(B) `B``_BIN(none, 0, 0) `B``_BIN(outstanding, 1, 1)
// The request class whose credit runs out when the deactivation-control test
// stalls the deactivation (aou_cred_class_e): the remote die's downstream
// never drains, so the first requests wait unanswered in its buffer and the
// rest wait in the DUT for credit of the class. In a WriteData stall those
// writes hold back their WriteReqs too: the RTL sends a WriteReq only with
// credit for its first WriteData (taken from the RTL). Stalls on response
// credit (ReadData, WriteResp) are not built. A force with no stall set up is
// no target here (cp_state and cp_out count it).
`define AOU_T1_FORCE_FC_CLS(B) \
  `B``_BIN(wreq, 0, 0) `B``_BIN(rreq, 1, 1) `B``_BIN(wdata, 2, 2) `B``_IGN(no_stall, 5, 5)
// In DEACTIVATE with nothing outstanding at the S ports, only software's
// DEACTIVATE_START and the quiet window stand before the DUT's DeactivateReq:
// the deactivation is not stuck, so the force is no target there. (A write
// answered early can still wait in the DUT with its S port idle; the stalled
// deactivation keeps early write response off for its write classes, so its
// stuck cases count as outstanding.)
`define AOU_T1_FORCE_FC_X_IDLE(B) `B``_XIGN("deactivate,none")
// aou_t1_sw_reset_chk: each AOU_SW_RESET as it takes effect, by where the FDI
// link stood. own_request: the DUT's bring-up controller reports LinkError and
// the D2D Adapter has not reported the link down (the LinkError was the DUT's
// or software's request, and the Adapter may stay Active for a long time,
// UCIe r3.0 Table 10-3 lp_linkerror). adapter_linkerror, adapter_reset: the
// controller reports LinkError and the Adapter is in LinkError, or already
// back in Reset (the order the MAS describes, 7.3.6). not_linkerror: any other
// state of the controller, as after a LinkReset or Disabled.
`define AOU_T1_SWRST_FC_LINK(B) \
  `B``_BIN(own_request, 0, 0) `B``_BIN(adapter_linkerror, 1, 1) \
  `B``_BIN(adapter_reset, 2, 2) `B``_BIN(not_linkerror, 3, 3)
// Where the Adapter's RX stream stood in the flit it was delivering: before
// its first beat (flit_start, also with no flit under way), inside its first
// 128 B half, between the halves, inside the second half. A 128 B FDI has
// only the first and third, a 256 B FDI only the first.
`define AOU_T1_SWRST_FC_POS(B) \
  `B``_BIN(flit_start, 0, 0) `B``_BIN(first_half, 1, 1) `B``_BIN(between_halves, 2, 2) \
  `B``_BIN(second_half, 3, 3)
// The Adapter delivers nothing once it has reported the link down, so only a
// reset under own_request can find a flit part-way; a reset outside LinkError
// on a link still up is not something software does (MAS 7.3.6).
`define AOU_T1_SWRST_FC_X_POS(B) \
  `B``_XIGN("adapter_linkerror|adapter_reset|not_linkerror,first_half|between_halves|second_half")
// aou_t1_tr_done_chk: every AOU_INIT read the checker judges, by the phase of
// the link, what was pending, and the bit read. The target is a deactivation
// under way (DEACTIVATE_START written, or a DeactivateReq sent either way),
// where software polls the bits (MAS 7.3.6); a read in ENABLED with no
// deactivation asked, or in another state, is no target. SLV_TR_COMPLETE: a
// request the DUT sent unanswered for more than the checker's slack (pending).
// MST_TR_COMPLETE: a burst out at a manager port (m_port), or with the manager
// ports idle a remote request delivered and unanswered (unanswered); unknown
// once the checker has stood its manager-side counts down (no target).
`define AOU_T1_TRD_FC_STATE(B) \
  `B``_IGN(enabled, 0, 0) `B``_BIN(deactivating, 1, 1) `B``_IGN(other, 2, 2)
`define AOU_T1_TRD_FC_SLV(B) `B``_BIN(none, 0, 0) `B``_BIN(pending, 1, 1)
`define AOU_T1_TRD_FC_MST(B) \
  `B``_BIN(none, 0, 0) `B``_BIN(m_port, 1, 1) `B``_BIN(unanswered, 2, 2) `B``_IGN(unknown, 3, 3)
`define AOU_T1_TRD_FC_VAL(B) `B``_BIN(zero, 0, 0) `B``_BIN(one, 1, 1)
// A 1 read with a request pending is what REG-R16 (SLV) and REG-R18 (a
// manager-port burst out) report. With only a delivered remote request
// unanswered, a 1 may be right (the DUT may count a response once its TX path
// holds it); REG-R19 judges it later, so the cell is no target. A 0 with
// nothing pending past the slack is a request still on its way, no target
// either.
`define AOU_T1_TRD_FC_X_SLV(B) `B``_XILL("*,pending,one", "") `B``_XIGN("*,none,zero")
// A 0 with a remote request delivered and unanswered and the manager ports
// idle: before the request's manager-port burst starts, or after it has
// finished while the DUT still owes the remote die its response.
`define AOU_T1_TRD_FC_X_MST(B) \
  `B``_XILL("*,m_port,one", "") `B``_XIGN("*,unanswered,one") `B``_XIGN("*,none,zero")
// aou_t1_tr_done_chk: each AOU_INIT read in DISABLED that shows
// INT_ACTIVATE_START raised, in this stay in DISABLED, for a request without a
// response (MAS 7.3.5; REG-R24): requests the DUT accepted and has not sent, both
// kinds, or only requests it sent. Only a forced deactivation or a link loss leaves a
// sent one. In the last bin no request is left to send, but write data or a response
// the DUT still holds may have raised the interrupt as well.
`define AOU_T1_TRD_FC_OWED(B) \
  `B``_BIN(unsent, 0, 0) `B``_BIN(both, 1, 1) `B``_BIN(sent, 2, 2)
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
// aou_t1_irq_chk, at each read of LP_LINKRESET that shows an Ack or MsgCredit
// time-out status bit newly set (clear at the previous read): the source, the
// time-out value (ACK_TIME_OUT_VALUE or MSGCREDIT_TIME_OUT_VALUE, read with
// it; 4 is the reset value): 0, 1, 2 and 4 set each bit of the field once,
// and 3, 5-7 are not targets (value 7 alone is 2^25 cycles); and whether the
// source's INT_REQ_LINKRESET mask bit was set.
`define AOU_T1_TMO_FC_SRC(B) \
  `B``_BIN(act_ack, 0, 0) `B``_BIN(deact_ack, 1, 1) `B``_BIN(msgcredit, 2, 2)
`define AOU_T1_TMO_FC_VAL(B) \
  `B``_VALS(v, 0, 2) `B``_IGN(v3, 3, 3) `B``_BIN(v4, 4, 4) `B``_IGN(v5_7, 5, 7)
`define AOU_T1_TMO_FC_MASK(B) `B``_BIN(unmasked, 0, 0) `B``_BIN(masked, 1, 1)
// aou_t1_irq_chk, at each read of LP_LINKRESET that shows INVALID_ACTMSG_ERR
// set: its INT_REQ_LINKRESET_INVALID_ACTMSG_MASK bit (from the writes to
// AOU_INTERRUPT_MASK) and INT_REQ_LINKRESET in the cycle the register was
// sampled. Unmasked with the pin high, and masked with the pin low (the mask
// keeps the interrupt low, MAS 7.2.3); masked with the pin high (another
// LinkReset cause unmasked) is no target, and unmasked with the pin low is a
// REG-R12 failure.
`define AOU_T1_ACTMSG_FC_IRQ(B) \
  `B``_IGN(m0p0, 0, 0) `B``_BIN(unmasked, 1, 1) `B``_BIN(masked, 2, 2) `B``_IGN(m1p1, 3, 3)
