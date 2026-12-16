// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// AOU_SW_RESET written at any time around a LinkError, with traffic in flight,
// and the recovery after it.
// After a LinkError the DUT holds the link down until software has written
// AOU_CON0.AOU_SW_RESET (integration guide 6.6.3, MAS 7.3.6). Software may
// write it as soon as it knows of the LinkError. When the DUT asked for the
// LinkError itself, the D2D Adapter may still be Active then and go on
// delivering flits for a long time: it passes lp_linkerror on to the layers
// below and reports LinkError once they have brought the link down (UCIe r3.0
// Table 10-3 lp_linkerror; the Adapter model's le_react_min and le_react_max).
// So the reset can take effect between two beats of a flit the Adapter is
// delivering, at the start of one, or after the Adapter has reported
// LinkError. Wherever it lands, the next link must start with the DUT's RX
// path at the start of a flit (the FDI RX flush, integration guide): each
// loop ends with the link restarted, the DUT reprogrammed and activated, and
// traffic in both directions completing with correct data. The always-on
// checks judge it: the RX flit framing (T1-C42), the activation, the
// scoreboard and the drain.
//   +cause=    who takes the link down:
//     inject     software, on the I_SW_LINKERROR_INJECT pin;
//     linkreset  the DUT, on its own O_AOU_REQ_LINKRESET: the remote die sends
//                an ActivateReq in ENABLED (MAS 7.2.3; INT_REQ_LINKRESET, and
//                AOU_FDI_CHECKER reports the message, AOU-R40);
//     adapter    the Adapter, which enters LinkError by itself inside a flit
//                (UCIe r3.0 10.3.3.7); the reset then always comes after its
//                report, in LinkError or in Reset;
//     rand       one of the three for each loop (default).
//   +reset_at= when the reset takes effect, for inject and linkreset:
//     inside     before the Adapter reports LinkError, between two beats of a
//                128 B half of an RX flit: the Adapter's RX stream is stopped
//                there (a bubble) until the core has been reset, then
//                delivers the rest of the flit and what follows. A 128 B FDI
//                has one beat per half, so this is `half` there;
//     half       the same between the two halves of a flit. On a 256 B FDI a
//                flit is one beat, so this is `start` there;
//     start      before the Adapter reports LinkError, with the RX stream
//                stopped before the first beat of a flit, which is delivered
//                whole after the reset;
//     late       after the Adapter has reported LinkError: while it is still
//                in LinkError, or once it is in Reset;
//     any        a drawn number of cycles after the request, the RX stream
//                not stopped: before or after the Adapter's report, and
//                usually between flits;
//     rand       one of the five for each loop (default).
//   +le_react=N  clocks the Adapter stays Active after lp_linkerror (drawn for
//                each loop otherwise: 400 to 1500 for inside, half and start,
//                up to 1200 for any, up to 600 for late).
//   +loops=N     link losses (default 1 or 2), +T1_TXN.
// The Adapter model's stand-alone stalls (a stall handshake with no state
// change, a stress beyond UCIe's Flit mode) are off from the request until
// the link is restarted: a core reset under an open stall handshake drops
// lp_stallack, and whether the DUT's TX side may do that while the Adapter is
// still Active is not this test's question
// (tenstorrent/tt-oca-harness-aou#211).
// Interrupts: a LinkError request from software finds AoU ENABLED, so
// INT_FDI_LINK_DOWN rises once for it; the DUT's own request raises
// INT_REQ_LINKRESET instead; an M-port ID mismatch after the reset is
// tolerated as in the link-event test.
// Coverage: env.cg_sw_reset_link (where each reset landed).
class aou_linkerror_reset_vseq extends aou_link_base_vseq;
  `uvm_object_utils(aou_linkerror_reset_vseq)

  // Cycles in which the Adapter must have reached a state or the DUT reacted,
  // beyond the time the test itself asked for; a hang, not a latency.
  localparam int unsigned STATE_WAIT = 20000;
  // The Adapter's time in LinkError while this test runs, so that a late
  // reset can land there as well as in Reset.
  localparam int unsigned LE_DWELL_MIN = 100;
  localparam int unsigned LE_DWELL_MAX = 400;

  int unsigned n_linkreset;   // LinkErrors the DUT requested (O_AOU_REQ_LINKRESET)
  bit          adapter_ok;    // result of wait_adapter()
  // The Adapter settings the loops change, as the test found them.
  protected int unsigned sv_dwell_min;
  protected int unsigned sv_dwell_max;
  protected bit          sv_rebringup;
  protected int unsigned sv_stall_pct[];

  function new(string name = "aou_linkerror_reset_vseq");
    super.new(name);
  endfunction

  task body();
    string causes[3] = '{"inject", "linkreset", "adapter"};
    string ats[5] = '{"inside", "half", "start", "late", "any"};
    int unsigned loops = arg_range("loops", 1, 2);
    string c_arg = arg_str("cause", "rand");
    string a_arg = arg_str("reset_at", "rand");
    if (!(c_arg inside {"inject", "linkreset", "adapter", "rand"}))
      `uvm_fatal(get_type_name(), {"unknown +cause=", c_arg})
    if (!(a_arg inside {"inside", "half", "start", "late", "any", "rand"}))
      `uvm_fatal(get_type_name(), {"unknown +reset_at=", a_arg})
    // The reset drops the local M ports' transactions (MAS 7.3.6), so a beat
    // a subordinate still presents answers no request and reads as an ID
    // mismatch, which software clears each time (aou_link_event_vseq).
    expect_event("INT_MI0_ID_MISMATCH", 0, 0);
    sv_dwell_min = cfg.lsm_cfg.dwell_min;
    sv_dwell_max = cfg.lsm_cfg.dwell_max;
    sv_rebringup = cfg.lsm_cfg.rebringup_after_down;
    link_up();
    sw_activate();
    for (int unsigned i = 0; i < loops; i++) begin
      string cause = (c_arg == "rand") ? causes[$urandom_range(2)] : c_arg;
      string at = (a_arg == "rand") ? ats[$urandom_range(4)] : a_arg;
      if (cause == "adapter") at = "late";
      `uvm_info(get_type_name(), $sformatf("loop %0d/%0d: LinkError by %s, AOU_SW_RESET %s",
                                           i + 1, loops, cause, at), UVM_LOW)
      traffic_nb(AOU_T1_BOTH_DIRS, 3 * num_txns);
      wait_cycles($urandom_range(300, 30));
      if (cause == "adapter") adapter_linkerror();
      else own_linkerror(cause, at);
      restart();
      wait_traffic();
      drain();
    end
    check_traffic(num_txns);
    sw_deactivate();
  endtask

  // Stand-alone stalls off on every PHY, and none under way (see the header).
  protected task stalls_off();
    int unsigned n = 0;
    sv_stall_pct = new[$size(cfg.fdi_cfg)];
    foreach (cfg.fdi_cfg[p]) begin
      sv_stall_pct[p] = cfg.fdi_cfg[p].stall_pct;
      cfg.fdi_cfg[p].stall_pct = 0;
    end
    foreach (cfg.fdi_cfg[p])
      while (cfg.fdi_cfg[p].gate.stall_busy && n++ < STATE_WAIT) wait_cycles(1);
  endtask

  // Waits for the Adapter state `s`, bounded: adapter_ok is 0 when it was not
  // reached.
  protected task wait_adapter(ucie_lsm_state_e s, int unsigned timeout);
    int unsigned n = 0;
    while (env.lsm.drv.state != s && n++ < timeout) wait_cycles(1);
    adapter_ok = env.lsm.drv.state == s;
  endtask

  // A LinkError the DUT's bring-up controller enters on a request (software's
  // pin or the core's own), the Adapter answering after le_react clocks, and
  // the reset where +reset_at puts it.
  task own_linkerror(string cause, string at);
    ucie_lsm_cfg lc = cfg.lsm_cfg;
    ucie_fdi_cfg fc = cfg.fdi_cfg[lc.active_phy];
    bit early = at inside {"inside", "half", "start"};
    int unsigned react;
    int unsigned n = 0;
    case (at)
      "late":  react = $urandom_range(600);
      "any":   react = $urandom_range(1200);
      default: react = $urandom_range(1500, 400);
    endcase
    react = arg_int("le_react", react);
    lc.rebringup_after_down = 1'b0;
    lc.le_react_min = react;
    lc.le_react_max = react;
    lc.dwell_min = LE_DWELL_MIN;
    lc.dwell_max = LE_DWELL_MAX;
    // Software handles the LinkError from here on, not activation interrupts
    // (the service would wait for a state the reset ends); restart() turns
    // the service back on.
    env.sw_isr.wait_idle();
    env.sw_isr.enable = 1'b0;
    stalls_off();
    if (cause == "inject") begin
      // The link is lost with AoU ENABLED: INT_FDI_LINK_DOWN, once (T1-L49).
      n_ld_min++;
      n_ld_max++;
      if (!link_down_masked) expect_event("INT_FDI_LINK_DOWN", n_ld_min, n_ld_max);
      env.fdi_layer.pulse_sw(LSM_SW_LINKERROR, 2);
    end else begin
      n_linkreset++;
      expect_event("INT_REQ_LINKRESET", n_linkreset, n_linkreset);
      expect_event("AOU-R40", 0, 0);
      inject("act_req");
    end
    while (env.brg_vif.mon_cb.fdi_fsm_state !== FDI_STS_LINKERROR && n++ < STATE_WAIT)
      wait_cycles(1);
    if (env.brg_vif.mon_cb.fdi_fsm_state !== FDI_STS_LINKERROR)
      `uvm_error(get_type_name(), $sformatf(
                 "O_FDI_FSM_STATE not LinkError %0d cycles after the request by %s",
                 STATE_WAIT, cause))
    `uvm_info(get_type_name(), $sformatf(
              "DUT in LinkError after %0d cycles; Adapter %s for %0d more clocks", n,
              env.lsm.drv.state.name(), react), UVM_LOW)
    case (at)
      "inside", "half", "start": begin
        // The nearest place this FDI width has.
        ucie_fdi_rx_hold_e where = UCIE_RX_HOLD_START;
        if (at != "start" && fc.bpf() > 1)
          where = (at == "inside" && fc.bph() > 1) ? UCIE_RX_HOLD_IN_HALF : UCIE_RX_HOLD_HALF;
        hold_rx(where);
        // The test's own aim, not a DUT check: without it the scenario is not
        // the one asked for.
        if (!rx_hold_ok || env.lsm.drv.state != LSM_ACTIVE)
          `uvm_error(get_type_name(), $sformatf(
                     {"+reset_at=%s not reached: RX stream %s, Adapter %s (no flit left to ",
                      "stop in, or le_react too short)"}, at,
                     rx_hold_ok ? "stopped" : "not stopped", env.lsm.drv.state.name()))
        wait_cycles($urandom_range(40));
      end
      "late": begin
        wait_adapter(LSM_LINKERROR, react + STATE_WAIT);
        if (!adapter_ok) `uvm_error(get_type_name(), "the Adapter never reported LinkError")
        wait_cycles($urandom_range(LE_DWELL_MAX + 200));
      end
      default: wait_cycles($urandom_range(1500));
    endcase
    `uvm_info(get_type_name(), $sformatf(
              "AOU_SW_RESET: Adapter %s, RX flit under way %0b, before its beat %0d",
              env.lsm.drv.state.name(), fc.gate.rx_busy, fc.gate.rx_idx), UVM_LOW)
    sw_reset_core();
    if (early) begin
      // The rest of the stopped flit, and the flits behind it, now reach a
      // core that has just been reset.
      wait_cycles($urandom_range(20));
      release_rx();
    end
  endtask

  // An Adapter LinkError entered inside a flit, and the reset a drawn time
  // after its report: in LinkError or in Reset. link_event() declares the
  // INT_FDI_LINK_DOWN it raises.
  task adapter_linkerror();
    ucie_lsm_cfg lc = cfg.lsm_cfg;
    int unsigned mid = lc.le_mid_flit_pct;
    lc.rebringup_after_down = 1'b0;
    lc.le_mid_flit_pct = 100;
    env.sw_isr.wait_idle();
    env.sw_isr.enable = 1'b0;
    stalls_off();
    fork
      link_event(LSM_EV_LINKERROR, $urandom_range(LE_DWELL_MAX, LE_DWELL_MIN));
      begin
        wait_adapter(LSM_LINKERROR, STATE_WAIT);
        if (!adapter_ok) `uvm_error(get_type_name(), "the Adapter never reported LinkError")
        wait_cycles($urandom_range(LE_DWELL_MAX + 200));
        `uvm_info(get_type_name(), {"AOU_SW_RESET: Adapter ", env.lsm.drv.state.name()}, UVM_LOW)
        sw_reset_core();
      end
    join
    lc.le_mid_flit_pct = mid;
  endtask

  // The Adapter reaches Reset, software restarts the link, reprograms the
  // DUT (the reset cleared every SFR) and activates again.
  task restart();
    ucie_lsm_cfg lc = cfg.lsm_cfg;
    int unsigned n = 0;
    while (!(env.lsm.drv.state == LSM_RESET && env.lsm.drv.idle()) && n++ < 2 * STATE_WAIT)
      wait_cycles(1);
    if (!(env.lsm.drv.state == LSM_RESET && env.lsm.drv.idle()))
      `uvm_error(get_type_name(), $sformatf("Adapter %s, not in Reset, %0d cycles on",
                                            env.lsm.drv.state.name(), n))
    lc.le_react_min = 0;
    lc.le_react_max = 0;
    lc.dwell_min = sv_dwell_min;
    lc.dwell_max = sv_dwell_max;
    lc.rebringup_after_down = sv_rebringup;
    foreach (sv_stall_pct[p]) cfg.fdi_cfg[p].stall_pct = sv_stall_pct[p];
    link_event(LSM_EV_BRINGUP);
    reprogram_after_reset(last_prog);
    env.sw_isr.enable = 1'b1;
    sw_activate();
  endtask
endclass
