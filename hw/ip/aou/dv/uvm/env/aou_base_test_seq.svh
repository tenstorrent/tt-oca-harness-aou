// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Base of every T1 virtual sequence (docs/AOU_TB_ARCH.adoc, "Base virtual
// sequence"), on the shared library's ocah_sequence: scenario_seed,
// random_count and loop_index are set by aou_base_test when it starts a
// scenario pass (run_single_scenario / run_looped_scenario); a body that
// wants its draws replayable from them calls seed_scenario_rng() first
// (aou_sanity_test_seq does; the older virtual sequences draw from the
// simulator seed as before). Subclasses compose the helper tasks in body();
// the default body brings the link up, activates, runs random traffic both
// ways and drains. Helper failures are UVM_ERRORs whose message starts with
// a T1-V rule ID.
class aou_base_test_seq extends ocah_sequence;
  `uvm_object_utils(aou_base_test_seq)
  `uvm_declare_p_sequencer(aou_t1_vseqr)

  aou_t1_env     env;
  aou_t1_env_cfg cfg;
  int unsigned   num_txns = 100;

  protected int unsigned n_traffic;
  protected uvm_event    traffic_ev;
  protected bit          paused;
  // The S-port managers' response holds and AW-ahead depth (the seed's draw,
  // or what the test set) from before the traffic calls with their own timing
  // in progress (n_timed): applying a timing profile clears them.
  protected bit          sv_b_hold[AOU_RP_MAX];
  protected bit          sv_r_hold[AOU_RP_MAX];
  protected int unsigned sv_aw_ahead[AOU_RP_MAX];
  protected int unsigned n_timed;
  // Results of the wait helpers (tasks cannot write outputs after waiting on
  // every simulator).
  bit                    link_ok;
  bit                    l3_ok;
  bit                    rx_hold_ok;
  int unsigned           n_sysrst;    // system resets on an FDI link-down (sys_reset())
  bit                    sysrst_done; // the last relink() reset both dies
  protected aou_t1_feature_cfg last_prog; // the last program_cfg(), reapplied after a reset
  protected int                feat_epoch = -1; // env.n_core_resets when the draw was programmed
  protected int unsigned       n_en_prog;       // env.status.n_enabled then, or at the last redraw
  // INT_FDI_LINK_DOWN bookkeeping (expect_link_down()).
  bit                    link_down_masked;  // the test set INT_FDI_LINK_DOWN_MASK
  protected int unsigned n_ld_min;          // link-downs that found AoU in use
  protected int unsigned n_ld_max;          // link-downs
  protected bit          ld_expected;       // the last link-down found AoU in use
  // Longest wait from the AOU_SW_RESET write to the core reset (sw_reset()); the
  // DUT may first wait for its AXI handshakes to complete.
  localparam int unsigned SW_RESET_WAIT_CYCLES = 10000;

  function new(string name = "aou_base_test_seq");
    super.new(name);
    traffic_ev = new("traffic_ev");
  endfunction

  // The env and its cfg come from the virtual sequencer; the test's
  // plumb_scenario_seq() sets the same handles before start() for a scenario
  // pass, and pre_body keeps them for a sequence started any other way.
  task pre_body();
    if (env == null) env = p_sequencer.env;
    cfg = env.cfg;
  endtask

  task body();
    link_up();
    activate(AOU_T1_BY_RANDOM, AOU_T1_ORDER_RANDOM);
    traffic(AOU_T1_BOTH_DIRS, num_txns, null);
    drain();
  endtask

  // ---------------------------------------------------------------------
  // Utilities
  // ---------------------------------------------------------------------
  task wait_cycles(int unsigned n);
    repeat (n) @(env.lsm_vif.mon_cb);
  endtask

  function bit link_is_up();
    return env.brg_vif.mon_cb.fdi_link_up === 1'b1 && env.lsm.drv.link_active;
  endfunction

  // Waits up to `timeout` cycles for the link; link_ok = 0 on time-out.
  task wait_link(int unsigned timeout);
    int unsigned n = 0;
    link_ok = 1'b1;
    while (!link_is_up()) begin
      @(env.lsm_vif.mon_cb);
      if (++n >= timeout) begin
        link_ok = 1'b0;
        return;
      end
    end
  endtask

  // Waits for the L3 link state; l3_ok = 0 on time-out.
  task wait_l3(aou_link_state_e s, int unsigned timeout);
    l3_ok = 1'b0;
    fork
      begin
        fork
          begin
            env.l3.wait_state(s);
            l3_ok = 1'b1;
          end
          wait_cycles(timeout);
        join_any
        disable fork;
      end
    join
  endtask

  function void prep_reg(aou_reg_base_seq s);
    s.rm = p_sequencer.regs;
    s.apb_sqr = p_sequencer.apb_sqr;
  endfunction

  task write_field(uvm_reg_field f, uvm_reg_data_t value);
    aou_t1_field_seq s = aou_t1_field_seq::type_id::create("field");
    prep_reg(s);
    s.f = f;
    s.value = value;
    s.start(null);
  endtask

  // ---------------------------------------------------------------------
  // link_up: L2 bringup to Active
  // ---------------------------------------------------------------------
  task link_up();
    env.rst.wait_released();
    wait_link(cfg.link_timeout / 4);
    if (!link_ok) begin
      // With pl_clk_req released during bringup the DUT waits in WAIT_PRESENCE
      // for its software pin.
      `uvm_info(get_type_name(), "link not up yet: pulsing I_SW_ACTIVATE_START", UVM_LOW)
      env.fdi_layer.pulse_sw(LSM_SW_ACTIVATE, 2);
      wait_link(cfg.link_timeout);
    end
    if (!link_ok) `uvm_error(get_type_name(), "T1-V01: FDI link not Active after bringup")
    else `uvm_info(get_type_name(), "FDI link Active", UVM_LOW)
    program_static_cfg();
  endtask

  // ---------------------------------------------------------------------
  // activate / deactivate
  // ---------------------------------------------------------------------
  function aou_t1_who_e pick_who(aou_t1_who_e who);
    int unsigned r = $urandom_range(4);
    if (who != AOU_T1_BY_RANDOM) return who;
    // Weights 2:1:2 (no return inside randcase: CODING_GUIDELINES).
    if (r < 2) return AOU_T1_BY_APB;
    if (r == 2) return AOU_T1_BY_REMOTE;
    return AOU_T1_BY_BOTH;
  endfunction

  function aou_t1_order_e pick_order(aou_t1_order_e order);
    if (order != AOU_T1_ORDER_RANDOM) return order;
    return aou_t1_order_e'($urandom_range(2));
  endfunction

  task dut_activate(aou_t1_who_e who);
    release_after_reset();
    if (who == AOU_T1_BY_PIN) begin
      env.fdi_layer.pulse_sw(LSM_SW_ACTIVATE, 2);
    end else begin
      // Through the software model, so its later AOU_INIT writes keep the bit.
      env.sw_isr.write_start(1'b1);
    end
  endtask

  // Starts activation from the DUT side (APB or pin), the remote side (L3)
  // or both in the given order, then waits until both report ENABLED.
  task activate(aou_t1_who_e who = AOU_T1_BY_APB, aou_t1_order_e order = AOU_T1_DUT_FIRST);
    int unsigned gap = $urandom_range(200);
    who = pick_who(who);
    order = pick_order(order);
    env.sw_isr.wait_idle();
    program_static_cfg();
    if (!link_is_up()) begin
      // A link an earlier event left down (a deactivation never takes it
      // down): the Adapter (L2) resets and brings it up again.
      `uvm_info(get_type_name(), "link down before activation: Adapter LinkReset and bringup",
                UVM_LOW)
      relink();
    end
    release_after_reset();
    `uvm_info(get_type_name(), $sformatf("activate: %s %s gap=%0d", who.name(), order.name(),
                                         gap), UVM_LOW)
    case (who)
      AOU_T1_BY_REMOTE: env.l3.model.lnk.request_activate();
      AOU_T1_BY_BOTH: begin
        case (order)
          AOU_T1_DUT_FIRST: begin
            dut_activate(AOU_T1_BY_APB);
            wait_cycles(gap);
            env.l3.model.lnk.request_activate();
          end
          AOU_T1_REMOTE_FIRST: begin
            env.l3.model.lnk.request_activate();
            env.l3.model.kick();
            wait_cycles(gap);
            dut_activate(AOU_T1_BY_APB);
          end
          default: begin
            fork
              dut_activate(AOU_T1_BY_APB);
              env.l3.model.lnk.request_activate();
            join
          end
        endcase
      end
      default: dut_activate(who);
    endcase
    env.l3.model.kick();
    wait_activated();
  endtask

  // Waits until both sides report ENABLED after a start.
  task wait_activated();
    fork
      wait_l3(AOU_LS_ENABLED, cfg.act_timeout);
      env.status.wait_act_state(1'b1, cfg.act_timeout);
    join
    if (!l3_ok)
      `uvm_error(get_type_name(), $sformatf("T1-V02: remote (L3) not ENABLED: %s",
                                            env.l3.model.lnk.state.name()))
    if (!env.status.act_ok)
      `uvm_error(get_type_name(), "T1-V03: DUT not ENABLED (activate_state_enabled)")
    if (l3_ok && env.status.act_ok) begin
      `uvm_info(get_type_name(), "activation complete", UVM_LOW)
      env.stim.sample_features(1'b1, env.n_core_resets);
    end
  endtask

  // Software's static configuration for the seed: the RP mapping and the drawn
  // features, written at bring-up, after a core reset and before every
  // activation the test starts, including one started with the link down
  // (MAS, software operation: the RP mapping must be programmed before
  // ACTIVATE_START is set; 3.10: both dies' DEST_RP must agree before
  // activation). The remote model is built from the drawn mapping, so a DUT
  // left at the reset mapping would disagree with it on the remote RPs. Each
  // part writes only while the DUT is DISABLED with nothing outstanding, and
  // only when the registers do not hold the values already, so calling this
  // again is harmless. A reactivation may first draw them again.
  task program_static_cfg();
    redraw_static_cfg();
    program_bad_rp_map();
    program_rp_map();
    program_features();
  endtask

  // Before a reactivation of a test that allows it (cfg.redraw_en): new values
  // for the RP mapping, DEST_RP, splitter, aggregator and QoS arbitration on a
  // share of them (cfg.redraw_static()), so state the DUT kept from the old
  // values shows without a reset in between. Once per completed activation since
  // the values were last programmed, and only after a deactivation completed on
  // both dies with nothing queued or outstanding on either (MAS 3.10.1, 7.1).
  // The values written here also replace the seed's: a later core reset is
  // followed by these. The mapping goes out in program_rp_map().
  task redraw_static_cfg();
    aou_t1_feature_cfg v;
    string             why;
    if (!cfg.redraw_en || !cfg.feat_draw || feat_epoch != int'(env.n_core_resets) ||
        env.status.n_enabled == n_en_prog)
      return;
    if (!env.status.disabled || env.l3.model.lnk.state != AOU_LS_DISABLED || n_traffic != 0 ||
        env.outstanding(why) != 0)
      return;
    n_en_prog = env.status.n_enabled;
    v = cfg.redraw_static();
    if (v == null) return;
    env.rmgr.follow_dest_rp();
    write_cfg(v);
  endtask

  // +rp_map_bad (cfg.rp_map_bad): once per test, an invalid mapping for that
  // many core cycles, then the register's previous value back; the seed's own
  // mapping follows in program_rp_map(). One port's select is RP_COUNT or
  // above, the others a lane below it. Only RP_COUNT 2 and 3 have an invalid
  // select (MAS 3.10.3, Misconfiguration Behavior; RDL ASYMMETRIC_RP_PROC_CON);
  // written, like every mapping, while the DUT is DISABLED with no S-port
  // transaction outstanding. The port and the selects come from a stream of
  // their own ("rp_map_bad"), so the rest of the seed's traffic stays as it
  // was. aou_base_test reports a test that ends without it applied
  // (env.rp_map_bad_done).
  task program_bad_rp_map();
    aou_reg_rp_map_seq s;
    aou_t1_draw        d;
    bit [8:0]          old;
    bit [8:0]          v = 9'h001;
    int unsigned       bad_port;
    if (cfg.rp_map_bad == 0 || env.rp_map_bad_done || !(cfg.n_rp inside {2, 3})) return;
    if (!env.status.disabled || s_port_busy()) return;
    env.rp_map_bad_done = 1'b1;
    d = new("rp_map_bad");
    old = 9'(p_sequencer.regs.asymmetric_rp_proc_con.get_mirrored_value());
    bad_port = d.below(cfg.n_rp);
    for (int unsigned r = 0; r < 4; r++)
      v[1 + 2 * r +: 2] = (r == bad_port) ? 2'(d.in_range(3, cfg.n_rp)) : 2'(d.below(cfg.n_rp));
    `uvm_info(get_type_name(), $sformatf({"invalid asymmetric RP mapping for %0d cycles: ",
                                          "ASYMMETRIC_RP_PROC_CON = %0h"}, cfg.rp_map_bad, v),
              UVM_LOW)
    s = aou_reg_rp_map_seq::type_id::create("s");
    prep_reg(s);
    s.value = v;
    s.start(null);
    wait_cycles(cfg.rp_map_bad);
    s = aou_reg_rp_map_seq::type_id::create("s");
    prep_reg(s);
    s.value = old;
    s.start(null);
  endtask

  // The seed's asymmetric RP mapping (cfg.rp_map), written while the DUT is
  // DISABLED with no S-port transaction outstanding, and only when the
  // register does not hold it: at bring-up and before activation, so before the
  // first traffic and again after a reset returned it to its reset value with
  // every transaction gone (MAS 3.10.1: static configuration, programmed with
  // no AXI traffic outstanding). A test that queues requests before its first
  // activation keeps the mapping it had.
  task program_rp_map();
    aou_reg_rp_map_seq s;
    uvm_reg_data_t     v = uvm_reg_data_t'(cfg.rp_map);
    if (cfg.rp_map < 0 || !env.status.disabled) return;
    if (p_sequencer.regs.asymmetric_rp_proc_con.get_mirrored_value() == v) return;
    if (s_port_busy()) return;
    s = aou_reg_rp_map_seq::type_id::create("s");
    prep_reg(s);
    s.value = 9'(cfg.rp_map);
    `uvm_info(get_type_name(), $sformatf("asymmetric RP mapping: ASYMMETRIC_RP_PROC_CON = %0h",
                                         cfg.rp_map), UVM_LOW)
    s.start(null);
  endtask

  // An S-port transaction is outstanding: one on the bus, or, unless software
  // holds the local managers (they cannot issue it), one queued for it.
  protected function bit s_port_busy();
    foreach (env.s_mgr[r])
      if ((env.sw_isr.held ? env.s_mgr[r].drv.issued() : env.s_mgr[r].drv.outstanding()) != 0)
        return 1'b1;
    return 1'b0;
  endfunction

  // Orderly (or, by APB, forced) deactivation from the DUT, the remote side
  // or both; waits for DISABLED on both sides. New local requests are held
  // from before DEACTIVATE_START until DISABLED.
  task deactivate(aou_t1_who_e who = AOU_T1_BY_APB, bit forced = 1'b0);
    int unsigned g, n0;
    // Wait for a running service of the software model (an activation the
    // remote die started, say), as activate() does. DEACTIVATE_START below
    // is written through the software model, so every later AOU_INIT write
    // of its own, an interrupt clear included, keeps the bit.
    env.sw_isr.wait_idle();
    // Software's poll below belongs to this deactivation: a reset from here
    // on (cancel()) or a DISABLED entry from here on ends it.
    g = env.sw_isr.generation();
    n0 = env.status.n_disabled;
    who = pick_who(who);
    `uvm_info(get_type_name(), $sformatf("deactivate: %s forced=%0b", who.name(), forced),
              UVM_LOW)
    env.stim.sample_features(1'b0, env.n_core_resets);
    // The remote request goes first: an APB access takes long enough for the
    // whole handshake to finish, and a request made in DISABLED would linger
    // until the next activation.
    if (who inside {AOU_T1_BY_REMOTE, AOU_T1_BY_BOTH} && env.l3.model.lnk.state == AOU_LS_ENABLED)
    begin
      env.l3.model.lnk.request_deactivate();
      env.l3.model.maybe_release_deact();
      env.l3.model.kick();
    end
    // The local software stops issuing first (MAS 7.3.5; env.sw_isr does the
    // same when the remote die starts). A forced deactivation is not the
    // DEACTIVATE_START flow and leaves traffic alone.
    if (who != AOU_T1_BY_REMOTE && !forced) env.sw_isr.quiesce();
    // Deactivation has no pin (only I_SW_ACTIVATE_START exists), so BY_PIN
    // deactivates through the register like BY_APB.
    if (who != AOU_T1_BY_REMOTE && !forced) begin
      env.sw_isr.write_start(1'b0);
    end else if (who != AOU_T1_BY_REMOTE) begin
      aou_reg_activation_seq s = aou_reg_activation_seq::type_id::create("deact");
      prep_reg(s);
      s.wait_done = 1'b0;
      s.op = AOU_REG_FORCE_DEACTIVATE;
      s.start(null);
    end
    env.l3.model.maybe_release_deact();
    env.l3.model.kick();
    // In a local, non-forced deactivation software polls AOU_INIT meanwhile
    // (MAS 7.3.6 PM entry sequence; env.sw_isr does the same for a deactivation
    // the remote die starts). The join waits for every branch it starts, so a
    // deactivation that never completes is reported once act_timeout has
    // passed, or the poll's bound (state_timeout cycles of gaps) if the poll
    // runs and that is longer.
    fork
      wait_l3(AOU_LS_DISABLED, cfg.act_timeout);
      env.status.wait_act_state(1'b0, cfg.act_timeout);
      if (who != AOU_T1_BY_REMOTE && !forced) env.sw_isr.poll_deact_status(g, n0);
    join
    if (!l3_ok)
      `uvm_error(get_type_name(), $sformatf("T1-V04: remote (L3) not DISABLED: %s",
                                            env.l3.model.lnk.state.name()))
    if (!env.status.act_ok)
      `uvm_error(get_type_name(), "T1-V05: DUT not DISABLED (activate_state_disabled)")
    env.sw_isr.hold_requests(1'b0);
    // Let the local software finish (it clears INT_DEACTIVATE_START) and the
    // DUT's bringup controller react to the deactivation (it may drop wake
    // and leave the link to the Adapter).
    env.sw_isr.wait_idle();
    wait_cycles(32);
  endtask

  // ---------------------------------------------------------------------
  // program_cfg (the API's program(); "program" is an SV keyword): DUT features
  // through the register sequences
  // ---------------------------------------------------------------------
  task program_cfg(aou_t1_feature_cfg f);
    aou_t1_feature_cfg undo = undo_draw(f);
    cfg.pin(f);
    last_prog = f;
    if (undo != null) write_cfg(undo);
    write_cfg(f);
  endtask

  // A test that sets part of the QoS, low-power or time-out group takes the
  // whole group from the draw (aou_t1_env_cfg::pin()): the drawn fields it
  // leaves alone return to their reset values (RDL), if the draw wrote them.
  protected function aou_t1_feature_cfg undo_draw(aou_t1_feature_cfg f);
    aou_t1_feature_cfg d = cfg.feat;
    aou_t1_feature_cfg u;
    if (feat_epoch != int'(env.n_core_resets)) return null;
    u = aou_t1_feature_cfg::type_id::create("u");
    if (f.any_qos()) begin
      if (d.arb_mode >= 0 && f.arb_mode < 0) u.arb_mode = aou_t1_feature_cfg::RST_ARB_MODE;
      foreach (d.rp_prior[r]) if (d.rp_prior[r] >= 0 && f.rp_prior[r] < 0) u.rp_prior[r] = r;
      if (d.qos_to_hp >= 0 && f.qos_to_hp < 0) u.qos_to_hp = aou_t1_feature_cfg::RST_QOS_TO_HP;
      if (d.qos_to_np >= 0 && f.qos_to_np < 0) u.qos_to_np = aou_t1_feature_cfg::RST_QOS_TO_NP;
      if (d.timer_threshold >= 0 && f.timer_threshold < 0)
        u.timer_threshold = aou_t1_feature_cfg::RST_TIMER_THRESHOLD;
      if (d.timer_resolution >= 0 && f.timer_resolution < 0)
        u.timer_resolution = aou_t1_feature_cfg::RST_TIMER_RESOLUTION;
    end
    if ((f.lp_mode >= 0 || f.lp_threshold >= 0) && env.status.disabled) begin
      if (d.lp_mode >= 0 && f.lp_mode < 0) u.lp_mode = aou_t1_feature_cfg::RST_LP_MODE;
      if (d.lp_threshold >= 0 && f.lp_threshold < 0)
        u.lp_threshold = aou_t1_feature_cfg::RST_LP_THRESHOLD;
    end
    if (f.any_timeout()) begin
      if (d.ack_timeout >= 0 && f.ack_timeout < 0)
        u.ack_timeout = aou_t1_feature_cfg::RST_ACK_TIMEOUT;
      if (d.msgcredit_timeout >= 0 && f.msgcredit_timeout < 0)
        u.msgcredit_timeout = aou_t1_feature_cfg::RST_MSGCREDIT_TIMEOUT;
      if (d.deactivate_timeout >= 0 && f.deactivate_timeout < 0)
        u.deactivate_timeout = aou_t1_feature_cfg::RST_DEACTIVATE_TIMEOUT;
    end
    return u;
  endfunction

  // The seed's drawn features (cfg.feat, aou_t1_env_cfg::draw_features()), once
  // after bring-up and once after every core reset, which returned them to
  // their reset values: while the DUT is DISABLED with no S-port transaction
  // outstanding (static configuration, MAS 7.1), before the activation that
  // follows. Fields a test set itself are not in cfg.feat.
  task program_features();
    if (!cfg.feat_draw || feat_epoch == int'(env.n_core_resets) || !env.status.disabled) return;
    if (s_port_busy()) return;
    feat_epoch = int'(env.n_core_resets);
    n_en_prog = env.status.n_enabled;
    `uvm_info(get_type_name(), {"features: ", cfg.feat_summary()}, UVM_LOW)
    write_cfg(cfg.feat);
  endtask

  protected task write_cfg(aou_t1_feature_cfg f);
    // The threshold first, so a watchdog enabled below counts against it.
    if (f.wdt_threshold >= 0)
      write_field(p_sequencer.regs.write_early_response_wdt_ctl.wdt_threshold,
                  uvm_reg_data_t'(f.wdt_threshold));
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      if (f.split_ar[r] >= 0 || f.split_aw[r] >= 0) begin
        aou_reg_split_seq s = aou_reg_split_seq::type_id::create("split");
        prep_reg(s);
        s.rp = r;
        s.max_arburstlen = f.split_ar[r];
        s.max_awburstlen = f.split_aw[r];
        s.start(null);
      end
      if (f.aggregator[r] >= 0) begin
        aou_reg_aggregator_seq s = aou_reg_aggregator_seq::type_id::create("agg");
        prep_reg(s);
        s.rp = r;
        s.enable = f.aggregator[r];
        s.start(null);
      end
      if (f.early_resp[r] >= 0 || f.wdt_en[r] >= 0 || f.early_always[r] >= 0) begin
        aou_reg_early_resp_seq s = aou_reg_early_resp_seq::type_id::create("early");
        prep_reg(s);
        s.rp = r;
        s.enable = f.early_resp[r];
        s.wdt_en = f.wdt_en[r];
        s.always_en = f.early_always[r];
        s.start(null);
      end
      if (f.dest_rp[r] >= 0) begin
        aou_reg_dest_rp_seq s = aou_reg_dest_rp_seq::type_id::create("dest");
        prep_reg(s);
        s.rp = r;
        s.dest = f.dest_rp[r];
        s.start(null);
      end
      // MAS 7.2.2: written while the activation FSM is DISABLED, before any AXI
      // traffic, as program_features() and a test's program_cfg() are.
      if (f.slv_id_chk[r] >= 0)
        write_field(p_sequencer.regs.get_reg_by_name($sformatf("axi_slv_id_mismatch_err_rp%0d", r))
                        .get_field_by_name("axi_slv_id_mismatch_en"),
                    uvm_reg_data_t'(f.slv_id_chk[r]));
      if (f.error_info_access[r] >= 0) begin
        aou_reg_error_info_seq s = aou_reg_error_info_seq::type_id::create("einfo");
        prep_reg(s);
        s.rp = r;
        s.access_en = f.error_info_access[r];
        s.start(null);
      end
    end
    if (f.any_qos()) begin
      aou_reg_qos_seq s = aou_reg_qos_seq::type_id::create("qos");
      prep_reg(s);
      s.arb_mode = f.arb_mode;
      s.rp_prior = f.rp_prior;
      s.qos_to_hp = f.qos_to_hp;
      s.qos_to_np = f.qos_to_np;
      s.timer_threshold = f.timer_threshold;
      s.timer_resolution = f.timer_resolution;
      s.start(null);
    end
    if (f.lp_mode >= 0 || f.lp_threshold >= 0) begin
      aou_reg_lp_mode_seq s = aou_reg_lp_mode_seq::type_id::create("lp");
      // Static configuration (MAS software-operation 7.1, T1-LP03): only while
      // the DUT is DISABLED. A test that gets here on a live link is wrong, and
      // the rest of its run would exercise an illegal state, so stop it.
      if (!env.status.disabled) begin
        string st = env.status.enabled ? "ENABLED" : "activating or deactivating";
        `uvm_fatal(get_type_name(), $sformatf(
                   {"TX_LP_MODE/THRESHOLD programmed while the DUT is %s; LP mode is static ",
                    "configuration, program it before activation or after deactivation"}, st))
      end
      prep_reg(s);
      s.enable = f.lp_mode;
      s.threshold = f.lp_threshold;
      s.start(null);
      // With a heartbeat threshold T the idle DUT sends one flit per T+1 cycles
      // after the last, each carrying one RP's floor-encoded MsgCredit (MAS 7.1,
      // AoU v0.7 6.4), so returning a class takes several flits per RP.
      if (f.lp_mode > 0 && f.lp_threshold > 0) begin
        int unsigned need = cfg.l3_cfg.rp_count * 12 *
                            (f.lp_threshold + 1 + cfg.fdi_cfg[0].bpf());
        if (need > cfg.l3_cfg.cred_return_cycles) cfg.l3_cfg.cred_return_cycles = need;
      end
    end
    if (f.any_mask()) begin
      aou_reg_int_mask_seq s = aou_reg_int_mask_seq::type_id::create("mask");
      prep_reg(s);
      s.early_resp = f.mask_early_resp;
      s.msgcredit_timeout = f.mask_msgcredit_timeout;
      s.invalid_actmsg = f.mask_invalid_actmsg;
      s.deact_ack = f.mask_deact_ack;
      s.act_ack = f.mask_act_ack;
      s.fdi_link_down = f.mask_fdi_link_down;
      s.early_wdt = f.mask_early_wdt;
      s.start(null);
    end
    if (f.any_timeout()) begin
      aou_reg_timeout_seq s = aou_reg_timeout_seq::type_id::create("tmo");
      prep_reg(s);
      s.msgcredit = f.msgcredit_timeout;
      s.ack = f.ack_timeout;
      s.deactivate = f.deactivate_timeout;
      s.start(null);
    end
  endtask

  // The profile the remote die announces for its RP rp (its own configuration;
  // the DUT stores it in PROFILE_RMT_RPn on each accepted ActivateReq). Takes
  // effect at the remote's next ActivateReq. The DUT's own side has no knob:
  // it announces the Basic Profile (PROFILE_CFG_RPn read-only 0/0/0, AOU-R12).
  function void remote_profile(int unsigned rp, bit [4:0] id, bit [4:0] rev, bit [15:0] opt);
    cfg.l3_cfg.profile_id[rp] = id;
    cfg.l3_cfg.profile_rev[rp] = rev;
    cfg.l3_cfg.profile_opt[rp] = opt;
  endfunction

  // TX low-power mode. Static configuration: call it only while the DUT is
  // DISABLED (before activation, or after a deactivation has completed).
  task lp_mode(bit en, int threshold = -1);
    aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("lp");
    f.lp_mode = int'(en);
    f.lp_threshold = threshold;
    program_cfg(f);
  endtask

  // Back-pressure on the DUT's TX: pl_trdy low from the next flit boundary on
  // every PHY until release_tx(), so the DUT's requests back up behind its
  // flit buffer and arbiters. Returns once the hold is in force.
  task hold_tx();
    foreach (cfg.fdi_cfg[p]) cfg.fdi_cfg[p].tx_hold = 1'b1;
    repeat (cfg.fdi_cfg[0].bpf() + 2) @(env.lsm_vif.mon_cb);
  endtask

  task release_tx();
    foreach (cfg.fdi_cfg[p]) cfg.fdi_cfg[p].tx_hold = 1'b0;
  endtask

  // Stops the Adapter's flits toward the DUT at a known place until
  // release_rx(): before the first beat of the next flit (UCIE_RX_HOLD_START),
  // between the two 128 B halves of a flit (UCIE_RX_HOLD_HALF) or between two
  // beats of a half (UCIE_RX_HOLD_IN_HALF); the last two are bubbles (the
  // Adapter may insert bubbles within a flit, UCIe r3.0 10.2.4). On the PHY
  // the DUT follows. Returns with rx_hold_ok set once the stream stands
  // there, which for START includes having no flit to deliver; rx_hold_ok is
  // 0 when it has not got there after `timeout` cycles (no flit left to stop
  // in, or an FDI width whose flits have no such place: ucie_fdi_cfg::rx_hold).
  task hold_rx(ucie_fdi_rx_hold_e where, int unsigned timeout = 5000);
    ucie_fdi_cfg fc = cfg.fdi_cfg[cfg.lsm_cfg.active_phy];
    int unsigned n = 0;
    fc.rx_hold = where;
    while (!rx_stands(fc) && n++ < timeout) @(env.lsm_vif.mon_cb);
    rx_hold_ok = rx_stands(fc);
  endtask

  protected function bit rx_stands(ucie_fdi_cfg fc);
    return fc.gate.rx_held || (fc.rx_hold == UCIE_RX_HOLD_START && !fc.gate.rx_busy);
  endfunction

  function void release_rx();
    cfg.fdi_cfg[cfg.lsm_cfg.active_phy].rx_hold = UCIE_RX_HOLD_OFF;
  endfunction

  // The remote die's counterpart: L3 holds back every credited message (Misc
  // still goes) until release_remote_tx(), then packs the backlog densely.
  function void hold_remote_tx();
    cfg.l3_cfg.pol.hold_credited = 1'b1;
  endfunction

  function void release_remote_tx();
    cfg.l3_cfg.pol.hold_credited = 1'b0;
    env.l3.model.kick();
  endfunction

  // ---------------------------------------------------------------------
  // Traffic
  // ---------------------------------------------------------------------
  protected task run_seq(aou_axi_sequencer sqr, int unsigned n, aou_t1_traffic_cfg p,
                         bit [63:0] base);
    case (p.kind)
      AOU_T1_SEQ_UNALIGNED: begin
        aou_axi_unaligned_wr_seq s = aou_axi_unaligned_wr_seq::type_id::create("unal");
        s.base = base;
        s.start(sqr);
      end
      AOU_T1_SEQ_B_ZERO: begin
        aou_axi_b_zero_seq s = aou_axi_b_zero_seq::type_id::create("bzero");
        s.num_txns = n;
        s.base = base;
        s.start(sqr);
      end
      default: begin
        aou_axi_rand_seq s = aou_axi_rand_seq::type_id::create("rand");
        s.num_txns = n;
        s.num_slots = p.num_slots;
        s.addr_lo = base;
        s.addr_hi = base + p.span - 64'd1;
        s.wr_pct = p.wr_pct;
        s.mix_first = p.mix_first;
        s.lock_pct = p.lock_pct;
        s.fixed_pct = p.fixed_pct;
        s.wrap_pct = p.wrap_pct;
        s.max_id = p.max_id;
        s.max_len = p.max_len;
        s.min_len = p.min_len;
        s.strb_mode = p.strb_mode;
        if (p.small_pct != 0) s.small_size_pct = p.small_pct;
        s.small_long_pct = p.small_long_pct;
        s.start(sqr);
      end
    endcase
  endtask

  // A traffic profile's timing on every local agent and the remote die for one
  // traffic call (own = 1; the stress phases leave them alone meanwhile), then
  // the seed's draw back and the phases free to vary them again (own = 0). The
  // response holds and AW-ahead depth the S-port managers had before the call
  // come back with the draw. Calls with own = 1 are counted and the values
  // saved only at the first, so a sequence that owns the timing for good (no
  // own = 0 call) keeps them saved for the rest of the test.
  protected function void apply_timing(aou_axi_timing_e local_t, int unsigned remote_max,
                                       bit own);
    bit save = own && n_timed == 0;
    if (own) n_timed++;
    else if (n_timed != 0) n_timed--;
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      aou_axi_timing t;
      if (own) env.stim.own_rp(r);
      t = cfg.s_mgr_cfg[r].timing;
      if (save) begin
        sv_b_hold[r] = t.b_fill_hold;
        sv_r_hold[r] = t.r_fill_hold;
        sv_aw_ahead[r] = t.aw_ahead;
      end
      t.apply(local_t);
      cfg.m_sub_cfg[r].timing.apply(local_t);
      if (!own) begin
        if (sv_b_hold[r] || sv_r_hold[r] || sv_aw_ahead[r] != 0)
          `uvm_info(get_type_name(), $sformatf({"RP%0d timing back to the draw: fill hold ",
              "b/r %0b/%0b -> %0b/%0b, AW ahead %0d -> %0d"}, r, t.b_fill_hold,
              t.r_fill_hold, sv_b_hold[r], sv_r_hold[r], t.aw_ahead, sv_aw_ahead[r]), UVM_MEDIUM)
        t.b_fill_hold = sv_b_hold[r];
        t.r_fill_hold = sv_r_hold[r];
        t.aw_ahead = sv_aw_ahead[r];
        env.stim.release_rp(r);
      end
    end
    if (own) env.stim.own_remote();
    if (remote_max == 0) begin
      cfg.remote_cfg.timing.b_lat.set_zero();
      cfg.remote_cfg.timing.r_lat.set_zero();
    end else begin
      cfg.remote_cfg.timing.b_lat.set_range(0, remote_max);
      cfg.remote_cfg.timing.r_lat.set_range(0, remote_max);
    end
    if (!own) env.stim.release_remote();
  endfunction

  // With a remote die of fewer RPs, a port whose lane sends to an RP that die
  // lacks gets no credit (MAS 3.10.1), and the remote die originates nothing on
  // a plane it lacks: stimulus issues only where these hold.
  function bit l2r_reach(int unsigned x);
    return env.rp_map.req_wire(x) < cfg.l3_cfg.rp_count;
  endfunction

  function bit r2l_reach(int unsigned r);
    return r < cfg.l3_cfg.rp_count;
  endfunction

  // The remote die's AXI data bytes on the RP local port x's requests reach.
  function int unsigned far_bytes(int unsigned x);
    return cfg.remote_bytes_of(env.rp_map.req_wire(x));
  endfunction

  // n transactions per RP (of p.rp_mask) and direction with profile p (null: "rand").
  task traffic(aou_t1_dir_e dir, int unsigned n, aou_t1_traffic_cfg p = null);
    bit [63:0] base;
    if (p == null) p = aou_t1_traffic_cfg::named("rand");
    base = p.base + (p.far_ok ? cfg.addr_far : 64'd0);
    if (p.shape_draw) begin
      p.max_len = 8'(cfg.rand_max_len);
      p.lock_pct = cfg.rand_lock_pct;
      p.small_pct = cfg.rand_small_pct;
      p.small_long_pct = cfg.rand_small_long_pct;
    end
    `uvm_info(get_type_name(), $sformatf("traffic %s n=%0d: %s, windows from %0h", dir.name(),
                                         n, p.convert2string(), base), UVM_LOW)
    if (!p.keep_timing) apply_timing(p.timing, p.timing == AOU_AXI_TIMING_ZERO ? 0 : 20, 1'b1);
    // The outer fork keeps disable fork away from the caller's other threads.
    fork
      begin
        fork
          begin
            for (int unsigned r = 0; r < cfg.n_rp; r++) begin
              if (!p.rp_mask[r]) continue;
              fork
                automatic int unsigned rr = r;
                begin
                  if (dir != AOU_T1_R2L && l2r_reach(rr))
                    run_seq(p_sequencer.s_mgr_sqr[rr], n, p, base + 64'(rr) * p.rp_stride);
                end
                begin
                  if (dir != AOU_T1_L2R && r2l_reach(rr))
                    run_seq(p_sequencer.r_mgr_sqr[rr], n, p, base + 64'(rr) * p.rp_stride);
                end
              join_none
            end
            wait fork;
          end
          begin
            // A DUT that stops responding ends the test with errors, not a hang.
            string why;
            int unsigned pm = env.n_prog;
            int unsigned im = env.n_idle;
            do @(env.lsm_vif.mon_cb); while (stalled(pm, im) < cfg.drain_timeout);
            void'(env.outstanding(why));
            `uvm_error(get_type_name(), {"T1-V08: traffic did not complete:", why})
            stop_traffic();
            wait_cycles(1000000000);
          end
        join_any
        disable fork;
      end
    join
    if (!p.keep_timing) apply_timing(cfg.local_timing, cfg.remote_lat_max, 1'b0);
  endtask

  task traffic_nb(aou_t1_dir_e dir, int unsigned n, aou_t1_traffic_cfg p = null);
    n_traffic++;
    fork
      begin
        traffic(dir, n, p);
        n_traffic--;
        traffic_ev.trigger();
      end
    join_none
  endtask

  // The traffic watchdog (T1-V08): cycles since the marks (pm, im) in which
  // nothing moved and the bench held nothing back (aou_t1_env::
  // watch_progress()). Any progress moves the marks, so the count restarts:
  // a DUT that keeps moving under backpressure, however slowly, is never
  // judged hung; one that stops is, once `cfg.drain_timeout` such cycles pass.
  protected function int unsigned stalled(inout int unsigned pm, inout int unsigned im);
    if (env.n_prog != pm) begin
      pm = env.n_prog;
      im = env.n_idle;
    end
    return env.n_idle - im;
  endfunction

  // Waits for traffic_nb() traffic; once it has made no progress for `timeout`
  // cycles (default cfg.drain_timeout; stalled()) it reports T1-V08 and stops
  // it (stop_traffic()), so a DUT that stops responding ends the test with
  // errors instead of a hang.
  task wait_traffic(int unsigned timeout = 0);
    int unsigned pm = env.n_prog;
    int unsigned im = env.n_idle;
    bit fired = 1'b0;
    string why;
    if (timeout == 0) timeout = cfg.drain_timeout;
    while (n_traffic != 0) begin
      @(env.lsm_vif.mon_cb);
      if (!fired && stalled(pm, im) >= timeout) begin
        fired = 1'b1;
        void'(env.outstanding(why));
        `uvm_error(get_type_name(), {"T1-V08: traffic did not complete:", why})
        stop_traffic();
      end
    end
  endtask

  // Kills every traffic sequence and ends what the AXI managers have
  // outstanding as aborted (env.abort_traffic()).
  task stop_traffic();
    foreach (p_sequencer.s_mgr_sqr[r]) p_sequencer.s_mgr_sqr[r].stop_sequences();
    foreach (p_sequencer.r_mgr_sqr[r]) p_sequencer.r_mgr_sqr[r].stop_sequences();
    env.abort_traffic();
  endtask

  // Stops every traffic source at its next transaction (sequencers grabbed),
  // then waits until nothing is in flight.
  task pause_traffic();
    if (paused) return;
    paused = 1'b1;
    foreach (p_sequencer.s_mgr_sqr[r]) grab(p_sequencer.s_mgr_sqr[r]);
    foreach (p_sequencer.r_mgr_sqr[r]) grab(p_sequencer.r_mgr_sqr[r]);
    drain();
  endtask

  task resume_traffic();
    if (!paused) return;
    foreach (p_sequencer.s_mgr_sqr[r]) ungrab(p_sequencer.s_mgr_sqr[r]);
    foreach (p_sequencer.r_mgr_sqr[r]) ungrab(p_sequencer.r_mgr_sqr[r]);
    paused = 1'b0;
  endtask

  // Waits until nothing is outstanding anywhere for 50 consecutive cycles.
  // It reports T1-V06 once `timeout` cycles (default cfg.drain_timeout) pass
  // with no progress, counted as the traffic watchdog counts them (stalled()):
  // cycles in which the bench holds the DUT back do not count, so a drain that
  // keeps moving under backpressure, however slowly, is not a failure.
  task drain(int unsigned timeout = 0);
    int unsigned n = 0;
    int unsigned quiet = 0;
    int unsigned pm = env.n_prog;
    int unsigned im = env.n_idle;
    string why;
    if (timeout == 0) timeout = cfg.drain_timeout;
    while (quiet < 50) begin
      @(env.lsm_vif.mon_cb);
      n++;
      if (env.outstanding(why) == 0) quiet++;
      else quiet = 0;
      if (stalled(pm, im) >= timeout) begin
        `uvm_error(get_type_name(), {"T1-V06: not drained:", why})
        return;
      end
    end
    `uvm_info(get_type_name(), $sformatf("drained after %0d cycles", n), UVM_MEDIUM)
  endtask

  // ---------------------------------------------------------------------
  // Link events, injection, resets, expectations
  // ---------------------------------------------------------------------
  // INT_FDI_LINK_DOWN (T1-L49): an Adapter LinkError, LinkReset or Disabled
  // that finds the DUT out of DISABLED with the link established raises it
  // exactly once (the DUT disables itself, T1-L48 in aou_t1_status); one
  // that finds it DISABLED may not (0..1: a remote activation message can be
  // moving the DUT as the link goes down). A link the DUT already took down
  // itself (its own LinkError request on an Ack time-out or an invalid
  // message, bringup model in LINKERROR) has no edge left to report: the
  // DUT disabled itself then, and the Adapter's report changes nothing.
  // The same holds for any event issued while the link is already down
  // (bringup model in RESET, LINKERROR or LINKDOWN: the Adapter LinkReset
  // sw_reset() issues after a LinkError, for one): no edge, so neither
  // bound moves, and one loss stays exactly one interrupt. Nothing else
  // raises it: the watcher reports a rise no test declared, and the upper
  // bound a second one per event. With the mask set the pin never rises (no
  // declaration, so any rise is an error) and the status bit is checked
  // instead (check_link_down_status()). `down`: the event takes the link down.
  protected function void expect_link_down(bit down);
    if (!down) return;
    if (env.fdi_layer.model.st inside {BRG_RESET, BRG_LINKERROR, BRG_LINKDOWN}) return;
    if (!env.status.disabled &&
        env.fdi_layer.model.st inside {BRG_ACTIVE, BRG_RETRAIN, BRG_L1, BRG_L1_CLK_WAKE}) begin
      ld_expected = 1'b1;   // until check_link_down_status()
      n_ld_min++;
    end
    n_ld_max++;
    if (!link_down_masked) expect_event("INT_FDI_LINK_DOWN", n_ld_min, n_ld_max);
  endfunction

  // With INT_FDI_LINK_DOWN masked the sticky bit is still set by a link loss
  // with AoU in use (the mask gates the pin only); read before the system
  // reset clears it with the other registers.
  task check_link_down_status();
    uvm_reg_data_t v;
    aou_reg_base_seq s = aou_reg_base_seq::type_id::create("s");
    bit due = link_down_masked && ld_expected;
    ld_expected = 1'b0;
    if (!due) return;
    prep_reg(s);
    s.rd_field(p_sequencer.regs.aou_init.int_fdi_link_down, v);
    `uvm_info(get_type_name(), $sformatf("masked INT_FDI_LINK_DOWN: status bit reads %0d", v),
              UVM_LOW)
    if (v != 1)
      `uvm_error(get_type_name(),
                 "T1-L49: AOU_INIT.INT_FDI_LINK_DOWN reads 0 after a link loss with AoU in use")
  endtask

  // `s`, when given, is the event to send (an abort with its fields set);
  // kind and cycles then go into it. An abort ending in LinkError, LinkReset
  // or Disabled takes the link down like those events.
  task link_event(ucie_lsm_ev_e kind, int unsigned cycles = 0, ucie_lsm_event_seq s = null);
    bit down = kind inside {LSM_EV_LINKERROR, LSM_EV_LINK_RESET, LSM_EV_DISABLED} ||
               kind == LSM_EV_ABORT && s != null &&
               s.ev_to inside {LSM_LINKERROR, LSM_LINKRESET, LSM_DISABLED};
    if (s == null) s = ucie_lsm_event_seq::type_id::create("s");
    // A link-down the Adapter brings back up by itself while AoU state is in
    // use: the system resets both dies while the link is down, then they
    // activate again (cfg.sysrst_on_linkdown).
    if (cfg.lsm_cfg.rebringup_after_down && down && sysrst_due()) begin
      cfg.lsm_cfg.rebringup_after_down = 1'b0;
      link_event(kind, cycles, s);
      cfg.lsm_cfg.rebringup_after_down = 1'b1;
      check_link_down_status();
      sys_reset();
      link_event(LSM_EV_BRINGUP);
      reprogram_after_reset(last_prog);
      activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
      return;
    end
    expect_link_down(down);
    s.ev_kind = kind;
    s.ev_cycles = cycles;
    `uvm_info(get_type_name(), {"link event ", kind.name()}, UVM_LOW)
    s.start(p_sequencer.lsm_sqr);
    if (kind inside {LSM_EV_RETRAIN, LSM_EV_L1_EXIT, LSM_EV_BRINGUP} ||
        (cfg.lsm_cfg.rebringup_after_down && down)) begin
      wait_link(cfg.link_timeout);
      if (!link_ok) `uvm_error(get_type_name(), {"T1-V07: link not Active after ", kind.name()})
    end
  endtask

  // Ends an L1 (aou_l1_exit_seq): the Adapter's PM exit after at least `stay`
  // clocks, or the DUT's exit when it asks first. Either way the link must
  // reach Active.
  task l1_exit(int unsigned stay = 0);
    aou_l1_exit_seq s = aou_l1_exit_seq::type_id::create("l1_exit");
    s.drv = env.lsm.drv;
    s.stay = stay;
    s.start(p_sequencer.lsm_sqr);
    wait_link(cfg.link_timeout);
    if (!link_ok) `uvm_error(get_type_name(), "T1-V07: link not Active after an L1 exit")
  endtask

  // Brings a link that is down back up: an Adapter LinkReset and bringup, or
  // only the bringup when the Adapter is already in Reset (after a LinkError
  // it took down on the DUT's lp_linkerror). If AoU state
  // is still in use, the system resets both dies while the link is down
  // (sys_reset()); both are then DISABLED and the caller activates them as
  // after any relink. Returns with sysrst_done set when it reset them.
  task relink();
    bit down = env.lsm.drv.state == LSM_RESET;
    sysrst_done = 1'b0;
    if (!sysrst_due()) begin
      link_event(down ? LSM_EV_BRINGUP : LSM_EV_LINK_RESET);
      return;
    end
    if (!down) begin
      bit keep = cfg.lsm_cfg.rebringup_after_down;
      cfg.lsm_cfg.rebringup_after_down = 1'b0;
      link_event(LSM_EV_LINK_RESET);
      cfg.lsm_cfg.rebringup_after_down = keep;
      check_link_down_status();
    end
    sys_reset();
    link_event(LSM_EV_BRINGUP);
    reprogram_after_reset(last_prog);
    sysrst_done = 1'b1;
  endtask

  // Both dies cleanly DISABLED with no activation message pending or in
  // flight in either direction. A message the DUT has handed to its TX path
  // or received leaves it out of DISABLED (it moves on the hand-over), and
  // one on its way to or queued in the remote die leaves the remote out of
  // DISABLED or its queue non-empty, so the two states and the remote's queue
  // cover every place an activation message can be. Other messages are not
  // covered: a CrdtGrant or any other non-activation message still in a TX
  // path, on either die, does not make it false.
  function bit aou_quiet();
    return env.status.disabled && env.l3.model.lnk.state == AOU_LS_DISABLED &&
           env.l3.model.lnk.out_q.size() == 0;
  endfunction

  function bit sysrst_due();
    return cfg.sysrst_on_linkdown && !aou_quiet();
  endfunction

  // The system's reset of both dies on an FDI link-down, with the link down:
  // software resets AOU_CORE (AOU_SW_RESET, as in the MAS 7.3.6 LinkReset
  // sequence; the bring-up controller is outside AOU_CORE and keeps its state)
  // and the remote die resets its own AoU state. Messages queued on either
  // side before the reset are void (AoU v0.8 reading: the interface state
  // does not survive an FDI reset).
  task sys_reset();
    n_sysrst++;
    `uvm_info(get_type_name(),
              $sformatf("FDI link down, AoU in use (DUT %s, remote %s, %0d queued): system reset",
                        env.status.disabled ? "DISABLED" : "active",
                        env.l3.model.lnk.state.name(), env.l3.model.lnk.out_q.size()), UVM_LOW)
    sw_reset_core();
  endtask

  // AOU_SW_RESET and the environment's matching flush (both dies), the link
  // already down. The flush follows the core reset: the local AXI agents are on
  // the DUT's AXI-port reset (tb_top axi_port_rst_n), so to them the software
  // reset is a bus reset (bus_reset = 1): every transaction in flight or queued
  // is lost, as the MAS says (7.3.6), and the agents restart idle with the core.
  // A core reset that never comes is T1-L31.
  // The flush holds the local managers and software's INT_ACTIVATE_START service
  // until the test activates again (aou_t1_env::reset_flush(),
  // release_after_reset()), so software reprograms first.
  // Software is one thread: before it requests the reset it stops starting
  // activation and deactivation services and lets any activation, deactivation
  // or link-down service in progress end or give up
  // (aou_t1_sw_isr::begin_reset(); the flush ends the window). Otherwise a
  // service's ACTIVATE_START write can queue behind the reset write and land on
  // the new core, which then activates on its own as soon as the link is up
  // (MAS 7.3.2), without INT_ACTIVATE_START for a remote ActivateReq (7.3.5).
  task sw_reset_core();
    env.sw_isr.begin_reset();
    env.sw_isr.wait_idle();
    env.sw_reset_window(1'b1);
    fork
      write_field(p_sequencer.regs.aou_con0.aou_sw_reset, 1);
      begin
        env.rst.wait_core_reset(SW_RESET_WAIT_CYCLES);
        if (!env.rst.core_reset_seen)
          `uvm_error(get_type_name(), $sformatf(
                     {"T1-L31: AOU_SW_RESET did not put the DUT core in reset within %0d ",
                      "cycles; flushing anyway"}, SW_RESET_WAIT_CYCLES))
        env.sw_reset_window(1'b0);
        env.reset_flush(AOU_T1_RST_BOTH, 1'b1, 1'b1);
      end
    join
    wait_cycles(20);
    p_sequencer.regs.reset();
  endtask

  // Software's reprogramming after a core reset, with the link back up and the
  // DUT DISABLED with nothing outstanding (MAS 7.1: static configuration): the
  // seed's RP mapping and drawn features, then the test's own (f, if any), as at
  // bring-up. A caller that reprograms itself does so after the reset helper
  // returns and before it activates.
  task reprogram_after_reset(aou_t1_feature_cfg f);
    program_static_cfg();
    if (f != null) program_cfg(f);
  endtask

  // After a core reset the local managers and software's INT_ACTIVATE_START
  // service stay held (aou_t1_env::reset_flush()) while software reprograms
  // (MAS 7.3.6: reset, restart the link, reprogram, then ACTIVATE_START). They
  // resume when the test activates (activate(), dut_activate()), after the
  // static configuration has been written.
  task release_after_reset();
    if (!env.sw_isr.hold_act) return;
    env.sw_isr.hold_act = 1'b0;
    env.sw_isr.hold_requests(1'b0);
  endtask

  // L3 error injection. kind: bad_type (arg: kind of bad granule), rsvd
  // (arg: RsvdZero value in a zero CrdtGrant), act_ack / act_req / deact_req / deact_ack
  // (out-of-state activation message), flip_start (arg: granule), fdid
  // (arg: value), overgrant (arg: credits, WREQ class).
  task inject(string kind, int arg = 0);
    `uvm_info(get_type_name(), $sformatf("inject %s (%0d)", kind, arg), UVM_LOW)
    case (kind)
      "bad_type": begin
        aou_l3_bad_type_seq s = aou_l3_bad_type_seq::type_id::create("inj");
        s.kind = arg;
        s.start(p_sequencer.l3_sqr);
      end
      "rsvd": begin
        // RsvdZero bits set in a CrdtGrant that grants nothing: no message
        // the DUT must answer, so nothing unsolicited follows.
        aou_msg_crdtgrant g = aou_msg_crdtgrant::type_id::create("inj");
        g.rsvd = 17'(arg > 0 ? arg : 1);
        env.l3.send(g);
      end
      "act_req", "act_ack", "deact_req", "deact_ack": begin
        aou_l3_act_inject_seq s = aou_l3_act_inject_seq::type_id::create("inj");
        case (kind)
          "act_req":   s.op = AOU_ACT_REQ;
          "act_ack":   s.op = AOU_ACT_ACK;
          "deact_req": s.op = AOU_DEACT_REQ;
          default:     s.op = AOU_DEACT_ACK;
        endcase
        s.start(p_sequencer.l3_sqr);
      end
      "flip_start", "fdid": begin
        aou_l3_flit_inject_seq s = aou_l3_flit_inject_seq::type_id::create("inj");
        if (kind == "flip_start") s.flip_start = arg;
        else s.fdid = arg;
        s.start(p_sequencer.l3_sqr);
      end
      "overgrant": begin
        aou_l3_overgrant_seq s = aou_l3_overgrant_seq::type_id::create("inj");
        if (arg > 0) s.n = arg;
        s.start(p_sequencer.l3_sqr);
      end
      default: `uvm_fatal(get_type_name(), {"inject: unknown kind ", kind})
    endcase
  endtask

  // AXI error responses from a memory: the remote memory (l2r=1) or the local
  // memory answers [lo, hi] with resp (SLVERR/DECERR); the scoreboard expects it.
  function void inject_mem_error(bit l2r, bit [63:0] lo, bit [63:0] hi, bit [1:0] resp);
    aou_mem m = l2r ? cfg.remote_cfg.mem : cfg.local_mem;
    m.add_error_region(lo, hi, resp);
  endfunction

  // Pulses I_RESETN and/or I_PRESETN; the env flushes (the reset agent
  // triggers it; I_PRESETN alone flushes only the APB side). After a core reset
  // the local managers and software's activation service stay held until the
  // next activation (release_after_reset()); with reactivate the link comes up,
  // software rewrites the static configuration and the test's last one, and
  // activation runs again. Without it the caller reprograms, then activates.
  task hard_reset(aou_t1_rst_e which = AOU_T1_RST_BOTH, bit reactivate = 1'b1);
    // A core reset clears ACTIVATE_START and DEACTIVATE_START, so software
    // starts no activation or deactivation service from here until the reset
    // has been seen, as in sw_reset_core(). The reset agent holds APB writes
    // from the start of its quiesce until both resets are released, so a
    // service write requested in that window would otherwise go out on the new
    // core: with ACTIVATE_START set the DUT activates as soon as the link is up
    // (MAS 7.3.2), before software has reprogrammed it. A service already under
    // way skips a start write it has not yet issued and stops waiting, so
    // wait_idle() waits only for its remaining APB transfers, all on the old
    // core (the start write, the service's deactivation-poll AOU_INIT read and the
    // interrupt clear at most, and the link-down service's AOU_INIT read or
    // clear), and a few clocks. The reset is delayed
    // by that much and can still come from any state. An I_PRESETN-only reset
    // leaves the core running and an interrupt that rose meanwhile would not
    // rise again, so it is left alone.
    if (which != AOU_T1_RST_APB) begin
      env.sw_isr.begin_reset();
      env.sw_isr.wait_idle();
    end
    // The reset agent's on_reset makes the env flush (reset_flush(which)),
    // which also ends begin_reset()'s window.
    env.rst.do_reset(which);
    // The SFRs are on the core reset (integration guide 3.1.1): I_PRESETN alone keeps them.
    if (which != AOU_T1_RST_APB) p_sequencer.regs.reset();
    // I_PRESETN alone leaves the core and the AoU link running.
    if (!reactivate || which == AOU_T1_RST_APB) return;
    link_up();
    reprogram_after_reset(last_prog);
    activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
  endtask

  // AOU_CON0.AOU_SW_RESET as the MAS uses it (7.3.6: while handling LinkReset):
  // the Adapter takes the link to Reset, software resets AOU_CORE (every SFR,
  // the bit itself included, the activation state and the RX FIFOs),
  // the remote die drops its activation state, the link comes back up,
  // software reprograms and both dies activate again.
  // The env flushes on the first core clock that samples the core in reset, and
  // the local AXI agents reset with it (sw_reset_core): every request handshaked
  // before the flush went to the old core and is lost or, for a write acknowledged
  // early, lost or landed (reset_outstanding; the scoreboard allows either), and
  // every one after it goes to the new core and is tracked normally. The local
  // managers issue until the reset and resume once software has reprogrammed
  // and activates (release_after_reset()), so requests do arrive right up to the
  // reset. The APB write can complete after the core reset has ended, so it is
  // not the boundary. Without reactivate the caller reprograms, then activates.
  task sw_reset(aou_t1_feature_cfg reprogram = null, bit reactivate = 1'b1);
    bit rebringup = cfg.lsm_cfg.rebringup_after_down;
    cfg.lsm_cfg.rebringup_after_down = 1'b0;
    link_event(LSM_EV_LINK_RESET);
    cfg.lsm_cfg.rebringup_after_down = rebringup;
    check_link_down_status();
    sw_reset_core();
    link_event(LSM_EV_BRINGUP);
    reprogram_after_reset(reprogram);
    if (reactivate) activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
  endtask

  // Expected until removed; an error whose message lacks the text only, if
  // given, is not covered.
  function void expect_event(string id, int unsigned min = 1, int unsigned max = 0,
                             string only = "");
    env.expects.add(id, min, max, only);
  endfunction

  // For an injected fault whose reports end with the next core reset, which
  // judges the count; the same ID after that reset is an error, and so is one
  // whose message lacks the text only, if given.
  function void expect_until_reset(string id, int unsigned min = 1, int unsigned max = 0,
                                   string only = "");
    env.expects.add_until_reset(id, min, max, only);
  endfunction
endclass
