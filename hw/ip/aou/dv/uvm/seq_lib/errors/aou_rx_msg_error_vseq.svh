// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Malformed messages from the remote die, one kind per case, between bursts
// of checked traffic. This tests the testbench, not the DUT: each injection
// must be reported by the testbench's own checkers (the model's TX decode and
// AOU_FDI_CHECKER). The model's report shows the flit was built as intended,
// AOU_FDI_CHECKER's that it reached the wire. AoU v0.8 defines no
// receiver reaction (8.3.3 makes error detection implementation-defined;
// see there), so nothing is expected of the DUT: after each injection software
// recovers (LinkError, AOU_SW_RESET, re-activation, as for any link error)
// before checked traffic resumes. Each kind must be reported at least once
// between its injection and that reset, and its reports are expected only
// there and only for the traffic to the DUT: the same rules broken at any other
// time, or by the DUT at any time, are errors.
//   bad_type    reserved MSGTYPE 0111b..1111b          AOU-R3
//   bad_miscop  reserved MISCOP                         AOU-R3
//   bad_actop   reserved ACTIVATIONOP                   AOU-R3
//   bad_dlength WriteData with DLENGTH=11b              AOU-R3
//   rsvd        CrdtGrant (no credit) with RsvdZero17   AOU-R11
//   flip_start  MsgStart set inside a CrdtGrant         AOU-R4
//   rp_range    WriteResp naming RP >= RP_COUNT         AOU-R14
//   hdr_rp      header MsgCredit naming RP >= RP_COUNT  AOU-R14
//   grant_rp    CrdtGrant crediting RP3                 AOU-R14 (AOU_FDI_CHECKER)
//                                                       and, if the remote die
//                                                       lacks RP3, AOU-R11 (the
//                                                       model)
//   fdid        an empty flit with FDId 1               AOU-R9
//   hdr_rsvd    an empty flit with protocol-header      AOU-R1
//               RsvdZero bits set
// The three RP kinds need RP_COUNT < 4. A 256-byte FDI build has no
// AOU_FDI_CHECKER, and the model judges a header MsgCredit and a CrdtGrant by
// the RPs of the remote die that sends them, so there hdr_rp also needs a
// remote die without that RP, and grant_rp one without RP3. A kind that no
// checker would report is skipped, and the log says why.
// The flit with the fault has a plain layout (its message, if it has one, at
// G0) whatever the remote die drew: an Activation message is legal only there,
// and flip_start must hit the grant's body. The checked traffic keeps the
// drawn layout.
// Knobs: +kind=<one of the above>|all +T1_TXN.
class aou_rx_msg_error_vseq extends aou_link_base_vseq;
  `uvm_object_utils(aou_rx_msg_error_vseq)

  function new(string name = "aou_rx_msg_error_vseq");
    super.new(name);
  endfunction

  static function string rule_of(string kind);
    case (kind)
      "rsvd":                           return "AOU-R11";
      "flip_start":                     return "AOU-R4";
      "rp_range", "hdr_rp", "grant_rp": return "AOU-R14";
      "fdid":                           return "AOU-R9";
      "hdr_rsvd":                       return "AOU-R1";
      default:                          return "AOU-R3";
    endcase
  endfunction

  task body();
    string all[11] = '{"bad_type", "bad_miscop", "bad_actop", "bad_dlength", "rsvd",
                       "flip_start", "rp_range", "hdr_rp", "grant_rp", "fdid", "hdr_rsvd"};
    string arg = arg_str("kind", "all");
    string kinds[$];
    aou_packer_policy drawn = cfg.l3_cfg.pol;
    aou_packer_policy plain = aou_packer_policy::type_id::create("plain");
    plain.set_dut_like();
    foreach (all[i]) begin
      string why = unreported(all[i]);
      if (arg != "all" && arg != all[i]) continue;
      if (why != "") begin
        `uvm_info(get_type_name(), {"skipping ", all[i], ": ", why}, UVM_LOW)
        continue;
      end
      kinds.push_back(all[i]);
    end
    if (kinds.size() == 0) `uvm_fatal(get_type_name(), {"nothing to run for +kind=", arg})
    kinds.shuffle();
    link_up();
    sw_activate();
    check_traffic(num_txns);
    foreach (kinds[i]) begin
      pause_traffic();
      expect_kind(kinds[i]);
      // Plain layout for the injection only: no traffic runs until the reset.
      cfg.l3_cfg.pol = plain;
      inject_kind(kinds[i]);
      wait_cycles(1000);
      cfg.l3_cfg.pol = drawn;
      recover();
      resume_traffic();
      check_traffic(num_txns);
    end
    sw_deactivate();
  endtask

  // Why no checker of this build would report the kind; "" if one does.
  function string unreported(string kind);
    int unsigned remote_rps = cfg.l3_cfg.rp_count;
    if (!(kind inside {"rp_range", "hdr_rp", "grant_rp"})) return "";
    if (cfg.n_rp >= 4) return "the DUT has all four RPs";
    if (cfg.fdi_chk_en) return "";
    if ((kind == "hdr_rp" && remote_rps > cfg.n_rp) || (kind == "grant_rp" && remote_rps >= 4))
      return $sformatf("no AOU_FDI_CHECKER, and the remote die's %0d RPs include the one named",
                       remote_rps);
    return "";
  endfunction

  // The reports the kind must cause, all about the direction to the DUT. A
  // reserved granule after a flipped MsgStart also decodes as a reserved type.
  function void expect_kind(string kind);
    if (kind != "grant_rp" || cfg.fdi_chk_en) expect_until_reset(rule_of(kind), 1, 0, "->DUT");
    if (kind == "flip_start") expect_until_reset("AOU-R3", 0, 0, "->DUT");
    // The model judges a grant by the RPs of the die that sends it (AoU
    // 6.4.2): a remote die with four has RP3 and may name it, so only
    // AOU_FDI_CHECKER, which judges by the DUT's, reports that.
    if (kind == "grant_rp" && cfg.l3_cfg.rp_count < 4)
      expect_until_reset("AOU-R11", 1, 0, "->DUT");
  endfunction

  task inject_kind(string kind);
    aou_packer pk = env.l3.model.pk;
    `uvm_info(get_type_name(), {"injecting ", kind}, UVM_LOW)
    case (kind)
      "bad_type": begin
        aou_l3_bad_type_seq s = aou_l3_bad_type_seq::type_id::create("s");
        s.kind = 0;
        s.msg_type = 4'($urandom_range(15, 7));
        s.start(p_sequencer.l3_sqr);
      end
      "bad_miscop", "bad_actop", "bad_dlength": begin
        aou_l3_bad_type_seq s = aou_l3_bad_type_seq::type_id::create("s");
        s.kind = (kind == "bad_miscop") ? 1 : (kind == "bad_actop") ? 2 : 3;
        s.start(p_sequencer.l3_sqr);
      end
      "rsvd", "flip_start", "grant_rp": begin
        aou_msg_crdtgrant g = aou_msg_crdtgrant::type_id::create("g");
        g.ignore_state = 1'b1;
        if (kind == "rsvd") g.rsvd = 17'($urandom_range(17'h1FFFF, 1));
        if (kind == "grant_rp") g.enc[3][AOU_CC_WREQ] = 3'd1;
        env.l3.send(g);
        // Same time step as the send: the next flit built carries the grant
        // at G0 (the link is idle and the layout plain), so G1 is in its body.
        if (kind == "flip_start") pk.inj_flip_start = 1;
      end
      "rp_range": begin
        aou_msg_wresp m = aou_msg_wresp::type_id::create("m");
        m.rp = 2'(cfg.n_rp);
        m.ignore_credits = 1'b1;
        env.l3.send(m);
      end
      "hdr_rp", "fdid", "hdr_rsvd": begin
        pk.inj_empty = 1'b1;
        if (kind == "fdid") pk.inj_fdid = 1;
        else if (kind == "hdr_rsvd") pk.inj_hdr_rsvd = $urandom_range(32'h3FFF, 1);
        else pk.inj_msg_credit = int'({2'(cfg.n_rp), 14'h0249});
        env.l3.model.kick();
      end
      default: `uvm_fatal(get_type_name(), {"unknown injection ", kind})
    endcase
  endtask
endclass
