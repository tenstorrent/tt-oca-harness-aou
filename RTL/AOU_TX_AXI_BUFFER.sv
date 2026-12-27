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
//  Module     : AOU_TX_AXI_BUFFER
//  Version    : 1.00
//  Date       : 26-02-26
//  Author     : Soyoung Min, Jaeyun Lee, Hojun Lee, Kwanho Kim
//
// *****************************************************************************

`timescale 1ns/1ps

module AOU_TX_AXI_BUFFER
import packet_def_pkg::*;
#(
    parameter   RP_CNT                  = 4,
    parameter   RP0_AXI_DATA_WD         = 512,
    parameter   RP1_AXI_DATA_WD         = 512,
    parameter   RP2_AXI_DATA_WD         = 512,
    parameter   RP3_AXI_DATA_WD         = 512,
    parameter   MAX_AXI_DATA_WD         = 1024,
    parameter   AXI_ADDR_WD             = 64,
    parameter   AXI_ID_WD               = 10,
    parameter   AXI_LEN_WD              = 8,

    localparam  RP0_AXI_STRB_WD         = RP0_AXI_DATA_WD / 8,
    localparam  RP1_AXI_STRB_WD         = RP1_AXI_DATA_WD / 8,
    localparam  RP2_AXI_STRB_WD         = RP2_AXI_DATA_WD / 8,
    localparam  RP3_AXI_STRB_WD         = RP3_AXI_DATA_WD / 8,
    localparam  MAX_AXI_STRB_WD         = MAX_AXI_DATA_WD / 8,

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


    parameter   AXI_AW_FIFO_DEPTH   = 8,
    parameter   AXI_W_FIFO_DEPTH    = 8,
    parameter   AXI_B_FIFO_DEPTH    = 8,
    parameter   AXI_AR_FIFO_DEPTH   = 8,
    parameter   AXI_R_FIFO_DEPTH    = 8,

    parameter   USE_AOU_TX_BUF_HIGH_SPEED = 1,

    // WriteData and ReadData messages handed to the TX core per cycle (lanes), each
    // from a different RP. 1: one of each, the paths as before. More lanes only pay
    // where one cycle's flit chunk holds more than one narrow RP's message (AOU_TX_CORE).
    parameter   TX_W_LANES              = 1,
    parameter   TX_R_LANES              = 1,
    // WriteReq, ReadReq and WriteResp messages handed to the TX core per cycle, each from
    // a different RP. 1: one of each, as before; 2: a second one where single-beat
    // transfers of several RPs could fill more of a cycle than one of each (AOU_TX_CORE).
    parameter   TX_AW_LANES             = 1,
    parameter   TX_AR_LANES             = 1,
    parameter   TX_B_LANES              = 1,
    // 1: while the TX core's flit buffer runs low and the arbitration is Round-Robin, WriteData
    // wider than 256 bits goes ahead of 256-bit WriteData (AOU_AW_W_ALIGNER; set by
    // AOU_TX_CORE, one WriteData lane only).
    parameter   TX_W_LONG_FIRST         = 0,
    // 1: the TX core checks its room per side, requests and WriteData apart from
    // responses and ReadData (a 256-byte FDI with lanes), so the ReadData lanes need not
    // leave room for the WriteData lanes. The WriteReq, WriteData and ReadData messages
    // then wait for the flit buffer in one register per lane instead of a two-entry FIFO (see
    // "Message stage" below).
    parameter   TX_BUF_ROOM_SIDES       = 0,
    localparam  XWL                     = (TX_W_LANES > 1) ? TX_W_LANES - 1 : 1,
    localparam  XRL                     = (TX_R_LANES > 1) ? TX_R_LANES - 1 : 1,

    localparam  CNT_RP_AW_MAX_CREDIT_MAX = max4(CNT_RP0_AW_MAX_CREDIT, CNT_RP1_AW_MAX_CREDIT, CNT_RP2_AW_MAX_CREDIT, CNT_RP3_AW_MAX_CREDIT),
    localparam  CNT_RP_AR_MAX_CREDIT_MAX = max4(CNT_RP0_AR_MAX_CREDIT, CNT_RP1_AR_MAX_CREDIT, CNT_RP2_AR_MAX_CREDIT, CNT_RP3_AR_MAX_CREDIT),
    localparam  CNT_RP_W_MAX_CREDIT_MAX  = max4(CNT_RP0_W_MAX_CREDIT,  CNT_RP1_W_MAX_CREDIT,  CNT_RP2_W_MAX_CREDIT,  CNT_RP3_W_MAX_CREDIT),
    localparam  CNT_RP_R_MAX_CREDIT_MAX  = max4(CNT_RP0_R_MAX_CREDIT,  CNT_RP1_R_MAX_CREDIT,  CNT_RP2_R_MAX_CREDIT,  CNT_RP3_R_MAX_CREDIT),
    localparam  CNT_RP_B_MAX_CREDIT_MAX  = max4(CNT_RP0_B_MAX_CREDIT,  CNT_RP1_B_MAX_CREDIT,  CNT_RP2_B_MAX_CREDIT,  CNT_RP3_B_MAX_CREDIT)


)
( 
    input  logic                             I_CLK,
    input  logic                             I_RESETN,

    //Interface for RP0 input
    input  logic    [RP_CNT-1:0][AXI_ID_WD-1:0]          I_AOU_TX_S_AXI_AWID,
    input  logic    [RP_CNT-1:0][AXI_ADDR_WD-1:0]        I_AOU_TX_S_AXI_AWADDR,
    input  logic    [RP_CNT-1:0][AXI_LEN_WD-1:0]         I_AOU_TX_S_AXI_AWLEN,
    input  logic    [RP_CNT-1:0][2:0]                    I_AOU_TX_S_AXI_AWSIZE,
    input  logic    [RP_CNT-1:0][1:0]                    I_AOU_TX_S_AXI_AWBURST,       //There is no burst field on AOU
    input  logic    [RP_CNT-1:0]                         I_AOU_TX_S_AXI_AWLOCK,
    input  logic    [RP_CNT-1:0][3:0]                    I_AOU_TX_S_AXI_AWCACHE,
    input  logic    [RP_CNT-1:0][2:0]                    I_AOU_TX_S_AXI_AWPROT,
    input  logic    [RP_CNT-1:0][3:0]                    I_AOU_TX_S_AXI_AWQOS,
    input  logic    [RP_CNT-1:0][15:0]                   I_AOU_TX_S_AXI_AWUSER,
    input  logic    [RP_CNT-1:0]                         I_AOU_TX_S_AXI_AWVALID,
    output logic    [RP_CNT-1:0]                         O_AOU_TX_S_AXI_AWREADY,      

    input  logic    [RP_CNT-1:0][MAX_AXI_DATA_WD-1:0]    I_AOU_TX_S_AXI_WDATA,
    input  logic    [RP_CNT-1:0][MAX_AXI_STRB_WD-1:0]    I_AOU_TX_S_AXI_WSTRB,
    input  logic    [RP_CNT-1:0][1:0]                    I_AOU_TX_S_AXI_WDLEN,
    input  logic    [RP_CNT-1:0]                         I_AOU_TX_S_AXI_WLAST,
    input  logic    [RP_CNT-1:0][15:0]                   I_AOU_TX_S_AXI_WUSER,
    input  logic    [RP_CNT-1:0]                         I_AOU_TX_S_AXI_WVALID,
    output logic    [RP_CNT-1:0]                         O_AOU_TX_S_AXI_WREADY,

    input  logic    [RP_CNT-1:0][AXI_ID_WD-1:0]          I_AOU_TX_S_AXI_ARID,
    input  logic    [RP_CNT-1:0][AXI_ADDR_WD-1:0]        I_AOU_TX_S_AXI_ARADDR,
    input  logic    [RP_CNT-1:0][AXI_LEN_WD-1:0]         I_AOU_TX_S_AXI_ARLEN,
    input  logic    [RP_CNT-1:0][2:0]                    I_AOU_TX_S_AXI_ARSIZE,
    input  logic    [RP_CNT-1:0][1:0]                    I_AOU_TX_S_AXI_ARBURST,       //There is no burst field on AOU
    input  logic    [RP_CNT-1:0]                         I_AOU_TX_S_AXI_ARLOCK,
    input  logic    [RP_CNT-1:0][3:0]                    I_AOU_TX_S_AXI_ARCACHE,
    input  logic    [RP_CNT-1:0][2:0]                    I_AOU_TX_S_AXI_ARPROT,
    input  logic    [RP_CNT-1:0][3:0]                    I_AOU_TX_S_AXI_ARQOS,
    input  logic    [RP_CNT-1:0][15:0]                   I_AOU_TX_S_AXI_ARUSER,
    input  logic    [RP_CNT-1:0]                         I_AOU_TX_S_AXI_ARVALID,
    output logic    [RP_CNT-1:0]                         O_AOU_TX_S_AXI_ARREADY,

    input  logic    [RP_CNT-1:0][AXI_ID_WD-1:0]          I_AOU_TX_S_AXI_BID_256,
    input  logic    [RP_CNT-1:0][1:0]                    I_AOU_TX_S_AXI_BRESP_256,
    input  logic    [RP_CNT-1:0][15:0]                   I_AOU_TX_S_AXI_BUSER_256,
    input  logic    [RP_CNT-1:0]                         I_AOU_TX_S_AXI_BVALID_256,
    output logic    [RP_CNT-1:0]                         O_AOU_TX_S_AXI_BREADY_256,

    input  logic    [RP_CNT-1:0][AXI_ID_WD-1:0]          I_AOU_TX_S_AXI_BID_512,
    input  logic    [RP_CNT-1:0][1:0]                    I_AOU_TX_S_AXI_BRESP_512,
    input  logic    [RP_CNT-1:0][15:0]                   I_AOU_TX_S_AXI_BUSER_512,
    input  logic    [RP_CNT-1:0]                         I_AOU_TX_S_AXI_BVALID_512,
    output logic    [RP_CNT-1:0]                         O_AOU_TX_S_AXI_BREADY_512,

    input  logic    [RP_CNT-1:0][AXI_ID_WD-1:0]          I_AOU_TX_S_AXI_BID_1024,
    input  logic    [RP_CNT-1:0][1:0]                    I_AOU_TX_S_AXI_BRESP_1024,
    input  logic    [RP_CNT-1:0][15:0]                   I_AOU_TX_S_AXI_BUSER_1024,
    input  logic    [RP_CNT-1:0]                         I_AOU_TX_S_AXI_BVALID_1024,
    output logic    [RP_CNT-1:0]                         O_AOU_TX_S_AXI_BREADY_1024,

    input  logic    [RP_CNT-1:0][AXI_ID_WD-1:0]          I_AOU_TX_S_AXI_RID,
    input  logic    [RP_CNT-1:0][1:0]                    I_AOU_TX_S_AXI_RDLEN,
    input  logic    [RP_CNT-1:0][1024-1:0]               I_AOU_TX_S_AXI_RDATA,
    input  logic    [RP_CNT-1:0][1:0]                    I_AOU_TX_S_AXI_RRESP,
    input  logic    [RP_CNT-1:0][15:0]                   I_AOU_TX_S_AXI_RUSER,
    input  logic    [RP_CNT-1:0]                         I_AOU_TX_S_AXI_RLAST,
    input  logic    [RP_CNT-1:0]                         I_AOU_TX_S_AXI_RVALID,
    output logic    [RP_CNT-1:0]                         O_AOU_TX_S_AXI_RREADY,

    //AXI output port
    output logic    [40*AW_G-1:0]                        O_AOU_TX_M_AXI_AW_MESSAGE,
    output logic                                         O_AOU_TX_M_AXI_AWVALID,
    input  logic                                         I_AOU_TX_M_AXI_AWREADY,

    output logic    [1:0]                                O_AOU_TX_M_AXI_W_RP,
    output logic    [1:0]                                O_AOU_TX_M_AXI_WDLEN,
    output logic    [40*W1024b_G-1:0]                    O_AOU_TX_M_AXI_W_MESSAGE,
    output logic                                         O_AOU_TX_M_AXI_WSTRB_FULL,
    output logic                                         O_AOU_TX_M_AXI_WVALID,
    input  logic                                         I_AOU_TX_M_AXI_WREADY,

    output logic    [40*B_G-1:0]                         O_AOU_TX_M_AXI_B_MESSAGE,
    output logic                                         O_AOU_TX_M_AXI_BVALID,
    input  logic                                         I_AOU_TX_M_AXI_BREADY,

    output logic    [40*AR_G-1:0]                        O_AOU_TX_M_AXI_AR_MESSAGE,
    output logic                                         O_AOU_TX_M_AXI_ARVALID,
    input  logic                                         I_AOU_TX_M_AXI_ARREADY,

    output logic    [1:0]                                O_AOU_TX_M_AXI_RDLEN,
    output logic    [40*R1024b_G-1:0]                    O_AOU_TX_M_AXI_R_MESSAGE,
    output logic                                         O_AOU_TX_M_AXI_RVALID,
    input  logic                                         I_AOU_TX_M_AXI_RREADY,

    // Extra lanes (TX_W_LANES, TX_R_LANES > 1) of the W and R entries on offer, taken with
    // the entry (same READY). Lane k is valid only if lane k-1 is; all 0 without lanes.
    output logic    [XWL-1:0][1:0]                        O_AOU_TX_M_AXI_W_X_WDLEN,
    output logic    [XWL-1:0][40*W1024b_G-1:0]            O_AOU_TX_M_AXI_W_X_MESSAGE,
    output logic    [XWL-1:0]                             O_AOU_TX_M_AXI_W_X_WSTRB_FULL,
    output logic    [XWL-1:0]                             O_AOU_TX_M_AXI_W_X_VALID,
    output logic    [XRL-1:0][1:0]                        O_AOU_TX_M_AXI_R_X_RDLEN,
    output logic    [XRL-1:0][40*R1024b_G-1:0]            O_AOU_TX_M_AXI_R_X_MESSAGE,
    output logic    [XRL-1:0]                             O_AOU_TX_M_AXI_R_X_VALID,
    // Second WriteReq, ReadReq and WriteResp of the entries on offer (TX_AW_LANES,
    // TX_AR_LANES, TX_B_LANES > 1), taken with the entry; all 0 without the lane.
    output logic    [40*AW_G-1:0]                         O_AOU_TX_M_AXI_AW_X_MESSAGE,
    output logic                                          O_AOU_TX_M_AXI_AW_X_VALID,
    output logic    [40*AR_G-1:0]                         O_AOU_TX_M_AXI_AR_X_MESSAGE,
    output logic                                          O_AOU_TX_M_AXI_AR_X_VALID,
    output logic    [40*B_G-1:0]                          O_AOU_TX_M_AXI_B_X_MESSAGE,
    output logic                                          O_AOU_TX_M_AXI_B_X_VALID,
    // The TX core can use more than one message of a class next cycle (flit buffer nearly empty).
    input  logic                                         I_AOU_TX_LANE_OK,

    //Credit for TX 
    input  logic    [RP_CNT-1:0][CNT_RP_AW_MAX_CREDIT_MAX-1:0]  I_AOU_TX_WREQCRED,
    input  logic    [RP_CNT-1:0][CNT_RP_AR_MAX_CREDIT_MAX-1:0]  I_AOU_TX_RREQCRED,
    input  logic    [RP_CNT-1:0][CNT_RP_W_MAX_CREDIT_MAX -1:0]  I_AOU_TX_WDATACRED,
    input  logic    [RP_CNT-1:0][CNT_RP_R_MAX_CREDIT_MAX -1:0]  I_AOU_TX_RDATACRED,
    input  logic    [RP_CNT-1:0][CNT_RP_B_MAX_CREDIT_MAX -1:0]  I_AOU_TX_WRESPCRED,


    //Interface for TX Credit - transaction valid
    output logic    [RP_CNT-1:0]                            O_AOU_TX_WREQVALID,
    output logic    [RP_CNT-1:0]                            O_AOU_TX_RREQVALID, 
    output logic    [RP_CNT-1:0]                            O_AOU_TX_WDATAVALID,
    output logic    [RP_CNT-1:0][1:0]                       O_AOU_TX_WDATA_DLENGTH,
    output logic    [RP_CNT-1:0]                            O_AOU_TX_WFDATA,
    output logic    [RP_CNT-1:0]                            O_AOU_TX_RDATAVALID,
    output logic    [RP_CNT-1:0][1:0]                       O_AOU_TX_RDATA_DLENGTH,
    output logic    [RP_CNT-1:0]                            O_AOU_TX_WRESPVALID,

    input  logic    [3:0][1:0]                              I_RP_DEST_RP,

    input  logic    [3:0]                                   I_PRIOR_RP_AXI_AXI_QOS_TO_NP,    
    input  logic    [3:0]                                   I_PRIOR_RP_AXI_AXI_QOS_TO_HP,    
    input  logic    [1:0]                                   I_PRIOR_RP_AXI_RP3_PRIOR,    
    input  logic    [1:0]                                   I_PRIOR_RP_AXI_RP2_PRIOR,    
    input  logic    [1:0]                                   I_PRIOR_RP_AXI_RP1_PRIOR,    
    input  logic    [1:0]                                   I_PRIOR_RP_AXI_RP0_PRIOR,    
    input  logic    [1:0]                                   I_PRIOR_RP_AXI_ARB_MODE,    
    input  logic    [15:0]                                  I_PRIOR_TIMER_TIMER_RESOLUTION,    
    input  logic    [15:0]                                  I_PRIOR_TIMER_TIMER_THRESHOLD,
    
    output logic    [RP_CNT-1:0]                            O_AOU_TX_B_FIFO_SVALID

);

// parameter                
localparam RP0_W_G_SIZE          = (RP0_AXI_DATA_WD == 256) ? W256b_G  :
                                    (RP0_AXI_DATA_WD == 512) ? W512b_G  :
                                    (RP0_AXI_DATA_WD == 1024)? W1024b_G : 0;
                            
localparam RP1_W_G_SIZE          = (RP1_AXI_DATA_WD == 256) ? W256b_G  :
                                    (RP1_AXI_DATA_WD == 512) ? W512b_G  :
                                    (RP1_AXI_DATA_WD == 1024)? W1024b_G : 0;

localparam RP2_W_G_SIZE          = (RP2_AXI_DATA_WD == 256) ? W256b_G  :
                                    (RP2_AXI_DATA_WD == 512) ? W512b_G  :
                                    (RP2_AXI_DATA_WD == 1024)? W1024b_G : 0;
                            
localparam RP3_W_G_SIZE          = (RP3_AXI_DATA_WD == 256) ? W256b_G  :
                                    (RP3_AXI_DATA_WD == 512) ? W512b_G  :
                                    (RP3_AXI_DATA_WD == 1024)? W1024b_G : 0;

localparam RP0_WF_G_SIZE         = (RP0_AXI_DATA_WD == 256) ? WF256b_G  :
                                    (RP0_AXI_DATA_WD == 512) ? WF512b_G  :
                                    (RP0_AXI_DATA_WD == 1024)? WF1024b_G : 0;
                            
localparam RP1_WF_G_SIZE         = (RP1_AXI_DATA_WD == 256) ? WF256b_G  :
                                    (RP1_AXI_DATA_WD == 512) ? WF512b_G  :
                                    (RP1_AXI_DATA_WD == 1024)? WF1024b_G : 0;

localparam RP2_WF_G_SIZE         = (RP2_AXI_DATA_WD == 256) ? WF256b_G  :
                                    (RP2_AXI_DATA_WD == 512) ? WF512b_G  :
                                    (RP2_AXI_DATA_WD == 1024)? WF1024b_G : 0;
                            
localparam RP3_WF_G_SIZE         = (RP3_AXI_DATA_WD == 256) ? WF256b_G  :
                                    (RP3_AXI_DATA_WD == 512) ? WF512b_G  :
                                    (RP3_AXI_DATA_WD == 1024)? WF1024b_G : 0;


localparam int RP_W_G_SIZE  [4] = '{RP0_W_G_SIZE, RP1_W_G_SIZE, RP2_W_G_SIZE, RP3_W_G_SIZE};
localparam int RP_WF_G_SIZE [4] = '{RP0_WF_G_SIZE, RP1_WF_G_SIZE, RP2_WF_G_SIZE, RP3_WF_G_SIZE};

localparam int RP_AXI_DATA_WD [4] = '{RP0_AXI_DATA_WD, RP1_AXI_DATA_WD, RP2_AXI_DATA_WD, RP3_AXI_DATA_WD};
localparam int RP_AXI_STRB_WD [4] = '{RP0_AXI_STRB_WD, RP1_AXI_STRB_WD, RP2_AXI_STRB_WD, RP3_AXI_STRB_WD};

logic       [RP_CNT-1:0][AXI_ID_WD-1:0]         w_aou_tx_m_axi_awid;
logic       [RP_CNT-1:0][AXI_ADDR_WD-1:0]       w_aou_tx_m_axi_awaddr;
logic       [RP_CNT-1:0][AXI_LEN_WD-1:0]        w_aou_tx_m_axi_awlen;
logic       [RP_CNT-1:0][2:0]                   w_aou_tx_m_axi_awsize;
logic       [RP_CNT-1:0]                        w_aou_tx_m_axi_awlock;
logic       [RP_CNT-1:0][3:0]                   w_aou_tx_m_axi_awcache;
logic       [RP_CNT-1:0][2:0]                   w_aou_tx_m_axi_awprot;
logic       [RP_CNT-1:0][3:0]                   w_aou_tx_m_axi_awqos;
logic       [RP_CNT-1:0][15:0]                  w_aou_tx_m_axi_awuser;
logic       [RP_CNT-1:0]                        w_aou_tx_m_axi_awvalid;
logic       [RP_CNT-1:0]                        w_aou_tx_m_axi_awready;

logic       [RP_CNT-1:0][MAX_AXI_DATA_WD-1:0]   w_aou_tx_m_axi_wdata;
logic       [RP_CNT-1:0][MAX_AXI_STRB_WD-1:0]   w_aou_tx_m_axi_wstrb;
logic       [RP_CNT-1:0]                        w_aou_tx_m_axi_wlast;
logic       [RP_CNT-1:0][15:0]                  w_aou_tx_m_axi_wuser;
logic       [RP_CNT-1:0][1:0]                   w_aou_tx_m_axi_wdlen;
logic       [RP_CNT-1:0]                        w_aou_tx_m_axi_wstrb_full;
logic       [RP_CNT-1:0]                        w_aou_tx_m_axi_wvalid;
logic       [RP_CNT-1:0]                        w_aou_tx_m_axi_wready;

logic       [RP_CNT-1:0][AXI_ID_WD-1:0]         w_granted_fifo_bid;
logic       [RP_CNT-1:0][1:0]                   w_granted_fifo_bresp;
logic       [RP_CNT-1:0][15:0]                  w_granted_fifo_buser;
logic       [RP_CNT-1:0]                        w_granted_fifo_bvalid;
logic       [RP_CNT-1:0]                        w_granted_fifo_bready;

logic       [RP_CNT-1:0][AXI_ID_WD-1:0]         w_aou_tx_s_axi_bid;
logic       [RP_CNT-1:0][1:0]                   w_aou_tx_s_axi_bresp;
logic       [RP_CNT-1:0][15:0]                  w_aou_tx_s_axi_buser;
logic       [RP_CNT-1:0]                        w_aou_tx_s_axi_bvalid;
logic       [RP_CNT-1:0]                        w_aou_tx_s_axi_bready;

logic       [RP_CNT-1:0][AXI_ID_WD-1:0]         w_aou_tx_m_axi_arid;
logic       [RP_CNT-1:0][AXI_ADDR_WD-1:0]       w_aou_tx_m_axi_araddr;
logic       [RP_CNT-1:0][AXI_LEN_WD-1:0]        w_aou_tx_m_axi_arlen;
logic       [RP_CNT-1:0][2:0]                   w_aou_tx_m_axi_arsize;
logic       [RP_CNT-1:0]                        w_aou_tx_m_axi_arlock;
logic       [RP_CNT-1:0][3:0]                   w_aou_tx_m_axi_arcache;
logic       [RP_CNT-1:0][2:0]                   w_aou_tx_m_axi_arprot;
logic       [RP_CNT-1:0][3:0]                   w_aou_tx_m_axi_arqos;
logic       [RP_CNT-1:0][15:0]                  w_aou_tx_m_axi_aruser;
logic       [RP_CNT-1:0]                        w_aou_tx_m_axi_arvalid;
logic       [RP_CNT-1:0]                        w_aou_tx_m_axi_arready;

logic       [RP_CNT-1:0][AXI_ID_WD-1:0]         w_aou_tx_s_axi_rid;
logic       [RP_CNT-1:0][1:0]                   w_aou_tx_s_axi_rdlen;
logic       [RP_CNT-1:0][1024-1:0]              w_aou_tx_s_axi_rdata;
logic       [RP_CNT-1:0][1:0]                   w_aou_tx_s_axi_rresp;
logic       [RP_CNT-1:0][15:0]                  w_aou_tx_s_axi_ruser;
logic       [RP_CNT-1:0]                        w_aou_tx_s_axi_rlast;
logic       [RP_CNT-1:0]                        w_aou_tx_s_axi_rvalid;
logic       [RP_CNT-1:0]                        w_aou_tx_s_axi_rready;

// FIFO ==============================================================
logic     [1:0]                   w_aou_tx_fifo_m_axi_aw_rp;
logic     [AXI_ID_WD-1:0]         w_aou_tx_fifo_m_axi_awid;
logic     [AXI_ADDR_WD-1:0]       w_aou_tx_fifo_m_axi_awaddr;
logic     [AXI_LEN_WD-1:0]        w_aou_tx_fifo_m_axi_awlen;
logic     [2:0]                   w_aou_tx_fifo_m_axi_awsize;
logic                             w_aou_tx_fifo_m_axi_awlock;
logic     [3:0]                   w_aou_tx_fifo_m_axi_awcache;
logic     [2:0]                   w_aou_tx_fifo_m_axi_awprot;
logic     [3:0]                   w_aou_tx_fifo_m_axi_awqos;
logic     [15:0]                  w_aou_tx_fifo_m_axi_awuser;
logic                             w_aou_tx_fifo_m_axi_awvalid;
logic                             w_aou_tx_fifo_m_axi_awready;

logic     [MAX_AXI_DATA_WD-1:0]   w_aou_tx_fifo_m_axi_wdata;
logic     [MAX_AXI_STRB_WD-1:0]   w_aou_tx_fifo_m_axi_wstrb;
logic                             w_aou_tx_fifo_m_axi_wlast;
logic     [15:0]                  w_aou_tx_fifo_m_axi_wuser;
logic     [1:0]                   w_aou_tx_fifo_m_axi_wdlen;
logic                             w_aou_tx_fifo_m_axi_wstrb_full;
logic                             w_aou_tx_fifo_m_axi_wvalid;
logic                             w_aou_tx_fifo_m_axi_wready;

logic     [1:0]                   w_aou_tx_fifo_m_axi_aw_rp_tmp  ;
logic     [AXI_ID_WD-1:0]         w_aou_tx_fifo_m_axi_awid_tmp;
logic     [AXI_ADDR_WD-1:0]       w_aou_tx_fifo_m_axi_awaddr_tmp;
logic     [AXI_LEN_WD-1:0]        w_aou_tx_fifo_m_axi_awlen_tmp;
logic     [2:0]                   w_aou_tx_fifo_m_axi_awsize_tmp;
logic                             w_aou_tx_fifo_m_axi_awlock_tmp;
logic     [3:0]                   w_aou_tx_fifo_m_axi_awcache_tmp;
logic     [2:0]                   w_aou_tx_fifo_m_axi_awprot_tmp;
logic     [3:0]                   w_aou_tx_fifo_m_axi_awqos_tmp;
logic     [15:0]                  w_aou_tx_fifo_m_axi_awuser_tmp;
logic                             w_aou_tx_fifo_m_axi_awvalid_tmp;
logic                             w_aou_tx_fifo_m_axi_awready_tmp;

logic     [1:0]                   w_aou_tx_fifo_m_axi_w_rp_tmp;
logic     [MAX_AXI_DATA_WD-1:0]   w_aou_tx_fifo_m_axi_wdata_tmp;
logic     [MAX_AXI_STRB_WD-1:0]   w_aou_tx_fifo_m_axi_wstrb_tmp;
logic                             w_aou_tx_fifo_m_axi_wlast_tmp;
logic                             w_aou_tx_fifo_m_axi_wstrb_full_tmp;
logic                             w_aou_tx_fifo_m_axi_wvalid_tmp;
logic                             w_aou_tx_fifo_m_axi_wready_tmp;

logic     [1:0]                   w_aou_tx_fifo_s_axi_b_rp;
logic     [AXI_ID_WD-1:0]         w_aou_tx_fifo_s_axi_bid;
logic     [1:0]                   w_aou_tx_fifo_s_axi_bresp;
logic     [15:0]                  w_aou_tx_fifo_s_axi_buser;
logic                             w_aou_tx_fifo_s_axi_bvalid;
logic                             w_aou_tx_fifo_s_axi_bready;

logic     [1:0]                   w_aou_tx_fifo_m_axi_ar_rp;
logic     [AXI_ID_WD-1:0]         w_aou_tx_fifo_m_axi_arid;
logic     [AXI_ADDR_WD-1:0]       w_aou_tx_fifo_m_axi_araddr;
logic     [AXI_LEN_WD-1:0]        w_aou_tx_fifo_m_axi_arlen;
logic     [2:0]                   w_aou_tx_fifo_m_axi_arsize;
logic                             w_aou_tx_fifo_m_axi_arlock;
logic     [3:0]                   w_aou_tx_fifo_m_axi_arcache;
logic     [2:0]                   w_aou_tx_fifo_m_axi_arprot;
logic     [3:0]                   w_aou_tx_fifo_m_axi_arqos;
logic     [15:0]                  w_aou_tx_fifo_m_axi_aruser;
logic                             w_aou_tx_fifo_m_axi_arvalid;
logic                             w_aou_tx_fifo_m_axi_arready;

logic     [1:0]                   w_aou_tx_fifo_m_axi_r_rp;
logic     [AXI_ID_WD-1:0]         w_aou_tx_fifo_s_axi_rid;
logic     [1:0]                   w_aou_tx_fifo_s_axi_rdlen;
logic     [1024-1:0]              w_aou_tx_fifo_s_axi_rdata;
logic     [1:0]                   w_aou_tx_fifo_s_axi_rresp;
logic     [15:0]                  w_aou_tx_fifo_s_axi_ruser;
logic                             w_aou_tx_fifo_s_axi_rlast;
logic                             w_aou_tx_fifo_s_axi_rvalid;
logic                             w_aou_tx_fifo_s_axi_rready;

// byte swap

// FLEX field of each message: the AXI USER of the AW, AR, W beat, B or R beat the
// message carries (FLEX = USER[15:0], AoU v0.8 §5.2, §11.1 Basic Profile, Table 31).
logic   [15:0]                 w_aou_writereq_flex  ;
logic   [15:0]                 w_aou_readreq_flex   ;
logic   [15:0]                 w_aou_writedata_flex ;
logic   [15:0]                 w_aou_readdata_flex  ;
logic   [15:0]                 w_aou_writeresp_flex ;

logic [40*AW_G-1:0            ]  w_writereq_message_byteswap;
logic [40*W1024b_G-1:0        ]  w_writedata_message_byteswap;
logic [40*WF1024b_G-1:0       ]  w_writedata_wo_strb_message_byteswap;
logic [40*B_G-1:0             ]  w_writeresp_message_byteswap;
logic [40*AR_G-1:0            ]  w_readreq_message_byteswap;
logic [40*R256b_G-1:0         ]  w_readdata256b_message_byteswap;
logic [40*R512b_G-1:0         ]  w_readdata512b_message_byteswap;
logic [40*R1024b_G-1:0        ]  w_readdata1024b_message_byteswap;

logic [40*AW_G-1:0            ]  w_writereq_message;
logic [40*W1024b_G-1:0        ]  w_writedata_message;
logic [40*WF1024b_G-1:0       ]  w_writedata_wo_strb_message;
logic [40*B_G-1:0             ]  w_writeresp_message;
logic [40*AR_G-1:0            ]  w_readreq_message;
logic [40*R256b_G-1:0         ]  w_readdata256b_message;
logic [40*R512b_G-1:0         ]  w_readdata512b_message;
logic [40*R1024b_G-1:0        ]  w_readdata1024b_message;


// Credit Control
logic      [RP_CNT-1:0]           w_aou_tx_aw_credit_valid;
logic      [RP_CNT-1:0]           w_aou_tx_w_credit_valid;
logic      [RP_CNT-1:0]           w_aou_tx_b_credit_valid;
logic      [RP_CNT-1:0]           w_aou_tx_ar_credit_valid;
logic      [RP_CNT-1:0]           w_aou_tx_r_credit_valid;

// Per-RP request into each RP arbiter: only an RP that can send right now competes,
// so an RP waiting for credit never holds the grant (AoU v0.7 per-RP flow control).
logic      [RP_CNT-1:0]           w_aou_tx_aw_rp_ready;
logic      [RP_CNT-1:0]           w_aou_tx_aw_send_en;
logic      [RP_CNT-1:0]           w_aou_tx_aw_valid;
logic      [RP_CNT-1:0]           w_aou_tx_aw_req;
logic      [RP_CNT-1:0]           w_aou_tx_ar_req;
logic      [RP_CNT-1:0]           w_aou_tx_b_req;
logic      [RP_CNT-1:0]           w_aou_tx_r_req;

// A write is committed only when its WriteReq and its first WriteData can both be sent:
// WREQ credit, WDATA credit, the first W beat present, and the RP's previous W burst
// finished (AOU_AW_W_ALIGNER, which then takes the AW and that beat in the same cycle).
// An RP short of any of these does not compete for the AW grant. With no open burst
// on the RP, the head of its W FIFO is the first beat of the AW at the head of its AW
// FIFO (AXI keeps W in AW order).
assign w_aou_tx_aw_send_en = w_aou_tx_aw_credit_valid & w_aou_tx_aw_rp_ready &
                             w_aou_tx_m_axi_wvalid & w_aou_tx_w_credit_valid;
assign w_aou_tx_aw_valid   = w_aou_tx_m_axi_awvalid & w_aou_tx_aw_send_en;
assign w_aou_tx_aw_req     = w_aou_tx_aw_valid;
assign w_aou_tx_ar_req     = w_aou_tx_m_axi_arvalid & w_aou_tx_ar_credit_valid;
assign w_aou_tx_b_req      = w_aou_tx_s_axi_bvalid  & w_aou_tx_b_credit_valid;
assign w_aou_tx_r_req      = w_aou_tx_s_axi_rvalid  & w_aou_tx_r_credit_valid;

// RPs whose head WriteReq, ReadReq or WriteResp goes in the second lane of the entry
// pushed this cycle (TX_AW_LANES, TX_AR_LANES, TX_B_LANES > 1); they pop with the
// granted RP. All 0 without the lane.
logic      [RP_CNT-1:0]           w_aw_x_rdy;
logic      [RP_CNT-1:0]           w_ar_x_rdy;
logic      [RP_CNT-1:0]           w_b_x_rdy;
logic      [RP_CNT-1:0]           w_aw_x_pick;      // second AW lane's RP, if any
logic      [RP_CNT-1:0]           w_aw_x_ok;        // RPs whose new burst the aligner could take there
logic                             w_aw_x_taken;     // the aligner takes it this cycle

// Second lane of a WriteReq, ReadReq or WriteResp entry: the first RP after the granted
// one, in round-robin order, that can send beside it (cand) and whose destination RP
// differs from the granted RP's (the TX credit counters take one message per
// destination RP and cycle).
// Under a QoS arbitration mode (tiered) only an RP at the granted RP's QoS level, the
// highest one requesting, qualifies, so a lower level never goes while a higher one
// waits (MAS 3.2.1). The lane also stays empty when the request behind the granted one
// in the granted RP's buffer is of a higher tier (up): one grant per cycle could send
// that request next. For WriteReq and ReadReq the arbiter then continues after the lane's
// RP, so the requests still go out in the order of single grants; WriteResp,
// like ReadData, advances by the granted RP only. Nothing without a granted message.
// The pick for each possible granted RP is formed beside the arbiter and the grant only
// selects one, so the lane adds one AND-OR after the grant instead of a search.
function automatic logic [RP_CNT-1:0] f_lane_pick(input logic [RP_CNT-1:0] req, input logic [RP_CNT-1:0] cand,
                                                  input logic [RP_CNT-1:0] granted,
                                                  input logic [3:0][1:0] dest, input logic tiered,
                                                  input logic [RP_CNT-1:0][1:0] qos, input logic [RP_CNT-1:0] up);
    logic [RP_CNT-1:0] pick, pick_g;
    int unsigned       j;
    pick = '0;
    for (int unsigned g = 0; g < RP_CNT; g++) begin
        pick_g = '0;
        for (int unsigned d = RP_CNT - 1; d >= 1; d--) begin
            j = (g + d) % RP_CNT;
            if (cand[j] && (dest[j] != dest[g]) && (!tiered || (qos[j] == qos[g]))) pick_g = RP_CNT'(1) << j;
        end
        // up joins req, which is early, so the grant still meets one AND-OR.
        if (req[g] && !(tiered && up[g]) && granted[g]) pick = pick | pick_g;
    end
    return pick;
endfunction

// QoS Parameter
logic      [3:0][1:0]             w_aou_aw_port_qos;
logic      [RP_CNT-1:0][1:0]      w_aou_aw_axi_qos;
logic      [RP_CNT-1:0][1:0]      w_aou_aw_fifo_qos;
logic      [RP_CNT-1:0][1:0]      w_aou_aw_rp_qos;
logic      [RP_CNT-1:0]           w_aou_aw_next_up;     // the RP's next WriteReq is of a higher tier than its head
logic      [3:0][1:0]             w_aou_ar_port_qos;
logic      [RP_CNT-1:0][1:0]      w_aou_ar_axi_qos;
logic      [RP_CNT-1:0][1:0]      w_aou_ar_fifo_qos;
logic      [RP_CNT-1:0][1:0]      w_aou_ar_rp_qos;
logic      [RP_CNT-1:0]           w_aou_ar_next_up;     // the RP's next ReadReq is of a higher tier than its head

logic      [1:0]                  w_arb_mode;

logic w_port_qos_enable;

//00 : RoundRobin / 01 : Port QoS / 10 : Current QoS
assign w_arb_mode        = I_PRIOR_RP_AXI_ARB_MODE;
assign w_port_qos_enable = (w_arb_mode == 2'b01);

logic       [3:0][1:0]   w_aou_rp_port_qos;

assign w_aou_rp_port_qos[0] = (I_PRIOR_RP_AXI_RP0_PRIOR == 2'b00) ? 2'b01 : I_PRIOR_RP_AXI_RP0_PRIOR;
assign w_aou_rp_port_qos[1] = (I_PRIOR_RP_AXI_RP1_PRIOR == 2'b00) ? 2'b01 : I_PRIOR_RP_AXI_RP1_PRIOR;
assign w_aou_rp_port_qos[2] = (I_PRIOR_RP_AXI_RP2_PRIOR == 2'b00) ? 2'b01 : I_PRIOR_RP_AXI_RP2_PRIOR;
assign w_aou_rp_port_qos[3] = (I_PRIOR_RP_AXI_RP3_PRIOR == 2'b00) ? 2'b01 : I_PRIOR_RP_AXI_RP3_PRIOR;

assign w_aou_aw_port_qos = {w_aou_rp_port_qos[3], w_aou_rp_port_qos[2], w_aou_rp_port_qos[1], w_aou_rp_port_qos[0]};
assign w_aou_ar_port_qos = {w_aou_rp_port_qos[3], w_aou_rp_port_qos[2], w_aou_rp_port_qos[1], w_aou_rp_port_qos[0]};

always_comb begin
    for (int unsigned i = 0; i < RP_CNT ; i++) begin
        w_aou_aw_axi_qos[i] = (I_AOU_TX_S_AXI_AWQOS[i] >= I_PRIOR_RP_AXI_AXI_QOS_TO_HP) ? 2'b11 :
                              (I_AOU_TX_S_AXI_AWQOS[i] >= I_PRIOR_RP_AXI_AXI_QOS_TO_NP) ? 2'b10 : 2'b01;
        w_aou_ar_axi_qos[i] = (I_AOU_TX_S_AXI_ARQOS[i] >= I_PRIOR_RP_AXI_AXI_QOS_TO_HP) ? 2'b11 :
                              (I_AOU_TX_S_AXI_ARQOS[i] >= I_PRIOR_RP_AXI_AXI_QOS_TO_NP) ? 2'b10 : 2'b01;
    end
end

always_comb begin
    for (int unsigned i = 0; i < RP_CNT ; i++) begin
        w_aou_aw_fifo_qos[i] = w_port_qos_enable ? w_aou_aw_port_qos[i] : w_aou_aw_axi_qos[i];
        w_aou_ar_fifo_qos[i] = w_port_qos_enable ? w_aou_ar_port_qos[i] : w_aou_ar_axi_qos[i];
    end
end

//-------------------------------------------------------------------------
//  Message stage
//-------------------------------------------------------------------------
// Between the per-RP FIFOs and the TX core's flit buffer, the messages chosen in one cycle wait
// one cycle in a stage per class and lane. For WriteReq, WriteData and ReadData the stage
// is one of two things, by build:
// - On a 256-byte FDI with several RPs (TX_BUF_ROOM_SIDES) it is one register per lane
//   (AOU_FWD_RS). The register takes a new message when it is empty or when the flit buffer
//   takes the one it holds in the same cycle, so it never drops or repeats a message.
//   There a whole flit leaves the flit buffer in every cycle and each side enters as soon as it
//   fits, so a second entry would only hold a second copy, up to 1024 bits of data wide
//   per lane, of what the per-RP FIFOs held a cycle before. The TX core's ready passes
//   through the register to the pops of the per-RP FIFOs and to the credit valid outputs
//   in the same cycle.
// - On every other build it is a two-entry FIFO (AOU_SYNC_FIFO_REG), whose ready is
//   registered. With a narrower FDI the pops into the flit buffer are also held back by the
//   pack step and by the flit buffer's backlog, and the second entry keeps the flit buffer fed across
//   a held pop: with one register a 128-byte FDI shared by four RPs left part of its
//   flits empty.
// The extra lanes of a class are pushed and popped with its lane 0, so their stages
// always hold the same number of entries as lane 0's. ReadReq and WriteResp keep the
// FIFO on every build.

//-------------------------------------------------------------------------
//  AW FIFO 
//-------------------------------------------------------------------------
genvar i;

generate
    for (i = 0 ; i < RP_CNT ; i++) begin : g_aw_rp_fifo
        AOU_TX_QOS_BUFFER
        #(
            .FIFO_WIDTH                     (AXI_ID_WD + AXI_ADDR_WD + AXI_LEN_WD + 3 + 1 + 4 + 3 + 4 + 16),
            .FIFO_DEPTH                     (AXI_AW_FIFO_DEPTH)        
        )
        u_axi_slave_aw_rp0_fifo(
            .I_CLK                          (I_CLK),
            .I_RESETN                       (I_RESETN),

            .I_SVALID                       (I_AOU_TX_S_AXI_AWVALID[i]),
            .I_TRANS_QOS                    ( w_aou_aw_fifo_qos[i]      ),
            .I_SDATA                        ({I_AOU_TX_S_AXI_AWID[i], I_AOU_TX_S_AXI_AWADDR[i], I_AOU_TX_S_AXI_AWLEN[i], I_AOU_TX_S_AXI_AWSIZE[i],
                                            I_AOU_TX_S_AXI_AWLOCK[i], I_AOU_TX_S_AXI_AWCACHE[i], I_AOU_TX_S_AXI_AWPROT[i], I_AOU_TX_S_AXI_AWQOS[i], I_AOU_TX_S_AXI_AWUSER[i]}),
            .O_SREADY                       (O_AOU_TX_S_AXI_AWREADY[i]),

            .I_MREADY                       ((w_aou_tx_m_axi_awready[i] || w_aw_x_rdy[i]) && w_aou_tx_aw_send_en[i]),
            .O_MDATA                        ({w_aou_tx_m_axi_awid[i], w_aou_tx_m_axi_awaddr[i], w_aou_tx_m_axi_awlen[i], w_aou_tx_m_axi_awsize[i],
                                            w_aou_tx_m_axi_awlock[i], w_aou_tx_m_axi_awcache[i], w_aou_tx_m_axi_awprot[i], w_aou_tx_m_axi_awqos[i], w_aou_tx_m_axi_awuser[i]}),
            .O_TRANS_QOS                    ( w_aou_aw_rp_qos[i]     ),
            .O_NEXT_UP                      ( w_aou_aw_next_up[i]    ),
            .O_MVALID                       (w_aou_tx_m_axi_awvalid[i]),

            .I_PRIOR_TIMER_TIMER_RESOLUTION (I_PRIOR_TIMER_TIMER_RESOLUTION),
            .I_PRIOR_TIMER_TIMER_THRESHOLD  (I_PRIOR_TIMER_TIMER_THRESHOLD)
        );
    end
endgenerate


logic [RP_CNT-1:0]  w_granted_aw_rp;

AOU_TX_QOS_ARBITER #(
    .RP_CNT                         ( RP_CNT )
) u_aou_aw_rp_arbiter (
    .I_CLK                          ( I_CLK  ),
    .I_RESETN                       ( I_RESETN  ),

    .I_ARB_MODE                     ( w_arb_mode        ),
    .I_QOS                          ( w_aou_aw_rp_qos   ),
    .I_REQ                          ( w_aou_tx_aw_req ),
    .I_ARB_EN                       ( |(w_aou_tx_aw_req & w_aou_tx_m_axi_awready)),
    .I_LANE_GRANT                   ( w_aw_x_rdy        ),
    
    .O_GRANTED_AGENT                ( w_granted_aw_rp )
);

always_comb begin
    w_aou_tx_fifo_m_axi_aw_rp   = 2'b00;
    w_aou_tx_fifo_m_axi_awid    = 'b0;
    w_aou_tx_fifo_m_axi_awaddr  = 'b0;
    w_aou_tx_fifo_m_axi_awlen   = 'b0;
    w_aou_tx_fifo_m_axi_awsize  = 'b0;
    w_aou_tx_fifo_m_axi_awlock  = 'b0;
    w_aou_tx_fifo_m_axi_awcache = 'b0;
    w_aou_tx_fifo_m_axi_awprot  = 'b0;
    w_aou_tx_fifo_m_axi_awqos   = 'b0;
    w_aou_tx_fifo_m_axi_awuser  = 'b0;
    w_aou_tx_fifo_m_axi_awvalid = 'b0;
    w_aou_tx_m_axi_awready  = 'b0;

    for (int unsigned i = 0; i < RP_CNT ; i ++) begin
        if (w_granted_aw_rp[i] == 1'b1) begin
            w_aou_tx_fifo_m_axi_aw_rp   = i;
            w_aou_tx_fifo_m_axi_awid    = w_aou_tx_m_axi_awid[i];
            w_aou_tx_fifo_m_axi_awaddr  = w_aou_tx_m_axi_awaddr[i];
            w_aou_tx_fifo_m_axi_awlen   = w_aou_tx_m_axi_awlen[i];
            w_aou_tx_fifo_m_axi_awsize  = w_aou_tx_m_axi_awsize[i];
            w_aou_tx_fifo_m_axi_awlock  = w_aou_tx_m_axi_awlock[i];
            w_aou_tx_fifo_m_axi_awcache = w_aou_tx_m_axi_awcache[i];
            w_aou_tx_fifo_m_axi_awprot  = w_aou_tx_m_axi_awprot[i];
            w_aou_tx_fifo_m_axi_awqos   = w_aou_tx_m_axi_awqos[i];
            w_aou_tx_fifo_m_axi_awuser  = w_aou_tx_m_axi_awuser[i];
            w_aou_tx_fifo_m_axi_awvalid = w_aou_tx_aw_valid[i];
            w_aou_tx_m_axi_awready[i]  = w_aou_tx_fifo_m_axi_awready;
        end
    end
end

assign w_writereq_message_byteswap           = {MSG_WR_REQ, I_RP_DEST_RP[w_aou_tx_fifo_m_axi_aw_rp_tmp], 1'b0, w_aou_tx_fifo_m_axi_awlock_tmp, w_aou_writereq_flex, w_aou_tx_fifo_m_axi_awid_tmp, w_aou_tx_fifo_m_axi_awsize_tmp,
                                            w_aou_tx_fifo_m_axi_awprot_tmp, w_aou_tx_fifo_m_axi_awlen_tmp, w_aou_tx_fifo_m_axi_awcache_tmp, w_aou_tx_fifo_m_axi_awqos_tmp, w_aou_tx_fifo_m_axi_awaddr_tmp};


assign w_writereq_message = {<<8{w_writereq_message_byteswap}};


if (TX_BUF_ROOM_SIDES != 0) begin : g_aw_reg
    AOU_FWD_RS
    #(
        .DATA_WIDTH                     (40*AW_G)
    )
    u_axi_slave_aw_reg(
        .I_CLK                          (I_CLK),
        .I_RESETN                       (I_RESETN),

        .I_SVALID                       (w_aou_tx_fifo_m_axi_awvalid_tmp),
        .I_SDATA                        (w_writereq_message),
        .O_SREADY                       (w_aou_tx_fifo_m_axi_awready_tmp),

        .I_MREADY                       (I_AOU_TX_M_AXI_AWREADY),
        .O_MDATA                        (O_AOU_TX_M_AXI_AW_MESSAGE),
        .O_MVALID                       (O_AOU_TX_M_AXI_AWVALID)
    );
end else begin : g_aw_fifo
    AOU_SYNC_FIFO_REG
    #(
        .FIFO_WIDTH                     (40*AW_G),
        .FIFO_DEPTH                     (AXI_AW_FIFO_DEPTH)        
    )
    u_axi_slave_aw_fifo(
        .I_CLK                          (I_CLK),
        .I_RESETN                       (I_RESETN),

        .I_SVALID                       (w_aou_tx_fifo_m_axi_awvalid_tmp),
        .I_SDATA                        (w_writereq_message),
        .O_SREADY                       (w_aou_tx_fifo_m_axi_awready_tmp),

        .I_MREADY                       (I_AOU_TX_M_AXI_AWREADY),
        .O_MDATA                        (O_AOU_TX_M_AXI_AW_MESSAGE),
        .O_MVALID                       (O_AOU_TX_M_AXI_AWVALID),

        .O_EMPTY_CNT                    (),
        .O_FULL_CNT                     ()
    );
end

// Second WriteReq lane: one entry per entry of the lane-0 stage above, pushed and popped
// with it, so the lane leaves with its lane 0, ahead of or with its first WriteData.
if (TX_AW_LANES > 1) begin : g_aw_lane
    logic [40*AW_G-1:0]      w_msg;
    logic                    w_x_valid;

    always_comb begin
        w_msg = '0;
        for (int unsigned i = 0; i < RP_CNT; i++) begin
            if (w_aw_x_pick[i]) begin
                w_msg = {<<8{{MSG_WR_REQ, I_RP_DEST_RP[i], 1'b0, w_aou_tx_m_axi_awlock[i], w_aou_tx_m_axi_awuser[i],
                              w_aou_tx_m_axi_awid[i], w_aou_tx_m_axi_awsize[i], w_aou_tx_m_axi_awprot[i],
                              w_aou_tx_m_axi_awlen[i], w_aou_tx_m_axi_awcache[i], w_aou_tx_m_axi_awqos[i],
                              w_aou_tx_m_axi_awaddr[i]}}};
            end
        end
    end

    if (TX_BUF_ROOM_SIDES != 0) begin : g_reg
        AOU_FWD_RS
        #(
            .DATA_WIDTH                     (1 + 40*AW_G)
        )
        u_axi_slave_aw_x_reg(
            .I_CLK                          (I_CLK),
            .I_RESETN                       (I_RESETN),

            .I_SVALID                       (w_aou_tx_fifo_m_axi_awvalid_tmp),
            .I_SDATA                        ({w_aw_x_taken, w_msg}),
            .O_SREADY                       (),

            .I_MREADY                       (I_AOU_TX_M_AXI_AWREADY),
            .O_MDATA                        ({w_x_valid, O_AOU_TX_M_AXI_AW_X_MESSAGE}),
            .O_MVALID                       ()
        );

`ifdef ASSERTION_ON
// synopsys translate_off
        // This register is pushed without a ready of its own, so it has to hold an entry
        // exactly when the lane-0 register does.
        tx_aw_x_stage_in_step_assertion:
            assert
                property (
                    @(posedge I_CLK) disable iff (!I_RESETN)
                    u_axi_slave_aw_x_reg.O_MVALID == O_AOU_TX_M_AXI_AWVALID
                )
                else begin
                    $error("\n[%t] AOU_TX_AXI_BUFFER: the register of the extra WriteReq lanes and the lane-0 register do not hold an entry together", $time);
                    $finish;
                end
// synopsys translate_on
`endif
    end else begin : g_fifo
        AOU_SYNC_FIFO_REG
        #(
            .FIFO_WIDTH                     (1 + 40*AW_G),
            .FIFO_DEPTH                     (AXI_AW_FIFO_DEPTH)
        )
        u_axi_slave_aw_x_fifo(
            .I_CLK                          (I_CLK),
            .I_RESETN                       (I_RESETN),

            .I_SVALID                       (w_aou_tx_fifo_m_axi_awvalid_tmp),
            .I_SDATA                        ({w_aw_x_taken, w_msg}),
            .O_SREADY                       (),

            .I_MREADY                       (I_AOU_TX_M_AXI_AWREADY),
            .O_MDATA                        ({w_x_valid, O_AOU_TX_M_AXI_AW_X_MESSAGE}),
            .O_MVALID                       (),

            .O_EMPTY_CNT                    (),
            .O_FULL_CNT                     ()
        );
    end

    assign O_AOU_TX_M_AXI_AW_X_VALID = w_x_valid & O_AOU_TX_M_AXI_AWVALID;
end else begin : g_aw_one_lane
    assign O_AOU_TX_M_AXI_AW_X_MESSAGE = '0;
    assign O_AOU_TX_M_AXI_AW_X_VALID   = 1'b0;
end

//-------------------------------------------------------------------------
//  W FIFO w/ RS
//--------------------------------------------------------------------
logic w_w_full_strb [RP_CNT];

integer j;
generate
    if(MAX_AXI_DATA_WD == 256) begin : gen_w_full_strb_256
        always_comb begin
            for (j = 0; j < RP_CNT ; j = j + 1) begin
                case(I_AOU_TX_S_AXI_WDLEN[j])
                    2'b00: w_w_full_strb[j] = &(I_AOU_TX_S_AXI_WSTRB[j][31:0]);
                    default: w_w_full_strb[j] = 1'b0;
                endcase
            end
        end
    end else if(MAX_AXI_DATA_WD == 512) begin : gen_w_full_strb_512
        always_comb begin
            for (j = 0; j < RP_CNT ; j = j + 1) begin
                case(I_AOU_TX_S_AXI_WDLEN[j])
                    2'b00: w_w_full_strb[j] = &(I_AOU_TX_S_AXI_WSTRB[j][31:0]);
                    2'b01: w_w_full_strb[j] = &(I_AOU_TX_S_AXI_WSTRB[j][63:0]);
                    default: w_w_full_strb[j] = 1'b0;
                endcase
            end
        end
    end else if(MAX_AXI_DATA_WD == 1024) begin : gen_w_full_strb_1024
        always_comb begin
            for (j = 0; j < RP_CNT ; j = j + 1) begin
                case(I_AOU_TX_S_AXI_WDLEN[j])
                    2'b00: w_w_full_strb[j] = &(I_AOU_TX_S_AXI_WSTRB[j][31:0]);
                    2'b01: w_w_full_strb[j] = &(I_AOU_TX_S_AXI_WSTRB[j][63:0]);
                    2'b10: w_w_full_strb[j] = &(I_AOU_TX_S_AXI_WSTRB[j][127:0]);
                    default: w_w_full_strb[j] = 1'b0;
                endcase
            end
        end
    end
endgenerate

generate 
    for (i = 0; i < RP_CNT ; i ++) begin : g_w_rp_fifo

        AOU_SYNC_FIFO_REG
        #(
            .FIFO_WIDTH                     (MAX_AXI_DATA_WD + MAX_AXI_STRB_WD + 1 + 2 + 16 + 1),
            .FIFO_DEPTH                     (AXI_W_FIFO_DEPTH)        
        )
        u_axi_slave_w_rp_fifo(
            .I_CLK                          (I_CLK),
            .I_RESETN                       (I_RESETN),

            .I_SVALID                       (I_AOU_TX_S_AXI_WVALID[i]),
            .I_SDATA                        ({I_AOU_TX_S_AXI_WDATA[i], I_AOU_TX_S_AXI_WSTRB[i], I_AOU_TX_S_AXI_WLAST[i], I_AOU_TX_S_AXI_WDLEN[i], I_AOU_TX_S_AXI_WUSER[i], w_w_full_strb[i]}),
            .O_SREADY                       (O_AOU_TX_S_AXI_WREADY[i]),

            .I_MREADY                       (w_aou_tx_m_axi_wready[i] && w_aou_tx_w_credit_valid[i]),
            .O_MDATA                        ({w_aou_tx_m_axi_wdata[i], w_aou_tx_m_axi_wstrb[i], w_aou_tx_m_axi_wlast[i], w_aou_tx_m_axi_wdlen[i], w_aou_tx_m_axi_wuser[i], w_aou_tx_m_axi_wstrb_full[i]}),
            .O_MVALID                       (w_aou_tx_m_axi_wvalid[i]),

            .O_EMPTY_CNT                    (),
            .O_FULL_CNT                     ()
        );


    end
endgenerate

// Extra W lanes from the aligner (TX_W_LANES > 1), formatted into WriteData messages below.
logic [XWL-1:0][1:0]                   w_w_x_rp;
logic [XWL-1:0][MAX_AXI_DATA_WD-1:0]   w_w_x_wdata;
logic [XWL-1:0][MAX_AXI_STRB_WD-1:0]   w_w_x_wstrb;
logic [XWL-1:0]                        w_w_x_wstrb_full;
logic [XWL-1:0][1:0]                   w_w_x_wdlen;
logic [XWL-1:0][15:0]                  w_w_x_wuser;
logic [XWL-1:0]                        w_w_x_wvalid;

// Room for the lanes. The TX core's room check reserves every message on offer
// in one cycle, all lanes included, and takes 128 minus that total in 8 bits, so the total
// must stay below the 128-granule flit buffer: past it the subtraction wraps, every message is
// let in and the flit buffer overwrites itself. The WriteReq, ReadReq and WriteResp entries (one
// or two of each: TX_AW_LANES, TX_AR_LANES, TX_B_LANES) and a CrdtGrant take 9 or 16
// granules; the WriteData lanes of a cycle and the ReadData lanes of an entry share the
// rest, 127 granules less those.
//
// A message's length is its own, not its RP's: a ReadData is as wide as the remote
// requester, and a WriteData as wide as the port its beat came from, which with the
// asymmetric RP mapping need not be the port of that RP's number.
// - WriteData is bounded by construction and needs no check (W_LANE_MAX; 53 granules on
//   RPs of 1024/512/256/256 bits, 45 on 1024+512, 38 on 1024+256). Each subordinate port
//   is routed to one RP, and the mapping does not change while writes are queued, so
//   every beat in an RP's FIFO comes from a port routed there. The lanes of a cycle take
//   one beat each from different RPs, hence from different ports, so together they are
//   never longer than the beats of the TX_W_LANES widest ports. The bound is by port
//   width, not RP width: a narrow RP may carry a 1024-bit beat, but then no other RP has
//   that port's beats. The ports' widths are the RPn_AXI_DATA_WD parameters.
// - ReadData has no such bound: reads from a 1024-bit remote requester return 1024-bit
//   ReadData (27 granules) on every RP, three lanes of them 81 granules. So a ReadData
//   lane joins an entry only while the entry stays within the rest (R_LANE_MAX; 58, 66
//   and 73 granules on those builds with their second request and response lanes). On
//   1024/512/256/256 that is two 1024-bit ReadData, or one with a 512- and a 256-bit one.
// The TX core's check on the offer (tx_buf_need_within_buffer_assertion) watches the total.
//
// With TX_BUF_ROOM_SIDES (a 256-byte FDI) the TX core checks the room of the WriteReq,
// WriteData and ReadReq apart from that of the WriteResp and ReadData, and each group only
// has to fit the flit buffer alone. The ReadData lanes then have no limit: four 1024-bit ReadData
// and two WriteResp are 110 granules, and the WriteData lanes of the widest ports with two
// WriteReq and two ReadReq at most 102.
function automatic int unsigned w_granules(input int unsigned wd);
    return (wd == 1024) ? W1024b_G : (wd == 512) ? W512b_G : W256b_G;
endfunction

function automatic int unsigned w_lane_max();
    int unsigned g [4];
    int unsigned t, w;
    g[0] = w_granules(RP0_AXI_DATA_WD);
    g[1] = w_granules(RP1_AXI_DATA_WD);
    g[2] = w_granules(RP2_AXI_DATA_WD);
    g[3] = w_granules(RP3_AXI_DATA_WD);
    // widest first: the WriteData of the TX_W_LANES widest ports
    for (int unsigned i = 0; i < RP_CNT; i++) begin
        for (int unsigned j = i + 1; j < RP_CNT; j++) begin
            if (g[j] > g[i]) begin t = g[i]; g[i] = g[j]; g[j] = t; end
        end
    end
    w = 0;
    for (int unsigned i = 0; i < RP_CNT; i++) if (i < TX_W_LANES) w = w + g[i];
    return w;
endfunction
localparam int unsigned W_LANE_MAX = w_lane_max();
localparam int unsigned R_LANE_MAX = 127 - W_LANE_MAX - (TX_AW_LANES * AW_G + TX_AR_LANES * AR_G + TX_B_LANES * B_G + 2);

// Second AW lane (TX_AW_LANES > 1): the RP f_lane_pick chooses after the granted one,
// among those whose first beat the aligner has a W lane for. The aligner takes it with
// the granted AW.
always_comb begin
    w_aw_x_pick    = (TX_AW_LANES > 1) ? f_lane_pick(w_aou_tx_aw_req, w_aou_tx_aw_req & w_aw_x_ok, w_granted_aw_rp,
                                                     I_RP_DEST_RP, w_arb_mode inside {2'b01, 2'b10}, w_aou_aw_rp_qos,
                                                     w_aou_aw_next_up) : '0;
end
assign w_aw_x_rdy = w_aw_x_pick & {RP_CNT{w_aw_x_taken}};

// The signal that the flit buffer is low as the write-data order sees it. With TX_W_LONG_FIRST it lets a
// WriteData wider than 256 bits go ahead of an open 256-bit burst, which is for the
// default (Round-Robin) arbitration only: under Port QoS or AXI QoS write data follows
// the order of the granted AWs, so the signal is held off there and the order is the
// same as without TX_W_LONG_FIRST. ARB_MODE is a register output that software sets
// before the link is activated; if it is changed while writes are open, the order
// changes from the next cycle's choice on, and each choice is a legal one either way.
logic w_aw_w_lane_ok;
if (TX_W_LONG_FIRST != 0) begin : g_w_long_first_rr
    assign w_aw_w_lane_ok = I_AOU_TX_LANE_OK & ~(w_arb_mode inside {2'b01, 2'b10});
end else begin : g_w_lane_ok
    assign w_aw_w_lane_ok = I_AOU_TX_LANE_OK;
end

AOU_AW_W_ALIGNER #(
    .TX_LANES       ( TX_W_LANES ),
    .AW_LANES       ( TX_AW_LANES ),
    .W_LONG_FIRST   ( TX_W_LONG_FIRST ),
    .AXI_SLV_NUM    ( RP_CNT ),
    .AXI_DATA_WD    ( MAX_AXI_DATA_WD ),
    .AXI_ADDR_WD    ( AXI_ADDR_WD ),
    .AXI_ID_WD      ( AXI_ID_WD ),
    .AXI_QOS_WD     ( 4 ),
    .AXI_LEN_WD     ( AXI_LEN_WD )
) u_aou_aw_w_aligner 
(
    .I_CLK                          ( I_CLK  ),
    .I_RESETN                       ( I_RESETN  ),

    .I_S_AW_RP_SEL  ( w_aou_tx_fifo_m_axi_aw_rp         ),
    .I_S_AWID       ( w_aou_tx_fifo_m_axi_awid          ),
    .I_S_AWADDR     ( w_aou_tx_fifo_m_axi_awaddr        ),
    .I_S_AWLEN      ( w_aou_tx_fifo_m_axi_awlen         ),
    .I_S_AWSIZE     ( w_aou_tx_fifo_m_axi_awsize        ),
    .I_S_AWLOCK     ( w_aou_tx_fifo_m_axi_awlock        ),
    .I_S_AWCACHE    ( w_aou_tx_fifo_m_axi_awcache       ),
    .I_S_AWPROT     ( w_aou_tx_fifo_m_axi_awprot        ),
    .I_S_AWQOS      ( w_aou_tx_fifo_m_axi_awqos         ),
    .I_S_AWUSER     ( w_aou_tx_fifo_m_axi_awuser        ),
    .I_S_AWVALID    ( w_aou_tx_fifo_m_axi_awvalid       ),
    .O_S_AWREADY    ( w_aou_tx_fifo_m_axi_awready       ),

    .O_S_AW1_OK     ( w_aw_x_ok                         ),
    .I_S_AW1_SEL    ( w_aw_x_pick                       ),
    .O_S_AW1READY   ( w_aw_x_taken                      ),

    .I_S_WDATA      ( w_aou_tx_m_axi_wdata              ),
    .I_S_WSTRB      ( w_aou_tx_m_axi_wstrb              ),
    .I_S_WSTRB_FULL ( w_aou_tx_m_axi_wstrb_full         ),
    .I_S_WLAST      ( w_aou_tx_m_axi_wlast              ),
    .I_S_WDLEN      ( w_aou_tx_m_axi_wdlen              ),
    .I_S_WUSER      ( w_aou_tx_m_axi_wuser              ),
    .I_S_WVALID     ( w_aou_tx_m_axi_wvalid & w_aou_tx_w_credit_valid),
    .O_S_WREADY     ( w_aou_tx_m_axi_wready             ),

    .O_AW_RP_READY  ( w_aou_tx_aw_rp_ready              ),

    .I_S_DEST_RP    ( I_RP_DEST_RP[RP_CNT-1:0]          ),
    .I_LANE_OK      ( w_aw_w_lane_ok                    ),

    .O_M_AW_RP_SEL  ( w_aou_tx_fifo_m_axi_aw_rp_tmp     ),
    .O_M_AWID       ( w_aou_tx_fifo_m_axi_awid_tmp      ),
    .O_M_AWADDR     ( w_aou_tx_fifo_m_axi_awaddr_tmp    ),
    .O_M_AWLEN      ( w_aou_tx_fifo_m_axi_awlen_tmp     ),
    .O_M_AWSIZE     ( w_aou_tx_fifo_m_axi_awsize_tmp    ),
    .O_M_AWLOCK     ( w_aou_tx_fifo_m_axi_awlock_tmp    ),
    .O_M_AWCACHE    ( w_aou_tx_fifo_m_axi_awcache_tmp   ),
    .O_M_AWPROT     ( w_aou_tx_fifo_m_axi_awprot_tmp    ),
    .O_M_AWQOS      ( w_aou_tx_fifo_m_axi_awqos_tmp     ),
    .O_M_AWUSER     ( w_aou_tx_fifo_m_axi_awuser_tmp    ),
    .O_M_AWVALID    ( w_aou_tx_fifo_m_axi_awvalid_tmp   ),
    .I_M_AWREADY    ( w_aou_tx_fifo_m_axi_awready_tmp   ),      

    .O_M_W_RP_SEL   ( w_aou_tx_fifo_m_axi_w_rp_tmp      ),
    .O_M_WDATA      ( w_aou_tx_fifo_m_axi_wdata         ),
    .O_M_WSTRB      ( w_aou_tx_fifo_m_axi_wstrb         ),
    .O_M_WSTRB_FULL ( w_aou_tx_fifo_m_axi_wstrb_full    ),
    .O_M_WLAST      ( w_aou_tx_fifo_m_axi_wlast         ),
    .O_M_WDLEN      ( w_aou_tx_fifo_m_axi_wdlen         ),
    .O_M_WUSER      ( w_aou_tx_fifo_m_axi_wuser         ),
    .O_M_WVALID     ( w_aou_tx_fifo_m_axi_wvalid        ),
    .I_M_WREADY     ( w_aou_tx_fifo_m_axi_wready        ),

    .O_M_W_X_RP_SEL     ( w_w_x_rp                      ),
    .O_M_W_X_WDATA      ( w_w_x_wdata                   ),
    .O_M_W_X_WSTRB      ( w_w_x_wstrb                   ),
    .O_M_W_X_WSTRB_FULL ( w_w_x_wstrb_full              ),
    .O_M_W_X_WDLEN      ( w_w_x_wdlen                   ),
    .O_M_W_X_WUSER      ( w_w_x_wuser                   ),
    .O_M_W_X_WVALID     ( w_w_x_wvalid                  )
);


logic [1:0] w_writedata_message_dlen;

logic [1024-1:0]    w_fifo_wdata_ext;
logic [128-1:0]     w_fifo_wstrb_ext;


always_comb begin
    w_fifo_wdata_ext = '0;
    w_fifo_wstrb_ext = '0;

    w_fifo_wdata_ext[$bits(w_aou_tx_fifo_m_axi_wdata)-1:0] = w_aou_tx_fifo_m_axi_wdata;
    w_fifo_wstrb_ext[$bits(w_aou_tx_fifo_m_axi_wstrb)-1:0] = w_aou_tx_fifo_m_axi_wstrb;

    case (w_aou_tx_fifo_m_axi_wdlen)
        2'b00 : begin
            w_writedata_wo_strb_message_byteswap = {MSG_WRF_DATA, I_RP_DEST_RP[w_aou_tx_fifo_m_axi_w_rp_tmp], 2'b00, w_aou_writedata_flex, w_fifo_wdata_ext[255:0], 768'b0, 32'b0};
            w_writedata_message_byteswap         = {MSG_WR_DATA,  I_RP_DEST_RP[w_aou_tx_fifo_m_axi_w_rp_tmp], 2'b00, w_aou_writedata_flex, w_fifo_wdata_ext[255:0], w_fifo_wstrb_ext[31:0], 768'b0, 96'b0, 24'b0};
        end
        2'b01 : begin 
            w_writedata_wo_strb_message_byteswap = {MSG_WRF_DATA, I_RP_DEST_RP[w_aou_tx_fifo_m_axi_w_rp_tmp], 2'b01, w_aou_writedata_flex, w_fifo_wdata_ext[511:0], 512'b0, 32'b0};
            w_writedata_message_byteswap         = {MSG_WR_DATA,  I_RP_DEST_RP[w_aou_tx_fifo_m_axi_w_rp_tmp], 2'b01, w_aou_writedata_flex, w_fifo_wdata_ext[511:0], w_fifo_wstrb_ext[63:0], 512'b0, 64'b0, 24'b0};
        end
        2'b10 : begin 
            w_writedata_wo_strb_message_byteswap = {MSG_WRF_DATA, I_RP_DEST_RP[w_aou_tx_fifo_m_axi_w_rp_tmp], 2'b10, w_aou_writedata_flex, w_fifo_wdata_ext, 32'b0};
            w_writedata_message_byteswap         = {MSG_WR_DATA,  I_RP_DEST_RP[w_aou_tx_fifo_m_axi_w_rp_tmp], 2'b10, w_aou_writedata_flex, w_fifo_wdata_ext, w_fifo_wstrb_ext, 24'b0};
        end
        default : begin
            w_writedata_wo_strb_message_byteswap = '0;
            w_writedata_message_byteswap         = '0;
        end
    endcase
end

assign w_writedata_message = {<<8{w_writedata_message_byteswap}};
assign w_writedata_wo_strb_message = {<<8{w_writedata_wo_strb_message_byteswap}};

logic [40*W1024b_G-1:0] w_writedata_wf_message_en;

assign w_writedata_wf_message_en = w_aou_tx_fifo_m_axi_wstrb_full ? {{(40*(W1024b_G-WF1024b_G)){1'b0}} , w_writedata_wo_strb_message} : w_writedata_message; 


if (TX_BUF_ROOM_SIDES != 0) begin : g_w_reg
    AOU_FWD_RS
    #(
        .DATA_WIDTH                     (2 + 2 + 40*W1024b_G + 1)
    )
    u_axi_slave_w_reg(
        .I_CLK                          (I_CLK),
        .I_RESETN                       (I_RESETN),

        .I_SVALID                       (w_aou_tx_fifo_m_axi_wvalid),
        .I_SDATA                        ({w_aou_tx_fifo_m_axi_wdlen, w_aou_tx_fifo_m_axi_w_rp_tmp, w_writedata_wf_message_en, w_aou_tx_fifo_m_axi_wstrb_full}),
        .O_SREADY                       (w_aou_tx_fifo_m_axi_wready),

        .I_MREADY                       (I_AOU_TX_M_AXI_WREADY),
        .O_MDATA                        ({O_AOU_TX_M_AXI_WDLEN, O_AOU_TX_M_AXI_W_RP, O_AOU_TX_M_AXI_W_MESSAGE, O_AOU_TX_M_AXI_WSTRB_FULL}),
        .O_MVALID                       (O_AOU_TX_M_AXI_WVALID)
    );
end else begin : g_w_fifo
    AOU_SYNC_FIFO_REG
    #(
        .FIFO_WIDTH                     (2 + 2 + 40*W1024b_G + 1),
        .FIFO_DEPTH                     (AXI_W_FIFO_DEPTH)        
    )
    u_axi_slave_w_fifo(
        .I_CLK                          (I_CLK),
        .I_RESETN                       (I_RESETN),

        .I_SVALID                       (w_aou_tx_fifo_m_axi_wvalid),
        .I_SDATA                        ({w_aou_tx_fifo_m_axi_wdlen, w_aou_tx_fifo_m_axi_w_rp_tmp, w_writedata_wf_message_en, w_aou_tx_fifo_m_axi_wstrb_full}),
        .O_SREADY                       (w_aou_tx_fifo_m_axi_wready),

        .I_MREADY                       (I_AOU_TX_M_AXI_WREADY),
        .O_MDATA                        ({O_AOU_TX_M_AXI_WDLEN, O_AOU_TX_M_AXI_W_RP, O_AOU_TX_M_AXI_W_MESSAGE, O_AOU_TX_M_AXI_WSTRB_FULL}),
        .O_MVALID                       (O_AOU_TX_M_AXI_WVALID),

        .O_EMPTY_CNT                    (),
        .O_FULL_CNT                     ()
    );
end

// WriteData message of a beat of length wdlen, as above (WriteDataFull when wf).
function automatic logic [40*W1024b_G-1:0] f_wdata_message(input logic [1:0] wdlen, input logic [1:0] dest,
                                                           input logic [15:0] flex, input logic [1023:0] wdata,
                                                           input logic [127:0] wstrb, input logic wf);
    logic [40*W1024b_G-1:0]  msg;
    logic [40*WF1024b_G-1:0] msg_f;
    msg   = '0;
    msg_f = '0;
    case (wdlen)
        2'b00 : begin
            msg_f = {MSG_WRF_DATA, dest, 2'b00, flex, wdata[255:0], 768'b0, 32'b0};
            msg   = {MSG_WR_DATA,  dest, 2'b00, flex, wdata[255:0], wstrb[31:0], 768'b0, 96'b0, 24'b0};
        end
        2'b01 : begin
            msg_f = {MSG_WRF_DATA, dest, 2'b01, flex, wdata[511:0], 512'b0, 32'b0};
            msg   = {MSG_WR_DATA,  dest, 2'b01, flex, wdata[511:0], wstrb[63:0], 512'b0, 64'b0, 24'b0};
        end
        2'b10 : begin
            msg_f = {MSG_WRF_DATA, dest, 2'b10, flex, wdata, 32'b0};
            msg   = {MSG_WR_DATA,  dest, 2'b10, flex, wdata, wstrb, 24'b0};
        end
        default : begin
            msg_f = '0;
            msg   = '0;
        end
    endcase
    msg   = {<<8{msg}};
    msg_f = {<<8{msg_f}};
    return wf ? {{(40*(W1024b_G-WF1024b_G)){1'b0}}, msg_f} : msg;
endfunction

// Extra W lanes: one entry of this stage per entry of the lane-0 stage above, pushed and
// popped with it, so the lanes of an entry leave together with its lane 0.
if (TX_W_LANES > 1) begin : g_w_lanes
    logic [XWL-1:0][40*W1024b_G-1:0] w_msg;
    logic [XWL-1:0]                  w_x_valid;

    always_comb begin
        for (int unsigned k = 0; k < XWL; k++) begin
            logic [1023:0] wdata_ext;
            logic [127:0]  wstrb_ext;
            wdata_ext = '0;
            wstrb_ext = '0;
            wdata_ext[MAX_AXI_DATA_WD-1:0] = w_w_x_wdata[k];
            wstrb_ext[MAX_AXI_STRB_WD-1:0] = w_w_x_wstrb[k];
            w_msg[k] = f_wdata_message(w_w_x_wdlen[k], I_RP_DEST_RP[w_w_x_rp[k]], w_w_x_wuser[k],
                                       wdata_ext, wstrb_ext, w_w_x_wstrb_full[k]);
        end
    end

    if (TX_BUF_ROOM_SIDES != 0) begin : g_reg
        AOU_FWD_RS
        #(
            .DATA_WIDTH                     (XWL * (1 + 2 + 40*W1024b_G + 1))
        )
        u_axi_slave_w_x_reg(
            .I_CLK                          (I_CLK),
            .I_RESETN                       (I_RESETN),

            .I_SVALID                       (w_aou_tx_fifo_m_axi_wvalid),
            .I_SDATA                        ({w_w_x_wvalid, w_w_x_wdlen, w_msg, w_w_x_wstrb_full}),
            .O_SREADY                       (),

            .I_MREADY                       (I_AOU_TX_M_AXI_WREADY),
            .O_MDATA                        ({w_x_valid, O_AOU_TX_M_AXI_W_X_WDLEN, O_AOU_TX_M_AXI_W_X_MESSAGE, O_AOU_TX_M_AXI_W_X_WSTRB_FULL}),
            .O_MVALID                       ()
        );

`ifdef ASSERTION_ON
// synopsys translate_off
        // This register is pushed without a ready of its own, so it has to hold an entry
        // exactly when the lane-0 register does.
        tx_w_x_stage_in_step_assertion:
            assert
                property (
                    @(posedge I_CLK) disable iff (!I_RESETN)
                    u_axi_slave_w_x_reg.O_MVALID == O_AOU_TX_M_AXI_WVALID
                )
                else begin
                    $error("\n[%t] AOU_TX_AXI_BUFFER: the register of the extra WriteData lanes and the lane-0 register do not hold an entry together", $time);
                    $finish;
                end
// synopsys translate_on
`endif
    end else begin : g_fifo
        AOU_SYNC_FIFO_REG
        #(
            .FIFO_WIDTH                     (XWL * (1 + 2 + 40*W1024b_G + 1)),
            .FIFO_DEPTH                     (AXI_W_FIFO_DEPTH)
        )
        u_axi_slave_w_x_fifo(
            .I_CLK                          (I_CLK),
            .I_RESETN                       (I_RESETN),

            .I_SVALID                       (w_aou_tx_fifo_m_axi_wvalid),
            .I_SDATA                        ({w_w_x_wvalid, w_w_x_wdlen, w_msg, w_w_x_wstrb_full}),
            .O_SREADY                       (),

            .I_MREADY                       (I_AOU_TX_M_AXI_WREADY),
            .O_MDATA                        ({w_x_valid, O_AOU_TX_M_AXI_W_X_WDLEN, O_AOU_TX_M_AXI_W_X_MESSAGE, O_AOU_TX_M_AXI_W_X_WSTRB_FULL}),
            .O_MVALID                       (),

            .O_EMPTY_CNT                    (),
            .O_FULL_CNT                     ()
        );
    end

    // An empty stage shows its last entry; a lane belongs to the entry on offer only.
    assign O_AOU_TX_M_AXI_W_X_VALID = w_x_valid & {XWL{O_AOU_TX_M_AXI_WVALID}};
end else begin : g_w_one_lane
    assign O_AOU_TX_M_AXI_W_X_WDLEN       = '0;
    assign O_AOU_TX_M_AXI_W_X_MESSAGE     = '0;
    assign O_AOU_TX_M_AXI_W_X_WSTRB_FULL  = '0;
    assign O_AOU_TX_M_AXI_W_X_VALID       = '0;
end


//-------------------------------------------------------------------------
//  AR channel
//--------------------------------------------------------------------
generate
    for (i =0; i < RP_CNT ; i++) begin :g_ar_rp_fifo
        AOU_TX_QOS_BUFFER
        #(
            .FIFO_WIDTH                     (AXI_ID_WD + AXI_ADDR_WD + AXI_LEN_WD + 3 + 1 + 4 + 3 + 4 + 16),
            .FIFO_DEPTH                     (AXI_AR_FIFO_DEPTH)        
        )
        u_axi_slave_ar_rp_fifo(
            .I_CLK                          ( I_CLK                     ),
            .I_RESETN                       ( I_RESETN                  ),

            .I_SVALID                       ( I_AOU_TX_S_AXI_ARVALID[i] ),
            .I_TRANS_QOS                    ( w_aou_ar_fifo_qos[i]      ),
            .I_SDATA                        ( {I_AOU_TX_S_AXI_ARID[i], I_AOU_TX_S_AXI_ARADDR[i], I_AOU_TX_S_AXI_ARLEN[i], I_AOU_TX_S_AXI_ARSIZE[i], 
                                              I_AOU_TX_S_AXI_ARLOCK[i], I_AOU_TX_S_AXI_ARCACHE[i], I_AOU_TX_S_AXI_ARPROT[i], I_AOU_TX_S_AXI_ARQOS[i], I_AOU_TX_S_AXI_ARUSER[i]}   ),
            .O_SREADY                       ( O_AOU_TX_S_AXI_ARREADY[i] ),

            .I_MREADY                       ( (w_aou_tx_m_axi_arready[i] || w_ar_x_rdy[i]) && w_aou_tx_ar_credit_valid[i]  ),
            .O_MDATA                        ( {w_aou_tx_m_axi_arid[i], w_aou_tx_m_axi_araddr[i], w_aou_tx_m_axi_arlen[i], w_aou_tx_m_axi_arsize[i], 
                                              w_aou_tx_m_axi_arlock[i], w_aou_tx_m_axi_arcache[i], w_aou_tx_m_axi_arprot[i], w_aou_tx_m_axi_arqos[i], w_aou_tx_m_axi_aruser[i]}   ),
            .O_TRANS_QOS                    ( w_aou_ar_rp_qos[i]        ),
            .O_NEXT_UP                      ( w_aou_ar_next_up[i]       ),
            .O_MVALID                       ( w_aou_tx_m_axi_arvalid[i] ),
            
            .I_PRIOR_TIMER_TIMER_RESOLUTION ( I_PRIOR_TIMER_TIMER_RESOLUTION),
            .I_PRIOR_TIMER_TIMER_THRESHOLD  ( I_PRIOR_TIMER_TIMER_THRESHOLD )
        );
    end
endgenerate

logic [RP_CNT-1:0]  w_granted_ar_rp;

AOU_TX_QOS_ARBITER #(
    .RP_CNT                         ( RP_CNT )
) u_aou_ar_rp_arbiter (
    .I_CLK                          ( I_CLK  ),
    .I_RESETN                       ( I_RESETN  ),

    .I_ARB_MODE                     ( w_arb_mode                ),
    .I_QOS                          ( w_aou_ar_rp_qos           ),
    .I_REQ                          ( w_aou_tx_ar_req           ),
    .I_ARB_EN                       ( |(w_aou_tx_ar_req & w_aou_tx_m_axi_arready) ),
    .I_LANE_GRANT                   ( w_ar_x_rdy                ),
    
    .O_GRANTED_AGENT                ( w_granted_ar_rp )
);

always_comb begin
    w_aou_tx_fifo_m_axi_ar_rp   = 2'b00;
    w_aou_tx_fifo_m_axi_arid    = 'b0;
    w_aou_tx_fifo_m_axi_araddr  = 'b0;
    w_aou_tx_fifo_m_axi_arlen   = 'b0;
    w_aou_tx_fifo_m_axi_arsize  = 'b0;
    w_aou_tx_fifo_m_axi_arlock  = 'b0;
    w_aou_tx_fifo_m_axi_arcache = 'b0;
    w_aou_tx_fifo_m_axi_arprot  = 'b0;
    w_aou_tx_fifo_m_axi_arqos   = 'b0;
    w_aou_tx_fifo_m_axi_aruser  = 'b0;
    w_aou_tx_fifo_m_axi_arvalid = 'b0;
    w_aou_tx_m_axi_arready  = 'b0;

    for (int unsigned i = 0 ; i < RP_CNT ; i++) begin
        if (w_granted_ar_rp[i] == 1'b1) begin
            w_aou_tx_fifo_m_axi_ar_rp   = I_RP_DEST_RP[i];
            w_aou_tx_fifo_m_axi_arid    = w_aou_tx_m_axi_arid[i];
            w_aou_tx_fifo_m_axi_araddr  = w_aou_tx_m_axi_araddr[i];
            w_aou_tx_fifo_m_axi_arlen   = w_aou_tx_m_axi_arlen[i];
            w_aou_tx_fifo_m_axi_arsize  = w_aou_tx_m_axi_arsize[i];
            w_aou_tx_fifo_m_axi_arlock  = w_aou_tx_m_axi_arlock[i];
            w_aou_tx_fifo_m_axi_arcache = w_aou_tx_m_axi_arcache[i];
            w_aou_tx_fifo_m_axi_arprot  = w_aou_tx_m_axi_arprot[i];
            w_aou_tx_fifo_m_axi_arqos   = w_aou_tx_m_axi_arqos[i];
            w_aou_tx_fifo_m_axi_aruser  = w_aou_tx_m_axi_aruser[i];
            w_aou_tx_fifo_m_axi_arvalid = w_aou_tx_ar_req[i];
            w_aou_tx_m_axi_arready[i]  = w_aou_tx_fifo_m_axi_arready;
        end
    end
end


assign w_readreq_message_byteswap  = {MSG_RD_REQ, w_aou_tx_fifo_m_axi_ar_rp, 1'b0, w_aou_tx_fifo_m_axi_arlock, w_aou_readreq_flex, w_aou_tx_fifo_m_axi_arid, w_aou_tx_fifo_m_axi_arsize, w_aou_tx_fifo_m_axi_arprot,
                            w_aou_tx_fifo_m_axi_arlen, w_aou_tx_fifo_m_axi_arcache, w_aou_tx_fifo_m_axi_arqos, w_aou_tx_fifo_m_axi_araddr};


assign w_readreq_message = {<<8{w_readreq_message_byteswap}};


AOU_SYNC_FIFO_REG
#(
    .FIFO_WIDTH                     (40*AR_G),
    .FIFO_DEPTH                     (AXI_AW_FIFO_DEPTH)        
)
u_axi_slave_ar_fifo(
    .I_CLK                          (I_CLK),
    .I_RESETN                       (I_RESETN),

    .I_SVALID                       (w_aou_tx_fifo_m_axi_arvalid),
    .I_SDATA                        (w_readreq_message),
    .O_SREADY                       (w_aou_tx_fifo_m_axi_arready),

    .I_MREADY                       (I_AOU_TX_M_AXI_ARREADY),
    .O_MDATA                        (O_AOU_TX_M_AXI_AR_MESSAGE),
    .O_MVALID                       (O_AOU_TX_M_AXI_ARVALID),

    .O_EMPTY_CNT                    (),
    .O_FULL_CNT                     ()
);

// Second ReadReq lane (TX_AR_LANES > 1): the entry pushed for the granted RP also
// carries the head of the RP f_lane_pick chooses. Unlike the data lanes it does not wait
// for the flit buffer to drain (I_AOU_TX_LANE_OK): a 3-granule message cannot hold the flit buffer
// for the other classes, and on a full link a remote die's read data would otherwise
// take the cycles the local ReadReqs need, so the local reads would fall behind. One
// entry of this FIFO per entry of u_axi_slave_ar_fifo, pushed and popped with it, so
// the lane leaves with its lane 0.
if (TX_AR_LANES > 1) begin : g_ar_lane
    logic [RP_CNT-1:0]       w_grant;
    logic [40*AR_G-1:0]      w_msg;
    logic                    w_x_valid;

    always_comb begin
        w_grant = f_lane_pick(w_aou_tx_ar_req, w_aou_tx_ar_req, w_granted_ar_rp, I_RP_DEST_RP,
                              w_arb_mode inside {2'b01, 2'b10}, w_aou_ar_rp_qos, w_aou_ar_next_up);
        w_msg   = '0;
        for (int unsigned i = 0; i < RP_CNT; i++) begin
            if (w_grant[i]) begin
                w_msg = {<<8{{MSG_RD_REQ, I_RP_DEST_RP[i], 1'b0, w_aou_tx_m_axi_arlock[i], w_aou_tx_m_axi_aruser[i],
                              w_aou_tx_m_axi_arid[i], w_aou_tx_m_axi_arsize[i], w_aou_tx_m_axi_arprot[i],
                              w_aou_tx_m_axi_arlen[i], w_aou_tx_m_axi_arcache[i], w_aou_tx_m_axi_arqos[i],
                              w_aou_tx_m_axi_araddr[i]}}};
            end
        end
    end
    assign w_ar_x_rdy = w_grant & {RP_CNT{w_aou_tx_fifo_m_axi_arready}};

    AOU_SYNC_FIFO_REG
    #(
        .FIFO_WIDTH                     (1 + 40*AR_G),
        .FIFO_DEPTH                     (AXI_AW_FIFO_DEPTH)
    )
    u_axi_slave_ar_x_fifo(
        .I_CLK                          (I_CLK),
        .I_RESETN                       (I_RESETN),

        .I_SVALID                       (w_aou_tx_fifo_m_axi_arvalid),
        .I_SDATA                        ({|w_grant, w_msg}),
        .O_SREADY                       (),

        .I_MREADY                       (I_AOU_TX_M_AXI_ARREADY),
        .O_MDATA                        ({w_x_valid, O_AOU_TX_M_AXI_AR_X_MESSAGE}),
        .O_MVALID                       (),

        .O_EMPTY_CNT                    (),
        .O_FULL_CNT                     ()
    );

    // An empty FIFO shows its last entry; a lane belongs to the entry on offer only.
    assign O_AOU_TX_M_AXI_AR_X_VALID = w_x_valid & O_AOU_TX_M_AXI_ARVALID;
end else begin : g_ar_one_lane
    assign w_ar_x_rdy                  = '0;
    assign O_AOU_TX_M_AXI_AR_X_MESSAGE = '0;
    assign O_AOU_TX_M_AXI_AR_X_VALID   = 1'b0;
end
//-------------------------------------------------------------------------
//  B channel
//--------------------------------------------------------------------
logic w_granted_b_1024 [RP_CNT];  
logic w_granted_b_512 [RP_CNT];    
logic w_granted_b_256 [RP_CNT];
logic w_granted_fifo_valid [RP_CNT];
logic w_granted_fifo_ready [RP_CNT];

generate 
    for (i = 0; i < RP_CNT; i ++) begin : g_b_rp_fifo
        AOU_3X1_ARBITER u_aou_tx_rp_b_arbiter (
            .I_CLK                              ( I_CLK  ),
            .I_RESETN                           ( I_RESETN  ),

            .I_REQ                              ( {I_AOU_TX_S_AXI_BVALID_1024[i], I_AOU_TX_S_AXI_BVALID_512[i], I_AOU_TX_S_AXI_BVALID_256[i]}  ),
            .I_ARB_EN                           ( (I_AOU_TX_S_AXI_BVALID_1024[i] & O_AOU_TX_S_AXI_BREADY_1024[i]) || (I_AOU_TX_S_AXI_BVALID_512[i] & O_AOU_TX_S_AXI_BREADY_512[i]) || (I_AOU_TX_S_AXI_BVALID_256[i] & O_AOU_TX_S_AXI_BREADY_256[i]) ),
            
            .O_GRANTED_AGENT                    ( {w_granted_b_1024[i], w_granted_b_512[i], w_granted_b_256[i]} )
        );

        always_comb begin
            O_AOU_TX_S_AXI_BREADY_1024[i] = 'b0;
            O_AOU_TX_S_AXI_BREADY_512[i]  = 'b0;
            O_AOU_TX_S_AXI_BREADY_256[i]  = 'b0;
            case ({w_granted_b_1024[i], w_granted_b_512[i], w_granted_b_256[i]})
                3'b001 : begin
                    w_granted_fifo_bvalid[i]  = I_AOU_TX_S_AXI_BVALID_256[i];
                    w_granted_fifo_bid[i]    = I_AOU_TX_S_AXI_BID_256[i];
                    w_granted_fifo_bresp[i]  = I_AOU_TX_S_AXI_BRESP_256[i];
                    w_granted_fifo_buser[i]  = I_AOU_TX_S_AXI_BUSER_256[i];
                    O_AOU_TX_S_AXI_BREADY_256[i] = w_granted_fifo_bready[i];
                end
                3'b010 : begin 
                    w_granted_fifo_bvalid[i]  = I_AOU_TX_S_AXI_BVALID_512[i];
                    w_granted_fifo_bid[i]    = I_AOU_TX_S_AXI_BID_512[i];
                    w_granted_fifo_bresp[i]  = I_AOU_TX_S_AXI_BRESP_512[i];
                    w_granted_fifo_buser[i]  = I_AOU_TX_S_AXI_BUSER_512[i];
                    O_AOU_TX_S_AXI_BREADY_512[i] = w_granted_fifo_bready[i];
                end
                3'b100 : begin 
                    w_granted_fifo_bvalid[i]  = I_AOU_TX_S_AXI_BVALID_1024[i];
                    w_granted_fifo_bid[i]    = I_AOU_TX_S_AXI_BID_1024[i];
                    w_granted_fifo_bresp[i]  = I_AOU_TX_S_AXI_BRESP_1024[i];
                    w_granted_fifo_buser[i]  = I_AOU_TX_S_AXI_BUSER_1024[i];
                    O_AOU_TX_S_AXI_BREADY_1024[i] = w_granted_fifo_bready[i];
                end
                default : begin 
                    w_granted_fifo_bvalid[i]  = 1'b0;
                    w_granted_fifo_bid[i]    = {(AXI_ID_WD){1'b0}};
                    w_granted_fifo_bresp[i]  = 2'b0;
                    w_granted_fifo_buser[i]  = 16'b0;
                end
            endcase
        end

        AOU_SYNC_FIFO_REG
        #(
            .FIFO_WIDTH                     (AXI_ID_WD + 2 + 16),
            .FIFO_DEPTH                     (AXI_B_FIFO_DEPTH)        
        )
        u_axi_master_rp_b_fifo(
            .I_CLK                          (I_CLK),
            .I_RESETN                       (I_RESETN),

            .I_SVALID                       (w_granted_fifo_bvalid[i]),
            .I_SDATA                        ({w_granted_fifo_bid[i], w_granted_fifo_bresp[i], w_granted_fifo_buser[i]}),
            .O_SREADY                       (w_granted_fifo_bready[i]),

            .I_MREADY                       ((w_aou_tx_s_axi_bready[i] || w_b_x_rdy[i]) && w_aou_tx_b_credit_valid[i]),
            .O_MDATA                        ({w_aou_tx_s_axi_bid[i], w_aou_tx_s_axi_bresp[i], w_aou_tx_s_axi_buser[i]}),  
            .O_MVALID                       (w_aou_tx_s_axi_bvalid[i]),

            .O_EMPTY_CNT                    (),
            .O_FULL_CNT                     ()
        );
    end

endgenerate

logic [RP_CNT-1:0]  w_granted_b_rp;

AOU_TX_ARBITER #(
    .RP_CNT                         ( RP_CNT )
) u_aou_b_rp_arbiter (
    .I_CLK                          ( I_CLK  ),
    .I_RESETN                       ( I_RESETN  ),

    .I_REQ                          ( w_aou_tx_b_req ),
    .I_ARB_EN                       ( |(w_aou_tx_b_req & w_aou_tx_s_axi_bready) ),
    
    .O_GRANTED_AGENT                ( w_granted_b_rp )
);


always_comb begin
    w_aou_tx_fifo_s_axi_b_rp        = 2'b00;
    w_aou_tx_fifo_s_axi_bid         = 'b0;
    w_aou_tx_fifo_s_axi_bresp       = 'b0;
    w_aou_tx_fifo_s_axi_buser       = 'b0;
    w_aou_tx_fifo_s_axi_bvalid      = 'b0;
    w_aou_tx_s_axi_bready           = 'b0;

    for (int unsigned i = 0; i < RP_CNT ; i ++) begin
        if (w_granted_b_rp[i] == 1'b1) begin
            w_aou_tx_fifo_s_axi_b_rp        = I_RP_DEST_RP[i];
            w_aou_tx_fifo_s_axi_bid         = w_aou_tx_s_axi_bid[i];
            w_aou_tx_fifo_s_axi_bresp       = w_aou_tx_s_axi_bresp[i];
            w_aou_tx_fifo_s_axi_buser       = w_aou_tx_s_axi_buser[i];
            w_aou_tx_fifo_s_axi_bvalid      = w_aou_tx_b_req[i];
            w_aou_tx_s_axi_bready[i]        = w_aou_tx_fifo_s_axi_bready;
        end
    end
end


logic [AXI_ID_WD-1:0]   w_aou_tx_m_axi_bid;
logic [1:0]             w_aou_tx_m_axi_bresp;
logic [15:0]            w_aou_tx_m_axi_buser;
logic [1:0]             w_aou_tx_m_axi_b_rp;


AOU_SYNC_FIFO_REG
#(
    .FIFO_WIDTH                     (2+ AXI_ID_WD + 2 + 16),
    .FIFO_DEPTH                     (AXI_B_FIFO_DEPTH)        
)
u_axi_master_b_fifo(
    .I_CLK                          (I_CLK),
    .I_RESETN                       (I_RESETN),

    .I_SVALID                       (w_aou_tx_fifo_s_axi_bvalid),
    .I_SDATA                        ({w_aou_tx_fifo_s_axi_b_rp, w_aou_tx_fifo_s_axi_bid, w_aou_tx_fifo_s_axi_bresp, w_aou_tx_fifo_s_axi_buser}),
    .O_SREADY                       (w_aou_tx_fifo_s_axi_bready),

    .I_MREADY                       (I_AOU_TX_M_AXI_BREADY),
    .O_MDATA                        ({w_aou_tx_m_axi_b_rp, w_aou_tx_m_axi_bid, w_aou_tx_m_axi_bresp, w_aou_tx_m_axi_buser}),
    .O_MVALID                       (O_AOU_TX_M_AXI_BVALID),

    .O_EMPTY_CNT                    (),
    .O_FULL_CNT                     ()
);
assign O_AOU_TX_B_FIFO_SVALID = w_granted_fifo_bvalid;

assign w_writeresp_message_byteswap      = {MSG_WR_RESP, w_aou_tx_m_axi_b_rp, 2'b0, w_aou_writeresp_flex, w_aou_tx_m_axi_bid, w_aou_tx_m_axi_bresp, 4'b0};

assign w_writeresp_message = {<<8{w_writeresp_message_byteswap}};

assign O_AOU_TX_M_AXI_B_MESSAGE = w_writeresp_message;

// Second WriteResp lane (TX_B_LANES > 1), as for ReadReq above.
if (TX_B_LANES > 1) begin : g_b_lane
    logic [RP_CNT-1:0]       w_grant;
    logic [1:0]              w_rp,  w_x_rp;
    logic [AXI_ID_WD-1:0]    w_bid, w_x_bid;
    logic [1:0]              w_bresp, w_x_bresp;
    logic [15:0]             w_buser, w_x_buser;
    logic                    w_x_valid;

    always_comb begin
        w_grant = f_lane_pick(w_aou_tx_b_req, w_aou_tx_b_req, w_granted_b_rp, I_RP_DEST_RP, 1'b0, '0, '0);
        w_rp    = '0;
        w_bid   = '0;
        w_bresp = '0;
        w_buser = '0;
        for (int unsigned i = 0; i < RP_CNT; i++) begin
            if (w_grant[i]) begin
                w_rp    = I_RP_DEST_RP[i];
                w_bid   = w_aou_tx_s_axi_bid[i];
                w_bresp = w_aou_tx_s_axi_bresp[i];
                w_buser = w_aou_tx_s_axi_buser[i];
            end
        end
    end
    assign w_b_x_rdy = w_grant & {RP_CNT{w_aou_tx_fifo_s_axi_bready}};

    AOU_SYNC_FIFO_REG
    #(
        .FIFO_WIDTH                     (1 + 2 + AXI_ID_WD + 2 + 16),
        .FIFO_DEPTH                     (AXI_B_FIFO_DEPTH)
    )
    u_axi_master_b_x_fifo(
        .I_CLK                          (I_CLK),
        .I_RESETN                       (I_RESETN),

        .I_SVALID                       (w_aou_tx_fifo_s_axi_bvalid),
        .I_SDATA                        ({|w_grant, w_rp, w_bid, w_bresp, w_buser}),
        .O_SREADY                       (),

        .I_MREADY                       (I_AOU_TX_M_AXI_BREADY),
        .O_MDATA                        ({w_x_valid, w_x_rp, w_x_bid, w_x_bresp, w_x_buser}),
        .O_MVALID                       (),

        .O_EMPTY_CNT                    (),
        .O_FULL_CNT                     ()
    );

    assign O_AOU_TX_M_AXI_B_X_MESSAGE = {<<8{{MSG_WR_RESP, w_x_rp, 2'b0, w_x_buser, w_x_bid, w_x_bresp, 4'b0}}};
    assign O_AOU_TX_M_AXI_B_X_VALID   = w_x_valid & O_AOU_TX_M_AXI_BVALID;
end else begin : g_b_one_lane
    assign w_b_x_rdy                  = '0;
    assign O_AOU_TX_M_AXI_B_X_MESSAGE = '0;
    assign O_AOU_TX_M_AXI_B_X_VALID   = 1'b0;
end

//-------------------------------------------------------------------------
//  R channel
//--------------------------------------------------------------------
// RPs whose head ReadData goes in an extra lane of the entry pushed this cycle
// (TX_R_LANES > 1); they pop with the granted RP.
logic [RP_CNT-1:0]  w_r_x_rdy;

generate
    for (i = 0; i < RP_CNT ; i ++) begin : g_r_rp_fifo
        AOU_SYNC_FIFO_REG
        #(
            .FIFO_WIDTH                     (AXI_ID_WD +2 +  1024 + 2 + 16 + 1),
            .FIFO_DEPTH                     (AXI_R_FIFO_DEPTH)        
        )
        u_axi_slave_r_rp0_fifo(
            .I_CLK                          (I_CLK),
            .I_RESETN                       (I_RESETN),

            .I_SVALID                       (I_AOU_TX_S_AXI_RVALID[i]),
            .I_SDATA                        ({I_AOU_TX_S_AXI_RID[i], I_AOU_TX_S_AXI_RDLEN[i], I_AOU_TX_S_AXI_RDATA[i], I_AOU_TX_S_AXI_RRESP[i], I_AOU_TX_S_AXI_RUSER[i], I_AOU_TX_S_AXI_RLAST[i]}),
            .O_SREADY                       (O_AOU_TX_S_AXI_RREADY[i]),

            .I_MREADY                       ((w_aou_tx_s_axi_rready[i] || w_r_x_rdy[i]) && w_aou_tx_r_credit_valid[i]),
            .O_MDATA                        ({w_aou_tx_s_axi_rid[i], w_aou_tx_s_axi_rdlen[i], w_aou_tx_s_axi_rdata[i], w_aou_tx_s_axi_rresp[i], w_aou_tx_s_axi_ruser[i], w_aou_tx_s_axi_rlast[i]}),
            .O_MVALID                       (w_aou_tx_s_axi_rvalid[i]),

            .O_EMPTY_CNT                    (),
            .O_FULL_CNT                     ()
        );
    end
endgenerate


logic [RP_CNT-1:0]  w_granted_r_rp;

AOU_TX_ARBITER 
#(
    .RP_CNT (RP_CNT)
) u_aou_r_rp_arbiter (
    .I_CLK                          ( I_CLK  ),
    .I_RESETN                       ( I_RESETN  ),

    .I_REQ                          ( w_aou_tx_r_req ),
    .I_ARB_EN                       (|(w_aou_tx_r_req & w_aou_tx_s_axi_rready)),
    
    .O_GRANTED_AGENT                ( w_granted_r_rp )
);

always_comb begin
    w_aou_tx_fifo_m_axi_r_rp    = 2'b00;
    w_aou_tx_fifo_s_axi_rid     = 'd0; 
    w_aou_tx_fifo_s_axi_rdlen   = 'd0; 
    w_aou_tx_fifo_s_axi_rdata   = 'd0; 
    w_aou_tx_fifo_s_axi_rresp   = 'd0; 
    w_aou_tx_fifo_s_axi_ruser   = 'd0; 
    w_aou_tx_fifo_s_axi_rlast   = 'd0; 
    w_aou_tx_fifo_s_axi_rvalid  = 'd0; 
    w_aou_tx_s_axi_rready   = 'b0;

    for (int unsigned i = 0; i < RP_CNT ; i ++) begin
        if (w_granted_r_rp[i] == 1'b1) begin
            w_aou_tx_fifo_m_axi_r_rp    = I_RP_DEST_RP[i];
            w_aou_tx_fifo_s_axi_rid     = w_aou_tx_s_axi_rid[i];
            w_aou_tx_fifo_s_axi_rdlen   = w_aou_tx_s_axi_rdlen[i];
            w_aou_tx_fifo_s_axi_rdata   = w_aou_tx_s_axi_rdata[i];
            w_aou_tx_fifo_s_axi_rresp   = w_aou_tx_s_axi_rresp[i];
            w_aou_tx_fifo_s_axi_ruser   = w_aou_tx_s_axi_ruser[i];
            w_aou_tx_fifo_s_axi_rlast   = w_aou_tx_s_axi_rlast[i];
            w_aou_tx_fifo_s_axi_rvalid  = w_aou_tx_r_req[i];
            w_aou_tx_s_axi_rready[i]   = w_aou_tx_fifo_s_axi_rready;
        end
    end
end

// Problem RTL ==========================================
//assign w_readdata256b_message_byteswap   = {MSG_RD_DATA, w_aou_tx_fifo_m_axi_r_rp, 2'b00, 4'b0, w_aou_readdata_prof, w_aou_tx_fifo_s_axi_rid, w_aou_tx_fifo_s_axi_rresp, w_aou_tx_fifo_s_axi_rlast, 3'b0, w_aou_tx_fifo_s_axi_rdata[255:0], 24'b0};
//assign w_readdata512b_message_byteswap   = {MSG_RD_DATA, w_aou_tx_fifo_m_axi_r_rp, 2'b01, 4'b0, w_aou_readdata_prof, w_aou_tx_fifo_s_axi_rid, w_aou_tx_fifo_s_axi_rresp, w_aou_tx_fifo_s_axi_rlast, 3'b0, w_aou_tx_fifo_s_axi_rdata[511:0], 8'b0};
//assign w_readdata1024b_message_byteswap  = {MSG_RD_DATA, w_aou_tx_fifo_m_axi_r_rp, 2'b10, 4'b0, w_aou_readdata_prof, w_aou_tx_fifo_s_axi_rid, w_aou_tx_fifo_s_axi_rresp, w_aou_tx_fifo_s_axi_rlast, 3'b0, w_aou_tx_fifo_s_axi_rdata, 16'b0};

//assign w_readdata256b_message = {<<8{w_readdata256b_message_byteswap}};
//assign w_readdata512b_message = {<<8{w_readdata512b_message_byteswap}};
//assign w_readdata1024b_message = {<<8{w_readdata1024b_message_byteswap}};

//logic [40*R1024b_G-1:0        ]  w_readdata_message_sel;

//always_comb begin
//    case (w_aou_tx_fifo_s_axi_rdlen)
//        2'b00: w_readdata_message_sel = {{(R1024b_G-R256b_G){40'b0}}, w_readdata256b_message};
//        2'b01: w_readdata_message_sel = {{(R1024b_G-R512b_G){40'b0}}, w_readdata512b_message};
//        2'b10: w_readdata_message_sel = {w_readdata1024b_message};
//        default: w_readdata_message_sel = '0;
//    endcase
//end

// Proposal RTL ==========================================
logic [40*R1024b_G-1:0]     w_readdata_message_raw;

logic [(4+2+2+16+AXI_ID_WD+2+1+3)-1:0] w_readdata_message_header;

assign w_readdata_message_header = {MSG_RD_DATA, w_aou_tx_fifo_m_axi_r_rp, w_aou_tx_fifo_s_axi_rdlen, w_aou_readdata_flex, w_aou_tx_fifo_s_axi_rid, w_aou_tx_fifo_s_axi_rresp, w_aou_tx_fifo_s_axi_rlast, 3'b0};

always_comb begin
    w_readdata_message_raw = '0;
    case (w_aou_tx_fifo_s_axi_rdlen) 
        2'b00: w_readdata_message_raw[40*R1024b_G-1 -: 40*R256b_G]  = {w_readdata_message_header, w_aou_tx_fifo_s_axi_rdata[255:0], 24'b0};
        2'b01: w_readdata_message_raw[40*R1024b_G-1 -: 40*R512b_G]  = {w_readdata_message_header, w_aou_tx_fifo_s_axi_rdata[511:0], 8'b0};
        2'b10: w_readdata_message_raw[40*R1024b_G-1:0]              = {w_readdata_message_header, w_aou_tx_fifo_s_axi_rdata, 16'b0};
        default: w_readdata_message_raw = '0;
    endcase
end

logic [40*R1024b_G-1:0]     w_readdata_message_sel;
assign w_readdata_message_sel = {<<8{w_readdata_message_raw}};

if (TX_BUF_ROOM_SIDES != 0) begin : g_r_reg
    AOU_FWD_RS
    #(
        .DATA_WIDTH                     (2 + 40*R1024b_G)
    )
    u_axi_master_r_reg(
        .I_CLK                          (I_CLK),
        .I_RESETN                       (I_RESETN),

        .I_SVALID                       (w_aou_tx_fifo_s_axi_rvalid),
        .I_SDATA                        ({w_aou_tx_fifo_s_axi_rdlen, w_readdata_message_sel}),
        .O_SREADY                       (w_aou_tx_fifo_s_axi_rready),

        .I_MREADY                       (I_AOU_TX_M_AXI_RREADY),
        .O_MDATA                        ({O_AOU_TX_M_AXI_RDLEN, O_AOU_TX_M_AXI_R_MESSAGE}),
        .O_MVALID                       (O_AOU_TX_M_AXI_RVALID)
    );
end else begin : g_r_fifo
    AOU_SYNC_FIFO_REG
    #(
        .FIFO_WIDTH                     (2 + 40*R1024b_G),
        .FIFO_DEPTH                     (AXI_R_FIFO_DEPTH)        
    )
    u_axi_master_r_fifo(
        .I_CLK                          (I_CLK),
        .I_RESETN                       (I_RESETN),

        .I_SVALID                       (w_aou_tx_fifo_s_axi_rvalid),
        .I_SDATA                        ({w_aou_tx_fifo_s_axi_rdlen, w_readdata_message_sel}),
        .O_SREADY                       (w_aou_tx_fifo_s_axi_rready),

        .I_MREADY                       (I_AOU_TX_M_AXI_RREADY),
        .O_MDATA                        ({O_AOU_TX_M_AXI_RDLEN, O_AOU_TX_M_AXI_R_MESSAGE}),
        .O_MVALID                       (O_AOU_TX_M_AXI_RVALID),

        .O_EMPTY_CNT                    (),
        .O_FULL_CNT                     ()
    );
end

// ReadData message of the head of an RP's R FIFO, as above.
function automatic logic [40*R1024b_G-1:0] f_rdata_message(input logic [1:0] dest, input logic [1:0] rdlen,
                                                           input logic [15:0] flex, input logic [AXI_ID_WD-1:0] rid,
                                                           input logic [1:0] rresp, input logic rlast,
                                                           input logic [1023:0] rdata);
    logic [40*R1024b_G-1:0] raw;
    logic [(4+2+2+16+AXI_ID_WD+2+1+3)-1:0] header;
    header = {MSG_RD_DATA, dest, rdlen, flex, rid, rresp, rlast, 3'b0};
    raw    = '0;
    case (rdlen)
        2'b00:   raw[40*R1024b_G-1 -: 40*R256b_G] = {header, rdata[255:0], 24'b0};
        2'b01:   raw[40*R1024b_G-1 -: 40*R512b_G] = {header, rdata[511:0], 8'b0};
        2'b10:   raw[40*R1024b_G-1:0]             = {header, rdata, 16'b0};
        default: raw = '0;
    endcase
    return {<<8{raw}};
endfunction

// Extra R lanes (TX_R_LANES > 1). While the TX core asks for more (I_AOU_TX_LANE_OK),
// the entry pushed for the granted RP also carries the heads of the next RPs in
// round-robin order after it that can send, one lane each, every one with a
// destination RP not yet in the entry (the TX credit counters take one message per
// destination RP and cycle). The arbiter itself still advances by the granted RP
// only, so over a few entries every requesting RP gets the same share of lanes. An
// RP gives at most one message per entry and entries leave in order, so the ReadData
// of an RP keep their order.
//
// A lane joins only while the entry's ReadData, its own included, stay within R_LANE_MAX
// granules (the room for the lanes, above); with TX_BUF_ROOM_SIDES there is no limit.
//
// Together these rules are one walk over the other RPs in round-robin order after the
// granted one, each joining if it can send, a lane is free, it fits and its destination
// is new, while the TX core asks for more. An RP passed over never becomes able to join
// later (the entry only fills up), so the walk fills the lanes as filling them one at a
// time would, each with the first RP that can join after the previous lane's RP. The
// hardware does not walk: for each RP that may be granted and each set of the other RPs,
// one term says whether the walk ends with exactly that set, from conditions that are all
// known at once. The granted RP selects its term, and the set fixes which RP takes which
// lane. So the logic depth does not grow with the number of lanes.

function automatic int unsigned r_granules(input logic [1:0] rdlen);
    case (rdlen)
        2'b00:   return R256b_G;
        2'b01:   return R512b_G;
        default: return R1024b_G;
    endcase
endfunction

// Whether the ReadData of the RPs in set s (one bit per RP) fit within R_LANE_MAX, for each
// value l of the RPs' lengths (two bits per RP, RP 0 lowest).
function automatic logic [2**(2*RP_CNT)-1:0] r_fit_row(input int unsigned s);
    logic [2**(2*RP_CNT)-1:0] row;
    int unsigned              sum;
    for (int unsigned l = 0; l < 2**(2*RP_CNT); l++) begin
        sum = 0;
        for (int unsigned rp = 0; rp < RP_CNT; rp++) if (s[rp]) sum = sum + r_granules(2'(l >> (2 * rp)));
        row[l] = (sum <= R_LANE_MAX);
    end
    return row;
endfunction

// The lengths' bits of the RPs in set s.
function automatic logic [2*RP_CNT-1:0] r_len_mask(input int unsigned s);
    logic [2*RP_CNT-1:0] m;
    for (int unsigned rp = 0; rp < RP_CNT; rp++) m[2*rp +: 2] = s[rp] ? 2'b11 : 2'b00;
    return m;
endfunction

// The place in w_fits (below) of the fit result of each set s of two or more RPs: the sets
// in increasing order. Sets of fewer RPs have no fit result, as no term asks about one
// (their entry, 0, is not used).
typedef int unsigned r_fit_index_t [2**RP_CNT];
function automatic r_fit_index_t r_fit_index();
    r_fit_index_t m;
    int unsigned  n;
    n = 0;
    for (int unsigned s = 0; s < 2**RP_CNT; s++) begin
        m[s] = 0;
        if ($countones(s) > 1) begin
            m[s] = n;
            n    = n + 1;
        end
    end
    return m;
endfunction

// The terms [g*2**(RP_CNT-1) + c] that put RP rp in extra lane k (k = XRL: in any extra lane):
// RP g is granted and set c of the other RPs joins it (bit d-1: the d-th RP after g in
// round-robin order), and RP rp is the (k+1)-th member of c in that order (k = XRL: one of
// its first XRL members).
function automatic logic [RP_CNT*2**(RP_CNT-1)-1:0] r_lane_terms(input int unsigned k, input int unsigned rp);
    logic [RP_CNT*2**(RP_CNT-1)-1:0] m;
    int unsigned                     n;
    m = '0;
    for (int unsigned g = 0; g < RP_CNT; g++) begin
        for (int unsigned c = 0; c < 2**(RP_CNT-1); c++) begin
            n = 0;
            for (int unsigned d = 1; d < RP_CNT; d++) begin
                if (c[d - 1]) begin
                    if (((g + d) % RP_CNT == rp) && ((k == XRL) ? (n < XRL) : (n == k))) m[g*2**(RP_CNT-1) + c] = 1'b1;
                    n = n + 1;
                end
            end
        end
    end
    return m;
endfunction

if (TX_R_LANES > 1) begin : g_r_lanes
    localparam int unsigned NC = 2**(RP_CNT-1);     // sets of the RPs other than the granted one
    localparam int unsigned NF = 2**RP_CNT - RP_CNT - 1;    // sets of two or more RPs
    localparam r_fit_index_t FIT_INDEX = r_fit_index();

    logic [XRL-1:0][RP_CNT-1:0]          w_grant;
    logic [XRL-1:0][40*R1024b_G-1:0]     w_msg;
    logic [XRL-1:0][1:0]                 w_rdlen;
    logic [XRL-1:0]                      w_valid;
    logic [XRL-1:0]                      w_x_valid;

    logic [RP_CNT-1:0][RP_CNT-1:0]       w_same_dest;   // [i][j]: RPs i and j have the same destination RP
    logic [NF-1:0]                       w_fits;        // [FIT_INDEX[s]]: the ReadData of the RPs in set s fit together
    logic [RP_CNT*NC-1:0]                w_hit;         // [g*NC + c]: RP g is granted and set c joins it

    // A fit result only for the sets of two or more RPs: each term asks whether the granted
    // RP, the RPs that joined it and one more RP fit together.
    for (genvar s = 0; s < 2**RP_CNT; s++) begin : g_fit
        if ($countones(s) > 1) begin : g_set
            if (TX_BUF_ROOM_SIDES != 0) begin : g_any
                assign w_fits[FIT_INDEX[s]] = 1'b1;
            end else begin : g_lookup
                localparam logic [2**(2*RP_CNT)-1:0] ROW = r_fit_row(s);
                // A lookup in ROW by the lengths of the RPs in s, as a tree of two-way choices.
                always_comb begin
                    logic [2**(2*RP_CNT)-1:0] row;
                    logic [2*RP_CNT-1:0]      l;
                    for (int unsigned i = 0; i < RP_CNT; i++) l[2*i +: 2] = w_aou_tx_s_axi_rdlen[i];
                    l   = l & r_len_mask(s);
                    row = ROW;
                    for (int b = 2*RP_CNT - 1; b >= 0; b--) if (l[b]) row = row >> (2**b);
                    w_fits[FIT_INDEX[s]] = row[0];
                end
            end
        end
    end

    always_comb begin
        for (int unsigned i = 0; i < RP_CNT; i++)
            for (int unsigned j = 0; j < RP_CNT; j++) w_same_dest[i][j] = (I_RP_DEST_RP[i] == I_RP_DEST_RP[j]);
    end

    always_comb begin
        for (int unsigned g = 0; g < RP_CNT; g++) begin
            for (int unsigned c = 0; c < NC; c++) begin
                logic [RP_CNT-1:0] in_entry;
                logic [RP_CNT-1:1] step_ok;
                logic              ok;
                int unsigned       p, n;
                in_entry = RP_CNT'(1) << g;
                n        = 0;
                for (int unsigned d = 1; d < RP_CNT; d++) begin
                    p  = (g + d) % RP_CNT;
                    ok = &{w_aou_tx_r_req[p], I_AOU_TX_LANE_OK, (n < XRL),
                           w_fits[FIT_INDEX[in_entry | (RP_CNT'(1) << p)]], ~|(in_entry & w_same_dest[p])};
                    if (c[d - 1]) begin
                        step_ok[d]  = ok;
                        in_entry[p] = 1'b1;
                        n           = n + 1;
                    end else begin
                        step_ok[d]  = ~ok;
                    end
                end
                w_hit[g*NC + c] = w_granted_r_rp[g] & (w_aou_tx_r_req[g] & (&step_ok));
            end
        end
    end

    for (genvar i = 0; i < RP_CNT; i++) begin : g_rp
        for (genvar k = 0; k < XRL; k++) begin : g_lane
            localparam logic [RP_CNT*NC-1:0] TERMS = r_lane_terms(k, i);
            assign w_grant[k][i] = |(w_hit & TERMS);
        end
        localparam logic [RP_CNT*NC-1:0] ANY_TERMS = r_lane_terms(XRL, i);
        assign w_r_x_rdy[i] = (|(w_hit & ANY_TERMS)) & w_aou_tx_fifo_s_axi_rready;
    end

    always_comb begin
        for (int unsigned k = 0; k < XRL; k++) begin
            w_valid[k] = |w_grant[k];
            w_rdlen[k] = '0;
            w_msg[k]   = '0;
            for (int unsigned i = 0; i < RP_CNT; i++) begin
                if (w_grant[k][i]) begin
                    w_rdlen[k] = w_aou_tx_s_axi_rdlen[i];
                    w_msg[k]   = f_rdata_message(I_RP_DEST_RP[i], w_aou_tx_s_axi_rdlen[i], w_aou_tx_s_axi_ruser[i],
                                                 w_aou_tx_s_axi_rid[i], w_aou_tx_s_axi_rresp[i],
                                                 w_aou_tx_s_axi_rlast[i], w_aou_tx_s_axi_rdata[i]);
                end
            end
        end
    end

    // One entry per entry of the lane-0 stage above, pushed and popped with it.
    if (TX_BUF_ROOM_SIDES != 0) begin : g_reg
        AOU_FWD_RS
        #(
            .DATA_WIDTH                     (XRL * (1 + 2 + 40*R1024b_G))
        )
        u_axi_master_r_x_reg(
            .I_CLK                          (I_CLK),
            .I_RESETN                       (I_RESETN),

            .I_SVALID                       (w_aou_tx_fifo_s_axi_rvalid),
            .I_SDATA                        ({w_valid, w_rdlen, w_msg}),
            .O_SREADY                       (),

            .I_MREADY                       (I_AOU_TX_M_AXI_RREADY),
            .O_MDATA                        ({w_x_valid, O_AOU_TX_M_AXI_R_X_RDLEN, O_AOU_TX_M_AXI_R_X_MESSAGE}),
            .O_MVALID                       ()
        );

`ifdef ASSERTION_ON
// synopsys translate_off
        // This register is pushed without a ready of its own, so it has to hold an entry
        // exactly when the lane-0 register does.
        tx_r_x_stage_in_step_assertion:
            assert
                property (
                    @(posedge I_CLK) disable iff (!I_RESETN)
                    u_axi_master_r_x_reg.O_MVALID == O_AOU_TX_M_AXI_RVALID
                )
                else begin
                    $error("\n[%t] AOU_TX_AXI_BUFFER: the register of the extra ReadData lanes and the lane-0 register do not hold an entry together", $time);
                    $finish;
                end
// synopsys translate_on
`endif
    end else begin : g_fifo
        AOU_SYNC_FIFO_REG
        #(
            .FIFO_WIDTH                     (XRL * (1 + 2 + 40*R1024b_G)),
            .FIFO_DEPTH                     (AXI_R_FIFO_DEPTH)
        )
        u_axi_master_r_x_fifo(
            .I_CLK                          (I_CLK),
            .I_RESETN                       (I_RESETN),

            .I_SVALID                       (w_aou_tx_fifo_s_axi_rvalid),
            .I_SDATA                        ({w_valid, w_rdlen, w_msg}),
            .O_SREADY                       (),

            .I_MREADY                       (I_AOU_TX_M_AXI_RREADY),
            .O_MDATA                        ({w_x_valid, O_AOU_TX_M_AXI_R_X_RDLEN, O_AOU_TX_M_AXI_R_X_MESSAGE}),
            .O_MVALID                       (),

            .O_EMPTY_CNT                    (),
            .O_FULL_CNT                     ()
        );
    end

    assign O_AOU_TX_M_AXI_R_X_VALID = w_x_valid & {XRL{O_AOU_TX_M_AXI_RVALID}};
end else begin : g_r_one_lane
    assign w_r_x_rdy                   = '0;
    assign O_AOU_TX_M_AXI_R_X_RDLEN    = '0;
    assign O_AOU_TX_M_AXI_R_X_MESSAGE  = '0;
    assign O_AOU_TX_M_AXI_R_X_VALID    = '0;
end


//-------------------------------------------------------------------------
//  Credit control (TX packing)
//-------------------------------------------------------------------------
logic [5:0]  w_rdata_granule_size   [RP_CNT];
logic [5:0]  w_wdata_granule_size   [RP_CNT];

always_comb begin
    for (int unsigned i = 0 ; i < RP_CNT ; i ++) begin
        case (w_aou_tx_m_axi_wdlen[i])
            2'b00: w_wdata_granule_size[i] = w_aou_tx_m_axi_wstrb_full[i] ? WF256b_G  : W256b_G;
            2'b01: w_wdata_granule_size[i] = w_aou_tx_m_axi_wstrb_full[i] ? WF512b_G  : W512b_G;
            2'b10: w_wdata_granule_size[i] = w_aou_tx_m_axi_wstrb_full[i] ? WF1024b_G : W1024b_G;
            default: w_wdata_granule_size[i] = 0;
        endcase
    end
end

always_comb begin
    for (int unsigned i = 0 ; i < RP_CNT ; i ++) begin
        case (w_aou_tx_s_axi_rdlen[i])
            2'b00: w_rdata_granule_size[i] = R256b_G;
            2'b01: w_rdata_granule_size[i] = R512b_G;
            2'b10: w_rdata_granule_size[i] = R1024b_G;
            default: w_rdata_granule_size[i] = 0;
        endcase
    end
end

always_comb begin
    for (int unsigned i = 0 ; i < RP_CNT ; i ++) begin
        w_aou_tx_aw_credit_valid[i] = (I_AOU_TX_WREQCRED[i]  >= AW_G);
        w_aou_tx_w_credit_valid[i]  = (I_AOU_TX_WDATACRED[i]  >= {6'b0, w_wdata_granule_size[i]});
        w_aou_tx_b_credit_valid[i]  = (I_AOU_TX_WRESPCRED[i] >= B_G);
        w_aou_tx_ar_credit_valid[i] = (I_AOU_TX_RREQCRED[i] >= AR_G);
        w_aou_tx_r_credit_valid[i]  = (I_AOU_TX_RDATACRED[i] >= {6'b0, w_rdata_granule_size[i]});
    end
end

always_comb begin
    for (int unsigned i = 0; i < RP_CNT ; i ++ ) begin
        O_AOU_TX_WREQVALID     [i] = w_aou_tx_aw_valid[i] && (w_aou_tx_m_axi_awready[i] || w_aw_x_rdy[i]);
        O_AOU_TX_RREQVALID     [i] = w_aou_tx_m_axi_arvalid[i] && (w_aou_tx_m_axi_arready[i] || w_ar_x_rdy[i]) && w_aou_tx_ar_credit_valid [i];
        O_AOU_TX_WDATAVALID    [i] = w_aou_tx_m_axi_wvalid [i] && w_aou_tx_m_axi_wready [i] && w_aou_tx_w_credit_valid  [i];
        O_AOU_TX_WDATA_DLENGTH [i] = w_aou_tx_m_axi_wdlen[i];
        O_AOU_TX_WFDATA        [i] = w_aou_tx_m_axi_wstrb_full[i];
        O_AOU_TX_RDATAVALID    [i] = w_aou_tx_s_axi_rvalid [i] && (w_aou_tx_s_axi_rready [i] || w_r_x_rdy[i]) && w_aou_tx_r_credit_valid  [i];
        O_AOU_TX_RDATA_DLENGTH [i] = w_aou_tx_s_axi_rdlen[i];
        O_AOU_TX_WRESPVALID    [i] = w_aou_tx_s_axi_bvalid [i] && (w_aou_tx_s_axi_bready [i] || w_b_x_rdy[i]) && w_aou_tx_b_credit_valid  [i];

    end
end


// FLEX = USER[15:0] of the AXI transfer the message carries, passed unmodified
// (AoU v0.8 §5.2, §11.1 Basic Profile). No merging happens on this side of the link:
// one AW, AR or W transfer becomes one message, so each takes the USER of its own
// transfer. The B and R USER values arrive already merged by the width converter
// (USER of the transaction's first beat where several local transfers became one).
assign  w_aou_writereq_flex  = w_aou_tx_fifo_m_axi_awuser_tmp;
assign  w_aou_readreq_flex   = w_aou_tx_fifo_m_axi_aruser;
assign  w_aou_writedata_flex = w_aou_tx_fifo_m_axi_wuser;
assign  w_aou_readdata_flex  = w_aou_tx_fifo_s_axi_ruser;
assign  w_aou_writeresp_flex = w_aou_tx_m_axi_buser;
endmodule
