// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Write-data progress on the DUT's M ports, in every test.
//   T1-C46: once an M port has accepted an AW whose W burst is not finished,
//           and the remote die has nothing left to send (its transmit queue is
//           empty, so all WriteData it owes has reached the DUT), the DUT
//           presents the next W beat within bound cycles. Cycles in which the
//           subordinate holds WREADY low with WVALID high (backpressure) do
//           not count; a W handshake restarts the count. Reported once per
//           stall.
// AXI puts no bound on W after AW, so this is a progress check, not a
// protocol rule: the bound (+wprog_bound, default 2000 cycles) is far above
// any internal latency, and a stall that long with every byte inside the DUT
// is a hang in the making. Bursts are matched to AWs in order (AXI4 A5.1).
class aou_t1_wprog_chk extends uvm_component;
  `uvm_component_utils(aou_t1_wprog_chk)

  aou_axi_vif_t vif[];      // M ports
  aou_l3_model  model;      // the remote die's transmit queue
  int unsigned  bound = 2000;

  protected int unsigned n_aw[];
  protected int unsigned n_wl[];
  protected int unsigned idle[];
  protected int unsigned longest;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    void'($value$plusargs("wprog_bound=%d", bound));
  endfunction

  task run_phase(uvm_phase phase);
    n_aw = new[vif.size()];
    n_wl = new[vif.size()];
    idle = new[vif.size()];
    foreach (vif[r]) begin
      automatic int unsigned rr = r;
      fork
        watch(rr);
      join_none
    end
  endtask

  protected task watch(int unsigned r);
    forever begin
      bit wh;
      @(vif[r].mon_cb);
      if (vif[r].mon_cb.resetn !== 1'b1) begin
        n_aw[r] = 0;
        n_wl[r] = 0;
        idle[r] = 0;
        continue;
      end
      wh = vif[r].mon_cb.wvalid === 1'b1 && vif[r].mon_cb.wready === 1'b1;
      if (vif[r].mon_cb.awvalid === 1'b1 && vif[r].mon_cb.awready === 1'b1) n_aw[r]++;
      if (wh) begin
        idle[r] = 0;
        if (vif[r].mon_cb.wlast === 1'b1) n_wl[r]++;
        continue;
      end
      if (n_aw[r] <= n_wl[r] || model.pk.queued_msgs() != 0 || vif[r].mon_cb.wvalid === 1'b1)
        continue;
      idle[r]++;
      if (idle[r] > longest) longest = idle[r];
      if (idle[r] == bound) begin
        aou_rule_log::fire("T1-C46", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
            {"T1-C46: M port %0d has had an AW accepted with its W burst unfinished for %0d ",
             "cycles without presenting a W beat, with nothing left to send from the remote die"},
            r, bound))
      end
    end
  endtask

  function void report_phase(uvm_phase phase);
    aou_rule_log::check("T1-C46", get_type_name());
    `uvm_info(get_type_name(), $sformatf(
        "longest wait for a W beat with the remote die's data delivered: %0d cycles", longest),
        UVM_LOW)
  endfunction
endclass
