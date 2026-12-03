// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Write-data progress on the DUT's M ports, in every test.
//   T1-C46: once an M port has accepted an AW whose W burst is not finished,
//           the DUT presents the next W beat within bound cycles whenever the
//           remote die has already sent the data that beat is made of. Cycles
//           in which the subordinate holds WREADY low with WVALID high
//           (backpressure) do not count; a W handshake restarts the count.
//           Reported once per stall.
// AXI puts no bound on W after AW, so this is a progress check, not a
// protocol rule: the bound (+wprog_bound, default 2000 cycles) is far above
// any internal latency, and a stall that long with the data inside the DUT is
// a hang in the making.
//
// The data owed comes from the ports and the messages alone. Per RP, the
// remote die's writes are carried out in the order it sent their WriteReqs,
// and their WriteData follows that order (AoU carries no write data ID; AXI4
// A5.1 keeps W in AW order), so the oldest unfinished write owns the M port's
// next W beats and the WriteData the remote die sends next. The data a write
// has delivered is the beats the remote die put into flits (L3 ap_tx_msg) at
// the WriteReq's size. Its W at the M port is owed:
// - in full once every beat of it is sent: an earlier write's W must drain
//   when WREADY returns, whatever a later write is still waiting for;
// - in part as beats are assembled: once the bytes sent exceed the bytes the
//   M port has carried for it by two of the current burst's beats (one for an
//   unaligned start), the next beat is owed, so a merged beat may not wait for
//   the rest of an aggregated burst.
// Which M-port bursts make up a write (the splitter's cut) comes from
// aou_t1_mshape_chk's model (aw_taken()). Where the bursts cannot be matched
// (a debug-window write, which the DUT answers itself, or a burst after a
// reset), the RP falls back until the next reset to the coarse condition: W
// owed once the remote die has nothing queued at all.
`uvm_analysis_imp_decl(_wprog_rem)

class aou_t1_wprog_chk extends uvm_component;
  `uvm_component_utils(aou_t1_wprog_chk)

  uvm_analysis_imp_wprog_rem #(aou_msg, aou_t1_wprog_chk) rem_msg_imp;   // L3 ap_tx_msg

  aou_axi_vif_t     vif[];      // M ports
  aou_l3_model      model;      // the remote die's transmit queue
  aou_t1_mshape_chk mshape;     // which M-port bursts make up a write
  int unsigned      bound = 2000;

  // A remote write in service on an RP: its beats, how many the remote die
  // has sent, its beat bytes, the bytes the M port has carried for it and
  // whether every one of its M-port bursts has had its AW.
  typedef struct {
    int unsigned n;
    int unsigned sent;
    int unsigned bytes;
    longint      carried;
    bit          aw_all;
  } wr_t;
  // An M-port burst with its AW accepted: its beat bytes and whether it is
  // its write's last.
  typedef struct {
    int unsigned bytes;
    bit          last;
  } mb_t;
  protected wr_t         wq[4][$];
  protected mb_t         mq[4][$];
  protected int unsigned orphan[4];   // WriteData sent ahead of its WriteReq
  protected bit          lost[4];
  protected int unsigned n_aw[];
  protected int unsigned n_wl[];
  protected int unsigned idle[];
  protected int unsigned longest;
  protected int unsigned n_lost;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    rem_msg_imp = new("rem_msg_imp", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    void'($value$plusargs("wprog_bound=%d", bound));
  endfunction

  protected function void clear(int unsigned x);
    wq[x].delete();
    mq[x].delete();
    orphan[x] = 0;
    lost[x] = 1'b0;
  endfunction

  // Reset contract: writes in service are lost with the core.
  function void reset_flush();
    for (int unsigned x = 0; x < 4; x++) clear(x);
  endfunction

  protected function void lose(int unsigned x);
    if (!lost[x]) n_lost++;
    lost[x] = 1'b1;
  endfunction

  // A message the remote die put into a flit.
  function void write_wprog_rem(aou_msg m);
    aou_msg_wreq q;
    int unsigned x = 32'(m.rp);
    if (x >= 4) return;
    if (m.msg_type == AOU_MT_WREQ && $cast(q, m)) begin
      wr_t w;
      bit  en;
      w.n = int'(q.len) + 1;
      w.bytes = 1 << int'(q.size);
      w.sent = (orphan[x] < w.n) ? orphan[x] : w.n;
      orphan[x] -= w.sent;
      w.carried = 0;
      w.aw_all = 1'b0;
      wq[x].push_back(w);
      if (mshape != null && mshape.dbg != null &&
          aou_t1_mshape_chk::align(q.addr, 7) == mshape.dbg.window_of(x, en) && en)
        lose(x);
    end else if (m.msg_type inside {AOU_MT_WDATA, AOU_MT_WDATAF}) begin
      foreach (wq[x][k])
        if (wq[x][k].sent < wq[x][k].n) begin
          wq[x][k].sent++;
          return;
        end
      orphan[x]++;
    end
  endfunction

  // An AW accepted at M port x: the burst belongs to the oldest write that
  // still has bursts to issue.
  protected function void take_aw(int unsigned x);
    mb_t b;
    int  agg;
    int  k = -1;
    bit  last;
    foreach (wq[x][i])
      if (!wq[x][i].aw_all) begin
        k = i;
        break;
      end
    agg = (mshape == null) ? -1 :
          mshape.aw_taken(x, 1'b0, int'(vif[x].mon_cb.awid), vif[x].mon_cb.awaddr,
                          vif[x].mon_cb.awsize, vif[x].mon_cb.awlen, last);
    if (agg < 0 || k < 0) begin
      lose(x);
      return;
    end
    b.bytes = 1 << int'(vif[x].mon_cb.awsize);
    b.last = last;
    if (last) wq[x][k].aw_all = 1'b1;
    mq[x].push_back(b);
  endfunction

  // A W beat at M port x.
  protected function void take_w(int unsigned x, bit wlast);
    if (lost[x] || mq[x].size() == 0 || wq[x].size() == 0) return;
    wq[x][0].carried += longint'(mq[x][0].bytes);
    if (!wlast) return;
    if (mq[x][0].last) void'(wq[x].pop_front());
    void'(mq[x].pop_front());
  endfunction

  // 1: M port x owes its next W beat.
  protected function bit owed(int unsigned x);
    if (n_aw[x] <= n_wl[x]) return 1'b0;
    if (lost[x]) return model.pk.queued_msgs() == 0;
    if (mq[x].size() == 0 || wq[x].size() == 0) return 1'b0;
    if (wq[x][0].sent == wq[x][0].n) return 1'b1;
    return longint'(wq[x][0].sent) * longint'(wq[x][0].bytes) >=
           wq[x][0].carried + 2 * longint'(mq[x][0].bytes);
  endfunction

  task run_phase(uvm_phase phase);
    n_aw = new[vif.size()];
    n_wl = new[vif.size()];
    idle = new[vif.size()];
    foreach (vif[r]) begin
      automatic int unsigned rr = r;
      fork
        watch(rr);
      join_none
    end
  endtask

  protected task watch(int unsigned r);
    forever begin
      bit wh;
      @(vif[r].mon_cb);
      if (vif[r].mon_cb.resetn !== 1'b1) begin
        n_aw[r] = 0;
        n_wl[r] = 0;
        idle[r] = 0;
        if (r < 4) clear(r);
        continue;
      end
      wh = vif[r].mon_cb.wvalid === 1'b1 && vif[r].mon_cb.wready === 1'b1;
      if (vif[r].mon_cb.awvalid === 1'b1 && vif[r].mon_cb.awready === 1'b1) begin
        n_aw[r]++;
        if (r < 4 && !lost[r]) take_aw(r);
      end
      if (wh) begin
        idle[r] = 0;
        if (r < 4) take_w(r, vif[r].mon_cb.wlast === 1'b1);
        if (vif[r].mon_cb.wlast === 1'b1) n_wl[r]++;
        continue;
      end
      if (vif[r].mon_cb.wvalid === 1'b1) continue;   // backpressure: paused
      if (r >= 4 || !owed(r)) begin
        idle[r] = 0;
        continue;
      end
      idle[r]++;
      if (idle[r] > longest) longest = idle[r];
      if (idle[r] == bound) begin
        aou_rule_log::fire("T1-C46", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
            {"T1-C46: M port %0d has had an AW accepted with its W burst unfinished for %0d ",
             "cycles without presenting a W beat, with the remote die's data for it sent"},
            r, bound))
      end
    end
  endtask

  function void report_phase(uvm_phase phase);
    aou_rule_log::check("T1-C46", get_type_name());
    `uvm_info(get_type_name(), $sformatf(
        {"longest wait for a W beat whose data the remote die had sent: %0d cycles; ",
         "%0d times an RP could not match its bursts and fell back"}, longest, n_lost),
        UVM_LOW)
  endfunction
endclass
