// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Coverage of the software reset (AOU_CON0.AOU_SW_RESET), and its count. The core reset is
// internal to the DUT, so the top reads it into aou_rst_if.core_rst_n. The reset
// itself loses every AXI transaction in flight or queued in AOU_CORE (MAS 7.3.6);
// the bench's AXI agents reset with the core, so nothing here judges the AXI
// handshakes the reset cuts.
//
// Coverage (env.cg_sw_reset_link, bins in aou_t1_env_fc_bins.svh): each
// software reset as it takes effect, by where the FDI link stood (the DUT's
// O_FDI_FSM_STATE against the Adapter's pl_state_sts) and where the Adapter's
// RX stream stood in a flit. A reset written after the DUT's own LinkError
// request, with the Adapter still Active and part-way through a flit, is the
// case the FDI RX flush exists for (integration guide). The position comes
// from the Adapter model, since it is a property of the stimulus: the beat
// the model gives next once that clock's beat is taken. The model moves its
// count on at the same clock edge, so the count is read half a clock later,
// when the model has done so whichever process ran first at the edge. At the
// clock of a cancelled half, the position read is the start of its replay.
// Two limits.
// A cancel plan that gives the halves out of order (both halves cancelled,
// or a good first half sent again after a cancelled second half: only with
// +l1_cancel_mix=1 or the model's own cancelled NOPs, +ucie_nop_pct) makes
// the model's beat differ from where the DUT stands, until that flit ends.
// And for the few clocks in which the model drops a flit that the Adapter's
// LinkError cut, it still names a beat of that flit; the link is
// adapter_linkerror then, so the cross ignores the position and only cp_pos
// counts it. Not sampled without the model's handle. Cost: one sample per
// software reset.
class aou_t1_sw_reset_chk extends uvm_component;
  `uvm_component_utils(aou_t1_sw_reset_chk)

  virtual aou_rst_if rst_vif;
  virtual aou_bringup_if brg_vif;   // O_FDI_FSM_STATE (coverage only)
  virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)) mb_vif;   // the PHY the DUT follows (coverage only)
  ucie_fdi_cfg       fdi_cfg;   // that PHY's Adapter model (coverage only)

  int unsigned       n_resets;   // software resets seen
  protected int cv_link;
  protected int cv_pos;
  covergroup cg_sw_reset_link;
    cp_link: coverpoint cv_link {
      `AOU_T1_SWRST_FC_LINK(AOU_FC_CG)
    }
    cp_pos: coverpoint cv_pos {
      `AOU_T1_SWRST_FC_POS(AOU_FC_CG)
    }
    x_link_pos: cross cp_link, cp_pos;
  endgroup
  aou_fc_group fc_link;

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    cg_sw_reset_link = new();
    db = aou_fc_db::get();
    fc_link = db.group("env.cg_sw_reset_link", fresh);
    if (fresh) begin
      p = fc_link.cp("cp_link"); `AOU_T1_SWRST_FC_LINK(AOU_FC_REG)
      p = fc_link.cp("cp_pos"); `AOU_T1_SWRST_FC_POS(AOU_FC_REG)
      p = fc_link.add_cross("x_link_pos", "cp_link cp_pos");
      `AOU_T1_SWRST_FC_X_POS(AOU_FC_REG)
      fc_link.plan("11.15");
    end
  endfunction

  // The first clock of a software reset: where the link and the Adapter's RX
  // stream stand (see the header). Returns half a clock after the edge.
  protected task sample_link();
    logic [3:0] sts;
    int unsigned beat;
    int unsigned bph;
    if (brg_vif == null || mb_vif == null || fdi_cfg == null) return;
    sts = mb_vif.mon_cb.pl_state_sts;
    if (brg_vif.mon_cb.fdi_fsm_state !== FDI_STS_LINKERROR) cv_link = 3;
    else if (sts === FDI_STS_LINKERROR) cv_link = 1;
    else if (sts === FDI_STS_RESET) cv_link = 2;
    else cv_link = 0;
    bph = fdi_cfg.bph();
    // The model's count for after this edge, settled by the falling edge.
    @(negedge mb_vif.clk);
    beat = fdi_cfg.gate.rx_idx;
    if (beat >= fdi_cfg.bpf()) beat = 0;
    cv_pos = beat == 0 ? 0 : beat < bph ? 1 : beat == bph ? 2 : 3;
    cg_sw_reset_link.sample();
    fc_link.sample(cv_link, cv_pos);
  endtask

  task run_phase(uvm_phase phase);
    if (rst_vif == null) return;
    watch_reset();
  endtask

  protected task watch_reset();
    bit core_in_rst;
    forever begin
      @(rst_vif.mon_cb);
      if (rst_vif.mon_cb.rst_n === 1'b1 && rst_vif.mon_cb.core_rst_n === 1'b0) begin
        if (!core_in_rst) begin
          n_resets++;
          sample_link();
        end
        core_in_rst = 1'b1;
      end else begin
        core_in_rst = 1'b0;
      end
    end
  endtask

  function void report_phase(uvm_phase phase);
    if (rst_vif == null) return;
    `uvm_info(get_type_name(), $sformatf("%0d software reset(s)", n_resets), UVM_LOW)
  endfunction
endclass
