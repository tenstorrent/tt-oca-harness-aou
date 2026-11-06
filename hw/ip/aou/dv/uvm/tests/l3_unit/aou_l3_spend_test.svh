// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// A flit whose credited messages for one plane and class add up to more
// granules than the flit holds. A message is charged in full where it starts
// (AoU v0.8 6.1) and may run into the next flit (4.4), so 256-bit WriteData
// (8 granules) at G2, 1024-bit WriteData (30) at G10, 256-bit WriteDataFull
// (7) at G40 and 1024-bit WriteData (30) at G47 spend 75 granules of one
// plane's WriteData credit in one flit. Mixed data widths on one plane come
// from a remote RP width that differs from the DUT's.
//
// After the usual traffic, each die in turn (B on PL, then A on LP) sends
// `spend_rounds` such flits as four single-beat writes, the WriteData ahead of
// their WriteReqs. AOU_FDI_CHECKER must count every granule: had it lost part
// of a flit's spend, its credit counter would creep up by that much per flit
// and pass its capacity within the rounds (VIOL_CRD_OVERFLOW, AOU-R21).
// With +L3_SPEND_OVER=1 one such flit goes each way with only 60 granules of
// the plane's WriteData credit left (196 of the receiver's 256 hold WriteData
// whose WriteReqs are kept back) and regardless of credit: it overspends by
// 15, and the checker must report the underflow (AOU-R16) in each direction.
class aou_l3_spend_test extends aou_l3_unit_env_test;
  `uvm_component_utils(aou_l3_spend_test)

  localparam int unsigned START_G = 2;

  bit          over;
  int unsigned spend_rounds = 32;
  int unsigned uf_after_b;
  int unsigned uf_after_a;
  bit [63:0]   next_addr = 64'h0000_0003_0000_0000;
  bit [9:0]    next_id = 10'd16;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    int unsigned o = 0;
    super.build_phase(phase);
    void'($value$plusargs("L3_SPEND_OVER=%d", o));
    over = o != 0;
    if (over) begin
      spend_rounds = 1;
      chk.expect_rule("AOU-R16");
    end
  endfunction

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    bring_up();
    traffic();
    idle(50);
    for (int unsigned i = 0; i < spend_rounds; i++) dense_flit(b);
    idle(100);
    uf_after_b = chk.count("AOU-R16", "aou_fdi_chk_adapter");
    for (int unsigned i = 0; i < spend_rounds; i++) dense_flit(a);
    idle(100);
    uf_after_a = chk.count("AOU-R16", "aou_fdi_chk_adapter");
    if (!over) begin
      a.deactivate();
      b.wait_state(AOU_LS_DISABLED);
      idle(20);
    end
    phase.drop_objection(this);
  endtask

  // One single-beat write on RP field rp: its WriteReq and its WriteData.
  function aou_msg_wdata write1(aou_l3_agent x, bit [1:0] rp, bit [1:0] dl, bit full);
    int unsigned bus = aou_dl_bits(dl) / 8;
    aou_msg_wreq rq = aou_msg_wreq::type_id::create("rq");
    aou_msg_wdata w = aou_msg_wdata::type_id::create("w");
    rq.rp = rp;
    rq.id = next_id++;
    rq.size = 3'($clog2(bus));
    rq.len = 8'd0;
    rq.addr = next_addr;
    next_addr += 64'h1000;
    w.rp = rp;
    w.dlength = dl;
    w.set_full(full);
    w.data = rand1024();
    for (int unsigned j = 0; j < bus; j++) w.strb[j] = 1'b1;
    x.send(rq);
    x.send(w);
    return w;
  endfunction

  // One flit of four WriteData messages on the sender's plane 0, laid out as
  // in the header, then their WriteReqs.
  task dense_flit(aou_l3_agent x);
    bit [1:0]     dl[4] = '{2'd0, 2'd2, 2'd0, 2'd2};
    bit           full[4] = '{1'b0, 1'b0, 1'b1, 1'b0};
    bit [1:0]     rp = x.cfg.dest_rp[0];
    aou_msg_wdata w[4];
    int unsigned  spent = 0;
    string        tag = $sformatf("%s dense flit", x.get_name());
    x.cfg.pol.hold_wreq_rps[rp] = 1'b1;
    if (over) begin
      // 6 x 30 + 2 x 8 = 196 granules held at the receiver, 60 left.
      aou_msg_wdata f;
      for (int unsigned i = 0; i < 8; i++) f = write1(x, rp, (i < 6) ? 2'd2 : 2'd0, 1'b0);
      while (f.start_granule < 0) idle(1);
      idle(20);
    end
    x.cfg.pol.hold_credited = 1'b1;
    for (int unsigned i = 0; i < 4; i++) begin
      w[i] = write1(x, rp, dl[i], full[i]);
      w[i].ignore_credits = over;
    end
    x.cfg.pol.start_granule = int'(START_G);
    x.cfg.pol.hold_credited = 1'b0;
    x.model.kick();
    while (w[3].start_granule < 0) idle(1);
    x.cfg.pol.start_granule = -1;
    x.cfg.pol.hold_wreq_rps[rp] = 1'b0;
    x.model.kick();
    foreach (w[i]) spent += w[i].num_granules();
    expect_true(w[0].start_granule == int'(START_G) && w[3].start_granule == AOU_GRANULES - 1 &&
                w[0].start_flit == w[3].start_flit && spent == 75,
                $sformatf("%s: four WriteData at G%0d..G%0d of one flit, %0d granules", tag,
                          w[0].start_granule, w[3].start_granule, spent));
    idle(40);
  endtask

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (over) begin
      expect_true(uf_after_b > 0, "AOU_FDI_CHECKER reports B's overspent flit (PL)");
      expect_true(uf_after_a > uf_after_b, "AOU_FDI_CHECKER reports A's overspent flit (LP)");
      expect_true(chk.total() == chk.count("AOU-R16"),
                  $sformatf("only the underflow fires (%s)", chk.summary()));
    end else begin
      expect_true(chk.total() == 0, $sformatf("no rule findings (%s)", chk.summary()));
    end
  endfunction
endclass
