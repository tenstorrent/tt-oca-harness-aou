// *****************************************************************************
// SPDX-License-Identifier: Apache-2.0
// *****************************************************************************
//  Copyright (c) 2026 Tenstorrent USA Inc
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
//  Module     : AOU_RX_CRD_SEL
//
// *****************************************************************************

`timescale 1ns/1ps

// RX credit of one message class of one RP: how much credit to grant and the next
// count of credit granted and not yet returned.
//
// The amount returned this cycle comes late, but it is one of a few fixed values. The
// credit available, the largest grant that fits it and the next count are worked out
// for each of those values from the counter and I_ADV_EN. The returned amount and the grant
// handshakes then only select among the results.
module AOU_RX_CRD_SEL
import packet_def_pkg::*;
#(
    parameter int unsigned              CNT_WD      = 9,
    parameter int unsigned              MAX_CREDIT  = 256,
    parameter int unsigned              RET_CNT     = 2,    // number of amounts that can be returned
    parameter logic [RET_CNT-1:0][8:0]  RET_G       = '0,   // those amounts, in granules
    parameter int unsigned              TBL_CNT     = 8,    // entries of CREDIT_TABLE the class can use

    localparam int unsigned             IDX_WD      = $clog2(TBL_CNT)
)
(
    input        [CNT_WD-1:0]           I_CNT,          // credit granted and not yet returned
    input                               I_ADV_EN,
    input        [RET_CNT-1:0]          I_RET_SEL,      // one-hot: the amount returned this cycle
    input                               I_GRANT_MSG,    // the grant is taken by a MsgCredit
    input                               I_GRANT_CRD,    // the grant is taken by a CrdtGrant

    output logic [IDX_WD-1:0]           O_IDX,          // CREDIT_TABLE index of the grant
    output logic                        O_ANY,          // the grant is not zero
    output logic [CNT_WD-1:0]           O_CNT_NEXT
);

logic [RET_CNT-1:0][CNT_WD-1:0]     w_avail;
logic [RET_CNT-1:0][IDX_WD-1:0]     w_idx;
logic [RET_CNT-1:0][CNT_WD-1:0]     w_grant;
logic [RET_CNT-1:0][CNT_WD-1:0]     w_next_0;       // next count with no grant taken
logic [RET_CNT-1:0][CNT_WD-1:0]     w_next_1;       // with one
logic [RET_CNT-1:0][CNT_WD-1:0]     w_next_2;       // with both
logic [RET_CNT-1:0]                 w_any;

logic [CNT_WD-1:0]                  w_sel_next_0;
logic [CNT_WD-1:0]                  w_sel_next_1;
logic [CNT_WD-1:0]                  w_sel_next_2;

always_comb begin
    for (int c = 0; c < RET_CNT; c++) begin
        w_avail[c] = CNT_WD'(MAX_CREDIT + 32'(RET_G[c]) - 32'(I_CNT));
        w_idx[c]   = '0;
        w_grant[c] = '0;
        for (int unsigned i = 0; i < TBL_CNT; i++) begin
            if (I_ADV_EN && (32'(CREDIT_TABLE[i]) <= 32'(w_avail[c]))) begin
                w_idx[c]   = IDX_WD'(i);
                w_grant[c] = CNT_WD'(CREDIT_TABLE[i]);
            end
        end
        w_any[c]    = |w_idx[c];
        w_next_0[c] = CNT_WD'(32'(I_CNT) - 32'(RET_G[c]));
        w_next_1[c] = w_next_0[c] + w_grant[c];
        w_next_2[c] = w_next_1[c] + w_grant[c];
    end
end

always_comb begin
    O_IDX        = '0;
    w_sel_next_0 = '0;
    w_sel_next_1 = '0;
    w_sel_next_2 = '0;
    for (int c = 0; c < RET_CNT; c++) begin
        O_IDX        = O_IDX        | ({IDX_WD{I_RET_SEL[c]}} & w_idx[c]);
        w_sel_next_0 = w_sel_next_0 | ({CNT_WD{I_RET_SEL[c]}} & w_next_0[c]);
        w_sel_next_1 = w_sel_next_1 | ({CNT_WD{I_RET_SEL[c]}} & w_next_1[c]);
        w_sel_next_2 = w_sel_next_2 | ({CNT_WD{I_RET_SEL[c]}} & w_next_2[c]);
    end
    O_ANY      = |(I_RET_SEL & w_any);
    O_CNT_NEXT = (I_GRANT_MSG & I_GRANT_CRD) ? w_sel_next_2 :
                 (I_GRANT_MSG | I_GRANT_CRD) ? w_sel_next_1 : w_sel_next_0;
end

endmodule
