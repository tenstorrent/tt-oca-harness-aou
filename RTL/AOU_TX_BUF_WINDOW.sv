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
//  Module     : AOU_TX_BUF_WINDOW
//
//  The rotation of one writer into the TX flit buffer of AOU_TX_CORE.
//
//  A writer places at most WIN granules per cycle in consecutive buffer
//  slots, and WIN is a power of two. The granule for buffer slot n is then
//  granule (n - start) modulo WIN of the writer's window, whichever slot the
//  writer starts at. So the window is rotated within its own WIN slots, one
//  mux stage per bit of log2(WIN), and buffer slot n reads slot n modulo WIN
//  of the result. No stage is as wide as the buffer. The buffer may have any
//  number of slots: the writer's slots never wrap past the last one. O_SLOT
//  is what each buffer slot would take; which slots the writer really writes
//  is decided by the caller.
//
// *****************************************************************************

`timescale 1ns/1ps

module AOU_TX_BUF_WINDOW
#(
    parameter  int WIN   = 32,              // window slots: a power of two, 2 or more
    parameter  int SLOTS = 128,             // buffer slots
    localparam int ROT_W = $clog2(WIN)
)
(
    input  logic [WIN-1:0][40:0]    I_WINDOW,   // per window slot: {MsgStart, granule}
    input  logic [ROT_W-1:0]        I_ROT,      // slot (modulo WIN) that window slot 0 goes to
    output logic [SLOTS-1:0][40:0]  O_SLOT      // slot n: window slot (n - I_ROT) modulo WIN
);

logic [WIN-1:0][40:0] w_stage [ROT_W+1];

always_comb begin
    w_stage[0] = I_WINDOW;
    for (int unsigned b = 0; b < ROT_W; b++) begin
        for (int unsigned n = 0; n < WIN; n++) begin
            w_stage[b+1][n] = I_ROT[b] ? w_stage[b][(n + WIN - (1 << b)) % WIN] : w_stage[b][n];
        end
    end
    for (int unsigned n = 0; n < SLOTS; n++) begin
        O_SLOT[n] = w_stage[ROT_W][n % WIN];
    end
end

endmodule
