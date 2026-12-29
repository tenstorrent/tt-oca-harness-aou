// SPDX-License-Identifier: Apache-2.0
// Copyright (c) Tenstorrent USA Inc
//*************************************************************************
//
// Per-bin hit tracking that mirrors the covergroups. Included inside the
// coverage module scope (uses the module's params and registered payload).
//
//   A per-covergroup percentage cannot be unioned across runs, so an explicit
//   per-bin hit-count is kept to make the per-run text file union-mergeable.
//
//   Bin boundaries here must stay in sync with the covergroup bins in
//   aou_axi4_coverage_mod.sv.
//   Bin key format: "<cg>|<cp>|<bin>" ; cross key bin is "A_X_B".
//
//*************************************************************************

  // Hit-count database for this interface instance (key -> count).
  int unsigned cov_hit[string];

  // ---- bin-name lists (denominator enumeration) ----
  localparam string LEN_BINS[9]   = '{"beat_1","beat_2","beat_4","beat_8","beat_16",
                                       "beat_32","beat_64","beat_128","beat_256"};
  localparam string ALIGN_BINS[3] = '{"bus_aligned","size_aligned","unaligned"};
  localparam string ID_BINS[5]    = '{"id_zero","id_low","id_mid","id_high","id_max"};
  localparam string RESP_BINS[4]  = '{"okay","exokay","slverr","decerr"};
  localparam string LAST_BINS[2]  = '{"not_last","last"};
  localparam string LOCK_BINS[2]  = '{"normal","exclusive"};
  // alternating (every strobe byte 0x55, or every one 0xAA) also counts as partial.
  localparam string WPAT_BINS[4]  = '{"none_set","partial","all_set","alternating"};
  localparam string LEAD_BINS[3]  = '{"aligned_b0","masked_low","masked_high"};
  // The small depths 2, 3 and 4 each have a bin, so a run shows those exact
  // depths; a count moves by one per handshake, so a run reaching depth N
  // passes every depth below it.
  localparam string OS_BINS[8]    = '{"os_1","os_2","os_3","os_4","os_5_15","os_mid","os_hi",
                                       "os_max"};
  localparam string STALL_BINS[6] = '{"ready_first","cyc_1","cyc_2_10","cyc_11_100","cyc_101_1k","cyc_gt_1k"};
  localparam string ADDR_BINS[2]  = '{"low","high"};
  localparam string ATMAX_BINS[2] = '{"below_max","at_max"};
  // Stall-length coverpoints of cg_bp, indexed by channel (CH_AW .. CH_B).
  localparam string STALL_CPS[N_CH] = '{"cp_aw_stall_len","cp_w_stall_len","cp_ar_stall_len",
                                        "cp_r_stall_len","cp_b_stall_len"};
  localparam string B4K_BINS[2]   = '{"within_page","ends_at_4k"};

  // ---- test-plan items each bin is evidence for ----
  // "<cg> <cp> <bins> <IDs>": the bins of <cg>|<cp> matching <bins> serve the plan
  // items <IDs> (docs/test_plan_items.yaml, written as text). <bins> is an
  // aou_fc_point::mark pattern over the names fc_report.py gives them (a cross
  // bin "A,B"); <cp> "*" is every point of <cg>. Every port has the same items,
  // except where fc_plan_fits() leaves one out. check-config checks every ID.
  localparam int N_PLAN = 76;
  localparam string FC_PLAN[N_PLAN] = '{
    "cg_aw cp_aw_size * 4.1",
    "cg_aw cp_aw_len beat_1 11.13",
    "cg_aw cp_aw_len beat_2|beat_4|beat_8|beat_16|beat_32|beat_64|beat_128|beat_256 4.9",
    "cg_aw cx_size_x_len *,beat_1 4.1",
    "cg_aw cx_size_x_len *,beat_2|beat_4|beat_8|beat_16|beat_32|beat_64|beat_128|beat_256 4.9",
    "cg_aw cp_aw_cache * 4.26",
    "cg_aw cp_aw_prot * 4.27",
    "cg_aw cp_aw_qos * 4.28",
    "cg_aw cp_aw_lock exclusive 4.25",
    "cg_aw cp_aw_id * 8.15",
    "cg_aw cp_aw_addr_align bus_aligned|size_aligned 7.10",
    "cg_aw cp_aw_addr_align unaligned 7.11",
    "cg_aw cx_size_x_align *,bus_aligned|size_aligned 7.10",
    "cg_aw cx_size_x_align *,unaligned 7.11",
    "cg_aw cp_aw_4k_boundary ends_at_4k 7.12",
    "cg_ar cp_ar_size * 5.1",
    "cg_ar cp_ar_len beat_1 11.13 5.18",
    "cg_ar cp_ar_len beat_2|beat_4|beat_8|beat_16|beat_32|beat_64|beat_128|beat_256 5.9",
    "cg_ar cx_size_x_len *,beat_1 5.1",
    "cg_ar cx_size_x_len *,beat_2|beat_4|beat_8|beat_16|beat_32|beat_64|beat_128|beat_256 5.9",
    "cg_ar cp_ar_cache * 5.24",
    "cg_ar cp_ar_prot * 5.25",
    "cg_ar cp_ar_qos * 5.26",
    "cg_ar cp_ar_lock exclusive 5.23",
    "cg_ar cp_ar_id * 8.15",
    "cg_ar cp_ar_addr_align bus_aligned|size_aligned 7.10",
    "cg_ar cp_ar_addr_align unaligned 7.11",
    "cg_ar cx_size_x_align *,bus_aligned|size_aligned 7.10",
    "cg_ar cx_size_x_align *,unaligned 7.11",
    "cg_ar cp_ar_4k_boundary ends_at_4k 7.12",
    "cg_w cp_w_strb_pattern all_set 4.18",
    "cg_w cp_w_strb_pattern none_set 4.19",
    "cg_w cp_w_strb_pattern partial 4.20",
    "cg_w cp_w_strb_pattern alternating 4.21",
    "cg_r cp_r_resp okay 5.20",
    "cg_r cp_r_resp slverr 5.21",
    "cg_r cp_r_resp decerr 5.22",
    "cg_r cp_r_last * 5.19",
    "cg_b cp_b_resp okay 4.22",
    "cg_b cp_b_resp slverr 4.23",
    "cg_b cp_b_resp decerr 4.24",
    "cg_r cp_r_resp exokay 5.23",
    "cg_b cp_b_resp exokay 4.25",
    "cg_os * os_1|os_2|os_3|os_4|os_5_15|os_mid 8.1",
    // Limit evidence: only where MAX_OUTSTANDING_* are the port's limits.
    "cg_os * os_hi|os_max 8.1",
    "cg_bp * cyc_* 10.15",
    // Limit evidence too, dropped whole where the top bins are, so below_max
    // then serves no 10.15 either (the stall lengths above still do).
    "cg_bp * below_max|at_max 10.15",
    // Merged items, each beside the item it is merged into, for its own case:
    // a single beat of each size, each burst length, and the outstanding
    // depths 2 and 4 of 8.1's family. Its credit limits (8.3, 8.6) are not
    // these ports' limit: l3.cg_credit shows them.
    "cg_aw cx_size_x_len bytes_1,beat_1 4.1 4.2",
    "cg_ar cx_size_x_len bytes_1,beat_1 5.1 5.2",
    "cg_aw cx_size_x_len bytes_2,beat_1 4.1 4.3",
    "cg_ar cx_size_x_len bytes_2,beat_1 5.1 5.3",
    "cg_aw cx_size_x_len bytes_3,beat_1 4.1 4.4",
    "cg_ar cx_size_x_len bytes_3,beat_1 5.1 5.4",
    "cg_aw cx_size_x_len bytes_4,beat_1 4.1 4.5",
    "cg_ar cx_size_x_len bytes_4,beat_1 5.1 5.5",
    "cg_aw cx_size_x_len bytes_5,beat_1 4.1 4.6",
    "cg_ar cx_size_x_len bytes_5,beat_1 5.1 5.6",
    "cg_aw cx_size_x_len bytes_6,beat_1 4.1 4.7",
    "cg_ar cx_size_x_len bytes_6,beat_1 5.1 5.7",
    "cg_aw cx_size_x_len bytes_7,beat_1 4.1 4.8",
    "cg_ar cx_size_x_len bytes_7,beat_1 5.1 5.8",
    "cg_aw cp_aw_len beat_4 4.9 4.10",
    "cg_ar cp_ar_len beat_4 5.9 5.10",
    "cg_aw cp_aw_len beat_8 4.9 4.11",
    "cg_ar cp_ar_len beat_8 5.9 5.11",
    "cg_aw cp_aw_len beat_16 4.9 4.12",
    "cg_ar cp_ar_len beat_16 5.9 5.12",
    "cg_aw cp_aw_len beat_32 4.9 4.13",
    "cg_ar cp_ar_len beat_32 5.9 5.13",
    "cg_aw cp_aw_len beat_64 4.9 4.14",
    "cg_ar cp_ar_len beat_64 5.9 5.14",
    "cg_aw cp_aw_len beat_256 4.9 4.15",
    "cg_ar cp_ar_len beat_256 5.9 5.15",
    "cg_os cp_wr_outstanding os_4 8.1 8.2",
    "cg_os cp_rd_outstanding os_2 8.1 8.4",
    "cg_os cp_rd_outstanding os_4 8.1 8.5"
  };

  // ---- value -> bin-name classifiers ("" => value falls in no counted bin) ----
  function automatic string fc_sz_name(input logic [2:0] s);
    return (s <= MAX_SIZE_CODE) ? $sformatf("bytes_%0d", s) : "";
  endfunction
  function automatic string fc_len_name(input logic [7:0] l);
    case (l)
      8'd0:    return "beat_1";   8'd1:   return "beat_2";   8'd3:   return "beat_4";
      8'd7:    return "beat_8";   8'd15:  return "beat_16";  8'd31:  return "beat_32";
      8'd63:   return "beat_64";  8'd127: return "beat_128"; 8'd255: return "beat_256";
      default: return "";
    endcase
  endfunction
  // AoU: only INCR is a counted bin (FIXED/WRAP unsupported, RSVD illegal).
  function automatic string fc_burst_name(input logic [1:0] b);
    return (b == 2'b01) ? "incr" : "";
  endfunction
  // AxCACHE: AXI4 A4.4 (Table A4-5) allows an allocate bit (AxCACHE[3:2]) only on a
  // modifiable transaction (AxCACHE[1]), so 4, 5, 8, 9, 12 and 13 are never legal.
  function automatic bit fc_cache_legal(input int c);
    return (c[3:2] == 2'b00) || c[1];
  endfunction
  function automatic string fc_cache_name(input logic [3:0] c);
    return fc_cache_legal(c) ? $sformatf("val_%0d", c) : "";
  endfunction
  function automatic string fc_lock_name(input logic l);  return l ? "exclusive" : "normal"; endfunction
  function automatic string fc_last_name(input logic l);  return l ? "last" : "not_last"; endfunction
  function automatic string fc_align_name(input logic [1:0] a);
    case (a) 2'd2: return "bus_aligned"; 2'd1: return "size_aligned"; 2'd0: return "unaligned"; default: return ""; endcase
  endfunction
  function automatic string fc_b4k_name(input logic [1:0] v);
    case (v) 2'd0: return "within_page"; 2'd1: return "ends_at_4k"; default: return ""; endcase
  endfunction
  function automatic string fc_id_name(input longint v);
    if      (v == 0)             return "id_zero";
    else if (v <= ID_MAX/4)      return "id_low";
    else if (v <= (3*ID_MAX)/4)  return "id_mid";
    else if (v <= ID_MAX-1)      return "id_high";
    else                         return "id_max";
  endfunction
  function automatic string fc_resp_name(input logic [1:0] r);
    case (r) 2'b00: return "okay"; 2'b01: return "exokay"; 2'b10: return "slverr"; default: return "decerr"; endcase
  endfunction
  function automatic string fc_wpat_name(input logic [STRB_WIDTH-1:0] s);
    if (&s) return "all_set"; else if (|s) return "partial"; else return "none_set";
  endfunction
  function automatic string fc_lead_name(input logic [6:0] n);
    if      (n == 0)              return "aligned_b0";
    else if (n <= STRB_WIDTH/2)   return "masked_low";
    else                          return "masked_high";
  endfunction
  function automatic string fc_os_name(input logic [OS_CNT_W-1:0] c, input int lim);
    if      (c == 0)                 return "";           // 0 outstanding is not a counted bin
    else if (c == 1)                 return "os_1";
    else if (c <= 4)                 return $sformatf("os_%0d", c);
    else if (c <= 15)                return "os_5_15";
    else if (c <= lim/2) return "os_mid";
    else if (c <= lim-1) return "os_hi";
    else                             return "os_max";
  endfunction
  function automatic string fc_stall_name(input logic [STALL_W-1:0] n);
    if      (n == 0)        return "ready_first";
    else if (n == 1)        return "cyc_1";
    else if (n <= 10)       return "cyc_2_10";
    else if (n <= 100)      return "cyc_11_100";
    else if (n <= 1000)     return "cyc_101_1k";
    else                    return "cyc_gt_1k";
  endfunction
  function automatic string fc_addr_name(input logic [ADDR_WIDTH-1:0] a);
    return (a < ADDR_LOW_LIMIT) ? "low" : "high";
  endfunction
  // (size-code, len-bin) combinations of at most 4KB (matches cross ignore_bins);
  // LEN_BINS[i] is 2**i beats.
  function automatic bit fc_size_len_legal(input int s, input string ln);
    foreach (LEN_BINS[i]) if (LEN_BINS[i] == ln) return (s + i) <= 12;
    return 1'b0;
  endfunction
  // Reachable (size-code, align-bin) combinations (matches cross ignore_bins).
  function automatic bit fc_size_align_legal(input int s, input string an);
    if (an == "unaligned")    return (s != 0);
    if (an == "size_aligned") return (s != MAX_SIZE_CODE);
    return 1'b1;
  endfunction

  // ---- count / pre-register helpers ----
  // Keys ending in "|" mean the classifier returned no counted bin -> skip.
  function automatic void fc_bump(input string key);
    if (key.len() != 0 && key.substr(key.len()-1, key.len()-1) != "|") begin
      if (cov_hit.exists(key)) cov_hit[key] = cov_hit[key] + 1;
      else                     cov_hit[key] = 1;
    end
  endfunction
  function automatic void fc_reg(input string key);   // register a denominator bin at 0
    if (key.len() != 0 && !cov_hit.exists(key)) cov_hit[key] = 0;
  endfunction

  // Register every legal bin of one address channel (cg="cg_aw"/"cg_ar", cpp="cp_aw_"/"cp_ar_").
  function automatic void fc_reg_addr_chan(input string cg, input string cpp);
    for (int s = 0; s <= MAX_SIZE_CODE; s++) fc_reg($sformatf("%s|%ssize|bytes_%0d", cg, cpp, s));
    foreach (LEN_BINS[i])   fc_reg($sformatf("%s|%slen|%s",        cg, cpp, LEN_BINS[i]));
    fc_reg($sformatf("%s|%sburst|incr", cg, cpp));
    for (int c = 0; c < 16; c++)
      if (fc_cache_legal(c)) fc_reg($sformatf("%s|%scache|val_%0d", cg, cpp, c));
    for (int p = 0; p < 8;  p++) fc_reg($sformatf("%s|%sprot|prot_%0d", cg, cpp, p));
    for (int q = 0; q < 16; q++) fc_reg($sformatf("%s|%sqos|val_%0d",   cg, cpp, q));
    foreach (LOCK_BINS[i])  fc_reg($sformatf("%s|%slock|%s",        cg, cpp, LOCK_BINS[i]));
    foreach (ID_BINS[i])    fc_reg($sformatf("%s|%sid|%s",          cg, cpp, ID_BINS[i]));
    foreach (ALIGN_BINS[i]) fc_reg($sformatf("%s|%saddr_align|%s",  cg, cpp, ALIGN_BINS[i]));
    foreach (ADDR_BINS[i])  fc_reg($sformatf("%s|%saddr_range|%s",  cg, cpp, ADDR_BINS[i]));
    foreach (B4K_BINS[i])   fc_reg($sformatf("%s|%s4k_boundary|%s", cg, cpp, B4K_BINS[i]));
    // crosses
    for (int s = 0; s <= MAX_SIZE_CODE; s++) foreach (LEN_BINS[l])
      if (fc_size_len_legal(s, LEN_BINS[l]))
        fc_reg($sformatf("%s|cx_size_x_len|bytes_%0d_X_%s", cg, s, LEN_BINS[l]));
    for (int s = 0; s <= MAX_SIZE_CODE; s++) foreach (ALIGN_BINS[a])
      if (fc_size_align_legal(s, ALIGN_BINS[a]))
        fc_reg($sformatf("%s|cx_size_x_align|bytes_%0d_X_%s", cg, s, ALIGN_BINS[a]));
  endfunction

  // Pre-register the full denominator so every per-run file lists all bins (even 0-hit).
  initial begin
    fc_reg_addr_chan("cg_aw", "cp_aw_");
    fc_reg_addr_chan("cg_ar", "cp_ar_");
    foreach (WPAT_BINS[i]) fc_reg($sformatf("cg_w|cp_w_strb_pattern|%s",     WPAT_BINS[i]));
    foreach (LAST_BINS[i]) fc_reg($sformatf("cg_w|cp_w_last|%s",             LAST_BINS[i]));
    foreach (LEAD_BINS[i]) fc_reg($sformatf("cg_w|cp_w_first_lead_mask|%s",  LEAD_BINS[i]));
    foreach (RESP_BINS[i]) fc_reg($sformatf("cg_r|cp_r_resp|%s",            RESP_BINS[i]));
    foreach (LAST_BINS[i]) fc_reg($sformatf("cg_r|cp_r_last|%s",            LAST_BINS[i]));
    foreach (RESP_BINS[i]) fc_reg($sformatf("cg_b|cp_b_resp|%s",            RESP_BINS[i]));
    fc_reg("cg_cmd|cp_cmd_read|issued");
    fc_reg("cg_cmd|cp_cmd_write|issued");
    // A limit below 32 leaves no count for os_mid, 16 to half the limit.
    foreach (OS_BINS[i])    if (OS_BINS[i] != "os_mid" || MAX_OUTSTANDING_RD >= 32)
      fc_reg($sformatf("cg_os|cp_rd_outstanding|%s", OS_BINS[i]));
    foreach (OS_BINS[i])    if (OS_BINS[i] != "os_mid" || MAX_OUTSTANDING_WR >= 32)
      fc_reg($sformatf("cg_os|cp_wr_outstanding|%s", OS_BINS[i]));
    foreach (STALL_CPS[c]) foreach (STALL_BINS[i])
      fc_reg($sformatf("cg_bp|%s|%s", STALL_CPS[c], STALL_BINS[i]));
    foreach (ATMAX_BINS[i]) fc_reg($sformatf("cg_bp|cp_r_stall_at_max_os|%s", ATMAX_BINS[i]));
    // At an M port (OS_IS_LIMIT 0) a B stall at the limit is not counted: see
    // cp_b_stall_at_max_os in aou_axi4_coverage_mod.sv.
    foreach (ATMAX_BINS[i])
      if (OS_IS_LIMIT || i == 0) fc_reg($sformatf("cg_bp|cp_b_stall_at_max_os|%s", ATMAX_BINS[i]));
  end

  // Per-cycle counting (same timing/guards as the covergroups).
  always_ff @(posedge clk) begin
    string sb, lb, bb, ab;
    if (aw_vld_r) begin
      sb = fc_sz_name(aw_size_r); lb = fc_len_name(aw_len_r);
      bb = fc_burst_name(aw_burst_r); ab = fc_align_name(aw_align_r);
      fc_bump($sformatf("cg_aw|cp_aw_size|%s",        sb));
      fc_bump($sformatf("cg_aw|cp_aw_len|%s",         lb));
      fc_bump($sformatf("cg_aw|cp_aw_burst|%s",       bb));
      fc_bump($sformatf("cg_aw|cp_aw_cache|%s",       fc_cache_name(aw_cache_r)));
      fc_bump($sformatf("cg_aw|cp_aw_prot|prot_%0d",  aw_prot_r));
      fc_bump($sformatf("cg_aw|cp_aw_qos|val_%0d",    aw_qos_r));
      fc_bump($sformatf("cg_aw|cp_aw_lock|%s",        fc_lock_name(aw_lock_r)));
      fc_bump($sformatf("cg_aw|cp_aw_id|%s",          fc_id_name(aw_id_r)));
      fc_bump($sformatf("cg_aw|cp_aw_addr_align|%s",  ab));
      fc_bump($sformatf("cg_aw|cp_aw_addr_range|%s",  fc_addr_name(aw_addr_r)));
      fc_bump($sformatf("cg_aw|cp_aw_4k_boundary|%s", fc_b4k_name(aw_b4k_r)));
      if (sb != "" && lb != "" && fc_size_len_legal(aw_size_r, lb))
        fc_bump($sformatf("cg_aw|cx_size_x_len|%s_X_%s", sb, lb));
      if (sb != "" && ab != "" && fc_size_align_legal(aw_size_r, ab))
        fc_bump($sformatf("cg_aw|cx_size_x_align|%s_X_%s", sb, ab));
    end
    if (ar_vld_r) begin
      sb = fc_sz_name(ar_size_r); lb = fc_len_name(ar_len_r);
      bb = fc_burst_name(ar_burst_r); ab = fc_align_name(ar_align_r);
      fc_bump($sformatf("cg_ar|cp_ar_size|%s",        sb));
      fc_bump($sformatf("cg_ar|cp_ar_len|%s",         lb));
      fc_bump($sformatf("cg_ar|cp_ar_burst|%s",       bb));
      fc_bump($sformatf("cg_ar|cp_ar_cache|%s",       fc_cache_name(ar_cache_r)));
      fc_bump($sformatf("cg_ar|cp_ar_prot|prot_%0d",  ar_prot_r));
      fc_bump($sformatf("cg_ar|cp_ar_qos|val_%0d",    ar_qos_r));
      fc_bump($sformatf("cg_ar|cp_ar_lock|%s",        fc_lock_name(ar_lock_r)));
      fc_bump($sformatf("cg_ar|cp_ar_id|%s",          fc_id_name(ar_id_r)));
      fc_bump($sformatf("cg_ar|cp_ar_addr_align|%s",  ab));
      fc_bump($sformatf("cg_ar|cp_ar_addr_range|%s",  fc_addr_name(ar_addr_r)));
      fc_bump($sformatf("cg_ar|cp_ar_4k_boundary|%s", fc_b4k_name(ar_b4k_r)));
      if (sb != "" && lb != "" && fc_size_len_legal(ar_size_r, lb))
        fc_bump($sformatf("cg_ar|cx_size_x_len|%s_X_%s", sb, lb));
      if (sb != "" && ab != "" && fc_size_align_legal(ar_size_r, ab))
        fc_bump($sformatf("cg_ar|cx_size_x_align|%s_X_%s", sb, ab));
    end
    if (w_vld_r) begin
      fc_bump($sformatf("cg_w|cp_w_strb_pattern|%s", fc_wpat_name(w_strb_r)));
      if (w_strb_r == STRB_55 || w_strb_r == ~STRB_55) fc_bump("cg_w|cp_w_strb_pattern|alternating");
      fc_bump($sformatf("cg_w|cp_w_last|%s",         fc_last_name(w_last_r)));
      if (w_first_r) fc_bump($sformatf("cg_w|cp_w_first_lead_mask|%s", fc_lead_name(w_strb_lead0_r)));
    end
    if (r_vld_r) begin
      fc_bump($sformatf("cg_r|cp_r_resp|%s", fc_resp_name(r_resp_r)));
      fc_bump($sformatf("cg_r|cp_r_last|%s", fc_last_name(r_last_r)));
    end
    if (b_vld_r) fc_bump($sformatf("cg_b|cp_b_resp|%s", fc_resp_name(b_resp_r)));
    if (wr_cmd_r) fc_bump("cg_cmd|cp_cmd_write|issued");
    if (rd_cmd_r) fc_bump("cg_cmd|cp_cmd_read|issued");
    if (rd_os_chg) fc_bump($sformatf("cg_os|cp_rd_outstanding|%s", fc_os_name(rd_os_cnt, MAX_OUTSTANDING_RD)));
    if (wr_os_chg) fc_bump($sformatf("cg_os|cp_wr_outstanding|%s", fc_os_name(wr_os_cnt, MAX_OUTSTANDING_WR)));
    for (int c = 0; c < N_CH; c++)
      if (stall_done[c]) fc_bump($sformatf("cg_bp|%s|%s", STALL_CPS[c], fc_stall_name(stall_len_r[c])));
    if (stall_done[CH_R] && stall_len_r[CH_R] != 0)
      fc_bump($sformatf("cg_bp|cp_r_stall_at_max_os|%s", ATMAX_BINS[r_stall_at_max_r]));
    if (stall_done[CH_B] && stall_len_r[CH_B] != 0 && (OS_IS_LIMIT || !b_stall_at_max_r))
      fc_bump($sformatf("cg_bp|cp_b_stall_at_max_os|%s", ATMAX_BINS[b_stall_at_max_r]));
  end

  // 0 when a FC_PLAN entry does not apply to the port: it names a size the
  // port has no bin for (bytes_7 on a port narrower than 128 bytes), or it is
  // limit evidence (the top outstanding bins, or the stall-at-limit entry,
  // whose below_max goes with it) on a port where MAX_OUTSTANDING_* do not
  // limit the counts (OS_IS_LIMIT 0: bursts at an M port, where env.cg_mo shows
  // the limit on requests in service).
  function automatic bit fc_plan_fits(input string e);
    for (int sz = MAX_SIZE_CODE + 1; sz <= 7; sz++)
      if (fc_has(e, $sformatf("bytes_%0d,", sz))) return 1'b0;
    return OS_IS_LIMIT || !(fc_has(e, "os_hi") || fc_has(e, "at_max"));
  endfunction

  function automatic bit fc_has(input string e, input string b);
    for (int i = 0; i + b.len() <= e.len(); i++)
      if (e.substr(i, i + b.len() - 1) == b) return 1'b1;
    return 1'b0;
  endfunction

  // Build the machine-readable bin-data section consumed by the union-merge step.
  function automatic string fc_build_bin_section();
    string s;
    s = $sformatf("#IFACE %s\n", INST_NAME);
    s = {s, $sformatf("#META data_width=%0d addr_width=%0d id_width=%0d max_wr_lim=%0d max_rd_lim=%0d\n",
                      DATA_WIDTH, ADDR_WIDTH, ID_WIDTH, MAX_OUTSTANDING_WR, MAX_OUTSTANDING_RD)};
    s = {s, $sformatf("#STAT total_wr=%0d total_rd=%0d max_wr_os=%0d max_rd_os=%0d\n",
                      total_wr_cmds, total_rd_cmds, max_wr_os_seen, max_rd_os_seen)};
    foreach (cov_hit[k]) s = {s, $sformatf("BIN %s %0d\n", k, cov_hit[k])};
    foreach (FC_PLAN[i]) if (fc_plan_fits(FC_PLAN[i])) s = {s, "PLAN ", FC_PLAN[i], "\n"};
    s = {s, "#ENDIFACE\n"};
    return s;
  endfunction
