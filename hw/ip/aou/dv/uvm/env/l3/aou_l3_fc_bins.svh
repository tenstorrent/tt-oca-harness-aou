// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of aou_l3_cov's covergroups (aou_fc_macros.svh), shared by the
// covergroups and the service. Activation transitions are prev * 8 + cur
// (aou_link_state_e), plus 64 when the link was lost under the model
// (LinkReset or link down returns it to DISABLED from any state). The ERROR
// state is v0.8 only.
`define AOU_L3_FC_ACT_TRANS(B) \
  `B``_BIN(disabled_activate, 0 * 8 + 1, 0 * 8 + 1) \
  `B``_BIN(activate_enabled, 1 * 8 + 2, 1 * 8 + 2) \
  `B``_BIN(enabled_deactivate, 2 * 8 + 3, 2 * 8 + 3) \
  `B``_BIN(deactivate_disabled, 3 * 8 + 0, 3 * 8 + 0) \
  `B``_BIN(activate_error, 1 * 8 + 4, 1 * 8 + 4) \
  `B``_BIN(enabled_error, 2 * 8 + 4, 2 * 8 + 4) \
  `B``_BIN(deactivate_error, 3 * 8 + 4, 3 * 8 + 4) \
  `B``_BIN(error_disabled, 4 * 8 + 0, 4 * 8 + 0) \
  `B``_BIN(activate_disabled_lr, 64 + 1 * 8 + 0, 64 + 1 * 8 + 0) \
  `B``_BIN(enabled_disabled_lr, 64 + 2 * 8 + 0, 64 + 2 * 8 + 0) \
  `B``_BIN(deactivate_disabled_lr, 64 + 3 * 8 + 0, 64 + 3 * 8 + 0) \
  `B``_TAG("*_error|error_disabled", "v0.8")
// A reserved op (AoU v0.8 Table 27: ops 4-15) is no target: no compliant die
// sends one, so seeing one takes out-of-protocol stimulus.
`define AOU_L3_FC_ACT_OP(B) `B``_VALS(op, 0, 3) `B``_IGN(reserved, 4, 15)
`define AOU_L3_FC_LEGAL(B) `B``_BIN(illegal, 0, 0) `B``_BIN(legal, 1, 1)
// The DUT sending an illegal op is AOU-R40's check, so it can't happen in a
// passing run; ours come from the inject path.
`define AOU_L3_FC_X_ACT_OP(B) `B``_XIGN("*,rx,illegal")
// Message kinds as msg_kind() numbers them.
`define AOU_L3_FC_MSG_KIND(B) \
  `B``_BIN(wreq, 0, 0) `B``_BIN(rreq, 1, 1) \
  `B``_BIN(w256, 2, 2) `B``_BIN(w512, 3, 3) `B``_BIN(w1024, 4, 4) \
  `B``_BIN(wf256, 5, 5) `B``_BIN(wf512, 6, 6) `B``_BIN(wf1024, 7, 7) \
  `B``_BIN(r256, 8, 8) `B``_BIN(r512, 9, 9) `B``_BIN(r1024, 10, 10) \
  `B``_BIN(wresp, 11, 11) `B``_BIN(act, 12, 12) `B``_BIN(crdt, 13, 13)
`define AOU_L3_FC_RP(B) `B``_VALS(rp, 0, 3)
// Activation and CrdtGrant are Misc messages with no RP field (AoU Tables 15
// and 27): they are sampled as rp[0], which means no RP.
`define AOU_L3_FC_X_KIND_RP(B) \
  `B``_XIGN("act|crdt,rp[1]|rp[2]|rp[3],*")
`define AOU_L3_FC_START(B) `B``_VALS(g, 0, 47)
// Message sizes in granules.
`define AOU_L3_FC_SIZE(B) \
  `B``_BIN(g1, 1, 1) `B``_BIN(g2, 2, 2) `B``_BIN(g3, 3, 3) `B``_BIN(g4, 4, 4) \
  `B``_BIN(g7, 7, 7) `B``_BIN(g8, 8, 8) `B``_BIN(g14, 14, 14) `B``_BIN(g15, 15, 15) \
  `B``_BIN(g27, 27, 27) `B``_BIN(g30, 30, 30)
`define AOU_L3_FC_SPAN(B) `B``_BIN(one_flit, 0, 0) `B``_BIN(multi_flit, 1, 1)
// g4 is the ActivateReq (AoU v0.8 Table 27), sent and received by the DUT; an
// Activation message starts at G0 (4.4), so g4 away from G0 is AOU-R6's case.
// g2 is the CrdtGrant. AoU v0.8 lets a die send one at any time and granule;
// this DUT sends only the initial advertisement of an activation as one (MAS
// 3.9), at the few places its first flits leave for it, so its (rx) starts are
// no coverage goal: "rtl-limit". The remote die's (tx) reach every granule.
`define AOU_L3_FC_X_START_SIZE(B) \
  `B``_TAG("*,g2,rx", "rtl-limit") \
  `B``_XILL("g[1*]|g[2*]|g[3*]|g[4*]|g[5]|g[6]|g[7]|g[8]|g[9],g4,*", "AOU-R6")
// A 1-granule message can't span flits; the 4-granule ActivateReq starts at
// G0, so it can't either (AOU-R6 reports one that does). The DUT's CrdtGrant is
// the initial one only (above), which never crosses: "rtl-limit".
`define AOU_L3_FC_X_SIZE_SPAN(B) \
  `B``_TAG("g2,multi_flit,rx", "rtl-limit") \
  `B``_XIGN("g1,multi_flit,*") \
  `B``_XILL("g4,multi_flit,*", "AOU-R6")
// Messages that span flits, by kind (msg_kind() numbers) and direction
// (cg_span). A WriteResp is one granule and an Activation starts at G0 and is
// at most 4 granules, so neither can span; a CrdtGrant can, but it is no
// packing target.
`define AOU_L3_FC_SPAN_KIND(B) \
  `B``_BIN(wreq, 0, 0) `B``_BIN(rreq, 1, 1) \
  `B``_BIN(w256, 2, 2) `B``_BIN(w512, 3, 3) `B``_BIN(w1024, 4, 4) \
  `B``_BIN(wf256, 5, 5) `B``_BIN(wf512, 6, 6) `B``_BIN(wf1024, 7, 7) \
  `B``_BIN(r256, 8, 8) `B``_BIN(r512, 9, 9) `B``_BIN(r1024, 10, 10) \
  `B``_IGN(other, 11, 15)
`define AOU_L3_FC_NMSGS(B) \
  `B``_BIN(none, 0, 0) `B``_BIN(one, 1, 1) `B``_BIN(few, 2, 4) `B``_BIN(many, 5, 15) \
  `B``_BIN(dense, 16, 48)
// A flit in which a WriteReq, a ReadReq and a WriteResp all start
// (aou_l3_cov::mixed_layout()): packed back to back, or with an empty granule
// between two messages (AoU 4.4 lets a sender leave granules empty).
`define AOU_L3_FC_MIXED(B) `B``_IGN(other, 0, 0) `B``_BIN(tight, 1, 1) `B``_BIN(gap, 2, 2)
// WriteResp starting in one flit (cg_wresp_flit; flits with none aren't
// sampled). A WriteResp is one granule, so a flit holds at most 48.
`define AOU_L3_FC_NWRESP(B) \
  `B``_BIN(one, 1, 1) `B``_BIN(two, 2, 2) `B``_BIN(few, 3, 4) `B``_BIN(many, 5, 16) \
  `B``_BIN(dense, 17, 47) `B``_BIN(full, 48, 48)
// The DUT's TX core takes WriteResps into its flit buffer only in a cycle in
// which the FDI takes a chunk (or the lower half of one on a half-width PHY;
// in TX low-power mode also once into an empty buffer), never while the link
// is stalled: one per such cycle, or two on a build with
// a second WriteResp slot (MAS 3.2). The buffer holds only a few chunks ahead
// of the link, so a flit the DUT sends (rx) carries at most 16 WriteResps, on
// the 64-byte PHY of a two-PHY build with a second slot; at most 12 on a
// 128-byte FDI and fewer elsewhere. So dense and full rx are beyond this RTL
// (the bound is taken from the RTL; the MAS states none). Tagged rather
// than ignored, so they stay recorded and reported apart; if the TX core
// changes and they are hit, drop this line.
`define AOU_L3_FC_X_NWRESP(B) `B``_TAG("dense|full,rx", "rtl-limit")
// Misc messages other than Activation in one half-flit: AOU-R7's own count,
// taken from the unpacker (one that crosses G23/G24 counts in both halves,
// and one continuing from G47 into the next flit's G0 counts in both flits).
// AoU v0.8 4.4 allows at most two, so three or more is a violation, not a
// target: the unpacker's half-flit Misc check (AOU-R7) reports it.
`define AOU_L3_FC_MISC(B) `B``_VALS(n, 0, 2) `B``_ILL(over, 3, 24, "")
// The DUT sends one CrdtGrant per activation (beside its ActivateAck) and
// returns all later credit in the flit header's MsgCredit (MAS 3.9), so its
// flits (rx) never hold two non-Activation Misc in a half-flit, which AoU v0.8
// 4.4 allows. Tagged rtl-limit on both halves; if the TX credit path changes
// and they are hit, drop this line.
`define AOU_L3_FC_X_MISC_DIR(B) `B``_TAG("n[2],rx", "rtl-limit")
// A flit that starts an Activation message, by what shares it (cg_act_flit;
// aou_l3_cov::act_layout()). AoU v0.8 4.4 puts an Activation message alone in
// its flit. The v0.9 draft of 4.4 permits one CrdtGrant beside an
// ActivateReq/Ack and responses beside a DeactivateReq, so those layouts carry
// the tag "v0.9draft" and stay out of the headline figure; anything else is
// AOU-R6, so it is no coverage goal. The DUT sends its initial CrdtGrant in
// its ActivateAck's flit every time, so its Ack is never alone and its
// ActivateReq never carries the grant (rx). Our ActivateReq carries it only
// when our Ack went before our Req (ack_first) without it.
`define AOU_L3_FC_ACT_FLIT(B) \
  `B``_BIN(req_alone, 0, 0) `B``_BIN(req_grant, 1, 1) \
  `B``_BIN(ack_alone, 2, 2) `B``_BIN(ack_grant, 3, 3) \
  `B``_BIN(dreq_alone, 4, 4) `B``_BIN(dreq_rsp, 5, 5) `B``_BIN(dack_alone, 6, 6) \
  `B``_IGN(forbidden, 7, 7) \
  `B``_TAG("req_grant|ack_grant|dreq_rsp", "v0.9draft")
`define AOU_L3_FC_X_ACT_FLIT(B) \
  `B``_XIGN("ack_alone,rx") `B``_XIGN("req_grant,rx") \
  `B``_TAG("req_grant|ack_grant|dreq_rsp,*", "v0.9draft")
`define AOU_L3_FC_CARRY(B) \
  `B``_BIN(none, 0, 0) `B``_BIN(short_carry, 1, 11) `B``_BIN(long_carry, 12, 30)
`define AOU_L3_FC_CREDIT_ONLY(B) `B``_BIN(no, 0, 0) `B``_BIN(yes, 1, 1)
// The model's own counter saturating is no target. Sending without credit
// (inj_overflow, an injection) is none either: AoU v0.8 6.1 defines no
// receiver reaction to it, so it is undefined stimulus. A DUT message beyond
// its credit (overflow) is illegal.
`define AOU_L3_FC_CREDIT_EV(B) \
  `B``_BIN(hdr_grant, EV_HDR_GRANT, EV_HDR_GRANT) \
  `B``_BIN(crdt_grant, EV_CRDT_GRANT, EV_CRDT_GRANT) \
  `B``_BIN(both, EV_BOTH, EV_BOTH) \
  `B``_BIN(consume, EV_CONSUME, EV_CONSUME) \
  `B``_BIN(zero_stall, EV_ZERO_STALL, EV_ZERO_STALL) \
  `B``_IGN(saturate, EV_SATURATE, EV_SATURATE) \
  `B``_ILL(overflow, EV_OVERFLOW, EV_OVERFLOW, "") \
  `B``_BIN(dut_zero_stall, EV_DUT_ZERO_STALL, EV_DUT_ZERO_STALL) \
  `B``_BIN(dut_saturate, EV_DUT_SATURATE, EV_DUT_SATURATE) \
  `B``_IGN(inj_overflow, EV_INJ_OVERFLOW, EV_INJ_OVERFLOW) \
  `B``_BIN(late_adv, EV_LATE_ADV, EV_LATE_ADV) \
  `B``_BIN(cut_grant, EV_CUT_GRANT, EV_CUT_GRANT)
// Each event has one direction: the model stalls on DUT credit (tx), the DUT
// waits for ours (rx), our over-grant (tx), our late advertisement (tx). Only
// request credits go on past our DeactivateReq. A cut grant is sampled once,
// with the first class it carries: the event alone is the target.
`define AOU_L3_FC_X_CREDIT(B) \
  `B``_XIGN("cut_grant,*,*") \
  `B``_XIGN("zero_stall,*,rx") \
  `B``_XIGN("dut_zero_stall,*,tx") \
  `B``_XIGN("dut_saturate,*,rx") \
  `B``_XIGN("late_adv,*,rx") \
  `B``_XIGN("late_adv,c[3]|c[4],*")
`define AOU_L3_FC_CLS(B) `B``_VALS(c, 0, 4)
// A WriteReq the model sent (cg_wr_order), by how many of its own WriteData
// messages went before it (AoU v0.8 5.7 leaves the order open; the DUT's RX
// holds the early data in its RX W FIFO), whether that was the whole burst,
// and how many other RPs had WriteData ahead of their WriteReq at the time.
`define AOU_L3_FC_WF_AHEAD(B) \
  `B``_BIN(none, 0, 0) `B``_BIN(one, 1, 1) `B``_BIN(few, 2, 3) `B``_BIN(many, 4, 15) \
  `B``_BIN(deep, 16, 256)
`define AOU_L3_FC_WF_WHOLE(B) `B``_BIN(part, 0, 0) `B``_BIN(whole, 1, 1)
`define AOU_L3_FC_WF_OTHERS(B) `B``_BIN(alone, 0, 0) `B``_BIN(one, 1, 1) `B``_BIN(more, 2, 3)
// Nothing ahead is never the whole burst; other RPs count only when this RP's
// data went first too.
`define AOU_L3_FC_X_WF(B) \
  `B``_XIGN("none,whole,*") \
  `B``_XIGN("none,*,one|more")
// FLEX of an AXI message (cg_flex): zero, some other value, or all ones. In
// the Basic Profile FLEX is USER[15:0] (AoU v0.8 5.2 / 11.1): on rx (the DUT's
// messages) the DUT forwards the USER its AXI port got, on tx the model's FLEX
// to the DUT.
`define AOU_L3_FC_FLEX(B) `B``_BIN(zero, 0, 0) `B``_BIN(nonzero, 1, 1) `B``_BIN(all_ones, 2, 2)
// The AXI messages that carry FLEX, in msg_kind() order.
`define AOU_L3_FC_FLEX_KIND(B) \
  `B``_BIN(wreq, 0, 0) `B``_BIN(rreq, 1, 1) `B``_BIN(wdata, 2, 4) `B``_BIN(wdataf, 5, 7) \
  `B``_BIN(rdata, 8, 10) `B``_BIN(wresp, 11, 11)
// Every cell is reachable on both directions: the remote AXI agents' USER
// (aou_axi_cfg::user_pat, incl. all ones; aou_attr_test attr_user-1) is the
// FLEX of the model's messages (flex_fixed), and the packer's random FLEX
// (aou_packer_policy::prof_pct) only covers messages without one.
`define AOU_L3_FC_X_FLEX(B)
// ActivateReq profile fields per RP (cg_act_profile; AoU v0.8 Ch. 11): on rx
// the DUT's, always the Basic Profile (PROFILE_CFG_RPn read-only 0/0/0), on
// tx the model's cfg.profile_*. An RP the sender does not have carries 0 (its
// fields are reserved); the non-zero bins are reached on tx only. The Basic
// Profile with a non-zero Rev or Opt is ignored: AoU v0.8 11.1 requires every
// profile field to be 0 when the interface initializes with the Basic Profile,
// so no legal sender produces it.
`define AOU_L3_FC_PROFILE_ID(B) `B``_BIN(basic, 0, 0) `B``_BIN(low, 1, 15) `B``_BIN(high, 16, 31)
`define AOU_L3_FC_PROFILE_NZ(B) `B``_BIN(zero, 0, 0) `B``_BIN(nonzero, 1, 1)
`define AOU_L3_FC_PRESENT(B) `B``_BIN(absent, 0, 0) `B``_BIN(present, 1, 1)
`define AOU_L3_FC_X_PROFILE(B) \
  `B``_XIGN("*,low|high,*,*,absent") \
  `B``_XIGN("*,*,nonzero,*,absent") \
  `B``_XIGN("*,*,*,nonzero,absent") \
  `B``_XIGN("rp[0],*,*,*,absent") \
  `B``_XIGN("*,basic,nonzero,*,present") `B``_XIGN("*,basic,zero,nonzero,present")
// A CrdtGrant with credit that the model sent (cg_grant_slot), by the Misc
// slot it took: its position among the Misc messages other than Activation
// that start in its half (a message carried in from G47 or crossing from G23
// is not counted here). AoU v0.8 4.4 allows two Misc messages other than
// Activation per half-flit, so a flit has four (s0, s1 starting in G0-23;
// s2, s3 starting in G24-47), and a receiver must take the credit of a
// CrdtGrant in any of them. Crossed with the FDI: a 256-byte FDI moves the
// whole flit in one beat, and its receiver decodes the Misc slots of both
// halves at once (#165). The model fills the later slots with credit on the
// seeds that draw aou_packer_policy::grant_spread_pct.
`define AOU_L3_FC_GRANT_SLOT(B) `B``_VALS(s, 0, 3)
// The same grant by its place among every Misc message that starts in the
// flit, Activation messages included: first to fourth (v0.8 4.4 allows at most
// four). A 256-byte receiver that decodes the whole flit at once must take a
// third or fourth one too (#165); a grant that starts in the last granule
// (G47) is taken with the next flit whatever its place, so it is left out
// (aou_l3_cov::GRANT_AT_G47, apart from any place a flit can hold).
`define AOU_L3_FC_GRANT_ORD(B) \
  `B``_BIN(first, 0, 0) `B``_BIN(second, 1, 1) `B``_BIN(third, 2, 2) `B``_BIN(fourth, 3, 3) \
  `B``_IGN(at_g47, 15, 15)
`define AOU_L3_FC_FDI(B) \
  `B``_IGN(unknown, 0, 0) `B``_BIN(narrow, 32, 128) `B``_BIN(b256, 256, 256)
// A credit field as encoded (AoU v0.8 Table 17; cg_crd_enc): 0, 1, 4, 8, ...,
// 128 credits. WriteResp has a two-bit field (0, 1, 4, 8), so its larger
// encodings can't occur.
`define AOU_L3_FC_CRD_ENC(B) \
  `B``_BIN(e0, 0, 0) `B``_BIN(e1, 1, 1) `B``_BIN(e4, 2, 2) `B``_BIN(e8, 3, 3) \
  `B``_BIN(e16, 4, 4) `B``_BIN(e32, 5, 5) `B``_BIN(e64, 6, 6) `B``_BIN(e128, 7, 7)
`define AOU_L3_FC_X_CRD_ENC(B) `B``_XIGN("c[4],e16|e32|e64|e128,*")
// The ARSIZE of a ReadReq and the DLENGTH of the ReadData that answers it
// (cg_rd_size). AoU v0.8 5.7: ReadData256 below 256 bits, else the ReadData of
// the transfer size, so the diagonal is the target. A DUT ReadData of another
// size is AOU-R13's report; the model always answers with the size 5.7 gives
// (aou_l3_agent), so its own off-diagonal cells can't occur.
`define AOU_L3_FC_ARSIZE(B) \
  `B``_BIN(under32, 0, 4) `B``_BIN(b32, 5, 5) `B``_BIN(b64, 6, 6) `B``_BIN(b128, 7, 7)
`define AOU_L3_FC_DLEN(B) `B``_BIN(d256, 0, 0) `B``_BIN(d512, 1, 1) `B``_BIN(d1024, 2, 2)
`define AOU_L3_FC_X_RD_SIZE(B) \
  `B``_XILL("under32|b32,d512|d1024,rx", "AOU-R13") \
  `B``_XILL("b64,d256|d1024,rx", "AOU-R13") \
  `B``_XILL("b128,d256|d512,rx", "AOU-R13") \
  `B``_XIGN("under32|b32,d512|d1024,tx") \
  `B``_XIGN("b64,d256|d1024,tx") \
  `B``_XIGN("b128,d256|d512,tx")
// A credited message sent while its sender's link is in DEACTIVATE
// (cg_deact_traffic), by class (aou_cred_class_e order) and by which
// DeactivateReq it follows: the other side's only (after_peer: the sender may
// still send requests, AoU v0.8 8.4), or its own (after_own: responses, and
// WriteData of writes already requested). On rx, after_peer means after the
// model sent its DeactivateReq: when the DUT received it is not visible.
// crdt_rsp is not a message but a ReadData or WriteResp credit the remote
// die grants (in the header or a CrdtGrant): after the DUT's DeactivateReq
// the DUT still sends responses, which need that credit (MAS 7.3.1).
// crdt_req is a WriteReq, ReadReq or WriteData credit the DUT returns in a flit
// after its own DeactivateReq, before the remote die has sent one: the remote
// die may still send requests (AoU v0.8 8.4). Only that cell is a target.
`define AOU_L3_FC_DEACT_CLS(B) \
  `B``_BIN(wreq, 0, 0) `B``_BIN(rreq, 1, 1) `B``_BIN(wdata, 2, 2) `B``_BIN(rdata, 3, 3) \
  `B``_BIN(wresp, 4, 4) `B``_BIN(crdt_rsp, 5, 5) `B``_BIN(crdt_req, 6, 6)
`define AOU_L3_FC_DEACT_WHEN(B) `B``_BIN(after_peer, 0, 0) `B``_BIN(after_own, 1, 1)
// No request after a die's own DeactivateReq (AoU v0.8 8.4): the DUT's is
// AOU-R34's report, and the model never sends one (aou_link_ctrl::can_send).
// The DUT's WriteData after its own DeactivateReq is T1-C45's report (MAS
// 7.3.1 stops it there; not sampled after a DEACTIVATE_FORCE DeactivateReq,
// which the MAS gives no such rule). The model's WriteData after its own
// DeactivateReq can't occur: it sends its DeactivateReq only once none of its
// requests is outstanding, a write counting until its WriteResp, so every
// WriteData has gone (aou_l3_model::maybe_release_deact()), and no new request
// goes once that DeactivateReq is queued (aou_link_ctrl::can_send()). The one
// test that releases it with requests still open (aou_act_rx_drain_vseq,
// deact_own_open) waits for an empty packer queue instead, and sends
// single-beat writes whose WriteReq and WriteData are queued together.
// The DUT's ReadData and WriteResp after the remote die's DeactivateReq and
// before its own are ignored. Under the strict reading of AoU v0.8 8.4 (a
// DeactivateReq is sent only after every Request message the die issued has
// been completed, that is, after its responses arrived), a conforming remote
// die has nothing outstanding when it sends its DeactivateReq, so the DUT owes
// it no ReadData or WriteResp before its own DeactivateReq. The model follows
// that rule (aou_l3_model::maybe_release_deact()); the RX-drain test's loop
// that breaks it is an out-of-protocol peer test.
// Response credits either die grants are sampled after either DeactivateReq;
// the target is a grant after the other die's alone (crdt_rsp, after_peer),
// while the granting die may still have requests open that need the credit
// (tx: plan 2.9; rx: the DUT's, which it may grant until its own DeactivateReq,
// MAS 7.3.1). A CrdtGrant of the DUT's after its own DeactivateReq is a
// deactivation credit-window error the model reports (T1-C45), its header
// credit in the DeactivateReq's own flit is no target, and the model's after
// its own DeactivateReq serve no open request of its, so those cells are
// ignored.
`define AOU_L3_FC_X_DEACT(B) \
  `B``_XILL("wreq|rreq,after_own,rx", "AOU-R34") \
  `B``_XIGN("wreq|rreq,after_own,tx") \
  `B``_XILL("wdata,after_own,rx", "T1-C45") \
  `B``_XIGN("wdata,after_own,tx") \
  `B``_XIGN("rdata|wresp,after_peer,rx") \
  `B``_XIGN("crdt_rsp,after_own,rx") \
  `B``_XIGN("crdt_rsp,after_own,tx") \
  `B``_XIGN("crdt_req,after_peer,*") \
  `B``_XIGN("crdt_req,after_own,tx")
// Who started an activation or a deactivation (cg_act_order), seen from the
// model when the DUT's ActivateReq or DeactivateReq arrives: the DUT (the
// model had not decided to send its own), the model (its own was already on
// the wire), or crossing (the model had decided to send its own, on its own
// initiative, but it was not on the wire yet: each side decided before it saw
// the other's). A DeactivateReq the model wants waits for its own requests to
// complete (AoU v0.8 8.4), and an ActivateReq for the FDI link to come up.
`define AOU_L3_FC_HS(B) `B``_BIN(activate, 0, 0) `B``_BIN(deactivate, 1, 1)
`define AOU_L3_FC_WHO(B) `B``_BIN(dut_first, 0, 0) `B``_BIN(remote_first, 1, 1) \
  `B``_BIN(crossing, 2, 2)
// Resource planes with a message of one class starting in one 128-byte half of
// a flit the DUT sent (cg_half_rps; a half with none of the class isn't
// counted for it). AoU v0.8 4.3 lets any message start at the next free
// granule, so one half can start messages of the same class for several RPs.
// On a 128-byte FDI a half is what the DUT's TX packs in one step, and on the
// bench's builds its TX core fills a step with WriteData or ReadData of up to
// three RPs, and
// requests and responses of two (MAS 3.2); a backlog in its flit buffer gives the
// same picture from successive cycles on any build. No build in the bench's
// table has four RPs narrow enough for four data messages to start in one
// half, so three is the top data bin.
`define AOU_L3_FC_HALF_DATA(B) \
  `B``_IGN(none, 0, 0) `B``_BIN(one, 1, 1) `B``_BIN(two, 2, 2) `B``_BIN(three, 3, 4)
`define AOU_L3_FC_HALF_SMALL(B) \
  `B``_IGN(none, 0, 0) `B``_BIN(one, 1, 1) `B``_BIN(two, 2, 2) `B``_BIN(more, 3, 4)
// Resource planes with a credited message starting in one flit (cg_flit_rps;
// flits that start none aren't sampled).
`define AOU_L3_FC_FLIT_RPS(B) \
  `B``_BIN(one, 1, 1) `B``_BIN(two, 2, 2) `B``_BIN(three, 3, 3) `B``_BIN(four, 4, 4)
// Changes between WriteData and ReadData from one data message to the next
// among those starting in one flit (cg_data_mix; flits that start no data
// message aren't sampled). Six or seven 256-bit data messages (7 or 8
// granules) start in a flit and four 512-bit ones (14 granules, or 15 for a
// strobed WriteData: at granules 0, 14, 28 and 42, the last continuing in the
// next flit), so both widths reach three changes; 1024-bit messages alone
// (27 or 30 granules, two starting in a flit) reach one (MAS, Credit
// Controller, message lengths).
`define AOU_L3_FC_DATA_MIX(B) \
  `B``_BIN(one_kind, 0, 0) `B``_BIN(once, 1, 1) `B``_BIN(twice, 2, 2) `B``_BIN(in_turn, 3, 47)
// Classes with two or more RPs in the half.
`define AOU_L3_FC_HALF_MULTI(B) \
  `B``_BIN(none, 0, 0) `B``_BIN(one, 1, 1) `B``_BIN(two, 2, 2) `B``_BIN(more, 3, 5)
