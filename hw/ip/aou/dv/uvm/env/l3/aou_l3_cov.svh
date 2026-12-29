// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// L3 functional coverage. Coverpoints and crosses only, FSM transitions as
// explicit (previous, current) bins. The sample_*() functions set the s_*
// members and sample the covergroup that reads them and its aou_fc_group.
class aou_l3_cov extends uvm_object;
  `uvm_object_utils(aou_l3_cov)

  localparam int EV_HDR_GRANT  = 0;
  localparam int EV_CRDT_GRANT = 1;
  localparam int EV_BOTH       = 2;   // header and CrdtGrant in one flit (6.4)
  localparam int EV_CONSUME    = 3;
  localparam int EV_ZERO_STALL = 4;
  localparam int EV_SATURATE   = 5;
  localparam int EV_OVERFLOW   = 6;
  // DUT-side events: the DUT sent a message within a few credit ticks of the
  // grant that ended its zero credit, a zero it reached by spending every credit
  // we had granted (it filled the buffer space we advertised for the class;
  // credit comes back when we free an entry, not when the transaction
  // completes); the DUT was judged with its counter filled past its maximum on
  // an idle link; we sent without credit (injection).
  localparam int EV_DUT_ZERO_STALL = 7;
  // cg_grant_slot cp_ord: a grant that starts in G47, apart from any place in
  // the flit (AOU_L3_FC_GRANT_ORD ignores it).
  localparam int GRANT_AT_G47 = 15;
  localparam int DEACT_CRDT_RSP = 5;  // cg_deact_traffic cp_cls crdt_rsp
  localparam int DEACT_CRDT_REQ = 6;  // cg_deact_traffic cp_cls crdt_req
  localparam int EV_DUT_SATURATE   = 8;
  localparam int EV_INJ_OVERFLOW   = 9;
  // x_start_size bins of a message that ends exactly at granule 47 (start 48 - size;
  // the 4-granule ActivateReq starts at G0 only).
  localparam string G47_END[9] = '{"g[47],g1", "g[46],g2", "g[45],g3", "g[41],g7", "g[40],g8",
                                   "g[34],g14", "g[33],g15", "g[21],g27", "g[18],g30"};
  // We advertised credit with both our DeactivateReq and DeactivateAck sent
  // and the DUT's DeactivateAck not yet received: it may reach a DUT that is
  // already DISABLED (late_adv).
  localparam int EV_LATE_ADV       = 10;
  // A late CrdtGrant we started at G47 and held the rest of on purpose
  // (aou_l3_cfg::cut_late_grant) was cut by the link going down after the
  // flit with its first half reached the DUT: the DUT must drop the half
  // message (cut_grant).
  localparam int EV_CUT_GRANT      = 11;

  // Sampled values; each covergroup samples the members it names.
  int unsigned s_prev, s_cur, s_op, s_dir, s_kind, s_rp, s_start, s_size, s_nmsgs;
  int unsigned s_misc0, s_misc1, s_carry, s_ev, s_cls, s_nwresp, s_wf_ahead, s_wf_others;
  int unsigned s_act_layout, s_flex, s_data_mix;
  int unsigned s_pid;
  int unsigned s_slot, s_ord, s_fdi, s_enc, s_arsize, s_dlen, s_when, s_hs, s_who;
  bit s_prev_nz, s_popt_nz, s_present;
  bit          s_legal, s_span, s_credit_only, s_wf_whole;
  int unsigned s_mixed;
  int unsigned s_half[AOU_CC_NUM];
  int unsigned s_half_multi;
  int unsigned s_flit_rps;
  // cg_wr_order, from the messages the model sends: per RP, the WriteData
  // messages sent and the ones the sent WriteReqs account for.
  int unsigned wf_sent[AOU_RP_MAX];
  int unsigned wf_owed[AOU_RP_MAX];

  covergroup cg_act_fsm;
    cp_trans: coverpoint (s_prev * 8 + s_cur) {
      `AOU_L3_FC_ACT_TRANS(AOU_FC_CG)
    }
  endgroup

  covergroup cg_act_op;
    cp_op: coverpoint s_op {
      `AOU_L3_FC_ACT_OP(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    cp_legal: coverpoint s_legal {
      `AOU_L3_FC_LEGAL(AOU_FC_CG)
    }
    x_op_dir_legal: cross cp_op, cp_dir, cp_legal;
  endgroup

  covergroup cg_msg;
    cp_kind: coverpoint s_kind {
      `AOU_L3_FC_MSG_KIND(AOU_FC_CG)
    }
    cp_rp: coverpoint s_rp {
      `AOU_L3_FC_RP(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    x_kind_rp_dir: cross cp_kind, cp_rp, cp_dir;
  endgroup

  covergroup cg_flit_layout;
    cp_start: coverpoint s_start {
      `AOU_L3_FC_START(AOU_FC_CG)
    }
    cp_size: coverpoint s_size {
      `AOU_L3_FC_SIZE(AOU_FC_CG)
    }
    cp_span: coverpoint s_span {
      `AOU_L3_FC_SPAN(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    x_start_size: cross cp_start, cp_size, cp_dir;
    x_size_span: cross cp_size, cp_span, cp_dir;
  endgroup

  // A message spanning flits, by kind and direction: which side's packing
  // carried which message across a flit boundary. Stimulus quality for the
  // packing scenarios (aou_pack_test +pk=crossflit), never an error: the DUT
  // may leave granules empty instead (AoU 4.3 "Message Packing").
  covergroup cg_span;
    cp_kind: coverpoint s_kind {
      `AOU_L3_FC_SPAN_KIND(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    x_kind_dir: cross cp_kind, cp_dir;
  endgroup

  covergroup cg_flit_occ;
    cp_nmsgs: coverpoint s_nmsgs {
      `AOU_L3_FC_NMSGS(AOU_FC_CG)
    }
    cp_misc_half0: coverpoint s_misc0 {
      `AOU_L3_FC_MISC(AOU_FC_CG)
    }
    cp_misc_half1: coverpoint s_misc1 {
      `AOU_L3_FC_MISC(AOU_FC_CG)
    }
    cp_carry: coverpoint s_carry {
      `AOU_L3_FC_CARRY(AOU_FC_CG)
    }
    cp_credit_only: coverpoint s_credit_only {
      `AOU_L3_FC_CREDIT_ONLY(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    cp_mixed: coverpoint s_mixed {
      `AOU_L3_FC_MIXED(AOU_FC_CG)
    }
    x_nmsgs_dir: cross cp_nmsgs, cp_dir;
    x_misc_half0_dir: cross cp_misc_half0, cp_dir;
    x_misc_half1_dir: cross cp_misc_half1, cp_dir;
    x_mixed_dir: cross cp_mixed, cp_dir;
  endgroup

  // WriteResp starting in one flit, by direction: how densely each side's
  // packing shared a flit between write responses. Sampled only for flits that
  // carry one. Stimulus quality for the packing scenarios (aou_dp_packing_test
  // +dp_pack=wresp, aou_pack_test +pk=wresp48), never an error.
  covergroup cg_wresp_flit;
    cp_nwresp: coverpoint s_nwresp {
      `AOU_L3_FC_NWRESP(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    x_nwresp_dir: cross cp_nwresp, cp_dir;
  endgroup

  // A flit that starts WriteData or ReadData, by how often the kind changes
  // from one data message to the next, and by direction: whether each side's
  // packing sent the two kinds in runs or message by message. How a sender
  // shares its link between them is its own choice (AoU v0.8 3, "Interface
  // Structure": message selection is implementation defined), so this is
  // stimulus quality on our side (aou_packer_policy::data_alternate takes
  // them in turn) and a record of what the DUT's TX did on its side, never an
  // error.
  covergroup cg_data_mix;
    cp_changes: coverpoint s_data_mix {
      `AOU_L3_FC_DATA_MIX(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    x_changes_dir: cross cp_changes, cp_dir;
  endgroup

  // A flit that starts an Activation message, by what shares it and by
  // direction: which side packed the initial CrdtGrant beside its ActivateAck
  // (or its ActivateReq, when that follows its Ack) or responses beside its
  // DeactivateReq (4.4, v0.9 draft), and which sent the Activation alone.
  // Stimulus quality (aou_packer_policy::act_share_pct) on our side; on the
  // DUT's, which layouts its TX produces.
  covergroup cg_act_flit;
    cp_layout: coverpoint s_act_layout {
      `AOU_L3_FC_ACT_FLIT(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    x_layout_dir: cross cp_layout, cp_dir;
  endgroup

  covergroup cg_credit;
    cp_ev: coverpoint s_ev {
      `AOU_L3_FC_CREDIT_EV(AOU_FC_CG)
    }
    cp_cls: coverpoint s_cls {
      `AOU_L3_FC_CLS(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    x_ev_cls_dir: cross cp_ev, cp_cls, cp_dir;
  endgroup

  // A WriteReq the model sent, by its own WriteData messages sent before it,
  // whether that was the whole burst, and the other RPs with WriteData ahead
  // of their WriteReq at the time. Stimulus quality for the WriteData-first
  // order (aou_packer_policy::wdata_first_pct), never an error.
  covergroup cg_wr_order;
    cp_ahead: coverpoint s_wf_ahead {
      `AOU_L3_FC_WF_AHEAD(AOU_FC_CG)
    }
    cp_whole: coverpoint s_wf_whole {
      `AOU_L3_FC_WF_WHOLE(AOU_FC_CG)
    }
    cp_rp: coverpoint s_rp {
      `AOU_L3_FC_RP(AOU_FC_CG)
    }
    cp_others: coverpoint s_wf_others {
      `AOU_L3_FC_WF_OTHERS(AOU_FC_CG)
    }
    x_ahead_whole_others: cross cp_ahead, cp_whole, cp_others;
    x_ahead_rp: cross cp_ahead, cp_rp;
  endgroup

  // FLEX of each AXI message, by message kind and direction: rx is the DUT
  // forwarding the AXI USER its port got (aou_t1_attr_chk DP-R08 checks the
  // value), tx the model's FLEX to the DUT: the remote AXI agents' USER
  // (aou_t1_attr_chk DP-R12 checks the DUT presents it) or, on messages
  // without one, the packer's random low 12 bits.
  covergroup cg_flex;
    cp_flex: coverpoint s_flex {
      `AOU_L3_FC_FLEX(AOU_FC_CG)
    }
    cp_kind: coverpoint s_kind {
      `AOU_L3_FC_FLEX_KIND(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    x_flex_kind_dir: cross cp_flex, cp_kind, cp_dir;
  endgroup

  // The profile each ActivateReq announces per RP (v0.8 Ch. 11): on rx the
  // DUT's, always the Basic Profile (PROFILE_CFG_RPn read-only 0/0/0), on tx
  // the model's configuration; an RP the sender does not have carries 0.
  covergroup cg_act_profile;
    cp_rp: coverpoint s_rp {
      `AOU_L3_FC_RP(AOU_FC_CG)
    }
    cp_id: coverpoint s_pid {
      `AOU_L3_FC_PROFILE_ID(AOU_FC_CG)
    }
    cp_rev: coverpoint s_prev_nz {
      `AOU_L3_FC_PROFILE_NZ(AOU_FC_CG)
    }
    cp_opt: coverpoint s_popt_nz {
      `AOU_L3_FC_PROFILE_NZ(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    cp_present: coverpoint s_present {
      `AOU_L3_FC_PRESENT(AOU_FC_CG)
    }
    x_profile: cross cp_rp, cp_id, cp_rev, cp_opt, cp_present;
    x_dir_present: cross cp_dir, cp_present;
  endgroup

  // Each CrdtGrant with credit the model sent, by the Misc slot it took in
  // its half flit, by its place among all the Misc messages of the flit, and
  // by the FDI (#165): stimulus quality for
  // aou_packer_policy::grant_spread_pct. No check sees a lost grant directly;
  // T1-C47 (aou_crd_usable_vseq) finds the credit missing at end of test.
  covergroup cg_grant_slot;
    cp_slot: coverpoint s_slot {
      `AOU_L3_FC_GRANT_SLOT(AOU_FC_CG)
    }
    cp_ord: coverpoint s_ord {
      `AOU_L3_FC_GRANT_ORD(AOU_FC_CG)
    }
    cp_fdi: coverpoint s_fdi {
      `AOU_L3_FC_FDI(AOU_FC_CG)
    }
    x_slot_fdi: cross cp_slot, cp_fdi;
    x_ord_fdi: cross cp_ord, cp_fdi;
  endgroup

  // Every credit field each side sent, as encoded, by class and direction:
  // the header MsgCredit of a flit that carries one, and every field of every
  // CrdtGrant for the RPs both dies have. The credit accounting checks judge
  // the decode.
  covergroup cg_crd_enc;
    cp_cls: coverpoint s_cls {
      `AOU_L3_FC_CLS(AOU_FC_CG)
    }
    cp_enc: coverpoint s_enc {
      `AOU_L3_FC_CRD_ENC(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    x_cls_enc_dir: cross cp_cls, cp_enc, cp_dir;
  endgroup

  // Each read, once its last ReadData arrived: its ARSIZE against the DLENGTH
  // of the ReadData that answered it, by the direction of the ReadData (rx:
  // the DUT answering the model, tx: the model answering the DUT). Paired by
  // RP and ID.
  covergroup cg_rd_size;
    cp_arsize: coverpoint s_arsize {
      `AOU_L3_FC_ARSIZE(AOU_FC_CG)
    }
    cp_dlen: coverpoint s_dlen {
      `AOU_L3_FC_DLEN(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    x_size_dlen_dir: cross cp_arsize, cp_dlen, cp_dir;
  endgroup

  // Each credited message started, and each credit grant sent, while the sender's
  // link was in DEACTIVATE (AoU v0.8 8.4), by class, by whose DeactivateReq it follows, and by
  // direction.
  covergroup cg_deact_traffic;
    cp_cls: coverpoint s_cls {
      `AOU_L3_FC_DEACT_CLS(AOU_FC_CG)
    }
    cp_when: coverpoint s_when {
      `AOU_L3_FC_DEACT_WHEN(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    x_cls_when_dir: cross cp_cls, cp_when, cp_dir;
  endgroup

  // Who started each activation and deactivation: the DUT, the remote die, or
  // both before either saw the other's request.
  covergroup cg_act_order;
    cp_hs: coverpoint s_hs {
      `AOU_L3_FC_HS(AOU_FC_CG)
    }
    cp_who: coverpoint s_who {
      `AOU_L3_FC_WHO(AOU_FC_CG)
    }
    x_hs_who: cross cp_hs, cp_who;
  endgroup

  // The resource planes whose credited messages start in one flit, each way.
  covergroup cg_flit_rps;
    cp_rps: coverpoint s_flit_rps {
      `AOU_L3_FC_FLIT_RPS(AOU_FC_CG)
    }
    cp_dir: coverpoint s_dir {
      `AOU_FC_DIR_BINS(AOU_FC_CG)
    }
    x_rps_dir: cross cp_rps, cp_dir;
  endgroup

  // One 128-byte half of a flit the DUT sent: per class, the resource planes
  // with a message starting in it, and the classes with two or more. Which of
  // its RPs' messages the DUT's TX packs together is its design choice (MAS
  // 3.2), so this is a record of what it did, never an error.
  covergroup cg_half_rps;
    cp_wreq: coverpoint s_half[AOU_CC_WREQ] {
      `AOU_L3_FC_HALF_SMALL(AOU_FC_CG)
    }
    cp_rreq: coverpoint s_half[AOU_CC_RREQ] {
      `AOU_L3_FC_HALF_SMALL(AOU_FC_CG)
    }
    cp_wdata: coverpoint s_half[AOU_CC_WDATA] {
      `AOU_L3_FC_HALF_DATA(AOU_FC_CG)
    }
    cp_rdata: coverpoint s_half[AOU_CC_RDATA] {
      `AOU_L3_FC_HALF_DATA(AOU_FC_CG)
    }
    cp_wresp: coverpoint s_half[AOU_CC_WRESP] {
      `AOU_L3_FC_HALF_SMALL(AOU_FC_CG)
    }
    cp_multi: coverpoint s_half_multi {
      `AOU_L3_FC_HALF_MULTI(AOU_FC_CG)
    }
  endgroup

  // The service's copies of the covergroups above.
  aou_fc_group fc_act_fsm;
  aou_fc_group fc_act_op;
  aou_fc_group fc_msg;
  aou_fc_group fc_flit_layout;
  aou_fc_group fc_span;
  aou_fc_group fc_flit_occ;
  aou_fc_group fc_wresp_flit;
  aou_fc_group fc_data_mix;
  aou_fc_group fc_act_flit;
  aou_fc_group fc_credit;
  aou_fc_group fc_wr_order;
  aou_fc_group fc_flex;
  aou_fc_group fc_act_profile;
  aou_fc_group fc_grant_slot;
  aou_fc_group fc_crd_enc;
  aou_fc_group fc_rd_size;
  aou_fc_group fc_deact_traffic;
  aou_fc_group fc_act_order;
  aou_fc_group fc_half_rps;
  aou_fc_group fc_flit_rps;

  function new(string name = "aou_l3_cov");
    super.new(name);
    cg_act_fsm = new();
    cg_act_op = new();
    cg_msg = new();
    cg_flit_layout = new();
    cg_span = new();
    cg_flit_occ = new();
    cg_wresp_flit = new();
    cg_data_mix = new();
    cg_act_flit = new();
    cg_credit = new();
    cg_wr_order = new();
    cg_flex = new();
    cg_act_profile = new();
    cg_grant_slot = new();
    cg_crd_enc = new();
    cg_rd_size = new();
    cg_deact_traffic = new();
    cg_act_order = new();
    cg_half_rps = new();
    cg_flit_rps = new();
    fc_declare();
  endfunction

  local function void fc_declare();
    aou_fc_db db = aou_fc_db::get();
    aou_fc_point p;
    bit fresh;
    fc_act_fsm = db.group("l3.cg_act_fsm", fresh);
    if (fresh) begin
      p = fc_act_fsm.cp("cp_trans"); `AOU_L3_FC_ACT_TRANS(AOU_FC_REG)
      fc_act_fsm.plan("1.1", "cp_trans", "disabled_activate|activate_enabled");
      fc_act_fsm.plan("2.1", "cp_trans", "enabled_deactivate|deactivate_disabled");
    end
    fc_act_op = db.group("l3.cg_act_op", fresh);
    if (fresh) begin
      p = fc_act_op.cp("cp_op"); `AOU_L3_FC_ACT_OP(AOU_FC_REG)
      p = fc_act_op.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      p = fc_act_op.cp("cp_legal"); `AOU_L3_FC_LEGAL(AOU_FC_REG)
      p = fc_act_op.add_cross("x_op_dir_legal", "cp_op cp_dir cp_legal");
      `AOU_L3_FC_X_ACT_OP(AOU_FC_REG)
      fc_act_op.plan("1.1", "cp_op", "op[0]|op[1]");
      fc_act_op.plan("2.1", "cp_op", "op[2]|op[3]");
      fc_act_op.plan("1.1", "x_op_dir_legal", "op[0]|op[1],*,legal");
      fc_act_op.plan("2.1", "x_op_dir_legal", "op[2]|op[3],*,legal");
      fc_act_op.plan("1.9", "x_op_dir_legal", "op[0],tx,illegal");
      fc_act_op.plan("1.8", "x_op_dir_legal", "op[2],tx,illegal");
    end
    fc_msg = db.group("l3.cg_msg", fresh);
    if (fresh) begin
      p = fc_msg.cp("cp_kind"); `AOU_L3_FC_MSG_KIND(AOU_FC_REG)
      p = fc_msg.cp("cp_rp"); `AOU_L3_FC_RP(AOU_FC_REG)
      p = fc_msg.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      p = fc_msg.add_cross("x_kind_rp_dir", "cp_kind cp_rp cp_dir");
      `AOU_L3_FC_X_KIND_RP(AOU_FC_REG)
      fc_msg.plan("11.6", "cp_kind", "wreq|rreq");
      fc_msg.plan("4.1", "cp_kind", "w256|w512|w1024|wf256|wf512|wf1024");
      fc_msg.plan("4.29", "cp_kind", "wf256|wf512|wf1024");
      fc_msg.plan("5.1", "cp_kind", "r256|r512|r1024");
      fc_msg.plan("7.1", "cp_kind", "w256|wf256|r256");
      fc_msg.plan("7.2", "cp_kind", "w512|wf512|r512");
      fc_msg.plan("7.3", "cp_kind", "w1024|wf1024|r1024");
      fc_msg.plan("6.20", "cp_kind", "act");
      fc_msg.plan("11.5", "cp_kind", "crdt");
      fc_msg.plan("12.1", "cp_rp", "rp[0]");
      fc_msg.plan("12.2", "cp_rp", "rp[1]");
      fc_msg.plan("12.3", "cp_rp", "rp[2]");
      fc_msg.plan("12.4", "cp_rp", "rp[3]");
      fc_msg.plan("4.1", "x_kind_rp_dir", "w256|w512|w1024|wf256|wf512|wf1024,*,*");
      fc_msg.plan("4.29", "x_kind_rp_dir", "wf256|wf512|wf1024,*,*");
      fc_msg.plan("5.1", "x_kind_rp_dir", "r256|r512|r1024,*,*");
      fc_msg.plan("12.1", "x_kind_rp_dir", "*,rp[0],*");
      fc_msg.plan("12.2", "x_kind_rp_dir", "*,rp[1],*");
      fc_msg.plan("12.3", "x_kind_rp_dir", "*,rp[2],*");
      fc_msg.plan("12.4", "x_kind_rp_dir", "*,rp[3],*");
      // Merged items, beside the item they are merged into: one message size
      // each (4.6-4.8, 5.6-5.8, 11.7, 11.8) and the one-granule WriteResp (11.4).
      fc_msg.plan("4.1 4.6 11.7", "cp_kind", "w256|wf256");
      fc_msg.plan("4.1 4.7", "cp_kind", "w512|wf512");
      fc_msg.plan("4.1 4.8 11.8", "cp_kind", "w1024|wf1024");
      fc_msg.plan("5.1 5.6", "cp_kind", "r256");
      fc_msg.plan("5.1 5.7", "cp_kind", "r512");
      fc_msg.plan("5.1 5.8", "cp_kind", "r1024");
      fc_msg.plan("6.2 11.4", "cp_kind", "wresp");
      fc_msg.plan("6.2 11.4", "x_kind_rp_dir", "wresp,*,*");
    end
    fc_flit_layout = db.group("l3.cg_flit_layout", fresh);
    if (fresh) begin
      p = fc_flit_layout.cp("cp_start"); `AOU_L3_FC_START(AOU_FC_REG)
      p = fc_flit_layout.cp("cp_size"); `AOU_L3_FC_SIZE(AOU_FC_REG)
      p = fc_flit_layout.cp("cp_span"); `AOU_L3_FC_SPAN(AOU_FC_REG)
      p = fc_flit_layout.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      p = fc_flit_layout.add_cross("x_start_size", "cp_start cp_size cp_dir");
      `AOU_L3_FC_X_START_SIZE(AOU_FC_REG)
      p = fc_flit_layout.add_cross("x_size_span", "cp_size cp_span cp_dir");
      `AOU_L3_FC_X_SIZE_SPAN(AOU_FC_REG)
      fc_flit_layout.plan("6.10", "cp_start");
      fc_flit_layout.plan("6.10", "x_start_size");
      fc_flit_layout.plan("11.5", "cp_size", "g2");
      fc_flit_layout.plan("11.6", "cp_size", "g3");
      fc_flit_layout.plan("6.4", "cp_span", "multi_flit");
      fc_flit_layout.plan("6.4", "x_size_span", "*,multi_flit,*");
      // Merged items: each quarter of the flit (6.11-6.13) and a message that
      // ends exactly at granule 47 (11.3), whatever its size.
      fc_flit_layout.plan("6.10 6.11", "cp_start",
          "g[12]|g[13]|g[14]|g[15]|g[16]|g[17]|g[18]|g[19]|g[20]|g[21]|g[22]|g[23]");
      fc_flit_layout.plan("6.10 6.12", "cp_start",
          "g[24]|g[25]|g[26]|g[27]|g[28]|g[29]|g[30]|g[31]|g[32]|g[33]|g[34]|g[35]");
      fc_flit_layout.plan("6.10 6.13", "cp_start",
          "g[36]|g[37]|g[38]|g[39]|g[40]|g[41]|g[42]|g[43]|g[44]|g[45]|g[46]|g[47]");
      foreach (G47_END[i]) fc_flit_layout.plan("6.18 11.3", "x_start_size", {G47_END[i], ",*"});
    end
    fc_span = db.group("l3.cg_span", fresh);
    if (fresh) begin
      p = fc_span.cp("cp_kind"); `AOU_L3_FC_SPAN_KIND(AOU_FC_REG)
      p = fc_span.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      void'(fc_span.add_cross("x_kind_dir", "cp_kind cp_dir"));
      fc_span.plan("6.4", "cp_kind", "w256|w512|w1024|wf256|wf512|wf1024|r256|r512|r1024");
      fc_span.plan("6.4", "x_kind_dir", "w256|w512|w1024|wf256|wf512|wf1024|r256|r512|r1024,*");
      // Merged items: one message type each (6.5-6.8).
      fc_span.plan("6.4 6.5", "cp_kind", "w512|wf512");
      fc_span.plan("6.4 6.6", "cp_kind", "w1024|wf1024");
      fc_span.plan("6.4 6.7", "cp_kind", "r512");
      fc_span.plan("6.4 6.8", "cp_kind", "r1024");
      fc_span.plan("6.4 6.5", "x_kind_dir", "w512|wf512,*");
      fc_span.plan("6.4 6.6", "x_kind_dir", "w1024|wf1024,*");
      fc_span.plan("6.4 6.7", "x_kind_dir", "r512,*");
      fc_span.plan("6.4 6.8", "x_kind_dir", "r1024,*");
    end
    fc_flit_occ = db.group("l3.cg_flit_occ", fresh);
    if (fresh) begin
      p = fc_flit_occ.cp("cp_nmsgs"); `AOU_L3_FC_NMSGS(AOU_FC_REG)
      p = fc_flit_occ.cp("cp_misc_half0"); `AOU_L3_FC_MISC(AOU_FC_REG)
      p = fc_flit_occ.cp("cp_misc_half1"); `AOU_L3_FC_MISC(AOU_FC_REG)
      p = fc_flit_occ.cp("cp_carry"); `AOU_L3_FC_CARRY(AOU_FC_REG)
      p = fc_flit_occ.cp("cp_credit_only"); `AOU_L3_FC_CREDIT_ONLY(AOU_FC_REG)
      p = fc_flit_occ.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      p = fc_flit_occ.cp("cp_mixed"); `AOU_L3_FC_MIXED(AOU_FC_REG)
      void'(fc_flit_occ.add_cross("x_nmsgs_dir", "cp_nmsgs cp_dir"));
      // By direction: rx n[1] shows the unpacker's half-flit Misc check
      // (AOU-R7) reaches the DUT's own flits; rx n[2] is beyond this RTL
      // (rtl-limit), so the remote die's flits (tx) carry the limit itself.
      p = fc_flit_occ.add_cross("x_misc_half0_dir", "cp_misc_half0 cp_dir");
      `AOU_L3_FC_X_MISC_DIR(AOU_FC_REG)
      p = fc_flit_occ.add_cross("x_misc_half1_dir", "cp_misc_half1 cp_dir");
      `AOU_L3_FC_X_MISC_DIR(AOU_FC_REG)
      void'(fc_flit_occ.add_cross("x_mixed_dir", "cp_mixed cp_dir"));
      fc_flit_occ.plan("6.1 6.14", "cp_nmsgs", "one");
      fc_flit_occ.plan("6.15", "cp_nmsgs", "few|many|dense");
      fc_flit_occ.plan("6.1 6.14", "x_nmsgs_dir", "one,*");
      fc_flit_occ.plan("6.15", "x_nmsgs_dir", "few|many|dense,*");
      fc_flit_occ.plan("6.21", "cp_misc_half0", "n[1]|n[2]");
      fc_flit_occ.plan("6.21", "cp_misc_half1", "n[1]|n[2]");
      fc_flit_occ.plan("6.21", "x_misc_half0_dir", "n[1]|n[2],*");
      fc_flit_occ.plan("6.21", "x_misc_half1_dir", "n[1]|n[2],*");
      fc_flit_occ.plan("6.4", "cp_carry", "short_carry|long_carry");
      fc_flit_occ.plan("6.3", "cp_mixed");
      fc_flit_occ.plan("6.3", "x_mixed_dir");
    end
    fc_wresp_flit = db.group("l3.cg_wresp_flit", fresh);
    if (fresh) begin
      p = fc_wresp_flit.cp("cp_nwresp"); `AOU_L3_FC_NWRESP(AOU_FC_REG)
      p = fc_wresp_flit.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      p = fc_wresp_flit.add_cross("x_nwresp_dir", "cp_nwresp cp_dir");
      `AOU_L3_FC_X_NWRESP(AOU_FC_REG)
      fc_wresp_flit.plan("6.2", "cp_nwresp", "two|few|many|dense|full");
      fc_wresp_flit.plan("6.2", "x_nwresp_dir", "two|few|many|dense|full,*");
      fc_wresp_flit.plan("6.18 11.9", "cp_nwresp", "full");
      fc_wresp_flit.plan("6.18 11.9", "x_nwresp_dir", "full,*");
    end
    fc_data_mix = db.group("l3.cg_data_mix", fresh);
    if (fresh) begin
      p = fc_data_mix.cp("cp_changes"); `AOU_L3_FC_DATA_MIX(AOU_FC_REG)
      p = fc_data_mix.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      void'(fc_data_mix.add_cross("x_changes_dir", "cp_changes cp_dir"));
    end
    fc_act_flit = db.group("l3.cg_act_flit", fresh);
    if (fresh) begin
      p = fc_act_flit.cp("cp_layout"); `AOU_L3_FC_ACT_FLIT(AOU_FC_REG)
      p = fc_act_flit.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      p = fc_act_flit.add_cross("x_layout_dir", "cp_layout cp_dir");
      `AOU_L3_FC_X_ACT_FLIT(AOU_FC_REG)
      fc_act_flit.plan("6.20");
    end
    fc_credit = db.group("l3.cg_credit", fresh);
    if (fresh) begin
      p = fc_credit.cp("cp_ev"); `AOU_L3_FC_CREDIT_EV(AOU_FC_REG)
      p = fc_credit.cp("cp_cls"); `AOU_L3_FC_CLS(AOU_FC_REG)
      p = fc_credit.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      p = fc_credit.add_cross("x_ev_cls_dir", "cp_ev cp_cls cp_dir");
      `AOU_L3_FC_X_CREDIT(AOU_FC_REG)
      fc_credit.plan("3.2 6.17", "cp_ev", "hdr_grant");
      fc_credit.plan("3.1", "cp_ev", "crdt_grant");
      fc_credit.plan("3.21", "cp_ev", "both");
      fc_credit.plan("3.8 3.13 3.14", "cp_ev", "dut_zero_stall");
      fc_credit.plan("3.22", "cp_ev", "dut_saturate");
      fc_credit.plan("2.11", "cp_ev", "late_adv");
      fc_credit.plan("2.11", "cp_ev", "cut_grant");
      fc_credit.plan("3.2 6.17", "x_ev_cls_dir", "hdr_grant,*,*");
      fc_credit.plan("3.1", "x_ev_cls_dir", "crdt_grant,*,*");
      fc_credit.plan("3.21", "x_ev_cls_dir", "both,*,*");
      fc_credit.plan("3.8 3.13 3.14", "x_ev_cls_dir", "dut_zero_stall,*,*");
      fc_credit.plan("3.22", "x_ev_cls_dir", "dut_saturate,*,*");
      fc_credit.plan("2.11", "x_ev_cls_dir", "late_adv,*,*");
      // Merged items name their own case beside the item they are merged into:
      // the header MsgCredit field (6.17), the DUT draining what it queued once a
      // grant ends its zero credit (3.14), and that wait per class (3.9-3.12).
      fc_credit.plan("3.8 3.9", "x_ev_cls_dir", "dut_zero_stall,c[1],*");
      fc_credit.plan("3.8 3.10", "x_ev_cls_dir", "dut_zero_stall,c[2],*");
      fc_credit.plan("3.8 3.11", "x_ev_cls_dir", "dut_zero_stall,c[3],*");
      fc_credit.plan("3.8 3.12", "x_ev_cls_dir", "dut_zero_stall,c[4],*");
      // The DUT spent all the WriteReq or ReadReq credit we granted and sent again
      // soon after the next grant: it reached the credit limit of 8.1's family (8.3,
      // 8.6). This is not a count of transactions outstanding.
      fc_credit.plan("8.1 8.3", "x_ev_cls_dir", "dut_zero_stall,c[0],rx");
      fc_credit.plan("8.1 8.6", "x_ev_cls_dir", "dut_zero_stall,c[1],rx");
    end
    fc_wr_order = db.group("l3.cg_wr_order", fresh);
    if (fresh) begin
      p = fc_wr_order.cp("cp_ahead"); `AOU_L3_FC_WF_AHEAD(AOU_FC_REG)
      p = fc_wr_order.cp("cp_whole"); `AOU_L3_FC_WF_WHOLE(AOU_FC_REG)
      p = fc_wr_order.cp("cp_rp"); `AOU_L3_FC_RP(AOU_FC_REG)
      p = fc_wr_order.cp("cp_others"); `AOU_L3_FC_WF_OTHERS(AOU_FC_REG)
      p = fc_wr_order.add_cross("x_ahead_whole_others", "cp_ahead cp_whole cp_others");
      `AOU_L3_FC_X_WF(AOU_FC_REG)
      void'(fc_wr_order.add_cross("x_ahead_rp", "cp_ahead cp_rp"));
      fc_wr_order.plan("4.32");
    end
    fc_flex = db.group("l3.cg_flex", fresh);
    if (fresh) begin
      p = fc_flex.cp("cp_flex"); `AOU_L3_FC_FLEX(AOU_FC_REG)
      p = fc_flex.cp("cp_kind"); `AOU_L3_FC_FLEX_KIND(AOU_FC_REG)
      p = fc_flex.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      p = fc_flex.add_cross("x_flex_kind_dir", "cp_flex cp_kind cp_dir");
      `AOU_L3_FC_X_FLEX(AOU_FC_REG)
      fc_flex.plan("4.30");
    end
    fc_act_profile = db.group("l3.cg_act_profile", fresh);
    if (fresh) begin
      p = fc_act_profile.cp("cp_rp"); `AOU_L3_FC_RP(AOU_FC_REG)
      p = fc_act_profile.cp("cp_id"); `AOU_L3_FC_PROFILE_ID(AOU_FC_REG)
      p = fc_act_profile.cp("cp_rev"); `AOU_L3_FC_PROFILE_NZ(AOU_FC_REG)
      p = fc_act_profile.cp("cp_opt"); `AOU_L3_FC_PROFILE_NZ(AOU_FC_REG)
      p = fc_act_profile.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      p = fc_act_profile.cp("cp_present"); `AOU_L3_FC_PRESENT(AOU_FC_REG)
      p = fc_act_profile.add_cross("x_profile", "cp_rp cp_id cp_rev cp_opt cp_present");
      `AOU_L3_FC_X_PROFILE(AOU_FC_REG)
      void'(fc_act_profile.add_cross("x_dir_present", "cp_dir cp_present"));
      fc_act_profile.plan("1.14 11.14");
    end
    fc_grant_slot = db.group("l3.cg_grant_slot", fresh);
    if (fresh) begin
      p = fc_grant_slot.cp("cp_slot"); `AOU_L3_FC_GRANT_SLOT(AOU_FC_REG)
      p = fc_grant_slot.cp("cp_ord"); `AOU_L3_FC_GRANT_ORD(AOU_FC_REG)
      p = fc_grant_slot.cp("cp_fdi"); `AOU_L3_FC_FDI(AOU_FC_REG)
      void'(fc_grant_slot.add_cross("x_slot_fdi", "cp_slot cp_fdi"));
      void'(fc_grant_slot.add_cross("x_ord_fdi", "cp_ord cp_fdi"));
      fc_grant_slot.plan("6.21");
    end
    fc_crd_enc = db.group("l3.cg_crd_enc", fresh);
    if (fresh) begin
      p = fc_crd_enc.cp("cp_cls"); `AOU_L3_FC_CLS(AOU_FC_REG)
      p = fc_crd_enc.cp("cp_enc"); `AOU_L3_FC_CRD_ENC(AOU_FC_REG)
      p = fc_crd_enc.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      p = fc_crd_enc.add_cross("x_cls_enc_dir", "cp_cls cp_enc cp_dir");
      `AOU_L3_FC_X_CRD_ENC(AOU_FC_REG)
      fc_crd_enc.plan("3.3");
      // Merged items: one class each (3.4-3.7) and incremental returns (3.17).
      fc_crd_enc.plan("3.3 3.17", "x_cls_enc_dir", "*,e1|e4|e8|e16|e32|e64|e128,*");
      fc_crd_enc.plan("3.3 3.4", "x_cls_enc_dir", "c[1],*,*");
      fc_crd_enc.plan("3.3 3.5", "x_cls_enc_dir", "c[2],*,*");
      fc_crd_enc.plan("3.3 3.6", "x_cls_enc_dir", "c[3],*,*");
      fc_crd_enc.plan("3.3 3.7", "x_cls_enc_dir", "c[4],*,*");
    end
    fc_rd_size = db.group("l3.cg_rd_size", fresh);
    if (fresh) begin
      p = fc_rd_size.cp("cp_arsize"); `AOU_L3_FC_ARSIZE(AOU_FC_REG)
      p = fc_rd_size.cp("cp_dlen"); `AOU_L3_FC_DLEN(AOU_FC_REG)
      p = fc_rd_size.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      p = fc_rd_size.add_cross("x_size_dlen_dir", "cp_arsize cp_dlen cp_dir");
      `AOU_L3_FC_X_RD_SIZE(AOU_FC_REG)
      fc_rd_size.plan("5.1");
      // Merged items: one ReadData size each (5.6-5.8).
      fc_rd_size.plan("5.1 5.6", "x_size_dlen_dir", "b32,d256,*");
      fc_rd_size.plan("5.1 5.7", "x_size_dlen_dir", "b64,d512,*");
      fc_rd_size.plan("5.1 5.8", "x_size_dlen_dir", "b128,d1024,*");
    end
    fc_deact_traffic = db.group("l3.cg_deact_traffic", fresh);
    if (fresh) begin
      p = fc_deact_traffic.cp("cp_cls"); `AOU_L3_FC_DEACT_CLS(AOU_FC_REG)
      p = fc_deact_traffic.cp("cp_when"); `AOU_L3_FC_DEACT_WHEN(AOU_FC_REG)
      p = fc_deact_traffic.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      p = fc_deact_traffic.add_cross("x_cls_when_dir", "cp_cls cp_when cp_dir");
      `AOU_L3_FC_X_DEACT(AOU_FC_REG)
      fc_deact_traffic.plan("2.9", "cp_cls", "rdata|wresp");
      fc_deact_traffic.plan("2.9", "x_cls_when_dir", "rdata|wresp,after_own,*");
      fc_deact_traffic.plan("2.9", "x_cls_when_dir", "crdt_rsp,after_peer,tx");
      fc_deact_traffic.plan("2.15", "x_cls_when_dir", "crdt_req,after_own,rx");
      fc_deact_traffic.plan("2.2 2.14", "x_cls_when_dir", "wreq|rreq|wdata,after_peer,*");
    end
    fc_act_order = db.group("l3.cg_act_order", fresh);
    if (fresh) begin
      p = fc_act_order.cp("cp_hs"); `AOU_L3_FC_HS(AOU_FC_REG)
      p = fc_act_order.cp("cp_who"); `AOU_L3_FC_WHO(AOU_FC_REG)
      void'(fc_act_order.add_cross("x_hs_who", "cp_hs cp_who"));
      fc_act_order.plan("1.2", "x_hs_who", "activate,*");
      fc_act_order.plan("2.1", "x_hs_who", "deactivate,*");
    end
    fc_flit_rps = db.group("l3.cg_flit_rps", fresh);
    if (fresh) begin
      p = fc_flit_rps.cp("cp_rps"); `AOU_L3_FC_FLIT_RPS(AOU_FC_REG)
      p = fc_flit_rps.cp("cp_dir"); `AOU_FC_DIR_BINS(AOU_FC_REG)
      void'(fc_flit_rps.add_cross("x_rps_dir", "cp_rps cp_dir"));
      fc_flit_rps.plan("6.19", "cp_rps", "two|three|four");
      fc_flit_rps.plan("6.19", "x_rps_dir", "two|three|four,*");
    end
    fc_half_rps = db.group("l3.cg_half_rps", fresh);
    if (fresh) begin
      p = fc_half_rps.cp("cp_wreq"); `AOU_L3_FC_HALF_SMALL(AOU_FC_REG)
      p = fc_half_rps.cp("cp_rreq"); `AOU_L3_FC_HALF_SMALL(AOU_FC_REG)
      p = fc_half_rps.cp("cp_wdata"); `AOU_L3_FC_HALF_DATA(AOU_FC_REG)
      p = fc_half_rps.cp("cp_rdata"); `AOU_L3_FC_HALF_DATA(AOU_FC_REG)
      p = fc_half_rps.cp("cp_wresp"); `AOU_L3_FC_HALF_SMALL(AOU_FC_REG)
      p = fc_half_rps.cp("cp_multi"); `AOU_L3_FC_HALF_MULTI(AOU_FC_REG)
      fc_half_rps.plan("6.19", "cp_multi", "one|two|more");
    end
  endfunction

  static function int unsigned msg_kind(aou_msg m);
    aou_msg_wdata w;
    aou_msg_rdata r;
    aou_msg_crdtgrant c;
    case (m.msg_type)
      AOU_MT_WREQ:  return 0;
      AOU_MT_RREQ:  return 1;
      AOU_MT_WDATA, AOU_MT_WDATAF: begin
        if (!$cast(w, m)) return 15;
        return (w.full() ? 5 : 2) + int'(w.dlength);
      end
      AOU_MT_RDATA: begin
        if (!$cast(r, m)) return 15;
        return 8 + int'(r.dlength);
      end
      AOU_MT_WRESP: return 11;
      default:      return $cast(c, m) ? 13 : 12;
    endcase
  endfunction

  // Changes between WriteData and ReadData among the data messages starting
  // in a flit, in granule order, from the MsgStart bits and first granules
  // (cg_data_mix); -1 when no data message starts in it.
  static function int data_mix(aou_flit f);
    int n = -1;
    bit rd;
    for (int unsigned p = 0; p < AOU_GRANULES; p++) begin
      aou_cred_class_e c = aou_cred_class_of(f.g[p][39:36]);
      if (!f.msg_start[p] || !(c inside {AOU_CC_WDATA, AOU_CC_RDATA})) continue;
      if (n < 0) n = 0;
      else if (rd != (c == AOU_CC_RDATA)) n++;
      rd = c == AOU_CC_RDATA;
    end
    return n;
  endfunction

  // Layout of a flit whose G0 starts an Activation message, from the
  // granules (cg_act_flit): 0 ActivateReq alone, 1 ActivateReq with one
  // CrdtGrant, 2 ActivateAck alone, 3 ActivateAck with one CrdtGrant,
  // 4 DeactivateReq alone, 5 DeactivateReq with WriteResp/ReadData only,
  // 6 DeactivateAck alone, 7 any other company (4.4 forbids it); -1 when no
  // Activation message starts at G0.
  static function int act_layout(aou_flit f);
    int unsigned others = 0, grants = 0, rsps = 0;
    if (!f.msg_start[0] || f.g[0][39:36] != AOU_MT_MISC || f.g[0][35:33] != AOU_MISCOP_ACT)
      return -1;
    for (int unsigned p = 1; p < AOU_GRANULES; p++) begin
      if (!f.msg_start[p]) continue;
      others++;
      if (f.g[p][39:36] == AOU_MT_MISC && f.g[p][35:33] == AOU_MISCOP_CRDT) grants++;
      else if (f.g[p][39:36] inside {AOU_MT_WRESP, AOU_MT_RDATA}) rsps++;
    end
    case (f.g[0][32:29])
      AOU_ACT_REQ:   return (others == 0) ? 0 : ((others == 1 && grants == 1) ? 1 : 7);
      AOU_ACT_ACK:   return (others == 0) ? 2 : ((others == 1 && grants == 1) ? 3 : 7);
      AOU_DEACT_REQ: return (others == 0) ? 4 : ((rsps == others) ? 5 : 7);
      AOU_DEACT_ACK: return (others == 0) ? 6 : 7;
      default:       return 7;
    endcase
  endfunction

  // lost: the link was lost under the model (LinkReset, link down).
  function void sample_fsm(aou_link_state_e prev, aou_link_state_e cur, bit lost = 1'b0);
    s_prev = int'(prev) + (lost ? 8 : 0);
    s_cur = int'(cur);
    cg_act_fsm.sample();
    fc_act_fsm.sample(int'(s_prev * 8 + s_cur));
  endfunction

  function void sample_act_op(bit [3:0] op, aou_l3_dir_e dir, bit legal);
    s_op = int'(op);
    s_dir = int'(dir);
    s_legal = legal;
    cg_act_op.sample();
    fc_act_op.sample(int'(s_op), int'(s_dir), int'(s_legal));
  endfunction

  // A v0.8 ActivateReq: its profile fields for each RP. rp_count: the RPs the
  // sender has (the others' fields are reserved).
  function void sample_act_profile(aou_msg_act a, int unsigned rp_count);
    if (!a.v08_req()) return;
    s_dir = int'(a.dir);
    for (int unsigned r = 0; r < AOU_RP_MAX; r++) begin
      s_rp = r;
      s_pid = int'(a.profile_id[r]);
      s_prev_nz = a.profile_rev[r] != 0;
      s_popt_nz = a.profile_opt[r] != 0;
      s_present = r < rp_count;
      cg_act_profile.sample();
      fc_act_profile.sample(int'(s_rp), int'(s_pid), int'(s_prev_nz), int'(s_popt_nz),
                            int'(s_dir), int'(s_present));
    end
  endfunction

  function void sample_msg(aou_msg m);
    s_kind = msg_kind(m);
    s_rp = (s_kind >= 12) ? 0 : int'(m.rp);
    s_dir = int'(m.dir);
    cg_msg.sample();
    fc_msg.sample(int'(s_kind), int'(s_rp), int'(s_dir));
    if (s_kind <= 11) begin
      s_flex = (m.flex == 16'h0) ? 0 : ((m.flex == 16'hFFFF) ? 2 : 1);
      cg_flex.sample();
      fc_flex.sample(int'(s_flex), int'(s_kind), int'(s_dir));
    end
    if (m.start_granule >= 0) begin
      s_start = m.start_granule;
      s_size = m.num_granules();
      s_span = m.span_flits > 1;
      cg_flit_layout.sample();
      fc_flit_layout.sample(int'(s_start), int'(s_size), int'(s_span), int'(s_dir));
      if (s_span) begin
        cg_span.sample();
        fc_span.sample(int'(s_kind), int'(s_dir));
      end
    end
  endfunction

  // A flit in which a WriteReq, a ReadReq and a WriteResp all start (cg_flit_occ
  // cp_mixed): 1 with its messages packed back to back, 2 with an empty granule
  // between two messages; 0 for any other flit. Granules carried in from the
  // previous flit come before the first message starting here, so they never
  // count as a gap. The messages are those the unpacker found starting in the
  // flit, so a message that continues into the next flit counts in this one on
  // both sides.
  function int unsigned mixed_layout(aou_unpacker u);
    bit [AOU_GRANULES-1:0] occ = '0;
    bit has_wreq, has_rreq, has_wresp;
    int lo = AOU_GRANULES;
    int hi = -1;
    foreach (u.st_g0[i]) begin
      bit [3:0] mt = u.st_g0[i][39:36];
      int unsigned p = u.st_pos[i];
      has_wreq |= mt == AOU_MT_WREQ;
      has_rreq |= mt == AOU_MT_RREQ;
      has_wresp |= mt == AOU_MT_WRESP;
      if (int'(p) < lo) lo = p;
      for (int unsigned g = p; g < p + u.st_len[i] && g < AOU_GRANULES; g++) begin
        occ[g] = 1'b1;
        if (int'(g) > hi) hi = g;
      end
    end
    if (!(has_wreq && has_rreq && has_wresp)) return 0;
    for (int g = lo; g <= hi; g++) if (!occ[g]) return 2;
    return 1;
  endfunction

  // u is the unpacker that has just unpacked f: its half-flit Misc counts are
  // AOU-R7's own, and it lists every message starting in f.
  function void sample_flit(aou_flit f, aou_unpacker u);
    int mix = data_mix(f);
    s_credit_only = f.msg_credit != 0 && f.msg_start == 0 && f.carry_in == 0;
    s_nmsgs = f.num_starts();
    s_misc0 = u.misc_n[0];
    s_misc1 = u.misc_n[1];
    s_carry = f.carry_in;
    s_dir = int'(f.dir);
    s_mixed = mixed_layout(u);
    cg_flit_occ.sample();
    fc_flit_occ.sample(int'(s_nmsgs), int'(s_misc0), int'(s_misc1), int'(s_carry),
                       int'(s_credit_only), int'(s_dir), int'(s_mixed));
    s_nwresp = 0;
    foreach (f.msgs[i])
      if (f.msgs[i].msg_type == AOU_MT_WRESP && f.msgs[i].start_flit == int'(f.seq)) s_nwresp++;
    if (s_nwresp != 0) begin
      cg_wresp_flit.sample();
      fc_wresp_flit.sample(int'(s_nwresp), int'(s_dir));
    end
    if (mix >= 0) begin
      s_data_mix = mix;
      cg_data_mix.sample();
      fc_data_mix.sample(int'(s_data_mix), int'(s_dir));
    end
    if (act_layout(f) >= 0) begin
      s_act_layout = act_layout(f);
      cg_act_flit.sample();
      fc_act_flit.sample(int'(s_act_layout), int'(s_dir));
    end
    begin
      bit [3:0] rps = '0;
      for (int unsigned p = 0; p < AOU_GRANULES; p++)
        if (f.msg_start[p] && aou_cred_class_of(f.g[p][39:36]) != AOU_CC_NONE)
          rps[f.g[p][35:34]] = 1'b1;
      s_flit_rps = $countones(rps);
      if (s_flit_rps != 0) begin
        cg_flit_rps.sample();
        fc_flit_rps.sample(int'(s_flit_rps), int'(s_dir));
      end
    end
    if (f.dir == AOU_L3_RX) sample_half_rps(f);
  endfunction

  // cg_half_rps, from the MsgStart bits and first granules of a flit the DUT
  // sent: a credited message's class is its type and its RP the wire RP field.
  function void sample_half_rps(aou_flit f);
    bit [3:0] rps[AOU_CC_NUM];
    for (int unsigned h = 0; h < AOU_GRANULES / AOU_HALF_G; h++) begin
      bit any = 1'b0;
      foreach (rps[c]) rps[c] = '0;
      for (int unsigned p = h * AOU_HALF_G; p < (h + 1) * AOU_HALF_G; p++) begin
        aou_cred_class_e c = aou_cred_class_of(f.g[p][39:36]);
        if (!f.msg_start[p] || c == AOU_CC_NONE) continue;
        rps[c][f.g[p][35:34]] = 1'b1;
        any = 1'b1;
      end
      if (!any) continue;
      s_half_multi = 0;
      foreach (rps[c]) begin
        s_half[c] = $countones(rps[c]);
        if (s_half[c] > 1) s_half_multi++;
      end
      cg_half_rps.sample();
      fc_half_rps.sample(int'(s_half[AOU_CC_WREQ]), int'(s_half[AOU_CC_RREQ]),
                         int'(s_half[AOU_CC_WDATA]), int'(s_half[AOU_CC_RDATA]),
                         int'(s_half[AOU_CC_WRESP]), int'(s_half_multi));
    end
  endfunction

  // Every credited message the model sent, in order: a WriteReq samples
  // cg_wr_order with the WriteData of its RP sent beyond what the earlier
  // WriteReqs account for (AXI4 has no write interleaving, so that data is its
  // own).
  function void sample_tx_write(aou_msg m);
    aou_msg_req r;
    int unsigned beats;
    if (m.msg_type inside {AOU_MT_WDATA, AOU_MT_WDATAF}) begin
      wf_sent[m.rp]++;
      return;
    end
    if (m.msg_type != AOU_MT_WREQ || !$cast(r, m)) return;
    beats = int'(r.len) + 1;
    s_wf_ahead = (wf_sent[m.rp] > wf_owed[m.rp]) ? wf_sent[m.rp] - wf_owed[m.rp] : 0;
    if (s_wf_ahead > beats) s_wf_ahead = beats;
    s_wf_whole = s_wf_ahead == beats;
    s_wf_others = 0;
    foreach (wf_sent[o])
      if (s_wf_ahead != 0 && o != int'(m.rp) && wf_sent[o] > wf_owed[o]) s_wf_others++;
    s_rp = int'(m.rp);
    wf_owed[m.rp] += beats;
    cg_wr_order.sample();
    fc_wr_order.sample(int'(s_wf_ahead), int'(s_wf_whole), int'(s_rp), int'(s_wf_others));
  endfunction

  // The link was lost under the model: what was in flight is gone.
  function void reset_wr_order();
    foreach (wf_sent[r]) begin
      wf_sent[r] = 0;
      wf_owed[r] = 0;
    end
  endfunction

  // Every CrdtGrant with credit that flit f of ours carries, by its Misc slot
  // (half * 2 + the Misc messages other than Activation starting before it
  // in that half) and by its place among every Misc message starting in the flit
  // (0-3; GRANT_AT_G47 when it starts in the last granule, where a receiver
  // takes it with the next flit). fdi_bytes: the FDI's beat width (0: unknown).
  function void sample_grant_slots(aou_flit f, int unsigned fdi_bytes);
    aou_msg_crdtgrant g;
    foreach (f.msgs[i]) begin
      int unsigned h;
      int unsigned k = 0;
      int unsigned o = 0;
      if (!$cast(g, f.msgs[i]) || !g.any_nonzero() || g.start_flit != int'(f.seq)) continue;
      h = g.start_granule / AOU_HALF_G;
      foreach (f.msgs[j]) begin
        aou_msg_act a;
        if (j == i || !f.msgs[j].is_misc() || f.msgs[j].start_flit != int'(f.seq) ||
            f.msgs[j].start_granule >= g.start_granule)
          continue;
        o++;
        if (!$cast(a, f.msgs[j]) && f.msgs[j].start_granule / AOU_HALF_G == h) k++;
      end
      s_slot = h * 2 + k;
      s_ord = (g.start_granule == 2 * AOU_HALF_G - 1) ? GRANT_AT_G47 : o;
      s_fdi = fdi_bytes;
      cg_grant_slot.sample();
      fc_grant_slot.sample(int'(s_slot), int'(s_ord), int'(s_fdi));
    end
  endfunction

  function void sample_crd_enc(aou_cred_class_e cls, bit [2:0] enc, aou_l3_dir_e dir);
    s_cls = int'(cls);
    s_enc = int'(enc);
    s_dir = int'(dir);
    cg_crd_enc.sample();
    fc_crd_enc.sample(int'(s_cls), int'(s_enc), int'(s_dir));
  endfunction

  // dir: of the ReadData.
  function void sample_rd_size(bit [2:0] arsize, bit [1:0] dlength, aou_l3_dir_e dir);
    s_arsize = int'(arsize);
    s_dlen = int'(dlength);
    s_dir = int'(dir);
    cg_rd_size.sample();
    fc_rd_size.sample(int'(s_arsize), int'(s_dlen), int'(s_dir));
  endfunction

  // after_own: the sender's own DeactivateReq went before the message.
  // crdt_rsp: a ReadData or WriteResp credit grant instead of a message;
  // crdt_req: a WriteReq, ReadReq or WriteData one.
  function void sample_deact_traffic(aou_cred_class_e cls, bit after_own, aou_l3_dir_e dir,
                                     bit crdt_rsp = 1'b0, bit crdt_req = 1'b0);
    s_cls = crdt_rsp ? DEACT_CRDT_RSP : crdt_req ? DEACT_CRDT_REQ : int'(cls);
    s_when = int'(after_own);
    s_dir = int'(dir);
    cg_deact_traffic.sample();
    fc_deact_traffic.sample(int'(s_cls), int'(s_when), int'(s_dir));
  endfunction

  // deact: a deactivation (else an activation); who: 0 the DUT first, 1 the
  // remote die first, 2 crossing.
  function void sample_act_order(bit deact, int unsigned who);
    s_hs = int'(deact);
    s_who = who;
    cg_act_order.sample();
    fc_act_order.sample(int'(s_hs), int'(s_who));
  endfunction

  function void sample_credit(int unsigned ev, aou_cred_class_e cls, aou_l3_dir_e dir);
    s_ev = ev;
    s_cls = int'(cls);
    s_dir = int'(dir);
    cg_credit.sample();
    fc_credit.sample(int'(s_ev), int'(s_cls), int'(s_dir));
  endfunction
endclass
