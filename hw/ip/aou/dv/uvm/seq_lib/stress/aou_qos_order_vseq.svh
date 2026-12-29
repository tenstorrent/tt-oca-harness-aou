// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// QoS arbitration order (MAS 3.2.1, Figures 4-7). Each round holds the DUT's
// TX (hold_tx), then issues reads and single-beat writes on each tier's RP,
// one tier at a time with `gap` cycles between tiers so the flit buffer and
// the queues fill, releases the TX and hands the result to aou_qos_order_chk.
// Tiers: Port QoS (arb_mode 1) maps RPn_PRIOR 3/2/1 to high/normal/low
// (Figure 6); AXI QoS (arb_mode 2) takes each RP's AxQOS against
// AXI_QOS_TO_HP/NP; round-robin (arb_mode 0 or 3, or equal priorities) puts every
// RP in one tier. Tier-order rounds issue the tiers in a random order (High,
// Normal, Low on the AxQOS boundaries), then a late High burst on an RP the
// round leaves idle, `margin` + 16 cycles before release. After release the
// High RPs alternate, so requests of every tier are granted after the late
// burst was accepted: that shows black-box that they met the earlier,
// lower-tier requests at the arbiter, which the coverage of the rank decisions
// needs (aou_qos_order_chk::judge). The tier-order check leaves the late RP
// out; the black-box checks take it as High. +qos_mix=1 (AXI QoS) gives each
// request its own AxQOS from all three tiers; +qos_bounds=edge puts AxQOS on
// the threshold boundaries (AXI_QOS_TO_HP on High, HP - 1 and AXI_QOS_TO_NP on
// Normal, NP - 1 on Low) and walks the thresholds: round 0 at reset, odd
// rounds at a drawn pair, even rounds back at reset. +qos_timer=mid walks
// TIMER_THRESHOLD and TIMER_RESOLUTION over six pairs, one per two rounds,
// that together reach every target bucket (rounds past the twelfth keep the
// last pair). The pairs' resolution ranges rise with their index and the walk
// takes them in a shuffled order that is neither all rising nor all falling,
// so with the default 12 rounds every run both raises and lowers
// TIMER_RESOLUTION between rounds at least once: the promotion window must
// hold after a change either way (MAS 3.2.1 lets software change PRIOR_TIMER
// in mission mode). Fewer rounds (+qos_rounds) use only the first pairs of
// the order, so they may change the resolution one way only. Each round's log
// line gives the pair in effect. It alternates two round kinds on a High and
// a Low RP: "before" issues the High backlog, then the Low one,
// then a late High burst on a fourth RP, and releases 40 to 64 cycles before
// the Low requests can first be promoted, so the High requests must still win
// (no early promotion); "after" (three or more RPs) issues the High backlog,
// then the Low one, then, once the first Low request must be High, a Normal
// backlog and, on four RPs, the late High burst, and releases: a promoted Low
// request must not wait behind the Normal ones (on three RPs there is no late
// burst). On four RPs the roles are drawn so that, going up in RP order from
// the High RP, the late RP comes before the Low RP (late_first()). The RTL's
// round-robin moves upward from the RP granted last, which at release is the
// High RP whose backlog filled the held TX, so a late request is granted
// before the promoted Low request, and that proves the Normal requests were
// at the arbiter (cg_qos_judge timer_promoted). This is taken from the RTL:
// MAS 3.2.1 says round-robin within a tier, but not where it starts or which
// way it moves. Only the reach of that bin relies on it; every check holds
// whatever the order. With +qos_merge=1 the same holds at the merge group's
// arbiter, which indexes the ports by their position in the group: with
// every port in one group that is the RP number.
// Every pair keeps (THRESHOLD - 1) x (RESOLUTION + 1) at 160 cycles or more,
// so the late burst and the release fit before the earliest promotion: in
// runs, the High RP sent its first request after a late one 7 to 38 cycles
// after release (logged per "before" round). +qos_merge=1: the test merges
// every port onto one lane (aou_qos_order_test), so the rounds run unchanged
// on the merge group's arbiter (MAS 3.10.4), which uses the same scheme, port
// priorities, thresholds and timer values; only that lane carries traffic, so
// the TX core's arbitration between lanes has nothing to decide. Each port
// keeps one ID per direction, so a round stays within the ID remapper's
// per-entry limit (RPn_S_*_MO_CNT, MAS 3.10.5), which would otherwise hold a
// request between its handshake and the group's arbiter. The group's arbiter
// sits at the ports: a merged port's request is accepted only when the group
// grants it (in runs, about four requests per direction fill the lane while
// the TX is held, and no other port's request is accepted), so a waiting
// request is seen by its AWVALID/ARVALID, which AXI keeps asserted until the
// handshake, not by an acceptance. The rounds therefore hand judge() the time
// each request was presented in place of its handshake. The tier-span checks
// (check_round(), FEAT-R11..R14) are not run on merged ports: the group puts
// one request on its stalled output before release and keeps it there (AXI
// holds a presented request), possibly one of the first tier issued, and
// each port has only one request waiting, so their backlog premise fails.
// For the same reason judge() can show a decision met at the arbiter only
// where a request presented well after another one went ahead of it: the
// rank rounds' later tiers and late burst give that, round-robin needs three
// or more ports (+qos_rps=all), and a group of two ports shows none.
// +qos_merge=2: two ports merged onto the lane of one of them, the others on
// their own lanes (aou_qos_order_test). The rounds run unchanged; each is
// judged twice, the merge group as above, and the TX core's arbitration
// between the lanes from each request's handshake, at its lane's level (the
// lane's RPx_PRIOR under Port QoS) (aou_qos_order_chk, ST_LANES). Timer
// rounds (four RPs) give the Low role to the port that owns the group's lane
// and leave the other port of the group idle, with no late burst, and the
// Low RP issues +qos_n requests instead of eight: more than its lane holds
// while the TX is held, so the rest wait at the port, the group's timer
// promotes them in the "after" rounds, and after release each enters the
// lane at the Low level with the TX core's timer starting then. The Normal
// backlog, accepted before release, must still go first (FEAT-R35 judges
// it). With no late burst, the High RP issues n_hi_add more requests in those
// rounds, so after release it is still accepting requests `margin` cycles
// after the first Low request entered its lane: a Normal request sent after
// them shows black-box that the Low one was at the arbiter (cg_qos_judge
// lane_group_promoted). In runs 24 High requests drained about 30 cycles
// after release, too few.
// +qos_tiers=hhl (Port QoS or AXI QoS, three or more RPs) puts two RPs on the
// high tier and one on the low tier: the two high RPs wait together with a
// lower one, which is where a TX core that sends two requests per cycle
// (MAS 3.2, the builds with several data slots) must pair the high ones and leave the low.
// It has no timer rounds: those take one High and one Low RP.
// +qos_sessions=N (tier-order rounds without merged ports): N sessions of
// +qos_rounds rounds each. Between two, software deactivates, and the roles of
// the RPs, their priorities and AxQOS, the thresholds (+qos_bounds=1) and the
// timer are drawn again, with other tiers on the RPs, and programmed before
// the next activation; without +arb_mode the arbitration mode too (Port or AXI
// QoS). There is no core reset, so a DUT that arbitrates by the settings of an
// earlier session breaks the order the rounds judge, all but the timer's: its
// values here outlast every round (+qos_timer=off). The timer rounds
// (+qos_timer=mid) change it within an activation.
class aou_qos_order_vseq extends aou_dp_vseq;
  `uvm_object_utils(aou_qos_order_vseq)

  int unsigned rounds = 2;
  int unsigned sessions = 1;   // +qos_sessions
  int unsigned n = 8;
  int unsigned gap = 800;
  int          tier[4];
  bit [3:0]    qos_of[4];
  aou_qos_order_chk::expect_e exp = aou_qos_order_chk::QOS_ORDER;
  aou_qos_order_chk chk;
  aou_qos_order_chk::jcfg_t jc;
  bit          mix;
  bit          qedge;
  bit          timer_mid;
  bit          hi_first;  // round 0 issues High before Low (+qos_merge=2 by-lane rounds)
  bit          merged;
  int unsigned merge_mode;   // +qos_merge: 0 none, 1 every port on one lane, 2 a pair
  int          by_lane = -1; // +qos_by_lane: 1 by-lane rank rounds, 0 the shuffle, -1 drawn
  int          grp_lane = -1; // the merge group's lane
  int          rp_lo = -1;   // timer rounds: the Low RP, the High RP, the Normal RP
  int          rp_hi = -1;
  int          rp_fill = -1;
  int          rp_late = -1;  // the late High burst's RP (-1: none)
  int unsigned n_late = 3;    // its requests per direction
  int unsigned n_lo = 8;      // timer rounds: the Low RP's requests per direction
  // +qos_merge=2 "after" rounds: extra requests per direction on the High RP
  // (header).
  int unsigned n_hi_add = 24;
  // Timer "before" rounds: the release comes rel_lead cycles (drawn from the
  // range) before the first Low request's earliest promotion, and every
  // timer pair keeps that earliest promotion at least timer_floor cycles
  // after acceptance (see the header).
  int unsigned rel_lead_min = 40;
  int unsigned rel_lead_max = 64;
  int unsigned timer_floor = 160;

  function new(string name = "aou_qos_order_vseq");
    super.new(name);
  endfunction

  task pre_body();
    super.pre_body();
    if (!uvm_config_db#(aou_qos_order_chk)::get(null, "*", "qos_chk", chk))
      `uvm_fatal(get_type_name(), "no qos_chk")
    if (cfg.n_rp < 2) `uvm_fatal(get_type_name(), "needs a multi-RP CONFIG (4x512-sp64)")
    void'($value$plusargs("qos_sessions=%d", sessions));
    setup();
    if (sessions > 1 && (merged || timer_mid || qedge || exp != aou_qos_order_chk::QOS_ORDER))
      `uvm_fatal(get_type_name(), {"+qos_sessions needs tier-order rounds: no +qos_merge, ",
                                   "+qos_timer=mid or +qos_bounds=edge"})
  endtask

  // Plusargs (see aou_qos_order_test) -> tiers, AxQOS and the feature settings
  // that configure_dut() programs before activation.
  function void setup();
    string s;
    int arb = (sessions > 1) ? $urandom_range(2, 1) : 1;
    int hp = 10;
    int np = 5;
    string bounds = "0";
    int prior0 = 0;
    int rps[$];
    int ntier = 3;
    bit eq01 = 1'b0;
    bit hhl = 1'b0;
    string timer = "off";
    string rps_s = "";
    int unsigned v_u;
    int n_in;
    bit hp_reset = 1'b1;
    bit rounds_set;
    void'($value$plusargs("arb_mode=%d", arb));
    void'($value$plusargs("qos_bounds=%s", bounds));
    void'($value$plusargs("qos_prior0=%d", prior0));
    rounds_set = $value$plusargs("qos_rounds=%d", v_u);
    if (rounds_set) rounds = v_u;
    if ($value$plusargs("qos_tiers=%s", s)) begin
      eq01 = s == "eq01";
      hhl = s == "hhl";
      ntier = (s == "eq" || eq01) ? 1 : hhl ? 2 : s.atoi();
    end
    if (hhl && (cfg.n_rp < 3 || !(arb inside {1, 2})))
      `uvm_fatal(get_type_name(), "+qos_tiers=hhl needs three RPs and +arb_mode=1 or 2")
    void'($value$plusargs("qos_timer=%s", timer));
    void'($value$plusargs("qos_rps=%s", rps_s));
    if ($value$plusargs("qos_n=%d", v_u)) n = v_u;
    if ($value$plusargs("qos_mix=%d", v_u)) mix = v_u != 0;
    if ($value$plusargs("qos_merge=%d", v_u)) merge_mode = v_u;
    if ($value$plusargs("qos_by_lane=%d", v_u)) by_lane = int'(v_u != 0);
    merged = merge_mode != 0;
    if (merge_mode > 2) `uvm_fatal(get_type_name(), $sformatf("bad +qos_merge=%0d", merge_mode))
    // Each port's lane for the checker; the merge group's lane.
    foreach (chk.lane[r]) chk.lane[r] = (r < int'(cfg.n_rp)) ? int'(cfg.lane_of(r)) : -1;
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      if (merge_mode == 1 && !cfg.rp_map_merged(r))
        `uvm_fatal(get_type_name(), $sformatf("+qos_merge=1: RP%0d is not merged (rp_map %0h)",
                                              r, cfg.rp_map))
      if (merged && cfg.rp_map_merged(r)) grp_lane = chk.lane[r];
    end
    if (merged && grp_lane < 0)
      `uvm_fatal(get_type_name(), $sformatf("+qos_merge: no port is merged (rp_map %0h)",
                                            cfg.rp_map))
    timer_mid = timer == "mid";
    if (hhl && timer_mid)
      `uvm_fatal(get_type_name(), "+qos_tiers=hhl has no +qos_timer=mid rounds")
    if (timer_mid && (arb == 0 || arb == 3 || bounds == "inv"))
      `uvm_fatal(get_type_name(), "+qos_timer=mid needs +arb_mode=1 or 2 and no +qos_bounds=inv")
    if (arb == 0 || arb == 3) ntier = 1;
    if (timer_mid) ntier = 2;
    // The test advertises credit for a whole round (aou_qos_order_test), so
    // no RP leaves the arbitration for want of credit (the checker's
    // premise); check it here in granules, a request being 3 and a
    // full-width single-beat WriteData 8, 15 or 30 by the RP's width. An RP
    // carries up to +qos_n requests per direction, the late burst n_late and,
    // in timer rounds, the Low RP n_lo (+qos_n with +qos_merge=2, see below).
    // Merged ports share their lane's credit (MAS 3.10.4), so there the lane
    // must hold every port's share at once.
    // In +qos_merge=2 timer rounds the High RP, alone on its lane, issues
    // n_hi_add more.
    if (merge_mode == 2 && timer_mid) n_lo = n;
    begin
      int unsigned nmax = (n > n_late) ? n : n_late;
      int unsigned nreq[4] = '{0, 0, 0, 0};
      int unsigned wd_lane[4] = '{0, 0, 0, 0};
      if (timer_mid && n_lo > nmax) nmax = n_lo;
      for (int r = 0; r < int'(cfg.n_rp); r++) begin
        int unsigned nr = (merge_mode == 2 && timer_mid && !cfg.rp_map_merged(r)) ?
                          n + n_hi_add : nmax;
        nreq[chk.lane[r]] += nr;
        wd_lane[chk.lane[r]] += nr * wdata_gran(r);
      end
      foreach (nreq[l]) begin
        if (3 * nreq[l] > cfg.l3_cfg.rx_depth[AOU_CC_RREQ] ||
            3 * nreq[l] > cfg.l3_cfg.rx_depth[AOU_CC_WREQ])
          `uvm_fatal(get_type_name(), $sformatf(
              {"+qos_n=%0d: a round needs %0d request granules per class on lane %0d, ",
               "over the credit"}, n, 3 * nreq[l], l))
        if (wd_lane[l] > cfg.l3_cfg.rx_depth[AOU_CC_WDATA])
          `uvm_fatal(get_type_name(), $sformatf(
              "+qos_n=%0d: a round needs %0d WriteData granules on lane %0d, over the credit",
              n, wd_lane[l], l))
      end
      for (int r = 0; r < int'(cfg.n_rp); r++)
        for (int d = 0; d < 2; d++)
          if (merged && nmax > AOU_T1_S_MO_CNT[r][d])
            `uvm_fatal(get_type_name(), $sformatf(
                "+qos_n=%0d: over port %0d's ID remap limit of %0d", n, r, AOU_T1_S_MO_CNT[r][d]))
    end
    for (int r = 0; r < int'(cfg.n_rp); r++) rps.push_back(r);
    if (rps_s != "all") rps.shuffle();
    // Timer rounds on four RPs: rps[0] High, rps[1] Low, rps[2] Normal,
    // rps[3] late; keep the late RP first (header). With +qos_merge=2 the Low
    // RP is the port that owns the merge group's lane and rps[3] the other
    // port of the group, which stays idle (header). Port QoS rank rounds with
    // +qos_merge=2 do the same on half the seeds with the High and Low tiers
    // (rps[0] the group's other port, rps[2] the lane's owner), so the other
    // port's High requests compete between the lanes at the lane's Low level
    // (cg_qos_judge lane_port_by_lane); the other seeds keep the shuffle.
    // +qos_by_lane=1 or 0 takes one of the two instead of the draw. The first
    // round then issues High before Low: a Low request issued first takes the
    // lane, and the High ones behind it do not compete (run_round()).
    if (merge_mode == 2) begin
      int others[$];
      int mate = -1;
      for (int r = 0; r < int'(cfg.n_rp); r++) begin
        if (r == grp_lane) continue;
        if (chk.lane[r] == grp_lane) mate = r;
        else others.push_back(r);
      end
      if (chk.lane[grp_lane] != grp_lane || mate < 0 || others.size() + 2 != cfg.n_rp)
        `uvm_fatal(get_type_name(), $sformatf(
            "+qos_merge=2: not a pair on its own lane (rp_map %0h)", cfg.rp_map))
      others.shuffle();
      if (timer_mid) begin
        if (cfg.n_rp < 4) `uvm_fatal(get_type_name(), "+qos_timer=mid +qos_merge=2 needs four RPs")
        rps = '{others[0], grp_lane, others[1], mate};
      end else if (arb == 1 && ntier == 3 && (by_lane < 0 ? $urandom_range(1) : by_lane) == 1) begin
        hi_first = 1'b1;
        rps = '{mate, others[0], grp_lane};
        if (others.size() > 1) rps.push_back(others[1]);
      end
    end else if (timer_mid && cfg.n_rp >= 4)
      while (!late_first(rps[0], rps[3], rps[1], int'(cfg.n_rp))) rps.shuffle();
    if (by_lane >= 0 && (merge_mode != 2 || arb != 1 || ntier != 3 || timer_mid))
      `uvm_fatal(get_type_name(),
                 "+qos_by_lane needs +qos_merge=2 +arb_mode=1 +qos_tiers=3 rank rounds")
    if (rps_s != "" && rps_s != "all")
      `uvm_fatal(get_type_name(), {"+qos_rps=", rps_s, ": only all"})
    if (rps_s != "" && ntier != 1) `uvm_fatal(get_type_name(), "+qos_rps needs one tier")
    if ((mix || bounds == "edge") && (arb != 2 || ntier != 3))
      `uvm_fatal(get_type_name(), "+qos_mix and +qos_bounds=edge need +arb_mode=2 +qos_tiers=3")
    if (bounds == "edge") begin
      // Round 0 runs at the reset thresholds (0xA, 0x5); run_round() walks
      // them from there (edge_round()).
      qedge = 1'b1;
    end else if (bounds == "inv") begin
      // HP at or below NP (MAS 3.2.1: the Normal tier is empty). The
      // classifier tests HP first, so a QoS at or above HP is High even
      // when it is below NP: High is [HP, 15] and Low [0, HP-1].
      if (arb != 2 || ntier != 2)
        `uvm_fatal(get_type_name(), "+qos_bounds=inv needs +arb_mode=2 +qos_tiers=2")
      hp = $urandom_range(15, 1);
      np = $urandom_range(15, hp);
      k.feat.qos_to_hp = hp;
      k.feat.qos_to_np = np;
      hp_reset = 1'b0;
    end else if (bounds != "0" || mix) begin
      hp = $urandom_range(15, 2);
      np = $urandom_range(hp - 1, 1);
      k.feat.qos_to_hp = hp;
      k.feat.qos_to_np = np;
      hp_reset = 1'b0;
    end
    tier = '{0, 0, 0, 0};
    n_in = (ntier == 3 || hhl) ? 3 : (rps_s == "all") ? int'(cfg.n_rp) : 2;
    for (int i = 0; i < n_in; i++) begin
      int t = hhl ? ((i < 2) ? 3 : 1)
                  : (ntier == 3) ? 3 - i : (ntier == 2) ? 3 - 2 * i : eq01 ? 1 : 2;
      tier[rps[i]] = t;
      case (t)
        3: qos_of[rps[i]] = 4'($urandom_range(15, hp));
        2: qos_of[rps[i]] = 4'($urandom_range(hp - 1, np));
        default: qos_of[rps[i]] = 4'($urandom_range((bounds == "inv" ? hp : np) - 1, 0));
      endcase
    end
    k.feat.arb_mode = arb;
    foreach (k.feat.rp_prior[r]) begin
      if (r >= int'(cfg.n_rp)) continue;
      // Idle RPs get a random priority; PRIOR 0 reads as 1 (MAS 3.2.1).
      // +qos_prior0=1 puts every tier-1 RP on PRIOR 0.
      if (tier[r] == 0) k.feat.rp_prior[r] = $urandom_range(3);
      else if (tier[r] == 1 && (prior0 != 0 || $urandom_range(1) == 1)) k.feat.rp_prior[r] = 0;
      else k.feat.rp_prior[r] = tier[r];
    end
    // eq01: two RPs, PRIOR 0 and PRIOR 1, which must share a tier.
    if (eq01) begin
      k.feat.rp_prior[rps[0]] = 0;
      k.feat.rp_prior[rps[1]] = 1;
    end
    if (arb == 2) foreach (tier[r]) if (tier[r] != 0) k.feat.rp_prior[r] = $urandom_range(3);
    if (arb != 2) foreach (qos_of[r]) qos_of[r] = 4'($urandom_range(15));
    // Timer rounds: the two tiered RPs are High and Low; a third RP, if there
    // is one, is the Normal RP of the "after" rounds.
    if (timer_mid) begin
      rp_hi = (tier[rps[0]] == 3) ? rps[0] : rps[1];
      rp_lo = (tier[rps[0]] == 3) ? rps[1] : rps[0];
      if (cfg.n_rp >= 3) begin
        rp_fill = rps[2];
        k.feat.rp_prior[rp_fill] = 2;
        qos_of[rp_fill] = (arb == 2) ? 4'($urandom_range(hp - 1, np)) : 4'($urandom_range(15));
      end
    end
    if (timer == "sweep") timer = ($urandom_range(1) == 1) ? "promote" : "off";
    // Timer extremes (plan 13.22). TIMER_RESOLUTION 0 ticks every cycle
    // (MAS 3.2.1, starvation-prevention timer), so it promotes only
    // with a short threshold; THRESHOLD 0 promotes at once whatever the
    // resolution; 0xFFFF units outlast every round.
    case (timer)
      "promote": begin
        int thr[5] = '{1, 2, 4, 8, 16};
        int res[3] = '{1, 2, 4};
        k.feat.timer_threshold = thr[$urandom_range(4)];
        k.feat.timer_resolution = res[$urandom_range(2)];
      end
      "thr0": begin
        int res[3] = '{0, 1, 'hFFFF};
        k.feat.timer_threshold = 0;
        k.feat.timer_resolution = res[$urandom_range(2)];
      end
      "res0": begin
        k.feat.timer_threshold = $urandom_range(16, 1);
        k.feat.timer_resolution = 0;
      end
      "max": begin
        int res[2] = '{0, 'hFFFF};
        k.feat.timer_threshold = 'hFFFF;
        k.feat.timer_resolution = res[$urandom_range(1)];
      end
      "mid": begin
        // A walk over the timer pairs, one per two rounds (run_timer_round());
        // the first pair is programmed before activation. The shuffle is
        // redrawn while it comes out all rising or all falling, so a walk
        // over all six pairs both raises and lowers the resolution.
        int thr;
        int res;
        bit up;
        bit down;
        if (!rounds_set) rounds = 2 * N_PAIRS;
        foreach (pair_order[i]) pair_order[i] = i;
        do begin
          up = 1'b0;
          down = 1'b0;
          pair_order.shuffle();
          for (int i = 1; i < N_PAIRS; i++) begin
            if (pair_order[i] > pair_order[i - 1]) up = 1'b1;
            else down = 1'b1;
          end
        end while (!(up && down));
        `uvm_info(get_type_name(), $sformatf("timer pair order %p (resolution rises with the pair)",
                                             pair_order), UVM_LOW)
        draw_pair(pair_order[0], thr, res);
        k.feat.timer_threshold = thr;
        k.feat.timer_resolution = res;
      end
      "off": begin
        int thr[3] = '{'h400, 'h1000, 'hFFFF};
        int res[2] = '{'h400, 'hFFFF};
        k.feat.timer_threshold = thr[$urandom_range(2)];
        k.feat.timer_resolution = res[$urandom_range(1)];
      end
      default: `uvm_fatal(get_type_name(), {"bad +qos_timer=", timer})
    endcase
    if (ntier == 1) exp = aou_qos_order_chk::QOS_RR;
    else if (timer inside {"promote", "thr0", "res0"}) exp = aou_qos_order_chk::QOS_PROMOTE;
    else exp = aou_qos_order_chk::QOS_ORDER;
    // The late High burst (header): the first RP the round leaves idle, in
    // tier-order rounds; in timer rounds the RP after the Normal one.
    if (timer_mid) rp_late = (cfg.n_rp >= 4 && merge_mode != 2) ? rps[3] : -1;
    else if (exp == aou_qos_order_chk::QOS_ORDER && n_in < int'(cfg.n_rp)) rp_late = rps[n_in];
    if (rp_late >= 0) begin
      k.feat.rp_prior[rp_late] = 3;
      qos_of[rp_late] = 4'($urandom_range(15, hp));
    end
    jc.thr = k.feat.timer_threshold;
    jc.res = k.feat.timer_resolution;
    jc.hp = hp;
    jc.np = np;
    jc.hp_reset = hp_reset;
    jc.rr_mode = arb == 0 || arb == 3;
    jc.axi_mode = arb == 2;
    chk.merged = merged;
    `uvm_info(get_type_name(), $sformatf(
        {"arb_mode=%0d tiers=%p qos=%p prior=%p hp/np=%0d/%0d timer=%0d x %0d expect %s",
         "%s%s n=%0d"},
              arb, tier, qos_of, k.feat.rp_prior, hp, np, k.feat.timer_threshold,
              k.feat.timer_resolution, exp.name(), mix ? " mixed AxQOS" : "",
              qedge ? " AxQOS on the boundaries" : "", n), UVM_LOW)
    if (merge_mode == 1)
      `uvm_info(get_type_name(), $sformatf("every port merged onto one lane (rp_map %0h)",
                                           cfg.rp_map), UVM_LOW)
    if (merge_mode == 2)
      `uvm_info(get_type_name(), $sformatf(
          "ports to lanes %p: a merge group on lane %0d (rp_map %0h)", chk.lane, grp_lane,
          cfg.rp_map), UVM_LOW)
    if (rp_late >= 0)
      `uvm_info(get_type_name(), $sformatf("late High burst on RP%0d", rp_late), UVM_LOW)
  endfunction

  // Going up in arbiter index from hi, wrapping over n_idx, whether late
  // comes before lo: the first grant among them after one to hi goes to late
  // when the round-robin moves upward from the last grant (taken from the
  // RTL; header).
  static function bit late_first(int hi, int late, int lo, int n_idx);
    return (late - hi + n_idx) % n_idx < (lo - hi + n_idx) % n_idx;
  endfunction

  // Full-width single-beat WriteData of RP r, in granules.
  function int unsigned wdata_gran(int r);
    return cfg.rp_bytes[r] <= 32 ? 8 : cfg.rp_bytes[r] <= 64 ? 15 : 30;
  endfunction

  // Timer pairs of +qos_timer=mid: (threshold range, resolution range), each
  // reaching cg_qos_timer bins the others don't. The value is drawn inside
  // the ranges with (THRESHOLD - 1) x (RESOLUTION + 1) >= timer_floor.
  localparam int N_PAIRS = 6;
  localparam int PAIR_THR[N_PAIRS][2] = '{'{4, 255}, '{4, 255}, '{32, 63}, '{16, 31},
                                         '{8, 15}, '{7, 7}};
  localparam int PAIR_RES[N_PAIRS][2] = '{'{0, 0}, '{1, 1}, '{2, 3}, '{4, 7}, '{8, 15},
                                         '{16, 31}};
  int          pair_order[N_PAIRS];  // the walk's order of the pairs (setup())

  function void draw_pair(int p, output int thr, output int res);
    int rlo = PAIR_RES[p][0];
    // The smallest resolution in range for which the largest threshold
    // reaches the floor, then a threshold that does.
    while (rlo <= PAIR_RES[p][1] && (PAIR_THR[p][1] - 1) * (rlo + 1) < int'(timer_floor)) rlo++;
    if (rlo > PAIR_RES[p][1])
      `uvm_fatal(get_type_name(), $sformatf("timer pair %0d cannot reach %0d cycles", p,
                                            timer_floor))
    res = $urandom_range(PAIR_RES[p][1], rlo);
    thr = (int'(timer_floor) + res) / (res + 1) + 1;
    if (thr < PAIR_THR[p][0]) thr = PAIR_THR[p][0];
    thr = $urandom_range(PAIR_THR[p][1], thr);
  endfunction

  // Reprograms PRIOR_TIMER or the AxQOS thresholds between rounds (-1 leaves a
  // field). MAS 3.2.1 lets software change them in mission mode; between
  // rounds no request waits.
  task program_qos(int thr, int res, int hp, int np);
    aou_reg_qos_seq s = aou_reg_qos_seq::type_id::create("qos_round");
    prep_reg(s);
    s.timer_threshold = thr;
    s.timer_resolution = res;
    s.qos_to_hp = hp;
    s.qos_to_np = np;
    s.start(null);
  endtask

  // The tier of an AxQOS (MAS 3.2.1, AXI QoS): High from AXI_QOS_TO_HP, else
  // Normal from AXI_QOS_TO_NP, else Low.
  function int qos_tier(bit [3:0] q);
    return (int'(q) >= jc.hp) ? 3 : (int'(q) >= jc.np) ? 2 : 1;
  endfunction

  // AxQOS of request i of RP rp (on the boundaries, a Normal RP's first
  // request is HP - 1, so the oldest one waiting sits on the HP boundary).
  function bit [3:0] qos_for(int rp, int unsigned i);
    if (rp == rp_late) return 4'($urandom_range(15, jc.hp));
    if (mix) begin
      case ($urandom_range(2))
        0: return 4'($urandom_range(15, jc.hp));
        1: return 4'($urandom_range(jc.hp - 1, jc.np));
        default: return 4'($urandom_range(jc.np - 1, 0));
      endcase
    end
    if (qedge) case (tier[rp])
      3: return 4'(jc.hp);
      2: return 4'((i % 2 == 0) ? jc.hp - 1 : jc.np);
      default: return 4'(jc.np - 1);
    endcase
    return qos_of[rp];
  endfunction

  task body();
    time t0;
    link_up();
    configure_dut();
    activate(($urandom_range(1) == 1) ? AOU_T1_BY_APB : AOU_T1_BY_BOTH, AOU_T1_ORDER_RANDOM);
    t0 = $time;
    wait_cycles(1);
    jc.t_cyc = $time - t0;
    for (int unsigned s = 0; s < sessions; s++) begin
      if (s != 0) new_session();
      for (int unsigned r = s * rounds; r < (s + 1) * rounds; r++) begin
        if (timer_mid) run_timer_round(r);
        else run_round(r);
      end
    end
    drain();
  endtask

  // +qos_sessions: new arbitration settings between two activations (header).
  task new_session();
    int was[4] = tier;
    drain();
    deactivate(($urandom_range(1) == 1) ? AOU_T1_BY_APB : AOU_T1_BY_BOTH);
    do setup(); while (tier == was);
    configure_dut();
    activate(($urandom_range(1) == 1) ? AOU_T1_BY_APB : AOU_T1_BY_BOTH, AOU_T1_ORDER_RANDOM);
  endtask

  // Issues n reads and n single-beat writes on RP rp (per-request AxQOS from
  // qos_for) without waiting; the sequences go to seqs.
  task issue(int rp, int unsigned r, int unsigned nn, ref aou_burst_seq seqs[$]);
    for (int d = 0; d < 2; d++) begin
      aou_burst_seq s;
      s = aou_burst_seq::type_id::create($sformatf("q%0d_rp%0d_%0d", r, rp, d));
      s.n = nn;
      s.dir = d == 0 ? AOU_AXI_RD : AOU_AXI_WR;
      s.base = chk.base + 64'(rp) * chk.stride + 64'(r) * 64'h10_0000 + 64'(d) * 64'h8_0000;
      s.qos = qos_of[rp];
      for (int unsigned i = 0; i < nn; i++) s.qos_q.push_back(qos_for(rp, i));
      s.id = 10'(16 * d);
      seqs.push_back(s);
      fork
        automatic aou_burst_seq ss = s;
        automatic int arp = rp;
        ss.start(p_sequencer.s_mgr_sqr[arp]);
      join_none
    end
  endtask

  // The round's requests for aou_qos_order_chk::judge() at stage st:
  // handshake times, tier (RPn_PRIOR, or the AxQOS in AXI QoS) and AxQOS, by
  // address.
  function void collect(aou_burst_seq seqs[$], int tr[4], aou_qos_order_chk::stage_e st,
                        ref aou_qos_order_chk::req_t req[bit [63:0]]);
    int prior[4];
    foreach (prior[l]) prior[l] = int'(k.feat.rp_prior[l]);
    foreach (seqs[i]) foreach (seqs[i].done_q[k]) begin
      aou_axi_txn t = seqs[i].done_q[k];
      aou_qos_order_chk::req_t e;
      int rp = chk.local_rp(t.addr);
      e.ta = t.t_addr;
      e.tv = (seqs[i].dir == AOU_AXI_WR && t.t_wlast > t.t_addr) ? t.t_wlast : t.t_addr;
      e.tp = t.t_valid;
      // The merge group: presented, not accepted (header). An AW competes in
      // its group without its W data: the group takes W only after granting it.
      if (st == aou_qos_order_chk::ST_GROUP) begin
        e.ta = t.t_valid;
        e.tv = t.t_valid;
      end
      e.qos = t.qos;
      e.tier = jc.axi_mode ? qos_tier(t.qos) : (jc.rr_mode ? 2 : tr[rp]);
      e.stier = e.tier;
      // Between lanes under Port QoS a request has its lane's level, the
      // lane's own RPx_PRIOR (PRIOR 0 reads as 1), not its port's (MAS 3.10.4).
      if (st == aou_qos_order_chk::ST_LANES && !jc.axi_mode && !jc.rr_mode) begin
        e.tier = (prior[chk.lane[rp]] == 0) ? 1 : prior[chk.lane[rp]];
      end
      req[t.addr] = e;
    end
  endfunction

  // Hands a round to the checker: one stage without merged ports; with them
  // the merge group, and with +qos_merge=2 the lanes too.
  function void judge_round(aou_burst_seq seqs[$], int tr[4], time t_from, string tag);
    aou_qos_order_chk::req_t req[bit [63:0]];
    if (!merged) begin
      collect(seqs, tr, aou_qos_order_chk::ST_CORE, req);
      chk.judge(t_from, req, jc, tag);
      return;
    end
    collect(seqs, tr, aou_qos_order_chk::ST_GROUP, req);
    chk.judge(t_from, req, jc, {tag, ", merge group"}, aou_qos_order_chk::ST_GROUP, grp_lane);
    if (merge_mode != 2) return;
    req.delete();
    collect(seqs, tr, aou_qos_order_chk::ST_LANES, req);
    chk.judge(t_from, req, jc, {tag, ", lanes"}, aou_qos_order_chk::ST_LANES);
  endfunction

  // Cycles from t_rel to the first request of RP rp sent after one of RP
  // rp_late, the later of ReadReq and WriteReq (-1 if none): how soon after
  // release the late burst takes part in the High round-robin.
  function int late_meet(time t_rel, int rp);
    bit [3:0] cls_req[2] = '{AOU_MT_RREQ, AOU_MT_WREQ};
    int c_max = -1;
    chk.flush();
    foreach (cls_req[c]) begin
      bit late = 1'b0;
      foreach (chk.ents[i]) begin
        if (chk.ents[i].t < t_rel || chk.ents[i].mt != cls_req[c]) continue;
        if (chk.ents[i].rp == rp_late) late = 1'b1;
        else if (late && chk.ents[i].rp == rp) begin
          int cy = int'((chk.ents[i].t - t_rel) / jc.t_cyc);
          if (cy > c_max) c_max = cy;
          break;
        end
      end
    end
    return c_max;
  endfunction

  // Starvation-timer round (+qos_timer=mid), "before" or "after" (header).
  // Round r uses timer pair pair_order[min(r / 2, N_PAIRS - 1)] (see below).
  task run_timer_round(int unsigned r);
    aou_burst_seq seqs[$];
    int  tr[4] = '{0, 0, 0, 0};
    time t_from;
    time t_rel;
    longint unsigned pmin;
    longint unsigned pmax;
    bit  after = rp_fill >= 0 && (r % 2 == 1);
    string kind = after ? "after" : "before";
    // Round 0 runs with the pair setup() programmed.
    // A new pair every second round until the last; later rounds keep it.
    if (r > 0 && r % 2 == 0 && r / 2 < N_PAIRS) begin
      int thr;
      int res;
      draw_pair(pair_order[r / 2], thr, res);
      program_qos(thr, res, -1, -1);
      jc.thr = thr;
      jc.res = res;
    end
    pmin = (longint'(jc.thr) - 1) * (longint'(jc.res) + 1) + 1;
    pmax = longint'(jc.thr) * (longint'(jc.res) + 1);
    tr[rp_hi] = 3;
    tr[rp_lo] = 1;
    if (after) tr[rp_fill] = 2;
    if (rp_late >= 0) tr[rp_late] = 3;
    hold_tx();
    t_from = $time;
    if (!after) begin
      // The late High burst `margin` + 40 after the Low requests are issued
      // (room for their handshakes, W data included, to come first); the
      // release rel_lead cycles before their earliest promotion.
      longint unsigned d = longint'($urandom_range(rel_lead_max, rel_lead_min));
      longint unsigned w = 0;
      issue(rp_hi, r, n, seqs);
      wait_cycles(200);
      issue(rp_lo, r, n_lo, seqs);
      if (rp_late >= 0) begin
        w = longint'(chk.margin) + 40;
        wait_cycles(int'(w));
        issue(rp_late, r, n_late, seqs);
      end
      if (pmin > d + w) wait_cycles(int'(pmin - d - w));
      t_rel = $time;
      release_tx();
    end else begin
      // The High backlog first, so the Low requests wait at the arbiter
      // behind it; the Normal backlog once the first Low request must be
      // High (`margin` after its handshake plus THRESHOLD x (RESOLUTION + 1)),
      // then release. The Normal requests cannot be promoted first. On four
      // RPs the late High burst comes `margin` + 40 after the Normal backlog,
      // before the release: a promoted Low request sent after one of its
      // requests (the role draw makes that the first grant after release)
      // shows the Normal ones were at the arbiter at its grant, so the
      // checker can count it (cg_qos_judge timer_promoted).
      issue(rp_hi, r, (merge_mode == 2) ? n + n_hi_add : n, seqs);
      wait_cycles(int'(chk.margin) + 8);
      issue(rp_lo, r, n_lo, seqs);
      wait_cycles(int'(pmax) + int'(chk.margin) + 8 + int'($urandom_range(16)));
      issue(rp_fill, r, n, seqs);
      if (rp_late >= 0) begin
        wait_cycles(int'(chk.margin) + 40);
        issue(rp_late, r, n_late, seqs);
      end
      wait_cycles(int'(chk.margin) + 16);
      t_rel = $time;
      release_tx();
    end
    wait fork;
    `uvm_info(get_type_name(), $sformatf(
        "timer round %0d (%s): High RP%0d, Low RP%0d%s, threshold %0d resolution %0d%s", r,
        kind, rp_hi, rp_lo, after ? $sformatf(", Normal RP%0d", rp_fill) :
        "", jc.thr, jc.res, (!after && rp_late >= 0) ? $sformatf(
        "; RP%0d sent %0d cycles after release, after a late High request",
        rp_hi, late_meet(t_rel, rp_hi)) : ""), UVM_LOW)
    judge_round(seqs, tr, t_from, $sformatf("timer round %0d (%s)", r, kind));
  endtask

  // +qos_bounds=edge: round 0 at the reset thresholds, then odd rounds at a
  // drawn pair and even ones back at reset.
  task edge_round(int unsigned r);
    if (r == 0) return;
    if (r % 2 == 1) begin
      int hp, np;
      do begin
        hp = $urandom_range(15, 2);
        np = $urandom_range(hp - 1, 1);
      end while (hp == aou_t1_feature_cfg::RST_QOS_TO_HP &&
                 np == aou_t1_feature_cfg::RST_QOS_TO_NP);
      jc.hp = hp;
      jc.np = np;
    end else begin
      jc.hp = aou_t1_feature_cfg::RST_QOS_TO_HP;
      jc.np = aou_t1_feature_cfg::RST_QOS_TO_NP;
    end
    jc.hp_reset = r % 2 == 0;
    program_qos(-1, -1, jc.hp, jc.np);
  endtask

  task run_round(int unsigned r);
    aou_burst_seq seqs[$];
    int           order[$];
    bit           inq[bit [63:0]];
    bit           inq_w[bit [63:0]];
    time          t_from;
    time          t_rel;
    int           tr[4] = tier;
    foreach (tier[p]) if (tier[p] != 0) order.push_back(p);
    if (qedge) edge_round(r);
    // Round-robin: the lowest RP first, since check_rr takes the last RP
    // issued as the one that must win the round-robin turns. Promotion: the
    // lowest tier first, so it waits behind the higher ones. Tier order: a
    // random order of the tiers, but High, Normal, Low on the AxQOS
    // boundaries, and High before Low in round 0 with hi_first (setup()).
    // On merged ports round-robin goes highest RP first instead (check_rr is
    // not run there): a round-robin turn is shown only when a later-presented
    // port is granted while earlier ones wait (header), and after the first
    // port the turn passes to the next index, here the last one presented.
    if (exp == aou_qos_order_chk::QOS_RR && merged) order.rsort();
    else if (exp == aou_qos_order_chk::QOS_RR) order.sort();
    else if (exp == aou_qos_order_chk::QOS_PROMOTE) order.sort() with (tier[item]);
    else if (qedge) order.rsort() with (tier[item]);
    else order.shuffle();
    if (hi_first && r == 0) begin
      int h[$] = order.find_first_index(p) with (tier[p] == 3);
      int l[$] = order.find_first_index(p) with (tier[p] == 1);
      if (l[0] < h[0]) begin
        int p = order[l[0]];
        order[l[0]] = order[h[0]];
        order[h[0]] = p;
      end
    end
    hold_tx();
    t_from = $time;
    foreach (order[i]) begin
      issue(order[i], r, n, seqs);
      wait_cycles(gap);
    end
    // The late High burst, after every tier, then `margin` + 16 cycles for it
    // to reach the arbiter. check_round() leaves it out (tier 0 there): it
    // arrives after the other tiers' requests, some of which the held TX may
    // already have granted, so its place relative to them is not a tier-order
    // outcome. judge() takes it as High.
    if (rp_late >= 0) begin
      tr[rp_late] = 3;
      issue(rp_late, r, n_late, seqs);
      wait_cycles(int'(chk.margin) + 16);
    end
    t_rel = $time;
    release_tx();
    wait fork;
    foreach (seqs[i]) foreach (seqs[i].done_q[k])
      if (seqs[i].done_q[k].t_addr < t_rel) begin
        inq[seqs[i].done_q[k].addr] = 1'b1;
        if (seqs[i].dir == AOU_AXI_WR && seqs[i].done_q[k].t_wlast < t_rel)
          inq_w[seqs[i].done_q[k].addr] = 1'b1;
      end
    `uvm_info(get_type_name(), $sformatf(
        "round %0d: tiers %p, %0d of %0d requests (%0d writes with data) accepted before release",
                                         r, tr, inq.num(), n * 2 * order.size() +
                                         ((rp_late >= 0) ? 2 * n_late : 0), inq_w.num()),
              UVM_LOW)
    // Each RP carries one tier (FEAT-R11..R14), unless +qos_mix=1. Not on
    // merged ports: these span checks take every request accepted before
    // release to be waiting at the arbiter, while a merge group commits one
    // request to the full lane before release, and each port has only its
    // presented head waiting (header); judge() needs neither assumption.
    if (!mix && !merged) chk.check_round(t_from, tier, inq, inq_w, exp, $sformatf("round %0d", r));
    judge_round(seqs, tr, t_from, $sformatf("round %0d", r));
  endtask
endclass
