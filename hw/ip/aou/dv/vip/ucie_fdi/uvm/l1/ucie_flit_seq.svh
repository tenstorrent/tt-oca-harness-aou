// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Sends flits with random cancel plans and gaps, until next_flit() has no
// more. By default each start gives the flits queued in `payloads`, then
// n_flits less the queued ones it sent, with all-zero payloads (what one means is up
// to the protocol layer above) or random ones (random_payload).
//
// A protocol layer that makes its flits itself extends this class and
// overrides next_flit(), and flit_done() if it needs to know when the model
// has finished with one. Everything the Adapter does to a flit stays here and
// in the PL driver: the cancels, gaps and bubbles, the Adapter-owned bytes,
// and dropping a flit made for a link that has since gone down.
class ucie_flit_seq extends uvm_sequence #(ucie_flit_item);
  `uvm_object_utils(ucie_flit_seq)

  int unsigned  n_flits = 8;
  int unsigned  cancel_pct = 0;   // chance a flit gets a cancel plan
  int unsigned  gap_pct = 30;     // chance of idle cycles before a flit
  int unsigned  bubble_pct;       // chance of a bubble before a beat
  bit           cancel_mix = 1'b0;  // cancel plans over every shape (mix_cancel_plan)
  bit           random_payload = 1'b0;
  // Flit Header Protocol ID (Byte 0 [7:6]) for a payload that leaves it 00b.
  // For Streaming any value but 00b is the Protocol Layer's to choose (r3.0
  // Table 3-5); 11b is only a default, which a protocol layer sets to its own.
  bit [1:0]     pid = 2'b11;
  ucie_flit_item payloads[$];
  protected int unsigned n_made;  // flits next_flit() has given in this start (default source)

  function new(string name = "ucie_flit_seq");
    super.new(name);
  endfunction

  // The next flit to send, in it.data (the Adapter-owned bytes are
  // overwritten); it may wait until there is one. `it` null ends the sequence.
  // The flit belongs to the link that is up, or comes up next, when this
  // returns.
  protected virtual task next_flit(output ucie_flit_item it);
    it = null;
    if (payloads.size() == 0 && n_made >= n_flits) return;
    n_made++;
    it = ucie_flit_item::type_id::create("it");
    if (payloads.size() != 0) it.copy_data(payloads.pop_front());
    else if (random_payload) it.randomize_payload();
  endtask

  // The model has finished with `it`: delivered, abandoned or dropped (on an
  // FDI of 512 B or more, taken into a transfer).
  protected virtual function void flit_done(ucie_flit_item it);
  endfunction

  task body();
    ucie_flit_sequencer s;
    if (!$cast(s, m_sequencer))
      `uvm_fatal(get_type_name(), "runs only on a ucie_fdi_agent's sequencer")
    n_made = 0;
    forever begin
      ucie_flit_item it;
      bit cancel;
      bit gap;
      next_flit(it);
      if (it == null) return;
      it.epoch = int'(s.gate.epoch);
      cancel = $urandom_range(99) < cancel_pct;
      gap = $urandom_range(99) < gap_pct;
      start_item(it);
      `UCIE_RANDOMIZE_WITH(it, {
        if (!cancel) { cancel_h0 == UCIE_CANCEL_NONE; cancel_h1 == UCIE_CANCEL_NONE; }
        else { cancel_h0 != UCIE_CANCEL_NONE || cancel_h1 != UCIE_CANCEL_NONE; }
        if (!gap) pre_gap == 0; else pre_gap inside {[1:6]};
        beat_gap_pct == bubble_pct;
      })
      if (cancel && cancel_mix) it.mix_cancel_plan();
      it.clear_adapter_bytes();
      if (it.data[0][7:6] == 2'b00) it.data[0][7:6] = pid;
      finish_item(it);
      flit_done(it);
    end
  endtask
endclass
