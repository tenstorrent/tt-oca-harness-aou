// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Interrupt status, masks and write-1-to-clear (plan 19.5, 19.9, 19.11,
// 19.12; MAS interrupts-errors 4, software-operation 7.1/7.2). Modes:
//   w1c   (old aou_int_w1c_test) the local software is off. A remote
//         ActivateReq sets INT_ACTIVATE_START and a remote DeactivateReq
//         INT_DEACTIVATE_START; reading them or writing 0 leaves them (and the
//         interrupt) set, writing 1 clears them. Then an ActivateAck in
//         ENABLED sets LP_LINKRESET.INVALID_ACTMSG_ERR, which behaves the same
//         and takes INVALID_ACTMSG_INFO with it; the link is recovered.
//   early every RP gets a bufferable write whose remote completion is an
//         error at the same time: early OKAY, then WRITE_RESP_ERR with ID and
//         type, and INT_EARLY_RESP_ERR until the last RP is cleared. +mask=1
//         sets INT_EARLY_RESP_MASK: status still set, interrupt low until the
//         mask is cleared (the mask gates the pin, not the status: MAS 7.2.2
//         and interrupts-errors 4).
//   multi on every RP at once an early-response error and a WriteResp
//         nobody asked for (AXI_SLV_ID_MISMATCH_EN programmed while the
//         activation FSM is DISABLED, MAS 7.2.2), then an
//         ActivateAck in ENABLED (LinkReset). All three interrupts and every
//         status bit are set; clearing one source leaves the others; the link
//         is recovered. (An M-port ID mismatch cannot join: the unrequested
//         response it needs is illegal AXI, and a DUT that never takes it ends
//         the scenario with a hard reset; aou_id_mismatch_vseq covers it.)
//   race  on every RP, a write-1-to-clear swept across the cycle a new error
//         sets the bit, for the early-response error and the subordinate BID
//         and RID mismatches: the new error must never be lost (interim
//         expectation: no document says whether a set or a clear in the same
//         cycle wins; the bench requires the set to win).
// Knobs: +mode=all|w1c|early|multi|race +mask=0|1 +race_span=<cycles>.
class aou_int_vseq extends aou_err_base_vseq;
  `uvm_object_utils(aou_int_vseq)

  static const bit [63:0] EARLY_BASE = 64'h0000_0064_0000_0000;

  bit          masked;
  int unsigned n_early;     // early-response errors provoked (scoreboard AXI-S01)
  int unsigned rise_cyc;    // result of early_err(): cycles to the interrupt, 0 if none

  function new(string name = "aou_int_vseq");
    super.new(name);
  endfunction

  // Called by the test before the scoreboard copies the memories.
  static function void add_regions(aou_t1_env_cfg c);
    for (int unsigned r = 0; r < c.n_rp; r++)
      for (int unsigned k = 0; k < 64; k++)
        c.remote_cfg.mem.add_error_region(early_addr(r, k), early_addr(r, k) + EARLY_STRIDE - 1,
                                          early_resp_of(k));
  endfunction

  // One full-width beat of the widest RP (1024 bits) per region, so a write
  // never reaches the next region's response.
  static const bit [63:0] EARLY_STRIDE = 64'h80;

  static function bit [63:0] early_addr(int unsigned rp, int unsigned k);
    return EARLY_BASE + 64'(rp) * 64'h0100_0000 + 64'(k % 64) * EARLY_STRIDE;
  endfunction

  static function bit [1:0] early_resp_of(int unsigned k);
    return k[0] ? AOU_AXI_DECERR : AOU_AXI_SLVERR;
  endfunction

  task body();
    string mode = arg_str("mode", "all");
    masked = arg_int("mask", 0) != 0;
    // Every early OKAY replaces the error the scoreboard expects.
    if (mode != "w1c") expect_event("AXI-S01", 1, 0);
    if (mode inside {"all", "early", "multi", "race"}) expect_event("INT_EARLY_RESP_ERR", 1, 0);
    if (mode inside {"all", "multi", "race"}) expect_event("INT_SI0_ID_MISMATCH", 1, 0);
    if (mode inside {"all", "w1c", "multi"}) begin
      expect_event("INT_REQ_LINKRESET", 1, mode == "all" ? 2 : 1);
      expect_event("AOU-R40", 0, 0);
    end
    link_up();
    // w1c ends with a software reset, which clears every SFR, and leaves the
    // activation FSM DISABLED.
    if (mode inside {"all", "w1c"}) w1c_part();
    // MAS 7.2.2: AXI_SLV_ID_MISMATCH_EN is programmed while DISABLED, before
    // any AXI traffic.
    if (mode inside {"all", "multi", "race"}) enable_slv_id_check();
    sw_activate();
    check_traffic(num_txns);
    // Early response only around the parts that need it: the scoreboard
    // checks memory when B arrives, which an early B precedes.
    if (mode inside {"all", "early"}) begin
      set_early(1'b1);
      early_part();
      set_early(1'b0);
    end
    if (mode inside {"all", "multi"}) begin
      set_early(1'b1);
      multi_part();
      set_early(1'b0);
    end
    if (mode inside {"all", "race"}) begin
      set_early(1'b1);
      race_part();
      set_early(1'b0);
    end
    check_traffic(num_txns);
    sw_deactivate();
    if (env.expects.is_expected("AXI-S01") && env.expects.count("AXI-S01") != n_early)
      `uvm_error(get_type_name(), $sformatf(
          "T1-E09: %0d early OKAYs replaced an error, %0d provoked",
                                            env.expects.count("AXI-S01"), n_early))
  endtask

  // ---------------------------------------------------------------------
  // Reads twice and writes 0: the bit stays set and so does the interrupt
  // (irq "" for none); then writes 1: both clear, and so does `info`.
  task w1c_check(uvm_reg_field f, string irq, string what, uvm_reg_field info = null,
                 int info_val = 0);
    check_field(f, 1, "T1-E10", {what, ": set"});
    check_field(f, 1, "T1-E10", {what, ": a read does not clear"});
    if (info != null) check_field(info, uvm_reg_data_t'(info_val), "T1-E10", {what, ": INFO"});
    wr(f, 0);
    check_field(f, 1, "T1-E10", {what, ": writing 0 does not clear"});
    if (irq != "") check_pin(irq, 1'b1, "T1-E10", {what, ": interrupt after writing 0"});
    wr(f, 1);
    check_field(f, 0, "REG-R04", {what, ": after write-1-to-clear"});
    if (info != null) check_field(info, 0, "T1-E10", {what, ": INFO clears with the error"});
    if (irq != "") check_pin(irq, 1'b0, "T1-E10", {what, ": interrupt after write-1-to-clear"});
  endtask

  // MAS 3.7.8: change EARLY_BRESP_EN only with no write pending
  // (WRITE_RESP_DONE = 1).
  task set_early(bit en);
    bit ok;
    drain();
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      poll(rpf("write_early_response", r, "write_resp_done"), 1, ok);
      if (!ok)
        `uvm_error(get_type_name(), $sformatf("T1-E11: RP%0d WRITE_RESP_DONE not 1 when idle", r))
      wr(rpf("write_early_response", r, "early_bresp_en"), int'(en));
    end
  endtask

  task wait_pin(string irq, int unsigned timeout);
    int unsigned n = 0;
    while (!pin(irq) && n++ < timeout) wait_cycles(1);
    if (!pin(irq)) `uvm_error(get_type_name(), {"T1-E10: ", irq, " not raised"})
  endtask

  task w1c_part();
    aou_core rm = p_sequencer.regs;
    env.sw_isr.enable = 1'b0;
    `uvm_info(get_type_name(), "w1c: remote ActivateReq", UVM_LOW)
    env.l3.model.lnk.request_activate();
    env.l3.model.kick();
    wait_pin("INT_ACTIVATE_START", cfg.act_timeout);
    check_field(rm.aou_init.int_activate_start, 1, "T1-E10", "INT_ACTIVATE_START: set");
    check_field(rm.aou_init.int_activate_start, 1, "T1-E10", "INT_ACTIVATE_START: read again");
    wr(rm.aou_init.int_activate_start, 0);
    check_field(rm.aou_init.int_activate_start, 1, "T1-E10", "INT_ACTIVATE_START: after writing 0");
    check_pin("INT_ACTIVATE_START", 1'b1, "T1-E10", "after writing 0");
    write_field(rm.aou_init.activate_start, 1);
    fork
      wait_l3(AOU_LS_ENABLED, cfg.act_timeout);
      env.status.wait_act_state(1'b1, cfg.act_timeout);
    join
    if (!l3_ok || !env.status.act_ok) `uvm_error(get_type_name(), "T1-V03: activation incomplete")
    w1c_check(rm.aou_init.int_activate_start, "INT_ACTIVATE_START", "INT_ACTIVATE_START");
    check_traffic(num_txns);

    `uvm_info(get_type_name(), "w1c: remote DeactivateReq", UVM_LOW)
    env.l3.model.lnk.request_deactivate();
    env.l3.model.maybe_release_deact();
    env.l3.model.kick();
    wait_pin("INT_DEACTIVATE_START", cfg.act_timeout);
    check_field(rm.aou_init.int_deactivate_start, 1, "T1-E10", "INT_DEACTIVATE_START: set");
    wr(rm.aou_init.int_deactivate_start, 0);
    check_field(rm.aou_init.int_deactivate_start, 1, "T1-E10",
                "INT_DEACTIVATE_START: after writing 0");
    write_field(rm.aou_init.deactivate_start, 1);
    env.l3.model.maybe_release_deact();
    env.l3.model.kick();
    fork
      wait_l3(AOU_LS_DISABLED, cfg.act_timeout);
      env.status.wait_act_state(1'b0, cfg.act_timeout);
    join
    if (!l3_ok || !env.status.act_ok) `uvm_error(get_type_name(), "T1-V05: deactivation incomplete")
    w1c_check(rm.aou_init.int_deactivate_start, "INT_DEACTIVATE_START", "INT_DEACTIVATE_START");
    wait_cycles(32);

    `uvm_info(get_type_name(), "w1c: ActivateAck in ENABLED (LP_LINKRESET)", UVM_LOW)
    env.sw_isr.enable = 1'b1;
    ensure_link();
    sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    env.sw_isr.wait_idle();
    env.sw_isr.enable = 1'b0;
    inject("act_ack");
    wait_cycles(1000);
    w1c_check(rm.lp_linkreset.invalid_actmsg_err, "", "LP_LINKRESET.INVALID_ACTMSG_ERR",
              rm.lp_linkreset.invalid_actmsg_info, int'(AOU_ACT_ACK));
    recover(null, 1'b0);   // body() reprograms and activates
  endtask

  // ---------------------------------------------------------------------
  // A bufferable write from RP rp's local manager into the k-th remote error
  // block: early OKAY, then the remote error. rise_cyc: cycles from the start
  // to INT_EARLY_RESP_ERR (0 if it did not rise, or was already high).
  task early_err(int unsigned rp, int unsigned k, bit [9:0] id, int unsigned watch = 0);
    aou_axi_txn t = mk(1'b0, rp, AOU_AXI_WR, id, early_addr(rp, k), 0, 4'b0011);
    n_early++;
    rise_cyc = 0;
    fork
      run_one(1'b0, rp, t);
      begin
        int unsigned n = 0;
        while (watch != 0 && n < watch && !pin("INT_EARLY_RESP_ERR")) begin
          wait_cycles(1);
          n++;
        end
        if (watch != 0 && n < watch) rise_cyc = n;
      end
    join
  endtask

  // Polls rp's WRITE_RESP_ERR until set.
  task wait_early_status(int unsigned rp);
    bit ok;
    poll(rpf("write_early_response", rp, "write_resp_err"), 1, ok);
    if (!ok)
      `uvm_error(get_type_name(), $sformatf("T1-E11: RP%0d WRITE_RESP_ERR not set", rp))
  endtask

  task early_part();
    aou_core rm = p_sequencer.regs;
    bit [9:0] ids[];
    ids = new[cfg.n_rp];
    if (masked) wr(rm.aou_interrupt_mask.int_early_resp_mask, 1);
    foreach (ids[r]) ids[r] = 10'($urandom_range(10'h3FF));
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      fork
        automatic int unsigned rr = r;
        begin
          early_err(rr, rr + 1, ids[rr]);
          wait_early_status(rr);
        end
      join_none
    end
    wait fork;
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      string what = $sformatf("RP%0d early-response error", r);
      check_field(rpf("write_early_response", r, "write_resp_err_id_info"),
                  uvm_reg_data_t'(ids[r]), "T1-E11",
                  what);
      check_field(rpf("write_early_response", r, "write_resp_err_type_info"),
                  uvm_reg_data_t'(early_resp_of(r + 1)), "T1-E11", what);
    end
    check_pin("INT_EARLY_RESP_ERR", !masked, "T1-E06", "every RP's error pending");
    if (masked) begin
      wr(rm.aou_interrupt_mask.int_early_resp_mask, 0);
      check_pin("INT_EARLY_RESP_ERR", 1'b1, "T1-E07",
                "mask cleared with errors pending");
    end
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      string what = $sformatf("RP%0d early-response error", r);
      wr(rpf("write_early_response", r, "write_resp_err"), 1);
      check_field(rpf("write_early_response", r, "write_resp_err"), 0, "REG-R04", what);
      check_field(rpf("write_early_response", r, "write_resp_err_id_info"), 0, "T1-E11",
                  {what, ": ID clears with the error"});
      check_field(rpf("write_early_response", r, "write_resp_err_type_info"), 0, "T1-E11",
                  {what, ": type clears with the error"});
      check_pin("INT_EARLY_RESP_ERR", r + 1 < cfg.n_rp, "T1-E12",
                $sformatf("%0d of %0d RPs cleared", r + 1, cfg.n_rp));
    end
  endtask

  // ---------------------------------------------------------------------
  task multi_part();
    aou_core rm = p_sequencer.regs;
    string srcs[3] = '{"INT_EARLY_RESP_ERR", "INT_SI0_ID_MISMATCH", "INT_REQ_LINKRESET"};
    string order[$];
    bit [9:0] ids[];
    bit [9:0] bogus[];
    ids = new[cfg.n_rp];
    bogus = new[cfg.n_rp];
    drain();
    foreach (ids[r]) begin
      ids[r] = 10'($urandom_range(10'h1FF));
      bogus[r] = 10'($urandom_range(10'h3FF, 10'h200));
    end
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      aou_msg_wresp m = aou_msg_wresp::type_id::create("bogus_b");
      m.rp = env.l3.cfg.dest_rp[r];
      m.id = bogus[r];
      m.resp = AOU_AXI_OKAY;
      env.l3.send(m);
      fork
        automatic int unsigned rr = r;
        begin
          early_err(rr, rr + 8, ids[rr]);
          wait_early_status(rr);
        end
      join_none
    end
    env.l3.model.kick();
    wait fork;
    drain();
    env.sw_isr.wait_idle();
    env.sw_isr.enable = 1'b0;
    inject("act_ack");
    wait_cycles(1000);
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      string what = $sformatf("RP%0d, all sources", r);
      check_field(rpf("write_early_response", r, "write_resp_err"), 1, "T1-E12", what);
      check_field(rpf("write_early_response", r, "write_resp_err_id_info"),
                  uvm_reg_data_t'(ids[r]), "T1-E12",
                  what);
      check_field(rpf("axi_slv_id_mismatch_err", r, "axi_slv_bid_mismatch_err"), 1, "T1-E12", what);
      check_field(rpf("axi_slv_id_mismatch_err", r, "axi_slv_bid_mismatch_info"),
                  uvm_reg_data_t'(bogus[r]),
                  "T1-E12", what);
    end
    check_field(rm.lp_linkreset.invalid_actmsg_err, 1, "T1-E12", "all sources");
    foreach (srcs[i]) check_pin(srcs[i], 1'b1, "T1-E12", "all sources pending");
    foreach (srcs[i]) order.push_back(srcs[i]);
    order.shuffle();
    foreach (order[i]) begin
      case (order[i])
        "INT_EARLY_RESP_ERR":
          for (int unsigned r = 0; r < cfg.n_rp; r++)
            wr(rpf("write_early_response", r, "write_resp_err"), 1);
        "INT_SI0_ID_MISMATCH":
          for (int unsigned r = 0; r < cfg.n_rp; r++)
            wr(rpf("axi_slv_id_mismatch_err", r, "axi_slv_bid_mismatch_err"), 1);
        default: wr(rm.lp_linkreset.invalid_actmsg_err, 1);
      endcase
      for (int unsigned j = 0; j < order.size(); j++)
        check_pin(order[j], j > i, "T1-E12", $sformatf("after clearing %s", order[i]));
    end
    recover();
  endtask

  // ---------------------------------------------------------------------
  // Race of a write-1-to-clear with a new error, for every RP the build has
  // and every W1C source the bench can provoke on demand: the early-response
  // error (WRITE_RESP_ERR) and the subordinate BID and RID mismatches
  // (AXI_SLV_ID_MISMATCH_ERR_RPn, a WriteResp or ReadData from the remote die
  // that answers nothing). Not swept: the M-port ID mismatch (it needs an
  // unrequested response on the M port, illegal AXI), the write watchdog
  // (it expires once per core reset; aou_t1_wdt_chk judges a clear in the
  // cycle of an expiry wherever it happens), and the LinkReset causes and the
  // activation interrupts (each trial would need a time-out or a link
  // recovery). Expectation (T1-E08, interim: no document orders a set and a
  // clear in the same cycle; the RDL and MAS interrupts-errors 4 define only
  // the W1C itself): the new error is never lost.
  localparam int RACE_EARLY = 0;
  localparam int RACE_SLV_B = 1;
  localparam int RACE_SLV_R = 2;

  static function string race_name(int kind);
    case (kind)
      RACE_EARLY: return "early-response error";
      RACE_SLV_B: return "subordinate BID mismatch";
      default:    return "subordinate RID mismatch";
    endcase
  endfunction

  static function string race_irq(int kind);
    return kind == RACE_EARLY ? "INT_EARLY_RESP_ERR" : "INT_SI0_ID_MISMATCH";
  endfunction

  function uvm_reg_field race_field(int kind, int unsigned rp, bit info);
    case (kind)
      RACE_EARLY:
        return rpf("write_early_response", rp, info ? "write_resp_err_id_info" : "write_resp_err");
      RACE_SLV_B:
        return rpf("axi_slv_id_mismatch_err", rp,
                   info ? "axi_slv_bid_mismatch_info" : "axi_slv_bid_mismatch_err");
      default:
        return rpf("axi_slv_id_mismatch_err", rp,
                   info ? "axi_slv_rid_mismatch_info" : "axi_slv_rid_mismatch_err");
    endcase
  endfunction

  // Provokes one error of the kind on RP rp with ID id; rise_cyc: cycles to
  // the interrupt when watch is non-zero (0 if it did not rise).
  task provoke(int kind, int unsigned rp, int unsigned k, bit [9:0] id, int unsigned watch = 0);
    if (kind == RACE_EARLY) begin
      early_err(rp, k, id, watch);
      return;
    end
    rise_cyc = 0;
    if (kind == RACE_SLV_B) begin
      aou_msg_wresp m = aou_msg_wresp::type_id::create("race_b");
      m.rp = 2'(cfg.l3_cfg.dest_rp[rp]);
      m.id = id;
      m.resp = AOU_AXI_OKAY;
      env.l3.send(m);
    end else begin
      aou_msg_rdata m = aou_msg_rdata::type_id::create("race_r");
      m.rp = 2'(cfg.l3_cfg.dest_rp[rp]);
      m.id = id;
      m.last = 1'b1;
      m.dlength = 2'd0;
      env.l3.send(m);
    end
    env.l3.model.kick();
    if (watch != 0) begin
      int unsigned n = 0;
      while (n < watch && !pin(race_irq(kind))) begin
        wait_cycles(1);
        n++;
      end
      if (n < watch) rise_cyc = n;
    end
  endtask

  task race_part();
    aou_core rm = p_sequencer.regs;
    drain();
    if (masked) wr(rm.aou_interrupt_mask.int_early_resp_mask, 0);
    // Fixed latencies make the sweep land where it aims.
    apply_timing(AOU_AXI_TIMING_ZERO, 0);
    for (int unsigned r = 0; r < cfg.n_rp; r++) race_one(RACE_EARLY, r);
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      race_one(RACE_SLV_B, r);
      race_one(RACE_SLV_R, r);
    end
    apply_timing(cfg.local_timing, cfg.remote_lat_max);
    // An unrequested response is outside the protocol: the documents define
    // its error report (MAS 7.2.2) and nothing after it, so software recovers
    // as from any undefined state, with AOU_SW_RESET (MAS 7.3.6), and
    // activates again.
    drain();
    sw_reset();
  endtask

  // Trial 0 measures when the interrupt rises after the error is provoked (L)
  // and how long a register write takes (W); trial k starts the
  // write-1-to-clear L - W + k cycles after the error, k in [-span, span]
  // (before it when that is negative), so its clearing cycle crosses the
  // setting cycle.
  task race_one(int kind, int unsigned rp);
    uvm_reg_field f = race_field(kind, rp, 1'b0);
    string irq = race_irq(kind);
    string what = $sformatf("race RP%0d %s", rp, race_name(kind));
    int unsigned span = arg_int("race_span", 24);
    int unsigned lat;
    int unsigned wlen;
    int unsigned lost = 0;
    int unsigned n_cleared = 0;
    time t0;
    provoke(kind, rp, 40, 10'h155, 4000);
    lat = rise_cyc;
    if (kind == RACE_EARLY) wait_early_status(rp);
    wait_cycles(200);
    t0 = $time;
    wr(f, 1);
    wlen = int'(($time - t0) / 1ns);
    check_pin(irq, 1'b0, "T1-E10", {what, ": cleared before the sweep"});
    if (lat == 0) begin
      `uvm_error(get_type_name(), {"T1-E08: ", what, ": ", irq, " did not rise in calibration"})
      return;
    end
    `uvm_info(get_type_name(), $sformatf("%s: interrupt %0d cycles after the error; W1C takes %0d",
                                         what, lat, wlen), UVM_LOW)
    for (int k = -int'(span); k <= int'(span); k++) begin
      // A write slower than the error starts first: the error waits instead.
      int start = int'(lat) - int'(wlen) + k;
      int unsigned rises0 = irq_rises(irq);
      bit [9:0] id = 10'(k + 512);
      fork
        begin
          if (start < 0) wait_cycles(-start);
          provoke(kind, rp, 41 + (k + span) % 20, id);
        end
        begin
          if (start > 0) wait_cycles(start);
          wr(f, 1);
        end
      join
      wait_cycles(400);
      if (irq_rises(irq) == rises0) begin
        lost++;
        `uvm_error(get_type_name(), $sformatf({"T1-E08: %s offset %0d: the error never raised ",
                   "%s; the W1C cleared it"}, what, k, irq))
      end
      if (pin(irq)) begin
        check_field(race_field(kind, rp, 1'b1), uvm_reg_data_t'(id), "T1-E11",
                    $sformatf("%s offset %0d: the late error's ID", what, k));
        wr(f, 1);
      end else begin
        n_cleared++;
      end
      check_pin(irq, 1'b0, "T1-E10", $sformatf("%s offset %0d: cleared", what, k));
    end
    `uvm_info(get_type_name(), $sformatf({"%s: %0d trials, %0d cleared after the set, ",
              "%0d still set at the end, %0d lost"}, what, 2 * span + 1, n_cleared,
              2 * span + 1 - n_cleared, lost), UVM_LOW)
  endtask
endclass
