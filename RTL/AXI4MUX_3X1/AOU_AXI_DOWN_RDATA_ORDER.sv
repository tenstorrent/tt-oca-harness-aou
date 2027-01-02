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
//  Module     : AOU_AXI_DOWN_RDATA_ORDER
//  Version    : 1.00
//  Date       : 26-02-26
//  Author     : Soyoung Min, Jaeyun Lee, Hojun Lee, Kwanho Kim
//
// *****************************************************************************

`timescale 1ns/1ps

// Merges the narrow R beats of a downsizer back into wide beats. One entry per read in the splitter's
// pending table (AOU_SPLIT_RD_PENDING_INFO), selected by the one-hot entry that comes with each R
// beat, so there is no ID to look up here. An entry is free again after the read's last beat: the
// splitter may already have given it to a new read, but that read's R beats come behind this beat.
module AOU_AXI_DOWN_RDATA_ORDER #(
    parameter  O_DATA_WD        = 512,
    parameter  I_DATA_WD        = 1024,

    parameter  RD_MO_CNT         = 32,
    localparam UP_N              = I_DATA_WD/O_DATA_WD,
    localparam UP_WD             = $clog2(UP_N)
)
(
    input  logic                                I_CLK,
    input  logic                                I_RESETN,

    // Narrow R beat
    input  logic  [RD_MO_CNT-1:0]               I_RD_SEL,       // splitter entry of the read, one-hot or 0
    input  logic  [UP_WD-1:0]                   I_BEAT_IDX,     // place in the wide beat; all ones completes it
    input  logic  [O_DATA_WD-1:0]               I_RDATA,
    input  logic  [1:0]                         I_RRESP,
    input  logic  [15:0]                        I_RUSER,
    input  logic                                I_RLAST,
    input  logic                                I_BEAT_EN,      // the beat is taken

    // Wide beat, valid when the narrow beat completes it
    output logic  [I_DATA_WD-1:0]               O_RDATA,
    output logic  [1:0]                         O_RRESP,
    output logic  [15:0]                        O_RUSER
);

typedef struct  packed {
    logic [UP_N-2:0][O_DATA_WD-1:0] rdata;
    logic [1:0]                     rresp;
    // RUSER of the transaction's first R beat. Several narrow beats become one
    // wide beat here, and AXI defines no rule for USER under width conversion;
    // every merged beat of the transaction carries this value, which becomes the
    // FLEX field of its ReadData (AoU v0.8 Basic Profile: FLEX = USER[15:0]).
    logic [15:0]                    ruser;
    logic                           ruser_vld;
} st_merge;

st_merge [RD_MO_CNT-1:0]           r_merge, w_sel;
st_merge                           w_cur;          // the selected entry

localparam logic [1:0] RESP_EXOKAY = 2'b01;

logic [1:0]                        w_merged_rresp;

// AND-OR read of the selected entry. The OR goes in pairs, which keeps it log2(RD_MO_CNT) deep.
always_comb begin
    for (integer i=0; i<RD_MO_CNT; i=i+1) begin
        w_sel[i] = r_merge[i] & {$bits(st_merge){I_RD_SEL[i]}};
    end
    for (integer s=1; s<RD_MO_CNT; s=s*2) begin
        for (integer i=0; i+s<RD_MO_CNT; i=i+2*s) begin
            w_sel[i] = w_sel[i] | w_sel[i+s];
        end
    end
    w_cur = w_sel[0];
end

// RRESP of one merged beat: the worst of its narrow beats (DECERR over SLVERR
// over the rest), and EXOKAY only when every one of them is EXOKAY. The
// accumulator therefore starts each merged beat at EXOKAY.
assign w_merged_rresp[1] = w_cur.rresp[1] | I_RRESP[1];
assign w_merged_rresp[0] = w_merged_rresp[1] ? ((&w_cur.rresp) | (&I_RRESP)) :
                                               (w_cur.rresp[0] & I_RRESP[0]);

//------------------------------------------------------------------
// Update the entry. The last beat leaves it as after reset, for the next read.
//------------------------------------------------------------------
always_ff @(posedge I_CLK or negedge I_RESETN) begin
    if (!I_RESETN) begin
        for (integer i=0; i<RD_MO_CNT; i=i+1) begin
            r_merge[i].rdata     <= '0;
            r_merge[i].rresp     <= RESP_EXOKAY;
            r_merge[i].ruser     <= '0;
            r_merge[i].ruser_vld <= 1'b0;
        end
    end else if (I_BEAT_EN) begin
        for (integer i=0; i<RD_MO_CNT; i=i+1) begin
            if (I_RD_SEL[i]) begin
                for (integer k=0; k<UP_N-1; k=k+1) begin
                    if (I_RLAST | (I_BEAT_IDX == UP_WD'(k))) begin
                        r_merge[i].rdata[k] <= I_RLAST ? '0 : I_RDATA;
                    end
                end
                r_merge[i].rresp     <= (&I_BEAT_IDX) ? RESP_EXOKAY : w_merged_rresp;
                r_merge[i].ruser_vld <= ~I_RLAST;
                if (~r_merge[i].ruser_vld) begin
                    r_merge[i].ruser <= I_RUSER;
                end
            end
        end
    end
end

//------------------------------------------------------------------
assign O_RDATA = {I_RDATA, w_cur.rdata};
assign O_RRESP = w_merged_rresp;
// A read that starts in the last narrow beat of its first wide beat has that
// merged beat leave on its first R beat, before the entry holds the RUSER.
assign O_RUSER = w_cur.ruser_vld ? w_cur.ruser : I_RUSER;

endmodule
