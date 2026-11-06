// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Early write response enable of one RP (WRITE_EARLY_RESPONSE_RPn.EARLY_BRESP_EN)
// with EARLY_ALWAYS_EN, and its write-transaction watchdog enable (WDT_EN); -1
// leaves a field unchanged.
class aou_reg_early_resp_seq extends aou_reg_base_seq;
  `uvm_object_utils(aou_reg_early_resp_seq)

  int unsigned rp = 0;
  int          enable = 1;
  int          wdt_en = -1;
  int          always_en = -1;   // EARLY_ALWAYS_EN; -1 leaves it

  function new(string name = "aou_reg_early_resp_seq");
    super.new(name);
  endfunction

  task body();
    uvm_reg rg = rm.get_reg_by_name($sformatf("write_early_response_rp%0d", rp));
    want(field(rg, "early_bresp_en"), enable);
    want(field(rg, "wdt_en"), wdt_en);
    want(field(rg, "early_always_en"), always_en);
    commit();
  endtask
endclass
