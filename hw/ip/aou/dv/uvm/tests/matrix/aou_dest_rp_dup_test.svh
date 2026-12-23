// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// [NEG] Duplicate DEST_RP values (plan 12.12, FEAT-R38, MAS 3.10.3): the DUT
// reports them in DEST_RP_DUP and does not activate until software has
// corrected DEST_RP, whichever die starts, and it ignores a DEST_RP write from
// then until DISABLED (aou_dest_rp_dup_vseq). The corrected mapping is the permutation of
// aou_dest_rp_test, whose checks judge the traffic. Needs 2 or more RPs.
class aou_dest_rp_dup_test extends aou_dest_rp_test;
  `uvm_component_utils(aou_dest_rp_dup_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_dest_rp_dup_vseq";
  endfunction

  function void set_knobs();
    super.set_knobs();
    if (AOU_T1_RP_COUNT < 2) `uvm_fatal(get_type_name(), "needs a build with 2 or more RPs")
  endfunction
endclass
