// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The bringup test, with the Adapter abandoning a bringup or a PM exit from
// L1 part-way (ucie_lsm_driver::do_abort), once at every point, in random
// order, with flits between. They run before the AoU activation, with the
// core DISABLED, since L1 is entered only from DISABLED (MAS 7.3.6):
// - from Reset: LinkError before pl_inband_pres (status first, or pl_clk_req
//   first); LinkError with the DUT waiting for a trigger, one cycle after the
//   waking pl_clk_req, and with pl_wake_ack held back; LinkReset or Disabled
//   one cycle after the waking pl_clk_req, and with pl_wake_ack held back;
//   LinkReset or Disabled a cycle after pl_inband_pres rises, under a
//   pl_clk_req held from before it, the DUT still waiting for a trigger;
//   LinkError, LinkReset or Disabled after the DUT requested Active, before
//   the Active entry; and pl_inband_pres falling again, with pl_wake_ack held
//   back or after the Active request (UCIe r3.0 §10.2.3: the DUT must return
//   lp_state_req to NOP);
// - from L1: LinkError before the pl_clk_req; LinkError, LinkReset or
//   Disabled one cycle after it; LinkReset or Disabled two cycles after it;
//   LinkReset or Disabled in the first cycle of L1, under a pl_clk_req raised
//   before the L1 entry (the model's own L1 entry, which UCIe r3.0 does not
//   define without a Protocol Layer request, with the stall handshake
//   complete before L1 is reported); LinkError, LinkReset or Disabled with pl_wake_ack
//   held back, and after the DUT requested Active.
// pl_clk_req always comes before a LinkReset or Disabled (UCIe r3.0 §10.2.3.2
// rule 7) and before or after a LinkError (rule 6). The DUT leaves L1, and
// its wait for a trigger, on pl_clk_req in the next cycle, so LinkReset or
// Disabled straight from either needs a pl_clk_req raised before the DUT
// entered it and held: the remote die takes the link down just as it comes
// up (Reset -> LinkReset or Disabled, §10.3.3.1 rules 2 and 3) or enters PM
// (L1 -> LinkReset or Disabled, §10.3.3.8). The same moves one
// cycle after the waking pl_clk_req in Reset, or two cycles after it in L1,
// land in the clock the DUT spends on its wake step, before it waits for
// pl_wake_ack (Reset -> LinkReset or Disabled on the remote partner's request,
// §10.3.3.1; L1 -> LinkReset or Disabled, §10.3.3.8). That timing depends on
// the DUT reacting to pl_clk_req within a clock; the points are stimulus only,
// so a change there shows as a coverage hole, not a failure. After a LinkError
// the DUT holds the link down until software's AOU_SW_RESET (the bringup
// test's background software), then the Adapter trains again. The bringup
// model checks every DUT output throughout; the test only provides the
// stimulus.
class aou_fdi_t1_abort_test extends aou_fdi_t1_bringup_test;
  `uvm_component_utils(aou_fdi_t1_abort_test)

  typedef struct {
    bit             in_l1;
    ucie_lsm_abort_e at;
    ucie_lsm_state_e to;
    int unsigned    gap;
    bit             hold;
    bit             early;
  } abort_t;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    super.configure();
    env.lsm_cfg.req_timeout = 4000;
    // Every bringup after an abort holds pl_clk_req, so the DUT leaves
    // WAIT_PRESENCE on it (no software activation pulse is needed).
    env.lsm_cfg.clk_req_hold_bringup = 1'b1;
    // The DUT leaves L1 on the handshake that shows pl_phyinl1. The aborts wait
    // up to 40 clocks in L1 before their own pl_clk_req, so pl_phyinl1 is given
    // up to 200 clocks (UCIe gives no bound) and most aborts find the DUT
    // still in L1; the others reach it on its way out.
    env.lsm_cfg.phyinl_lag_max = 200;
  endfunction

  local function abort_t mk(bit in_l1, ucie_lsm_abort_e at, ucie_lsm_state_e to, int unsigned gap,
                            bit hold, bit early = 1'b0);
    abort_t a;
    a.in_l1 = in_l1;
    a.at = at;
    a.to = to;
    a.gap = gap;
    a.hold = hold;
    a.early = early;
    return a;
  endfunction

  // LinkReset or Disabled, picked at random.
  local function ucie_lsm_state_e down();
    return ($urandom_range(1) != 0) ? LSM_DISABLED : LSM_LINKRESET;
  endfunction

  task pre_activate();
    abort_t q[$];
    // Reset: before presence, the DUT in RESET.
    q.push_back(mk(1'b0, LSM_AB_RESET, LSM_LINKERROR, 0, 1'b0));
    q.push_back(mk(1'b0, LSM_AB_RESET, LSM_LINKERROR, $urandom_range(4, 1), 1'b0));
    // Reset with presence: WAIT_PRESENCE, WAKE_ASSERT, WAKE_WAIT_ACK.
    q.push_back(mk(1'b0, LSM_AB_WAKE, LSM_LINKERROR, 0, 1'b0));
    q.push_back(mk(1'b0, LSM_AB_WAKE, LSM_LINKERROR, 1, 1'b0));
    q.push_back(mk(1'b0, LSM_AB_WAKE, LSM_LINKERROR, $urandom_range(30, 3), 1'b1));
    q.push_back(mk(1'b0, LSM_AB_WAKE, down(), $urandom_range(30, 3), 1'b1));
    q.push_back(mk(1'b0, LSM_AB_WAKE, down(), 1, 1'b0));
    q.push_back(mk(1'b0, LSM_AB_WAKE, down(), 0, 1'b0, 1'b1));
    q.push_back(mk(1'b0, LSM_AB_WAKE, LSM_RESET, $urandom_range(30, 3), 1'b1));
    // Reset, the DUT requesting Active: REQ_ACTIVE.
    q.push_back(mk(1'b0, LSM_AB_REQ_ACTIVE, LSM_LINKERROR, $urandom_range(3), 1'b0));
    q.push_back(mk(1'b0, LSM_AB_REQ_ACTIVE, down(), $urandom_range(3), 1'b0));
    q.push_back(mk(1'b0, LSM_AB_REQ_ACTIVE, LSM_RESET, $urandom_range(3), 1'b0));
    // L1: L1, L1_CLK_WAKE, WAKE_ASSERT, WAKE_WAIT_ACK, REQ_ACTIVE.
    q.push_back(mk(1'b1, LSM_AB_WAKE, LSM_LINKERROR, 0, 1'b0));
    q.push_back(mk(1'b1, LSM_AB_WAKE, LSM_LINKERROR, 1, 1'b0));
    q.push_back(mk(1'b1, LSM_AB_WAKE, down(), 1, 1'b0));
    q.push_back(mk(1'b1, LSM_AB_WAKE, down(), 2, 1'b0));
    q.push_back(mk(1'b1, LSM_AB_WAKE, down(), 0, 1'b0, 1'b1));
    q.push_back(mk(1'b1, LSM_AB_WAKE, LSM_LINKERROR, $urandom_range(30, 3), 1'b1));
    q.push_back(mk(1'b1, LSM_AB_WAKE, down(), $urandom_range(30, 3), 1'b1));
    q.push_back(mk(1'b1, LSM_AB_REQ_ACTIVE, LSM_LINKERROR, $urandom_range(3), 1'b0));
    q.push_back(mk(1'b1, LSM_AB_REQ_ACTIVE, down(), $urandom_range(3), 1'b0));
    q.shuffle();
    foreach (q[i]) begin
      ucie_lsm_event_seq s = ucie_lsm_event_seq::type_id::create("abort");
      s.ev_kind = LSM_EV_ABORT;
      s.ev_in_l1 = q[i].in_l1;
      s.ev_at = q[i].at;
      s.ev_to = q[i].to;
      s.ev_gap = q[i].gap;
      s.ev_hold_wake_ack = q[i].hold;
      s.ev_early = q[i].early;
      `uvm_info(get_type_name(), $sformatf(
                "abort %0d/%0d: %s at %s, to %s, gap %0d, wake_ack %s, early %0b", i + 1,
                q.size(), q[i].in_l1 ? "L1" : "Reset", q[i].at.name(), q[i].to.name(), q[i].gap,
                q[i].hold ? "held" : "free", q[i].early), UVM_LOW)
      s.start(env.lsm.sqr);
      wait_link_up($sformatf("abort %0d", i + 1));
      send_flits(2, 25);
    end
  endtask
endclass
