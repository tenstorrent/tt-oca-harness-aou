// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The Adapter's own L1 entry (stallreq/ack first; cfg.pm_by_adapter),
// `ev_cycles` in L1, then a remote-initiated exit, as one event
// (ucie_lsm_item::then_exit).
class ucie_lsm_l1_seq extends ucie_lsm_event_seq;
  `uvm_object_utils(ucie_lsm_l1_seq)

  function new(string name = "ucie_lsm_l1_seq");
    super.new(name);
    ev_kind = LSM_EV_L1_ENTRY;
    ev_then_exit = 1'b1;
  endfunction
endclass
