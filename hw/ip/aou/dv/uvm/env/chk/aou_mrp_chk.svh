// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Multi-RP accounting, arbitration and independence (plan 2.12), built by the
// env in every test (aou_mrp_vseq opens the windows), on the local
// managers' and remote managers' completed transactions and the messages L3
// decodes from the DUT. A DUT request is counted for the S port it came from
// (aou_t1_rp_map_chk: its lane's DEST_RP and, on a lane several ports share,
// its ID's source tag); the other messages by wire RP (identity DEST_RP).
// T1-M01: per RP, the DUT sends one WriteReq/ReadReq per S-port transaction of
//   that RP and one WriteResp / last ReadData per remote-die transaction of
//   that RP; an RP the scenario left idle carries no AXI message. A reset ends
//   the transactions in flight, so the counts restart at it, and a traffic
//   abort leaves some without their pair, so nothing is judged from one until
//   the next reset.
// T1-M02: in an arbitration window (every busy RP backlogged), by the time the
//   first RP has sent all of its requests every other busy RP has sent at
//   least min_share_pct of its own (round-robin, MAS 3.2.1: no RP starves).
// T1-M03: in an independence window, every busy RP other than slow_rp
//   completes all of its transactions while slow_rp still has some to finish.
//   A remote-die transaction belongs to the DUT RP its request reaches (the
//   remote die's DEST_RP for its plane), whose M port serves it.
//   An S port that shares slow_rp's TX lane under the RP mapping shares its
//   credit and its one-at-a-time writes (MAS 3.10.4), so it may legally be
//   held up with slow_rp: only its remote-die transactions, which the mapping
//   does not move, are held to the rule.
class aou_mrp_chk extends uvm_component;
  `uvm_component_utils(aou_mrp_chk)

  uvm_tlm_analysis_fifo #(aou_axi_txn) loc_fifo;   // S-port managers
  uvm_tlm_analysis_fifo #(aou_axi_txn) rem_fifo;   // remote-die managers
  uvm_tlm_analysis_fifo #(aou_msg)     dut_fifo;   // DUT -> remote die

  aou_t1_rp_map_chk rp_map;   // a request's S port; null: its wire RP
  aou_l3_cfg        l3_cfg;   // dest_rp: the remote die's plane -> the DUT's RP; null: identity
  int unsigned min_share_pct = 25;
  bit          acct_ok = 1'b1;   // no traffic abort since the last reset: T1-M01 applies
  int          slow_rp = -1;

  // n_loc, n_rem, n_req and n_rsp at the last reset: T1-M01 counts from there.
  protected int unsigned base[4][4];
  // Per-RP statistics (plan 12.19), whole test.
  int unsigned n_loc[4];       // S-port transactions completed
  int unsigned n_rem[4];       // remote-die transactions completed
  int unsigned n_req[4];       // WriteReq + ReadReq the DUT sent
  int unsigned n_rsp[4];       // WriteResp + last ReadData the DUT sent
  int unsigned n_wdata[4];     // WriteData(Full) the DUT sent
  int unsigned n_rdata[4];     // ReadData beats the DUT sent

  // Window state
  protected bit          arb_open;
  protected bit          ind_open;
  protected int unsigned arb_seq[$];         // wire RP of each DUT request in the window
  // Last completion per RP in the window, [rp][1: S port, 0: remote die].
  protected time         ind_last[4][2];
  protected int unsigned ind_n[4];
  protected int unsigned n_arb_windows;
  protected int unsigned n_ind_windows;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    loc_fifo = new("loc_fifo", this);
    rem_fifo = new("rem_fifo", this);
    dut_fifo = new("dut_fifo", this);
  endfunction

  // The statistics count a remote-die transaction under its plane, as the DUT's
  // responses carry it on the wire; the independence window under the DUT RP.
  function void take_txn(aou_axi_txn t, bit loc);
    int unsigned d;
    if (t.aborted || t.rp > 3) return;
    if (loc) n_loc[t.rp]++;
    else n_rem[t.rp]++;
    if (ind_open) begin
      d = (loc || l3_cfg == null) ? t.rp : int'(l3_cfg.dest_rp[t.rp]);
      ind_n[d]++;
      if (t.t_done > ind_last[d][loc]) ind_last[d][loc] = t.t_done;
    end
  endfunction

  function void take_msg(aou_msg m);
    aou_msg_rdata d;
    aou_msg_req q;
    int x;
    case (m.msg_type)
      AOU_MT_WREQ, AOU_MT_RREQ: begin
        x = int'(m.rp);
        if (rp_map != null && $cast(q, m)) x = rp_map.req_port(int'(m.rp), q.id);
        if (x < 0) return;   // FEAT-R29 reports it
        n_req[x]++;
        if (arb_open) arb_seq.push_back(32'(x));
      end
      AOU_MT_WDATA, AOU_MT_WDATAF: n_wdata[m.rp]++;
      AOU_MT_WRESP: n_rsp[m.rp]++;
      AOU_MT_RDATA: begin
        n_rdata[m.rp]++;
        if ($cast(d, m) && d.last) n_rsp[m.rp]++;
      end
      default: ;
    endcase
  endfunction

  function void flush();
    aou_axi_txn t;
    aou_msg m;
    while (loc_fifo.try_get(t)) take_txn(t, 1'b1);
    while (rem_fifo.try_get(t)) take_txn(t, 1'b0);
    while (dut_fifo.try_get(m)) take_msg(m);
  endfunction

  task run_phase(uvm_phase phase);
    aou_axi_txn t;
    aou_axi_txn u;
    aou_msg m;
    fork
      forever begin loc_fifo.get(t); take_txn(t, 1'b1); end
      forever begin rem_fifo.get(u); take_txn(u, 1'b0); end
      forever begin dut_fifo.get(m); take_msg(m); end
    join
  endtask

  function void arb_start();
    flush();
    arb_seq.delete();
    arb_open = 1'b1;
  endfunction

  function void arb_stop();
    int unsigned total[4];
    int unsigned cnt[4];
    int          first = -1;
    int unsigned k;
    flush();
    arb_open = 1'b0;
    n_arb_windows++;
    foreach (arb_seq[i]) total[arb_seq[i]]++;
    for (k = 0; k < arb_seq.size(); k++) begin
      cnt[arb_seq[k]]++;
      if (cnt[arb_seq[k]] == total[arb_seq[k]]) begin
        first = int'(arb_seq[k]);
        break;
      end
    end
    `uvm_info(get_type_name(), $sformatf(
              "arbitration window: requests per RP %p; when RP%0d sent its last, others had %p",
              total, first, cnt), UVM_LOW)
    aou_rule_log::check("T1-M02", get_type_name());
    if (first < 0) begin
      aou_rule_log::fire("T1-M02", get_type_name());
      `uvm_error(get_type_name(), "T1-M02: no DUT request in the arbitration window")
      return;
    end
    for (int r = 0; r < 4; r++) begin
      if (r == first || total[r] == 0) continue;
      if (cnt[r] * 100 < total[r] * min_share_pct) begin
        aou_rule_log::fire("T1-M02", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
                   {"T1-M02: RP%0d had sent %0d of its %0d requests when RP%0d had sent all ",
                    "%0d (needs %0d%%)"}, r, cnt[r], total[r], first, total[first],
                   min_share_pct))
      end
    end
  endfunction

  function void ind_start(int unsigned slow);
    flush();
    slow_rp = int'(slow);
    foreach (ind_n[r]) begin
      ind_last[r] = '{0, 0};
      ind_n[r] = 0;
    end
    ind_open = 1'b1;
  endfunction

  // Port r shares slow_rp's TX lane under the RP mapping.
  protected function bit on_slow_lane(int unsigned r);
    return rp_map != null && rp_map.merged(slow_rp) && rp_map.lane(r) == rp_map.lane(slow_rp);
  endfunction

  function void ind_stop();
    time slow_last;
    flush();
    ind_open = 1'b0;
    n_ind_windows++;
    `uvm_info(get_type_name(), $sformatf(
              "independence window, slow RP%0d: completions per RP %p, last at %p", slow_rp,
              ind_n, ind_last), UVM_LOW)
    aou_rule_log::check("T1-M03", get_type_name());
    if (ind_n[slow_rp] == 0) begin
      aou_rule_log::fire("T1-M03", get_type_name());
      `uvm_error(get_type_name(), $sformatf("T1-M03: slow RP%0d completed nothing", slow_rp))
      return;
    end
    slow_last = (ind_last[slow_rp][1] > ind_last[slow_rp][0]) ? ind_last[slow_rp][1] :
                                                                  ind_last[slow_rp][0];
    for (int r = 0; r < 4; r++) begin
      bit mate;
      time last;
      if (r == slow_rp || ind_n[r] == 0) continue;
      mate = on_slow_lane(r);
      last = (!mate && ind_last[r][1] > ind_last[r][0]) ? ind_last[r][1] : ind_last[r][0];
      if (last >= slow_last) begin
        aou_rule_log::fire("T1-M03", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
                   "T1-M03: RP%0d finished at %0t, not before slowed RP%0d (%0t)", r,
                   last, slow_rp, slow_last))
      end else if (mate) begin
        `uvm_info(get_type_name(), $sformatf(
                  "RP%0d shares slowed RP%0d's lane: only its remote-die transactions checked",
                  r, slow_rp), UVM_LOW)
      end
    end
  endfunction

  // Reset contract: transactions in flight end aborted, which take_txn() does
  // not count, so the counts pair up again from here.
  function void reset_flush();
    flush();
    base = '{n_loc, n_rem, n_req, n_rsp};
    acct_ok = 1'b1;
  endfunction

  function void check_phase(uvm_phase phase);
    flush();
    if (!acct_ok) return;
    for (int r = 0; r < 4; r++) begin
      int unsigned loc = n_loc[r] - base[0][r];
      int unsigned rem = n_rem[r] - base[1][r];
      int unsigned req = n_req[r] - base[2][r];
      int unsigned rsp = n_rsp[r] - base[3][r];
      if (loc + rem + req + rsp != 0) aou_rule_log::check("T1-M01", get_type_name());
      if (req != loc) begin
        aou_rule_log::fire("T1-M01", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
                   "T1-M01: RP%0d: DUT sent %0d requests for %0d S-port transactions", r, req,
                   loc))
      end
      if (rsp != rem) begin
        aou_rule_log::fire("T1-M01", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
                   "T1-M01: RP%0d: DUT sent %0d responses for %0d remote-die transactions", r,
                   rsp, rem))
      end
    end
  endfunction

  function void report_phase(uvm_phase phase);
    for (int r = 0; r < 4; r++)
      `uvm_info(get_type_name(), $sformatf(
                {"RP%0d statistics: S-port txns %0d, remote txns %0d; DUT sent %0d requests, ",
                 "%0d WriteData, %0d ReadData, %0d responses"}, r, n_loc[r], n_rem[r], n_req[r],
                n_wdata[r], n_rdata[r], n_rsp[r]), UVM_LOW)
  endfunction
endclass
