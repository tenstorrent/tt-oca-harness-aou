// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The remote die's protocol layer without any component plumbing, so unit
// tests can drive it directly and two instances can talk to each other.
// rx_flit() takes a DUT flit; get_tx_flit() blocks until a flit to the DUT
// is ready. Decoded DUT messages queue on rx_q; consumers dequeue them with
// consume(), which frees their granules in the modelled RX buffer.
class aou_l3_model extends uvm_object;
  `uvm_object_utils(aou_l3_model)

  aou_l3_cfg      cfg;
  aou_l3_rule_chk chk;
  aou_credit_mgr  crd;
  aou_link_ctrl   lnk;
  aou_packer      pk;
  aou_unpacker    rx_unp;
  aou_unpacker    tx_unp;
  aou_l3_cov      cov;

  uvm_event       work_ev;
  int unsigned    work_gen;
  aou_msg         rx_q[$];
  uvm_event       rx_ev;
  aou_msg         tx_sent_q[$];      // messages placed in flits, for ap_tx_msg
  aou_flit        tx_flit_q[$];      // flits built, for ap_tx_flit

  // Outstanding requests are indexed by our plane. Messages we send carry the
  // DUT's plane (dest_rp[our plane], MAS 3.10.2); messages the DUT sends carry
  // ours, since the DUT's DEST_RP is the inverse map.
  // Requests we issued and still await a response for, per RP.
  int unsigned    our_wr_out[AOU_RP_MAX];
  int unsigned    our_rd_out[AOU_RP_MAX];
  // ARSIZE of our ReadReqs per (RP, ID), for AOU-R13.
  bit [2:0]       our_rd_size[int][$];
  // ARSIZE of the DUT's ReadReqs per (RP, ID), for coverage of the ReadData
  // we answer with (cg_rd_size); kept only with coverage on.
  bit [2:0]       dut_rd_size[int][$];
  // DUT requests we still owe a response for, per RP (AOU-R33).
  int unsigned    dut_wr_out[AOU_RP_MAX];
  int unsigned    dut_rd_out[AOU_RP_MAX];
  // Of those, the ones received once our DeactivateReq was queued and before
  // the DUT's: the DUT may still send requests then (8.4), and must wait for
  // their answers before its DeactivateReq. Counted apart so an AOU-R33
  // report says which kind it was. Responses come off these first, so they
  // never include a request we had before that point.
  int unsigned    dut_wr_late[AOU_RP_MAX];
  int unsigned    dut_rd_late[AOU_RP_MAX];

  int unsigned    tx_flits;
  int unsigned    rx_flits;
  int unsigned    rx_msgs;
  int unsigned    tx_msgs;
  // What our flits carried, kept whether or not coverage is on, for tests
  // whose intent depends on it: flits that start an Activation message, by
  // layout (aou_l3_cov::act_layout(): alone, or shared with a CrdtGrant or
  // responses), and CrdtGrant messages sent. Never reset.
  int unsigned    tx_act_layout[8];
  int unsigned    tx_grants;
  int             grant_epoch = -1;  // lnk.epoch of the DUT's last CrdtGrant
  // The flit being received carries the DUT's DeactivateAck (peer_adv_ok) or
  // its DeactivateReq (T1-C45).
  bit             dut_dack_flit;
  bit             dut_dreq_flit;
  // T1-C45: the DUT's DeactivateReq / DeactivateAck of this deactivation came
  // in an earlier flit, and whether that DeactivateReq was the one a
  // DEACTIVATE_FORCE write sends. Held past DISABLED (the DUT may still be in
  // DEACTIVATE, lnk.peer_late) until the DUT's next ActivateReq or ActivateAck,
  // or a reset.
  bit             dut_dreq_done;
  bit             dut_dack_done;
  bit             dut_dreq_forced;
  // What the DUT has received of what we built. The counters above and the
  // credit manager move when a flit is built; the DUT has the flit only once L1
  // has delivered it, after gaps, stalls and cancelled copies, or never if the
  // link goes down first. With dlv_en (the integrator calls flit_delivered()),
  // AOU-R16 is also judged from delivery, on what the FDI pins prove: credit
  // whose flit began after the beat with the start of the DUT message that spent
  // it. That needs the flit's delivery, so it is reported at that point. A grant
  // already delivered when the DUT's flit is complete is not judged this way, so
  // credit spent early in a DUT flit that is stalled across a whole grant flit is
  // missed. What is lost with the link was never delivered and is not judged.
  bit             dlv_en = 1'b0;
  aou_flit        dlv_q[$];       // flits built and not delivered yet
  time            dreq_t;         // when the beat with the DUT's DeactivateReq was taken (T1-L60)
  int unsigned    rx_dlv[AOU_RP_MAX][AOU_CC_NUM];   // of crd.rx_returned, delivered
  // A DUT message that spent credit still on its way: it needs rx_dlv to have
  // reached `need` by t.
  typedef struct {
    int unsigned r;
    int unsigned c;
    int unsigned need;
    time         t;
    int unsigned seq;
    int unsigned pos;
  } spent_t;
  spent_t         spent_q[$];
  string          name_tag = "remote";

  function new(string name = "aou_l3_model");
    super.new(name);
    work_ev = new("work_ev");
    rx_ev = new("rx_ev");
  endfunction

  function void build(aou_l3_cfg c);
    cfg = c;
    chk = c.chk;
    crd = aou_credit_mgr::type_id::create("crd");
    lnk = aou_link_ctrl::type_id::create("lnk");
    pk = aou_packer::type_id::create("pk");
    rx_unp = aou_unpacker::type_id::create("rx_unp");
    tx_unp = aou_unpacker::type_id::create("tx_unp");
    if (c.cov_en) cov = aou_l3_cov::type_id::create("cov");
    crd.cfg = c;
    lnk.cfg = c;
    lnk.crd = crd;
    lnk.cov = cov;
    pk.cfg = c;
    pk.crd = crd;
    pk.lnk = lnk;
    rx_unp.cfg = c;
    rx_unp.chk = chk;
    rx_unp.dir = AOU_L3_RX;
    tx_unp.cfg = c;
    tx_unp.chk = chk;
    tx_unp.dir = AOU_L3_TX;
    crd.reset_link();
  endfunction

  function void ledger_chk(string rule);
    aou_rule_log::check(rule, get_type_name());
  endfunction

  function void viol(string rule, string msg);
    chk.violation(rule, get_type_name(), $sformatf("[%s] %s", name_tag, msg));
  endfunction

  function void kick();
    work_gen++;
    work_ev.trigger();
  endfunction

  // ---- API -------------------------------------------------------------
  function void send(aou_msg m);
    aou_msg_act a;
    if ($cast(a, m)) begin
      a.spec_rev = cfg.spec_rev;
      if (a.op == AOU_ACT_REQ && !a.profile_fixed) lnk.fill_profile(a);
    end
    pk.push(m);
    kick();
  endfunction

  function void consume(aou_msg m);
    aou_cred_class_e c = m.cred_class();
    if (c != AOU_CC_NONE) crd.rx_consume(int'(m.rp), c, m.num_granules());
    kick();
  endfunction

  function void release_withheld();
    crd.release_withheld();
    kick();
  endfunction

  task activate();
    lnk.request_activate();
    kick();
    lnk.wait_state(AOU_LS_ENABLED);
  endtask

  task deactivate();
    lnk.request_deactivate();
    maybe_release_deact();
    lnk.wait_state(AOU_LS_DISABLED);
  endtask

  // Back to DISABLED with nothing in flight: the link was reset under us (or
  // ERROR recovery). Queued messages, the modelled RX buffer, request
  // tracking and credits are all dropped.
  function void recover();
    dlv_forget();
    pk.flush();
    if (cov != null) cov.reset_wr_order();
    pk.drop_carry();
    tx_sent_q.delete();
    tx_flit_q.delete();
    rx_q.delete();
    our_rd_size.delete();
    dut_rd_size.delete();
    foreach (our_wr_out[r]) begin
      our_wr_out[r] = 0;
      our_rd_out[r] = 0;
      dut_wr_out[r] = 0;
      dut_rd_out[r] = 0;
      dut_wr_late[r] = 0;
      dut_rd_late[r] = 0;
    end
    foreach (crd.rx_occupancy[r, c]) crd.rx_occupancy[r][c] = 0;
    clear_deact_window();
    lnk.recover();
    rx_unp.reset();
    tx_unp.reset();
    kick();
  endfunction

  // The FDI link went down (LinkReset, LinkError, Disabled): no message
  // continues across it, in either direction. The half of a message we have
  // not sent yet is dropped and both unpackers start the next link at G0.
  // Everything else waits for the reset the link loss may call for
  // (recover()); a link down with both dies DISABLED needs none.
  function void link_down();
    aou_msg_crdtgrant g;
    dlv_forget();
    // A cut the DUT saw: the flit with the grant's first half reached it (a
    // flit the L1 pump or the PL driver still holds when the link goes is
    // dropped, never seen: aou_t1_l1_pump_seq::observe()).
    if (cov != null && pk.hold_carry && pk.cut_sent && $cast(g, pk.carry_msg)) begin
      int c = 0;
      for (int k = AOU_CC_NUM - 1; k >= 0; k--)
        for (int unsigned r = 0; r < AOU_RP_MAX; r++) if (g.enc[r][k] != 0) c = k;
      cov.sample_credit(aou_l3_cov::EV_CUT_GRANT, aou_cred_class_e'(c), AOU_L3_TX);
    end
    pk.drop_carry();
    rx_unp.reset();
    tx_unp.reset();
    kick();
  endfunction

  // The flits still on their way are lost, and with them what they carried.
  function void dlv_forget();
    dlv_q.delete();
    spent_q.delete();
    rx_dlv = crd.rx_returned;
  endfunction

  // A flit reached the DUT (the FDI monitor's RX flit, decoded); its
  // beats at the earliest time the DUT can have had them. Flits arrive in the order
  // built; it is found by content, so one that was dropped shifts nothing. The
  // flit with a held CrdtGrant's first half marks the cut as seen (link_down()).
  function void flit_delivered(aou_flit f);
    aou_flit s;
    int      k = -1;
    foreach (dlv_q[i])
      if (k < 0 && f.msg_start == dlv_q[i].msg_start && f.msg_credit == dlv_q[i].msg_credit &&
          f.g == dlv_q[i].g)
        k = i;
    if (k < 0) return;
    repeat (k + 1) s = dlv_q.pop_front();
    if (pk.hold_carry && s == pk.cut_flit) pk.cut_sent = 1'b1;
    rx_dlv = s.granted;
    for (int i = spent_q.size() - 1; i >= 0; i--) begin
      spent_t p = spent_q[i];
      if (rx_dlv[p.r][p.c] < p.need) continue;
      if (f.t_beat[0] > p.t)
        viol("AOU-R16", $sformatf("DUT %s on RP%0d at flit#%0d G%0d spent credit %s",
                                  aou_cc_name(aou_cred_class_e'(p.c)), p.r, p.seq, p.pos,
                                  "that had not reached it yet"));
      spent_q.delete(i);
    end
  endfunction

  function int unsigned our_requests_outstanding();
    int unsigned n = pk.queued_msgs();
    foreach (our_wr_out[r]) n += our_wr_out[r] + our_rd_out[r];
    return n;
  endfunction

  // Our DeactivateReq is queued or sent and the DUT's has not arrived.
  function bit deact_committed();
    return lnk.deact_released() && !lnk.dreq_rcvd;
  endfunction

  function void maybe_release_deact();
    if (lnk.want_deact &&
        (cfg.deact_own_open ? pk.queued_msgs() == 0 : our_requests_outstanding() == 0)) begin
      lnk.release_deact();
      kick();
    end
  endfunction

  // ---- TX --------------------------------------------------------------
  task get_tx_flit(output aou_flit f);
    forever begin
      int unsigned g = work_gen;
      if (pk.has_work()) begin
        f = pk.build();
        post_tx(f);
        return;
      end
      while (g == work_gen) work_ev.wait_trigger();
    end
  endtask

  function void post_tx(aou_flit f);
    int layout = aou_l3_cov::act_layout(f);
    tx_flits++;
    if (layout >= 0) tx_act_layout[layout]++;
    tx_unp.unpack(f);
    if (dlv_en) begin
      f.granted = crd.rx_returned;
      dlv_q.push_back(f);
    end
    foreach (f.msgs[i]) begin
      aou_msg m = f.msgs[i];
      aou_msg_act a;
      aou_msg_crdtgrant g;
      if ($cast(g, m)) tx_grants++;
      // Each Req we send is a request the DUT must answer (checked at the end).
      if ($cast(a, m) && a.op == AOU_ACT_REQ) ledger_chk("AOU-R28");
      if ($cast(a, m) && a.op == AOU_DEACT_REQ) ledger_chk("AOU-R36");
      if (a != null)
        `uvm_info("aou_l3_model", $sformatf("sent %s %s", aou_msg_act::op_name(a.op),
                                            a.fields2string()), UVM_HIGH)
      tx_msgs++;
      tx_sent_q.push_back(m);
      track_tx(m);
      if (cov != null) begin
        cov.sample_msg(m);
        if ($cast(a, m)) cov.sample_act_profile(a, cfg.rp_count);
        cov.sample_tx_write(m);
        if (m.cred_class() != AOU_CC_NONE)
          cov.sample_credit(aou_l3_cov::EV_CONSUME, m.cred_class(), AOU_L3_TX);
        if (m.cred_class() != AOU_CC_NONE && m.ignore_credits)
          cov.sample_credit(aou_l3_cov::EV_INJ_OVERFLOW, m.cred_class(), AOU_L3_TX);
      end
    end
    if (cov != null) begin
      cov.sample_flit(f, tx_unp);
      cov.sample_grant_slots(f, cfg.fdi_bytes);
      sample_grants(f, AOU_L3_TX);
      // Our credited messages while we are in DEACTIVATE (8.4): after the
      // DUT's DeactivateReq only, or after our own.
      if (lnk.state == AOU_LS_DEACTIVATE && (lnk.dreq_sent || lnk.dreq_rcvd)) begin
        foreach (f.msgs[i])
          if (f.msgs[i].cred_class() != AOU_CC_NONE)
            cov.sample_deact_traffic(f.msgs[i].cred_class(), lnk.dreq_sent, AOU_L3_TX);
        if (grants_rsp_credit(f))
          cov.sample_deact_traffic(AOU_CC_NONE, lnk.dreq_sent, AOU_L3_TX, 1'b1);
      end
      foreach (pk.q[i])
        if (pk.credit_blocked(i))
          cov.sample_credit(aou_l3_cov::EV_ZERO_STALL, pk.q[i][0].cred_class(), AOU_L3_TX);
    end
    tx_flit_q.push_back(f);
    void'(crd.tick());
    maybe_release_deact();
  endfunction

  // Our plane p with cfg.dest_rp[p] == wire_rp (identity when none matches).
  function int unsigned our_plane(bit [1:0] wire_rp);
    int unsigned plane = {30'd0, wire_rp};
    for (int p = AOU_RP_MAX - 1; p >= 0; p--) if (cfg.dest_rp[p] == wire_rp) plane = p;
    return plane;
  endfunction

  function void track_tx(aou_msg m);
    aou_msg_req rq;
    aou_msg_rdata rd;
    int unsigned p = our_plane(m.rp);
    case (m.msg_type)
      AOU_MT_WREQ: our_wr_out[p]++;
      AOU_MT_RREQ: begin
        our_rd_out[p]++;
        if ($cast(rq, m)) our_rd_size[int'(p) * 1024 + int'(rq.id)].push_back(rq.size);
      end
      AOU_MT_WRESP: begin
        if (dut_wr_out[p] > 0) dut_wr_out[p]--;
        if (dut_wr_late[p] > 0) dut_wr_late[p]--;
      end
      AOU_MT_RDATA: begin
        if ($cast(rd, m) && rd.last) begin
          int key = int'(p) * 1024 + int'(rd.id);
          if (cov != null && dut_rd_size.exists(key) && dut_rd_size[key].size() > 0) begin
            cov.sample_rd_size(dut_rd_size[key][0], rd.dlength, AOU_L3_TX);
            void'(dut_rd_size[key].pop_front());
          end
          if (dut_rd_out[p] > 0) dut_rd_out[p]--;
          if (dut_rd_late[p] > 0) dut_rd_late[p]--;
        end
      end
      default: ;
    endcase
  endfunction

  // Class c was filled past the DUT counter's maximum on an idle link, and
  // check_cred_usable() has judged the RPs in rps: the counter saturated.
  function void sample_dut_saturate(aou_cred_class_e c, bit rps[AOU_RP_MAX]);
    if (cov == null) return;
    foreach (rps[r]) if (rps[r]) cov.sample_credit(aou_l3_cov::EV_DUT_SATURATE, c, AOU_L3_TX);
  endfunction

  // The flit grants ReadData or WriteResp credit, in its header or a CrdtGrant.
  function bit grants_rsp_credit(aou_flit f);
    return grants_credit(f, '{AOU_CC_RDATA, AOU_CC_WRESP});
  endfunction

  // Flit f grants credit of a class in cls, in its header or a CrdtGrant.
  function bit grants_credit(aou_flit f, aou_cred_class_e cls[$]);
    int unsigned hr;
    int unsigned hn[AOU_CC_NUM];
    aou_msg_crdtgrant cg;
    aou_credit_mgr::hdr_decode(f.msg_credit, hr, hn);
    if (hr < cfg.eff_rp_count())
      foreach (cls[k]) if (hn[cls[k]] != 0) return 1'b1;
    foreach (f.msgs[i])
      if ($cast(cg, f.msgs[i]))
        for (int unsigned r = 0; r < cfg.eff_rp_count(); r++)
          foreach (cls[k]) if (cg.enc[r][cls[k]] != 0) return 1'b1;
    return 1'b0;
  endfunction

  function void sample_grants(aou_flit f, aou_l3_dir_e dir);
    int unsigned hr;
    int unsigned hn[AOU_CC_NUM];
    bit has_grant = 1'b0;
    aou_msg_crdtgrant cg;
    aou_credit_mgr::hdr_decode(f.msg_credit, hr, hn);
    // Every credit field as encoded (cg_crd_enc): the header's, when it
    // carries credit for an RP both dies have, and each CrdtGrant's.
    if (f.msg_credit != 0 && hr < cfg.eff_rp_count()) begin
      for (int unsigned c = 0; c < AOU_CC_NUM; c++)
        cov.sample_crd_enc(aou_cred_class_e'(c),
                           aou_cred_enc_floor(aou_cred_class_e'(c), hn[c]), dir);
    end
    foreach (f.msgs[i]) begin
      if ($cast(cg, f.msgs[i])) begin
        for (int unsigned r = 0; r < cfg.eff_rp_count(); r++)
          for (int unsigned c = 0; c < AOU_CC_NUM; c++)
            cov.sample_crd_enc(aou_cred_class_e'(c), cg.enc[r][c], dir);
      end
    end
    foreach (f.msgs[i]) begin
      if ($cast(cg, f.msgs[i])) begin
        has_grant = 1'b1;
        // On any RP both dies have, whichever RP the header's credit is for.
        for (int unsigned c = 0; c < AOU_CC_NUM; c++) begin
          bit any = 1'b0;
          for (int unsigned r = 0; r < cfg.eff_rp_count(); r++) any |= cg.enc[r][c] != 0;
          if (any) cov.sample_credit(aou_l3_cov::EV_CRDT_GRANT, aou_cred_class_e'(c), dir);
          if (any && hn[c] != 0)
            cov.sample_credit(aou_l3_cov::EV_BOTH, aou_cred_class_e'(c), dir);
        end
      end
    end
    for (int unsigned c = 0; c < AOU_CC_NUM; c++) begin
      if (hn[c] != 0) cov.sample_credit(aou_l3_cov::EV_HDR_GRANT, aou_cred_class_e'(c), dir);
    end
    if (dir == AOU_L3_TX && late_adv_flit(f)) begin
      for (int unsigned c = 0; c < AOU_CC_NUM; c++) begin
        bit any = hn[c] != 0;
        foreach (f.msgs[i]) begin
          if ($cast(cg, f.msgs[i])) begin
            for (int unsigned r = 0; r < AOU_RP_MAX; r++) if (cg.enc[r][c] != 0) any = 1'b1;
          end
        end
        if (any) cov.sample_credit(aou_l3_cov::EV_LATE_ADV, aou_cred_class_e'(c), dir);
      end
    end
  endfunction

  // A flit of ours that may reach the DUT after it is DISABLED
  // (lnk.late_window(), our DeactivateReq and DeactivateAck in earlier flits).
  function bit late_adv_flit(aou_flit f);
    aou_msg_act a;
    if (!lnk.late_window()) return 1'b0;
    foreach (f.msgs[i]) if ($cast(a, f.msgs[i])) return 1'b0;
    return 1'b1;
  endfunction

  // ---- RX --------------------------------------------------------------
  function void rx_flit(aou_flit f);
    aou_msg_act a;
    aou_msg_crdtgrant cg;
    f.dir = AOU_L3_RX;
    f.seq = rx_flits++;
    if (lnk.state == AOU_LS_ERROR) return;   // ERROR ignores everything (v0.8)
    rx_unp.unpack(f);
    f.msgs = rx_unp.done;

    // 1. Activation messages: at G0, so before everything else in the flit.
    dut_dack_flit = 1'b0;
    dut_dreq_flit = 1'b0;
    foreach (rx_unp.done[i]) begin
      if ($cast(a, rx_unp.done[i]))
        rx_act(a, f.t_granule((a.start_granule + a.num_granules() - 1) % AOU_GRANULES));
    end
    // 2. Credits: header MsgCredit and any CrdtGrant add up (6.4).
    if (f.msg_credit != 0) rx_hdr_credit(f.msg_credit);
    foreach (rx_unp.done[i]) begin
      if ($cast(cg, rx_unp.done[i])) rx_grant(cg);
    end
    // 3. Credited messages starting here consume credit at their start (6.1).
    foreach (rx_unp.st_g0[i]) rx_start(rx_unp.st_g0[i], rx_unp.st_pos[i], rx_unp.st_len[i], f);
    // 4. Deliver complete messages.
    foreach (rx_unp.done[i]) rx_deliver(rx_unp.done[i]);
    if (cov != null) begin
      cov.sample_flit(f, rx_unp);
      sample_grants(f, AOU_L3_RX);
      // The DUT's response credit while we are in DEACTIVATE, as rx_start()
      // has its messages.
      if (lnk.state == AOU_LS_DEACTIVATE && !dut_dreq_forced &&
          (lnk.dreq_sent || dut_dreq_done || dut_dreq_flit) && grants_rsp_credit(f))
        cov.sample_deact_traffic(AOU_CC_NONE, dut_dreq_done || dut_dreq_flit, AOU_L3_RX, 1'b1);
      // Request credit the DUT returns after its DeactivateReq, ours not sent.
      if (lnk.state == AOU_LS_DEACTIVATE && !dut_dreq_forced && dut_dreq_done && !lnk.dreq_sent &&
          grants_credit(f, '{AOU_CC_WREQ, AOU_CC_RREQ, AOU_CC_WDATA}))
        cov.sample_deact_traffic(AOU_CC_NONE, 1'b1, AOU_L3_RX, 1'b0, 1'b1);
    end
    dut_dreq_done |= dut_dreq_flit;
    dut_dack_done |= dut_dack_flit;
    void'(crd.tick());
    lnk.tick_dack_hold();
    maybe_release_deact();
    kick();
  endfunction

  // t: when the beat it ends in was taken.
  function void rx_act(aou_msg_act a, time t);
    if (a.op > 4'd3) return;
    ledger_chk("AOU-R40");
    // The DeactivateReq DEACTIVATE_FORCE sends skips this condition by design
    // (MAS software-operation 7.1); it is recognised by the RTL's PropertyReq
    // mark inside the force window.
    if (a.op == AOU_DEACT_REQ && cfg.chk_deact_quiesce &&
        !(a.forced_deact_mark() && cfg.force_deact_window())) begin
      ledger_chk("AOU-R33");
      for (int unsigned r = 0; r < AOU_RP_MAX; r++) begin
        if (dut_wr_out[r] != 0 || dut_rd_out[r] != 0) begin
          string s = $sformatf("DeactivateReq: %0d write(s), %0d read(s) on RP%0d unanswered",
                               dut_wr_out[r], dut_rd_out[r], r);
          if (dut_wr_late[r] != 0 || dut_rd_late[r] != 0)
            s = {s, $sformatf(" (%0d write(s), %0d read(s) received after our DeactivateReq)",
                              dut_wr_late[r], dut_rd_late[r])};
          viol("AOU-R33", s);
        end
      end
      dreq_t = t;
    end
    if (a.op == AOU_DEACT_REQ) begin
      foreach (dut_wr_late[r]) begin
        dut_wr_late[r] = 0;
        dut_rd_late[r] = 0;
      end
    end
    // Every activation has its own initial CrdtGrant, sent with the ActivateAck
    // (MAS 3.9), so it has gone long before the DeactivateAck that ends the
    // activation. One a link loss or a reset cuts short never gets here.
    if (a.op == AOU_DEACT_ACK && lnk.legal_rcvd(a.op)) chk_initial_grant();
    // The DUT's next activation ends the deactivation T1-C45 tracks.
    if (a.op inside {AOU_ACT_REQ, AOU_ACT_ACK}) clear_deact_window();
    if (!lnk.on_rcvd(a)) begin
      viol("AOU-R40", $sformatf("DUT %s while %s", a.kind(), lnk.state.name()));
    end else if (a.op == AOU_DEACT_ACK) begin
      dut_dack_flit = 1'b1;
    end else if (a.op == AOU_DEACT_REQ) begin
      dut_dreq_flit = 1'b1;
      dut_dreq_forced = a.forced_deact_mark() && cfg.force_deact_window();
    end
  endfunction

  // AOU-R24 for the activation in progress, which reached ENABLED.
  function void chk_initial_grant();
    ledger_chk("AOU-R24");
    if (grant_epoch != int'(lnk.epoch))
      viol("AOU-R24", $sformatf("DUT sent no CrdtGrant after its ActivateAck (activation %0d)",
                                lnk.epoch + 1));
  endfunction

  function void clear_deact_window();
    {dut_dreq_flit, dut_dreq_done, dut_dack_done, dut_dreq_forced} = '0;
  endfunction

  // T1-C45, the DUT's side of MAS 7.3.1 (stricter than v0.8 8.4, which also
  // lets request credits follow a die's DeactivateAck and says nothing on
  // response credits):
  // - request credits (WriteReq, ReadReq, WriteData) are advertised until our
  //   DeactivateReq reaches the DUT; one already committed may go out with its
  //   DeactivateAck, so none in a flit after the one carrying that Ack. When
  //   our DeactivateReq arrived is not visible on the wire, so credits before
  //   the DUT's DeactivateAck are not judged (interim);
  // - response credits (ReadData, WriteResp) are advertised until the DUT's
  //   own DeactivateReq, so none in a flit after the one carrying it, and no
  //   CrdtGrant behind it in that flit. The flit's header MsgCredit is not
  //   ordered among its messages (MAS 7.3.1 "Header credits"), so it may
  //   carry them. Not judged after the DeactivateReq a DEACTIVATE_FORCE write
  //   sends: the DUT's requests may still be open then, and the MAS defines no
  //   credit rule for that escape hatch.
  // hdr: the credit came in the flit header's MsgCredit, not in a CrdtGrant.
  // Returns why the credit is out of its window, or "" when it is not.
  function string dut_deact_crd_why(aou_cred_class_e c, bit hdr);
    if (!cfg.chk_deact_crd_window) return "";
    if (lnk.state == AOU_LS_DEACTIVATE || lnk.peer_late || dut_dreq_done || dut_dack_done)
      ledger_chk("T1-C45");
    if (req_class(c)) return dut_dack_done ? "in a flit after its DeactivateAck" : "";
    if (dut_dreq_forced) return "";
    if (dut_dreq_done) return "in a flit after its DeactivateReq";
    if (dut_dreq_flit && !hdr) return "behind its DeactivateReq";
    return "";
  endfunction

  function void chk_deact_crd(aou_cred_class_e c, bit hdr, string what);
    string why = dut_deact_crd_why(c, hdr);
    if (why != "")
      viol("T1-C45", $sformatf("DUT %s %s %s (MAS 7.3.1)", what, aou_cc_name(c), why));
  endfunction

  // Credits may come from the DUT after its ActivateAck and until DISABLED
  // (8.4), of every class: request credits after its DeactivateAck (8.4), and
  // response credits too, which fund the answers to the DUT's own open
  // requests (MAS 7.3.1; v0.8 is silent on them). WriteData counts as a
  // request class (interim: 8.4 does not say). A flit's credits are consumed
  // with the flit (MAS 7.3.1), so the flit carrying the DeactivateAck that
  // completes the teardown may still carry them; they are discarded. When our
  // DeactivateAck completed the teardown, the DUT stays in DEACTIVATE until it
  // arrives (8.2) and may still advertise: its credits are tolerated, and fund
  // nothing, until its next Activation message (lnk.peer_late), since nothing
  // the DUT sends in between shows whether it had our Ack yet.
  static function bit req_class(aou_cred_class_e c);
    return c inside {AOU_CC_WREQ, AOU_CC_RREQ, AOU_CC_WDATA};
  endfunction

  function bit peer_adv_ok(aou_cred_class_e c, output string why);
    why = "";
    if (lnk.peer_late) return 1'b1;
    if (lnk.state == AOU_LS_DISABLED) begin
      if (!dut_dack_flit) why = "in DISABLED";
    end else if (!lnk.ack_rcvd) why = "before its ActivateAck";
    return why == "";
  endfunction

  // A permitted credit that funds our counters: request credits after the
  // DUT's DeactivateAck are useless to us (our DeactivateReq preceded it).
  // None funds in DISABLED: the flit whose DeactivateAck completed the
  // teardown is handled after the counters were reset, and its credits would
  // otherwise carry into the next activation.
  function bit peer_adv_funds(aou_cred_class_e c);
    if (lnk.state == AOU_LS_DISABLED || lnk.peer_late) return 1'b0;
    return !(req_class(c) && (lnk.dack_rcvd || dut_dack_flit));
  endfunction

  function void rx_hdr_credit(bit [15:0] mc);
    int unsigned r;
    int unsigned n[AOU_CC_NUM];
    string why;
    aou_credit_mgr::hdr_decode(mc, r, n);
    if (r >= cfg.eff_rp_count()) return;   // beyond the DUT's count: AOU-R14 (unpacker)
    foreach (n[c]) begin
      if (n[c] != 0) begin
        ledger_chk("AOU-R26");
        ledger_chk("AOU-R29");
        if (!peer_adv_ok(aou_cred_class_e'(c), why)) begin
          viol(why == "before its ActivateAck" ? "AOU-R29" : "AOU-R26",
               $sformatf("DUT MsgCredit %s RP%0d=%0d %s", aou_cc_name(aou_cred_class_e'(c)), r,
                         n[c], why));
        end else begin
          chk_deact_crd(aou_cred_class_e'(c), 1'b1, $sformatf("MsgCredit RP%0d=%0d", r, n[c]));
          if (peer_adv_funds(aou_cred_class_e'(c))) rx_tx_grant(r, aou_cred_class_e'(c), n[c]);
        end
      end
    end
  endfunction

  function void rx_grant(aou_msg_crdtgrant g);
    string why;
    bit first = grant_epoch != int'(lnk.epoch) && lnk.ack_rcvd;
    if (lnk.ack_rcvd) grant_epoch = lnk.epoch;
    for (int unsigned r = 0; r < cfg.eff_rp_count(); r++) begin
      for (int unsigned c = 0; c < AOU_CC_NUM; c++) begin
        int unsigned n = g.get_cred(r, aou_cred_class_e'(c));
        if (first) ledger_chk("AOU-R24");
        if (n != 0) begin
          ledger_chk("AOU-R26");
          ledger_chk("AOU-R29");
        end
        if (first && n == 0)
          viol("AOU-R24", $sformatf("DUT initial CrdtGrant has no %s credit for RP%0d",
                                    aou_cc_name(aou_cred_class_e'(c)), r));
        if (n != 0) begin
          if (!peer_adv_ok(aou_cred_class_e'(c), why)) begin
            viol(why == "before its ActivateAck" ? "AOU-R29" : "AOU-R26",
                 $sformatf("DUT CrdtGrant %s RP%0d=%0d %s", aou_cc_name(aou_cred_class_e'(c)),
                           r, n, why));
          end else begin
            chk_deact_crd(aou_cred_class_e'(c), 1'b0, $sformatf("CrdtGrant RP%0d=%0d", r, n));
            if (peer_adv_funds(aou_cred_class_e'(c))) rx_tx_grant(r, aou_cred_class_e'(c), n);
          end
        end
      end
    end
  endfunction

  // T1-C40: the DUT never holds out more credit than its RX FIFO has room for.
  function void rx_tx_grant(int unsigned r, aou_cred_class_e c, int unsigned n);
    int unsigned mx = cfg.dut_max_cred[r][c];
    if (crd.tx_grant(r, c, n) && cov != null)
      cov.sample_credit(aou_l3_cov::EV_SATURATE, c, AOU_L3_RX);
    if (mx == 0) return;
    ledger_chk("T1-C40");
    if (crd.tx_cred[r][c] > mx)
      viol("T1-C40", $sformatf("DUT advertised %0d %s credits on RP%0d, MAS 3.9 maximum %0d",
                               crd.tx_cred[r][c], aou_cc_name(c), r, mx));
  endfunction

  localparam int unsigned DUT_STALL_TICKS = 8;
  function void rx_start(aou_granule_t g0, int unsigned pos, int unsigned len, aou_flit f);
    bit [3:0] mt = g0[39:36];
    bit [1:0] r = g0[35:34];
    aou_cred_class_e c = aou_cred_class_of(mt);
    bit open;
    int unsigned have;
    if (c == AOU_CC_NONE || int'(r) >= cfg.eff_rp_count()) return;
    // The DUT sends these from ENABLED on: it has our Ack and has sent its own
    // (AoU v0.8 8.4). Its Ack in this flit was taken before the messages.
    open = lnk.req_rcvd && lnk.ack_sent && lnk.ack_rcvd && lnk.state != AOU_LS_DISABLED;
    ledger_chk("AOU-R16");
    ledger_chk("AOU-R26");
    ledger_chk("AOU-R30");
    if (c inside {AOU_CC_WREQ, AOU_CC_RREQ}) ledger_chk("AOU-R34");
    if (!open) begin
      viol(lnk.state == AOU_LS_DISABLED ? "AOU-R26" : "AOU-R30",
           $sformatf({"DUT %s at flit#%0d G%0d while %s (its ActivateReq %0s, our Ack %0s, ",
                      "its Ack %0s)"},
                     aou_cc_name(c), f.seq, pos, lnk.state.name(),
                     lnk.req_rcvd ? "seen" : "not seen", lnk.ack_sent ? "sent" : "not sent",
                     lnk.ack_rcvd ? "seen" : "not seen"));
    end else if (c inside {AOU_CC_WREQ, AOU_CC_RREQ} && lnk.dreq_rcvd) begin
      viol("AOU-R34", $sformatf("DUT %s at flit#%0d G%0d after its DeactivateReq",
                                aou_cc_name(c), f.seq, pos));
    end else if (c == AOU_CC_WDATA && cfg.chk_deact_crd_window && lnk.dreq_rcvd) begin
      // T1-C45: WriteData is a request-related message (MAS 7.3.1) and stops
      // at the DUT's DeactivateReq too, except after a forced one.
      ledger_chk("T1-C45");
      if (!dut_dreq_forced)
        viol("T1-C45", $sformatf("DUT WriteData at flit#%0d G%0d after its DeactivateReq (%s)",
                                 f.seq, pos, "MAS 7.3.1"));
    end
    // The DUT's credited messages while we are in DEACTIVATE (8.4): after its
    // own DeactivateReq (this flit's or an earlier one), or after ours only.
    // Not after the DeactivateReq a DEACTIVATE_FORCE write sends.
    if (cov != null && lnk.state == AOU_LS_DEACTIVATE && !dut_dreq_forced &&
        (lnk.dreq_sent || dut_dreq_done || dut_dreq_flit))
      cov.sample_deact_traffic(c, dut_dreq_done || dut_dreq_flit, AOU_L3_RX);
    // A DUT message within a few flits of the grant that ended its zero
    // credit: the DUT was waiting for that credit.
    if (crd.rx_starved[r][c]) begin
      if (cov != null && crd.tick_now - crd.rx_starved_tick[r][c] <= DUT_STALL_TICKS)
        cov.sample_credit(aou_l3_cov::EV_DUT_ZERO_STALL, c, AOU_L3_RX);
      crd.rx_starved[r][c] = 1'b0;
    end
    // rx_receive() floors the counter at zero on an overflow.
    have = crd.rx_outstanding[r][c];
    if (!crd.rx_receive(int'(r), c, len)) begin
      viol("AOU-R16", $sformatf("DUT %s on RP%0d at flit#%0d G%0d needs %0d credits, has %0d",
                                aou_cc_name(c), r, f.seq, pos, len, have));
      if (cov != null)
        cov.sample_credit(aou_l3_cov::EV_OVERFLOW, c, AOU_L3_RX);
    end else begin
      // The credit it leaves unused was granted last, so it spent all before that.
      int unsigned need = crd.rx_returned[r][c] - crd.rx_outstanding[r][c];
      if (dlv_en && rx_dlv[r][c] < need)
        spent_q.push_back('{32'(r), 32'(c), need, f.t_granule(pos), f.seq, pos});
      if (cov != null) cov.sample_credit(aou_l3_cov::EV_CONSUME, c, AOU_L3_RX);
    end
  endfunction

  function void rx_deliver(aou_msg m);
    aou_msg_rdata rd;
    aou_msg_act a;
    rx_msgs++;
    if ($cast(a, m))
      `uvm_info("aou_l3_model", $sformatf("received %s %s", aou_msg_act::op_name(a.op),
                                          a.fields2string()), UVM_HIGH)
    if (cov != null) begin
      cov.sample_msg(m);
      if (a != null) cov.sample_act_profile(a, cfg.peer_count());
    end
    begin
      case (m.msg_type)
        AOU_MT_WREQ: begin
          dut_wr_out[m.rp]++;
          if (deact_committed()) dut_wr_late[m.rp]++;
        end
        AOU_MT_RREQ: begin
          aou_msg_req rq;
          dut_rd_out[m.rp]++;
          if (deact_committed()) dut_rd_late[m.rp]++;
          if (cov != null && $cast(rq, m))
            dut_rd_size[int'(m.rp) * 1024 + int'(rq.id)].push_back(rq.size);
        end
        AOU_MT_WRESP: if (our_wr_out[m.rp] > 0) our_wr_out[m.rp]--;
        AOU_MT_RDATA: if ($cast(rd, m)) rx_rdata(rd);
        default: ;
      endcase
    end
    rx_q.push_back(m);
    rx_ev.trigger();
  endfunction

  // ReadData DLENGTH matches the ARSIZE of the ReadReq it answers (5.7). While
  // a test has given up on the M port our plane's requests land on (aou_unjudged,
  // until the next core reset) the DUT's responses there need not answer our
  // requests in order, so AOU-R13 and its coverage skip them; counting goes on.
  function void rx_rdata(aou_msg_rdata rd);
    int key = int'(rd.rp) * 1024 + int'(rd.id);
    if (aou_unjudged::off(AOU_UJ_M_PEER, 32'(rd.rp))) begin
      if (rd.last && our_rd_size.exists(key) && our_rd_size[key].size() > 0)
        void'(our_rd_size[key].pop_front());
    end else if (our_rd_size.exists(key) && our_rd_size[key].size() > 0) begin
      bit [1:0] exp = aou_dl_for_size(our_rd_size[key][0]);
      ledger_chk("AOU-R13");
      if (rd.dlength != exp)
        viol("AOU-R13", $sformatf("DUT ReadData%0d for RP%0d ID %0h, ARSIZE %0d needs ReadData%0d",
                                  aou_dl_bits(rd.dlength), rd.rp, rd.id, our_rd_size[key][0],
                                  aou_dl_bits(exp)));
      if (rd.last) begin
        if (cov != null) cov.sample_rd_size(our_rd_size[key][0], rd.dlength, AOU_L3_RX);
        void'(our_rd_size[key].pop_front());
      end
    end
    if (rd.last && our_rd_out[rd.rp] > 0) our_rd_out[rd.rp]--;
  endfunction

  // AOU-R31 once nothing is outstanding: the DUT has had cred_return_cycles to
  // return every credit; ready is 0 while the check does not apply.
  function bit cred_return_ready();
    return cfg.chk_cred_return && lnk.state == AOU_LS_ENABLED &&
           our_requests_outstanding() == 0 && rx_q.size() == 0;
  endfunction

  // Classes the DUT has not yet advertised in full since entering DISABLED
  // (T1-C40). After an activation the DUT sends its credit over many flits,
  // more slowly while the Adapter holds pl_trdy low.
  function int unsigned adv_short();
    int unsigned n = 0;
    for (int unsigned r = 0; r < cfg.rp_count; r++)
      for (int unsigned c = 0; c < AOU_CC_NUM; c++)
        if (crd.tx_full[r][c] < cfg.dut_max_cred[r][c]) n++;
    return n;
  endfunction

  function void check_cred_return(int unsigned waited);
    string why;
    ledger_chk("AOU-R31");
    if (crd.tx_short(why) != 0)
      viol("AOU-R31", $sformatf("credits not returned %0d cycles after quiescence:%s", waited,
                                why));
    // T1-C40: and that is all the credit the RX FIFO allows (MAS 3.9).
    for (int unsigned r = 0; r < cfg.rp_count; r++) begin
      for (int unsigned c = 0; c < AOU_CC_NUM; c++) begin
        if (cfg.dut_max_cred[r][c] == 0) continue;
        ledger_chk("T1-C40");
        if (crd.tx_full[r][c] != cfg.dut_max_cred[r][c])
          viol("T1-C40", $sformatf("DUT advertised %0d %s credits on RP%0d when quiescent, %s %0d",
                                   crd.tx_full[r][c], aou_cc_name(aou_cred_class_e'(c)), r,
                                   "MAS 3.9 gives", cfg.dut_max_cred[r][c]));
      end
    end
  endfunction

  // T1-C47, once the DUT has gone quiet with credit of class c held back and
  // more work of that class offered on each RP in rps than the credit we
  // granted covers: the DUT stopped only because its credit ran out, so what
  // we advertised and it did not use is less than its largest message of the
  // class on that RP (need). More left over is credit we granted that the
  // DUT cannot use: it lost it, e.g. by dropping a CrdtGrant (#165). RPs
  // whose credit we over-granted in traffic are not judged: the DUT's counter
  // may have saturated (6.4). Those filled past the counter's maximum on an
  // idle link are (aou_credit_mgr::dut_saturated()): it then holds exactly the
  // maximum.
  function void check_cred_usable(aou_cred_class_e c, bit rps[AOU_RP_MAX],
                                  int unsigned need[AOU_RP_MAX]);
    for (int unsigned r = 0; r < cfg.rp_count; r++) begin
      int unsigned left = crd.rx_outstanding[r][c];
      if (!rps[r] || crd.rx_over[r][c]) continue;
      ledger_chk("T1-C47");
      if (left >= need[r])
        viol("T1-C47", $sformatf({"RP%0d %s: the DUT stopped sending with work offered and %0d ",
                                  "granules of the credit we granted unused (its largest ",
                                  "message needs %0d): at least %0d granules of granted credit ",
                                  "are lost"}, r, aou_cc_name(c), left, need[r],
                                 left - need[r] + 1));
    end
  endfunction

  // End-of-test checks: handshakes the DUT left unanswered, and the initial
  // CrdtGrant of an activation still open (rx_act() judges those that ended).
  function void check_end();
    if (!cfg.chk_end_state) return;
    if (lnk.req_sent && !lnk.ack_rcvd && lnk.state == AOU_LS_ACTIVATE)
      viol("AOU-R28", "DUT never answered our ActivateReq");
    if (lnk.dreq_sent && !lnk.dack_rcvd && lnk.state == AOU_LS_DEACTIVATE)
      viol("AOU-R36", "DUT never answered our DeactivateReq");
    if (lnk.state inside {AOU_LS_ENABLED, AOU_LS_DEACTIVATE}) chk_initial_grant();
  endfunction
endclass
