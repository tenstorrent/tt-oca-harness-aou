// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Configuration of one AXI agent (manager or subordinate) and its monitor.
class aou_axi_cfg extends uvm_object;
  `uvm_object_utils(aou_axi_cfg)

  // The agent fetches vif from uvm_config_db under vif_key when vif is null.
  string        vif_key = "";
  aou_axi_vif_t vif;

  uvm_active_passive_enum is_active = UVM_ACTIVE;
  bit has_monitor = 1'b1;

  // Real bus width in bytes (8 to 128); the interface is always 1024 bits.
  int unsigned data_bytes = 64;
  // Copied into every published transaction.
  int unsigned rp;
  // The path this port belongs to for aou_unjudged (with rp as its index): a
  // DUT M or S port, the remote die's manager plane whose requests land on a
  // DUT M port (AOU_UJ_M_PEER, with rp the plane), or none (always judged).
  aou_uj_path_e uj_path = AOU_UJ_NONE;
  bit          local_side = 1'b1;
  // The bus carries INCR bursts only (an AoU S port): sequences generate no
  // other burst type and the monitor flags one (AXI-R19).
  bit          incr_only = 1'b0;

  // Manager.
  int unsigned max_wr_outstanding = 16;
  int unsigned max_rd_outstanding = 16;
  bit          w_before_aw_en     = 1'b1;  // 0: W waits for its AW handshake
  bit          lock_en            = 1'b1;  // 0: random sequences issue no exclusive access
  // The longest write and read burst (AxLEN) the random and data-path sequences
  // issue; the T1 env lowers it on remote managers (aou_t1_env_cfg::cap_m_lens()).
  bit [7:0]    max_wr_len         = 8'd255;
  bit [7:0]    max_rd_len         = 8'd255;
  // The IDs of the random and data-path sequences' random ID modes: the ID i
  // they draw (0 to their max_id) goes out as id_map[i], a permutation of the
  // 10-bit ID space, so a few IDs can sit anywhere in it while as many
  // transactions share each ID as before. Empty: ID i itself.
  bit [9:0]    id_map[];
  // Set where the port may answer writes early: the random sequences then keep
  // a written page reserved until the write has landed, not only until its B.
  aou_axi_landing landing;

  // Subordinate.
  aou_mem mem;
  bit     reorder_en      = 1'b1;  // B/R out of order across IDs
  bit     r_interleave_en = 1'b0;  // interleave R beats of different IDs
  bit     exclusive_en    = 1'b1;  // 0: exclusive accesses get OKAY and never write
  bit     hold_req        = 1'b0;  // 1: AWREADY, WREADY and ARREADY held low

  // Monitor.
  bit checks_en = 1'b1;
  bit cov_en    = 1'b1;

  // AXI USER stimulus: the manager's AWUSER/ARUSER and WUSER per W beat, the
  // subordinate's BUSER and RUSER per R beat, each value from user_pat.
  aou_axi_user_pat_e user_pat = AOU_AXI_USER_PAT_RANDOM;
  protected int unsigned user_walk;

  aou_axi_timing timing;

  function new(string name = "aou_axi_cfg");
    super.new(name);
    timing = aou_axi_timing::type_id::create("timing");
  endfunction

  // Sets the USER pattern (a walking one starts again at bit 0).
  function void set_user(aou_axi_user_pat_e p);
    user_pat = p;
    user_walk = 0;
  endfunction

  // The next USER value: one per request, B, W beat or R beat.
  function bit [15:0] next_user();
    case (user_pat)
      AOU_AXI_USER_PAT_ZERO: return 16'h0;
      AOU_AXI_USER_PAT_ONES: return 16'hFFFF;
      AOU_AXI_USER_PAT_WALK: begin
        user_walk = (user_walk + 1) % 16;
        return 16'd1 << user_walk;
      end
      default: return 16'($urandom());
    endcase
  endfunction

  // One value for each of n beats.
  function void fill_user(ref bit [15:0] u[], input int unsigned n);
    u = new[n];
    foreach (u[i]) u[i] = next_user();
  endfunction

  function bit [7:0] max_len(bit wr);
    return wr ? max_wr_len : max_rd_len;
  endfunction

  function bit [9:0] map_id(bit [9:0] i);
    return (id_map.size() == 1024) ? id_map[i] : i;
  endfunction

  function int unsigned max_size();
    int unsigned s = 0;
    while ((32'd1 << (s + 1)) <= data_bytes) s++;
    return s;
  endfunction

  function void check_cfg(string who);
    if (!(data_bytes inside {8, 16, 32, 64, 128}))
      `uvm_fatal(who, $sformatf("data_bytes=%0d is not 8, 16, 32, 64 or 128", data_bytes))
  endfunction
endclass
