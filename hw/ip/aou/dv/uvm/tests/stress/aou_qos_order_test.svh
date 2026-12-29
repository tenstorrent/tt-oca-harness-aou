// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// QoS arbitration order with a TX backlog (plan 13.1-13.22; rules
// FEAT-R11..R14, FEAT-R35..R37). Multi-RP builds only. Plusargs:
//   +arb_mode=0|1|2|3    round-robin, Port QoS, AXI QoS, reserved (3 behaves
//                        as round-robin, MAS 3.2.1)
//   +qos_tiers=3|2|eq|eq01|hhl  three RPs on high/normal/low, two RPs on
//                        high/low, two RPs on one tier (round-robin among
//                        equals), two RPs with PRIOR 0 and PRIOR 1 (one tier:
//                        0 reads as 1), or two RPs on high and one on low
//   +qos_prior0=1        every low-tier RP (tier 1) programmed with PRIOR 0
//   +qos_timer=off|promote|sweep|thr0|res0|max|mid  starvation timer far beyond
//                        the test, short enough to promote the low tier, a
//                        random one of the two, or the extremes: THRESHOLD 0
//                        (promotes at once), RESOLUTION 0 with a short
//                        threshold (promotes), THRESHOLD 0xFFFF (never within
//                        the test);
//                        mid: a walk over six TIMER_THRESHOLD and
//                        TIMER_RESOLUTION pairs inside the run (12 rounds by
//                        default; +qos_rounds above 12 repeats the last
//                        pair; fewer use only the first pairs), in a
//                        shuffled order that is neither all rising nor all
//                        falling, so 12 rounds both raise and lower
//                        TIMER_RESOLUTION at least once, each with
//                        (THRESHOLD - 1) x
//                        (RESOLUTION + 1) of 160 cycles or more; rounds
//                        judging that a Low request is not promoted before
//                        its count can reach the threshold (plan 13.9,
//                        13.10), and that once it must have been promoted it
//                        does not wait behind Normal requests
//   +qos_bounds=1|inv|edge  random AXI_QOS_TO_HP > AXI_QOS_TO_NP, HP at or
//                        below NP (empty Normal tier; arb_mode 2, two tiers),
//                        or AxQOS on the boundaries: HP on High, HP - 1 and NP
//                        on Normal, NP - 1 on Low (arb_mode 2, three tiers;
//                        rounds alternate between the reset thresholds and
//                        a drawn pair)
//   +qos_mix=1           every request its own AxQOS from all three tiers
//                        (arb_mode 2, three tiers)
//   +qos_rps=all         round-robin rounds on every RP
//   +qos_n=N             requests per RP and direction in a round (8); timer
//                        rounds put N on the High and Normal RPs, 8 on the
//                        Low RP and 3 in the late burst (with
//                        +qos_merge=2: N on the Low RP, N + 24 on the High
//                        RP in the rounds that release after the promotion,
//                        no late burst); more than the DUT buffers keeps
//                        requests arriving after release, which the
//                        round-robin judgement needs
//   +qos_rounds=N
//   +qos_sessions=N      N activations with +qos_rounds rounds each and the
//                        arbitration settings drawn again between them, with
//                        no core reset (tier-order rounds, no +qos_merge);
//                        without +arb_mode each takes Port or AXI QoS
//   +qos_merge=1         every port merged onto one lane (MAS 3.10.4), so the
//                        round's requests meet at the merge group's arbiter
//                        and only that lane carries traffic; judged from when
//                        each request was presented (aou_qos_order_vseq); not
//                        with +rp_map
//   +qos_merge=2         three or more RPs: two ports merged onto the lane of
//                        one of them, the others on their own lanes, so the
//                        group's arbiter and then the TX core's arbitration
//                        between the merged lane and the others are both
//                        judged (MAS 3.10.4, two-stage); not with +rp_map
//   +qos_by_lane=1|0     +qos_merge=2 Port QoS rank rounds (+arb_mode=1
//                        +qos_tiers=3): 1 always puts the High tier on the
//                        group's other port and the Low tier on the lane's
//                        owner, so the High requests meet the other lanes
//                        at the lane's Low level, in the first round with
//                        High issued before Low; 0 never does; by default
//                        half the seeds do (aou_qos_order_vseq)
class aou_qos_order_test extends aou_dp_base_test;
  `uvm_component_utils(aou_qos_order_test)

  aou_qos_order_chk chk;
  int unsigned merge;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_qos_order_vseq";
    use_dp_seq = 1'b0;
  endfunction

  function void set_knobs();
    k.dir = AOU_T1_L2R;
    k.feat = aou_t1_feature_cfg::type_id::create("feat");
  endfunction

  function void configure();
    super.configure();
    if (cfg.n_rp < 2) `uvm_fatal(get_type_name(), "needs a multi-RP CONFIG (4x512-sp64)")
    // Ports merged onto a lane are arbitrated twice, first inside their
    // group, then the lane against the other lanes (MAS 3.10.4), and
    // aou_qos_order_chk judges each stage on its own. The mapping is either
    // disabled (the TX core's arbitration between lanes), or with
    // +qos_merge=1 every port is merged onto one lane: the other lanes are
    // idle, the lane's buffer is in order, and the FDI order is the group
    // arbiter's grant order. The lane is drawn among all ports, so on a
    // mixed-width build the group may hold ports wider and narrower than its
    // lane. With +qos_merge=2 two ports drawn at random are merged onto the
    // lane of one of them and the others keep their own lanes: the group's
    // order is that of its lane on the FDI, and the lanes meet in the TX core.
    // The checker needs every lane on the remote die, so the remote die keeps
    // the DUT's RP count and the bench's default width.
    if ($value$plusargs("qos_merge=%d", merge) && merge != 0) begin
      bit [8:0] v = 9'h001;
      int unsigned lane = $urandom_range(cfg.n_rp - 1);
      if (cfg.rp_map != -2) `uvm_fatal(get_type_name(), "+qos_merge sets the mapping: no +rp_map")
      if (merge == 2) begin
        int unsigned p[$];
        if (cfg.n_rp < 3) `uvm_fatal(get_type_name(), "+qos_merge=2 needs three or more RPs")
        for (int unsigned r = 0; r < cfg.n_rp; r++) p.push_back(r);
        p.shuffle();
        for (int unsigned r = 0; r < 4; r++) v[1 + 2 * r +: 2] = 2'(r);
        v[1 + 2 * p[1] +: 2] = 2'(p[0]);
      end else begin
        for (int unsigned r = 0; r < 4; r++) v[1 + 2 * r +: 2] = 2'(lane);
      end
      cfg.rp_map = int'(v);
    end else begin
      cfg.rp_map_pct = 0;
    end
    cfg.remote_count_draw = 1'b0;
    cfg.remote_width_draw = 1'b0;
    // The checker assumes no RP waits for credit (credit-limited arbitration
    // is not what it judges), so the remote die advertises request and
    // WriteData buffers for a whole round; the vseq checks the round fits.
    // The test sends local to remote only, so ReadData and WriteResp keep
    // their depths.
    cfg.l3_cfg.rx_depth[AOU_CC_WREQ] = 512;
    cfg.l3_cfg.rx_depth[AOU_CC_RREQ] = 512;
    cfg.l3_cfg.rx_depth[AOU_CC_WDATA] = 2048;
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    chk = aou_qos_order_chk::type_id::create("chk", this);
    uvm_config_db#(aou_qos_order_chk)::set(null, "*", "qos_chk", chk);
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    env.l3.ap_rx_msg.connect(chk.fifo.analysis_export);
    chk.rm = env.regs.model;
  endfunction
endclass
