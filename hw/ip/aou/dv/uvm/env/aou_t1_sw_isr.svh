// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The local die's software as the MAS describes it (software-operation 7.3.5):
// on INT_ACTIVATE_START it sets AOU_INIT.ACTIVATE_START and, once the DUT is
// ENABLED, clears the interrupt; on INT_DEACTIVATE_START it sets
// DEACTIVATE_START and clears the interrupt once DISABLED. This is what lets
// the remote die start activation or deactivation on its own. enable = 0
// leaves the interrupts to the test. hold_act defers the INT_ACTIVATE_START
// service while software reprograms after a core reset (MAS 7.3.6).
// Software is one thread: once it decides to reset the core (begin_reset())
// it starts no new activation or deactivation service until the core reset has
// been seen (the env's flush ends the window). An interrupt that rises in that
// window is the old core's: the reset clears it, and the new core raises it
// again if its condition still holds. Without this, a service starting just
// before a core reset sends its ACTIVATE_START write after the reset: behind
// the AOU_SW_RESET write for a software reset, or, for a hard reset (I_RESETN),
// held by the reset agent until the resets are released. Either way it lands
// on the new core before software has reprogrammed it.
// Before DEACTIVATE_START (quiesce(), also used when the test itself starts a
// deactivation) software stops its AXI managers from issuing new requests
// until DISABLED; requests already issued complete normally. It sets
// DEACTIVATE_START once the managers have stopped (7.3.4), so it also waits
// until no request is part-way onto the bus.
// After DEACTIVATE_START software polls AOU_INIT until DISABLED, as the MAS PM
// entry sequence has it (7.3.6: ACTIVATE_STATE_DISABLED, SLV_TR_COMPLETE and
// MST_TR_COMPLETE), waiting 8-64 core cycles after each read
// (poll_deact_status(), also used when the test itself starts a deactivation);
// state_timeout bounds the waits, not counting the reads. The poll ends with
// the deactivation it belongs to: on DISABLED reached since that deactivation
// began, on its cancel (a reset) or on a link loss, without waiting out the
// gap. The value decides nothing here: the wait for the state output does, and
// aou_t1_tr_done_chk judges every value read.
// drain_before_deact also waits for every response first (7.3.3: software
// that guarantees this may shorten DEACTIVATE_TIME_OUT_VALUE; AoU 8.3.2
// option 1). hold_on_deact = 0 breaks the rule on purpose (negative tests).
// Every AOU_INIT write from the services keeps ACTIVATE_START and
// DEACTIVATE_START at 1 while a service has set one and the DUT has not yet
// cleared it (on ENABLED or DISABLED, or a core reset; I_PRESETN alone keeps
// AOU_INIT): the register loads both bits on every write (RDL), so writing 0
// there withdraws a pending request. Without this, the activation service's
// interrupt clear could cancel a DEACTIVATE_START the deactivation service had
// just written, and the deactivation never ends.
// The test's own start writes go through write_start() and are kept the same
// way: activate() and deactivate() (aou_base_test_seq), after wait_idle(), and
// dut_activate(), which several sequences also call directly. Sequences that
// write a start bit through their own register sequence are not recorded: a
// service write landing after theirs, before the DUT leaves the state, would
// withdraw it. They write in these conditions: aou_int_vseq, and
// aou_deact_ctrl_vseq's PropertyReq part, with the services off;
// aou_act_after_deact_vseq, aou_act_rx_drain_vseq and aou_link_event_vseq
// after quiesce(), which stops the local managers, not after wait_idle();
// aou_invalid_actmsg_vseq and aou_linkreset_timeout_vseq after their own
// traffic has completed; and, by design, aou_deact_decision_vseq with one of
// its writes still open and aou_deact_ctrl_vseq's stuck-credit part with the
// services on and its traffic stalled in flight. The tests' other AOU_INIT
// writes (the time-out value, interrupt bits) also load both start bits, with
// 0, so one landing while a start bit is pending would withdraw it the same
// way. A write whose value was built just before the DUT cleared a start bit,
// and that lands after the DUT has already left that state, sets the bit
// again. That needs a whole handshake to finish within one AOU_INIT write; the
// model accepts it.
// The wait for the new state is bounded (state_timeout cycles) and ends early
// when INT_REQ_LINKRESET rises or the env cancels it (cancel(), on every
// reset); the interrupt is then left for whoever recovers the link. After a
// time-out alone the interrupt stays pending, and since it can only rise
// again once cleared, software still clears it when the state arrives later
// by another path (the test's own activation, say), as 7.3.5 asks.
// On INT_MI0_ID_MISMATCH software reads every RP's ERROR_INFO to find the
// mismatch, clears the SPLIT_RID/BID_MISMATCH_ERR bits it read set with write 1
// and reads the registers it cleared again (MAS software-operation, AXI ID
// Mismatch Error: software reads ERROR_INFO for the ID and clears each error
// with write 1; interrupts-errors 4, INT_MI0_ID_MISMATCH). The clear also ends
// the DUT's TX credit block on an ID mismatch. service_id_mismatch = 0 leaves
// it to the test.
// On INT_FDI_LINK_DOWN (the link lost with AoU in use; the DUT is DISABLED
// by then) software reads AOU_INIT first, since AOU_SW_RESET clears the status
// with every other register, then clears the sticky bit with write 1 (MAS
// interrupts-errors 4, INT_FDI_LINK_DOWN; software-operation, LinkReset
// sequence: "read AOU_INIT, AOU_SW_RESET, ..."). The rest of the recovery,
// AOU_SW_RESET while the link is down and the link restart, is the system's
// (aou_base_test_seq::sys_reset, D18), not this ISR's. service_link_down = 0
// leaves the bit to the test.
class aou_t1_sw_isr extends uvm_component;
  `uvm_component_utils(aou_t1_sw_isr)

  aou_t1_status     status;
  aou_core          rm;
  aou_apb_sequencer apb_sqr;
  aou_axi_mgr_driver mgr[];     // the local AXI managers software controls
  bit               enable = 1'b1;
  bit               hold_on_deact = 1'b1;
  bit               drain_before_deact = 1'b0;
  bit               held = 1'b0;
  bit               hold_act = 1'b0; // defer INT_ACTIVATE_START (reprogramming after a core reset)
  bit               resetting = 1'b0; // software is resetting the core: start no service
  bit               service_id_mismatch = 1'b1;
  bit               service_link_down = 1'b1;
  int unsigned      n_link_down;
  int unsigned      n_rp = 1;
  int unsigned      n_id_mismatch;
  int unsigned      state_timeout = 20000;
  int unsigned      n_act;
  int unsigned      n_deact;
  int unsigned      n_cancelled;
  int unsigned      busy;       // interrupts being serviced
  uvm_event         idle_ev;

  protected int unsigned gen;   // bumped by cancel()
  protected bit          ok_r[2]; // wait_state() result per service kind
  protected bit          tmo_r[2]; // wait_state() ended on state_timeout alone
  // Per kind (1 = ACTIVATE_START, 0 = DEACTIVATE_START): a service set the bit
  // at state entry count start_n0 and the DUT may not have cleared it yet.
  protected bit          start_on[2];
  protected int unsigned start_n0[2];
  protected semaphore    init_lock = new(1); // one AOU_INIT write at a time

  function new(string name, uvm_component parent);
    super.new(name, parent);
    idle_ev = new("idle_ev");
  endfunction

  // Returns once no interrupt is being serviced. While INT_DEACTIVATE_START
  // is pending the DUT's bringup controller takes the link down again, so
  // activation waits for this.
  task wait_idle();
    while (busy != 0) idle_ev.wait_trigger();
  endtask

  // Abandons any service in progress at its next wait (after a reset or a
  // LinkReset the state it waits for may never come).
  function void cancel();
    gen++;
  endfunction

  // The core reset (I_RESETN or AOU_SW_RESET) cleared AOU_INIT, start bits
  // included; I_PRESETN alone keeps them (the SFRs are on the core reset).
  function void core_reset();
    start_on = '{default: 1'b0};
  endfunction

  // The current cancel generation: a wait that took it ends once cancel() runs
  // (poll_deact_status()).
  function int unsigned generation();
    return gen;
  endfunction

  // Software has decided to reset the core: from here until the env's flush
  // (end_reset()) no activation or deactivation service starts, and one in
  // progress that has not yet written ACTIVATE_START or DEACTIVATE_START skips
  // the write. The caller (sw_reset_core(), hard_reset()) waits for
  // wait_idle() before it writes AOU_SW_RESET or drives I_RESETN, so the APB
  // transfers a service still has to make complete on the old core.
  function void begin_reset();
    resetting = 1'b1;
    cancel();
  endfunction

  function void end_reset();
    resetting = 1'b0;
  endfunction

  // Stops (on = 1) or resumes new requests from every local AXI manager.
  function void hold_requests(bit on);
    if (on != held)
      `uvm_info(get_type_name(), on ? "local managers: no new requests" :
                "local managers: issuing again", UVM_MEDIUM)
    held = on;
    foreach (mgr[r]) if (mgr[r] != null) mgr[r].hold_new = on;
  endfunction

  protected function int unsigned count_reqs(bit answered);
    int unsigned n = 0;
    foreach (mgr[r])
      if (mgr[r] != null) n += answered ? mgr[r].issued() : mgr[r].issuing();
    return n;
  endfunction

  // Software's part before it sets DEACTIVATE_START (see the header). Bounded
  // by state_timeout; a reset or LinkReset ends the wait.
  task quiesce();
    int unsigned g = gen;
    int unsigned n = 0;
    if (!hold_on_deact) begin
      `uvm_info(get_type_name(),
                "hold_on_deact=0: requests keep issuing (MAS 7.3.5 broken on purpose)", UVM_LOW)
      return;
    end
    hold_requests(1'b1);
    while ((drain_before_deact && count_reqs(1'b1) != 0) || count_reqs(1'b0) != 0) begin
      @(status.vif.mon_cb);
      if (g != gen || link_lost()) return;
      if (++n >= state_timeout) begin
        `uvm_info(get_type_name(), $sformatf("quiesce: %0d request(s) open after %0d cycles",
                                             count_reqs(drain_before_deact), n), UVM_LOW)
        return;
      end
    end
  endtask

  protected function void done();
    busy--;
    idle_ev.trigger();
  endfunction

  task write_field(uvm_reg_field f, uvm_reg_data_t value);
    aou_t1_field_seq s = aou_t1_field_seq::type_id::create("s");
    s.rm = rm;
    s.apb_sqr = apb_sqr;
    s.f = f;
    s.value = value;
    s.start(null);
  endtask

  // ACTIVATE_START (act = 1) or DEACTIVATE_START set by a service and not yet
  // cleared by the DUT, which clears it on reaching ENABLED or DISABLED.
  protected function bit start_pending(bit act);
    if (start_on[act] && reached(act, start_n0[act])) start_on[act] = 1'b0;
    return start_on[act];
  endfunction

  // Writes 1 to field f of AOU_INIT (a start bit or a W1C interrupt bit), with
  // every start bit still pending kept at 1 (header). The value is computed
  // under the lock, so two services cannot each write the other's bit as 0.
  protected task write_init(uvm_reg_field f);
    aou_reg_base_seq s = aou_reg_base_seq::type_id::create("s");
    s.rm = rm;
    s.apb_sqr = apb_sqr;
    init_lock.get();
    s.want_value(f, 1);
    if (start_pending(1'b1)) s.want_value(rm.aou_init.activate_start, 1);
    if (start_pending(1'b0)) s.want_value(rm.aou_init.deactivate_start, 1);
    s.commit();
    init_lock.put();
  endtask

  // A start bit the test sets itself (aou_base_test_seq activate() and
  // deactivate()): recorded as if a service had set it, so every later
  // AOU_INIT write of a service keeps it until the DUT clears it.
  task write_start(bit act);
    start_n0[act] = act ? status.n_enabled : status.n_disabled;
    start_on[act] = 1'b1;
    write_init(act ? rm.aou_init.activate_start : rm.aou_init.deactivate_start);
  endtask

  // A write of 1 to INT_ACTIVATE_START that the test asks for; it keeps the
  // start bits still pending.
  task clear_act_irq();
    write_init(rm.aou_init.int_activate_start);
  endtask

  task read_reg(uvm_reg rg, output uvm_reg_data_t v);
    aou_reg_base_seq s = aou_reg_base_seq::type_id::create("s");
    s.rm = rm;
    s.apb_sqr = apb_sqr;
    s.rd_reg(rg, v);
  endtask

  // The DUT has been ENABLED (en=1) or DISABLED since the service began
  // (entries counted from n0). DISABLED can last only a few cycles when the
  // remote die re-activates at once (AoU 8.4), less than the APB write that
  // precedes the wait, so the level alone can miss it.
  protected function bit reached(bit en, int unsigned n0);
    return (en ? status.enabled : status.disabled) ||
           (en ? status.n_enabled : status.n_disabled) != n0;
  endfunction

  // The link is lost: the state a service waits for may never come.
  protected function bit link_lost();
    return status.vif.mon_cb.int_req_linkreset === 1'b1 ||
           status.vif.mon_cb.int_fdi_link_down === 1'b1;
  endfunction

  // Waits for ENABLED (en=1) or DISABLED, reached since entry count n0;
  // ok_r[en] = 0 when cancelled, on INT_REQ_LINKRESET / INT_FDI_LINK_DOWN or
  // after state_timeout cycles.
  protected task wait_state(bit en, int unsigned g, int unsigned n0);
    int unsigned n = 0;
    ok_r[en] = 1'b1;
    tmo_r[en] = 1'b0;
    while (!reached(en, n0)) begin
      @(status.vif.mon_cb);
      if (g != gen || link_lost() || ++n >= state_timeout) begin
        ok_r[en] = 1'b0;
        tmo_r[en] = g == gen && !link_lost();
        break;
      end
    end
  endtask

  // The deactivation a poll belongs to is over: DISABLED reached since entry
  // count n0, cancelled since generation g, or the link lost.
  protected function bit deact_over(int unsigned g, int unsigned n0);
    return reached(1'b0, n0) || g != gen || link_lost();
  endfunction

  // Polls AOU_INIT until the deactivation that began at generation g and
  // DISABLED entry count n0 (both taken by the caller before it quiesced
  // and wrote DEACTIVATE_START) is over, or state_timeout cycles of gaps
  // (header).
  task poll_deact_status(int unsigned g, int unsigned n0);
    int unsigned n = 0;
    while (!deact_over(g, n0) && n < state_timeout) begin
      uvm_reg_data_t v;
      int unsigned gap = $urandom_range(64, 8);
      read_reg(rm.aou_init, v);
      for (int unsigned i = 0; i < gap && !deact_over(g, n0); i++) begin
        @(status.vif.mon_cb);
        n++;
      end
    end
  endtask

  // Clears the interrupt a timed-out service left pending once its state
  // arrives; a reset or LinkReset recovery (cancel()) ends the wait. Its
  // write counts as busy; the wait does not, since it has no bound but the
  // state or a cancel. A start bit set through write_start() is kept by the
  // write in any order.
  protected task late_clear(bit act, int unsigned g, int unsigned n0);
    while (!reached(act, n0)) begin
      @(status.vif.mon_cb);
      if (g != gen) return;
    end
    `uvm_info(get_type_name(), $sformatf("%s: state reached late, clearing the interrupt",
              act ? "INT_ACTIVATE_START" : "INT_DEACTIVATE_START"), UVM_LOW)
    busy++;
    write_init(act ? rm.aou_init.int_activate_start : rm.aou_init.int_deactivate_start);
    done();
  endtask

  protected task service(bit act);
    int unsigned g = gen;
    int unsigned n0 = act ? status.n_enabled : status.n_disabled;
    busy++;
    if (act) n_act++;
    else n_deact++;
    if (!act) quiesce();
    if (g == gen) begin
      `uvm_info(get_type_name(), $sformatf("%s: setting %s",
                act ? "INT_ACTIVATE_START" : "INT_DEACTIVATE_START",
                act ? "ACTIVATE_START" : "DEACTIVATE_START"), UVM_LOW)
      start_n0[act] = act ? status.n_enabled : status.n_disabled;
      start_on[act] = 1'b1;
      write_init(act ? rm.aou_init.activate_start : rm.aou_init.deactivate_start);
    end
    fork
      wait_state(act, g, n0);
      if (!act) poll_deact_status(g, n0);
    join
    // Requests issued from here on wake the link again (7.3.5 INT_ACTIVATE_START
    // condition 2, 7.3.6).
    if (!act) hold_requests(1'b0);
    if (ok_r[act]) begin
      write_init(act ? rm.aou_init.int_activate_start : rm.aou_init.int_deactivate_start);
    end else begin
      n_cancelled++;
      `uvm_info(get_type_name(), $sformatf("%s service abandoned (reset, LinkReset or time-out)",
                act ? "INT_ACTIVATE_START" : "INT_DEACTIVATE_START"), UVM_LOW)
      if (tmo_r[act])
        fork
          late_clear(act, g, n0);
        join_none
    end
    done();
  endtask

  // Reads every RP's ERROR_INFO and clears the manager-side ID-mismatch errors
  // it read set, then reads the cleared registers again, until the interrupt
  // stays low (bounded: a response the DUT keeps presenting re-sets the error
  // after every clear, MAS software-operation, AXI ID Mismatch Error).
  protected task service_id_mismatch_irq();
    int unsigned n = 0;
    while (service_id_mismatch && status.vif.mon_cb.int_mi0_id_mismatch === 1'b1 && n++ < 16) begin
      bit cleared[$];
      n_id_mismatch++;
      `uvm_info(get_type_name(), "INT_MI0_ID_MISMATCH: reading ERROR_INFO, clearing what is set",
                UVM_LOW)
      for (int unsigned r = 0; r < n_rp; r++) begin
        uvm_reg rg = rm.get_reg_by_name($sformatf("error_info_rp%0d", r));
        uvm_reg_field fr = rg.get_field_by_name("split_rid_mismatch_err");
        uvm_reg_field fb = rg.get_field_by_name("split_bid_mismatch_err");
        uvm_reg_data_t v;
        read_reg(rg, v);
        cleared.push_back(v[fr.get_lsb_pos()] || v[fb.get_lsb_pos()]);
        if (v[fr.get_lsb_pos()]) write_field(fr, 1);
        if (v[fb.get_lsb_pos()]) write_field(fb, 1);
      end
      foreach (cleared[r]) begin
        uvm_reg_data_t v;
        if (cleared[r]) read_reg(rm.get_reg_by_name($sformatf("error_info_rp%0d", r)), v);
      end
      repeat (4) @(status.vif.mon_cb);
    end
  endtask

  // Software's first step on a link loss (MAS 7.3.6): read AOU_INIT, clear
  // the sticky INT_FDI_LINK_DOWN with write 1 (not when a reset came between
  // the two). Bounded like the ID-mismatch service; the pin stays high only
  // while the bit is set.
  protected task service_link_down_irq();
    int unsigned g = gen;
    int unsigned n = 0;
    busy++;
    while (service_link_down && g == gen && status.vif.mon_cb.int_fdi_link_down === 1'b1 &&
           n++ < 4) begin
      uvm_reg_data_t v;
      n_link_down++;
      `uvm_info(get_type_name(),
                "INT_FDI_LINK_DOWN: FDI link lost, reading AOU_INIT and clearing the interrupt",
                UVM_LOW)
      read_reg(rm.aou_init, v);
      if (g != gen) break;
      write_init(rm.aou_init.int_fdi_link_down);
      repeat (4) @(status.vif.mon_cb);
    end
    done();
  endtask

  task run_phase(uvm_phase phase);
    fork
      forever begin
        status.mi0_id_mismatch_ev.wait_trigger();
        service_id_mismatch_irq();
      end
      forever begin
        status.link_down_ev.wait_trigger();
        service_link_down_irq();
      end
      forever begin
        status.act_start_ev.wait_trigger();
        while (hold_act) @(status.vif.mon_cb);
        if (enable && !resetting) service(1'b1);
      end
      forever begin
        status.deact_start_ev.wait_trigger();
        if (enable && !resetting) service(1'b0);
      end
    join
  endtask
endclass
