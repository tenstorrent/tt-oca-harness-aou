// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Early-response table backpressure (MAS 3.7.5/3.7.6, plan 16.11/16.12), on
// every RP whose EARLY_BRESP_EN is set (register mirror), in every test. Every
// write, bufferable or not, holds a table entry from its WLAST until the
// DUT has received and consumed the remote die's actual B; with wr_mo_cnt
// entries held the DUT accepts no AW. The DUT consumes that B only once any
// early B it is offering on the S port has been taken, so an S-port manager
// holding BREADY low keeps the entry held; where the asymmetric RP mapping
// merges ports onto one lane, the remote B for one port also waits behind
// another port's. The checker counts an entry from the S-port WLAST handshake
// until the remote die sends the WriteResp, a lower bound of the occupancy
// (the WriteResp is still on its way to the DUT).
//   FEAT-R15: no S-port AW is accepted while wr_mo_cnt entries are held.
//   FEAT-R16: an AW held while the table was full is accepted within
//             free_bound cycles of the WriteResp that frees an entry. Cycles
//             in which the manager refuses a B (BVALID without BREADY) on the
//             same port, or on a port the asymmetric RP mapping merges onto
//             the same lane, are backpressure and are not counted.
//   FEAT-R21 (plan 16.17) is not checked: PR #89 removed the
//             O_PENDING_CNT_OVER it observed (MAS 3.7.5) for a write-transaction
//             watchdog (INT_EARLY_WDT_ERR), which aou_t1_wdt_chk checks. With
//             over_chk (+early_over) the watchdog pin is counted while an AW
//             waits at the limit, for the report.
// Whether a run filled the table and saw a stall end is coverage
// (env.cg_early_tbl), not a check.
//
// It is also the scoreboard's read filter (aou_sb_rd_filter). The DUT answers a
// write early, before it reaches the remote die, and has nothing that holds a
// later read of the same bytes behind it (MAS 3.7, Write Early Response
// Controller), while AXI4 A6.5 lets a manager count on a read issued after a
// write's response seeing that write. Integrators who enable early response
// guarantee that no read overlaps such a write, so the bench does not check the
// data of a local read on an RP whose EARLY_BRESP_EN was set at any time from
// the read's AR to its last R beat. Taking the whole span, not only the AR
// cycle, keeps the rule right across a change of the enable in mid-read
// (software changes it only while WRITE_RESP_DONE reads 1, MAS 3.7.8): a read
// that saw early writes before EARLY_BRESP_EN was cleared stays unchecked, and
// one in flight while it was set is skipped too, which costs a few reads at the
// switch. The rest of the read, the remote die's reads and every other RP's
// reads are checked as usual; each read let through counts as cp_ev
// rd_data_unchecked.
class aou_t1_early_tbl_chk extends uvm_component implements aou_sb_rd_filter;
  `uvm_component_utils(aou_t1_early_tbl_chk)

  uvm_analysis_imp #(aou_msg, aou_t1_early_tbl_chk) rem_msg_imp;   // L3 ap_tx_msg

  aou_t1_env_cfg cfg;
  aou_core       rm;
  aou_t1_rp_map_chk rp_map;   // the port a WriteResp is for; null: the RP it names
  aou_axi_vif_t  vif[];
  int unsigned   wr_mo_cnt = AOU_T1_S_MO_CNT;   // S_WR_MO_CNT
  int unsigned   free_bound = 1000;
  bit            over_chk = 1'b0;

  int unsigned s_ev;
  covergroup cg_early_tbl;
    cp_ev: coverpoint s_ev {
      `AOU_T1_EARLY_FC_EV(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_early_tbl;

  protected int unsigned wlast[AOU_RP_MAX];
  protected int unsigned freed[AOU_RP_MAX];
  protected int unsigned occ_max[AOU_RP_MAX];
  protected int unsigned n_full[AOU_RP_MAX];
  protected int unsigned n_resumed[AOU_RP_MAX];
  protected virtual aou_irq_if irq_vif;
  protected int unsigned n_wdt[AOU_RP_MAX];       // INT_EARLY_WDT_ERR cycles, AW at the limit
  protected int unsigned n_attempt[AOU_RP_MAX];   // cycles an AW waited at the limit
  // Last S-port clock at which RP r's EARLY_BRESP_EN was set, if ever (watch()).
  protected time         t_en[AOU_RP_MAX];
  protected bit          en_seen[AOU_RP_MAX];
  protected int unsigned n_rd_nodata[AOU_RP_MAX];

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    rem_msg_imp = new("rem_msg_imp", this);
    cg_early_tbl = new();
    db = aou_fc_db::get();
    fc_early_tbl = db.group("env.cg_early_tbl", fresh);
    if (fresh) begin
      p = fc_early_tbl.cp("cp_ev"); `AOU_T1_EARLY_FC_EV(AOU_FC_REG)
      fc_early_tbl.plan("16.11", "cp_ev", "full_stall");
      fc_early_tbl.plan("16.12", "cp_ev", "stall_resumed");
    end
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    void'($value$plusargs("early_free_bound=%d", free_bound));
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

  // Entries RP r's early table holds (a lower bound, see the header); 0 while
  // EARLY_BRESP_EN is clear, when the table is a pass-through (MAS 3.7.5).
  function int unsigned held(int unsigned r);
    if (r >= AOU_RP_MAX || !early_en(r)) return 0;
    return (wlast[r] > freed[r]) ? wlast[r] - freed[r] : 0;
  endfunction

  // aou_sb_rd_filter: local read t is on an RP whose EARLY_BRESP_EN was set at
  // some time from its AR on (header), so its data is not compared.
  virtual function bit rd_data_unchecked(aou_axi_txn t);
    if (t.dir != AOU_AXI_RD || !t.local_side || t.rp >= AOU_RP_MAX) return 1'b0;
    if (!early_en(t.rp) && !(en_seen[t.rp] && t_en[t.rp] >= t.t_addr)) return 1'b0;
    n_rd_nodata[t.rp]++;
    sample(2);
    return 1'b1;
  endfunction

  // Both counts are indexed by the DUT's own RP. WLAST is counted at that RP's
  // S port; a WriteResp names the DUT's TX lane the write went on, since the
  // remote die sends responses through its own DEST_RP, the symmetric inverse
  // of the DUT's (MAS 3.10.1), so a remapped DEST_RP needs no translation. On a
  // lane the asymmetric RP mapping merges, the ID's source tag names the port
  // (MAS 3.10.5).
  function void write(aou_msg m);
    aou_msg_wresp b;
    int x;
    if (m.msg_type != AOU_MT_WRESP || !$cast(b, m) || int'(m.rp) >= AOU_RP_MAX) return;
    x = (rp_map == null) ? int'(m.rp) : rp_map.rsp_port(int'(m.rp), b.id);
    if (x >= 0) freed[x]++;
  endfunction

  // Reset contract: the table empties with the core.
  function void reset_flush();
    foreach (wlast[r]) begin
      wlast[r] = 0;
      freed[r] = 0;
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
      if (en) begin
        t_en[r] = $time;
        en_seen[r] = 1'b1;
      end
      if (vif[r].mon_cb.resetn !== 1'b1 || !en) begin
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
      if (vif[r].mon_cb.wvalid === 1'b1 && vif[r].mon_cb.wready === 1'b1 &&
          vif[r].mon_cb.wlast === 1'b1)
        wlast[r]++;
      if (vif[r].mon_cb.awvalid !== 1'b1) begin
        stalled = 1'b0;
        continue;
      end
      if (vif[r].mon_cb.awready === 1'b1) begin
        aou_rule_log::check("FEAT-R15", get_type_name());
        if (occ >= wr_mo_cnt) begin
          aou_rule_log::fire("FEAT-R15", get_type_name());
          `uvm_error(get_type_name(), $sformatf(
              "FEAT-R15: RP%0d accepted an AW with %0d writes pending (early table holds %0d)",
              r, occ, wr_mo_cnt))
        end
        if (stalled) begin
          n_resumed[r]++;
          sample(1);
        end
        stalled = 1'b0;
      end else if (occ >= wr_mo_cnt) begin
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
          aou_rule_log::fire("FEAT-R16", get_type_name());
          `uvm_error(get_type_name(), $sformatf(
              "FEAT-R16: RP%0d AW held %0d cycles after a WriteResp freed an entry (%0d left)", r,
              free_bound, occ))
        end
      end
    end
  endtask

  function void report_phase(uvm_phase phase);
    foreach (vif[r])
      if (n_full[r] != 0 || occ_max[r] != 0 || n_rd_nodata[r] != 0)
        `uvm_info(get_type_name(), $sformatf(
            {"RP%0d early table: %0d writes, at most %0d held, %0d full stalls, %0d resumed, ",
             "%0d AW cycles waited at the limit (INT_EARLY_WDT_ERR high for %0d of them); ",
             "%0d reads' data not compared"}, r, wlast[r], occ_max[r], n_full[r], n_resumed[r],
            n_attempt[r], n_wdt[r], n_rd_nodata[r]), UVM_LOW)
  endfunction
endclass
