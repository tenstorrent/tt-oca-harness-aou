// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Base of the T1 tests, on the shared library's ocah_test: builds aou_t1_env
// from cfg (configure() adjusts it), runs the virtual sequence named by
// vseq_type (+T1_VSEQ=<type> overrides) on env.vseqr through start_seq(),
// reads the early-response capture registers when a remote error after an
// early response is pending (read_early_capture(), FEAT-R07), then checks the
// end of test: scoreboard drained and checked something,
// expectations met (the registry), no unexpected interrupts (the status
// watcher), AOU_FDI_CHECKER clean (its adapter). A scenario test overrides
// create_scenario_seq() instead and runs it through run_single_scenario() in
// its own run_body() (aou_sanity_test); run_phase stays the base test's, so
// the closing steps after the body run in every test; the library's
// hooks name env.vseqr as the scenario sequencer and hand the sequence the
// env handle. ocah_test's report_phase prints the UVM TEST PASSED/FAILED
// banner from the global error counts.
// Plusargs: +profile=perf|default|stress the stimulus profile every knob group
// is drawn from (aou_t1_profile.svh; the test's profile otherwise);
// +<group>_wts=perf|default|stress one knob group's weights from another
// profile (groups fdi, axi, remote, resp, phase, feat;
// aou_t1_env_cfg::set_group_wts()); +feat=<name>:on|off,... single DUT features
// forced on or off in the draw (aou_t1_env_cfg::set_feat()); +phases=0|1 the
// stress phases off or on over the profile's choice (aou_t1_stim_ctl). The
// order of precedence: profile, group override, +feat, the test's own
// settings, then every plusarg below.
// +addr_far_pct=N, +id_far_pct=N the share of seeds whose random traffic
// windows move to 2^39 or above and whose managers spread their random IDs
// over the 10-bit ID space (default 50 each, 100: every seed, 0: none);
// +fill_over_pct=N the share of filling S-port directions, each RP's reads
// and writes drawn apart, whose local manager may keep up to 8 requests past
// the port's limit (aou_t1_env_cfg; default 50, 100: all, 0: none). The knob
// draw uses fill_over_pct before configure() runs, so only the plusarg sets it.
// +remote_err_pct=N makes N percent (at least one) of the 4 KB pages of every
// RP's random-traffic window remote error pages, SLVERR or DECERR (default 0:
// none; aou_t1_env_cfg::add_remote_err_pages()).
// +T1_TXN=<n> transactions per RP and direction; +remote_bytes=N or
// N0,N1,.. the remote die's AXI data bytes (all RPs, or per RP); +active_phy=P
// the PHY the remote die uses in two-PHY builds (default: drawn per seed and test);
// +trdy_pct=N, +hole_pct=N, +burst_max=N the odds and lengths of the Adapter's
// pl_trdy policies on every PHY (ucie_fdi_cfg), over what the test sets; the
// policy itself is +fdi_trdy, with the L1 stall and cancel knobs of
// aou_t1_env_cfg::l1_plusargs().
// +remote_max_burst=2^n the remote die's splitter splits bursts past n beats
// (default 256); +remote_max_burst_rand=1 re-picks it whenever the remote is idle;
// +remote_wreq=awsize|upsize|dut_like how the remote die sizes its WriteReqs
// (aou_t1_remote_mgr_driver; default: drawn per seed);
// +l3_layout=dut|sparse|single|split|random how it lays messages into flits and
// +l3_credit=dut|hdr|grant|mixed|slow how it returns credit (aou_t1_layout_e,
// aou_t1_credit_e; default: drawn per seed), over what the test sets;
// +remote_rp_count=N the remote die's RP count, +remote_bytes its widths, both
// drawn per seed otherwise (+remote_wts=default|perf|stress|<matched>,<width>,
// <fewer>,<more>,<mixed>[,<merge>]: the weights of that draw;
// aou_t1_env_cfg::remote_wts), over the profile's choice and the test's;
// +remote_kind=matched|width|fewer|more|mixed the kind of remote die on every
// seed, the rest of the profile's draw left as it is, so coverage still counts
// the run under its profile (aou_t1_env_cfg::set_remote_kind());
// +feat_draw=0 leaves every DUT feature at its reset value instead of drawing
// it from the profile (aou_t1_env_cfg::draw_features());
// +redraw_pct=N draws the RP mapping, DEST_RP, splitter, aggregator and QoS
// arbitration again before N percent of the reactivations that follow a
// completed deactivation with nothing outstanding (default: the profile's share
// in the tests that set aou_t1_env_cfg::redraw_en, none in the others; 0: off);
// +rp_map_pct=N the share of seeds that enable the asymmetric RP mapping
// (default 50), +rp_map=<hex> the ASYMMETRIC_RP_PROC_CON value to program
// (aou_t1_env_cfg::rp_map); +rp_map_bad=<cycles> an invalid mapping for that
// many core cycles once per test while the DUT is DISABLED and idle, then
// corrected (2- and 3-RP builds only, fatal on others; an error when the test
// never gives it such a window; aou_t1_env_cfg::rp_map_bad);
// +sw_hold_on_deact=0 software keeps issuing requests after DEACTIVATE_START
// (MAS 7.3.5 broken on purpose); +l3_deact_ack_hold=N the remote die holds its
// DeactivateAck, and its own deactivation, for N received flits after the
// DUT's DeactivateReq, still granting request credit meanwhile (with both, a
// DUT that sends requests after its own DeactivateReq gets the credit to do so);
// +l3_ack_first=1 the remote die answers a DUT ActivateReq with its Ack before
// its own Req (the test's own setting wins where it has one);
// +l3_late_adv=0 the remote die stops request credits at its own DeactivateAck
// instead of advertising them until it is DISABLED (aou_l3_cfg::late_adv);
// +l3_late_adv_hold=N it holds N granules of each request class per RP back
// from every activation's advertisement and sends them behind its
// DeactivateReq, where they can cross the DUT's final DeactivateAck and reach
// a DUT already DISABLED (keep N below the remote die's RX depth);
// +v0p9draft holds the DUT to the expectations added after AoU v0.7.1, pegged
// to the v0.9 draft (aou_t1_env_cfg::v0p9draft; today AOU-R6, what may share an
// Activation message's flit in 4.4);
// +crd_usable=0 skips the end-of-test step of T1-C47 (aou_crd_usable_vseq):
// every credit granted to the DUT is credit it can use; +crd_usable_quiet=N
// its bound (aou_l3_cfg::cred_usable_quiet, default 400 counted cycles);
// +rx_fifo_slack=N messages aou_t1_rx_fifo_chk allows past an RX FIFO;
// +wdata_first_pct=N, +wdata_first_beats=N the share of the remote die's writes
// that send WriteData ahead of their WriteReq, and how much of it
// (aou_packer_policy; default 5% and 1 to the whole burst), over what the test sets;
// +act_share_pct=N the share of the remote die's Activation flits that carry the
// company 4.4 permits (aou_packer_policy::act_share_pct; default 50);
// +grant_spread_pct=N the share of the remote die's flits with credit to return
// that carry it in CrdtGrants over both halves (aou_packer_policy::
// grant_spread_pct; default: drawn per seed, aou_t1_env_cfg::draw_grant_spread);
// +wresp_batch=N, +wresp_batch_wait=C the remote die returns its WriteResps in
// batches of up to N (16-48), holding them at most C cycles
// (aou_packer_policy::wresp_batch; 0 turns it off; default: an eighth of the
// seeds), over what the test sets.
class aou_base_test extends ocah_test;
  `uvm_component_utils(aou_base_test)

  aou_t1_env     env;
  aou_t1_env_cfg cfg;
  string         vseq_type = "aou_base_test_seq";
  // The stimulus profile (aou_t1_profile.svh) a test draws its knobs from; a
  // test sets it in new(), +profile overrides it.
  string         profile = "default";
  int unsigned   num_txns = 100;
  // Minimum checked transactions per direction; 0 skips the check.
  int unsigned   min_l2r = 1;
  int unsigned   min_r2l = 1;

  function new(string name = "aou_base_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  // ocah_test hooks: every scenario pass starts on the T1 virtual sequencer
  // with the env handle set (the sequence's pre_body takes cfg from it).
  virtual function uvm_sequencer_base scenario_sequencer();
    return env.vseqr;
  endfunction

  virtual function void plumb_scenario_seq(ocah_sequence seq);
    aou_base_test_seq vseq;
    if (!$cast(vseq, seq))
      `uvm_fatal(get_type_name(), {"not an aou_base_test_seq: ", seq.get_type_name()})
    vseq.env = env;
    vseq.num_txns = num_txns;
  endfunction

  // The link comes up inside the virtual sequences (link_up()), so the
  // library's bring-up hook has nothing to do here.
  virtual task bring_up();
  endtask

  function void build_phase(uvm_phase phase);
    string rb;
    string v0p9draft;
    super.build_phase(phase);
    cfg = aou_t1_env_cfg::type_id::create("cfg");
    void'($value$plusargs("profile=%s", profile));
    cfg.set_profile(profile);
    // Fine-grained steering on top of the profile: knob groups from another
    // profile (+<group>_wts), then single features forced on or off (+feat).
    cfg.wts_plusargs();
    if ($value$plusargs("feat=%s", rb)) cfg.set_feat(rb);
    // The S-port fill past its limit (a share of the filling S-port
    // directions), drawn with the knobs.
    void'($value$plusargs("fill_over_pct=%d", cfg.fill_over_pct));
    cfg.randomize_knobs();
    void'($value$plusargs("T1_TXN=%d", num_txns));
    void'($value$plusargs("T1_VSEQ=%s", vseq_type));
    void'($value$plusargs("sw_drain=%d", cfg.sw_drain_before_deact));
    if ($value$plusargs("remote_rp_count=%d", cfg.remote_rp_count)) cfg.remote_count_draw = 1'b0;
    void'($value$plusargs("rp_map_pct=%d", cfg.rp_map_pct));
    void'($value$plusargs("feat_draw=%d", cfg.feat_draw));
    void'($value$plusargs("rp_map=%h", cfg.rp_map));
    void'($value$plusargs("rp_map_bad=%d", cfg.rp_map_bad));
    if (cfg.rp_map_bad != 0 && !(cfg.n_rp inside {2, 3}))
      `uvm_fatal(get_type_name(), $sformatf({"+rp_map_bad: only a 2- or 3-RP build has an ",
                                             "invalid lane select, this one has %0d RPs"},
                                            cfg.n_rp))
    void'($value$plusargs("rx_fifo_slack=%d", cfg.rx_fifo_slack));
    void'($value$plusargs("sysrst_on_linkdown=%d", cfg.sysrst_on_linkdown));
    void'($value$plusargs("sw_hold_on_deact=%d", cfg.sw_hold_on_deact));
    // +v0p9draft or +v0p9draft=0|1
    if ($value$plusargs("v0p9draft%s", v0p9draft)) cfg.v0p9draft = (v0p9draft != "=0");
    cfg.l3_cfg.v0p9draft = cfg.v0p9draft;
    `uvm_info(get_type_name(), cfg.v0p9draft ? "DUT rules: AoU v0.9 draft (+v0p9draft)" :
              "DUT rules: AoU v0.7.1 Activation placement", UVM_LOW)
    void'($value$plusargs("l3_deact_ack_hold=%d", cfg.l3_cfg.deact_ack_hold));
    void'($value$plusargs("l3_ack_first=%d", cfg.l3_cfg.ack_first));
    void'($value$plusargs("l3_late_adv=%d", cfg.l3_cfg.late_adv));
    void'($value$plusargs("l3_late_adv_hold=%d", cfg.l3_cfg.late_adv_hold));
    void'($value$plusargs("crd_usable=%d", cfg.l3_cfg.chk_cred_usable));
    void'($value$plusargs("crd_usable_quiet=%d", cfg.l3_cfg.cred_usable_quiet));
    if ($value$plusargs("remote_bytes=%s", rb)) cfg.set_remote_bytes(rb);
    void'($value$plusargs("remote_max_burst_rand=%d", cfg.remote_max_burst_rand));
    if ($value$plusargs("remote_wreq=%s", rb)) begin
      case (rb)
        "awsize":   cfg.remote_wreq = AOU_RWREQ_AWSIZE;
        "upsize":   cfg.remote_wreq = AOU_RWREQ_UPSIZE;
        "dut_like": cfg.remote_wreq = AOU_RWREQ_DUT_LIKE;
        default:
          `uvm_fatal(get_type_name(), {"+remote_wreq: awsize, upsize or dut_like, not ", rb})
      endcase
      // expected_fail.yaml scopes entries to a mode with when_re on this line.
      `uvm_info(get_type_name(), {"remote_wreq=", rb}, UVM_LOW)
    end
    if ($value$plusargs("remote_max_burst=%d", cfg.remote_max_burst) &&
        !(cfg.remote_max_burst inside {1, 2, 4, 8, 16, 32, 64, 128, 256}))
      `uvm_fatal(get_type_name(), $sformatf("+remote_max_burst=%0d is not 2^n up to 256",
                                            cfg.remote_max_burst))
    cfg.l1_plusargs();
    if (AOU_T1_N_PHY > 1) begin
      // Drawn from a stream of its own, which hashes in the scenario's name and the
      // build: the simulator's first draw here gives the same PHY for every test
      // at a given seed, and PHY 0 for the small seeds a regression runs.
      aou_t1_draw d = new("active_phy");
      cfg.lsm_cfg.active_phy = d.below(AOU_T1_N_PHY);
      void'($value$plusargs("active_phy=%d", cfg.lsm_cfg.active_phy));
    end
    configure();
    // Address and ID breadth (shares of seeds) and the remote error pages,
    // drawn in the env's build; the plusargs win over the test's configure().
    void'($value$plusargs("addr_far_pct=%d", cfg.addr_far_pct));
    void'($value$plusargs("id_far_pct=%d", cfg.id_far_pct));
    void'($value$plusargs("remote_err_pct=%d", cfg.remote_err_pct));
    // The redraw of the static configuration before a reactivation; the
    // plusarg wins over the test's choice and the profile's share.
    if ($value$plusargs("redraw_pct=%d", cfg.prof.feat.redraw_pct))
      cfg.redraw_en = cfg.prof.feat.redraw_pct != 0;
    // The remote die's weights; the plusarg wins over the test's configure().
    if ($value$plusargs("remote_wts=%s", rb)) cfg.set_remote_wts(rb);
    if ($value$plusargs("remote_kind=%s", rb)) cfg.set_remote_kind(rb);
    if ($value$plusargs("phases=%s", rb)) cfg.phases_en = (rb != "0");
    link_style_plusargs();
    void'($value$plusargs("wdata_first_pct=%d", cfg.l3_cfg.pol.wdata_first_pct));
    void'($value$plusargs("wdata_first_beats=%d", cfg.l3_cfg.pol.wdata_first_beats));
    void'($value$plusargs("act_share_pct=%d", cfg.l3_cfg.pol.act_share_pct));
    void'($value$plusargs("grant_spread_pct=%d", cfg.l3_cfg.pol.grant_spread_pct));
    void'($value$plusargs("l3_bulk_last=%d", cfg.l3_cfg.pol.bulk_last));
    void'($value$plusargs("l3_data_alt=%d", cfg.l3_cfg.pol.data_alternate));
    void'($value$plusargs("wresp_batch=%d", cfg.l3_cfg.pol.wresp_batch));
    void'($value$plusargs("wresp_batch_wait=%d", cfg.l3_cfg.pol.wresp_batch_wait));
    `uvm_info(get_type_name(), $sformatf({"remote wdata_first=%0d%% beats=%0d act_share=%0d%% ",
                                          "bulk_last=%0d data_alt=%0d wresp_batch=%0d/%0d cycles"},
                                         cfg.l3_cfg.pol.wdata_first_pct,
                                         cfg.l3_cfg.pol.wdata_first_beats,
                                         cfg.l3_cfg.pol.act_share_pct,
                                         cfg.l3_cfg.pol.bulk_last,
                                         cfg.l3_cfg.pol.data_alternate,
                                         cfg.l3_cfg.pol.wresp_batch,
                                         cfg.l3_cfg.pol.wresp_batch_wait), UVM_LOW)
    // The order is drawn per run unless the test or the plusarg set it
    // (aou_t1_env_cfg::randomize_knobs); the plusarg named here repeats it.
    `uvm_info(get_type_name(), cfg.l3_cfg.pol.data_alternate ?
              "remote die sends WriteData and ReadData in turn (+l3_data_alt=1)" :
              "remote die sends WriteData and ReadData oldest first (+l3_data_alt=0)", UVM_LOW)
    trdy_knobs();
    if ($value$plusargs("user_mode=%s", rb))
      `uvm_fatal(get_type_name(), {"+user_mode is no longer an option: every W and R beat has a ",
                                   "USER value of its own"})
    env = aou_t1_env::type_id::create("env", this);
    env.cfg = cfg;
    uvm_top.set_timeout(20ms, 1);
  endfunction

  // +l3_layout and +l3_credit: the remote die's flit layout and credit return.
  function void link_style_plusargs();
    string s;
    if ($value$plusargs("l3_layout=%s", s)) begin
      case (s)
        "dut":    cfg.draw_layout(AOU_T1_LAYOUT_DUT);
        "sparse": cfg.draw_layout(AOU_T1_LAYOUT_SPARSE);
        "single": cfg.draw_layout(AOU_T1_LAYOUT_SINGLE);
        "split":  cfg.draw_layout(AOU_T1_LAYOUT_SPLIT);
        "random": cfg.draw_layout(AOU_T1_LAYOUT_RANDOM);
        default: `uvm_fatal(get_type_name(), {"+l3_layout: dut, sparse, single, split or random, ",
                                              "not ", s})
      endcase
    end
    if ($value$plusargs("l3_credit=%s", s)) begin
      case (s)
        "dut":   cfg.draw_credit(AOU_T1_CREDIT_DUT);
        "hdr":   cfg.draw_credit(AOU_T1_CREDIT_HDR);
        "grant": cfg.draw_credit(AOU_T1_CREDIT_GRANT);
        "mixed": cfg.draw_credit(AOU_T1_CREDIT_MIXED);
        "slow":  cfg.draw_credit(AOU_T1_CREDIT_SLOW);
        default: `uvm_fatal(get_type_name(), {"+l3_credit: dut, hdr, grant, mixed or slow, not ",
                                              s})
      endcase
    end
  endfunction

  // Hook for tests: change cfg here.
  virtual function void configure();
  endfunction

  function void trdy_knobs();
    int unsigned v;
    foreach (cfg.fdi_cfg[p]) begin
      if ($value$plusargs("trdy_pct=%d", v)) cfg.fdi_cfg[p].trdy_pct = v;
      if ($value$plusargs("hole_pct=%d", v)) cfg.fdi_cfg[p].hole_pct = v;
      if ($value$plusargs("burst_max=%d", v)) cfg.fdi_cfg[p].burst_max = v;
    end
  endfunction

  // The test's traffic, before the closing steps of run_phase: vseq_type by
  // default; a test that runs something else overrides this, not run_phase.
  virtual task run_body();
    uvm_object obj;
    aou_base_test_seq vseq;
    obj = uvm_factory::get().create_object_by_name(vseq_type, get_full_name(), "vseq");
    if (!$cast(vseq, obj)) `uvm_fatal(get_type_name(), {"not an aou_base_test_seq: ", vseq_type})
    `uvm_info(get_type_name(), {"running ", vseq_type}, UVM_LOW)
    start_seq(vseq);
  endtask

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    run_body();
    check_rp_map_bad();
    repeat (100) @(env.lsm_vif.mon_cb);
    check_cred_usable();
    check_cred_return();
    // Last: the closing credit step's writes may meet remote error pages too.
    read_early_capture();
    phase.drop_objection(this);
  endtask

  // +rp_map_bad asks for an invalid lane select once per test; a test that
  // never had the DUT DISABLED with no S-port transaction outstanding never
  // wrote it, so nothing was checked.
  function void check_rp_map_bad();
    if (cfg.rp_map_bad != 0 && !env.rp_map_bad_done)
      `uvm_error(get_type_name(), {"+rp_map_bad: the test never had the DUT DISABLED with no ",
                                   "S-port transaction outstanding, so no invalid mapping was ",
                                   "written"})
  endfunction

  // T1-C47 (every credit granted to the DUT is usable): the closing step that
  // offers the DUT more work than its credit with the remote die's returns
  // held, one class at a time (aou_crd_usable_vseq; skipped where it can't
  // judge, e.g. a test that ends with the link down).
  task check_cred_usable();
    aou_crd_usable_vseq s = aou_crd_usable_vseq::type_id::create("crd_usable");
    s.env = env;
    s.start(env.vseqr);
  endtask

  // In every test, when the early response checker has predicted a remote
  // error of a write answered early that no clear has followed (random
  // traffic with +remote_err_pct, say, never clears), software reads every
  // RP's WRITE_EARLY_RESPONSE_RPn once, so the checker judges the captured ID
  // and type on each RP, the ones without an error included (FEAT-R07). A
  // read changes nothing. It first waits, bounded, until every pending error
  // is older than +early_err_slack, so a DUT that never reports an error
  // predicted just before the end still fails the read. Skipped with either
  // reset asserted or APB held by the test.
  task read_early_capture();
    if (env.early == null || !env.early.capture_pending()) return;
    if (!env.rst.released() || (cfg.apb_cfg != null && cfg.apb_cfg.hold)) return;
    env.early.wait_not_young();
    if (!env.rst.released()) return;
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      aou_dp_rd_seq s = aou_dp_rd_seq::type_id::create("s");
      uvm_reg rg = env.regs.model.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
      s.rm = env.regs.model;
      s.apb_sqr = env.vseqr.apb_sqr;
      s.f = rg.get_field_by_name("write_resp_err");
      s.start(null);
    end
  endtask

  // AOU-R31 (credits are sent in ENABLED): with nothing outstanding anywhere,
  // every credit the DUT advertised must come back, and (T1-C40) it must have
  // advertised all its RX FIFO allows; both get cred_return_cycles.
  task check_cred_return();
    string why;
    int unsigned n = 0;
    aou_l3_model m = env.l3.model;
    if (!m.cred_return_ready() || env.outstanding(why) != 0) return;
    while (n < cfg.l3_cfg.cred_return_cycles &&
           (m.crd.tx_short(why) != 0 || m.adv_short() != 0)) begin
      @(env.lsm_vif.mon_cb);
      n++;
    end
    m.check_cred_return(n);
  endtask

  // A fatal (usually the phase time-out) prints where traffic stands.
  function void pre_abort();
    string why;
    void'(env.outstanding(why));
    `uvm_info(get_type_name(), $sformatf({"abort: outstanding:%s; sb l2r %0d/%0d r2l %0d/%0d; ",
              "l3 %s tx %0d flits rx %0d flits; rmgr %0d; remote wr/rd %0d/%0d; s_mgr0 mon ",
              "wr/rd %0d/%0d; m_sub0 mon wr/rd %0d/%0d"}, why, env.sb.n_l2r_wr, env.sb.n_l2r_rd,
              env.sb.n_r2l_wr, env.sb.n_r2l_rd, env.l3.model.lnk.state.name(),
              env.l3.model.tx_flits, env.l3.model.rx_flits, env.rmgr.outstanding(),
              env.remote.n_wr, env.remote.n_rd, env.s_mgr[0].mon.n_wr, env.s_mgr[0].mon.n_rd,
              env.m_sub[0].mon.n_wr, env.m_sub[0].mon.n_rd), UVM_NONE)
    env.l3.report_phase(null);
  endfunction

  function void check_phase(uvm_phase phase);
    string why;
    super.check_phase(phase);
    aou_rule_log::check("T1-T01", "aou_base_test");
    if (env.outstanding(why) != 0) begin
      aou_rule_log::fire("T1-T01", "aou_base_test");
      `uvm_error(get_type_name(), {"T1-T01: not drained:", why})
    end
    if (!cfg.sb_en) return;
    if (min_l2r != 0) aou_rule_log::check("T1-T02", "aou_base_test");
    if (env.sb.n_l2r_wr + env.sb.n_l2r_rd < min_l2r) begin
      aou_rule_log::fire("T1-T02", "aou_base_test");
      `uvm_error(get_type_name(), $sformatf("T1-T02: scoreboard checked %0d local->remote txns",
                                            env.sb.n_l2r_wr + env.sb.n_l2r_rd))
    end
    if (min_r2l != 0) aou_rule_log::check("T1-T03", "aou_base_test");
    if (env.sb.n_r2l_wr + env.sb.n_r2l_rd < min_r2l) begin
      aou_rule_log::fire("T1-T03", "aou_base_test");
      `uvm_error(get_type_name(), $sformatf("T1-T03: scoreboard checked %0d remote->local txns",
                                            env.sb.n_r2l_wr + env.sb.n_r2l_rd))
    end
  endfunction

  // The rule ledgers (checkers/aou_rule_log.svh and the UCIe FDI model's) for
  // scripts/rule_inventory.py.
  function void report_phase(uvm_phase phase);
    string q[$];
    super.report_phase(phase);
    aou_rule_log::lines(q);
    foreach (q[i]) `uvm_info(get_type_name(), q[i], UVM_NONE)
    // The UCIe FDI model keeps its own ledger.
    ucie_fdi_pkg::ucie_rule_log::lines(q);
    foreach (q[i]) `uvm_info(get_type_name(), q[i], UVM_NONE)
  endfunction
endclass
