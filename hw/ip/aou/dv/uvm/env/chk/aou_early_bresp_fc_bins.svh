// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins table of aou_early_bresp_chk's covergroup (aou_fc_macros.svh): how each
// remote error of a write answered early was first shown reported (MAS 3.7.3),
// once per error: by a rise of INT_EARLY_RESP_ERR that only its RP could
// cause, or by a read of its RP's WRITE_EARLY_RESPONSE with WRITE_RESP_ERR set.
// read_latest: a read that found the latest of two or more errors not cleared
// since captured (MAS 7.2.5: a further error overwrites the capture).
`define AOU_EARLY_BRESP_FC_PROOF(B) \
  `B``_BIN(pin, 0, 0) `B``_BIN(read, 1, 1) `B``_BIN(read_latest, 2, 2)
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
// aou_early_bresp_chk's cg_early_always, a write accepted with EARLY_BRESP_EN
// and EARLY_ALWAYS_EN set (MAS 3.7.1): a non-bufferable one answered before the
// remote die completed it, which the second bit alone causes, and an exclusive
// one answered only after the remote completion, which neither bit changes.
`define AOU_EARLY_BRESP_FC_ALWAYS(B) \
  `B``_BIN(nonbuf_early, 0, 0) `B``_BIN(excl_normal, 1, 1)
// aou_early_bresp_chk's cg_early_switch, at each APB write that changes an
// RP's EARLY_BRESP_EN (MAS 3.7.8): set or cleared with no write outstanding on
// the RP at its setup cycle, one, or several (writes whose AW came after
// software read WRITE_RESP_DONE = 1; outstanding: awaiting its B or its
// remote completion, which a write answered early still awaits), and,
// sampled a second time, with an AW accepted while the APB write is in
// progress. The DUT applies the new value only once no write awaits its
// remote completion and no AW is accepted.
`define AOU_EARLY_BRESP_FC_SWITCH(B) \
  `B``_BIN(set_idle, 0, 0) `B``_BIN(set_one, 1, 1) `B``_BIN(set_several, 2, 2) \
  `B``_BIN(set_aw, 3, 3) `B``_BIN(clear_idle, 4, 4) `B``_BIN(clear_one, 5, 5) \
  `B``_BIN(clear_several, 6, 6) `B``_BIN(clear_aw, 7, 7)
