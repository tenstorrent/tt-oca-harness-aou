// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Performance-window traffic: aou_dp_seq with every shape choice pinned, so a
// window issues exactly the pattern its target was computed for, on every seed
// and simulator: the profile's wr_pct of the transactions are writes; every
// burst is INCR, aligned at its slot, of the knobs' first length; AxSIZE is
// the bus width (the knobs' first size when full_size is off), narrowed until
// the burst fits in 4 KB; AxCACHE is modifiable so the DUT may split.
// aou_perf_test installs it in place of aou_axi_rand_seq.
//
// Reads and writes are issued independently, each from its own share of the
// num_slots address slots (wr_pct of them for writes: 16 and 16 of the default
// 32 when half the transactions are writes, all 32 for a one-kind window) and
// as fast as its slots free up, both from the start of the window. A manager's
// writes and its reads load opposite links (write data travels on its own
// link, read data on the other), so with one shared pool issued in turn, the
// transactions waiting on the slower link took the slots and paced the faster
// link too: that link then measured the other link and the pool size,
// differently on every seed. With a pool each, a link is fed as fast as it
// delivers whatever the other does, and the manager still keeps num_slots
// transactions outstanding. The ID is the slot's index, so no two transactions
// in flight share an ID.
class aou_perf_seq extends aou_dp_seq;
  `uvm_object_utils(aou_perf_seq)

  // Slots [0, n_wr_slots) hold writes, the rest reads.
  protected int unsigned n_wr_slots;
  protected semaphore    pool_sem[2];   // [0] reads, [1] writes

  function new(string name = "aou_perf_seq");
    super.new(name);
  endfunction

  task body();
    // As many writes as taking every (100 / wr_pct)-th transaction would give.
    int unsigned n_wr = int'((longint'(num_txns) * wr_pct) / 100);
    get_knobs();
    if (knobs.batch != 0 || knobs.loopback)
      `uvm_fatal(get_type_name(), "batches and read-back are not performance traffic")
    // Each kind's share of the slots: all of them for a one-kind window,
    // otherwise at least one each (a second slot when the profile has one).
    if (n_wr == 0) begin
      n_wr_slots = 0;
    end else if (n_wr == num_txns) begin
      n_wr_slots = num_slots;
    end else begin
      if (num_slots < 2) num_slots = 2;
      n_wr_slots = (num_slots * wr_pct + 50) / 100;
      if (n_wr_slots == 0) n_wr_slots = 1;
      if (n_wr_slots >= num_slots) n_wr_slots = num_slots - 1;
    end
    pick_slots();
    pool_sem[0] = new(num_slots - n_wr_slots);
    pool_sem[1] = new(n_wr_slots);
    `uvm_info(get_type_name(), $sformatf("%0d writes, %0d reads on %s: %s", n_wr,
                                         num_txns - n_wr, p_sequencer.get_full_name(),
                                         knobs.convert2string()), UVM_MEDIUM)
    fork
      issue(1'b1, n_wr);
      issue(1'b0, num_txns - n_wr);
    join
    wait_all();
  endtask

  protected task issue(bit wr, int unsigned n);
    for (int unsigned i = 0; i < n; i++) begin
      aou_axi_txn t;
      int slot;
      pool_sem[wr].get(1);
      slot = free_slot_of(wr);
      slot_busy[slot] = 1'b1;
      t = new_txn($sformatf("perf_%s%0d", wr ? "wr" : "rd", i));
      shape(t, slot, wr);
      send(t);
    end
  endtask

  // A free slot of the pool, picked at random like aou_axi_rand_seq's.
  protected function int free_slot_of(bit wr);
    int free[$];
    foreach (slot_busy[k]) if (!slot_busy[k] && (k < int'(n_wr_slots)) == wr) free.push_back(k);
    return free[$urandom_range(free.size() - 1)];
  endfunction

  protected function void shape(aou_axi_txn t, int slot, bit wr);
    int unsigned sz = (!knobs.full_size && knobs.sizes.size() > 0) ?
                      knobs.sizes[0] : p_sequencer.cfg.max_size();
    int unsigned ln = (knobs.lens.size() > 0) ? knobs.lens[0] : 15;
    if (sz > p_sequencer.cfg.max_size()) sz = p_sequencer.cfg.max_size();
    while (((ln + 1) << sz) > 4096 && sz > 0) sz--;
    // The agent's limit for this direction; never reached under the perf
    // profile, whose splits are 16 beats or more.
    if (ln > len_limit(wr)) ln = len_limit(wr);
    n_shape++;
    t.dir   = wr ? AOU_AXI_WR : AOU_AXI_RD;
    t.id    = 10'(slot);
    t.addr  = slot_base[slot];
    t.len   = 8'(ln);
    t.size  = 3'(sz);
    t.burst = AOU_AXI_INCR;
    t.lock  = 1'b0;
    t.cache = 4'b0010;
    t.prot  = knobs.prot;
    t.qos   = 4'd0;
    if (wr) begin
      t.fill_wdata(AOU_AXI_STRB_FULL);
      if (knobs.strb != aou_dp_knobs::DP_STRB_FULL)
        foreach (t.strb[i]) t.strb[i] &= strb_pattern(i);
    end
  endfunction

  virtual function void on_done(aou_axi_txn t);
    foreach (slot_base[k]) begin
      if (slot_base[k] == {t.addr[63:12], 12'h000}) begin
        slot_busy[k] = 1'b0;
        pool_sem[k < int'(n_wr_slots)].put(1);
        return;
      end
    end
    `uvm_error(get_type_name(), $sformatf("completed txn in no slot: %s", t.convert2string()))
  endfunction
endclass
