// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// A request accepted on an S port in the cycle the DUT decides its
// DeactivateReq, then a reactivation that would expose a request whose credit
// the DUT lost track of (aou_deact_decision_vseq).
class aou_deact_decision_test extends aou_base_test;
  `uvm_component_utils(aou_deact_decision_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_deact_decision_vseq";
    num_txns = 10;
  endfunction
endclass
