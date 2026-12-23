// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of aou_t1_dest_rp_lock_chk (aou_fc_macros.svh):
// env.cg_dest_rp_write and env.cg_dest_rp_blocked.
// cp_write, at each write that would change DEST_RP and whose outcome the
// checker knows: taken in DISABLED; taken in ACTIVATE, entered by the remote
// die's ActivateReq alone; ignored after an effective ACTIVATE_START, before
// ENABLED; ignored in ENABLED; ignored in DEACTIVATE; taken after software
// withdrew an ACTIVATE_START before its ActivateReq was queued.
`define AOU_T1_DRL_FC_WRITE(B) \
  `B``_BIN(taken_disabled, 0, 0) `B``_BIN(taken_activate, 1, 1) \
  `B``_BIN(ignored_started, 2, 2) `B``_BIN(ignored_enabled, 3, 3) \
  `B``_BIN(ignored_deactivate, 4, 4) `B``_BIN(taken_withdrawn, 5, 5)
// cp_blocked, an activation asked for with a duplicate DEST_RP value: by
// ACTIVATE_START in DISABLED, or by the remote die (the DUT enters ACTIVATE).
`define AOU_T1_DRL_FC_BLOCKED(B) \
  `B``_BIN(by_dut, 0, 0) `B``_BIN(by_remote, 1, 1)
