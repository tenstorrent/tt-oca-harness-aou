// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// T1-C42: the DUT's RX flit framing matches the Adapter's. Every flit carries
// one header MsgCredit, at bytes 128-129 (AoU 6.4.1 Table 16), so the DUT takes
// exactly one MsgCredit per flit delivered to it, in order, with that flit's
// value. The L1 monitor of the PHY that feeds the RX path names the delivered
// flits (after cancel rollback); the DUT side is a white-box tap of the RX
// core's MsgCredit output (aou_rst_if rx_msgcrdt*), taken whatever the AoU
// activation state, since the framing does not depend on it. A delivered flit
// whose MsgCredit never comes (a flit dropped, or the DUT reading it from
// another position), a MsgCredit no delivered flit carried, or a different
// value fails within slack cycles. Not judged:
// - a MsgCredit the DUT takes while pl_state_sts is neither Active nor Reset,
//   when nothing is pending: the cancel slot of a flit the Adapter abandoned
//   on entering LinkError, which the monitor drops and the DUT may consume
//   (UCIe r3.0 Table 10-3);
// - anything pending at a reset of the link or of the core (AOU_SW_RESET);
// - a flit the Adapter delivers while the DUT's bring-up controller reports
//   LinkError on O_FDI_FSM_STATE, and one delivered just before and not yet
//   matched when that begins. The DUT has given that link up, and it
//   receives nothing more on it (integration guide, "FDI RX flush"). After the
//   DUT's own LinkError request the Adapter may stay Active and go on
//   delivering flits until the layers below it have brought the link down
//   (UCIe r3.0 Table 10-3 lp_linkerror gives no time for that). A MsgCredit
//   the DUT takes meanwhile is not judged either, and nothing is paired:
//   what the DUT still takes then belongs to a flit from before, never to
//   one delivered since. Flits delivered in every other state are judged,
//   also those the Adapter forwards in Reset once the rx_active handshake is
//   complete (UCIe r3.0 10.2.7 rule 3), and so is the first flit of the next
//   link.
class aou_t1_rx_align_chk extends uvm_component;
  `uvm_component_utils(aou_t1_rx_align_chk)

  uvm_analysis_imp #(ucie_flit_item, aou_t1_rx_align_chk) rx_flit_imp;

  virtual aou_rst_if                      rst_vif;
  virtual aou_bringup_if                  brg_vif;   // O_FDI_FSM_STATE; null: no such exemption
  virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)) mb_vif;   // the PHY feeding the RX path
  longint      slack = 16;    // cycles between a delivered flit and its MsgCredit

  int unsigned n_ok;
  int unsigned n_err;
  int unsigned n_may;         // MsgCredits of abandoned flits the DUT took
  int unsigned n_le;          // flits not judged because the DUT reported LinkError

  protected bit [15:0]   exp_mc[$];
  protected longint      exp_cyc[$];
  protected time         exp_t[$];    // when the monitor wrote the flit
  protected bit [15:0]   got_mc[$];
  protected longint      got_cyc[$];
  protected bit          got_may[$];
  protected longint      cyc;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    rx_flit_imp = new("rx_flit_imp", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (brg_vif == null)
      void'(uvm_config_db #(virtual aou_bringup_if)::get(this, "", "aou_bringup", brg_vif));
  endfunction

  function void write(ucie_flit_item it);
    exp_mc.push_back({it.data[129], it.data[128]});
    exp_cyc.push_back(cyc);
    exp_t.push_back($time);
  endfunction

  protected function void fail(string msg);
    n_err++;
    aou_rule_log::fire("T1-C42", get_type_name());
    `uvm_error(get_type_name(), {"T1-C42: ", msg})
  endfunction

  protected function void flush();
    exp_mc.delete(); exp_cyc.delete(); exp_t.delete();
    got_mc.delete(); got_cyc.delete(); got_may.delete();
  endfunction

  // The DUT reports LinkError (le), or did at the last clock: drops the flits
  // delivered up to the last clock it did. A monitor write of a clock edge may
  // land before or after this process, so a flit written at the last LinkError
  // edge can still be here one clock later; one written at this edge with the
  // DUT out of LinkError stays.
  protected function void drop_linkerror(bit le);
    while (exp_mc.size() != 0 && (le || exp_t[0] < $time)) begin
      void'(exp_mc.pop_front());
      void'(exp_cyc.pop_front());
      void'(exp_t.pop_front());
      n_le++;
    end
    if (le) begin
      got_mc.delete(); got_cyc.delete(); got_may.delete();
    end
  endfunction

  protected function void match();
    while (exp_mc.size() != 0 && got_mc.size() != 0) begin
      bit [15:0] e = exp_mc.pop_front();
      bit [15:0] g = got_mc.pop_front();
      void'(exp_cyc.pop_front());
      void'(exp_t.pop_front());
      void'(got_cyc.pop_front());
      void'(got_may.pop_front());
      aou_rule_log::check("T1-C42", get_type_name());
      if (e == g) begin
        n_ok++;
      end else begin
        fail($sformatf({"MsgCredit 0x%04h taken for a delivered flit that carries 0x%04h ",
                        "(RX flit framing differs from the Adapter's)"}, g, e));
        flush();  // one report per desynchronisation
      end
    end
    if (got_mc.size() != 0 && got_may[0]) begin
      n_may++;
      got_mc.delete(); got_cyc.delete(); got_may.delete();
    end
    if (exp_mc.size() != 0 && cyc - exp_cyc[0] > slack) begin
      aou_rule_log::check("T1-C42", get_type_name());
      fail($sformatf("flit delivered %0d cycles ago with MsgCredit 0x%04h, not taken by the DUT",
                     cyc - exp_cyc[0], exp_mc[0]));
      flush();
    end
    if (got_mc.size() != 0 && cyc - got_cyc[0] > slack) begin
      aou_rule_log::check("T1-C42", get_type_name());
      fail($sformatf("MsgCredit 0x%04h taken %0d cycles ago, no delivered flit carries it",
                     got_mc[0], cyc - got_cyc[0]));
      flush();
    end
  endfunction

  task run_phase(uvm_phase phase);
    bit le;
    bit le_prev;
    if (rst_vif == null || mb_vif == null) return;
    forever begin
      @(rst_vif.mon_cb);
      cyc++;
      le_prev = le;
      le = brg_vif != null && brg_vif.mon_cb.fdi_fsm_state === FDI_STS_LINKERROR;
      if (rst_vif.mon_cb.rst_n !== 1'b1 || rst_vif.mon_cb.core_rst_n !== 1'b1) begin
        flush();
        continue;
      end
      if (rst_vif.mon_cb.rx_msgcrdt_valid === 1'b1) begin
        logic [3:0] sts = mb_vif.mon_cb.pl_state_sts;
        got_mc.push_back(rst_vif.mon_cb.rx_msgcrdt);
        got_cyc.push_back(cyc);
        got_may.push_back(sts != FDI_STS_ACTIVE && sts != FDI_STS_RESET);
      end
      // While the DUT reports LinkError nothing is paired or judged.
      if (le || le_prev) drop_linkerror(le);
      // Monitor writes of this edge may land before or after this process;
      // match() pairs whatever both sides have queued.
      if (!le) match();
    end
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info(get_type_name(), $sformatf(
        {"%0d delivered flits matched by the DUT's MsgCredit, %0d of abandoned flits taken, ",
         "%0d not judged because the DUT reported LinkError"}, n_ok, n_may, n_le), UVM_LOW)
  endfunction
endclass
