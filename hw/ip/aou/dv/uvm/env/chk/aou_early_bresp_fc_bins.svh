// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins table of aou_early_bresp_chk's covergroup (aou_fc_macros.svh): how each
// remote error of a write answered early was first shown reported (MAS 3.7.3),
// once per error: by a rise of INT_EARLY_RESP_ERR that only its RP could
// cause, or by a read of its RP's WRITE_EARLY_RESPONSE with WRITE_RESP_ERR set.
`define AOU_EARLY_BRESP_FC_PROOF(B) `B``_BIN(pin, 0, 0) `B``_BIN(read, 1, 1)
// aou_early_bresp_chk's cg_early_order, once per pair of same-ID writes of
// mixed bufferability on an RP with early response on (MAS 3.7 "Mixed
// Ordering"), judged at the younger write: a non-bufferable write issued
// while the older write answered early had not yet completed at the remote
// die, its early B already given (buf_then_nonbuf_answered) or not yet
// (buf_then_nonbuf_waiting); a bufferable write whose early B was held behind
// an older non-bufferable write, whose B came after the younger write's WLAST
// (nonbuf_then_buf_held), and, sampled a second
// time for the same pair, one whose release FEAT-R34 judged against its own
// remote completion (nonbuf_then_buf_timed).
`define AOU_EARLY_BRESP_FC_ORDER(B) \
  `B``_BIN(buf_then_nonbuf_answered, 0, 0) `B``_BIN(buf_then_nonbuf_waiting, 1, 1) \
  `B``_BIN(nonbuf_then_buf_held, 2, 2) `B``_BIN(nonbuf_then_buf_timed, 3, 3)
