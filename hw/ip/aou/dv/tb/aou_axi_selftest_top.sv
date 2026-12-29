// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

`timescale 1ns/1ps

// AXI L4 self-test bench, no DUT: a manager agent and a subordinate agent on one
// aou_axi_bus_if, checked by the manager's monitor and the scoreboard. axi1 has no
// agent: aou_axi_rule_faults plays both of its sides, and its reset pin, to break the
// monitor's rules. On axi0 no DUT drives a VALID, so its reset pin stays high.
module aou_axi_selftest_top;
  import uvm_pkg::*;
  import aou_axi_selftest_pkg::*;

  logic clk;
  logic resetn;

  initial clk = 1'b0;
  always #0.5 clk = ~clk;

  initial begin
    resetn = 1'b0;
    repeat (10) @(posedge clk);
    resetn <= 1'b1;
  end

  wire axi1_resetn;
  aou_axi_bus_if #(.DATA_W(1024)) axi0 (.clk(clk), .resetn(resetn));
  aou_axi_bus_if #(.DATA_W(1024)) axi1 (.clk(clk), .resetn(axi1_resetn));
  assign axi1_resetn = resetn & axi1.hw_resetn;
  assign axi0.hw_resetn = 1'b1;
  initial axi1.hw_resetn = 1'b1;

  initial begin
    uvm_config_db#(aou_axi_pkg::aou_axi_vif_t)::set(null, "*", "axi0", axi0);
    uvm_config_db#(aou_axi_pkg::aou_axi_vif_t)::set(null, "*", "axi1", axi1);
    run_test("aou_axi_selftest_test");
  end
endmodule
