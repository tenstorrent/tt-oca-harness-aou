// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// TX low-power configuration is static (T1-LP03; MAS software-operation 7.1
// "Low Power mode"): AOU_CON0.TX_LP_MODE and TX_LP_MODE_THRESHOLD may change
// only while the DUT reports ACTIVATE_STATE_DISABLED, before the first
// activation or between activation sessions. A change on a link that is
// activating, ENABLED or deactivating can land in the middle of a TX flit,
// which the DUT need not preserve; such a write is illegal stimulus, not a DUT
// failure. The checker takes every APB write the monitor publishes, whatever
// sequence issued it, keeps the value the two fields were last written with,
// and reports a write that changes either while the DUT is not DISABLED. A
// write that leaves both fields alone (another AOU_CON0 field, or the same
// value again) is not a change. A core reset returns the fields to their reset
// values; reset_flush() resets the record the same way. A write that sets
// AOU_SW_RESET is the software reset request, not a configuration change: the
// reset returns every SFR, the LP fields included, to its reset value (MAS
// 7.3.6), so whatever LP values the write carries (the mirror's) never land and
// the record goes back to the reset values. The DUT's activation state is
// judged from its status outputs as last sampled, not from aou_t1_status's
// view, which reset_flush() clears until its next sample: a reset request
// write can complete in the core cycle right after the flush, while the DUT
// still reports DISABLED.
// Continuous transmission (T1-LP01; MAS software-operation 7.1 "Low Power
// mode": with TX_LP_MODE=0 the DUT launches a flit at every FDI opportunity,
// empty when it has nothing to send). From each entry into ENABLED to its end
// (or to the end of the test), with TX_LP_MODE=0 in effect, no clock in which
// the Adapter would take a beat (Active, pl_trdy high, no stall handshake) may
// pass without one, whatever the pl_trdy policy, with or without traffic. A
// visit cut short by a core reset is not judged.
// Cost: one comparison per visit to ENABLED; the FDI monitor keeps the counts.
// Coverage (plan 21.7): env.cg_lp_switch, at each activation after the first
// since the last core reset, how the setting in effect changed since the
// previous activation (aou_t1_lp_cfg_fc_bins.svh). The setting in effect is
// the last written, else the reset value; the activation is the DUT's
// ACTIVATE_STATE_ENABLED rising, as aou_t1_status reports it.
// Coverage (plan 21.1, 21.3-21.5): env.cg_lp_thr, the setting the low-power
// test's idle-flit check judged, reported through judged() (bins in
// aou_t1_lp_cfg_fc_bins.svh): which thresholds were judged, relative to the
// flit time of the active FDI. The FDI stall coverage (l1.cg_fdi_stall) takes
// the mode in effect from this checker too.
class aou_t1_lp_cfg_chk extends uvm_component;
  `uvm_component_utils(aou_t1_lp_cfg_chk)

  uvm_analysis_imp #(aou_apb_item, aou_t1_lp_cfg_chk) apb_imp;

  aou_core      rm;
  aou_t1_status status;
  ucie_fdi_monitor fdi_mon;  // of the active PHY
  aou_fdi_cov   fdi_cov;     // null: the FDI collects no coverage
  int unsigned  n_changes;   // legal changes seen (DISABLED)
  int unsigned  reports;

  protected bit          cont;          // in ENABLED with TX_LP_MODE=0
  protected int unsigned cont_ready;    // the FDI monitor's counts at its start
  protected int unsigned cont_unused;

  protected bit            have_last;
  protected uvm_reg_data_t last_mode;
  protected uvm_reg_data_t last_thr;
  // The setting at the previous activation since the last core reset.
  protected bit            have_act;
  protected uvm_reg_data_t act_mode;
  protected uvm_reg_data_t act_thr;

  protected int cv_switch;
  covergroup cg_lp_switch;
    cp_switch: coverpoint cv_switch {
      `AOU_T1_LP_FC_SWITCH(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_switch;
  protected int cv_thr;
  covergroup cg_lp_thr;
    cp_thr: coverpoint cv_thr {
      `AOU_T1_LP_FC_THR(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_thr;

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    apb_imp = new("apb_imp", this);
    cg_lp_switch = new();
    cg_lp_thr = new();
    db = aou_fc_db::get();
    fc_switch = db.group("env.cg_lp_switch", fresh);
    if (fresh) begin
      p = fc_switch.cp("cp_switch"); `AOU_T1_LP_FC_SWITCH(AOU_FC_REG)
      fc_switch.plan("21.7", "cp_switch", "on_to_off|off_to_on|thr_changed");
    end
    fc_thr = db.group("env.cg_lp_thr", fresh);
    if (fresh) begin
      p = fc_thr.cp("cp_thr"); `AOU_T1_LP_FC_THR(AOU_FC_REG)
      fc_thr.plan("21.1", "cp_thr", "off");
      fc_thr.plan("21.4", "cp_thr", "gated");
      fc_thr.plan("21.3", "cp_thr", "below_flit|mid|max");
      fc_thr.plan("21.5", "cp_thr", "below_flit|mid|max");
    end
  endfunction

  // The low-power test judged its idle window with TX_LP_MODE `mode` and
  // threshold `thr` in effect, on an FDI that takes `flit_cyc` cycles a flit.
  function void judged(int unsigned mode, int unsigned thr, int unsigned flit_cyc);
    cv_thr = mode == 0 ? 0 : thr == 0 ? 1 : thr < flit_cyc ? 2 : thr < 255 ? 3 : 4;
    cg_lp_thr.sample();
    fc_thr.sample(cv_thr);
  endfunction

  function void reset_flush();
    cont = 1'b0;
    have_last = 1'b0;
    have_act = 1'b0;
    note_mode();
  endfunction

  protected function void note_mode();
    if (fdi_cov == null) return;
    fdi_cov.lp_mode = have_last ? last_mode != 0 : rm.aou_con0.tx_lp_mode.get_reset() != 0;
  endfunction

  // At each activation: the setting in effect against the previous
  // activation's.
  task run_phase(uvm_phase phase);
    int unsigned n_en = 0;
    if (status == null || rm == null) return;
    forever begin
      status.state_ev.wait_trigger();
      check_continuous();
      if (status.n_enabled != n_en) begin
        sample_switch();
        if (status.enabled) start_continuous();
      end
      n_en = status.n_enabled;
    end
  endtask

  protected function void start_continuous();
    uvm_reg_data_t mode = have_last ? last_mode : rm.aou_con0.tx_lp_mode.get_reset();
    if (mode != 0 || fdi_mon == null) return;
    cont = 1'b1;
    cont_ready = fdi_mon.n_tx_ready;
    cont_unused = fdi_mon.n_tx_unused;
  endfunction

  // T1-LP01 for the visit to ENABLED that ends here.
  protected function void check_continuous();
    int unsigned ready, unused;
    if (!cont) return;
    cont = 1'b0;
    ready = fdi_mon.n_tx_ready - cont_ready;
    unused = fdi_mon.n_tx_unused - cont_unused;
    if (ready == 0) return;
    aou_rule_log::check("T1-LP01", get_type_name());
    `uvm_info(get_type_name(), $sformatf(
              "TX_LP_MODE=0: %0d of %0d Adapter-ready clocks unused", unused, ready), UVM_LOW)
    if (unused == 0) return;
    reports++;
    aou_rule_log::fire("T1-LP01", get_type_name());
    `uvm_error(get_type_name(), $sformatf(
        {"T1-LP01: with TX_LP_MODE=0 the DUT presented no beat in %0d of the %0d clocks in ",
         "ENABLED in which the Adapter would have taken one; it must send a flit at every ",
         "opportunity (MAS software-operation 7.1)"}, unused, ready))
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    check_continuous();
  endfunction

  protected function void sample_switch();
    uvm_reg_data_t mode = have_last ? last_mode : rm.aou_con0.tx_lp_mode.get_reset();
    uvm_reg_data_t thr = have_last ? last_thr : rm.aou_con0.tx_lp_mode_threshold.get_reset();
    if (have_act) begin
      cv_switch = (act_mode != 0 && mode == 0) ? 1 :
                  (act_mode == 0 && mode != 0) ? 2 :
                  (mode != 0 && thr != act_thr) ? 3 : 0;
      cg_lp_switch.sample();
      fc_switch.sample(cv_switch);
    end
    have_act = 1'b1;
    act_mode = mode;
    act_thr = thr;
  endfunction

  protected function uvm_reg_data_t field_of(uvm_reg_field f, uvm_reg_data_t v);
    return (v >> f.get_lsb_pos()) & ((uvm_reg_data_t'(1) << f.get_n_bits()) - 1);
  endfunction

  function void write(aou_apb_item it);
    uvm_reg_data_t mode, thr;
    if (rm == null || status == null || it.dir != AOU_APB_WRITE) return;
    if (uvm_reg_addr_t'(it.addr) != rm.aou_con0.get_address()) return;
    if (field_of(rm.aou_con0.aou_sw_reset, uvm_reg_data_t'(it.data)) != 0) begin
      have_last = 1'b0;
      note_mode();
      return;
    end
    mode = field_of(rm.aou_con0.tx_lp_mode, uvm_reg_data_t'(it.data));
    thr  = field_of(rm.aou_con0.tx_lp_mode_threshold, uvm_reg_data_t'(it.data));
    if (!have_last) begin
      // Reset values until the first write after a reset.
      last_mode = rm.aou_con0.tx_lp_mode.get_reset();
      last_thr  = rm.aou_con0.tx_lp_mode_threshold.get_reset();
      have_last = 1'b1;
    end
    if (mode != last_mode || thr != last_thr) begin
      aou_rule_log::check("T1-LP03", get_type_name());
      if (status.vif.mon_cb.act_st_disabled === 1'b1) begin
        n_changes++;
      end else begin
        string st = status.vif.mon_cb.act_st_enabled === 1'b1 ? "ENABLED" :
                                                                 "activating or deactivating";
        reports++;
        aou_rule_log::fire("T1-LP03", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
            {"T1-LP03: AOU_CON0.TX_LP_MODE/THRESHOLD written %0d/%0d (was %0d/%0d) at %0t ",
             "while the DUT is not DISABLED (%s); TX low-power mode is static configuration ",
             "(MAS software-operation 7.1)"}, mode, thr, last_mode, last_thr, it.t_end, st))
      end
    end
    last_mode = mode;
    last_thr  = thr;
    note_mode();
  endfunction

  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    `uvm_info(get_type_name(), $sformatf(
              "%0d LP-mode configuration changes while DISABLED, %0d reports", n_changes, reports),
              UVM_LOW)
  endfunction
endclass
