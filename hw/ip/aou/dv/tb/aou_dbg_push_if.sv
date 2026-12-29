// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// White-box tap of each RP's response error debug FIFO for aou_t1_dbg_fifo_chk
// (config_db key "dbg_push"), sampled on the core clock. It feeds coverage
// only, never a check: the DUT's ports do not show whether a B and an R error
// enter the FIFO in the same cycle, which MAS 7.2.4 describes. Entries of RPs
// the build lacks are 0.
interface aou_dbg_push_if (input logic clk);
  logic [3:0]      b_err;  // a B error is pushed this cycle
  logic [3:0]      r_err;  // an R error is pushed this cycle
  logic [3:0][2:0] used;   // entries held before the push (0 to 4)

  clocking mon_cb @(posedge clk);
    input b_err, r_err, used;
  endclocking
endinterface
