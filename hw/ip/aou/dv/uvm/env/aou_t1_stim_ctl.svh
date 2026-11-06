// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Stimulus control of a T1 test (docs/AOU_TB_ARCH.adoc, "Stimulus profiles").
// The env starts run() once the L1 pump exists. It logs and covers what the
// profile drew (cg_stim_draw), and with cfg.phases_en it runs the stress
// phases until the test ends: phases of random length (the profile's phase
// group), each one of
//   calm   full rate everywhere: zero delays on the local AXI agents and the
//          remote die's responses, pl_trdy always high, no FDI stalls, no
//          cancels, bubbles or gaps in the flits to the DUT;
//   base   the configuration the seed drew and the test set;
//   heavy  backpressure on one pressure point, or on all: long stalls on the
//          local AXI channels, remote responses after up to 300 cycles, bursty
//          pl_trdy with long runs plus stand-alone stalls on the DUT's TX, or
//          gaps and bubbles in the flits to the DUT.
// Only knobs the agents read per handshake, per cycle or per flit change: the
// agents' timing objects (swapped, so a delay already drawn finishes), the
// pl_trdy policy and stall rate, and the L1 pump's rates. Each phase first
// restores what the previous one overlaid and takes a fresh copy of it, so a
// change the test makes during a base phase is kept. Static configuration (RP
// count, widths, mapping, credits) and the per-seed fill holds, W before AW,
// R interleave and WriteResp batches never change. The overlays are allocated
// once; a phase change swaps handles and writes a few fields.
class aou_t1_stim_ctl extends uvm_object;
  `uvm_object_utils(aou_t1_stim_ctl)

  typedef enum {CALM, BASE, HEAVY} kind_e;
  typedef enum {P_AXI, P_REMOTE, P_FDI_TX, P_FDI_RX, P_ALL, P_NONE} point_e;

  aou_t1_env_cfg          cfg;
  aou_t1_l1_pump_seq      pump;
  virtual ucie_fdi_lsm_if lsm_vif;

  int unsigned n_phase[3];

  protected aou_axi_timing  calm_t;
  protected aou_axi_timing  heavy_t;
  protected aou_axi_timing  heavy_r;
  // The overlaid state the next phase restores.
  protected aou_axi_timing  sv_s[];
  protected aou_axi_timing  sv_m[];
  protected aou_axi_timing  sv_r;
  protected ucie_fdi_trdy_e sv_trdy[AOU_T1_N_PHY];
  protected int unsigned    sv_burst[AOU_T1_N_PHY];
  protected int unsigned    sv_stall[AOU_T1_N_PHY];
  protected int unsigned    sv_cancel;
  protected int unsigned    sv_bubble;
  protected int unsigned    sv_gap;

  protected int cv_profile;
  protected int cv_timing;
  protected int cv_trdy;
  protected int cv_stall;
  protected int cv_fill;
  protected int cv_batch;
  protected int cv_remote;
  protected int cv_kind;
  protected int cv_prev;
  protected int cv_point;

  covergroup cg_stim_draw;
    cp_profile: coverpoint cv_profile {
      `AOU_T1_STIM_FC_PROFILE(AOU_FC_CG)
    }
    cp_timing: coverpoint cv_timing {
      `AOU_T1_STIM_FC_TIMING(AOU_FC_CG)
    }
    cp_trdy: coverpoint cv_trdy {
      `AOU_T1_STIM_FC_TRDY(AOU_FC_CG)
    }
    cp_stall: coverpoint cv_stall {
      `AOU_T1_STIM_FC_OFFON(AOU_FC_CG)
    }
    cp_fill: coverpoint cv_fill {
      `AOU_T1_STIM_FC_OFFON(AOU_FC_CG)
    }
    cp_batch: coverpoint cv_batch {
      `AOU_T1_STIM_FC_OFFON(AOU_FC_CG)
    }
    cp_remote: coverpoint cv_remote {
      `AOU_T1_STIM_FC_REMOTE(AOU_FC_CG)
    }
    x_prof_timing: cross cp_profile, cp_timing;
    x_prof_trdy: cross cp_profile, cp_trdy;
    x_prof_remote: cross cp_profile, cp_remote;
  endgroup
  aou_fc_group fc_draw;

  covergroup cg_stim_phase;
    cp_kind: coverpoint cv_kind {
      `AOU_T1_STIM_FC_KIND(AOU_FC_CG)
    }
    cp_prev: coverpoint cv_prev {
      `AOU_T1_STIM_FC_PREV(AOU_FC_CG)
    }
    cp_point: coverpoint cv_point {
      `AOU_T1_STIM_FC_POINT(AOU_FC_CG)
    }
    x_trans: cross cp_prev, cp_kind;
  endgroup
  aou_fc_group fc_phase;

  function new(string name = "aou_t1_stim_ctl");
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name);
    cg_stim_draw = new();
    cg_stim_phase = new();
    db = aou_fc_db::get();
    fc_draw = db.group("env.cg_stim_draw", fresh);
    if (fresh) begin
      p = fc_draw.cp("cp_profile"); `AOU_T1_STIM_FC_PROFILE(AOU_FC_REG)
      p = fc_draw.cp("cp_timing"); `AOU_T1_STIM_FC_TIMING(AOU_FC_REG)
      p = fc_draw.cp("cp_trdy"); `AOU_T1_STIM_FC_TRDY(AOU_FC_REG)
      p = fc_draw.cp("cp_stall"); `AOU_T1_STIM_FC_OFFON(AOU_FC_REG)
      p = fc_draw.cp("cp_fill"); `AOU_T1_STIM_FC_OFFON(AOU_FC_REG)
      p = fc_draw.cp("cp_batch"); `AOU_T1_STIM_FC_OFFON(AOU_FC_REG)
      p = fc_draw.cp("cp_remote"); `AOU_T1_STIM_FC_REMOTE(AOU_FC_REG)
      p = fc_draw.add_cross("x_prof_timing", "cp_profile cp_timing");
      `AOU_T1_STIM_FC_X_TIMING(AOU_FC_REG)
      p = fc_draw.add_cross("x_prof_trdy", "cp_profile cp_trdy");
      `AOU_T1_STIM_FC_X_TRDY(AOU_FC_REG)
      p = fc_draw.add_cross("x_prof_remote", "cp_profile cp_remote");
      `AOU_T1_STIM_FC_X_REMOTE(AOU_FC_REG)
    end
    fc_phase = db.group("env.cg_stim_phase", fresh);
    if (fresh) begin
      p = fc_phase.cp("cp_kind"); `AOU_T1_STIM_FC_KIND(AOU_FC_REG)
      p = fc_phase.cp("cp_prev"); `AOU_T1_STIM_FC_PREV(AOU_FC_REG)
      p = fc_phase.cp("cp_point"); `AOU_T1_STIM_FC_POINT(AOU_FC_REG)
      void'(fc_phase.add_cross("x_trans", "cp_prev cp_kind"));
    end
  endfunction

  task run();
    `uvm_info(get_type_name(), {"stimulus: ", cfg.stim_summary()}, UVM_LOW)
    `uvm_info(get_type_name(), {"features: ", cfg.feat_summary()}, UVM_LOW)
    sample_draw();
    if (cfg.phases_en) phases();
  endtask

  protected function void sample_draw();
    cv_profile = int'(cfg.prof.id);
    cv_timing = int'(cfg.local_timing);
    cv_trdy = (cfg.fdi_cfg[0].trdy_policy == UCIE_TRDY_ALWAYS) ? 0 :
              (cfg.fdi_cfg[0].trdy_policy == UCIE_TRDY_HOLES) ? 1 : 2;
    cv_stall = int'(cfg.fdi_cfg[0].stall_pct != 0);
    cv_fill = 0;
    foreach (cfg.s_mgr_cfg[r])
      if (cfg.s_mgr_cfg[r].timing.b_fill_hold || cfg.s_mgr_cfg[r].timing.r_fill_hold) cv_fill = 1;
    cv_batch = int'(cfg.l3_cfg.pol.wresp_batch != 0);
    cv_remote = int'(cfg.remote_kind);
    cg_stim_draw.sample();
    fc_draw.sample(cv_profile, cv_timing, cv_trdy, cv_stall, cv_fill, cv_batch, cv_remote);
  endfunction

  // Runs until the test ends (the env forks it).
  protected task phases();
    aou_t1_phase_wts_t w = cfg.prof.phase;
    kind_e prev = BASE;
    bit first = 1'b1;
    // +phases=1 on a profile without phases takes the stress profile's.
    if (w.calm + w.base + w.heavy == 0) w = aou_t1_profile("stress").phase;
    // Phases vary with the test as well as the seed.
    process::self().srandom(cfg.scenario_seed());
    make_overlays();
    sv_s = new[cfg.n_rp];
    sv_m = new[cfg.n_rp];
    save();
    forever begin
      kind_e k = kind_e'(aou_t1_pick('{w.calm, w.base, w.heavy, 0, 0}, $urandom));
      point_e pt = (k == HEAVY) ? point_e'($urandom_range(4)) : P_NONE;
      int unsigned len = $urandom_range(w.max_cycles, w.min_cycles);
      restore();
      save();
      overlay(k, pt);
      n_phase[k]++;
      `uvm_info(get_type_name(), $sformatf("phase %s %s for %0d cycles", k.name(),
                                           pt.name(), len), UVM_MEDIUM)
      cv_kind = int'(k);
      cv_prev = first ? 3 : int'(prev);
      cv_point = int'(pt);
      cg_stim_phase.sample();
      fc_phase.sample(cv_kind, cv_prev, cv_point);
      repeat (len) @(lsm_vif.mon_cb);
      prev = k;
      first = 1'b0;
    end
  endtask

  protected function void make_overlays();
    calm_t = aou_axi_timing::type_id::create("calm_t");
    heavy_t = aou_axi_timing::type_id::create("heavy_t");
    heavy_r = aou_axi_timing::type_id::create("heavy_r");
  endfunction

  // A traffic profile may have applied its own timing to an overlay during the
  // last phase, so each overlay is set again before it is used.
  protected function void set_overlays();
    aou_axi_delay d[$];
    calm_t.apply(AOU_AXI_TIMING_ZERO);
    heavy_t.apply(AOU_AXI_TIMING_ZERO);
    d = '{heavy_t.aw_valid, heavy_t.w_valid, heavy_t.ar_valid, heavy_t.b_ready, heavy_t.r_ready,
          heavy_t.aw_ready, heavy_t.w_ready, heavy_t.ar_ready, heavy_t.b_lat, heavy_t.r_lat,
          heavy_t.r_beat};
    foreach (d[i]) d[i].set_bursty(0, 3, 10, 20, 300);
    heavy_r.apply(AOU_AXI_TIMING_ZERO);
    heavy_r.b_lat.set_range(20, 300);
    heavy_r.r_lat.set_range(20, 300);
  endfunction

  protected function void save();
    foreach (cfg.s_mgr_cfg[r]) begin
      sv_s[r] = cfg.s_mgr_cfg[r].timing;
      sv_m[r] = cfg.m_sub_cfg[r].timing;
    end
    sv_r = cfg.remote_cfg.timing;
    foreach (cfg.fdi_cfg[p]) begin
      sv_trdy[p] = cfg.fdi_cfg[p].trdy_policy;
      sv_burst[p] = cfg.fdi_cfg[p].burst_max;
      sv_stall[p] = cfg.fdi_cfg[p].stall_pct;
    end
    sv_cancel = pump.cancel_pct;
    sv_bubble = pump.bubble_pct;
    sv_gap = pump.gap_pct;
  endfunction

  protected function void restore();
    foreach (cfg.s_mgr_cfg[r]) begin
      cfg.s_mgr_cfg[r].timing = sv_s[r];
      cfg.m_sub_cfg[r].timing = sv_m[r];
    end
    cfg.remote_cfg.timing = sv_r;
    foreach (cfg.fdi_cfg[p]) begin
      cfg.fdi_cfg[p].trdy_policy = sv_trdy[p];
      cfg.fdi_cfg[p].burst_max = sv_burst[p];
      cfg.fdi_cfg[p].stall_pct = sv_stall[p];
    end
    pump.cancel_pct = sv_cancel;
    pump.bubble_pct = sv_bubble;
    pump.gap_pct = sv_gap;
  endfunction

  protected function void overlay(kind_e k, point_e pt);
    if (k == BASE) return;
    set_overlays();
    if (k == CALM) begin
      foreach (cfg.s_mgr_cfg[r]) begin
        cfg.s_mgr_cfg[r].timing = calm_t;
        cfg.m_sub_cfg[r].timing = calm_t;
      end
      cfg.remote_cfg.timing = calm_t;
      foreach (cfg.fdi_cfg[p]) begin
        cfg.fdi_cfg[p].trdy_policy = UCIE_TRDY_ALWAYS;
        cfg.fdi_cfg[p].stall_pct = 0;
      end
      pump.cancel_pct = 0;
      pump.bubble_pct = 0;
      pump.gap_pct = 0;
      return;
    end
    if (pt inside {P_AXI, P_ALL}) begin
      foreach (cfg.s_mgr_cfg[r]) begin
        cfg.s_mgr_cfg[r].timing = heavy_t;
        cfg.m_sub_cfg[r].timing = heavy_t;
      end
    end
    if (pt inside {P_REMOTE, P_ALL}) cfg.remote_cfg.timing = heavy_r;
    if (pt inside {P_FDI_TX, P_ALL}) begin
      foreach (cfg.fdi_cfg[p]) begin
        cfg.fdi_cfg[p].trdy_policy = UCIE_TRDY_BURSTY;
        cfg.fdi_cfg[p].burst_max = 32;
        cfg.fdi_cfg[p].stall_pct = 5;
      end
    end
    if (pt inside {P_FDI_RX, P_ALL}) begin
      pump.gap_pct = 50;
      pump.bubble_pct = 30;
    end
  endfunction
endclass
