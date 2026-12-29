// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// AOU_INIT.SLV_TR_COMPLETE (bit 9) and MST_TR_COMPLETE (bit 10) at every read,
// in every test (MAS software-operation 7.3.4 "bus cleany"; 7.1):
//   SLV_TR_COMPLETE: the local die has received the responses to every request
//     it sent to the remote die; a write answered early counts until its
//     actual B arrives (WRITE_RESP_DONE = 1 on every RP).
//   MST_TR_COMPLETE: the remote die has received the responses to every
//     request it sent to the local die.
// and WRITE_EARLY_RESPONSE_RPn.WRITE_RESP_DONE (bit 14), the same for the
// writes of one RP (FEAT-R28).
// Each read is judged in the cycle the SFR samples the register (the setup
// cycle on its core-clock APB port, aou_wdt_if).
//   REG-R16: SLV_TR_COMPLETE reads 0 while a request the DUT sent has no
//            response. Counted by pigeonhole: the DUT's WriteReq/ReadReq as L3
//            decodes them (after the DUT has counted them), one taken off per
//            WriteResp or last ReadData the remote die puts in a flit that
//            answers one by local port, kind and ID (before the DUT can
//            receive it). A
//            request left over and older than +tr_done_slack cycles (8) is one
//            the DUT has not had answered.
//   REG-R17: SLV_TR_COMPLETE reads 1 once every RP's subordinate port has had
//            the B or last R of every AW/AR it accepted (pins), the WriteResp
//            of every AW has been delivered to the DUT (a write answered early
//            has none at the port; aou_t1_wdt_chk::outstanding()), and no
//            request the DUT sent is unanswered, for +tr_done_idle cycles
//            (100): the time a delivered response may take to be counted. Not
//            judged after a link loss with a write or its response under way,
//            until the next core reset.
//   FEAT-R28: WRITE_RESP_DONE reads 0 while a WriteReq from the RP's port has
//            no WriteResp, as R16 counts it, and 1 under the conditions of R17.
//            Both stand down with R16 and R17.
//   REG-R18: MST_TR_COMPLETE reads 0 while a manager port has an AW or AR out
//            that has not had its B or last R (pins): that burst serves a
//            remote request whose response has not even left the DUT.
//   REG-R19: MST_TR_COMPLETE reads 0 while a remote request has no response,
//            judged late: the remote die's WriteReq/ReadReq count from the
//            cycle L1 finished driving their flit to the DUT; one taken off
//            per WriteResp or last ReadData of the DUT (L3 decode). A read of 1
//            at T is wrong when a request delivered before T - +tr_done_slack
//            is still unanswered after +tr_done_late more cycles (512) in which
//            the DUT could send a response on every RP (link ENABLED, the
//            Adapter taking beats, response credit): the DUT may count a
//            response as delivered once its TX path holds it.
//   REG-R20: MST_TR_COMPLETE reads 1 once every manager port is idle, every
//            remote request has its response and the remote managers wait for
//            nothing, for +tr_done_idle cycles.
//   REG-R24: INT_ACTIVATE_START reads 1 in DISABLED while ACTIVATE_START and
//            SLV_TR_COMPLETE read 0 (MAS 7.3.5): software must activate the
//            link for a request that has no response yet. Judged once the DUT
//            has been DISABLED with a request unanswered (S-port pins, or sent
//            and not answered) for +tr_done_slack cycles; no document gives the
//            interrupt's delay. Not judged after ACTIVATE_START has been 1 in
//            this stay in DISABLED: the ActivateReq may have gone out, and the
//            MAS does not say what a withdrawn ACTIVATE_START means then. That
//            leaves out a case MAS 7.3.5 does define: ACTIVATE_START 1 without
//            effect because DEST_RP_DUP is 1. Nor judged after a LinkReset
//            request until the core reset (MAS 7.3.2), nor while a LinkReset
//            mask bit can hide such a request. A message
//            the DUT still has to send (a request, write data or a response)
//            or an ActivateReq received from the remote die raises the same
//            interrupt, and the bit is sticky, so each can hide a miss.
// At every DeactivateReq of the DUT but the one DEACTIVATE_FORCE sends:
//   T1-L60:  every request the DUT sent ahead of it had its B or last R taken
//            at the subordinate port before the cycle the DeactivateReq
//            crossed the FDI (MAS 7.1: the DeactivateReq waits for
//            SLV_TR_COMPLETE, which counts a request from its AW or AR
//            handshake to its response at the port, MAS 3.7.5.1). Counted per
//            kind, one request message per AW or AR. A request accepted while
//            the DeactivateReq was on its way through the TX path goes out
//            after the next activation, so it is not counted. A write answered
//            early counts its early B here; AOU-R33 judges its actual response
//            only while the remote die has not built it.
//            Three limits, which can hide a miss and never report falsely: a
//            response taken after the DUT's decision but before the beat looks
//            in time; the count is over all ports, so the early B of a write
//            not sent yet can stand in for a missing B; and of the responses
//            taken from the beat on, only the last 16 of a kind are told apart
//            from those in time. Stands down with REG-R16.
// State is core state: a core reset (I_RESETN or AOU_SW_RESET) clears it, an
// FDI link loss does not, as it leaves the DUT's own counts alone. When the
// remote die returns to DISABLED with requests of its own unanswered (a link
// loss or an error), those can no longer be told apart from lost ones: R19
// forgets them and R20 stands down until the next core reset. A remote request
// the remote die corrupts on purpose does the same. A response answers a
// request of the DUT's still unanswered of its kind and ID from the local port
// it returns to (the asymmetric RP mapping's port of the request and of the
// response, so a DEST_RP permutation or a merged lane still pairs them). A
// response that answers none, even when another port has that ID pending (an
// injected ID mismatch), is stimulus outside the protocol. With the
// subordinate ID check of the port it reaches on and that port on a direct
// route, MAS 7.2.2 has the DUT drop it and count no request as completed by it,
// so SLV_TR_COMPLETE is unchanged: the response is left out of the count and
// R16, R17, R24 and T1-L60 stay on. Otherwise (the check off, or a port in a
// merge group of the asymmetric RP mapping) MAS 7.2.2 leaves the counts behind
// SLV_TR_COMPLETE undefined until a reset, so those four stand down until the
// next core reset. They also stand down while a test has given up on any RP's S
// port (aou_unjudged; SLV_TR_COMPLETE is one bit for all RPs), and R24 while it
// has given up on the activation handshake. While a test has given up on any
// RP's M port (aou_unjudged, after a response the local subordinate presents on
// purpose), R18, R19 and R20 stand down for every RP, since MST_TR_COMPLETE is
// one bit for all M ports. All of these last until the next core reset.
// Coverage (env.cg_tr_complete): every judged read, by the link's phase
// (ENABLED, or a deactivation under way: DEACTIVATE_START written while not
// DISABLED, or the remote die in DEACTIVATE, i.e. a DeactivateReq sent either
// way; only the deactivation is a target), by what was pending as the rules
// above count it, and by the bit read. It shows each bit was read 0 while work
// was pending during a deactivation, where a 1 would be REG-R16's or REG-R18's
// report.
// Coverage (env.cg_act_irq_owed): each read REG-R24 judges that shows the
// interrupt raised in this stay in DISABLED, by what it was owed for: requests
// the DUT had not sent, sent ones without a response, or both.
// Cost: per cycle a few comparisons; queues bounded by the requests in flight;
// one coverage sample per read.
class aou_t1_tr_done_chk extends uvm_component;
  `uvm_component_utils(aou_t1_tr_done_chk)

  uvm_analysis_imp #(aou_msg, aou_t1_tr_done_chk)       rem_msg_imp;  // L3 ap_tx_msg
  uvm_analysis_imp_trd_dut #(aou_msg, aou_t1_tr_done_chk) dut_msg_imp;  // L3 ap_rx_msg

  aou_core            rm;
  aou_axi_vif_t       s_vif[];
  aou_axi_vif_t       m_vif[];
  aou_t1_wdt_chk      wdt;
  aou_t1_crd_flow_chk crd;
  aou_t1_remote_mgr   rmgr;
  aou_t1_l1_pump_seq  pump;    // set by the env at run time
  aou_l3_model        model;
  aou_l3_cfg          l3_cfg;
  aou_t1_status       status;  // the activation state outputs
  aou_t1_rp_map_chk   rp_map;  // the port a response is for; null: the RP it names
  int unsigned        n_rp = AOU_T1_RP_COUNT;
  longint unsigned    slack = 8;
  longint unsigned    late = 512;
  int unsigned        idle = 100;

  protected virtual aou_wdt_if vif;
  protected bit [15:0] init_addr;
  protected bit [15:0] early_addr[4];   // WRITE_EARLY_RESPONSE_RPn
  protected int unsigned done_lsb;

  protected longint unsigned cyc;
  protected bit              in_rst = 1'b1;
  // SLV: decode cycles of the DUT's requests not yet matched by a response.
  protected longint unsigned slv_q[$];
  // MST: the remote die's requests not yet matched: the flit that carries
  // each and the cycle L1 finished driving it (0: not yet).
  protected int unsigned     mst_k[$];
  protected longint unsigned mst_t[$];
  protected int unsigned     mst_deliv;        // entries of mst_* already delivered
  protected longint unsigned mst_popped;
  protected bit              mst_off;          // R19/R20 stand down until a core reset
  protected bit              slv_off;          // R16/R17/R24/T1-L60 stand down until a core reset
  // The DUT's requests not yet answered, by local port, kind and wire ID
  // (slv_key()).
  protected int unsigned     slv_ids[bit [13:0]];
  // Decode cycles of each port's WriteReqs not yet matched by a WriteResp.
  protected longint unsigned wr_q[4][$];
  protected bit              m_stray;          // an M port given up on (aou_unjudged)
  protected int unsigned     epoch;
  // R19 reads awaiting their deadline: need = responses that must have come.
  protected longint unsigned jd_need[$];
  protected longint unsigned jd_left[$];       // counted cycles until the deadline
  protected longint unsigned jd_t[$];
  // Pin counts per RP: AW+AR handshakes minus B and last-R handshakes.
  protected int unsigned     s_out[];
  protected int unsigned     m_out[];
  protected int unsigned     m_prev[];         // m_out before its last change
  protected time             m_when[];         // when m_out last changed
  protected int unsigned     slv_idle;
  protected int unsigned     mst_idle;
  // T1-L60, per kind (0 write, 1 read) since the core reset: requests the DUT
  // sent, responses taken at the S ports, and when the last ones were taken.
  protected int unsigned     n_sent[2];
  protected int unsigned     n_done[2];
  protected time             done_t[2][16];
  // A read of AOU_INIT set up in one cycle, judged when its data returns.
  protected bit              rd_pend;
  protected int              rd_rp;            // WRITE_EARLY_RESPONSE_RPn; -1: AOU_INIT
  protected longint unsigned rd_cyc;
  protected bit              rd_slv_bad;
  protected bit              rd_slv_zero;
  protected bit              rd_mst_busy;
  protected bit              rd_mst_zero;
  protected longint unsigned rd_mst_need;      // 0: nothing to wait for
  protected int              rd_state;         // cv_state at the read
  protected bit              deact_asked;      // DEACTIVATE_START written, not DISABLED since
  protected int unsigned     deact_lsb;
  // REG-R24: ACTIVATE_START as written, until ENABLED clears it; whether it has
  // been 1, and INT_ACTIVATE_START 0, in this stay in DISABLED; a LinkReset
  // request since the core reset; and the cycles DISABLED has lasted with a
  // request unanswered, and with one the DUT sent.
  protected bit              act_start;
  protected bit              act_tried;
  protected bit              irq_low;
  protected bit              linkreset;
  protected int unsigned     owed_any;
  protected int unsigned     owed_sent;
  protected int unsigned     unsent;           // accepted at an S port, not decoded yet
  protected bit              rd_owed;
  protected int              rd_owed_for;      // cv_owed at the read
  protected int unsigned     act_lsb;

  protected int cv_state;
  protected int cv_slv;
  protected int cv_slv_val;
  protected int cv_mst;
  protected int cv_mst_val;
  covergroup cg_tr_complete;
    cp_state: coverpoint cv_state {
      `AOU_T1_TRD_FC_STATE(AOU_FC_CG)
    }
    cp_slv: coverpoint cv_slv {
      `AOU_T1_TRD_FC_SLV(AOU_FC_CG)
    }
    cp_slv_val: coverpoint cv_slv_val {
      `AOU_T1_TRD_FC_VAL(AOU_FC_CG)
    }
    cp_mst: coverpoint cv_mst {
      `AOU_T1_TRD_FC_MST(AOU_FC_CG)
    }
    cp_mst_val: coverpoint cv_mst_val {
      `AOU_T1_TRD_FC_VAL(AOU_FC_CG)
    }
    x_slv: cross cp_state, cp_slv, cp_slv_val;
    x_mst: cross cp_state, cp_mst, cp_mst_val;
  endgroup
  aou_fc_group fc_trd;
  protected int cv_owed;
  covergroup cg_act_irq_owed;
    cp_owed: coverpoint cv_owed {
      `AOU_T1_TRD_FC_OWED(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_owed;

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    rem_msg_imp = new("rem_msg_imp", this);
    dut_msg_imp = new("dut_msg_imp", this);
    cg_tr_complete = new();
    db = aou_fc_db::get();
    fc_trd = db.group("env.cg_tr_complete", fresh);
    if (fresh) begin
      p = fc_trd.cp("cp_state"); `AOU_T1_TRD_FC_STATE(AOU_FC_REG)
      p = fc_trd.cp("cp_slv"); `AOU_T1_TRD_FC_SLV(AOU_FC_REG)
      p = fc_trd.cp("cp_slv_val"); `AOU_T1_TRD_FC_VAL(AOU_FC_REG)
      p = fc_trd.cp("cp_mst"); `AOU_T1_TRD_FC_MST(AOU_FC_REG)
      p = fc_trd.cp("cp_mst_val"); `AOU_T1_TRD_FC_VAL(AOU_FC_REG)
      p = fc_trd.add_cross("x_slv", "cp_state cp_slv cp_slv_val");
      `AOU_T1_TRD_FC_X_SLV(AOU_FC_REG)
      p = fc_trd.add_cross("x_mst", "cp_state cp_mst cp_mst_val");
      `AOU_T1_TRD_FC_X_MST(AOU_FC_REG)
      fc_trd.plan("2.3", "x_slv", "deactivating,pending,zero");
      fc_trd.plan("2.2", "x_mst", "deactivating,m_port|unanswered,zero");
    end
    cg_act_irq_owed = new();
    fc_owed = db.group("env.cg_act_irq_owed", fresh);
    if (fresh) begin
      p = fc_owed.cp("cp_owed"); `AOU_T1_TRD_FC_OWED(AOU_FC_REG)
      fc_owed.plan("1.12");
    end
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db #(virtual aou_wdt_if)::get(this, "", "wdt", vif))
      `uvm_fatal(get_type_name(), "no aou_wdt_if under config_db key wdt")
    void'($value$plusargs("tr_done_slack=%d", slack));
    void'($value$plusargs("tr_done_late=%d", late));
    void'($value$plusargs("tr_done_idle=%d", idle));
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    super.end_of_elaboration_phase(phase);
    if (rm == null || wdt == null || model == null || status == null)
      `uvm_fatal(get_type_name(), "rm, wdt, model or status not set")
    init_addr = 16'(rm.get_reg_by_name("aou_init").get_offset());
    deact_lsb = rm.aou_init.deactivate_start.get_lsb_pos();
    foreach (early_addr[r]) begin
      uvm_reg rg = rm.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
      early_addr[r] = 16'(rg.get_offset());
    end
    done_lsb = rm.write_early_response_rp0.write_resp_done.get_lsb_pos();
    act_lsb = rm.aou_init.activate_start.get_lsb_pos();
    s_out = new[s_vif.size()];
    m_out = new[m_vif.size()];
    m_prev = new[m_vif.size()];
    m_when = new[m_vif.size()];
  endfunction

  function void reset_flush();
    slv_q.delete();
    mst_k.delete();
    mst_t.delete();
    mst_deliv = 0;
    mst_off = 1'b0;
    slv_off = 1'b0;
    slv_ids.delete();
    foreach (wr_q[r]) wr_q[r].delete();
    n_sent = '{default: 0};
    n_done = '{default: 0};
    m_stray = 1'b0;
    epoch = model.lnk.epoch;
    jd_need.delete();
    jd_left.delete();
    jd_t.delete();
    rd_pend = 1'b0;
    deact_asked = 1'b0;
    act_start = 1'b0;
    act_tried = 1'b0;
    irq_low = 1'b0;
    linkreset = 1'b0;
    owed_any = 0;
    owed_sent = 0;
    unsent = 0;
    slv_idle = 0;
    mst_idle = 0;
  endfunction

  protected static function bit is_req(aou_msg m);
    return m.msg_type inside {AOU_MT_WREQ, AOU_MT_RREQ};
  endfunction

  protected static function bit is_resp(aou_msg m);
    aou_msg_rdata rd;
    if (m.msg_type == AOU_MT_WRESP) return 1'b1;
    return m.msg_type == AOU_MT_RDATA && $cast(rd, m) && rd.last;
  endfunction

  // {read, ID} of a request or response message.
  protected static function bit [10:0] id_key(aou_msg m);
    aou_msg_req   q;
    aou_msg_wresp b;
    aou_msg_rdata r;
    if ($cast(q, m)) return {m.msg_type == AOU_MT_RREQ, q.id};
    if ($cast(b, m)) return {1'b0, b.id};
    if ($cast(r, m)) return {1'b1, r.id};
    return '0;
  endfunction

  // The local port a DUT request comes from (rsp = 0) or a remote response
  // returns to (rsp = 1), through the asymmetric RP mapping; -1: none.
  protected function int port_of(aou_msg m, bit rsp);
    bit [10:0] k = id_key(m);
    if (rp_map == null) return int'(m.rp);
    return rsp ? rp_map.rsp_port(int'(m.rp), k[9:0]) : rp_map.req_port(int'(m.rp), k[9:0]);
  endfunction

  // {port, read, ID} of a request or response; port 7 when none resolves.
  protected function bit [13:0] slv_key(aou_msg m, bit rsp);
    int x = port_of(m, rsp);
    return {(x < 0 || x >= int'(n_rp)) ? 3'd7 : 3'(x), id_key(m)};
  endfunction

  // MAS 7.2.2: a response that answers no request is dropped without counting
  // as a completion when the subordinate ID check of the port it reaches is on
  // and that port is not in a merge group of the asymmetric RP mapping.
  protected function bit stray_contained(aou_msg m);
    int x = port_of(m, 1'b1);
    uvm_reg rg;
    if (x < 0 || x >= int'(n_rp) || (rp_map != null && rp_map.merged(x))) return 1'b0;
    rg = rm.get_reg_by_name($sformatf("axi_slv_id_mismatch_err_rp%0d", x));
    return rg != null && rg.get_field_by_name("axi_slv_id_mismatch_en").get_mirrored_value() == 1;
  endfunction

  // A message the remote die put in a flit.
  function void write(aou_msg m);
    if (in_rst) return;
    if (is_resp(m)) begin
      bit [13:0] k = slv_key(m, 1'b1);
      if (!slv_ids.exists(k)) begin
        // A stray response: left out of the count when the DUT contains it.
        if (!stray_contained(m)) begin
          slv_off = 1'b1;
          wdt.stand_down();
        end
        return;
      end
      slv_ids[k]--;
      if (slv_ids[k] == 0) slv_ids.delete(k);
      if (slv_q.size() != 0) void'(slv_q.pop_front());
      if (k[10]) return;
      if (k[13]) begin
        wdt.stand_down();   // no S port to count it for
        return;
      end
      if (wr_q[k[12:11]].size() != 0) void'(wr_q[k[12:11]].pop_front());
      if (pump != null) wdt.note_resp(int'(k[12:11]), pump.n_handed + 1);
      return;
    end
    if (!is_req(m)) return;
    if (m.raw_g.size() != 0 || m.len_adj != 0 || m.flip_mask != 0) begin
      forget_mst();
      return;
    end
    if (mst_off || pump == null) return;
    mst_k.push_back(pump.n_handed + 1);
    mst_t.push_back(0);
  endfunction

  // A message of the DUT, decoded.
  function void write_trd_dut(aou_msg m);
    aou_msg_act a;
    if (in_rst) return;
    if (is_req(m)) begin
      bit [13:0] k = slv_key(m, 1'b0);
      slv_q.push_back(cyc);
      if (!k[10] && !k[13]) wr_q[k[12:11]].push_back(cyc);
      if (unsent != 0) unsent--;
      slv_ids[k]++;
      n_sent[m.msg_type == AOU_MT_RREQ]++;
    end
    if ($cast(a, m) && a.op == AOU_DEACT_REQ) judge_dreq(a);
    if (is_resp(m) && mst_k.size() != 0) begin
      void'(mst_k.pop_front());
      void'(mst_t.pop_front());
      if (mst_deliv > 0) mst_deliv--;
      mst_popped++;
    end
  endfunction

  // T1-L60. model.dreq_t: when the beat with this DeactivateReq was taken.
  protected function void judge_dreq(aou_msg_act a);
    if (!model.cfg.chk_deact_quiesce || slv_off || aou_unjudged::any(AOU_UJ_S) ||
        (a.forced_deact_mark() && model.cfg.force_deact_window()))
      return;
    aou_rule_log::check("T1-L60", get_type_name());
    foreach (n_sent[k]) begin
      int unsigned late_n = 0;
      while (late_n < 16 && late_n < n_done[k] &&
             done_t[k][(n_done[k] - 1 - late_n) % 16] >= model.dreq_t)
        late_n++;
      if (n_sent[k] <= n_done[k] - late_n) continue;
      aou_rule_log::fire("T1-L60", get_type_name());
      `uvm_error(get_type_name(), $sformatf(
          "T1-L60: DeactivateReq at %0t with %0d %s(s) sent before it not answered at the S port",
          model.dreq_t, n_sent[k] - (n_done[k] - late_n), k == 0 ? "write" : "read"))
    end
  endfunction

  // A response taken at an S port.
  protected function void note_done(bit rd);
    if (in_rst) return;
    done_t[rd][n_done[rd] % 16] = $time;
    n_done[rd]++;
  endfunction

  protected function void forget_mst();
    mst_k.delete();
    mst_t.delete();
    mst_deliv = 0;
    jd_need.delete();
    jd_left.delete();
    jd_t.delete();
    mst_off = 1'b1;
  endfunction

  task watch(int unsigned r, bit is_m);
    aou_axi_vif_t v = is_m ? m_vif[r] : s_vif[r];
    forever begin
      int unsigned n;
      @(v.mon_cb);
      n = is_m ? m_out[r] : s_out[r];
      if (v.mon_cb.resetn !== 1'b1) begin
        n = 0;
      end else begin
        if (v.mon_cb.awvalid === 1'b1 && v.mon_cb.awready === 1'b1) n++;
        if (v.mon_cb.arvalid === 1'b1 && v.mon_cb.arready === 1'b1) n++;
        if (!is_m && !in_rst) unsent += n - s_out[r];
        if (v.mon_cb.bvalid === 1'b1 && v.mon_cb.bready === 1'b1 && n > 0) begin
          n--;
          if (!is_m) note_done(1'b0);
        end
        if (v.mon_cb.rvalid === 1'b1 && v.mon_cb.rready === 1'b1 && v.mon_cb.rlast === 1'b1 &&
            n > 0) begin
          n--;
          if (!is_m) note_done(1'b1);
        end
      end
      if (!is_m) begin
        s_out[r] = n;
      end else if (n != m_out[r]) begin
        m_prev[r] = m_out[r];
        m_when[r] = $time;
        m_out[r] = n;
      end
    end
  endtask

  // A manager port had a burst out after every handshake sampled before this
  // cycle (one sampled in this time step may or may not have been counted).
  protected function bit m_busy();
    foreach (m_out[r]) begin
      int unsigned n = (m_when[r] == $time) ? m_prev[r] : m_out[r];
      if (n != 0) return 1'b1;
    end
    return 1'b0;
  endfunction

  protected function bit s_idle_now();
    if (slv_off || aou_unjudged::any(AOU_UJ_S) || !wdt.counting()) return 1'b0;
    foreach (s_out[r]) if (s_out[r] != 0) return 1'b0;
    for (int unsigned r = 0; r < n_rp && r < 4; r++) if (wdt.outstanding(r) != 0) return 1'b0;
    return slv_q.size() == 0;
  endfunction

  // REG-R24's condition, per cycle.
  protected function void step_owed();
    bit busy = slv_q.size() != 0;
    if (vif.mon_cb.ints[0] === 1'b1) linkreset = 1'b1;
    if (status.enabled) act_start = 1'b0;
    if (!status.disabled) begin
      act_tried = 1'b0;
      irq_low = 1'b0;
    end
    if (act_start) act_tried = 1'b1;
    if (vif.mon_cb.ints[4] === 1'b0) irq_low = 1'b1;
    if (!status.disabled || act_tried || linkreset || slv_off || aou_unjudged::any(AOU_UJ_S) ||
        aou_unjudged::any(AOU_UJ_LINK)) begin
      owed_any = 0;
      owed_sent = 0;
      return;
    end
    owed_sent = busy ? owed_sent + 1 : 0;
    foreach (s_out[r]) if (s_out[r] != 0) busy = 1'b1;
    owed_any = busy ? owed_any + 1 : 0;
  endfunction

  protected function bit m_idle_now();
    foreach (m_out[r]) if (m_out[r] != 0) return 1'b0;
    return !mst_off && mst_k.size() == 0 && (rmgr == null || rmgr.outstanding() == 0);
  endfunction

  // The DUT could send a response on every RP in this cycle.
  protected function bit resp_ready();
    if (crd == null) return 1'b1;
    for (int unsigned x = 0; x < n_rp; x++)
      if (!crd.can_send(x, AOU_CC_WRESP) || !crd.can_send(x, AOU_CC_RDATA)) return 1'b0;
    return 1'b1;
  endfunction

  protected function void step();
    bit rr;
    if (!m_stray && aou_unjudged::any(AOU_UJ_M)) begin
      m_stray = 1'b1;
      forget_mst();
    end
    // The remote die back in DISABLED with requests unanswered.
    if (model.lnk.epoch != epoch) begin
      epoch = model.lnk.epoch;
      deact_asked = 1'b0;
      if (mst_k.size() != 0) forget_mst();
    end
    while (pump != null && mst_deliv < mst_k.size() && mst_k[mst_deliv] <= pump.n_handed) begin
      mst_t[mst_deliv] = cyc;
      mst_deliv++;
    end
    rr = resp_ready();
    while (jd_need.size() != 0) begin
      if (mst_popped >= jd_need[0]) begin
        void'(jd_need.pop_front());
        void'(jd_left.pop_front());
        void'(jd_t.pop_front());
        continue;
      end
      if (jd_left[0] != 0) break;
      aou_rule_log::fire("REG-R19", get_type_name());
      `uvm_error(get_type_name(), $sformatf(
          {"REG-R19: MST_TR_COMPLETE read 1 at cycle %0d with %0d remote request(s) delivered ",
           "at least %0d cycles before still unanswered %0d response-ready cycles later"},
          jd_t[0], jd_need[0] - mst_popped, slack, late))
      void'(jd_need.pop_front());
      void'(jd_left.pop_front());
      void'(jd_t.pop_front());
    end
    if (rr) foreach (jd_left[i]) if (jd_left[i] != 0) jd_left[i]--;
    slv_idle = s_idle_now() ? slv_idle + 1 : 0;
    mst_idle = m_idle_now() ? mst_idle + 1 : 0;
    step_owed();
  endfunction

  // The responses that must come for the reads of 1 now to be right: those of
  // every request delivered at least slack cycles ago (0: none).
  protected function longint unsigned mst_need();
    int unsigned n = 0;
    if (mst_off) return 0;
    while (n < mst_deliv && mst_t[n] + slack <= cyc) n++;
    return n == 0 ? 0 : mst_popped + longint'(n);
  endfunction

  protected function void judge(bit [31:0] d);
    // After a stray response the DUT does not contain, its count of requests
    // answered is undefined (MAS 7.2.2), so a read of 1 is not judged.
    if (!slv_off && !aou_unjudged::any(AOU_UJ_S)) aou_rule_log::check("REG-R16", get_type_name());
    if (d[9] && rd_slv_bad && !slv_off && !aou_unjudged::any(AOU_UJ_S)) begin
      aou_rule_log::fire("REG-R16", get_type_name());
      `uvm_error(get_type_name(), $sformatf(
          {"REG-R16: SLV_TR_COMPLETE read 1 (AOU_INIT 0x%08h) with %0d request(s) the DUT sent ",
           "unanswered, the oldest decoded %0d cycles before"}, d, slv_q.size(),
          slv_q.size() != 0 ? rd_cyc - slv_q[0] : 0))
    end
    if (rd_slv_zero) begin
      aou_rule_log::check("REG-R17", get_type_name());
      if (!d[9]) begin
        aou_rule_log::fire("REG-R17", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
            {"REG-R17: SLV_TR_COMPLETE read 0 (AOU_INIT 0x%08h) after %0d cycles with every ",
             "request the DUT sent answered"}, d, idle))
      end
    end
    if (rd_owed && d[3] && !d[9] && !d[0] && !status.linkreset_masked()) begin
      aou_rule_log::check("REG-R24", get_type_name());
      if (!d[8]) begin
        aou_rule_log::fire("REG-R24", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
            {"REG-R24: INT_ACTIVATE_START read 0 (AOU_INIT 0x%08h) in DISABLED with ",
             "ACTIVATE_START 0 and a request unanswered (%0d sent)"}, d, slv_q.size()))
      end else if (irq_low) begin
        cv_owed = rd_owed_for;
        cg_act_irq_owed.sample();
        fc_owed.sample(cv_owed);
      end
    end
    if (!m_stray) aou_rule_log::check("REG-R18", get_type_name());
    if (d[10] && rd_mst_busy && !m_stray) begin
      aou_rule_log::fire("REG-R18", get_type_name());
      `uvm_error(get_type_name(), $sformatf(
          "REG-R18: MST_TR_COMPLETE read 1 (AOU_INIT 0x%08h) with a manager-port burst outstanding",
          d))
    end
    if (d[10] && rd_mst_need != 0) begin
      aou_rule_log::check("REG-R19", get_type_name());
      if (jd_need.size() < 64) begin
        jd_need.push_back(rd_mst_need);
        jd_left.push_back(late);
        jd_t.push_back(rd_cyc);
      end
    end
    if (rd_mst_zero) begin
      aou_rule_log::check("REG-R20", get_type_name());
      if (!d[10]) begin
        aou_rule_log::fire("REG-R20", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
            {"REG-R20: MST_TR_COMPLETE read 0 (AOU_INIT 0x%08h) after %0d cycles with every ",
             "remote request answered and the manager ports idle"}, d, idle))
      end
    end
    // No coverage while a test has given up on any S or M port (aou_unjudged)
    // or after a stray response the DUT does not contain: the bits are shared
    // by every RP, and the rules above stand down then.
    if (slv_off || aou_unjudged::any(AOU_UJ_S) || aou_unjudged::any(AOU_UJ_M)) return;
    cv_state = rd_state;
    cv_slv = rd_slv_bad ? 1 : 0;
    cv_slv_val = d[9] ? 1 : 0;
    cv_mst = rd_mst_busy ? 1 : rd_mst_need != 0 ? 2 : mst_off ? 3 : 0;
    cv_mst_val = d[10] ? 1 : 0;
    cg_tr_complete.sample();
    fc_trd.sample(cv_state, cv_slv, cv_slv_val, cv_mst, cv_mst_val);
  endfunction

  // A read of WRITE_EARLY_RESPONSE_RPn (n: rd_rp) returned d.
  protected function void judge_done(bit [31:0] d);
    if (slv_off || aou_unjudged::any(AOU_UJ_S)) return;
    aou_rule_log::check("FEAT-R28", get_type_name());
    if (d[done_lsb] ? rd_slv_bad : rd_slv_zero) begin
      aou_rule_log::fire("FEAT-R28", get_type_name());
      `uvm_error(get_type_name(), $sformatf(
          "FEAT-R28: RP%0d WRITE_RESP_DONE read %0b (0x%08h) with %0d of its writes unanswered",
          rd_rp, d[done_lsb], d, wr_q[rd_rp].size()))
    end
  endfunction

  // The link's phase for the coverage: 0 ENABLED with no deactivation asked,
  // 1 a deactivation under way, 2 any other state.
  protected function int link_phase();
    if (model.lnk.state == AOU_LS_DEACTIVATE) return 1;
    if (model.lnk.state != AOU_LS_ENABLED) return 2;
    return deact_asked ? 1 : 0;
  endfunction

  task run_phase(uvm_phase phase);
    foreach (s_vif[r]) begin
      fork
        automatic int unsigned rr = r;
        watch(rr, 1'b0);
      join_none
    end
    foreach (m_vif[r]) begin
      fork
        automatic int unsigned rr = r;
        watch(rr, 1'b1);
      join_none
    end
    forever begin
      @(vif.mon_cb);
      cyc++;
      if (vif.mon_cb.core_rst_n !== 1'b1) begin
        if (!in_rst) reset_flush();
        in_rst = 1'b1;
        continue;
      end
      if (in_rst) begin
        reset_flush();
        in_rst = 1'b0;
      end
      step();
      if (vif.mon_cb.psel === 1'b1 && vif.mon_cb.penable === 1'b0 &&
          vif.mon_cb.pwrite === 1'b1 && vif.mon_cb.paddr === init_addr &&
          vif.mon_cb.pwdata[deact_lsb] === 1'b1 && model.lnk.state != AOU_LS_DISABLED)
        deact_asked = 1'b1;
      if (vif.mon_cb.psel === 1'b1 && vif.mon_cb.penable === 1'b0 &&
          vif.mon_cb.pwrite === 1'b1 && vif.mon_cb.paddr === init_addr)
        act_start = vif.mon_cb.pwdata[act_lsb] === 1'b1;
      if (rd_pend && vif.mon_cb.psel === 1'b1 && vif.mon_cb.penable === 1'b1 &&
          vif.mon_cb.pready === 1'b1) begin
        rd_pend = 1'b0;
        if (rd_rp < 0) judge(vif.mon_cb.prdata);
        else judge_done(vif.mon_cb.prdata);
      end
      if (vif.mon_cb.psel === 1'b1 && vif.mon_cb.penable === 1'b0 &&
          vif.mon_cb.pwrite === 1'b0 && vif.mon_cb.paddr === init_addr) begin
        rd_pend = 1'b1;
        rd_rp = -1;
        rd_cyc = cyc;
        rd_slv_bad = slv_q.size() != 0 && slv_q[0] + slack <= cyc;
        rd_slv_zero = slv_idle >= idle;
        rd_mst_busy = m_busy();
        rd_mst_zero = mst_idle >= idle;
        rd_mst_need = mst_need();
        rd_state = link_phase();
        rd_owed = longint'(owed_any) >= slack;
        rd_owed_for = longint'(owed_sent) < slack ? 0 : unsent != 0 ? 1 : 2;
      end
      if (vif.mon_cb.psel === 1'b1 && vif.mon_cb.penable === 1'b0 && vif.mon_cb.pwrite === 1'b0)
        for (int unsigned r = 0; r < n_rp; r++)
          if (vif.mon_cb.paddr === early_addr[r]) begin
            rd_pend = 1'b1;
            rd_rp = int'(r);
            rd_slv_bad = wr_q[r].size() != 0 && wr_q[r][0] + slack <= cyc;
            rd_slv_zero = slv_idle >= idle;
          end
    end
  endtask
endclass
