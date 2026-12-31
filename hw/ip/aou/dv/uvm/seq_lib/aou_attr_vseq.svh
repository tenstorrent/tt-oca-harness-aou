// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Exclusive accesses end to end (plan 4.25, 5.23), then the data-path traffic
// of aou_dp_vseq. With `excl` set, every RP runs, from the local S port and
// from the remote die at once, these rounds for each of 15 exclusive
// shapes that fits the requester's bus, up to the AXI4 maximum of 128 bytes and
// 16 beats (A7.2.4: 2^n bytes, aligned to the total size). Both subordinates (the
// remote model and the local memory) keep an exclusive monitor, so the DUT
// only has to carry AxLOCK and EXOKAY and keep the exclusive one burst, also
// where the requester's beat is wider than the subordinate's bus:
//   exclusive read A, exclusive write A (same ID)           -> EXOKAY, EXOKAY
//   exclusive read B, plain write into B, exclusive write B -> EXOKAY, OKAY
//   exclusive write C with no exclusive read                -> OKAY
// A round that lands on a page without an exclusive monitor (aou_mem
// no_excl_pct) gets OKAY throughout, and its exclusive writes land like
// normal ones (AXI4 A7.2.4).
// The remote die then sends each RP two 128-byte exclusive reads with an error
// on one local beat only, the last of a remote beat and then the first: where
// the RP is narrower than the remote die, that remote beat merges EXOKAY with
// SLVERR and must return SLVERR. It reads and pops the RP's R/B response error
// debug FIFO after them: aou_t1_dbg_fifo_chk expects these two errors and no
// entry from the exclusives that succeeded before (MAS 7.2.4).
// aou_t1_attr_chk checks that the requester gets the subordinate's answer
// (DP-R07), aou_t1_mshape_chk that the DUT neither splits nor aggregates an
// exclusive (FEAT-R02, FEAT-R04), and xfer_cov counts both outcomes; the
// scoreboard checks that only the EXOKAY writes, and the writes where there is
// no monitor, changed memory.
// With `user` set (aou_attr_test +attr_user=1), every RP first runs, from each
// side, the AXI USER rounds: with the USER pattern of the agents on both ends of
// the request (user_cfgs()) set to all ones,
// then a walking bit, then random, then USER held
// at 0, a one-beat write at the bus width (no split, one WriteData, one B), a
// 16-beat write and read at the bus width (split into MAX_AxBURSTLEN
// sub-bursts on the M port when the test lowered it, so the DUT merges
// several B into one WriteResp, and
// downsized when the DUT's port is narrower than the remote's, so several
// local R beats merge into one ReadData whose FLEX is the first beat's), eight
// 4-byte beats, and a one-beat read. Where the DUT's port is narrower, the
// remote die also reads one and four beats from the last local beat of a remote
// beat: the first ReadData is then made of a single R beat, whose RUSER it and
// the read's other ReadData carry. aou_t1_attr_chk compares the FLEX of
// every DUT message with the USER value (DP-R08) and the USER the DUT's ports
// present for the remote die's messages with their FLEX (DP-R12).
// The remote die then sends each RP trios of same-ID writes that follow each
// other without a gap and are raised to its bus width, so one write's WriteReq
// reaches into the next one's bytes (adjacent_writes()).
class aou_attr_vseq extends aou_dp_vseq;
  `uvm_object_utils(aou_attr_vseq)

  bit       excl;
  bit       user;
  bit [3:0] excl_cache = 4'b0010;   // Normal Non-cacheable Non-bufferable
  protected int unsigned n_short;   // USER rounds: reads whose first ReadData is one R beat

  // Windows no traffic profile uses (aou_t1_traffic_cfg bases).
  localparam bit [63:0] EXCL_BASE = 64'h0000_0020_0000_0000;
  localparam bit [63:0] USER_BASE = 64'h0000_0021_0000_0000;

  function new(string name = "aou_attr_vseq");
    super.new(name);
  endfunction

  task pre_body();
    super.pre_body();
    void'(uvm_config_db#(bit)::get(null, "*", "attr_excl", excl));
    void'(uvm_config_db#(bit)::get(null, "*", "attr_user", user));
    void'(uvm_config_db#(bit [3:0])::get(null, "*", "attr_excl_cache", excl_cache));
  endtask

  task scenario();
    if (user) rounds(1'b1);
    if (excl) rounds(1'b0);
    super.scenario();
  endtask

  // First address of RP or remote plane r's exclusive window: 32 KB each way.
  static function bit [63:0] excl_base(bit l2r, int unsigned r);
    return EXCL_BASE + 64'(r) * 64'h1_0000 + (l2r ? 64'h0 : 64'h8000);
  endfunction

  // The page of remote plane r's error reads, behind its exclusive rounds: one
  // with an exclusive monitor, so the beats without an error answer EXOKAY.
  static function bit [63:0] err_page(aou_t1_env_cfg c, int unsigned r);
    bit [63:0] a = excl_base(1'b0, r) + 64'h4000;
    for (int i = 0; i < 2 && !c.local_mem.excl_supported(a); i++) a += 64'h1000;
    return a;
  endfunction

  // Debug address of the DUT RP that remote plane r reaches: the window's last page.
  static function bit [63:0] dbg_addr(int unsigned r);
    return excl_base(1'b0, r) + 64'h7000;
  endfunction

  // SLVERR on one local beat of each error read: the last of the first remote
  // beat at err_page, the first at err_page + 0x100. Called by the test once
  // the env has drawn the remote die and DEST_RP and before the scoreboard
  // copies the memories.
  static function void add_regions(aou_t1_env_cfg c);
    for (int unsigned r = 0; r < c.n_rp; r++) begin
      int unsigned rb = c.remote_bytes_of(r);
      int unsigned x = int'(c.l3_cfg.dest_rp[r]);
      int unsigned pb = c.rp_bytes[x];
      int unsigned w = (pb < rb) ? pb : rb;
      bit [63:0] a = err_page(c, r);
      c.local_mem.add_error_region(a + 64'(rb - w), a + 64'(rb) - 64'd1, AOU_AXI_SLVERR);
      c.local_mem.add_error_region(a + 64'h100, a + 64'h100 + 64'(w) - 64'd1, AOU_AXI_SLVERR);
    end
  endfunction

  // Opens each RP's debug window to the remote plane that reaches it.
  task configure_dut();
    aou_core rm = p_sequencer.regs;
    super.configure_dut();
    if (!excl) return;
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      int unsigned x = int'(cfg.l3_cfg.dest_rp[r]);
      bit [63:0] a = dbg_addr(r);
      uvm_reg hi = rm.get_reg_by_name($sformatf("axi_error_info0_rp%0d", x));
      uvm_reg lo = rm.get_reg_by_name($sformatf("axi_error_info1_rp%0d", x));
      write_field(rm.aou_con0.get_field_by_name($sformatf("rp%0d_error_info_access_en", x)), 1);
      write_field(hi.get_field_by_name("debug_upper_addr"), uvm_reg_data_t'(a[63:32]));
      write_field(lo.get_field_by_name("debug_lower_addr"), uvm_reg_data_t'(a[31:7]));
      env.sb.add_unchecked(a, a + 64'h7F);   // not memory
    end
  endtask

  // Every RP, from the local S port and from the remote die at once.
  task rounds(bit is_user);
    int unsigned was = env.mshape.n_first[1];
    fork
      begin
        for (int unsigned r = 0; r < cfg.n_rp; r++) begin
          fork
            automatic int unsigned rr = r;
            begin
              if (k.dir != AOU_T1_R2L && l2r_reach(rr)) begin
                if (is_user) user_rounds(1'b1, rr);
                else excl_rounds(1'b1, rr);
              end
            end
            begin
              if (k.dir != AOU_T1_L2R && r2l_reach(rr)) begin
                if (is_user) user_rounds(1'b0, rr);
                else begin
                  excl_rounds(1'b0, rr);
                  excl_err_round(rr);
                end
              end
            end
          join_none
        end
        wait fork;
      end
    join
    if (is_user) check_short(env.mshape.n_first[1] - was);
  endtask

  // The DUT got each read of n_short, and a remote die set wider than an RP led
  // to some.
  function void check_short(int unsigned got);
    int  rb = 0;
    bit  wider = 1'b0;
    void'($value$plusargs("remote_bytes=%d", rb));
    for (int unsigned r = 0; r < cfg.n_rp; r++) begin
      int unsigned m = int'(cfg.l3_cfg.dest_rp[r]);
      if (r2l_reach(r) && rb > int'(cfg.rp_bytes[m])) wider = 1'b1;
    end
    if (k.dir == AOU_T1_L2R || (got == n_short && !(wider && n_short == 0))) return;
    `uvm_error(get_type_name(), $sformatf(
        "%0d reads whose first ReadData is one R beat reached a narrower RP, %0d meant to", got,
        n_short))
  endfunction

  // The agents whose USER crosses the link for requests from this side: the
  // manager that sends them (AxUSER, WUSER) and the subordinate that answers
  // (BUSER, RUSER). Local requests: the S-port manager of RP r and the remote
  // die's memory; every RP's rounds share that one, so they set the same
  // pattern at about the same time. Remote ones: the remote manager of plane r
  // and the M-port subordinate of the DUT RP that plane reaches.
  function void user_cfgs(bit l2r, int unsigned r, ref aou_axi_cfg q[$]);
    int unsigned m = (r < 4) ? int'(cfg.l3_cfg.dest_rp[r]) : r;
    if (l2r) q = '{cfg.s_mgr_cfg[r], cfg.remote_cfg};
    else q = '{cfg.r_mgr_cfg[r], cfg.m_sub_cfg[m]};
  endfunction

  task user_rounds(bit l2r, int unsigned r);
    aou_axi_sequencer sqr = l2r ? p_sequencer.s_mgr_sqr[r] : p_sequencer.r_mgr_sqr[r];
    aou_axi_cfg acs[$];
    int unsigned bus = l2r ? cfg.rp_bytes[r] : cfg.remote_bytes_of(r);   // the requester's
    int unsigned x = l2r ? r : int'(cfg.l3_cfg.dest_rp[r]);   // the DUT's RP
    int unsigned pb = cfg.rp_bytes[x];                        // and its bus
    bit [2:0] sz = 3'($clog2(bus));
    bit [9:0] idb = 10'(10'h140 + 16 * r);
    bit [63:0] base = USER_BASE + 64'(r) * 64'h1_0000 + (l2r ? 64'h0 : 64'h8000);
    aou_axi_user_pat_e pats[4] = '{AOU_AXI_USER_PAT_ONES, AOU_AXI_USER_PAT_WALK,
                                   AOU_AXI_USER_PAT_RANDOM, AOU_AXI_USER_PAT_ZERO};
    string who = $sformatf("RP%0d %s", r, l2r ? "local->remote" : "remote->local");
    user_cfgs(l2r, r, acs);
    // Three patterns, then USER held at 0 (a requester without USER): FLEX 0 in
    // every message kind.
    foreach (pats[i]) begin
      bit [63:0] a = base + 64'(i) * 64'h2000;
      foreach (acs[k]) acs[k].set_user(pats[i]);
      user_one(sqr, AOU_AXI_WR, idb, a, sz, 8'd0, i);
      user_one(sqr, AOU_AXI_WR, idb + 10'd1, a + 64'h400, sz, 8'd15, i);
      user_one(sqr, AOU_AXI_RD, idb + 10'd1, a + 64'h400, sz, 8'd15, i);
      user_one(sqr, AOU_AXI_WR, idb + 10'd2, a + 64'h800, 3'd2, 8'd7, i);
      user_one(sqr, AOU_AXI_RD, idb + 10'd2, a + 64'h800, 3'd2, 8'd7, i);
      user_one(sqr, AOU_AXI_RD, idb + 10'd3, a + 64'hC00, sz, 8'd0, i);
      if (!l2r && bus > pb) begin
        n_short += 2;
        user_one(sqr, AOU_AXI_RD, idb + 10'd3, a + 64'hD00 + 64'(bus - pb), sz, 8'd0, i);
        user_one(sqr, AOU_AXI_RD, idb + 10'd3, a + 64'hE00 + 64'(bus - pb), sz, 8'd3, i);
      end
    end
    foreach (acs[k]) acs[k].set_user(AOU_AXI_USER_PAT_RANDOM);
    if (!l2r) adjacent_writes(r, idb, base + 64'h1000);
    `uvm_info(get_type_name(), $sformatf("%s: USER rounds done on a %0d-byte bus", who, bus),
              UVM_LOW)
  endtask

  // Trios of writes from remote plane r with one ID, each 5 beats of 32 bytes
  // and the next at the first one's end, as WriteReqs of the remote die's bus
  // size (nothing to raise on a 32-byte bus). QoS, PROT and USER differ, so
  // aou_t1_attr_chk fails when it gives an M-port burst to the wrong write.
  task adjacent_writes(int unsigned r, bit [9:0] id, bit [63:0] base);
    aou_t1_remote_mgr_driver drv = env.rmgr.drv[r];
    aou_t1_rwreq_e           mode = drv.wreq_mode;
    drv.wreq_mode = AOU_RWREQ_UPSIZE;
    for (int i = 0; i < 16; i++) begin
      for (int j = 0; j < 3; j++) begin
        automatic int        n = 2 * i + j;
        automatic bit [63:0] a = base + 64'(i % 8) * 64'h200 + 64'(j) * 64'hA0;
        fork
          user_one(p_sequencer.r_mgr_sqr[r], AOU_AXI_WR, id, a, 3'd5, 8'd4, n);
        join_none
        uvm_wait_for_nba_region();   // this one is queued before the next: address order
      end
      wait fork;
    end
    drv.wreq_mode = mode;
  endtask

  task user_one(aou_axi_sequencer sqr, aou_axi_dir_e dir, bit [9:0] id, bit [63:0] a,
                bit [2:0] sz, bit [7:0] ln, int i);
    aou_attr_one_seq s = aou_attr_one_seq::type_id::create("user");
    s.dir = dir;
    s.id = id;
    s.addr = a;
    s.size = sz;
    s.len = ln;
    s.cache = 4'b0010;
    s.prot = 3'(i);
    s.qos = 4'(i);
    s.start(sqr);
  endtask

  task excl_rounds(bit l2r, int unsigned r);
    aou_axi_sequencer sqr = l2r ? p_sequencer.s_mgr_sqr[r] : p_sequencer.r_mgr_sqr[r];
    int unsigned bus = l2r ? cfg.rp_bytes[r] : cfg.remote_bytes_of(r);   // the requester's
    // (AxSIZE, AxLEN) pairs; those wider than the bus are skipped. The second
    // half are 128 bytes or 16 beats long, the AXI4 limits.
    int unsigned shapes[15][2] = '{'{0, 0}, '{2, 3}, '{3, 7}, '{4, 3}, '{5, 1}, '{6, 0},
                                   '{3, 0}, '{5, 0},
                                   '{7, 0}, '{6, 1}, '{5, 3}, '{4, 7}, '{3, 15}, '{2, 15},
                                   '{0, 15}};
    bit [9:0] idb = 10'(10'h100 + 16 * r);
    bit [63:0] base = excl_base(l2r, r);
    string who = $sformatf("RP%0d %s", r, l2r ? "local->remote" : "remote->local");
    int unsigned n = 0;
    // A local port that shares its lane with another under the seed's RP
    // mapping issues no exclusive access: its reads and writes may reach the
    // remote die under different IDs (MAS 3.10.5, overview 2.2). The env
    // config makes that decision once, as the port's lock_en.
    if (l2r && !cfg.s_mgr_cfg[r].lock_en) begin
      `uvm_info(get_type_name(), $sformatf("%s: no exclusive rounds, the port's lane is merged",
                                           who), UVM_LOW)
      return;
    end
    foreach (shapes[i]) begin
      bit [2:0] sz = 3'(shapes[i][0]);
      bit [7:0] ln = 8'(shapes[i][1]);
      bit [63:0] a = base + 64'(n) * 64'h400;
      if ((32'd1 << sz) > bus) continue;
      n++;
      excl_one(sqr, AOU_AXI_RD, idb, a, sz, ln, 1'b1, i);
      excl_one(sqr, AOU_AXI_WR, idb, a, sz, ln, 1'b1, i);
      excl_one(sqr, AOU_AXI_RD, idb + 10'd1, a + 64'h100, sz, ln, 1'b1, i);
      excl_one(sqr, AOU_AXI_WR, idb + 10'd2, a + 64'h100, 3'd0, 8'd0, 1'b0, i);
      excl_one(sqr, AOU_AXI_WR, idb + 10'd1, a + 64'h100, sz, ln, 1'b1, i);
      excl_one(sqr, AOU_AXI_WR, idb + 10'd3, a + 64'h200, sz, ln, 1'b1, i);
    end
    `uvm_info(get_type_name(), $sformatf("%s: %0d exclusive shapes on a %0d-byte bus", who, n,
                                         bus), UVM_LOW)
  endtask

  // The error reads of remote plane r (the header), then its RP's debug FIFO:
  // a read and a pop for each of the two entries.
  task excl_err_round(int unsigned r);
    aou_axi_sequencer sqr = p_sequencer.r_mgr_sqr[r];
    int unsigned rb = cfg.remote_bytes_of(r);
    bit [2:0] sz = 3'($clog2(rb));
    bit [9:0] idb = 10'(10'h108 + 16 * r);
    bit [63:0] a = err_page(cfg, r);
    for (int i = 0; i < 2; i++)
      excl_one(sqr, AOU_AXI_RD, idb + 10'(i), a + 64'(i) * 64'h100, sz, 8'(128 / rb - 1), 1'b1, i);
    for (int i = 0; i < 2; i++) begin
      env.dbg_chk.expect_access(int'(cfg.l3_cfg.dest_rp[r]));
      excl_one(sqr, AOU_AXI_RD, idb + 10'd2, dbg_addr(r), sz, 8'd0, 1'b0, i);
      env.dbg_chk.expect_access(int'(cfg.l3_cfg.dest_rp[r]));
      excl_one(sqr, AOU_AXI_WR, idb + 10'd3, dbg_addr(r), sz, 8'd0, 1'b0, i);
    end
  endtask

  task excl_one(aou_axi_sequencer sqr, aou_axi_dir_e dir, bit [9:0] id,
                bit [63:0] a, bit [2:0] sz, bit [7:0] ln, bit lock, int i);
    aou_attr_one_seq s = aou_attr_one_seq::type_id::create("excl");
    s.dir = dir;
    s.id = id;
    s.addr = a;
    s.size = sz;
    s.len = ln;
    s.lock = lock;
    s.cache = excl_cache;
    s.prot = 3'(i);
    s.qos = 4'(i);
    s.start(sqr);
  endtask
endclass
