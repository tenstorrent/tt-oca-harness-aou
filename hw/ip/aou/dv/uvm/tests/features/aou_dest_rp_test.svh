// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// RP remapping (plan 12.10, 12.11). DEST_RP is a permutation of the local RPs,
// programmed before activation, and the remote die's map is its inverse
// (symmetric, MAS 3.10.1). Traffic both ways on every RP; the env's
// aou_dest_rp_chk checks the RP field of every AXI message the DUT sends and
// the CrdtGrant slots, aou_t1_rp_map_chk each request's route (FEAT-R29), the
// scoreboard and remote manager that each response returns to its own plane.
// With one RP the permutation is identity. Every lane gets a remote RP, so the
// remote die has at least as many RPs as the DUT (MAS 3.10.1: each lane's
// remote RP must exist on both dies); a wider remote die and the drawn
// asymmetric mapping stay in the draw.
//
// The permutation is number k, in lexicographic order, of the RP_COUNT!
// permutations (k modulo RP_COUNT!): +dest_perm=<k>, else the run's seed. So
// any RP_COUNT! consecutive seeds program every valid DEST_RP permutation once
// (24 on a 4-RP build, 6 on 3, 2 on 2), whatever the rest of the draw does.
// With +rp_map_pct=0 no ports are merged and every lane carries traffic, which
// env.cg_rp_map_dest needs to count the permutation.
class aou_dest_rp_test extends aou_dp_base_test;
  `uvm_component_utils(aou_dest_rp_test)

  int unsigned    perm[$];

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  // Permutation k of 0 .. n-1 in lexicographic order (factorial number system).
  static function void nth_perm(int unsigned n, int unsigned k, ref int unsigned p[$]);
    int unsigned left[$];
    int unsigned f = 1;
    for (int unsigned r = 0; r < n; r++) begin
      left.push_back(r);
      f *= (r + 1);
    end
    k = k % f;
    p.delete();
    for (int unsigned r = n; r > 0; r--) begin
      int unsigned i;
      f /= r;
      i = k / f;
      k = k % f;
      p.push_back(left[i]);
      left.delete(i);
    end
  endfunction

  function void set_knobs();
    int unsigned idx;
    if (!$value$plusargs("dest_perm=%d", idx)) idx = aou_t1_draw::run_seed();
    nth_perm(AOU_T1_RP_COUNT, idx, perm);
    `uvm_info(get_type_name(), $sformatf("DEST_RP permutation %0d: lane -> remote RP %p", idx,
                                         perm), UVM_LOW)
    k.feat = aou_t1_feature_cfg::type_id::create("feat");
    foreach (perm[r]) k.feat.dest_rp[r] = perm[r];
    k.lens = '{0, 1, 3};
    k.wr_pct = 50;
    k.n = 48;
  endfunction

  function void configure_test();
    cfg.remote_rp_min = cfg.n_rp;
    foreach (perm[r]) cfg.l3_cfg.dest_rp[perm[r]] = 2'(r);
  endfunction
endclass
