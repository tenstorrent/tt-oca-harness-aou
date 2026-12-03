// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Write-data progress through the aggregator (plan 17.2,
// tenstorrent/tt-oca-harness-aou#154): aou_agg_progress_vseq with the
// aggregator on and the reset split of 16 beats on every RP, the asymmetric
// RP mapping off and a remote RP for every DUT RP. +agg_gap=N sets the
// cycles between the delayed write's WriteData (default 400). T1-C46 judges
// it; the scoreboard checks the bytes.
class aou_agg_progress_test extends aou_dp_base_test;
  `uvm_component_utils(aou_agg_progress_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_agg_progress_vseq";
  endfunction

  function void set_knobs();
    k.feat = aou_t1_feature_cfg::type_id::create("feat");
    for (int unsigned r = 0; r < AOU_T1_RP_COUNT; r++) begin
      k.feat.aggregator[r] = 1;
      k.feat.split_aw[r] = aou_t1_feature_cfg::RST_SPLIT;
      k.feat.split_ar[r] = aou_t1_feature_cfg::RST_SPLIT;
    end
    k.dir = AOU_T1_R2L;
  endfunction

  function void configure_test();
    cfg.rp_map_pct = 0;
    cfg.remote_rp_min = cfg.n_rp;
  endfunction
endclass
