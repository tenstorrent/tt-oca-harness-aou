// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// A request accepted on an S port in the cycle the DUT decides its
// DeactivateReq. The DUT may decide in the first cycle every condition it
// waits for holds (DEACTIVATE_START set, its own requests answered, the quiet
// window over; MAS 7.1, 7.3.3); a request accepted in that cycle must hold the
// DeactivateReq back (MAS 7.3.3), and one accepted later waits in the DUT for
// the next activation (MAS 7.3.1). Software here keeps issuing after its
// DEACTIVATE_START write, which MAS 7.3.3 defines.
// Each loop, with DEACTIVATE_TIME_OUT_VALUE 0 and early response off:
// - a local manager writes once and queues a read of the same page, held back
//   in the manager; the remote die holds its WriteResp;
// - software writes DEACTIVATE_START; the DUT can't decide yet (the write is
//   open);
// - the remote die releases the WriteResp: the B makes the S ports idle, so the
//   DUT may decide in the cycle after it; the read-back is released to reach
//   the S port at that cycle plus a swept offset;
// - the deactivation completes and the test activates again, with the remote
//   die advertising little request credit and holding back its returns; the
//   local manager then sends more reads than that credit covers, and the
//   returns resume. A DUT that sent its DeactivateReq over the read and lost
//   track of the read's credit across the reactivation sends beyond the
//   advertisement here (the remote die's credit check, AOU-R16); the
//   scoreboard checks every read's data.
// The first loop calibrates the two latencies (WriteResp release to B,
// manager release to AR); every later loop aims the AR at the decision cycle
// plus its offset (corrected by what the loops before it got) and logs the
// offset it got; if none landed in the decision cycle, a few more loops aim
// there. env.cg_deact_race records it.
// Traffic both ways ends the test.
// Knobs: +offsets=<o,o,..> (cycles; default -3..3) +extra=<loops> +race_crd=<granules of
// request credit after reactivation; default 16> +race_reads=<reads; default 8>.
class aou_deact_decision_vseq extends aou_link_base_vseq;
  `uvm_object_utils(aou_deact_decision_vseq)

  protected int unsigned  x;         // the S port
  protected aou_axi_vif_t v;
  protected int           k_b;       // WriteResp release to B handshake, cycles
  protected int           l_ar;      // manager release to AR handshake, cycles
  protected int           corr;      // aim correction learnt from the loops so far
  protected bit           hit0;      // an AR came in the decision cycle
  protected bit [63:0]    addr;
  protected int unsigned  keep_depth[AOU_CC_NUM];
  protected aou_cred_ret_e keep_ret[AOU_CC_NUM];

  function new(string name = "aou_deact_decision_vseq");
    super.new(name);
  endfunction

  task body();
    int offsets[$];
    int n;
    string os = arg_str("offsets", "");
    aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("f");
    if (os != "") aou_act_after_deact_vseq::parse_offsets(os, offsets);
    else for (int o = -3; o <= 3; o++) offsets.push_back(o);
    link_up();
    x = 0;
    while (x + 1 < cfg.n_rp && !l2r_reach(x)) x++;
    v = env.s_mgr[x].cfg.vif;
    f.deactivate_timeout = 0;
    foreach (f.early_resp[r]) if (r < cfg.n_rp) f.early_resp[r] = 0;
    program_cfg(f);
    apply_timing(AOU_AXI_TIMING_ZERO, 0, 1'b1);
    sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    // The swept offsets, then up to +extra loops (default 6) aimed at the
    // decision cycle until one lands there.
    n = offsets.size();
    for (int i = -1; i < n + arg_int("extra", 6); i++) begin
      if (i >= n && hit0) break;
      addr = 64'h0000_0060_0000_0000 + 64'(i + 1) * 64'h1000;
      tighten_credit(1'b1);
      race((i < 0 || i >= n) ? 0 : offsets[i], i < 0);
      probe_credit();
    end
    check_traffic(num_txns);
    sw_deactivate(AOU_T1_BY_APB);
  endtask

  // One write and its read-back across the DeactivateReq decision.
  task race(int off, bit calib);
    aou_axi_mgr_driver drv = env.s_mgr[x].drv;
    aou_t1_reads_seq rd = aou_t1_reads_seq::type_id::create("rd");
    aou_axi_rand_seq wr = aou_axi_rand_seq::type_id::create("wr");
    int unsigned c = 0;
    int t_b = -1;
    int t_h = -1;
    int t_ar = -1;
    int aim;
    int got;
    // One single-beat write in the read-back's 4 KB page.
    rd.base = addr;
    wr.num_txns = 1;
    wr.num_slots = 1;
    wr.addr_lo = addr;
    wr.addr_hi = addr + 64'hfff;
    wr.wr_pct = 100;
    wr.lock_pct = 0;
    wr.fixed_pct = 0;
    wr.wrap_pct = 0;
    wr.max_len = 8'd0;
    hold_remote_tx();
    fork
      wr.start(p_sequencer.s_mgr_sqr[x]);
    join_none
    while (drv.issued() == 0 || drv.issuing() != 0) @(v.mon_cb);
    drv.hold_new = 1'b1;
    fork
      rd.start(p_sequencer.s_mgr_sqr[x]);
    join_none
    write_field(p_sequencer.regs.aou_init.deactivate_start, 1);
    env.l3.model.maybe_release_deact();
    env.l3.model.kick();
    wait_cycles(32);
    // aim: the cycle (from the release) to let the read go, so that its AR
    // comes in the cycle after the B plus off.
    aim = calib ? -1 : k_b + 1 - l_ar + off + corr;
    if (!calib && aim < 0) aim = 0;
    @(v.mon_cb);
    release_remote_tx();
    while ((t_ar < 0 || t_b < 0) && c < cfg.act_timeout) begin
      if (aim >= 0 && int'(c) == aim && drv.hold_new) begin
        drv.hold_new = 1'b0;
        t_h = c;
      end
      @(v.mon_cb);
      c++;
      if (t_b < 0 && v.mon_cb.bvalid === 1'b1 && v.mon_cb.bready === 1'b1) begin
        t_b = c;
        if (calib) begin
          drv.hold_new = 1'b0;
          t_h = c;
        end
      end
      if (t_ar < 0 && v.mon_cb.arvalid === 1'b1 && v.mon_cb.arready === 1'b1) t_ar = c;
    end
    drv.hold_new = 1'b0;
    if (t_b < 0 || t_ar < 0) begin
      `uvm_error(get_type_name(), $sformatf("T1-V08: no %s on S port %0d", t_b < 0 ? "B" : "AR", x))
      return;
    end
    if (calib) begin
      k_b = t_b;
      l_ar = t_ar - t_h;
      `uvm_info(get_type_name(), $sformatf("calibration: WriteResp release to B %0d cycles, %s %0d",
                                           k_b, "manager release to AR", l_ar), UVM_LOW)
    end
    got = t_ar - t_b - 1;
    if (!calib && corr + off - got inside {[-8:8]}) corr += off - got;
    if (got == 0) hit0 = 1'b1;
    `uvm_info(get_type_name(), $sformatf("read-back AR %0d cycles after %s (aimed %0d)", got,
                                         "the cycle after the B", calib ? l_ar - 1 : off), UVM_LOW)
    // The deactivation completes, after the read-back or over it.
    fork
      wait_l3(AOU_LS_DISABLED, cfg.act_timeout);
      env.status.wait_act_state(1'b0, cfg.act_timeout);
    join
    if (!l3_ok || !env.status.act_ok)
      `uvm_error(get_type_name(), $sformatf("T1-V04: not DISABLED after DEACTIVATE_START (%s %s)",
                                            "remote", env.l3.model.lnk.state.name()))
    env.sw_isr.wait_idle();
  endtask

  // From the next DISABLED on (the remote die applies its depths there), the
  // remote die advertises little request credit and holds its request-credit
  // returns (on = 1), or goes back to the seed's settings (on = 0).
  function void tighten_credit(bit on);
    aou_l3_cfg c = cfg.l3_cfg;
    int unsigned depth = arg_int("race_crd", 16);
    foreach (c.rx_depth[k]) begin
      if (!(aou_cred_class_e'(k) inside {AOU_CC_WREQ, AOU_CC_RREQ})) continue;
      if (on) begin
        keep_depth[k] = c.rx_depth[k];
        keep_ret[k] = c.ret_policy[k];
      end
      c.rx_depth[k] = on ? depth : keep_depth[k];
      c.ret_policy[k] = on ? AOU_RET_WITHHELD : keep_ret[k];
    end
  endfunction

  // After the reactivation (software's, on the request the DUT holds, or the
  // test's), more reads than the advertised request credit covers; then the
  // returns resume.
  task probe_credit();
    aou_t1_reads_seq rd = aou_t1_reads_seq::type_id::create("probe");
    env.sw_isr.wait_idle();
    if (!(env.status.enabled && l3_state() == AOU_LS_ENABLED))
      sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    rd.n = arg_int("race_reads", 8);
    rd.base = addr + 64'h800;
    fork
      rd.start(p_sequencer.s_mgr_sqr[x]);
    join_none
    wait_cycles(400);
    tighten_credit(1'b0);
    env.l3.model.release_withheld();
    env.l3.model.kick();
    drain();
  endtask
endclass
