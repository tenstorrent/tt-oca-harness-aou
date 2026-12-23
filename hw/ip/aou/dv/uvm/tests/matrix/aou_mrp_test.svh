// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Multi-RP traffic (plan 2.12): aou_mrp_vseq's scenarios with aou_mrp_chk's
// per-RP accounting (T1-M01, the per-RP statistics of 12.19), arbitration
// (T1-M02) and independence (T1-M03) checks. Both directions, every size up
// to each side's width, 1-16 beats. +mrp_scn=crd_rr opens credit-return
// windows for the env's aou_t1_crd_rr_chk (T1-C03; grant order is coverage).
class aou_mrp_test extends aou_dp_base_test;
  `uvm_component_utils(aou_mrp_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_mrp_vseq";
  endfunction

  // interleave (the default scenario) checks that every busy RP gets its share
  // of the link, which is what round-robin arbitration promises; Port QoS and
  // AXI QoS may legally serve a high-priority RP's backlog first. So it pins
  // round robin, which takes the whole QoS group out of the seed's draw.
  function void set_knobs();
    string scn = "interleave";
    k.dir = AOU_T1_BOTH_DIRS;
    k.lens = '{0, 1, 3, 7, 15};
    k.n = 40;
    void'($value$plusargs("mrp_scn=%s", scn));
    if (scn == "interleave") begin
      k.feat = aou_t1_feature_cfg::type_id::create("feat");
      k.feat.arb_mode = 0;
    end
  endfunction

  // An RP named in +mrp_rps must reach the remote die both ways, so the remote
  // die has every RP up to the highest one listed: a remote die with fewer RPs
  // answers nothing on a lane it lacks (MAS 3.10.1) and originates nothing on a
  // plane it lacks, so with the RP mapping off a high RP would carry no traffic.
  // The default (all RPs) keeps the smaller remote dies in the draw: the RPs
  // that reach them carry the traffic, except in interleave, whose arbitration
  // window should cover every DUT RP: there a remote die with fewer RPs than
  // the DUT gets the asymmetric RP mapping enabled with its ports merged onto
  // the lanes that die has (MAS 3.10.4), so every S port has a route.
  // crd_rr runs remote-die requests only.
  // indep and crd_rr compare RPs, so the remote die has at least two: with one
  // and the RP mapping off, only one DUT RP has a route to it. Remote dies of 2
  // and 3 RPs stay in the draw.
  function void configure_test();
    string s;
    string scn = "interleave";
    int unsigned rps[$];
    void'($value$plusargs("mrp_scn=%s", scn));
    if ($value$plusargs("mrp_rps=%s", s) && aou_dp_knobs::parse_list(s, rps) > 0) begin
      int unsigned top = 0;
      foreach (rps[i]) if (rps[i] > top) top = rps[i];
      cfg.remote_rp_min = top + 1;
    end else if (scn == "interleave") begin
      cfg.rp_map_merge_fewer = 1'b1;
    end
    if (scn == "crd_rr") min_l2r = 0;
    if ((scn == "indep" || scn == "crd_rr") && cfg.remote_rp_min < 2) cfg.remote_rp_min = 2;
  endfunction
endclass
