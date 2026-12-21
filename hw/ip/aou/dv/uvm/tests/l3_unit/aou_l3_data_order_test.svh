// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The packer's order between WriteData and ReadData that wait together, with
// credit for all of it. A burst of WriteData on two RPs is queued first, then
// as much ReadData, then a ReadReq and a WriteResp:
// - by default the data leaves oldest first, all the WriteData and then the
//   ReadData;
// - with aou_packer_policy::data_alternate the two kinds leave in turn until
//   one runs out, and the rest of the other follows.
// Either way the request and the response go ahead of the data (bulk_last),
// and the messages of one RP and class stay in the order they were queued.
// An FDI reset drops the turn with the model's other state: whichever kind
// was sent last before the reset, the data order after it is that of a model
// that has sent nothing.
class aou_l3_data_order_test extends aou_l3_unit_base_test;
  `uvm_component_utils(aou_l3_data_order_test)

  localparam int unsigned N_WR = 12;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    one(1'b0, N_WR);
    one(1'b1, N_WR);
    one(1'b1, N_WR / 2);   // the ReadData runs out first
    one(1'b1, 2 * N_WR);   // the WriteData runs out first
    begin
      string fresh = after_reset("fresh", 0);
      string rd = after_reset("rd_last", 8);
      string wr = after_reset("wr_last", 5);
      expect_true(rd == fresh, $sformatf("reset after a ReadData: data order %s, fresh model %s",
                                         rd, fresh));
      expect_true(wr == fresh, $sformatf("reset after a WriteData: data order %s, fresh model %s",
                                         wr, fresh));
    end
    expect_true(chk.total() == 0, "no rule findings on legal layouts");
    phase.drop_objection(this);
  endtask

  function void one(bit alternate, int unsigned n_rd);
    aou_l3_cfg c = mk_cfg("tx");
    aou_l3_model tx;
    aou_msg sent[$];
    aou_msg got[$];
    int unsigned n_min, changes;
    string tag = $sformatf("%0d WriteData, %0d ReadData, %s", N_WR, n_rd,
                           alternate ? "in turn" : "oldest first");
    c.pol.set_dut_like();
    c.pol.wdata_first_pct = 0;
    c.pol.credit_only_flits = 1'b0;
    c.pol.data_alternate = alternate;
    tx = mk_model("tx", c);
    tx.lnk.state = AOU_LS_ENABLED;
    foreach (tx.crd.tx_cred[r, cc]) tx.crd.tx_cred[r][cc] = 1000;
    for (int unsigned i = 0; i < N_WR; i++) sent.push_back(data_msg(5, i % 2));
    for (int unsigned i = 0; i < n_rd; i++) sent.push_back(data_msg(8, 2 + i % 2));
    sent.push_back(rand_msg(1));
    sent.push_back(rand_msg(11));
    foreach (sent[i]) tx.send(sent[i]);
    while (tx.pk.has_work() && got.size() < sent.size()) begin
      aou_flit f = tx.pk.build();
      tx.post_tx(f);
      foreach (f.msgs[i]) got.push_back(f.msgs[i]);
    end
    expect_true(got.size() == sent.size(), $sformatf("%s: %0d messages sent", tag, got.size()));
    if (got.size() != sent.size()) return;
    expect_true(got[0] == sent[sent.size() - 2] && got[1] == sent[sent.size() - 1],
                {tag, ": the request and the response go ahead of the data"});
    // Per RP and class, the order of queueing.
    for (int rp = 0; rp < 4; rp++) begin
      aou_msg a[$] = sent.find(m) with (is_data(m) && int'(m.rp) == rp);
      aou_msg b[$] = got.find(m) with (is_data(m) && int'(m.rp) == rp);
      expect_true(a == b, $sformatf("%s: RP %0d data in the order queued", tag, rp));
    end
    for (int unsigned i = 3; i < got.size(); i++)
      if (got[i].msg_type != got[i-1].msg_type) changes++;
    n_min = (n_rd < N_WR) ? n_rd : N_WR;
    if (alternate) begin
      // The kind changes at every message while both wait: 2 x the shorter
      // kind - 1 times, and once more when the longer kind did not go first.
      expect_true(changes == 2 * n_min - 1 || changes == 2 * n_min,
                  $sformatf("%s: %0d changes of data kind", tag, changes));
    end else begin
      expect_true(changes == 1 && got[2].msg_type == AOU_MT_WDATAF,
                  $sformatf("%s: %0d changes of data kind, WriteData first", tag, changes));
    end
  endfunction

  // The order (W: WriteData, R: ReadData) in which a model with the kinds in
  // turn sends three WriteData and then three ReadData queued after an FDI
  // reset (aou_l3_model::recover). Before the reset it sent one data message
  // of kind `last_kind` (5 WriteData, 8 ReadData, 0 nothing and no reset).
  function string after_reset(string name, int unsigned last_kind);
    aou_l3_cfg c = mk_cfg(name);
    aou_l3_model tx;
    string s;
    c.pol.set_dut_like();
    c.pol.wdata_first_pct = 0;
    c.pol.credit_only_flits = 1'b0;
    c.pol.data_alternate = 1'b1;
    tx = mk_model(name, c);
    tx.lnk.state = AOU_LS_ENABLED;
    foreach (tx.crd.tx_cred[r, cc]) tx.crd.tx_cred[r][cc] = 1000;
    if (last_kind != 0) begin
      tx.send(data_msg(last_kind, 0));
      while (tx.pk.has_work()) tx.post_tx(tx.pk.build());
      tx.recover();
      tx.lnk.state = AOU_LS_ENABLED;
      foreach (tx.crd.tx_cred[r, cc]) tx.crd.tx_cred[r][cc] = 1000;
    end
    for (int unsigned i = 0; i < 3; i++) tx.send(data_msg(5, i % 2));
    for (int unsigned i = 0; i < 3; i++) tx.send(data_msg(8, 2 + i % 2));
    while (tx.pk.has_work() && s.len() < 6) begin
      aou_flit f = tx.pk.build();
      tx.post_tx(f);
      foreach (f.msgs[i]) s = {s, f.msgs[i].cred_class() == AOU_CC_RDATA ? "R" : "W"};
    end
    expect_true(s.len() == 6, $sformatf("%s: %0d of 6 data messages sent", name, s.len()));
    return s;
  endfunction

  function bit is_data(aou_msg m);
    return m.cred_class() inside {AOU_CC_WDATA, AOU_CC_RDATA};
  endfunction

  function aou_msg data_msg(int unsigned kind, int unsigned rp);
    aou_msg m = rand_msg(kind);
    m.rp = 2'(rp);
    return m;
  endfunction
endclass
