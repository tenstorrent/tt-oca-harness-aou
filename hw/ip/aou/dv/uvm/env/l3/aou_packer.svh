// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Messages -> flits for the model's TX direction (spec 4.4, 6). Per flit:
//   1. the continuation of a message that spans from the previous flit, at G0;
//   2. an Activation message, only at G0 and at most one per flit, sharing
//      the flit only with what 4.4 (v0.9 draft) permits and the policy's
//      act_share_pct asks for: the initial CrdtGrant after an ActivateAck (or
//      an ActivateReq that follows our Ack), responses after a DeactivateReq;
//   3. returned credits: the initial CrdtGrant after our ActivateAck, then
//      header MsgCredit and/or CrdtGrant per the policy, or (grant_spread_pct)
//      CrdtGrants spread over both halves of the flit, placed between the
//      messages of step 4;
//   4. credited messages whose class has credit for every granule (consumed
//      at the start) and whose class the link state allows (once our
//      DeactivateReq is queued, no request, and WriteData only for WriteReqs
//      already sent),
//      oldest first with requests and responses ahead of ReadData/WriteData
//      (bulk_last),
//      or in random order across (RP, class) queues, never reordered within one;
//      WriteData and ReadData in turn while both wait (data_alternate);
//      a WriteReq the policy picked for wdata_first waits while its own
//      WriteData goes ahead of it (held()).
// The policy object shapes the layout; injection fields corrupt one flit.
class aou_packer extends uvm_object;
  `uvm_object_utils(aou_packer)

  localparam int NQ = AOU_RP_MAX * AOU_CC_NUM;

  aou_l3_cfg     cfg;
  aou_credit_mgr crd;
  aou_link_ctrl  lnk;

  aou_msg        q[NQ][$];
  int unsigned   qs[NQ][$];
  aou_msg        misc_q[$];
  int unsigned   misc_s[$];
  int unsigned   submit_cnt;
  // WriteData first (pol.wdata_first_pct): per q[] entry, how many of a
  // WriteReq's own WriteData messages go before it (0: none). Per RP, the
  // WriteData messages placed and the ones the placed WriteReqs account for;
  // AXI4 has no write interleaving, so the excess is the head WriteReq's own.
  int unsigned   wf_tgt[NQ][$];
  int unsigned   wd_placed[AOU_RP_MAX];
  int unsigned   wd_owed[AOU_RP_MAX];

  aou_granule_t  carry_g[$];
  aou_msg        carry_msg;
  // The carry is a late CrdtGrant cut on purpose (cfg.cut_late_grant): no
  // flit goes until a link down drops it (drop_carry()). cut_flit is the flit
  // that carries its first half; cut_sent: that flit reached the DUT
  // (aou_l3_model::flit_delivered()).
  bit            hold_carry;
  aou_flit       cut_flit;
  bit            cut_sent;
  int unsigned   flit_cnt;
  // The bulk data message placed last was a ReadData (pol.data_alternate).
  // A new or reset packer starts as if a WriteData went last, so with both
  // kinds waiting its first data message is the oldest ReadData.
  bit            last_data_rd;
  // While building a DeactivateReq's flit that shares (pol.act_share_pct):
  // pick() and pick_fit() offer WriteResp and ReadData only.
  bit            rsp_only;

  // One-shot injections applied to the next flit built.
  int            inj_flip_start = -1;   // invert MsgStart[k]
  int            inj_fdid = -1;
  int            inj_msg_credit = -1;   // raw 16-bit MsgCredit
  int            inj_hdr_rsvd = -1;     // protocol-header RsvdZero bits (AOU-R1)
  bit            inj_empty;             // an empty flit even with a carry pending

  function new(string name = "aou_packer");
    super.new(name);
  endfunction

  function void push(aou_msg m);
    aou_msg_act a;
    if ($cast(a, m)) begin
      lnk.out_q.push_back(a);
      return;
    end
    if (m.cred_class() == AOU_CC_NONE) begin
      misc_q.push_back(m);
      misc_s.push_back(submit_cnt++);
    end else begin
      int unsigned i = int'(m.rp) * AOU_CC_NUM + m.cred_class();
      q[i].push_back(m);
      qs[i].push_back(submit_cnt++);
      wf_tgt[i].push_back(wdata_first_tgt(m));
    end
  endfunction

  // How many of WriteReq m's WriteData messages the policy sends before it.
  function int unsigned wdata_first_tgt(aou_msg m);
    aou_msg_req r;
    int unsigned beats;
    if (m.msg_type != AOU_MT_WREQ || cfg.pol.wdata_first_pct == 0 || m.ignore_state ||
        m.ignore_credits || !$cast(r, m))
      return 0;
    if ($urandom_range(99) >= cfg.pol.wdata_first_pct) return 0;
    beats = int'(r.len) + 1;
    if (cfg.pol.wdata_first_beats == 0) return $urandom_range(1, beats);
    return (cfg.pol.wdata_first_beats < beats) ? cfg.pol.wdata_first_beats : beats;
  endfunction

  // q[i]'s head is a WriteReq waiting for its own WriteData to go first:
  // fewer than its target have been placed and the RP's next WriteData can go
  // now. Once that data can't go (no WDATA credit, nothing queued) the
  // WriteReq goes, so the order never waits on credit the DUT returns only
  // after the WriteReq has arrived (its RX W FIFO holds the early data).
  // A WriteReq on an RP of pol.hold_wreq_rps is held whatever its data does,
  // and WriteResps while the env batches them (pol.hold_wresp, ENABLED only).
  function bit held(int i);
    int unsigned rp;
    int unsigned d;
    int unsigned own;
    rp = i / AOU_CC_NUM;
    if (i % AOU_CC_NUM == int'(AOU_CC_WREQ) && cfg.pol.hold_wreq_rps[rp]) return 1'b1;
    if (i % AOU_CC_NUM == int'(AOU_CC_WRESP) && cfg.pol.hold_wresp &&
        lnk.state == AOU_LS_ENABLED && !lnk.want_deact)
      return 1'b1;
    if (wf_tgt[i].size() == 0 || wf_tgt[i][0] == 0) return 1'b0;
    d = rp * AOU_CC_NUM + int'(AOU_CC_WDATA);
    own = (wd_placed[rp] > wd_owed[rp]) ? wd_placed[rp] - wd_owed[rp] : 0;
    return own < wf_tgt[i][0] && q[d].size() > 0 && eligible(q[d][0]);
  endfunction

  function int unsigned queued_wresps();
    int unsigned n = 0;
    for (int unsigned r = 0; r < AOU_RP_MAX; r++)
      n += q[r * AOU_CC_NUM + int'(AOU_CC_WRESP)].size();
    return n;
  endfunction

  function int unsigned queued_msgs();
    int unsigned n = misc_q.size();
    foreach (q[i]) n += q[i].size();
    return n;
  endfunction

  function void flush();
    foreach (q[i]) begin
      q[i].delete();
      qs[i].delete();
      wf_tgt[i].delete();
    end
    foreach (wd_placed[r]) begin
      wd_placed[r] = 0;
      wd_owed[r] = 0;
    end
    misc_q.delete();
    misc_s.delete();
    last_data_rd = 1'b0;
  endfunction

  // The half of a message not yet sent goes with the link (or a reset).
  function void drop_carry();
    carry_g.delete();
    carry_msg = null;
    hold_carry = 1'b0;
    cut_flit = null;
    cut_sent = 1'b0;
  endfunction

  // The link state lets credited message m go. Once our DeactivateReq is queued
  // or sent no new request goes (lnk.can_send()), but the data of a request
  // already sent still does (AoU v0.8 8.4). WriteData therefore goes only while a
  // WriteReq already placed on its RP is owed data; otherwise it belongs to a
  // write whose WriteReq is held, and waits with it for the next activation.
  function bit link_open(aou_msg m);
    if (m.ignore_state) return 1'b1;
    if (!lnk.can_send(m.cred_class())) return 1'b0;
    return m.cred_class() != AOU_CC_WDATA ||
           !lnk.deact_released() || wd_placed[m.rp] < wd_owed[m.rp];
  endfunction

  function bit eligible(aou_msg m);
    aou_cred_class_e c = m.cred_class();
    if (m.cred_class() == AOU_CC_NONE)
      return m.ignore_state || !(lnk.state inside {AOU_LS_DISABLED, AOU_LS_ERROR});
    if (!link_open(m)) return 1'b0;
    if (cfg.pol.hold_credited) return 1'b0;
    return m.ignore_credits || crd.tx_can(int'(m.rp), c, m.num_granules());
  endfunction

  // The head of queue i waits for the DUT's credit and for nothing else.
  function bit credit_blocked(int i);
    aou_msg m;
    if (q[i].size() == 0) return 1'b0;
    m = q[i][0];
    return m.cred_class() != AOU_CC_NONE && link_open(m) && !cfg.pol.hold_credited &&
           !eligible(m);
  endfunction

  function bit adv_any();
    return lnk.can_advertise(1'b0) || lnk.can_advertise(1'b1);
  endfunction

  // Whether build() has anything to put in a flit.
  function bit has_work();
    if (hold_carry) return 1'b0;
    if (inj_empty) return 1'b1;
    // ERROR transmits nothing (v0.8 8.3.3).
    if (lnk.state == AOU_LS_ERROR) return 1'b0;
    if (carry_g.size() > 0 || lnk.out_q.size() > 0) return 1'b1;
    if (lnk.grant_due && adv_any() &&
        crd.rx_has_pending(lnk.can_advertise(1'b0), lnk.can_advertise(1'b1))) return 1'b1;
    if (cfg.pol.credit_only_flits &&
        crd.rx_has_pending(lnk.can_advertise(1'b0), lnk.can_advertise(1'b1))) return 1'b1;
    if (misc_q.size() > 0 && eligible(misc_q[0])) return 1'b1;
    foreach (q[i]) if (q[i].size() > 0 && eligible(q[i][0]) && !held(i)) return 1'b1;
    return 1'b0;
  endfunction

  // The eligible queue head (q[] index, NQ for misc_q) with the most granules
  // that still fit in `room`, or -1.
  function int pick_fit(int unsigned misc_half_cnt, int unsigned room);
    int best = -1;
    int unsigned best_len;
    foreach (q[i]) begin
      if (q[i].size() > 0 && eligible(q[i][0]) && !held(i) && offered(q[i][0]) &&
          q[i][0].num_granules() <= room && (best < 0 || q[i][0].num_granules() > best_len)) begin
        best = i;
        best_len = q[i][0].num_granules();
      end
    end
    if (!rsp_only && misc_q.size() > 0 && eligible(misc_q[0]) &&
        misc_half_cnt < cfg.pol.misc_per_half_max &&
        misc_q[0].num_granules() <= room && (best < 0 || misc_q[0].num_granules() > best_len))
      best = NQ;
    return best;
  endfunction

  function bit offered(aou_msg m);
    return !rsp_only || m.cred_class() inside {AOU_CC_WRESP, AOU_CC_RDATA};
  endfunction

  // Index of the next message to place: a q[] index, NQ for misc_q, or -1.
  function int pick(int unsigned misc_half_cnt);
    int cand[$];
    int unsigned best_s;
    int best = -1;
    // The oldest candidate of the data kind that was not sent last.
    int unsigned turn_s;
    int turn = -1;
    int turn_cls = last_data_rd ? int'(AOU_CC_WDATA) : int'(AOU_CC_RDATA);
    foreach (q[i]) begin
      if (q[i].size() > 0) begin
        if (eligible(q[i][0])) begin
          if (!held(i) && offered(q[i][0])) cand.push_back(i);
        end
      end
    end
    if (!rsp_only && misc_q.size() > 0 && eligible(misc_q[0]) &&
        misc_half_cnt < cfg.pol.misc_per_half_max)
      cand.push_back(NQ);
    if (cand.size() == 0) return -1;
    if (cfg.pol.random_order) return cand[$urandom_range(0, cand.size() - 1)];
    if (cfg.pol.bulk_last) begin
      int ctl[$] = cand.find(c) with (c == NQ || !(c % AOU_CC_NUM inside
                                       {int'(AOU_CC_WDATA), int'(AOU_CC_RDATA)}));
      if (ctl.size() > 0) cand = ctl;
    end
    foreach (cand[k]) begin
      int unsigned s = (cand[k] == NQ) ? misc_s[0] : qs[cand[k]][0];
      if (best < 0 || s < best_s) begin
        best = cand[k];
        best_s = s;
      end
      if (cand[k] != NQ && cand[k] % AOU_CC_NUM == turn_cls && (turn < 0 || s < turn_s)) begin
        turn = cand[k];
        turn_s = s;
      end
    end
    // Data kinds in turn: only a pick that falls on bulk data is changed, and
    // only for the other kind's oldest message, so a kind that waits alone
    // goes exactly as without the policy. So does every request and response
    // with bulk_last (the default): they were taken ahead of the data above.
    // Without bulk_last a request or response still goes once it is the
    // oldest candidate, but while data older than it waits, data of the other
    // kind queued after it can go ahead of it, at most one such message per
    // older data message: it leaves later, never starves. A WriteData can
    // then also leave before its own WriteReq, which AoU v0.8 does not forbid.
    if (cfg.pol.data_alternate && turn >= 0 && best != NQ &&
        best % AOU_CC_NUM inside {int'(AOU_CC_WDATA), int'(AOU_CC_RDATA)})
      return turn;
    return best;
  endfunction

  // Place m at granule gp; what does not fit becomes the carry.
  function void place(aou_flit f, aou_msg m, int unsigned gp);
    aou_granule_t g[$];
    aou_cred_class_e c = m.cred_class();
    m.dir = AOU_L3_TX;
    // Random FLEX to the DUT (aou_packer_policy::prof_pct): the low 12 bits,
    // FLEX[15:12] 0 for a v0.7 receiver. Not on a message whose sender chose
    // the FLEX (flex_fixed: the remote AXI agents' USER, checked at the DUT's
    // AXI ports by aou_t1_attr_chk).
    if (c != AOU_CC_NONE && !m.flex_fixed && cfg.pol.prof_pct != 0 &&
        $urandom_range(99) < cfg.pol.prof_pct)
      m.flex[11:0] = 12'($urandom());
    m.to_granules(g);
    f.msg_start[gp] = 1'b1;
    foreach (g[i]) begin
      if (gp + i < AOU_GRANULES) f.g[gp+i] = g[i];
      else carry_g.push_back(g[i]);
    end
    m.start_flit = f.seq;
    m.start_granule = gp;
    m.span_flits = (carry_g.size() > 0) ? 2 : 1;
    if (carry_g.size() > 0) carry_msg = m;
    if (c != AOU_CC_NONE) crd.tx_consume(int'(m.rp), c, g.size());
    count_write(m);
    f.msgs.push_back(m);
  endfunction

  function void count_write(aou_msg m);
    aou_msg_req r;
    if (m.msg_type inside {AOU_MT_WDATA, AOU_MT_WDATAF}) wd_placed[m.rp]++;
    else if (m.msg_type == AOU_MT_WREQ && $cast(r, m)) wd_owed[m.rp] += int'(r.len) + 1;
  endfunction

  // A CrdtGrant of a spread flit (pol.grant_spread_pct) at granule gp: part
  // of the credit due, or all of it when last (the flit's last one). Returns 0,
  // and places nothing, when no credit is left to carry.
  function bit place_spread(aou_flit f, int unsigned gp, bit last);
    aou_msg_crdtgrant g = aou_msg_crdtgrant::type_id::create("g");
    bit req_ok = lnk.can_advertise(1'b0);
    bit rsp_ok = lnk.can_advertise(1'b1);
    if (!(last ? crd.take_grant(g, req_ok, rsp_ok) : crd.take_grant_part(g, req_ok, rsp_ok)))
      return 1'b0;
    place(f, g, gp);
    return 1'b1;
  endfunction

  // Misc messages other than Activation already in the half-flits that a
  // message of len granules starting at sg would occupy: the larger count of
  // the two when it crosses G23/G24, since AOU-R7 counts a crossing message in
  // both halves (the bench's strict reading of AoU v0.8 4.4). One continuing
  // from G47 into the next flit's G0 counts there too: build() starts that
  // flit's first-half count at 1.
  function int unsigned misc_at(int unsigned mh[2], int unsigned sg, int unsigned len);
    int unsigned h = sg / AOU_HALF_G;
    if (h == 0 && sg + len > AOU_HALF_G && mh[1] > mh[0]) return mh[1];
    return mh[h];
  endfunction

  // Counts a Misc message of len granules at sg in every half it occupies.
  function void add_misc(ref int unsigned mh[2], input int unsigned sg, int unsigned len);
    mh[sg / AOU_HALF_G]++;
    if (sg < AOU_HALF_G && sg + len > AOU_HALF_G) mh[1]++;
  endfunction

  // The length of the Misc queue's head (a CrdtGrant's when it is empty).
  function int unsigned misc_len();
    return (misc_q.size() > 0) ? misc_q[0].num_granules() : 2;
  endfunction

  // A spread CrdtGrant goes at sg, in a half that still wants one (left) and
  // has a Misc slot free (misc), before the next message of len granules: on a
  // coin flip, or when that message would leave it no room in this half. It
  // stays inside its half.
  function bit spread_here(int unsigned sg, int unsigned len, int unsigned left,
                           int unsigned misc);
    int unsigned hend = (sg / AOU_HALF_G + 1) * AOU_HALF_G;
    if (left == 0 || misc >= cfg.pol.misc_per_half_max || sg + 2 > hend) return 1'b0;
    return sg + len + 2 > hend || $urandom_range(0, 1) == 0;
  endfunction

  function aou_msg_crdtgrant mk_grant();
    aou_msg_crdtgrant g = aou_msg_crdtgrant::type_id::create("g");
    if (!crd.take_grant(g, lnk.can_advertise(1'b0), lnk.can_advertise(1'b1))) return null;
    return g;
  endfunction

  function aou_flit build();
    aou_flit f = aou_flit::type_id::create("f");
    int unsigned gp;
    int unsigned nmsgs;
    int unsigned misc_half[2];
    bit alone;          // an Activation message at G0: nothing else unless shared below
    bit share_grant;    // ... except the initial CrdtGrant (after our ActivateAck)
    bit share_rsp;      // ... except WriteResp/ReadData (after our DeactivateReq)
    bit first_new = 1'b1;
    int last_wreq_rp = -1;   // RP of a WriteReq just placed, else -1
    bit span_grant;     // this flit's CrdtGrant goes at G47 (pol.grant_span_pct)
    bit cut;            // ... and is late credit whose continuation is held (cfg.cut_late_grant)
    bit spread;         // this flit's credit goes in CrdtGrants over both halves
    int unsigned spread_left[2];   // ... still to place in each half
    aou_cred_method_e meth = cfg.pol.cred_method;
    f.seq = flit_cnt++;
    f.dir = AOU_L3_TX;
    f.fdid = cfg.fdid;
    f.fh[0] = cfg.fh_byte0;

    if (inj_empty || (carry_g.size() == 0 && cfg.pol.empty_flit_pct != 0 &&
                      $urandom_range(0, 99) < cfg.pol.empty_flit_pct)) begin
      inj_empty = 1'b0;
      apply_inj(f);
      return f;
    end

    if (carry_g.size() > 0) begin
      aou_msg_act ca;
      foreach (carry_g[i]) f.g[i] = carry_g[i];
      f.carry_in = carry_g.size();
      gp = carry_g.size();
      // A Misc message other than Activation continuing from G47 (a spanning
      // CrdtGrant) occupies G0, so AOU-R7 counts it in this half too.
      if (carry_msg != null && carry_msg.is_misc() && !$cast(ca, carry_msg)) misc_half[0] = 1;
      carry_g.delete();
      carry_msg = null;
    end

    if (gp == 0 && lnk.out_q.size() > 0 && lnk.state != AOU_LS_ERROR &&
        !(cfg.act_req_after_grant && lnk.grant_due && adv_any())) begin
      aou_msg_act a = lnk.out_q.pop_front();
      place(f, a, 0);
      lnk.on_sent(a);
      gp = a.num_granules();
      nmsgs++;
      alone = 1'b1;   // 4.4: nothing else in an Activation's flit, except:
      if (!a.ignore_state && cfg.pol.act_share_pct != 0 &&
          $urandom_range(0, 99) < int'(cfg.pol.act_share_pct)) begin
        // The initial CrdtGrant: on_sent() has just set grant_due after our Ack;
        // after our Req it is still due only when our Ack went first (ack_first)
        // without it, and adv_any() below keeps it behind our Ack (AOU-R29).
        share_grant = a.op inside {AOU_ACT_ACK, AOU_ACT_REQ};
        share_rsp = a.op == AOU_DEACT_REQ;     // responses still go after it (8.4)
      end
    end

    if (meth == AOU_CRM_MIXED) meth = aou_cred_method_e'($urandom_range(0, 2));
    // All of the late credit goes in the one CrdtGrant at G47, none in the header.
    cut = cfg.cut_late_grant && !alone && lnk.late_window();
    if (cut) meth = AOU_CRM_GRANT;
    span_grant = cut || (cfg.pol.grant_span_pct != 0 && !alone &&
                         $urandom_range(0, 99) < int'(cfg.pol.grant_span_pct));
    // Spread flits only once the initial CrdtGrant has gone (it stays one
    // message), and only with credit due; the random draws are made only then,
    // so a seed without the policy builds its flits as before.
    if (cfg.pol.grant_spread_pct > 0 && !alone && !cut && !lnk.grant_due && adv_any() &&
        crd.rx_has_pending(lnk.can_advertise(1'b0), lnk.can_advertise(1'b1)) &&
        $urandom_range(0, 99) < cfg.pol.grant_spread_pct) begin
      int unsigned room0 = cfg.pol.misc_per_half_max;
      spread = 1'b1;
      span_grant = 1'b0;
      // A carry from the previous flit may fill most of the first half, or
      // take one of its Misc slots.
      if (gp + 2 > AOU_HALF_G || misc_half[0] >= room0) room0 = 0;
      else room0 -= misc_half[0];
      spread_left[0] = $urandom_range(0, 2);
      spread_left[1] = $urandom_range(1, 2);
      if (spread_left[0] > room0) spread_left[0] = room0;
      if (spread_left[1] > cfg.pol.misc_per_half_max) spread_left[1] = cfg.pol.misc_per_half_max;
    end
    if (adv_any() && (!alone || share_grant) && lnk.grant_due && gp + 2 <= AOU_GRANULES) begin
      aou_msg_crdtgrant g = mk_grant();
      lnk.grant_due = 1'b0;
      if (g != null) begin
        place(f, g, gp);
        gp += 2;
        nmsgs++;
        add_misc(misc_half, gp - 2, 2);
      end
    end
    if (adv_any() && !lnk.grant_due && !spread) begin
      bit [15:0] mc;
      if (meth != AOU_CRM_GRANT &&
          crd.take_hdr(mc, lnk.can_advertise(1'b0), lnk.can_advertise(1'b1)))
        f.msg_credit = mc;
      if ((meth == AOU_CRM_GRANT || (cfg.pol.cred_method == AOU_CRM_MIXED &&
                                     $urandom_range(0, 3) == 0)) &&
          !alone && !span_grant && carry_g.size() == 0 && gp < AOU_GRANULES &&
          misc_at(misc_half, gp, 2) < cfg.pol.misc_per_half_max) begin
        aou_msg_crdtgrant g = mk_grant();
        if (g != null) begin
          add_misc(misc_half, gp, 2);
          place(f, g, gp);
          gp += 2;
          nmsgs++;
        end
      end
    end

    rsp_only = share_rsp;
    while ((!alone || share_rsp) && gp < AOU_GRANULES && carry_g.size() == 0) begin
      int idx;
      aou_msg m;
      int unsigned len;
      int unsigned sg = gp;
      bit at_max = cfg.pol.max_msgs_per_flit != 0 && nmsgs >= cfg.pol.max_msgs_per_flit;
      // At the limit, only the WriteData of a WriteReq just placed may still go.
      if (at_max && !(cfg.pol.wreq_wdata_pair && last_wreq_rp >= 0)) break;
      if (cfg.pol.hole_pct != 0 && $urandom_range(0, 99) < cfg.pol.hole_pct)
        sg += $urandom_range(1, cfg.pol.max_hole);
      if (first_new && cfg.pol.start_granule >= 0 && sg <= cfg.pol.start_granule)
        sg = cfg.pol.start_granule;
      if (sg >= AOU_GRANULES) break;
      idx = pick(misc_at(misc_half, sg, misc_len()));
      if (idx < 0) break;
      m = (idx == NQ) ? misc_q[0] : q[idx][0];
      // Its RP's next WriteData (the model sends an RP's write data in order).
      if (at_max && (m.cred_class() != AOU_CC_WDATA || int'(m.rp) != last_wreq_rp)) break;
      len = m.num_granules();
      if (spread && spread_here(sg, len, spread_left[sg / AOU_HALF_G],
                                misc_half[sg / AOU_HALF_G])) begin
        int unsigned h = sg / AOU_HALF_G;
        if (place_spread(f, sg, spread_left[0] + spread_left[1] == 1)) begin
          spread_left[h]--;
          misc_half[h]++;
          gp = sg + 2;
          continue;
        end
        spread = 1'b0;   // nothing left to carry
      end
      if (cfg.pol.best_fit && sg + len > AOU_GRANULES) begin
        int alt = pick_fit(misc_at(misc_half, sg, misc_len()), AOU_GRANULES - sg);
        if (alt >= 0) begin
          idx = alt;
          m = (idx == NQ) ? misc_q[0] : q[idx][0];
          len = m.num_granules();
        end
      end
      if (cfg.pol.split_at > 0 && len > cfg.pol.split_at &&
          sg <= AOU_GRANULES - cfg.pol.split_at)
        sg = AOU_GRANULES - cfg.pol.split_at;
      if (!cfg.pol.allow_span && sg + len > AOU_GRANULES) break;
      if (idx == NQ) begin
        void'(misc_q.pop_front());
        void'(misc_s.pop_front());
        add_misc(misc_half, sg, len);
      end else begin
        void'(q[idx].pop_front());
        void'(qs[idx].pop_front());
        void'(wf_tgt[idx].pop_front());
      end
      place(f, m, sg);
      if (m.cred_class() inside {AOU_CC_WDATA, AOU_CC_RDATA})
        last_data_rd = m.cred_class() == AOU_CC_RDATA;
      gp = sg + len;
      nmsgs++;
      first_new = 1'b0;
      last_wreq_rp = (m.msg_type == AOU_MT_WREQ) ? int'(m.rp) : -1;
    end
    rsp_only = 1'b0;
    // Spread CrdtGrants still to place: after the last message, or in an empty
    // stretch of their half (4.4 allows empty granules before a message).
    for (int unsigned h = 0; h < 2; h++) begin
      while (spread && spread_left[h] > 0 && carry_g.size() == 0 &&
             misc_half[h] < cfg.pol.misc_per_half_max) begin
        int unsigned at = (gp > h * AOU_HALF_G) ? gp : h * AOU_HALF_G + $urandom_range(0, 8);
        if (at + 2 > (h + 1) * AOU_HALF_G ||
            !place_spread(f, at, spread_left[0] + spread_left[1] == 1))
          break;
        spread_left[h]--;
        misc_half[h]++;
        gp = at + 2;
      end
    end
    // Empty CrdtGrants go before the spanning one below, so the last half-flit can carry
    // an empty grant and then the grant at G47 as its second Misc message (AoU v0.8
    // allows two Misc messages per half-flit). When a spanning grant will follow (credit to
    // advertise), they start in the second half, after empty granules, so the pair shares a half.
    if (span_grant && cfg.pol.zero_grants > 0 && gp < AOU_HALF_G && !alone && adv_any() &&
        !lnk.grant_due && carry_g.size() == 0 &&
        crd.rx_has_pending(lnk.can_advertise(1'b0), lnk.can_advertise(1'b1)))
      gp = AOU_HALF_G;
    for (int unsigned z = 0; z < cfg.pol.zero_grants; z++) begin
      aou_msg_crdtgrant zg;
      // A CrdtGrant, even an empty one, only once we may advertise (AOU-R29).
      if (alone || !adv_any() || lnk.grant_due || carry_g.size() > 0 || gp + 2 > AOU_GRANULES ||
          misc_at(misc_half, gp, 2) >= cfg.pol.misc_per_half_max) break;
      // Leave G47 free for the spanning grant, and a Misc slot of the second
      // half (the empty grants start there when it comes).
      if (span_grant && (gp + 2 > AOU_GRANULES - 1 ||
                         misc_half[1] + 1 >= cfg.pol.misc_per_half_max))
        break;
      zg = aou_msg_crdtgrant::type_id::create("zg");
      add_misc(misc_half, gp, 2);
      place(f, zg, gp);
      gp += 2;
    end
    // The flit's CrdtGrant at G47, continuing in G0 of the next flit.
    if (span_grant && adv_any() && !lnk.grant_due && carry_g.size() == 0 &&
        gp < AOU_GRANULES && misc_half[1] < cfg.pol.misc_per_half_max) begin
      aou_msg_crdtgrant g = mk_grant();
      if (g != null) begin
        misc_half[1]++;
        place(f, g, AOU_GRANULES - 1);
        gp = AOU_GRANULES;
        nmsgs++;
        hold_carry = cut;
        if (cut) begin
          cut_flit = f;
          `uvm_info(get_type_name(), "late CrdtGrant at G47, its continuation held", UVM_LOW)
        end
      end
    end
    apply_inj(f);
    return f;
  endfunction

  function void apply_inj(aou_flit f);
    if (inj_flip_start >= 0) begin
      f.msg_start[inj_flip_start] = ~f.msg_start[inj_flip_start];
      inj_flip_start = -1;
    end
    if (inj_fdid >= 0) begin
      f.fdid = 2'(inj_fdid);
      inj_fdid = -1;
    end
    if (inj_hdr_rsvd >= 0) begin
      f.hdr_rsvd = 14'(inj_hdr_rsvd);
      inj_hdr_rsvd = -1;
    end
    if (inj_msg_credit >= 0) begin
      f.msg_credit = 16'(inj_msg_credit);
      inj_msg_credit = -1;
    end
  endfunction
endclass
