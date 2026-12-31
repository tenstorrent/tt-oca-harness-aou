// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

typedef class aou_split_test;   // pick_rps()

// Stimulus for AXI request attributes across the link, both directions (plan
// 4.26-4.28, 5.24-5.26, 4.30): every transfer steps AxQOS 0-15, AxPROT 0-7 and
// the legal AxCACHE encodings, separately for writes and reads
// (+dp_attr_sweep), and the AXI agents on both dies give every request, B and
// W or R beat a random 16-bit AXI USER of its own (aou_axi_cfg::next_user()), which
// the remote die sends as the FLEX of its messages. The env's aou_t1_attr_chk
// checks the attributes on both ends of the link, that the FLEX of every
// message the DUT sends is the USER its AXI port got (AoU v0.8 5.2 / 11.1:
// FLEX = USER[15:0] in the Basic Profile; DP-R08) and that the USER its ports
// present for the remote die's messages is their FLEX (DP-R12), the
// scoreboard the data, and xfer_cov.attr_cg shows every value was carried.
// Bursts are 1 to 16 beats and the split lengths come from the feature draw,
// so Non-modifiable bursts (AxCACHE[1]=0) of up to 16 beats meet
// short split lengths, which must not cut them (AXI4 A4.3.1, aou_t1_mshape_chk).
// +attr_user=1 (plan 4.30) lowers MAX_AxBURSTLEN to 4 beats on every RP, then
// runs the USER rounds of
// aou_attr_vseq first: all ones, a walking bit, random values and 0 on every
// channel, in an unsplit one-beat write, split 16-beat bursts (several B
// merged into one WriteResp) and, with +remote_bytes wider than the RP, reads
// the DUT downsizes (several local R beats merged into one ReadData, which
// carries the first beat's RUSER, also where the first ReadData is that one
// beat). A remote die narrower than the RP, or
// the aggregator (aou_aggregator_test +agg_en=1), merges WriteData beats into
// one W beat, which carries the first one's WUSER. l3.cg_flex counts the FLEX values seen.
// +attr_excl=1 (plan 4.25, 5.23) adds the exclusive rounds of aou_attr_vseq
// first; aou_t1_attr_chk checks each exclusive response is the subordinate's,
// and xfer_cov.excl_cg counts EXOKAY and failed exclusives each way. The
// splitter limits and the aggregator are the seed's draw, as in any test,
// since the DUT never splits or aggregates an exclusive (MAS 3.6.2, 3.8). To
// set them, use +split_aw and +split_ar (as in aou_split_test) and +feat=agg:on
// or agg:off.
// +attr_early=1 enables early write responses on every RP, makes the
// exclusive accesses bufferable (AWCACHE[0]=1) and the traffic after them
// writes only (half bufferable, no sweep): an exclusive write still gets its
// real EXOKAY, since only the subordinate can grant it (MAS 3.7.1: AWLOCK=1
// is never answered early, whatever AWCACHE[0] and EARLY_ALWAYS_EN say).
class aou_attr_test extends aou_dp_base_test;
  `uvm_component_utils(aou_attr_test)

  int          excl;
  int          early;
  int          user;
  int          aw[4] = '{-1, -1, -1, -1};
  int          ar[4] = '{-1, -1, -1, -1};

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_attr_vseq";
  endfunction

  function void set_knobs();
    string s;
    void'($value$plusargs("attr_excl=%d", excl));
    void'($value$plusargs("attr_early=%d", early));
    void'($value$plusargs("attr_user=%d", user));
    k.dir = AOU_T1_BOTH_DIRS;
    k.attr_sweep = 1'b1;
    // The sweep walks AxCACHE and this list together, a cycle of 20 requests.
    // With 7 entries in this order each Non-modifiable AxCACHE gets a 16-beat
    // write and a 16-beat read within the 48 requests of each manager, unless
    // the seed's narrow-request draw replaces that request or the M-port burst
    // cap (aou_t1_env_cfg::cap_m_lens()) shortens it.
    k.lens = '{0, 15, 7, 3, 1, 2, 15};
    k.n = 48;
    // 4-beat splits for the USER rounds.
    if (user != 0) begin
      foreach (aw[r]) aw[r] = 3;
      foreach (ar[r]) ar[r] = 3;
    end
    if ($value$plusargs("split_aw=%s", s)) aou_split_test::pick_rps(s, aw);
    if ($value$plusargs("split_ar=%s", s)) aou_split_test::pick_rps(s, ar);
    k.feat = aou_t1_feature_cfg::type_id::create("feat");
    for (int unsigned r = 0; r < AOU_T1_RP_COUNT; r++) begin
      k.feat.split_aw[r] = aw[r];
      k.feat.split_ar[r] = ar[r];
    end
    if (early != 0) begin
      for (int unsigned r = 0; r < AOU_T1_RP_COUNT; r++) k.feat.early_resp[r] = 1;
      // Writes only after the exclusive rounds, so no read races an early B.
      k.wr_pct = 100;
      k.attr_sweep = 1'b0;
      k.bufferable_pct = 50;
    end
    uvm_config_db#(bit)::set(null, "*", "attr_excl", excl != 0);
    uvm_config_db#(bit)::set(null, "*", "attr_user", user != 0);
    uvm_config_db#(bit [3:0])::set(null, "*", "attr_excl_cache", (early != 0) ? 4'b0011 : 4'b0010);
  endfunction

  function void configure_test();
    cfg.l3_cfg.pol.prof_pct = 50;
  endfunction

  // The error regions follow the remote die and DEST_RP, which the env draws
  // in its build phase; the scoreboard copies the memories at the start of
  // simulation.
  function void end_of_elaboration_phase(uvm_phase phase);
    super.end_of_elaboration_phase(phase);
    if (excl != 0) aou_attr_vseq::add_regions(cfg);
  endfunction
endclass
