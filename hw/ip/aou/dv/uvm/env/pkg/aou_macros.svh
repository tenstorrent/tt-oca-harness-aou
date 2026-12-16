// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Testbench-wide macros. Include after uvm_macros.svh.

`ifndef AOU_MACROS_SVH
`define AOU_MACROS_SVH

// randomize() must never fail silently: without a constraint solver Verilator
// returns 0 and leaves every field zero.
`define AOU_RANDOMIZE(OBJ) \
  if (OBJ.randomize() == 0) \
    `uvm_fatal("RANDOMIZE", {"randomize() failed for ", `"OBJ`"})

`define AOU_RANDOMIZE_WITH(OBJ, CONSTRAINTS) \
  if ((OBJ.randomize() with CONSTRAINTS) == 0) \
    `uvm_fatal("RANDOMIZE", {"randomize() with {...} failed for ", `"OBJ`"})

// A broken rule on a path a test may give up on until its reset (aou_unjudged,
// docs/DECISIONS.md D22), from a uvm_report_object: a UVM_ERROR with the
// caller's file and line, or only a log line while path P (index I) is not
// judged. AOU_UJ_RULE_ERROR also counts rule RULE in the rule ledger for the
// same path and index (aou_unjudged::fire()).
`define AOU_UJ_ERROR(P, I, MSG) \
  begin aou_unjudged::report(this, P, I, MSG, "", `uvm_file, `uvm_line); end

`define AOU_UJ_RULE_ERROR(RULE, P, I, MSG) \
  begin aou_unjudged::report(this, P, I, MSG, RULE, `uvm_file, `uvm_line); end

`endif  // AOU_MACROS_SVH
