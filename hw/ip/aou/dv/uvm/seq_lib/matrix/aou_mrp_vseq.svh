// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Multi-RP scenarios (plan 2.12) over the RPs in +mrp_rps (default: all),
// both directions, data-checked by the scoreboard. +mrp_scn:
//   solo       traffic on the listed RPs only, the others idle (12.1-12.4)
//   seq        one RP after another, in list order (12.5, 12.7)
//   interleave every listed RP at once, back to back, with an arbitration
//              window on aou_mrp_chk (12.6, 12.8)
//   indep      +mrp_slow (default: a listed RP with traffic, drawn per seed)
//              gets slow local agents while the other listed RPs with traffic
//              run at full rate (independence window); then all at once. The remote die's
//              traffic is launched by the DUT RP it reaches (its DEST_RP), so
//              the slowed M port gets it in the slow launch.
//   crd_rr     +mrp_loops rounds: with the DUT's TX held, remote-die requests
//              on a random subset of the listed RPs the remote die has (all of
//              them in round 0) leave the DUT owing each of them credit; on
//              release a window opened on the env's aou_t1_crd_rr_chk has it
//              check that every owed RP gets its credit back and record the
//              order of the MsgCredits as coverage (3.19)
// With a remote die of fewer RPs, an RP may have no route to it in one direction
// or both (aou_base_test_seq l2r_reach / r2l_reach). The test keeps every RP
// named in +mrp_rps routed, so solo, seq and interleave report a stimulus
// failure for a listed RP that still lacks a route the scenario needs (only a
// command-line remote die or mapping can take one away). Without +mrp_rps (all
// RPs) a smaller remote die is legitimate: the RPs it reaches carry the
// traffic; interleave merges every S port onto that die's RPs (aou_mrp_test).
// indep and crd_rr choose among the listed RPs that carry traffic.
class aou_mrp_vseq extends aou_dp_vseq;
  `uvm_object_utils(aou_mrp_vseq)

  aou_mrp_chk  chk;
  string       scn = "interleave";
  int unsigned rps[$];
  int          slow = -1;   // +mrp_slow; -1: drawn from the listed RPs with traffic

  function new(string name = "aou_mrp_vseq");
    super.new(name);
  endfunction

  task pre_body();
    string s;
    super.pre_body();
    chk = env.mrp;
    void'($value$plusargs("mrp_scn=%s", scn));
    if ($value$plusargs("mrp_rps=%s", s)) void'(aou_dp_knobs::parse_list(s, rps));
    if (rps.size() == 0) for (int unsigned r = 0; r < cfg.n_rp; r++) rps.push_back(r);
    foreach (rps[i])
      if (rps[i] >= cfg.n_rp)
        `uvm_fatal(get_type_name(), $sformatf("+mrp_rps lists RP%0d, build has %0d RPs", rps[i],
                                              cfg.n_rp))
    void'($value$plusargs("mrp_slow=%d", slow));
  endtask

  function bit [3:0] mask_of(int unsigned q[$]);
    bit [3:0] m = '0;
    foreach (q[i]) m[q[i]] = 1'b1;
    return m;
  endfunction

  function aou_t1_traffic_cfg prof(bit [3:0] m);
    aou_t1_traffic_cfg p = make_profile();
    p.rp_mask = m;
    return p;
  endfunction

  // The remote die's planes whose requests reach DUT RPs q (its DEST_RP).
  function bit [3:0] rem_mask_of(int unsigned q[$]);
    bit [3:0] m = '0;
    for (int unsigned p = 0; p < cfg.n_rp; p++)
      foreach (q[i]) if (int'(cfg.l3_cfg.dest_rp[p]) == q[i]) m[p] = 1'b1;
    return m;
  endfunction

  // DUT RP r carries traffic in the test's directions: its S port's lane
  // reaches an RP the remote die has, or one of the remote die's planes
  // routes its requests to r. The traffic layer skips the rest.
  function bit carries(int unsigned r);
    int unsigned q[$] = '{r};
    bit [3:0] rm = rem_mask_of(q);
    if (k.dir != AOU_T1_R2L && l2r_reach(r)) return 1'b1;
    if (k.dir != AOU_T1_L2R)
      for (int unsigned p = 0; p < cfg.n_rp; p++) if (rm[p] && r2l_reach(p)) return 1'b1;
    return 1'b0;
  endfunction

  // With +mrp_rps given, every listed RP carries the scenario's traffic in each
  // of its directions: its S port reaches the remote die, and the remote die
  // has its plane. The traffic layer would silently skip the RP otherwise.
  function void check_routes();
    string s;
    if (!$value$plusargs("mrp_rps=%s", s)) return;
    foreach (rps[i]) begin
      string miss = "";
      if (k.dir != AOU_T1_R2L && !l2r_reach(rps[i])) miss = "local->remote";
      if (k.dir != AOU_T1_L2R && !r2l_reach(rps[i]))
        miss = (miss == "") ? "remote->local" : {miss, " and remote->local"};
      if (miss != "")
        `uvm_error(get_type_name(), $sformatf(
            {"stimulus failure: +mrp_rps lists RP%0d, which has no %s route to the remote ",
             "die (%0d RPs), so %s sends it nothing"}, rps[i], miss, cfg.l3_cfg.rp_count, scn))
    end
  endfunction

  // Non-blocking traffic that the DUT's RPs q serve: the S-port managers of q
  // and the remote-die planes whose requests reach q. One launch when those
  // planes are q themselves.
  task launch_nb(int unsigned q[$]);
    bit [3:0] lm = mask_of(q);
    bit [3:0] rm = rem_mask_of(q);
    if (lm == rm || k.dir == AOU_T1_L2R) begin
      traffic_nb(k.dir, num_txns, prof(lm));
    end else if (k.dir == AOU_T1_R2L) begin
      traffic_nb(k.dir, num_txns, prof(rm));
    end else begin
      traffic_nb(AOU_T1_L2R, num_txns, prof(lm));
      traffic_nb(AOU_T1_R2L, num_txns, prof(rm));
    end
  endtask

  // Local agents with no added delay on the listed RPs, remote model too. The
  // test owns that timing from here on: the stress phases vary only the FDI
  // and the RPs not listed, so the RPs run at the rates the scenario sets.
  function void full_rate();
    foreach (rps[i]) begin
      env.stim.own_rp(rps[i]);
      cfg.s_mgr_cfg[rps[i]].timing.apply(AOU_AXI_TIMING_ZERO);
      cfg.m_sub_cfg[rps[i]].timing.apply(AOU_AXI_TIMING_ZERO);
    end
    env.stim.own_remote();
    cfg.remote_cfg.timing.b_lat.set_zero();
    cfg.remote_cfg.timing.r_lat.set_zero();
  endfunction

  // A local side that answers slowly: the M-port subordinate holds ready low
  // and responds late, the S-port manager takes its responses late.
  function void slow_down(int unsigned r);
    env.stim.own_rp(r);
    cfg.m_sub_cfg[r].timing.aw_ready.set_range(300, 600);
    cfg.m_sub_cfg[r].timing.w_ready.set_range(20, 60);
    cfg.m_sub_cfg[r].timing.ar_ready.set_range(300, 600);
    cfg.m_sub_cfg[r].timing.b_lat.set_range(300, 600);
    cfg.m_sub_cfg[r].timing.r_lat.set_range(300, 600);
    cfg.s_mgr_cfg[r].timing.b_ready.set_range(300, 600);
    cfg.s_mgr_cfg[r].timing.r_ready.set_range(20, 60);
  endfunction

  virtual task scenario();
    `uvm_info(get_type_name(), $sformatf("scenario %s on RPs %p", scn, rps), UVM_LOW)
    if (scn == "solo" || scn == "seq" || scn == "interleave") check_routes();
    case (scn)
      "solo": traffic(k.dir, num_txns, prof(mask_of(rps)));
      "seq": foreach (rps[i]) traffic(k.dir, num_txns, prof(4'(1 << rps[i])));
      "interleave": begin
        full_rate();
        chk.arb_start();
        traffic(k.dir, num_txns, prof(mask_of(rps)));
        chk.arb_stop();
      end
      "indep": begin
        int unsigned live[$];
        int unsigned others[$];
        int unsigned sl[$];
        // The mapping is programmed by now (configure_dut), so the routes are known.
        foreach (rps[i]) if (carries(rps[i])) live.push_back(rps[i]);
        if (live.size() < 2)
          `uvm_fatal(get_type_name(), $sformatf(
                     "indep needs two listed RPs with traffic; a %0d-RP remote die leaves %p of %p",
                     cfg.l3_cfg.rp_count, live, rps))
        if (slow < 0) begin
          aou_t1_draw d = new("mrp_slow");
          slow = live[d.below(live.size())];
        end else if (slow >= cfg.n_rp || !carries(slow))
          `uvm_fatal(get_type_name(), $sformatf(
                     "+mrp_slow=%0d: that RP has no route to the %0d-RP remote die", slow,
                     cfg.l3_cfg.rp_count))
        sl.push_back(slow);
        foreach (live[i]) if (live[i] != slow) others.push_back(live[i]);
        `uvm_info(get_type_name(), $sformatf("indep: slow RP%0d, others %p", slow, others),
                  UVM_LOW)
        full_rate();
        slow_down(slow);
        chk.ind_start(slow);
        launch_nb(sl);
        // The others start once the slow RP is backed up.
        wait_cycles(400);
        launch_nb(others);
        wait_traffic();
        chk.ind_stop();
        full_rate();
        traffic(k.dir, num_txns, prof(mask_of(rps)));
      end
      "crd_rr": crd_rr();
      default: `uvm_fatal(get_type_name(), {"unknown +mrp_scn=", scn})
    endcase
  endtask

  task crd_rr();
    int unsigned loops = 4;
    int unsigned win = 4000;
    int unsigned quiet = 64;   // cycles without a header MsgCredit before the hold
    int unsigned live[$];   // listed RPs the remote die has: it sends on no other
    foreach (rps[i]) if (r2l_reach(rps[i])) live.push_back(rps[i]);
    if (live.size() < 2)
      `uvm_fatal(get_type_name(), $sformatf(
                 "crd_rr needs two listed RPs the remote die has; of %p it has only %p", rps,
                 live))
    void'($value$plusargs("mrp_loops=%d", loops));
    full_rate();
    for (int unsigned i = 0; i < loops; i++) begin
      int unsigned sub[$];
      int unsigned waited = 0;
      foreach (live[j]) if (i == 0 || $urandom_range(1) == 1) sub.push_back(live[j]);
      while (sub.size() < 2) begin
        int unsigned r = live[$urandom_range(live.size() - 1)];
        bit dup = 1'b0;
        foreach (sub[j]) if (sub[j] == r) dup = 1'b1;
        if (!dup) sub.push_back(r);
      end
      // A header MsgCredit chosen before the hold (credit still trickling
      // back from the last round, or the credit the DUT advertises for an RP
      // the remote die lacks) would go out first after the release and skew
      // the window's order coverage. So the hold waits until the DUT owes
      // nothing and has sent no non-zero header MsgCredit for a while.
      while (!(env.crd_rr.owes_nothing() && env.crd_rr.hdr_quiet(quiet)) && waited < win) begin
        wait_cycles(1);
        waited++;
      end
      // Not an error: the window still checks that every owed RP gets its
      // credit back; only its order coverage may be skewed.
      if (!(env.crd_rr.owes_nothing() && env.crd_rr.hdr_quiet(quiet)))
        `uvm_info(get_type_name(), $sformatf({"crd_rr round %0d: after %0d cycles the DUT still ",
                                              "owes credit or sent a header MsgCredit in the ",
                                              "last %0d; holding TX anyway"}, i, win, quiet),
                  UVM_LOW)
      waited = 0;
      hold_tx();
      traffic_nb(AOU_T1_R2L, num_txns, prof(mask_of(sub)));
      // Long enough for the DUT to dequeue every request it received.
      wait_cycles(2000);
      void'(env.crd_rr.window_start());
      release_tx();
      while (!env.crd_rr.window_done() && waited < win) begin
        wait_cycles(1);
        waited++;
      end
      wait_traffic();
      drain();
    end
  endtask
endclass
