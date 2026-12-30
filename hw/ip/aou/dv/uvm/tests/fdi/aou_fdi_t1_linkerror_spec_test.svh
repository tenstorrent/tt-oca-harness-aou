// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The bringup test with UCIe state encodings and a LinkError the protocol
// layer raises itself (I_SW_LINKERROR_INJECT). UCIe r3.0 Table 10-3: the
// protocol layer signals it on lp_linkerror, and the Adapter takes the link
// to LinkError, then Reset, once it sees it. The bringup model checks the
// raise and hold on the DUT's O_LP_LINKERROR (FDI-M07); the Adapter then
// takes the link down, which brings the DUT back. Then the same request
// while the Adapter holds the link in Retrain: LinkError may follow any state
// (UCIe r3.0 Figure 10-19), so the Adapter answers it there too, and the DUT
// must raise and hold lp_linkerror as in Active. Last, the request as the
// Adapter leaves Active for LinkReset or Disabled, at a random clock:
// lp_linkerror may then be high under a status in which the Adapter may gate
// its clocks, and lp_wake_req must be high with it (UCIe r3.0 §10.2.3.1;
// FDI-R16, FDI-M02).
// Before the activation, with the core DISABLED, the request is held through
// an L1 and the DUT's way out of it, up to its Active request: the DUT ignores
// it there (integration guide, "Supported State Transitions"), so the link
// returns to Active with lp_linkerror low, which the bringup model checks.
class aou_fdi_t1_linkerror_spec_test extends aou_fdi_t1_bringup_test;
  `uvm_component_utils(aou_fdi_t1_linkerror_spec_test)

  int unsigned linkerror_wait = 200;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    super.configure();
    env.lsm_cfg.req_timeout = 2000;
    // A run takes some 10 us; a DUT that takes the request in L1 leaves the link
    // down, and the flits after it would wait for ever.
    uvm_top.set_timeout(1ms, 1);
    // L1 ends on the handshake that shows pl_phyinl1, so that comes late here
    // (UCIe gives no bound) and L1 lasts long enough for the request to meet it.
    env.lsm_cfg.phyinl_lag_max = 200;
  endfunction

  task pre_activate();
    ucie_lsm_event_seq l1_entry = ucie_lsm_event_seq::of(LSM_EV_L1_ENTRY, "l1_entry");
    aou_l1_exit_seq    l1_exit = aou_l1_exit_seq::type_id::create("l1_exit");
    fork
      begin
        l1_entry.start(env.lsm.sqr);
        l1_exit.drv = env.lsm.drv;
        l1_exit.stay = $urandom_range(60, 10);
        l1_exit.start(env.lsm.sqr);
      end
      inject_in_l1();
    join
    wait_link_up("L1 with I_SW_LINKERROR_INJECT");
    send_flits(4, 50);
  endtask

  // I_SW_LINKERROR_INJECT from the DUT's first clocks in L1 until it requests
  // Active. The Adapter answers that request a clock later at the earliest, so
  // the pin is low again when the DUT is back in ACTIVE, where it would count.
  local task inject_in_l1();
    bit ok;
    logic [3:0] l1 = sts_code(LSM_L1, ok);
    logic [3:0] act = req_code(LSM_REQ_ACTIVE);
    int unsigned n = 0;
    while (brg_vif.mon_cb.fdi_fsm_state !== l1 && n++ < link_timeout) @(lsm_vif.mon_cb);
    `uvm_info(get_type_name(), "I_SW_LINKERROR_INJECT high from L1 to the Active request", UVM_LOW)
    env.fdi_layer.set_sw(LSM_SW_LINKERROR, 1'b1);
    do @(lsm_vif.mon_cb); while (lsm_vif.mon_cb.lp_state_req !== act && n++ < link_timeout);
    env.fdi_layer.set_sw(LSM_SW_LINKERROR, 1'b0);
  endtask

  task link_events();
    ucie_lsm_event_seq le = ucie_lsm_event_seq::of(LSM_EV_LINKERROR, "linkerror");
    int unsigned n = 0;
    `uvm_info(get_type_name(), "pulsing I_SW_LINKERROR_INJECT", UVM_LOW)
    env.fdi_layer.pulse_sw(LSM_SW_LINKERROR, 2);
    while (lsm_vif.mon_cb.lp_linkerror !== 1'b1 && n < linkerror_wait) begin
      @(lsm_vif.mon_cb);
      n++;
    end
    if (lsm_vif.mon_cb.lp_linkerror === 1'b1)
      `uvm_info(get_type_name(), $sformatf("lp_linkerror after %0d cycles", n), UVM_LOW)
    // The re-bringup must not wait for I_SW_ACTIVATE_START.
    env.lsm_cfg.clk_req_hold_bringup = 1'b1;
    le.start(env.lsm.sqr);
    wait_link_up("LinkError recovery");
    send_flits(2, 25);
    linkerror_in_retrain();
    linkerror_meets_linkdown(LSM_EV_LINK_RESET);
    linkerror_meets_linkdown(LSM_EV_DISABLED);
  endtask

  // A Retrain held long enough for the request to land inside it; the
  // Adapter answers lp_linkerror there and trains again afterwards.
  local task linkerror_in_retrain();
    ucie_lsm_event_seq rt = ucie_lsm_event_seq::of(LSM_EV_RETRAIN, "retrain");
    int unsigned n = 0;
    rt.ev_cycles = 400;
    fork
      rt.start(env.lsm.sqr);
      begin
        while (env.lsm.drv.state != LSM_RETRAIN && n++ < link_timeout) @(lsm_vif.mon_cb);
        repeat ($urandom_range(100, 5)) @(lsm_vif.mon_cb);
        `uvm_info(get_type_name(), "pulsing I_SW_LINKERROR_INJECT in Retrain", UVM_LOW)
        env.fdi_layer.pulse_sw(LSM_SW_LINKERROR, 2);
      end
    join
    wait_link_up("LinkError in Retrain recovery");
  endtask

  // The Adapter reports the link-down about five clocks after it stops the
  // mainband; the request lands in one of the clocks before that report, or
  // with it.
  local task linkerror_meets_linkdown(ucie_lsm_ev_e kind);
    ucie_lsm_event_seq down = ucie_lsm_event_seq::of(kind, "linkdown");
    int unsigned n = 0;
    fork
      down.start(env.lsm.sqr);
      begin
        while (env.lsm.drv.link_active && n++ < link_timeout) @(lsm_vif.mon_cb);
        repeat ($urandom_range(3)) @(lsm_vif.mon_cb);
        `uvm_info(get_type_name(), {"pulsing I_SW_LINKERROR_INJECT on ", kind.name()}, UVM_LOW)
        env.fdi_layer.pulse_sw(LSM_SW_LINKERROR, 1);
      end
    join
    wait_link_up({"LinkError on ", kind.name(), " recovery"});
  endtask
endclass
