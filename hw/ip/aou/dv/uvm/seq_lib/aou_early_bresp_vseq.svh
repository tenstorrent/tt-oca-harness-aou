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
  endtask

  task toggle_en();
    aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("toggle");
    drain();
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
