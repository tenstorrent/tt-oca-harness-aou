// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Shared between L2 and the L1 components of one PHY. L2 opens the gate when
// the link is Active and closes it before leaving Active; L1 then stops at the
// next flit boundary in each direction, finishes a stall handshake under way,
// and reports quiet().
class ucie_fdi_gate extends uvm_object;
  `uvm_object_utils(ucie_fdi_gate)

  bit open = 1'b0;     // L2: mainband may run
  // L2: only the RX mainband may run, before Active (pl_state_sts still Reset
  // or Retrain after the rx_active handshake, UCIe r3.0 §10.2.7 rule 3;
  // +ucie_rx_early).
  bit rx_early = 1'b0;
  // L2: no RX flit may start although the link is Active: it takes the
  // Receiver through a pl_rx_active_req handshake there (LSM_EV_RX_PAUSE).
  bit rx_off = 1'b0;
  bit rx_busy = 1'b0;  // PL driver is inside a flit (including its replays)
  // PL driver: the beat of the flit it gives next or is giving, counted from
  // the flit's first (a replay of a cancelled half starts again at that
  // half's first beat); 0 between flits. It is the driver's own count: with
  // a cancel plan that gives the halves out of order (both halves cancelled,
  // or ucie_flit_item::h1_replay_resend_h0) it is not where the receiver
  // stands, and after a LinkError inside a flit it stays until the driver
  // has dropped the flit. rx_held: it is stopped before that beat by
  // ucie_fdi_cfg::rx_hold.
  int unsigned rx_idx = 0;
  bit rx_held = 1'b0;
  bit tx_busy = 1'b0;  // TX responder has seen part of a Protocol Layer flit (set_tx_busy)
  // TX responder: a stall handshake is under way, from pl_stallreq rising
  // until lp_stallack has fallen again (all four phases, UCIe r3.0 §10.3.2
  // rule 9).
  bit stall_busy = 1'b0;
  // L2 leaves Active for LinkError without waiting for a stall handshake under
  // way (r3.0 §10.3.3.7: "It is not required to complete the stallreq/ack
  // handshake before entering this state"): the TX responder then raises
  // pl_trdy only to finish a started flit, stall or not. The handshake itself
  // goes on into LinkError, where the responder drains the Protocol Layer
  // until lp_stallack (§10.3.3.7), and L2 leaves LinkError only once it has
  // finished (stall_busy low). Cleared when the gate opens again.
  bit stall_cut = 1'b0;
  local realtime tx_done_t = -1.0;  // when tx_busy last fell
  // L2 left Active mid-flit (LinkError, UCIe r3.0 §10.3.3.7): L1 abandons the
  // flits in progress at once instead of finishing them (a TX flit under an
  // open stall handshake is drained in LinkError, never delivered). Cleared
  // when the gate opens again.
  bit abort = 1'b0;
  int unsigned n_abandoned;  // RX flits (NOPs not counted) the PL driver abandoned on an abort
  int unsigned n_dropped;    // ... dropped before their first beat or their replay (epoch)
  // L1: a framing error was flagged on pl_error; L2 retrains the link. L2
  // clears it whenever it closes the gate.
  bit retrain_req = 1'b0;
  // L1: a unit cancelled after pl_error waits for its replay, from the clock
  // after the cancel until the link has retrained or gone down. L2 enters no
  // L1 or L2 meanwhile (UCIe r3.0 Table 10-3 pl_error: the link retrains).
  bit replay_wait = 1'b0;
  // Counts the links: drop_held() starts a new one. A flit made for an older
  // one (ucie_flit_item::epoch) is dropped, not sent.
  int unsigned epoch;

  function new(string name = "ucie_fdi_gate");
    super.new(name);
  endfunction

  // Every flit handed to the model and not yet started is dropped. The
  // link-state monitor calls it when the link goes down (LinkReset, Disabled,
  // LinkError: both sides flush the flits of the stack, UCIe r3.0 §10.3.3.5,
  // §10.3.3.6, §10.3.3.7), before its observers hear of it, so what they send
  // from then on belongs to the next link. A bench calls it when it resets the
  // layers above. A Retrain drops nothing.
  function void drop_held();
    epoch++;
  endfunction

  // No stall handshake under way (all four phases done).
  function bit stall_idle();
    return !stall_busy;
  endfunction

  // The PL driver may start an RX flit.
  function bit rx_open();
    return rx_link() && !rx_off;
  endfunction

  // The link takes RX flits, an RX pause in Active aside.
  function bit rx_link();
    return open || rx_early;
  endfunction

  // The TX responder updates tx_busy on every clock edge. It falls on the edge
  // of a flit's last transfer, and on that same edge the Protocol Layer may
  // legally raise lp_valid for its next flit. quiet() stays false until the
  // following edge, so L2 never changes pl_state_sts on the edge of the last
  // transfer, whichever order the simulator runs the two processes in.
  function void set_tx_busy(bit b);
    if (tx_busy && !b) tx_done_t = $realtime;
    tx_busy = b;
  endfunction

  // No flit in progress either way: with stall_cut set, L2 may enter
  // LinkError.
  function bit at_boundary();
    return !rx_busy && !tx_busy && tx_done_t != $realtime;
  endfunction

  // At a flit boundary and no stall handshake under way: L2 may change
  // pl_state_sts. A stand-alone stall the gate's closing caught is completed
  // first, so pl_trdy, which the handshake raises, is low again before the
  // status leaves Active (r3.0 Table 10-3 pl_trdy; §10.3.2 rule 3 forbids
  // cutting the handshake short).
  function bit quiet();
    return at_boundary() && !stall_busy;
  endfunction
endclass
