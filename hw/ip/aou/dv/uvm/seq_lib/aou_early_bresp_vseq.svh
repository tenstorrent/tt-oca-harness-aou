// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Early write response (MAS 3.7). Local writes, bufferable or not, with
// EARLY_BRESP_EN programmed before activation (aou_early_bresp_chk checks the
// B timing). With err_rounds > 0 it then sends, per round, one bufferable write
// into a remote error region (set up by the test) and checks the capture
// registers and their W1C clear (FEAT-R07). With early_full the remote die
// answers every write early_lat cycles late, so the early table fills, and
// once drained every RP's WRITE_RESP_DONE must read 1 (FEAT-R16). With
// early_toggle, between the two traffic phases every write is drained,
// WRITE_RESP_DONE must read 1 on every RP, and each RP's EARLY_BRESP_EN is
// inverted (MAS 3.7.8); the checker judges the second phase by the new value.
// Before that inversion, toggle_rounds rounds each invert EARLY_BRESP_EN
// without stopping the traffic, as MAS 3.7.8 allows: software reads
// WRITE_RESP_DONE = 1 on the RP, then writes the field, and writes whose AW
// comes after that read may still be in flight when the value changes; the
// DUT applies it once none awaits its remote completion (toggle_round). Even
// rounds do it on every RP at a random point of the traffic; odd rounds four
// times on one RP whose new writes wait at the manager until a random point
// of the register write, so their AWs land around the change. The rounds send
// the test's usual mix of bufferable and non-bufferable writes, so they judge
// the deferral (aou_early_bresp_chk): a bufferable write accepted while an
// earlier write of the RP still waits for the remote die's WriteResp must keep
// the old B timing, and one accepted once the RP has drained and a settle time
// has passed (+early_switch_settle) must get the new; only one accepted in
// between may get either. A DUT that applied the change at once, with writes
// still in flight, or not at all fails FEAT-R05/R06 there; with
// non-bufferable writes only, which get the same B either way, it would pass.
// RPs with EARLY_ALWAYS_EN set keep their value in these rounds (MAS 3.7.8
// changes it only when quiet). Rounds 0, 2, 4 and so on invert each RP's
// setting and rounds 1, 3 and so on leave it as it was, so the rounds restore
// it when their count is a multiple of four or one less (the default 4 does);
// either way the second phase is programmed explicitly. If WRITE_RESP_DONE has not
// read 1 after 200 reads, the round holds the RP's new writes at the manager
// until it does: dense traffic may keep it at 0 legally.
// With early_overlap, after the traffic each RP's manager writes and at once
// reads back the same bytes, without waiting for the write to land
// (aou_axi_early_readback_seq), while the remote die answers each write
// early_lat cycles late, so every read-back overlaps a write answered early
// that has not landed: the scoreboard leaves its data unchecked and counts it
// (env.cg_early_tbl rd_data_unchecked).
// Without early_full, the remote die answers +early_slow_pct of the writes
// (default 30 with one ID for every write, +dp_ids=same, and 0 otherwise) 300
// to 600 cycles late, the rest promptly: with one ID, a bufferable write held
// behind an older non-bufferable one then often completes remotely well after
// the older write's B, which is when FEAT-R34 can judge that its early B did
// not wait for that completion.
// A +dp_profile that sets its own timing (stall, b_zero) cancels the slow
// responses, as it does early_full's late ones.
class aou_early_bresp_vseq extends aou_dp_vseq;
  `uvm_object_utils(aou_early_bresp_vseq)

  // Round i writes to ERR_BASE + i * 4KB (+ RP stride), which the test makes a
  // remote error region answering resp(i). It sits past RP0's random-traffic
  // window and repeats per RP stride, so no RP's ordinary writes land in it.
  static const bit [63:0] ERR_BASE = 64'h0000_0001_0080_0000;
  int unsigned err_rounds;
  int          early_full;
  int          early_toggle;
  int          early_overlap;
  int unsigned toggle_rounds = 4;

  static function bit [1:0] resp(int unsigned i);
    return (i % 2 == 0) ? AOU_AXI_SLVERR : AOU_AXI_DECERR;
  endfunction

  function new(string name = "aou_early_bresp_vseq");
    super.new(name);
  endfunction

  task pre_body();
    super.pre_body();
    void'(uvm_config_db#(int unsigned)::get(null, "*", "early_err_rounds", err_rounds));
    void'(uvm_config_db#(int)::get(null, "*", "early_full", early_full));
    void'(uvm_config_db#(int)::get(null, "*", "early_toggle", early_toggle));
    void'(uvm_config_db#(int)::get(null, "*", "early_overlap", early_overlap));
    void'($value$plusargs("early_toggle_rounds=%d", toggle_rounds));
  endtask

  // One round of the toggle: EARLY_BRESP_EN inverted on every RP whose
  // EARLY_ALWAYS_EN is clear (see the header). Even rounds: 0 to 400 cycles
  // into traffic, each RP in turn once it reads WRITE_RESP_DONE = 1. Odd
  // rounds: one RP (toggle_at_aw).
  task toggle_round(int unsigned i);
    aou_t1_feature_cfg f[$];
    int unsigned cand[$];
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      uvm_reg rg = p_sequencer.regs.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
      if (rg.get_field_by_name("early_always_en").get_mirrored_value() != 0) continue;
      f.push_back(aou_t1_feature_cfg::type_id::create($sformatf("toggle_rp%0d", r)));
      f[$].early_resp[r] =
          (rg.get_field_by_name("early_bresp_en").get_mirrored_value() == 0) ? 1 : 0;
      if (l2r_reach(r)) cand.push_back(f.size() - 1);
    end
    if (cand.size() == 0) return;
    if (i % 2 == 0) begin
      f.shuffle();
      fork
        traffic(k.dir, num_txns, make_profile());
        begin
          wait_cycles($urandom_range(0, 400));
          foreach (f[j]) toggle_when_done(f[j]);
        end
      join
    end else begin
      toggle_at_aw(f[cand[$urandom_range(cand.size() - 1)]]);
    end
    drain();
  endtask

  // The one RP f sets EARLY_BRESP_EN for.
  static function int unsigned rp_of(aou_t1_feature_cfg f);
    foreach (f.early_resp[r]) if (f.early_resp[r] >= 0) return r;
    return 0;
  endfunction

  // Software's procedure (MAS 3.7.8): reads WRITE_RESP_DONE on f's RP until
  // it is 1, then writes EARLY_BRESP_EN; traffic goes on meanwhile. The
  // cycles from the start of the write to the new value in the register
  // mirror are kept in prog_cyc (toggle_at_aw); n_go counts the writes started.
  int unsigned prog_cyc;
  protected int unsigned n_go;
  task toggle_when_done(aou_t1_feature_cfg f);
    int unsigned r = rp_of(f);
    uvm_reg rg = p_sequencer.regs.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
    uvm_reg_field en = rg.get_field_by_name("early_bresp_en");
    uvm_reg_data_t done = 0;
    aou_axi_mgr_driver drv = env.s_mgr[r].drv;
    bit held = 1'b0;
    for (int unsigned n = 0; n < 2000 && done == 0; n++) begin
      // Dense traffic may keep WRITE_RESP_DONE at 0: thin it to let the RP drain.
      if (n == 200 && !drv.hold_new) begin
        drv.hold_new = 1'b1;
        held = 1'b1;
      end
      read_field(rg.get_field_by_name("write_resp_done"), done);
    end
    if (held) drv.hold_new = 1'b0;
    n_go++;
    if (done == 0) begin
      `uvm_info(get_type_name(), $sformatf({"RP%0d WRITE_RESP_DONE never read 1 in 2000 reads, ",
                                            "new writes held after 200: this change skipped"}, r),
                UVM_LOW)
      return;
    end
    fork
      program_cfg(f);
      begin
        int unsigned n = 0;
        while (en.get_mirrored_value() != uvm_reg_data_t'(f.early_resp[r]) && n < 200) begin
          wait_cycles(1);
          n++;
        end
        if (n < 200) prog_cyc = n;
      end
    join
  endtask

  // The odd round on f's RP, four times, so the RP ends with its setting:
  // one to three writes wait at the manager while software reads
  // WRITE_RESP_DONE = 1 and writes EARLY_BRESP_EN, and go at a random point of
  // that register write (0 to prog_cyc cycles into it, the time an earlier
  // one took to reach the mirror; 0 to 64 before one was timed), so that
  // their AWs land before, in or after the cycle the new value reaches the
  // DUT.
  protected task toggle_at_aw(aou_t1_feature_cfg f);
    int unsigned r = rp_of(f);
    aou_axi_mgr_driver drv = env.s_mgr[r].drv;
    aou_t1_traffic_cfg p = make_profile();
    p.rp_mask = 4'(1 << r);
    p.wr_pct = 100;
    for (int unsigned i = 0; i < 4; i++) begin
      aou_t1_feature_cfg fi = aou_t1_feature_cfg::type_id::create("toggle_aw");
      int unsigned dly = $urandom_range(0, (prog_cyc == 0) ? 64 : prog_cyc);
      int unsigned n0 = n_go;
      fi.early_resp[r] = (i % 2 == 0) ? f.early_resp[r] : ((f.early_resp[r] == 0) ? 1 : 0);
      drv.hold_new = 1'b1;
      traffic_nb(AOU_T1_L2R, $urandom_range(1, 3), p);
      fork
        toggle_when_done(fi);
        begin
          wait (n_go != n0);
          wait_cycles(dly);
          drv.hold_new = 1'b0;
        end
      join
      drv.hold_new = 1'b0;
      wait_traffic();
    end
  endtask

  task toggle_en();
    aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("toggle");
    drain();
    for (int unsigned i = 0; i < toggle_rounds; i++) toggle_round(i);
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      uvm_reg rg = p_sequencer.regs.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
      expect_field(rg.get_field_by_name("write_resp_done"), 1, "FEAT-R16");
      f.early_resp[r] = (k.feat.early_resp[r] == 0) ? 1 : 0;
    end
    program_cfg(f);
    wait_cycles(4);
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      `uvm_info(get_type_name(), $sformatf("RP%0d EARLY_BRESP_EN %0d -> %0d", r,
                                           k.feat.early_resp[r], f.early_resp[r]), UVM_LOW)
    end
  endtask

  task scenario();
    int unsigned slow_pct = (k.ids == aou_dp_knobs::DP_ID_SAME) ? 30 : 0;
    void'($value$plusargs("early_slow_pct=%d", slow_pct));
    if (early_full != 0) slow_pct = 0;
    if (slow_pct != 0) begin
      env.stim.own_remote();
      cfg.remote_cfg.timing.b_lat.set_bursty(0, cfg.remote_lat_max, slow_pct, 300, 600);
    end
    if (early_full != 0) begin
      int unsigned lat = 2000;
      void'($value$plusargs("early_lat=%d", lat));
      env.stim.own_remote();
      cfg.remote_cfg.timing.b_lat.set_fixed(lat);
    end
    if (early_toggle != 0) begin
      traffic(k.dir, num_txns, make_profile());
      toggle_en();
      traffic(k.dir, num_txns, make_profile());
    end else begin
      super.scenario();
    end
    if (slow_pct != 0) begin
      cfg.remote_cfg.timing.b_lat.set_range(0, cfg.remote_lat_max);
      env.stim.release_remote();
    end
    if (early_full != 0) begin
      cfg.remote_cfg.timing.b_lat.set_range(0, cfg.remote_lat_max);
      env.stim.release_remote();
      drain();
      for (int unsigned r = 0; r < cfg.n_rp; r++) begin
        uvm_reg rg = p_sequencer.regs.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
        expect_field(rg.get_field_by_name("write_resp_done"), 1, "FEAT-R16");
      end
    end
    for (int unsigned i = 0; i < err_rounds; i++) err_round(i);
    if (early_overlap != 0) overlap_rounds();
  endtask

  // Every RP writes and reads back its own window's pages while the remote
  // die holds each write's completion back (see the header).
  task overlap_rounds();
    aou_t1_traffic_cfg p = make_profile();
    int unsigned lat = 300;
    void'($value$plusargs("early_lat=%d", lat));
    drain();
    env.stim.own_remote();
    cfg.remote_cfg.timing.b_lat.set_fixed(lat);
    fork
      begin
        for (int unsigned r = 0; r < cfg.n_rp; r++) begin
          if (!l2r_reach(r)) continue;
          fork
            automatic int unsigned rr = r;
            begin
              aou_axi_early_readback_seq s =
                  aou_axi_early_readback_seq::type_id::create($sformatf("readback%0d", rr));
              s.base = p.base + 64'(rr) * p.rp_stride;
              s.start(p_sequencer.s_mgr_sqr[rr]);
            end
          join_none
        end
        wait fork;
      end
    join
    cfg.remote_cfg.timing.b_lat.set_range(0, cfg.remote_lat_max);
    env.stim.release_remote();
    drain();
  endtask

  // One bufferable write per RP lands in the error region; every RP's capture
  // register is checked and cleared, so INT_EARLY_RESP_ERR (any RP's error)
  // falls before the next round.
  task err_round(int unsigned i);
    aou_t1_traffic_cfg p = make_profile();
    bit [9:0] id = 10'($urandom_range(10'h3FF));
    drain();
    k.ids = aou_dp_knobs::DP_ID_SAME;
    k.id_value = id;
    k.bufferable_pct = 100;
    k.lens = '{0};
    p.wr_pct = 100;
    p.num_slots = 1;
    p.base = ERR_BASE + 64'(i) * 64'h1000;
    p.span = 64'h1000;
    p.far_ok = 1'b0;   // the error regions sit at ERR_BASE
    traffic(AOU_T1_L2R, 1, p);
    drain();
    wait_cycles(20);
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      uvm_reg rg = p_sequencer.regs.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
      expect_field(rg.get_field_by_name("write_resp_err"), 1, "FEAT-R07");
      expect_field(rg.get_field_by_name("write_resp_err_id_info"), uvm_reg_data_t'(id), "FEAT-R07");
      expect_field(rg.get_field_by_name("write_resp_err_type_info"), uvm_reg_data_t'(resp(i)),
                   "FEAT-R07");
      write_field(rg.get_field_by_name("write_resp_err"), 1);
      expect_field(rg.get_field_by_name("write_resp_err"), 0, "FEAT-R07");
      expect_field(rg.get_field_by_name("write_resp_err_id_info"), 0, "FEAT-R07");
      expect_field(rg.get_field_by_name("write_resp_err_type_info"), 0, "FEAT-R07");
      expect_field(rg.get_field_by_name("write_resp_done"), 1, "FEAT-R07");
    end
  endtask
endclass
