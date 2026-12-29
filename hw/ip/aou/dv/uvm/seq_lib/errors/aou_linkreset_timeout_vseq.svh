// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The three time-out LinkReset sources (MAS §7.2.3; plan 1.3, 2.6, 3.18):
//   act_ack:   the remote die never answers the DUT's ActivateReq;
//   deact_ack: it never answers the DUT's DeactivateReq;
//   msgcredit: it completes activation but never sends a CrdtGrant.
// The time-out field (ACK_TIME_OUT_VALUE or MSGCREDIT_TIME_OUT_VALUE) is
// programmed to each value of +tmo in turn, one time-out per value, each
// followed by software's recovery and traffic that must work. A value v means
// 2^(v+18) core clock cycles (MAS 7.1 and 7.2.3).
//
// T1-L17 judges when each time-out fires. Its visible effect is the activation
// FSM returning to DISABLED (AOU_INIT.ACTIVATE_STATE_DISABLED), masked or not.
// The DUT starts counting when its activation FSM issues its request
// (ActivateReq, DeactivateReq; for an ActivateReq at the ACTIVATE_START write,
// even while the Adapter holds the flit: MAS 7.3.2) or when it receives the
// remote die's ActivateAck; the bench sees that point a little later: the
// request when the remote die decodes it, the ActivateAck when the DUT reports
// ENABLED. So the time from that reference to DISABLED must lie within 2 % of
// N = 2^(v+18): the documents give no tolerance, and 2 % (over 5000 cycles at
// value 0) covers the APB, Adapter and flit latency around the reference,
// while the documented step between two values is a factor of two, so the
// window tells every value apart. The sticky bit
// must then be set (T1-L01, T1-L02), with INT_REQ_LINKRESET unless the source
// is masked (MAS 7.2.3: masking also withholds the FDI LinkReset request).
// +l1=1 (act_ack only): ACTIVATE_START is written with the link in L1, which it
// does not wake. The timer runs from the write, so the time-out fires in L1 (MAS
// 7.3.2). Each value of +tmo then runs twice (MAS 7.2.3):
//   the status stays set: the LinkReset request is held in L1 and takes the
//     link to LinkError once the link is Active again (T1-L62);
//   software clears the status in L1: that withdraws the request, so the link
//     stays up after L1 (T1-L62), but nothing activates the DUT before
//     AOU_SW_RESET (T1-L61, activation_held()).
// The DUT leaves L1 on the pl_clk_req that shows pl_phyinl1, so the Adapter
// gives pl_phyinl1 later than the time-out (UCIe sets no bound).
// Knobs:
// +src=act_ack|deact_ack|msgcredit (default: one at random)
// +mask=0|1 +l1=0|1 +tmo=v[,v...] (values 0-7, default 0; the reset value is 4)
// A time-out at value 7 alone takes 2^25 cycles.
class aou_linkreset_timeout_vseq extends aou_link_base_vseq;
  `uvm_object_utils(aou_linkreset_timeout_vseq)

  protected bit held_req;   // the DUT's ActivateReq had arrived when the hold began

  function new(string name = "aou_linkreset_timeout_vseq");
    super.new(name);
  endfunction

  task body();
    string srcs[3] = '{"act_ack", "deact_ack", "msgcredit"};
    string src = arg_str("src", srcs[$urandom_range(2)]);
    bit mask = 1'(arg_int("mask", 0));
    bit l1 = 1'(arg_int("l1", 0));
    string s;
    int unsigned tmos[$];
    if ($value$plusargs("tmo=%s", s)) begin
      if (aou_dp_knobs::parse_list(s, tmos) == 0)
        `uvm_fatal(get_type_name(), {"+tmo=", s, ": no value given"})
    end else begin
      tmos.push_back(0);
    end
    foreach (tmos[i])
      if (tmos[i] > 7) `uvm_fatal(get_type_name(), $sformatf("+tmo=%s: values are 0-7", s))
    if (src != "act_ack" && src != "deact_ack" && src != "msgcredit")
      `uvm_fatal(get_type_name(), {"unknown time-out source ", src})
    if (l1 && (src != "act_ack" || mask))
      `uvm_fatal(get_type_name(), "+l1=1 needs +src=act_ack and no +mask=1")
    if (!mask) expect_event("INT_REQ_LINKRESET", tmos.size() << l1, tmos.size() << l1);
    link_up();
    foreach (tmos[i]) begin
      one_timeout(src, mask, tmos[i], l1, 1'b0);
      if (l1) one_timeout(src, mask, tmos[i], l1, 1'b1);
    end
  endtask

  // T1-L62: the time-out fired with the link in L1. The request stays up and
  // the link stays in L1 until the Adapter leaves it. Then the link must go to
  // LinkError, or, when software has cleared `err` in L1 (clear), to Active and
  // stay there. That lp_linkerror stays low in L1 is the bring-up model's (FDI-M07).
  protected task deferred_in_l1(uvm_reg_field err, bit clear);
    aou_l1_exit_seq s = aou_l1_exit_seq::type_id::create("l1_exit");
    ucie_lsm_state_e want = clear ? LSM_ACTIVE : LSM_LINKERROR;
    int unsigned n = 0;
    wait_cycles($urandom_range(400, 100));
    aou_rule_log::check("T1-L62", get_type_name());
    if (env.lsm.drv.state != LSM_L1 || env.status.vif.mon_cb.int_req_linkreset !== 1'b1) begin
      aou_rule_log::fire("T1-L62", get_type_name());
      `uvm_error(get_type_name(), $sformatf(
          "T1-L62: after an Ack time-out in L1: link in %s (L1 expected), INT_REQ_LINKRESET=%0b",
          env.lsm.drv.state.name(), env.status.vif.mon_cb.int_req_linkreset))
    end
    if (clear) clear_linkreset_status(err);
    s.drv = env.lsm.drv;
    s.start(p_sequencer.lsm_sqr);
    while (env.lsm.drv.state != want && n < cfg.link_timeout) begin
      wait_cycles(1);
      n++;
    end
    // Long enough for a request that was not withdrawn to take the link down, and
    // for the ActivateReq that waited in the DUT during L1 to arrive.
    if (clear) wait_cycles(1000);
    if (env.lsm.drv.state != want) begin
      aou_rule_log::fire("T1-L62", get_type_name());
      `uvm_error(get_type_name(), $sformatf(
          "T1-L62: LinkReset request raised in L1%s: link in %s after the L1 exit, expected %s",
          clear ? " and withdrawn there" : "", env.lsm.drv.state.name(), want.name()))
    end
  endtask

  // T1-L61: the DUT requested LinkReset in L1, software cleared the cause there
  // and AOU_SW_RESET is still to come; the link is Active. The remote die's
  // ActivateReq and ACTIVATE_START, still set, cleared and written again, start
  // nothing: no INT_ACTIVATE_START, no leaving DISABLED and no new ActivateReq.
  // The one of the first ACTIVATE_START may have arrived after L1; the model
  // reports another (AOU-R40). The MAS doesn't say whether the DUT answers the
  // remote ActivateReq, so an ActivateAck is not judged.
  protected task activation_held();
    aou_core rm = p_sequencer.regs;
    aou_link_ctrl lnk = env.l3.model.lnk;
    int unsigned n_irq = irq_rises("INT_ACTIVATE_START");
    held_req = lnk.req_rcvd;
    env.sw_isr.wait_idle();
    lnk.request_activate();
    env.l3.model.kick();
    wait_cycles(1000);
    if (!lnk.req_sent) `uvm_error(get_type_name(), "stimulus: the remote ActivateReq did not go")
    held("a remote ActivateReq", n_irq);
    write_field(rm.aou_init.activate_start, 0);
    wait_cycles(500);
    held("ACTIVATE_START cleared", n_irq);
    env.sw_isr.write_start(1'b1);
    wait_cycles(1000);
    held("ACTIVATE_START written again", n_irq);
  endtask

  protected function void held(string what, int unsigned n_irq);
    bit req = env.l3.model.lnk.req_rcvd != held_req;
    bit bad = !env.status.disabled || irq_rises("INT_ACTIVATE_START") != n_irq || req;
    aou_rule_log::check("T1-L61", get_type_name());
    if (!bad) return;
    aou_rule_log::fire("T1-L61", get_type_name());
    `uvm_error(get_type_name(), $sformatf({"T1-L61: after a LinkReset request and before ",
               "AOU_SW_RESET, %s: DISABLED=%0b INT_ACTIVATE_START rises=%0d ActivateReq=%0b"},
               what, env.status.disabled, irq_rises("INT_ACTIVATE_START") - n_irq, req))
  endfunction

  // One time-out of `src` at value `tmo`, its check and the recovery; starts
  // and ends with the link Active and the DUT DISABLED. l1: in L1, where
  // clear_l1 also clears the status.
  protected task one_timeout(string src, bit mask, int unsigned tmo, bit l1, bit clear_l1);
    int unsigned cycles = 1 << (tmo + 18);
    aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("f");
    aou_l3_cfg c = cfg.l3_cfg;
    aou_core rm = p_sequencer.regs;
    aou_t1_status st = env.status;
    uvm_reg_field err;
    int unsigned depth[AOU_CC_NUM] = c.rx_depth;
    int unsigned n_dis;
    int unsigned lag_min = cfg.lsm_cfg.phyinl_lag_min;
    int unsigned lag_max = cfg.lsm_cfg.phyinl_lag_max;
    realtime t_ref;
    realtime tc;
    longint elapsed;
    longint tol = longint'(cycles) / 50;   // 2 %
    `uvm_info(get_type_name(), $sformatf("time-out %s, value %0d: %0d cycles, mask=%0b", src,
                                         tmo, cycles, mask), UVM_LOW)
    case (src)
      "act_ack": begin
        f.ack_timeout = tmo;
        f.mask_act_ack = int'(mask);
        err = rm.lp_linkreset.act_ack_err;
      end
      "deact_ack": begin
        f.ack_timeout = tmo;
        f.mask_deact_ack = int'(mask);
        err = rm.lp_linkreset.deact_ack_err;
      end
      default: begin
        f.msgcredit_timeout = tmo;
        f.mask_msgcredit_timeout = int'(mask);
        err = rm.lp_linkreset.msgcredit_err;
      end
    endcase
    ensure_link();
    program_cfg(f);
    case (src)
      "act_ack": begin
        c.auto_ack = 1'b0;
        c.auto_activate = 1'b0;
        if (l1) begin
          cfg.lsm_cfg.phyinl_lag_min = 1 << 30;
          cfg.lsm_cfg.phyinl_lag_max = 1 << 30;
          link_event(LSM_EV_L1_ENTRY);
          cfg.lsm_cfg.phyinl_lag_min = lag_min;
          cfg.lsm_cfg.phyinl_lag_max = lag_max;
          wait_cycles(100);
        end
        dut_activate(AOU_T1_BY_APB);
        if (l1 && env.lsm.drv.state != LSM_L1)
          `uvm_error(get_type_name(), {"stimulus: ACTIVATE_START written with the link in ",
                                       env.lsm.drv.state.name(), ", not in L1"})
        // In L1 the ActivateReq can't leave the DUT; the timer runs all the same.
        if (!l1) begin
          wait_l3(AOU_LS_ACTIVATE, cfg.act_timeout);
          if (!l3_ok) `uvm_error(get_type_name(), "T1-L13: no ActivateReq from the DUT")
        end
        t_ref = $realtime;
        n_dis = st.n_disabled;
      end
      "deact_ack": begin
        aou_reg_activation_seq d = aou_reg_activation_seq::type_id::create("d");
        sw_activate();
        check_traffic(num_txns);
        c.auto_deact_ack = 1'b0;
        c.auto_deactivate = 1'b0;
        prep_reg(d);
        d.op = AOU_REG_DEACTIVATE;
        d.wait_done = 1'b0;
        d.start(null);
        wait_l3(AOU_LS_DEACTIVATE, cfg.act_timeout);
        if (!l3_ok) `uvm_error(get_type_name(), "T1-L13: no DeactivateReq from the DUT")
        t_ref = $realtime;
        n_dis = st.n_disabled;
      end
      default: begin
        // No credit at all, so no CrdtGrant after the remote's ActivateAck.
        c.initial_grant = 1'b0;
        foreach (c.rx_depth[k]) c.rx_depth[k] = 0;
        env.l3.model.crd.reset_link();
        sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
        t_ref = st.t_enabled;
        n_dis = st.n_disabled;
      end
    endcase
    // The core clock period, for the elapsed time in cycles.
    wait_cycles(1);
    tc = $realtime;
    wait_cycles(1);
    tc = $realtime - tc;
    // Up to the latest the time-out may fire; it may already have, if early.
    elapsed = longint'(($realtime - t_ref) / tc);
    if (elapsed < longint'(cycles) + tol)
      wait_cycles(32'(longint'(cycles) + tol - elapsed));
    aou_rule_log::check("T1-L17", get_type_name());
    if (st.n_disabled == n_dis) begin
      aou_rule_log::fire("T1-L17", get_type_name());
      `uvm_error(get_type_name(), $sformatf(
          "T1-L17: %s time-out at value %0d not fired %0d cycles after its start (%0d + 2 %%)",
          src, tmo, longint'(cycles) + tol, cycles))
    end else begin
      elapsed = longint'((st.t_disabled - t_ref) / tc);
      if (elapsed < longint'(cycles) - tol || elapsed > longint'(cycles) + tol) begin
        aou_rule_log::fire("T1-L17", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
            {"T1-L17: %s time-out at value %0d fired %0d cycles after its start, expected ",
             "%0d within 2 %% (+-%0d)"}, src, tmo, elapsed, cycles, tol))
      end else begin
        `uvm_info(get_type_name(), $sformatf(
            "T1-L17: %s time-out at value %0d fired %0d cycles after its start (%0d expected)",
            src, tmo, elapsed, cycles), UVM_LOW)
      end
    end
    check_linkreset_status(err.get_name());
    if (l1) deferred_in_l1(err, clear_l1);
    if (clear_l1) activation_held();
    else clear_linkreset_status(err);
    c.auto_ack = 1'b1;
    c.auto_activate = 1'b1;
    c.auto_deact_ack = 1'b1;
    c.auto_deactivate = 1'b1;
    c.initial_grant = 1'b1;
    c.rx_depth = depth;
    recover(f);
    check_traffic(num_txns);
    sw_deactivate();
  endtask
endclass
