// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Checks the checkers. First random traffic with data faults: the subordinate
// flips read-data bits, drops writes and withdraws RVALID early, and the scoreboard
// and the monitor must flag them. Then late responses: requests are cut off while
// the subordinate holds their responses, which it then sends. Ended without a reset
// (abort_traffic()) they are owed and must pass; after a bus reset the driver and
// the monitor must flag every one. Last, aou_axi_rule_faults breaks each of the
// monitor's protocol rules on an interface of its own.
class aou_axi_selftest_neg_test extends aou_axi_selftest_test;
  `uvm_component_utils(aou_axi_selftest_neg_test)

  aou_axi_selftest_catcher catcher;
  aou_axi_rule_faults      faults;
  int unsigned             n_proto;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    num_txns = 200;
    super.build_phase(phase);
    // AXI-R05 needs RVALID pending without RREADY.
    mcfg.timing.r_ready.set_range(0, 3);
    catcher = aou_axi_selftest_catcher::type_id::create("catcher");
    uvm_report_cb::add(null, catcher);
    catcher.expected["AXI-R05"] = 1'b1;
    faults = aou_axi_rule_faults::type_id::create("faults", this);
    faults.catcher = catcher;
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    sub.drv.fault_rdata_pct = 3;
    sub.drv.fault_wdrop_pct = 3;
    sub.drv.fault_rvalid_pct = 2;
  endfunction

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    super.run_phase(phase);
    n_proto = catcher.count("AXI-R05");
    catcher.expected.delete();
    sub.drv.fault_rdata_pct = 0;
    sub.drv.fault_wdrop_pct = 0;
    sub.drv.fault_rvalid_pct = 0;
    late_responses(1'b0);
    late_responses(1'b1);
    faults.run();
    phase.drop_objection(this);
  endtask

  // Cuts off outstanding requests with (bus_reset) or without the agents' reset
  // contract for a port reset, then lets the subordinate answer them.
  protected task late_responses(bit bus_reset);
    aou_axi_rand_seq rs = aou_axi_rand_seq::type_id::create("rs");
    aou_axi_txn      aborted[$];
    int unsigned     n_req;
    int unsigned     n_mon;
    rs.num_txns = 60;
    rs.addr_lo  = rand_lo;
    rs.addr_hi  = rand_lo + 64'h3_ffff;
    sub.drv.hold_rsp = 1'b1;
    fork
      rs.start(mgr.sqr);
    join_none
    // Every request on the bus handed over whole, none new.
    repeat (200) @(mcfg.vif.mgr_cb);
    mgr.drv.hold_new = 1'b1;
    while (mgr.drv.issuing() != 0 || sub.drv.outstanding() != mgr.drv.issued()) @(mcfg.vif.mgr_cb);
    n_req = mgr.drv.issued();
    if (n_req == 0) `uvm_error(get_type_name(), "no request outstanding to cut off")
    mgr.drv.reset_flush(aborted, bus_reset);
    mgr.mon.reset_flush(bus_reset);
    foreach (aborted[i]) sb.abort(aborted[i]);
    catcher.n_stray = 0;
    catcher.by_rule.delete();
    if (bus_reset) begin
      catcher.stray_ok = 1'b1;
      catcher.expected["AXI-R07"] = 1'b1;
      catcher.expected["AXI-R08"] = 1'b1;
    end
    sub.drv.hold_rsp = 1'b0;
    while (sub.drv.outstanding() != 0) @(mcfg.vif.mgr_cb);
    repeat (4) @(mcfg.vif.mgr_cb);
    n_mon = catcher.count("AXI-R07") + catcher.count("AXI-R08");
    if (bus_reset && (n_mon < n_req || catcher.n_stray != n_mon))
      `uvm_error(get_type_name(), $sformatf(
          "%0d requests lost by a reset, then answered: %0d monitor errors, %0d driver errors",
          n_req, n_mon, catcher.n_stray))
    catcher.stray_ok = 1'b0;
    catcher.expected.delete();
    `uvm_info(get_type_name(), $sformatf("%0d requests %s, then answered: %0d errors", n_req,
                                         bus_reset ? "lost by a reset" : "ended without a reset",
                                         n_mon), UVM_LOW)
    mgr.drv.hold_new = 1'b0;
    rs.wait_for_sequence_state(UVM_FINISHED);
  endtask

  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    if (catcher.n_caught == 0)
      `uvm_error(get_type_name(), "injected data faults raised no scoreboard errors")
    if (n_proto == 0)
      `uvm_error(get_type_name(), "withdrawn RVALID raised no AXI-R05 errors")
    `uvm_info(get_type_name(), $sformatf("scoreboard flagged %0d, monitor flagged %0d",
                                         catcher.n_caught, n_proto), UVM_LOW)
  endfunction
endclass
