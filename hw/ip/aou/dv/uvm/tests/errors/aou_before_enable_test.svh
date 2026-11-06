// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// AXI requests before AoU activation (aou_before_enable_vseq).
class aou_before_enable_test extends aou_base_test;
  `uvm_component_utils(aou_before_enable_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_before_enable_vseq";
    num_txns = 10;
  endfunction

  // Requests before activation must not complete; an early write response
  // (MAS 3.7.1) would answer a write at once, so the seed's feature draw
  // leaves early response off.
  function void configure();
    aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("f");
    foreach (f.early_resp[r]) f.early_resp[r] = 0;
    cfg.pin(f);
  endfunction
endclass
