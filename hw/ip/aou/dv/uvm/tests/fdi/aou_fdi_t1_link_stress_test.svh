// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The bringup test with random Adapter-initiated link events
// (Retrain, L1, LinkError, LinkReset, clk_req wake, a Retrain that ends in
// LinkError, LinkReset or Disabled, and a LinkReset or Disabled that escalates
// to LinkError) with flits between them, a random pl_trdy policy per PHY and
// random stand-alone stalls (2%). The plusargs +fdi_trdy, +fdi_stall_pct and
// the other +fdi_stall_* knobs (aou_t1_env_cfg::fdi_plusargs) replace those
// defaults. The events run before the AoU activation, with the core
// DISABLED, since L1 is entered only from DISABLED (MAS 7.3.6). pl_clk_req is
// held through bringup so the DUT leaves WAIT_PRESENCE on it after the
// Adapter's restart from LinkError/LinkReset.
class aou_fdi_t1_link_stress_test extends aou_fdi_t1_bringup_test;
  `uvm_component_utils(aou_fdi_t1_link_stress_test)

  int unsigned n_events = 10;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    super.configure();
    env.lsm_cfg.clk_req_hold_bringup = 1'b1;
    foreach (env.fdi_cfg[p]) begin
      env.fdi_cfg[p].trdy_policy = ucie_fdi_trdy_e'($urandom_range(3));
      env.fdi_cfg[p].stall_pct = 2;
      aou_t1_env_cfg::fdi_plusargs(env.fdi_cfg[p]);
      `uvm_info(get_type_name(), env.fdi_cfg[p].convert2string(), UVM_LOW)
    end
  endfunction

  task pre_activate();
    for (int unsigned i = 0; i < n_events; i++) begin
      ucie_lsm_event_seq ev;
      case ($urandom_range(6))
        0: ev = ucie_lsm_event_seq::of(LSM_EV_RETRAIN);
        1: ev = ucie_lsm_event_seq::of(LSM_EV_L1_ENTRY);  // and its end, l1_cycle()
        2: ev = ucie_lsm_event_seq::of(LSM_EV_LINKERROR);
        3: ev = ucie_lsm_event_seq::of(LSM_EV_LINK_RESET);
        4: ev = ucie_lsm_event_seq::of(LSM_EV_CLK_WAKE);
        5: begin
          ucie_lsm_state_e ends[3] = '{LSM_LINKERROR, LSM_LINKRESET, LSM_DISABLED};
          ev = ucie_lsm_event_seq::of(LSM_EV_RETRAIN);
          ev.ev_to = ends[$urandom_range(2)];
        end
        default: begin
          ev = ucie_lsm_event_seq::of(($urandom_range(1) != 0) ? LSM_EV_DISABLED :
                                                                 LSM_EV_LINK_RESET);
          ev.ev_to = LSM_LINKERROR;
        end
      endcase
      `uvm_info(get_type_name(), $sformatf("event %0d: %s%s", i, ev.ev_kind.name(),
                ev.ev_to == LSM_UNKNOWN ? "" : {" ending in ", ev.ev_to.name()}), UVM_LOW)
      fork
        if (ev.ev_kind == LSM_EV_L1_ENTRY) l1_cycle();
        else ev.start(env.lsm.sqr);
        send_flits($urandom_range(6, 1), 40);
      join
      wait_link_up(ev.ev_kind.name());
    end
  endtask
endclass
