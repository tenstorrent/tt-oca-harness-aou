// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// L3 -> L1: the flit source of the UCIe model for the whole test. next_flit()
// gives each flit L3 builds (tx_flit_export, blocks until L3 has one); the
// model does everything the Adapter does with it, and drops one it still holds
// when the link goes down or the env resets the layers above. As a link-state
// observer the pump also tells L3 when the link goes down, which ends the flit
// stream (aou_l3_model::link_down()): no message continues across it.
class aou_t1_l1_pump_seq extends ucie_flit_seq implements ucie_lsm_observer;
  `uvm_object_utils(aou_t1_l1_pump_seq)

  aou_l3_agent  l3;
  // Flits handed to L1, also one it drops at a reset or link down or abandons at a
  // LinkError; aou_t1_tr_done_chk forgets their requests at the next DISABLED or core reset.
  int unsigned  n_handed;
  int unsigned  n_link_down;  // losses of the link (link_down() to L3)
  bit           busy;    // holding a flit L3 built that L1 has not finished driving

  function new(string name = "aou_t1_l1_pump_seq");
    super.new(name);
  endfunction

  // ucie_lsm_observer: every clock. The model has dropped the flits it holds.
  virtual function void observe(ucie_lsm_obs_t cur, ucie_lsm_obs_t prev);
    if (cur.sts inside {LSM_LINKRESET, LSM_LINKERROR, LSM_DISABLED} &&
        !(prev.sts inside {LSM_LINKRESET, LSM_LINKERROR, LSM_DISABLED})) begin
      n_link_down++;
      l3.model.link_down();
    end
  endfunction

  protected virtual task next_flit(output ucie_flit_item it);
    aou_l3_flit_item lit;
    l3.tx_flit_export.get(lit);
    busy = 1'b1;
    it = ucie_flit_item::type_id::create("it");
    foreach (it.data[i]) it.data[i] = lit.bytes[i];
  endtask

  protected virtual function void flit_done(ucie_flit_item it);
    n_handed++;
    busy = 1'b0;
  endfunction
endclass
