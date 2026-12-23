// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Interrupt status, masks and write-1-to-clear (aou_int_vseq).
class aou_int_test extends aou_base_test;
  `uvm_component_utils(aou_int_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_int_vseq";
    num_txns = 10;
  endfunction

  // An unsolicited remote response on a lane the asymmetric RP mapping merges
  // reaches the port its ID's low bits name, through a remap table that may
  // take it as a completion; MAS 7.2.2 leaves that uncontained, so these
  // injections keep the mapping off merged routes, where the S port stays
  // judged through the stray. Every mode but w1c drives each DUT RP, so the
  // remote die must have them all: it gives no credit on an RP it lacks
  // (MAS 3.10.1). The modes with early-response errors program EARLY_BRESP_EN
  // themselves around those parts: the feature is pinned off for the rest of
  // the test, which also has the env build the early response checker that
  // predicts the errors (MAS 3.7.3). The modes that inject unrequested
  // responses (all, multi) need the subordinate response-ID check on
  // (AXI_SLV_ID_MISMATCH_EN, MAS 7.2.2) for every injection, including those
  // after the link recoveries' core resets, which clear it: the sequence writes
  // it itself and again after each such reset, so it is pinned on here and left
  // out of the seed's feature draw.
  function void configure();
    string mode = "all";
    aou_int_vseq::add_regions(cfg);
    cfg.rp_map_pct = 0;
    void'($value$plusargs("mode=%s", mode));
    if (mode != "w1c") cfg.remote_rp_min = cfg.n_rp;
    if (mode inside {"all", "early", "multi", "race"}) begin
      aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("f");
      foreach (f.early_resp[r]) f.early_resp[r] = 0;
      if (mode inside {"all", "multi"})
        for (int unsigned r = 0; r < cfg.n_rp; r++) f.slv_id_chk[r] = 1;
      cfg.pin(f);
    end
  endfunction
endclass
