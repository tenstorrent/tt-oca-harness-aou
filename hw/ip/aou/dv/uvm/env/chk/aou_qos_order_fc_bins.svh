// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins table of aou_qos_order_chk's covergroup (aou_fc_macros.svh): per
// checked round and message class, the arbitration mode programmed
// (PRIOR_RP_AXI.ARB_MODE, from the register mirror) together with what the
// send order on the FDI showed, counted only when the check passed. The value
// is 4 x mode + outcome, the outcome being the tier order held (0), the lowest
// tier promoted past the starvation timer (1) or round-robin alternation (2).
// A mode only has the outcomes its rounds can show: ARB_MODE 0 and the
// reserved 3 put every RP in one round-robin tier (MAS 3.2.1), so they show
// alternation only; Port QoS shows all three (equal PRIOR gives
// alternation); AXI QoS shows tier order and promotion. AXI QoS among equal
// AxQOS classes would alternate too, but no scenario runs it, so it has no bin.
`define AOU_QOS_ORDER_FC_RESULT(B) \
  `B``_BIN(rr_alternation, 2, 2) \
  `B``_BIN(port_tier_order, 4, 4) `B``_BIN(port_promoted, 5, 5) \
  `B``_BIN(port_alternation, 6, 6) \
  `B``_BIN(axi_tier_order, 8, 8) `B``_BIN(axi_promoted, 9, 9) \
  `B``_BIN(rsvd_alternation, 14, 14)

// Bins table of aou_qos_order_chk's cg_qos_judge: a decision the request order
// on the FDI judged (FEAT-R35, FEAT-R36) in a message class whose judgement
// passed. Rank (FEAT-R35): a request of the higher tier was granted while a
// lower-tier request of another RP, the head of its RP, was at the arbiter
// and could not yet be promoted. "At the arbiter" is shown black-box: a
// request sent no later than the higher one was accepted `margin` or more
// after the lower one could compete, so the higher one's grant came after
// that; and the higher one would have been waiting had the lower one taken
// its place in the send order, so the check was armed. Per tier pair, in Port
// QoS and in AXI QoS. axi_rank_mixed_rp: such a decision where an RP carried
// requests of more than one tier in the round. axi_hp_edge and axi_np_edge:
// the higher request's AxQOS equal to AXI_QOS_TO_HP (or _NP) and the lower
// one's one below it (the tier below High, or Low), with the thresholds
// programmed; *_reset with the reset thresholds (0xA, 0x5).
// Round-robin (FEAT-R36, ARB_MODE 0 or 3): an RP granted while N RPs in all
// had a request waiting, so the others had to be served before its next
// grant; and a grant decided between RP0 and RP1.
// timer_promoted (FEAT-R37, Port or AXI QoS with the starvation timer on): a
// Normal or Low request, High for sure through the timer, was granted while a
// request of another RP, of the same or a higher tier but not yet promotable,
// was at the arbiter as above; had that one gone first, FEAT-R37 would have
// fired.
// merged_*: the same decisions with every port merged onto one lane
// (+qos_merge=1), so made by the merge group's arbiter (MAS 3.10.4), sampled
// instead of the bins above: a rank decision in Port QoS (any tier pair) or
// AXI QoS, a round-robin grant with other ports waiting, and, with the timer
// in play, a request judged not promoted before its count could reach
// TIMER_THRESHOLD or a timer_promoted decision. Only groups of three or four
// ports show a decision (aou_qos_order_vseq).
// lane_*: a decision of the TX core between lanes where one lane of the pair
// carries a merge group (+qos_merge=2, MAS 3.10.4), sampled instead of the
// bins above: a rank decision in Port QoS (lane_port_rank), one of them where
// the source ports' own priorities would not have put the granted request
// first, so the lane's RPx_PRIOR decided (lane_port_by_lane), a rank
// decision in AXI QoS (lane_axi_rank), and with the timer in play any of
// these or a timer_promoted decision (lane_timer). lane_group_promoted: such
// a decision with the timer in play where the waiting request on the merged
// lane, below High in its group on its own, was promoted to High there for
// sure before its lane accepted it, so the group's promotion was shown not
// to carry to the TX core.
`define AOU_QOS_JUDGE_FC_KIND(B) \
  `B``_BIN(port_rank_high_normal, 0, 0) `B``_BIN(port_rank_normal_low, 1, 1) \
  `B``_BIN(port_rank_high_low, 2, 2) \
  `B``_BIN(axi_rank_high_normal, 3, 3) `B``_BIN(axi_rank_normal_low, 4, 4) \
  `B``_BIN(axi_rank_high_low, 5, 5) `B``_BIN(axi_rank_mixed_rp, 6, 6) \
  `B``_BIN(axi_hp_edge, 7, 7) `B``_BIN(axi_np_edge, 8, 8) \
  `B``_BIN(axi_hp_edge_reset, 9, 9) `B``_BIN(axi_np_edge_reset, 10, 10) \
  `B``_BIN(rr_rp0_rp1, 11, 11) `B``_BIN(rr_2rps, 12, 12) `B``_BIN(rr_3rps, 13, 13) \
  `B``_BIN(rr_4rps, 14, 14) `B``_BIN(timer_promoted, 15, 15) \
  `B``_BIN(merged_port_rank, 16, 16) `B``_BIN(merged_axi_rank, 17, 17) \
  `B``_BIN(merged_rr, 18, 18) `B``_BIN(merged_timer, 19, 19) \
  `B``_BIN(lane_port_rank, 20, 20) `B``_BIN(lane_port_by_lane, 21, 21) \
  `B``_BIN(lane_axi_rank, 22, 22) `B``_BIN(lane_group_promoted, 23, 23) \
  `B``_BIN(lane_timer, 24, 24)

// Bins tables of aou_qos_order_chk's cg_qos_timer: the PRIOR_TIMER values in
// effect when FEAT-R35 judged that a request was not promoted early (a
// higher-tier request was granted while a Normal or Low one, shown at the
// arbiter as for cg_qos_judge, could not yet reach TIMER_THRESHOLD). What
// limits the judgement is the wait before the earliest promotion,
// (THRESHOLD - 1) x (RESOLUTION + 1) cycles, which must hold the late High
// burst and the release; the test walks six pairs inside each run, each with
// that wait at 160 cycles or more, and together they reach every target.
// Threshold 0-3 and 64 and above, and resolution 16 and above, are not
// targets: a threshold of 3 or less leaves too short a wait for any
// resolution in the targets, and the larger values only make the wait long
// enough. The timer is judged to within the time from a grant to the FDI;
// that promotion happens at all is FEAT-R12.
`define AOU_QOS_TIMER_FC_THR(B) \
  `B``_IGN(thr_0_3, 0, 3) `B``_BIN(thr_4_7, 4, 7) \
  `B``_BIN(thr_8_15, 8, 15) `B``_BIN(thr_16_31, 16, 31) `B``_BIN(thr_32_63, 32, 63) \
  `B``_IGN(thr_64_up, 64, 65535)
`define AOU_QOS_TIMER_FC_RES(B) \
  `B``_BIN(res_0, 0, 0) `B``_BIN(res_1, 1, 1) `B``_BIN(res_2_3, 2, 3) \
  `B``_BIN(res_4_7, 4, 7) `B``_BIN(res_8_15, 8, 15) `B``_IGN(res_16_up, 16, 65535)
