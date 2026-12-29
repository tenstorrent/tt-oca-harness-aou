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
// the WriteReq's size. The M port's next W beat is owed once the bytes sent for
// the write reach the end of that beat, or of its burst when that comes first:
// - an earlier write's W must drain when WREADY returns, whatever a later write
//   is still waiting for;
// - a merged beat may not wait for the rest of an aggregated burst (MAS 3.8.2:
//   issued as soon as it is assembled).
// Both sides count the write's own bytes, in whole beats of its size. A burst
// the aggregator promoted can start and end inside a bus-wide beat, so its
// first and last beat can hold fewer bytes than the bus is wide.
// A W beat may be taken before its AW (AXI4 A3.3). It belongs to the burst of
// the next AW, or to a later one if WLASTs came between, so its WLAST is kept
// until that AW gives the beat's size and its write, and is counted then.
// Which M-port bursts make up a write (the splitter's cut) comes from
// aou_t1_mshape_chk's model (aw_taken()). Where the bursts cannot be matched
// (a debug-window write, which the DUT answers itself, or a burst after a
// reset), the RP falls back until the next reset or link restart to the coarse
// condition: W owed once the remote die has nothing queued at all.
//
// Data sent is data received only while the link holds. From a link loss
// (O_FDI_FSM_STATE LinkError, LinkReset or Disabled) nothing is owed: the DUT
// drops what the Adapter still delivers (integration guide, "FDI RX flush"),
// the Adapter drops the rest, and a write in progress ends with the core reset
// that must follow (MAS 7.3.6). That lasts until the link is Active again, with
// or without a core reset in between (none is due after a loss with AoU
// DISABLED); what was in service before is dropped then.
// A Retrain loses no data but holds back what the Adapter has yet to deliver,
// for as long as it lasts (UCIe r3.0 10.3.3.4 sets no limit). While
// O_FDI_FSM_STATE reads Retrain the count holds, neither growing nor starting
// again, so a stall that began before the Retrain or outlasts it is still
// reported. In L1 no write is in service: L1 is entered only with AoU DISABLED.
`uvm_analysis_imp_decl(_wprog_rem)

class aou_t1_wprog_chk extends uvm_component;
  `uvm_component_utils(aou_t1_wprog_chk)

  uvm_analysis_imp_wprog_rem #(aou_msg, aou_t1_wprog_chk) rem_msg_imp;   // L3 ap_tx_msg

  aou_axi_vif_t     vif[];      // M ports
  virtual aou_bringup_if brg_vif;   // O_FDI_FSM_STATE
  aou_l3_model      model;      // the remote die's transmit queue
  aou_t1_mshape_chk mshape;     // which M-port bursts make up a write
  int unsigned      bound = 2000;

  // A remote write in service on an RP: its beats, how many the remote die
  // has sent, its beat bytes, the bytes of its M-port bursts that have had
  // their AW and whether they all have.
  typedef struct {
    int unsigned n;
    int unsigned sent;
    int unsigned bytes;
    int unsigned aw_bytes;
    bit          aw_all;
  } wr_t;
  // An M-port burst with its AW accepted: its beat bytes, where its next beat
  // and the burst itself end, in bytes from the start of its write, and whether
  // it is its write's last.
  typedef struct {
    int unsigned bytes;
    int unsigned beat_end;
    int unsigned burst_end;
    bit          last;
  } mb_t;
  protected wr_t         wq[4][$];
  protected mb_t         mq[4][$];
  protected bit          early[4][$]; // WLAST of each W beat taken before its AW
  protected int unsigned orphan[4];   // WriteData sent ahead of its WriteReq
  protected bit          lost[4];
  protected bit          down[4];     // link lost, not Active again yet
  protected int unsigned n_aw[];
  protected int unsigned n_wl[];
  protected int unsigned idle[];
  protected int unsigned longest;
  protected int unsigned n_judged;    // waits for a W beat that was owed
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
    early[x].delete();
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
    early[x].delete();
  endfunction

  // A message the remote die put into a flit.
  function void write_wprog_rem(aou_msg m);
    aou_msg_wreq q;
    int unsigned x = 32'(m.rp);
    if (x >= 4 || lost[x]) return;   // the fallback needs no list of writes
    if (m.msg_type == AOU_MT_WREQ && $cast(q, m)) begin
      wr_t w;
      bit  en;
      w.n = int'(q.len) + 1;
      w.bytes = 1 << int'(q.size);
      w.sent = (orphan[x] < w.n) ? orphan[x] : w.n;
      orphan[x] -= w.sent;
      w.aw_bytes = 0;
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

  protected static function int unsigned min(int unsigned a, int unsigned b);
    return (a < b) ? a : b;
  endfunction

  // An AW accepted at M port x: the burst belongs to the oldest write that
  // still has bursts to issue. Its W beats taken before the AW count now.
  protected function void take_aw(int unsigned x);
    mb_t b;
    int  agg;
    int  k = -1;
    bit  last;
    int unsigned bytes;
    int unsigned skip;
    foreach (wq[x][i])
      if (!wq[x][i].aw_all) begin
        k = i;
        break;
      end
    agg = (mshape == null) ? -1 :
          mshape.aw_taken(x, 1'b0, int'(vif[x].mon_cb.awid), vif[x].mon_cb.awaddr,
                          vif[x].mon_cb.awsize, vif[x].mon_cb.awlen, last, bytes, skip);
    if (agg < 0 || k < 0) begin
      lose(x);
      return;
    end
    b.bytes = 1 << int'(vif[x].mon_cb.awsize);
    b.burst_end = wq[x][k].aw_bytes + bytes;
    b.beat_end = min(wq[x][k].aw_bytes + b.bytes - skip, b.burst_end);
    b.last = last;
    wq[x][k].aw_bytes = b.burst_end;
    if (last) wq[x][k].aw_all = 1'b1;
    mq[x].push_back(b);
    while (early[x].size() > 0 && mq[x].size() > 0) take_w(x, early[x].pop_front());
  endfunction

  // A W beat at M port x. With no burst open, its AW is still to come.
  protected function void take_w(int unsigned x, bit wlast);
    if (lost[x]) return;
    if (mq[x].size() == 0) begin
      early[x].push_back(wlast);
      return;
    end
    mq[x][0].beat_end = min(mq[x][0].beat_end + mq[x][0].bytes, mq[x][0].burst_end);
    if (!wlast) return;
    if (mq[x][0].last) void'(wq[x].pop_front());
    void'(mq[x].pop_front());
  endfunction

  // 1: M port x owes its next W beat.
  protected function bit owed(int unsigned x);
    if (down[x] || n_aw[x] <= n_wl[x]) return 1'b0;
    if (lost[x]) return model.pk.queued_msgs() == 0;
    if (mq[x].size() == 0 || wq[x].size() == 0) return 1'b0;
    return wq[x][0].sent * wq[x][0].bytes >= mq[x][0].beat_end;
  endfunction

  // Follows the link for M port x (see the header).
  protected function void follow_link(int unsigned x);
    case (brg_vif.mon_cb.fdi_fsm_state)
      FDI_STS_LINKERROR, FDI_STS_LINKRESET, FDI_STS_DISABLED: down[x] = 1'b1;
      FDI_STS_ACTIVE: begin
        if (down[x]) clear(x);
        down[x] = 1'b0;
      end
      default: ;
    endcase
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
      if (r < 4) follow_link(r);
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
      if (brg_vif.mon_cb.fdi_fsm_state == FDI_STS_RETRAIN) continue;   // the count holds
      if (r >= 4 || !owed(r)) begin
        idle[r] = 0;
        continue;
      end
      if (idle[r]++ == 0 && !aou_unjudged::off(AOU_UJ_M, r)) n_judged++;
      if (idle[r] > longest) longest = idle[r];
      if (idle[r] == bound) begin
        `AOU_UJ_RULE_ERROR("T1-C46", AOU_UJ_M, r, $sformatf(
            {"T1-C46: M port %0d has had an AW accepted with its W burst unfinished for %0d ",
             "cycles without presenting a W beat, with the remote die's data for it sent"},
            r, bound))
      end
    end
  endtask

  function void report_phase(uvm_phase phase);
    aou_rule_log::check("T1-C46", get_type_name(), n_judged);
    `uvm_info(get_type_name(), $sformatf(
        {"%0d waits for a W beat whose data the remote die had sent, the longest %0d cycles; ",
         "%0d times an RP could not match its bursts and fell back"}, n_judged, longest, n_lost),
        UVM_LOW)
  endfunction
endclass
