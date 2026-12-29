// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// DFT scan mode (plan 11.19). TIEL_DFT_MODESCAN=1 switches the core reset mux to
// its scan input, which holds the core out of reset whatever the functional
// reset does (integration guide 3.13.1), so that the values shifted through the
// scan chains cannot reset the flops they are shifted through. An integrator
// may drive the pin from the scan-mode signal or from the scan shift enable; the
// pin behaves the same either way and the test drives it directly.
// Sequence: traffic; the link goes to Reset; a marker value goes into a
// configuration register; the pin goes high; an I_RESETN pulse; the pin goes low;
// the marker must have survived (T1-DFT02); a hard reset and traffic again.
// There is no APB access while the pin is high, as in scan. I_RESETN stands for
// the software reset too, which reaches the core through the same mux input.
class aou_dft_scan_vseq extends aou_link_base_vseq;
  `uvm_object_utils(aou_dft_scan_vseq)

  localparam int unsigned SCAN_CYCLES = 200;

  function new(string name = "aou_dft_scan_vseq");
    super.new(name);
  endfunction

  task body();
    uvm_reg_field marker = p_sequencer.regs.lp_linkreset.msgcredit_time_out_value;
    bit rebringup = cfg.lsm_cfg.rebringup_after_down;
    bit bringup = cfg.lsm_cfg.auto_bringup;
    link_up();
    activate(AOU_T1_BY_APB, AOU_T1_DUT_FIRST);
    traffic(AOU_T1_BOTH_DIRS, num_txns / 2 + 1, null);
    drain();
    // No flit may be in flight when the core resets (MAS 7.3.6 order).
    cfg.lsm_cfg.rebringup_after_down = 1'b0;
    link_event(LSM_EV_LINK_RESET);
    cfg.lsm_cfg.rebringup_after_down = rebringup;
    wr(marker, 6);
    check_field(marker, 6, "T1-DFT02", "marker before scan mode");

    `uvm_info(get_type_name(), "TIEL_DFT_MODESCAN=1", UVM_LOW)
    scan(1'b1);
    wait_cycles(SCAN_CYCLES);
    // The pulse resets the Adapter but not the core, so the link must stay down
    // until the core has been reset (MAS 7.3.6).
    cfg.lsm_cfg.auto_bringup = 1'b0;
    `uvm_info(get_type_name(), "I_RESETN in scan mode", UVM_LOW)
    // This resets the register mirror too; the DUT keeps its values, so the check
    // below names the value it expects.
    hard_reset(AOU_T1_RST_CORE, 1'b0);
    wait_cycles(SCAN_CYCLES);
    `uvm_info(get_type_name(), "TIEL_DFT_MODESCAN=0", UVM_LOW)
    scan(1'b0);
    wait_cycles(SCAN_CYCLES);
    check_field(marker, 6, "T1-DFT02", "I_RESETN in scan mode must not reset the SFRs");
    aou_rule_log::check("T1-DFT02", get_type_name());
    cfg.lsm_cfg.auto_bringup = bringup;
    `uvm_info(get_type_name(), "hard reset", UVM_LOW)
    hard_reset(AOU_T1_RST_BOTH);
    traffic(AOU_T1_BOTH_DIRS, num_txns / 2 + 1, null);
    drain();
  endtask

  task scan(bit on);
    @(env.rst.vif.drv_cb);
    env.rst.vif.drv_cb.dft_modescan <= on;
    @(env.rst.vif.drv_cb);
  endtask
endclass
