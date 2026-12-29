// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Functional coverage of what crosses the link (plan 4.25-4.28, 4.31, 5.23-5.26,
// 8.14), in every T1 test:
// - attr_cg: AxQOS, AxPROT and the legal AxCACHE values the far side received,
//   per path and direction (sampled by aou_t1_attr_chk on each matched request).
// - excl_cg: exclusive transactions by the subordinate's answer (EXOKAY: the
//   exclusive pair held; OKAY: it failed), per path and direction.
// - chan_cg: channel orderings AXI4 allows: an S-port W burst presented before
//   its AW (A3.3.1; the DUT takes it only once the AW is accepted, so
//   w_taken_before_aw is ignored); R beats of different IDs
//   interleaved on an M port, in the ReadData the remote die sent, and on an
//   S port (A5; ReadData carries RID and RLAST, AoU 5.5).
// - ilv_cg: an M-port read burst interrupted by another ID's beats, by how the
//   DUT converted its request (aggregator, downsizer) and whether it split it.
// - width_cg: every completed request by path, direction, the DUT RP's width,
//   the remote die's native width on that RP and the requester's AxSIZE (full
//   bus width or narrower), so the report shows which of the nine width
//   pairings ran, each way (plan 2.14). Fed by the S-port managers (l2r) and
//   the remote managers (r2l). The widths are the configured ones. On l2r
//   the DUT's part does not depend on the remote width: those cells cover the
//   remote model's converter (the DUT's part is DUT width x ARSIZE). On r2l
//   they cover the DUT's upsizers and downsizers, per direction.
// - mwr_cg: every write burst at an M port by the DUT RP's width, the remote
//   die's width on that RP and whether it is one beat or several: what the
//   DUT's upsizers and downsizers made of the remote die's writes (plan 2.14).
//   Fed by the M-port subordinates.
// - split_cg: the remote model's splitter, by its maximum burst length and
//   whether the request was split (sampled by aou_t1_l4a_adapter).
// - wdlen_cg: every write the DUT sent whose beats are narrower than the port
//   it came from, where a WriteData shorter than the port exists: whether its
//   WriteData have the port's width (this design, MAS "Asymmetric RP Mapping",
//   "Data width") or are shorter (AoU v0.8 allows it; tagged rtl-limit). From
//   the DUT's messages as aou_t1_l4a_adapter receives them; the port is the
//   one the asymmetric RP mapping says the request came from, not the RP the
//   message rides.
// - rwlen_cg: every write the remote die sent, by its AWSIZE, whether its
//   WriteReq was raised to the remote bus width, and the length of its WriteData:
//   the layouts the DUT's receive side must take. Sampled by
//   aou_t1_remote_mgr_driver.
// - user_cg: every completed multi-beat request by path and direction, and
//   whether the USER of its W or R beats changes inside the burst (read data:
//   as the requester received it). aou_t1_attr_chk judges the values.
// - small_cg: requests below 32 bytes (AxSIZE 0..4) by path and direction,
//   from the same requester samples as width_cg; 1-, 2- and 16-byte bins are
//   tagged "rare".
// - wprog_cg: write-data progress on every S and M port, from the pins: the
//   cycles from each AW handshake (or the end of the W burst before it, if
//   later) to its burst's first WVALID, the longest
//   run of WVALID low inside a multi-beat burst, and the W bursts still open
//   when an AW is accepted; on an M port crossed with the RP's aggregator
//   enable and split length (register mirror), and the AW-to-W delay and the
//   gaps also with what the aggregator did with the burst (merged or passed
//   through, aou_t1_mshape_chk's verdict at the AW). Coverage only: AXI allows
//   any of these, and progress itself is judged by aou_t1_wprog_chk, the drain
//   time-out and the credit-flow checker.
typedef class aou_t1_mshape_chk;

class aou_t1_xfer_cov extends uvm_component;
  `uvm_component_utils(aou_t1_xfer_cov)

  // The nine pairings of a DUT RP width with a remote RP width (DUT first) and
  // the plan item of each.
  localparam string WIDTH_PAIRS[9] = '{"w512,w256", "w1024,w256", "w1024,w512",
                                       "w256,w512", "w256,w1024", "w512,w1024",
                                       "w256,w256", "w512,w512", "w1024,w1024"};
  // The same-width pairs also name the merged items 12.15-12.17 (an RP of that width).
  localparam string WIDTH_PAIR_IDS[9] = '{"14.1", "14.2", "14.3", "14.4", "14.5", "14.6",
                                          "14.7 12.15", "14.8 12.16", "14.9 12.17"};

  typedef enum int {EV_W_LEAD = 0, EV_W_EARLY = 1, EV_M_ILV = 2, EV_MSG_ILV = 3,
                    EV_S_ILV = 4} ev_e;

  uvm_tlm_analysis_fifo #(aou_msg) tb_fifo;   // remote die -> DUT
  uvm_tlm_analysis_fifo #(aou_axi_txn) req_fifo;  // completed requests, both paths
  uvm_tlm_analysis_fifo #(aou_axi_txn) sub_fifo;  // M-port subordinates
  int unsigned dut_bytes[4] = '{default: 64};     // DUT RP widths
  int unsigned rem_bytes[4] = '{default: 64};     // remote die's native width per RP
  aou_axi_vif_t s_vif[];
  aou_axi_vif_t m_vif[];
  aou_core      rm;      // aggregator enable and split length of an M port's RP
  aou_t1_mshape_chk mshape;   // what the aggregator did with an M-port burst
  aou_t1_rp_map_chk rp_map;                       // source port of a DUT request (null: its RP)

  protected int       cv_path;
  protected int       cv_dir;
  protected bit [3:0] cv_qos;
  protected bit [2:0] cv_prot;
  protected bit [3:0] cv_cache;
  protected bit [1:0] cv_resp;
  protected int       cv_ev;
  protected int       cv_dut;
  protected int       cv_rem;
  protected int       cv_size;
  protected int       cv_req;
  protected int       cv_max;
  protected int       cv_split;
  protected int       cv_beats;
  protected int       cv_wdlen;
  protected int       cv_ilv_conv;
  protected int       cv_ilv_subs;
  protected int       cv_raised;
  protected int       cv_user;

  protected bit [9:0] msg_id[4];
  protected bit       msg_open[4];

  // Write-data progress per port, [0: S, 1: M][port]: AW handshake cycles of
  // bursts whose first WVALID is still to come (bounded by the port's
  // outstanding writes), AWs owed to bursts whose WVALID came first, AW and
  // WLAST handshakes, and the burst in progress. On an M port also the
  // aggregator's verdict (MBURST bins) of each burst with its AW, in AW order,
  // and the bursts finished before their AW.
  typedef struct {
    longint      aw_cyc[$];
    int          vq[$];
    int unsigned wl_ahead;
    longint      wl_cyc;     // the cycle of the last WLAST handshake
    int unsigned skip_aw;
    int unsigned n_aw;
    int unsigned n_wl;
    bit          started;    // the current burst's first WVALID was seen
    bit          in_burst;   // a handshake taken, WLAST not yet
    int unsigned beats;
    int unsigned run;
    int unsigned gmax;
  } wprog_t;
  protected wprog_t wp[2][4];
  protected longint cyc[2][4];
  protected int     cv_port;
  protected int     cv_agg;
  protected int     cv_splen;
  protected int     cv_aw2w;
  protected int     cv_gap;
  protected int     cv_open;
  protected int     cv_mb;

  covergroup attr_cg;
    cp_path: coverpoint cv_path {
      `AOU_XFER_FC_PATH(AOU_FC_CG)
    }
    cp_dir: coverpoint cv_dir {
      `AOU_XFER_FC_DIR(AOU_FC_CG)
    }
    cp_qos: coverpoint cv_qos {
      `AOU_XFER_FC_QOS(AOU_FC_CG)
    }
    cp_prot: coverpoint cv_prot {
      `AOU_XFER_FC_PROT(AOU_FC_CG)
    }
    cp_cache: coverpoint cv_cache {
      `AOU_XFER_FC_CACHE(AOU_FC_CG)
    }
    x_qos: cross cp_path, cp_dir, cp_qos;
    x_prot: cross cp_path, cp_dir, cp_prot;
    x_cache: cross cp_path, cp_dir, cp_cache;
  endgroup

  covergroup excl_cg;
    cp_path: coverpoint cv_path {
      `AOU_XFER_FC_PATH(AOU_FC_CG)
    }
    cp_dir: coverpoint cv_dir {
      `AOU_XFER_FC_DIR(AOU_FC_CG)
    }
    cp_resp: coverpoint cv_resp {
      `AOU_XFER_FC_EXRESP(AOU_FC_CG)
    }
    x_excl: cross cp_path, cp_dir, cp_resp;
  endgroup

  covergroup chan_cg;
    cp_event: coverpoint cv_ev {
      `AOU_XFER_FC_EVENT(AOU_FC_CG)
    }
  endgroup

  covergroup ilv_cg;
    cp_conv: coverpoint cv_ilv_conv {
      `AOU_XFER_FC_ILV_CONV(AOU_FC_CG)
    }
    cp_subs: coverpoint cv_ilv_subs {
      `AOU_XFER_FC_ILV_SUBS(AOU_FC_CG)
    }
    x_ilv: cross cp_conv, cp_subs;
  endgroup

  covergroup width_cg;
    cp_path: coverpoint cv_path {
      `AOU_XFER_FC_PATH(AOU_FC_CG)
    }
    cp_dir: coverpoint cv_dir {
      `AOU_XFER_FC_DIR(AOU_FC_CG)
    }
    cp_dut: coverpoint cv_dut {
      `AOU_XFER_FC_WIDTH(AOU_FC_CG)
    }
    cp_rem: coverpoint cv_rem {
      `AOU_XFER_FC_WIDTH(AOU_FC_CG)
    }
    cp_size: coverpoint cv_size {
      `AOU_XFER_FC_SIZE(AOU_FC_CG)
    }
    cp_req: coverpoint cv_req {
      `AOU_XFER_FC_REQ(AOU_FC_CG)
    }
    x_pair: cross cp_dut, cp_rem;
    x_pair_dir: cross cp_path, cp_dir, cp_dut, cp_rem;
    x_pair_req: cross cp_path, cp_dut, cp_rem, cp_req;
    x_pair_size: cross cp_path, cp_dir, cp_dut, cp_rem, cp_size;
  endgroup

  covergroup small_cg;
    cp_path: coverpoint cv_path {
      `AOU_XFER_FC_PATH(AOU_FC_CG)
    }
    cp_dir: coverpoint cv_dir {
      `AOU_XFER_FC_DIR(AOU_FC_CG)
    }
    cp_small: coverpoint cv_size {
      `AOU_XFER_FC_SMALL(AOU_FC_CG)
    }
    x_small: cross cp_path, cp_dir, cp_small;
  endgroup

  covergroup mwr_cg;
    cp_dut: coverpoint cv_dut {
      `AOU_XFER_FC_WIDTH(AOU_FC_CG)
    }
    cp_rem: coverpoint cv_rem {
      `AOU_XFER_FC_WIDTH(AOU_FC_CG)
    }
    cp_beats: coverpoint cv_beats {
      `AOU_XFER_FC_BEATS(AOU_FC_CG)
    }
    x_mwr: cross cp_dut, cp_rem, cp_beats;
  endgroup

  covergroup wprog_cg;
    cp_port: coverpoint cv_port {
      `AOU_XFER_FC_PORT(AOU_FC_CG)
    }
    cp_agg: coverpoint cv_agg {
      `AOU_XFER_FC_AGG(AOU_FC_CG)
    }
    cp_split: coverpoint cv_splen {
      `AOU_XFER_FC_SPLITLEN(AOU_FC_CG)
    }
    cp_aw2w: coverpoint cv_aw2w {
      `AOU_XFER_FC_AW2W(AOU_FC_CG)
    }
    cp_gap: coverpoint cv_gap {
      `AOU_XFER_FC_GAP(AOU_FC_CG)
    }
    cp_open: coverpoint cv_open {
      `AOU_XFER_FC_OPEN(AOU_FC_CG)
    }
    cp_mburst: coverpoint cv_mb {
      `AOU_XFER_FC_MBURST(AOU_FC_CG)
    }
    x_aw2w: cross cp_port, cp_aw2w;
    x_gap: cross cp_port, cp_gap;
    x_open: cross cp_port, cp_open;
    x_m_aw2w: cross cp_mburst, cp_split, cp_aw2w;
    x_m_gap: cross cp_mburst, cp_split, cp_gap;
    x_m_open: cross cp_agg, cp_split, cp_open;
  endgroup

  covergroup split_cg;
    cp_max: coverpoint cv_max {
      `AOU_XFER_FC_MAX_BURST(AOU_FC_CG)
    }
    cp_split: coverpoint cv_split {
      `AOU_XFER_FC_SPLIT(AOU_FC_CG)
    }
    x_max_split: cross cp_max, cp_split;
  endgroup

  covergroup wdlen_cg;
    cp_port: coverpoint cv_dut {
      `AOU_XFER_FC_WIDE_PORT(AOU_FC_CG)
    }
    cp_beat: coverpoint cv_size {
      `AOU_XFER_FC_NARROW_BEAT(AOU_FC_CG)
    }
    cp_len: coverpoint cv_wdlen {
      `AOU_XFER_FC_WDLEN(AOU_FC_CG)
    }
    x_wdlen: cross cp_port, cp_beat, cp_len;
  endgroup

  covergroup rwlen_cg;
    cp_beat: coverpoint cv_size {
      `AOU_XFER_FC_SIZE(AOU_FC_CG)
    }
    cp_len: coverpoint cv_wdlen {
      `AOU_XFER_FC_WIDTH(AOU_FC_CG)
    }
    cp_wreq: coverpoint cv_raised {
      `AOU_XFER_FC_RAISED(AOU_FC_CG)
    }
    x_rwlen: cross cp_beat, cp_len, cp_wreq;
  endgroup

  covergroup user_cg;
    cp_path: coverpoint cv_path {
      `AOU_XFER_FC_PATH(AOU_FC_CG)
    }
    cp_dir: coverpoint cv_dir {
      `AOU_XFER_FC_DIR(AOU_FC_CG)
    }
    cp_user: coverpoint cv_user {
      `AOU_XFER_FC_USER(AOU_FC_CG)
    }
    x_user: cross cp_path, cp_dir, cp_user;
  endgroup

  protected aou_fc_group fc_attr;
  protected aou_fc_group fc_excl;
  protected aou_fc_group fc_chan;
  protected aou_fc_group fc_ilv;
  protected aou_fc_group fc_width;
  protected aou_fc_group fc_split;
  protected aou_fc_group fc_mwr;
  protected aou_fc_group fc_small;
  protected aou_fc_group fc_wprog;
  protected aou_fc_group fc_wdlen;
  protected aou_fc_group fc_rwlen;
  protected aou_fc_group fc_user;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    tb_fifo = new("tb_fifo", this);
    req_fifo = new("req_fifo", this);
    sub_fifo = new("sub_fifo", this);
    attr_cg = new();
    excl_cg = new();
    chan_cg = new();
    ilv_cg = new();
    width_cg = new();
    split_cg = new();
    mwr_cg = new();
    small_cg = new();
    wprog_cg = new();
    wdlen_cg = new();
    rwlen_cg = new();
    user_cg = new();
    fc_declare();
  endfunction

  local function void fc_declare();
    aou_fc_db db = aou_fc_db::get();
    aou_fc_point p;
    bit fresh;
    fc_attr = db.group("xfer.attr_cg", fresh);
    if (fresh) begin
      p = fc_attr.cp("cp_path"); `AOU_XFER_FC_PATH(AOU_FC_REG)
      p = fc_attr.cp("cp_dir"); `AOU_XFER_FC_DIR(AOU_FC_REG)
      p = fc_attr.cp("cp_qos"); `AOU_XFER_FC_QOS(AOU_FC_REG)
      p = fc_attr.cp("cp_prot"); `AOU_XFER_FC_PROT(AOU_FC_REG)
      p = fc_attr.cp("cp_cache"); `AOU_XFER_FC_CACHE(AOU_FC_REG)
      void'(fc_attr.add_cross("x_qos", "cp_path cp_dir cp_qos"));
      void'(fc_attr.add_cross("x_prot", "cp_path cp_dir cp_prot"));
      void'(fc_attr.add_cross("x_cache", "cp_path cp_dir cp_cache"));
      fc_attr.plan("4.28 5.26", "cp_qos");
      fc_attr.plan("4.27 5.25", "cp_prot");
      fc_attr.plan("4.26 5.24", "cp_cache");
      fc_attr.plan("4.28", "x_qos", "*,wr,*");
      fc_attr.plan("5.26", "x_qos", "*,rd,*");
      fc_attr.plan("4.27", "x_prot", "*,wr,*");
      fc_attr.plan("5.25", "x_prot", "*,rd,*");
      fc_attr.plan("4.26", "x_cache", "*,wr,*");
      fc_attr.plan("5.24", "x_cache", "*,rd,*");
    end
    fc_excl = db.group("xfer.excl_cg", fresh);
    if (fresh) begin
      p = fc_excl.cp("cp_path"); `AOU_XFER_FC_PATH(AOU_FC_REG)
      p = fc_excl.cp("cp_dir"); `AOU_XFER_FC_DIR(AOU_FC_REG)
      p = fc_excl.cp("cp_resp"); `AOU_XFER_FC_EXRESP(AOU_FC_REG)
      void'(fc_excl.add_cross("x_excl", "cp_path cp_dir cp_resp"));
      fc_excl.plan("4.25", "cp_dir", "wr");
      fc_excl.plan("5.23", "cp_dir", "rd");
      fc_excl.plan("4.25 5.23", "cp_path");
      fc_excl.plan("4.25 5.23", "cp_resp");
      fc_excl.plan("4.25", "x_excl", "*,wr,*");
      fc_excl.plan("5.23", "x_excl", "*,rd,*");
    end
    fc_chan = db.group("xfer.chan_cg", fresh);
    if (fresh) begin
      p = fc_chan.cp("cp_event"); `AOU_XFER_FC_EVENT(AOU_FC_REG)
      `AOU_XFER_FC_EVENT_TAG(AOU_FC_REG)
      fc_chan.plan("4.31", "cp_event", "w_before_aw");
      fc_chan.plan("8.14", "cp_event", "m_r_interleave|rdata_msg_interleave|s_r_interleave");
    end
    fc_ilv = db.group("xfer.ilv_cg", fresh);
    if (fresh) begin
      p = fc_ilv.cp("cp_conv"); `AOU_XFER_FC_ILV_CONV(AOU_FC_REG)
      p = fc_ilv.cp("cp_subs"); `AOU_XFER_FC_ILV_SUBS(AOU_FC_REG)
      void'(fc_ilv.add_cross("x_ilv", "cp_conv cp_subs"));
      fc_ilv.plan("8.14");
    end
    fc_width = db.group("xfer.width_cg", fresh);
    if (fresh) begin
      p = fc_width.cp("cp_path"); `AOU_XFER_FC_PATH(AOU_FC_REG)
      p = fc_width.cp("cp_dir"); `AOU_XFER_FC_DIR(AOU_FC_REG)
      p = fc_width.cp("cp_dut"); `AOU_XFER_FC_WIDTH(AOU_FC_REG)
      p = fc_width.cp("cp_rem"); `AOU_XFER_FC_WIDTH(AOU_FC_REG)
      p = fc_width.cp("cp_size"); `AOU_XFER_FC_SIZE(AOU_FC_REG)
      p = fc_width.cp("cp_req"); `AOU_XFER_FC_REQ(AOU_FC_REG)
      void'(fc_width.add_cross("x_pair", "cp_dut cp_rem"));
      void'(fc_width.add_cross("x_pair_dir", "cp_path cp_dir cp_dut cp_rem"));
      void'(fc_width.add_cross("x_pair_req", "cp_path cp_dut cp_rem cp_req"));
      p = fc_width.add_cross("x_pair_size", "cp_path cp_dir cp_dut cp_rem cp_size");
      `AOU_XFER_FC_X_SIZE(AOU_FC_REG)
      // Each DUT x remote width pairing (DUT first) and the item that names it.
      foreach (WIDTH_PAIRS[i]) begin
        fc_width.plan(WIDTH_PAIR_IDS[i], "x_pair", WIDTH_PAIRS[i]);
        fc_width.plan(WIDTH_PAIR_IDS[i], "x_pair_dir", {"*,*,", WIDTH_PAIRS[i]});
        fc_width.plan(WIDTH_PAIR_IDS[i], "x_pair_req", {"*,", WIDTH_PAIRS[i], ",*"});
        fc_width.plan(WIDTH_PAIR_IDS[i], "x_pair_size", {"*,*,", WIDTH_PAIRS[i], ",*"});
      end
    end
    fc_mwr = db.group("xfer.mwr_cg", fresh);
    if (fresh) begin
      p = fc_mwr.cp("cp_dut"); `AOU_XFER_FC_WIDTH(AOU_FC_REG)
      p = fc_mwr.cp("cp_rem"); `AOU_XFER_FC_WIDTH(AOU_FC_REG)
      p = fc_mwr.cp("cp_beats"); `AOU_XFER_FC_BEATS(AOU_FC_REG)
      void'(fc_mwr.add_cross("x_mwr", "cp_dut cp_rem cp_beats"));
      foreach (WIDTH_PAIRS[i]) fc_mwr.plan(WIDTH_PAIR_IDS[i], "x_mwr", {WIDTH_PAIRS[i], ",*"});
      fc_mwr.plan("14.10", "cp_beats", "single");
      fc_mwr.plan("14.11", "cp_beats", "multi");
      fc_mwr.plan("14.10", "x_mwr", "*,*,single");
      fc_mwr.plan("14.11", "x_mwr", "*,*,multi");
      fc_mwr.plan("14.12", "x_mwr", "w256,w512|w1024,multi");
      fc_mwr.plan("14.12", "x_mwr", "w512,w1024,multi");
      fc_mwr.plan("14.13", "x_mwr", "w512|w1024,w256,multi");
      fc_mwr.plan("14.13", "x_mwr", "w1024,w512,multi");
    end
    fc_small = db.group("xfer.small_cg", fresh);
    if (fresh) begin
      p = fc_small.cp("cp_path"); `AOU_XFER_FC_PATH(AOU_FC_REG)
      p = fc_small.cp("cp_dir"); `AOU_XFER_FC_DIR(AOU_FC_REG)
      p = fc_small.cp("cp_small"); `AOU_XFER_FC_SMALL(AOU_FC_REG)
      `AOU_XFER_FC_SMALL_RARE(AOU_FC_REG)
      p = fc_small.add_cross("x_small", "cp_path cp_dir cp_small");
      `AOU_XFER_FC_X_SMALL_RARE(AOU_FC_REG)
      fc_small.plan("4.1 5.1", "cp_small");
      fc_small.plan("4.1", "x_small", "*,wr,*");
      fc_small.plan("5.1", "x_small", "*,rd,*");
    end
    fc_wprog = db.group("xfer.wprog_cg", fresh);
    if (fresh) begin
      p = fc_wprog.cp("cp_port"); `AOU_XFER_FC_PORT(AOU_FC_REG)
      p = fc_wprog.cp("cp_agg"); `AOU_XFER_FC_AGG(AOU_FC_REG)
      p = fc_wprog.cp("cp_split"); `AOU_XFER_FC_SPLITLEN(AOU_FC_REG)
      p = fc_wprog.cp("cp_aw2w"); `AOU_XFER_FC_AW2W(AOU_FC_REG)
      p = fc_wprog.cp("cp_gap"); `AOU_XFER_FC_GAP(AOU_FC_REG)
      p = fc_wprog.cp("cp_open"); `AOU_XFER_FC_OPEN(AOU_FC_REG)
      `AOU_XFER_FC_OPEN_TAG(AOU_FC_REG)
      p = fc_wprog.cp("cp_mburst"); `AOU_XFER_FC_MBURST(AOU_FC_REG)
      void'(fc_wprog.add_cross("x_aw2w", "cp_port cp_aw2w"));
      void'(fc_wprog.add_cross("x_gap", "cp_port cp_gap"));
      p = fc_wprog.add_cross("x_open", "cp_port cp_open");
      `AOU_XFER_FC_X_OPEN_TAG(AOU_FC_REG)
      p = fc_wprog.add_cross("x_m_aw2w", "cp_mburst cp_split cp_aw2w");
      `AOU_XFER_FC_X_M_AW2W_TAG(AOU_FC_REG)
      void'(fc_wprog.add_cross("x_m_gap", "cp_mburst cp_split cp_gap"));
      p = fc_wprog.add_cross("x_m_open", "cp_agg cp_split cp_open");
      `AOU_XFER_FC_X_M_OPEN_TAG(AOU_FC_REG)
      fc_wprog.plan("4.31", "x_aw2w", "s,w_first");
      // 17.2 (write aggregation): the merged bursts' W timing at the M port.
      fc_wprog.plan("17.2", "x_m_aw2w", "agg,*,*");
      fc_wprog.plan("17.2", "x_m_gap", "agg,*,*");
      fc_wprog.plan("15.2 15.3", "x_m_open", "*,short,one|two|three_up");
    end
    fc_split = db.group("xfer.split_cg", fresh);
    if (fresh) begin
      p = fc_split.cp("cp_max"); `AOU_XFER_FC_MAX_BURST(AOU_FC_REG)
      p = fc_split.cp("cp_split"); `AOU_XFER_FC_SPLIT(AOU_FC_REG)
      p = fc_split.add_cross("x_max_split", "cp_max cp_split");
      `AOU_XFER_FC_X_SPLIT(AOU_FC_REG)
    end
    fc_wdlen = db.group("xfer.wdlen_cg", fresh);
    if (fresh) begin
      p = fc_wdlen.cp("cp_port"); `AOU_XFER_FC_WIDE_PORT(AOU_FC_REG)
      p = fc_wdlen.cp("cp_beat"); `AOU_XFER_FC_NARROW_BEAT(AOU_FC_REG)
      p = fc_wdlen.cp("cp_len"); `AOU_XFER_FC_WDLEN(AOU_FC_REG)
      `AOU_XFER_FC_WDLEN_LIMIT(AOU_FC_REG)
      p = fc_wdlen.add_cross("x_wdlen", "cp_port cp_beat cp_len");
      `AOU_XFER_FC_X_WDLEN(AOU_FC_REG)
    end
    fc_rwlen = db.group("xfer.rwlen_cg", fresh);
    if (fresh) begin
      p = fc_rwlen.cp("cp_beat"); `AOU_XFER_FC_SIZE(AOU_FC_REG)
      p = fc_rwlen.cp("cp_len"); `AOU_XFER_FC_WIDTH(AOU_FC_REG)
      p = fc_rwlen.cp("cp_wreq"); `AOU_XFER_FC_RAISED(AOU_FC_REG)
      p = fc_rwlen.add_cross("x_rwlen", "cp_beat cp_len cp_wreq");
      `AOU_XFER_FC_X_RWLEN(AOU_FC_REG)
      fc_rwlen.plan("14.10 14.11", "x_rwlen");
    end
    fc_user = db.group("xfer.user_cg", fresh);
    if (fresh) begin
      p = fc_user.cp("cp_path"); `AOU_XFER_FC_PATH(AOU_FC_REG)
      p = fc_user.cp("cp_dir"); `AOU_XFER_FC_DIR(AOU_FC_REG)
      p = fc_user.cp("cp_user"); `AOU_XFER_FC_USER(AOU_FC_REG)
      void'(fc_user.add_cross("x_user", "cp_path cp_dir cp_user"));
      fc_user.plan("4.30", "x_user", "*,*,changes");
    end
  endfunction

  // p: 0 local->remote, 1 remote->local; f: the request as the far side got it.
  function void sample_attr(int p, aou_axi_txn f);
    cv_path = p;
    cv_dir = (f.dir == AOU_AXI_WR) ? 0 : 1;
    cv_qos = f.qos;
    cv_prot = f.prot;
    cv_cache = f.cache;
    attr_cg.sample();
    fc_attr.sample(cv_path, cv_dir, int'(cv_qos), int'(cv_prot), int'(cv_cache));
  endfunction

  function void sample_excl(int p, int d, bit [1:0] resp);
    cv_path = p;
    cv_dir = d;
    cv_resp = resp;
    excl_cg.sample();
    fc_excl.sample(cv_path, cv_dir, int'(cv_resp));
  endfunction

  function void sample_ev(ev_e e);
    cv_ev = int'(e);
    chan_cg.sample();
    fc_chan.sample(cv_ev);
  endfunction

  // Port r's read burst with this ID was interrupted by another ID's beats.
  protected function void sample_ilv(int r, bit [9:0] id);
    bit several;
    int conv;
    if (mshape == null) return;
    conv = mshape.read_conv(r, int'(id), several);
    if (conv < 0) return;
    cv_ilv_conv = conv;
    cv_ilv_subs = several ? 1 : 0;
    ilv_cg.sample();
    fc_ilv.sample(cv_ilv_conv, cv_ilv_subs);
  endfunction

  // One request through the remote model's splitter.
  function void sample_split(int unsigned max_burst, bit split);
    cv_max = int'(max_burst);
    cv_split = split ? 1 : 0;
    split_cg.sample();
    fc_split.sample(cv_max, cv_split);
  endfunction

  // A write the DUT sent: the wire RP, wire ID and AWSIZE of its WriteReq and
  // the data bytes of its WriteData. Counted only where the sender has a
  // choice: the shortest legal WriteData, max(AWSIZE, 256 bits), is shorter
  // than the port the write came from.
  function void sample_wdlen(int unsigned wire_rp, bit [9:0] wid, bit [2:0] size,
                             int unsigned msg_bytes);
    int x = (rp_map != null) ? rp_map.req_port(wire_rp, wid) : int'(wire_rp);
    int unsigned least = (size < 3'd5) ? 32 : (1 << size);
    if (x < 0 || x > 3 || least >= dut_bytes[x]) return;
    cv_dut = int'(dut_bytes[x]);
    cv_size = int'(size);
    // 1: shorter than the port. Everything else counts as the port's width,
    // which would include a WriteData wider than its port; none is sent today.
    cv_wdlen = (msg_bytes < dut_bytes[x]) ? 1 : 0;
    wdlen_cg.sample();
    fc_wdlen.sample(cv_dut, cv_size, cv_wdlen);
  endfunction

  // A write the remote die sends: AWSIZE, its WriteReq's size and the bytes of
  // each of its WriteData.
  function void sample_rwlen(bit [2:0] size, bit [2:0] wire_size, int unsigned msg_bytes);
    cv_size = int'(size);
    cv_wdlen = int'(msg_bytes);
    cv_raised = (wire_size != size) ? 1 : 0;
    rwlen_cg.sample();
    fc_rwlen.sample(cv_size, cv_wdlen, cv_raised);
  endfunction

  protected function void sample_user(aou_axi_txn t);
    if (t.len == 0) return;
    cv_user = 0;
    if (t.dir == AOU_AXI_WR) begin
      foreach (t.wuser[i]) if (t.wuser[i] != t.wuser[0]) cv_user = 1;
    end else begin
      foreach (t.ruser[i]) if (t.ruser[i] != t.ruser[0]) cv_user = 1;
    end
    user_cg.sample();
    fc_user.sample(cv_path, cv_dir, cv_user);
  endfunction

  // A completed request: local_side marks an S-port request (l2r), otherwise
  // a remote manager's (r2l). Aborted requests prove nothing.
  function void take_req(aou_axi_txn t);
    int unsigned own;
    if (t.aborted || t.rp > 3) return;
    cv_path = t.local_side ? 0 : 1;
    cv_dir = (t.dir == AOU_AXI_WR) ? 0 : 1;
    cv_dut = int'(dut_bytes[t.rp]);
    cv_rem = int'(rem_bytes[t.rp]);
    cv_size = int'(t.size);
    own = t.local_side ? dut_bytes[t.rp] : rem_bytes[t.rp];
    cv_req = (t.beat_bytes() < own) ? 1 : 0;
    width_cg.sample();
    fc_width.sample(cv_path, cv_dir, cv_dut, cv_rem, cv_size, cv_req);
    sample_user(t);
    if (t.size < 3'd5) begin
      small_cg.sample();
      fc_small.sample(cv_path, cv_dir, cv_size);
    end
  endfunction

  // A write burst a local subordinate took at an M port.
  function void take_sub(aou_axi_txn t);
    if (t.dir != AOU_AXI_WR || t.aborted || t.rp > 3) return;
    cv_dut = int'(dut_bytes[t.rp]);
    cv_rem = int'(rem_bytes[t.rp]);
    cv_beats = (t.len == 0) ? 0 : 1;
    mwr_cg.sample();
    fc_mwr.sample(cv_dut, cv_rem, cv_beats);
  endfunction

  function void take_tb(aou_msg m);
    aou_msg_rdata d;
    if (m.msg_type != AOU_MT_RDATA || !$cast(d, m)) return;
    if (msg_open[d.rp] && d.id != msg_id[d.rp]) sample_ev(EV_MSG_ILV);
    msg_id[d.rp] = d.id;
    msg_open[d.rp] = !d.last;
  endfunction

  // One wprog_cg sample; na where a point does not apply.
  protected function void sample_wprog(int k, int r, int aw2w, int gap, int open, int mb = 3);
    cv_port = k;
    cv_agg = 2;
    cv_splen = 3;
    if (k == 1 && rm != null) begin
      uvm_reg g = rm.get_reg_by_name($sformatf("axi_split_tr_rp%0d", r));
      int unsigned len = int'(g.get_field_by_name("max_awburstlen").get_mirrored_value()) + 1;
      cv_agg = int'(rm.aou_con0.get_field_by_name($sformatf("rp%0d_axi_aggregator_en", r))
                        .get_mirrored_value());
      cv_splen = (len < 16) ? 0 : (len == 16) ? 1 : 2;
    end
    cv_aw2w = aw2w;
    cv_gap = gap;
    cv_open = open;
    cv_mb = mb;
    wprog_cg.sample();
    fc_wprog.sample(cv_port, cv_agg, cv_splen, cv_aw2w, cv_gap, cv_open, cv_mb);
  endfunction

  static function int aw2w_bin(longint d);
    return (d <= 0) ? 1 : (d == 1) ? 2 : (d <= 3) ? 3 : (d <= 15) ? 4 : (d <= 63) ? 5 : 6;
  endfunction

  // MBURST bin of the burst whose AW port r (an M port) accepts this cycle.
  protected function int mburst_bin(int r, aou_axi_vif_t v);
    bit last;
    int agg;
    if (mshape == null) return 3;
    agg = mshape.verdict(r, 1'b0, int'(v.mon_cb.awid), v.mon_cb.awaddr, v.mon_cb.awsize,
                         v.mon_cb.awlen, last);
    return (agg < 0) ? 3 : (agg == 0) ? 0 : (agg == 1) ? 1 : 2;
  endfunction

  static function int gap_bin(int unsigned g);
    return (g == 0) ? 0 : (g == 1) ? 1 : (g <= 3) ? 2 : (g <= 15) ? 3 : 4;
  endfunction

  // One cycle of port r's write channels (k: 0 S port, 1 M port). W bursts
  // follow AW order (AXI4 A5.1), so burst j belongs to the j-th AW.
  protected function void wprog_step(int k, int r, aou_axi_vif_t v);
    bit aw = v.mon_cb.awvalid === 1'b1 && v.mon_cb.awready === 1'b1;
    bit wv = v.mon_cb.wvalid === 1'b1;
    bit wh = wv && v.mon_cb.wready === 1'b1;
    bit wl = wh && v.mon_cb.wlast === 1'b1;
    cyc[k][r]++;
    if (v.mon_cb.resetn !== 1'b1) begin
      wp[k][r].aw_cyc.delete();
      wp[k][r].vq.delete();
      wp[k][r].wl_ahead = 0;
      wp[k][r].wl_cyc = 0;
      wp[k][r].skip_aw = 0;
      wp[k][r].n_aw = 0;
      wp[k][r].n_wl = 0;
      wp[k][r].started = 1'b0;
      wp[k][r].in_burst = 1'b0;
      wp[k][r].beats = 0;
      wp[k][r].run = 0;
      wp[k][r].gmax = 0;
      return;
    end
    if (aw) begin
      int unsigned open = (wp[k][r].n_aw > wp[k][r].n_wl) ? wp[k][r].n_aw - wp[k][r].n_wl : 0;
      int mb = (k == 1) ? mburst_bin(r, v) : 3;
      sample_wprog(k, r, 7, 5, (open > 3) ? 3 : int'(open));
      wp[k][r].n_aw++;
      if (wp[k][r].wl_ahead != 0) wp[k][r].wl_ahead--;
      else wp[k][r].vq.push_back(mb);
      // A burst whose W came first is sampled at its AW, when its verdict is known.
      if (wp[k][r].skip_aw != 0) begin
        wp[k][r].skip_aw--;
        sample_wprog(k, r, 0, 5, 4, mb);
      end else wp[k][r].aw_cyc.push_back(cyc[k][r]);
    end
    if (wv && !wp[k][r].started) begin
      wp[k][r].started = 1'b1;
      if (wp[k][r].aw_cyc.size() != 0) begin
        // Counted from when the W channel was free for it: its AW, or the
        // cycle after the previous burst's WLAST if that came later.
        longint from = wp[k][r].aw_cyc.pop_front();
        if (wp[k][r].wl_cyc + 1 > from) from = wp[k][r].wl_cyc + 1;
        sample_wprog(k, r, aw2w_bin(cyc[k][r] - from), 5, 4,
                     (wp[k][r].vq.size() != 0) ? wp[k][r].vq[0] : 3);
      end
      else wp[k][r].skip_aw++;
    end
    if (wp[k][r].in_burst && !wv) wp[k][r].run++;
    if (wh) begin
      if (wp[k][r].run > wp[k][r].gmax) wp[k][r].gmax = wp[k][r].run;
      wp[k][r].run = 0;
      wp[k][r].beats++;
      wp[k][r].in_burst = !wl;
    end
    if (wl) begin
      int mb = 3;
      if (wp[k][r].vq.size() != 0) mb = wp[k][r].vq.pop_front();
      else wp[k][r].wl_ahead++;
      if (wp[k][r].beats > 1) sample_wprog(k, r, 7, gap_bin(wp[k][r].gmax), 4, mb);
      wp[k][r].n_wl++;
      wp[k][r].wl_cyc = cyc[k][r];
      wp[k][r].started = 1'b0;
      wp[k][r].beats = 0;
      wp[k][r].gmax = 0;
    end
  endfunction

  // W bursts are counted from their first beat; burst k belongs to the k-th AW.
  protected task watch_s(int r);
    int unsigned n_aw = 0;
    int unsigned n_wb = 0;
    bit in_burst = 1'b0;
    bit led = 1'b0;
    bit early = 1'b0;
    bit r_open = 1'b0;
    bit [9:0] r_id = '0;
    forever begin
      @(s_vif[r].mon_cb);
      wprog_step(0, r, s_vif[r]);
      if (s_vif[r].mon_cb.resetn !== 1'b1) begin
        n_aw = 0;
        n_wb = 0;
        in_burst = 1'b0;
        led = 1'b0;
        r_open = 1'b0;
        continue;
      end
      if (s_vif[r].mon_cb.wvalid === 1'b1 && !in_burst && !led && n_wb >= n_aw &&
          s_vif[r].mon_cb.awvalid !== 1'b1) begin
        sample_ev(EV_W_LEAD);
        led = 1'b1;
      end
      if (s_vif[r].mon_cb.wvalid === 1'b1 && s_vif[r].mon_cb.wready === 1'b1) begin
        if (!in_burst) begin
          n_wb++;
          early = 1'b0;
        end
        if (!early && n_wb > n_aw + ((s_vif[r].mon_cb.awvalid === 1'b1 &&
                                      s_vif[r].mon_cb.awready === 1'b1) ? 1 : 0)) begin
          sample_ev(EV_W_EARLY);
          early = 1'b1;
        end
        in_burst = (s_vif[r].mon_cb.wlast !== 1'b1);
        led = 1'b0;
      end
      if (s_vif[r].mon_cb.awvalid === 1'b1 && s_vif[r].mon_cb.awready === 1'b1) n_aw++;
      if (s_vif[r].mon_cb.rvalid === 1'b1 && s_vif[r].mon_cb.rready === 1'b1) begin
        if (r_open && s_vif[r].mon_cb.rid != r_id) sample_ev(EV_S_ILV);
        r_id = s_vif[r].mon_cb.rid;
        r_open = (s_vif[r].mon_cb.rlast !== 1'b1);
      end
    end
  endtask

  protected task watch_m(int r);
    bit r_open = 1'b0;
    bit [9:0] r_id = '0;
    forever begin
      @(m_vif[r].mon_cb);
      wprog_step(1, r, m_vif[r]);
      if (m_vif[r].mon_cb.resetn !== 1'b1) begin
        r_open = 1'b0;
        continue;
      end
      if (m_vif[r].mon_cb.rvalid === 1'b1 && m_vif[r].mon_cb.rready === 1'b1) begin
        if (r_open && m_vif[r].mon_cb.rid != r_id) begin
          sample_ev(EV_M_ILV);
          sample_ilv(r, r_id);
        end
        r_id = m_vif[r].mon_cb.rid;
        r_open = (m_vif[r].mon_cb.rlast !== 1'b1);
      end
    end
  endtask

  task run_phase(uvm_phase phase);
    aou_msg m;
    foreach (s_vif[r]) begin
      automatic int rr = r;
      fork watch_s(rr); join_none
    end
    foreach (m_vif[r]) begin
      automatic int rr = r;
      fork watch_m(rr); join_none
    end
    fork
      forever begin
        aou_axi_txn t;
        req_fifo.get(t);
        take_req(t);
      end
      forever begin
        aou_axi_txn t;
        sub_fifo.get(t);
        take_sub(t);
      end
    join_none
    forever begin
      tb_fifo.get(m);
      take_tb(m);
    end
  endtask
endclass
