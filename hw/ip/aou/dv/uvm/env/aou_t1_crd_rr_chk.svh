// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Credit return across RPs (MAS 3.9: with several RPs the DUT advertises
// credit only in the header MsgCredit field, for one RP per header; plan 3.19).
// T1-C03 is a progress check: in a window a test opens with window_start(),
// stating that every RP the DUT owes credit to can have it back (it has held
// the DUT's TX until the DUT dequeued everything it received), every owed RP
// gets a non-zero header MsgCredit within window_cycles; the checker closes
// the window itself. The order of those grants is coverage, not a check: AoU
// v0.8 (Resource Planes Support, implementation note) leaves the priority of
// credit grants implementation defined, and the MAS describes round robin
// without making it a guarantee. env.cg_crd_order records each window's order:
// the first grants name each owed RP once (in_turn), an owed RP is granted
// twice before all are served (twice), or a grant names an RP owed nothing
// (unowed). Headers for an RP the remote die lacks are left out of the window
// (the DUT advertises it credit too, tenstorrent/tt-oca-harness-aou#196).
// The test opens a window only once the DUT owes nothing (owes_nothing()) and
// has sent no non-zero header MsgCredit for a while (hdr_quiet()), so no
// header chosen before the window goes out in it. The DUT owes an RP what the
// remote model has consumed of the DUT's credit and not had back: per class,
// the RX FIFO's full credit (MAS 3.9, which T1-C40 checks the DUT advertises
// once quiet) minus what the model holds now. The most the model held since
// activation stands in where the full credit is not known; it alone can miss
// credit the DUT still owes, since the remote die may spend credit before the
// DUT has advertised all of it.
// How many RPs a window owed is coverage too (env.cg_crd_rr).
class aou_t1_crd_rr_chk extends uvm_component;
  `uvm_component_utils(aou_t1_crd_rr_chk)

  uvm_analysis_imp #(aou_l3_flit_item, aou_t1_crd_rr_chk) dut_flit_imp;

  aou_credit_mgr crd;
  int unsigned   n_rp = 1;
  aou_axi_vif_t  clk_vif;
  int unsigned   window_cycles = 4000;

  // A window's grant order (env.cg_crd_order; AOU_T1_RR_FC_ORDER's values).
  localparam int unsigned ORDER_IN_TURN = 0;
  localparam int unsigned ORDER_TWICE = 1;
  localparam int unsigned ORDER_UNOWED = 2;

  int unsigned s_owed;
  int unsigned s_order;
  covergroup cg_crd_rr;
    cp_owed: coverpoint s_owed {
      `AOU_T1_RR_FC_OWED(AOU_FC_CG)
    }
  endgroup
  covergroup cg_crd_order;
    cp_order: coverpoint s_order {
      `AOU_T1_RR_FC_ORDER(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_crd_rr;
  aou_fc_group fc_crd_order;

  protected bit          open;
  protected bit          order_done;
  protected bit          owed[AOU_RP_MAX];
  protected bit          seen[AOU_RP_MAX];
  protected int unsigned n_owed;
  protected int unsigned n_seen;
  protected int unsigned waited;
  protected int unsigned quiet;    // cycles since the last non-zero header MsgCredit
  protected int unsigned seq[$];
  protected int unsigned n_windows;
  protected int unsigned n_grants[AOU_RP_MAX];

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    dut_flit_imp = new("dut_flit_imp", this);
    cg_crd_rr = new();
    cg_crd_order = new();
    db = aou_fc_db::get();
    fc_crd_rr = db.group("env.cg_crd_rr", fresh);
    if (fresh) begin
      p = fc_crd_rr.cp("cp_owed"); `AOU_T1_RR_FC_OWED(AOU_FC_REG)
      fc_crd_rr.plan("3.19");
    end
    fc_crd_order = db.group("env.cg_crd_order", fresh);
    if (fresh) begin
      p = fc_crd_order.cp("cp_order"); `AOU_T1_RR_FC_ORDER(AOU_FC_REG)
      `AOU_T1_RR_FC_ORDER_TAG(AOU_FC_REG)
      fc_crd_order.plan("3.19");
    end
  endfunction

  function int unsigned owed_by_dut(int unsigned r);
    int unsigned n = 0;
    for (int unsigned c = 0; c < AOU_CC_NUM; c++) begin
      int unsigned full = crd.tx_full[r][c];
      if (crd.cfg != null && crd.cfg.dut_max_cred[r][c] > full) full = crd.cfg.dut_max_cred[r][c];
      if (full > crd.tx_cred[r][c]) n += full - crd.tx_cred[r][c];
    end
    return n;
  endfunction

  function bit owes_nothing();
    for (int unsigned r = 0; r < n_rp; r++) if (owed_by_dut(r) != 0) return 1'b0;
    return 1'b1;
  endfunction

  // The DUT has sent no non-zero header MsgCredit, for any RP, in the last n
  // cycles: no header it chose earlier is still on its way out.
  function bit hdr_quiet(int unsigned n);
    return quiet >= n;
  endfunction

  // The RPs whose headers a window judges: the DUT's, up to the remote die's
  // count (the DUT also advertises the RPs the remote die lacks,
  // tenstorrent/tt-oca-harness-aou#196).
  protected function int unsigned live_rps();
    if (crd != null && crd.cfg != null && crd.cfg.eff_rp_count() < n_rp)
      return crd.cfg.eff_rp_count();
    return n_rp;
  endfunction

  // Test intent: every owed credit can be returned now. Returns the number of
  // RPs the DUT owes credit to; with fewer than two there is nothing to order.
  function int unsigned window_start();
    string s = "";
    seq.delete();
    n_owed = 0;
    n_seen = 0;
    waited = 0;
    order_done = 1'b0;
    for (int unsigned r = 0; r < AOU_RP_MAX; r++) begin
      seen[r] = 1'b0;
      owed[r] = (r < live_rps()) && owed_by_dut(r) != 0;
      if (owed[r]) begin
        n_owed++;
        s = {s, $sformatf(" RP%0d=%0d", r, owed_by_dut(r))};
      end
    end
    `uvm_info(get_type_name(), {"credit window: DUT owes", s}, UVM_LOW)
    s_owed = n_owed;
    cg_crd_rr.sample();
    fc_crd_rr.sample(int'(n_owed));
    open = n_owed >= 2;
    return n_owed;
  endfunction

  function bit window_done();
    return !open;
  endfunction

  protected function void sample_order(int unsigned o);
    order_done = 1'b1;
    s_order = o;
    cg_crd_order.sample();
    fc_crd_order.sample(int'(o));
  endfunction

  protected function void window_stop();
    string miss = "";
    open = 1'b0;
    n_windows++;
    aou_rule_log::check("T1-C03", get_type_name());
    `uvm_info(get_type_name(), $sformatf("credit window: MsgCredit RP order %p", seq), UVM_LOW)
    if (n_seen == n_owed) return;
    for (int unsigned r = 0; r < AOU_RP_MAX; r++)
      if (owed[r] && !seen[r]) miss = {miss, $sformatf(" RP%0d", r)};
    aou_rule_log::fire("T1-C03", get_type_name());
    `uvm_error(get_type_name(), $sformatf(
        "T1-C03: no header MsgCredit for owed%s in %0d cycles (%0d of %0d owed RPs, order %p)",
        miss, waited, n_seen, n_owed, seq))
  endfunction

  function void write(aou_l3_flit_item it);
    bit [15:0] mc = {it.bytes[AOU_PH_BYTE[5]], it.bytes[AOU_PH_BYTE[4]]};
    int unsigned r;
    int unsigned n[AOU_CC_NUM];
    bit any = 1'b0;
    aou_credit_mgr::hdr_decode(mc, r, n);
    foreach (n[c]) if (n[c] != 0) any = 1'b1;
    if (!any) return;
    quiet = 0;
    if (r >= n_rp) return;
    n_grants[r]++;
    if (!open || r >= live_rps()) return;
    if (seq.size() < 2 * AOU_RP_MAX) seq.push_back(r);   // the log's record, kept short
    if (!order_done) begin
      if (!owed[r]) sample_order(ORDER_UNOWED);
      else if (seen[r]) sample_order(ORDER_TWICE);
      else if (n_seen + 1 == n_owed) sample_order(ORDER_IN_TURN);
    end
    if (owed[r] && !seen[r]) begin
      seen[r] = 1'b1;
      n_seen++;
    end
    if (n_seen == n_owed) window_stop();
  endfunction

  task run_phase(uvm_phase phase);
    if (clk_vif == null) return;
    forever begin
      @(clk_vif.mon_cb);
      if (quiet != '1) quiet++;
      if (!open) continue;
      waited++;
      if (waited >= window_cycles) window_stop();
    end
  endtask

  function void check_phase(uvm_phase phase);
    if (open) window_stop();
  endfunction

  function void report_phase(uvm_phase phase);
    if (n_windows != 0)
      `uvm_info(get_type_name(), $sformatf("%0d credit windows; header MsgCredits per RP %p",
                                           n_windows, n_grants), UVM_LOW)
  endfunction
endclass
