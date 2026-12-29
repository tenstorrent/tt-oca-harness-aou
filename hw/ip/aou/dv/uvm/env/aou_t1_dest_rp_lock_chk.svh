// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Duplicate DEST_RP values and the DEST_RP lock (FEAT-R38, MAS 3.10.3), in
// every test. The checker keeps its own DEST_RP and ACTIVATE_START, because the
// register mirror also takes a write the DUT must ignore. It judges:
// - each DEST_RP read: DEST_RP_DUP is 1 exactly when two lanes the build has
//   read the same value, and the values are those of the last write the DUT
//   had to take;
// - each ActivateReq of the DUT: not with a duplicate, unless the activation
//   that queued it was aborted (link lost) before it was seen;
// - each entry into ENABLED: not with a duplicate.
// A write is taken in DISABLED and in an ACTIVATE that only the remote die
// asked for. It is ignored while ACTIVATE_START is set with unique values, once
// the DUT's ActivateReq has been seen, and in ENABLED and DEACTIVATE. The
// outcome is left open, until the next read shows the value, for a write with a
// state change between its SETUP and MARGIN cycles after its completion (the
// APB bridge crosses clocks, so it lands somewhere in between), and for one
// after software withdrew an ACTIVATE_START that was set with the link up: its
// ActivateReq may be on its way. With the link down none is queued. A write cut
// short by a reset of the APB side alone is left open too.
// Events are handled in order of their start, MARGIN cycles after their end.
class aou_t1_dest_rp_lock_chk extends uvm_component;
  `uvm_component_utils(aou_t1_dest_rp_lock_chk)
  `uvm_analysis_imp_decl(_drl_apb)
  `uvm_analysis_imp_decl(_drl_setup)
  `uvm_analysis_imp_decl(_drl_msg)

  localparam int unsigned MARGIN = 8;
  // The link counts as down once the Adapter has shown a down state this long.
  localparam int unsigned LINK_LAG = 32;

  typedef enum {ST_DISABLED, ST_ACTIVATE, ST_ENABLED, ST_DEACTIVATE} st_e;
  typedef enum {EV_WR_DEST, EV_WR_INIT, EV_RD_DEST, EV_REQ, EV_STATE, EV_LINK} ev_e;
  typedef struct {
    ev_e         kind;
    int unsigned cyc;       // start: a write's SETUP
    int unsigned done_cyc;  // end: its completion
    bit          done;
    bit          cut;       // ended by a reset, not by its completion
    int unsigned last_link; // cycle of the last link change before the event
    int unsigned last_tr;   // cycle of the last state change before the event
    st_e         st;
    bit [31:0]   data;
  } event_t;

  uvm_analysis_imp_drl_apb #(aou_apb_item, aou_t1_dest_rp_lock_chk) apb_imp;
  uvm_analysis_imp_drl_setup #(aou_apb_item, aou_t1_dest_rp_lock_chk) apb_setup_imp;
  uvm_analysis_imp_drl_msg #(aou_msg, aou_t1_dest_rp_lock_chk) msg_imp;

  aou_core            rm;      // register addresses only
  virtual aou_irq_if  vif;     // activation status outputs
  virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)) mb_vif;  // the active PHY, for pl_state_sts
  int unsigned        n_rp = 1;
  int unsigned        n_judged;
  int unsigned        n_open;  // writes whose outcome was left open

  protected event_t      q[$];
  protected int unsigned cyc = MARGIN;
  protected int unsigned last_tr;
  protected st_e         st = ST_DISABLED;
  protected bit          link_now = 1'b1;
  protected int unsigned link_down_n;
  protected int unsigned last_link;

  protected st_e      cur = ST_DISABLED;  // of the last state change handled
  protected bit [1:0] val[4];
  protected bit       known;        // val is what the DUT holds
  protected bit       start;
  protected bit       start_known;
  protected bit       link = 1'b1;  // the link may be up
  protected bit       effective;    // an ActivateReq may be queued and was not seen yet
  protected bit       withdrawn;    // a start was withdrawn before its ActivateReq was queued
  protected bit       stale;        // aborted with an ActivateReq perhaps still queued
  protected bit       req_seen;     // the DUT's ActivateReq of this activation was seen

  int c_write, c_blocked;
  covergroup cg_dest_rp_write;
    cp_write: coverpoint c_write {
      `AOU_T1_DRL_FC_WRITE(AOU_FC_CG)
    }
  endgroup
  covergroup cg_dest_rp_blocked;
    cp_blocked: coverpoint c_blocked {
      `AOU_T1_DRL_FC_BLOCKED(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_write, fc_blocked;

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    apb_imp = new("apb_imp", this);
    apb_setup_imp = new("apb_setup_imp", this);
    msg_imp = new("msg_imp", this);
    cg_dest_rp_write = new();
    cg_dest_rp_blocked = new();
    db = aou_fc_db::get();
    fc_write = db.group("env.cg_dest_rp_write", fresh);
    if (fresh) begin
      p = fc_write.cp("cp_write"); `AOU_T1_DRL_FC_WRITE(AOU_FC_REG)
      fc_write.plan("12.12");
    end
    fc_blocked = db.group("env.cg_dest_rp_blocked", fresh);
    if (fresh) begin
      p = fc_blocked.cp("cp_blocked"); `AOU_T1_DRL_FC_BLOCKED(AOU_FC_REG)
      fc_blocked.plan("12.12");
    end
    reset_flush();
  endfunction

  // The core reset returns both registers to their reset values.
  function void reset_flush();
    q.delete();
    cur = st;
    link = link_now;
    foreach (val[r]) val[r] = 2'(r);
    known = 1'b1;
    start = 1'b0;
    start_known = 1'b1;
    effective = 1'b0;
    withdrawn = 1'b0;
    stale = 1'b0;
    req_seen = 1'b0;
  endfunction

  protected function bit dup_of(bit [1:0] v[4]);
    for (int unsigned i = 0; i < n_rp; i++)
      for (int unsigned j = i + 1; j < n_rp; j++) if (v[i] == v[j]) return 1'b1;
    return 1'b0;
  endfunction

  protected function void push(ev_e kind, bit [31:0] data = '0, bit done = 1'b1);
    event_t e;
    e.kind = kind;
    e.cyc = cyc;
    e.done_cyc = cyc;
    e.done = done;
    e.cut = 1'b0;
    e.last_link = last_link;
    e.last_tr = last_tr;
    e.st = st;
    e.data = data;
    q.push_back(e);
  endfunction

  // The write in progress has completed, or a new transfer shows it was cut short.
  protected function void end_write(bit cut);
    foreach (q[i])
      if (!q[i].done) begin
        q[i].done = 1'b1;
        q[i].cut = cut;
        q[i].done_cyc = cyc;
      end
  endfunction

  function void write_drl_setup(aou_apb_item it);
    if (rm == null || it.dir != AOU_APB_WRITE) return;
    end_write(1'b1);
    if (it.addr[15:0] == 16'(rm.dest_rp.get_address())) push(EV_WR_DEST, it.data, 1'b0);
    if (it.addr[15:0] == 16'(rm.aou_init.get_address())) push(EV_WR_INIT, it.data, 1'b0);
  endfunction

  function void write_drl_apb(aou_apb_item it);
    if (rm == null) return;
    end_write(it.dir != AOU_APB_WRITE);
    if (it.dir != AOU_APB_READ) return;
    if (it.addr[15:0] == 16'(rm.dest_rp.get_address())) push(EV_RD_DEST, it.data);
  endfunction

  function void write_drl_msg(aou_msg t);
    aou_msg_act a;
    if ($cast(a, t) && a.op == AOU_ACT_REQ) push(EV_REQ);
  endfunction

  task run_phase(uvm_phase phase);
    if (vif == null || rm == null) return;
    forever begin
      st_e now;
      @(vif.mon_cb);
      cyc++;
      if (vif.mon_cb.act_st_disabled === 1'b1) now = ST_DISABLED;
      else if (vif.mon_cb.act_st_enabled === 1'b1) now = ST_ENABLED;
      else now = (st inside {ST_ENABLED, ST_DEACTIVATE}) ? ST_DEACTIVATE : ST_ACTIVATE;
      if (now != st) begin
        st = now;
        last_tr = cyc;
        push(EV_STATE);
      end
      if (mb_vif != null) begin
        if (mb_vif.mon_cb.pl_state_sts inside {ucie_fdi_pkg::FDI_STS_RESET,
              ucie_fdi_pkg::FDI_STS_LINKRESET, ucie_fdi_pkg::FDI_STS_LINKERROR,
              ucie_fdi_pkg::FDI_STS_DISABLED}) link_down_n++;
        else link_down_n = 0;
        if (link_now != (link_down_n < LINK_LAG)) begin
          link_now = !link_now;
          last_link = cyc;
          push(EV_LINK, 32'(link_now));
        end
      end
      while (q.size() != 0 && q[0].done && q[0].done_cyc + MARGIN <= cyc) handle(q.pop_front());
    end
  endtask

  protected function void note_start();
    if (link && start && !(known && dup_of(val))) effective = 1'b1;
  endfunction

  protected function void sample_write(int c);
    c_write = c;
    cg_dest_rp_write.sample();
    fc_write.sample(c);
  endfunction

  protected function void sample_blocked(int c);
    c_blocked = c;
    cg_dest_rp_blocked.sample();
    fc_blocked.sample(c);
  endfunction

  protected function void fail(string msg);
    aou_rule_log::fire("FEAT-R38", get_type_name());
    `uvm_error(get_type_name(), {"FEAT-R38: ", msg, $sformatf(" (DEST_RP %p)", val)})
  endfunction

  protected function void judge();
    n_judged++;
    aou_rule_log::check("FEAT-R38", get_type_name());
  endfunction

  protected function void write_dest(event_t e, bit near_st);
    bit [1:0] v[4];
    bit open, locked;
    foreach (v[r]) v[r] = e.data[4 * r +: 2];
    if (known && v == val) return;
    if (near_st) open = 1'b1;
    else if (e.st inside {ST_ENABLED, ST_DEACTIVATE} || e.st == ST_ACTIVATE && req_seen)
      locked = 1'b1;
    else if (!start_known || start && !known || !start && effective) open = 1'b1;
    else locked = start && !dup_of(val);
    if (open) begin
      n_open++;
      known = 1'b0;
    end else begin
      if (!locked) begin
        val = v;
        known = 1'b1;
      end
      sample_write(!locked ? (withdrawn ? 5 : e.st == ST_DISABLED ? 0 : 1) :
                   e.st == ST_ENABLED ? 3 : e.st == ST_DEACTIVATE ? 4 : 2);
    end
    note_start();
  endfunction

  protected function void read_dest(event_t e);
    bit [1:0] v[4];
    foreach (v[r]) v[r] = e.data[4 * r +: 2];
    judge();
    if (e.data[31] != dup_of(v))
      fail($sformatf("DEST_RP reads 0x%08h: DEST_RP_DUP is wrong", e.data));
    if (known && v != val)
      fail($sformatf("DEST_RP reads 0x%08h, not the last value the DUT had to take", e.data));
    val = v;
    known = 1'b1;
  endfunction

  protected function void handle(event_t e);
    st_e prev = cur;
    bit near_st = e.cut || e.cyc - e.last_tr < MARGIN || last_tr > e.last_tr;
    bit near_link = e.cyc - e.last_link < LINK_LAG + MARGIN || last_link > e.last_link;
    bit near_en = near_st && (e.st == ST_ENABLED || st == ST_ENABLED);
    case (e.kind)
      EV_WR_DEST: write_dest(e, near_st);
      EV_RD_DEST: read_dest(e);
      EV_WR_INIT: begin
        // The old or the new value may have met the link up, or outlived ENABLED.
        if ((start || e.data[0]) && (e.cut || near_link || near_en)) effective = 1'b1;
        withdrawn = !e.data[0] && start_known && start && !effective && known && !dup_of(val);
        start = e.data[0];
        start_known = !e.cut && !(start && near_en);
        if (cur == ST_ENABLED) begin   // ENABLED clears it at once
          start = 1'b0;
          start_known = !near_st;
        end
        if (start && known && dup_of(val) && e.st == ST_DISABLED) sample_blocked(0);
        note_start();
      end
      EV_REQ: begin
        judge();
        if (known && dup_of(val) && !stale)
          fail("the DUT sent an ActivateReq with a duplicate DEST_RP value");
        // After an abort it may be the old one, with a new one still queued.
        if (!stale) begin
          req_seen = 1'b1;
          effective = 1'b0;
        end
        stale = 1'b0;
      end
      EV_LINK: begin
        link = e.data[0];
        if (!link && effective) stale = 1'b1;
        note_start();
      end
      default: begin
        cur = e.st;
        if (e.st == ST_ENABLED) begin
          judge();
          if (known && dup_of(val)) fail("the DUT is ENABLED with a duplicate DEST_RP value");
          start = 1'b0;
          start_known = 1'b1;
          effective = 1'b0;
          withdrawn = 1'b0;
          stale = 1'b0;
        end else if (e.st == ST_DISABLED) begin
          req_seen = 1'b0;
          if (effective && prev == ST_ACTIVATE) stale = 1'b1;
        end else if (e.st == ST_ACTIVATE && known && dup_of(val)) begin
          sample_blocked(1);
        end
      end
    endcase
  endfunction

  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    `uvm_info(get_type_name(), $sformatf("%0d FEAT-R38 judgements, %0d writes left open",
                                         n_judged, n_open), UVM_LOW)
  endfunction
endclass
