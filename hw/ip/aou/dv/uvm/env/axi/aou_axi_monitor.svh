// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Rebuilds complete transactions from the pins and publishes them on ap: a
// write after its B handshake, a read after its last R beat. W bursts pair with
// AWs in order whichever comes first. With cfg.checks_en it also checks the
// protocol rules AXI-R01..R20 (checkers/rules.csv), all from mon_cb samples.
// With cfg.cov_en it samples txn_cg, zero_cg, depth_cg and order_cg.
class aou_axi_monitor extends uvm_monitor;
  `uvm_component_utils(aou_axi_monitor)

  aou_axi_cfg cfg;
  uvm_analysis_port #(aou_axi_txn) ap;

  int unsigned n_wr;
  int unsigned n_rd;
  int unsigned n_b_zero;  // B valid in the cycle after the write's last AW/W handshake
  int unsigned n_r_zero;  // first R valid in the cycle after the AR handshake
  // The port's side, for coverage, set by the agent: 0 the bench is the
  // manager (a DUT S port), 1 the bench is the subordinate (a DUT M port).
  bit          sub_side = 1'b0;

  protected aou_axi_vif_t vif;
  protected longint unsigned cyc;
  protected bit [1023:0] data_mask;
  protected bit [127:0]  strb_mask;

  protected aou_axi_mon_item aw_q[$];   // AW seen, W burst not complete
  protected aou_axi_mon_item wb_q[$];   // complete W bursts with no AW yet
  protected bit [1023:0]     wd_q[$];   // W burst in progress
  protected bit [127:0]      ws_q[$];
  protected bit [15:0]       wu_q[$];
  protected time             wt_q[$];
  protected aou_axi_mon_item b_q[$];    // waiting for B
  protected aou_axi_mon_item r_q[$];    // waiting for R
  int unsigned n_aborted;
  // Evaluations of rule AXI-R<n>, for the rule ledger (count_checks()).
  localparam int N_RULE = 20;
  protected int unsigned n_chk[N_RULE + 1];
  protected bit          hw_rst_q;   // hw_resetn was low at the clock before
  // sw_reset_window(): open while software requests AOU_SW_RESET.
  protected bit          rst_win;
  // W bursts begun before the request whose AW has not been seen yet.
  protected int unsigned rst_w_first;

  protected longint unsigned b_start;
  protected longint unsigned r_start;

  // Previous cycle, for the handshake stability rules.
  protected logic        p_awvalid, p_awready, p_wvalid, p_wready, p_bvalid, p_bready;
  protected logic        p_arvalid, p_arready, p_rvalid, p_rready;
  protected logic [114:0] p_aw, p_ar;
  protected logic [1168:0] p_w;
  protected logic [27:0] p_b;
  protected logic [1052:0] p_r;

  // Sampled values for the covergroups.
  protected bit       cv_is_rd;
  protected bit [2:0] cv_size;
  protected bit [1:0] cv_len_bkt;
  protected bit       cv_unaligned;
  protected bit       cv_zero;
  protected bit       cv_port;
  protected int       cv_wr_os;
  protected int       cv_rd_os;
  protected int       cv_same;
  protected bit       cv_passed;

  covergroup txn_cg;
    cp_dir: coverpoint cv_is_rd {
      `AOU_AXI_FC_DIR(AOU_FC_CG)
    }
    cp_size: coverpoint cv_size {
      `AOU_AXI_FC_SIZE(AOU_FC_CG)
    }
    cp_len: coverpoint cv_len_bkt {
      `AOU_AXI_FC_LEN(AOU_FC_CG)
    }
    cp_align: coverpoint cv_unaligned {
      `AOU_AXI_FC_ALIGN(AOU_FC_CG)
    }
    x_txn: cross cp_dir, cp_size, cp_len, cp_align;
  endgroup

  // #64: a response at the minimum legal latency. zero_cycle is B's BVALID
  // rising in the first cycle after the later of the AW and W handshakes, or
  // the first R beat in the first cycle after AR: no idle cycle between. A
  // response in the handshake's own cycle would be illegal AXI.
  covergroup zero_cg;
    cp_dir: coverpoint cv_is_rd {
      `AOU_AXI_FC_DIR(AOU_FC_CG)
    }
    cp_zero: coverpoint cv_zero {
      `AOU_AXI_FC_ZERO(AOU_FC_CG)
    }
    x_zero: cross cp_dir, cp_zero;
  endgroup

  // Outstanding depth at each accepted request (AW or AR): writes and reads
  // in flight at the port together, and how many earlier requests of the same
  // direction and ID are still in flight.
  covergroup depth_cg;
    cp_port: coverpoint cv_port {
      `AOU_AXI_FC_PORT(AOU_FC_CG)
    }
    cp_dir: coverpoint cv_is_rd {
      `AOU_AXI_FC_DIR(AOU_FC_CG)
    }
    cp_wr_os: coverpoint cv_wr_os {
      `AOU_AXI_FC_OS(AOU_FC_CG)
    }
    cp_rd_os: coverpoint cv_rd_os {
      `AOU_AXI_FC_OS(AOU_FC_CG)
    }
    cp_same: coverpoint cv_same {
      `AOU_AXI_FC_SAME(AOU_FC_CG)
    }
    x_os: cross cp_port, cp_wr_os, cp_rd_os;
    x_same: cross cp_port, cp_dir, cp_same;
  endgroup

  // Completion order at each B and each read's last R beat: for the oldest
  // request of its direction, or ahead of an older one with another ID.
  covergroup order_cg;
    cp_port: coverpoint cv_port {
      `AOU_AXI_FC_PORT(AOU_FC_CG)
    }
    cp_dir: coverpoint cv_is_rd {
      `AOU_AXI_FC_DIR(AOU_FC_CG)
    }
    cp_order: coverpoint cv_passed {
      `AOU_AXI_FC_ORDER(AOU_FC_CG)
    }
    x_order: cross cp_port, cp_dir, cp_order;
  endgroup

  // The service's copies of the covergroups above, shared by every monitor.
  protected aou_fc_group fc_txn;
  protected aou_fc_group fc_zero;
  protected aou_fc_group fc_depth;
  protected aou_fc_group fc_order;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap      = new("ap", this);
    txn_cg  = new();
    zero_cg = new();
    depth_cg = new();
    order_cg = new();
    fc_declare();
  endfunction

  local function void fc_declare();
    aou_fc_db db = aou_fc_db::get();
    aou_fc_point p;
    bit fresh;
    fc_txn = db.group("axi.txn_cg", fresh);
    if (fresh) begin
      p = fc_txn.cp("cp_dir"); `AOU_AXI_FC_DIR(AOU_FC_REG)
      p = fc_txn.cp("cp_size"); `AOU_AXI_FC_SIZE(AOU_FC_REG)
      p = fc_txn.cp("cp_len"); `AOU_AXI_FC_LEN(AOU_FC_REG)
      p = fc_txn.cp("cp_align"); `AOU_AXI_FC_ALIGN(AOU_FC_REG)
      p = fc_txn.add_cross("x_txn", "cp_dir cp_size cp_len cp_align");
      `AOU_AXI_FC_X_TXN(AOU_FC_REG)
      fc_txn.plan("4.1 5.1", "cp_size");
      fc_txn.plan("11.13", "cp_len", "one");
      fc_txn.plan("4.9 5.9", "cp_len", "upto4|upto16|over16");
      fc_txn.plan("7.10", "cp_align", "aligned");
      fc_txn.plan("7.11", "cp_align", "unaligned");
      fc_txn.plan("4.1", "x_txn", "wr,*,one,*");
      fc_txn.plan("5.1", "x_txn", "rd,*,one,*");
      fc_txn.plan("4.9", "x_txn", "wr,*,upto4|upto16|over16,*");
      fc_txn.plan("5.9", "x_txn", "rd,*,upto4|upto16|over16,*");
      fc_txn.plan("11.13", "x_txn", "*,*,one,*");
      fc_txn.plan("7.10", "x_txn", "*,*,*,aligned");
      fc_txn.plan("7.11", "x_txn", "*,*,*,unaligned");
    end
    fc_zero = db.group("axi.zero_cg", fresh);
    if (fresh) begin
      p = fc_zero.cp("cp_dir"); `AOU_AXI_FC_DIR(AOU_FC_REG)
      p = fc_zero.cp("cp_zero"); `AOU_AXI_FC_ZERO(AOU_FC_REG)
      void'(fc_zero.add_cross("x_zero", "cp_dir cp_zero"));
      fc_zero.plan("16.16", "x_zero", "wr,zero_cycle");
    end
    fc_depth = db.group("axi.depth_cg", fresh);
    if (fresh) begin
      p = fc_depth.cp("cp_port"); `AOU_AXI_FC_PORT(AOU_FC_REG)
      p = fc_depth.cp("cp_dir"); `AOU_AXI_FC_DIR(AOU_FC_REG)
      p = fc_depth.cp("cp_wr_os"); `AOU_AXI_FC_OS(AOU_FC_REG)
      p = fc_depth.cp("cp_rd_os"); `AOU_AXI_FC_OS(AOU_FC_REG)
      p = fc_depth.cp("cp_same"); `AOU_AXI_FC_SAME(AOU_FC_REG)
      void'(fc_depth.add_cross("x_os", "cp_port cp_wr_os cp_rd_os"));
      void'(fc_depth.add_cross("x_same", "cp_port cp_dir cp_same"));
      // Writes and reads outstanding together: 2 + 2 and more (8.7), 4 + 4
      // and more (8.8, merged into 8.7).
      fc_depth.plan("8.7", "x_os", "*,os_2_3|os_4_up,os_2_3|os_4_up");
      fc_depth.plan("8.7 8.8", "x_os", "*,os_4_up,os_4_up");
      fc_depth.plan("8.13", "x_same", "*,*,one|two_up");
    end
    fc_order = db.group("axi.order_cg", fresh);
    if (fresh) begin
      p = fc_order.cp("cp_port"); `AOU_AXI_FC_PORT(AOU_FC_REG)
      p = fc_order.cp("cp_dir"); `AOU_AXI_FC_DIR(AOU_FC_REG)
      p = fc_order.cp("cp_order"); `AOU_AXI_FC_ORDER(AOU_FC_REG)
      void'(fc_order.add_cross("x_order", "cp_port cp_dir cp_order"));
      fc_order.plan("8.11", "x_order", "*,wr,passed");
      fc_order.plan("8.12", "x_order", "*,rd,passed");
    end
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    vif       = cfg.vif;
    data_mask = {1024{1'b1}} >> (1024 - 8 * cfg.data_bytes);
    strb_mask = {128{1'b1}} >> (128 - cfg.data_bytes);
  endfunction

  function int unsigned outstanding();
    return aw_q.size() + wb_q.size() + b_q.size() + r_q.size() + (wd_q.size() > 0);
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(vif.mon_cb);
      cyc++;
      if (cfg.checks_en) check_reset();
      if (vif.mon_cb.resetn !== 1'b1) begin
        reset_flush(1'b1);
      end else begin
        if (cfg.checks_en) check_stable();
        sample_cycle();
        save_prev();
      end
    end
  endtask

  function void check_phase(uvm_phase phase);
    if (!cfg.checks_en) return;
    n_chk[17] += n_wr + n_rd;
    count_checks();
    if (live_outstanding() > 0)
      `AOU_UJ_RULE_ERROR("AXI-R17", cfg.uj_path, cfg.rp, $sformatf(
          {"AXI-R17: at end of test %0d AW without W, ",
           "%0d W without AW, %0d W beats, %0d writes without B, %0d reads without RLAST"},
          aw_q.size(), wb_q.size(), wd_q.size(), b_q.size(), r_q.size()))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info(get_type_name(), $sformatf(
        "%0d writes, %0d reads, %0d zero-cycle B, %0d zero-cycle R", n_wr, n_rd, n_b_zero,
        n_r_zero), UVM_LOW)
  endfunction

  // The rule ledger counts a rule on the ports where it judges the DUT: the
  // request rules where the bench is the subordinate, the response rules where
  // it is the manager. AXI-R19 judges the bench's own requests.
  protected function void count_checks();
    for (int r = 1; r <= N_RULE; r++) begin
      if (r inside {3, 5, 7, 8, 9, 19} ? !sub_side : (r > 16 || sub_side))
        aou_rule_log::check($sformatf("AXI-R%02d", r), get_type_name(), n_chk[r]);
    end
  endfunction

  // Reset contract. bus_reset (the port's own reset, I_RESETN or AOU_SW_RESET):
  // forget in-flight transactions without publishing them, and don't judge the
  // handshakes the reset cut short. The reset loses those transactions and no
  // response to one may be presented after it (integration guide 3.1.1), so a
  // later response that answers no request is AXI-R07 or AXI-R08. Otherwise
  // (abort_traffic(); no reset) they stay tracked and are published if they
  // complete, but may never complete, so the end of test does not count them
  // as missing.
  function void reset_flush(bit bus_reset = 1'b1);
    if (!bus_reset) begin
      foreach (aw_q[k]) aw_q[k].txn.aborted = 1'b1;
      foreach (b_q[k]) b_q[k].txn.aborted = 1'b1;
      foreach (r_q[k]) r_q[k].txn.aborted = 1'b1;
      n_aborted += aw_q.size() + b_q.size() + r_q.size();
      return;
    end
    n_aborted += outstanding();
    clear();
  endfunction

  // Opened just before the APB write that requests AOU_SW_RESET and closed when
  // it completes: every transaction already on the bus, or whose first
  // handshake falls inside the window, is marked reset_outstanding.
  function void sw_reset_window(bit open);
    rst_win = open;
    if (!open) return;
    foreach (aw_q[k]) aw_q[k].txn.reset_outstanding = 1'b1;
    foreach (b_q[k]) b_q[k].txn.reset_outstanding = 1'b1;
    foreach (r_q[k]) r_q[k].txn.reset_outstanding = 1'b1;
    // W bursts pair with AWs in order, so aw_q and wb_q are never both
    // non-empty; with aw_q empty every burst begun belongs to a later AW.
    rst_w_first = aw_q.size() != 0 ? 0 : wb_q.size() + (wd_q.size() > 0);
  endfunction

  // In-flight transactions no reset has made optional.
  function int unsigned live_outstanding();
    int unsigned n = wb_q.size() + (wd_q.size() > 0);
    foreach (aw_q[k]) if (!aw_q[k].txn.aborted) n++;
    foreach (b_q[k]) if (!b_q[k].txn.aborted) n++;
    foreach (r_q[k]) if (!r_q[k].txn.aborted) n++;
    return n;
  endfunction

  protected function void clear();
    aw_q.delete();
    wb_q.delete();
    wd_q.delete();
    ws_q.delete();
    wu_q.delete();
    wt_q.delete();
    b_q.delete();
    r_q.delete();
    rst_w_first = 0;
    p_awvalid = 1'b0;
    p_wvalid  = 1'b0;
    p_bvalid  = 1'b0;
    p_arvalid = 1'b0;
    p_rvalid  = 1'b0;
  endfunction

  protected function logic [114:0] aw_payload();
    return {vif.mon_cb.awid, vif.mon_cb.awaddr, vif.mon_cb.awlen, vif.mon_cb.awsize,
            vif.mon_cb.awburst, vif.mon_cb.awlock, vif.mon_cb.awcache, vif.mon_cb.awprot,
            vif.mon_cb.awqos, vif.mon_cb.awuser};
  endfunction

  protected function logic [114:0] ar_payload();
    return {vif.mon_cb.arid, vif.mon_cb.araddr, vif.mon_cb.arlen, vif.mon_cb.arsize,
            vif.mon_cb.arburst, vif.mon_cb.arlock, vif.mon_cb.arcache, vif.mon_cb.arprot,
            vif.mon_cb.arqos, vif.mon_cb.aruser};
  endfunction

  protected function logic [1168:0] w_payload();
    return {vif.mon_cb.wdata, vif.mon_cb.wstrb, vif.mon_cb.wlast, vif.mon_cb.wuser};
  endfunction

  protected function logic [27:0] b_payload();
    return {vif.mon_cb.bid, vif.mon_cb.bresp, vif.mon_cb.buser};
  endfunction

  protected function logic [1052:0] r_payload();
    return {vif.mon_cb.rid, vif.mon_cb.rdata, vif.mon_cb.rresp, vif.mon_cb.rlast,
            vif.mon_cb.ruser};
  endfunction

  protected function void save_prev();
    p_awvalid = vif.mon_cb.awvalid;
    p_awready = vif.mon_cb.awready;
    p_wvalid  = vif.mon_cb.wvalid;
    p_wready  = vif.mon_cb.wready;
    p_bvalid  = vif.mon_cb.bvalid;
    p_bready  = vif.mon_cb.bready;
    p_arvalid = vif.mon_cb.arvalid;
    p_arready = vif.mon_cb.arready;
    p_rvalid  = vif.mon_cb.rvalid;
    p_rready  = vif.mon_cb.rready;
    p_aw      = aw_payload();
    p_ar      = ar_payload();
    p_w       = w_payload();
    p_b       = b_payload();
    p_r       = r_payload();
  endfunction

  // All byte lanes in m, as a data mask.
  protected function bit [1023:0] lane_bits(bit [127:0] m);
    bit [1023:0] d;
    foreach (m[l]) d[8*l +: 8] = {8{m[l]}};
    return d;
  endfunction

  // The payload of a handshake is known. AXI leaves the unused byte lanes of WDATA
  // and RDATA undefined, so data counts only in the lanes set in lanes, and is
  // looked at in detail only when some bit of it is unknown.
  protected function void check_known(string ch, bit ctl_unknown, logic [1023:0] data = '0,
                                      bit [127:0] lanes = '0);
    n_chk[18]++;
    if (ctl_unknown)
      `AOU_UJ_RULE_ERROR("AXI-R18", cfg.uj_path, cfg.rp, $sformatf(
          "AXI-R18: the %s payload is X or Z at its handshake", ch))
    if ($isunknown(data & data_mask) && $isunknown(data & data_mask & lane_bits(lanes)))
      `AOU_UJ_RULE_ERROR("AXI-R18", cfg.uj_path, cfg.rp, $sformatf(
          "AXI-R18: %sDATA is X or Z on an active byte lane", ch))
  endfunction

  // AXI-R20, on the VALIDs the DUT drives: low at every clock that samples I_RESETN
  // low, the first one included (the reset is asynchronous), and at the first clock
  // that samples it high, as VALID may rise only after that clock (AXI4 A3.1.2). Not
  // for AOU_SW_RESET (DECISIONS D19).
  protected function void check_reset();
    bit in_rst = vif.mon_cb.hw_resetn === 1'b0;
    if (in_rst || hw_rst_q) begin
      n_chk[20]++;
      if ((sub_side ? {vif.mon_cb.awvalid, vif.mon_cb.wvalid, vif.mon_cb.arvalid} :
                      {1'b0, vif.mon_cb.bvalid, vif.mon_cb.rvalid}) !== 3'b000)
        `AOU_UJ_RULE_ERROR("AXI-R20", cfg.uj_path, cfg.rp, $sformatf(
            "AXI-R20: %s not low %s", sub_side ? "AWVALID, WVALID or ARVALID" :
            "BVALID or RVALID", in_rst ? "in reset" : "at the first clock after reset"))
    end
    hw_rst_q = in_rst;
  endfunction

  // Once VALID is high it stays high, with a stable payload, until READY.
  protected function void check_stable();
    if ($isunknown({vif.mon_cb.awvalid, vif.mon_cb.wvalid, vif.mon_cb.bvalid,
                    vif.mon_cb.arvalid, vif.mon_cb.rvalid, vif.mon_cb.awready,
                    vif.mon_cb.wready, vif.mon_cb.bready, vif.mon_cb.arready,
                    vif.mon_cb.rready}))
      `AOU_UJ_RULE_ERROR("AXI-R18", cfg.uj_path, cfg.rp,
                         "AXI-R18: a VALID or READY signal is X or Z out of reset")
    n_chk[1] += int'(p_awvalid === 1'b1 && p_awready !== 1'b1);
    n_chk[2] += int'(p_wvalid === 1'b1 && p_wready !== 1'b1);
    n_chk[3] += int'(p_bvalid === 1'b1 && p_bready !== 1'b1);
    n_chk[4] += int'(p_arvalid === 1'b1 && p_arready !== 1'b1);
    n_chk[5] += int'(p_rvalid === 1'b1 && p_rready !== 1'b1);
    if (p_awvalid === 1'b1 && p_awready !== 1'b1 &&
        (vif.mon_cb.awvalid !== 1'b1 || aw_payload() !== p_aw))
      `AOU_UJ_RULE_ERROR("AXI-R01", cfg.uj_path, cfg.rp,
          "AXI-R01: AWVALID dropped or AW payload changed before AWREADY")
    if (p_wvalid === 1'b1 && p_wready !== 1'b1 &&
        (vif.mon_cb.wvalid !== 1'b1 || w_payload() !== p_w))
      `AOU_UJ_RULE_ERROR("AXI-R02", cfg.uj_path, cfg.rp,
          "AXI-R02: WVALID dropped or W payload changed before WREADY")
    if (p_bvalid === 1'b1 && p_bready !== 1'b1 &&
        (vif.mon_cb.bvalid !== 1'b1 || b_payload() !== p_b))
      `AOU_UJ_RULE_ERROR("AXI-R03", cfg.uj_path, cfg.rp,
          "AXI-R03: BVALID dropped or B payload changed before BREADY")
    if (p_arvalid === 1'b1 && p_arready !== 1'b1 &&
        (vif.mon_cb.arvalid !== 1'b1 || ar_payload() !== p_ar))
      `AOU_UJ_RULE_ERROR("AXI-R04", cfg.uj_path, cfg.rp,
          "AXI-R04: ARVALID dropped or AR payload changed before ARREADY")
    if (p_rvalid === 1'b1 && p_rready !== 1'b1 &&
        (vif.mon_cb.rvalid !== 1'b1 || r_payload() !== p_r))
      `AOU_UJ_RULE_ERROR("AXI-R05", cfg.uj_path, cfg.rp,
          "AXI-R05: RVALID dropped or R payload changed before RREADY")
  endfunction

  protected function void sample_cycle();
    bit aw_hs = vif.mon_cb.awvalid === 1'b1 && vif.mon_cb.awready === 1'b1;
    bit ar_hs = vif.mon_cb.arvalid === 1'b1 && vif.mon_cb.arready === 1'b1;
    if (vif.mon_cb.bvalid === 1'b1 && !(p_bvalid === 1'b1 && p_bready !== 1'b1)) b_start = cyc;
    if (vif.mon_cb.rvalid === 1'b1 && !(p_rvalid === 1'b1 && p_rready !== 1'b1)) r_start = cyc;
    if (aw_hs) on_aw();
    if (vif.mon_cb.wvalid === 1'b1 && vif.mon_cb.wready === 1'b1) on_w();
    pair_writes();
    if (vif.mon_cb.bvalid === 1'b1 && vif.mon_cb.bready === 1'b1) on_b();
    if (ar_hs) on_ar();
    if (vif.mon_cb.rvalid === 1'b1 && vif.mon_cb.rready === 1'b1) on_r();
    // The depth a new request sees counts what is still outstanding once the
    // cycle's completions are done: a request accepted in the cycle an older
    // one completes never overlaps it.
    if (cfg.cov_en && aw_hs) sample_depth(1'b0, vif.mon_cb.awid);
    if (cfg.cov_en && ar_hs) sample_depth(1'b1, vif.mon_cb.arid);
  endfunction

  protected function aou_axi_mon_item new_item(aou_axi_dir_e dir);
    aou_axi_mon_item it = aou_axi_mon_item::type_id::create("it");
    aou_axi_txn t = aou_axi_txn::type_id::create("txn");
    t.dir        = dir;
    t.rp         = cfg.rp;
    t.local_side = cfg.local_side;
    t.data_bytes = cfg.data_bytes;
    t.t_addr     = $time;
    t.reset_outstanding = rst_win;
    it.txn       = t;
    it.addr_cyc  = cyc;
    return it;
  endfunction

  protected function void on_aw();
    aou_axi_mon_item it = new_item(AOU_AXI_WR);
    it.txn.id    = vif.mon_cb.awid;
    it.txn.addr  = vif.mon_cb.awaddr;
    it.txn.len   = vif.mon_cb.awlen;
    it.txn.size  = vif.mon_cb.awsize;
    it.txn.burst = vif.mon_cb.awburst;
    it.txn.lock  = vif.mon_cb.awlock;
    it.txn.cache = vif.mon_cb.awcache;
    it.txn.prot  = vif.mon_cb.awprot;
    it.txn.qos   = vif.mon_cb.awqos;
    it.txn.user  = vif.mon_cb.awuser;
    if (rst_w_first > 0) begin
      it.txn.reset_outstanding = 1'b1;
      rst_w_first--;
    end
    if (cfg.checks_en) check_known("AW", $isunknown(aw_payload()));
    check_addr(it.txn, "AW");
    aw_q.push_back(it);
  endfunction

  protected function void on_ar();
    aou_axi_mon_item it = new_item(AOU_AXI_RD);
    it.txn.id    = vif.mon_cb.arid;
    it.txn.addr  = vif.mon_cb.araddr;
    it.txn.len   = vif.mon_cb.arlen;
    it.txn.size  = vif.mon_cb.arsize;
    it.txn.burst = vif.mon_cb.arburst;
    it.txn.lock  = vif.mon_cb.arlock;
    it.txn.cache = vif.mon_cb.arcache;
    it.txn.prot  = vif.mon_cb.arprot;
    it.txn.qos   = vif.mon_cb.arqos;
    it.txn.user  = vif.mon_cb.aruser;
    it.txn.data  = new[it.txn.beats()];
    it.txn.rresp = new[it.txn.beats()];
    it.txn.ruser = new[it.txn.beats()];
    it.txn.t_r   = new[it.txn.beats()];
    if (cfg.checks_en) check_known("AR", $isunknown(ar_payload()));
    check_addr(it.txn, "AR");
    r_q.push_back(it);
  endfunction

  protected function void check_addr(aou_axi_txn t, string ch);
    int unsigned total;
    if (!cfg.checks_en) return;
    for (int r = 10; r <= 14; r++) n_chk[r]++;
    n_chk[15] += int'(t.lock);
    n_chk[19] += int'(cfg.incr_only);
    if (t.burst == 2'b11)
      `AOU_UJ_RULE_ERROR("AXI-R12", cfg.uj_path, cfg.rp, $sformatf(
          "AXI-R12: %s burst type is reserved: %s", ch, t.convert2string()))
    else if (cfg.incr_only && t.burst != AOU_AXI_INCR)
      `AOU_UJ_RULE_ERROR("AXI-R19", cfg.uj_path, cfg.rp, $sformatf(
          "AXI-R19: %s burst type %0d on an INCR-only port (test stimulus error): %s", ch,
          t.burst, t.convert2string()))
    if ((32'd1 << t.size) > cfg.data_bytes)
      `AOU_UJ_RULE_ERROR("AXI-R13", cfg.uj_path, cfg.rp, $sformatf(
          "AXI-R13: %s size %0d is wider than the %0d-byte bus", ch, t.size, cfg.data_bytes))
    if (t.crosses_4k())
      `AOU_UJ_RULE_ERROR("AXI-R10", cfg.uj_path, cfg.rp, $sformatf(
          "AXI-R10: %s INCR burst crosses 4KB: %s", ch, t.convert2string()))
    if (t.burst == AOU_AXI_WRAP &&
        (!(t.len inside {8'd1, 8'd3, 8'd7, 8'd15}) || (t.addr & (64'(t.beat_bytes()) - 1)) != 0))
      `AOU_UJ_RULE_ERROR("AXI-R11", cfg.uj_path, cfg.rp, $sformatf(
          "AXI-R11: %s WRAP needs len 2/4/8/16 and an aligned start: %s", ch, t.convert2string()))
    if (t.burst == AOU_AXI_FIXED && t.len > 15)
      `AOU_UJ_RULE_ERROR("AXI-R14", cfg.uj_path, cfg.rp, $sformatf(
          "AXI-R14: %s FIXED burst longer than 16 beats: %s", ch, t.convert2string()))
    if (t.lock) begin
      total = t.beats() * t.beat_bytes();
      if (total > 128 || (total & (total - 1)) != 0 || t.len > 15 ||
          (t.addr & (64'(total) - 1)) != 0)
        `AOU_UJ_RULE_ERROR("AXI-R15", cfg.uj_path, cfg.rp, $sformatf(
            "AXI-R15: %s exclusive access must be 2^n bytes up to 128, aligned, 16 beats max: %s",
            ch, t.convert2string()))
    end
  endfunction

  protected function void on_w();
    aou_axi_mon_item it;
    if (cfg.checks_en)
      check_known("W", $isunknown({vif.mon_cb.wstrb & strb_mask, vif.mon_cb.wlast,
                                   vif.mon_cb.wuser}), vif.mon_cb.wdata, vif.mon_cb.wstrb);
    if (rst_win && wd_q.size() == 0 && aw_q.size() == 0) rst_w_first++;
    wd_q.push_back(vif.mon_cb.wdata & data_mask);
    ws_q.push_back(vif.mon_cb.wstrb);
    wu_q.push_back(vif.mon_cb.wuser);
    wt_q.push_back($time);
    // The burst in progress belongs to the first AW still without W data.
    if (cfg.checks_en && aw_q.size() > wb_q.size() && wb_q.size() == 0 &&
        wd_q.size() == aw_q[0].txn.beats() + 1)
      `AOU_UJ_RULE_ERROR("AXI-R06", cfg.uj_path, cfg.rp, $sformatf(
          "AXI-R06: W burst runs past AWLEN without WLAST: %s", aw_q[0].txn.convert2string()))
    if (vif.mon_cb.wlast === 1'b1) begin
      it = aou_axi_mon_item::type_id::create("it");
      it.txn = aou_axi_txn::type_id::create("txn");
      it.txn.data  = new[wd_q.size()];
      it.txn.strb  = new[ws_q.size()];
      it.txn.wuser = new[wu_q.size()];
      it.txn.t_w   = new[wt_q.size()];
      foreach (wd_q[k]) begin
        it.txn.data[k]  = wd_q[k];
        it.txn.strb[k]  = ws_q[k];
        it.txn.wuser[k] = wu_q[k];
        it.txn.t_w[k]   = wt_q[k];
      end
      it.w_cyc = cyc;
      wd_q.delete();
      ws_q.delete();
      wu_q.delete();
      wt_q.delete();
      wb_q.push_back(it);
    end
  endfunction

  protected function void pair_writes();
    aou_axi_mon_item it;
    aou_axi_mon_item w;
    while (aw_q.size() > 0 && wb_q.size() > 0) begin
      it = aw_q.pop_front();
      w  = wb_q.pop_front();
      it.txn.data  = w.txn.data;
      it.txn.strb  = w.txn.strb;
      it.txn.wuser = w.txn.wuser;
      it.txn.t_w   = w.txn.t_w;
      it.w_cyc     = w.w_cyc;
      if (cfg.checks_en) begin
        n_chk[6]++;
        n_chk[16] += it.txn.strb.size();
        if (it.txn.data.size() != it.txn.beats())
          `AOU_UJ_RULE_ERROR("AXI-R06", cfg.uj_path, cfg.rp, $sformatf(
              "AXI-R06: WLAST after %0d beats, AWLEN says %0d: %s", it.txn.data.size(),
              it.txn.beats(), it.txn.convert2string()))
        foreach (it.txn.strb[i]) begin
          if ((it.txn.strb[i] & ~(it.txn.lane_mask(i) & strb_mask)) != '0)
            `AOU_UJ_RULE_ERROR("AXI-R16", cfg.uj_path, cfg.rp, $sformatf(
                "AXI-R16: WSTRB %0h on inactive lanes in beat %0d (active %0d..%0d): %s",
                it.txn.strb[i], i, it.txn.lane_lo(i), it.txn.lane_hi(i), it.txn.convert2string()))
        end
      end
      b_q.push_back(it);
    end
  endfunction

  protected function void on_b();
    aou_axi_mon_item it;
    bit [9:0] id = vif.mon_cb.bid;
    longint unsigned last_hs;
    if (cfg.checks_en) n_chk[7]++;
    if (cfg.checks_en) check_known("B", $isunknown(b_payload()));
    foreach (b_q[k]) begin
      if (b_q[k].txn.id == id) begin
        it = b_q[k];
        b_q.delete(k);
        it.txn.bresp  = vif.mon_cb.bresp;
        it.txn.buser  = vif.mon_cb.buser;
        it.txn.t_done = $time;
        last_hs = it.addr_cyc > it.w_cyc ? it.addr_cyc : it.w_cyc;
        // AXI4 A3.3.1: BVALID waits for both handshakes. One already high in the
        // cycle that completes them was raised without knowing of it.
        if (cfg.checks_en && b_start <= last_hs)
          `AOU_UJ_RULE_ERROR("AXI-R07", cfg.uj_path, cfg.rp, $sformatf(
              "AXI-R07: BVALID rose %0d cycles before the write's last AW/W handshake was over: %s",
              last_hs + 1 - b_start, it.txn.convert2string()))
        if (b_start == last_hs + 1) n_b_zero++;
        if (cfg.cov_en) begin
          sample_zero(1'b0, b_start == last_hs + 1);
          sample_order(1'b0, k > 0);
        end
        publish(it.txn);
        n_wr++;
        return;
      end
    end
    if (cfg.checks_en)
      `AOU_UJ_RULE_ERROR("AXI-R07", cfg.uj_path, cfg.rp, $sformatf(
          "AXI-R07: B ID %0h matches no write whose AW and last W handshakes are done", id))
  endfunction

  protected function void on_r();
    aou_axi_mon_item it;
    bit [9:0] id = vif.mon_cb.rid;
    bit last;
    if (cfg.checks_en) n_chk[8]++;
    if (cfg.checks_en)
      check_known("R", $isunknown({vif.mon_cb.rid, vif.mon_cb.rresp, vif.mon_cb.rlast,
                                   vif.mon_cb.ruser}));
    foreach (r_q[k]) begin
      if (r_q[k].txn.id == id) begin
        it = r_q[k];
        if (cfg.checks_en) n_chk[9]++;
        if (it.beats == 0) begin
          it.first_cyc = r_start;
          if (cfg.checks_en && r_start <= it.addr_cyc)
            `AOU_UJ_RULE_ERROR("AXI-R08", cfg.uj_path, cfg.rp, $sformatf(
                "AXI-R08: RVALID rose %0d cycles before the read's AR handshake was over: %s",
                it.addr_cyc + 1 - r_start, it.txn.convert2string()))
        end
        if (it.beats < it.txn.beats()) begin
          // The data of an error beat has no meaning.
          if (cfg.checks_en && !vif.mon_cb.rresp[1])
            check_known("R", 1'b0, vif.mon_cb.rdata, it.txn.lane_mask(it.beats));
          it.txn.data[it.beats]  = vif.mon_cb.rdata & data_mask;
          it.txn.rresp[it.beats] = vif.mon_cb.rresp;
          it.txn.ruser[it.beats] = vif.mon_cb.ruser;
          it.txn.t_r[it.beats]   = $time;
        end
        it.beats++;
        last = (it.beats >= it.txn.beats());
        if (cfg.checks_en && (vif.mon_cb.rlast === 1'b1) != last)
          `AOU_UJ_RULE_ERROR("AXI-R09", cfg.uj_path, cfg.rp, $sformatf(
              "AXI-R09: RLAST=%0b on beat %0d of %0d: %s", vif.mon_cb.rlast, it.beats,
              it.txn.beats(), it.txn.convert2string()))
        if (last || vif.mon_cb.rlast === 1'b1) begin
          r_q.delete(k);
          it.txn.t_done = $time;
          if (it.first_cyc == it.addr_cyc + 1) n_r_zero++;
          if (cfg.cov_en) begin
            sample_zero(1'b1, it.first_cyc == it.addr_cyc + 1);
            sample_order(1'b1, k > 0);
          end
          publish(it.txn);
          n_rd++;
        end
        return;
      end
    end
    if (cfg.checks_en)
      `AOU_UJ_RULE_ERROR("AXI-R08", cfg.uj_path, cfg.rp, $sformatf(
          "AXI-R08: R ID %0h matches no outstanding read", id))
  endfunction

  protected function void sample_zero(bit is_rd, bit zero);
    cv_is_rd = is_rd;
    cv_zero  = zero;
    zero_cg.sample();
    fc_zero.sample(int'(cv_is_rd), int'(cv_zero));
  endfunction

  // At the end of the cycle of an AW or AR handshake: the request has joined
  // aw_q or r_q, and the cycle's B and last R have left them (sample_cycle()).
  // Writes outstanding are those accepted without their B (aw_q, then b_q
  // once their W is complete); a W burst whose AW has not come is no request yet.
  // Neither group samples while a test has given up on the port (aou_unjudged).
  protected function void sample_depth(bit is_rd, bit [9:0] id);
    int same = -1;  // the new request itself matches
    if (aou_unjudged::off(cfg.uj_path, cfg.rp)) return;
    if (is_rd) begin
      foreach (r_q[k]) if (r_q[k].txn.id == id) same++;
    end else begin
      foreach (aw_q[k]) if (aw_q[k].txn.id == id) same++;
      foreach (b_q[k]) if (b_q[k].txn.id == id) same++;
    end
    cv_port  = sub_side;
    cv_is_rd = is_rd;
    cv_wr_os = aw_q.size() + b_q.size();
    cv_rd_os = r_q.size();
    cv_same  = same;
    depth_cg.sample();
    fc_depth.sample(int'(cv_port), int'(cv_is_rd), cv_wr_os, cv_rd_os, cv_same);
  endfunction

  // At a write's B or a read's last R beat. b_q and r_q are in request order
  // and a response matches the oldest entry of its ID, so an entry after the
  // first means an older request with another ID is still outstanding.
  protected function void sample_order(bit is_rd, bit passed);
    if (aou_unjudged::off(cfg.uj_path, cfg.rp)) return;
    cv_port   = sub_side;
    cv_is_rd  = is_rd;
    cv_passed = passed;
    order_cg.sample();
    fc_order.sample(int'(cv_port), int'(cv_is_rd), int'(cv_passed));
  endfunction

  protected function void publish(aou_axi_txn t);
    if (cfg.cov_en) begin
      cv_is_rd     = (t.dir == AOU_AXI_RD);
      cv_size      = t.size;
      cv_len_bkt   = t.len == 0 ? 2'd0 : t.len < 4 ? 2'd1 : t.len < 16 ? 2'd2 : 2'd3;
      cv_unaligned = (t.addr & (64'(t.beat_bytes()) - 1)) != 0;
      txn_cg.sample();
      fc_txn.sample(int'(cv_is_rd), int'(cv_size), int'(cv_len_bkt), int'(cv_unaligned));
    end
    `uvm_info(get_type_name(), t.convert2string(), UVM_HIGH)
    ap.write(t);
  endfunction
endclass
