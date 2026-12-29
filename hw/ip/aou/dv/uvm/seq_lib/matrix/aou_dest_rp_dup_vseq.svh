// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Duplicate DEST_RP values (plan 12.12, FEAT-R38, MAS 3.10.3). Two activations
// in a random order, one started by the DUT's software and one by the remote
// die, whose ActivateReq the software model answers with ACTIVATE_START. Each:
// - one lane, picked at random, gets another lane's DEST_RP value. DEST_RP_DUP
//   must read 1, and ACTIVATE_START must stay set for HOLD cycles after the
//   start. aou_t1_dest_rp_lock_chk judges that the DUT sends no ActivateReq and
//   does not become ENABLED;
// - the lane gets its own value back. DEST_RP_DUP must read 0 and the
//   activation must complete with no further write. With the remote die first
//   the DUT is already in ACTIVATE here, so DEST_RP must still be writable;
// - from then until DISABLED a write of another value must leave DEST_RP
//   unchanged. It is tried in ACTIVATE and in DEACTIVATE, where holding the
//   DUT's TX keeps the FSM, and in ENABLED, before the traffic;
// - with the remote die first, INT_ACTIVATE_START must be set, and set again
//   after a write of 1 while ACTIVATE_START is 1 but has no effect: a received
//   ActivateReq keeps raising it.
// Between the two, with the link down, software sets ACTIVATE_START and
// withdraws it before any ActivateReq: DEST_RP must be locked, then writable.
// On a build with fewer than 4 RPs the first lane the build lacks starts with
// lane 0's value, which must neither set DEST_RP_DUP nor stop anything.
class aou_dest_rp_dup_vseq extends aou_dp_vseq;
  `uvm_object_utils(aou_dest_rp_dup_vseq)

  localparam int unsigned HOLD = 2000;

  function new(string name = "aou_dest_rp_dup_vseq");
    super.new(name);
  endfunction

  function uvm_reg_field dest_field(int unsigned r);
    return p_sequencer.regs.dest_rp.get_field_by_name($sformatf("rp%0d_dest", r));
  endfunction

  task expect_dup(bit exp);
    expect_field(p_sequencer.regs.dest_rp.dest_rp_dup, uvm_reg_data_t'(exp), "FEAT-R38");
  endtask

  task start_with_duplicate(bit remote_first);
    int unsigned   a = $urandom_range(cfg.n_rp - 1);
    int unsigned   b = (a + $urandom_range(cfg.n_rp - 1, 1)) % cfg.n_rp;
    uvm_reg_data_t good = dest_field(a).get_mirrored_value();
    `uvm_info(get_type_name(), $sformatf("%s first, lane %0d with the DEST_RP value of lane %0d",
                                         remote_first ? "remote die" : "DUT", a, b), UVM_LOW)
    write_field(dest_field(a), dest_field(b).get_mirrored_value());
    expect_dup(1'b1);
    if (remote_first) begin
      env.l3.model.lnk.request_activate();
      env.l3.model.kick();
    end else begin
      dut_activate(AOU_T1_BY_APB);
    end
    wait_cycles(HOLD);
    expect_field(p_sequencer.regs.aou_init.activate_start, 1, "FEAT-R38");
    if (remote_first) begin
      expect_field(p_sequencer.regs.aou_init.int_activate_start, 1, "FEAT-R38");
      // The first rise came before software set ACTIVATE_START. The clear, which
      // keeps ACTIVATE_START at 1, shows that the cause still stands.
      env.sw_isr.clear_act_irq();
      wait_cycles(100);
      expect_field(p_sequencer.regs.aou_init.activate_start, 1, "FEAT-R38");
      expect_field(p_sequencer.regs.aou_init.int_activate_start, 1, "FEAT-R38");
    end
    expect_dup(1'b1);
    hold_tx();
    write_field(dest_field(a), good);
    expect_field(dest_field(a), good, "FEAT-R38");
    expect_dup(1'b0);
    write_locked();
    release_tx();
    wait_activated();
  endtask

  // The readback also returns the register model, which predicted the write,
  // to the value in the DUT.
  task write_locked();
    int unsigned   a = $urandom_range(cfg.n_rp - 1);
    uvm_reg_data_t good = dest_field(a).get_mirrored_value();
    write_field(dest_field(a), good ^ uvm_reg_data_t'($urandom_range(3, 1)));
    expect_field(dest_field(a), good, "FEAT-R38");
    expect_dup(1'b0);
  endtask

  // The remote die deactivates; with the DUT's TX held its DeactivateAck
  // cannot leave, so the DUT stays in DEACTIVATE for the write.
  task deactivate_locked();
    hold_tx();
    fork
      deactivate(AOU_T1_BY_REMOTE);
      begin
        for (int unsigned i = 0; i < HOLD && env.status.enabled; i++) wait_cycles(1);
        write_locked();
        release_tx();
      end
    join
  endtask

  // With the link down the start is held back, so no ActivateReq is sent.
  task withdraw_start();
    bit            keep = cfg.lsm_cfg.rebringup_after_down;
    int unsigned   a = $urandom_range(cfg.n_rp - 1);
    uvm_reg_data_t good = dest_field(a).get_mirrored_value();
    uvm_reg_data_t other = good ^ uvm_reg_data_t'($urandom_range(3, 1));
    cfg.lsm_cfg.rebringup_after_down = 1'b0;
    link_event(LSM_EV_LINK_RESET);
    wait_cycles(100);   // the DUT and the checker have seen the link down
    write_field(p_sequencer.regs.aou_init.activate_start, 1);
    write_locked();
    write_field(p_sequencer.regs.aou_init.activate_start, 0);
    write_field(dest_field(a), other);
    expect_field(dest_field(a), other, "FEAT-R38");
    write_field(dest_field(a), good);
    expect_field(dest_field(a), good, "FEAT-R38");
    link_event(LSM_EV_BRINGUP);
    cfg.lsm_cfg.rebringup_after_down = keep;
  endtask

  task body();
    bit remote_first = 1'($urandom_range(1));
    link_up();
    configure_dut();
    if (cfg.n_rp < 4) begin
      write_field(dest_field(cfg.n_rp), dest_field(0).get_mirrored_value());
      expect_dup(1'b0);
    end
    for (int unsigned i = 0; i < 2; i++) begin
      start_with_duplicate(remote_first ^ 1'(i));
      write_locked();
      scenario();
      drain();
      deactivate_locked();
      if (i == 0) withdraw_start();
    end
  endtask
endclass
