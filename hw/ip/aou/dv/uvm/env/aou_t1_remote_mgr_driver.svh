// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The remote die's AXI manager on one plane, its bus cfg.data_bytes wide:
// takes aou_axi_txn from an aou_axi_sequencer (so the L4b sequences run
// unchanged), sends WriteReq +
// WriteData/WriteDataFull or ReadReq through L3, and completes each
// transaction from the DUT's WriteResp/ReadData (rsp_write(), fed by
// aou_t1_remote_mgr). item_done() returns once the messages are queued; the
// completed transaction goes back through put_response() and out on ap.
// AXI USER (FLEX = USER[15:0], AoU v0.8 Basic Profile): the transaction's
// AWUSER/ARUSER and one WUSER per W beat come from cfg.user_pat like a local
// manager's (unless user_fixed) and go out as the FLEX of the WriteReq/ReadReq
// and WriteData messages; a WriteData beat that merges several W beats
// (AOU_RWREQ_UPSIZE) carries the first one's WUSER, and the transaction keeps
// that link view in link_size/link_len/link_wuser for aou_t1_attr_chk, which
// checks the DUT's M port presents them.
// While a test has given up on this plane until the next core reset
// (aou_unjudged, path cfg.uj_path; its transactions aborted with
// abort_traffic() first), the response rules (T1-RM01 to T1-RM04) are only
// logged. Responses to the aborted transactions are dropped as owed either
// way.
typedef class aou_t1_xfer_cov;

class aou_t1_remote_mgr_driver extends uvm_driver #(aou_axi_txn);
  `uvm_component_utils(aou_t1_remote_mgr_driver)

  aou_axi_cfg  cfg;
  aou_l3_agent l3;
  aou_t1_xfer_cov cov;
  bit [1:0]    wire_rp = 2'd0; // RP field of our requests: the DUT's plane
  int unsigned full_pct = 30;  // WriteDataFull when every lane is strobed
  // How our writes go on the link. A writer may raise the WriteReq size above
  // AWSIZE, and WriteData may use any DLENGTH of at least max(the WriteReq
  // size, 256 bits): DLENGTH is self-describing. All three modes are legal.
  // The env takes the mode from the seed's draw (aou_t1_env_cfg::draw_wreq()).
  // AOU_RWREQ_AWSIZE: the WriteReq keeps AWSIZE and WriteData is
  //   packed at it, the minimal legal choice.
  // AOU_RWREQ_UPSIZE: a narrow write that is modifiable (AxCACHE[1]) and not
  //   exclusive goes as a WriteReq of our bus size, its length recomputed and
  //   its strobes sparse. A non-modifiable one keeps its size (AXI4 A4.4).
  // AOU_RWREQ_DUT_LIKE: the WriteReq keeps AWSIZE and WriteData is at our bus
  //   width, as this DUT sends; legal, and it exercises a receiver's downsizers.
  aou_t1_rwreq_e wreq_mode = AOU_RWREQ_AWSIZE;
  // Cycles between the WriteData messages of a write (0: queued at once). A
  // directed test sets it to model a remote writer whose data trickles in; the
  // driver then takes the next transaction only once the write's data is sent.
  int unsigned   wdata_gap = 0;
  uvm_analysis_port #(aou_axi_txn) ap;      // each transaction once complete
  uvm_analysis_port #(aou_axi_txn) req_ap;  // each transaction as its request is sent

  int unsigned n_wr;
  int unsigned n_rd;
  int unsigned n_aborted;
  protected int unsigned n_chk[1:4];  // evaluations of T1-RM01 to T1-RM04, for the rule ledger

  protected aou_axi_txn  wr_q[bit [9:0]][$];
  protected aou_axi_txn  rd_q[bit [9:0]][$];
  protected int unsigned rd_beat[bit [9:0]][$];
  // Responses still owed for transactions abort_traffic() aborted (a reset
  // clears them; see aou_axi_mgr_driver: within stale_window the next
  // response on such an ID is the stale one, and new requests on that ID wait
  // for it).
  time                   stale_window = 10us;
  aou_axi_vif_t          clk_vif;   // any interface on the core clock, for waiting
  protected int unsigned stale_b[bit [9:0]];
  protected int unsigned stale_r[bit [9:0]];
  protected time         stale_until;
  protected int unsigned n_wr_os;
  protected int unsigned n_rd_os;
  protected int unsigned n_owed;
  protected uvm_event    done_ev;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
    req_ap = new("req_ap", this);
    done_ev = new("done_ev");
  endfunction

  // Transactions awaiting a response, including those abort_traffic() ended
  // whose response the DUT still owes (n_owed).
  function int unsigned outstanding();
    return n_wr_os + n_rd_os + n_owed;
  endfunction

  static function bit [1:0] dl_of(int unsigned bytes);
    if (bytes <= 32) return AOU_DL_256;
    if (bytes == 64) return AOU_DL_512;
    return AOU_DL_1024;
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      seq_item_port.get_next_item(req);
      accept(req);
      seq_item_port.item_done();
    end
  endtask

  protected task accept(aou_axi_txn t);
    if (t.data_bytes != cfg.data_bytes)
      `uvm_fatal(get_type_name(), $sformatf("txn data_bytes %0d != cfg data_bytes %0d",
                                            t.data_bytes, cfg.data_bytes))
    t.rp = cfg.rp;
    t.local_side = 1'b0;
    fill_user(t);
    while (is_stale(t.dir == AOU_AXI_RD, t.id)) @(clk_vif.mon_cb);
    t.t_addr = $time;
    req_ap.write(t);
    if (t.dir == AOU_AXI_WR) begin
      while (n_wr_os >= cfg.max_wr_outstanding) done_ev.wait_trigger();
      wr_q[t.id].push_back(t);
      n_wr_os++;
      send_write(t);
    end else begin
      while (n_rd_os >= cfg.max_rd_outstanding) done_ev.wait_trigger();
      t.data = new[t.beats()];
      t.rresp = new[t.beats()];
      t.ruser = new[t.beats()];
      send_read(t);
      rd_q[t.id].push_back(t);
      rd_beat[t.id].push_back(0);
      n_rd_os++;
    end
  endtask

  // AWUSER/ARUSER and one WUSER per W beat from cfg.user_pat, unless the
  // sequence fixed them (as aou_axi_mgr_driver does).
  protected function void fill_user(aou_axi_txn t);
    t.link_wuser.delete();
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

  protected function void fill_req(aou_msg_req m, aou_axi_txn t);
    m.rp = wire_rp;
    m.flex = t.user;
    m.flex_fixed = 1'b1;
    m.id = t.id;
    m.addr = t.addr;
    m.len = t.len;
    m.size = t.size;
    m.lock = t.lock;
    m.cache = t.cache;
    m.prot = t.prot;
    m.qos = t.qos;
  endfunction

  protected task send_write(aou_axi_txn t);
    aou_msg_wreq wq = aou_msg_wreq::type_id::create("wreq");
    int unsigned mb = (t.beat_bytes() < 32) ? 32 : t.beat_bytes();
    bit [127:0] all;
    int unsigned epoch;
    if (wreq_mode == AOU_RWREQ_DUT_LIKE) mb = cfg.data_bytes;
    if (wreq_mode == AOU_RWREQ_UPSIZE && !t.lock && t.cache[1] &&
        t.beat_bytes() < cfg.data_bytes) begin
      send_write_upsized(t);
      return;
    end
    if (cov != null) cov.sample_rwlen(t.size, t.size, mb);
    all = {128{1'b1}} >> (128 - mb);
    fill_req(wq, t);
    // The link model's reset generation: a core reset during a WriteData gap
    // drops the WriteReq with the link's queues, and WriteData sent after it
    // would join the next write on this RP (AoU WriteData carries no ID). An
    // abort without a reset leaves the WriteReq with the DUT, which still
    // waits for its data, so that case keeps sending.
    epoch = l3.resp_epoch;
    l3.send(wq);
    for (int unsigned i = 0; i < t.beats(); i++) begin
      aou_msg_wdata wd = aou_msg_wdata::type_id::create("wdata");
      wd.rp = wire_rp;
      wd.dlength = dl_of(mb);
      wd.flex = (i < t.wuser.size()) ? t.wuser[i] : 16'h0;  // one WriteData per W beat
      wd.flex_fixed = 1'b1;
      if (mb == cfg.data_bytes) begin
        wd.data = t.data[i];
        wd.strb = t.strb[i] & all;
      end else begin
        // Move the active lanes from our bus to the narrower message's lanes.
        wd.data = '0;
        wd.strb = '0;
        for (int unsigned l = t.lane_lo(i); l <= t.lane_hi(i); l++) begin
          int unsigned m = int'((t.beat_base(i) + 64'(l)) % 64'(mb));
          wd.data[8*m +: 8] = t.data[i][8*l +: 8];
          wd.strb[m] = t.strb[i][l];
        end
      end
      if (wd.strb == all && $urandom_range(99) < full_pct) wd.set_full(1'b1);
      if (wdata_gap != 0 && i != 0) begin
        repeat (wdata_gap) @(clk_vif.mon_cb);
        if (l3.resp_epoch != epoch) return;
      end
      l3.send(wd);
    end
  endtask

  // t as a WriteReq of our bus size: the same bytes, in beats of the bus from
  // t's (possibly unaligned) start to its end, strobes on t's bytes only. A
  // WriteData beat carries the WUSER of the first W beat it holds.
  protected function void send_write_upsized(aou_axi_txn t);
    aou_msg_wreq wq = aou_msg_wreq::type_id::create("wreq");
    bit [7:0] b[bit [63:0]];
    int unsigned bb = cfg.data_bytes;
    bit [63:0] base = t.addr & ~(64'(bb) - 64'd1);
    bit [63:0] stop = (t.addr & ~(64'(t.beat_bytes()) - 64'd1)) +
                      64'(t.beat_bytes()) * (64'(t.len) + 64'd1);
    int unsigned nbeats = int'((stop - base + 64'(bb) - 64'd1) / 64'(bb));
    bit [127:0] all = {128{1'b1}} >> (128 - bb);
    t.to_bytes(b);
    fill_req(wq, t);
    if (cov != null) cov.sample_rwlen(t.size, 3'($clog2(bb)), bb);
    wq.size = 3'($clog2(bb));
    wq.len = 8'(nbeats - 1);
    t.link_size = wq.size;
    t.link_len = wq.len;
    t.link_wuser = new[nbeats];
    l3.send(wq);
    for (int unsigned i = 0; i < nbeats; i++) begin
      aou_msg_wdata wd = aou_msg_wdata::type_id::create("wdata");
      // The first W beat in this WriteData beat: the one holding its first
      // byte that belongs to t (t.addr for beat 0, the beat's base after).
      int k = t.beat_index_of((i == 0) ? t.addr : base + 64'(i) * 64'(bb));
      wd.rp = wire_rp;
      wd.dlength = dl_of(bb);
      wd.flex = (k >= 0 && k < t.wuser.size()) ? t.wuser[k] : 16'h0;
      wd.flex_fixed = 1'b1;
      t.link_wuser[i] = wd.flex;
      wd.data = '0;
      wd.strb = '0;
      for (int unsigned l = 0; l < bb; l++) begin
        bit [63:0] a = base + 64'(i * bb + l);
        if (b.exists(a)) begin
          wd.data[8*l +: 8] = b[a];
          wd.strb[l] = 1'b1;
        end
      end
      if (wd.strb == all && $urandom_range(99) < full_pct) wd.set_full(1'b1);
      l3.send(wd);
    end
  endfunction

  protected function void send_read(aou_axi_txn t);
    aou_msg_rreq rq = aou_msg_rreq::type_id::create("rreq");
    fill_req(rq, t);
    l3.send(rq);
  endfunction

  protected function void complete(aou_axi_txn t);
    t.t_done = $time;
    done_ev.trigger();
    ap.write(t);
    seq_item_port.put_response(t);
  endfunction

  // Counts an evaluation of response rule r (1 to 4), except while this plane is not judged.
  protected function void judged(int unsigned r);
    if (!aou_unjudged::off(cfg.uj_path, cfg.rp)) n_chk[r]++;
  endfunction

  // A DUT response on this plane.
  function void rsp_write(aou_msg m);
    aou_msg_wresp b;
    aou_msg_rdata d;
    if ($cast(b, m)) begin
      aou_axi_txn t;
      if (is_stale(1'b0, b.id)) begin
        drop_stale(1'b0, b.id);
        return;
      end
      judged(1);
      if (!wr_q.exists(b.id) || wr_q[b.id].size() == 0) begin
        if (owes(1'b0, b.id)) begin
          drop_stale(1'b0, b.id);
          return;
        end
        `AOU_UJ_RULE_ERROR("T1-RM01", cfg.uj_path, cfg.rp, $sformatf(
            "T1-RM01: WriteResp with no write outstanding: %s", m.convert2string()))
        return;
      end
      t = wr_q[b.id].pop_front();
      t.bresp = b.resp;
      t.buser = b.flex;  // FLEX = BUSER[15:0] (AoU v0.8 Basic Profile)
      n_wr_os--;
      n_wr++;
      complete(t);
    end else if ($cast(d, m)) begin
      aou_axi_txn t;
      int unsigned i;
      int unsigned bus = aou_dl_bits(d.dlength) / 8;
      if (is_stale(1'b1, d.id)) begin
        if (d.last) drop_stale(1'b1, d.id);
        return;
      end
      judged(2);
      if (!rd_q.exists(d.id) || rd_q[d.id].size() == 0) begin
        if (owes(1'b1, d.id)) begin
          if (d.last) drop_stale(1'b1, d.id);
          return;
        end
        `AOU_UJ_RULE_ERROR("T1-RM02", cfg.uj_path, cfg.rp, $sformatf(
            "T1-RM02: ReadData with no read outstanding: %s", m.convert2string()))
        return;
      end
      t = rd_q[d.id][0];
      i = rd_beat[d.id][0];
      judged(3);
      if (i >= t.beats()) begin
        `AOU_UJ_RULE_ERROR("T1-RM03", cfg.uj_path, cfg.rp, $sformatf(
            "T1-RM03: ReadData beat %0d of a %0d-beat read: %s", i, t.beats(),
            t.convert2string()))
        return;
      end
      // Move each active lane from the DLENGTH-wide message to our bus lanes.
      t.data[i] = '0;
      for (int unsigned l = t.lane_lo(i); l <= t.lane_hi(i); l++) begin
        bit [63:0] a = t.beat_base(i) + 64'(l);
        t.data[i][8*l +: 8] = d.data[8*int'(a % 64'(bus)) +: 8];
      end
      t.rresp[i] = d.resp;
      t.ruser[i] = d.flex;  // FLEX = RUSER[15:0] (AoU v0.8 Basic Profile)
      rd_beat[d.id][0] = i + 1;
      judged(4);
      if (d.last != (i + 1 == t.beats()))
        `AOU_UJ_RULE_ERROR("T1-RM04", cfg.uj_path, cfg.rp, $sformatf(
            "T1-RM04: RLAST=%0d on beat %0d of %0d: %s", d.last, i, t.beats(),
            t.convert2string()))
      if (d.last || i + 1 == t.beats()) begin
        void'(rd_q[d.id].pop_front());
        void'(rd_beat[d.id].pop_front());
        n_rd_os--;
        n_rd++;
        complete(t);
      end
    end
  endfunction

  // Reset contract: in-flight transactions end with aborted = 1 (returned to
  // their sequences and appended to `aborted` for the scoreboard); without a
  // reset, responses the DUT still sends for them are dropped.
  // bus_reset = 0 (abort_traffic(): no reset, the link stays up): the DUT
  // still answers the aborted transactions, so outstanding() counts them
  // until it has. A reset takes the link down, and nothing is owed after it:
  // it also clears the responses owed to transactions aborted earlier without
  // a reset, so traffic after it is judged in full.
  function void reset_flush(ref aou_axi_txn aborted[$], input bit bus_reset = 1'b1);
    n_owed = bus_reset ? 0 : n_owed + n_wr_os + n_rd_os;
    foreach (wr_q[id]) begin
      foreach (wr_q[id][k]) begin
        stale_b[id] = stale_b.exists(id) ? stale_b[id] + 1 : 1;
        abort(wr_q[id][k], aborted);
      end
    end
    foreach (rd_q[id]) begin
      foreach (rd_q[id][k]) begin
        stale_r[id] = stale_r.exists(id) ? stale_r[id] + 1 : 1;
        abort(rd_q[id][k], aborted);
      end
    end
    if (bus_reset) begin
      stale_b.delete();
      stale_r.delete();
    end
    wr_q.delete();
    rd_q.delete();
    rd_beat.delete();
    n_wr_os = 0;
    n_rd_os = 0;
    stale_until = $time + stale_window;
    done_ev.trigger();
  endfunction

  // Within stale_window a response on an ID with a stale count is taken as
  // the stale one; after it, a stale count only absorbs a response nothing
  // else matches (a late answer to an aborted request).
  protected function bit is_stale(bit rd, bit [9:0] id);
    return $time <= stale_until && owes(rd, id);
  endfunction

  protected function bit owes(bit rd, bit [9:0] id);
    if (rd) return stale_r.exists(id) && stale_r[id] > 0;
    return stale_b.exists(id) && stale_b[id] > 0;
  endfunction

  // The response to an aborted transaction on id has come.
  protected function void drop_stale(bit rd, bit [9:0] id);
    if (rd) stale_r[id]--;
    else stale_b[id]--;
    if (n_owed != 0) n_owed--;
  endfunction

  protected function void abort(aou_axi_txn t, ref aou_axi_txn aborted[$]);
    t.aborted = 1'b1;
    t.t_done = $time;
    n_aborted++;
    aborted.push_back(t);
    seq_item_port.put_response(t);
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    // Responses still owed to aborted transactions are the test's T1-T01.
    aou_rule_log::check("T1-RM05", get_type_name());
    if (n_wr_os + n_rd_os != 0) begin
      aou_rule_log::fire("T1-RM05", get_type_name());
      `uvm_error(get_type_name(), $sformatf("T1-RM05: %0d writes and %0d reads outstanding at end",
                                            n_wr_os, n_rd_os))
    end
  endfunction

  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    foreach (n_chk[r]) aou_rule_log::check($sformatf("T1-RM%02d", r), get_type_name(), n_chk[r]);
  endfunction
endclass
