// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Repeated activation and deactivation with traffic in between (port of
// ucie_axi_fdi_aou_flits_test, extended). Each loop activates from the DUT,
// the remote die or both (randomized order and gap, simultaneous included),
// carries traffic, and deactivates from either side, either idle or with
// transactions still in flight (MAS §7.3.6: requests the deactivation caught
// are answered after a re-activation).
// The AOU_INIT status bits are read back at every step.
// Knobs: +loops +who=apb|remote|both|rand +order=dut|remote|simul|rand
// +deact_who=... +busy=0|1 (-1 random)
// +T1_TXN=<per RP and direction>.
// +late_reqs=1 (plan 2.15; AoU v0.8 8.4, MAS 7.3.1): the DUT sends its
// DeactivateReq first, and the remote die then sends requests that need more
// WriteReq, ReadReq and WriteData credit than it held at that point before it
// sends its own. A DUT that stops returning request credit at its DeactivateReq
// starves them: the traffic hangs (T1-V08) and the deactivation never ends.
// Forced deactivation (DEACTIVATE_FORCE) is
// elsewhere: aou_link_force_deact_vseq forces deactivations that would complete,
// and aou_deact_ctrl_vseq's +mode=force_stuck one that cannot.
// +early_act=1 (plan 1.11; MAS 7.3.2): every activation is software's
// ACTIVATE_START written while the FDI link is down (at power-on, then after
// an Adapter LinkReset). The register reads back 1 with the DUT still DISABLED
// until the link comes up (T1-L43); the activation must then start on its own
// (T1-V02/T1-V03), and the bit clears itself once ENABLED (T1-L09). The test
// keeps the Adapter from bringing the link up after reset. With +who=remote the
// remote die's ActivateReq waits for the link instead. With +ucie_rx_early it
// reaches the DUT while pl_state_sts still reads Reset, once the rx_active
// handshake is complete (UCIe r3.0 10.2.7 rule 3; plan 18.19), and is the only
// one the remote die sends: a DUT that drops it never activates (T1-V02).
class aou_link_act_deact_vseq extends aou_link_base_vseq;
  `uvm_object_utils(aou_link_act_deact_vseq)

  function new(string name = "aou_link_act_deact_vseq");
    super.new(name);
  endfunction

  task body();
    int unsigned loops = arg_range("loops", 3, 6);
    aou_t1_who_e who = who_of(arg_str("who", "rand"));
    aou_t1_order_e order = order_of(arg_str("order", "rand"));
    aou_t1_who_e deact_who = who_of(arg_str("deact_who", "rand"));
    int busy_arg = arg_int("busy", -1);
    bit early = 1'(arg_int("early_act", 0));
    int unsigned n = num_txns;
    int unsigned n_act0;
    if (early) env.rst.wait_released();
    else link_up();
    check_state(1'b0);
    if (arg_int("late_reqs", 0) != 0) begin
      late_reqs();
      return;
    end
    for (int unsigned i = 0; i < loops; i++) begin
      bit busy = (busy_arg >= 0) ? 1'(busy_arg) : 1'($urandom_range(1));
      `uvm_info(get_type_name(), $sformatf("loop %0d/%0d: busy=%0b", i + 1, loops, busy),
                UVM_LOW)
      if (early) begin
        bit ok;
        early_activate(who == AOU_T1_BY_REMOTE, ok);
        if (!ok) return;   // already reported; no traffic can pass
      end else begin
        sw_activate(who, order);
      end
      check_state(1'b1);
      n_act0 = env.sw_isr.n_act;
      if (busy) begin
        busy_deactivate(deact_who, n);
      end else begin
        traffic(AOU_T1_BOTH_DIRS, n);
        drain();
        sw_deactivate(deact_who);
      end
      redo_if_woken(n_act0);
      check_state(1'b0);
    end
    // A clean restart after the last deactivation, with credits advertised
    // afresh (the model checks the new initial CrdtGrant, AOU-R24).
    sw_activate(who, order);
    check_traffic(n);
  endtask

  // One deactivation the DUT starts, with the remote die's requests after the
  // DUT's DeactivateReq (+late_reqs=1), then a clean restart.
  task late_reqs();
    aou_l3_model m = env.l3.model;
    aou_cred_class_e cls[3] = '{AOU_CC_WREQ, AOU_CC_RREQ, AOU_CC_WDATA};
    int unsigned target[AOU_RP_MAX][3];
    int unsigned k = 0;
    bit [2:0] past = '0;
    sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    check_traffic(num_txns);
    env.sw_isr.wait_idle();
    cfg.l3_cfg.auto_deactivate = 1'b0;
    env.sw_isr.write_start(1'b0);
    wait_l3(AOU_LS_DEACTIVATE, cfg.act_timeout);
    if (!l3_ok) `uvm_error(get_type_name(), "T1-L13: no DeactivateReq from the DUT")
    // What the remote die has spent once it has used all it holds now.
    foreach (target[r, i]) target[r][i] = m.crd.tx_consumed[r][cls[i]] + m.crd.tx_cred[r][cls[i]];
    while (past != '1 && k++ < 10) begin
      traffic(AOU_T1_R2L, 60, aou_t1_traffic_cfg::named("short"));
      foreach (target[r, i]) if (m.crd.tx_consumed[r][cls[i]] > target[r][i]) past[i] = 1'b1;
    end
    if (past != '1)
      `uvm_error(get_type_name(), $sformatf(
          "stimulus: the remote die spent no more than the credit it held (classes %3b)", past))
    // Now its own DeactivateReq, and the deactivation completes.
    cfg.l3_cfg.auto_deactivate = 1'b1;
    m.lnk.request_deactivate();
    m.maybe_release_deact();
    m.kick();
    fork
      wait_l3(AOU_LS_DISABLED, cfg.act_timeout);
      env.status.wait_act_state(1'b0, cfg.act_timeout);
    join
    if (!l3_ok || !env.status.act_ok)
      `uvm_error(get_type_name(), $sformatf("T1-V04: not DISABLED (remote %s, DUT %0b)",
                                            m.lnk.state.name(), env.status.act_ok))
    check_state(1'b0);
    sw_activate();
    check_traffic(num_txns);
  endtask

  // ACTIVATE_START while the FDI link is down: held, nothing happens until the
  // Adapter brings the link up, then the DUT activates without further help.
  // remote: the remote die's ActivateReq waits for the link instead.
  // ok: both sides reached ENABLED.
  task early_activate(bit remote, output bit ok);
    aou_core rm = p_sequencer.regs;
    // A deactivation leaves the FDI link Active (only the AoU core returns to
    // DISABLED), so after the previous loop the Adapter takes the link down
    // with a LinkReset; at power-on it is still in Reset and nothing is needed.
    if (env.lsm.drv.state != LSM_RESET) begin
      bit keep = cfg.lsm_cfg.rebringup_after_down;
      cfg.lsm_cfg.rebringup_after_down = 1'b0;
      link_event(LSM_EV_LINK_RESET);
      cfg.lsm_cfg.rebringup_after_down = keep;
    end
    env.sw_isr.wait_idle();
    // Software programs the RP mapping and the drawn features before it sets
    // ACTIVATE_START, as activate() does; the link being down does not stop
    // APB writes.
    program_static_cfg();
    wait_cycles($urandom_range(200, 10));
    if (link_is_up())
      `uvm_error(get_type_name(), "T1-L43: FDI link still Active; the test needs it down")
    if (remote) begin
      `uvm_info(get_type_name(), "remote ActivateReq queued with the FDI link down", UVM_LOW)
      release_after_reset();
      env.l3.model.lnk.request_activate();
      env.l3.model.kick();
    end else begin
      `uvm_info(get_type_name(), "ACTIVATE_START with the FDI link down", UVM_LOW)
      dut_activate(AOU_T1_BY_APB);
      check_field(rm.aou_init.activate_start, 1, "T1-L43",
                  "set before link-up, held until ENABLED");
    end
    wait_cycles($urandom_range(2000, 50));
    check_field(rm.aou_init.activate_state_disabled, 1, "T1-L43", "no activation before link-up");
    link_event(LSM_EV_BRINGUP);
    env.l3.model.kick();
    fork
      wait_l3(AOU_LS_ENABLED, cfg.act_timeout);
      env.status.wait_act_state(1'b1, cfg.act_timeout);
    join
    if (!l3_ok)
      `uvm_error(get_type_name(), $sformatf(
          "T1-V02: remote (L3) not ENABLED after link-up with %s: %s",
          remote ? "its ActivateReq waiting" : "ACTIVATE_START set",
          env.l3.model.lnk.state.name()))
    if (!env.status.act_ok)
      `uvm_error(get_type_name(), $sformatf("T1-V03: DUT not ENABLED after link-up with %s",
                 remote ? "a remote ActivateReq waiting" : "ACTIVATE_START set"))
    ok = l3_ok && env.status.act_ok;
  endtask

  // Deactivates with traffic in flight both ways.
  task busy_deactivate(aou_t1_who_e who, int unsigned n);
    int unsigned k = 0;
    traffic_nb(AOU_T1_BOTH_DIRS, (n + 1) / 2, aou_t1_traffic_cfg::named("short"));
    wait_cycles($urandom_range(400, 20));
    sw_deactivate(who);
    while (pending() && k++ < 4) begin
      `uvm_info(get_type_name(), "transactions pending after deactivation: activating again",
                UVM_LOW)
      sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
      wait_traffic();
      drain();
      sw_deactivate(AOU_T1_BY_APB, 1'b0);
    end
    if (pending())
      `uvm_error(get_type_name(), "T1-L07: transactions still pending after 4 re-activations")
  endtask

  // MAS 7.3.5: INT_ACTIVATE_START rises in DISABLED while AOU_INIT.SLV_TR_COMPLETE is 0,
  // which includes a response already received and still waiting for a slow local
  // manager to take it. Software (aou_t1_sw_isr) then re-activates, so the DUT can be
  // ENABLED again by the time the test reads AOU_INIT. When that happened, let the
  // service finish and deactivate once more before checking the DISABLED state.
  task redo_if_woken(int unsigned n_act0);
    int unsigned k = 0;
    wait_cycles(8);   // the interrupt rises with DISABLED; let the ISR see it
    while (env.sw_isr.n_act != n_act0 && k++ < 4) begin
      n_act0 = env.sw_isr.n_act;
      `uvm_info(get_type_name(), "INT_ACTIVATE_START after the deactivation: deactivating again",
                UVM_LOW)
      env.sw_isr.wait_idle();
      if (!env.status.disabled) sw_deactivate(AOU_T1_BY_APB, 1'b0);
    end
  endtask

  function bit pending();
    string why;
    return n_traffic != 0 || env.outstanding(why) != 0;
  endfunction

  // AOU_INIT after activation (en=1) or deactivation (en=0): the state bits,
  // the self-cleared start bits (RDL), and bus-clean status once disabled.
  task check_state(bit en);
    aou_core rm = p_sequencer.regs;
    check_field(rm.aou_init.activate_state_enabled, uvm_reg_data_t'(en), "T1-L08",
                "activation state");
    check_field(rm.aou_init.activate_state_disabled, uvm_reg_data_t'(!en), "T1-L08",
                "activation state");
    check_field(rm.aou_init.activate_start, 0, "T1-L09", "self-clears when enabled");
    check_field(rm.aou_init.deactivate_start, 0, "T1-L09", "self-clears when disabled");
    if (!en) begin
      check_field(rm.aou_init.mst_tr_complete, 1, "T1-L10", "nothing pending once disabled");
      check_field(rm.aou_init.slv_tr_complete, 1, "T1-L10", "nothing pending once disabled");
    end
  endtask
endclass
