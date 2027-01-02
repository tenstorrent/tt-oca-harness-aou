// *****************************************************************************
// SPDX-License-Identifier: Apache-2.0
// *****************************************************************************
//  Copyright (c) 2026 BOS Semiconductors
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.
// *****************************************************************************
//
//  Module     : AOU_AW_W_ALIGNER
//  Version    : 1.00
//  Date       : 26-02-26
//  Author     : Soyoung Min, Jaeyun Lee, Hojun Lee, Kwanho Kim
//
// *****************************************************************************

`timescale 1ns/1ps

module AOU_AW_W_ALIGNER #(
    parameter   AXI_SLV_NUM  = 2,
    localparam  RP_SEL_WD = ( AXI_SLV_NUM == 1) ? 1: $clog2(AXI_SLV_NUM),  
    parameter   AXI_DATA_WD   = 512,
    parameter   AXI_ADDR_WD   = 64,
    parameter   AXI_ID_WD     = 2,
    parameter   AXI_QOS_WD    = 4,
    localparam  AXI_STRB_WD   = AXI_DATA_WD / 8,
    parameter   AXI_LEN_WD    = 8,
    // W beats sent per cycle (lanes), each from a different RP. Lane 0 is the W
    // path as before; lanes 1 and up exist only when TX_LANES > 1.
    // At most AXI_SLV_NUM.
    parameter   TX_LANES      = 1,
    // AWs taken per cycle. 2: a second AW (I_S_AW1_SEL) may be taken beside the first,
    // its first beat in the lane after the first AW's; only with TX_LANES > 1.
    parameter   AW_LANES      = 1,
    // 1: while the TX core's flit buffer is running low (I_LANE_OK), a beat wider than 256 bits
    // goes ahead of 256-bit beats. Only with TX_LANES == 1, on a build whose widest FDI is 64 bytes
    // and that has a 256-bit RP beside a wider one (AOU_TX_CORE sets it). Under Port QoS and AXI QoS the
    // parent holds I_LANE_OK low, and the order is the same as with 0.
    parameter   W_LONG_FIRST  = 0,
    localparam  XL            = (TX_LANES > 1) ? TX_LANES - 1 : 1
)
(
    input                                               I_CLK,
    input                                               I_RESETN,

    input       [1:0]                                   I_S_AW_RP_SEL,
    input       [AXI_ID_WD-1: 0]                        I_S_AWID,
    input       [AXI_ADDR_WD-1: 0]                      I_S_AWADDR,
    input       [AXI_LEN_WD-1: 0]                       I_S_AWLEN,
    input       [2: 0]                                  I_S_AWSIZE,
    input                                               I_S_AWLOCK,
    input       [3: 0]                                  I_S_AWCACHE,
    input       [2: 0]                                  I_S_AWPROT,
    input       [AXI_QOS_WD-1: 0]                       I_S_AWQOS,
    input       [15: 0]                                 I_S_AWUSER,
    input                                               I_S_AWVALID,
    output wire                                         O_S_AWREADY,

    // Second AW (AW_LANES > 1). O_S_AW1_OK: the RPs whose new burst could take the
    // lane after the first AW's this cycle (no open burst, first beat there, a free
    // lane, a destination RP no open burst's beat uses), whatever the first AW is.
    // I_S_AW1_SEL (one-hot or 0): the request side's pick among them, from another RP
    // and destination RP than the first AW's, with its WriteReq credit. O_S_AW1READY:
    // taken with the first AW, which goes through O_M_AW*; its WriteReq is the second
    // lane of that entry.
    output logic [AXI_SLV_NUM-1:0]                      O_S_AW1_OK,
    input        [AXI_SLV_NUM-1:0]                      I_S_AW1_SEL,
    output wire                                         O_S_AW1READY,

    input       [AXI_SLV_NUM-1:0][AXI_DATA_WD-1: 0]     I_S_WDATA,
    input       [AXI_SLV_NUM-1:0][AXI_STRB_WD-1: 0]     I_S_WSTRB,
    input       [AXI_SLV_NUM-1:0]                       I_S_WSTRB_FULL,
    input       [AXI_SLV_NUM-1:0]                       I_S_WLAST,
    input       [AXI_SLV_NUM-1:0][1:0]                  I_S_WDLEN,
    input       [AXI_SLV_NUM-1:0][15: 0]                I_S_WUSER,
    input       [AXI_SLV_NUM-1:0]                       I_S_WVALID,
    output      [AXI_SLV_NUM-1:0]                       O_S_WREADY,

    output      [AXI_SLV_NUM-1:0]                       O_AW_RP_READY,

    // Extra W lanes (TX_LANES > 1): each RP's destination RP, and whether the TX
    // core wants more than one beat per cycle now.
    input       [AXI_SLV_NUM-1:0][1:0]                  I_S_DEST_RP,
    input                                               I_LANE_OK,

    output      [1:0]                                   O_M_AW_RP_SEL,
    output wire [AXI_ID_WD-1:0]                         O_M_AWID,
    output wire [AXI_ADDR_WD-1: 0]                      O_M_AWADDR,
    output wire [AXI_LEN_WD-1: 0]                       O_M_AWLEN,
    output wire [2: 0]                                  O_M_AWSIZE,
    output wire                                         O_M_AWLOCK,
    output wire [3: 0]                                  O_M_AWCACHE,
    output wire [2: 0]                                  O_M_AWPROT,
    output wire [AXI_QOS_WD-1: 0]                       O_M_AWQOS,
    output wire [15: 0]                                 O_M_AWUSER,
    output wire                                         O_M_AWVALID,
    input                                               I_M_AWREADY,      

    output      [1:0]                                   O_M_W_RP_SEL,
    output wire [AXI_DATA_WD-1: 0]                      O_M_WDATA,
    output wire [AXI_STRB_WD-1: 0]                      O_M_WSTRB,
    output wire                                         O_M_WSTRB_FULL,
    output wire                                         O_M_WLAST,
    output wire [1:0]                                   O_M_WDLEN,
    output wire [15: 0]                                 O_M_WUSER,
    output wire                                         O_M_WVALID,
    input                                               I_M_WREADY,

    // Extra lanes 1 .. TX_LANES-1, in that order; lane k is valid only if lane
    // k-1 is. They are taken with lane 0 (same I_M_WREADY).
    output      [XL-1:0][1:0]                           O_M_W_X_RP_SEL,
    output      [XL-1:0][AXI_DATA_WD-1: 0]              O_M_W_X_WDATA,
    output      [XL-1:0][AXI_STRB_WD-1: 0]              O_M_W_X_WSTRB,
    output      [XL-1:0]                                O_M_W_X_WSTRB_FULL,
    output      [XL-1:0][1:0]                           O_M_W_X_WDLEN,
    output      [XL-1:0][15: 0]                         O_M_W_X_WUSER,
    output      [XL-1:0]                                O_M_W_X_WVALID

);

// Each RP's W burst follows its own AW, and W beats of different RPs may interleave
// (every WriteData message carries its RP). One RP waiting for WDATA credit therefore
// holds only its own next AW, never the shared AW path (AoU v0.7 RP independence).
//
// An AW is taken only together with the first W beat of its burst: both leave in the
// same cycle, so the WriteReq and WriteData message FIFOs behind this module gain one
// entry each. Every AW ahead of a WriteReq then has a beat ahead of that write's first
// WriteData, and the TX core, which pops the two FIFOs with one ready, never sends a
// WriteData before its own WriteReq.
//
// Open bursts with a sendable beat keep the W path, oldest first; a new AW, whose first
// beat must travel with it, is taken only in a cycle where none of them can send. A
// burst already committed to the link therefore drains before a later write starts,
// and a stream of short writes on one RP cannot hold another RP's burst open. The wait
// is bounded by the open bursts' remaining beats, and an open burst that has no beat
// or no WDATA credit holds nothing. Which RP's write is committed next is the AW
// arbiter's choice (QoS or round robin), not this module's.
//
// With TX_LANES > 1 (a 128- or 256-byte FDI shared by several RPs) one cycle can carry a beat
// on each of up to TX_LANES lanes, every lane from a different RP with a different
// destination RP (the TX credit counters take one message per destination RP and
// cycle). Lane 0 is chosen as above. While the TX core asks for more (I_LANE_OK) the
// next lanes take the next-oldest open bursts that can send, and if a lane is left over,
// a new AW may be taken with its first beat in it. The open bursts still go oldest
// first, so the oldest keeps the rate it had alone; younger bursts only fill the part of
// the cycle a narrow RP's beat leaves empty. Beats of one RP stay in order: an RP has at
// most one open burst and gives at most one beat per cycle.
//
// The lanes need no limit on the WriteData of a cycle. A beat is as long as the port it
// came from is wide (its WDLEN), not as its RP: the asymmetric RP mapping can send a wide
// port's writes on a narrow RP. But a port is routed to one RP, and an RP gives one beat
// per cycle, so the beats of a cycle come from different ports and together are never
// longer than the widest ports' beats, one port per lane. The TX core's room check,
// which must keep every message on offer in a cycle below the flit buffer size, counts on that
// bound (AOU_TX_AXI_BUFFER has the sum; the mapping is static while writes are queued).
//
// With W_LONG_FIRST (one lane, a widest FDI of 64 bytes, a 256-bit RP beside a wider
// one) the order above gives way while the TX core's flit buffer is running low
// (I_LANE_OK). On a 64-byte FDI a 12-granule step leaves every cycle, and a 256-bit beat
// is 7 or 8 granules, so a long burst of a 256-bit RP empties the flit buffer however
// full it was, and steps leave part empty while a wider RP's write waits for that burst
// to end. (With a single 32-byte PHY a step takes two cycles and a beat can enter in each,
// so such a burst fills the steps and the parameter is 0 there.) A 512- or
// 1024-bit beat is 14 granules or more. While the flit buffer is low, such a beat therefore goes ahead of 256-bit beats: the
// oldest open burst that has one, or else the offered new AW if its first beat is one.
// The rest of the time the order is as above, so the 256-bit burst goes on between
// them. It cannot be starved: every beat that passes it adds more to the flit buffer than a step
// removes, so after a few of them the flit buffer is no longer low and the oldest burst has the
// W path again. Beats of one RP stay in order, and an AW still leaves with its first
// beat, as before. This is for the Round-Robin arbitration: under Port QoS and AXI QoS
// write data follows the order of the granted AWs, the parent holds I_LANE_OK low, and
// the order is the one above.
//
// With AW_LANES > 1 a second AW, from another RP with another destination RP, may be
// taken in the same cycle as the first, its first beat in the lane after the first AW's.
// Single-beat writes of several RPs then reach two per cycle instead of one.
logic [AXI_SLV_NUM-1:0]                         r_wbusy         ;
logic [AXI_SLV_NUM-1:0]                         w_aw_sel_oh     ;
logic                                           w_aw_busy       ;
logic                                           w_aw_w1_vld     ;
logic                                           w_aw_can        ;
logic                                           w_aw_x_can      ;
logic [AXI_SLV_NUM-1:0][AXI_SLV_NUM-1:0]        w_w_first       ;
logic                                           w_aw_hs         ;
logic [AXI_SLV_NUM-1:0]                         w_w_new         ;
logic [AXI_SLV_NUM-1:0]                         w_w_new1        ;
logic [AXI_SLV_NUM-1:0]                         w_w_open        ;
logic [AXI_SLV_NUM-1:0]                         w_w_open_nxt    ;
// [q][p] = 1: q's open burst was opened before p's
logic [AXI_SLV_NUM-1:0][AXI_SLV_NUM-1:0]        r_w_older       ;
logic [AXI_SLV_NUM-1:0][AXI_SLV_NUM-1:0]        w_w_older       ;
logic [AXI_SLV_NUM-1:0]                         w_w_req         ;
logic [AXI_SLV_NUM-1:0]                         w_w_oldest      ;
logic [AXI_SLV_NUM-1:0]                         w_w_grant       ;
logic [XL-1:0][AXI_SLV_NUM-1:0]                 w_w_x_grant     ;
logic [AXI_SLV_NUM-1:0]                         w_w_x_pop       ;
logic [AXI_SLV_NUM-1:0]                         w_w_last_hs     ;
logic [RP_SEL_WD-1: 0]                          w_w_sel         ;

genvar p;
//==============================================================
//                          AW
//==============================================================
always_comb begin
    w_aw_sel_oh = '0;
    w_aw_sel_oh[I_S_AW_RP_SEL[RP_SEL_WD-1:0]] = 1'b1;
end

assign w_aw_busy       = |(r_wbusy & w_aw_sel_oh);
// The first beat of the offered AW's burst; I_S_WVALID already carries its RP's WDATA credit.
assign w_aw_w1_vld     = |(I_S_WVALID & w_aw_sel_oh);
// Open bursts that can send a beat this cycle; they go ahead of any new AW.
assign w_w_req         = r_wbusy & I_S_WVALID;
// w_w_first[q][i]: q's open burst goes before i's. The order is their age, except that
// with W_LONG_FIRST and a low flit buffer a beat wider than 256 bits goes before a 256-bit one.
// It comes from the flit buffer's backlog, the beats' lengths and the age flops only, not from
// which RPs have a beat, so the pick below is no deeper than without it.
if ((W_LONG_FIRST != 0) && (TX_LANES == 1)) begin : g_long_first
    logic [AXI_SLV_NUM-1:0] w_long;
    // Per RP, whether its new AW could be taken now, formed beside the AW arbitration
    // and selected by its result. An open burst's beat holds the AW back, unless the
    // flit buffer is low and the AW's first beat is wider than 256 bits: then only an open
    // burst's beat that is also wider does.
    logic [AXI_SLV_NUM-1:0] w_aw_ok;
    for (genvar i = 0; i < AXI_SLV_NUM; i++) begin : g_long
        assign w_long[i]  = |I_S_WDLEN[i];
        assign w_aw_ok[i] = ~r_wbusy[i] & I_S_WVALID[i]
                          & ~|(w_w_req & (w_long | ~{AXI_SLV_NUM{I_LANE_OK & w_long[i]}}));
    end
    assign w_aw_can = I_S_AWVALID & |(w_aw_ok & w_aw_sel_oh);
    always_comb begin
        for (int unsigned q = 0; q < AXI_SLV_NUM; q++) begin
            for (int unsigned i = 0; i < AXI_SLV_NUM; i++) begin
                w_w_first[q][i] = (I_LANE_OK & (w_long[q] != w_long[i])) ? w_long[q] : r_w_older[q][i];
            end
        end
    end
end else begin : g_no_long_first
    assign w_aw_can  = ~w_aw_busy & I_S_AWVALID & w_aw_w1_vld & ~|w_w_req;
    assign w_w_first = r_w_older;
end

// AW and first beat are pushed in the same cycle, so each needs the other's ready.
// w_aw_x_can: the first beat goes in an extra lane, beside an open burst's beat.
assign O_M_AWVALID     = (w_aw_can | w_aw_x_can) & I_M_WREADY;
assign O_S_AWREADY     = (w_aw_can | w_aw_x_can) & I_M_AWREADY & I_M_WREADY;
assign w_aw_hs         = O_S_AWREADY;

assign O_AW_RP_READY   = ~r_wbusy;

if(RP_SEL_WD==1) begin : g_aw_rp_sel_1b
    assign O_M_AW_RP_SEL   = {1'b0, I_S_AW_RP_SEL[0]};
end else begin : g_aw_rp_sel
    assign O_M_AW_RP_SEL   = I_S_AW_RP_SEL;
end
assign O_M_AWID        = I_S_AWID    ;
assign O_M_AWADDR      = I_S_AWADDR  ;
assign O_M_AWLEN       = I_S_AWLEN   ;
assign O_M_AWSIZE      = I_S_AWSIZE  ;
assign O_M_AWLOCK      = I_S_AWLOCK  ;
assign O_M_AWCACHE     = I_S_AWCACHE ;
assign O_M_AWPROT      = I_S_AWPROT  ;
assign O_M_AWQOS       = I_S_AWQOS   ;
// AWUSER travels with its AW; it becomes the WriteReq FLEX field (AoU v0.8 Basic Profile).
assign O_M_AWUSER      = I_S_AWUSER  ;

//==============================================================
//                          W
//==============================================================
// Open bursts go out in AW order (oldest first), as before; a younger RP's beat goes
// only while every older open burst has no beat it can send (no WVALID or no WDATA
// credit). A new burst's first beat goes with its AW (above), which is taken only in a
// cycle where no open burst can send, so it has the W path to itself then.
assign w_w_new         = w_aw_sel_oh & {AXI_SLV_NUM{w_aw_hs}};
assign w_w_open        = r_wbusy | w_w_new | w_w_new1;

// A burst opened by the second AW is younger than every other open burst, the first
// AW's of the same cycle included.
always_comb begin
    for (int unsigned q = 0; q < AXI_SLV_NUM; q++) begin
        for (int unsigned i = 0; i < AXI_SLV_NUM; i++) begin
            w_w_older[q][i] = r_w_older[q][i] | (r_wbusy[q] & w_w_new[i])
                            | ((r_wbusy[q] | w_w_new[q]) & w_w_new1[i]);
        end
    end
end

// The first open burst that can send: the oldest (with W_LONG_FIRST and a low flit buffer, the
// oldest of those with a beat wider than 256 bits, if any). Only open bursts compete
// here, so the age of a burst opened this cycle (w_w_older) does not matter and
// r_w_older is enough.
always_comb begin
    w_w_oldest = '0;
    for (int unsigned i = 0; i < AXI_SLV_NUM; i++) begin
        if (w_w_req[i]) begin
            w_w_oldest[i] = 1'b1;
            for (int unsigned q = 0; q < AXI_SLV_NUM; q++) begin
                if (w_w_req[q] & w_w_first[q][i]) w_w_oldest[i] = 1'b0;
            end
        end
    end
end

// With W_LONG_FIRST a new AW can be taken while open bursts have 256-bit beats to send;
// its first beat then has the W path, and those bursts go on in the following cycles.
// When it is not taken (no room in the AW FIFO) they go on now.
if ((W_LONG_FIRST != 0) && (TX_LANES == 1)) begin : g_grant_long_first
    assign w_w_grant = w_aw_hs ? w_aw_sel_oh : w_w_oldest;
end else begin : g_grant
    assign w_w_grant = (|w_w_req) ? w_w_oldest : w_w_new;
end

always_comb begin
    w_w_sel   = '0;
    for (int unsigned i = 0; i < AXI_SLV_NUM; i++) begin
        if (w_w_grant[i]) w_w_sel = i[RP_SEL_WD-1:0];
    end
end

if(RP_SEL_WD==1) begin : g_w_rp_sel_1b
    assign O_M_W_RP_SEL    = {1'b0, w_w_sel};
end else begin : g_w_rp_sel
    assign O_M_W_RP_SEL    = w_w_sel;
end

assign O_M_WDATA       = I_S_WDATA[w_w_sel] ;
assign O_M_WSTRB       = I_S_WSTRB[w_w_sel] ;
assign O_M_WLAST       = I_S_WLAST[w_w_sel] ;
assign O_M_WDLEN       = I_S_WDLEN[w_w_sel] ;
assign O_M_WSTRB_FULL  = I_S_WSTRB_FULL[w_w_sel] ;
// WUSER of the selected beat; it becomes that beat's WriteData FLEX field.
assign O_M_WUSER       = I_S_WUSER[w_w_sel] ;
assign O_M_WVALID      = |w_w_grant;

if (TX_LANES > 1) begin : g_w_lanes
    // All lanes are chosen in parallel. An open burst with a beat to send is held back only
    // by an older one with a beat for the same destination RP: a burst passed over for one
    // lane cannot get a later lane of the same cycle. The bursts not held back take the
    // lanes in age order, so a burst's lane is the number of such bursts older than it. Lanes
    // 1 and up are used only with I_LANE_OK, as far as there are lanes.
    logic [AXI_SLV_NUM-1:0][AXI_SLV_NUM-1:0] w_same_dest;
    // [i][q] = 1: q's open burst was opened before i's and has the same destination RP
    logic [AXI_SLV_NUM-1:0][AXI_SLV_NUM-1:0] w_same_older;
    // Open bursts with a beat to send that are not held back.
    logic [AXI_SLV_NUM-1:0]                  w_open_go;
    logic [AXI_SLV_NUM-1:0][AXI_SLV_NUM-1:0] w_open_ahead;  // [i]: those older than i's
    // One-hot counts: how many are ahead of each RP's burst, and how many there are.
    logic [AXI_SLV_NUM-1:0][AXI_SLV_NUM:0]   w_open_pos;
    logic [AXI_SLV_NUM:0]                    w_open_cnt;
    // Open bursts the extra lanes take.
    logic [XL-1:0][AXI_SLV_NUM-1:0]          w_open_lane;
    // RPs with no open burst and a new burst's first beat waiting, whose destination RP no
    // open burst has a beat for: their AW may go beside the open bursts if a lane is left.
    // All 0 without I_LANE_OK.
    logic [AXI_SLV_NUM-1:0]                  w_new_ok;

    // Number of bits set in v, one-hot: bit n is set when n bits are. One level of 2:1
    // muxes per bit of v, no adder.
    function automatic logic [AXI_SLV_NUM:0] f_count_oh(input logic [AXI_SLV_NUM-1:0] v);
        logic [AXI_SLV_NUM:0] cnt;
        cnt = (AXI_SLV_NUM+1)'(1);
        for (int unsigned i = 0; i < AXI_SLV_NUM; i++) begin
            if (v[i]) cnt = cnt << 1;
        end
        return cnt;
    endfunction

    always_comb begin
        for (int unsigned i = 0; i < AXI_SLV_NUM; i++) begin
            for (int unsigned q = 0; q < AXI_SLV_NUM; q++) begin
                w_same_dest[i][q]  = (I_S_DEST_RP[q] == I_S_DEST_RP[i]);
                w_same_older[i][q] = (q != i) & r_w_older[q][i] & w_same_dest[i][q];
            end
            w_open_go[i] = w_w_req[i] & ~|(w_w_req & w_same_older[i]);
        end
    end

    always_comb begin
        for (int unsigned i = 0; i < AXI_SLV_NUM; i++) begin
            for (int unsigned q = 0; q < AXI_SLV_NUM; q++) begin
                w_open_ahead[i][q] = (q != i) & w_open_go[q] & r_w_older[q][i];
            end
            w_open_pos[i] = f_count_oh(w_open_ahead[i]);
        end
        w_open_cnt = f_count_oh(w_open_go);
    end

    always_comb begin
        for (int unsigned k = 0; k < XL; k++) begin
            for (int unsigned i = 0; i < AXI_SLV_NUM; i++) begin
                w_open_lane[k][i] = I_LANE_OK & w_open_go[i] & w_open_pos[i][k+1];
            end
        end
    end

    // A new AW goes beside open bursts only when a lane is left, and then every open burst
    // that is not held back has one. So the destination RPs in use are those of all open
    // bursts with a beat to send, and this need not wait for the lanes. It is formed per RP
    // beside the AW arbitration, whose result only selects.
    always_comb begin
        for (int unsigned i = 0; i < AXI_SLV_NUM; i++) begin
            w_new_ok[i] = I_LANE_OK & ~r_wbusy[i] & I_S_WVALID[i] & ~|(w_w_req & w_same_dest[i]);
        end
    end

    // A new AW beside open bursts: lane 0 is taken, and a lane is left.
    assign w_aw_x_can = |(w_new_ok & w_aw_sel_oh)
                      & (I_S_AWVALID & (|w_w_req) & ~|w_open_cnt[AXI_SLV_NUM:TX_LANES]);

    // The first beat of a new AW goes in the lane after the open bursts' beats, that of a
    // second AW in the lane after it. Extra lane k is lane k+1. (When no open burst
    // can send, the first AW's beat is in lane 0, which w_w_grant gives it.)
    always_comb begin
        for (int unsigned k = 0; k < XL; k++) begin
            w_w_x_grant[k] = w_open_lane[k] | (w_w_new  & {AXI_SLV_NUM{w_open_cnt[k+1]}})
                                            | (w_w_new1 & {AXI_SLV_NUM{w_open_cnt[k]}});
        end
    end

    if (AW_LANES > 1) begin : g_aw1
        // A lane is left after the first AW's beat: the open bursts leave two, or there are
        // none that can send. None of this depends on the first AW, so the request side can
        // choose the second one in parallel with the arbitration of the first rather than
        // after it.
        assign O_S_AW1_OK   = w_new_ok & {AXI_SLV_NUM{~|w_open_cnt[AXI_SLV_NUM:TX_LANES-1]}};
        assign O_S_AW1READY = w_aw_hs & |I_S_AW1_SEL;
        assign w_w_new1     = I_S_AW1_SEL & {AXI_SLV_NUM{w_aw_hs}};
    end else begin : g_no_aw1
        assign O_S_AW1_OK   = '0;
        assign O_S_AW1READY = 1'b0;
        assign w_w_new1     = '0;
    end

    for (genvar k = 0; k < XL; k++) begin : g_lane_out
        logic [RP_SEL_WD-1:0] w_sel;
        always_comb begin
            w_sel = '0;
            for (int unsigned i = 0; i < AXI_SLV_NUM; i++) begin
                if (w_w_x_grant[k][i]) w_sel = i[RP_SEL_WD-1:0];
            end
        end
        assign O_M_W_X_RP_SEL[k]     = 2'(w_sel);
        assign O_M_W_X_WDATA[k]      = I_S_WDATA[w_sel];
        assign O_M_W_X_WSTRB[k]      = I_S_WSTRB[w_sel];
        assign O_M_W_X_WSTRB_FULL[k] = I_S_WSTRB_FULL[w_sel];
        // The beat's own length: a lane's beats need not be as wide as its RP's port.
        assign O_M_W_X_WDLEN[k]      = I_S_WDLEN[w_sel];
        // WUSER of the lane's own beat: its WriteData FLEX field.
        assign O_M_W_X_WUSER[k]      = I_S_WUSER[w_sel];
        assign O_M_W_X_WVALID[k]     = |w_w_x_grant[k];
    end

    // A new burst's first beat always goes with its AW, whichever lane it is in (I_S_AW1_SEL
    // is within O_S_AW1_OK).
    always_comb begin
        w_w_x_pop = w_w_new | w_w_new1;
        for (int unsigned k = 0; k < XL; k++) w_w_x_pop = w_w_x_pop | w_open_lane[k];
    end
end else begin : g_w_one_lane
    assign O_S_AW1_OK         = '0;
    assign O_S_AW1READY       = 1'b0;
    assign w_w_new1           = '0;
    assign w_aw_x_can         = 1'b0;
    assign w_w_x_grant        = '0;
    assign w_w_x_pop          = '0;
    assign O_M_W_X_RP_SEL     = '0;
    assign O_M_W_X_WDATA      = '0;
    assign O_M_W_X_WSTRB      = '0;
    assign O_M_W_X_WSTRB_FULL = '0;
    assign O_M_W_X_WDLEN      = '0;
    assign O_M_W_X_WUSER      = '0;
    assign O_M_W_X_WVALID     = '0;
end

    for(p = 0; p < AXI_SLV_NUM; p = p + 1) begin : g_wready
        assign O_S_WREADY[p]  = (w_w_grant[p] | w_w_x_pop[p]) & I_M_WREADY;
    end

assign w_w_last_hs     = O_S_WREADY & I_S_WVALID & I_S_WLAST;

assign w_w_open_nxt    = w_w_open & ~w_w_last_hs;

always_ff @(posedge I_CLK or negedge I_RESETN) begin
    if (~I_RESETN) begin
        r_wbusy   <= '0;
        r_w_older <= '0;
    end else begin
        r_wbusy   <= w_w_open_nxt;
        for (int unsigned q = 0; q < AXI_SLV_NUM; q++) begin
            r_w_older[q] <= w_w_older[q] & w_w_open_nxt & {AXI_SLV_NUM{w_w_open_nxt[q]}};
        end
    end
end

endmodule
