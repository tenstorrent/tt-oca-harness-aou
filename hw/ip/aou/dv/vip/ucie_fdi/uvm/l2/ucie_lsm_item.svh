// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// One Adapter-initiated link event for ucie_lsm_driver.
class ucie_lsm_item extends uvm_sequence_item;
  `uvm_object_utils(ucie_lsm_item)

  rand ucie_lsm_ev_e kind;
  rand int unsigned cycles;  // dwell time; 0 lets the driver pick from cfg

  // How the event ends, when not as usual (LSM_UNKNOWN: as usual):
  //   LSM_EV_RETRAIN              LinkError, LinkReset or Disabled instead of Active;
  //   LSM_EV_LINK_RESET/DISABLED  LinkError before Reset, or for a LinkReset
  //                               Disabled (UCIe r3.0 §10.3.3.5 rules 2 and 4);
  //   LSM_EV_ABORT                LinkError, LinkReset or Disabled, or Reset: the
  //                               Adapter, still in Reset, drops pl_inband_pres.
  ucie_lsm_state_e to = LSM_UNKNOWN;
  // LSM_EV_ABORT only: where the bringup (or, with in_l1, the PM exit from L1)
  // is abandoned; `gap` cycles after the waking pl_clk_req (LSM_AB_WAKE; 0 sends
  // the status first and the clk_req after, which only a LinkError may do) or
  // after the Protocol Layer's Active request (LSM_AB_REQ_ACTIVE); hold_wake_ack keeps
  // pl_wake_ack low until the abort. `early` (LinkReset or Disabled at
  // LSM_AB_WAKE only; `gap` unused) changes the status in the first clock of
  // the waiting state instead, under a pl_clk_req held from before it.
  ucie_lsm_abort_e at = LSM_AB_RESET;
  bit             in_l1 = 1'b0;
  int unsigned    gap = 0;
  bit             hold_wake_ack = 1'b0;
  bit             early = 1'b0;

  // LSM_EV_L1_ENTRY only: `cycles` after the entry the remote die ends L1, as
  // LSM_EV_L1_EXIT does. One event, so that the Adapter is never idle in that
  // L1 and lp_wake_req cannot start an exit of its own before this one.
  bit             then_exit = 1'b0;

  constraint c_cycles {
    kind inside {[LSM_EV_BRINGUP:LSM_EV_RX_PAUSE]};
    soft cycles == 0;
    soft cycles <= 100000;
  }

  function new(string name = "ucie_lsm_item");
    super.new(name);
  endfunction

  function string convert2string();
    string s = $sformatf("%s cycles=%0d", kind.name(), cycles);
    if (to != LSM_UNKNOWN) s = {s, " to=", to.name()};
    if (then_exit) s = {s, " then exit"};
    if (kind == LSM_EV_ABORT)
      s = {s, $sformatf(" at=%s in_l1=%0b gap=%0d hold_wake_ack=%0b early=%0b", at.name(), in_l1,
                        gap, hold_wake_ack, early)};
    return s;
  endfunction
endclass
