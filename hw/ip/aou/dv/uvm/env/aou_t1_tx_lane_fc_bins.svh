// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of aou_t1_tx_lane_cov (aou_fc_macros.svh).
// cg_tx_lane, one sample per cycle in which the DUT's TX core takes a message
// into its flit buffer: how many messages of each class, from different RPs, it takes
// in that cycle (a class with none isn't counted for it). MAS 3.2: one per
// class, except on a 128- or 256-byte FDI with several RPs, where WriteData
// and ReadData get as many as it takes for the narrowest RPs to fill an FDI
// cycle (on the bench's builds two or three on a 128-byte FDI, two to four on
// a 256-byte one) and
// WriteReq, ReadReq and WriteResp two.
// AoU v0.8 4.3 packs messages back to back whatever their class or RP, so a
// transmitter may send more of a class per cycle than this RTL builds: three
// or more requests or responses. That bin is tagged rtl-limit; a hit shows
// the RTL changed.
`define AOU_T1_LANE_FC_DATA(B) \
  `B``_IGN(none, 0, 0) `B``_BIN(one, 1, 1) `B``_BIN(two, 2, 2) `B``_BIN(three, 3, 3) \
  `B``_BIN(four, 4, 4)
`define AOU_T1_LANE_FC_SMALL(B) \
  `B``_IGN(none, 0, 0) `B``_BIN(one, 1, 1) `B``_BIN(two, 2, 2) `B``_BIN(more, 3, 4) \
  `B``_TAG("more", "rtl-limit")
// 1024-bit ReadData among the ReadData of the cycle (cycles with none aren't
// counted). On a 128-byte FDI the ReadData of one cycle share the TX flit buffer
// with everything else entering in it, so there this RTL keeps them within a
// granule budget that two 1024-bit ReadData fit and three do not. On a
// 256-byte FDI the flit buffer room is checked for requests and WriteData apart from
// responses and ReadData (MAS 3.2), there is no such budget, and a build with
// four ReadData slots can take three or four 1024-bit ReadData in a cycle
// when the remote requesters are 1024 bits wide.
`define AOU_T1_LANE_FC_R1024(B) \
  `B``_IGN(none, 0, 0) `B``_BIN(one, 1, 1) `B``_BIN(two, 2, 2) `B``_BIN(three, 3, 4)
// Classes with two or more messages in the cycle.
`define AOU_T1_LANE_FC_MULTI(B) \
  `B``_BIN(none, 0, 0) `B``_BIN(one, 1, 1) `B``_BIN(two, 2, 2) `B``_BIN(more, 3, 5)
// cg_tx_lane_qos, one sample per WriteReq or ReadReq the request arbiter
// grants: the arbitration scheme, whether a second request went beside the
// granted one, and what else was waiting at the arbiter. Under Port QoS and
// AXI QoS the second request may only come from an RP at the granted RP's QoS
// level (MAS 3.2), so the rule decides something when a lower level waits:
//   alone   no other RP has a request
//   same    other RPs wait, all at the granted RP's level
//   lower   other RPs wait, all at a lower level (no second request may go)
//   mixed   RPs wait at the granted RP's level and below it
// Round-robin has no levels: every other RP counts as the same level.
`define AOU_T1_LANE_FC_DIR(B) `B``_BIN(wr, 0, 0) `B``_BIN(rd, 1, 1)
`define AOU_T1_LANE_FC_MODE(B) `B``_BIN(rr, 0, 0) `B``_BIN(port_qos, 1, 1) `B``_BIN(axi_qos, 2, 2)
`define AOU_T1_LANE_FC_SECOND(B) `B``_BIN(single, 0, 0) `B``_BIN(second, 1, 1)
`define AOU_T1_LANE_FC_WAIT(B) \
  `B``_BIN(alone, 0, 0) `B``_BIN(same, 1, 1) `B``_BIN(lower, 2, 2) `B``_BIN(mixed, 3, 3)
// A second request needs another RP waiting. Under Round-Robin and Port QoS a
// ReadReq waiting at the granted RP's level always goes as the second one: the
// second ReadReq is taken whatever waits in the flit buffer (MAS 3.2) and the
// lanes in use have different destination RPs (MAS 3.10.1), so on a build
// with a second request slot a granted ReadReq is single only when no RP of
// its level waits. Under AXI QoS the second slot also stays empty when the
// granted RP's next request is of a higher level (MAS 3.2), so a single
// ReadReq beside a waiting RP of its level is a target there. A second
// WriteReq also needs room for its first
// WriteData, so every combination is a target there. A second request that
// goes while only lower levels wait would break the rule above; the QoS order
// check of aou_qos_order_test judges the order on the FDI, so here it is
// only marked.
`define AOU_T1_LANE_FC_X_QOS(B) \
  `B``_XIGN("*,*,second,alone") \
  `B``_XIGN("*,rr,*,lower|mixed") \
  `B``_XIGN("rd,rr|port_qos,single,same|mixed") \
  `B``_XILL("*,port_qos|axi_qos,second,lower", "")
// cg_tx_w_pass, one sample per WriteData wider than 256 bits that the TX core
// takes ahead of an open 256-bit burst of another RP that had a beat to send
// and was next by age. Which write's data goes first on the W path the RPs
// share is the DUT's choice: WriteData of different RPs may interleave, as AoU
// allows between resource planes, and each RP's own data stays in order. MAS 3.2:
// under Round-Robin, a build whose widest FDI is 64 bytes or narrower and that has a
// 256-bit RP beside a wider one does this while few messages wait in its
// flit buffer, so those builds own the bins; every other build sends open bursts
// oldest first.
//   open_burst  the wider beat belongs to a younger open burst
//   new_write   it is the first beat of a new write, taken with its WriteReq
// Under Port QoS and AXI QoS write data follows the granted requests on every
// build (MAS 3.2.1), so a sample there would contradict the MAS: it is marked,
// as a coverage record only.
`define AOU_T1_LANE_FC_W_PASS(B) \
  `B``_BIN(open_burst, 1, 1) `B``_BIN(new_write, 2, 2) `B``_ILL(qos, 3, 3, "")
