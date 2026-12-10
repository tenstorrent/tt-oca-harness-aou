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
//         cycle wins; the bench requires the set to win). Each trial measures
//         where the clear and the set landed, and each sweep reports how many
//         trials landed at each clear-minus-set offset.
//   idle  with nothing pending, while ENABLED: every interrupt status
//         register read with the masks all clear and again all set (status
//         clear, every pin low), and a write of 1 to each clear W1C status
//         bit, which leaves it clear and raises nothing (RDL W1C fields and
//         AOU_INTERRUPT_MASK; MAS interrupts-errors 4: the mask gates the pin,
//         not the status).
// Knobs: +mode=all|w1c|early|multi|race|idle +mask=0|1 +race_span=<cycles>
//        +race_extra=<trials>.
class aou_int_vseq extends aou_err_base_vseq;
  `uvm_object_utils(aou_int_vseq)

  static const bit [63:0] EARLY_BASE = 64'h0000_0064_0000_0000;

  bit          masked;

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
    // The early OKAYs and INT_EARLY_RESP_ERR are predicted by the scoreboard
    // and aou_early_bresp_chk (MAS 3.7.3), which the test builds.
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
    // any AXI traffic. A core reset clears it, so it goes through
    // program_cfg(): the recoveries below write it again before activating.
    if (mode inside {"all", "multi", "race"}) begin
      aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("idchk");
      for (int unsigned r = 0; r < cfg.n_rp; r++) f.slv_id_chk[r] = 1;
      program_cfg(f);
    end
    sw_activate();
    check_traffic(num_txns);
    if (mode inside {"all", "idle"}) idle_part();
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
  // The registers holding interrupt status bits, with those bits: LP_LINKRESET
  // (INT_REQ_LINKRESET), AOU_INIT (INT_ACTIVATE_START, INT_DEACTIVATE_START,
  // INT_FDI_LINK_DOWN), and per RP ERROR_INFO (INT_MI0_ID_MISMATCH),
  // WRITE_EARLY_RESPONSE (INT_EARLY_RESP_ERR, INT_EARLY_WDT_ERR) and
  // AXI_SLV_ID_MISMATCH_ERR (INT_SI0_ID_MISMATCH).
  function void status_fields(output uvm_reg_field f[$]);
    aou_core rm = p_sequencer.regs;
    f = '{rm.lp_linkreset.act_ack_err, rm.lp_linkreset.deact_ack_err,
          rm.lp_linkreset.invalid_actmsg_err, rm.lp_linkreset.msgcredit_err,
          rm.aou_init.int_activate_start, rm.aou_init.int_deactivate_start,
          rm.aou_init.int_fdi_link_down};
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      f.push_back(rpf("error_info", r, "split_bid_mismatch_err"));
      f.push_back(rpf("error_info", r, "split_rid_mismatch_err"));
      f.push_back(rpf("write_early_response", r, "write_resp_err"));
      f.push_back(rpf("write_early_response", r, "wdt_trans_timeout_err"));
      f.push_back(rpf("axi_slv_id_mismatch_err", r, "axi_slv_bid_mismatch_err"));
      f.push_back(rpf("axi_slv_id_mismatch_err", r, "axi_slv_rid_mismatch_err"));
    end
  endfunction

  // Reads every register of f once; v[i] is field f[i] as read.
  task read_status(uvm_reg_field f[$], output uvm_reg_data_t v[$]);
    uvm_reg_data_t rv[string];
    v.delete();
    foreach (f[i]) begin
      uvm_reg rg = f[i].get_parent();
      if (!rv.exists(rg.get_name())) begin
        aou_reg_base_seq s = aou_reg_base_seq::type_id::create("s");
        uvm_reg_data_t d;
        prep_reg(s);
        s.rd_reg(rg, d);
        rv[rg.get_name()] = d;
      end
      v.push_back((rv[rg.get_name()] & aou_reg_policy::field_mask(f[i])) >> f[i].get_lsb_pos());
    end
  endtask

  task check_pins_low(string rule, string why);
    for (int unsigned i = 0; i < aou_t1_status::N_INT; i++)
      check_pin(aou_t1_status::int_name(i), 1'b0, rule, why);
  endtask

  // Nothing pending: status reads with the masks clear and all set, and a
  // write-1-to-clear of every clear status bit (see the header, mode idle).
  // AXI_SLV_ID_MISMATCH_ERR_RPn is read, never written: it also holds
  // AXI_SLV_ID_MISMATCH_EN, which software writes only while DISABLED (MAS
  // software-operation, AXI ID Mismatch Error). A W1C to AOU_INIT also writes
  // its RW fields; the write keeps their values (ACTIVATE_START has
  // self-cleared in ENABLED; MAS software-operation, LinkReset sequence).
  task idle_part();
    aou_core rm = p_sequencer.regs;
    uvm_reg_field f[$];
    uvm_reg_field msk[$];
    uvm_reg_data_t v[$];
    uvm_reg_data_t v2[$];
    uvm_reg_data_t m0;
    aou_reg_base_seq s;
    drain();
    env.sw_isr.wait_idle();
    status_fields(f);
    `uvm_info(get_type_name(), "idle: status reads and write-1-to-clear with nothing pending",
              UVM_LOW)
    begin
      uvm_reg_field all[$];
      rm.aou_interrupt_mask.get_fields(all);
      foreach (all[i]) if (!aou_reg_policy::is_reserved(all[i])) msk.push_back(all[i]);
    end
    m0 = rm.aou_interrupt_mask.get_mirrored_value();
    // Masks clear.
    s = aou_reg_base_seq::type_id::create("s");
    prep_reg(s);
    foreach (msk[i]) s.want_value(msk[i], 0);
    s.commit();
    read_status(f, v);
    check_pins_low("T1-E10", "nothing pending, masks clear");
    // Write 1 to every clear W1C bit; a bit that reads set is left alone.
    s = aou_reg_base_seq::type_id::create("s");
    prep_reg(s);
    foreach (f[i]) begin
      if (f[i].get_name().substr(0, 7) == "axi_slv_") continue;
      if (v[i] != 0) begin
        `uvm_info(get_type_name(), {"idle: ", f[i].get_full_name(), " reads set, not written"},
                  UVM_LOW)
        continue;
      end
      s.want_value(f[i], 1);
    end
    s.commit();
    read_status(f, v2);
    foreach (f[i])
      if (v[i] == 0 && v2[i] != 0)
        `uvm_error(get_type_name(), $sformatf(
            "REG-R04: %s set by a write of 1 while clear", f[i].get_full_name()))
    check_pins_low("T1-E10", "write 1 to clear status bits");
    // Masks all set.
    s = aou_reg_base_seq::type_id::create("s");
    prep_reg(s);
    foreach (msk[i]) s.want_value(msk[i], 1);
    s.commit();
    read_status(f, v);
    check_pins_low("T1-E10", "nothing pending, masks set");
    // Back to the masks the test had.
    s = aou_reg_base_seq::type_id::create("s");
    prep_reg(s);
    foreach (msk[i])
      s.want_value(msk[i], (m0 & aou_reg_policy::field_mask(msk[i])) >> msk[i].get_lsb_pos());
    s.commit();
  endtask

  // ---------------------------------------------------------------------
  // A bufferable write from RP rp's local manager into the k-th remote error
  // block: early OKAY, then the remote error.
  task early_err(int unsigned rp, int unsigned k, bit [9:0] id);
    aou_axi_txn t = mk(1'b0, rp, AOU_AXI_WR, id, early_addr(rp, k), 0, 4'b0011);
    run_one(1'b0, rp, t);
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
      m.id = bogus[r];
      m.resp = AOU_AXI_OKAY;
      send_rsp_to_port(m, r);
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
    // The recovery's software reset clears AXI_SLV_ID_MISMATCH_EN (MAS
    // interrupts-errors 4); the race part that follows in mode all needs it.
    recover(last_prog);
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

  // Provokes one error of the kind on RP rp with ID id.
  task provoke(int kind, int unsigned rp, int unsigned k, bit [9:0] id);
    if (kind == RACE_EARLY) begin
      early_err(rp, k, id);
      return;
    end
    if (kind == RACE_SLV_B) begin
      aou_msg_wresp m = aou_msg_wresp::type_id::create("race_b");
      m.id = id;
      m.resp = AOU_AXI_OKAY;
      send_rsp_to_port(m, rp);
    end else begin
      aou_msg_rdata m = aou_msg_rdata::type_id::create("race_r");
      m.id = id;
      m.last = 1'b1;
      m.dlength = 2'd0;
      send_rsp_to_port(m, rp);
    end
    env.l3.model.kick();
  endtask

  task race_part();
    aou_core rm = p_sequencer.regs;
    string off = "";
    drain();
    // With AXI_SLV_ID_MISMATCH_EN clear an unrequested response sets no error
    // bit and no interrupt (MAS 7.2.2), so every subordinate trial would fail.
    // A core reset since the enable was written, not reprogrammed, would do
    // that: report it once instead.
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      uvm_reg_data_t v;
      rd(rpf("axi_slv_id_mismatch_err", r, "axi_slv_id_mismatch_en"), v);
      if (v != 1) off = {off, $sformatf(" RP%0d", r)};
    end
    if (off != "")
      `uvm_fatal(get_type_name(), {"race needs the subordinate response-ID check on ",
                                   "(AXI_SLV_ID_MISMATCH_EN), but it is clear on", off})
    if (masked) wr(rm.aou_interrupt_mask.int_early_resp_mask, 0);
    // Fixed latencies make the sweep land where it aims.
    apply_timing(AOU_AXI_TIMING_ZERO, 0, 1'b1);
    for (int unsigned r = 0; r < cfg.n_rp; r++) race_one(RACE_EARLY, r);
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      race_one(RACE_SLV_B, r);
      race_one(RACE_SLV_R, r);
    end
    apply_timing(cfg.local_timing, cfg.remote_lat_max, 1'b0);
    // An unrequested response is outside the protocol: the documents define
    // its error report (MAS 7.2.2) and nothing after it, so software recovers
    // as from any undefined state, with AOU_SW_RESET (MAS 7.3.6), and
    // activates again.
    drain();
    sw_reset(last_prog);
  endtask

  // The sweep aims each trial at a clear-minus-set offset t (core cycles) and
  // measures where the clear and the set actually landed. Two latencies
  // jitter and cannot be predicted per trial: the error's own (about ten
  // cycles for the early-response error) and the write's, which reaches the
  // core only on a PCLK edge. So each trial starts on a PCLK edge, the write
  // a fixed lead after it (the clear then lands in the same PCLK phase every
  // time), and the error t cycles off the gap measured most often: only the
  // error's start moves, one core cycle per step. (The most frequent gap, not
  // the mean: the latencies have a tail, and a mean biased by it aims one
  // cycle off every time.) Where the error would have to start before the
  // trial, the lead grows instead (never clamped). The sweep covers t in
  // [-race_span, race_span]; then up to race_extra more trials aim at any
  // offset in [-2, 2] not yet reached. Each sweep reports how many trials
  // landed at each offset; reaching an offset is stimulus quality, so a miss
  // is reported, not an error (aou_t1_irq_chk's clear_race bin covers the
  // same-edge case).
  protected virtual aou_wdt_if race_vif;
  protected int unsigned race_irq_i;     // the interrupt's bit in aou_wdt_if.ints
  protected int unsigned race_n;         // trials so far (the error's ID and region)
  protected int unsigned race_lost;
  protected int unsigned race_cleared;
  protected int unsigned race_unseen;    // trials whose clear or set was not seen
  protected int          race_hist[int]; // trials per measured offset
  protected int          race_lead;      // core cycles from the trial's start to the write
  protected int          race_gcnt[int]; // trials per measured gap at this lead
  protected int          race_g;         // the gap to aim with: the most frequent

  // Watches the core clock for n cycles from the trial's start, or until both
  // are seen: clr, the cycle the SFR's APB port is in the setup cycle of a
  // write to addr, which is the edge the write-1-to-clear acts on; set, the
  // edge the status bit was set on, one before the interrupt is first seen
  // high (the pin is low when a trial starts, and follows the status bit;
  // aou_t1_irq_chk judges pins and writes on the same port). The write is
  // only visible in PCLK steps on the bench's APB side and crosses a clock
  // bridge after it, so the core-side port is the only place its clearing
  // edge can be seen. -1: not seen.
  protected task race_watch(bit [15:0] addr, int n, output int clr, output int set);
    clr = -1;
    set = -1;
    for (int c = 1; c <= n && (clr < 0 || set < 0); c++) begin
      @(race_vif.mon_cb);
      if (clr < 0 && race_vif.mon_cb.psel === 1'b1 && race_vif.mon_cb.penable === 1'b0 &&
          race_vif.mon_cb.pwrite === 1'b1 && race_vif.mon_cb.paddr == addr)
        clr = c;
      if (set < 0 && race_vif.mon_cb.ints[race_irq_i] === 1'b1) set = c - 1;
    end
  endtask

  // One trial aimed at offset t (no aim when calibrating), with the outcome
  // checks: the new error is never lost, its ID reads back while it stays
  // set, and the interrupt is clear at the end.
  task race_trial(int kind, int unsigned rp, int t, bit calibrate = 1'b0);
    uvm_reg_field f = race_field(kind, rp, 1'b0);
    string irq = race_irq(kind);
    string what = $sformatf("race RP%0d %s", rp, race_name(kind));
    int unsigned rises0 = irq_rises(irq);
    bit [9:0] id = 10'(512 + race_n);
    int unsigned region = 41 + race_n % 20;
    int e = calibrate ? race_lead : race_lead + race_g - t;
    int clr;
    int set;
    if (e < 0) begin
      // The error would have to start before the trial: move the write
      // later. Its PCLK phase changes with the lead, so the gap is
      // measured afresh.
      race_lead += 8 - e;
      race_gcnt.delete();
      e = 8;
    end
    race_n++;
    @(env.apb.cfg.vif.mon_cb);
    @(race_vif.mon_cb);
    fork
      begin
        repeat (e) @(race_vif.mon_cb);
        provoke(kind, rp, region, id);
      end
      begin
        repeat (race_lead) @(race_vif.mon_cb);
        wr(f, 1);
      end
      race_watch(16'(f.get_parent().get_offset()), race_lead + e + 1000, clr, set);
    join
    `uvm_info(get_type_name(), $sformatf({"%s trial %0d aimed at %0d: error after %0d, write ",
              "after %0d cycles; clear on cycle %0d, set on cycle %0d"}, what, race_n, t, e,
              race_lead, clr, set), UVM_HIGH)
    if (clr >= 0 && set >= 0) begin
      int d = clr - set;
      int g = d - race_lead + e;
      race_hist[d] = race_hist.exists(d) ? race_hist[d] + 1 : 1;
      race_gcnt[g] = race_gcnt.exists(g) ? race_gcnt[g] + 1 : 1;
      if (!race_gcnt.exists(race_g) || race_gcnt[g] > race_gcnt[race_g]) race_g = g;
    end else begin
      race_unseen++;
    end
    wait_cycles(400);
    if (irq_rises(irq) == rises0) begin
      race_lost++;
      `uvm_error(get_type_name(), $sformatf({"T1-E08: %s aimed at offset %0d: the error never ",
                 "raised %s; the W1C cleared it"}, what, t, irq))
    end
    if (pin(irq)) begin
      check_field(race_field(kind, rp, 1'b1), uvm_reg_data_t'(id), "T1-E11",
                  $sformatf("%s aimed at offset %0d: the late error's ID", what, t));
      wr(f, 1);
    end else begin
      race_cleared++;
    end
    check_pin(irq, 1'b0, "T1-E10", $sformatf("%s aimed at offset %0d: cleared", what, t));
  endtask

  task race_one(int kind, int unsigned rp);
    string what = $sformatf("race RP%0d %s", rp, race_name(kind));
    int span = int'(arg_int("race_span", 24));
    int unsigned extra = arg_int("race_extra", 60);
    string missed = "";
    int below = 0;
    int above = 0;
    if (race_vif == null &&
        !uvm_config_db #(virtual aou_wdt_if)::get(null, get_full_name(), "wdt", race_vif))
      `uvm_fatal(get_type_name(), "no aou_wdt_if under config_db key wdt")
    for (int unsigned i = 0; i < aou_t1_status::N_INT; i++)
      if (aou_t1_status::int_name(i) == race_irq(kind)) race_irq_i = i;
    race_n = 0;
    race_lost = 0;
    race_cleared = 0;
    race_unseen = 0;
    race_hist.delete();
    race_lead = span + 16;
    race_gcnt.delete();
    race_g = 0;
    // Calibration: the error and the write start together.
    race_trial(kind, rp, 0, 1'b1);
    for (int t = -span; t <= span; t++) race_trial(kind, rp, t);
    // Top-up, taking the offsets still missing in turn.
    for (int unsigned x = 0; x < extra; x++) begin
      int miss[$];
      for (int o = -2; o <= 2; o++) if (!race_hist.exists(o)) miss.push_back(o);
      if (miss.size() == 0) break;
      race_trial(kind, rp, miss[x % miss.size()]);
    end
    foreach (race_hist[d]) begin
      if (d < -2) below += race_hist[d];
      if (d > 2) above += race_hist[d];
    end
    for (int o = -2; o <= 2; o++) if (!race_hist.exists(o)) missed = $sformatf("%s %0d", missed, o);
    `uvm_info(get_type_name(), $sformatf({"%s: %0d trials, %0d cleared after the set, ",
              "%0d still set at the end, %0d lost; clear minus set in core cycles: %0d below -2, ",
              "-2:%0d -1:%0d 0:%0d +1:%0d +2:%0d, %0d above +2, %0d not seen; write lead %0d%s"},
              what, race_n, race_cleared, race_n - race_cleared, race_lost, below,
              race_hist.exists(-2) ? race_hist[-2] : 0, race_hist.exists(-1) ? race_hist[-1] : 0,
              race_hist.exists(0) ? race_hist[0] : 0, race_hist.exists(1) ? race_hist[1] : 0,
              race_hist.exists(2) ? race_hist[2] : 0, above, race_unseen, race_lead,
              missed == "" ? "" : {"; not reached:", missed}), UVM_LOW)
  endtask
endclass
