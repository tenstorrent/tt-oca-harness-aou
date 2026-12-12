// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// RP remapping (plan 12.10, 12.11). DEST_RP is a random permutation of the
// local RPs, programmed before activation, and the remote die's map is its
// inverse (symmetric, MAS 3.10.1). Traffic both ways on every RP; the env's
// aou_dest_rp_chk checks the RP field of every AXI message the DUT sends and
// the CrdtGrant slots, the scoreboard and remote manager that each response
// returns to its own plane. With one RP the permutation is identity. Every
// lane gets a remote RP, so the remote die has at least as many RPs as the DUT
// (MAS 3.10.1: each lane's remote RP must exist on both dies); a wider remote
// die and the drawn asymmetric mapping stay in the draw.
class aou_dest_rp_test extends aou_dp_base_test;
  `uvm_component_utils(aou_dest_rp_test)

  int unsigned    perm[$];

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void set_knobs();
    for (int unsigned r = 0; r < AOU_T1_RP_COUNT; r++) perm.push_back(r);
    perm.shuffle();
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
