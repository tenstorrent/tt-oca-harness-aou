// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of aou_t1_xfer_cov (aou_fc_macros.svh).
`define AOU_XFER_FC_PATH(B) `B``_BIN(l2r, 0, 0) `B``_BIN(r2l, 1, 1)
`define AOU_XFER_FC_DIR(B) `B``_BIN(wr, 0, 0) `B``_BIN(rd, 1, 1)
`define AOU_XFER_FC_QOS(B) `B``_VALS(qos, 0, 15)
`define AOU_XFER_FC_PROT(B) `B``_VALS(prot, 0, 7)
// AXI4 A4.4 Table A4-5: the AxCACHE encodings that are not reserved.
`define AOU_XFER_FC_CACHE(B) \
  `B``_VALS(dev, 0, 1) `B``_VALS(normal_nc, 2, 3) `B``_VALS(wt_ra, 6, 7) \
  `B``_VALS(wt_wa, 10, 11) `B``_VALS(wt_rwa, 14, 15)
`define AOU_XFER_FC_EXRESP(B) `B``_BIN(okay, 0, 0) `B``_BIN(exokay, 1, 1)
// Channel orderings (aou_t1_xfer_cov::ev_e). w_taken_before_aw is legal AXI
// (A3.3.1: a subordinate may take W before its AW), but this DUT holds WREADY
// until the burst's AW is accepted, whether or not early response is on (MAS
// 3.7.5): tagged rtl-limit, so it stays recorded and reported apart; a hit
// shows the RTL changed.
`define AOU_XFER_FC_EVENT(B) \
  `B``_BIN(w_before_aw, 0, 0) `B``_BIN(w_taken_before_aw, 1, 1) `B``_BIN(m_r_interleave, 2, 2) \
  `B``_BIN(rdata_msg_interleave, 3, 3) `B``_BIN(s_r_interleave, 4, 4)
`define AOU_XFER_FC_EVENT_TAG(B) `B``_TAG("w_taken_before_aw", "rtl-limit")
// An M-port read burst another ID's beats interrupt (aou_t1_xfer_cov::ilv_cg),
// by what the DUT made of its request: left as it was, promoted to the port
// width by the aggregator, or cut into port-wide beats by the downsizer; and
// whether the splitter made one burst of the request or several.
`define AOU_XFER_FC_ILV_CONV(B) \
  `B``_BIN(as_is, 0, 0) `B``_BIN(promoted, 1, 1) `B``_BIN(downsized, 2, 2)
`define AOU_XFER_FC_ILV_SUBS(B) `B``_BIN(one, 0, 0) `B``_BIN(several, 1, 1)
// Write-data progress on every S and M port (aou_t1_xfer_cov::wprog_cg).
// Port kind; on an M port the RP's aggregator (off/on) and split length
// (MAX_AWBURSTLEN + 1: under 16 beats, 16, over 16), from the register mirror;
// na on an S port.
`define AOU_XFER_FC_PORT(B) `B``_BIN(s, 0, 0) `B``_BIN(m, 1, 1)
`define AOU_XFER_FC_AGG(B) `B``_BIN(off, 0, 0) `B``_BIN(on, 1, 1) `B``_IGN(na, 2, 2)
`define AOU_XFER_FC_SPLITLEN(B) \
  `B``_BIN(short, 0, 0) `B``_BIN(b16, 1, 1) `B``_BIN(long, 2, 2) `B``_IGN(na, 3, 3)
// Cycles from the later of a burst's AW handshake and the end of the W burst
// before it to its first WVALID: how long its W waited once the W channel was
// its own (w_first: WVALID was up before the AW handshake).
`define AOU_XFER_FC_AW2W(B) \
  `B``_BIN(w_first, 0, 0) `B``_BIN(d0, 1, 1) `B``_BIN(d1, 2, 2) `B``_BIN(d2_3, 3, 3) \
  `B``_BIN(d4_15, 4, 4) `B``_BIN(d16_63, 5, 5) `B``_BIN(d64_up, 6, 6) `B``_IGN(na, 7, 7)
// The longest run of WVALID low inside a multi-beat burst, between its first
// and its last handshake (the writer's gaps, not the reader's backpressure).
`define AOU_XFER_FC_GAP(B) \
  `B``_BIN(none, 0, 0) `B``_BIN(g1, 1, 1) `B``_BIN(g2_3, 2, 2) `B``_BIN(g4_15, 3, 3) \
  `B``_BIN(g16_up, 4, 4) `B``_IGN(na, 5, 5)
// W bursts still open (AW accepted, WLAST not yet) when an AW is accepted.
`define AOU_XFER_FC_OPEN(B) \
  `B``_BIN(none, 0, 0) `B``_BIN(one, 1, 1) `B``_BIN(two, 2, 2) `B``_BIN(three_up, 3, 3) \
  `B``_IGN(na, 4, 4)
// Two or more W bursts open at an AW are legal on both sides, and this DUT
// produces neither, so those cells are tagged rtl-limit (reported apart; a hit
// shows the RTL changed):
// - M port: AXI4 A3.3 defines no relationship between AW and W beyond the
//   handshake dependencies, and A5.3 lets a manager issue further addresses
//   while earlier write data is outstanding, as long as the data follows
//   address order. The DUT's M port never issues an AW with two W bursts open.
// - S port: AXI4 A3.3.1 lets a subordinate wait for WVALID, or anything else,
//   before it asserts AWREADY. The DUT holds AWREADY until the earlier burst's
//   W arrives, so a third open burst never forms even when the bench's
//   managers run AWs ahead of their W (aou_axi_timing aw_ahead).
`define AOU_XFER_FC_OPEN_TAG(B) `B``_TAG("three_up", "rtl-limit")
`define AOU_XFER_FC_X_OPEN_TAG(B) \
  `B``_TAG("m,two|three_up", "rtl-limit") `B``_TAG("s,three_up", "rtl-limit")
`define AOU_XFER_FC_X_M_OPEN_TAG(B) `B``_TAG("*,*,two|three_up", "rtl-limit")
// What became of an M-port write burst on its RP (aou_t1_mshape_chk's
// verdict at its AW): aggregator off, a narrow burst the aggregator merged to
// the bus width, or a burst it passed through unchanged (one beat, already
// the bus width, not modifiable or exclusive); na on an S port or when the
// burst could not be matched.
`define AOU_XFER_FC_MBURST(B) \
  `B``_BIN(off, 0, 0) `B``_BIN(agg, 1, 1) `B``_BIN(pass, 2, 2) `B``_IGN(na, 3, 3)
// The aggregator issues a merged burst's AW as soon as it is accepted and each
// merged beat as soon as it is assembled (MAS, Write Aggregation), so a merged
// burst's W may come late or with gaps: those cells are ordinary ones.
// With the aggregator off, or for a burst it passes through unchanged, a first
// WVALID later than the AW handshake is legal (AXI4 A3.3 defines no
// relationship between AW and W beyond the handshake dependencies), but this
// RTL never produces one at the M port: a passed-through burst takes the same
// AW and W path as with the aggregator off, where the aggregator takes the
// first W beat in the cycle of the AW handshake and the stage upstream raises
// AWVALID only once that beat is there (below). Those
// cells are tagged rtl-limit: reported apart, and a hit shows the RTL changed.
// Background: MAS 8.1 (PPA appendix, Performance) says AOU_AXI_WLAST_GEN
// asserts AWVALID "only once the first W beat is available", but that stage
// sits upstream of the width adapters, so it is no guarantee at the M port.
`define AOU_XFER_FC_X_M_AW2W_TAG(B) \
  `B``_TAG("off|pass,*,d1|d2_3|d4_15|d16_63|d64_up", "rtl-limit")
// Width pairing (aou_t1_xfer_cov::width_cg): an AXI data width in bytes, the
// requester's AxSIZE, and whether it is its full bus width.
`define AOU_XFER_FC_WIDTH(B) `B``_BIN(w256, 32, 32) `B``_BIN(w512, 64, 64) `B``_BIN(w1024, 128, 128)
`define AOU_XFER_FC_SIZE(B) \
  `B``_BIN(sub256, 0, 4) `B``_BIN(s256, 5, 5) `B``_BIN(s512, 6, 6) `B``_BIN(s1024, 7, 7)
`define AOU_XFER_FC_REQ(B) `B``_BIN(native, 0, 0) `B``_BIN(narrower, 1, 1)
// An M-port write burst of one beat or of several (aou_t1_xfer_cov::mwr_cg).
`define AOU_XFER_FC_BEATS(B) `B``_BIN(single, 0, 0) `B``_BIN(multi, 1, 1)
// A request is never wider than its requester's bus: the DUT's RP on l2r, the
// remote die's on r2l. Cells: path, direction, DUT width, remote width, size.
`define AOU_XFER_FC_X_SIZE(B) \
  `B``_XIGN("l2r,*,w256,*,s512|s1024") `B``_XIGN("l2r,*,w512,*,s1024") \
  `B``_XIGN("r2l,*,*,w256,s512|s1024") `B``_XIGN("r2l,*,*,w512,s1024")
// The remote splitter's maximum burst length (beats) and whether a request was
// split. A burst has at most 256 beats (AXI4 A3.4.1), so a maximum of 256 never
// splits; one of more than 128 beats has beats of 16 bytes or less, to stay
// within 4 KB, and splits at 128.
`define AOU_XFER_FC_MAX_BURST(B) \
  `B``_BIN(b1, 1, 1) `B``_BIN(b2, 2, 2) `B``_BIN(b4, 4, 4) `B``_BIN(b8, 8, 8) \
  `B``_BIN(b16, 16, 16) `B``_BIN(b32, 32, 32) `B``_BIN(b64, 64, 64) \
  `B``_BIN(b128, 128, 128) `B``_BIN(b256, 256, 256)
`define AOU_XFER_FC_SPLIT(B) `B``_BIN(whole, 0, 0) `B``_BIN(split, 1, 1)
`define AOU_XFER_FC_X_SPLIT(B) `B``_XIGN("b256,split")
// The length of the WriteData the DUT sends for a write whose beats are
// narrower than its port (aou_t1_xfer_cov::wdlen_cg): the port's width, the
// beat's AWSIZE, and the message against the port. Only a 512- or 1024-bit
// port with a beat of at most half its width has a choice: a WriteData is 256
// bits at least. AoU v0.8 fixes the length of a ReadData (Messages chapter,
// "Transaction Rules") and leaves a WriteData's to the sender, so a message of
// max(AWSIZE, 256 bits) is legal too. This RTL never sends it: each W beat goes
// as a WriteData of its source port's width (MAS "Asymmetric RP Mapping",
// "Data width"), so "shorter" is tagged rtl-limit; a hit shows the RTL changed,
// and scripts/perf_model.py (dut_sender) then models the wrong sender.
`define AOU_XFER_FC_WIDE_PORT(B) `B``_BIN(w512, 64, 64) `B``_BIN(w1024, 128, 128)
`define AOU_XFER_FC_NARROW_BEAT(B) \
  `B``_BIN(sub256, 0, 4) `B``_BIN(s256, 5, 5) `B``_BIN(s512, 6, 6)
`define AOU_XFER_FC_WDLEN(B) `B``_BIN(port_width, 0, 0) `B``_BIN(shorter, 1, 1)
`define AOU_XFER_FC_WDLEN_LIMIT(B) `B``_TAG("shorter", "rtl-limit")
// A 64-byte beat is the full width of a 512-bit port.
`define AOU_XFER_FC_X_WDLEN(B) `B``_XIGN("w512,s512,*") `B``_TAG("*,*,shorter", "rtl-limit")
// The WriteData the remote die sends for a write (aou_t1_xfer_cov::rwlen_cg):
// the write's AWSIZE, the size of its WriteReq on the wire (its own, or raised
// to the remote die's bus width) and the length of its WriteData. The shortest
// WriteData is 256 bits, and its DLENGTH says how long it is (AoU v0.8 5.4); no
// rule ties it to the WriteReq's size, so any that holds a beat is a legal
// input. A modifiable write may be raised (AXI4 A4.3).
`define AOU_XFER_FC_RAISED(B) `B``_BIN(kept, 0, 0) `B``_BIN(raised, 1, 1)
`define AOU_XFER_FC_X_RWLEN(B) \
  `B``_XIGN("s512,w256,*") `B``_XIGN("s1024,w256|w512,*") `B``_XIGN("s1024,*,raised") \
  `B``_XIGN("s256,w256,raised") `B``_XIGN("s512,w512,raised")
// Whether the USER of a multi-beat transaction's W or R beats changes from beat
// to beat (aou_t1_xfer_cov::user_cg): the case that tells which beat's USER a
// message or a merged beat carries.
`define AOU_XFER_FC_USER(B) `B``_BIN(same, 0, 0) `B``_BIN(changes, 1, 1)
// Small requests (AxSIZE 0..4, 1 to 16 bytes). 4- and 8-byte register accesses
// are the usual ones; 1-, 2- and 16-byte ones are rare by design
// (+small_size_wt), so their bins carry the tag "rare" instead of reading as
// ordinary holes.
`define AOU_XFER_FC_SMALL(B) \
  `B``_BIN(b1, 0, 0) `B``_BIN(b2, 1, 1) `B``_BIN(b4, 2, 2) `B``_BIN(b8, 3, 3) `B``_BIN(b16, 4, 4)
`define AOU_XFER_FC_SMALL_RARE(B) `B``_TAG("b1|b2|b16", "rare")
`define AOU_XFER_FC_X_SMALL_RARE(B) `B``_TAG("*,*,b1|b2|b16", "rare")
