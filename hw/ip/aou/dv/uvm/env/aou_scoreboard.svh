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
// every write it applies the strobed bytes to golden in response order and
// checks the response, and checks that the real memory holds the written
// bytes once the write has reached it (AXI-S02): at its B, or, while
// track_landing is set, for a local write when landed() reports it executed at
// the remote die, which for a write answered early (MAS 3.7) comes after its
// B; a kept write that never lands by the end of the test is reported too.
// For every read it checks each beat's response and, for OKAY/EXOKAY beats,
// every active lane against golden. At the end the real and golden memories
// must agree on every written byte (AXI-S05).
//
// Given-up path (aou_t1_env::give_up(), aou_unjudged). A byte a local
// subordinate writes on a given-up M port before the next core reset
// (unjudged_write()), or a local manager writes through a given-up S port, may
// hold any value at the end, and in a read, until a checked write defines it
// again. A transaction of a given-up path (an S port's own, or a remote
// manager's towards a given-up M port) that breaks a rule here is only logged.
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
// not check what it returns. That applies only where the race can happen: a
// local read whose AR came after the B of an overlapping local write (on any
// RP) that had not landed at the remote die by then. early_overlap() answers
// that at the AR from the writes kept for their landing, and the env's
// rd_filter names those reads when they complete. For them the scoreboard
// checks everything but the data: the beat count, each beat's response, and,
// at the end, that every write reached the remote memory. Every other read,
// on an RP with early response on or not, keeps its data check, and so do the
// remote die's reads of the local memory (nothing answers them early).
// The relaxation is for reads only: every write is compared strictly, each
// when it has landed, and in response order at the end. If the remote die ends
// with an earlier write's data on top of a later overlapping write answered
// after it, that is reported (AXI-S02, AXI-S05).
//
// Early response and remote errors (MAS 3.7.3). A local write the DUT answers
// early gets OKAY on B even where the remote memory gives an error: the early
// OKAY is the manager's only response, and the DUT reports the remote error by
// INT_EARLY_RESP_ERR and the WRITE_EARLY_RESPONSE_RPn capture instead, which
// the early response checker predicts and checks. `early` names those writes
// (null: none is answered early). Their bytes in the error region are not
// written, as for any write the region refuses.
class aou_scoreboard extends uvm_scoreboard implements aou_axi_unjudged_wr;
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
  int unsigned n_err_early;   // remote errors of writes answered early (OKAY on B, MAS 3.7.3)
  int unsigned n_mismatch;
  int unsigned n_aborted;     // ended by a reset before their response (abort())
  int unsigned n_reset_err;   // reset_outstanding: writes (lost or landed), reads with SLVERR
  int unsigned n_unchecked;   // in an add_unchecked() window
  int unsigned n_unlanded;    // answered but not landed at a core reset (reset_flush())
  int unsigned n_rd_nodata;   // local reads whose data rd_filter excluded (an unlanded early write)

  // Set by the env when a checker reports remote completions through landed()
  // (the early response checker; only built when early response may be on):
  // local writes are then compared with the remote memory at their landing.
  bit track_landing = 1'b0;

  // Local reads whose data is not compared with golden (early response rule,
  // header: those early_overlap() named at their AR); null: every read's data
  // is compared.
  aou_sb_rd_filter rd_filter;

  // Local writes the DUT answers early (MAS 3.7; header): OKAY on B whatever
  // the remote region gives. null: every write gets the region's response.
  aou_sb_early_resp early;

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
  // strobed byte could hold before it (bit v set: v is allowed) and the value
  // the remote memory must hold once it lands.
  protected aou_axi_txn  kept_wr[$];
  protected int unsigned kept_key[$];
  protected bit [255:0]  kept_old[int unsigned][bit [63:0]];
  protected bit [7:0]    kept_exp[int unsigned][bit [63:0]];
  protected bit [63:0]   kept_lo[int unsigned];   // the write's byte span (early_overlap())
  protected bit [63:0]   kept_hi[int unsigned];
  protected int unsigned kept_next;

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
    if (t.dir == AOU_AXI_WR && aou_unjudged::off(AOU_UJ_S, t.rp)) any_value(golden_remote, t);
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
    if (t.dir == AOU_AXI_WR && aou_unjudged::off(AOU_UJ_M_PEER, t.rp)) any_value(golden_local, t);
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

  // Test intent: a local subordinate executed write t on an M port a test has
  // given up on until the next core reset (aou_t1_env::give_up()). What
  // the DUT sends there is undefined, so each byte t wrote may hold any value
  // until a checked write defines it again.
  virtual function void unjudged_write(aou_axi_txn t);
    any_value(golden_local, t);
  endfunction

  // Each byte write t addresses may hold any value until a checked write
  // defines it again.
  protected function void any_value(aou_mem gold, aou_axi_txn t);
    bit [7:0] b[bit [63:0]];
    t.to_bytes(b);
    foreach (b[a]) begin
      if (gold == golden_remote) unknown_remote[a] = '1;
      else unknown_local[a] = '1;
    end
  endfunction

  // The local write t completed at the remote die: the remote memory must now
  // hold its bytes, and it is no longer at risk from a reset.
  function void landed(aou_axi_txn t);
    bit [7:0] e[bit [63:0]];
    foreach (kept_wr[i]) begin
      if (kept_wr[i] != t) continue;
      e = kept_exp[kept_key[i]];
      if (remote_mem != null) cmp_written(t, e, remote_mem, "local->remote", "where it landed");
      kept_old.delete(kept_key[i]);
      kept_exp.delete(kept_key[i]);
      kept_lo.delete(kept_key[i]);
      kept_hi.delete(kept_key[i]);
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
    kept_exp.delete();
    kept_lo.delete();
    kept_hi.delete();
    aou_axi_overlap::close_all();
  endfunction

  // Early response rule (header): local read rd, whose AR was accepted at
  // rd.t_addr, reads a byte that a local write answered before then (its B)
  // writes and that write had not landed at the remote die by then. Only
  // writes kept for their landing qualify; a write answered after it landed
  // stops being kept in the cycle of its B, so it never does. Kept writes are
  // bounded by the writes in flight; the bytes are compared only for a write
  // whose span overlaps the read's.
  function bit early_overlap(aou_axi_txn rd);
    bit [63:0] lo, hi, base;
    int unsigned k;
    if (kept_wr.size() == 0) return 1'b0;
    rd.span(lo, hi);
    foreach (kept_wr[i]) begin
      k = kept_key[i];
      if (kept_wr[i].t_done >= rd.t_addr || !kept_exp.exists(k) || hi < kept_lo[k] ||
          lo > kept_hi[k])
        continue;
      for (int unsigned b = 0; b < rd.beats(); b++) begin
        base = rd.beat_base(b);
        for (int unsigned l = rd.lane_lo(b); l <= rd.lane_hi(b); l++)
          if (kept_exp[k].exists(base + 64'(l))) return 1'b1;
      end
    end
    return 1'b0;
  endfunction

  // Keeps local write t, about to be applied to golden, until it lands.
  protected function void keep(aou_axi_txn t, const ref bit [7:0] b[bit [63:0]]);
    foreach (b[a])
      kept_old[kept_next][a] = unknown_remote.exists(a) ? unknown_remote[a] :
                               256'd1 << golden_remote.read_byte(a);
    t.span(kept_lo[kept_next], kept_hi[kept_next]);
    kept_wr.push_back(t);
    kept_key.push_back(kept_next);
    kept_next++;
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

  // A local manager's transaction belongs to its S port, a remote manager's to
  // the plane of the M port it targets; either may be given up (aou_unjudged).
  protected function void fail(string rule, string msg, aou_axi_txn t, string path);
    aou_uj_path_e p = path == "local->remote" ? AOU_UJ_S : AOU_UJ_M_PEER;
    if (!aou_unjudged::off(p, t.rp)) n_mismatch++;
    `AOU_UJ_RULE_ERROR(rule, p, t.rp, $sformatf("%s: %s %s: %s", rule, path, msg,
                                                t.convert2string()))
  endfunction

  // One evaluation of rule on t for the rule ledger, while its path is judged.
  protected function void judged(string rule, aou_axi_txn t, string path);
    if (!aou_unjudged::off(path == "local->remote" ? AOU_UJ_S : AOU_UJ_M_PEER, t.rp))
      aou_rule_log::check(rule, get_type_name());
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
    judged("AXI-S01", t, path);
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
    if (exp != AOU_AXI_OKAY && gold == golden_remote && early != null &&
        early.answered_early(t)) begin
      // MAS 3.7.3: the error goes to the interrupt and the capture, not to B.
      n_err_early++;
      if (t.bresp != AOU_AXI_OKAY)
        fail("AXI-S01", $sformatf({"BRESP %0d for a write answered early, expected OKAY (the ",
                                   "region's error %0d is reported by INT_EARLY_RESP_ERR)"},
                                  t.bresp, exp), t, path);
    end else if (exp != AOU_AXI_OKAY) begin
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
    if (track_landing && gold == golden_remote) keep(t, b);
    gold.write_txn(t);
    forget_unknown(gold, t);
    foreach (b[a]) b[a] = gold.read_byte(a);
    // A kept write is compared when it lands (landed()).
    if (track_landing && gold == golden_remote) kept_exp[kept_key[$]] = b;
    else if (actual != null) cmp_written(t, b, actual, path, "at B");
  endfunction

  // AXI-S02: memory actual holds value exp[a] at each byte a write t wrote. Not
  // while a later write to the same bytes is in flight (aou_axi_overlap).
  protected function void cmp_written(aou_axi_txn t, bit [7:0] exp[bit [63:0]], aou_mem actual,
                                      string path, string at);
    int unsigned bad = 0;
    bit [63:0] first_bad;
    if (aou_axi_overlap::is_open(t.local_side, t.addr)) return;
    judged("AXI-S02", t, path);
    foreach (exp[a]) begin
      if (actual.read_byte(a) != exp[a]) begin
        if (bad == 0) first_bad = a;
        bad++;
      end
    end
    if (bad > 0)
      fail("AXI-S02", $sformatf("%0d written bytes differ %s, first at %0h: %0h, expected %0h",
                                bad, at, first_bad, actual.read_byte(first_bad), exp[first_bad]),
           t, path);
  endfunction

  // data_chk 0: every check but the comparison of the data with golden.
  protected function void check_read(aou_axi_txn t, aou_mem gold, string path, bit data_chk);
    bit [1:0] exp;
    bit [63:0] base;
    bit [7:0] got;
    bit reset_err = 1'b0;
    judged("AXI-S03", t, path);
    if (data_chk) judged("AXI-S04", t, path);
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
                                     "value %0h nor an aborted write's"}, i, l, base + 64'(l),
                                    got, gold.read_byte(base + 64'(l))), t, path);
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
    aou_rule_log::check("AXI-S05", get_type_name(), seen.size());
    foreach (seen[a]) begin
      if (is_unknown(gold, a) ? !allowed(gold, a, actual.read_byte(a)) :
          actual.read_byte(a) != gold.read_byte(a)) begin
        if (bad < 8)
          `uvm_error(get_type_name(), $sformatf("AXI-S05: %s memory at %0h is %0h, expected %0h%s",
                                                name, a, actual.read_byte(a), gold.read_byte(a),
                                                is_unknown(gold, a) ?
                                                " or an aborted write's value" : ""))
        bad++;
      end
    end
    if (bad > 0) begin
      n_mismatch += bad;
      aou_rule_log::fire("AXI-S05", get_type_name());
      `uvm_error(get_type_name(), $sformatf("AXI-S05: %s memory differs from golden at %0d bytes",
                                            name, bad))
    end
  endfunction

  // A write still kept at the end never landed at the remote die: every reset
  // empties the list (reset_flush()) and the test drains its traffic before it
  // ends, so the DUT answered it and then dropped it, or the remote die ran it
  // under another ID or address. Reported per write (AXI-S02). A local manager
  // waits for the landing of each such write, so a test that gave up its
  // traffic after reporting a hang may end with some; they are reported too,
  // as what the hang left behind.
  protected function void check_unlanded();
    foreach (kept_wr[i]) begin
      if (i < 8) fail("AXI-S02", "write never landed at the remote die", kept_wr[i],
                      "local->remote");
      else n_mismatch++;
    end
    if (kept_wr.size() > 8)
      `uvm_error(get_type_name(), $sformatf("AXI-S02: %0d writes never landed at the remote die",
                                            kept_wr.size()))
  endfunction

  function void check_phase(uvm_phase phase);
    check_unlanded();
    compare_mem(golden_remote, remote_mem, "remote");
    compare_mem(golden_local, local_mem, "local");
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info(get_type_name(), $sformatf({"local->remote %0d writes %0d reads; remote->local %0d ",
        "writes %0d reads; %0d at M ports; %0d error responses; %0d remote errors answered ",
        "early (OKAY); %0d mismatches; ",
        "%0d aborted by reset; %0d on the bus at AOU_SW_RESET; %0d answered but not landed ",
        "at a reset; %0d unchecked; %0d reads' data not compared (early response)"},
        n_l2r_wr, n_l2r_rd, n_r2l_wr, n_r2l_rd, n_local_sub, n_err_resp, n_err_early, n_mismatch,
        n_aborted, n_reset_err, n_unlanded, n_unchecked, n_rd_nodata), UVM_LOW)
  endfunction
endclass
