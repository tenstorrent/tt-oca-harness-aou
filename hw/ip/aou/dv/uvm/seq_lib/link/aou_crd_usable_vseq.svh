// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The end-of-test step of T1-C47 (aou_l3_model::check_cred_usable): every
// credit the remote die granted is credit the DUT can use. A DUT that drops a
// credit grant (#165) holds less than the remote die advertised, and it shows
// only once the credit it still has runs out with work waiting: a short test
// never gets there. aou_base_test runs this after the test's own sequence, on
// a drained link in ENABLED, one credit class at a time:
//   1. the remote die stops advertising the class (aou_credit_mgr::hold());
//   2. the bench offers the DUT more work of the class than the credit the
//      remote die has granted it on each RP:
//        WriteReq   single-beat writes on every local port;
//        ReadReq    single-beat reads on every local port;
//        WriteData  16-beat writes, one wire RP at a time: the S ports share
//                   one write data path, so a port that runs out of WriteData
//                   credit mid-burst holds the others' write data back
//                   (MAS 3.2.1);
//        ReadData   16-beat reads from the remote die on every RP;
//        WriteResp  single-beat writes from the remote die on every RP;
//      the other classes keep flowing, so only the held one can run out;
//   3. each wire RP is judged once the remote die's outstanding credit of the
//      class there is below one message (spent), or once a DUT port on it has
//      waited cred_usable_quiet cycles for the class by T1-C43's count
//      (aou_t1_crd_flow_chk::rp_wait_of(): work at the AXI input, credit for
//      it, and for a WriteReq WriteData credit too, next in the class's order,
//      the link open, the Adapter taking beats, no AXI port holding the DUT
//      back and, for a request, no higher QoS tier legally served first;
//      restarted by any message of the class on that RP) without
//      sending (stuck). So the bench's own delays, backpressure and slow
//      returns of another class never read as a DUT that stopped. When every RP
//      is one or the other the step waits SPENT_WAIT more cycles: a DUT that
//      counts more credit than it was granted has work left to overspend with
//      (AOU-R16). An RP that is neither after drain_timeout/2 cycles in which
//      nothing moved and the bench held nothing back is judged too if a port on
//      it still has offered work; one whose offered work completed is not
//      judged (logged);
//   4. the model checks T1-C47 on the judged RPs, then the remote die
//      advertises the class again and the traffic drains.
// With fill set (aou_credit_return_vseq, an over-grant test) each class is
// first granted to more than twice what the DUT's TX credit counter holds, on
// the idle link: the counter must saturate at its maximum (AoU v0.8 6.4). The
// steps above then judge that the DUT uses all of that maximum (T1-C47: a
// counter that wrapped or went back to zero holds less) and no more (AOU-R16).
// Bounded: a few dozen transactions per RP and class, a counter per RP.
// The step is skipped (with a log line) when it can't judge the DUT: the
// check is off (+crd_usable=0 or a test's configure()), the run already has
// errors (more traffic would only add symptoms), the credit-flow checker is
// off, the link is not ENABLED or a deactivation is under way, traffic is not
// drained, software holds the local managers, or a sequence holds a traffic
// sequencer. While a class is held the credit-flow coverage is not sampled
// (aou_t1_crd_flow_chk::cover_rp()), and the zero-credit stall it ends is not
// covered (aou_credit_mgr::hold()): the step starves every RP on purpose.
class aou_crd_usable_vseq extends aou_base_test_seq;
  `uvm_object_utils(aou_crd_usable_vseq)

  localparam int unsigned BURST = 16;
  bit fill = 1'b0;   // overfill each class's counter first (header)
  localparam int unsigned SPENT_WAIT = 100;

  protected bit busy[AOU_T1_RP_COUNT];   // the work offered at port x has not completed

  function new(string name = "aou_crd_usable_vseq");
    super.new(name);
  endfunction

  task body();
    string why = skip_reason();
    if (why != "") begin
      `uvm_info(get_type_name(), {"T1-C47 not checked: ", why}, UVM_LOW)
      return;
    end
    `uvm_info(get_type_name(), "T1-C47: offering each credit class more work than its credit",
              UVM_LOW)
    run_class(AOU_CC_WREQ, -1);
    run_class(AOU_CC_RREQ, -1);
    for (int w = 0; w < int'(cfg.l3_cfg.rp_count); w++) run_class(AOU_CC_WDATA, w);
    run_class(AOU_CC_RDATA, -1);
    run_class(AOU_CC_WRESP, -1);
    drain();
  endtask

  // Why the step can't judge the DUT now; "" when it can.
  function string skip_reason();
    string why;
    aou_l3_model m = env.l3.model;
    if (!cfg.l3_cfg.chk_cred_usable) return "off";
    if (uvm_report_server::get_server().get_severity_count(UVM_ERROR) != 0)
      return "the run already has errors";
    if (!env.crd_chk.enable) return "the credit-flow checker is off";
    if (m.lnk.state != AOU_LS_ENABLED || m.lnk.dreq_sent || m.lnk.dreq_rcvd ||
        m.lnk.queued(AOU_DEACT_REQ))
      return {"the link is ", m.lnk.state.name()};
    if (env.outstanding(why) != 0) return {"not drained:", why};
    if (env.sw_isr.held) return "software holds the local managers";
    foreach (p_sequencer.s_mgr_sqr[x])
      if (p_sequencer.s_mgr_sqr[x].is_grabbed()) return "a local traffic sequencer is grabbed";
    foreach (p_sequencer.r_mgr_sqr[x])
      if (p_sequencer.r_mgr_sqr[x].is_grabbed()) return "a remote traffic sequencer is grabbed";
    return "";
  endfunction

  // One class: hold, offer, wait, check, release. only_w >= 0 limits a request
  // class to the local ports whose requests go out on that wire RP.
  task run_class(aou_cred_class_e c, int only_w);
    aou_l3_model       m = env.l3.model;
    bit                rsp = c inside {AOU_CC_RDATA, AOU_CC_WRESP};
    bit [3:0]          ports = '0;   // DUT ports whose messages of c are judged
    bit                rps[AOU_RP_MAX];
    int unsigned       need[AOU_RP_MAX];
    int unsigned       n = 0;
    bit [3:0]          mask = '0;    // where the bench offers the work
    // The DUT ports that send messages of c (S ports for requests, M ports
    // for responses), the wire RPs that carry them, and the largest message
    // of the class there; and where the bench offers the work (local ports
    // for requests, the remote die's planes for responses).
    for (int unsigned x = 0; x < cfg.n_rp; x++) begin
      int unsigned w = env.crd_chk.wire_of(x, c);
      if (rsp) begin
        if (r2l_reach(x)) mask[x] = 1'b1;
        if (w >= cfg.l3_cfg.eff_rp_count()) continue;
      end else begin
        if (!l2r_reach(x)) continue;
        if (only_w >= 0 && int'(w) != only_w) continue;
        // One port per wire RP for WriteData: merged ports share it anyway.
        if (only_w >= 0 && rps[w]) continue;
        mask[x] = 1'b1;
      end
      ports[x] = 1'b1;
      rps[w] = 1'b1;
      if (env.crd_chk.need(x, c) > need[w]) need[w] = env.crd_chk.need(x, c);
    end
    if (mask == '0 || ports == '0) return;
    if (fill) overfill(c, rps);
    m.crd.hold(c, 1'b1);
    // Enough transactions on each port to exceed the credit of its wire RP.
    for (int unsigned w = 0; w < AOU_RP_MAX; w++) begin
      int unsigned k;
      if (!rps[w]) continue;
      k = m.crd.rx_outstanding[w][c] / aou_t1_crd_flow_chk::min_msg(c) + 2;
      if (c inside {AOU_CC_WDATA, AOU_CC_RDATA}) k = (k + BURST - 1) / BURST + 1;
      if (k > n) n = k;
    end
    `uvm_info(get_type_name(), $sformatf("T1-C47 %s: %0d transactions on %s ports %4b",
                                         aou_cc_name(c), n, rsp ? "remote" : "local", mask),
              UVM_MEDIUM)
    offer(c, rsp, mask, n);
    wait_judged(c, ports, rps, need);
    // A DUT that counts past its maximum goes on sending: give it the time to.
    if (fill) wait_cycles(cfg.l3_cfg.cred_usable_quiet);
    m.check_cred_usable(c, rps, need);
    if (fill) m.sample_dut_saturate(c, rps);
    m.crd.hold(c, 1'b0);
    m.kick();
    wait_traffic();
  endtask

  // Grants class c on each RP of rps until more than twice the DUT counter's
  // maximum is outstanding (a counter with no saturation, a bit wider than the
  // maximum needs, wraps past zero), and waits until the DUT has it.
  protected task overfill(aou_cred_class_e c, bit rps[AOU_RP_MAX]);
    aou_credit_mgr crd = env.l3.model.crd;
    int unsigned mx = cfg.l3_cfg.dut_tx_cred_max;
    bit left;
    foreach (rps[w])
      if (rps[w]) crd.inject_overgrant(w, c, 2 * mx + 128 - crd.rx_outstanding[w][c]);
    env.l3.model.kick();
    for (int unsigned i = 0; i < cfg.drain_timeout; i++) begin
      wait_cycles(1);
      left = 1'b0;
      foreach (rps[w]) if (rps[w] && crd.rx_pending[w][c] != 0) left = 1'b1;
      if (!left) break;
    end
    if (left)
      `uvm_error(get_type_name(), $sformatf("%s: over-grant not sent in %0d cycles",
                                            aou_cc_name(c), cfg.drain_timeout))
    // The last flit's way through the FDI and the DUT's receive path.
    wait_cycles(200);
    foreach (rps[w]) if (rps[w]) crd.dut_saturated(w, c);
  endtask

  // n transactions of the shape class c needs on every port of mask (the
  // remote die's managers when rsp), in the background; wait_traffic() waits
  // for them. The sequence is built with new(), not the factory: a test's
  // override of aou_axi_rand_seq (the data-path tests' aou_dp_seq) brings its
  // own lengths and mix, which need not cover the credit.
  protected task offer(aou_cred_class_e c, bit rsp, bit [3:0] mask, int unsigned n);
    bit data = c inside {AOU_CC_WDATA, AOU_CC_RDATA};
    for (int unsigned x = 0; x < cfg.n_rp; x++) begin
      aou_axi_rand_seq s;
      if (!mask[x]) continue;
      s = new($sformatf("crd_usable%0d", x));
      s.num_txns = n;
      s.num_slots = 16;
      s.addr_lo = 64'h0000_0001_0000_0000 + 64'(x) * 64'h0000_0001_0000_0000;
      s.addr_hi = s.addr_lo + 64'h0000_0000_0004_0000 - 64'd1;
      s.wr_pct = (c inside {AOU_CC_RREQ, AOU_CC_RDATA}) ? 0 : 100;
      s.lock_pct = 0;
      s.fixed_pct = 0;
      s.wrap_pct = 0;
      s.min_len = data ? 8'(BURST - 1) : 8'd0;
      s.max_len = s.min_len;
      s.strb_mode = AOU_AXI_STRB_FULL;
      n_traffic++;
      busy[x] = 1'b1;
      fork
        automatic int unsigned xx = x;
        automatic aou_axi_rand_seq ss = s;
        automatic aou_axi_sequencer sqr = rsp ? p_sequencer.r_mgr_sqr[x] : p_sequencer.s_mgr_sqr[x];
        begin
          ss.start(sqr);
          busy[xx] = 1'b0;
          n_traffic--;
          traffic_ev.trigger();
        end
      join_none
    end
  endtask

  // Waits until every wire RP of rps is spent or stuck (see the header);
  // clears the RPs that are neither when the work offered on them completes.
  // One that is neither with work left once nothing has progressed for
  // drain_timeout/2 cycles stays: the DUT stopped. A port's T1-C43 wait
  // counts from its value when the class was held (a wait left over from the
  // test does not count), or from 0 once a message restarts it.
  protected task wait_judged(aou_cred_class_e c, bit [3:0] ports, inout bit rps[AOU_RP_MAX],
                             input int unsigned need[AOU_RP_MAX]);
    aou_credit_mgr crd = env.l3.model.crd;
    int unsigned   base[AOU_RP_MAX];
    int unsigned   stuck[AOU_RP_MAX];
    int unsigned   pm = env.n_prog;
    int unsigned   im = env.n_idle;
    for (int unsigned x = 0; x < cfg.n_rp; x++) base[x] = env.crd_chk.rp_wait_of(x, c);
    forever begin
      bit open;
      @(env.lsm_vif.mon_cb);
      open = 1'b0;
      foreach (stuck[w]) stuck[w] = 0;
      for (int unsigned x = 0; x < cfg.n_rp; x++) begin
        int unsigned v = env.crd_chk.rp_wait_of(x, c);
        int unsigned w = env.crd_chk.wire_of(x, c);
        if (!ports[x]) continue;
        if (v < base[x]) base[x] = 0;
        if (v - base[x] > stuck[w]) stuck[w] = v - base[x];
      end
      foreach (rps[w]) begin
        if (rps[w] && crd.rx_outstanding[w][c] >= need[w] &&
            stuck[w] < cfg.l3_cfg.cred_usable_quiet)
          open = 1'b1;
      end
      if (!open) begin
        wait_cycles(SPENT_WAIT);
        return;
      end
      if (n_traffic == 0 || stalled(pm, im) >= cfg.drain_timeout / 2) break;
    end
    foreach (rps[w]) begin
      if (rps[w] && crd.rx_outstanding[w][c] >= need[w] &&
          stuck[w] < cfg.l3_cfg.cred_usable_quiet) begin
        bit work = 1'b0;
        for (int unsigned x = 0; x < cfg.n_rp; x++)
          if (ports[x] && busy[x] && env.crd_chk.wire_of(x, c) == int'(w)) work = 1'b1;
        if (work) continue;
        `uvm_info(get_type_name(), $sformatf({"T1-C47 RP%0d %s not judged: %0d granules ",
                  "left and the work offered on it completed"}, w,
                  aou_cc_name(c), crd.rx_outstanding[w][c]), UVM_LOW)
        rps[w] = 1'b0;
      end
    end
  endtask
endclass
