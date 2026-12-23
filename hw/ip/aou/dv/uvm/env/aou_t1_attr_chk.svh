// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// aou_t1_attr_chk: a requester transaction waiting for its far pieces, with
// those taken so far.
class aou_t1_attr_wait;
  aou_axi_txn n;
  aou_axi_txn got[$];
  longint unsigned have;   // sum of the pieces' spans (non-INCR coverage)
endclass

// AXI request attributes and exclusive responses across the link, and FLEX,
// in every T1 test (cfg.attr_chk_en). WriteReq and ReadReq carry AxLOCK,
// AxCACHE, AxPROT and AxQOS (AoU 5.3; Basic Profile Table 31), responses carry
// EXOKAY, and FLEX is USER[15:0] (5.2 / 11.1): the DUT takes AWUSER, ARUSER
// and WUSER on its S port and BUSER and RUSER on its M port (16 bits each)
// and sends them as the FLEX of WriteReq, ReadReq, WriteData, WriteResp and
// ReadData (DP-R08); it presents the FLEX of each message it receives as the
// USER of the AXI transfer it makes of it: AWUSER, ARUSER and WUSER on its M
// port, BUSER and RUSER on its S port (DP-R12).
//
// A request seen at the far side (the remote model for local requests, the M
// port for remote ones) is matched to the requester's transaction by RP,
// direction, ID and address: its start lies inside that transaction's bytes,
// and same-ID pieces are taken in far-side order until it has all of them.
// Both sides see same-ID requests in the order the requester issued them (AXI4
// A5.3, A6.3), so requests that share bytes are told apart by that order and by
// the number of pieces the older one has (has_all()), never by address alone.
// RPs are compared as the DUT's local RPs: a request on the wire carries the
// receiver's RP, so the remote model's view (its plane, the wire RP of DUT
// requests) maps back through the remote die's DEST_RP map
// (l3_cfg.dest_rp, the inverse of the DUT's).
// Whichever side completes first waits for the other: normally the far side,
// but a write answered early completes at the S port first, possibly before
// any or all of its far pieces (the remote die may split it). Such a write
// waits with the pieces it has; each piece that arrives goes to the oldest
// waiting same-ID write whose bytes hold its start, and the write is checked
// once it has them all. A later same-ID write never takes a piece an
// older waiting one still holds the address of. A requester transaction that
// has no far piece at all (reset, a response the DUT made up) is only counted;
// other checkers own those. While it waits, it takes the first piece of a later
// same-ID request that starts inside its bytes, since nothing at the ports tells
// the two apart: the checks then compare the wrong pair, or a request is left at
// the end of the test.
// A far request left without its requester, or a requester covered only in part,
// at the end of the test means either that the DUT sent something else or that the
// pairing here went wrong, which would hide what DP-R05 to DP-R12 judge, so it is
// an error (DP-R05, DP-R06), but not while a path is given up (aou_unjudged).
// A reset drops both queues (reset_flush()). The remote die is not reset with
// the DUT, so its subordinate may finish a request the DUT sent before the
// reset only afterwards; aou_remote_axi_model marks such an execution as
// ended by the reset and it is dropped here, counted. Queued, it would be the
// oldest piece of its RP, direction and ID, and a request the S port issues
// after the reset would take it if it holds its start address. As a check on
// the bench itself, an unmarked execution of a request the remote die took
// before the last reset is an error.
// DP-R05: the remote die decodes the AxLOCK/AxCACHE/AxPROT/AxQOS the S port got.
// DP-R06: the M port presents the AxLOCK/AxCACHE/AxPROT/AxQOS the remote die sent.
// DP-R07: an exclusive transaction's BRESP/RRESP at the requester is the far
//   subordinate's (EXOKAY or OKAY; AXI4 A7.2: only the subordinate's monitor
//   can decide). A requester beat that several far beats supplied carries the
//   worst of their responses, and EXOKAY only when all of them are EXOKAY
//   (aou_axi_merge_resp()). An exclusive is never split (aou_t1_mshape_chk).
// DP-R08: FLEX in each AXI message the DUT sends equals the AXI USER value
//   the DUT's AXI port received: WriteReq = AWUSER, ReadReq = ARUSER,
//   WriteData(Full) = the WUSER of its W beat, WriteResp = BUSER (of the
//   first sub-burst's B when the DUT's burst splitter merged several),
//   ReadData = RUSER of the R beat (of the transaction's first R beat when
//   the DUT's downsizer merged several local beats into one). Checked on the
//   matched pair: the far side of a local request carries the FLEX of the
//   DUT's WriteReq/ReadReq (user) and WriteData beats (wuser[], message
//   order; aou_t1_l4a_adapter); a remote request's near side carries the FLEX
//   of the DUT's WriteResp (buser) and ReadData beats (ruser[];
//   aou_t1_remote_mgr_driver), its far pieces the BUSER/RUSER the M port
//   returned. Responses the DUT makes up match nothing and are not checked.
// DP-R09: the size of each WriteReq the DUT sends is at least the AWSIZE of
//   the S-port write it came from (a writer may raise the size, never lower it),
//   matched by RP, ID and address as above: one WriteReq per write, in order.
// DP-R12: the USER the DUT's AXI port presents for a received message is that
//   message's FLEX: every M-port sub-burst of a remote WriteReq/ReadReq carries
//   its FLEX as AWUSER/ARUSER; each M-port W beat carries as WUSER the FLEX of
//   the first WriteData beat whose bytes it holds (one to one at equal width,
//   repeated on every narrow beat the DUT's downsizer makes of a wide
//   WriteData beat, the first merged beat's when the write aggregator joins several;
//   AOU_AXI_DOWN/AOU_AGGREGATOR); the S-port B of a local write carries the
//   remote WriteResp's FLEX as BUSER, unless the DUT answered it early (then 0,
//   AOU_EARLY_BRESP_CTRL_AWCACHE: EARLY_BRESP_EN set on the RP, bufferable or
//   EARLY_ALWAYS_EN, not exclusive; the setting that applied to the write,
//   either one while a change of it may or may not apply yet, from
//   aou_early_bresp_chk::may_be_early()); each S-port R beat carries its ReadData
//   beat's FLEX as RUSER. The remote die's values come from the remote
//   manager's AXI USER (aou_t1_remote_mgr_driver, which keeps the link view of
//   a write it repacked in link_size/link_len/link_wuser) and the remote
//   subordinate's BUSER/RUSER (aou_remote_axi_model, merged by
//   aou_t1_l4a_adapter: the first sub-burst's BUSER, the RUSER of the native
//   beat holding each ReadData beat's first byte). An OKAY B whose BUSER is 0,
//   on a write that may have been answered early, is not compared (it may or
//   may not have been the DUT's own). An error B is always the remote die's
//   own (an early B is always OKAY, MAS 3.7), so its BUSER is compared.
typedef class aou_early_bresp_chk;
typedef class aou_t1_mshape_chk;

class aou_t1_attr_chk extends uvm_component;
  `uvm_component_utils(aou_t1_attr_chk)

  uvm_tlm_analysis_fifo #(aou_axi_txn) loc_fifo;   // S-port managers (near, L2R)
  uvm_tlm_analysis_fifo #(aou_axi_txn) far_fifo;   // remote model executions (far, L2R)
  uvm_tlm_analysis_fifo #(aou_axi_txn) rmt_fifo;   // remote managers (near, R2L)
  uvm_tlm_analysis_fifo #(aou_axi_txn) sub_fifo;   // M-port subordinates (far, R2L)
  uvm_tlm_analysis_fifo #(aou_msg)     dut_fifo;   // DUT -> remote die

  aou_t1_xfer_cov      cov;
  aou_l3_cfg           l3_cfg;   // dest_rp: the remote die's plane -> the DUT's RP
  aou_early_bresp_chk  early;    // the early setting each write had; null: never early
  aou_t1_rp_map_chk    rp_map;   // a DUT request's port and own ID; null: the RP and ID it carries
  aou_t1_mshape_chk    mshape;   // M-port bursts of a remote request; null: byte cover only

  protected aou_axi_txn far_q[2][string][$];    // [path 0 L2R, 1 R2L][rp/dir/id]
  protected aou_t1_attr_wait near_q[2][string][$];   // completed, not yet covered
  int unsigned n_match[2];
  int unsigned n_excl_cmp[2];
  int unsigned n_flex_chk;      // DP-R08: FLEX values of DUT messages
  int unsigned n_rx_flex_chk;   // DP-R12: USER values the DUT presented
  int unsigned n_wsize_chk;
  int unsigned n_far_ended[2];  // far requests a reset ended: dropped
  protected time t_flush;       // the last reset_flush()
  protected aou_axi_txn wire_w;  // scratch: a repacked write's link geometry

  protected aou_msg_wreq wreq_q[string][$];   // DUT WriteReqs not yet matched
  protected aou_axi_txn  aw_q[string][$];     // S-port writes not yet matched

  function new(string name, uvm_component parent);
    super.new(name, parent);
    loc_fifo = new("loc_fifo", this);
    far_fifo = new("far_fifo", this);
    rmt_fifo = new("rmt_fifo", this);
    sub_fifo = new("sub_fifo", this);
    dut_fifo = new("dut_fifo", this);
  endfunction

  // The DUT's local RP for remote plane / wire RP x.
  function int local_rp(int x);
    if (l3_cfg == null || x < 0 || x > 3) return x;
    return int'(l3_cfg.dest_rp[x]);
  endfunction

  // t's key; remote-side txns (L2R far: wire RP; R2L near: remote plane) map
  // back to the DUT's RP. A DUT request (l2r_far) maps to the S port it came
  // from and that port's own ID, which differ from its lane and wire ID on a
  // route the asymmetric RP mapping merges (MAS 3.10.5).
  function string key(aou_axi_txn t, bit remote_side, bit l2r_far = 1'b0);
    int x;
    if (l2r_far && rp_map != null) begin
      x = rp_map.req_port(t.rp, t.id);
      if (x >= 0)
        return $sformatf("%0d/%0d/%0h", x, t.dir,
                         rp_map.orig_id(x, t.dir == AOU_AXI_RD, t.id));
    end
    return $sformatf("%0d/%0d/%0h", remote_side ? local_rp(t.rp) : t.rp, t.dir, t.id);
  endfunction

  static function string path_name(int p);
    return (p == 0) ? "local->remote" : "remote->local";
  endfunction

  // The given-up path (aou_unjudged) of requester path p: a local S-port
  // request (p == 0), or a remote request on its plane (p == 1), whose M port a
  // test may have given up on until its reset.
  static function aou_uj_path_e uj_path(int p);
    return p == 0 ? AOU_UJ_S : AOU_UJ_M_PEER;
  endfunction

  // n as the link carried it: a write the remote die repacked has its WriteReq's
  // size and length, whose M-port bursts reach past n's last byte to the end of
  // the WriteReq's last beat; any other request is n itself.
  protected function aou_axi_txn link_view(aou_axi_txn n);
    if (n.link_wuser.size() == 0) return n;
    if (wire_w == null) wire_w = aou_axi_txn::type_id::create("wire_w");
    wire_w.addr = n.addr;
    wire_w.burst = n.burst;
    wire_w.size = n.link_size;
    wire_w.len = n.link_len;
    return wire_w;
  endfunction

  // With wide set, the window starts at n's 128-byte container: a remote die
  // may send a narrow write as a WriteReq of its bus size (up to 128 bytes),
  // which starts there, and the M-port bursts the DUT makes of it may too.
  static function bit inside_of(aou_axi_txn n, bit [63:0] a, bit wide = 1'b0);
    bit [63:0] base = n.addr & ~(64'(n.beat_bytes()) - 64'd1);
    bit [63:0] lo = wide ? (n.addr & ~64'd127) : base;
    // Offsets, so a burst ending at 2^64 - 1 does not wrap.
    return a >= lo && (a - lo) < (base - lo) + 64'(n.beats() * n.beat_bytes());
  endfunction

  // A reset dropped every transaction in flight.
  function void reset_flush();
    flush();
    foreach (far_q[p]) far_q[p].delete();
    foreach (near_q[p]) near_q[p].delete();
    wreq_q.delete();
    aw_q.delete();
    t_flush = $time;
  endfunction

  static function string wkey(int rp, bit [9:0] id);
    return $sformatf("%0d/%0h", rp, id);
  endfunction

  function void cmp_wsize(aou_axi_txn n, aou_msg_wreq w);
    n_wsize_chk++;
    aou_rule_log::check("DP-R09", get_type_name());
    if (w.size < n.size) begin
      aou_unjudged::fire("DP-R09", get_type_name(), uj_path(0), n.rp);
      `AOU_UJ_ERROR(uj_path(0), n.rp, $sformatf(
          "DP-R09: DUT WriteReq of size %0d for an S-port write of AWSIZE %0d: %s", w.size,
          n.size, n.convert2string()))
    end
  endfunction

  // An S-port write against the DUT WriteReqs of its RP and ID. The DUT sends
  // one WriteReq per AW (MAS, "USER signals and the FLEX field"), same-ID ones in
  // AW order, so the write takes the oldest that starts inside it; a later one
  // that does belongs to a later write to the same bytes.
  function void take_aw(aou_axi_txn n);
    string k = wkey(n.rp, n.id);
    if (wreq_q.exists(k)) begin
      foreach (wreq_q[k][i]) begin
        if (inside_of(n, wreq_q[k][i].addr)) begin
          cmp_wsize(n, wreq_q[k][i]);
          wreq_q[k].delete(i);
          return;
        end
      end
    end
    aw_q[k].push_back(n);
  endfunction

  function void take_wreq(aou_msg_wreq w);
    int x = (rp_map == null) ? -1 : rp_map.req_port(int'(w.rp), w.id);
    string k = (x < 0) ? wkey(local_rp(int'(w.rp)), w.id) :
                         wkey(x, rp_map.orig_id(x, 1'b0, w.id));
    if (aw_q.exists(k)) begin
      foreach (aw_q[k][i]) begin
        if (inside_of(aw_q[k][i], w.addr)) begin
          cmp_wsize(aw_q[k][i], w);
          aw_q[k].delete(i);
          return;
        end
      end
    end
    wreq_q[k].push_back(w);
  endfunction

  // A far piece for a requester transaction that completed first: the oldest
  // waiting one whose bytes hold the piece's start takes it, and is checked
  // once it has them all. This relies on the pieces of same-ID requests on
  // one RP reaching the far side in request order, never interleaved. For
  // local requests the remote die's model guarantees it: aou_l3_agent starts
  // same-ID requests on an RP in arrival order and aou_t1_l4a_adapter hands
  // all pieces of one to the subordinate before any responds, so same-ID
  // writes also land in order, as AXI4 A6.4 requires. For remote requests the
  // far pieces are the DUT's M-port bursts, which AXI completes in issue order
  // per ID (A5.3).
  function void take_far(int p, aou_axi_txn f);
    string k = key(f, p == 0, p == 0);
    if (f.aborted) begin
      n_far_ended[p]++;
      return;
    end
    // The remote model stamps t_addr when it accepts a request and marks what
    // it has in hand at a reset, so this cannot be a request of the new link.
    if (p == 0 && f.t_addr < t_flush) begin
      `uvm_error(get_type_name(), $sformatf(
                 {"bench: the remote die executed a request it accepted at %0t, before the reset ",
                  "flush at %0t, and did not mark it as ended by the reset: %s"}, f.t_addr,
                 t_flush, f.convert2string()))
      return;
    end
    if (near_q[p].exists(k)) begin
      foreach (near_q[p][k][i]) begin
        aou_t1_attr_wait w = near_q[p][k][i];
        if (inside_of(link_view(w.n), f.addr, p == 1)) begin
          w.got.push_back(f);
          w.have += span(f);
          if (has_all(p, w.n, w.got, w.have)) begin
            finish(p, w.n, w.got);
            near_q[p][k].delete(i);
          end
          return;
        end
      end
    end
    far_q[p][k].push_back(f);
  endfunction

  // Has n got all its far pieces: do they cover it (every byte for INCR,
  // covers(), else the sum of their spans, have) and, at the M port, are there as
  // many as the splitter makes of it?
  //
  // The remote die cuts a local request into pieces that never overlap, so
  // there the one that completes the cover is the last. M-port bursts can
  // overlap: the splitter cuts a narrow request at a narrow beat, and the
  // aggregator then widens each sub-burst to whole bus beats, so a sub-burst can
  // start inside the last beat of the one before, which already reaches the end
  // of the request. A later same-ID request can start at that very address. The
  // count from the documented split (aou_t1_mshape_chk::n_bursts()) says which
  // it is. Should the DUT issue another number of bursts, FEAT-R02 or FEAT-R33
  // reports it, and the pairing here may be off from there on.
  protected function bit has_all(int p, aou_axi_txn n, aou_axi_txn got[$],
                                 longint unsigned have);
    aou_axi_txn v = link_view(n);
    if (p == 1 && mshape != null &&
        32'(got.size()) < mshape.n_bursts(local_rp(n.rp), n.dir == AOU_AXI_RD, n.lock, n.cache,
                                          v.addr, 32'(v.size), v.beats())) return 1'b0;
    return (v.burst == AOU_AXI_INCR) ? covers(v, got) : (have >= span(v));
  endfunction

  // The checks on a requester transaction and its far pieces.
  function void finish(int p, aou_axi_txn n, aou_axi_txn got[$]);
    foreach (got[i]) matched(p, n, got[i], got.size() == 1);
    check_flex(p, n, got);
  endfunction

  // Bytes from the start address to the end of the last beat; split or resized
  // pieces of one transaction add up to it.
  static function longint unsigned span(aou_axi_txn t);
    return longint'(t.beats()) * t.beat_bytes() -
           longint'(t.addr & (64'(t.beat_bytes()) - 64'd1));
  endfunction

  // One past the last byte of an INCR burst's last beat. 65 bits wide: a burst
  // that ends at 2^64 - 1 ends at 2^64, which 64 bits would wrap to 0.
  static function bit [64:0] end_of(aou_axi_txn t);
    return 65'(t.addr & ~(64'(t.beat_bytes()) - 64'd1)) + 65'(t.beats()) * 65'(t.beat_bytes());
  endfunction

  // Do the pieces, taken together, cover every byte of the INCR request n from
  // its address to its end? Walks the pieces in address order; a piece that
  // starts at or below the point reached so far extends it (sub-bursts may
  // overlap in the first beat, see has_all()).
  static function bit covers(aou_axi_txn n, aou_axi_txn got[$]);
    bit [64:0] reached = 65'(n.addr);
    aou_axi_txn s[$] = got;
    s.sort() with (item.addr);
    foreach (s[i]) begin
      if (65'(s[i].addr) > reached) return 1'b0;
      if (end_of(s[i]) > reached) reached = end_of(s[i]);
    end
    return reached >= end_of(n);
  endfunction

  // A later same-ID request can start inside an earlier one's bytes and reach
  // the far side before the earlier response gets back, so pieces (queued in
  // far-side order) are taken oldest first and only until n has all of its own
  // (has_all()). For a write the remote die raised, these are the pieces of its
  // WriteReq (link_view()), which may reach past n's last byte; the next request
  // may begin there.
  //
  // A request with no piece yet waits for them. So does a local write that
  // lacks some: the DUT may answer it early (RDL write_early_response_rpN), before
  // the remote die has executed all its pieces, and the rest arrive through
  // take_far. Any other request completes at the requester only after its far
  // side, so it is checked against the pieces it has.
  function void take_near(int p, aou_axi_txn n);
    string k = key(n, p == 1);
    aou_axi_txn got[$];
    aou_axi_txn rest[$];
    longint unsigned have = 0;
    bit all = 1'b0;
    if (n.aborted || n.reset_outstanding) return;
    if (p == 0 && n.dir == AOU_AXI_WR) take_aw(n);
    if (far_q[p].exists(k)) begin
      foreach (far_q[p][k][i]) begin
        aou_axi_txn f = far_q[p][k][i];
        if (!all && inside_of(link_view(n), f.addr, p == 1)) begin
          got.push_back(f);
          have += span(f);
          all = has_all(p, n, got, have);
        end else rest.push_back(f);
      end
      far_q[p][k] = rest;
    end
    if (!all && (got.size() == 0 || (p == 0 && n.dir == AOU_AXI_WR))) begin
      aou_t1_attr_wait w = new();
      w.n = n;
      w.got = got;
      w.have = have;
      near_q[p][k].push_back(w);
      return;
    end
    finish(p, n, got);
  endfunction

  // Reports one DP-R08 mismatch.
  protected function void flex_err(int p, aou_axi_txn n, string msg, string beat, bit [15:0] got,
                                   string sig, bit [15:0] exp);
    aou_unjudged::fire("DP-R08", get_type_name(), uj_path(p), n.rp);
    `AOU_UJ_ERROR(uj_path(p), n.rp, $sformatf(
        "DP-R08: %s: DUT %s%s on RP%0d carries FLEX %04h, the %s port got %s %04h: %s",
        path_name(p), msg, beat, n.rp, got, (p == 0) ? "S" : "M", sig, exp,
        n.convert2string()))
  endfunction

  // FLEX of the DUT's messages for n against the USER its AXI port got (the
  // header's DP-R08). got holds n's far pieces; on p == 1 they are the M-port
  // bursts the DUT made of the remote request, in the order their responses
  // completed (same ID, so the order the DUT issued them).
  function void check_flex(int p, aou_axi_txn n, aou_axi_txn got[$]);
    aou_axi_txn f;
    int bad;
    if (got.size() == 0) return;
    f = got[0];
    aou_rule_log::check("DP-R08", get_type_name());
    aou_rule_log::check("DP-R12", get_type_name());
    if (p == 0) begin
      // What the DUT received for this request: the remote WriteResp or
      // ReadData FLEX on the S port's B or R (DP-R12).
      if (n.dir == AOU_AXI_WR) rx_wresp(n, got);
      else rx_rdata(n, got);
      // The DUT's request: every far piece carries the one WriteReq/ReadReq FLEX.
      n_flex_chk++;
      foreach (got[i]) begin
        if (got[i].user != n.user) begin
          flex_err(p, n, (n.dir == AOU_AXI_WR) ? "WriteReq" : "ReadReq", "", got[i].user,
                   (n.dir == AOU_AXI_WR) ? "AWUSER" : "ARUSER", n.user);
          break;
        end
      end
      // One WriteData per W beat (AoU 5.2: USER passes through beat by beat).
      if (n.dir == AOU_AXI_WR) begin
        n_flex_chk += f.wuser.size();
        if (f.wuser.size() != n.wuser.size())
          `AOU_UJ_RULE_ERROR("DP-R08", uj_path(p), n.rp, $sformatf(
              "DP-R08: %s: %0d WriteData beats for %0d W beats: %s", path_name(p),
              f.wuser.size(), n.wuser.size(), n.convert2string()))
        bad = -1;
        foreach (f.wuser[i]) begin
          if (i < n.wuser.size() && f.wuser[i] != n.wuser[i] && bad < 0) bad = i;
        end
        if (bad >= 0)
          flex_err(p, n, "WriteData", $sformatf(" beat %0d", bad), f.wuser[bad], "WUSER",
                   n.wuser[bad]);
      end
      return;
    end
    // The remote request as the M port presented it (DP-R12).
    rx_req(n, got);
    if (n.dir == AOU_AXI_WR) begin
      // WriteResp: the B of the first sub-burst (the only one when unsplit).
      n_flex_chk++;
      if (n.buser != first_piece(got).buser)
        flex_err(p, n, "WriteResp", "", n.buser,
                 (got.size() > 1) ? "BUSER of the first sub-burst" : "BUSER",
                 first_piece(got).buser);
      return;
    end
    // ReadData: merged by the downsizer (the M port narrower than the remote
    // request's size) every beat carries the transaction's first RUSER;
    // otherwise each beat carries the RUSER of the M-port beat holding its bytes.
    if (n.ruser.size() != n.beats()) return;
    n_flex_chk += n.beats();
    bad = -1;
    if (f.beat_bytes() < n.beat_bytes()) begin
      aou_axi_txn first = first_piece(got);
      if (first.ruser.size() == 0) return;
      foreach (n.ruser[i]) if (n.ruser[i] != first.ruser[0] && bad < 0) bad = i;
      if (bad >= 0)
        flex_err(p, n, "ReadData", $sformatf(" beat %0d", bad), n.ruser[bad],
                 "RUSER of the transaction's first R beat", first.ruser[0]);
      return;
    end
    foreach (n.ruser[i]) begin
      bit [63:0] a = n.beat_addr(i);
      int j;
      int sel = -1;
      // The piece that supplied the bytes at a. When the splitter cuts an
      // unaligned request into sub-bursts, each starts at the next unserved
      // narrow beat and its last wide beat covers the start of the next piece
      // (AXI4 A3.4.1: a burst's first beat may be unaligned, the rest are
      // full width), so the pieces' byte ranges overlap. The piece issued for
      // the highest address at or below a is the one whose beat was read.
      foreach (got[g]) begin
        j = got[g].beat_index_of(a);
        if (j >= 0 && j < got[g].ruser.size() && got[g].addr <= a &&
            (sel < 0 || got[g].addr > got[sel].addr)) sel = g;
      end
      if (sel < 0) continue;
      j = got[sel].beat_index_of(a);
      if (n.ruser[i] != got[sel].ruser[j]) begin
        bad = i;
        flex_err(p, n, "ReadData", $sformatf(" beat %0d", i), n.ruser[i],
                 $sformatf("RUSER on beat %0d of its burst at %0h", j, got[sel].addr),
                 got[sel].ruser[j]);
        break;
      end
    end
  endfunction

  // Reports one DP-R12 mismatch: the DUT presented got as sig for the remote
  // die's message msg, whose FLEX is exp.
  protected function void rx_flex_err(int p, aou_axi_txn n, string msg, string sig,
                                      bit [15:0] got, bit [15:0] exp);
    aou_unjudged::fire("DP-R12", get_type_name(), uj_path(p), n.rp);
    `AOU_UJ_ERROR(uj_path(p), n.rp, $sformatf(
        {"DP-R12: %s: the remote die's %s on RP%0d carries FLEX %04h, ",
         "the DUT's %s port presents %s %04h: %s"},
        path_name(p), msg, n.rp, exp, (p == 0) ? "S" : "M", sig, got,
        n.convert2string()))
  endfunction

  // Last byte of the AxSIZE container of beat i of t.
  static function bit [63:0] beat_hi(aou_axi_txn t, int unsigned i);
    bit [63:0] bb = 64'(t.beat_bytes());
    return (t.beat_addr(i) & ~(bb - 64'd1)) + bb - 64'd1;
  endfunction

  // A remote request at the M port: every sub-burst carries the request's
  // FLEX as AWUSER/ARUSER, and each W beat the FLEX of the first WriteData
  // beat whose bytes it holds (the header's DP-R12).
  protected function void rx_req(aou_axi_txn n, aou_axi_txn got[$]);
    aou_axi_txn w;
    n_rx_flex_chk++;
    foreach (got[i]) begin
      if (got[i].user != n.user) begin
        rx_flex_err(1, n, (n.dir == AOU_AXI_WR) ? "WriteReq" : "ReadReq",
                    (n.dir == AOU_AXI_WR) ? $sformatf("AWUSER on its burst at %0h", got[i].addr) :
                                            $sformatf("ARUSER on its burst at %0h", got[i].addr),
                    got[i].user, n.user);
        break;
      end
    end
    if (n.dir != AOU_AXI_WR || n.burst != AOU_AXI_INCR) return;
    // The link view: the WriteReq's geometry and one FLEX per WriteData beat.
    if (wire_w == null) wire_w = aou_axi_txn::type_id::create("wire_w");
    w = wire_w;
    w.addr = n.addr;
    w.burst = AOU_AXI_INCR;
    if (n.link_wuser.size() > 0) begin
      w.size = n.link_size;
      w.len = n.link_len;
      w.wuser = n.link_wuser;
    end else begin
      w.size = n.size;
      w.len = n.len;
      w.wuser = n.wuser;
    end
    w.data_bytes = w.beat_bytes();
    if (w.wuser.size() != w.beats()) return;
    foreach (got[g]) begin
      aou_axi_txn f = got[g];
      if (f.wuser.size() != f.beats()) continue;   // W beats not captured
      for (int unsigned j = 0; j < f.beats(); j++) begin
        bit [63:0] lo = f.beat_addr(j);
        bit [63:0] hi = beat_hi(f, j);
        int k = w.beat_index_of(lo);
        // A burst the DUT started below the WriteReq's address still holds
        // its first beat.
        if (k < 0 && lo < w.addr && hi >= w.addr) k = 0;
        if (k < 0) continue;
        n_rx_flex_chk++;
        if (f.wuser[j] != w.wuser[k]) begin
          rx_flex_err(1, n, $sformatf("WriteData beat %0d", k),
                      $sformatf("WUSER on beat %0d of its burst at %0h", j, f.addr), f.wuser[j],
                      w.wuser[k]);
          return;
        end
      end
    end
  endfunction

  // A write the DUT answered early carries BUSER 0 (the header's DP-R12),
  // judged by the setting when its AW was accepted, not the mirror at its B.
  protected function bit may_be_early(aou_axi_txn n);
    return early != null && early.may_be_early(n.rp, n.t_addr, n.cache[0], n.lock);
  endfunction

  // The remote WriteResp's FLEX on the S port's B: the lowest-addressed
  // piece's BUSER, as aou_t1_l4a_adapter merged it (the pieces reach this
  // checker in the remote die's completion order, which take_near's coverage
  // test tolerates).
  protected function void rx_wresp(aou_axi_txn n, aou_axi_txn got[$]);
    bit [15:0] exp = first_piece(got).buser;
    string cands = "";
    if (n.bresp == AOU_AXI_OKAY && n.buser == 16'h0 && may_be_early(n)) return;
    n_rx_flex_chk++;
    if (n.buser == exp) return;
    foreach (got[i]) cands = {cands, (i == 0) ? "" : ",", $sformatf("%04h@%0h", got[i].buser,
                                                                     got[i].addr)};
    rx_flex_err(0, n, "WriteResp",
                (got.size() > 1) ? $sformatf("BUSER (first of the sub-bursts' %s)", cands) :
                                   "BUSER", n.buser, exp);
  endfunction

  // Each ReadData beat's FLEX on the S port's R beat: the RUSER of the remote
  // beat that held the beat's first byte (aou_t1_l4a_adapter).
  protected function void rx_rdata(aou_axi_txn n, aou_axi_txn got[$]);
    if (n.ruser.size() != n.beats()) return;
    foreach (n.ruser[i]) begin
      bit [63:0] a = n.beat_addr(i);
      int j;
      int sel = -1;
      foreach (got[g]) begin
        j = got[g].beat_index_of(a);
        if (j >= 0 && j < got[g].ruser.size() && (sel < 0 || got[g].addr > got[sel].addr)) sel = g;
      end
      if (sel < 0) continue;
      j = got[sel].beat_index_of(a);
      n_rx_flex_chk++;
      if (n.ruser[i] != got[sel].ruser[j]) begin
        rx_flex_err(0, n, $sformatf("ReadData beat %0d", i),
                    $sformatf("RUSER on beat %0d (remote beat %0d of its burst at %0h)", i, j,
                              got[sel].addr), n.ruser[i], got[sel].ruser[j]);
        return;
      end
    end
  endfunction

  // The piece whose request the DUT issued first (same ID: the lowest address).
  static function aou_axi_txn first_piece(aou_axi_txn got[$]);
    aou_axi_txn f = got[0];
    foreach (got[i]) if (got[i].addr < f.addr) f = got[i];
    return f;
  endfunction

  function void matched(int p, aou_axi_txn n, aou_axi_txn f, bit one);
    string rule = (p == 0) ? "DP-R05" : "DP-R06";
    n_match[p]++;
    aou_rule_log::check(rule, get_type_name());
    if (f.lock != n.lock || f.cache != n.cache || f.prot != n.prot || f.qos != n.qos) begin
      aou_unjudged::fire(rule, get_type_name(), uj_path(p), n.rp);
      `AOU_UJ_ERROR(uj_path(p), n.rp, $sformatf(
          {"%s: %s: far side got lock=%0b cache=%0h prot=%0h qos=%0h, the requester ",
           "sent lock=%0b cache=%0h prot=%0h qos=%0h: %s"}, rule, path_name(p), f.lock,
          f.cache, f.prot, f.qos, n.lock, n.cache, n.prot, n.qos, n.convert2string()))
    end
    if (cov != null) cov.sample_attr(p, f);
    if (one && n.lock) check_excl(p, n, f);
  endfunction

  function void check_excl(int p, aou_axi_txn n, aou_axi_txn f);
    bit wrong = 1'b0;
    bit [1:0] exp[$];
    string what;
    n_excl_cmp[p]++;
    aou_rule_log::check("DP-R07", get_type_name());
    if (n.dir == AOU_AXI_WR) begin
      wrong = (n.bresp != f.bresp);
      what = $sformatf("BRESP %0d", n.bresp);
      if (cov != null) cov.sample_excl(p, 0, f.bresp);
    end else begin
      foreach (n.rresp[i]) begin
        bit [63:0] lo = n.beat_addr(i);
        bit [1:0] e = AOU_AXI_EXOKAY;
        for (bit [63:0] o = 0; o < 64'(n.beat_bytes()); o += 64'(f.beat_bytes())) begin
          int j = f.beat_index_of(lo + o);
          if (j >= 0 && j < f.rresp.size()) e = aou_axi_merge_resp(e, f.rresp[j]);
          else wrong = 1'b1;
        end
        exp.push_back(e);
        if (n.rresp[i] != e) wrong = 1'b1;
      end
      what = $sformatf("RRESP %p", n.rresp);
      if (cov != null && f.rresp.size() > 0) cov.sample_excl(p, 1, f.rresp[0]);
    end
    if (wrong) begin
      aou_unjudged::fire("DP-R07", get_type_name(), uj_path(p), n.rp);
      `AOU_UJ_ERROR(uj_path(p), n.rp, $sformatf(
          "DP-R07: %s: exclusive %s at the requester, expected %s from the subordinate's: %s",
          path_name(p), what, (n.dir == AOU_AXI_WR) ? $sformatf("BRESP %0d", f.bresp) :
          $sformatf("RRESP %p (of %p)", exp, f.rresp), n.convert2string()))
    end
  endfunction

  // DUT WriteReqs feed the size check; FLEX is checked on the matched pair.
  function void take_dut(aou_msg m);
    aou_msg_wreq w;
    if (m.msg_type == AOU_MT_WREQ && $cast(w, m)) take_wreq(w);
  endfunction

  function void flush();
    aou_axi_txn t;
    aou_msg m;
    while (far_fifo.try_get(t)) take_far(0, t);
    while (sub_fifo.try_get(t)) take_far(1, t);
    while (loc_fifo.try_get(t)) take_near(0, t);
    while (rmt_fifo.try_get(t)) take_near(1, t);
    while (dut_fifo.try_get(m)) take_dut(m);
  endfunction

  // One path's FIFOs, read by one thread only: take_far relies on the far
  // pieces being taken in the order they were published, which two readers of
  // one FIFO cannot keep (a reader blocked in get() is handed a piece but may
  // resume after another reader's try_get() has taken a later one). The thread
  // sleeps until either FIFO holds something (peek takes nothing, so flush()
  // may still drain them meanwhile), then takes every far piece before each
  // requester completion, so a piece published first, or in the same time
  // step before the thread runs, is queued when its requester looks for it.
  protected task serve(int p, uvm_tlm_analysis_fifo #(aou_axi_txn) near_f,
                       uvm_tlm_analysis_fifo #(aou_axi_txn) far_f);
    aou_axi_txn t;
    aou_axi_txn x;
    aou_axi_txn y;
    forever begin
      if (near_f.is_empty() && far_f.is_empty()) begin
        // The outer fork keeps disable fork away from the other paths' threads.
        fork
          begin
            fork
              near_f.peek(x);
              far_f.peek(y);
            join_any
            disable fork;
          end
        join
      end
      do begin
        while (far_f.try_get(t)) take_far(p, t);
        if (near_f.try_get(t)) take_near(p, t);
      end while (!near_f.is_empty() || !far_f.is_empty());
    end
  endtask

  task run_phase(uvm_phase phase);
    aou_msg m;
    fork
      forever begin dut_fifo.get(m); take_dut(m); end
      serve(0, loc_fifo, far_fifo);
      serve(1, rmt_fifo, sub_fifo);
    join
  endtask

  function void check_phase(uvm_phase phase);
    flush();
    foreach (far_q[p]) begin
      int unsigned far_n = 0;
      int unsigned part = 0;
      string first = "";
      if (aou_unjudged::any(p == 0 ? AOU_UJ_S : AOU_UJ_M_PEER) ||
          aou_unjudged::any(AOU_UJ_M)) continue;
      foreach (far_q[p][k]) begin
        if (far_n == 0 && far_q[p][k].size() != 0) first = far_q[p][k][0].convert2string();
        far_n += far_q[p][k].size();
      end
      foreach (near_q[p][k])
        foreach (near_q[p][k][i])
          if (near_q[p][k][i].got.size() != 0) begin
            if (first == "") first = near_q[p][k][i].n.convert2string();
            part++;
          end
      if (far_n + part != 0) begin
        string rule = (p == 0) ? "DP-R05" : "DP-R06";
        aou_rule_log::fire(rule, get_type_name());
        `uvm_error(get_type_name(), $sformatf(
            {"%s: %s: %0d far-side requests with no requester transaction, %0d requester ",
             "transactions only partly covered; first %s"}, rule, path_name(p), far_n, part, first))
      end
    end
  endfunction

  function void report_phase(uvm_phase phase);
    int unsigned left[2][2];
    int unsigned part[2];
    int unsigned w_left[2];
    foreach (far_q[p]) foreach (far_q[p][k]) left[p][0] += far_q[p][k].size();
    foreach (near_q[p]) foreach (near_q[p][k]) begin
      left[p][1] += near_q[p][k].size();
      foreach (near_q[p][k][i]) if (near_q[p][k][i].got.size() > 0) part[p]++;
    end
    foreach (wreq_q[k]) w_left[0] += wreq_q[k].size();
    foreach (aw_q[k]) w_left[1] += aw_q[k].size();
    `uvm_info(get_type_name(), $sformatf(
              {"matched L2R/R2L %0d/%0d, exclusive responses compared %0d/%0d, unmatched far ",
               "%0d/%0d requester %0d/%0d (partly covered %0d/%0d), far requests ended by a ",
               "reset %0d/%0d; FLEX values checked: DUT messages %0d, USER the DUT presented ",
               "%0d; WriteReq sizes checked %0d, unmatched WriteReq %0d S-port write %0d"},
              n_match[0], n_match[1], n_excl_cmp[0], n_excl_cmp[1], left[0][0], left[1][0],
              left[0][1], left[1][1], part[0], part[1], n_far_ended[0], n_far_ended[1],
              n_flex_chk, n_rx_flex_chk, n_wsize_chk, w_left[0], w_left[1]), UVM_LOW)
  endfunction
endclass
