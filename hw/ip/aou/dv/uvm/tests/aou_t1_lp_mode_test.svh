// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// See aou_t1_lp_mode_vseq.
class aou_t1_lp_mode_test extends aou_base_test;
  `uvm_component_utils(aou_t1_lp_mode_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_t1_lp_mode_vseq";
  endfunction

  // The vseq programs TX_LP_MODE for each session itself; the seed's
  // feature draw leaves low-power mode alone.
  function void configure();
    aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("f");
    f.lp_mode = 0;
    cfg.pin(f);
  endfunction
endclass
