// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Directed check of the scoreboard's reset rule, with no bus: transactions are
// fed to the scoreboard directly. A reset_outstanding write is lost or landed
// whatever its response, and the bytes it addresses may then hold their old
// value or the write's, until a checked write; a reset_outstanding read may
// end with SLVERR beats (MAS 7.3.6 defines no response for it); anything else is still an error.
// A write answered early (MAS 3.7.1) that had not landed at the remote die when
// the core reset is lost or landed too (MAS 7.3.6); one seen landing stays checked.
// With landing reports a local write's bytes are compared when it lands, not at
// its B; without them, at its B. A write that never lands is reported at the end.
// The read filter (early response, MAS 3.7): a local read it names is checked
// for everything but its data; the remote die's reads and the local reads it
// does not name keep their data check. early_overlap() names a local read
// whose AR follows the B of a write still kept for its landing and that reads
// one of the bytes that write strobed.
// Each step expects an exact set of errors.
class aou_axi_sb_reset_test extends uvm_test implements aou_sb_rd_filter;
  `uvm_component_utils(aou_axi_sb_reset_test)

  localparam bit [63:0] BASE = 64'h0000_0002_0000_0000;

  aou_scoreboard           sb;
  aou_mem                  rmem;
  aou_mem                  lmem;
  aou_axi_selftest_catcher catcher;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    rmem = aou_mem::type_id::create("rmem");
    lmem = aou_mem::type_id::create("lmem");
    sb = aou_scoreboard::type_id::create("sb", this);
    sb.remote_mem = rmem;
    sb.local_mem = lmem;
    catcher = aou_axi_selftest_catcher::type_id::create("catcher");
    uvm_report_cb::add(null, catcher);
  endfunction

  // The read filter: every read on RP 1, local or not (the scoreboard asks only
  // for local reads).
  virtual function bit rd_data_unchecked(aou_axi_txn t);
    return t.rp == 1;
  endfunction

  // One 64-byte beat per line, full strobes for writes.
  protected function aou_axi_txn mk(aou_axi_dir_e dir, bit [63:0] addr, int unsigned beats = 1);
    aou_axi_txn t = aou_axi_txn::type_id::create("t");
    t.dir = dir;
    t.addr = addr;
    t.len = 8'(beats - 1);
    t.size = 3'd6;
    t.burst = AOU_AXI_INCR;
    if (dir == AOU_AXI_WR) begin
      t.fill_wdata(AOU_AXI_STRB_FULL);
    end else begin
      t.data = new[beats];
      t.rresp = new[beats];
      foreach (t.data[i])
        for (int unsigned l = 0; l < 64; l++)
          t.data[i][8*l +: 8] = rmem.read_byte(t.beat_base(i) + 64'(l));
    end
    return t;
  endfunction

  protected function void expect_rules(string step, int unsigned s01, int unsigned s02,
                                       int unsigned s03, int unsigned s04, int unsigned s05);
    int unsigned want[string];
    want["AXI-S01"] = s01;
    want["AXI-S02"] = s02;
    want["AXI-S03"] = s03;
    want["AXI-S04"] = s04;
    want["AXI-S05"] = s05;
    foreach (want[r]) begin
      int unsigned got = catcher.by_rule.exists(r) ? catcher.by_rule[r] : 0;
      if (got != want[r])
        `uvm_error(get_type_name(), $sformatf("%s: %0d %s errors, expected %0d", step, got, r,
                                              want[r]))
    end
  endfunction

  task run_phase(uvm_phase phase);
    aou_axi_txn w;
    aou_axi_txn r;
    bit [7:0] old_b;
    bit [7:0] new_b;
    bit [7:0] third;
    aou_axi_txn w2;
    aou_axi_txn l;
    aou_axi_txn x;
    phase.raise_objection(this);

    // Outstanding at the request, ended with SLVERR: aborted, bytes unknown.
    w = mk(AOU_AXI_WR, BASE);
    w.reset_outstanding = 1'b1;
    w.bresp = AOU_AXI_SLVERR;
    sb.write_local_mgr(w);
    old_b = rmem.read_byte(BASE);
    new_b = w.data[0][7:0];
    third = 8'(old_b + 1) == new_b ? 8'(old_b + 2) : 8'(old_b + 1);
    // A later read may see the old value, or the new one.
    sb.write_local_mgr(mk(AOU_AXI_RD, BASE));
    rmem.write_byte(BASE, new_b);
    sb.write_local_mgr(mk(AOU_AXI_RD, BASE));
    expect_rules("SLVERR write outstanding at the request", 0, 0, 0, 0, 0);
    // Neither value: an error.
    rmem.write_byte(BASE, third);
    sb.write_local_mgr(mk(AOU_AXI_RD, BASE));
    expect_rules("third value in an unknown byte", 0, 0, 0, 1, 0);
    // A checked write defines the bytes again.
    w = mk(AOU_AXI_WR, BASE);
    w.bresp = AOU_AXI_OKAY;
    rmem.write_txn(w);
    sb.write_local_mgr(w);
    rmem.write_byte(BASE, w.data[0][7:0] + 8'd1);
    sb.write_local_mgr(mk(AOU_AXI_RD, BASE));
    rmem.write_byte(BASE, w.data[0][7:0]);
    expect_rules("rewritten byte is checked again", 0, 0, 0, 2, 0);

    // SLVERR on a transaction issued after the reset stays an error.
    w = mk(AOU_AXI_WR, BASE + 64'h100);
    w.bresp = AOU_AXI_SLVERR;
    rmem.write_txn(w);
    sb.write_local_mgr(w);
    expect_rules("SLVERR write after the reset", 1, 0, 0, 2, 0);

    // A read outstanding at the request: OKAY beats are checked, SLVERR beats
    // are not; issued later, SLVERR is an error.
    r = mk(AOU_AXI_RD, BASE + 64'h200, 2);
    r.reset_outstanding = 1'b1;
    r.rresp[1] = AOU_AXI_SLVERR;
    sb.write_local_mgr(r);
    expect_rules("SLVERR read outstanding at the request", 1, 0, 0, 2, 0);
    r = mk(AOU_AXI_RD, BASE + 64'h200, 2);
    r.reset_outstanding = 1'b1;
    r.rresp[1] = AOU_AXI_SLVERR;
    r.data[0][7:0] = r.data[0][7:0] + 8'd1;
    sb.write_local_mgr(r);
    expect_rules("bad OKAY beat of an outstanding read", 1, 0, 0, 3, 0);
    r = mk(AOU_AXI_RD, BASE + 64'h200, 2);
    r.rresp[1] = AOU_AXI_SLVERR;
    sb.write_local_mgr(r);
    expect_rules("SLVERR read after the reset", 1, 0, 1, 3, 0);
    // DECERR is not what a reset may return.
    r = mk(AOU_AXI_RD, BASE + 64'h200);
    r.reset_outstanding = 1'b1;
    r.rresp[0] = AOU_AXI_DECERR;
    sb.write_local_mgr(r);
    expect_rules("DECERR read outstanding at the request", 1, 0, 2, 3, 0);

    // Outstanding at the request and ended OKAY (an early response, 7.2.5):
    // lost or landed, so the memory may hold either value.
    w = mk(AOU_AXI_WR, BASE + 64'h300);
    w.reset_outstanding = 1'b1;
    w.bresp = AOU_AXI_OKAY;
    rmem.write_txn(w);
    sb.write_local_mgr(w);
    sb.write_local_mgr(mk(AOU_AXI_RD, BASE + 64'h300));
    w = mk(AOU_AXI_WR, BASE + 64'h340);
    w.reset_outstanding = 1'b1;
    w.bresp = AOU_AXI_OKAY;
    sb.write_local_mgr(w);
    sb.write_local_mgr(mk(AOU_AXI_RD, BASE + 64'h340));
    rmem.write_txn(w);
    expect_rules("OKAY write outstanding at the request", 1, 0, 2, 3, 0);

    // Answered early, then lost by a core reset before reaching the remote
    // die: two overlapping writes (the remote memory has neither, which is no
    // error at their B) and one beside them seen landing.
    sb.track_landing = 1'b1;
    old_b = rmem.read_byte(BASE + 64'h600);
    w = mk(AOU_AXI_WR, BASE + 64'h600);
    w.bresp = AOU_AXI_OKAY;
    sb.write_local_mgr(w);
    w2 = mk(AOU_AXI_WR, BASE + 64'h600);
    w2.bresp = AOU_AXI_OKAY;
    sb.write_local_mgr(w2);
    l = mk(AOU_AXI_WR, BASE + 64'h640);
    l.bresp = AOU_AXI_OKAY;
    rmem.write_txn(l);
    sb.write_local_mgr(l);
    sb.landed(l);
    expect_rules("writes answered early", 1, 0, 2, 3, 0);
    // A write answered early is compared where it lands: wrong data there is
    // an error.
    x = mk(AOU_AXI_WR, BASE + 64'h680);
    x.bresp = AOU_AXI_OKAY;
    sb.write_local_mgr(x);
    rmem.write_txn(x);
    rmem.write_byte(BASE + 64'h680, 8'(x.data[0][7:0] + 1));
    sb.landed(x);
    rmem.write_byte(BASE + 64'h680, x.data[0][7:0]);
    expect_rules("write compared where it landed", 1, 1, 2, 3, 0);
    sb.reset_flush();
    sb.track_landing = 1'b0;
    // Without landing reports a write is compared at its B: this one reaches
    // the memory only after it, so it is an error.
    x = mk(AOU_AXI_WR, BASE + 64'h6c0);
    x.bresp = AOU_AXI_OKAY;
    sb.write_local_mgr(x);
    rmem.write_txn(x);
    // The lost writes' bytes may hold the old value or either write's.
    sb.write_local_mgr(mk(AOU_AXI_RD, BASE + 64'h600));
    rmem.write_txn(w);
    sb.write_local_mgr(mk(AOU_AXI_RD, BASE + 64'h600));
    rmem.write_txn(w2);
    sb.write_local_mgr(mk(AOU_AXI_RD, BASE + 64'h600));
    expect_rules("bytes of writes lost by the reset", 1, 2, 2, 3, 0);
    third = 8'(old_b + 1);
    while (third == w.data[0][7:0] || third == w2.data[0][7:0] || third == old_b) third++;
    rmem.write_byte(BASE + 64'h600, third);
    sb.write_local_mgr(mk(AOU_AXI_RD, BASE + 64'h600));
    rmem.write_byte(BASE + 64'h600, old_b);
    // The landed write's bytes are still checked.
    rmem.write_byte(BASE + 64'h640, 8'(l.data[0][7:0] + 1));
    sb.write_local_mgr(mk(AOU_AXI_RD, BASE + 64'h640));
    rmem.write_byte(BASE + 64'h640, l.data[0][7:0]);
    expect_rules("third value, and a landed write after the reset", 1, 2, 2, 5, 0);

    // Read filter: wrong data on a named local read is not an error, a wrong
    // response still is; wrong data on another RP or from the remote die is.
    sb.rd_filter = this;
    r = mk(AOU_AXI_RD, BASE + 64'h700);
    r.rp = 1;
    r.data[0][7:0] = r.data[0][7:0] + 8'd1;
    sb.write_local_mgr(r);
    r = mk(AOU_AXI_RD, BASE + 64'h700);
    r.rp = 1;
    r.data[0][7:0] = r.data[0][7:0] + 8'd1;
    r.rresp[0] = AOU_AXI_DECERR;
    sb.write_local_mgr(r);
    r = mk(AOU_AXI_RD, BASE + 64'h700);
    r.data[0][7:0] = r.data[0][7:0] + 8'd1;
    sb.write_local_mgr(r);
    r = mk(AOU_AXI_RD, BASE + 64'h700);
    r.rp = 1;
    r.local_side = 1'b0;
    for (int unsigned b = 0; b < 64; b++)
      r.data[0][8*b +: 8] = lmem.read_byte(BASE + 64'h700 + 64'(b));
    r.data[0][7:0] = r.data[0][7:0] + 8'd1;
    sb.write_remote(r);
    sb.rd_filter = null;
    expect_rules("read filter", 1, 2, 3, 7, 0);

    // End of test: one unknown byte holds a third value (AXI-S05 per byte and
    // a summary); its neighbour holds the new value.
    w = mk(AOU_AXI_WR, BASE + 64'h400);
    w.reset_outstanding = 1'b1;
    w.bresp = AOU_AXI_SLVERR;
    sb.write_local_mgr(w);
    rmem.write_byte(BASE + 64'h401, w.data[0][15:8]);
    old_b = rmem.read_byte(BASE + 64'h400);
    third = 8'(old_b + 1) == w.data[0][7:0] ? 8'(old_b + 2) : 8'(old_b + 1);
    rmem.write_byte(BASE + 64'h400, third);

    // A remote-die write the env aborted (reset_flush): the local memory may
    // keep the old value or take the new one.
    w = mk(AOU_AXI_WR, BASE + 64'h500);
    w.local_side = 1'b0;
    sb.abort(w);
    lmem.write_byte(BASE + 64'h500, w.data[0][7:0]);

    // A write kept for its landing that never lands, with no reset after it:
    // reported at the end of the test, even though the memory holds its bytes.
    sb.track_landing = 1'b1;
    w = mk(AOU_AXI_WR, BASE + 64'h800);
    w.bresp = AOU_AXI_OKAY;
    rmem.write_txn(w);
    sb.write_local_mgr(w);

    // early_overlap() (early response rule): a read whose AR follows the B of
    // a write still kept for its landing and reads one of its strobed bytes
    // overlaps it; an AR in the B's cycle, a read beside the write or of a
    // byte it did not strobe, and a read after it landed do not.
    w2 = mk(AOU_AXI_WR, BASE + 64'h900);
    w2.bresp = AOU_AXI_OKAY;
    w2.strb[0] = 128'h1;
    w2.t_done = 10;
    sb.write_local_mgr(w2);
    expect_overlap("read of the strobed byte", BASE + 64'h900, 3'd0, 20, 1'b1);
    expect_overlap("burst over the write", BASE + 64'h8c0, 3'd6, 20, 1'b1, 2);
    expect_overlap("AR in the B's cycle", BASE + 64'h900, 3'd0, 10, 1'b0);
    expect_overlap("byte the write did not strobe", BASE + 64'h901, 3'd0, 20, 1'b0);
    expect_overlap("read beside the write", BASE + 64'h940, 3'd6, 20, 1'b0);
    rmem.write_txn(w2);
    sb.landed(w2);
    expect_overlap("read after the write landed", BASE + 64'h900, 3'd0, 20, 1'b0);
    phase.drop_objection(this);
  endtask

  protected function void expect_overlap(string step, bit [63:0] addr, bit [2:0] size, time t_ar,
                                         bit exp, int unsigned beats = 1);
    aou_axi_txn r = mk(AOU_AXI_RD, addr, beats);
    r.size = size;
    r.t_addr = t_ar;
    if (sb.early_overlap(r) != exp)
      `uvm_error(get_type_name(), $sformatf("early_overlap, %s: %0b, expected %0b", step, !exp,
                                            exp))
  endfunction

  function void report_phase(uvm_phase phase);
    expect_rules("end of test", 1, 3, 3, 7, 2);
    if (sb.n_reset_err != 6 || sb.n_aborted != 1 || sb.n_unlanded != 2 || sb.n_rd_nodata != 2)
      `uvm_error(get_type_name(), $sformatf({"%0d on the bus at AOU_SW_RESET, %0d aborted, ",
          "%0d not landed, %0d reads' data not compared; expected 6, 1, 2, 2"},
          sb.n_reset_err, sb.n_aborted, sb.n_unlanded, sb.n_rd_nodata))
  endfunction
endclass
