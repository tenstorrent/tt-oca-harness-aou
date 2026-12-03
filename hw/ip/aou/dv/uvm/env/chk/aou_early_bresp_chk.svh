// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// MAS 3.7 early write response, for local writes (DUT S port -> remote model),
// built by the env in every test whose seed or test turns early response on
// for some RP (aou_t1_env).
// FEAT-R05: with EARLY_BRESP_EN=1 a bufferable write (AWCACHE[0]=1, or any
// write with EARLY_ALWAYS_EN=1, MAS 3.7.1) that is not exclusive gets its B at
// the S port before the remote die has completed it, unless an older write with the same ID was still waiting for its B when
// it was issued (MAS 3.7.7: the early B then waits for that write). FEAT-R06:
// any other write, exclusive ones included (MAS 3.7.1), gets its B only after
// the remote die completed it. B time is its BVALID rise on the S
// port, not the handshake the manager may delay with BREADY. A B that followed
// another B back to back (BVALID held across the handshake) may have waited
// behind it, so FEAT-R05 is not judged for it. Writes pair with
// their remote completion (the remote die executing the whole WriteReq, however
// it splits it) by ID and address; stimulus keeps those unique
// among in-flight writes. A remote completion carries the wire ID, which on a
// lane the asymmetric RP mapping merges is a remapped one (MAS 3.10.5): it is
// translated back to the S port's own ID (aou_t1_rp_map_chk).
// The enables are per RP and may change between traffic phases (plan 16.14,
// 16.15): the checker follows the register mirror each cycle and records each
// change, and a write is judged by its RP's setting when its AW was accepted
// (software changes it only with no write pending, WRITE_RESP_DONE = 1, MAS
// 3.7.8).
// Each pairing also tells the scoreboard the write landed at the remote die,
// so a later core reset no longer counts it as possibly lost (MAS 7.3.6), and
// each remote execution releases the S-port manager's reservation of the
// write's page (aou_axi_landing).
class aou_early_bresp_chk extends uvm_component;
  `uvm_component_utils(aou_early_bresp_chk)

  uvm_tlm_analysis_fifo #(aou_axi_txn) s_fifo;       // local manager monitor (S port)
  uvm_tlm_analysis_fifo #(aou_axi_txn) remote_fifo;  // WriteReqs the remote die executed

  int unsigned n_rp = 1;
  aou_core     rm;
  // A reset loses writes in flight on either side: unmatched writes are then
  // only reported, since some of them may have been lost before matching.
  bit          had_reset;
  aou_t1_rp_map_chk rp_map;   // wire ID -> the S port's own ID; null: the same
  aou_scoreboard sb;          // told of each landing; null: none
  aou_axi_landing landing;    // the S-port managers' writes waiting to land; null: none

  int unsigned n_early;
  int unsigned n_early_held;   // bufferable, behind an older same-ID write
  int unsigned n_normal;

  protected aou_axi_txn s_all[$];
  protected aou_axi_txn pair_s[$];
  protected aou_axi_txn pair_r[$];

  // Per RP, BVALID rise time of every B in handshake order, and the S-port
  // writes in publication (= handshake) order.
  protected time         b_rise[4][$];
  protected bit          b_queued[4][$];
  protected aou_axi_txn  s_ord[4][$];
  protected aou_axi_vif_t vif[4];
  protected time         en_t[4][$];   // mirror changes: times and {always, enable}, per RP
  protected bit [1:0]    en_v[4][$];
  protected uvm_reg_field f_en[4];
  protected uvm_reg_field f_alw[4];

  protected aou_axi_txn s_q[string][$];
  protected aou_axi_txn r_q[string][$];

  function new(string name, uvm_component parent);
    super.new(name, parent);
    s_fifo      = new("s_fifo", this);
    remote_fifo = new("remote_fifo", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    for (int unsigned r = 0; r < n_rp; r++)
      if (!uvm_config_db#(virtual aou_axi_bus_if #(.DATA_W(1024)))::get(
              this, "", $sformatf("s_axi%0d", r), vif[r]))
        `uvm_fatal(get_type_name(), $sformatf("no s_axi%0d interface", r))
  endfunction

  // The enables' mirror fields (the env sets rm in its connect_phase, which
  // runs after this component's).
  function void start_of_simulation_phase(uvm_phase phase);
    super.start_of_simulation_phase(phase);
    for (int unsigned r = 0; r < n_rp; r++) begin
      uvm_reg g = rm.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
      f_en[r] = g.get_field_by_name("early_bresp_en");
      f_alw[r] = g.get_field_by_name("early_always_en");
    end
  endfunction

  // {EARLY_ALWAYS_EN, EARLY_BRESP_EN} of RP r for writes accepted at t.
  function bit [1:0] en_at(int unsigned r, time t);
    bit [1:0] v = '0;
    foreach (en_t[r][i]) if (en_t[r][i] <= t) v = en_v[r][i];
    return v;
  endfunction

  // Records a change of RP r's enables in the mirror.
  protected function void follow(int unsigned r);
    bit [1:0] v = {f_alw[r].get_mirrored_value() != 0, f_en[r].get_mirrored_value() != 0};
    if (en_v[r].size() != 0 && en_v[r][$] == v) return;
    en_t[r].push_back($time);
    en_v[r].push_back(v);
  endfunction

  // Times each B on RP r from the pins alone. A B is in progress only while
  // BVALID is high: BVALID drops without a handshake only when a reset takes
  // the B away (MAS "AXI transactions across the reset"), and that B must not
  // be recorded later as the next handshake's.
  task watch_b(int unsigned r);
    time t0;
    bit  in_b = 1'b0;
    bit  hs_last = 1'b0;
    bit  queued = 1'b0;
    forever begin
      @(vif[r].mon_cb);
      follow(r);
      if (vif[r].mon_cb.bvalid !== 1'b1) in_b = 1'b0;
      else if (!in_b) begin
        in_b = 1'b1;
        t0 = $time;
        queued = hs_last;
      end
      hs_last = 1'b0;
      if (in_b && vif[r].mon_cb.bready === 1'b1) begin
        b_rise[r].push_back(t0);
        b_queued[r].push_back(queued);
        in_b = 1'b0;
        hs_last = 1'b1;
      end
    end
  endtask

  // The B waited behind another B the manager had not yet accepted, so when
  // it became ready cannot be seen.
  function bit b_was_queued(aou_axi_txn s);
    foreach (s_ord[s.rp][i])
      if (s_ord[s.rp][i] == s) return (i < b_queued[s.rp].size()) ? b_queued[s.rp][i] : 1'b0;
    return 1'b0;
  endfunction

  function time b_time(aou_axi_txn s);
    foreach (s_ord[s.rp][i])
      if (s_ord[s.rp][i] == s) return (i < b_rise[s.rp].size()) ? b_rise[s.rp][i] : s.t_done;
    return s.t_done;
  endfunction

  // The S port's own ID of a write (a remote completion carries the wire ID).
  function bit [9:0] s_id(aou_axi_txn t, bit is_s);
    int x;
    if (is_s || rp_map == null) return t.id;
    x = rp_map.req_port(t.rp, t.id);
    return (x >= 0) ? rp_map.orig_id(x, 1'b0, t.id) : t.id;
  endfunction

  function string key(aou_axi_txn t, bit is_s);
    return $sformatf("%0h:%0h", s_id(t, is_s), t.addr);
  endfunction

  function bit expect_early(aou_axi_txn s);
    bit [1:0] v = en_at(s.rp, s.t_addr);
    return v[0] && (s.cache[0] || v[1]) && !s.lock;
  endfunction

  function void judge(aou_axi_txn s, aou_axi_txn r);
    if (sb != null) sb.landed(s);
    pair_s.push_back(s);
    pair_r.push_back(r);
  endfunction

  // An older write with the same ID had not got its B when s was issued.
  function bit held_by_older(aou_axi_txn s);
    foreach (s_all[i])
      if (s_all[i] != s && s_all[i].id == s.id && s_all[i].t_addr < s.t_addr &&
          s_all[i].t_done >= s.t_addr)
        return 1'b1;
    return 1'b0;
  endfunction

  function void evaluate(aou_axi_txn s, aou_axi_txn r);
    if (expect_early(s) && (held_by_older(s) || b_was_queued(s))) begin
      n_early_held++;
      if (s.bresp != AOU_AXI_OKAY)
        `uvm_error(get_type_name(), $sformatf("FEAT-R05: early B is %0d, not OKAY: %s", s.bresp,
                                              s.convert2string()))
    end else if (expect_early(s)) begin
      n_early++;
      if (!(b_time(s) < r.t_done))
        `uvm_error(get_type_name(), $sformatf(
            "FEAT-R05: bufferable write's B at %0t is not before the remote completion at %0t: %s",
            b_time(s), r.t_done, s.convert2string()))
      if (s.bresp != AOU_AXI_OKAY)
        `uvm_error(get_type_name(), $sformatf("FEAT-R05: early B is %0d, not OKAY: %s", s.bresp,
                                              s.convert2string()))
    end else begin
      n_normal++;
      if (!(b_time(s) > r.t_done))
        `uvm_error(get_type_name(), $sformatf(
            "FEAT-R06: write's B at %0t is not after the remote completion at %0t: %s",
            b_time(s), r.t_done, s.convert2string()))
    end
  endfunction

  // Reset contract: the pairs found so far are judged, and writes still in
  // flight are dropped with the core (the B order restarts). Called before
  // rp_map's reset_flush, so remote completions still queued here translate
  // their IDs with the mapping they were sent under.
  function void reset_flush();
    aou_axi_txn t;
    had_reset = 1'b1;
    if (landing != null) landing.clear();
    while (s_fifo.try_get(t)) take(t, 1'b1);
    while (remote_fifo.try_get(t)) take(t, 1'b0);
    foreach (pair_s[i]) evaluate(pair_s[i], pair_r[i]);
    pair_s.delete();
    pair_r.delete();
    s_all.delete();
    s_q.delete();
    r_q.delete();
    foreach (s_ord[r]) begin
      s_ord[r].delete();
      b_rise[r].delete();
      b_queued[r].delete();
    end
  endfunction

  // The remote die has executed every transaction of WriteReq t (the L4a
  // adapter calls this, whether or not it split the request): t is its
  // remote completion, on the wire RP and ID the DUT sent it with.
  function void executed(aou_axi_txn t);
    t.t_done = $time;
    if (landing != null) landing.land(s_id(t, 1'b0), t.addr);
    void'(remote_fifo.try_put(t));
  endfunction

  function void take(aou_axi_txn t, bit is_s);
    string k;
    if (t.dir != AOU_AXI_WR || t.aborted) return;
    k = key(t, is_s);
    if (is_s) begin
      s_all.push_back(t);
      s_ord[t.rp].push_back(t);
      if (r_q.exists(k) && r_q[k].size() > 0) judge(t, r_q[k].pop_front());
      else s_q[k].push_back(t);
    end else begin
      if (s_q.exists(k) && s_q[k].size() > 0) judge(s_q[k].pop_front(), t);
      else r_q[k].push_back(t);
    end
  endfunction

  task run_phase(uvm_phase phase);
    aou_axi_txn t;
    for (int unsigned r = 0; r < n_rp; r++) begin
      automatic int unsigned rr = r;
      fork
        watch_b(rr);
      join_none
    end
    fork
      forever begin s_fifo.get(t); take(t, 1'b1); end
      forever begin remote_fifo.get(t); take(t, 1'b0); end
    join
  endtask

  // The last pairings, before any check_phase: they tell the scoreboard which
  // writes landed, and it reports the rest in its own check_phase.
  function void extract_phase(uvm_phase phase);
    aou_axi_txn t;
    while (s_fifo.try_get(t)) take(t, 1'b1);
    while (remote_fifo.try_get(t)) take(t, 1'b0);
  endfunction

  function void check_phase(uvm_phase phase);
    int unsigned left_s = 0;
    int unsigned left_r = 0;
    foreach (pair_s[i]) evaluate(pair_s[i], pair_r[i]);
    foreach (s_q[k]) left_s += s_q[k].size();
    foreach (r_q[k]) left_r += r_q[k].size();
    if (left_s + left_r != 0 && !had_reset)
      `uvm_error(get_type_name(), $sformatf(
          "FEAT-R06: %0d writes have no matching S-port B or remote completion", left_s + left_r))
    else if (left_s + left_r != 0)
      `uvm_info(get_type_name(), $sformatf(
          "%0d writes unmatched after a reset (not judged): %0d S-port B, %0d remote completion",
          left_s + left_r, left_s, left_r), UVM_LOW)
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info(get_type_name(), $sformatf(
        "%0d early, %0d early not timed (same-ID or B queue), %0d normal B",
        n_early, n_early_held, n_normal), UVM_LOW)
  endfunction
endclass
