// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Proves that each protocol rule of aou_axi_monitor (AXI-R01 to AXI-R20) can
// fail. A passive monitor watches an interface with no agent on it; run() plays
// both sides by hand, first legal transfers next to each limit, which must raise
// nothing, then one broken transfer per case, which must raise that rule, the
// expected number of times, and no other (any other error stays a UVM_ERROR). The
// read left open for AXI-R17 is judged in report_phase. AXI-R18 (unknown values)
// needs a four-state simulator and is skipped on Verilator.
class aou_axi_rule_faults extends uvm_component;
  `uvm_component_utils(aou_axi_rule_faults)

  localparam bit [63:0]    BASE = 64'h0000_0003_0000_0000;
  localparam bit [127:0]   ALL  = {64'h0, {64{1'b1}}};   // the lanes of a 64-byte bus
  localparam bit [1023:0]  DATA = 1024'h5A;

  aou_axi_selftest_catcher catcher;
  int unsigned             n_cases;

  protected aou_axi_cfg     cfg;
  protected aou_axi_monitor mon;
  protected aou_axi_vif_t   vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(aou_axi_vif_t)::get(this, "", "axi1", vif))
      `uvm_fatal(get_type_name(), "no aou_axi_bus_if under config_db key axi1")
    cfg = aou_axi_cfg::type_id::create("cfg");
    cfg.vif        = vif;
    cfg.data_bytes = 64;
    cfg.cov_en     = 1'b0;
    mon = aou_axi_monitor::type_id::create("mon", this);
    mon.cfg = cfg;
  endfunction

  // The power-on reset of this bench leaves the reset pin high, as a software reset
  // does: AXI-R20 must not judge the BVALID held high in it.
  task run_phase(uvm_phase phase);
    idle();
    vif.sub_cb.bvalid <= 1'b1;
    tick(4);
    if (vif.mgr_cb.resetn !== 1'b0)
      `uvm_error(get_type_name(), "the power-on reset ended before the software reset case")
    idle();
  endtask

  task run();
    @(vif.mgr_cb);
    while (vif.mgr_cb.resetn !== 1'b1) @(vif.mgr_cb);
    catcher.expected.delete();
    legal();
    stability();
    write_bursts();
    responses();
    requests();
    unknowns();
    hw_reset();
    // Left open: AXI-R17 at the end of the test.
    catcher.expected["AXI-R17"] = 1'b1;
    ar(10'd1, BASE, 8'd0);
  endtask

  function void report_phase(uvm_phase phase);
    if (catcher.count("AXI-R17") != 1)
      `uvm_error(get_type_name(), $sformatf("read never answered: %0d AXI-R17 errors, expected 1",
                                            catcher.count("AXI-R17")))
    `uvm_info(get_type_name(), $sformatf("%0d broken transfers, each flagged by its rule",
                                         n_cases), UVM_LOW)
  endfunction

  // ---- Bus primitives: called after a clock edge, and return after one ----

  protected task tick(int unsigned n = 1);
    repeat (n) @(vif.mgr_cb);
  endtask

  // Every VALID and READY low.
  protected function void quiet();
    vif.mgr_cb.awvalid <= 1'b0;
    vif.mgr_cb.wvalid  <= 1'b0;
    vif.mgr_cb.arvalid <= 1'b0;
    vif.mgr_cb.bready  <= 1'b0;
    vif.mgr_cb.rready  <= 1'b0;
    vif.sub_cb.bvalid  <= 1'b0;
    vif.sub_cb.rvalid  <= 1'b0;
    vif.sub_cb.awready <= 1'b0;
    vif.sub_cb.wready  <= 1'b0;
    vif.sub_cb.arready <= 1'b0;
  endfunction

  protected function void idle();
    quiet();
    put_aw(10'd0, BASE, 8'd0);
    put_w('0, '0, 1'b0);
    put_ar(10'd0, BASE, 8'd0);
    put_b(10'd0);
    put_r(10'd0, 1'b0);
  endfunction

  protected function void put_aw(bit [9:0] id, bit [63:0] addr, bit [7:0] len,
                                 bit [2:0] size = 3'd6, bit [1:0] burst = AOU_AXI_INCR,
                                 bit lock = 1'b0);
    vif.mgr_cb.awid    <= id;
    vif.mgr_cb.awaddr  <= addr;
    vif.mgr_cb.awlen   <= len;
    vif.mgr_cb.awsize  <= size;
    vif.mgr_cb.awburst <= burst;
    vif.mgr_cb.awlock  <= lock;
    vif.mgr_cb.awcache <= '0;
    vif.mgr_cb.awprot  <= '0;
    vif.mgr_cb.awqos   <= '0;
    vif.mgr_cb.awuser  <= '0;
  endfunction

  protected function void put_ar(bit [9:0] id, bit [63:0] addr, bit [7:0] len,
                                 bit [2:0] size = 3'd6, bit [1:0] burst = AOU_AXI_INCR,
                                 bit lock = 1'b0);
    vif.mgr_cb.arid    <= id;
    vif.mgr_cb.araddr  <= addr;
    vif.mgr_cb.arlen   <= len;
    vif.mgr_cb.arsize  <= size;
    vif.mgr_cb.arburst <= burst;
    vif.mgr_cb.arlock  <= lock;
    vif.mgr_cb.arcache <= '0;
    vif.mgr_cb.arprot  <= '0;
    vif.mgr_cb.arqos   <= '0;
    vif.mgr_cb.aruser  <= '0;
  endfunction

  protected function void put_w(logic [1023:0] data, bit [127:0] strb, bit last);
    vif.mgr_cb.wdata <= data;
    vif.mgr_cb.wstrb <= strb;
    vif.mgr_cb.wlast <= last;
    vif.mgr_cb.wuser <= '0;
  endfunction

  protected function void put_b(bit [9:0] id);
    vif.sub_cb.bid   <= id;
    vif.sub_cb.bresp <= AOU_AXI_OKAY;
    vif.sub_cb.buser <= '0;
  endfunction

  protected function void put_r(bit [9:0] id, bit last, logic [1023:0] data = DATA,
                                bit [1:0] resp = AOU_AXI_OKAY);
    vif.sub_cb.rid   <= id;
    vif.sub_cb.rdata <= data;
    vif.sub_cb.rresp <= resp;
    vif.sub_cb.rlast <= last;
    vif.sub_cb.ruser <= '0;
  endfunction

  // One-cycle handshakes with whatever payload is on the bus.
  protected task hs_aw();
    vif.mgr_cb.awvalid <= 1'b1;
    vif.sub_cb.awready <= 1'b1;
    tick();
    quiet();
  endtask

  protected task hs_ar();
    vif.mgr_cb.arvalid <= 1'b1;
    vif.sub_cb.arready <= 1'b1;
    tick();
    quiet();
  endtask

  protected task hs_w();
    vif.mgr_cb.wvalid <= 1'b1;
    vif.sub_cb.wready <= 1'b1;
    tick();
    quiet();
  endtask

  protected task hs_b();
    vif.sub_cb.bvalid <= 1'b1;
    vif.mgr_cb.bready <= 1'b1;
    tick();
    quiet();
  endtask

  protected task hs_r();
    vif.sub_cb.rvalid <= 1'b1;
    vif.mgr_cb.rready <= 1'b1;
    tick();
    quiet();
  endtask

  protected task aw(bit [9:0] id, bit [63:0] addr, bit [7:0] len, bit [2:0] size = 3'd6,
                    bit [1:0] burst = AOU_AXI_INCR, bit lock = 1'b0);
    put_aw(id, addr, len, size, burst, lock);
    hs_aw();
  endtask

  protected task ar(bit [9:0] id, bit [63:0] addr, bit [7:0] len, bit [2:0] size = 3'd6,
                    bit [1:0] burst = AOU_AXI_INCR, bit lock = 1'b0);
    put_ar(id, addr, len, size, burst, lock);
    hs_ar();
  endtask

  protected task w(bit last, bit [127:0] strb = ALL, logic [1023:0] data = DATA);
    put_w(data, strb, last);
    hs_w();
  endtask

  protected task b(bit [9:0] id);
    put_b(id);
    hs_b();
  endtask

  protected task rd(bit [9:0] id, bit last, logic [1023:0] data = DATA,
                    bit [1:0] resp = AOU_AXI_OKAY);
    put_r(id, last, data, resp);
    hs_r();
  endtask

  // A complete legal write (zero strobes) or read.
  protected task transfer(bit is_rd, bit [63:0] addr, bit [7:0] len, bit [2:0] size = 3'd6,
                          bit [1:0] burst = AOU_AXI_INCR, bit lock = 1'b0);
    if (is_rd) begin
      ar(10'd1, addr, len, size, burst, lock);
      for (int i = 0; i <= int'(len); i++) rd(10'd1, i == int'(len));
    end else begin
      aw(10'd1, addr, len, size, burst, lock);
      for (int i = 0; i <= int'(len); i++) w(i == int'(len), '0);
      b(10'd1);
    end
  endtask

  // ---- Judging ----

  protected function void arm(string rule);
    catcher.expected.delete();
    catcher.by_rule.delete();
    catcher.expected[rule] = 1'b1;
  endfunction

  // The broken transfer is over: the rule must have fired n times since arm().
  // The monitor then forgets what the case left behind.
  protected task judge(string rule, string what, int unsigned n = 1);
    quiet();
    tick(2);
    n_cases++;
    if (catcher.count(rule) != n)
      `uvm_error(get_type_name(), $sformatf("%s: %0d %s errors, expected %0d", what,
                                            catcher.count(rule), rule, n))
    catcher.expected.delete();
    mon.reset_flush(1'b1);
  endtask

  // ---- Cases ----

  protected task legal();
    for (int d = 0; d < 2; d++) begin
      bit r = 1'(d);
      transfer(r, BASE + 64'hF80, 8'd1);                          // ends at the 4 KB line
      transfer(r, BASE + 64'h13, 8'd3, 3'd2);                     // unaligned INCR
      transfer(r, BASE + 64'h40, 8'd1, 3'd6, AOU_AXI_WRAP);
      transfer(r, BASE + 64'h40, 8'd3, 3'd6, AOU_AXI_WRAP);
      transfer(r, BASE + 64'h08, 8'd7, 3'd3, AOU_AXI_WRAP);
      transfer(r, BASE + 64'h04, 8'd15, 3'd2, AOU_AXI_WRAP);
      transfer(r, BASE, 8'd15, 3'd6, AOU_AXI_FIXED);
      transfer(r, BASE + 64'h80, 8'd1, 3'd6, AOU_AXI_INCR, 1'b1);  // exclusive, 128 bytes
    end
    // W before its AW, strobes exactly on the active lanes, B straight after.
    w(1'b1, 128'hF0);
    aw(10'd2, BASE + 64'h4, 8'd0, 3'd2);
    b(10'd2);
    // Payload may change once its handshake is over, and while VALID is low.
    ar(10'd3, BASE, 8'd1);
    put_ar(10'd4, BASE + 64'h40, 8'd0);
    put_r(10'd9, 1'b1);
    tick(2);
    put_r(10'd3, 1'b0);
    rd(10'd3, 1'b0);
    rd(10'd3, 1'b1);
    // Response held through a stall.
    ar(10'd5, BASE, 8'd0);
    put_r(10'd5, 1'b1);
    vif.sub_cb.rvalid <= 1'b1;
    tick(3);
    hs_r();
    tick(2);
    if (mon.outstanding() != 0)
      `uvm_error(get_type_name(), $sformatf("%0d legal transfers did not complete",
                                            mon.outstanding()))
  endtask

  // AXI-R01 to AXI-R05: VALID withdrawn, then payload changed, before READY.
  protected task stability();
    string ch[5] = '{"AW", "W", "B", "AR", "R"};
    for (int c = 0; c < 5; c++) begin
      string rule = $sformatf("AXI-R%02d", c + 1);
      for (int k = 0; k < 2; k++) begin
        // Something for the B or R to answer.
        if (c == 2) begin
          aw(10'd1, BASE, 8'd0);
          w(1'b1);
        end
        if (c == 4) ar(10'd1, BASE, 8'd0);
        put_aw(10'd1, BASE, 8'd0);
        put_w(DATA, ALL, 1'b1);
        put_ar(10'd1, BASE, 8'd0);
        put_b(10'd1);
        put_r(10'd1, 1'b1);
        arm(rule);
        set_valid(c, 1'b1);
        tick(2);
        if (k == 0) begin
          set_valid(c, 1'b0);
        end else begin
          case (c)
            0: vif.mgr_cb.awuser <= 16'h1;
            1: vif.mgr_cb.wdata[7:0] <= 8'hA5;
            2: vif.sub_cb.bresp <= AOU_AXI_SLVERR;
            3: vif.mgr_cb.araddr <= BASE + 64'h40;
            default: vif.sub_cb.rresp <= AOU_AXI_SLVERR;
          endcase
          case (c)
            0: vif.sub_cb.awready <= 1'b1;
            1: vif.sub_cb.wready <= 1'b1;
            2: vif.mgr_cb.bready <= 1'b1;
            3: vif.sub_cb.arready <= 1'b1;
            default: vif.mgr_cb.rready <= 1'b1;
          endcase
        end
        tick();
        judge(rule, {ch[c], k == 0 ? "VALID withdrawn" : " payload changed", " before READY"});
      end
    end
  endtask

  protected function void set_valid(int c, logic v);
    case (c)
      0: vif.mgr_cb.awvalid <= v;
      1: vif.mgr_cb.wvalid <= v;
      2: vif.sub_cb.bvalid <= v;
      3: vif.mgr_cb.arvalid <= v;
      default: vif.sub_cb.rvalid <= v;
    endcase
  endfunction

  protected function void set_ready(int c, logic v);
    case (c)
      0: vif.sub_cb.awready <= v;
      1: vif.sub_cb.wready <= v;
      2: vif.mgr_cb.bready <= v;
      3: vif.sub_cb.arready <= v;
      default: vif.mgr_cb.rready <= v;
    endcase
  endfunction

  // AXI-R06 and AXI-R16.
  protected task write_bursts();
    arm("AXI-R06");
    aw(10'd1, BASE, 8'd3);
    w(1'b0);
    w(1'b1);
    judge("AXI-R06", "WLAST two beats early");
    // At the beat past AWLEN, and again when WLAST comes.
    arm("AXI-R06");
    aw(10'd1, BASE, 8'd1);
    w(1'b0);
    w(1'b0);
    w(1'b1);
    judge("AXI-R06", "WLAST one beat late", 2);
    arm("AXI-R06");
    w(1'b1);
    aw(10'd1, BASE, 8'd1);
    judge("AXI-R06", "short W burst before its AW");
    arm("AXI-R16");
    aw(10'd1, BASE + 64'h4, 8'd0, 3'd2);
    w(1'b1, 128'h1F0);
    judge("AXI-R16", "WSTRB one lane above the active ones");
    arm("AXI-R16");
    aw(10'd1, BASE + 64'h5, 8'd1, 3'd2);
    w(1'b0, 128'hF0);    // lane 4 is below the unaligned start
    w(1'b1, 128'hF00);
    judge("AXI-R16", "WSTRB below an unaligned start");
  endtask

  // AXI-R07, AXI-R08 and AXI-R09.
  protected task responses();
    arm("AXI-R07");
    aw(10'd5, BASE, 8'd0);
    w(1'b1);
    b(10'd6);
    judge("AXI-R07", "B with the ID of no write");
    arm("AXI-R07");
    aw(10'd5, BASE, 8'd1);
    w(1'b0);
    b(10'd5);
    judge("AXI-R07", "B before the last W beat");
    arm("AXI-R07");
    w(1'b1);
    b(10'd5);
    judge("AXI-R07", "B before the AW");
    arm("AXI-R07");
    aw(10'd5, BASE, 8'd0);
    put_w(DATA, ALL, 1'b1);
    put_b(10'd5);
    vif.sub_cb.bvalid <= 1'b1;
    vif.mgr_cb.bready <= 1'b1;
    hs_w();
    judge("AXI-R07", "B in the cycle of the last W handshake");
    arm("AXI-R07");
    w(1'b1);
    put_b(10'd5);
    vif.sub_cb.bvalid <= 1'b1;
    tick(2);
    put_aw(10'd5, BASE, 8'd0);
    vif.mgr_cb.awvalid <= 1'b1;
    vif.sub_cb.awready <= 1'b1;
    tick();
    vif.mgr_cb.awvalid <= 1'b0;
    vif.sub_cb.awready <= 1'b0;
    tick();
    hs_b();
    judge("AXI-R07", "BVALID raised before the AW and taken after it");
    arm("AXI-R07");
    aw(10'd5, BASE, 8'd0);
    w(1'b1);
    mon.reset_flush(1'b1);
    b(10'd5);
    judge("AXI-R07", "B after a reset for a write from before it");

    arm("AXI-R08");
    ar(10'd5, BASE, 8'd0);
    rd(10'd6, 1'b1);
    judge("AXI-R08", "R with the ID of no read");
    arm("AXI-R08");
    put_ar(10'd5, BASE, 8'd0);
    put_r(10'd5, 1'b1);
    vif.sub_cb.rvalid <= 1'b1;
    vif.mgr_cb.rready <= 1'b1;
    hs_ar();
    judge("AXI-R08", "R in the cycle of the AR handshake");
    arm("AXI-R08");
    put_r(10'd5, 1'b1);
    vif.sub_cb.rvalid <= 1'b1;
    tick(2);
    put_ar(10'd5, BASE, 8'd0);
    vif.mgr_cb.arvalid <= 1'b1;
    vif.sub_cb.arready <= 1'b1;
    tick();
    vif.mgr_cb.arvalid <= 1'b0;
    vif.sub_cb.arready <= 1'b0;
    tick();
    hs_r();
    judge("AXI-R08", "RVALID raised before the AR and taken after it");
    arm("AXI-R08");
    ar(10'd5, BASE, 8'd1);
    mon.reset_flush(1'b1);
    rd(10'd5, 1'b0);
    rd(10'd5, 1'b1);
    judge("AXI-R08", "two R beats after a reset for a read from before it", 2);

    arm("AXI-R09");
    ar(10'd5, BASE, 8'd0);
    rd(10'd5, 1'b0);
    judge("AXI-R09", "no RLAST on the last beat");
    arm("AXI-R09");
    ar(10'd5, BASE, 8'd1);
    rd(10'd5, 1'b1);
    judge("AXI-R09", "RLAST one beat early");
  endtask

  // One illegal AW, then the same AR.
  protected task bad_req(string rule, string what, bit [63:0] addr, bit [7:0] len,
                         bit [2:0] size = 3'd6, bit [1:0] burst = AOU_AXI_INCR,
                         bit lock = 1'b0);
    arm(rule);
    aw(10'd1, addr, len, size, burst, lock);
    judge(rule, {"AW: ", what});
    arm(rule);
    ar(10'd1, addr, len, size, burst, lock);
    judge(rule, {"AR: ", what});
  endtask

  // AXI-R10 to AXI-R15 and AXI-R19.
  protected task requests();
    bad_req("AXI-R10", "INCR burst across 4 KB", BASE + 64'hFC0, 8'd1);
    bad_req("AXI-R11", "WRAP burst of 3 beats", BASE, 8'd2, 3'd6, AOU_AXI_WRAP);
    bad_req("AXI-R11", "unaligned WRAP burst", BASE + 64'h1, 8'd1, 3'd6, AOU_AXI_WRAP);
    bad_req("AXI-R12", "reserved burst type", BASE, 8'd0, 3'd6, 2'b11);
    bad_req("AXI-R13", "128-byte beats on a 64-byte bus", BASE, 8'd0, 3'd7);
    bad_req("AXI-R14", "FIXED burst of 17 beats", BASE, 8'd16, 3'd2, AOU_AXI_FIXED);
    bad_req("AXI-R15", "exclusive access of 192 bytes", BASE, 8'd2, 3'd6, AOU_AXI_INCR, 1'b1);
    bad_req("AXI-R15", "exclusive access of 256 bytes", BASE, 8'd3, 3'd6, AOU_AXI_INCR, 1'b1);
    bad_req("AXI-R15", "unaligned exclusive access", BASE + 64'h40, 8'd1, 3'd6, AOU_AXI_INCR,
            1'b1);
    bad_req("AXI-R15", "exclusive access of 32 beats", BASE, 8'd31, 3'd0, AOU_AXI_INCR, 1'b1);
    cfg.incr_only = 1'b1;
    bad_req("AXI-R19", "WRAP on an INCR-only port", BASE, 8'd1, 3'd6, AOU_AXI_WRAP);
    bad_req("AXI-R19", "FIXED on an INCR-only port", BASE, 8'd1, 3'd6, AOU_AXI_FIXED);
    cfg.incr_only = 1'b0;
  endtask

  // One VALID high for one clock, `at` clocks into a reset of three: 0 is the first clock
  // that samples the pin low, 3 the first that samples it high again.
  protected task valid_in_reset(int c, string ch, int at);
    mon.sub_side = !(c inside {2, 4});
    arm("AXI-R20");
    for (int k = 0; k < 4; k++) begin
      vif.hw_resetn <= k == 3;
      set_valid(c, k == at);
      set_ready(c, k == at);
      tick();
    end
    judge("AXI-R20", $sformatf("%sVALID high %0d clocks into a reset", ch, at));
  endtask

  // AXI-R20.
  protected task hw_reset();
    string ch[5] = '{"AW", "W", "B", "AR", "R"};
    idle();
    for (int c = 0; c < 5; c++) begin
      for (int at = 0; at < 3; at++) valid_in_reset(c, ch[c], at);
      // After the reset a B or R answers nothing either (AXI-R07, AXI-R08).
      if (!(c inside {2, 4})) valid_in_reset(c, ch[c], 3);
    end
    // Legal: the bench's own VALIDs in a reset, and a request one clock after it.
    for (int s = 0; s < 2; s++) begin
      mon.sub_side = 1'(s);
      vif.hw_resetn <= 1'b0;
      for (int c = 0; c < 5; c++) set_valid(c, (c inside {2, 4}) == (s == 1));
      tick(2);
      quiet();
      vif.hw_resetn <= 1'b1;
      tick();
      transfer(1'b0, BASE, 8'd0);
      transfer(1'b1, BASE, 8'd0);
    end
    mon.sub_side = 1'b0;
  endtask

  // AXI-R18. A simulator with two states has no X to drive.
  protected task unknowns();
    logic          x = 1'bx;
    logic [1023:0] d = DATA;
    string         ch[5] = '{"AW", "W", "B", "AR", "R"};
    if (!$isunknown(x)) begin
      `uvm_info(get_type_name(), "two-state simulator: AXI-R18 not exercised", UVM_LOW)
      return;
    end
    for (int c = 0; c < 5; c++) begin
      arm("AXI-R18");
      set_valid(c, 1'bx);
      tick();
      judge("AXI-R18", {ch[c], "VALID is X"});
      arm("AXI-R18");
      set_ready(c, 1'bx);
      tick();
      judge("AXI-R18", {ch[c], "READY is X"});
    end
    arm("AXI-R18");
    put_aw(10'd1, BASE, 8'd0);
    vif.mgr_cb.awqos <= 'x;
    hs_aw();
    judge("AXI-R18", "AWQOS is X at the handshake");
    arm("AXI-R18");
    put_ar(10'd1, BASE, 8'd0);
    vif.mgr_cb.araddr <= 'x;
    hs_ar();
    judge("AXI-R18", "ARADDR is X at the handshake");
    d[63:32] = 'x;
    // Unknown data under a strobe that is low is legal; under one that is high not.
    aw(10'd1, BASE, 8'd1);
    w(1'b0, 128'h0F, d);
    arm("AXI-R18");
    w(1'b1, 128'h10, d);
    judge("AXI-R18", "WDATA is X on a strobed lane");
    arm("AXI-R18");
    put_w(DATA, ALL, 1'b1);
    vif.mgr_cb.wuser <= 'x;
    hs_w();
    judge("AXI-R18", "WUSER is X at the handshake");
    aw(10'd1, BASE, 8'd0);
    w(1'b1);
    arm("AXI-R18");
    put_b(10'd1);
    vif.sub_cb.bresp <= 'x;
    hs_b();
    judge("AXI-R18", "BRESP is X at the handshake");
    // Likewise read data outside the beat's lanes, or in an error beat.
    ar(10'd1, BASE, 8'd0, 3'd2);
    rd(10'd1, 1'b1, d);
    ar(10'd1, BASE, 8'd0);
    rd(10'd1, 1'b1, d, AOU_AXI_SLVERR);
    ar(10'd1, BASE + 64'h4, 8'd0, 3'd2);
    arm("AXI-R18");
    rd(10'd1, 1'b1, d);
    judge("AXI-R18", "RDATA is X on an active lane");
    ar(10'd1, BASE, 8'd0);
    arm("AXI-R18");
    put_r(10'd1, 1'b1);
    vif.sub_cb.ruser <= 'x;
    hs_r();
    judge("AXI-R18", "RUSER is X at the handshake");
    idle();
    tick(2);
  endtask
endclass
