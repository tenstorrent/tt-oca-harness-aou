// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The expectation registry; see aou_t1_expect_catcher.
class aou_t1_expect extends uvm_component;
  `uvm_component_utils(aou_t1_expect)

  aou_t1_expect_catcher catcher;
  // Declared until the next core reset only (add_until_reset()).
  protected bit until_reset[string];

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    catcher = aou_t1_expect_catcher::type_id::create("catcher");
    uvm_report_cb::add(null, catcher);
  endfunction

  // Declares id expected between min and max times (max 0: unbounded). only:
  // text the message must contain too, so that the same rule broken elsewhere
  // stays an error. A second declaration of an id widens the first and never
  // drops its minimum: the larger min and the larger max stand, and a first
  // declaration without only stays without it; two texts do not add up, the second
  // replaces the first.
  function void add(string id, int unsigned min = 1, int unsigned max = 0, string only = "");
    if (catcher.min_cnt.exists(id)) begin
      if (catcher.min_cnt[id] > min) min = catcher.min_cnt[id];
      if (max != 0 && (catcher.max_cnt[id] == 0 || catcher.max_cnt[id] > max))
        max = catcher.max_cnt[id];
      if (!catcher.only.exists(id)) only = "";
    end
    if (only != "") catcher.only[id] = only;
    else catcher.only.delete(id);
    catcher.min_cnt[id] = min;
    catcher.max_cnt[id] = max;
    if (!catcher.hits.exists(id)) catcher.hits[id] = 0;
    `uvm_info(get_type_name(), $sformatf("expecting %s %0d..%0s times", id, min,
                                         max == 0 ? "any" : $sformatf("%0d", max)), UVM_LOW)
  endfunction

  // As add(), for a fault whose effects the next core reset ends: that reset
  // judges the count since this call and withdraws the declaration, so a
  // report of the same ID after it is an error again. Not for a fault in a flit
  // the Adapter may still be delivering at the reset: its report can follow
  // the reset, so declare that one with add() and remove() it with the link down.
  function void add_until_reset(string id, int unsigned min = 1, int unsigned max = 0,
                                string only = "");
    catcher.hits[id] = 0;
    until_reset[id] = 1'b1;
    add(id, min, max, only);
  endfunction

  function void remove(string id);
    until_reset.delete(id);
    if (catcher.min_cnt.exists(id)) begin
      catcher.min_cnt.delete(id);
      catcher.max_cnt.delete(id);
      catcher.only.delete(id);
    end
  endfunction

  // The env's reset_flush() calls this for every reset of the core.
  function void core_reset();
    string ids[$];
    foreach (until_reset[id]) ids.push_back(id);
    foreach (ids[i]) begin
      judge(ids[i]);
      `uvm_info(get_type_name(), $sformatf(
                "%s: %0d hit(s) up to the core reset; not expected after it", ids[i],
                count(ids[i])), UVM_LOW)
      remove(ids[i]);
      catcher.hits.delete(ids[i]);
    end
  endfunction

  protected function void judge(string id);
    int unsigned n = count(id);
    if (n < catcher.min_cnt[id] || (catcher.max_cnt[id] != 0 && n > catcher.max_cnt[id]))
      `uvm_error(get_type_name(), $sformatf("T1-EXP: %s seen %0d times, expected %0d..%0s",
                 id, n, catcher.min_cnt[id],
                 catcher.max_cnt[id] == 0 ? "any" : $sformatf("%0d", catcher.max_cnt[id])))
  endfunction

  function int unsigned count(string id);
    return catcher.hits.exists(id) ? catcher.hits[id] : 0;
  endfunction

  function bit is_expected(string id);
    return catcher.min_cnt.exists(id);
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    foreach (catcher.min_cnt[id]) judge(id);
  endfunction

  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    foreach (catcher.min_cnt[id])
      `uvm_info(get_type_name(), $sformatf("%s: %0d hit(s)", id, count(id)), UVM_LOW)
  endfunction
endclass
