// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// AXI4 manager driver. Each channel runs in its own thread, so AW, W and AR
// proceed independently up to the outstanding limits. item_done() returns once
// a transaction is queued; the completed transaction (B or R filled in) comes
// back through put_response().
class aou_axi_mgr_driver extends uvm_driver #(aou_axi_txn);
  `uvm_component_utils(aou_axi_mgr_driver)

  aou_axi_cfg cfg;

  protected aou_axi_vif_t vif;
  protected aou_axi_idle  idle;
  protected mailbox #(aou_axi_mgr_item) aw_mb;
  protected mailbox #(aou_axi_mgr_item) w_mb;
  protected mailbox #(aou_axi_mgr_item) ar_mb;
  protected aou_axi_mgr_item wr_os[$];
  protected aou_axi_mgr_item rd_os[$];
  protected semaphore wr_tok;
  protected semaphore rd_tok;
  protected bit [1023:0] data_mask;
  protected bit [127:0]  strb_mask;
  // Responses still owed for transactions abort_traffic() ended with no reset, per
  // ID: the DUT keeps them and answers. For stale_window after the flush a response
  // on such an ID is taken to be the owed one (AXI keeps responses in order per ID)
  // and dropped, and new transactions on that ID wait until it has come or the
  // window has passed. An entry is null once its transaction has gone back to the
  // sequence. The flush cannot take back a request that is presented but not yet
  // handed over: it reaches the DUT later and really executes. Such a transaction
  // goes back only when its response is dropped (or the window passes), so its
  // sequence keeps the addresses reserved meanwhile and cannot issue an
  // overlapping transaction. After a bus reset nothing is owed (integration
  // guide 3.1.1): a response that comes anyway is an error.
  time                   stale_window = 10us;
  protected aou_axi_mgr_item stale_b[bit [9:0]][$];
  protected aou_axi_mgr_item stale_r[bit [9:0]][$];
  protected int unsigned stale_held;
  protected int unsigned n_owed;   // responses the DUT owes aborted transactions
  protected time         stale_until;
  protected uvm_event    flush_ev;
  int unsigned           n_aborted;
  // 1: no new transaction reaches the bus (the local software has stopped
  // issuing, MAS software-operation 7.3.5). A write whose AW or W has started
  // still finishes, and responses are still taken.
  bit                    hold_new = 1'b0;
  // 1: RREADY stays low whatever the timing says, until a test clears it (a
  // directed hold; AXI4 A3.2.1 lets a receiver keep READY low while VALID is
  // high). The R response hold below is frozen meanwhile.
  bit                    hold_rready = 1'b0;
  // 1: BREADY stays low, so a test can place a B handshake in a chosen cycle
  // (BREADY is driven a cycle after a change).
  bit                    hold_b = 1'b0;
  // Response hold (timing.b_fill_hold, r_fill_hold), per channel: 0 B, 1 R.
  protected bit          fh_on[2];
  protected int unsigned fh_cyc[2];
  protected int unsigned fh_min[2];
  protected int unsigned fh_idle[2];
  protected int unsigned fh_seen[2];
  protected int unsigned fh_gap[2];
  // AW handshakes so far, for the AW-ahead hold (timing.aw_ahead), and its
  // depth fixed by +aw_ahead=n (-1: none).
  protected int unsigned n_aw_hs;
  protected int          aw_ahead_fixed = -1;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    aw_mb = new();
    w_mb  = new();
    ar_mb = new();
    flush_ev = new("flush_ev");
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    int n;
    if ($value$plusargs("aw_ahead=%d", n)) aw_ahead_fixed = n;
    vif       = cfg.vif;
    idle      = new(get_full_name());
    wr_tok    = new(cfg.max_wr_outstanding);
    rd_tok    = new(cfg.max_rd_outstanding);
    data_mask = {1024{1'b1}} >> (1024 - 8 * cfg.data_bytes);
    strb_mask = {128{1'b1}} >> (128 - cfg.data_bytes);
  endfunction

  task run_phase(uvm_phase phase);
    idle_outputs();
    @(vif.mgr_cb);
    while (vif.mgr_cb.resetn !== 1'b1) @(vif.mgr_cb);
    fork
      forever begin
        fork
          begin
            fork
              aw_loop();
              w_loop();
              ar_loop();
              b_loop();
              r_loop();
            join_none
            flush_ev.wait_trigger();
            disable fork;
          end
        join
        idle_outputs();
        // A flush on a bus reset (I_RESETN, AOU_SW_RESET) comes at its
        // assertion: restart once it is over.
        @(vif.mgr_cb);
        while (vif.mgr_cb.resetn !== 1'b1) @(vif.mgr_cb);
      end
    join_none
    forever begin
      seq_item_port.get_next_item(req);
      accept(req);
      seq_item_port.item_done();
    end
  endtask

  // Transactions awaiting a response, including those abort_traffic() ended
  // whose response the DUT still owes (n_owed).
  function int unsigned outstanding();
    return wr_os.size() + rd_os.size() + n_owed;
  endfunction

  // Transactions whose request has reached the bus and that await a response.
  function int unsigned issued();
    int unsigned n = 0;
    foreach (wr_os[k]) if (wr_os[k].addr_started || wr_os[k].w_started) n++;
    foreach (rd_os[k]) if (rd_os[k].addr_started) n++;
    return n;
  endfunction

  // Transactions on the bus whose request (AW and every W beat, or AR) has
  // not been fully handed over yet.
  function int unsigned issuing();
    int unsigned n = 0;
    foreach (wr_os[k])
      if ((wr_os[k].addr_started || wr_os[k].w_started) && !(wr_os[k].addr_done && wr_os[k].w_done))
        n++;
    foreach (rd_os[k]) if (rd_os[k].addr_started && !rd_os[k].addr_done) n++;
    return n;
  endfunction

  // Reset contract: every queued or in-flight transaction ends now with
  // aborted = 1 (returned through put_response so sequences continue and
  // appended to `aborted` for the scoreboard). bus_reset (the port's own
  // reset: I_RESETN or AOU_SW_RESET, which the local agents share with the DUT's
  // ports): the channel threads also restart with idle outputs once the reset is
  // over, and no response to anything before it is accepted any more.
  // Otherwise (abort_traffic: no reset) a burst whose AW or W has started is
  // still driven to completion, as AXI requires, and the responses the DUT still
  // sends for what reached the bus are dropped (stale_window).
  function void reset_flush(ref aou_axi_txn aborted[$], input bit bus_reset = 1'b1);
    aou_axi_mgr_item it;
    aou_axi_mgr_item aw_l[$];
    aou_axi_mgr_item w_l[$];
    while (aw_mb.try_get(it) != 0) aw_l.push_back(it);
    while (w_mb.try_get(it) != 0) w_l.push_back(it);
    while (ar_mb.try_get(it) != 0) it.untouched = 1'b1;
    foreach (aw_l[i]) foreach (w_l[j]) if (aw_l[i] == w_l[j]) aw_l[i].untouched = 1'b1;
    if (!bus_reset) begin
      // A burst with its AW or its W already on the bus must finish.
      foreach (aw_l[i]) if (!aw_l[i].untouched) void'(aw_mb.try_put(aw_l[i]));
      foreach (w_l[j]) if (!w_l[j].untouched) void'(w_mb.try_put(w_l[j]));
    end
    if (bus_reset) begin
      // The DUT has lost what an earlier abort_traffic() left it owing, too.
      release_held_all();
      stale_b.delete();
      stale_r.delete();
      n_owed = 0;
    end
    // Without a reset the DUT still answers what reached the bus: owed until
    // it has.
    foreach (wr_os[k]) begin
      it = wr_os[k];
      if (!bus_reset && !it.untouched) begin
        n_owed++;
        if (!(it.addr_done && it.w_done)) begin
          hold(it, aborted);
          stale_b[it.txn.id].push_back(it);
          continue;
        end
        stale_b[it.txn.id].push_back(null);
      end
      abort(it.txn, aborted);
      wr_tok.put(1);
    end
    foreach (rd_os[k]) begin
      it = rd_os[k];
      if (!bus_reset && !it.untouched) begin
        n_owed++;
        if (!it.addr_done) begin
          hold(it, aborted);
          stale_r[it.txn.id].push_back(it);
          continue;
        end
        stale_r[it.txn.id].push_back(null);
      end
      abort(it.txn, aborted);
      rd_tok.put(1);
    end
    wr_os.delete();
    rd_os.delete();
    if (bus_reset) flush_ev.trigger();
    else stale_until = $time + stale_window;
  endfunction

  // Within stale_window a response on an ID with a stale count is taken as
  // the stale one; after it, a stale count only absorbs a response nothing
  // else matches (a late answer to an aborted request).
  protected function bit is_stale(bit rd, bit [9:0] id);
    return $time <= stale_until && owes(rd, id);
  endfunction

  protected function bit owes(bit rd, bit [9:0] id);
    if (rd) return stale_r.exists(id) && stale_r[id].size() > 0;
    return stale_b.exists(id) && stale_b[id].size() > 0;
  endfunction

  // The stale response for the oldest aborted transaction on id has come.
  protected function void drop_stale(bit rd, bit [9:0] id);
    aou_axi_mgr_item it = rd ? stale_r[id].pop_front() : stale_b[id].pop_front();
    if (it != null) release_held(it, rd);
    if (n_owed != 0) n_owed--;
  endfunction

  protected function void abort(aou_axi_txn t, ref aou_axi_txn aborted[$]);
    t.aborted = 1'b1;
    t.t_done = $time;
    n_aborted++;
    aborted.push_back(t);
    seq_item_port.put_response(t);
  endfunction

  // Aborted for the scoreboard now, returned to the sequence by release_held().
  protected function void hold(aou_axi_mgr_item it, ref aou_axi_txn aborted[$]);
    it.txn.aborted = 1'b1;
    n_aborted++;
    aborted.push_back(it.txn);
    stale_held++;
  endfunction

  protected function void release_held(aou_axi_mgr_item it, bit rd);
    it.txn.t_done = $time;
    stale_held--;
    seq_item_port.put_response(it.txn);
    if (rd) rd_tok.put(1);
    else wr_tok.put(1);
  endfunction

  // Held transactions go back without their response: the window has passed, or a
  // reset lost them.
  protected function void release_held_all();
    foreach (stale_b[id]) foreach (stale_b[id][k]) if (stale_b[id][k] != null) begin
      release_held(stale_b[id][k], 1'b0);
      stale_b[id][k] = null;
    end
    foreach (stale_r[id]) foreach (stale_r[id][k]) if (stale_r[id][k] != null) begin
      release_held(stale_r[id][k], 1'b1);
      stale_r[id][k] = null;
    end
  endfunction

  protected task accept(aou_axi_txn t);
    aou_axi_mgr_item it = aou_axi_mgr_item::type_id::create("it");
    if (t.data_bytes != cfg.data_bytes)
      `uvm_fatal(get_type_name(), $sformatf("txn data_bytes %0d != cfg data_bytes %0d",
                                            t.data_bytes, cfg.data_bytes))
    t.rp         = cfg.rp;
    t.local_side = cfg.local_side;
    it.txn       = t;
    while (is_stale(t.dir == AOU_AXI_RD, t.id)) @(vif.mgr_cb);
    if (t.dir == AOU_AXI_WR) begin
      if (t.data.size() != t.beats() || t.strb.size() != t.beats())
        `uvm_fatal(get_type_name(), $sformatf("write needs %0d data/strb beats: %s",
                                              t.beats(), t.convert2string()))
      fill_user(t);
      wr_tok.get(1);
      wr_os.push_back(it);
      aw_mb.put(it);
      w_mb.put(it);
    end else begin
      t.data  = new[t.beats()];
      t.rresp = new[t.beats()];
      t.ruser = new[t.beats()];
      fill_user(t);
      rd_tok.get(1);
      rd_os.push_back(it);
      ar_mb.put(it);
    end
  endtask

  protected task wait_cycles(int unsigned n);
    repeat (n) @(vif.mgr_cb);
  endtask

  // AWUSER/ARUSER and one WUSER per W beat from cfg.user_pat, unless the
  // sequence fixed them (user_fixed; a write then needs one wuser per beat).
  protected function void fill_user(aou_axi_txn t);
    if (t.user_fixed) begin
      if (t.dir == AOU_AXI_WR && t.wuser.size() != t.beats())
        `uvm_fatal(get_type_name(), $sformatf("user_fixed write needs %0d wuser entries: %s",
                                              t.beats(), t.convert2string()))
      return;
    end
    t.user = cfg.next_user();
    if (t.dir == AOU_AXI_WR) cfg.fill_user(t.wuser, t.beats());
    else t.wuser.delete();
  endfunction

  protected function void idle_outputs();
    vif.mgr_cb.awvalid <= 1'b0;
    vif.mgr_cb.wvalid  <= 1'b0;
    vif.mgr_cb.arvalid <= 1'b0;
    vif.mgr_cb.bready  <= 1'b0;
    vif.mgr_cb.rready  <= 1'b0;
    vif.mgr_cb.awid    <= '0;
    vif.mgr_cb.awaddr  <= '0;
    vif.mgr_cb.awlen   <= '0;
    vif.mgr_cb.awsize  <= '0;
    vif.mgr_cb.awburst <= '0;
    vif.mgr_cb.awlock  <= '0;
    vif.mgr_cb.awcache <= '0;
    vif.mgr_cb.awprot  <= '0;
    vif.mgr_cb.awqos   <= '0;
    vif.mgr_cb.awuser  <= '0;
    vif.mgr_cb.wdata   <= '0;
    vif.mgr_cb.wstrb   <= '0;
    vif.mgr_cb.wlast   <= '0;
    vif.mgr_cb.wuser   <= '0;
    vif.mgr_cb.arid    <= '0;
    vif.mgr_cb.araddr  <= '0;
    vif.mgr_cb.arlen   <= '0;
    vif.mgr_cb.arsize  <= '0;
    vif.mgr_cb.arburst <= '0;
    vif.mgr_cb.arlock  <= '0;
    vif.mgr_cb.arcache <= '0;
    vif.mgr_cb.arprot  <= '0;
    vif.mgr_cb.arqos   <= '0;
    vif.mgr_cb.aruser  <= '0;
    idle_aw();
    idle_w();
    idle_ar();
  endfunction

  // The payload of a channel whose VALID has just gone low (aou_axi_idle).
  protected function void idle_aw();
    if (!idle.on) return;
    vif.mgr_cb.awid    <= 10'(idle.next32());
    vif.mgr_cb.awaddr  <= idle.next64();
    vif.mgr_cb.awlen   <= 8'(idle.next32());
    vif.mgr_cb.awsize  <= 3'(idle.next32());
    vif.mgr_cb.awburst <= 2'(idle.next32());
    vif.mgr_cb.awlock  <= 1'(idle.next32());
    vif.mgr_cb.awcache <= 4'(idle.next32());
    vif.mgr_cb.awprot  <= 3'(idle.next32());
    vif.mgr_cb.awqos   <= 4'(idle.next32());
    vif.mgr_cb.awuser  <= 16'(idle.next32());
  endfunction

  protected function void idle_ar();
    if (!idle.on) return;
    vif.mgr_cb.arid    <= 10'(idle.next32());
    vif.mgr_cb.araddr  <= idle.next64();
    vif.mgr_cb.arlen   <= 8'(idle.next32());
    vif.mgr_cb.arsize  <= 3'(idle.next32());
    vif.mgr_cb.arburst <= 2'(idle.next32());
    vif.mgr_cb.arlock  <= 1'(idle.next32());
    vif.mgr_cb.arcache <= 4'(idle.next32());
    vif.mgr_cb.arprot  <= 3'(idle.next32());
    vif.mgr_cb.arqos   <= 4'(idle.next32());
    vif.mgr_cb.aruser  <= 16'(idle.next32());
  endfunction

  protected function void idle_w();
    if (!idle.on) return;
    vif.mgr_cb.wdata <= idle.next_data() & data_mask;
    vif.mgr_cb.wstrb <= {idle.next64(), idle.next64()} & strb_mask;
    vif.mgr_cb.wlast <= 1'(idle.next32());
    vif.mgr_cb.wuser <= 16'(idle.next32());
  endfunction

  // Every loop polls its mailbox at a clock edge, so a drive always lands right
  // after an edge and the next edge samples the handshake.
  protected task aw_loop();
    aou_axi_mgr_item it;
    int unsigned d;
    forever begin
      while (aw_mb.try_peek(it) == 0 || (hold_new && !it.w_started)) @(vif.mgr_cb);
      void'(aw_mb.try_get(it));
      it.addr_started = 1'b1;
      d = cfg.timing.aw_valid.next();
      if (d > 0) begin
        vif.mgr_cb.awvalid <= 1'b0;
        wait_cycles(d);
      end
      vif.mgr_cb.awid    <= it.txn.id;
      vif.mgr_cb.awaddr  <= it.txn.addr;
      vif.mgr_cb.awlen   <= it.txn.len;
      vif.mgr_cb.awsize  <= it.txn.size;
      vif.mgr_cb.awburst <= it.txn.burst;
      vif.mgr_cb.awlock  <= it.txn.lock;
      vif.mgr_cb.awcache <= it.txn.cache;
      vif.mgr_cb.awprot  <= it.txn.prot;
      vif.mgr_cb.awqos   <= it.txn.qos;
      vif.mgr_cb.awuser  <= it.txn.user;
      vif.mgr_cb.awvalid <= 1'b1;
      it.txn.t_valid = $time;
      do @(vif.mgr_cb); while (vif.mgr_cb.awready !== 1'b1);
      it.txn.t_addr = $time;
      it.addr_done  = 1'b1;
      n_aw_hs++;
      vif.mgr_cb.awvalid <= 1'b0;
      idle_aw();
    end
  endtask

  // The AW-ahead hold of a write burst: once its AW is accepted, wait for
  // timing.aw_ahead (or +aw_ahead) more AW handshakes, or for
  // timing.aw_ahead_wait cycles with none. The wait for its own AW is bounded
  // by aw_ahead_wait too, after which W goes without it: a manager must not
  // wait for AWREADY before asserting WVALID, and a subordinate may wait for
  // WVALID before asserting AWREADY (AXI4 A3.3.1).
  protected task aw_ahead_hold(aou_axi_mgr_item it);
    int unsigned want;
    int unsigned seen;
    int unsigned quiet = 0;
    int unsigned depth = (aw_ahead_fixed >= 0) ? aw_ahead_fixed : cfg.timing.aw_ahead;
    if (depth == 0) return;
    while (!it.addr_done && quiet < cfg.timing.aw_ahead_wait) begin
      @(vif.mgr_cb);
      quiet++;
    end
    if (!it.addr_done) return;
    quiet = 0;
    want = n_aw_hs + depth;
    seen = n_aw_hs;
    while (n_aw_hs < want && quiet < cfg.timing.aw_ahead_wait && !hold_new) begin
      @(vif.mgr_cb);
      if (n_aw_hs != seen) begin
        seen = n_aw_hs;
        quiet = 0;
      end else quiet++;
    end
  endtask

  protected task ar_loop();
    aou_axi_mgr_item it;
    int unsigned d;
    forever begin
      while (hold_new || ar_mb.try_get(it) == 0) @(vif.mgr_cb);
      it.addr_started = 1'b1;
      d = cfg.timing.ar_valid.next();
      if (d > 0) begin
        vif.mgr_cb.arvalid <= 1'b0;
        wait_cycles(d);
      end
      vif.mgr_cb.arid    <= it.txn.id;
      vif.mgr_cb.araddr  <= it.txn.addr;
      vif.mgr_cb.arlen   <= it.txn.len;
      vif.mgr_cb.arsize  <= it.txn.size;
      vif.mgr_cb.arburst <= it.txn.burst;
      vif.mgr_cb.arlock  <= it.txn.lock;
      vif.mgr_cb.arcache <= it.txn.cache;
      vif.mgr_cb.arprot  <= it.txn.prot;
      vif.mgr_cb.arqos   <= it.txn.qos;
      vif.mgr_cb.aruser  <= it.txn.user;
      vif.mgr_cb.arvalid <= 1'b1;
      it.txn.t_valid = $time;
      do @(vif.mgr_cb); while (vif.mgr_cb.arready !== 1'b1);
      it.txn.t_addr = $time;
      it.addr_done  = 1'b1;
      vif.mgr_cb.arvalid <= 1'b0;
      idle_ar();
    end
  endtask

  protected task w_loop();
    aou_axi_mgr_item it;
    int unsigned d;
    forever begin
      while (w_mb.try_peek(it) == 0 || (hold_new && !it.addr_started)) @(vif.mgr_cb);
      void'(w_mb.try_get(it));
      it.w_started = 1'b1;
      if (!cfg.w_before_aw_en) while (!it.addr_done) @(vif.mgr_cb);
      aw_ahead_hold(it);
      for (int unsigned i = 0; i < it.txn.beats(); i++) begin
        d = cfg.timing.w_valid.next();
        if (d > 0) begin
          vif.mgr_cb.wvalid <= 1'b0;
          idle_w();
          wait_cycles(d);
        end
        vif.mgr_cb.wdata  <= it.txn.data[i] & data_mask;
        vif.mgr_cb.wstrb  <= it.txn.strb[i] & strb_mask;
        vif.mgr_cb.wlast  <= (i == it.txn.beats() - 1);
        vif.mgr_cb.wuser  <= it.txn.wuser[i];
        vif.mgr_cb.wvalid <= 1'b1;
        do @(vif.mgr_cb); while (vif.mgr_cb.wready !== 1'b1);
      end
      it.txn.t_wlast = $time;
      it.w_done = 1'b1;
      vif.mgr_cb.wvalid <= 1'b0;
      idle_w();
    end
  endtask

  protected task b_loop();
    bit rdy;
    int unsigned cnt = 0;
    forever begin
      rdy = (cnt == 0) && !fill_hold(1'b0) && !hold_b;
      vif.mgr_cb.bready <= rdy;
      @(vif.mgr_cb);
      if (stale_held != 0 && $time > stale_until) release_held_all();
      if (rdy && vif.mgr_cb.bvalid === 1'b1) begin
        complete_b(vif.mgr_cb.bid, vif.mgr_cb.bresp, vif.mgr_cb.buser);
        cnt = cfg.timing.b_ready.next();
        if (fh_gap[0] > 0) fh_gap[0]--;
      end else if (cnt > 0) begin
        cnt--;
      end
    end
  endtask

  protected task r_loop();
    bit rdy;
    int unsigned cnt = 0;
    forever begin
      rdy = (cnt == 0) && !hold_rready && !fill_hold(1'b1);
      vif.mgr_cb.rready <= rdy;
      @(vif.mgr_cb);
      if (rdy && vif.mgr_cb.rvalid === 1'b1) begin
        complete_r(vif.mgr_cb.rid, vif.mgr_cb.rdata, vif.mgr_cb.rresp, vif.mgr_cb.rlast,
                   vif.mgr_cb.ruser);
        cnt = cfg.timing.r_ready.next();
        if (fh_gap[1] > 0) fh_gap[1]--;
      end else if (cnt > 0) begin
        cnt--;
      end
    end
  endtask

  // One cycle of the response hold of the B (rd = 0) or R channel: 1 while its
  // ready must stay low. The hold ends once the requests handed over reach the
  // outstanding limit, or stop growing for timing.fill_hold_idle cycles, and it has
  // lasted its minimum; the next one starts after fh_gap more responses.
  protected function bit fill_hold(bit rd);
    int unsigned n = 0;
    int unsigned lim = rd ? cfg.max_rd_outstanding : cfg.max_wr_outstanding;
    if (!(rd ? cfg.timing.r_fill_hold : cfg.timing.b_fill_hold) || fh_gap[rd] > 0) return 1'b0;
    if (rd) foreach (rd_os[k]) n += rd_os[k].addr_done;
    else    foreach (wr_os[k]) n += wr_os[k].addr_done && wr_os[k].w_done;
    if (!fh_on[rd]) begin
      fh_on[rd]   = 1'b1;
      fh_cyc[rd]  = 0;
      fh_idle[rd] = 0;
      fh_seen[rd] = n;
      fh_min[rd]  = ($urandom_range(7) == 0) ? cfg.timing.fill_hold_long : 0;
    end
    fh_cyc[rd]++;
    if (n != fh_seen[rd]) begin
      fh_seen[rd] = n;
      fh_idle[rd] = 0;
    end else begin
      fh_idle[rd]++;
    end
    if ((n >= lim || fh_idle[rd] >= cfg.timing.fill_hold_idle) && fh_cyc[rd] >= fh_min[rd]) begin
      fh_on[rd]  = 1'b0;
      fh_gap[rd] = $urandom_range(2 * lim, 1);
      return 1'b0;
    end
    return 1'b1;
  endfunction

  // Responses go to the oldest outstanding request with the same ID; protocol
  // violations are the monitor's to report.
  protected function void complete_b(bit [9:0] id, bit [1:0] resp, bit [15:0] buser);
    aou_axi_txn t;
    if (is_stale(1'b0, id)) begin
      drop_stale(1'b0, id);
      `uvm_info(get_type_name(), $sformatf(
          "B ID %0h for a write ended without a reset; dropped", id), UVM_MEDIUM)
      return;
    end
    foreach (wr_os[k]) begin
      if (wr_os[k].txn.id == id && wr_os[k].addr_done && wr_os[k].w_done) begin
        t        = wr_os[k].txn;
        t.bresp  = resp;
        t.buser  = buser;
        t.t_done = $time;
        wr_os.delete(k);
        wr_tok.put(1);
        seq_item_port.put_response(t);
        return;
      end
    end
    if (owes(1'b0, id)) begin
      drop_stale(1'b0, id);
      return;
    end
    `AOU_UJ_ERROR(cfg.uj_path, cfg.rp, $sformatf("B ID %0h matches no outstanding write", id))
  endfunction

  protected function void complete_r(bit [9:0] id, bit [1023:0] d, bit [1:0] resp, bit last,
                                     bit [15:0] ruser);
    aou_axi_txn t;
    if (is_stale(1'b1, id)) begin
      if (last) drop_stale(1'b1, id);
      `uvm_info(get_type_name(), $sformatf(
          "R ID %0h for a read ended without a reset; dropped", id), UVM_MEDIUM)
      return;
    end
    foreach (rd_os[k]) begin
      if (rd_os[k].txn.id == id && rd_os[k].addr_done) begin
        t = rd_os[k].txn;
        t.data[rd_os[k].beats_rcvd]  = d & data_mask;
        t.rresp[rd_os[k].beats_rcvd] = resp;
        t.ruser[rd_os[k].beats_rcvd] = ruser;
        rd_os[k].beats_rcvd++;
        if (last || rd_os[k].beats_rcvd == t.beats()) begin
          t.t_done = $time;
          rd_os.delete(k);
          rd_tok.put(1);
          seq_item_port.put_response(t);
        end
        return;
      end
    end
    if (owes(1'b1, id)) begin
      if (last) drop_stale(1'b1, id);
      return;
    end
    `AOU_UJ_ERROR(cfg.uj_path, cfg.rp, $sformatf("R ID %0h matches no outstanding read", id))
  endfunction
endclass
