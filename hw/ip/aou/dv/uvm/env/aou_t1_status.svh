// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Interrupt and activation-status watcher (aou_irq_if, config_db key "irq").
// Every rising edge of an error interrupt is a UVM_ERROR "<INT name>: ...",
// which the expectation registry demotes when a test declared it.
// INT_ACTIVATE_START / INT_DEACTIVATE_START belong to normal activation and
// are only counted, as is INT_EARLY_WDT_ERR, which aou_t1_irq_chk and
// aou_t1_wdt_chk judge.
// A rise of INT_EARLY_RESP_ERR is expected while the early response checker
// predicts a remote error of a write answered early (MAS 3.7.3;
// aou_early_bresp_chk::int_explained()); any other rise is an error.
// INT_FDI_LINK_DOWN (the FDI link lost while AoU was ACTIVATE, ENABLED or
// DEACTIVATE) is an error interrupt a link-event test declares; on its rise
// the DUT must also report DISABLED within LINK_DOWN_DISABLE_CYCLES without
// any handshake (T1-L48, AoU v0.8 8.3.3 ERROR -> DISABLED).
// An orderly deactivation ends in DISABLED only once both DeactivateAcks have
// crossed (AOU-R37, AoU v0.8 8.4 DEACTIVATE). The DUT may report DISABLED
// only after the remote die has sent its DeactivateAck: when the DUT turns
// DISABLED while the remote die, in DEACTIVATE, has sent its DeactivateReq and
// received the DUT's DeactivateAck but not sent its own Ack, and no LinkReset
// request, link loss or reset explains it within ABORT_CYCLES (a link loss
// also in the cycles before it within which the DUT must report DISABLED
// after a link loss, T1-L48), the DUT went DISABLED early. An error abort
// needs no handshake and is invisible with a LinkReset cause masked
// (AOU_INTERRUPT_MASK, from the register mirror), so the check is off while
// any is. It judges legal traffic only: while a test has given up on the
// activation handshake until the next core reset (aou_unjudged, after an
// out-of-protocol activation message it injected), the check stands down.
// Cost: one comparison per DISABLED entry, and one counter increment per cycle.
// Coverage (cg_stray_dack) records what the DUT did with an injected
// DeactivateAck in ENABLED, which no compliant peer sends and the spec does not
// define. Nothing is judged from it: the DUT owes only the documented
// recovery. The outcomes it tells apart, which the log names and the one bin
// counts together: flagged (INT_REQ_LINKRESET or INT_FDI_LINK_DOWN rises while
// the window is open, the detect option of AoU v0.8 8.3.3) or not flagged. The
// test closes the window (close_stray()) once the DUT has had time to react and
// before its own recovery takes the link down, so the recovery's link loss is
// not counted; a core reset closes a window still open. With a LinkReset cause
// masked it records nothing.
// Cost: a few comparisons per cycle while a window is open.
// Coverage (cg_reset_hs, sample_reset()) records each reset that lands inside
// the activation or deactivation handshake, after a Req crossed and before its
// Ack, by the reset (core or I_PRESETN alone) and by whose Req was
// unanswered (the remote die's view); the bring-up after it is judged by the
// test's activation (T1-V02, T1-V03) and the traffic that follows.
typedef class aou_t1_l1_pump_seq;
typedef class aou_early_bresp_chk;

class aou_t1_status extends uvm_component;
  `uvm_component_utils(aou_t1_status)

  localparam int N_INT = 8;
  // INT_EARLY_RESP_ERR's bit in sample() (and in aou_wdt_if.ints).
  localparam int unsigned INT_EARLY_RESP = 3;
  // A bench margin, not taken from any source: the MAS, the integration
  // guide ("INT_FDI_LINK_DOWN" in their interrupt sections) and the RTL all
  // return the activation FSM to DISABLED in the same cycle as the interrupt.
  localparam int unsigned LINK_DOWN_DISABLE_CYCLES = 8;
  localparam int unsigned ABORT_CYCLES = 4;
  // Cycles after the remote die's TX toward the DUT empties that
  // aou_invalid_actmsg_vseq::settle() waits for the DUT's reaction before it
  // logs what the DUT did; nothing is judged on it.
  localparam int unsigned REACT_CYCLES = 64;

  virtual aou_irq_if vif;
  aou_l3_model       model;       // the remote die, for AOU-R37 (null: not checked)
  aou_core           rm;          // register mirror, for AOU-R37's mask condition
  aou_t1_l1_pump_seq pump;        // L3 -> L1 flits, for remote_tx_idle() (null: none)
  aou_early_bresp_chk early;      // predicts INT_EARLY_RESP_ERR (null: nothing answered early)
  bit                checks_en = 1'b1;
  int unsigned       rises[string];
  bit                enabled;     // O_AOU_ACTIVATE_ST_ENABLED, sampled
  bit                disabled;    // O_AOU_ACTIVATE_ST_DISABLED, sampled
  int unsigned       n_enabled;   // entries into ENABLED, so a waiter that samples
  int unsigned       n_disabled;  // the level late still sees a short visit
  realtime           t_enabled;   // time of the last entry into ENABLED
  realtime           t_disabled;  // time of the last entry into DISABLED
  uvm_event          state_ev;
  bit                act_ok;      // result of wait_act_state()
  uvm_event          act_start_ev;    // INT_ACTIVATE_START rose
  uvm_event          deact_start_ev;  // INT_DEACTIVATE_START rose
  uvm_event          mi0_id_mismatch_ev;  // INT_MI0_ID_MISMATCH rose
  uvm_event          link_down_ev;    // INT_FDI_LINK_DOWN rose

  protected bit          stray_open;      // a stray DeactivateAck awaits its outcome
  protected bit          stray_prev;      // model.lnk.stray_dack_enabled last cycle
  protected int unsigned stray_lr0, stray_ld0;
  // Samples since INT_FDI_LINK_DOWN last rose (saturating; a reset sets it to
  // the maximum, as if none had).
  protected int unsigned since_ld = '1;
  int unsigned s_outcome;
  covergroup cg_stray_dack;
    cp_outcome: coverpoint s_outcome {
      `AOU_T1_STRAY_FC_OUTCOME(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_stray_dack;
  int unsigned r_kind;
  int unsigned r_hs;
  int unsigned n_reset_in_hs[2];  // resets inside an activation [0] or a deactivation [1] handshake
  covergroup cg_reset_hs;
    cp_kind: coverpoint r_kind {
      `AOU_T1_RST_FC_KIND(AOU_FC_CG)
    }
    cp_hs: coverpoint r_hs {
      `AOU_T1_RST_FC_HS(AOU_FC_CG)
    }
    x_hs: cross cp_kind, cp_hs;
  endgroup
  aou_fc_group fc_reset_hs;

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    cg_stray_dack = new();
    db = aou_fc_db::get();
    fc_stray_dack = db.group("env.cg_stray_dack", fresh);
    if (fresh) begin
      p = fc_stray_dack.cp("cp_outcome"); `AOU_T1_STRAY_FC_OUTCOME(AOU_FC_REG)
    end
    cg_reset_hs = new();
    fc_reset_hs = db.group("env.cg_reset_hs", fresh);
    if (fresh) begin
      p = fc_reset_hs.cp("cp_kind"); `AOU_T1_RST_FC_KIND(AOU_FC_REG)
      p = fc_reset_hs.cp("cp_hs"); `AOU_T1_RST_FC_HS(AOU_FC_REG)
      p = fc_reset_hs.add_cross("x_hs", "cp_kind cp_hs");
      fc_reset_hs.plan("11.10", "x_hs", "*,remote_req|dut_req");
      fc_reset_hs.plan("11.21", "x_hs", "*,remote_dreq|dut_dreq");
    end
    state_ev = new("state_ev");
    act_start_ev = new("act_start_ev");
    deact_start_ev = new("deact_start_ev");
    mi0_id_mismatch_ev = new("mi0_id_mismatch_ev");
    link_down_ev = new("link_down_ev");
  endfunction

  static function string int_name(int unsigned i);
    case (i)
      0: return "INT_REQ_LINKRESET";
      1: return "INT_SI0_ID_MISMATCH";
      2: return "INT_MI0_ID_MISMATCH";
      3: return "INT_EARLY_RESP_ERR";
      4: return "INT_ACTIVATE_START";
      5: return "INT_DEACTIVATE_START";
      6: return "INT_FDI_LINK_DOWN";
      default: return "INT_EARLY_WDT_ERR";
    endcase
  endfunction

  static function bit is_error(int unsigned i);
    return i < 4 || i == 6;
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db #(virtual aou_irq_if)::get(this, "", "irq", vif))
      `uvm_fatal(get_type_name(), "no aou_irq_if under config_db key irq")
    for (int unsigned i = 0; i < N_INT; i++) rises[int_name(i)] = 0;
  endfunction

  function bit [N_INT-1:0] sample();
    return {vif.mon_cb.int_early_wdt_err, vif.mon_cb.int_fdi_link_down,
            vif.mon_cb.int_deactivate_start, vif.mon_cb.int_activate_start,
            vif.mon_cb.int_early_resp_err, vif.mon_cb.int_mi0_id_mismatch,
            vif.mon_cb.int_si0_id_mismatch, vif.mon_cb.int_req_linkreset};
  endfunction

  // The DUT disables itself on a link loss: ACTIVATE_STATE_DISABLED within
  // LINK_DOWN_DISABLE_CYCLES of INT_FDI_LINK_DOWN, and no activation message
  // in between (the link is down, so none can be exchanged).
  task check_link_down_disable();
    int unsigned n = 0;
    aou_rule_log::check("T1-L48", get_type_name());
    while (vif.mon_cb.act_st_disabled !== 1'b1) begin
      @(vif.mon_cb);
      if (vif.mon_cb.rst_n !== 1'b1) return;
      if (++n >= LINK_DOWN_DISABLE_CYCLES) begin
        aou_rule_log::fire("T1-L48", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
                   "T1-L48: not DISABLED within %0d cycles of INT_FDI_LINK_DOWN", n))
        return;
      end
    end
  endtask

  // At a DISABLED entry, whether the deactivation handshake was complete from
  // the remote die's view at that moment (AOU-R37), judged after ABORT_CYCLES
  // so an error abort (which needs no handshake) is excused.
  // lr0/ld0 are the link-reset and link-down rise counts from before the sample
  // that saw DISABLED, so a link loss in that same sample also excuses it.
  // ld_before: INT_FDI_LINK_DOWN rose in one of the LINK_DOWN_DISABLE_CYCLES - 1
  // samples before that sample, within which the DUT must report DISABLED after
  // a link loss (T1-L48), so a DISABLED entry that follows the link loss there
  // is excused too.
  task check_deact_handshake(int unsigned lr0, int unsigned ld0, bit ld_before);
    aou_link_ctrl l;
    if (model == null || model.lnk == null) return;
    l = model.lnk;
    if (aou_unjudged::off(AOU_UJ_LINK) || linkreset_masked() || link_down_masked()) return;
    aou_rule_log::check("AOU-R37", get_type_name());
    if (!(l.state == AOU_LS_DEACTIVATE && l.dreq_sent && l.dack_rcvd && !l.dack_sent)) return;
    repeat (ABORT_CYCLES) begin
      @(vif.mon_cb);
      if (vif.mon_cb.rst_n !== 1'b1) return;
    end
    if (ld_before || rises["INT_REQ_LINKRESET"] != lr0 || rises["INT_FDI_LINK_DOWN"] != ld0 ||
        l.state == AOU_LS_ERROR)
      return;
    aou_rule_log::fire("AOU-R37", get_type_name());
    `uvm_error(get_type_name(), {"AOU-R37: DUT DISABLED before the remote die sent its ",
                                 "DeactivateAck (no error or link loss)"})
  endtask

  // A mask bit is set that can keep a LinkReset request off INT_REQ_LINKRESET.
  function bit linkreset_masked();
    uvm_reg_field f[$];
    if (rm == null) return 1'b1;
    f = '{rm.aou_interrupt_mask.int_req_linkreset_msgcredit_timeout_mask,
          rm.aou_interrupt_mask.int_req_linkreset_invalid_actmsg_mask,
          rm.aou_interrupt_mask.int_req_linkreset_deact_ack_mask,
          rm.aou_interrupt_mask.int_req_linkreset_act_ack_mask};
    foreach (f[i]) if (f[i].get_mirrored_value() != 0) return 1'b1;
    return 1'b0;
  endfunction

  protected function bit link_down_masked();
    return rm == null || rm.aou_interrupt_mask.int_fdi_link_down_mask.get_mirrored_value() != 0;
  endfunction

  // The remote die has nothing more for the DUT: no activation message or
  // other work queued, and no flit still being driven on the FDI.
  function bit remote_tx_idle();
    if (model == null || model.lnk == null) return 1'b1;
    return model.lnk.out_q.size() == 0 && !model.pk.has_work() &&
           (pump == null || !pump.busy);
  endfunction

  // outcome: 0 not flagged, 1 flagged; cg_stray_dack counts either
  // (AOU_T1_STRAY_FC_OUTCOME).
  protected function void record_stray(int unsigned outcome);
    string nm[2] = '{"not flagged", "flagged"};
    stray_open = 1'b0;
    if (linkreset_masked() || link_down_masked()) return;
    s_outcome = outcome;
    cg_stray_dack.sample();
    fc_stray_dack.sample(int'(outcome));
    `uvm_info(get_type_name(), {"injected DeactivateAck in ENABLED: ", nm[outcome]}, UVM_LOW)
  endfunction

  protected function void track_stray();
    bit now;
    if (model == null || model.lnk == null) return;
    now = model.lnk.stray_dack_enabled;
    if (now && !stray_prev) begin
      stray_open = 1'b1;
      stray_lr0 = rises["INT_REQ_LINKRESET"];
      stray_ld0 = rises["INT_FDI_LINK_DOWN"];
    end
    stray_prev = now;
    if (stray_open &&
        (rises["INT_REQ_LINKRESET"] != stray_lr0 || rises["INT_FDI_LINK_DOWN"] != stray_ld0))
      record_stray(1);
  endfunction

  // The test ends the window of an injected DeactivateAck in ENABLED before its
  // own recovery: not flagged if no error interrupt rose by then.
  function void close_stray();
    if (stray_open) record_stray(0);
  endfunction

  task run_phase(uvm_phase phase);
    bit [N_INT-1:0] prev = '0;
    forever begin
      bit [N_INT-1:0] cur;
      @(vif.mon_cb);
      if (vif.mon_cb.rst_n !== 1'b1) begin
        prev = '0;
        since_ld = '1;
        continue;
      end
      if (since_ld != '1) since_ld++;
      if (vif.mon_cb.act_st_enabled !== enabled || vif.mon_cb.act_st_disabled !== disabled) begin
        if (vif.mon_cb.act_st_enabled === 1'b1 && !enabled) begin
          n_enabled++;
          t_enabled = $realtime;
        end
        if (vif.mon_cb.act_st_disabled === 1'b1 && !disabled) begin
          n_disabled++;
          t_disabled = $realtime;
          // The counts are taken here: the forked task starts only when this
          // loop waits for the next sample, after this sample's rises are
          // counted below.
          fork
            automatic int unsigned lr0 = rises["INT_REQ_LINKRESET"];
            automatic int unsigned ld0 = rises["INT_FDI_LINK_DOWN"];
            automatic bit ld_before = since_ld < LINK_DOWN_DISABLE_CYCLES;
            check_deact_handshake(lr0, ld0, ld_before);
          join_none
        end
        enabled = vif.mon_cb.act_st_enabled === 1'b1;
        disabled = vif.mon_cb.act_st_disabled === 1'b1;
        state_ev.trigger();
      end
      cur = sample();
      for (int unsigned i = 0; i < N_INT; i++) begin
        if (cur[i] && !prev[i]) begin
          rises[int_name(i)]++;
          if (i == 4) act_start_ev.trigger();
          if (i == 5) deact_start_ev.trigger();
          if (i == 2) mi0_id_mismatch_ev.trigger();
          if (i == 6) begin
            since_ld = 0;
            link_down_ev.trigger();
            fork
              check_link_down_disable();
            join_none
          end
          if (i == INT_EARLY_RESP && early != null && early.int_explained())
            `uvm_info(get_type_name(), {int_name(i), " asserted: a remote error of a write ",
                                        "answered early (predicted)"}, UVM_MEDIUM)
          else if (is_error(i) && checks_en)
            `uvm_error(get_type_name(), $sformatf("%s: interrupt asserted", int_name(i)))
          else
            `uvm_info(get_type_name(), $sformatf("%s asserted", int_name(i)), UVM_MEDIUM)
        end
      end
      prev = cur;
      track_stray();
    end
  endtask

  // Waits until the DUT reports ENABLED (en=1) or DISABLED (en=0); act_ok = 0
  // on time-out.
  task wait_act_state(bit en, int unsigned timeout);
    int unsigned n = 0;
    act_ok = 1'b1;
    while ((en ? enabled : disabled) != 1'b1) begin
      @(vif.mon_cb);
      if (++n >= timeout) begin
        act_ok = 1'b0;
        return;
      end
    end
  endtask

  // A reset (core = 1: I_RESETN or AOU_SW_RESET; 0: I_PRESETN alone), before
  // the env flushes the remote die: the handshake it landed in (cg_reset_hs).
  // sw = 1 for AOU_SW_RESET, which is sampled as outside any handshake: the
  // bench applies it only in software's LinkReset sequence, after the FDI link
  // is down, and the link loss ends the DUT's handshake (MAS 7.3). The remote
  // model's handshake flags are cleared only by its own reset flush, after this
  // sample, so they would still show the handshake open.
  function void sample_reset(bit core, bit sw = 1'b0);
    bit dut_open, rem_open;
    bit deact = model != null && model.lnk.state == AOU_LS_DEACTIVATE;
    if (model == null) return;
    if (!sw) begin
      dut_open = model.lnk.state == AOU_LS_ACTIVATE && model.lnk.req_rcvd && !model.lnk.ack_sent;
      rem_open = model.lnk.state == AOU_LS_ACTIVATE && model.lnk.req_sent && !model.lnk.ack_rcvd;
      if (deact) begin
        dut_open = model.lnk.dreq_rcvd && !model.lnk.dack_sent;
        rem_open = model.lnk.dreq_sent && !model.lnk.dack_rcvd;
      end
    end
    r_kind = core ? 0 : 1;
    r_hs = 32'({dut_open, rem_open});
    // Only a reset inside a handshake is recorded (plan 11.10, 11.21); one
    // outside it would count the reset kind without the case.
    if (r_hs == 0) return;
    n_reset_in_hs[deact]++;
    if (deact) r_hs += 4;
    cg_reset_hs.sample();
    fc_reset_hs.sample(int'(r_kind), int'(r_hs));
    `uvm_info(get_type_name(), $sformatf(
              "%s reset inside the %s handshake: %s %s unanswered",
              core ? "core" : "I_PRESETN", deact ? "deactivation" : "activation",
              (r_hs % 4 == 1) ? "the remote die's" : (r_hs % 4 == 2) ? "the DUT's" : "both",
              deact ? "DeactivateReq" : "ActivateReq"), UVM_LOW)
  endfunction

  function void reset_flush();
    enabled = 1'b0;
    disabled = 1'b0;
    if (stray_open) record_stray(0);
  endfunction

  function void report_phase(uvm_phase phase);
    string s = "";
    super.report_phase(phase);
    foreach (rises[k]) s = {s, $sformatf(" %s=%0d", k, rises[k])};
    `uvm_info(get_type_name(), {"interrupt rises:", s}, UVM_LOW)
  endfunction
endclass
