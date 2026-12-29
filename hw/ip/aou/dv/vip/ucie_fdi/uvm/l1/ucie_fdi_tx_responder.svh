// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Adapter side of the Protocol Layer's TX: pl_trdy by policy, and pl_stallreq (UCIe r3.0
// §10.3.2).
// - pl_trdy is low at flit boundaries while the gate is closed or
//   cfg.tx_hold is set; a started flit is always allowed to finish (Flit
//   mode exits from Active other than to PM "simply de-assert pl_trdy at a
//   Flit boundary before state transition", §10.3.2).
// - While pl_stallreq is high and lp_stallack low, the Adapter accepts the
//   data the Protocol Layer presents (§10.3.2 rule 7: "any data presented on
//   the interface must be accepted by the physical layer until the rising
//   edge of lp_stallack"), gate closed or open and tx_hold or not: trdy is
//   held high, or with cfg.stall_trdy_free follows its policy, lows included
//   ("pl_trdy is not required to be asserted consecutively"; every policy
//   raises it again). A Protocol Layer that presented a flit may keep it up
//   until it transfers (§10.2.4) and may not acknowledge before (rule 6), so
//   without this the handshake might never end (FDI-R11).
// - LinkError does not wait for the handshake (§10.3.3.7: "It is not
//   required to complete the stallreq/ack handshake before entering this
//   state"; gate.stall_cut, or gate.abort mid-flit): until the status is
//   LinkError, trdy only finishes a started flit (none after an abort, where
//   the partial flit is abandoned). It does not end the handshake either:
//   pl_stallreq falls only once lp_stallack is high, or in a reset (rule 3:
//   "A falling edge on pl_stallreq must only occur when lp_stallack is
//   asserted or when the domain is in reset"; the move from LinkError to
//   Reset is a state change, not that reset). So in LinkError the model
//   performs the handshake and drains the Protocol Layer until lp_stallack
//   ("If the lower layer decides to perform a pl_stallreq/lp_stallack
//   handshake, it must provide pl_trdy to the upper layer to drain the
//   packets", §10.3.3.7; rule 7; Table 10-3 pl_trdy allows it): trdy as in a
//   stall above (held high, or by policy with stall_trdy_free), and it drops
//   what it takes ("these packets could be dropped and not transmitted on the
//   Link"). Through the drain tx_beat keeps the Protocol Layer's place in a
//   flit an abort cut, so one that holds its partial flit may finish it and
//   acknowledge at its boundary (rule 4); one that stops presenting has
//   cleaned up its data path (§10.3.3.7, "even if pl_trdy is not asserted"),
//   and tx_beat restarts. L2 leaves LinkError for Reset only once the
//   handshake has finished, all four phases (gate.stall_busy low); a
//   Protocol Layer that never acknowledges there keeps the link in LinkError,
//   a progress failure the monitor reports (FDI-R57). LinkError is read from
//   pl_state_sts as sampled (the status of the clock before), so the drain
//   starts a clock after the status changes. A handshake L2 starts in
//   LinkError (ucie_lsm_cfg::le_stall_pct) drains the same way.
// - Stand-alone stalls (cfg.stall_pct) start only while the gate is open, at
//   a flit boundary, or mid-flit for cfg.stall_mid_pct of them (on a 256 B
//   FDI a flit is one beat, so always at a boundary). In Flit mode r3.0 uses
//   the handshake only on the way to PM (§10.3.2), so they are stress beyond
//   the spec. None begins once L2 has decided to leave Active: one requested
//   on the clock edge L2 closes the gate (the processes run in any order) is
//   withdrawn before pl_stallreq rises, because step() looks at the gate
//   again on the edge it would raise it, and L2 closes the gate at least one
//   edge before it changes the status. The exception is the order generator,
//   step(), L2 on that edge: step() still sees the gate open and raises
//   pl_stallreq there, and the stall is then handled as one already under
//   way, which is legal (the gate was open when it rose). One already raised
//   when L2 closes the gate for Retrain, LinkReset or Disabled runs to its
//   end, all four phases, before L2 changes the status (gate.stall_busy,
//   quiet()), so pl_trdy is never high outside Active (Table 10-3 pl_trdy);
//   one already raised when L2 leaves for LinkError is carried into it
//   (above). A PM entry's stall, which L2 starts after closing the gate, is
//   never withdrawn and ends with lp_stallack before L2 leaves Active.
// - pl_stallreq rises only with lp_stallack low and falls only with it high
//   (rules 2 and 3, FDI-R08). Reset (rst_n, the interface's own reset) drops
//   it (rule 3 allows that) and ends any handshake in progress, so neither a
//   stand-alone stall nor the stall of a PM entry that a reset stopped is
//   resumed afterwards. Nothing else ends a handshake early.
class ucie_fdi_tx_responder extends uvm_component;
  `uvm_component_utils(ucie_fdi_tx_responder)

  virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)) vif;
  ucie_fdi_cfg cfg;

  local bit          trdy_q;
  local bit          stallreq_q;
  local bit          stall_want;
  local bit          stall_solo;  // the stall wanted is a stand-alone one (random_stalls)
  // Resets that ended a handshake under way, and stand-alone stalls
  // withdrawn before pl_stallreq rose.
  local int unsigned n_resets;
  local bit          began;       // the last stall_begin() ended with lp_stallack high
  // stall_hold()
  local bit          hold_wait;   // waiting for lp_stallack
  local bit          hold_free;   // stall_release() called ...
  local int unsigned hold_after;  // ... and its clocks after the acknowledge
  local int unsigned tx_beat;
  local bit          run_val;
  local int unsigned run_left;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  task run_phase(uvm_phase phase);
    vif.drv_cb.pl_trdy <= 1'b0;
    vif.drv_cb.pl_stallreq <= 1'b0;
    fork
      random_stalls();
    join_none
    forever begin
      @(vif.drv_cb);
      step();
      vif.drv_cb.pl_trdy <= trdy_q;
      vif.drv_cb.pl_stallreq <= stallreq_q;
    end
  endtask

  local function void step();
    bit ack = vif.drv_cb.lp_stallack === 1'b1;
    bit pres = vif.drv_cb.lp_valid === 1'b1 && vif.drv_cb.lp_irdy === 1'b1;
    bit le = vif.drv_cb.pl_state_sts === FDI_STS_LINKERROR;
    bit hs = stallreq_q && !ack;  // a stall handshake waited for lp_stallack in that clock
    bit rise = 1'b0;
    if (vif.drv_cb.rst_n !== 1'b1) begin
      trdy_q = 1'b0;
      stallreq_q = 1'b0;
      if (stall_want || cfg.gate.stall_busy) n_resets++;
      stall_want = 1'b0;
      cfg.gate.stall_busy = 1'b0;
      tx_beat = 0;
      cfg.gate.set_tx_busy(1'b0);
      return;
    end
    // A stand-alone stall not yet raised is withdrawn once L2 has closed the
    // gate to leave Active (see the header): random_stalls() may have seen the
    // gate open on the very edge L2 closed it.
    if (stall_want && stall_solo && !stallreq_q &&
        (!cfg.gate.open || cfg.gate.abort || cfg.gate.stall_cut)) begin
      n_resets++;
      stall_want = 1'b0;
      cfg.gate.stall_busy = 1'b0;
    end
    if (trdy_q && pres) tx_beat = (tx_beat + 1) % cfg.bpf();
    // LinkError mid-flit: the partial TX flit is abandoned, never accepted;
    // with a stall handshake open its place is kept for the drain, until the
    // Protocol Layer stops presenting in LinkError (it cleaned up). In Active
    // one that stops part-way has broken the flit (FDI-R02): it is dropped, and
    // the next transfer starts a flit, as in the monitor.
    if (cfg.gate.abort && !hs || !pres) tx_beat = 0;
    // A drain is no flit in progress for L2: none is delivered.
    cfg.gate.set_tx_busy(tx_beat != 0 && !cfg.gate.abort && !le);

    if (stall_want && !stallreq_q && !ack) begin
      stallreq_q = 1'b1;
      rise = 1'b1;
    end else if (!stall_want && stallreq_q && ack) begin
      stallreq_q = 1'b0;
    end

    if (stallreq_q && !ack && le) trdy_q = cfg.stall_trdy_free ? policy() : 1'b1;  // drain
    else if (cfg.gate.abort) trdy_q = 1'b0;
    else if (stallreq_q && !ack && !cfg.gate.stall_cut)
      trdy_q = cfg.stall_trdy_free ? policy() : 1'b1;
    else if (!cfg.gate.open || cfg.tx_hold) trdy_q = tx_beat != 0;
    else trdy_q = policy();
    // Rule 7 corner: half of the mid-flit stalls start with pl_trdy low.
    if (rise && cfg.stall_trdy_free && tx_beat != 0 && $urandom_range(1) != 0) trdy_q = 1'b0;
  endfunction

  local function bit policy();
    case (cfg.trdy_policy)
      UCIE_TRDY_RANDOM: return $urandom_range(99) < cfg.trdy_pct;
      UCIE_TRDY_BURSTY: begin
        if (run_left == 0) begin
          run_val = !run_val;
          run_left = $urandom_range(cfg.burst_max, 1);
        end
        run_left--;
        return run_val;
      end
      UCIE_TRDY_HOLES:  return tx_beat == 0 || $urandom_range(99) >= cfg.hole_pct;
      default:         return 1'b1;
    endcase
  endfunction

  // One stand-alone stall for a test: the whole handshake, held from
  // lp_stallack until stall_release(). The model keeps it legal whatever the
  // caller does: pl_stallreq falls only after the acknowledge (rule 3), and
  // it is over when all four phases are done, or when a reset or a link that
  // leaves Active ended or withdrew it. Returns at once, so a stall_release()
  // any time after it is the end of this stall.
  task stall_hold();
    hold_free = 1'b0;
    hold_wait = 1'b1;
    fork
      hold_run();
    join_none
  endtask

  local task hold_run();
    int unsigned r;
    stall_begin(1'b1);
    hold_wait = 1'b0;
    if (!began) return;
    r = n_resets;
    while (!hold_free && r == n_resets) @(vif.drv_cb);
    for (int unsigned n = 0; n < hold_after && r == n_resets; n++) @(vif.drv_cb);
    if (r == n_resets) stall_end();
  endtask

  // Ends the stall stall_hold() holds `after` clocks from now, or from its
  // acknowledge if that comes later.
  function void stall_release(int unsigned after = 0);
    hold_after = after;
    hold_free = 1'b1;
  endfunction

  // stall_hold() still waits for lp_stallack.
  function bit stall_waiting();
    return hold_wait;
  endfunction

  // Raise pl_stallreq and return once lp_stallack is high. Used by L2 before
  // a PM entry and by the random stalls (solo); callers take turns. Returns
  // early if a reset ends the handshake or is on, or if a stand-alone stall is
  // withdrawn before pl_stallreq rises because L2 closed the gate (the caller
  // then skips stall_end). A caller may call stall_end before this returns:
  // pl_stallreq then still waits for lp_stallack before it falls.
  task stall_begin(bit solo = 1'b0);
    int unsigned r;
    while (cfg.gate.stall_busy) @(vif.drv_cb);
    // In a reset's first clock step() may have run already: a stall wanted from
    // here on would outlive a reset of one clock.
    began = 1'b0;
    if (vif.drv_cb.rst_n !== 1'b1) return;
    cfg.gate.stall_busy = 1'b1;
    stall_solo = solo;
    stall_want = 1'b1;
    r = n_resets;
    do @(vif.drv_cb);
    while (!(stallreq_q && vif.drv_cb.lp_stallack === 1'b1) && r == n_resets);
    began = r == n_resets;
  endtask

  // Drop pl_stallreq and return once lp_stallack is low again: the
  // handshake's four phases are done (r3.0 §10.3.2 rule 9).
  task stall_end();
    int unsigned r = n_resets;
    stall_want = 1'b0;
    do @(vif.drv_cb); while ((stallreq_q || vif.drv_cb.lp_stallack !== 1'b0) && r == n_resets);
    if (r == n_resets) cfg.gate.stall_busy = 1'b0;
  endtask

  function bit stalled();
    return stall_want;
  endfunction

  // Stand-alone stalls (cfg.stall_pct; see the header). Only while the gate
  // is open: L2 closes it before it leaves Active and then waits for one
  // already under way (gate.quiet()); one requested on the edge it closes is
  // withdrawn in step(), unless step() raised it on that same edge before L2
  // closed the gate (then it is one under way). A reset ends one where it
  // stands.
  // stall_pct may change during the run (a bench may vary it in phases), so
  // the loop runs even while it is 0.
  local task random_stalls();
    forever begin
      bit mid;
      int unsigned r;
      @(vif.drv_cb);
      if (cfg.stall_pct == 0) continue;
      mid = cfg.bpf() > 1 && $urandom_range(99) < cfg.stall_mid_pct;
      // None while the TX is held (tx_hold): the handshake raises pl_trdy
      // (rule 7) and would let flits through the hold.
      if (cfg.gate.open && !cfg.tx_hold && (mid ? tx_beat != 0 : tx_beat == 0) &&
          !cfg.gate.stall_busy && $urandom_range(99) < cfg.stall_pct) begin
        stall_begin(1'b1);
        r = n_resets;
        if (began) repeat ($urandom_range(cfg.stall_hold_max, cfg.stall_hold_min))
          @(vif.drv_cb);
        if (began && r == n_resets) stall_end();
        repeat (cfg.bpf()) @(vif.drv_cb);
      end
    end
  endtask
endclass
