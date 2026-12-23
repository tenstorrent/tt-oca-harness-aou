// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// AOU_SW_RESET written at any time around a LinkError, with traffic in flight,
// and the recovery after it.
// After a LinkError the DUT holds the link down until software has written
// AOU_CON0.AOU_SW_RESET (integration guide 6.6.3, MAS 7.3.6). The test also
// writes the reset before the Adapter reports LinkError to stress recovery. The
// register description requires the FDI link to be down. When the DUT asked for
// the LinkError itself, the D2D Adapter may still be Active then and go on
// delivering flits for a long time: it passes lp_linkerror on to the layers
// below and reports LinkError once they have brought the link down (UCIe r3.0
// Table 10-3 lp_linkerror; the Adapter model's le_react_min and le_react_max).
// So the reset can take effect between two beats of a flit the Adapter is
// delivering, at the start of one, or after the Adapter has reported
// LinkError. Wherever it lands, the next link must start with the DUT's RX
// path at the start of a flit (the FDI RX flush, integration guide): each
// loop ends with the link restarted, the DUT reprogrammed and activated, and
// traffic in both directions completing with correct data. The always-on
// checks judge it: the RX flit framing (T1-C42), the TX flit drained in
// LinkError (T1-C48), the activation, the scoreboard and the end-of-test drain.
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
//   +stall_held=1  hold a stall handshake across the reset (default 0): with
//                the RX stream stopped, the Adapter model raises pl_stallreq
//                on the PHY the DUT follows, the DUT acknowledges, and the
//                reset takes effect with both high; the stall ends some clocks
//                later. For inject and linkreset with inside, half or start
//                only (rand draws from these), because the model normally
//                abandons an open request in LinkError.
//   +le_drain=before|during|after|rand  (default off; cause adapter only)
//                the Adapter enters LinkError between two beats of a DUT TX
//                flit, with pl_stallreq high and not yet acknowledged, and
//                then drains that flit in LinkError with pl_trdy
//                (UCIe r3.0 10.3.3.7). The reset takes effect there before the
//                first beat is taken, with some taken and some left, or after
//                the last one with lp_stallack still high; the stall ends some
//                clocks later. rand takes the three in turn from a drawn one,
//                so three loops request all three positions. At 128 B, during
//                maps to before; at 256 B no flit is interrupted, and all three
//                are a reset in LinkError under an acknowledged stall.
//   +le_withdraw=reset|last_beat|both  (default off; cause adapter only)
//                times the request's fall around a software reset or the end
//                of a drain, in a LinkError inside a DUT TX flit as for
//                +le_drain. At 256 B there is no partial flit and the stall
//                is already acknowledged. The DUT must not answer a request
//                that is gone (FDI-R09).
//   +withdraw_at=N  clocks from the critical one to the withdrawal; default
//                -1, 0 and 1, a link loss each. 0 is the first reset clock or
//                the clock after the last transfer. At negative offsets the
//                planned last transfer does not occur. At +1 the acknowledge
//                can rise as the request falls: the request was high in the
//                preceding clock.
//   +withdraw_in=exit|linkerror|both  (default both, a link loss each)
//                on the exit to Reset or in LinkError: the Adapter model
//                permits both (the UCIe FDI model's README, "Stand-alone
//                stalls", has the reading of UCIe).
//                The core reset is aimed from the time an earlier reset of the
//                same run took, so `reset` starts with one more link loss, and
//                needs a PCLK period that is a whole number of core clocks
//                (the default is).
//   +loops=N     link losses (default 1 or 2), +T1_TXN. +le_withdraw sets its own.
// +stall_held, +le_drain and +le_withdraw start a stand-alone stall in Active.
// This is stress beyond UCIe Flit mode. The optional drain in LinkError is a
// separate UCIe behavior. With +stall_held=1 the reset follows an acknowledged
// stall and cuts no TX flit. Otherwise a software reset while the Adapter is
// Active can still cut a TX flit.
// The Adapter model's random stand-alone stalls (a stall handshake with no
// state change, a stress beyond UCIe's Flit mode) are off from the request
// until the link is restarted, so that where a stall meets the reset is not
// left to chance. +stall_held=1 places one there. AOU_SW_RESET does not reset
// the Adapter, so the handshake goes on across it: lp_stallack may fall only
// once pl_stallreq is low (UCIe r3.0 10.3.2;
// tenstorrent/tt-oca-harness-aou#211), which the FDI monitor checks (FDI-R09).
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
  // +le_drain: the Adapter's time in LinkError, long enough for the drain and
  // the reset on any APB clock, and the longest wait for the drain's end.
  localparam int unsigned DRAIN_DWELL = 1500;
  localparam int unsigned DRAIN_WAIT = 200;
  // The Adapter model's own latencies, in clocks from a setting made after an
  // edge to the first edge that samples its effect on the pins: the move to
  // Reset, the end of the handshake within LinkError, and pl_trdy.
  localparam int EXIT_LEAD = 3;
  localparam int STAY_LEAD = 2;
  localparam int TRDY_LEAD = 2;
  localparam int unsigned APB_GAP = 8;       // PCLK cycles between APB transfers
  localparam int unsigned AIM_WAIT = 5000;   // the longest +le_withdraw timeline

  int unsigned n_linkreset;   // LinkErrors the DUT requested (O_AOU_REQ_LINKRESET)
  bit          adapter_ok;    // result of wait_adapter()
  bit          stall_held;    // +stall_held
  string       le_drain;      // +le_drain
  string       le_withdraw;   // +le_withdraw
  // Clocks from the reset write's PSEL to the core reset, measured.
  protected int reset_lat;
  protected bit stall_done;   // the stall request_stall() made has its acknowledge
  // The Adapter settings the loops change, as the test found them.
  protected int unsigned sv_dwell_min;
  protected int unsigned sv_dwell_max;
  protected bit          sv_rebringup;
  protected int unsigned sv_stall_pct[];
  // The settings begin_drain() changes.
  protected int unsigned    sv_mid;
  protected ucie_fdi_trdy_e sv_policy;
  protected int unsigned    sv_trdy_pct;
  protected bit             sv_trdy_free;
  protected bit             sv_le_drain;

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
    stall_held = arg_int("stall_held", 0) != 0;
    if (stall_held && (c_arg == "adapter" || a_arg inside {"late", "any"}))
      `uvm_fatal(get_type_name(), {"+stall_held=1 needs a reset before the Adapter's report: ",
                                   "+cause=inject|linkreset, +reset_at=inside|half|start"})
    le_drain = arg_str("le_drain", "off");
    if (!(le_drain inside {"off", "before", "during", "after", "rand"}))
      `uvm_fatal(get_type_name(), {"unknown +le_drain=", le_drain})
    if (le_drain != "off" && (stall_held || a_arg != "rand" || !(c_arg inside {"adapter", "rand"})))
      `uvm_fatal(get_type_name(), "+le_drain needs +cause=adapter, no +reset_at and no +stall_held")
    le_withdraw = arg_str("le_withdraw", "off");
    if (!(le_withdraw inside {"off", "reset", "last_beat", "both"}))
      `uvm_fatal(get_type_name(), {"unknown +le_withdraw=", le_withdraw})
    if (le_withdraw != "off" && (stall_held || le_drain != "off" || a_arg != "rand" ||
                                 !(c_arg inside {"adapter", "rand"})))
      `uvm_fatal(get_type_name(),
                 "+le_withdraw needs +cause=adapter, no +reset_at, +stall_held or +le_drain")
    // The reset drops the local M ports' transactions (MAS 7.3.6), so a beat
    // a subordinate still presents answers no request and reads as an ID
    // mismatch, which software clears each time (aou_link_event_vseq).
    expect_event("INT_MI0_ID_MISMATCH", 0, 0);
    sv_dwell_min = cfg.lsm_cfg.dwell_min;
    sv_dwell_max = cfg.lsm_cfg.dwell_max;
    sv_rebringup = cfg.lsm_cfg.rebringup_after_down;
    link_up();
    sw_activate();
    if (le_drain != "off") begin
      drain_loops(loops);
      return;
    end
    if (le_withdraw != "off") begin
      withdraw_loops();
      return;
    end
    for (int unsigned i = 0; i < loops; i++) begin
      string cause = (c_arg == "rand") ? causes[$urandom_range(stall_held ? 1 : 2)] : c_arg;
      string at = (a_arg == "rand") ? ats[$urandom_range(stall_held ? 2 : 4)] : a_arg;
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

  // The loops of +le_drain.
  protected task drain_loops(int unsigned loops);
    string places[3] = '{"before", "during", "after"};
    int unsigned first = $urandom_range(2);
    for (int unsigned i = 0; i < loops; i++) begin
      string place = (le_drain == "rand") ? places[(first + i) % 3] : le_drain;
      `uvm_info(get_type_name(), $sformatf(
                "loop %0d/%0d: LinkError inside a TX flit, AOU_SW_RESET %s its drain", i + 1, loops,
                place), UVM_LOW)
      traffic_nb(AOU_T1_BOTH_DIRS, 3 * num_txns);
      wait_cycles($urandom_range(300, 30));
      drain_linkerror(place);
      restart();
      wait_traffic();
      drain();
    end
    check_traffic(num_txns);
    sw_deactivate();
  endtask

  // Random stand-alone stalls off on every PHY, and none under way (see the header).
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

  protected function bit stall_open(int unsigned phy);
    return env.fdi[phy].vif.mon_cb.pl_stallreq === 1'b1 &&
           env.fdi[phy].vif.mon_cb.lp_stallack === 1'b1;
  endfunction

  // The Adapter model requests a stall; stall_done is set once the DUT has
  // acknowledged it, or when the Adapter has withdrawn or abandoned it.
  protected task request_stall(int unsigned phy);
    stall_done = 1'b0;
    fork
      begin
        env.fdi[phy].rsp.stall_begin(1'b1);
        stall_done = 1'b1;
      end
    join_none
  endtask

  // Bounded wait for stall_done.
  protected task wait_stall_done(int unsigned timeout);
    int unsigned n = 0;
    while (!stall_done && n++ < timeout) wait_cycles(1);
  endtask

  // Whether the core reset took effect where the test aimed it, from what the
  // Adapter did: `acked`, `cut` and `taken` are of the last clock before it.
  // place: "" for +stall_held, else +le_drain's.
  protected function bit reset_on_aim(int unsigned phy, string place, bit acked, int unsigned cut,
                                      int unsigned taken);
    if (env.fdi[phy].vif.mon_cb.pl_stallreq !== 1'b1) return 1'b0;
    if (place == "") return acked;
    if (env.fdi[phy].vif.mon_cb.pl_state_sts !== FDI_STS_LINKERROR) return 1'b0;
    if (cfg.fdi_cfg[phy].bpf() == 1) return acked;
    case (place)
      "before": return cut != 0 && taken == 0;
      "during": return taken != 0 && taken < cut;
      default:  return cut != 0 && taken == cut && acked;
    endcase
  endfunction

  // The software reset with a stall open (+stall_held) or a TX flit's drain at
  // `place` (+le_drain), and the end of the stall some clocks after it.
  protected task reset_under_stall(int unsigned phy, string place = "");
    fork
      sw_reset_core();
      begin
        bit          acked;
        int unsigned cut;
        int unsigned taken;
        int unsigned n = 0;
        // The last clock before the core reset. In the reset's own clock only
        // pl_stallreq is the stimulus; lp_stallack is the DUT's answer, which
        // the FDI monitor judges.
        do begin
          acked = stall_open(phy);
          cut = env.tx_drain.cut[phy];
          taken = env.tx_drain.taken[phy];
          @(env.rst.vif.mon_cb);
        end while (env.rst.vif.mon_cb.core_rst_n !== 1'b0 && n++ < STATE_WAIT);
        // The test's own aim, not a DUT check.
        if (env.rst.vif.mon_cb.core_rst_n !== 1'b0)
          `uvm_error(get_type_name(),
                     "scenario not reached: no core reset seen after AOU_SW_RESET")
        else if (!reset_on_aim(phy, place, acked, cut, taken))
          `uvm_error(get_type_name(), $sformatf(
                     {"scenario %s not reached: at the core reset pl_stallreq %0b, stall ",
                      "acknowledged before it %0b, Adapter %s, %0d of %0d beats drained"},
                     place == "" ? "+stall_held=1" : {"+le_drain=", place},
                     env.fdi[phy].vif.mon_cb.pl_stallreq, acked, env.lsm.drv.state.name(), taken,
                     cut))
        else if (place == "")
          `uvm_info(get_type_name(), $sformatf("core reset under an acknowledged stall on PHY%0d",
                                               phy), UVM_LOW)
        else
          `uvm_info(get_type_name(), $sformatf(
                    {"core reset %s the drain on PHY%0d: %0d beats taken, the flit had %0d of ",
                     "%0d left, stall acknowledged %0b"}, place, phy, taken, cut,
                    cfg.fdi_cfg[phy].bpf(), acked), UVM_LOW)
        wait_cycles($urandom_range(40, 5));
        // A stall the DUT never acknowledges ends with LinkError.
        wait_stall_done(DRAIN_WAIT);
        if (stall_done) env.fdi[phy].rsp.stall_end();
      end
    join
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
        // Without an acknowledge (the Adapter was already leaving Active)
        // reset_under_stall() reports the miss.
        if (stall_held) begin
          request_stall(lc.active_phy);
          wait_stall_done(STATE_WAIT);
        end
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
    if (stall_held) reset_under_stall(lc.active_phy);
    else sw_reset_core();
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

  // pl_trdy high for one clock, with the model's policy held at "never"
  // (trdy_pct 0): the Adapter takes one beat if the DUT presents one. Returns
  // once env.tx_drain has counted it. The model reads trdy_pct on the clock
  // edge, so both changes are made after it has run on theirs: the pulse is
  // one clock whatever the order of the processes.
  protected task trdy_pulse(ucie_fdi_cfg fc);
    uvm_wait_for_nba_region();
    fc.trdy_pct = 100;
    wait_cycles(1);
    uvm_wait_for_nba_region();
    fc.trdy_pct = 0;
    wait_cycles(3);
  endtask

  // Brings the Adapter to the edge of a LinkError inside a DUT TX flit, with
  // a stall requested and not yet acknowledged: `at` beats of the flit are
  // taken, from 1 to max_at. pl_trdy is stepped beat by beat, so the place is
  // hit by count, not by chance. At 256 B (one beat per flit) the stall is
  // acknowledged instead and `at` is 0. end_drain() restores the settings.
  protected task begin_drain(int unsigned phy, int unsigned max_at, output int unsigned at);
    ucie_lsm_cfg lc = cfg.lsm_cfg;
    ucie_fdi_cfg fc = cfg.fdi_cfg[phy];
    int unsigned bpf = fc.bpf();
    int unsigned n = 0;
    sv_mid = lc.le_mid_flit_pct;
    sv_policy = fc.trdy_policy;
    sv_trdy_pct = fc.trdy_pct;
    sv_trdy_free = fc.stall_trdy_free;
    sv_le_drain = fc.le_stall_drain;
    at = 0;
    lc.rebringup_after_down = 1'b0;
    lc.le_mid_flit_pct = bpf == 1 ? 0 : 100;
    env.sw_isr.wait_idle();
    env.sw_isr.enable = 1'b0;
    stalls_off();
    fc.le_stall_drain = 1'b1;
    if (bpf > 1) begin
      at = $urandom_range(max_at, 1);
      fc.stall_trdy_free = 1'b1;
      fc.trdy_policy = UCIE_TRDY_RANDOM;
      fc.trdy_pct = 0;
      wait_cycles(4);
      while (env.tx_drain.beat[phy] != at && n++ < STATE_WAIT) trdy_pulse(fc);
      // The test's own aim, not a DUT check: without a flit under way (too
      // little traffic left) there is none for LinkError to interrupt.
      if (env.tx_drain.beat[phy] != at)
        `uvm_error(get_type_name(), $sformatf(
                   {"scenario not reached: PHY%0d took %0d of the intended %0d TX beats before ",
                    "the stall"}, phy, env.tx_drain.beat[phy], at))
    end
    request_stall(phy);
    wait_cycles(bpf == 1 ? 10 : 3);
  endtask

  protected function void end_drain(int unsigned phy);
    ucie_fdi_cfg fc = cfg.fdi_cfg[phy];
    cfg.lsm_cfg.le_mid_flit_pct = sv_mid;
    fc.trdy_policy = sv_policy;
    fc.trdy_pct = sv_trdy_pct;
    fc.stall_trdy_free = sv_trdy_free;
    fc.le_stall_drain = sv_le_drain;
  endfunction

  // +le_drain: the LinkError of begin_drain(), the drain of that flit in
  // LinkError, and the reset at `place` of the drain (see the header).
  protected task drain_linkerror(string place);
    int unsigned phy = cfg.lsm_cfg.active_phy;
    ucie_fdi_cfg fc = cfg.fdi_cfg[phy];
    int unsigned bpf = fc.bpf();
    int unsigned at;
    if (bpf == 1) place = "after";
    else if (bpf == 2 && place == "during") place = "before";
    begin_drain(phy, place == "during" ? bpf - 2 : bpf - 1, at);
    fork
      link_event(LSM_EV_LINKERROR, DRAIN_DWELL);
      begin
        wait_adapter(LSM_LINKERROR, STATE_WAIT);
        if (!adapter_ok) `uvm_error(get_type_name(), "the Adapter never reported LinkError")
        wait_cycles(4);
        if (place == "during") begin
          repeat ($urandom_range(bpf - at - 1, 1)) trdy_pulse(fc);
        end else if (place == "after" && bpf > 1) begin
          fc.trdy_pct = $urandom_range(100, 30);
          wait_stall_done(DRAIN_WAIT);
        end
        wait_cycles($urandom_range(40));
        reset_under_stall(phy, place);
      end
    join
    end_drain(phy);
  endtask

  // The link losses of +le_withdraw: each place and offset asked for.
  protected task withdraw_loops();
    string wi = arg_str("withdraw_in", "both");
    int    offs[$] = '{-1, 0, 1};
    int    fixed = 0;
    if (!(wi inside {"exit", "linkerror", "both"}))
      `uvm_fatal(get_type_name(), {"unknown +withdraw_in=", wi})
    if ($value$plusargs("withdraw_at=%d", fixed)) offs = '{fixed};
    // Room between APB transfers for the bridge to go idle: the reset write
    // then never waits for the transfer before it, and takes the same time
    // each time.
    cfg.apb_cfg.min_idle_cycles = APB_GAP;
    cfg.apb_cfg.max_idle_cycles = APB_GAP;
    if (le_withdraw != "last_beat") begin
      withdraw_traffic();
      fork
        measure_reset();
        drain_linkerror("before");
      join
      withdraw_recover();
    end
    for (int unsigned e = 0; e < 2; e++) begin
      bit on_reset = e == 0;
      if (le_withdraw == (on_reset ? "last_beat" : "reset")) continue;
      for (int unsigned w = 0; w < 2; w++) begin
        if (wi == (w == 0 ? "linkerror" : "exit")) continue;
        foreach (offs[o]) begin
          withdraw_traffic();
          withdraw_linkerror(on_reset, w == 1, offs[o]);
          withdraw_recover();
        end
      end
    end
    check_traffic(num_txns);
    sw_deactivate();
  endtask

  protected function string le_withdraw_name(bit on_reset);
    if (on_reset) return "reset";
    return "last_beat";
  endfunction

  protected task withdraw_traffic();
    traffic_nb(AOU_T1_BOTH_DIRS, 3 * num_txns);
    wait_cycles($urandom_range(300, 30));
  endtask

  protected task withdraw_recover();
    restart();
    wait_traffic();
    drain();
  endtask

  // The APB master selects the write of 1 to AOU_SW_RESET, as sampled on the
  // core clock. Other software writes may come just before it.
  protected function bit reset_write();
    uvm_reg_field f = p_sequencer.regs.aou_con0.aou_sw_reset;
    return env.rst.vif.mon_cb.apb_write === 1'b1 &&
           env.rst.vif.mon_cb.apb_addr === 32'(p_sequencer.regs.aou_con0.get_address()) &&
           env.rst.vif.mon_cb.apb_wdata[f.get_lsb_pos()] === 1'b1;
  endfunction

  // reset_lat: core clocks from the PSEL of the reset write (reset_write()) to
  // the core reset, both as sampled on the core clock.
  protected task measure_reset();
    int unsigned n = 0;
    int          c = -1;
    reset_lat = 0;
    do begin
      @(env.rst.vif.mon_cb);
      if (c >= 0 || reset_write()) c++;
    end while (env.rst.vif.mon_cb.core_rst_n !== 1'b0 && n++ < STATE_WAIT);
    if (env.rst.vif.mon_cb.core_rst_n === 1'b0 && c > 0) reset_lat = c;
    `uvm_info(get_type_name(), $sformatf("core reset %0d clocks after the PSEL of its write",
                                         reset_lat), UVM_LOW)
  endtask

  // +le_withdraw: the LinkError of begin_drain(), and the withdrawal of the
  // request `offset` clocks from the critical clock of the core reset
  // (on_reset) or of the last beat; in_le: within LinkError, not on its exit.
  protected task withdraw_linkerror(bit on_reset, bit in_le, int offset);
    ucie_lsm_cfg    lc = cfg.lsm_cfg;
    int unsigned    phy = lc.active_phy;
    ucie_fdi_cfg    fc = cfg.fdi_cfg[phy];
    ucie_lsm_exit_e exit_on = lc.down_exit_on;
    int unsigned    at;
    int unsigned    cut;   // beats the interrupted flit has left, as observed
    int unsigned    prep;  // ... and those to be taken before the timed one
    begin_drain(phy, fc.bpf() - 1, at);
    // The Adapter stays in LinkError until the test lets it go: the DUT
    // requests nothing there.
    lc.down_exit_on = LSM_EXIT_PL;
    fork
      link_event(LSM_EV_LINKERROR, 1);
      begin
        wait_adapter(LSM_LINKERROR, STATE_WAIT);
        if (!adapter_ok) `uvm_error(get_type_name(), "the Adapter never reported LinkError")
        wait_cycles(4);
        cut = env.tx_drain.cut[phy];
        if (cut != (at == 0 ? 0 : fc.bpf() - at))
          `uvm_error(get_type_name(), $sformatf(
                     {"scenario not reached: LinkError left %0d beats of a TX flit on PHY%0d, ",
                      "%0d intended"}, cut, phy, at == 0 ? 0 : fc.bpf() - at))
        if (!on_reset && cut != 0) repeat (cut - 1) trdy_pulse(fc);
        wait_cycles($urandom_range(20));
        // The pulses above are attempts: only the beats taken make the timed
        // one the last.
        prep = (!on_reset && cut != 0) ? cut - 1 : 0;
        if (env.tx_drain.taken[phy] != prep)
          `uvm_error(get_type_name(), $sformatf(
                     {"scenario not reached: PHY%0d transferred %0d of the intended %0d TX beats ",
                      "before the withdrawal window"}, phy, env.tx_drain.taken[phy], prep))
        fork
          if (on_reset) sw_reset_core();
          withdraw_timeline(phy, on_reset, in_le, offset, cut != 0);
        join
        wait_cycles($urandom_range(40, 5));
        if (!on_reset) sw_reset_core();
        lc.down_exit_on = LSM_EXIT_INTERNAL;
      end
    join
    lc.down_exit_on = exit_on;
    end_drain(phy);
  endtask

  // Runs the clocks around the withdrawal: makes each setting its lead before
  // the clock planned for it, notes what the pins then did, and reports a miss
  // of the aim. Settings are made after the models have run on an edge
  // (uvm_wait_for_nba_region), so none depends on the order of processes.
  protected task withdraw_timeline(int unsigned phy, bit on_reset, bit in_le, int offset,
                                   bit mid_flit);
    ucie_fdi_cfg fc = cfg.fdi_cfg[phy];
    int          lead = in_le ? STAY_LEAD : EXIT_LEAD;
    int          c = 0;         // this clock
    int          plan_w = -1;   // the clock in which pl_stallreq is to be low first
    int          plan_t = -1;   // ... and the one in which the last beat is to be taken
    int          w = -1;        // the same as they came
    int          t = -1;
    int          r = -1;        // the first clock of the core reset
    int          n_beats = 0;
    int          want_beats = (!on_reset && mid_flit && offset >= 0) ? 1 : 0;
    bit          ack_q = 1'b0;  // lp_stallack in the clock before
    bit          acked = 1'b0;  // ... at the withdrawal
    logic [3:0]  sts = 'x;      // pl_state_sts at the withdrawal
    bit          hit;
    string       where = "with the move to Reset";
    if (in_le) where = "in LinkError";
    if (!on_reset) begin
      plan_t = 20 + (offset < 0 ? -offset : 0);
      plan_w = plan_t + 1 + offset;
    end
    do begin
      @(env.rst.vif.mon_cb);
      c++;
      if (on_reset && plan_w < 0 && reset_write())
        plan_w = c + reset_lat + offset;
      if (r < 0 && env.rst.vif.mon_cb.core_rst_n === 1'b0) r = c;
      if (env.fdi[phy].vif.mon_cb.lp_valid === 1'b1 && env.fdi[phy].vif.mon_cb.lp_irdy === 1'b1 &&
          env.fdi[phy].vif.mon_cb.pl_trdy === 1'b1) begin
        t = c;
        n_beats++;
      end
      if (w < 0 && env.fdi[phy].vif.mon_cb.pl_stallreq === 1'b0) begin
        w = c;
        acked = ack_q;
        sts = env.fdi[phy].vif.mon_cb.pl_state_sts;
      end
      ack_q = env.fdi[phy].vif.mon_cb.lp_stallack === 1'b1;
      uvm_wait_for_nba_region();
      if (!on_reset && mid_flit) begin
        if (c == plan_t - TRDY_LEAD) fc.trdy_pct = 100;
        if (c == plan_t - TRDY_LEAD + 1) fc.trdy_pct = 0;
      end
      if (plan_w > 0 && c == plan_w - lead) begin
        if (in_le) fc.le_stall_drain = 1'b0;
        else cfg.lsm_cfg.down_exit_on = LSM_EXIT_INTERNAL;
      end
    end while (c < AIM_WAIT && !(w > 0 && c > w + 4 && (on_reset ? r > 0 : c > plan_t + 4)));
    // The test's own aim, not a DUT check: what the DUT answered is FDI-R09's.
    hit = w > 0 && sts === (in_le ? FDI_STS_LINKERROR : FDI_STS_RESET);
    if (on_reset) hit &= reset_lat > 0 && r > 0 && w == r + offset && n_beats == 0;
    else hit &= w == plan_w && n_beats == want_beats && (want_beats == 0 || t == plan_t);
    if (!hit)
      `uvm_error(get_type_name(), $sformatf(
                 {"scenario +le_withdraw=%s +withdraw_at=%0d not reached on PHY%0d: request low ",
                  "in clock %0d (planned %0d) with pl_state_sts 0x%0h, core reset in %0d, last ",
                  "beat in %0d (planned %0d), %0d beats taken (-1: never)"},
                 le_withdraw_name(on_reset), offset, phy, w, plan_w, sts, r, t, plan_t,
                 n_beats))
    else
      `uvm_info(get_type_name(), $sformatf(
                {"request withdrawn %s on PHY%0d, %0d clocks from the critical clock (%s), ",
                 "stall acknowledged %0b"}, where, phy, offset, le_withdraw_name(on_reset), acked),
                UVM_LOW)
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
