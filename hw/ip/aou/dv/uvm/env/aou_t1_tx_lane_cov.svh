// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Coverage of the messages the DUT's TX core takes into its flit buffer per cycle
// (MAS 3.2), from aou_tx_lane_if, a white-box tap. On the bench's builds with a 128-byte FDI
// and several RPs the TX core takes WriteData and ReadData of up to three RPs, and
// two WriteReq, ReadReq and WriteResp, in one cycle; on a 256-byte FDI with
// several RPs, WriteData and ReadData of up to four. The FDI shows which
// messages share a half-flit (l3.cg_half_rps) but not whether they entered
// together or queued up behind a busy link, so these groups read the cycle
// itself. How many messages the DUT takes per cycle is its design choice
// within AoU v0.8 4.3: this component records it and checks nothing. It also
// records when a wider WriteData goes ahead of an older open 256-bit burst
// (MAS 3.2, a 64-byte or narrower FDI under Round-Robin), which the FDI cannot show
// either: there the same order appears whenever the older burst has no beat. The
// order of requests under QoS is judged on the FDI by aou_qos_order_chk, data
// by the scoreboard.
class aou_t1_tx_lane_cov extends uvm_component;
  `uvm_component_utils(aou_t1_tx_lane_cov)

  virtual aou_tx_lane_if vif;
  virtual aou_rst_if     rst_vif;

  // Sampled values.
  int unsigned s_n[AOU_CC_NUM];
  int unsigned s_multi, s_r1024, s_dir, s_mode, s_wait, s_pass;
  bit          s_second;

  // For the log: cycles with two or more messages of each class, and second
  // requests under a QoS scheme.
  int unsigned n_multi[AOU_CC_NUM];
  int unsigned n_qos_second;
  // Wider WriteData taken ahead of an older open 256-bit burst: of an open
  // burst, of a new write, and under a QoS scheme.
  int unsigned n_w_pass[4];

  covergroup cg_tx_lane;
    cp_wreq: coverpoint s_n[AOU_CC_WREQ] {
      `AOU_T1_LANE_FC_SMALL(AOU_FC_CG)
    }
    cp_rreq: coverpoint s_n[AOU_CC_RREQ] {
      `AOU_T1_LANE_FC_SMALL(AOU_FC_CG)
    }
    cp_wdata: coverpoint s_n[AOU_CC_WDATA] {
      `AOU_T1_LANE_FC_DATA(AOU_FC_CG)
    }
    cp_rdata: coverpoint s_n[AOU_CC_RDATA] {
      `AOU_T1_LANE_FC_DATA(AOU_FC_CG)
    }
    cp_wresp: coverpoint s_n[AOU_CC_WRESP] {
      `AOU_T1_LANE_FC_SMALL(AOU_FC_CG)
    }
    cp_rdata_1024: coverpoint s_r1024 {
      `AOU_T1_LANE_FC_R1024(AOU_FC_CG)
    }
    cp_multi: coverpoint s_multi {
      `AOU_T1_LANE_FC_MULTI(AOU_FC_CG)
    }
    // Four WriteData with four ReadData in one cycle is a target, and a rare
    // one: only a build with four slots of each has it, and all eight must fit
    // the flit buffer together (62 granules or more of WriteData and 32 or
    // more of ReadData), so it is hit only from a nearly empty buffer.
    x_wdata_rdata: cross cp_wdata, cp_rdata;
  endgroup

  covergroup cg_tx_lane_qos;
    cp_dir: coverpoint s_dir {
      `AOU_T1_LANE_FC_DIR(AOU_FC_CG)
    }
    cp_mode: coverpoint s_mode {
      `AOU_T1_LANE_FC_MODE(AOU_FC_CG)
    }
    cp_lane: coverpoint s_second {
      `AOU_T1_LANE_FC_SECOND(AOU_FC_CG)
    }
    cp_wait: coverpoint s_wait {
      `AOU_T1_LANE_FC_WAIT(AOU_FC_CG)
    }
    x_qos: cross cp_dir, cp_mode, cp_lane, cp_wait;
  endgroup

  covergroup cg_tx_w_pass;
    cp_pass: coverpoint s_pass {
      `AOU_T1_LANE_FC_W_PASS(AOU_FC_CG)
    }
  endgroup

  aou_fc_group fc_tx_lane;
  aou_fc_group fc_tx_w_pass;
  aou_fc_group fc_tx_lane_qos;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_tx_lane = new();
    cg_tx_lane_qos = new();
    cg_tx_w_pass = new();
    fc_declare();
  endfunction

  local function void fc_declare();
    aou_fc_db db = aou_fc_db::get();
    aou_fc_point p;
    bit fresh;
    fc_tx_lane = db.group("env.cg_tx_lane", fresh);
    if (fresh) begin
      p = fc_tx_lane.cp("cp_wreq"); `AOU_T1_LANE_FC_SMALL(AOU_FC_REG)
      p = fc_tx_lane.cp("cp_rreq"); `AOU_T1_LANE_FC_SMALL(AOU_FC_REG)
      p = fc_tx_lane.cp("cp_wdata"); `AOU_T1_LANE_FC_DATA(AOU_FC_REG)
      p = fc_tx_lane.cp("cp_rdata"); `AOU_T1_LANE_FC_DATA(AOU_FC_REG)
      p = fc_tx_lane.cp("cp_wresp"); `AOU_T1_LANE_FC_SMALL(AOU_FC_REG)
      p = fc_tx_lane.cp("cp_rdata_1024"); `AOU_T1_LANE_FC_R1024(AOU_FC_REG)
      p = fc_tx_lane.cp("cp_multi"); `AOU_T1_LANE_FC_MULTI(AOU_FC_REG)
      // WriteData against ReadData messages of one cycle: on a 128-byte FDI
      // both classes share the flit buffer room of the cycle; on a 256-byte FDI each
      // has its own check and they enter together only when both fit.
      p = fc_tx_lane.add_cross("x_wdata_rdata", "cp_wdata cp_rdata");
    end
    fc_tx_lane_qos = db.group("env.cg_tx_lane_qos", fresh);
    if (fresh) begin
      p = fc_tx_lane_qos.cp("cp_dir"); `AOU_T1_LANE_FC_DIR(AOU_FC_REG)
      p = fc_tx_lane_qos.cp("cp_mode"); `AOU_T1_LANE_FC_MODE(AOU_FC_REG)
      p = fc_tx_lane_qos.cp("cp_lane"); `AOU_T1_LANE_FC_SECOND(AOU_FC_REG)
      p = fc_tx_lane_qos.cp("cp_wait"); `AOU_T1_LANE_FC_WAIT(AOU_FC_REG)
      p = fc_tx_lane_qos.add_cross("x_qos", "cp_dir cp_mode cp_lane cp_wait");
      `AOU_T1_LANE_FC_X_QOS(AOU_FC_REG)
    end
    fc_tx_w_pass = db.group("env.cg_tx_w_pass", fresh);
    if (fresh) begin
      p = fc_tx_w_pass.cp("cp_pass"); `AOU_T1_LANE_FC_W_PASS(AOU_FC_REG)
    end
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (vif == null && !uvm_config_db #(virtual aou_tx_lane_if)::get(this, "", "tx_lane", vif))
      `uvm_fatal(get_type_name(), "no aou_tx_lane_if under config_db key tx_lane")
    if (rst_vif == null && !uvm_config_db #(virtual aou_rst_if)::get(this, "", "rst", rst_vif))
      `uvm_fatal(get_type_name(), "no aou_rst_if under config_db key rst")
  endfunction

  // The messages of each class entering the flit buffer this cycle.
  protected function void sample_entry();
    s_multi = 0;
    for (int unsigned c = 0; c < AOU_CC_NUM; c++) begin
      s_n[c] = vif.mon_cb.take[c] ? 1 + int'(vif.mon_cb.extra[c]) : 0;
      if (s_n[c] > 1) begin
        s_multi++;
        n_multi[c]++;
      end
    end
    s_r1024 = vif.mon_cb.take[AOU_CC_RDATA] ? int'(vif.mon_cb.rdata_1024) : 0;
    cg_tx_lane.sample();
    fc_tx_lane.sample(int'(s_n[AOU_CC_WREQ]), int'(s_n[AOU_CC_RREQ]), int'(s_n[AOU_CC_WDATA]),
                      int'(s_n[AOU_CC_RDATA]), int'(s_n[AOU_CC_WRESP]), int'(s_r1024),
                      int'(s_multi));
  endfunction

  // A granted request of direction d (0 write, 1 read), with what else waits.
  protected function void sample_req(int unsigned d);
    bit [3:0]    granted = vif.mon_cb.req_granted[d];
    bit [3:0]    others = vif.mon_cb.req[d] & ~granted;
    bit [1:0]    arb = vif.mon_cb.arb_mode;
    bit [1:0]    level = '0;
    int unsigned n_same = 0;
    int unsigned n_lower = 0;
    s_dir = d;
    s_mode = (arb == 2'd1) ? 1 : ((arb == 2'd2) ? 2 : 0);
    s_second = vif.mon_cb.req_second[d] != 0;
    for (int unsigned r = 0; r < 4; r++) if (granted[r]) level = vif.mon_cb.req_qos[d][r];
    for (int unsigned r = 0; r < 4; r++) begin
      if (!others[r]) continue;
      if (s_mode != 0 && vif.mon_cb.req_qos[d][r] < level) n_lower++;
      else n_same++;
    end
    s_wait = (n_same != 0) ? ((n_lower != 0) ? 3 : 1) : ((n_lower != 0) ? 2 : 0);
    if (s_mode != 0 && s_second) n_qos_second++;
    cg_tx_lane_qos.sample();
    fc_tx_lane_qos.sample(int'(s_dir), int'(s_mode), int'(s_second), int'(s_wait));
  endfunction

  // A wider WriteData taken ahead of an older open 256-bit burst (kind 1 of
  // an open burst, 2 of a new write).
  protected function void sample_w_pass(bit [1:0] kind);
    bit [1:0] arb = vif.mon_cb.arb_mode;
    s_pass = (arb inside {2'd1, 2'd2}) ? 3 : int'(kind);
    n_w_pass[s_pass]++;
    cg_tx_w_pass.sample();
    fc_tx_w_pass.sample(int'(s_pass));
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(rst_vif.mon_cb);
      if (rst_vif.mon_cb.rst_n !== 1'b1 || rst_vif.mon_cb.core_rst_n !== 1'b1) continue;
      if (vif.mon_cb.take !== 5'b0) sample_entry();
      for (int unsigned d = 0; d < 2; d++) if (vif.mon_cb.req_take[d] === 1'b1) sample_req(d);
      if (vif.mon_cb.w_pass === 2'd1 || vif.mon_cb.w_pass === 2'd2)
        sample_w_pass(vif.mon_cb.w_pass);
    end
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info(get_type_name(), $sformatf(
              {"TX flit buffer entry cycles with two or more messages of a class: WriteReq %0d, ",
               "ReadReq %0d, WriteData %0d, ReadData %0d, WriteResp %0d; second requests under a ",
               "QoS scheme ",
               "%0d; wider WriteData taken ahead of an older open 256-bit burst: %0d of an open ",
               "burst, %0d of a new write, %0d under a QoS scheme"},
              n_multi[AOU_CC_WREQ], n_multi[AOU_CC_RREQ], n_multi[AOU_CC_WDATA],
              n_multi[AOU_CC_RDATA], n_multi[AOU_CC_WRESP], n_qos_second, n_w_pass[1],
              n_w_pass[2], n_w_pass[3]), UVM_LOW)
  endfunction
endclass
