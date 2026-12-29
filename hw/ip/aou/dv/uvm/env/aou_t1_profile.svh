// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Stimulus profiles of the T1 tests (docs/AOU_TB_ARCH.adoc, "Stimulus
// profiles"). The random choices a test makes per seed fall into knob groups,
// each with a small weights struct; a profile is one weight set per group.
// aou_t1_env_cfg::randomize_knobs() draws every group from the profile the
// test names (aou_base_test::profile, +profile=perf|default|stress); the
// test's configure() and the individual plusargs still win over the draw.
// +<group>_wts=<profile> takes one group from another profile and +feat forces
// single DUT features on or off (aou_t1_env_cfg::set_group_wts(), set_feat()).
//   perf     ideal stimulus, for throughput: every channel at full rate, a
//            matched remote die, nothing odd.
//   default  mostly the expected configuration with a small share of odd
//            cases on every group.
//   stress   odd cases common, and phases of calm, as-drawn and heavy
//            backpressure that alternate through the test (aou_t1_stim_ctl).

// FDI timing: the Adapter's pl_trdy and stand-alone stalls on the DUT's TX
// (UCIe r3.0 §10.3.2), and the remote die's flit cancels, bubbles and gaps.
typedef struct {
  bit          trdy_ideal;     // common case pl_trdy ALWAYS instead of HOLES
  int unsigned trdy_odd_pct;   // seeds with RANDOM or BURSTY pl_trdy
  int unsigned stall_pct;      // seeds with stand-alone stalls (beyond UCIe: DECISIONS.md D21)
  int unsigned cancel_pct;     // per flit the remote die sends
  int unsigned bubble_pct;
  int unsigned gap_pct;
  // seeds on which the Adapter may forward RX flits before pl_state_sts reads
  // Active, once the receiver handshake is complete (in Reset and Retrain,
  // UCIe r3.0 §10.2.7 rule 3)
  int unsigned rx_early_pct;
  // seeds on which the remote die may start the receiver handshake first: the
  // Adapter raises pl_rx_active_req before the DUT requests Active (UCIe r3.0
  // §10.2.7 rule 1, §10.2.8)
  int unsigned rx_first_pct;
} aou_t1_fdi_wts_t;

// AXI port timing of the local agents: the weights of the five timing
// profiles (aou_axi_timing_e order), the response holds while a port fills
// (per S port and channel), W before AW and R interleave (per port), and W
// held behind later AWs (per S port, aou_axi_timing::aw_ahead).
typedef struct {
  int unsigned timing[5];      // zero, random, stall, slow_sub, slow_mgr
  int unsigned fill_hold_pct;
  int unsigned w_before_aw_pct;
  int unsigned interleave_pct;
  int unsigned aw_ahead_pct;
} aou_t1_axi_wts_t;

// Remote die configuration (aou_t1_env_cfg::draw_remote()): how often each kind
// of remote die is drawn, relative to the others, and what an enabled
// asymmetric RP mapping may do. A matched remote die has as many RPs as the
// DUT, each as wide as the DUT port that sends to it (MAS 3.10.1); every other
// pairing is legal too and must work.
typedef struct {
  int unsigned matched;   // matched RP count and widths
  int unsigned width;     // the DUT's RP count, at least one RP of another width
  int unsigned fewer;     // fewer RPs than the DUT, widths matched
  int unsigned more;      // more RPs than the DUT, widths matched
  int unsigned mixed;     // another RP count and at least one RP of another width
  // An enabled mapping may merge ports onto one lane. Off: it only permutes
  // ports of equal width, so every port is alone on its lane and the remote
  // RP it reaches is as wide as the port in both directions.
  bit          merge;
  // Seeds on which the remote die announces a profile other than the Basic
  // Profile in its ActivateReq (AoU v0.8 Ch. 11; the DUT stores it in
  // PROFILE_RMT_RPn and nothing acts on it): each RP's ProfileID, Rev and Opt
  // drawn (aou_t1_env_cfg::draw_remote_profile()). Small, as it adds breadth
  // only: 5% in default, 15% in stress, none in perf; +remote_profile_pct=N
  // sets it.
  int unsigned profile_pct;
  // Seeds on which the remote die spreads its CrdtGrants with credit over
  // both halves of a flit (aou_packer_policy::grant_spread_pct), percent.
  int unsigned grant_spread;
} aou_t1_remote_wts_t;
typedef enum {
  AOU_T1_REMOTE_MATCHED, AOU_T1_REMOTE_WIDTH, AOU_T1_REMOTE_FEWER, AOU_T1_REMOTE_MORE,
  AOU_T1_REMOTE_MIXED
} aou_t1_remote_kind_e;

// Remote die response behaviour: the bound of its B and R latency (drawn per
// seed in [lat_lo, lat_hi]), WriteResp batches, a responder that serves
// requests concurrently, and writes that send WriteData ahead of the WriteReq.
// data_alt_pct: seeds on which the remote die sends WriteData and ReadData in
// turn while both wait (aou_packer_policy::data_alternate); on the others it
// sends them oldest first. Both orders are legal, so default and stress take
// each on half the seeds; perf always takes them in turn, as the DUT's TX
// does, which keeps a link full while both kinds cross.
// wreq_wide_pct, wreq_upsize_pct: seeds on which the remote die sends its
// WriteData at its bus width, or raises the WriteReq of a narrow write to its
// bus width; on the others it keeps AWSIZE and the smallest WriteData that
// holds a beat (aou_t1_rwreq_e). AoU v0.8 allows all three.
// layout_pct, credit_pct: seeds on which the remote die lays its flits out, or
// returns credit, other than the DUT does (aou_t1_layout_e, aou_t1_credit_e),
// each odd kind equally likely.
typedef struct {
  int unsigned lat_lo;
  int unsigned lat_hi;
  int unsigned wresp_batch_pct;
  int unsigned resp_fork_pct;
  int unsigned wdata_first_pct;
  int unsigned data_alt_pct;
  int unsigned wreq_wide_pct;
  int unsigned wreq_upsize_pct;
  int unsigned layout_pct;
  int unsigned credit_pct;
} aou_t1_resp_wts_t;

// How the remote die lays messages into flits (aou_t1_env_cfg::draw_layout();
// AoU v0.8 4.3 and 4.4 leave it to the sender): as the DUT does; with empty
// granules between messages taken from its queues in random order; one message
// per flit, none crossing into the next; every message longer than a drawn
// length crossing into the next flit after exactly that many granules; or
// every one of these choices drawn, with an empty flit now and then.
typedef enum {
  AOU_T1_LAYOUT_DUT, AOU_T1_LAYOUT_SPARSE, AOU_T1_LAYOUT_SINGLE, AOU_T1_LAYOUT_SPLIT,
  AOU_T1_LAYOUT_RANDOM
} aou_t1_layout_e;

// How the remote die returns credit (aou_t1_env_cfg::draw_credit(); AoU v0.8
// 6): as the DUT does; only in the flit header's MsgCredit; only in CrdtGrant
// messages; either or both, picked per flit; or as the DUT does but held for a
// drawn time after the message is consumed.
typedef enum {
  AOU_T1_CREDIT_DUT, AOU_T1_CREDIT_HDR, AOU_T1_CREDIT_GRANT, AOU_T1_CREDIT_MIXED,
  AOU_T1_CREDIT_SLOW
} aou_t1_credit_e;

// Phases of stimulus that alternate through the test (aou_t1_stim_ctl): the
// weights of calm (full rate everywhere), base (as drawn and configured) and
// heavy (backpressure on one pressure point or all), and the phase length in
// core clock cycles. All weights 0: no phases.
typedef struct {
  int unsigned calm;
  int unsigned base;
  int unsigned heavy;
  int unsigned min_cycles;
  int unsigned max_cycles;
} aou_t1_phase_wts_t;

// DUT features and the shape of random traffic (aou_t1_env_cfg::draw_features()),
// programmed while the DUT is DISABLED before the first activation and again
// after a core reset. Per RP: the splitter's MAX_AWBURSTLEN and MAX_ARBURSTLEN,
// each drawn from split_wt (weights of 0, 1, 3, 7, 15, 31, 63, 127 and 255: every
// value the register accepts, MAS 7.1), the aggregator, early response and, on
// an RP with early response, EARLY_ALWAYS_EN. Per seed: QoS arbitration, a
// DEST_RP permutation, low-power mode, the LinkReset and deactivation
// time-out values, exclusive accesses in random traffic, random bursts up to
// 256 beats (64 otherwise) and a share of requests narrower than 32 bytes.
// Each *_pct is the share of seeds (or RPs) that draw the feature away from
// its reset value. Two refine a feature already drawn: lp_off_pct, of the
// seeds that draw low-power mode, those that turn it off (TX_LP_MODE 0, the
// DUT then sends flits continuously); narrow_long_pct, of the seeds with
// bursts up to 256 beats, those whose random traffic also has narrow requests
// of 16 to 256 beats (rand_small_long_pct), the only requests longer than 128
// beats at the M port, which cut into many sub-bursts at a split of 8 to 64.
// idchk_pct: seeds that turn on the DUT's check of the remote die's response
// IDs (AXI_SLV_ID_MISMATCH_EN on every RP, MAS 7.2.2), so random traffic runs
// with the check on as well as off; a conforming remote die never trips it.
// redraw_pct: in a test that allows it (aou_t1_env_cfg::redraw_en), the share
// of the reactivations after a completed deactivation that draw the static
// configuration again (aou_t1_env_cfg::redraw_static()).
typedef struct {
  int unsigned split_wt[9];
  int unsigned agg_pct;
  int unsigned early_pct;
  int unsigned always_pct;
  int unsigned qos_pct;
  int unsigned dest_pct;
  int unsigned lp_pct;
  int unsigned tmo_pct;
  int unsigned excl_pct;
  int unsigned long_pct;
  int unsigned narrow_pct;
  int unsigned lp_off_pct;
  int unsigned narrow_long_pct;
  int unsigned idchk_pct;
  int unsigned redraw_pct;
} aou_t1_feat_wts_t;

typedef enum {AOU_T1_PROF_PERF, AOU_T1_PROF_DEFAULT, AOU_T1_PROF_STRESS} aou_t1_prof_e;

typedef struct {
  aou_t1_prof_e       id;
  aou_t1_fdi_wts_t    fdi;
  aou_t1_axi_wts_t    axi;
  aou_t1_remote_wts_t remote;
  int unsigned        rp_map_pct;   // seeds that enable the asymmetric RP mapping
  aou_t1_resp_wts_t   resp;
  aou_t1_phase_wts_t  phase;
  aou_t1_feat_wts_t   feat;
} aou_t1_profile_t;

// The remote die's named weight sets. "default": mostly matched (80%), every
// other kind drawn too; "perf": always matched, one port per lane (performance
// is measured under ideal stimulus), credit as the DUT returns it; "stress":
// the other kinds as common as matched.
function automatic aou_t1_remote_wts_t aou_t1_remote_wts(string name);
  case (name)
    "default": return '{matched: 80, width: 8, fewer: 5, more: 3, mixed: 4, merge: 1'b1,
                        profile_pct: 5, grant_spread: 10};
    "perf":    return '{matched: 100, width: 0, fewer: 0, more: 0, mixed: 0, merge: 1'b0,
                        profile_pct: 0, grant_spread: 0};
    "stress":  return '{matched: 40, width: 20, fewer: 15, more: 10, mixed: 15, merge: 1'b1,
                        profile_pct: 15, grant_spread: 30};
    default:   return '{matched: 0, width: 0, fewer: 0, more: 0, mixed: 0, merge: 1'b0,
                        profile_pct: 0, grant_spread: 0};
  endcase
endfunction

function automatic bit aou_t1_profile_known(string name);
  return name inside {"perf", "default", "stress"};
endfunction

// The named profiles. docs/AOU_TB_ARCH.adoc "Stimulus profiles" has the table of
// these weights: a change here changes it there. Stand-alone
// stalls go beyond UCIe Flit mode, so few seeds have them.
function automatic aou_t1_profile_t aou_t1_profile(string name);
  aou_t1_profile_t p;
  case (name)
    "perf": begin
      p.id = AOU_T1_PROF_PERF;
      p.fdi = '{trdy_ideal: 1'b1, trdy_odd_pct: 0, stall_pct: 0, cancel_pct: 0, bubble_pct: 0,
                gap_pct: 0, rx_early_pct: 0, rx_first_pct: 0};
      p.axi = '{timing: '{1, 0, 0, 0, 0}, fill_hold_pct: 0, w_before_aw_pct: 100,
                interleave_pct: 0, aw_ahead_pct: 0};
      p.rp_map_pct = 50;
      p.resp = '{lat_lo: 0, lat_hi: 0, wresp_batch_pct: 0, resp_fork_pct: 0, wdata_first_pct: 0,
                 data_alt_pct: 100, wreq_wide_pct: 0,
                 wreq_upsize_pct: 0, layout_pct: 0, credit_pct: 0};
      p.phase = '{calm: 0, base: 0, heavy: 0, min_cycles: 0, max_cycles: 0};
      // Throughput is measured with splits of 16 beats or more (the reset
      // value and longer, which never cut a burst shorter), every other
      // feature at its reset value.
      p.feat = '{split_wt: '{0, 0, 0, 0, 4, 1, 1, 1, 1}, agg_pct: 0, early_pct: 0,
                 always_pct: 0, qos_pct: 0, dest_pct: 0, lp_pct: 0, tmo_pct: 0, excl_pct: 0,
                 long_pct: 0, narrow_pct: 0, lp_off_pct: 0, narrow_long_pct: 0, idchk_pct: 0,
                 redraw_pct: 0};
    end
    "stress": begin
      p.id = AOU_T1_PROF_STRESS;
      p.fdi = '{trdy_ideal: 1'b0, trdy_odd_pct: 50, stall_pct: 20, cancel_pct: 20,
                bubble_pct: 20, gap_pct: 20, rx_early_pct: 50, rx_first_pct: 50};
      p.axi = '{timing: '{1, 1, 3, 2, 2}, fill_hold_pct: 30, w_before_aw_pct: 50,
                interleave_pct: 50, aw_ahead_pct: 40};
      p.rp_map_pct = 70;
      p.resp = '{lat_lo: 0, lat_hi: 60, wresp_batch_pct: 40, resp_fork_pct: 50,
                 wdata_first_pct: 15, data_alt_pct: 50,
                 wreq_wide_pct: 25, wreq_upsize_pct: 20, layout_pct: 50, credit_pct: 50};
      p.phase = '{calm: 3, base: 3, heavy: 4, min_cycles: 100, max_cycles: 1500};
      p.feat = '{split_wt: '{2, 2, 2, 2, 4, 2, 2, 1, 1}, agg_pct: 40, early_pct: 40,
                 always_pct: 50, qos_pct: 50, dest_pct: 40, lp_pct: 30, tmo_pct: 50,
                 excl_pct: 50, long_pct: 50, narrow_pct: 40, lp_off_pct: 30,
                 narrow_long_pct: 60, idchk_pct: 40, redraw_pct: 60};
    end
    default: begin
      p.id = AOU_T1_PROF_DEFAULT;
      p.fdi = '{trdy_ideal: 1'b0, trdy_odd_pct: 20, stall_pct: 5, cancel_pct: 10,
                bubble_pct: 10, gap_pct: 10, rx_early_pct: 20, rx_first_pct: 20};
      p.axi = '{timing: '{1, 1, 1, 1, 1}, fill_hold_pct: 10, w_before_aw_pct: 50,
                interleave_pct: 50, aw_ahead_pct: 15};
      p.rp_map_pct = 50;
      p.resp = '{lat_lo: 0, lat_hi: 30, wresp_batch_pct: 12, resp_fork_pct: 50,
                 wdata_first_pct: 5, data_alt_pct: 50,
                 wreq_wide_pct: 15, wreq_upsize_pct: 5, layout_pct: 10, credit_pct: 10};
      p.phase = '{calm: 0, base: 0, heavy: 0, min_cycles: 0, max_cycles: 0};
      // Half of the RPs keep the reset split of 16 beats; every other feature
      // stays at reset on most seeds.
      p.feat = '{split_wt: '{1, 1, 1, 1, 9, 1, 1, 1, 1}, agg_pct: 15, early_pct: 15,
                 always_pct: 30, qos_pct: 20, dest_pct: 15, lp_pct: 10, tmo_pct: 20,
                 excl_pct: 20, long_pct: 25, narrow_pct: 20, lp_off_pct: 12,
                 narrow_long_pct: 40, idchk_pct: 20, redraw_pct: 40};
    end
  endcase
  p.remote = aou_t1_remote_wts(name);
  return p;
endfunction

// Index drawn from weights w with the random value rnd (0 when every weight
// is 0).
function automatic int unsigned aou_t1_pick(int unsigned w[5], int unsigned rnd);
  int unsigned sum = 0;
  int unsigned d;
  foreach (w[i]) sum += w[i];
  if (sum == 0) return 0;
  d = rnd % sum;
  foreach (w[i]) begin
    if (d < w[i]) return i;
    d -= w[i];
  end
  return 0;
endfunction

// The same for nine weights (the legal split lengths).
function automatic int unsigned aou_t1_pick9(int unsigned w[9], int unsigned rnd);
  int unsigned sum = 0;
  int unsigned d;
  foreach (w[i]) sum += w[i];
  if (sum == 0) return 4;
  d = rnd % sum;
  foreach (w[i]) begin
    if (d < w[i]) return i;
    d -= w[i];
  end
  return 4;
endfunction

// The number of ActivateReq profile field shapes aou_t1_profile_fields() deals.
localparam int unsigned AOU_T1_PROFILE_SHAPES = 9;

// The ProfileID, Rev and Opt the remote die announces for one RP, of field
// shape `shape` (0 to AOU_T1_PROFILE_SHAPES - 1) with values from the random
// word rnd. Shape 0 is the Basic Profile, all three fields 0: AoU v0.8 11.1
// makes every profile field 0 when the interface initializes with the Basic
// Profile, so ProfileID 0 never comes with a non-zero Rev or Opt. Shapes 1 to 8
// cross the two classes of other ProfileID (1 to 15; 16 to 31) with a zero or
// non-zero Rev and a zero or non-zero Opt, the legal cells of
// l3.cg_act_profile x_profile, so a draw over the shapes reaches each of them
// at 1 in 9 where uniform fields made a zero Rev or Opt with a non-zero ID 1 in
// 32 or rarer.
function automatic void aou_t1_profile_fields(int unsigned shape, int unsigned rnd,
                                              output bit [4:0] id, output bit [4:0] rev,
                                              output bit [15:0] opt);
  int unsigned k = (shape == 0) ? 0 : shape - 1;
  if (shape == 0) begin
    id = 5'd0;
    rev = 5'd0;
    opt = 16'd0;
    return;
  end
  id = (k % 2 == 0) ? 5'(1 + rnd % 15) : 5'(16 + (rnd >> 4) % 16);
  rev = ((k / 2) % 2 == 0) ? 5'd0 : 5'(1 + (rnd >> 8) % 31);
  opt = (k / 4 == 0) ? 16'd0 : 16'(1 + (rnd >> 13) % 65535);
endfunction
