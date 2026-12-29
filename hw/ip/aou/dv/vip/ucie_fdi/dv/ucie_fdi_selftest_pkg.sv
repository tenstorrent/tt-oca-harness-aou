// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
//
// Self-test of the UCIe FDI model: the model's Adapter side against a
// loopback Protocol Layer stub, with an end-to-end scoreboard.

package ucie_fdi_selftest_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import ucie_fdi_pkg::*;
  import ucie_lsm_pkg::*;

  // A test sets this to hold the domain (both FDIs) in reset; the top follows it
  // on the next falling clock edge, so the reset comes straight after the clock
  // in which the test decided on it.
  bit domain_reset;

  // The legal corner cases asked of the top (+wake_comb, +clk_comb) that it has
  // yet to make; a test that ends with one left fails.
  int unsigned corners_due;

  `include "ucie_pl_stub.svh"
  `include "ucie_fdi_selftest_env.svh"
  `include "ucie_fdi_selftest_tests.svh"
endpackage
