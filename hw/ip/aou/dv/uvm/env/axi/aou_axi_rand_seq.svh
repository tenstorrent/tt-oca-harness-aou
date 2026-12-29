// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Random legal AXI4 traffic. Each in-flight transaction owns a distinct 4KB
// slot (num_slots pages picked at random in [addr_lo, addr_hi]; a window with
// fewer pages is a fatal error), so in-flight transactions never overlap and
// the golden memory is unambiguous; a slot is reused once its transaction
// completes; a write answered early completes only once it has landed
// (hold_to_landing, aou_axi_base_seq).
//
// Sizes: an ordinary request is 32 bytes up to the bus (AxSIZE 5 or more),
// so small requests stay infrequent and absent unless asked for. Small
// requests (register-like accesses, AxSIZE below 5, under 32 bytes) come only
// from +small_size_pct=N: N% of requests (default 0). Their AxSIZE is
// drawn from +small_size_wt=w0,w1,w2,w3,w4 (weights of AxSIZE 0..4; default
// 2,4,45,45,4: 4- and 8-byte accesses common, 1-, 2- and 16-byte rare). They
// are single-beat INCR, except +small_burst_pct=N% of them (default 10) are
// 2-4 beats. small_long_pct% of all requests (default 0, set by the T1 env's
// draw) are small requests of 16 to 256 beats instead, within the 4 KB page and
// the agent's length limits: past 128 beats only a narrow burst fits a page.
// aou_dp_seq extends this sequence and takes the same knobs.
//
// Overlapping writes: in mixed traffic, overlap_pct% of the INCR writes of more
// than one beat are followed at once by a second write with the same ID and
// attributes that starts at any later beat of the first, both in the first one's
// slot. AXI4 A6.3
// keeps their order to the destination, so once both are done a read of the
// first one's range must see the second's bytes over the first's. The three count
// towards num_txns.
class aou_axi_rand_seq extends aou_axi_base_seq;
  `uvm_object_utils(aou_axi_rand_seq)

  int unsigned num_txns  = 200;
  int unsigned num_slots = 32;
  bit [63:0]   addr_lo   = 64'h0;
  bit [63:0]   addr_hi   = 64'h0000_FFFF_FFFF_FFFF;
  int unsigned wr_pct    = 50;
  // The first request is a write and the second a read, whatever wr_pct
  // draws; the rest follow wr_pct. Guarantees both directions are in flight.
  bit          mix_first = 1'b0;
  int unsigned lock_pct  = 3;
  int unsigned fixed_pct = 10;
  int unsigned wrap_pct  = 15;
  bit [9:0]    max_id    = 10'd7;
  bit [7:0]    max_len   = 8'd255;
  // Ordinary requests are at least min_len+1 beats (at most max_len+1 wins).
  bit [7:0]    min_len   = 8'd0;
  aou_axi_strb_e strb_mode = AOU_AXI_STRB_MIXED;
  int unsigned small_size_pct  = 0;
  int unsigned small_size_wt[5] = '{2, 4, 45, 45, 4};
  int unsigned small_burst_pct = 10;
  int unsigned small_long_pct  = 0;
  int unsigned overlap_pct     = 5;

  protected bit [63:0] slot_base[$];
  protected bit        slot_busy[$];
  protected semaphore  slot_sem;
  protected int unsigned n_drawn;
  // Overlapping pairs: per slot the writes still to complete, and whether one was
  // aborted; and the read-backs due, each with its slot still busy and a token of
  // slot_sem to wake body().
  protected int unsigned ov_left[int];
  protected bit          ov_aborted[int];
  protected aou_axi_txn  ov_first[int];
  protected aou_axi_txn  ov_rb[$];

  function new(string name = "aou_axi_rand_seq");
    super.new(name);
  endfunction

  task body();
    aou_axi_txn t;
    int slot;
    small_plusargs();
    pick_slots();
    for (int unsigned n = 0; n < num_txns; ) begin
      slot_sem.get(1);
      if (ov_rb.size() != 0) begin
        send(ov_rb.pop_front());
        continue;
      end
      slot = free_slot();
      slot_busy[slot] = 1'b1;
      t = new_txn($sformatf("rand%0d", n));
      randomize_txn(t, slot_base[slot]);
      n++;
      if (n + 2 <= num_txns && take_overlap(t)) begin
        n += 2;   // the second write and the read-back
        ov_left[slot] = 2;
        ov_aborted[slot] = 1'b0;
        ov_first[slot] = t;
        aou_axi_overlap::open(p_sequencer.cfg.local_side, t.addr);
        send(t);
        t = second_write(t);
        // Again: a reset while the first one waited to be sent has closed it.
        aou_axi_overlap::open(p_sequencer.cfg.local_side, t.addr);
      end
      send(t);
    end
    wait_all();
    while (ov_rb.size() != 0) begin
      slot_sem.get(1);
      send(ov_rb.pop_front());
      if (ov_rb.size() == 0) wait_all();
    end
  endtask

  // t starts an overlapping pair (header).
  protected function bit take_overlap(aou_axi_txn t);
    if (overlap_pct == 0 || wr_pct == 0 || wr_pct >= 100 || !hold_to_landing) return 1'b0;
    if (t.dir != AOU_AXI_WR || t.lock || t.burst != AOU_AXI_INCR) return 1'b0;
    return t.len != 0 && $urandom_range(99) < overlap_pct;
  endfunction

  // The second write of a pair: up to four beats from one of a's beats after the
  // first, inside the same page.
  protected function aou_axi_txn second_write(aou_axi_txn a);
    aou_axi_txn t = new_txn({a.get_name(), "_over"});
    int unsigned left;
    int unsigned n;
    t.copy(a);
    t.set_name({a.get_name(), "_over"});
    t.addr = (a.addr & ~(64'(a.beat_bytes()) - 1)) +
             64'($urandom_range(32'(a.len), 1)) * 64'(a.beat_bytes());
    left = (4096 - 32'(t.addr[11:0])) / a.beat_bytes();
    n = $urandom_range(3);
    if (n > left - 1) n = left - 1;
    if (n > 32'(p_sequencer.cfg.max_len(1'b1))) n = 32'(p_sequencer.cfg.max_len(1'b1));
    t.len = 8'(n);
    t.fill_wdata(strb_mode);
    return t;
  endfunction

  // One write of the pair in slot k is done. After the second, the read-back of
  // the first one's range is due; a pair that was cut off is not read back
  // (aou_axi_overlap says what becomes of its page).
  protected function void overlap_done(int k, aou_axi_txn t);
    aou_axi_txn rd;
    if (t.aborted) ov_aborted[k] = 1'b1;
    if (--ov_left[k] != 0) return;
    ov_left.delete(k);
    if (ov_aborted[k]) begin
      ov_first.delete(k);
      slot_busy[k] = 1'b0;
    end else begin
      rd = new_txn({ov_first[k].get_name(), "_rb"});
      rd.copy(ov_first[k]);
      rd.set_name({ov_first[k].get_name(), "_rb"});
      rd.dir = AOU_AXI_RD;
      if (rd.len > p_sequencer.cfg.max_len(1'b0)) rd.len = p_sequencer.cfg.max_len(1'b0);
      rd.data.delete();
      rd.strb.delete();
      rd.rresp.delete();
      ov_rb.push_back(rd);
    end
    slot_sem.put(1);
  endfunction

  // +small_size_pct, +small_size_wt and +small_burst_pct over the defaults.
  function void small_plusargs();
    string s;
    int unsigned q[$];
    int start = 0;
    void'($value$plusargs("small_size_pct=%d", small_size_pct));
    void'($value$plusargs("small_burst_pct=%d", small_burst_pct));
    if (!$value$plusargs("small_size_wt=%s", s)) return;
    for (int i = 0; i <= s.len(); i++) begin
      if (i == s.len() || s[i] == ",") begin
        if (i > start) q.push_back(s.substr(start, i - 1).atoi());
        start = i + 1;
      end
    end
    if (q.size() != 5)
      `uvm_fatal(get_type_name(), {"+small_size_wt needs five weights (AxSIZE 0..4): ", s})
    foreach (q[i]) small_size_wt[i] = q[i];
  endfunction

  // A small request, small_size_pct% of the time: its AxSIZE (0..4, weighted)
  // and length (one beat, or 2-4 beats small_burst_pct% of the time); or,
  // small_long_pct% of the time first, one of 16 to 256 beats.
  function bit pick_small(output bit [2:0] sz, output bit [7:0] ln);
    int unsigned tot = 0;
    int unsigned r;
    bit long_b;
    sz = 3'd0;
    ln = 8'd0;
    long_b = small_long_pct != 0 && $urandom_range(99) < small_long_pct;
    if (!long_b && (small_size_pct == 0 || $urandom_range(99) >= small_size_pct)) return 1'b0;
    foreach (small_size_wt[i]) tot += small_size_wt[i];
    if (tot == 0) return 1'b0;
    r = $urandom_range(tot - 1);
    foreach (small_size_wt[i]) begin
      if (r < small_size_wt[i]) begin
        sz = 3'(i);
        break;
      end
      r -= small_size_wt[i];
    end
    if (long_b) ln = 8'($urandom_range(255, 15));
    else if ($urandom_range(99) < small_burst_pct) ln = 8'($urandom_range(3, 1));
    return 1'b1;
  endfunction

  // num_slots distinct pages, in random order, from the window's pages: a
  // shuffle of the page indices, of which the first num_slots are kept. Only
  // the positions the shuffle touches are stored (perm), so a wide window
  // costs no more than a narrow one, and the loop runs exactly num_slots
  // times. A window with fewer pages than num_slots stops the test.
  protected function void pick_slots();
    bit [63:0] lo_pg = addr_lo >> 12;
    bit [63:0] n_sl  = 64'(num_slots);
    bit [63:0] n_pg;
    bit [63:0] perm[bit [63:0]];   // shuffled index at position i (i if absent)
    bit [63:0] j;
    bit [63:0] pi;
    bit [63:0] pj;
    if (addr_hi < addr_lo)
      `uvm_fatal(get_type_name(), $sformatf("empty address window [0x%0h, 0x%0h]",
                                            addr_lo, addr_hi))
    n_pg = (addr_hi >> 12) - lo_pg + 64'd1;   // at most 2^52: never wraps to 0
    if (n_sl > n_pg)
      `uvm_fatal(get_type_name(), $sformatf(
        "num_slots %0d exceeds the %0d 4KB pages in [0x%0h, 0x%0h]",
        num_slots, n_pg, addr_lo, addr_hi))
    slot_base.delete();
    slot_busy.delete();
    for (bit [63:0] i = 0; i < n_sl; i++) begin
      j  = i + ({$urandom(), $urandom()} % (n_pg - i));
      pi = perm.exists(i) ? perm[i] : i;
      pj = perm.exists(j) ? perm[j] : j;
      perm[j] = pi;
      slot_base.push_back((lo_pg + pj) << 12);
      slot_busy.push_back(1'b0);
    end
    slot_sem = new(num_slots);
  endfunction

  protected function int free_slot();
    int free[$];
    foreach (slot_busy[k]) if (!slot_busy[k]) free.push_back(k);
    return free[$urandom_range(free.size() - 1)];
  endfunction

  virtual function void on_done(aou_axi_txn t);
    foreach (slot_base[k]) begin
      if (slot_base[k] == {t.addr[63:12], 12'h000}) begin
        if (ov_left.exists(k)) begin
          overlap_done(k, t);
          return;
        end
        if (ov_first.exists(k)) begin   // the read-back
          ov_first.delete(k);
          if (!t.aborted) aou_axi_overlap::close(p_sequencer.cfg.local_side, t.addr);
        end
        slot_busy[k] = 1'b0;
        slot_sem.put(1);
        return;
      end
    end
    `uvm_error(get_type_name(), $sformatf("completed txn in no slot: %s", t.convert2string()))
  endfunction

  // Buckets come from randcase here rather than dist in constraints.
  protected function void randomize_txn(aou_axi_txn t, bit [63:0] base);
    bit [1:0]    b;
    bit          l;
    bit          wr;
    bit [7:0]    lmin;
    bit [7:0]    lmax;
    bit          full_size;
    bit [2:0]    msz = 3'(p_sequencer.cfg.max_size());
    bit          io = p_sequencer.cfg.incr_only;
    bit [2:0]    ssz;
    bit [7:0]    sln;
    bit          is_small;
    bit [2:0]    mn;
    wr = ($urandom_range(99) < wr_pct);
    if (mix_first && n_drawn < 2) wr = (n_drawn == 0);
    n_drawn++;
    l  = ($urandom_range(99) < lock_pct) && p_sequencer.cfg.lock_en;
    b  = AOU_AXI_INCR;
    randcase
      fixed_pct:                   b = AOU_AXI_FIXED;
      wrap_pct:                    b = AOU_AXI_WRAP;
      100 - fixed_pct - wrap_pct:  b = AOU_AXI_INCR;
    endcase
    if (io) b = AOU_AXI_INCR;
    randcase
      30: begin lmin = 0;  lmax = 0;   end
      30: begin lmin = 1;  lmax = 3;   end
      25: begin lmin = 4;  lmax = 15;  end
      15: begin lmin = 16; lmax = 255; end
    endcase
    if (b == AOU_AXI_WRAP) begin
      randcase
        1: lmin = 1;
        1: lmin = 3;
        1: lmin = 7;
        1: lmin = 15;
      endcase
      lmax = lmin;
    end
    if (b != AOU_AXI_WRAP && lmin < min_len) lmin = min_len;
    if (lmax < lmin) lmax = lmin;
    // A FIXED burst is at most 16 beats (AXI4 A3.4.1), whatever min_len asks.
    if (b == AOU_AXI_FIXED && lmax > 15) lmax = 15;
    if (lmax > max_len) lmax = max_len;
    // The agent's own limit for this direction; a WRAP burst longer than it
    // becomes INCR, as a WRAP length cannot be cut.
    if (lmax > p_sequencer.cfg.max_len(wr)) begin
      lmax = p_sequencer.cfg.max_len(wr);
      if (b == AOU_AXI_WRAP) b = AOU_AXI_INCR;
    end
    if (lmin > lmax) lmin = lmax;
    full_size = ($urandom_range(1) == 1);
    // A long burst at the full bus width may not fit in 4 KB (AXI4 A3.4.1).
    if (((int'(lmin) + 1) << msz) > 4096) full_size = 1'b0;
    is_small = pick_small(ssz, sln) && !l;
    mn = (msz < 3'd5) ? msz : 3'd5;   // a bus under 32 bytes has no ordinary size
    if (is_small) begin
      b = AOU_AXI_INCR;
      full_size = 1'b0;
      // A long small burst (small_long_pct) within the sequence's and the
      // agent's length limits.
      if (sln > max_len) sln = max_len;
      if (sln > p_sequencer.cfg.max_len(wr)) sln = p_sequencer.cfg.max_len(wr);
    end
    if (l) begin
      `AOU_RANDOMIZE_WITH(t, {
        dir == (wr ? AOU_AXI_WR : AOU_AXI_RD);
        lock == 1'b1;
        io -> burst == b;
        id <= max_id;
        addr >= base; addr <= base + 64'hfff;
      })
    end else if (is_small) begin
      `AOU_RANDOMIZE_WITH(t, {
        dir == (wr ? AOU_AXI_WR : AOU_AXI_RD);
        lock == 1'b0;
        burst == b;
        id <= max_id;
        size == ssz; len == sln;
        addr >= base; addr <= base + 64'hfff;
      })
    end else begin
      `AOU_RANDOMIZE_WITH(t, {
        dir == (wr ? AOU_AXI_WR : AOU_AXI_RD);
        lock == 1'b0;
        burst == b;
        id <= max_id;
        len >= lmin; len <= lmax;
        size >= mn;
        full_size -> size == msz;
        addr >= base; addr <= base + 64'hfff;
      })
    end
    // The drawn ID stands for the agent's ID of that index (aou_axi_cfg::id_map).
    t.id = p_sequencer.cfg.map_id(t.id);
    if (wr) t.fill_wdata(strb_mode);
  endfunction
endclass
