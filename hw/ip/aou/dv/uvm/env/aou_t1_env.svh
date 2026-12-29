// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// T1 environment (docs/AOU_TB_ARCH.adoc, "Test layer API"). Local side: an AXI
// manager on every S port and a subordinate on every M port, all answering
// from one local memory; the APB agent with the register model. Remote side:
// L1 per PHY and L2 at FDI, L3 between L1 and the remote AXI side (the L4a
// adapter over aou_remote_axi_model for DUT requests, aou_t1_remote_mgr for
// remote-originated traffic). The scoreboard checks bytes in both directions;
// the status watcher, AOU_FDI_CHECKER adapter and expectation registry judge
// the rest.
class aou_t1_env extends uvm_env;
  `uvm_component_utils(aou_t1_env)

  aou_t1_env_cfg       cfg;
  aou_axi_mgr_agent    s_mgr[];
  aou_axi_sub_agent    m_sub[];
  ucie_fdi_agent        fdi[AOU_T1_N_PHY];
  ucie_lsm_agent        lsm;
  aou_fdi_layer         fdi_layer;
  aou_l3_agent         l3;
  aou_remote_axi_model remote;
  aou_t1_l4a_adapter   l4a;
  aou_t1_remote_mgr    rmgr;
  aou_t1_flit_bridge   bridge;
  aou_apb_agent        apb;
  aou_t1_reg_env       regs;
  aou_t1_reset_agent   rst;
  aou_scoreboard       sb;
  aou_t1_status        status;
  aou_t1_sw_isr        sw_isr;
  aou_t1_axi4pc_ctl    axi4pc;
  aou_t1_mo_chk        mo_chk;
  aou_t1_sw_reset_chk  sw_rst_chk;
  aou_t1_lp_cfg_chk    lp_cfg_chk;
  aou_t1_dest_rp_lock_chk dest_lock_chk;
  aou_t1_force_deact_chk force_chk;
  aou_t1_dbg_fifo_chk  dbg_chk;
  aou_t1_rp_map_chk    rp_map;
  aou_t1_crd_flow_chk  crd_chk;
  aou_t1_crd_rr_chk    crd_rr;
  aou_t1_crd_block_chk crd_blk;
  aou_t1_wr_order_chk  wr_order;
  aou_t1_early_tbl_chk early_tbl;
  aou_t1_mshape_chk    mshape;    // splitter and aggregator shapes at the M ports
  aou_t1_wprog_chk     wprog;     // W progress at the M ports
  aou_dest_rp_chk      dest_chk;
  aou_mrp_chk          mrp;       // per-RP accounting; windows for aou_mrp_vseq
  aou_dw_chk           dw;        // narrow ReadData replication
  aou_early_bresp_chk  early;     // only when some RP's early response is on or set by the test
  aou_t1_wdt_chk       wdt_chk;
  aou_t1_irq_chk       irq_chk;
  aou_t1_tr_done_chk   tr_chk;
  aou_t1_attr_chk      attr_chk;
  aou_t1_xfer_cov      xfer_cov;
  aou_t1_rx_fifo_chk   rx_fifo_chk;
  aou_t1_tx_drain_chk  tx_drain;
  aou_t1_tx_lane_cov   tx_lane_cov;
  aou_fdi_chk_adapter  fdi_chk;
  aou_t1_expect        expects;   // "expect" is an SV keyword
  aou_t1_vseqr         vseqr;
  aou_t1_l1_pump_seq   pump;
  aou_t1_stim_ctl      stim;      // the profile's log line, its coverage and stress phases

  virtual ucie_fdi_lsm_if lsm_vif;
  virtual aou_bringup_if  brg_vif;
  int unsigned            n_core_resets;   // reset_flush() calls that reset the core
  // Progress for the traffic watchdog (aou_base_test_seq::stalled()), per core
  // cycle (watch_progress()): n_prog counts cycles that moved something, n_idle
  // cycles that moved nothing while the bench held nothing back.
  int unsigned            n_prog;
  int unsigned            n_idle;
  // +rp_map_bad: the invalid mapping was written (aou_base_test_seq::
  // program_bad_rp_map()), once per test whatever sequences run; aou_base_test
  // reports a test that ends without it.
  bit                     rp_map_bad_done;

  // env.cg_phy, once per test for each PHY that carried flits both ways: the
  // build's PHY count, which PHY and its FDI beat bytes (aou_t1_env_fc_bins.svh).
  // On a two-PHY build it shows each PHY's data path was used (plan 18.4, 18.5).
  protected int cv_nphy;
  protected int cv_phy;
  protected int cv_bytes;
  covergroup cg_phy;
    cp_nphy: coverpoint cv_nphy {
      `AOU_T1_PHY_FC_NPHY(AOU_FC_CG)
    }
    cp_phy: coverpoint cv_phy {
      `AOU_T1_PHY_FC_PHY(AOU_FC_CG)
    }
    cp_bytes: coverpoint cv_bytes {
      `AOU_T1_PHY_FC_BYTES(AOU_FC_CG)
    }
    x_phy: cross cp_nphy, cp_phy, cp_bytes;
  endgroup
  aou_fc_group fc_phy;

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    cg_phy = new();
    db = aou_fc_db::get();
    fc_phy = db.group("env.cg_phy", fresh);
    if (fresh) begin
      p = fc_phy.cp("cp_nphy"); `AOU_T1_PHY_FC_NPHY(AOU_FC_REG)
      p = fc_phy.cp("cp_phy"); `AOU_T1_PHY_FC_PHY(AOU_FC_REG)
      p = fc_phy.cp("cp_bytes"); `AOU_T1_PHY_FC_BYTES(AOU_FC_REG)
      p = fc_phy.add_cross("x_phy", "cp_nphy cp_phy cp_bytes");
      `AOU_T1_PHY_FC_X_PHY(AOU_FC_REG)
      fc_phy.plan("18.4", "x_phy", "two,phy0,b32");
      fc_phy.plan("18.4", "x_phy", "two,phy1,b64");
      fc_phy.plan("18.5", "x_phy", "two,phy0,b64");
      fc_phy.plan("18.5", "x_phy", "two,phy1,b128");
    end
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (cfg == null && !uvm_config_db #(aou_t1_env_cfg)::get(this, "", "cfg", cfg))
      cfg = aou_t1_env_cfg::type_id::create("cfg");
    cfg.finalize();
    `uvm_info(get_type_name(), cfg.convert2string(), UVM_LOW)
    if (!uvm_config_db #(virtual ucie_fdi_lsm_if)::get(this, "", "fdi_lsm", lsm_vif))
      `uvm_fatal(get_type_name(), "no fdi_lsm in config_db")
    if (!uvm_config_db #(virtual aou_bringup_if)::get(this, "", "aou_bringup", brg_vif))
      `uvm_fatal(get_type_name(), "no aou_bringup in config_db")

    expects = aou_t1_expect::type_id::create("expects", this);
    rst = aou_t1_reset_agent::type_id::create("rst", this);
    rst.apb_cfg = cfg.apb_cfg;

    s_mgr = new[cfg.n_rp];
    m_sub = new[cfg.n_rp];
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      s_mgr[r] = aou_axi_mgr_agent::type_id::create($sformatf("s_mgr%0d", r), this);
      s_mgr[r].cfg = cfg.s_mgr_cfg[r];
      m_sub[r] = aou_axi_sub_agent::type_id::create($sformatf("m_sub%0d", r), this);
      m_sub[r].cfg = cfg.m_sub_cfg[r];
    end

    foreach (fdi[p]) begin
      fdi[p] = ucie_fdi_agent::type_id::create($sformatf("fdi%0d", p), this);
      fdi[p].cfg = cfg.fdi_cfg[p];
    end
    lsm = ucie_lsm_agent::type_id::create("lsm", this);
    lsm.cfg = cfg.lsm_cfg;
    foreach (fdi[p]) lsm.phy.push_back(fdi[p]);
    fdi_layer = aou_fdi_layer::type_id::create("fdi_layer", this);

    remote = aou_remote_axi_model::type_id::create("remote", this);
    remote.cfg = cfg.remote_cfg;
    l4a = aou_t1_l4a_adapter::type_id::create("l4a");
    l4a.remote = remote;
    l4a.cfg = cfg;
    cfg.l3_cfg.l4a = l4a;
    l3 = aou_l3_agent::type_id::create("l3", this);
    l3.cfg = cfg.l3_cfg;
    rmgr = aou_t1_remote_mgr::type_id::create("rmgr", this);
    rmgr.cfg = cfg.r_mgr_cfg;
    rmgr.l3 = l3;
    bridge = aou_t1_flit_bridge::type_id::create("bridge", this);

    regs = aou_t1_reg_env::type_id::create("regs", this);
    regs.apb_cfg = cfg.apb_cfg;

    sb = aou_scoreboard::type_id::create("sb", this);
    status = aou_t1_status::type_id::create("status", this);
    status.checks_en = cfg.status_en;
    sw_isr = aou_t1_sw_isr::type_id::create("sw_isr", this);
    sw_isr.enable = cfg.sw_isr_en;
    sw_isr.hold_on_deact = cfg.sw_hold_on_deact;
    sw_isr.drain_before_deact = cfg.sw_drain_before_deact;
    sw_isr.n_rp = cfg.n_rp;
    axi4pc = aou_t1_axi4pc_ctl::type_id::create("axi4pc", this);
    mo_chk = aou_t1_mo_chk::type_id::create("mo_chk", this);
    sw_rst_chk = aou_t1_sw_reset_chk::type_id::create("sw_rst_chk", this);
    lp_cfg_chk = aou_t1_lp_cfg_chk::type_id::create("lp_cfg_chk", this);
    dest_lock_chk = aou_t1_dest_rp_lock_chk::type_id::create("dest_lock_chk", this);
    dest_lock_chk.n_rp = cfg.n_rp;
    force_chk = aou_t1_force_deact_chk::type_id::create("force_chk", this);
    dbg_chk = aou_t1_dbg_fifo_chk::type_id::create("dbg_chk", this);
    dbg_chk.cfg = cfg;
    rp_map = aou_t1_rp_map_chk::type_id::create("rp_map", this);
    rp_map.n_rp = cfg.n_rp;
    rp_map.peer_rp = cfg.l3_cfg.rp_count;
    for (int unsigned r = 0; r < cfg.n_rp && r < 4; r++) rp_map.rp_bytes[r] = cfg.rp_bytes[r];
    foreach (rp_map.rem_bytes[r]) rp_map.rem_bytes[r] = cfg.remote_bytes_of(r);
    crd_chk = aou_t1_crd_flow_chk::type_id::create("crd_chk", this);
    crd_chk.cfg = cfg;
    crd_rr = aou_t1_crd_rr_chk::type_id::create("crd_rr", this);
    crd_rr.n_rp = cfg.n_rp;
    crd_blk = aou_t1_crd_block_chk::type_id::create("crd_blk", this);
    crd_blk.cfg = cfg;
    wr_order = aou_t1_wr_order_chk::type_id::create("wr_order", this);
    tx_drain = aou_t1_tx_drain_chk::type_id::create("tx_drain", this);
    tx_lane_cov = aou_t1_tx_lane_cov::type_id::create("tx_lane_cov", this);
    early_tbl = aou_t1_early_tbl_chk::type_id::create("early_tbl", this);
    early_tbl.cfg = cfg;
    wdt_chk = aou_t1_wdt_chk::type_id::create("wdt_chk", this);
    // The feature checkers judge every test that reaches the feature; each
    // reads the register mirror for the RP's setting.
    mshape = aou_t1_mshape_chk::type_id::create("mshape", this);
    mshape.n_rp = cfg.n_rp;
    for (int unsigned r = 0; r < cfg.n_rp && r < 4; r++) mshape.rp_bytes[r] = cfg.rp_bytes[r];
    wprog = aou_t1_wprog_chk::type_id::create("wprog", this);
    dest_chk = aou_dest_rp_chk::type_id::create("dest_chk", this);
    dest_chk.local_rp_count = cfg.n_rp;
    mrp = aou_mrp_chk::type_id::create("mrp", this);
    dw = aou_dw_chk::type_id::create("dw", this);
    dw.n_rp = cfg.n_rp;
    for (int unsigned r = 0; r < cfg.n_rp && r < 4; r++) begin
      dw.rp_bytes[r] = cfg.rp_bytes[r];
      dw.remote_bytes[r] = cfg.remote_bytes_of(r);
    end
    // The early-response checker pairs each write with the remote die's
    // execution of its whole WriteReq, which the L4a adapter reports however
    // it splits the request (+remote_max_burst).
    if (cfg.early_used()) begin
      early = aou_early_bresp_chk::type_id::create("early", this);
      early.n_rp = cfg.n_rp;
      // The DUT holds no later overlapping access behind a write it answered
      // early (MAS 3.7); the local managers keep its page until it has landed,
      // as an integrator who enables early response must.
      early.landing = new();
      foreach (cfg.s_mgr_cfg[r]) cfg.s_mgr_cfg[r].landing = early.landing;
    end
    irq_chk = aou_t1_irq_chk::type_id::create("irq_chk", this);
    irq_chk.n_rp = cfg.n_rp;
    tr_chk = aou_t1_tr_done_chk::type_id::create("tr_chk", this);
    tr_chk.n_rp = cfg.n_rp;
    xfer_cov = aou_t1_xfer_cov::type_id::create("xfer_cov", this);
    if (cfg.attr_chk_en) begin
      attr_chk = aou_t1_attr_chk::type_id::create("attr_chk", this);
      attr_chk.cov = xfer_cov;
      attr_chk.l3_cfg = cfg.l3_cfg;
    end
    if (cfg.rx_fifo_chk_en) begin
      rx_fifo_chk = aou_t1_rx_fifo_chk::type_id::create("rx_fifo_chk", this);
      rx_fifo_chk.slack = cfg.rx_fifo_slack;
    end
    if (cfg.fdi_chk_en) begin
      fdi_chk = aou_fdi_chk_adapter::type_id::create("fdi_chk", this);
      fdi_chk.chk = cfg.l3_cfg.chk;
    end
    vseqr = aou_t1_vseqr::type_id::create("vseqr", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    foreach (fdi[p]) begin
      fdi[p].mon.ap_tx.connect(bridge.l1_imp);
    end
    fdi_layer.attach(lsm);
    bridge.ap.connect(l3.rx_flit_imp);
    fdi[cfg.lsm_cfg.active_phy].mon.ap_rx.connect(bridge.dlv_imp);
    bridge.model = l3.model;
    bridge.bpf = cfg.fdi_cfg[cfg.lsm_cfg.active_phy].bpf();
    l3.model.dlv_en = 1'b1;
    l3.ap_rx_msg.connect(rmgr.rx_imp);
    foreach (rmgr.drv[r]) begin
      rmgr.drv[r].clk_vif = s_mgr[0].cfg.vif;
      rmgr.drv[r].wreq_mode = cfg.remote_wreq;
      rmgr.drv[r].cov = xfer_cov;
    end
    apb = regs.apb;

    if (cfg.sb_en) begin
      foreach (s_mgr[r]) s_mgr[r].ap.connect(sb.local_mgr_imp);
      foreach (m_sub[r]) m_sub[r].ap.connect(sb.local_sub_imp);
      rmgr.ap.connect(sb.remote_imp);
    end
    sb.remote_mem = cfg.remote_cfg.mem;
    sb.local_mem = cfg.local_mem;

    vseqr.env = this;
    vseqr.s_mgr_sqr = new[cfg.n_rp];
    vseqr.r_mgr_sqr = new[cfg.n_rp];
    foreach (s_mgr[r]) vseqr.s_mgr_sqr[r] = s_mgr[r].sqr;
    foreach (rmgr.sqr[r]) vseqr.r_mgr_sqr[r] = rmgr.sqr[r];
    foreach (fdi[p]) vseqr.fdi_sqr[p] = fdi[p].sqr;
    vseqr.lsm_sqr = lsm.sqr;
    vseqr.l3_sqr = l3.sqr;
    vseqr.apb_sqr = regs.apb.sqr;
    vseqr.regs = regs.model;
    foreach (m_sub[r]) m_sub[r].ap.connect(dbg_chk.mport_imp);
    foreach (m_sub[r]) if (m_sub[r].drv != null) m_sub[r].drv.unjudged_sink = sb;
    rmgr.ap.connect(dbg_chk.remote_imp);
    rmgr.req_ap.connect(dbg_chk.remote_req_imp);
    dbg_chk.rm = regs.model;
    dbg_chk.clk_vif = m_sub[0].cfg.vif;
    l3.ap_rx_msg.connect(rp_map.dut_msg_imp);
    l3.ap_tx_msg.connect(rp_map.rem_msg_imp);
    rp_map.rm = regs.model;
    rp_map.model = l3.model;
    rp_map.s_vif = new[cfg.n_rp];
    foreach (s_mgr[r]) rp_map.s_vif[r] = s_mgr[r].cfg.vif;
    rp_map.apb_vif = apb.cfg.vif;
    crd_chk.rp_map = rp_map;
    early_tbl.rp_map = rp_map;
    tr_chk.rp_map = rp_map;
    if (attr_chk != null) begin
      attr_chk.rp_map = rp_map;
      attr_chk.mshape = mshape;
    end
    l3.ap_rx_msg.connect(crd_chk.rx_msg_imp);
    crd_chk.model = l3.model;
    crd_chk.rm = regs.model;
    crd_chk.lsm_vif = lsm_vif;
    crd_chk.s_vif = new[cfg.n_rp];
    crd_chk.m_vif = new[cfg.n_rp];
    foreach (s_mgr[r]) crd_chk.s_vif[r] = s_mgr[r].cfg.vif;
    foreach (m_sub[r]) crd_chk.m_vif[r] = m_sub[r].cfg.vif;
    foreach (fdi[p]) crd_chk.mb_vif[p] = fdi[p].vif;
    l3.ap_rx_msg.connect(crd_blk.rx_msg_imp);
    apb.mon.ap.connect(crd_blk.apb_imp);
    apb.mon.ap_setup.connect(crd_blk.apb_setup_imp);
    crd_blk.rm = regs.model;
    crd_chk.blk = crd_blk;
    crd_chk.fdi_mon = fdi[cfg.lsm_cfg.active_phy].mon;
    l3.ap_rx_msg.connect(wr_order.rx_msg_imp);
    wr_order.model = l3.model;
    // After l3's own subscription, so the model has taken the header's credit.
    bridge.ap.connect(crd_rr.dut_flit_imp);
    crd_rr.crd = l3.model.crd;
    crd_rr.clk_vif = s_mgr[0].cfg.vif;
    l3.ap_tx_msg.connect(early_tbl.rem_msg_imp);
    l3.ap_rx_msg.connect(early_tbl.dut_msg_imp);
    early_tbl.rm = regs.model;
    // A read that overlaps a write answered early and not yet landed is not
    // data-checked (the scoreboard's early response rule).
    sb.rd_filter = early_tbl;
    early_tbl.sb = sb;
    wdt_chk.rm = regs.model;
    wdt_chk.rp_map = rp_map;
    irq_chk.rm = regs.model;
    tr_chk.rm = regs.model;
    tr_chk.wdt = wdt_chk;
    tr_chk.crd = crd_chk;
    tr_chk.rmgr = rmgr;
    tr_chk.model = l3.model;
    tr_chk.status = status;
    tr_chk.s_vif = new[cfg.n_rp];
    tr_chk.m_vif = new[cfg.n_rp];
    foreach (s_mgr[r]) tr_chk.s_vif[r] = s_mgr[r].cfg.vif;
    foreach (m_sub[r]) tr_chk.m_vif[r] = m_sub[r].cfg.vif;
    l3.ap_tx_msg.connect(tr_chk.rem_msg_imp);
    l3.ap_rx_msg.connect(tr_chk.dut_msg_imp);
    early_tbl.vif = new[cfg.n_rp];
    foreach (s_mgr[r]) early_tbl.vif[r] = s_mgr[r].cfg.vif;
    crd_chk.early = early_tbl;
    crd_chk.mshape = mshape;
    l3.ap_tx_msg.connect(mshape.rem_msg_imp);
    foreach (m_sub[r]) m_sub[r].ap.connect(mshape.mport_imp);
    mshape.rm = regs.model;
    mshape.dbg = dbg_chk;
    wprog.vif = new[cfg.n_rp];
    foreach (m_sub[r]) wprog.vif[r] = m_sub[r].cfg.vif;
    wprog.brg_vif = brg_vif;
    wprog.model = l3.model;
    wprog.mshape = mshape;
    l3.ap_tx_msg.connect(wprog.rem_msg_imp);
    l3.ap_rx_msg.connect(dest_chk.dut_fifo.analysis_export);
    l3.ap_tx_msg.connect(dest_chk.tb_fifo.analysis_export);
    dest_chk.rp_map = rp_map;
    foreach (s_mgr[r]) s_mgr[r].ap.connect(mrp.loc_fifo.analysis_export);
    rmgr.ap.connect(mrp.rem_fifo.analysis_export);
    l3.ap_rx_msg.connect(mrp.dut_fifo.analysis_export);
    mrp.rp_map = rp_map;
    mrp.l3_cfg = cfg.l3_cfg;
    foreach (s_mgr[r]) s_mgr[r].ap.connect(dw.loc_fifo.analysis_export);
    foreach (m_sub[r]) m_sub[r].ap.connect(dw.sub_fifo.analysis_export);
    l3.ap_rx_msg.connect(dw.dut_fifo.analysis_export);
    l3.ap_tx_msg.connect(dw.tb_fifo.analysis_export);
    if (early != null) begin
      foreach (s_mgr[r]) s_mgr[r].ap.connect(early.s_fifo.analysis_export);
      l3.ap_tx_msg.connect(early.rsp_imp);
      l4a.early = early;
      early.rp_map = rp_map;
      // Whether a write may be answered early, by the setting it was accepted
      // under (aou_early_bresp_chk::may_be_early()), and whether it took an
      // early-table entry (en_applied()). Without this checker they treat no
      // write as answered early, and aou_t1_early_tbl_chk stops the test at
      // the first AW accepted with EARLY_BRESP_EN set.
      rp_map.early = early;
      if (attr_chk != null) attr_chk.early = early;
      early_tbl.bresp = early;
      early.rm = regs.model;
      early.mb_vif = fdi[cfg.lsm_cfg.active_phy].vif;
      // Writes answered early may be lost by a core reset (MAS 7.3.6): the
      // checker's pairings tell the scoreboard which have landed.
      early.sb = sb;
      sb.track_landing = 1'b1;
      // A remote error of a write answered early is reported by interrupt,
      // not on B (MAS 3.7.3): the checker tells the scoreboard and the
      // interrupt watcher which writes and rises that explains.
      sb.early = early;
      status.early = early;
    end
    if (fdi_chk != null) fdi_chk.l3_cfg = cfg.l3_cfg;
    lsm.mon.add_observer(axi4pc);
    axi4pc.m_drv = new[cfg.n_rp];
    foreach (m_sub[r]) axi4pc.m_drv[r] = m_sub[r].drv;
    mo_chk.vif = new[cfg.n_rp];
    foreach (m_sub[r]) mo_chk.vif[r] = m_sub[r].cfg.vif;
    l3.ap_tx_msg.connect(mo_chk.rem_msg_imp);
    l3.ap_rx_msg.connect(mo_chk.dut_msg_imp);
    mo_chk.l3_cfg = cfg.l3_cfg;
    xfer_cov.rm = regs.model;
    xfer_cov.mshape = mshape;
    xfer_cov.s_vif = new[cfg.n_rp];
    xfer_cov.m_vif = new[cfg.n_rp];
    foreach (s_mgr[r]) xfer_cov.s_vif[r] = s_mgr[r].cfg.vif;
    foreach (m_sub[r]) xfer_cov.m_vif[r] = m_sub[r].cfg.vif;
    l3.ap_tx_msg.connect(xfer_cov.tb_fifo.analysis_export);
    for (int unsigned r = 0; r < cfg.n_rp && r < 4; r++) begin
      xfer_cov.dut_bytes[r] = cfg.rp_bytes[r];
      xfer_cov.rem_bytes[r] = cfg.remote_bytes_of(r);
    end
    foreach (s_mgr[r]) s_mgr[r].ap.connect(xfer_cov.req_fifo.analysis_export);
    foreach (m_sub[r]) m_sub[r].ap.connect(xfer_cov.sub_fifo.analysis_export);
    rmgr.ap.connect(xfer_cov.req_fifo.analysis_export);
    l4a.cov = xfer_cov;
    xfer_cov.rp_map = rp_map;
    if (attr_chk != null) begin
      foreach (s_mgr[r]) s_mgr[r].ap.connect(attr_chk.loc_fifo.analysis_export);
      foreach (m_sub[r]) m_sub[r].ap.connect(attr_chk.sub_fifo.analysis_export);
      remote.ap.connect(attr_chk.far_fifo.analysis_export);
      rmgr.ap.connect(attr_chk.rmt_fifo.analysis_export);
      l3.ap_rx_msg.connect(attr_chk.dut_fifo.analysis_export);
    end
    sw_rst_chk.rst_vif = rst.vif;
    sw_rst_chk.brg_vif = brg_vif;
    sw_rst_chk.mb_vif = fdi[cfg.lsm_cfg.active_phy].vif;
    sw_rst_chk.fdi_cfg = cfg.fdi_cfg[cfg.lsm_cfg.active_phy];
    lp_cfg_chk.rm = regs.model;
    lp_cfg_chk.status = status;
    lp_cfg_chk.fdi_mon = fdi[cfg.lsm_cfg.active_phy].mon;
    lp_cfg_chk.fdi_cov = fdi_layer.fdi_cov;
    apb.mon.ap.connect(lp_cfg_chk.apb_imp);
    dest_lock_chk.rm = regs.model;
    dest_lock_chk.vif = status.vif;
    dest_lock_chk.mb_vif = fdi[cfg.lsm_cfg.active_phy].vif;
    apb.mon.ap.connect(dest_lock_chk.apb_imp);
    apb.mon.ap_setup.connect(dest_lock_chk.apb_setup_imp);
    l3.ap_rx_msg.connect(dest_lock_chk.msg_imp);
    force_chk.apb_vif = apb.cfg.vif;
    force_chk.rst_vif = rst.vif;
    force_chk.brg_vif = brg_vif;
    force_chk.rm = regs.model;
    force_chk.status = status;
    force_chk.l3_cfg = cfg.l3_cfg;
    force_chk.cfg = cfg;
    foreach (fdi[p]) force_chk.mb_vif[p] = fdi[p].vif;
    force_chk.rx_fifo = rx_fifo_chk;
    l3.ap_rx_msg.connect(force_chk.dut_imp);
    tx_drain.rst_vif = rst.vif;
    foreach (fdi[p]) tx_drain.add_phy(fdi[p].vif, cfg.fdi_cfg[p].bpf());
    if (rx_fifo_chk != null) begin
      rx_fifo_chk.vif = new[cfg.n_rp];
      foreach (m_sub[r]) rx_fifo_chk.vif[r] = m_sub[r].cfg.vif;
      rx_fifo_chk.model = l3.model;
      rx_fifo_chk.status = status;
      rx_fifo_chk.rm = regs.model;
      rx_fifo_chk.dbg = dbg_chk;
      rx_fifo_chk.s_vif = new[cfg.n_rp];
      foreach (s_mgr[r]) rx_fifo_chk.s_vif[r] = s_mgr[r].cfg.vif;
      rx_fifo_chk.wdt = wdt_chk;
      rx_fifo_chk.brg = fdi_layer.model;
      rx_fifo_chk.apb_vif = apb.cfg.vif;
      rx_fifo_chk.mb_vif = fdi[cfg.lsm_cfg.active_phy].vif;
      foreach (fdi[p]) fdi[p].mon.ap_tx.connect(rx_fifo_chk.tx_flit_imp);
      l3.ap_rx_msg.connect(rx_fifo_chk.dut_imp);
    end
    sw_isr.status = status;
    status.model = l3.model;
    status.rm = regs.model;
    sw_isr.rm = regs.model;
    sw_isr.apb_sqr = regs.apb.sqr;
    sw_isr.mgr = new[cfg.n_rp];
    foreach (s_mgr[r]) sw_isr.mgr[r] = s_mgr[r].drv;
  endfunction

  // The pump runs until the test ends: ended here as a sequence, so that the end
  // of run_phase does not find it alive (UVM warns, SEQPRTZMB, and kills it).
  // Nothing in the bench raises an objection from here on.
  function void phase_ready_to_end(uvm_phase phase);
    super.phase_ready_to_end(phase);
    if (phase.is(uvm_run_phase::get()) && pump != null) pump.kill();
  endfunction

  task run_phase(uvm_phase phase);
    pump = aou_t1_l1_pump_seq::type_id::create("pump");
    pump.l3 = l3;
    pump.cancel_pct = cfg.l1_cancel_pct;
    pump.bubble_pct = cfg.l1_bubble_pct;
    pump.gap_pct = cfg.l1_gap_pct;
    pump.cancel_mix = cfg.l1_cancel_mix;
    lsm.mon.add_observer(pump);
    status.pump = pump;
    tr_chk.pump = pump;
    wdt_chk.pump = pump;
    stim = aou_t1_stim_ctl::type_id::create("stim");
    stim.cfg = cfg;
    stim.rm = regs.model;
    stim.sb = sb;
    stim.pump = pump;
    stim.lsm_vif = lsm_vif;
    fork
      stim.run();
      pump.start(fdi[cfg.lsm_cfg.active_phy].sqr);
      forever begin
        rst.on_reset.wait_trigger();
        reset_flush(rst.last_which);
      end
    join_none
    if (cfg.l3_cfg.pol.wresp_batch != 0) begin
      fork
        wresp_batch_loop();
      join_none
    end
    fork
      quiet_credit_tick();
      watch_progress();
    join_none
  endtask

  // A cycle moves something when an AXI handshake completes on any S or M port
  // or a message crosses the FDI in either direction. Backpressure is a stress
  // scenario, not the operating point: a cycle in which the bench holds the DUT
  // back (an M-port AW, W or AR or an S-port B or R the DUT presents and the
  // bench does not take, or a flit the DUT presents on an Active link while the
  // Adapter model holds pl_trdy low) is not idle, so a long run of bench stalls
  // never reads as a hang.
  task watch_progress();
    int unsigned p = cfg.lsm_cfg.active_phy;
    int unsigned msgs = 0;
    forever begin
      int unsigned m;
      @(lsm_vif.mon_cb);
      m = l3.model.rx_msgs + l3.model.tx_msgs;
      if (m != msgs || axi_moved()) n_prog++;
      else if (!(crd_chk.held_back() ||
                 fdi[p].vif.mon_cb.lp_valid === 1'b1 && fdi[p].vif.mon_cb.pl_trdy !== 1'b1 &&
                 fdi_layer.model.st == BRG_ACTIVE))
        n_idle++;
      msgs = m;
    end
  endtask

  protected function bit axi_moved();
    foreach (s_mgr[r]) if (handshake(s_mgr[r].cfg.vif) || handshake(m_sub[r].cfg.vif)) return 1'b1;
    return 1'b0;
  endfunction

  protected static function bit handshake(aou_axi_vif_t v);
    return v.mon_cb.awvalid === 1'b1 && v.mon_cb.awready === 1'b1 ||
           v.mon_cb.wvalid === 1'b1 && v.mon_cb.wready === 1'b1 ||
           v.mon_cb.bvalid === 1'b1 && v.mon_cb.bready === 1'b1 ||
           v.mon_cb.arvalid === 1'b1 && v.mon_cb.arready === 1'b1 ||
           v.mon_cb.rvalid === 1'b1 && v.mon_cb.rready === 1'b1;
  endfunction

  // The remote die holds an AOU_RET_DELAYED credit return for ret_delay ticks,
  // and its model counts a tick per flit sent or received. A link neither side
  // uses moves no flit: a DUT in TX low-power mode with nothing to send leaves it
  // quiet, and so does the remote die once it waits for the very credit it
  // holds, so the delay would never end. A cycle with no valid beat in either
  // direction on the active PHY counts as a tick too.
  task quiet_credit_tick();
    int unsigned p = cfg.lsm_cfg.active_phy;
    forever begin
      @(fdi[p].vif.mon_cb);
      if (fdi[p].vif.mon_cb.lp_valid !== 1'b1 && fdi[p].vif.mon_cb.pl_valid !== 1'b1 &&
          l3.model.crd.tick())
        l3.model.kick();
    end
  endtask

  // The remote die returns its WriteResps in batches (aou_packer_policy::
  // wresp_batch): after a random gap, L3 holds them back until wresp_batch are
  // queued or wresp_batch_wait cycles have passed, then lets them go together.
  // The hold is bounded, so no response waits for long, and AXI puts no bound
  // on when a write response comes.
  task wresp_batch_loop();
    aou_packer_policy pol = cfg.l3_cfg.pol;
    forever begin
      repeat ($urandom_range(2000, 200)) @(lsm_vif.mon_cb);
      if (pol.wresp_batch == 0) return;
      pol.hold_wresp = 1'b1;
      for (int unsigned c = 0;
           c < pol.wresp_batch_wait && l3.model.pk.queued_wresps() < pol.wresp_batch; c++)
        @(lsm_vif.mon_cb);
      pol.hold_wresp = 1'b0;
      l3.model.kick();
    end
  endtask

  // Reset contract (docs/AOU_TB_ARCH.adoc): called on every reset the reset
  // agent drives and by the vseq once AOU_SW_RESET has put the core in reset,
  // both with bus_reset = 1 (every caller): the local AXI agents are on the
  // DUT's AXI-port reset (I_RESETN and AOU_SW_RESET), so they drop their
  // transactions and restart idle with the core, as the SoC's AXI peers must
  // (MAS 7.3.6). abort_traffic() calls the agents' own reset_flush() with
  // bus_reset = 0 instead of this function: no reset at all, the agents keep
  // every handshake legal and only stop waiting for responses. I_PRESETN
  // alone resets only the APB side (integration guide 3.1.1): the core, the
  // AoU link and every transaction keep running, so only the local software's
  // pending interrupt service is cancelled. Otherwise the remote die (L3, its
  // managers, the L1 pump) drops everything with the link, its AXI
  // subordinate finishes the requests it has accepted and publishes them
  // marked aborted, and transactions the AXI managers (local and remote) had
  // outstanding end as aborted; the scoreboard counts them.
  // A core reset returns the static configuration (DEST_RP, the RP mapping, the
  // split lengths, ...) to its reset values, and software rewrites it before it
  // lets the DUT activate (MAS 7.3.6, 7.1). So from the flush on, the local
  // managers issue nothing and software leaves INT_ACTIVATE_START alone until
  // the test activates again (aou_base_test_seq::release_after_reset()).
  // sw is set for AOU_SW_RESET (aou_base_test_seq::sw_reset_core()).
  virtual function void reset_flush(aou_t1_rst_e which = AOU_T1_RST_BOTH, bit bus_reset = 1'b1,
                                    bit sw = 1'b0);
    aou_axi_txn aborted[$];
    `uvm_info(get_type_name(), $sformatf("reset: flushing the environment (%s, bus reset %0b)",
                                         which.name(), bus_reset), UVM_LOW)
    if (bus_reset || which == AOU_T1_RST_APB) status.sample_reset(which != AOU_T1_RST_APB, sw);
    sw_isr.cancel();
    sw_isr.end_reset();
    if (which == AOU_T1_RST_APB) return;
    sw_isr.core_reset();
    if (bus_reset) n_core_resets++;
    sw_isr.hold_requests(bus_reset);
    sw_isr.hold_act = bus_reset;
    mo_chk.clear();
    status.reset_flush();
    lp_cfg_chk.reset_flush();
    dest_lock_chk.reset_flush();
    force_chk.reset_flush();
    dbg_chk.reset_flush();
    crd_chk.reset_flush();
    if (early != null) early.reset_flush();
    rp_map.reset_flush();
    crd_blk.reset_flush();
    wr_order.reset_flush();
    early_tbl.reset_flush();
    mshape.reset_flush();
    wprog.reset_flush();
    dest_chk.reset_flush();
    mrp.reset_flush();
    sb.reset_flush();
    tr_chk.reset_flush();
    foreach (s_mgr[r]) begin
      s_mgr[r].drv.reset_flush(aborted, bus_reset);
      if (s_mgr[r].mon != null) s_mgr[r].mon.reset_flush(bus_reset);
    end
    foreach (m_sub[r]) begin
      if (bus_reset && m_sub[r].drv != null) m_sub[r].drv.reset_flush();
      if (m_sub[r].mon != null) m_sub[r].mon.reset_flush(bus_reset);
    end
    rmgr.reset_flush(aborted);
    l3.reset_flush();
    remote.reset_flush();
    if (rx_fifo_chk != null) rx_fifo_chk.reset_flush();
    foreach (cfg.fdi_cfg[p]) cfg.fdi_cfg[p].gate.drop_held();
    if (attr_chk != null) attr_chk.reset_flush();
    foreach (aborted[i]) sb.abort(aborted[i]);
    if (aborted.size() != 0)
      `uvm_info(get_type_name(), $sformatf("reset aborted %0d transactions", aborted.size()),
                UVM_LOW)
    // The core reset ends every given-up window and every expectation declared
    // until the reset, after the flushes above have judged what they hold, so
    // nothing from inside a window is judged here.
    if (bus_reset) begin
      expects.core_reset();
      aou_unjudged::clear();
    end
  endfunction

  // Brackets the APB write that requests AOU_SW_RESET (sw_reset()), from the
  // request to the core reset. The local managers' transactions on the bus in
  // the window are marked reset_outstanding: a write that completes before the
  // reset is lost or landed (the scoreboard allows either), a read may end with
  // SLVERR (MAS 7.3.6 says the reset loses it and defines no response; the
  // SLVERR is taken from the RTL). The rest are aborted by reset_flush() at the
  // core reset, as are the remote die's, which cannot complete with the link down.
  function void sw_reset_window(bit open);
    foreach (s_mgr[r]) if (s_mgr[r].mon != null) s_mgr[r].mon.sw_reset_window(open);
  endfunction

  // Ends every transaction the AXI managers (local and remote) have
  // outstanding as aborted, without any reset: for a test that gives up on
  // a DUT that stopped responding. Bursts already on the bus still finish.
  function void abort_traffic();
    aou_axi_txn aborted[$];
    foreach (s_mgr[r]) begin
      s_mgr[r].drv.reset_flush(aborted, 1'b0);
      if (s_mgr[r].mon != null) s_mgr[r].mon.reset_flush(1'b0);
    end
    rmgr.reset_flush(aborted, 1'b0);
    foreach (aborted[i]) sb.abort(aborted[i]);
    mrp.acct_ok = 1'b0;
    mshape.gave_up = 1'b1;
    `uvm_info(get_type_name(), $sformatf("traffic stopped: %0d transactions aborted",
                                         aborted.size()), UVM_LOW)
  endfunction

  // The M-port bursts of the remote die's requests that were never issued
  // (aou_t1_mshape_chk FEAT-R33) are judged only once the drain has every
  // request answered; otherwise the hang is reported already (T1-T01).
  // A path still given up at the end was never ended by its reset (give_up()).
  function void check_phase(uvm_phase phase);
    string why;
    string uj_name[AOU_UJ_NONE] = '{"an M port", "a remote plane's view of an M port",
                                    "an S port", "the activation handshake"};
    super.check_phase(phase);
    mshape.check_left(outstanding(why) == 0);
    // env.cg_phy: each PHY that carried flits both ways in this test.
    foreach (fdi[p])
      if (fdi[p].mon.n_tx_flits != 0 && fdi[p].mon.n_rx_flits != 0) begin
        cv_nphy = AOU_T1_N_PHY;
        cv_phy = p;
        cv_bytes = int'(cfg.fdi_cfg[p].beat_bytes);
        cg_phy.sample();
        fc_phy.sample(cv_nphy, cv_phy, cv_bytes);
      end
    for (int p = 0; p < AOU_UJ_NONE; p++)
      if (aou_unjudged::any(aou_uj_path_e'(p)))
        `uvm_error(get_type_name(), {uj_name[p], " was given up and no core reset ended it: ",
                   "a test that injects illegal input ends the window with its reset ",
                   "(docs/DECISIONS.md D22)"})
  endfunction

  // Test intent: the one way a test stops judging a path, from illegal input it
  // injects on purpose until the reset that ends it (docs/DECISIONS.md D22):
  // the DUT then owes only the documented detection and report on that
  // path, and every other path stays exact. p is DUT RP rp's M port (a stray
  // response from its local subordinate; the remote plane whose requests land
  // there is given up with it), its S port (a stray response from the remote
  // die), or the activation handshake (an out-of-protocol activation message;
  // rp unused). The checkers and agents that judge such a path ask aou_unjudged
  // before they judge and log what they would have reported
  // (docs/AOU_TB_ARCH.adoc, "Giving up on a path"). The next core reset (I_RESETN
  // or AOU_SW_RESET, with the local AXI agents) clears every path (reset_flush());
  // the caller ends the window with it. A test that gives up on a port with
  // traffic of its own in flight ends that traffic first (abort_traffic()).
  function void give_up(aou_uj_path_e p, int unsigned rp = 0);
    int x = cfg.remote_rp_to(rp);
    `uvm_info(get_type_name(), $sformatf("%s: not judged until the next core reset",
              p == AOU_UJ_LINK ? "activation handshake" :
              $sformatf("RP%0d %s port", rp, p == AOU_UJ_M ? "M" : "S")), UVM_LOW)
    aou_unjudged::give_up(p, rp);
    if (p == AOU_UJ_M && x >= 0) aou_unjudged::give_up(AOU_UJ_M_PEER, x);
    // An out-of-protocol activation message breaks the out-of-sequence rule
    // itself (the FDI checker reports the injected message), and the DUT's
    // answers to it are the test's to count (the model's AOU-R40 count): both
    // are expected until the reset (reset_flush()). A test that declared its
    // own range for AOU-R40 keeps it.
    if (p == AOU_UJ_LINK && !expects.is_expected("AOU-R40"))
      expects.add_until_reset("AOU-R40", 0, 0);
  endfunction

  // Transactions still in flight anywhere in the env.
  function int unsigned outstanding(output string why);
    int unsigned n = 0;
    why = "";
    foreach (s_mgr[r]) begin
      int unsigned k = s_mgr[r].drv.outstanding();
      if (k != 0) why = {why, $sformatf(" s_mgr%0d=%0d", r, k)};
      n += k;
    end
    if (rmgr.outstanding() != 0) why = {why, $sformatf(" rmgr=%0d", rmgr.outstanding())};
    n += rmgr.outstanding();
    if (remote.outstanding() != 0) why = {why, $sformatf(" remote=%0d", remote.outstanding())};
    n += remote.outstanding();
    for (int r = 0; r < AOU_RP_MAX; r++) begin
      int unsigned k = l3.model.dut_wr_out[r] + l3.model.dut_rd_out[r];
      if (k != 0) why = {why, $sformatf(" l3_dut_req_rp%0d=%0d", r, k)};
      n += k;
    end
    if (l3.model.pk.queued_msgs() != 0)
      why = {why, $sformatf(" l3_tx_queue=%0d", l3.model.pk.queued_msgs())};
    n += l3.model.pk.queued_msgs();
    return n;
  endfunction
endclass
