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
// Knobs:
// +src=act_ack|deact_ack|msgcredit (default: one at random)
// +mask=0|1 +tmo=v[,v...] (values 0-7, default 0; the reset value is 4)
// A time-out at value 7 alone takes 2^25 cycles.
class aou_linkreset_timeout_vseq extends aou_link_base_vseq;
  `uvm_object_utils(aou_linkreset_timeout_vseq)

  function new(string name = "aou_linkreset_timeout_vseq");
    super.new(name);
  endfunction

  task body();
    string srcs[3] = '{"act_ack", "deact_ack", "msgcredit"};
    string src = arg_str("src", srcs[$urandom_range(2)]);
    bit mask = 1'(arg_int("mask", 0));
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
    if (!mask) expect_event("INT_REQ_LINKRESET", tmos.size(), tmos.size());
    link_up();
    foreach (tmos[i]) one_timeout(src, mask, tmos[i]);
  endtask

  // One time-out of `src` at value `tmo`, its check and the recovery; starts
  // and ends with the link Active and the DUT DISABLED.
  protected task one_timeout(string src, bit mask, int unsigned tmo);
    int unsigned cycles = 1 << (tmo + 18);
    aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("f");
    aou_l3_cfg c = cfg.l3_cfg;
    aou_core rm = p_sequencer.regs;
    aou_t1_status st = env.status;
    uvm_reg_field err;
    int unsigned depth[AOU_CC_NUM] = c.rx_depth;
    int unsigned n_dis;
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
        dut_activate(AOU_T1_BY_APB);
        wait_l3(AOU_LS_ACTIVATE, cfg.act_timeout);
        if (!l3_ok) `uvm_error(get_type_name(), "T1-L13: no ActivateReq from the DUT")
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
    clear_linkreset_status(err);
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
