// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Passive checks on what the DUT's RX FIFOs hold and on its deactivation gate.
// A remote WriteReq/ReadReq (3 granules) sits in the DUT's RX FIFO from the
// remote die sending it until its AW/AR handshake on the M port, give or take
// what the stages between the FIFO and the M port hold (register slice,
// splitter, width converter: at most `slack` messages per RP and class).
// Splitting only adds handshakes, so it never makes the checks stricter.
// T1-C41 (MAS 3.9: credit returns at RX FIFO dequeue): the credit the DUT still
//   holds for RP r, its maximum minus the remote die's counter, covers every
//   such message beyond the slack.
// T1-L40 (MAS 7.3.2/7.3.4: the FIFO is emptied before ActivateReq): no more
//   than the slack of them is still waiting when the DUT's ActivateReq arrives.
// T1-L46 (MAS 7.1 DEACTIVATE_TIME_OUT_VALUE: a quiet window of 2^(v+3) cycles
//   with nothing to transmit, which may already have elapsed): a DeactivateReq
//   comes at least 2^(v+3) cycles after the DUT's last credited message, less
//   tov_slack for a message that waits in its flit after it is packed. A
//   DeactivateReq needs about 5 cycles to follow a message even with no window,
//   so a larger tov_slack would never fail at v = 0. The DeactivateReq that
//   AOU_CON0.DEACTIVATE_FORCE sends (marked PropertyReq=1, taken from the RTL)
//   skips the DEACTIVATE_START conditions, so it is exempt.
//   The bench sees the last message when its flit's last beat crosses the FDI,
//   but the DUT may start the window as soon as the message is packed into
//   that flit; no document says which. Backpressure is a stress scenario, so
//   the cycles the Adapter holds the DUT's TX meanwhile are added to the
//   allowance: on the PHY carrying the link (the active PHY of a two-PHY
//   build; the other carries no traffic, so its stalls delay nothing),
//   lp_valid high with pl_trdy low, or a stall handshake (pl_stallreq or
//   lp_stallack high). The packing is not visible
//   on the ports, so they are counted from the end of the flit before the
//   message's flit, or from the last cycle the DUT presented nothing and no
//   stall was under way if that is later (it had no flit ready then), to the
//   end of the message's flit.
//   A response the DUT accepts once it has decided the DeactivateReq follows it
//   on the FDI (taken from the RTL; the MAS does not state this order).
//   A ReadData or WriteResp that waits for TX credit does not hold the window.
//   That is taken from the RTL: MAS 7.1 and 7.2.2 and the integration guide
//   say it keeps the window open. If its credit arrives as the DUT decides the
//   DeactivateReq it goes out just ahead of it. So a short gap is right if the
//   window had passed before a response sent since DEACTIVATE_START was written
//   and only responses followed (late_rsp). The check does not look at the
//   credit, so a window cut short behind such a response is missed.
// Once the remote die sends beyond its credit or the DUT requests LinkReset
// (injection tests: the DUT may drop messages), the checks other than T1-L46
// stop until the reset that recovers from it (reset_flush()).
// Coverage (aou_t1_link_obs_fc_bins.svh): env.cg_crdtgrant, each CrdtGrant the
// DUT sends, initial or later in its activation; env.cg_quiet, each
// DeactivateReq the DUT sends, its quiet time against the programmed window;
// env.cg_deact_race, an S-port request against the cycle the DUT may decide its
// DeactivateReq (from the S ports, the DEACTIVATE_START writes on APB and the
// DUT's messages); env.cg_link_event, each link event and core reset with the
// activation state and the S- and M-port transactions outstanding (pins).
`uvm_analysis_imp_decl(_rxf_flit)

class aou_t1_rx_fifo_chk extends uvm_component;
  `uvm_component_utils(aou_t1_rx_fifo_chk)

  uvm_analysis_imp #(aou_msg, aou_t1_rx_fifo_chk) dut_imp;   // DUT -> remote die messages
  // DUT TX flits, every PHY
  uvm_analysis_imp_rxf_flit #(ucie_flit_item, aou_t1_rx_fifo_chk) tx_flit_imp;

  aou_axi_vif_t  vif[];                        // M ports
  // FDI backpressure (T1-L46): the PHY carrying the link
  virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)) mb_vif;
  aou_l3_model   model;
  aou_t1_status  status;
  aou_core       rm;
  aou_t1_dbg_fifo_chk dbg;                     // debug-window accesses answered (optional)
  // Each optional. Coverage only: the S ports, the early-response model and the
  // bring-up model (FDI link state). APB (DEACTIVATE_START writes): also T1-L46.
  aou_axi_vif_t  s_vif[];
  aou_t1_wdt_chk wdt;
  aou_bringup_model brg;
  virtual aou_apb_if #(.ADDR_W(32), .DATA_W(32)) apb_vif;
  int unsigned   slack = 8;                    // messages per RP and class
  int unsigned   tov_slack = 2;                // cycles (T1-L46)

  protected longint unsigned cycle;
  protected int unsigned     hs[AOU_RP_MAX][2];      // M-port AW, AR handshakes
  protected int unsigned     answered[AOU_RP_MAX][2]; // WriteResp, last ReadData the DUT sent
  protected int unsigned     base[AOU_RP_MAX][2];    // remote granules sent at the last flush
  protected int unsigned     dbg_base[AOU_RP_MAX][2]; // debug-window answers at the last flush
  protected bit              flagged[AOU_RP_MAX][2];
  protected int unsigned     n_c41;           // T1-C41 evaluations, for the ledger
  protected bit              crd_off;
  // What had stopped the checks before the last reset, which no longer does.
  protected int unsigned     underflows0;
  protected int unsigned     linkresets0;
  protected bit              req_seen;
  protected longint          last_msg = -1;
  // FDI backpressure on the DUT's TX, for T1-L46: n_held counts the cycles the
  // Adapter held it; held_idle is n_held at the last cycle the PHY presented
  // no beat and had no stall under way; end_t and end_held are the end time and
  // n_held of the last two flits (one entry per beat on a wide FDI), [0]
  // newest; msg_bp is the backpressure charged to the last credited message.
  protected longint unsigned n_held;
  protected longint unsigned held_idle;
  protected time             end_t[2];
  protected longint unsigned end_held[2];
  protected int unsigned     n_ends;
  protected longint unsigned msg_bp;
  // T1-L46: with DEACTIVATE_START written, the window had passed before a
  // response, and the DUT has sent only responses since.
  protected bit              late_rsp;
  // DUT CrdtGrants in the current activation. Credits may be sent only after
  // the endpoint's own ActivateAck (AoU v0.8 8.2, 8.4), and the DUT sends its
  // initial grant with that ActivateAck, which precedes its own ActivateReq
  // when the remote die starts the activation; so an activation starts at the
  // DUT's ActivateAck (and the count restarts at a reset).
  protected int unsigned     n_grant;
  // Transactions outstanding per port (AW and AR handshakes less B and last-R
  // handshakes), for the coverage.
  protected int unsigned     s_out[AOU_RP_MAX];
  protected int unsigned     m_out[AOU_RP_MAX];
  protected bit              deact_asked;   // DEACTIVATE_START written, no DeactivateReq yet
  protected bit              armed;         // the DUT may decide its DeactivateReq ...
  protected longint unsigned arm_cyc;       // ... from this cycle on
  protected int unsigned     n_dis;         // status.n_disabled last cycle
  protected aou_brg_state_e  brg_prev = BRG_RESET;
  protected bit              rst_prev;      // the AXI ports out of reset last cycle

  protected int cv_grant;
  protected int cv_tov;
  protected int cv_quiet;
  protected int cv_race;
  protected int cv_event;
  protected int cv_act;
  protected int cv_out;
  covergroup cg_crdtgrant;
    cp_grant: coverpoint cv_grant {
      `AOU_T1_LINK_FC_GRANT(AOU_FC_CG)
    }
  endgroup
  covergroup cg_quiet;
    cp_tov: coverpoint cv_tov {
      `AOU_T1_LINK_FC_TOV(AOU_FC_CG)
    }
    cp_quiet: coverpoint cv_quiet {
      `AOU_T1_LINK_FC_QUIET(AOU_FC_CG)
    }
    x_tov_quiet: cross cp_tov, cp_quiet;
  endgroup
  covergroup cg_deact_race;
    cp_race: coverpoint cv_race {
      `AOU_T1_LINK_FC_RACE(AOU_FC_CG)
    }
  endgroup
  covergroup cg_link_event;
    cp_event: coverpoint cv_event {
      `AOU_T1_LINK_FC_EVENT(AOU_FC_CG)
    }
    cp_act: coverpoint cv_act {
      `AOU_T1_LINK_FC_ACT(AOU_FC_CG)
    }
    cp_out: coverpoint cv_out {
      `AOU_T1_LINK_FC_OUT(AOU_FC_CG)
    }
    x_act: cross cp_event, cp_act;
    x_out: cross cp_event, cp_out;
  endgroup
  aou_fc_group fc_grant;
  aou_fc_group fc_quiet;
  aou_fc_group fc_race;
  aou_fc_group fc_link_event;

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    string xs[2];
    super.new(name, parent);
    xs = '{"x_act", "x_out"};
    dut_imp = new("dut_imp", this);
    tx_flit_imp = new("tx_flit_imp", this);
    cg_crdtgrant = new();
    cg_quiet = new();
    cg_deact_race = new();
    cg_link_event = new();
    db = aou_fc_db::get();
    fc_grant = db.group("env.cg_crdtgrant", fresh);
    if (fresh) begin
      p = fc_grant.cp("cp_grant"); `AOU_T1_LINK_FC_GRANT(AOU_FC_REG)
      `AOU_T1_LINK_FC_GRANT_TAG(AOU_FC_REG)
      fc_grant.plan("3.1 3.24", "cp_grant", "first");
    end
    fc_quiet = db.group("env.cg_quiet", fresh);
    if (fresh) begin
      p = fc_quiet.cp("cp_tov"); `AOU_T1_LINK_FC_TOV(AOU_FC_REG)
      p = fc_quiet.cp("cp_quiet"); `AOU_T1_LINK_FC_QUIET(AOU_FC_REG)
      p = fc_quiet.add_cross("x_tov_quiet", "cp_tov cp_quiet");
      `AOU_T1_LINK_FC_X_QUIET(AOU_FC_REG)
      fc_quiet.plan("2.12", "cp_tov");
      fc_quiet.plan("2.12", "x_tov_quiet", "*,at_window|long_quiet");
    end
    fc_race = db.group("env.cg_deact_race", fresh);
    if (fresh) begin
      p = fc_race.cp("cp_race"); `AOU_T1_LINK_FC_RACE(AOU_FC_REG)
      fc_race.plan("2.3 2.13");
    end
    fc_link_event = db.group("env.cg_link_event", fresh);
    if (fresh) begin
      p = fc_link_event.cp("cp_event"); `AOU_T1_LINK_FC_EVENT(AOU_FC_REG)
      p = fc_link_event.cp("cp_act"); `AOU_T1_LINK_FC_ACT(AOU_FC_REG)
      `AOU_T1_LINK_FC_ACT_TAG(AOU_FC_REG)
      p = fc_link_event.cp("cp_out"); `AOU_T1_LINK_FC_OUT(AOU_FC_REG)
      p = fc_link_event.add_cross("x_act", "cp_event cp_act");
      `AOU_T1_LINK_FC_X_ACT_TAG(AOU_FC_REG)
      `AOU_T1_LINK_FC_X_ACT_L1(AOU_FC_REG)
      p = fc_link_event.add_cross("x_out", "cp_event cp_out");
      `AOU_T1_LINK_FC_X_OUT_L1(AOU_FC_REG)
      foreach (xs[i]) begin
        fc_link_event.plan("18.13", xs[i], "retrain,*");
        fc_link_event.plan("18.14", xs[i], "linkerror,*");
        fc_link_event.plan("18.15", xs[i], "l1,*");
        fc_link_event.plan("18.17", xs[i], "linkdown,*");
        fc_link_event.plan("11.11", xs[i], "core_reset,*");
      end
    end
  endfunction

  // Requests the remote die sent on RP r (k: 0 WriteReq, 1 ReadReq) whose AW/AR
  // has not been taken on the M port yet. A request leaves the FIFO either at
  // its M-port handshake or, for a debug-window access, when the window
  // answers it inside the DUT; the two add up. A request the DUT answered has
  // left the FIFO in any case, which covers answers the DUT makes up itself.
  function int unsigned waiting(int unsigned r, int unsigned k);
    aou_cred_class_e c = k == 0 ? AOU_CC_WREQ : AOU_CC_RREQ;
    int unsigned sent = (model.crd.tx_consumed[r][c] - base[r][k]) / 3;
    int unsigned gone = hs[r][k] + dbg_answered(r, k);
    if (answered[r][k] > gone) gone = answered[r][k];
    return (sent > gone) ? sent - gone : 0;
  endfunction

  function int unsigned dbg_answered(int unsigned r, int unsigned k);
    return (dbg == null) ? 0 : dbg.dbg_done[r][k] - dbg_base[r][k];
  endfunction

  function void reset_flush();
    deact_asked = 1'b0;
    armed = 1'b0;
    foreach (hs[r, k]) begin
      aou_cred_class_e c = k == 0 ? AOU_CC_WREQ : AOU_CC_RREQ;
      hs[r][k] = 0;
      answered[r][k] = 0;
      base[r][k] = model.crd.tx_consumed[r][c];
      dbg_base[r][k] = (dbg == null) ? 0 : dbg.dbg_done[r][k];
      flagged[r][k] = 1'b0;
    end
    crd_off = 1'b0;
    underflows0 = model.crd.tx_underflows;
    linkresets0 = linkresets();
    req_seen = 1'b0;
    last_msg = -1;
    n_grant = 0;
    n_ends = 0;
    held_idle = n_held;
    msg_bp = 0;
    late_rsp = 1'b0;
  endfunction

  protected function int unsigned linkresets();
    return (status == null) ? 0 : status.rises["INT_REQ_LINKRESET"];
  endfunction

  task run_phase(uvm_phase phase);
    if (vif.size() == 0 || model == null) return;
    reset_flush();
    if (apb_vif != null && rm != null && status != null) fork watch_apb(); join_none
    forever begin
      @(vif[0].mon_cb);
      cycle++;
      sample_fdi();
      // A core reset (I_RESETN or AOU_SW_RESET, on the AXI ports' reset) is a
      // link event for the coverage, with the counts from before it.
      if (vif[0].mon_cb.resetn !== 1'b1 && rst_prev) sample_event(4);
      rst_prev = vif[0].mon_cb.resetn === 1'b1;
      foreach (vif[r]) begin
        if (vif[r] == null || r >= AOU_RP_MAX) continue;
        if (vif[r].mon_cb.awvalid === 1'b1 && vif[r].mon_cb.awready === 1'b1) hs[r][0]++;
        if (vif[r].mon_cb.arvalid === 1'b1 && vif[r].mon_cb.arready === 1'b1) hs[r][1]++;
        void'(count_out(r, 1'b0));
      end
      observe();
      if (!crd_off && (model.crd.tx_underflows != underflows0 || linkresets() != linkresets0))
        begin
        crd_off = 1'b1;
        `uvm_info(get_type_name(), {"credit checks off until the next reset: injection or ",
                                     "LinkReset request"}, UVM_LOW)
      end
      if (crd_off) continue;
      check_held();
      if (model.lnk.req_rcvd && !req_seen) check_activate();
      req_seen = model.lnk.req_rcvd;
    end
  endtask

  // Per cycle: whether the Adapter holds the DUT's TX on the PHY carrying the
  // link (lp_valid with pl_trdy low, or a stall handshake), or that TX is idle
  // (nothing presented and no stall).
  protected function void sample_fdi();
    if (mb_vif == null) return;
    if (mb_vif.mon_cb.pl_stallreq === 1'b1 || mb_vif.mon_cb.lp_stallack === 1'b1 ||
        mb_vif.mon_cb.lp_valid === 1'b1 && mb_vif.mon_cb.pl_trdy !== 1'b1)
      n_held++;
    else if (mb_vif.mon_cb.lp_valid !== 1'b1)
      held_idle = n_held;
  endfunction

  // A DUT TX flit has ended (FDI monitor, on its last beat). The monitor
  // publishes it before L3 decodes its messages, so when a credited message
  // arrives, end_*[0] is its flit and end_*[1] the flit before.
  function void write_rxf_flit(ucie_flit_item f);
    if (n_ends != 0 && end_t[0] == $time) return;   // another flit of the same beat
    end_t[1] = end_t[0];
    end_held[1] = end_held[0];
    end_t[0] = $time;
    end_held[0] = n_held;
    if (n_ends < 2) n_ends++;
  endfunction

  // Backpressure between the packing of the message just decoded and the end
  // of its flit, bounded as the header says.
  protected function longint unsigned flit_backpressure();
    longint unsigned from = held_idle;
    if (n_ends == 2 && end_held[1] > from) from = end_held[1];
    return n_held - from;
  endfunction

  // A request a local manager handed to the DUT is unanswered at some S port.
  function bit s_busy();
    foreach (s_out[r]) if (s_out[r] != 0) return 1'b1;
    return 1'b0;
  endfunction

  // Updates the transactions outstanding at S port (is_s) or M port r with
  // this cycle's handshakes. Returns bit 0: a new AW or AR; bit 1: a B or last R.
  protected function bit [1:0] count_out(int unsigned r, bit is_s);
    aou_axi_vif_t v = is_s ? s_vif[r] : vif[r];
    int unsigned n = is_s ? s_out[r] : m_out[r];
    bit [1:0] ev = 2'b00;
    if (v.mon_cb.resetn !== 1'b1) begin
      n = 0;
    end else begin
      if (v.mon_cb.awvalid === 1'b1 && v.mon_cb.awready === 1'b1) begin
        n++;
        ev[0] = 1'b1;
      end
      if (v.mon_cb.arvalid === 1'b1 && v.mon_cb.arready === 1'b1) begin
        n++;
        ev[0] = 1'b1;
      end
      if (v.mon_cb.bvalid === 1'b1 && v.mon_cb.bready === 1'b1 && n > 0) begin
        n--;
        ev[1] = 1'b1;
      end
      if (v.mon_cb.rvalid === 1'b1 && v.mon_cb.rready === 1'b1 && v.mon_cb.rlast === 1'b1 &&
          n > 0) begin
        n--;
        ev[1] = 1'b1;
      end
    end
    if (is_s) s_out[r] = n;
    else m_out[r] = n;
    return ev;
  endfunction

  // DEACTIVATE_START written (the setup cycle of an APB write of AOU_INIT with
  // the bit set) while the DUT is not DISABLED, where the bit clears itself.
  protected task watch_apb();
    uvm_reg_addr_t init = rm.aou_init.get_address();
    int unsigned lsb = rm.aou_init.deactivate_start.get_lsb_pos();
    forever begin
      @(apb_vif.mon_cb);
      if (apb_vif.mon_cb.psel === 1'b1 && apb_vif.mon_cb.penable === 1'b0 &&
          apb_vif.mon_cb.pwrite === 1'b1 && uvm_reg_addr_t'(apb_vif.mon_cb.paddr) == init &&
          apb_vif.mon_cb.pwdata[lsb] === 1'b1 && !status.disabled)
        deact_asked = 1'b1;
    end
  endtask

  // Per cycle, for the coverage: the S ports against the DeactivateReq
  // decision, and the FDI link events.
  protected function void observe();
    bit req = 1'b0;
    bit done = 1'b0;
    bit idle = 1'b1;
    foreach (s_vif[r]) begin
      bit [1:0] ev;
      if (s_vif[r] == null || r >= AOU_RP_MAX) continue;
      ev = count_out(r, 1'b1);
      req |= ev[0];
      done |= ev[1];
      if (s_out[r] != 0) idle = 1'b0;
    end
    if (status != null && status.n_disabled != n_dis) begin
      n_dis = status.n_disabled;
      deact_asked = 1'b0;
      late_rsp = 1'b0;
      armed = 1'b0;
    end
    if (armed && req) begin
      sample_race(int'(cycle - arm_cyc));
      armed = 1'b0;
    end
    // A B or last R that leaves every S port idle: the DUT may decide in the
    // next cycle, if everything else it waits for already holds.
    if (done && !req && idle && !armed && deact_asked && early_idle() && rm != null &&
        model.lnk.state inside {AOU_LS_ENABLED, AOU_LS_DEACTIVATE}) begin
      int unsigned v = int'(rm.aou_init.deactivate_time_out_value.get_mirrored_value());
      if (last_msg < 0 || longint'(cycle) + 1 - last_msg >= (longint'(1) << (v + 3))) begin
        armed = 1'b1;
        arm_cyc = cycle + 1;
      end
    end
    if (brg != null && brg.st != brg_prev) begin
      case (brg.st)
        BRG_RETRAIN:   sample_event(0);
        BRG_LINKERROR: sample_event(1);
        BRG_L1:        sample_event(2);
        BRG_LINKDOWN:  sample_event(3);
        default: ;
      endcase
      brg_prev = brg.st;
    end
  endfunction

  // No write outstanding behind an early response: on every RP with early
  // response on, the watchdog's own count of writes the remote die has not
  // answered is zero. The count is internal, so this is coverage only. With
  // early response off the B at the pin is the remote die's.
  protected function bit early_idle();
    if (wdt == null || rm == null) return 1'b1;
    for (int unsigned r = 0; r < s_vif.size() && r < 4; r++) begin
      uvm_reg rg = rm.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
      if (rg != null && rg.get_field_by_name("early_bresp_en").get_mirrored_value() != 0 &&
          wdt.cov_outstanding(r) != 0)
        return 1'b0;
    end
    return 1'b1;
  endfunction

  protected function void sample_race(int d);
    cv_race = d;
    cg_deact_race.sample();
    fc_race.sample(cv_race);
    if (d < 0)
      `uvm_info(get_type_name(), "DeactivateReq with no S-port request after its decision point",
                UVM_MEDIUM)
    else
      `uvm_info(get_type_name(), $sformatf(
          "S-port request %0d cycles after the DeactivateReq decision point", d), UVM_LOW)
  endfunction

  protected function void sample_event(int unsigned ev);
    bit s = s_busy();
    bit m = 1'b0;
    foreach (m_out[r]) if (m_out[r] != 0) m = 1'b1;
    cv_event = int'(ev);
    cv_act = int'(model.lnk.state);
    cv_out = int'({m, s});
    cg_link_event.sample();
    fc_link_event.sample(cv_event, cv_act, cv_out);
  endfunction

  protected function void check_held();
    if (!(model.lnk.state inside {AOU_LS_ENABLED, AOU_LS_DEACTIVATE})) return;
    foreach (vif[r]) begin
      if (r >= AOU_RP_MAX) continue;
      for (int unsigned k = 0; k < 2; k++) begin
        aou_cred_class_e c = k == 0 ? AOU_CC_WREQ : AOU_CC_RREQ;
        int unsigned mx = model.cfg.dut_max_cred[r][c];
        int unsigned w = waiting(r, k);
        int unsigned held;
        bit bad;
        if (mx == 0 || model.crd.tx_cred[r][c] > mx) continue;
        held = mx - model.crd.tx_cred[r][c];
        bad = 3 * w > held + 3 * slack;
        if (bad && !flagged[r][k]) begin
          aou_rule_log::fire("T1-C41", get_type_name());
          `uvm_error(get_type_name(), $sformatf(
              {"T1-C41: RP%0d %s: the DUT holds %0d credits but %0d requests (%0d granules) ",
               "still wait for the M port; at most %0d may have left the RX FIFO"},
              r, aou_cc_name(c), held, w, 3 * w, slack))
        end
        if (!flagged[r][k]) n_c41++;
        flagged[r][k] = bad;
      end
    end
  endfunction

  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    aou_rule_log::check("T1-C41", get_type_name(), n_c41);
  endfunction

  protected function void check_activate();
    foreach (vif[r]) begin
      if (r >= AOU_RP_MAX) continue;
      for (int unsigned k = 0; k < 2; k++) begin
        int unsigned w = waiting(r, k);
        aou_rule_log::check("T1-L40", get_type_name());
        if (w > slack) begin
          aou_rule_log::fire("T1-L40", get_type_name());
          `uvm_error(get_type_name(), $sformatf(
              {"T1-L40: DUT ActivateReq with %0d remote %s on RP%0d still in its RX FIFO ",
               "(M port has not taken them; slack %0d)"},
              w, k == 0 ? "WriteReq" : "ReadReq ", r, slack))
        end
      end
    end
  endfunction

  // The quiet window, less the allowance, has passed between the last credited
  // message and the response just decoded (T1-L46). Unlike a DeactivateReq, which
  // starts its own flit, a response can enter the last quarter of a flit. On a
  // 32-byte FDI it then ends up to 6 beats sooner after its packing than a message
  // from the first quarter; the DUT's 3 cycles from the end of the window to the
  // packing (taken from the RTL) cover half of that, so one cycle is added to
  // tov_slack.
  protected function bit window_passed();
    int unsigned v;
    if (rm == null || last_msg < 0) return 1'b1;
    v = int'(rm.aou_init.deactivate_time_out_value.get_mirrored_value());
    return longint'(cycle) - last_msg + longint'(tov_slack) + 1 + longint'(msg_bp) >=
           (longint'(1) << (v + 3));
  endfunction

  protected function void retire(aou_msg m);
    aou_msg_rdata rd;
    if (m.msg_type == AOU_MT_WRESP && int'(m.rp) < AOU_RP_MAX) answered[m.rp][0]++;
    if ($cast(rd, m) && rd.last && int'(m.rp) < AOU_RP_MAX) answered[m.rp][1]++;
  endfunction

  function void write(aou_msg m);
    aou_msg_act a;
    aou_msg_crdtgrant g;
    if ($cast(a, m) && a.op == AOU_ACT_ACK) n_grant = 0;
    if ($cast(g, m)) begin
      cv_grant = (n_grant == 0) ? 0 : 1;
      n_grant++;
      cg_crdtgrant.sample();
      fc_grant.sample(cv_grant);
    end
    if (m.cred_class() != AOU_CC_NONE) begin
      late_rsp = m.cred_class() inside {AOU_CC_RDATA, AOU_CC_WRESP} && deact_asked &&
                 (late_rsp || window_passed());
      last_msg = longint'(cycle);
      msg_bp = flit_backpressure();
      retire(m);
      return;
    end
    if ($cast(a, m) && a.op == AOU_DEACT_REQ) begin
      if (armed) sample_race(-1);
      armed = 1'b0;
      deact_asked = 1'b0;
    end
    if (!$cast(a, m) || a.op != AOU_DEACT_REQ || a.forced_deact_mark() || rm == null) return;
    if (last_msg >= 0) begin
      int unsigned v = int'(rm.aou_init.deactivate_time_out_value.get_mirrored_value());
      longint gap = longint'(cycle) - last_msg;
      longint win = longint'(1) << (v + 3);
      longint allow = longint'(tov_slack) + longint'(msg_bp);
      aou_rule_log::check("T1-L46", get_type_name());
      `uvm_info(get_type_name(), $sformatf(
          {"DeactivateReq %0d cycles after the DUT's last credited message ",
           "(TIME_OUT_VALUE %0d: %0d; FDI backpressure on that message %0d; ",
           "window passed before the last responses %0b)"},
          gap, v, win, msg_bp, late_rsp), UVM_MEDIUM)
      if (gap + allow >= win) begin
        cv_tov = int'(v);
        cv_quiet = (gap <= win + 64) ? 0 : (gap <= 4 * win) ? 1 : 2;
        cg_quiet.sample();
        fc_quiet.sample(cv_tov, cv_quiet);
      end
      if (gap + allow < win && !late_rsp) begin
        aou_rule_log::fire("T1-L46", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
            {"T1-L46: DeactivateReq %0d cycles after the DUT's last credited message; ",
             "DEACTIVATE_TIME_OUT_VALUE=%0d needs %0d idle cycles, less %0d for the ",
             "message's wait in its flit and %0d of FDI backpressure on it"},
            gap, v, win, tov_slack, msg_bp))
      end
    end
  endfunction
endclass
