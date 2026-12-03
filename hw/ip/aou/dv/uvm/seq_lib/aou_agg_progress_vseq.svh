// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Write-data progress through the aggregator (tenstorrent/tt-oca-harness-aou#154),
// on every RP at least 64 bytes wide, with the aggregator on and the reset
// split of 16 beats. Random timing does not line these up, so the sequence
// arranges them; aou_t1_wprog_chk (T1-C46) judges both, as in every test.
// 1. An earlier write drains while a later aggregated write's data is delayed:
//    a three-beat write the aggregator passes through (not modifiable), its W
//    held at the M port by WREADY low after a warm-up write (more beats than
//    the path behind the aggregator holds), then a narrow
//    16-beat aggregated write whose WriteData the remote die sends one beat
//    every gap cycles. Once WREADY returns, the first write's W must drain,
//    whatever the second is still waiting for.
// 2. Merged beats drain as they are assembled: the same aggregated write on
//    its own, the M port ready.
// Each write is read back through the scoreboard by the remote die. The
// sequence takes over the RP's timing from the stimulus phases for the
// scenario (own_rp(), so a phase change cannot swap the M subordinate's timing
// object under it) and hands it back after; the M subordinate is left with
// zero delays. The remote manager's WriteData gap and WriteReq mode are set
// for the scenario and restored after it.
class aou_agg_progress_vseq extends aou_dp_vseq;
  `uvm_object_utils(aou_agg_progress_vseq)

  int unsigned gap = 400;        // cycles between the delayed write's WriteData (+agg_gap)
  int unsigned w_hold = 400;     // cycles the M port holds WREADY low after a W beat
  bit [63:0]   base = 64'h0000_0002_4000_0000;

  function new(string name = "aou_agg_progress_vseq");
    super.new(name);
  endfunction

  // One write (or its read-back) by the remote die on remote RP p, waited for.
  task one(int unsigned p, aou_axi_dir_e dir, bit [9:0] id, bit [63:0] addr,
           bit [2:0] size, bit [7:0] len, bit [3:0] cache);
    aou_attr_one_seq s = aou_attr_one_seq::type_id::create("one");
    s.dir = dir;
    s.id = id;
    s.addr = addr;
    s.size = size;
    s.len = len;
    s.cache = cache;
    s.start(p_sequencer.r_mgr_sqr[p]);
  endtask

  task scenario();
    void'($value$plusargs("agg_gap=%d", gap));
    for (int unsigned x = 0; x < cfg.n_rp; x++) begin
      int p = cfg.remote_rp_to(x);
      if (p < 0 || cfg.rp_bytes[x] < 64) continue;
      run_rp(x, p);
    end
  endtask

  task run_rp(int unsigned x, int unsigned p);
    aou_t1_remote_mgr_driver drv = env.rmgr.drv[p];
    aou_axi_timing           tm;
    aou_t1_rwreq_e           mode = drv.wreq_mode;
    int unsigned             rb = cfg.remote_bytes_of(p);
    bit [2:0]                pass_sz = 3'($clog2((rb < cfg.rp_bytes[x]) ? rb : cfg.rp_bytes[x]));
    bit [63:0]               a = base + 64'(x) * 64'h10_0000;
    `uvm_info(get_type_name(), $sformatf(
        "RP%0d (from remote RP%0d, %0d bytes): aggregated write delayed %0d cycles a beat",
        x, p, rb, gap), UVM_LOW)
    env.stim.own_rp(x);
    tm = cfg.m_sub_cfg[x].timing;
    drv.wreq_mode = AOU_RWREQ_AWSIZE;
    tm.apply(AOU_AXI_TIMING_ZERO);

    // 1. A warm-up write's W beat makes WREADY drop for w_hold cycles; in that
    //    window the passed-through write's AW is taken and its W waits, and the
    //    aggregated write's AW queues behind it.
    tm.w_ready.set_fixed(w_hold);
    one(p, AOU_AXI_WR, 10'h21, a, pass_sz, 8'd0, 4'd0);
    fork
      one(p, AOU_AXI_WR, 10'h22, a + 64'h1000, pass_sz, 8'd2, 4'd0);
      begin
        wait_cycles(20);
        drv.wdata_gap = gap;
        one(p, AOU_AXI_WR, 10'h23, a + 64'h2000, 3'd5, 8'd15, 4'b0011);
      end
    join
    drv.wdata_gap = 0;
    tm.apply(AOU_AXI_TIMING_ZERO);

    // 2. The aggregated write alone, the M port always ready.
    drv.wdata_gap = gap;
    one(p, AOU_AXI_WR, 10'h24, a + 64'h3000, 3'd5, 8'd15, 4'b0011);
    drv.wdata_gap = 0;

    one(p, AOU_AXI_RD, 10'h22, a + 64'h1000, pass_sz, 8'd2, 4'd0);
    one(p, AOU_AXI_RD, 10'h23, a + 64'h2000, 3'd5, 8'd15, 4'b0011);
    one(p, AOU_AXI_RD, 10'h24, a + 64'h3000, 3'd5, 8'd15, 4'b0011);
    drv.wreq_mode = mode;
    env.stim.release_rp(x);
  endtask
endclass
