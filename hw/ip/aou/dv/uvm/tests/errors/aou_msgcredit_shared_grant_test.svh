// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// A CrdtGrant in the remote die's ActivateAck flit ends the DUT's MsgCredit
// wait (aou_msgcredit_shared_grant_vseq). The remote die packs like the DUT
// (header MsgCredit after the initial CrdtGrant, no extra or spanning
// CrdtGrants) and shares every Activation flit; +act_share_pct=0 is the
// control. Plusargs: +tmo=0..7.
class aou_msgcredit_shared_grant_test extends aou_base_test;
  `uvm_component_utils(aou_msgcredit_shared_grant_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_msgcredit_shared_grant_vseq";
    num_txns = 10;
  endfunction

  virtual function void configure();
    cfg.plain_link();
    cfg.l3_cfg.pol.set_dut_like();
    cfg.l3_cfg.pol.act_share_pct = 100;
  endfunction
endclass
