// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Adapter side of the FDI link state (UCIe r3.0 §10.2.3-10.2.9, §10.3.3):
// drives pl_state_sts on every PHY, pl_inband_pres, pl_clk_req,
// pl_wake_ack and pl_rx_active_req, and runs Adapter-initiated events from
// ucie_lsm_item. pl_wake_ack follows lp_wake_req in the background. Before
// leaving Active it closes the mainband (L1) gates (flit boundary in both directions,
// and, except for LinkError, a stand-alone stall handshake under way
// finished: pl_trdy is high only in Active, or in LinkError to drain the
// Protocol Layer under a stall handshake carried into it, r3.0 Table 10-3)
// and lowers
// rx_active (FDI-R29); every entry to Active repeats the rx_active handshake
// (FDI-R34). Reset aborts the current event.
//
// With cfg.react_en the Adapter answers the Protocol Layer's requests as
// r3.0 Table 10-4 lists them (req_loop), alongside its own events:
//  - lp_state_req LinkReset in Active, Retrain or L1, and in Reset after a NOP
//    of at least a clock (Table 10-4 note a; §10.3.3.1 rule 2, §10.3.3.8);
//    Disabled in the same states and in LinkReset (§10.3.3.1 rule 3,
//    §10.3.3.5 rule 2). Out of Active the gates close at a flit boundary with
//    no stall (Flit mode, §10.3.2) and rx_active falls first (§10.2.7 rule 5);
//    out of Reset, LinkReset or L1 pl_clk_req comes first (§10.2.3.2 rule 7).
//    After cfg.lat() clocks, and cfg.remote_rsp_max for the remote die's
//    sideband answer when the link is up or training (§10.3.3.8
//    Implementation Note), optionally through Active (§10.3.3.4 rule 2;
//    cfg.linkdown_via_active_pct). Ignored where the table says so:
//    LinkReset in LinkReset, Disabled and LinkError, Disabled in Disabled and
//    LinkError.
//  - lp_linkerror (with cfg.react_linkerror_en) in every state but LinkError
//    (Table 10-3, Table 10-4 "LinkError (sideband wire)": Yes everywhere;
//    §10.3.3.1 rule 4, §10.3.3.5 rule 4, §10.3.3.6, §10.3.3.8), out of Reset,
//    LinkReset, Disabled and L1 with the pl_clk_req handshake first (rule 6).
//    Every LinkError, whoever entered it, is held while lp_linkerror is 1
//    (Table 10-3: "It must stay there as long as lp_linkerror=1"). With
//    cfg.le_react_max the answer to a request that finds the link Active
//    takes a drawn number of clocks, the link Active and the mainband running
//    meanwhile (le_react_wait).
//  - lp_state_req Active in LinkReset, Disabled and LinkError, with
//    cfg.down_exit_on PL or EITHER (§10.3.3.5 rule 1, §10.3.3.6, §10.3.3.7).
// The responder does not wait for pl_wake_ack (§10.2.3.1 rule 5 lets the
// request come first). A request answered while an event runs abandons the
// event (run_job), except an Adapter LinkError already on its way and the
// stall of a PM entry, which finish first. Nor does a LinkReset or Disabled
// request stop the answer to lp_linkerror, even when lp_linkerror falls
// before LinkError is reported: the Adapter has seen the assertion, which
// Table 10-3 lp_linkerror has it "propagate ... to RDI" and which the move to
// LinkError rests on ("based on observing ... lp_linkerror assertion",
// §10.3.3.8). A handshake the abandoned event
// left half done is completed by whatever moves its request next: rx_active
// (§10.2.7 rule 4) and pl_clk_req (§10.2.3.2 rule 3: it falls only once
// lp_clk_ack has answered it). A LinkError on lp_linkerror that
// abandons an event ends it, as an event that ends in LinkError does: Reset,
// and with cfg.rebringup_after_down the bringup; one between events leaves
// the link in Reset, and a later LSM_EV_LINKERROR, the test's own answer to
// the same request, then only runs the bringup. LinkReset and Disabled
// answered end as the Adapter's own LinkReset and Disabled events do.
//
// Power management follows §10.2.9 (pm_loop). An L1 or L2 request in Active
// is answered between the Adapter's events: the stall handshake, the remote
// die's answer (cfg.remote_rsp_max) while RX flits go on, then either the PM
// state asked for, a refusal (cfg.pm_refuse_pct: Active.PMNAK, a sub-state
// where every Active rule holds, left for Active on the Protocol Layer's
// Active request) or a Retrain (cfg.pm_retrain_pct), as when the link
// retrains before the remote die has answered, or the two sides asked for
// different PM states and the Adapter ends both requests that way (r4.0
// §10.2.9, Implementation Note). The Protocol Layer's Active request, or the
// remote die's (LSM_EV_L1_EXIT), ends PM: L1 through Retrain, L2 through Reset
// with pl_inband_pres low on the way (Table 10-3) and the Active entry from
// there.
// With cfg.pm_by_adapter, for a Protocol Layer that never requests PM, none of
// that runs: the Adapter enters L1 on its own event (LSM_EV_L1_ENTRY), which
// UCIe does not have, and lp_wake_req in L1 starts the exit (pm_exit_loop).
// After LinkError/LinkReset/Disabled -> Reset the training restarts on
// cfg.restart_on (UCIe r3.0 §10.3.3.8 allows either trigger): by default on
// the Adapter's own decision (software, say; cfg.sw_restart_delay cycles),
// or on the Protocol Layer's NOP->Active on lp_state_req, even before
// pl_inband_pres, or on whichever comes first.
//
// In Reset the Adapter starts the Active entry only on a request: lp_state_req
// NOP for at least one clock while pl_state_sts is Reset, then Active (r3.0
// §10.3.3.1 rule 1, Table 10-4 note a). The NOP may come at any time in that
// Reset, before pl_inband_pres too; an Active held into Reset from the state
// before (an exit request in LinkError, LinkReset or Disabled, Table 10-4) is
// not one. track_reset_req follows it, afresh on every entry to Reset. The
// Active entry starts only with pl_inband_pres 1 (§10.2.3.2, last paragraph):
// a NOP->Active given with pl_inband_pres 0 and withdrawn to NOP is a training
// trigger (§10.3.3.8), and the request is the next NOP->Active. With
// cfg.remote_active_first_pct the rx_active handshake of an Active entry from
// Reset or Retrain may come before the request (the remote die went first).
//
// The status outputs follow the state: pl_protocol_vld rises some clocks after
// pl_inband_pres (cfg.protocol_vld_lag_max) and falls on entry to LinkError or
// Reset (r3.0 Table 10-3), pl_phyinl1 is high in L1 and pl_phyinl2 in L2, some
// clocks after the entry (cfg.phyinl_lag_max; late_loop), and, with
// cfg.recenter_en, pl_phyinrecenter while the link trains. pl_protocol,
// pl_protocol_flitfmt, pl_speedmode, pl_max_speedmode and pl_lnk_cfg hold the
// cfg's values; pl_cerror, pl_nferror and pl_trainerror stay 0 (no error
// reporting).
//
// Events can also end another way (ucie_lsm_item::to): a Retrain that ends in
// LinkError, LinkReset or Disabled, a LinkReset or Disabled that goes on to
// LinkError, a LinkReset that goes on to Disabled, and LSM_EV_ABORT, a
// bringup or a PM exit from L1 that the Adapter abandons part-way (do_abort).
// LinkError may follow any state, Disabled and LinkReset any but LinkError
// (UCIe r3.0 Figure 10-19).
//
// The Protocol Layer may gate its clocks in Reset, LinkReset, Disabled, L1 and L2
// (r3.0 §10.2.3; lsm_gated). Every status change out of one of those states
// follows r3.0 §10.2.3.2: to anything but LinkError pl_clk_req is raised
// first and held until the new status is out (rule 7); to LinkError it comes
// first as well, except where an abort deliberately reports the status first,
// and then the Adapter waits for lp_clk_ack before its next transition (rule
// 6). Every move of pl_inband_pres, pl_rx_active_req, pl_phyinl1 or
// pl_phyinrecenter in one of those states is covered by a pl_clk_req handshake
// (rule 5; pl_phyinl2 too). The link-state monitor checks all three (FDI-R20, R21, R22).
// pl_clk_req is high while the running job or a pl_inband_pres drop a test
// runs beside it (do_inband_drop) asks for it (clk_drive), so a release by
// one never drops a request the other still relies on; a late pl_phyinl1 or
// pl_phyinl2 takes such a hold too. With cfg.clk_req_tied it is always high.
class ucie_lsm_driver extends uvm_driver #(ucie_lsm_item);
  `uvm_component_utils(ucie_lsm_driver)

  virtual ucie_fdi_lsm_if lsm_vif;
  virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)) mb_vif[2];
  ucie_lsm_cfg     cfg;
  ucie_fdi_agent   phy[$];       // the link's mainband agents (ucie_lsm_agent::phy)
  ucie_lsm_fcov    fcov;         // the model's own coverage; null: none
  // Each link event (ucie_lsm_item) from the sequencer, written once the
  // driver has run it, the bringup that ends a link-down included. Not an
  // answer to a Protocol Layer request: observers see those as state changes.
  uvm_analysis_port #(ucie_lsm_item) ap_event;
  ucie_lsm_state_e state = LSM_RESET;
  bit             link_active;   // Active and the gates are open
  int unsigned    n_le_react;    // LinkErrors entered on lp_linkerror (req_loop)
  int unsigned    n_le_react_late; // ... of them after clocks in Active (cfg.le_react_max)
  int unsigned    n_down_req;    // LinkReset and Disabled entered on lp_state_req
  int unsigned    n_via_active;  // ... of them through Active
  int unsigned    n_exit_req;    // LinkReset, Disabled and LinkError left on its Active request
  int unsigned    n_le;          // Adapter-initiated LinkErrors (events)
  int unsigned    n_le_mid_tx;   // ... entered inside a TX flit
  int unsigned    n_le_mid_rx;   // ... entered inside an RX flit
  int unsigned    n_le_stalls;   // LinkErrors in which the Adapter started a stall
  int unsigned    n_pm;          // L1 and L2 entered on lp_state_req
  int unsigned    n_pm_refused;  // L1 and L2 requests answered with Active.PMNAK
  int unsigned    n_pm_retrain;  // ... with a Retrain

  local bit       busy;
  local bit       ev_busy;       // an event or the reset bringup is running
  local bit       reacting;      // answering a Protocol Layer request (the loops below)
  // req_loop took a requested LinkError down to Reset between events, and the
  // link is still in that Reset.
  local bit       le_absorbed;
  // req_loop stopping the running job (run_job) to answer a request: taking
  // keeps the other loops and the next event off meanwhile, job_abort stops
  // the job, no_cut marks a part the job finishes first (a PM entry's stall).
  local bit       taking;
  local bit       job_abort;
  local bit       no_cut;
  // What run_job runs.
  typedef enum {JOB_EVENT, JOB_BRINGUP, JOB_PM_EXIT, JOB_ERROR_RETRAIN, JOB_LINKERROR,
                JOB_LINKDOWN, JOB_FINISH, JOB_PM_ENTRY, JOB_PM_ACK} job_e;
  local job_e     job;           // the job running (run_job), for the log
  local ucie_lsm_ev_e ev_kind;   // the event running (ev_busy)
  local bit       ans_le;        // req_loop's answer under way: a LinkError ...
  local ucie_lsm_req_e ans_req;  // ... or a LinkReset or Disabled (LSM_REQ_NOP: none)
  local bit       inband_q;      // pl_inband_pres
  local bit       inband_was;    // ... before its last change
  local time      inband_t;      // ... when it last changed
  local bit       le_on_way;     // an LSM_EV_LINKERROR on its way to LinkError
  local bit       le_from_active;  // LinkError was entered from Active
  local bit       down_reset;    // Reset entered from LinkError/LinkReset/Disabled
  // pl_clk_req has two owners: the running job (clk_req_q, what it asks for)
  // and pl_inband_pres drops a test runs beside the job (clk_ext, how many of
  // them hold it now; do_inband_drop). It is high while either asks for it
  // (clk_drive), so neither releases a request the other still needs
  // (§10.2.3.2 rule 7).
  local bit       clk_req_q;
  local int unsigned clk_ext;
  local bit       clk_pin;       // pl_clk_req as driven
  local time      clk_req_t;     // when pl_clk_req last rose
  // pl_protocol_vld as driven and when it rose, and the clocks until a late
  // rise is due (0: none); the same for pl_phyinl1 and pl_phyinl2 after a PM
  // entry (late_loop). pm_id counts the status changes, so that a late one
  // never reaches the next state.
  local bit       vld_q;
  local time      vld_t;
  local int unsigned vld_left;
  local int unsigned phy_left;
  local int unsigned pm_id;
  local bit       wake_ack_q;
  local bit       wake_ack_hold; // an abort keeps pl_wake_ack low (ucie_lsm_item::hold_wake_ack)
  local bit       rx_req_q;
  // lp_state_req in Reset (track_reset_req): rst_req 0 nothing yet, 1 NOP
  // seen, 2 Active after a NOP (a request; back to 1 on NOP); pl_restart the
  // Protocol Layer has given NOP->Active in this Reset (the training trigger,
  // r3.0 §10.3.3.8, kept when it returns to NOP); rst_t when the status last
  // entered Reset (the request is observed from the next clock on).
  // rst_down LinkReset or Disabled requested after a NOP in this Reset
  // (Table 10-4 note a), until answered (LSM_REQ_NOP: none).
  local int unsigned rst_req;
  local bit       pl_restart;
  local ucie_lsm_req_e rst_down;
  local time      rst_t;
  local ucie_fdi_gate         gate[$];  // of each mainband agent
  local ucie_fdi_tx_responder rsp[$];   // of each mainband agent; null when passive

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap_event = new("ap_event", this);
  endfunction

  task run_phase(uvm_phase phase);
    foreach (phy[i]) begin
      gate.push_back(phy[i].cfg.gate);
      rsp.push_back(phy[i].rsp);
    end
    drive_idle();
    fork
      wake_responder();
    join_none
    forever begin
      while (lsm_vif.drv_cb.rst_n !== 1'b1) @(lsm_vif.drv_cb);
      fork
        begin
          fork
            main_loop();
            req_loop();
            pm_loop();
            pm_exit_loop();
            error_loop();
            restart_loop();
            late_loop();
            while (lsm_vif.drv_cb.rst_n === 1'b1) @(lsm_vif.drv_cb);
          join_any
          disable fork;
        end
      join
      if (busy) begin
        busy = 1'b0;
        seq_item_port.item_done();
      end
      ev_busy = 1'b0;
      reacting = 1'b0;
      le_absorbed = 1'b0;
      taking = 1'b0;
      job_abort = 1'b0;
      no_cut = 1'b0;
      le_on_way = 1'b0;
      ans_le = 1'b0;
      ans_req = LSM_REQ_NOP;
      drive_idle();
    end
  endtask

  // Everything the Adapter drives, back to its reset value; at time 0 and on
  // every reset.
  local task drive_idle();
    lsm_vif.drv_cb.pl_protocol <= cfg.protocol;
    lsm_vif.drv_cb.pl_protocol_flitfmt <= UCIE_FLITFMT_6;
    lsm_vif.drv_cb.pl_speedmode <= cfg.speedmode;
    lsm_vif.drv_cb.pl_max_speedmode <= cfg.max_speedmode;
    lsm_vif.drv_cb.pl_lnk_cfg <= cfg.lnk_cfg;
    lsm_vif.drv_cb.pl_cerror <= 1'b0;
    lsm_vif.drv_cb.pl_nferror <= 1'b0;
    lsm_vif.drv_cb.pl_trainerror <= 1'b0;
    set_vld(1'b0);
    set_recenter(1'b0);
    set_state(LSM_RESET);
    phy_left = 0;
    set_inband(1'b0);
    // Reset ends any handshake: no wait for lp_clk_ack (clk_drive).
    clk_req_q = 1'b0;
    clk_ext = 0;
    clk_pin = cfg.clk_req_tied;
    lsm_vif.drv_cb.pl_clk_req <= clk_pin;
    set_rx_req(1'b0);
    foreach (gate[i]) gate[i].open = 1'b0;
    foreach (gate[i]) gate[i].rx_early = 1'b0;
    foreach (gate[i]) gate[i].rx_off = 1'b0;
    foreach (gate[i]) gate[i].retrain_req = 1'b0;
    link_active = 1'b0;
    down_reset = 1'b0;
    wake_ack_hold = 1'b0;
    rst_req = 0;
    pl_restart = 1'b0;
    rst_down = LSM_REQ_NOP;
    rst_t = $time;
  endtask

  local task main_loop();
    ev_busy = 1'b1;
    ev_kind = LSM_EV_BRINGUP;
    if (cfg.auto_bringup) begin
      if (fcov != null) fcov.sample_own(ucie_lsm_fcov::EV_BRINGUP);
      run_job(JOB_BRINGUP);
    end
    ev_busy = 1'b0;
    forever begin
      seq_item_port.get_next_item(req);
      busy = 1'b1;
      while (reacting || taking) @(lsm_vif.drv_cb);
      ev_busy = 1'b1;
      ev_kind = req.kind;
      `uvm_info(get_type_name(), {"event ", req.convert2string()}, UVM_MEDIUM)
      if (fcov != null) fcov.sample_event(req);
      run_job(JOB_EVENT, req);
      ev_busy = 1'b0;
      busy = 1'b0;
      ap_event.write(req);
      seq_item_port.item_done();
    end
  endtask

  // One job: an event, or the answer to a request. req_loop stops it with
  // job_abort when it answers a request meanwhile (the job is abandoned where
  // it stands, as a reset abandons it; the answer then takes the link from
  // that state). `cut` (JOB_LINKERROR): it abandoned a job.
  local task run_job(job_e j, ucie_lsm_item it = null, ucie_lsm_req_e r = LSM_REQ_NOP,
                     bit cut = 1'b0);
    job = j;
    fork
      begin
        case (j)
          JOB_EVENT:         execute(it);
          JOB_BRINGUP:       do_bringup();
          JOB_PM_EXIT:       do_pm_exit();
          JOB_ERROR_RETRAIN: do_retrain(cfg.dwell());
          JOB_LINKERROR:     answer_linkerror(cut);
          JOB_LINKDOWN:      answer_linkdown(r);
          JOB_FINISH:        finish_down();
          JOB_PM_ENTRY:      answer_pm(r);
          JOB_PM_ACK:        pmnak_ack();
          default: ;
        endcase
      end
      wait (job_abort);
    join_any
    // Never stopped inside a part the job finishes first (no_cut): req_loop
    // decides on its clock's sample, and the job may enter such a part in the
    // same time step. Checked here, with nothing in between that yields, so
    // the job cannot slip in after the check.
    while (no_cut) @(lsm_vif.drv_cb);
    disable fork;
  endtask

  // The responder (r3.0 Table 10-4; see the header). Every clock it decides
  // from this clock's sample of lp_state_req and lp_linkerror, in its own
  // process (track_reset_req for the NOP in Reset), whether the Protocol Layer
  // asks for something the Adapter must answer in the current state, and if
  // so takes over: the running job is stopped and the answer runs as a job of
  // its own, which a later request may stop in turn (lp_linkerror while a
  // LinkReset is answered). A request already being answered is not taken
  // again.
  local task req_loop();
    forever begin
      bit le;
      ucie_lsm_req_e r;
      @(lsm_vif.drv_cb);
      track_reset_req();
      if (!cfg.react_en || taking || no_cut) continue;
      // A LinkError on its way, the Adapter's own or the answer to
      // lp_linkerror (ans_le, until the status is LinkError), is not stopped
      // for a request. The Adapter "must propagate this request to RDI"
      // (r3.0 Table 10-3 lp_linkerror, which asks for "immediate action"),
      // and enters LinkError "based on observing ... lp_linkerror assertion"
      // (§10.3.3.8), not on the signal still being high: a Protocol Layer
      // that drops lp_linkerror before LinkError is reported and requests
      // LinkReset or Disabled still gets LinkError.
      if (le_on_way || ans_le) continue;
      le = cfg.react_linkerror_en && lsm_vif.drv_cb.lp_linkerror === 1'b1 &&
           state != LSM_LINKERROR;
      r = le ? LSM_REQ_NOP : down_request();
      if (!le && (r == LSM_REQ_NOP || r == ans_req)) continue;
      take(le, r);
    end
  endtask

  // LinkReset or Disabled on lp_state_req where Table 10-4 says "Yes" for the
  // state; LSM_REQ_NOP otherwise. In Reset only one that follows a NOP
  // (rst_down, note a).
  local function ucie_lsm_req_e down_request();
    logic [3:0] r = lsm_vif.drv_cb.lp_state_req;
    bit lr = r === req_code(LSM_REQ_LINKRESET);
    bit ds = r === req_code(LSM_REQ_DISABLED);
    case (state)
      LSM_RESET: return rst_down;
      LSM_ACTIVE, LSM_ACTIVE_PMNAK, LSM_RETRAIN, LSM_L1, LSM_L2:
                                       return lr ? LSM_REQ_LINKRESET : ds ? LSM_REQ_DISABLED :
                                                   LSM_REQ_NOP;
      LSM_LINKRESET: return ds ? LSM_REQ_DISABLED : LSM_REQ_NOP;
      default: return LSM_REQ_NOP;
    endcase
  endfunction

  // Stop the running job, if any, and start the answer. Zero time: the job
  // ends in this time step, so the answer starts from the clock the request
  // was seen.
  local task take(bit le, ucie_lsm_req_e r);
    bit cut;
    taking = 1'b1;
    cut = ev_busy || reacting;
    if (cut) begin
      `uvm_info(get_type_name(), $sformatf("%s in %s: the Adapter abandons its %s",
                le ? "lp_linkerror" : r.name(), state.name(),
                ev_busy ? ev_kind.name() : job_desc(job)), UVM_MEDIUM)
      job_abort = 1'b1;
      wait (!ev_busy && !reacting);
      job_abort = 1'b0;
    end
    // The job may have entered a link-down state in this time step, where
    // Table 10-4 ignores a LinkReset or Disabled request: then the answer only
    // finishes that link-down (finish_down). Likewise it may have left
    // LinkReset for Reset in this time step as the Protocol Layer requested
    // Disabled there: that request, seen in LinkReset where Table 10-4
    // answers it, is then answered from Reset with no NOP before it. It is
    // left so: Reset -> Disabled is also the Adapter's move when the remote
    // die asks over the sideband (r3.0 §10.3.3.1 rule 3), which is how this
    // request's handshake completes (§10.3.3.8 Implementation Note).
    if (!le && !(state inside {LSM_ACTIVE, LSM_ACTIVE_PMNAK, LSM_RETRAIN, LSM_L1, LSM_L2,
                               LSM_RESET} ||
                 state == LSM_LINKRESET && r == LSM_REQ_DISABLED))
      r = LSM_REQ_NOP;
    wake_ack_hold = 1'b0;
    if (state == LSM_RESET) rst_down = LSM_REQ_NOP;
    reacting = 1'b1;
    ans_le = le;
    ans_req = r;
    taking = 1'b0;
    fork
      begin
        run_job(le ? JOB_LINKERROR : r == LSM_REQ_NOP ? JOB_FINISH : JOB_LINKDOWN, null, r, cut);
        ans_le = 1'b0;
        ans_req = LSM_REQ_NOP;
        reacting = 1'b0;
      end
    join_none
  endtask

  // What a job stopped by take() was doing, for the log.
  local function string job_desc(job_e j);
    case (j)
      JOB_BRINGUP:       return "bringup";
      JOB_PM_EXIT:       return "PM exit";
      JOB_PM_ENTRY:      return "answer to an L1 or L2 request";
      JOB_PM_ACK:        return "return from Active.PMNAK";
      JOB_ERROR_RETRAIN: return "Retrain on pl_error";
      JOB_LINKERROR:     return "answer to lp_linkerror";
      JOB_LINKDOWN:      return "answer to a LinkReset or Disabled request";
      JOB_FINISH:        return "finishing of a link-down";
      default:           return "event";
    endcase
  endfunction

  // The answer to lp_linkerror: LinkError at once (r3.0 Table 10-3: "to allow
  // immediate action"), at the next flit boundary and without waiting for a
  // stall handshake under way (linkerror_down), held while lp_linkerror is 1.
  // With cfg.le_react_max a request that finds the link Active is answered
  // only after le_react_wait().
  // Having abandoned a job (`cut`) it ends as an event that ends in LinkError
  // does; otherwise the link stays in Reset (le_absorbed).
  local task answer_linkerror(bit cut);
    `uvm_info(get_type_name(), $sformatf(
              "lp_linkerror in %s: Adapter enters LinkError (r3.0 Table 10-3, Table 10-4)",
              state.name()), UVM_LOW)
    n_le_react++;
    if (fcov != null) begin
      fcov.sample_own(ucie_lsm_fcov::EV_LINKERROR_ON_REQUEST);
      case (state)
        LSM_RESET:     fcov.sample_request(ucie_lsm_fcov::RQ_LINKERROR_IN_RESET);
        LSM_ACTIVE, LSM_ACTIVE_PMNAK:
                       fcov.sample_request(ucie_lsm_fcov::RQ_LINKERROR_IN_ACTIVE);
        LSM_RETRAIN:   fcov.sample_request(ucie_lsm_fcov::RQ_LINKERROR_IN_RETRAIN);
        LSM_L1:        fcov.sample_request(ucie_lsm_fcov::RQ_LINKERROR_IN_L1);
        LSM_L2:        fcov.sample_request(ucie_lsm_fcov::RQ_LINKERROR_IN_L2);
        LSM_LINKRESET: fcov.sample_request(ucie_lsm_fcov::RQ_LINKERROR_IN_LINKRESET);
        LSM_DISABLED:  fcov.sample_request(ucie_lsm_fcov::RQ_LINKERROR_IN_DISABLED);
        default: ;
      endcase
      if (cut) fcov.sample_request(ucie_lsm_fcov::RQ_LINKERROR_CUTS_EVENT);
    end
    if (in_active() && cfg.le_react_max != 0) le_react_wait();
    linkerror_down(cfg.dwell());
    if (cut && cfg.rebringup_after_down) do_bringup();
    else le_absorbed = 1'b1;
  endtask

  // The time the layers below take to bring the link down after the Adapter
  // has passed lp_linkerror on (cfg.le_react_min, le_react_max): the Adapter
  // stays Active and changes nothing, so the mainband runs on as it was (open,
  // or closed by the event the request abandoned). The request is not looked
  // at again: the Adapter has seen it (req_loop). No event starts meanwhile,
  // and a reset ends the wait with the job.
  local task le_react_wait();
    int unsigned lo = cfg.le_react_min < cfg.le_react_max ? cfg.le_react_min : cfg.le_react_max;
    int unsigned n = $urandom_range(cfg.le_react_max, lo);
    if (n == 0) return;
    `uvm_info(get_type_name(), $sformatf(
              "lp_linkerror: the Adapter stays Active for %0d more clocks (r3.0 Table 10-3)", n),
              UVM_LOW)
    n_le_react_late++;
    if (fcov != null) fcov.sample_own(ucie_lsm_fcov::EV_LINKERROR_ON_REQUEST_LATE);
    wait_cycles(n);
  endtask

  // The answer to lp_state_req LinkReset or Disabled (see the header).
  local task answer_linkdown(ucie_lsm_req_e r);
    ucie_lsm_state_e to = r == LSM_REQ_LINKRESET ? LSM_LINKRESET : LSM_DISABLED;
    bit up = state == LSM_RETRAIN || state == LSM_RESET && inband_q;
    `uvm_info(get_type_name(), $sformatf(
              "lp_state_req %s in %s: Adapter enters %s (r3.0 Table 10-4)", r.name(),
              state.name(), to.name()), UVM_LOW)
    n_down_req++;
    if (fcov != null) fcov.sample_request(down_bin(to, state));
    wait_cycles(cfg.lat());
    // The remote die answers over the sideband, unless the link is down and
    // not training (r3.0 §10.3.3.8 Implementation Note).
    if (cfg.remote_rsp_max != 0 && !(state == LSM_LINKRESET || state == LSM_RESET && !inband_q))
      wait_cycles($urandom_range(cfg.remote_rsp_max));
    if (up && cfg.linkdown_via_active_pct != 0 &&
        $urandom_range(99) < cfg.linkdown_via_active_pct) begin
      `uvm_info(get_type_name(), {"... through Active (r3.0 §10.3.3.4 rule 2, §10.3.3.1 rules 2 ",
                "and 3)"}, UVM_MEDIUM)
      n_via_active++;
      if (fcov != null) fcov.sample_request(ucie_lsm_fcov::RQ_VIA_ACTIVE);
      if (state == LSM_RESET && !clk_req_q) clk_handshake(1'b1);
      active_entry();
      clk_release();
    end
    link_down(to, cfg.dwell());
    if (cfg.rebringup_after_down) do_bringup();
  endtask

  // A stopped job left the link in LinkError, LinkReset or Disabled: leave
  // it as that job would have (take).
  local task finish_down();
    case (state)
      LSM_LINKERROR: linkerror_stay(cfg.dwell());
      LSM_LINKRESET, LSM_DISABLED: begin
        down_stay(state, cfg.dwell());
        move_to(LSM_RESET);
        clk_release();
      end
      default: return;
    endcase
    if (cfg.rebringup_after_down) do_bringup();
  endtask

  local function ucie_lsm_fcov::rq_ans_e down_bin(ucie_lsm_state_e to, ucie_lsm_state_e from);
    if (to == LSM_LINKRESET)
      case (from)
        LSM_ACTIVE, LSM_ACTIVE_PMNAK: return ucie_lsm_fcov::RQ_LINKRESET_IN_ACTIVE;
        LSM_RETRAIN: return ucie_lsm_fcov::RQ_LINKRESET_IN_RETRAIN;
        LSM_L1:      return ucie_lsm_fcov::RQ_LINKRESET_IN_L1;
        LSM_L2:      return ucie_lsm_fcov::RQ_LINKRESET_IN_L2;
        default:     return ucie_lsm_fcov::RQ_LINKRESET_IN_RESET;
      endcase
    case (from)
      LSM_ACTIVE, LSM_ACTIVE_PMNAK: return ucie_lsm_fcov::RQ_DISABLED_IN_ACTIVE;
      LSM_RETRAIN:   return ucie_lsm_fcov::RQ_DISABLED_IN_RETRAIN;
      LSM_L1:        return ucie_lsm_fcov::RQ_DISABLED_IN_L1;
      LSM_L2:        return ucie_lsm_fcov::RQ_DISABLED_IN_L2;
      LSM_LINKRESET: return ucie_lsm_fcov::RQ_DISABLED_IN_LINKRESET;
      default:       return ucie_lsm_fcov::RQ_DISABLED_IN_RESET;
    endcase
  endfunction

  // Active or its sub-state Active.PMNAK, where every Active rule holds
  // (UCIe r3.0 §10.3).
  function bit in_active();
    return state inside {LSM_ACTIVE, LSM_ACTIVE_PMNAK};
  endfunction

  // The Protocol Layer's PM requests (UCIe r3.0 §10.2.9; see the header): L1
  // or L2 in Active, Active in Active.PMNAK, L1 and L2. Each waits for an event in
  // progress, a plain wait (LSM_EV_IDLE) excepted; nothing in UCIe bounds the
  // answer.
  local task pm_loop();
    forever begin
      ucie_lsm_req_e r;
      job_e j;
      @(lsm_vif.drv_cb);
      if (!cfg.react_en || cfg.pm_by_adapter || reacting || taking ||
          ev_busy && ev_kind != LSM_EV_IDLE || lsm_vif.drv_cb.lp_linkerror === 1'b1)
        continue;
      r = req_decode(lsm_vif.drv_cb.lp_state_req);
      case (state)
        LSM_ACTIVE: begin
          if (!link_active || !(r inside {LSM_REQ_L1, LSM_REQ_L2})) continue;
          j = JOB_PM_ENTRY;
        end
        LSM_ACTIVE_PMNAK: begin
          if (r != LSM_REQ_ACTIVE) continue;
          j = JOB_PM_ACK;
        end
        LSM_L1, LSM_L2: begin
          if (r != LSM_REQ_ACTIVE) continue;
          j = JOB_PM_EXIT;
          if (fcov != null)
            fcov.sample_request(state == LSM_L1 ? ucie_lsm_fcov::RQ_ACTIVE_IN_L1 :
                                                  ucie_lsm_fcov::RQ_ACTIVE_IN_L2);
        end
        default: continue;
      endcase
      reacting = 1'b1;
      `uvm_info(get_type_name(), $sformatf("lp_state_req %s in %s (r3.0 §10.2.9)", r.name(),
                state.name()), UVM_MEDIUM)
      run_job(j, null, r);
      reacting = 1'b0;
    end
  endtask

  // The answer to an L1 or L2 request in Active. The Protocol Layer has blocked
  // new flits; its Receiver goes on taking them until PM is certain ("must
  // continue receiving protocol data or Flits while the status is Active or
  // Active.PMNAK"). The Adapter asks the remote die only after the stall
  // handshake, and from then on the request is answered before anything else
  // (no_cut), as for the Adapter's own PM entry (do_l1_entry). A framing error
  // outstanding by then (replay_due) ends the request in a Retrain.
  local task answer_pm(ucie_lsm_req_e r);
    int unsigned pct = $urandom_range(99);
    bit retrain;
    wait_cycles(cfg.lat());
    link_active = 1'b0;
    foreach (gate[i]) begin
      gate[i].rx_early = !parked(i);
      gate[i].open = 1'b0;
    end
    wait_cycles(2);
    foreach (gate[i]) while (gate[i].tx_busy || gate[i].stall_busy) @(lsm_vif.drv_cb);
    no_cut = 1'b1;
    stall_all(1'b1);
    if (cfg.remote_rsp_max != 0) wait_cycles($urandom_range(cfg.remote_rsp_max));
    if (pct < cfg.pm_refuse_pct) begin
      stall_all(1'b0);
      n_pm_refused++;
      if (fcov != null) fcov.sample_request(ucie_lsm_fcov::RQ_PM_REFUSED);
      set_state(LSM_ACTIVE_PMNAK);
      open_gates();
      no_cut = 1'b0;
      return;
    end
    retrain = pct < cfg.pm_refuse_pct + cfg.pm_retrain_pct || replay_due();
    if (!retrain) begin
      // PM is certain unless a flit still on its way ends in an error.
      foreach (gate[i]) gate[i].rx_early = 1'b0;
      wait_cycles(2);
      foreach (gate[i]) while (!gate[i].at_boundary()) @(lsm_vif.drv_cb);
      retrain = replay_due();
    end
    if (retrain) begin
      stall_all(1'b0);
      no_cut = 1'b0;
      n_pm_retrain++;
      if (fcov != null) fcov.sample_request(ucie_lsm_fcov::RQ_PM_RETRAIN);
      do_retrain(cfg.dwell());
      return;
    end
    n_pm++;
    if (fcov != null)
      fcov.sample_request(r == LSM_REQ_L1 ? ucie_lsm_fcov::RQ_L1_IN_ACTIVE :
                                            ucie_lsm_fcov::RQ_L2_IN_ACTIVE);
    rx_active(1'b0);
    set_state(r == LSM_REQ_L1 ? LSM_L1 : LSM_L2);
    wait_cycles(cfg.lat());
    stall_all(1'b0);
    no_cut = 1'b0;
  endtask

  // A framing error is outstanding: a cancelled unit waits for the Retrain that
  // comes before its replay (UCIe r3.0 Table 10-3 pl_error). PM needs every
  // flit delivered (§10.2.9), so the link enters no L1 or L2 before that.
  local function bit replay_due();
    bit due;
    foreach (gate[i]) due |= gate[i].replay_wait;
    return due;
  endfunction

  // Active.PMNAK -> Active on the Protocol Layer's Active request (r3.0 Table
  // 10-4 note b). The mainband runs on.
  local task pmnak_ack();
    wait_cycles(cfg.lat());
    set_state(LSM_ACTIVE);
  endtask

  // A stall handshake of the Adapter's on every FDI (a PM entry's, or one in
  // LinkError): raised and acknowledged, or ended.
  local task stall_all(bit on);
    foreach (rsp[i])
      if (rsp[i] != null && !parked(i)) begin
        if (on) rsp[i].stall_begin();
        else rsp[i].stall_end();
      end
  endtask

  // With cfg.pm_by_adapter: the exit from an L1 the Adapter entered on its own,
  // when the Protocol Layer raises lp_wake_req there (it has traffic to send):
  // pl_wake_ack (wake_responder), the pl_clk_req handshake before the status
  // leaves L1 (UCIe r3.0 §10.2.3.2 rule 7), Retrain, and Active once the
  // Protocol Layer requests it.
  local task pm_exit_loop();
    forever begin
      @(lsm_vif.drv_cb);
      // A wake that comes with lp_linkerror or a LinkReset or Disabled request
      // is the wake handshake of that request (r3.0 §10.2.3.1), which
      // req_loop answers.
      if (!cfg.react_en || !cfg.pm_by_adapter || busy || ev_busy || reacting || taking ||
          state != LSM_L1 ||
          lsm_vif.drv_cb.lp_wake_req !== 1'b1 || lsm_vif.drv_cb.lp_linkerror === 1'b1 ||
          down_request() != LSM_REQ_NOP)
        continue;
      reacting = 1'b1;
      `uvm_info(get_type_name(), "lp_wake_req in L1: Adapter exits L1 (r3.0 §10.2.9)", UVM_LOW)
      if (fcov != null) fcov.sample_own(ucie_lsm_fcov::EV_L1_EXIT_ON_WAKE);
      run_job(JOB_PM_EXIT);
      reacting = 1'b0;
    end
  endtask

  local task do_pm_exit();
    wait_cycles(cfg.lat());
    pm_leave();
  endtask

  // PM -> Active (UCIe r3.0 §10.2.9), pl_clk_req first (§10.2.3.2 rule 7). L1:
  // through Retrain, where Active is a level (§10.3.3.4 rule 1). L2: through
  // Reset, where pl_inband_pres falls and, the link still trained, rises again
  // (Table 10-3; r4.0 spells the order out), and from there as any Active
  // entry from Reset: the request is a new NOP->Active (§10.3.3.1 rule 1).
  local task pm_leave();
    if (state == LSM_L2) begin
      move_to(LSM_RESET);
      set_inband(1'b0);
      do_bringup();
      return;
    end
    move_to(LSM_RETRAIN);
    wait_req(LSM_REQ_ACTIVE, "FDI-R41");
    clk_handshake(1'b0);
    active_entry();
  endtask

  // lp_state_req while pl_state_sts is Reset (UCIe r3.0 §10.3.3.1 rules 1 to
  // 3, Table 10-4 note a): NOP seen for a clock, then Active, LinkReset or
  // Disabled, is a request (LinkReset and Disabled are latched in rst_down
  // for req_loop); a held request, or one that follows any other request, is
  // not. Samples from the clock after the
  // status entered Reset (set_state restarts it). req_loop calls it on every
  // clock, so a NOP given while no event waits for the request (before
  // pl_inband_pres, say) still counts. Every other process that decides on
  // rst_req or pl_restart calls it too, first, on a clock edge, so it decides
  // on that clock's sample whichever process the simulator runs first; a
  // second call on the same sample changes nothing.
  local function void track_reset_req();
    logic [3:0] r;
    if (state != LSM_RESET || $time == rst_t) return;
    r = lsm_vif.drv_cb.lp_state_req;
    if (r === req_code(LSM_REQ_NOP)) begin
      rst_req = 1;
    end else if (r === req_code(LSM_REQ_ACTIVE)) begin
      if (rst_req != 0) begin
        rst_req = 2;
        pl_restart = 1'b1;
      end
    end else begin
      if (rst_req == 1 && r === req_code(LSM_REQ_LINKRESET)) rst_down = LSM_REQ_LINKRESET;
      if (rst_req == 1 && r === req_code(LSM_REQ_DISABLED)) rst_down = LSM_REQ_DISABLED;
      rst_req = 0;
    end
  endfunction

  // cfg.restart_on PL or EITHER: a link left in Reset after a link-down, with
  // no event running, trains again on the Protocol Layer's NOP->Active (UCIe
  // r3.0 §10.3.3.8: "The Adapter must trigger this on RDI if the Protocol
  // Layer has triggered this even if pl_inband_pres = 0").
  local task restart_loop();
    forever begin
      @(lsm_vif.drv_cb);
      track_reset_req();
      if (cfg.restart_on == LSM_RESTART_SW || !cfg.react_en || busy || ev_busy || reacting ||
          taking || state != LSM_RESET || !down_reset || !pl_restart)
        continue;
      reacting = 1'b1;
      `uvm_info(get_type_name(), "NOP->Active in Reset: the Adapter trains the link again",
                UVM_MEDIUM)
      run_job(JOB_BRINGUP);
      reacting = 1'b0;
    end
  endtask

  // A framing error the Adapter flagged on pl_error (an L1 gate's
  // retrain_req): the Adapter retrains the link (UCIe r3.0 Table 10-3
  // pl_error), and the PL driver replays the cancelled half once the link is
  // Active again. Waits for any event in progress; one Retrain serves every
  // request made before it.
  local task error_loop();
    forever begin
      bit req;
      @(lsm_vif.drv_cb);
      if (busy || ev_busy || reacting || taking || !in_active() || !link_active) continue;
      foreach (gate[i]) req |= gate[i].retrain_req;
      if (!req) continue;
      reacting = 1'b1;
      foreach (gate[i]) gate[i].retrain_req = 1'b0;
      `uvm_info(get_type_name(), "pl_error: the Adapter retrains the link", UVM_MEDIUM)
      if (fcov != null) fcov.sample_own(ucie_lsm_fcov::EV_RETRAIN_ON_ERROR);
      run_job(JOB_ERROR_RETRAIN);
      reacting = 1'b0;
    end
  endtask

  task execute(ucie_lsm_item it);
    int unsigned dwell = it.cycles != 0 ? it.cycles : cfg.dwell();
    if (it.kind != LSM_EV_LINKERROR) le_absorbed = 1'b0;
    case (it.kind)
      LSM_EV_BRINGUP:     do_bringup();
      LSM_EV_RETRAIN:     do_retrain(dwell, it.to);
      LSM_EV_LINKERROR:   do_linkerror(dwell);
      LSM_EV_L1_ENTRY: begin
        do_l1_entry();
        if (it.then_exit && state == LSM_L1) begin
          wait_cycles(dwell);
          if (fcov != null) fcov.sample_own(ucie_lsm_fcov::EV_L1_EXIT);
          do_l1_exit();
        end
      end
      LSM_EV_L1_EXIT:     do_l1_exit();
      LSM_EV_LINK_RESET:  do_link_reset(dwell, it.to);
      LSM_EV_INBAND_DROP: inband_drop(dwell, 1'b0);
      LSM_EV_CLK_WAKE:    do_clk_wake();
      LSM_EV_DISABLED:    do_disabled(dwell, it.to);
      LSM_EV_ABORT:       do_abort(it, dwell);
      LSM_EV_RX_PAUSE:    do_rx_pause(dwell);
      default:            wait_cycles(dwell);
    endcase
  endtask

  // -------------------------------------------------------------------------
  // Signal helpers
  // -------------------------------------------------------------------------
  task set_state(ucie_lsm_state_e s);
    bit ok;
    logic [3:0] code = sts_code(s, ok);
    bit ok_r;
    logic [3:0] rst_code = sts_code(LSM_RESET, ok_r);
    if (!ok) `uvm_fatal(get_type_name(), {s.name(), " has no pl_state_sts encoding"})
    if (s != state) `uvm_info(get_type_name(), $sformatf("pl_state_sts %s -> %s (0x%0h)",
                                                         state.name(), s.name(), code), UVM_MEDIUM)
    if (s != state && s inside {LSM_LINKERROR, LSM_RESET}) set_vld(1'b0);
    if (s != state) begin
      pm_id++;
      phy_left = s inside {LSM_L1, LSM_L2} ?
                 $urandom_range(cfg.phyinl_lag_max, cfg.phyinl_lag_min) : 0;
    end
    if (phy_left == 0) set_phyinl(s);
    // Retrain is training; Active and the link-down states are not. Reset
    // keeps the value: a bringup raises it when training starts.
    if (s == LSM_RETRAIN) set_recenter(1'b1);
    else if (s != LSM_RESET) set_recenter(1'b0);
    if (s == LSM_RESET && state != LSM_RESET) begin
      rst_t = $time;
      rst_req = 0;
      pl_restart = 1'b0;
      rst_down = LSM_REQ_NOP;
    end
    if (s != state) le_from_active = s == LSM_LINKERROR && in_active();
    state = s;
    if (s != LSM_RESET) le_absorbed = 1'b0;  // the link has left that Reset
    if (s inside {LSM_LINKERROR, LSM_LINKRESET, LSM_DISABLED}) down_reset = 1'b1;
    // A request answered is new again once its state is reached (req_loop).
    if (s == LSM_LINKERROR) begin
      ans_le = 1'b0;
      le_on_way = 1'b0;
    end
    if (s == LSM_LINKRESET && ans_req == LSM_REQ_LINKRESET ||
        s == LSM_DISABLED && ans_req == LSM_REQ_DISABLED)
      ans_req = LSM_REQ_NOP;
    for (int p = 0; p < cfg.n_phy && p < 2; p++) begin
      if (p == 0) mb_vif[0].lsm_cb.pl_state_sts <= parked(p) ? rst_code : code;
      else mb_vif[1].lsm_cb.pl_state_sts <= parked(p) ? rst_code : code;
    end
  endtask

  // Nothing under way: no event, and no answer to a Protocol Layer request.
  function bit idle();
    return !busy && !ev_busy && !reacting && !taking;
  endfunction

  // The FDI the Protocol Layer does not follow, kept in Reset (cfg.park_idle_phy).
  function bit parked(int unsigned p);
    return cfg.park_idle_phy && cfg.n_phy > 1 && p != cfg.active_phy;
  endfunction

  // pl_protocol_vld follows pl_inband_pres up, at once or some clocks later
  // (cfg.protocol_vld_lag_max, late_loop).
  local task set_inband(bit v);
    if (v != inband_q) begin
      inband_was = inband_q;
      inband_t = $time;
    end
    inband_q = v;
    lsm_vif.drv_cb.pl_inband_pres <= v;
    if (v && !vld_q && vld_left == 0) begin
      vld_left = $urandom_range(cfg.protocol_vld_lag_max);
      if (vld_left == 0) set_vld(1'b1);
    end else if (!v) begin
      vld_left = 0;
    end
  endtask

  local task set_vld(bit v);
    if (v && !vld_q) vld_t = $time;
    vld_q = v;
    vld_left = 0;
    lsm_vif.drv_cb.pl_protocol_vld <= v;
  endtask

  local task set_phyinl(ucie_lsm_state_e s);
    lsm_vif.drv_cb.pl_phyinl1 <= s == LSM_L1;
    lsm_vif.drv_cb.pl_phyinl2 <= s == LSM_L2;
  endtask

  // The late rises of pl_protocol_vld, and of pl_phyinl1 and pl_phyinl2. The
  // latter move in a state where the Protocol Layer may be clock gated, so
  // they take a pl_clk_req handshake of their own (UCIe r3.0 §10.2.3.2 rule
  // 5), beside whatever the running job does. Asleep while none is due.
  local task late_loop();
    fork
      forever begin
        wait (vld_left != 0);
        @(lsm_vif.drv_cb);
        if (vld_left != 0 && --vld_left == 0) set_vld(1'b1);
      end
      forever begin
        int unsigned id;
        wait (phy_left != 0);
        @(lsm_vif.drv_cb);
        if (phy_left == 0 || --phy_left != 0) continue;
        id = pm_id;
        clk_ext_hold(1'b1);
        if (id == pm_id) set_phyinl(state);
        wait_pl_out("lp_clk_ack", 4'h1, "FDI-R18");
        clk_ext_hold(1'b0);
      end
    join
  endtask

  local task set_recenter(bit v);
    lsm_vif.drv_cb.pl_phyinrecenter <= v && cfg.recenter_en;
  endtask

  // pl_inband_pres as driven before this clock edge, whichever process moves
  // it at this edge: what the Protocol Layer's request seen at this edge was
  // made against.
  local function bit inband_before();
    return inband_t == $time ? inband_was : inband_q;
  endfunction

  // The job's pl_clk_req request (see clk_req_q).
  local task set_clk_req(bit v);
    clk_req_q = v;
    clk_drive();
  endtask

  // A hold on pl_clk_req by a task run beside the job (see clk_ext).
  local task clk_ext_hold(bit v);
    if (v) clk_ext++;
    else if (clk_ext != 0) clk_ext--;
    clk_drive();
  endtask

  // pl_clk_req follows its owners' requests. pl_clk_req/lp_clk_ack is a full
  // handshake (UCIe r3.0 §10.2.3.2 rules 2 and 3): pl_clk_req falls only once
  // lp_clk_ack has answered it, so the level moves it covers are seen (rule
  // 5), and rises again only once lp_clk_ack has fallen, so the next
  // lp_clk_ack answers the new request. A job stopped part-way (take) can
  // leave either half open; whatever moves pl_clk_req next completes it
  // first, as rx_active does for its handshake. The requests are read again
  // after that wait, in the time step the pin moves, so a hold taken
  // meanwhile by the other owner is never dropped, in whatever order the
  // simulator runs the two processes.
  local task clk_drive();
    forever begin
      bit want = clk_req_q || clk_ext != 0 || cfg.clk_req_tied;
      if (want == clk_pin) return;
      if (lsm_vif.drv_cb.lp_clk_ack !== clk_pin) begin
        wait_pl_out("lp_clk_ack", {3'b0, clk_pin}, want ? "FDI-R19" : "FDI-R18");
        continue;
      end
      if (want) clk_req_t = $time;
      clk_pin = want;
      lsm_vif.drv_cb.pl_clk_req <= want;
      return;
    end
  endtask

  local task set_rx_req(bit v);
    rx_req_q = v;
    lsm_vif.drv_cb.pl_rx_active_req <= v;
  endtask

  task wait_cycles(int unsigned n);
    repeat (n) @(lsm_vif.drv_cb);
  endtask

  // A status change. Out of a state where the Protocol Layer may be clock
  // gated (lsm_gated) pl_clk_req goes first, acknowledged or at least one clock
  // before the change (UCIe r3.0 §10.2.3.2 rule 7; for LinkError, rule 6's
  // first option). It stays high past the change; the caller releases it
  // (clk_release) when its sequence allows.
  local task move_to(ucie_lsm_state_e s);
    if (s != state && lsm_gated(state)) begin
      if (!clk_req_q) clk_handshake(1'b1);
      // Should lp_clk_ack answer in the clock of the request (rule 2 forbids
      // it, FDI-R18), the request is still seen a clock before the change.
      if (clk_req_t == $time) @(lsm_vif.drv_cb);
    end
    set_state(s);
  endtask

  // Release pl_clk_req a clock after a status change at the earliest, so it is
  // still high when the new status is seen (rule 7: "it must stay asserted
  // until the state status transitions").
  local task clk_release();
    if (!clk_req_q) return;
    @(lsm_vif.drv_cb);
    clk_handshake(1'b0);
  endtask

  // Wait until a Protocol Layer output reaches `v`; an error after req_timeout cycles.
  local task wait_pl_out(string sig, logic [3:0] v, string rule);
    int unsigned n;
    ucie_rule_log::check(rule, this);
    forever begin
      logic [3:0] cur;
      case (sig)
        "lp_clk_ack":       cur = {3'b0, lsm_vif.drv_cb.lp_clk_ack};
        "lp_rx_active_sts": cur = {3'b0, lsm_vif.drv_cb.lp_rx_active_sts};
        default:            cur = lsm_vif.drv_cb.lp_state_req;
      endcase
      if (cur === v) return;
      @(lsm_vif.drv_cb);
      n++;
      if (cfg.req_timeout != 0 && n == cfg.req_timeout) begin
        ucie_rule_log::fire(rule, this);
        `uvm_error(get_type_name(), $sformatf("%s: %s stayed 0x%0h, waited %0d cycles for 0x%0h",
                                              rule, sig, cur, n, v))
        return;
      end
    end
  endtask

  local task wait_req(ucie_lsm_req_e r, string rule);
    wait_pl_out("lp_state_req", req_code(r), rule);
  endtask

  // In Reset: wait for the Protocol Layer's request to leave it, NOP for a
  // clock and then Active (track_reset_req; UCIe r3.0 §10.3.3.1 rule 1); an
  // error after req_timeout cycles (FDI-R33, a liveness bound). Called on a
  // clock edge; a trigger withdrawn to NOP by this clock is no request.
  // Taken only with pl_inband_pres 1 (as driven before this edge): the
  // Protocol Layer waits for it before it requests Active (§10.2.3.2, last
  // paragraph), and a NOP->Active it gives with pl_inband_pres 0 and returns
  // to NOP is a training trigger it may withdraw to gate its clocks while it
  // waits for pl_inband_pres (§10.3.3.8), not a request; the request is the
  // next NOP->Active. One it holds becomes the request once pl_inband_pres is
  // 1. This matters when a test drops pl_inband_pres while the bringup waits
  // here (do_inband_drop).
  local task wait_reset_active();
    int unsigned n;
    ucie_rule_log::check("FDI-R33", this);
    track_reset_req();
    while (!(rst_req == 2 && inband_before())) begin
      @(lsm_vif.drv_cb);
      track_reset_req();
      n++;
      if (cfg.req_timeout != 0 && n == cfg.req_timeout) begin
        ucie_rule_log::fire("FDI-R33", this);
        `uvm_error(get_type_name(), $sformatf({"FDI-R33: no request to leave Reset (lp_state_req ",
                   "NOP for a clock, then Active) in %0d cycles; lp_state_req is 0x%0h"}, n,
                   lsm_vif.drv_cb.lp_state_req))
        return;
      end
    end
  endtask

  // After a link-down, in Reset: wait for what restarts the training
  // (cfg.restart_on; UCIe r3.0 §10.3.3.8).
  local task restart_wait();
    int unsigned n;
    if (!down_reset) return;
    case (cfg.restart_on)
      LSM_RESTART_SW: begin
        if (cfg.sw_restart_delay != 0)
          `uvm_info(get_type_name(), $sformatf(
                    "link-down: the Adapter restarts the training in %0d cycles",
                    cfg.sw_restart_delay),
                    UVM_MEDIUM)
        wait_cycles(cfg.sw_restart_delay);
      end
      LSM_RESTART_PL: begin
        ucie_rule_log::check("FDI-R33", this);
        track_reset_req();
        while (!pl_restart) begin
          @(lsm_vif.drv_cb);
          track_reset_req();
          if (cfg.req_timeout != 0 && ++n == cfg.req_timeout) begin
            ucie_rule_log::fire("FDI-R33", this);
            `uvm_error(get_type_name(), $sformatf({"FDI-R33: link-down, and no NOP->Active on ",
                       "lp_state_req to restart the training in %0d cycles"}, n))
            break;
          end
        end
      end
      default: begin
        track_reset_req();
        while (!pl_restart && n < cfg.sw_restart_delay) begin
          @(lsm_vif.drv_cb);
          track_reset_req();
          n++;
        end
      end
    endcase
    if (pl_restart)
      `uvm_info(get_type_name(), "link-down: the Protocol Layer's NOP->Active restarts the link",
                UVM_MEDIUM)
    down_reset = 1'b0;
  endtask

  // Whether this Active entry starts with the rx_active handshake, before the
  // Protocol Layer's request (cfg.remote_active_first_pct).
  local function bit remote_first();
    return cfg.remote_active_first_pct != 0 && $urandom_range(99) < cfg.remote_active_first_pct;
  endfunction

  // It runs outside the processes a reset stops, so it ends its wait itself, and
  // looks at the reset last, in the very clock that ended it.
  local task wake_responder();
    forever begin
      @(lsm_vif.drv_cb);
      if ((lsm_vif.drv_cb.lp_wake_req === 1'b1) != wake_ack_q && !(wake_ack_hold && !wake_ack_q))
      begin
        bit want = !wake_ack_q;
        for (int unsigned n = cfg.lat(); n > 1 && lsm_vif.drv_cb.rst_n === 1'b1; n--)
          @(lsm_vif.drv_cb);
        if (lsm_vif.drv_cb.rst_n === 1'b1 && (lsm_vif.drv_cb.lp_wake_req === 1'b1) == want &&
            !(want && wake_ack_hold)) begin
          wake_ack_q = want;
          lsm_vif.drv_cb.pl_wake_ack <= want;
        end
      end
      if (lsm_vif.drv_cb.rst_n !== 1'b1) begin
        wake_ack_q = 1'b0;
        lsm_vif.drv_cb.pl_wake_ack <= 1'b0;
      end
    end
  endtask

  // The job's request, and lp_clk_ack answering pl_clk_req as it now is (high
  // still, after a release, while a drop beside the job holds it).
  local task clk_handshake(bit v);
    set_clk_req(v);
    wait_pl_out("lp_clk_ack", {3'b0, clk_pin}, clk_pin ? "FDI-R18" : "FDI-R19");
  endtask

  // A request still waiting for lp_rx_active_sts (an Active entry abandoned
  // part-way) is completed before it falls (r3.0 §10.2.7 rule 4).
  local task rx_active(bit v);
    if (v) wait_pl_out("lp_rx_active_sts", 4'h0, "FDI-R28");
    else if (rx_req_q) wait_pl_out("lp_rx_active_sts", 4'h1, "FDI-R26");
    set_rx_req(v);
    wait_pl_out("lp_rx_active_sts", {3'b0, v}, v ? "FDI-R26" : "FDI-R28");
  endtask

  // Stop the mainband at a flit boundary in both directions. With
  // stall_wait, a stand-alone stall handshake under way is let finish, all
  // four phases (gate.quiet()): it raises pl_trdy, which r3.0 Table 10-3
  // allows only in Active, and pl_stallreq may not fall before lp_stallack
  // (§10.3.2 rule 3). Flit mode itself uses no stall here (§10.3.2: only PM
  // entry does), and none starts once the gate is closed. The wait is bounded
  // by the Protocol Layer's acknowledge (FDI-R57). A job stopped meanwhile
  // (run_job) leaves the handshake to the TX responder, and the answer's own
  // close_gates waits for it again. Without stall_wait (LinkError, which
  // §10.3.3.7 lets enter with the handshake incomplete) pl_trdy only
  // finishes a started flit from now on (gate.stall_cut), and the handshake
  // goes on in LinkError: the TX responder drains the Protocol Layer until
  // lp_stallack, and the exit to Reset waits for the handshake's end
  // (stalls_done). On the way to an Adapter LinkError, or to the answer to
  // lp_linkerror, no request stops the job once this has run (req_loop), so
  // stall_cut then holds only on that way and in LinkError. A Retrain that
  // ends in LinkError may still be stopped, but its gates closed with
  // stall_wait on entry to Retrain, so no stall handshake is left for
  // stall_cut to cut. active_entry clears it.
  local task close_gates(bit stall_wait = 1'b1);
    int unsigned n;
    link_active = 1'b0;
    foreach (gate[i]) begin
      gate[i].open = 1'b0;
      gate[i].rx_early = 1'b0;
      if (!stall_wait) gate[i].stall_cut = 1'b1;
    end
    wait_cycles(2);
    foreach (gate[i]) begin
      while (!(stall_wait ? gate[i].quiet() : gate[i].at_boundary())) begin
        @(lsm_vif.drv_cb);
        if (++n == cfg.flit_end_timeout) begin
          `uvm_error(get_type_name(), $sformatf("phy%0d mainband never reached a flit boundary%s",
                     i, stall_wait ? " with no stall handshake under way" : ""))
          return;
        end
      end
    end
    // What the caller does next answers any framing error: a Retrain, or a
    // link-down that drops the flit. A PM entry looks at replay_due() first.
    foreach (gate[i]) gate[i].retrain_req = 1'b0;
  endtask

  // A stall handshake carried into LinkError (close_gates without stall_wait)
  // is finished before the Adapter leaves LinkError for Reset: pl_stallreq may
  // fall only once lp_stallack is high, or in a reset of the interface (r3.0
  // §10.3.2 rule 3), and the move to Reset is no such reset. The Adapter may
  // stay in LinkError for it (§10.3.3.7: it leaves when "no internal
  // condition ... requires the lower layer to remain in LinkError"). The wait
  // has no bound of its own: a Protocol Layer that never acknowledges keeps
  // the link there, which the monitor reports (FDI-R57).
  local task stalls_done();
    bit open;
    foreach (gate[i]) open |= gate[i].stall_busy;
    if (!open) return;
    `uvm_info(get_type_name(), "LinkError: waiting for the stall handshake to finish", UVM_MEDIUM)
    foreach (gate[i]) while (gate[i].stall_busy) @(lsm_vif.drv_cb);
  endtask

  // With cfg.rx_early_pct the RX mainband may open once rx_active req and sts
  // are both 1, while pl_state_sts is still Reset or Retrain (UCIe r3.0
  // §10.2.7 rules 3 and 5, §10.2.8 steps 4 and 5): on that share of the
  // entries it opens 0 to rx_early cycles, plus lat(), before Active. An
  // rx_active handshake already started (remote_first) is only completed.
  local task active_entry();
    wait_cycles(cfg.lat());
    foreach (gate[i]) gate[i].rx_off = 1'b0;  // an RX pause a request cut short
    if (rx_req_q) wait_pl_out("lp_rx_active_sts", 4'h1, "FDI-R26");
    else rx_active(1'b1);
    if (cfg.rx_early > 0 && state inside {LSM_RESET, LSM_RETRAIN} &&
        $urandom_range(99) < cfg.rx_early_pct) begin
      foreach (gate[i]) gate[i].abort = 1'b0;
      foreach (gate[i]) gate[i].rx_early = !parked(i);
      wait_cycles($urandom_range(cfg.rx_early));
    end
    wait_cycles(cfg.lat());
    // The Protocol Layer samples the negotiated protocol in Reset (r3.0 Table
    // 10-3 pl_protocol_vld): at least one clock with it valid.
    while (state == LSM_RESET && (!vld_q || vld_t == $time)) @(lsm_vif.drv_cb);
    set_state(LSM_ACTIVE);
    foreach (gate[i]) gate[i].abort = 1'b0;
    foreach (gate[i]) gate[i].stall_cut = 1'b0;
    open_gates();
  endtask

  local function void open_gates();
    foreach (gate[i]) begin
      gate[i].open = !parked(i);
      gate[i].rx_early = 1'b0;
    end
    link_active = 1'b1;
  endfunction

  // -------------------------------------------------------------------------
  // Events
  // -------------------------------------------------------------------------

  // UCIe r3.0 §10.2.8: clk_req handshake, inband_pres, then wait for the
  // Protocol Layer's request to leave Reset (NOP for a clock, then Active; §10.3.3.1
  // rule 1, FDI-R33) and run the Active entry. pl_clk_req is high from before
  // pl_inband_pres until the status has left Reset (§10.2.3.2 rules 5 and 7);
  // with cfg.clk_req_hold_bringup 0 it is released as pl_inband_pres rises
  // (the Protocol Layer, still ungated then, sees it) and raised again before
  // pl_rx_active_req and Active. After a link-down the training waits for its
  // restart (restart_wait, cfg.restart_on; §10.3.3.8). With remote_first the
  // rx_active handshake comes before the request (§10.2.7 rule 1, §10.2.8
  // step 4), under pl_clk_req.
  task do_bringup();
    move_to(LSM_RESET);
    restart_wait();
    wait_cycles(cfg.lat());
    clk_handshake(1'b1);
    set_recenter(1'b1);
    wait_cycles(cfg.lat());
    set_inband(1'b1);
    if (!cfg.clk_req_hold_bringup) clk_handshake(1'b0);
    if (remote_first()) begin
      @(lsm_vif.drv_cb);
      if (!clk_req_q) clk_handshake(1'b1);
      rx_active(1'b1);
    end
    wait_reset_active();
    if (!clk_req_q) clk_handshake(1'b1);
    active_entry();
    clk_release();
  endtask

  // Retrain entered from Active ends on a NOP->Active request (UCIe r3.0
  // §10.3.3.4 rule 1). The Adapter registers that transition whenever it
  // happens in Retrain, including during the dwell, and starts Active entry
  // after both the dwell and the transition; with remote_first it raises
  // pl_rx_active_req a clock into the dwell, before the request
  // (§10.2.7 rule 1). With `to` LinkError, LinkReset or Disabled it
  // ends there instead after the dwell (all legal exits of Retrain, §10.3.3.8;
  // no clk_req handshake: UCIe r3.0 §10.2.3.2 rules 6 and 7 cover Reset,
  // LinkReset, Disabled and PM only). The Protocol Layer's lp_linkerror, or
  // its LinkReset or Disabled request, meanwhile is answered by req_loop,
  // which abandons the Retrain.
  task do_retrain(int unsigned dwell, ucie_lsm_state_e to = LSM_UNKNOWN);
    int unsigned trig = 0;
    int unsigned n = 0;
    bit          rx_first;
    if (!in_active()) begin
      ignored("Retrain");
      return;
    end
    if (!(to inside {LSM_UNKNOWN, LSM_ACTIVE, LSM_LINKERROR, LSM_LINKRESET, LSM_DISABLED}))
      `uvm_fatal(get_type_name(), {"a Retrain cannot end in ", to.name()})
    close_gates();
    rx_active(1'b0);
    set_state(LSM_RETRAIN);
    if (to inside {LSM_LINKERROR, LSM_LINKRESET, LSM_DISABLED}) begin
      wait_cycles(dwell);
      `uvm_info(get_type_name(), {"Retrain ends in ", to.name()}, UVM_LOW)
      if (to == LSM_LINKERROR) linkerror_down(dwell);
      else link_down(to, dwell);
      if (cfg.rebringup_after_down) do_bringup();
      return;
    end
    ucie_rule_log::check("FDI-R48", this);
    rx_first = remote_first();
    while (n < dwell || trig < 2) begin
      @(lsm_vif.drv_cb);
      n++;
      if (rx_first && n == 1 && !rx_req_q && lsm_vif.drv_cb.lp_rx_active_sts === 1'b0)
        set_rx_req(1'b1);
      trig = retrain_trigger(trig);
      if (n >= dwell && cfg.req_timeout != 0 && n - dwell == cfg.req_timeout) begin
        ucie_rule_log::fire("FDI-R48", this);
        `uvm_error(get_type_name(), $sformatf({"FDI-R48: no NOP->Active request on lp_state_req ",
                   "%0d cycles after the Retrain dwell"}, cfg.req_timeout))
        break;
      end
    end
    active_entry();
  endtask

  // The rx_active handshake down and up again with the status Active
  // throughout (UCIe r3.0 §10.2.7 rule 6 lets the Adapter do so; no flit goes
  // to the Protocol Layer from the fall to the new handshake's end). The TX
  // side runs on. A request answered meanwhile ends it where it stands.
  task do_rx_pause(int unsigned dwell);
    if (!in_active()) begin
      ignored("RX pause");
      return;
    end
    foreach (gate[i]) gate[i].rx_off = 1'b1;
    wait_cycles(2);
    foreach (gate[i]) while (gate[i].rx_busy) @(lsm_vif.drv_cb);
    rx_active(1'b0);
    wait_cycles(dwell);
    rx_active(1'b1);
    foreach (gate[i]) gate[i].rx_off = 1'b0;
  endtask

  // An event the state does not allow. With the Protocol Layer requesting PM on
  // its own, a test's event may find the link in L1 or L2, or already out of
  // it, or retrained: that is no mistake of the test.
  local function void ignored(string what);
    string m = $sformatf("%s requested in %s; ignored", what, state.name());
    if (cfg.pm_by_adapter || n_pm + n_pm_retrain == 0) `uvm_error(get_type_name(), m)
    else `uvm_info(get_type_name(), m, UVM_LOW)
  endfunction

  // NOP->Active progress in Retrain: 0 none, 1 NOP seen, 2 Active after NOP
  // (stays 2: the Adapter has taken the request).
  local function int unsigned retrain_trigger(int unsigned trig);
    logic [3:0] r = lsm_vif.drv_cb.lp_state_req;
    if (trig == 0 && r === req_code(LSM_REQ_NOP)) return 1;
    if (trig == 1 && r === req_code(LSM_REQ_ACTIVE)) return 2;
    return trig;
  endfunction

  task do_linkerror(int unsigned dwell);
    if (!le_absorbed) begin
      le_on_way = 1'b1;
      n_le++;
      if (in_active() && $urandom_range(99) < cfg.le_mid_flit_pct) abort_mid_flit();
      linkerror_down(dwell);
    end
    le_absorbed = 1'b0;
    if (cfg.rebringup_after_down) do_bringup();
  endtask

  // LinkError mid-flit (r3.0 §10.3.3.7): wait (bounded) until a flit is in
  // flight in either direction, then leave Active at once. The mainband (L1)
  // abandons both flits, and the Protocol Layer must drop its partial ones.
  // LinkError needs no completed stall handshake (§10.3.3.7), so a
  // stand-alone stall may be under way: pl_trdy drops with the abort, and in
  // LinkError the TX responder drains the Protocol Layer until lp_stallack
  // (§10.3.3.7: "must provide pl_trdy to the upper layer to drain the
  // packets"); the exit to Reset waits for the handshake (stalls_done).
  local task abort_mid_flit();
    int unsigned n;
    bit tx;
    bit rx;
    while (n < cfg.mid_flit_wait) begin
      foreach (gate[i]) begin
        tx |= gate[i].tx_busy;
        rx |= gate[i].rx_busy;
      end
      if (tx || rx) break;
      @(lsm_vif.drv_cb);
      n++;
    end
    if (!(tx || rx)) begin
      `uvm_info(get_type_name(), "LinkError: no flit in flight; entered at a boundary", UVM_LOW)
      return;
    end
    if (tx) n_le_mid_tx++;
    if (rx) n_le_mid_rx++;
    if (fcov != null) fcov.sample_own(ucie_lsm_fcov::EV_LINKERROR_MID_FLIT);
    `uvm_info(get_type_name(), $sformatf("LinkError mid-flit (TX %0b, RX %0b)", tx, rx), UVM_LOW)
    link_active = 1'b0;
    foreach (gate[i]) begin
      gate[i].abort = 1'b1;
      gate[i].open = 1'b0;
      gate[i].rx_early = 1'b0;
    end
    // The mainband drops pl_valid and pl_trdy at the next edge; the state changes with them,
    // so no beat is offered outside Active (FDI-R35).
    @(lsm_vif.drv_cb);
    set_state(LSM_LINKERROR);
  endtask

  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    if (n_le != 0)
      `uvm_info(get_type_name(), $sformatf(
                "%0d LinkErrors, %0d inside a TX flit, %0d inside an RX flit", n_le, n_le_mid_tx,
                n_le_mid_rx), UVM_LOW)
  endfunction

  // LinkError, then its exit (linkerror_stay). From Reset, LinkReset,
  // Disabled or L1 the pl_clk_req handshake comes first and is held through
  // the stay (UCIe r3.0 §10.2.3.2 rule 6; it also covers pl_inband_pres,
  // pl_phyinl1 and pl_phyinrecenter falling, rule 5). From Active it is
  // entered at the next flit boundary without waiting for a stall handshake
  // under way: §10.3.3.7 needs none completed, and Table 10-3 lp_linkerror
  // asks for "immediate action ... the quickest path for error containment".
  local task linkerror_down(int unsigned dwell);
    close_gates(1'b0);
    move_to(LSM_LINKERROR);
    set_inband(1'b0);
    rx_active(1'b0);
    linkerror_stay(dwell);
  endtask

  // In LinkError until its exit to Reset (r3.0 §10.3.3.7, cfg.down_exit_on):
  // the Adapter's internal request (software clearing the error, say) after the
  // dwell, or the Protocol Layer's Active request with lp_linkerror 0 once
  // cfg.linkerror_min_res clocks have passed (the scaled stand-in for the 16
  // ms minimum residency), seen from the second clock of the stay on. Either
  // way never while lp_linkerror is 1, nor before a stall handshake carried
  // into LinkError has finished (leave_linkerror). pl_clk_req, if high, is
  // released first. The stay may begin with a stall handshake of its own
  // (le_stall).
  local task linkerror_stay(int unsigned dwell);
    int unsigned n;
    if (le_from_active && cfg.le_stall_pct != 0 && $urandom_range(99) < cfg.le_stall_pct)
      le_stall();
    forever begin
      if (cfg.down_exit_on != LSM_EXIT_PL && n >= dwell) break;
      if (cfg.down_exit_on != LSM_EXIT_INTERNAL && n >= 2 && n >= cfg.linkerror_min_res &&
          lsm_vif.drv_cb.lp_state_req === req_code(LSM_REQ_ACTIVE) &&
          lsm_vif.drv_cb.lp_linkerror === 1'b0) begin
        exit_on_request(LSM_LINKERROR);
        break;
      end
      @(lsm_vif.drv_cb);
      n++;
    end
    if (clk_req_q) clk_handshake(1'b0);
    leave_linkerror();
  endtask

  // A stall handshake the Adapter starts in LinkError (cfg.le_stall_pct; UCIe
  // r3.0 §10.3.3.7), some clocks after it left Active: the TX responder drains
  // what the Protocol Layer still presents, the rest of a flit the LinkError
  // cut included, until lp_stallack.
  local task le_stall();
    foreach (gate[i]) if (gate[i].stall_busy) return;  // one carried in runs already
    wait_cycles($urandom_range(8, 1));
    `uvm_info(get_type_name(), "LinkError: the Adapter stalls and drains the Protocol Layer",
              UVM_MEDIUM)
    n_le_stalls++;
    if (fcov != null) fcov.sample_own(ucie_lsm_fcov::EV_STALL_IN_LINKERROR);
    stall_all(1'b1);
    wait_cycles(cfg.lat());
    stall_all(1'b0);
  endtask

  // LinkReset or Disabled until its exit to Reset (r3.0 §10.3.3.5 rule 1,
  // §10.3.3.6, cfg.down_exit_on): the Adapter's internal request after the
  // dwell, or the Protocol Layer's Active request seen from the second clock
  // of the stay on (Table 10-4), the entry's own actions being done.
  local task down_stay(ucie_lsm_state_e s, int unsigned dwell);
    int unsigned n;
    forever begin
      if (cfg.down_exit_on != LSM_EXIT_PL && n >= dwell) return;
      if (cfg.down_exit_on != LSM_EXIT_INTERNAL && n >= 2 &&
          lsm_vif.drv_cb.lp_state_req === req_code(LSM_REQ_ACTIVE)) begin
        exit_on_request(s);
        return;
      end
      @(lsm_vif.drv_cb);
      n++;
    end
  endtask

  local function void exit_on_request(ucie_lsm_state_e s);
    `uvm_info(get_type_name(), {"lp_state_req Active in ", s.name(), ": Adapter leaves for Reset ",
              "(r3.0 Table 10-4)"}, UVM_MEDIUM)
    n_exit_req++;
    if (fcov != null)
      fcov.sample_request(s == LSM_LINKRESET ? ucie_lsm_fcov::RQ_EXIT_LINKRESET_ON_ACTIVE :
                          s == LSM_DISABLED ? ucie_lsm_fcov::RQ_EXIT_DISABLED_ON_ACTIVE :
                                              ucie_lsm_fcov::RQ_EXIT_LINKERROR_ON_ACTIVE);
  endfunction

  // LinkError -> Reset. UCIe r3.0 Table 10-3 lp_linkerror: the Adapter stays
  // in LinkError "as long as lp_linkerror=1", and the Protocol Layer may hold
  // it as long as it likes, so the wait has no bound and no error (the monitor
  // checks the exit, FDI-R49). cfg.linkerror_hold_report only reports it.
  // A stall handshake still open is let finish first (stalls_done).
  local task leave_linkerror();
    int unsigned n;
    stalls_done();
    while (lsm_vif.drv_cb.lp_linkerror === 1'b1) begin
      @(lsm_vif.drv_cb);
      n++;
      if (n == cfg.linkerror_hold_report)
        `uvm_info(get_type_name(), $sformatf({"lp_linkerror still 1 after %0d cycles: the ",
                  "Adapter stays in LinkError while it is held (UCIe r3.0 Table 10-3)"}, n),
                  UVM_NONE)
    end
    if (n != 0)
      `uvm_info(get_type_name(), $sformatf("lp_linkerror released (+%0d cycles)", n), UVM_MEDIUM)
    set_state(LSM_RESET);
  endtask

  // The Adapter's own L1 entry (cfg.pm_by_adapter), without the request r3.0
  // has it wait for (§10.3.3.2 rule 2). It stalls the Protocol Layer's TX at a
  // flit boundary first (§10.3.2, FDI-R38). A request the Protocol Layer makes
  // meanwhile waits until the stall handshake is complete (no_cut): LinkError need not wait for it
  // (§10.3.3.7) but may. With `cut` LinkReset or Disabled (do_abort, it.early)
  // the status moves on to it, and pl_inband_pres falls, in the first clock
  // of L1, under a pl_clk_req the caller raised before the entry (§10.2.3.2
  // rule 7). The stall handshake then completes all four phases before L1 is
  // reported, the alternate order the §10.3.2 Implementation Note allows,
  // so the PM entry is complete before the status changes again. A framing
  // error outstanding (replay_due) is dealt with first, by a Retrain.
  task do_l1_entry(ucie_lsm_state_e cut = LSM_UNKNOWN);
    if (!cfg.pm_by_adapter) begin
      `uvm_error(get_type_name(), {"L1 entry by the Adapter without cfg.pm_by_adapter: UCIe r3.0 ",
                 "§10.3.3.2 rule 2 has it wait for lp_state_req L1; ignored"})
      return;
    end
    if (state != LSM_ACTIVE) begin
      `uvm_error(get_type_name(), $sformatf("L1 entry requested in %s; ignored", state.name()))
      return;
    end
    close_gates();
    while (replay_due()) begin
      do_retrain(cfg.dwell());
      while (replay_due()) @(lsm_vif.drv_cb);
      close_gates();
    end
    no_cut = 1'b1;
    foreach (rsp[i]) if (rsp[i] != null && !parked(i)) rsp[i].stall_begin();
    rx_active(1'b0);
    if (cut != LSM_UNKNOWN) begin
      foreach (rsp[i]) if (rsp[i] != null && !parked(i)) rsp[i].stall_end();
      set_state(LSM_L1);
      @(lsm_vif.drv_cb);
      set_state(cut);
      set_inband(1'b0);
      no_cut = 1'b0;
      return;
    end
    set_state(LSM_L1);
    wait_cycles(cfg.lat());
    foreach (rsp[i]) if (rsp[i] != null && !parked(i)) rsp[i].stall_end();
    no_cut = 1'b0;
  endtask

  // PM exit, from L1 or L2, requested by the remote side: clk_req before
  // leaving it, then pm_leave (UCIe r3.0 §10.2.9, §10.2.3.2 rule 7; FDI-R41).
  task do_l1_exit();
    if (!(state inside {LSM_L1, LSM_L2})) begin
      ignored("PM exit");
      return;
    end
    clk_handshake(1'b1);
    wait_cycles(cfg.lat());
    pm_leave();
  endtask

  task do_link_reset(int unsigned dwell, ucie_lsm_state_e next = LSM_UNKNOWN);
    link_down(LSM_LINKRESET, dwell, next);
    if (cfg.rebringup_after_down) do_bringup();
  endtask

  // Adapter-initiated Disabled (software Link Disable or the remote partner,
  // r3.0 §10.3.3.6).
  task do_disabled(int unsigned dwell, ucie_lsm_state_e next = LSM_UNKNOWN);
    link_down(LSM_DISABLED, dwell, next);
    if (cfg.rebringup_after_down) do_bringup();
  endtask

  // LinkReset or Disabled, then Reset (down_stay: after `dwell` cycles on the
  // Adapter's internal request, or on the Protocol Layer's Active request;
  // r3.0 §10.3.3.5 rule 1, §10.3.3.6). Entered from Active, Retrain, L1, L2,
  // Reset or (Disabled) LinkReset (§10.3.3.1 rules 2 and 3, §10.3.3.5 rule
  // 2, §10.3.3.8). With `next` the Adapter goes on to another state after the
  // dwell, before Reset: LinkError from either (§10.3.3.5 rule 4, §10.3.3.6),
  // or Disabled from LinkReset, on its own request or the remote die's
  // (§10.3.3.5 rule 2; r4.0 has the status change once the sideband handshake
  // is done, which the dwell stands for). LinkReset and Disabled are states where the
  // Protocol Layer may gate its clocks (UCIe r3.0 §10.2.3), so pl_clk_req is
  // released for the stay and raised again before the status leaves (rules 6
  // and 7); entered from Reset, LinkReset or L1, the request comes first,
  // before rx_active falls, there as well (rule 5).
  local task link_down(ucie_lsm_state_e s, int unsigned dwell,
                       ucie_lsm_state_e next = LSM_UNKNOWN);
    if (!(next inside {LSM_UNKNOWN, LSM_LINKERROR} ||
          next == LSM_DISABLED && s == LSM_LINKRESET))
      `uvm_fatal(get_type_name(), {s.name(), " cannot end in ", next.name()})
    close_gates();
    if (lsm_gated(state) && state != s && !clk_req_q) clk_handshake(1'b1);
    rx_active(1'b0);
    move_to(s);
    set_inband(1'b0);
    clk_release();
    if (next != LSM_UNKNOWN) begin
      wait_cycles(dwell);
      `uvm_info(get_type_name(), {s.name(), " goes on to ", next.name()}, UVM_LOW)
      move_to(next);
      if (next == LSM_LINKERROR) begin
        linkerror_stay(dwell);
        return;
      end
      clk_release();
    end
    down_stay(next == LSM_UNKNOWN ? s : next, dwell);
    move_to(LSM_RESET);
    clk_release();
  endtask

  // The Adapter abandons a bringup, or a PM exit from L1 (it.in_l1), part-way
  // and reports it.to instead: LinkError (training or the Active entry failed,
  // UCIe r3.0 §10.3.3.7), LinkReset or Disabled (software or the remote die takes the
  // link down), or, from Reset only, it drops pl_inband_pres again (UCIe r3.0
  // §10.2.3: the Protocol Layer then returns lp_state_req to NOP). Where
  // (it.at):
  //   LSM_AB_RESET       Reset, before pl_inband_pres (from Active the link
  //                      first goes down through LinkReset);
  //   LSM_AB_WAKE        it.gap cycles after the pl_clk_req that wakes the
  //                      Protocol Layer:
  //                      in Reset once pl_inband_pres is 1 and pl_clk_req was
  //                      released (the Protocol Layer waits for a trigger),
  //                      or in L1;
  //                      it.gap 0 sends the status first and the clk_req after,
  //                      which only a LinkError may do;
  //                      with it.early (LinkReset or Disabled only) there is
  //                      no waking request and no gap: the change comes in the
  //                      first clock of the waiting state, under a pl_clk_req
  //                      raised before it (before pl_inband_pres rises in
  //                      Reset, before the L1 entry) and held, as when the
  //                      remote die takes the link down just as it comes up
  //                      or enters PM (§10.3.3.1 rules 2 and 3, §10.3.3.8).
  //                      In L1 that L1 is the model's own entry, which UCIe
  //                      r3.0 does not define without a Protocol Layer request
  //                      (README "Known limits");
  //   LSM_AB_REQ_ACTIVE  it.gap cycles after the Protocol Layer, woken by pl_clk_req,
  //                      requests Active, before the Active entry starts.
  // it.hold_wake_ack keeps pl_wake_ack low until then. pl_clk_req follows UCIe
  // r3.0 §10.2.3.2: for a LinkError (rule 6) before the status change and held
  // until it, or after it with the ack awaited; for LinkReset and Disabled
  // (rule 7) strictly before: at LSM_AB_WAKE it.gap cycles before the change,
  // or with it.early from before the waiting state (at LSM_AB_REQ_ACTIVE a
  // request raised in the cycle the Protocol Layer is found requesting Active
  // is held a clock before the change). The request
  // is held through the dwell and until the status has left LinkReset or
  // Disabled for Reset; a pl_inband_pres drop (it.to Reset) is covered by it
  // too (rule 5). After the dwell the Adapter reports Reset and, with
  // cfg.rebringup_after_down, trains again.
  task do_abort(ucie_lsm_item it, int unsigned dwell);
    bit linkdown = it.to inside {LSM_LINKRESET, LSM_DISABLED};
    bit early = it.early;
    if (!(it.to inside {LSM_LINKERROR, LSM_LINKRESET, LSM_DISABLED, LSM_RESET}))
      `uvm_fatal(get_type_name(), {"an abort cannot end in ", it.to.name()})
    if (it.to == LSM_RESET && (it.in_l1 || it.at == LSM_AB_RESET))
      `uvm_fatal(get_type_name(), "pl_inband_pres can fall only in Reset, after it rose")
    if (it.in_l1 && it.at == LSM_AB_RESET)
      `uvm_fatal(get_type_name(), "LSM_AB_RESET is no point of a PM exit")
    if (early && !(linkdown && it.at == LSM_AB_WAKE))
      `uvm_fatal(get_type_name(), "it.early is a LinkReset or Disabled at LSM_AB_WAKE only")
    if (linkdown && it.at != LSM_AB_REQ_ACTIVE && it.gap == 0 && !early)
      `uvm_fatal(get_type_name(), {"pl_clk_req must come before ", it.to.name(),
                                   " (UCIe r3.0 §10.2.3.2 rule 7; it.gap 0)"})
    `uvm_info(get_type_name(), {"abort: ", it.convert2string()}, UVM_LOW)
    if (it.in_l1) begin
      if (state != LSM_ACTIVE || !cfg.pm_by_adapter) begin
        `uvm_error(get_type_name(), $sformatf(
                   "L1 abort requested in %s, pm_by_adapter %0b; ignored", state.name(),
                   cfg.pm_by_adapter))
        return;
      end
      if (early) clk_handshake(1'b1);
      do_l1_entry(early ? it.to : LSM_UNKNOWN);
      if (!early) wait_cycles(dwell);
    end else begin
      if (state != LSM_RESET) link_down(LSM_LINKRESET, dwell);
      restart_wait();
      wait_cycles(cfg.lat());
      if (it.at != LSM_AB_RESET) begin
        // Training done; pl_clk_req released with pl_inband_pres rising, so
        // the Protocol Layer waits for a trigger (a cold start). An early
        // LinkReset or Disabled keeps it and comes a clock after the rise.
        clk_handshake(1'b1);
        set_recenter(1'b1);
        wait_cycles(cfg.lat());
        set_inband(1'b1);
        if (early) begin
          @(lsm_vif.drv_cb);
        end else begin
          clk_handshake(1'b0);
          wait_cycles(cfg.lat());
        end
      end
    end
    wake_ack_hold = it.hold_wake_ack;
    if (it.at == LSM_AB_REQ_ACTIVE) begin
      set_clk_req(1'b1);
      // In L1 the request is taken as a level (r3.0 §10.3.3.4 rule 1); in
      // Reset it is NOP for a clock, then Active (§10.3.3.1 rule 1).
      if (it.in_l1) wait_req(LSM_REQ_ACTIVE, "FDI-R41");
      else wait_reset_active();
      wait_cycles(it.gap);
    end else if (it.gap != 0 && !early) begin
      set_clk_req(1'b1);
      wait_cycles(it.gap);
    end
    if (it.to == LSM_RESET) begin
      // The Protocol Layer goes back to Reset and requests NOP; it sees the drop through
      // the pl_clk_req handshake (rule 5).
      if (!clk_req_q) set_clk_req(1'b1);
      set_inband(1'b0);
      wait_pl_out("lp_clk_ack", 4'h1, "FDI-R18");
      wait_cycles(dwell);
      wake_ack_hold = 1'b0;
      // Presence again with pl_clk_req held (§10.2.3.2 rule 5), which wakes
      // the Protocol Layer.
      if (!clk_req_q) clk_handshake(1'b1);
      set_inband(1'b1);
      wait_reset_active();
      active_entry();
      clk_release();
      return;
    end
    if (linkdown) begin
      if (state != it.to) move_to(it.to);
    end else begin
      set_state(it.to);
    end
    set_inband(1'b0);
    // A LinkError reported first: the clk_req handshake follows, and the
    // Adapter waits for the ack before its next transition (rule 6).
    if (!clk_req_q) set_clk_req(1'b1);
    wait_pl_out("lp_clk_ack", 4'h1, "FDI-R18");
    wake_ack_hold = 1'b0;
    if (it.to == LSM_LINKERROR) begin
      linkerror_stay(dwell);
    end else begin
      // LinkReset or Disabled -> Reset with pl_clk_req still high (rule 7).
      down_stay(it.to, dwell);
      move_to(LSM_RESET);
      clk_release();
    end
    if (cfg.rebringup_after_down) do_bringup();
  endtask

  // pl_inband_pres low for `dwell` cycles in Reset, then high again. It must
  // stay high in Retrain, Active, L1 and L2 (UCIe r3.0 Table 10-3), so the
  // event is a usage error anywhere else. Each move is covered by a pl_clk_req
  // handshake (§10.2.3.2 rule 5): the drop comes with the request, or with
  // cfg.inband_drop_clk_lag N clocks before it (rule 5 lets the level move
  // without waiting for lp_clk_ack and asks only that the handshake make it
  // observed; FDI-R20 accepts the request up to clk_req_window clocks later),
  // and the request is released once acknowledged (after the drop the
  // Protocol Layer may move lp_state_req to NOP and gate again, §10.2.3); the
  // rise comes after a request, as in the bringup. A test may call it beside
  // a job, typically while the bringup waits in Reset for the request to
  // leave it: its pl_clk_req is then a hold of its own (clk_ext_hold), so its
  // releases never drop the request the job raises meanwhile for its Active
  // entry (rule 7). Run as an event
  // (LSM_EV_INBAND_DROP) it moves the job's request, which ends as it was, so
  // a bringup holding it keeps it. Called with pl_inband_pres already low (a
  // bringup waiting to restart the training), it raises pl_inband_pres at its
  // end, and a bringup that raises it meanwhile shortens the drop.
  // Limits of the call beside a job; nothing checks them:
  //  - not once the Protocol Layer may have requested Active: the drop does
  //    not stop an Active entry under way, which then runs with
  //    pl_inband_pres low;
  //  - not while the link may leave Reset otherwise (a LinkReset, Disabled or
  //    LinkError request, an abort): the drop raises pl_inband_pres at its end
  //    in whatever state the link is then in.
  // A reset ends it where it stands. It runs in the caller's process, so it may
  // still have moved a pin in the reset's first clock after run_phase drove
  // them all back; they are driven back once more.
  task do_inband_drop(int unsigned dwell);
    fork
      begin
        fork
          inband_drop(dwell, 1'b1);
          while (lsm_vif.drv_cb.rst_n === 1'b1) @(lsm_vif.drv_cb);
        join_any
        disable fork;
      end
    join
    if (lsm_vif.drv_cb.rst_n !== 1'b1) drive_idle();
  endtask

  local task inband_drop(int unsigned dwell, bit beside);
    bit held = !beside && clk_req_q;
    int unsigned lag;
    if (state != LSM_RESET) begin
      `uvm_error(get_type_name(), $sformatf({"LSM_EV_INBAND_DROP in %s: pl_inband_pres may fall ",
                 "only in Reset (UCIe r3.0 Table 10-3); ignored"}, state.name()))
      return;
    end
    if (!held) lag = drop_clk_lag();
    if (held || lag == 0) begin
      if (!held) drop_clk_req(beside, 1'b1);
      set_inband(1'b0);
    end else begin
      set_inband(1'b0);
      wait_cycles(lag);
      drop_clk_req(beside, 1'b1);
    end
    wait_pl_out("lp_clk_ack", 4'h1, "FDI-R18");
    if (!held) drop_clk_handshake(beside, 1'b0);
    wait_cycles(dwell);
    if (!held) drop_clk_handshake(beside, 1'b1);
    wait_cycles(cfg.lat());
    set_inband(1'b1);
    if (!held) drop_clk_handshake(beside, 1'b0);
  endtask

  // Clocks from a drop to its pl_clk_req (cfg.inband_drop_clk_lag), refused
  // above what FDI-R20 accepts (clk_req_window, or 1 when that is 0).
  local function int unsigned drop_clk_lag();
    int unsigned lim = cfg.clk_req_window == 0 ? 1 : cfg.clk_req_window;
    if (cfg.inband_drop_clk_lag <= lim) return cfg.inband_drop_clk_lag;
    `uvm_error(get_type_name(), $sformatf({"inband_drop_clk_lag %0d is above clk_req_window ",
               "(%0d): FDI-R20 would fire; using %0d"}, cfg.inband_drop_clk_lag, lim, lim))
    return lim;
  endfunction

  // A drop's pl_clk_req: a hold of its own beside a job, the job's request
  // otherwise.
  local task drop_clk_req(bit beside, bit v);
    if (beside) clk_ext_hold(v);
    else set_clk_req(v);
  endtask

  local task drop_clk_handshake(bit beside, bit v);
    drop_clk_req(beside, v);
    wait_pl_out("lp_clk_ack", {3'b0, clk_pin}, clk_pin ? "FDI-R18" : "FDI-R19");
  endtask

  task do_clk_wake();
    clk_handshake(1'b1);
    wait_cycles(cfg.lat());
    clk_handshake(1'b0);
  endtask
endclass
