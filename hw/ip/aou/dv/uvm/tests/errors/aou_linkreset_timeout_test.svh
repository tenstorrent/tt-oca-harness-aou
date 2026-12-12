// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Ack and MsgCredit time-outs, LinkReset and recovery (aou_linkreset_timeout_vseq).
class aou_linkreset_timeout_test extends aou_base_test;
  `uvm_component_utils(aou_linkreset_timeout_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_linkreset_timeout_vseq";
    num_txns = 10;
  endfunction

  // The base test's limit plus the time-outs +tmo asks for (2^(v+18) core
  // cycles of 1 ns each); value 7 alone is about 34 ms.
  function void build_phase(uvm_phase phase);
    string s;
    int unsigned tmos[$];
    int unsigned n;
    longint unsigned cycles = 0;
    super.build_phase(phase);
    if (!$value$plusargs("tmo=%s", s)) return;
    n = aou_dp_knobs::parse_list(s, tmos);
    for (int unsigned i = 0; i < n; i++) begin
      if (tmos[i] <= 7) cycles += 64'(1) << (tmos[i] + 18);
    end
    uvm_top.set_timeout(time'(20ms + cycles * 1ns), 1);
  endfunction
endclass
