// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of aou_t1_stim_ctl (aou_fc_macros.svh).
// cg_stim_draw, once per test: the stimulus profile and what its knob groups
// drew, after the test's own settings: the local agents' AXI timing profile,
// pl_trdy (ideal ALWAYS, the common HOLES, the odd RANDOM or BURSTY),
// stand-alone FDI stalls, a BREADY/RREADY fill hold on any port, WriteResp
// batches, and the kind of remote die. The profile crosses show that default
// lands mostly on the common case and still reaches every odd one; the ideal
// profile only ever draws the ideal case, so its odd cells are no target.
`define AOU_T1_STIM_FC_PROFILE(B) `B``_BIN(perf, 0, 0) `B``_BIN(dflt, 1, 1) `B``_BIN(stress, 2, 2)
`define AOU_T1_STIM_FC_TIMING(B) \
  `B``_BIN(zero, 0, 0) `B``_BIN(random, 1, 1) `B``_BIN(stall, 2, 2) `B``_BIN(slow_sub, 3, 3) \
  `B``_BIN(slow_mgr, 4, 4)
`define AOU_T1_STIM_FC_TRDY(B) `B``_BIN(ideal, 0, 0) `B``_BIN(holes, 1, 1) `B``_BIN(odd, 2, 2)
`define AOU_T1_STIM_FC_OFFON(B) `B``_BIN(off, 0, 0) `B``_BIN(on, 1, 1)
`define AOU_T1_STIM_FC_REMOTE(B) \
  `B``_BIN(matched, 0, 0) `B``_BIN(width, 1, 1) `B``_BIN(fewer, 2, 2) `B``_BIN(more, 3, 3) \
  `B``_BIN(mixed, 4, 4)
`define AOU_T1_STIM_FC_X_TIMING(B) `B``_XIGN("perf,random|stall|slow_sub|slow_mgr")
// Only perf draws the ideal pl_trdy, and nothing else.
`define AOU_T1_STIM_FC_X_TRDY(B) `B``_XIGN("perf,holes|odd") `B``_XIGN("dflt|stress,ideal")
`define AOU_T1_STIM_FC_X_REMOTE(B) `B``_XIGN("perf,width|fewer|more|mixed")
// cg_stim_phase, once per stress phase (aou_t1_stim_ctl): its kind (calm: full
// rate everywhere; base: as drawn; heavy: backpressure), the pressure point of
// a heavy phase (the local AXI ports, the remote die's responses, the DUT's TX
// on the FDI, the DUT's RX on the FDI, or all at once), and the kind of the
// phase before it (first: the phase the test starts in), so every transition
// is seen.
`define AOU_T1_STIM_FC_KIND(B) `B``_BIN(calm, 0, 0) `B``_BIN(base, 1, 1) `B``_BIN(heavy, 2, 2)
`define AOU_T1_STIM_FC_PREV(B) \
  `B``_BIN(calm, 0, 0) `B``_BIN(base, 1, 1) `B``_BIN(heavy, 2, 2) `B``_BIN(first, 3, 3)
`define AOU_T1_STIM_FC_POINT(B) \
  `B``_BIN(axi, 0, 0) `B``_BIN(remote, 1, 1) `B``_BIN(fdi_tx, 2, 2) `B``_BIN(fdi_rx, 3, 3) \
  `B``_BIN(all, 4, 4) `B``_IGN(none, 5, 5)
