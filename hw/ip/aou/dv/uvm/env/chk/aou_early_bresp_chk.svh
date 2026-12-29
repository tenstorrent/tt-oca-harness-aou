// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// MAS 3.7 early write response, for local writes (DUT S port -> remote model),
// built by the env in every test whose seed or test turns early response on
// for some RP (aou_t1_env).
// FEAT-R05: with EARLY_BRESP_EN=1 a bufferable write (AWCACHE[0]=1, or any
// write with EARLY_ALWAYS_EN=1, MAS 3.7.1) that is not exclusive gets its B at
// the S port before the remote die has completed it, unless an older write with the same ID was still waiting for its B when
// it was issued (MAS 3.7.7: the early B then waits for that write). FEAT-R06:
// any other write, exclusive ones included (MAS 3.7.1), gets its B only after
// the remote die completed it. B time is its BVALID rise on the S
// port, not the handshake the manager may delay with BREADY. A B that followed
// another B back to back (BVALID held across the handshake) may have waited
// behind it, so FEAT-R05 is not judged for it. Writes pair with
// their remote completion (the remote die executing the whole WriteReq, however
// it splits it) by ID and address; stimulus keeps those unique
// among in-flight writes. A remote completion carries the wire ID, which on a
// lane the asymmetric RP mapping merges is a remapped one (MAS 3.10.5): it is
// translated back to the S port's own ID (aou_t1_rp_map_chk).
// Same-ID B order (AXI A5.2; plan 16.8): the S-port monitor gives each B to
// the oldest write of its ID still waiting for one, so each write is judged
// with the B that AXI order assigns it. An early B that overtook an older
// same-ID write still waiting for its remote completion lands on that older
// write and fails FEAT-R06 (or FEAT-R05 when it is not OKAY), and the
// scoreboard compares each BRESP. Two early Bs of one ID are both OKAY, so
// their order cannot be seen at the port and needs no check.
// Each write is judged as soon as it is paired and its BVALID rise is known;
// the checker keeps the writes still waiting for one of them, and per RP and
// ID the last write published (the same-ID ordering checks below).
// The enables are per RP and may change between traffic phases (plan 16.14,
// 16.15): the checker follows the register mirror each cycle and records each
// change, and a write is judged by its RP's setting when its AW was accepted.
// Software writes EARLY_BRESP_EN only after reading WRITE_RESP_DONE = 1 on
// the RP (MAS 3.7.8 "Enable/Disable Procedure"), but traffic need not stop:
// a write whose AW comes between that read and the register write is still
// in flight when the value changes, and the DUT applies the new value only
// once no write is awaiting its remote completion (WRITE_RESP_DONE = 1; a
// write answered early still awaits it after its B) and no AW is accepted
// (the documented deferral). The DUT's register takes the value during the
// APB write, before the mirror (updated when the write completes). From the
// setup cycle of that APB write, a write the RP accepts
// - while an earlier write of the RP is still waiting for the remote die's
//   WriteResp (L3 ap_tx_msg, rsp_imp) gets the old setting: the DUT cannot
//   have seen the RP drained yet;
// - after that, until the RP has drained (every write it accepted has had
//   its B and the remote die's WriteResp) and then +early_switch_settle slack
//   cycles (default 32, counted as for +early_err_slack below) have passed
//   with no AW, may get either setting (or any value written meanwhile):
//   where those differ for it (n_either), an OKAY B fits both, so its timing
//   (FEAT-R05/R06) is not judged here, and no such write gets the same-ID
//   order check, whatever its B. A SLVERR or DECERR B fits only the normal
//   setting (an early B is always OKAY, MAS 3.7), so it must still come after
//   the remote completion (FEAT-R06, n_either_err). The next same-ID write
//   skips only its order check against any such write (n_prev_either). The
//   settle time bounds how long the DUT takes to receive the last WriteResp
//   after the remote die sent it, a latency no document gives;
// - later gets the new setting.
// So a DUT that applies a change at once, with writes in flight, fails
// FEAT-R05 or FEAT-R06 on a write of the first kind, and one that never
// applies it on a write of the last, wherever the two settings give that
// write different B timing. A change not known to apply by the end of the
// test is reported (info). aou_t1_attr_chk (an early B's BUSER),
// aou_t1_rp_map_chk (a B before its write is sent) and aou_t1_crd_flow_chk
// ask may_be_early(), and aou_t1_early_tbl_chk asks en_applied(), so they
// too judge a write by the setting that applied to it, any of them in such a
// window, not by the mirror when its B arrives. The old-setting rule covers
// EARLY_ALWAYS_EN too, though a DUT may apply that bit at once: MAS 3.7.8 has
// software change it only while WRITE_RESP_DONE = 1, and the bench's
// sequences change it only with the RP quiet, so no write is in flight for
// the rule to judge then.
// Coverage: cg_early_switch, at each APB write that changes EARLY_BRESP_EN,
// set or clear, with 0, 1 or several writes outstanding on the RP at its
// setup cycle (awaiting their B or their remote completion, whichever is
// more), and once more when an AW is accepted while that write is in
// progress, which is when the DUT's register takes the value
// (aou_early_bresp_fc_bins.svh, plan 16.14).
// cg_early_always, at each write judged with EARLY_ALWAYS_EN set too: a
// non-bufferable one answered early, an exclusive one that was not.
// Each pairing also tells the scoreboard the write landed at the remote die,
// so a later core reset no longer counts it as possibly lost (MAS 7.3.6), and
// each remote execution releases the S-port manager's reservation of the
// write's page (aou_axi_landing).
// The scoreboard asks it which writes were answered early (aou_sb_early_resp):
// those get OKAY on B even where the remote region gives an error. A write
// that may get either setting and whose remote response is an error was
// answered early exactly when its B is OKAY; the error prediction below
// follows the same answer.
//
// Remote errors after an early response (MAS 3.7.3; interrupts-errors
// INT_EARLY_RESP_ERR; RDL WRITE_EARLY_RESPONSE_RPn). When the remote die answers
// a write that was answered early with SLVERR or DECERR (BRESP[1] set), the DUT
// sets WRITE_RESP_ERR on the write's RP, captures its AXI ID and the response
// in WRITE_RESP_ERR_ID_INFO and WRITE_RESP_ERR_TYPE_INFO, and raises
// INT_EARLY_RESP_ERR (gated by INT_EARLY_RESP_MASK); a write of 1 to
// WRITE_RESP_ERR clears all three. Each such pairing is predicted here, per RP,
// until a write of 1 to WRITE_RESP_ERR or a core reset retires it. The DUT
// receives the remote response some time after the remote die sent it, which
// the ports do not show, so a prediction younger than +early_err_slack core
// cycles (default 1000) at a clear may still set the bit after it: it is kept,
// marked cleared, as a possible captured ID and type until the next clear of
// its RP, and it is never required to be reported. It explains an interrupt
// rise while it is within the slack (with the mask clear, a late set raises
// the pin then) and, until its RP's next clear, at a clear of
// INT_EARLY_RESP_MASK after that clear: a bit it set late while the mask was
// set stays set, and the pin shows it only when software unmasks, however much
// later. Any other rise after the slack has no such cause. The pin cannot say
// which RP's bit a rise at an unmask comes from, so such a rise explained only
// by a kept error requires every RP's register read (capture_pending()).
// Those cycles are counted only while no S port refuses a B (BVALID without
// BREADY) and the active PHY's FDI is Active (pl_state_sts). The DUT takes the
// remote die's B only once the B it offers on that port has been accepted
// (MAS 3.7), and where the asymmetric RP mapping merges ports onto one lane a
// refused B on one holds the others; and outside Active (Retrain, L1,
// LinkError, a link loss) no message crosses the link. So a manager stalling
// its B channel or a link event pauses the count instead of turning a late but
// correct report into an error. The slack does not run out while the count is
// paused, however long that lasts, so an error still within it explains a
// rise of the pin all that time: a response the DUT already holds may be
// taken at any time after the pause, and a bound on the paused time would fail
// a correct late report. Limit: delays inside the remote die do not
// show at the ports and are counted, such as its credited messages held back
// (aou_base_test_seq::hold_remote_tx()) or a WriteResp queued behind a long
// backlog. A sequence that reads or clears WRITE_EARLY_RESPONSE_RPn while the
// remote die holds its responses must drain first or raise +early_err_slack;
// the bench's sequences drain before they do.
// Reads and writes are seen on the SFR's APB port on the core clock
// (aou_wdt_if, as aou_t1_irq_chk sees them), the interrupt pin there too.
//   FEAT-R07: a read of WRITE_EARLY_RESPONSE_RPn showing WRITE_RESP_ERR set
//             follows a predicted error on that RP, and its ID and type are
//             those of the latest one: a further error while WRITE_RESP_ERR is
//             set overwrites them (MAS 7.2.5). With
//             WRITE_RESP_ERR clear, ID and type read 0 ("clears when error
//             clears") and no error predicted more than the slack before the
//             read and not cleared since is missing. The latest is the one
//             whose WriteResp the remote die sent last, since the WriteResps
//             of one local port reach the DUT in the order they were sent.
//             The DUT has received every WriteResp sent more than the slack
//             before the read, so the captured error is the last of those not
//             cleared since, or one sent after it. The WriteResp of a
//             predicted error is found by its port and ID: those of one ID
//             come in the order of their writes (note_err()).
//             The checker keeps the newest 16 predicted errors per
//             RP; an older one is dropped unjudged, reported or not. Each kept
//             error that no clear followed within the slack is reported before
//             a clear that comes the slack after it, or by the end of the
//             test. Reported means WRITE_RESP_ERR read set on its RP after
//             it, or a rise of INT_EARLY_RESP_ERR after it that only its RP
//             can explain. An error older than the slack and
//             not reported is missing where the pin shows that no RP's bit is
//             set (INT_EARLY_RESP_ERR low with INT_EARLY_RESP_MASK clear, and
//             not just after an unmask): at a clear of its RP, at the write
//             that sets the mask, and at the end of the test. With the pin
//             high or the mask set it is dropped unjudged at a clear (software
//             may clear the bit without reading it) and left to the closing
//             read at the end. While the mask is set the pin shows nothing,
//             so an error predicted then is judged by the pin only once
//             software unmasks. The pin is one OR over every RP's
//             WRITE_RESP_ERR, so it proves an RP's report only when that RP is
//             the only one with an error the rise can come from (unreported
//             and not cleared, kept after a clear, or still within the
//             slack); while it stays high it proves nothing for errors
//             predicted since. Those, and every error of a rise several RPs
//             can explain, are proven per RP by the register read: the test's
//             own, or the one aou_base_test makes at the end of every test
//             with an error pending or a rise only a kept error explained.
//             That closing read first waits, bounded, until no pending
//             error is within the slack (wait_not_young()), so an error
//             predicted just before the end is judged too.
// Coverage: cg_early_err_proof, once per kept predicted error at its first proof:
// a pin rise only its RP explains, or a register read showing it; and once per
// register read that judges the latest of several errors not cleared since
// (aou_early_bresp_fc_bins.svh).
//
// Same-ID writes of mixed bufferability (MAS 3.7 "ID Ordering" and the two
// "Mixed Ordering" subsections), judged when the younger write is:
//   A non-bufferable write issued behind an older same-ID write answered
//   early whose remote die had not yet completed it gets its own response
//   (FEAT-R06 above): its B comes after its own remote completion. Its B
//   follows the older write's early B (the monitor pairs same-ID Bs in issue
//   order), so a DUT that forwarded the older write's consumed response as
//   the younger's B, or let the younger's B overtake the older's early one,
//   fails FEAT-R05 or FEAT-R06 there.
//   A bufferable write issued while an older same-ID non-bufferable write
//   was still waiting for its B: its BVALID must rise before its own remote
//   completion. It is judged only when that remote completion came more than
//   +early_held_margin S-port cycles (default 64) after the latest of the
//   older write's B handshake, the younger write's WLAST and the handshake of
//   the B the S port completed just before it, since before all three the
//   early B cannot be due (the port has one B channel: a B of another ID
//   held there by a low BREADY holds the early B behind it); the margin is a
//   bench allowance for the release, not a bound the documents set. The rule
//   depends on when the younger write's WLAST was accepted, since that is
//   when it enters the early table (MAS 3.7):
//   - FEAT-R34, held: its WLAST was accepted while the older write was still
//     waiting for its B. Its early B is held until the older write's B
//     handshake, then released without waiting for its own remote
//     completion (MAS 3.7 "Mixed Ordering, Non-Bufferable Before
//     Bufferable"). How long the release took (B-idle cycles from the older
//     write's B handshake to the BVALID rise) is logged, and the longest is
//     reported at the end; it is not judged.
//   - FEAT-R05, not held: the older write's B came at or before its WLAST,
//     so it is a plain bufferable write and the early-B rule applies.
// Coverage: cg_early_order, once per bufferable-then-non-bufferable pair and
// per held pair, and once more for a held pair whose release FEAT-R34 judges
// (aou_early_bresp_fc_bins.svh): plan 16.9
// (bufferable then non-bufferable, the older write's early B given before
// the younger was issued or not yet) and 16.10 (non-bufferable then
// bufferable, held, and its release timed by FEAT-R34).
// aou_t1_status accepts a rise of INT_EARLY_RESP_ERR only while some RP has a
// predicted error that can have set its WRITE_RESP_ERR (int_explained(): not
// cleared since, younger than the slack, or kept after a clear and the rise
// follows software clearing INT_EARLY_RESP_MASK since that clear) and reports
// any other.
// An S-port write until aou_early_bresp_chk judges it: its remote completion
// once paired, and its BVALID rise once known.
class aou_early_bresp_wr;
  aou_axi_txn s;
  aou_axi_txn r;       // null: not paired yet
  bit         held;    // an older same-ID write had no B yet when s was issued
  bit         timed;   // rise and queued are known
  time        rise;
  bit         queued;  // the B waited behind another one (BVALID held across)
  time        prev_hs; // the B handshake on its RP just before its own (0: none)
  // S-port cycles with BVALID low on its RP up to its BVALID rise and its B
  // handshake (valid with timed).
  longint unsigned rise_idle;
  longint unsigned hs_idle;
  // The write published before it with the same RP and ID (null: none, or
  // judged and dropped); cleared when this one is judged.
  aou_early_bresp_wr prev;
endclass

class aou_early_bresp_chk extends uvm_component implements aou_sb_early_resp;
  `uvm_component_utils(aou_early_bresp_chk)

  uvm_tlm_analysis_fifo #(aou_axi_txn) s_fifo;       // local manager monitor (S port)
  uvm_tlm_analysis_fifo #(aou_axi_txn) remote_fifo;  // WriteReqs the remote die executed
  uvm_analysis_imp #(aou_msg, aou_early_bresp_chk) rsp_imp;   // L3 ap_tx_msg: its WriteResps

  int unsigned n_rp = 1;
  aou_core     rm;
  aou_t1_rp_map_chk rp_map;   // wire ID -> the S port's own ID; null: the same
  aou_scoreboard sb;          // told of each landing; null: none
  aou_axi_landing landing;    // the S-port managers' writes waiting to land; null: none

  int unsigned n_early;
  int unsigned n_early_held;   // bufferable, behind an older same-ID write
  int unsigned n_normal;
  int unsigned n_either;       // accepted while a change may apply, settings differ
  int unsigned n_either_err;   // of those, error Bs checked to come after the remote completion
  int unsigned n_prev_either;  // judged, but not for order against such a same-ID predecessor
  int unsigned n_old;          // accepted before a change could apply, settings differ: old one
  int unsigned n_held_timed;   // held early Bs whose release FEAT-R34 judged
  // The most B-idle S-port cycles from an older same-ID write's B handshake to
  // a held early B's BVALID rise (a log value, not judged).
  longint held_gap_max;
  // FEAT-R34: S-port cycles the remote completion must come after the older
  // write's B (and the younger write's WLAST and the B handshake just before
  // its own) for the held early B to be judged (+early_held_margin=N).
  int unsigned early_held_margin = 64;

  // Per RP, the BVALID rise of each B not yet matched to its write, in
  // handshake order, and the S-port writes not yet matched to their rise, in
  // publication (= handshake) order: the two match one to one, in order.
  protected time         b_rise[4][$];
  protected bit          b_queued[4][$];
  protected longint unsigned b_rise_idle[4][$];
  protected longint unsigned b_hs_idle[4][$];
  protected longint unsigned b_idle[4];   // S-port cycles with BVALID low, per RP
  // Per RP, the B handshake of the write matched to its rise last (0: none
  // since the rise queues restarted).
  protected time         last_hs[4];
  // S-port clock period (0: not yet measured). One value for every RP, taken
  // from whichever RP's clock ticks first: valid while all S ports share one clock.
  protected time         clk_per = 0;
  // Per RP and S-port ID, the last write published (prev of the next one).
  protected aou_early_bresp_wr last_w[4][bit [9:0]];
  protected aou_early_bresp_wr s_ord[4][$];
  // Per RP and S-port ID, the issue and B times of the last write published:
  // same-ID Bs come in issue order (AXI), so it is the one an issue waits on.
  protected time         last_addr[4][bit [9:0]];
  protected time         last_done[4][bit [9:0]];
  protected aou_axi_vif_t vif[4];
  protected time         en_t[4][$];   // mirror changes: times and {always, enable}, per RP
  protected bit [1:0]    en_v[4][$];
  // Per RP: writes accepted and not yet given their B (pins); writes accepted
  // whose WriteResp the remote die has not yet sent; the slack count (act) when
  // the RP last had either or an AW, if it has had one since the last reset
  // (busy_seen); the windows in which a change of the
  // enables may or may not apply yet: start, end (0 while open), every
  // setting a write accepted in it may get ({always, enable} as a bit mask),
  // the setting last written, the setting before it, and the first S-port
  // cycle in it with no write awaiting the remote die's WriteResp (0: none
  // yet; a write accepted before then gets the setting before); and, while
  // an APB write that changes EARLY_BRESP_EN is in progress, its
  // cg_early_switch value for an AW accepted meanwhile (sw_on).
  protected int unsigned n_out[4];
  protected int unsigned n_rem[4];
  protected longint unsigned busy_act[4];
  protected bit          busy_seen[4];
  protected bit          sw_on[4];
  protected int          sw_aw[4];
  protected time         und_t0[4][$];
  protected time         und_t1[4][$];
  protected bit [3:0]    und_set[4][$];
  protected bit [1:0]    und_new[4][$];
  protected bit [1:0]    und_old[4][$];
  protected time         und_idle[4][$];
  // Slack cycles (act) after the RP's last write completed at the remote die
  // before a change is taken as applied (+early_switch_settle). It bounds the
  // DUT's delay in receiving that WriteResp, which no document gives.
  longint unsigned       switch_settle = 32;
  protected uvm_reg_field f_en[4];
  protected uvm_reg_field f_alw[4];

  protected aou_early_bresp_wr s_q[string][$];
  protected aou_axi_txn r_q[string][$];

  // Remote errors of writes answered early (FEAT-R07), per RP, oldest first.
  typedef struct packed {
    bit [9:0]        id;
    bit [1:0]        resp;
    bit [63:0]       cyc;      // core cycle of the prediction
    bit [63:0]       act;      // slack count (act) at the prediction
    bit              seen;     // reported: lone cause of a pin rise, status read set
    bit              proven;   // shown by a pin rise or a status read (coverage)
    bit              cleared;  // a clear of its RP came after it, within the slack
    bit              free;     // predicted while the env flushed a reset: not required
    bit [31:0]       n;        // the prediction's number, from 1
    bit [31:0]       sent;     // its WriteResp's place among the error WriteResps (0: not sent)
    bit [63:0]       sent_act; // slack count when that WriteResp was sent
  } err_t;
  // Per RP; older ones are dropped unjudged, even if not yet reported (the
  // capture keeps the last error the DUT received, which is among the newest).
  localparam int unsigned ERR_KEEP = 16;
  longint unsigned err_slack = 1000;
  int unsigned     n_err_pred;             // predictions made
  int unsigned     n_err_latest;           // reads that judged the latest of several
  // Per {local port, S-port ID}, oldest first: error writes whose WriteResp has
  // not been sent (err_t.n; 0: not answered early, so no prediction), and error
  // WriteResps sent before their write was judged. A key has at most one of
  // the two.
  typedef struct packed {
    bit [31:0] sent;
    bit [63:0] act;
  } err_rsp_t;
  protected int unsigned n_err_rsp;        // error WriteResps sent
  protected bit [31:0]   err_wait[bit [11:0]][$];
  protected err_rsp_t    err_sent[bit [11:0]][$];
  protected err_t  errs[4][$];
  protected bit    pin_q;          // INT_EARLY_RESP_ERR last cycle
  protected bit    in_flush;
  protected virtual aou_wdt_if apb;
  virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)) mb_vif;   // the active PHY's FDI; null: not watched
  protected longint unsigned cyc;      // core cycles out of reset (order)
  protected longint unsigned act;      // core cycles with no B refused and the FDI Active (slack)
  protected bit [3:0]        b_held;   // per RP: a B offered and not accepted this cycle
  protected bit [15:0]   ewr_addr[4];
  protected int unsigned pos_err, pos_id, pos_type;
  protected bit [15:0]   mask_addr;
  protected int unsigned mask_pos;
  protected bit          msk;      // INT_EARLY_RESP_MASK as software last wrote it
  protected bit          msk_rst;
  // Core cycle of the last write that cleared INT_EARLY_RESP_MASK while it was
  // set (valid with unmasked), and of each RP's last clear of WRITE_RESP_ERR.
  // The SFR writes the mask on the APB setup-cycle edge and the pin is the
  // error gated by the mask, so a rise the unmask causes is seen one core
  // cycle after the setup cycle; UNMASK_WIN adds a cycle each way for the
  // order in which this checker and aou_t1_status sample that edge.
  localparam longint unsigned UNMASK_WIN = 3;
  protected bit          unmasked;
  protected longint unsigned unmask_cyc;
  protected longint unsigned clr_cyc[4];
  // Per RP: a rise at an unmask was explained only by a kept error, so the pin
  // cannot say which RP's bit is set; the RP's WRITE_EARLY_RESPONSE must be
  // read (capture_pending()) to show it.
  protected bit [3:0]    rd_due;
  protected bit          rd_pend;
  protected int          rd_r;
  protected longint unsigned rd_cyc;
  protected longint unsigned rd_act;

  protected int cv_proof;
  covergroup cg_early_err_proof;
    cp_proof: coverpoint cv_proof {
      `AOU_EARLY_BRESP_FC_PROOF(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_proof;

  protected int cv_order;
  covergroup cg_early_order;
    cp_order: coverpoint cv_order {
      `AOU_EARLY_BRESP_FC_ORDER(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_order;

  protected int cv_always;
  covergroup cg_early_always;
    cp_always: coverpoint cv_always {
      `AOU_EARLY_BRESP_FC_ALWAYS(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_always;

  protected int cv_switch;
  covergroup cg_early_switch;
    cp_switch: coverpoint cv_switch {
      `AOU_EARLY_BRESP_FC_SWITCH(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_switch;

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    s_fifo      = new("s_fifo", this);
    remote_fifo = new("remote_fifo", this);
    rsp_imp     = new("rsp_imp", this);
    cg_early_err_proof = new();
    db = aou_fc_db::get();
    fc_proof = db.group("env.cg_early_err_proof", fresh);
    if (fresh) begin
      p = fc_proof.cp("cp_proof"); `AOU_EARLY_BRESP_FC_PROOF(AOU_FC_REG)
      fc_proof.plan("16.5", "cp_proof", "pin");
      fc_proof.plan("16.5", "cp_proof", "read");
      fc_proof.plan("16.6", "cp_proof", "read_latest");
    end
    cg_early_order = new();
    fc_order = db.group("env.cg_early_order", fresh);
    if (fresh) begin
      p = fc_order.cp("cp_order"); `AOU_EARLY_BRESP_FC_ORDER(AOU_FC_REG)
      fc_order.plan("16.9", "cp_order", "buf_then_nonbuf_*");
      fc_order.plan("16.10", "cp_order", "nonbuf_then_buf_*");
    end
    cg_early_always = new();
    fc_always = db.group("env.cg_early_always", fresh);
    if (fresh) begin
      p = fc_always.cp("cp_always"); `AOU_EARLY_BRESP_FC_ALWAYS(AOU_FC_REG)
      fc_always.plan("16.24", "cp_always", "nonbuf_early");
      fc_always.plan("16.25", "cp_always", "excl_normal");
    end
    cg_early_switch = new();
    fc_switch = db.group("env.cg_early_switch", fresh);
    if (fresh) begin
      p = fc_switch.cp("cp_switch"); `AOU_EARLY_BRESP_FC_SWITCH(AOU_FC_REG)
      fc_switch.plan("16.14");
    end
  endfunction

  // RP r's error i is shown: 0 by a pin rise, 1 by a status read. Counted
  // the first time only.
  protected function void proved(int unsigned r, int unsigned i, int how);
    if (errs[r][i].proven) return;
    errs[r][i].proven = 1'b1;
    cv_proof = how;
    cg_early_err_proof.sample();
    fc_proof.sample(cv_proof);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    for (int unsigned r = 0; r < n_rp; r++)
      if (!uvm_config_db#(aou_axi_vif_t)::get(this, "", $sformatf("s_axi%0d", r), vif[r]))
        `uvm_fatal(get_type_name(), $sformatf("no s_axi%0d interface", r))
    if (!uvm_config_db #(virtual aou_wdt_if)::get(this, "", "wdt", apb))
      `uvm_fatal(get_type_name(), "no aou_wdt_if under config_db key wdt")
    void'($value$plusargs("early_err_slack=%d", err_slack));
    void'($value$plusargs("early_switch_settle=%d", switch_settle));
    void'($value$plusargs("early_held_margin=%d", early_held_margin));
  endfunction

  // The enables' mirror fields (the env sets rm in its connect_phase, which
  // runs after this component's).
  function void start_of_simulation_phase(uvm_phase phase);
    super.start_of_simulation_phase(phase);
    for (int unsigned r = 0; r < n_rp; r++) begin
      uvm_reg g = rm.get_reg_by_name($sformatf("write_early_response_rp%0d", r));
      f_en[r] = g.get_field_by_name("early_bresp_en");
      f_alw[r] = g.get_field_by_name("early_always_en");
      ewr_addr[r] = 16'(g.get_offset());
      pos_err = g.get_field_by_name("write_resp_err").get_lsb_pos();
      pos_id = g.get_field_by_name("write_resp_err_id_info").get_lsb_pos();
      pos_type = g.get_field_by_name("write_resp_err_type_info").get_lsb_pos();
    end
    begin
      uvm_reg m = rm.get_reg_by_name("aou_interrupt_mask");
      uvm_reg_field f = m.get_field_by_name("int_early_resp_mask");
      mask_addr = 16'(m.get_offset());
      mask_pos = f.get_lsb_pos();
      msk_rst = f.get_reset() != 0;
      msk = msk_rst;
    end
  endfunction

  // aou_sb_early_resp: the scoreboard's question, at the write's B.
  // Accepted where either setting may apply (either()), a write whose remote
  // response is an error was answered early exactly when its B is OKAY.
  virtual function bit answered_early(aou_axi_txn t);
    return either(t) ? t.bresp == AOU_AXI_OKAY : expect_early(t);
  endfunction

  // A prediction still within the slack: the DUT may not have its response yet.
  protected function bit young(err_t e);
    return e.act + err_slack > act;
  endfunction

  // A predicted error can have set some RP's WRITE_RESP_ERR and the pin can
  // show it now: no clear of its RP since, or still within the slack, or kept
  // after a clear and software has just cleared INT_EARLY_RESP_MASK after that
  // clear (the bit it set late while masked stays set and shows only at the
  // unmask). A kept error older than the slack explains no other rise: with
  // the mask clear, its late set raised the pin while it was young. A rise of
  // INT_EARLY_RESP_ERR is then explained (aou_t1_status). A rise explained
  // only by a kept error may come from any RP's bit, set with no remote error
  // behind it, so every RP's register read is then required to judge it.
  function bit int_explained();
    bit at_unmask = unmasked && cyc <= unmask_cyc + UNMASK_WIN;
    bit kept = 1'b0;
    for (int unsigned r = 0; r < n_rp; r++)
      foreach (errs[r][i]) begin
        err_t e = errs[r][i];
        if ((!e.cleared && !e.free) || young(e)) return 1'b1;
        if (e.cleared && at_unmask && clr_cyc[r] < unmask_cyc) kept = 1'b1;
      end
    if (kept) rd_due = 4'((1 << n_rp) - 1);
    return kept;
  endfunction

  // A remote error of a write answered early is predicted and no clear of its
  // RP has come since, or an RP has not been read since a rise only a kept
  // error explained: reading every RP's WRITE_EARLY_RESPONSE now lets the
  // checker judge the status and capture fields (aou_base_test does at the
  // end of every test).
  function bit capture_pending();
    if (rd_due != '0) return 1'b1;
    for (int unsigned r = 0; r < n_rp; r++)
      foreach (errs[r][i]) if (!errs[r][i].cleared && !errs[r][i].free) return 1'b1;
    return 1'b0;
  endfunction

  // Counted core cycles until no predicted error that no clear has followed
  // is within the slack any more (0: none is), counted from its WriteResp too
  // once that is sent, so that a read then also judges which one is captured.
  function longint unsigned young_left();
    longint unsigned n = 0;
    for (int unsigned r = 0; r < n_rp; r++)
      foreach (errs[r][i]) begin
        err_t e = errs[r][i];
        longint unsigned due = ((e.sent_act > e.act) ? e.sent_act : e.act) + err_slack;
        if (e.cleared || e.free || due <= act) continue;
        if (due - act > n) n = due - act;
      end
    return n;
  endfunction

  // Before the closing register read: a read of 0 judges only the errors
  // older than the slack, so wait until no error that no clear has followed
  // is within it, at most 4 slacks of core cycles. The count pauses while an
  // S port refuses a B or the FDI is not Active (a test may end with the link
  // down), and new errors may be predicted during the wait, so it may not get
  // there: the errors still within the slack are then left unjudged, as the
  // message says. A core reset drops them; the wait then ends with the current
  // chunk, at most one slack later, and if the reset is released by then the
  // reads still run, with nothing pending.
  task wait_not_young();
    longint unsigned limit = 4 * err_slack;
    longint unsigned waited = 0;
    longint unsigned n = young_left();
    while (n != 0 && waited < limit) begin
      if (n > limit - waited) n = limit - waited;
      repeat (32'(n)) @(apb.mon_cb);
      waited += n;
      n = young_left();
    end
    if (n != 0)
      `uvm_info(get_type_name(), $sformatf({"closing read after %0d core cycles with remote ",
          "errors still within the slack (the count paused or new errors kept arriving); ",
          "those are not judged"}, waited), UVM_LOW)
  endtask

  // The remote die answered s, a write answered early, with r's error.
  protected function void predict(aou_axi_txn s, aou_axi_txn r);
    err_t e;
    e.id = s.id;
    e.resp = r.bresp;
    e.cyc = cyc;
    e.act = act;
    e.seen = 1'b0;
    e.proven = 1'b0;
    e.cleared = 1'b0;
    e.free = in_flush;
    e.n = n_err_pred + 1;
    e.sent = 0;
    e.sent_act = 0;
    if (errs[s.rp].size() >= ERR_KEEP) void'(errs[s.rp].pop_front());   // unjudged
    errs[s.rp].push_back(e);
    n_err_pred++;
    `uvm_info(get_type_name(), $sformatf(
        "RP%0d write ID %0h answered early got %0d from the remote die: INT_EARLY_RESP_ERR due",
        s.rp, s.id, r.bresp), UVM_MEDIUM)
  endfunction

  // Write s's remote response is an error (n: its prediction, 0 for a write
  // that was not answered early): match it to its WriteResp, sent already or
  // still to come.
  protected function void note_err(aou_axi_txn s, bit [31:0] n);
    bit [11:0] k = {2'(s.rp), s.id};
    if (err_sent.exists(k)) begin
      err_rsp_t p = err_sent[k].pop_front();
      if (err_sent[k].size() == 0) err_sent.delete(k);
      err_is_sent(s.rp, n, p);
    end else begin
      err_wait[k].push_back(n);
    end
  endfunction

  // The remote die sent an error WriteResp for port x's write with S-port ID id.
  protected function void note_err_rsp(int unsigned x, bit [9:0] id);
    bit [11:0] k = {2'(x), id};
    err_rsp_t p;
    p.sent = ++n_err_rsp;
    p.act = act;
    if (err_wait.exists(k)) begin
      bit [31:0] n = err_wait[k].pop_front();
      if (err_wait[k].size() == 0) err_wait.delete(k);
      err_is_sent(x, n, p);
    end else begin
      err_sent[k].push_back(p);
    end
  endfunction

  protected function void err_is_sent(int unsigned r, bit [31:0] n, err_rsp_t p);
    if (n == 0) return;
    foreach (errs[r][i])
      if (errs[r][i].n == n) begin
        errs[r][i].sent = p.sent;
        errs[r][i].sent_act = p.act;
      end
  endfunction

  protected function string err_str(err_t e);
    return $sformatf("ID %0h response %0d at core cycle %0d", e.id, e.resp, e.cyc);
  endfunction

  protected function void missed(int unsigned r, err_t e, string when);
    `AOU_UJ_RULE_ERROR("FEAT-R07", AOU_UJ_S, r, $sformatf(
        {"FEAT-R07: RP%0d remote error of a write answered ",
        "early (%s) was never reported (INT_EARLY_RESP_ERR low, WRITE_RESP_ERR not read set) ",
        "%s"}, r, err_str(e), when))
  endfunction

  // A read of RP r's WRITE_EARLY_RESPONSE returned d (sampled at rd_cyc).
  protected function void judge_read(int unsigned r, bit [31:0] d);
    bit set = d[pos_err];
    bit [9:0] id = d[pos_id +: 10];
    bit [1:0] ty = d[pos_type +: 2];
    bit any = 1'b0;
    bit match = 1'b0;
    bit [31:0] last = 0;       // the last error not cleared since that the DUT must have received
    int unsigned n_live = 0;   // the errors not cleared since that it must have received
    string all = "";
    rd_due[r] = 1'b0;
    if (!aou_unjudged::off(AOU_UJ_S, r)) aou_rule_log::check("FEAT-R07", get_type_name());
    if (set) begin
      foreach (errs[r][i]) begin
        err_t e = errs[r][i];
        if (e.cleared || e.free || e.cyc > rd_cyc || e.sent == 0 ||
            e.sent_act + err_slack > rd_act) continue;
        n_live++;
        if (e.sent > last) last = e.sent;
      end
      foreach (errs[r][i]) begin
        if (errs[r][i].cyc > rd_cyc) continue;
        any = 1'b1;
        errs[r][i].seen = 1'b1;
        proved(r, i, 1);
        if (errs[r][i].sent != 0 && errs[r][i].sent < last) continue;   // overwritten since
        if (errs[r][i].id == id && errs[r][i].resp == ty) match = 1'b1;
        all = {all, " ", err_str(errs[r][i])};
      end
      if (!any)
        `AOU_UJ_RULE_ERROR("FEAT-R07", AOU_UJ_S, r, $sformatf(
            {"FEAT-R07: RP%0d WRITE_RESP_ERR reads 1 (ID %0h ",
            "type %0d) with no remote error of a write answered early since the last clear"},
            r, id, ty))
      else if (!match)
        `AOU_UJ_RULE_ERROR("FEAT-R07", AOU_UJ_S, r, $sformatf(
            {"FEAT-R07: RP%0d captures ID %0h type %0d, not the latest remote error of a write ",
            "answered early since the last clear, which is one of:%s"}, r, id, ty, all))
      else if (n_live > 1) begin
        n_err_latest++;
        cv_proof = 2;
        cg_early_err_proof.sample();
        fc_proof.sample(cv_proof);
      end
      return;
    end
    if (id != 0 || ty != 0)
      `AOU_UJ_RULE_ERROR("FEAT-R07", AOU_UJ_S, r, $sformatf(
          {"FEAT-R07: RP%0d WRITE_RESP_ERR reads 0 with ID %0h ",
          "type %0d captured (they clear with the error)"}, r, id, ty))
    foreach (errs[r][i]) begin
      if (errs[r][i].cleared || errs[r][i].free || errs[r][i].act + err_slack > rd_act) continue;
      `AOU_UJ_RULE_ERROR("FEAT-R07", AOU_UJ_S, r, $sformatf(
          {"FEAT-R07: RP%0d WRITE_RESP_ERR reads 0 %0d core ",
          "cycles (counted: no B refused, FDI Active) after the remote error of a write ",
          "answered early (%s), with no clear since"}, r, rd_act - errs[r][i].act,
          err_str(errs[r][i])))
      errs[r][i].cleared = 1'b1;   // reported once
    end
  endfunction

  // A write of d to APB address a, in its setup cycle (the SFR acts on this edge).
  protected function void on_write(bit [15:0] a, bit [31:0] d);
    err_t keep[$];
    bit   can_judge;
    if (a == mask_addr) begin
      if (msk && !d[mask_pos]) begin
        unmasked = 1'b1;
        unmask_cyc = cyc;
      end
      // Set now: from here the pin shows nothing until an unmask. An error
      // older than the slack and not reported is missing if the pin shows no
      // RP's bit set just before; reported once, it is dropped.
      if (!msk && d[mask_pos] && pin_shows())
        for (int unsigned r = 0; r < n_rp; r++) begin
          keep.delete();
          foreach (errs[r][i]) begin
            err_t e = errs[r][i];
            if (young(e) || e.seen || e.cleared || e.free) keep.push_back(e);
            else missed(r, e, "before software set INT_EARLY_RESP_MASK");
          end
          errs[r] = keep;
        end
      msk = d[mask_pos];
    end
    can_judge = pin_shows();
    for (int unsigned r = 0; r < n_rp; r++) begin
      if (a == ewr_addr[r]) en_write(r, d);
      if (a != ewr_addr[r] || !d[pos_err]) continue;
      keep.delete();
      clr_cyc[r] = cyc;
      // A young one may set the bit after this clear: kept, not required. An
      // older one not reported is missing if the pin shows no RP's bit set;
      // otherwise software cleared it unread, and it is dropped unjudged.
      foreach (errs[r][i]) begin
        err_t e = errs[r][i];
        if (young(e)) begin
          e.cleared = 1'b1;
          keep.push_back(e);
        end else if (!e.seen && !e.free && !e.cleared) begin
          if (can_judge) missed(r, e, "before software cleared WRITE_RESP_ERR");
          else
            `uvm_info(get_type_name(), $sformatf({"RP%0d remote error (%s) cleared unread with ",
                "INT_EARLY_RESP_ERR %s: not judged"}, r, err_str(e),
                msk ? string'("masked") : string'("high")), UVM_MEDIUM)
        end
      end
      errs[r] = keep;
    end
  endfunction

  // The pin can show that no RP's WRITE_RESP_ERR is set: it is low with the
  // mask clear, and not just after an unmask (it shows the bits a cycle later).
  protected function bit pin_shows();
    return !pin_q && !msk && !(unmasked && cyc <= unmask_cyc + UNMASK_WIN);
  endfunction

  // INT_EARLY_RESP_ERR rose with the mask clear. Unless the mask was set
  // just before, no RP's WRITE_RESP_ERR was set, so the rise comes from an RP
  // with an error predicted before it that is unreported and not cleared,
  // still within the slack, or kept after a clear (it may have set the bit
  // after that clear, shown only now that software unmasked). When only one
  // RP has such errors, its errors predicted so far are reported (the bit is
  // sticky); with several, the pin cannot say which, and the register reads
  // decide. A reported error not cleared since may mean its RP's bit is set
  // and the rise only followed the mask's clear: the rise then proves nothing.
  protected function void pin_rise();
    int cause = -1;
    for (int unsigned r = 0; r < n_rp; r++)
      foreach (errs[r][i]) if (errs[r][i].seen && !errs[r][i].cleared) return;
    for (int unsigned r = 0; r < n_rp; r++)
      foreach (errs[r][i]) begin
        err_t e = errs[r][i];
        if (e.cyc >= cyc || !(!e.seen || e.cleared || young(e))) continue;
        if (cause >= 0 && cause != int'(r)) return;
        cause = int'(r);
      end
    if (cause < 0) return;
    foreach (errs[cause][i])
      if (errs[cause][i].cyc < cyc) begin
        errs[cause][i].seen = 1'b1;
        proved(cause, i, 0);
      end
  endfunction

  // The active PHY's FDI is Active: messages cross the link.
  protected function bit fdi_active();
    return mb_vif == null || mb_vif.mon_cb.pl_state_sts == ucie_fdi_pkg::FDI_STS_ACTIVE;
  endfunction

  // The SFR's APB port and INT_EARLY_RESP_ERR (aou_wdt_if.ints, in
  // aou_t1_status::sample() order), every core cycle.
  task watch_apb();
    forever begin
      @(apb.mon_cb);
      cyc++;
      if (b_held == '0 && fdi_active()) act++;
      if (apb.mon_cb.core_rst_n !== 1'b1) begin
        // The core reset clears the status, and the writes in flight are lost.
        foreach (errs[r]) errs[r].delete();
        err_wait.delete();
        err_sent.delete();
        msk = msk_rst;
        unmasked = 1'b0;
        rd_due = '0;
        rd_pend = 1'b0;
        pin_q = 1'b0;
        continue;
      end
      if (apb.mon_cb.ints[aou_t1_status::INT_EARLY_RESP] === 1'b1 && !pin_q && !msk) pin_rise();
      pin_q = apb.mon_cb.ints[aou_t1_status::INT_EARLY_RESP] === 1'b1;
      if (apb.mon_cb.psel === 1'b1 && apb.mon_cb.penable === 1'b1 &&
          apb.mon_cb.pready === 1'b1)
        for (int unsigned r = 0; r < n_rp; r++)
          if (apb.mon_cb.paddr == ewr_addr[r]) sw_on[r] = 1'b0;
      if (rd_pend && apb.mon_cb.psel === 1'b1 && apb.mon_cb.penable === 1'b1 &&
          apb.mon_cb.pready === 1'b1) begin
        rd_pend = 1'b0;
        judge_read(rd_r, apb.mon_cb.prdata);
      end
      if (apb.mon_cb.psel === 1'b1 && apb.mon_cb.penable === 1'b0) begin
        if (apb.mon_cb.pwrite === 1'b1) begin
          on_write(apb.mon_cb.paddr, apb.mon_cb.pwdata);
        end else begin
          for (int unsigned r = 0; r < n_rp; r++)
            if (apb.mon_cb.paddr == ewr_addr[r]) begin
              rd_pend = 1'b1;
              rd_r = r;
              rd_cyc = cyc;
              rd_act = act;
            end
        end
      end
    end
  endtask

  // {EARLY_ALWAYS_EN, EARLY_BRESP_EN} of RP r for writes accepted at t.
  function bit [1:0] en_at(int unsigned r, time t);
    bit [1:0] v = '0;
    foreach (en_t[r][i]) if (en_t[r][i] <= t) v = en_v[r][i];
    return v;
  endfunction

  protected function bit und_open(int unsigned r);
    return und_t1[r].size() != 0 && und_t1[r][$] == 0;
  endfunction

  protected function void switch_cov(int v);
    cv_switch = v;
    cg_early_switch.sample();
    fc_switch.sample(cv_switch);
  endfunction

  // Software writes d to RP r's WRITE_EARLY_RESPONSE register (setup cycle).
  // The DUT's register takes the value during this APB write and the mirror
  // only once it completes, so a window in which the change may or may not
  // apply opens here (header); follow() closes it.
  protected function void en_write(int unsigned r, bit [31:0] d);
    bit [1:0] nv = {d[f_alw[r].get_lsb_pos()], d[f_en[r].get_lsb_pos()]};
    bit [1:0] cur;
    int unsigned busy;
    if (en_v[r].size() == 0) return;
    cur = und_open(r) ? und_new[r][$] : en_v[r][$];
    if (nv == cur) return;
    if (und_open(r)) begin
      und_set[r][$][nv] = 1'b1;
      und_new[r][$] = nv;
    end else begin
      bit [3:0] m = '0;
      m[cur] = 1'b1;
      m[nv] = 1'b1;
      und_t0[r].push_back($time);
      und_t1[r].push_back(0);
      und_set[r].push_back(m);
      und_new[r].push_back(nv);
      und_old[r].push_back(cur);
      und_idle[r].push_back((n_rem[r] == 0) ? $time : 0);
    end
    if (nv[0] == cur[0]) return;
    // Writes outstanding: awaiting their B, or their remote completion (with
    // early response on, a write answered early still awaits the latter).
    busy = (n_rem[r] > n_out[r]) ? n_rem[r] : n_out[r];
    switch_cov((nv[0] ? 0 : 4) + ((busy > 2) ? 2 : int'(busy)));
    sw_on[r] = 1'b1;
    sw_aw[r] = nv[0] ? 3 : 7;
  endfunction

  // Records a change of RP r's enables in the mirror, once per S-port cycle,
  // with aw set when an AW is accepted in this cycle. An open window closes
  // once the mirror shows the setting last written, no write accepted on the
  // RP is still waiting for its B or for the remote die's WriteResp, and
  // switch_settle slack cycles (act) have passed since the last of them
  // completed with no AW accepted (with a settle of 0, at the first cycle the
  // RP is drained and accepts no AW): the DUT applies the change only with no
  // write awaiting its remote completion (WRITE_RESP_DONE = 1, MAS 3.7.8), and
  // it receives that WriteResp some time after the remote die sent it. Before
  // this cycle's AW is counted, it also records the first cycle in the window
  // with no write awaiting the remote die's WriteResp: until then the DUT has
  // not drained, so it keeps the old setting.
  protected function void follow(int unsigned r, bit aw);
    bit [1:0] v = {f_alw[r].get_mirrored_value() != 0, f_en[r].get_mirrored_value() != 0};
    bit busy = n_out[r] != 0 || n_rem[r] != 0 || aw;
    if (und_open(r) && und_idle[r][$] == 0 && n_rem[r] == 0) und_idle[r][$] = $time;
    if (busy) begin
      busy_act[r] = act;
      busy_seen[r] = 1'b1;
    end
    if (und_open(r) && v == und_new[r][$] && !busy &&
        (!busy_seen[r] || act - busy_act[r] >= switch_settle))
      und_t1[r][$] = $time;
    if (sw_on[r] && aw) begin
      switch_cov(sw_aw[r]);
      sw_on[r] = 1'b0;
    end
    if (en_v[r].size() != 0 && en_v[r][$] == v) return;
    en_t[r].push_back($time);
    en_v[r].push_back(v);
  endfunction

  // Times each B on RP r from the pins alone. A B is in progress only while
  // BVALID is high: BVALID drops without a handshake only when a reset takes
  // the B away (MAS "AXI transactions across the reset"), and that B must not
  // be recorded later as the next handshake's.
  task watch_b(int unsigned r);
    time t0;
    longint unsigned i0;
    bit  in_b = 1'b0;
    bit  hs_last = 1'b0;
    bit  queued = 1'b0;
    time t_prev = 0;
    forever begin
      @(vif[r].mon_cb);
      if (clk_per == 0 && t_prev != 0) clk_per = $time - t_prev;
      t_prev = $time;
      if (vif[r].mon_cb.resetn !== 1'b1) begin
        n_out[r] = 0;
        n_rem[r] = 0;
        busy_seen[r] = 1'b0;
      end
      follow(r, vif[r].mon_cb.awvalid === 1'b1 && vif[r].mon_cb.awready === 1'b1);
      if (vif[r].mon_cb.awvalid === 1'b1 && vif[r].mon_cb.awready === 1'b1) begin
        n_out[r]++;
        n_rem[r]++;
      end
      if (vif[r].mon_cb.bvalid === 1'b1 && vif[r].mon_cb.bready === 1'b1 && n_out[r] > 0)
        n_out[r]--;
      b_held[r] = vif[r].mon_cb.bvalid === 1'b1 && vif[r].mon_cb.bready !== 1'b1;
      if (vif[r].mon_cb.bvalid !== 1'b1) begin
        in_b = 1'b0;
        b_idle[r]++;
      end else if (!in_b) begin
        in_b = 1'b1;
        t0 = $time;
        i0 = b_idle[r];
        queued = hs_last;
      end
      hs_last = 1'b0;
      if (in_b && vif[r].mon_cb.bready === 1'b1) begin
        b_rise[r].push_back(t0);
        b_queued[r].push_back(queued);
        b_rise_idle[r].push_back(i0);
        b_hs_idle[r].push_back(b_idle[r]);
        match_rise(r);
        in_b = 1'b0;
        hs_last = 1'b1;
      end
    end
  endtask

  // Gives each S-port write of RP r its BVALID rise, in handshake order, and
  // judges those already paired. A write with no rise recorded is timed by its
  // B handshake (t_done).
  protected function void match_rise(int unsigned r);
    while (s_ord[r].size() != 0 && b_rise[r].size() != 0) begin
      aou_early_bresp_wr w = s_ord[r].pop_front();
      w.rise = b_rise[r].pop_front();
      w.queued = b_queued[r].pop_front();
      w.rise_idle = b_rise_idle[r].pop_front();
      w.hs_idle = b_hs_idle[r].pop_front();
      w.prev_hs = last_hs[r];
      last_hs[r] = w.s.t_done;
      w.timed = 1'b1;
      if (w.r != null) evaluate(w);
    end
  endfunction

  // The S port's own ID of a write (a remote completion carries the wire ID).
  function bit [9:0] s_id(aou_axi_txn t, bit is_s);
    int x;
    if (is_s || rp_map == null) return t.id;
    x = rp_map.req_port(t.rp, t.id);
    return (x >= 0) ? rp_map.orig_id(x, 1'b0, t.id) : t.id;
  endfunction

  function string key(aou_axi_txn t, bit is_s);
    return $sformatf("%0h:%0h", s_id(t, is_s), t.addr);
  endfunction

  // Enables v answer a write early: one that is bufferable or with
  // EARLY_ALWAYS_EN, and not exclusive (excl).
  static function bit early_by(bit [1:0] v, bit bufferable, bit excl);
    return v[0] && (bufferable || v[1]) && !excl;
  endfunction

  static function bit early_with(bit [1:0] v, aou_axi_txn s);
    return early_by(v, s.cache[0], s.lock);
  endfunction

  function bit expect_early(aou_axi_txn s);
    return early_with(set_at(s.rp, s.t_addr), s);
  endfunction

  // The window (follow) in which a change of RP r's enables may or may not
  // apply yet to a write accepted at t, or -1.
  protected function int und_at(int unsigned r, time t);
    foreach (und_t0[r][i])
      if (und_t0[r][i] <= t && (und_t1[r][i] == 0 || t < und_t1[r][i])) return i;
    return -1;
  endfunction

  // t is in RP r's window i before the RP first had no write awaiting the
  // remote die's WriteResp: the change does not apply yet (header).
  protected function bit und_old_at(int unsigned r, int i, time t);
    return i >= 0 && (und_idle[r][i] == 0 || t < und_idle[r][i]);
  endfunction

  // {EARLY_ALWAYS_EN, EARLY_BRESP_EN} of RP r for a write accepted at t: the
  // setting before a window's change until the RP first drained in it, else
  // the mirror's (one of the settings the window allows, see either()).
  function bit [1:0] set_at(int unsigned r, time t);
    int i = und_at(r, t);
    return und_old_at(r, i, t) ? und_old[r][i] : en_at(r, t);
  endfunction

  // Over the settings in mask m: {one answers the write early, one does not}.
  static function bit [1:0] early_of(bit [3:0] m, bit bufferable, bit excl);
    bit [1:0] o = '0;
    for (int v = 0; v < 4; v++)
      if (m[v]) o[early_by(2'(v), bufferable, excl) ? 1 : 0] = 1'b1;
    return o;
  endfunction

  // s was accepted in such a window, and the settings it may get there give
  // it different B timing.
  function bit either(aou_axi_txn s);
    int i = und_at(s.rp, s.t_addr);
    return i >= 0 && !und_old_at(s.rp, i, s.t_addr) &&
           early_of(und_set[s.rp][i], s.cache[0], s.lock) == 2'b11;
  endfunction

  // A write RP r accepted at t (AWCACHE[0]: bufferable, AWLOCK: excl) may be
  // answered early: by the setting at t, or by either setting when t is in a
  // window where a change may or may not apply yet (header). Exact outside
  // such windows. For the checkers that must know whether a B may be the
  // DUT's own (aou_t1_attr_chk, aou_t1_rp_map_chk).
  function bit may_be_early(int unsigned r, time t, bit bufferable, bit excl);
    int i;
    if (r >= 4) return 1'b0;
    if (early_by(set_at(r, t), bufferable, excl)) return 1'b1;
    i = und_at(r, t);
    return i >= 0 && !und_old_at(r, i, t) && early_of(und_set[r][i], bufferable, excl)[1];
  endfunction

  // EARLY_BRESP_EN for a write RP r accepted at t: 1 or 0, or -1 where a
  // change may or may not apply to it yet and the settings differ on it.
  // With it set the write takes an early-table entry (aou_t1_early_tbl_chk).
  function int en_applied(int unsigned r, time t);
    int i;
    bit [3:0] m;
    if (r >= 4) return 0;
    i = und_at(r, t);
    if (i < 0 || und_old_at(r, i, t)) return int'(set_at(r, t)[0]);
    m = und_set[r][i];
    if ((m[1] || m[3]) && (m[0] || m[2])) return -1;
    return int'(m[1] || m[3]);
  endfunction

  function void judge(aou_early_bresp_wr w, aou_axi_txn r);
    if (sb != null) sb.landed(w.s);
    if (r.bresp[1]) begin
      bit early = answered_early(w.s);
      if (early) predict(w.s, r);
      note_err(w.s, early ? n_err_pred : 0);
    end
    w.r = r;
    if (w.timed) evaluate(w);
  endfunction

  // The writes paired but never given a BVALID rise, timed by their B
  // handshake; then the rise queues restart (a reset, or the end of the test).
  protected function void judge_untimed();
    foreach (s_ord[r]) begin
      foreach (s_ord[r][i]) if (s_ord[r][i].r != null) evaluate(s_ord[r][i]);
      s_ord[r].delete();
      b_rise[r].delete();
      b_queued[r].delete();
      b_rise_idle[r].delete();
      b_hs_idle[r].delete();
      last_hs[r] = 0;
    end
  endfunction

  protected function void evaluate(aou_early_bresp_wr w);
    aou_axi_txn s = w.s;
    aou_axi_txn r = w.r;
    time        bt = w.timed ? w.rise : s.t_done;
    // Counted in the rule ledger only while the S port is judged (aou_unjudged).
    bit         uj = aou_unjudged::off(AOU_UJ_S, s.rp);
    // Accepted where either setting may apply: an OKAY B fits both, so its
    // timing goes unjudged; no write accepted here gets the same-ID order
    // check. An error B was not answered early (an
    // early B is always OKAY, as answered_early() says), so it is the remote
    // die's own B and must come after the remote completion.
    if (either(s)) begin
      n_either++;
      if (s.bresp != AOU_AXI_OKAY) begin
        n_either_err++;
        if (!uj) aou_rule_log::check("FEAT-R06", get_type_name());
        if (!(bt > r.t_done)) begin
          `AOU_UJ_RULE_ERROR("FEAT-R06", AOU_UJ_S, s.rp, $sformatf({
              "FEAT-R06: error B (%0d) at %0t, of a write accepted while a change of the ",
              "early-response setting may apply, is not after the remote completion at %0t: %s"},
              s.bresp, bt, r.t_done, s.convert2string()))
        end
      end
      w.prev = null;
      return;
    end
    // A predecessor that may have had either setting leaves only the pair's
    // ordering unjudged (mixed_order() needs its setting); this write's own B
    // timing below does not depend on it.
    if (w.prev != null && either(w.prev.s)) begin
      n_prev_either++;
      w.prev = null;
    end
    begin
      int i = und_at(s.rp, s.t_addr);
      if (und_old_at(s.rp, i, s.t_addr) && early_of(und_set[s.rp][i], s.cache[0], s.lock) == 2'b11)
        n_old++;
    end
    if (w.prev != null) mixed_order(w, w.prev);
    w.prev = null;
    if (expect_early(s) && (w.held || (w.timed && w.queued))) begin
      n_early_held++;
      if (!uj) aou_rule_log::check("FEAT-R05", get_type_name());
      if (s.bresp != AOU_AXI_OKAY) begin
        `AOU_UJ_RULE_ERROR("FEAT-R05", AOU_UJ_S, s.rp, $sformatf(
            "FEAT-R05: early B is %0d, not OKAY: %s", s.bresp, s.convert2string()))
      end
    end else if (expect_early(s)) begin
      n_early++;
      if (!uj) aou_rule_log::check("FEAT-R05", get_type_name());
      if (!(bt < r.t_done)) begin
        `AOU_UJ_RULE_ERROR("FEAT-R05", AOU_UJ_S, s.rp, $sformatf(
            "FEAT-R05: bufferable write's B at %0t is not before the remote completion at %0t: %s",
            bt, r.t_done, s.convert2string()))
      end else if (!uj && !s.cache[0]) sample_always(0);
      if (s.bresp != AOU_AXI_OKAY) begin
        `AOU_UJ_RULE_ERROR("FEAT-R05", AOU_UJ_S, s.rp, $sformatf(
            "FEAT-R05: early B is %0d, not OKAY: %s", s.bresp, s.convert2string()))
      end
    end else begin
      n_normal++;
      if (!uj) aou_rule_log::check("FEAT-R06", get_type_name());
      if (!(bt > r.t_done)) begin
        `AOU_UJ_RULE_ERROR("FEAT-R06", AOU_UJ_S, s.rp, $sformatf(
            "FEAT-R06: write's B at %0t is not after the remote completion at %0t: %s",
            bt, r.t_done, s.convert2string()))
      end else if (!uj && s.lock && set_at(s.rp, s.t_addr) == 2'b11) sample_always(1);
    end
  endfunction

  protected function void sample_always(int v);
    cv_always = v;
    cg_early_always.sample();
    fc_always.sample(cv_always);
  endfunction

  protected function void sample_order(int v);
    cv_order = v;
    cg_early_order.sample();
    fc_order.sample(cv_order);
  endfunction

  // w was issued after p, the write before it with its RP and ID (see the
  // header: plan 16.9 and 16.10, FEAT-R34). Early response must be on for w's
  // RP; p's B handshake is p.s.t_done.
  protected function void mixed_order(aou_early_bresp_wr w, aou_early_bresp_wr p);
    aou_axi_txn s = w.s;
    bit [1:0] v = set_at(s.rp, s.t_addr);
    bit [1:0] p_en = set_at(p.s.rp, p.s.t_addr);
    bit p_early = expect_early(p.s);
    bit w_early = expect_early(s);
    // Neither judged nor sampled on an S port a test has given up on until its
    // reset (aou_unjudged); the per-ID history goes at that reset (reset_flush).
    if (!v[0] || aou_unjudged::off(AOU_UJ_S, s.rp)) return;
    if (p_early && !w_early && !s.lock) begin
      // p not yet completed at the remote die when w was issued (p.r null:
      // its completion is still to come, so after w's AW).
      if (p.r != null && p.r.t_done <= s.t_addr) return;
      sample_order(p.s.t_done < s.t_addr ? 0 : 1);
    end else if (!p_early && !p.s.lock && p_en[0] && w_early && w.held) begin
      // p is a non-exclusive write issued with early response on but not
      // answered early: a non-bufferable write (MAS 3.7). An exclusive p, or
      // one issued with early response off, is neither judged nor sampled.
      // w enters the early table at its WLAST (MAS 3.7, write-outstanding
      // queue), so the DUT holds w's early B behind p only when p's B
      // handshake came after w's last W beat (held). When p's B came at or
      // before w's WLAST, w is a plain bufferable write: the same judgement
      // applies, but it is the early-B rule (FEAT-R05), and the pair is not
      // covered as held.
      longint gap;
      time     due;
      bit      held = s.t_w.size() > 0 && p.s.t_done > s.t_w[s.t_w.size() - 1];
      if (held) sample_order(2);
      // Judged only with both B timings and w's own remote completion known,
      // and that completion more than the margin after the older write's B,
      // w's WLAST and the B handshake just before w's own (header).
      if (!w.timed || !p.timed || s.t_w.size() == 0 || clk_per == 0) return;
      due = p.s.t_done > s.t_w[s.t_w.size() - 1] ? p.s.t_done : s.t_w[s.t_w.size() - 1];
      if (w.prev_hs > due) due = w.prev_hs;
      if (!(w.r.t_done > due + early_held_margin * clk_per)) return;
      if (!held) begin
        aou_rule_log::check("FEAT-R05", get_type_name());
        if (!(w.rise < w.r.t_done)) begin
          `AOU_UJ_RULE_ERROR("FEAT-R05", AOU_UJ_S, s.rp, $sformatf({"FEAT-R05: early B of a ",
              "bufferable write behind an older same-ID non-bufferable write (B at %0t, by ",
              "this write's WLAST) rose at %0t, not before its own remote completion at %0t: %s"},
              p.s.t_done, w.rise, w.r.t_done, s.convert2string()))
        end
        return;
      end
      gap = longint'(w.rise_idle) - longint'(p.hs_idle);
      n_held_timed++;
      if (n_held_timed == 1 || gap > held_gap_max) held_gap_max = gap;
      sample_order(3);
      `uvm_info(get_type_name(), $sformatf(
          "RP%0d ID %0h held early B rose %0d B-idle cycles after the older write's B", s.rp,
          s.id, gap), UVM_HIGH)
      aou_rule_log::check("FEAT-R34", get_type_name());
      if (!(w.rise < w.r.t_done)) begin
        `AOU_UJ_RULE_ERROR("FEAT-R34", AOU_UJ_S, s.rp, $sformatf({"FEAT-R34: early B of a ",
            "bufferable write held behind an older same-ID non-bufferable write (B at %0t) ",
            "rose at %0t, not before its own remote completion at %0t: %s"}, p.s.t_done, w.rise,
            w.r.t_done, s.convert2string()))
      end
    end
  endfunction

  // Reset contract: the pairs found so far are judged, and writes still in
  // flight are dropped with the core (the B order restarts). Called before
  // rp_map's reset_flush, so remote completions still queued here translate
  // their IDs with the mapping they were sent under.
  function void reset_flush();
    aou_axi_txn t;
    if (landing != null) landing.clear();
    // Errors paired now may have been lost with the reset: predicted, not required.
    in_flush = 1'b1;
    while (s_fifo.try_get(t)) take(t, 1'b1);
    while (remote_fifo.try_get(t)) take(t, 1'b0);
    in_flush = 1'b0;
    judge_untimed();
    s_q.delete();
    r_q.delete();
    err_wait.delete();
    err_sent.delete();
    foreach (last_addr[r]) begin
      last_addr[r].delete();
      last_done[r].delete();
      last_w[r].delete();
      // Writes in flight are aborted: a change waiting for them takes effect.
      n_out[r] = 0;
      n_rem[r] = 0;
      busy_seen[r] = 1'b0;
      sw_on[r] = 1'b0;
      if (und_open(r)) begin
        if (und_idle[r][$] == 0) und_idle[r][$] = $time;
        und_t1[r][$] = $time;
      end
    end
  endfunction

  // rsp_imp: a WriteResp the remote die put in a flit completes, at the
  // remote die, the oldest write of its local port still waiting for one (the
  // window's close, follow()). A stray one (a test's injected response) may
  // close a window early; the bench does not judge an RP after one anyway.
  function void write(aou_msg m);
    aou_msg_wresp b;
    int x;
    if (m.msg_type != AOU_MT_WRESP || !$cast(b, m)) return;
    x = (rp_map == null) ? int'(m.rp) : rp_map.rsp_port(int'(m.rp), b.id);
    if (x < 0 || x >= 4) return;
    if (n_rem[x] > 0) n_rem[x]--;
    busy_act[x] = act;
    busy_seen[x] = 1'b1;
    if (b.resp[1]) note_err_rsp(x, (rp_map == null) ? b.id : rp_map.orig_id(x, 1'b0, b.id));
  endfunction

  // aou_t1_rp_map_chk: a write on local port x was answered by the DUT itself
  // and will never be sent, so no remote WriteResp will complete it.
  function void answered_locally(int unsigned x);
    if (x < 4 && n_rem[x] > 0) n_rem[x]--;
  endfunction

  // The remote die has executed every transaction of WriteReq t (the L4a
  // adapter calls this, whether or not it split the request): t is its
  // remote completion, on the wire RP and ID the DUT sent it with.
  function void executed(aou_axi_txn t);
    t.t_done = $time;
    if (landing != null) landing.land(s_id(t, 1'b0), t.addr);
    void'(remote_fifo.try_put(t));
  endfunction

  function void take(aou_axi_txn t, bit is_s);
    string k;
    if (t.dir != AOU_AXI_WR || t.aborted) return;
    k = key(t, is_s);
    if (is_s) begin
      aou_early_bresp_wr w = new();
      w.s = t;
      w.held = last_addr[t.rp].exists(t.id) && last_addr[t.rp][t.id] < t.t_addr &&
               last_done[t.rp][t.id] >= t.t_addr;
      if (last_w[t.rp].exists(t.id) && last_addr[t.rp][t.id] < t.t_addr)
        w.prev = last_w[t.rp][t.id];
      last_addr[t.rp][t.id] = t.t_addr;
      last_done[t.rp][t.id] = t.t_done;
      last_w[t.rp][t.id] = w;
      s_ord[t.rp].push_back(w);
      match_rise(t.rp);
      if (r_q.exists(k) && r_q[k].size() > 0) judge(w, r_q[k].pop_front());
      else s_q[k].push_back(w);
    end else begin
      if (s_q.exists(k) && s_q[k].size() > 0) judge(s_q[k].pop_front(), t);
      else r_q[k].push_back(t);
    end
  endfunction

  task run_phase(uvm_phase phase);
    aou_axi_txn t;
    for (int unsigned r = 0; r < n_rp; r++) begin
      automatic int unsigned rr = r;
      fork
        watch_b(rr);
      join_none
    end
    fork
      watch_apb();
    join_none
    fork
      forever begin s_fifo.get(t); take(t, 1'b1); end
      forever begin remote_fifo.get(t); take(t, 1'b0); end
    join
  endtask

  // The last pairings, before any check_phase: they tell the scoreboard which
  // writes landed, and it reports the rest in its own check_phase.
  function void extract_phase(uvm_phase phase);
    aou_axi_txn t;
    while (s_fifo.try_get(t)) take(t, 1'b1);
    while (remote_fifo.try_get(t)) take(t, 1'b0);
  endfunction

  function void check_phase(uvm_phase phase);
    int unsigned left_s = 0;
    int unsigned left_r = 0;
    judge_untimed();
    foreach (s_q[k]) left_s += s_q[k].size();
    foreach (r_q[k]) left_r += r_q[k].size();
    if (left_s + left_r != 0) begin
      aou_rule_log::fire("FEAT-R06", get_type_name());
      `uvm_error(get_type_name(), $sformatf(
          "FEAT-R06: %0d writes have no matching S-port B (%0d) or remote completion (%0d)",
          left_s + left_r, left_r, left_s))
    end
    // Without the closing register read (a reset or APB held at the end), the
    // pin judges only what it can show missing.
    for (int unsigned r = 0; r < n_rp; r++)
      foreach (errs[r][i]) begin
        if (errs[r][i].seen || errs[r][i].free || errs[r][i].cleared) continue;
        if (errs[r][i].act + err_slack <= act && pin_shows())
          missed(r, errs[r][i], "by the end of the test");
        else
          `uvm_info(get_type_name(), $sformatf({"RP%0d remote error (%s) not shown reported at ",
              "the end, %0d core cycles (counted: no B refused, FDI Active) after it, ",
              "INT_EARLY_RESP_ERR %s: not judged"}, r, err_str(errs[r][i]),
              act - errs[r][i].act,
              msk ? string'("masked") : pin_q ? string'("high") : string'("low")), UVM_LOW)
      end
  endfunction

  function void report_phase(uvm_phase phase);
    for (int unsigned r = 0; r < n_rp; r++)
      if (und_open(r))
        `uvm_info(get_type_name(), $sformatf({"RP%0d: the enables written at %0t were not ",
            "known to apply by the end of the test (%0d writes awaiting their B, %0d their ",
            "remote completion): %s"}, r, und_t0[r][$], n_out[r], n_rem[r],
            (und_idle[r][$] == 0) ?
                string'("the RP never drained, so later writes were judged by the old setting") :
                $sformatf({"OKAY Bs of writes accepted since %0t were not timed where the ",
                           "settings differ"}, und_idle[r][$])), UVM_LOW)
    `uvm_info(get_type_name(), $sformatf({
        "%0d early, %0d early held (same-ID or B queue), %0d normal B, %0d either (OKAY B ",
        "timing not judged; %0d error Bs checked to come after the remote completion), %0d judged ",
        "without the same-ID order check (the older write may have had either setting), ",
        "%0d by the old setting before a change could apply; %0d remote errors ",
        "after an early B (%0d reads judged the latest of several); %0d held early Bs timed ",
        "(most %0d B-idle cycles)"},
        n_early, n_early_held, n_normal, n_either, n_either_err, n_prev_either, n_old, n_err_pred,
        n_err_latest, n_held_timed, held_gap_max),
        UVM_LOW)
  endfunction
endclass
