// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// White-box tap of the DUT's TX core for aou_t1_tx_lane_cov (config_db key
// "tx_lane"), sampled on the core clock. It feeds coverage only, never a
// check. On a 128- or 256-byte FDI with several RPs the TX core takes messages
// of several RPs of one class into its flit buffer in one cycle (MAS 3.2); the FDI
// shows the messages but not the cycle they entered in, so the tap shows that.
// Vectors are indexed by TX-core RP; entries of RPs the build lacks are 0.
// tb_top assigns:
//
// Flit buffer entry, per class c (aou_cred_class_e: WriteReq, ReadReq, WriteData,
// ReadData, WriteResp):
//   take[c]    a message of the class enters the flit buffer this cycle
//   extra[c]   further messages of the class, from other RPs, entering with it
//   rdata_1024 how many of the ReadData entering this cycle are 1024 bits long
//
// Request arbitration, per direction d (0 WriteReq, 1 ReadReq):
//   arb_mode       PRIOR_RP_AXI.ARB_MODE as the arbiters see it
//   req_take[d]    the granted RP's request is taken this cycle
//   req[d]         RPs with a request the arbiter can grant
//   req_granted[d] the granted RP (one-hot)
//   req_second[d]  the RP whose request goes beside it (one-hot), or 0
//   req_qos[d][r]  RP r's QoS level at the arbiter (1 low, 2 normal, 3 high)
//
// Write data order:
//   w_pass  a WriteData wider than 256 bits is taken this cycle although an
//           open 256-bit burst of another RP has a beat to send and would be
//           next by age: 1 the wider beat is of a younger open burst, 2 it is
//           the first beat of a new write, 0 otherwise
interface aou_tx_lane_if (input logic clk);
  logic [4:0]           take;
  logic [4:0][2:0]      extra;
  logic [2:0]           rdata_1024;

  logic [1:0]           arb_mode;
  logic [1:0]           req_take;
  logic [1:0][3:0]      req;
  logic [1:0][3:0]      req_granted;
  logic [1:0][3:0]      req_second;
  logic [1:0][3:0][1:0] req_qos;
  logic [1:0]           w_pass;

  clocking mon_cb @(posedge clk);
    input take, extra, rdata_1024, arb_mode, req_take, req, req_granted, req_second, req_qos,
          w_pass;
  endclocking
endinterface
