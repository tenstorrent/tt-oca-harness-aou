// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// TX low-power mode (FEAT-R08; interim expectation, tenstorrent/tt-oca-harness-aou#205). After traffic
// drains and credits settle, counts the flits the DUT starts in an idle window
// of WINDOW cycles:
// - TX_LP_MODE=0: at most one flit per flit slot; that a flit goes out at
//   every FDI opportunity is judged in every test (aou_t1_lp_cfg_chk, T1-LP01);
// - TX_LP_MODE=1, threshold 0: no flit;
// - TX_LP_MODE=1, threshold T: at most one per max(T+1, flit cycles) plus one,
//   and at least half the rate of one flit T+1 cycles after each flit ends;
// - the reset configuration (neither field programmed): no flit (FEAT-R31,
//   tenstorrent/tt-oca-harness-aou#170): an empty flit takes a slot from every other protocol that
//   shares the FDI.
// The expectation comes from the setting in effect (the register mirror), so a
// value the seed's feature draw programmed is judged as programmed; a reset-
// configuration run that finds anything but the reset values fails as such.
// The setting judged feeds env.cg_lp_thr (plan 21.1, 21.3-21.5), by threshold
// against the flit time.
// Then traffic runs again, so leaving the idle state is covered too.
class aou_lp_mode_vseq extends aou_dp_vseq;
  `uvm_object_utils(aou_lp_mode_vseq)

  localparam int unsigned WINDOW = 2000;
  localparam int unsigned SETTLE = 500;

  aou_flit_counter cnt;

  function new(string name = "aou_lp_mode_vseq");
    super.new(name);
  endfunction

  task pre_body();
    super.pre_body();
    if (!uvm_config_db#(aou_flit_counter)::get(null, "*", "lp_flit_counter", cnt))
      `uvm_fatal(get_type_name(), "no aou_flit_counter under lp_flit_counter")
  endtask

  task scenario();
    int unsigned flit_cyc = 256 / cfg.fdi_cfg[cfg.lsm_cfg.active_phy].beat_bytes;
    int unsigned slots = WINDOW / flit_cyc;
    int unsigned n;
    int unsigned lo;
    int unsigned hi;
    int unsigned lp;
    int unsigned thr;
    string what;
    time t0;
    super.scenario();
    drain();
    wait_cycles(SETTLE);
    t0 = $time;
    wait_cycles(WINDOW);
    n = cnt.count(t0, $time);
    lp = int'(p_sequencer.regs.aou_con0.tx_lp_mode.get_mirrored_value());
    thr = int'(p_sequencer.regs.aou_con0.tx_lp_mode_threshold.get_mirrored_value());
    what = $sformatf("FEAT-R08: TX_LP_MODE=%0d threshold=%0d", lp, thr);
    if (k.feat.lp_mode < 0) begin
      what = "FEAT-R31: TX_LP_MODE and threshold at reset";
      if (lp != 1 || thr != 0)
        `uvm_error(get_type_name(), $sformatf(
            "%s: TX_LP_MODE=%0d threshold=%0d in effect, not the reset values 1 and 0",
            what, lp, thr))
    end
    if (lp == 0) begin
      lo = 1;
      hi = slots + 1;
    end else if (thr == 0) begin
      lo = 0;
      hi = 0;
    end else begin
      int unsigned per = (thr + 1 > flit_cyc) ? thr + 1 : flit_cyc;
      // Half the rate of a heartbeat T+1 cycles after each flit ends.
      lo = WINDOW / (thr + 1 + flit_cyc) / 2;
      if (lo == 0) lo = 1;
      hi = (WINDOW + per - 1) / per + 1;
    end
    env.lp_cfg_chk.judged(lp, thr, flit_cyc);
    if (n < lo || n > hi)
      `uvm_error(get_type_name(), $sformatf(
          "%s: %0d flits in %0d idle cycles, expected %0d..%0d", what, n, WINDOW, lo, hi))
    else
      `uvm_info(get_type_name(), $sformatf("%s: %0d idle flits (%0d..%0d)", what, n, lo, hi),
                UVM_LOW)
    super.scenario();
  endtask
endclass
