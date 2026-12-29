// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Activation messages in the wrong state (ports of
// ucie_axi_fdi_invalid_msgs_test and _en2dis_test, extended to every state
// and opcode). The DUT is held in DISABLED, ACTIVATE (its ActivateReq not
// answered), ENABLED or DEACTIVATE (its DeactivateReq not answered), and the
// remote die sends one opcode regardless of state. The message is outside the
// protocol, so the bench gives up on the activation handshake from the
// injection until the recovery's core reset (aou_t1_env::give_up()) and judges
// only the detection the MAS documents. MAS §7.2.3 says which opcodes are
// invalid in each state; for those the DUT sets INVALID_ACTMSG_ERR, captures
// the opcode in INVALID_ACTMSG_INFO, raises INT_REQ_LINKRESET (unless masked;
// MAS 7.2.3: masking also withholds the FDI LinkReset request) and answers
// none of them: the MAS's activation flow sends no ActivateAck or
// DeactivateAck after an invalid activation message, and AoU v0.8 8.3.3
// makes the out-of-step Req/Ack an error and 8.4 transmits nothing in that
// state. An invalid ActivateReq raises no
// INT_ACTIVATE_START (MAS 7.2.3/7.3.5).
// With the mask set nothing asks for LinkReset, so the link stays up, and the
// activation FSM is DISABLED after the invalid message (MAS 7.3): there a second
// message with another opcode MAS 7.2.3 lists as invalid in DISABLED follows
// before software clears the error, and INVALID_ACTMSG_INFO must then hold the
// later opcode (MAS 7.2.3: it reports the latest one).
// The remaining opcodes (an ActivateAck in DISABLED, a DeactivateAck in
// ENABLED) are ones MAS §7.2.3 does not list as invalid but AoU v0.8 8.3.3
// calls out of step: no compliant peer sends them, and no detection is
// documented, so nothing is judged before the recovery, whose first step,
// the write-1 clear of the LinkReset cause, is checked. The log records
// whether the DUT requested LinkReset, and env.status records what it did
// with a DeactivateAck in ENABLED (cg_stray_dack) up to the recovery.
// Every case then ends with the documented recovery (the LinkReset sequence:
// the cause cleared, the link down, AOU_SW_RESET, re-activation), after which
// the link must be ENABLED on both sides (T1-L16), carry traffic and
// deactivate.
// +reps and the pl_trdy knobs keep the DUT's TX stage busy when the invalid
// ActivateReq arrives, where an Ack queued by mistake would still go out.
// Knobs:
// +state=disabled|activate|enabled|deactivate|all
// +op=act_req|act_ack|deact_req|deact_ack|all
// +mask=0|1 +reps=N (each case N times, default 1) +T1_TXN.
class aou_invalid_actmsg_vseq extends aou_link_base_vseq;
  `uvm_object_utils(aou_invalid_actmsg_vseq)

  typedef enum {ST_DISABLED, ST_ACTIVATE, ST_ENABLED, ST_DEACTIVATE} st_e;

  bit                mask;
  aou_t1_feature_cfg reprog;   // what software programs again after AOU_SW_RESET
  bit                lr_seen;  // result of linkreset_seen()

  function new(string name = "aou_invalid_actmsg_vseq");
    super.new(name);
  endfunction

  static function string op_name(bit [3:0] op);
    case (op)
      AOU_ACT_REQ:   return "act_req";
      AOU_ACT_ACK:   return "act_ack";
      AOU_DEACT_REQ: return "deact_req";
      default:       return "deact_ack";
    endcase
  endfunction

  // MAS §7.2.3: DISABLED/ACTIVATE take only Activate*, ENABLED/DEACTIVATE
  // only Deactivate*.
  static function bit invalid(st_e s, bit [3:0] op);
    return (s inside {ST_DISABLED, ST_ACTIVATE}) ? op inside {AOU_DEACT_REQ, AOU_DEACT_ACK}
                                                 : op inside {AOU_ACT_REQ, AOU_ACT_ACK};
  endfunction

  // Opcodes that are part of a normal handshake in that state, not tested.
  static function bit normal(st_e s, bit [3:0] op);
    return (s == ST_DISABLED && op == AOU_ACT_REQ) ||
           (s == ST_ACTIVATE && op inside {AOU_ACT_REQ, AOU_ACT_ACK}) ||
           (s == ST_ENABLED && op == AOU_DEACT_REQ) ||
           (s == ST_DEACTIVATE && op inside {AOU_DEACT_REQ, AOU_DEACT_ACK});
  endfunction

  task body();
    string st_arg = arg_str("state", "all");
    string op_arg = arg_str("op", "all");
    st_e states[$];
    bit [3:0] ops[$];
    int unsigned n_invalid = 0;
    int unsigned n_permitted = 0;
    int unsigned reps = arg_int("reps", 1);
    mask = 1'(arg_int("mask", 0));
    for (int s = ST_DISABLED; s <= ST_DEACTIVATE; s++) begin
      string nm = (s == ST_DISABLED) ? "disabled" : (s == ST_ACTIVATE) ? "activate" :
                  (s == ST_ENABLED) ? "enabled" : "deactivate";
      if (st_arg == "all" || st_arg == nm) states.push_back(st_e'(s));
    end
    for (int o = 0; o < 4; o++)
      if (op_arg == "all" || op_arg == op_name(4'(o))) ops.push_back(4'(o));
    if (states.size() == 0 || ops.size() == 0)
      `uvm_fatal(get_type_name(), {"nothing to run for +state=", st_arg, " +op=", op_arg})
    foreach (states[i]) foreach (ops[j]) begin
      if (normal(states[i], ops[j])) continue;
      if (invalid(states[i], ops[j])) n_invalid += reps;
      else n_permitted += reps;
    end
    // A permitted opcode may end in LinkReset, which software recovers from;
    // the interrupt itself is then not an error.
    if (!mask && n_invalid + n_permitted != 0)
      expect_event("INT_REQ_LINKRESET", n_invalid, n_invalid + n_permitted);
    // The injected opcode is out of sequence by the spec: giving the
    // activation handshake up (env.give_up()) expects AOU-R40 until the
    // recovery's reset, since AOU_FDI_CHECKER reports the injected message and
    // the model the DUT's answer to it. The model's count is checked per
    // invalid opcode below.
    reprog = aou_t1_feature_cfg::type_id::create("reprog");
    if (mask) reprog.mask_invalid_actmsg = 1;
    program_cfg(reprog);
    link_up();
    foreach (states[i]) foreach (ops[j]) begin
      if (normal(states[i], ops[j])) continue;
      repeat (reps) run_case(states[i], ops[j]);
    end
  endtask

  function int unsigned model_r40();
    return cfg.l3_cfg.chk.count("AOU-R40", "aou_l3_model");
  endfunction

  // Brings the DUT to state s with the remote die holding back its answer.
  task enter(st_e s);
    aou_l3_cfg c = cfg.l3_cfg;
    case (s)
      ST_ACTIVATE: begin
        c.auto_ack = 1'b0;
        c.auto_activate = 1'b0;
        ensure_link();
        dut_activate(AOU_T1_BY_APB);
        wait_l3(AOU_LS_ACTIVATE, cfg.act_timeout);
        if (!l3_ok) `uvm_error(get_type_name(), "T1-L13: no ActivateReq from the DUT")
      end
      ST_ENABLED: sw_activate();
      ST_DEACTIVATE: begin
        aou_reg_activation_seq d = aou_reg_activation_seq::type_id::create("d");
        sw_activate();
        traffic(AOU_T1_BOTH_DIRS, num_txns);
        drain();
        c.auto_deact_ack = 1'b0;
        c.auto_deactivate = 1'b0;
        prep_reg(d);
        d.op = AOU_REG_DEACTIVATE;
        d.wait_done = 1'b0;
        d.start(null);
        wait_l3(AOU_LS_DEACTIVATE, cfg.act_timeout);
        if (!l3_ok) `uvm_error(get_type_name(), "T1-L13: no DeactivateReq from the DUT")
      end
      default: ;
    endcase
  endtask

  task restore_l3();
    aou_l3_cfg c = cfg.l3_cfg;
    c.auto_ack = 1'b1;
    c.auto_activate = 1'b1;
    c.auto_deact_ack = 1'b1;
    c.auto_deactivate = 1'b1;
  endtask

  task run_case(st_e s, bit [3:0] op);
    int unsigned r40;
    int unsigned le0;
    int unsigned ia0;
    int unsigned irq0 = irq_rises("INT_REQ_LINKRESET");
    bit bad = invalid(s, op);
    `uvm_info(get_type_name(), $sformatf("case: %s in %s (%s)", op_name(op), s.name(),
                                         bad ? "invalid" : "permitted by the MAS"), UVM_LOW)
    enter(s);
    r40 = model_r40();
    le0 = env.lsm.drv.n_le_react;
    // Software first finishes servicing the activation it was handling; from
    // the injection on it services only the recovery (the env ISR would wait
    // for an ENABLED that the reset ends); recover() turns the ISR back on.
    env.sw_isr.wait_idle();
    env.sw_isr.enable = 1'b0;
    ia0 = irq_rises("INT_ACTIVATE_START");
    // Out-of-protocol input: the activation rules the record covers are not
    // judged until the recovery's core reset, beyond the detection checked
    // here.
    env.give_up(AOU_UJ_LINK);
    inject(op_name(op));
    wait_cycles(1000);
    if (bad) begin
      int unsigned acks = model_r40() - r40;
      // MAS §7.2.3/§7.3.5: a late ActivateReq requests LinkReset, "not this
      // interrupt", and does not start a second handshake.
      if (op == AOU_ACT_REQ && irq_rises("INT_ACTIVATE_START") != ia0)
        `uvm_error(get_type_name(), $sformatf(
                   "T1-L25: INT_ACTIVATE_START on an invalid ActivateReq in %s", s.name()))
      check_linkreset_status("invalid_actmsg_err", int'(op));
      if (!mask && irq_rises("INT_REQ_LINKRESET") == irq0)
        `uvm_error(get_type_name(), "T1-L14: no INT_REQ_LINKRESET for an invalid opcode")
      // No invalid activation message is answered. The MAS's invalid-message
      // table (LinkReset Error Reporting) lists each opcode checked here as
      // invalid in this state, and its activation flow says that on such an
      // error the FSM goes to DISABLED and "no ActivateAck or DeactivateAck
      // is sent afterwards"; AoU v0.8 8.3.3/8.4 make the out-of-step message
      // an error, in which nothing is transmitted. So the DUT sends no Ack of
      // any kind until the recovery's reset, whatever the opcode. The check
      // counts, in the 1000 cycles after the message, the Activation messages
      // from the DUT that the remote-die model finds out of sequence for its
      // own handshake state, and expects none. The model is held in the state
      // it entered, so any ActivateAck or DeactivateAck counts.
      if (acks != 0)
        `uvm_error(get_type_name(), $sformatf(
                   "T1-L15: %0d answers to an invalid %s in %s, expected none%s", acks,
                   op_name(op), s.name(), env.lsm.drv.n_le_react != le0 ?
                   " (the Adapter entered LinkError on lp_linkerror)" : ""))
      if (mask) begin
        bit [3:0] op2 = (op == AOU_DEACT_ACK) ? AOU_DEACT_REQ : AOU_DEACT_ACK;
        `uvm_info(get_type_name(), $sformatf("%s before the error is cleared", op_name(op2)),
                  UVM_LOW)
        inject(op_name(op2));
        wait_cycles(1000);
        check_linkreset_status("invalid_actmsg_err", int'(op2));
      end
    end else begin
      // Not invalid by the MAS but out of step by the spec: no detection is
      // documented, so nothing is judged. The log records what the DUT did
      // once the remote die has nothing left to send it (bounded).
      settle(irq0);
      `uvm_info(get_type_name(), $sformatf("%s in %s: %s; recovering", op_name(op), s.name(),
                lr_seen ? "the DUT requested LinkReset" : "no LinkReset request"), UVM_LOW)
    end
    // The stray DeactivateAck's coverage window ends here, before the
    // recovery's own link loss.
    env.status.close_stray();
    restore_l3();
    recover_after(s, op);
  endtask

  // The documented recovery from an out-of-protocol activation message
  // (MAS 7.2.3, the LinkReset sequence): clear the cause, the link goes down,
  // AOU_SW_RESET, re-activation. The core reset ends the window; from there the
  // link must be ENABLED on both sides, carry traffic and deactivate again.
  task recover_after(st_e s, bit [3:0] op);
    clear_linkreset_status(p_sequencer.regs.lp_linkreset.invalid_actmsg_err);
    recover(reprog);
    for (int unsigned n = 0; n < cfg.act_timeout &&
                             !(l3_state() == AOU_LS_ENABLED && env.status.enabled); n++)
      wait_cycles(1);
    if (!(l3_state() == AOU_LS_ENABLED && env.status.enabled))
      `uvm_error(get_type_name(), $sformatf(
                 "T1-L16: not ENABLED on both sides after the recovery from a %s in %s",
                 op_name(op), s.name()))
    check_traffic(num_txns);
    sw_deactivate(AOU_T1_BY_APB);
  endtask

  // Bounded wait for the DUT's reaction: until the remote die has nothing left
  // to send it (no queued message, no flit on the FDI), then the status
  // watcher's reaction time, or until INT_REQ_LINKRESET rises past irq0. Sets
  // lr_seen. Nothing is judged.
  task settle(int unsigned irq0);
    for (int unsigned n = 0; n < cfg.act_timeout && !env.status.remote_tx_idle() &&
                             irq_rises("INT_REQ_LINKRESET") == irq0; n++)
      wait_cycles(1);
    for (int unsigned i = 0; i <= aou_t1_status::REACT_CYCLES &&
                             irq_rises("INT_REQ_LINKRESET") == irq0; i++)
      wait_cycles(1);
    linkreset_seen(irq0);
  endtask

  // INT_REQ_LINKRESET rose past irq0, or, with the source masked, the sticky
  // INVALID_ACTMSG_ERR bit is set.
  task linkreset_seen(int unsigned irq0);
    uvm_reg_data_t v;
    lr_seen = irq_rises("INT_REQ_LINKRESET") > irq0;
    if (lr_seen || !mask) return;
    rd(p_sequencer.regs.lp_linkreset.invalid_actmsg_err, v);
    lr_seen = v == 1;
  endtask

endclass
