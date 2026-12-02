// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Multi-RP scenarios (plan 2.12) over the RPs in +mrp_rps (default: all),
// both directions, data-checked by the scoreboard. +mrp_scn:
//   solo       traffic on the listed RPs only, the others idle (12.1-12.4)
//   seq        one RP after another, in list order (12.5, 12.7)
//   interleave every listed RP at once, back to back, with an arbitration
//              window on aou_mrp_chk (12.6, 12.8)
//   indep      +mrp_slow (default: last listed) gets slow local agents while the
//              others run at full rate (independence window); then all at once.
//              The remote die's traffic is launched by the DUT RP it reaches
//              (its DEST_RP), so the slowed M port gets it in the slow launch.
//   crd_rr     +mrp_loops rounds: with the DUT's TX held, remote-die requests
//              on a random subset of the listed RPs (all of them in round 0)
//              leave the DUT owing each of them credit; on release
//              a window opened on the env's aou_t1_crd_rr_chk has it check the
//              MsgCredit order (round robin, 3.19)
class aou_mrp_vseq extends aou_dp_vseq;
  `uvm_object_utils(aou_mrp_vseq)

  aou_mrp_chk  chk;
  string       scn = "interleave";
  int unsigned rps[$];
  int unsigned slow = 0;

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
    slow = rps[rps.size() - 1];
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

  // Local agents with no added delay on the listed RPs, remote model too.
  function void full_rate();
    foreach (rps[i]) begin
      cfg.s_mgr_cfg[rps[i]].timing.apply(AOU_AXI_TIMING_ZERO);
      cfg.m_sub_cfg[rps[i]].timing.apply(AOU_AXI_TIMING_ZERO);
    end
    cfg.remote_cfg.timing.b_lat.set_zero();
    cfg.remote_cfg.timing.r_lat.set_zero();
  endfunction

  // A local side that answers slowly: the M-port subordinate holds ready low
  // and responds late, the S-port manager takes its responses late.
  function void slow_down(int unsigned r);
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
        int unsigned others[$];
        int unsigned sl[$];
        sl.push_back(slow);
        foreach (rps[i]) if (rps[i] != slow) others.push_back(rps[i]);
        if (others.size() == 0) `uvm_fatal(get_type_name(), "indep needs two RPs")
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
    if (rps.size() < 2) `uvm_fatal(get_type_name(), "crd_rr needs two RPs")
    void'($value$plusargs("mrp_loops=%d", loops));
    full_rate();
    for (int unsigned i = 0; i < loops; i++) begin
      int unsigned sub[$];
      int unsigned waited = 0;
      foreach (rps[j]) if (i == 0 || $urandom_range(1) == 1) sub.push_back(rps[j]);
      while (sub.size() < 2) begin
        int unsigned r = rps[$urandom_range(rps.size() - 1)];
        bit dup = 1'b0;
        foreach (sub[j]) if (sub[j] == r) dup = 1'b1;
        if (!dup) sub.push_back(r);
      end
      // The DUT picks the RP for its next header MsgCredit as soon as the
      // last one is sent and keeps it until a header can carry it. Credit
      // still trickling back from the last round would have it pick that RP
      // before the hold and send it twice in a row after the release, so the
      // hold waits until the DUT owes nothing.
      while (!env.crd_rr.owes_nothing() && waited < win) begin
        wait_cycles(1);
        waited++;
      end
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
