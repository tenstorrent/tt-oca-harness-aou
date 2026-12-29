// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Demotes to info, and counts, the errors a test provokes on purpose: every
// scoreboard error (AXI-S..), the monitor rules (AXI-R..) the test has put in
// expected[], and with stray_ok the manager driver's report of a response that
// matches no request. Any other error stays an error.
class aou_axi_selftest_catcher extends uvm_report_catcher;
  `uvm_object_utils(aou_axi_selftest_catcher)

  int unsigned n_caught;          // scoreboard errors
  int unsigned n_stray;           // the manager driver's stray responses
  int unsigned by_rule[string];   // errors per rule (AXI-S01.., AXI-R01..)
  bit          expected[string];
  bit          stray_ok = 1'b0;

  function new(string name = "aou_axi_selftest_catcher");
    super.new(name);
  endfunction

  function int unsigned count(string rule);
    return by_rule.exists(rule) ? by_rule[rule] : 0;
  endfunction

  function action_e catch();
    string msg = get_message();
    string id = get_id();
    string rule = msg.len() > 7 ? msg.substr(0, 6) : "";
    if (get_severity() != UVM_ERROR) return THROW;
    if (id == "aou_scoreboard" && rule != "" && rule.substr(0, 4) == "AXI-S") begin
      n_caught++;
      by_rule[rule] = count(rule) + 1;
      set_severity(UVM_INFO);
    end else if (id == "aou_axi_monitor" && expected.exists(rule)) begin
      by_rule[rule] = count(rule) + 1;
      set_severity(UVM_INFO);
    end else if (id == "aou_axi_mgr_driver" && stray_ok) begin
      n_stray++;
      set_severity(UVM_INFO);
    end
    return THROW;
  endfunction
endclass
