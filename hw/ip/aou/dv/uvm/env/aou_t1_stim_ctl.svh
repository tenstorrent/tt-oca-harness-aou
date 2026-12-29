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
//          pl_trdy with long runs, or gaps and bubbles in the flits to the DUT.
// Only knobs the agents read per handshake, per cycle or per flit change: the
// agents' timing objects (swapped, so a delay already drawn finishes), the
// pl_trdy policy and stall rate, and the L1 pump's rates. Each phase first
// restores what the previous one overlaid and takes a fresh copy of it, so a
// change the test makes during a base phase is kept. A test that sets the
// timing of an RP's local agents or of the remote die mid-run takes it over
// first (own_rp(), own_remote()): that puts back the agents' own timing
// objects if a phase has them overlaid, and later phases leave them alone
// until the test hands them back (release_rp(), release_remote()). What the
// test writes then lands on those agents alone and lasts through every phase,
// never on an overlay the other RPs share; the phases keep varying everything
// else. Static configuration (RP count, widths, mapping, credits), W before
// AW, R interleave and WriteResp batches never change. The seed's BREADY/RREADY
// fill holds and AW-ahead depth live in the agents' timing objects, so they
// apply in base phases and in heavy phases on the remote or FDI points; calm
// phases, and heavy phases on the AXI point or on all points, replace them
// (calm is full rate, heavy AXI applies its own BREADY/RREADY stalls). A test
// whose intent needs them through every phase owns its RPs (own_rp()). The
// overlays are allocated once; a phase change swaps handles and writes a few
// fields.
class aou_t1_stim_ctl extends uvm_object;
  `uvm_object_utils(aou_t1_stim_ctl)

  typedef enum {CALM, BASE, HEAVY} kind_e;
  typedef enum {P_AXI, P_REMOTE, P_FDI_TX, P_FDI_RX, P_ALL, P_NONE} point_e;

  aou_t1_env_cfg          cfg;
  aou_core                rm;    // the features in effect (cg_feat)
  aou_scoreboard          sb;    // traffic since the activation (cg_feat)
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
  // RPs (bit r) and the remote die whose timing the test owns: no overlay.
  protected bit [3:0]       own_rps;
  protected bit             own_rem;

  protected int cv_profile;
  protected int cv_timing;
  protected int cv_trdy;
  protected int cv_stall;
  protected int cv_fill;
  protected int cv_batch;
  protected int cv_remote;
  protected int cv_far;
  protected int cv_ids;
  protected int cv_over;
  protected int cv_lane_bad;
  protected int cv_layout;
  protected int cv_credit;
  protected int cv_wreq;
  protected int cv_kind;
  protected int cv_prev;
  protected int cv_point;
  protected int sv[3];   // cg_stray_rsp: side, kind, traffic
  protected int fv[9];   // cg_feat: event, agg, split, remote, early, qos, map, lp, idchk
  protected int unsigned sb_at_act[2];   // scoreboard l2r/r2l counts at the last activation
  // cg_static_change: the static configuration at the last activation (kinds
  // as in the bins table), the core reset count then, and the kinds that
  // changed from the activation before.
  protected bit [127:0]  st_val[5];
  protected int          st_epoch = -1;
  protected bit [4:0]    st_changed;
  protected int          st_kind;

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
    cp_far: coverpoint cv_far {
      `AOU_T1_STIM_FC_OFFON(AOU_FC_CG)
    }
    cp_ids: coverpoint cv_ids {
      `AOU_T1_STIM_FC_OFFON(AOU_FC_CG)
    }
    cp_over: coverpoint cv_over {
      `AOU_T1_STIM_FC_OFFON(AOU_FC_CG)
    }
    cp_lane_bad: coverpoint cv_lane_bad {
      `AOU_T1_STIM_FC_LANE_BAD_CG
    }
    x_prof_timing: cross cp_profile, cp_timing;
    x_prof_trdy: cross cp_profile, cp_trdy;
    x_prof_remote: cross cp_profile, cp_remote;
  endgroup
  aou_fc_group fc_draw;

  covergroup cg_stim_link;
    cp_profile: coverpoint cv_profile {
      `AOU_T1_STIM_FC_PROFILE(AOU_FC_CG)
    }
    cp_layout: coverpoint cv_layout {
      `AOU_T1_STIM_FC_LAYOUT(AOU_FC_CG)
    }
    cp_credit: coverpoint cv_credit {
      `AOU_T1_STIM_FC_CREDIT(AOU_FC_CG)
    }
    cp_wreq: coverpoint cv_wreq {
      `AOU_T1_STIM_FC_WREQ(AOU_FC_CG)
    }
    x_prof_layout: cross cp_profile, cp_layout;
    x_prof_credit: cross cp_profile, cp_credit;
    x_prof_wreq: cross cp_profile, cp_wreq;
  endgroup
  aou_fc_group fc_link;

  covergroup cg_feat;
    cp_event: coverpoint fv[0] {
      `AOU_T1_STIM_FC_EVENT(AOU_FC_CG)
    }
    cp_agg: coverpoint fv[1] {
      `AOU_T1_STIM_FC_NSOME(AOU_FC_CG)
    }
    cp_split: coverpoint fv[2] {
      `AOU_T1_STIM_FC_SPLIT(AOU_FC_CG)
    }
    cp_remote: coverpoint fv[3] {
      `AOU_T1_STIM_FC_REMOTE(AOU_FC_CG)
    }
    cp_early: coverpoint fv[4] {
      `AOU_T1_STIM_FC_EARLY(AOU_FC_CG)
    }
    cp_qos: coverpoint fv[5] {
      `AOU_T1_STIM_FC_QOS(AOU_FC_CG)
    }
    cp_map: coverpoint fv[6] {
      `AOU_T1_STIM_FC_MAP(AOU_FC_CG)
    }
    cp_lp: coverpoint fv[7] {
      `AOU_T1_STIM_FC_LP(AOU_FC_CG)
    }
    cp_idchk: coverpoint fv[8] {
      `AOU_T1_STIM_FC_OFFON(AOU_FC_CG)
    }
    x_agg_split_remote: cross cp_agg, cp_split, cp_remote;
    x_early_event: cross cp_early, cp_event;
    x_qos_map: cross cp_qos, cp_map;
    x_lp_event: cross cp_lp, cp_event;
  endgroup
  aou_fc_group fc_feat;

  covergroup cg_static_change;
    cp_what: coverpoint st_kind {
      `AOU_T1_STIM_FC_STATIC_CG
    }
  endgroup
  aou_fc_group fc_static;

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

  covergroup cg_stray_rsp;
    cp_side: coverpoint sv[0] {
      `AOU_T1_STRAY_RSP_FC_SIDE(AOU_FC_CG)
    }
    cp_kind: coverpoint sv[1] {
      `AOU_T1_STRAY_RSP_FC_KIND(AOU_FC_CG)
    }
    cp_ctx: coverpoint sv[2] {
      `AOU_T1_STRAY_RSP_FC_CTX(AOU_FC_CG)
    }
    x_stray: cross cp_side, cp_kind, cp_ctx;
  endgroup
  aou_fc_group fc_stray;

  function new(string name = "aou_t1_stim_ctl");
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name);
    cg_stim_draw = new();
    cg_stim_link = new();
    cg_stim_phase = new();
    cg_feat = new();
    cg_static_change = new();
    cg_stray_rsp = new();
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
      p = fc_draw.cp("cp_far"); `AOU_T1_STIM_FC_OFFON(AOU_FC_REG)
      p = fc_draw.cp("cp_ids"); `AOU_T1_STIM_FC_OFFON(AOU_FC_REG)
      p = fc_draw.cp("cp_over"); `AOU_T1_STIM_FC_OFFON(AOU_FC_REG)
      p = fc_draw.cp("cp_lane_bad"); `AOU_T1_STIM_FC_LANE_BAD_REG
      p = fc_draw.add_cross("x_prof_timing", "cp_profile cp_timing");
      `AOU_T1_STIM_FC_X_TIMING(AOU_FC_REG)
      p = fc_draw.add_cross("x_prof_trdy", "cp_profile cp_trdy");
      `AOU_T1_STIM_FC_X_TRDY(AOU_FC_REG)
      p = fc_draw.add_cross("x_prof_remote", "cp_profile cp_remote");
      `AOU_T1_STIM_FC_X_REMOTE(AOU_FC_REG)
    end
    fc_link = db.group("env.cg_stim_link", fresh);
    if (fresh) begin
      p = fc_link.cp("cp_profile"); `AOU_T1_STIM_FC_PROFILE(AOU_FC_REG)
      p = fc_link.cp("cp_layout"); `AOU_T1_STIM_FC_LAYOUT(AOU_FC_REG)
      p = fc_link.cp("cp_credit"); `AOU_T1_STIM_FC_CREDIT(AOU_FC_REG)
      p = fc_link.cp("cp_wreq"); `AOU_T1_STIM_FC_WREQ(AOU_FC_REG)
      p = fc_link.add_cross("x_prof_layout", "cp_profile cp_layout");
      `AOU_T1_STIM_FC_X_LAYOUT(AOU_FC_REG)
      p = fc_link.add_cross("x_prof_credit", "cp_profile cp_credit");
      `AOU_T1_STIM_FC_X_CREDIT(AOU_FC_REG)
      p = fc_link.add_cross("x_prof_wreq", "cp_profile cp_wreq");
      `AOU_T1_STIM_FC_X_WREQ(AOU_FC_REG)
    end
    fc_feat = db.group("env.cg_feat", fresh);
    if (fresh) begin
      p = fc_feat.cp("cp_event"); `AOU_T1_STIM_FC_EVENT(AOU_FC_REG)
      p = fc_feat.cp("cp_agg"); `AOU_T1_STIM_FC_NSOME(AOU_FC_REG)
      p = fc_feat.cp("cp_split"); `AOU_T1_STIM_FC_SPLIT(AOU_FC_REG)
      p = fc_feat.cp("cp_remote"); `AOU_T1_STIM_FC_REMOTE(AOU_FC_REG)
      p = fc_feat.cp("cp_early"); `AOU_T1_STIM_FC_EARLY(AOU_FC_REG)
      p = fc_feat.cp("cp_qos"); `AOU_T1_STIM_FC_QOS(AOU_FC_REG)
      p = fc_feat.cp("cp_map"); `AOU_T1_STIM_FC_MAP(AOU_FC_REG)
      p = fc_feat.cp("cp_lp"); `AOU_T1_STIM_FC_LP(AOU_FC_REG)
      p = fc_feat.cp("cp_idchk"); `AOU_T1_STIM_FC_OFFON(AOU_FC_REG)
      void'(fc_feat.add_cross("x_agg_split_remote", "cp_agg cp_split cp_remote"));
      void'(fc_feat.add_cross("x_early_event", "cp_early cp_event"));
      void'(fc_feat.add_cross("x_qos_map", "cp_qos cp_map"));
      void'(fc_feat.add_cross("x_lp_event", "cp_lp cp_event"));
      // These bins only show which configuration was in effect, so they
      // credit plan items about the configuration itself, or items an
      // always-on checker judges in every run with that configuration (the
      // splitter and aggregator shape checker, the scoreboard, the RP mapping
      // checker, the remote die's activation model). Items that ask to verify
      // an outcome nothing checks in a random run (QoS arbitration order, the
      // aggregator's promotion, low-power mode switching across sessions)
      // take their evidence from their own tests and behaviour bins, not from
      // a feature being set. The shortest split over all RPs says nothing
      // about RPs having different limits, so it credits no item.
      fc_feat.plan("17.1 17.13", "cp_agg");
      fc_feat.plan("16.1", "cp_early", "off");
      fc_feat.plan("2.3 2.13", "x_early_event", "on|always_en,deact_l2r|deact_both");
      fc_feat.plan("12.22", "x_qos_map", "port|axi,permute|merged");
      // The response-ID check is itself the item: random traffic under it
      // must raise no mismatch, which the interrupt watcher checks.
      fc_feat.plan("9.22", "cp_idchk");
    end
    fc_static = db.group("env.cg_static_change", fresh);
    if (fresh) begin
      p = fc_static.cp("cp_what"); `AOU_T1_STIM_FC_STATIC_REG
      fc_static.plan("12.25");
    end
    fc_phase = db.group("env.cg_stim_phase", fresh);
    if (fresh) begin
      p = fc_phase.cp("cp_kind"); `AOU_T1_STIM_FC_KIND(AOU_FC_REG)
      p = fc_phase.cp("cp_prev"); `AOU_T1_STIM_FC_PREV(AOU_FC_REG)
      p = fc_phase.cp("cp_point"); `AOU_T1_STIM_FC_POINT(AOU_FC_REG)
      void'(fc_phase.add_cross("x_trans", "cp_prev cp_kind"));
    end
    fc_stray = db.group("env.cg_stray_rsp", fresh);
    if (fresh) begin
      p = fc_stray.cp("cp_side"); `AOU_T1_STRAY_RSP_FC_SIDE(AOU_FC_REG)
      p = fc_stray.cp("cp_kind"); `AOU_T1_STRAY_RSP_FC_KIND(AOU_FC_REG)
      p = fc_stray.cp("cp_ctx"); `AOU_T1_STRAY_RSP_FC_CTX(AOU_FC_REG)
      p = fc_stray.add_cross("x_stray", "cp_side cp_kind cp_ctx");
      `AOU_T1_STRAY_RSP_FC_X(AOU_FC_REG)
      // Each stray is followed by its checks (status, captured ID, interrupt),
      // which a passing run has met.
      // A stray among split traffic is the unexpected sub-burst ID of 15.14
      // and 15.15; on an idle port nothing compares IDs.
      fc_stray.plan("9.9", "x_stray", "mgr,b,idle|inflight");
      fc_stray.plan("9.9 15.14", "x_stray", "mgr,b,inflight_split");
      fc_stray.plan("9.10", "x_stray", "mgr,r,idle|inflight");
      fc_stray.plan("9.10 15.15", "x_stray", "mgr,r,inflight_split");
      fc_stray.plan("9.11", "x_stray", "sub,b,*");
      fc_stray.plan("9.12", "x_stray", "sub,r,*");
    end
  endfunction

  protected function int unsigned fld(string rg, string f);
    uvm_reg r = rm.get_reg_by_name(rg);
    return (r == null) ? 0 : int'(r.get_field_by_name(f).get_mirrored_value());
  endfunction

  // cg_stray_rsp: a stray response the test injected (sub: towards an S port;
  // rd: R/ReadData; ctx: 0 port idle, 1 requests outstanding, 2 outstanding
  // requests split on the M port, 3 requests outstanding and the port's RREADY or
  // BREADY held low).
  function void sample_stray_rsp(bit sub, bit rd, int ctx);
    sv = '{int'(sub), int'(rd), ctx};
    cg_stray_rsp.sample();
    fc_stray.sample(sv[0], sv[1], sv[2]);
  endfunction

  // cg_feat at a completed activation (act = 1) or at the start of a
  // deactivation (act = 0), from the register mirror; epoch: the env's count of
  // core resets (cg_static_change).
  function void sample_features(bit act, int unsigned epoch);
    int unsigned n_agg = 0;
    int unsigned min_split = 256;
    int unsigned n_early = 0;
    int unsigned n_always = 0;
    int unsigned n_idchk = 0;
    int unsigned m;
    int unsigned l2r;
    int unsigned r2l;
    if (rm == null) return;
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      string sp = $sformatf("axi_split_tr_rp%0d", r);
      string er = $sformatf("write_early_response_rp%0d", r);
      int unsigned aw = fld(sp, "max_awburstlen") + 1;
      int unsigned ar = fld(sp, "max_arburstlen") + 1;
      n_agg += fld("aou_con0", $sformatf("rp%0d_axi_aggregator_en", r));
      n_idchk += fld($sformatf("axi_slv_id_mismatch_err_rp%0d", r), "axi_slv_id_mismatch_en");
      if (aw < min_split) min_split = aw;
      if (ar < min_split) min_split = ar;
      if (fld(er, "early_bresp_en") != 0) begin
        n_early++;
        if (fld(er, "early_always_en") != 0) n_always++;
      end
    end
    m = fld("asymmetric_rp_proc_con", "asymmetric_rp_en");
    l2r = (sb == null) ? 0 : sb.n_l2r_wr + sb.n_l2r_rd;
    r2l = (sb == null) ? 0 : sb.n_r2l_wr + sb.n_r2l_rd;
    fv[0] = act ? 0 : 1 + ((l2r != sb_at_act[0]) ? 1 : 0) + ((r2l != sb_at_act[1]) ? 2 : 0);
    sample_static(act, epoch, l2r != sb_at_act[0], r2l != sb_at_act[1]);
    if (act) sb_at_act = '{l2r, r2l};
    fv[1] = (n_agg == 0) ? 0 : (n_agg == cfg.n_rp) ? 2 : 1;
    fv[2] = (min_split < 16) ? 0 : (min_split == 16) ? 1 : 2;
    fv[3] = int'(cfg.remote_kind);
    fv[4] = (n_always != 0) ? 2 : (n_early != 0) ? 1 : 0;
    fv[5] = int'(fld("prior_rp_axi", "arb_mode"));
    fv[6] = 0;
    if (m != 0 && cfg.n_rp >= 2) begin
      fv[6] = 1;
      for (int unsigned x = 0; x < cfg.n_rp; x++)
        if (cfg.rp_map_merged(x)) fv[6] = 2;
    end
    fv[7] = (fld("aou_con0", "tx_lp_mode") == 0) ? 0 :
            (fld("aou_con0", "tx_lp_mode_threshold") == 0) ? 1 :
            (fld("aou_con0", "tx_lp_mode_threshold") <= 4) ? 2 : 3;
    fv[8] = int'(n_idchk != 0);
    cg_feat.sample();
    fc_feat.sample(fv[0], fv[1], fv[2], fv[3], fv[4], fv[5], fv[6], fv[7], fv[8]);
  endfunction

  // cg_static_change: at an activation, which kinds of static configuration
  // changed since the one before; at the deactivation, a sample of each that
  // traffic in the direction it steers has used since.
  protected function void sample_static(bit act, int unsigned epoch, bit l2r, bit r2l);
    bit [127:0] v[5];
    bit [4:0]   used = {r2l, r2l, l2r, l2r || r2l, l2r};
    if (!act) begin
      for (int k = 0; k < 5; k++) begin
        if (!st_changed[k] || !used[k] || st_epoch != int'(epoch)) continue;
        st_kind = k;
        cg_static_change.sample();
        fc_static.sample(st_kind);
      end
      st_changed = '0;
      return;
    end
    foreach (v[k]) v[k] = '0;
    // Only what is in effect: the selects count while the mapping is on (MAS
    // 3.10.4), the priorities, boundaries and timers in the QoS modes.
    v[0][0] = 1'(fld("asymmetric_rp_proc_con", "asymmetric_rp_en"));
    if (fld("prior_rp_axi", "arb_mode") inside {1, 2})
      v[2] = {64'(rm.prior_timer.get_mirrored_value()), 64'(rm.prior_rp_axi.get_mirrored_value())};
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      if (v[0][0])
        v[0][4 + 4 * r +: 4] = 4'(fld("asymmetric_rp_proc_con", $sformatf("rp%0d_tx_rp_sel", r)));
      v[1][4 * r +: 4] = 4'(fld("dest_rp", $sformatf("rp%0d_dest", r)));
      v[3][16 * r +: 16] = {8'(fld($sformatf("axi_split_tr_rp%0d", r), "max_awburstlen")),
                            8'(fld($sformatf("axi_split_tr_rp%0d", r), "max_arburstlen"))};
      v[4][r] = 1'(fld("aou_con0", $sformatf("rp%0d_axi_aggregator_en", r)));
    end
    st_changed = '0;
    foreach (v[k]) st_changed[k] = st_epoch == int'(epoch) && v[k] != st_val[k];
    st_val = v;
    st_epoch = int'(epoch);
  endfunction

  // The test sets RP r's local timing (its S-port manager and M-port
  // subordinate) from now on. Before the phases start there is nothing to put
  // back (sv_s is empty), and the first save() takes the agents' own objects.
  function void own_rp(int unsigned r);
    own_rps[r] = 1'b1;
    if (r < sv_s.size()) begin
      cfg.s_mgr_cfg[r].timing = sv_s[r];
      cfg.m_sub_cfg[r].timing = sv_m[r];
    end
  endfunction

  // The test sets the remote die's response timing from now on.
  function void own_remote();
    own_rem = 1'b1;
    if (sv_r != null) cfg.remote_cfg.timing = sv_r;
  endfunction

  // The phases vary RP r's (or the remote die's) timing again from the next
  // phase on.
  function void release_rp(int unsigned r);
    own_rps[r] = 1'b0;
  endfunction

  function void release_remote();
    own_rem = 1'b0;
  endfunction

  task run();
    `uvm_info(get_type_name(), {"stimulus: ", cfg.stim_summary()}, UVM_LOW)
    `uvm_info(get_type_name(), {"features: ", cfg.feat_summary()}, UVM_LOW)
    sample_draw();
    if (cfg.phases_en) phases();
  endtask

  protected function void sample_draw();
    // With a knob group taken from another profile (+<group>_wts), the draw is
    // not the +profile's: leave the profile and its crosses unsampled.
    cv_profile = (cfg.wts_note == "") ? int'(cfg.prof.id) : -1;
    cv_timing = int'(cfg.local_timing);
    cv_trdy = (cfg.fdi_cfg[0].trdy_policy == UCIE_TRDY_ALWAYS) ? 0 :
              (cfg.fdi_cfg[0].trdy_policy == UCIE_TRDY_HOLES) ? 1 : 2;
    cv_stall = int'(cfg.fdi_cfg[0].stall_pct != 0);
    cv_fill = 0;
    foreach (cfg.s_mgr_cfg[r])
      if (cfg.s_mgr_cfg[r].timing.b_fill_hold || cfg.s_mgr_cfg[r].timing.r_fill_hold) cv_fill = 1;
    cv_batch = int'(cfg.l3_cfg.pol.wresp_batch != 0);
    cv_remote = int'(cfg.remote_kind);
    cv_far = int'(cfg.addr_far != 0);
    cv_ids = int'(cfg.id_far);
    cv_over = 0;
    foreach (cfg.s_mgr_cfg[r]) begin
      aou_axi_cfg c = cfg.s_mgr_cfg[r];
      if ((c.timing.b_fill_hold && c.max_wr_outstanding > AOU_T1_S_MO_CNT[r][0]) ||
          (c.timing.r_fill_hold && c.max_rd_outstanding > AOU_T1_S_MO_CNT[r][1])) cv_over = 1;
    end
    // Requested here; a test that never applies it fails (aou_base_test), and
    // coverage counts passing runs only.
    cv_lane_bad = int'(cfg.rp_map_bad != 0);
    cv_layout = int'(cfg.layout);
    cv_credit = int'(cfg.credit);
    cv_wreq = int'(cfg.remote_wreq);
    cg_stim_draw.sample();
    fc_draw.sample(cv_profile, cv_timing, cv_trdy, cv_stall, cv_fill, cv_batch, cv_remote,
                   cv_far, cv_ids, cv_over, cv_lane_bad);
    cg_stim_link.sample();
    fc_link.sample(cv_profile, cv_layout, cv_credit, cv_wreq);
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
        if (own_rps[r]) continue;
        cfg.s_mgr_cfg[r].timing = calm_t;
        cfg.m_sub_cfg[r].timing = calm_t;
      end
      if (!own_rem) cfg.remote_cfg.timing = calm_t;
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
        if (own_rps[r]) continue;
        cfg.s_mgr_cfg[r].timing = heavy_t;
        cfg.m_sub_cfg[r].timing = heavy_t;
      end
    end
    if (pt inside {P_REMOTE, P_ALL} && !own_rem) cfg.remote_cfg.timing = heavy_r;
    if (pt inside {P_FDI_TX, P_ALL}) begin
      foreach (cfg.fdi_cfg[p]) begin
        cfg.fdi_cfg[p].trdy_policy = UCIE_TRDY_BURSTY;
        cfg.fdi_cfg[p].burst_max = 32;
      end
    end
    if (pt inside {P_FDI_RX, P_ALL}) begin
      pump.gap_pct = 50;
      pump.bubble_pct = 30;
    end
  endfunction
endclass
