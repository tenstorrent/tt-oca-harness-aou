// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The shape of every burst the DUT's M ports issue for the remote die's
// requests: the splitter (MAS 3.6) and the aggregator (MAS 3.8), in every test,
// from the requests the remote die sends (L3 ap_tx_msg: the wire RP is the DUT
// RP that receives it), the M-port bursts (the local subordinates) and the
// register mirror (AXI_SPLIT_TR_RPn, AOU_CON0.RPn_AXI_AGGREGATOR_EN, read when
// the request is sent: both are static configuration).
//
// Per RP, direction and ID the M-port bursts of a request come in request
// order (one manager-side ID, sub-bursts issued back to back; MAS 3.6.2), so
// each request queues the bursts it must become and each M-port burst takes
// the head of its queue:
//   FEAT-R01: no M-port burst is longer than MAX_AxBURSTLEN + 1 beats, unless
//             it is an exclusive access, which has at most 16 (AXI4 A7.2.4),
//             or a Non-modifiable one (AxCACHE[1]=0) of at most 16 beats;
//   FEAT-R02: a request of n beats at the RP's width becomes
//             ceil(n / (MAX_AxBURSTLEN + 1)) bursts, each of MAX_AxBURSTLEN + 1
//             beats but the last, the first at the request's address and each
//             next one where the previous ended; an exclusive request (AXI4
//             A7.2.5), and a Non-modifiable one of at most 16 beats (AXI4
//             A4.3.1: only a longer one may be broken up), become one burst
//             whatever the limit;
//   FEAT-R03: with the aggregator on, an eligible narrow sub-burst of more
//             than one beat (of a modifiable, non-exclusive request) is
//             promoted to the bus width, its length the number of bus-wide
//             beats its bytes touch from its start (MAS 3.8.2, 3.8.3);
//   FEAT-R04: every other sub-burst (aggregator off, one beat, already the bus
//             width, a request that is not modifiable or is exclusive) reaches
//             the M port with its own address, size and length.
// A request wider than the RP is first cut into RP-wide beats (MAS 3.6.1,
// 3.6.2: the splitter counts beats at the manager port's width): a read from
// the RP-wide beat that holds its start address, which it keeps, a write from
// the start of its first remote beat (MAS "Data width converter"). A request to the R/B
// response error debug address is never split or aggregated (MAS 7.2.4) and is
// left to aou_t1_dbg_fifo_chk. Queues are bounded by the requests in service.
// need_from/need_to (bytes, 0: off) state a test's intent: a run must promote
// at least one narrow burst of that beat size on an RP of that width (plan
// 17.2); otherwise it is an error at the end.
// Coverage: env.cg_split per request (aou_t1_mshape_fc_bins.svh).
// Coverage: env.cg_conv, a remote request that takes another of an RP's three
// width-conversion slots than the request of its direction and ID before it,
// which the M port has not finished yet: the DUT must keep the two in order
// across the slots (MAS "Width Adaptation Paths": a read's slot follows its
// ARSIZE, a write's the DLENGTH of its WriteData). A write is taken when
// its first WriteData message is sent, since that chooses its slot; WriteData
// carries no ID, so it goes to the RP's writes in request order.
// n_bursts() tells aou_t1_attr_chk how many M-port bursts a request has.
// pieces_done() tells aou_t1_crd_flow_chk how many bursts of the request in
// progress on an RP, direction and ID have completed: the DUT answers the
// request only after its last burst (MAS "Response Reassembly").
//   FEAT-R33: every M-port burst belongs to a remote request on its RP,
//             direction and ID, and every burst a request predicts is issued.
//             The DUT answers a remote request only after its last M-port
//             burst, so once the end-of-test drain has every request answered
//             a burst still expected was never issued (the DUT answered without
//             the access, used another ID or RP, or issued fewer bursts). Every
//             core reset empties the queues and ends a give-up; a test that
//             gave up its traffic after reporting a hang (gave_up,
//             env.abort_traffic()) and did not reset since, or that ends with
//             traffic outstanding, has its failure reported already, so the
//             leftovers are only counted then (check_left()).
`uvm_analysis_imp_decl(_msh_rem)

class aou_t1_mshape_chk extends uvm_component;
  `uvm_component_utils(aou_t1_mshape_chk)

  uvm_analysis_imp_msh_rem #(aou_msg, aou_t1_mshape_chk) rem_msg_imp;   // L3 ap_tx_msg
  uvm_analysis_imp #(aou_axi_txn, aou_t1_mshape_chk)     mport_imp;     // M-port subordinates

  aou_core            rm;
  aou_t1_dbg_fifo_chk dbg;       // the debug window of an RP
  int unsigned        n_rp = 1;
  int unsigned        rp_bytes[4] = '{default: 64};
  int unsigned        need_from = 0;
  int unsigned        need_to = 0;
  bit                 gave_up = 1'b0;   // the test abandoned its traffic (abort_traffic())

  typedef struct {
    bit [63:0] addr;
    bit [2:0]  size;
    bit [7:0]  len;
    bit [2:0]  nsize;    // the size before the aggregator
    int unsigned bytes;  // the request's bytes it carries: its beats before the aggregator
    bit        last;     // the request's last burst
    int        agg;      // what the aggregator does with it (fc bins AGG)
    bit        exact;    // compare the address exactly (else at its size)
    bit        aw_seen;  // its AW has been accepted (aw_taken())
    bit        down;     // the downsizer cut its request's beats
    bit        several;  // its request became more than one burst
    int unsigned rq;     // its request's number (n_req)
  } exp_t;
  protected exp_t exp_q[4][2][int][$];   // [rp][rd][id]
  // Bursts of the request in progress completed, per [rp][rd][id]; 0 between
  // requests.
  protected int unsigned done_pc[4][2][1024];
  protected int unsigned n_req;
  protected int unsigned n_m;
  protected int unsigned n_bad;
  protected int unsigned n_stray;   // M-port bursts no remote request predicts (judged ports)
  protected int unsigned n_promoted[string];
  // Downsized remote reads, by the RP-wide beats their first remote beat takes
  // (1 to 4). A test that aims at a short first beat reads it.
  int unsigned n_first[5];

  protected int cv_dir;
  protected int cv_limit;
  protected int cv_subs;
  protected int cv_start;
  protected int cv_agg;
  protected int cv_down;
  protected int cv_prom;     // width and beat size of a promoted request, else -1
  protected int cv_first;    // ratio and first remote beat of a downsized read, else -1
  // cg_conv: per RP, the writes whose WriteData is not all sent (first: none
  // sent yet) and WriteData sent ahead of its request; per ID, the slot of the
  // latest request.
  typedef struct {
    int          id;
    int unsigned rq;     // 0: a debug window access, which reaches no slot's M-port side
    int unsigned left;   // WriteData messages still to come
    bit          first;
  } wr_t;
  protected wr_t      wr_q[4][$];
  protected bit [1:0] wd_q[4][$];
  protected bit [1:0] slot_of[4][2][1024];
  protected int cv_c_dir;
  protected int cv_c_wd;
  protected int cv_c_pair;
  covergroup cg_conv;
    cp_dir: coverpoint cv_c_dir {
      `AOU_T1_MSHAPE_FC_DIR(AOU_FC_CG)
    }
    cp_width: coverpoint cv_c_wd {
      `AOU_T1_MSHAPE_FC_WIDTH(AOU_FC_CG)
    }
    cp_slots: coverpoint cv_c_pair {
      `AOU_T1_MSHAPE_FC_SLOTS(AOU_FC_CG)
    }
    x_conv: cross cp_dir, cp_width, cp_slots;
  endgroup
  aou_fc_group fc_conv;

  covergroup cg_split;
    cp_dir: coverpoint cv_dir {
      `AOU_T1_MSHAPE_FC_DIR(AOU_FC_CG)
    }
    cp_limit: coverpoint cv_limit {
      `AOU_T1_MSHAPE_FC_LIMIT(AOU_FC_CG)
    }
    cp_subs: coverpoint cv_subs {
      `AOU_T1_MSHAPE_FC_SUBS(AOU_FC_CG)
    }
    cp_start: coverpoint cv_start {
      `AOU_T1_MSHAPE_FC_START(AOU_FC_CG)
    }
    cp_agg: coverpoint cv_agg {
      `AOU_T1_MSHAPE_FC_AGG(AOU_FC_CG)
    }
    cp_down: coverpoint cv_down {
      `AOU_T1_MSHAPE_FC_DOWN(AOU_FC_CG)
    }
    cp_prom: coverpoint cv_prom {
      `AOU_T1_MSHAPE_FC_PROM(AOU_FC_CG)
    }
    cp_first: coverpoint cv_first {
      `AOU_T1_MSHAPE_FC_FIRST(AOU_FC_CG)
    }
    x_prom: cross cp_dir, cp_prom;
    x_split: cross cp_dir, cp_limit, cp_subs;
    x_start: cross cp_dir, cp_start, cp_subs;
    x_agg: cross cp_dir, cp_agg;
    x_agg_subs: cross cp_dir, cp_agg, cp_subs;
    x_down: cross cp_dir, cp_down, cp_subs;
    x_start_agg: cross cp_dir, cp_start, cp_agg;
    x_start_down: cross cp_dir, cp_start, cp_down;
  endgroup
  aou_fc_group fc_split;

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    rem_msg_imp = new("rem_msg_imp", this);
    mport_imp = new("mport_imp", this);
    cg_split = new();
    cg_conv = new();
    db = aou_fc_db::get();
    fc_conv = db.group("env.cg_conv", fresh);
    if (fresh) begin
      p = fc_conv.cp("cp_dir"); `AOU_T1_MSHAPE_FC_DIR(AOU_FC_REG)
      p = fc_conv.cp("cp_width"); `AOU_T1_MSHAPE_FC_WIDTH(AOU_FC_REG)
      p = fc_conv.cp("cp_slots"); `AOU_T1_MSHAPE_FC_SLOTS(AOU_FC_REG)
      void'(fc_conv.add_cross("x_conv", "cp_dir cp_width cp_slots"));
      fc_conv.plan("8.13", "x_conv");
    end
    fc_split = db.group("env.cg_split", fresh);
    if (fresh) begin
      p = fc_split.cp("cp_dir"); `AOU_T1_MSHAPE_FC_DIR(AOU_FC_REG)
      p = fc_split.cp("cp_limit"); `AOU_T1_MSHAPE_FC_LIMIT(AOU_FC_REG)
      p = fc_split.cp("cp_subs"); `AOU_T1_MSHAPE_FC_SUBS(AOU_FC_REG)
      p = fc_split.cp("cp_start"); `AOU_T1_MSHAPE_FC_START(AOU_FC_REG)
      p = fc_split.cp("cp_agg"); `AOU_T1_MSHAPE_FC_AGG(AOU_FC_REG)
      p = fc_split.cp("cp_down"); `AOU_T1_MSHAPE_FC_DOWN(AOU_FC_REG)
      p = fc_split.cp("cp_prom"); `AOU_T1_MSHAPE_FC_PROM(AOU_FC_REG)
      p = fc_split.cp("cp_first"); `AOU_T1_MSHAPE_FC_FIRST(AOU_FC_REG)
      void'(fc_split.add_cross("x_prom", "cp_dir cp_prom"));
      p = fc_split.add_cross("x_split", "cp_dir cp_limit cp_subs");
      `AOU_T1_MSHAPE_FC_X_SPLIT(AOU_FC_REG)
      void'(fc_split.add_cross("x_start", "cp_dir cp_start cp_subs"));
      void'(fc_split.add_cross("x_agg", "cp_dir cp_agg"));
      p = fc_split.add_cross("x_agg_subs", "cp_dir cp_agg cp_subs");
      `AOU_T1_MSHAPE_FC_X_AGG_SUBS(AOU_FC_REG)
      p = fc_split.add_cross("x_down", "cp_dir cp_down cp_subs");
      `AOU_T1_MSHAPE_FC_X_DOWN(AOU_FC_REG)
      // An unaligned request through the aggregator and the downsizer.
      void'(fc_split.add_cross("x_start_agg", "cp_dir cp_start cp_agg"));
      void'(fc_split.add_cross("x_start_down", "cp_dir cp_start cp_down"));
      fc_split.plan("7.11", "x_start_agg", "*,unaligned,*");
      fc_split.plan("7.11", "x_start_down", "*,unaligned,*");
      fc_split.plan("7.11", "cp_first");
      fc_split.plan("15.1", "cp_subs", "one");
      fc_split.plan("15.2", "x_split", "wr,*,two");
      fc_split.plan("15.3", "x_split", "wr,*,few");
      fc_split.plan("15.4", "x_split", "rd,*,two");
      fc_split.plan("15.5", "x_split", "rd,*,few");
      fc_split.plan("15.2 15.6", "x_split", "wr,b16,two");
      fc_split.plan("15.4 15.7", "x_split", "rd,b16,two");
      fc_split.plan("15.2 15.8", "x_split", "wr,b8,two");
      fc_split.plan("15.4 15.9", "x_split", "rd,b8,two");
      fc_split.plan("15.17", "x_down", "*,down,two|few");
      fc_split.plan("17.1", "cp_agg", "off");
      fc_split.plan("17.2 17.4", "x_agg", "wr,promoted");
      fc_split.plan("17.7 17.8", "x_agg", "rd,promoted");
      fc_split.plan("17.2", "x_prom", "wr,*");
      fc_split.plan("17.2 17.3", "x_prom", "wr,w1024_b32");
      fc_split.plan("17.7", "x_prom", "rd,*");
      fc_split.plan("17.11", "cp_agg", "single");
      fc_split.plan("17.12", "cp_agg", "full");
      fc_split.plan("17.15", "x_agg", "*,attr");
    end
  endfunction

  protected function uvm_reg_data_t mirror(string rg, string f);
    uvm_reg r;
    if (rm == null) return 0;
    r = rm.get_reg_by_name(rg);
    return (r == null) ? 0 : r.get_field_by_name(f).get_mirrored_value();
  endfunction

  function int unsigned limit(int unsigned x, bit rd);
    if (rm == null) return 16;
    return int'(mirror($sformatf("axi_split_tr_rp%0d", x),
                       rd ? "max_arburstlen" : "max_awburstlen")) + 1;
  endfunction

  function bit agg_on(int unsigned x);
    return mirror("aou_con0", $sformatf("rp%0d_axi_aggregator_en", x)) != 0;
  endfunction

  // The M-port bursts of x's request of this direction and ID in progress
  // that have completed, before its last: 0 when none is in progress.
  function int unsigned pieces_done(int unsigned x, bit rd, bit [9:0] id);
    return x < 4 ? done_pc[x][rd][id] : 0;
  endfunction

  // A request of n beats at the RP's width that the splitter must not cut
  // (FEAT-R02): exclusive, or Non-modifiable and at most 16 beats.
  static function bit whole(bit lock, bit [3:0] cache, int unsigned n);
    return lock || (!cache[1] && n <= 16);
  endfunction

  // A remote request to RP x's R/B response error debug address (MAS 7.2.4). The
  // decode follows the width conversion, where a read keeps its start address,
  // so only a read of the exact address is one. Any write that starts in its 128
  // bytes is taken for one.
  protected function bit to_window(int unsigned x, bit rd, bit [63:0] addr);
    bit en;
    return dbg != null && (rd ? addr : align(addr, 7)) == dbg.window_of(x, en) && en;
  endfunction

  // The RP-wide beats (AxSIZE wsz) the downsizer makes of a wider request of
  // `beats` beats: all those of its remote beats, but for a read none before the
  // one that holds its start address.
  static function int unsigned cut_beats(bit rd, bit [63:0] addr, int unsigned size,
                                         int unsigned wsz, int unsigned beats);
    int unsigned n = beats << (size - wsz);
    return rd ? n - 32'((addr - align(addr, size)) >> wsz) : n;
  endfunction

  // The M-port bursts the splitter makes of a remote request of this size and
  // length on RP x (FEAT-R02): one for a request it must not cut (whole()) and
  // for one to the debug address, else as many as its beats, counted at the RP's
  // width when it is wider, need at the split length.
  function int unsigned n_bursts(int unsigned x, bit rd, bit lock, bit [3:0] cache,
                                 bit [63:0] addr, int unsigned size, int unsigned beats);
    int unsigned wsz = $clog2(rp_bytes[x]);
    int unsigned per = limit(x, rd);
    if (to_window(x, rd, addr)) return 1;
    if (size > wsz) beats = cut_beats(rd, addr, size, wsz, beats);
    return whole(lock, cache, beats) ? 1 : (beats + per - 1) / per;
  endfunction

  static function bit [63:0] align(bit [63:0] a, int unsigned sz);
    return a & ~((64'd1 << sz) - 64'd1);
  endfunction

  // Request rq of this ID on RP x takes `slot` (0, 1, 2: the 256, 512 and
  // 1024-bit remote width): coverage when its predecessor took another one and
  // still has a burst to finish at the M port.
  protected function void note_slot(int unsigned x, bit rd, int id, int unsigned rq,
                                    bit [1:0] slot);
    bit [1:0] was = slot_of[x][rd][id];
    slot_of[x][rd][id] = slot;
    if (was == slot || !exp_q[x][rd].exists(id) || exp_q[x][rd][id].size() == 0) return;
    if (exp_q[x][rd][id][0].rq >= rq || aou_unjudged::off(AOU_UJ_M, x)) return;
    cv_c_dir = int'(rd);
    cv_c_wd = int'(rp_bytes[x]);
    cv_c_pair = int'(was) * 3 + int'(slot);
    cg_conv.sample();
    fc_conv.sample(cv_c_dir, cv_c_wd, cv_c_pair);
  endfunction

  // Give the WriteData sent on RP x to its writes, in order.
  protected function void pair_wdata(int unsigned x);
    while (wr_q[x].size() != 0 && wd_q[x].size() != 0) begin
      bit [1:0] dl = wd_q[x].pop_front();
      if (wr_q[x][0].first && wr_q[x][0].rq != 0)
        note_slot(x, 1'b0, wr_q[x][0].id, wr_q[x][0].rq, dl);
      wr_q[x][0].first = 1'b0;
      wr_q[x][0].left--;
      if (wr_q[x][0].left == 0) void'(wr_q[x].pop_front());
    end
  endfunction

  // A request the remote die sent: queue the M-port bursts it must become.
  function void write_msh_rem(aou_msg m);
    aou_msg_req q;
    bit          rd;
    int unsigned x = 32'(m.rp);
    int unsigned wsz;
    int unsigned s;
    int unsigned n;
    int unsigned per;
    int unsigned subs;
    bit          on;
    bit          elig;
    bit          down;
    int          first = -1;
    bit [63:0]   start;
    if (x >= n_rp) return;
    if (m.msg_type inside {AOU_MT_WDATA, AOU_MT_WDATAF}) begin
      aou_msg_wdata w;
      if (!$cast(w, m)) return;
      wd_q[x].push_back(w.dlength);
      pair_wdata(x);
      return;
    end
    if (!(m.msg_type inside {AOU_MT_WREQ, AOU_MT_RREQ}) || !$cast(q, m)) return;
    rd = m.msg_type == AOU_MT_RREQ;
    if (to_window(x, rd, q.addr)) begin
      if (!rd) begin
        wr_q[x].push_back('{int'(q.id), 0, 32'(q.len) + 1, 1'b1});
        pair_wdata(x);
      end
      return;
    end
    wsz = $clog2(rp_bytes[x]);
    s = 32'(q.size);
    n = int'(q.len) + 1;
    start = q.addr;
    down = s > wsz;
    if (down) begin
      // The downsizer cuts every remote beat into RP-wide beats. A read keeps
      // its start address and takes no beat below it; a write starts at the
      // remote beat that holds its first byte (the bytes before the request's
      // start carry no strobes).
      n = cut_beats(rd, q.addr, s, wsz, n);
      if (rd) begin
        first = n - (int'(q.len) << (s - wsz));
        n_first[first]++;
        first += 8 * int'(s - wsz);
      end else start = align(q.addr, s);
      s = wsz;
    end
    per = limit(x, rd);
    subs = n_bursts(x, rd, q.lock, q.cache, q.addr, 32'(q.size),
                    32'(q.len) + 1);
    on = agg_on(x);
    elig = q.cache[1] && !q.lock;
    n_req++;
    for (int unsigned i = 0; i < subs; i++) begin
      exp_t e;
      int unsigned cb = (i == subs - 1) ? n - i * per : per;
      bit [63:0] a = (i == 0) ? start : align(start, s) + 64'(i * per) * (64'd1 << s);
      e.last = i == subs - 1;
      e.aw_seen = 1'b0;
      e.down = down;
      e.several = subs > 1;
      e.rq = n_req;
      e.nsize = 3'(s);
      e.bytes = cb << s;
      e.agg = !on ? 0 : !elig ? 4 : (s >= wsz) ? 3 : (cb == 1) ? 2 : 1;
      if (e.agg == 1) begin
        bit [63:0] end_b = align(a, s) + 64'(cb) * (64'd1 << s);
        e.addr = a;
        e.size = 3'(wsz);
        e.len = 8'((end_b - align(a, wsz) + 64'(rp_bytes[x]) - 1) / 64'(rp_bytes[x]) - 1);
        e.exact = 1'b0;
      end else begin
        e.addr = a;
        e.size = 3'(s);
        e.len = 8'(cb - 1);
        e.exact = 1'b1;
      end
      exp_q[x][rd][int'(q.id)].push_back(e);
      `uvm_info(get_type_name(), $sformatf(
          "RP%0d %s ID %0h request addr %0h size %0d len %0d: expect addr %0h size %0d len %0d",
          x, rd ? "read" : "write", q.id, q.addr, q.size, q.len, e.addr, e.size, e.len),
          UVM_HIGH)
    end
    // No coverage on an M port a test has given up on until its reset (aou_unjudged).
    if (!aou_unjudged::off(AOU_UJ_M, x))
      sample(rd, per, subs, align(q.addr, int'(q.size)) != q.addr, !on ? 0 : !elig ? 4 :
             (s >= wsz) ? 3 : (n == 1) ? 2 : 1,
             !down ? 0 : (int'(q.len) + 1 <= per) ? 1 : 2, int'((wsz - 5) * 8 + s), first);
    if (rd) note_slot(x, 1'b1, int'(q.id), n_req, aou_dl_for_size(q.size));
    else begin
      wr_q[x].push_back('{int'(q.id), n_req, 32'(q.len) + 1, 1'b1});
      pair_wdata(x);
    end
  endfunction

  protected function void sample(bit rd, int unsigned per, int unsigned subs, bit unal, int agg,
                                 int down, int prom, int first);
    cv_dir = int'(rd);
    cv_limit = int'(per);
    cv_subs = int'(subs);
    cv_start = int'(unal);
    cv_agg = agg;
    cv_down = down;
    cv_prom = (agg == 1) ? prom : -1;
    cv_first = first;
    cg_split.sample();
    fc_split.sample(cv_dir, cv_limit, cv_subs, cv_start, cv_agg, cv_down, cv_prom,
                    cv_first);
  endfunction

  // A broken rule on RP x's M port (logged only, and not counted, while a test
  // has given up on it, aou_unjudged).
  protected function void bad(int unsigned x, string rule, string msg);
    if (!aou_unjudged::off(AOU_UJ_M, x)) n_bad++;
    `AOU_UJ_RULE_ERROR(rule, AOU_UJ_M, x, ({rule, ": ", msg}))
  endfunction

  // An M-port burst completed: it is the head of its request's queue.
  function void write(aou_axi_txn t);
    bit rd = t.dir == AOU_AXI_RD;
    int unsigned x = t.rp;
    int unsigned per;
    exp_t e;
    if (t.aborted || x >= n_rp) return;
    n_m++;
    `uvm_info(get_type_name(), $sformatf("RP%0d M-port %s ID %0h addr %0h size %0d len %0d", x,
                                         rd ? "read" : "write", t.id, t.addr, t.size, t.len),
              UVM_HIGH)
    per = limit(x, rd);
    aou_rule_log::check("FEAT-R01", get_type_name());
    // An exclusive burst has at most 16 beats; a Non-modifiable one may be
    // longer than the limit when it has at most 16 (kept whole, FEAT-R02).
    if (t.beats() > (t.lock ? 16 : (!t.cache[1] && per < 16) ? 16 : per)) begin
      bit en;
      if (!(dbg != null && (rd ? t.addr : align(t.addr, 7)) == dbg.window_of(x, en) && en))
        bad(x, "FEAT-R01", $sformatf("RP%0d M-port %sburst of %0d beats, MAX_%sBURSTLEN=%0d: %s", x,
                                  t.lock ? "exclusive " : !t.cache[1] ? "Non-modifiable " : "",
                                  t.beats(), rd ? "AR" : "AW", per - 1, t.convert2string()));
    end
    if (!exp_q[x][rd].exists(int'(t.id)) || exp_q[x][rd][int'(t.id)].size() == 0) begin
      // A request in the debug window queues nothing (whether or not the
      // window was enabled when it was sent), and a burst of a request that a
      // reset flushed is dropped by the M-port monitor with the bus.
      bit en;
      if (dbg != null && (rd ? t.addr : align(t.addr, 7)) == dbg.window_of(x, en)) return;
      // The first 8 are reported one by one and the total at the end of the
      // test; one on a given-up port is only logged and not counted.
      aou_rule_log::check("FEAT-R33", get_type_name());
      if (aou_unjudged::off(AOU_UJ_M, x) || ++n_stray <= 8)
        bad(x, "FEAT-R33", $sformatf("RP%0d M-port %s burst no remote request predicts: %s", x,
                                  rd ? "read" : "write", t.convert2string()));
      else n_bad++;
      return;
    end
    e = exp_q[x][rd][int'(t.id)].pop_front();
    done_pc[x][rd][t.id] = e.last ? 0 : done_pc[x][rd][t.id] + 1;
    if (exp_q[x][rd][int'(t.id)].size() == 0) exp_q[x][rd].delete(int'(t.id));
    aou_rule_log::check(e.agg == 1 ? "FEAT-R03" : "FEAT-R04", get_type_name());
    aou_rule_log::check("FEAT-R02", get_type_name());
    if (t.size != e.size || t.len != e.len ||
        (e.exact ? t.addr != e.addr :
                   align(t.addr, 32'(e.size)) != align(e.addr, 32'(e.size)))) begin
      string rule = e.agg == 1 ? "FEAT-R03" : (t.size != e.size) ? "FEAT-R04" : "FEAT-R02";
      bad(x, rule, $sformatf({"RP%0d %s ID %0h: M-port burst addr %0h size %0d len %0d, expected ",
                           "addr %0h size %0d len %0d (split length %0d, aggregator %s)"}, x,
                          rd ? "read" : "write", t.id, t.addr, t.size, t.len, e.addr, e.size,
                          e.len, per, e.agg == 0 ? "off" : e.agg == 1 ? "promotes it" :
                          "passes it"));
    end else if (e.agg == 1) begin
      string k = $sformatf("%0d->%0d", 1 << e.nsize, rp_bytes[x]);
      n_promoted[k] = n_promoted.exists(k) ? n_promoted[k] + 1 : 1;
    end
  endfunction

  // Read-only view of this checker's model for the port coverage, which needs
  // it at the M-port AW handshake, before the burst completes: what the
  // aggregator does with the queued burst of RP x, direction rd and ID id that
  // has this M-port geometry (fc bins AGG: 0 off, 1 promoted, 2-4 passed
  // through), or -1 when none queued matches (a debug window access, or a
  // burst after a reset). last: it is its request's last burst. It never
  // changes the queues.
  function int verdict(int unsigned x, bit rd, int id, bit [63:0] addr, bit [2:0] size,
                       bit [7:0] len, output bit last);
    int k = find(x, rd, id, addr, size, len, 1'b0);
    last = (k < 0) ? 1'b0 : exp_q[x][rd][id][k].last;
    return (k < 0) ? -1 : exp_q[x][rd][id][k].agg;
  endfunction

  // Read-only, for the port coverage: how the request of RP x's read burst in
  // progress with this ID (the oldest queued, AXI4 A5.3) was converted: 0 left
  // as it was, 1 promoted by the aggregator, 2 cut by the downsizer; -1 when
  // none is queued. several: the splitter made more than one burst of it.
  function int read_conv(int unsigned x, int id, output bit several);
    several = 1'b0;
    if (x >= 4 || !exp_q[x][1].exists(id) || exp_q[x][1][id].size() == 0) return -1;
    several = exp_q[x][1][id][0].several;
    return exp_q[x][1][id][0].down ? 2 : (exp_q[x][1][id][0].agg == 1) ? 1 : 0;
  endfunction

  // verdict() for the burst whose AW is accepted now, marking the entry it
  // returns. Pieces the splitter cuts from one narrow request and the
  // aggregator promotes into the same bus-wide window have the same geometry,
  // and an entry leaves its queue only when its burst completes (at the B for
  // a write), so a later piece's AW can come while an earlier one is still
  // queued: the AW takes the first matching entry whose AW has not been seen.
  // bytes: the request's bytes the burst carries, counted in whole beats of the
  // size before the aggregator. skip: the bytes of the burst's first beat that
  // lie before them (a promoted burst whose first narrow beat does not start a
  // bus-wide beat).
  // Call it once per AW (the write-progress check owns it).
  function int aw_taken(int unsigned x, bit rd, int id, bit [63:0] addr, bit [2:0] size,
                        bit [7:0] len, output bit last, output int unsigned bytes,
                        output int unsigned skip);
    int k = find(x, rd, id, addr, size, len, 1'b1);
    exp_t e;
    last = 1'b0;
    bytes = 0;
    skip = 0;
    if (k < 0) return -1;
    exp_q[x][rd][id][k].aw_seen = 1'b1;
    e = exp_q[x][rd][id][k];
    last = e.last;
    bytes = e.bytes;
    skip = 32'(align(e.addr, 32'(e.nsize)) - align(e.addr, 32'(e.size)));
    return e.agg;
  endfunction

  // Index of the first queued entry of RP x, direction rd and ID id with this
  // M-port geometry (unseen: skip entries whose AW was seen), or -1.
  protected function int find(int unsigned x, bit rd, int id, bit [63:0] addr, bit [2:0] size,
                              bit [7:0] len, bit unseen);
    if (x >= 4 || !exp_q[x][rd].exists(id)) return -1;
    foreach (exp_q[x][rd][id][k]) begin
      exp_t e = exp_q[x][rd][id][k];
      if (!(unseen && e.aw_seen) && size == e.size && len == e.len &&
          (e.exact ? addr == e.addr : align(addr, 32'(e.size)) == align(e.addr, 32'(e.size))))
        return k;
    end
    return -1;
  endfunction

  // Reset contract: requests in service are lost with the core. Abandoned
  // traffic goes with them, so traffic after the reset is judged in full.
  function void reset_flush();
    foreach (exp_q[x, d]) exp_q[x][d].delete();
    done_pc = '{default: 0};
    foreach (wr_q[x]) begin
      wr_q[x].delete();
      wd_q[x].delete();
    end
    gave_up = 1'b0;
  endfunction

  // FEAT-R33 at the end of the test (the env calls it from its check_phase):
  // drained says the drain left nothing outstanding anywhere. Lists the first
  // few bursts still expected.
  function void check_left(bit drained);
    int unsigned left = 0;
    string       first = "";
    foreach (exp_q[x, d]) foreach (exp_q[x][d][id]) foreach (exp_q[x][d][id][k]) begin
      exp_t e = exp_q[x][d][id][k];
      if (++left <= 4)
        first = {first, $sformatf("; RP%0d %s ID %0h addr %0h size %0d len %0d", x,
                                  d != 0 ? "read" : "write", id, e.addr, e.size, e.len)};
    end
    if (n_stray > 8)
      `uvm_error(get_type_name(), $sformatf(
          "FEAT-R33: %0d M-port bursts in all that no remote request predicts", n_stray))
    if (gave_up || !drained) begin
      if (left != 0)
        `uvm_info(get_type_name(), $sformatf(
            "%0d M-port bursts still expected after the traffic %s (not judged)%s", left,
            gave_up ? "was abandoned" : "did not drain", first), UVM_LOW)
      return;
    end
    aou_rule_log::check("FEAT-R33", get_type_name());
    if (left == 0) return;
    aou_rule_log::fire("FEAT-R33", get_type_name());
    `uvm_error(get_type_name(), $sformatf(
        "FEAT-R33: %0d M-port bursts of answered remote requests were never issued%s%s", left,
        first, left > 4 ? "; ..." : ""))
  endfunction

  function void check_phase(uvm_phase phase);
    if (need_from == 0) return;
    if (!n_promoted.exists($sformatf("%0d->%0d", need_from, need_to)))
      `uvm_error(get_type_name(), $sformatf(
          "FEAT-R03: no narrow multi-beat %0d-byte burst on a %0d-byte RP was promoted",
          need_from, need_to))
  endfunction

  function void report_phase(uvm_phase phase);
    int unsigned left = 0;
    foreach (exp_q[x, d]) foreach (exp_q[x][d][id]) left += exp_q[x][d][id].size();
    `uvm_info(get_type_name(), $sformatf(
        {"%0d remote requests, %0d M-port bursts, %0d shape errors, %0d bursts expected and ",
         "not seen; promoted (beat bytes->RP bytes): %p"}, n_req, n_m, n_bad, left, n_promoted),
        UVM_LOW)
  endfunction
endclass
