// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins table of aou_t1_lp_cfg_chk (aou_fc_macros.svh). cg_lp_switch, at each
// activation after the first since the last core reset: the TX low-power
// setting in effect (AOU_CON0.TX_LP_MODE and TX_LP_MODE_THRESHOLD) against the
// previous activation's. same; low-power mode turned off (mode 1 to 0); turned
// on (0 to 1); the heartbeat threshold changed with low-power mode on in both.
// A threshold changed while low-power mode stays off counts as the same: the
// DUT then sends flits whatever the threshold.
`define AOU_T1_LP_FC_SWITCH(B) \
  `B``_BIN(same, 0, 0) `B``_BIN(on_to_off, 1, 1) `B``_BIN(off_to_on, 2, 2) \
  `B``_BIN(thr_changed, 3, 3)
// cg_lp_thr, at each idle-flit judgement of the low-power test (FEAT-R08): the
// setting judged. Low-power mode off; threshold 0 (no heartbeat); a threshold
// T shorter than one flit time (1 <= T < the flit's FDI cycles, which needs an
// FDI narrower than a flit); T from one flit time to 254; the largest, 255.
`define AOU_T1_LP_FC_THR(B) \
  `B``_BIN(off, 0, 0) `B``_BIN(gated, 1, 1) `B``_BIN(below_flit, 2, 2) \
  `B``_BIN(mid, 3, 3) `B``_BIN(max, 4, 4)
