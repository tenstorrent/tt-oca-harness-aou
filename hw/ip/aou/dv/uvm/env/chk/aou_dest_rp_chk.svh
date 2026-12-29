// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// MAS 3.10 RP remapping, in every test, on the messages the DUT sends (L3
// ap_rx_msg) and the requests the remote die sends it (L3 ap_tx_msg), with
// DEST_RP and the lanes from the register mirror (aou_t1_rp_map_chk).
// FEAT-R09: a request or WriteData the DUT sends carries the DEST_RP of a lane
// in use; a ReadData or WriteResp answering a remote request that arrived on
// local RP x carries DEST_RP[x] (paired by ID with the oldest such request).
// FEAT-R10: a CrdtGrant carries credits only in the slots of local RPs (the
// source RP, not DEST_RP).
// While a test has given up on local RP x's M port until the next core reset
// (aou_unjudged), the response rule is only logged for responses on
// DEST_RP[x]: what the DUT sends there is undefined until then. That includes
// a response there whose ID pairs only with a request on another local RP: an
// orphan response's arbitrary ID can match another RP's request. That request
// stays outstanding for its own response; one the DUT really loses still shows
// as unanswered (its manager's and the scoreboard's checks).
class aou_dest_rp_chk extends uvm_component;
  `uvm_component_utils(aou_dest_rp_chk)

  uvm_tlm_analysis_fifo #(aou_msg) dut_fifo;   // DUT -> remote
  uvm_tlm_analysis_fifo #(aou_msg) tb_fifo;    // remote -> DUT

  int unsigned      local_rp_count = 1;
  aou_t1_rp_map_chk rp_map;   // DEST_RP and the lanes, from the mirror

  int unsigned n_axi[4];   // AXI messages per wire RP
  int unsigned n_rsp_ok;
  int unsigned n_grant;

  // Remote requests outstanding at the DUT, per kind (0 write, 1 read), local
  // RP and ID, in order.
  protected int unsigned pend[2][4][bit [9:0]];

  function new(string name, uvm_component parent);
    super.new(name, parent);
    dut_fifo = new("dut_fifo", this);
    tb_fifo  = new("tb_fifo", this);
  endfunction

  function bit [1:0] dest_rp(int unsigned x);
    return 2'(rp_map.rsp_wire(x));
  endfunction

  function bit is_dest(bit [1:0] rp);
    for (int unsigned r = 0; r < local_rp_count; r++)
      if (rp_map.req_wire(r) == 32'(rp)) return 1'b1;
    return 1'b0;
  endfunction

  function void take_tb(aou_msg t);
    aou_msg_req q;
    int k;
    if (!(t.msg_type inside {AOU_MT_WREQ, AOU_MT_RREQ}) || !$cast(q, t)) return;
    k = (t.msg_type == AOU_MT_RREQ) ? 1 : 0;
    if (pend[k][t.rp].exists(q.id)) pend[k][t.rp][q.id]++;
    else pend[k][t.rp][q.id] = 1;
  endfunction

  // A response on wire RP y for ID id: the request it answers arrived on local
  // RP x with DEST_RP[x] == y.
  function void take_rsp(int k, bit [1:0] y, bit [9:0] id, string what);
    int x = -1;
    int other = -1;
    if (given_up_on(y) == 8) aou_rule_log::check("FEAT-R09", get_type_name());
    for (int r = 0; r < int'(local_rp_count); r++) begin
      if (!pend[k][r].exists(id) || pend[k][r][id] == 0) continue;
      if (dest_rp(r) == y) x = r;
      else if (other < 0) other = r;
    end
    if (x >= 0) begin
      pend[k][x][id]--;
      n_rsp_ok++;
    end else if (other >= 0) begin
      // A response on a given-up RP's wire (an orphan's arbitrary ID) does not
      // take another RP's request, whose own response is still to come.
      if (given_up_on(y) == 8) pend[k][other][id]--;
      `AOU_UJ_RULE_ERROR("FEAT-R09", AOU_UJ_M, given_up_on(y), $sformatf(
          "FEAT-R09: %s ID %0h on RP %0d answers a request on local RP %0d, DEST_RP=%0d", what,
          id, y, other, dest_rp(other)))
    end else begin
      `AOU_UJ_RULE_ERROR("FEAT-R09", AOU_UJ_M, given_up_on(y), $sformatf(
          "FEAT-R09: %s ID %0h on RP %0d answers no outstanding remote request", what, id, y))
    end
  endfunction

  // The local RP whose M port a test has given up on and whose responses go out
  // on wire RP y, or 8 (none; aou_unjudged then judges).
  protected function int unsigned given_up_on(bit [1:0] y);
    for (int unsigned r = 0; r < local_rp_count; r++)
      if (aou_unjudged::off(AOU_UJ_M, r) && dest_rp(r) == y) return r;
    return 8;
  endfunction

  function void take_dut(aou_msg t);
    aou_msg_crdtgrant g;
    aou_msg_rdata d;
    aou_msg_wresp b;
    if (t.msg_type inside {AOU_MT_WREQ, AOU_MT_RREQ, AOU_MT_WDATA, AOU_MT_WDATAF}) begin
      n_axi[t.rp]++;
      aou_rule_log::check("FEAT-R09", get_type_name());
      if (!is_dest(t.rp)) begin
        aou_rule_log::fire("FEAT-R09", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
            "FEAT-R09: DUT sent msg_type %0d on RP %0d, not the DEST_RP of a lane in use",
            t.msg_type, t.rp))
      end
    end else if ($cast(d, t)) begin
      n_axi[t.rp]++;
      if (d.last) take_rsp(1, t.rp, d.id, "ReadData");
    end else if ($cast(b, t)) begin
      n_axi[t.rp]++;
      take_rsp(0, t.rp, b.id, "WriteResp");
    end else if ($cast(g, t)) begin
      n_grant++;
      // A die with all four RPs has no slot to leave empty.
      if (local_rp_count < 4) aou_rule_log::check("FEAT-R10", get_type_name());
      for (int unsigned r = local_rp_count; r < 4; r++) begin
        for (int c = 0; c < int'(AOU_CC_NUM); c++) begin
          if (g.get_cred(r, aou_cred_class_e'(c)) != 0) begin
            aou_rule_log::fire("FEAT-R10", get_type_name());
            `uvm_error(get_type_name(), $sformatf(
                "FEAT-R10: CrdtGrant grants credit in slot %0d, local RP_COUNT=%0d: %s", r,
                local_rp_count, g.convert2string()))
          end
        end
      end
    end
  endfunction

  // Requests reach the DUT before it can answer them, so draining the remote
  // side first keeps the pairing in order.
  task run_phase(uvm_phase phase);
    aou_msg m;
    aou_msg q;
    forever begin
      dut_fifo.get(m);
      while (tb_fifo.try_get(q)) take_tb(q);
      take_dut(m);
    end
  endtask

  function void check_phase(uvm_phase phase);
    aou_msg m;
    while (tb_fifo.try_get(m)) take_tb(m);
    while (dut_fifo.try_get(m)) take_dut(m);
  endfunction

  // Reset contract: remote requests outstanding at the DUT are lost with it.
  function void reset_flush();
    tb_fifo.flush();
    dut_fifo.flush();
    foreach (pend[k, r]) pend[k][r].delete();
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info(get_type_name(), $sformatf(
        "AXI messages per wire RP %p, %0d responses on the right RP, %0d CrdtGrants", n_axi,
        n_rsp_ok, n_grant), UVM_LOW)
  endfunction
endclass
