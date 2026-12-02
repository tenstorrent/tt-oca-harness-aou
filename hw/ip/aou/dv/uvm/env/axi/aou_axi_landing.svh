// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

typedef class aou_axi_base_seq;

// Writes a manager has sent and that have not yet been executed at their
// final destination. A component that answers a write early (AXI4 A6.5)
// gives its B before then; where it does not itself order later overlapping
// accesses behind such a write, the manager keeps the write's addresses
// reserved until it lands, as an integrator would. The sequences that hold
// writes to their landing (aou_axi_base_seq::hold_to_landing, the default)
// watch each write
// before sending it and, when its B comes before it has landed,
// hand the response here; whoever sees the write executed calls land(), which
// gives the response back to its sequence. Writes are known by ID and address,
// which the sequences keep unique among in-flight writes.
// Held responses are finished by land() or clear() themselves, from the
// caller's own thread, so a bus reset that stops the manager's driver threads
// cannot strand one.
class aou_axi_landing;
  protected int unsigned     pend[string];
  protected aou_axi_txn      held_t[string][$];
  protected aou_axi_base_seq held_s[string][$];

  protected function string key(bit [9:0] id, bit [63:0] addr);
    return $sformatf("%0h:%0h", id, addr);
  endfunction

  // Write t is about to be sent.
  function void watch(aou_axi_txn t);
    pend[key(t.id, t.addr)]++;
  endfunction

  // A watched write with this ID and address was executed (or will never be).
  function void land(bit [9:0] id, bit [63:0] addr);
    string k = key(id, addr);
    if (!pend.exists(k)) return;
    if (--pend[k] != 0) return;
    pend.delete(k);
    give_back(k);
  endfunction

  function bit pending(aou_axi_txn t);
    return pend.exists(key(t.id, t.addr));
  endfunction

  // Write t got its B before it landed: sequence s completes it when it lands.
  function void hold(aou_axi_base_seq s, aou_axi_txn t);
    string k = key(t.id, t.addr);
    held_t[k].push_back(t);
    held_s[k].push_back(s);
  endfunction

  // A reset drops every write in flight: nothing is waited for any more.
  function void clear();
    string ks[$];
    pend.delete();
    foreach (held_t[k]) ks.push_back(k);
    foreach (ks[i]) give_back(ks[i]);
  endfunction

  protected function void give_back(string k);
    aou_axi_txn      t[$];
    aou_axi_base_seq s[$];
    if (!held_t.exists(k)) return;
    t = held_t[k];
    s = held_s[k];
    held_t.delete(k);
    held_s.delete(k);
    foreach (t[i]) s[i].complete_held(t[i]);
  endfunction
endclass
