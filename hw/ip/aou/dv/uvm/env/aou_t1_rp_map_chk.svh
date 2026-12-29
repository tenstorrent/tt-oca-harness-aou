// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Asymmetric RP mapping (MAS 3.10), in every T1 test, from the register mirror
// (ASYMMETRIC_RP_PROC_CON, DEST_RP), the S-port pins and the DUT's messages.
//
// Local subordinate port x sends its requests on TX lane lane(x):
// RPx_TX_RP_SEL while ASYMMETRIC_RP_EN is set, x otherwise; lane l's messages
// carry the wire RP DEST_RP.RPl_DEST (MAS 3.10.1). Ports on one lane form a
// merge group: their requests go out as {remapped ID, source port} (the port
// index in the low 1 bit with 2 RPs, 2 bits with 3 or 4), and a port's
// requests of one ID share one remapped ID while any of them is outstanding
// (3.10.5). A port alone on its lane keeps its ID (3.10.4). The mapping is on
// the subordinate ports only: the responses of the DUT's manager ports keep
// their own lane (taken from the RTL; 3.10.4 places AOU_ASYMMETRIC_RP_PROC
// between the subordinate ports and the TX core and says nothing of them).
// The remote die answers on the lane it received the request on, and the DUT
// returns the response to the port the source tag names.
//
// Other checkers translate through this one: req_wire()/rsp_wire() give the
// wire RP of a port's requests and of its manager port's responses,
// req_port()/rsp_port() the port a wire request or a returning response
// belongs to, orig_id() the port's own ID behind a wire ID.
//
// Checks, on every WriteReq and ReadReq the DUT sends:
//   FEAT-R29: it is on the wire RP of a lane some port selects; on a merged
//             lane its low ID bits name a port of that lane; and that port has
//             a request of the direction accepted at its pins and not yet sent
//             whose bytes hold the message's address (and, alone on its lane,
//             whose ID the message carries).
//   FEAT-R30: on a merged lane a port's requests of one ID outstanding share
//             one wire ID, and requests of different IDs do not: otherwise the
//             responses could not find their requester (3.10.5). A wire ID is
//             outstanding from its request until the remote die sends the
//             WriteResp or last ReadData for it, which is no later than the
//             DUT frees it.
//   FEAT-R41: on a merged lane port n uses at most RPn_S_WR_MO_CNT different
//             wire IDs in its WriteReqs and RPn_S_RD_MO_CNT in its ReadReqs
//             between two resets, since each is an entry of a table of that
//             size (3.10.5): the remote die never sees more IDs of the port
//             than its limit. Nor has the port more requests of one wire ID
//             outstanding than that limit, counted as for FEAT-R30.
//   FEAT-R39: a port's requests of one direction and ID leave in the order
//             they were accepted wherever AXI requires it: when both are to
//             Device memory (AxCACHE[1] = 0) or they share bytes (AXI A6.3,
//             A4.4.1). Accesses to Normal memory at different addresses may
//             pass each other (A6.5). It matters most for writes answered
//             early: no response shows their order. A request passed by a
//             younger one is only marked then, and the error is given when it
//             is sent itself, since one the DUT answers itself never is.
// And in every core cycle, while ASYMMETRIC_RP_EN is set with an
// RPn_TX_RP_SEL of RP_COUNT or above on an RP_COUNT 2 or 3 build:
//   FEAT-R32: no subordinate port drives AWREADY, WREADY, ARREADY or RVALID
//             (MAS 3.10.3, Misconfiguration Behavior: no request accepted and
//             no read data; RDL ASYMMETRIC_RP_PROC_CON). Not judged while an APB
//             transfer is in progress, as the mirror changes only when the write
//             completes.
// Requests a port's pins accepted leave the pending list when their message
// is matched, when the port's response arrives first with no early write
// response possible (a request the DUT answered itself), or on a reset.
// Whether a write may have been answered early is the early response
// checker's call, by the setting when its AW was accepted
// (aou_early_bresp_chk::may_be_early()), not the mirror at its B.
//
// Coverage: cg_rp_map_req per request, cg_rp_map_cfg per mapping that carried
// traffic, cg_rp_map_dest per DEST_RP permutation that carried traffic on every
// lane, cg_rp_map_wdata per half-flit with a WriteData longer than its lane's
// own width, cg_rp_map_hold per request held on a merged port with its ID remap
// table full (aou_t1_rp_map_fc_bins.svh).
`uvm_analysis_imp_decl(_rpm_dut)

typedef class aou_early_bresp_chk;

class aou_t1_rp_map_chk extends uvm_component;
  `uvm_component_utils(aou_t1_rp_map_chk)

  uvm_analysis_imp_rpm_dut #(aou_msg, aou_t1_rp_map_chk) dut_msg_imp;   // L3 ap_rx_msg
  uvm_analysis_imp #(aou_msg, aou_t1_rp_map_chk)         rem_msg_imp;   // L3 ap_tx_msg

  aou_core       rm;
  aou_early_bresp_chk early;       // whether a write may be answered early; null: never
  aou_axi_vif_t  s_vif[];
  // An invalid lane select is judged only with the APB idle (FEAT-R32).
  virtual aou_apb_if #(.ADDR_W(32), .DATA_W(32)) apb_vif;
  aou_l3_model   model;            // link epoch, for cg_rp_map_cfg
  int unsigned   n_rp = 1;
  int unsigned   peer_rp = 1;      // the remote die's RP count
  int unsigned   rp_bytes[4] = '{default: 64};
  int unsigned   rem_bytes[4] = '{default: 64};   // the remote die's, per remote RP

  typedef struct {
    bit [9:0]  id;
    bit [63:0] addr;
    bit [7:0]  len;
    bit [63:0] lo;           // lowest and highest byte the burst can touch: the
    bit [63:0] hi;           // wrap container of a WRAP, one transfer of a FIXED
    time       t;            // accepted at the pins
    bit        bufferable;   // a write's AWCACHE[0]
    bit        excl;         // a write's AWLOCK
    bit        device;       // AxCACHE[1] = 0
    bit        passed;       // a younger request that had to stay behind it was sent
  } req_t;
  protected req_t pend[AOU_RP_MAX][2][$];          // [port][rd] accepted, not yet sent
  // Wire ID -> the port's own ID, and the requests outstanding on it.
  protected bit [9:0]    w_orig[AOU_RP_MAX][2][int];
  protected int unsigned w_cnt[AOU_RP_MAX][2][int];
  protected bit          table_full[AOU_RP_MAX][2];   // kept over resets, for reached_limit()
  // Requests sent and not yet answered at the port, per own ID.
  protected int unsigned sent[AOU_RP_MAX][2][int];

  // The mirror, decoded when it changes.
  protected uvm_reg_data_t map_raw = '1;
  protected uvm_reg_data_t dest_raw = '1;
  protected bit            en;
  protected int unsigned   lane_q[AOU_RP_MAX];
  protected int unsigned   dest_q[AOU_RP_MAX];
  protected int unsigned   on_lane[AOU_RP_MAX];   // ports on each lane
  protected bit            invalid;               // a select at RP_COUNT or above
  // Per port, in this episode of an invalid lane select: judged, and reported
  // (FEAT-R32).
  protected bit            r32_seen[AOU_RP_MAX];
  protected bit            r32_bad[AOU_RP_MAX];
  protected time           dec_t = '1;            // when check_invalid() last decoded

  // resolve() result of the last message, which two subscribers may ask for.
  protected aou_msg      last_m;
  protected int          last_x;
  protected bit [9:0]    last_orig;

  int unsigned n_req[2];
  int unsigned n_merged[2];
  int unsigned n_bad;

  protected int cv_dir;
  protected int cv_port;
  protected int cv_lane;
  protected int cv_route;
  protected int cv_shape;
  protected int cv_pair;
  protected int cv_merge;
  protected int cv_width;
  protected int cv_wide;
  protected int cv_remote;
  protected int cv_perm;
  protected bit [AOU_RP_MAX-1:0] perm_lanes;   // lanes that carried a request since cov_*
  protected bit                  perm_done;
  protected uvm_reg_data_t cov_map = '1;
  protected uvm_reg_data_t cov_dest = '1;
  protected int unsigned   cov_epoch = '1;

  covergroup cg_rp_map_req;
    cp_dir: coverpoint cv_dir {
      `AOU_T1_RPMAP_FC_DIR(AOU_FC_CG)
    }
    cp_port: coverpoint cv_port {
      `AOU_T1_RPMAP_FC_PORT(AOU_FC_CG)
    }
    cp_lane: coverpoint cv_lane {
      `AOU_T1_RPMAP_FC_LANE(AOU_FC_CG)
    }
    cp_route: coverpoint cv_route {
      `AOU_T1_RPMAP_FC_ROUTE(AOU_FC_CG)
    }
    x_target: cross cp_port, cp_lane;
    x_route_dir: cross cp_route, cp_dir;
  endgroup
  aou_fc_group fc_req;

  covergroup cg_rp_map_cfg;
    cp_shape: coverpoint cv_shape {
      `AOU_T1_RPMAP_FC_SHAPE(AOU_FC_CG)
    }
    cp_pair: coverpoint cv_pair {
      `AOU_T1_RPMAP_FC_PAIR(AOU_FC_CG)
    }
    cp_merge: coverpoint cv_merge {
      `AOU_T1_RPMAP_FC_MERGE(AOU_FC_CG)
    }
    cp_width: coverpoint cv_width {
      `AOU_T1_RPMAP_FC_WIDTH(AOU_FC_CG)
    }
    cp_wide: coverpoint cv_wide {
      `AOU_T1_RPMAP_FC_WIDE(AOU_FC_CG)
    }
    cp_remote: coverpoint cv_remote {
      `AOU_T1_RPMAP_FC_REMOTE(AOU_FC_CG)
    }
    x_pair_merge: cross cp_pair, cp_merge;
  endgroup
  aou_fc_group fc_cfg;

  covergroup cg_rp_map_dest;
    cp_perm: coverpoint cv_perm {
      `AOU_T1_RPMAP_FC_PERM(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_dest;
  // The half-flit the DUT's latest WriteData started in: the wire RPs with a
  // WriteData starting there, and whether one is longer than its lane's port.
  protected int       wd_half = -1;
  protected bit [3:0] wd_rps;
  protected bit       wd_wide;
  protected int       cv_wide_half;

  covergroup cg_rp_map_wdata;
    cp_half: coverpoint cv_wide_half {
      `AOU_T1_RPMAP_FC_WIDE_HALF(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_wdata;

  protected int cv_full;
  protected int cv_own;
  protected bit held[AOU_RP_MAX][2];   // [port][rd] valid high without ready last cycle
  covergroup cg_rp_map_hold;
    cp_dir: coverpoint cv_dir {
      `AOU_T1_RPMAP_FC_DIR(AOU_FC_CG)
    }
    cp_full: coverpoint cv_full {
      `AOU_T1_RPMAP_FC_FULL(AOU_FC_CG)
    }
    cp_own: coverpoint cv_own {
      `AOU_T1_MO_FC_OWN(AOU_FC_CG)
    }
    x_dir_full: cross cp_dir, cp_full;
  endgroup
  aou_fc_group fc_hold;

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    dut_msg_imp = new("dut_msg_imp", this);
    rem_msg_imp = new("rem_msg_imp", this);
    cg_rp_map_req = new();
    cg_rp_map_cfg = new();
    cg_rp_map_dest = new();
    cg_rp_map_wdata = new();
    cg_rp_map_hold = new();
    db = aou_fc_db::get();
    fc_req = db.group("env.cg_rp_map_req", fresh);
    if (fresh) begin
      p = fc_req.cp("cp_dir"); `AOU_T1_RPMAP_FC_DIR(AOU_FC_REG)
      p = fc_req.cp("cp_port"); `AOU_T1_RPMAP_FC_PORT(AOU_FC_REG)
      p = fc_req.cp("cp_lane"); `AOU_T1_RPMAP_FC_LANE(AOU_FC_REG)
      p = fc_req.cp("cp_route"); `AOU_T1_RPMAP_FC_ROUTE(AOU_FC_REG)
      void'(fc_req.add_cross("x_target", "cp_port cp_lane"));
      void'(fc_req.add_cross("x_route_dir", "cp_route cp_dir"));
      fc_req.plan("12.22");
    end
    fc_cfg = db.group("env.cg_rp_map_cfg", fresh);
    if (fresh) begin
      p = fc_cfg.cp("cp_shape"); `AOU_T1_RPMAP_FC_SHAPE(AOU_FC_REG)
      p = fc_cfg.cp("cp_pair"); `AOU_T1_RPMAP_FC_PAIR(AOU_FC_REG)
      p = fc_cfg.cp("cp_merge"); `AOU_T1_RPMAP_FC_MERGE(AOU_FC_REG)
      p = fc_cfg.cp("cp_width"); `AOU_T1_RPMAP_FC_WIDTH(AOU_FC_REG)
      p = fc_cfg.cp("cp_wide"); `AOU_T1_RPMAP_FC_WIDE(AOU_FC_REG)
      p = fc_cfg.cp("cp_remote"); `AOU_T1_RPMAP_FC_REMOTE(AOU_FC_REG)
      void'(fc_cfg.add_cross("x_pair_merge", "cp_pair cp_merge"));
      fc_cfg.plan("12.22");
    end
    fc_dest = db.group("env.cg_rp_map_dest", fresh);
    if (fresh) begin
      p = fc_dest.cp("cp_perm"); `AOU_T1_RPMAP_FC_PERM(AOU_FC_REG)
      fc_dest.plan("12.11", "cp_perm", "*");
    end
    fc_wdata = db.group("env.cg_rp_map_wdata", fresh);
    if (fresh) begin
      p = fc_wdata.cp("cp_half"); `AOU_T1_RPMAP_FC_WIDE_HALF(AOU_FC_REG)
    end
    fc_hold = db.group("env.cg_rp_map_hold", fresh);
    if (fresh) begin
      p = fc_hold.cp("cp_dir"); `AOU_T1_RPMAP_FC_DIR(AOU_FC_REG)
      p = fc_hold.cp("cp_full"); `AOU_T1_RPMAP_FC_FULL(AOU_FC_REG)
      p = fc_hold.cp("cp_own"); `AOU_T1_MO_FC_OWN(AOU_FC_REG)
      void'(fc_hold.add_cross("x_dir_full", "cp_dir cp_full"));
      fc_hold.plan("12.23", "cp_dir");
      fc_hold.plan("12.23", "cp_full");
      fc_hold.plan("12.23", "x_dir_full");
      fc_hold.plan("8.17", "cp_own", "*");
    end
  endfunction

  // ---- The mapping, from the mirror -------------------------------------
  protected function void decode();
    uvm_reg_data_t m;
    uvm_reg_data_t d;
    if (rm == null) begin
      foreach (lane_q[x]) begin
        lane_q[x] = x;
        dest_q[x] = x;
        on_lane[x] = (x < n_rp) ? 1 : 0;
      end
      invalid = 1'b0;
      return;
    end
    m = rm.asymmetric_rp_proc_con.get_mirrored_value();
    d = rm.dest_rp.get_mirrored_value();
    if (m == map_raw && d == dest_raw) return;
    map_raw = m;
    dest_raw = d;
    en = m[0] && n_rp >= 2;
    foreach (lane_q[x]) begin
      lane_q[x] = en ? int'(m[1 + 2 * x +: 2]) : x;
      dest_q[x] = int'(d[4 * x +: 2]);
      on_lane[x] = 0;
    end
    for (int unsigned x = 0; x < n_rp; x++) on_lane[lane_q[x]]++;
    invalid = 1'b0;
    if (en && n_rp inside {2, 3})
      for (int unsigned x = 0; x < n_rp; x++) if (lane_q[x] >= n_rp) invalid = 1'b1;
  endfunction

  function bit enabled();
    decode();
    return en;
  endfunction

  function int unsigned lane(int unsigned x);
    decode();
    return lane_q[x];
  endfunction

  // Port x shares its lane with another port.
  function bit merged(int unsigned x);
    decode();
    return x < n_rp && on_lane[lane_q[x]] > 1;
  endfunction

  // Wire RP of port x's requests, and of its manager port's responses.
  function int unsigned req_wire(int unsigned x);
    decode();
    return dest_q[lane_q[x]];
  endfunction

  function int unsigned rsp_wire(int unsigned x);
    decode();
    return dest_q[x];
  endfunction

  // The port of lane l a message with wire ID wid belongs to; -1: no port
  // selects l, or the source tag names a port that is not on it.
  function int rsp_port(int unsigned l, bit [9:0] wid);
    int unsigned t;
    decode();
    if (l >= AOU_RP_MAX || on_lane[l] == 0) return -1;
    if (on_lane[l] == 1) begin
      for (int unsigned x = 0; x < n_rp; x++) if (lane_q[x] == l) return x;
      return -1;
    end
    t = (n_rp == 2) ? int'(wid[0]) : int'(wid[1:0]);
    return (t < n_rp && lane_q[t] == l) ? int'(t) : -1;
  endfunction

  // The lane in use whose DEST_RP is wire RP w; -1 when none is.
  function int lane_of_wire(int unsigned w);
    decode();
    for (int unsigned l = 0; l < AOU_RP_MAX; l++)
      if (on_lane[l] != 0 && dest_q[l] == w) return l;
    return -1;
  endfunction

  function int req_port(int unsigned w, bit [9:0] wid);
    int l = lane_of_wire(w);
    return (l < 0) ? -1 : rsp_port(l, wid);
  endfunction

  // Port x's own ID behind wire ID wid (the same ID unless x is merged).
  function bit [9:0] orig_id(int unsigned x, bit rd, bit [9:0] wid);
    if (!merged(x) || !w_orig[x][rd].exists(int'(wid))) return wid;
    return w_orig[x][rd][int'(wid)];
  endfunction

  // ---- Requests ---------------------------------------------------------
  // The port and own ID of DUT request m (x = -1: none found, reported once).
  function void resolve(aou_msg m, output int x, output bit [9:0] orig);
    if (m == last_m) begin
      x = last_x;
      orig = last_orig;
      return;
    end
    last_m = m;
    take_req(m, x, orig);
    last_x = x;
    last_orig = orig;
  endfunction

  function void write_rpm_dut(aou_msg m);
    int x;
    bit [9:0] orig;
    if (m.msg_type inside {AOU_MT_WREQ, AOU_MT_RREQ}) resolve(m, x, orig);
    else if (m.msg_type inside {AOU_MT_WDATA, AOU_MT_WDATAF}) note_wdata(m);
  endfunction

  protected function void bad(string rule, string msg);
    n_bad++;
    aou_rule_log::fire(rule, get_type_name());
    `uvm_error(get_type_name(), $sformatf("%s: %s (ASYMMETRIC_RP_PROC_CON %0h, DEST_RP %0h)", rule,
                                          msg, map_raw, dest_raw))
  endfunction

  protected function void take_req(aou_msg m, output int x, output bit [9:0] orig);
    aou_msg_req q;
    bit rd = m.msg_type == AOU_MT_RREQ;
    int l;
    int hit = -1;
    string what;
    x = -1;
    orig = '0;
    if (!$cast(q, m)) return;
    orig = q.id;
    what = $sformatf("%s on wire RP%0d ID %0h addr %0h", rd ? "ReadReq" : "WriteReq", m.rp, q.id,
                     q.addr);
    aou_rule_log::check("FEAT-R29", get_type_name());
    l = lane_of_wire(int'(m.rp));
    if (l < 0) begin
      bad("FEAT-R29", {what, ": no port's lane sends to that RP"});
      return;
    end
    x = rsp_port(l, q.id);
    if (x < 0) begin
      bad("FEAT-R29", $sformatf("%s: lane %0d is merged and the ID's source tag names %s", what,
                                l, "no port of it"));
      return;
    end
    // The oldest request that starts there with that length, or else the oldest
    // whose bytes hold the address: a younger request sent early may start
    // inside an older one.
    foreach (pend[x][rd][i]) begin
      if (q.addr < pend[x][rd][i].lo || q.addr > pend[x][rd][i].hi) continue;
      if (on_lane[l] == 1 && pend[x][rd][i].id != q.id) continue;
      if (on_lane[l] > 1 && !id_free(x, rd, q.id, pend[x][rd][i].id)) continue;
      if (hit < 0) hit = i;
      if (pend[x][rd][i].addr != q.addr || pend[x][rd][i].len != q.len) continue;
      hit = i;
      break;
    end
    if (hit < 0) begin
      bad("FEAT-R29", $sformatf("%s: port %0d (lane %0d) has no such %s pending (%0d pending)",
                                what, x, l, rd ? "read" : "write", pend[x][rd].size()));
      x = -1;
      return;
    end
    orig = pend[x][rd][hit].id;
    check_order(x, rd, hit, what);
    pend[x][rd].delete(hit);
    if (!sent[x][rd].exists(int'(orig))) sent[x][rd][int'(orig)] = 0;
    sent[x][rd][int'(orig)]++;
    n_req[rd]++;
    if (on_lane[l] > 1) begin
      n_merged[rd]++;
      bind_wid(x, rd, q.id, orig, what);
    end
    sample_req(x, rd);
  endfunction

  // FEAT-R39, as port x's pending request i is sent.
  protected function void check_order(int unsigned x, bit rd, int i, string what);
    req_t q = pend[x][rd][i];
    aou_rule_log::check("FEAT-R39", get_type_name());
    if (q.passed)
      bad("FEAT-R39", $sformatf({"%s: port %0d accepted it (ID %0h) at %0t, and a later request ",
                                 "of that ID that AXI keeps behind it was sent first"}, what, x,
                                q.id, q.t));
    for (int k = 0; k < i; k++) begin
      req_t o = pend[x][rd][k];
      if (o.id == q.id && ((o.device && q.device) || (o.lo <= q.hi && q.lo <= o.hi)))
        pend[x][rd][k].passed = 1'b1;
    end
  endfunction

  // Wire ID wid may carry port x's ID o: wid is free or bound to o.
  protected function bit id_free(int unsigned x, bit rd, bit [9:0] wid, bit [9:0] o);
    return !w_cnt[x][rd].exists(int'(wid)) || w_cnt[x][rd][int'(wid)] == 0 ||
           w_orig[x][rd][int'(wid)] == o;
  endfunction

  // FEAT-R30: a port's ID o maps to one wire ID while outstanding. FEAT-R41: the
  // port has used no more wire IDs since the reset than its table has entries
  // (w_cnt keeps a key for each until the reset), and none for more requests at a
  // time than the limit.
  protected function void bind_wid(int unsigned x, bit rd, bit [9:0] wid, bit [9:0] o, string what);
    aou_rule_log::check("FEAT-R30", get_type_name());
    foreach (w_cnt[x][rd][k]) begin
      if (w_cnt[x][rd][k] != 0 && k != int'(wid) && w_orig[x][rd][k] == o)
        bad("FEAT-R30", $sformatf("%s: port %0d's ID %0h is outstanding as wire ID %0h too", what,
                                  x, o, k));
    end
    aou_rule_log::check("FEAT-R41", get_type_name());
    if (!w_cnt[x][rd].exists(int'(wid))) begin
      w_cnt[x][rd][int'(wid)] = 0;
      if (w_cnt[x][rd].size() > AOU_T1_S_MO_CNT[x][rd])
        bad("FEAT-R41", $sformatf("%s: port %0d has used %0d wire IDs, its table has %0d entries",
                                  what, x, w_cnt[x][rd].size(), AOU_T1_S_MO_CNT[x][rd]));
    end
    w_orig[x][rd][int'(wid)] = o;
    w_cnt[x][rd][int'(wid)]++;
    if (w_cnt[x][rd][int'(wid)] > AOU_T1_S_MO_CNT[x][rd])
      bad("FEAT-R41", $sformatf("%s: port %0d has %0d requests of ID %0h outstanding, limit %0d",
                                what, x, w_cnt[x][rd][int'(wid)], o, AOU_T1_S_MO_CNT[x][rd]));
    if (w_cnt[x][rd].size() == AOU_T1_S_MO_CNT[x][rd]) table_full[x][rd] = 1'b1;
  endfunction

  // Whether port x, merged with others, has had as many reads (rd) or writes of
  // different IDs outstanding as its limit: it has used every entry of its table.
  function bit reached_limit(int unsigned x, bit rd);
    return table_full[x][rd];
  endfunction

  // The remote die's WriteResp or last ReadData ends one request of its wire ID.
  function void write(aou_msg m);
    aou_msg_wresp b;
    aou_msg_rdata d;
    int x;
    bit rd;
    bit [9:0] wid;
    if ($cast(b, m)) begin
      rd = 1'b0;
      wid = b.id;
    end else if ($cast(d, m) && d.last) begin
      rd = 1'b1;
      wid = d.id;
    end else begin
      return;
    end
    x = rsp_port(int'(m.rp), wid);
    if (x < 0 || !w_cnt[x][rd].exists(int'(wid))) return;
    if (w_cnt[x][rd][int'(wid)] > 0) w_cnt[x][rd][int'(wid)]--;
  endfunction

  // The response to port x's oldest request of the ID: one already sent, or
  // else one the DUT answered itself, which will not be sent (the early
  // checker then stops waiting for its remote WriteResp). An early write
  // response may come before the write is sent: a write the DUT may have
  // answered early stays pending.
  protected function void answered(int unsigned x, bit rd, bit [9:0] id);
    if (sent[x][rd].exists(int'(id)) && sent[x][rd][int'(id)] > 0) begin
      sent[x][rd][int'(id)]--;
      return;
    end
    foreach (pend[x][rd][i]) begin
      if (pend[x][rd][i].id == id) begin
        if (!rd && early != null &&
            early.may_be_early(x, pend[x][rd][i].t, pend[x][rd][i].bufferable,
                               pend[x][rd][i].excl))
          return;
        pend[x][rd].delete(i);
        if (!rd && early != null) early.answered_locally(x);
        return;
      end
    end
  endfunction

  protected function req_t req_of(bit [9:0] id, bit [63:0] addr, bit [7:0] len, bit [2:0] size,
                                  bit [1:0] burst, bit [3:0] cache);
    req_t r;
    r.id = id;
    r.device = !cache[1];
    r.t = $time;
    r.addr = addr;
    r.len = len;
    aou_axi_txn::span_of(addr, len, size, burst, r.lo, r.hi);
    return r;
  endfunction

  task run_phase(uvm_phase phase);
    foreach (s_vif[x]) begin
      automatic int unsigned xx = x;
      fork
        watch(xx);
      join_none
    end
  endtask

  protected task watch(int unsigned x);
    forever begin
      @(s_vif[x].mon_cb);
      if (s_vif[x].mon_cb.resetn !== 1'b1) begin
        flush_port(x);
        continue;
      end
      check_invalid(x);
      note_hold(x, 1'b0, s_vif[x].mon_cb.awvalid === 1'b1 && s_vif[x].mon_cb.awready === 1'b0,
                s_vif[x].mon_cb.awid);
      note_hold(x, 1'b1, s_vif[x].mon_cb.arvalid === 1'b1 && s_vif[x].mon_cb.arready === 1'b0,
                s_vif[x].mon_cb.arid);
      if (s_vif[x].mon_cb.awvalid === 1'b1 && s_vif[x].mon_cb.awready === 1'b1) begin
        req_t q = req_of(s_vif[x].mon_cb.awid, s_vif[x].mon_cb.awaddr, s_vif[x].mon_cb.awlen,
                         s_vif[x].mon_cb.awsize, s_vif[x].mon_cb.awburst, s_vif[x].mon_cb.awcache);
        q.bufferable = s_vif[x].mon_cb.awcache[0];
        q.excl = s_vif[x].mon_cb.awlock;
        pend[x][0].push_back(q);
      end
      if (s_vif[x].mon_cb.arvalid === 1'b1 && s_vif[x].mon_cb.arready === 1'b1)
        pend[x][1].push_back(req_of(s_vif[x].mon_cb.arid, s_vif[x].mon_cb.araddr,
                                    s_vif[x].mon_cb.arlen, s_vif[x].mon_cb.arsize,
                                    s_vif[x].mon_cb.arburst, s_vif[x].mon_cb.arcache));
      if (s_vif[x].mon_cb.bvalid === 1'b1 && s_vif[x].mon_cb.bready === 1'b1)
        answered(x, 1'b0, s_vif[x].mon_cb.bid);
      if (s_vif[x].mon_cb.rvalid === 1'b1 && s_vif[x].mon_cb.rready === 1'b1 &&
          s_vif[x].mon_cb.rlast === 1'b1)
        answered(x, 1'b1, s_vif[x].mon_cb.rid);
    end
  endtask

  // No S port may accept a request or give read data under an invalid lane
  // select (FEAT-R32), judged once per port and episode. Only 2- and 3-RP
  // builds have an invalid select. The mirror is decoded once per core cycle,
  // by the first port's watcher to run.
  protected function void check_invalid(int unsigned x);
    if (!(n_rp inside {2, 3})) return;
    if (dec_t != $time) begin
      dec_t = $time;
      decode();
    end
    if (!invalid) begin
      r32_seen[x] = 1'b0;
      r32_bad[x] = 1'b0;
      return;
    end
    if (apb_vif == null)
      `uvm_fatal(get_type_name(), "an invalid lane select needs apb_vif to be judged (FEAT-R32)")
    if (apb_vif.mon_cb.psel !== 1'b0) return;
    if (!r32_seen[x]) begin
      r32_seen[x] = 1'b1;
      aou_rule_log::check("FEAT-R32", get_type_name());
    end
    if (r32_bad[x] || !(s_vif[x].mon_cb.awready === 1'b1 || s_vif[x].mon_cb.wready === 1'b1 ||
                        s_vif[x].mon_cb.arready === 1'b1 || s_vif[x].mon_cb.rvalid === 1'b1))
      return;
    r32_bad[x] = 1'b1;
    bad("FEAT-R32", $sformatf({"port %0d drives AWREADY/WREADY/ARREADY/RVALID = %0b%0b%0b%0b ",
                               "under an invalid lane select"}, x, s_vif[x].mon_cb.awready,
                              s_vif[x].mon_cb.wready, s_vif[x].mon_cb.arready,
                              s_vif[x].mon_cb.rvalid));
  endfunction

  protected function void flush_port(int unsigned x);
    foreach (pend[x][rd]) begin
      pend[x][rd].delete();
      w_cnt[x][rd].delete();
      w_orig[x][rd].delete();
      sent[x][rd].delete();
      held[x][rd] = 1'b0;
    end
  endfunction

  // Reset contract: every transaction is gone and the remap tables empty.
  function void reset_flush();
    for (int unsigned x = 0; x < AOU_RP_MAX; x++) flush_port(x);
    last_m = null;
    wd_half = -1;
    wd_rps = '0;
    wd_wide = 1'b0;
  endfunction

  // ---- Coverage ---------------------------------------------------------
  protected function void sample_req(int unsigned x, bit rd);
    cv_dir = int'(rd);
    cv_port = x;
    cv_lane = lane_q[x];
    cv_route = !en ? 0 : merged(x) ? 3 : (lane_q[x] == x) ? 1 : 2;
    cg_rp_map_req.sample();
    fc_req.sample(cv_dir, cv_port, cv_lane, cv_route);
    if (map_raw != cov_map || dest_raw != cov_dest || (model != null &&
        model.lnk.epoch != cov_epoch)) begin
      cov_map = map_raw;
      cov_dest = dest_raw;
      if (model != null) cov_epoch = model.lnk.epoch;
      perm_lanes = '0;
      perm_done = 1'b0;
      sample_cfg();
    end
    sample_perm(x);
  endfunction

  // The DEST_RP permutation, once every lane of the build has carried one of
  // the DUT's requests under it (FEAT-R29 has judged each of them).
  protected function void sample_perm(int unsigned x);
    bit [AOU_RP_MAX-1:0] seen = '0;
    int unsigned v = 0;
    if (perm_done || n_rp < 2 || lane_q[x] >= AOU_RP_MAX) return;
    perm_lanes[lane_q[x]] = 1'b1;
    for (int unsigned l = 0; l < n_rp; l++) if (!perm_lanes[l]) return;
    perm_done = 1'b1;
    for (int unsigned l = 0; l < n_rp; l++) begin
      if (dest_q[l] >= n_rp || seen[dest_q[l]]) return;
      seen[dest_q[l]] = 1'b1;
      v += dest_q[l] << (2 * l);
    end
    cv_perm = int'(256 * n_rp + v);
    cg_rp_map_dest.sample();
    fc_dest.sample(cv_perm);
  endfunction

  protected function void sample_cfg();
    int unsigned groups = 0;
    int unsigned big = 0;
    bit moved = 1'b0;
    bit mixed = 1'b0;
    bit narrow_rem = 1'b0;
    bit wide_rem = 1'b0;
    cv_wide = 0;
    for (int unsigned l = 0; l < AOU_RP_MAX; l++) begin
      if (on_lane[l] > 1) groups++;
      if (on_lane[l] > big) big = on_lane[l];
    end
    for (int unsigned x = 0; x < n_rp; x++) begin
      if (lane_q[x] != x) moved = 1'b1;
      if (en && lane_q[x] < n_rp && rp_bytes[x] > rp_bytes[lane_q[x]]) cv_wide = 1;
      for (int unsigned y = 0; y < n_rp; y++)
        if (y != x && lane_q[y] == lane_q[x] && rp_bytes[y] != rp_bytes[x]) mixed = 1'b1;
    end
    for (int unsigned l = 0; l < AOU_RP_MAX; l++) begin
      int unsigned w = 0;
      if (on_lane[l] == 0 || dest_q[l] >= peer_rp) continue;
      for (int unsigned x = 0; x < n_rp; x++)
        if (lane_q[x] == l && rp_bytes[x] > w) w = rp_bytes[x];
      if (rem_bytes[dest_q[l]] < w) narrow_rem = 1'b1;
      if (rem_bytes[dest_q[l]] > w) wide_rem = 1'b1;
    end
    cv_remote = 2 * int'(wide_rem) + int'(narrow_rem);
    if (!en) cv_shape = (map_raw[8:1] == 8'he4) ? 0 : 1;
    else if (groups == 2) cv_shape = 7;
    else if (groups == 1) cv_shape = 2 + big;
    else cv_shape = moved ? 3 : 2;
    cv_pair = 10 * int'(n_rp) + int'(peer_rp);
    cv_merge = int'(groups != 0);
    cv_width = (groups == 0) ? 0 : mixed ? 2 : 1;
    cg_rp_map_cfg.sample();
    fc_cfg.sample(cv_shape, cv_pair, cv_merge, cv_width, cv_wide, cv_remote);
  endfunction

  // cg_rp_map_hold, in the first cycle of a hold. The requests outstanding are
  // those accepted at the pins and not yet answered there, sent or not.
  protected function void note_hold(int unsigned x, bit rd, bit hold, bit [9:0] id);
    int unsigned n[int];
    bit was = held[x][rd];
    held[x][rd] = hold;
    if (!hold || was || !merged(x)) return;
    foreach (pend[x][rd][i]) n[int'(pend[x][rd][i].id)]++;
    foreach (sent[x][rd][k]) if (sent[x][rd][k] != 0) n[k] += sent[x][rd][k];
    if (n.exists(int'(id)) && n[int'(id)] >= AOU_T1_S_MO_CNT[x][rd]) cv_full = 1;
    else if (!n.exists(int'(id)) && n.size() >= AOU_T1_S_MO_CNT[x][rd]) cv_full = 0;
    else return;
    cv_dir = int'(rd);
    cv_own = aou_t1_mo_own(x, int'(rd), 1'b1);
    cg_rp_map_hold.sample();
    fc_hold.sample(cv_dir, cv_full, cv_own);
  endfunction

  // cg_rp_map_wdata. The DUT's messages arrive in the order they start, so a
  // WriteData of another half-flit closes the one before.
  protected function void note_wdata(aou_msg m);
    aou_msg_wdata w;
    int l = lane_of_wire(int'(m.rp));
    int half;
    if (!$cast(w, m) || m.start_flit < 0) return;
    half = 2 * m.start_flit + m.start_granule / AOU_HALF_G;
    if (half != wd_half) close_half();
    wd_half = half;
    wd_rps[m.rp] = 1'b1;
    if (l >= 0 && l < int'(n_rp) && aou_dl_bits(w.dlength) / 8 > rp_bytes[l]) wd_wide = 1'b1;
  endfunction

  protected function void close_half();
    if (wd_wide) begin
      cv_wide_half = int'($countones(wd_rps) > 1);
      cg_rp_map_wdata.sample();
      fc_wdata.sample(cv_wide_half);
    end
    wd_rps = '0;
    wd_wide = 1'b0;
  endfunction

  function void extract_phase(uvm_phase phase);
    close_half();
  endfunction

  function void report_phase(uvm_phase phase);
    decode();
    `uvm_info(get_type_name(), $sformatf(
              {"mapping %s (ASYMMETRIC_RP_PROC_CON %0h, DEST_RP %0h): %0d WriteReq (%0d merged), ",
               "%0d ReadReq (%0d merged) matched to their ports, %0d errors"},
              en ? "enabled" : "disabled", map_raw, dest_raw, n_req[0], n_merged[0], n_req[1],
              n_merged[1], n_bad), UVM_LOW)
  endfunction
endclass
