// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Configuration of the T1 environment. new() fills every agent config with
// the build's defaults; a test changes fields before the env's build_phase
// (aou_base_test::configure()).
class aou_t1_env_cfg extends uvm_object;
  `uvm_object_utils(aou_t1_env_cfg)

  int unsigned   n_rp = AOU_T1_RP_COUNT;
  int unsigned   remote_rp_count = 0;       // the remote die's RP count; 0 = n_rp (MAS 3.10.1)
  int unsigned   rp_bytes[];               // DUT AXI data bytes per RP
  int unsigned   remote_bytes = 64;        // remote die's AXI data width (WriteData DLENGTH)
  int unsigned   rp_remote_bytes[];        // per RP; 0 = remote_bytes
  // The remote die's RP count and per-RP widths are drawn in finalize() from
  // remote_wts (draw_remote()), per test and seed. A test that needs a fixed
  // remote die clears remote_count_draw or remote_width_draw and sets the fields
  // above itself; +remote_rp_count and +remote_bytes do the same from the command
  // line, and +remote_wts=default|perf|stress or +remote_wts=<matched>,<width>,
  // <fewer>,<more>,<mixed>[,<merge>] replaces the weights.
  aou_t1_remote_wts_t remote_wts;
  aou_t1_remote_kind_e remote_kind;        // the kind drawn (for the log and coverage)
  bit            remote_count_draw = 1'b1;
  bit            remote_width_draw = 1'b1;
  // +remote_kind=matched|width|fewer|more|mixed: the kind of remote die on
  // every seed, its RP count and widths still drawn within the kind. Unlike a
  // +remote_wts override it leaves the profile in charge of everything else,
  // so env.cg_stim_draw still samples the profile with the kind
  // (set_remote_kind()). -1: drawn from remote_wts.
  int            remote_kind_pin = -1;
  // The fewest RPs the drawn remote die may have: a directed test that works on
  // RP r of both dies sets r + 1 (a remote die with more RPs is still drawn).
  int unsigned   remote_rp_min = 1;
  aou_t1_rwreq_e remote_wreq = AOU_RWREQ_AWSIZE;  // remote WriteReq and WriteData sizing
  int unsigned   remote_max_burst = 256;   // remote splitter's longest burst (2^n beats)
  bit            remote_max_burst_rand = 1'b0;  // re-pick it while the remote is idle
  // Activation message format the DUT and the remote die use. v0.8: the
  // ActivateReq is 4 granules and carries the profile of each RP (Ch. 11,
  // PROFILE_CFG_RPn / PROFILE_RMT_RPn); the other Activation messages are
  // unchanged but for PropertyReq, which v0.8 reserves.
  aou_spec_rev_e spec_rev = AOU_SPEC_V08;
  // v0.8 8.3.3 ERROR state in the remote model on an out-of-sequence Req/Ack.
  // Off: the model keeps the v0.7 reaction (it still answers a late
  // ActivateReq) and the tests their expectations. The DUT answers neither a
  // late ActivateReq nor a late ActivateAck and requests LinkReset (MAS 7.2.3).
  bit            error_state_en = 1'b0;
  // Asymmetric RP mapping (ASYMMETRIC_RP_PROC_CON, MAS 3.10.4): the register
  // value the base sequence programs while the DUT is DISABLED, before the
  // first activation and again after any reset that cleared it. -2: drawn in
  // finalize(); -1: left at its reset value. rp_map_pct is the share of seeds
  // that enable the mapping (+rp_map_pct); +rp_map=<hex> sets the value. The
  // checkers follow the register mirror, never this field.
  int            rp_map = -2;
  int unsigned   rp_map_pct = 50;
  // Set by a test whose traffic needs every DUT port routed: when the drawn
  // remote die has fewer RPs than the DUT, the drawn mapping is enabled and
  // merges the ports onto lanes that die has (draw_rp_map()).
  bit            rp_map_merge_fewer = 1'b0;
  // +rp_map_bad=<cycles>: on a 2- or 3-RP build, once per test, in a window
  // where the DUT is DISABLED with no S-port traffic, software writes an
  // invalid mapping (ASYMMETRIC_RP_EN set and an RPn_TX_RP_SEL of RP_COUNT or
  // above) and corrects it that many core cycles later. MAS 3.10.3
  // (Misconfiguration Behavior) defines the result: no S port accepts a
  // request meanwhile (aou_t1_rp_map_chk FEAT-R32). 0: never.
  int unsigned   rp_map_bad = 0;

  // The stimulus profile (aou_t1_profile.svh): the weights randomize_knobs()
  // draws every knob group from, and the stress phases aou_t1_stim_ctl runs
  // (phases_en; +phases=0|1 turns them off or on over the profile's choice).
  aou_t1_profile_t prof;
  bit              phases_en;
  // Overrides on top of the profile, for the run log (empty without them):
  // knob groups taken from another profile (+<group>_wts, set_group_wts()) and
  // DUT features forced on or off in the draw (+feat, set_feat()).
  string           wts_note = "";
  string           feat_note = "";
  // The features +feat forces on (set_feat()): their draw never lands on the
  // reset value. Only these change the draw; without +feat it is as before.
  bit              feat_on[string];
  // The low-power setting +feat=lp asks for: "on" (a heartbeat), "mode0"
  // (low-power mode off), "short" (a heartbeat threshold of 1 to 4 cycles) or
  // "long" (8 or 255); empty: drawn.
  string           lp_want = "";
  // The remote die's flit layout and credit return this seed (draw_layout(),
  // draw_credit()).
  aou_t1_layout_e  layout = AOU_T1_LAYOUT_DUT;
  aou_t1_credit_e  credit = AOU_T1_CREDIT_DUT;
  // The remote die announces non-basic profiles this seed (draw_remote_profile()).
  bit              remote_profile_on;
  // The burst-length caps in effect, for the log (cap_m_lens()).
  protected string cap_note = "";

  // DUT features drawn per test and seed from the profile's feature group
  // (draw_features()); aou_base_test_seq::program_features() writes them while
  // the DUT is DISABLED, before the first activation and again after every
  // core reset (which returns them to their reset values). -1 leaves a field at
  // its reset value. A field a test sets itself (pin(): its dp knobs at build,
  // any program_cfg() later) is left out of the draw, so the test's value wins;
  // +feat=<name>:on|off,... forces single features on or off in the draw
  // (set_feat()), and +feat_draw=0 turns the draw off.
  aou_t1_feature_cfg feat;
  aou_t1_feature_cfg pinned;
  bit                feat_draw = 1'b1;
  // The test lets its reactivations draw the static configuration again
  // (redraw_static()), on the profile's redraw_pct percent of them;
  // +redraw_pct=N turns it on in any test with that share (0: off).
  bit                redraw_en = 1'b0;
  protected int unsigned n_redraw;      // reactivations offered a redraw
  protected string       redraw_sfx;    // names a redraw's streams ("" for the seed's draw)
  protected bit          rp_map_drawn;  // the mapping is the draw's, not the test's
  // Shape of the random traffic of the "rand" traffic profile, from the same
  // group: the longest burst (AxLEN), the share of exclusive accesses and of
  // requests narrower than 32 bytes (aou_axi_rand_seq small_size_pct).
  int unsigned       rand_max_len = 63;
  int unsigned       rand_lock_pct = 0;
  int unsigned       rand_small_pct = 0;
  // The share of random requests that are narrow (under 32 bytes) and 16 to
  // 256 beats long (aou_axi_rand_seq small_long_pct), on a share of the seeds
  // with bursts up to 256 beats (narrow_long_pct).
  int unsigned       rand_small_long_pct = 0;
  // Address and ID breadth (draw_breadth()). On addr_far_pct percent of the
  // seeds the random traffic's windows move by addr_far, a random offset at or
  // above 2^39 (aou_t1_traffic_cfg::far_ok), so the address bits above the
  // fixed windows reach the DUT; on id_far_pct percent every local and remote
  // manager's random IDs are spread over the 10-bit ID space (aou_axi_cfg::
  // id_map). +addr_far_pct=N and +id_far_pct=N set the shares (100: every seed).
  int unsigned       addr_far_pct = 50;
  int unsigned       id_far_pct = 50;
  bit [63:0]         addr_far = 64'd0;
  bit                id_far = 1'b0;
  // Percent of filling S-port directions (fill_hold) whose local manager may
  // keep up to 8 requests more than the port's limit S_RD_MO_CNT/S_WR_MO_CNT
  // in flight; each RP's reads and writes draw their own (fill_over()). The
  // DUT holds them back where it enforces the limit (+fill_over_pct=N, the
  // only way to set it: randomize_knobs() draws it before a test's configure()).
  int unsigned       fill_over_pct = 50;
  // Remote error pages (add_remote_err_pages(); +remote_err_pct=N, default 0:
  // none): N percent of the 4 KB pages of every RP's random-traffic window
  // answer from the remote die's memory with SLVERR or DECERR.
  int unsigned       remote_err_pct = 0;

  // Agent configs
  ucie_fdi_cfg   fdi_cfg[AOU_T1_N_PHY];
  ucie_lsm_cfg   lsm_cfg;
  aou_l3_cfg     l3_cfg;
  aou_axi_cfg    s_mgr_cfg[];              // local managers on the S ports
  aou_axi_cfg    m_sub_cfg[];              // local subordinates on the M ports
  aou_axi_cfg    r_mgr_cfg[];              // remote managers (through L3)
  aou_axi_cfg    remote_cfg;               // remote AXI model behind the L4a adapter
  aou_apb_cfg    apb_cfg;
  aou_mem        local_mem;                // shared by every M-port subordinate

  // Timing profiles applied at build (local agents; remote model latency)
  aou_axi_timing_e local_timing = AOU_AXI_TIMING_RANDOM;
  int unsigned     remote_lat_max = 20;

  // L1 stimulus of the flits L3 sends to the DUT
  int unsigned   l1_cancel_pct = 10;
  int unsigned   l1_bubble_pct = 10;
  int unsigned   l1_gap_pct = 10;
  bit            l1_cancel_mix = 1'b0;     // cancel plans over every shape, repeats included

  // System model on an FDI link-down (LinkReset, LinkError or Disabled,
  // whoever started it; a deactivation never takes the link down). The
  // owners' documents assign AOU_SW_RESET only to the
  // LinkReset AOU_CORE requests itself (MAS 7.3.6) and are silent on the
  // rest; AoU v0.8 reads as the interface state not surviving an FDI reset.
  // With this set, software or the system reset controller resets both dies
  // (AOU_SW_RESET, the remote die's reset) while the link is down, unless
  // both are cleanly DISABLED with no activation message pending or in
  // flight; the dies then activate again from DISABLED.
  // +sysrst_on_linkdown=0 turns it off (docs/DECISIONS.md D18).
  bit            sysrst_on_linkdown = 1'b1;

  // Check enables
  bit            sb_en = 1'b1;
  // aou_t1_attr_chk: request attributes, exclusive responses and FLEX across the link.
  bit            attr_chk_en = 1'b1;
  // AOU_FDI_CHECKER on the PHY the test selects (tb_top). The checker supports
  // 32/64/128 B beats only, so a 256 B build (FDI_CONFIG 5) has none.
  bit            fdi_chk_en = AOU_T1_BEAT0 <= 128;
  bit            status_en = 1'b1;
  // Local software answers INT_ACTIVATE_START / INT_DEACTIVATE_START.
  bit            sw_isr_en = 1'b1;
  // Before DEACTIVATE_START the local software stops issuing (MAS 7.3.5);
  // 0 only in a negative test that declares what follows. Drain: it also
  // waits for every response first.
  bit            sw_hold_on_deact = 1'b1;
  // +v0p9draft: hold the DUT to expectations added after v0.7.1, which the
  // DUT implements; the peg is the v0.9 draft until that revision is
  // accepted. Today: AOU-R6, an Activation message shares its flit only with
  // one CrdtGrant after an ActivateReq/Ack or with responses after a
  // DeactivateReq (4.4). The v0.8 limit of 2 other Misc per half-flit (AOU-R7)
  // is checked either way. Further DUT checks from the v0.9 draft belong
  // behind the same switch.
  bit            v0p9draft;
  bit            sw_drain_before_deact = 1'b0;
  // aou_t1_rx_fifo_chk (T1-C41, T1-L40, T1-L46) and the messages per RP and
  // class it allows past the RX FIFO (register slice, splitter, width converter).
  bit            rx_fifo_chk_en = 1'b1;
  int unsigned   rx_fifo_slack = 8;

  // aou_t1_crd_flow_chk bounds, in cycles the Adapter takes a beat: a credit
  // class may stall this long while an RP has credit and work for it and another
  // RP is starved (T1-C01; covers the TX pipeline and a flit boundary), or at
  // all (T1-C02). +crd_block_cycles / +crd_idle_cycles override them.
  int unsigned   crd_block_cycles = 256;
  int unsigned   crd_idle_cycles = 4096;
  // The per-RP wait of a class (T1-C43): cycles the Adapter takes a beat and
  // no AXI port holds the DUT back, in which an RP holds credit and work for
  // the class and is next in its order, without a message of the class on
  // that RP. The longest wait seen over the stress, link and datapath lists on
  // every config, with extra seeds of the long-burst and backpressure
  // scenarios, was about 250 cycles (a WriteResp); most classes stay under 50.
  // +crd_starve_cycles overrides it.
  int unsigned   crd_starve_cycles = 500;

  // Time-outs in core clock cycles
  int unsigned   link_timeout = 20000;
  int unsigned   act_timeout = 20000;
  int unsigned   drain_timeout = 200000;   // cycles without progress for T1-V06 and T1-V08

  function new(string name = "aou_t1_env_cfg");
    super.new(name);
    lsm_cfg = ucie_lsm_cfg::type_id::create("lsm_cfg");
    lsm_cfg.n_phy = AOU_T1_N_PHY;
    // The Adapter answers the DUT's lp_linkerror by itself, as a UCIe Adapter
    // does (react_linkerror_en, on by default in ucie_lsm_cfg); +ucie_react_linkerror=0
    // leaves it to the test's recover().
    foreach (fdi_cfg[p]) begin
      fdi_cfg[p] = ucie_fdi_cfg::type_id::create($sformatf("fdi_cfg%0d", p));
      fdi_cfg[p].phy = p;
      fdi_cfg[p].beat_bytes = p == 0 ? AOU_T1_BEAT0 : AOU_T1_BEAT1;
      fdi_cfg[p].trdy_policy = UCIE_TRDY_HOLES;
    end
    l3_cfg = aou_l3_cfg::type_id::create("l3_cfg");
    // L3 hands a write to L4a only once all its WriteData arrived, so with
    // on-consume return a burst longer than the WDATA buffer could never
    // complete. A real remote die streams W beats; model that buffer as
    // returning WDATA credits on receipt.
    l3_cfg.ret_policy[AOU_CC_WDATA] = AOU_RET_IMMEDIATE;
    apb_cfg = aou_apb_cfg::type_id::create("apb_cfg");
    local_mem = aou_mem::type_id::create("local_mem");
    remote_cfg = aou_axi_cfg::type_id::create("remote_cfg");
    remote_cfg.vif_key = "s_axi0";
    remote_cfg.mem = aou_mem::type_id::create("remote_mem");
    // A tenth of each memory's pages has no exclusive monitor, so exclusive
    // reads also see the OKAY of a subordinate without exclusive support.
    local_mem.no_excl_pct = 10;
    remote_cfg.mem.no_excl_pct = 10;
    feat = aou_t1_feature_cfg::type_id::create("feat");
    pinned = aou_t1_feature_cfg::type_id::create("pinned");
    set_profile("default");
    set_rp_count(n_rp);
  endfunction

  // Selects the profile randomize_knobs() draws from: its remote-die weights,
  // mapping share and phases replace the current ones.
  function void set_profile(string name);
    if (!aou_t1_profile_known(name))
      `uvm_fatal(get_type_name(), {"+profile: perf, default or stress, not ", name})
    prof = aou_t1_profile(name);
    remote_wts = prof.remote;
    rp_map_pct = prof.rp_map_pct;
    phases_en = (prof.phase.calm + prof.phase.base + prof.phase.heavy) != 0;
  endfunction

  // Takes the weights of knob group g from profile name; the other groups keep
  // theirs. Groups: fdi (FDI timing), axi (AXI port timing), remote (the remote
  // die's configuration and the RP-mapping share), resp (the remote die's
  // responses), phase (stress phases; also turns them on or off), feat (DUT
  // features and random traffic shape). The profile's id, which the log and
  // coverage report, stays that of +profile.
  function void set_group_wts(string g, string name);
    aou_t1_profile_t p;
    if (!aou_t1_profile_known(name))
      `uvm_fatal(get_type_name(), {"+", g, "_wts: perf, default or stress, not \"", name, "\""})
    p = aou_t1_profile(name);
    case (g)
      "fdi":    prof.fdi = p.fdi;
      "axi":    prof.axi = p.axi;
      "remote": begin
        prof.remote = p.remote;
        prof.rp_map_pct = p.rp_map_pct;
        remote_wts = p.remote;
        rp_map_pct = p.rp_map_pct;
      end
      "resp":   prof.resp = p.resp;
      "phase":  begin
        prof.phase = p.phase;
        phases_en = (p.phase.calm + p.phase.base + p.phase.heavy) != 0;
      end
      "feat":   prof.feat = p.feat;
      default:
        `uvm_fatal(get_type_name(), {"+", g, "_wts: no such knob group; the groups are fdi, ",
                                     "axi, remote, resp, phase and feat"})
    endcase
    wts_note = {wts_note, (wts_note == "") ? "" : " ", g, "=", name};
  endfunction

  // Every +<group>_wts=<profile> on the command line (set_group_wts()), after
  // set_profile() and before randomize_knobs(). A *_wts plusarg that names no
  // group is fatal. +remote_wts=<weights> (numbers, not a profile) is left to
  // set_remote_wts(), which the base test calls after the test's configure().
  function void wts_plusargs();
    string args[$];
    uvm_cmdline_processor::get_inst().get_plusargs(args);
    foreach (args[i]) begin
      string a = args[i];
      int    s = (a.len() > 0 && a[0] == "+") ? 1 : 0;
      int    eq = -1;
      string g;
      string v;
      for (int k = s; k < a.len(); k++)
        if (a[k] == "=") begin
          eq = k;
          break;
        end
      if (eq < s + 5 || a.substr(eq - 4, eq - 1) != "_wts") continue;
      g = a.substr(s, eq - 5);
      v = (eq + 1 < a.len()) ? a.substr(eq + 1, a.len() - 1) : "";
      if (g == "remote" && !aou_t1_profile_known(v)) continue;
      set_group_wts(g, v);
    end
  endfunction

  // +feat=<name>:on|off[,<name>:on|off...]: forces DUT features (and the
  // random traffic's shape) on or off in the draw, over the feature group's
  // weights. off: the feature is never drawn, so it stays at its reset value and
  // nothing is written for it. on: it differs from its reset value on every
  // seed (every RP for the per-RP ones) where the configuration allows it, its
  // value still drawn where it has one. Names:
  //   split   on: a split length other than the reset 16 beats on every RP and
  //           direction, from the profile's other split weights (all equal if
  //           it has none); off: the reset 16 beats
  //   agg     the aggregator          early   early write response
  //   always  EARLY_ALWAYS_EN (on also turns early response on)
  //   qos     QoS arbitration: on draws port QoS or AXI QoS (not round-robin)
  //           and a non-zero starvation threshold (0 makes every request high
  //           priority, i.e. round-robin); priorities, boundaries and timer
  //           resolution drawn
  //   dest    on: a DEST_RP permutation other than the identity (reset)
  //   lp      TX_LP_MODE resets to 1 with threshold 0 (low power, no
  //           heartbeat). on: mode 1 with a non-zero threshold drawn (the
  //           heartbeat); off: left at reset. It also takes a setting:
  //           mode0 (low-power mode off, TX_LP_MODE 0), short (a heartbeat
  //           threshold of 1 to 4) or long (8 or 255), on every seed
  //   tmo     on: the time-out values drawn, never all three at reset
  //   excl    exclusives in random traffic
  //   long    random bursts up to 256 beats
  //   narrow  requests narrower than 32 bytes in random traffic
  //   idchk   the check of the remote die's response IDs
  //           (AXI_SLV_ID_MISMATCH_EN, on every RP)
  // The draw's rule still applies: DEST_RP is left at reset on a 1-RP DUT or
  // when the remote die has fewer RPs. A test that sets a feature itself still
  // wins (pin()), and so do the plusargs of a feature's own test (+agg_en,
  // +early_en, +lp_mode, ...).
  function void set_feat(string s);
    string item;
    int    start = 0;
    bit    early_off = 1'b0;
    bit    always_on = 1'b0;
    for (int i = 0; i <= s.len(); i++) begin
      int    c = -1;
      string name;
      string val;
      bit    on;
      int unsigned pct;
      if (i < s.len() && s[i] != ",") continue;
      item = (i > start) ? s.substr(start, i - 1) : "";
      start = i + 1;
      foreach (item[k]) if (item[k] == ":") c = k;
      name = (c > 0) ? item.substr(0, c - 1) : item;
      val = (c >= 0 && c + 1 < item.len()) ? item.substr(c + 1, item.len() - 1) : "";
      if (name == "lp" && val inside {"mode0", "short", "long"}) begin
        lp_want = val;
        val = "on";
      end else if (name == "lp") begin
        lp_want = (val == "on") ? "on" : "";
      end
      if (!(val inside {"on", "off"}))
        `uvm_fatal(get_type_name(), {"+feat: \"", item, "\" is not <name>:on or <name>:off ",
                                     "(lp also takes mode0, short and long)"})
      on = val == "on";
      pct = on ? 100 : 0;
      if (on) feat_on[name] = 1'b1;
      else feat_on.delete(name);
      case (name)
        "split": begin
          int unsigned sum = 0;
          if (!on) prof.feat.split_wt = '{0, 0, 0, 0, 1, 0, 0, 0, 0};
          else begin
            prof.feat.split_wt[4] = 0;
            foreach (prof.feat.split_wt[k]) sum += prof.feat.split_wt[k];
            if (sum == 0) prof.feat.split_wt = '{1, 1, 1, 1, 0, 1, 1, 1, 1};
          end
        end
        "agg":    prof.feat.agg_pct = pct;
        "early":  begin
          prof.feat.early_pct = pct;
          early_off = !on;
        end
        "always": begin
          prof.feat.always_pct = pct;
          if (on) prof.feat.early_pct = 100;
          always_on = on;
        end
        "qos":    prof.feat.qos_pct = pct;
        "dest":   prof.feat.dest_pct = pct;
        "lp":     prof.feat.lp_pct = pct;
        "tmo":    prof.feat.tmo_pct = pct;
        "excl":   prof.feat.excl_pct = pct;
        "long":   prof.feat.long_pct = pct;
        "narrow": begin
          prof.feat.narrow_pct = pct;
          if (!on) prof.feat.narrow_long_pct = 0;
        end
        "idchk":  prof.feat.idchk_pct = pct;
        default:
          `uvm_fatal(get_type_name(), {"+feat: no feature \"", name, "\"; the features are ",
                                       "split, agg, early, always, qos, dest, lp, tmo, excl, ",
                                       "long, narrow and idchk"})
      endcase
    end
    if (early_off && always_on)
      `uvm_fatal(get_type_name(), {"+feat: always:on needs early response, not early:off (", s,
                                   ")"})
    feat_note = s;
  endfunction

  // (Re)creates the per-RP configs for n RPs.
  function void set_rp_count(int unsigned n);
    n_rp = n;
    rp_bytes = new[n];
    rp_remote_bytes = new[n];
    s_mgr_cfg = new[n];
    m_sub_cfg = new[n];
    r_mgr_cfg = new[n];
    for (int unsigned r = 0; r < n; r++) begin
      rp_bytes[r] = aou_t1_rp_bytes(r);
      s_mgr_cfg[r] = aou_axi_cfg::type_id::create($sformatf("s_mgr_cfg%0d", r));
      s_mgr_cfg[r].vif_key = $sformatf("s_axi%0d", r);
      s_mgr_cfg[r].rp = r;
      s_mgr_cfg[r].uj_path = AOU_UJ_S;
      s_mgr_cfg[r].incr_only = 1'b1;
      m_sub_cfg[r] = aou_axi_cfg::type_id::create($sformatf("m_sub_cfg%0d", r));
      m_sub_cfg[r].vif_key = $sformatf("m_axi%0d", r);
      m_sub_cfg[r].rp = r;
      m_sub_cfg[r].uj_path = AOU_UJ_M;
      m_sub_cfg[r].mem = local_mem;
      r_mgr_cfg[r] = aou_axi_cfg::type_id::create($sformatf("r_mgr_cfg%0d", r));
      r_mgr_cfg[r].vif_key = "";
      r_mgr_cfg[r].rp = r;
      r_mgr_cfg[r].uj_path = AOU_UJ_M_PEER;
      r_mgr_cfg[r].local_side = 1'b0;
    end
  endfunction

  // Pushes the shared settings into the agent configs. The env calls it at
  // build, after the test has configured.
  function void finalize();
    draw_remote();
    // The remote die is no wider than the widest AoU data message (1024 bits).
    if (remote_bytes > AOU_T1_PEER_MAX_BYTES) begin
      `uvm_info(get_type_name(), $sformatf("remote die %0d bytes wide, limited to the peer's %0d",
                                           remote_bytes, AOU_T1_PEER_MAX_BYTES), UVM_LOW)
      remote_bytes = AOU_T1_PEER_MAX_BYTES;
    end
    foreach (rp_remote_bytes[r])
      if (rp_remote_bytes[r] > AOU_T1_PEER_MAX_BYTES) rp_remote_bytes[r] = AOU_T1_PEER_MAX_BYTES;
    l3_cfg.spec_rev = spec_rev;
    l3_cfg.error_state_en = error_state_en;
    l3_cfg.fdi_bytes = fdi_cfg[lsm_cfg.active_phy].beat_bytes;
    draw_remote_profile();
    if (rp_map == -2) draw_rp_map();
    draw_features();
    draw_breadth();
    add_remote_err_pages();
    // MAS overview 2.2: exclusive accesses are not issued on a merged route (its read
    // and write may reach the remote die under different IDs, 3.10.5).
    for (int unsigned r = 0; r < n_rp; r++) s_mgr_cfg[r].lock_en = !rp_map_merged(r);
    l3_cfg.rp_count = (remote_rp_count != 0) ? remote_rp_count : n_rp;
    l3_cfg.peer_rp_count = n_rp;
    // The credit the DUT may advertise (MAS 3.9) on the RPs both dies have.
    foreach (l3_cfg.dut_max_cred[r, c])
      l3_cfg.dut_max_cred[r][c] = (r < l3_cfg.eff_rp_count()) ? aou_t1_rx_max_credit(r, c) : 0;
    remote_cfg.data_bytes = remote_bytes;
    remote_cfg.timing.b_lat.set_range(0, remote_lat_max);
    remote_cfg.timing.r_lat.set_range(0, remote_lat_max);
    for (int unsigned r = 0; r < n_rp; r++) begin
      s_mgr_cfg[r].data_bytes = rp_bytes[r];
      m_sub_cfg[r].data_bytes = rp_bytes[r];
      m_sub_cfg[r].mem = local_mem;
      r_mgr_cfg[r].data_bytes = remote_bytes_of(r);
    end
    cap_m_lens();
  endfunction

  // Every per-seed draw below comes from a stream of its own (aou_t1_draw):
  // one per knob group (fdi, axi, resp, remote, rp_map, phase, sw_restart) and
  // one per DUT feature (feat.split, feat.agg, ...), each keyed on the run's
  // seed, the scenario's name, the build (+aou_config) and the stream's name. The
  // test draws a two-PHY build's active PHY from a stream of the same kind
  // (active_phy). An override of one group or feature (+<group>_wts, +feat, a
  // test's own setting) changes only what it names: every other stream, and
  // the traffic, draw as without it.

  // A seed for a process of this test that should vary with the test as well
  // as the seed (aou_t1_stim_ctl's phases).
  function int unsigned scenario_seed();
    aou_t1_draw d = new("phase");
    return d.word();
  endfunction

  // The remote die and the asymmetric RP mapping for this test and seed, from
  // remote_wts: the RP count first, which bounds the mapping's lanes; then the
  // mapping (unless the test or +rp_map set it); the widths last, which follow
  // the mapping's lanes. Fields the test fixed (remote_count_draw,
  // remote_width_draw cleared) are left alone, their values still drawn so the
  // rest of the stream stays put.
  function void draw_remote();
    aou_t1_draw d = new("remote");
    aou_t1_remote_kind_e kind;
    int unsigned cnt;
    string pin_note = "";
    kind = draw_remote_kind(d);
    remote_kind = kind;
    cnt = draw_remote_count(kind, d);
    if (remote_count_draw) remote_rp_count = cnt;
    if (rp_map == -2) draw_rp_map();
    draw_dest_rp();
    if (remote_width_draw) draw_remote_widths(kind, d);
    draw_grant_spread();
    if (remote_kind_pin >= 0) pin_note = " (+remote_kind)";
    `uvm_info(get_type_name(), $sformatf(
              {"remote die: %s%s, %0d RPs, %0d/%0d/%0d/%0d bytes (count %s, widths %s), ",
               "%s %0d%%"},
              kind.name(), pin_note,
              remote_rp_count == 0 ? n_rp : remote_rp_count, remote_bytes_of(0),
              remote_bytes_of(1), remote_bytes_of(2), remote_bytes_of(3),
              remote_count_draw ? "drawn" : "fixed", remote_width_draw ? "drawn" : "fixed",
              "CrdtGrants spread", l3_cfg.pol.grant_spread_pct), UVM_LOW)
  endfunction

  // On remote_wts.grant_spread percent of the seeds the remote die spreads
  // the credit it returns over CrdtGrants in both halves of 10 to 50 percent
  // of its flits (aou_packer_policy::grant_spread_pct; AoU v0.8 4.4 allows two
  // Misc messages per half-flit). Its own stream, so the rest of the remote
  // group's draw is as without it. A test or +grant_spread_pct that set the
  // field keeps its value.
  function void draw_grant_spread();
    aou_t1_draw d = new("remote.grants");
    bit on = d.pct(remote_wts.grant_spread);
    int unsigned pct = d.in_range(50, 10);
    if (l3_cfg.pol.grant_spread_pct < 0) l3_cfg.pol.grant_spread_pct = on ? int'(pct) : 0;
  endfunction

  // The kind of remote die, from remote_wts. A kind the build or the test
  // cannot have (fewer RPs than a 1-RP DUT or than remote_rp_min, more than 4)
  // is never drawn; with no weight left the remote die is matched.
  function aou_t1_remote_kind_e draw_remote_kind(aou_t1_draw rs);
    int unsigned w[5];
    int unsigned sum = 0;
    int unsigned d = rs.word();
    if (remote_kind_pin >= 0) return aou_t1_remote_kind_e'(remote_kind_pin);
    w = '{remote_wts.matched, remote_wts.width, (n_rp > remote_rp_min) ? remote_wts.fewer : 0,
          (n_rp < AOU_RP_MAX) ? remote_wts.more : 0, remote_wts.mixed};
    foreach (w[i]) sum += w[i];
    if (sum == 0) return AOU_T1_REMOTE_MATCHED;
    d = d % sum;
    foreach (w[i]) begin
      if (d < w[i]) return aou_t1_remote_kind_e'(i);
      d -= w[i];
    end
    return AOU_T1_REMOTE_MATCHED;
  endfunction

  // remote_rp_count for kind k (0: the DUT's count). Any count from 1 to 4 the
  // kind allows is equally likely.
  function int unsigned draw_remote_count(aou_t1_remote_kind_e k, aou_t1_draw rs);
    int unsigned q[$];
    int unsigned d = rs.word();
    for (int unsigned c = 1; c <= AOU_RP_MAX; c++) begin
      if (c == n_rp || c < remote_rp_min) continue;
      if (k == AOU_T1_REMOTE_FEWER && c > n_rp) continue;
      if (k == AOU_T1_REMOTE_MORE && c < n_rp) continue;
      q.push_back(c);
    end
    if (!(k inside {AOU_T1_REMOTE_FEWER, AOU_T1_REMOTE_MORE, AOU_T1_REMOTE_MIXED}) ||
        q.size() == 0)
      return 0;
    return q[d % q.size()];
  endfunction

  // TX lane of port x under rp_map (its own index when the mapping is disabled).
  function int unsigned lane_of(int unsigned x);
    bit [8:0] v = 9'(rp_map);
    return (rp_map >= 0 && v[0] && n_rp >= 2) ? int'(v[1 + 2 * x +: 2]) : x;
  endfunction

  // The matched width of the remote die's RP k: that of the DUT port whose lane
  // sends to it (DEST_RP is the identity unless a test sets it), the widest of
  // them when ports are merged onto the lane. A lane no port selects still
  // carries the responses of its own M port, so its RP takes that port's width.
  function int unsigned matched_bytes(int unsigned k);
    int unsigned w = 0;
    for (int unsigned x = 0; x < n_rp; x++)
      if (dest_of(lane_of(x)) == k && rp_bytes[x] > w) w = rp_bytes[x];
    if (w == 0) w = (k < n_rp) ? rp_bytes[k] : remote_bytes;
    return w;
  endfunction

  // Every remote RP the DUT can reach gets its matched width, or for kinds
  // WIDTH and MIXED a width of 256, 512 or 1024 bits drawn at random, with at
  // least one RP that both dies use of another width than its matched one.
  // Any pairing of widths is legal (the width converters handle it).
  function void draw_remote_widths(aou_t1_remote_kind_e k, aou_t1_draw rs);
    int unsigned b[3] = '{32, 64, 128};
    int unsigned eff = (remote_rp_count != 0 && remote_rp_count < n_rp) ? remote_rp_count : n_rp;
    bit differs = 1'b0;
    int unsigned wd[4];
    int unsigned fix_rp = rs.word();
    int unsigned fix_w = rs.below(2);
    foreach (wd[r]) wd[r] = rs.below(3);
    foreach (rp_remote_bytes[r]) begin
      rp_remote_bytes[r] = matched_bytes(r);
      if (!(k inside {AOU_T1_REMOTE_WIDTH, AOU_T1_REMOTE_MIXED})) continue;
      rp_remote_bytes[r] = b[wd[r]];
      if (r < eff && rp_remote_bytes[r] != matched_bytes(r)) differs = 1'b1;
    end
    if (k inside {AOU_T1_REMOTE_WIDTH, AOU_T1_REMOTE_MIXED} && !differs) begin
      int unsigned r = fix_rp % eff;
      rp_remote_bytes[r] = b[(fix_w + 1 + (matched_bytes(r) == 32 ? 0 :
                                           matched_bytes(r) == 64 ? 1 : 2)) % 3];
    end
  endfunction

  // A legal mapping for this seed. Half of the seeds that leave it disabled
  // still write random lane selects, which the DUT must ignore (MAS 3.10.4).
  // An enabled mapping picks each port's lane below the RP count both dies
  // have, since DEST_RP (identity unless a test sets it) sends lane n to the
  // remote die's RP n: every port of a 4-RP DUT facing a 1-RP die lands on
  // lane 0 (MAS 3.10.1). One seed in five enables the identity mapping. Every
  // partition of the ports is legal (one merge group on 2 or 3 RPs, at most
  // two on 4). Without remote_wts.merge, an enabled mapping only permutes
  // ports of equal width among their lanes. The selects of RPs the build lacks
  // are left at reset or drawn at random: the RTL ignores them, the RDL and MAS
  // 3.10.3 can be read as requiring them below RP_COUNT (taken from the RTL).
  // With rp_map_merge_fewer and a remote die of fewer RPs, the mapping is
  // enabled and merges, whatever rp_map_pct and remote_wts.merge say.
  function void draw_rp_map();
    aou_t1_draw d = new({"rp_map", redraw_sfx});
    int unsigned eff = (remote_rp_count != 0 && remote_rp_count < n_rp) ? remote_rp_count : n_rp;
    bit fill = rp_map_merge_fewer && eff < n_rp;
    bit merge = remote_wts.merge || fill;
    bit [8:0] v = 9'h1C8;
    // Every value the mapping may use, drawn up front so a changed share or
    // RP count only changes which of them are used.
    bit en = d.pct(rp_map_pct);
    bit junk = d.below(2) != 0;
    bit ident = d.below(5) == 0;
    bit tail = d.below(2) == 0;
    int unsigned sel[4];
    int unsigned swp[4];
    int unsigned mrg[4];
    int unsigned top[4];
    foreach (sel[r]) begin
      sel[r] = d.below(4);
      swp[r] = d.word();
      mrg[r] = d.word();
      top[r] = d.below(4);
    end
    rp_map = -1;
    rp_map_drawn = 1'b1;
    if (n_rp < 2) return;
    if (fill) en = 1'b1;
    if (!en) begin
      if (!junk) return;
      for (int unsigned r = 0; r < 4; r++) v[1 + 2 * r +: 2] = 2'(sel[r]);
      v[0] = 1'b0;
    end else begin
      int unsigned lane[4] = '{0, 1, 2, 3};
      ident = ident && eff == n_rp;
      v[0] = 1'b1;
      if (!merge) begin
        // Fisher-Yates over the ports, swapping only ports of equal width.
        for (int unsigned r = n_rp - 1; r > 0 && !ident; r--) begin
          int unsigned s = swp[r] % (r + 1);
          if (rp_bytes[s] == rp_bytes[r]) begin
            int unsigned t = lane[r];
            lane[r] = lane[s];
            lane[s] = t;
          end
        end
      end
      for (int unsigned r = 0; r < n_rp; r++)
        v[1 + 2 * r +: 2] = (ident || !merge) ? 2'(lane[r]) : 2'(mrg[r] % eff);
      if (tail)
        for (int unsigned r = n_rp; r < 4; r++) v[1 + 2 * r +: 2] = 2'(top[r]);
    end
    rp_map = int'(v);
  endfunction

  // The remote RP lane l sends to: the drawn DEST_RP (identity otherwise).
  function int unsigned dest_of(int unsigned l);
    return (l < 4 && feat.dest_rp[l] >= 0) ? int'(feat.dest_rp[l]) : l;
  endfunction

  // DEST_RP (MAS 3.10.1): a permutation of the DUT's RPs, on dest_pct of the
  // seeds whose remote die has at least as many RPs (the lanes in use need
  // unique remote RPs both dies have), unless the test set DEST_RP or the
  // remote die's map itself. The remote die's map is the inverse, so each
  // die's responses find their requests (MAS 3.10.1: symmetric).
  function void draw_dest_rp();
    aou_t1_draw d = new({"feat.dest", redraw_sfx});
    int unsigned perm[4] = '{0, 1, 2, 3};
    bit pin = 1'b0;
    bit on = d.pct(prof.feat.dest_pct);
    foreach (pinned.dest_rp[r]) if (pinned.dest_rp[r] >= 0) pin = 1'b1;
    foreach (l3_cfg.dest_rp[r]) if (l3_cfg.dest_rp[r] != 2'(r)) pin = 1'b1;
    feat.dest_rp = '{-1, -1, -1, -1};
    if (!feat_draw || pin || n_rp < 2 || (remote_rp_count != 0 && remote_rp_count < n_rp) || !on)
      return;
    // +feat=dest:on draws again until the permutation is not the identity.
    do begin
      for (int unsigned r = n_rp - 1; r > 0; r--) begin
        int unsigned s = d.below(r + 1);
        int unsigned t = perm[r];
        perm[r] = perm[s];
        perm[s] = t;
      end
    end while (feat_on.exists("dest") && is_identity(perm));
    for (int unsigned r = 0; r < n_rp; r++) begin
      feat.dest_rp[r] = int'(perm[r]);
      l3_cfg.dest_rp[perm[r]] = 2'(r);
    end
  endfunction

  // perm maps every DUT RP to itself.
  protected function bit is_identity(int unsigned perm[4]);
    for (int unsigned r = 0; r < n_rp; r++) if (perm[r] != r) return 1'b0;
    return 1'b1;
  endfunction

  // A test sets these features itself: they leave the draw (and, if already
  // drawn, are dropped from it). Setting any QoS, low-power or time-out field
  // takes its whole group out.
  function void pin(aou_t1_feature_cfg f);
    if (f == null) return;
    for (int unsigned r = 0; r < 4; r++) begin
      pin1(f.split_aw[r], pinned.split_aw[r], feat.split_aw[r]);
      pin1(f.split_ar[r], pinned.split_ar[r], feat.split_ar[r]);
      pin1(f.aggregator[r], pinned.aggregator[r], feat.aggregator[r]);
      pin1(f.early_resp[r], pinned.early_resp[r], feat.early_resp[r]);
      pin1(f.early_always[r], pinned.early_always[r], feat.early_always[r]);
      pin1(f.dest_rp[r], pinned.dest_rp[r], feat.dest_rp[r]);
      pin1(f.rp_prior[r], pinned.rp_prior[r], feat.rp_prior[r]);
      pin1(f.slv_id_chk[r], pinned.slv_id_chk[r], feat.slv_id_chk[r]);
      if (f.early_resp[r] >= 0 && pinned.early_always[r] < 0) feat.early_always[r] = -1;
    end
    pin1(f.arb_mode, pinned.arb_mode, feat.arb_mode);
    pin1(f.qos_to_hp, pinned.qos_to_hp, feat.qos_to_hp);
    pin1(f.qos_to_np, pinned.qos_to_np, feat.qos_to_np);
    pin1(f.timer_threshold, pinned.timer_threshold, feat.timer_threshold);
    pin1(f.timer_resolution, pinned.timer_resolution, feat.timer_resolution);
    pin1(f.lp_mode, pinned.lp_mode, feat.lp_mode);
    pin1(f.lp_threshold, pinned.lp_threshold, feat.lp_threshold);
    pin1(f.ack_timeout, pinned.ack_timeout, feat.ack_timeout);
    pin1(f.msgcredit_timeout, pinned.msgcredit_timeout, feat.msgcredit_timeout);
    pin1(f.deactivate_timeout, pinned.deactivate_timeout, feat.deactivate_timeout);
    if (f.any_qos()) begin
      feat.arb_mode = -1;
      feat.rp_prior = '{-1, -1, -1, -1};
      feat.qos_to_hp = -1;
      feat.qos_to_np = -1;
      feat.timer_threshold = -1;
      feat.timer_resolution = -1;
    end
    if (f.lp_mode >= 0 || f.lp_threshold >= 0) begin
      feat.lp_mode = -1;
      feat.lp_threshold = -1;
    end
    if (f.any_timeout()) begin
      feat.ack_timeout = -1;
      feat.msgcredit_timeout = -1;
      feat.deactivate_timeout = -1;
    end
    cap_m_lens();
  endfunction

  protected static function void pin1(int v, ref int p, ref int d);
    if (v < 0) return;
    p = v;
    d = -1;
  endfunction

  // The setting in effect for a field: the test's, else the draw's, else the
  // reset value rst.
  static function int eff(int pin_v, int draw_v, int rst);
    return (pin_v >= 0) ? pin_v : (draw_v >= 0) ? draw_v : rst;
  endfunction

  // The feature group of the profile (aou_t1_feat_wts_t), for this test and
  // seed, after draw_remote() (DEST_RP is drawn there, before the widths). Per
  // RP: MAX_AWBURSTLEN and MAX_ARBURSTLEN from split_wt; the aggregator; early
  // response and, with it, EARLY_ALWAYS_EN. The split and the aggregator are
  // drawn independently: the aggregator issues a merged AW as soon as it is
  // accepted and never holds a whole burst (MAS, Write Aggregation), so any
  // split works with it, and short splits pass it back to back. Per seed: QoS
  // (mode 0-3, priorities, the AXI QoS boundaries at the ends of their range or
  // next to each other, and starvation timers that promote within 240 cycles,
  // the reset values' order, so the per-RP progress bound T1-C43 still holds),
  // low-power mode with a short threshold most of the time, the time-out values
  // (any; the shortest LinkReset time-out is 2^18 cycles, MAS 7.1), and the
  // random traffic's shape.
  function void draw_features();
    aou_t1_feat_wts_t w = prof.feat;
    int thr_q[8] = '{0, 1, 2, 3, 4, 4, 8, 255};
    bit lp_pin = pinned.lp_mode >= 0 || pinned.lp_threshold >= 0;
    bit tmo_pin = pinned.any_timeout();
    rand_max_len = 63;
    rand_lock_pct = 0;
    rand_small_pct = 0;
    rand_small_long_pct = 0;
    if (!feat_draw) return;
    // Each feature from its own stream, with a fixed number of values drawn,
    // so forcing one feature on or off (+feat) or a test setting it leaves
    // every other feature's values as they were.
    draw_split_agg();
    begin
      aou_t1_draw d_early = new("feat.early");
      aou_t1_draw d_always = new("feat.always");
      bit early_d[4];
      bit alw_d[4];
      for (int unsigned r = 0; r < 4; r++) begin
        early_d[r] = d_early.pct(w.early_pct);
        alw_d[r] = d_always.pct(w.always_pct);
      end
      for (int unsigned r = 0; r < n_rp; r++)
        if (pinned.early_resp[r] < 0 && early_d[r]) begin
          feat.early_resp[r] = 1;
          if (pinned.early_always[r] < 0 && alw_d[r]) feat.early_always[r] = 1;
        end
    end
    draw_qos();
    begin
      // +feat=lp:on: a non-zero threshold, as mode 1 with 0 is the reset value.
      // Low-power mode off (mode 0) leaves the threshold at reset: the DUT
      // then sends flits whatever it is.
      aou_t1_draw d = new("feat.lp");
      bit draw = d.pct(w.lp_pct);
      int unsigned thr = d.word();
      bit off = d.pct(w.lp_off_pct);
      if (!lp_pin && draw) begin
        int t = thr_q[thr % 8];
        case (lp_want)
          "on":    t = thr_q[1 + thr % 7];
          "short": t = thr_q[1 + thr % 4];
          "long":  t = thr_q[6 + thr % 2];
          default: ;
        endcase
        if (lp_want == "mode0" || (lp_want == "" && off)) begin
          feat.lp_mode = 0;
        end else begin
          feat.lp_mode = 1;
          feat.lp_threshold = t;
        end
      end
    end
    begin
      aou_t1_draw d = new("feat.tmo");
      bit draw = d.pct(w.tmo_pct);
      if (!tmo_pin && draw) begin
        // +feat=tmo:on draws again while all three are at reset (4, 4, 0).
        do begin
          feat.ack_timeout = int'(d.below(8));
          feat.msgcredit_timeout = int'(d.below(8));
          feat.deactivate_timeout = int'(d.below(8));
        end while (feat_on.exists("tmo") && feat.ack_timeout == 4 &&
                   feat.msgcredit_timeout == 4 && feat.deactivate_timeout == 0);
      end
    end
    begin
      // The check of the remote die's response IDs, on every RP or none.
      aou_t1_draw d = new("feat.idchk");
      bit on = d.pct(w.idchk_pct);
      for (int unsigned r = 0; r < n_rp; r++)
        if (pinned.slv_id_chk[r] < 0 && on) feat.slv_id_chk[r] = 1;
    end
    begin
      aou_t1_draw d_long = new("feat.long");
      aou_t1_draw d_excl = new("feat.excl");
      aou_t1_draw d_narrow = new("feat.narrow");
      bit long_d = d_long.pct(w.long_pct);
      bit nl = d_long.pct(w.narrow_long_pct);
      // Exclusives in 3, 10 or 25 percent of the random requests, so that
      // densely packed flits carry them in every request lane.
      int unsigned lk[3] = '{3, 10, 25};
      bit excl_d = d_excl.pct(w.excl_pct);
      int unsigned lk_i = d_excl.below(3);
      if (long_d) rand_max_len = 255;
      // Narrow long bursts: a narrow request may be 16 to 256 beats, the only
      // way past 128 beats at 32 bytes or more inside a 4 KB page.
      if (long_d && nl) rand_small_long_pct = 10;
      if (excl_d) rand_lock_pct = lk[lk_i];
      if (d_narrow.pct(w.narrow_pct)) rand_small_pct = 15;
    end
  endfunction

  // The splitter's MAX_AWBURSTLEN and MAX_ARBURSTLEN and the aggregator of
  // every RP the test does not set itself (draw_features(), redraw_static()).
  protected function void draw_split_agg();
    aou_t1_feat_wts_t w = prof.feat;
    int lgl[9] = '{0, 1, 3, 7, 15, 31, 63, 127, 255};
    aou_t1_draw d_split = new({"feat.split", redraw_sfx});
    aou_t1_draw d_agg = new({"feat.agg", redraw_sfx});
    int unsigned aw_w[4];
    int unsigned ar_w[4];
    bit agg_d[4];
    for (int unsigned r = 0; r < 4; r++) begin
      aw_w[r] = d_split.word();
      ar_w[r] = d_split.word();
      agg_d[r] = d_agg.pct(w.agg_pct);
    end
    for (int unsigned r = 0; r < n_rp; r++) begin
      int aw = lgl[aou_t1_pick9(w.split_wt, aw_w[r])];
      int ar = lgl[aou_t1_pick9(w.split_wt, ar_w[r])];
      feat.aggregator[r] = (pinned.aggregator[r] < 0 && agg_d[r]) ? 1 : -1;
      feat.split_aw[r] = (pinned.split_aw[r] < 0 && aw != aou_t1_feature_cfg::RST_SPLIT) ? aw : -1;
      feat.split_ar[r] = (pinned.split_ar[r] < 0 && ar != aou_t1_feature_cfg::RST_SPLIT) ? ar : -1;
    end
  endfunction

  // The QoS arbitration group, unless the test sets any of it.
  // +feat=qos:on: port QoS or AXI QoS, not round-robin (0, or 3 which behaves
  // as it), with a starvation threshold that leaves tiers apart.
  protected function void draw_qos();
    int bnd[6] = '{0, 1, 7, 8, 14, 15};
    int tres[5] = '{0, 1, 3, 7, 15};
    int tthr[5] = '{0, 1, 2, 8, 15};
    aou_t1_draw d = new({"feat.qos", redraw_sfx});
    bit on = feat_on.exists("qos");
    bit draw = d.pct(prof.feat.qos_pct);
    int unsigned arb = d.word();
    int unsigned hp = d.below(6);
    int unsigned np_next = d.below(2);
    int unsigned np = d.below(6);
    int unsigned res = d.below(5);
    int unsigned thr = d.word();
    int unsigned pri[4];
    foreach (pri[r]) pri[r] = d.below(4);
    feat.arb_mode = -1;
    feat.rp_prior = '{-1, -1, -1, -1};
    feat.qos_to_hp = -1;
    feat.qos_to_np = -1;
    feat.timer_resolution = -1;
    feat.timer_threshold = -1;
    if (pinned.any_qos() || !draw) return;
    feat.arb_mode = on ? 1 + int'(arb % 2) : int'(arb % 4);
    for (int unsigned r = 0; r < n_rp; r++) feat.rp_prior[r] = int'(pri[r]);
    feat.qos_to_hp = bnd[hp];
    feat.qos_to_np = (np_next == 0) ? bnd[np] : (feat.qos_to_hp == 0) ? 0 : feat.qos_to_hp - 1;
    feat.timer_resolution = tres[res];
    feat.timer_threshold = on ? tthr[1 + thr % 4] : tthr[thr % 5];
  endfunction

  // One reactivation of a test that allows it (redraw_en), with the DUT and the
  // remote die DISABLED after a completed deactivation and nothing outstanding:
  // on redraw_pct percent of them the RP mapping, DEST_RP, the splitter, the
  // aggregator and the QoS arbitration are drawn again with the profile's
  // weights, each from a stream of its own per redraw. Software may program
  // them there: the mapping, DEST_RP and the arbitration settings before
  // ACTIVATE_START or after a deactivation has completed (MAS 3.10.1, 7.1), the
  // splitter and the aggregator before activation. What the test or a plusarg
  // set stays. The models that keep a copy follow: the remote die's DEST_RP
  // map, the local managers' exclusives, the burst-length caps and the kind of
  // remote die (its widths stay, so a new mapping can pair ports of unequal
  // width). Returns the values to write, those back at reset included, or null
  // when nothing was drawn; aou_base_test_seq::redraw_static_cfg() writes them.
  function aou_t1_feature_cfg redraw_static();
    aou_t1_draw d = new($sformatf("redraw.%0d", ++n_redraw));
    aou_t1_feature_cfg v;
    bit dest_was;
    if (!d.pct(prof.feat.redraw_pct)) return null;
    v = aou_t1_feature_cfg::type_id::create("v");
    redraw_sfx = $sformatf(".%0d", n_redraw);
    if (rp_map_drawn) begin
      draw_rp_map();
      if (rp_map < 0) rp_map = 'h1C8;   // back to the reset mapping
      for (int unsigned r = 0; r < n_rp; r++) s_mgr_cfg[r].lock_en = !rp_map_merged(r);
    end
    // draw_dest_rp() takes a remote map other than the identity for the test's.
    foreach (feat.dest_rp[r]) if (feat.dest_rp[r] >= 0) dest_was = 1'b1;
    if (dest_was) foreach (l3_cfg.dest_rp[r]) l3_cfg.dest_rp[r] = 2'(r);
    draw_dest_rp();
    draw_split_agg();
    draw_qos();
    redraw_sfx = "";
    cap_m_lens();
    if (remote_width_draw && remote_count_draw) remote_kind = kind_in_effect();
    for (int unsigned r = 0; r < n_rp; r++) begin
      if (dest_was || feat.dest_rp[r] >= 0) v.dest_rp[r] = int'(dest_of(r));
      if (pinned.aggregator[r] < 0) v.aggregator[r] = eff(-1, feat.aggregator[r], 0);
      if (pinned.split_aw[r] < 0)
        v.split_aw[r] = eff(-1, feat.split_aw[r], aou_t1_feature_cfg::RST_SPLIT);
      if (pinned.split_ar[r] < 0)
        v.split_ar[r] = eff(-1, feat.split_ar[r], aou_t1_feature_cfg::RST_SPLIT);
      if (!pinned.any_qos()) v.rp_prior[r] = eff(-1, feat.rp_prior[r], int'(r));
    end
    if (!pinned.any_qos()) begin
      v.arb_mode = eff(-1, feat.arb_mode, aou_t1_feature_cfg::RST_ARB_MODE);
      v.qos_to_hp = eff(-1, feat.qos_to_hp, aou_t1_feature_cfg::RST_QOS_TO_HP);
      v.qos_to_np = eff(-1, feat.qos_to_np, aou_t1_feature_cfg::RST_QOS_TO_NP);
      v.timer_threshold = eff(-1, feat.timer_threshold, aou_t1_feature_cfg::RST_TIMER_THRESHOLD);
      v.timer_resolution = eff(-1, feat.timer_resolution,
                               aou_t1_feature_cfg::RST_TIMER_RESOLUTION);
    end
    `uvm_info(get_type_name(), $sformatf("static configuration drawn again (%0d): rp_map=%0h %s",
                                         n_redraw, rp_map, feat_summary()), UVM_LOW)
    return v;
  endfunction

  // The kind of remote die its RP count and widths are under the mapping and
  // DEST_RP in effect.
  protected function aou_t1_remote_kind_e kind_in_effect();
    int unsigned cnt = (remote_rp_count == 0) ? n_rp : remote_rp_count;
    bit differs = 1'b0;
    for (int unsigned r = 0; r < n_rp && r < cnt; r++)
      if (remote_bytes_of(r) != matched_bytes(r)) differs = 1'b1;
    if (cnt == n_rp) return differs ? AOU_T1_REMOTE_WIDTH : AOU_T1_REMOTE_MATCHED;
    if (differs) return AOU_T1_REMOTE_MIXED;
    return (cnt < n_rp) ? AOU_T1_REMOTE_FEWER : AOU_T1_REMOTE_MORE;
  endfunction

  // Address and ID breadth for this seed, each from its own stream. The far
  // offset is 256 KB aligned with bits 38:18 random and at least one of bits
  // 63:39 set, so a moved window never meets the bench's fixed traffic and
  // error windows (all below 2^39), and kept below 2^64 - 2^37 so no window
  // wraps. The address-corner test (aou_addr_seq) uses fixed addresses above
  // 2^39 too, but it runs no random traffic, so no moved window exists beside
  // it. The ID map of each manager is a permutation of the 10-bit ID space.
  function void draw_breadth();
    aou_t1_draw da = new("addr_far");
    aou_t1_draw di = new("id_far");
    bit [63:0] off;
    bit moved;
    // Two statements, not one concatenation: the draw order of its operands
    // is not defined, and every simulator must give a seed the same offset.
    off[63:32] = da.word();
    off[31:0] = da.word();
    moved = da.pct(addr_far_pct);
    off[17:0] = '0;
    if (off[63:39] == '0) off[39] = 1'b1;
    if (&off[63:37]) off[37] = 1'b0;
    addr_far = moved ? off : 64'd0;
    id_far = di.pct(id_far_pct);
    for (int unsigned r = 0; r < n_rp; r++) begin
      id_perm(s_mgr_cfg[r], di);
      id_perm(r_mgr_cfg[r], di);
    end
    `uvm_info(get_type_name(), $sformatf("traffic windows moved by %0h, IDs %s", addr_far,
                                         id_far ? "spread" : "as drawn"), UVM_LOW)
  endfunction

  // Remote error pages, opt-in (remote_err_pct): in each RP's window of the
  // random traffic that local managers send (the default window of
  // aou_t1_traffic_cfg, moved by addr_far; the "low", "unaligned" and "b_zero"
  // profiles have windows of their own and get none), remote_err_pct percent
  // of the 4 KB pages, at least one, become remote memory error regions,
  // each SLVERR or DECERR by a draw. A burst never crosses 4 KB, so each
  // request meets one response. Reads and writes there get the error from the
  // remote die, which the scoreboard expects; with early write response on, a
  // bufferable write there gets OKAY and the error is reported by interrupt
  // (MAS 3.7.3). From a stream of its own ("remote_err"), so every other draw
  // stays as it was.
  function void add_remote_err_pages();
    aou_t1_draw d = new("remote_err");
    aou_t1_traffic_cfg p;
    int unsigned n_pg;
    int unsigned n_err = 0;
    if (remote_err_pct == 0) return;
    p = aou_t1_traffic_cfg::type_id::create("p");
    n_pg = int'(p.span / 64'h1000);
    for (int unsigned r = 0; r < n_rp; r++) begin
      bit [63:0] base = p.base + addr_far + 64'(r) * p.rp_stride;
      int unsigned pick = d.below(n_pg);
      for (int unsigned g = 0; g < n_pg; g++) begin
        bit err = d.pct(remote_err_pct) || g == pick;
        bit [1:0] resp = d.pct(50) ? AOU_AXI_SLVERR : AOU_AXI_DECERR;
        bit [63:0] lo = base + 64'(g) * 64'h1000;
        if (!err) continue;
        remote_cfg.mem.add_error_region(lo, lo + 64'hFFF, resp);
        n_err++;
      end
    end
    `uvm_info(get_type_name(), $sformatf(
        "remote error pages: %0d of %0d 4 KB pages of the random-traffic windows (%0d%%)",
        n_err, n_pg * n_rp, remote_err_pct), UVM_LOW)
  endfunction

  // A random permutation of the IDs into c.id_map when id_far is set, empty
  // otherwise; the stream advances the same way either way.
  protected function void id_perm(aou_axi_cfg c, aou_t1_draw d);
    bit [9:0] m[1024];
    foreach (m[i]) m[i] = 10'(i);
    for (int unsigned i = 1023; i > 0; i--) begin
      int unsigned j = d.below(i + 1);
      bit [9:0] t = m[i];
      m[i] = m[j];
      m[j] = t;
    end
    if (!id_far) begin
      c.id_map.delete();
      return;
    end
    c.id_map = new[1024];
    foreach (m[i]) c.id_map[i] = m[i];
  endfunction

  // Requests over the S port's limit a filling local manager of RP r may keep
  // in direction wr (randomize_knobs()): 1 to 8 with probability fill_over_pct
  // percent, drawn per RP and direction from its own stream, else 0.
  function int unsigned fill_over(int unsigned r, bit wr);
    aou_t1_draw d = new($sformatf("fill_over.%0d.%0d", r, wr));
    bit on = d.pct(fill_over_pct);
    int unsigned n = d.in_range(8, 1);
    return on ? n : 0;
  endfunction

  // The remote die's bursts are capped so that each DUT M port stays within the
  // outstanding bursts the bench's Axi4PC checker tracks per direction
  // (AOU_T1_AXI4PC_BURSTS). The DUT splits a remote request (exclusives and
  // Non-modifiable ones of up to 16 beats excepted) into sub-bursts of
  // MAX_ARBURSTLEN+1 (MAX_AWBURSTLEN+1) beats and issues them back to back, so
  // with n requests in service an M port may have n x ceil(beats / (split + 1))
  // bursts outstanding (MAS, AXI transaction splitter, "Outstanding requests";
  // integration guide, RPn_M_RD_MO_CNT and RPn_M_WR_MO_CNT). n is at most
  // M_RD_MO_CNT (M_WR_MO_CNT) and at most what the remote managers reaching that
  // port keep outstanding. With a limit of 32 the cap only bites on a
  // split shorter than 16 beats: 32 requests of 256 beats in 16-beat sub-bursts
  // are exactly 512 bursts. It follows the split in effect, drawn or set by the
  // test, so finalize() and pin() both apply it; the random and data-path
  // sequences read it from the agent config (max_wr_len / max_rd_len), and a
  // data-path write that is read back is held to the read cap as well.
  // The log names the capped managers whenever the caps change. Not covered: a
  // reset in the middle of traffic clears the remote driver's outstanding counts
  // while the M port may still serve the old requests, so for a short while it
  // can hold up to M_*_MO_CNT requests rather than the remote limit.
  function void cap_m_lens();
    string s = "";
    foreach (r_mgr_cfg[p]) begin
      r_mgr_cfg[p].max_wr_len = m_len_cap(p, 1'b1);
      r_mgr_cfg[p].max_rd_len = m_len_cap(p, 1'b0);
      if (r_mgr_cfg[p].max_wr_len != 8'd255 || r_mgr_cfg[p].max_rd_len != 8'd255)
        s = {s, $sformatf(" remote rp%0d wr/rd %0d/%0d beats;", p,
                          32'(r_mgr_cfg[p].max_wr_len) + 1, 32'(r_mgr_cfg[p].max_rd_len) + 1)};
    end
    if (s == cap_note) return;
    cap_note = s;
    `uvm_info(get_type_name(), {"burst length cap for the M ports' checker depth:",
                                (s == "") ? " none" : s}, UVM_LOW)
  endfunction

  // The longest burst (AxLEN) remote manager p may issue in one direction.
  function bit [7:0] m_len_cap(int unsigned p, bit wr);
    int unsigned x = 32'(l3_cfg.dest_rp[p]);   // the DUT RP its requests reach
    int unsigned n = 0;
    int unsigned beats;
    int unsigned db;
    int unsigned rb = remote_bytes_of(p);
    if (x >= n_rp) return 8'd255;
    foreach (r_mgr_cfg[q])
      if (32'(l3_cfg.dest_rp[q]) == x)
        n += wr ? r_mgr_cfg[q].max_wr_outstanding : r_mgr_cfg[q].max_rd_outstanding;
    if (n > AOU_T1_M_MO_CNT[x][!wr]) n = AOU_T1_M_MO_CNT[x][!wr];
    if (n == 0) return 8'd255;
    // DUT beats per request that keep n requests within the checker.
    beats = (AOU_T1_AXI4PC_BURSTS / n) *
            (32'(wr ? eff(pinned.split_aw[x], feat.split_aw[x], 15) :
                      eff(pinned.split_ar[x], feat.split_ar[x], 15)) + 1);
    // A request from a wider remote die reaches the narrower M port as rb/db
    // times its beats at full size, never more than a 4 KB page (AXI4 A3.4.1).
    db = rp_bytes[x];
    if (rb > db && 4096 / db > beats) beats = beats * db / rb;
    return (beats == 0) ? 8'd0 : (beats > 256) ? 8'd255 : 8'(beats - 1);
  endfunction

  // Early response is on for some RP (drawn or set by the test at build), or
  // the test programs it itself: the env then builds aou_early_bresp_chk.
  function bit early_used();
    for (int unsigned r = 0; r < n_rp; r++)
      if (pinned.early_resp[r] >= 0 || feat.early_resp[r] > 0) return 1'b1;
    return 1'b0;
  endfunction

  // One line with the feature settings in effect, for the log: what the test
  // set itself, else what the draw set, else the reset value. Splits are in
  // beats; the RP-mapping value is on the stimulus: line.
  function string feat_summary();
    aou_t1_feature_cfg p = pinned;
    aou_t1_feature_cfg d = feat;
    string s = "";
    string pri = "";
    string dst = "";
    for (int unsigned r = 0; r < n_rp; r++) begin
      s = {s, $sformatf({"rp%0d split aw/ar %0d/%0d beats agg %0d early %0d always %0d ",
                         "idchk %0d; "}, r,
                        eff(p.split_aw[r], d.split_aw[r], aou_t1_feature_cfg::RST_SPLIT) + 1,
                        eff(p.split_ar[r], d.split_ar[r], aou_t1_feature_cfg::RST_SPLIT) + 1,
                        eff(p.aggregator[r], d.aggregator[r], 0),
                        eff(p.early_resp[r], d.early_resp[r], 0),
                        eff(p.early_always[r], d.early_always[r], 0),
                        eff(p.slv_id_chk[r], d.slv_id_chk[r], 0))};
      pri = {pri, $sformatf("%0d", eff(p.rp_prior[r], d.rp_prior[r], int'(r)))};
      dst = {dst, $sformatf("%0d", eff(p.dest_rp[r], d.dest_rp[r], int'(r)))};
    end
    return $sformatf({"%sdest %s | qos mode %0d prior %s hp/np %0d/%0d timer res/thr %0d/%0d ",
                      "| lp mode %0d thr %0d | tmo ack/crd/deact %0d/%0d/%0d ",
                      "| traffic len<=%0d excl %0d%% small %0d%% small_long %0d%%%s"}, s, dst,
                     eff(p.arb_mode, d.arb_mode, aou_t1_feature_cfg::RST_ARB_MODE), pri,
                     eff(p.qos_to_hp, d.qos_to_hp, aou_t1_feature_cfg::RST_QOS_TO_HP),
                     eff(p.qos_to_np, d.qos_to_np, aou_t1_feature_cfg::RST_QOS_TO_NP),
                     eff(p.timer_resolution, d.timer_resolution,
                         aou_t1_feature_cfg::RST_TIMER_RESOLUTION),
                     eff(p.timer_threshold, d.timer_threshold,
                         aou_t1_feature_cfg::RST_TIMER_THRESHOLD),
                     eff(p.lp_mode, d.lp_mode, aou_t1_feature_cfg::RST_LP_MODE),
                     eff(p.lp_threshold, d.lp_threshold, aou_t1_feature_cfg::RST_LP_THRESHOLD),
                     eff(p.ack_timeout, d.ack_timeout, aou_t1_feature_cfg::RST_ACK_TIMEOUT),
                     eff(p.msgcredit_timeout, d.msgcredit_timeout,
                         aou_t1_feature_cfg::RST_MSGCREDIT_TIMEOUT),
                     eff(p.deactivate_timeout, d.deactivate_timeout,
                         aou_t1_feature_cfg::RST_DEACTIVATE_TIMEOUT),
                     rand_max_len + 1, rand_lock_pct, rand_small_pct, rand_small_long_pct,
                     (feat_note == "") ? "" : {" | +feat=", feat_note});
  endfunction

  // Port r shares its lane with another port under the drawn mapping.
  function bit rp_map_merged(int unsigned r);
    bit [8:0] v = 9'(rp_map);
    if (rp_map < 0 || !v[0] || r >= n_rp) return 1'b0;
    for (int unsigned q = 0; q < n_rp; q++)
      if (q != r && v[1 + 2 * q +: 2] == v[1 + 2 * r +: 2]) return 1'b1;
    return 1'b0;
  endfunction

  // The remote die's RP whose requests land on DUT RP x: the one its DEST_RP
  // map sends to x (the inverse of the DUT's, MAS 3.10.1), among the RPs the
  // remote die has; -1 when none does. Remote manager r is not on DUT RP r
  // once the seed draws a DEST_RP permutation (draw_dest_rp()).
  function int remote_rp_to(int unsigned x);
    for (int unsigned p = 0; p < l3_cfg.rp_count; p++)
      if (32'(l3_cfg.dest_rp[p]) == x) return int'(p);
    return -1;
  endfunction

  // The remote die's AXI data bytes on RP r.
  function int unsigned remote_bytes_of(int unsigned r);
    return (r < rp_remote_bytes.size() && rp_remote_bytes[r] != 0) ? rp_remote_bytes[r] :
                                                                     remote_bytes;
  endfunction

  // "N" sets remote_bytes; "N0,N1,..." sets rp_remote_bytes per RP.
  function void set_remote_bytes(string s);
    int unsigned q[$];
    int start = 0;
    for (int i = 0; i <= s.len(); i++) begin
      if (i == s.len() || s[i] == ",") begin
        if (i > start) q.push_back(s.substr(start, i - 1).atoi());
        start = i + 1;
      end
    end
    foreach (q[i])
      if (!(q[i] inside {32, 64, 128}))
        `uvm_fatal(get_type_name(), $sformatf("remote bytes %0d not 32, 64 or 128 (%s)", q[i], s))
    if (q.size() == 1) remote_bytes = q[0];
    else foreach (rp_remote_bytes[r]) if (r < q.size()) rp_remote_bytes[r] = q[r];
    remote_width_draw = 1'b0;
  endfunction

  // +remote_wts: a named weight set (aou_t1_remote_wts()) or the weights
  // themselves, "<matched>,<width>,<fewer>,<more>,<mixed>[,<merge>]".
  function void set_remote_wts(string s);
    int unsigned q[$];
    int start = 0;
    if (!(s inside {"default", "perf", "stress"})) begin
      for (int i = 0; i <= s.len(); i++) begin
        if (i == s.len() || s[i] == ",") begin
          if (i > start) q.push_back(s.substr(start, i - 1).atoi());
          start = i + 1;
        end
      end
      if (!(q.size() inside {5, 6}))
        `uvm_fatal(get_type_name(),
                   {"+remote_wts: default, perf, stress or 5-6 numbers, not ", s})
      remote_wts = '{matched: q[0], width: q[1], fewer: q[2], more: q[3], mixed: q[4],
                     merge: (q.size() == 5) ? remote_wts.merge : (q[5] != 0),
                     profile_pct: remote_wts.profile_pct, grant_spread: remote_wts.grant_spread};
      wts_note = {wts_note, (wts_note == "") ? "" : " ", "remote=", s};
      return;
    end
    remote_wts = aou_t1_remote_wts(s);
  endfunction

  // +remote_kind: the kind of remote die on every seed (draw_remote_kind()). A
  // kind this build or test cannot have is fatal: fewer RPs than a 1-RP DUT
  // or than remote_rp_min, more than AOU_RP_MAX, or another count (mixed) when
  // neither is possible.
  function void set_remote_kind(string s);
    aou_t1_remote_kind_e k;
    case (s)
      "matched": k = AOU_T1_REMOTE_MATCHED;
      "width":   k = AOU_T1_REMOTE_WIDTH;
      "fewer":   k = AOU_T1_REMOTE_FEWER;
      "more":    k = AOU_T1_REMOTE_MORE;
      "mixed":   k = AOU_T1_REMOTE_MIXED;
      default:
        `uvm_fatal(get_type_name(), {"+remote_kind: matched, width, fewer, more or mixed, not ", s})
    endcase
    if ((k == AOU_T1_REMOTE_FEWER && n_rp <= remote_rp_min) ||
        (k == AOU_T1_REMOTE_MORE && n_rp >= AOU_RP_MAX) ||
        (k == AOU_T1_REMOTE_MIXED && n_rp <= remote_rp_min && n_rp >= AOU_RP_MAX))
      `uvm_fatal(get_type_name(), $sformatf("+remote_kind=%s: not possible with %0d DUT RPs", s,
                                            n_rp))
    remote_kind_pin = int'(k);
  endfunction

  // On remote_wts.profile_pct of the seeds (+remote_profile_pct=N), the remote
  // die announces a profile for each of its RPs in every ActivateReq, of a
  // field shape drawn per RP (aou_t1_profile_fields()); otherwise the Basic
  // Profile (0/0/0). The DUT stores it in PROFILE_RMT_RPn and nothing acts on
  // it (AoU v0.8 Ch. 11), so random traffic meets non-basic profiles too. A
  // test that sets the profile itself (aou_base_test_seq::remote_profile())
  // does so later and wins. Its own stream: the remote group draws as before.
  function void draw_remote_profile();
    aou_t1_draw d = new("remote.profile");
    int unsigned pct = remote_wts.profile_pct;
    int unsigned shape[AOU_RP_MAX];
    int unsigned rnd[AOU_RP_MAX];
    void'($value$plusargs("remote_profile_pct=%d", pct));
    remote_profile_on = d.pct(pct);
    foreach (shape[r]) begin
      shape[r] = d.below(AOU_T1_PROFILE_SHAPES);
      rnd[r] = d.word();
    end
    if (!remote_profile_on) return;
    foreach (shape[r])
      aou_t1_profile_fields(shape[r], rnd[r], l3_cfg.profile_id[r], l3_cfg.profile_rev[r],
                            l3_cfg.profile_opt[r]);
  endfunction

  // The FDI model's corner knobs from the command line (stall, flit-cancel and
  // pl_error corners): fdi_plusargs() on every PHY, then +l1_cancel_pct and
  // +l1_cancel_mix=0|1.
  function void l1_plusargs();
    int unsigned v;
    foreach (fdi_cfg[p]) fdi_plusargs(fdi_cfg[p]);
    void'($value$plusargs("l1_cancel_pct=%d", l1_cancel_pct));
    if ($value$plusargs("l1_cancel_mix=%d", v)) l1_cancel_mix = v != 0;
  endfunction

  // The FDI model's pl_trdy, stall and pl_error knobs from the command line, applied to
  // one PHY's model config: +fdi_trdy=always|random|holes|bursty, +fdi_stall_pct,
  // +fdi_stall_mid_pct, +fdi_stall_trdy_free=0|1, +fdi_stall_hold_min,
  // +fdi_stall_hold_max, and +fdi_error_pct (the model's pl_error framing
  // errors, ucie_fdi_cfg error_pct). The FDI link-stress test applies them too,
  // after its own defaults.
  static function void fdi_plusargs(ucie_fdi_cfg c);
    string s;
    int unsigned v;
    if ($value$plusargs("fdi_trdy=%s", s)) begin
      case (s)
        "always": c.trdy_policy = UCIE_TRDY_ALWAYS;
        "random": c.trdy_policy = UCIE_TRDY_RANDOM;
        "holes":  c.trdy_policy = UCIE_TRDY_HOLES;
        "bursty": c.trdy_policy = UCIE_TRDY_BURSTY;
        default:  `uvm_fatal("aou_t1_env_cfg", {"+fdi_trdy: unknown policy ", s})
      endcase
    end
    if ($value$plusargs("fdi_stall_pct=%d", v)) c.stall_pct = v;
    if ($value$plusargs("fdi_stall_mid_pct=%d", v)) c.stall_mid_pct = v;
    if ($value$plusargs("fdi_stall_trdy_free=%d", v)) c.stall_trdy_free = v != 0;
    if ($value$plusargs("fdi_stall_hold_min=%d", v)) c.stall_hold_min = v;
    if ($value$plusargs("fdi_stall_hold_max=%d", v)) c.stall_hold_max = v;
    if ($value$plusargs("fdi_error_pct=%d", v)) c.error_pct = v;
    if (c.stall_hold_min > c.stall_hold_max)
      `uvm_fatal("aou_t1_env_cfg", $sformatf(
                 "+fdi_stall_hold_min=%0d is above +fdi_stall_hold_max=%0d",
                 c.stall_hold_min, c.stall_hold_max))
  endfunction

  // The random choices of every test, per seed, drawn from the profile
  // (set_profile()). AXI port timing: one timing profile for every local agent;
  // per S port and channel the manager may hold BREADY or RREADY low while the
  // port fills to its outstanding limit (aou_axi_timing b_fill_hold,
  // r_fill_hold) and may then keep as many requests in flight as the port
  // accepts, and may hold W behind later AWs (aw_ahead); applying a timing
  // profile to an agent (aou_axi_timing::apply()) turns the holds off, and a
  // traffic call with its own timing puts them back when it ends. Remote-die
  // response: its latency bound, a responder that serves requests concurrently,
  // WriteData ahead of the WriteReq, WriteResps returned in batches of 16 to
  // 48 (aou_packer_policy::wresp_batch), and WriteData and ReadData sent in
  // turn or oldest first (aou_packer_policy::data_alternate), and the remote
  // die's flit layout, credit return and WriteData sizing (draw_layout(),
  // draw_credit(), draw_wreq()). FDI timing:
  // fdi_knobs(); then the
  // link's software restart delay. The remote die's configuration is drawn
  // later, in finalize(). Each group draws from its own stream (aou_t1_draw),
  // which hashes the scenario's name in: every test at a given seed would
  // otherwise draw the same values, and a regression's few seeds would reach
  // only a few combinations of them.
  function void randomize_knobs();
    aou_t1_axi_wts_t  a = prof.axi;
    aou_t1_resp_wts_t q = prof.resp;
    aou_t1_draw da = new("axi");
    aou_t1_draw dr = new("resp");
    aou_t1_draw ds = new("sw_restart");
    aou_t1_draw dw = new("aw_ahead");
    aou_t1_draw dd = new("data_order");
    bit batch;
    int unsigned batch_n;
    int unsigned batch_wait;
    local_timing = aou_axi_timing_e'(aou_t1_pick(a.timing, da.word()));
    for (int unsigned r = 0; r < n_rp; r++) begin
      s_mgr_cfg[r].timing.apply(local_timing);
      m_sub_cfg[r].timing.apply(local_timing);
      s_mgr_cfg[r].w_before_aw_en = da.pct(a.w_before_aw_pct);
      m_sub_cfg[r].r_interleave_en = da.pct(a.interleave_pct);
      s_mgr_cfg[r].timing.b_fill_hold = da.pct(a.fill_hold_pct);
      s_mgr_cfg[r].timing.r_fill_hold = da.pct(a.fill_hold_pct);
      if (s_mgr_cfg[r].timing.b_fill_hold)
        s_mgr_cfg[r].max_wr_outstanding = AOU_T1_S_MO_CNT[r][0] + fill_over(r, 1'b1);
      if (s_mgr_cfg[r].timing.r_fill_hold)
        s_mgr_cfg[r].max_rd_outstanding = AOU_T1_S_MO_CNT[r][1] + fill_over(r, 1'b0);
    end
    // W held behind 1 to 3 later AWs on a share of the S ports (stress, so up
    // to four W bursts are open at an AW), from its own stream so that no
    // other knob's per-seed value moves.
    for (int unsigned r = 0; r < n_rp; r++)
      s_mgr_cfg[r].timing.aw_ahead = dw.pct(a.aw_ahead_pct) ? dw.in_range(3, 1) : 0;
    l3_cfg.resp_fork = dr.pct(q.resp_fork_pct);
    remote_lat_max = dr.in_range(q.lat_hi, q.lat_lo);
    l3_cfg.pol.wdata_first_pct = q.wdata_first_pct;
    batch = dr.pct(q.wresp_batch_pct);
    batch_n = dr.in_range(48, 16);
    batch_wait = dr.in_range(400, 100);
    if (batch) begin
      l3_cfg.pol.wresp_batch = batch_n;
      l3_cfg.pol.wresp_batch_wait = batch_wait;
    end
    draw_layout();
    draw_credit();
    draw_wreq();
    // WriteData and ReadData in turn or oldest first, from its own stream so
    // that no other knob's per-seed value moves.
    l3_cfg.pol.data_alternate = dd.pct(q.data_alt_pct);
    fdi_knobs();
    // Software restarts the link this many cycles after a link-down, drawn
    // per run so a DUT that asks anything of the link meanwhile is caught at
    // many delays; +ucie_sw_restart_delay=N fixes it.
    lsm_cfg.sw_restart_delay = ds.in_range(1500, 50);
    // The DUT never requests PM: it follows an L1 the Adapter enters (MAS), so
    // the tests have the Adapter enter it on its own.
    lsm_cfg.pm_by_adapter = 1'b1;
  endfunction

  // The remote die's flit layout (aou_t1_layout_e), from a stream of its own;
  // k >= 0 (+l3_layout) sets the kind. Only the layout's fields change: the
  // order of WriteData and its WriteReq, batches, and how grants spread over a
  // flit have draws of their own.
  function void draw_layout(int k = -1);
    aou_t1_draw       d = new("resp.layout");
    aou_packer_policy p = l3_cfg.pol;
    bit               odd = d.pct(prof.resp.layout_pct);
    int unsigned      kind = 1 + d.below(4);
    int unsigned      split = d.in_range(26, 1);
    int unsigned      hole = d.below(41);
    int unsigned      hole_max = d.in_range(8, 1);
    bit               few = d.below(4) == 0;
    int unsigned      msgs = d.in_range(4, 1);
    bit               span = d.below(4) != 0;
    bit               rnd = d.below(2) != 0;
    bit               last = d.below(2) != 0;
    bit               empty = d.below(2) != 0;
    layout = (k >= 0) ? aou_t1_layout_e'(k) : odd ? aou_t1_layout_e'(kind) : AOU_T1_LAYOUT_DUT;
    p.max_msgs_per_flit = 0;
    p.hole_pct = 0;
    p.split_at = -1;
    p.allow_span = 1'b1;
    p.random_order = 1'b0;
    p.bulk_last = 1'b1;
    p.empty_flit_pct = 0;
    case (layout)
      AOU_T1_LAYOUT_SPARSE: begin
        p.hole_pct = 50;
        p.max_hole = 6;
        p.random_order = 1'b1;
      end
      AOU_T1_LAYOUT_SINGLE: begin
        p.max_msgs_per_flit = 1;
        p.allow_span = 1'b0;
      end
      AOU_T1_LAYOUT_SPLIT: p.split_at = int'(split);
      AOU_T1_LAYOUT_RANDOM: begin
        p.hole_pct = hole;
        p.max_hole = hole_max;
        p.max_msgs_per_flit = few ? msgs : 0;
        p.allow_span = span;
        p.random_order = rnd;
        p.bulk_last = last;
        p.empty_flit_pct = empty ? 5 : 0;
      end
      default: ;
    endcase
  endfunction

  // The remote die's credit return (aou_t1_credit_e), from a stream of its own;
  // k >= 0 (+l3_credit) sets the kind. WriteData credit always comes back on
  // receipt (new()), and the advertised depths are left alone, so every class
  // still holds a whole burst.
  function void draw_credit(int k = -1);
    aou_t1_draw  d = new("resp.credit");
    bit          odd = d.pct(prof.resp.credit_pct);
    int unsigned kind = 1 + d.below(4);
    int unsigned slow = d.in_range(32, 4);
    credit = (k >= 0) ? aou_t1_credit_e'(k) : odd ? aou_t1_credit_e'(kind) : AOU_T1_CREDIT_DUT;
    l3_cfg.pol.cred_method = (credit == AOU_T1_CREDIT_HDR)   ? AOU_CRM_HDR :
                             (credit == AOU_T1_CREDIT_GRANT) ? AOU_CRM_GRANT :
                             (credit == AOU_T1_CREDIT_MIXED) ? AOU_CRM_MIXED : AOU_CRM_DUT_LIKE;
    foreach (l3_cfg.ret_policy[c]) begin
      if (c == AOU_CC_WDATA) continue;
      l3_cfg.ret_policy[c] = (credit == AOU_T1_CREDIT_SLOW) ? AOU_RET_DELAYED :
                             (c inside {AOU_CC_WREQ, AOU_CC_RREQ}) ? AOU_RET_ON_CONSUME :
                                                                    AOU_RET_IMMEDIATE;
    end
    if (credit == AOU_T1_CREDIT_SLOW) l3_cfg.ret_delay = slow;
  endfunction

  // For a test whose scenario is a layout or credit scheme of its own: the
  // remote die starts from the DUT's, not the seed's draw. +l3_layout and
  // +l3_credit still win.
  function void plain_link();
    draw_layout(AOU_T1_LAYOUT_DUT);
    draw_credit(AOU_T1_CREDIT_DUT);
  endfunction

  // The remote die's WriteReq and WriteData sizing (aou_t1_rwreq_e), from a
  // stream of its own; +remote_wreq sets it.
  protected function void draw_wreq();
    aou_t1_draw  d = new("resp.wreq");
    int unsigned v = d.below(100);
    aou_t1_resp_wts_t q = prof.resp;
    remote_wreq = (v < q.wreq_wide_pct) ? AOU_RWREQ_DUT_LIKE :
                  (v < q.wreq_wide_pct + q.wreq_upsize_pct) ? AOU_RWREQ_UPSIZE : AOU_RWREQ_AWSIZE;
  endfunction

  // For a test that needs the smallest WriteData for each AWSIZE, whatever the
  // seed drew; +remote_wreq still wins.
  function void plain_wreq();
    string s;
    if (!$value$plusargs("remote_wreq=%s", s)) remote_wreq = AOU_RWREQ_AWSIZE;
  endfunction

  // The Adapter's pl_trdy policy and stand-alone stalls, per seed on every
  // PHY, and the remote die's flit cancels, bubbles and gaps, from the
  // profile's FDI group. The common case is HOLES (ALWAYS in perf) without
  // stalls; trdy_odd_pct of the seeds take RANDOM or BURSTY pl_trdy (so pl_trdy
  // can also be low at a flit boundary), and stall_pct add stand-alone stalls
  // at a boundary or mid-flit, with pl_trdy held high or left to its policy
  // during the handshake. UCIe r3.0 §10.3.2 has a stall in Flit mode only on the
  // way to a power-management state, so these are an exception to "legal
  // traffic only", on few seeds (docs/DECISIONS.md D21). +fdi_trdy and the
  // +fdi_stall_* plusargs override this. A stall in LinkError is legal
  // (§10.3.3.7): on half of the seeds the Adapter starts one in half of the
  // LinkErrors it enters from Active (+ucie_le_stall_pct). On half of the seeds
  // the signals that mean something only with a valid take random values without
  // it (+ucie_idle_random). On rx_early_pct of the seeds, drawn from a stream
  // of its own so that no other knob's per-seed value moves, half of the link's Active entries
  // from Reset or Retrain let the remote die's flits arrive up to 40 cycles
  // before pl_state_sts reads Active, once the receiver handshake is complete
  // (UCIe r3.0 §10.2.7 rule 3); +ucie_rx_early and +ucie_rx_early_pct override
  // it. On rx_first_pct of the seeds, from another stream, half of the entries
  // start with pl_rx_active_req before the DUT has requested Active, as when
  // the remote die's request arrives first (§10.2.7 rule 1, §10.2.8;
  // +ucie_remote_active_first_pct overrides it). The Protocol ID of the remote
  // die's flits is 01b, 10b or 11b for the whole run: any value but 00b (a NOP)
  // is legal for a Streaming protocol (r3.0 Table 3-5), so the DUT must treat
  // them alike.
  function void fdi_knobs();
    aou_t1_fdi_wts_t f = prof.fdi;
    aou_t1_draw    d = new("fdi");
    aou_t1_draw    de = new("fdi.rx_early");
    aou_t1_draw    dp = new("fdi.pid");
    aou_t1_draw    dl = new("fdi.le_stall");
    aou_t1_draw    di = new("fdi.idle");
    aou_t1_draw    df = new("fdi.rx_first");
    ucie_fdi_trdy_e pol = f.trdy_ideal ? UCIE_TRDY_ALWAYS : UCIE_TRDY_HOLES;
    bit            stalls = d.pct(f.stall_pct);
    int unsigned   pct = d.in_range(5, 1);
    int unsigned   mid = d.in_range(90);
    bit            free = 1'(d.below(2));
    int unsigned   hmin = d.below(2);
    bit            odd = d.pct(f.trdy_odd_pct);
    bit            bursty = d.below(2) != 0;
    bit            idle;
    if (odd) pol = bursty ? UCIE_TRDY_BURSTY : UCIE_TRDY_RANDOM;
    l3_cfg.fh_byte0 = {2'(dp.in_range(3, 1)), 6'h00};
    l1_cancel_pct = f.cancel_pct;
    l1_bubble_pct = f.bubble_pct;
    l1_gap_pct = f.gap_pct;
    if (de.pct(f.rx_early_pct)) begin
      lsm_cfg.rx_early = 40;
      lsm_cfg.rx_early_pct = 50;
    end
    if (df.pct(f.rx_first_pct)) lsm_cfg.remote_active_first_pct = 50;
    lsm_cfg.le_stall_pct = dl.pct(50) ? 50 : 0;
    idle = di.pct(50);
    foreach (fdi_cfg[p]) begin
      fdi_cfg[p].trdy_policy = pol;
      fdi_cfg[p].idle_random = idle;
      fdi_cfg[p].stall_pct = 0;
      if (!stalls) continue;
      fdi_cfg[p].stall_pct = pct;
      fdi_cfg[p].stall_mid_pct = mid;
      fdi_cfg[p].stall_trdy_free = free;
      fdi_cfg[p].stall_hold_min = hmin;
    end
  endfunction

  // One line with the profile and what every knob group drew (after the
  // test's configure() and the plusargs), for the run log.
  function string stim_summary();
    bit [3:0] bh = '0;
    bit [3:0] rh = '0;
    string    aa = "";   // AW-ahead depth per S port, RP0 last as in bh
    foreach (s_mgr_cfg[r]) begin
      bh[r] = s_mgr_cfg[r].timing.b_fill_hold;
      rh[r] = s_mgr_cfg[r].timing.r_fill_hold;
      aa = {$sformatf("%0d", s_mgr_cfg[r].timing.aw_ahead), aa};
    end
    return $sformatf({"profile=%s phases=%0b | fdi: trdy=%s stall=%0d%% ",
                      "cancel/bubble/gap=%0d/%0d/%0d%% rx_early=%0d%%/%0d rx_first=%0d%% ",
                      "le_stall=%0d%% ",
                      "idle_random=%0b ",
                      "| axi: timing=%s fill_hold b/r=%4b/%4b w_before_aw=%0b ilv=%0b ",
                      "aw_ahead=%s ",
                      "| remote: %s rp_map=%0h | resp: lat<=%0d fork=%0b wdata_first=%0d%% ",
                      "wresp_batch=%0d wreq=%s layout=%s credit=%s ",
                      "profiles=%0b%s"}, prof.id.name(), phases_en,
                     fdi_cfg[0].trdy_policy.name(), fdi_cfg[0].stall_pct, l1_cancel_pct,
                     l1_bubble_pct, l1_gap_pct, lsm_cfg.rx_early_pct, lsm_cfg.rx_early,
                     lsm_cfg.remote_active_first_pct, lsm_cfg.le_stall_pct, fdi_cfg[0].idle_random,
                     local_timing.name(), bh, rh,
                     s_mgr_cfg[0].w_before_aw_en, m_sub_cfg[0].r_interleave_en,
                     aa, remote_kind.name(), rp_map, remote_lat_max, l3_cfg.resp_fork,
                     l3_cfg.pol.wdata_first_pct, l3_cfg.pol.wresp_batch, remote_wreq.name(),
                     layout.name(), credit.name(), remote_profile_on,
                     (wts_note == "") ? "" : {" | groups from: ", wts_note});
  endfunction

  function string convert2string();
    bit [3:0] bh = '0;
    bit [3:0] rh = '0;
    foreach (s_mgr_cfg[r]) begin
      bh[r] = s_mgr_cfg[r].timing.b_fill_hold;
      rh[r] = s_mgr_cfg[r].timing.r_fill_hold;
    end
    return $sformatf({"n_rp=%0d remote_rp_count=%0d rp_bytes=%p remote_bytes=%0d ",
                      "rp_remote_bytes=%p phy=%0d/%0d fdi_beat_bytes=%0d ",
                      "spec=%s timing=%s remote_lat<=%0d resp_fork=%0b ",
                      "l1 cancel/bubble=%0d/%0d fill_hold b/r=%4b/%4b rp_map=%0h"},
                     n_rp, remote_rp_count, rp_bytes, remote_bytes, rp_remote_bytes,
                     lsm_cfg.active_phy,
                     lsm_cfg.n_phy, fdi_cfg[lsm_cfg.active_phy].beat_bytes, spec_rev.name(),
                     local_timing.name(), remote_lat_max, l3_cfg.resp_fork, l1_cancel_pct,
                     l1_bubble_pct, bh, rh, rp_map);
  endfunction
endclass
