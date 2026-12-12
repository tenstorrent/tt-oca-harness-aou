// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Deactivation controls in AOU_INIT and AOU_CON0.
// +mode=tov (plan 2.12; MAS 7.1 AOU_INIT.DEACTIVATE_TIME_OUT_VALUE): for each
//   value v in +tov_values (default 0..7, shuffled) the remote die starts a few
//   reads and software sets DEACTIVATE_START +0..200 cycles
//   later, so the DUT's last ReadData lands near the deactivation and its
//   DeactivateReq has to wait out the 2^(v+3)-cycle quiet window behind it
//   (MAS 7.1: the window may already have elapsed when the TX was idle).
//   aou_t1_rx_fifo_chk checks the window on every DeactivateReq (T1-L46).
// +mode=property (plan 2.10; MAS 7.1 AOU_INIT.INT_DEACTIVATE_PROPERTY): the remote
//   die deactivates with PropertyReq 0, the only value it may send (the bit is
//   reserved on DeactivateReq in v0.7 and RsvdZero in v0.8, which defines no
//   reaction to a set bit). Software holds off DEACTIVATE_START, so the DUT
//   stays in DEACTIVATE while the test reads INT_DEACTIVATE_PROPERTY back: 0
//   before any DeactivateReq, in DEACTIVATE and again in the next ENABLED epoch
//   (T1-L45, interim expectation). Its value once DISABLED is only logged.
// +mode=force_stuck (plan 2.7; MAS 7.1 AOU_CON0.DEACTIVATE_FORCE): the case the
//   force is for, a deactivation that cannot complete. The remote die's
//   downstream never drains: it grants real credit for one request class
//   (+stall_credit=wreq|rreq|wdata, random by default) from a buffer of
//   STALL_DEPTH granules, takes the DUT's requests into it and never passes
//   them on, so that credit is not returned and no response comes back. Local
//   software issues writes or reads of the class (+T1_TXN per RP, 64 in this
//   mode, more than the remote die's buffer, the DUT and the local manager
//   hold): the first ones reach the remote die and stay unanswered, the rest
//   wait in the DUT for credit.
//   In a WriteData stall the waiting writes hold back their WriteReqs too,
//   because the RTL sends a WriteReq only with credit for its first WriteData
//   (taken from the RTL; AoU v0.8 does not require it). The stimulus is legal:
//   a credit stands for buffer space (AoU 6.1) and a full buffer has none to
//   grant, so this is sustained backpressure; with +remote_deact=1 the remote
//   die's own DeactivateReq rule on request credit (AoU 8.4) is met, as it
//   keeps granting whenever it has space. Stalls on response credit (ReadData,
//   WriteResp) are out of scope. For a write class early write response is
//   off (MAS 3.7.1): it answers writes at the S port while they still wait,
//   so the stall would not show as requests outstanding. Once the class's
//   credit at the DUT is used up on every wire RP with traffic (less than
//   the largest message of the ports that share it left), software stops
//   issuing new requests and sets DEACTIVATE_START without waiting for the
//   ones already on the bus, which cannot finish. The DUT's DeactivateReq is
//   held (MAS 7.1: requests are unanswered and the TX path is not quiet). The
//   stall must still hold +stall_hold cycles later (default 2000, past the
//   longest quiet window).
//   With +remote_deact=1 the remote die then deactivates too: it has no
//   requests of its own outstanding, so it sends its DeactivateReq, the DUT
//   acknowledges it and enters DEACTIVATE, and its own DeactivateReq stays
//   held (MAS 7.1 allows the force in ENABLED or DEACTIVATE, before the local
//   DeactivateReq). Software then writes DEACTIVATE_FORCE: a DeactivateReq
//   must leave promptly (aou_t1_force_deact_chk, T1-L52; its PropertyReq bit
//   is not judged). The remote die answers nothing, and software recovers
//   with AOU_SW_RESET (sw_reset()), which loses what the DUT held and what
//   the remote die's buffer held. The remote die's downstream drains again
//   from the next activation, the requests still to issue complete there,
//   and the test ends with a fresh activation and traffic both ways.
class aou_deact_ctrl_vseq extends aou_link_base_vseq;
  `uvm_object_utils(aou_deact_ctrl_vseq)

  // The remote die's buffer of the stalled class in force_stuck, in granules:
  // room for the largest message of any request class at any RP width (a
  // WriteData of a 128-byte RP, 30 granules) and for only a few requests, so
  // a local manager's outstanding requests fill it.
  localparam int unsigned STALL_DEPTH = 32;

  function new(string name = "aou_deact_ctrl_vseq");
    super.new(name);
  endfunction

  task body();
    string mode = arg_str("mode", "tov");
    link_up();
    case (mode)
      "tov":         tov_sweep();
      "property":    property_loops();
      "force_stuck": force_stuck();
      default:       `uvm_fatal(get_type_name(), {"unknown +mode=", mode})
    endcase
    sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    check_traffic(num_txns);
  endtask

  // ---------------------------------------------------------------------
  // 2.12
  // ---------------------------------------------------------------------
  task tov_sweep();
    int vals[$];
    string vs = arg_str("tov_values", "");
    aou_t1_traffic_cfg p = aou_t1_traffic_cfg::named("short");
    p.wr_pct = 0;
    if (vs != "") aou_act_after_deact_vseq::parse_offsets(vs, vals);
    else begin
      for (int v = 0; v < 8; v++) vals.push_back(v);
      vals.shuffle();
    end
    sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    foreach (vals[i]) begin
      `uvm_info(get_type_name(), $sformatf("DEACTIVATE_TIME_OUT_VALUE=%0d", vals[i]), UVM_LOW)
      write_field(p_sequencer.regs.aou_init.deactivate_time_out_value,
                  uvm_reg_data_t'(vals[i]));
      traffic_nb(AOU_T1_R2L, 2, p);
      wait_cycles($urandom_range(200));
      deactivate(AOU_T1_BY_APB, 1'b0);
      sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
      wait_traffic();
      drain();
    end
    sw_deactivate(AOU_T1_BY_APB);
  endtask

  // ---------------------------------------------------------------------
  // 2.10
  // ---------------------------------------------------------------------
  task property_loops();
    property_once(1'b0);
  endtask

  task property_once(bit prop);
    aou_core rm = p_sequencer.regs;
    uvm_reg_data_t v;
    int unsigned base = irq_rises("INT_DEACTIVATE_START");
    int unsigned n = 0;
    `uvm_info(get_type_name(), $sformatf("remote DeactivateReq with PropertyReq=%0b", prop),
              UVM_LOW)
    sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    aou_rule_log::check("T1-L45", get_type_name());
    check_field(rm.aou_init.int_deactivate_property, 0, "T1-L45", "ENABLED, no DeactivateReq yet");
    check_traffic(4);
    // The DUT stays in DEACTIVATE until the test sets DEACTIVATE_START itself.
    env.sw_isr.enable = 1'b0;
    cfg.l3_cfg.deact_prop = prop;
    env.l3.model.lnk.request_deactivate();
    env.l3.model.maybe_release_deact();
    env.l3.model.kick();
    while (irq_rises("INT_DEACTIVATE_START") == base && n++ < cfg.act_timeout) wait_cycles(1);
    if (irq_rises("INT_DEACTIVATE_START") == base)
      `uvm_error(get_type_name(), "T1-L06: no INT_DEACTIVATE_START after a remote DeactivateReq")
    repeat (2) begin
      check_field(rm.aou_init.int_deactivate_property, uvm_reg_data_t'(prop), "T1-L45",
                  "DEACTIVATE after the remote DeactivateReq, its PropertyReq");
      wait_cycles($urandom_range(300, 20));
    end
    check_field(rm.aou_init.activate_state_enabled, 0, "T1-L45", "still in DEACTIVATE");
    check_field(rm.aou_init.activate_state_disabled, 0, "T1-L45", "still in DEACTIVATE");
    write_field(rm.aou_init.deactivate_start, 1);
    fork
      wait_l3(AOU_LS_DISABLED, cfg.act_timeout);
      env.status.wait_act_state(1'b0, cfg.act_timeout);
    join
    if (!l3_ok || !env.status.act_ok)
      `uvm_error(get_type_name(), "T1-V05: deactivation did not complete")
    cfg.l3_cfg.deact_prop = 1'b0;
    rd(rm.aou_init.int_deactivate_property, v);
    `uvm_info(get_type_name(), $sformatf("DISABLED after PropertyReq=%0b: %s=%0d", prop,
                                         "INT_DEACTIVATE_PROPERTY", v), UVM_LOW)
    write_field(rm.aou_init.int_deactivate_start, 1);
    env.sw_isr.enable = 1'b1;
    wait_cycles(32);
    sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    check_field(rm.aou_init.int_deactivate_property, 0, "T1-L45",
                "a new ENABLED epoch after the deactivation");
    sw_deactivate(AOU_T1_BY_APB);
  endtask

  // ---------------------------------------------------------------------
  // 2.7
  // ---------------------------------------------------------------------
  task force_stuck();
    string names[3] = '{"wreq", "rreq", "wdata"};
    aou_cred_class_e c = class_of(arg_str("stall_credit", names[$urandom_range(2)]));
    int unsigned hold = arg_int("stall_hold", 2000);
    bit remote_deact = arg_int("remote_deact", 0) != 0;
    aou_t1_traffic_cfg p = aou_t1_traffic_cfg::named("short");
    int unsigned depth0 = cfg.l3_cfg.rx_depth[c];
    aou_cred_ret_e ret0 = cfg.l3_cfg.ret_policy[c];
    bit keep_deact = cfg.l3_cfg.auto_deactivate;
    bit keep_ack = cfg.l3_cfg.auto_deact_ack;
    aou_t1_feature_cfg early_off;
    aou_reg_activation_seq s;
    int unsigned occ0[AOU_RP_MAX];
    int unsigned n = 0;
    if (!(c inside {AOU_CC_WREQ, AOU_CC_RREQ, AOU_CC_WDATA}))
      `uvm_fatal(get_type_name(), "+stall_credit needs wreq, rreq or wdata")
    // An early write response (MAS 3.7.1) answers a write at the S port while
    // the write still waits in the DUT for credit, so the stalled writes
    // would not show as requests outstanding and the stall could not be
    // judged from the S ports. For a write class the seed's draw of early
    // response is overridden: off on every RP, here (the DUT is DISABLED with
    // nothing outstanding, MAS 3.7.8) and again after the reset.
    if (c != AOU_CC_RREQ) begin
      early_off = aou_t1_feature_cfg::type_id::create("early_off");
      foreach (early_off.early_resp[r]) begin
        early_off.early_resp[r] = 0;
        early_off.early_always[r] = 0;
      end
      program_cfg(early_off);
    end
    `uvm_info(get_type_name(), $sformatf(
        "the remote die's downstream never drains, %s credit runs out, %0sthen DEACTIVATE_FORCE",
        aou_cc_name(c),
        remote_deact ? "the remote die deactivates, " : ""), UVM_LOW)
    p.wr_pct = (c == AOU_CC_RREQ) ? 0 : 100;
    // The remote die's buffer of class c returns credit only as its
    // downstream takes messages out, which it never does until the reset.
    // (WriteData normally returns credit on receipt in this bench.)
    cfg.l3_cfg.rx_depth[c] = STALL_DEPTH;
    cfg.l3_cfg.ret_policy[c] = AOU_RET_ON_CONSUME;
    env.l3.set_rx_stall(1'b1);
    env.l3.model.crd.reset_link();
    foreach (occ0[r]) occ0[r] = env.l3.model.crd.rx_occupancy[r][c];
    sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    traffic_nb(AOU_T1_L2R, num_txns, p);
    // Wait until the DUT has used up its credit of class c on every wire RP
    // with traffic (less than the largest message of the ports that share it
    // left), so the run is stuck on that class and not only on responses.
    while (!class_spent(c, p, occ0) && n++ < cfg.act_timeout) wait_cycles(1);
    if (!class_spent(c, p, occ0))
      `uvm_error(get_type_name(), $sformatf(
          "scenario precondition: %s credit at the DUT not used up %0d cycles after activation",
          aou_cc_name(c), cfg.act_timeout))
    else
      `uvm_info(get_type_name(), $sformatf("%s credit at the DUT used up after %0d cycles",
                                           aou_cc_name(c), n), UVM_LOW)
    // Software stops issuing new requests and sets DEACTIVATE_START. It does
    // not wait for the requests already on the bus: they cannot finish.
    env.sw_isr.hold_requests(1'b1);
    s = aou_reg_activation_seq::type_id::create("s");
    prep_reg(s);
    s.op = AOU_REG_DEACTIVATE;
    s.wait_done = 1'b0;
    s.start(null);
    wait_cycles(hold);
    // The remote die's record of the DUT's DeactivateReq is cleared when its
    // link enters DISABLED, so a completed deactivation reads from its state.
    if (env.l3.model.lnk.dreq_rcvd || env.status.disabled || !s_port_busy())
      `uvm_error(get_type_name(), $sformatf(
          {"stall not established %0d cycles after DEACTIVATE_START: DUT %0s, remote die %0s, ",
           "DUT DeactivateReq %0s, local requests %0s"}, hold,
          env.status.enabled ? "ENABLED" :
          env.status.disabled ? "DISABLED" : "neither ENABLED nor DISABLED",
          env.l3.model.lnk.state.name(),
          env.l3.model.lnk.dreq_rcvd ? "received by the remote die" :
          env.l3.model.lnk.state == AOU_LS_DISABLED ? "sent and the deactivation completed" :
                                                      "not received by the remote die",
          s_port_busy() ? "outstanding" : "none outstanding"))
    else
      `uvm_info(get_type_name(), $sformatf(
          "deactivation stalled: no DUT DeactivateReq %0d cycles after DEACTIVATE_START", hold),
          UVM_LOW)
    if (remote_deact) remote_deact_stalled();
    // Recorded with the force write in the force checker's coverage.
    env.force_chk.stall_cls = c;
    force_deactivate();
    env.force_chk.stall_cls = AOU_CC_NONE;
    sw_reset(early_off, 1'b0);
    cfg.l3_cfg.auto_deactivate = keep_deact;
    cfg.l3_cfg.auto_deact_ack = keep_ack;
    // The remote die's downstream drains again from the next activation (the
    // model is DISABLED after the reset, as at the set-up).
    cfg.l3_cfg.rx_depth[c] = depth0;
    cfg.l3_cfg.ret_policy[c] = ret0;
    env.l3.set_rx_stall(1'b0);
    env.l3.model.crd.reset_link();
    // The reset lost what the DUT held; the traffic sequence is still running,
    // and its remaining requests must complete once the link is activated again.
    `uvm_info(get_type_name(), n_traffic != 0 ?
              "after the reset: traffic still running, carried by the next activation" :
              "after the reset: no traffic running", UVM_LOW)
    sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    wait_traffic();
    drain();
    sw_deactivate(AOU_T1_BY_APB);
  endtask

  // On every wire RP that carries class-c messages of the traffic p, the
  // credit the remote die granted there is less than the largest class-c
  // message of the local ports that use it, and the remote die's buffer has
  // taken class-c messages since occ0 was recorded at the set-up. Right after
  // activation the DUT holds no credit either, because none has been granted
  // yet; the buffer's growth shows the credit was granted and used.
  // The check is per wire RP, not per port: with asymmetric RP mapping (MAS
  // 3.10) several ports may share one TX lane and its credit, a WriteData is
  // charged at its source port's width, and the lane takes the writes of its
  // ports one at a time. A wide port's write at the head of the lane can then
  // stop it with less credit than its own message needs but more than a
  // narrow port's message needs, and the narrow port cannot use it.
  protected function bit class_spent(aou_cred_class_e c, aou_t1_traffic_cfg p,
                                     int unsigned occ0[AOU_RP_MAX]);
    int unsigned need[AOU_RP_MAX] = '{default: 0};
    for (int unsigned x = 0; x < cfg.n_rp; x++) begin
      int unsigned w = env.crd_chk.wire_of(x, c);
      if (p.rp_mask[x] && l2r_reach(x) && env.crd_chk.need(x, c) > need[w])
        need[w] = env.crd_chk.need(x, c);
    end
    foreach (need[w])
      if (need[w] != 0 &&
          (env.l3.model.crd.rx_outstanding[w][c] >= need[w] ||
           env.l3.model.crd.rx_occupancy[w][c] <= occ0[w]))
        return 1'b0;
    return 1'b1;
  endfunction

  // The remote die sends its DeactivateReq into the stalled deactivation; the
  // DUT must acknowledge it and enter DEACTIVATE without sending its own.
  task remote_deact_stalled();
    int unsigned n = 0;
    env.l3.model.lnk.request_deactivate();
    env.l3.model.maybe_release_deact();
    env.l3.model.kick();
    while (!(env.l3.model.lnk.dreq_sent && env.l3.model.lnk.dack_rcvd) &&
           n++ < cfg.act_timeout)
      wait_cycles(1);
    // Let the DUT's state settle after its DeactivateAck.
    wait_cycles(20);
    if (!env.l3.model.lnk.dreq_sent || !env.l3.model.lnk.dack_rcvd ||
        env.l3.model.lnk.dreq_rcvd || env.status.enabled || env.status.disabled)
      `uvm_error(get_type_name(), $sformatf(
          {"remote DeactivateReq into the stalled deactivation: remote DeactivateReq %0s, ",
           "DUT DeactivateAck %0s, DUT DeactivateReq %0s, DUT %0s"},
          env.l3.model.lnk.dreq_sent ? "sent" : "not sent",
          env.l3.model.lnk.dack_rcvd ? "received" : "not received",
          env.l3.model.lnk.dreq_rcvd ? "sent" : "not sent",
          env.status.enabled ? "ENABLED" : (env.status.disabled ? "DISABLED" : "DEACTIVATE")))
    else
      `uvm_info(get_type_name(),
                "remote DeactivateReq acknowledged; DUT in DEACTIVATE, its DeactivateReq held",
                UVM_LOW)
  endtask
endclass
