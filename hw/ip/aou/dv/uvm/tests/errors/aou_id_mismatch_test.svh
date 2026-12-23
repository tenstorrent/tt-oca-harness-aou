// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// AXI ID mismatch on the M and S ports, every RP (aou_id_mismatch_vseq).
class aou_id_mismatch_test extends aou_base_test;
  `uvm_component_utils(aou_id_mismatch_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_id_mismatch_vseq";
    num_txns = 10;
  endfunction

  // An unsolicited remote response on a lane the asymmetric RP mapping merges
  // reaches the port its ID's low bits name, through a remap table that may
  // take it as a completion; MAS 7.2.2 leaves that uncontained. These
  // injections keep the mapping off, so every S port is on a direct route,
  // where the DUT contains the stray and the port stays judged through it.
  // The subordinate side has the remote die answer on every RP, so it must
  // have them all: it sends nothing on an RP it lacks (MAS 3.10.1). With
  // +inflight=1 the manager side needs them all too: the remote die keeps
  // traffic in flight on every RP's M port.
  function void configure();
    string side = "all";
    int inflight = 0;
    cfg.rp_map_pct = 0;
    void'($value$plusargs("side=%s", side));
    void'($value$plusargs("inflight=%d", inflight));
    if (side != "mgr" || inflight != 0) cfg.remote_rp_min = cfg.n_rp;
  endfunction
endclass
