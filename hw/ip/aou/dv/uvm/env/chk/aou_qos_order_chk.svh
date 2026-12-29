// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// TX arbitration order (MAS 3.2.1) from the requests the DUT sends (L3
// ap_rx_msg). The vseq builds a backlog behind hold_tx(), one tier at a time,
// then calls check_round() with each RP's tier and the addresses the S ports
// accepted before release_tx(). Per message class (ReadReq, WriteReq,
// WriteData), with a = first and b = last backlogged message of a tier:
// - FEAT-R11: no lower-tier message between a and b (no promotion expected).
//   For WriteData, a and b count only writes whose W data the S port had
//   also accepted before release: QoS orders requests (MAS 3.2.1), and the
//   DUT may send a lower tier's WriteData while a higher tier's open burst
//   has no beat to send yet (other RPs' bursts may go on meanwhile);
// - FEAT-R12: with a short starvation timer the lowest tier is promoted and
//   gets in between the highest tier's a and b;
// - FEAT-R14: equal tiers (round-robin) never grant one RP twice in a row
//   while the other still has a backlogged request;
// - FEAT-R13: the round really had both tiers waiting at the arbiter (a
//   backlogged lower-tier message after a), else it proves nothing.
// judge() adds three checks on ReadReq and WriteReq that need no assumption
// about what the DUT had arbitrated before release (its TX pipeline may hold
// requests granted while the TX was held). They use only the S-port handshake
// times (t_addr, and for a write also its WLAST: an AW competes once its data
// is in) and the FDI order: a request cannot have been granted before its own
// handshake, nor before any request sent ahead of it in its class (so `lb`,
// the latest handshake among them, bounds its grant from below), and an RP
// whose request was accepted `margin` cycles before that bound has a request
// at the arbiter, the oldest of its requests still unsent (each RP's buffer is
// in order, MAS 3.2.1 "the head of its buffer"):
// - FEAT-R35 (rank, Port and AXI QoS): no request is sent while another RP's
//   oldest waiting request is of a higher tier, unless the lower one may
//   already have been promoted (it was sent no earlier than the first cycle
//   its count can reach TIMER_THRESHOLD: (THRESHOLD - 1) x (RESOLUTION + 1) + 1
//   cycles after its handshake, MAS 3.2.1, less one cycle of slack against
//   sampling the handshake a cycle late). Every tier pair, so the Normal
//   tier's rank against both High and Low is fixed, and no request is
//   promoted early;
// - FEAT-R36 (round-robin): an RP is not granted twice while another RP
//   waited, at a tier no other request could beat, through both grants: in
//   ARB_MODE 0/3 any RP, in the QoS modes a High request (or every request of
//   the round on one tier, none promotable yet). Not judged across a grant
//   that may have gone to a promoted request: MAS 3.2.1 treats it as High but
//   does not say where it joins the High round-robin;
// - FEAT-R37: a request promoted by the timer is not held behind Normal or
//   Low traffic: no Normal or Low request that could not be promoted yet is
//   sent while it waits. It is High for sure THRESHOLD x (RESOLUTION + 1)
//   cycles (plus two of slack) after it entered its buffer, at the latest
//   `margin` cycles after its own handshake or the send of the request ahead
//   of it on its RP.
//   That it is granted at all is the round's progress (every request of the
//   round completes); where it joins the High round-robin is not defined
//   (MAS 3.2.1), so it is not judged. Its window is
//   narrow: the DUT grants a promoted request soon after promotion, well
//   inside the `margin` the bench must allow, so this check guards against
//   a request held back for tens of cycles, not a late cycle or two.
// `margin` (32 cycles) is the bench's choice, an interim number sized from the
// RTL: neither the MAS nor the RDL gives the latency from an S-port handshake
// to the arbiter, nor from a promotion to a grant. It is the one place to
// change the tolerance. A DUT with a deeper path would make these checks fire
// falsely. FEAT-R35 and FEAT-R36 also take an RP's next request to reach the
// arbiter as soon as the one ahead of it is granted (no refill gap in the
// buffer); FEAT-R37's entry time allows for such a gap. The timer window
// itself, (THRESHOLD - 1) x (RESOLUTION + 1) + 1 to THRESHOLD x
// (RESOLUTION + 1) cycles after acceptance (THRESHOLD 0: at once), follows
// from MAS 3.2.1 and the RDL PRIOR_TIMER text: the prescaler is shared
// by the buffer, runs while it holds a request and is not restarted when a
// request arrives, so the first tick is 1 to RESOLUTION + 1 cycles after
// acceptance (promo_min and promo_max hold the bounds). The arbiter sees only
// the head of each RP's buffer, so tier order is judged only among the RPs'
// oldest waiting requests, never within one RP: a High request behind a Low
// one on the same RP waits for it. On a build with a second request slot the
// DUT leaves that slot empty in such a cycle (MAS 3.2), so the link still
// shows the order of single grants.
// They hold while every RP has credit for its requests: the test advertises
// request and WriteData credit for a whole round (aou_l3_cfg rx_depth), and
// the vseq checks in granules that the round fits. Coverage (cg_qos_judge,
// cg_qos_timer) records each decision these checks judged in a class that
// passed, counted only for a pair shown to have met at the arbiter (see the
// sampling in judge()): plan 13.1, 13.3, 13.6, 13.7, 13.9, 13.10, 13.12-13.14.
// cg_qos_judge's timer_promoted shows FEAT-R37 armed: a Normal or Low request
// High for sure through the timer was granted before a request of its own or
// a higher tier that could not be promoted yet.
// Requests carry the address, so the local RP is (addr - base) / stride.
// WriteData carries no address: the k-th WriteData on a wire RP belongs to the k-th
// WriteReq on it (single-beat writes). It can precede its WriteReq, in the
// same flit, so it is matched when the round is checked, not on arrival.
// Coverage (cg_qos_order, plan 13.1, 13.4, 13.11, 13.19): each class whose check
// passed records the outcome the send order showed (tier order held, the
// lowest tier promoted, round-robin alternation) with the ARB_MODE in effect,
// read from the register mirror (rm, set by the test). It records what the
// FDI showed; it never predicts the arbiter's pick from internal state.
// Merged ports (`merged`, set by the vseq under +qos_merge=1 or 2; `lane`
// gives each port's TX lane). Arbitration is then two-stage (MAS 3.10.4,
// "Arbitration within a merge group"; MAS 3.2.1): a request first wins its
// lane in its merge group, then the lane competes with the other lanes in the
// TX core. judge() judges one stage per call (stage_e):
// - ST_GROUP, the merge group's arbiter (the TX core's scheme, the source
//   ports' priorities, and timers of its own that count while the port
//   presents a request), through the lane's buffer, which keeps the group's
//   grant order: only the group's ports, indexed by port. The group's arbiter
//   sits at the ports, so a waiting request there has not been accepted: the
//   vseq gives each request's presentation (the cycle its AWVALID or ARVALID
//   was driven, held to the handshake by AXI) as both its handshake and the
//   time it can compete, and the timer bounds count from there, as the
//   group's timers do. Coverage goes to the merged_* bins of cg_qos_judge
//   (plan 12.22), not to the bins of the TX core's arbitration.
// - ST_LANES, the TX core's arbitration between lanes (+qos_merge=2, a merge
//   group beside other lanes): every request, indexed by its lane. The group
//   hands a request to its lane in the cycle the port's handshake completes
//   (the group's mux passes the lane's ready to the granted port), so the
//   handshake is when the lane's TX request buffer accepts it, and the lane's
//   buffer is in handshake order. The vseq gives each request the lane's
//   level: the lane's own RPx_PRIOR under Port QoS, the tier its own AxQOS
//   has under AXI QoS. A promotion by the group's timer applies only inside
//   the group, and the TX core's timer counts from the lane's acceptance, so
//   the timer bounds count from the handshake whatever the request waited at
//   its port: a request the group promoted is still of the lane's level here
//   until the TX core's own timer can have promoted it. Decisions that
//   involve a merged lane go to the lane_* bins (plan 12.22); the others are
//   the TX core's and go to its bins.
// check_round() is not run on merged ports (see aou_qos_order_vseq).
// Requests carry their port's address, and the group serialises writes onto
// one wire RP, so the k-th WriteData on it still belongs to the k-th
// WriteReq.
class aou_qos_order_chk extends uvm_component;
  `uvm_component_utils(aou_qos_order_chk)

  typedef struct {
    time       t;
    bit [3:0]  mt;
    int        rp;      // local RP, -1 if unknown
    bit [63:0] addr;
    int        wrp;     // WriteData: wire RP and index among its WriteData
    int        widx;
  } ent_t;

  typedef enum int {QOS_ORDER, QOS_PROMOTE, QOS_RR} expect_e;
  // The arbitration stage judge() judges (see the header).
  typedef enum int {ST_CORE, ST_GROUP, ST_LANES} stage_e;

  // A request of the round for judge(): handshake (ta), the time it can
  // compete (tv: with its W data in, for a write), tier (3 High, 2 Normal,
  // 1 Low, from RPn_PRIOR or AxQOS) and AxQOS. For ST_LANES also its
  // presentation at its port (tp) and its tier in its merge group (stier),
  // for coverage only.
  typedef struct {
    time      ta;
    time      tv;
    int       tier;
    bit [3:0] qos;
    time      tp;
    int       stier;
  } req_t;

  // What judge() needs of the programming: the clock period, PRIOR_TIMER,
  // the QoS thresholds (hp_reset: left at reset), the scheme.
  typedef struct {
    time      t_cyc;
    int       thr;
    int       res;
    int       hp;
    int       np;
    bit       hp_reset;
    bit       rr_mode;
    bit       axi_mode;
  } jcfg_t;

  // Cycles from a request's handshake to the arbiter seeing it at the latest
  // (the bench's interim choice, sized from the RTL; see the header).
  int unsigned margin = 32;
  // Ports merged onto lanes (see the header), and each local port's TX lane
  // (-1: the build has no such port).
  bit          merged = 1'b0;
  int          lane[4] = '{0, 1, 2, 3};

  uvm_tlm_analysis_fifo #(aou_msg) fifo;
  bit [63:0]   base = 64'h0000_0010_0000_0000;
  bit [63:0]   stride = 64'h0000_0001_0000_0000;
  ent_t        ents[$];
  int unsigned n_rounds;
  int unsigned n_checked[3];
  protected bit [63:0] wreq_addr[4][$];
  protected int unsigned n_wdata[4];

  aou_core     rm;
  int unsigned s_result;
  covergroup cg_qos_order;
    cp_result: coverpoint s_result {
      `AOU_QOS_ORDER_FC_RESULT(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_qos;

  int unsigned s_kind;
  int unsigned s_thr;
  int unsigned s_res;
  covergroup cg_qos_judge;
    cp_kind: coverpoint s_kind {
      `AOU_QOS_JUDGE_FC_KIND(AOU_FC_CG)
    }
  endgroup
  covergroup cg_qos_timer;
    cp_thr: coverpoint s_thr {
      `AOU_QOS_TIMER_FC_THR(AOU_FC_CG)
    }
    cp_res: coverpoint s_res {
      `AOU_QOS_TIMER_FC_RES(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_judge;
  aou_fc_group fc_timer;
  int unsigned n_judged[2];

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    fifo = new("fifo", this);
    cg_qos_order = new();
    db = aou_fc_db::get();
    fc_qos = db.group("env.cg_qos_order", fresh);
    if (fresh) begin
      p = fc_qos.cp("cp_result"); `AOU_QOS_ORDER_FC_RESULT(AOU_FC_REG)
      fc_qos.plan("13.1", "cp_result", "rr_alternation");
      fc_qos.plan("13.4", "cp_result", "port_*");
      fc_qos.plan("13.11", "cp_result", "axi_*");
      fc_qos.plan("13.19", "cp_result", "rsvd_alternation");
    end
    cg_qos_judge = new();
    cg_qos_timer = new();
    fc_judge = db.group("env.cg_qos_judge", fresh);
    if (fresh) begin
      p = fc_judge.cp("cp_kind"); `AOU_QOS_JUDGE_FC_KIND(AOU_FC_REG)
      fc_judge.plan("13.1 13.2", "cp_kind", "rr_rp0_rp1");
      fc_judge.plan("13.3", "cp_kind", "rr_4rps");
      fc_judge.plan("13.6", "cp_kind", "port_rank_*");
      fc_judge.plan("13.7", "cp_kind", "port_rank_normal_low|port_rank_high_low");
      fc_judge.plan("13.12", "cp_kind", "axi_hp_edge*");
      fc_judge.plan("13.13", "cp_kind", "axi_np_edge*");
      fc_judge.plan("13.14", "cp_kind", "axi_rank_*");
      fc_judge.plan("13.9 13.10", "cp_kind", "timer_promoted");
      fc_judge.plan("12.22", "cp_kind", "merged_*");
      fc_judge.plan("12.22", "cp_kind", "lane_*");
    end
    fc_timer = db.group("env.cg_qos_timer", fresh);
    if (fresh) begin
      p = fc_timer.cp("cp_thr"); `AOU_QOS_TIMER_FC_THR(AOU_FC_REG)
      p = fc_timer.cp("cp_res"); `AOU_QOS_TIMER_FC_RES(AOU_FC_REG)
      fc_timer.plan("13.9", "cp_thr");
      fc_timer.plan("13.10", "cp_res");
    end
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    super.end_of_elaboration_phase(phase);
    if (rm == null) `uvm_fatal(get_type_name(), "rm (register model) not set")
  endfunction

  // One passing check: outcome 0 tier order, 1 promoted, 2 alternation.
  protected function void sample_result(int unsigned outcome);
    uvm_reg_field f = rm.prior_rp_axi.arb_mode;
    if (merged) return;
    s_result = 4 * int'(f.get_mirrored_value()) + outcome;
    cg_qos_order.sample();
    fc_qos.sample(int'(s_result));
  endfunction

  function int local_rp(bit [63:0] a);
    if (a < base) return -1;
    return int'((a - base) / stride);
  endfunction

  function void take(aou_msg m);
    aou_msg_req  rq;
    ent_t e;
    e.t = $time;
    e.mt = m.msg_type;
    e.rp = -1;
    if ($cast(rq, m) && m.msg_type inside {AOU_MT_WREQ, AOU_MT_RREQ}) begin
      e.addr = rq.addr;
      e.rp = local_rp(rq.addr);
      if (m.msg_type == AOU_MT_WREQ) wreq_addr[m.rp].push_back(rq.addr);
    end else if (m.msg_type inside {AOU_MT_WDATA, AOU_MT_WDATAF}) begin
      e.wrp = int'(m.rp);
      e.widx = int'(n_wdata[m.rp]++);
    end else return;
    `uvm_info(get_type_name(), $sformatf("%s wire RP%0d addr %0h (WriteData #%0d)", cname(e.mt),
                                         m.rp, e.addr, e.widx), UVM_HIGH)
    ents.push_back(e);
  endfunction

  task run_phase(uvm_phase phase);
    aou_msg m;
    forever begin
      fifo.get(m);
      take(m);
    end
  endtask

  function void flush();
    aou_msg m;
    while (fifo.try_get(m)) take(m);
  endfunction

  // tier[r]: 0 = RP r not in the round, else higher is served first. inq:
  // addresses the S ports accepted before release (the backlog).
  // inq_w: the writes among them whose W data was accepted before release too.
  function void check_round(time t_from, int tier[4], bit inq[bit [63:0]],
                            bit inq_w[bit [63:0]], expect_e exp, string tag);
    bit [3:0] classes[3] = '{AOU_MT_RREQ, AOU_MT_WREQ, AOU_MT_WDATA};
    flush();
    foreach (ents[i]) begin
      if (ents[i].mt inside {AOU_MT_WDATA, AOU_MT_WDATAF} && ents[i].rp < 0 &&
          ents[i].widx < wreq_addr[ents[i].wrp].size()) begin
        ents[i].addr = wreq_addr[ents[i].wrp][ents[i].widx];
        ents[i].rp = local_rp(ents[i].addr);
      end
    end
    n_rounds++;
    foreach (classes[c]) begin
      ent_t s[$];
      bit   q[$];
      bit   qd[$];
      int   hi = 0;
      int   lo = 99;
      int   hrp = -1;
      int   lrp = -1;
      foreach (ents[i]) begin
        if (ents[i].t < t_from || ents[i].rp < 0 || ents[i].rp > 3) continue;
        if (ents[i].mt != classes[c] &&
            !(classes[c] == AOU_MT_WDATA && ents[i].mt == AOU_MT_WDATAF)) continue;
        if (tier[ents[i].rp] == 0) continue;
        s.push_back(ents[i]);
        q.push_back(inq.exists(ents[i].addr));
        qd.push_back(classes[c] == AOU_MT_WDATA ? inq.exists(ents[i].addr) &&
                     inq_w.exists(ents[i].addr) : inq.exists(ents[i].addr));
      end
      if (s.size() == 0) continue;
      foreach (tier[r]) begin
        if (tier[r] == 0) continue;
        if (tier[r] > hi || (tier[r] == hi && exp == QOS_RR)) begin hi = tier[r]; hrp = r; end
      end
      foreach (tier[r]) begin
        if (tier[r] == 0 || r == hrp) continue;
        if (tier[r] < lo || lrp < 0) begin lo = tier[r]; lrp = r; end
      end
      if (lrp < 0) continue;
      n_checked[c]++;
      if (exp == QOS_RR) begin
        if (check_rr(s, q, hrp, lrp, tag, classes[c])) sample_result(2);
      end else if (check_tiers(s, q, qd, tier, exp, hi, lo, tag, classes[c])) begin
        sample_result(exp == QOS_PROMOTE ? 1 : 0);
      end
    end
  endfunction

  protected function string cname(bit [3:0] mt);
    case (mt)
      AOU_MT_RREQ: return "ReadReq";
      AOU_MT_WREQ: return "WriteReq";
      default:     return "WriteData";
    endcase
  endfunction

  protected function string seq2string(ent_t s[$], bit q[$], int tier[4]);
    string r = "";
    foreach (s[i]) r = {r, $sformatf(" %0d%s", tier[s[i].rp], q[i] ? "" : "'")};
    return r;
  endfunction

  protected function void bounds(ent_t s[$], bit q[$], int tier[4], int t, output int a,
                                 output int b);
    a = -1;
    b = -1;
    foreach (s[i]) begin
      if (q[i] && tier[s[i].rp] == t) begin
        if (a < 0) a = i;
        b = i;
      end
    end
  endfunction

  // qd: q narrowed for FEAT-R11 (see the header; equal to q except for WriteData).
  // Returns 1 when the round showed what exp asks for.
  protected function bit check_tiers(ent_t s[$], bit q[$], bit qd[$], int tier[4],
                                      expect_e exp, int hi, int lo, string tag, bit [3:0] mt);
    string seq = seq2string(s, q, tier);
    int a, b, n_between;
    bit backlog = 1'b0;
    bounds(s, q, tier, hi, a, b);
    if (a < 0) return 1'b0;
    for (int i = a + 1; i < s.size(); i++) if (q[i] && tier[s[i].rp] == lo) backlog = 1'b1;
    aou_rule_log::check("FEAT-R13", get_type_name());
    if (!backlog) begin
      aou_rule_log::fire("FEAT-R13", get_type_name());
      `uvm_error(get_type_name(), $sformatf(
          {"FEAT-R13: %s %s: no tier-%0d request still waiting after the first tier-%0d one; ",
           "tiers in send order (' = after release):%s"},
          tag, cname(mt), lo, hi, seq))
      return 1'b0;
    end
    n_between = 0;
    for (int i = a + 1; i < b; i++) if (tier[s[i].rp] == lo) n_between++;
    if (exp == QOS_PROMOTE) begin
      aou_rule_log::check("FEAT-R12", get_type_name());
      if (n_between == 0) begin
        aou_rule_log::fire("FEAT-R12", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
            {"FEAT-R12: %s %s: tier-%0d requests not promoted past the starvation timer; ",
             "tiers in send order (' = after release):%s"},
            tag, cname(mt), lo, seq))
      end
      return n_between != 0;
    end
    // Every pair of tiers, not just the extremes.
    aou_rule_log::check("FEAT-R11", get_type_name());
    for (int t1 = hi; t1 > 0; t1--) begin
      int a1, b1;
      bounds(s, qd, tier, t1, a1, b1);
      if (a1 < 0) continue;
      for (int i = a1 + 1; i < b1; i++) begin
        if (tier[s[i].rp] < t1) begin
          aou_rule_log::fire("FEAT-R11", get_type_name());
          `uvm_error(get_type_name(), $sformatf(
              {"FEAT-R11: %s %s: tier-%0d request sent while tier-%0d requests were queued; ",
               "tiers in send order (' = after release):%s"},
              tag, cname(mt), tier[s[i].rp], t1, seq))
          return 1'b0;
        end
      end
    end
    `uvm_info(get_type_name(), $sformatf("%s %s: order ok:%s", tag, cname(mt), seq), UVM_LOW)
    return 1'b1;
  endfunction

  protected function bit check_rr(ent_t s[$], bit q[$], int hrp, int lrp, string tag,
                                   bit [3:0] mt);
    int tier[4] = '{0, 0, 0, 0};
    string seq;
    int a, b;
    int prev = -1;
    bit backlog = 1'b0;
    tier[hrp] = 2;
    tier[lrp] = 1;
    seq = seq2string(s, q, tier);
    bounds(s, q, tier, 2, a, b);
    if (a < 0) return 1'b0;
    for (int i = a + 1; i < s.size(); i++) if (q[i] && s[i].rp == lrp) backlog = 1'b1;
    aou_rule_log::check("FEAT-R13", get_type_name());
    if (!backlog) begin
      aou_rule_log::fire("FEAT-R13", get_type_name());
      `uvm_error(get_type_name(), $sformatf(
          {"FEAT-R13: %s %s: RP%0d had nothing waiting after RP%0d's first request; ",
           "RPs in send order:%s"},
          tag, cname(mt), lrp, hrp, seq))
      return 1'b0;
    end
    aou_rule_log::check("FEAT-R14", get_type_name());
    for (int i = a; i <= b; i++) begin
      if (s[i].rp != hrp) begin
        prev = -1;
        continue;
      end
      if (prev >= 0) begin
        bit l_waiting = 1'b0;
        for (int j = i + 1; j < s.size(); j++) if (q[j] && s[j].rp == lrp) l_waiting = 1'b1;
        if (l_waiting) begin
          aou_rule_log::fire("FEAT-R14", get_type_name());
          `uvm_error(get_type_name(), $sformatf(
              {"FEAT-R14: %s %s: RP%0d granted twice in a row while RP%0d was waiting ",
               "(round-robin); RPs (2 = RP%0d) in send order:%s"},
              tag, cname(mt), hrp, lrp, hrp, seq))
          return 1'b0;
        end
      end
      prev = i;
    end
    `uvm_info(get_type_name(), $sformatf("%s %s: round-robin ok:%s", tag, cname(mt), seq), UVM_LOW)
    return 1'b1;
  endfunction

  protected function void sample_kind(int unsigned k);
    s_kind = k;
    cg_qos_judge.sample();
    fc_judge.sample(int'(k));
  endfunction

  protected function void sample_timer(const ref jcfg_t jc);
    s_thr = jc.thr;
    s_res = jc.res;
    cg_qos_timer.sample();
    fc_timer.sample(jc.thr, jc.res);
  endfunction

  // First time a request accepted at ta may be High through the timer
  // (FEAT-R35: none before it); 0 when THRESHOLD is 0 (High at once).
  protected function time promo_min(time ta, const ref jcfg_t jc);
    longint unsigned c;
    if (jc.rr_mode) return '1;
    if (jc.thr == 0) return 0;
    // One cycle early, against sampling the handshake a cycle late.
    c = (longint'(jc.thr) - 1) * (longint'(jc.res) + 1);
    return ta + time'(c) * jc.t_cyc;
  endfunction

  // Time by which a request that entered its buffer by t_in is High.
  protected function time promo_max(time t_in, const ref jcfg_t jc);
    longint unsigned c;
    if (jc.rr_mode) return '1;
    c = longint'(jc.thr) * (longint'(jc.res) + 1) + 2;
    return t_in + time'(c) * jc.t_cyc;
  endfunction

  // More than one port on TX lane l.
  function bit lane_merged(int l);
    int n = 0;
    foreach (lane[p]) if (lane[p] == l) n++;
    return n > 1;
  endfunction

  // ReadReq and WriteReq of the round sent from t_from on, against req (the
  // round's requests by address), at stage st: ST_GROUP the merge group on
  // lane grp. See the header for FEAT-R35..R37 and the stages; an "RP" in
  // the code below is the arbiter's input (a port, or a lane for ST_LANES).
  function void judge(time t_from, req_t req[bit [63:0]], jcfg_t jc, string tag,
                      stage_e st = ST_CORE, int grp = -1);
    bit [3:0] classes[2] = '{AOU_MT_RREQ, AOU_MT_WREQ};
    time      mg = time'(margin) * jc.t_cyc;
    string    unit = (st == ST_LANES) ? "lane" : "RP";
    flush();
    foreach (classes[c]) begin
      ent_t  s[$];
      req_t  q[$];
      time   lb[$];
      time   pmin[$];
      time   e_hi[$];
      int    n_pr[$];
      int    by_rp[4][$];
      int    nxt[$];
      int    tiers_of_rp[4];
      bit    seen[int unsigned];
      bit    ok = 1'b1;
      bit    one_tier = 1'b1;
      time   pmin_all = '1;
      foreach (ents[i]) begin
        ent_t e = ents[i];
        if (e.t < t_from || e.mt != classes[c] || e.rp < 0 || e.rp > 3 ||
            !req.exists(e.addr)) continue;
        if (st == ST_GROUP && lane[e.rp] != grp) continue;
        if (st == ST_LANES) e.rp = lane[e.rp];
        if (e.rp < 0 || e.rp > 3) continue;
        s.push_back(e);
        q.push_back(req[e.addr]);
      end
      if (s.size() < 2) continue;
      n_judged[c]++;
      tiers_of_rp = '{0, 0, 0, 0};
      n_pr.push_back(0);
      foreach (s[k]) begin
        lb.push_back((k == 0 || q[k].ta > lb[k-1]) ? q[k].ta : lb[k-1]);
        pmin.push_back(promo_min(q[k].ta, jc));
        if (pmin[k] < pmin_all) pmin_all = pmin[k];
        if (q[k].tier != q[0].tier) one_tier = 1'b0;
        tiers_of_rp[s[k].rp] |= 1 << q[k].tier;
        by_rp[s[k].rp].push_back(k);
        // n_pr[k]: Normal or Low requests among s[0..k-1] that may have been
        // promoted when sent.
        n_pr.push_back(n_pr[k] + ((q[k].tier < 3 && s[k].t >= pmin[k]) ? 1 : 0));
      end
      // e_hi[k]: when s[k] is High for sure; it entered its buffer by `margin`
      // after its own handshake (W in) or after the request ahead of it on its
      // RP was sent, whichever is later.
      foreach (s[k]) e_hi.push_back('1);
      foreach (by_rp[r]) begin
        time prev = 0;
        // by_rp is in send order; the buffer is in handshake order, so walk
        // the RP's requests by handshake.
        int  ord[$] = by_rp[r];
        if (ord.size() > 0) ord.sort() with (q[item].ta);
        foreach (ord[i]) begin
          int  k = ord[i];
          time t_in = ((q[k].tv > prev) ? q[k].tv : prev) + mg;
          if (q[k].tier == 3) e_hi[k] = 0;
          else if (!jc.rr_mode) e_hi[k] = promo_max(t_in, jc);
          prev = s[k].t;
        end
      end
      // nxt[k]: index of the next send of s[k]'s RP after k (s.size() if none).
      foreach (s[k]) nxt.push_back(s.size());
      foreach (by_rp[r]) for (int i = 0; i + 1 < by_rp[r].size(); i++)
        nxt[by_rp[r][i]] = by_rp[r][i + 1];

      // FEAT-R35 (rank) and FEAT-R37 (a promoted request is not held behind
      // Normal or Low traffic): a Normal or Low request that could not be
      // promoted yet is not sent while another RP's oldest waiting request
      // is of a higher tier, or is High for sure through the timer.
      if (!jc.rr_mode) foreach (s[k]) begin
        if (!ok) break;
        if (q[k].tier == 3 || s[k].t >= pmin[k]) continue;
        for (int r = 0; r < 4; r++) begin
          int    h0 = -1;
          bit    valid = 1'b0;
          string rule;
          if (r == s[k].rp) continue;
          foreach (by_rp[r][i]) begin
            int j = by_rp[r][i];
            if (j <= k) continue;
            if (q[j].tv + mg <= lb[k]) valid = 1'b1;
            if (h0 < 0 || q[j].ta < q[h0].ta) h0 = j;
          end
          if (!valid) continue;
          if (q[h0].tier > q[k].tier) rule = "FEAT-R35";
          else if (e_hi[h0] <= lb[k]) rule = "FEAT-R37";
          else continue;
          aou_rule_log::fire(rule, get_type_name());
          `uvm_error(get_type_name(), $sformatf(
              {"%s: %s %s: %s%0d's tier-%0d request %0h (AxQOS %0d) sent while %s%0d's ",
               "tier-%0d request %0h (AxQOS %0d), accepted at %0t, waited%s; the first could ",
               "not be promoted before %0t"},
              rule, tag, cname(classes[c]), unit, s[k].rp, q[k].tier, s[k].addr, q[k].qos, unit,
              r, q[h0].tier, s[h0].addr, q[h0].qos, q[h0].ta,
              (rule == "FEAT-R37") ? $sformatf(" (High through the starvation timer by %0t)",
                                               e_hi[h0]) : "", pmin[k]))
          ok = 1'b0;
          break;
        end
      end

      // FEAT-R36: round-robin turns. In the QoS modes only among requests of
      // one tier: a promoted request's place among High requests is not
      // defined (MAS 3.2.1), so no turn is judged across a grant that may
      // have gone to one.
      foreach (s[i]) begin
        int j = nxt[i];
        int n_wait = 0;
        bit rp01 = 1'b0;
        if (!ok) break;
        for (int x = 0; x < 4; x++) begin
          int  hx = -1;
          bit  valid = 1'b0;
          bit  top;
          int  xn = -1;
          if (x == s[i].rp) continue;
          foreach (by_rp[x][m]) begin
            int u = by_rp[x][m];
            if (u <= i) continue;
            if (xn < 0) xn = u;
            if (q[u].tv + mg <= lb[i]) valid = 1'b1;
            if (hx < 0 || q[u].ta < q[hx].ta) hx = u;
          end
          if (!valid) continue;
          // x waits at a tier nothing can beat from before s[i]'s grant on.
          if (jc.rr_mode) top = 1'b1;
          else if (q[hx].tier == 3)
            top = n_pr[(j < s.size()) ? j + 1 : s.size()] == n_pr[i];
          else top = one_tier && (j >= s.size() || s[j].t < pmin_all);
          if (!top) continue;
          n_wait++;
          if ((x == 0 && s[i].rp == 1) || (x == 1 && s[i].rp == 0)) rp01 = 1'b1;
          if (j < s.size() && xn > j) begin
            aou_rule_log::fire("FEAT-R36", get_type_name());
            `uvm_error(get_type_name(), $sformatf(
                {"FEAT-R36: %s %s: %s%0d granted twice (%0h, then %0h) while %s%0d's request %0h ",
                 "(tier %0d) waited for its round-robin turn"},
                tag, cname(classes[c]), unit, s[i].rp, s[i].addr, s[j].addr, unit, x,
                s[hx].addr, q[hx].tier))
            ok = 1'b0;
            break;
          end
        end
        if (!ok || j >= s.size() || n_wait == 0) continue;
        if (jc.rr_mode) begin
          if (rp01) seen[11] = 1'b1;
          seen[12 + (n_wait > 3 ? 2 : n_wait - 1)] = 1'b1;
        end
      end

      // What FEAT-R35 judged: a decision between a higher-tier request m and a
      // lower-tier one k of another RP that provably met at the arbiter. m's
      // grant came after k was there: some request sent no later than m was
      // accepted `margin` or more after k could compete (lb[m]). k was the
      // head of its RP then (no older request of its RP still unsent), and
      // could not be promoted before m was sent. And FEAT-R35 was armed for
      // the pair: had k taken m's place in the send order, m would have been
      // waiting (at the arbiter by the bound on that grant), so the check
      // would have fired.
      // What FEAT-R37 judged (timer_promoted): the same, but m is a Normal or
      // Low request of no higher tier than k that only the starvation timer
      // can lift above k, and it was High for sure by that bound (e_hi[m]).
      // Had k gone first, FEAT-R37 would have fired.
      if (!jc.rr_mode) foreach (s[k]) begin
        if (!ok) break;
        if (q[k].tier == 3) continue;
        for (int r = 0; r < 4; r++) begin
          if (r == s[k].rp) continue;
          foreach (by_rp[r][i]) begin
            int  m = by_rp[r][i];
            int  t1 = q[m].tier;
            bit  hol = 1'b1;
            time lb_k = (m > 0 && lb[m-1] > q[k].ta) ? lb[m-1] : q[k].ta;
            bit  pro = t1 < 3 && t1 <= q[k].tier && e_hi[m] <= lb_k;
            if (m > k || (t1 <= q[k].tier && !pro) || q[m].tv + mg > lb_k ||
                lb[m] < q[k].tv + mg || s[m].t >= pmin[k]) continue;
            // k is its RP's head at m's grant.
            foreach (by_rp[s[k].rp][v]) begin
              int u = by_rp[s[k].rp][v];
              if (u > m && q[u].ta < q[k].ta) hol = 1'b0;
            end
            // Older requests of r still waiting then must rank above too.
            foreach (by_rp[r][v]) begin
              int u = by_rp[r][v];
              if (q[u].ta < q[m].ta && s[u].t > q[k].ta && (q[u].tier <= q[k].tier || pro))
                hol = 1'b0;
            end
            if (!hol) continue;
            // The TX core between lanes, with a merged lane in the pair: the
            // lane_* bins (aou_qos_order_fc_bins.svh) instead of the ones below.
            if (st == ST_LANES && (lane_merged(s[k].rp) || lane_merged(s[m].rp))) begin
              // A promoted decision counts only with the timer in play
              // (lane_timer, below), as timer_promoted does.
              if (!pro) begin
                if (jc.axi_mode) seen[22] = 1'b1;
                else begin
                  seen[20] = 1'b1;
                  if (q[m].stier <= q[k].stier) seen[21] = 1'b1;
                end
              end
              if (jc.thr < 'h400) begin
                seen[24] = 1'b1;
                // k was promoted to High in its group for sure before its
                // lane took it (not High there on its own; the group's timer
                // counts from its presentation; `margin` of slack to the
                // group's arbiter), yet a request of a higher level went
                // first: the promotion did not carry.
                if (!pro && lane_merged(s[k].rp) && q[k].stier < 3 &&
                    q[k].tp + mg + time'(longint'(jc.thr) * (longint'(jc.res) + 1) + 2) * jc.t_cyc
                    <= q[k].ta)
                  seen[23] = 1'b1;
              end
              continue;
            end
            if (pro) begin
              if (jc.thr < 'h400) seen[15] = 1'b1;
              continue;
            end
            if (jc.axi_mode) begin
              seen[(t1 == 3 && q[k].tier == 2) ? 3 : (t1 == 2) ? 4 : 5] = 1'b1;
              if ($countones(tiers_of_rp[r]) > 1 || $countones(tiers_of_rp[s[k].rp]) > 1)
                seen[6] = 1'b1;
              if (int'(q[m].qos) == jc.hp && int'(q[k].qos) == jc.hp - 1)
                seen[jc.hp_reset ? 9 : 7] = 1'b1;
              if (int'(q[m].qos) == jc.np && int'(q[k].qos) == jc.np - 1 && jc.np < jc.hp)
                seen[jc.hp_reset ? 10 : 8] = 1'b1;
            end else begin
              seen[(t1 == 3 && q[k].tier == 2) ? 0 : (t1 == 2) ? 1 : 2] = 1'b1;
            end
            // Timer coverage only where the timer is in play: the vseq's "off"
            // setting programs TIMER_THRESHOLD 0x400 or more, far beyond a round.
            if (jc.thr < 'h400) seen[100] = 1'b1;
          end
        end
      end
      if (ok) begin
        if (!jc.rr_mode) begin
          aou_rule_log::check("FEAT-R35", get_type_name());
          aou_rule_log::check("FEAT-R37", get_type_name());
        end
        aou_rule_log::check("FEAT-R36", get_type_name());
        // The merge group's arbiter: the decision kinds fold into the merged_*
        // bins (aou_qos_order_fc_bins.svh): rank in Port QoS, rank in AXI
        // QoS, round-robin, and the timer judged with the timer in play (a
        // request not promoted early, or a promoted one not held).
        if (st == ST_GROUP) begin
          bit mk[int unsigned];
          foreach (seen[v])
            if (v <= 2) mk[16] = 1'b1;
            else if (v <= 5) mk[17] = 1'b1;
            else if (v >= 12 && v <= 14) mk[18] = 1'b1;
            else if (v == 15 || v == 100) mk[19] = 1'b1;
          foreach (mk[v]) sample_kind(v);
        end else begin
          foreach (seen[v]) begin
            if (v < 100) sample_kind(v);
            else sample_timer(jc);
          end
        end
        `uvm_info(get_type_name(), $sformatf("%s %s: %0d requests judged, decisions %p", tag,
                                             cname(classes[c]), s.size(), seen), UVM_LOW)
      end
    end
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info(get_type_name(), $sformatf(
        {"%0d rounds; checked ReadReq %0d, WriteReq %0d, WriteData %0d; ",
         "judged ReadReq %0d, WriteReq %0d"},
                                         n_rounds, n_checked[0], n_checked[1], n_checked[2],
                                         n_judged[0], n_judged[1]),
              UVM_LOW)
  endfunction
endclass
