// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The write-transaction watchdog's and the SFR's APB port's observation points
// for aou_t1_wdt_chk, aou_t1_irq_chk and aou_t1_tr_done_chk (config_db key
// "wdt"), sampled on the core clock. tb_top assigns them:
//   aw_hs[r], aw_wait[r], bvalid[r], bready[r]: RP r's S-port pins: an AW
//     handshake, an AW that waits (AWVALID without AWREADY), BVALID and BREADY;
//     0 for RPs the build does not have.
//   b_hs[r], en, thr, mask, status[r]: inside the DUT, for coverage only
//     (env.cg_wdt): the B handshake on the remote die's side of RP r's
//     early-response controller, the SFR's WDT_EN outputs, WDT_THRESHOLD,
//     INT_EARLY_WDT_MASK and WRITE_EARLY_RESPONSE_RPr.WDT_TRANS_TIMEOUT_ERR.
//   p*: the SFR's APB port on the core clock (behind the asynchronous bridge),
//     so a W1C or a read is seen in the cycle the SFR acts on it.
//   core_rst_n: the core reset (I_RESETN and AOU_SW_RESET); rst_n: I_RESETN.
//   ints: every interrupt output, in aou_t1_status::sample() order, for
//     aou_t1_irq_chk, which judges them against the reads and writes on the same
//     APB port in the same cycle.
interface aou_wdt_if (input logic clk);
  logic        core_rst_n;
  logic        rst_n;
  logic [3:0]  aw_hs;
  logic [3:0]  bvalid;
  logic [3:0]  bready;
  logic [3:0]  b_hs;
  logic [3:0]  aw_wait;
  logic [3:0]  en;
  logic [31:0] thr;
  logic        mask;
  logic [3:0]  status;
  logic [7:0]  ints;
  logic        psel;
  logic        penable;
  logic        pwrite;
  logic        pready;
  logic [15:0] paddr;
  logic [31:0] pwdata;
  logic [31:0] prdata;

  clocking mon_cb @(posedge clk);
    input core_rst_n, rst_n, aw_hs, bvalid, bready, b_hs, aw_wait, en, thr, mask, status, ints,
          psel, penable, pwrite, pready, paddr, pwdata, prdata;
  endclocking
endinterface
