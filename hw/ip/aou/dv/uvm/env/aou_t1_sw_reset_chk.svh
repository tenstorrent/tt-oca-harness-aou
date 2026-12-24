// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Checks around the software reset (AOU_CON0.AOU_SW_RESET). The core reset is
// internal to the DUT, so the top reads it into aou_rst_if.core_rst_n. The reset
// itself loses every AXI transaction in flight or queued in AOU_CORE (MAS 7.3.6);
// the bench's AXI agents reset with the core, so nothing here judges the AXI
// handshakes the reset cuts.
//
// RX FIFO contents across the software reset (T1-L29). The RX FIFOs
// (AOU_FIFO_RP) share the core reset, so the core leaves AOU_SW_RESET with
// every one of them empty (MAS 7.3.6, integration guide 3.1.1): a message kept
// across the reset would belong to a transaction the reset lost, hold
// AOU_RX_FIFO_PENDING and block the next ActivateReq, or be presented on an AXI
// port as part of the wrong transaction (a W beat lands under the subordinate's
// next AW, since the W channel is in order). Checked at the release of the
// software reset for every channel of every RP, and on the M ports for the W
// case: no W handshake after the release may be a beat pending at it.
//
// DFT scan mode (T1-DFT01, integration guide 3.13.1): TIEL_DFT_MODESCAN=1
// neutralises the software reset path, so with I_RESETN high the core reset
// stays de-asserted. One report per scan window.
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
  aou_axi_vif_t      m_vif[];   // the DUT's M ports, per RP
  int unsigned       stale_reports;
  int unsigned       releases;   // software reset releases seen

  // RPs whose RX W FIFO was not empty at the last software reset release and
  // whose M port has not handshaken a W beat since (watch_release sets,
  // watch_m_port clears).
  protected bit [7:0] stale_owed;

  // The current scan window: cycles, cycles with the core reset asserted, start.
  protected int unsigned scan_cyc;
  protected int unsigned scan_bad;
  protected time         scan_t0;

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
    fork
      watch_release();
      watch_dft_scan();
    join_none
    foreach (m_vif[r]) begin
      automatic int unsigned rr = r;
      fork
        watch_m_port(rr);
      join_none
    end
  endtask

  // The first W handshake on m_axi<r> after a software reset release that left
  // RP r's RX W FIFO non-empty is the beat the reset should have dropped.
  protected task watch_m_port(int unsigned r);
    forever begin
      @(m_vif[r].mon_cb);
      if (m_vif[r].mon_cb.resetn !== 1'b1 || !stale_owed[r]) continue;
      if (m_vif[r].mon_cb.wvalid === 1'b1 && m_vif[r].mon_cb.wready === 1'b1) begin
        stale_owed[r] = 1'b0;
        stale_reports++;
        `uvm_error(get_type_name(),
                   $sformatf({"T1-L29: stale RX W beat delivered on m_axi%0d at %0t (WLAST %0b): ",
                              "a beat of a write AOU_SW_RESET lost, kept in the RX W FIFO across ",
                              "the reset; the subordinate pairs it with its next AW"},
                             r, $realtime, m_vif[r].mon_cb.wlast))
      end
    end
  endtask

  protected task watch_dft_scan();
    forever begin
      @(rst_vif.mon_cb);
      if (rst_vif.mon_cb.dft_modescan === 1'b1 && rst_vif.mon_cb.rst_n === 1'b1) begin
        if (scan_cyc == 0) scan_t0 = $time;
        scan_cyc++;
        // The mux is combinational; allow the first cycle for the switch.
        if (scan_cyc > 1 && rst_vif.mon_cb.core_rst_n !== 1'b1) scan_bad++;
      end else begin
        close_scan();
      end
    end
  endtask

  protected function void close_scan();
    if (scan_cyc == 0) return;
    if (scan_bad != 0) begin
      `uvm_error(get_type_name(), $sformatf({"T1-DFT01: the core reset was asserted for %0d of ",
                 "%0d cycles of the scan window from %0t (integration guide 3.13.1: ",
                 "TIEL_DFT_MODESCAN=1 de-asserts the software reset)"}, scan_bad, scan_cyc,
                 scan_t0))
    end
    scan_cyc = 0;
    scan_bad = 0;
  endfunction

  // At the first core clock with the core out of AOU_SW_RESET (I_RESETN high,
  // core_rst_n back to 1) no RX FIFO presents an entry: the FIFOs were in reset
  // until that edge, and nothing new can have been pushed yet.
  protected task watch_release();
    bit core_in_rst;
    forever begin
      @(rst_vif.mon_cb);
      if (rst_vif.mon_cb.rst_n !== 1'b1) begin
        core_in_rst = 1'b0;
        stale_owed = '0;
        continue;
      end
      if (rst_vif.mon_cb.core_rst_n === 1'b0) begin
        if (!core_in_rst) sample_link();
        core_in_rst = 1'b1;
        continue;
      end
      if (!core_in_rst) continue;
      core_in_rst = 1'b0;
      releases++;
      stale_owed = rst_vif.mon_cb.rx_w_pend;
      if (rst_vif.mon_cb.rx_pend != '0) begin
        stale_reports++;
        `uvm_error(get_type_name(),
                   $sformatf({"T1-L29: RX FIFO entry pending (RP mask %0h, W mask %0h) at the ",
                              "AOU_SW_RESET release at %0t: the RX FIFOs are on the core reset ",
                              "and leave it empty"},
                             rst_vif.mon_cb.rx_pend, rst_vif.mon_cb.rx_w_pend, $realtime))
      end
    end
  endtask

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    close_scan();
  endfunction

  function void report_phase(uvm_phase phase);
    if (rst_vif == null) return;
    `uvm_info(get_type_name(), $sformatf("%0d AOU_SW_RESET release(s), %0d stale RX FIFO report(s)",
                                         releases, stale_reports), UVM_LOW)
  endfunction
endclass
