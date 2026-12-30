// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Reference model of the DUT's FDI bringup controller, from the integrator
// guide (§3.14-3.16 encodings and pins, §6.6.2 sequence, §6.6.3
// transitions) and UCIe r3.0 §10.2-10.3 where the guide is silent (LinkError
// from any state, the clk/rx_active handshakes). step() runs once per clock
// with that clock's samples: it first checks the DUT outputs against the
// prediction from the current state, then advances the state.
//
// pl_state_sts, lp_state_req and O_FDI_FSM_STATE carry UCIe values. In
// Retrain the protocol layer must not request Retrain, and the Adapter leaves
// a Retrain entered from Active only after a NOP->Active transition on
// lp_state_req (UCIe r3.0 §10.3.3.4 rule 1). UCIe lets the protocol layer hold
// NOP as long as it likes; the guide (§6.6.3) says NOP in the first cycle in
// RETRAIN, then Active, and the model follows the guide.
//
// lp_linkerror (FDI-M07): a LinkError the protocol layer raises itself
// (O_AOU_REQ_LINKRESET or I_SW_LINKERROR_INJECT) must reach the Adapter on
// lp_linkerror (UCIe r3.0 Table 10-3), which moves to LinkError and stays there while
// it is 1; it is "the quickest path for error containment", so it must be 1
// from the first clock in LINKERROR (unless ref_slack is raised) and hold
// until the Adapter reports LinkError (or the FSM leaves LINKERROR). It is 0
// everywhere else: from the second clock of that report on (in the first it is
// still 1, since outputs follow their cause by one clock), throughout a LinkError
// the Adapter entered on its own, and outside LINKERROR. UCIe would allow a protocol
// layer to raise or hold it there; the guide's output table (§6.6.3) does not,
// and the Adapter cannot leave LinkError while it is 1.
//
// A LinkError request and the Adapter's LinkReset or Disabled in the same clock,
// in ACTIVE or RETRAIN: neither document says which the FSM takes, and both are
// legal. The model follows the DUT: one that shows LinkReset or Disabled on
// O_FDI_FSM_STATE in the next clock took the link-down, and is held to
// BRG_LINKDOWN from that clock on; any other is held to BRG_LINKERROR.
//
// lp_wake_req (FDI-M02): wanted from WAKE_ASSERT through ACTIVE and RETRAIN,
// and in LINKERROR as long as lp_linkerror must be high, since the status may
// meanwhile be one in which the Adapter gates its clocks (UCIe r3.0
// §10.2.3.1). Every handshake completes in four phases (guide §6.6.3): the
// request rises only once the previous pl_wake_ack has fallen, and one that is
// no longer wanted is held until pl_wake_ack answers it.
//
// The link is taken down and restarted by software on the UCIe controller,
// never by this IP (integrator guide §6.6.2 "After a link-down"):
//  - an AoU deactivation leaves the FDI link alone: the FSM stays ACTIVE and
//    O_FDI_LINK_UP stays 1;
//  - LinkError holds the link down until software has applied
//    AOU_CON0.AOU_SW_RESET (guide §6.6.3, MAS §7.3.6): a LinkError can
//    interrupt a flit in either direction and only that reset clears the
//    DUT's TX flit position and a message received in part. So BRG_LINKERROR
//    leaves for BRG_RESET only
//    once the Adapter reports Reset and a software reset has been seen since
//    the LinkError began (either order), and requests nothing meanwhile (NOP;
//    the Adapter leaves LinkError on its own, §10.3.3.7);
//  - LinkReset or Disabled from the Adapter (BRG_LINKDOWN)
//    means Link Status Down (Table 10-3): O_FDI_LINK_UP=0, O_FDI_FSM_STATE
//    follows pl_state_sts, lp_state_req=NOP and no wake is wanted until the
//    Adapter reports Reset;
//  - in BRG_RESET the request is NOP whatever the state was entered from:
//    the training trigger after a link-down (§10.3.3.8) is software's or the
//    remote die's, and the FSM leaves Reset as after a cold reset, on
//    pl_inband_pres and then an activation request or pl_clk_req.
//
// Output timing (guide §6.6.3): the FSM moves on the first clock edge at
// which its trigger is present and drives the new state's outputs from that
// edge, so each output follows the input that caused it by one clock, with no
// further delay. The prediction, made from the state the previous clock's
// samples led to, already includes that clock. The status pins
// O_FDI_FSM_STATE and O_FDI_LINK_UP are not named there; the guide (§3.16)
// says they show the current FDI state and are asserted in the ACTIVE state.
// The model reads that strictly: they follow the FSM's state with no delay of
// their own, so they change on the same edge as the new state's other outputs
// (the RTL decodes both from the state register).
//
// One transition is an exception: leaving LINKERROR for RESET needs both the
// Adapter's Reset and AOU_SW_RESET, in either order (guide §6.6.3 transition
// table), and the guide does not say which of the two inputs its one-clock
// output timing counts from. Until it does, the bench's interim expectation
// is taken from the RTL, which first records the software reset and leaves
// LINKERROR on the next clock, from the recorded flag. So when AOU_SW_RESET
// comes last (or in the same clock as Reset), the outputs change two clocks
// after it; when Reset comes last, one clock after Reset, as usual.
//
// Apart from the exceptions above, an output that differs from the
// prediction for more than ref_slack cycles (0 by default) is an error
// (FDI-M01..M07).
class aou_bringup_model extends uvm_object;
  `uvm_object_utils(aou_bringup_model)

  ucie_lsm_cfg     cfg;
  aou_lsm_cov     cov;
  // Cycles a DUT output may lag the prediction before it is a mismatch: none,
  // since the guide allows no delay beyond the clock the prediction already
  // includes (§6.6.3 for the FDI outputs, §3.16 read strictly for the status
  // pins). The one longer delay, leaving LINKERROR two clocks after an
  // AOU_SW_RESET that arrives last, is in the prediction itself (the interim
  // expectation described in the header), not in this slack. This is the DUT's output
  // timing only; the UCIe model's liveness bounds are separate (ucie_lsm_cfg).
  int unsigned    ref_slack = 0;
  aou_brg_state_e st = BRG_RESET;
  int unsigned    n_mismatch;

  local bit          prev_clk_req;
  local bit          prev_rx_req;
  local bit          prev_rx_sts;  // the DUT's lp_rx_active_sts last cycle
  local bit          le_by_req;    // LINKERROR entered on the protocol layer's request
  local bit          le_seen;      // the Adapter has reported LinkError since
  local bit          le_raised;    // lp_linkerror has been high since
  local bit          le_fell;      // ... and has fallen before the Adapter reported LinkError
  local bit          le_sw_reset;  // a software reset has been seen since LINKERROR entry
  local bit          rt_nop_done;  // the first cycle of this Retrain, which requests NOP, is over
  local bit          wake_q;       // lp_wake_req as predicted for this clock
  local bit          ld_disabled;  // BRG_LINKDOWN: the Adapter last reported Disabled
  local bit          tie;          // last clock's LinkError request met a link-down ...
  local aou_brg_state_e tie_st;    // ... in this state (see the header)
  local int unsigned miss[7];

  function new(string name = "aou_bringup_model");
    super.new(name);
  endfunction

  function ucie_lsm_req_e pred_req();
    case (st)
      BRG_REQ_ACTIVE, BRG_ACTIVE: return LSM_REQ_ACTIVE;
      BRG_L1, BRG_L1_CLK_WAKE:    return LSM_REQ_L1;
      default:                    return LSM_REQ_NOP;
    endcase
  endfunction

  // Whether the state just entered wants the Adapter awake.
  local function bit wake_wanted();
    return st inside {BRG_WAKE_ASSERT, BRG_WAKE_WAIT_ACK, BRG_REQ_ACTIVE, BRG_ACTIVE,
                      BRG_RETRAIN} || (st == BRG_LINKERROR && le_by_req && !le_seen);
  endfunction

  function ucie_lsm_state_e pred_fsm();
    case (st)
      BRG_ACTIVE:              return LSM_ACTIVE;
      BRG_LINKERROR:           return LSM_LINKERROR;
      BRG_RETRAIN:             return LSM_RETRAIN;
      BRG_L1, BRG_L1_CLK_WAKE: return LSM_L1;
      BRG_LINKDOWN:            return ld_disabled ? LSM_DISABLED : LSM_LINKRESET;
      default:                 return LSM_RESET;
    endcase
  endfunction

  // Why the prediction holds, for the link-down states.
  local function string why();
    case (st)
      BRG_LINKERROR: return {" (held down after a LinkError until AOU_SW_RESET, requesting ",
                             "nothing: the restart is software's; guide 6.6.2-6.6.3, MAS 7.3.6)"};
      BRG_LINKDOWN:  return {" (Adapter in LinkReset/Disabled: Link Status is Down and the IP ",
                             "requests nothing; UCIe r3.0 Table 10-3, guide 6.6.2)"};
      default:       return "";
    endcase
  endfunction

  // The FDI-M rules, by the index of the output they compare, and their
  // comparisons and mismatches for the ledger (aou_fdi_layer flushes them).
  static const string RULE[7] = '{"FDI-M01", "FDI-M02", "FDI-M03", "FDI-M04", "FDI-M05",
                                   "FDI-M06", "FDI-M07"};
  int unsigned    n_cmp[7];
  int unsigned    n_bad[7];

  // One comparison of output idx: 1 when it has differed from the prediction
  // for ref_slack + 1 cycles, the cycle to report it. The caller formats the
  // report only then, so a matching clock builds no strings.
  local function bit cmp(int unsigned idx, bit ok);
    if (cfg.checks_en) n_cmp[idx]++;
    if (ok) begin
      miss[idx] = 0;
      return 1'b0;
    end
    miss[idx]++;
    return miss[idx] == ref_slack + 1;
  endfunction

  local function void mismatch(int unsigned idx, string what, string detail);
    n_mismatch++;
    if (!cfg.checks_en) return;
    n_bad[idx]++;
    `uvm_error(get_type_name(), $sformatf("%s: %s mismatch in %s: %s", RULE[idx], what,
                                          st.name(), detail))
  endfunction

  // A protocol-layer LinkError that ends (the Adapter reports LinkError, the
  // FSM leaves LINKERROR, or the test ends) without lp_linkerror ever high.
  local function void check_linkerror_raised();
    if (st != BRG_LINKERROR || !le_by_req || le_seen) return;
    if (cfg.checks_en) n_cmp[6]++;
    if (!le_raised)
      mismatch(6, "lp_linkerror", "DUT 0, never raised in this protocol-layer LinkError");
  endfunction

  function void final_check();
    check_linkerror_raised();
  endfunction

  function void step(ucie_lsm_obs_t o, aou_brg_obs_t b);
    bit ok;
    bit rx_sts_exp;
    logic [3:0] fsm_code;
    aou_brg_state_e nxt;
    if (!o.rst_n) begin
      st = BRG_RESET;
      foreach (miss[i]) miss[i] = 0;
      prev_clk_req = 1'b0;
      prev_rx_req = 1'b0;
      prev_rx_sts = 1'b0;
      le_by_req = 1'b0;
      le_seen = 1'b0;
      le_raised = 1'b0;
      le_fell = 1'b0;
      le_sw_reset = 1'b0;
      rt_nop_done = 1'b0;
      wake_q = 1'b0;
      ld_disabled = 1'b0;
      tie = 1'b0;
      return;
    end

    if (tie) begin
      tie = 1'b0;
      if (b.fsm_state inside {FDI_STS_LINKRESET, FDI_STS_DISABLED}) begin
        st = BRG_LINKDOWN;
        wake_q = 1'b0;  // acknowledged since before ACTIVE, so it falls at once
      end
      moved(tie_st, st);
    end
    fsm_code = sts_code(pred_fsm(), ok);
    if (st == BRG_RETRAIN) begin
      if (cmp(0, o.lp_state_req == req_code(rt_nop_done ? LSM_REQ_ACTIVE : LSM_REQ_NOP)))
        mismatch(0, "lp_state_req", $sformatf(
                 "DUT 0x%0h, expected LSM_REQ_NOP in the first cycle, then LSM_REQ_ACTIVE",
                 o.lp_state_req));
      rt_nop_done = 1'b1;
    end else begin
      if (cmp(0, o.lp_state_req == req_code(pred_req())))
        mismatch(0, "lp_state_req", $sformatf("DUT 0x%0h, expected %s%s", o.lp_state_req,
                                              pred_req().name(), why()));
    end
    if (cmp(1, o.wake_req == wake_q))
      mismatch(1, "lp_wake_req", $sformatf("DUT %0b, pl_wake_ack %0b%s", o.wake_req, o.wake_ack,
                                           why()));
    if (cmp(2, o.clk_ack == prev_clk_req))
      mismatch(2, "lp_clk_ack", $sformatf("DUT %0b", o.clk_ack));
    // lp_rx_active_sts rises on pl_rx_active_req outside Reset/LinkError and,
    // once high, falls only after the request has (UCIe r3.0 10.2.7), whatever
    // the state. A drop while the request is still high is wrong in the cycle
    // it happens, even if ref_slack is raised, since a one-cycle glitch would
    // hide under any allowance; it gets its own message, and FDI-R28 in the
    // monitor only catches late drops.
    rx_sts_exp = prev_rx_req && (prev_rx_sts || !(st inside {BRG_RESET, BRG_LINKERROR}));
    if (prev_rx_sts && prev_rx_req && !o.rx_active_sts) begin
      if (cfg.checks_en) n_cmp[3]++;
      mismatch(3, "lp_rx_active_sts",
               "DUT 0, fell while pl_rx_active_req is still high (UCIe r3.0 10.2.7)");
    end else begin
      if (cmp(3, o.rx_active_sts == rx_sts_exp))
        mismatch(3, "lp_rx_active_sts", $sformatf("DUT %0b, expected %0b", o.rx_active_sts,
                                                  rx_sts_exp));
    end
    if (cmp(4, b.fsm_state == fsm_code))
      mismatch(4, "O_FDI_FSM_STATE", $sformatf("DUT 0x%0h, expected 0x%0h (%s)", b.fsm_state,
                                               fsm_code, pred_fsm().name()));
    if (cmp(5, b.link_up == (st == BRG_ACTIVE)))
      mismatch(5, "O_FDI_LINK_UP", $sformatf("DUT %0b%s", b.link_up, why()));
    if (st != BRG_LINKERROR) begin
      if (cmp(6, !o.linkerror)) mismatch(6, "lp_linkerror", $sformatf("DUT %0b", o.linkerror));
    end else if (le_by_req && !le_seen) begin
      // High from the first clock in LINKERROR (unless ref_slack is raised);
      // once high it holds until the Adapter reports LinkError (the Adapter
      // LSM follows RDI there).
      if (!le_raised) begin
        if (cmp(6, o.linkerror))
          mismatch(6, "lp_linkerror", {"DUT 0, not raised on entry to LINKERROR for ",
                                       "this protocol-layer LinkError (UCIe r3.0 Table 10-3)"});
      end else if (!o.linkerror && !le_fell) begin
        if (cfg.checks_en) n_cmp[6]++;
        mismatch(6, "lp_linkerror",
                 "DUT 0, fell before the Adapter reported LinkError (UCIe r3.0 Table 10-3)");
        le_fell = 1'b1;
      end
    end else begin
      if (cmp(6, !o.linkerror))
        mismatch(6, "lp_linkerror", le_by_req ?
                 "DUT 1, still high after the Adapter reported LinkError (guide 6.6.3)" :
                 "DUT 1 in a LinkError the Adapter entered on its own (guide 6.6.3)");
    end
    if (st == BRG_LINKERROR && o.linkerror) le_raised = 1'b1;

    nxt = next_state(o, b);
    // A software LinkError request outside ACTIVE and RETRAIN is ignored (guide
    // 6.6.3): the prediction stays on its path, so a DUT that takes it, then or
    // later, differs from it.
    if (b.sw_linkerror && cov != null && nxt != BRG_LINKERROR && nxt != BRG_LINKDOWN &&
        !(st inside {BRG_ACTIVE, BRG_RETRAIN, BRG_LINKERROR, BRG_LINKDOWN}))
      cov.sample_inject_ignored(st);
    if (nxt != BRG_LINKERROR || o.sts == LSM_LINKERROR) check_linkerror_raised();
    // Interim expectation, taken from the RTL until the guide says which input
    // the LINKERROR exit timing counts from (see the header): the software
    // reset seen in LINKERROR is recorded and the exit follows from the
    // recorded flag, so the reset counts from the next clock and, when it
    // comes last, the outputs change two clocks after it.
    if (st == BRG_LINKERROR && b.sw_reset) le_sw_reset = 1'b1;
    if (nxt == BRG_LINKERROR && st != BRG_LINKERROR) begin
      le_by_req = o.sts != LSM_LINKERROR;
      le_seen = 1'b0;
      le_raised = 1'b0;
      le_fell = 1'b0;
      le_sw_reset = 1'b0;
    end
    if (nxt == BRG_LINKERROR && o.sts == LSM_LINKERROR) le_seen = 1'b1;
    if (nxt == BRG_RETRAIN && st != BRG_RETRAIN) rt_nop_done = 1'b0;
    if (o.sts inside {LSM_LINKRESET, LSM_DISABLED}) ld_disabled = o.sts == LSM_DISABLED;
    if (st inside {BRG_ACTIVE, BRG_RETRAIN} && nxt == BRG_LINKERROR &&
        o.sts inside {LSM_LINKRESET, LSM_DISABLED}) begin
      tie = 1'b1;
      tie_st = st;
    end else if (nxt != st) begin
      moved(st, nxt);
    end
    st = nxt;
    // The request moves only when the acknowledge has caught up with it.
    if (wake_q == o.wake_ack) wake_q = wake_wanted();
    else if (cov != null && wake_q != wake_wanted())
      cov.sample_wake(wake_q ? BRG_WK_HELD : BRG_WK_WAITS);
    if (cov != null && o.linkerror && lsm_gated(o.sts)) cov.sample_wake(BRG_WK_LINKERROR);
    prev_clk_req = o.clk_req;
    prev_rx_req = o.rx_active_req;
    prev_rx_sts = o.rx_active_sts;
  endfunction

  local function void moved(aou_brg_state_e from, aou_brg_state_e to);
    `uvm_info(get_type_name(), $sformatf("%s -> %s", from.name(), to.name()), UVM_MEDIUM)
    if (cov != null) cov.sample_brg(from, to);
  endfunction

  local function aou_brg_state_e next_state(ucie_lsm_obs_t o, aou_brg_obs_t b);
    bit pl_reset = o.sts == LSM_RESET;
    bit pl_active = o.sts == LSM_ACTIVE;
    bit pl_linkerror = o.sts == LSM_LINKERROR;
    bit activate = b.sw_activate || b.int_activate;
    bit linkerror_req = b.req_linkreset || b.sw_linkerror;
    bit pl_linkdown = o.sts inside {LSM_LINKRESET, LSM_DISABLED};
    if (pl_linkerror && st != BRG_LINKERROR) return BRG_LINKERROR;
    if (pl_linkdown && !(st inside {BRG_LINKERROR, BRG_LINKDOWN}) &&
        !(st inside {BRG_ACTIVE, BRG_RETRAIN} && linkerror_req))
      return BRG_LINKDOWN;
    case (st)
      BRG_RESET:         if (pl_reset && o.inband_pres) return BRG_WAIT_PRESENCE;
      BRG_WAIT_PRESENCE: begin
        if (activate || o.clk_req) return BRG_WAKE_ASSERT;
        if (!o.inband_pres) return BRG_RESET;
      end
      BRG_WAKE_ASSERT:   return BRG_WAKE_WAIT_ACK;
      BRG_WAKE_WAIT_ACK: begin
        if (wake_q && o.wake_ack) return BRG_REQ_ACTIVE;
        if (!o.inband_pres && pl_reset) return BRG_RESET;
      end
      BRG_REQ_ACTIVE:    begin
        if (pl_active && o.rx_active_req) return BRG_ACTIVE;
        if (!o.inband_pres && pl_reset) return BRG_RESET;
      end
      BRG_ACTIVE:        begin
        if (linkerror_req) return BRG_LINKERROR;
        if (o.sts == LSM_RETRAIN) return BRG_RETRAIN;
        if (o.sts == LSM_L1) return BRG_L1;
        if (pl_reset) return BRG_RESET;
      end
      BRG_LINKERROR:     if (pl_reset && le_sw_reset) return BRG_RESET;
      BRG_RETRAIN:       begin
        if (linkerror_req) return BRG_LINKERROR;
        if (pl_active) return BRG_ACTIVE;
      end
      BRG_LINKDOWN:      if (pl_reset) return BRG_RESET;
      BRG_L1:            begin
        if (o.clk_req) return BRG_L1_CLK_WAKE;
        if (activate) return BRG_WAKE_ASSERT;
        if (pl_reset) return BRG_RESET;
      end
      BRG_L1_CLK_WAKE:   return BRG_WAKE_ASSERT;
      default:           return BRG_RESET;
    endcase
    return st;
  endfunction
endclass
