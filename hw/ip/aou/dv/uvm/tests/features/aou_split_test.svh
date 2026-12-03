// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Splitter (plan 15.1-15.10, 15.12, 15.16, 15.17, 20.9; old F2). +split_aw/+split_ar
// take a value (AxLEN), "sweep" (a random legal 2^n-1), "illegal" (a random
// value that is not 2^n-1, stored as 0xF) or "per_rp" (a different random
// legal value on each RP, 15.16, half of them 16 beats or less and half 32 or
// more, so each RP sees both short and long limits). Remote-originated bursts of
// +dp_len lengths, 32 bytes per beat up to the bus width (+dp_full_size=1 for
// the bus width only); the env's aou_t1_mshape_chk checks the M-port bursts
// against each RP's limit, counting the beats after the downsizer on RPs narrower than 512 bits
// (15.17), and the scoreboard the reassembled data, RLAST and merged BRESP at
// the remote side.
class aou_split_test extends aou_dp_base_test;
  `uvm_component_utils(aou_split_test)

  int           aw[4] = '{15, 15, 15, 15};
  int           ar[4] = '{15, 15, 15, 15};

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_split_vseq";
  endfunction

  static function int pick(string s);
    int legal[9] = '{0, 1, 3, 7, 15, 31, 63, 127, 255};
    int v;
    case (s)
      "sweep": return legal[$urandom_range(8)];
      "illegal": begin
        do v = $urandom_range(254, 2); while (aou_reg_burstlen_cb::is_legal(uvm_reg_data_t'(v)));
        return v;
      end
      default: return s.atoi();
    endcase
  endfunction

  // per_rp: legal values, all different, two up to 16 beats and two of 32 or
  // more, in random RP order.
  static function void pick_rps(string s, ref int v[4]);
    if (s == "per_rp") begin
      int short_l[$] = '{0, 1, 3, 7, 15};
      int long_l[$] = '{31, 63, 127, 255};
      int pick4[$];
      short_l.shuffle();
      long_l.shuffle();
      pick4 = '{short_l[0], short_l[1], long_l[0], long_l[1]};
      pick4.shuffle();
      foreach (v[r]) v[r] = pick4[r];
    end else begin
      int x = pick(s);
      foreach (v[r]) v[r] = x;
    end
  endfunction

  function void set_knobs();
    string s;
    if ($value$plusargs("split_aw=%s", s)) pick_rps(s, aw);
    if ($value$plusargs("split_ar=%s", s)) pick_rps(s, ar);
    k.feat = aou_t1_feature_cfg::type_id::create("feat");
    for (int unsigned r = 0; r < AOU_T1_RP_COUNT; r++) begin
      k.feat.split_aw[r] = aw[r];
      k.feat.split_ar[r] = ar[r];
    end
    k.dir = AOU_T1_R2L;
    k.lens = '{15, 31, 63};
    k.align = aou_dp_knobs::DP_ALIGN_ALIGNED;
    k.loopback = 1'b1;
    k.batch = 4;
    k.wr_pct = 100;
    k.n = 32;
  endfunction

  // Each RP's remote side matches its local width unless +remote_bytes says
  // otherwise, so the splitter sees the remote die's bursts as they are. The
  // sequence never has more than a batch outstanding; telling the remote
  // managers so lets the bench's burst-length cap (aou_t1_env_cfg::cap_m_lens())
  // keep long bursts on a short split.
  function void configure_test();
    string rb;
    if (k.batch != 0)
      foreach (cfg.r_mgr_cfg[r]) begin
        aou_axi_cfg c = cfg.r_mgr_cfg[r];
        if (c.max_wr_outstanding > k.batch) c.max_wr_outstanding = k.batch;
        if (c.max_rd_outstanding > k.batch) c.max_rd_outstanding = k.batch;
      end
    if ($value$plusargs("remote_bytes=%s", rb)) return;
    foreach (cfg.rp_remote_bytes[r]) cfg.rp_remote_bytes[r] = cfg.rp_bytes[r];
    cfg.remote_width_draw = 1'b0;
  endfunction
endclass
