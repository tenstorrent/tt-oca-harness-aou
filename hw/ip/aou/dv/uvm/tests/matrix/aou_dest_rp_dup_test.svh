// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// [NEG] Duplicate DEST_RP values (plan 12.12, MAS 3.10.3): RP1 is mapped to
// the same remote plane as RP0, the remote die's map is the identity. The MAS
// says nothing detects it: no interrupt or error is flagged, and credits for a
// remote plane no local RP maps to fall to RP0's view (silent credit
// accounting errors). Traffic both ways on every RP but RP1 (idle: its
// responses could not reach it). Checked: AXI messages carry the programmed
// DEST_RP (FEAT-R09, so RP0 and RP1 share a plane), data end to end, no
// interrupt; a DUT message beyond its credit (AOU-R16) is allowed, as the MAS
// describes. Needs 2 or more RPs: RP1 always shares RP0's plane, every other
// RP keeps its own.
class aou_dest_rp_dup_test extends aou_dest_rp_test;
  `uvm_component_utils(aou_dest_rp_dup_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  // The parent draws and logs a valid permutation (and reads +dest_perm);
  // this test replaces it with its duplicate mapping, so both are unused.
  function void set_knobs();
    super.set_knobs();
    if (AOU_T1_RP_COUNT < 2) `uvm_fatal(get_type_name(), "needs a build with 2 or more RPs")
    perm.delete();
    for (int unsigned r = 0; r < AOU_T1_RP_COUNT; r++) perm.push_back(r == 1 ? 0 : r);
    foreach (perm[r]) k.feat.dest_rp[r] = perm[r];
    k.rp_mask = 4'((1 << AOU_T1_RP_COUNT) - 1) & 4'b1101;
  endfunction

  // The asymmetric RP mapping stays disabled: the misconfiguration under test
  // is DEST_RP's alone, and with ports moved or merged the lanes that share a
  // remote plane would no longer be the ones this test idles. For the same
  // reason the remote die keeps the DUT's RP count and the bench's default width.
  function void configure_test();
    for (int unsigned r = 0; r < 4; r++) cfg.l3_cfg.dest_rp[r] = 2'(r);
    cfg.rp_map_pct = 0;
    cfg.remote_count_draw = 1'b0;
    cfg.remote_width_draw = 1'b0;
    // No end-of-test check that the DUT can use all the credit it was granted
    // (T1-C47). That step offers writes on every local port, RP1 included,
    // whose responses come back to RP0 under this mapping. And with a
    // duplicate DEST_RP the MAS (3.10.3) leaves the DUT's credit accounting
    // undefined, so there is nothing to judge.
    cfg.l3_cfg.chk_cred_usable = 1'b0;
  endfunction

  function void start_of_simulation_phase(uvm_phase phase);
    super.start_of_simulation_phase(phase);
    env.expects.add("AOU-R16", 0, 0);
  endfunction
endclass
