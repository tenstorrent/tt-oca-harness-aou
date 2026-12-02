// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Byte-level AXI scoreboard (docs/AOU_TB_ARCH.adoc, "Scoreboard rule").
//
// - local_mgr_imp: transactions the local managers completed at the DUT's S
//   ports. They target the remote memory.
// - remote_imp: transactions the remote die (L4a) originated towards the DUT
//   and completed. They target the local memory.
// - local_sub_imp: what the local subordinates saw at the DUT's M ports; only
//   counted, since the memory itself is checked.
//
// remote_mem and local_mem are the memories the remote model and the local
// subordinates answer from (all local subordinates share one aou_mem). The
// scoreboard keeps a golden copy of each, taken at start of simulation. For
// every write it applies the strobed bytes to golden and checks the response
// and the real memory; for every read it checks each beat's response and,
// for OKAY/EXOKAY beats, every active lane against golden. At the end the real
// and golden memories must agree on every written byte.
//
// Reset rule. A transaction a reset aborted (abort()) counts as aborted, and
// so does a write on the bus when AOU_SW_RESET was requested (reset_outstanding),
// whatever its response: the reset loses every write queued in AOU_CORE
// (MAS 7.3.6), including one already acknowledged early (7.2.5), so the write
// may have landed or not. The bytes such a write addresses may hold their old
// value or the write's value until a checked write defines them again. The
// same holds for a write whose early response (MAS 3.7.1) came before the
// reset request but whose data had not reached the remote die when the core
// reset (I_RESETN or AOU_SW_RESET, MAS 7.3.6): while track_landing is set, the
// scoreboard keeps each applied local write, with the values its bytes could
// hold before it, until landed() reports its completion at the remote die;
// reset_flush() makes the bytes of every write still kept unknown (the value
// before it, or its own; overlapping kept writes chain). A
// reset_outstanding read's SLVERR beats are not checked (MAS 7.3.6 loses the read
// and defines no response; the SLVERR is taken from the RTL); its
// OKAY beats, every other response and every later transaction are checked as
// above.
//
// Early response rule. With early response on (MAS 3.7, Write Early Response
// Controller) the DUT answers a write's B before the write reaches the remote
// die, and it has no hardware that holds back a later read of the same bytes
// until that write has landed; the feature is for integrators who guarantee
// that no read overlaps such a write. AXI4 A6.5 lets a manager rely on a read
// issued after a write's response observing that write, so a read may return
// the bytes from before a write that was answered early, and the bench does
// not check what it returns. The env's rd_filter names those reads (on the T1
// bench: local reads on an RP with EARLY_BRESP_EN set at any time from the
// read's AR on). For them the scoreboard checks everything but the data: the
// beat count, each beat's response, and, at the end, that every write reached
// the remote memory. The remote die's reads of the local memory and reads on
// other RPs keep their data check.
// The same contract covers a later write: nothing in the DUT holds a write
// behind an earlier one it answered early, so the remote die may run the two
// at once and the earlier write's data may land on top of the later one's.
// A local write Y issued after the B of a write X that was answered early
// (X's B came before X completed at the remote die) and that had not completed
// there when Y's AW was accepted races X: each byte both writes address may
// end with X's value or Y's. Writes with the same ID on the same RP are not
// relaxed, since AXI4 A6.4 orders those at the remote die. This needs
// track_landing; every other byte stays strictly compared.
class aou_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(aou_scoreboard)

  uvm_analysis_imp_local_mgr #(aou_axi_txn, aou_scoreboard) local_mgr_imp;
  uvm_analysis_imp_local_sub #(aou_axi_txn, aou_scoreboard) local_sub_imp;
  uvm_analysis_imp_remote #(aou_axi_txn, aou_scoreboard)    remote_imp;

  aou_mem remote_mem;
  aou_mem local_mem;

  int unsigned n_l2r_wr;
  int unsigned n_l2r_rd;
  int unsigned n_r2l_wr;
  int unsigned n_r2l_rd;
  int unsigned n_local_sub;
  int unsigned n_err_resp;    // error responses seen (and expected)
  int unsigned n_mismatch;
  int unsigned n_aborted;     // ended by a reset before their response (abort())
  int unsigned n_reset_err;   // reset_outstanding: writes (lost or landed), reads with SLVERR
  int unsigned n_unchecked;   // in an add_unchecked() window
  int unsigned n_unlanded;    // answered but not landed at a core reset (reset_flush())
  int unsigned n_rd_nodata;   // local reads whose data rd_filter excluded (early response)

  // Set by the env when a checker reports remote completions through landed()
  // (the early response checker; only built when early response may be on).
  bit track_landing = 1'b0;

  // Local reads whose data is not compared with golden (early response rule,
  // header); null: every read's data is compared.
  aou_sb_rd_filter rd_filter;

  // Windows that are not memory (the DUT's error-information debug address):
  // a transaction starting in one is counted only, never compared or applied.
  protected bit [63:0] nochk_lo[$];
  protected bit [63:0] nochk_hi[$];

  // Bytes an aborted write may or may not have changed, with the values they
  // may hold (bit v set: v is allowed), until a later write defines them again.
  protected bit [255:0] unknown_remote[bit [63:0]];
  protected bit [255:0] unknown_local[bit [63:0]];

  // Applied local writes not yet seen landing at the remote die (only while
  // track_landing is set), oldest first, and per kept write the values each
  // strobed byte could hold before it (bit v set: v is allowed).
  protected aou_axi_txn  kept_wr[$];
  protected int unsigned kept_key[$];
  protected bit [255:0]  kept_old[int unsigned][bit [63:0]];
  protected int unsigned kept_next;

  // Local writes answered early that have completed at the remote die, with
  // the time they completed, oldest first: a write whose AW was accepted
  // before that time still races them (early response rule). A record is
  // dropped once it is older than twice the longest local write seen so far
  // (AW to B): a write still in flight cannot reasonably have started before
  // it. Dropping one too early can only cost a false mismatch, never hide one.
  protected aou_axi_txn  early_done[$];
  protected time         early_done_t[$];
  protected time         wr_lat_max;

  protected aou_mem golden_remote;
  protected aou_mem golden_local;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    local_mgr_imp = new("local_mgr_imp", this);
    local_sub_imp = new("local_sub_imp", this);
    remote_imp    = new("remote_imp", this);
  endfunction

  function void start_of_simulation_phase(uvm_phase phase);
    golden_remote = aou_mem::type_id::create("golden_remote");
    golden_local  = aou_mem::type_id::create("golden_local");
    if (remote_mem != null) golden_remote.copy_from(remote_mem);
    if (local_mem != null) golden_local.copy_from(local_mem);
  endfunction

  function void add_unchecked(bit [63:0] lo, bit [63:0] hi);
    nochk_lo.push_back(lo);
    nochk_hi.push_back(hi);
  endfunction

  protected function bit unchecked(aou_axi_txn t);
    foreach (nochk_lo[i]) if (t.addr >= nochk_lo[i] && t.addr <= nochk_hi[i]) return 1'b1;
    return 1'b0;
  endfunction

  function void write_local_mgr(aou_axi_txn t);
    if (unchecked(t)) begin
      n_unchecked++;
      return;
    end
    if (remote_mem == null) `uvm_fatal(get_type_name(), "remote_mem is not set")
    check_txn(t, golden_remote, remote_mem, "local->remote");
    if (t.dir == AOU_AXI_WR) n_l2r_wr++;
    else n_l2r_rd++;
  endfunction

  function void write_remote(aou_axi_txn t);
    if (unchecked(t)) begin
      n_unchecked++;
      return;
    end
    if (local_mem == null) `uvm_fatal(get_type_name(), "local_mem is not set")
    check_txn(t, golden_local, local_mem, "remote->local");
    if (t.dir == AOU_AXI_WR) n_r2l_wr++;
    else n_r2l_rd++;
  endfunction

  function void write_local_sub(aou_axi_txn t);
    n_local_sub++;
  endfunction

  // Reset contract: t (local_side 1: a local manager's, towards the remote
  // memory; 0: the remote die's, towards the local memory) was aborted by a
  // reset. It is neither missing nor checked; the bytes an aborted write
  // addresses become unknown.
  function void abort(aou_axi_txn t);
    n_aborted++;
    if (t.dir != AOU_AXI_WR) return;
    make_unknown(t.local_side ? golden_remote : golden_local, t);
  endfunction

  // The local write t completed at the remote die: it is no longer at risk
  // from a reset.
  function void landed(aou_axi_txn t);
    foreach (kept_wr[i]) begin
      if (kept_wr[i] != t) continue;
      // Completed after its B: it was answered early.
      if ($time > t.t_done) begin
        early_done.push_back(t);
        early_done_t.push_back($time);
      end
      kept_old.delete(kept_key[i]);
      kept_wr.delete(i);
      kept_key.delete(i);
      return;
    end
  endfunction

  // Reset contract: the core reset (I_RESETN or AOU_SW_RESET) loses every
  // local write answered but not yet completed at the remote die (MAS 7.3.6),
  // so each strobed byte of such a write may hold the value before it or its
  // own, until a checked write defines it again.
  function void reset_flush();
    bit [7:0] b[bit [63:0]];
    bit [255:0] ok;
    foreach (kept_wr[i]) begin
      n_unlanded++;
      kept_wr[i].to_bytes(b);
      foreach (b[a]) begin
        ok = unknown_remote.exists(a) ? unknown_remote[a] : 256'd1 << golden_remote.read_byte(a);
        ok |= kept_old[kept_key[i]][a];
        ok[b[a]] = 1'b1;
        unknown_remote[a] = ok;
      end
    end
    kept_wr.delete();
    kept_key.delete();
    kept_old.delete();
    early_done.delete();
    early_done_t.delete();
  endfunction

  // Keeps local write t, about to be applied to golden, until it lands.
  protected function void keep(aou_axi_txn t, const ref bit [7:0] b[bit [63:0]]);
    foreach (b[a])
      kept_old[kept_next][a] = unknown_remote.exists(a) ? unknown_remote[a] :
                               256'd1 << golden_remote.read_byte(a);
    kept_wr.push_back(t);
    kept_key.push_back(kept_next);
    kept_next++;
  endfunction

  // Early response rule: x was answered early, before local write t was
  // issued, may still have been running at the remote die when t got there,
  // and is not ordered with t by AXI (another ID, or another RP).
  protected function bit races(aou_axi_txn x, aou_axi_txn t);
    return x != t && x.t_done < t.t_addr && x.addr[63:12] == t.addr[63:12] &&
           !(x.rp == t.rp && x.id == t.id);
  endfunction

  // Early response rule: for each byte of local write t (bytes b) that a
  // racing write also addresses, the values those writes leave there.
  protected function void race_values(aou_axi_txn t, const ref bit [7:0] b[bit [63:0]],
                                      ref bit [255:0] r[bit [63:0]]);
    bit [7:0] xb[bit [63:0]];
    while (early_done.size() > 0 && early_done_t[0] + 2 * wr_lat_max < $time) begin
      void'(early_done.pop_front());
      void'(early_done_t.pop_front());
    end
    foreach (kept_wr[i]) begin
      if (!races(kept_wr[i], t)) continue;
      kept_wr[i].to_bytes(xb);
      foreach (xb[a]) if (b.exists(a)) r[a][xb[a]] = 1'b1;
    end
    foreach (early_done[i]) begin
      if (early_done_t[i] <= t.t_addr || !races(early_done[i], t)) continue;
      early_done[i].to_bytes(xb);
      foreach (xb[a]) if (b.exists(a)) r[a][xb[a]] = 1'b1;
    end
  endfunction

  // Each strobed byte of write t may keep its value or take t's.
  protected function void make_unknown(aou_mem gold, aou_axi_txn t);
    bit [7:0] b[bit [63:0]];
    bit [255:0] ok;
    t.to_bytes(b);
    foreach (b[a]) begin
      if (gold == golden_remote)
        ok = unknown_remote.exists(a) ? unknown_remote[a] : 256'd1 << gold.read_byte(a);
      else
        ok = unknown_local.exists(a) ? unknown_local[a] : 256'd1 << gold.read_byte(a);
      ok[b[a]] = 1'b1;
      if (gold == golden_remote) unknown_remote[a] = ok;
      else unknown_local[a] = ok;
    end
  endfunction

  protected function bit is_unknown(aou_mem gold, bit [63:0] a);
    if (gold == golden_remote) return unknown_remote.exists(a);
    return unknown_local.exists(a);
  endfunction

  // v is a value unknown byte a may hold.
  protected function bit allowed(aou_mem gold, bit [63:0] a, bit [7:0] v);
    if (gold == golden_remote) return unknown_remote[a][v];
    return unknown_local[a][v];
  endfunction

  protected function void forget_unknown(aou_mem gold, aou_axi_txn t);
    bit [7:0] b[bit [63:0]];
    t.to_bytes(b);
    foreach (b[a]) begin
      if (gold == golden_remote) begin
        if (unknown_remote.exists(a)) unknown_remote.delete(a);
      end else if (unknown_local.exists(a)) begin
        unknown_local.delete(a);
      end
    end
  endfunction

  protected function void fail(string rule, string msg, aou_axi_txn t, string path);
    n_mismatch++;
    `uvm_error(get_type_name(), $sformatf("%s: %s %s: %s", rule, path, msg, t.convert2string()))
  endfunction

  protected function void check_txn(aou_axi_txn t, aou_mem gold, aou_mem actual, string path);
    bit data_chk = 1'b1;
    if (t.dir == AOU_AXI_WR) begin
      check_write(t, gold, actual, path);
      return;
    end
    if (gold == golden_remote && rd_filter != null && rd_filter.rd_data_unchecked(t)) begin
      data_chk = 1'b0;
      n_rd_nodata++;
    end
    check_read(t, gold, path, data_chk);
  endfunction

  protected function void check_write(aou_axi_txn t, aou_mem gold, aou_mem actual, string path);
    bit [1:0] exp = gold.txn_resp(t);
    bit apply = 1'b1;
    bit [7:0] b[bit [63:0]];
    bit [255:0] race[bit [63:0]];
    int unsigned bad = 0;
    bit [63:0] first_bad;
    if (t.data.size() != t.beats() || t.strb.size() != t.beats()) begin
      fail("AXI-S01", $sformatf("write has %0d data beats for len %0d", t.data.size(), t.len),
           t, path);
      return;
    end
    // On the bus at the AOU_SW_RESET request: lost or landed, whatever the response.
    if (t.reset_outstanding) begin
      n_reset_err++;
      make_unknown(gold, t);
      return;
    end
    if (exp != AOU_AXI_OKAY) begin
      n_err_resp++;
      if (t.bresp != exp)
        fail("AXI-S01", $sformatf("BRESP %0d, memory error region gives %0d", t.bresp, exp),
             t, path);
      apply = !t.lock || !gold.excl_supported(t.addr);
    end else if (t.lock && !gold.excl_supported(t.addr)) begin
      // No exclusive monitor there: the subordinate ignores AxLOCK (AXI4 A7.2.4).
      if (t.bresp != AOU_AXI_OKAY)
        fail("AXI-S01", $sformatf("exclusive write BRESP %0d where there is no exclusive monitor",
                                  t.bresp), t, path);
    end else if (t.lock) begin
      apply = (t.bresp == AOU_AXI_EXOKAY);
      if (t.bresp != AOU_AXI_OKAY && t.bresp != AOU_AXI_EXOKAY)
        fail("AXI-S01", $sformatf("exclusive write BRESP %0d", t.bresp), t, path);
    end else if (t.bresp != AOU_AXI_OKAY) begin
      fail("AXI-S01", $sformatf("BRESP %0d, expected OKAY", t.bresp), t, path);
    end
    if (!apply) return;
    t.to_bytes(b);
    if (track_landing && gold == golden_remote) begin
      if (t.t_done - t.t_addr > wr_lat_max) wr_lat_max = t.t_done - t.t_addr;
      race_values(t, b, race);
      keep(t, b);
    end
    gold.write_txn(t);
    forget_unknown(gold, t);
    // Bytes a racing write may overwrite: t's value or that write's.
    foreach (race[a]) begin
      race[a][b[a]] = 1'b1;
      unknown_remote[a] = race[a];
    end
    if (actual == null) return;
    foreach (b[a]) begin
      if (is_unknown(gold, a) ? !allowed(gold, a, actual.read_byte(a)) :
          actual.read_byte(a) != gold.read_byte(a)) begin
        if (bad == 0) first_bad = a;
        bad++;
      end
    end
    if (bad > 0)
      fail("AXI-S02", $sformatf("%0d written bytes differ, first at %0h: %0h, expected %0h",
                                bad, first_bad, actual.read_byte(first_bad),
                                gold.read_byte(first_bad)), t, path);
  endfunction

  // data_chk 0: every check but the comparison of the data with golden.
  protected function void check_read(aou_axi_txn t, aou_mem gold, string path, bit data_chk);
    bit [1:0] exp;
    bit [63:0] base;
    bit [7:0] got;
    bit reset_err = 1'b0;
    if (t.data.size() != t.beats() || t.rresp.size() != t.beats()) begin
      fail("AXI-S03", $sformatf("read has %0d data beats for len %0d", t.data.size(), t.len),
           t, path);
      return;
    end
    for (int unsigned i = 0; i < t.beats(); i++) begin
      if (t.reset_outstanding && t.rresp[i] == AOU_AXI_SLVERR) begin
        reset_err = 1'b1;
        continue;
      end
      exp = gold.beat_resp(t, i);
      if (exp != AOU_AXI_OKAY) begin
        n_err_resp++;
        if (t.rresp[i] != exp)
          fail("AXI-S03", $sformatf("beat %0d RRESP %0d, memory error region gives %0d", i,
                                    t.rresp[i], exp), t, path);
        continue;
      end
      // EXOKAY only for an exclusive read where the subordinate has a monitor.
      if (!(t.rresp[i] == AOU_AXI_OKAY ||
            (t.lock && gold.excl_supported(t.addr) && t.rresp[i] == AOU_AXI_EXOKAY))) begin
        fail("AXI-S03", $sformatf("beat %0d RRESP %0d, expected OKAY", i, t.rresp[i]), t, path);
        continue;
      end
      if (!data_chk) continue;
      base = t.beat_base(i);
      for (int unsigned l = t.lane_lo(i); l <= t.lane_hi(i); l++) begin
        got = t.data[i][8*l +: 8];
        if (is_unknown(gold, base + 64'(l))) begin
          if (allowed(gold, base + 64'(l), got)) continue;
          fail("AXI-S04", $sformatf({"beat %0d lane %0d (addr %0h) read %0h, neither its old ",
                                     "value %0h nor one a reset or racing write allows"}, i, l,
                                    base + 64'(l), got, gold.read_byte(base + 64'(l))), t, path);
          break;
        end
        if (got != gold.read_byte(base + 64'(l))) begin
          fail("AXI-S04", $sformatf("beat %0d lane %0d (addr %0h) read %0h, expected %0h", i, l,
                                    base + 64'(l), got, gold.read_byte(base + 64'(l))), t, path);
          break;
        end
      end
    end
    if (reset_err) n_reset_err++;
  endfunction

  protected function void compare_mem(aou_mem gold, aou_mem actual, string name);
    bit [63:0] all[$];
    bit seen[bit [63:0]];
    int unsigned bad = 0;
    if (actual == null) return;
    actual.get_written(all);
    gold.get_written(all);
    // A byte written in both memories is compared once.
    foreach (all[k]) seen[all[k]] = 1'b1;
    foreach (seen[a]) begin
      if (is_unknown(gold, a) ? !allowed(gold, a, actual.read_byte(a)) :
          actual.read_byte(a) != gold.read_byte(a)) begin
        if (bad < 8)
          `uvm_error(get_type_name(), $sformatf("AXI-S05: %s memory at %0h is %0h, expected %0h%s",
                                                name, a, actual.read_byte(a), gold.read_byte(a),
                                                is_unknown(gold, a) ?
                                                " or a value a reset or racing write allows" : ""))
        bad++;
      end
    end
    if (bad > 0) begin
      n_mismatch += bad;
      `uvm_error(get_type_name(), $sformatf("AXI-S05: %s memory differs from golden at %0d bytes",
                                            name, bad))
    end
  endfunction

  function void check_phase(uvm_phase phase);
    compare_mem(golden_remote, remote_mem, "remote");
    compare_mem(golden_local, local_mem, "local");
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info(get_type_name(), $sformatf({"local->remote %0d writes %0d reads; remote->local %0d ",
        "writes %0d reads; %0d at M ports; %0d error responses; %0d mismatches; ",
        "%0d aborted by reset; %0d on the bus at AOU_SW_RESET; %0d answered but not landed ",
        "at a reset; %0d unchecked; %0d reads' data not compared (early response)"},
        n_l2r_wr, n_l2r_rd, n_r2l_wr, n_r2l_rd, n_local_sub, n_err_resp, n_mismatch,
        n_aborted, n_reset_err, n_unlanded, n_unchecked, n_rd_nodata), UVM_LOW)
  endfunction
endclass
