// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Write-transaction watchdog (MAS software-operation 7.2.6; plan 16.17-16.23).
// The register reads of steps 3, 4 and 6 judge the status:
//   FEAT-R26: it reads 1 after an expiry until the W1C, and 0 right after it;
//   FEAT-R25: it still reads 0 after 3T + 200 more cycles with the RP hung.
// The env judges the rest: aou_t1_wdt_chk when the interrupt rises (FEAT-R23,
// R24), aou_t1_irq_chk the interrupt against the status and the mask,
// aou_t1_tr_done_chk WRITE_RESP_DONE.
// The watchdog is for error capture: software reads it before it resets the
// device. aou_wdt_test programs the threshold T, WDT_EN on every RP and the
// mask before activation. A hang is the remote die answering every write
// `lat` cycles late (remote B latency with forked responses), so each write
// lands and only its B waits. The flow:
//  1. 3T + 100 cycles with WDT_EN set and nothing outstanding;
//  2. hang: writes on each RP in `rps` whose requests reach the remote die
//     (multi_rp: starts staggered by T/2 + 50 cycles). near_miss first restarts
//     the count with single writes whose AW lands T/2 and then T-3..T idle
//     cycles after the last handshake, the last ones in the cycle that would
//     have expired; near_miss_b instead keeps one write
//     hung and sends single writes on another ID whose B handshake the
//     S-port manager places T-3..T idle cycles after their AW (the count
//     restarts, no expiry), then one 2 cycles after the threshold (the
//     watchdog expires first);
//  3. wait until each RP has had no AW or B handshake for longer than T with a
//     write outstanding, and read WRITE_EARLY_RESPONSE_RPn; masked:
//     clear the mask, so the pin rises with the status set;
//  4. W1C of WDT_TRANS_TIMEOUT_ERR on each RP, read-modify-write (the read
//     updates the mirror, the write carries WDT_EN and EARLY_BRESP_EN back),
//     then 3T + 200 cycles still hung with no second expiry, and a read;
//  5. a device reset, AOU_SW_RESET (the MAS 7.3.6 sequence) or I_RESETN, then
//     reprogram and activate;
//  6. hang again: the reset re-armed the watchdog, so it expires again.
//     near_miss_b sends one probe whose B lands at T/2 and nothing after it:
//     a B that does not restart the count then shows as an early expiry;
//  7. the remote latency returns to normal and every write completes.
// A hang whose writes were answered before the threshold proves nothing, so
// the sequence reports it as a stimulus failure. It is a check of the test,
// not of the DUT, and has no rule ID; it polls aou_t1_wdt_chk's model of the
// S port once per cycle for a bounded time.
class aou_wdt_vseq extends aou_dp_vseq;
  `uvm_object_utils(aou_wdt_vseq)

  string       wdt_case = "expiry";   // expiry | near_miss | near_miss_b | masked | multi_rp
  int unsigned thr = 300;
  string       reset_kind = "hard";   // hard | sw
  int unsigned rps = 1;               // RPs that hang (bit r: RP r)
  int unsigned n_wr = 4;              // writes per RP per hang
  int unsigned lat;                   // remote B latency during a hang

  protected aou_t1_wdt_chk chk;
  protected int unsigned   n_calls;   // traffic calls so far, each in its own window
  // The AXI ID of a hang's writes: the second hang uses others, since the
  // local manager holds a new write on an ID whose response a reset dropped.
  protected bit [9:0]      hang_id;

  function new(string name = "aou_wdt_vseq");
    super.new(name);
  endfunction

  task pre_body();
    super.pre_body();
    void'(uvm_config_db#(string)::get(null, "*", "wdt_case", wdt_case));
    void'(uvm_config_db#(int unsigned)::get(null, "*", "wdt_thr", thr));
    void'(uvm_config_db#(string)::get(null, "*", "wdt_reset", reset_kind));
    void'(uvm_config_db#(int unsigned)::get(null, "*", "wdt_rps", rps));
    void'(uvm_config_db#(int unsigned)::get(null, "*", "wdt_n_wr", n_wr));
    chk = env.wdt_chk;
    lat = 6 * thr + 8000;
    if (wdt_case inside {"near_miss", "near_miss_b"}) lat += 12 * thr;
    if (wdt_case == "multi_rp") lat += cfg.n_rp * (thr / 2 + 50);
    `uvm_info(get_type_name(), $sformatf("case %s T=%0d reset %s rps=%4b writes %0d latency %0d",
                                         wdt_case, thr, reset_kind, rps[3:0], n_wr, lat), UVM_LOW)
  endtask

  task body();
    link_up();
    configure_dut();
    activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    // The test keeps every RP routed to the remote die; only a command-line
    // remote die or mapping can take a route away, and then that RP's hang
    // is skipped, so say so rather than end on a check that saw no traffic.
    for (int unsigned r = 0; r < cfg.n_rp; r++)
      if (rps[r] && !hangs(r))
        `uvm_error(get_type_name(), $sformatf(
            "stimulus failure: RP%0d has no route to the remote die (%0d RPs), so it cannot hang",
            r, cfg.l3_cfg.rp_count))
    wait_cycles(3 * thr + 100);
    hang(wdt_case == "near_miss" ? 1 : wdt_case == "near_miss_b" ? 2 : 0);
    check_status(1'b1, "FEAT-R26");
    if (wdt_case == "masked") begin
      write_field(p_sequencer.regs.aou_interrupt_mask.int_early_wdt_mask, 0);
      check_status(1'b1, "FEAT-R26");
    end
    for (int unsigned r = 0; r < cfg.n_rp; r++) if (hangs(r)) clear_status(r);
    check_status(1'b0, "FEAT-R26");
    wait_cycles(3 * thr + 200);
    check_status(1'b0, "FEAT-R25");
    device_reset();
    hang(wdt_case == "near_miss_b" ? 3 : 0);
    check_status(1'b1, "FEAT-R26");
    cfg.remote_cfg.timing.b_lat.set_range(0, cfg.remote_lat_max);
    env.stim.release_remote();
    wait_traffic();
    drain();
  endtask

  // n writes on RP r, in an address window no other call of this test uses.
  protected task writes(int unsigned r, int unsigned n, bit [9:0] id_off = 0);
    aou_t1_traffic_cfg p = make_profile();
    p.rp_mask = 4'(1 << r);
    p.wr_pct = 100;
    p.base = p.base + 64'(n_calls++) * p.span;
    k.ids = aou_dp_knobs::DP_ID_SAME;
    k.id_value = hang_id + 10'(r) + id_off;
    traffic_nb(AOU_T1_L2R, n, p);
  endtask

  // Waits up to `bound` cycles for cond to hold on RP r, by `what`: a write
  // outstanding ("pending"), one outstanding with no AW or B for longer than the
  // threshold ("hung"), a new B ("b"), or otherwise a new AW. n0 is the count of
  // Bs or AWs before.
  protected task wait_for(int unsigned r, string what, int unsigned bound, int unsigned n0 = 0);
    for (int unsigned i = 0; i < bound; i++) begin
      case (what)
        "pending": if (chk.outstanding(r) != 0) return;
        "hung":    if (is_hung(r)) return;
        "b":       if (chk.n_b[r] != n0) return;
        default:   if (chk.n_aw[r] != n0) return;
      endcase
      wait_cycles(1);
    end
  endtask

  // RP r is in `rps` and its writes reach the remote die (a remote die with
  // fewer RPs answers none on a lane it lacks, MAS 3.10.1).
  protected function bit hangs(int unsigned r);
    return rps[r] && l2r_reach(r);
  endfunction

  // RP r has a write outstanding and has had no AW or B at its S port for longer
  // than the threshold, by the margin aou_t1_wdt_chk gives the pin to follow.
  protected function bit is_hung(int unsigned r);
    return chk.outstanding(r) != 0 && chk.gap(r) > longint'(thr) + aou_t1_wdt_chk::SETTLE;
  endfunction

  // restarts: 1 AW restarts first (near_miss), 2 response restarts
  // (near_miss_b), 3 one response restart at T/2.
  protected task hang(int unsigned restarts);
    bit first = 1'b1;
    hang_id = (hang_id == 10'h150) ? 10'h2A0 : 10'h150;
    env.stim.own_remote();
    cfg.remote_cfg.timing.b_lat.set_fixed(lat);
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      if (!hangs(r)) continue;
      if (!first) wait_cycles(thr / 2 + 50);
      first = 1'b0;
      if (restarts == 1) near_miss(r);
      else if (restarts > 1) near_miss_b(r, restarts == 3);
      else writes(r, n_wr);
    end
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      if (!hangs(r)) continue;
      wait_for(r, "hung", 2 * thr + 5000);
      if (!is_hung(r))
        `uvm_error(get_type_name(), $sformatf(
            {"stimulus failure: RP%0d: the hang ended before the threshold (%0d writes ",
             "outstanding, %0d idle cycles, WDT_THRESHOLD %0d)"},
            r, chk.outstanding(r), chk.gap(r), thr))
    end
  endtask

  // Single writes whose AW handshake cuts the count short at T/2, at T-3, T-2,
  // T-1 and T idle cycles, then T and T-1 again; the delay from the call to the
  // handshake is learnt from each AW the checker saw, which needs an
  // S-port manager with no delays of its own: the seed's timing comes back
  // after it.
  protected task near_miss(int unsigned r);
    aou_axi_timing seed_t;
    aou_axi_timing zero_t = aou_axi_timing::type_id::create("near_miss");
    longint d = 2;
    env.stim.own_rp(r);
    seed_t = cfg.s_mgr_cfg[r].timing;
    zero_t.apply(AOU_AXI_TIMING_ZERO);
    cfg.s_mgr_cfg[r].timing = zero_t;
    writes(r, 1);
    wait_for(r, "pending", 5000);
    for (longint i = -1; i < 8; i++) begin
      longint want = (i < 0) ? longint'(thr) / 2 : (i < 4) ? longint'(thr) - 3 + i :
                     longint'(thr) - (i % 2);
      int unsigned n0 = chk.n_aw[r];
      int unsigned guard = 0;
      if (chk.risen()) break;
      while (longint'(chk.gap(r)) + d < want && guard++ < thr + 1000) wait_cycles(1);
      writes(r, 1);
      wait_for(r, "aw", 2000, n0);
      if (chk.n_aw[r] != n0) begin
        d += longint'(chk.aw_gap[r]) - want;
        if (d < 0) d = 0;
        if (d > 50) d = 50;
        `uvm_info(get_type_name(), $sformatf("RP%0d AW restart after %0d idle cycles (aim %0d)",
                                             r, chk.aw_gap[r], want), UVM_MEDIUM)
      end
    end
    cfg.s_mgr_cfg[r].timing = seed_t;
    env.stim.release_rp(r);
  endtask

  // One write stays hung (the remote latency `lat`); then single
  // non-bufferable writes on another ID, which the remote die answers at
  // once. The S-port manager holds BREADY low and raises it so that the B
  // handshake (forwarded, so the watchdog's own B) lands T-3, T-2, T-1, T
  // (the cycle that would have expired), T-1 and T idle cycles after the
  // write's AW, and last T+2, after the expiry, which ends the hang. The
  // hung write keeps the count running after each B. With half set there is one
  // probe only, its B at T/2, so the expiry that follows shows from the ports
  // whether that B restarted the count. The delay from the
  // release to the handshake is learnt from each one the checker saw. Only
  // hold_b decides when a B lands: every write of the case is one full-width
  // beat, and the S-port manager runs with no delays and no response hold
  // (the seed's timing comes back after it). An expiry before the last
  // probe is a stimulus failure: the case missed its targets.
  protected task near_miss_b(int unsigned r, bit half);
    int unsigned n_probe = half ? 1 : 7;
    aou_axi_mgr_driver drv = env.s_mgr[r].drv;
    int unsigned buf_pct = k.bufferable_pct;
    int unsigned lens[$] = k.lens;
    bit full_size = k.full_size;
    aou_axi_timing seed_t;
    aou_axi_timing zero_t = aou_axi_timing::type_id::create("near_miss_b");
    longint d = 3;
    env.stim.own_rp(r);
    seed_t = cfg.s_mgr_cfg[r].timing;
    zero_t.apply(AOU_AXI_TIMING_ZERO);
    cfg.s_mgr_cfg[r].timing = zero_t;
    k.lens = '{0};
    k.full_size = 1'b1;
    writes(r, 1);
    wait_for(r, "pending", 5000);
    // The remote die draws a write's latency when the request reaches it,
    // some cycles after the AW: the hung write must have drawn `lat` before
    // the probes' latency is set (the round trip is far below T/2).
    wait_cycles(thr / 2);
    cfg.remote_cfg.timing.b_lat.set_zero();
    k.bufferable_pct = 0;
    for (longint i = 0; i < longint'(n_probe); i++) begin
      longint want = half ? longint'(thr) / 2 : (i < 4) ? longint'(thr) - 3 + i :
                     (i == 6) ? longint'(thr) + 2 : longint'(thr) - 5 + i;
      int unsigned n0 = chk.n_b[r];
      int unsigned a0 = chk.n_aw[r];
      int unsigned guard = 0;
      if (chk.risen()) begin
        `uvm_error(get_type_name(), $sformatf(
            "stimulus failure: RP%0d: expiry before response restart %0d of %0d (aim %0d)", r,
            i + 1, n_probe, want))
        break;
      end
      drv.hold_b = 1'b1;
      writes(r, 1, 10'h8);
      wait_for(r, "aw", 2000, a0);
      while (longint'(chk.gap(r)) + d < want && guard++ < 2 * thr + 1000) wait_cycles(1);
      drv.hold_b = 1'b0;
      wait_for(r, "b", 2 * thr + 5000, n0);
      if (chk.n_b[r] == n0) begin
        `uvm_error(get_type_name(), $sformatf(
            "stimulus failure: RP%0d: no write response restarted the count (aim %0d)", r, want))
        break;
      end
      d += longint'(chk.b_gap[r]) - want;
      if (d < 0) d = 0;
      if (d > 50) d = 50;
      `uvm_info(get_type_name(), $sformatf("RP%0d response restart after %0d idle cycles (aim %0d)",
                                           r, chk.b_gap[r], want), UVM_MEDIUM)
    end
    drv.hold_b = 1'b0;
    k.bufferable_pct = buf_pct;
    k.lens = lens;
    k.full_size = full_size;
    cfg.s_mgr_cfg[r].timing = seed_t;
    env.stim.release_rp(r);
    cfg.remote_cfg.timing.b_lat.set_fixed(lat);
  endtask

  // Reads WDT_TRANS_TIMEOUT_ERR on every RP: exp on the RPs that hang, 0 elsewhere.
  protected task check_status(bit exp, string rule);
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      uvm_reg rg = p_sequencer.regs.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
      aou_rule_log::check(rule, get_type_name());
      expect_field(rg.get_field_by_name("wdt_trans_timeout_err"),
                   uvm_reg_data_t'(exp && hangs(r)), rule);
    end
  endtask

  protected task clear_status(int unsigned r);
    uvm_reg_data_t v;
    uvm_reg rg = p_sequencer.regs.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
    read_field(rg.get_field_by_name("wdt_trans_timeout_err"), v);
    write_field(rg.get_field_by_name("wdt_trans_timeout_err"), 1);
  endtask

  protected task device_reset();
    `uvm_info(get_type_name(), {"device reset: ", reset_kind}, UVM_LOW)
    if (reset_kind == "sw") begin
      sw_reset(k.feat);
    end else begin
      hard_reset(AOU_T1_RST_BOTH, 1'b0);
      link_up();
      program_cfg(k.feat);
      activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    end
    wait_traffic();
  endtask
endclass
