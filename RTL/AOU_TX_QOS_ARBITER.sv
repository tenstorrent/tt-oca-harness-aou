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
//  Module     : AOU_TX_QOS_ARBITER
//  Version    : 1.00
//  Date       : 26-02-26
//  Author     : Soyoung Min, Jaeyun Lee, Hojun Lee, Kwanho Kim
//
// *****************************************************************************

/*
Module : QoS Arbiter
Description :
Arbitration Scheme
00 : RoundRobin / 01 : Port QoS field / 10 : Current QoS 
*/

`timescale 1ns/1ps

module AOU_TX_QOS_ARBITER #(
    parameter   RP_CNT        = 4 
)(
    input                       I_CLK,
    input                       I_RESETN,

    input   [1:0]               I_ARB_MODE,
    input   [RP_CNT-1:0][1:0]   I_QOS,
    input   [RP_CNT-1:0]        I_REQ,
    input                       I_ARB_EN,
    // RP whose request went beside the granted one this cycle (a second lane of the
    // TX core), else 0. The next grant then starts after it, as if it had been granted.
    input   [RP_CNT-1:0]        I_LANE_GRANT,
    
    output  [RP_CNT-1:0]        O_GRANTED_AGENT
);

logic   [RP_CNT-1:0]    w_grant_last;


logic   [RP_CNT-1:0]    r_grant;
logic   [RP_CNT-1:0]    w_grant_next;

logic   [RP_CNT-1:0]    r_prev_req;
logic                   r_keep_prev_req;
logic                   w_any_request;

logic                               w_qos_mode;
// The RP the round-robin order starts after: the last grant. r_grant is one-hot from reset and
// loads only when the parent takes a granted request, so it stays one-hot and "no last grant"
// (then RP0) does not occur.
logic   [RP_CNT-1:0]                w_last;
logic   [RP_CNT-1:0][1:0]           w_level;        // a request of a higher level goes first
logic   [RP_CNT-1:0]                w_can_win;
// [i][j] = 1: j comes before i in round-robin order
logic   [RP_CNT-1:0][RP_CNT-1:0]    w_rr_before;
// [i][j] = 1: a request of j goes before one of i
logic   [RP_CNT-1:0][RP_CNT-1:0]    w_before;

// The priority of every pair of RPs is formed without I_REQ, which waits for the credit
// check, so the grant is one AND-OR after I_REQ.
assign w_qos_mode = I_ARB_MODE inside {2'b01, 2'b10};
assign w_last     = (|r_grant) ? r_grant : RP_CNT'(1);

always_comb begin
    for (int unsigned i = 0; i < RP_CNT; i++) begin
        // Level: the QoS in the QoS modes. In the round-robin modes the RPs that requested
        // when the grant was first held back go before the others while it is held. I_REQ is
        // gated by credit, which can be withdrawn without a send (credit clear on disable);
        // such an RP no longer requests, so it holds no other RP back.
        w_level[i]   = w_qos_mode ? I_QOS[i] : {1'b0, r_keep_prev_req & r_prev_req[i]};
        // In the QoS modes an RP with QoS 0 is never granted. Without a last grant,
        // which does not occur, the round-robin modes grant nothing.
        w_can_win[i] = w_qos_mode ? (|I_QOS[i]) : (|r_grant);
    end
end

always_comb begin
    w_rr_before = '0;
    for (int unsigned i = 0; i < RP_CNT; i++) begin
        for (int unsigned j = 0; j < RP_CNT; j++) begin
            for (int unsigned g = 0; g < RP_CNT; g++) begin
                // Places of j and i in the order that starts after g and ends with g.
                if (((j + RP_CNT - 1 - g) % RP_CNT) < ((i + RP_CNT - 1 - g) % RP_CNT)) begin
                    w_rr_before[i][j] = w_rr_before[i][j] | w_last[g];
                end
            end
            w_before[i][j] = (j != i) & ((w_level[j] > w_level[i])
                                      | ((w_level[j] == w_level[i]) & w_rr_before[i][j]));
        end
    end
end

// Without a request the round-robin modes show the last grant, the QoS modes none.
always_comb begin
    for (int unsigned i = 0; i < RP_CNT; i++) begin
        w_grant_next[i] = (I_REQ[i] & w_can_win[i] & ~|(I_REQ & w_before[i]))
                        | (~w_any_request & ~w_qos_mode & r_grant[i]);
    end
end

generate
    if (RP_CNT > 1) begin
        always @(posedge I_CLK or negedge I_RESETN) begin
            if (~I_RESETN) begin
                r_grant <= RP_CNT'(1) << (RP_CNT-1);
            end else if (w_any_request & I_ARB_EN) begin
                r_grant <= w_grant_last;
            end
        end
    end else begin
        assign r_grant = 1'b1;
    end
endgenerate

assign w_any_request = |I_REQ;
assign w_grant_last  = (|I_LANE_GRANT) ? I_LANE_GRANT : w_grant_next;

always @(posedge I_CLK or negedge I_RESETN) begin
    if (~I_RESETN) begin
        r_prev_req <= 'd0;
    end else if (~r_keep_prev_req & ~I_ARB_EN) begin
        r_prev_req <= I_REQ;
    end
end

always @(posedge I_CLK or negedge I_RESETN) begin
    if (~I_RESETN) begin
        r_keep_prev_req <= 1'b0;
    end else if (w_any_request & ~I_ARB_EN) begin
        r_keep_prev_req <= 1'b1;
    end else if(I_ARB_EN) begin 
        r_keep_prev_req <= 1'b0;
    end
end

assign O_GRANTED_AGENT = w_grant_next;

endmodule
