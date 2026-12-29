// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of aou_fdi_cov's covergroups (aou_fc_macros.svh), shared by the
// covergroups and the service. The top bin of each clamped value is "that
// many or more".
`define AOU_FDI_FC_WIDTH(B) \
  `B``_BIN(b32, 32, 32) `B``_BIN(b64, 64, 64) `B``_BIN(b128, 128, 128) `B``_BIN(b256, 256, 256)
`define AOU_FDI_FC_STALL(B) \
  `B``_BIN(none, 0, 0) `B``_BIN(one, 1, 1) `B``_BIN(few, 2, 4) `B``_BIN(many, 5, 5)
`define AOU_FDI_FC_GAP(B) `B``_BIN(b2b, 0, 0) `B``_BIN(short_gap, 1, 3) `B``_BIN(long_gap, 4, 4)
// Flits in a row with no idle cycle before or inside any of them, up to this
// one: continuous transmission (tx) or reception (rx).
`define AOU_FDI_FC_RUN(B) `B``_BIN(broken, 0, 1) `B``_BIN(r2_7, 2, 7) `B``_BIN(r8_up, 8, 8)
// What a cancel took back: the first or second 128 B half, or on a 256 B FDI,
// where the flit is one transfer, the whole flit (the UCIe model reports 2).
`define AOU_FDI_FC_HALF(B) `B``_BIN(h0, 0, 0) `B``_BIN(h1, 1, 1) `B``_BIN(flit, 2, 2)
`define AOU_FDI_FC_CANCEL_KIND(B) `B``_BIN(idle, 0, 0) `B``_BIN(with_valid, 1, 1)
`define AOU_FDI_FC_REPEAT(B) `B``_BIN(first, 1, 1) `B``_BIN(second, 2, 2) `B``_BIN(more, 3, 3)
`define AOU_FDI_FC_LAT(B) \
  `B``_BIN(l2, 2, 2) `B``_BIN(l3, 3, 3) `B``_BIN(l4_6, 4, 6) `B``_BIN(l7_up, 7, 7)
// lp_stallack can't be held for only one cycle: it may not fall while
// pl_stallreq is high (FDI-R09), and pl_stallreq may fall only after it has
// seen lp_stallack high (FDI-R08), so the acknowledge lasts at least 2 cycles.
// These bounds assume a complete handshake without abandonment or reset.
`define AOU_FDI_FC_HOLD(B) `B``_IGN(h1, 1, 1) `B``_BIN(h2_4, 2, 4) `B``_BIN(h5_up, 5, 5)
`define AOU_FDI_FC_WHERE(B) `B``_BIN(boundary, 0, 0) `B``_BIN(mid_flit, 1, 1)
`define AOU_FDI_FC_TRDY_AT_REQ(B) `B``_BIN(trdy_high, 0, 0) `B``_BIN(trdy_low, 1, 1)
// TX low-power mode when the handshake ended: the DUT then sends only flits that
// carry messages (and the heartbeat), so a stall can meet an idle transmitter.
`define AOU_FDI_FC_LP(B) `B``_BIN(lp_off, 0, 0) `B``_BIN(lp_on, 1, 1)
// Stall-handshake crosses that are no target. The monitor records pl_trdy low
// at the request only for a request inside a flit (the UCIe r3.0 §10.3.2 corner
// it is there for), so a flit-boundary request is always trdy_high. The
// acknowledge latency is the DUT's choice: it answers a request at a flit
// boundary in 2 cycles and one inside a flit in 3 or more (it can't
// acknowledge inside a flit, FDI-R13), so the other latencies can't be reached
// by stimulus. These bounds assume a complete handshake without abandonment or
// reset.
`define AOU_FDI_FC_X_WHERE_LAT(B) \
  `B``_XIGN("boundary,l3|l4_6|l7_up") \
  `B``_XIGN("mid_flit,l2")
`define AOU_FDI_FC_X_WHERE_TRDY(B) `B``_XIGN("boundary,trdy_low")
`define AOU_FDI_FC_TX_STALLED(B) `B``_BIN(tx_running, 0, 0) `B``_BIN(tx_stalled, 1, 1)
`define AOU_FDI_FC_ABANDON(B) `B``_BIN(tx_flit, 0, 0) `B``_BIN(rx_flit, 1, 1)
// An RX NOP flit the Adapter forwarded: presented whole without pl_flit_cancel,
// which the DUT must discard itself, or a first half (or the transfer) of NOPs
// cancelled (UCIe r3.0 Table 3-5, Table 10-3 pl_flit_cancel).
`define AOU_FDI_FC_NOP(B) `B``_BIN(uncancelled, 0, 0) `B``_BIN(cancelled, 1, 1)
// Protocol ID of an RX flit that carries messages: any value but 00b, a NOP
// (UCIe r3.0 Table 3-5).
`define AOU_FDI_FC_PID(B) `B``_BIN(pid01, 1, 1) `B``_BIN(pid10, 2, 2) `B``_BIN(pid11, 3, 3)
