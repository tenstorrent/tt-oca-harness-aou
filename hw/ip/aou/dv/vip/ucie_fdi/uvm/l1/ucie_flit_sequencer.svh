// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The mainband agent's sequencer: it gives ucie_flit_seq the FDI's gate, so
// each flit carries the link it was made for.
class ucie_flit_sequencer extends uvm_sequencer #(ucie_flit_item);
  `uvm_component_utils(ucie_flit_sequencer)

  ucie_fdi_gate gate;  // set by ucie_fdi_agent

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction
endclass
