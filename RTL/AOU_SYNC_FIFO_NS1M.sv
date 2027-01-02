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
//  Module     : AOU_SYNC_FIFO_NS1M
//  Version    : 1.00
//  Date       : 26-02-26
//  Author     : Soyoung Min, Jaeyun Lee, Hojun Lee, Kwanho Kim
//
// *****************************************************************************

`timescale 1ns/1ps

module AOU_SYNC_FIFO_NS1M
#(
    parameter   FIFO_WIDTH = 32,          // data width
    parameter   FIFO_DEPTH      = 8,           // depth
    parameter   ICH_CNT         = 4,           // input channel count
    parameter   ALWAYS_READY = 0,

    localparam  ICH_CNT_WD = $clog2(ICH_CNT+1),
    localparam  AW         = $clog2(FIFO_DEPTH),
    localparam  CNT_WD     = $clog2(FIFO_DEPTH+1)
)
(
    input                                   I_CLK,
    input                                   I_RESETN,

    input    [ICH_CNT -1:0]                 I_SVALID,
    input    [ICH_CNT -1:0][FIFO_WIDTH-1:0] I_SDATA,
    output                                  O_SREADY,

    input                                   I_MREADY,
    output   [FIFO_WIDTH-1:0]               O_MDATA,
    output                                  O_MVALID,

    output   [CNT_WD-1:0]                   O_S_EMPTY_CNT,
    output   [CNT_WD-1:0]                   O_M_DATA_CNT

);

logic [FIFO_DEPTH-1:0][FIFO_WIDTH-1:0]  r_fifo;
logic [AW-1:0]                          r_rd_ptr, r_wr_ptr;
logic                                   r_ex_rd_ptr, r_ex_wr_ptr ;

logic [CNT_WD-1:0]                      r_data_cnt;

logic [ICH_CNT_WD -1:0]                 w_write_req_cnt;

//-------------------------------------------------------------
// The valid lanes are written to consecutive entries from the write pointer, in lane order.
// w_upto[i] is the number of valid lanes up to and including lane i, by parallel prefix: step s
// joins each block of s lanes to the total of the block below it.
logic [ICH_CNT-1:0][ICH_CNT_WD-1:0]     w_upto;
logic [ICH_CNT-1:0][ICH_CNT_WD-1:0]     w_before;       // valid lanes before lane i

always_comb begin
    for (int i = 0; i < ICH_CNT; i++)
        w_upto[i] = ICH_CNT_WD'(I_SVALID[i]);
    for (int s = 1; s < ICH_CNT; s = s * 2)
        for (int i = 0; i < ICH_CNT; i++)
            if (((i / s) % 2) == 1)
                w_upto[i] = w_upto[i] + w_upto[(i / s) * s - 1];

    w_before[0] = '0;
    for (int i = 1; i < ICH_CNT; i++)
        w_before[i] = w_upto[i-1];
    w_write_req_cnt = w_upto[ICH_CNT-1];
end

// w_ent_dist[j] is how far entry j is after the write pointer, around the end of the FIFO. It
// comes from the pointer alone. When ready, lane i writes entry j if w_before[i] equals it, so
// the lanes go through no pointer adder. Valid lanes have different w_before, so at most one
// matches an entry. No more lanes may be valid than the FIFO has entries: with ALWAYS_READY = 1
// the pusher must ensure that (in the RX path the credit does), otherwise O_SREADY does. If it
// is broken, the lanes after the first FIFO_DEPTH valid ones are not written.
localparam  CMP_WD = (AW > ICH_CNT_WD) ? AW : ICH_CNT_WD;

logic [FIFO_DEPTH-1:0][AW-1:0]                      w_ent_dist;

// Entries BANK_N apart share one write mux, which serves the first BANK_N valid lanes of a push.
// BANK_N is the smallest divisor of FIFO_DEPTH that leaves at most a quarter of the lanes over.
// Lanes after the first BANK_N valid ones (only lanes BANK_N and up can be) go through a small mux
// per position. If there is no such divisor, each entry has its own mux.
function automatic int f_bank_n();
    for (int n = 1; n < FIFO_DEPTH; n++)
        if ((n + ICH_CNT / 4 >= ICH_CNT) && (FIFO_DEPTH % n == 0)) return n;
    return FIFO_DEPTH;
endfunction
localparam  int BANK_N = f_bank_n();
localparam  int BANK_E = FIFO_DEPTH / BANK_N;       // entries per bank
localparam  int OVER_N = (ICH_CNT > BANK_N) ? ICH_CNT - BANK_N : 0;

always_comb begin
    for (int j = 0; j < FIFO_DEPTH; j++) begin
        w_ent_dist[j] = AW'(j) - r_wr_ptr;
        if (AW'(j) < r_wr_ptr)
            w_ent_dist[j] = w_ent_dist[j] + AW'(FIFO_DEPTH);    // modulo 2**AW
    end
end

// The lane selected by the one-hot sel, merged by an OR tree (step s joins lanes s apart).
function automatic logic [FIFO_WIDTH-1:0] sel_lane(
    input logic [ICH_CNT-1:0]                 sel,
    input logic [ICH_CNT-1:0][FIFO_WIDTH-1:0] data
);
    logic [ICH_CNT-1:0][FIFO_WIDTH-1:0] merge;
    for (int i = 0; i < ICH_CNT; i++)
        merge[i] = {FIFO_WIDTH{sel[i]}} & data[i];
    for (int s = 1; s < ICH_CNT; s = s * 2)
        for (int i = 0; i + s < ICH_CNT; i = i + 2 * s)
            merge[i] = merge[i] | merge[i+s];
    return merge[0];
endfunction

//for write
//
// The write port is expressed as a per-entry mux/enable network so that the
// indexed select of r_fifo never appears with an out-of-range
// address when FIFO_DEPTH is not a power of two. This avoids X don't-care
// injection that would otherwise expand into a large set of LEC "E" key
// points (with the associated runtime / abort cost).
if (BANK_E > 1) begin : gen_shared
    logic [FIFO_DEPTH-1:0]                  w_ent_near;     // within BANK_N of the write pointer
    logic [BANK_N-1:0][AW-1:0]              w_bank_dist;    // distance of the bank's near entry
    logic [BANK_N-1:0][ICH_CNT-1:0]         w_bank_sel;
    logic [BANK_N-1:0][FIFO_WIDTH-1:0]      w_bank_data;

    always_comb begin
        for (int j = 0; j < FIFO_DEPTH; j++)
            w_ent_near[j] = (32'(w_ent_dist[j]) < BANK_N);
        for (int b = 0; b < BANK_N; b++) begin
            w_bank_dist[b] = '0;
            for (int e = 0; e < BANK_E; e++)
                w_bank_dist[b] = w_bank_dist[b] | (w_ent_dist[b + e*BANK_N] & {AW{w_ent_near[b + e*BANK_N]}});
            for (int i = 0; i < ICH_CNT; i++)
                w_bank_sel[b][i] = O_SREADY & I_SVALID[i] & (CMP_WD'(w_before[i]) == CMP_WD'(w_bank_dist[b]));
        end
    end
    for (genvar b = 0; b < BANK_N; b++) begin : gen_bank
        assign w_bank_data[b] = sel_lane(w_bank_sel[b], I_SDATA);
    end

    if (OVER_N > 0) begin : gen_over
        logic [FIFO_DEPTH-1:0]                  w_ent_over;     // a lane after the first BANK_N writes it
        logic [FIFO_DEPTH-1:0][FIFO_WIDTH-1:0]  w_ent_over_data;
        logic [OVER_N-1:0]                  w_over_vld;
        logic [OVER_N-1:0][FIFO_WIDTH-1:0]  w_over_data;
        always_comb begin
            for (int d = 0; d < OVER_N; d++) begin
                w_over_vld[d]  = 1'b0;
                w_over_data[d] = '0;
                for (int i = BANK_N + d; i < ICH_CNT; i++)
                    if (O_SREADY & I_SVALID[i] & (32'(w_before[i]) == BANK_N + d)) begin
                        w_over_vld[d]  = 1'b1;
                        w_over_data[d] = w_over_data[d] | I_SDATA[i];
                    end
            end
            for (int j = 0; j < FIFO_DEPTH; j++) begin
                w_ent_over[j]      = 1'b0;
                w_ent_over_data[j] = '0;
                for (int d = 0; d < OVER_N; d++)
                    if (32'(w_ent_dist[j]) == BANK_N + d) begin
                        w_ent_over[j]      = w_over_vld[d];
                        w_ent_over_data[j] = w_ent_over_data[j] | w_over_data[d];
                    end
            end
        end
        for (genvar j = 0; j < FIFO_DEPTH; j++) begin : gen_entry
            always_ff @ (posedge I_CLK or negedge I_RESETN) begin
                if (~I_RESETN)
                    r_fifo[j] <= '0;
                else if ((w_ent_near[j] & (|w_bank_sel[j % BANK_N])) | w_ent_over[j])
                    r_fifo[j] <= w_ent_near[j] ? w_bank_data[j % BANK_N] : w_ent_over_data[j];
            end
        end
    end else begin : gen_no_over
        for (genvar j = 0; j < FIFO_DEPTH; j++) begin : gen_entry
            always_ff @ (posedge I_CLK or negedge I_RESETN) begin
                if (~I_RESETN)
                    r_fifo[j] <= '0;
                else if (w_ent_near[j] & (|w_bank_sel[j % BANK_N]))
                    r_fifo[j] <= w_bank_data[j % BANK_N];
            end
        end
    end
end else begin : gen_own
    logic [FIFO_DEPTH-1:0][ICH_CNT-1:0]     w_ent_sel;

    always_comb begin
        for (int j = 0; j < FIFO_DEPTH; j++)
            for (int i = 0; i < ICH_CNT; i++)
                w_ent_sel[j][i] = O_SREADY & I_SVALID[i] & (CMP_WD'(w_before[i]) == CMP_WD'(w_ent_dist[j]));
    end
    for (genvar j = 0; j < FIFO_DEPTH; j++) begin : gen_entry
        always_ff @ (posedge I_CLK or negedge I_RESETN) begin
            if (~I_RESETN)
                r_fifo[j] <= '0;
            else if (|w_ent_sel[j])
                r_fifo[j] <= sel_lane(w_ent_sel[j], I_SDATA);
        end
    end
end

always_ff @ (posedge I_CLK or negedge I_RESETN) begin
    if (~I_RESETN) begin
        r_wr_ptr <= 0;
        r_ex_wr_ptr <= 0;
    end else begin
        if (|I_SVALID & O_SREADY ) begin
            r_wr_ptr <= (r_wr_ptr + w_write_req_cnt >= FIFO_DEPTH) ? (r_wr_ptr + w_write_req_cnt - FIFO_DEPTH) : (r_wr_ptr + w_write_req_cnt);
            r_ex_wr_ptr <= (r_wr_ptr + w_write_req_cnt >= FIFO_DEPTH) ?  ~r_ex_wr_ptr : r_ex_wr_ptr;
        end
    end
end

//for read
always_ff @ (posedge I_CLK or negedge I_RESETN ) begin
    if (~I_RESETN) begin
        r_rd_ptr <= 0;
        r_ex_rd_ptr <= 0;
    end else begin
        if (I_MREADY && O_MVALID) begin
            r_rd_ptr <= (r_rd_ptr + 1 == FIFO_DEPTH) ? 0 : (r_rd_ptr + 1);
            r_ex_rd_ptr <= (r_rd_ptr + 1 == FIFO_DEPTH) ? ~r_ex_rd_ptr  : r_ex_rd_ptr ;
        end
    end
end

always_ff @ (posedge I_CLK or negedge I_RESETN ) begin
    if (~I_RESETN) begin
        r_data_cnt <= 0;
    end else begin
        if (|I_SVALID & O_SREADY & I_MREADY & O_MVALID) begin
            r_data_cnt <= r_data_cnt + w_write_req_cnt -1;
        end else if (|I_SVALID & O_SREADY) begin
            r_data_cnt <= r_data_cnt + w_write_req_cnt;
        end else if (I_MREADY & O_MVALID) begin
            r_data_cnt <= r_data_cnt - 1;
        end
    end
end

assign O_S_EMPTY_CNT = FIFO_DEPTH - r_data_cnt;
assign O_M_DATA_CNT = r_data_cnt;

assign O_SREADY = (ALWAYS_READY == 1) ? 1'b1 : (O_S_EMPTY_CNT >= ICH_CNT) ;

assign O_MVALID = ~((r_wr_ptr == r_rd_ptr) & (r_ex_wr_ptr == r_ex_rd_ptr));

// Read mux is built as an explicit one-hot select over the reachable index
// range [0, FIFO_DEPTH-1] so that pointer values in the unreachable range
// [FIFO_DEPTH, 2**AW-1] -- which the wrap arithmetic above guarantees never
// occur -- do not introduce out-of-range X don't-cares. Same motivation as
// the write port above: keeps LEC clean of redundant "E" key points.
// The entries are merged by an OR tree.
function automatic logic [FIFO_WIDTH-1:0] sel_entry(
    input logic [AW-1:0]                         ptr,
    input logic [FIFO_DEPTH-1:0][FIFO_WIDTH-1:0] data
);
    logic [FIFO_DEPTH-1:0][FIFO_WIDTH-1:0] merge;
    for (int j = 0; j < FIFO_DEPTH; j++)
        merge[j] = {FIFO_WIDTH{ptr == AW'(j)}} & data[j];
    for (int s = 1; s < FIFO_DEPTH; s = s * 2)
        for (int j = 0; j + s < FIFO_DEPTH; j = j + 2 * s)
            merge[j] = merge[j] | merge[j+s];
    return merge[0];
endfunction

assign O_MDATA = sel_entry(r_rd_ptr, r_fifo);

`ifdef ASSERTION_ON
// synopsys translate_off
    // Can only fail with more lanes than entries (ICH_CNT > FIFO_DEPTH). It does not check that
    // the free entries suffice.
    push_fits_fifo:
        assert property (@(posedge I_CLK) disable iff (!I_RESETN)
                         (|I_SVALID && O_SREADY) |-> ($countones(I_SVALID) <= FIFO_DEPTH))
        else begin
            $error("\n[%t] Error! %0d lanes pushed at once into a FIFO of %0d entries", $time, $countones($sampled(I_SVALID)), FIFO_DEPTH);
            $finish;
        end
// synopsys translate_on
`endif

endmodule

