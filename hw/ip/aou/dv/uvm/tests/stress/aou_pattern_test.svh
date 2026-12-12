// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Data patterns written and read back in both directions (plan 7.4-7.9):
// +dp_pattern=walk1|walk0|ones|zeros|checker|addr (aou_pattern_seq). The
// scoreboard compares every byte against the golden memories. The walks use
// full-width aligned bursts of 16 and 32 beats (shorter where the manager's
// burst-length limit caps them; 32 beats of the widest, 128-byte beat fill
// exactly one 4 KB page), and each manager issues
// enough of them to move the single 1 or 0 through every bit of its port's
// beat (256, 512 or 1024 bits), each read back on the same path
// (seq.walk_cg).
class aou_pattern_test extends aou_dp_base_test;
  `uvm_component_utils(aou_pattern_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void set_knobs();
    string pat = "walk1";   // aou_pattern_seq's default
    k.lens = '{0, 1, 3, 7, 15};
    k.loopback = 1'b1;
    k.batch = 8;
    k.wr_pct = 100;
    k.n = 64;
    void'($value$plusargs("dp_pattern=%s", pat));
    if (pat == "walk1" || pat == "walk0") begin
      // The sequence raises the count to what the walk needs on its port.
      k.full_size = 1'b1;
      k.align = aou_dp_knobs::DP_ALIGN_ALIGNED;
      k.lens = '{15, 31};
      k.n = 16;
    end
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    aou_dp_seq::type_id::set_type_override(aou_pattern_seq::get_type());
  endfunction
endclass
