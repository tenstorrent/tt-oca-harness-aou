// *****************************************************************************
// SPDX-License-Identifier: Apache-2.0
// *****************************************************************************
//  Copyright (c) 2026 BOS Semiconductors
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
//  Module     : AOU_RX_CRD_CTRL
//  Version    : 1.00
//  Date       : 26-02-26
//  Author     : Soyoung Min, Jaeyun Lee, Hojun Lee, Kwanho Kim
//
// *****************************************************************************

`timescale 1ns/1ps

module AOU_RX_CRD_CTRL
import packet_def_pkg::*;
#(
    parameter RP_COUNT              = 4,

    parameter RP0_AW_MAX_CREDIT     = 256,
    parameter RP0_AR_MAX_CREDIT     = 256,
    parameter RP0_W_MAX_CREDIT      = 256,
    parameter RP0_R_MAX_CREDIT      = 256,
    parameter RP0_B_MAX_CREDIT      = 256,
    parameter RP1_AW_MAX_CREDIT     = 256,
    parameter RP1_AR_MAX_CREDIT     = 256,
    parameter RP1_W_MAX_CREDIT      = 256,
    parameter RP1_R_MAX_CREDIT      = 256,
    parameter RP1_B_MAX_CREDIT      = 256,
    parameter RP2_AW_MAX_CREDIT     = 256,
    parameter RP2_AR_MAX_CREDIT     = 256,
    parameter RP2_W_MAX_CREDIT      = 256,
    parameter RP2_R_MAX_CREDIT      = 256,
    parameter RP2_B_MAX_CREDIT      = 256,
    parameter RP3_AW_MAX_CREDIT     = 256,
    parameter RP3_AR_MAX_CREDIT     = 256,
    parameter RP3_W_MAX_CREDIT      = 256,
    parameter RP3_R_MAX_CREDIT      = 256,
    parameter RP3_B_MAX_CREDIT      = 256,

    localparam CNT_RP0_AW_MAX_CREDIT = $clog2(RP0_AW_MAX_CREDIT+1),
    localparam CNT_RP0_AR_MAX_CREDIT = $clog2(RP0_AR_MAX_CREDIT+1),
    localparam CNT_RP0_W_MAX_CREDIT  = $clog2(RP0_W_MAX_CREDIT +1),
    localparam CNT_RP0_R_MAX_CREDIT  = $clog2(RP0_R_MAX_CREDIT +1),
    localparam CNT_RP0_B_MAX_CREDIT  = $clog2(RP0_B_MAX_CREDIT +1),
    localparam CNT_RP1_AW_MAX_CREDIT = $clog2(RP1_AW_MAX_CREDIT+1),
    localparam CNT_RP1_AR_MAX_CREDIT = $clog2(RP1_AR_MAX_CREDIT+1),
    localparam CNT_RP1_W_MAX_CREDIT  = $clog2(RP1_W_MAX_CREDIT +1),
    localparam CNT_RP1_R_MAX_CREDIT  = $clog2(RP1_R_MAX_CREDIT +1),
    localparam CNT_RP1_B_MAX_CREDIT  = $clog2(RP1_B_MAX_CREDIT +1),
    localparam CNT_RP2_AW_MAX_CREDIT = $clog2(RP2_AW_MAX_CREDIT+1),
    localparam CNT_RP2_AR_MAX_CREDIT = $clog2(RP2_AR_MAX_CREDIT+1),
    localparam CNT_RP2_W_MAX_CREDIT  = $clog2(RP2_W_MAX_CREDIT +1),
    localparam CNT_RP2_R_MAX_CREDIT  = $clog2(RP2_R_MAX_CREDIT +1),
    localparam CNT_RP2_B_MAX_CREDIT  = $clog2(RP2_B_MAX_CREDIT +1),
    localparam CNT_RP3_AW_MAX_CREDIT = $clog2(RP3_AW_MAX_CREDIT+1),
    localparam CNT_RP3_AR_MAX_CREDIT = $clog2(RP3_AR_MAX_CREDIT+1),
    localparam CNT_RP3_W_MAX_CREDIT  = $clog2(RP3_W_MAX_CREDIT +1),
    localparam CNT_RP3_R_MAX_CREDIT  = $clog2(RP3_R_MAX_CREDIT +1),
    localparam CNT_RP3_B_MAX_CREDIT  = $clog2(RP3_B_MAX_CREDIT +1),


    localparam int unsigned RP_AW_MAX_CREDIT[4] = '{
        RP0_AW_MAX_CREDIT,
        RP1_AW_MAX_CREDIT,
        RP2_AW_MAX_CREDIT,
        RP3_AW_MAX_CREDIT
    },

    localparam int unsigned RP_AR_MAX_CREDIT[4] = '{
        RP0_AR_MAX_CREDIT,
        RP1_AR_MAX_CREDIT,
        RP2_AR_MAX_CREDIT,
        RP3_AR_MAX_CREDIT
    },

    localparam int unsigned RP_W_MAX_CREDIT[4] = '{
        RP0_W_MAX_CREDIT,
        RP1_W_MAX_CREDIT,
        RP2_W_MAX_CREDIT,
        RP3_W_MAX_CREDIT
    },

    localparam int unsigned RP_R_MAX_CREDIT[4] = '{
        RP0_R_MAX_CREDIT,
        RP1_R_MAX_CREDIT,
        RP2_R_MAX_CREDIT,
        RP3_R_MAX_CREDIT
    },

    localparam int unsigned RP_B_MAX_CREDIT[4] = '{
        RP0_B_MAX_CREDIT,
        RP1_B_MAX_CREDIT,
        RP2_B_MAX_CREDIT,
        RP3_B_MAX_CREDIT
    },

    localparam int unsigned CNT_RP_AW_MAX_CREDIT[4] = '{
        CNT_RP0_AW_MAX_CREDIT,
        CNT_RP1_AW_MAX_CREDIT,
        CNT_RP2_AW_MAX_CREDIT,
        CNT_RP3_AW_MAX_CREDIT
    },

    localparam int unsigned CNT_RP_AR_MAX_CREDIT[4] = '{
        CNT_RP0_AR_MAX_CREDIT,
        CNT_RP1_AR_MAX_CREDIT,
        CNT_RP2_AR_MAX_CREDIT,
        CNT_RP3_AR_MAX_CREDIT
    },

    localparam int unsigned CNT_RP_W_MAX_CREDIT[4] = '{
        CNT_RP0_W_MAX_CREDIT,
        CNT_RP1_W_MAX_CREDIT,
        CNT_RP2_W_MAX_CREDIT,
        CNT_RP3_W_MAX_CREDIT
    },

    localparam int unsigned CNT_RP_R_MAX_CREDIT[4] = '{
        CNT_RP0_R_MAX_CREDIT,
        CNT_RP1_R_MAX_CREDIT,
        CNT_RP2_R_MAX_CREDIT,
        CNT_RP3_R_MAX_CREDIT
    },

    localparam int unsigned CNT_RP_B_MAX_CREDIT[4] = '{
        CNT_RP0_B_MAX_CREDIT,
        CNT_RP1_B_MAX_CREDIT,
        CNT_RP2_B_MAX_CREDIT,
        CNT_RP3_B_MAX_CREDIT
    }
)
(
    input                       I_CLK,
    input                       I_RESETN,

    output       [2:0]          O_AOU_MSGCREDIT_WREQCRED,
    output       [2:0]          O_AOU_MSGCREDIT_RREQCRED,
    output       [2:0]          O_AOU_MSGCREDIT_WDATACRED,
    output       [2:0]          O_AOU_MSGCREDIT_RDATACRED,
    output       [1:0]          O_AOU_MSGCREDIT_WRESPCRED,
    output       [1:0]          O_AOU_MSGCREDIT_RP,
    output                      O_AOU_MSGCREDIT_CRED_VALID,
    input                       I_AOU_MSGCREDIT_CRED_READY,

    output       [1:0]          O_AOU_CRDTGRANT_WRESPCRED3,
    output       [1:0]          O_AOU_CRDTGRANT_WRESPCRED2,
    output       [1:0]          O_AOU_CRDTGRANT_WRESPCRED1,
    output       [1:0]          O_AOU_CRDTGRANT_WRESPCRED0,
    output       [2:0]          O_AOU_CRDTGRANT_RDATACRED3,
    output       [2:0]          O_AOU_CRDTGRANT_RDATACRED2,
    output       [2:0]          O_AOU_CRDTGRANT_RDATACRED1,
    output       [2:0]          O_AOU_CRDTGRANT_RDATACRED0,
    output       [2:0]          O_AOU_CRDTGRANT_WDATACRED3,
    output       [2:0]          O_AOU_CRDTGRANT_WDATACRED2,
    output       [2:0]          O_AOU_CRDTGRANT_WDATACRED1,
    output       [2:0]          O_AOU_CRDTGRANT_WDATACRED0,
    output       [2:0]          O_AOU_CRDTGRANT_RREQCRED3,
    output       [2:0]          O_AOU_CRDTGRANT_RREQCRED2,
    output       [2:0]          O_AOU_CRDTGRANT_RREQCRED1,
    output       [2:0]          O_AOU_CRDTGRANT_RREQCRED0,
    output       [2:0]          O_AOU_CRDTGRANT_WREQCRED3,
    output       [2:0]          O_AOU_CRDTGRANT_WREQCRED2,
    output       [2:0]          O_AOU_CRDTGRANT_WREQCRED1,
    output       [2:0]          O_AOU_CRDTGRANT_WREQCRED0,
    output                      O_AOU_CRDTGRANT_VALID,
    input                       I_AOU_CRDTGRANT_READY,

    input  [RP_COUNT-1:0]       I_AOU_RX_WREQVALID    ,
    input  [RP_COUNT-1:0]       I_AOU_RX_RREQVALID    ,
    input  [RP_COUNT-1:0]       I_AOU_RX_WDATAVALID   ,
    input  [RP_COUNT-1:0][1:0]  I_AOU_RX_WDATA_DLENGTH,
    input  [RP_COUNT-1:0]       I_AOU_RX_WDATAF       ,
    input  [RP_COUNT-1:0]       I_AOU_RX_RDATAVALID   ,
    input  [RP_COUNT-1:0][1:0]  I_AOU_RX_RDATA_DLENGTH,
    input  [RP_COUNT-1:0]       I_AOU_RX_WRESPVALID   ,

    input                       I_REQ_CRD_ADVERTISE_EN,
    input                       I_RSP_CRD_ADVERTISE_EN,

    input                       I_STATUS_DISABLE

);

logic                           r_status_disable_1d;
logic                           w_status_disable_rising_edge_detect;
logic                           r_crd_advertise_en_1d;
logic                           w_crd_advertise_rising_edge_detect;
logic                           r_aou_misc_crdgrant_done;
logic                           r_aou_crdtgrant_hs;

always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if(~I_RESETN)begin
         r_status_disable_1d <= 1'b0;
    end else begin
         r_status_disable_1d <= I_STATUS_DISABLE;
    end
end
assign  w_status_disable_rising_edge_detect =   ~r_status_disable_1d & I_STATUS_DISABLE;

always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if(~I_RESETN)begin
        r_crd_advertise_en_1d <= 1'b0;
    end else begin
        r_crd_advertise_en_1d <= I_REQ_CRD_ADVERTISE_EN;
    end
end
assign  w_crd_advertise_rising_edge_detect =    ~r_crd_advertise_en_1d & I_REQ_CRD_ADVERTISE_EN;

//For RX_CORE Credit count
for (genvar a = 0; a <RP_COUNT ; a++) begin : generate_rp_aw_credit
    logic [CNT_RP_AW_MAX_CREDIT[a]-1:0] r_cnt_aw_credit_rx;
end

for (genvar a = 0; a <RP_COUNT ; a++) begin : generate_rp_ar_credit
    logic [CNT_RP_AR_MAX_CREDIT[a]-1:0] r_cnt_ar_credit_rx;
end

for (genvar a = 0; a <RP_COUNT ; a++) begin : generate_rp_w_credit
    logic [CNT_RP_W_MAX_CREDIT[a]-1:0] r_cnt_w_credit_rx;
end

for (genvar a = 0; a <RP_COUNT ; a++) begin : generate_rp_r_credit
    logic [CNT_RP_R_MAX_CREDIT[a]-1:0] r_cnt_r_credit_rx;
end

for (genvar a = 0; a <RP_COUNT ; a++) begin : generate_rp_b_credit
    logic [CNT_RP_B_MAX_CREDIT[a]-1:0] r_cnt_b_credit_rx;
end

for (genvar a = 0; a <RP_COUNT ; a++) begin : generate_rp_aw_credit_next
    logic [CNT_RP_AW_MAX_CREDIT[a]-1:0] w_cnt_aw_credit_rx_next;
end

for (genvar a = 0; a <RP_COUNT ; a++) begin : generate_rp_ar_credit_next
    logic [CNT_RP_AR_MAX_CREDIT[a]-1:0] w_cnt_ar_credit_rx_next;
end

for (genvar a = 0; a <RP_COUNT ; a++) begin : generate_rp_w_credit_next
    logic [CNT_RP_W_MAX_CREDIT[a]-1:0] w_cnt_w_credit_rx_next;
end

for (genvar a = 0; a <RP_COUNT ; a++) begin : generate_rp_r_credit_next
    logic [CNT_RP_R_MAX_CREDIT[a]-1:0] w_cnt_r_credit_rx_next;
end

for (genvar a = 0; a <RP_COUNT ; a++) begin : generate_rp_b_credit_next
    logic [CNT_RP_B_MAX_CREDIT[a]-1:0] w_cnt_b_credit_rx_next;
end

logic   [3:0] [2:0]                   best_index_aw;
logic   [3:0] [2:0]                   best_index_ar;
logic   [3:0] [2:0]                   best_index_w;
logic   [3:0] [2:0]                   best_index_r;
logic   [3:0] [1:0]                   best_index_b;

logic   [3:0]                         w_credit_en;
logic   [RP_COUNT-1:0]                w_any_aw, w_any_ar, w_any_w, w_any_r, w_any_b;
logic   [3:0]                         w_rp_credit_grant;

logic                                 w_msgcredit_cred_hs;
logic                                 w_crdtgrant_hs;

logic   [2:0]                         w_aou_msgcredit_wreqcred;
logic   [2:0]                         w_aou_msgcredit_rreqcred;
logic   [2:0]                         w_aou_msgcredit_wdatacred;
logic   [2:0]                         w_aou_msgcredit_rdatacred;
logic   [1:0]                         w_aou_msgcredit_wrespcred;
logic   [1:0]                         w_aou_msgcredit_rp;

assign  w_msgcredit_cred_hs     =   O_AOU_MSGCREDIT_CRED_VALID & I_AOU_MSGCREDIT_CRED_READY;
assign  w_crdtgrant_hs          =   O_AOU_CRDTGRANT_VALID & I_AOU_CRDTGRANT_READY;

//-------------------------------------------------------------
always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if(~I_RESETN) begin
        r_aou_crdtgrant_hs <= 1'b0;
    end else if (w_crdtgrant_hs) begin
        r_aou_crdtgrant_hs <= 1'b1;
    end else if (r_aou_misc_crdgrant_done)begin
        r_aou_crdtgrant_hs <= 1'b0;
    end
end

always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if(~I_RESETN) begin
         r_aou_misc_crdgrant_done <= 1'b0;
    end else if (w_status_disable_rising_edge_detect) begin
         r_aou_misc_crdgrant_done <= 1'b0;
    end else if (r_aou_crdtgrant_hs && I_AOU_MSGCREDIT_CRED_READY) begin
         r_aou_misc_crdgrant_done <= 1'b1;
    end
end

//-------------------------------------------------------------
// Grant and next count of each class (see AOU_RX_CRD_SEL). w_sel_* is the amount returned this
// cycle, one-hot, in the order of RET_G; bit 0 is no return.
genvar j;
generate
    for(j = 0; j<RP_COUNT ; j=j+1) begin : GEN_BEST_SEL
        logic [1:0] w_sel_aw;
        always_comb begin
            w_sel_aw[1] = I_AOU_RX_WREQVALID[j];
            w_sel_aw[0] = ~w_sel_aw[1];
        end
        AOU_RX_CRD_SEL #(
            .CNT_WD     ( CNT_RP_AW_MAX_CREDIT[j] ),
            .MAX_CREDIT ( RP_AW_MAX_CREDIT[j]     ),
            .RET_CNT    ( 2 ),
            .RET_G      ( {9'(AW_G), 9'd0} ),
            .TBL_CNT    ( 8 )
        ) u_crd_sel_aw (
            .I_CNT      ( generate_rp_aw_credit[j].r_cnt_aw_credit_rx ),
            .I_ADV_EN   ( I_REQ_CRD_ADVERTISE_EN ),
            .I_RET_SEL  ( w_sel_aw ),
            .I_GRANT_MSG( w_msgcredit_cred_hs & (w_aou_msgcredit_rp==j[1:0]) & r_aou_misc_crdgrant_done ),
            .I_GRANT_CRD( w_crdtgrant_hs ),
            .O_IDX      ( best_index_aw[j] ),
            .O_ANY      ( w_any_aw[j] ),
            .O_CNT_NEXT ( generate_rp_aw_credit_next[j].w_cnt_aw_credit_rx_next )
        );

        logic [1:0] w_sel_ar;
        always_comb begin
            w_sel_ar[1] = I_AOU_RX_RREQVALID[j];
            w_sel_ar[0] = ~w_sel_ar[1];
        end
        AOU_RX_CRD_SEL #(
            .CNT_WD     ( CNT_RP_AR_MAX_CREDIT[j] ),
            .MAX_CREDIT ( RP_AR_MAX_CREDIT[j]     ),
            .RET_CNT    ( 2 ),
            .RET_G      ( {9'(AR_G), 9'd0} ),
            .TBL_CNT    ( 8 )
        ) u_crd_sel_ar (
            .I_CNT      ( generate_rp_ar_credit[j].r_cnt_ar_credit_rx ),
            .I_ADV_EN   ( I_REQ_CRD_ADVERTISE_EN ),
            .I_RET_SEL  ( w_sel_ar ),
            .I_GRANT_MSG( w_msgcredit_cred_hs & (w_aou_msgcredit_rp==j[1:0]) & r_aou_misc_crdgrant_done ),
            .I_GRANT_CRD( w_crdtgrant_hs ),
            .O_IDX      ( best_index_ar[j] ),
            .O_ANY      ( w_any_ar[j] ),
            .O_CNT_NEXT ( generate_rp_ar_credit_next[j].w_cnt_ar_credit_rx_next )
        );

        logic [6:0] w_sel_w;
        always_comb begin
            w_sel_w[1] = I_AOU_RX_WDATAVALID[j] & (I_AOU_RX_WDATA_DLENGTH[j] == 2'b00) & ~I_AOU_RX_WDATAF[j];
            w_sel_w[2] = I_AOU_RX_WDATAVALID[j] & (I_AOU_RX_WDATA_DLENGTH[j] == 2'b00) & I_AOU_RX_WDATAF[j];
            w_sel_w[3] = I_AOU_RX_WDATAVALID[j] & (I_AOU_RX_WDATA_DLENGTH[j] == 2'b01) & ~I_AOU_RX_WDATAF[j];
            w_sel_w[4] = I_AOU_RX_WDATAVALID[j] & (I_AOU_RX_WDATA_DLENGTH[j] == 2'b01) & I_AOU_RX_WDATAF[j];
            w_sel_w[5] = I_AOU_RX_WDATAVALID[j] & (I_AOU_RX_WDATA_DLENGTH[j] == 2'b10) & ~I_AOU_RX_WDATAF[j];
            w_sel_w[6] = I_AOU_RX_WDATAVALID[j] & (I_AOU_RX_WDATA_DLENGTH[j] == 2'b10) & I_AOU_RX_WDATAF[j];
            w_sel_w[0] = ~(|w_sel_w[6:1]);
        end
        AOU_RX_CRD_SEL #(
            .CNT_WD     ( CNT_RP_W_MAX_CREDIT[j] ),
            .MAX_CREDIT ( RP_W_MAX_CREDIT[j]     ),
            .RET_CNT    ( 7 ),
            .RET_G      ( {9'(WF1024b_G), 9'(W1024b_G), 9'(WF512b_G), 9'(W512b_G), 9'(WF256b_G), 9'(W256b_G), 9'd0} ),
            .TBL_CNT    ( 8 )
        ) u_crd_sel_w (
            .I_CNT      ( generate_rp_w_credit[j].r_cnt_w_credit_rx ),
            .I_ADV_EN   ( I_REQ_CRD_ADVERTISE_EN ),
            .I_RET_SEL  ( w_sel_w ),
            .I_GRANT_MSG( w_msgcredit_cred_hs & (w_aou_msgcredit_rp==j[1:0]) & r_aou_misc_crdgrant_done ),
            .I_GRANT_CRD( w_crdtgrant_hs ),
            .O_IDX      ( best_index_w[j] ),
            .O_ANY      ( w_any_w[j] ),
            .O_CNT_NEXT ( generate_rp_w_credit_next[j].w_cnt_w_credit_rx_next )
        );

        logic [3:0] w_sel_r;
        always_comb begin
            w_sel_r[1] = I_AOU_RX_RDATAVALID[j] & (I_AOU_RX_RDATA_DLENGTH[j] == 2'b00);
            w_sel_r[2] = I_AOU_RX_RDATAVALID[j] & (I_AOU_RX_RDATA_DLENGTH[j] == 2'b01);
            w_sel_r[3] = I_AOU_RX_RDATAVALID[j] & (I_AOU_RX_RDATA_DLENGTH[j] == 2'b10);
            w_sel_r[0] = ~(|w_sel_r[3:1]);
        end
        AOU_RX_CRD_SEL #(
            .CNT_WD     ( CNT_RP_R_MAX_CREDIT[j] ),
            .MAX_CREDIT ( RP_R_MAX_CREDIT[j]     ),
            .RET_CNT    ( 4 ),
            .RET_G      ( {9'(R1024b_G), 9'(R512b_G), 9'(R256b_G), 9'd0} ),
            .TBL_CNT    ( 8 )
        ) u_crd_sel_r (
            .I_CNT      ( generate_rp_r_credit[j].r_cnt_r_credit_rx ),
            .I_ADV_EN   ( I_RSP_CRD_ADVERTISE_EN ),
            .I_RET_SEL  ( w_sel_r ),
            .I_GRANT_MSG( w_msgcredit_cred_hs & (w_aou_msgcredit_rp==j[1:0]) & r_aou_misc_crdgrant_done ),
            .I_GRANT_CRD( w_crdtgrant_hs ),
            .O_IDX      ( best_index_r[j] ),
            .O_ANY      ( w_any_r[j] ),
            .O_CNT_NEXT ( generate_rp_r_credit_next[j].w_cnt_r_credit_rx_next )
        );

        logic [1:0] w_sel_b;
        always_comb begin
            w_sel_b[1] = I_AOU_RX_WRESPVALID[j];
            w_sel_b[0] = ~w_sel_b[1];
        end
        AOU_RX_CRD_SEL #(
            .CNT_WD     ( CNT_RP_B_MAX_CREDIT[j] ),
            .MAX_CREDIT ( RP_B_MAX_CREDIT[j]     ),
            .RET_CNT    ( 2 ),
            .RET_G      ( {9'(B_G), 9'd0} ),
            .TBL_CNT    ( 4 )
        ) u_crd_sel_b (
            .I_CNT      ( generate_rp_b_credit[j].r_cnt_b_credit_rx ),
            .I_ADV_EN   ( I_RSP_CRD_ADVERTISE_EN ),
            .I_RET_SEL  ( w_sel_b ),
            .I_GRANT_MSG( w_msgcredit_cred_hs & (w_aou_msgcredit_rp==j[1:0]) & r_aou_misc_crdgrant_done ),
            .I_GRANT_CRD( w_crdtgrant_hs ),
            .O_IDX      ( best_index_b[j] ),
            .O_ANY      ( w_any_b[j] ),
            .O_CNT_NEXT ( generate_rp_b_credit_next[j].w_cnt_b_credit_rx_next )
        );

    end

   if (RP_COUNT < 4) begin : GEN_UNUSED_ZERO
        for (genvar k = RP_COUNT; k < 4; k++) begin
            assign best_index_aw[k] = '0;
            assign best_index_ar[k] = '0;
            assign best_index_w[k]  = '0;
            assign best_index_r[k]  = '0;
            assign best_index_b[k]  = '0;
        end
    end

endgenerate

//-------------------------------------------------------------
genvar b;
generate
    for(b=0; b<RP_COUNT; b++) begin : GEN_CREDIT_NEXT_UPDATE
        always_ff @ (posedge I_CLK or negedge I_RESETN) begin
            if(~I_RESETN) begin
                generate_rp_aw_credit[b].r_cnt_aw_credit_rx <= 'd0;
            end else begin
                if(w_status_disable_rising_edge_detect) begin
                    generate_rp_aw_credit[b].r_cnt_aw_credit_rx <= 'd0;
                end else if (~I_STATUS_DISABLE)begin
                    if( (w_msgcredit_cred_hs & (w_aou_msgcredit_rp==b[1:0])) | w_crdtgrant_hs | I_AOU_RX_WREQVALID[b]) begin
                        generate_rp_aw_credit[b].r_cnt_aw_credit_rx <= generate_rp_aw_credit_next[b].w_cnt_aw_credit_rx_next;
                    end
                end
            end
        end

        always_ff @ (posedge I_CLK or negedge I_RESETN) begin
            if(~I_RESETN) begin
                generate_rp_ar_credit[b].r_cnt_ar_credit_rx <= 'd0;
            end else begin
                if(w_status_disable_rising_edge_detect) begin
                    generate_rp_ar_credit[b].r_cnt_ar_credit_rx <= 'd0;
                end else if (~I_STATUS_DISABLE)begin
                    if( (w_msgcredit_cred_hs & (w_aou_msgcredit_rp==b[1:0])) | w_crdtgrant_hs | I_AOU_RX_RREQVALID[b]) begin
                        generate_rp_ar_credit[b].r_cnt_ar_credit_rx <= generate_rp_ar_credit_next[b].w_cnt_ar_credit_rx_next;
                    end
                end
            end
        end

        always_ff @ (posedge I_CLK or negedge I_RESETN) begin
            if(~I_RESETN) begin
                generate_rp_w_credit[b].r_cnt_w_credit_rx <= 'd0;
            end else begin
                if(w_status_disable_rising_edge_detect) begin
                    generate_rp_w_credit[b].r_cnt_w_credit_rx <= 'd0;
                end else if (~I_STATUS_DISABLE)begin
                    if( (w_msgcredit_cred_hs & (w_aou_msgcredit_rp==b[1:0])) | w_crdtgrant_hs | I_AOU_RX_WDATAVALID[b]) begin
                        generate_rp_w_credit[b].r_cnt_w_credit_rx <= generate_rp_w_credit_next[b].w_cnt_w_credit_rx_next;
                    end
                end
            end
        end

        always_ff @ (posedge I_CLK or negedge I_RESETN) begin
            if(~I_RESETN) begin
                generate_rp_r_credit[b].r_cnt_r_credit_rx <= 'd0;
            end else begin
                if(w_status_disable_rising_edge_detect) begin
                    generate_rp_r_credit[b].r_cnt_r_credit_rx <= 'd0;
                end else if (~I_STATUS_DISABLE)begin
                    if( (w_msgcredit_cred_hs & (w_aou_msgcredit_rp==b[1:0])) | w_crdtgrant_hs | I_AOU_RX_RDATAVALID[b]) begin
                        generate_rp_r_credit[b].r_cnt_r_credit_rx <= generate_rp_r_credit_next[b].w_cnt_r_credit_rx_next;
                    end
                end
            end
        end


        always_ff @ (posedge I_CLK or negedge I_RESETN) begin
            if(~I_RESETN) begin
                generate_rp_b_credit[b].r_cnt_b_credit_rx <= 'd0;
            end else begin
                if(w_status_disable_rising_edge_detect) begin
                    generate_rp_b_credit[b].r_cnt_b_credit_rx <= 'd0;
                end else if (~I_STATUS_DISABLE)begin
                    if( (w_msgcredit_cred_hs & (w_aou_msgcredit_rp==b[1:0])) | w_crdtgrant_hs | I_AOU_RX_WRESPVALID[b]) begin
                        generate_rp_b_credit[b].r_cnt_b_credit_rx <= generate_rp_b_credit_next[b].w_cnt_b_credit_rx_next;
                    end
                end
            end
        end

    end
endgenerate


//-------------------------------------------------------------
always_comb begin
    for(int unsigned i = 0; i < RP_COUNT ; i=i+1) begin
        w_credit_en[i] = w_any_aw[i] | w_any_ar[i] | w_any_w[i] | w_any_r[i] | w_any_b[i];
    end
    for(int unsigned i = RP_COUNT; i < 4 ; i=i+1) begin
        w_credit_en[i] = 'd0;
    end
end

AOU_4X1_ARBITER u_aou_msgcredit_rp_4x1_arbiter (
    .I_CLK                              ( I_CLK  ),
    .I_RESETN                           ( I_RESETN  ),

    .I_REQ                              ( {w_credit_en[3], w_credit_en[2], w_credit_en[1], w_credit_en[0]} ),
    .I_ARB_EN                           ( r_aou_misc_crdgrant_done & O_AOU_MSGCREDIT_CRED_VALID & I_AOU_MSGCREDIT_CRED_READY),

    .O_GRANTED_AGENT                    ( {w_rp_credit_grant[3], w_rp_credit_grant[2], w_rp_credit_grant[1], w_rp_credit_grant[0]} )
);

always_comb begin
    case(w_rp_credit_grant)
        4'b0001:begin
            w_aou_msgcredit_wreqcred    =  r_aou_misc_crdgrant_done ? best_index_aw[0]  : 3'b000;
            w_aou_msgcredit_rreqcred    =  r_aou_misc_crdgrant_done ? best_index_ar[0]  : 3'b000;
            w_aou_msgcredit_wdatacred   =  r_aou_misc_crdgrant_done ? best_index_w[0]   : 3'b000;
            w_aou_msgcredit_rdatacred   =  r_aou_misc_crdgrant_done ? best_index_r[0]   : 3'b000;
            w_aou_msgcredit_wrespcred   =  r_aou_misc_crdgrant_done ? best_index_b[0]   : 2'b00;
            w_aou_msgcredit_rp          =  2'b00;
        end
        4'b0010:begin
            w_aou_msgcredit_wreqcred    =  r_aou_misc_crdgrant_done ? best_index_aw[1]  : 3'b000;
            w_aou_msgcredit_rreqcred    =  r_aou_misc_crdgrant_done ? best_index_ar[1]  : 3'b000;
            w_aou_msgcredit_wdatacred   =  r_aou_misc_crdgrant_done ? best_index_w[1]   : 3'b000;
            w_aou_msgcredit_rdatacred   =  r_aou_misc_crdgrant_done ? best_index_r[1]   : 3'b000;
            w_aou_msgcredit_wrespcred   =  r_aou_misc_crdgrant_done ? best_index_b[1]   : 2'b00;
            w_aou_msgcredit_rp          =  2'b01;
        end
        4'b0100:begin
            w_aou_msgcredit_wreqcred    =  r_aou_misc_crdgrant_done ? best_index_aw[2]  : 3'b000;
            w_aou_msgcredit_rreqcred    =  r_aou_misc_crdgrant_done ? best_index_ar[2]  : 3'b000;
            w_aou_msgcredit_wdatacred   =  r_aou_misc_crdgrant_done ? best_index_w[2]   : 3'b000;
            w_aou_msgcredit_rdatacred   =  r_aou_misc_crdgrant_done ? best_index_r[2]   : 3'b000;
            w_aou_msgcredit_wrespcred   =  r_aou_misc_crdgrant_done ? best_index_b[2]   : 2'b00;
            w_aou_msgcredit_rp          =  2'b10;
        end
        4'b1000:begin
            w_aou_msgcredit_wreqcred    =  r_aou_misc_crdgrant_done ? best_index_aw[3]  : 3'b000;
            w_aou_msgcredit_rreqcred    =  r_aou_misc_crdgrant_done ? best_index_ar[3]  : 3'b000;
            w_aou_msgcredit_wdatacred   =  r_aou_misc_crdgrant_done ? best_index_w[3]   : 3'b000;
            w_aou_msgcredit_rdatacred   =  r_aou_misc_crdgrant_done ? best_index_r[3]   : 3'b000;
            w_aou_msgcredit_wrespcred   =  r_aou_misc_crdgrant_done ? best_index_b[3]   : 2'b00;
            w_aou_msgcredit_rp          =  2'b11;
        end
        default: begin
            w_aou_msgcredit_wreqcred    =  3'b000;
            w_aou_msgcredit_rreqcred    =  3'b000;
            w_aou_msgcredit_wdatacred   =  3'b000;
            w_aou_msgcredit_rdatacred   =  3'b000;
            w_aou_msgcredit_wrespcred   =  2'b00;
            w_aou_msgcredit_rp          =  2'b00;
        end
    endcase
end

assign  O_AOU_MSGCREDIT_WREQCRED    = w_aou_msgcredit_wreqcred   ;
assign  O_AOU_MSGCREDIT_RREQCRED    = w_aou_msgcredit_rreqcred   ;
assign  O_AOU_MSGCREDIT_WDATACRED   = w_aou_msgcredit_wdatacred  ;
assign  O_AOU_MSGCREDIT_RDATACRED   = w_aou_msgcredit_rdatacred  ;
assign  O_AOU_MSGCREDIT_WRESPCRED   = w_aou_msgcredit_wrespcred  ;
// A MsgCredit header that advertises no credit names RP0. Without this gate the RP field
// follows the arbiter's parked grant (RP3 out of reset), which an RP_COUNT < 4 build does
// not implement.
assign  O_AOU_MSGCREDIT_RP          = (|{w_aou_msgcredit_wreqcred, w_aou_msgcredit_rreqcred,
                                         w_aou_msgcredit_wdatacred, w_aou_msgcredit_rdatacred,
                                         w_aou_msgcredit_wrespcred}) ? w_aou_msgcredit_rp : 2'b00;
assign  O_AOU_MSGCREDIT_CRED_VALID  = ~I_STATUS_DISABLE;
//-------------------------------------------------------------

assign  O_AOU_CRDTGRANT_WRESPCRED3  = w_crd_advertise_rising_edge_detect ? best_index_b[3]  : 2'b00;
assign  O_AOU_CRDTGRANT_RDATACRED3  = w_crd_advertise_rising_edge_detect ? best_index_r[3]  : 3'b000;
assign  O_AOU_CRDTGRANT_WDATACRED3  = w_crd_advertise_rising_edge_detect ? best_index_w[3]  : 3'b000;
assign  O_AOU_CRDTGRANT_RREQCRED3   = w_crd_advertise_rising_edge_detect ? best_index_ar[3] : 3'b000;
assign  O_AOU_CRDTGRANT_WREQCRED3   = w_crd_advertise_rising_edge_detect ? best_index_aw[3] : 3'b000;

assign  O_AOU_CRDTGRANT_WRESPCRED2  = w_crd_advertise_rising_edge_detect ? best_index_b[2]  : 2'b00;
assign  O_AOU_CRDTGRANT_RDATACRED2  = w_crd_advertise_rising_edge_detect ? best_index_r[2]  : 3'b000;
assign  O_AOU_CRDTGRANT_WDATACRED2  = w_crd_advertise_rising_edge_detect ? best_index_w[2]  : 3'b000;
assign  O_AOU_CRDTGRANT_RREQCRED2   = w_crd_advertise_rising_edge_detect ? best_index_ar[2] : 3'b000;
assign  O_AOU_CRDTGRANT_WREQCRED2   = w_crd_advertise_rising_edge_detect ? best_index_aw[2] : 3'b000;

assign  O_AOU_CRDTGRANT_WRESPCRED1  = w_crd_advertise_rising_edge_detect ? best_index_b[1]  : 2'b00;
assign  O_AOU_CRDTGRANT_RDATACRED1  = w_crd_advertise_rising_edge_detect ? best_index_r[1]  : 3'b000;
assign  O_AOU_CRDTGRANT_WDATACRED1  = w_crd_advertise_rising_edge_detect ? best_index_w[1]  : 3'b000;
assign  O_AOU_CRDTGRANT_RREQCRED1   = w_crd_advertise_rising_edge_detect ? best_index_ar[1] : 3'b000;
assign  O_AOU_CRDTGRANT_WREQCRED1   = w_crd_advertise_rising_edge_detect ? best_index_aw[1] : 3'b000;

assign  O_AOU_CRDTGRANT_WRESPCRED0  = w_crd_advertise_rising_edge_detect ? best_index_b[0]  : 2'b00;
assign  O_AOU_CRDTGRANT_RDATACRED0  = w_crd_advertise_rising_edge_detect ? best_index_r[0]  : 3'b000;
assign  O_AOU_CRDTGRANT_WDATACRED0  = w_crd_advertise_rising_edge_detect ? best_index_w[0]  : 3'b000;
assign  O_AOU_CRDTGRANT_RREQCRED0   = w_crd_advertise_rising_edge_detect ? best_index_ar[0] : 3'b000;
assign  O_AOU_CRDTGRANT_WREQCRED0   = w_crd_advertise_rising_edge_detect ? best_index_aw[0] : 3'b000;

assign  O_AOU_CRDTGRANT_VALID       = w_crd_advertise_rising_edge_detect;

endmodule
