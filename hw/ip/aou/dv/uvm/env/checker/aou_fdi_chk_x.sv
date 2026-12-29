// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Unknown (X or Z) bits on what the DUT sends, where its receiver reads them
// (simulation only, beside AOU_FDI_CHECKER, whose comparisons an unknown bit
// silently makes false):
// - lp_valid and lp_irdy, in every clock out of reset;
// - in each flit the link consumed, the ten bytes of the protocol header (AoU
//   4.3), the header of each message, and behind the data of a data message its
//   WSTRB (AXI defines every strobe of a valid beat) and its RsvdZero tail (AoU
//   Tables 4-12). A request, a WriteResp, a CrdtGrant and an Activation message
//   are header throughout, a ReadData in its first granule and a WriteData up to
//   its FLEX (its first three bytes).
// Left out: AXI data, whose bytes AXI leaves undefined where the strobe is 0 or
// the read failed, and granules no message uses. The bytes of the flit header and
// CRC that the Adapter owns, and the other lp_* controls, are not looked at here.
// Cost: one $isunknown over a consumed flit and the place of its last message;
// only a flit with an unknown bit is looked at further. A 2-state simulator
// sees nothing here.
module aou_fdi_chk_x
  import aou_fdi_wire_pkg::*;
(
    input  logic               clk,
    input  logic               rst_n,
    input  logic               link_reset,   // no message continues across it
    input  logic               lp_valid,
    input  logic               lp_irdy,
    input  logic               go,           // flit was consumed
    input  logic [FLIT_WD-1:0] flit,
    input  logic [31:0]        flit_seq,
    output logic [31:0]        ctl_cnt,      // clocks with an unknown control
    output logic [31:0]        hdr_cnt,      // flits with an unknown defined bit
    output logic [31:0]        hdr_seq,      // the last such flit ...
    output logic [5:0]         hdr_granule   // ... and its granule; 63: the protocol header
);
  localparam logic [GRANULE_WD-1:0] ALL_BITS = '1;
  localparam logic [GRANULE_WD-1:0] W_HEAD = GRANULE_WD'(24'hffffff);
  localparam int unsigned NO_MSG = 1000;   // pos when no message is open

  // Granules that are header in the message whose first granule is g.
  function automatic int unsigned head_len(input logic [GRANULE_WD-1:0] g);
    case (g[MSGTYPE_LSB +: MSGTYPE_WD])
      MSG_WR_REQ: return AW_G;
      MSG_RD_REQ: return AR_G;
      MSG_MISC: begin
        if (g[MISCOP_LSB +: MISCOP_WD] == MISCOP_CRDTGRANT) return MISC_CG_G;
        return (actop_of(g) == ACTOP_ACTIVATE_REQ) ? MISC_ACT_REQ_G : MISC_ACT_G;
      end
      default: return 1;
    endcase
  endfunction

  function automatic logic [GRANULE_WD-1:0] granule(input logic [FLIT_WD-1:0] f,
                                                    input int unsigned g);
    return f[8 * granule_byte(g) +: GRANULE_WD];
  endfunction

  // The bits a document defines in granule pos (from 0) of the message whose
  // first granule is h.
  function automatic logic [GRANULE_WD-1:0] defined(input logic [GRANULE_WD-1:0] h,
                                                    input int unsigned pos);
    logic [MSGTYPE_WD-1:0]  mt = h[MSGTYPE_LSB +: MSGTYPE_WD];
    logic [DLENGTH_WD-1:0]  dl = h[DLENGTH_LSB +: DLENGTH_WD];
    int unsigned            data_end, len;
    if (pos < head_len(h)) return (mt inside {MSG_WR_DATA, MSG_WRF_DATA}) ? W_HEAD : ALL_BITS;
    if (dl === DLENGTH_RESERVED) return '0;
    case (mt)
      MSG_WR_DATA:  len = dl == DLENGTH_256B ? W256B_G : dl == DLENGTH_512B ? W512B_G : W1024B_G;
      MSG_WRF_DATA: len = dl == DLENGTH_256B ? WF256B_G : dl == DLENGTH_512B ? WF512B_G : WF1024B_G;
      MSG_RD_DATA:  len = dl == DLENGTH_256B ? R256B_G : dl == DLENGTH_512B ? R512B_G : R1024B_G;
      default:      return '0;
    endcase
    // Bytes of the message up to the end of its data: WSTRB and the tail follow.
    data_end = (mt == MSG_RD_DATA ? GRANULE_WD / 8 : 3) + (32 << dl);
    if (pos >= len || pos < data_end / (GRANULE_WD / 8)) return '0;
    if (pos > data_end / (GRANULE_WD / 8)) return ALL_BITS;
    return ALL_BITS << (8 * (data_end % (GRANULE_WD / 8)));
  endfunction

  // The first place with an unknown bit that is defined: a granule, 63 for the
  // protocol header, 64 for none. The message open at the end of the last flit
  // had first granule h, and its granule pos comes first in this flit.
  function automatic int unsigned find_x(input logic [FLIT_WD-1:0] f,
                                         input logic [GRANULE_WD-1:0] h, input int unsigned pos);
    logic [GRANULE_CNT-1:0] st = msg_start_of(f);
    if ($isunknown({f[62*8 +: 32], f[128*8 +: 16], f[190*8 +: 32]})) return 63;
    for (int unsigned g = 0; g < GRANULE_CNT; g++) begin
      logic [GRANULE_WD-1:0] w = granule(f, g);
      if (st[g]) begin
        h = w;
        pos = 0;
      end
      if ($isunknown(w & defined(h, pos))) return g;
      pos++;
    end
    return 64;
  endfunction

  logic [GRANULE_WD-1:0] open_h;
  int unsigned           open_pos;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ctl_cnt     <= '0;
      hdr_cnt     <= '0;
      hdr_seq     <= '0;
      hdr_granule <= '0;
      open_h      <= '0;
      open_pos    <= NO_MSG;
    end else begin
      if ($isunknown({lp_valid, lp_irdy})) ctl_cnt <= ctl_cnt + 32'd1;
      if (go === 1'b1) begin
        automatic logic [GRANULE_CNT-1:0] st = msg_start_of(flit);
        open_pos <= NO_MSG;   // no message is as long as a flit
        for (int unsigned g = 0; g < GRANULE_CNT; g++) begin
          if (st[g] === 1'b1) begin
            open_h   <= granule(flit, g);
            open_pos <= GRANULE_CNT - g;
          end
        end
        if ($isunknown(flit)) begin
          automatic int unsigned at = find_x(flit, open_h, open_pos);
          if (at < 64) begin
            hdr_cnt     <= hdr_cnt + 32'd1;
            hdr_seq     <= flit_seq;
            hdr_granule <= 6'(at);
          end
        end
      end
      if (link_reset === 1'b1) open_pos <= NO_MSG;
    end
  end
endmodule
