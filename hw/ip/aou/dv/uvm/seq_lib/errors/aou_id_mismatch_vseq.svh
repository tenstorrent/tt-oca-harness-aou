// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// AXI ID mismatch on both sides, on every RP (plan 9.9-9.12, 19.7, 19.8;
// MAS software-operation 7.2.2, interrupts-errors 4).
//
// The stimulus is illegal on purpose: AXI4 forbids a response with nothing
// outstanding, and the AoU spec defines no reaction to one from the remote
// die. Only what MAS 7.2.2 defines is checked: detection and reporting
// (status, captured ID, interrupt, mask) and, on the manager side, the
// write-1 clear and the TX hold, and on the subordinate side the containment
// MAS 7.2.2 gives (below). Everything else on the affected port is
// undefined until its reset, so each injection that is not contained gives up
// on that RP's port (aou_t1_env::give_up(): every check that watches the port
// only logs until the next core reset) and ends with that reset, after which
// new traffic on every RP must complete correctly with no mismatch reported.
// Every other path stays judged throughout.
// mgr: with nothing outstanding, the local subordinate on RP r's M port
// returns a B, then a one-beat R, whose ID matches no request. The DUT must
// set ERROR_INFO_RPr SPLIT_BID/RID_MISMATCH_ERR with the ID in the INFO field
// and raise INT_MI0_ID_MISMATCH. While the error is set the DUT blocks TX
// credited traffic (MAS 7.2.2); software clears it with write 1, which releases
// the block. The orphan stays on the M port until taken (AXI4 forbids
// withdrawing it); MAS 7.2.2 says the DUT never takes it, so the error is set
// again after every clear, and the recovery it names is a reset of the
// subordinate and AOU_CORE: the scenario checks the status, clears it once,
// checks that it is set again, and ends with I_RESETN/I_PRESETN. A DUT that
// takes the orphan anyway (within 500 cycles) has the clear checked to clear
// the status, and the scenario ends with AOU_SW_RESET and the local agents'
// reset instead. In place of that clear, on odd seeds for RP0 and RP2 and on
// even ones for RP1 and RP3, a second orphan of the same kind with another ID
// follows while the error is still set: its ID
// must replace the first's in the INFO field (MAS 7.2.2: the latest mismatch).
// If the DUT does not take the second one within 500 cycles, its report is not
// judged and the scenario ends with I_RESETN/I_PRESETN.
// The clear is not judged there, because the second orphan can wait inside the
// DUT behind what the first one left on the path and set the error again.
// sub: the remote die sends a WriteResp, then a ReadData, for no request of
// RP r. AXI_SLV_ID_MISMATCH_EN is set while the activation FSM is still
// DISABLED (MAS 7.2.2). The DUT must set AXI_SLV_BID/RID_MISMATCH_ERR with the
// ID and raise INT_SI0_ID_MISMATCH. Software does not clear it before the
// reset here; the interrupt test judges the write-1 clear (aou_int_vseq,
// modes multi and all). With the check on and the port on a direct route,
// MAS 7.2.2 has the DUT drop the stray (a stray ReadData without waiting for
// RREADY), never present it on the S port and count no request as completed
// by it, so the S port stays judged throughout: no response the manager did
// not ask for, and the traffic in flight completes correctly (s_contained()).
// On a port in a merge group of the asymmetric RP mapping the port's ID remap
// table still takes the stray as a completion, which MAS 7.2.2 leaves
// uncontained, and with the check off nothing is checked: there the bench
// gives up on the S port until the reset. The test keeps the mapping off
// (aou_id_mismatch_test), so an S-port injection is contained unless +slv_en=0.
// The scenario ends with AOU_SW_RESET with the local agents' reset, the
// recovery MAS 7.2.2 gives: it clears the subordinate-side ID checker, its
// status and captured ID with the AXI port logic of every RP, so the status
// must then read clear. With the checker disabled the error bits stay 0 and
// the RP raises no INT_SI0_ID_MISMATCH (MAS 7.2.2), which +slv_en=0 checks;
// what the DUT does with the stray response itself is not defined.
// With +mask=1 the interrupt mask is set first: the status bit is still set
// but the interrupt stays low until the mask is cleared (interrupt = status &
// ~mask: the mask only suppresses the interrupt signal, MAS 7.2.2). On the M
// port, if the DUT takes the orphan, write 1 then clears the error, its INFO
// and the interrupt; if it never takes it, the scenario checks only that the
// error is set again after the write 1.
// Before each M-port orphan software reads the RP's ERROR_INFO, which must
// show no mismatch yet.
// With +detect_only=1 (M port only), after the orphan it checks the status,
// INFO, interrupt and mask, then ends the scenario with a hard reset without
// the write-1 clear.
// Before the write-1 clear (or the reset) that ends an M-port mismatch, traffic
// is started and left +blk_hold cycles (default 1000) with the error still set,
// so aou_t1_crd_block_chk (T1-E20) sees credited messages waiting on the block;
// they complete after the clear, or end with the reset. Before a clear the
// orphan has been taken and traffic runs both ways, except from the remote
// die's plane that reaches the given-up port; before a hard reset the orphan
// may still be presented, so only the local managers issue. +blk_txns (default
// 8 per RP and direction, 0: none) sets the amount.
// With +inflight=1, each stray response arrives while real traffic is outstanding
// on the same port, so detection must come from comparing IDs, not from an idle
// port. Before activation every RP's MAX_AWBURSTLEN and MAX_ARBURSTLEN are set
// to +split, 1 (two beats) or 31 (32 beats); each seed draws one of the two
// unless +split is given. The in-flight requests ask for 16 to 32 beats (the
// bench caps a wider remote die's bursts lower, aou_t1_env_cfg::cap_m_lens()):
// with the two-beat limit the DUT splits every one of them on its M port but
// a Non-modifiable one of 16 beats, which it keeps whole (AXI4 A4.3.1); with
// the 32-beat limit it splits none while the remote die is no wider than the RP
// (the limit counts M-port beats, so a long request from a wider remote die can
// still be split). Each in-flight batch opens with one write and then one read,
// so both directions are always in flight; the rest of its requests draw their
// direction at random. mgr: the remote die issues writes and reads to RP r's M
// port, whose subordinate holds back its responses until at least one write and
// one read wait for theirs; the orphan's ID is one the in-flight traffic never
// uses (stray_id()). sub: the local manager on RP r issues writes and reads to
// the remote die, which holds back its responses until at least one of each
// waits. A contained stray leaves that traffic running: after the detection
// checks the held responses go to the DUT and every request must complete
// correctly before the reset. Otherwise, just before the stray the bench ends
// that traffic as aborted (stop_traffic(); it is the only traffic running
// then), and after the detection checks the held responses go to the DUT,
// unjudged. +blk_hold cycles later the scenario ends with
// AOU_SW_RESET and the local agents' reset, or, on the M port when the DUT has
// not taken the orphan, with I_RESETN and I_PRESETN.
// With +rready_low=1 (+side=sub with +inflight=1) the local manager on RP r
// keeps RREADY low from before each stray ReadData for the usual detection
// window, so the stray reaches the head of the RP's read path while the manager
// stalls it, a case random ready timing reaches only rarely. MAS 7.2.2 has the
// DUT drop the stray ReadData without waiting for RREADY, so at the end of that
// window, with RREADY still low, the mismatch must already be reported (status,
// captured ID, interrupt). With the check on and a direct route the S port stays
// judged throughout: the DUT counts no request as completed by the stray, so it
// must never appear on the port (the scenario fails any RVALID there while
// RREADY is low, since the remote die holds every real response), and the reads
// in flight must still complete correctly. The manager then lets RREADY go, and
// after the same window the report is checked again. With a merged route or
// the check off the S port is given up as above, so what becomes of the stray
// there is not checked.
// With +bready_low=1 (+side=sub with +kind=b and +inflight=1) the stray
// WriteResp meets a full path: the local manager on RP r keeps BREADY low, the
// remote die releases the responses it held, and once it has answered
// the two writes in flight it sends the stray. The two-entry register slice
// behind the ID check then holds both real write responses, so the stray waits
// in front of it (MAS 7.2.2: it is dropped and reported when the slice has room).
// The manager lets BREADY go; every request in flight must complete, the
// stray must be reported as above and must never reach the port. The case is
// counted (env.cg_stray_rsp) only when the status still read clear before
// BREADY was released, which shows that the stray waited.
// Four DUT behaviours are seen in the M-port window: after the held responses
// are released the DUT reports a second ID mismatch on the RP (the interrupt
// rises again, although every released response answers a real request);
// after a ReadData stray it usually sends the remote die one ReadData that
// answers no request; on some seeds a ReadData's size fits a different read on
// its ID than the oldest one outstanding; and on rare seeds after a B stray the
// M port sends a write burst with one W beat more than its AWLEN gives, after
// which its later bursts carry other bursts' data. None is judged: what the DUT
// does there after this error is not specified, and the recovery is the reset.
// The second interrupt also keeps the TX-hold window open, which pauses the
// progress check until the reset; with the interrupt masked nothing tells the
// bench of that hold, so +mask=1 is not supported with +inflight=1. The
// number of requests per RP is set by +inflight_txns (default 16, at least 2
// for the guaranteed write and read). The in-flight scenarios run one side at
// a time. The test stops at once with a fatal error if +inflight=1 is
// given with +side=all, with +mask=1, with +slv_en=0, with +detect_only=1 or
// with an +inflight_txns below 2: none of these is supported.
// Knobs: +side=all|mgr|sub +kind=all|b|r +mask=0|1 +slv_en=0|1 +detect_only=0|1
// and +blk_hold=<cycles> +blk_txns=<n> +inflight=0|1 +split=<n> +inflight_txns=<n>
// and +rready_low=0|1 +bready_low=0|1.
class aou_id_mismatch_vseq extends aou_err_base_vseq;
  `uvm_object_utils(aou_id_mismatch_vseq)

  bit masked;
  bit slv_en;
  bit detect_only;
  bit inflight;
  bit rready_low;
  bit bready_low;
  string side;
  int unsigned accept_wait = 500;
  // Traffic left waiting on the M-port mismatch block before its clear.
  protected bit load_before_clear;
  // Responses the bench holds back to keep traffic in flight (+inflight).
  protected aou_axi_sub_driver held_drv;
  protected bit held_remote;
  // M port: the traffic left on the block avoids the remote plane given up on
  // with the port (-1: none).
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
    rready_low = arg_int("rready_low", 0) != 0;
    bready_low = arg_int("bready_low", 0) != 0;
    if (inflight && (side == "all" || masked || detect_only || !slv_en))
      `uvm_fatal(get_type_name(), {"+inflight=1 is supported only with +side=mgr or sub, ",
                                   "+mask=0, +slv_en=1 and +detect_only=0"})
    if (rready_low && !(inflight && side == "sub"))
      `uvm_fatal(get_type_name(), "+rready_low=1 is supported only with +side=sub +inflight=1")
    if (bready_low && !(inflight && side == "sub" && kind == "b"))
      `uvm_fatal(get_type_name(), {"+bready_low=1 is supported only with +side=sub +kind=b ",
                                   "+inflight=1"})
    if (inflight) begin
      inflight_txns = arg_int("inflight_txns", 16);
      if (bready_low && inflight_txns < 4)
        `uvm_fatal(get_type_name(), "+bready_low=1 needs at least 4 +inflight_txns")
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
    if (side inside {"all", "mgr"}) expect_event("INT_MI0_ID_MISMATCH", 1, 0);
    if (side inside {"all", "sub"} && slv_en) expect_event("INT_SI0_ID_MISMATCH", 1, 0);
    link_up();
    // MAS 7.2.2: program the checker while DISABLED, before any AXI traffic.
    if (side inside {"all", "sub"}) set_slv_id_check(slv_en);
    if (inflight) program_split();
    sw_activate();
    check_traffic(num_txns);
    setup_regs(side);
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      for (int k = 0; k < 2; k++) begin
        bit rd = k[0];
        if (kind != "all" && kind != (rd ? "r" : "b")) continue;
        if (side inside {"all", "mgr"}) mgr_one(r, rd);
        if (side inside {"all", "sub"}) sub_one(r, rd);
      end
      check_traffic(num_txns);
    end
    sw_deactivate();
  endtask

  // Every RP splits remote requests longer than +split + 1 beats, except exclusive
  // ones and Non-modifiable ones of 16 beats or fewer (MAS 3.6).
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

  // Ends the M-port scenario with I_RESETN and I_PRESETN, the reset of the
  // subordinate and AOU_CORE that MAS 7.2.2 names as the recovery, then
  // brings the link back. The checker enable is written while DISABLED,
  // before activation (MAS 7.2.2).
  // With +inflight the burst limits go back too (the reset restores the RDL's).
  task contain(string which);
    `uvm_info(get_type_name(), "containing: I_RESETN and I_PRESETN, then re-activation", UVM_LOW)
    hard_reset(AOU_T1_RST_BOTH, 1'b0);
    link_up();
    if (which inside {"all", "sub"}) set_slv_id_check(slv_en);
    if (inflight) program_split();
    activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    setup_regs(which);
  endtask

  // Status, INFO and interrupt after one mismatch, then the mask (if set).
  task check_detected(string what, uvm_reg_field err, uvm_reg_field other, uvm_reg_field info,
                      uvm_reg_field mask, string irq, bit [9:0] id, bit expect_set);
    check_field(err, uvm_reg_data_t'(expect_set), "T1-E04", what);
    check_field(other, 0, "T1-E04", {what, ": only one kind provoked"});
    check_field(info, expect_set ? uvm_reg_data_t'(id) : 0, "T1-E04", {what, ": captured ID"});
    check_pin(irq, expect_set && !masked, "T1-E06", what);
    if (!expect_set || !masked) return;
    wr(mask, 0);
    check_pin(irq, 1'b1, "T1-E07", {what, ": mask cleared with the error pending"});
    wr(mask, 1);
    check_pin(irq, 1'b0, "T1-E06", {what, ": masked again"});
  endtask

  // check_detected(), then the write-1 clear (M port, orphan taken): the
  // error, its INFO and the interrupt must clear.
  task check_and_clear(string what, uvm_reg_field err, uvm_reg_field other, uvm_reg_field info,
                       uvm_reg_field mask, string irq, bit [9:0] id);
    check_detected(what, err, other, info, mask, irq, id, 1'b1);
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
  // M port has been given up on.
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
    string what = $sformatf("RP%0d M-port %s", rp, rd ? "R" : "B");
    drain();
    check_field(rpf("error_info", rp, rd ? "split_rid_mismatch_err" : "split_bid_mismatch_err"),
                0, "T1-E04", {what, ": no mismatch before the orphan"});
    if (inflight) begin
      bit ok;
      mgr_inflight(rp, rd, id, ok);
      if (!ok) return;
    end
    // The ID is final only now: the in-flight setup picks one its traffic
    // never uses.
    what = $sformatf("%s with ID %0h%s", what, id, inflight ? ", traffic in flight" : "");
    give_up(rp);
    `uvm_info(get_type_name(), {"orphan ", what}, UVM_LOW)
    drv.orphan_hold = 32'hFFFF_FFFF;
    drv.inject_orphan(rd, id, AOU_AXI_OKAY);
    // The in-flight requests are at least 3 M-port beats: under the 2-beat
    // limit all of them are split, except a Non-modifiable one of 16 beats or
    // fewer; the stray is counted as split all the same. Under the 32-beat
    // limit a request is split only when a wider remote die makes it more than
    // 32 M-port beats; such a stray is still counted as not split.
    env.stim.sample_stray_rsp(1'b0, rd, !inflight ? 0 : split_len + 1 < 32 ? 2 : 1);
    if (detect_only) begin
      detect_then_reset(what, rp, rd, id);
      return;
    end
    while (drv.n_orphan_taken == taken && n++ < accept_wait) wait_cycles(1);
    // MAS 7.2.2: the DUT never takes it, so the status re-sets after every
    // clear. Taking it anyway is not judged either way.
    if (drv.n_orphan_taken == taken) begin
      `uvm_info(get_type_name(), $sformatf(
                "%s still presented after %0d cycles; checking detection only", what,
                accept_wait), UVM_LOW)
      skip_plane = -1;
      detect_then_reset(what, rp, rd, id);
      return;
    end
    // Taken: a second mismatch before software clears the first, or the clear,
    // in turn by seed and RP.
    if (((aou_t1_draw::run_seed() + rp) & 1) != 0) begin
      second_orphan(rp, rd, id, what);
      return;
    end
    load_before_clear = 1'b1;
    check_and_clear(what,
                    rpf("error_info", rp, rd ? "split_rid_mismatch_err" : "split_bid_mismatch_err"),
                    rpf("error_info", rp, rd ? "split_bid_mismatch_err" : "split_rid_mismatch_err"),
                    rpf("error_info", rp,
                        rd ? "split_rid_mismatch_info" : "split_bid_mismatch_info"),
                    p_sequencer.regs.aou_interrupt_mask.int_mi0_id_mismatch_mask,
                    "INT_MI0_ID_MISMATCH", id);
    load_before_clear = 1'b0;
    recover(rp, what, 1'b0);
  endtask

  // The DUT took an orphan with ID id0 on RP rp's M port: its report, then a
  // second orphan with another ID, whose report must replace it, then the reset.
  task second_orphan(int unsigned rp, bit rd, bit [9:0] id0, string what0);
    aou_axi_sub_driver drv = env.m_sub[rp].drv;
    uvm_reg_field err = rpf("error_info", rp,
                            rd ? "split_rid_mismatch_err" : "split_bid_mismatch_err");
    uvm_reg_field other = rpf("error_info", rp,
                              rd ? "split_bid_mismatch_err" : "split_rid_mismatch_err");
    uvm_reg_field info = rpf("error_info", rp,
                             rd ? "split_rid_mismatch_info" : "split_bid_mismatch_info");
    uvm_reg_field mask = p_sequencer.regs.aou_interrupt_mask.int_mi0_id_mismatch_mask;
    int unsigned taken = drv.n_orphan_taken;
    int unsigned n = 0;
    bit [9:0] id;
    string what;
    check_detected(what0, err, other, info, mask, "INT_MI0_ID_MISMATCH", id0, 1'b1);
    do id = inflight ? stray_id(cfg.r_mgr_cfg[src_rp(rp)]) : 10'($urandom_range(10'h3FF));
    while (id == id0 || drv.id_busy(rd, id));
    what = $sformatf("%s, then ID %0h", what0, id);
    `uvm_info(get_type_name(), {"second orphan ", what}, UVM_LOW)
    drv.inject_orphan(rd, id, AOU_AXI_OKAY);
    while (drv.n_orphan_taken == taken && n++ < accept_wait) wait_cycles(1);
    // Not taken: the DUT may only be backed up behind what the first one left on
    // the path, so this ID may not have reached its check. Only the recovery is
    // judged.
    if (drv.n_orphan_taken == taken) begin
      `uvm_info(get_type_name(), {what, ": the second was not taken; its report is not judged"},
                UVM_LOW)
      skip_plane = -1;
      release_holds();
      contain(side);
      check_recovered(rp, what, 1'b0);
      return;
    end
    check_detected(what, err, other, info, mask, "INT_MI0_ID_MISMATCH", id, 1'b1);
    recover(rp, what, 1'b0);
  endtask

  // The bench gives up on RP rp's M port until the reset that ends the scenario
  // (header): with +inflight it first ends that RP's traffic (the only traffic
  // running then, drain() before it, so stop_traffic() ends nothing else). The
  // remote die's plane that reaches the port is left out of the traffic that
  // waits on the block (skip_plane).
  task give_up(int unsigned rp);
    if (inflight) begin
      stop_traffic();
      wait_traffic();
    end
    env.give_up(AOU_UJ_M, rp);
    skip_plane = reached(rp) ? int'(src_rp(rp)) : -1;
  endtask

  // The DUT contains a stray response on RP rp's S port (MAS 7.2.2): the
  // subordinate ID check is on and the port is on a direct route (header).
  function bit s_contained(int unsigned rp);
    return slv_en && !cfg.rp_map_merged(rp);
  endfunction

  // Unless the stray is contained, the bench gives up on RP rp's S port until
  // the reset that ends the scenario (header); with +inflight it first ends
  // that RP's traffic, whose responses the remote die holds.
  task give_up_s(int unsigned rp);
    if (s_contained(rp)) begin
      `uvm_info(get_type_name(), $sformatf({"RP%0d S port: judged through the stray (check on, ",
                                            "direct route)"}, rp), UVM_LOW)
      return;
    end
    if (inflight) begin
      stop_traffic();
      wait_traffic();
    end
    env.give_up(AOU_UJ_S, rp);
  endtask

  // Ends an M-port (s_side = 0) or S-port mismatch scenario with the reset that
  // ends the window: any responses still held go to the DUT, unjudged (after a
  // contained S-port stray they were already released and their requests had to
  // complete, sub_one()), +blk_hold cycles
  // pass (the DUT may flag a second mismatch there, header), then AOU_SW_RESET
  // with the local agents' reset, software reprograms and activates, and new
  // traffic on every RP must complete correctly with no mismatch reported on
  // RP rp.
  task recover(int unsigned rp, string what, bit s_side);
    skip_plane = -1;
    release_holds();
    wait_cycles(arg_int("blk_hold", 1000));
    `uvm_info(get_type_name(), {"recovering: AOU_SW_RESET with the local AXI agents, after ",
              what}, UVM_LOW)
    sw_reset(last_prog, 1'b0);
    if (side inside {"all", "sub"}) set_slv_id_check(slv_en);
    activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    setup_regs(side);
    check_recovered(rp, what, s_side);
  endtask

  // After either recovery (AOU_SW_RESET or the hard reset): new traffic on
  // every RP must complete correctly and RP rp's mismatch bits on that side
  // (s_side 1: the S port's, 0: the M port's) must read clear.
  task check_recovered(int unsigned rp, string what, bit s_side);
    check_traffic(num_txns);
    if (s_side) begin
      check_field(rpf("axi_slv_id_mismatch_err", rp, "axi_slv_bid_mismatch_err"), 0, "T1-E04",
                  {what, ": no mismatch after the recovery"});
      check_field(rpf("axi_slv_id_mismatch_err", rp, "axi_slv_rid_mismatch_err"), 0, "T1-E04",
                  {what, ": no mismatch after the recovery"});
    end else begin
      check_field(rpf("error_info", rp, "split_bid_mismatch_err"), 0, "T1-E04",
                  {what, ": no mismatch after the recovery"});
      check_field(rpf("error_info", rp, "split_rid_mismatch_err"), 0, "T1-E04",
                  {what, ": no mismatch after the recovery"});
    end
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

  // Status, INFO, interrupt and mask after the orphan, then (without
  // +detect_only) a write-1 clear the presented orphan sets again; only then
  // do any held responses go to the DUT, unjudged, so a mismatch they might
  // cause cannot fail the checks. Then a hard reset: the subordinate and
  // AOU_CORE reset MAS 7.2.2 names, after which new traffic must complete and
  // the RP's mismatch bits must read clear.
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
    release_holds();
    load_blocked(AOU_T1_L2R);
    contain(side);
    wait_traffic();
    check_recovered(rp, what, 1'b0);
  endtask

  // +inflight: the local manager on RP rp issues writes and reads to the
  // remote die, which holds back its responses until at least one of each
  // waits. ok is 0 when the bench could not get there (reported).
  // With +bready_low the batch is two halves, one write and reads each, in
  // address windows of their own: exactly two writes.
  task sub_inflight(int unsigned rp, output bit ok);
    aou_t1_traffic_cfg p = inflight_profile(4'(1) << rp);
    int unsigned n = 0;
    ok = 1'b0;
    if (!l2r_reach(rp)) begin
      `uvm_error(get_type_name(), $sformatf("RP%0d: its requests reach no remote RP", rp))
      return;
    end
    env.l3.hold_responses();
    held_remote = 1'b1;
    if (!bready_low) begin
      traffic_nb(AOU_T1_L2R, inflight_txns, p);
    end else begin
      aou_t1_traffic_cfg q = inflight_profile(4'(1) << rp);
      p.wr_pct = 0;
      q.wr_pct = 0;
      q.base = p.base + p.span;
      traffic_nb(AOU_T1_L2R, inflight_txns - inflight_txns / 2, p);
      traffic_nb(AOU_T1_L2R, inflight_txns / 2, q);
    end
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
    uvm_reg_field info = rpf("axi_slv_id_mismatch_err", rp,
                             is_rd ? "axi_slv_rid_mismatch_info" : "axi_slv_bid_mismatch_info");
    uvm_reg_field mask = p_sequencer.regs.aou_interrupt_mask.int_si0_id_mismatch_mask;
    drain();
    if (inflight) begin
      bit ok;
      sub_inflight(rp, ok);
      if (!ok) return;
      id = stray_id(cfg.s_mgr_cfg[rp]);
    end
    give_up_s(rp);
    what = $sformatf("RP%0d remote %s with ID %0h%s", rp, is_rd ? "ReadData" : "WriteResp", id,
                     inflight ? ", traffic in flight" : "");
    // +rready_low: nothing else comes on this read path now (the remote die
    // holds its responses), so the stray meets the stalled RREADY.
    if (is_rd && rready_low) begin
      `uvm_info(get_type_name(), $sformatf("RP%0d: local manager holds RREADY low", rp), UVM_LOW)
      env.s_mgr[rp].drv.hold_rready = 1'b1;
    end
    // +bready_low: the real responses go first and back up behind BREADY.
    if (bready_low) begin
      int unsigned w0 = env.l3.writes_done;
      int unsigned n = 0;
      `uvm_info(get_type_name(), $sformatf("RP%0d: local manager holds BREADY low", rp), UVM_LOW)
      env.s_mgr[rp].drv.hold_b = 1'b1;
      release_holds();
      while (env.l3.writes_done < w0 + 2 && n++ < 20000) wait_cycles(1);
      if (env.l3.writes_done < w0 + 2)
        `uvm_error(get_type_name(), $sformatf({"RP%0d: %0d writes answered by the remote die in ",
                   "%0d cycles, 2 are needed ahead of the stray"}, rp, env.l3.writes_done - w0, n))
      wait_wresps_sent();
      wait_cycles(300);
    end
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
    if (!bready_low)
      env.stim.sample_stray_rsp(1'b1, is_rd, !inflight ? 0 : is_rd && rready_low ? 3 : 1);
    wait_wresps_sent();
    if (bready_low) begin
      uvm_reg_data_t v;
      wait_cycles(300);
      rd(err, v);
      if (v == 0 && cfg.s_mgr_cfg[rp].vif.mon_cb.bvalid === 1'b1)
        env.stim.sample_stray_rsp(1'b1, 1'b0, 3);
      `uvm_info(get_type_name(), $sformatf("RP%0d: local manager releases BREADY (the stray %s)",
                rp, (v == 0) ? "waits" : "is reported already"), UVM_LOW)
      env.s_mgr[rp].drv.hold_b = 1'b0;
      wait_traffic();
      what = {what, ", behind a held BREADY"};
    end
    if (!(is_rd && rready_low)) begin
      wait_cycles(300);
    end else begin
      // +rready_low: MAS 7.2.2 has the DUT drop the stray ReadData without
      // waiting for RREADY, so the detection checks run first with RREADY
      // still low. When the stray is contained it must not reach the port in
      // that window: the remote die holds every real response, so any RVALID
      // there is the stray. Then RREADY is released and, after the same window,
      // the detection checks run again below.
      bit rv = 1'b0;
      repeat (300) begin
        wait_cycles(1);
        if (cfg.s_mgr_cfg[rp].vif.mon_cb.rvalid === 1'b1) rv = 1'b1;
      end
      if (rv && s_contained(rp))
        `uvm_error(get_type_name(), $sformatf({"RP%0d: the S port presented RVALID while ",
                   "RREADY was held low and the remote die held every real response: the ",
                   "stray ReadData was not dropped (%s)"}, rp, what))
      check_detected({what, ", RREADY held low"}, err, other, info, mask, "INT_SI0_ID_MISMATCH",
                     id, slv_en);
      `uvm_info(get_type_name(), $sformatf("RP%0d: local manager releases RREADY", rp), UVM_LOW)
      env.s_mgr[rp].drv.hold_rready = 1'b0;
      wait_cycles(300);
      what = {what, ", RREADY held low, then released"};
    end
    // Detection only: no write-1 clear before the reset (header).
    check_detected(what, err, other, info, mask, "INT_SI0_ID_MISMATCH", id, slv_en);
    // Contained: the traffic in flight gets its responses and must complete.
    if (s_contained(rp)) begin
      release_holds();
      wait_traffic();
    end
    recover(rp, what, 1'b1);
  endtask
endclass
