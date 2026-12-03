// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Per-channel timing policy of one agent. The manager uses the *_valid delays
// (cycles before presenting each AW, W beat or AR) and b_ready/r_ready (cycles
// ready stays low after each B/R handshake). The subordinate uses the *_ready
// delays (cycles ready stays low after each handshake), b_lat (cycles from the
// write's last AW/W handshake to BVALID), r_lat (cycles from the AR handshake
// to the first RVALID) and r_beat (cycles between R beats). A delay of 0 means
// back to back: ready held high, or B/R valid in the cycle after the handshake.
// Response hold of the manager (stress, never for performance): BREADY
// (b_fill_hold) or RREADY (r_fill_hold) goes low and stays low until the
// manager has its outstanding limit of writes (reads) handed over, or none more
// has been handed over for fill_hold_idle cycles, so the subordinate's
// responses back up while the port fills. One hold in eight lasts at least
// fill_hold_long cycles. Between holds b_ready/r_ready apply for a random
// number of responses. apply() turns both holds off.
// AW ahead of W (stress, never for performance): with aw_ahead = n > 0 the
// manager holds each write burst's W until n more AWs have been accepted after
// it, so up to n + 1 W bursts are open while new AWs go (AXI4 A3.3: a manager
// need not send W with its AW). The hold ends early once aw_ahead_wait cycles
// pass without another AW being accepted, or without the burst's own AW being
// accepted, so a port that wants W first still gets it. apply() turns it off;
// +aw_ahead=n fixes it on every manager (aou_axi_mgr_driver).
class aou_axi_timing extends uvm_object;
  `uvm_object_utils(aou_axi_timing)

  aou_axi_delay aw_valid, w_valid, ar_valid, b_ready, r_ready;
  aou_axi_delay aw_ready, w_ready, ar_ready, b_lat, r_lat, r_beat;
  bit           b_fill_hold;
  bit           r_fill_hold;
  int unsigned  fill_hold_idle = 100;
  int unsigned  fill_hold_long = 1200;
  int unsigned  aw_ahead;
  int unsigned  aw_ahead_wait = 16;

  function new(string name = "aou_axi_timing");
    super.new(name);
    aw_valid = aou_axi_delay::type_id::create("aw_valid");
    w_valid  = aou_axi_delay::type_id::create("w_valid");
    ar_valid = aou_axi_delay::type_id::create("ar_valid");
    b_ready  = aou_axi_delay::type_id::create("b_ready");
    r_ready  = aou_axi_delay::type_id::create("r_ready");
    aw_ready = aou_axi_delay::type_id::create("aw_ready");
    w_ready  = aou_axi_delay::type_id::create("w_ready");
    ar_ready = aou_axi_delay::type_id::create("ar_ready");
    b_lat    = aou_axi_delay::type_id::create("b_lat");
    r_lat    = aou_axi_delay::type_id::create("r_lat");
    r_beat   = aou_axi_delay::type_id::create("r_beat");
  endfunction

  function void apply(aou_axi_timing_e profile);
    aou_axi_delay all[$] = '{aw_valid, w_valid, ar_valid, b_ready, r_ready,
                              aw_ready, w_ready, ar_ready, b_lat, r_lat, r_beat};
    foreach (all[i]) all[i].set_zero();
    b_fill_hold = 1'b0;
    r_fill_hold = 1'b0;
    aw_ahead = 0;
    case (profile)
      AOU_AXI_TIMING_ZERO: ;
      AOU_AXI_TIMING_RANDOM: foreach (all[i]) all[i].set_range(0, 3);
      AOU_AXI_TIMING_STALL:  foreach (all[i]) all[i].set_bursty(0, 1, 4, 10, 60);
      AOU_AXI_TIMING_SLOW_SUB: begin
        aw_ready.set_range(0, 6);
        w_ready.set_range(0, 6);
        ar_ready.set_range(0, 6);
        b_lat.set_range(5, 40);
        r_lat.set_range(5, 40);
        r_beat.set_range(0, 4);
      end
      default: begin
        aw_valid.set_range(0, 8);
        w_valid.set_range(0, 6);
        ar_valid.set_range(0, 8);
        b_ready.set_range(0, 10);
        r_ready.set_range(0, 6);
      end
    endcase
  endfunction
endclass
