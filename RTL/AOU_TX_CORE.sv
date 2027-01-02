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
//  Module     : AOU_TX_CORE
//  Version    : 1.00
//  Date       : 26-02-26
//  Author     : Soyoung Min, Jaeyun Lee, Hojun Lee, Kwanho Kim
//
// *****************************************************************************

`timescale 1ns/1ps

module AOU_TX_CORE
import packet_def_pkg::*;
#(
    parameter   RP_CNT              = 4,
    parameter   RP0_AXI_DATA_WD     = 512,
    parameter   RP1_AXI_DATA_WD     = 512,
    parameter   RP2_AXI_DATA_WD     = 512,
    parameter   RP3_AXI_DATA_WD     = 512,
    parameter   MAX_AXI_DATA_WD     = 1024,
    parameter   AXI_ADDR_WD         = 64,
    parameter   AXI_ID_WD           = 10,
    parameter   AXI_LEN_WD          = 8,
    localparam  RP0_AXI_STRB_WD     = RP0_AXI_DATA_WD / 8,
    localparam  RP1_AXI_STRB_WD     = RP1_AXI_DATA_WD / 8,
    localparam  RP2_AXI_STRB_WD     = RP2_AXI_DATA_WD / 8,
    localparam  RP3_AXI_STRB_WD     = RP3_AXI_DATA_WD / 8,
    localparam  MAX_AXI_STRB_WD     = MAX_AXI_DATA_WD / 8,

    parameter   FDI_IF_WD0          = 512,
    parameter   FDI_IF_WD1          = 512,

    // TX flit packer output stage. 0: the flit chunk is driven combinationally
    // from the flit buffer (current packing state). 1: the chunk is computed
    // from the look-ahead (next) packing state and registered before the FDI
    // output mux.
    parameter   TX_NXT_PACKING_EN   = 0,

    parameter   CNT_RP0_AW_MAX_CREDIT = 8,
    parameter   CNT_RP0_W_MAX_CREDIT  = 8,
    parameter   CNT_RP0_B_MAX_CREDIT  = 8,
    parameter   CNT_RP0_AR_MAX_CREDIT = 8,
    parameter   CNT_RP0_R_MAX_CREDIT  = 8,

    parameter   CNT_RP1_AW_MAX_CREDIT = 8,
    parameter   CNT_RP1_W_MAX_CREDIT  = 8,
    parameter   CNT_RP1_B_MAX_CREDIT  = 8,
    parameter   CNT_RP1_AR_MAX_CREDIT = 8,
    parameter   CNT_RP1_R_MAX_CREDIT  = 8,

    parameter   CNT_RP2_AW_MAX_CREDIT = 8,
    parameter   CNT_RP2_W_MAX_CREDIT  = 8,
    parameter   CNT_RP2_B_MAX_CREDIT  = 8,
    parameter   CNT_RP2_AR_MAX_CREDIT = 8,
    parameter   CNT_RP2_R_MAX_CREDIT  = 8,

    parameter   CNT_RP3_AW_MAX_CREDIT = 8,
    parameter   CNT_RP3_W_MAX_CREDIT  = 8,
    parameter   CNT_RP3_B_MAX_CREDIT  = 8,
    parameter   CNT_RP3_AR_MAX_CREDIT = 8,
    parameter   CNT_RP3_R_MAX_CREDIT  = 8,

    localparam  CNT_RP_AW_MAX_CREDIT_MAX = max4(CNT_RP0_AW_MAX_CREDIT, CNT_RP1_AW_MAX_CREDIT, CNT_RP2_AW_MAX_CREDIT, CNT_RP3_AW_MAX_CREDIT),
    localparam  CNT_RP_AR_MAX_CREDIT_MAX = max4(CNT_RP0_AR_MAX_CREDIT, CNT_RP1_AR_MAX_CREDIT, CNT_RP2_AR_MAX_CREDIT, CNT_RP3_AR_MAX_CREDIT),
    localparam  CNT_RP_W_MAX_CREDIT_MAX  = max4(CNT_RP0_W_MAX_CREDIT,  CNT_RP1_W_MAX_CREDIT,  CNT_RP2_W_MAX_CREDIT,  CNT_RP3_W_MAX_CREDIT),
    localparam  CNT_RP_R_MAX_CREDIT_MAX  = max4(CNT_RP0_R_MAX_CREDIT,  CNT_RP1_R_MAX_CREDIT,  CNT_RP2_R_MAX_CREDIT,  CNT_RP3_R_MAX_CREDIT),
    localparam  CNT_RP_B_MAX_CREDIT_MAX  = max4(CNT_RP0_B_MAX_CREDIT,  CNT_RP1_B_MAX_CREDIT,  CNT_RP2_B_MAX_CREDIT,  CNT_RP3_B_MAX_CREDIT),

    localparam  AOU_TX_AW_FIFO_DEPTH  = 2,
    localparam  AOU_TX_W_FIFO_DEPTH   = 2,
    localparam  AOU_TX_B_FIFO_DEPTH   = 2,
    localparam  AOU_TX_AR_FIFO_DEPTH  = 2,
    localparam  AOU_TX_R_FIFO_DEPTH   = 2,
    localparam  AOU_MISC_FIFO_DEPTH   = 2
)
(
    input  logic                                                I_CLK,
    input  logic                                                I_RESETN,

    //-----------------------------------------------------------------
    //  Interface for AXI RP0
    //-----------------------------------------------------------------
    input  logic    [RP_CNT-1:0][AXI_ID_WD-1:0]                 I_AOU_TX_AXI_AWID,
    input  logic    [RP_CNT-1:0][AXI_ADDR_WD-1:0]               I_AOU_TX_AXI_AWADDR,
    input  logic    [RP_CNT-1:0][AXI_LEN_WD-1:0]                I_AOU_TX_AXI_AWLEN,
    input  logic    [RP_CNT-1:0][2:0]                           I_AOU_TX_AXI_AWSIZE,
    input  logic    [RP_CNT-1:0][1:0]                           I_AOU_TX_AXI_AWBURST,
    input  logic    [RP_CNT-1:0]                                I_AOU_TX_AXI_AWLOCK,
    input  logic    [RP_CNT-1:0][3:0]                           I_AOU_TX_AXI_AWCACHE,
    input  logic    [RP_CNT-1:0][2:0]                           I_AOU_TX_AXI_AWPROT,
    input  logic    [RP_CNT-1:0][3:0]                           I_AOU_TX_AXI_AWQOS,
    input  logic    [RP_CNT-1:0][15:0]                          I_AOU_TX_AXI_AWUSER,
    input  logic    [RP_CNT-1:0]                                I_AOU_TX_AXI_AWVALID,
    output logic    [RP_CNT-1:0]                                O_AOU_TX_AXI_AWREADY,

    input  logic    [RP_CNT-1:0][MAX_AXI_DATA_WD-1:0]           I_AOU_TX_AXI_WDATA,
    input  logic    [RP_CNT-1:0][MAX_AXI_STRB_WD-1:0]           I_AOU_TX_AXI_WSTRB,
    input  logic    [RP_CNT-1:0]                                I_AOU_TX_AXI_WLAST,
    input  logic    [RP_CNT-1:0][1:0]                           I_AOU_TX_AXI_WDLEN,
    input  logic    [RP_CNT-1:0][15:0]                          I_AOU_TX_AXI_WUSER,
    input  logic    [RP_CNT-1:0]                                I_AOU_TX_AXI_WVALID,
    output logic    [RP_CNT-1:0]                                O_AOU_TX_AXI_WREADY,

    input  logic    [RP_CNT-1:0][AXI_ID_WD-1:0]                 I_AOU_TX_AXI_ARID,
    input  logic    [RP_CNT-1:0][AXI_ADDR_WD-1:0]               I_AOU_TX_AXI_ARADDR,
    input  logic    [RP_CNT-1:0][AXI_LEN_WD-1:0]                I_AOU_TX_AXI_ARLEN,
    input  logic    [RP_CNT-1:0][2:0]                           I_AOU_TX_AXI_ARSIZE,
    input  logic    [RP_CNT-1:0][1:0]                           I_AOU_TX_AXI_ARBURST,
    input  logic    [RP_CNT-1:0]                                I_AOU_TX_AXI_ARLOCK,
    input  logic    [RP_CNT-1:0][3:0]                           I_AOU_TX_AXI_ARCACHE,
    input  logic    [RP_CNT-1:0][2:0]                           I_AOU_TX_AXI_ARPROT,
    input  logic    [RP_CNT-1:0][3:0]                           I_AOU_TX_AXI_ARQOS,
    input  logic    [RP_CNT-1:0][15:0]                          I_AOU_TX_AXI_ARUSER,
    input  logic    [RP_CNT-1:0]                                I_AOU_TX_AXI_ARVALID,
    output logic    [RP_CNT-1:0]                                O_AOU_TX_AXI_ARREADY,

    input  logic    [RP_CNT-1:0][AXI_ID_WD-1:0]                 I_AOU_TX_AXI_BID_256,
    input  logic    [RP_CNT-1:0][1:0]                           I_AOU_TX_AXI_BRESP_256,
    input  logic    [RP_CNT-1:0][15:0]                          I_AOU_TX_AXI_BUSER_256,
    input  logic    [RP_CNT-1:0]                                I_AOU_TX_AXI_BVALID_256,
    output logic    [RP_CNT-1:0]                                O_AOU_TX_AXI_BREADY_256,

    input  logic    [RP_CNT-1:0][AXI_ID_WD-1:0]                 I_AOU_TX_AXI_BID_512,
    input  logic    [RP_CNT-1:0][1:0]                           I_AOU_TX_AXI_BRESP_512,
    input  logic    [RP_CNT-1:0][15:0]                          I_AOU_TX_AXI_BUSER_512,
    input  logic    [RP_CNT-1:0]                                I_AOU_TX_AXI_BVALID_512,
    output logic    [RP_CNT-1:0]                                O_AOU_TX_AXI_BREADY_512,

    input  logic    [RP_CNT-1:0][AXI_ID_WD-1:0]                 I_AOU_TX_AXI_BID_1024,
    input  logic    [RP_CNT-1:0][1:0]                           I_AOU_TX_AXI_BRESP_1024,
    input  logic    [RP_CNT-1:0][15:0]                          I_AOU_TX_AXI_BUSER_1024,
    input  logic    [RP_CNT-1:0]                                I_AOU_TX_AXI_BVALID_1024,
    output logic    [RP_CNT-1:0]                                O_AOU_TX_AXI_BREADY_1024,

    input  logic    [RP_CNT-1:0][AXI_ID_WD-1:0]                 I_AOU_TX_AXI_RID,
    input  logic    [RP_CNT-1:0][1:0]                           I_AOU_TX_AXI_RDLEN,
    input  logic    [RP_CNT-1:0][1023:0]                        I_AOU_TX_AXI_RDATA,
    input  logic    [RP_CNT-1:0][1:0]                           I_AOU_TX_AXI_RRESP,
    input  logic    [RP_CNT-1:0][15:0]                          I_AOU_TX_AXI_RUSER,
    input  logic    [RP_CNT-1:0]                                I_AOU_TX_AXI_RLAST,
    input  logic    [RP_CNT-1:0]                                I_AOU_TX_AXI_RVALID,
    output logic    [RP_CNT-1:0]                                O_AOU_TX_AXI_RREADY,

    //Interface for RX MsgCredit - header
    input  logic    [2:0]                                       I_AOU_MSGCREDIT_WREQCRED,
    input  logic    [2:0]                                       I_AOU_MSGCREDIT_RREQCRED,
    input  logic    [2:0]                                       I_AOU_MSGCREDIT_WDATACRED,
    input  logic    [2:0]                                       I_AOU_MSGCREDIT_RDATACRED,
    input  logic    [1:0]                                       I_AOU_MSGCREDIT_WRESPCRED,
    input  logic    [1:0]                                       I_AOU_MSGCREDIT_RP,
    input  logic                                                I_AOU_MSGCREDIT_CRED_VALID,
    output logic                                                O_AOU_MSGCREDIT_CRED_READY,

    // //Interface for Misc Message - Credit
    input  logic    [1:0]                                       I_AOU_CRDTGRANT_WRESPCRED3,
    input  logic    [1:0]                                       I_AOU_CRDTGRANT_WRESPCRED2,
    input  logic    [1:0]                                       I_AOU_CRDTGRANT_WRESPCRED1,
    input  logic    [1:0]                                       I_AOU_CRDTGRANT_WRESPCRED0,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_RDATACRED3,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_RDATACRED2,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_RDATACRED1,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_RDATACRED0,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_WDATACRED3,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_WDATACRED2,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_WDATACRED1,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_WDATACRED0,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_RREQCRED3,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_RREQCRED2,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_RREQCRED1,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_RREQCRED0,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_WREQCRED3,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_WREQCRED2,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_WREQCRED1,
    input  logic    [2:0]                                       I_AOU_CRDTGRANT_WREQCRED0,
    input  logic                                                I_AOU_CRDTGRANT_VALID,
    output logic                                                O_AOU_CRDTGRANT_READY,

    // Interface for Misc Message - Activation
    input  logic     [3:0]                                      I_AOU_ACTIVATION_OP,
    input  logic                                                I_AOU_ACTIVATION_PROP_REQ,
    input  logic                                                I_AOU_ACTIVATION_VALID,
    output logic                                                O_AOU_ACTIVATION_READY,
    // Profile announced per RP ({ProfileID, ProfileRev, ProfileOpt}, SFR
    // PROFILE_CFG_RPn: constant 0, the Basic Profile, in this design), sent in
    // granules 0-3 of the ActivateReq (AoU v0.8 Table "Activation Req Message
    // Format"); RPs beyond RP_CNT send 0.
    input  logic     [3:0][PROFILE_WD-1:0]                      I_AOU_PROFILE_CFG,

    // State for TX_CORE fifo
    output logic                                                O_AOU_TX_PENDING,
    output logic                                                O_AOU_TX_AXI_TR_PENDING,

    //Interface for TX Credit - credit input
    input  logic    [RP_CNT-1:0][CNT_RP_AW_MAX_CREDIT_MAX-1:0]  I_AOU_TX_WREQCRED,
    input  logic    [RP_CNT-1:0][CNT_RP_AR_MAX_CREDIT_MAX-1:0]  I_AOU_TX_RREQCRED,
    input  logic    [RP_CNT-1:0][CNT_RP_W_MAX_CREDIT_MAX -1:0]  I_AOU_TX_WDATACRED,
    input  logic    [RP_CNT-1:0][CNT_RP_R_MAX_CREDIT_MAX -1:0]  I_AOU_TX_RDATACRED,
    input  logic    [RP_CNT-1:0][CNT_RP_B_MAX_CREDIT_MAX -1:0]  I_AOU_TX_WRESPCRED,

    //Interface for TX Credit - transaction valid
    output logic    [RP_CNT-1:0]                                O_AOU_TX_WREQVALID,
    output logic    [RP_CNT-1:0]                                O_AOU_TX_RREQVALID,
    output logic    [RP_CNT-1:0]                                O_AOU_TX_WDATAVALID,
    output logic    [RP_CNT-1:0][1:0]                           O_AOU_TX_WDATA_DLENGTH,
    output logic    [RP_CNT-1:0]                                O_AOU_TX_WFDATA,
    output logic    [RP_CNT-1:0]                                O_AOU_TX_RDATAVALID,
    output logic    [RP_CNT-1:0][1:0]                           O_AOU_TX_RDATA_DLENGTH,
    output logic    [RP_CNT-1:0]                                O_AOU_TX_WRESPVALID,

    input  logic    [7:0]                                       I_AOU_TX_LP_MODE_THRESHOLD,
    input  logic                                                I_AOU_TX_LP_MODE,

    //Interface for FDI
    input  logic                                                I_FDI_PL_TRDY_0,
    output logic [FDI_IF_WD0-1:0]                               O_FDI_LP_DATA_0,
    output logic                                                O_FDI_LP_VALID_0,

`ifdef TWO_PHY
    input  logic                                                I_PHY_TYPE,

    input  logic                                                I_FDI_PL_TRDY_1,
    output logic [FDI_IF_WD1-1:0]                               O_FDI_LP_DATA_1,
    output logic                                                O_FDI_LP_VALID_1,

`endif

    input  logic                                                I_STATUS_DISABLED,
    input  logic                                                I_STATUS_ENABLED,
    input  logic [3:0][1:0]                                     I_RP_DEST_RP,
    input  logic [3:0]                                          I_PRIOR_RP_AXI_AXI_QOS_TO_NP,
    input  logic [3:0]                                          I_PRIOR_RP_AXI_AXI_QOS_TO_HP,
    input  logic [1:0]                                          I_PRIOR_RP_AXI_RP3_PRIOR,
    input  logic [1:0]                                          I_PRIOR_RP_AXI_RP2_PRIOR,
    input  logic [1:0]                                          I_PRIOR_RP_AXI_RP1_PRIOR,
    input  logic [1:0]                                          I_PRIOR_RP_AXI_RP0_PRIOR,
    input  logic [1:0]                                          I_PRIOR_RP_AXI_ARB_MODE,
    input  logic [15:0]                                         I_PRIOR_TIMER_TIMER_RESOLUTION,
    input  logic [15:0]                                         I_PRIOR_TIMER_TIMER_THRESHOLD,
    input  logic                                                I_TX_REQ_CREDIT_BLOCKn,
    input  logic                                                I_TX_RSP_CREDIT_BLOCKn        

);
// Flit-packing parameters derived from FDI data width.
//   "Active" width for packing = max(FDI_IF_WD0, FDI_IF_WD1) so both
//   single-PHY (WD1 defaults to 512) and two-PHY configurations select the
//   same packing pipeline depth as the original FDI_*B defines:
//     FDI_PACK_WD == 2048 -> 1-step pack (whole flit per cycle, 48 granules,
//                            from the same flit buffer)
//     FDI_PACK_WD == 1024 -> 2-step pack (half-flit at a time, 24 granules)
//     FDI_PACK_WD <= 512  -> 4-step pack (quarter-flit at a time, 12 granules)
// The packing state counts the chunks of the flit sent so far and wraps at
// FLIT_LAST_PACK_STATE (0 for the one-step packer, where it never moves).
localparam int FDI_PACK_WD           = (FDI_IF_WD0 > FDI_IF_WD1) ? FDI_IF_WD0 : FDI_IF_WD1;
localparam int FLIT_PACK_STATE_W     = (FDI_PACK_WD >= 1024) ? 1 : 2;
localparam int FLIT_PACK_GRANULE_CNT = (FDI_PACK_WD == 2048) ? 48 : (FDI_PACK_WD == 1024) ? 24 : 12;
localparam logic [FLIT_PACK_STATE_W-1:0] FLIT_LAST_PACK_STATE =
    (FDI_PACK_WD == 2048) ? '0 : {FLIT_PACK_STATE_W{1'b1}};

localparam RP0_NO_STRB_W_G_SIZE  = (RP0_AXI_DATA_WD == 256) ? WF256b_G  :
                                    (RP0_AXI_DATA_WD == 512) ? WF512b_G  :
                                    (RP0_AXI_DATA_WD == 1024)? WF1024b_G : 0;

localparam RP1_NO_STRB_W_G_SIZE  = (RP1_AXI_DATA_WD == 256) ? WF256b_G  :
                                    (RP1_AXI_DATA_WD == 512) ? WF512b_G  :
                                    (RP1_AXI_DATA_WD == 1024)? WF1024b_G : 0;

localparam RP2_NO_STRB_W_G_SIZE  = (RP2_AXI_DATA_WD == 256) ? WF256b_G  :
                                    (RP2_AXI_DATA_WD == 512) ? WF512b_G  :
                                    (RP2_AXI_DATA_WD == 1024)? WF1024b_G : 0;

localparam RP3_NO_STRB_W_G_SIZE  = (RP3_AXI_DATA_WD == 256) ? WF256b_G  :
                                    (RP3_AXI_DATA_WD == 512) ? WF512b_G  :
                                    (RP3_AXI_DATA_WD == 1024)? WF1024b_G : 0;

localparam int RP_AXI_DATA_WD [4] = '{RP0_AXI_DATA_WD, RP1_AXI_DATA_WD, RP2_AXI_DATA_WD, RP3_AXI_DATA_WD};
localparam int RP_AXI_STRB_WD [4] = '{RP0_AXI_STRB_WD, RP1_AXI_STRB_WD, RP2_AXI_STRB_WD, RP3_AXI_STRB_WD};
localparam int RP_NO_STRB_W_G_SIZE [4] = '{RP0_NO_STRB_W_G_SIZE, RP1_NO_STRB_W_G_SIZE, RP2_NO_STRB_W_G_SIZE, RP3_NO_STRB_W_G_SIZE};
localparam int RP_R_G_SIZE [4] = '{(RP0_AXI_DATA_WD == 1024) ? R1024b_G : (RP0_AXI_DATA_WD == 512) ? R512b_G : R256b_G,
                                   (RP1_AXI_DATA_WD == 1024) ? R1024b_G : (RP1_AXI_DATA_WD == 512) ? R512b_G : R256b_G,
                                   (RP2_AXI_DATA_WD == 1024) ? R1024b_G : (RP2_AXI_DATA_WD == 512) ? R512b_G : R256b_G,
                                   (RP3_AXI_DATA_WD == 1024) ? R1024b_G : (RP3_AXI_DATA_WD == 512) ? R512b_G : R256b_G};

// WriteData and ReadData messages that can enter the flit buffer per cycle (lanes), each from
// a different RP. Where the widest FDI is 128 bytes, a 24-granule step leaves every
// cycle, and one message of a narrow RP cannot fill it (a ReadData is 8 granules at
// 256 bits, 14 at 512; a WriteDataFull 7 or 14). A class then gets as many lanes as it
// takes for the messages of its narrowest RPs, one per RP, to fill a step: two for a
// 1024-bit RP beside a 256- or 512-bit one, three for 1024/512/256/256, none extra
// where every RP is 1024 bits wide. With a 64-byte or narrower FDI one message per
// class per cycle fills the 12-granule step and the extra lanes are not built.
// Where the widest FDI is 256 bytes, a whole 48-granule flit leaves every cycle, which
// no single message fills (a 1024-bit ReadData or WriteDataFull is 27 granules), so
// every build with more than one RP gets lanes by the same count: two for two 1024-bit
// RPs, four for 1024/512/256/512.
// The count is for every RP sending messages of its own port's width. A message's
// length is its own (ReadData follows the remote requester, WriteData the port the
// beat came from when the asymmetric RP mapping shares an RP between ports); the
// lanes carry whatever length comes, and only how full a step gets depends on it.
function automatic int unsigned lanes_to_fill(input bit rd);
    int unsigned g [4];
    int unsigned t, sum, n;
    for (int unsigned i = 0; i < 4; i++) g[i] = rd ? RP_R_G_SIZE[i] : RP_NO_STRB_W_G_SIZE[i];
    // narrowest first
    for (int unsigned i = 0; i < RP_CNT; i++) begin
        for (int unsigned j = i + 1; j < RP_CNT; j++) begin
            if (g[j] < g[i]) begin t = g[i]; g[i] = g[j]; g[j] = t; end
        end
    end
    sum = 0;
    n   = 0;
    for (int unsigned i = 0; i < RP_CNT; i++) begin
        if (sum < FLIT_PACK_GRANULE_CNT) begin
            sum = sum + g[i];
            n   = n + 1;
        end
    end
    return ((FDI_PACK_WD >= 1024) && (RP_CNT > 1)) ? n : 1;
endfunction
localparam int TX_W_LANES = lanes_to_fill(1'b0);
localparam int TX_R_LANES = lanes_to_fill(1'b1);
localparam int XW_N       = TX_W_LANES - 1;            // extra W lanes
localparam int XR_N       = TX_R_LANES - 1;            // extra R lanes
// A second WriteReq, ReadReq and WriteResp lane on the builds with extra data lanes.
// With single-beat transfers each write or read is one request (3 granules) or
// response (1) beside one data message, so one of each per cycle limits the link to
// one transfer per cycle: 64 B/cycle on 1024/512/256/256-bit RPs, where a 24-granule
// step holds about 1.4 single-beat writes or 1.7 reads. Two of each cover that, and
// cover two 1024-bit RPs on a 256-byte FDI (a 48-granule flit holds 1.6 single-beat
// writes of 30 granules). Four RPs on a 256-byte FDI could use more (their flit holds
// about 2.6 single-beat writes); they get two as well.
localparam int TX_S_LANES = ((TX_W_LANES > 1) || (TX_R_LANES > 1)) ? 2 : 1;
localparam int TX_AW_LANES = TX_S_LANES;
localparam int TX_AR_LANES = TX_S_LANES;
localparam int TX_B_LANES  = TX_S_LANES;
// A build whose widest FDI is 64 bytes and that has a 256-bit RP beside a wider one has one
// WriteData per cycle, and a 256-bit WriteData (7 or 8 granules) does not fill the 12-granule
// step that leaves every cycle, while a 512- or 1024-bit one (14 granules or more) does.
// There, under the Round-Robin arbitration,
// the write path lets the wider beats go first while the flit buffer is running low
// (w_tx_lane_ok), so that a long burst of the 256-bit RP does not empty the flit buffer while a
// wider RP's write waits behind it (AOU_AW_W_ALIGNER, W_LONG_FIRST). Under Port QoS and
// AXI QoS write data keeps the order of the granted AWs (AOU_TX_AXI_BUFFER holds the
// signal off). No message slot is added. A build with a single 32-byte PHY does not get it:
// a step takes two cycles there and a WriteData can enter in each, so a 256-bit burst alone
// fills the steps. The two-PHY 32/64-byte build keeps it whichever PHY is active.
// FDI_PACK_WD cannot tell the single 32-byte PHY apart, since FDI_IF_WD1 is 512 on every
// single-PHY build up to 64 bytes; there the PHY's own width is FDI_IF_WD0.
`ifdef TWO_PHY
localparam int FDI_WIDEST_WD = FDI_PACK_WD;
`else
localparam int FDI_WIDEST_WD = FDI_IF_WD0;
`endif
function automatic bit w_long_first();
    bit narrow, wide;
    narrow = 1'b0;
    wide   = 1'b0;
    for (int unsigned i = 0; i < RP_CNT; i++) begin
        if (RP_AXI_DATA_WD[i] == 256) narrow = 1'b1;
        else                          wide   = 1'b1;
    end
    return (FDI_WIDEST_WD == 512) && (TX_W_LANES == 1) && narrow && wide;
endfunction
localparam bit TX_W_LONG_FIRST = w_long_first();
localparam int XWL        = (XW_N > 0) ? XW_N : 1;     // port sizes
localparam int XRL        = (XR_N > 0) ? XR_N : 1;

// WriteData and ReadData messages a cycle can carry beyond the first of each (the extra
// lanes).
localparam int NX  = XW_N + XR_N;

// Granules of the longest WriteData a lane can carry: a beat can be as wide as the
// widest RP's port whatever the width of the RP it is sent on.
localparam int W_X_G = (MAX_AXI_DATA_WD == 1024) ? W1024b_G : (MAX_AXI_DATA_WD == 512) ? W512b_G : W256b_G;

localparam int QS_G  = AW_G * TX_AW_LANES + AR_G * TX_AR_LANES;    // the WriteReqs and ReadReqs of a cycle

// The flit buffer holds the granules that wait for the FDI, the first one out in slot 0.
// The chunk on offer to the FDI stage is always slots 0 to FLIT_PACK_GRANULE_CNT-1; when
// the stage takes it, every slot copies the slot one chunk above it. r_buf_fill is the
// number of the first free slot.
//
// Builds with one message per class per cycle (no extra lanes: every 64- and 32-byte
// FDI, every single RP, and a 128-byte FDI whose RPs are all 1024 bits wide) admit a
// message only while it would start below a limit: one flit on a 256-byte FDI, two FDI
// cycles on the narrower ones (g_buf_admit below). What does not fit waits at the
// arbiters, where the QoS order is decided, and the flit buffer needs only the limit less
// one slot plus the longest entry that can start there: the longest WriteData of the
// widest port, a 1024-bit ReadData (a ReadData follows the remote requester, so any
// build can send one), or the short messages of one cycle. The depth follows from the
// message sizes; it is 77 slots with a 1024-bit port on a 256- or 128-byte FDI and 50 on
// the default build.
//
// Builds with extra lanes check the room for all the messages on offer in a cycle and
// keep 128 slots, a fixed number: a side's messages of one cycle must fit it alone (at
// most 102 and 110 granules), and the TX buffer limits its lanes to it.
localparam bit BUF_ADMIT     = (NX == 0);
localparam int ADM_LIMIT     = (FDI_PACK_WD == 2048) ? FLIT_PACK_GRANULE_CNT : 2 * FLIT_PACK_GRANULE_CNT;
localparam int SHORT_G       = QS_G + B_G * TX_B_LANES + CRDTGRANT_G;
localparam int ADM_DATA_G    = (W_X_G > R1024b_G) ? W_X_G : R1024b_G;
localparam int ADM_MAX_ENTRY = (ADM_DATA_G > SHORT_G) ? ADM_DATA_G : SHORT_G;
localparam int BUF_DEPTH     = BUF_ADMIT ? (ADM_LIMIT - 1 + ADM_MAX_ENTRY) : 128;
localparam int BUF_CNT       = $clog2(BUF_DEPTH+1);
localparam int CHUNK_CNT     = $clog2(FLIT_PACK_GRANULE_CNT+1);     // bits of a count of the granules of one chunk

logic [1:0] w_aou_fifo_ar_rp, w_aou_fifo_r_rp, w_aou_fifo_aw_rp, w_aou_fifo_w_rp, w_aou_fifo_b_rp;

logic   [AXI_ID_WD-1:0]         w_aou_fifo_awid;
logic   [AXI_ADDR_WD-1:0]       w_aou_fifo_awaddr;
logic   [AXI_LEN_WD-1:0]        w_aou_fifo_awlen;
logic   [2:0]                   w_aou_fifo_awsize;
logic                           w_aou_fifo_awlock;
logic   [3:0]                   w_aou_fifo_awcache;
logic   [2:0]                   w_aou_fifo_awprot;
logic   [3:0]                   w_aou_fifo_awqos;
logic                           w_aou_fifo_awvalid;
logic                           w_aou_fifo_awready;

logic   [MAX_AXI_DATA_WD-1:0]   w_aou_fifo_wdata;
logic   [MAX_AXI_STRB_WD-1:0]   w_aou_fifo_wstrb;
logic                           w_aou_fifo_wstrb_full;
logic   [1:0]                   w_aou_fifo_wdlen;
logic                           w_aou_fifo_wlast;
logic                           w_aou_fifo_wvalid;
logic                           w_aou_fifo_wready;

logic   [AXI_ID_WD-1:0]         w_aou_fifo_arid;
logic   [AXI_ADDR_WD-1:0]       w_aou_fifo_araddr;
logic   [AXI_LEN_WD-1:0]        w_aou_fifo_arlen;
logic   [2:0]                   w_aou_fifo_arsize;
logic                           w_aou_fifo_arlock;
logic   [3:0]                   w_aou_fifo_arcache;
logic   [2:0]                   w_aou_fifo_arprot;
logic   [3:0]                   w_aou_fifo_arqos;
logic                           w_aou_fifo_arvalid;
logic                           w_aou_fifo_arready;

logic    [AXI_ID_WD-1:0]        w_aou_fifo_bid;
logic    [1:0]                  w_aou_fifo_bresp;
logic                           w_aou_fifo_bvalid;
logic                           w_aou_fifo_bready;

logic    [AXI_ID_WD-1:0]        w_aou_fifo_rid;
logic    [1024-1:0]             w_aou_fifo_rdata;
logic    [1:0]                  w_aou_fifo_rresp;
logic                           w_aou_fifo_rlast;
logic    [1:0]                  w_aou_fifo_rdlen;
logic                           w_aou_fifo_rvalid;
logic                           w_aou_fifo_rready;

// Extra lanes of the W and R entries on offer (TX_W_LANES, TX_R_LANES > 1), taken with the entry.
logic    [XWL-1:0][1:0]             w_aou_fifo_w_x_wdlen;
logic    [XWL-1:0][40*W1024b_G-1:0] w_aou_fifo_w_x_message;
logic    [XWL-1:0]                  w_aou_fifo_w_x_wstrb_full;
logic    [XWL-1:0]                  w_aou_fifo_w_x_valid;
logic    [XRL-1:0][1:0]             w_aou_fifo_r_x_rdlen;
logic    [XRL-1:0][40*R1024b_G-1:0] w_aou_fifo_r_x_message;
logic    [XRL-1:0]                  w_aou_fifo_r_x_valid;
logic                               w_tx_lane_ok;
// Second WriteReq, ReadReq and WriteResp of the entries on offer, taken with the entry.
logic    [40*AW_G-1:0]              w_aou_fifo_aw_x_message;
logic                               w_aou_fifo_aw_x_valid;
logic    [40*AR_G-1:0]              w_aou_fifo_ar_x_message;
logic                               w_aou_fifo_ar_x_valid;
logic    [40*B_G-1:0]               w_aou_fifo_b_x_message;
logic                               w_aou_fifo_b_x_valid;
logic    [XWL-1:0]                  w_x_valid_w_port;
logic    [XRL-1:0]                  w_x_valid_r_port;

// Builds without extra lanes take nothing from the lane ports.
if (XW_N > 0) begin : g_w_lane_ports
    assign w_aou_fifo_w_x_valid = w_x_valid_w_port;
end else begin : g_no_w_lane_ports
    assign w_aou_fifo_w_x_valid = '0;
end
if (XR_N > 0) begin : g_r_lane_ports
    assign w_aou_fifo_r_x_valid = w_x_valid_r_port;
end else begin : g_no_r_lane_ports
    assign w_aou_fifo_r_x_valid = '0;
end

logic    [40*2-1:0]             w_misc_crdtgrant_message;
logic    [56-1:0]               w_misc_crdtgrant_payload;
logic                           w_misc_crdtgrant_fifo_valid;
logic                           w_misc_crdtgrant_fifo_ready;

logic    [40*ACT_REQ_G-1:0]     w_misc_activate_message;
logic    [3:0]                  w_misc_activation_op;
logic                           w_misc_activation_prop_req;
logic                           w_misc_activation_is_req;   // the 4-granule ActivateReq
logic                           w_misc_activation_valid;
logic                           w_misc_activation_ready;

// The request side may enter the flit buffer: its credit block is open and no Activation
// message is in the flit being packed (assigned below, with r_act_in_flight). Everything
// that places or counts the WriteReq, WriteData and ReadReq uses this in place of the
// credit block alone, so a held request side is treated like a blocked one.
logic                           w_tx_req_open;

logic                           w_aou_tx_axi_hs;
logic    [RP_CNT-1:0]           w_aou_tx_b_fifo_svalid;
integer unsigned i, j;

logic   w_aou_fifo_ar_hs;
logic   w_aou_fifo_aw_hs;
logic   w_aou_fifo_w_hs;
logic   w_aou_fifo_b_hs;
logic   w_aou_fifo_r_hs;
logic   w_aou_fifo_misc_crd_hs;
logic   w_aou_fifo_misc_act_hs;

logic  [RP_CNT-1:0] w_aou_tx_aw_hs     ;
logic  [RP_CNT-1:0] w_aou_tx_w_hs      ;
logic  [RP_CNT-1:0] w_aou_tx_b_256_hs  ;
logic  [RP_CNT-1:0] w_aou_tx_b_512_hs  ;
logic  [RP_CNT-1:0] w_aou_tx_b_1024_hs ;
logic  [RP_CNT-1:0] w_aou_tx_ar_hs     ;
logic  [RP_CNT-1:0] w_aou_tx_r_hs      ;


assign  w_aou_fifo_aw_hs        = w_aou_fifo_awvalid && w_aou_fifo_awready;
assign  w_aou_fifo_w_hs         = w_aou_fifo_wvalid && w_aou_fifo_wready;
assign  w_aou_fifo_b_hs         = w_aou_fifo_bvalid && w_aou_fifo_bready;
assign  w_aou_fifo_ar_hs        = w_aou_fifo_arvalid && w_aou_fifo_arready;
assign  w_aou_fifo_r_hs         = w_aou_fifo_rvalid && w_aou_fifo_rready;

assign  w_aou_fifo_misc_crd_hs      = w_misc_crdtgrant_fifo_valid && w_misc_crdtgrant_fifo_ready;
assign  w_aou_fifo_misc_act_hs      = w_misc_activation_valid && w_misc_activation_ready;

always_comb begin
    for (int unsigned i = 0; i < RP_CNT ; i++) begin
        w_aou_tx_aw_hs     [i] = I_AOU_TX_AXI_AWVALID     [i]  && O_AOU_TX_AXI_AWREADY      [i];
        w_aou_tx_w_hs      [i] = I_AOU_TX_AXI_WVALID      [i]  && O_AOU_TX_AXI_WREADY       [i];
        w_aou_tx_b_256_hs  [i] = I_AOU_TX_AXI_BVALID_256  [i]  && O_AOU_TX_AXI_BREADY_256   [i];
        w_aou_tx_b_512_hs  [i] = I_AOU_TX_AXI_BVALID_512  [i]  && O_AOU_TX_AXI_BREADY_512   [i];
        w_aou_tx_b_1024_hs [i] = I_AOU_TX_AXI_BVALID_1024 [i]  && O_AOU_TX_AXI_BREADY_1024  [i];
        w_aou_tx_ar_hs     [i] = I_AOU_TX_AXI_ARVALID     [i]  && O_AOU_TX_AXI_ARREADY      [i];
        w_aou_tx_r_hs      [i] = I_AOU_TX_AXI_RVALID      [i]  && O_AOU_TX_AXI_RREADY       [i];
    end
end


assign  w_aou_tx_axi_hs = ((|w_aou_tx_aw_hs) || (|w_aou_tx_w_hs) || (|w_aou_tx_b_256_hs) || (|w_aou_tx_b_512_hs) ||
                        (|w_aou_tx_b_1024_hs) || (|w_aou_tx_ar_hs) || (|w_aou_tx_r_hs));

logic       r_tx_activation_valid;

//4 stage for FDI_32B/64B & 2 stage for FDI_128B
typedef logic [FLIT_PACK_STATE_W-1:0] flit_packing_state_t;

flit_packing_state_t r_flit_packing_state;
flit_packing_state_t nxt_flit_packing_state;

//reg
logic [40-1:0]                   r_granule_buffer [BUF_DEPTH-1:0];          // granules, slot 0 first out
logic                            r_msgstart_buffer [BUF_DEPTH-1:0];
logic [40-1:0]                   nxt_granule_buffer [BUF_DEPTH-1:0];
logic                            nxt_msgstart_buffer [BUF_DEPTH-1:0];
logic [BUF_CNT-1:0]              r_buf_fill;                                // number of the first free slot
logic [BUF_CNT-1:0]              nxt_buf_fill;


logic [40*AW_G-1:0]              w_writereq_message;
logic [40*W1024b_G-1:0]          w_writedata_message;
logic [40*B_G-1:0]               w_writeresp_message;
logic [40*AR_G-1:0]              w_readreq_message;
logic [40*R1024b_G-1:0]          w_readdata1024b_message;

logic     [40*AW_G-1:0]          w_aou_tx_m_axi_aw_message;
logic     [40*W1024b_G-1:0]      w_aou_tx_m_axi_w_message;
logic     [40*B_G-1:0]           w_aou_tx_m_axi_b_message;
logic     [40*R1024b_G-1:0]      w_aou_tx_m_axi_r_message;
logic     [40*AR_G-1:0]          w_aou_tx_m_axi_ar_message;


logic [40*ACT_REQ_G-1:0]    w_misc_activate_message_byteswap;
logic [40*2-1:0]            w_misc_crdtgrant_message_byteswap;
logic [3:0][PROFILE_WD-1:0] w_profile_cfg;              // I_AOU_PROFILE_CFG, 0 for absent RPs

logic [RP_CNT-1:0][40*W1024b_G-1:0 ]  w_writedata_message_rp;
logic [RP_CNT-1:0][40*WF1024b_G-1:0]  w_writedata_wo_strb_message_rp;


logic                       w_flit_fifo_valid;
logic                       w_flit_fifo_ready;
logic                       w_flit_fifo_chunk_partial;
logic                       w_flit_fifo_lower_taken;
logic                       w_flit_fifo_chunk_partial_nxt;

logic                       w_buf_ready;

// Where this cycle's messages are written.
//
// The FDI stage takes the chunk on offer at the clock edge that writes this cycle's
// messages, so the messages are written behind what is left once the chunk has gone
// (w_fill_base). Without a take they are written at the fill.
//
// On a half-width PHY a chunk goes out as two halves, and once its lower half has gone
// its content must not change until the upper half goes (the chunk is frozen). A frozen
// chunk with fewer granules than a whole chunk stays as it is, and the buffer moves by a
// whole chunk when it leaves, so a message that enters meanwhile is written from the
// next chunk's first slot on. The slots left empty in between hold zero; r_gap counts
// them, and the fill counts them too, until the chunk leaves.
logic                       w_take;             // the FDI stage takes the chunk on offer
logic                       w_freeze_now;       // the chunk on offer is frozen, or freezes at this clock edge
logic [BUF_CNT-1:0]         w_fill_base;        // the fill once a chunk has gone
logic [BUF_CNT-1:0]         w_fill_room;        // first slot a message may use without a take
logic [BUF_CNT-1:0]         w_wpos;             // first slot written this cycle
logic [CHUNK_CNT-1:0]       r_gap;              // empty slots inside a frozen chunk that is not full; 0 otherwise
logic [BUF_CNT-1:0]         w_buf_waiting;      // granules not yet sent
logic                       w_enter_any;        // a message enters the flit buffer in this cycle
logic [BUF_CNT-1:0]         w_enter_end;        // the fill behind this cycle's messages

assign w_take        = w_flit_fifo_valid && w_flit_fifo_ready;
assign w_freeze_now  = w_flit_fifo_chunk_partial || w_flit_fifo_lower_taken;
assign w_fill_base   = (r_buf_fill > BUF_CNT'(FLIT_PACK_GRANULE_CNT)) ? BUF_CNT'(r_buf_fill - BUF_CNT'(FLIT_PACK_GRANULE_CNT))
                                                                     : '0;
assign w_fill_room   = (w_freeze_now && (r_buf_fill < BUF_CNT'(FLIT_PACK_GRANULE_CNT))) ? BUF_CNT'(FLIT_PACK_GRANULE_CNT)
                                                                                      : r_buf_fill;
assign w_wpos        = w_take ? w_fill_base : w_fill_room;
assign w_buf_waiting = BUF_CNT'(r_buf_fill - BUF_CNT'(r_gap));
assign w_enter_any   = w_aou_fifo_misc_crd_hs | w_aou_fifo_misc_act_hs | w_aou_fifo_r_hs | w_aou_fifo_ar_hs
                     | w_aou_fifo_b_hs | w_aou_fifo_w_hs | w_aou_fifo_aw_hs;


//assume maximum granule is not larger than 64
logic [5:0]  w_rdata_granule_size;
logic [5:0]  w_wdata_granule_size;

// Granules of a WriteData or ReadData message, from its length code (DLENGTH) and, for
// WriteData, whether it is a WriteDataFull (no strobes). 0 for a code no message uses.
function automatic logic [5:0] f_w_granules(input logic [1:0] dlen, input logic strb_full);
    case (dlen)
        2'b00:   return strb_full ? 6'(WF256b_G)  : 6'(W256b_G);
        2'b01:   return strb_full ? 6'(WF512b_G)  : 6'(W512b_G);
        2'b10:   return strb_full ? 6'(WF1024b_G) : 6'(W1024b_G);
        default: return 6'd0;
    endcase
endfunction

function automatic logic [5:0] f_r_granules(input logic [1:0] dlen);
    case (dlen)
        2'b00:   return 6'(R256b_G);
        2'b01:   return 6'(R512b_G);
        2'b10:   return 6'(R1024b_G);
        default: return 6'd0;
    endcase
endfunction

assign w_rdata_granule_size = f_r_granules(w_aou_fifo_rdlen);
assign w_wdata_granule_size = f_w_granules(w_aou_fifo_wdlen, w_aou_fifo_wstrb_full);

// The messages on offer to the flit buffer this cycle, and their granules. Everything here
// comes from the FIFO heads (valid and data), never from a ready, and it is formed
// once: the room checks and the writers below both work from it.
//
// The request side is the WriteReqs, ReadReqs and WriteData; the response side is the
// WriteResps and ReadData. On the builds with extra lanes all messages of a side leave
// their FIFOs under one ready, so a side enters the flit buffer whole or not at all. On
// the builds with one message per class the short messages (WriteReq, ReadReq,
// WriteResp, CrdtGrant), the WriteData and the ReadData are admitted apart
// (g_buf_admit). Either way, where each message lands follows from the write position,
// these sizes and which of them enter. A second WriteReq, ReadReq or WriteResp, or an
// extra WriteData or ReadData lane, is on offer only beside lane 0 of its class
// (AOU_TX_AXI_BUFFER gates their valids so).
logic [TX_W_LANES-1:0][5:0]             w_wl_g;     // granules of each WriteData lane, lane 0 first; 0: none on offer
logic [TX_R_LANES-1:0][5:0]             w_rl_g;     // the same for the ReadData lanes
logic [TX_W_LANES-1:0][40*W_X_G-1:0]    w_wl_msg;
logic [TX_R_LANES-1:0][40*R1024b_G-1:0] w_rl_msg;

always_comb begin
    w_wl_g[0]   = w_aou_fifo_wvalid ? w_wdata_granule_size : 6'd0;
    w_wl_msg[0] = w_writedata_message[40*W_X_G-1:0];
    for (int unsigned k = 0; k < XW_N; k++) begin
        // A WriteData is as long as its own beat (its DLENGTH), whatever its RP's width.
        w_wl_g[k+1]   = w_aou_fifo_w_x_valid[k] ? f_w_granules(w_aou_fifo_w_x_wdlen[k], w_aou_fifo_w_x_wstrb_full[k])
                                                : 6'd0;
        w_wl_msg[k+1] = w_aou_fifo_w_x_message[k][40*W_X_G-1:0];
    end
    w_rl_g[0]   = w_aou_fifo_rvalid ? w_rdata_granule_size : 6'd0;
    w_rl_msg[0] = w_readdata1024b_message;
    for (int unsigned k = 0; k < XR_N; k++) begin
        w_rl_g[k+1]   = w_aou_fifo_r_x_valid[k] ? f_r_granules(w_aou_fifo_r_x_rdlen[k]) : 6'd0;
        w_rl_msg[k+1] = w_aou_fifo_r_x_message[k];
    end
end

logic [BUF_CNT-1:0]                    w_ar_g;     // granules on offer: the ReadReqs
logic [BUF_CNT-1:0]                    w_q_short;  //   the WriteReqs and ReadReqs
logic [BUF_CNT-1:0]                    w_s_short;  //   the WriteResps
logic [TX_W_LANES-1:0][BUF_CNT-1:0]    w_wl_off;   // granules of the request side ahead of each WriteData lane
logic [TX_R_LANES-1:0][BUF_CNT-1:0]    w_rl_off;   // granules of the response side ahead of each ReadData lane

// A lane's place within its side is a running sum over the lanes before it.
always_comb begin
    logic [BUF_CNT-1:0]      off;
    w_ar_g    = (w_aou_fifo_arvalid ? BUF_CNT'(AR_G) : '0) + (w_aou_fifo_ar_x_valid ? BUF_CNT'(AR_G) : '0);
    w_q_short = (w_aou_fifo_awvalid ? BUF_CNT'(AW_G) : '0) + (w_aou_fifo_aw_x_valid ? BUF_CNT'(AW_G) : '0) + w_ar_g;
    w_s_short = (w_aou_fifo_bvalid  ? BUF_CNT'(B_G)  : '0) + (w_aou_fifo_b_x_valid  ? BUF_CNT'(B_G)  : '0);
    off  = w_q_short;
    for (int unsigned k = 0; k < TX_W_LANES; k++) begin
        w_wl_off[k] = off;
        off         = off + BUF_CNT'(w_wl_g[k]);
    end
    off  = w_s_short;
    for (int unsigned k = 0; k < TX_R_LANES; k++) begin
        w_rl_off[k] = off;
        off         = off + BUF_CNT'(w_rl_g[k]);
    end
end

// Each side's total, which the room check of the builds with extra lanes waits for, is
// summed apart from that as a tree (there are at most four lanes, one per RP), so it
// settles in three additions however many lanes the build has. The builds with one
// message per class admit each class on its own size and have no use for it.
if (!BUF_ADMIT) begin : g_side_tot
    logic [BUF_CNT-1:0] w_q_tot;    // granules on offer: the whole request side
    logic [BUF_CNT-1:0] w_s_tot;    //   the whole response side

    always_comb begin
        logic [3:0][BUF_CNT-1:0] wl_g, rl_g;
        wl_g = '0;
        rl_g = '0;
        for (int unsigned k = 0; k < TX_W_LANES; k++) wl_g[k] = BUF_CNT'(w_wl_g[k]);
        for (int unsigned k = 0; k < TX_R_LANES; k++) rl_g[k] = BUF_CNT'(w_rl_g[k]);
        w_q_tot = ((wl_g[0] + wl_g[1]) + (wl_g[2] + wl_g[3])) + w_q_short;
        w_s_tot = ((rl_g[0] + rl_g[1]) + (rl_g[2] + rl_g[3])) + w_s_short;
    end
end

// A 256-byte FDI with lanes checks the room per side (g_buf_room_sides below).
localparam bit BUF_ROOM_SIDES = (FDI_PACK_WD == 2048) && (NX > 0);

if (BUF_ROOM_SIDES) begin : g_buf_room_sides
    // Room on a 256-byte FDI with lanes: for the messages on offer this cycle only,
    // as on the other lane builds (g_buf_room_valid), with two differences.
    //
    // 1. The flit that leaves in this cycle counts as room: the packer reads the flit
    //    from the registered flit buffer, the FDI stage takes it at the clock edge that
    //    writes the new messages, and those are written behind what is left (w_wpos).
    //    With w_flit_fifo_ready high the flit takes all the flit buffer holds up to 48
    //    granules (the packer offers a flit whenever the buffer is not empty), so
    //    w_buf_left is what is still there after the edge, and it is where the messages
    //    are written; with it low nothing leaves. Without this the flit buffer, which
    //    drains 48 granules a cycle, shuts every few cycles on entries of 54 to 60
    //    granules, and the flit after is short.
    //
    // 2. The room is checked per side, the request side (WriteReq, WriteData, ReadReq)
    //    and the response side (WriteResp, ReadData), instead of all or nothing. The lanes
    //    of both sides in one cycle can need more than the 128-granule flit buffer: 60 granules
    //    of WriteData and 54 of ReadData on two 1024-bit RPs with up to 16 of requests,
    //    responses and CrdtGrant, 68 and up to 108 on RPs of 1024/512/256/512 bits. One
    //    check over everything could then never pass. Each side alone always fits an
    //    empty flit buffer (at most 102 granules of requests and WriteData, 110 of responses and
    //    ReadData, for any RP widths; the assertion below watches it), so:
    //    - when everything on offer fits, everything enters;
    //    - otherwise the side whose turn it is enters as soon as it fits, and the other
    //      side waits. The turn passes to the other side whenever the side that has it
    //      puts a message in the flit buffer, so neither side waits for more than one entry of
    //      the other once the flit buffer has room. The side with the turn always gets its room:
    //      nothing else enters meanwhile and the FDI drains the flit buffer.
    //    A side that has nothing to send, or that is held by its credit block, counts as
    //    needing nothing, so it never holds the other side out while it keeps the turn.
    //    The CrdtGrant (2 granules) enters with the side that has the turn.
    //
    // The Activation message enters in a cycle of its own (every other pop waits for
    // it), so it gets room for its own four granules, not for the messages on offer,
    // which together may never fit.
    //
    // The sizes come from the FIFO heads (valid and data), never from a ready, so there
    // is no loop through the pop. w_flit_fifo_ready is the registered ready of the FDI
    // stage and gates the pops already.
    logic [BUF_CNT-1:0] w_buf_left;         // granules still there once this cycle's flit has left
    logic [8:0]          w_offer_q;         // granules on offer: request side
    logic [8:0]          w_offer_s;         //                    response side
    logic [8:0]          w_need_q;          // the same, 0 for a side its credit block holds
    logic [8:0]          w_need_s;
    logic [8:0]          w_need_c;          // CrdtGrant
    logic                w_fit_all;
    logic                w_fit_q;
    logic                w_fit_s;
    logic                r_turn_s;          // the response side has the turn
    logic                w_buf_ready_q;    // room for the request side
    logic                w_buf_ready_s;    //          the response side
    logic                w_buf_ready_c;    //          the CrdtGrant

    assign w_buf_left = !w_flit_fifo_ready ? r_buf_fill
                      : (r_buf_fill < BUF_CNT'(FLIT_PACK_GRANULE_CNT)) ? '0
                      : BUF_CNT'(r_buf_fill - BUF_CNT'(FLIT_PACK_GRANULE_CNT));
    assign w_offer_q = 9'(g_side_tot.w_q_tot);
    assign w_offer_s = 9'(g_side_tot.w_s_tot);
    assign w_need_q = w_tx_req_open ? w_offer_q : 9'd0;
    assign w_need_s = I_TX_RSP_CREDIT_BLOCKn ? w_offer_s : 9'd0;
    assign w_need_c = w_misc_crdtgrant_fifo_valid ? 9'd2 : 9'd0;

    // The room once this cycle's flit has left comes from the fill and the registered
    // ready of the FDI stage only, so it is formed beside the sums of the sizes on offer
    // and meets them in one compare per case: the fill is not part of the chain of
    // additions.
    logic [8:0]          w_room;

    assign w_room    = 9'(BUF_DEPTH) - 9'(w_buf_left);
    assign w_fit_all = ((w_need_q + w_need_c) + w_need_s) < w_room;
    assign w_fit_q   = (w_need_q + w_need_c) < w_room;
    assign w_fit_s   = (w_need_s + w_need_c) < w_room;

    assign w_buf_ready_q = w_fit_all || (!r_turn_s && w_fit_q);
    assign w_buf_ready_s = w_fit_all || ( r_turn_s && w_fit_s);
    assign w_buf_ready_c = w_fit_all || ( r_turn_s ? w_fit_s : w_fit_q);
    assign w_buf_ready = 9'(ACT_REQ_G) < w_room;

    always_ff @ (posedge I_CLK or negedge I_RESETN) begin
        if (!I_RESETN) begin
            r_turn_s <= 1'b0;
        end else if (r_turn_s ? (w_aou_fifo_b_hs || w_aou_fifo_r_hs)
                              : (w_aou_fifo_aw_hs || w_aou_fifo_w_hs || w_aou_fifo_ar_hs)) begin
            r_turn_s <= !r_turn_s;
        end
    end

`ifdef ASSERTION_ON
// synopsys translate_off
    // Each side's messages on offer in one cycle, with a CrdtGrant, need fewer granules
    // than the flit buffer holds. A side that needed more could never enter, even into an empty
    // flit buffer, and TX would stall. The two sides together may need more: that is what the
    // turn is for. The TX buffer forms at most TX_W_LANES WriteData (bounded by the
    // widest ports), TX_R_LANES ReadData and two WriteReq, ReadReq and WriteResp per
    // cycle; this checks that the bound holds.
    // The compares against the room decide what adding the flit buffer term to the sizes and
    // comparing with the flit buffer depth decides: the granules left never exceed the flit buffer.
    tx_buf_room_form_assertion:
        assert
            property (
                @(posedge I_CLK) disable iff (!I_RESETN)
                (w_buf_left <= BUF_CNT'(BUF_DEPTH))
                && (w_fit_all == ((10'(w_buf_left) + 10'(w_need_q) + 10'(w_need_s) + 10'(w_need_c)) < 10'(BUF_DEPTH)))
                && (w_fit_q   == ((10'(w_buf_left) + 10'(w_need_q) + 10'(w_need_c)) < 10'(BUF_DEPTH)))
                && (w_fit_s   == ((10'(w_buf_left) + 10'(w_need_s) + 10'(w_need_c)) < 10'(BUF_DEPTH)))
                && (w_buf_ready == ((10'(w_buf_left) + 10'(ACT_REQ_G)) < 10'(BUF_DEPTH)))
            )
            else begin
                $error("\n[%t] AOU_TX_CORE: the TX room check disagrees with the sum of the %0d granules left in the flit buffer and those on offer (%0d of requests and WriteData, %0d of responses and ReadData, %0d of CrdtGrant)",
                       $time, $sampled(w_buf_left), $sampled(w_need_q), $sampled(w_need_s), $sampled(w_need_c));
                $finish;
            end

    tx_buf_need_within_buffer_assertion:
        assert
            property (
                @(posedge I_CLK) disable iff (!I_RESETN)
                ((w_offer_q + 9'd2) < 9'(BUF_DEPTH)) && ((w_offer_s + 9'd2) < 9'(BUF_DEPTH))
            )
            else begin
                $error("\n[%t] AOU_TX_CORE: %0d granules of requests and WriteData or %0d of responses and ReadData on offer to the TX flit buffer in one cycle, more than its %0d hold with a CrdtGrant",
                       $time, $sampled(w_offer_q), $sampled(w_offer_s), BUF_DEPTH);
                $finish;
            end
// synopsys translate_on
`endif
end else if (NX > 0) begin : g_buf_room_valid
    // Room for the messages on offer this cycle only, every lane of the W and R
    // entries included: reserving the largest message of every class for every lane
    // would leave the flit buffer too little slack to keep a 24-granule step fed. The sizes
    // come from the FIFO heads (valid and data), never from a ready, so there is no
    // loop through the pop.
    logic [7:0] w_buf_need;
    assign w_buf_need = 8'(g_side_tot.w_q_tot) + 8'(g_side_tot.w_s_tot) + (w_misc_crdtgrant_fifo_valid ? 8'(CRDTGRANT_G) : 8'd0);
    // What the messages have to fit behind. This check does not count on the chunk that
    // may leave in the same cycle, so that is the granules not yet sent. In the cycle the
    // lower half of a chunk goes, a chunk that is not full freezes and the messages are
    // written behind it, from the next chunk's first slot, so it is that slot.
    logic [BUF_CNT-1:0] w_room_pos;
    assign w_room_pos = (w_flit_fifo_lower_taken && (r_buf_fill < BUF_CNT'(FLIT_PACK_GRANULE_CNT)))
                      ? BUF_CNT'(FLIT_PACK_GRANULE_CNT) : w_buf_waiting;
    assign w_buf_ready = 8'(w_room_pos) < (8'(BUF_DEPTH) - w_buf_need);

`ifdef ASSERTION_ON
// synopsys translate_off
    // The room check takes 128 - w_buf_need in 8 bits, so it works only while the
    // messages on offer in one cycle need fewer granules than the flit buffer holds. Past
    // that the subtraction wraps, every message is let in and the flit buffer overwrites
    // messages not yet sent (at exactly 128 the offer could never enter and TX would
    // stall). The TX buffer forms its extra lanes so that the total stays below the
    // flit buffer size; this checks that it does.
    tx_buf_need_within_buffer_assertion:
        assert
            property (
                @(posedge I_CLK) disable iff (!I_RESETN)
                w_buf_need < 8'(BUF_DEPTH)
            )
            else begin
                $error("\n[%t] AOU_TX_CORE: %0d granules on offer to the TX flit buffer in one cycle, more than its %0d hold",
                       $time, $sampled(w_buf_need), BUF_DEPTH);
                $finish;
            end
// synopsys translate_on
`endif
end else begin : g_buf_admit
    // Admission on the builds with one message per class per cycle. In place of a check
    // that there is room for everything, each class enters while it would start below
    // the limit (ADM_LIMIT: one flit on a 256-byte FDI, two FDI cycles on a narrower
    // one), counted from the first slot that is free once this cycle's chunk has gone:
    //   - a short message (WriteReq, ReadReq, WriteResp, CrdtGrant) enters while that slot
    //     is below the limit;
    //   - of WriteData and ReadData, the one that has the turn enters while it would start
    //     below the limit behind the short messages;
    //   - the other one enters only if it would still start below the limit behind the
    //     first.
    // So a message that would start in a later flit (or more than two FDI cycles ahead)
    // waits at the arbiters instead of in the flit buffer, and the fill never passes the
    // limit less one plus one message: BUF_DEPTH.
    //
    // The turn between WriteData and ReadData passes to the other class only in a cycle in
    // which its holder enters and the other class does not. Passing it on every entry of
    // the holder would favour the shorter message: the class without the turn still gets
    // in beside the other whenever it fits, and the shorter one fits more often.
    //
    // A class that has nothing on offer, or that is held by its credit block, counts as
    // needing nothing, so it never keeps the other class out while it holds the turn.
    // Whenever WriteData or ReadData is admitted the short messages are too, so a
    // WriteData never passes a WriteReq that is on offer; a WriteReq may enter one or more
    // cycles before its first WriteData.
    //
    // Everything here comes from the fill, the FIFO heads (valid and data) and the credit
    // blocks, never from a ready, so there is no loop through the pop. The room left is
    // formed for a cycle with a take and for one without, and the take selects.
    function automatic logic [7:0] f_left(input logic [BUF_CNT-1:0] pos);
        return (8'(pos) < 8'(ADM_LIMIT)) ? (8'(ADM_LIMIT) - 8'(pos)) : 8'd0;
    endfunction

    logic [7:0] w_left;             // slots below the limit from the first free one
    logic [7:0] w_sm_need;          // granules on offer: the short messages not held by a credit block
    logic [7:0] w_w_need;           //   the WriteData
    logic [7:0] w_r_need;           //   the ReadData
    logic       r_turn_r;           // the ReadData has the turn
    logic       w_adm_sm;           // the short messages may enter
    logic       w_adm_w;            // the WriteData may enter
    logic       w_adm_r;            // the ReadData may enter

    assign w_left    = w_take ? f_left(w_fill_base) : f_left(w_fill_room);
    assign w_sm_need = (w_tx_req_open ? 8'(w_q_short) : 8'd0)
                     + (I_TX_RSP_CREDIT_BLOCKn ? 8'(w_s_short) : 8'd0)
                     + (w_misc_crdtgrant_fifo_valid ? 8'(CRDTGRANT_G) : 8'd0);
    assign w_w_need  = w_tx_req_open ? 8'(w_wl_g[0]) : 8'd0;
    assign w_r_need  = I_TX_RSP_CREDIT_BLOCKn ? 8'(w_rl_g[0]) : 8'd0;

    assign w_adm_sm  = (w_left != 8'd0);
    assign w_adm_w   = (w_sm_need + (r_turn_r ? w_r_need : 8'd0)) < w_left;
    assign w_adm_r   = (w_sm_need + (r_turn_r ? 8'd0 : w_w_need)) < w_left;

    always_ff @ (posedge I_CLK or negedge I_RESETN) begin
        if (!I_RESETN) begin
            r_turn_r <= 1'b0;
        end else if (r_turn_r ? (w_aou_fifo_r_hs && !w_aou_fifo_w_hs)
                              : (w_aou_fifo_w_hs && !w_aou_fifo_r_hs)) begin
            r_turn_r <= !r_turn_r;
        end
    end

    // The Activation message enters in a cycle of its own (every other pop waits for
    // it) and needs room for its own four granules only.
    assign w_buf_ready = (8'(w_fill_room) + 8'(ACT_REQ_G)) <= 8'(BUF_DEPTH);
end

// Forward declaration of LP-engaged gate; assigned at the definition site
// below once r_act_in_flight is declared. Hoisted here because the AW/W/B/
// AR/R/CrdtGrant pop gates reference it.
logic w_lp_engaged;

// AXI-message and CrdtGrant flit-buffer ingress gates.
//
// The chunk on offer holds the first w_chunk_end granules of the flit buffer. A
// message popped into the buffer is written behind them (at w_wpos), so it goes in a
// later chunk, or in this one while the chunk is not full and not frozen. Ingress is open in every cycle the FDI takes part
// of a flit (w_flit_fifo_ready, the chunk step, or w_flit_fifo_lower_taken, the
// lower half of a chunk on a half-width PHY), not only at the chunk step: at a
// 32 B FDI a 12-granule step takes two cycles, and gating ingress to the step
// let in one message of a class per step.
//
// The ingress follows the link: while the FDI takes nothing, nothing is popped,
// so a stalled link leaves the requests at the arbiters, where QoS order is
// decided (MAS 3.2.1). The extra pops at w_flit_fifo_lower_taken also stop once
// a full pack step is queued behind the chunk on offer (w_backlog_ok), so
// they only top up the next chunk and never grow the flit buffer's backlog of
// already-arbitrated messages beyond one step. Pops at the step are unchanged.
//
// LP-engaged idle (w_flit_fifo_valid low, flit buffer empty): one seeding pop starts a
// flit, as before. The room check or the admission still guards against overflow.
logic [CHUNK_CNT-1:0]   w_chunk_end;        // granules in the chunk on offer
logic [BUF_CNT-1:0]     w_buf_backlog;      // granules waiting behind the chunk on offer
logic                   w_backlog_ok;

assign w_buf_backlog = BUF_CNT'(w_buf_waiting - BUF_CNT'(w_chunk_end));
assign w_backlog_ok  = (w_buf_backlog < BUF_CNT'(FLIT_PACK_GRANULE_CNT));

// Extra lanes are formed only while few granules are queued behind the chunk on
// offer, i.e. while one message per class could leave the next steps short. With a
// backlog each class stays at one message per cycle, so the room the lanes need
// is there when they come and a large entry does not hold the other classes.
//
// How few: an entry formed on this cycle's flit buffer state passes through the message FIFO
// and enters the flit buffer one cycle later, so its messages can leave two cycles from now
// at the earliest. Until then the flit buffer gets what was formed without the lanes, at the
// least one message of the narrowest kind per cycle (a 7-granule WriteData of a
// 256-bit port), while a full step leaves: it drains by up to a step less that
// message, twice. The lanes are therefore refused only above that backlog, 34 granules
// with a 24-granule step. Refusing them from one step up, as the pops of a half-width
// PHY are below, let the flit buffer run out behind a 256-bit RP's messages before the first
// lane entry arrived, and one step in every few left 1 to 10 granules short.
//
// On a build whose widest FDI is 64 bytes with a 256-bit RP beside a wider one (TX_W_LONG_FIRST) the same
// signal, 10 granules with a 12-granule step, tells the write path when to let a wider
// beat go ahead of 256-bit beats; the reasoning is the same two cycles.
//
// On a 256-byte FDI the same formula gives 82 granules with the 48-granule flit, which
// the backlog behind the flit on offer cannot reach: the room checks keep the 128-slot
// flit buffer at 127 granules or fewer, the flit on offer is the first 48, so at most 79
// are behind it. That also rests on the flit on offer never being frozen part-sent on a
// 256-byte FDI: there is no two-FDI 256-byte configuration (g_pack_1step ties both
// freeze signals to 0). With a half-width PHY the flit on offer could be frozen with few
// granules while the rest of the 127 queue behind it.
// The lanes are therefore always formed there and the room check alone holds entries
// back; the compare is not built, since it could only add logic between the fill and the
// TX buffer's choice of lanes. A change of the flit buffer's depth, of the flit size, or
// a two-FDI 256-byte configuration has to revisit this bound; the assertion below checks
// it.
localparam int LANE_BACKLOG_MAX = 2 * (FLIT_PACK_GRANULE_CNT - WF256b_G);

if (FDI_PACK_WD == 2048) begin : g_lane_always
    assign w_tx_lane_ok = 1'b1;

`ifdef ASSERTION_ON
// synopsys translate_off
    tx_lane_backlog_below_limit_assertion:
        assert
            property (
                @(posedge I_CLK) disable iff (!I_RESETN)
                w_buf_backlog < BUF_CNT'(LANE_BACKLOG_MAX)
            )
            else begin
                $error("\n[%t] AOU_TX_CORE: %0d granules are queued in the TX flit buffer behind the flit on offer, %0d or more: the extra message lanes may no longer be used unconditionally",
                       $time, $sampled(w_buf_backlog), LANE_BACKLOG_MAX);
                $finish;
            end
// synopsys translate_on
`endif
end else begin : g_lane_backlog
    assign w_tx_lane_ok = (w_buf_backlog < BUF_CNT'(LANE_BACKLOG_MAX));
end

wire w_pop_ok = w_flit_fifo_ready || (w_flit_fifo_lower_taken && w_backlog_ok)
              || (w_lp_engaged && !w_flit_fifo_valid);

// What leaves the FIFOs for the flit buffer in this cycle: the WriteReqs and ReadReqs
// (w_buf_take_qs), the WriteData (w_buf_take_w), the WriteResps (w_buf_take_bs) and the
// ReadData (w_buf_take_r), each gated by its side's credit block. The writers rely on
// two things: all messages of a class enter or none, and the WriteData or the ReadData
// never enters without the short messages of its side.
// On the builds with extra lanes a side has one ready: a 256-byte FDI checks the room
// per side (g_buf_room_sides) and the others have one check for all messages, the
// sides differing only by their credit blocks. On the builds with one message per class
// the short messages, the WriteData and the ReadData are admitted apart (g_buf_admit).
logic w_buf_take_qs;
logic w_buf_take_w;
logic w_buf_take_bs;
logic w_buf_take_r;

if (BUF_ROOM_SIDES) begin : g_pop_sides
    assign w_buf_take_qs                = g_buf_room_sides.w_buf_ready_q && (!w_misc_activation_valid) && w_pop_ok && w_tx_req_open;
    assign w_buf_take_w                 = w_buf_take_qs;
    assign w_buf_take_bs                = g_buf_room_sides.w_buf_ready_s && (!w_misc_activation_valid) && w_pop_ok && I_TX_RSP_CREDIT_BLOCKn;
    assign w_buf_take_r                 = w_buf_take_bs;

    assign w_misc_crdtgrant_fifo_ready  = g_buf_room_sides.w_buf_ready_c && (!w_misc_activation_valid) && w_pop_ok;
end else if (!BUF_ADMIT) begin : g_pop
    assign w_buf_take_qs                = w_buf_ready && (!w_misc_activation_valid) && w_pop_ok && w_tx_req_open;
    assign w_buf_take_w                 = w_buf_take_qs;
    assign w_buf_take_bs                = w_buf_ready && (!w_misc_activation_valid) && w_pop_ok && I_TX_RSP_CREDIT_BLOCKn;
    assign w_buf_take_r                 = w_buf_take_bs;

    assign w_misc_crdtgrant_fifo_ready  = w_buf_ready && (!w_misc_activation_valid) && w_pop_ok;
end else begin : g_pop_admit
    logic w_sm_go;      // the short messages on offer enter (those not held by a credit block)

    assign w_sm_go                      = g_buf_admit.w_adm_sm && (!w_misc_activation_valid) && w_pop_ok;
    assign w_buf_take_qs                = w_sm_go && w_tx_req_open;
    assign w_buf_take_w                 = g_buf_admit.w_adm_w && (!w_misc_activation_valid) && w_pop_ok && w_tx_req_open;
    assign w_buf_take_bs                = w_sm_go && I_TX_RSP_CREDIT_BLOCKn;
    assign w_buf_take_r                 = g_buf_admit.w_adm_r && (!w_misc_activation_valid) && w_pop_ok && I_TX_RSP_CREDIT_BLOCKn;

    assign w_misc_crdtgrant_fifo_ready  = w_sm_go;
end

assign w_aou_fifo_awready = w_buf_take_qs;
assign w_aou_fifo_wready  = w_buf_take_w;
assign w_aou_fifo_arready = w_buf_take_qs;
assign w_aou_fifo_bready  = w_buf_take_bs;
assign w_aou_fifo_rready  = w_buf_take_r;

// w_misc_activation_ready uses w_lp_engaged (declared/forward-declared above)
// and is assigned here after r_flit_packing_state etc. are visible.
assign w_misc_activation_ready      = w_buf_ready && ( w_lp_engaged ? ((r_flit_packing_state == '0) && (r_buf_fill == '0)) :
                                                                (!r_tx_activation_valid) || ((r_flit_packing_state == FLIT_LAST_PACK_STATE) && (r_buf_fill == '0) && w_flit_fifo_ready));

`ifdef ASSERTION_ON
// synopsys translate_off
// The room checks count the AXI messages and the CrdtGrant that can enter in a cycle,
// not the Activation message (four granules for an ActivateReq, one for the others; a
// 256-byte FDI with lanes checks the Activation's own room instead and does not rely on
// the following). That is enough because an Activation enters in a cycle of its own,
// every other pop waiting while one is pending, and into a flit buffer with room for it:
// an empty one once this die has sent an ActivateReq or ActivateAck, and before that one
// that no credited message or CrdtGrant has reached yet. Neither is part of the room
// check itself, so a change to when an Activation may enter, or to what waits for it,
// could overfill the flit buffer unnoticed. These checks stop an assertion build in the
// first cycle that stops being true: an Activation of any kind enters alone and with
// room for the longest one, an ActivateReq, behind what is left once the chunk taken in
// the same cycle has gone.
tx_activation_enters_alone_assertion:
    assert
        property (
            @(posedge I_CLK) disable iff (!I_RESETN)
            w_aou_fifo_misc_act_hs |-> (!(w_aou_fifo_aw_hs || w_aou_fifo_w_hs || w_aou_fifo_b_hs
                                          || w_aou_fifo_ar_hs || w_aou_fifo_r_hs || w_aou_fifo_misc_crd_hs)
                                        && ((32'(w_wpos) + ACT_REQ_G) <= BUF_DEPTH))
        )
        else begin
            $error("\n[%t] AOU_TX_CORE: an Activation message entered the TX flit buffer with another message, or at slot %0d of %0d without room for an ActivateReq of %0d granules",
                   $time, $sampled(w_wpos), BUF_DEPTH, ACT_REQ_G);
            $finish;
        end

// An Activation message is granule 0 of a flit of its own: it enters an empty flit
// buffer, or one whose last granules leave at the same clock edge, at a flit boundary.
tx_activation_at_slot_0_assertion:
    assert
        property (
            @(posedge I_CLK) disable iff (!I_RESETN)
            w_aou_fifo_misc_act_hs |-> (w_wpos == '0)
        )
        else begin
            $error("\n[%t] AOU_TX_CORE: an Activation message entered the TX flit buffer at slot %0d, not at slot 0",
                   $time, $sampled(w_wpos));
            $finish;
        end
// synopsys translate_on
`endif


AOU_TX_AXI_BUFFER
#(
    .RP_CNT                  ( RP_CNT                ),
    .RP0_AXI_DATA_WD         ( RP0_AXI_DATA_WD       ),
    .RP1_AXI_DATA_WD         ( RP1_AXI_DATA_WD       ),
    .RP2_AXI_DATA_WD         ( RP2_AXI_DATA_WD       ),
    .RP3_AXI_DATA_WD         ( RP3_AXI_DATA_WD       ),
    .AXI_ADDR_WD             ( AXI_ADDR_WD           ),
    .AXI_ID_WD               ( AXI_ID_WD             ),
    .AXI_LEN_WD              ( AXI_LEN_WD            ),
    .MAX_AXI_DATA_WD         ( MAX_AXI_DATA_WD       ),

    .AXI_AW_FIFO_DEPTH       ( AOU_TX_AW_FIFO_DEPTH  ),
    .AXI_W_FIFO_DEPTH        ( AOU_TX_W_FIFO_DEPTH   ),
    .AXI_B_FIFO_DEPTH        ( AOU_TX_B_FIFO_DEPTH   ),
    .AXI_AR_FIFO_DEPTH       ( AOU_TX_AR_FIFO_DEPTH  ),
    .AXI_R_FIFO_DEPTH        ( AOU_TX_R_FIFO_DEPTH   ),
    .TX_W_LANES              ( TX_W_LANES            ),
    .TX_R_LANES              ( TX_R_LANES            ),
    .TX_AW_LANES             ( TX_AW_LANES           ),
    .TX_AR_LANES             ( TX_AR_LANES           ),
    .TX_B_LANES              ( TX_B_LANES            ),
    .TX_W_LONG_FIRST         ( TX_W_LONG_FIRST       ),
    .TX_BUF_ROOM_SIDES       ( BUF_ROOM_SIDES       ),

    .CNT_RP0_AW_MAX_CREDIT   ( CNT_RP0_AW_MAX_CREDIT ),
    .CNT_RP0_W_MAX_CREDIT    ( CNT_RP0_W_MAX_CREDIT  ),
    .CNT_RP0_B_MAX_CREDIT    ( CNT_RP0_B_MAX_CREDIT  ),
    .CNT_RP0_AR_MAX_CREDIT   ( CNT_RP0_AR_MAX_CREDIT ),
    .CNT_RP0_R_MAX_CREDIT    ( CNT_RP0_R_MAX_CREDIT  ),

    .CNT_RP1_AW_MAX_CREDIT   ( CNT_RP1_AW_MAX_CREDIT ),
    .CNT_RP1_W_MAX_CREDIT    ( CNT_RP1_W_MAX_CREDIT  ),
    .CNT_RP1_B_MAX_CREDIT    ( CNT_RP1_B_MAX_CREDIT  ),
    .CNT_RP1_AR_MAX_CREDIT   ( CNT_RP1_AR_MAX_CREDIT ),
    .CNT_RP1_R_MAX_CREDIT    ( CNT_RP1_R_MAX_CREDIT  ),

    .CNT_RP2_AW_MAX_CREDIT   ( CNT_RP2_AW_MAX_CREDIT ),
    .CNT_RP2_W_MAX_CREDIT    ( CNT_RP2_W_MAX_CREDIT  ),
    .CNT_RP2_B_MAX_CREDIT    ( CNT_RP2_B_MAX_CREDIT  ),
    .CNT_RP2_AR_MAX_CREDIT   ( CNT_RP2_AR_MAX_CREDIT ),
    .CNT_RP2_R_MAX_CREDIT    ( CNT_RP2_R_MAX_CREDIT  ),

    .CNT_RP3_AW_MAX_CREDIT   ( CNT_RP3_AW_MAX_CREDIT ),
    .CNT_RP3_W_MAX_CREDIT    ( CNT_RP3_W_MAX_CREDIT  ),
    .CNT_RP3_B_MAX_CREDIT    ( CNT_RP3_B_MAX_CREDIT  ),
    .CNT_RP3_AR_MAX_CREDIT   ( CNT_RP3_AR_MAX_CREDIT ),
    .CNT_RP3_R_MAX_CREDIT    ( CNT_RP3_R_MAX_CREDIT  )
) u_aou_tx_axi_buffer
(
    .I_CLK                                  ( I_CLK                             ),
    .I_RESETN                               ( I_RESETN                          ),

    //Interface for RP0
    .I_AOU_TX_S_AXI_AWID                    ( I_AOU_TX_AXI_AWID                 ),
    .I_AOU_TX_S_AXI_AWADDR                  ( I_AOU_TX_AXI_AWADDR               ),
    .I_AOU_TX_S_AXI_AWLEN                   ( I_AOU_TX_AXI_AWLEN                ),
    .I_AOU_TX_S_AXI_AWSIZE                  ( I_AOU_TX_AXI_AWSIZE               ),
    .I_AOU_TX_S_AXI_AWBURST                 ( I_AOU_TX_AXI_AWBURST              ),
    .I_AOU_TX_S_AXI_AWLOCK                  ( I_AOU_TX_AXI_AWLOCK               ),
    .I_AOU_TX_S_AXI_AWCACHE                 ( I_AOU_TX_AXI_AWCACHE              ),
    .I_AOU_TX_S_AXI_AWPROT                  ( I_AOU_TX_AXI_AWPROT               ),
    .I_AOU_TX_S_AXI_AWQOS                   ( I_AOU_TX_AXI_AWQOS                ),
    .I_AOU_TX_S_AXI_AWUSER                  ( I_AOU_TX_AXI_AWUSER               ),
    .I_AOU_TX_S_AXI_AWVALID                 ( I_AOU_TX_AXI_AWVALID              ),
    .O_AOU_TX_S_AXI_AWREADY                 ( O_AOU_TX_AXI_AWREADY              ),

    .I_AOU_TX_S_AXI_WDATA                   ( I_AOU_TX_AXI_WDATA                ),
    .I_AOU_TX_S_AXI_WSTRB                   ( I_AOU_TX_AXI_WSTRB                ),
    .I_AOU_TX_S_AXI_WLAST                   ( I_AOU_TX_AXI_WLAST                ),
    .I_AOU_TX_S_AXI_WDLEN                   ( I_AOU_TX_AXI_WDLEN                ),
    .I_AOU_TX_S_AXI_WUSER                   ( I_AOU_TX_AXI_WUSER                ),
    .I_AOU_TX_S_AXI_WVALID                  ( I_AOU_TX_AXI_WVALID               ),
    .O_AOU_TX_S_AXI_WREADY                  ( O_AOU_TX_AXI_WREADY               ),

    .I_AOU_TX_S_AXI_ARID                    ( I_AOU_TX_AXI_ARID                 ),
    .I_AOU_TX_S_AXI_ARADDR                  ( I_AOU_TX_AXI_ARADDR               ),
    .I_AOU_TX_S_AXI_ARLEN                   ( I_AOU_TX_AXI_ARLEN                ),
    .I_AOU_TX_S_AXI_ARSIZE                  ( I_AOU_TX_AXI_ARSIZE               ),
    .I_AOU_TX_S_AXI_ARBURST                 ( I_AOU_TX_AXI_ARBURST              ),
    .I_AOU_TX_S_AXI_ARLOCK                  ( I_AOU_TX_AXI_ARLOCK               ),
    .I_AOU_TX_S_AXI_ARCACHE                 ( I_AOU_TX_AXI_ARCACHE              ),
    .I_AOU_TX_S_AXI_ARPROT                  ( I_AOU_TX_AXI_ARPROT               ),
    .I_AOU_TX_S_AXI_ARQOS                   ( I_AOU_TX_AXI_ARQOS                ),
    .I_AOU_TX_S_AXI_ARUSER                  ( I_AOU_TX_AXI_ARUSER               ),
    .I_AOU_TX_S_AXI_ARVALID                 ( I_AOU_TX_AXI_ARVALID              ),
    .O_AOU_TX_S_AXI_ARREADY                 ( O_AOU_TX_AXI_ARREADY              ),

    .I_AOU_TX_S_AXI_BID_256                 ( I_AOU_TX_AXI_BID_256              ),
    .I_AOU_TX_S_AXI_BRESP_256               ( I_AOU_TX_AXI_BRESP_256            ),
    .I_AOU_TX_S_AXI_BUSER_256               ( I_AOU_TX_AXI_BUSER_256            ),
    .I_AOU_TX_S_AXI_BVALID_256              ( I_AOU_TX_AXI_BVALID_256           ),
    .O_AOU_TX_S_AXI_BREADY_256              ( O_AOU_TX_AXI_BREADY_256           ),

    .I_AOU_TX_S_AXI_BID_512                 ( I_AOU_TX_AXI_BID_512              ),
    .I_AOU_TX_S_AXI_BRESP_512               ( I_AOU_TX_AXI_BRESP_512            ),
    .I_AOU_TX_S_AXI_BUSER_512               ( I_AOU_TX_AXI_BUSER_512            ),
    .I_AOU_TX_S_AXI_BVALID_512              ( I_AOU_TX_AXI_BVALID_512           ),
    .O_AOU_TX_S_AXI_BREADY_512              ( O_AOU_TX_AXI_BREADY_512           ),

    .I_AOU_TX_S_AXI_BID_1024                ( I_AOU_TX_AXI_BID_1024             ),
    .I_AOU_TX_S_AXI_BRESP_1024              ( I_AOU_TX_AXI_BRESP_1024           ),
    .I_AOU_TX_S_AXI_BUSER_1024              ( I_AOU_TX_AXI_BUSER_1024           ),
    .I_AOU_TX_S_AXI_BVALID_1024             ( I_AOU_TX_AXI_BVALID_1024          ),
    .O_AOU_TX_S_AXI_BREADY_1024             ( O_AOU_TX_AXI_BREADY_1024          ),

    .I_AOU_TX_S_AXI_RID                     ( I_AOU_TX_AXI_RID                  ),
    .I_AOU_TX_S_AXI_RDLEN                   ( I_AOU_TX_AXI_RDLEN                ),
    .I_AOU_TX_S_AXI_RDATA                   ( I_AOU_TX_AXI_RDATA                ),
    .I_AOU_TX_S_AXI_RRESP                   ( I_AOU_TX_AXI_RRESP                ),
    .I_AOU_TX_S_AXI_RUSER                   ( I_AOU_TX_AXI_RUSER                ),
    .I_AOU_TX_S_AXI_RLAST                   ( I_AOU_TX_AXI_RLAST                ),
    .I_AOU_TX_S_AXI_RVALID                  ( I_AOU_TX_AXI_RVALID               ),
    .O_AOU_TX_S_AXI_RREADY                  ( O_AOU_TX_AXI_RREADY               ),


    //Output
    .O_AOU_TX_M_AXI_AW_MESSAGE              ( w_aou_tx_m_axi_aw_message         ),
    .O_AOU_TX_M_AXI_AWVALID                 ( w_aou_fifo_awvalid                ),
    .I_AOU_TX_M_AXI_AWREADY                 ( w_aou_fifo_awready                ),

    .O_AOU_TX_M_AXI_W_RP                    ( w_aou_fifo_w_rp                   ),//only w channel rp is source rp
    .O_AOU_TX_M_AXI_WSTRB_FULL              ( w_aou_fifo_wstrb_full             ),
    .O_AOU_TX_M_AXI_WDLEN                   ( w_aou_fifo_wdlen                  ),
    .O_AOU_TX_M_AXI_W_MESSAGE               ( w_aou_tx_m_axi_w_message          ),
    .O_AOU_TX_M_AXI_WVALID                  ( w_aou_fifo_wvalid                 ),
    .I_AOU_TX_M_AXI_WREADY                  ( w_aou_fifo_wready                 ),

    .O_AOU_TX_M_AXI_B_MESSAGE               ( w_aou_tx_m_axi_b_message          ),
    .O_AOU_TX_M_AXI_BVALID                  ( w_aou_fifo_bvalid                 ),
    .I_AOU_TX_M_AXI_BREADY                  ( w_aou_fifo_bready                 ),

    .O_AOU_TX_M_AXI_AR_MESSAGE              ( w_aou_tx_m_axi_ar_message         ),
    .O_AOU_TX_M_AXI_ARVALID                 ( w_aou_fifo_arvalid                ),
    .I_AOU_TX_M_AXI_ARREADY                 ( w_aou_fifo_arready                ),

    .O_AOU_TX_M_AXI_RDLEN                   ( w_aou_fifo_rdlen                  ),
    .O_AOU_TX_M_AXI_R_MESSAGE               ( w_aou_tx_m_axi_r_message          ),
    .O_AOU_TX_M_AXI_RVALID                  ( w_aou_fifo_rvalid                 ),
    .I_AOU_TX_M_AXI_RREADY                  ( w_aou_fifo_rready                 ),

    .O_AOU_TX_M_AXI_W_X_WDLEN               ( w_aou_fifo_w_x_wdlen              ),
    .O_AOU_TX_M_AXI_W_X_MESSAGE             ( w_aou_fifo_w_x_message            ),
    .O_AOU_TX_M_AXI_W_X_WSTRB_FULL          ( w_aou_fifo_w_x_wstrb_full         ),
    .O_AOU_TX_M_AXI_W_X_VALID               ( w_x_valid_w_port                  ),
    .O_AOU_TX_M_AXI_R_X_RDLEN               ( w_aou_fifo_r_x_rdlen              ),
    .O_AOU_TX_M_AXI_R_X_MESSAGE             ( w_aou_fifo_r_x_message            ),
    .O_AOU_TX_M_AXI_R_X_VALID               ( w_x_valid_r_port                  ),
    .O_AOU_TX_M_AXI_AW_X_MESSAGE            ( w_aou_fifo_aw_x_message           ),
    .O_AOU_TX_M_AXI_AW_X_VALID              ( w_aou_fifo_aw_x_valid             ),
    .O_AOU_TX_M_AXI_AR_X_MESSAGE            ( w_aou_fifo_ar_x_message           ),
    .O_AOU_TX_M_AXI_AR_X_VALID              ( w_aou_fifo_ar_x_valid             ),
    .O_AOU_TX_M_AXI_B_X_MESSAGE             ( w_aou_fifo_b_x_message            ),
    .O_AOU_TX_M_AXI_B_X_VALID               ( w_aou_fifo_b_x_valid              ),
    .I_AOU_TX_LANE_OK                       ( w_tx_lane_ok                      ),

    .I_AOU_TX_WREQCRED                      ( I_AOU_TX_WREQCRED                 ),
    .I_AOU_TX_RREQCRED                      ( I_AOU_TX_RREQCRED                 ),
    .I_AOU_TX_WDATACRED                     ( I_AOU_TX_WDATACRED                ),
    .I_AOU_TX_RDATACRED                     ( I_AOU_TX_RDATACRED                ),
    .I_AOU_TX_WRESPCRED                     ( I_AOU_TX_WRESPCRED                ),

    .O_AOU_TX_WREQVALID                     ( O_AOU_TX_WREQVALID                ),
    .O_AOU_TX_RREQVALID                     ( O_AOU_TX_RREQVALID                ),
    .O_AOU_TX_WDATAVALID                    ( O_AOU_TX_WDATAVALID               ),
    .O_AOU_TX_WDATA_DLENGTH                 ( O_AOU_TX_WDATA_DLENGTH            ),
    .O_AOU_TX_WFDATA                        ( O_AOU_TX_WFDATA                   ),
    .O_AOU_TX_RDATAVALID                    ( O_AOU_TX_RDATAVALID               ),
    .O_AOU_TX_RDATA_DLENGTH                 ( O_AOU_TX_RDATA_DLENGTH            ),
    .O_AOU_TX_WRESPVALID                    ( O_AOU_TX_WRESPVALID               ),

    .I_RP_DEST_RP                           ( I_RP_DEST_RP                      ),

    .I_PRIOR_RP_AXI_AXI_QOS_TO_NP           ( I_PRIOR_RP_AXI_AXI_QOS_TO_NP      ),
    .I_PRIOR_RP_AXI_AXI_QOS_TO_HP           ( I_PRIOR_RP_AXI_AXI_QOS_TO_HP      ),
    .I_PRIOR_RP_AXI_RP3_PRIOR               ( I_PRIOR_RP_AXI_RP3_PRIOR          ),
    .I_PRIOR_RP_AXI_RP2_PRIOR               ( I_PRIOR_RP_AXI_RP2_PRIOR          ),
    .I_PRIOR_RP_AXI_RP1_PRIOR               ( I_PRIOR_RP_AXI_RP1_PRIOR          ),
    .I_PRIOR_RP_AXI_RP0_PRIOR               ( I_PRIOR_RP_AXI_RP0_PRIOR          ),
    .I_PRIOR_RP_AXI_ARB_MODE                ( I_PRIOR_RP_AXI_ARB_MODE           ),
    .I_PRIOR_TIMER_TIMER_RESOLUTION         ( I_PRIOR_TIMER_TIMER_RESOLUTION    ),
    .I_PRIOR_TIMER_TIMER_THRESHOLD          ( I_PRIOR_TIMER_TIMER_THRESHOLD     ),

    .O_AOU_TX_B_FIFO_SVALID                 ( w_aou_tx_b_fifo_svalid            )
);

AOU_SYNC_FIFO_REG
#(
    .FIFO_WIDTH                     (56),
    .FIFO_DEPTH                     (AOU_MISC_FIFO_DEPTH)
)
u_aou_misc_crdtgrant_tx_fifo(
    .I_CLK                          (I_CLK),
    .I_RESETN                       (I_RESETN),

    .I_SVALID                       (I_AOU_CRDTGRANT_VALID),
    .I_SDATA                        ({I_AOU_CRDTGRANT_WREQCRED0, I_AOU_CRDTGRANT_WREQCRED1,I_AOU_CRDTGRANT_WREQCRED2, I_AOU_CRDTGRANT_WREQCRED3,
                                    I_AOU_CRDTGRANT_RREQCRED0,I_AOU_CRDTGRANT_RREQCRED1,I_AOU_CRDTGRANT_RREQCRED2,I_AOU_CRDTGRANT_RREQCRED3,
                                    I_AOU_CRDTGRANT_WDATACRED0,I_AOU_CRDTGRANT_WDATACRED1,I_AOU_CRDTGRANT_WDATACRED2,I_AOU_CRDTGRANT_WDATACRED3,
                                    I_AOU_CRDTGRANT_RDATACRED0,I_AOU_CRDTGRANT_RDATACRED1,I_AOU_CRDTGRANT_RDATACRED2,I_AOU_CRDTGRANT_RDATACRED3,
                                    I_AOU_CRDTGRANT_WRESPCRED0,I_AOU_CRDTGRANT_WRESPCRED1,I_AOU_CRDTGRANT_WRESPCRED2,I_AOU_CRDTGRANT_WRESPCRED3}),
    .O_SREADY                       (O_AOU_CRDTGRANT_READY),

    .I_MREADY                       (w_misc_crdtgrant_fifo_ready),
    .O_MDATA                        (w_misc_crdtgrant_payload),
    .O_MVALID                       (w_misc_crdtgrant_fifo_valid),

    .O_EMPTY_CNT                    (),
    .O_FULL_CNT                     ()
);


AOU_SYNC_FIFO_REG
#(
    .FIFO_WIDTH                     (4 + 1),
    .FIFO_DEPTH                     (AOU_MISC_FIFO_DEPTH)
)
u_misc_activate_fifo(
    .I_CLK                          (I_CLK),
    .I_RESETN                       (I_RESETN),

    .I_SVALID                       (I_AOU_ACTIVATION_VALID),
    .I_SDATA                        ({I_AOU_ACTIVATION_OP, I_AOU_ACTIVATION_PROP_REQ}),
    .O_SREADY                       (O_AOU_ACTIVATION_READY),

    .I_MREADY                       (w_misc_activation_ready),
    .O_MDATA                        ({w_misc_activation_op, w_misc_activation_prop_req}),
    .O_MVALID                       (w_misc_activation_valid),

    .O_EMPTY_CNT                    (),
    .O_FULL_CNT                     ()
);

logic               w_aou_msgcredit_valid, w_aou_msgcredit_ready;
logic  [2:0]        w_aou_rs_msgcredit_wreqcred;
logic  [2:0]        w_aou_rs_msgcredit_rreqcred;
logic  [2:0]        w_aou_rs_msgcredit_wdatacred;
logic  [2:0]        w_aou_rs_msgcredit_rdatacred;
logic  [1:0]        w_aou_rs_msgcredit_wrespcred;
logic  [1:0]        w_aou_rs_msgcredit_rp;

AOU_FWD_RS #(
    .DATA_WIDTH      (16           )
) u_aou_rs_msgcredit
(
    .I_CLK           ( I_CLK                        ),
    .I_RESETN        ( I_RESETN                     ),

    .I_SVALID        ( I_AOU_MSGCREDIT_CRED_VALID        ),
    .I_SDATA         ( {I_AOU_MSGCREDIT_RP, I_AOU_MSGCREDIT_WRESPCRED, I_AOU_MSGCREDIT_RDATACRED,
                    I_AOU_MSGCREDIT_WDATACRED, I_AOU_MSGCREDIT_RREQCRED, I_AOU_MSGCREDIT_WREQCRED}),
    .O_SREADY        ( O_AOU_MSGCREDIT_CRED_READY        ),

    .I_MREADY        ( w_aou_msgcredit_ready     ),
    .O_MDATA         ( {w_aou_rs_msgcredit_rp, w_aou_rs_msgcredit_wrespcred, w_aou_rs_msgcredit_rdatacred,
                    w_aou_rs_msgcredit_wdatacred, w_aou_rs_msgcredit_rreqcred, w_aou_rs_msgcredit_wreqcred}),
    .O_MVALID        ( w_aou_msgcredit_valid     )

);

assign w_writereq_message       = w_aou_tx_m_axi_aw_message;
assign w_writedata_message      = w_aou_tx_m_axi_w_message;
assign w_writeresp_message      = w_aou_tx_m_axi_b_message;
assign w_readreq_message        = w_aou_tx_m_axi_ar_message;
assign w_readdata1024b_message  = w_aou_tx_m_axi_r_message;


// Activation message in spec bit order (fields MSB-first), byte-reversed below
// into wire order. ActivateReq (AoU v0.8 Table "Activation Req Message
// Format"): MSGTYPE, MISCOP, ACTIVATIONOP, RsvdZero3, RP0 {ID, Rev, Opt}, then
// {RsvdZero14, RPn {ID, Rev, Opt}} for RP1-3, four granules. The other opcodes
// are one granule, MSGTYPE, MISCOP, ACTIVATIONOP, RsvdZero29; the DUT marks
// the DeactivateReq of AOU_CON0.DEACTIVATE_FORCE in the top RsvdZero bit
// (v0.7's PropertyReq position, MAS 7.1).
always_comb begin
    for (int n = 0; n < 4; n++)
        w_profile_cfg[n] = (n < RP_CNT) ? I_AOU_PROFILE_CFG[n] : '0;
end

assign w_misc_activation_is_req = (w_misc_activation_op == ACTOP_ACTIVATE_REQ);

assign w_misc_activate_message_byteswap      = w_misc_activation_is_req ?
    {MSG_MISC, 3'b010, w_misc_activation_op, 3'b0, w_profile_cfg[0],
     14'b0, w_profile_cfg[1], 14'b0, w_profile_cfg[2], 14'b0, w_profile_cfg[3]} :
    {MSG_MISC, 3'b010, w_misc_activation_op, w_misc_activation_prop_req, 28'b0, {40*(ACT_REQ_G-1){1'b0}}};   // MSB side = granule 0 after the byte reversal
assign w_misc_crdtgrant_message_byteswap     = {MSG_MISC, 3'b100, w_misc_crdtgrant_payload, 17'b0};

assign w_misc_activate_message = {<<8{w_misc_activate_message_byteswap}};
assign w_misc_crdtgrant_message = {<<8{w_misc_crdtgrant_message_byteswap}};


// Flit buffer writers.
//
// Every message that enters the flit buffer in a cycle goes through a writer. A writer
// rotates its messages within a window no longer than they need, a power of two of
// granules (32 for a 1024-bit WriteData or ReadData), not across all the buffer slots
// (AOU_TX_BUF_WINDOW): buffer slot n reads the rotated window at n modulo the window
// length, and a range mask per writer says which slots the writer writes. A buffer slot
// only chooses among the writers and the slot one chunk above it. The writers start at
// the write position w_wpos, the first slot that is free once the chunk taken in this
// cycle has gone. There is
//   - one writer for the short request-side messages (the WriteReqs and ReadReqs); an
//     Activation message, which enters in a cycle of its own, uses it too;
//   - one writer per WriteData lane;
//   - one writer per ReadData lane. The window of the lane-0 ReadData also holds the
//     WriteResps and the CrdtGrant.
//
// Order of the messages of one cycle in the flit buffer, from the write position up:
//   1. the ReadReqs, lane 0 first;
//   2. the WriteReqs, lane 0 first;
//   3. the WriteData lanes, lane 0 first;
//   4. the CrdtGrant;
//   5. the WriteResps, the second one first;
//   6. the ReadData lanes, lane 0 first.
// The AoU specification sets no order between messages of different classes or of
// different RPs, so this order is a design choice: it lets the short messages sit at
// fixed places of a window (the ReadReqs end at the top slot of theirs, lane 0 one message
// lower when there are two, and the WriteReqs start at its slot 0; the WriteResps end at the top slot of the lane-0 ReadData's
// window, the CrdtGrant below them) instead of each needing a shift of its own. What
// the order keeps: every WriteReq of a cycle is ahead of the WriteData of that cycle,
// one of which may be its first beat; and two messages of one class in a cycle are for different
// destination RPs, so no RP's own stream changes order.
//
// Where a message starts follows from the write position and the sizes on offer.
// The request side starts at the write position whatever else enters. The response side
// and the CrdtGrant start behind what enters of the request side; whether it does is
// the outcome of the room check or of the admission, so their possible starts are formed
// beside it and it only selects among them.
localparam int BUF_IDX_W = $clog2(BUF_DEPTH);
typedef logic [BUF_IDX_W-1:0] buf_idx_t;
typedef logic [BUF_DEPTH-1:0] buf_mask_t;

// Window length for n granules: the smallest power of two that holds them.
function automatic int unsigned f_window(input int unsigned n);
    int unsigned p;
    p = 2;
    while (p < n) p = p * 2;
    return p;
endfunction

// The flit buffer slots [start, start + size); none when size is 0. A run of size ones
// from slot 0 is moved up to the start slot, one stage per start bit, with zeros coming
// in at the bottom. Nothing wraps: bits moved past the last slot are lost, which
// happens only for a start that is not selected (f_s_mask).
function automatic buf_mask_t f_buf_mask(input buf_idx_t start, input logic [5:0] size);
    buf_mask_t cur, nxt;
    for (int unsigned n = 0; n < BUF_DEPTH; n++) cur[n] = (n < size);
    for (int unsigned b = 0; b < BUF_IDX_W; b++) begin
        for (int unsigned n = 0; n < BUF_DEPTH; n++) begin
            nxt[n] = start[b] ? ((n >= (1 << b)) && cur[(n + BUF_DEPTH - (1 << b)) % BUF_DEPTH]) : cur[n];
        end
        cur = nxt;
    end
    return cur;
endfunction

// Buffer slot of a response-side item that is off granules into its side, for each
// outcome of the room check or admission: [0] nothing ahead of the side, [1] the
// CrdtGrant ahead, [2] the request-side messages that are decided late ahead (q_tot),
// [3] both. w_s_sel is the outcome of this cycle.
typedef logic [3:0][BUF_IDX_W-1:0] s_start_t;

function automatic s_start_t f_s_start(input logic [BUF_CNT-1:0] ptr, input logic [BUF_CNT-1:0] q_tot,
                                       input logic [BUF_CNT-1:0] off);
    s_start_t at;
    at[0] = buf_idx_t'(ptr + off);
    at[1] = buf_idx_t'(ptr + (off + BUF_CNT'(CRDTGRANT_G)));
    at[2] = buf_idx_t'(ptr + (q_tot + off));
    at[3] = buf_idx_t'(ptr + (q_tot + off + BUF_CNT'(CRDTGRANT_G)));
    return at;
endfunction

// The range mask of a response-side item: one mask per possible start, formed beside
// the room check, which then selects one.
function automatic buf_mask_t f_s_mask(input s_start_t at, input logic [5:0] size, input logic [1:0] sel);
    buf_mask_t m0, m1, m2, m3;
    m0 = f_buf_mask(at[0], size);
    m1 = f_buf_mask(at[1], size);
    m2 = f_buf_mask(at[2], size);
    m3 = f_buf_mask(at[3], size);
    return sel[1] ? (sel[0] ? m3 : m2) : (sel[0] ? m1 : m0);
endfunction

// On the builds with extra lanes the whole request side enters or not, from the write
// position. With one message per class, whenever a response-side message or the
// CrdtGrant enters, the short messages are admitted: the WriteReq and ReadReq on offer
// enter exactly when their credit block is open, and a waiting CrdtGrant enters. Only the
// WriteData is decided late there.
logic [BUF_CNT-1:0] w_s_base;       // the response side's start with nothing decided late ahead of it
logic [BUF_CNT-1:0] w_s_ahead;      // granules of the request side that are decided late
logic [1:0]         w_s_sel;        // {those enter, the CrdtGrant enters}

if (BUF_ADMIT) begin : g_s_start_admit
    assign w_s_base  = w_wpos + (w_tx_req_open ? w_q_short : '0);
    assign w_s_ahead = BUF_CNT'(w_wl_g[0]);
    assign w_s_sel   = {w_buf_take_w, w_misc_crdtgrant_fifo_valid};
end else begin : g_s_start_side
    assign w_s_base  = w_wpos;
    assign w_s_ahead = g_side_tot.w_q_tot;
    assign w_s_sel   = {w_buf_take_w, w_aou_fifo_misc_crd_hs};
end

// Writers: the short request-side messages, the WriteData lanes, the ReadData lanes.
localparam int WR_QS = 0;
localparam int WR_W  = 1;
localparam int WR_R  = 1 + TX_W_LANES;
localparam int NWR   = 1 + TX_W_LANES + TX_R_LANES;

localparam int QS_WIN = f_window((QS_G > ACT_REQ_G) ? QS_G : ACT_REQ_G);
localparam int W_WIN  = f_window(W_X_G);
localparam int R_WIN  = f_window(R1024b_G);
localparam int R0_WIN = f_window(R1024b_G + B_G * TX_B_LANES + CRDTGRANT_G);

logic [NWR-1:0][BUF_DEPTH-1:0][40:0]   w_wr_slot;      // per writer and buffer slot: {MsgStart, granule}
buf_mask_t [NWR-1:0]                   w_wr_mask;      // the slots each writer writes this cycle

// The WriteReqs and ReadReqs, or the Activation message.
if (1) begin : g_wr_qs
    logic [QS_WIN-1:0][40:0]    w_win;
    logic [$clog2(QS_WIN)-1:0]  w_at;       // buffer slot, modulo the window, of window slot 0
    logic [5:0]                 w_size;

    always_comb begin
        w_win = '0;
        // The WriteReqs from window slot 0 up, lane 0 first; the ReadReqs end at the top
        // slot, lane 0 first, so both leave in the order of single grants. With one ReadReq
        // the top slot holds lane 0, with two the second lane and lane 0 the slot below.
        for (int unsigned n = 0; n < AW_G; n++) begin
            w_win[n] = {(n == 0), w_writereq_message[n*40 +: 40]};
            if (TX_AW_LANES > 1) w_win[AW_G + n] = {(n == 0), w_aou_fifo_aw_x_message[n*40 +: 40]};
        end
        for (int unsigned n = 0; n < AR_G; n++) begin
            w_win[QS_WIN - AR_G + n] = {(n == 0), w_readreq_message[n*40 +: 40]};
            if (TX_AR_LANES > 1) begin
                w_win[QS_WIN - 2*AR_G + n] = {(n == 0), w_readreq_message[n*40 +: 40]};
                if (w_aou_fifo_ar_x_valid) w_win[QS_WIN - AR_G + n] = {(n == 0), w_aou_fifo_ar_x_message[n*40 +: 40]};
            end
        end
        w_at   = $bits(w_at)'(w_wpos + w_ar_g);
        w_size = 6'(w_q_short);
        // An Activation message is alone in its cycle: every other pop waits while one
        // is pending.
        if (w_misc_activation_valid) begin
            for (int unsigned n = 0; n < ACT_REQ_G; n++) begin
                w_win[n] = {(n == 0), w_misc_activate_message[n*40 +: 40]};
            end
            w_at   = $bits(w_at)'(w_wpos);
            w_size = w_misc_activation_is_req ? 6'(ACT_REQ_G) : 6'(ACT_OTHER_G);
        end
    end

    AOU_TX_BUF_WINDOW #(.WIN(QS_WIN), .SLOTS(BUF_DEPTH)) u_window (
        .I_WINDOW ( w_win                       ),
        .I_ROT    ( w_at                        ),
        .O_SLOT   ( w_wr_slot[WR_QS]            )
    );

    assign w_wr_mask[WR_QS] = f_buf_mask(buf_idx_t'(w_wpos), w_size)
                            & {BUF_DEPTH{w_buf_take_qs || w_aou_fifo_misc_act_hs}};
end

for (genvar k = 0; k < TX_W_LANES; k++) begin : g_wr_w
    logic [W_WIN-1:0][40:0]     w_win;
    buf_idx_t                  w_at;       // buffer slot of window slot 0

    always_comb begin
        w_win = '0;
        for (int unsigned n = 0; n < W_X_G; n++) w_win[n] = {(n == 0), w_wl_msg[k][n*40 +: 40]};
        w_at = buf_idx_t'(w_wpos + w_wl_off[k]);
    end

    AOU_TX_BUF_WINDOW #(.WIN(W_WIN), .SLOTS(BUF_DEPTH)) u_window (
        .I_WINDOW ( w_win                       ),
        .I_ROT    ( w_at[$clog2(W_WIN)-1:0]     ),
        .O_SLOT   ( w_wr_slot[WR_W+k]           )
    );

    assign w_wr_mask[WR_W+k] = f_buf_mask(w_at, w_wl_g[k]) & {BUF_DEPTH{w_buf_take_w}};
end

for (genvar k = 0; k < TX_R_LANES; k++) begin : g_wr_r
    if (k == 0) begin : g_first
        // The lane-0 ReadData from window slot 0 up. Below it, ending at the top slot,
        // the WriteResps (lane 0 last), and below those the CrdtGrant. The CrdtGrant has
        // its own ready, so it may enter without the response side and the other way
        // round; either way the slots written are one run from where the response side
        // would start without it.
        logic [R0_WIN-1:0][40:0]    w_win;
        s_start_t                   w_at_s;     // start of the response side
        s_start_t                   w_at;       // start of the ReadData: buffer slot of window slot 0
        logic [$clog2(R0_WIN)-1:0]  w_at_sel;

        always_comb begin
            w_win = '0;
            for (int unsigned n = 0; n < R1024b_G; n++) w_win[n] = {(n == 0), w_rl_msg[0][n*40 +: 40]};
            for (int unsigned n = 0; n < B_G; n++) begin
                w_win[R0_WIN - B_G + n] = {(n == 0), w_writeresp_message[n*40 +: 40]};
                if (TX_B_LANES > 1) w_win[R0_WIN - 2*B_G + n] = {(n == 0), w_aou_fifo_b_x_message[n*40 +: 40]};
            end
            for (int unsigned b = 0; b <= TX_B_LANES; b++) begin
                if (w_s_short == BUF_CNT'(B_G * b)) begin
                    for (int unsigned n = 0; n < CRDTGRANT_G; n++) begin
                        w_win[R0_WIN - B_G*b - CRDTGRANT_G + n] = {(n == 0), w_misc_crdtgrant_message[n*40 +: 40]};
                    end
                end
            end
            w_at_s   = f_s_start(w_s_base, w_s_ahead, '0);
            w_at     = f_s_start(w_s_base, w_s_ahead, w_rl_off[0]);
            w_at_sel = $bits(w_at_sel)'(w_at[w_s_sel]);
        end

        AOU_TX_BUF_WINDOW #(.WIN(R0_WIN), .SLOTS(BUF_DEPTH)) u_window (
            .I_WINDOW ( w_win                           ),
            .I_ROT    ( w_at_sel                        ),
            .O_SLOT   ( w_wr_slot[WR_R]                 )
        );

        // The CrdtGrant starts where the response side would without it ([0] or [2]);
        // the WriteResps and the ReadData start behind it when it enters. The ReadData
        // never enters without the WriteResps; with one message per class the
        // WriteResps may enter without it, and then only their slots are written.
        buf_mask_t                  w_mask_s;   // the slots of the WriteResps and the ReadData

        if (BUF_ADMIT) begin : g_b_alone
            assign w_mask_s = w_buf_take_r ? f_s_mask(w_at_s, 6'(w_s_short) + w_rl_g[0], w_s_sel)
                                           : f_s_mask(w_at_s, 6'(w_s_short), w_s_sel);
        end else begin : g_b_with_r
            assign w_mask_s = f_s_mask(w_at_s, 6'(w_s_short) + w_rl_g[0], w_s_sel);
        end

        assign w_wr_mask[WR_R] = ((w_s_sel[1] ? f_buf_mask(w_at_s[2], 6'(CRDTGRANT_G))
                                              : f_buf_mask(w_at_s[0], 6'(CRDTGRANT_G)))
                                  & {BUF_DEPTH{w_aou_fifo_misc_crd_hs}})
                               | (w_mask_s & {BUF_DEPTH{w_buf_take_bs}});
    end else begin : g_lane
        logic [R_WIN-1:0][40:0]     w_win;
        s_start_t                   w_at;
        logic [$clog2(R_WIN)-1:0]   w_at_sel;

        always_comb begin
            w_win = '0;
            for (int unsigned n = 0; n < R1024b_G; n++) w_win[n] = {(n == 0), w_rl_msg[k][n*40 +: 40]};
            w_at     = f_s_start(w_s_base, w_s_ahead, w_rl_off[k]);
            w_at_sel = $bits(w_at_sel)'(w_at[w_s_sel]);
        end

        AOU_TX_BUF_WINDOW #(.WIN(R_WIN), .SLOTS(BUF_DEPTH)) u_window (
            .I_WINDOW ( w_win                           ),
            .I_ROT    ( w_at_sel                        ),
            .O_SLOT   ( w_wr_slot[WR_R+k]               )
        );

        assign w_wr_mask[WR_R+k] = f_s_mask(w_at, w_rl_g[k], w_s_sel) & {BUF_DEPTH{w_buf_take_r}};
    end
end

// Each buffer slot takes the granule of the one writer whose range holds it. The choice
// is made among the request-side writers and among the ReadData lanes first and between
// the two sides last, since the response side's ranges settle last.
logic [BUF_DEPTH-1:0]          w_slot_we;
logic [BUF_DEPTH-1:0][40:0]    w_slot_d;

always_comb begin
    for (int unsigned n = 0; n < BUF_DEPTH; n++) begin
        logic        we_q, we_s;
        logic [40:0] d_q, d_s;
        we_q = w_wr_mask[WR_QS][n];
        d_q  = w_wr_slot[WR_QS][n];
        for (int unsigned k = WR_W; k < WR_R; k++) begin
            we_q = we_q | w_wr_mask[k][n];
            if (w_wr_mask[k][n]) d_q = w_wr_slot[k][n];
        end
        we_s = w_wr_mask[WR_R][n];
        d_s  = w_wr_slot[WR_R][n];
        for (int unsigned k = WR_R + 1; k < NWR; k++) begin
            we_s = we_s | w_wr_mask[k][n];
            if (w_wr_mask[k][n]) d_s = w_wr_slot[k][n];
        end
        w_slot_we[n] = we_q | we_s;
        w_slot_d[n]  = we_s ? d_s : d_q;
    end
end

// The flit buffer as this clock edge leaves it. A slot in a writer's range takes that
// writer's granule. Every other slot takes the slot one chunk above it when the FDI stage
// takes the chunk on offer, or zero where there is no slot above, and holds otherwise.
// The write wins over the copy: the writers address the buffer as it is after the take
// (they start at w_wpos), and no slot from w_wpos up holds anything that is still wanted
// after the take. Because zeros come in at the top, every slot from the fill up holds
// zero, so the chunk on offer never shows a granule that has left already, and the empty
// slots of a frozen chunk are the zeros the packer sends for empty slots.
// The registered TX output packs from this next value.
always_comb begin
    for (int unsigned n = 0; n < BUF_DEPTH; n++) begin
        if (w_slot_we[n]) begin
            nxt_granule_buffer[n]  = w_slot_d[n][39:0];
            nxt_msgstart_buffer[n] = w_slot_d[n][40];
        end else if (w_take) begin
            nxt_granule_buffer[n]  = (n + FLIT_PACK_GRANULE_CNT < BUF_DEPTH)
                                   ? r_granule_buffer[(n + FLIT_PACK_GRANULE_CNT) % BUF_DEPTH] : 40'b0;
            nxt_msgstart_buffer[n] = (n + FLIT_PACK_GRANULE_CNT < BUF_DEPTH)
                                   && r_msgstart_buffer[(n + FLIT_PACK_GRANULE_CNT) % BUF_DEPTH];
        end else begin
            nxt_granule_buffer[n]  = r_granule_buffer[n];
            nxt_msgstart_buffer[n] = r_msgstart_buffer[n];
        end
    end
end

// The fill behind this cycle's messages: the write position and the granules of what
// enters, or those of the Activation message. Every sum is formed beside the room check
// or the admission, which selects one.
if (BUF_ADMIT) begin : g_end_admit
    always_comb begin
        logic [BUF_CNT-1:0]      base;      // behind the short messages
        logic [3:0][BUF_CNT-1:0] ends;      // by {the WriteData enters, the ReadData enters}
        base    = w_wpos + BUF_CNT'(g_buf_admit.w_sm_need);
        ends[0] = base;
        ends[1] = base + BUF_CNT'(w_rl_g[0]);
        ends[2] = base + BUF_CNT'(w_wl_g[0]);
        ends[3] = base + (BUF_CNT'(w_wl_g[0]) + BUF_CNT'(w_rl_g[0]));
        if (w_aou_fifo_misc_act_hs) begin
            w_enter_end = w_wpos
                        + (w_misc_activation_is_req ? BUF_CNT'(ACT_REQ_G) : BUF_CNT'(ACT_OTHER_G));
        end else if (g_pop_admit.w_sm_go) begin
            w_enter_end = ends[{w_buf_take_w, w_buf_take_r}];
        end else begin
            w_enter_end = w_wpos;
        end
    end
end else begin : g_end_side
    always_comb begin
        logic [3:0][BUF_CNT-1:0] ends;         // by {request side enters, response side enters}
        logic [3:0][BUF_CNT-1:0] ends_crd;     // the same with a CrdtGrant
        ends[0] = w_wpos;
        ends[1] = w_wpos + g_side_tot.w_s_tot;
        ends[2] = w_wpos + g_side_tot.w_q_tot;
        ends[3] = w_wpos + (g_side_tot.w_q_tot + g_side_tot.w_s_tot);
        for (int unsigned e = 0; e < 4; e++) ends_crd[e] = ends[e] + BUF_CNT'(CRDTGRANT_G);
        if (w_aou_fifo_misc_act_hs) begin
            w_enter_end = w_wpos
                        + (w_misc_activation_is_req ? BUF_CNT'(ACT_REQ_G) : BUF_CNT'(ACT_OTHER_G));
        end else if (w_aou_fifo_misc_crd_hs) begin
            w_enter_end = ends_crd[{w_buf_take_w, w_buf_take_r}];
        end else begin
            w_enter_end = ends[{w_buf_take_w, w_buf_take_r}];
        end
    end
end

assign nxt_buf_fill = w_enter_any ? w_enter_end
                    : w_take      ? w_fill_base
                    :               r_buf_fill;

// The buffer is clocked only when the FDI stage takes a chunk or a message enters, so
// an idle or stalled link leaves it still.
always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if (!I_RESETN) begin
        for (int unsigned n=0; n < BUF_DEPTH; n++) begin
            r_granule_buffer[n] <= 40'b0;
            r_msgstart_buffer[n] <= 1'b0;
        end
        r_buf_fill <= 'b0;

    end else if (w_take | w_enter_any) begin
       for (int unsigned n=0; n < BUF_DEPTH; n++) begin
          r_granule_buffer[n]  <= nxt_granule_buffer[n];
          r_msgstart_buffer[n] <= nxt_msgstart_buffer[n];
       end
       r_buf_fill <= nxt_buf_fill;

    end
end

// A message that enters while a chunk that is not full is frozen, or freezes at this
// edge, is written from the next chunk's first slot (w_fill_room); the gap is the slots
// left empty below it. It is cleared when the chunk leaves. Only the builds with a
// half-width PHY freeze chunks; on the others this register is constant 0.
always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if (!I_RESETN) begin
        r_gap <= '0;
    end else if (w_take) begin
        r_gap <= '0;
    end else if (w_enter_any && w_freeze_now && (r_buf_fill < BUF_CNT'(FLIT_PACK_GRANULE_CNT))) begin
        r_gap <= CHUNK_CNT'(BUF_CNT'(FLIT_PACK_GRANULE_CNT) - r_buf_fill);
    end
end


`ifdef ASSERTION_ON
// synopsys translate_off
// The writers, checked in every cycle against the messages that leave the FIFOs.
// The messages taken are walked from the write position in the order given above, each
// with the size of its FIFO head:
//   - no buffer slot is in the range of two writers, and the writers write as many slots
//     as granules enter (the fill behind them less the write position);
//   - the slots written are as many as the granules of the messages taken, and the
//     MsgStart marks written as many as the messages;
//   - each message is at its place: the slot where it starts takes its first granule
//     with MsgStart, and the slot where it ends its last granule without.
logic [BUF_CNT-1:0]     w_enter_total;      // granules that enter in this cycle, by the fill
logic                   w_chk_shared;       // a slot is in the range of two writers
logic [BUF_IDX_W:0]    w_chk_slots;        // slots written
logic [BUF_IDX_W:0]    w_chk_marks;        // MsgStart marks written
logic [9:0]            w_chk_granules;     // granules of the messages taken
logic [BUF_IDX_W:0]    w_chk_msgs;         // messages taken
logic                   w_chk_misplaced;    // a message is not at its place

// Buffer slot `slot` is written this cycle with this granule and MsgStart mark.
function automatic logic f_slot_takes(input buf_idx_t slot, input logic first, input logic [39:0] granule);
    return w_slot_we[slot] && (w_slot_d[slot] == {first, granule});
endfunction

// A message of `size` granules that starts at buffer slot `at` is there.
function automatic logic f_msg_at(input logic [9:0] at, input logic [5:0] size,
                                  input logic [40*W1024b_G-1:0] msg);
    logic ok;
    ok = f_slot_takes(buf_idx_t'(at), 1'b1, msg[0 +: 40]);
    if (size > 6'd1) ok = ok && f_slot_takes(buf_idx_t'(at + 10'(size) - 1'b1), 1'b0, msg[(size - 6'd1)*40 +: 40]);
    return ok;
endfunction

assign w_enter_total = w_enter_any ? BUF_CNT'(w_enter_end - w_wpos) : '0;

always_comb begin
    logic [9:0]          at;
    logic [5:0]          size;

    size         = '0;
    w_chk_shared = 1'b0;
    w_chk_slots  = '0;
    w_chk_marks  = '0;
    for (int unsigned n = 0; n < BUF_DEPTH; n++) begin
        logic [NWR-1:0] in_range;
        for (int unsigned k = 0; k < NWR; k++) in_range[k] = w_wr_mask[k][n];
        if (!$onehot0(in_range)) w_chk_shared = 1'b1;
        w_chk_slots = w_chk_slots + (BUF_IDX_W+1)'(w_slot_we[n]);
        w_chk_marks = w_chk_marks + (BUF_IDX_W+1)'(w_slot_we[n] && w_slot_d[n][40]);
    end

    at              = 10'(w_wpos);
    w_chk_msgs      = '0;
    w_chk_misplaced = 1'b0;
    if (w_aou_fifo_misc_act_hs) begin
        size            = w_misc_activation_is_req ? 6'(ACT_REQ_G) : 6'(ACT_OTHER_G);
        w_chk_misplaced = w_chk_misplaced | !f_msg_at(at, size, (40*W1024b_G)'(w_misc_activate_message));
        at              = at + 10'(size);
        w_chk_msgs      = w_chk_msgs + 1'b1;
    end
    if (w_aou_fifo_ar_hs) begin
        w_chk_misplaced = w_chk_misplaced | !f_msg_at(at, 6'(AR_G), (40*W1024b_G)'(w_readreq_message));
        at              = at + 10'(AR_G);
        w_chk_msgs      = w_chk_msgs + 1'b1;
        if (w_aou_fifo_ar_x_valid) begin
            w_chk_misplaced = w_chk_misplaced | !f_msg_at(at, 6'(AR_G), (40*W1024b_G)'(w_aou_fifo_ar_x_message));
            at              = at + 10'(AR_G);
            w_chk_msgs      = w_chk_msgs + 1'b1;
        end
    end
    if (w_aou_fifo_aw_hs) begin
        w_chk_misplaced = w_chk_misplaced | !f_msg_at(at, 6'(AW_G), (40*W1024b_G)'(w_writereq_message));
        at              = at + 10'(AW_G);
        w_chk_msgs      = w_chk_msgs + 1'b1;
        if (w_aou_fifo_aw_x_valid) begin
            w_chk_misplaced = w_chk_misplaced | !f_msg_at(at, 6'(AW_G), (40*W1024b_G)'(w_aou_fifo_aw_x_message));
            at              = at + 10'(AW_G);
            w_chk_msgs      = w_chk_msgs + 1'b1;
        end
    end
    if (w_aou_fifo_w_hs) begin
        size = w_wdata_granule_size;
        if (size != 6'd0) begin
            w_chk_misplaced = w_chk_misplaced | !f_msg_at(at, size, w_writedata_message);
            at              = at + 10'(size);
            w_chk_msgs      = w_chk_msgs + 1'b1;
        end
        for (int unsigned k = 0; k < XW_N; k++) begin
            size = f_w_granules(w_aou_fifo_w_x_wdlen[k], w_aou_fifo_w_x_wstrb_full[k]);
            if (w_aou_fifo_w_x_valid[k] && (size != 6'd0)) begin
                w_chk_misplaced = w_chk_misplaced | !f_msg_at(at, size, w_aou_fifo_w_x_message[k]);
                at              = at + 10'(size);
                w_chk_msgs      = w_chk_msgs + 1'b1;
            end
        end
    end
    if (w_aou_fifo_misc_crd_hs) begin
        w_chk_misplaced = w_chk_misplaced | !f_msg_at(at, 6'(CRDTGRANT_G), (40*W1024b_G)'(w_misc_crdtgrant_message));
        at              = at + 10'(CRDTGRANT_G);
        w_chk_msgs      = w_chk_msgs + 1'b1;
    end
    if (w_aou_fifo_b_hs) begin
        if (w_aou_fifo_b_x_valid) begin
            w_chk_misplaced = w_chk_misplaced | !f_msg_at(at, 6'(B_G), (40*W1024b_G)'(w_aou_fifo_b_x_message));
            at              = at + 10'(B_G);
            w_chk_msgs      = w_chk_msgs + 1'b1;
        end
        w_chk_misplaced = w_chk_misplaced | !f_msg_at(at, 6'(B_G), (40*W1024b_G)'(w_writeresp_message));
        at              = at + 10'(B_G);
        w_chk_msgs      = w_chk_msgs + 1'b1;
    end
    if (w_aou_fifo_r_hs) begin
        size = w_rdata_granule_size;
        if (size != 6'd0) begin
            w_chk_misplaced = w_chk_misplaced | !f_msg_at(at, size, (40*W1024b_G)'(w_readdata1024b_message));
            at              = at + 10'(size);
            w_chk_msgs      = w_chk_msgs + 1'b1;
        end
        for (int unsigned k = 0; k < XR_N; k++) begin
            size = f_r_granules(w_aou_fifo_r_x_rdlen[k]);
            if (w_aou_fifo_r_x_valid[k] && (size != 6'd0)) begin
                w_chk_misplaced = w_chk_misplaced | !f_msg_at(at, size, (40*W1024b_G)'(w_aou_fifo_r_x_message[k]));
                at              = at + 10'(size);
                w_chk_msgs      = w_chk_msgs + 1'b1;
            end
        end
    end
    w_chk_granules = at - 10'(w_wpos);
end

tx_buf_writers_disjoint_assertion:
    assert
        property (
            @(posedge I_CLK) disable iff (!I_RESETN)
            !w_chk_shared && (10'(w_chk_slots) == 10'(w_enter_total))
        )
        else begin
            $error("\n[%t] AOU_TX_CORE: the TX flit buffer writers write %0d slots (a slot in two writers' ranges: %0b) while %0d granules enter",
                   $time, $sampled(w_chk_slots), $sampled(w_chk_shared),
                   $sampled(w_enter_total));
            $finish;
        end

tx_buf_writers_match_messages_assertion:
    assert
        property (
            @(posedge I_CLK) disable iff (!I_RESETN)
            (10'(w_chk_slots) == w_chk_granules) && (w_chk_marks == w_chk_msgs) && !w_chk_misplaced
        )
        else begin
            $error("\n[%t] AOU_TX_CORE: the TX flit buffer writers write %0d slots with %0d MsgStart marks for %0d messages of %0d granules taken from the FIFOs (a message not at its place: %0b)",
                   $time, $sampled(w_chk_slots), $sampled(w_chk_marks), $sampled(w_chk_msgs),
                   $sampled(w_chk_granules), $sampled(w_chk_misplaced));
            $finish;
        end

// The writers place the messages on the strength of this: a second WriteReq, ReadReq or
// WriteResp and an extra WriteData or ReadData lane are on offer only beside lane 0 of
// their class, so they are taken only with it.
tx_buf_second_beside_first_assertion:
    assert
        property (
            @(posedge I_CLK) disable iff (!I_RESETN)
            (!w_aou_fifo_aw_x_valid || w_aou_fifo_awvalid) && (!w_aou_fifo_ar_x_valid || w_aou_fifo_arvalid)
            && (!w_aou_fifo_b_x_valid || w_aou_fifo_bvalid)
            && (!(|w_aou_fifo_w_x_valid) || w_aou_fifo_wvalid) && (!(|w_aou_fifo_r_x_valid) || w_aou_fifo_rvalid)
        )
        else begin
            $error("\n[%t] AOU_TX_CORE: a second WriteReq, ReadReq or WriteResp or an extra WriteData or ReadData lane is on offer to the TX flit buffer without lane 0 of its class", $time);
            $finish;
        end
// synopsys translate_on
`endif


// Granules in the chunk on offer: those in slots 0 to FLIT_PACK_GRANULE_CNT-1 below the
// fill. Once the OUT_MUX has sent the lower half of a chunk (w_flit_fifo_chunk_partial)
// the count is frozen in r_chunk_end until the upper half goes, so messages popped
// meanwhile wait for the next chunk.
logic [CHUNK_CNT-1:0]   w_chunk_end_live;
logic [CHUNK_CNT-1:0]   r_chunk_end;

assign w_chunk_end_live = (r_buf_fill >= BUF_CNT'(FLIT_PACK_GRANULE_CNT)) ? CHUNK_CNT'(FLIT_PACK_GRANULE_CNT)
                                                                         : CHUNK_CNT'(r_buf_fill);
assign w_chunk_end      = w_flit_fifo_chunk_partial ? r_chunk_end : w_chunk_end_live;

// The same per slot of the chunk, for the packer: slot n holds a granule when n is below
// the fill (n is always below one chunk), or below the frozen count.
typedef logic [FLIT_PACK_GRANULE_CNT-1:0] chunk_vld_t;

function automatic chunk_vld_t f_chunk_vld(input logic [BUF_CNT-1:0] cnt);
    chunk_vld_t v;
    for (int unsigned n = 0; n < FLIT_PACK_GRANULE_CNT; n++) v[n] = (n < cnt);
    return v;
endfunction

chunk_vld_t             w_chunk_vld;

assign w_chunk_vld      = w_flit_fifo_chunk_partial ? f_chunk_vld(BUF_CNT'(r_chunk_end)) : f_chunk_vld(r_buf_fill);

// The chunk on offer in the next cycle keeps a frozen window when its lower half
// goes now or its upper half waits.
assign w_flit_fifo_chunk_partial_nxt = w_flit_fifo_lower_taken || (w_flit_fifo_chunk_partial && !w_flit_fifo_ready);

always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if (!I_RESETN) begin
        r_chunk_end <= 'b0;
    end else begin
        r_chunk_end <= w_chunk_end;
    end
end

`ifdef ASSERTION_ON
// synopsys translate_off
// The flit buffer's bookkeeping, checked in every cycle.
logic [9:0] r_chk_held;         // granules that entered and that the FDI stage has not taken
logic       w_chk_not_zero;     // a slot that must be empty holds a granule or a MsgStart mark

always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if (!I_RESETN) begin
        r_chk_held <= '0;
    end else begin
        r_chk_held <= r_chk_held + 10'(w_enter_total) - (w_take ? 10'(w_chunk_end) : 10'd0);
    end
end

always_comb begin
    w_chk_not_zero = 1'b0;
    for (int unsigned n = 0; n < BUF_DEPTH; n++) begin
        if ((n >= r_buf_fill)
            || ((r_gap != '0) && (n >= r_chunk_end) && (n < FLIT_PACK_GRANULE_CNT))) begin
            if ((r_granule_buffer[n] != 40'b0) || r_msgstart_buffer[n]) w_chk_not_zero = 1'b1;
        end
    end
end

// Every entry, of any message class, fits behind what is left once the chunk taken in
// the same cycle has gone.
tx_buf_entry_fits_assertion:
    assert
        property (
            @(posedge I_CLK) disable iff (!I_RESETN)
            w_enter_any |-> ((32'(w_wpos) + 32'(w_chk_granules)) <= BUF_DEPTH)
        )
        else begin
            $error("\n[%t] AOU_TX_CORE: %0d granules entered the TX flit buffer at slot %0d, past its %0d slots",
                   $time, $sampled(w_chk_granules), $sampled(w_wpos), BUF_DEPTH);
            $finish;
        end

tx_buf_counters_in_range_assertion:
    assert
        property (
            @(posedge I_CLK) disable iff (!I_RESETN)
            (r_buf_fill <= BUF_CNT'(BUF_DEPTH)) && (r_gap <= CHUNK_CNT'(FLIT_PACK_GRANULE_CNT))
        )
        else begin
            $error("\n[%t] AOU_TX_CORE: the TX flit buffer's fill is %0d (%0d slots) or the gap in its frozen chunk is %0d (a chunk is %0d granules)",
                   $time, $sampled(r_buf_fill), BUF_DEPTH, $sampled(r_gap), FLIT_PACK_GRANULE_CNT);
            $finish;
        end

// Every slot from the fill up holds zero, and so do the empty slots of a frozen chunk
// that messages were written behind. So no granule that has left, and no empty slot, can
// be sent as data.
tx_buf_free_slots_zero_assertion:
    assert
        property (
            @(posedge I_CLK) disable iff (!I_RESETN)
            !w_chk_not_zero
        )
        else begin
            $error("\n[%t] AOU_TX_CORE: a slot of the TX flit buffer at or above the fill (%0d), or an empty slot of its frozen chunk (%0d granules, gap %0d), is not zero",
                   $time, $sampled(r_buf_fill), $sampled(r_chunk_end), $sampled(r_gap));
            $finish;
        end

// Nothing is lost or repeated: the granules that entered less those the FDI stage took
// are the fill less the gap.
tx_buf_conservation_assertion:
    assert
        property (
            @(posedge I_CLK) disable iff (!I_RESETN)
            r_chk_held == 10'(w_buf_waiting)
        )
        else begin
            $error("\n[%t] AOU_TX_CORE: the TX flit buffer counts %0d granules waiting (fill %0d, gap %0d), but %0d entered and were not taken",
                   $time, $sampled(w_buf_waiting), $sampled(r_buf_fill), $sampled(r_gap), $sampled(r_chk_held));
            $finish;
        end

// When a chunk that is not full and not frozen leaves, the whole content of the flit
// buffer has left with it: the fill is then exactly this cycle's entries.
tx_buf_short_chunk_leaves_whole_assertion:
    assert
        property (
            @(posedge I_CLK) disable iff (!I_RESETN)
            (w_take && !w_flit_fifo_chunk_partial && (r_buf_fill < BUF_CNT'(FLIT_PACK_GRANULE_CNT)))
            |-> (nxt_buf_fill == w_enter_total)
        )
        else begin
            $error("\n[%t] AOU_TX_CORE: a chunk of %0d granules left the TX flit buffer and %0d entered, but the fill becomes %0d",
                   $time, $sampled(r_buf_fill), $sampled(w_enter_total), $sampled(nxt_buf_fill));
            $finish;
        end

// The gap is there only while a chunk is frozen, and with the frozen chunk it makes up
// one whole chunk, so the messages behind it are at slot 0 once the chunk has left.
tx_buf_gap_in_frozen_chunk_assertion:
    assert
        property (
            @(posedge I_CLK) disable iff (!I_RESETN)
            (r_gap != '0) |-> (w_flit_fifo_chunk_partial && (r_buf_fill >= BUF_CNT'(FLIT_PACK_GRANULE_CNT))
                               && ((32'(r_chunk_end) + 32'(r_gap)) == FLIT_PACK_GRANULE_CNT))
        )
        else begin
            $error("\n[%t] AOU_TX_CORE: the TX flit buffer has a gap of %0d slots with a chunk of %0d granules that is not frozen, or that the gap does not fill up to %0d (fill %0d)",
                   $time, $sampled(r_gap), $sampled(r_chunk_end), FLIT_PACK_GRANULE_CNT, $sampled(r_buf_fill));
            $finish;
        end

// A frozen chunk is released only when the FDI stage takes it. The PHY select of a
// two-FDI build is taken to be static while a chunk is part sent: if it changed then,
// the chunk would be offered again whole on the other PHY.
tx_buf_freeze_ends_with_take_assertion:
    assert
        property (
            @(posedge I_CLK) disable iff (!I_RESETN)
            (w_flit_fifo_chunk_partial && !w_take) |=> w_flit_fifo_chunk_partial
        )
        else begin
            $error("\n[%t] AOU_TX_CORE: a part-sent chunk stopped being frozen without the FDI stage taking it", $time);
            $finish;
        end

// The writers place the messages on the strength of this: the WriteData or the ReadData
// never enters without the short messages of its side that are on offer.
tx_buf_data_with_short_assertion:
    assert
        property (
            @(posedge I_CLK) disable iff (!I_RESETN)
            (!w_buf_take_w || w_buf_take_qs) && (!w_buf_take_r || w_buf_take_bs)
        )
        else begin
            $error("\n[%t] AOU_TX_CORE: the TX flit buffer takes a WriteData without the WriteReq and ReadReq on offer, or a ReadData without the WriteResp on offer", $time);
            $finish;
        end

if (BUF_ADMIT) begin : g_admit_assertions
    // The depth of the flit buffer follows from this: a message enters only while it
    // starts below the admission limit, so the fill stays at or below the limit less one
    // plus the longest entry.
    tx_buf_fill_within_admission_bound_assertion:
        assert
            property (
                @(posedge I_CLK) disable iff (!I_RESETN)
                w_enter_any |-> ((32'(w_wpos) + 32'(w_chk_granules)) <= (ADM_LIMIT - 1 + ADM_MAX_ENTRY))
            )
            else begin
                $error("\n[%t] AOU_TX_CORE: %0d granules entered the TX flit buffer at slot %0d, past the bound of the admission limit %0d less one plus the longest entry %0d",
                       $time, $sampled(w_chk_granules), $sampled(w_wpos), ADM_LIMIT, ADM_MAX_ENTRY);
                $finish;
            end

    // When any message of the AXI classes or the CrdtGrant enters, every short message
    // on offer whose credit block is open enters too. The response side's start and the
    // order of a WriteReq ahead of its WriteData rely on it.
    tx_buf_short_messages_enter_assertion:
        assert
            property (
                @(posedge I_CLK) disable iff (!I_RESETN)
                (w_aou_fifo_aw_hs || w_aou_fifo_w_hs || w_aou_fifo_ar_hs || w_aou_fifo_b_hs || w_aou_fifo_r_hs
                 || w_aou_fifo_misc_crd_hs)
                |-> ((!(w_aou_fifo_awvalid && w_tx_req_open) || w_aou_fifo_aw_hs)
                     && (!(w_aou_fifo_arvalid && w_tx_req_open) || w_aou_fifo_ar_hs)
                     && (!(w_aou_fifo_bvalid && I_TX_RSP_CREDIT_BLOCKn) || w_aou_fifo_b_hs)
                     && (!w_misc_crdtgrant_fifo_valid || w_aou_fifo_misc_crd_hs))
            )
            else begin
                $error("\n[%t] AOU_TX_CORE: a message entered the TX flit buffer while a WriteReq, ReadReq, WriteResp or CrdtGrant on offer was left behind", $time);
                $finish;
            end
end

initial begin
    if (BUF_ADMIT && (ADM_LIMIT <= SHORT_G)) $fatal(1, "AOU_TX_CORE: the admission limit (%0d) does not leave room for the short messages of a cycle (%0d granules) in an empty flit buffer", ADM_LIMIT, SHORT_G);
    if (BUF_DEPTH < FLIT_PACK_GRANULE_CNT) $fatal(1, "AOU_TX_CORE: the flit buffer (%0d slots) is shorter than one chunk (%0d granules)", BUF_DEPTH, FLIT_PACK_GRANULE_CNT);
    if (BUF_DEPTH < ACT_REQ_G) $fatal(1, "AOU_TX_CORE: the flit buffer (%0d slots) is shorter than an ActivateReq (%0d granules)", BUF_DEPTH, ACT_REQ_G);
end
// synopsys translate_on
`endif

always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if (!I_RESETN) begin
        r_flit_packing_state <= '0;
    end else begin
        r_flit_packing_state <= nxt_flit_packing_state;
    end
end

assign nxt_flit_packing_state = (w_flit_fifo_valid && w_flit_fifo_ready) ?
                                ((r_flit_packing_state == FLIT_LAST_PACK_STATE) ? '0 : (r_flit_packing_state + 1'b1)) :
                                r_flit_packing_state;

always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if (!I_RESETN) begin
        r_tx_activation_valid <= 0;

    end else if (w_aou_fifo_misc_act_hs) begin
        //if activation start = always valid
        if (w_misc_activation_op == 3'b001 || w_misc_activation_op == 3'b000) r_tx_activation_valid <= 1'b1;
        //if deactivation start = valid until pending end.
    end else if(I_STATUS_DISABLED && ((r_buf_fill == '0) && (r_flit_packing_state == FLIT_LAST_PACK_STATE)) && w_flit_fifo_ready) begin
        r_tx_activation_valid <= 1'b0;
    end
end

//w_flit_fifo_valid is always 1 when TX activation is valid
logic [7:0] w_flit_fifo_valid_timeout;
logic w_flit_fifo_valid_out_valid;

always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if (!I_RESETN) begin
        w_flit_fifo_valid_timeout <= 8'b0;
    end else if (!w_flit_fifo_valid) begin
        w_flit_fifo_valid_timeout <=  w_flit_fifo_valid_timeout + 1;
    end else if (w_flit_fifo_valid && w_flit_fifo_ready) begin
        w_flit_fifo_valid_timeout <= 8'b0;
    end
end

assign w_flit_fifo_valid_out_valid = (w_flit_fifo_valid_timeout == I_AOU_TX_LP_MODE_THRESHOLD);

// ---------------------------------------------------------------------------
// LP-mode "engaged" gate
// ---------------------------------------------------------------------------
// LP-mode behavior is deliberately delayed until the activation handshake has
// fully completed *on the wire*. The activation FSM transitions to ENABLED as
// soon as it has decided to send ACTIVATE_ACK (push-into-activation-FIFO),
// which is earlier than the actual on-FDI transmission of that ACK. Engaging
// LP-mode at that moment can starve the partner because:
//   - LP-mode flit-trigger gates flit launch on real work, and
//   - LP-mode w_misc_activation_ready only pops at state==0 && flit buffer empty.
// If the ACK is still sitting in the activation FIFO (or in flight in the
// current flit) when LP-mode kicks in, it can get stranded.
//
// We therefore engage LP-mode only when ALL of the following hold:
//   1. I_STATUS_ENABLED      : FSM has fully completed its 4-flag handshake
//                              (TX REQ/ACK pushed, RX REQ/ACK received).
//   2. !w_misc_activation_valid : activation FIFO is drained, no more REQ/ACK
//                                 waiting to be popped onto the flit buffer.
//   3. !r_act_in_flight      : no activation message is currently riding in
//                              the flit being assembled (i.e., a previously
//                              popped activate has fully exited the flit_fifo).
//
// Until all three are met, we fall back to the legacy non-LP behavior so the
// heartbeat keeps emitting flits and the activation messages flow naturally.
// Note: protocol allows only 1 activate message per flit; this is preserved
// by w_misc_activation_ready in both engaged and non-engaged branches.
logic r_act_in_flight;
wire  w_flit_pack_completed = w_flit_fifo_valid && w_flit_fifo_ready
                              && (r_flit_packing_state == FLIT_LAST_PACK_STATE);

always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if (!I_RESETN) begin
        r_act_in_flight <= 1'b0;
    end else if (w_aou_fifo_misc_act_hs) begin
        // Activation pop happens at chunk 0 (state==0 && flit buffer empty); the
        // activate granule is now part of the flit being assembled.
        r_act_in_flight <= 1'b1;
    end else if (w_flit_pack_completed) begin
        // Flit's last chunk fired; the activate is now on the wire.
        r_act_in_flight <= 1'b0;
    end
end

logic r_msgcredit_port_valid;

always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if (!I_RESETN) begin
        r_msgcredit_port_valid <= 1'b0;
    end else if (I_AOU_MSGCREDIT_CRED_VALID) begin
        r_msgcredit_port_valid <= |{I_AOU_MSGCREDIT_WREQCRED, I_AOU_MSGCREDIT_RREQCRED, I_AOU_MSGCREDIT_WDATACRED
                                    , I_AOU_MSGCREDIT_RDATACRED, I_AOU_MSGCREDIT_WRESPCRED};
    end
end

// AoU 4.4 (as updated for the next revision): no request message shares a flit with an
// Activation message. One CrdtGrant may follow an ActivateReq or ActivateAck, and
// WriteResp and ReadData may follow a DeactivateReq, so only the request side is held.
// The Activation message enters at granule 0 in a cycle of its own; from then until the
// last chunk of its flit is taken, WriteReq, WriteData and ReadReq stay in their FIFOs.
// A message popped in the cycle the last chunk is taken is written behind that chunk and
// leaves in the next flit. Without the hold, requests kept back during DISABLED left in
// the ActivateAck's flit, and requests still allowed after the remote die's
// DeactivateReq left in the DeactivateAck's flit.
assign w_tx_req_open = I_TX_REQ_CREDIT_BLOCKn && !(r_act_in_flight && !w_flit_pack_completed);

assign w_lp_engaged = I_AOU_TX_LP_MODE && I_STATUS_ENABLED
                    && (!w_misc_activation_valid) && (!r_act_in_flight);

// ---------------------------------------------------------------------------
// Flit launch trigger
// ---------------------------------------------------------------------------
// LP engaged:
//   - threshold != 0: existing periodic heartbeat preserved (every threshold+1
//                     cycles while activation is valid) so legacy CSR semantics
//                     are unchanged for non-zero thresholds.
//   - threshold == 0: heartbeat is inert; flits may launch on the current MsgCredit payload or
//                     a previously latched MsgCredit presence via r_msgcredit_port_valid.
//                     This preserves the legacy latched-credit behavior while LP engagement/pop gating is fixed.
// LP not engaged (handshake in progress / non-LP):
//   Legacy behavior: fire whenever the flit buffer is not empty, mid-flit, or activation
//   has started (r_tx_activation_valid). This guarantees the activation FIFO
//   gets drained quickly during bring-up.
//
// Note on the MsgCredit gate (threshold == 0):
//   AOU_RX_CRD_CTRL drives I_AOU_MSGCREDIT_CRED_VALID = ~I_STATUS_DISABLED, i.e.
//   it stays asserted as long as the link is up regardless of the actual credit
//   payload. Triggering on that bare valid would cause LP-engaged DUTs to emit
//   a continuous stream of empty flits with all-zero MsgCredit fields. Inspect
//   the live credit payload directly so flits only launch when there is at
//   least one real credit to return. (FWD_RS r_mdata still carries the actual
//   chunk-2 payload at handshake time, so credit accounting is unchanged.)

logic w_flit_header_credit_valid;
logic w_aou_tx_axi_tr_pending;

assign w_flit_header_credit_valid = w_aou_msgcredit_valid && |{
        w_aou_rs_msgcredit_wrespcred, w_aou_rs_msgcredit_rdatacred,
        w_aou_rs_msgcredit_wdatacred, w_aou_rs_msgcredit_rreqcred,
        w_aou_rs_msgcredit_wreqcred
    };

logic w_lp_mode_thres_val;

assign w_lp_mode_thres_val = (I_AOU_TX_LP_MODE_THRESHOLD == 'b0) ?  {w_flit_header_credit_valid || r_msgcredit_port_valid} : w_flit_fifo_valid_out_valid;


// w_flit_fifo_chunk_partial: the OUT_MUX has sent part of a chunk (the lower half,
// with today's 2:1 split) that is not yet acknowledged. r_flit_packing_state only
// holds valid from chunk 1 on, so without this term an LP-engaged trigger
// (TX_LP_MODE, threshold or credit) falling during chunk 0 would cut the flit
// after one FDI beat.
assign w_flit_fifo_valid = w_flit_fifo_chunk_partial || (w_lp_engaged
    ? ((r_buf_fill != '0) ||
         (r_flit_packing_state != '0) ||
         (r_tx_activation_valid && w_lp_mode_thres_val))
      : ((r_buf_fill != '0) ||
         (r_flit_packing_state != '0) ||
         r_tx_activation_valid));


assign O_AOU_TX_PENDING = w_aou_fifo_awvalid || w_aou_fifo_wvalid || w_aou_fifo_bvalid
                        || w_aou_fifo_arvalid || w_aou_fifo_rvalid || (r_buf_fill != '0) || w_aou_tx_axi_hs;

assign O_AOU_TX_AXI_TR_PENDING = w_aou_fifo_awvalid || w_aou_fifo_wvalid || w_aou_fifo_bvalid || w_aou_fifo_arvalid || w_aou_fifo_rvalid || w_aou_tx_axi_hs
                                || |I_AOU_TX_AXI_AWVALID || |I_AOU_TX_AXI_WVALID || |I_AOU_TX_AXI_ARVALID || |w_aou_tx_b_fifo_svalid || |I_AOU_TX_AXI_RVALID;

assign w_aou_tx_axi_tr_pending = w_aou_fifo_awvalid || w_aou_fifo_wvalid || w_aou_fifo_bvalid || w_aou_fifo_arvalid || w_aou_fifo_rvalid || w_aou_tx_axi_hs;

// Three packing pipelines. Exactly one elaborates per config:
//   FDI_PACK_WD <= 512  -> g_pack_4step (quarter-flit per cycle, 12 granules)
//   FDI_PACK_WD == 2048 -> g_pack_1step (whole flit per cycle, 48 granules)
//   FDI_PACK_WD == 1024 -> g_pack_2step (half-flit per cycle, 24 granules)
generate if (FDI_PACK_WD < 1024) begin : g_pack_4step
    logic [64*8-1:0]    w_flit_fifo_data;
    logic [64*8-1:0]    w_flit_chunk;
    logic [16-1:0]      w_a_half_header;
    logic [16-1:0]      w_b_half_header;

    // Pack sources: the look-ahead (next) state and flit buffer when TX_NXT_PACKING_EN,
    // the current registered state and flit buffer otherwise.
    flit_packing_state_t         w_pack_state;
    chunk_vld_t                  w_pack_vld;          // slots of the chunk packed that hold a granule
    logic [40-1:0]               w_pack_granule  [BUF_DEPTH-1:0];
    logic                        w_pack_msgstart [BUF_DEPTH-1:0];

    if (TX_NXT_PACKING_EN != 0) begin : g_src_nxt
        assign w_pack_state         = nxt_flit_packing_state;
        assign w_pack_vld           = w_flit_fifo_chunk_partial_nxt ? w_chunk_vld : f_chunk_vld(nxt_buf_fill);
        assign w_pack_granule       = nxt_granule_buffer;
        assign w_pack_msgstart      = nxt_msgstart_buffer;
    end else begin : g_src_cur
        assign w_pack_state         = r_flit_packing_state;
        assign w_pack_vld           = w_chunk_vld;
        assign w_pack_granule       = r_granule_buffer;
        assign w_pack_msgstart      = r_msgstart_buffer;
    end

    // Output stage: registered chunk when TX_NXT_PACKING_EN, combinational otherwise.
    if (TX_NXT_PACKING_EN != 0) begin : g_out_reg
        logic [64*8-1:0]    r_flit_fifo_data;
        always_ff @ (posedge I_CLK or negedge I_RESETN) begin
            if (!I_RESETN) begin
                r_flit_fifo_data <= 'd0;
            end else if (w_misc_activation_valid || w_flit_fifo_valid || w_aou_tx_axi_tr_pending || w_misc_crdtgrant_fifo_valid) begin
                r_flit_fifo_data <= w_flit_fifo_data;
            end
        end
        assign w_flit_chunk = r_flit_fifo_data;
    end else begin : g_out_comb
        assign w_flit_chunk = w_flit_fifo_data;
    end

    always_comb begin
        //flit chunk
    
        case (w_pack_state)
            2'b00: begin
                w_a_half_header[2*8-1:0] = 16'b0000_0000_1100_0000;  //flit header 
            end
            2'b01: begin
                w_a_half_header[0 +: 4] = 4'b0000; //RSVD
                for (int unsigned n=0; n<12; n++) begin
                    if (w_pack_vld[n]) begin
                        w_a_half_header[4 + n +: 1] = w_pack_msgstart[n];
                    end else begin
                        w_a_half_header[4 + n +: 1] = 1'b0;
                    end
                end
            end
            2'b10: begin
                w_a_half_header[0 +: 16] = w_aou_msgcredit_valid ? {w_aou_rs_msgcredit_rp, w_aou_rs_msgcredit_wrespcred, w_aou_rs_msgcredit_rdatacred,
                                            w_aou_rs_msgcredit_wdatacred, w_aou_rs_msgcredit_rreqcred, w_aou_rs_msgcredit_wreqcred} : 16'b0;
            end
        //4 flit chunk
            default: begin
                w_a_half_header[0+: 4] = 4'b0000; //RSVD
                for (int unsigned n=0; n<12; n++) begin
                    if (w_pack_vld[n]) begin
                        w_a_half_header[4 + n +: 1] = w_pack_msgstart[n];
                    end else begin
                        w_a_half_header[4 + n +: 1] = 1'b0;
                    end
                end
            end
        endcase
    
        case (w_pack_state)
            2'b00: begin
                for (int unsigned n=0; n<12; n++) begin
                    if (w_pack_vld[n]) begin
                        w_b_half_header[4 + n +: 1] = w_pack_msgstart[n];
                    end else begin
                        w_b_half_header[4 + n +: 1] = 1'b0;
                    end
                end
                w_b_half_header[0 +: 4] = 4'b0000; //RSVD
            end
            2'b01: begin
                w_b_half_header[0 +: 16] = 16'b0;
            end
            2'b10: begin
                for (int unsigned n=0; n<12; n++) begin
                    if (w_pack_vld[n]) begin
                        w_b_half_header[4 + n +: 1] = w_pack_msgstart[n];
                    end else begin
                        w_b_half_header[4 + n +: 1] = 1'b0;
                    end
                        
                end
                w_b_half_header[0 +: 4] = 4'b0000; //RSVD
            end
        //4 flit chunk
            default: begin
                w_b_half_header[0 +: 16] = 16'b0;
            end
        endcase
        
        w_flit_fifo_data[0 +: 16] = w_a_half_header;
        w_flit_fifo_data[64 * 8 -1 -: 16] = w_b_half_header;
    
        for (int unsigned n=0; n<12; n++) begin
            if (w_pack_vld[n]) begin
                w_flit_fifo_data[16 + 40*n +: 40] = w_pack_granule[n];
            end else begin
                w_flit_fifo_data[16 + 40*n +: 40] = 40'b0;
            end
        end
    
    end

    assign w_aou_msgcredit_ready = w_flit_fifo_valid && w_flit_fifo_ready && (r_flit_packing_state == 2'b10);


    `ifdef TWO_PHY
        // Two-PHY + 4-step packing (FDI_IF_WD0 = 256, FDI_IF_WD1 = 512):
        //   out-mux splits flit across the two PHY streams, one REV_RS per PHY.
        logic                                w_fdi_pl_0_trdy;
        logic [FDI_IF_WD0-1:0]               w_fdi_lp_0_data;
        logic                                w_fdi_lp_0_valid;
        logic [FDI_IF_WD1-1:0]               w_flit_fifo_in_data;

        logic                                w_fdi_pl_1_trdy;
        logic [FDI_IF_WD1-1:0]               w_fdi_lp_1_data;
        logic                                w_fdi_lp_1_valid;

        assign w_flit_fifo_in_data = w_flit_chunk;

        AOU_TX_CORE_OUT_MUX #(
            .FDI_IF_WD           ( FDI_IF_WD1           )
        ) u_aou_tx_core_out_mux
        (
            .I_CLK               ( I_CLK                ),
            .I_RESETN            ( I_RESETN             ),

            .I_PHY_TYPE          ( I_PHY_TYPE           ),

            .O_FDI_PL_TRDY       ( w_flit_fifo_ready    ),
            .O_CHUNK_PARTIAL     ( w_flit_fifo_chunk_partial ),
            .O_LOWER_TAKEN       ( w_flit_fifo_lower_taken ),
            .I_FDI_LP_DATA       ( w_flit_fifo_in_data  ),
            .I_FDI_LP_VALID      ( w_flit_fifo_valid    ),

            .I_FDI_PL_0_TRDY     ( w_fdi_pl_0_trdy      ),
            .O_FDI_LP_0_DATA     ( w_fdi_lp_0_data      ),
            .O_FDI_LP_0_VALID    ( w_fdi_lp_0_valid     ),

            .I_FDI_PL_1_TRDY     ( w_fdi_pl_1_trdy      ),
            .O_FDI_LP_1_DATA     ( w_fdi_lp_1_data      ),
            .O_FDI_LP_1_VALID    ( w_fdi_lp_1_valid     )
        );

        AOU_REV_RS #(
            .DATA_WIDTH         (FDI_IF_WD0)
        ) u_aou_tx_core_phy0_rs
        (
            .I_CLK              ( I_CLK              ),
            .I_RESETN           ( I_RESETN           ),

            .I_SVALID           ( w_fdi_lp_0_valid   ),
            .O_SREADY           ( w_fdi_pl_0_trdy    ),
            .I_SDATA            ( w_fdi_lp_0_data    ),

            .O_MVALID           ( O_FDI_LP_VALID_0   ),
            .I_MREADY           ( I_FDI_PL_TRDY_0    ),
            .O_MDATA            ( O_FDI_LP_DATA_0    )
        );

        AOU_REV_RS #(
            .DATA_WIDTH         (FDI_IF_WD1)
        ) u_aou_tx_core_phy1_rs
        (
            .I_CLK              ( I_CLK              ),
            .I_RESETN           ( I_RESETN           ),

            .I_SVALID           ( w_fdi_lp_1_valid   ),
            .O_SREADY           ( w_fdi_pl_1_trdy    ),
            .I_SDATA            ( w_fdi_lp_1_data    ),

            .O_MVALID           ( O_FDI_LP_VALID_1   ),
            .I_MREADY           ( I_FDI_PL_TRDY_1    ),
            .O_MDATA            ( O_FDI_LP_DATA_1    )
        );
    `else
        // Single-PHY + 4-step packing. Two sub-cases:
        //   FDI_IF_WD0 == 256 (FDI_32B): out-mux with PHY1 tied, one REV_RS
        //   FDI_IF_WD0 == 512 (FDI_64B): direct REV_RS, no out-mux needed
        if (FDI_IF_WD0 == 256) begin : g_sp_32b
            logic                                w_fdi_pl_0_trdy;
            logic [FDI_IF_WD0-1:0]               w_fdi_lp_0_data;
            logic                                w_fdi_lp_0_valid;
            logic [FDI_IF_WD1-1:0]               w_flit_fifo_in_data;

            assign w_flit_fifo_in_data = w_flit_chunk;

            AOU_TX_CORE_OUT_MUX #(
                .FDI_IF_WD           ( FDI_IF_WD1           )
            ) u_aou_tx_core_out_mux
            (
                .I_CLK               ( I_CLK                ),
                .I_RESETN            ( I_RESETN             ),

                .I_PHY_TYPE          ( 1'b0                 ),

                .O_FDI_PL_TRDY       ( w_flit_fifo_ready    ),
                .O_CHUNK_PARTIAL     ( w_flit_fifo_chunk_partial ),
                .O_LOWER_TAKEN       ( w_flit_fifo_lower_taken ),
                .I_FDI_LP_DATA       ( w_flit_fifo_in_data  ),
                .I_FDI_LP_VALID      ( w_flit_fifo_valid    ),

                .I_FDI_PL_0_TRDY     ( w_fdi_pl_0_trdy      ),
                .O_FDI_LP_0_DATA     ( w_fdi_lp_0_data      ),
                .O_FDI_LP_0_VALID    ( w_fdi_lp_0_valid     ),

                .I_FDI_PL_1_TRDY     ( 1'b0                 ),
                .O_FDI_LP_1_DATA     (                      ),
                .O_FDI_LP_1_VALID    (                      )
            );

            AOU_REV_RS #(
                .DATA_WIDTH         (FDI_IF_WD0)
            ) u_aou_tx_core_phy0_rs
            (
                .I_CLK              ( I_CLK                 ),
                .I_RESETN           ( I_RESETN              ),

                .I_SVALID           ( w_fdi_lp_0_valid      ),
                .O_SREADY           ( w_fdi_pl_0_trdy       ),
                .I_SDATA            ( w_fdi_lp_0_data       ),

                .O_MVALID           ( O_FDI_LP_VALID_0      ),
                .I_MREADY           ( I_FDI_PL_TRDY_0       ),
                .O_MDATA            ( O_FDI_LP_DATA_0       )
            );
        end else begin : g_sp_64b
            logic [FDI_IF_WD0-1:0]               w_flit_fifo_in_data;

            assign w_flit_fifo_in_data = w_flit_chunk;

            assign w_flit_fifo_chunk_partial = 1'b0;
            assign w_flit_fifo_lower_taken = 1'b0;

            AOU_REV_RS #(
                .DATA_WIDTH         (FDI_IF_WD0)
            ) u_aou_tx_core_phy0_rs
            (
                .I_CLK              ( I_CLK                 ),
                .I_RESETN           ( I_RESETN              ),

                .I_SVALID           ( w_flit_fifo_valid     ),
                .O_SREADY           ( w_flit_fifo_ready     ),
                .I_SDATA            ( w_flit_fifo_in_data   ),

                .O_MVALID           ( O_FDI_LP_VALID_0      ),
                .I_MREADY           ( I_FDI_PL_TRDY_0       ),
                .O_MDATA            ( O_FDI_LP_DATA_0       )
            );
        end
    `endif


end else if (FDI_PACK_WD == 2048) begin : g_pack_1step
    // Whole 256 B flit per cycle: both half flits from one 48-granule window
    // of the flit buffer. Half 0 carries the flit header, half 1 the MsgCredit; each
    // half carries the MsgStart bits of its own 24 granules.
    logic [64*8*4-1:0]    w_flit_fifo_data;
    logic [64*8*4-1:0]    w_flit_chunk;
    logic [16-1:0]        w_msgstart_q [4];       // MsgStart of granules 12q .. 12q+11

    chunk_vld_t                  w_pack_vld;          // slots of the chunk packed that hold a granule
    logic [40-1:0]               w_pack_granule  [BUF_DEPTH-1:0];
    logic                        w_pack_msgstart [BUF_DEPTH-1:0];

    if (TX_NXT_PACKING_EN != 0) begin : g_src_nxt
        // Same form as the narrower packers; a 256-byte FDI never has a short chunk
        // held, so this is always the count of the next fill.
        assign w_pack_vld           = w_flit_fifo_chunk_partial_nxt ? w_chunk_vld : f_chunk_vld(nxt_buf_fill);
        assign w_pack_granule       = nxt_granule_buffer;
        assign w_pack_msgstart      = nxt_msgstart_buffer;
    end else begin : g_src_cur
        assign w_pack_vld           = w_chunk_vld;
        assign w_pack_granule       = r_granule_buffer;
        assign w_pack_msgstart      = r_msgstart_buffer;
    end

    if (TX_NXT_PACKING_EN != 0) begin : g_out_reg
        logic [64*8*4-1:0]    r_flit_fifo_data;
        always_ff @ (posedge I_CLK or negedge I_RESETN) begin
            if (!I_RESETN) begin
                r_flit_fifo_data <= 'd0;
            end else if (w_misc_activation_valid || w_flit_fifo_valid || O_AOU_TX_AXI_TR_PENDING
                         || w_enter_any) begin
                r_flit_fifo_data <= w_flit_fifo_data;
            end
        end
        // MsgCredit must be the value u_aou_rs_msgcredit holds in the cycle the
        // flit is accepted (that is the value popped), so it is not delayed by
        // r_flit_fifo_data. u_aou_rs_msgcredit is itself a register.
        always_comb begin
            w_flit_chunk              = r_flit_fifo_data;
            w_flit_chunk[128*8 +: 16] = w_flit_fifo_data[128*8 +: 16];
        end
    end else begin : g_out_comb
        assign w_flit_chunk = w_flit_fifo_data;
    end

    always_comb begin
        w_flit_fifo_data = '0;
        for (int unsigned q = 0; q < 4; q++) begin
            w_msgstart_q[q] = 16'b0;
            for (int unsigned n = 0; n < 12; n++) begin
                if (w_pack_vld[n + 12*q]) begin
                    w_msgstart_q[q][4 + n] = w_pack_msgstart[n + 12*q];
                    w_flit_fifo_data[1024*(q/2) + 512*(q%2) + 16 + 40*n +: 40] =
                        w_pack_granule[n + 12*q];
                end
            end
        end
        // half flit 0: flit header, G0-11, MsgStart[11:0], MsgStart[23:12], G12-23, CRC
        w_flit_fifo_data[0 +: 16]           = 16'b0000_0000_1100_0000;
        w_flit_fifo_data[62*8 +: 16]        = w_msgstart_q[0];
        w_flit_fifo_data[64*8 +: 16]        = w_msgstart_q[1];
        // half flit 1: MsgCredit, G24-35, MsgStart[35:24], MsgStart[47:36], G36-47, CRC
        w_flit_fifo_data[128*8 +: 16]       = w_aou_msgcredit_valid ?
            {w_aou_rs_msgcredit_rp, w_aou_rs_msgcredit_wrespcred, w_aou_rs_msgcredit_rdatacred,
             w_aou_rs_msgcredit_wdatacred, w_aou_rs_msgcredit_rreqcred, w_aou_rs_msgcredit_wreqcred} : 16'b0;
        w_flit_fifo_data[(128+62)*8 +: 16]  = w_msgstart_q[2];
        w_flit_fifo_data[(128+64)*8 +: 16]  = w_msgstart_q[3];
    end

    assign w_aou_msgcredit_ready = w_flit_fifo_valid && w_flit_fifo_ready;
    // One beat per flit: no chunk is ever half sent.
    assign w_flit_fifo_chunk_partial = 1'b0;
    assign w_flit_fifo_lower_taken   = 1'b0;

    AOU_REV_RS #(
        .DATA_WIDTH         (FDI_IF_WD0)
    ) u_aou_tx_core_phy0_rs
    (
        .I_CLK              ( I_CLK                 ),
        .I_RESETN           ( I_RESETN              ),

        .I_SVALID           ( w_flit_fifo_valid     ),
        .O_SREADY           ( w_flit_fifo_ready     ),
        .I_SDATA            ( w_flit_chunk          ),

        .O_MVALID           ( O_FDI_LP_VALID_0      ),
        .I_MREADY           ( I_FDI_PL_TRDY_0       ),
        .O_MDATA            ( O_FDI_LP_DATA_0       )
    );

`ifdef TWO_PHY
    // No two-PHY 256 B configuration: PHY1 idle.
    assign O_FDI_LP_VALID_1 = 1'b0;
    assign O_FDI_LP_DATA_1  = '0;
`endif

end else begin : g_pack_2step
    logic [64*8*2-1:0]    w_flit_fifo_data;
    logic [64*8*2-1:0]    w_flit_chunk;
    logic [16-1:0]      w_first_a_half_header, w_second_a_half_header;
    logic [16-1:0]      w_first_b_half_header, w_second_b_half_header;

    // Pack sources: the look-ahead (next) state and flit buffer when TX_NXT_PACKING_EN,
    // the current registered state and flit buffer otherwise.
    flit_packing_state_t         w_pack_state;
    chunk_vld_t                  w_pack_vld;          // slots of the chunk packed that hold a granule
    logic [40-1:0]               w_pack_granule  [BUF_DEPTH-1:0];
    logic                        w_pack_msgstart [BUF_DEPTH-1:0];

    if (TX_NXT_PACKING_EN != 0) begin : g_src_nxt
        assign w_pack_state         = nxt_flit_packing_state;
        assign w_pack_vld           = w_flit_fifo_chunk_partial_nxt ? w_chunk_vld : f_chunk_vld(nxt_buf_fill);
        assign w_pack_granule       = nxt_granule_buffer;
        assign w_pack_msgstart      = nxt_msgstart_buffer;
    end else begin : g_src_cur
        assign w_pack_state         = r_flit_packing_state;
        assign w_pack_vld           = w_chunk_vld;
        assign w_pack_granule       = r_granule_buffer;
        assign w_pack_msgstart      = r_msgstart_buffer;
    end

    // Output stage: registered chunk when TX_NXT_PACKING_EN, combinational otherwise.
    if (TX_NXT_PACKING_EN != 0) begin : g_out_reg
        logic [64*8*2-1:0]    r_flit_fifo_data;
        always_ff @ (posedge I_CLK or negedge I_RESETN) begin
            if (!I_RESETN) begin
                r_flit_fifo_data <= 'd0;
            end else if (w_misc_activation_valid || w_flit_fifo_valid || w_aou_tx_axi_tr_pending || w_misc_crdtgrant_fifo_valid) begin
                r_flit_fifo_data <= w_flit_fifo_data;
            end
        end
        assign w_flit_chunk = r_flit_fifo_data;
    end else begin : g_out_comb
        assign w_flit_chunk = w_flit_fifo_data;
    end

    always_comb begin
        //flit chunk

        case (w_pack_state)
            1'b0 : begin
                w_first_a_half_header[2*8-1:0] = 16'b0000_0000_1100_0000;  //flit header

                w_second_a_half_header[0 +: 4] = 4'b0000; //RSVD
                for (int unsigned n=0; n<12; n++) begin
                    if (w_pack_vld[n + 12]) begin
                        w_second_a_half_header[4 + n +: 1] = w_pack_msgstart[n + 12];
                    end else begin
                        w_second_a_half_header[4 + n +: 1] = 1'b0;
                    end
                end
            end
            1'b1: begin
                w_first_a_half_header[0 +: 16] = w_aou_msgcredit_valid ? {w_aou_rs_msgcredit_rp, w_aou_rs_msgcredit_wrespcred, w_aou_rs_msgcredit_rdatacred,
                                            w_aou_rs_msgcredit_wdatacred, w_aou_rs_msgcredit_rreqcred, w_aou_rs_msgcredit_wreqcred} : 16'b0;

                w_second_a_half_header[0+: 4] = 4'b0000; //RSVD
                for (int unsigned n=0; n<12; n++) begin
                    if (w_pack_vld[n + 12]) begin
                        w_second_a_half_header[4 + n +: 1] = w_pack_msgstart[n + 12];
                    end else begin
                        w_second_a_half_header[4 + n +: 1] = 1'b0;
                    end
                end
            end
        endcase

        case (w_pack_state)
            'b0: begin
                for (int unsigned n=0; n<12; n++) begin
                    if (w_pack_vld[n]) begin
                        w_first_b_half_header[4 + n +: 1] = w_pack_msgstart[n];
                    end else begin
                        w_first_b_half_header[4 + n +: 1] = 1'b0;
                    end
                end
                w_first_b_half_header[0 +: 4] = 4'b0000; //RSVD

                w_second_b_half_header[0 +: 16] = 16'b0;
            end
            1'b1: begin
                for (int unsigned n=0; n<12; n++) begin
                    if (w_pack_vld[n]) begin
                        w_first_b_half_header[4 + n +: 1] = w_pack_msgstart[n];
                    end else begin
                        w_first_b_half_header[4 + n +: 1] = 1'b0;
                    end

                end
                w_first_b_half_header[0 +: 4] = 4'b0000; //RSVD

                w_second_b_half_header[0 +: 16] = 16'b0;
            end
        endcase

        w_flit_fifo_data[0 +: 16] = w_first_a_half_header;
        w_flit_fifo_data[64 * 8 -1 -: 16] = w_first_b_half_header;

        w_flit_fifo_data[512 +: 16] = w_second_a_half_header;
        w_flit_fifo_data[512 + 64 * 8 -1 -: 16] = w_second_b_half_header;

        for (int unsigned n=0; n<12; n++) begin
            if (w_pack_vld[n]) begin
                w_flit_fifo_data[16 + 40*n +: 40] = w_pack_granule[n];
            end else begin
                w_flit_fifo_data[16 + 40*n +: 40] = 40'b0;
            end
        end

        for (int unsigned n=0; n<12; n++) begin
            if (w_pack_vld[n + 12]) begin
                w_flit_fifo_data[512 + 16 + 40*n +: 40] = w_pack_granule[n + 12];
            end else begin
                w_flit_fifo_data[512 + 16 + 40*n +: 40] = 40'b0;
            end
        end

    end
    
    assign w_aou_msgcredit_ready = w_flit_fifo_valid && w_flit_fifo_ready && (r_flit_packing_state == 1'b1);

    logic                                w_fdi_pl_0_trdy;
    logic [FDI_IF_WD0-1:0]               w_fdi_lp_0_data;
    logic                                w_fdi_lp_0_valid;
    logic [FDI_IF_WD1-1:0]               w_flit_fifo_in_data;

    assign w_flit_fifo_in_data = w_flit_chunk;

    `ifdef TWO_PHY

        logic                                w_fdi_pl_1_trdy;
        logic [FDI_IF_WD1-1:0]               w_fdi_lp_1_data;
        logic                                w_fdi_lp_1_valid;

        AOU_TX_CORE_OUT_MUX #(
            .FDI_IF_WD           ( FDI_IF_WD1           )
        ) u_aou_tx_core_out_mux
        (
            .I_CLK               ( I_CLK                ),
            .I_RESETN            ( I_RESETN             ),

            .I_PHY_TYPE          ( I_PHY_TYPE           ),

            .O_FDI_PL_TRDY       ( w_flit_fifo_ready    ),
            .O_CHUNK_PARTIAL     ( w_flit_fifo_chunk_partial ),
            .O_LOWER_TAKEN       ( w_flit_fifo_lower_taken ),
            .I_FDI_LP_DATA       ( w_flit_fifo_in_data  ),
            .I_FDI_LP_VALID      ( w_flit_fifo_valid    ),

            .I_FDI_PL_0_TRDY     ( w_fdi_pl_0_trdy      ),
            .O_FDI_LP_0_DATA     ( w_fdi_lp_0_data      ),
            .O_FDI_LP_0_VALID    ( w_fdi_lp_0_valid     ),

            .I_FDI_PL_1_TRDY     ( w_fdi_pl_1_trdy      ),
            .O_FDI_LP_1_DATA     ( w_fdi_lp_1_data      ),
            .O_FDI_LP_1_VALID    ( w_fdi_lp_1_valid     )
        );

        AOU_REV_RS #(
            .DATA_WIDTH         (FDI_IF_WD0)
        ) u_aou_tx_core_phy0_rs
        (
            .I_CLK              ( I_CLK              ),
            .I_RESETN           ( I_RESETN           ),

            .I_SVALID           ( w_fdi_lp_0_valid   ),
            .O_SREADY           ( w_fdi_pl_0_trdy    ),
            .I_SDATA            ( w_fdi_lp_0_data    ),

            .O_MVALID           ( O_FDI_LP_VALID_0   ),
            .I_MREADY           ( I_FDI_PL_TRDY_0    ),
            .O_MDATA            ( O_FDI_LP_DATA_0    )
        );

        AOU_REV_RS #(
            .DATA_WIDTH         (FDI_IF_WD1)
        ) u_aou_tx_core_phy1_rs
        (
            .I_CLK              ( I_CLK              ),
            .I_RESETN           ( I_RESETN           ),

            .I_SVALID           ( w_fdi_lp_1_valid   ),
            .O_SREADY           ( w_fdi_pl_1_trdy    ),
            .I_SDATA            ( w_fdi_lp_1_data    ),

            .O_MVALID           ( O_FDI_LP_VALID_1   ),
            .I_MREADY           ( I_FDI_PL_TRDY_1    ),
            .O_MDATA            ( O_FDI_LP_DATA_1    )
        );
    `else
        // Single-PHY + 2-step packing (FDI_IF_WD0 = 1024): direct REV_RS.
        assign w_flit_fifo_chunk_partial = 1'b0;
        assign w_flit_fifo_lower_taken = 1'b0;

        AOU_REV_RS #(
            .DATA_WIDTH         (FDI_IF_WD0)
        ) u_aou_tx_core_phy0_rs
        (
            .I_CLK              ( I_CLK                 ),
            .I_RESETN           ( I_RESETN              ),

            .I_SVALID           ( w_flit_fifo_valid     ),
            .O_SREADY           ( w_flit_fifo_ready     ),
            .I_SDATA            ( w_flit_fifo_in_data   ),

            .O_MVALID           ( O_FDI_LP_VALID_0      ),
            .I_MREADY           ( I_FDI_PL_TRDY_0       ),
            .O_MDATA            ( O_FDI_LP_DATA_0       )
        );
    `endif

end endgenerate

endmodule

