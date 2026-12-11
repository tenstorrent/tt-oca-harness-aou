// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// AXI ID mismatch on both sides, on every RP (plan 9.9-9.12, 19.7, 19.8;
// MAS software-operation 7.2.2, interrupts-errors 4).
//
// The stimulus is illegal on purpose: AXI4 forbids a response with nothing
// outstanding, and the AoU spec defines no reaction to one from the remote
// die. Only what MAS 7.2.2 defines is checked: detection and reporting
// (status, captured ID, interrupt, mask, write-1 clear). How the DUT handles
// the stray response itself (taking or holding it, counting it) is undefined
// and not checked; a scenario it leaves unrecoverable ends with a hard reset.
// mgr: with nothing outstanding, the local subordinate on RP r's M port
// returns a B, then a one-beat R, whose ID matches no request. The DUT must
// set ERROR_INFO_RPr SPLIT_BID/RID_MISMATCH_ERR with the ID in the INFO field
// and raise INT_MI0_ID_MISMATCH. While the error is set the DUT blocks TX
// credited traffic (owners' containment, 937a8a8/#26); software clears it with
// write 1, which releases the block. The orphan stays on the M port until
// taken (AXI4 forbids withdrawing it): when the DUT takes it, the error is
// cleared and traffic goes on; when it doesn't, the error would re-set after
// every clear, so the status is checked without the clear and the scenario
// ends with I_RESETN/I_PRESETN, the only legal way to end it.
// sub: the remote die sends a WriteResp, then a ReadData, for no request of
// RP r. AXI_SLV_ID_MISMATCH_EN is set while the activation FSM is still
// DISABLED (MAS 7.2.2). With the checker enabled the DUT keeps the stray
// response off the S port, sets AXI_SLV_BID/RID_MISMATCH_ERR with the ID and
// raises INT_SI0_ID_MISMATCH. With the checker disabled nothing is detected:
// the stray response goes out on the S port, where the bench's manager
// rejects it as a response with nothing outstanding, and SLV_TR_COMPLETE
// stays low afterwards. The owners have not defined that handling, so there
// is no +slv_en=0 scenario in the lists.
// With +mask=1 the interrupt mask is set first: the status bit is still set
// but the interrupt stays low until the mask is cleared (interrupt = status &
// ~mask: the mask only suppresses the interrupt signal, MAS 7.2.2). Write 1
// clears the error, its INFO and the interrupt.
// Before each M-port orphan software reads the RP's ERROR_INFO, which must
// show no mismatch yet. When the DUT does not take the orphan, software still
// clears the error with write 1 before the hard reset: the response stays
// presented and is never accepted, so the bit is set again after the clear
// (MAS software-operation, AXI ID Mismatch Error: "the error bit is set again
// after every W1C").
// With +detect_only=1 (M port only), after the orphan it checks the status,
// INFO, interrupt and mask, then always ends the scenario with a hard reset instead
// of the write-1 clear and more traffic.
// Before the write-1 clear (or the reset) that ends an M-port mismatch, traffic
// is started and left +blk_hold cycles (default 1000) with the error still set,
// so aou_t1_crd_block_chk (T1-E20) sees credited messages waiting on the block;
// they complete after the clear, or end with the reset. Before a clear the
// orphan has been taken and traffic runs both ways; before a reset the orphan
// may still be presented, so only the local managers issue. +blk_txns (default 8 per RP and direction,
// 0: none) sets the amount.
// With +inflight=1, each stray response arrives while real traffic is outstanding
// on the same port, so detection must come from comparing IDs, not from an idle
// port. Before activation every RP's MAX_AWBURSTLEN and MAX_ARBURSTLEN are set
// to +split, 1 (two beats) or 31 (32 beats); each seed draws one of the two
// unless +split is given. The in-flight requests ask for 16 to 32 beats (the
// bench caps a wider remote die's bursts lower, aou_t1_env_cfg::cap_m_lens()):
// with the two-beat limit the DUT splits every one of them on its M port; with
// the 32-beat limit it splits none while the remote die is no wider than the RP
// (the limit counts M-port beats, so a long request from a wider remote die can
// still be split). Each in-flight batch opens with one write and then one read,
// so both directions are always in flight; the rest of its requests draw their
// direction at random. mgr: the remote die issues
// writes and reads to RP r's M port, whose subordinate holds back its responses
// until at least one write and one read wait for theirs; the orphan's ID is one the
// in-flight traffic never uses (stray_id()). A stray response means the subordinate
// no longer tracks its transactions. MAS 7.2.2 defines detection, the captured ID,
// the interrupt and the TX hold; it does not say what becomes of the RP's
// outstanding transactions, and the recovery it names (for a stray with nothing
// outstanding) is a reset of the subordinate and AOU_CORE. So from the stray to
// that reset the bench does not judge RP r's in-flight traffic: just before the
// orphan it stops that traffic and ends it as aborted (stop_traffic(); it is the
// only traffic running then) and gives up on the RP until the reset
// (aou_t1_env::give_up_m_port(): a response for RP r that answers no request is
// dropped and logged, the M port's Axi4PC is held, the remote die's ReadData
// size rule skips the RP's ReadData, the manager-side completion-status rules
// stand down). Every per-RP check stays on for the other
// RPs; the completion-status rules judge one bit (MST_TR_COMPLETE) for all M
// ports, so they stand down for every RP until the reset. Once the orphan is
// taken, the status, INFO and interrupt are checked; traffic on every other path
// (local managers on every RP, the remote die to the other RPs' M ports) is left
// waiting on the TX block and must complete with correct data after the write-1
// clear, which must clear the status. Then the held responses go to the DUT,
// unjudged, and +blk_hold cycles later recovery follows: AOU_SW_RESET, which
// resets the local AXI agents with the DUT's AXI ports (the subordinate
// included), then re-activation, and new traffic on every RP must complete
// correctly with no mismatch reported.
// Three DUT behaviours are seen in that unjudged window: after the held
// responses are released the DUT reports a second ID mismatch on the RP (the
// interrupt rises again, although every released response answers a real
// request); after a ReadData stray it usually sends the remote die one ReadData
// that answers no request (the remote die's manager drops and logs it); and on
// some seeds a ReadData's size fits a different read on its ID than the oldest
// one outstanding. All fall under the policy above: what the DUT does after this
// error is not specified,
// and the recovery is the software reset. The second interrupt also keeps the
// TX-hold window open, which pauses the progress check until the reset; with the
// interrupt masked nothing tells the bench of that hold, so +mask=1 is not
// supported with +inflight=1.
// sub: the local manager on RP r issues writes and reads to the remote die, which
// holds back its responses until at least one of each waits; then the stray
// response arrives, and after its checks and clear the held responses go and the
// traffic must complete with no further mismatch. +inflight_txns (default 16,
// at least 2 for the guaranteed write and read) sets the requests per RP. The
// in-flight scenarios run one side at a time: +inflight=1 is not supported
// with +side=all, nor with +mask=1, +slv_en=0, +detect_only=1 or
// an +inflight_txns below 2, and the test stops at once with a fatal error
// if given one.
// Knobs: +side=all|mgr|sub +kind=all|b|r +mask=0|1 +slv_en=0|1 +detect_only=0|1
// and +blk_hold=<cycles> +blk_txns=<n> +inflight=0|1 +split=<n> +inflight_txns=<n>.
class aou_id_mismatch_vseq extends aou_err_base_vseq;
  `uvm_object_utils(aou_id_mismatch_vseq)

  bit masked;
  bit slv_en;
  bit detect_only;
  bit inflight;
  string side;
  bit ok_last;      // the last check_and_clear() saw what it expected
  int unsigned accept_wait = 500;
  // Traffic left waiting on the M-port mismatch block before its clear.
  protected bit load_before_clear;
  // Responses the bench holds back to keep traffic in flight (+inflight).
  protected aou_axi_sub_driver held_drv;
  protected bit held_remote;
  // +inflight M port: the traffic left on the block avoids the remote plane
  // given up on (-1: none).
  protected int skip_plane = -1;
  // +split, or this seed's draw (+inflight).
  protected int split_len;
  // Requests per RP in an in-flight batch (+inflight_txns).
  protected int inflight_txns;

  function new(string name = "aou_id_mismatch_vseq");
    super.new(name);
  endfunction

  task body();
    string kind = arg_str("kind", "all");
    side = arg_str("side", "all");
    masked = arg_int("mask", 0) != 0;
    slv_en = arg_int("slv_en", 1) != 0;
    detect_only = arg_int("detect_only", 0) != 0;
    inflight = arg_int("inflight", 0) != 0;
    if (inflight && (side == "all" || masked || detect_only || !slv_en))
      `uvm_fatal(get_type_name(), {"+inflight=1 is supported only with +side=mgr or sub, ",
                                   "+mask=0, +slv_en=1 and +detect_only=0"})
    if (inflight) begin
      inflight_txns = arg_int("inflight_txns", 16);
      if (inflight_txns < 2)
        `uvm_fatal(get_type_name(), $sformatf({"+inflight_txns=%0d: at least 2 are needed, ",
                   "one write and one read in flight"}, inflight_txns))
      split_len = arg_int("split", ($urandom_range(1) != 0) ? 31 : 1);
      if (!(split_len inside {1, 31}))
        `uvm_fatal(get_type_name(), $sformatf("+split=%0d: only 1 and 31 are supported",
                                              split_len))
    end
    // This test checks and clears the status itself.
    env.sw_isr.service_id_mismatch = 1'b0;
    if (side inside {"all", "mgr"}) begin
      expect_event("INT_MI0_ID_MISMATCH", 1, 0);
      // Only once the DUT takes the orphan.
      expect_event("AXI-R07", 0, cfg.n_rp);
      expect_event("AXI-R08", 0, cfg.n_rp);
    end
    if (side inside {"all", "sub"} && slv_en) expect_event("INT_SI0_ID_MISMATCH", 1, 0);
    link_up();
    // MAS 7.2.2: program the checker while DISABLED, before any AXI traffic.
    if (side inside {"all", "sub"} && slv_en) enable_slv_id_check();
    if (inflight) program_split();
    sw_activate();
    check_traffic(num_txns);
    setup_regs(side);
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      for (int k = 0; k < 2; k++) begin
        bit rd = k[0];
        if (kind != "all" && kind != (rd ? "r" : "b")) continue;
        if (side inside {"all", "mgr"}) mgr_one(r, rd);
        if (side inside {"all", "sub"}) begin
          sub_one(r, rd);
          if (!ok_last) contain(side);
        end
      end
      check_traffic(num_txns);
    end
    sw_deactivate();
  endtask

  // Every RP splits remote requests longer than +split + 1 beats (MAS 3.6).
  task program_split();
    aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("f");
    int n = split_len;
    `uvm_info(get_type_name(), $sformatf("burst limit for remote requests: %0d M-port beats",
                                         n + 1), UVM_LOW)
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      f.split_aw[r] = n;
      f.split_ar[r] = n;
    end
    program_cfg(f);
  endtask

  // An ID manager c's in-flight traffic never uses: it draws IDs 0 to
  // INFLIGHT_MAX_ID, which go out through the seed's ID map (aou_axi_cfg::
  // map_id()).
  localparam bit [9:0] INFLIGHT_MAX_ID = 10'd7;
  function bit [9:0] stray_id(aou_axi_cfg c);
    bit [9:0] id;
    bit used;
    do begin
      id = 10'($urandom_range(10'h3FF));
      used = 1'b0;
      for (int unsigned i = 0; i <= INFLIGHT_MAX_ID; i++)
        if (c.map_id(10'(i)) == id) used = 1'b1;
    end while (used);
    return id;
  endfunction

  // Requests asking for 16 to 32 beats (capped lower for a wider remote die),
  // IDs 0 to INFLIGHT_MAX_ID, from the managers of mask. The first is a write
  // and the second a read, ahead of any limit on outstanding requests, so both
  // directions are in flight whatever the seed draws.
  function aou_t1_traffic_cfg inflight_profile(bit [3:0] mask);
    aou_t1_traffic_cfg p = aou_t1_traffic_cfg::named("short");
    p.mix_first = 1'b1;
    p.min_len = 8'd15;
    p.max_len = 8'd31;
    p.max_id = INFLIGHT_MAX_ID;
    p.rp_mask = mask;
    return p;
  endfunction

  // Lets every held response go.
  task release_holds();
    if (held_drv != null) held_drv.hold_rsp = 1'b0;
    held_drv = null;
    if (held_remote) env.l3.release_responses();
    held_remote = 1'b0;
  endtask

  task setup_regs(string which);
    if (masked) begin
      wr(p_sequencer.regs.aou_interrupt_mask.int_mi0_id_mismatch_mask, 1);
      wr(p_sequencer.regs.aou_interrupt_mask.int_si0_id_mismatch_mask, 1);
    end
  endtask

  // Ends a scenario the DUT did not handle with a core and APB reset, then
  // brings the link back. The checker enable is written while DISABLED,
  // before activation (MAS 7.2.2).
  // With +inflight the burst limits go back too (the reset restores the RDL's).
  task contain(string which);
    `uvm_info(get_type_name(), "containing: I_RESETN and I_PRESETN, then re-activation", UVM_LOW)
    hard_reset(AOU_T1_RST_BOTH, 1'b0);
    link_up();
    if (which inside {"all", "sub"} && slv_en) enable_slv_id_check();
    if (inflight) program_split();
    activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    setup_regs(which);
  endtask

  // Status, INFO and interrupt after one mismatch, then the mask (if set) and
  // the write-1 clear.
  task check_and_clear(string what, uvm_reg_field err, uvm_reg_field other, uvm_reg_field info,
                       uvm_reg_field mask, string irq, bit [9:0] id, bit expect_set);
    uvm_reg_data_t v;
    rd(err, v);
    ok_last = v == uvm_reg_data_t'(expect_set);
    check_field(err, uvm_reg_data_t'(expect_set), "T1-E04", what);
    check_field(other, 0, "T1-E04", {what, ": only one kind provoked"});
    check_field(info, expect_set ? uvm_reg_data_t'(id) : 0, "T1-E04", {what, ": captured ID"});
    check_pin(irq, expect_set && !masked, "T1-E06", what);
    if (!expect_set) return;
    if (masked) begin
      wr(mask, 0);
      check_pin(irq, 1'b1, "T1-E07", {what, ": mask cleared with the error pending"});
      wr(mask, 1);
      check_pin(irq, 1'b0, "T1-E06", {what, ": masked again"});
    end
    if (load_before_clear) load_blocked(AOU_T1_BOTH_DIRS);
    wr(err, 1);
    if (load_before_clear) wait_traffic();
    check_field(err, 0, "REG-R04", {what, ": after write-1-to-clear"});
    check_field(info, 0, "T1-E04", {what, ": INFO clears with the error"});
    check_pin(irq, 1'b0, "T1-E06", {what, ": after write-1-to-clear"});
  endtask

  // Traffic left waiting +blk_hold cycles on the M-port mismatch block; the
  // caller ends the block (write-1 clear or reset) and waits for it. While the
  // orphan may still be on an M port only the local managers issue, so no M
  // port has a real response in flight if the DUT takes the orphan late.
  // With skip_plane set, the remote die's traffic leaves out that plane, whose
  // M port has been given up on (+inflight).
  task load_blocked(aou_t1_dir_e dir);
    int unsigned n = arg_int("blk_txns", 8);
    aou_t1_traffic_cfg p = aou_t1_traffic_cfg::named("short");
    if (n == 0) return;
    if (skip_plane >= 0 && dir != AOU_T1_L2R) begin
      aou_t1_traffic_cfg q = aou_t1_traffic_cfg::named("short");
      q.rp_mask[skip_plane] = 1'b0;
      if (dir == AOU_T1_BOTH_DIRS) traffic_nb(AOU_T1_L2R, n, p);
      if (q.rp_mask != 0) traffic_nb(AOU_T1_R2L, n, q);
    end else begin
      traffic_nb(dir, n, p);
    end
    wait_cycles(arg_int("blk_hold", 1000));
  endtask

  task mgr_one(int unsigned rp, bit rd);
    aou_axi_sub_driver drv = env.m_sub[rp].drv;
    bit [9:0] id = 10'($urandom_range(10'h3FF));
    int unsigned taken = drv.n_orphan_taken;
    int unsigned n = 0;
    string what = $sformatf("RP%0d M-port %s with ID %0h", rp, rd ? "R" : "B", id);
    drain();
    check_field(rpf("error_info", rp, rd ? "split_rid_mismatch_err" : "split_bid_mismatch_err"),
                0, "T1-E04", {what, ": no mismatch before the orphan"});
    if (inflight) begin
      bit ok;
      mgr_inflight(rp, rd, id, ok);
      if (!ok) return;
      what = $sformatf("RP%0d M-port %s with ID %0h, traffic in flight", rp, rd ? "R" : "B",
                       id);
    end
    if (inflight) give_up(rp);
    `uvm_info(get_type_name(), {"orphan ", what}, UVM_LOW)
    drv.orphan_hold = 32'hFFFF_FFFF;
    drv.inject_orphan(rd, id, AOU_AXI_OKAY);
    // The in-flight requests are at least 3 M-port beats: all of them are split
    // under the 2-beat limit. Under the 32-beat limit a request is split only
    // when a wider remote die makes it more than 32 M-port beats; such a stray
    // is still counted as not split.
    env.stim.sample_stray_rsp(1'b0, rd, !inflight ? 0 : split_len + 1 < 32 ? 2 : 1);
    if (detect_only) begin
      detect_then_reset(what, rp, rd, id);
      return;
    end
    while (drv.n_orphan_taken == taken && n++ < accept_wait) wait_cycles(1);
    // Taking the orphan is not required (undefined handling of an illegal
    // response); without it the status re-sets after every clear.
    if (drv.n_orphan_taken == taken) begin
      `uvm_info(get_type_name(), $sformatf(
                "%s still presented after %0d cycles; checking detection only", what,
                accept_wait), UVM_LOW)
      skip_plane = -1;
      release_holds();
      detect_then_reset(what, rp, rd, id);
      return;
    end
    load_before_clear = 1'b1;
    check_and_clear(what,
                    rpf("error_info", rp, rd ? "split_rid_mismatch_err" : "split_bid_mismatch_err"),
                    rpf("error_info", rp, rd ? "split_bid_mismatch_err" : "split_rid_mismatch_err"),
                    rpf("error_info", rp,
                        rd ? "split_rid_mismatch_info" : "split_bid_mismatch_info"),
                    p_sequencer.regs.aou_interrupt_mask.int_mi0_id_mismatch_mask,
                    "INT_MI0_ID_MISMATCH", id, 1'b1);
    load_before_clear = 1'b0;
    if (inflight) recover(rp, what);
  endtask

  // +inflight M port: the bench gives up on RP rp's in-flight traffic before
  // the stray (header). Only that traffic runs now (drain() before it), so
  // stop_traffic() ends nothing else.
  task give_up(int unsigned rp);
    int unsigned x = src_rp(rp);
    stop_traffic();
    wait_traffic();
    env.give_up_m_port(rp, x);
    skip_plane = int'(x);
  endtask

  // +inflight M port, after the write-1 clear: the held responses go to the
  // DUT (unjudged), +blk_hold cycles pass (the DUT may flag a second mismatch
  // there, header), then AOU_SW_RESET with the local agents' reset, software
  // reprograms and activates, and new traffic on every RP must complete
  // correctly with no mismatch reported on RP rp.
  task recover(int unsigned rp, string what);
    skip_plane = -1;
    release_holds();
    wait_cycles(arg_int("blk_hold", 1000));
    `uvm_info(get_type_name(), {"recovering: AOU_SW_RESET with the subordinate, after ", what},
              UVM_LOW)
    sw_reset(last_prog, 1'b0);
    activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    setup_regs(side);
    check_traffic(num_txns);
    check_field(rpf("error_info", rp, "split_bid_mismatch_err"), 0, "T1-E04",
                {what, ": no mismatch after the recovery"});
    check_field(rpf("error_info", rp, "split_rid_mismatch_err"), 0, "T1-E04",
                {what, ": no mismatch after the recovery"});
  endtask

  // +inflight: remote writes and reads on RP rp's M port, their responses held
  // until at least one of each waits, and an orphan ID none of them uses.
  // ok is 0 when the bench could not get there (reported as an error).
  task mgr_inflight(int unsigned rp, bit rd, output bit [9:0] id, output bit ok);
    aou_axi_sub_driver drv = env.m_sub[rp].drv;
    int unsigned n = 0;
    ok = 1'b0;
    if (!reached(rp)) begin
      `uvm_error(get_type_name(), $sformatf("RP%0d: no remote RP reaches it, nothing in flight",
                                            rp))
      return;
    end
    drv.hold_rsp = 1'b1;
    held_drv = drv;
    traffic_nb(AOU_T1_R2L, inflight_txns, inflight_profile(4'(1) << src_rp(rp)));
    while ((drv.rsp_waiting(1'b0) == 0 || drv.rsp_waiting(1'b1) == 0) && n++ < 20000)
      wait_cycles(1);
    if (drv.rsp_waiting(1'b0) == 0 || drv.rsp_waiting(1'b1) == 0) begin
      `uvm_error(get_type_name(), $sformatf({"RP%0d: no write and read in flight on the M port ",
                 "after %0d cycles (%0d B, %0d R waiting)"}, rp, n, drv.rsp_waiting(1'b0),
                 drv.rsp_waiting(1'b1)))
      release_holds();
      wait_traffic();
      return;
    end
    do id = stray_id(cfg.r_mgr_cfg[src_rp(rp)]); while (drv.id_busy(rd, id));
    `uvm_info(get_type_name(), $sformatf("RP%0d M port: %0d B and %0d R bursts waiting", rp,
                                         drv.rsp_waiting(1'b0), drv.rsp_waiting(1'b1)), UVM_LOW)
    ok = 1'b1;
  endtask

  // Status, INFO, interrupt and mask after the orphan, no write-1 clear, then
  // a hard reset (+detect_only, or an orphan the DUT did not take).
  task detect_then_reset(string what, int unsigned rp, bit rd, bit [9:0] id);
    uvm_reg_field err = rpf("error_info", rp,
                            rd ? "split_rid_mismatch_err" : "split_bid_mismatch_err");
    uvm_reg_field mask = p_sequencer.regs.aou_interrupt_mask.int_mi0_id_mismatch_mask;
    if (detect_only) wait_cycles(accept_wait);
    check_field(err, 1, "T1-E04", what);
    check_field(rpf("error_info", rp, rd ? "split_bid_mismatch_err" : "split_rid_mismatch_err"),
                0, "T1-E04", {what, ": only one kind provoked"});
    check_field(rpf("error_info", rp, rd ? "split_rid_mismatch_info" : "split_bid_mismatch_info"),
                uvm_reg_data_t'(id), "T1-E04", {what, ": captured ID"});
    check_pin("INT_MI0_ID_MISMATCH", !masked, "T1-E06", what);
    if (masked) begin
      wr(mask, 0);
      check_pin("INT_MI0_ID_MISMATCH", 1'b1, "T1-E07",
                {what, ": mask cleared with the error pending"});
      wr(mask, 1);
      check_pin("INT_MI0_ID_MISMATCH", 1'b0, "T1-E06", {what, ": masked again"});
    end
    if (!detect_only) begin
      wr(err, 1);
      check_field(err, 1, "T1-E04",
                  {what, ": set again after write 1 (the response is still presented)"});
    end
    load_blocked(AOU_T1_L2R);
    contain(side);
    wait_traffic();
  endtask

  // +inflight: the local manager on RP rp issues writes and reads to the
  // remote die, which holds back its responses until at least one of each
  // waits. ok is 0 when the bench could not get there (reported).
  task sub_inflight(int unsigned rp, output bit ok);
    int unsigned n = 0;
    ok = 1'b0;
    if (!l2r_reach(rp)) begin
      `uvm_error(get_type_name(), $sformatf("RP%0d: its requests reach no remote RP", rp))
      return;
    end
    env.l3.hold_responses();
    held_remote = 1'b1;
    traffic_nb(AOU_T1_L2R, inflight_txns, inflight_profile(4'(1) << rp));
    while ((env.l3.n_held[0] == 0 || env.l3.n_held[1] == 0) && n++ < 20000) wait_cycles(1);
    if (env.l3.n_held[0] == 0 || env.l3.n_held[1] == 0) begin
      `uvm_error(get_type_name(), $sformatf({"RP%0d: no write and read held at the remote die ",
                 "after %0d cycles (%0d, %0d)"}, rp, n, env.l3.n_held[0], env.l3.n_held[1]))
      release_holds();
      wait_traffic();
      return;
    end
    ok = 1'b1;
  endtask

  task sub_one(int unsigned rp, bit is_rd);
    bit [9:0] id = 10'($urandom_range(10'h3FF));
    string what;
    uvm_reg_field err = rpf("axi_slv_id_mismatch_err", rp,
                            is_rd ? "axi_slv_rid_mismatch_err" : "axi_slv_bid_mismatch_err");
    uvm_reg_field other = rpf("axi_slv_id_mismatch_err", rp,
                              is_rd ? "axi_slv_bid_mismatch_err" : "axi_slv_rid_mismatch_err");
    drain();
    if (inflight) begin
      bit ok;
      sub_inflight(rp, ok);
      if (!ok) return;
      id = stray_id(cfg.s_mgr_cfg[rp]);
    end
    what = $sformatf("RP%0d remote %s with ID %0h%s", rp, is_rd ? "ReadData" : "WriteResp", id,
                     inflight ? ", traffic in flight" : "");
    `uvm_info(get_type_name(), {"unrequested ", what}, UVM_LOW)
    if (is_rd) begin
      aou_msg_rdata m = aou_msg_rdata::type_id::create("bogus_r");
      m.id = id;
      m.resp = AOU_AXI_OKAY;
      m.last = 1'b1;
      m.dlength = aou_t1_remote_mgr_driver::dl_of(cfg.remote_bytes);
      send_rsp_to_port(m, rp);
    end else begin
      aou_msg_wresp m = aou_msg_wresp::type_id::create("bogus_b");
      m.id = id;
      m.resp = AOU_AXI_OKAY;
      send_rsp_to_port(m, rp);
    end
    env.l3.model.kick();
    env.stim.sample_stray_rsp(1'b1, is_rd, int'(inflight));
    wait_wresps_sent();
    wait_cycles(300);
    check_and_clear(what, err, other,
        rpf("axi_slv_id_mismatch_err", rp,
            is_rd ? "axi_slv_rid_mismatch_info" : "axi_slv_bid_mismatch_info"),
        p_sequencer.regs.aou_interrupt_mask.int_si0_id_mismatch_mask,
        "INT_SI0_ID_MISMATCH", id, slv_en);
    // The held responses answer real requests: they go only now, after the
    // write-1 clear, so a mismatch the DUT wrongly flags on one of them is still
    // set when read below. They complete with correct data (scoreboard).
    if (inflight) begin
      release_holds();
      wait_traffic();
      check_field(err, 0, "T1-E04", {what, ": no mismatch from the in-flight traffic"});
      check_field(other, 0, "T1-E04", {what, ": no mismatch from the in-flight traffic"});
    end
    // Whether the DUT counts the unrequested response is undefined; if
    // SLV_TR_COMPLETE no longer reads 1 it could not deactivate, so the
    // scenario ends with a hard reset instead (not checked).
    drain();
    begin
      uvm_reg_data_t v;
      this.rd(p_sequencer.regs.aou_init.slv_tr_complete, v);
      if (v != 1) begin
        ok_last = 1'b0;
        `uvm_info(get_type_name(), $sformatf(
            "SLV_TR_COMPLETE is 0 after the %s; ending the scenario with a reset", what),
            UVM_LOW)
      end
    end
  endtask
endclass
