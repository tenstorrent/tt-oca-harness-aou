// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Resets at awkward moments, then recovery and traffic (plan 11.10-11.12,
// 11.15). The DUT is first programmed away from its reset values; each loop
// picks a reset and a moment:
//   +reset  sw    AOU_SW_RESET inside the MAS LinkReset sequence (7.3.6:
//                 every register returns to its reset value)
//           core  I_RESETN only     } integration guide 3.1.1: the registers
//           apb   I_PRESETN only    } are on the core reset, so they return to
//           both  both resets       } their reset values on I_RESETN and keep
//                                   } their values on I_PRESETN alone
//   +when   idle, traffic (transactions in flight), activating (inside the
//           activation handshake: an ActivateReq has crossed and its
//           ActivateAck has not, see open_handshake()), deactivating (inside
//           the deactivation handshake, likewise; a drawn reset is then core,
//           apb or both, as the software reset takes the link down first and
//           so never lands inside), queued (DUT TX queue held non-empty by
//           zero WREQ credit).
// A pin reset meant to land inside a handshake that did not is an error.
// After the reset software checks the registers, reprograms, brings the
// link up and activates; in-flight transactions count as aborted and all
// later traffic must complete with correct data.
// With +act_irq_in_reset=1 the software model sees an INT_ACTIVATE_START rise
// inside the reset window of every core reset (sw, core, both): after software
// has decided to reset the core and before the reset takes effect, that is as
// the AOU_SW_RESET write is on APB, or as I_RESETN falls. Software must not
// answer it (the reset clears the interrupt; MAS 7.3.6 orders the recovery as
// reset, link restart, reprogramming, then ACTIVATE_START): an ACTIVATE_START
// write that reached the new core would make the DUT activate as soon as the
// link is up (MAS 7.3.2), before software has reprogrammed it. So from the
// reset until software has reprogrammed it, the DUT must stay DISABLED
// (T1-L59). The activation after it is started by the remote die alone, so
// software must then service the real INT_ACTIVATE_START (7.3.5), and traffic
// must pass.
// With +hold_rx=1 (+when=traffic) every M port stops taking requests and every S
// port stops taking write responses HOLD_RX cycles before the reset, until
// after it. Requests and write responses then wait in the DUT's receive FIFOs
// when the reset comes. One that outlives it is an M-port request or an S-port B
// that nothing asked for, which the AXI, scoreboard and request-map checks report.
// Knobs: +reset=sw|core|apb|both|rand +when=idle|traffic|activating|
// deactivating|queued|rand +act_side=dut|remote|rand (whose ActivateReq or
// DeactivateReq is unanswered when the reset comes inside the handshake)
// +loops +act_irq_in_reset=0|1 +hold_rx=0|1 +T1_TXN.
class aou_reset_vseq extends aou_link_base_vseq;
  `uvm_object_utils(aou_reset_vseq)

  localparam int unsigned HOLD_RX = 400;

  aou_t1_feature_cfg f;
  bit                queued;     // WREQ credit withheld for the current loop
  bit                act_irq;    // +act_irq_in_reset
  bit                hold_rx;    // +hold_rx
  bit                injected;   // the event of +act_irq_in_reset was raised
  bit                watching;   // T1-L59 window: core reset until software has reprogrammed it
  string             held;       // the handshake open_handshake() holds open ("": none)
  bit                deact;      // it is a deactivation
  uvm_reg_field      prog_f[$];
  int                prog_v[$];

  function new(string name = "aou_reset_vseq");
    super.new(name);
  endfunction

  task body();
    string resets[4] = '{"sw", "core", "apb", "both"};
    string whens[5] = '{"idle", "traffic", "activating", "deactivating", "queued"};
    int unsigned loops = arg_range("loops", 1, 3);
    string r_arg = arg_str("reset", "rand");
    string w_arg = arg_str("when", "rand");
    act_irq = arg_int("act_irq_in_reset", 0) != 0;
    hold_rx = arg_int("hold_rx", 0) != 0;
    if (hold_rx && w_arg != "traffic")
      `uvm_fatal(get_type_name(), "+hold_rx=1 needs +when=traffic")
    pick_config();
    link_up();
    program_cfg(f);
    // TX_LP_MODE_THRESHOLD is static configuration, written only while the
    // DUT is DISABLED (T1-LP03). It was programmed once, above; after a reset
    // it keeps its reset value: software defers its activation service until
    // it has reprogrammed the DUT, and this test does not rewrite this field.
    f.lp_threshold = -1;
    sw_activate();
    for (int unsigned i = 0; i < loops; i++) begin
      string rs = (r_arg == "rand") ? resets[$urandom_range(3)] : r_arg;
      string wh = (w_arg == "rand") ? whens[$urandom_range(4)] : w_arg;
      if (r_arg == "rand" && wh == "deactivating" && rs == "sw") rs = resets[$urandom_range(3, 1)];
      `uvm_info(get_type_name(), $sformatf("loop %0d/%0d: %s reset while %s", i + 1, loops,
                                           rs, wh), UVM_LOW)
      setup(wh);
      do_reset(rs);
      if (hold_rx) hold_ports(1'b0);
      wait_traffic();
      drain();
      check_traffic(num_txns);
    end
    sw_deactivate();
  endtask

  // Register settings away from reset that leave traffic legal. The TX
  // low-power threshold is programmed before the first activation only and
  // is not noted: it is not reprogrammed after a reset (see body), so an
  // "apb" loop after a "sw" loop would read its reset value.
  function void pick_config();
    aou_core rm = p_sequencer.regs;
    int unsigned bl[5] = '{7, 15, 31, 63, 127};
    f = aou_t1_feature_cfg::type_id::create("f");
    f.lp_threshold = $urandom_range(255, 5);
    f.ack_timeout = $urandom_range(7, 5);
    f.msgcredit_timeout = $urandom_range(7, 5);
    f.mask_early_resp = 1;
    f.split_ar[0] = bl[$urandom_range(4)];
    f.split_aw[0] = bl[$urandom_range(4)];
    note(rm.lp_linkreset.ack_time_out_value, f.ack_timeout);
    note(rm.lp_linkreset.msgcredit_time_out_value, f.msgcredit_timeout);
    note(rm.aou_interrupt_mask.int_early_resp_mask, 1);
    note(rm.axi_split_tr_rp0.max_arburstlen, f.split_ar[0]);
    note(rm.axi_split_tr_rp0.max_awburstlen, f.split_aw[0]);
  endfunction

  function void note(uvm_reg_field fld, int v);
    prog_f.push_back(fld);
    prog_v.push_back(v);
  endfunction

  // Each programmed field reads its programmed value (kept=1) or its reset
  // value (kept=0).
  task check_config(bit kept, string why);
    foreach (prog_f[i]) begin
      uvm_reg_data_t exp = kept ? uvm_reg_data_t'(prog_v[i]) : prog_f[i].get_reset();
      check_field(prog_f[i], exp, "T1-L23", why);
    end
  endtask

  task setup(string wh);
    case (wh)
      "idle": check_traffic(num_txns);
      "traffic": begin
        traffic_nb(AOU_T1_BOTH_DIRS, num_txns);
        wait_cycles($urandom_range(600, 20));
        if (hold_rx) begin
          hold_ports(1'b1);
          wait_cycles(HOLD_RX);
        end
      end
      "activating": begin
        string sides[2] = '{"dut", "remote"};
        string sd = arg_str("act_side", "rand");
        sw_deactivate();
        ensure_link();
        open_handshake((sd == "rand") ? sides[$urandom_range(1)] : sd);
      end
      "deactivating": begin
        string sides[2] = '{"dut", "remote"};
        string sd = arg_str("act_side", "rand");
        check_traffic(num_txns);
        open_deactivation((sd == "rand") ? sides[$urandom_range(1)] : sd);
      end
      "queued": begin
        aou_t1_traffic_cfg p = aou_t1_traffic_cfg::named("short");
        sw_deactivate();
        cfg.l3_cfg.rx_depth[AOU_CC_WREQ] = 0;
        // A deactivation that failed leaves the DUT holding credit L3 must keep
        // counting; only a link that reached DISABLED starts from rx_depth.
        if (env.l3.model.lnk.state == AOU_LS_DISABLED) env.l3.model.crd.reset_link();
        sw_activate();
        p.wr_pct = 100;
        traffic_nb(AOU_T1_L2R, num_txns, p);
        queued = 1'b1;
        wait_cycles(500);
        // The next activation after the reset advertises WREQ credit again.
        cfg.l3_cfg.rx_depth[AOU_CC_WREQ] = 64;
      end
      default: `uvm_fatal(get_type_name(), {"unknown moment ", wh})
    endcase
  endtask

  // on: every M port refuses AW, W and AR and every S port B (+hold_rx).
  function void hold_ports(bit on);
    foreach (cfg.m_sub_cfg[r]) cfg.m_sub_cfg[r].hold_req = on;
    foreach (env.s_mgr[r]) env.s_mgr[r].drv.hold_b = on;
  endfunction

  task do_reset(string rs);
    int unsigned n_in = env.status.n_reset_in_hs[deact];
    if (!act_irq || rs == "apb") begin
      reset_core(rs);
    end else begin
      injected = 1'b0;
      watching = 1'b1;
      fork
        act_irq_in_window(rs == "sw");
        watch_stay_disabled();
      join_none
      reset_core(rs);
      watching = 1'b0;
      if (!injected)
        `uvm_fatal(get_type_name(), "+act_irq_in_reset: the reset window was never reached")
    end
    if (held != "" && rs != "sw" && env.status.n_reset_in_hs[deact] == n_in)
      `uvm_error(get_type_name(), $sformatf("the %s reset did not land inside the %s handshake",
                                            rs, deact ? "deactivation" : "activation"))
    if (deact) begin
      close_deactivation(rs == "apb");
      if (rs == "apb") begin
        sw_activate();
        return;
      end
    end
    close_handshake();
    if (rs == "apb") begin
      // I_PRESETN alone leaves the core and the AoU link running (integration guide 3.1.1);
      // a handshake in progress completes and withheld credit is granted
      // here, since no new activation will advertise it.
      env.status.wait_act_state(1'b1, cfg.act_timeout);
      if (!env.status.act_ok)
        `uvm_error(get_type_name(), "T1-L24: AoU not ENABLED after I_PRESETN alone")
      if (queued) begin
        for (int unsigned r = 0; r < cfg.n_rp; r++) begin
          aou_l3_overgrant_seq g = aou_l3_overgrant_seq::type_id::create("g");
          g.cls = AOU_CC_WREQ;
          g.rp = 2'(r);
          g.n = 64;
          g.start(p_sequencer.l3_sqr);
        end
      end
    end else if (act_irq) begin
      sw_activate(AOU_T1_BY_REMOTE);
    end else begin
      sw_activate();
    end
    queued = 1'b0;
  endtask

  // Holds the activation handshake open so the reset lands inside it (plan
  // 11.10): an ActivateReq has crossed and its ActivateAck has not.
  //   dut:    the DUT's ActivateReq (software's ACTIVATE_START), which the
  //           remote die does not answer; it still sends its own ActivateReq,
  //           which the DUT answers.
  //   remote: the remote die's ActivateReq, received by the DUT (it raises
  //           INT_ACTIVATE_START), whose ActivateAck the Adapter holds back:
  //           pl_trdy stays low (back-pressure, legal on FDI) until the reset.
  //           The DUT answers an ActivateReq at once in DISABLED or ACTIVATE
  //           (MAS activation flow), so only back-pressure keeps that window
  //           open long enough for software's reset path to land in it.
  //           Software services the interrupt as usual meanwhile.
  // Both unanswered at once is left to chance: the DUT, activating itself,
  // answers the remote die's ActivateReq within a few cycles, sooner than
  // software's reset path (it first quiesces APB) can reset it.
  // A remote die may take as long as it likes to answer; the hold lasts until
  // the reset asserts (up to 400 cycles plus software's reset path), far below
  // the DUT's ACK time-out (2^18 cycles at least,
  // LP_LINKRESET.ACK_TIME_OUT_VALUE), so no LinkReset is requested.
  task open_handshake(string side);
    int unsigned n = 0;
    int unsigned rises0 = irq_rises("INT_ACTIVATE_START");
    aou_link_ctrl lnk = env.l3.model.lnk;
    `uvm_info(get_type_name(), {"holding the activation handshake open: ", side,
                                " ActivateReq unanswered"}, UVM_LOW)
    held = side;
    case (side)
      "dut": begin
        cfg.l3_cfg.auto_ack = 1'b0;
        dut_activate(AOU_T1_BY_APB);
        while (!lnk.req_rcvd && n++ < cfg.act_timeout) wait_cycles(1);
      end
      "remote": begin
        hold_tx();
        fork
          release_at_reset();
        join_none
        lnk.request_activate();
        env.l3.model.kick();
        while (irq_rises("INT_ACTIVATE_START") == rises0 && n++ < cfg.act_timeout) wait_cycles(1);
      end
      default: `uvm_fatal(get_type_name(), {"unknown +act_side ", side})
    endcase
    if (n > cfg.act_timeout) begin
      if (side == "dut")
        `uvm_error(get_type_name(), "T1-L13: the DUT's ActivateReq never reached the remote die")
      else
        `uvm_error(get_type_name(), "T1-L05: no INT_ACTIVATE_START after a remote ActivateReq")
    end
    wait_cycles($urandom_range(400, 0));
  endtask

  // The same inside a deactivation, from ENABLED with the traffic done: a
  // DeactivateReq has crossed and its DeactivateAck has not.
  //   dut:    the DUT's (software's DEACTIVATE_START), which the remote die
  //           does not answer, nor does it send its own;
  //   remote: the remote die's, received by the DUT (INT_DEACTIVATE_START,
  //           which software answers with DEACTIVATE_START as usual), whose
  //           DeactivateAck the Adapter holds back until the reset.
  task open_deactivation(string side);
    int unsigned n = 0;
    int unsigned rises0 = irq_rises("INT_DEACTIVATE_START");
    aou_link_ctrl lnk = env.l3.model.lnk;
    `uvm_info(get_type_name(), {"holding the deactivation handshake open: ", side,
                                " DeactivateReq unanswered"}, UVM_LOW)
    held = side;
    deact = 1'b1;
    env.sw_isr.wait_idle();
    case (side)
      "dut": begin
        cfg.l3_cfg.auto_deactivate = 1'b0;
        cfg.l3_cfg.auto_deact_ack = 1'b0;
        env.sw_isr.quiesce();
        env.sw_isr.write_start(1'b0);
        while (!lnk.dreq_rcvd && n++ < cfg.act_timeout) wait_cycles(1);
      end
      "remote": begin
        bit ok;
        hold_tx();
        fork
          release_at_reset();
        join_none
        lnk.request_deactivate();
        env.l3.model.maybe_release_deact();
        env.l3.model.kick();
        while (irq_rises("INT_DEACTIVATE_START") == rises0 && n++ < cfg.act_timeout)
          wait_cycles(1);
        // The DUT keeps DEACTIVATE_START through I_PRESETN alone, and needs it
        // to finish.
        poll(p_sequencer.regs.aou_init.deactivate_start, 1, ok);
        if (!ok)
          `uvm_error(get_type_name(), "software set no DEACTIVATE_START on INT_DEACTIVATE_START")
      end
      default: `uvm_fatal(get_type_name(), {"unknown +act_side ", side})
    endcase
    if (n > cfg.act_timeout) begin
      if (side == "dut")
        `uvm_error(get_type_name(), "T1-L13: the DUT's DeactivateReq never reached the remote die")
      else
        `uvm_error(get_type_name(), "T1-L06: no INT_DEACTIVATE_START after a remote DeactivateReq")
    end
    wait_cycles($urandom_range(400, 0));
  endtask

  // After the reset: the remote die answers again. A core reset ended the
  // deactivation. I_PRESETN alone did not (kept = 1): it completes, both sides
  // reach DISABLED, and software, whose service the reset cancelled, clears
  // INT_DEACTIVATE_START and lets its managers issue again.
  task close_deactivation(bit kept);
    aou_link_ctrl lnk = env.l3.model.lnk;
    if (held == "remote") begin
      release_tx();
    end else begin
      cfg.l3_cfg.auto_deactivate = 1'b1;
      cfg.l3_cfg.auto_deact_ack = 1'b1;
      if (kept) begin
        lnk.answer_deact_req();
        env.l3.model.maybe_release_deact();
        env.l3.model.kick();
      end
    end
    held = "";
    deact = 1'b0;
    if (!kept) return;
    fork
      wait_l3(AOU_LS_DISABLED, cfg.act_timeout);
      env.status.wait_act_state(1'b0, cfg.act_timeout);
    join
    if (!l3_ok || !env.status.act_ok)
      `uvm_error(get_type_name(), "T1-L24: the deactivation did not complete after I_PRESETN alone")
    if (env.status.vif.mon_cb.int_deactivate_start === 1'b1)
      wr(p_sequencer.regs.aou_init.int_deactivate_start, 1);
    env.sw_isr.hold_requests(1'b0);
  endtask

  // The Adapter takes the DUT's flits again once a reset asserts or the link
  // goes down (the software reset's recovery takes it down first).
  protected task release_at_reset();
    do wait_cycles(1);
    while (env.rst.vif.core_rst_n === 1'b1 && env.rst.vif.prst_n === 1'b1 && link_is_up());
    release_tx();
  endtask

  // After the reset: the remote die answers again. A handshake the reset left
  // running (I_PRESETN alone keeps the core and the link) then completes: the
  // remote die sends the ActivateAck it held, and software services an
  // INT_ACTIVATE_START still pending (the reset cancelled its service).
  task close_handshake();
    aou_link_ctrl lnk = env.l3.model.lnk;
    if (held == "") return;
    if (held == "remote") begin
      release_tx();
      if (env.status.vif.mon_cb.int_activate_start === 1'b1) env.status.act_start_ev.trigger();
    end else begin
      cfg.l3_cfg.auto_ack = 1'b1;
      if (lnk.state == AOU_LS_ACTIVATE && lnk.req_rcvd && !lnk.ack_sent) begin
        lnk.queue_op(AOU_ACT_ACK);
        env.l3.model.kick();
      end
    end
    held = "";
  endtask

  // The reset itself; after a core reset software checks the registers,
  // reprograms and has the link up, ready to activate.
  task reset_core(string rs);
    case (rs)
      "sw": begin
        recover(null, 1'b0);
        check_config(1'b0, "after AOU_SW_RESET");
        program_cfg(f);
      end
      "core": begin
        hard_reset(AOU_T1_RST_CORE, 1'b0);
        check_config(1'b0, "I_RESETN resets the registers");
        program_cfg(f);
        link_up();
      end
      "apb": begin
        hard_reset(AOU_T1_RST_APB, 1'b0);
        check_config(1'b1, "I_PRESETN alone keeps the registers");
      end
      "both": begin
        hard_reset(AOU_T1_RST_BOTH, 1'b0);
        check_config(1'b0, "after both resets");
        program_cfg(f);
        link_up();
      end
      default: `uvm_fatal(get_type_name(), {"unknown reset ", rs})
    endcase
  endtask

  // The INT_ACTIVATE_START rise software sees inside the reset window (see the
  // header): for AOU_SW_RESET once its APB write is on the bus, so a service
  // write would queue behind it; for I_RESETN as it falls, while the reset agent
  // holds APB writes. The event is the one the status watcher fires on a real
  // rise of the pin.
  protected task act_irq_in_window(bit sw);
    if (sw) begin
      uvm_reg_addr_t con0 = p_sequencer.regs.aou_con0.get_address();
      int unsigned b = p_sequencer.regs.aou_con0.aou_sw_reset.get_lsb_pos();
      do @(env.apb.cfg.vif.mon_cb);
      while (env.apb.cfg.vif.mon_cb.psel !== 1'b1 || env.apb.cfg.vif.mon_cb.pwrite !== 1'b1 ||
             uvm_reg_addr_t'(env.apb.cfg.vif.mon_cb.paddr) != con0 ||
             env.apb.cfg.vif.mon_cb.pwdata[b] !== 1'b1);
    end else begin
      @(negedge env.rst.vif.rst_n);
    end
    `uvm_info(get_type_name(), $sformatf("INT_ACTIVATE_START event inside the %s window",
                                         sw ? "AOU_SW_RESET" : "I_RESETN"), UVM_LOW)
    env.status.act_start_ev.trigger();
    injected = 1'b1;
  endtask

  // T1-L59: from the core reset until software has reprogrammed it, the
  // DUT stays DISABLED: no ACTIVATE_START write from before the reset reached
  // the new core. Watches the DUT's DISABLED status output every core clock
  // out of reset, from the end of the core reset while watching is set.
  protected task watch_stay_disabled();
    int unsigned n = 0;
    @(posedge env.rst.vif.core_rst_n);
    do begin
      @(env.status.vif.mon_cb);
      if (!watching) return;
      if (++n > cfg.act_timeout) begin
        `uvm_error(get_type_name(), "T1-L59: DUT not DISABLED after the core reset")
        return;
      end
    end while (env.status.vif.mon_cb.act_st_disabled !== 1'b1);
    while (watching) begin
      @(env.status.vif.mon_cb);
      // A second core reset (the system's, on the link loss) may come first.
      if (watching && env.rst.vif.mon_cb.core_rst_n === 1'b1 &&
          env.status.vif.mon_cb.act_st_disabled !== 1'b1) begin
        `uvm_error(get_type_name(), {"T1-L59: the DUT left DISABLED after a core reset before ",
                   "software activated it (an ACTIVATE_START write reached the new core)"})
        return;
      end
    end
  endtask
endclass
