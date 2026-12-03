// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins tables of aou_t1_mshape_chk (aou_fc_macros.svh): env.cg_split, once per
// remote request the DUT's M port carried out, as the DUT's splitter and
// aggregator shaped it.
`define AOU_T1_MSHAPE_FC_DIR(B) `B``_BIN(wr, 0, 0) `B``_BIN(rd, 1, 1)
// The RP's split length (MAX_AxBURSTLEN + 1 beats).
`define AOU_T1_MSHAPE_FC_LIMIT(B) \
  `B``_BIN(b1, 1, 1) `B``_BIN(b2, 2, 2) `B``_BIN(b4, 4, 4) `B``_BIN(b8, 8, 8) \
  `B``_BIN(b16, 16, 16) `B``_BIN(b32, 32, 32) `B``_BIN(b64, 64, 64) \
  `B``_BIN(b128, 128, 128) `B``_BIN(b256, 256, 256)
// M-port bursts the request became.
`define AOU_T1_MSHAPE_FC_SUBS(B) \
  `B``_BIN(one, 1, 1) `B``_BIN(two, 2, 2) `B``_BIN(few, 3, 4) `B``_BIN(many, 5, 16) \
  `B``_BIN(lots, 17, 256)
// The request's start address: aligned to its beat size or not.
`define AOU_T1_MSHAPE_FC_START(B) `B``_BIN(aligned, 0, 0) `B``_BIN(unaligned, 1, 1)
// What the aggregator did: off on the RP; a narrow multi-beat burst promoted to
// the bus width; with it on, passed unchanged because one beat, already the bus
// width, or a write that is not modifiable or is exclusive (MAS 3.8.2).
`define AOU_T1_MSHAPE_FC_AGG(B) \
  `B``_BIN(off, 0, 0) `B``_BIN(promoted, 1, 1) `B``_BIN(single, 2, 2) `B``_BIN(full, 3, 3) \
  `B``_BIN(attr, 4, 4)
// A request of at most 256 beats is cut into at most 256 / limit bursts, and
// reads are always eligible for the aggregator (MAS 3.8.3).
`define AOU_T1_MSHAPE_FC_X_SPLIT(B) \
  `B``_XIGN("*,b256,two|few|many|lots") `B``_XIGN("*,b128,few|many|lots") \
  `B``_XIGN("*,b64,many|lots") `B``_XIGN("*,b32|b16,lots")
`define AOU_T1_MSHAPE_FC_X_AGG(B) `B``_XIGN("rd,attr")
// A request the aggregator passes because it is one beat stays one burst: a
// single beat is never split.
`define AOU_T1_MSHAPE_FC_X_AGG_SUBS(B) \
  `B``_XIGN("rd,attr,*") `B``_XIGN("*,single,two|few|many|lots")
