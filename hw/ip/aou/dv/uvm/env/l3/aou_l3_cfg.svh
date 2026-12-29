// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Configuration of one L3 remote-die protocol model.
class aou_l3_cfg extends uvm_object;
  `uvm_object_utils(aou_l3_cfg)

  aou_spec_rev_e     spec_rev = AOU_SPEC_V07;
  int unsigned       rp_count = 1;
  // The DUT's RP count; 0: the same as ours. When they differ the link uses the
  // smaller (MAS 3.10.1, AoU v0.8 6.2): AXI messages stay below it, and when we
  // are the larger side we advertise no credit for the RPs beyond it. A larger
  // DUT cannot be configured down, so its extra-RP credits are ignored here.
  int unsigned       peer_rp_count = 0;
  bit [1:0]          fdid = 2'd0;
  // Bytes per FDI beat of the link the model talks over (32, 64, 128 or 256);
  // 0 when not known. Coverage only (cg_grant_slot): a 256-byte FDI moves a
  // whole flit per beat, and its receiver decodes both halves at once.
  int unsigned       fdi_bytes;
  // FH byte 0 placed in every TX flit (Protocol Identifier in [7:6]); L1 may
  // overwrite the adapter bytes.
  bit [7:0]          fh_byte0 = 8'hC0;

  // Modelled RX buffer per RP and class, in granules: the credits advertised
  // to the DUT at activation.
  int unsigned       rx_depth[AOU_CC_NUM] = '{64, 64, 256, 256, 32};
  // Per RP and class: that buffer has no space, so nothing is advertised for it.
  bit                rx_starve[AOU_RP_MAX][AOU_CC_NUM];
  aou_cred_ret_e     ret_policy[AOU_CC_NUM] =
      '{AOU_RET_ON_CONSUME, AOU_RET_ON_CONSUME, AOU_RET_ON_CONSUME, AOU_RET_IMMEDIATE,
        AOU_RET_IMMEDIATE};
  int unsigned       ret_delay = 4;      // ticks, for AOU_RET_DELAYED
  // TX counter maximum: credits granted beyond it saturate (6.4).
  int unsigned       tx_cred_max = 2048;
  // Granules each of the DUT's TX credit counters holds, per RP and class, its
  // Tx Max Credit (MAS 3.9): the RTL's RPn_*_MAX_CREDIT default (the MAS gives
  // no figure). AOU_FDI_CHECKER's shadow counters hold as many (CRD_CAPACITY).
  int unsigned       dut_tx_cred_max = 2048;
  // Most credit the DUT may advertise per RP and class (its RX FIFO, MAS 3.9);
  // 0: not known, unchecked (T1-C40).
  int unsigned       dut_max_cred[AOU_RP_MAX][AOU_CC_NUM];
  // Our DeactivateReq goes out once our queued messages are sent, with our
  // requests still unanswered; they are answered after the next activation
  // (MAS 7.3.4: a request crossing the partner's DeactivateReq).
  bit                deact_own_open;
  // PropertyReq of our DeactivateReq. The bench keeps it 0: v0.8 reserves the
  // bit and defines no reaction to it.
  bit                deact_prop;
  // v0.8 Ch. 11: the ProfileID/Rev/Opt our ActivateReq announces per RP (RPs
  // beyond rp_count send 0, the fields being reserved for an absent RP).
  // Default 0/0/0, the Basic Profile. Informational: nothing acts on them.
  bit [4:0]          profile_id[AOU_RP_MAX];
  bit [4:0]          profile_rev[AOU_RP_MAX];
  bit [15:0]         profile_opt[AOU_RP_MAX];
  // AOU_CON0.DEACTIVATE_FORCE (implementation-defined, MAS software-operation
  // 7.1): when software last started writing it while the DUT could deactivate
  // (aou_t1_force_deact_chk sets it; -1: never), and how long after that the
  // DUT's DeactivateReq may follow. Within that window, and only there, a DUT
  // DeactivateReq may carry the PropertyReq mark the RTL gives a forced one.
  realtime           force_deact_t = -1;
  realtime           force_deact_win = 0;

  // Link controller.
  bit                auto_activate = 1'b1;   // answer a peer ActivateReq with our own
  bit                auto_ack = 1'b1;
  bit                auto_deactivate = 1'b1;
  bit                auto_deact_ack = 1'b1;
  // Received flits by which our DeactivateAck, and our own deactivation, are
  // held after the peer's DeactivateReq (0: at once). "In a timely manner"
  // (8.4) sets no bound; a stimulus knob, not a mode.
  int unsigned       deact_ack_hold;
  bit                ack_first;              // our Ack before our own Req
  // Our next Activation message waits until our initial CrdtGrant has gone
  // (with ack_first: Ack, grant, then Req, so the peer has credit before it
  // sends the last activation message).
  bit                act_req_after_grant;
  bit                initial_grant = 1'b1;   // CrdtGrant right after our ActivateAck
  // Hold the DUT to the Activation placement added after v0.7.1, whatever the
  // wire format (+v0p9draft, aou_t1_env_cfg::v0p9draft). Today that is 4.4 as
  // the v0.9 draft words it: an Activation message shares its flit with
  // nothing but one CrdtGrant after an ActivateReq/Ack or responses after a
  // DeactivateReq (AOU-R6). Off, the DUT is held to v0.7.1: at most one
  // Activation message per flit, at G0. Our own flits always follow and are
  // checked against the draft. The v0.8 limit of 2 other Misc per half-flit
  // (AOU-R7) is checked on every flit either way.
  bit                v0p9draft = 1'b0;
  // v0.8: an out-of-sequence Req/Ack moves the link to ERROR (8.3.3).
  bit                error_state_en = 1'b1;
  // Request credits are advertised until we are DISABLED, past our own
  // DeactivateAck (v0.8 8.4 permits it): the widest window the spec allows, so
  // on by default. Those sent while the DUT's final DeactivateAck is on its way
  // reach a DUT already DISABLED, which must drop them. Off: they stop at our
  // DeactivateAck, as the DUT's do (MAS 7.3.1).
  bit                late_adv = 1'b1;
  // Stimulus for late_adv: granules per request class (WriteReq, ReadReq,
  // WriteData) and RP held back from each activation's advertisement and
  // released when our DeactivateReq goes out, so that credit-only flits follow
  // it while the DUT's final DeactivateAck may already be on its way. 0: none.
  int unsigned       late_adv_hold;
  // Stimulus: the first flit with late request credit (late_adv_hold) puts it
  // in a CrdtGrant at G47, and the flit that would continue it in G0 is not
  // sent: nothing more goes to the DUT until a link down drops that half
  // message (aou_l3_model::link_down()). The test must take the link down
  // after the deactivation, or the next activation waits forever.
  bit                cut_late_grant;

  // Checks on the DUT.
  bit                chk_deact_quiesce = 1'b1;   // AOU-R33
  bit                chk_end_state = 1'b1;       // AOU-R28/R36 at end of test
  // T1-C45: the DUT's credits and request messages keep to the MAS 7.3.1
  // deactivation windows, which are narrower than v0.8 8.4. Off where the
  // peer is another model, which advertises across the full v0.8 window.
  bit                chk_deact_crd_window = 1'b1;
  // AOU-R31: once quiescent in ENABLED, every credit the DUT advertised is
  // back within cred_return_cycles (MAS 7.1: LP threshold 0 still launches a
  // flit for pending MsgCredit-header credits).
  bit                chk_cred_return = 1'b1;
  int unsigned       cred_return_cycles = 4000;
  // T1-C47: every credit we granted is credit the DUT can use. At end of test
  // the T1 bench holds back one class's credit at a time and offers the DUT
  // more work of that class than it holds credit for (aou_crd_usable_vseq);
  // an RP whose T1-C43 wait for the class reaches cred_usable_quiet cycles
  // (+crd_usable_quiet) must hold less than one message's worth.
  bit                chk_cred_usable = 1'b1;
  int unsigned       cred_usable_quiet = 400;

  // Responder: DUT requests go to l4a. With resp_fork each request runs in
  // its own thread: requests with different IDs execute concurrently and their
  // responses may reorder, while same-ID requests on an RP start in arrival
  // order (a write lands before the next same-ID one) and respond in order.
  // Otherwise requests are served in arrival order per RP and class.
  aou_l4a_if_c       l4a;
  // The remote die's downstream never drains while set: the responder takes
  // no request out of the modelled RX buffer, so no credit is freed on
  // consume and no response is sent (sustained backpressure). Set it with
  // aou_l3_agent::set_rx_stall(), which wakes the responder.
  bit                rx_stall;
  bit                resp_fork;
  // With resp_fork: after each ReadData beat but the last, a read waits for
  // the next flit, so beats of reads on other IDs interleave with it.
  bit                rdata_ilv;
  // Our DEST_RP map: a response to a DUT request on our plane p goes to the
  // DUT's plane dest_rp[p] (MAS 3.10).
  bit [1:0]          dest_rp[AOU_RP_MAX] = '{2'd0, 2'd1, 2'd2, 2'd3};

  aou_packer_policy  pol;
  aou_l3_rule_chk    chk;
  bit                cov_en = 1'b1;

  function new(string name = "aou_l3_cfg");
    super.new(name);
    pol = aou_packer_policy::type_id::create("pol");
    chk = aou_l3_rule_chk::type_id::create("chk");
  endfunction

  function int unsigned peer_count();
    return (peer_rp_count == 0) ? rp_count : peer_rp_count;
  endfunction

  // A DUT DeactivateReq seen now may carry the forced-deactivation mark.
  function bit force_deact_window();
    return force_deact_t >= 0 && $realtime - force_deact_t <= force_deact_win;
  endfunction

  // RPs both dies have: the only ones AXI messages may use (MAS 3.10.1).
  function int unsigned eff_rp_count();
    return (peer_count() < rp_count) ? peer_count() : rp_count;
  endfunction

  virtual function string convert2string();
    return $sformatf("spec=%s rp_count=%0d fdid=%0d depth=%p ret=%p pol={%s}",
                     (spec_rev == AOU_SPEC_V08) ? "v0.8" : "v0.7", rp_count, fdid, rx_depth,
                     ret_policy, pol.convert2string());
  endfunction
endclass
