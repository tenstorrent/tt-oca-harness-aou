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
// width, or a request that is not modifiable or is exclusive (MAS 3.8.2, 3.8.3).
`define AOU_T1_MSHAPE_FC_AGG(B) \
  `B``_BIN(off, 0, 0) `B``_BIN(promoted, 1, 1) `B``_BIN(single, 2, 2) `B``_BIN(full, 3, 3) \
  `B``_BIN(attr, 4, 4)
// A promoted request's beat bytes on an RP of each width: every size below the
// RP's (RP width code x 8 + AxSIZE; the width codes 0, 1, 2 are 256, 512 and
// 1024 bits).
`define AOU_T1_MSHAPE_FC_PROM(B) \
  `B``_BIN(w256_b1, 0, 0) `B``_BIN(w256_b2, 1, 1) `B``_BIN(w256_b4, 2, 2) \
  `B``_BIN(w256_b8, 3, 3) `B``_BIN(w256_b16, 4, 4) \
  `B``_BIN(w512_b1, 8, 8) `B``_BIN(w512_b2, 9, 9) `B``_BIN(w512_b4, 10, 10) \
  `B``_BIN(w512_b8, 11, 11) `B``_BIN(w512_b16, 12, 12) `B``_BIN(w512_b32, 13, 13) \
  `B``_BIN(w1024_b1, 16, 16) `B``_BIN(w1024_b2, 17, 17) `B``_BIN(w1024_b4, 18, 18) \
  `B``_BIN(w1024_b8, 19, 19) `B``_BIN(w1024_b16, 20, 20) `B``_BIN(w1024_b32, 21, 21) \
  `B``_BIN(w1024_b64, 22, 22)
// Whether the downsizer cut the request's beats into RP-wide beats before the
// splitter counted them (MAS 3.6.1, 3.6.2): not cut (same); cut, and the
// remote length alone fits the split length (down: with two or more bursts,
// the width conversion is what made it split, plan 15.17); cut, and the
// remote length alone would already split (down_long).
`define AOU_T1_MSHAPE_FC_DOWN(B) \
  `B``_BIN(same, 0, 0) `B``_BIN(down, 1, 1) `B``_BIN(down_long, 2, 2)
// A downsized read, by the RP-wide beats of its first remote beat the M port
// fetches: from the one that holds the start address to the last (ratio code x
// 8 + beats; the codes 1 and 2 are a remote beat of 2 and 4 RP-wide beats). With
// one, the first ReadData is built from a single R beat.
`define AOU_T1_MSHAPE_FC_FIRST(B) \
  `B``_BIN(half_1, 9, 9) `B``_BIN(half_2, 10, 10) \
  `B``_BIN(quarter_1, 17, 17) `B``_BIN(quarter_2, 18, 18) `B``_BIN(quarter_3, 19, 19) \
  `B``_BIN(quarter_4, 20, 20)
// A request is cut into at most 256 / limit bursts: one that is not
// downsized has at most 256 beats, and a downsized one at most 128 RP-wide
// beats (4 KB at 32 B or more per beat).
`define AOU_T1_MSHAPE_FC_X_SPLIT(B) \
  `B``_XIGN("*,b256,two|few|many|lots") `B``_XIGN("*,b128,few|many|lots") \
  `B``_XIGN("*,b64,many|lots") `B``_XIGN("*,b32|b16,lots")
// A request the aggregator passes because it is one beat stays one burst: a
// single beat is never split.
`define AOU_T1_MSHAPE_FC_X_AGG_SUBS(B) `B``_XIGN("*,single,two|few|many|lots")
// The downsizer cuts each remote beat into 2 or 4 RP-wide beats: a beat is at
// most 1024 bits (AXI4 A3.4.1: no wider than the remote bus) and an RP at
// least 256. A request whose remote length fits the split length (down) so
// becomes at most 4 x limit beats, at most four bursts; one whose remote
// length alone would split (down_long, at least limit + 1 beats) becomes at
// least 2 x limit + 1 beats (an unaligned read leaves out the beats before its
// start), at least three bursts, or one burst when the
// splitter keeps it whole (an exclusive, or a Non-modifiable request of at
// most 16 beats).
`define AOU_T1_MSHAPE_FC_X_DOWN(B) \
  `B``_XIGN("*,down,many|lots") `B``_XIGN("*,down_long,two")
// env.cg_conv: a remote request that takes another width-conversion slot than
// the request of its direction and ID before it, still in service at the M port.
// The RP's width in bytes: it decides which slots upsize, bypass or downsize.
`define AOU_T1_MSHAPE_FC_WIDTH(B) \
  `B``_BIN(w256, 32, 32) `B``_BIN(w512, 64, 64) `B``_BIN(w1024, 128, 128)
// Earlier slot x 3 + later slot (0, 1, 2: 256, 512 and 1024 bits).
`define AOU_T1_MSHAPE_FC_SLOTS(B) \
  `B``_BIN(s256_s512, 1, 1) `B``_BIN(s256_s1024, 2, 2) `B``_BIN(s512_s256, 3, 3) \
  `B``_BIN(s512_s1024, 5, 5) `B``_BIN(s1024_s256, 6, 6) `B``_BIN(s1024_s512, 7, 7)
