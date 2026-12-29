// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// FDI agents of each PHY plus the link-state agent (the UCIe model), which
// takes the FDI agents, and the bench's layer on it (aou_fdi_layer). When the top connects the AXI agents
// (AOU_T1_AXI_AGENTS), idle AXI agents keep the S ports quiet and answer the
// M ports. The drain of a TX flit in LinkError is checked as in the T1 env
// (aou_t1_tx_drain_chk, when the top provides "rst").
class aou_fdi_t1_env extends uvm_env;
  `uvm_component_utils(aou_fdi_t1_env)

  ucie_fdi_cfg   fdi_cfg[N_PHY];
  ucie_fdi_agent fdi[N_PHY];
  ucie_lsm_cfg   lsm_cfg;
  ucie_lsm_agent lsm;
  aou_fdi_layer  fdi_layer;
  aou_t1_tx_drain_chk tx_drain;
`ifdef AOU_T1_AXI_AGENTS
  aou_axi_mgr_agent s_mgr[FDI_T1_RP_COUNT];
  aou_axi_sub_agent m_sub[FDI_T1_RP_COUNT];
`endif

  function new(string name, uvm_component parent);
    bit idle;
    super.new(name, parent);
    lsm_cfg = ucie_lsm_cfg::type_id::create("lsm_cfg");
    lsm_cfg.pm_by_adapter = 1'b1;  // the DUT never requests L1 by itself
    lsm_cfg.n_phy = N_PHY;
    // Software restarts the link this many cycles after a link-down, drawn
    // per run so a DUT that asks anything of the link meanwhile is caught at
    // many delays; +ucie_sw_restart_delay=N fixes it.
    lsm_cfg.sw_restart_delay = $urandom_range(1500, 50);
    // As aou_t1_env_cfg::fdi_knobs(): a stall in half of the LinkErrors, and
    // random values on what no valid covers, each on half of the seeds.
    lsm_cfg.le_stall_pct = $urandom_range(1) * 50;
    idle = $urandom_range(1) != 0;
    foreach (fdi_cfg[p]) begin
      fdi_cfg[p] = ucie_fdi_cfg::type_id::create($sformatf("fdi_cfg%0d", p));
      fdi_cfg[p].phy = p;
      fdi_cfg[p].beat_bytes = p == 0 ? BEAT0 : BEAT1;
      fdi_cfg[p].idle_random = idle;
    end
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    foreach (fdi[p]) begin
      fdi[p] = ucie_fdi_agent::type_id::create($sformatf("fdi%0d", p), this);
      fdi[p].cfg = fdi_cfg[p];
    end
    lsm = ucie_lsm_agent::type_id::create("lsm", this);
    lsm.cfg = lsm_cfg;
    foreach (fdi[p]) lsm.phy.push_back(fdi[p]);
    fdi_layer = aou_fdi_layer::type_id::create("fdi_layer", this);
    tx_drain = aou_t1_tx_drain_chk::type_id::create("tx_drain", this);
    void'(uvm_config_db #(virtual aou_rst_if)::get(this, "", "rst", tx_drain.rst_vif));
`ifdef AOU_T1_AXI_AGENTS
    foreach (s_mgr[r]) begin
      aou_axi_cfg mc = aou_axi_cfg::type_id::create($sformatf("s_mgr_cfg%0d", r));
      aou_axi_cfg sc = aou_axi_cfg::type_id::create($sformatf("m_sub_cfg%0d", r));
      mc.vif_key = $sformatf("s_axi%0d", r);
      sc.vif_key = $sformatf("m_axi%0d", r);
      s_mgr[r] = aou_axi_mgr_agent::type_id::create($sformatf("s_mgr%0d", r), this);
      m_sub[r] = aou_axi_sub_agent::type_id::create($sformatf("m_sub%0d", r), this);
      s_mgr[r].cfg = mc;
      m_sub[r].cfg = sc;
    end
`endif
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    fdi_layer.attach(lsm);
    foreach (fdi[p]) tx_drain.add_phy(fdi[p].vif, fdi_cfg[p].bpf());
  endfunction
endclass
