// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// TX low-power mode (plan 21.1-21.6; old F7). +lp_mode=0|1 and +lp_thr=T
// are programmed before activation. Without +lp_thr, +lp_mode=1 draws the
// threshold: a quarter of the seeds one shorter than a flit on the active FDI
// (1 to the flit's cycles minus one; 1 where a flit takes one cycle), a
// quarter 255, the rest 1..254 (plan 21.5);
// +lp_reset=1 leaves both at their reset values (FEAT-R31) and takes no other LP plusarg;
// the seed's feature draw then leaves low-power mode alone too.
// aou_lp_mode_vseq counts idle flits from the L1 monitor. Traffic both ways
// before and after the idle window, so credits are returned in LP mode (21.6).
class aou_lp_mode_test extends aou_dp_base_test;
  `uvm_component_utils(aou_lp_mode_test)

  aou_flit_counter cnt;
  int              lp_reset;
  int              thr_pick = -1;   // the draw class, resolved in configure()

  function new(string name, uvm_component parent);
    super.new(name, parent);
    vseq_type = "aou_lp_mode_vseq";
  endfunction

  function void set_knobs();
    int lp = 0;
    int thr = -1;
    bit lp_set;
    bit thr_set;
    lp_set = $value$plusargs("lp_mode=%d", lp) != 0;
    thr_set = $value$plusargs("lp_thr=%d", thr) != 0;
    void'($value$plusargs("lp_reset=%d", lp_reset));
    if (lp_reset != 0) begin
      if (lp_set || thr_set)
        `uvm_fatal(get_type_name(), {"+lp_reset=1 leaves TX_LP_MODE and TX_LP_MODE_THRESHOLD ",
                                     "at reset; drop +lp_mode and +lp_thr"})
      lp = -1;
      thr = -1;
      `uvm_info(get_type_name(), "TX_LP_MODE and threshold left at reset (+lp_reset=1)", UVM_LOW)
    end else if (thr < 0) begin
      if (lp != 0) thr_pick = $urandom_range(3);
      else thr = 4;
    end
    k.feat = aou_t1_feature_cfg::type_id::create("feat");
    k.feat.lp_mode = lp;
    k.feat.lp_threshold = thr;
    k.lens = '{0, 1, 3};
    k.wr_pct = 50;
    k.n = 32;
  endfunction

  // The drawn threshold, now that the active FDI (and so the flit time) is known.
  function void configure();
    if (thr_pick >= 0) begin
      int unsigned flit_cyc = 256 / cfg.fdi_cfg[cfg.lsm_cfg.active_phy].beat_bytes;
      case (thr_pick)
        0: k.feat.lp_threshold = flit_cyc > 1 ? $urandom_range(flit_cyc - 1, 1) : 1;
        1: k.feat.lp_threshold = 255;
        default: k.feat.lp_threshold = $urandom_range(254, 1);
      endcase
      `uvm_info(get_type_name(), $sformatf("TX_LP_MODE_THRESHOLD drawn: %0d (flit %0d cycles)",
                                           k.feat.lp_threshold, flit_cyc), UVM_LOW)
    end
    super.configure();
  endfunction

  // With +lp_reset=1 the knobs leave both fields unset, which would let the
  // seed's feature draw program them. Pinning them at their reset values
  // (RDL: TX_LP_MODE 1, threshold 0) keeps the draw out and writes nothing.
  function void configure_test();
    aou_t1_feature_cfg f;
    if (lp_reset == 0) return;
    f = aou_t1_feature_cfg::type_id::create("f");
    f.lp_mode = 1;
    f.lp_threshold = 0;
    cfg.pin(f);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    cnt = aou_flit_counter::type_id::create("cnt", this);
    uvm_config_db#(aou_flit_counter)::set(null, "*", "lp_flit_counter", cnt);
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    // Two-PHY builds pick the active PHY per seed and test (+active_phy=P fixes
    // it); the idle flits go out on it.
    env.fdi[cfg.lsm_cfg.active_phy].mon.ap_tx.connect(cnt.analysis_export);
  endfunction
endclass
