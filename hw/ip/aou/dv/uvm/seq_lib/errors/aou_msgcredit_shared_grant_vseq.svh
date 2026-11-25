// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The remote die's initial CrdtGrant in the same flit as its ActivateAck must
// end the DUT's MsgCredit wait (MAS software-operation 7.1/7.2.3: the
// time-out is for a CreditGrant that is not received). AoU v0.8 section 4.4
// puts an Activation message alone in its flit; the relaxation that lets one
// CrdtGrant follow an ActivateReq or ActivateAck in its flit is pending in
// tenstorrent/tt-oca-harness-aou#127, and the DUT itself sends that layout on
// every activation, so its RX has to take it.
//
// Software sets the MsgCredit time-out (+tmo, default 0: 2^18 cycles, the
// minimum) and activates the DUT first, so the remote die answers with its
// ActivateAck and the grant shares that flit (+act_share_pct, default 100 in
// the test; 0 is the control, with the grant one flit later). The remote die
// returns credit the way the DUT does, header MsgCredit after the initial
// grant, so no later CrdtGrant can end the wait in its place. Traffic runs,
// then 4% past the time-out LP_LINKRESET.MSGCREDIT_ERR must read 0, no
// INT_REQ_LINKRESET may have risen, both sides must still be ENABLED and
// traffic must still work.
//
// Test intent: the remote model's record of its Activation flits must show
// the layout the test asked for (the grant beside the ActivateAck at 100,
// never at 0) and exactly one CrdtGrant for the activation, or the scenario
// did not exercise what it claims.
// Knobs: +tmo=0..7 +act_share_pct=N (base test).
class aou_msgcredit_shared_grant_vseq extends aou_link_base_vseq;
  `uvm_object_utils(aou_msgcredit_shared_grant_vseq)

  // aou_l3_cov::act_layout() values of an ActivateAck flit.
  localparam int ACK_ALONE = 2;
  localparam int ACK_GRANT = 3;

  function new(string name = "aou_msgcredit_shared_grant_vseq");
    super.new(name);
  endfunction

  task body();
    int tmo = arg_int("tmo", 0);
    int unsigned cycles = 1 << (tmo + 18);
    int unsigned share = cfg.l3_cfg.pol.act_share_pct;
    aou_t1_feature_cfg f = aou_t1_feature_cfg::type_id::create("f");
    aou_l3_model m = env.l3.model;
    aou_core rm = p_sequencer.regs;
    int unsigned alone0, shared0, grants0, alone, shared, grants;
    `uvm_info(get_type_name(), $sformatf("MsgCredit time-out %0d cycles, act_share=%0d%%",
                                         cycles, share), UVM_LOW)
    link_up();
    f.msgcredit_timeout = tmo;
    program_cfg(f);
    alone0 = m.tx_act_layout[ACK_ALONE];
    shared0 = m.tx_act_layout[ACK_GRANT];
    grants0 = m.tx_grants;
    sw_activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    alone = m.tx_act_layout[ACK_ALONE] - alone0;
    shared = m.tx_act_layout[ACK_GRANT] - shared0;
    `uvm_info(get_type_name(), $sformatf("remote ActivateAck flits: %0d with the grant, %0d alone",
              shared, alone), UVM_LOW)
    if (share == 100 && (shared == 0 || alone != 0))
      `uvm_error(get_type_name(), $sformatf({"T1-L58: act_share_pct=100 but the remote ",
                 "ActivateAck flits were %0d with the CrdtGrant, %0d alone"}, shared, alone))
    if (share == 0 && (shared != 0 || alone == 0))
      `uvm_error(get_type_name(), $sformatf({"T1-L58: act_share_pct=0 but the remote ",
                 "ActivateAck flits were %0d with the CrdtGrant, %0d alone"}, shared, alone))
    check_traffic(num_txns);
    // The wait starts at the ActivateAck, before activation completed.
    wait_cycles(cycles + cycles / 25);
    grants = m.tx_grants - grants0;
    if (grants != 1)
      `uvm_error(get_type_name(), $sformatf({"T1-L58: the remote die sent %0d CrdtGrant ",
                 "messages for the activation, expected only the initial one"}, grants))
    check_field(rm.lp_linkreset.msgcredit_err, 0, "T1-L57",
                "the CrdtGrant came with the ActivateAck");
    if (irq_rises("INT_REQ_LINKRESET") != 0)
      `uvm_error(get_type_name(), "T1-L57: INT_REQ_LINKRESET after a CrdtGrant was received")
    if (!env.status.enabled || l3_state() != AOU_LS_ENABLED)
      `uvm_error(get_type_name(), $sformatf({"T1-L57: link not ENABLED past the time-out ",
                 "(DUT %s, remote %s)"}, env.status.enabled ? "ENABLED" : "not ENABLED",
                 l3_state().name()))
    check_traffic(num_txns);
    sw_deactivate(AOU_T1_BY_APB);
  endtask
endclass
