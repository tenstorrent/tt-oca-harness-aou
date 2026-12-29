// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Adapter-initiated FDI link events while AoU is ENABLED and traffic runs.
// The expectations follow MAS 7.3.6 and 7.3.7:
//   retrain, clk_wake  transparent: AoU stays ENABLED, no interrupt, every
//                      transaction completes with correct data;
//   l1                 software deactivates first (MAS §7.3.6), the adapter
//                      enters L1, L1 ends (clk_req wake, Retrain, Active),
//                      and the link activates again. In +early_down_pct=N
//                      percent of these cycles (default 25), with AoU
//                      deactivated all the same, the remote die instead takes
//                      the link down just as it enters PM or comes up, half
//                      of each: the Adapter reports LinkReset or Disabled in
//                      the first clock of L1 (the model's own L1 entry, which
//                      UCIe r3.0 does not define without a Protocol Layer
//                      request), or, not an L1 cycle at all, it takes the
//                      link down through LinkReset and reports LinkReset or
//                      Disabled in the clock after pl_inband_pres rises as it
//                      trains again; either under a pl_clk_req held from
//                      before (UCIe r3.0 §10.2.3.2 rule 7, §10.3.3.1 rules 2
//                      and 3, §10.3.3.8). Both dies are DISABLED, so no
//                      system reset is due: the Adapter trains the link again
//                      and software activates;
//   linkerror,         the link is lost mid-traffic; INT_REQ_LINKRESET may
//   link_reset,        rise; software resets AOU_CORE while the link is down,
//   inband_drop,       brings it up and activates again. In-flight
//   disabled           transactions are aborted by the reset; all later
//                      traffic must complete. Disabled is Adapter-initiated.
//                      The remote die holds its responses before the first
//                      loss and every second one after it, but before none
//                      with +ucie_le_mid_flit_pct, which needs flits moving;
//   sw_disable         software deactivates AoU (the FDI link stays Active:
//                      the bringup model holds BRG_ACTIVE) and then disables
//                      the link on the UCIe controller (Adapter Disabled).
//                      Local traffic queued while the link is down raises
//                      INT_ACTIVATE_START; the DUT must request nothing of
//                      the link until software restarts it (the model's NOP
//                      in LINKDOWN and RESET), and the activation then runs
//                      on the interrupt once the link is up.
//                      With +cut_late_grant=1 (and +l3_late_adv_hold=N) the
//                      remote die's late request credit, sent after its
//                      DeactivateReq, goes in a CrdtGrant at G47 whose
//                      continuation in G0 of the next flit is never sent: the
//                      Disabled drops the half message, and the DUT must
//                      decode the next link from G0 with no AOU_SW_RESET in
//                      between (MAS "Link down with AoU DISABLED").
//   l1_act             software deactivates, the adapter enters L1, and
//                      software writes ACTIVATE_START while the link is in
//                      L1: the write wakes nothing (FDI-M01, FDI-M02) and
//                      raises no INT_ACTIVATE_START, the handshake starts and
//                      its ActivateReq waits; the end of L1 (clk_req, Retrain,
//                      Active) lets the activation complete (T1-L50).
//   retrain_act        software deactivates and writes ACTIVATE_START while
//                      the Adapter holds the link in Retrain: no
//                      INT_ACTIVATE_START, and the handshake completes once
//                      the link is Active again (T1-L50).
//   l1_traffic         software deactivates (ACTIVATE_START clear), the
//                      adapter enters L1, and local AXI traffic arrives: its
//                      INT_ACTIVATE_START is an activation request in L1, so
//                      the DUT wakes the link itself (lp_wake_req; UCIe r3.0
//                      10.2.9, integrator guide 6.6), the Adapter answers with
//                      Retrain and Active, and the activation runs on the
//                      interrupt; the traffic then completes.
// Without traffic L1 lasts until a pl_clk_req: the Adapter's PM exit, or the one
// that shows pl_phyinl1, on which the DUT leaves L1 by itself (aou_l1_exit_seq).
// So that both come up, after short and long stays, and the write and the
// traffic above mostly find the link in L1, pl_phyinl1 follows L1 by up to 400
// clocks here (UCIe gives no bound); +ucie_phyinl_lag_max=N sets another limit.
// A link loss with AoU in use (linkerror, link_reset, inband_drop, disabled)
// raises INT_FDI_LINK_DOWN once and the DUT disables itself (T1-L48/L49,
// aou_base_test_seq); with +link_down_mask=1 the pin stays low and the
// sticky bit is checked instead.
// +event_at=activate|deactivate times the event to the activation handshake
// instead: it fires as the remote die's link state enters ACTIVATE (software
// has deactivated, then activates) or DEACTIVATE (software deactivates), not
// after a drawn delay, so the handshake is under way when the link changes.
// It applies to retrain and the link losses (linkerror, link_reset,
// inband_drop, disabled; rand picks among retrain and the first three). An
// event that does not take the link from Active in that state is an error.
//   retrain            transparent (MAS 7.3.7): the handshake completes once
//                      the link is Active again, and a deactivated link is
//                      activated again for the next event;
//   a link loss        the handshake is lost with the link: software resets,
//                      brings the link up and activates as above (MAS 7.3.6).
// Knobs: +event=retrain|clk_wake|l1|linkerror|link_reset|inband_drop|disabled|
// sw_disable|l1_act|retrain_act|l1_traffic|loss|rand (loss: each of the four link
// losses once, in a drawn order, over the default 4 loops; rand never picks
// disabled, sw_disable, l1_act, retrain_act or l1_traffic) +event_at
// +link_down_mask +loops +early_down_pct +cut_late_grant +T1_TXN.
class aou_link_event_vseq extends aou_link_base_vseq;
  `uvm_object_utils(aou_link_event_vseq)

  int unsigned n_down;
  int unsigned early_down_pct;

  function new(string name = "aou_link_event_vseq");
    super.new(name);
  endfunction

  task body();
    string evs[6] = '{"retrain", "clk_wake", "l1", "linkerror", "link_reset", "inband_drop"};
    string losses[4] = '{"linkerror", "link_reset", "inband_drop", "disabled"};
    string arg = arg_str("event", "rand");
    int unsigned loops = (arg == "loss") ? arg_int("loops", 4) : arg_range("loops", 2, 4);
    string at = arg_str("event_at", "");
    aou_link_state_e at_st = AOU_LS_ENABLED;
    int unsigned lag;
    early_down_pct = arg_int("early_down_pct", 25);
    if (!ucie_fdi_pkg::plusarg_int("ucie_phyinl_lag_max", env.lsm.get_full_name(), lag))
      cfg.lsm_cfg.phyinl_lag_max = 400;
    case (at)
      "": ;
      "activate": at_st = AOU_LS_ACTIVATE;
      "deactivate": at_st = AOU_LS_DEACTIVATE;
      default: `uvm_fatal(get_type_name(), {"unknown +event_at=", at})
    endcase
    link_up();
    if (arg_int("link_down_mask", 0) != 0) begin
      aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("f");
      f.mask_fdi_link_down = 1;
      link_down_masked = 1'b1;
      program_cfg(f);
    end
    sw_activate();
    if (arg == "loss") losses.shuffle();
    for (int unsigned i = 0; i < loops; i++) begin
      string ev = arg;
      if (arg == "loss") ev = losses[i % 4];
      else if (arg == "rand" && at == "") ev = evs[$urandom_range(5)];
      // At a handshake rand picks retrain or a link loss (evs[0], evs[3..5]).
      else if (arg == "rand") ev = evs[pick_at_handshake()];
      `uvm_info(get_type_name(), $sformatf("event %0d/%0d: %s%s", i + 1, loops, ev,
                                           at == "" ? "" : {" at ", at}), UVM_LOW)
      if (at != "") begin
        case (ev)
          "retrain": retrain_at(at_st);
          "linkerror": down_at(at_st, LSM_EV_LINKERROR, 1'b0);
          "link_reset": down_at(at_st, LSM_EV_LINK_RESET, 1'b0);
          "inband_drop": down_at(at_st, LSM_EV_LINK_RESET, 1'b1);
          "disabled": down_at(at_st, LSM_EV_DISABLED, 1'b0);
          default: `uvm_fatal(get_type_name(), {"+event_at does not apply to ", ev})
        endcase
        continue;
      end
      case (ev)
        "retrain", "clk_wake": transparent(ev == "retrain" ? LSM_EV_RETRAIN : LSM_EV_CLK_WAKE);
        "l1": l1_cycle();
        "linkerror": link_down(LSM_EV_LINKERROR, 1'b0);
        "link_reset": link_down(LSM_EV_LINK_RESET, 1'b0);
        "inband_drop": link_down(LSM_EV_LINK_RESET, 1'b1);
        "disabled": link_down(LSM_EV_DISABLED, 1'b0);
        "sw_disable": sw_disable();
        "l1_act": l1_act();
        "retrain_act": retrain_act();
        "l1_traffic": l1_traffic();
        default: `uvm_fatal(get_type_name(), {"unknown link event ", ev})
      endcase
    end
    check_traffic(num_txns);
    sw_deactivate();
  endtask

  local function int unsigned pick_at_handshake();
    int unsigned k = $urandom_range(3);
    return k == 0 ? 0 : k + 2;
  endfunction

  task transparent(ucie_lsm_ev_e ev);
    traffic_nb(AOU_T1_BOTH_DIRS, num_txns);
    wait_cycles($urandom_range(500, 20));
    link_event(ev);
    wait_traffic();
    drain();
    check_field(p_sequencer.regs.aou_init.activate_state_enabled, 1, "T1-L19",
                {ev.name(), " is transparent to AoU (MAS 7.3.7)"});
  endtask

  task l1_cycle();
    check_traffic(num_txns);
    sw_deactivate();
    if ($urandom_range(99) < early_down_pct) begin
      early_down();
    end else begin
      link_event(LSM_EV_L1_ENTRY);
      l1_exit($urandom_range(400, 20));
    end
    sw_activate();
  endtask

  // LinkReset or Disabled in the first clock of L1, or of the DUT's wait for
  // a trigger after pl_inband_pres rises (ucie_lsm_driver::do_abort, early),
  // then the Adapter's bringup, or software's when it does not bring the
  // link up itself.
  task early_down();
    ucie_lsm_event_seq s = ucie_lsm_event_seq::type_id::create("early_down");
    string where = "the wait for a trigger";
    s.ev_at = LSM_AB_WAKE;
    s.ev_early = 1'b1;
    s.ev_in_l1 = 1'($urandom_range(1));
    s.ev_to = ($urandom_range(1) != 0) ? LSM_DISABLED : LSM_LINKRESET;
    if (s.ev_in_l1) where = "L1";
    `uvm_info(get_type_name(), $sformatf("%s in the first clock of %s", s.ev_to.name(), where),
              UVM_LOW)
    link_event(LSM_EV_ABORT, 0, s);
    if (!link_is_up()) link_event(LSM_EV_BRINGUP);
  endtask

  task sw_disable();
    bit keep = cfg.lsm_cfg.rebringup_after_down;
    bit cut = arg_int("cut_late_grant", 0) != 0;
    check_traffic(num_txns);
    cfg.l3_cfg.cut_late_grant = cut;
    sw_deactivate(AOU_T1_BY_APB);
    if (!link_is_up())
      `uvm_error(get_type_name(), "T1-L04: the FDI link left Active on an AoU deactivation")
    // The cut grant's first half reaches the DUT's RX before the link goes.
    if (cut) begin
      wait (!env.pump.busy);
      wait_cycles(50);
    end
    // Software's Link Disable on the UCIe controller. Both dies are cleanly
    // DISABLED, so no system reset is due (D18) and the Adapter alone brings
    // the link back, after its software restart delay.
    cfg.lsm_cfg.rebringup_after_down = 1'b0;
    link_event(LSM_EV_DISABLED);
    cfg.lsm_cfg.rebringup_after_down = keep;
    cfg.l3_cfg.cut_late_grant = 1'b0;
    traffic_nb(AOU_T1_L2R, num_txns);
    wait_cycles($urandom_range(200, 20));
    link_event(LSM_EV_BRINGUP);
    fork
      wait_l3(AOU_LS_ENABLED, cfg.act_timeout);
      env.status.wait_act_state(1'b1, cfg.act_timeout);
    join
    if (!l3_ok || !env.status.act_ok)
      `uvm_error(get_type_name(), "T1-L04: not ENABLED again after the link restart")
    wait_traffic();
    drain();
  endtask

  // Waits for ENABLED on both sides after an ACTIVATE_START written with
  // the link in L1 or Retrain (T1-L50). ia0 is the number of INT_ACTIVATE_START
  // rises from before the write: with ACTIVATE_START set the interrupt must not
  // rise (MAS 7.3.2), and in L1 it would wake the link. Counting rises also sees
  // one that came before the write returned or that lasted a single clock.
  task wait_enabled(string how, int unsigned ia0);
    env.l3.model.kick();
    fork
      wait_l3(AOU_LS_ENABLED, cfg.act_timeout);
      env.status.wait_act_state(1'b1, cfg.act_timeout);
    join
    if (!l3_ok || !env.status.act_ok)
      `uvm_error(get_type_name(), {"T1-L50: not ENABLED after ACTIVATE_START ", how})
    if (!link_is_up())
      `uvm_error(get_type_name(), {"T1-L50: FDI link not Active after ACTIVATE_START ", how})
    if (irq_rises("INT_ACTIVATE_START") != ia0)
      `uvm_error(get_type_name(), {"T1-L50: INT_ACTIVATE_START rose after ACTIVATE_START ", how})
  endtask

  // ACTIVATE_START written with the link in L1. Writing it does not wake the
  // link (the bring-up controller wakes on pl_clk_req, I_SW_ACTIVATE_START or
  // INT_ACTIVATE_START, and the write clears the latter's condition), so the
  // handshake starts at once (I_INT_FSM_IN_ACTIVE is 1), the ActivateReq waits
  // in the TX path, and the activation completes once L1 has ended. A DUT that
  // wakes the link on the write alone fails the bring-up model (FDI-M01,
  // FDI-M02). The model takes INT_ACTIVATE_START as a wake cause, so a DUT that
  // raises it on the write is caught by wait_enabled() instead.
  task l1_act();
    int unsigned n, ia0;
    check_traffic(num_txns);
    sw_deactivate();
    link_event(LSM_EV_L1_ENTRY);
    wait_cycles($urandom_range(100, 20));
    `uvm_info(get_type_name(), {"ACTIVATE_START with the link in ", env.lsm.drv.state.name()},
              UVM_LOW)
    ia0 = irq_rises("INT_ACTIVATE_START");
    dut_activate(AOU_T1_BY_APB);
    n = $urandom_range(400, 50);
    while (env.lsm.drv.state == LSM_L1 && n != 0) begin
      if (env.status.enabled) begin
        `uvm_error(get_type_name(),
                   "T1-L50: ENABLED with the link in L1 (no flit can have crossed)")
        break;
      end
      wait_cycles(1);
      n--;
    end
    l1_exit();
    wait_enabled("in L1", ia0);
  endtask

  task retrain_act();
    int unsigned n = 0;
    int unsigned ia0;
    check_traffic(num_txns);
    sw_deactivate();
    fork
      link_event(LSM_EV_RETRAIN, 3000);
      begin
        while (env.lsm.drv.state != LSM_RETRAIN && ++n < cfg.link_timeout) @(env.lsm_vif.mon_cb);
        wait_cycles($urandom_range(200, 10));
        `uvm_info(get_type_name(), "ACTIVATE_START with the link in Retrain", UVM_LOW)
        ia0 = irq_rises("INT_ACTIVATE_START");
        dut_activate(AOU_T1_BY_APB);
      end
    join
    wait_enabled("in Retrain", ia0);
  endtask

  task l1_traffic();
    check_traffic(num_txns);
    sw_deactivate(AOU_T1_BY_APB);
    link_event(LSM_EV_L1_ENTRY);
    wait_cycles($urandom_range(100, 20));
    `uvm_info(get_type_name(), {"local traffic with the link in ", env.lsm.drv.state.name()},
              UVM_LOW)
    traffic_nb(AOU_T1_L2R, num_txns);
    fork
      wait_l3(AOU_LS_ENABLED, cfg.act_timeout);
      env.status.wait_act_state(1'b1, cfg.act_timeout);
    join
    if (!l3_ok || !env.status.act_ok)
      `uvm_error(get_type_name(), "T1-L50: not ENABLED after local traffic in L1")
    if (!link_is_up())
      `uvm_error(get_type_name(), "T1-L50: FDI link not Active after local traffic in L1")
    wait_traffic();
    drain();
  endtask

  // Waits until the remote die's link state is s, or act_timeout cycles: a
  // handshake that never gets there is reported by the activation or
  // deactivation that waits for it (T1-V02, T1-V04).
  task wait_remote(aou_link_state_e s);
    fork
      begin
        fork
          env.l3.wait_state(s);
          wait_cycles(cfg.act_timeout);
        join_any
        disable fork;
      end
    join
    `uvm_info(get_type_name(), {"link event with the remote die in ", l3_state().name()}, UVM_LOW)
  endtask

  // pl_state_sts must leave Active with the remote die still in s; otherwise
  // the handshake was over and the case was not reached. The Adapter model's
  // state is read, not link_is_up(), which falls some cycles earlier, when the
  // bench stops the flits.
  task check_landed(aou_link_state_e s);
    int unsigned n = 0;
    while (env.lsm.drv.state == LSM_ACTIVE && n++ < cfg.link_timeout) @(env.lsm_vif.mon_cb);
    if (env.lsm.drv.state == LSM_ACTIVE || l3_state() != s)
      `uvm_error(get_type_name(), $sformatf(
                 "the link event did not land in %s: link %s, remote die %s",
                 s.name(), env.lsm.drv.state.name(), l3_state().name()))
    else
      `uvm_info(get_type_name(), {"the link left Active in ", s.name()}, UVM_LOW)
  endtask

  // A Retrain as the remote die enters s (ACTIVATE: software deactivated
  // first; DEACTIVATE: from ENABLED). The handshake waits out the Retrain and
  // completes (MAS 7.3.7); after a deactivation software activates again.
  task retrain_at(aou_link_state_e s);
    check_traffic(num_txns);
    if (s == AOU_LS_ACTIVATE) sw_deactivate();
    fork
      begin
        wait_remote(s);
        fork
          link_event(LSM_EV_RETRAIN);
          check_landed(s);
        join
      end
      begin
        if (s == AOU_LS_ACTIVATE) sw_activate();
        else sw_deactivate();
      end
    join
    if (s == AOU_LS_DEACTIVATE) sw_activate();
  endtask

  // Starts the handshake into s without waiting for its end: from the DUT
  // (ACTIVATE_START or DEACTIVATE_START by APB, a deactivation after software
  // has stopped its managers, with DEACTIVATE_START written directly after
  // quiesce(), not through write_start()), the remote die, or both, the DUT
  // first. The DUT's register write is then done before
  // the remote die can reach s, so it never races the recovery's core reset.
  task start_handshake(aou_link_state_e s);
    aou_t1_who_e who = pick_who(AOU_T1_BY_RANDOM);
    `uvm_info(get_type_name(), $sformatf("%s started by %s, not awaited",
              s == AOU_LS_ACTIVATE ? "activation" : "deactivation", who.name()), UVM_LOW)
    if (s == AOU_LS_ACTIVATE) begin
      env.sw_isr.wait_idle();
      program_static_cfg();
      release_after_reset();
      if (who != AOU_T1_BY_REMOTE) dut_activate(AOU_T1_BY_APB);
      if (who != AOU_T1_BY_APB) env.l3.model.lnk.request_activate();
    end else begin
      if (who != AOU_T1_BY_REMOTE) begin
        aou_reg_activation_seq q = aou_reg_activation_seq::type_id::create("deact");
        env.sw_isr.quiesce();
        prep_reg(q);
        q.wait_done = 1'b0;
        q.op = AOU_REG_DEACTIVATE;
        q.start(null);
      end
      if (who != AOU_T1_BY_APB && l3_state() == AOU_LS_ENABLED)
        env.l3.model.lnk.request_deactivate();
      env.l3.model.maybe_release_deact();
    end
    env.l3.model.kick();
  endtask

  // A link loss as the remote die enters s; recovery as in link_down().
  task down_at(aou_link_state_e s, ucie_lsm_ev_e ev, bit inband_drop);
    check_traffic(num_txns);
    if (s == AOU_LS_ACTIVATE) sw_deactivate();
    n_down++;
    expect_event("INT_REQ_LINKRESET", 0, n_down);
    fork
      start_handshake(s);
      begin
        wait_remote(s);
        fork
          recover(last_prog, 1'b1, ev, inband_drop);
          check_landed(s);
        join
      end
    join
  endtask

  task link_down(ucie_lsm_ev_e ev, bit inband_drop);
    n_down++;
    expect_event("INT_REQ_LINKRESET", 0, n_down);
    // At every other loss the remote die answers nothing until the link is lost, long
    // enough for the DUT to send, as a rule, all it was given: it then owes software
    // INT_ACTIVATE_START for the missing responses alone (MAS 7.3.5, REG-R24). The
    // reset in recover() lifts the hold. No flit moves by then, so a LinkError that is
    // to cut one (le_mid_flit_pct) comes without the hold.
    if (n_down % 2 != 0 && cfg.lsm_cfg.le_mid_flit_pct == 0) begin
      env.l3.hold_responses();
      traffic_nb(AOU_T1_BOTH_DIRS, num_txns);
      wait_cycles($urandom_range(1000, 500));
    end else begin
      traffic_nb(AOU_T1_BOTH_DIRS, num_txns);
      wait_cycles($urandom_range(500, 20));
    end
    // last_prog carries the interrupt mask (+link_down_mask) across the reset.
    recover(last_prog, 1'b1, ev, inband_drop);
    wait_traffic();
    drain();
  endtask
endclass
