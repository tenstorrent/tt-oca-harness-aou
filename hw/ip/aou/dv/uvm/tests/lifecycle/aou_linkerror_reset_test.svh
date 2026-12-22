// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// AOU_SW_RESET at any time around a LinkError under traffic: before the
// D2D Adapter reports the LinkError the DUT asked for (inside an RX flit or at
// the start of one) or after it, then the link restarted and traffic both
// ways (aou_linkerror_reset_vseq; +cause, +reset_at, +le_react, +loops), or
// with an acknowledged FDI stall held across the reset (+stall_held=1), or
// with a TX flit the LinkError interrupted drained in LinkError (+le_drain),
// or with the stall request's fall timed around a software reset or the end of
// a drain (+le_withdraw; at 256 B the stall is already acknowledged).
class aou_linkerror_reset_test extends aou_base_test;
  `uvm_component_utils(aou_linkerror_reset_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_linkerror_reset_vseq";
    num_txns = 20;
  endfunction

  // A hang shows within 2 ms of simulated time; every scenario here ends
  // well before.
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    uvm_top.set_timeout(2ms, 1);
  endfunction
endclass
