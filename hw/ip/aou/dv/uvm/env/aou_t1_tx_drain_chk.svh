// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// T1-C48: a TX flit that LinkError interrupted drains, each beat once.
// A LinkError may leave Active between two beats of a DUT TX flit. The Adapter
// may then drain the rest of that flit in LinkError, with pl_stallreq and
// pl_trdy high (UCIe r3.0 10.3.3.7). The integration guide says what the DUT
// does ("UCIe / External Control and Status"): each accepted beat advances the
// flit, a request that stays high is acknowledged after the last one, and no
// new TX flit starts there.
// T1-C48 counts TX transfers in LinkError. It rejects more transfers than the
// interrupted flit had left and an acknowledge before those beats finish. Core
// reset cancels the remaining beats. The count does not check beat contents: a
// beat given twice in place of another keeps the count, and is not seen.
// These two checks have no time bound.
// Progress is a separate check with a bench limit, not a DUT requirement: no
// document says how fast the DUT must answer. While a request is high in
// LinkError, the clocks in which the DUT could go on (pl_trdy high with a beat
// left, or none left and no acknowledge) are counted, and `progress_limit` of
// them in a row without a beat or the acknowledge is reported as a hang. The
// count belongs to one request: a beat, the acknowledge, the withdrawal of the
// request or a reset clears it. +tx_drain_limit=N sets it, 0 turns it off.
// This is the DUT's documented behaviour, not a rule for every Protocol Layer:
// UCIe also lets one stop presenting and clean up, so the UCIe FDI model's
// monitor does not require it. Not judged: an acknowledge for a stall when
// LinkError interrupted no flit. At most one report of each kind per LinkError.
class aou_t1_tx_drain_chk extends uvm_component;
  `uvm_component_utils(aou_t1_tx_drain_chk)

  virtual aou_rst_if                       rst_vif;
  virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)) mb_vif[];   // per PHY
  int unsigned bpf[];         // beats of a flit, per PHY
  int unsigned progress_limit = 100;   // clocks (see the header); 0: off

  // Where each PHY's TX stands; a sequence that aims at a place reads them.
  int unsigned beat[];        // beats of the current flit taken before LinkError
  int unsigned cut[];         // beats the interrupted flit had left at LinkError
  int unsigned taken[];       // beats taken in this LinkError

  int unsigned n_cut;         // flits LinkError interrupted
  int unsigned n_drained;     // ... of them drained to their end
  int unsigned n_acked;       // ... and then acknowledged

  protected bit          le_q[];
  protected bit          sa_q[];
  protected bit          reported[];   // excess beat or early acknowledge
  protected bit          hung[];       // no progress
  protected int unsigned waited[];

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    void'($value$plusargs("tx_drain_limit=%d", progress_limit));
  endfunction

  // Called by the env once per PHY, in PHY order.
  function void add_phy(virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)) vif, int unsigned beats);
    int unsigned n = $size(mb_vif) + 1;
    mb_vif = new[n](mb_vif);
    bpf = new[n](bpf);
    mb_vif[n-1] = vif;
    bpf[n-1] = beats;
    beat = new[n];
    cut = new[n];
    taken = new[n];
    le_q = new[n];
    sa_q = new[n];
    reported = new[n];
    hung = new[n];
    waited = new[n];
  endfunction

  protected function void judge(int unsigned p, bit ok, string msg);
    if (reported[p]) return;
    aou_rule_log::check("T1-C48", get_type_name());
    if (ok) return;
    reported[p] = 1'b1;
    fail(p, msg);
  endfunction

  protected function void fail(int unsigned p, string msg);
    aou_rule_log::fire("T1-C48", get_type_name());
    `uvm_error(get_type_name(), $sformatf(
               {"T1-C48: phy%0d in LinkError, %s (the interrupted TX flit had %0d of %0d beats ",
                "left, %0d taken since)"}, p, msg, cut[p], bpf[p], taken[p]))
  endfunction

  protected function void sample_linkerror(int unsigned p, bit xfer);
    bit sr = mb_vif[p].mon_cb.pl_stallreq === 1'b1;
    bit sa = mb_vif[p].mon_cb.lp_stallack === 1'b1;
    if (!le_q[p]) begin
      cut[p] = beat[p] == 0 ? 0 : bpf[p] - beat[p];
      if (cut[p] != 0) n_cut++;
      taken[p] = 0;
      waited[p] = 0;
      reported[p] = 1'b0;
      hung[p] = 1'b0;
    end
    if (xfer) begin
      taken[p]++;
      waited[p] = 0;
      judge(p, taken[p] <= cut[p],
            "a TX beat taken with none left: a beat given twice, or a new flit started");
      if (taken[p] == cut[p]) n_drained++;
      return;
    end
    if (cut[p] == 0) return;
    if (sa && !sa_q[p]) begin
      judge(p, taken[p] >= cut[p], "lp_stallack rose before the end of the interrupted flit");
      if (taken[p] == cut[p]) n_acked++;
    end
    if (!sr || sa) begin
      waited[p] = 0;
    end else if (taken[p] >= cut[p] || mb_vif[p].mon_cb.pl_trdy === 1'b1) begin
      waited[p]++;
      if (progress_limit != 0 && waited[p] == progress_limit && !hung[p]) begin
        string due = "TX beat";
        if (taken[p] >= cut[p]) due = "lp_stallack";
        hung[p] = 1'b1;
        fail(p, $sformatf("no %s in %0d clocks it could come in (bench limit, +tx_drain_limit)",
                          due, progress_limit));
      end
    end
  endfunction

  task run_phase(uvm_phase phase);
    if (rst_vif == null) return;
    forever begin
      @(rst_vif.mon_cb);
      foreach (mb_vif[p]) begin
        logic [3:0] sts = mb_vif[p].mon_cb.pl_state_sts;
        bit xfer = mb_vif[p].mon_cb.lp_valid === 1'b1 && mb_vif[p].mon_cb.lp_irdy === 1'b1 &&
                   mb_vif[p].mon_cb.pl_trdy === 1'b1;
        if (rst_vif.mon_cb.rst_n !== 1'b1 || rst_vif.mon_cb.core_rst_n !== 1'b1) begin
          beat[p] = 0;
          cut[p] = 0;
          taken[p] = 0;
          waited[p] = 0;
        end else if (sts === FDI_STS_LINKERROR) begin
          sample_linkerror(p, xfer);
        end else begin
          if (le_q[p] || sts === FDI_STS_RESET) beat[p] = 0;
          if (xfer) beat[p] = (beat[p] + 1) % bpf[p];
        end
        le_q[p] = sts === FDI_STS_LINKERROR;
        sa_q[p] = mb_vif[p].mon_cb.lp_stallack === 1'b1;
      end
    end
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info(get_type_name(), $sformatf(
              "%0d TX flits interrupted by LinkError, %0d drained there, %0d then acknowledged",
              n_cut, n_drained, n_acked), UVM_LOW)
  endfunction
endclass
