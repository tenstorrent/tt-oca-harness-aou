// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// FDI link events mid-traffic: Retrain, clk_req, L1, LinkError, LinkReset,
// inband_pres (aou_link_event_vseq). The events with AoU deactivated around
// them may change the static configuration before the next activation (redraw_en).
class aou_link_event_test extends aou_base_test;
  `uvm_component_utils(aou_link_event_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_link_event_vseq";
    num_txns = 20;
  endfunction

  function void configure();
    cfg.redraw_en = 1'b1;
  endfunction

  // A hang shows within 2 ms of simulated time; every scenario here,
  // the 2^18-cycle time-outs included, ends well before.
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    uvm_top.set_timeout(2ms, 1);
  endfunction
endclass
