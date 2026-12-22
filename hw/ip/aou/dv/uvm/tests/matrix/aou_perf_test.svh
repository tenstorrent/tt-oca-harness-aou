// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Performance (plan 2.10): aou_perf_vseq's windows (+perf_scn=S1..S5, or
// +perf_mode=lat|bw|drain|rxlat) measured by aou_perf_mon into perf.txt and
// perf.json (docs/PERF_JSON.md) in the run directory. +perf_mode=rxlat adds
// aou_rx_lat_mon: per-message RX latency from the FDI pins to the AXI
// handshake (fdi-rx-plan 13) and aou_tx_lat_mon: per-message TX latency from the AXI
// handshake to the FDI beat carrying the message's first granule, report only, rxlat.*
// and txlat.* lines in perf.txt.
// +perf_l3_one_msg=1 makes the remote die pack one message per flit, at G0 (a WriteReq
// with its first WriteData), so the idle RX windows time a lone message from the
// flit's first beat. aou_perf_chk gates every
// bandwidth window against the committed d2d_model targets (T1-P02..P04); the
// latency and drain windows are report only. The scoreboard still checks every
// byte. aou_perf_seq replaces the random traffic with each window's exact
// pattern. scripts/perf_report.py tabulates the runs.
// The test takes the "perf" stimulus profile (aou_t1_profile.svh): ideal
// stimulus, the same on every seed and simulator. Any other +profile is
// refused with a fatal error, as the targets would fail by design. pl_trdy is always high, with
// no FDI stalls and no cancels, bubbles or gaps in the flits to the DUT; local
// subordinates do not interleave R beats (+perf_r_interleave=1 does), managers
// send W with or before AW (+perf_w_before_aw=0 waits for AW), the remote
// responder serves one request at a time (+perf_resp_fork=1 concurrently), and
// the remote die returns no WriteResp batches.
// The remote die is drawn with the "perf" weights (aou_t1_remote_wts): as many
// RPs as the DUT, each as wide as the DUT port that sends to it, so neither
// side's bursts are resized on the way: a pairing of different widths is a
// correctness scenario, not a bandwidth one. The asymmetric RP mapping is
// drawn as usual but only permutes ports of equal width, each port alone on
// its lane: a lane's remote RP then matches its port's width both ways, and
// the bandwidth model, which has one arbitration stage and one lane per port,
// still holds. +remote_bytes, +remote_rp_count and +remote_wts override.
// The remote die sends every full-strobe write beat as WriteDataFull
// (+perf_remote_full_pct=<pct>, default 100), as the DUT does, and every
// WriteReq ahead of its WriteData (unless +wdata_first_pct is given): the
// windows measure the ordinary order, the same on every seed.
// The remote die sends WriteData and ReadData in turn while both wait
// (the perf profile's data_alt_pct, on every seed; +l3_data_alt=0 gives
// oldest first), as the DUT's TX does by taking both kinds in the same
// cycle (MAS, TX core). In a half-write window with long bursts one AXI beat
// per cycle per RP of one kind does not fill the link, so the link is full
// only while both kinds cross; taken in turn they start and end together.
// Oldest first, one kind ran at its ports' rate, the other took the rest, and
// the link ended with a part-empty stretch of one kind.
// Managers keep +perf_slots outstanding (default 32; reads and writes each
// have their share of them and are issued independently, aou_perf_seq): with
// the drivers' default 16 the remote die's reads could not cover their round
// trip when both sides read, and the bench, not the DUT, set the rate.
// The remote die advertises enough credit that it is never the limit (the
// DUT's counters hold 2048 per class); +perf_l3_depth=env keeps the env's
// smaller defaults.
class aou_perf_test extends aou_dp_base_test;
  `uvm_component_utils(aou_perf_test)

  aou_perf_mon mon;
  aou_perf_chk chk;
  aou_rx_lat_mon rx_lat;
  aou_tx_lat_mon tx_lat;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_perf_vseq";
    profile = "perf";
  endfunction

  function void set_knobs();
    k.dir = AOU_T1_BOTH_DIRS;
    k.n = 32;
  endfunction

  function void configure_test();
    string mode;
    // Drain mode runs local reads only.
    if ($value$plusargs("perf_mode=%s", mode) && mode == "drain") min_r2l = 0;
    // One-sided bandwidth windows (+perf_dir).
    if ($value$plusargs("perf_dir=%s", mode)) begin
      if (mode == "l2r") min_r2l = 0;
      if (mode == "r2l") min_l2r = 0;
    end
    // Long windows (768 KB per link at the slowest link) must not trip the
    // traffic watchdog.
    cfg.drain_timeout = 2000000;
    if ($value$plusargs("perf_l3_one_msg=%s", mode) && mode == "1") begin
      // One message per flit, at G0, and the data oldest first: a WriteReq's
      // flit takes its own WriteData unless older data waits (a ReadData,
      // say), and then goes without it.
      cfg.l3_cfg.pol.set_min_density();
      cfg.l3_cfg.pol.data_alternate = 1'b0;
      cfg.l3_cfg.pol.wreq_wdata_pair = 1'b1; // a WriteReq's WriteData shares its flit
      cfg.l3_cfg.pol.wdata_first_pct = 0;
    end
    pin_knobs();
    outstanding();
    deep_credits();
  endfunction

  // The +perf_* overrides of the profile's ideal choices.
  function void pin_knobs();
    int v;
    if ($value$plusargs("perf_r_interleave=%d", v))
      foreach (cfg.m_sub_cfg[r]) cfg.m_sub_cfg[r].r_interleave_en = (v != 0);
    if ($value$plusargs("perf_w_before_aw=%d", v))
      foreach (cfg.s_mgr_cfg[r]) cfg.s_mgr_cfg[r].w_before_aw_en = (v != 0);
    if ($value$plusargs("perf_resp_fork=%d", v)) cfg.l3_cfg.resp_fork = (v != 0);
  endfunction

  // Every manager keeps +perf_slots (default 32, the DUT's S_*_MO_CNT)
  // transactions outstanding in total, divided between writes and reads by
  // the window's write share (16 and 16 at half writes, all of them in a
  // one-kind window); aou_perf_vseq gives its sequences as many address slots.
  function void outstanding();
    int unsigned n = 32;
    void'($value$plusargs("perf_slots=%d", n));
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      cfg.s_mgr_cfg[r].max_wr_outstanding = n;
      cfg.s_mgr_cfg[r].max_rd_outstanding = n;
      cfg.r_mgr_cfg[r].max_wr_outstanding = n;
      cfg.r_mgr_cfg[r].max_rd_outstanding = n;
    end
  endfunction

  function void deep_credits();
    string s;
    if ($value$plusargs("perf_l3_depth=%s", s) && s == "env") return;
    cfg.l3_cfg.rx_depth = '{512, 512, 2048, 2048, 512};
  endfunction

  function void build_phase(uvm_phase phase);
    string req;
    // The bandwidth targets hold only under ideal stimulus; under another
    // profile the windows would measure the bench's backpressure and fail by
    // design. Refuse it rather than run something other than what was asked.
    if ($value$plusargs("profile=%s", req) && req != "perf")
      `uvm_fatal(get_type_name(), {"+profile=", req, ": the throughput test runs only the perf ",
                                   "profile (ideal stimulus); its targets don't apply under any ",
                                   "other. Drop +profile, or use a data-path test for stress"})
    super.build_phase(phase);
    aou_axi_rand_seq::type_id::set_type_override(aou_perf_seq::get_type());
    mon = aou_perf_mon::type_id::create("mon", this);
    chk = aou_perf_chk::type_id::create("chk", this);
    chk.cfg = cfg;
    mon.beat_bytes = cfg.fdi_cfg[cfg.lsm_cfg.active_phy].beat_bytes;
    mon.cfg = cfg;
    void'($value$plusargs("perf_mode=%s", mon.perf_mode));
    uvm_config_db#(aou_perf_mon)::set(null, "*", "perf_mon", mon);
    if (mon.perf_mode == "rxlat") begin
      rx_lat = aou_rx_lat_mon::type_id::create("rx_lat", this);
      rx_lat.perf = mon;
      rx_lat.beat_bytes = mon.beat_bytes;
      rx_lat.n_rp = cfg.n_rp;
      uvm_config_db#(aou_rx_lat_mon)::set(null, "*", "rx_lat_mon", rx_lat);
      tx_lat = aou_tx_lat_mon::type_id::create("tx_lat", this);
      tx_lat.perf = mon;
      tx_lat.beat_bytes = mon.beat_bytes;
      tx_lat.n_rp = cfg.n_rp;
      uvm_config_db#(aou_tx_lat_mon)::set(null, "*", "tx_lat_mon", tx_lat);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    mon.l3 = env.l3;
    mon.vif = env.lsm_vif;
    mon.regs = env.regs.model;
    void'($value$plusargs("perf_remote_full_pct=%d", mon.remote_full_pct));
    foreach (env.rmgr.drv[r]) env.rmgr.drv[r].full_pct = mon.remote_full_pct;
    foreach (env.s_mgr[r]) env.s_mgr[r].ap.connect(mon.loc_fifo.analysis_export);
    env.rmgr.ap.connect(mon.rem_fifo.analysis_export);
    env.l3.ap_rx_msg.connect(mon.dut_fifo.analysis_export);
    env.l3.ap_tx_msg.connect(mon.tb_fifo.analysis_export);
    mon.res_ap.connect(chk.imp);
    if (rx_lat != null) begin
      rx_lat.l3 = env.l3;
      rx_lat.rp_map = env.rp_map;
      rx_lat.vif = env.lsm_vif;
      rx_lat.clk_ns = mon.clk_ns;
      env.l3.ap_tx_flit.connect(rx_lat.l3_flit_imp);
      env.fdi[cfg.lsm_cfg.active_phy].mon.ap_rx.connect(rx_lat.rx_flit_imp);
      foreach (env.m_sub[r]) env.m_sub[r].ap.connect(rx_lat.m_txn_imp);
      foreach (env.s_mgr[r]) env.s_mgr[r].ap.connect(rx_lat.s_txn_imp);
    end
    if (tx_lat != null) begin
      tx_lat.clk_ns = mon.clk_ns;
      tx_lat.rp_map = env.rp_map;
      env.fdi[cfg.lsm_cfg.active_phy].mon.ap_tx.connect(tx_lat.tx_flit_imp);
      env.l3.ap_rx_msg.connect(tx_lat.dut_msg_imp);
      foreach (env.m_sub[r]) env.m_sub[r].ap.connect(tx_lat.m_txn_imp);
      foreach (env.s_mgr[r]) env.s_mgr[r].ap.connect(tx_lat.s_txn_imp);
    end
  endfunction
endclass
