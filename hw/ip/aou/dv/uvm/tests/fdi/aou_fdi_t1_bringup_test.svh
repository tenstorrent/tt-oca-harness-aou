// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// FDI bringup on the real DUT, with UCIe state encodings:
// 1. reset; the L2 agent runs the Adapter side of bringup (clk_req
//    handshake, inband_pres) with pl_clk_req released, so the DUT waits in
//    WAIT_PRESENCE until I_SW_ACTIVATE_START; meanwhile pl_inband_pres drops
//    for 30 clocks, with its pl_clk_req in the same clock or, in about one run
//    in seven, 1 to clk_req_window clocks after the drop
//    (+ucie_inband_drop_clk_lag=N forces it);
// 2. the DUT reaches Active (O_FDI_LINK_UP); empty flits with cancels,
//    poisoned cancelled halves and bubbles go to the DUT RX;
// 3. L1 entry and exit while the AoU core is still DISABLED: L1 is entered
//    only from DISABLED (MAS 7.3.6), and this bench has no remote die to
//    answer the activation below, so the core never leaves ACTIVATE after it.
//    The Adapter ends L1, or the DUT does first (aou_l1_exit_seq). Then a
//    second L1 entry that an activation request meets, so the DUT wants the
//    Adapter awake again while the last pl_wake_ack may still be high;
// 4. APB AOU_INIT.activate_start (0x08 bit 0) makes the core send an
//    ActivateReq, which the L1 monitor must capture on the DUT TX;
// 5. link events (Retrain) and more flits.
// Derived tests replace step 3 (pre_activate()) and step 5 (link_events());
// any L1 entry belongs in step 3.
// The bringup model and the L1/L2 rule checks run throughout. Software's
// part of LinkError recovery (MAS §7.3.6) runs in the background: once
// O_FDI_FSM_STATE reports LinkError it writes AOU_CON0.AOU_SW_RESET after a
// random delay (+sw_reset_delay_max=N bounds it), before or after the
// Adapter has reached Reset. Until then the DUT must hold the link down
// (guide §6.6.3), which the bringup model checks.
class aou_fdi_t1_bringup_test extends uvm_test;
  `uvm_component_utils(aou_fdi_t1_bringup_test)

  aou_fdi_t1_env  env;
  aou_fdi_msg_log msg_log;
  uvm_tlm_analysis_fifo #(ucie_flit_item) tx_fifo;

  virtual aou_apb_if #(.ADDR_W(32), .DATA_W(32)) apb_vif;
  virtual ucie_fdi_lsm_if lsm_vif;
  virtual aou_bringup_if  brg_vif;

  int unsigned link_timeout = 20000;
  int unsigned sw_reset_delay_max = 300;
  int unsigned n_flits_sent;
  int unsigned n_sw_reset;
  bit          saw_linkreset;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    env = aou_fdi_t1_env::type_id::create("env", this);
    msg_log = aou_fdi_msg_log::type_id::create("msg_log");
    tx_fifo = new("tx_fifo", this);
    if (!uvm_config_db #(virtual aou_apb_if #(.ADDR_W(32), .DATA_W(32)))::get(
            this, "", "apb", apb_vif))
      `uvm_fatal(get_type_name(), "no apb in config_db")
    if (!uvm_config_db #(virtual ucie_fdi_lsm_if)::get(this, "", "fdi_lsm", lsm_vif))
      `uvm_fatal(get_type_name(), "no fdi_lsm in config_db")
    if (!uvm_config_db #(virtual aou_bringup_if)::get(this, "", "aou_bringup", brg_vif))
      `uvm_fatal(get_type_name(), "no aou_bringup in config_db")
    void'($value$plusargs("sw_reset_delay_max=%d", sw_reset_delay_max));
    configure();
    draw_drop_lag();
  endfunction

  virtual function void configure();
    env.lsm_cfg.clk_req_hold_bringup = 1'b0;
    foreach (env.fdi_cfg[p]) env.fdi_cfg[p].trdy_policy = UCIE_TRDY_HOLES;
  endfunction

  // The lag of the pl_inband_pres drop's pl_clk_req (see run_phase): in about
  // one run in seven 1 to clk_req_window clocks, otherwise 0. Drawn here,
  // after configure() and before the L2 agent's build_phase reads its
  // plusargs and prints its configuration, so that print shows the value
  // used. +ucie_inband_drop_clk_lag=N forces the lag (0: off).
  function void draw_drop_lag();
    string how = "drawn";
    int unsigned forced;
    if (env.lsm_cfg.clk_req_hold_bringup) return;
    if (ucie_fdi_pkg::plusarg_int("ucie_inband_drop_clk_lag",
                                   {env.get_full_name(), ".lsm"}, forced)) begin
      how = "plusarg";
      env.lsm_cfg.inband_drop_clk_lag = forced;
    end else begin
      env.lsm_cfg.inband_drop_clk_lag = $urandom_range(6) == 0 ?
          $urandom_range(env.lsm_cfg.clk_req_window > 1 ? env.lsm_cfg.clk_req_window : 1, 1) :
          0;
    end
    `uvm_info(get_type_name(), $sformatf({"pl_inband_pres drop in WAIT_PRESENCE: pl_clk_req ",
              "%0d clocks after the drop (inband_drop_clk_lag, %s)"},
              env.lsm_cfg.inband_drop_clk_lag, how), UVM_LOW)
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    env.fdi[0].mon.ap_tx.connect(tx_fifo.analysis_export);
  endfunction

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    apb_vif.drv_cb.psel <= 1'b0;
    apb_vif.drv_cb.penable <= 1'b0;
    apb_vif.drv_cb.pwrite <= 1'b0;
    apb_vif.drv_cb.paddr <= '0;
    apb_vif.drv_cb.pwdata <= '0;
    fork
      collect_tx();
      watch_linkreset();
      sw_reset_on_linkerror();
    join_none

    while (lsm_vif.mon_cb.rst_n !== 1'b1 || lsm_vif.mon_cb.pl_inband_pres !== 1'b1)
      @(lsm_vif.mon_cb);
    repeat (20) @(lsm_vif.mon_cb);
    if (!env.lsm_cfg.clk_req_hold_bringup) begin
      // The DUT waits in WAIT_PRESENCE with pl_clk_req released; losing
      // presence sends it back to RESET. Each drop has a pl_clk_req handshake
      // (UCIe r3.0 §10.2.3.2 rule 5). Usually the model raises pl_clk_req in
      // the clock of the drop: the DUT starts its wake on it and returns to
      // RESET from there. When pl_wake_ack answers that wake before the drop
      // reaches the DUT, the DUT requests Active for a clock and returns to
      // NOP with pl_inband_pres low; the model takes that as no request
      // (§10.3.3.8, §10.2.3.2 last paragraph). In about one run in seven the
      // model drops pl_inband_pres first and raises pl_clk_req 1 to
      // clk_req_window clocks later (inband_drop_clk_lag): rule 5 lets the
      // level move without waiting for lp_clk_ack, and only names an order for
      // assertion, so this order is legal by inference but uncommon (Figure
      // 10-13 shows the request first). The DUT then goes from WAIT_PRESENCE
      // straight to RESET. The lag is drawn in build_phase (draw_drop_lag()).
      // When pl_inband_pres rises again pl_clk_req falls in that same clock,
      // so the DUT waits for the software trigger again.
      env.lsm.drv.do_inband_drop(30);
      repeat (10) @(lsm_vif.mon_cb);
    end
    `uvm_info(get_type_name(), "pulsing I_SW_ACTIVATE_START", UVM_LOW)
    env.fdi_layer.pulse_sw(LSM_SW_ACTIVATE, 2);
    wait_link_up("bringup");

    send_flits(16, 50);
    pre_activate();
    `uvm_info(get_type_name(), "APB write AOU_INIT.activate_start", UVM_LOW)
    apb_write(32'h0000_0008, 32'h0000_0001);
    wait_activate_req();

    link_events();
    send_flits(8, 25);
    repeat (200) @(lsm_vif.mon_cb);
    phase.drop_objection(this);
  endtask

  // Runs with the link Active and the AoU core still DISABLED, the only state
  // L1 is entered from (MAS 7.3.6).
  virtual task pre_activate();
    `uvm_info(get_type_name(), "L1 entry and exit, AoU DISABLED", UVM_LOW)
    l1_cycle();
    wait_link_up("L1 exit");
    send_flits(4, 50);
    l1_meets_activate();
  endtask

  // I_SW_ACTIVATE_START in one of the first clocks of L1: the DUT leaves L1 at
  // once, and the Adapter answers its lp_wake_req with the PM exit.
  local task l1_meets_activate();
    ucie_lsm_event_seq entry = ucie_lsm_event_seq::of(LSM_EV_L1_ENTRY, "l1_entry");
    int unsigned n = 0;
    fork
      entry.start(env.lsm.sqr);
      begin
        while (env.lsm.drv.state != LSM_L1 && n++ < link_timeout) @(lsm_vif.mon_cb);
        repeat ($urandom_range(3)) @(lsm_vif.mon_cb);
        `uvm_info(get_type_name(), "pulsing I_SW_ACTIVATE_START on the L1 entry", UVM_LOW)
        env.fdi_layer.pulse_sw(LSM_SW_ACTIVATE, 2);
      end
    join
    wait_link_up("L1 exit on an activation request");
    send_flits(4, 50);
  endtask

  // L1 entry, then its end by the Adapter or the DUT; the caller waits for Active.
  task l1_cycle();
    ucie_lsm_event_seq l1_entry = ucie_lsm_event_seq::of(LSM_EV_L1_ENTRY, "l1_entry");
    aou_l1_exit_seq    l1_exit = aou_l1_exit_seq::type_id::create("l1_exit");
    l1_entry.start(env.lsm.sqr);
    l1_exit.drv = env.lsm.drv;
    l1_exit.start(env.lsm.sqr);
  endtask

  // Runs after the activation, with the core in ACTIVATE (its ActivateReq is
  // never answered): no L1 here.
  virtual task link_events();
    ucie_lsm_event_seq retrain = ucie_lsm_event_seq::of(LSM_EV_RETRAIN, "retrain");
    `uvm_info(get_type_name(), "Adapter-initiated Retrain", UVM_LOW)
    retrain.start(env.lsm.sqr);
    wait_link_up("retrain");
  endtask

  task send_flits(int unsigned n, int unsigned cancel_pct);
    ucie_flit_seq seq = ucie_flit_seq::type_id::create("flits");
    seq.n_flits = n;
    seq.cancel_pct = cancel_pct;
    seq.bubble_pct = 20;
    seq.start(env.fdi[0].sqr);
    n_flits_sent += n;
  endtask

  task wait_link_up(string what);
    int unsigned n;
    while (!(brg_vif.mon_cb.fdi_link_up === 1'b1 && env.lsm.drv.link_active)) begin
      @(lsm_vif.mon_cb);
      if (++n == link_timeout) begin
        `uvm_error(get_type_name(), $sformatf("%s: link not up after %0d cycles", what, n))
        return;
      end
    end
    `uvm_info(get_type_name(), $sformatf("%s: link up", what), UVM_LOW)
  endtask

  task wait_activate_req();
    int unsigned n;
    while (msg_log.n_activate_req == 0) begin
      @(lsm_vif.mon_cb);
      if (++n == link_timeout) begin
        `uvm_error(get_type_name(), "no ActivateReq from the DUT TX")
        return;
      end
    end
    `uvm_info(get_type_name(), $sformatf("ActivateReq seen after %0d cycles", n), UVM_LOW)
  endtask

  // One APB transfer at a time: the test's own writes and the background
  // AOU_SW_RESET of sw_reset_on_linkerror() share the bus.
  semaphore apb_sem = new(1);
  // Set by a derived test while it reads or clears a status bit the reset
  // would wipe; sw_reset_on_linkerror() waits for it to clear.
  protected bit sw_reset_hold;

  task apb_write(bit [31:0] addr, bit [31:0] data);
    apb_sem.get();
    @(apb_vif.drv_cb);
    apb_vif.drv_cb.psel <= 1'b1;
    apb_vif.drv_cb.penable <= 1'b0;
    apb_vif.drv_cb.pwrite <= 1'b1;
    apb_vif.drv_cb.paddr <= addr;
    apb_vif.drv_cb.pwdata <= data;
    @(apb_vif.drv_cb);
    apb_vif.drv_cb.penable <= 1'b1;
    do @(apb_vif.drv_cb); while (apb_vif.drv_cb.pready !== 1'b1);
    if (apb_vif.drv_cb.pslverr !== 1'b0)
      `uvm_error(get_type_name(), $sformatf("APB write 0x%0h: PSLVERR", addr))
    apb_vif.drv_cb.psel <= 1'b0;
    apb_vif.drv_cb.penable <= 1'b0;
    apb_sem.put();
  endtask

  local task collect_tx();
    forever begin
      ucie_flit_item f;
      tx_fifo.get(f);
      msg_log.log_flit(f);
    end
  endtask

  local task watch_linkreset();
    forever begin
      @(lsm_vif.mon_cb);
      if (brg_vif.mon_cb.int_req_linkreset === 1'b1 && !saw_linkreset) begin
        saw_linkreset = 1'b1;
        `uvm_error(get_type_name(), "the DUT requested LinkReset (O_AOU_REQ_LINKRESET)")
      end
    end
  endtask

  // Software's LinkError handling (MAS §7.3.6): AOU_CON0.AOU_SW_RESET once
  // O_FDI_FSM_STATE reports LinkError, after a random delay. The write lands
  // only after the Adapter has left Active: AOU_CORE's TX is gated by
  // pl_state_sts alone, so a reset while the Adapter still accepts flits would
  // tear the one in flight. A working Adapter answers lp_state_req within
  // cycles, long before any interrupt service; the wait only matters when it
  // does not.
  local task sw_reset_on_linkerror();
    bit ok;
    logic [3:0] le = sts_code(LSM_LINKERROR, ok);
    forever begin
      int unsigned delay;
      @(lsm_vif.mon_cb);
      if (brg_vif.mon_cb.fdi_fsm_state !== le) continue;
      while (env.lsm.drv.state == LSM_ACTIVE) @(lsm_vif.mon_cb);
      delay = $urandom_range(sw_reset_delay_max);
      repeat (delay) @(lsm_vif.mon_cb);
      while (sw_reset_hold) @(lsm_vif.mon_cb);
      `uvm_info(get_type_name(), $sformatf(
                "LinkError: software writes AOU_CON0.AOU_SW_RESET (+%0d cycles, pl_state_sts %s)",
                delay, env.lsm.drv.state.name()), UVM_LOW)
      // The reset takes effect, and the link may come back and meet the next
      // LinkError, before the APB transfer completes. So watch the state leave
      // this LinkError from the write's start: waiting after the write would
      // take that next LinkError for this one and never answer it.
      fork
        apb_write(32'h0000_0004, 32'h0000_0010);
        while (brg_vif.mon_cb.fdi_fsm_state === le) @(lsm_vif.mon_cb);
      join
      n_sw_reset++;
    end
  endtask

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (msg_log.n_activate_req == 0) `uvm_error(get_type_name(), "no ActivateReq captured")
    // A flit the model abandons or drops when the link goes down never arrives.
    if (env.fdi[0].mon.n_rx_flits + env.fdi_cfg[0].gate.n_abandoned +
        env.fdi_cfg[0].gate.n_dropped != n_flits_sent)
      `uvm_error(get_type_name(), $sformatf(
                 "monitor saw %0d RX flits, %0d sent, %0d abandoned, %0d dropped",
                 env.fdi[0].mon.n_rx_flits, n_flits_sent, env.fdi_cfg[0].gate.n_abandoned,
                 env.fdi_cfg[0].gate.n_dropped))
    // With checks on, the model has already reported each mismatch.
    if (env.fdi_layer.model != null && env.fdi_layer.model.n_mismatch != 0 &&
        !env.lsm_cfg.checks_en)
      `uvm_error(get_type_name(), $sformatf("bringup model: %0d mismatches",
                                            env.fdi_layer.model.n_mismatch))
  endfunction

  // The rule ledgers (checkers/aou_rule_log.svh and the UCIe FDI model's) for
  // scripts/rule_inventory.py.
  function void report_phase(uvm_phase phase);
    string q[$];
    super.report_phase(phase);
    if (n_sw_reset != 0)
      `uvm_info(get_type_name(), $sformatf("%0d AOU_SW_RESET writes after LinkError", n_sw_reset),
                UVM_LOW)
    aou_rule_log::lines(q);
    foreach (q[i]) `uvm_info(get_type_name(), q[i], UVM_NONE)
    // The UCIe FDI model keeps its own ledger.
    ucie_fdi_pkg::ucie_rule_log::lines(q);
    foreach (q[i]) `uvm_info(get_type_name(), q[i], UVM_NONE)
  endfunction
endclass
