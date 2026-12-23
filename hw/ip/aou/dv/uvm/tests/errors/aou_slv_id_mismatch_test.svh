// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Subordinate-side ID mismatch on every RP (aou_slv_id_mismatch_vseq). No
// traffic: only unsolicited responses from the remote die.
class aou_slv_id_mismatch_test extends aou_base_test;
  `uvm_component_utils(aou_slv_id_mismatch_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_slv_id_mismatch_vseq";
    min_l2r = 0;
    min_r2l = 0;
  endfunction

  // An unsolicited remote response on a lane the asymmetric RP mapping merges
  // reaches the port its ID's low bits name, through a remap table that may
  // take it as a completion; MAS 7.2.2 leaves that uncontained, so these
  // injections keep the mapping off merged routes, where the S port stays
  // judged through the stray. The remote die answers on every RP, so it must
  // have them all (MAS 3.10.1).
  function void configure();
    cfg.rp_map_pct = 0;
    cfg.remote_rp_min = cfg.n_rp;
  endfunction
endclass
