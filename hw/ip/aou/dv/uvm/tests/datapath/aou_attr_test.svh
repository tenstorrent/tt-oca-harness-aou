// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Stimulus for AXI request attributes across the link, both directions (plan
// 4.26-4.28, 5.24-5.26, 4.30): every transfer steps AxQOS 0-15, AxPROT 0-7 and
// the legal AxCACHE encodings, separately for writes and reads
// (+dp_attr_sweep), and the AXI agents on both dies give every transaction a
// random 16-bit AXI USER (the env default, +user_mode=const_per_txn), which
// the remote die sends as the FLEX of its messages. The env's aou_t1_attr_chk
// checks the attributes on both ends of the link, that the FLEX of every
// message the DUT sends is the USER its AXI port got (AoU v0.8 5.2 / 11.1:
// FLEX = USER[15:0] in the Basic Profile; DP-R08) and that the USER its ports
// present for the remote die's messages is their FLEX (DP-R12), the
// scoreboard the data, and xfer_cov.attr_cg shows every value was carried.
// +attr_user=1 (plan 4.30) sets USER per beat (+user_mode=per_beat) and lowers
// MAX_AxBURSTLEN to 4 beats on every RP, then runs the USER rounds of
// aou_attr_vseq first: all ones, a walking bit, random values and 0 on every
// channel, in an unsplit one-beat write, split 16-beat bursts (several B
// merged into one WriteResp) and, with +remote_bytes wider than the RP, reads
// the DUT downsizes (several local R beats merged into one ReadData, which
// carries the first beat's RUSER). l3.cg_flex counts the FLEX values seen.
// +attr_excl=1 (plan 4.25, 5.23) adds the exclusive rounds of aou_attr_vseq
// first; aou_t1_attr_chk checks each exclusive response is the subordinate's,
// and xfer_cov.excl_cg counts EXOKAY and failed exclusives each way. Unless
// the USER rounds (+attr_user=1) lower it, it keeps MAX_AxBURSTLEN at 16
// beats (the reset value) on every RP: software must not set a splitter limit
// shorter than a naturally sized exclusive, and whether the DUT may split a remote
// exclusive longer than the limit is an open question for the RTL owners.
// Remote-to-local exclusive rounds are skipped on a port that splits shorter,
// so with +attr_user=1 they all are.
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
  int          excl_with_agg;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_attr_vseq";
  endfunction

  function void set_knobs();
    void'($value$plusargs("attr_excl=%d", excl));
    void'($value$plusargs("attr_early=%d", early));
    void'($value$plusargs("attr_user=%d", user));
    k.dir = AOU_T1_BOTH_DIRS;
    k.attr_sweep = 1'b1;
    k.lens = '{0, 1, 3, 7};
    k.n = 48;
    // 4-beat splits for the USER rounds; otherwise 16 beats (the reset
    // value) under +attr_excl=1, so no port cuts a remote exclusive.
    if (user != 0 || excl != 0) begin
      k.feat = aou_t1_feature_cfg::type_id::create("feat");
      for (int unsigned r = 0; r < AOU_T1_RP_COUNT; r++) begin
        k.feat.split_aw[r] = (user != 0) ? 3 : 15;
        k.feat.split_ar[r] = (user != 0) ? 3 : 15;
      end
    end
    // Under +attr_excl=1 the aggregator stays off as well, so the remote
    // exclusive rounds reach every port (an aggregator would turn them off
    // until GitHub issue #193 is fixed); +excl_with_agg=1 leaves it to the
    // draw.
    void'($value$plusargs("excl_with_agg=%d", excl_with_agg));
    if (excl != 0 && excl_with_agg == 0)
      for (int unsigned r = 0; r < AOU_T1_RP_COUNT; r++) k.feat.aggregator[r] = 0;
    if (early != 0) begin
      if (k.feat == null) k.feat = aou_t1_feature_cfg::type_id::create("feat");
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
    // A new USER value on every W and R beat; +user_mode= still overrides.
    if (user != 0) cfg.user_mode = AOU_AXI_USER_PER_BEAT;
  endfunction
endclass
