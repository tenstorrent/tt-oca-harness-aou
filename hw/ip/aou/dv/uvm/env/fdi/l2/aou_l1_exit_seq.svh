// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The way out of an L1 the Adapter entered, for a DUT that may leave it first.
// In L1 the DUT requests Active on any pl_clk_req (integrator guide, "Supported
// State Transitions"), also on one the Adapter raises only to show a level
// change such as pl_phyinl1 (UCIe r3.0 §10.2.3.2 rule 5). UCIe neither asks
// for that request nor forbids it. So L1 ends in one of two ways:
//   the Adapter's exit  after at least `stay` clocks, with no handshake under
//                       way in either direction, the sequence sends the
//                       Adapter's PM exit (LSM_EV_L1_EXIT);
//   the DUT's exit      the DUT has asked for it before: the Adapter model
//                       answers its lp_wake_req (ucie_lsm_cfg::pm_by_adapter),
//                       and nothing is sent.
// Returns once the exit has run or the link has left L1; the caller waits for
// Active. Set drv before start().
class aou_l1_exit_seq extends ucie_lsm_event_seq;
  `uvm_object_utils(aou_l1_exit_seq)

  // Clocks a handshake under way may hold the Adapter's exit back. Past them
  // the sequence gives up, and the caller's wait for Active reports the link.
  localparam int unsigned HANDSHAKE_WAIT = 1000;

  ucie_lsm_driver drv;
  // 0: as soon as the L1 entry is complete. pl_phyinl1 follows L1 within 16
  // clocks unless the bench changes ucie_lsm_cfg::phyinl_lag_max, so a longer
  // stay leaves nearly every exit to the DUT.
  int unsigned    stay = 0;

  function new(string name = "aou_l1_exit_seq");
    super.new(name);
    ev_kind = LSM_EV_L1_EXIT;
  endfunction

  task body();
    int unsigned n = 0;
    forever begin
      @(drv.lsm_vif.mon_cb);
      if (drv.state != LSM_L1) begin
        // Retrain or Active: the PM exit the DUT asked for. Anything else is a
        // reset or a link loss.
        `uvm_info(get_type_name(), $sformatf("L1 already left, link in %s%s (clock %0d)",
                  drv.state.name(),
                  drv.state inside {LSM_RETRAIN, LSM_ACTIVE} ? " on the DUT's request" : "", n),
                  UVM_LOW)
        return;
      end
      // With lp_wake_req low at this clock the Adapter model starts no exit of
      // its own in it, so the event below always finds the link in L1.
      if (n >= stay && drv.idle() && drv.lsm_vif.mon_cb.pl_clk_req === 1'b0 &&
          drv.lsm_vif.mon_cb.lp_wake_req === 1'b0)
        break;
      if (n >= stay + HANDSHAKE_WAIT) begin
        `uvm_info(get_type_name(), $sformatf({"no PM exit sent: a handshake or link event is ",
                  "still under way in L1 after %0d clocks (pl_clk_req %0b, lp_wake_req %0b)"}, n,
                  drv.lsm_vif.mon_cb.pl_clk_req, drv.lsm_vif.mon_cb.lp_wake_req), UVM_LOW)
        return;
      end
      n++;
    end
    `uvm_info(get_type_name(), $sformatf("L1 left on the Adapter's PM exit (clock %0d)", n),
              UVM_LOW)
    super.body();
  endtask
endclass
