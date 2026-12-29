// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Outstanding transactions (plan 8.1-8.15): batches of +dp_batch requests are
// issued before any completes, reads and writes mixed by +dp_wr_pct, with ID
// patterns +dp_ids=random|unique|same|high (out-of-order completion across
// IDs, in-order within one ID, IDs 0x3F0-0x3FF). The scoreboard matches every
// response to its request by ID and order. Both directions.
// +dp_mfull=<cycles> (plan 9.20): remote-originated only, the local
// subordinate answers every burst that many cycles late and the remote die
// keeps 64 requests of one kind in flight per RP, so the M-port pending-ID
// tables fill: the env's aou_t1_mo_chk holds the RP to M_RD_MO_CNT and
// M_WR_MO_CNT requests in service at the M port (FEAT-R22) and its cg_mo full
// bin records that the limit was reached; the DUT must back-pressure without an
// error or a lost transfer. A run in which no RP reaches the limit in a driven
// direction (reads with +dp_wr_pct=0, writes with 100, either between) is an
// error.
// +dp_fill_all=1: every RP must reach its limit in every driven direction, or the
// run fails: the M ports with +dp_mfull (requests in service), the merged S ports
// with +dp_sfull=2 (entries of the ID remap table in use). A DUT limit below the
// one it is built for fails here; FEAT-R22 and R41 catch one above it. For fills
// whose controls make every RP reach its limit on every seed of the default
// profile; the stress profile's stalls can end a fill early. The S-port managers
// then hold BREADY and RREADY until the port has accepted nothing for 1000 cycles
// instead of 100, which stalls drawn on the FDI or on W can last.
// +dp_sfull=1|2: local-originated only, the S-port managers may keep more
// requests than the port's outstanding limit (S_RD_MO_CNT, S_WR_MO_CNT) in
// flight: 8 more with 1, twice the limit with 2. They hold BREADY and RREADY
// low until they have, or until the port stops accepting, sometimes for over
// 1000 cycles (aou_axi_timing b_fill_hold, r_fill_hold), so each S port reaches
// its limit with its responses backed up; the DUT must neither lose nor reorder
// a response. AXI sets no limit, so where the DUT enforces one (the subordinate
// ID check, early write response; MAS 7.2.2, integration guide "Outstanding
// Transaction Limits") it holds the requests past it back, and elsewhere it
// takes them (up to 1023; MAS 3.10.5). On a multi-RP build with 2 the remote
// die has fewer RPs and the asymmetric RP mapping merges ports onto its lanes,
// so a merged port's ID remap table fills (more than S_*_MO_CNT distinct IDs,
// or requests of one ID, outstanding) and holds AW or AR until an entry frees
// (MAS 3.10.5, overview 2.2).
// Deep downsized reads: +dp_mfull with +remote_bytes=128 +dp_full_size=1 makes
// every remote read 1024 bits wide, so on a narrower RP all the requests the
// M port keeps in service pass the downsizer.
// +dp_err=1: one 4 KB page in eight of every RP's window answers SLVERR or
// DECERR, so with +dp_mfull the M port's error responses meet full split and
// downsize tables (the scoreboard expects them). The pages are in the local
// memory, which remote-originated traffic reaches; when the test's traffic is
// local-originated only (+dp_sfull without +dp_mfull), they are in the remote
// die's memory instead, so the S ports' error responses meet full ports (a bufferable write
// answered early gets OKAY and the error is reported by interrupt, MAS
// 3.7.3). The pages follow the window when the seed moves it
// (aou_t1_env_cfg::addr_far), so they are placed once the env has drawn the
// move (connect_phase).
class aou_dp_outstanding_test extends aou_dp_base_test;
  `uvm_component_utils(aou_dp_outstanding_test)

  int unsigned mfull;
  int unsigned sfull;
  int unsigned err;
  bit          fill_all;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void set_knobs();
    k.lens = '{0, 1, 3, 7};
    k.batch = 4;
    k.wr_pct = 50;
    k.max_id = 15;
    k.n = 64;
    void'($value$plusargs("dp_mfull=%d", mfull));
    void'($value$plusargs("dp_sfull=%d", sfull));
    void'($value$plusargs("dp_err=%d", err));
    void'($value$plusargs("dp_fill_all=%b", fill_all));
    if (sfull > 2) `uvm_fatal(get_type_name(), $sformatf("+dp_sfull=%0d: 1 or 2", sfull))
    if (sfull != 0) begin
      // 64 slots fill the 256 KB window: twice the largest limit any build has, 32.
      k.dir = AOU_T1_L2R;
      k.batch = 64;
      k.num_slots = 64;
      k.max_id = 63;
      k.n = 192;
    end
    if (mfull != 0) begin
      k.dir = AOU_T1_R2L;
      k.lens = '{0, 1, 3};
      // 64 slots fill the 256 KB window; run reads and writes apart
      // (+dp_wr_pct=0|100) so one kind has 64 in flight.
      k.batch = 64;
      k.num_slots = 64;
      k.max_id = 63;
      k.n = 192;
    end
  endfunction

  // The env's build_phase draws the far offset (aou_t1_env_cfg::finalize()),
  // after configure_test(); the error pages sit where the traffic goes, moved
  // as aou_base_test_seq moves its windows.
  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    if (err != 0) begin
      aou_t1_traffic_cfg p = aou_t1_traffic_cfg::named(k.profile);
      bit [63:0] base = p.base + (p.far_ok ? cfg.addr_far : 64'd0);
      aou_mem mem = (k.dir == AOU_T1_L2R) ? cfg.remote_cfg.mem : cfg.local_mem;
      for (int unsigned r = 0; r < cfg.n_rp; r++)
        for (bit [63:0] pg = 0; pg < p.span / 64'h1000; pg += 8) begin
          bit [63:0] lo = base + 64'(r) * p.rp_stride + pg * 64'h1000;
          bit [1:0]  resp = (pg % 16 == 0) ? AOU_AXI_SLVERR : AOU_AXI_DECERR;
          mem.add_error_region(lo, lo + 64'hFFF, resp);
        end
    end
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (fill_all) begin
      for (int unsigned r = 0; r < cfg.n_rp; r++)
        for (int d = 0; d < 2; d++) begin
          if (d == 0 ? k.wr_pct == 0 : k.wr_pct == 100) continue;
          if (mfull != 0 && !env.mo_chk.reached_limit(r, d))
            `uvm_error(get_type_name(), $sformatf(
                       "RP%0d M port did not reach its limit of %0d %s", r,
                       AOU_T1_M_MO_CNT[r][d], (d == 1) ? "reads" : "writes"))
          if (sfull != 0 && !env.rp_map.reached_limit(r, d == 1))
            `uvm_error(get_type_name(), $sformatf(
                       "RP%0d S port did not fill its ID remap table of %0d %s", r,
                       AOU_T1_S_MO_CNT[r][d], (d == 1) ? "reads" : "writes"))
        end
      return;
    end
    if (mfull == 0) return;
    for (int unsigned r = 0; r < cfg.n_rp; r++)
      if ((k.wr_pct < 100 && env.mo_chk.reached_limit(r, 1)) ||
          (k.wr_pct > 0 && env.mo_chk.reached_limit(r, 0))) return;
    `uvm_error(get_type_name(), $sformatf(
               "+dp_mfull=%0d: no M port reached its limit (+dp_wr_pct=%0d)", mfull, k.wr_pct))
  endfunction

  function void configure_test();
    if (sfull != 0) begin
      for (int unsigned r = 0; r < cfg.n_rp; r++) begin
        int unsigned wr = AOU_T1_S_MO_CNT[r][0];
        int unsigned rd = AOU_T1_S_MO_CNT[r][1];
        cfg.s_mgr_cfg[r].max_wr_outstanding = (sfull == 2) ? 2 * wr : wr + 8;
        cfg.s_mgr_cfg[r].max_rd_outstanding = (sfull == 2) ? 2 * rd : rd + 8;
        cfg.s_mgr_cfg[r].timing.b_fill_hold = 1'b1;
        cfg.s_mgr_cfg[r].timing.r_fill_hold = 1'b1;
        if (fill_all) cfg.s_mgr_cfg[r].timing.fill_hold_idle = 1000;
      end
      if (sfull == 2 && cfg.n_rp >= 2) begin
        cfg.remote_kind_pin = int'(AOU_T1_REMOTE_FEWER);
        cfg.rp_map_merge_fewer = 1'b1;
      end
    end
    if (mfull == 0) return;
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      cfg.m_sub_cfg[r].timing.b_lat.set_fixed(mfull);
      cfg.m_sub_cfg[r].timing.r_lat.set_fixed(mfull);
      cfg.r_mgr_cfg[r].max_rd_outstanding = 128;
      cfg.r_mgr_cfg[r].max_wr_outstanding = 128;
    end
  endfunction
endclass
