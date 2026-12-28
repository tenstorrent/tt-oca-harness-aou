// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
//
// Top of the UCIe FDI model's self-test: one FDI and its link-state
// interface, driven by the model on the Adapter side and by the Protocol
// Layer stub (ucie_pl_stub) on the other. A second FDI (fdi_mb1) serves
// ucie_fdi_reuse_test: with its own link-state interface (fdi_lsm1) as a
// second link, or, with +reuse=mirror or park, under the first link state
// (the model's mirrored mode), where no Protocol Layer sends on it: its lp_*
// inputs sit idle, but lp_stallack answers pl_stallreq a clock later (r3.0
// §10.3.2 rules 4, 5 and 8; with nothing presented every clock is a flit
// boundary), since the Adapter stalls every FDI before a PM entry.
// With +cxl_vlsm=1 (ucie_fdi_error_test) it is a copy of the first FDI as a
// CXL Adapter would show it, for a passive agent.

module ucie_fdi_selftest_top;
  import uvm_pkg::*;
  import ucie_fdi_pkg::*;
  import ucie_fdi_selftest_pkg::*;

  logic clk;
  logic rst_n = 1'b0;

  initial begin
    clk = 1'b0;
    forever #1 clk = ~clk;
  end

  initial begin
    repeat (20) @(posedge clk);
    rst_n <= 1'b1;
    forever @(negedge clk) rst_n <= !domain_reset;
  end

  ucie_fdi_mb_if #(.DATA_W(BUS_W)) fdi_mb0 (.clk(clk), .rst_n(rst_n));
  ucie_fdi_lsm_if                   fdi_lsm (.clk(clk), .rst_n(rst_n));
  ucie_fdi_mb_if #(.DATA_W(BUS_W)) fdi_mb1 (.clk(clk), .rst_n(rst_n));
  ucie_fdi_lsm_if                   fdi_lsm1 (.clk(clk), .rst_n(rst_n));
  bit mirror;

  // The Receiver is Active when both rx_active signals are 1 (UCIe r3.0 §10.2.7).
  assign fdi_mb0.rx_active = fdi_lsm.pl_rx_active_req && fdi_lsm.lp_rx_active_sts;
  assign fdi_mb1.rx_active = mirror ? fdi_lsm.pl_rx_active_req && fdi_lsm.lp_rx_active_sts :
                                      fdi_lsm1.pl_rx_active_req && fdi_lsm1.lp_rx_active_sts;

  initial begin
    string reuse;
    void'($value$plusargs("reuse=%s", reuse));
    mirror = reuse inside {"mirror", "park"};
    if (mirror) begin
      fdi_mb1.lp_valid = 1'b0;
      fdi_mb1.lp_irdy = 1'b0;
      fdi_mb1.lp_data = '0;
      fdi_mb1.lp_stallack = 1'b0;
      fdi_mb1.lp_corrupt_crc = 1'b0;
      fdi_mb1.lp_stream = UCIE_STREAM_S0_STREAMING;
      fdi_mb1.lp_dllp = '0;
      fdi_mb1.lp_dllp_valid = 1'b0;
      fdi_mb1.lp_dllp_ofc = 1'b0;
      fdi_mb1.lp_retimer_crd = 1'b0;
      forever begin
        @(posedge clk);
        fdi_mb1.lp_stallack <= rst_n && fdi_mb1.pl_stallreq === 1'b1;
      end
    end
  end

  // +cxl_vlsm=1: FDI 1 repeats FDI 0 a clock later with pl_state_sts as the CXL
  // vLSM has it: Active through a Retrain of the Link, which is not propagated
  // to it (UCIe r3.0 Table 10-3 pl_state_sts, §10.3.3.4).
  initial begin
    bit vlsm;
    void'($value$plusargs("cxl_vlsm=%b", vlsm));
    if (vlsm)
      forever begin
        @(posedge clk);
        fdi_mb1.pl_valid <= fdi_mb0.pl_valid;
        fdi_mb1.pl_data <= fdi_mb0.pl_data;
        fdi_mb1.pl_flit_cancel <= fdi_mb0.pl_flit_cancel;
        fdi_mb1.pl_error <= fdi_mb0.pl_error;
        fdi_mb1.pl_stream <= fdi_mb0.pl_stream;
        fdi_mb1.pl_trdy <= fdi_mb0.pl_trdy;
        fdi_mb1.pl_stallreq <= fdi_mb0.pl_stallreq;
        fdi_mb1.pl_state_sts <= fdi_mb0.pl_state_sts == 4'hB ? 4'h1 : fdi_mb0.pl_state_sts;
        fdi_mb1.lp_data <= fdi_mb0.lp_data;
        fdi_mb1.lp_valid <= fdi_mb0.lp_valid;
        fdi_mb1.lp_irdy <= fdi_mb0.lp_irdy;
        fdi_mb1.lp_corrupt_crc <= fdi_mb0.lp_corrupt_crc;
        fdi_mb1.lp_stream <= fdi_mb0.lp_stream;
        fdi_mb1.lp_dllp_valid <= fdi_mb0.lp_dllp_valid;
        fdi_mb1.lp_retimer_crd <= fdi_mb0.lp_retimer_crd;
        fdi_mb1.lp_stallack <= fdi_mb0.lp_stallack;
        fdi_lsm1.pl_rx_active_req <= fdi_lsm.pl_rx_active_req;
        fdi_lsm1.lp_rx_active_sts <= fdi_lsm.lp_rx_active_sts;
      end
  end

  // ucie_fdi_neg_test: Adapter faults the model never makes. The model drives
  // pl_state_sts and pl_rx_active_req only when they change, so each force
  // ends on the value the model drove, which the signal keeps once released.
  // pl_trdy is written back to 0 on release, the value the model drives in
  // the states where it is forced: a simulator may skip a clocking-block
  // drive that repeats the last value, and the released variable would keep
  // the forced 1.
  //  - xfer: pl_trdy high for one clock while the stub presents a flit in
  //    Retrain, so a transfer happens outside Active (FDI-R43).
  //  - le_exit: Reset for one clock while the stub holds lp_linkerror in
  //    LinkError (FDI-R49; r3.0 Table 10-3: the Adapter stays in LinkError "as
  //    long as lp_linkerror=1").
  //  - rx_inactive: pl_rx_active_req low in Active, held until a flit has gone
  //    out without it and lp_rx_active_sts has followed it down (FDI-R35; r3.0
  //    §10.2.7 rule 6: no flits to the Protocol Layer then).
  //  - clk_exit: in LinkReset, pl_clk_req low (and lp_clk_ack high, so the
  //    model goes on) from the clock it rises until the status has left, so
  //    LinkReset -> Reset happens without it (FDI-R22; r3.0 §10.2.3.2 rule 7).
  //  - le_after: a LinkError entered from Reset before its pl_clk_req is cut
  //    short by Reset for a clock, before lp_clk_ack (FDI-R21; rule 6).
  //  - level: pl_phyinrecenter high for 40 clocks in Reset after a LinkReset,
  //    with no pl_clk_req (FDI-R20; rule 5).
  //  - trdy_down: pl_trdy high for one clock in Retrain while the stub
  //    presents nothing, so no transfer happens but pl_trdy is outside Active
  //    (FDI-R43; r3.0 Table 10-3 pl_trdy).
  //  - pmnak: Active.PMNAK for 4 clocks in Active with no PM request (FDI-R39).
  //  - l2_retrain: Retrain for a clock in L2 (FDI-R71; L2 is left for Reset).
  //  - l2_inband: pl_inband_pres high for two clocks into the Reset after L2
  //    (FDI-R71; r3.0 Table 10-3).
  //  - trdy_le: pl_trdy high for one clock in LinkError with pl_stallreq low
  //    (FDI-R43: in LinkError only during a stall handshake).
  //  - rx_fall: pl_rx_active_req falls a clock after it rose, before
  //    lp_rx_active_sts (FDI-R25; r3.0 §10.2.7 rule 4), and stays low for a clock.
  //  - rx_le: Reset for one clock in the LinkError entered with
  //    lp_rx_active_sts still high (FDI-R31; rule 7).
  //  - cancel: pl_flit_cancel for a clock in Active, after no half (FDI-R05).
  //  - err_lost: pl_error on one RX beat in Active, its unit then not cancelled,
  //    or, where the traffic cancels it anyway, no Retrain after it (FDI-R06).
  //  - err_idle: pl_error for a clock in Reset, the Receiver not active (FDI-R58).
  //  - stall_drop: pl_stallreq low for a clock before lp_stallack (FDI-R08).
  //  - wake_ack: pl_wake_ack for a clock in Reset with no lp_wake_req (FDI-R14);
  //    wake_drop: pl_wake_ack low for a clock in Active, lp_wake_req high (R15).
  //  - clk_short: pl_clk_req withdrawn for a clock before lp_clk_ack (FDI-R74).
  //  - rx_open: pl_rx_active_req high in the last clock of Active, on the way to
  //    Retrain, with the Receiver just closed (FDI-R29).
  //  - vld_fall: pl_protocol_vld low for a clock in Active; vld_none: never up
  //    before Active; proto_change, fmt_change: another pl_protocol or
  //    pl_protocol_flitfmt for a clock in Active (FDI-R65).
  //  - sts_rsvd, sts_reset: a reserved code, or Reset, for two clocks in Retrain
  //    (FDI-R72); rx_skip: Active for a clock in Retrain with no rx_active
  //    handshake (FDI-R34).
  // And Protocol Layer faults on its pins, set between two clock edges:
  //  - rst_valid, rst_wake: lp_valid, lp_wake_req high in the first clock out of
  //    reset (FDI-R07, FDI-R69; r3.0 §10.2.1).
  //  - ack_alone: lp_stallack for a clock with no pl_stallreq (FDI-R09).
  //  - valid_ack: lp_valid for a clock under pl_stallreq and lp_stallack (R10).
  //  - ack_same: lp_stallack in the clock pl_stallreq rises (FDI-R12), the stub's
  //    own following on; ack_mid: for a clock in which a flit has made its
  //    first transfer and not yet its last (FDI-R13).
  //  - wake_short: lp_wake_req low for a clock before pl_wake_ack (FDI-R73);
  //    wake_again: low for a clock in Active, high before the ack fell (R75).
  //  - clk_fall: lp_clk_ack low for a clock under pl_clk_req (FDI-R19).
  //  - rx_alone: lp_rx_active_sts for a clock in Reset with no request
  //    (FDI-R26); rx_sts_fall: low for a clock under pl_rx_active_req (R28).
  //  - req_rsvd, req_retrain: a reserved code, or Retrain, on lp_state_req for a
  //    clock in Active (FDI-R46, R47).
  //  - x_irdy, x_valid, x_stallack, x_state (one bit of lp_state_req), x_wake,
  //    x_clk_ack, x_rx_sts, x_linkerror: that signal unknown for one clock, and
  //    x_data one bit of Byte 1 of a flit (FDI-R68; on a 4-state simulator).
  //    Each ends on the clock edge that sampled it, before the stub's next value
  //    lands, so what the stub drives from that edge on is not lost.
  // And four the monitor must accept. +wake_tied=1: lp_wake_req tied to 1, in
  // reset too (r3.0 Table 10-3 lp_wake_req, without dynamic clock gating).
  // +wake_comb=1: an lp_wake_req that follows pl_wake_ack combinationally, once
  // in Reset: down in the clock pl_wake_ack rises, up in the one it falls (R73,
  // R75).
  // +clk_comb=1 (ucie_fdi_reset_req_test +reset_req=drop): a pl_clk_req that
  // follows lp_clk_ack combinationally, once: down in the clock lp_clk_ack rises
  // (R74). It is the request of the first pl_inband_pres drop, which the model
  // lowers itself on the next clock edge, so the model and the pin agree again
  // at once. The model must see an lp_clk_ack one clock long there. A request
  // the model holds for longer cannot be cut this way: the stub then lowers
  // lp_clk_ack while the model still drives its request, and the model rightly
  // waits for an acknowledge that never comes.
  // +trdy_le_stall=1 (ucie_fdi_stall_exit_test): pl_trdy high for one clock in
  // LinkError while pl_stallreq is high and lp_stallack low, the drain r3.0
  // Table 10-3 and §10.3.3.7 allow there.
  initial begin
    string neg;
    void'($value$plusargs("neg=%s", neg));
    case (neg)
      "xfer": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'hB && fdi_mb0.lp_valid === 1'b1 &&
                           fdi_mb0.lp_irdy === 1'b1));
        force fdi_mb0.pl_trdy = 1'b1;
        @(posedge clk);
        release fdi_mb0.pl_trdy;
        fdi_mb0.pl_trdy = 1'b0;
      end
      "le_exit": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'hA && fdi_lsm.lp_linkerror === 1'b1));
        repeat (4) @(posedge clk);
        force fdi_mb0.pl_state_sts = 4'h0;
        @(posedge clk);
        force fdi_mb0.pl_state_sts = 4'hA;
        release fdi_mb0.pl_state_sts;
      end
      "rx_inactive": begin
        int unsigned n;
        bit          sent;
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_mb0.rx_active === 1'b1 &&
                           fdi_mb0.pl_valid === 1'b1));
        force fdi_lsm.pl_rx_active_req = 1'b0;
        do begin
          @(posedge clk);
          n++;
          sent |= fdi_mb0.pl_valid === 1'b1;
        end while ((n < 2 || !sent || fdi_lsm.lp_rx_active_sts !== 1'b0) && n < 1000);
        force fdi_lsm.pl_rx_active_req = 1'b1;
        release fdi_lsm.pl_rx_active_req;
      end
      "clk_exit": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h9 && fdi_lsm.pl_clk_req === 1'b1));
        force fdi_lsm.pl_clk_req = 1'b0;
        force fdi_lsm.lp_clk_ack = 1'b1;
        @(posedge clk iff (fdi_mb0.pl_state_sts != 4'h9));
        release fdi_lsm.pl_clk_req;
        release fdi_lsm.lp_clk_ack;
      end
      "le_after": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'hA && fdi_lsm.pl_clk_req === 1'b1 &&
                           fdi_lsm.lp_clk_ack !== 1'b1));
        force fdi_mb0.pl_state_sts = 4'h0;
        @(posedge clk);
        force fdi_mb0.pl_state_sts = 4'hA;
        release fdi_mb0.pl_state_sts;
      end
      "level": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h9));
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h0 && fdi_lsm.pl_clk_req === 1'b0 &&
                           fdi_lsm.lp_clk_ack === 1'b0));
        repeat (5) @(posedge clk);
        force fdi_lsm.pl_phyinrecenter = 1'b1;
        repeat (40) @(posedge clk);
        force fdi_lsm.pl_phyinrecenter = 1'b0;
        release fdi_lsm.pl_phyinrecenter;
      end
      "trdy_down": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'hB && fdi_mb0.lp_valid !== 1'b1 &&
                           fdi_mb0.lp_irdy !== 1'b1));
        force fdi_mb0.pl_trdy = 1'b1;
        @(posedge clk);
        release fdi_mb0.pl_trdy;
        fdi_mb0.pl_trdy = 1'b0;
      end
      "pmnak": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_mb0.pl_valid === 1'b1));
        force fdi_mb0.pl_state_sts = 4'h3;
        repeat (4) @(posedge clk);
        force fdi_mb0.pl_state_sts = 4'h1;
        release fdi_mb0.pl_state_sts;
      end
      "l2_retrain": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h8 && fdi_mb0.pl_stallreq === 1'b0 &&
                           fdi_mb0.lp_stallack === 1'b0));
        force fdi_mb0.pl_state_sts = 4'hB;
        @(posedge clk);
        force fdi_mb0.pl_state_sts = 4'h8;
        release fdi_mb0.pl_state_sts;
      end
      "l2_inband": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h8));
        force fdi_lsm.pl_inband_pres = 1'b1;
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h0));
        repeat (2) @(posedge clk);
        force fdi_lsm.pl_inband_pres = 1'b0;
        release fdi_lsm.pl_inband_pres;
      end
      "trdy_le": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'hA && fdi_mb0.pl_stallreq !== 1'b1 &&
                           fdi_mb0.lp_valid !== 1'b1));
        force fdi_mb0.pl_trdy = 1'b1;
        @(posedge clk);
        release fdi_mb0.pl_trdy;
        fdi_mb0.pl_trdy = 1'b0;
      end
      "rx_fall": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        @(posedge clk iff (fdi_lsm.pl_rx_active_req === 1'b0));
        @(posedge clk iff (fdi_lsm.pl_rx_active_req === 1'b1 &&
                           fdi_lsm.lp_rx_active_sts === 1'b0));
        force fdi_lsm.pl_rx_active_req = 1'b0;
        @(posedge clk);
        force fdi_lsm.pl_rx_active_req = 1'b1;
        release fdi_lsm.pl_rx_active_req;
      end
      "rx_le": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'hA && fdi_lsm.lp_rx_active_sts === 1'b1));
        force fdi_mb0.pl_state_sts = 4'h0;
        @(posedge clk);
        force fdi_mb0.pl_state_sts = 4'hA;
        release fdi_mb0.pl_state_sts;
      end
      "rst_valid": begin
        force fdi_mb0.lp_valid = 1'b1;
        @(posedge clk iff rst_n);
        force fdi_mb0.lp_valid = 1'b0;
        release fdi_mb0.lp_valid;
      end
      "rst_wake": begin
        force fdi_lsm.lp_wake_req = 1'b1;
        @(posedge clk iff rst_n);
        force fdi_lsm.lp_wake_req = 1'b0;
        release fdi_lsm.lp_wake_req;
      end
      "x_irdy": begin
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_mb0.lp_valid === 1'b0 &&
                           fdi_mb0.lp_irdy === 1'b0));
        force fdi_mb0.lp_irdy = 1'bx;
        @(posedge clk);
        force fdi_mb0.lp_irdy = 1'b0;
        release fdi_mb0.lp_irdy;
      end
      "x_wake": begin
        logic v;
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        v = fdi_lsm.lp_wake_req;
        force fdi_lsm.lp_wake_req = 1'bx;
        @(posedge clk);
        force fdi_lsm.lp_wake_req = v;
        release fdi_lsm.lp_wake_req;
      end
      "x_state": begin
        logic [3:0] v;
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        v = fdi_lsm.lp_state_req;
        force fdi_lsm.lp_state_req = {v[3:1], 1'bx};
        @(posedge clk);
        force fdi_lsm.lp_state_req = v;
        release fdi_lsm.lp_state_req;
      end
      "x_linkerror": begin
        logic v;
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        v = fdi_lsm.lp_linkerror;
        force fdi_lsm.lp_linkerror = 1'bx;
        @(posedge clk);
        force fdi_lsm.lp_linkerror = v;
        release fdi_lsm.lp_linkerror;
      end
      "x_clk_ack": begin
        logic v;
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        v = fdi_lsm.lp_clk_ack;
        force fdi_lsm.lp_clk_ack = 1'bx;
        @(posedge clk);
        force fdi_lsm.lp_clk_ack = v;
        release fdi_lsm.lp_clk_ack;
      end
      "x_rx_sts": begin
        logic v;
        // Past the first clock of Active, which FDI-R34 judges.
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_mb0.pl_valid === 1'b0));
        v = fdi_lsm.lp_rx_active_sts;
        force fdi_lsm.lp_rx_active_sts = 1'bx;
        @(posedge clk);
        force fdi_lsm.lp_rx_active_sts = v;
        release fdi_lsm.lp_rx_active_sts;
      end
      "x_valid": begin
        logic v;
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        v = fdi_mb0.lp_valid;
        force fdi_mb0.lp_valid = 1'bx;
        @(posedge clk);
        force fdi_mb0.lp_valid = v;
        release fdi_mb0.lp_valid;
      end
      "x_stallack": begin
        logic v;
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        v = fdi_mb0.lp_stallack;
        force fdi_mb0.lp_stallack = 1'bx;
        @(posedge clk);
        force fdi_mb0.lp_stallack = v;
        release fdi_mb0.lp_stallack;
      end
      "x_data": begin
        logic [BUS_W-1:0] d;
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_mb0.lp_valid === 1'b1 &&
                           fdi_mb0.lp_irdy === 1'b1 && fdi_mb0.pl_trdy === 1'b1));
        d = fdi_mb0.lp_data;
        d[8] = 1'bx;
        force fdi_mb0.lp_data = d;
        @(posedge clk);
        release fdi_mb0.lp_data;
      end
      "cancel": begin
        // Out of any half: no RX beat in the clock before either.
        do begin
          @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_mb0.pl_valid === 1'b0));
          @(negedge clk);
        end while (fdi_mb0.pl_valid !== 1'b0 || fdi_mb0.pl_flit_cancel !== 1'b0);
        force fdi_mb0.pl_flit_cancel = 1'b1;
        @(posedge clk);
        force fdi_mb0.pl_flit_cancel = 1'b0;
        release fdi_mb0.pl_flit_cancel;
      end
      "err_lost": begin
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_mb0.pl_valid === 1'b1));
        force fdi_mb0.pl_error = 1'b1;
        @(posedge clk);
        force fdi_mb0.pl_error = 1'b0;
        release fdi_mb0.pl_error;
      end
      "err_idle": begin
        @(negedge clk iff (rst_n && fdi_mb0.pl_state_sts == 4'h0 &&
                           fdi_lsm.pl_inband_pres === 1'b1 &&
                           fdi_lsm.pl_rx_active_req === 1'b0));
        force fdi_mb0.pl_error = 1'b1;
        @(posedge clk);
        force fdi_mb0.pl_error = 1'b0;
        release fdi_mb0.pl_error;
      end
      "stall_drop": begin
        @(posedge clk iff (fdi_mb0.pl_stallreq === 1'b1 && fdi_mb0.lp_stallack === 1'b0));
        force fdi_mb0.pl_stallreq = 1'b0;
        @(posedge clk);
        force fdi_mb0.pl_stallreq = 1'b1;
        release fdi_mb0.pl_stallreq;
      end
      "ack_alone": begin
        do begin
          @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_mb0.pl_stallreq === 1'b0));
          @(negedge clk);
        end while (fdi_mb0.pl_stallreq !== 1'b0 || fdi_mb0.lp_stallack !== 1'b0 ||
                   fdi_mb0.lp_valid !== 1'b0);
        force fdi_mb0.lp_stallack = 1'b1;
        @(posedge clk);
        release fdi_mb0.lp_stallack;
      end
      "valid_ack": begin
        @(negedge clk iff (fdi_mb0.pl_stallreq === 1'b1 && fdi_mb0.lp_stallack === 1'b1 &&
                           fdi_mb0.lp_valid === 1'b0));
        force fdi_mb0.lp_valid = 1'b1;
        @(posedge clk);
        release fdi_mb0.lp_valid;
      end
      "ack_same": begin
        do begin
          @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_mb0.pl_stallreq === 1'b0));
          @(negedge clk);
        end while (fdi_mb0.pl_stallreq !== 1'b1 || fdi_mb0.lp_valid !== 1'b0);
        force fdi_mb0.lp_stallack = 1'b1;
        @(posedge clk);
        release fdi_mb0.lp_stallack;
      end
      "ack_mid": begin
        automatic int unsigned beat_bytes = 64;  // the default FDI width
        int unsigned pos;              // transfers made of the flit under way
        bit          stalled;          // pl_stallreq up for a clock already
        void'($value$plusargs("beat_bytes=%d", beat_bytes));
        // The clock that shows lp_stallack may make a transfer too, which must
        // not be the flit's last.
        do begin
          @(posedge clk);
          if (fdi_mb0.lp_valid !== 1'b1 || fdi_mb0.lp_irdy !== 1'b1) pos = 0;
          else if (fdi_mb0.pl_trdy === 1'b1) pos = (pos + 1) % beats_per_flit(beat_bytes);
          stalled = fdi_mb0.pl_stallreq === 1'b1;
          @(negedge clk);
        end while (pos == 0 || pos + 1 == beats_per_flit(beat_bytes) || !stalled ||
                   fdi_mb0.pl_stallreq !== 1'b1 || fdi_mb0.lp_stallack !== 1'b0);
        force fdi_mb0.lp_stallack = 1'b1;
        @(posedge clk);
        release fdi_mb0.lp_stallack;
      end
      "wake_ack": begin
        repeat (2) @(posedge clk iff rst_n);
        @(negedge clk iff (rst_n && fdi_mb0.pl_state_sts == 4'h0 && fdi_lsm.lp_wake_req === 1'b0 &&
                           fdi_lsm.pl_wake_ack === 1'b0));
        force fdi_lsm.pl_wake_ack = 1'b1;
        @(posedge clk);
        force fdi_lsm.pl_wake_ack = 1'b0;
        release fdi_lsm.pl_wake_ack;
      end
      "wake_drop": begin
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_lsm.lp_wake_req === 1'b1 &&
                           fdi_lsm.pl_wake_ack === 1'b1));
        force fdi_lsm.pl_wake_ack = 1'b0;
        @(posedge clk);
        force fdi_lsm.pl_wake_ack = 1'b1;
        release fdi_lsm.pl_wake_ack;
      end
      "wake_short": begin
        @(posedge clk iff (fdi_lsm.lp_wake_req === 1'b1 && fdi_lsm.pl_wake_ack === 1'b0));
        force fdi_lsm.lp_wake_req = 1'b0;
        @(posedge clk);
        release fdi_lsm.lp_wake_req;
      end
      "wake_again": begin
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_lsm.lp_wake_req === 1'b1 &&
                           fdi_lsm.pl_wake_ack === 1'b1));
        force fdi_lsm.lp_wake_req = 1'b0;
        @(posedge clk);
        force fdi_lsm.lp_wake_req = 1'b1;
        @(posedge clk);
        release fdi_lsm.lp_wake_req;
      end
      "clk_fall": begin
        @(posedge clk iff (fdi_lsm.pl_clk_req === 1'b1 && fdi_lsm.lp_clk_ack === 1'b1));
        force fdi_lsm.lp_clk_ack = 1'b0;
        @(posedge clk);
        release fdi_lsm.lp_clk_ack;
      end
      "clk_short": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_lsm.pl_clk_req === 1'b1 &&
                           fdi_lsm.lp_clk_ack === 1'b0));
        force fdi_lsm.pl_clk_req = 1'b0;
        @(posedge clk);
        force fdi_lsm.pl_clk_req = 1'b1;
        release fdi_lsm.pl_clk_req;
      end
      "rx_alone": begin
        repeat (2) @(posedge clk iff rst_n);
        @(negedge clk iff (rst_n && fdi_mb0.pl_state_sts == 4'h0 &&
                           fdi_lsm.pl_rx_active_req === 1'b0 &&
                           fdi_lsm.lp_rx_active_sts === 1'b0));
        force fdi_lsm.lp_rx_active_sts = 1'b1;
        @(posedge clk);
        release fdi_lsm.lp_rx_active_sts;
      end
      "rx_sts_fall": begin
        // Past the first clock of Active, which FDI-R34 judges.
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_lsm.pl_rx_active_req === 1'b1 &&
                           fdi_lsm.lp_rx_active_sts === 1'b1 && fdi_mb0.pl_valid === 1'b0));
        force fdi_lsm.lp_rx_active_sts = 1'b0;
        @(posedge clk);
        release fdi_lsm.lp_rx_active_sts;
      end
      "rx_open": begin
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1 && fdi_lsm.pl_rx_active_req === 1'b0 &&
                           fdi_lsm.lp_rx_active_sts === 1'b0));
        force fdi_lsm.pl_rx_active_req = 1'b1;
        @(posedge clk);
        force fdi_lsm.pl_rx_active_req = 1'b0;
        release fdi_lsm.pl_rx_active_req;
      end
      "req_rsvd": begin
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        force fdi_lsm.lp_state_req = 4'h5;
        @(posedge clk);
        release fdi_lsm.lp_state_req;
      end
      "req_retrain": begin
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        force fdi_lsm.lp_state_req = 4'hB;
        @(posedge clk);
        release fdi_lsm.lp_state_req;
      end
      "vld_fall": begin
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        force fdi_lsm.pl_protocol_vld = 1'b0;
        @(posedge clk);
        force fdi_lsm.pl_protocol_vld = 1'b1;
        release fdi_lsm.pl_protocol_vld;
      end
      "vld_none": begin
        force fdi_lsm.pl_protocol_vld = 1'b0;
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        force fdi_lsm.pl_protocol_vld = 1'b1;
        release fdi_lsm.pl_protocol_vld;
      end
      "proto_change": begin
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        force fdi_lsm.pl_protocol = UCIE_PROTO_CXL2;
        @(posedge clk);
        force fdi_lsm.pl_protocol = UCIE_PROTO_STREAMING;
        release fdi_lsm.pl_protocol;
      end
      "fmt_change": begin
        @(negedge clk iff (fdi_mb0.pl_state_sts == 4'h1));
        force fdi_lsm.pl_protocol_flitfmt = 4'h5;
        @(posedge clk);
        force fdi_lsm.pl_protocol_flitfmt = UCIE_FLITFMT_6;
        release fdi_lsm.pl_protocol_flitfmt;
      end
      "sts_rsvd": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'hB));
        force fdi_mb0.pl_state_sts = 4'hF;
        repeat (2) @(posedge clk);
        force fdi_mb0.pl_state_sts = 4'hB;
        release fdi_mb0.pl_state_sts;
      end
      "sts_reset": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'hB));
        force fdi_mb0.pl_state_sts = 4'h0;
        repeat (2) @(posedge clk);
        force fdi_mb0.pl_state_sts = 4'hB;
        release fdi_mb0.pl_state_sts;
      end
      "rx_skip": begin
        @(posedge clk iff (fdi_mb0.pl_state_sts == 4'hB && fdi_lsm.pl_rx_active_req === 1'b0 &&
                           fdi_lsm.lp_rx_active_sts === 1'b0));
        force fdi_mb0.pl_state_sts = 4'h1;
        @(posedge clk);
        force fdi_mb0.pl_state_sts = 4'hB;
        release fdi_mb0.pl_state_sts;
      end
      default: ;
    endcase
  end

  initial begin
    bit tied;
    void'($value$plusargs("wake_tied=%b", tied));
    if (tied) force fdi_lsm.lp_wake_req = 1'b1;
  end

  initial begin
    bit comb;
    void'($value$plusargs("wake_comb=%b", comb));
    if (comb) begin
      corners_due++;
      @(posedge clk iff (fdi_mb0.pl_state_sts == 4'h0 && fdi_lsm.lp_wake_req === 1'b1 &&
                         fdi_lsm.pl_wake_ack === 1'b0));
      @(posedge fdi_lsm.pl_wake_ack);
      force fdi_lsm.lp_wake_req = 1'b0;
      @(negedge fdi_lsm.pl_wake_ack);
      force fdi_lsm.lp_wake_req = 1'b1;
      repeat (3) @(posedge clk);
      release fdi_lsm.lp_wake_req;
      corners_due--;
      $display("selftest top @ %0t: lp_wake_req moved with pl_wake_ack", $time);
    end
  end

  initial begin
    bit comb;
    void'($value$plusargs("clk_comb=%b", comb));
    if (comb) begin
      corners_due++;
      @(negedge fdi_lsm.pl_inband_pres iff (rst_n && fdi_mb0.pl_state_sts == 4'h0));
      @(posedge fdi_lsm.lp_clk_ack);
      force fdi_lsm.pl_clk_req = 1'b0;
      @(posedge clk);
      release fdi_lsm.pl_clk_req;
      corners_due--;
      $display("selftest top @ %0t: pl_clk_req fell with the rise of lp_clk_ack", $time);
    end
  end

  initial begin
    bit le_stall;
    void'($value$plusargs("trdy_le_stall=%b", le_stall));
    if (le_stall) begin
      @(posedge clk iff (fdi_mb0.pl_state_sts == 4'hA && fdi_mb0.pl_stallreq === 1'b1 &&
                         fdi_mb0.lp_stallack !== 1'b1 && fdi_mb0.lp_valid !== 1'b1));
      $display("selftest top @ %0t: pl_trdy forced high in LinkError during a stall handshake",
               $time);
      force fdi_mb0.pl_trdy = 1'b1;
      @(posedge clk);
      release fdi_mb0.pl_trdy;
      fdi_mb0.pl_trdy = 1'b0;
    end
  end

  initial begin
    uvm_config_db #(virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)))::set(null, "*", "fdi_mb0", fdi_mb0);
    uvm_config_db #(virtual ucie_fdi_lsm_if)::set(null, "*", "fdi_lsm", fdi_lsm);
    uvm_config_db #(virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)))::set(null, "*", "fdi_mb1", fdi_mb1);
    uvm_config_db #(virtual ucie_fdi_lsm_if)::set(null, "*", "fdi_lsm1", fdi_lsm1);
    run_test();
  end
endmodule
