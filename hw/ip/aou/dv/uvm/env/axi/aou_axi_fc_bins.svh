// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of aou_axi_monitor's covergroups (aou_fc_macros.svh), shared by
// the covergroups and the service.
`define AOU_AXI_FC_DIR(B) `B``_BIN(wr, 0, 0) `B``_BIN(rd, 1, 1)
`define AOU_AXI_FC_SIZE(B) `B``_VALS(size, 0, 7)
`define AOU_AXI_FC_LEN(B) \
  `B``_BIN(one, 0, 0) `B``_BIN(upto4, 1, 1) `B``_BIN(upto16, 2, 2) `B``_BIN(over16, 3, 3)
`define AOU_AXI_FC_ALIGN(B) `B``_BIN(aligned, 0, 0) `B``_BIN(unaligned, 1, 1)
// No burst coverpoint: the DUT supports INCR only (DECISIONS D5), and AXI-R19
// flags any other burst on its S port. A 1-byte transfer is never unaligned.
`define AOU_AXI_FC_X_TXN(B) \
  `B``_XIGN("*,size[0],*,unaligned")
// zero_cycle: the response in the first cycle after its request's last
// handshake (B after the later of AW and W, the first R beat after AR), the
// minimum legal latency; later: one or more idle cycles between.
`define AOU_AXI_FC_ZERO(B) `B``_BIN(later, 0, 0) `B``_BIN(zero_cycle, 1, 1)
// Which side of the DUT the port is: s_port, the bench is the manager (a DUT S
// port); m_port, the bench is the subordinate (a DUT M port).
`define AOU_AXI_FC_PORT(B) `B``_BIN(s_port, 0, 0) `B``_BIN(m_port, 1, 1)
// Writes (reads) outstanding at the port when a request is accepted, the new
// one included. none is no target: an AW always has a write outstanding, an AR
// a read, and the other direction may have none.
`define AOU_AXI_FC_OS(B) \
  `B``_IGN(none, 0, 0) `B``_BIN(os_1, 1, 1) `B``_BIN(os_2_3, 2, 3) `B``_BIN(os_4_up, 4, 1023)
// Requests of the same direction and ID still outstanding when a request is
// accepted: one or two_up means two or more of one ID are in flight together.
`define AOU_AXI_FC_SAME(B) `B``_BIN(none, 0, 0) `B``_BIN(one, 1, 1) `B``_BIN(two_up, 2, 1023)
// A completion (a B, a read's last R beat) for the oldest outstanding request
// of its direction (in_order), or ahead of an older one with another ID
// (passed): the port returned responses out of request order.
`define AOU_AXI_FC_ORDER(B) `B``_BIN(in_order, 0, 0) `B``_BIN(passed, 1, 1)
