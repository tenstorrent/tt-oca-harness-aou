// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The 4 KB pages in which aou_axi_rand_seq has two same-ID writes to shared bytes
// in flight, from before the first is sent until their read-back is done. When the
// first gets its B, or lands, the memory may already hold the second's bytes, so the
// scoreboard does not compare a write with the memory while its page is open; the
// read-back, and the comparison of the memories at the end of the test, judge the
// order. A page whose pair was cut off with no reset stays open: what of it landed is
// known only at the end of the test. A core reset closes every page (the scoreboard's
// reset_flush()): nothing is in flight after it. If it aborts the first write of a pair
// before the second is sent, the second goes out after the reset and its page is opened
// again. Such a pair has no read-back, so the page stays open until the read-back of a
// later pair in it or the next core reset; the end of a pair can't close it, because it
// doesn't tell this case from a pair cut off with no reset.
class aou_axi_overlap;
  // Key: the manager's side (aou_axi_cfg::local_side) and the page.
  protected static bit pages[bit [52:0]];

  static function void open(bit local_side, bit [63:0] addr);
    pages[{local_side, addr[63:12]}] = 1'b1;
  endfunction

  static function void close(bit local_side, bit [63:0] addr);
    pages.delete({local_side, addr[63:12]});
  endfunction

  static function void close_all();
    pages.delete();
  endfunction

  static function bit is_open(bit local_side, bit [63:0] addr);
    return pages.exists({local_side, addr[63:12]});
  endfunction
endclass
