// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// AXI error responses both ways and the response error debug FIFO
// (aou_axi_err_resp_vseq).
class aou_axi_err_resp_test extends aou_base_test;
  `uvm_component_utils(aou_axi_err_resp_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_axi_err_resp_vseq";
    num_txns = 10;
  endfunction

  // Both sequences run transactions both ways on every RP, so the remote die
  // must have them all: it gives no credit on an RP it lacks (MAS 3.10.1).
  // A write into an error region expects the region's error on BRESP; an
  // early write response (MAS 3.7.1) answers OKAY first and reports the error
  // by interrupt instead, so the seed's feature draw leaves early response
  // off (aou_early_bresp_test covers that case).
  function void configure();
    aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("f");
    foreach (f.early_resp[r]) f.early_resp[r] = 0;
    cfg.pin(f);
    cfg.remote_rp_min = cfg.n_rp;
  endfunction

  // The error regions follow the remote die and DEST_RP, which the env draws
  // in its build phase; the scoreboard copies the memories at the start of
  // simulation.
  function void end_of_elaboration_phase(uvm_phase phase);
    super.end_of_elaboration_phase(phase);
    aou_axi_err_resp_vseq::add_regions(cfg);
  endfunction
endclass
