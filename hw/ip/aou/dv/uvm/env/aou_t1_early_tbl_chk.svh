// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Early-response table backpressure (MAS 3.7.5/3.7.6, plan 16.11/16.12), on
// every RP whose EARLY_BRESP_EN is set (register mirror), in every test. Every
// write accepted with EARLY_BRESP_EN set, bufferable or not, holds a table
// entry from its WLAST until the DUT has received and consumed the remote
// die's actual B; with RPn_S_WR_MO_CNT entries held the DUT accepts no AW. Whether
// the setting applied to a write is aou_early_bresp_chk's call, by the
// setting when its AW was accepted (en_applied()): a write accepted with it
// clear, or where a change may or may not apply yet, is not counted, nor is
// its WriteResp, so the count stays a lower bound across a change. A test
// that does not declare early response (aou_t1_env_cfg::early_used()) builds
// no aou_early_bresp_chk, and nothing then knows which writes are answered
// early: an AW accepted with EARLY_BRESP_EN set in the mirror is then fatal.
// The DUT consumes that B only once any early B it is offering on the S port
// has been taken, so an S-port manager holding BREADY low keeps the entry
// held; where the asymmetric RP mapping merges ports onto one lane, the
// remote B for one port also waits behind another port's. The checker
// counts an entry from the S-port WLAST handshake until the remote die sends
// the WriteResp, a lower bound of the occupancy (the WriteResp is still on
// its way to the DUT). A WriteResp frees the entry
// of a WriteReq of the DUT's still unanswered with its ID from the local port
// it returns to (the oldest write of that ID: same-ID responses come in
// order, AXI A5.2). One that matches none, even when another port has that ID
// open (a stray the remote die sends on purpose), frees no entry: with the
// subordinate ID check on, the DUT drops it (MAS 7.2.2), and the S port stays
// judged.
//   FEAT-R15: no S-port AW is accepted while RPn_S_WR_MO_CNT entries are held.
//   FEAT-R16: an AW held while the table was full is accepted within
//             free_bound cycles of the WriteResp that frees an entry. Cycles
//             in which the manager refuses a B (BVALID without BREADY) on the
//             same port, or on a port the asymmetric RP mapping merges onto
//             the same lane, are backpressure and are not counted.
//   FEAT-R21 (plan 16.17) is not checked: PR #89 removed the
//             O_PENDING_CNT_OVER it observed (MAS 3.7.5) for a write-transaction
//             watchdog (INT_EARLY_WDT_ERR), which aou_t1_irq_chk and
//             aou_t1_wdt_chk check. With
//             over_chk (+early_over) the watchdog pin is counted while an AW
//             waits at the limit, for the report.
// Whether a run filled the table and saw a stall end is coverage
// (env.cg_early_tbl), not a check.
//
// The checker also counts every S port's outstanding requests at its pins
// (reads from the AR handshake to the last R beat's, writes from the AW
// handshake to the B's), on every RP in every test, and judges the limit that
// the subordinate ID check puts on them (MAS "Outstanding-Count Limits").
//   FEAT-R40: with AXI_SLV_ID_MISMATCH_EN set (register mirror), the port has
//             at most RPn_S_RD_MO_CNT reads outstanding, and at most
//             RPn_S_WR_MO_CNT writes with early response on. With early
//             response off, two more writes may be outstanding: the ID check
//             no longer counts a write whose response waits in the two-entry
//             register slice behind it. Where a change of EARLY_BRESP_EN may
//             or may not apply to a write yet, the larger limit is used.
// env.cg_s_limit records an AR and an AW that waited at the limit with the
// check on, and the writes held past the limit in the register slice.
//
// It is also the scoreboard's read filter (aou_sb_rd_filter). The DUT answers a
// write early, before it reaches the remote die, and has nothing that holds a
// later read of the same bytes behind it (MAS 3.7, Write Early Response
// Controller), while AXI4 A6.5 lets a manager count on a read issued after a
// write's response seeing that write. Integrators who enable early response
// guarantee that no read overlaps such a write, so the bench does not check the
// data of a local read that does: one whose AR was accepted after the B of a
// local write it overlaps (on any RP) that had not landed at the remote die by
// then. That is decided at the AR handshake, from the writes the scoreboard
// keeps for their landing (aou_scoreboard::early_overlap()), since the write
// may land while the read is in flight and the read may still have seen the
// bytes from before it. Every other read is checked as usual, on an RP with
// early response on or not; each read let through counts as cp_ev
// rd_data_unchecked. The local managers keep a write's page reserved until it
// lands (aou_axi_landing), so random traffic does not reach it; the early
// response test's overlap mode does.
`uvm_analysis_imp_decl(_etb_dut)

typedef class aou_early_bresp_chk;

// An S-port write aou_t1_early_tbl_chk follows: its AW time and, from its
// WLAST, whether it took an early-table entry, which its WriteResp frees.
class aou_t1_early_tbl_wr;
  time t;
  bit  took;
endclass

class aou_t1_early_tbl_chk extends uvm_component implements aou_sb_rd_filter;
  `uvm_component_utils(aou_t1_early_tbl_chk)

  uvm_analysis_imp #(aou_msg, aou_t1_early_tbl_chk) rem_msg_imp;   // L3 ap_tx_msg
  uvm_analysis_imp_etb_dut #(aou_msg, aou_t1_early_tbl_chk) dut_msg_imp;  // L3 ap_rx_msg

  aou_t1_env_cfg cfg;
  aou_core       rm;
  aou_t1_rp_map_chk rp_map;   // the port a WriteResp is for; null: the RP it names
  aou_scoreboard sb;          // asked at each local AR (early_overlap()); null: no reads skipped
  aou_early_bresp_chk bresp;  // the setting each write was accepted under; null: not built
  aou_axi_vif_t  vif[];
  int unsigned   free_bound = 1000;
  bit            over_chk = 1'b0;

  int unsigned s_ev;
  covergroup cg_early_tbl;
    cp_ev: coverpoint s_ev {
      `AOU_T1_EARLY_FC_EV(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_early_tbl;
  int unsigned s_lim;
  covergroup cg_s_limit;
    cp_ev: coverpoint s_lim {
      `AOU_T1_S_LIMIT_FC_EV(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_s_limit;

  // S-port requests outstanding per RP: [0] writes, [1] reads; and whether an
  // AW or AR has been waiting at the limit since an earlier cycle.
  protected int unsigned  n_os[AOU_RP_MAX][2];
  protected bit           os_wait[AOU_RP_MAX][2];
  protected int unsigned  os_max[AOU_RP_MAX][2];   // most seen with the ID check on
  protected uvm_reg_field f_idchk[AOU_RP_MAX];

  // Entries taken (WLAST of a write accepted with EARLY_BRESP_EN set) and
  // freed (its WriteResp), per RP.
  protected int unsigned wlast[AOU_RP_MAX];
  protected int unsigned freed[AOU_RP_MAX];
  // Per RP: the writes whose WLAST has not come, and WLASTs that came before
  // their AW (W ahead of AW); per {port, S-port ID}: the writes the remote die
  // has not answered, oldest first. Whether a write takes an entry is asked
  // once, one cycle after its WLAST (aw_t, wl), once aou_early_bresp_chk has
  // taken that cycle in, and kept: its WriteResp frees what it took, even if
  // a later change in the same window makes its setting uncertain.
  protected aou_t1_early_tbl_wr aw_q[AOU_RP_MAX][$];
  protected int unsigned w_ahead[AOU_RP_MAX];
  protected aou_t1_early_tbl_wr own_q[bit [11:0]][$];
  protected time         aw_t[AOU_RP_MAX];
  protected bit [9:0]    aw_id[AOU_RP_MAX];
  protected bit          aw_new[AOU_RP_MAX];
  protected bit          wl[AOU_RP_MAX];
  // The DUT's WriteReqs not yet answered by the remote die, by local port and
  // wire ID ({port, ID}).
  protected int unsigned wr_open[bit [11:0]];
  protected int unsigned occ_max[AOU_RP_MAX];
  protected int unsigned n_full[AOU_RP_MAX];
  protected int unsigned n_resumed[AOU_RP_MAX];
  protected virtual aou_irq_if irq_vif;
  protected int unsigned n_wdt[AOU_RP_MAX];       // INT_EARLY_WDT_ERR cycles, AW at the limit
  protected int unsigned n_attempt[AOU_RP_MAX];   // cycles an AW waited at the limit
  // Reads whose AR overlapped an unlanded early-answered write, until they
  // complete: ID, address and AR time, per RP. At most the reads in flight.
  protected bit [9:0]    ovl_id[AOU_RP_MAX][$];
  protected bit [63:0]   ovl_addr[AOU_RP_MAX][$];
  protected time         ovl_t[AOU_RP_MAX][$];
  protected aou_axi_txn  ar_t[AOU_RP_MAX];   // the AR being looked at (allocated once)
  protected int unsigned n_rd_nodata[AOU_RP_MAX];

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    rem_msg_imp = new("rem_msg_imp", this);
    dut_msg_imp = new("dut_msg_imp", this);
    cg_early_tbl = new();
    db = aou_fc_db::get();
    fc_early_tbl = db.group("env.cg_early_tbl", fresh);
    if (fresh) begin
      p = fc_early_tbl.cp("cp_ev"); `AOU_T1_EARLY_FC_EV(AOU_FC_REG)
      fc_early_tbl.plan("16.11", "cp_ev", "full_stall");
      fc_early_tbl.plan("16.12", "cp_ev", "stall_resumed");
    end
    cg_s_limit = new();
    fc_s_limit = db.group("env.cg_s_limit", fresh);
    if (fresh) begin
      p = fc_s_limit.cp("cp_ev"); `AOU_T1_S_LIMIT_FC_EV(AOU_FC_REG)
      fc_s_limit.plan("8.1");
    end
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    void'($value$plusargs("early_free_bound=%d", free_bound));
  endfunction

  // RPr_S_RD_MO_CNT (rd) or RPr_S_WR_MO_CNT.
  static function int unsigned s_limit(int unsigned r, bit rd);
    return AOU_T1_S_MO_CNT[r][rd];
  endfunction

  // The limit the subordinate ID check puts on RP r's S port (FEAT-R40), from
  // the pins of this cycle.
  protected function void watch_limits(int unsigned r);
    bit ar = vif[r].mon_cb.arvalid === 1'b1;
    bit aw = vif[r].mon_cb.awvalid === 1'b1;
    bit [1:0] hs = {ar && vif[r].mon_cb.arready === 1'b1, aw && vif[r].mon_cb.awready === 1'b1};
    bit [1:0] held = {ar, aw} & ~hs;
    bit [1:0] done = {vif[r].mon_cb.rvalid === 1'b1 && vif[r].mon_cb.rready === 1'b1 &&
                      vif[r].mon_cb.rlast === 1'b1,
                      vif[r].mon_cb.bvalid === 1'b1 && vif[r].mon_cb.bready === 1'b1};
    bit on;
    if (f_idchk[r] == null && rm != null) begin
      uvm_reg rg = rm.get_reg_by_name($sformatf("axi_slv_id_mismatch_err_rp%0d", r));
      f_idchk[r] = rg.get_field_by_name("axi_slv_id_mismatch_en");
    end
    on = f_idchk[r] != null && f_idchk[r].get_mirrored_value() != 0;
    for (int d = 0; d < 2; d++) begin
      int unsigned lim;
      if (hs[d]) n_os[r][d]++;
      if (done[d] && n_os[r][d] > 0) n_os[r][d]--;
      if (!on) begin
        os_wait[r][d] = 1'b0;
        continue;
      end
      lim = s_limit(r, d[0]);
      if (n_os[r][d] > os_max[r][d]) os_max[r][d] = n_os[r][d];
      if (hs[d]) begin
        if (d == 0 && (bresp == null || bresp.en_applied(r, $time) != 1)) begin
          if (n_os[r][d] > lim) sample_limit(2);
          lim += 2;
        end
        aou_rule_log::check("FEAT-R40", get_type_name());
        if (n_os[r][d] > lim)
          `AOU_UJ_RULE_ERROR("FEAT-R40", AOU_UJ_S, r, $sformatf({"FEAT-R40: RP%0d has %0d %s ",
              "outstanding on its S port with the subordinate ID check on; at most %0d may be"},
              r, n_os[r][d], (d == 1) ? string'("reads") : string'("writes"), lim))
      end else if (held[d] && n_os[r][d] >= lim && !os_wait[r][d]) begin
        sample_limit(1 - d);
      end
      os_wait[r][d] = held[d] && n_os[r][d] >= lim;
    end
  endfunction

  protected function void sample_limit(int unsigned ev);
    s_lim = ev;
    cg_s_limit.sample();
    fc_s_limit.sample(int'(ev));
  endfunction

  function bit early_en(int unsigned r);
    uvm_reg rg;
    if (rm == null) return 1'b0;
    rg = rm.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
    return rg != null && rg.get_field_by_name("early_bresp_en").get_mirrored_value() != 0;
  endfunction

  // WRITE_EARLY_RESPONSE_RPr.EARLY_ALWAYS_EN (register mirror): every
  // non-exclusive write is answered early, bufferable or not.
  function bit always_en(int unsigned r);
    uvm_reg rg;
    if (rm == null) return 1'b0;
    rg = rm.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
    return rg != null && rg.get_field_by_name("early_always_en").get_mirrored_value() != 0;
  endfunction

  // Entries RP r's early table holds (a lower bound, see the header): only
  // writes accepted with EARLY_BRESP_EN set take one (MAS 3.7.5).
  function int unsigned held(int unsigned r);
    if (r >= AOU_RP_MAX) return 0;
    return (wlast[r] > freed[r]) ? wlast[r] - freed[r] : 0;
  endfunction

  // A write RP r accepted at t took an early-table entry (header).
  protected function bit took(int unsigned r, time t);
    return bresp != null && bresp.en_applied(r, t) == 1;
  endfunction

  // A write RP r accepted at t (AWCACHE[0]: bufferable, AWLOCK: excl) may
  // have been answered early (aou_early_bresp_chk::may_be_early()); never
  // without that checker.
  function bit may_be_early(int unsigned r, time t, bit bufferable, bit excl);
    return bresp != null && bresp.may_be_early(r, t, bufferable, excl);
  endfunction

  // RP r's write w has had its WLAST: it takes an entry if EARLY_BRESP_EN
  // applied to it, decided now for good.
  protected function void take_entry(int unsigned r, aou_t1_early_tbl_wr w);
    w.took = took(r, w.t);
    if (w.took) wlast[r]++;
  endfunction

  // The handshakes RP r had last cycle: an AW (aw_new) and a WLAST (wl).
  protected function void take_hs(int unsigned r);
    if (aw_new[r]) begin
      aou_t1_early_tbl_wr w = new();
      w.t = aw_t[r];
      own_q[{2'(r), aw_id[r]}].push_back(w);
      if (w_ahead[r] > 0) begin
        w_ahead[r]--;
        take_entry(r, w);
      end else begin
        aw_q[r].push_back(w);
      end
    end
    if (wl[r]) begin
      if (aw_q[r].size() == 0) w_ahead[r]++;
      else take_entry(r, aw_q[r].pop_front());
    end
    aw_new[r] = 1'b0;
    wl[r] = 1'b0;
  endfunction

  // aou_sb_rd_filter: local read t overlapped, at its AR, a write answered
  // early that had not landed (header), so its data is not compared.
  virtual function bit rd_data_unchecked(aou_axi_txn t);
    if (t.dir != AOU_AXI_RD || !t.local_side || t.rp >= AOU_RP_MAX) return 1'b0;
    foreach (ovl_t[t.rp][i]) begin
      if (ovl_t[t.rp][i] != t.t_addr || ovl_id[t.rp][i] != t.id || ovl_addr[t.rp][i] != t.addr)
        continue;
      ovl_t[t.rp].delete(i);
      ovl_id[t.rp].delete(i);
      ovl_addr[t.rp].delete(i);
      n_rd_nodata[t.rp]++;
      sample(2);
      return 1'b1;
    end
    return 1'b0;
  endfunction

  // An AR was accepted on RP r this cycle: is it a read the early response
  // rule lets through? The time matches the monitor's t_addr for the read.
  protected function void note_ar(int unsigned r);
    aou_axi_txn t = ar_t[r];
    t.id     = vif[r].mon_cb.arid;
    t.addr   = vif[r].mon_cb.araddr;
    t.len    = vif[r].mon_cb.arlen;
    t.size   = vif[r].mon_cb.arsize;
    t.burst  = vif[r].mon_cb.arburst;
    t.t_addr = $time;
    if (!sb.early_overlap(t)) return;
    ovl_id[r].push_back(t.id);
    ovl_addr[r].push_back(t.addr);
    ovl_t[r].push_back(t.t_addr);
  endfunction

  // Both counts are indexed by the DUT's own RP. WLAST is counted at that RP's
  // S port; a WriteResp names the DUT's TX lane the write went on, since the
  // remote die sends responses through its own DEST_RP, the symmetric inverse
  // of the DUT's (MAS 3.10.1), so a remapped DEST_RP needs no translation. On a
  // lane the asymmetric RP mapping merges, the ID's source tag names the port
  // (MAS 3.10.5). A WriteReq's port is the one whose lane sends to its wire RP.
  function void write(aou_msg m);
    aou_msg_wresp b;
    int x;
    bit [11:0] k;
    if (m.msg_type != AOU_MT_WRESP || !$cast(b, m) || int'(m.rp) >= AOU_RP_MAX) return;
    x = (rp_map == null) ? int'(m.rp) : rp_map.rsp_port(int'(m.rp), b.id);
    if (x < 0 || x >= AOU_RP_MAX) return;
    // A stray WriteResp (header) answers no write of its port, so it frees no entry.
    k = {2'(x), b.id};
    if (!wr_open.exists(k)) return;
    if (--wr_open[k] == 0) wr_open.delete(k);
    k = {2'(x), (rp_map == null) ? b.id : rp_map.orig_id(x, 1'b0, b.id)};
    if (!own_q.exists(k) || own_q[k].size() == 0) return;
    if (own_q[k].pop_front().took) freed[x]++;
    if (own_q[k].size() == 0) own_q.delete(k);
  endfunction

  // A message of the DUT, decoded: count its WriteReqs by port and wire ID.
  function void write_etb_dut(aou_msg m);
    aou_msg_req q;
    int x;
    if (m.msg_type != AOU_MT_WREQ || !$cast(q, m)) return;
    x = (rp_map == null) ? int'(m.rp) : rp_map.req_port(int'(m.rp), q.id);
    if (x >= 0 && x < AOU_RP_MAX) wr_open[{2'(x), q.id}]++;
  endfunction

  // Reset contract: the table empties with the core, and the reads in
  // flight end; the scoreboard makes the bytes of unlanded writes unknown.
  function void reset_flush();
    wr_open.delete();
    own_q.delete();
    foreach (wlast[r]) begin
      wlast[r] = 0;
      freed[r] = 0;
      aw_q[r].delete();
      w_ahead[r] = 0;
      aw_new[r] = 1'b0;
      wl[r] = 1'b0;
      n_os[r] = '{0, 0};
      ovl_id[r].delete();
      ovl_addr[r].delete();
      ovl_t[r].delete();
    end
  endfunction

  protected function void sample(int unsigned ev);
    s_ev = ev;
    cg_early_tbl.sample();
    fc_early_tbl.sample(int'(ev));
  endfunction

  task run_phase(uvm_phase phase);
    if (over_chk && !uvm_config_db#(virtual aou_irq_if)::get(this, "", "irq", irq_vif))
      `uvm_fatal(get_type_name(), "no aou_irq_if under config_db key irq")
    foreach (vif[r]) begin
      automatic int unsigned rr = r;
      ar_t[r] = aou_axi_txn::type_id::create($sformatf("ar%0d", r));
      ar_t[r].dir = AOU_AXI_RD;
      ar_t[r].rp = r;
      ar_t[r].data_bytes = cfg.s_mgr_cfg[r].data_bytes;
      fork
        watch(rr);
      join_none
    end
  endtask

  // A manager holds a B back this cycle (BVALID, no BREADY) on port r, or on a
  // port merged onto r's lane: merged ports share the lane's response path
  // (MAS 3.10.4), so a B held for one of them also holds the others'. Ports on
  // other lanes have their own path and must not delay r.
  protected function bit b_refused(int unsigned r);
    foreach (vif[p])
      if (vif[p].mon_cb.bvalid === 1'b1 && vif[p].mon_cb.bready !== 1'b1 &&
          (p == r || (rp_map != null && rp_map.enabled() && rp_map.lane(p) == rp_map.lane(r))))
        return 1'b1;
    return 1'b0;
  endfunction

  protected task watch(int unsigned r);
    bit          stalled = 1'b0;
    bit          freed_since = 1'b0;
    int unsigned since_free = 0;
    int unsigned last_freed = 0;
    forever begin
      int unsigned occ;
      bit en;
      @(vif[r].mon_cb);
      en = early_en(r);
      if (sb != null && sb.track_landing && vif[r].mon_cb.resetn === 1'b1 &&
          vif[r].mon_cb.arvalid === 1'b1 && vif[r].mon_cb.arready === 1'b1)
        note_ar(r);
      if (vif[r].mon_cb.resetn !== 1'b1) begin
        aw_new[r] = 1'b0;
        wl[r] = 1'b0;
        n_os[r] = '{0, 0};
        stalled = 1'b0;
        continue;
      end
      watch_limits(r);
      take_hs(r);
      if (vif[r].mon_cb.awvalid === 1'b1 && vif[r].mon_cb.awready === 1'b1) begin
        if (en && bresp == null)
          `uvm_fatal(get_type_name(), $sformatf({"RP%0d accepted an AW with EARLY_BRESP_EN set ",
              "in a test that does not declare early response (feat.early_resp, ",
              "aou_t1_env_cfg::early_used()): aou_early_bresp_chk was not built, so nothing ",
              "knows which writes are answered early"}, r))
        aw_new[r] = 1'b1;
        aw_t[r] = $time;
        aw_id[r] = vif[r].mon_cb.awid;
      end
      wl[r] = vif[r].mon_cb.wvalid === 1'b1 && vif[r].mon_cb.wready === 1'b1 &&
              vif[r].mon_cb.wlast === 1'b1;
      if (!en) begin
        stalled = 1'b0;
        continue;
      end
      occ = (wlast[r] > freed[r]) ? wlast[r] - freed[r] : 0;
      if (occ > occ_max[r]) occ_max[r] = occ;
      if (freed[r] != last_freed) begin
        last_freed = freed[r];
        freed_since = 1'b1;
        since_free = 0;
      end
      if (vif[r].mon_cb.awvalid !== 1'b1) begin
        stalled = 1'b0;
        continue;
      end
      if (vif[r].mon_cb.awready === 1'b1) begin
        aou_rule_log::check("FEAT-R15", get_type_name());
        if (occ >= AOU_T1_S_MO_CNT[r][0]) begin
          `AOU_UJ_RULE_ERROR("FEAT-R15", AOU_UJ_S, r, $sformatf(
              "FEAT-R15: RP%0d accepted an AW with %0d writes pending (early table holds %0d)",
              r, occ, AOU_T1_S_MO_CNT[r][0]))
        end
        if (stalled) begin
          n_resumed[r]++;
          sample(1);
        end
        stalled = 1'b0;
      end else if (occ >= AOU_T1_S_MO_CNT[r][0]) begin
        n_attempt[r]++;
        if (over_chk && irq_vif.mon_cb.int_early_wdt_err === 1'b1) n_wdt[r]++;
        if (!stalled) begin
          n_full[r]++;
          sample(0);
          aou_rule_log::check("FEAT-R16", get_type_name());
        end
        stalled = 1'b1;
        freed_since = 1'b0;
      end else if (stalled && freed_since && !b_refused(r)) begin
        since_free++;
        if (since_free == free_bound) begin
          `AOU_UJ_RULE_ERROR("FEAT-R16", AOU_UJ_S, r, $sformatf(
              "FEAT-R16: RP%0d AW held %0d cycles after a WriteResp freed an entry (%0d left)", r,
              free_bound, occ))
        end
      end
    end
  endtask

  function void report_phase(uvm_phase phase);
    foreach (vif[r])
      if (os_max[r][0] != 0 || os_max[r][1] != 0)
        `uvm_info(get_type_name(), $sformatf({"RP%0d S port with the subordinate ID check on: at ",
            "most %0d writes and %0d reads outstanding (limits %0d and %0d)"}, r, os_max[r][0],
            os_max[r][1], s_limit(r, 1'b0), s_limit(r, 1'b1)), UVM_LOW)
    foreach (vif[r])
      if (n_full[r] != 0 || occ_max[r] != 0 || n_rd_nodata[r] != 0)
        `uvm_info(get_type_name(), $sformatf(
            {"RP%0d early table: %0d entries taken, at most %0d held, %0d full stalls, ",
             "%0d resumed, ",
             "%0d AW cycles waited at the limit (INT_EARLY_WDT_ERR high for %0d of them); ",
             "%0d reads' data not compared"}, r, wlast[r], occ_max[r], n_full[r], n_resumed[r],
            n_attempt[r], n_wdt[r], n_rd_nodata[r]), UVM_LOW)
  endfunction
endclass
