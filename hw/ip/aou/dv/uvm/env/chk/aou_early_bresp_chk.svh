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
// Each write is judged as soon as it is paired and its BVALID rise is known,
// so the checker keeps only the writes still waiting for one of them.
// The enables are per RP and may change between traffic phases (plan 16.14,
// 16.15): the checker follows the register mirror each cycle and records each
// change, and a write is judged by its RP's setting when its AW was accepted
// (software changes it only with no write pending, WRITE_RESP_DONE = 1, MAS
// 3.7.8).
// Each pairing also tells the scoreboard the write landed at the remote die,
// so a later core reset no longer counts it as possibly lost (MAS 7.3.6), and
// each remote execution releases the S-port manager's reservation of the
// write's page (aou_axi_landing).
// The scoreboard asks it which writes were answered early (aou_sb_early_resp):
// those get OKAY on B even where the remote region gives an error.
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
//             those of one of the errors predicted since the clear; with
//             WRITE_RESP_ERR clear, ID and type read 0 ("clears when error
//             clears") and no error predicted more than the slack before the
//             read and not cleared since is missing. Which error the capture
//             keeps when several arrive before a clear is not documented; the
//             RTL keeps the last one the DUT received, but the order it
//             receives them in is not visible at the ports, so any of them is
//             accepted. The checker keeps the newest 16 predicted errors per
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
// a pin rise only its RP explains, or a register read showing it
// (aou_early_bresp_fc_bins.svh).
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
endclass

class aou_early_bresp_chk extends uvm_component implements aou_sb_early_resp;
  `uvm_component_utils(aou_early_bresp_chk)

  uvm_tlm_analysis_fifo #(aou_axi_txn) s_fifo;       // local manager monitor (S port)
  uvm_tlm_analysis_fifo #(aou_axi_txn) remote_fifo;  // WriteReqs the remote die executed

  int unsigned n_rp = 1;
  aou_core     rm;
  // A reset loses writes in flight on either side: unmatched writes are then
  // only reported, since some of them may have been lost before matching.
  bit          had_reset;
  aou_t1_rp_map_chk rp_map;   // wire ID -> the S port's own ID; null: the same
  aou_scoreboard sb;          // told of each landing; null: none
  aou_axi_landing landing;    // the S-port managers' writes waiting to land; null: none

  int unsigned n_early;
  int unsigned n_early_held;   // bufferable, behind an older same-ID write
  int unsigned n_normal;

  // Per RP, the BVALID rise of each B not yet matched to its write, in
  // handshake order, and the S-port writes not yet matched to their rise, in
  // publication (= handshake) order: the two match one to one, in order.
  protected time         b_rise[4][$];
  protected bit          b_queued[4][$];
  protected aou_early_bresp_wr s_ord[4][$];
  // Per RP and S-port ID, the issue and B times of the last write published:
  // same-ID Bs come in issue order (AXI), so it is the one an issue waits on.
  protected time         last_addr[4][bit [9:0]];
  protected time         last_done[4][bit [9:0]];
  protected aou_axi_vif_t vif[4];
  protected time         en_t[4][$];   // mirror changes: times and {always, enable}, per RP
  protected bit [1:0]    en_v[4][$];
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
  } err_t;
  // Per RP; older ones are dropped unjudged, even if not yet reported (the
  // capture keeps the last error the DUT received, which is among the newest).
  localparam int unsigned ERR_KEEP = 16;
  longint unsigned err_slack = 1000;
  int unsigned     n_err_pred;             // predictions made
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

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    s_fifo      = new("s_fifo", this);
    remote_fifo = new("remote_fifo", this);
    cg_early_err_proof = new();
    db = aou_fc_db::get();
    fc_proof = db.group("env.cg_early_err_proof", fresh);
    if (fresh) begin
      p = fc_proof.cp("cp_proof"); `AOU_EARLY_BRESP_FC_PROOF(AOU_FC_REG)
      fc_proof.plan("16.5");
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
  virtual function bit answered_early(aou_axi_txn t);
    return expect_early(t);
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
  // is within the slack any more (0: none is).
  function longint unsigned young_left();
    longint unsigned n = 0;
    for (int unsigned r = 0; r < n_rp; r++)
      foreach (errs[r][i]) begin
        err_t e = errs[r][i];
        if (e.cleared || e.free || !young(e)) continue;
        if (e.act + err_slack - act > n) n = e.act + err_slack - act;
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
    if (errs[s.rp].size() >= ERR_KEEP) void'(errs[s.rp].pop_front());   // unjudged
    errs[s.rp].push_back(e);
    n_err_pred++;
    `uvm_info(get_type_name(), $sformatf(
        "RP%0d write ID %0h answered early got %0d from the remote die: INT_EARLY_RESP_ERR due",
        s.rp, s.id, r.bresp), UVM_MEDIUM)
  endfunction

  protected function string err_str(err_t e);
    return $sformatf("ID %0h response %0d at core cycle %0d", e.id, e.resp, e.cyc);
  endfunction

  protected function void missed(int unsigned r, err_t e, string when);
    `AOU_UJ_ERROR(AOU_UJ_S, r, $sformatf(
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
    string all = "";
    rd_due[r] = 1'b0;
    if (set) begin
      foreach (errs[r][i]) begin
        if (errs[r][i].cyc > rd_cyc) continue;
        any = 1'b1;
        errs[r][i].seen = 1'b1;
        proved(r, i, 1);
        if (errs[r][i].id == id && errs[r][i].resp == ty) match = 1'b1;
        all = {all, " ", err_str(errs[r][i])};
      end
      if (!any)
        `AOU_UJ_ERROR(AOU_UJ_S, r, $sformatf(
            {"FEAT-R07: RP%0d WRITE_RESP_ERR reads 1 (ID %0h ",
            "type %0d) with no remote error of a write answered early since the last clear"},
            r, id, ty))
      else if (!match)
        `AOU_UJ_ERROR(AOU_UJ_S, r, $sformatf(
            {"FEAT-R07: RP%0d captures ID %0h type %0d, which ",
            "no remote error of a write answered early since the last clear had:%s"},
            r, id, ty, all))
      return;
    end
    if (id != 0 || ty != 0)
      `AOU_UJ_ERROR(AOU_UJ_S, r, $sformatf(
          {"FEAT-R07: RP%0d WRITE_RESP_ERR reads 0 with ID %0h ",
          "type %0d captured (they clear with the error)"}, r, id, ty))
    foreach (errs[r][i]) begin
      if (errs[r][i].cleared || errs[r][i].free || errs[r][i].act + err_slack > rd_act) continue;
      `AOU_UJ_ERROR(AOU_UJ_S, r, $sformatf(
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
        msk = msk_rst;
        unmasked = 1'b0;
        rd_due = '0;
        rd_pend = 1'b0;
        pin_q = 1'b0;
        continue;
      end
      if (apb.mon_cb.ints[aou_t1_status::INT_EARLY_RESP] === 1'b1 && !pin_q && !msk) pin_rise();
      pin_q = apb.mon_cb.ints[aou_t1_status::INT_EARLY_RESP] === 1'b1;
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

  // Records a change of RP r's enables in the mirror.
  protected function void follow(int unsigned r);
    bit [1:0] v = {f_alw[r].get_mirrored_value() != 0, f_en[r].get_mirrored_value() != 0};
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
    bit  in_b = 1'b0;
    bit  hs_last = 1'b0;
    bit  queued = 1'b0;
    forever begin
      @(vif[r].mon_cb);
      follow(r);
      b_held[r] = vif[r].mon_cb.bvalid === 1'b1 && vif[r].mon_cb.bready !== 1'b1;
      if (vif[r].mon_cb.bvalid !== 1'b1) in_b = 1'b0;
      else if (!in_b) begin
        in_b = 1'b1;
        t0 = $time;
        queued = hs_last;
      end
      hs_last = 1'b0;
      if (in_b && vif[r].mon_cb.bready === 1'b1) begin
        b_rise[r].push_back(t0);
        b_queued[r].push_back(queued);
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

  function bit expect_early(aou_axi_txn s);
    bit [1:0] v = en_at(s.rp, s.t_addr);
    return v[0] && (s.cache[0] || v[1]) && !s.lock;
  endfunction

  function void judge(aou_early_bresp_wr w, aou_axi_txn r);
    if (sb != null) sb.landed(w.s);
    if (expect_early(w.s) && r.bresp[1]) predict(w.s, r);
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
    end
  endfunction

  protected function void evaluate(aou_early_bresp_wr w);
    aou_axi_txn s = w.s;
    aou_axi_txn r = w.r;
    time        bt = w.timed ? w.rise : s.t_done;
    if (expect_early(s) && (w.held || (w.timed && w.queued))) begin
      n_early_held++;
      if (s.bresp != AOU_AXI_OKAY)
        aou_unjudged::report(this, AOU_UJ_S, s.rp, $sformatf(
            "FEAT-R05: early B is %0d, not OKAY: %s", s.bresp, s.convert2string()));
    end else if (expect_early(s)) begin
      n_early++;
      if (!(bt < r.t_done))
        aou_unjudged::report(this, AOU_UJ_S, s.rp, $sformatf(
            "FEAT-R05: bufferable write's B at %0t is not before the remote completion at %0t: %s",
            bt, r.t_done, s.convert2string()));
      if (s.bresp != AOU_AXI_OKAY)
        aou_unjudged::report(this, AOU_UJ_S, s.rp, $sformatf(
            "FEAT-R05: early B is %0d, not OKAY: %s", s.bresp, s.convert2string()));
    end else begin
      n_normal++;
      if (!(bt > r.t_done))
        aou_unjudged::report(this, AOU_UJ_S, s.rp, $sformatf(
            "FEAT-R06: write's B at %0t is not after the remote completion at %0t: %s",
            bt, r.t_done, s.convert2string()));
    end
  endfunction

  // Reset contract: the pairs found so far are judged, and writes still in
  // flight are dropped with the core (the B order restarts). Called before
  // rp_map's reset_flush, so remote completions still queued here translate
  // their IDs with the mapping they were sent under.
  function void reset_flush();
    aou_axi_txn t;
    had_reset = 1'b1;
    if (landing != null) landing.clear();
    // Errors paired now may have been lost with the reset: predicted, not required.
    in_flush = 1'b1;
    while (s_fifo.try_get(t)) take(t, 1'b1);
    while (remote_fifo.try_get(t)) take(t, 1'b0);
    in_flush = 1'b0;
    judge_untimed();
    s_q.delete();
    r_q.delete();
    foreach (last_addr[r]) begin
      last_addr[r].delete();
      last_done[r].delete();
    end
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
      last_addr[t.rp][t.id] = t.t_addr;
      last_done[t.rp][t.id] = t.t_done;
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
    if (left_s + left_r != 0 && !had_reset)
      `uvm_error(get_type_name(), $sformatf(
          "FEAT-R06: %0d writes have no matching S-port B or remote completion", left_s + left_r))
    else if (left_s + left_r != 0)
      `uvm_info(get_type_name(), $sformatf(
          "%0d writes unmatched after a reset (not judged): %0d S-port B, %0d remote completion",
          left_s + left_r, left_s, left_r), UVM_LOW)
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
    `uvm_info(get_type_name(), $sformatf({
        "%0d early, %0d early not timed (same-ID or B queue), %0d normal B; %0d remote ",
        "errors after an early B"},
        n_early, n_early_held, n_normal, n_err_pred), UVM_LOW)
  endfunction
endclass
