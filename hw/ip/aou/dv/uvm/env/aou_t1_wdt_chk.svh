// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Write-transaction watchdog (MAS software-operation 7.2.6, architecture 3.7.5,
// interrupts INT_EARLY_WDT_ERR; RDL WRITE_EARLY_RESPONSE_RPn.WDT_EN and
// WDT_TRANS_TIMEOUT_ERR, WRITE_EARLY_RESPONSE_WDT_CTL.WDT_THRESHOLD), on every RP
// in every test. With WDT_EN set an RP's watchdog counts the core cycles with a
// write outstanding (AW accepted, the remote die's B not yet received) and no
// AW or B handshake, and expires when the count reaches WDT_THRESHOLD (T).
//
// The checks bound when INT_EARLY_WDT_ERR may and must rise. They use the
// S-port AW and B handshakes, the WriteResps the remote die sends for each port
// (aou_t1_tr_done_chk pairs them with the writes, note_resp()) and the register
// writes (the SFR's APB port, aou_wdt_if):
//   FEAT-R24: when the pin rises, some RP with WDT_EN set may have a write
//             outstanding and has had no AW, and no B known to have reached
//             the watchdog, in the last T cycles.
//   FEAT-R23: while the pin has not risen since the core reset, no RP with
//             WDT_EN set and a write outstanding goes T + SETTLE cycles past
//             the last cycle that may have restarted its count.
// The remote die's B is the B handshake at the S port while early response is
// off. With it on that B reaches no pin, so it is known only within a window:
//   not before the remote die put the WriteResp in a flit (the DUT may take the
//   first half of a flit before the bench has finished driving it);
//   not after `lag` cycles without a BVALID at the S port once the flit is
//   delivered, and one such cycle for each WriteResp ahead of it. The RX path
//   from the FDI to the watchdog has a fixed number of core-clock stages, and
//   only a B at the S port holds a WriteResp up there (early responses go
//   first), so the window holds at any width, RP count and APB clock. `lag` is
//   REG-R17's bound for a response to be counted, far above those stages.
// FEAT-R24 takes the start of the window, FEAT-R23 its end. SETTLE is a bench
// limit: no document gives the delay from the count to the pin, all of it on
// the core clock.
//
// What the checks do not see:
//   - an expiry fewer than SETTLE cycles late, or, with a WriteResp not yet
//     past its window, as many cycles late as that takes;
//   - with early response on, a B that does not restart the count, when the
//     WriteResp was sent more than T cycles before the expiry or was still in
//     its window at it;
//   - which RP expired: the pin is one for all, so FEAT-R23 times the first
//     expiry only and one RP can explain the rise another caused;
//   - an expiry with INT_EARLY_WDT_MASK set, or cleared fewer than SETTLE
//     cycles before the rise;
//   - for an RP that shares a lane (asymmetric RP mapping: its WriteResps also
//     wait for the other ports), a missing expiry, and an early one that comes
//     more than T cycles after its last AW.
//   - in tests other than the watchdog test, a second expiry and the status bits.
// aou_wdt_vseq judges the status of every RP from register reads (FEAT-R25,
// R26), aou_t1_irq_chk the pin against the status and the mask (REG-R12 to R15),
// and aou_t1_tr_done_chk WRITE_RESP_DONE (FEAT-R28).
//
// A core reset (I_RESETN or AOU_SW_RESET) clears the model. An FDI reset leaves
// it alone, as it leaves the DUT's writes outstanding. Until the next core
// reset both checks stand down after a link loss with a write or a WriteResp
// under way (whether the DUT got the response is unknown), after a WriteResp
// that answers no write and that the DUT does not drop, and while a test has
// given up on an S port (aou_unjudged).
//
// The write count (outstanding()) is also REG-R17's and FEAT-R28's, and with the
// handshake times it steers aou_wdt_vseq.
// Coverage (env.cg_wdt) places the restarts and the expiry in exact cycles, so
// it reads the count's inputs, the settings and the status inside the DUT
// (cov_*); no check uses them.
// Cost: a few comparisons per RP and cycle; queues bounded by the writes in flight.
class aou_t1_wdt_chk extends uvm_component;
  `uvm_component_utils(aou_t1_wdt_chk)

  localparam longint unsigned SETTLE = 16;

  aou_core           rm;
  aou_t1_rp_map_chk  rp_map;   // ports that share a lane; null: none
  aou_t1_l1_pump_seq pump;     // flit deliveries and link losses; set by the env at run time
  int unsigned       lag = 100;

  int unsigned s_ev;
  covergroup cg_wdt;
    cp_ev: coverpoint s_ev {
      `AOU_T1_WDT_FC_EV(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_wdt;

  protected virtual aou_wdt_if vif;
  protected bit [15:0] addr[4];

  protected bit [15:0] mask_addr;
  protected bit [15:0] thr_addr;
  protected int unsigned mask_lsb;
  protected int unsigned en_lsb;
  protected int unsigned early_lsb;
  protected int unsigned st_lsb;
  protected bit          in_rst = 1'b1;

  // The port model.
  protected longint unsigned cyc;
  protected bit              off;           // stands down until the next core reset
  // The pin rose, or an expiry may have been cleared while masked.
  protected bit              seen;
  protected bit              pin_p;
  protected int unsigned     n_down;        // pump.n_link_down seen
  // The register write set up in the previous cycle, in effect from this one.
  protected bit              wr_p;
  protected bit [15:0]       wr_addr;
  protected bit [31:0]       wr_data;
  protected longint unsigned thr;
  protected bit              mask;
  protected longint unsigned t_unmask;      // last cycle with the mask set
  protected bit              en[4];
  protected bit              early[4];      // EARLY_BRESP_EN as written
  protected bit              early_off[4];  // every B at the port is the remote die's
  protected int unsigned     n_out[4];      // AWs accepted less WriteResps delivered
  // WriteResps in flits not delivered yet: the pump count that delivers each and
  // the cycle it was sent; then those that may still be on the way to the
  // watchdog: the cycle sent and the cycles left (see `lag`).
  protected int unsigned     q_flit[4][$];
  protected longint unsigned q_sent[4][$];
  protected longint unsigned w_sent[4][$];
  protected int unsigned     w_left[4][$];
  protected longint unsigned t_aw[4];       // the last AW; 0: none since the core reset
  protected longint unsigned t_first[4];    // the last restart came no earlier than this
  protected longint unsigned t_last[4];     // and no later than this

  // For aou_wdt_vseq: the S port's AW and B handshakes, the cycle of the last
  // one and the idle cycles the last AW and the last B ended.
  protected longint unsigned t_hs[4];
  int unsigned     n_aw[4];
  int unsigned     n_b[4];
  longint unsigned aw_gap[4];
  longint unsigned b_gap[4];

  // Coverage model per RP, on internal signals; the *_p values describe the
  // previous core cycle.
  protected int unsigned     cov_pend[4];
  protected longint unsigned cov_idle[4];
  protected bit              cov_fired[4];
  // An expiry seen up to 4 cycles ago with no AW or B handshake since, and the
  // cycles since it (b_after_expiry: at most one sample per expiry).
  protected bit              exp_open[4];
  protected int unsigned     exp_age[4];
  protected bit              st_p[4];
  protected bit              w1c_p[4];
  protected bit              was_hard;        // the current core reset included I_RESETN
  protected bit              rst_hard;        // the last core reset included I_RESETN
  protected bit              seen_before[4];  // an expiry in an earlier reset epoch
  protected bit              mask_p;
  protected bit              multi_p;
  protected int unsigned     n_expiry[4];

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    cg_wdt = new();
    db = aou_fc_db::get();
    fc_wdt = db.group("env.cg_wdt", fresh);
    if (fresh) begin
      p = fc_wdt.cp("cp_ev"); `AOU_T1_WDT_FC_EV(AOU_FC_REG)
      fc_wdt.plan("16.17", "cp_ev", "expiry_aw_waiting");
      fc_wdt.plan("16.18", "cp_ev", {"expiry_early_*|expiry_thr_small|expiry_thr_large|",
                                     "expiry_rp*|b_restart_*|b_after_expiry"});
      fc_wdt.plan("16.20", "cp_ev", "expiry_thr_zero");
      fc_wdt.plan("16.21", "cp_ev", "expiry_masked|unmask_while_set");
      fc_wdt.plan("16.19", "cp_ev", {"aw_restart_near|aw_restart_edge|",
                                     "b_restart_near|b_restart_edge"});
      fc_wdt.plan("16.22", "cp_ev", "w1c_while_hung|re_expiry_after_*");
      fc_wdt.plan("16.23", "cp_ev", "multi_rp_set");
    end
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db #(virtual aou_wdt_if)::get(this, "", "wdt", vif))
      `uvm_fatal(get_type_name(), "no aou_wdt_if under config_db key wdt")
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    super.end_of_elaboration_phase(phase);
    if (rm == null) `uvm_fatal(get_type_name(), "rm (register model) not set")
    foreach (addr[r]) begin
      uvm_reg rg = rm.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
      if (rg == null) `uvm_fatal(get_type_name(), $sformatf("no write_early_response_rp%0d", r))
      addr[r] = 16'(rg.get_offset());
    end
    mask_addr = 16'(rm.aou_interrupt_mask.get_offset());
    thr_addr = 16'(rm.write_early_response_wdt_ctl.get_offset());
    mask_lsb = rm.aou_interrupt_mask.int_early_wdt_mask.get_lsb_pos();
    en_lsb = rm.write_early_response_rp0.wdt_en.get_lsb_pos();
    early_lsb = rm.write_early_response_rp0.early_bresp_en.get_lsb_pos();
    st_lsb = rm.write_early_response_rp0.wdt_trans_timeout_err.get_lsb_pos();
  endfunction

  // Writes accepted at RP r's S port whose WriteResp the remote die has not
  // delivered.
  function int unsigned outstanding(int unsigned r);
    return n_out[r];
  endfunction

  // 1 while outstanding() is known to match the DUT.
  function bit counting();
    return !off;
  endfunction

  // Core cycles since RP r's last AW or B handshake at the S port.
  function longint unsigned gap(int unsigned r);
    return cyc - t_hs[r];
  endfunction

  // INT_EARLY_WDT_ERR has risen since the core reset.
  function bit risen();
    return seen;
  endfunction

  // A WriteResp for a write of port r, put in the flit the pump hands over as
  // number `flit`.
  function void note_resp(int unsigned r, int unsigned flit);
    if (in_rst) return;
    q_flit[r].push_back(flit);
    q_sent[r].push_back(cyc);
  endfunction

  // The DUT may have counted a response the model can't place.
  function void stand_down();
    off = 1'b1;
  endfunction

  // The internal write count, for coverage only.
  function int unsigned cov_outstanding(int unsigned r);
    return cov_pend[r];
  endfunction

  protected function bit early_en(int unsigned r);
    uvm_reg rg = rm.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
    return rg != null && rg.get_field_by_name("early_bresp_en").get_mirrored_value() != 0;
  endfunction

  protected function void sample(int unsigned ev);
    s_ev = ev;
    cg_wdt.sample();
    fc_wdt.sample(int'(ev));
  endfunction

  protected function void clear();
    off = 1'b0;
    seen = 1'b0;
    pin_p = 1'b0;
    wr_p = 1'b0;
    thr = longint'(rm.write_early_response_wdt_ctl.wdt_threshold.get_reset());
    mask = 1'b0;
    t_unmask = cyc;
    foreach (n_out[r]) begin
      en[r] = 1'b0;
      early[r] = 1'b0;
      early_off[r] = 1'b1;
      n_out[r] = 0;
      q_flit[r].delete();
      q_sent[r].delete();
      w_sent[r].delete();
      w_left[r].delete();
      t_aw[r] = 0;
      t_first[r] = cyc;
      t_last[r] = cyc;
      t_hs[r] = cyc;
      cov_pend[r] = 0;
      cov_idle[r] = 0;
      cov_fired[r] = 1'b0;
      exp_open[r] = 1'b0;
      exp_age[r] = 0;
      st_p[r] = 1'b0;
      w1c_p[r] = 1'b0;
    end
    mask_p = 1'b0;
    multi_p = 1'b0;
  endfunction

  // RP r shares its lane with another port.
  protected function bit merged(int unsigned r);
    return rp_map != null && rp_map.merged(r);
  endfunction

  // RP r's watchdog may have expired in the cycle before this one.
  protected function bit may_expire(int unsigned r);
    longint unsigned lo = (thr == 0) ? 1 : thr;
    if (!en[r]) return 1'b0;
    // Its WriteResps have no known arrival: only the AWs bound it.
    if (merged(r)) return t_aw[r] != 0 && cyc - t_aw[r] > lo;
    return (n_out[r] != 0 || w_sent[r].size() != 0) && cyc - t_first[r] > lo;
  endfunction

  // FEAT-R24, on a rise of the pin. The state is that of the previous cycle.
  protected function void judge_rise();
    if (off || mask || cyc <= t_unmask + SETTLE) return;
    aou_rule_log::check("FEAT-R24", get_type_name());
    if (!seen) aou_rule_log::check("FEAT-R23", get_type_name());
    for (int unsigned r = 0; r < 4; r++) if (may_expire(r)) return;
    aou_rule_log::fire("FEAT-R24", get_type_name());
    `uvm_error(get_type_name(), $sformatf(
        {"FEAT-R24: INT_EARLY_WDT_ERR rose with no RP that had a write outstanding and no AW ",
         "or B for WDT_THRESHOLD %0d cycles:%s"}, thr, state()))
  endfunction

  // FEAT-R23, every cycle until the first rise.
  protected function void judge_missing();
    if (off || seen || mask || cyc <= t_unmask + SETTLE) return;
    for (int unsigned r = 0; r < 4; r++) begin
      if (!en[r] || n_out[r] == 0 || cyc <= t_last[r] + thr + SETTLE || merged(r)) continue;
      seen = 1'b1;
      aou_rule_log::check("FEAT-R23", get_type_name());
      aou_rule_log::fire("FEAT-R23", get_type_name());
      `uvm_error(get_type_name(), $sformatf(
          {"FEAT-R23: INT_EARLY_WDT_ERR still low %0d cycles after RP%0d's last AW or B, with ",
           "a write outstanding and WDT_THRESHOLD %0d:%s"}, cyc - t_last[r], r, thr, state()))
      return;
    end
  endfunction

  protected function string state();
    state = "";
    for (int unsigned r = 0; r < 4; r++)
      if (en[r])
        state = {state, $sformatf(" RP%0d %0d outstanding, last restart %0d to %0d cycles ago;", r,
                                  n_out[r], cyc - t_last[r], cyc - t_first[r])};
  endfunction

  // The register write of the previous cycle takes effect.
  protected function void apply_write();
    wr_p = 1'b0;
    if (wr_addr == thr_addr) begin
      thr = longint'(wr_data);
      foreach (t_last[r]) t_last[r] = cyc;
    end
    if (wr_addr == mask_addr) mask = wr_data[mask_lsb];
    foreach (addr[r]) begin
      if (wr_addr != addr[r]) continue;
      if (wr_data[en_lsb] && !en[r]) begin
        t_first[r] = cyc - 1;
        t_last[r] = cyc;
      end
      en[r] = wr_data[en_lsb];
      early[r] = wr_data[early_lsb];
      if (early[r]) early_off[r] = 1'b0;
      // Software cleared a status it may have seen set with the pin masked.
      if (mask && wr_data[st_lsb]) seen = 1'b1;
    end
  endfunction

  // One cycle of RP r: its handshakes, and the WriteResps on their way.
  protected function void step(int unsigned r, bit aw, bit b, bit bvalid);
    while (q_flit[r].size() != 0 && pump != null && q_flit[r][0] <= pump.n_handed) begin
      void'(q_flit[r].pop_front());
      w_sent[r].push_back(q_sent[r].pop_front());
      w_left[r].push_back(lag);
      if (n_out[r] != 0) n_out[r]--;
    end
    if (!bvalid && w_left[r].size() != 0) begin
      foreach (w_left[r][i]) if (w_left[r][i] != 0) w_left[r][i]--;
      if (w_left[r][0] == 0) begin
        void'(w_left[r].pop_front());
        if (w_sent[r][0] > t_first[r]) t_first[r] = w_sent[r][0];
        void'(w_sent[r].pop_front());
        t_last[r] = cyc;
      end
    end
    if (q_flit[r].size() != 0 || w_sent[r].size() != 0) t_last[r] = cyc;
    if (b && early_off[r]) t_first[r] = cyc;
    if (aw) begin
      n_out[r]++;
      t_aw[r] = cyc;
      t_first[r] = cyc;
      t_last[r] = cyc;
    end
    // EARLY_BRESP_EN takes effect with no write outstanding.
    if (!early[r] && n_out[r] == 0 && w_sent[r].size() == 0) early_off[r] = 1'b1;
    if (aw) begin
      n_aw[r]++;
      aw_gap[r] = cyc - t_hs[r] - 1;
    end
    if (b) begin
      n_b[r]++;
      b_gap[r] = cyc - t_hs[r] - 1;
    end
    if (aw || b) t_hs[r] = cyc;
  endfunction

  protected function void step_ports();
    bit pin = vif.mon_cb.ints[7] === 1'b1;
    if (pin && !pin_p) begin
      judge_rise();
      seen = 1'b1;
    end
    pin_p = pin;
    if (wr_p) apply_write();
    if (mask) t_unmask = cyc;
    for (int unsigned r = 0; r < 4; r++)
      step(r, vif.mon_cb.aw_hs[r] === 1'b1,
           vif.mon_cb.bvalid[r] === 1'b1 && vif.mon_cb.bready[r] === 1'b1,
           vif.mon_cb.bvalid[r] === 1'b1);
    if (pump != null && pump.n_link_down != n_down) begin
      n_down = pump.n_link_down;
      foreach (n_out[r]) if (n_out[r] != 0 || w_sent[r].size() != 0) off = 1'b1;
    end
    if (aou_unjudged::any(AOU_UJ_S)) off = 1'b1;
    judge_missing();
    if (vif.mon_cb.psel === 1'b1 && vif.mon_cb.penable === 1'b0 && vif.mon_cb.pwrite === 1'b1) begin
      wr_p = 1'b1;
      wr_addr = vif.mon_cb.paddr;
      wr_data = vif.mon_cb.pwdata;
    end
  endfunction

  // Coverage: RP r's status set.
  protected function void expiry(int unsigned r, longint unsigned c_thr, bit c_mask);
    cov_fired[r] = 1'b1;
    n_expiry[r]++;
    exp_open[r] = 1'b1;
    exp_age[r] = 0;
    sample(early_en(r) ? 1 : 0);
    sample(c_thr == 0 ? 2 : (c_thr < 256 ? 3 : 4));
    if (c_mask) sample(5);
    sample(13 + r);
    if (seen_before[r]) sample(rst_hard ? 12 : 11);
    // With early response every write outstanding holds a table entry.
    if (early_en(r) && cov_pend[r] >= AOU_T1_S_MO_CNT[r][0] &&
        vif.mon_cb.aw_wait[r] === 1'b1) sample(20);
    `uvm_info(get_type_name(), $sformatf("RP%0d write watchdog expired (T=%0d, %0d outstanding)",
                                         r, c_thr, cov_pend[r]), UVM_LOW)
  endfunction

  // The status change from the previous core cycle to this one.
  protected function void cov_status(int unsigned r, bit st, longint unsigned c_thr, bit c_mask);
    if (st && !st_p[r] && !cov_fired[r]) expiry(r, c_thr, c_mask);
    else if (!st && st_p[r] && w1c_p[r] && cov_pend[r] != 0 && vif.mon_cb.en[r] === 1'b1)
      sample(8);
  endfunction

  // This cycle's handshakes and idle count (the timer's inputs).
  protected function void cov_step(int unsigned r, bit aw, bit b, bit c_en,
                                   longint unsigned c_thr);
    bit q = c_en && cov_pend[r] != 0 && !aw && !b;
    // The restart bins skip an S port a test has given up on (aou_unjudged).
    bit cv = !aou_unjudged::off(AOU_UJ_S, r);
    bit close = c_thr >= 3 && cov_idle[r] + 3 >= c_thr && cov_idle[r] < c_thr;
    bit edge_c = cov_idle[r] == c_thr && c_thr != 0;
    if (cv && aw && c_en && cov_pend[r] != 0 && !cov_fired[r]) begin
      if (close) sample(6);
      if (edge_c) sample(7);
    end
    // A B that leaves writes outstanding restarts the count (MAS 3.7.5): near
    // the threshold, in the cycle that would have expired, or up to 4 cycles
    // after an expiry with no handshake between.
    if (cv && b && !aw && c_en && cov_pend[r] > 1) begin
      if (!cov_fired[r] && close) sample(17);
      if (!cov_fired[r] && edge_c) sample(18);
      if (exp_open[r]) sample(19);
    end
    // The window after an expiry closes at the first handshake or after 4 cycles.
    if (exp_open[r]) begin
      exp_age[r]++;
      if (aw || b || exp_age[r] > 4) exp_open[r] = 1'b0;
    end
    cov_idle[r] = q ? cov_idle[r] + 1 : 0;
    if (aw && !b) cov_pend[r]++;
    if (b && !aw && cov_pend[r] != 0) cov_pend[r]--;
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      bit [3:0] st;
      bit any;
      int unsigned n_set;
      longint unsigned c_thr;
      @(vif.mon_cb);
      cyc++;
      if (vif.mon_cb.core_rst_n !== 1'b1) begin
        if (!in_rst) begin
          clear();
          was_hard = 1'b0;
        end
        in_rst = 1'b1;
        if (vif.mon_cb.rst_n !== 1'b1) was_hard = 1'b1;
        continue;
      end
      if (in_rst) begin
        // Out of a core reset: the RPs that expired before it may expire again.
        foreach (n_expiry[r]) if (n_expiry[r] != 0) seen_before[r] = 1'b1;
        rst_hard = was_hard;
        clear();
        in_rst = 1'b0;
      end
      step_ports();
      st = vif.mon_cb.status;
      c_thr = longint'(vif.mon_cb.thr);
      for (int unsigned r = 0; r < 4; r++) begin
        cov_status(r, st[r], c_thr, vif.mon_cb.mask === 1'b1);
        st_p[r] = st[r];
      end
      any = |st;
      if (any && mask_p && vif.mon_cb.mask !== 1'b1) sample(9);
      mask_p = vif.mon_cb.mask === 1'b1;
      n_set = $countones(st);
      if (n_set >= 2 && !multi_p) sample(10);
      multi_p = n_set >= 2;
      for (int unsigned r = 0; r < 4; r++) begin
        w1c_p[r] = vif.mon_cb.psel === 1'b1 && vif.mon_cb.penable === 1'b0 &&
                   vif.mon_cb.pwrite === 1'b1 && vif.mon_cb.paddr === addr[r] &&
                   vif.mon_cb.pwdata[st_lsb] === 1'b1;
        cov_step(r, vif.mon_cb.aw_hs[r] === 1'b1, vif.mon_cb.b_hs[r] === 1'b1,
                 vif.mon_cb.en[r] === 1'b1, c_thr);
      end
    end
  endtask
endclass
