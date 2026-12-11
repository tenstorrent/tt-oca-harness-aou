// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Deactivation controls: the DEACTIVATE_TIME_OUT_VALUE quiet window,
// INT_DEACTIVATE_PROPERTY and DEACTIVATE_FORCE on a deactivation stuck
// because the remote die's downstream never drains
// (aou_deact_ctrl_vseq, +mode=tov|property|force_stuck).
class aou_deact_ctrl_test extends aou_base_test;
  `uvm_component_utils(aou_deact_ctrl_test)

  function new(string name, uvm_component parent);
    string mode;
    super.new(name, parent);
    vseq_type = "aou_deact_ctrl_vseq";
    num_txns = 8;
    // force_stuck: more requests per RP than the remote die's buffer, the DUT
    // and the local manager hold during the stall, so some are still to issue
    // after the reset.
    if ($value$plusargs("mode=%s", mode) && mode == "force_stuck") num_txns = 64;
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    uvm_top.set_timeout(2ms, 1);
  endfunction
endclass
